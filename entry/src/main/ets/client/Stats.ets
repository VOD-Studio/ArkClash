import { http } from '@kit.NetworkKit';
import { hidebug } from '@kit.PerformanceAnalysisKit';
import { call } from '../shared/ControllerRequest';
import { ControllerSocket } from '../shared/ControllerSocket';

const LOCAL_OUTBOUNDS: string[] = ['DIRECT', 'REJECT', 'REJECT-DROP', 'PASS'];
export const MAX_MEMORY_TREND_POINTS = 40;
const MEMORY_TREND_WINDOW_MS = 60 * 60 * 1000;
const MEMORY_TREND_MERGE_MS = 1500;

interface StatsConnectionInfo {
  chains?: string[];
}

interface StatsConnectionsMessage {
  connections: StatsConnectionInfo[] | null;
}

interface StatsMemoryMessage {
  pssSwap?: number;
  rss?: number;
  inuse?: number;
}

export interface MemoryTrendPoint {
  id: number;
  time: number;
  totalBytes: number;
  appBytes: number;
  coreBytes: number;
}

export interface UiMemoryDetailSnapshot {
  vmTotalHeapBytes: number;
  vmHeapUsedBytes: number;
  vmAllArrayBytes: number;
  vmObjectUsedBytes: number;
  nativeHeapSizeBytes: number;
  nativeHeapAllocatedBytes: number;
  nativeHeapFreeBytes: number;
  graphicsAvailable: boolean;
  graphicsTotalBytes: number;
  graphicsDetailAvailable: boolean;
  graphicsGlBytes: number;
  graphicsGraphBytes: number;
  swapRssAvailable: boolean;
  swapRssBytes: number;
  rssLimitBytes: number;
  vmHeapLimitBytes: number;
  sampledAt: number;
}

export interface CoreMemoryProcessDetail {
  pssSwap: number;
  rss: number;
  vss: number;
  privateDirty: number;
  privateClean: number;
  sharedDirty: number;
  sharedClean: number;
  rssAnon?: number;
  rssFile?: number;
  rssShmem?: number;
  vmSwap?: number;
  vmHwm?: number;
  nativeHeapAllocated?: number;
  nativeHeapFree?: number;
  nativeHeapArena?: number;
  nativeHeapMmap?: number;
  threads?: number;
  openFds?: number;
}

export interface CoreMemoryCaptureDetail {
  recording: boolean;
  entries: number;
  maxEntries: number;
  bytes: number;
  maxBytes: number;
  evicted: number;
}

export interface CoreMemoryDiagnosticsDetail {
  liveConnections: number;
  recentConnections: number;
  recentLimit: number;
  dnsRecords: number;
  dnsLimit: number;
  logRecords: number;
  logLimit: number;
}

export interface CoreMemoryGeoDetail {
  totalBytes: number;
  geoipBytes: number;
  geositeBytes: number;
  mmdbBytes: number;
  asnBytes: number;
}

export interface CoreMemoryModulesDetail {
  tunAttached: boolean;
  tunIdleBytes: number;
  ioPoolMaxBytes: number;
  activeConnections: number;
  dnsCacheBudget: number;
  ruleCount: number;
  ruleProviderCount: number;
  ruleProviderRules: number;
  proxyCount: number;
  proxyProviderCount: number;
  capture?: CoreMemoryCaptureDetail;
  diagnostics: CoreMemoryDiagnosticsDetail;
  geo: CoreMemoryGeoDetail;
}

export interface CoreMemoryDetail {
  sampledAt: number;
  process: CoreMemoryProcessDetail;
  modules: CoreMemoryModulesDetail;
}

export interface CoreMemoryReclaimResult {
  reclaimedBufferBytes: number;
  pssSwap: number;
  rss: number;
}

/** 首页及详情抽屉共用的最近内存趋势窗口（纯内存有界缓冲，不触发额外采集）。 */
@ObservedV2
export class MemoryTrendHistory {
  @Trace points: MemoryTrendPoint[] = [];
  @Trace spanMs: number = 0;
  private metricKey: string = '';
  private nextPointId: number = 1;

  record(time: number, appBytes: number, coreBytes: number, metricKey: string): void {
    const totalBytes = Math.max(0, appBytes) + Math.max(0, coreBytes);
    if (!Number.isFinite(totalBytes) || totalBytes <= 0) {
      return;
    }
    let next = this.points.slice();
    if (this.metricKey !== metricKey) {
      this.metricKey = metricKey;
      next = [];
    }
    const cutoff = time - MEMORY_TREND_WINDOW_MS;
    if (next.length > 0 && time < next[next.length - 1].time) {
      next = [];
    }
    while (next.length > 0 && next[0].time < cutoff) {
      next.shift();
    }
    const mergeLast = next.length > 0 && time - next[next.length - 1].time < MEMORY_TREND_MERGE_MS;
    const point: MemoryTrendPoint = {
      id: mergeLast ? next[next.length - 1].id : this.nextPointId++,
      time: time,
      totalBytes: totalBytes,
      appBytes: Math.max(0, appBytes),
      coreBytes: Math.max(0, coreBytes)
    };
    if (mergeLast) {
      next[next.length - 1] = point;
    } else {
      next.push(point);
      if (next.length > MAX_MEMORY_TREND_POINTS) {
        next.shift();
      }
    }
    this.points = next;
    this.spanMs = next.length > 1 ? Math.max(0, next[next.length - 1].time - next[0].time) : 0;
  }

  reset(): void {
    this.metricKey = '';
    if (this.points.length > 0) {
      this.points = [];
    }
    if (this.spanMs !== 0) {
      this.spanMs = 0;
    }
  }
}

export async function fetchCoreMemoryDetail(filesDir: string): Promise<CoreMemoryDetail> {
  const raw = await call(filesDir, http.RequestMethod.GET, '/arkclash/memory/detail', undefined, 5000);
  return JSON.parse(raw) as CoreMemoryDetail;
}

export async function reclaimCoreMemory(filesDir: string): Promise<CoreMemoryReclaimResult> {
  const raw = await call(filesDir, http.RequestMethod.POST, '/arkclash/memory/reclaim', undefined, 5000);
  return JSON.parse(raw) as CoreMemoryReclaimResult;
}

@ObservedV2
export class ConnectionStats {
  @Trace active: number = 0;
  @Trace proxied: number = 0;
  @Trace direct: number = 0;
  @Trace received: boolean = false;
  @Trace sampledAt: number = 0;
  @Trace failed: boolean = false;
  private consumers: Set<string> = new Set<string>();
  private socket: ControllerSocket = new ControllerSocket('/connections?interval=1000',
    (text: string): void => this.update(text));

  start(filesDir: string, consumer: string = 'dashboard'): void {
    this.consumers.add(consumer);
    this.socket.start(filesDir);
  }

  stop(consumer: string = 'dashboard'): void {
    this.consumers.delete(consumer);
    if (this.consumers.size === 0) {
      this.socket.stop();
    }
  }

  reset(): void {
    this.active = 0;
    this.proxied = 0;
    this.direct = 0;
    this.sampledAt = 0;
    this.received = false;
    this.failed = false;
  }

  private update(text: string): void {
    if (this.consumers.size === 0) {
      return;
    }
    try {
      const connections = (JSON.parse(text) as StatsConnectionsMessage).connections ?? [];
      let direct = 0;
      let proxied = 0;
      for (const item of connections) {
        const chains = item.chains ?? [];
        if (chains.length === 0) {
          continue;
        }
        if (LOCAL_OUTBOUNDS.includes(chains[0])) {
          direct++;
        } else {
          proxied++;
        }
      }
      this.active = connections.length;
      this.direct = direct;
      this.proxied = proxied;
      this.received = true;
      this.failed = false;
      this.sampledAt = Date.now();
    } catch (e) {
      this.failed = true;
    }
  }
}

/** /arkclash/memory 同时推送 VPN 进程 PSS + SwapPss 与 RSS，与界面进程 hidebug 口径一致。 */
@ObservedV2
export class MemoryStats {
  @Trace coreBytes: number = 0;
  @Trace corePssSwapBytes: number = 0;
  @Trace received: boolean = false;
  @Trace sampledAt: number = 0;
  @Trace failed: boolean = false;
  private consumers: Set<string> = new Set<string>();
  private socket: ControllerSocket = new ControllerSocket('/arkclash/memory', (text: string): void => this.update(text));

  start(filesDir: string, consumer: string = 'dashboard'): void {
    this.consumers.add(consumer);
    this.socket.start(filesDir);
  }

  stop(consumer: string = 'dashboard'): void {
    this.consumers.delete(consumer);
    if (this.consumers.size === 0) {
      this.socket.stop();
    }
  }

  reset(): void {
    this.coreBytes = 0;
    this.corePssSwapBytes = 0;
    this.sampledAt = 0;
    this.received = false;
    this.failed = false;
  }

  private update(text: string): void {
    if (this.consumers.size === 0) {
      return;
    }
    try {
      const payload = JSON.parse(text) as StatsMemoryMessage;
      const rss = payload.rss !== undefined ? payload.rss : payload.inuse;
      const pssSwap = payload.pssSwap !== undefined ? payload.pssSwap : 0;
      if (rss === undefined || !Number.isFinite(rss) || rss < 0 || !Number.isFinite(pssSwap) || pssSwap < 0) {
        throw new Error('invalid memory sample');
      }
      if (rss === 0 && pssSwap === 0) {
        return;
      }
      this.coreBytes = rss;
      this.corePssSwapBytes = pssSwap;
      this.received = true;
      this.failed = false;
      this.sampledAt = Date.now();
    } catch (e) {
      this.failed = true;
    }
  }
}

@ObservedV2
export class UiMemoryStats {
  @Trace pssSwapBytes: number = 0;
  @Trace rssBytes: number = 0;
  @Trace vssBytes: number = 0;
  @Trace privateDirtyBytes: number = 0;
  @Trace privateCleanBytes: number = 0;
  @Trace sharedDirtyBytes: number = 0;
  @Trace sharedCleanBytes: number = 0;
  @Trace sampledAt: number = 0;
  @Trace failed: boolean = false;
  @Trace detail?: UiMemoryDetailSnapshot = undefined;
  private generation: number = 0;
  private reading: boolean = false;
  private detailReading: boolean = false;

  stop(): void {
    this.generation++;
  }

  async refresh(): Promise<void> {
    if (this.reading) {
      return;
    }
    const generation = this.generation;
    this.reading = true;
    try {
      const info = await hidebug.getAppNativeMemInfoAsync();
      if (generation !== this.generation) {
        return;
      }
      // API26 NativeMemInfo.pss 已含 SwapPss，不能再次加交换页。
      this.pssSwapBytes = Number(info.pss) * 1024;
      this.rssBytes = Number(info.rss) * 1024;
      this.vssBytes = Number(info.vss) * 1024;
      this.privateDirtyBytes = Number(info.privateDirty) * 1024;
      this.privateCleanBytes = Number(info.privateClean) * 1024;
      this.sharedDirtyBytes = Number(info.sharedDirty) * 1024;
      this.sharedCleanBytes = Number(info.sharedClean) * 1024;
      this.sampledAt = Date.now();
      this.failed = false;
    } catch (e) {
      if (generation === this.generation) {
        this.failed = true;
      }
    } finally {
      this.reading = false;
    }
  }

  /** 仅供内存详情抽屉按需采集 VM 堆、原生堆、GPU 显存与 Swap，不进入首页常驻轮询。 */
  async refreshDetail(): Promise<void> {
    if (this.detailReading) {
      return;
    }
    const generation = this.generation;
    this.detailReading = true;
    try {
      let vmTotalHeapBytes = 0;
      let vmHeapUsedBytes = 0;
      let vmAllArrayBytes = 0;
      try {
        const vm = hidebug.getAppVMMemoryInfo();
        vmTotalHeapBytes = Number(vm.totalHeap) * 1024;
        vmHeapUsedBytes = Number(vm.heapUsed) * 1024;
        vmAllArrayBytes = Number(vm.allArraySize) * 1024;
      } catch (_e) {
        // 忽略个别虚拟机统计不可用，保留其余字段。
      }

      let vmObjectUsedBytes = 0;
      try {
        vmObjectUsedBytes = Number(hidebug.getAppVMObjectUsedSize()) * 1024;
      } catch (_e) {
        vmObjectUsedBytes = 0;
      }

      // getNativeHeap* 返回单位为字节，与 NativeMemInfo/VMMemoryInfo 的 KiB 不同。
      let nativeHeapSizeBytes = 0;
      let nativeHeapAllocatedBytes = 0;
      let nativeHeapFreeBytes = 0;
      try {
        nativeHeapSizeBytes = Number(hidebug.getNativeHeapSize());
        nativeHeapAllocatedBytes = Number(hidebug.getNativeHeapAllocatedSize());
        nativeHeapFreeBytes = Number(hidebug.getNativeHeapFreeSize());
      } catch (_e) {
        nativeHeapSizeBytes = 0;
        nativeHeapAllocatedBytes = 0;
        nativeHeapFreeBytes = 0;
      }

      let swapRssAvailable = false;
      let swapRssBytes = 0;
      try {
        const rssInfo = hidebug.getRssInfo();
        swapRssBytes = Number(rssInfo.swapRss) * 1024;
        swapRssAvailable = true;
      } catch (_e) {
        swapRssAvailable = false;
      }

      let rssLimitBytes = 0;
      let vmHeapLimitBytes = 0;
      try {
        const limit = hidebug.getAppMemoryLimit();
        rssLimitBytes = Number(limit.rssLimit) * 1024;
        vmHeapLimitBytes = Number(limit.vmHeapLimit) * 1024;
      } catch (_e) {
        rssLimitBytes = 0;
        vmHeapLimitBytes = 0;
      }

      let graphicsAvailable = false;
      let graphicsTotalBytes = 0;
      let graphicsDetailAvailable = false;
      let graphicsGlBytes = 0;
      let graphicsGraphBytes = 0;
      try {
        // interval=2 秒避免高频跨进程读取图形服务阻塞。
        const graphics = await hidebug.getGraphicsMemorySummary(2);
        graphicsGlBytes = Math.max(0, graphics.gl) * 1024;
        graphicsGraphBytes = Math.max(0, graphics.graph) * 1024;
        graphicsTotalBytes = graphicsGlBytes + graphicsGraphBytes;
        graphicsAvailable = true;
        graphicsDetailAvailable = true;
      } catch (_e) {
        try {
          const totalKb = await hidebug.getGraphicsMemory();
          graphicsTotalBytes = Math.max(0, totalKb) * 1024;
          graphicsAvailable = true;
        } catch (_e2) {
          graphicsAvailable = false;
        }
      }

      if (generation !== this.generation) {
        return;
      }
      this.detail = {
        vmTotalHeapBytes: vmTotalHeapBytes,
        vmHeapUsedBytes: vmHeapUsedBytes,
        vmAllArrayBytes: vmAllArrayBytes,
        vmObjectUsedBytes: vmObjectUsedBytes,
        nativeHeapSizeBytes: nativeHeapSizeBytes,
        nativeHeapAllocatedBytes: nativeHeapAllocatedBytes,
        nativeHeapFreeBytes: nativeHeapFreeBytes,
        graphicsAvailable: graphicsAvailable,
        graphicsTotalBytes: graphicsTotalBytes,
        graphicsDetailAvailable: graphicsDetailAvailable,
        graphicsGlBytes: graphicsGlBytes,
        graphicsGraphBytes: graphicsGraphBytes,
        swapRssAvailable: swapRssAvailable,
        swapRssBytes: swapRssBytes,
        rssLimitBytes: rssLimitBytes,
        vmHeapLimitBytes: vmHeapLimitBytes,
        sampledAt: Date.now()
      };
    } finally {
      this.detailReading = false;
    }
  }
}

export const connectionStats: ConnectionStats = new ConnectionStats();
export const memoryStats: MemoryStats = new MemoryStats();
export const uiMemoryStats: UiMemoryStats = new UiMemoryStats();
export const memoryTrendHistory: MemoryTrendHistory = new MemoryTrendHistory();
