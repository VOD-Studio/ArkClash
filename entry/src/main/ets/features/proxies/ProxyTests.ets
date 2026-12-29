import {
  cancelProxyDelayOwner, getSharedProxyDelay, ProxyDelayPhase, ProxyDelayTarget, ProxyDelayUpdate,
  proxyMemberNode, ProxyNodeSnapshot, ProxySnapshot, PROXY_TEST_URL, testProxyDelays
} from '../../client/Proxies';
import { newId } from '../../shared/profiles/Store';
import {
  canTestProxy, defaultProxyStyle, proxyDelayKey, proxyGroupNames, proxyMembers, resolveProxyLeaf
} from './ProxyLogic';

const DELAY_FLUSH_MS = 300;
const MAX_DELAY_RESULTS = 8192;

export interface ProxyNodeTarget {
  group: string;
  node: string;
}

export class ProxyTestSession {
  readonly latest: Map<string, number> = new Map<string, number>();
  readonly completed: Map<string, number> = new Map<string, number>();
  readonly phases: Map<string, ProxyDelayPhase> = new Map<string, ProxyDelayPhase>();
  readonly testingGroups: Set<string> = new Set<string>();
  private owner: string = newId('proxy.page.');
  private activeBatches: Set<string> = new Set<string>();
  private batchKeys: Map<string, string[]> = new Map<string, string[]>();
  private buffered: Map<string, ProxyDelayUpdate> = new Map<string, ProxyDelayUpdate>();
  private groupHolds: Map<string, number> = new Map<string, number>();
  private frozenCompleted: Map<string, Map<string, number>> = new Map<string, Map<string, number>>();
  private cacheOrder: string[] = [];
  private timer: number = -1;
  private inconclusive: number = 0;
  private generation: number = 0;
  private onChange: (rebuild: boolean) => void;
  private onNotice: (notice: string) => void;

  constructor(onChange: (rebuild: boolean) => void, onNotice: (notice: string) => void) {
    this.onChange = onChange;
    this.onNotice = onNotice;
  }

  running(): boolean {
    return this.activeBatches.size > 0;
  }

  completedFor(groupName: string): Map<string, number> {
    return this.frozenCompleted.get(groupName) ?? this.completed;
  }

  seed(snapshot: ProxySnapshot, defaultTestUrl: string = PROXY_TEST_URL): void {
    for (const name of proxyGroupNames(snapshot)) {
      const group = snapshot.nodes[name];
      const held = this.groupHolds.has(name);
      for (const member of group.members) {
        const leaf = resolveProxyLeaf(snapshot, member, group.url, group.name, defaultTestUrl);
        if (!leaf.resolved) {
          continue;
        }
        const key = proxyDelayKey(snapshot, leaf);
        // 正在排队/测速或等待缓冲落盘的节点不覆盖，避免回填旧历史冲掉进行中的状态。
        if (this.phases.has(key) || this.buffered.has(key)) {
          continue;
        }
        const shared: number | undefined = getSharedProxyDelay(snapshot.bootId, snapshot.configRevision, leaf.url, leaf.id);
        let delay: number | undefined = shared;
        if (delay === undefined && !this.latest.has(key)) {
          const history = proxyMemberNode(snapshot, leaf.group, leaf.id)?.extra[leaf.url]?.history ?? [];
          const historyDelay = history[history.length - 1]?.delay ?? 0;
          if (historyDelay !== 0) {
            delay = historyDelay;
          }
        }
        if (delay !== undefined && delay !== 0) {
          this.remember(key, delay);
          if (!held) {
            this.completed.set(key, delay);
          }
        }
      }
    }
  }

  start(filesDir: string, snapshot: ProxySnapshot, groupName: string, query: string,
    nodeName: string = '', defaultTestUrl: string = PROXY_TEST_URL): void {
    if (!snapshot.online) {
      this.onNotice('offline');
      return;
    }
    const group = snapshot.nodes[groupName];
    if (group === undefined) {
      return;
    }
    const batchKey = JSON.stringify([groupName, nodeName]);
    if (this.activeBatches.has(batchKey)) {
      return;
    }
    const members = nodeName === '' ?
      proxyMembers(snapshot, group, query, defaultProxyStyle(), this.completed, defaultTestUrl) :
      group.members.filter((name: string): boolean => name === nodeName)
        .map((name: string): ProxyNodeSnapshot => proxyMemberNode(snapshot, group.name, name)!)
        .filter((node: ProxyNodeSnapshot): boolean => node !== undefined);
    const targets: Map<string, ProxyDelayTarget> = new Map<string, ProxyDelayTarget>();
    for (const member of members) {
      const leaf = resolveProxyLeaf(snapshot, member.id, group.url, group.name, defaultTestUrl);
      const leafNode = proxyMemberNode(snapshot, leaf.group, leaf.id);
      if (leaf.resolved && !leaf.retired && leafNode !== undefined && canTestProxy(leafNode)) {
        const key = proxyDelayKey(snapshot, leaf);
        targets.set(key, {
          key: key, profile: snapshot.profile, name: leaf.name, id: leaf.id, group: leaf.group, url: leaf.url,
          expectedBootId: snapshot.bootId, expectedRevision: snapshot.configRevision
        });
      }
    }
    if (targets.size === 0) {
      this.onNotice('unresolved');
      return;
    }
    this.launchBatch(filesDir, snapshot, batchKey, targets, [groupName], nodeName === '', defaultTestUrl);
  }

  /** 对用户多选的一组节点发起批量延迟测速，可跨多个代理组并自动去重同一出口实例。 */
  startTargets(filesDir: string, snapshot: ProxySnapshot, picked: ProxyNodeTarget[],
    defaultTestUrl: string = PROXY_TEST_URL): boolean {
    if (!snapshot.online) {
      this.onNotice('offline');
      return false;
    }
    const targets: Map<string, ProxyDelayTarget> = new Map<string, ProxyDelayTarget>();
    const affectedGroups: Set<string> = new Set<string>();
    for (const item of picked) {
      const group = snapshot.nodes[item.group];
      if (group === undefined || !group.members.includes(item.node)) {
        continue;
      }
      const leaf = resolveProxyLeaf(snapshot, item.node, group.url, group.name, defaultTestUrl);
      const leafNode = proxyMemberNode(snapshot, leaf.group, leaf.id);
      if (leaf.resolved && !leaf.retired && leafNode !== undefined && canTestProxy(leafNode)) {
        const key = proxyDelayKey(snapshot, leaf);
        targets.set(key, {
          key: key, profile: snapshot.profile, name: leaf.name, id: leaf.id, group: leaf.group, url: leaf.url,
          expectedBootId: snapshot.bootId, expectedRevision: snapshot.configRevision
        });
        affectedGroups.add(item.group);
      }
    }
    if (targets.size === 0) {
      this.onNotice('unresolved');
      return false;
    }
    return this.launchBatch(filesDir, snapshot, newId('batch.'), targets,
      Array.from<string>(affectedGroups), true, defaultTestUrl);
  }

  private launchBatch(filesDir: string, snapshot: ProxySnapshot, batchKey: string,
    targets: Map<string, ProxyDelayTarget>, heldGroups: string[], announceFinish: boolean,
    defaultTestUrl: string): boolean {
    const generation = this.generation;
    const inconclusive = this.inconclusive;
    const keys = Array.from<string>(targets.keys());
    const markGroup = announceFinish && heldGroups.length === 1 && !batchKey.startsWith('batch.');
    for (const groupName of heldGroups) {
      this.holdGroup(snapshot, groupName, defaultTestUrl);
    }
    this.activeBatches.add(batchKey);
    this.batchKeys.set(batchKey, keys);
    if (markGroup) {
      this.testingGroups.add(heldGroups[0]);
    }
    try {
      testProxyDelays(filesDir, this.owner, Array.from<ProxyDelayTarget>(targets.values()),
        (update: ProxyDelayUpdate): void => {
          if (generation === this.generation) {
            this.buffered.set(update.key, update);
            if (this.timer === -1) {
              this.timer = setTimeout((): void => this.flush(), DELAY_FLUSH_MS);
            }
          }
        }, (): void => {
          if (generation !== this.generation) {
            return;
          }
          this.drainBuffered(false);
          for (const key of keys) {
            const delay = this.latest.get(key);
            if (delay !== undefined) {
              this.completed.set(key, delay);
            }
          }
          this.activeBatches.delete(batchKey);
          this.batchKeys.delete(batchKey);
          if (markGroup) {
            this.testingGroups.delete(heldGroups[0]);
          }
          for (const groupName of heldGroups) {
            this.releaseGroup(groupName);
          }
          this.onChange(true);
          // 整组或批量测完报一声；有节点没得出结论时保留那条提示。
          if (announceFinish && inconclusive === this.inconclusive) {
            this.onNotice('tested');
          }
        });
      this.onChange(false);
      return true;
    } catch (e) {
      this.activeBatches.delete(batchKey);
      this.batchKeys.delete(batchKey);
      if (markGroup) {
        this.testingGroups.delete(heldGroups[0]);
      }
      for (const groupName of heldGroups) {
        this.releaseGroup(groupName);
      }
      this.onNotice('capacity');
      this.onChange(false);
      return false;
    }
  }

  flushPending(): void {
    if (this.buffered.size > 0 || this.timer !== -1) {
      this.drainBuffered(false);
    }
  }

  cancel(clearResults: boolean = false): void {
    this.generation++;
    cancelProxyDelayOwner(this.owner);
    if (this.timer !== -1) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    if (!clearResults) {
      // 保留 300ms 缓冲窗内及已完成部分节点的结果，避免取消剩余任务时丢失刚测完的延迟。
      this.buffered.forEach((update: ProxyDelayUpdate): void => {
        if (update.delay !== undefined) {
          this.remember(update.key, update.delay);
          this.completed.set(update.key, update.delay);
        }
      });
      this.batchKeys.forEach((keys: string[]): void => {
        for (const key of keys) {
          const delay = this.latest.get(key);
          if (delay !== undefined) {
            this.completed.set(key, delay);
          }
        }
      });
    }
    this.buffered.clear();
    this.phases.clear();
    this.activeBatches.clear();
    this.batchKeys.clear();
    this.testingGroups.clear();
    this.groupHolds.clear();
    this.frozenCompleted.clear();
    if (clearResults) {
      this.latest.clear();
      this.completed.clear();
      this.cacheOrder = [];
    }
    this.onChange(false);
  }

  private flush(): void {
    this.drainBuffered(true);
  }

  private drainBuffered(notify: boolean): void {
    if (this.timer !== -1) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    let noConclusion = false;
    this.buffered.forEach((update: ProxyDelayUpdate): void => {
      if (update.phase === 'idle') {
        this.phases.delete(update.key);
      } else {
        this.phases.set(update.key, update.phase);
      }
      if (update.delay !== undefined) {
        this.remember(update.key, update.delay);
      }
      noConclusion = noConclusion || update.noConclusion;
    });
    this.buffered.clear();
    if (noConclusion) {
      this.inconclusive++;
      this.onNotice('noConclusion');
    }
    if (notify) {
      this.onChange(false);
    }
  }

  private holdGroup(snapshot: ProxySnapshot, groupName: string, defaultTestUrl: string): void {
    const holds = this.groupHolds.get(groupName) ?? 0;
    if (holds === 0) {
      const frozen: Map<string, number> = new Map<string, number>();
      const group = snapshot.nodes[groupName];
      for (const member of group.members) {
        const leaf = resolveProxyLeaf(snapshot, member, group.url, group.name, defaultTestUrl);
        if (leaf.resolved) {
          const key = proxyDelayKey(snapshot, leaf);
          const delay = this.completed.get(key);
          if (delay !== undefined) {
            frozen.set(key, delay);
          }
        }
      }
      this.frozenCompleted.set(groupName, frozen);
    }
    this.groupHolds.set(groupName, holds + 1);
  }

  private releaseGroup(groupName: string): void {
    const holds = this.groupHolds.get(groupName) ?? 0;
    if (holds > 1) {
      this.groupHolds.set(groupName, holds - 1);
    } else {
      this.groupHolds.delete(groupName);
      this.frozenCompleted.delete(groupName);
    }
  }

  private remember(key: string, delay: number): void {
    if (!this.latest.has(key)) {
      this.cacheOrder.push(key);
    }
    this.latest.set(key, delay);
    if (this.cacheOrder.length > MAX_DELAY_RESULTS) {
      const oldest = this.cacheOrder.shift();
      if (oldest !== undefined) {
        this.latest.delete(oldest);
        this.completed.delete(oldest);
      }
    }
  }
}
