#!/usr/bin/env bash
# 发布未签名 HAP 到指定的 Release（不再产出调试签名包，见 ADR-0052）。
#   publish-release.sh prepare <tag>：把 dist/ 里 release 模式的未签名 HAP 改成发布文件名并生成 SHA256SUMS
#   publish-release.sh upload <tag>：上传 dist/release/ 里的文件，并格式化 Release 更新日志
# upload 需要 GH_TOKEN 有 contents: write。
set -euo pipefail

STEP="$1"
TAG="$2"
VERSION="${TAG#v}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/dist/release"

case "$STEP" in
  prepare)
    rm -rf "$OUT"
    mkdir -p "$OUT"
    cp "$ROOT/dist/ArkClash-${VERSION}-release-unsigned.hap" "$OUT/ArkClash-${VERSION}-unsigned.hap"
    cp "$ROOT/dist/ArkClash-${VERSION}-release-tablet-pc-unsigned.hap" "$OUT/ArkClash-${VERSION}-tablet-pc-unsigned.hap"
    (cd "$OUT" && sha256sum ./*.hap > SHA256SUMS && cat SHA256SUMS)
    ;;
  upload)
    cd "$OUT"
    gh release upload "$TAG" ./*.hap SHA256SUMS --clobber
    repo="${GITHUB_REPOSITORY:-VOD-Studio/ArkClash}"
    raw_file="$(mktemp)"
    notes_file="$(mktemp)"
    trap 'rm -f "$raw_file" "$notes_file"' EXIT
    gh release view "$TAG" --json body --jq .body > "$raw_file"
    if ! grep -q '<!-- arkclash-release-notes -->' "$raw_file"; then
      python3 "$ROOT/scripts/ci/format-release-notes.py" \
        --tag "$TAG" \
        --repo "$repo" \
        --notes-file "$ROOT/docs/releases/${TAG}.md" \
        --raw-file "$raw_file" \
        --output "$notes_file"
      gh release edit "$TAG" --notes-file "$notes_file"
    fi
    ;;
  *)
    echo "用法：$0 prepare|upload <tag>" >&2
    exit 1
    ;;
esac
