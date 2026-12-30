import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { writeTextAsync } from '../shared/Files';
import { newId, validProfileId } from '../shared/profiles/Store';
import { validRuleTargetName } from './AddedRules';
import { ProfileSettingsFile, readProfileSettings, saveProfileSettings } from './ProfileSettingsFile';

export interface MitmHttpEngineSettings {
  enabled: boolean;
  hostname: string[];
  ports: string[];
  maxBodySize: number;
}

export interface MitmCaptureSettings {
  enabled: boolean;
  recording: boolean;
  maxEntries: number;
  maxMemory: number;
  maxBodySize: number;
  maxWsFrames: number;
  includePlaintext: boolean;
  hostname: string[];
  redactHeaders: string[];
}

export interface MitmManagedRewrite {
  id: string;
  name: string;
  tag: string;
  enabled: boolean;
  urlMatch: string;
  method: string[];
  status: string[];
  contentType: string[];
  action: string;
  target?: string;
  op?: string;
  header?: string;
  value?: string;
  pattern?: string;
  regex?: string;
  find?: string;
  replacement?: string;
}

export interface MitmManagedMapLocal {
  id: string;
  name: string;
  tag: string;
  enabled: boolean;
  urlMatch: string;
  method: string[];
  path?: string;
  body?: string;
  bodyBase64?: string;
  status: number;
  contentType?: string;
  headers: Record<string, string>;
}

export interface MitmManagedScript {
  name: string;
  type: string;
  enabled: boolean;
  urlMatch: string;
  cron?: string;
  event?: string;
  scriptPath?: string;
  code?: string;
  argument: string;
  timeoutMs?: number;
  requiresBody: boolean;
  binaryBodyMode: boolean;
}

export interface MitmManagedModule {
  name: string;
  path?: string;
  url?: string;
  enabled: boolean;
  interval?: number;
  arguments: Record<string, string>;
  format?: string;
}

export interface MitmPolicyMapping {
  profile: string;
  module: string;
  source: string;
  target: string;
}

export interface MitmSettings {
  revision: string;
  enabled: boolean;
  tlsEnabled: boolean;
  hostname: string[];
  ports: string[];
  h2: boolean;
  quicDowngrade: boolean;
  skipCertVerify: boolean;
  autoBypassOnPinning: boolean;
  httpEngine: MitmHttpEngineSettings;
  capture: MitmCaptureSettings;
  rewrites: MitmManagedRewrite[];
  mapLocals: MitmManagedMapLocal[];
  scripts: MitmManagedScript[];
  modules: MitmManagedModule[];
  policyMappings: MitmPolicyMapping[];
}

export function defaultMitmHttpEngineSettings(): MitmHttpEngineSettings {
  return {
    enabled: false,
    hostname: [],
    ports: [],
    maxBodySize: 16 * 1024 * 1024
  };
}

export function defaultMitmCaptureSettings(): MitmCaptureSettings {
  return {
    enabled: true,
    recording: true,
    maxEntries: 500,
    maxMemory: 32 * 1024 * 1024,
    maxBodySize: 256 * 1024,
    maxWsFrames: 256,
    includePlaintext: true,
    hostname: [],
    redactHeaders: ['authorization', 'cookie', 'set-cookie']
  };
}

export function emptyMitmSettings(): MitmSettings {
  return {
    revision: 'default',
    enabled: false,
    tlsEnabled: true,
    hostname: [],
    ports: [],
    h2: true,
    quicDowngrade: true,
    skipCertVerify: false,
    autoBypassOnPinning: true,
    httpEngine: defaultMitmHttpEngineSettings(),
    capture: defaultMitmCaptureSettings(),
    rewrites: [],
    mapLocals: [],
    scripts: [],
    modules: [],
    policyMappings: []
  };
}

function cleanStringList(input: string[] | undefined): string[] {
  if (!Array.isArray(input)) {
    return [];
  }
  const out: string[] = [];
  for (const item of input) {
    if (typeof item !== 'string') {
      continue;
    }
    const trimmed = item.trim();
    if (trimmed !== '' && !/[\x00\r\n]/.test(trimmed) && !out.includes(trimmed)) {
      out.push(trimmed);
    }
  }
  return out;
}

function cleanRecord(input: Record<string, string> | undefined): Record<string, string> {
  const out: Record<string, string> = {};
  if (input === undefined || input === null || typeof input !== 'object') {
    return out;
  }
  for (const key of Object.keys(input)) {
    const k = key.trim();
    const v = input[key];
    if (k !== '' && typeof v === 'string') {
      out[k] = v;
    }
  }
  return out;
}

function checkedPolicyMappings(input: MitmPolicyMapping[] = []): MitmPolicyMapping[] {
  if (!Array.isArray(input) || input.length > 256) {
    throw new Error('mitm_policy_invalid');
  }
  if (input.length === 0) { return []; }
  const seen = new Set<string>();
  const encoder = new util.TextEncoder();
  return input.map<MitmPolicyMapping>((m: MitmPolicyMapping): MitmPolicyMapping => {
    if (!validProfileId(m.profile) || m.module.trim() === '' || /[\x00\r\n]/.test(m.module) ||
      !validRuleTargetName(m.source) || !validRuleTargetName(m.target) ||
      encoder.encodeInto(m.module).byteLength > 1024 || encoder.encodeInto(m.source).byteLength > 1024 ||
      encoder.encodeInto(m.target).byteLength > 1024) {
      throw new Error('mitm_policy_invalid');
    }
    const key = `${m.profile}\x00${m.module}\x00${m.source}`;
    if (seen.has(key)) { throw new Error('mitm_policy_duplicate'); }
    seen.add(key);
    return { profile: m.profile, module: m.module, source: m.source, target: m.target };
  });
}

function normalizeMitmSettings(raw: MitmSettings): MitmSettings {
  if (raw === null || typeof raw !== 'object' || typeof raw.revision !== 'string' ||
    raw.revision.trim() === '' || raw.revision.length > 80) {
    throw new Error('mitm_settings_invalid');
  }
  const base = emptyMitmSettings();
  const he = raw.httpEngine ?? base.httpEngine;
  const cap = raw.capture ?? base.capture;
  const rewrites: MitmManagedRewrite[] = Array.isArray(raw.rewrites) ?
    raw.rewrites.map<MitmManagedRewrite>((item: MitmManagedRewrite): MitmManagedRewrite => {
      const normalized: MitmManagedRewrite = {
        id: (item.id ?? '').trim(),
        name: (item.name ?? '').trim(),
        tag: (item.tag ?? '').trim(),
        enabled: item.enabled !== false,
        urlMatch: (item.urlMatch ?? '').trim(),
        method: cleanStringList(item.method),
        status: cleanStringList(item.status),
        contentType: cleanStringList(item.contentType),
        action: (item.action ?? '').trim()
      };
      if (item.target !== undefined && item.target.trim() !== '') { normalized.target = item.target.trim(); }
      if (item.op !== undefined && item.op.trim() !== '') { normalized.op = item.op.trim(); }
      if (item.header !== undefined && item.header.trim() !== '') { normalized.header = item.header.trim(); }
      if (item.value !== undefined) { normalized.value = item.value; }
      if (item.pattern !== undefined && item.pattern !== '') { normalized.pattern = item.pattern; }
      if (item.regex !== undefined && item.regex !== '') { normalized.regex = item.regex; }
      if (item.find !== undefined && item.find !== '') { normalized.find = item.find; }
      if (item.replacement !== undefined) { normalized.replacement = item.replacement; }
      return normalized;
    }) : [];
  const mapLocals: MitmManagedMapLocal[] = Array.isArray(raw.mapLocals) ?
    raw.mapLocals.map<MitmManagedMapLocal>((item: MitmManagedMapLocal): MitmManagedMapLocal => {
      const normalized: MitmManagedMapLocal = {
        id: (item.id ?? '').trim(),
        name: (item.name ?? '').trim(),
        tag: (item.tag ?? '').trim(),
        enabled: item.enabled !== false,
        urlMatch: (item.urlMatch ?? '').trim(),
        method: cleanStringList(item.method),
        status: typeof item.status === 'number' && Number.isInteger(item.status) ? item.status : 200,
        headers: cleanRecord(item.headers)
      };
      if (item.path !== undefined && item.path.trim() !== '') { normalized.path = item.path.trim(); }
      if (item.body !== undefined) { normalized.body = item.body; }
      if (item.bodyBase64 !== undefined && item.bodyBase64.trim() !== '') { normalized.bodyBase64 = item.bodyBase64.trim(); }
      if (item.contentType !== undefined && item.contentType.trim() !== '') { normalized.contentType = item.contentType.trim(); }
      return normalized;
    }) : [];
  const scripts: MitmManagedScript[] = Array.isArray(raw.scripts) ?
    raw.scripts.map<MitmManagedScript>((item: MitmManagedScript): MitmManagedScript => {
      const normalized: MitmManagedScript = {
        name: (item.name ?? '').trim(),
        type: (item.type ?? '').trim(),
        enabled: item.enabled !== false,
        urlMatch: (item.urlMatch ?? '').trim(),
        argument: item.argument ?? '',
        requiresBody: item.requiresBody === true,
        binaryBodyMode: item.binaryBodyMode === true
      };
      if (item.cron !== undefined && item.cron.trim() !== '') { normalized.cron = item.cron.trim(); }
      if (item.event !== undefined && item.event.trim() !== '') { normalized.event = item.event.trim(); }
      if (item.scriptPath !== undefined && item.scriptPath.trim() !== '') { normalized.scriptPath = item.scriptPath.trim(); }
      if (item.code !== undefined && item.code.trim() !== '') { normalized.code = item.code; }
      if (item.timeoutMs !== undefined && Number.isInteger(item.timeoutMs) && item.timeoutMs > 0) {
        normalized.timeoutMs = item.timeoutMs;
      }
      return normalized;
    }) : [];
  const modules: MitmManagedModule[] = Array.isArray(raw.modules) ?
    raw.modules.map<MitmManagedModule>((item: MitmManagedModule): MitmManagedModule => {
      const normalized: MitmManagedModule = {
        name: (item.name ?? '').trim(),
        enabled: item.enabled !== false,
        arguments: cleanRecord(item.arguments)
      };
      if (item.path !== undefined && item.path.trim() !== '') { normalized.path = item.path.trim(); }
      if (item.url !== undefined && item.url.trim() !== '') { normalized.url = item.url.trim(); }
      if (item.interval !== undefined && Number.isInteger(item.interval) && item.interval > 0) {
        normalized.interval = item.interval;
      }
      if (item.format !== undefined && item.format.trim() !== '') { normalized.format = item.format.trim(); }
      return normalized;
    }) : [];

  return {
    revision: raw.revision,
    enabled: raw.enabled === true,
    tlsEnabled: raw.tlsEnabled !== false,
    hostname: cleanStringList(raw.hostname),
    ports: cleanStringList(raw.ports),
    h2: raw.h2 !== false,
    quicDowngrade: raw.quicDowngrade !== false,
    skipCertVerify: raw.skipCertVerify === true,
    autoBypassOnPinning: raw.autoBypassOnPinning !== false,
    httpEngine: {
      enabled: he.enabled === true,
      hostname: cleanStringList(he.hostname),
      ports: cleanStringList(he.ports),
      maxBodySize: typeof he.maxBodySize === 'number' && he.maxBodySize >= 1024 ?
        Math.round(he.maxBodySize) : base.httpEngine.maxBodySize
    },
    capture: {
      enabled: cap.enabled !== false,
      recording: cap.recording !== false,
      maxEntries: typeof cap.maxEntries === 'number' && cap.maxEntries >= 1 ?
        Math.min(10000, Math.round(cap.maxEntries)) : base.capture.maxEntries,
      maxMemory: typeof cap.maxMemory === 'number' && cap.maxMemory >= 1024 * 1024 ?
        Math.min(512 * 1024 * 1024, Math.round(cap.maxMemory)) : base.capture.maxMemory,
      maxBodySize: typeof cap.maxBodySize === 'number' && cap.maxBodySize >= 1024 ?
        Math.min(32 * 1024 * 1024, Math.round(cap.maxBodySize)) : base.capture.maxBodySize,
      maxWsFrames: typeof cap.maxWsFrames === 'number' && cap.maxWsFrames >= 0 ?
        Math.min(4096, Math.round(cap.maxWsFrames)) : base.capture.maxWsFrames,
      includePlaintext: cap.includePlaintext !== false,
      hostname: cleanStringList(cap.hostname),
      redactHeaders: cleanStringList(cap.redactHeaders)
    },
    rewrites: rewrites,
    mapLocals: mapLocals,
    scripts: scripts,
    modules: modules,
    policyMappings: checkedPolicyMappings(raw.policyMappings)
  };
}

export function cloneMitmSettings(source: MitmSettings): MitmSettings {
  return normalizeMitmSettings(source);
}

const storage: ProfileSettingsFile<MitmSettings> = {
  fileName: 'mitm-settings.json',
  endpoint: '/arkclash/mitm/settings',
  errorPrefix: 'mitm_settings',
  defaults: emptyMitmSettings,
  checked: normalizeMitmSettings
};

export function readMitmSettings(filesDir: string): Promise<MitmSettings> {
  return readProfileSettings<MitmSettings>(filesDir, storage);
}

export function saveMitmSettings(context: common.UIAbilityContext, expectedRevision: string,
  draft: MitmSettings): Promise<MitmSettings> {
  const payload = cloneMitmSettings(draft);
  payload.revision = newId('mitm.');
  return saveProfileSettings<MitmSettings>(context, storage, expectedRevision, payload);
}

function sanitizeAssetFileName(rawName: string, fallbackExt: string): string {
  const cleaned = rawName.trim().replace(/[^a-zA-Z0-9._-]/g, '_').replace(/^\.+/, '');
  const base = cleaned === '' ? `asset_${Date.now()}${fallbackExt}` : cleaned;
  // 内核按文件后缀识别模块格式，长文件名也要保留后缀。
  return base.slice(-80);
}

async function ensureDir(path: string): Promise<void> {
  try {
    await fs.mkdir(path, true);
  } catch (_error) {
    // 目录已存在时静默忽略。
  }
}

/** 将用户选择的本地模块、脚本或 Map Local 文件安全写入内核隔离目录 `mitm/<kind>/`，返回相对路径。 */
export async function importMitmSandboxAsset(filesDir: string, kind: 'modules' | 'scripts' | 'map-local',
  fileName: string, content: string): Promise<string> {
  const fallbackExt = kind === 'modules' ? '.sgmodule' : (kind === 'scripts' ? '.js' : '.txt');
  const safeName = `${Date.now()}_${sanitizeAssetFileName(fileName, fallbackExt)}`;
  const relativePath = `mitm/${kind}/${safeName}`;
  await ensureDir(`${filesDir}/mitm`);
  await ensureDir(`${filesDir}/mitm/${kind}`);
  await writeTextAsync(`${filesDir}/${relativePath}`, content);
  return relativePath;
}

export async function readImportedDocumentText(uri: string): Promise<string> {
  const file = await fs.open(uri, fs.OpenMode.READ_ONLY);
  try {
    const stat = await fs.stat(file.fd);
    if (stat.size > 4 * 1024 * 1024) {
      throw new Error('mitm_asset_too_large');
    }
    const buf = new ArrayBuffer(stat.size);
    const read = await fs.read(file.fd, buf);
    const bytes = new Uint8Array(buf, 0, read);
    let text = '';
    const chunk = 8192;
    for (let i = 0; i < bytes.length; i += chunk) {
      const slice = bytes.subarray(i, Math.min(bytes.length, i + chunk));
      text += decodeUtf8Bytes(slice);
    }
    return text;
  } finally {
    await fs.close(file);
  }
}

function decodeUtf8Bytes(bytes: Uint8Array): string {
  // 简化分段 UTF-8 解码，避免超大文件一次性分配过长参数表。
  let result = '';
  let i = 0;
  while (i < bytes.length) {
    const c = bytes[i++];
    if (c < 0x80) {
      result += String.fromCharCode(c);
    } else if ((c & 0xE0) === 0xC0 && i < bytes.length) {
      result += String.fromCharCode(((c & 0x1F) << 6) | (bytes[i++] & 0x3F));
    } else if ((c & 0xF0) === 0xE0 && i + 1 < bytes.length) {
      const c2 = bytes[i++];
      const c3 = bytes[i++];
      result += String.fromCharCode(((c & 0x0F) << 12) | ((c2 & 0x3F) << 6) | (c3 & 0x3F));
    } else if ((c & 0xF8) === 0xF0 && i + 2 < bytes.length) {
      const c2 = bytes[i++];
      const c3 = bytes[i++];
      const c4 = bytes[i++];
      const cp = (((c & 0x07) << 18) | ((c2 & 0x3F) << 12) | ((c3 & 0x3F) << 6) | (c4 & 0x3F)) - 0x10000;
      result += String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF));
    } else {
      result += '\uFFFD';
    }
  }
  return result;
}
