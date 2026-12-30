// Package kb 提供 ArkClash 知识库的解析、混合检索、多源热更新与自定义 FAQ 持久化能力。
package kb

import (
	"errors"
	"time"
)

// 领域哨兵错误，供上层应用转换为清晰的用户提示。
var (
	ErrNotFound     = errors.New("未找到匹配的知识文档")
	ErrInvalidFAQ   = errors.New("自定义问答标题与正文不能为空")
	ErrSyncDisabled = errors.New("当前为静态内嵌模式，未配置外部同步源")
)

// 知识来源模式。
const (
	SourceEmbedded = "embedded"
	SourceLocalDir = "local_dir"
	SourceGitHub   = "github"
)

// Document 表示一篇解析后的结构化 Markdown 知识文档。
type Document struct {
	ID       string
	FileName string
	Title    string
	Category string
	Audience string
	Tags     []string
	Aliases  []string
	Updated  string
	Source   string // embedded | local_dir | github | custom_faq
	RawBody  string
	Sections []Section
}

// Section 是按 Markdown 二/三级标题切分的最小检索单元。
type Section struct {
	DocID    string
	DocTitle string
	FileName string
	Category string
	Heading  string
	Anchor   string
	Tags     []string
	Aliases  []string
	Content  string
	Source   string
	IsCustom bool
}

// CustomFAQ 表示管理员在 MofuBot 后台或群内补充的自定义问答条目。
type CustomFAQ struct {
	ID        string   `json:"id"`
	Title     string   `json:"title"`
	Category  string   `json:"category"`
	Tags      []string `json:"tags,omitempty"`
	Answer    string   `json:"answer"`
	UpdatedBy string   `json:"updated_by,omitempty"`
	UpdatedAt string   `json:"updated_at"` // RFC3339
}

// SearchOptions 控制知识检索的过滤与截断参数。
type SearchOptions struct {
	Category   string
	Limit      int
	ErrorFocus bool
}

// SearchHit 表示一条带相关度得分与匹配原因的检索命中。
type SearchHit struct {
	Section      Section
	Score        float64
	MatchedTerms []string
	Excerpt      string
}

// SyncConfig 定义外部知识源的同步配置。
type SyncConfig struct {
	Mode        string // embedded | local_dir | github
	LocalDir    string
	GitHubRepo  string // 形如 VOD-Studio/ArkClash
	GitHubRef   string // 分支或 tag，默认 main
	GitHubPath  string // 仓库内目录，默认 docs/kb
	GitHubToken string // 私有仓库访问令牌，禁止写入日志
	DataDir     string // MofuBot 分配的插件数据目录，用于缓存远端同步结果
}

// SyncStatus 记录当前生效的知识库来源与最近一次同步情况。
type SyncStatus struct {
	Mode          string
	ActiveSource  string
	DocCount      int
	SectionCount  int
	CustomCount   int
	LastSyncAt    time.Time
	LastSyncError string
	SourceDetail  string
}
