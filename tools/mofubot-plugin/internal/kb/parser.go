package kb

import (
	"path/filepath"
	"strings"
)

// ParseMarkdown 解析带可选 YAML frontmatter 的 Markdown 文本并按 ## / ### 切分章节。
// 解析器刻意不引入重量级外部依赖，同时严格跳过代码块围栏内的 # 注释行。
func ParseMarkdown(fileName, raw, source string) Document {
	meta, body := splitFrontmatter(raw)
	base := strings.TrimSuffix(filepath.Base(fileName), filepath.Ext(fileName))
	doc := Document{
		ID:       firstNonEmpty(meta.scalar["id"], sanitizeID(base)),
		FileName: filepath.Base(fileName),
		Title:    meta.scalar["title"],
		Category: firstNonEmpty(meta.scalar["category"], "general"),
		Audience: firstNonEmpty(meta.scalar["audience"], "all"),
		Tags:     meta.list["tags"],
		Aliases:  meta.list["aliases"],
		Updated:  meta.scalar["updated"],
		Source:   source,
		RawBody:  strings.TrimSpace(body),
	}

	doc.Sections, doc.Title = splitSections(doc, body)
	if doc.Title == "" {
		doc.Title = doc.ID
	}
	return doc
}

const faqDocPrefix = "faq:"

// DocumentFromCustomFAQ 将管理员补充的自定义 FAQ 转为统一检索文档。
func DocumentFromCustomFAQ(faq CustomFAQ) Document {
	cat := firstNonEmpty(strings.TrimSpace(faq.Category), "custom-faq")
	sec := Section{
		DocID:    faqDocPrefix + faq.ID,
		DocTitle: faq.Title,
		FileName: "custom-faq/" + faq.ID,
		Category: cat,
		Heading:  faq.Title,
		Tags:     faq.Tags,
		Content:  strings.TrimSpace(faq.Answer),
		Source:   "custom_faq",
		IsCustom: true,
	}
	return Document{
		ID:       sec.DocID,
		FileName: sec.FileName,
		Title:    faq.Title,
		Category: cat,
		Audience: "all",
		Tags:     faq.Tags,
		Updated:  faq.UpdatedAt,
		Source:   "custom_faq",
		RawBody:  sec.Content,
		Sections: []Section{sec},
	}
}

type frontmatter struct {
	scalar map[string]string
	list   map[string][]string
}

func splitFrontmatter(raw string) (frontmatter, string) {
	fm := frontmatter{
		scalar: map[string]string{},
		list:   map[string][]string{},
	}
	normalized := strings.ReplaceAll(raw, "\r\n", "\n")
	normalized = strings.TrimPrefix(normalized, "\uFEFF")
	if !strings.HasPrefix(normalized, "---\n") {
		return fm, normalized
	}
	rest := normalized[4:]
	end := strings.Index(rest, "\n---\n")
	if end < 0 {
		if strings.HasSuffix(rest, "\n---") {
			end = len(rest) - 4
		} else {
			return fm, normalized
		}
	}
	header := rest[:end]
	body := rest[end+4:]
	body = strings.TrimPrefix(body, "\n")

	var currentListKey string
	for _, line := range strings.Split(header, "\n") {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		if strings.HasPrefix(trimmed, "- ") && currentListKey != "" {
			item := trimQuotes(strings.TrimSpace(trimmed[2:]))
			if item != "" {
				fm.list[currentListKey] = append(fm.list[currentListKey], item)
			}
			continue
		}
		colon := strings.IndexByte(trimmed, ':')
		if colon <= 0 {
			currentListKey = ""
			continue
		}
		key := strings.TrimSpace(trimmed[:colon])
		val := strings.TrimSpace(trimmed[colon+1:])
		if val == "" {
			currentListKey = key
			continue
		}
		currentListKey = ""
		if strings.HasPrefix(val, "[") && strings.HasSuffix(val, "]") {
			fm.list[key] = parseInlineList(val[1 : len(val)-1])
		} else {
			fm.scalar[key] = trimQuotes(val)
		}
	}
	return fm, body
}

func parseInlineList(inner string) []string {
	var out []string
	for _, part := range strings.Split(inner, ",") {
		item := trimQuotes(strings.TrimSpace(part))
		if item != "" {
			out = append(out, item)
		}
	}
	return out
}

func splitSections(doc Document, body string) ([]Section, string) {
	lines := strings.Split(body, "\n")
	docTitle := doc.Title
	var h2, h3 string
	var buf []string
	var sections []Section
	inFence := false

	flush := func() {
		text := strings.TrimSpace(strings.Join(buf, "\n"))
		buf = nil
		if text == "" {
			return
		}
		heading := buildHeading(docTitle, h2, h3)
		sections = append(sections, Section{
			DocID:    doc.ID,
			DocTitle: firstNonEmpty(docTitle, doc.ID),
			FileName: doc.FileName,
			Category: doc.Category,
			Heading:  heading,
			Anchor:   firstNonEmpty(h3, h2),
			Tags:     doc.Tags,
			Aliases:  doc.Aliases,
			Content:  text,
			Source:   doc.Source,
		})
	}

	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "```") || strings.HasPrefix(trimmed, "~~~") {
			inFence = !inFence
			buf = append(buf, line)
			continue
		}
		if !inFence {
			switch {
			case strings.HasPrefix(trimmed, "# "):
				title := strings.TrimSpace(trimmed[2:])
				if docTitle == "" {
					docTitle = title
				}
				continue
			case strings.HasPrefix(trimmed, "## "):
				flush()
				h2 = strings.TrimSpace(trimmed[3:])
				h3 = ""
				continue
			case strings.HasPrefix(trimmed, "### "):
				flush()
				h3 = strings.TrimSpace(trimmed[4:])
				continue
			}
		}
		buf = append(buf, line)
	}
	flush()

	// 若整篇文档没有 ##/### 分节，仍保留一篇完整章节确保可检索。
	if len(sections) == 0 && strings.TrimSpace(body) != "" {
		sections = append(sections, Section{
			DocID:    doc.ID,
			DocTitle: firstNonEmpty(docTitle, doc.ID),
			FileName: doc.FileName,
			Category: doc.Category,
			Heading:  firstNonEmpty(docTitle, doc.ID),
			Tags:     doc.Tags,
			Aliases:  doc.Aliases,
			Content:  strings.TrimSpace(body),
			Source:   doc.Source,
		})
	}
	return sections, docTitle
}

func buildHeading(docTitle, h2, h3 string) string {
	switch {
	case h2 != "" && h3 != "":
		return h2 + " / " + h3
	case h2 != "":
		return h2
	case h3 != "":
		return h3
	default:
		return docTitle
	}
}

func trimQuotes(s string) string {
	if len(s) >= 2 {
		if (s[0] == '"' && s[len(s)-1] == '"') || (s[0] == '\'' && s[len(s)-1] == '\'') {
			return s[1 : len(s)-1]
		}
	}
	return s
}

func sanitizeID(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	var b strings.Builder
	for _, r := range s {
		switch {
		case (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' || r == '_':
			b.WriteRune(r)
		case r == ' ' || r == '.':
			b.WriteByte('-')
		}
	}
	return strings.Trim(b.String(), "-")
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if strings.TrimSpace(v) != "" {
			return strings.TrimSpace(v)
		}
	}
	return ""
}
