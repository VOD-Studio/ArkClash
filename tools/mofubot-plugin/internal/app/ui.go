package app

import (
	"context"
	"fmt"
	"strings"

	"github.com/VOD-Studio/arkclash-mofubot-plugin/internal/kb"
	"github.com/VOD-Studio/mofubot/sdk/plugin"
	"github.com/VOD-Studio/mofubot/sdk/plugin/ui"
)

const adminUIID = "arkclash-kb"

func (a *PluginApp) buildUI() []plugin.UIHandler {
	return []plugin.UIHandler{
		{
			ID:   adminUIID,
			Open: a.openAdminUI,
			Act:  a.actAdminUI,
		},
	}
}

func (a *PluginApp) openAdminUI(_ context.Context, r plugin.UIRequest) (ui.View, error) {
	idx, st, cfg, faqs := a.snapshot()
	path := r.Route.Path
	if path == "" {
		path = "/"
	}

	nav := []ui.NavItem{
		{Label: "概览与检索", To: "/", Icon: "home"},
		{Label: "知识文档", To: "/docs", Icon: "doc"},
		{Label: "自定义问答", To: "/faqs", Icon: "edit"},
	}

	tools := ui.Nodes{
		ui.Button{
			ID:    "btn-sync-now",
			Label: "立即同步",
			Icon:  "refresh",
			Look:  "primary",
			Action: ui.Action{
				Do: "sync_now",
			},
		},
	}

	switch {
	case strings.HasPrefix(path, "/docs"):
		return ui.View{
			Title:    "ArkClash 知识库",
			Nav:      nav,
			Tools:    tools,
			Children: a.renderDocsPage(idx, r),
		}, nil

	case strings.HasPrefix(path, "/faqs"):
		return ui.View{
			Title:    "ArkClash 知识库",
			Nav:      nav,
			Tools:    tools,
			Children: a.renderFAQsPage(faqs),
		}, nil

	default:
		return ui.View{
			Title:    "ArkClash 知识库",
			Nav:      nav,
			Tools:    tools,
			Children: a.renderOverviewPage(idx, st, cfg, r),
		}, nil
	}
}

func (a *PluginApp) renderOverviewPage(idx *kb.Index, st kb.SyncStatus, cfg runtimeConfig, r plugin.UIRequest) ui.Nodes {
	syncTone := ui.Mint
	syncNote := "就绪"
	if st.LastSyncError != "" {
		syncTone = ui.Danger
		syncNote = "最近同步有告警"
	}
	syncTime := "未同步"
	if !st.LastSyncAt.IsZero() {
		syncTime = st.LastSyncAt.Local().Format("2006-01-02 15:04:05")
	}

	stats := ui.Grid{
		ID:      "kb-stats-grid",
		Min:     ui.S,
		Columns: 4,
		Gap:     ui.M,
		Children: ui.Nodes{
			ui.Container{
				Surface: "card",
				Children: ui.Nodes{
					ui.Stat{Value: fmt.Sprint(st.DocCount), Label: "知识文档", Note: st.ActiveSource, Tone: ui.Sky},
				},
			},
			ui.Container{
				Surface: "card",
				Children: ui.Nodes{
					ui.Stat{Value: fmt.Sprint(st.SectionCount), Label: "索引章节", Note: "支持混合检索", Tone: ui.Mint},
				},
			},
			ui.Container{
				Surface: "card",
				Children: ui.Nodes{
					ui.Stat{Value: fmt.Sprint(st.CustomCount), Label: "自定义 FAQ", Note: "群内/后台维护", Tone: ui.Lilac},
				},
			},
			ui.Container{
				Surface: "card",
				Children: ui.Nodes{
					ui.Stat{Value: syncNote, Label: "同步状态", Note: syncTime, Tone: syncTone},
				},
			},
		},
	}

	contextStatus := "已开启"
	if !cfg.autoContext {
		contextStatus = "已关闭"
	}

	infoChildren := ui.Nodes{
		ui.Heading{Text: "运行配置摘要", Level: 2},
		ui.Text{Text: fmt.Sprintf("配置模式：%s ｜ 当前生效来源：%s", st.Mode, st.SourceDetail)},
		ui.Text{Text: fmt.Sprintf("自动上下文注入：%s（每轮最多 %d 条）｜ 支持渠道：全渠道（Telegram / QQ / 微信 / 网站）", contextStatus, cfg.contextMaxHits), Style: "note"},
	}
	if st.LastSyncError != "" {
		infoChildren = append(infoChildren, ui.Text{
			Text:  "最近同步告警（已自动兜底）：" + st.LastSyncError,
			Tone:  ui.Danger,
			Style: "note",
		})
	}

	query := strings.TrimSpace(r.Param("q", ""))
	searchChildren := ui.Nodes{
		ui.Heading{Text: "检索效果测试", Level: 2},
		ui.Search{
			ID:          "kb-test-search",
			Param:       "q",
			Value:       query,
			Placeholder: "输入问题或报错码测试检索，例如：9568289、划掉后台、MITM、平板专用包",
		},
	}

	if query != "" && idx != nil {
		hits := idx.Search(query, kb.SearchOptions{Limit: 5, ErrorFocus: true})
		if len(hits) == 0 {
			searchChildren = append(searchChildren, ui.Empty{
				Title: "没有命中相关段落",
				Text:  "可尝试换用报错码、功能名，或在「自定义问答」页补充对应条目。",
				Icon:  "doc",
			})
		} else {
			items := make([]ui.ListItem, 0, len(hits))
			for i, hit := range hits {
				items = append(items, ui.ListItem{
					Key:   fmt.Sprintf("hit-%d-%s", i, hit.Section.DocID),
					Title: fmt.Sprintf("%s — %s", hit.Section.DocTitle, hit.Section.Heading),
					Text:  clipRunes(hit.Excerpt, 220),
					Trail: ui.Nodes{
						ui.Tag{Text: fmt.Sprintf("%.1f 分", hit.Score), Tone: ui.Sky},
					},
					Action: &ui.Action{
						To: "/docs?id=" + hit.Section.DocID,
					},
				})
			}
			searchChildren = append(searchChildren, ui.List{
				ID:       "kb-search-results",
				Numbered: true,
				Items:    items,
			})
		}
	}

	return ui.Nodes{
		ui.Stack{
			Gap: ui.L,
			Children: ui.Nodes{
				stats,
				ui.Container{Surface: "card", Children: infoChildren},
				ui.Container{Surface: "card", Children: searchChildren},
			},
		},
	}
}

func (a *PluginApp) renderDocsPage(idx *kb.Index, r plugin.UIRequest) ui.Nodes {
	if idx == nil {
		return ui.Nodes{ui.Empty{Title: "知识库尚未加载", Icon: "doc"}}
	}
	docs := idx.Docs()
	selectedID := strings.TrimSpace(r.Param("id", ""))
	if selectedID == "" && len(docs) > 0 {
		selectedID = docs[0].ID
	}

	items := make([]ui.ListItem, 0, len(docs))
	for _, doc := range docs {
		tone := ui.Sky
		badge := doc.Category
		if doc.Source == "custom_faq" {
			tone = ui.Lilac
			badge = "自定义"
		}
		items = append(items, ui.ListItem{
			Key:   doc.ID,
			Title: doc.Title,
			Text:  fmt.Sprintf("%s · %d 节", doc.FileName, len(doc.Sections)),
			Trail: ui.Nodes{ui.Tag{Text: badge, Tone: tone}},
		})
	}

	var detail ui.Nodes
	if doc, ok := idx.GetDocument(selectedID); ok {
		header := fmt.Sprintf("文档 ID：`%s` ｜ 分类：`%s` ｜ 来源：`%s`", doc.ID, doc.Category, doc.Source)
		if len(doc.Tags) > 0 {
			header += " ｜ 标签：" + strings.Join(doc.Tags, "、")
		}
		detail = ui.Nodes{
			ui.Heading{Text: doc.Title, Level: 2},
			ui.Text{Text: header, Style: "note"},
			ui.Markdown{Text: clipRunes(doc.RawBody, 12000), Reading: true},
		}
	} else {
		detail = ui.Nodes{
			ui.Empty{Title: "请选择一篇知识文档", Text: "从左侧列表选择任意文档即可预览正文。", Icon: "doc"},
		}
	}

	return ui.Nodes{
		ui.Split{
			ID:     "kb-docs-split",
			Narrow: "tabs",
			Panes: []ui.Pane{
				{
					Title: "文档目录",
					Width: ui.M,
					Children: ui.Nodes{
						ui.List{
							ID:       "kb-docs-list",
							Param:    "id",
							Selected: selectedID,
							Items:    items,
						},
					},
				},
				{
					Title:    "正文预览",
					Width:    ui.Fill,
					Children: detail,
				},
			},
		},
	}
}

func (a *PluginApp) renderFAQsPage(faqs []kb.CustomFAQ) ui.Nodes {
	form := ui.Container{
		Surface: "card",
		Children: ui.Nodes{
			ui.Heading{Text: "新增或更新自定义问答", Level: 2},
			ui.Text{
				Text:  "管理员补充的常见问题会保存在 MofuBot 插件存储中并立即参与全渠道检索。切勿写入订阅链接、密钥或个人隐私。",
				Style: "note",
			},
			ui.Form{
				ID:    "faq-upsert-form",
				Label: "保存自定义问答",
				Submit: &ui.Action{
					Do: "faq_save",
				},
				Children: ui.Nodes{
					ui.Field{
						Key:         "id",
						Kind:        "text",
						Label:       "条目 ID（可选）",
						Placeholder: "留空自动生成；填已有 ID 则覆盖更新",
					},
					ui.Field{
						Key:         "title",
						Kind:        "text",
						Label:       "问题标题",
						Placeholder: "例如：群内最新测试包下载地址在哪里？",
						Required:    true,
					},
					ui.Field{
						Key:         "tags",
						Kind:        "text",
						Label:       "关键词标签（逗号分隔，可选）",
						Placeholder: "例如：下载, 测试版, 安装",
					},
					ui.Field{
						Key:         "answer",
						Kind:        "long",
						Label:       "回答内容（支持 Markdown）",
						Placeholder: "填写清晰、准确的解答步骤与注意事项",
						Required:    true,
					},
				},
			},
		},
	}

	var listNode ui.Node
	if len(faqs) == 0 {
		listNode = ui.Empty{
			Title: "还没有自定义问答",
			Text:  "在上方表单新增条目，或由管理员在群聊使用 /arkfaq-add 标题 | 回答 快速录入。",
			Icon:  "edit",
		}
	} else {
		items := make([]ui.ListItem, 0, len(faqs))
		for _, faq := range faqs {
			items = append(items, ui.ListItem{
				Key:   faq.ID,
				Title: fmt.Sprintf("[%s] %s", faq.ID, faq.Title),
				Text:  clipRunes(faq.Answer, 180),
				Menu: []ui.MenuItem{
					{
						Label:  "删除",
						Icon:   "trash",
						Danger: true,
						Action: ui.Action{
							Do:   "faq_delete",
							Args: map[string]any{"id": faq.ID},
							Confirm: &ui.Confirm{
								Title:  "确认删除这条自定义问答？",
								Text:   faq.Title,
								Label:  "确认删除",
								Danger: true,
							},
						},
					},
				},
			})
		}
		listNode = ui.List{
			ID:    "kb-custom-faqs-list",
			Items: items,
		}
	}

	return ui.Nodes{
		ui.Stack{
			Gap: ui.L,
			Children: ui.Nodes{
				form,
				ui.Container{
					Surface: "card",
					Children: ui.Nodes{
						ui.Heading{Text: fmt.Sprintf("已收录自定义问答（%d）", len(faqs)), Level: 2},
						listNode,
					},
				},
			},
		},
	}
}

func (a *PluginApp) actAdminUI(ctx context.Context, r plugin.UIRequest) (ui.Reply, error) {
	switch r.Action {
	case "sync_now":
		st, err := a.reloadKnowledge(ctx)
		if err != nil {
			return ui.Reply{
				Reload: true,
				Toast: &ui.Toast{
					Text: fmt.Sprintf("外部源同步失败，已回退至 %s：%v", st.SourceDetail, err),
					Tone: ui.Danger,
				},
			}, nil
		}
		return ui.Reply{
			Reload: true,
			Toast: &ui.Toast{
				Text: fmt.Sprintf("同步完成：%d 篇文档、%d 条自定义问答（%s）", st.DocCount, st.CustomCount, st.SourceDetail),
				Tone: ui.Mint,
			},
		}, nil

	case "faq_save":
		a.mu.RLock()
		store := a.store
		hasStorage := a.hasStorage
		a.mu.RUnlock()
		if !hasStorage || store == nil {
			return ui.Reply{
				Toast: &ui.Toast{Text: "未授予 storage 权限，无法保存自定义问答", Tone: ui.Danger},
			}, nil
		}
		rawTags := strVal(r.Form["tags"])
		var tags []string
		for _, part := range strings.FieldsFunc(rawTags, func(ch rune) bool {
			return ch == ',' || ch == '，' || ch == '、'
		}) {
			if t := strings.TrimSpace(part); t != "" {
				tags = append(tags, t)
			}
		}
		saved, err := store.Upsert(ctx, kb.CustomFAQ{
			ID:        strVal(r.Form["id"]),
			Title:     strVal(r.Form["title"]),
			Tags:      tags,
			Answer:    strVal(r.Form["answer"]),
			UpdatedBy: r.Viewer.Name,
		})
		if err != nil {
			return ui.Reply{
				Toast: &ui.Toast{Text: "保存失败：" + err.Error(), Tone: ui.Danger},
			}, nil
		}
		if _, err := a.rebuildCustomFAQs(ctx); err != nil {
			return ui.Reply{
				Toast: &ui.Toast{Text: "刷新索引失败：" + err.Error(), Tone: ui.Danger},
			}, nil
		}
		return ui.Reply{
			Reload: true,
			Toast: &ui.Toast{
				Text: fmt.Sprintf("已保存自定义问答 [%s]", saved.ID),
				Tone: ui.Mint,
			},
		}, nil

	case "faq_delete":
		a.mu.RLock()
		store := a.store
		hasStorage := a.hasStorage
		a.mu.RUnlock()
		if !hasStorage || store == nil {
			return ui.Reply{
				Toast: &ui.Toast{Text: "未授予 storage 权限，无法删除自定义问答", Tone: ui.Danger},
			}, nil
		}
		id := strVal(r.Args["id"])
		if err := store.Delete(ctx, id); err != nil {
			return ui.Reply{
				Toast: &ui.Toast{Text: "删除失败：" + err.Error(), Tone: ui.Danger},
			}, nil
		}
		if _, err := a.rebuildCustomFAQs(ctx); err != nil {
			return ui.Reply{
				Toast: &ui.Toast{Text: "刷新索引失败：" + err.Error(), Tone: ui.Danger},
			}, nil
		}
		return ui.Reply{
			Reload: true,
			Toast: &ui.Toast{
				Text: fmt.Sprintf("已删除自定义问答 [%s]", id),
				Tone: ui.Mint,
			},
		}, nil

	default:
		return ui.Reply{}, nil
	}
}
