package kb

import (
	"cmp"
	"context"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/VOD-Studio/mofubot/sdk/plugin"
)

var customFAQCollection = plugin.Collection[CustomFAQ]{
	Name:  "custom_faqs",
	Scope: plugin.PerPlugin,
}

// FAQStore 封装 MofuBot PerPlugin 存储，用于持久化管理员补充的自定义 FAQ。
type FAQStore struct {
	host *plugin.Host
}

// NewFAQStore 创建自定义问答存储访问器。
func NewFAQStore(host *plugin.Host) *FAQStore {
	return &FAQStore{host: host}
}

// List 读取全部已持久化的自定义 FAQ（按更新时间倒序）。
func (s *FAQStore) List(ctx context.Context) ([]CustomFAQ, error) {
	if s == nil || s.host == nil {
		return nil, nil
	}
	var out []CustomFAQ
	after := ""
	for {
		entries, next, err := customFAQCollection.List(ctx, s.host, "", after)
		if err != nil {
			return nil, fmt.Errorf("读取自定义 FAQ 失败: %w", err)
		}
		for _, entry := range entries {
			faq := entry.Value
			if faq.ID == "" {
				faq.ID = entry.Key
			}
			out = append(out, faq)
		}
		if next == "" {
			break
		}
		after = next
	}
	slices.SortFunc(out, func(a, b CustomFAQ) int {
		if c := cmp.Compare(b.UpdatedAt, a.UpdatedAt); c != 0 {
			return c
		}
		return cmp.Compare(a.ID, b.ID)
	})
	return out, nil
}

// Upsert 新增或更新一条自定义 FAQ，返回规范化后的条目。
func (s *FAQStore) Upsert(ctx context.Context, faq CustomFAQ) (CustomFAQ, error) {
	if s == nil || s.host == nil {
		return CustomFAQ{}, fmt.Errorf("宿主存储尚未初始化")
	}
	faq.Title = strings.TrimSpace(faq.Title)
	faq.Answer = strings.TrimSpace(faq.Answer)
	if faq.Title == "" || faq.Answer == "" {
		return CustomFAQ{}, ErrInvalidFAQ
	}
	faq.Category = firstNonEmpty(strings.TrimSpace(faq.Category), "custom-faq")
	faq.ID = sanitizeID(firstNonEmpty(faq.ID, faq.Title))
	if faq.ID == "" {
		faq.ID = fmt.Sprintf("faq-%d", time.Now().Unix())
	}
	faq.UpdatedAt = time.Now().UTC().Format(time.RFC3339)

	if err := customFAQCollection.Put(ctx, s.host, faq.ID, faq); err != nil {
		return CustomFAQ{}, fmt.Errorf("保存自定义 FAQ %q 失败: %w", faq.ID, err)
	}
	return faq, nil
}

// Delete 删除指定 ID 的自定义 FAQ。
func (s *FAQStore) Delete(ctx context.Context, id string) error {
	if s == nil || s.host == nil {
		return fmt.Errorf("宿主存储尚未初始化")
	}
	key := sanitizeID(id)
	if key == "" {
		return fmt.Errorf("请提供要删除的 FAQ ID")
	}
	if err := customFAQCollection.Delete(ctx, s.host, key); err != nil {
		return fmt.Errorf("删除自定义 FAQ %q 失败: %w", key, err)
	}
	return nil
}
