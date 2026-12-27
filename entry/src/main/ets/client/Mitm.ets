import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { call, callRaw } from '../shared/ControllerRequest';
import { emptyMitmSettings, MitmSettings, readMitmSettings } from './MitmSettings';

export interface MitmPinningEvent {
  timestamp_unix_secs: number;
  client_ip: string | null;
  host: string;
  alert: string;
  bypass_activated: boolean;
}

export interface MitmPinningBypass {
  client_ip: string;
  host: string;
  expires_at_unix_secs: number;
  remaining_secs: number;
}

export interface MitmRuntimeStatus {
  enabled: boolean;
  ca_fingerprint: string | null;
  leaf_cache_size: number;
  auto_bypass_on_pinning: boolean;
  pinning_events: MitmPinningEvent[];
  pinning_bypasses: MitmPinningBypass[];
}

export interface MitmRuleSummary {
  id: string;
  name: string;
  tag: string;
  kind: string;
  pattern: string;
  enabled: boolean;
  hits: number;
}

export interface MitmModuleWarning {
  module: string;
  line: number;
  directive: string;
  reason: string;
}

export interface MitmModuleSummary {
  name: string;
  format: string | null;
  source: string;
  enabled: boolean;
  sha256: string | null;
  last_updated: number;
  mitm_hostnames: number;
  rewrites: number;
  map_locals: number;
  scripts: number;
  rules: number;
  warnings: MitmModuleWarning[];
}

export interface MitmScriptConsoleEntry {
  level?: string;
  message: string;
  timestamp_unix_ms?: number;
}

export interface MitmScriptSummary {
  name: string;
  type: string;
  source: string;
  module: string | null;
  enabled: boolean;
  run_count: number;
  error_count: number;
  last_run_at_unix_ms: number | null;
  last_duration_ms: number | null;
  last_error: string | null;
  recent_logs: MitmScriptConsoleEntry[];
}

export interface MitmScriptRunResult {
  ok?: boolean;
  duration_ms?: number;
  error?: string | null;
  logs?: MitmScriptConsoleEntry[];
}

export interface MitmScriptStoreList {
  entries: Record<string, string>;
  count: number;
}

export interface MitmCaptureTimings {
  dns_ms?: number;
  connect_ms?: number;
  tls_ms?: number;
  send_ms?: number;
  wait_ms?: number;
  receive_ms?: number;
  total_ms?: number;
}

export interface MitmReplayRequestPayload {
  method?: string;
  url?: string;
  headers?: Array<[string, string]>;
  body?: string;
  body_base64?: string;
  timeout_ms?: number;
  follow_redirects?: boolean;
  max_redirects?: number;
  skip_rewrites?: boolean;
  proxy?: string;
}

export interface MitmReplayResponse {
  capture_id: number | null;
  status: number;
  reason: string;
  http_version: string;
  effective_url: string;
  headers: Array<[string, string]>;
  timings: MitmCaptureTimings;
  body_size: number;
  truncated: boolean;
  short_circuited: boolean;
  rule_tags: string[];
  body: string;
  body_encoding: 'utf-8' | 'base64';
}

interface MitmRewritesResponse {
  rules: MitmRuleSummary[];
}

interface MitmRewritePatchResponse {
  updated: MitmRuleSummary[];
}

interface MitmModulesResponse {
  modules: MitmModuleSummary[];
}

interface MitmScriptsResponse {
  scripts: MitmScriptSummary[];
}

interface MitmCaRegenerateBody {
  bootId: string;
}

interface MitmCaRegenerateResult {
  caFingerprint: string;
}

interface MitmStorePutBody {
  value: string;
}

interface MitmToggleBody {
  enabled: boolean;
}

interface MitmRewritePatchBody {
  id?: string;
  name?: string;
  tag?: string;
  enabled: boolean;
}

export interface MitmCaptureStateSnapshot {
  enabled: boolean;
  recording: boolean;
  entry_count: number;
  memory_bytes: number;
  evicted_count: number;
  max_entries: number;
  max_memory: number;
  max_body_size: number;
  max_ws_frames: number;
}

export function emptyMitmRuntimeStatus(): MitmRuntimeStatus {
  return {
    enabled: false,
    ca_fingerprint: null,
    leaf_cache_size: 0,
    auto_bypass_on_pinning: false,
    pinning_events: [],
    pinning_bypasses: []
  };
}

export function emptyMitmCaptureState(): MitmCaptureStateSnapshot {
  return {
    enabled: false,
    recording: false,
    entry_count: 0,
    memory_bytes: 0,
    evicted_count: 0,
    max_entries: 0,
    max_memory: 0,
    max_body_size: 0,
    max_ws_frames: 0
  };
}

export async function fetchMitmStatus(filesDir: string): Promise<MitmRuntimeStatus> {
  const raw = await call(filesDir, http.RequestMethod.GET, '/mitm/status');
  return JSON.parse(raw) as MitmRuntimeStatus;
}

export async function fetchMitmCaptureState(filesDir: string): Promise<MitmCaptureStateSnapshot> {
  const raw = await call(filesDir, http.RequestMethod.GET, '/mitm/capture/state');
  return JSON.parse(raw) as MitmCaptureStateSnapshot;
}

export async function fetchMitmCaPem(filesDir: string): Promise<string> {
  return call(filesDir, http.RequestMethod.GET, '/mitm/ca?format=pem');
}

export async function fetchMitmCaDer(filesDir: string): Promise<ArrayBuffer> {
  const result = await callRaw(filesDir, http.RequestMethod.GET, '/mitm/ca?format=der');
  return result.data;
}

export async function exportMitmCaCertificate(context: common.UIAbilityContext,
  format: 'pem' | 'der'): Promise<boolean> {
  const fileName = format === 'pem' ? 'arkclash-mitm-ca.crt' : 'arkclash-mitm-ca.der';
  const payload: ArrayBuffer = format === 'pem' ?
    new util.TextEncoder().encodeInto(await fetchMitmCaPem(context.filesDir)).buffer as ArrayBuffer :
    await fetchMitmCaDer(context.filesDir);
  return saveBinaryDocument(context, fileName, payload);
}

export async function saveBinaryDocument(context: common.UIAbilityContext, fileName: string,
  payload: ArrayBuffer): Promise<boolean> {
  const options = new picker.DocumentSaveOptions();
  options.newFileNames = [fileName];
  const targets = await new picker.DocumentViewPicker(context).save(options);
  if (targets.length === 0) {
    return false;
  }
  const file = await fs.open(targets[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    try {
      const written = await fs.write(file.fd, payload);
      if (written !== payload.byteLength) {
        throw new Error('mitm_export_incomplete');
      }
      await fs.fsync(file.fd);
    } finally {
      await fs.close(file);
    }
  } catch (error) {
    try { await fs.unlink(targets[0]); } catch (_cleanup) {}
    throw error as Error;
  }
  return true;
}

export async function regenerateMitmCa(filesDir: string, bootId: string): Promise<string> {
  const body: MitmCaRegenerateBody = { bootId: bootId };
  const raw = await call(filesDir, http.RequestMethod.POST, '/arkclash/mitm/ca/regenerate',
    JSON.stringify(body), 15000);
  const parsed = JSON.parse(raw) as MitmCaRegenerateResult;
  return parsed.caFingerprint ?? '';
}

export async function fetchMitmRewrites(filesDir: string): Promise<MitmRuleSummary[]> {
  const raw = await call(filesDir, http.RequestMethod.GET, '/mitm/rewrites');
  const parsed = JSON.parse(raw) as MitmRewritesResponse;
  return Array.isArray(parsed.rules) ? parsed.rules : [];
}

export async function patchMitmRewriteById(filesDir: string, id: string,
  enabled: boolean): Promise<MitmRuleSummary[]> {
  const body: MitmRewritePatchBody = { id: id, enabled: enabled };
  const raw = await call(filesDir, http.RequestMethod.PATCH, '/mitm/rewrites', JSON.stringify(body));
  const parsed = JSON.parse(raw) as MitmRewritePatchResponse;
  return Array.isArray(parsed.updated) ? parsed.updated : [];
}

export async function patchMitmRewriteByTag(filesDir: string, tag: string,
  enabled: boolean): Promise<MitmRuleSummary[]> {
  const body: MitmRewritePatchBody = { tag: tag, enabled: enabled };
  const raw = await call(filesDir, http.RequestMethod.PATCH, '/mitm/rewrites', JSON.stringify(body));
  const parsed = JSON.parse(raw) as MitmRewritePatchResponse;
  return Array.isArray(parsed.updated) ? parsed.updated : [];
}

export async function fetchMitmModules(filesDir: string): Promise<MitmModuleSummary[]> {
  const raw = await call(filesDir, http.RequestMethod.GET, '/mitm/modules');
  const parsed = JSON.parse(raw) as MitmModulesResponse;
  return Array.isArray(parsed.modules) ? parsed.modules : [];
}

export async function toggleMitmModule(filesDir: string, name: string,
  enabled: boolean): Promise<MitmModuleSummary> {
  const body: MitmToggleBody = { enabled: enabled };
  const raw = await call(filesDir, http.RequestMethod.PATCH,
    `/mitm/modules/${encodeURIComponent(name)}`, JSON.stringify(body), 30000);
  return JSON.parse(raw) as MitmModuleSummary;
}

export async function refreshMitmModule(filesDir: string, name: string): Promise<MitmModuleSummary> {
  const raw = await call(filesDir, http.RequestMethod.PUT,
    `/mitm/modules/${encodeURIComponent(name)}`, undefined, 60000);
  return JSON.parse(raw) as MitmModuleSummary;
}

export async function fetchMitmScripts(filesDir: string): Promise<MitmScriptSummary[]> {
  const raw = await call(filesDir, http.RequestMethod.GET, '/mitm/scripts');
  const parsed = JSON.parse(raw) as MitmScriptsResponse;
  return Array.isArray(parsed.scripts) ? parsed.scripts : [];
}

export async function toggleMitmScript(filesDir: string, name: string,
  enabled: boolean): Promise<MitmScriptSummary> {
  const body: MitmToggleBody = { enabled: enabled };
  const raw = await call(filesDir, http.RequestMethod.PATCH,
    `/mitm/scripts/${encodeURIComponent(name)}`, JSON.stringify(body));
  return JSON.parse(raw) as MitmScriptSummary;
}

export async function runMitmScriptNow(filesDir: string, name: string): Promise<MitmScriptRunResult> {
  const raw = await call(filesDir, http.RequestMethod.POST,
    `/mitm/scripts/${encodeURIComponent(name)}/run`, undefined, 60000);
  return JSON.parse(raw) as MitmScriptRunResult;
}

export async function fetchMitmScriptStore(filesDir: string): Promise<MitmScriptStoreList> {
  const raw = await call(filesDir, http.RequestMethod.GET, '/mitm/scripts/store');
  const parsed = JSON.parse(raw) as MitmScriptStoreList;
  return {
    entries: parsed.entries ?? {},
    count: parsed.count ?? 0
  };
}

export async function putMitmScriptStoreValue(filesDir: string, key: string, value: string): Promise<void> {
  const body: MitmStorePutBody = { value: value };
  await call(filesDir, http.RequestMethod.PUT, `/mitm/scripts/store/${encodeURIComponent(key)}`,
    JSON.stringify(body));
}

export async function deleteMitmScriptStoreKey(filesDir: string, key: string): Promise<void> {
  await call(filesDir, http.RequestMethod.DELETE, `/mitm/scripts/store/${encodeURIComponent(key)}`);
}

export async function executeMitmReplay(filesDir: string, payload: MitmReplayRequestPayload,
  captureId?: number): Promise<MitmReplayResponse> {
  const path = captureId !== undefined ? `/mitm/captures/${captureId}/replay` : '/mitm/replay';
  const raw = await call(filesDir, http.RequestMethod.POST, path, JSON.stringify(payload), 60000, 16 * 1024 * 1024);
  return JSON.parse(raw) as MitmReplayResponse;
}

/** 轻量 MITM 运行态摘要：供工具一级页「MITM」行与条件露出的「抓包」行订阅，避免重绘整页。 */
@ObservedV2
export class MitmSummaryState {
  @Trace loaded: boolean = false;
  @Trace managedEnabled: boolean = false;
  @Trace runtimeEnabled: boolean = false;
  @Trace captureEnabled: boolean = false;
  @Trace recording: boolean = false;
  @Trace captureCount: number = 0;
  @Trace settings: MitmSettings = emptyMitmSettings();
  private generation: number = 0;

  async refresh(filesDir: string, coreReady: boolean): Promise<void> {
    const gen = ++this.generation;
    let nextSettings = this.settings;
    let runtimeEnabled = false;
    let captureEnabled = false;
    let recording = false;
    let captureCount = 0;

    const tasks: Promise<void>[] = [
      readMitmSettings(filesDir).then((loaded: MitmSettings): void => {
        nextSettings = loaded;
      }).catch((): void => {})
    ];
    if (coreReady) {
      tasks.push(
        fetchMitmStatus(filesDir).then((st: MitmRuntimeStatus): void => {
          runtimeEnabled = st.enabled;
        }).catch((): void => {}),
        fetchMitmCaptureState(filesDir).then((cap: MitmCaptureStateSnapshot): void => {
          captureEnabled = cap.enabled;
          recording = cap.recording;
          captureCount = cap.entry_count;
        }).catch((): void => {})
      );
    }
    await Promise.all(tasks);
    if (gen !== this.generation) {
      return;
    }
    this.settings = nextSettings;
    const managed = nextSettings.enabled;
    if (this.managedEnabled !== managed) { this.managedEnabled = managed; }
    if (this.runtimeEnabled !== runtimeEnabled) { this.runtimeEnabled = runtimeEnabled; }
    const effectiveCap = coreReady ? captureEnabled : (managed && nextSettings.capture.enabled);
    if (this.captureEnabled !== effectiveCap) { this.captureEnabled = effectiveCap; }
    if (this.recording !== recording) { this.recording = recording; }
    if (this.captureCount !== captureCount) { this.captureCount = captureCount; }
    if (!this.loaded) { this.loaded = true; }
  }
}

export const mitmSummary: MitmSummaryState = new MitmSummaryState();
