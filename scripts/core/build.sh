#!/usr/bin/env bash
# 两个内核共用 C ABI 和独立备份库，校验全部通过后才覆盖应用使用的库。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/env.sh
source "$ROOT/scripts/env.sh"
LLVM="$OHOS_SDK/native/llvm/bin"
use_abi || exit 2
TRIPLE="$ABI_TRIPLE"
export CORE_IMPL="${CORE_IMPL:-go}"
case "$CORE_IMPL" in
  go|mahoro) ;;
  *) echo "不支持的 CORE_IMPL：$CORE_IMPL" >&2; exit 2 ;;
esac

if [[ ! -x "$LLVM/$TRIPLE-clang" ]]; then
  echo "OHOS NDK not found at $OHOS_SDK; set OHOS_SDK" >&2
  exit 1
fi

mkdir -p "$ROOT/.toolchain"
OUT="$(mktemp -d "$ROOT/.toolchain/core-$ABI.XXXXXXXX")"
trap 'rm -rf "$OUT"' EXIT
publish() {
  local dest="$ROOT/entry/libs/$ABI"
  python3 "$ROOT/scripts/core/check-native.py" "$OUT"
  mkdir -p "$dest"
  mv "$OUT/libclash.so" "$OUT/libarkstore_impl.so" "$dest/"
  echo "built $dest/libclash.so ($1) and libarkstore_impl.so"
}

# 独立备份库在 UI 进程延迟加载，只编译 arkstore_impl，不链接转发内核。
"$ROOT/scripts/core/rust.sh" arkstore "$OUT"
if [[ "$CORE_IMPL" == mahoro ]]; then
  "$ROOT/scripts/core/rust.sh" mahoro "$OUT"
  publish mahoro
  exit
fi

ARCH="$ABI_GOARCH"
PATCH="$ROOT/scripts/core/patches/go/ohos-$ARCH.patch"

# 编译器补丁绑定项目版本，不能借用 PATH 上另一版 Go 的编译器。
WANT_GO="$(cat "$ROOT/.go-version")"
export GOTOOLCHAIN="go$WANT_GO"

# Stock Go cannot produce a c-shared library that musl can dlopen (golang/go#54805).
# 按 ABI 应用补丁，保留系统 Go 不变。
GO_VERSION="$(go env GOVERSION)"
TOOLCHAIN="$ROOT/.toolchain/$GO_VERSION-ohos-$ABI"
STAMP="$TOOLCHAIN/.arkclash-patch"
if [[ ! -f "$STAMP" ]] || ! cmp -s "$PATCH" "$STAMP"; then
  echo "preparing patched $GO_VERSION in $TOOLCHAIN"
  rm -rf "$TOOLCHAIN" "$TOOLCHAIN.tmp"
  cp -R "$(go env GOROOT)" "$TOOLCHAIN.tmp"
  chmod -R u+w "$TOOLCHAIN.tmp"
  patch -s -p1 -d "$TOOLCHAIN.tmp" < "$PATCH"
  if [[ "$ABI" == x86_64 ]]; then
    # x86 的 TLS 指令由汇编器生成，必须同时重建共享该后端的三个工具。
    GOROOT="$TOOLCHAIN.tmp" GOTOOLCHAIN=local CGO_ENABLED=0 \
      GOOS="$(go env GOHOSTOS)" GOARCH="$(go env GOHOSTARCH)" \
      "$TOOLCHAIN.tmp/bin/go" install cmd/asm cmd/compile cmd/link
  fi
  cp "$PATCH" "$TOOLCHAIN.tmp/.arkclash-patch"
  mv "$TOOLCHAIN.tmp" "$TOOLCHAIN"
fi
GO="$TOOLCHAIN/bin/go"
export GOROOT="$TOOLCHAIN" GOTOOLCHAIN=local PATH="$TOOLCHAIN/bin:$PATH"

cd "$ROOT/core"
MIHOMO_VERSION="$("$GO" list -m -f '{{.Version}}' github.com/metacubex/mihomo)"

# 需要打补丁的依赖：复制到 .toolchain 打补丁，再用临时 go.mod（-modfile）
# replace 过去，core/go.mod 保持原样。
PATCHED_DIR="$ROOT/.toolchain/patched-$ABI"
bash "$ROOT/scripts/core/prepare-deps.sh" "$PATCHED_DIR"
export CGO_CPPFLAGS="${CGO_CPPFLAGS:-} -I \"$PATCHED_DIR/quickjs\""

# HarmonyOS uses musl, so this is a GOOS=linux build linked by the OHOS clang.
CGO_ENABLED=1 GOOS=linux GOARCH="$ARCH" \
  CC="$LLVM/$TRIPLE-clang" \
  CXX="$LLVM/$TRIPLE-clang++" \
  "$GO" build -buildmode=c-shared -tags with_gvisor,ohos -trimpath -modfile "$PATCHED_DIR/go.mod" \
    -ldflags "-s -w -extldflags=-Wl,-soname,libclash.so,--build-id=sha1 -X github.com/metacubex/mihomo/constant.Version=$MIHOMO_VERSION" \
    -o "$OUT/libclash.so" ./cmd/clash

publish "mihomo $MIHOMO_VERSION"
