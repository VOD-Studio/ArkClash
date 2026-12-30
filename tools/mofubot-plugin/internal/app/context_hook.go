package app

import (
	"context"
	"fmt"
	"strings"

	"github.com/VOD-Studio/arkclash-mofubot-plugin/internal/kb"
	"github.com/VOD-Studio/mofubot/sdk/plugin"
)

// contextHook 在每轮对话进入模型前，仅对明确与 ArkClash 强相关的消息注入精选知识摘要，
// 避免在日常群聊闲聊中污染模型上下文并浪费 token。
func (a *PluginApp) contextHook(_ context.Context, s plugin.Scope) (string, error) {
	idx, _, cfg, _ := a.snapshot()
	if !cfg.autoContext || idx == nil {
		return "", nil
	}

	text := strings.TrimSpace(s.CleanText)
	if text == "" {
		text = strings.TrimSpace(s.Text)
	}
	if text == "" || strings.HasPrefix(text, "/") {
		return "", nil
	}
	if !kb.LooksRelevantToArkClash(text) {
		return "", nil
	}

	hits := idx.Search(text, kb.SearchOptions{
		Limit:      cfg.contextMaxHits,
		ErrorFocus: true,
	})
	if len(hits) == 0 || hits[0].Score < 3.0 {
		return "", nil
	}

	var b strings.Builder
	b.WriteString("[ArkClash 知识库参考] 以下为本轮可能相关的权威事实（若问题确实涉及 ArkClash 请优先采用并说明出处；严禁让用户公开粘贴订阅链接、密钥或未脱敏日志）：\n")
	for _, hit := range hits {
		if hit.Score < 2.2 {
			continue
		}
		fmt.Fprintf(&b, "- 【%s / %s】（%s）：%s\n",
			hit.Section.DocTitle,
			hit.Section.Heading,
			hit.Section.FileName,
			clipRunes(hit.Excerpt, 340),
		)
	}
	return strings.TrimSpace(b.String()), nil
}
