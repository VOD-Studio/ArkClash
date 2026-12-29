import { ServiceCheckTask, ServiceResult, ServiceTarget } from '../../client/ServiceCheck';
import { RoutedProbeError, RoutedProbeFailure } from '../../client/ProbeProtocol';
import { serviceInfo } from './Services';

const RESULT_TTL_MS = 60000;
const TRANSIENT_FAILURE_TTL_MS = 10000;

// 短暂断流后，回到首页或展开列表时尽早补测；停留在原页不轮询。
function resultTtl(result: ServiceResult): number {
  const failure = result.failure;
  return failure === 'tlsClosed' || failure === 'dial' || failure === 'timeout' || failure === 'transport' ?
    TRANSIENT_FAILURE_TTL_MS : RESULT_TTL_MS;
}

@ObservedV2
export class DashboardServiceState {
  @Trace results: Record<string, ServiceResult> = {};
  @Trace busy: boolean = false;
  // 仅点击顶部「全部检测」时置位，让顶部按钮进入 loading 并可取消；单项点击与自动补测只在对应行显示 loading。
  @Trace bulkBusy: boolean = false;
  @Trace busyIds: string[] = [];
  @Trace failure: RoutedProbeFailure | '' = '';
  private generation: number = 0;
  private filesDir: string = '';
  private route: string = '';
  private routed: boolean = false;
  private visible: boolean = false;
  private task?: ServiceCheckTask;
  private batchBusyIds: Set<string> = new Set<string>();
  private singleTasks: Map<string, ServiceCheckTask> = new Map<string, ServiceCheckTask>();
  private watchedIds: string[] = [];
  private attempted: Set<string> = new Set<string>();
  private automaticPaused: boolean = false;
  // 首页不可见期间发生路由变更时延后清空 @Trace results，避免离屏页签重绘拖慢当前页动画。
  private staleRouteResults: boolean = false;

  private clearResultsIfNeeded(): void {
    if (Object.keys(this.results).length > 0) {
      this.results = {};
    }
    this.failure = '';
  }

  observe(filesDir: string, route: string, routed: boolean, visible: boolean, ids: string[]): void {
    const routeChanged = filesDir !== this.filesDir || route !== this.route || routed !== this.routed;
    const entering = visible && !this.visible;
    const targetsChanged = ids.length !== this.watchedIds.length ||
      ids.some((id: string, index: number): boolean => id !== this.watchedIds[index]);
    if (routeChanged) {
      this.abort();
      if (visible) {
        this.staleRouteResults = false;
        this.clearResultsIfNeeded();
      } else {
        this.staleRouteResults = true;
      }
    } else if (visible && this.staleRouteResults) {
      this.staleRouteResults = false;
      this.clearResultsIfNeeded();
    } else if (visible && targetsChanged && this.busyIds.some((id: string): boolean => !ids.includes(id))) {
      this.abort();
    }
    if (routeChanged || entering) {
      this.automaticPaused = false;
    }
    if (routeChanged || entering || targetsChanged) {
      this.attempted.clear();
      for (const id of this.busyIds) {
        this.attempted.add(id);
      }
    }
    this.filesDir = filesDir;
    this.route = route;
    this.routed = routed;
    this.visible = visible;
    this.watchedIds = ids;
    // 离页不中断已有的一次性检测，避免切页再切回重新加载；仅在断开/路由变更时中止，且离页后不新起检测。
    if (!routed) {
      this.abort();
    } else if (visible) {
      this.startPending();
    }
  }

  cancel(): void {
    this.automaticPaused = true;
    this.abort();
  }

  suspend(): void {
    this.visible = false;
    if (!this.routed) {
      this.abort();
    }
  }

  private syncBusyState(): void {
    const active = this.task !== undefined || this.singleTasks.size > 0;
    if (this.busy !== active) {
      this.busy = active;
    }
    const nextIds: string[] = [];
    for (const id of this.batchBusyIds) {
      nextIds.push(id);
    }
    for (const id of this.singleTasks.keys()) {
      if (!nextIds.includes(id)) {
        nextIds.push(id);
      }
    }
    // 没有进行中的检测时不换数组：换成新的空数组也会让读它的服务格全部重算，断开那一帧白白多出约 4ms。
    if (nextIds.length === 0) {
      if (this.busyIds.length > 0) {
        this.busyIds = [];
      }
      return;
    }
    if (nextIds.length !== this.busyIds.length ||
      nextIds.some((id: string, index: number): boolean => id !== this.busyIds[index])) {
      this.busyIds = nextIds;
    }
  }

  private abort(): void {
    this.generation++;
    this.task?.cancel();
    this.task = undefined;
    this.batchBusyIds.clear();
    for (const task of this.singleTasks.values()) {
      task.cancel();
    }
    this.singleTasks.clear();
    this.bulkBusy = false;
    this.syncBusyState();
  }

  private fail(error: Error): void {
    this.failure = error instanceof RoutedProbeError ? error.reason : 'transport';
    if (this.failure === 'routeChanged') {
      // 单项检测也可能先收到旧出口的 409；同代其他任务不再有权回填。
      this.abort();
      this.results = {};
    }
    for (const id of this.watchedIds) {
      this.attempted.add(id);
    }
  }

  private publishResult(result: ServiceResult): void {
    const merged: Record<string, ServiceResult> = {};
    for (const id of Object.keys(this.results)) {
      merged[id] = this.results[id];
    }
    merged[result.id] = result;
    this.results = merged;
  }

  private startPending(): void {
    if (!this.visible || this.busy || this.automaticPaused) {
      return;
    }
    const now = Date.now();
    const pending: string[] = [];
    for (const id of this.watchedIds) {
      if (this.attempted.has(id)) {
        continue;
      }
      const result = this.results[id];
      if (result === undefined || now < result.checkedAt || now - result.checkedAt >= resultTtl(result)) {
        pending.push(id);
      } else {
        // 本次展示已经命中缓存，不因后续状态通知或其他检测完成而再次补测。
        this.attempted.add(id);
      }
    }
    if (pending.length > 0) {
      this.run(pending, false);
    }
  }

  async runSingle(id: string): Promise<void> {
    if (!this.visible || this.bulkBusy || this.singleTasks.has(id) || this.batchBusyIds.has(id)) {
      return;
    }
    const info = serviceInfo(id);
    if (info === undefined) {
      return;
    }
    this.attempted.add(id);
    const generation = this.generation;
    const task = new ServiceCheckTask();
    this.singleTasks.set(id, task);
    this.failure = '';
    this.syncBusyState();
    try {
      await task.run(this.filesDir, [{ id: id, url: info.url }], this.route, this.routed, (result: ServiceResult): void => {
        if (generation !== this.generation || this.singleTasks.get(id) !== task) {
          return;
        }
        this.publishResult(result);
      });
    } catch (e) {
      if (generation === this.generation && this.singleTasks.get(id) === task) {
        this.fail(e as Error);
      }
    } finally {
      if (generation === this.generation && this.singleTasks.get(id) === task) {
        this.singleTasks.delete(id);
        this.syncBusyState();
        if (!this.busy) {
          this.startPending();
        }
      }
    }
  }

  async run(ids: string[], bulk: boolean = true): Promise<void> {
    if (!this.visible) {
      return;
    }
    if (bulk) {
      if (this.bulkBusy) {
        return;
      }
      // 发起全量检测前取消尚未完成的单项/自动任务，避免双路抢占探测槽位。
      if (this.busy) {
        this.abort();
      }
    } else if (this.busy) {
      return;
    }
    const targets: ServiceTarget[] = [];
    for (const id of ids) {
      this.attempted.add(id);
      const info = serviceInfo(id);
      if (info !== undefined) {
        targets.push({ id: id, url: info.url });
      }
    }
    if (targets.length === 0) {
      return;
    }
    const generation = ++this.generation;
    const task = new ServiceCheckTask();
    this.task = task;
    this.bulkBusy = bulk;
    this.failure = '';
    this.batchBusyIds.clear();
    for (const target of targets) {
      this.batchBusyIds.add(target.id);
    }
    this.syncBusyState();
    try {
      await task.run(this.filesDir, targets, this.route, this.routed, (result: ServiceResult): void => {
        if (generation !== this.generation) {
          return;
        }
        this.publishResult(result);
        this.batchBusyIds.delete(result.id);
        this.syncBusyState();
      });
    } catch (e) {
      if (generation === this.generation) {
        this.fail(e as Error);
      }
    } finally {
      if (generation === this.generation) {
        this.task = undefined;
        this.bulkBusy = false;
        this.batchBusyIds.clear();
        this.syncBusyState();
        this.startPending();
      }
    }
  }
}

export const dashboardServiceState: DashboardServiceState = new DashboardServiceState();
