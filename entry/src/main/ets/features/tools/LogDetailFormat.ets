// 日志详情的排版辅助：把一行文本拆成字段和逐层的错误链，详情面板按结构展示，复制仍用原文。

export interface LogTextPair {
  key: string;
  value: string;
}

// Go 风格错误逐层用「: 」包裹；链接里的「://」和端口不带空格，不会被拆开。
const CHAIN_SEPARATOR = ': ';
const CHAIN_LIMIT = 8;
const PAIR_PATTERN = new RegExp('(?:^|\\s)([A-Za-z][\\w.-]{0,31})=("[^"]*"|[^\\s,;]+)', 'g');

/** 拆出至多 8 层原因，最后一层是根因；不足两层时返回原文一行。 */
export function logErrorChain(text: string): string[] {
  const trimmed = text.trim();
  if (trimmed === '') {
    return [];
  }
  const parts = trimmed.split(CHAIN_SEPARATOR).map((part: string): string => part.trim())
    .filter((part: string): boolean => part !== '');
  if (parts.length < 2) {
    return [trimmed];
  }
  if (parts.length > CHAIN_LIMIT) {
    const head = parts.slice(0, CHAIN_LIMIT - 1);
    head.push(parts.slice(CHAIN_LIMIT - 1).join(CHAIN_SEPARATOR));
    return head;
  }
  return parts;
}

/** 抽出正文里的 key=value，供内核日志详情逐行显示；重复的键保留第一次出现的值。 */
export function logTextPairs(text: string): LogTextPair[] {
  const pairs: LogTextPair[] = [];
  const seen = new Set<string>();
  PAIR_PATTERN.lastIndex = 0;
  let match = PAIR_PATTERN.exec(text);
  while (match !== null) {
    const key = match[1];
    let value = match[2];
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.slice(1, value.length - 1);
    }
    if (!seen.has(key) && value !== '') {
      seen.add(key);
      pairs.push({ key: key, value: value });
    }
    match = PAIR_PATTERN.exec(text);
  }
  return pairs;
}
