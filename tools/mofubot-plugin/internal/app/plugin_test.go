package app_test

import (
	"context"
	"io/fs"
	"strings"
	"testing"
	"time"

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

func TestFAQTitlesRemainDistinctAcrossReload(t *testing.T) {
	s := plugintest.Start(t, app.New(kbdata.Files), plugintest.Options{})
	ctx := t.Context()
	admin := plugin.Scope{Admin: true}
	entries := []struct{ title, answer string }{
		{"如何签名", "签名指南"},
		{"如何测速", "测速指南"},
		{"VPN 连接失败", "排查连接"},
		{"VPN 无法启动", "排查启动"},
	}
	if _, err := s.Command(ctx, admin, "arkfaq-add", "如何签名 | 旧回答"); err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		res, err := s.Command(ctx, admin, "arkfaq-add", entry.title+" | "+entry.answer)
		if err != nil || !strings.Contains(res.Text, "已收录") {
			t.Fatalf("保存 %s：%s, %v", entry.title, res.Text, err)
		}
	}
	if _, err := s.Command(ctx, admin, "arksync", ""); err != nil {
		t.Fatal(err)
	}
	list, err := s.Tool(ctx, admin, "arkclash_manage_faq", map[string]string{"action": "list"})
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		doc, err := s.Tool(ctx, admin, "arkclash_get_doc", map[string]string{"doc_id": entry.title})
		if err != nil || strings.Count(list.Text, entry.title) != 1 || !strings.Contains(doc.Text, entry.answer) {
			t.Fatalf("%s 的最新回答未唯一保留：%s, %s, %v", entry.title, list.Text, doc.Text, err)
		}
	}
}

func TestFAQCatalogIDTargetsOnlyTheListedEntry(t *testing.T) {
	s := plugintest.Start(t, app.New(kbdata.Files), plugintest.Options{})
	ctx := t.Context()
	admin := plugin.Scope{Admin: true}
	for _, id := range []string{"vpn", "faqvpn", "faq:vpn"} {
		_, err := s.Tool(ctx, admin, "arkclash_manage_faq", map[string]string{
			"action": "upsert", "id": id, "title": "条目 " + id, "answer": "说明",
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	catalog, err := s.Command(ctx, admin, "arktopics", "")
	if err != nil || !strings.Contains(catalog.Text, "`faq:vpn`：条目 faq:vpn") {
		t.Fatalf("按目录 ID 更新失败：%s, %v", catalog.Text, err)
	}
	if _, err := s.Command(ctx, admin, "arkfaq-del", "faq:vpn"); err != nil {
		t.Fatal(err)
	}
	list, err := s.Tool(ctx, admin, "arkclash_manage_faq", map[string]string{"action": "list"})
	if err != nil || strings.Contains(list.Text, "[vpn]") || !strings.Contains(list.Text, "[faqvpn] 条目 faqvpn") {
		t.Fatalf("按目录 ID 删除了错误条目：%s, %v", list.Text, err)
	}
}

func TestFAQReadFailureKeepsSearchableSnapshot(t *testing.T) {
	p := app.New(kbdata.Files)
	var host *plugin.Host
	initPlugin := p.Init
	p.Init = func(ctx context.Context, h *plugin.Host, params plugin.InitializeParams) error {
		host = h
		return initPlugin(ctx, h, params)
	}
	s := plugintest.Start(t, p, plugintest.Options{})
	ctx := t.Context()
	admin := plugin.Scope{Admin: true}
	if _, err := s.Command(ctx, admin, "arkfaq-add", "备用线路 | 保留这条回答"); err != nil {
		t.Fatal(err)
	}

	// 经宿主写入类型不兼容的记录，让整页 FAQ 解码失败，文档源仍然可用。
	bad := plugin.Collection[string]{Name: "custom_faqs", Scope: plugin.PerPlugin}
	if err := bad.Put(ctx, host, "broken", "格式错误"); err != nil {
		t.Fatal(err)
	}
	if err := s.FireSchedule(ctx, plugin.ScheduleFireParams{ID: "kb-auto-sync"}); err == nil {
		t.Fatal("定时同步应向宿主报告读取失败")
	}
	res, err := s.Command(ctx, admin, "arksync", "")
	if err != nil || !strings.Contains(res.Text, "保留原索引") {
		t.Fatalf("手动同步未提示保留原索引：%s, %v", res.Text, err)
	}
	viewer := plugin.Viewer{Audience: plugin.ForAdmin, Admin: true}
	reply, err := s.Act(ctx, plugin.UIRequest{UI: "arkclash-kb", Viewer: viewer, Action: "sync_now"})
	if err != nil || reply.Toast == nil || !strings.Contains(reply.Toast.Text, "保留原索引") {
		t.Fatalf("后台没有提示同步异常：%+v, %v", reply, err)
	}
	search, err := s.Tool(ctx, admin, "arkclash_search", map[string]string{"query": "备用线路", "category": "custom-faq"})
	if err != nil || !strings.Contains(search.Text, "保留这条回答") {
		t.Fatalf("读取失败后旧问答不可检索：%s, %v", search.Text, err)
	}
	if err := bad.Delete(ctx, host, "broken"); err != nil {
		t.Fatal(err)
	}
	if err := s.FireSchedule(ctx, plugin.ScheduleFireParams{ID: "kb-auto-sync"}); err != nil {
		t.Fatal(err)
	}
	health, err := s.Health(ctx)
	if err != nil || len(health) == 0 || !health[0].OK {
		t.Fatalf("恢复后知识库不可用：%+v, %v", health, err)
	}
	for _, item := range health {
		if !item.OK {
			t.Errorf("成功同步后仍有告警：%+v", item)
		}
	}
}

type gatedDocs struct {
	fs.FS
	pause   chan struct{}
	reading chan struct{}
	resume  chan struct{}
}

func (d gatedDocs) ReadDir(name string) ([]fs.DirEntry, error) {
	select {
	case <-d.pause:
		close(d.reading)
		<-d.resume
	default:
	}
	return fs.ReadDir(d.FS, name)
}

func TestSlowSyncKeepsFAQAddedWhileLoadingDocuments(t *testing.T) {
	docs := gatedDocs{kbdata.Files, make(chan struct{}, 1), make(chan struct{}), make(chan struct{})}
	s := plugintest.Start(t, app.New(docs), plugintest.Options{})
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	docs.pause <- struct{}{}
	done := make(chan error, 1)
	go func() { done <- s.FireSchedule(ctx, plugin.ScheduleFireParams{ID: "kb-auto-sync"}) }()
	select {
	case <-docs.reading:
	case <-ctx.Done():
		close(docs.resume)
		t.Fatal(ctx.Err())
	}
	admin := plugin.Scope{Admin: true}
	add, err := s.Command(ctx, admin, "arkfaq-add", "同步期间新增 | 最新回答")
	close(docs.resume)
	if err != nil || !strings.Contains(add.Text, "已收录") {
		t.Fatalf("同步期间不能新增：%s, %v", add.Text, err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	doc, err := s.Tool(ctx, admin, "arkclash_get_doc", map[string]string{"doc_id": "同步期间新增"})
	if err != nil || !strings.Contains(doc.Text, "最新回答") {
		t.Fatalf("旧快照覆盖新问答：%s, %v", doc.Text, err)
	}
}
