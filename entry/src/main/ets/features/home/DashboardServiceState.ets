import { ServiceCheckTask, ServiceResult, ServiceTarget } from '../../client/ServiceCheck';
import { ProbeStamp, proxyProbeInterrupted, RoutedProbeError, RoutedProbeFailure } from '../../client/ProbeProtocol';
import { PROBE_CONFIRM_MS, PROBE_RESUME_MS, PROBE_SETTLE_MS, PROBE_SLOTS, PROBE_THROTTLE_MS,
  transientProbeFailure } from '../../client/RoutedProbe';
import { serviceInfo } from './Services';

const RESULT_TTL_MS = 60000;
const TRANSIENT_FAILURE_TTL_MS = 10000;
const RECHECK_MS: number[] = [60000, 120000, 300000];

interface Retry {
  timer: number;
  confirming: boolean;
}

function recoverable(result: ServiceResult): boolean {
  return result.httpCode === 0 && (result.failure === 'timeout' || transientProbeFailure(result.failure) ||
    proxyProbeInterrupted(result.failure));
}

@ObservedV2
export class DashboardServiceState {
  @Trace results: Record<string, ServiceResult> = {};
  @Trace busy: boolean = false;
  @Trace bulkBusy: boolean = false;
  @Trace busyIds: string[] = [];
  @Trace failure: RoutedProbeFailure | '' = '';
  private filesDir: string = '';
  private route: string = '';
  private stamp?: ProbeStamp;
  private routed: boolean = false;
  private visible: boolean = false;
  private task?: ServiceCheckTask;
  private batchBusyIds: Set<string> = new Set<string>();
  private singleTasks: Map<string, ServiceCheckTask> = new Map<string, ServiceCheckTask>();
  private watchedIds: string[] = [];
  private attempted: Set<string> = new Set<string>();
  private retries: Map<string, Retry> = new Map<string, Retry>();
  private automaticPaused: boolean = false;
  private lastStartedAt: number = 0;
  private settle: number = -1;
  // 离屏时只记失效，不让旧页签重绘拖慢当前页动画。
  private staleRouteResults: boolean = false;

  observe(filesDir: string, route: string, routed: boolean, visible: boolean, ids: string[], stamp?: ProbeStamp): void {
    const transition = filesDir !== this.filesDir || routed !== this.routed || stamp?.scope !== this.stamp?.scope;
    const changed = transition || route !== this.route || stamp?.bootId !== this.stamp?.bootId ||
      stamp?.revision !== this.stamp?.revision;
    const moving = changed && !transition && stamp !== undefined;
    const entering = visible && !this.visible;
    const targetsChanged = ids.length !== this.watchedIds.length ||
      ids.some((id: string, index: number): boolean => id !== this.watchedIds[index]);
    if (changed) {
      this.abort();
      this.staleRouteResults = true;
      if (!moving) { this.lastStartedAt = 0; }
    } else if (visible && targetsChanged) {
      // 收起抽屉时只取消离开观察范围的单项，首屏正在检测的服务不重来。
      if (this.task !== undefined && this.busyIds.some((id: string): boolean => !ids.includes(id))) {
        this.abort();
      } else {
        for (const id of this.watchedIds) {
          if (ids.includes(id)) { continue; }
          this.singleTasks.get(id)?.cancel();
          this.singleTasks.delete(id);
          this.clearRetry(id);
        }
      }
    }
    if (visible && this.staleRouteResults) {
      this.staleRouteResults = false;
      if (Object.keys(this.results).length > 0) { this.results = {}; }
      this.failure = '';
    }
    if (changed || entering) { this.automaticPaused = false; }
    if (changed || entering || targetsChanged) { this.attempted.clear(); }
    this.filesDir = filesDir;
    this.route = route;
    this.stamp = stamp;
    this.routed = routed;
    this.visible = visible;
    this.watchedIds = ids;
    if (!routed) { this.abort(); return; }
    if (!visible) { this.suspend(); return; }
    if (moving) {
      const elapsed = Date.now() - this.lastStartedAt;
      const delay = Math.max(PROBE_SETTLE_MS, elapsed < 0 ? 0 : PROBE_THROTTLE_MS - elapsed);
      this.settle = setTimeout((): void => {
        this.settle = -1;
        this.startPending();
      }, delay);
    }
    this.startPending();
  }

  cancel(): void {
    this.automaticPaused = true;
    this.abort();
  }

  suspend(): void {
    this.visible = false;
    // 允许已经发出的一次性请求收尾，不启动下一行或后台复查。
    this.task?.finishActive();
    for (const task of this.singleTasks.values()) { task.finishActive(); }
    this.clearTimers();
    this.syncBusyState();
  }

  private clearRetry(id: string): void {
    const retry = this.retries.get(id);
    if (retry === undefined) { return; }
    clearTimeout(retry.timer);
    this.retries.delete(id);
  }

  private clearTimers(): void {
    clearTimeout(this.settle);
    this.settle = -1;
    for (const retry of this.retries.values()) { clearTimeout(retry.timer); }
    this.retries.clear();
  }

  private abort(): void {
    this.clearTimers();
    this.task?.cancel();
    this.task = undefined;
    this.batchBusyIds.clear();
    for (const task of this.singleTasks.values()) { task.cancel(); }
    this.singleTasks.clear();
    this.bulkBusy = false;
    this.syncBusyState();
  }

  private syncBusyState(): void {
    const next: string[] = [];
    for (const id of this.batchBusyIds) { next.push(id); }
    for (const id of this.singleTasks.keys()) { next.push(id); }
    for (const id of this.retries.keys()) {
      if (this.retries.get(id)?.confirming && !next.includes(id)) { next.push(id); }
    }
    if (this.settle !== -1) {
      for (const id of this.watchedIds) {
        if (!this.attempted.has(id) && !next.includes(id)) { next.push(id); }
      }
    }
    this.busy = this.task !== undefined || next.length > 0;
    // 不重复替换空数组，尤其避免在断开那一帧重算整个服务卡。
    if (next.length !== this.busyIds.length || next.some((id: string, i: number): boolean => id !== this.busyIds[i])) {
      this.busyIds = next;
    }
  }

  private fail(error: Error): void {
    this.failure = error instanceof RoutedProbeError ? error.reason : 'transport';
    if (this.failure === 'routeChanged') {
      this.abort();
      this.results = {};
    }
    for (const id of this.watchedIds) { this.attempted.add(id); }
  }

  // 代理断流先展示原因，等节点冷却后再复查。只有普通瞬断的首次确认才保持加载态。
  private scheduleRetry(id: string, step: number, resumeMs: number = 0): void {
    if (step > RECHECK_MS.length || this.retries.has(id)) { return; }
    const confirming = step === 0 && resumeMs === 0;
    const delay = resumeMs || (confirming ? PROBE_CONFIRM_MS : RECHECK_MS[step - 1]);
    const timer = setTimeout((): void => {
      if (this.retries.get(id)?.timer !== timer) { return; }
      this.retries.delete(id);
      if (this.visible && this.watchedIds.includes(id) && !this.automaticPaused) {
        this.checkOne(id, step);
      }
    }, delay);
    this.retries.set(id, { timer: timer, confirming: confirming });
  }

  private receive(result: ServiceResult, step: number): void {
    this.attempted.add(result.id);
    if (recoverable(result) && this.visible && this.watchedIds.includes(result.id) && !this.automaticPaused) {
      if (step < 0 && proxyProbeInterrupted(result.failure)) {
        this.scheduleRetry(result.id, 0, PROBE_RESUME_MS);
      } else if (step < 0 && result.failure !== 'timeout') {
        this.scheduleRetry(result.id, 0);
        return;
      } else {
        this.scheduleRetry(result.id, Math.max(1, step + 1));
      }
    }
    const merged: Record<string, ServiceResult> = {};
    for (const id of Object.keys(this.results)) { merged[id] = this.results[id]; }
    merged[result.id] = result;
    this.results = merged;
  }

  private startPending(): void {
    if (this.visible && !this.automaticPaused && !this.bulkBusy && this.settle === -1) {
      const now = Date.now();
      for (const id of this.watchedIds) {
        if (this.singleTasks.size >= PROBE_SLOTS) { break; }
        if (this.attempted.has(id) || this.singleTasks.has(id) || this.retries.has(id)) { continue; }
        this.attempted.add(id);
        const result = this.results[id];
        const interrupted = result !== undefined && proxyProbeInterrupted(result.failure);
        const ttl = interrupted ? PROBE_RESUME_MS :
          result !== undefined && recoverable(result) ? TRANSIENT_FAILURE_TTL_MS : RESULT_TTL_MS;
        if (result === undefined || now < result.checkedAt || now - result.checkedAt >= ttl) {
          this.checkOne(id, -1, true);
        } else if (interrupted) {
          this.scheduleRetry(id, 0, result.checkedAt + ttl - now);
        } else if (recoverable(result)) {
          this.scheduleRetry(id, 1);
        }
      }
    }
    this.syncBusyState();
  }

  async runSingle(id: string): Promise<void> {
    if (!this.visible || !this.routed || this.bulkBusy || this.retries.get(id)?.confirming) { return; }
    await this.checkOne(id, -1);
  }

  private async checkOne(id: string, step: number, grouped: boolean = false): Promise<void> {
    if (this.singleTasks.has(id) || this.batchBusyIds.has(id)) { return; }
    const info = serviceInfo(id);
    if (info === undefined) { return; }
    this.clearRetry(id);
    this.attempted.add(id);
    this.lastStartedAt = Date.now();
    const task = new ServiceCheckTask();
    this.singleTasks.set(id, task);
    this.failure = '';
    if (!grouped) { this.syncBusyState(); }
    try {
      const results = await task.run(this.filesDir, [{ id: id, url: info.url }], this.route, this.routed,
        undefined, this.stamp);
      if (this.singleTasks.get(id) === task && results.length > 0) { this.receive(results[0], step); }
    } catch (e) {
      if (this.singleTasks.get(id) === task) { this.fail(e as Error); }
    } finally {
      if (this.singleTasks.get(id) === task) {
        this.singleTasks.delete(id);
        this.startPending();
      }
    }
  }

  async run(ids: string[]): Promise<void> {
    if (!this.visible || !this.routed || this.bulkBusy) { return; }
    this.abort();
    this.automaticPaused = false;
    const targets: ServiceTarget[] = [];
    for (const id of ids) {
      const info = serviceInfo(id);
      if (info === undefined || this.batchBusyIds.has(id)) { continue; }
      this.attempted.add(id);
      this.batchBusyIds.add(id);
      targets.push({ id: id, url: info.url });
    }
    if (targets.length === 0) { return; }
    const task = new ServiceCheckTask();
    this.task = task;
    this.lastStartedAt = Date.now();
    this.bulkBusy = true;
    this.failure = '';
    this.syncBusyState();
    try {
      await task.run(this.filesDir, targets, this.route, this.routed, (result: ServiceResult): void => {
        if (this.task !== task) { return; }
        this.batchBusyIds.delete(result.id);
        this.receive(result, -1);
        this.syncBusyState();
      }, this.stamp);
    } catch (e) {
      if (this.task === task) { this.fail(e as Error); }
    } finally {
      if (this.task === task) {
        this.task = undefined;
        this.bulkBusy = false;
        this.batchBusyIds.clear();
        this.startPending();
      }
    }
  }
}

export const dashboardServiceState: DashboardServiceState = new DashboardServiceState();
