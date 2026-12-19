import { fileIo as fs } from '@kit.CoreFileKit';
import { listDir } from '../shared/Files';
import { crashBuild, CrashEvidence, CrashFrame, CRASH_REPORT_AGE_MS, FaultParams } from './CrashReport';

const GO_CRASH_FILE = /^core-crash(?:-(\d{13}))?\.txt$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const FILE_READ_LIMIT = 256 * 1024;
const CORRELATION_MS = 15000;

interface GoCrashHost {
  incidentId: string;
  pid: number;
  startedAt: number;
  appVersion: string;
  osApi: number;
  abi: string;
}

export interface GoCrashEvidence {
  pid: number;
  startedAt: number;
  evidence: CrashEvidence;
}

function goFunction(line: string): string {
  const call = line.trim();
  // 实参可包含地址；接收者的括号属于函数名。
  const functionName = call.replace(/\([^()]*\)(?:\.\.\.)?$/, '');
  if (functionName === call || functionName.length > 240 ||
    !/^[A-Za-z0-9_./-]+(?:(?:\[[A-Za-z0-9_.]*\])|(?:\.\(\*?[A-Za-z0-9_]+\)\.[A-Za-z0-9_.]+))?$/.test(functionName) ||
    !/[A-Za-z]/.test(functionName) ||
    functionName.split('/').some((part: string): boolean => part === '' || part === '.' || part === '..') ||
    /(?:^|[^\d.])\d{1,3}(?:\.\d{1,3}){3}(?:$|[^\d.])/.test(functionName)) {
    return '';
  }
  return functionName;
}

export function goCrashFrames(text: string): CrashFrame[] | undefined {
  // 两个内核共用归档目录。Munin v1 的 go_runtime 不接收 Rust 栈；原生崩溃由系统事件上报。
  if (text.startsWith('panic: Rust thread ')) { return undefined; }
  const lines = text.slice(0, FILE_READ_LIMIT).split('\n');
  if (!lines.slice(0, 12).some((line: string): boolean => /^(?:panic: |fatal error: )/.test(line.trim()))) {
    return undefined;
  }
  const frames: CrashFrame[] = [];
  // Go traceback 把出错的运行中协程排在其他协程之前。
  const start = lines.findIndex((line: string): boolean => /^goroutine \d+ .*\[running(?:, [^\]]+)?\]:/.test(line));
  if (start < 0) { return frames; }
  for (let i = start + 1; i < lines.length && frames.length < 64; i++) {
    const line = lines[i];
    if (line.trim() === '' || line.startsWith('goroutine ') || line.startsWith('created by ')) { break; }
    if (/^\s/.test(line)) { continue; }
    const name = goFunction(line);
    if (name !== '') {
      frames.push({ type: 'go', function: name });
    }
  }
  return frames;
}

export async function collectGoCrashes(filesDir: string, since: number, now: number): Promise<GoCrashEvidence[]> {
  const directory = `${filesDir}/logs`;
  const items: Map<string, GoCrashEvidence> = new Map();
  for (const name of await listDir(directory)) {
    const match = GO_CRASH_FILE.exec(name);
    if (match === null) { continue; }
    const path = `${directory}/${name}`;
    const sidecar = `${path}.host.json`;
    try {
      const before = await fs.readText(sidecar, { offset: 0, length: 1024 });
      const host = JSON.parse(before) as GoCrashHost;
      const build = crashBuild(host.appVersion, host.abi, host.osApi);
      if (build === undefined || !UUID.test(host.incidentId) || !Number.isSafeInteger(host.startedAt) ||
        !Number.isInteger(host.pid) || host.pid <= 0) { continue; }
      const info = await fs.stat(path);
      const at = match[1] !== undefined ? Number(match[1]) : Math.round(info.mtime * 1000);
      if (info.size === 0 || at < since || at < host.startedAt - 1000 || at < now - CRASH_REPORT_AGE_MS ||
        at > now + CORRELATION_MS) { continue; }
      const frames = goCrashFrames(await fs.readText(path, { offset: 0, length: FILE_READ_LIMIT }));
      // 跨进程轮转可能发生在任意两次读取之间。两次读到同一个宿主才接收正文。
      if (frames === undefined || (await fs.readText(sidecar, { offset: 0, length: 1024 })) !== before) { continue; }
      items.set(host.incidentId, {
        pid: host.pid, startedAt: host.startedAt,
        evidence: {
          key: `go:${host.incidentId}`, at: at, incidentId: host.incidentId,
          kind: 'go_panic', process: 'vpn', source: 'go_runtime', build: build, frames: frames
        }
      });
    } catch (_error) {}
  }
  return Array.from(items.values());
}

export function associateNativeAbort(native: CrashEvidence, params: FaultParams, go: GoCrashEvidence[]): void {
  if (native.kind !== 'native_crash' || native.process !== 'vpn' || native.signal?.number !== 6 ||
    params.pid === undefined || params.pid <= 0) { return; }
  const uptime = params.process_life_time;
  const matching = go.filter((candidate: GoCrashEvidence): boolean => {
    const evidence = candidate.evidence;
    return candidate.pid === params.pid && Math.abs(native.at - evidence.at) <= CORRELATION_MS &&
      candidate.startedAt <= native.at && evidence.build.app_version === native.build.app_version &&
      evidence.build.abi === native.build.abi &&
      (uptime === undefined || (uptime >= 0 &&
        Math.abs(native.at - uptime * 1000 - candidate.startedAt) <= CORRELATION_MS));
  });
  if (matching.length === 1) { native.incidentId = matching[0].evidence.incidentId; }
}
