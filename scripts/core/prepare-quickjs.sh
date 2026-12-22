#!/usr/bin/env bash
# 下载与 Mahoro rquickjs-sys 0.15.0 对齐的 QuickJS-NG 源码，由 ark-script 和 mahoro-script 共享。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
version=0.15.0
checksum=a0204d8d85764c3e52c58764a91cfcd962d4f3eeb7cba6f37f570e86d4c3a940
cache="$ROOT/.toolchain"
source_dir="$cache/quickjs-ng-$version-$checksum"
if [[ ! -f "$source_dir/quickjs.c" ]]; then
  mkdir -p "$cache"
  work="$(mktemp -d "$cache/quickjs.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  curl --fail --silent --show-error --location --retry 3 \
    "https://static.crates.io/crates/rquickjs-sys/rquickjs-sys-$version.crate" -o "$work/source.crate"
  actual="$(shasum -a 256 "$work/source.crate" | cut -d ' ' -f 1)"
  [[ "$actual" == "$checksum" ]] || { echo 'QuickJS 源码校验和不符' >&2; exit 1; }
  tar -xzf "$work/source.crate" -C "$work" "rquickjs-sys-$version/quickjs"
  # 并行构建可能已经刚发布相同依赖，完整目录从临时路径原子改名。
  python3 - "$work/rquickjs-sys-$version/quickjs" "$source_dir" <<'PY'
import errno
import os
import sys

try:
    os.rename(sys.argv[1], sys.argv[2])
except OSError as error:
    if error.errno not in (errno.EEXIST, errno.ENOTEMPTY) or not os.path.isfile(os.path.join(sys.argv[2], 'quickjs.c')):
        raise
PY
fi
printf '%s\n' "$source_dir"
