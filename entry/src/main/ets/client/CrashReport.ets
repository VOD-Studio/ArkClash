import { releaseVersionFromBundle } from '../shared/ReleaseVersion';

const APPLICATION_VERSION = /^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})(?:-beta\.[1-9]\d?)?$/;
const FRAME_LIMIT = 64;
const STACK_LIMIT = 64 * 1024;
const OWN_LIBRARIES = ['libclash.so', 'libarkclash.so', 'libarkstore.so', 'libarkstore_impl.so'];

export const CRASH_REPORT_LIMIT = 64 * 1024;
export const CRASH_REPORT_AGE_MS = 7 * 24 * 60 * 60 * 1000;

export type CrashKind = 'arkts_crash' | 'native_crash' | 'app_freeze' | 'go_panic';
export type CrashProcess = 'ui' | 'vpn' | 'other';

export interface CrashBuild {
  app_version: string;
  abi: string;
  os_api: number;
}

export interface FaultSignal {
  signo?: number;
  code?: number;
  address?: string;
}

export interface FaultFrame {
  file?: string;
  symbol?: string;
  pc?: string;
  offset?: number; // 指令在函数内的字节偏移
  buildId?: string;
}

interface FaultException {
  name?: string;
  message?: string;
  stack?: string;
  signal?: FaultSignal;
  thread_name?: string;
  frames?: FaultFrame[];
}

interface FaultMemory {
  rss?: number;
}

export interface FaultParams {
  time?: number;
  crash_type?: string;
  bundle_version?: string;
  release_type?: string;
  cpu_abi?: string;
  process_name?: string;
  app_running_unique_id?: string;
  uuid?: string;
  pid?: number;
  foreground?: boolean;
  process_life_time?: number;
  memory?: FaultMemory;
  exception?: FaultException;
  external_log?: string[];
}

interface ReportSignal {
  number: number;
  code: number;
}

export interface CrashFrame {
  type: 'native' | 'arkts' | 'go';
  module?: string;
  relative_pc?: string;
  elf_build_id?: string;
  line?: number;
  column?: number;
  function?: string;
}

export interface CrashEvidence {
  key: string;
  at: number;
  kind: CrashKind;
  source: 'hiappevent' | 'go_runtime';
  process: CrashProcess;
  build: CrashBuild;
  signal?: ReportSignal;
  frames: CrashFrame[];
  incidentId?: string;
}

export interface CrashReport {
  schema_version: number;
  event_id: string;
  occurred_at: string;
  kind: CrashKind;
  source: 'hiappevent' | 'go_runtime';
  process: CrashProcess;
  build: CrashBuild;
  signal?: ReportSignal;
  frames: CrashFrame[];
  incident_id?: string;
}

export function crashBuild(version: string, cpuAbi: string, osApi: number): CrashBuild | undefined {
  const release = releaseVersionFromBundle(version);
  const abi = cpuAbi === 'aarch64' || cpuAbi === 'arm64' ? 'arm64-v8a' : cpuAbi;
  if (!APPLICATION_VERSION.test(release) || (abi !== 'arm64-v8a' && abi !== 'x86_64') ||
    !Number.isInteger(osApi) || osApi < 1 || osApi > 255) {
    return undefined;
  }
  return { app_version: release, abi: abi, os_api: osApi };
}

function faultSignal(value: FaultSignal | undefined): ReportSignal | undefined {
  const number = value?.signo ?? 0;
  const code = value?.code ?? 0;
  if (!Number.isInteger(number) || number < 1 || number > 64 ||
    !Number.isInteger(code) || code < -2147483648 || code > 2147483647) {
    return undefined;
  }
  return { number: number, code: code };
}

function nativeFrame(frame: FaultFrame): CrashFrame | undefined {
  const file = frame.file ?? '';
  const module = file.split('/').pop() ?? '';
  const own = OWN_LIBRARIES.includes(module);
  const system = /^\/(?:system|vendor)\/lib(?:64)?\//.test(file) &&
    /^(?:lib)?[A-Za-z_][A-Za-z0-9_+-]{0,105}\.so(?:\.\d+)*$/.test(module) && module.length <= 128;
  const pc = frame.pc ?? '';
  if ((!own && !system) || !/^(?:0x)?[0-9a-f]{1,16}$/i.test(pc)) {
    return undefined;
  }
  const buildId = frame.buildId ?? '';
  return {
    type: 'native', module: module, relative_pc: `0x${pc.toLowerCase().replace(/^0x/, '')}`,
    elf_build_id: /^(?:[0-9a-f]{2}){4,64}$/i.test(buildId) ? buildId.toLowerCase() : undefined
  };
}

export function arktsFrames(stack: string): CrashFrame[] {
  const frames: CrashFrame[] = [];
  for (const line of stack.slice(0, STACK_LIMIT).split('\n')) {
    // 只提取调用位置中的应用模块键。异常消息和函数名可能包含用户输入。
    const match = /^\s*at\s+(?:[^()\r\n]*\()?((?:entry\|)?(?:entry\/)?src\/main\/ets\/[\w/.-]+\.(?:ets|ts|js|abc)):(\d+):(\d+)\)?\s*$/.exec(line);
    if (match === null || match[1].length > 240 ||
      match[1].split('/').some((part: string): boolean => part === '' || part === '.' || part === '..') ||
      /(?:^|[^\d.])\d{1,3}(?:\.\d{1,3}){3}(?:$|[^\d.])/.test(match[1])) {
      continue;
    }
    const row = Number(match[2]);
    const col = Number(match[3]);
    if (row >= 1 && row <= 1000000 && col <= 1000000) {
      frames.push({ type: 'arkts', module: match[1], line: row, column: col });
    }
    if (frames.length === FRAME_LIMIT) { break; }
  }
  return frames;
}

export function systemEvidence(freeze: boolean, params: FaultParams, role: CrashProcess,
  osApi: number, fallbackAbi: string): CrashEvidence | undefined {
  const at = params.time ?? 0;
  const build = crashBuild(params.bundle_version ?? '', params.cpu_abi || fallbackAbi, osApi);
  const kind: CrashKind | undefined = freeze ? 'app_freeze' :
    params.crash_type === 'NativeCrash' ? 'native_crash' :
      params.crash_type === 'JsError' ? 'arkts_crash' : undefined;
  if (kind === undefined || !Number.isSafeInteger(at) || at <= 0 || build === undefined) { return undefined; }

  const frames: CrashFrame[] = [];
  for (const frame of params.exception?.frames?.slice(0, FRAME_LIMIT) ?? []) {
    const clean = nativeFrame(frame);
    if (clean !== undefined) { frames.push(clean); }
  }
  if (kind !== 'native_crash' && frames.length === 0) {
    frames.push(...arktsFrames(params.exception?.stack ?? ''));
  }
  const run = params.app_running_unique_id ?? '';
  const runKey = /^[0-9a-z-]{1,96}$/i.test(run) ? run : String(params.pid ?? 0);
  const signature = params.uuid ?? '';
  const faultKey = /^[0-9a-f]{8,128}$/i.test(signature) ? signature : '';
  return {
    key: `system:${kind}:${role}:${at}:${runKey}:${faultKey}`, at: at, kind: kind, process: role,
    source: 'hiappevent', build: build, frames: frames,
    signal: kind === 'native_crash' ? faultSignal(params.exception?.signal) : undefined
  };
}

export function reportFromEvidence(evidence: CrashEvidence, id: string): CrashReport {
  return {
    schema_version: 1, event_id: id, occurred_at: new Date(evidence.at).toISOString(),
    kind: evidence.kind, source: evidence.source, process: evidence.process, build: evidence.build,
    signal: evidence.signal, frames: evidence.frames, incident_id: evidence.incidentId
  };
}
