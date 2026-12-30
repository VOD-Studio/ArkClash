#!/usr/bin/env bash
# 将仓库根目录下 docs/kb/*.md 同步到插件内嵌目录 kbdata/，保持知识库单一真相源。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC_DIR="$(cd "$PLUGIN_DIR/../.." && pwd)/docs/kb"
DST_DIR="$PLUGIN_DIR/kbdata"

if [[ ! -d "$SRC_DIR" ]]; then
  echo "未找到知识库源目录：${SRC_DIR}" >&2
  exit 1
fi

mkdir -p "$DST_DIR"
find "$DST_DIR" -maxdepth 1 -name '*.md' -delete

count=0
for file in "$SRC_DIR"/*.md; do
  [[ -f "$file" ]] || continue
  base="$(basename "$file")"
  # README.md 与 mofubot-skill.md 面向管理员导入，不作为内嵌检索正文，避免干扰问答排序。
  if [[ "$base" == "README.md" || "$base" == "mofubot-skill.md" ]]; then
    continue
  fi
  cp "$file" "$DST_DIR/$base"
  count=$((count + 1))
done

if [[ "$count" -eq 0 ]]; then
  echo "知识库源目录为空：${SRC_DIR}" >&2
  exit 1
fi

echo "已同步 ${count} 篇知识库文档到 ${DST_DIR}"
