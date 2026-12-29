// 与 ark-config 的 MAX_LIST_ITEMS 一致，去重后计数，不能只保存一半的域名和通配符。
export const MITM_DOMAIN_LIMIT = 256;

const DNS_LABEL = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i;
const GLOB_LABEL = /^[a-z0-9*](?:[a-z0-9*-]{0,61}[a-z0-9*])?$/i;

function normalizedName(input: string, allowPatterns: boolean): string {
  const name = input.endsWith('.') ? input.slice(0, -1) : input;
  const wildcard = allowPatterns && name.includes('*');
  if (name === '' || name.length > (wildcard ? 512 : 253)) { return ''; }
  const labels = name.split('.');
  const label = wildcard ? GLOB_LABEL : DNS_LABEL;
  if ((!allowPatterns && labels.length < 2) || labels.some((part: string): boolean => !label.test(part))) {
    return '';
  }
  // 纯数字和十六进制尾段可能被浏览器当作缩写 IPv4 地址。
  if (!wildcard && /^(?:[0-9]+|0x[0-9a-f]+)$/i.test(labels[labels.length - 1])) { return ''; }
  return name.toLowerCase();
}

/** 只接受一个明确的域名或不含登录信息的 HTTP(S) 网址；无效时返回空串。 */
export function mitmDomainHost(input: string): string {
  const text = input.trim();
  if (/[\s\x00-\x1f\x7f\\]/.test(text)) { return ''; }
  // 先界定整个 authority，再丢弃路径、参数和片段；不能把查询串中的逗号当作规则分隔符。
  const url = /^https?:\/\/([a-z0-9.-]+)(?::([0-9]{1,5}))?(?:[/?#]|$)/i.exec(text);
  if (url === null) { return normalizedName(text, false); }
  if (url[2] !== undefined && (Number(url[2]) < 1 || Number(url[2]) > 65535)) { return ''; }
  return normalizedName(url[1], false);
}

function validIpv4(address: string): boolean {
  const parts = address.split('.');
  return parts.length === 4 && parts.every((part: string): boolean =>
    /^(0|[1-9][0-9]{0,2})$/.test(part) && Number(part) <= 255);
}

function validIpv6(address: string): boolean {
  if (address.includes('.')) {
    const tail = address.lastIndexOf(':') + 1;
    if (!validIpv4(address.slice(tail))) { return false; }
    // 嵌入的 IPv4 尾段占两个 16 位组。
    address = address.slice(0, tail) + '0:0';
  }
  const halves = address.split('::');
  if (halves.length > 2) { return false; }
  let groups = 0;
  for (const half of halves) {
    if (half === '') { continue; }
    const words = half.split(':');
    if (words.some((word: string): boolean => !/^[0-9a-f]{1,4}$/i.test(word))) { return false; }
    groups += words.length;
  }
  return halves.length === 2 ? groups < 8 : groups === 8;
}

function domainRule(raw: string): string {
  const prefix = raw.startsWith('-') ? '-' : '';
  const pattern = raw.slice(prefix.length);
  if (raw.length > 512) { return ''; }
  if (pattern.includes(':') || pattern.includes('/') || /^[0-9.]+$/.test(pattern) || pattern.startsWith('[')) {
    const network = pattern.startsWith('[') && pattern.endsWith(']') ? pattern.slice(1, -1) : pattern;
    const parts = network.split('/');
    const ipv6 = parts[0].includes(':');
    if (parts.length > 2 || (parts.length === 2 &&
      (!/^(0|[1-9][0-9]{0,2})$/.test(parts[1]) || Number(parts[1]) > (ipv6 ? 128 : 32)))) { return ''; }
    if (!(ipv6 ? validIpv6(parts[0]) : validIpv4(parts[0]))) { return ''; }
    return prefix + network.toLowerCase();
  }
  const name = normalizedName(pattern, true);
  return name === '' ? '' : prefix + name;
}

export interface MitmDomainList {
  hostname: string[];
  issue: '' | 'domain' | 'line' | 'limit' | 'duplicate';
  invalidLine: number;
}

/** 批量区一行一条，仅接受规则；有错时返回原始行号，不提交其余行。 */
export function parseMitmDomains(text: string, input: string, includeSubdomains: boolean): MitmDomainList {
  const host = mitmDomainHost(input);
  if (input.trim() !== '' && host === '') { return { hostname: [], issue: 'domain', invalidLine: 0 }; }
  const unique = new Set<string>();
  let lineNumber = 0;
  for (const line of text.split('\n')) {
    lineNumber++;
    const entry = line.trim();
    if (entry === '') { continue; }
    const rule = domainRule(entry);
    if (rule === '') { return { hostname: [], issue: 'line', invalidLine: lineNumber }; }
    unique.add(rule);
  }
  if (host !== '') {
    const previous = unique.size;
    unique.add(host);
    if (includeSubdomains) { unique.add(`*.${host}`); }
    if (unique.size === previous) { return { hostname: [], issue: 'duplicate', invalidLine: 0 }; }
  }
  if (unique.size > MITM_DOMAIN_LIMIT) { return { hostname: [], issue: 'limit', invalidLine: 0 }; }
  return { hostname: Array.from(unique), issue: '', invalidLine: 0 };
}
