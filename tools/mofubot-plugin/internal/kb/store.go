package kb

import (
	"cmp"
	"context"
	"crypto/sha256"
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

// 目录使用带命名空间的文档 ID，后台使用裸键。不能丢弃非法字符后改写另一条问答。
func faqStorageKey(id string) (string, error) {
	key := strings.TrimPrefix(strings.ToLower(strings.TrimSpace(id)), faqDocPrefix)
	if key == "" || key != sanitizeID(key) {
		return "", fmt.Errorf("问答 ID 无效，请使用目录中的 FAQ ID")
	}
	return key, nil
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
	faq.UpdatedAt = time.Now().UTC().Format(time.RFC3339)

	var err error
	if strings.TrimSpace(faq.ID) == "" {
		// /arkfaq-add 按完整标题更新，不能用剥掉中文后的残余字符作键。
		sum := sha256.Sum256([]byte(faq.Title))
		faq.ID = fmt.Sprintf("faq-%x", sum[:16])
		err = customFAQCollection.Update(ctx, s.host, faq.ID, func(prev *CustomFAQ) error {
			if prev.Title != "" && prev.Title != faq.Title {
				return fmt.Errorf("该 ID 已用于其他标题，请在后台指定不同 ID")
			}
			*prev = faq
			return nil
		})
	} else {
		faq.ID, err = faqStorageKey(faq.ID)
		if err != nil {
			return CustomFAQ{}, err
		}
		err = customFAQCollection.Put(ctx, s.host, faq.ID, faq)
	}
	if err != nil {
		return CustomFAQ{}, fmt.Errorf("保存自定义 FAQ %q 失败: %w", faq.ID, err)
	}
	return faq, nil
}

// Delete 删除指定 ID 的自定义 FAQ。
func (s *FAQStore) Delete(ctx context.Context, id string) error {
	if s == nil || s.host == nil {
		return fmt.Errorf("宿主存储尚未初始化")
	}
	key, err := faqStorageKey(id)
	if err != nil {
		return err
	}
	if err := customFAQCollection.Delete(ctx, s.host, key); err != nil {
		return fmt.Errorf("删除自定义 FAQ %q 失败: %w", key, err)
	}
	return nil
}
