import { proxyMemberNode, ProxySnapshot, PROXY_TEST_URL } from '../../client/Proxies';
import {
  cancelProxySpeedOwner, getSharedProxySpeed, ProxySpeedPhase, ProxySpeedTarget, ProxySpeedUpdate, testProxySpeeds
} from '../../client/SpeedTest';
import { newId } from '../../shared/profiles/Store';
import {
  canTestProxy, proxyGroupNames, proxySpeedKey, resolveProxyLeaf
} from './ProxyLogic';
import { ProxyNodeTarget } from './ProxyTests';

const MAX_SPEED_RESULTS = 4096;

/**
 * 代理页下载测速会话：维护单并发串行队列、实时进度与节点速度缓存。
 */
export class ProxySpeedSession {
  readonly latest: Map<string, number> = new Map<string, number>();
  readonly live: Map<string, number> = new Map<string, number>();
  readonly phases: Map<string, ProxySpeedPhase> = new Map<string, ProxySpeedPhase>();
  total: number = 0;
  done: number = 0;
  active: boolean = false;
  currentName: string = '';
  currentBps: number = 0;
  private owner: string = newId('proxy.speed.');
  private keyNames: Map<string, string> = new Map<string, string>();
  private cacheOrder: string[] = [];
  private generation: number = 0;
  private inconclusive: number = 0;
  private onChange: () => void;
  private onNotice: (notice: string) => void;

  constructor(onChange: () => void, onNotice: (notice: string) => void) {
    this.onChange = onChange;
    this.onNotice = onNotice;
  }

  seed(snapshot: ProxySnapshot, defaultTestUrl: string = PROXY_TEST_URL): void {
    for (const name of proxyGroupNames(snapshot)) {
      const group = snapshot.nodes[name];
      for (const member of group.members) {
        const leaf = resolveProxyLeaf(snapshot, member, group.url, group.name, defaultTestUrl);
        if (!leaf.resolved) {
          continue;
        }
        const key = proxySpeedKey(snapshot, leaf);
        if (this.phases.has(key)) {
          continue;
        }
        const shared = getSharedProxySpeed(snapshot.bootId, snapshot.configRevision, leaf.id);
        if (shared !== undefined && shared !== 0) {
          this.remember(key, shared);
        }
      }
    }
  }

  startTargets(filesDir: string, snapshot: ProxySnapshot, picked: ProxyNodeTarget[],
    defaultTestUrl: string = PROXY_TEST_URL): boolean {
    if (!snapshot.online) {
      this.onNotice('offline');
      return false;
    }
    const targets: Map<string, ProxySpeedTarget> = new Map<string, ProxySpeedTarget>();
    for (const item of picked) {
      const group = snapshot.nodes[item.group];
      if (group === undefined || !group.members.includes(item.node)) {
        continue;
      }
      const leaf = resolveProxyLeaf(snapshot, item.node, group.url, group.name, defaultTestUrl);
      const leafNode = proxyMemberNode(snapshot, leaf.group, leaf.id);
      if (leaf.resolved && !leaf.retired && leafNode !== undefined && canTestProxy(leafNode)) {
        const key = proxySpeedKey(snapshot, leaf);
        targets.set(key, {
          key: key,
          profile: snapshot.profile,
          name: leaf.name,
          id: leaf.id,
          group: leaf.group,
          expectedBootId: snapshot.bootId,
          expectedRevision: snapshot.configRevision
        });
      }
    }
    if (targets.size === 0) {
      this.onNotice('unresolved');
      return false;
    }
    this.cancel(false);
    const generation = this.generation;
    const inconclusive = this.inconclusive;
    this.active = true;
    this.total = targets.size;
    this.done = 0;
    this.currentName = '';
    this.currentBps = 0;
    this.keyNames.clear();
    targets.forEach((target: ProxySpeedTarget, key: string): void => {
      this.keyNames.set(key, target.name);
    });
    try {
      testProxySpeeds(filesDir, this.owner, Array.from<ProxySpeedTarget>(targets.values()),
        (update: ProxySpeedUpdate): void => {
          if (generation !== this.generation) {
            return;
          }
          if (update.phase === 'idle') {
            this.phases.delete(update.key);
            this.live.delete(update.key);
            this.done = Math.min(this.total, this.done + 1);
            if (update.result !== undefined) {
              this.remember(update.key, update.result.bps);
            }
            if (update.noConclusion) {
              this.inconclusive++;
              this.onNotice('noConclusion');
            }
          } else {
            this.phases.set(update.key, update.phase);
            if (update.phase === 'running') {
              this.currentName = this.keyNames.get(update.key) ?? '';
              const displayBps = update.instantBps > 0 ? update.instantBps : update.avgBps;
              this.currentBps = displayBps;
              if (displayBps > 0) {
                this.live.set(update.key, displayBps);
              }
            }
          }
          this.onChange();
        }, (): void => {
          if (generation !== this.generation) {
            return;
          }
          this.active = false;
          this.currentName = '';
          this.currentBps = 0;
          this.phases.clear();
          this.live.clear();
          this.keyNames.clear();
          this.onChange();
          if (inconclusive === this.inconclusive) {
            this.onNotice('speedTested');
          }
        });
      if (targets.size > 1) {
        this.onNotice('speedBatchStarted');
      }
      this.onChange();
      return true;
    } catch (_e) {
      this.active = false;
      this.total = 0;
      this.done = 0;
      this.phases.clear();
      this.live.clear();
      this.keyNames.clear();
      this.onNotice('capacity');
      this.onChange();
      return false;
    }
  }

  cancel(clearResults: boolean = false): void {
    this.generation++;
    cancelProxySpeedOwner(this.owner);
    this.active = false;
    this.total = 0;
    this.done = 0;
    this.currentName = '';
    this.currentBps = 0;
    this.phases.clear();
    this.live.clear();
    this.keyNames.clear();
    if (clearResults) {
      this.latest.clear();
      this.cacheOrder = [];
    }
    this.onChange();
  }

  private remember(key: string, bps: number): void {
    if (!this.latest.has(key)) {
      this.cacheOrder.push(key);
    }
    this.latest.set(key, bps);
    if (this.cacheOrder.length > MAX_SPEED_RESULTS) {
      const oldest = this.cacheOrder.shift();
      if (oldest !== undefined) {
        this.latest.delete(oldest);
      }
    }
  }
}
