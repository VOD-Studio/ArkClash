import { AppearancePalette } from '../../components/AppearancePalette';
import { MitmCaptureDetail } from '../../client/MitmCaptures';

export interface MitmBadgeStyle {
  ink: ResourceColor;
  tint: ResourceColor;
}

export function mitmMethodBadge(method: string, palette: AppearancePalette): MitmBadgeStyle {
  const upper = method.trim().toUpperCase();
  if (upper === 'POST') {
    return { ink: $r('app.color.upload'), tint: $r('app.color.upload_soft') };
  }
  if (upper === 'PUT' || upper === 'PATCH') {
    return { ink: $r('app.color.warning'), tint: $r('app.color.warning_soft') };
  }
  if (upper === 'DELETE') {
    return { ink: $r('app.color.status_error'), tint: $r('app.color.error_soft') };
  }
  if (upper === 'WS' || upper === 'WEBSOCKET') {
    return { ink: $r('app.color.success_foreground'), tint: $r('app.color.success_soft') };
  }
  return { ink: palette.brand, tint: palette.brandSoft };
}

export function mitmStatusBadge(code: number | null, status: string, palette: AppearancePalette): MitmBadgeStyle {
  if (status === 'error' || status === 'failed') {
    return { ink: $r('app.color.status_error'), tint: $r('app.color.error_soft') };
  }
  if (code === null || code <= 0) {
    return { ink: $r('sys.color.font_secondary'), tint: palette.surfaceBlock };
  }
  if (code >= 200 && code < 300) {
    return { ink: $r('app.color.success_foreground'), tint: $r('app.color.success_soft') };
  }
  if (code >= 300 && code < 400) {
    return { ink: palette.brand, tint: palette.brandSoft };
  }
  if (code >= 400 && code < 500) {
    return { ink: $r('app.color.warning'), tint: $r('app.color.warning_soft') };
  }
  if (code >= 500) {
    return { ink: $r('app.color.status_error'), tint: $r('app.color.error_soft') };
  }
  return { ink: palette.brand, tint: palette.brandSoft };
}

export function mitmRuleKindBadge(kind: string, palette: AppearancePalette): MitmBadgeStyle {
  const lower = kind.toLowerCase();
  if (lower.includes('reject')) {
    return { ink: $r('app.color.status_error'), tint: $r('app.color.error_soft') };
  }
  if (lower.includes('map')) {
    return { ink: $r('app.color.success_foreground'), tint: $r('app.color.success_soft') };
  }
  if (lower.includes('body')) {
    return { ink: $r('app.color.upload'), tint: $r('app.color.upload_soft') };
  }
  if (lower.includes('301') || lower.includes('302') || lower.includes('307') || lower.includes('308') ||
    lower.includes('redirect')) {
    return { ink: $r('app.color.warning'), tint: $r('app.color.warning_soft') };
  }
  return { ink: palette.brand, tint: palette.brandSoft };
}

export function mitmRuleKindShort(kind: string): string {
  const lower = kind.toLowerCase();
  if (lower.includes('map')) { return 'MAP'; }
  if (lower === 'reject-200') { return '200'; }
  if (lower === 'reject-img' || lower === 'reject-tinygif') { return 'IMG'; }
  if (lower === 'reject-dict') { return 'DICT'; }
  if (lower === 'reject-array') { return 'ARR'; }
  if (lower.includes('reject')) { return 'REJ'; }
  if (lower.includes('301')) { return '301'; }
  if (lower.includes('302') || lower.includes('redirect')) { return '302'; }
  if (lower.includes('307')) { return '307'; }
  if (lower.includes('308')) { return '308'; }
  if (lower.includes('request-header')) { return 'REQ-H'; }
  if (lower.includes('response-header')) { return 'RES-H'; }
  if (lower.includes('request-body-jq')) { return 'REQ-JQ'; }
  if (lower.includes('response-body-jq')) { return 'RES-JQ'; }
  if (lower.includes('request-body')) { return 'REQ-B'; }
  if (lower.includes('response-body')) { return 'RES-B'; }
  if (lower.includes('header')) { return 'HDR'; }
  return 'RW';
}

export function mitmScriptKindShort(kind: string): string {
  switch (kind) {
    case 'http-request': return 'REQ';
    case 'http-response': return 'RES';
    case 'cron': return 'CRON';
    case 'event': return 'EVT';
    default: return 'JS';
  }
}

export function mitmScriptKindBadge(kind: string, palette: AppearancePalette): MitmBadgeStyle {
  switch (kind) {
    case 'http-request': return { ink: palette.brand, tint: palette.brandSoft };
    case 'http-response': return { ink: $r('app.color.success_foreground'), tint: $r('app.color.success_soft') };
    case 'cron': return { ink: $r('app.color.upload'), tint: $r('app.color.upload_soft') };
    case 'event': return { ink: $r('app.color.warning'), tint: $r('app.color.warning_soft') };
    default: return { ink: $r('sys.color.font_secondary'), tint: palette.surfaceBlock };
  }
}

export function mitmModuleFormatShort(format: string | null, source: string): string {
  const lower = (format ?? '').toLowerCase();
  if (lower.includes('shadowrocket') || lower === 'srmodule' || lower === 'module') { return 'SR'; }
  // Mahoro 将 Shadowrocket 编译为 sgmodule，停用时不返回格式。
  if (lower === 'sgmodule' || lower === '') {
    const path = source.split(/[?#]/, 1)[0];
    const scheme = path.indexOf('://');
    if ((scheme < 0 || path.indexOf('/', scheme + 3) >= 0) && /\.(srmodule|module)$/i.test(path)) {
      return 'SR';
    }
  }
  if (lower.includes('surge') || lower.includes('sgmodule')) { return 'SG'; }
  if (lower.includes('loon') || lower.includes('plugin')) { return 'LN'; }
  if (lower.includes('stash') || lower.includes('stoverride')) { return 'ST'; }
  return 'MOD';
}

export function formatShortFingerprint(fp: string | null): string {
  if (fp === null || fp.trim() === '') {
    return '';
  }
  const clean = fp.trim().toUpperCase();
  if (clean.length <= 12) {
    return clean;
  }
  return `${clean.slice(0, 4)}…${clean.slice(clean.length - 4)}`;
}

export function formatGroupedFingerprint(fp: string | null): string {
  if (fp === null || fp.trim() === '') {
    return '—';
  }
  const clean = fp.trim().toUpperCase();
  const groups: string[] = [];
  for (let i = 0; i < clean.length; i += 4) {
    groups.push(clean.slice(i, i + 4));
  }
  const lines: string[] = [];
  for (let i = 0; i < groups.length; i += 4) {
    lines.push(groups.slice(i, i + 4).join(' '));
  }
  return lines.join('\n');
}

export function extractUrlPath(rawUrl: string): string {
  const schemeEnd = rawUrl.indexOf('://');
  if (schemeEnd < 0) {
    return rawUrl || '/';
  }
  const slash = rawUrl.indexOf('/', schemeEnd + 3);
  return slash < 0 ? '/' : rawUrl.slice(slash);
}

export function formatCaptureClock(unixMs: number): string {
  if (!Number.isFinite(unixMs) || unixMs <= 0) {
    return '';
  }
  const d = new Date(unixMs);
  const pad = (n: number): string => n.toString().padStart(2, '0');
  return `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
}

export function formatMillis(ms: number | undefined | null): string {
  if (ms === undefined || ms === null || !Number.isFinite(ms) || ms < 0) {
    return '—';
  }
  if (ms < 1) {
    return '<1 ms';
  }
  if (ms < 1000) {
    return `${Math.round(ms)} ms`;
  }
  return `${(ms / 1000).toFixed(2)} s`;
}

export function formatRemainingSeconds(seconds: number): string {
  const s = Math.max(0, Math.round(seconds));
  if (s < 60) {
    return `${s}s`;
  }
  const m = Math.floor(s / 60);
  const rem = s % 60;
  return rem > 0 ? `${m}m ${rem}s` : `${m}m`;
}

export function tryPrettyJson(text: string): string {
  const trimmed = text.trim();
  if (trimmed === '' || trimmed.length > 512 * 1024) {
    return text;
  }
  const first = trimmed.charAt(0);
  if (first !== '{' && first !== '[') {
    return text;
  }
  try {
    return JSON.stringify(JSON.parse(trimmed), null, 2);
  } catch (_error) {
    return text;
  }
}

export function formatHexPreview(buffer: ArrayBuffer, maxBytes: number = 256): string {
  const bytes = new Uint8Array(buffer);
  const limit = Math.min(bytes.length, maxBytes);
  const lines: string[] = [];
  for (let offset = 0; offset < limit; offset += 16) {
    let hex = '';
    let ascii = '';
    for (let i = 0; i < 16; i++) {
      if (offset + i < limit) {
        const b = bytes[offset + i];
        hex += b.toString(16).padStart(2, '0').toUpperCase() + ' ';
        ascii += b >= 32 && b < 127 ? String.fromCharCode(b) : '.';
      } else {
        hex += '   ';
      }
    }
    lines.push(`${offset.toString(16).padStart(4, '0').toUpperCase()}  ${hex} ${ascii}`);
  }
  if (bytes.length > limit) {
    lines.push(`... (${bytes.length - limit} bytes more)`);
  }
  return lines.join('\n');
}

function shellEscapeSingle(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

export function buildCurlCommand(detail: MitmCaptureDetail, requestBodyText?: string): string {
  const parts: string[] = ['curl', '-X', shellEscapeSingle(detail.method || 'GET'),
    shellEscapeSingle(detail.effective_url || detail.original_url)];
  for (const pair of detail.request_headers) {
    const name = pair[0];
    const val = pair[1];
    const lower = name.toLowerCase();
    if (lower === 'host' || lower === 'content-length') {
      continue;
    }
    parts.push('-H', shellEscapeSingle(`${name}: ${val}`));
  }
  if (requestBodyText !== undefined && requestBodyText !== '') {
    parts.push('--data-raw', shellEscapeSingle(requestBodyText));
  }
  return parts.join(' \\\n  ');
}

export function parseMultilineTokens(text: string): string[] {
  const out: string[] = [];
  for (const raw of text.split(/[\r\n,]+/)) {
    const item = raw.trim();
    if (item !== '' && !out.includes(item)) {
      out.push(item);
    }
  }
  return out;
}

export function mitmErrorText(code: string): ResourceStr {
  switch (code) {
    case 'mitm_settings_conflict': return $r('app.string.mitm_err_conflict');
    case 'mitm_settings_invalid': return $r('app.string.mitm_err_invalid');
    case 'mitm_policy_invalid': return $r('app.string.mitm_policy_invalid');
    case 'mitm_policy_duplicate': return $r('app.string.mitm_policy_duplicate');
    case 'mitm_invalid_path': return $r('app.string.mitm_err_invalid_path');
    case 'mitm_ca_custom': return $r('app.string.mitm_err_ca_custom');
    case 'mitm_ca_load_failed':
    case 'mitm_ca_generate_failed':
    case 'mitm_ca_write_failed': return $r('app.string.mitm_err_ca_failed');
    case 'mitm_module_name_duplicate': return $r('app.string.mitm_err_module_name_duplicate');
    case 'mitm_module_name_invalid': return $r('app.string.mitm_err_module_name_invalid');
    case 'mitm_module_not_found': return $r('app.string.mitm_err_module_not_found');
    case 'mitm_module_http_failed': return $r('app.string.mitm_err_module_http');
    case 'mitm_module_network_failed': return $r('app.string.mitm_err_module_network');
    case 'mitm_module_compile_failed': return $r('app.string.mitm_err_module_compile');
    case 'mitm_module_load_failed': return $r('app.string.mitm_err_module_load');
    case 'mitm_asset_too_large': return $r('app.string.mitm_err_asset_large');
    case 'mitm_canceled':
    case 'mitm_settings_unavailable': return $r('app.string.mitm_err_unavailable');
    case 'mitm_settings_io':
    case 'mitm_settings_apply_failed': return $r('app.string.mitm_err_generic');
    default: return code !== '' ? code : $r('app.string.mitm_err_generic');
  }
}

export const MITM_SAMPLE_YAML: string = `# ArkClash MITM 配置示例（也可直接开启页面顶部的托管开关免写 YAML）
mitm:
  enable: true
  hostname:
    - "httpbin.org"
    - "*.example.com"
  ports: [443]
  h2: true
  quic-downgrade: true
  auto-bypass-on-pinning: true

capture:
  enable: true
  recording: true
  max-entries: 500
  max-memory: 32MB
  max-body-size: 256KB
  redact-headers:
    - authorization
    - cookie

rewrite:
  - id: demo-reject
    name: 示例拦截
    tag: demo
    match: '^https://example\\.com/ads/'
    action: reject-200

map-local:
  - id: demo-mock
    name: 本地 JSON 响应
    tag: demo
    match: '^https://example\\.com/api/mock$'
    status: 200
    content-type: application/json
    body: '{"ok":true,"source":"arkclash-mitm"}'
`;
