package kb

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/VOD-Studio/arkclash-mofubot-plugin/kbdata"
)

func TestSyncerLocalDirAndFallback(t *testing.T) {
	dir := t.TempDir()
	docPath := filepath.Join(dir, "01-local.md")
	content := "---\nid: local-test\ntitle: 本地热更新文档\ncategory: guide\n---\n\n## 测试节\n\n本地目录热更新生效。\n"
	if err := os.WriteFile(docPath, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	// README.md 应自动忽略，避免干扰知识检索。
	if err := os.WriteFile(filepath.Join(dir, "README.md"), []byte("# README\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	syncer := NewSyncer(kbdata.Files, nil)
	docs, source, _, err := syncer.Load(context.Background(), SyncConfig{
		Mode:     SourceLocalDir,
		LocalDir: dir,
	})
	if err != nil {
		t.Fatalf("加载本地目录失败: %v", err)
	}
	if source != SourceLocalDir || len(docs) != 1 || docs[0].ID != "local-test" {
		t.Fatalf("本地目录加载结果异常: source=%s docs=%+v", source, docs)
	}

	// 不存在的本地目录应返回错误但同时优雅回退内嵌知识库。
	fallbackDocs, fallbackSource, _, fbErr := syncer.Load(context.Background(), SyncConfig{
		Mode:     SourceLocalDir,
		LocalDir: filepath.Join(dir, "missing"),
	})
	if fbErr == nil {
		t.Fatal("缺失目录应返回同步告警错误")
	}
	if fallbackSource != SourceEmbedded || len(fallbackDocs) < 10 {
		t.Fatalf("期望回退到内嵌知识库，实际 source=%s len=%d", fallbackSource, len(fallbackDocs))
	}
}

func TestSyncerGitHubAndCacheFallback(t *testing.T) {
	failMode := false
	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if failMode {
			http.Error(w, "upstream down", http.StatusBadGateway)
			return
		}
		if r.Header.Get("Authorization") != "Bearer test-secret" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		switch {
		case strings.HasPrefix(r.URL.Path, "/repos/VOD-Studio/ArkClash/contents/docs/kb"):
			_ = json.NewEncoder(w).Encode([]githubContentItem{
				{Name: "README.md", Type: "file", Size: 10, DownloadURL: srv.URL + "/raw/README.md"},
				{Name: "01-remote.md", Type: "file", Size: 120, DownloadURL: srv.URL + "/raw/01-remote.md"},
			})
		case r.URL.Path == "/raw/01-remote.md":
			_, _ = w.Write([]byte("---\nid: remote-sync\ntitle: 远端文档\ncategory: guide\n---\n\n## 远端更新\n\nGitHub 同步内容。\n"))
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	syncer := NewSyncer(kbdata.Files, srv.Client())
	syncer.apiBase = srv.URL

	dataDir := t.TempDir()
	cfg := SyncConfig{
		Mode:        SourceGitHub,
		GitHubRepo:  "VOD-Studio/ArkClash",
		GitHubRef:   "main",
		GitHubPath:  "docs/kb",
		GitHubToken: "test-secret",
		DataDir:     dataDir,
	}

	docs, source, _, err := syncer.Load(context.Background(), cfg)
	if err != nil {
		t.Fatalf("GitHub 同步失败: %v", err)
	}
	if source != SourceGitHub || len(docs) != 1 || docs[0].ID != "remote-sync" {
		t.Fatalf("GitHub 同步结果异常: source=%s docs=%+v", source, docs)
	}

	// 模拟远端故障时，应优先回退到 data_dir/kb-cache 中的最近同步快照。
	failMode = true
	cachedDocs, cachedSource, detail, cacheErr := syncer.Load(context.Background(), cfg)
	if cacheErr == nil {
		t.Fatal("远端故障时应报告错误以便记录告警")
	}
	if cachedSource != SourceGitHub || len(cachedDocs) != 1 || !strings.Contains(detail, "缓存兜底") {
		t.Fatalf("期望使用本地缓存兜底，实际 source=%s detail=%q len=%d", cachedSource, detail, len(cachedDocs))
	}
}
