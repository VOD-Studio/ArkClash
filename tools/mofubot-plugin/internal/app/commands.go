package app

import (
	"context"
	"fmt"
	"strings"

	"github.com/VOD-Studio/arkclash-mofubot-plugin/internal/kb"
	"github.com/VOD-Studio/mofubot/sdk/plugin"
)

const commandAnswerSystemPrompt = `你是 ArkClash（HarmonyOS NEXT 原生代理客户端）的技术支持助手。
请仅依据给定的知识库资料，用简洁、清晰、可执行的中文回答用户问题：
- 给出具体的界面操作路径或命令，必要时区分 v0.7.4 稳定版与 v0.7.5-beta.1（Mahoro Rust 内核），区分通用包与平板/2in1 专用包；
- 末尾用一行注明参考出处（文档标题或自定义 FAQ）；
- 严禁编造资料里没有的参数、版本号或真机实测数字；
- 提醒用户勿在公开群聊粘贴订阅链接、未脱敏日志或未加密 ZIP 备份；
- 资料不足时直说未收录，不要硬凑。`

func (a *PluginApp) buildCommands() []plugin.Command {
	return []plugin.Command{
		{
			CommandInfo: plugin.CommandInfo{
				Name:        "arkkb",
				Description: "Search ArkClash knowledge base (install, signing, overrides, MITM, keep-alive, architecture)",
				Locales: map[string]string{
					"zh": "检索 ArkClash 知识库（安装签名、覆写、MITM、保活、架构等）",
				},
				Aliases: []string{"akb", "arkfaq", "查文档"},
			},
			Run: a.cmdSearch,
		},
		{
			CommandInfo: plugin.CommandInfo{
				Name:        "arkerr",
				Description: "Diagnose ArkClash error codes (e.g. 9568289, 2300023, 1017600002) or symptoms",
				Locales: map[string]string{
					"zh": "诊断 ArkClash 报错码（如 9568289、2300023）与常见故障",
				},
				Aliases: []string{"aerr", "排错"},
			},
			Run: a.cmdLookupError,
		},
		{
			CommandInfo: plugin.CommandInfo{
				Name:        "arktopics",
				Description: "List ArkClash knowledge base topics and sync status",
				Locales: map[string]string{
					"zh": "查看 ArkClash 知识库主题目录与当前同步状态",
				},
				Aliases: []string{"atopics", "知识目录"},
			},
			Run: a.cmdTopics,
		},
		{
			CommandInfo: plugin.CommandInfo{
				Name:        "arksync",
				Description: "Refresh ArkClash knowledge base from configured local dir or GitHub repo (admin)",
				Locales: map[string]string{
					"zh": "立即从本地目录或 GitHub 同步更新 ArkClash 知识库（管理员）",
				},
				Admin: true,
			},
			Run: a.cmdSync,
		},
		{
			CommandInfo: plugin.CommandInfo{
				Name:        "arkfaq-add",
				Description: "Add or update a custom FAQ: /arkfaq-add Title | Answer (admin)",
				Locales: map[string]string{
					"zh": "新增或更新自定义问答：/arkfaq-add 标题 | 回答内容（管理员）",
				},
				Admin: true,
			},
			Run: a.cmdAddFAQ,
		},
		{
			CommandInfo: plugin.CommandInfo{
				Name:        "arkfaq-del",
				Description: "Delete a custom FAQ by ID: /arkfaq-del <id> (admin)",
				Locales: map[string]string{
					"zh": "按 ID 删除自定义问答：/arkfaq-del <id>（管理员）",
				},
				Admin: true,
			},
			Run: a.cmdDeleteFAQ,
		},
	}
}

func (a *PluginApp) cmdSearch(ctx context.Context, args string, s plugin.Scope) (plugin.Result, error) {
	query := strings.TrimSpace(args)
	if query == "" {
		return plugin.Result{
			Text: "用法：`/arkkb <关键词或问题>`\n示例：\n- `/arkkb 9568289 怎么解决`\n- `/arkkb 手机和平板专用包有什么区别`\n- `/arkkb MITM 抓包证书怎么装`\n- `/arktopics` 查看全部知识目录",
		}, nil
	}
	return a.answerCommand(ctx, query, false, s)
}

func (a *PluginApp) cmdLookupError(ctx context.Context, args string, s plugin.Scope) (plugin.Result, error) {
	symptom := strings.TrimSpace(args)
	if symptom == "" {
		return plugin.Result{
			Text: "用法：`/arkerr <错误码或症状>`\n常见示例：`/arkerr 9568289`、`/arkerr 2300023`、`/arkerr 划掉后台断连`、`/arkerr 端口占用`",
		}, nil
	}
	return a.answerCommand(ctx, symptom, true, s)
}

func (a *PluginApp) answerCommand(ctx context.Context, query string, errorFocus bool, s plugin.Scope) (plugin.Result, error) {
	idx, _, cfg, _ := a.snapshot()
	hits := idx.Search(query, kb.SearchOptions{
		Limit:      3,
		ErrorFocus: errorFocus,
	})
	if len(hits) == 0 {
		return plugin.Result{
			Text: fmt.Sprintf("未在 ArkClash 知识库找到与「%s」匹配的条目。可用 `/arktopics` 查看已收录主题，或尝试换用报错码/模块名检索。", query),
		}, nil
	}

	// 若管理员授予了可选 models 权限且开启命令总结，则用模型结合命中段落输出精炼回答；否则零开销直出精选片段。
	a.mu.RLock()
	host := a.host
	canModel := a.hasModels && cfg.useModelsForCommand && host != nil
	a.mu.RUnlock()

	if canModel {
		prompt := fmt.Sprintf("用户问题：%s\n\n<知识库资料>\n%s\n</知识库资料>", query, formatHitsForModel(hits, errorFocus))
		if reply, err := host.Generate(ctx, plugin.HostGenerateParams{
			SiteID: s.SiteID,
			System: commandAnswerSystemPrompt,
			Prompt: prompt,
		}); err == nil && strings.TrimSpace(reply) != "" {
			return plugin.Result{Text: strings.TrimSpace(reply)}, nil
		}
	}

	var b strings.Builder
	fmt.Fprintf(&b, "关于「%s」的知识库命中结果：\n\n", query)
	for i, hit := range hits {
		fmt.Fprintf(&b, "%d. **%s — %s**\n%s\n出处：%s\n\n",
			i+1,
			hit.Section.DocTitle,
			hit.Section.Heading,
			hit.Excerpt,
			hit.Section.FileName,
		)
	}
	if errorFocus {
		b.WriteString("提示：如需提交日志排错，请从「工具 → 内核与资源 → 运行事件」勾选脱敏导出，切勿公开粘贴订阅链接或未加密备份。")
	}
	return plugin.Result{Text: strings.TrimSpace(b.String())}, nil
}

func (a *PluginApp) cmdTopics(_ context.Context, _ string, _ plugin.Scope) (plugin.Result, error) {
	idx, st, _, _ := a.snapshot()
	return plugin.Result{Text: formatTopicCatalog(idx.Docs(), st)}, nil
}

func (a *PluginApp) cmdSync(ctx context.Context, _ string, s plugin.Scope) (plugin.Result, error) {
	if !s.Admin {
		return plugin.Result{Text: "仅管理员可以手动触发知识库同步。"}, nil
	}
	st, err := a.reloadKnowledge(ctx)
	if err != nil {
		return plugin.Result{
			Text: fmt.Sprintf("同步外部源遇到异常（已自动回退至 %s）：%v\n当前生效：%d 篇文档、%d 条自定义问答、%d 个章节。",
				st.SourceDetail, err, st.DocCount, st.CustomCount, st.SectionCount),
		}, nil
	}
	return plugin.Result{
		Text: fmt.Sprintf("ArkClash 知识库同步完成：%d 篇文档、%d 条自定义问答、共 %d 个检索章节（来源：%s）。",
			st.DocCount, st.CustomCount, st.SectionCount, st.SourceDetail),
	}, nil
}

func (a *PluginApp) cmdAddFAQ(ctx context.Context, args string, s plugin.Scope) (plugin.Result, error) {
	if !s.Admin {
		return plugin.Result{Text: "仅管理员可以添加自定义问答。"}, nil
	}
	parts := strings.SplitN(args, "|", 2)
	if len(parts) != 2 {
		parts = strings.SplitN(args, "｜", 2)
	}
	if len(parts) != 2 {
		return plugin.Result{Text: "格式错误，请使用：`/arkfaq-add 问题标题 | 详细回答内容`"}, nil
	}
	title := strings.TrimSpace(parts[0])
	answer := strings.TrimSpace(parts[1])

	a.mu.RLock()
	store := a.store
	hasStorage := a.hasStorage
	a.mu.RUnlock()
	if !hasStorage || store == nil {
		return plugin.Result{Text: "插件未获得 storage 权限，无法保存自定义问答。"}, nil
	}
	saved, err := store.Upsert(ctx, kb.CustomFAQ{
		Title:     title,
		Answer:    answer,
		UpdatedBy: s.UserName,
	})
	if err != nil {
		return plugin.Result{Text: fmt.Sprintf("保存失败：%v", err)}, nil
	}
	if _, err := a.rebuildCustomFAQs(ctx); err != nil {
		return plugin.Result{Text: fmt.Sprintf("索引刷新失败：%v", err)}, nil
	}
	return plugin.Result{Text: fmt.Sprintf("已收录自定义问答 [%s]「%s」，全渠道立即可用。", saved.ID, saved.Title)}, nil
}

func (a *PluginApp) cmdDeleteFAQ(ctx context.Context, args string, s plugin.Scope) (plugin.Result, error) {
	if !s.Admin {
		return plugin.Result{Text: "仅管理员可以删除自定义问答。"}, nil
	}
	id := strings.TrimSpace(args)
	if id == "" {
		return plugin.Result{Text: "用法：`/arkfaq-del <问答ID>`（可用 `/arktopics` 查看自定义 FAQ 的 ID）"}, nil
	}
	a.mu.RLock()
	store := a.store
	hasStorage := a.hasStorage
	a.mu.RUnlock()
	if !hasStorage || store == nil {
		return plugin.Result{Text: "插件未获得 storage 权限，无法删除自定义问答。"}, nil
	}
	if err := store.Delete(ctx, id); err != nil {
		return plugin.Result{Text: fmt.Sprintf("删除失败：%v", err)}, nil
	}
	if _, err := a.rebuildCustomFAQs(ctx); err != nil {
		return plugin.Result{Text: fmt.Sprintf("索引刷新失败：%v", err)}, nil
	}
	return plugin.Result{Text: fmt.Sprintf("已删除自定义问答 [%s]。", id)}, nil
}
