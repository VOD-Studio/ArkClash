import { proxyMemberNode, ProxySnapshot } from '../../client/Proxies';
import {
  cancelProxySpeedOwner, DEFAULT_SPEED_TEST_MAX_BYTES, getSharedProxySpeed, MAX_QUEUED_SPEED_TESTS,
  ProxySpeedPhase, ProxySpeedTarget, ProxySpeedUpdate, testProxySpeeds
} from '../../client/SpeedTest';
import { newId } from '../../shared/profiles/Store';
import { canTestProxy, resolveProxyLeaf } from './ProxyLogic';
import { ProxyNodeTarget } from './ProxyTests';
import { ProxyGroupView, ProxyNodeView } from './ProxyView';

// 同一个实例可在多个组出现。仅在批次存续期间记录对应卡片，进度帧不再遍历整页。
class SpeedRun {
  readonly target: ProxySpeedTarget;
  readonly cards: ProxyNodeView[] = [];
  phase: ProxySpeedPhase = 'queued';
  bps: number = 0;

  constructor(target: ProxySpeedTarget) {
    this.target = target;
  }

  bind(card: ProxyNodeView): void {
    this.cards.push(card);
    card.speedPhase = this.phase;
    card.speedBps = this.bps;
  }

  update(phase: ProxySpeedPhase, bps: number): void {
    this.phase = phase;
    this.bps = bps;
    for (const card of this.cards) {
      card.speedPhase = phase;
      card.speedBps = bps;
    }
  }

  finish(): void {
    this.update('idle', getSharedProxySpeed(this.target.expectedBootId, this.target.expectedRevision, this.target.id) ?? 0);
  }
}

export class ProxySpeedSession {
  total: number = 0;
  done: number = 0;
  currentName: string = '';
  currentBps: number = 0;
  private readonly owner: string = newId('proxy.speed.');
  private readonly runs: Map<string, SpeedRun> = new Map<string, SpeedRun>();
  private onChange: () => void;
  private onNotice: (notice: string) => void;

  constructor(onChange: () => void, onNotice: (notice: string) => void) {
    this.onChange = onChange;
    this.onNotice = onNotice;
  }

  get active(): boolean {
    return this.runs.size > 0;
  }

  beforeRebuild(): void {
    this.runs.forEach((run: SpeedRun): void => { run.cards.length = 0; });
  }

  bind(snapshot: ProxySnapshot, card: ProxyNodeView): void {
    const run = this.runs.get(card.speedId);
    if (run !== undefined) {
      run.bind(card);
    } else {
      card.speedPhase = 'idle';
      card.speedBps = getSharedProxySpeed(snapshot.bootId, snapshot.configRevision, card.speedId) ?? 0;
    }
  }

  prepare(snapshot: ProxySnapshot, picked: ProxyNodeTarget[]): Map<string, ProxySpeedTarget> | undefined {
    const targets = new Map<string, ProxySpeedTarget>();
    for (const item of picked) {
      const group = snapshot.nodes[item.group];
      const members = snapshot.memberNodes[item.group];
      if (group === undefined ||
        (members !== undefined ? members[item.node] === undefined : !group.members.includes(item.node))) {
        continue;
      }
      const leaf = resolveProxyLeaf(snapshot, item.node, group.url, group.name);
      const node = proxyMemberNode(snapshot, leaf.group, leaf.id);
      if (!leaf.resolved || leaf.retired || node === undefined || !canTestProxy(node) || targets.has(leaf.id)) {
        continue;
      }
      if (targets.size === MAX_QUEUED_SPEED_TESTS) {
        this.onNotice('capacity');
        return undefined;
      }
      targets.set(leaf.id, {
        profile: snapshot.profile, name: leaf.name, id: leaf.id, group: leaf.group,
        expectedBootId: snapshot.bootId, expectedRevision: snapshot.configRevision, maxBytes: DEFAULT_SPEED_TEST_MAX_BYTES
      });
    }
    if (targets.size === 0) {
      this.onNotice('unresolved');
      return undefined;
    }
    return targets;
  }

  start(filesDir: string, targets: Map<string, ProxySpeedTarget>, groups: ProxyGroupView[]): void {
    this.total = targets.size;
    this.done = 0;
    targets.forEach((target: ProxySpeedTarget): void => {
      this.runs.set(target.id, new SpeedRun(target));
    });
    for (const group of groups) {
      for (const card of group.nodes) {
        this.runs.get(card.speedId)?.bind(card);
      }
    }
    let inconclusive = false;
    testProxySpeeds(filesDir, this.owner, targets, (update: ProxySpeedUpdate): void => {
      const run = this.runs.get(update.id);
      if (run === undefined) {
        return;
      }
      if (update.phase === 'idle') {
        run.finish();
        this.runs.delete(update.id);
        this.done++;
        if (update.noConclusion && !inconclusive) {
          inconclusive = true;
          this.onNotice('noConclusion');
        }
      } else {
        this.currentName = run.target.name;
        this.currentBps = update.instantBps > 0 ? update.instantBps : update.avgBps;
        run.update('running', this.currentBps);
        this.onChange();
      }
    }, (): void => {
      this.currentName = '';
      this.currentBps = 0;
      this.onChange();
      if (!inconclusive) {
        this.onNotice('speedTested');
      }
    });
    if (this.currentName === '') {
      this.onChange();
    }
  }

  cancel(): void {
    if (!this.active) {
      return;
    }
    cancelProxySpeedOwner(this.owner);
    this.runs.forEach((run: SpeedRun): void => run.finish());
    this.runs.clear();
    this.total = 0;
    this.done = 0;
    this.currentName = '';
    this.currentBps = 0;
    this.onChange();
  }
}
