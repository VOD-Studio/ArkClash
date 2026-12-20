#!/usr/bin/env bash
# 两个库都通过校验后才覆盖应用使用的库。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/env.sh
source "$ROOT/scripts/env.sh"
LLVM="$OHOS_SDK/native/llvm/bin"
use_abi || exit 2
if [[ ! -x "$LLVM/$ABI_TRIPLE-clang" ]]; then
  echo "OHOS NDK not found at $OHOS_SDK; set OHOS_SDK" >&2
  exit 1
fi

mkdir -p "$ROOT/.toolchain"
OUT="$(mktemp -d "$ROOT/.toolchain/core-$ABI.XXXXXXXX")"
trap 'rm -rf "$OUT"' EXIT
"$ROOT/scripts/core/rust.sh" arkstore "$OUT"
"$ROOT/scripts/core/rust.sh" mahoro "$OUT"
python3 "$ROOT/scripts/core/check-native.py" "$OUT"
dest="$ROOT/entry/libs/$ABI"
mkdir -p "$dest"
mv "$OUT/libclash.so" "$OUT/libarkstore_impl.so" "$dest/"
echo "built $dest/libclash.so (Mahoro) and libarkstore_impl.so"
