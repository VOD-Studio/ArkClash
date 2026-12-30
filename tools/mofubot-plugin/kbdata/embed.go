// Package kbdata 通过 go:embed 打包编译期同步的 ArkClash 知识库文档，保证插件离线零依赖可用。
package kbdata

import "embed"

// Files 包含由 scripts/sync-kb.sh 从仓库 docs/kb/ 同步而来的 Markdown 知识库文件。
//
//go:embed *.md
var Files embed.FS
