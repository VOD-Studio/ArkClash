package app

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"github.com/VOD-Studio/arkclash-mofubot-plugin/internal/kb"
	"github.com/VOD-Studio/mofubot/sdk/plugin"
)

func (a *PluginApp) buildTools() []plugin.Tool {
	return []plugin.Tool{
		{
			ToolInfo: plugin.ToolInfo{
				Name:  "arkclash_search",
				Title: "Search ArkClash Knowledge Base",
				Locales: map[string]string{
					"zh": "检索 ArkClash 知识库",
				},
				Description: "Search ArkClash (HarmonyOS NEXT native proxy client) knowledge base covering installation, signing/ACLs, subscriptions, Tailscale, JS overrides, DNS, MITM capture, keep-alive, backups, troubleshooting, architecture, ADRs, Rust Mahoro core, platform pitfalls, and releases. Always call this before answering ArkClash technical questions.",
				Parameters: json.RawMessage(`{
					"type": "object",
					"properties": {
						"query": {
							"type": "string",
							"description": "Search keywords, error codes, feature names, or user question in Chinese or English."
						},
						"category": {
							"type": "string",
							"enum": ["", "overview", "getting-started", "guide", "advanced", "troubleshooting", "architecture", "development", "support", "custom-faq"],
							"description": "Optional topic category filter."
						},
						"limit": {
							"type": "integer",
							"minimum": 1,
							"maximum": 8,
							"description": "Maximum number of matched sections to return (default 4)."
						}
					},
					"required": ["query"]
				}`),
				ReadOnly: true,
			},
			Run: a.toolSearch,
		},
		{
			ToolInfo: plugin.ToolInfo{
				Name:  "arkclash_lookup_error",
				Title: "Diagnose ArkClash Error or Symptom",
				Locales: map[string]string{
					"zh": "诊断 ArkClash 报错与故障",
				},
				Description: "Look up ArkClash error codes (e.g. 9568289, 2300023, 1017600002, 201, EADDRINUSE, mixed_port_skipped, 140002) or symptoms (install failure, disconnect after swiping app away, VPN stall, subscription download failure, MITM pinning) with troubleshooting steps and privacy reminders.",
				Parameters: json.RawMessage(`{
					"type": "object",
					"properties": {
						"symptom": {
							"type": "string",
							"description": "Error code, log snippet, or problem description."
						}
					},
					"required": ["symptom"]
				}`),
				ReadOnly: true,
			},
			Run: a.toolLookupError,
		},
		{
			ToolInfo: plugin.ToolInfo{
				Name:  "arkclash_get_doc",
				Title: "Read ArkClash Knowledge Document",
				Locales: map[string]string{
					"zh": "读取 ArkClash 指定知识文档",
				},
				Description: "Read a specific ArkClash knowledge document or custom FAQ by document ID, filename, or title. Use arkclash_list_topics first if unsure of the ID.",
				Parameters: json.RawMessage(`{
					"type": "object",
					"properties": {
						"doc_id": {
							"type": "string",
							"description": "Document ID, filename, or title (e.g. 'install-signing-and-quickstart', 'mitm-scripts-and-capture', 'architecture-and-adrs')."
						},
						"section": {
							"type": "string",
							"description": "Optional section heading keyword to return only matching sections."
						}
					},
					"required": ["doc_id"]
				}`),
				ReadOnly: true,
			},
			Run: a.toolGetDoc,
		},
		{
			ToolInfo: plugin.ToolInfo{
				Name:  "arkclash_list_topics",
				Title: "List ArkClash Knowledge Topics",
				Locales: map[string]string{
					"zh": "列出 ArkClash 知识库目录",
				},
				Description: "List all available ArkClash knowledge documents, custom FAQs, categories, and current sync status.",
				Parameters:  json.RawMessage(`{"type":"object","properties":{}}`),
				ReadOnly:    true,
			},
			Run: a.toolListTopics,
		},
		{
			ToolInfo: plugin.ToolInfo{
				Name:  "arkclash_manage_faq",
				Title: "Manage Custom ArkClash FAQs",
				Locales: map[string]string{
					"zh": "管理 ArkClash 自定义问答",
				},
				Description: "Admin-only tool to add, update, delete, or list custom ArkClash FAQ entries stored in MofuBot plugin storage. Never store subscription URLs, secrets, or personal data.",
				Parameters: json.RawMessage(`{
					"type": "object",
					"properties": {
						"action": {
							"type": "string",
							"enum": ["upsert", "delete", "list"],
							"description": "Action to perform."
						},
						"id": {
							"type": "string",
							"description": "Optional stable slug ID for upsert, required for delete."
						},
						"title": {
							"type": "string",
							"description": "FAQ question/title (required for upsert)."
						},
						"answer": {
							"type": "string",
							"description": "FAQ answer in Markdown or plain text (required for upsert)."
						},
						"tags": {
							"type": "array",
							"items": {"type": "string"},
							"description": "Optional keyword tags."
						}
					},
					"required": ["action"]
				}`),
				Admin: true,
			},
			Run: a.toolManageFAQ,
		},
	}
}

func (a *PluginApp) toolSearch(_ context.Context, raw json.RawMessage, _ plugin.Scope) (plugin.Result, error) {
	var args struct {
		Query    string `json:"query"`
		Category string `json:"category"`
		Limit    int    `json:"limit"`
	}
	if err := json.Unmarshal(raw, &args); err != nil {
		return plugin.Result{}, fmt.Errorf("解析检索参数失败: %w", err)
	}
	if strings.TrimSpace(args.Query) == "" {
		return plugin.Result{Text: "请提供检索关键词或问题描述。"}, nil
	}
	limit := args.Limit
	if limit <= 0 {
		limit = 4
	}
	idx, st, _, _ := a.snapshot()
	hits := idx.Search(args.Query, kb.SearchOptions{
		Category: args.Category,
		Limit:    limit,
	})
	if len(hits) == 0 {
		return plugin.Result{
			Text: fmt.Sprintf("未在 ArkClash 知识库（%d 篇文档 / %d 条自定义 FAQ）中找到与「%s」直接匹配的内容。可换用更短关键词，或调用 arkclash_list_topics 查看全部主题；切勿编造未收录的功能或版本号。",
				st.DocCount, st.CustomCount, args.Query),
		}, nil
	}
	return plugin.Result{Text: formatHitsForModel(hits, false)}, nil
}

func (a *PluginApp) toolLookupError(_ context.Context, raw json.RawMessage, _ plugin.Scope) (plugin.Result, error) {
	var args struct {
		Symptom string `json:"symptom"`
	}
	if err := json.Unmarshal(raw, &args); err != nil {
		return plugin.Result{}, fmt.Errorf("解析诊断参数失败: %w", err)
	}
	if strings.TrimSpace(args.Symptom) == "" {
		return plugin.Result{Text: "请提供报错码、日志关键字或具体故障现象。"}, nil
	}
	idx, _, _, _ := a.snapshot()
	hits := idx.Search(args.Symptom, kb.SearchOptions{
		Limit:      4,
		ErrorFocus: true,
	})
	if len(hits) == 0 {
		return plugin.Result{
			Text: fmt.Sprintf("知识库暂未收录「%s」对应的专属排错条目。请引导用户在应用内打开「工具 → 内核与资源 → 运行事件」并勾选脱敏导出后，附设备型号、HarmonyOS 版本与 ArkClash 版本号排查或提交 GitHub Issue（切勿让用户公开粘贴订阅链接或未脱敏备份）。",
				args.Symptom),
		}, nil
	}
	return plugin.Result{Text: formatHitsForModel(hits, true)}, nil
}

func (a *PluginApp) toolGetDoc(_ context.Context, raw json.RawMessage, _ plugin.Scope) (plugin.Result, error) {
	var args struct {
		DocID   string `json:"doc_id"`
		Section string `json:"section"`
	}
	if err := json.Unmarshal(raw, &args); err != nil {
		return plugin.Result{}, fmt.Errorf("解析文档参数失败: %w", err)
	}
	idx, _, _, _ := a.snapshot()
	doc, ok := idx.GetDocument(args.DocID)
	if !ok {
		return plugin.Result{Text: fmt.Sprintf("未找到文档 %q，请先调用 arkclash_list_topics 查看可用文档 ID。", args.DocID)}, nil
	}

	var b strings.Builder
	fmt.Fprintf(&b, "# %s\n- 文档 ID：%s\n- 分类：%s\n- 来源：%s（%s）\n",
		doc.Title, doc.ID, doc.Category, doc.Source, doc.FileName)
	if len(doc.Tags) > 0 {
		fmt.Fprintf(&b, "- 标签：%s\n", strings.Join(doc.Tags, "、"))
	}
	b.WriteString("\n")

	secFilter := strings.ToLower(strings.TrimSpace(args.Section))
	written := 0
	for _, sec := range doc.Sections {
		if secFilter != "" &&
			!strings.Contains(strings.ToLower(sec.Heading), secFilter) &&
			!strings.Contains(strings.ToLower(sec.Content), secFilter) {
			continue
		}
		fmt.Fprintf(&b, "## %s\n%s\n\n", sec.Heading, sec.Content)
		written++
	}
	if written == 0 {
		fmt.Fprintf(&b, "文档中未找到匹配「%s」的章节，以下列出全部章节标题：\n", args.Section)
		for _, sec := range doc.Sections {
			fmt.Fprintf(&b, "- %s\n", sec.Heading)
		}
	}
	return plugin.Result{Text: clipRunes(b.String(), 6000)}, nil
}

func (a *PluginApp) toolListTopics(_ context.Context, _ json.RawMessage, _ plugin.Scope) (plugin.Result, error) {
	idx, st, _, _ := a.snapshot()
	return plugin.Result{Text: formatTopicCatalog(idx.Docs(), st)}, nil
}

func (a *PluginApp) toolManageFAQ(ctx context.Context, raw json.RawMessage, s plugin.Scope) (plugin.Result, error) {
	if !s.Admin {
		return plugin.Result{}, fmt.Errorf("仅管理员可以维护自定义问答")
	}
	var args struct {
		Action string   `json:"action"`
		ID     string   `json:"id"`
		Title  string   `json:"title"`
		Answer string   `json:"answer"`
		Tags   []string `json:"tags"`
	}
	if err := json.Unmarshal(raw, &args); err != nil {
		return plugin.Result{}, fmt.Errorf("解析管理参数失败: %w", err)
	}

	switch strings.ToLower(strings.TrimSpace(args.Action)) {
	case "list":
		_, _, _, faqs := a.snapshot()
		if len(faqs) == 0 {
			return plugin.Result{Text: "当前还没有管理员补充的自定义 FAQ。"}, nil
		}
		var b strings.Builder
		fmt.Fprintf(&b, "当前共有 %d 条自定义 FAQ：\n", len(faqs))
		for _, f := range faqs {
			fmt.Fprintf(&b, "- [%s] %s（更新于 %s）\n", f.ID, f.Title, f.UpdatedAt)
		}
		return plugin.Result{Text: b.String()}, nil

	case "upsert":
		a.mu.RLock()
		store := a.store
		hasStorage := a.hasStorage
		a.mu.RUnlock()
		if !hasStorage || store == nil {
			return plugin.Result{}, fmt.Errorf("未授予 storage 权限，无法保存自定义 FAQ")
		}
		saved, err := store.Upsert(ctx, kb.CustomFAQ{
			ID:        args.ID,
			Title:     args.Title,
			Tags:      args.Tags,
			Answer:    args.Answer,
			UpdatedBy: s.UserName,
		})
		if err != nil {
			return plugin.Result{}, err
		}
		if _, err := a.rebuildCustomFAQs(ctx); err != nil {
			return plugin.Result{}, err
		}
		return plugin.Result{Text: fmt.Sprintf("已保存自定义 FAQ [%s]「%s」，现已立即可检索。", saved.ID, saved.Title)}, nil

	case "delete":
		a.mu.RLock()
		store := a.store
		hasStorage := a.hasStorage
		a.mu.RUnlock()
		if !hasStorage || store == nil {
			return plugin.Result{}, fmt.Errorf("未授予 storage 权限，无法删除自定义 FAQ")
		}
		if err := store.Delete(ctx, args.ID); err != nil {
			return plugin.Result{}, err
		}
		if _, err := a.rebuildCustomFAQs(ctx); err != nil {
			return plugin.Result{}, err
		}
		return plugin.Result{Text: fmt.Sprintf("已删除自定义 FAQ [%s]。", args.ID)}, nil

	default:
		return plugin.Result{}, fmt.Errorf("不支持的操作 %q，请使用 upsert、delete 或 list", args.Action)
	}
}

func formatHitsForModel(hits []kb.SearchHit, includeSupportReminder bool) string {
	var b strings.Builder
	b.WriteString("以下内容来自 ArkClash 知识库，请优先以此作答并标注出处，不要编造未收录细节：\n\n")
	for i, hit := range hits {
		tag := hit.Section.FileName
		if hit.Section.IsCustom {
			tag = "管理员自定义 FAQ"
		}
		fmt.Fprintf(&b, "### %d. %s — %s\n- 出处：%s（doc_id: %s，分类: %s）\n\n%s\n\n",
			i+1,
			hit.Section.DocTitle,
			hit.Section.Heading,
			tag,
			hit.Section.DocID,
			hit.Section.Category,
			clipRunes(hit.Section.Content, 1100),
		)
	}
	if includeSupportReminder {
		b.WriteString("【答疑红线】切勿让用户公开粘贴订阅链接、节点原文、controller secret、未脱敏日志或未加密 ZIP 备份；如需日志请引导使用「工具 → 内核与资源 → 运行事件」勾选脱敏导出。\n")
	}
	return b.String()
}

func formatTopicCatalog(docs []kb.Document, st kb.SyncStatus) string {
	var b strings.Builder
	fmt.Fprintf(&b, "ArkClash 知识库概览（来源：%s｜文档 %d 篇｜自定义问答 %d 条｜共 %d 章节）\n\n",
		st.SourceDetail, st.DocCount, st.CustomCount, st.SectionCount)
	for _, doc := range docs {
		prefix := "文档"
		if doc.Source == "custom_faq" {
			prefix = "自定义FAQ"
		}
		fmt.Fprintf(&b, "- [%s] `%s`：%s（分类：%s，%d 节）\n",
			prefix, doc.ID, doc.Title, doc.Category, len(doc.Sections))
	}
	return b.String()
}

func clipRunes(s string, maxLen int) string {
	runes := []rune(strings.TrimSpace(s))
	if len(runes) <= maxLen {
		return string(runes)
	}
	return string(runes[:maxLen]) + "…"
}
