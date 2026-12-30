#!/usr/bin/env bash
# 编译静态无 CGO 二进制并打包可直接上传 MofuBot 后台的插件 ZIP 与 SHA-256 校验文件。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${PLUGIN_DIR}/dist"

"$SCRIPT_DIR/sync-kb.sh"

cd "$PLUGIN_DIR"

VERSION="$(python3 -c 'import json; print(json.load(open("plugin.json", encoding="utf-8"))["version"])')"
PLUGIN_ID="$(python3 -c 'import json; print(json.load(open("plugin.json", encoding="utf-8"))["id"])')"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

# 按 plugin.json 的 command 与 platforms 编译多平台静态二进制，直接兼容官方 Docker (linux/amd64、linux/arm64) 与 macOS 本机。
echo "== 编译 linux/amd64"
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "${STAGE_DIR}/plugin-linux-amd64" ./cmd/arkclash-kb

echo "== 编译 linux/arm64"
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "${STAGE_DIR}/plugin-linux-arm64" ./cmd/arkclash-kb

echo "== 编译 darwin/arm64"
CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "${STAGE_DIR}/plugin-darwin-arm64" ./cmd/arkclash-kb

# command 默认 ./plugin 作为 linux/amd64 兜底入口。
cp "${STAGE_DIR}/plugin-linux-amd64" "${STAGE_DIR}/plugin"
chmod +x "${STAGE_DIR}/plugin" "${STAGE_DIR}/plugin-linux-amd64" "${STAGE_DIR}/plugin-linux-arm64" "${STAGE_DIR}/plugin-darwin-arm64"

cp "${PLUGIN_DIR}/plugin.json" "${PLUGIN_DIR}/capabilities.json" "${STAGE_DIR}/"

mkdir -p "$OUT_DIR"
ZIP_NAME="${PLUGIN_ID}-${VERSION}.zip"
ZIP_PATH="${OUT_DIR}/${ZIP_NAME}"
rm -f "$ZIP_PATH" "${ZIP_PATH}.sha256"

(
  cd "$STAGE_DIR"
  zip -q -r "$ZIP_PATH" .
)

if command -v sha256sum >/dev/null; then
  (cd "$OUT_DIR" && sha256sum "$ZIP_NAME" > "${ZIP_NAME}.sha256")
else
  (cd "$OUT_DIR" && shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256")
fi

echo "== 打包完成"
ls -lh "$ZIP_PATH"
cat "${ZIP_PATH}.sha256"
