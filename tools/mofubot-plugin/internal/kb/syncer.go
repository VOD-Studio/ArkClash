package kb

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

const (
	maxDocBytes = 2 << 20 // 单篇知识文档上限 2 MiB，防止远端异常文件拖垮内存。
	maxDocFiles = 64
)

// Syncer 负责从内嵌资源、本地目录或 GitHub 仓库加载知识库文档，并支持缓存兜底。
type Syncer struct {
	embedded   fs.FS
	httpClient *http.Client
	apiBase    string // 默认 https://api.github.com，可在单测中替换为 httptest 地址。
}

// NewSyncer 创建知识库同步器。
func NewSyncer(embedded fs.FS, client *http.Client) *Syncer {
	if client == nil {
		client = &http.Client{Timeout: 15 * time.Second}
	}
	return &Syncer{
		embedded:   embedded,
		httpClient: client,
		apiBase:    "https://api.github.com",
	}
}

// LoadEmbedded 读取编译期内嵌的 Markdown 文档。
func (s *Syncer) LoadEmbedded() ([]Document, error) {
	entries, err := fs.ReadDir(s.embedded, ".")
	if err != nil {
		return nil, fmt.Errorf("读取内嵌知识目录失败: %w", err)
	}
	var docs []Document
	for _, entry := range entries {
		if entry.IsDir() || !isKBMarkdown(entry.Name()) {
			continue
		}
		data, err := fs.ReadFile(s.embedded, entry.Name())
		if err != nil {
			return nil, fmt.Errorf("读取内嵌文档 %s 失败: %w", entry.Name(), err)
		}
		docs = append(docs, ParseMarkdown(entry.Name(), string(data), SourceEmbedded))
	}
	sortDocuments(docs)
	return docs, nil
}

// Load按配置加载知识文档；若外部源拉取失败，会优先回退本地缓存，其次回退编译内嵌文档。
func (s *Syncer) Load(ctx context.Context, cfg SyncConfig) ([]Document, string, string, error) {
	mode := normalizeSyncMode(cfg.Mode)
	switch mode {
	case SourceLocalDir:
		docs, err := s.loadLocalDir(cfg.LocalDir)
		if err == nil && len(docs) > 0 {
			return docs, SourceLocalDir, cfg.LocalDir, nil
		}
		fallback, fbErr := s.LoadEmbedded()
		if fbErr != nil {
			return nil, "", "", fmt.Errorf("本地目录加载失败(%v)且内嵌回退失败: %w", err, fbErr)
		}
		return fallback, SourceEmbedded, "内嵌兜底（本地目录暂不可用）", err

	case SourceGitHub:
		docs, detail, err := s.syncGitHub(ctx, cfg)
		if err == nil && len(docs) > 0 {
			return docs, SourceGitHub, detail, nil
		}
		if cached, cErr := s.loadCacheDir(cfg.DataDir); cErr == nil && len(cached) > 0 {
			return cached, SourceGitHub, detail + "（本地缓存兜底）", err
		}
		fallback, fbErr := s.LoadEmbedded()
		if fbErr != nil {
			return nil, "", "", fmt.Errorf("GitHub 同步失败(%v)且内嵌回退失败: %w", err, fbErr)
		}
		return fallback, SourceEmbedded, "内嵌兜底（GitHub 同步失败）", err

	default:
		docs, err := s.LoadEmbedded()
		return docs, SourceEmbedded, "编译内嵌快照", err
	}
}

func (s *Syncer) loadLocalDir(dir string) ([]Document, error) {
	dir = strings.TrimSpace(dir)
	if dir == "" {
		return nil, fmt.Errorf("未填写本地知识库目录")
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, fmt.Errorf("读取本地目录 %s 失败: %w", dir, err)
	}
	var docs []Document
	for _, entry := range entries {
		if entry.IsDir() || !isKBMarkdown(entry.Name()) {
			continue
		}
		if len(docs) >= maxDocFiles {
			break
		}
		full := filepath.Join(dir, entry.Name())
		info, err := entry.Info()
		if err != nil || info.Size() > maxDocBytes {
			continue
		}
		data, err := os.ReadFile(full)
		if err != nil {
			return nil, fmt.Errorf("读取本地文档 %s 失败: %w", entry.Name(), err)
		}
		docs = append(docs, ParseMarkdown(entry.Name(), string(data), SourceLocalDir))
	}
	if len(docs) == 0 {
		return nil, fmt.Errorf("目录 %s 中未找到可索引的 Markdown 文档", dir)
	}
	sortDocuments(docs)
	return docs, nil
}

type githubContentItem struct {
	Name        string `json:"name"`
	Type        string `json:"type"`
	Size        int64  `json:"size"`
	DownloadURL string `json:"download_url"`
}

func (s *Syncer) syncGitHub(ctx context.Context, cfg SyncConfig) ([]Document, string, error) {
	repo := strings.Trim(strings.TrimSpace(cfg.GitHubRepo), "/")
	if parts := strings.Split(repo, "/"); len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		return nil, "", fmt.Errorf("GitHub 仓库格式无效，应为 owner/repo")
	}
	ref := firstNonEmpty(cfg.GitHubRef, "main")
	kbPath := strings.Trim(firstNonEmpty(cfg.GitHubPath, "docs/kb"), "/")
	detail := fmt.Sprintf("%s@%s/%s", repo, ref, kbPath)

	apiURL := fmt.Sprintf("%s/repos/%s/contents/%s?ref=%s",
		strings.TrimRight(s.apiBase, "/"),
		repo,
		escapeURLPath(kbPath),
		url.QueryEscape(ref),
	)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, apiURL, nil)
	if err != nil {
		return nil, detail, fmt.Errorf("构造 GitHub 请求失败: %w", err)
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "arkclash-mofubot-kb/1.0")
	if token := strings.TrimSpace(cfg.GitHubToken); token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}

	resp, err := s.httpClient.Do(req)
	if err != nil {
		return nil, detail, fmt.Errorf("请求 GitHub 目录失败: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, detail, fmt.Errorf("GitHub 目录接口返回 HTTP %d", resp.StatusCode)
	}

	var items []githubContentItem
	if err := json.NewDecoder(io.LimitReader(resp.Body, 2<<20)).Decode(&items); err != nil {
		return nil, detail, fmt.Errorf("解析 GitHub 目录 JSON 失败: %w", err)
	}

	var docs []Document
	rawFiles := make(map[string][]byte, len(items))
	for _, item := range items {
		if item.Type != "file" || !isKBMarkdown(item.Name) || item.DownloadURL == "" {
			continue
		}
		if item.Size > maxDocBytes || len(docs) >= maxDocFiles {
			continue
		}
		safeName := filepath.Base(item.Name)
		if safeName != item.Name || strings.Contains(safeName, "..") {
			continue
		}
		data, err := s.downloadRaw(ctx, item.DownloadURL, cfg.GitHubToken)
		if err != nil {
			return nil, detail, fmt.Errorf("下载 %s 失败: %w", safeName, err)
		}
		docs = append(docs, ParseMarkdown(safeName, string(data), SourceGitHub))
		rawFiles[safeName] = data
	}
	if len(docs) == 0 {
		return nil, detail, fmt.Errorf("远端目录 %s 未包含可索引 Markdown 文档", detail)
	}
	sortDocuments(docs)
	_ = s.writeCacheDir(cfg.DataDir, rawFiles)
	return docs, detail, nil
}

func (s *Syncer) downloadRaw(ctx context.Context, rawURL, token string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "arkclash-mofubot-kb/1.0")
	if t := strings.TrimSpace(token); t != "" {
		req.Header.Set("Authorization", "Bearer "+t)
	}
	resp, err := s.httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	return io.ReadAll(io.LimitReader(resp.Body, maxDocBytes+1))
}

func (s *Syncer) writeCacheDir(dataDir string, files map[string][]byte) error {
	if strings.TrimSpace(dataDir) == "" {
		return nil
	}
	cacheDir := filepath.Join(dataDir, "kb-cache")
	if err := os.MkdirAll(cacheDir, 0o700); err != nil {
		return err
	}
	existing, _ := os.ReadDir(cacheDir)
	for _, e := range existing {
		if !e.IsDir() && strings.HasSuffix(strings.ToLower(e.Name()), ".md") {
			_ = os.Remove(filepath.Join(cacheDir, e.Name()))
		}
	}
	for name, data := range files {
		if err := os.WriteFile(filepath.Join(cacheDir, filepath.Base(name)), data, 0o600); err != nil {
			return err
		}
	}
	return nil
}

func (s *Syncer) loadCacheDir(dataDir string) ([]Document, error) {
	if strings.TrimSpace(dataDir) == "" {
		return nil, fmt.Errorf("未配置数据目录")
	}
	docs, err := s.loadLocalDir(filepath.Join(dataDir, "kb-cache"))
	if err != nil {
		return nil, err
	}
	for i := range docs {
		docs[i].Source = SourceGitHub
		for j := range docs[i].Sections {
			docs[i].Sections[j].Source = SourceGitHub
		}
	}
	return docs, nil
}

func isKBMarkdown(name string) bool {
	lower := strings.ToLower(filepath.Base(name))
	if !strings.HasSuffix(lower, ".md") {
		return false
	}
	// 索引页与行为技能文件不参与正文片段检索，避免挤占具体问答排名。
	return lower != "readme.md" && lower != "mofubot-skill.md"
}

func normalizeSyncMode(mode string) string {
	switch strings.ToLower(strings.TrimSpace(mode)) {
	case SourceLocalDir:
		return SourceLocalDir
	case SourceGitHub:
		return SourceGitHub
	default:
		return SourceEmbedded
	}
}

func escapeURLPath(p string) string {
	parts := strings.Split(path.Clean("/"+p), "/")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if part == "" {
			continue
		}
		out = append(out, url.PathEscape(part))
	}
	return strings.Join(out, "/")
}

func sortDocuments(docs []Document) {
	slices.SortFunc(docs, func(a, b Document) int {
		if c := strings.Compare(a.FileName, b.FileName); c != 0 {
			return c
		}
		return strings.Compare(a.ID, b.ID)
	})
}
