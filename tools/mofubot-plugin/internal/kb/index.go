package kb

import (
	"cmp"
	"math"
	"regexp"
	"slices"
	"strings"
	"unicode"
)

// domainSynonyms 覆盖用户口语与 ArkClash 官方术语/报错标识的映射，提升中英混杂检索召回。
var domainSynonyms = map[string][]string{
	"测速":         {"延迟测试", "带宽测试"},
	"ping":       {"延迟测试"},
	"分应用":        {"访问控制", "白名单", "黑名单"},
	"白名单":        {"访问控制"},
	"黑名单":        {"访问控制"},
	"应用选择器":      {"访问控制", "use_fraud_app_picker", "1017600002"},
	"签包":         {"签名", "hap-sign-tool", "p7b", "acl"},
	"自签":         {"签名", "tablet-2in1", "p7b", "acl"},
	"证书":         {"签名", "ca", "mitm"},
	"9568289":    {"acl", "use_fraud_app_picker", "keep_background_running_system", "p7b", "签名"},
	"2300023":    {"netstack", "maxlimit", "0.7.5-beta.1", "订阅"},
	"1017600002": {"访问控制", "antifraud", "应用选择器"},
	"7890":       {"eaddrinuse", "mixed_port_skipped", "混合端口", "局域网共享"},
	"端口冲突":       {"eaddrinuse", "mixed_port_skipped", "混合端口"},
	"杀后台":        {"后台保活", "计算任务", "taskkeeping", "回收"},
	"掉线":         {"后台保活", "断流", "停滞", "重连"},
	"断流":         {"停滞", "重连", "epoll", "后台保活"},
	"划掉":         {"adr-0062", "0.7.5-beta.1", "断连", "vpn"},
	"保活":         {"后台保活", "计算任务", "实况窗", "keep_background_running_system"},
	"抓包":         {"mitm", "har", "重放", "ca"},
	"解密":         {"mitm", "age", "ca"},
	"平板":         {"tablet-2in1", "tablet-pc", "专用包"},
	"电脑":         {"2in1", "tablet-2in1", "tablet-pc"},
	"pc":         {"2in1", "tablet-2in1", "tablet-pc"},
	"内核":         {"mahoro", "libclash", "rust", "mihomo"},
	"闪退":         {"崩溃", "core-crash", "运行事件", "日志"},
	"崩":          {"崩溃", "core-crash", "运行事件"},
	"备份":         {"云空间", "webdav", "zip", "恢复"},
	"日志":         {"运行事件", "脱敏", "诊断"},
	"脚本":         {"quickjs", "覆写", "main", "mitm"},
	"规则":         {"附加规则", "规则集", "命名出口"},
	"网速":         {"通知栏实时网速", "实况窗"},
	"卡片":         {"桌面服务卡片", "桌面卡片"},
	"flclash":    {"迁移", "覆写", "协议栈", "clash"},
}

// arkClashSignals 用于在 context 钩子中判断一条对话是否明确与 ArkClash 强相关。
var arkClashSignals = []string{
	"arkclash", "mahoro", "libclash", "9568289", "2300023", "1017600002",
	"mixed_port_skipped", "use_fraud_app_picker", "keep_background_running_system",
	"tablet-2in1", "tablet-pc", "hap-sign-tool", "arkclash.h", "clashvpnability",
	"护目镜", "面罩仪表盘", "计算任务保活", "脱敏导出", "命名出口", "小浣熊",
	"鸿蒙代理", "鸿蒙clash", "harmonyos", "鸿蒙", "实况窗", "保活", "覆写脚本",
	"热切换", "订阅导入", "age订阅", "tailscale", "mitm", "抓包", "规则集",
	"访问控制", "局域网共享", "桌面卡片", "运行事件", "节点异常提醒", "延迟测试",
	"p7b", "hdc install", "自签", "签包", "通用包", "专用包", "webdav", "云空间备份",
}

var (
	errorCodeRe = regexp.MustCompile(`(?i)\b(?:9568289|2300023|1017600002|140002|eaddrinuse|mixed_port_skipped|sigabrt|eacces|adr-\d{4}|v?0\.\d+\.\d+(?:-beta\.\d+)?)\b`)
	asciiWordRe = regexp.MustCompile(`[a-z0-9][a-z0-9._/-]{1,40}`)
)

type indexedSection struct {
	section      Section
	lowerTitle   string
	lowerHeading string
	lowerContent string
	lowerTags    string
	termFreq     map[string]int
	totalTerms   int
}

// Index 是内存中的混合检索索引（BM25 词频 + CJK 二元组 + 报错码与元数据加权）。
type Index struct {
	docs        []Document
	docByID     map[string]Document
	sections    []indexedSection
	docFreq     map[string]int
	avgLen      float64
	customCount int
}

// NewIndex 从官方文档与自定义 FAQ 构建只读快照索引。
func NewIndex(docs []Document, customFAQs []CustomFAQ) *Index {
	allDocs := make([]Document, 0, len(docs)+len(customFAQs))
	allDocs = append(allDocs, docs...)
	for _, faq := range customFAQs {
		allDocs = append(allDocs, DocumentFromCustomFAQ(faq))
	}

	idx := &Index{
		docs:        allDocs,
		docByID:     make(map[string]Document, len(allDocs)),
		docFreq:     make(map[string]int, 2048),
		customCount: len(customFAQs),
	}

	totalLen := 0
	for _, doc := range allDocs {
		idx.docByID[strings.ToLower(doc.ID)] = doc
		for _, sec := range doc.Sections {
			is := buildIndexedSection(sec)
			idx.sections = append(idx.sections, is)
			totalLen += is.totalTerms
			for term := range is.termFreq {
				idx.docFreq[term]++
			}
		}
	}
	if len(idx.sections) > 0 {
		idx.avgLen = float64(totalLen) / float64(len(idx.sections))
	}
	return idx
}

func buildIndexedSection(sec Section) indexedSection {
	lowerTitle := strings.ToLower(sec.DocTitle)
	lowerHeading := strings.ToLower(sec.Heading)
	lowerContent := strings.ToLower(sec.Content)
	lowerTags := strings.ToLower(strings.Join(append(slices.Clone(sec.Tags), sec.Aliases...), " "))

	tf := make(map[string]int, 64)
	addWeighted := func(text string, weight int) {
		for _, tok := range tokenize(text) {
			tf[tok] += weight
		}
	}
	addWeighted(lowerTitle, 3)
	addWeighted(lowerHeading, 4)
	addWeighted(lowerTags, 4)
	addWeighted(lowerContent, 1)

	total := 0
	for _, n := range tf {
		total += n
	}
	return indexedSection{
		section:      sec,
		lowerTitle:   lowerTitle,
		lowerHeading: lowerHeading,
		lowerContent: lowerContent,
		lowerTags:    lowerTags,
		termFreq:     tf,
		totalTerms:   max(total, 1),
	}
}

// Docs 返回索引中的全部文档元数据。
func (idx *Index) Docs() []Document {
	return slices.Clone(idx.docs)
}

// SectionCount 返回已索引章节总数。
func (idx *Index) SectionCount() int {
	return len(idx.sections)
}

// CustomCount 返回已索引的自定义 FAQ 数量。
func (idx *Index) CustomCount() int {
	return idx.customCount
}

// GetDocument 按 ID、文件名或标题模糊匹配返回整篇文档。
func (idx *Index) GetDocument(ref string) (Document, bool) {
	needle := strings.ToLower(strings.TrimSpace(ref))
	if needle == "" {
		return Document{}, false
	}
	if doc, ok := idx.docByID[needle]; ok {
		return doc, true
	}
	for _, doc := range idx.docs {
		base := strings.ToLower(strings.TrimSuffix(doc.FileName, ".md"))
		if base == needle || strings.ToLower(doc.FileName) == needle || strings.ToLower(doc.Title) == needle {
			return doc, true
		}
	}
	for _, doc := range idx.docs {
		if strings.Contains(strings.ToLower(doc.ID), needle) ||
			strings.Contains(strings.ToLower(doc.Title), needle) {
			return doc, true
		}
	}
	return Document{}, false
}

// Search 执行混合打分检索并按相关度降序返回命中的章节。
func (idx *Index) Search(query string, opts SearchOptions) []SearchHit {
	q := strings.TrimSpace(query)
	if q == "" || len(idx.sections) == 0 {
		return nil
	}
	limit := opts.Limit
	if limit <= 0 {
		limit = 5
	}
	limit = min(limit, 12)

	lowerQ := strings.ToLower(q)
	baseTokens := tokenize(lowerQ)
	expandedTokens := expandQueryTokens(lowerQ, baseTokens)
	errorCodes := extractErrorCodes(lowerQ)

	const (
		k1 = 1.5
		b  = 0.75
	)
	nDocs := float64(len(idx.sections))
	catFilter := strings.ToLower(strings.TrimSpace(opts.Category))

	hits := make([]SearchHit, 0, limit*2)
	for _, is := range idx.sections {
		if catFilter != "" && strings.ToLower(is.section.Category) != catFilter {
			continue
		}
		score := 0.0
		var matched []string
		seenMatch := map[string]bool{}
		recordMatch := func(t string) {
			if len(matched) < 8 && !seenMatch[t] {
				seenMatch[t] = true
				matched = append(matched, t)
			}
		}

		for tok, qWeight := range expandedTokens {
			tf := is.termFreq[tok]
			if tf == 0 {
				continue
			}
			df := float64(idx.docFreq[tok])
			idf := math.Log(1.0 + (nDocs-df+0.5)/(df+0.5))
			tfNorm := (float64(tf) * (k1 + 1.0)) / (float64(tf) + k1*(1.0-b+b*float64(is.totalTerms)/idx.avgLen))
			score += idf * tfNorm * qWeight
			recordMatch(tok)
		}

		// 完整短语与标题/标签直命中的强加权。
		if len([]rune(lowerQ)) >= 2 {
			if strings.Contains(is.lowerHeading, lowerQ) {
				score += 14.0
				recordMatch(lowerQ)
			}
			if strings.Contains(is.lowerTags, lowerQ) {
				score += 12.0
				recordMatch(lowerQ)
			}
			if strings.Contains(is.lowerContent, lowerQ) {
				score += 6.0
			}
		}

		// 错误码或特定 ADR/版本号精准命中时置顶。
		for _, code := range errorCodes {
			if strings.Contains(is.lowerHeading, code) || strings.Contains(is.lowerTags, code) {
				score += 24.0
				recordMatch(code)
			} else if strings.Contains(is.lowerContent, code) {
				score += 16.0
				recordMatch(code)
			}
		}

		if opts.ErrorFocus && strings.EqualFold(is.section.Category, "troubleshooting") {
			score *= 1.35
		}
		if is.section.IsCustom && score > 0 {
			score *= 1.15
		}
		if score <= 0.6 {
			continue
		}

		hits = append(hits, SearchHit{
			Section:      is.section,
			Score:        math.Round(score*100) / 100,
			MatchedTerms: matched,
			Excerpt:      buildExcerpt(is.section.Content, lowerQ, matched, 360),
		})
	}

	slices.SortFunc(hits, func(a, b SearchHit) int {
		if c := cmp.Compare(b.Score, a.Score); c != 0 {
			return c
		}
		return cmp.Compare(a.Section.DocID, b.Section.DocID)
	})
	return diversifyHits(hits, limit)
}

// diversifyHits 在保持高分优先的前提下避免单一长文档占满全部召回名额，提升跨主题问题的覆盖面。
func diversifyHits(sorted []SearchHit, limit int) []SearchHit {
	if len(sorted) <= limit {
		return sorted
	}
	perDocCap := 2
	if limit <= 2 {
		perDocCap = 1
	}
	picked := make([]SearchHit, 0, limit)
	deferred := make([]SearchHit, 0, len(sorted)-limit)
	docCount := make(map[string]int, limit)

	for _, h := range sorted {
		if len(picked) >= limit {
			break
		}
		if docCount[h.Section.DocID] < perDocCap {
			docCount[h.Section.DocID]++
			picked = append(picked, h)
		} else {
			deferred = append(deferred, h)
		}
	}
	for _, h := range deferred {
		if len(picked) >= limit {
			break
		}
		picked = append(picked, h)
	}
	return picked
}

// LooksRelevantToArkClash 判断一条普通聊天消息是否包含明确的 ArkClash 信号，
// 避免 context 钩子在无关日常闲聊里误注入知识库上下文。
func LooksRelevantToArkClash(text string) bool {
	lower := strings.ToLower(strings.TrimSpace(text))
	if lower == "" {
		return false
	}
	if len(extractErrorCodes(lower)) > 0 {
		return true
	}
	hits := 0
	for _, sig := range arkClashSignals {
		if strings.Contains(lower, sig) {
			if sig == "arkclash" || sig == "mahoro" || sig == "libclash" || sig == "护目镜" || sig == "面罩仪表盘" {
				return true
			}
			hits++
			if hits >= 2 {
				return true
			}
		}
	}
	// 单一高意图排错/配置词叠加疑问词时也视为相关。
	if hits == 1 && (strings.ContainsAny(lower, "?？") ||
		strings.Contains(lower, "怎么") ||
		strings.Contains(lower, "为什么") ||
		strings.Contains(lower, "报错") ||
		strings.Contains(lower, "失败") ||
		strings.Contains(lower, "不能") ||
		strings.Contains(lower, "无法") ||
		strings.Contains(lower, "支持")) {
		return true
	}
	return false
}

func extractErrorCodes(lower string) []string {
	matches := errorCodeRe.FindAllString(lower, -1)
	if len(matches) == 0 {
		return nil
	}
	seen := make(map[string]bool, len(matches))
	out := make([]string, 0, len(matches))
	for _, m := range matches {
		if !seen[m] {
			seen[m] = true
			out = append(out, m)
		}
	}
	return out
}

func expandQueryTokens(lowerQ string, base []string) map[string]float64 {
	weights := make(map[string]float64, len(base)*2)
	for _, tok := range base {
		w := 1.0
		if len([]rune(tok)) >= 2 {
			w = 1.35
		}
		if weights[tok] < w {
			weights[tok] = w
		}
	}
	for trigger, synonyms := range domainSynonyms {
		if strings.Contains(lowerQ, trigger) {
			for _, syn := range synonyms {
				for _, tok := range tokenize(strings.ToLower(syn)) {
					if weights[tok] < 0.75 {
						weights[tok] = 0.75
					}
				}
			}
		}
	}
	return weights
}

// tokenize 对中英混合文本切分：英文/数字按词元提取，中文连续片段同时提取二元组与核心单字。
func tokenize(lower string) []string {
	var tokens []string
	seen := make(map[string]bool, 32)
	push := func(tok string) {
		if tok == "" || isStopword(tok) || seen[tok] {
			return
		}
		seen[tok] = true
		tokens = append(tokens, tok)
	}

	for _, w := range asciiWordRe.FindAllString(lower, -1) {
		push(w)
		// 对带横线或斜杠的复合词（如 tablet-2in1、adr-0061）同步拆分细粒度子词。
		if strings.ContainsAny(w, "-_/.") {
			for _, part := range strings.FieldsFunc(w, func(r rune) bool {
				return r == '-' || r == '_' || r == '/' || r == '.'
			}) {
				if len(part) >= 2 {
					push(part)
				}
			}
		}
	}

	var hanRun []rune
	flushHan := func() {
		if len(hanRun) == 0 {
			return
		}
		if len(hanRun) == 1 {
			push(string(hanRun))
		} else {
			for i := 0; i < len(hanRun)-1; i++ {
				push(string(hanRun[i : i+2]))
			}
			// 长词片段同时补单字用于短词容错，二元组已在 expandQueryTokens 中获更高权重。
			for _, r := range hanRun {
				push(string(r))
			}
		}
		hanRun = hanRun[:0]
	}

	for _, r := range lower {
		if unicode.Is(unicode.Han, r) {
			hanRun = append(hanRun, r)
		} else {
			flushHan()
		}
	}
	flushHan()
	return tokens
}

func isStopword(tok string) bool {
	switch tok {
	case "的", "了", "吗", "呢", "啊", "吧", "呀", "是", "在", "和", "与", "或", "有", "我", "你", "他", "这", "那", "个", "就", "也", "都", "要", "会", "可以", "请问", "一下", "the", "and", "for", "with", "that", "this", "from":
		return true
	default:
		return false
	}
}

func buildExcerpt(content, lowerQ string, matched []string, maxRunes int) string {
	clean := strings.TrimSpace(content)
	runes := []rune(clean)
	if len(runes) <= maxRunes {
		return clean
	}

	// 优先围绕首个命中的关键行截取，确保摘要包含实际答案而不是只截取段首。
	lines := strings.Split(clean, "\n")
	bestLine := 0
	bestHits := -1
	for i, line := range lines {
		ll := strings.ToLower(line)
		hits := 0
		if len([]rune(lowerQ)) >= 2 && strings.Contains(ll, lowerQ) {
			hits += 5
		}
		for _, m := range matched {
			if len([]rune(m)) >= 2 && strings.Contains(ll, m) {
				hits++
			}
		}
		if hits > bestHits {
			bestHits = hits
			bestLine = i
		}
	}

	start := max(bestLine-1, 0)
	var b strings.Builder
	for i := start; i < len(lines); i++ {
		if b.Len() > 0 {
			b.WriteByte('\n')
		}
		b.WriteString(lines[i])
		if len([]rune(b.String())) >= maxRunes {
			break
		}
	}
	out := []rune(strings.TrimSpace(b.String()))
	if len(out) > maxRunes {
		out = append(out[:maxRunes], '…')
	}
	return string(out)
}
