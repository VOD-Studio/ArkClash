// 与 ark-config 的 valid_token(&module.name, 120) 上限保持一致（按 UTF-8 字节计）。
const MODULE_NAME_MAX_BYTES = 120;

const MODULE_EXT_PATTERN = /\.(sgmodule|srmodule|module|plugin|lpx|stoverride|yaml|yml|txt)$/i;

function isHttpModuleUrl(url: string): boolean {
  if (url === '' || /[\s\x00-\x1f\x7f]/.test(url)) {
    return false;
  }
  return /^https?:\/\/[^\s/?#]+/i.test(url);
}

function queryParam(query: string, key: string): string {
  const target = key.toLowerCase();
  for (const part of query.split('&')) {
    if (part === '') {
      continue;
    }
    const eq = part.indexOf('=');
    const rawKey = eq >= 0 ? part.slice(0, eq) : part;
    if (rawKey.toLowerCase() === target) {
      return eq >= 0 ? part.slice(eq + 1) : '';
    }
  }
  return '';
}

function safeDecodeComponent(text: string): string {
  try {
    return decodeURIComponent(text);
  } catch (_error) {
    return text;
  }
}

function trimToUtf8Bytes(text: string, maxBytes: number): string {
  let bytes = 0;
  let end = 0;
  for (let i = 0; i < text.length; ) {
    const code = text.codePointAt(i) ?? 0;
    const step = code > 0xffff ? 2 : 1;
    const width = code <= 0x7f ? 1 : (code <= 0x7ff ? 2 : (code <= 0xffff ? 3 : 4));
    if (bytes + width > maxBytes) {
      break;
    }
    bytes += width;
    i += step;
    end = i;
  }
  return text.slice(0, end).trim();
}

/**
 * 解析并规范化模块订阅链接：既接受直接的 HTTP(S) 链接，也自动解包 ShadowStore /
 * Shadowrocket / Surge / Loon / Stash 的一键安装深链；无效输入返回空串。
 */
export function unwrapMitmModuleUrl(raw: string): string {
  const trimmed = raw.trim();
  if (trimmed === '') {
    return '';
  }
  if (isHttpModuleUrl(trimmed)) {
    return trimmed;
  }

  const lower = trimmed.toLowerCase();
  const qIndex = trimmed.indexOf('?');
  if (qIndex < 0) {
    return '';
  }
  const query = trimmed.slice(qIndex + 1).split('#')[0];
  let encoded = '';
  if (lower.startsWith('shadowrocket://install?')) {
    encoded = queryParam(query, 'module') || queryParam(query, 'url');
  } else if (lower.startsWith('surge:///install-module?') || lower.startsWith('surge://install-module?')) {
    encoded = queryParam(query, 'url');
  } else if (lower.startsWith('loon://import?')) {
    encoded = queryParam(query, 'plugin') || queryParam(query, 'url');
  } else if (lower.startsWith('stash://install-override?')) {
    encoded = queryParam(query, 'url');
  } else {
    return '';
  }

  if (encoded === '') {
    return '';
  }
  const decoded = safeDecodeComponent(encoded).trim();
  return isHttpModuleUrl(decoded) ? decoded : '';
}

/** 去除常见模块扩展名（含 Shadowrocket `.srmodule` / `.module` 与 Loon `.lpx`）。 */
export function stripMitmModuleExtension(fileName: string): string {
  return fileName.trim().replace(MODULE_EXT_PATTERN, '').trim();
}

/** 从模块链接末段文件名推导默认模块名，并限制在配置允许的 UTF-8 字节上限内。 */
export function suggestMitmModuleName(rawUrl: string): string {
  const url = unwrapMitmModuleUrl(rawUrl);
  if (url === '') {
    return '';
  }
  const withoutHash = url.split('#')[0];
  const withoutQuery = withoutHash.split('?')[0];
  const schemeEnd = withoutQuery.indexOf('://');
  if (schemeEnd < 0) {
    return '';
  }
  const slash = withoutQuery.indexOf('/', schemeEnd + 3);
  if (slash < 0) {
    return '';
  }
  const segments = withoutQuery.slice(slash + 1).split('/').filter((part: string): boolean => part !== '');
  if (segments.length === 0) {
    return '';
  }
  const decoded = safeDecodeComponent(segments[segments.length - 1]).replace(/[\x00-\x1f\x7f]/g, '').trim();
  const base = stripMitmModuleExtension(decoded);
  if (base === '') {
    return '';
  }
  return trimToUtf8Bytes(base, MODULE_NAME_MAX_BYTES);
}
