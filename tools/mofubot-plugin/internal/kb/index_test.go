package kb_test

import (
	"strings"
	"testing"

	"github.com/VOD-Studio/arkclash-mofubot-plugin/internal/kb"
	"github.com/VOD-Studio/arkclash-mofubot-plugin/kbdata"
)

func TestParseMarkdownPreservesCodeFences(t *testing.T) {
	raw := `---
id: sample-doc
title: 示例文档
category: guide
tags: [安装, 签名]
aliases: [签包]
---

# 示例文档

## 第一节

正文说明。

` + "```sh\n# 这是注释不是标题\n## 也不是二级标题\necho ok\n```" + `

### 子节

子节内容。
`
	doc := kb.ParseMarkdown("sample.md", raw, kb.SourceEmbedded)
	if doc.ID != "sample-doc" || doc.Title != "示例文档" || doc.Category != "guide" {
		t.Fatalf("元数据解析错误: %+v", doc)
	}
	if len(doc.Sections) != 2 {
		t.Fatalf("期望 2 个章节（跳过代码块内 #），实际得到 %d: %+v", len(doc.Sections), doc.Sections)
	}
	if !strings.Contains(doc.Sections[0].Content, "## 也不是二级标题") {
		t.Fatalf("代码块内容不应被误切分: %s", doc.Sections[0].Content)
	}
	if doc.Sections[1].Heading != "第一节 / 子节" {
		t.Fatalf("期望二级/三级组合标题，实际: %q", doc.Sections[1].Heading)
	}
}

func TestEmbeddedKnowledgeSearchQuality(t *testing.T) {
	syncer := kb.NewSyncer(kbdata.Files, nil)
	docs, err := syncer.LoadEmbedded()
	if err != nil {
		t.Fatalf("加载内嵌知识库失败: %v", err)
	}
	if len(docs) < 10 {
		t.Fatalf("期望至少 10 篇内嵌知识文档，实际 %d", len(docs))
	}

	idx := kb.NewIndex(docs, nil)

	cases := []struct {
		name       string
		query      string
		errorFocus bool
		wantDocID  string
		wantSubstr string
	}{
		{
			name:       "错误码9568289精准置顶",
			query:      "安装报错 9568289 怎么办",
			errorFocus: true,
			wantDocID:  "troubleshooting-and-errors",
			wantSubstr: "USE_FRAUD_APP_PICKER",
		},
		{
			name:       "错误码2300023订阅下载",
			query:      "2300023",
			errorFocus: true,
			wantDocID:  "troubleshooting-and-errors",
			wantSubstr: "maxLimit",
		},
		{
			name:       "划掉多任务断连",
			query:      "划掉后台界面 VPN 就断连怎么解决",
			errorFocus: true,
			wantDocID:  "troubleshooting-and-errors",
			wantSubstr: "0.7.5-beta.1",
		},
		{
			name:       "MITM根证书与抓包",
			query:      "MITM 抓包怎么装根证书",
			wantDocID:  "mitm-scripts-and-capture",
			wantSubstr: "mitm-ca.key",
		},
		{
			name:       "通用包与平板专用包区别",
			query:      "平板 2in1 专用包和通用包有什么区别",
			wantDocID:  "overview-and-glossary",
			wantSubstr: "tablet-2in1",
		},
		{
			name:       "Tailscale登录方法",
			query:      "Tailscale 节点怎么登录 MagicDNS",
			wantDocID:  "profiles-proxies-and-tailscale",
			wantSubstr: "ts://",
		},
		{
			name:       "Mahoro Rust内核与平台陷阱",
			query:      "musl initial-exec TLS rustix auxv",
			wantDocID:  "developer-build-pitfalls-and-releases",
			wantSubstr: "use-libc-auxv",
		},
		{
			name:       "自定义FAQ合并检索",
			query:      "混合端口 7890 被占用还能连 VPN 吗",
			errorFocus: true,
			wantDocID:  "troubleshooting-and-errors",
			wantSubstr: "mixed_port_skipped",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			hits := idx.Search(tc.query, kb.SearchOptions{
				Limit:      3,
				ErrorFocus: tc.errorFocus,
			})
			if len(hits) == 0 {
				t.Fatalf("查询 %q 未命中任何结果", tc.query)
			}
			matchedDoc := false
			matchedSubstr := false
			for _, h := range hits {
				if h.Section.DocID == tc.wantDocID {
					matchedDoc = true
				}
				if strings.Contains(h.Section.Content, tc.wantSubstr) {
					matchedSubstr = true
				}
			}
			if !matchedDoc {
				t.Errorf("查询 %q 前 3 命中未包含预期文档 %s，实际 Top1=%s(%s, %.2f)",
					tc.query, tc.wantDocID, hits[0].Section.DocID, hits[0].Section.Heading, hits[0].Score)
			}
			if !matchedSubstr {
				t.Errorf("查询 %q 前 3 命中正文中未出现关键信息 %q", tc.query, tc.wantSubstr)
			}
		})
	}
}

func TestLooksRelevantToArkClash(t *testing.T) {
	shouldMatch := []string{
		"ArkClash 怎么导入订阅？",
		"安装报 9568289 怎么修",
		"鸿蒙上划掉后台就掉线怎么办？",
		"Mahoro 内核支持 MITM 抓包吗",
	}
	for _, msg := range shouldMatch {
		if !kb.LooksRelevantToArkClash(msg) {
			t.Errorf("期望判定为 ArkClash 相关：%q", msg)
		}
	}

	shouldIgnore := []string{
		"今天中午吃什么呀",
		"哈哈哈哈笑死我了",
		"周末去爬山吗",
	}
	for _, msg := range shouldIgnore {
		if kb.LooksRelevantToArkClash(msg) {
			t.Errorf("日常闲聊不应触发上下文注入：%q", msg)
		}
	}
}
