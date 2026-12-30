// Package app 装配 ArkClash 私有 MofuBot 插件的全部能力：工具、命令、上下文钩子、定时同步与后台管理页。
package app

import (
	"context"
	"fmt"
	"io/fs"
	"log"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/VOD-Studio/arkclash-mofubot-plugin/internal/kb"
	"github.com/VOD-Studio/mofubot/sdk/plugin"
)

const (
	scheduleSyncID   = "kb-auto-sync"
	minSyncMinutes   = 10
	defaultSyncHours = 6
)

// PluginApp 持有知识库索引快照、同步配置与 MofuBot 宿主句柄。
type PluginApp struct {
	syncer *kb.Syncer
	plugin *plugin.Plugin

	// 串行化读取 FAQ 到发布索引的过程，外部文档下载和读者不等待这把锁。
	indexMu            sync.Mutex
	mu                 sync.RWMutex
	host               *plugin.Host
	store              *kb.FAQStore
	cfg                runtimeConfig
	baseDocs           []kb.Document
	customFAQs         []kb.CustomFAQ
	index              *kb.Index
	status             kb.SyncStatus
	hasStorage         bool
	hasModels          bool
	hasSchedule        bool
	hasScheduleFeature bool
}

type runtimeConfig struct {
	sync                kb.SyncConfig
	autoContext         bool
	contextMaxHits      int
	syncIntervalMinutes int
	useModelsForCommand bool
}

// New 创建已注册全部能力的 ArkClash MofuBot 插件实例。
func New(embedded fs.FS) *plugin.Plugin {
	return NewWithSyncer(kb.NewSyncer(embedded, nil))
}

// NewWithSyncer 允许在测试中注入自定义 Syncer（例如指向本地 httptest GitHub 服务）。
func NewWithSyncer(syncer *kb.Syncer) *plugin.Plugin {
	a := &PluginApp{
		syncer: syncer,
	}
	p := &plugin.Plugin{
		Init:       a.init,
		Tools:      a.buildTools(),
		Commands:   a.buildCommands(),
		Context:    a.contextHook,
		OnSchedule: a.onSchedule,
		Health:     a.healthCheck,
		UI:         a.buildUI(),
	}
	a.plugin = p
	return p
}

func (a *PluginApp) init(ctx context.Context, h *plugin.Host, p plugin.InitializeParams) error {
	cfg := parseConfig(p.Config, p.DataDir)
	hasStorage := slices.Contains(p.Granted, plugin.PermissionStorage)
	hasModels := slices.Contains(p.Granted, plugin.PermissionModels)
	hasSchedule := slices.Contains(p.Granted, plugin.PermissionSchedule)
	hasScheduleFeature := slices.Contains(p.Features, plugin.FeatureSchedule)

	var store *kb.FAQStore
	var customFAQs []kb.CustomFAQ
	if h != nil && hasStorage {
		store = kb.NewFAQStore(h)
		if loaded, err := store.List(ctx); err == nil {
			customFAQs = loaded
		} else {
			log.Printf("arkclash-kb: 读取自定义 FAQ 失败（将暂以空列表启动）: %v", err)
		}
	}

	docs, activeSource, detail, syncErr := a.syncer.Load(ctx, cfg.sync)
	if len(docs) == 0 {
		return fmt.Errorf("初始化知识库失败: %w", syncErr)
	}

	idx := kb.NewIndex(docs, customFAQs)
	status := kb.SyncStatus{
		Mode:         cfg.sync.Mode,
		ActiveSource: activeSource,
		DocCount:     len(docs),
		SectionCount: idx.SectionCount(),
		CustomCount:  len(customFAQs),
		LastSyncAt:   time.Now().UTC(),
		SourceDetail: detail,
	}
	if syncErr != nil {
		status.LastSyncError = syncErr.Error()
		log.Printf("arkclash-kb: 外部源加载告警（已启用兜底）: %v", syncErr)
	}

	a.mu.Lock()
	a.host = h
	a.store = store
	a.cfg = cfg
	a.baseDocs = docs
	a.customFAQs = customFAQs
	a.index = idx
	a.status = status
	a.hasStorage = hasStorage
	a.hasModels = hasModels
	a.hasSchedule = hasSchedule
	a.hasScheduleFeature = hasScheduleFeature
	a.mu.Unlock()

	a.configureSchedule(ctx)
	return nil
}

func (a *PluginApp) configureSchedule(ctx context.Context) {
	a.mu.RLock()
	h := a.host
	canSched := a.hasSchedule && a.hasScheduleFeature
	mode := a.cfg.sync.Mode
	intervalMin := a.cfg.syncIntervalMinutes
	a.mu.RUnlock()

	if h == nil || !canSched {
		return
	}
	if mode == kb.SourceEmbedded || intervalMin <= 0 {
		_ = h.DeleteSchedule(ctx, plugin.ScheduleDeleteParams{ID: scheduleSyncID})
		return
	}
	intervalMin = max(intervalMin, minSyncMinutes)
	_, err := h.SetSchedule(ctx, plugin.ScheduleSpec{
		ID:              scheduleSyncID,
		Scope:           plugin.PerPlugin,
		Kind:            plugin.ScheduleInterval,
		IntervalSeconds: intervalMin * 60,
		Misfire:         plugin.MisfireSkip,
	})
	if err != nil {
		log.Printf("arkclash-kb: 注册定时同步失败: %v", err)
	}
}

func (a *PluginApp) onSchedule(ctx context.Context, p plugin.ScheduleFireParams) error {
	if p.ID != scheduleSyncID {
		return nil
	}
	_, err := a.reloadKnowledge(ctx)
	return err
}

func (a *PluginApp) reloadKnowledge(ctx context.Context) (kb.SyncStatus, error) {
	a.mu.RLock()
	cfg := a.cfg
	store := a.store
	a.mu.RUnlock()

	docs, activeSource, detail, syncErr := a.syncer.Load(ctx, cfg.sync)
	if len(docs) == 0 {
		return a.snapshotStatus(), fmt.Errorf("刷新知识库失败: %w", syncErr)
	}

	a.indexMu.Lock()
	defer a.indexMu.Unlock()
	customFAQs, err := store.List(ctx)
	if err != nil {
		err = fmt.Errorf("已保留原索引：%w", err)
		a.mu.Lock()
		a.status.LastSyncError = err.Error()
		status := a.status
		a.mu.Unlock()
		return status, err
	}
	idx := kb.NewIndex(docs, customFAQs)
	status := kb.SyncStatus{
		Mode:         cfg.sync.Mode,
		ActiveSource: activeSource,
		DocCount:     len(docs),
		SectionCount: idx.SectionCount(),
		CustomCount:  len(customFAQs),
		LastSyncAt:   time.Now().UTC(),
		SourceDetail: detail,
	}
	if syncErr != nil {
		status.LastSyncError = syncErr.Error()
	}

	a.mu.Lock()
	a.baseDocs = docs
	a.customFAQs = customFAQs
	a.index = idx
	a.status = status
	a.mu.Unlock()

	return status, syncErr
}

func (a *PluginApp) rebuildCustomFAQs(ctx context.Context) (kb.SyncStatus, error) {
	a.indexMu.Lock()
	defer a.indexMu.Unlock()
	a.mu.RLock()
	store := a.store
	hasStorage := a.hasStorage
	docs := a.baseDocs
	a.mu.RUnlock()

	if !hasStorage || store == nil {
		return a.snapshotStatus(), fmt.Errorf("尚未授予 storage 权限，无法保存自定义 FAQ")
	}
	customFAQs, err := store.List(ctx)
	if err != nil {
		return a.snapshotStatus(), err
	}

	idx := kb.NewIndex(docs, customFAQs)
	a.mu.Lock()
	a.customFAQs = customFAQs
	a.index = idx
	a.status.CustomCount = len(customFAQs)
	a.status.SectionCount = idx.SectionCount()
	status := a.status
	a.mu.Unlock()

	return status, nil
}

func (a *PluginApp) snapshot() (*kb.Index, kb.SyncStatus, runtimeConfig, []kb.CustomFAQ) {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return a.index, a.status, a.cfg, slices.Clone(a.customFAQs)
}

func (a *PluginApp) snapshotStatus() kb.SyncStatus {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return a.status
}

func (a *PluginApp) healthCheck(_ context.Context) []plugin.Health {
	st := a.snapshotStatus()
	items := []plugin.Health{
		{
			Name: "ArkClash 知识库索引",
			OK:   st.DocCount > 0 && st.SectionCount > 0,
			Note: fmt.Sprintf("已加载 %d 篇文档、%d 条自定义问答、共 %d 个检索章节（来源：%s）",
				st.DocCount, st.CustomCount, st.SectionCount, st.SourceDetail),
		},
	}
	if st.Mode != kb.SourceEmbedded || st.LastSyncError != "" {
		items = append(items, plugin.Health{
			Name: "知识库同步",
			OK:   st.LastSyncError == "",
			Note: st.LastSyncError,
		})
	}
	return items
}

func parseConfig(raw map[string]any, dataDir string) runtimeConfig {
	cfg := runtimeConfig{
		sync: kb.SyncConfig{
			Mode:       kb.SourceEmbedded,
			GitHubRepo: "VOD-Studio/ArkClash",
			GitHubRef:  "main",
			GitHubPath: "docs/kb",
			DataDir:    dataDir,
		},
		autoContext:         true,
		contextMaxHits:      3,
		syncIntervalMinutes: defaultSyncHours * 60,
		useModelsForCommand: true,
	}
	if raw == nil {
		return cfg
	}
	if v := strVal(raw["sync_mode"]); v != "" {
		cfg.sync.Mode = v
	}
	if v := strVal(raw["local_kb_dir"]); v != "" {
		cfg.sync.LocalDir = v
	}
	if v := strVal(raw["github_repo"]); v != "" {
		cfg.sync.GitHubRepo = v
	}
	if v := strVal(raw["github_ref"]); v != "" {
		cfg.sync.GitHubRef = v
	}
	if v := strVal(raw["github_path"]); v != "" {
		cfg.sync.GitHubPath = v
	}
	if v := strVal(raw["github_token"]); v != "" {
		cfg.sync.GitHubToken = v
	}
	if v, ok := raw["auto_context"].(bool); ok {
		cfg.autoContext = v
	}
	if v, ok := raw["use_models_for_command"].(bool); ok {
		cfg.useModelsForCommand = v
	}
	if n, ok := intVal(raw["context_max_hits"]); ok && n > 0 {
		cfg.contextMaxHits = min(n, 6)
	}
	if n, ok := intVal(raw["sync_interval_minutes"]); ok && n >= 0 {
		cfg.syncIntervalMinutes = n
	}
	return cfg
}

func strVal(v any) string {
	s, ok := v.(string)
	if !ok {
		return ""
	}
	return strings.TrimSpace(s)
}

func intVal(v any) (int, bool) {
	switch n := v.(type) {
	case int:
		return n, true
	case int64:
		return int(n), true
	case float64:
		return int(n), true
	default:
		return 0, false
	}
}
