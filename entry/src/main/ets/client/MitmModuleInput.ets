import { MitmManagedModule, MitmSettings } from './MitmSettings';

// 与 ark-config 的 valid_token(&module.name, 120) 上限保持一致（按 UTF-8 字节计）。
const MODULE_NAME_MAX_BYTES = 120;

const MODULE_EXT_PATTERN = /\.(sgmodule|srmodule|module|plugin|lpx|stoverride|yaml|yml|txt)$/i;

function normalizeHttpUrl(url: string): string {
  if (!/^https?:\/\/[^\s/?#]+/i.test(url) || /[\s\x00-\x1f\x7f]/.test(url)) {
    return '';
  }
  if (url.startsWith('http://') || url.startsWith('https://')) {
    return url;
  }
  const colon = url.indexOf(':');
  return url.slice(0, colon).toLowerCase() + url.slice(colon);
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

function utf8PrefixEnd(text: string, maxBytes: number): number {
  let bytes = 0;
  let end = 0;
  while (end < text.length) {
    const code = text.codePointAt(end) ?? 0;
    bytes += code <= 0x7f ? 1 : (code <= 0x7ff ? 2 : (code <= 0xffff ? 3 : 4));
    if (bytes > maxBytes) {
      break;
    }
    end += code > 0xffff ? 2 : 1;
  }
  return end;
}

/**
 * 解析并规范化模块订阅链接：既接受直接的 HTTP(S) 链接，也自动解包 ShadowStore /
 * Shadowrocket / Surge / Loon / Stash 的一键安装深链；无效输入返回空串。
 */
export function unwrapMitmModuleUrl(raw: string): string {
  const trimmed = raw.trim();
  const direct = normalizeHttpUrl(trimmed);
  if (direct !== '') {
    return direct;
  }
  const qIndex = trimmed.indexOf('?');
  if (qIndex < 0) {
    return '';
  }
  const action = trimmed.slice(0, qIndex).toLowerCase();
  const query = trimmed.slice(qIndex + 1).split('#')[0];
  let encoded = '';
  if (action === 'shadowrocket://install') {
    encoded = queryParam(query, 'module') || queryParam(query, 'url');
  } else if (action === 'loon://import') {
    encoded = queryParam(query, 'plugin') || queryParam(query, 'url');
  } else if (action === 'surge:///install-module' || action === 'surge://install-module' ||
    action === 'stash://install-override') {
    encoded = queryParam(query, 'url');
  }
  return normalizeHttpUrl(safeDecodeComponent(encoded).trim());
}

/** 本地文件与远程链接共用同一字节预算，重名时为序号留出空间。 */
export function suggestMitmFileName(fileName: string, taken: Set<string>): string {
  const base = fileName.replace(/[\x00-\x1f\x7f]/g, '').trim().replace(MODULE_EXT_PATTERN, '').trim();
  let name = base.slice(0, utf8PrefixEnd(base, MODULE_NAME_MAX_BYTES)).trimEnd();
  for (let n = 2; name !== '' && taken.has(name); n++) {
    const suffix = ` (${n})`;
    name = base.slice(0, utf8PrefixEnd(base, MODULE_NAME_MAX_BYTES - suffix.length)).trimEnd() + suffix;
  }
  return name;
}

export function suggestMitmModuleName(rawUrl: string, taken: Set<string>): string {
  const url = unwrapMitmModuleUrl(rawUrl);
  const path = url.split(/[?#]/, 1)[0].replace(/\/+$/, '');
  const slash = path.lastIndexOf('/');
  if (slash < path.indexOf('://') + 3) {
    return '';
  }
  return suggestMitmFileName(safeDecodeComponent(path.slice(slash + 1)), taken);
}

export function mitmModuleNameIssue(name: string, oldName: string, taken: Set<string>): string {
  if (name === '' || /[\x00\r\n]/.test(name) || utf8PrefixEnd(name, MODULE_NAME_MAX_BYTES) !== name.length) {
    return 'mitm_module_name_invalid';
  }
  return name !== oldName && taken.has(name) ? 'mitm_module_name_duplicate' : '';
}

/** 只允许按原名修改已有项；新增项不得接管同名模块的策略映射。 */
export function applyMitmModuleEdit(draft: MitmSettings, mod: MitmManagedModule, oldName: string,
  taken: Set<string>): void {
  const issue = mitmModuleNameIssue(mod.name, oldName, taken);
  if (issue !== '') {
    throw new Error(issue);
  }
  if (oldName === '') {
    draft.modules.push(mod);
  } else {
    const idx = draft.modules.findIndex((item: MitmManagedModule): boolean => item.name === oldName);
    if (idx < 0) {
      throw new Error('mitm_settings_conflict');
    }
    mod.interval = draft.modules[idx].interval;
    mod.format = draft.modules[idx].format;
    draft.modules[idx] = mod;
    if (oldName !== mod.name) {
      for (const mapping of draft.policyMappings) {
        if (mapping.module === oldName) { mapping.module = mod.name; }
      }
    }
  }
  draft.enabled = true;
}
