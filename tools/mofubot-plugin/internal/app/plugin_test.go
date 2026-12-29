package app_test

import (
	"context"
	"strings"
	"testing"

	"github.com/VOD-Studio/arkclash-mofubot-plugin/internal/app"
	"github.com/VOD-Studio/arkclash-mofubot-plugin/kbdata"
	"github.com/VOD-Studio/mofubot/sdk/plugin"
	"github.com/VOD-Studio/mofubot/sdk/plugin/plugintest"
)

func TestPluginEndToEndWithMofuBotProtocol(t *testing.T) {
	p := app.New(kbdata.Files)
	session := plugintest.Start(t, p, plugintest.Options{
		Config: map[string]any{
			"sync_mode":              "embedded",
			"auto_context":           true,
			"context_max_hits":       3,
			"use_models_for_command": false,
		},
	})

	ctx := context.Background()
	userScope := plugin.Scope{
		SiteID:   "site-1",
		Channel:  "qq",
		Platform: "qq",
		Owner:    "room:arkclash",
		Speaker:  "user-1",
		UserName: "测试用户",
		Room:     true,
		RoomID:   "arkclash",
	}
	adminScope := plugin.Scope{
		SiteID:   "site-1",
		Channel:  "telegram",
		Platform: "telegram",
		Owner:    "user-admin",
		Speaker:  "user-admin",
		UserName: "管理员",
		Admin:    true,
	}

	// 1. 工具检索：报错码与常规查询。
	errRes, err := session.Tool(ctx, userScope, "arkclash_lookup_error", map[string]any{
		"symptom": "9568289",
	})
	if err != nil {
		t.Fatalf("arkclash_lookup_error 调用失败: %v", err)
	}
	if !strings.Contains(errRes.Text, "USE_FRAUD_APP_PICKER") || !strings.Contains(errRes.Text, "脱敏") {
		t.Fatalf("报错诊断结果缺少关键排查信息或脱敏提醒:\n%s", errRes.Text)
	}

	searchRes, err := session.Tool(ctx, userScope, "arkclash_search", map[string]any{
		"query": "Mahoro Rust 内核 MITM",
		"limit": 3,
	})
	if err != nil {
		t.Fatalf("arkclash_search 调用失败: %v", err)
	}
	if !strings.Contains(searchRes.Text, "MITM") {
		t.Fatalf("综合检索未命中 MITM:\n%s", searchRes.Text)
	}

	docRes, err := session.Tool(ctx, userScope, "arkclash_get_doc", map[string]any{
		"doc_id":  "overview-and-glossary",
		"section": "术语表",
	})
	if err != nil {
		t.Fatalf("arkclash_get_doc 调用失败: %v", err)
	}
	if !strings.Contains(docRes.Text, "热切换") {
		t.Fatalf("文档按节读取结果不符合预期:\n%s", docRes.Text)
	}

	// 2. 斜杠命令（零模型开销模式）。
	cmdRes, err := session.Command(ctx, userScope, "arkkb", "2300023")
	if err != nil {
		t.Fatalf("/arkkb 执行失败: %v", err)
	}
	if !strings.Contains(cmdRes.Text, "2300023") {
		t.Fatalf("/arkkb 输出未包含 2300023:\n%s", cmdRes.Text)
	}

	// 3. 管理员新增自定义 FAQ 后，普通用户立即可搜到。
	addRes, err := session.Command(ctx, adminScope, "arkfaq-add", "群内测试通道 | 在关于页切换更新通道为预发布，也可前往 GitHub Releases 获取最新 beta。")
	if err != nil {
		t.Fatalf("/arkfaq-add 执行失败: %v", err)
	}
	if !strings.Contains(addRes.Text, "已收录自定义问答") {
		t.Fatalf("/arkfaq-add 返回异常: %s", addRes.Text)
	}

	customSearch, err := session.Tool(ctx, userScope, "arkclash_search", map[string]any{
		"query": "群内测试通道",
	})
	if err != nil {
		t.Fatalf("检索自定义 FAQ 失败: %v", err)
	}
	if !strings.Contains(customSearch.Text, "管理员自定义 FAQ") {
		t.Fatalf("新增自定义 FAQ 未立即可检索:\n%s", customSearch.Text)
	}

	// 4. Context 钩子：ArkClash 强相关消息注入上下文，无关闲聊返回空。
	askScope := userScope
	askScope.Text = "我用鸿蒙手机安装 ArkClash 报错 9568289 怎么解决？"
	askScope.CleanText = askScope.Text
	injected, err := session.Context(ctx, askScope)
	if err != nil {
		t.Fatalf("context 钩子失败: %v", err)
	}
	if !strings.Contains(injected, "ArkClash 知识库参考") || !strings.Contains(injected, "9568289") {
		t.Fatalf("context 钩子未注入预期知识:\n%s", injected)
	}

	chatScope := userScope
	chatScope.Text = "今晚吃火锅还是烧烤？"
	chatScope.CleanText = chatScope.Text
	emptyCtx, err := session.Context(ctx, chatScope)
	if err != nil {
		t.Fatalf("无关消息调用 context 钩子失败: %v", err)
	}
	if emptyCtx != "" {
		t.Fatalf("日常闲聊不应注入知识库上下文，实际注入: %s", emptyCtx)
	}

	// 5. 健康检查。
	health, err := session.Health(ctx)
	if err != nil || len(health) == 0 || !health[0].OK {
		t.Fatalf("健康检查异常: health=%+v err=%v", health, err)
	}

	// 6. 原生后台界面（ui.tree/1）：plugintest.Open/Act 会自动执行 ui.View.Check() 严格校验！
	adminViewer := plugin.Viewer{Audience: plugin.ForAdmin, Name: "Admin", Admin: true}
	for _, route := range []plugin.Route{
		{Path: "/"},
		{Path: "/", Query: map[string]string{"q": "9568289"}},
		{Path: "/docs"},
		{Path: "/docs", Query: map[string]string{"id": "mitm-scripts-and-capture"}},
		{Path: "/faqs"},
	} {
		view, err := session.Open(ctx, plugin.UIRequest{
			UI:     "arkclash-kb",
			Viewer: adminViewer,
			Lang:   "zh",
			Route:  route,
		})
		if err != nil {
			t.Fatalf("打开后台页面 %+v 失败（含 ui.Check 校验）: %v", route, err)
		}
		if len(view.Children) == 0 {
			t.Fatalf("后台页面 %+v 返回空子节点", route)
		}
	}

	// 表单保存与删除自定义 FAQ 的 UI Act 测试。
	saveReply, err := session.Act(ctx, plugin.UIRequest{
		UI:     "arkclash-kb",
		Viewer: adminViewer,
		Lang:   "zh",
		Route:  plugin.Route{Path: "/faqs"},
		Action: "faq_save",
		Form: map[string]any{
			"id":     "ui-test-faq",
			"title":  "后台测试问答",
			"tags":   "测试, 后台",
			"answer": "通过 ui.tree/1 后台页面新增的问答。",
		},
	})
	if err != nil || saveReply.Toast == nil || !strings.Contains(saveReply.Toast.Text, "ui-test-faq") {
		t.Fatalf("后台保存 FAQ 失败: reply=%+v err=%v", saveReply, err)
	}

	delReply, err := session.Act(ctx, plugin.UIRequest{
		UI:     "arkclash-kb",
		Viewer: adminViewer,
		Lang:   "zh",
		Route:  plugin.Route{Path: "/faqs"},
		Action: "faq_delete",
		Args:   map[string]any{"id": "ui-test-faq"},
	})
	if err != nil || delReply.Toast == nil || !strings.Contains(delReply.Toast.Text, "已删除") {
		t.Fatalf("后台删除 FAQ 失败: reply=%+v err=%v", delReply, err)
	}
}
