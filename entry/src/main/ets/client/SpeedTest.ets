import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { registerMemoryTrimmer } from '../shared/MemoryTrim';
import { newId } from '../shared/profiles/Store';
import { CONTROLLER_ADDRESS, readRuntime, RuntimeConfig } from '../shared/Runtime';

export const DEFAULT_SPEED_TEST_URL = 'https://speed.cloudflare.com/__down?bytes=25000000';
export const DEFAULT_SPEED_TEST_DURATION_MS = 8000;
export const DEFAULT_SPEED_TEST_MAX_BYTES = 25 * 1024 * 1024;
const SPEED_TEST_SOCKET_GUARD_EXTRA_MS = 15000;
const MAX_QUEUED_SPEED_TESTS = 512;
const MAX_SHARED_SPEEDS = 4096;

export type ProxySpeedPhase = 'idle' | 'queued' | 'running';

export interface ProxySpeedTarget {
  key: string;
  profile: string;
  name: string;
  id: string;
  group: string;
  expectedBootId: string;
  expectedRevision: number;
  url?: string;
  durationMs?: number;
  maxBytes?: number;
}

export interface ProxySpeedResult {
  /** 大于 0 为平均下载速度（字节/秒）；-1 为超时；-2 为失败。 */
  bps: number;
  bytes: number;
  elapsedMs: number;
  error: string;
}

export interface ProxySpeedUpdate {
  key: string;
  phase: ProxySpeedPhase;
  instantBps: number;
  avgBps: number;
  bytes: number;
  elapsedMs: number;
  result?: ProxySpeedResult;
  noConclusion: boolean;
}

export interface SpeedTestWireFrame {
  bytes?: number;
  elapsedMs?: number;
  instantBps?: number;
  avgBps?: number;
  done?: boolean;
  error?: string;
}

const sharedProxySpeeds: Map<string, number> = new Map<string, number>();
const sharedProxySpeedOrder: string[] = [];
let sharedProxySpeedTrimmerRegistered: boolean = false;

function sharedProxySpeedKey(bootId: string, configRevision: number, id: string): string {
  return JSON.stringify([bootId, configRevision, id]);
}

export function getSharedProxySpeed(bootId: string, configRevision: number, id: string): number | undefined {
  if (bootId === '' || id === '') {
    return undefined;
  }
  return sharedProxySpeeds.get(sharedProxySpeedKey(bootId, configRevision, id));
}

export function recordSharedProxySpeed(bootId: string, configRevision: number, id: string, bps: number): void {
  if (bootId === '' || id === '') {
    return;
  }
  const key = sharedProxySpeedKey(bootId, configRevision, id);
  if (!sharedProxySpeeds.has(key)) {
    sharedProxySpeedOrder.push(key);
  }
  sharedProxySpeeds.set(key, bps);
  if (!sharedProxySpeedTrimmerRegistered) {
    sharedProxySpeedTrimmerRegistered = true;
    registerMemoryTrimmer('shared-proxy-speeds', (): void => {
      sharedProxySpeeds.clear();
      sharedProxySpeedOrder.length = 0;
    });
  }
  if (sharedProxySpeedOrder.length > MAX_SHARED_SPEEDS) {
    const oldest = sharedProxySpeedOrder.shift();
    if (oldest !== undefined) {
      sharedProxySpeeds.delete(oldest);
    }
  }
}

export function speedTestPath(target: ProxySpeedTarget): string {
  let path = `/arkclash/speedtest?profile=${encodeURIComponent(target.profile)}` +
    `&id=${encodeURIComponent(target.id)}&group=${encodeURIComponent(target.group)}` +
    `&expectedBootId=${encodeURIComponent(target.expectedBootId)}` +
    `&expectedRevision=${target.expectedRevision}`;
  if (target.url !== undefined && target.url !== '') {
    path += `&url=${encodeURIComponent(target.url)}`;
  }
  if (target.durationMs !== undefined && target.durationMs > 0) {
    path += `&durationMs=${Math.round(target.durationMs)}`;
  }
  if (target.maxBytes !== undefined && target.maxBytes > 0) {
    path += `&maxBytes=${Math.round(target.maxBytes)}`;
  }
  return path;
}

export function parseSpeedTestFrame(text: string): SpeedTestWireFrame | undefined {
  try {
    const parsed = JSON.parse(text) as SpeedTestWireFrame;
    if (typeof parsed.done !== 'boolean') {
      return undefined;
    }
    return parsed;
  } catch (_e) {
    return undefined;
  }
}

export function speedTestErrorCode(error: string): number {
  return error === 'speedtest_timeout' ? -1 : -2;
}

export class ProxySpeedBatch {
  id: string = newId('speed.');
  owner: string;
  pending: Set<string> = new Set<string>();
  cancelled: boolean = false;
  onUpdate: (update: ProxySpeedUpdate) => void;
  onFinish: () => void;

  constructor(owner: string, onUpdate: (update: ProxySpeedUpdate) => void, onFinish: () => void) {
    this.owner = owner;
    this.onUpdate = onUpdate;
    this.onFinish = onFinish;
  }
}

class ProxySpeedJob {
  target: ProxySpeedTarget;
  filesDir: string;
  batch: ProxySpeedBatch;
  phase: ProxySpeedPhase = 'queued';
  socket?: webSocket.WebSocket;
  guardTimer: number = -1;
  cancelled: boolean = false;

  constructor(filesDir: string, target: ProxySpeedTarget, batch: ProxySpeedBatch) {
    this.filesDir = filesDir;
    this.target = target;
    this.batch = batch;
  }
}

/**
 * 单并发串行下载测速调度器：每次只打开一路 WebSocket，关闭套接字即同步中止内核下载并释放连接。
 */
class ProxySpeedScheduler {
  private queue: ProxySpeedJob[] = [];
  private active?: ProxySpeedJob;
  private batches: Map<string, ProxySpeedBatch> = new Map<string, ProxySpeedBatch>();

  start(filesDir: string, owner: string, targets: ProxySpeedTarget[],
    onUpdate: (update: ProxySpeedUpdate) => void, onFinish: () => void): ProxySpeedBatch {
    this.cancelOwner(owner);
    const unique: Map<string, ProxySpeedTarget> = new Map<string, ProxySpeedTarget>();
    for (const target of targets) {
      unique.set(target.key, target);
    }
    if (unique.size > MAX_QUEUED_SPEED_TESTS) {
      throw new Error('proxy_speed_capacity');
    }
    const batch = new ProxySpeedBatch(owner, onUpdate, onFinish);
    this.batches.set(batch.id, batch);
    unique.forEach((target: ProxySpeedTarget, key: string): void => {
      const job = new ProxySpeedJob(filesDir, target, batch);
      batch.pending.add(key);
      this.queue.push(job);
      batch.onUpdate({
        key: key, phase: 'queued', instantBps: 0, avgBps: 0, bytes: 0, elapsedMs: 0, noConclusion: false
      });
    });
    if (batch.pending.size === 0) {
      Promise.resolve().then((): void => this.finishBatch(batch));
    }
    this.pump();
    return batch;
  }

  cancelOwner(owner: string): void {
    const owned: ProxySpeedBatch[] = [];
    this.batches.forEach((batch: ProxySpeedBatch): void => {
      if (batch.owner === owner) {
        owned.push(batch);
      }
    });
    for (const batch of owned) {
      batch.cancelled = true;
      batch.pending.clear();
      this.batches.delete(batch.id);
    }
    if (this.active !== undefined && this.active.batch.owner === owner) {
      const current = this.active;
      this.active = undefined;
      current.cancelled = true;
      this.cleanupJob(current);
    }
    this.queue = this.queue.filter((job: ProxySpeedJob): boolean => {
      if (job.batch.owner === owner) {
        job.cancelled = true;
        return false;
      }
      return true;
    });
    this.pump();
  }

  private cleanupJob(job: ProxySpeedJob): void {
    if (job.guardTimer !== -1) {
      clearTimeout(job.guardTimer);
      job.guardTimer = -1;
    }
    const socket = job.socket;
    job.socket = undefined;
    if (socket !== undefined) {
      socket.off('open');
      socket.off('message');
      socket.off('close');
      socket.off('error');
      socket.close().catch((): void => {});
    }
  }

  private pump(): void {
    if (this.active !== undefined) {
      return;
    }
    while (this.queue.length > 0) {
      const job = this.queue.shift();
      if (job === undefined || job.cancelled || job.batch.cancelled) {
        continue;
      }
      this.active = job;
      job.phase = 'running';
      job.batch.onUpdate({
        key: job.target.key, phase: 'running', instantBps: 0, avgBps: 0, bytes: 0, elapsedMs: 0, noConclusion: false
      });
      this.execute(job);
      return;
    }
  }

  private execute(job: ProxySpeedJob): void {
    let settled = false;
    const finish = (result: ProxySpeedResult | undefined, noConclusion: boolean): void => {
      if (settled) {
        return;
      }
      settled = true;
      this.cleanupJob(job);
      if (this.active === job) {
        this.active = undefined;
      }
      if (!job.cancelled && !job.batch.cancelled) {
        if (result !== undefined) {
          recordSharedProxySpeed(job.target.expectedBootId, job.target.expectedRevision, job.target.id, result.bps);
        }
        job.batch.onUpdate({
          key: job.target.key,
          phase: 'idle',
          instantBps: result !== undefined && result.bps > 0 ? result.bps : 0,
          avgBps: result !== undefined && result.bps > 0 ? result.bps : 0,
          bytes: result?.bytes ?? 0,
          elapsedMs: result?.elapsedMs ?? 0,
          result: result,
          noConclusion: noConclusion
        });
        job.batch.pending.delete(job.target.key);
        if (job.batch.pending.size === 0) {
          this.finishBatch(job.batch);
        }
      }
      this.pump();
    };

    readRuntime(job.filesDir).then((runtime: RuntimeConfig | undefined): void => {
      if (settled || job.cancelled || job.batch.cancelled) {
        return;
      }
      if (runtime === undefined) {
        finish(undefined, true);
        return;
      }
      const socket = webSocket.createWebSocket();
      job.socket = socket;
      const limitMs = (job.target.durationMs ?? DEFAULT_SPEED_TEST_DURATION_MS) + SPEED_TEST_SOCKET_GUARD_EXTRA_MS;
      job.guardTimer = setTimeout((): void => {
        finish({ bps: -1, bytes: 0, elapsedMs: limitMs, error: 'speedtest_timeout' }, false);
      }, limitMs);

      socket.on('message', (error: BusinessError, data: string | ArrayBuffer): void => {
        if (settled || job.cancelled || job.batch.cancelled || job.socket !== socket) {
          return;
        }
        if (error || typeof data !== 'string') {
          return;
        }
        const frame = parseSpeedTestFrame(data);
        if (frame === undefined) {
          return;
        }
        const bytes = typeof frame.bytes === 'number' && frame.bytes >= 0 ? frame.bytes : 0;
        const elapsedMs = typeof frame.elapsedMs === 'number' && frame.elapsedMs >= 0 ? frame.elapsedMs : 0;
        const instantBps = typeof frame.instantBps === 'number' && frame.instantBps >= 0 ? frame.instantBps : 0;
        const avgBps = typeof frame.avgBps === 'number' && frame.avgBps >= 0 ? frame.avgBps : 0;
        if (!frame.done) {
          job.batch.onUpdate({
            key: job.target.key,
            phase: 'running',
            instantBps: instantBps,
            avgBps: avgBps,
            bytes: bytes,
            elapsedMs: elapsedMs,
            noConclusion: false
          });
          return;
        }
        const errCode = frame.error ?? '';
        if (errCode === 'speedtest_profile_changed' || errCode === 'speedtest_canceled') {
          finish(undefined, true);
        } else if (errCode !== '') {
          finish({ bps: speedTestErrorCode(errCode), bytes: bytes, elapsedMs: elapsedMs, error: errCode }, false);
        } else {
          const finalBps = Math.max(1, Math.round(avgBps));
          finish({ bps: finalBps, bytes: bytes, elapsedMs: elapsedMs, error: '' }, false);
        }
      });

      const onDrop = (): void => {
        if (!settled && job.socket === socket) {
          finish(undefined, true);
        }
      };
      socket.on('close', onDrop);
      socket.on('error', onDrop);
      socket.on('open', (error: BusinessError): void => {
        if (error && !settled && job.socket === socket) {
          finish(undefined, true);
        }
      });

      const header: Record<string, string> = { 'Authorization': `Bearer ${runtime.secret}` };
      socket.connect(`ws://${CONTROLLER_ADDRESS}${speedTestPath(job.target)}`,
        { header: header, pingInterval: 0, pongTimeout: 0 })
        .then((created: boolean): void => {
          if (created === false) {
            onDrop();
          }
        })
        .catch((): void => { onDrop(); });
    }).catch((): void => {
      finish(undefined, true);
    });
  }

  private finishBatch(batch: ProxySpeedBatch): void {
    this.batches.delete(batch.id);
    if (!batch.cancelled) {
      batch.onFinish();
    }
  }
}

const proxySpeedScheduler: ProxySpeedScheduler = new ProxySpeedScheduler();

export function testProxySpeeds(filesDir: string, owner: string, targets: ProxySpeedTarget[],
  onUpdate: (update: ProxySpeedUpdate) => void, onFinish: () => void): ProxySpeedBatch {
  return proxySpeedScheduler.start(filesDir, owner, targets, onUpdate, onFinish);
}

export function cancelProxySpeedOwner(owner: string): void {
  proxySpeedScheduler.cancelOwner(owner);
}
