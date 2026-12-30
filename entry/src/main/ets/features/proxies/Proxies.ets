import { connection } from '../../client/Connection';
import { requestTailscaleLogin, RuntimeProxyTarget } from '../../client/LocalProxyCore';
import { ProfileEvent, ProfileEvents } from '../../client/ProfileCommands';
import { ProxySnapshot, PROXY_TEST_URL, readOfflineProxies, readOnlineProxies } from '../../client/Proxies';
import { KeyedListSource } from '../../components/KeyedListSource';
import {
  proxyColumnCount, proxyGroupNames,
  ProxyStyle, ProxyViewState, validProxyView
} from './ProxyLogic';
import { ProxyAppearance } from './ProxyAppearance';
import { ProxyViewPatch } from './ProxyPreferences';
import { ProxySelectionSession } from './ProxySelection';
import { ProxySpeedSession } from './ProxySpeedTests';
import { ProxyNodeTarget, ProxyTestSession } from './ProxyTests';
import {
  applyProxyDelayViews, applyProxyPickedViews, buildProxyViews, ProxyBrowserInput,
  ProxyGroupView, ProxyLocateTarget, ProxyNodeRow, ProxyNodeView, proxyPickKey, syncProxyGroupRows
} from './ProxyView';

// 定位到的节点高亮这么久后自己褪去。
const LOCATE_PULSE_MS = 1200;
// 切回已缓存的代理页签时，等页签滑动转场结束后再发起后台刷新与事件订阅，避免占用转场主线程。
const TAB_RETURN_REFRESH_DELAY_MS = 260;
// 离屏预热当前选中配置的代理快照：短延迟避开首帧并合并连续切配置点击，且不订阅事件流或发起测速。
const PRELOAD_DELAY_MS = 120;

function isReloadingSnapshotError(error: Object): boolean {
  const message = (error as Error)?.message ?? '';
  return message === 'proxy_profile_changed' || message === 'proxy_snapshot_changed';
}


// 左右列各有自己的原生索引和滚动偏移，共享同一批分组对象、选择与测速会话。
export class ProxyLane extends KeyedListSource<ProxyGroupView> {
  readonly offsets: Map<string, number> = new Map<string, number>();
}

@ObservedV2
export class ProxyBrowser {
  @Trace groups: ProxyGroupView[] = [];
  @Trace query: string = '';
  @Trace currentGroup: string = '';
  @Trace loading: boolean = false;
  /** 当前配置至少完成过一次快照读取、明确报错或确认无配置；为 false 时不展示空状态，避免切页先闪 Empty。 */
  @Trace settled: boolean = false;
  @Trace loadError: boolean = false;
  @Trace stale: boolean = false;
  @Trace notice: string = '';
  @Trace noticeVersion: number = 0;
  @Trace online: boolean = false;
  @Trace offlineWritable: boolean = false;
  @Trace totalGroups: number = 0;
  @Trace selecting: boolean = false;
  @Trace pickedCount: number = 0;
  @Trace speedTesting: boolean = false;
  @Trace speedDone: number = 0;
  @Trace speedTotal: number = 0;
  @Trace speedCurrentName: string = '';
  @Trace speedCurrentBps: number = 0;
  readonly primary: ProxyLane = new ProxyLane();
  readonly secondary: ProxyLane = new ProxyLane();
  @Trace split: boolean = false;
  @Trace layoutVersion: number = 0;
  @Trace appearance: ProxyAppearance = new ProxyAppearance((): void => this.rebuild());
  private input?: ProxyBrowserInput;
  private snapshot?: ProxySnapshot;
  private located: ProxyNodeView | undefined = undefined;
  private locateTimer: number = -1;
  private view: ProxyViewState = { expanded: [], currentGroup: '' };
  private preferencesLoaded: boolean = false;
  private availableWidth: number = 360;
  private refreshSequence: number = 0;
  private refreshTimer: number = -1;
  private preloadTimer: number = -1;
  private activeProfile: string = '';
  private contextEpoch: number = 0;
  private snapshotEpoch: number = -1;
  private loginRequest?: RuntimeProxyTarget;
  private mutation: number = 0;
  private delaySyncPending: boolean = false;
  private delayRebuildPending: boolean = false;
  private pickedNodes: Map<string, ProxyNodeTarget> = new Map<string, ProxyNodeTarget>();
  private speedRequest: number = 0;
  private selection: ProxySelectionSession = new ProxySelectionSession((): void => {
    this.mutation++;
    this.rebuild();
  }, (notice: string): void => { this.notice = notice; }, (): void => { this.refresh(); },
    (clearPin: boolean, groupType: string): void => this.announceSelection(clearPin, groupType));
  private tests: ProxyTestSession = new ProxyTestSession((rebuild: boolean): void => {
    if (this.input?.visible !== true) {
      // 离屏期间不改隐藏列表的 @Trace 字段，避免触发隐藏 Repeat 重排或跨页掉帧；切回时再同步视图。
      this.delaySyncPending = true;
      if (rebuild) {
        this.delayRebuildPending = true;
      }
      return;
    }
    if (rebuild) {
      this.rebuild();
    } else {
      this.syncDelays();
    }
  }, (notice: string): void => {
    if (this.input?.visible === true) {
      this.notice = notice;
    }
  });
  private speedTests: ProxySpeedSession = new ProxySpeedSession((): void => {
    this.syncSpeedState();
  }, (notice: string): void => {
    if (this.input?.visible === true) {
      this.notice = notice;
      this.noticeVersion++;
    }
  });
  private events: ProfileEvents = new ProfileEvents((event: ProfileEvent): void => {
    if ((event.type === 'updated' && event.ok === true) ||
      ((event.type === 'reloaded' || event.type === 'providers') && event.profile === this.input?.profile)) {
      this.refresh();
    }
  });

  get style(): ProxyStyle {
    return this.appearance.style;
  }

  get preferenceError(): boolean {
    return this.appearance.error;
  }

  private defaultTestUrl(): string {
    return this.input?.defaultTestUrl ?? PROXY_TEST_URL;
  }

  private syncDelays(): void {
    applyProxyDelayViews(this.groups, this.tests.latest, this.tests.phases, this.tests.testingGroups,
      this.style, this.input?.picker ?? false);
  }

  private syncSpeedState(): void {
    this.speedTesting = this.speedTests.active;
    this.speedDone = this.speedTests.done;
    this.speedTotal = this.speedTests.total;
    this.speedCurrentName = this.speedTests.currentName;
    this.speedCurrentBps = this.speedTests.currentBps;
  }

  private clearPicked(exit: boolean): void {
    this.speedRequest++;
    if (this.pickedNodes.size === 0 && !this.selecting) {
      return;
    }
    this.pickedNodes.clear();
    this.pickedCount = 0;
    if (exit) {
      this.selecting = false;
    }
    applyProxyPickedViews(this.groups, new Set<string>());
  }

  configure(input: ProxyBrowserInput): void {
    const previous = this.input;
    const transientEmpty = input.profile === '' && input.resolving === true;
    const changedProfile = !transientEmpty && this.activeProfile !== input.profile;
    const changedTestUrl = (previous?.defaultTestUrl ?? PROXY_TEST_URL) !== (input.defaultTestUrl ?? PROXY_TEST_URL);
    const changedContext = changedProfile || transientEmpty || previous?.online !== input.online ||
      previous?.offlineWritable !== input.offlineWritable ||
      previous?.bootId !== input.bootId || previous?.configRevision !== input.configRevision ||
      (!input.online && previous?.summary?.revision !== input.summary?.revision);
    const refresh = changedContext || previous?.mode !== input.mode ||
      previous?.summary !== input.summary || previous?.ready !== input.ready || previous?.visible !== input.visible;
    this.input = input;
    if (input.visible && previous?.visible !== true) {
      this.preferencesLoaded = false;
    }
    this.online = input.online;
    this.offlineWritable = input.offlineWritable;
    if (changedContext || !input.visible) {
      this.loginRequest = undefined;
    }
    if (changedContext) {
      this.contextEpoch++;
      this.refreshSequence++;
      this.delaySyncPending = false;
      this.delayRebuildPending = false;
      this.clearPicked(true);
      this.tests.cancel(true);
      this.speedTests.cancel();
      this.selection.clear();
    } else if (changedTestUrl) {
      this.tests.cancel(false);
    }
    this.cancelDeferredRefresh();
    this.cancelPreload();
    this.selection.unobserve();
    this.events.stop();
    if (transientEmpty) {
      // 核心刚就绪、running 尚未返回时保留已有代理组在屏上，通过 contextEpoch++ 拦截过时写入。
      this.loading = false;
      this.clearPicked(true);
      this.tests.cancel();
      this.speedTests.cancel();
      return;
    }
    this.activeProfile = input.profile;
    if (changedProfile) {
      this.snapshot = undefined;
      this.snapshotEpoch = -1;
      this.clearLocated();
      this.groups = [];
      this.publishGroups();
      this.totalGroups = 0;
      this.currentGroup = '';
      this.view = { expanded: [], currentGroup: '' };
      this.preferencesLoaded = false;
      this.notice = '';
      this.loadError = false;
      this.stale = false;
      this.settled = input.profile === '';
    } else if (input.profile === '') {
      this.settled = true;
    }
    if (!input.visible) {
      this.refreshSequence++;
      this.loading = false;
      // 下载测速消耗流量与带宽，离屏或退后台一律立即停止；多选态仅在应用内切页时退出。
      this.speedRequest++;
      this.speedTests.cancel();
      if (input.foreground !== false && this.selecting) {
        this.clearPicked(true);
      }
      // 应用内切页或进子页时保留进行中的延迟测试，避免切回后未测完节点变成「—」；仅在关闭抽屉或退后台时取消。
      if (input.picker || input.foreground === false) {
        this.tests.cancel();
      }
      this.schedulePreload();
      return;
    }
    this.selection.observe((): ProxySnapshot | undefined =>
      this.snapshotEpoch === this.contextEpoch ? this.snapshot : undefined);
    const returningTab = previous?.visible === false && !changedContext && !changedTestUrl && !input.picker &&
      this.snapshot !== undefined && this.snapshotEpoch === this.contextEpoch &&
      this.snapshot.online === input.online && previous?.mode === input.mode &&
      previous?.summary === input.summary && previous?.ready === input.ready;
    if (this.snapshot !== undefined && this.snapshotEpoch === this.contextEpoch) {
      this.tests.flushPending();
      this.tests.seed(this.snapshot, this.defaultTestUrl());
      if (this.delayRebuildPending) {
        this.delayRebuildPending = false;
        this.delaySyncPending = false;
        this.rebuild();
      } else if (returningTab || this.delaySyncPending) {
        this.delaySyncPending = false;
        this.syncDelays();
      }
    }
    if (returningTab) {
      this.refreshTimer = setTimeout((): void => {
        this.refreshTimer = -1;
        if (this.input?.visible !== true) {
          return;
        }
        if (this.input.online) {
          this.events.start(this.input.context.filesDir);
        }
        this.refresh();
      }, TAB_RETURN_REFRESH_DELAY_MS);
      return;
    }
    if (input.online) {
      this.events.start(input.context.filesDir);
    }
    if (refresh || this.snapshot === undefined) {
      this.refresh();
    } else if (changedTestUrl && this.snapshot !== undefined) {
      this.tests.seed(this.snapshot, this.defaultTestUrl());
      this.rebuild();
    }
  }

  private cancelDeferredRefresh(): void {
    if (this.refreshTimer !== -1) {
      clearTimeout(this.refreshTimer);
      this.refreshTimer = -1;
    }
  }

  private cancelPreload(): void {
    if (this.preloadTimer !== -1) {
      clearTimeout(this.preloadTimer);
      this.preloadTimer = -1;
    }
  }

  private needsPreload(input: ProxyBrowserInput): boolean {
    if (input.visible || input.picker || input.profile === '' || (!input.online && input.summary === undefined)) {
      return false;
    }
    // 内核正在预热时跳过离线快照预构建，避免几百毫秒后内核就绪立刻整份丢弃重算。
    if (!input.online && connection.coreStarting) {
      return false;
    }
    if (this.snapshot === undefined) {
      return true;
    }
    // 离屏期间仅在离线/在线切换或出站模式变化时预热；配置代次变化延后到切回可见再刷，
    // 避免 DNS 开关等配置热重载在后台重建隐藏的 Repeat 列表拖慢前台帧率。
    return this.snapshot.online !== input.online ||
      this.snapshot.mode !== input.mode;
  }

  private schedulePreload(): void {
    const input = this.input;
    if (input === undefined || !this.needsPreload(input)) {
      return;
    }
    this.preloadTimer = setTimeout((): void => {
      this.preloadTimer = -1;
      const current = this.input;
      if (current === undefined || !this.needsPreload(current)) {
        return;
      }
      const sequence = ++this.refreshSequence;
      const mutation = this.mutation;
      this.loadSnapshot(current, sequence, mutation, true).catch((): void => {});
    }, PRELOAD_DELAY_MS);
  }

  suspend(): void {
    this.cancelDeferredRefresh();
    this.cancelPreload();
    this.clearLocated();
    this.refreshSequence++;
    this.delaySyncPending = false;
    this.delayRebuildPending = false;
    this.loginRequest = undefined;
    this.clearPicked(true);
    this.selection.unobserve();
    this.events.stop();
    this.tests.cancel();
    this.speedTests.cancel();
    this.loading = false;
    if (this.input !== undefined) {
      this.input.visible = false;
    }
  }

  async refresh(): Promise<void> {
    this.cancelDeferredRefresh();
    this.cancelPreload();
    const input = this.input;
    if (input === undefined || !input.visible || input.profile === '') {
      return;
    }
    if (input.online) {
      this.events.start(input.context.filesDir);
    }
    const sequence = ++this.refreshSequence;
    const mutation = this.mutation;
    await this.loadSnapshot(input, sequence, mutation, false);
  }

  private async loadSnapshot(input: ProxyBrowserInput, sequence: number, mutation: number,
    silent: boolean): Promise<void> {
    if (!silent) {
      this.loading = this.snapshot === undefined;
      if (this.snapshot === undefined) {
        this.loadError = false;
      }
    }
    try {
      // 偏好读取与快照拉取并行，减少首次进入或切配置后的等待帧数。
      const viewPromise: Promise<void> = this.preferencesLoaded ? Promise.resolve() :
        this.appearance.load(input.context, input.profile, (): boolean => sequence === this.refreshSequence)
          .then((view: ProxyViewState): void => {
            if (sequence === this.refreshSequence) {
              this.view = view;
              this.preferencesLoaded = true;
            }
          })
          .catch((): void => {
            if (sequence === this.refreshSequence) {
              this.appearance.error = true;
              this.preferencesLoaded = true;
            }
          });
      let snapshot: ProxySnapshot;
      let previewOnly = false;
      if (input.online) {
        try {
          snapshot = await readOnlineProxies(input.context.filesDir, input.profile, input.summary);
        } catch (onlineError) {
          if (isReloadingSnapshotError(onlineError as Object) && input.summary !== undefined) {
            if (silent && this.snapshot !== undefined && this.snapshot.profile === input.profile && this.snapshot.online) {
              // 离屏热重载短暂冲突时保留已有在线快照，等待新 configRevision 触发下一次预热，避免回退为离线未测状态。
              return;
            }
            // 核心热切换配置期间先用只读本地摘要渲染代理组，待 reloaded / configRevision 就绪后原地升级。
            snapshot = await readOfflineProxies(input.context.filesDir, input.profile, input.summary, input.mode, false);
            previewOnly = true;
          } else {
            throw onlineError as Error;
          }
        }
      } else if (!input.offlineWritable && this.snapshot !== undefined && this.snapshot.profile === input.profile) {
        const cached = this.snapshot;
        snapshot = {
          profile: cached.profile, bootId: cached.bootId, revision: cached.revision, configRevision: cached.configRevision,
          online: false, offlineWritable: false, mode: input.mode, nodes: cached.nodes, memberNodes: cached.memberNodes,
          actualNodes: cached.actualNodes, groups: cached.groups, selected: cached.selected
        };
      } else if (input.summary !== undefined) {
        snapshot = await readOfflineProxies(input.context.filesDir, input.profile, input.summary, input.mode,
          input.offlineWritable);
      } else {
        if (!input.ready || silent) {
          return;
        }
        throw new Error('proxy_summary_unavailable');
      }
      await viewPromise;
      if (sequence !== this.refreshSequence || input.profile !== this.input?.profile || mutation !== this.mutation) {
        return;
      }
      if (this.snapshot?.revision !== snapshot.revision || this.snapshot?.bootId !== snapshot.bootId ||
        this.snapshot?.configRevision !== snapshot.configRevision || this.snapshot?.online !== snapshot.online ||
        this.snapshot?.offlineWritable !== snapshot.offlineWritable) {
        this.clearPicked(true);
        this.tests.cancel(true);
        this.speedTests.cancel();
        this.contextEpoch++;
      }
      const names = proxyGroupNames(snapshot);
      if (this.snapshot === undefined && names.includes(input.initialGroup)) {
        this.view.currentGroup = input.initialGroup;
      }
      this.snapshot = snapshot;
      this.snapshotEpoch = previewOnly ? -1 : this.contextEpoch;
      this.view = validProxyView(this.view, names, snapshot.mode);
      this.tests.flushPending();
      this.tests.seed(snapshot, this.defaultTestUrl());
      this.loadError = false;
      this.stale = false;
      this.settled = true;
      this.delaySyncPending = false;
      this.delayRebuildPending = false;
      this.rebuild();
    } catch (e) {
      if (!silent && sequence === this.refreshSequence) {
        this.loadError = true;
        this.stale = this.snapshot !== undefined;
        this.settled = true;
      }
    } finally {
      if (!silent && sequence === this.refreshSequence) {
        this.loading = false;
      }
    }
  }

  setQuery(query: string): void {
    this.query = query;
    this.rebuild();
  }

  resize(groupWidth: number, split: boolean, beforeReflow: () => void): boolean {
    if (groupWidth <= 0) { return false; }
    const columns = proxyColumnCount(groupWidth, this.style.layout);
    const rewrap = columns !== proxyColumnCount(this.availableWidth, this.style.layout);
    this.availableWidth = groupWidth;
    if (!rewrap && this.split === split) { return false; }
    beforeReflow();
    if (rewrap) {
      for (const group of this.groups) {
        if (group.expanded) {
          syncProxyGroupRows(group, columns, this.style, false);
        }
      }
    }
    if (this.split !== split) {
      this.split = split;
      this.publishGroups();
    }
    this.layoutVersion++;
    return true;
  }

  private publishGroups(): void {
    const count = this.groups.length;
    const cut = this.split ? Math.ceil(count / 2) : count;
    this.primary.replace(cut === count ? this.groups : this.groups.slice(0, cut));
    if (cut < count || this.secondary.totalCount() > 0) {
      this.secondary.replace(this.groups.slice(cut));
    }
  }

  toggleGroup(name: string): void {
    if (this.query.trim() !== '') { return; }
    const expanded = this.view.expanded.includes(name) ?
      this.view.expanded.filter((candidate: string): boolean => candidate !== name) : [...this.view.expanded, name];
    this.view = { expanded: expanded, currentGroup: this.view.currentGroup };
    this.persistView(expanded, undefined);
    // 仅原地更新目标分组的展开态与行列表，避免折叠首帧重算全部代理组并触发 groups 监听。
    const target = this.groups.find((group: ProxyGroupView): boolean => group.name === name);
    if (this.snapshot !== undefined && target !== undefined) {
      const picker = this.input?.picker ?? false;
      target.expanded = picker || this.query.trim() !== '' || expanded.includes(name);
      syncProxyGroupRows(target, proxyColumnCount(this.availableWidth, this.style.layout), this.style, picker);
      return;
    }
    this.rebuild();
  }

  choose(group: string, node: string): void {
    this.select(group, node, false);
  }

  clearPin(group: string): void {
    this.select(group, '', true);
  }

  // 选择已经存下，但要说明什么时候起作用；自动类型的组另报首选的变化。
  private announceSelection(clearPin: boolean, groupType: string): void {
    if (!connection.connected) {
      this.notice = 'savedForConnect';
    } else if (this.input?.mode === 'direct') {
      this.notice = 'savedForRule';
    } else if (groupType !== 'Selector') {
      this.notice = clearPin ? 'unpinned' : 'pinned';
    }
  }

  private beginAction(): void {
    this.notice = '';
    this.noticeVersion++;
  }

  private canRunOnlineTest(): boolean {
    return this.input?.visible === true && this.snapshot?.online === true && connection.coreReady &&
      !connection.coreStarting && !this.loadError && this.snapshotEpoch === this.contextEpoch;
  }

  private select(group: string, node: string, clearPin: boolean): void {
    this.beginAction();
    const snapshot = this.snapshot;
    const input = this.input;
    if (snapshot === undefined || input === undefined || !input.visible || connection.coreStarting || this.loadError ||
      snapshot.online !== input.online || snapshot.offlineWritable !== input.offlineWritable ||
      (!input.online && !input.offlineWritable) || this.snapshotEpoch !== this.contextEpoch) {
      this.notice = 'notReady';
      return;
    }
    const epoch = this.contextEpoch;
    const stillCurrent = (): boolean => epoch === this.contextEpoch && this.input?.profile === snapshot.profile &&
      this.input?.online === snapshot.online && this.input?.offlineWritable === snapshot.offlineWritable &&
      (snapshot.online ? connection.coreReady : connection.offlineWritable);
    if (clearPin) {
      this.selection.clearPin(input.context.filesDir, snapshot, group, this.appearance.closeConnections, stillCurrent);
    } else {
      this.selection.choose(input.context.filesDir, snapshot, group, node, this.appearance.closeConnections, stillCurrent);
    }
  }

  test(group: string, node: string = ''): void {
    this.beginAction();
    if (this.canRunOnlineTest() && this.input !== undefined && this.snapshot !== undefined) {
      this.tests.start(this.input.context.filesDir, this.snapshot, group, this.query, node, this.defaultTestUrl());
    } else {
      this.notice = this.online ? 'notReady' : 'offline';
    }
  }

  enterMultiSelect(groupName: string = '', nodeId: string = ''): void {
    if (this.input?.picker === true || this.speedTesting || this.groups.length === 0) {
      return;
    }
    this.speedRequest++;
    this.selecting = true;
    if (groupName !== '' && nodeId !== '') {
      const group = this.groups.find((candidate: ProxyGroupView): boolean => candidate.name === groupName);
      const card = group?.allNodes.get(nodeId);
      if (card !== undefined && card.testable) {
        const key = proxyPickKey(groupName, nodeId);
        this.pickedNodes.set(key, { group: groupName, node: nodeId });
        this.pickedCount = this.pickedNodes.size;
        applyProxyPickedViews(this.groups, new Set<string>(this.pickedNodes.keys()));
      }
    }
  }

  exitMultiSelect(): void {
    if (!this.selecting && this.pickedNodes.size === 0) {
      return;
    }
    this.clearPicked(true);
  }

  togglePick(groupName: string, nodeId: string): void {
    if (!this.selecting) {
      return;
    }
    const group = this.groups.find((candidate: ProxyGroupView): boolean => candidate.name === groupName);
    const card = group?.allNodes.get(nodeId);
    if (card === undefined || !card.testable) {
      return;
    }
    this.speedRequest++;
    const key = proxyPickKey(groupName, nodeId);
    if (this.pickedNodes.has(key)) {
      this.pickedNodes.delete(key);
    } else {
      this.pickedNodes.set(key, { group: groupName, node: nodeId });
    }
    this.pickedCount = this.pickedNodes.size;
    applyProxyPickedViews(this.groups, new Set<string>(this.pickedNodes.keys()));
  }

  private visibleTestableTargets(): ProxyNodeTarget[] {
    const expanded = this.groups.filter((group: ProxyGroupView): boolean => group.expanded);
    const scope = expanded.length > 0 ? expanded : this.groups.slice(0, 1);
    const targets: ProxyNodeTarget[] = [];
    for (const group of scope) {
      for (const card of group.nodes) {
        if (card.testable) {
          targets.push({ group: group.name, node: card.id });
        }
      }
    }
    return targets;
  }

  allVisiblePicked(): boolean {
    const targets = this.visibleTestableTargets();
    if (targets.length === 0) {
      return false;
    }
    return targets.every((item: ProxyNodeTarget): boolean =>
      this.pickedNodes.has(proxyPickKey(item.group, item.node)));
  }

  toggleSelectAllVisible(): void {
    if (!this.selecting) {
      return;
    }
    const targets = this.visibleTestableTargets();
    if (targets.length === 0) {
      return;
    }
    this.speedRequest++;
    if (targets.every((item: ProxyNodeTarget): boolean => this.pickedNodes.has(proxyPickKey(item.group, item.node)))) {
      this.pickedNodes.clear();
    } else {
      for (const item of targets) {
        this.pickedNodes.set(proxyPickKey(item.group, item.node), item);
      }
    }
    this.pickedCount = this.pickedNodes.size;
    applyProxyPickedViews(this.groups, new Set<string>(this.pickedNodes.keys()));
  }

  testPickedDelays(): void {
    this.beginAction();
    if (this.pickedNodes.size === 0) {
      this.notice = 'pickEmpty';
      return;
    }
    if (!this.canRunOnlineTest() || this.input === undefined || this.snapshot === undefined) {
      this.notice = this.online ? 'notReady' : 'offline';
      return;
    }
    const picked = Array.from<ProxyNodeTarget>(this.pickedNodes.values());
    if (this.tests.startTargets(this.input.context.filesDir, this.snapshot, picked, this.defaultTestUrl())) {
      this.clearPicked(true);
    }
  }

  speedTest(group: string, node: string): void {
    if (this.input?.picker || this.speedTesting || this.selecting) {
      return;
    }
    this.beginAction();
    if (!this.canRunOnlineTest() || this.input === undefined || this.snapshot === undefined) {
      this.notice = this.online ? 'notReady' : 'offline';
      return;
    }
    const targets = this.speedTests.prepare(this.snapshot, [{ group: group, node: node }]);
    if (targets !== undefined) {
      this.speedTests.start(this.input.context.filesDir, targets, this.groups);
    }
  }

  speedTestPicked(confirm: (count: number, start: () => void) => void): void {
    if (this.input?.picker || this.speedTesting || !this.selecting) {
      return;
    }
    this.beginAction();
    if (this.pickedNodes.size === 0) {
      this.notice = 'pickEmpty';
      return;
    }
    if (!this.canRunOnlineTest() || this.snapshot === undefined) {
      this.notice = this.online ? 'notReady' : 'offline';
      return;
    }
    const targets = this.speedTests.prepare(this.snapshot, Array.from<ProxyNodeTarget>(this.pickedNodes.values()));
    if (targets === undefined) {
      return;
    }
    // 弹窗期间切页、换配置或改选后，旧确认不能启动下载。
    const request = ++this.speedRequest;
    confirm(targets.size, (): void => {
      if (request !== this.speedRequest || this.input === undefined || !this.canRunOnlineTest()) {
        return;
      }
      this.clearPicked(true);
      this.speedTests.start(this.input.context.filesDir, targets, this.groups);
    });
  }

  stopSpeedTest(): void {
    if (!this.speedTests.active) {
      return;
    }
    this.beginAction();
    this.speedTests.cancel();
    this.notice = 'speedStopped';
  }

  async loginTailscale(group: string, id: string): Promise<void> {
    const input = this.input;
    const snapshot = this.snapshot;
    const node = snapshot?.memberNodes[group]?.[id];
    if (this.loginRequest?.id === id && this.loginRequest.group === group) {
      return;
    }
    this.beginAction();
    if (input?.visible !== true || !snapshot?.online || this.loadError || this.snapshotEpoch !== this.contextEpoch ||
      !connection.coreReady || connection.coreStarting || connection.bootId !== snapshot.bootId ||
      connection.configRevision !== snapshot.configRevision || node === undefined || node.retired ||
      node.type.toLowerCase() !== 'tailscale') {
      this.notice = 'notReady';
      return;
    }
    const target: RuntimeProxyTarget = { bootId: snapshot.bootId, configRevision: snapshot.configRevision,
      group: group, id: id };
    this.loginRequest = target;
    const epoch = this.contextEpoch;
    const current = (): boolean => this.loginRequest === target && epoch === this.contextEpoch &&
      connection.coreReady && connection.bootId === target.bootId && connection.configRevision === target.configRevision;
    try {
      const result = await requestTailscaleLogin(input.context.filesDir, target);
      if (!current()) { return; }
      if (result.state === 'authorize' && result.authUrl !== undefined) {
        await input.context.openLink(result.authUrl);
      } else {
        this.notice = `tailscale-${result.state}`;
      }
    } catch (error) {
      if (current()) {
        this.notice = (error as Error).message === 'proxy_stale_config' ? 'tailscale-stale' : 'tailscale-failed';
      }
    } finally {
      if (this.loginRequest === target) { this.loginRequest = undefined; }
    }
  }

  locate(groupName: string): ProxyLocateTarget | undefined {
    this.beginAction();
    const groupIndex = this.groups.findIndex((group: ProxyGroupView): boolean => group.name === groupName);
    const group = this.groups[groupIndex];
    const index = group?.nodes.findIndex((card: ProxyNodeView): boolean => card.pinned || card.selected) ?? -1;
    if (group === undefined || index < 0) {
      this.notice = 'filtered';
      return undefined;
    }
    this.clearLocated();
    const card = group.nodes[index];
    card.located = true;
    this.located = card;
    this.locateTimer = setTimeout((): void => this.clearLocated(), LOCATE_PULSE_MS);
    if (!group.expanded && this.input?.picker !== true) {
      this.toggleGroup(groupName);
    }
    const rowIndex = this.groups[groupIndex].rows.values()
      .findIndex((row: ProxyNodeRow): boolean => row.nodes.includes(card));
    return { groupIndex: groupIndex, rowIndex: Math.max(0, rowIndex) };
  }

  private clearLocated(): void {
    if (this.locateTimer !== -1) {
      clearTimeout(this.locateTimer);
      this.locateTimer = -1;
    }
    if (this.located !== undefined) {
      this.located.located = false;
      this.located = undefined;
    }
  }

  changeStyle(style: ProxyStyle): void {
    if (this.input !== undefined) {
      this.appearance.change(this.input.context, style);
    }
  }

  async startCore(): Promise<void> {
    const input = this.input;
    if (input === undefined || !input.visible || connection.coreStarting) {
      return;
    }
    this.beginAction();
    try {
      await connection.ensureReady(input.context, false);
      if (this.input !== undefined && this.input.visible) {
        this.configure({
          context: this.input.context, profile: this.input.profile, summary: this.input.summary,
          ready: this.input.ready, visible: true, foreground: this.input.foreground, online: connection.coreReady,
          offlineWritable: connection.offlineWritable, bootId: connection.bootId,
          configRevision: connection.configRevision,
          mode: connection.mode === '' ? 'rule' : connection.mode,
          picker: this.input.picker, initialGroup: this.input.initialGroup,
          defaultTestUrl: this.input.defaultTestUrl,
          resolving: this.input.resolving
        });
        await this.refresh();
      }
    } catch (e) {
      this.notice = 'notReady';
    }
  }

  async retryPreferences(): Promise<void> {
    const input = this.input;
    if (input === undefined) {
      return;
    }
    const epoch = this.contextEpoch;
    const stillCurrent = (): boolean => this.input?.profile === input.profile && epoch === this.contextEpoch;
    try {
      const retry = this.appearance.retry(input.context, input.profile, stillCurrent);
      const version = this.appearance.viewIntentVersion;
      const view = await retry;
      if (stillCurrent() && version === this.appearance.viewIntentVersion && view !== undefined) {
        this.view = view;
        this.rebuild();
      }
    } catch (e) {
      if (stillCurrent()) {
        this.appearance.error = true;
      }
    }
  }

  private persistView(expanded: string[] | undefined, current: string | undefined): void {
    const input = this.input;
    if (input === undefined) {
      return;
    }
    const patch: ProxyViewPatch = { expanded: expanded, currentGroup: current };
    this.appearance.persistView(input.context, input.profile, patch,
      (): boolean => this.input?.profile === input.profile);
  }

  private rebuild(): void {
    const snapshot = this.snapshot;
    if (snapshot === undefined) {
      return;
    }
    this.totalGroups = proxyGroupNames(snapshot).length;
    this.speedTests.beforeRebuild();
    this.groups = buildProxyViews({
      snapshot: snapshot, style: this.style, view: this.view, query: this.query,
      columns: proxyColumnCount(this.availableWidth, this.style.layout), latest: this.tests.latest,
      completedForGroup: (name: string): Map<string, number> => this.tests.completedFor(name),
      phases: this.tests.phases, pending: this.selection.pending,
      testingGroups: this.tests.testingGroups, previous: this.groups, picker: this.input?.picker ?? false,
      defaultTestUrl: this.defaultTestUrl(),
      pickedKeys: new Set<string>(this.pickedNodes.keys()),
      bindSpeed: (card: ProxyNodeView): void => this.speedTests.bind(snapshot, card)
    });
    this.currentGroup = this.groups.some((group: ProxyGroupView): boolean => group.name === this.view.currentGroup) ?
      this.view.currentGroup : this.groups[0]?.name ?? '';
    this.publishGroups();
  }
}
