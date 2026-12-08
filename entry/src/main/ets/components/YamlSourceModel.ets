export type YamlSourceMode = 'yaml' | 'rules';

export type YamlTokenKind =
  'plain' | 'sectionKey' | 'key' | 'string' | 'number' | 'bool' | 'meta' | 'punct' |
  'ruleType' | 'ruleDirect' | 'ruleReject' | 'comment';

export interface YamlToken {
  readonly start: number;
  readonly length: number;
  readonly kind: YamlTokenKind;
}

export interface YamlSection {
  readonly key: string;
  readonly lineIndex: number;
}

export interface YamlSourceLine {
  readonly index: number;
  readonly numberText: string;
  readonly text: string;
  readonly inBlockScalar: boolean;
  readonly inRulesSection: boolean;
  readonly plainRule: boolean;
}

export interface YamlSearchMatch {
  readonly lineIndex: number;
  readonly start: number;
  readonly length: number;
}

export interface YamlSearchResult {
  readonly matches: YamlSearchMatch[];
  readonly truncated: boolean;
}

export interface YamlSourceDocument {
  readonly lines: YamlSourceLine[];
  readonly sections: YamlSection[];
  readonly byteSize: number;
  readonly maxLineLength: number;
  readonly digitCount: number;
}

// 超过此长度的单行（如内联证书或超长 Base64）不再逐字切分 token，防止单帧排版阻塞。
const TOKENIZE_LIMIT = 2048;

const MIHOMO_RULE_TYPES: Set<string> = new Set<string>([
  'DOMAIN', 'DOMAIN-SUFFIX', 'DOMAIN-KEYWORD', 'DOMAIN-WILDCARD', 'DOMAIN-REGEX',
  'GEOSITE', 'GEOIP', 'IP-CIDR', 'IP-CIDR6', 'IP-SUFFIX', 'IP-ASN',
  'SRC-IP-CIDR', 'SRC-IP-CIDR6', 'SRC-PORT', 'DST-PORT', 'IN-PORT', 'IN-TYPE', 'IN-USER', 'IN-NAME',
  'NETWORK', 'UID', 'PROCESS-NAME', 'PROCESS-NAME-REGEX', 'PROCESS-PATH', 'PROCESS-PATH-REGEX',
  'DSCP', 'RULE-SET', 'SUB-RULE', 'AND', 'OR', 'NOT', 'MATCH'
]);

const YAML_BOOL_OR_NULL_RE = /^(?:true|false|yes|no|on|off|null|~)$/i;
const YAML_NUMBER_RE = /^[-+]?(?:0x[0-9a-fA-F]+|0o[0-7]+|\d+(?:\.\d+)?(?:[eE][-+]?\d+)?)$/;

function isSpaceChar(code: number): boolean {
  return code === 32 || code === 9;
}

function isFlowDelim(code: number): boolean {
  return code === 44 || code === 91 || code === 93 || code === 123 || code === 125; // , [ ] { }
}

function isColonTerminator(text: string, colonPos: number): boolean {
  if (colonPos + 1 >= text.length) { return true; }
  const next = text.charCodeAt(colonPos + 1);
  return isSpaceChar(next) || next === 44 || next === 93 || next === 125; // space, ',', ']', '}'
}

function leadingSpaceCount(text: string): number {
  let i = 0;
  while (i < text.length && isSpaceChar(text.charCodeAt(i))) {
    i++;
  }
  return i;
}

export function utf8ByteLength(text: string): number {
  let bytes = 0;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code < 0x80) {
      bytes += 1;
    } else if (code < 0x800) {
      bytes += 2;
    } else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
      const low = text.charCodeAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        bytes += 4;
        i++;
      } else {
        bytes += 3;
      }
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

function extractTopLevelSectionKey(line: string): string {
  if (line.length === 0 || isSpaceChar(line.charCodeAt(0))) { return ''; }
  const first = line.charCodeAt(0);
  if (first === 35 || first === 45 || first === 46) { return ''; } // # - .
  if (first === 34 || first === 39) {
    const endQuote = scanQuotedEnd(line, 0, line.length);
    if (endQuote <= 1) { return ''; }
    let after = endQuote;
    while (after < line.length && isSpaceChar(line.charCodeAt(after))) { after++; }
    if (after < line.length && line.charCodeAt(after) === 58 && isColonTerminator(line, after)) {
      return line.slice(1, endQuote - 1);
    }
    return '';
  }
  const colonPos = findMappingColon(line, 0, line.length);
  if (colonPos <= 0) { return ''; }
  let end = colonPos;
  while (end > 0 && isSpaceChar(line.charCodeAt(end - 1))) { end--; }
  return end > 0 ? line.slice(0, end) : '';
}

function blockScalarHeaderIndent(line: string, indent: number): number {
  const colonPos = findMappingColon(line, indent, Math.min(line.length, TOKENIZE_LIMIT));
  let scanFrom = colonPos >= 0 ? colonPos + 1 : -1;
  if (scanFrom < 0) {
    // 列表项 `- |` 或 `- >` 也可以开启多行块标量。
    if (indent < line.length && line.charCodeAt(indent) === 45 &&
      (indent + 1 >= line.length || isSpaceChar(line.charCodeAt(indent + 1)))) {
      scanFrom = indent + 1;
    } else {
      return -1;
    }
  }
  while (scanFrom < line.length && isSpaceChar(line.charCodeAt(scanFrom))) { scanFrom++; }
  if (scanFrom >= line.length) { return -1; }
  const ch = line.charCodeAt(scanFrom);
  if (ch !== 124 && ch !== 62) { return -1; } // '|' or '>'
  let p = scanFrom + 1;
  while (p < line.length && (line.charCodeAt(p) === 43 || line.charCodeAt(p) === 45 ||
    (line.charCodeAt(p) >= 48 && line.charCodeAt(p) <= 57))) {
    p++;
  }
  while (p < line.length && isSpaceChar(line.charCodeAt(p))) { p++; }
  if (p >= line.length || line.charCodeAt(p) === 35) {
    return indent;
  }
  return -1;
}

/** 扫描源码行结构、块标量上下文与顶层配置大纲。 */
export function parseYamlSourceDocument(text: string, mode: YamlSourceMode = 'yaml'): YamlSourceDocument {
  if (text === '') {
    return { lines: [], sections: [], byteSize: 0, maxLineLength: 0, digitCount: 1 };
  }
  const rawLines = text.split('\n');
  const lines: YamlSourceLine[] = [];
  const sections: YamlSection[] = [];
  let maxLineLength = 0;
  let blockIndent = -1;
  let currentSection = '';
  const isRulesMode = mode === 'rules';

  for (let i = 0; i < rawLines.length; i++) {
    let raw = rawLines[i];
    if (raw.length > 0 && raw.charCodeAt(raw.length - 1) === 13) {
      raw = raw.slice(0, raw.length - 1);
    }
    if (raw.length > maxLineLength) {
      maxLineLength = raw.length;
    }

    if (isRulesMode) {
      lines.push({
        index: i,
        numberText: `${i + 1}`,
        text: raw,
        inBlockScalar: false,
        inRulesSection: true,
        plainRule: true
      });
      continue;
    }

    const indent = leadingSpaceCount(raw);
    const isBlank = indent === raw.length;
    let inBlockScalar = false;

    if (blockIndent >= 0) {
      if (isBlank) {
        inBlockScalar = true;
      } else if (indent > blockIndent) {
        inBlockScalar = true;
      } else {
        blockIndent = -1;
      }
    }

    if (!inBlockScalar && !isBlank) {
      const sectionKey = extractTopLevelSectionKey(raw);
      if (sectionKey !== '') {
        currentSection = sectionKey;
        sections.push({ key: sectionKey, lineIndex: i });
      } else if (indent === 0 && raw.charCodeAt(0) !== 35 && raw.charCodeAt(0) !== 45) {
        if (raw.startsWith('---') || raw.startsWith('...')) {
          currentSection = '';
        }
      }
      const nextBlock = blockScalarHeaderIndent(raw, indent);
      if (nextBlock >= 0) {
        blockIndent = nextBlock;
      }
    }

    const inRulesSection = !inBlockScalar &&
      (currentSection === 'rules' || currentSection === 'sub-rules' || currentSection === 'payload');
    lines.push({
      index: i,
      numberText: `${i + 1}`,
      text: raw,
      inBlockScalar,
      inRulesSection,
      plainRule: false
    });
  }

  return {
    lines,
    sections,
    byteSize: utf8ByteLength(text),
    maxLineLength,
    digitCount: Math.max(2, `${lines.length}`.length)
  };
}

/** 仅提取顶层 YAML 分区大纲，供可编辑视图同步快捷跳转栏。 */
export function extractYamlSections(text: string): YamlSection[] {
  if (text === '') { return []; }
  const rawLines = text.split('\n');
  const sections: YamlSection[] = [];
  let blockIndent = -1;
  for (let i = 0; i < rawLines.length; i++) {
    let raw = rawLines[i];
    if (raw.length > 0 && raw.charCodeAt(raw.length - 1) === 13) {
      raw = raw.slice(0, raw.length - 1);
    }
    const indent = leadingSpaceCount(raw);
    const isBlank = indent === raw.length;
    if (blockIndent >= 0) {
      if (isBlank || indent > blockIndent) { continue; }
      blockIndent = -1;
    }
    if (isBlank) { continue; }
    const sectionKey = extractTopLevelSectionKey(raw);
    if (sectionKey !== '') {
      sections.push({ key: sectionKey, lineIndex: i });
    }
    const nextBlock = blockScalarHeaderIndent(raw, indent);
    if (nextBlock >= 0) {
      blockIndent = nextBlock;
    }
  }
  return sections;
}

function scanQuotedEnd(text: string, start: number, limit: number): number {
  const quote = text.charCodeAt(start);
  let i = start + 1;
  while (i < limit) {
    const ch = text.charCodeAt(i);
    if (quote === 34 && ch === 92) { // '"' and '\\'
      i += 2;
      continue;
    }
    if (ch === quote) {
      if (quote === 39 && i + 1 < limit && text.charCodeAt(i + 1) === 39) { // '' escape
        i += 2;
        continue;
      }
      return i + 1;
    }
    i++;
  }
  return limit;
}

function findMappingColon(text: string, start: number, limit: number): number {
  for (let i = start; i < limit; i++) {
    const ch = text.charCodeAt(i);
    if (ch === 58 && isColonTerminator(text, i)) { // ':'
      return i;
    }
    if (ch === 35 && (i === 0 || isSpaceChar(text.charCodeAt(i - 1)))) { // '#'
      return -1;
    }
    if (isFlowDelim(ch)) {
      return -1;
    }
  }
  return -1;
}

function findRuleCommentStart(text: string, start: number, limit: number): number {
  let quote = 0;
  for (let i = start; i < limit; i++) {
    const ch = text.charCodeAt(i);
    if (quote !== 0) {
      if (quote === 34 && ch === 92) { i++; continue; }
      if (ch === quote) { quote = 0; }
      continue;
    }
    if (ch === 34 || ch === 39) {
      quote = ch;
      continue;
    }
    if (ch === 35 && (i === 0 || isSpaceChar(text.charCodeAt(i - 1)))) {
      return i;
    }
  }
  return -1;
}

function pushToken(tokens: YamlToken[], start: number, length: number, kind: YamlTokenKind): void {
  if (length > 0 && kind !== 'plain') {
    tokens.push({ start, length, kind });
  }
}

function tokenizeRulePayload(text: string, contentStart: number, bodyLimit: number, commentStart: number,
  limit: number, tokens: YamlToken[], allowPlainFallback: boolean): boolean {
  let segEnd = bodyLimit;
  while (segEnd > contentStart && isSpaceChar(text.charCodeAt(segEnd - 1))) { segEnd--; }

  // 去掉首尾成对引号后再识别 mihomo 规则段。
  let innerStart = contentStart;
  let innerEnd = segEnd;
  if (innerEnd - innerStart >= 2) {
    const q1 = text.charCodeAt(innerStart);
    const q2 = text.charCodeAt(innerEnd - 1);
    if ((q1 === 34 || q1 === 39) && q1 === q2) {
      innerStart++;
      innerEnd--;
    }
  }

  let segIndex = 0;
  let segStart = innerStart;
  let parenDepth = 0;
  let ruleKindKnown = false;

  const emitRuleSegment = (from: number, to: number, index: number): void => {
    let s = from;
    let e = to;
    while (s < e && isSpaceChar(text.charCodeAt(s))) { s++; }
    while (e > s && isSpaceChar(text.charCodeAt(e - 1))) { e--; }
    if (s >= e) { return; }
    const slice = text.slice(s, e);
    if (index === 0) {
      const upper = slice.toUpperCase();
      if (MIHOMO_RULE_TYPES.has(upper)) {
        ruleKindKnown = true;
        pushToken(tokens, s, e - s, 'ruleType');
        return;
      }
      pushToken(tokens, s, e - s, 'string');
      return;
    }
    if (slice === 'DIRECT') {
      pushToken(tokens, s, e - s, 'ruleDirect');
    } else if (slice === 'REJECT' || slice === 'REJECT-DROP') {
      pushToken(tokens, s, e - s, 'ruleReject');
    } else if (slice === 'no-resolve' || slice === 'src') {
      pushToken(tokens, s, e - s, 'meta');
    } else {
      pushToken(tokens, s, e - s, 'string');
    }
  };

  for (let i = innerStart; i < innerEnd; i++) {
    const ch = text.charCodeAt(i);
    if (ch === 40) { parenDepth++; } // '('
    else if (ch === 41 && parenDepth > 0) { parenDepth--; } // ')'
    else if (ch === 44 && parenDepth === 0) { // ','
      emitRuleSegment(segStart, i, segIndex);
      if (segIndex === 0 && !ruleKindKnown && !allowPlainFallback) {
        return false;
      }
      pushToken(tokens, i, 1, 'punct');
      segIndex++;
      segStart = i + 1;
    }
  }
  emitRuleSegment(segStart, innerEnd, segIndex);
  if (!ruleKindKnown && !allowPlainFallback) {
    return false;
  }

  if (commentStart >= 0) {
    pushToken(tokens, commentStart, limit - commentStart, 'comment');
  }
  return true;
}

function tryTokenizeRuleLine(text: string, limit: number): YamlToken[] | undefined {
  const pos = leadingSpaceCount(text);
  if (pos >= limit || text.charCodeAt(pos) !== 45) { return undefined; } // '-'
  if (pos + 1 >= limit || !isSpaceChar(text.charCodeAt(pos + 1))) { return undefined; }

  const commentStart = findRuleCommentStart(text, pos + 1, limit);
  const bodyLimit = commentStart >= 0 ? commentStart : limit;
  let contentStart = pos + 1;
  while (contentStart < bodyLimit && isSpaceChar(text.charCodeAt(contentStart))) { contentStart++; }
  if (contentStart >= bodyLimit) { return undefined; }

  // 若列表项含 YAML 映射冒号（例如 `- name: ...`）或流式对象，则退回通用 YAML 解析。
  const firstChar = text.charCodeAt(contentStart);
  if (firstChar === 123 || firstChar === 91) { return undefined; }
  if (findMappingColon(text, contentStart, bodyLimit) >= 0) { return undefined; }

  const tokens: YamlToken[] = [];
  pushToken(tokens, pos, 1, 'punct');
  if (!tokenizeRulePayload(text, contentStart, bodyLimit, commentStart, limit, tokens, false)) {
    return undefined;
  }
  return tokens;
}

function tokenizePlainRuleLine(text: string, limit: number): YamlToken[] {
  const pos = leadingSpaceCount(text);
  if (pos >= limit) { return []; }
  if (text.charCodeAt(pos) === 35) { // '#'
    return [{ start: pos, length: limit - pos, kind: 'comment' }];
  }
  const commentStart = findRuleCommentStart(text, pos, limit);
  const bodyLimit = commentStart >= 0 ? commentStart : limit;
  const tokens: YamlToken[] = [];
  let contentStart = pos;
  if (text.charCodeAt(pos) === 45 && pos + 1 < bodyLimit && isSpaceChar(text.charCodeAt(pos + 1))) {
    pushToken(tokens, pos, 1, 'punct');
    contentStart = pos + 1;
    while (contentStart < bodyLimit && isSpaceChar(text.charCodeAt(contentStart))) { contentStart++; }
  }
  if (contentStart < bodyLimit) {
    tokenizeRulePayload(text, contentStart, bodyLimit, commentStart, limit, tokens, true);
  } else if (commentStart >= 0) {
    pushToken(tokens, commentStart, limit - commentStart, 'comment');
  }
  return tokens;
}

/** 按行执行零回溯词法切分，仅返回需要着色的 token。 */
export function tokenizeYamlLine(text: string, inBlockScalar: boolean, inRulesSection: boolean,
  plainRule: boolean = false): YamlToken[] {
  const limit = Math.min(text.length, TOKENIZE_LIMIT);
  if (limit === 0) { return []; }

  if (plainRule) {
    return tokenizePlainRuleLine(text, limit);
  }

  if (inBlockScalar) {
    const start = leadingSpaceCount(text);
    if (start >= limit) { return []; }
    return [{ start, length: limit - start, kind: 'string' }];
  }

  if (inRulesSection) {
    const ruleTokens = tryTokenizeRuleLine(text, limit);
    if (ruleTokens !== undefined) { return ruleTokens; }
  }

  const tokens: YamlToken[] = [];
  let pos = leadingSpaceCount(text);
  let afterColon = false;
  let afterListDash = false;
  // true 表示处于流式映射 `{...}`，false 表示处于流式数组 `[...]`。
  const flowStack: boolean[] = [];

  if (pos === 0 && limit >= 3 && (text.startsWith('---') || text.startsWith('...'))) {
    if (limit === 3 || isSpaceChar(text.charCodeAt(3))) {
      pushToken(tokens, 0, 3, 'meta');
      pos = 3;
      afterColon = true;
    }
  }

  while (pos < limit) {
    while (pos < limit && isSpaceChar(text.charCodeAt(pos))) { pos++; }
    if (pos >= limit) { break; }

    const ch = text.charCodeAt(pos);

    if (ch === 35 && (pos === 0 || isSpaceChar(text.charCodeAt(pos - 1)))) { // '#'
      pushToken(tokens, pos, limit - pos, 'comment');
      break;
    }

    if (ch === 34 || ch === 39) { // '"' or "'"
      const end = scanQuotedEnd(text, pos, limit);
      const inFlowObj = flowStack.length > 0 && flowStack[flowStack.length - 1];
      let isKey = false;
      if (!afterColon || inFlowObj) {
        let look = end;
        while (look < limit && isSpaceChar(text.charCodeAt(look))) { look++; }
        if (look < limit && text.charCodeAt(look) === 58 && isColonTerminator(text, look)) {
          isKey = true;
        }
      }
      pushToken(tokens, pos, end - pos, isKey ? (pos === 0 ? 'sectionKey' : 'key') : 'string');
      pos = end;
      continue;
    }

    if (ch === 38 || ch === 42 || ch === 33) { // '&', '*', '!'
      let end = pos + 1;
      while (end < limit) {
        const next = text.charCodeAt(end);
        if (isSpaceChar(next) || isFlowDelim(next)) { break; }
        end++;
      }
      pushToken(tokens, pos, end - pos, 'meta');
      pos = end;
      continue;
    }

    if (afterColon && (ch === 124 || ch === 62)) { // '|', '>'
      let end = pos + 1;
      while (end < limit && (text.charCodeAt(end) === 43 || text.charCodeAt(end) === 45 ||
        (text.charCodeAt(end) >= 48 && text.charCodeAt(end) <= 57))) {
        end++;
      }
      let tail = end;
      while (tail < limit && isSpaceChar(text.charCodeAt(tail))) { tail++; }
      if (tail >= limit || text.charCodeAt(tail) === 35) {
        pushToken(tokens, pos, end - pos, 'meta');
        pos = end;
        continue;
      }
    }

    if (ch === 45 && (pos + 1 >= limit || isSpaceChar(text.charCodeAt(pos + 1)))) { // '-'
      pushToken(tokens, pos, 1, 'punct');
      if (!afterColon) {
        afterListDash = true;
      }
      pos++;
      continue;
    }

    if (ch === 58 && isColonTerminator(text, pos)) { // ':'
      pushToken(tokens, pos, 1, 'punct');
      afterColon = true;
      pos++;
      continue;
    }

    if (isFlowDelim(ch)) {
      pushToken(tokens, pos, 1, 'punct');
      if (ch === 123) { // '{'
        flowStack.push(true);
        afterColon = false;
      } else if (ch === 91) { // '['
        flowStack.push(false);
      } else if (ch === 125 || ch === 93) { // '}', ']'
        if (flowStack.length > 0) { flowStack.pop(); }
      } else if (ch === 44) { // ','
        if (flowStack.length > 0 && flowStack[flowStack.length - 1]) {
          afterColon = false;
        }
      }
      pos++;
      continue;
    }

    if (!afterColon) {
      const colonPos = findMappingColon(text, pos, limit);
      if (colonPos > pos) {
        let keyEnd = colonPos;
        while (keyEnd > pos && isSpaceChar(text.charCodeAt(keyEnd - 1))) { keyEnd--; }
        pushToken(tokens, pos, keyEnd - pos, pos === 0 ? 'sectionKey' : 'key');
        pos = colonPos;
        continue;
      }
    }

    // 普通值或标量词元：避免把 URL 中的 `#anchor` 或 `https://` 拆开。
    let end = pos;
    while (end < limit) {
      const next = text.charCodeAt(end);
      if (isSpaceChar(next) || isFlowDelim(next)) { break; }
      if (next === 58 && isColonTerminator(text, end)) { break; }
      end++;
    }
    if (end === pos) {
      pos++;
      continue;
    }
    const word = text.slice(pos, end);
    if (YAML_BOOL_OR_NULL_RE.test(word)) {
      pushToken(tokens, pos, end - pos, 'bool');
    } else if (YAML_NUMBER_RE.test(word)) {
      pushToken(tokens, pos, end - pos, 'number');
    } else if (afterColon || afterListDash || flowStack.length > 0) {
      pushToken(tokens, pos, end - pos, 'string');
    }
    pos = end;
  }

  return tokens;
}

/** 大小写无关检索命中，受限于上限以防单字搜索产生过多高亮状态。 */
export function findYamlMatches(lines: YamlSourceLine[], query: string, limit: number = 5000): YamlSearchResult {
  if (query === '') {
    return { matches: [], truncated: false };
  }
  const needle = query.toLowerCase();
  const needleLen = needle.length;
  const matches: YamlSearchMatch[] = [];
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i].text;
    if (raw.length < needleLen) { continue; }
    const lower = raw.toLowerCase();
    let from = 0;
    while (from <= lower.length - needleLen) {
      const found = lower.indexOf(needle, from);
      if (found < 0) { break; }
      matches.push({ lineIndex: i, start: found, length: needleLen });
      if (matches.length >= limit) {
        return { matches, truncated: true };
      }
      from = found + needleLen;
    }
  }
  return { matches, truncated: false };
}

/** 二分查找当前视口首行所属的顶层分区索引，无匹配时返回 -1。 */
export function activeSectionForLine(sections: YamlSection[], lineIndex: number): number {
  if (sections.length === 0 || lineIndex < sections[0].lineIndex) {
    return -1;
  }
  let low = 0;
  let high = sections.length - 1;
  let best = 0;
  while (low <= high) {
    const mid = (low + high) >> 1;
    if (sections[mid].lineIndex <= lineIndex) {
      best = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return best;
}
