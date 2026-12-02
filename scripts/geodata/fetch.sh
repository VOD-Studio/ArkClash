#!/usr/bin/env bash
# 按 geodata.lock 下载 mihomo 用的四份 Geo 数据，压缩为 .zip 打包进 HAP 的 rawfile。
# 鸿蒙 HAP 对 rawfile 默认不压缩，先压成单文件 ZIP 可把四份数据控制在 ~15 MB 内，
# 首次启动由 GeoData.ets 异步解压到 homeDir，避免国内直连 GitHub 现场下载超时。
# 已有且成员哈希一致的 .zip 不重复下载；锁文件由 scripts/geodata/update.sh 维护。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/entry/src/main/resources/rawfile/geo"
mkdir -p "$OUT"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

zip_matches_sha() {
  python3 - "$1" "$2" "$3" <<'PY'
import hashlib, sys, zipfile
zip_path, member, want = sys.argv[1:4]
try:
    with zipfile.ZipFile(zip_path) as z:
        if z.namelist() != [member]:
            sys.exit(1)
        h = hashlib.sha256()
        with z.open(member) as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        sys.exit(0 if h.hexdigest() == want else 1)
except Exception:
    sys.exit(1)
PY
}

pack_zip() {
  python3 - "$1" "$2" "$3" <<'PY'
import pathlib, sys, zipfile
src, member, dst = sys.argv[1:4]
info = zipfile.ZipInfo(member, date_time=(2026, 1, 1, 0, 0, 0))
info.compress_type = zipfile.ZIP_DEFLATED
with zipfile.ZipFile(dst, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    z.writestr(info, pathlib.Path(src).read_bytes())
PY
}

version_lines=()
while read -r name sha url; do
  [[ -z "$name" || "$name" == \#* ]] && continue
  # 清理旧版未压缩 rawfile，避免同一份数据打两遍进 HAP。
  rm -f "$OUT/$name"
  version_lines+=("$sha  $name")
  if [[ -f "$OUT/$name.zip" ]] && zip_matches_sha "$OUT/$name.zip" "$name" "$sha"; then
    continue
  fi
  echo "downloading $name"
  # GitHub 下载偶尔中途断开：失败就从断点续传重试。
  curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 -C - --max-time 600 -o "$TMP/$name" "$url"
  actual="$(shasum -a 256 "$TMP/$name" | awk '{print $1}')"
  if [[ "$actual" != "$sha" ]]; then
    echo "$name 校验失败：期望 ${sha}，实际 $actual" >&2
    exit 1
  fi
  pack_zip "$TMP/$name" "$name" "$OUT/$name.zip.tmp"
  mv "$OUT/$name.zip.tmp" "$OUT/$name.zip"
done < "$ROOT/geodata.lock"

# 版本标记：GeoData.ets 拿它和设备上已安装版本比对，内容变了才重新解压。
printf '%s\n' "${version_lines[@]}" > "$OUT/VERSION"
ls -lh "$OUT"
