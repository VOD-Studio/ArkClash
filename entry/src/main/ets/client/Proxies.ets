import { http } from '@kit.NetworkKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { ProfileSummary, SummaryGroup } from '../shared/profiles/Summary';
import { newId, readSelected, writeSelected } from '../shared/profiles/Store';
import { registerMemoryTrimmer } from '../shared/MemoryTrim';
import { CONTROLLER_ADDRESS, readRuntime } from '../shared/Runtime';
import { call, getMode, OutboundMode, RuntimeStatus } from './Controller';

export const PROXY_TEST_URL = 'https://www.gstatic.com/generate_204';
// 节点超时由内核按用户设置执行。回环请求须能等到最长 10 秒的测速结论。
const DELAY_TRANSFER_MS = 12000;
// 内核 DELAY_SLOTS 额外留一个名额给手动点测，不让它等待整组中最慢的一批。
const MAX_BATCH_TESTS = 16;
const MAX_QUEUED_TESTS = 2048;
const MAX_SHARED_DELAYS = 8192;

@ObservedV2
export class ProxyDelayState {
  @Trace version: number = 0;
}

export const proxyDelayState: ProxyDelayState = new ProxyDelayState();

const sharedProxyDelays: Map<string, number> = new Map<string, number>();
const sharedProxyDelayOrder: string[] = [];
let sharedProxyDelayTrimmerRegistered: boolean = false;

function sharedProxyDelayKey(bootId: string, configRevision: number, url: string, id: string): string {
  return JSON.stringify([bootId, configRevision, url, id]);
}

export function getSharedProxyDelay(bootId: string, configRevision: number, url: string, id: string): number | undefined {
  if (bootId === '' || url === '' || id === '') {
    return undefined;
  }
  return sharedProxyDelays.get(sharedProxyDelayKey(bootId, configRevision, url, id));
}

export function recordSharedProxyDelay(bootId: string, configRevision: number, url: string, id: string,
  delay: number): void {
  if (bootId === '' || url === '' || id === '') {
    return;
  }
  const key = sharedProxyDelayKey(bootId, configRevision, url, id);
  if (!sharedProxyDelays.has(key)) {
    sharedProxyDelayOrder.push(key);
  }
  sharedProxyDelays.set(key, delay);
  if (!sharedProxyDelayTrimmerRegistered) {
    sharedProxyDelayTrimmerRegistered = true;
    registerMemoryTrimmer('shared-proxy-delays', (): void => {
      sharedProxyDelays.clear();
      sharedProxyDelayOrder.length = 0;
    });
  }
  if (sharedProxyDelayOrder.length > MAX_SHARED_DELAYS) {
    const oldest = sharedProxyDelayOrder.shift();
    if (oldest !== undefined) {
      sharedProxyDelays.delete(oldest);
    }
  }
  proxyDelayState.version++;
}

export interface ProxyDelayHistory {
  delay: number;
}

export interface ProxyUrlHistory {
  history?: ProxyDelayHistory[];
}

interface ProxyWireNode {
  type?: string;
  now?: string;
  all?: string[];
  hidden?: boolean;
  testUrl?: string;
  url?: string;
  icon?: string;
  extra?: Record<string, ProxyUrlHistory>;
  name?: string;
}

interface ProxyWireResponse {
  groups?: string[];
  proxies?: Record<string, ProxyMemberReference>;
  nodes?: Record<string, ProxyWireNode>;
  members?: Record<string, ProxyMemberReference[]>;
  actual?: Record<string, string>;
  retired?: Record<string, boolean>;
}

interface ProxyMemberReference {
  id: string;
  name: string;
  provider?: string;
  selectable: boolean;
}

interface ProxySelectionsResponse {
  profile: string;
  selected: Record<string, string>;
}

export interface ProxyNodeSnapshot {
  id: string;
  selectable: boolean;
  nowId: string;
  retired: boolean;
  name: string;
  type: string;
  now: string;
  members: string[];
  hidden: boolean;
  url: string;
  icon: string;
  dynamic: boolean;
  missing: boolean;
  extra: Record<string, ProxyUrlHistory>;
  provider: string;
}

export interface ProxySnapshot {
  profile: string;
  bootId: string;
  revision: string;
  configRevision: number;
  online: boolean;
  offlineWritable: boolean;
  mode: OutboundMode;
  nodes: Record<string, ProxyNodeSnapshot>;
  memberNodes: Record<string, Record<string, ProxyNodeSnapshot>>;
  actualNodes: Record<string, ProxyNodeSnapshot>;
  groups: string[];
  selected: Record<string, string>;
}

interface ProxyStructure {
  id: string;
  selectable: boolean;
  name: string;
  type: string;
  members: string[];
  url: string;
  hidden: boolean;
  provider: string;
}

export interface ProxySelectionCommand {
  profile: string;
  group: string;
  name: string;
  nodeId: string;
  clearPin: boolean;
  closeConnections: boolean;
  operationId: string;
  expectedBootId: string;
  expectedRevision: number;
}

export interface ProxySelectionResult {
  changed: boolean;
  selected: string;
  selectedId: string;
  pinned: string;
  cleanupFailed: boolean;
}

export interface ProxySelectionChange {
  command: ProxySelectionCommand;
  result: ProxySelectionResult;
  identity: ProxySelectionIdentity;
}

export interface ProxySelectionIdentity {
  profile: string;
  bootId: string;
  revision: string;
  configRevision: number;
  online: boolean;
  offlineWritable: boolean;
}

export function proxySelectionIdentity(snapshot: ProxySnapshot): ProxySelectionIdentity {
  return {
    profile: snapshot.profile, bootId: snapshot.bootId, revision: snapshot.revision,
    configRevision: snapshot.configRevision, online: snapshot.online, offlineWritable: snapshot.offlineWritable
  };
}

export function matchesProxySelectionIdentity(snapshot: ProxySnapshot, identity: ProxySelectionIdentity): boolean {
  return snapshot.profile === identity.profile && snapshot.bootId === identity.bootId &&
    snapshot.revision === identity.revision && snapshot.configRevision === identity.configRevision &&
    snapshot.online === identity.online && snapshot.offlineWritable === identity.offlineWritable;
}

export function canonicalProxyType(type: string): string {
  switch (type.toLowerCase().replace(new RegExp('[-_]', 'g'), '')) {
    case 'select':
    case 'selector': return 'Selector';
    case 'urltest': return 'URLTest';
    case 'fallback': return 'Fallback';
    case 'loadbalance': return 'LoadBalance';
    case 'relay': return 'Relay';
    default: return type;
  }
}

export function isProxyGroup(type: string): boolean {
  return ['Selector', 'URLTest', 'Fallback', 'LoadBalance', 'Relay'].includes(canonicalProxyType(type));
}

function emptyProxyNode(name: string, type: string = ''): ProxyNodeSnapshot {
  return {
    id: name, selectable: true, nowId: '', retired: false,
    name: name, type: canonicalProxyType(type), now: '', members: [], hidden: false,
    url: '', icon: '', dynamic: false, missing: false, extra: {}, provider: ''
  };
}

function snapshotRevision(profile: string, summary: ProfileSummary | undefined,
  nodes: Record<string, ProxyNodeSnapshot>, memberNodes: Record<string, Record<string, ProxyNodeSnapshot>>): string {
  let first = 2166136261;
  let second = 5381;
  const append = (text: string): void => {
    let a = first;
    let b = second;
    for (let i = 0; i < text.length; i++) {
      const unit = text.charCodeAt(i);
      a = Math.imul(a ^ unit, 16777619);
      b = Math.imul(b, 33) ^ unit;
    }
    first = a;
    second = b;
  };
  // 保持与原 JSON 相同的键顺序和转义；只暂存一个节点，不为修订号复制整张图。
  const appendNodes = (items: Record<string, ProxyNodeSnapshot>): void => {
    append('[');
    const keys = Object.keys(items);
    for (let i = 0; i < keys.length; i++) {
      const name = keys[i];
      const node = items[name];
      const item: ProxyStructure = {
        id: node.id, selectable: node.selectable, name: name, type: node.type,
        members: node.members, url: node.url, hidden: node.hidden, provider: node.provider
      };
      if (i !== 0) { append(','); }
      append(JSON.stringify(item));
    }
    append(']');
  };
  append(`[${JSON.stringify(profile)},${JSON.stringify(summary?.revision ?? '')},`);
  appendNodes(nodes);
  append(',{');
  const groups = Object.keys(memberNodes);
  for (let i = 0; i < groups.length; i++) {
    const group = groups[i];
    if (i !== 0) { append(','); }
    append(`${JSON.stringify(group)}:`);
    appendNodes(memberNodes[group]);
  }
  append('}]');
  return `${(first >>> 0).toString(16)}.${(second >>> 0).toString(16)}`;
}

export function offlineProxySnapshot(profile: string, summary: ProfileSummary, selected: Record<string, string>,
  mode: OutboundMode, offlineWritable: boolean): ProxySnapshot {
  const nodes: Record<string, ProxyNodeSnapshot> = {};
  for (const definition of summary.nodes ?? []) {
    nodes[definition.name] = emptyProxyNode(definition.name, definition.type);
  }
  for (const builtin of ['DIRECT', 'REJECT', 'REJECT-DROP', 'PASS']) {
    if (nodes[builtin] === undefined) {
      nodes[builtin] = emptyProxyNode(builtin, builtin === 'DIRECT' ? 'Direct' : 'Reject');
    }
  }
  for (const group of summary.groups) {
    const node = emptyProxyNode(group.name, group.type);
    node.members = group.members.slice();
    node.hidden = group.hidden ?? false;
    node.url = group.url ?? '';
    node.icon = group.icon ?? '';
    node.dynamic = group.dynamic;
    if (node.type === 'Selector') {
      const saved = selected[group.name] ?? '';
      node.now = node.members.includes(saved) ? saved : node.members[0] ?? '';
      node.nowId = node.now;
    }
    nodes[group.name] = node;
    for (const member of group.members) {
      if (nodes[member] === undefined) {
        nodes[member] = emptyProxyNode(member);
      }
    }
  }
  if (mode === 'global' && nodes['GLOBAL'] === undefined) {
    const global = emptyProxyNode('GLOBAL', 'Selector');
    global.members = summary.groups.map((group: SummaryGroup): string => group.name);
    for (const definition of summary.nodes ?? []) {
      if (!global.members.includes(definition.name)) {
        global.members.push(definition.name);
      }
    }
    global.now = selected['GLOBAL'] ?? global.members[0] ?? '';
    global.nowId = global.now;
    nodes['GLOBAL'] = global;
  }
  const groups = summary.groups.map((group: SummaryGroup): string => group.name);
  if (mode === 'global' && !groups.includes('GLOBAL')) {
    groups.unshift('GLOBAL');
  }
  return {
    profile: profile, bootId: '', revision: snapshotRevision(profile, summary, nodes, {}), configRevision: 0,
    online: false, offlineWritable: offlineWritable, mode: mode, memberNodes: {}, actualNodes: {},
    nodes: nodes, groups: groups, selected: selected
  };
}

export async function readOfflineProxies(filesDir: string, profile: string, summary: ProfileSummary,
  mode: OutboundMode, offlineWritable: boolean): Promise<ProxySnapshot> {
  return offlineProxySnapshot(profile, summary, await readSelected(filesDir, profile), mode, offlineWritable);
}

export function proxyMemberNode(snapshot: ProxySnapshot, group: string, name: string): ProxyNodeSnapshot | undefined {
  const members = snapshot.memberNodes[group];
  const member = members === undefined ? snapshot.nodes[name] : members[name];
  if (member !== undefined) {
    return member;
  }
  const actual = snapshot.actualNodes[group];
  return actual?.id === name ? actual : undefined;
}

function proxyWireNode(ref: ProxyMemberReference, wire: ProxyWireNode): ProxyNodeSnapshot {
  return {
    id: ref.id, selectable: ref.selectable, nowId: '', retired: false,
    name: ref.name, type: canonicalProxyType(wire.type ?? ''), now: wire.now ?? '',
    members: wire.all ?? [], hidden: wire.hidden ?? false, url: wire.testUrl ?? wire.url ?? '', icon: wire.icon ?? '',
    dynamic: false, missing: false, extra: wire.extra ?? {}, provider: ref.provider ?? ''
  };
}

export async function readOnlineProxies(filesDir: string, profile: string,
  summary: ProfileSummary | undefined): Promise<ProxySnapshot> {
  const before = JSON.parse(await call(filesDir, http.RequestMethod.GET, '/arkclash/status')) as RuntimeStatus;
  if (!before.running || before.profile !== profile) {
    throw new Error('proxy_profile_changed');
  }
  const replies = await Promise.all<string>([
    call(filesDir, http.RequestMethod.GET, '/arkclash/proxies'),
    call(filesDir, http.RequestMethod.GET, '/arkclash/selections'),
    getMode(filesDir)
  ]);
  const raw = JSON.parse(replies[0]) as ProxyWireResponse;
  const selections = JSON.parse(replies[1]) as ProxySelectionsResponse;
  const after = JSON.parse(await call(filesDir, http.RequestMethod.GET, '/arkclash/status')) as RuntimeStatus;
  if (selections.profile !== profile || after.profile !== profile || before.bootId !== after.bootId ||
    !after.running || before.configRevision !== after.configRevision || raw.proxies === undefined || raw.nodes === undefined ||
    raw.members === undefined || raw.actual === undefined || selections.selected === undefined) {
    throw new Error('proxy_snapshot_changed');
  }
  const nodes: Record<string, ProxyNodeSnapshot> = {};
  for (const name of Object.keys(raw.proxies)) {
    const ref = raw.proxies[name];
    const wire = raw.nodes[ref.id];
    if (wire === undefined || ref.name !== name) {
      throw new Error('proxy_snapshot_changed');
    }
    nodes[name] = proxyWireNode(ref, wire);
  }
  const memberNodes: Record<string, Record<string, ProxyNodeSnapshot>> = {};
  // 同一实例可出现在多个组；重名导致的不可选状态只属于所在组，退休 actual 也不能改变其他组的成员。
  const selectableMembers = new Map<string, ProxyNodeSnapshot>();
  const ambiguousMembers = new Map<string, ProxyNodeSnapshot>();
  for (const group of Object.keys(raw.members)) {
    const members: Record<string, ProxyNodeSnapshot> = {};
    for (const ref of raw.members[group]) {
      const wire = raw.nodes[ref.id];
      if (wire === undefined || wire.name !== ref.name || members[ref.id] !== undefined) {
        throw new Error('proxy_snapshot_changed');
      }
      const sharedMembers = ref.selectable ? selectableMembers : ambiguousMembers;
      const cached = sharedMembers.get(ref.id);
      if (cached !== undefined && cached.selectable === ref.selectable && cached.provider === (ref.provider ?? '')) {
        members[ref.id] = cached;
      } else {
        const node = proxyWireNode(ref, wire);
        members[ref.id] = node;
        if (cached === undefined && raw.retired?.[ref.id] !== true) {
          sharedMembers.set(ref.id, node);
        }
      }
    }
    memberNodes[group] = members;
    const source = nodes[group];
    if (source !== undefined) {
      source.members = raw.members[group].map((ref: ProxyMemberReference): string => members[ref.id].id);
      source.nowId = raw.actual[group] ?? '';
      source.now = raw.nodes[source.nowId]?.name ?? '';
    }
  }
  const actualNodes: Record<string, ProxyNodeSnapshot> = {};
  for (const group of Object.keys(raw.actual)) {
    const id = raw.actual[group];
    if (id === '') {
      continue;
    }
    const wire = raw.nodes[id];
    if (nodes[group] === undefined || wire?.name === undefined || wire.name === '') {
      throw new Error('proxy_snapshot_changed');
    }
    const member = memberNodes[group]?.[id];
    const ref: ProxyMemberReference = { id: id, name: wire.name, selectable: false };
    const actual = member ?? proxyWireNode(ref, wire);
    actual.retired = raw.retired?.[id] === true;
    actual.selectable = actual.selectable && !actual.retired;
    actualNodes[group] = actual;
  }
  for (const group of Object.keys(memberNodes)) {
    for (const id of Object.keys(memberNodes[group])) {
      const node = memberNodes[group][id];
      const definition = nodes[node.name];
      if (definition !== undefined && definition.id === id) {
        node.members = definition.members;
        node.now = definition.now;
        node.nowId = definition.nowId;
      }
    }
  }
  const order = raw.groups ?? summary?.groups.map((group: SummaryGroup): string => group.name) ?? [];
  if (raw.groups === undefined) {
    for (const name of Object.keys(nodes)) {
      if (isProxyGroup(nodes[name].type) && !order.includes(name)) {
        order.push(name);
      }
    }
  }
  const groups = order.filter((name: string): boolean => nodes[name] !== undefined && isProxyGroup(nodes[name].type));
  if (replies[2] === 'global' && groups.includes('GLOBAL')) {
    groups.splice(groups.indexOf('GLOBAL'), 1);
    groups.unshift('GLOBAL');
  }
  return {
    profile: profile, bootId: after.bootId,
    revision: `${after.bootId}/${snapshotRevision(profile, undefined, nodes, memberNodes)}`,
    memberNodes: memberNodes, actualNodes: actualNodes,
    configRevision: after.configRevision, online: true, offlineWritable: false,
    mode: replies[2] as OutboundMode, nodes: nodes, groups: groups, selected: selections.selected
  };
}

const selectionQueues: Map<string, Promise<void>> = new Map<string, Promise<void>>();
const selectionOperations: Map<string, Promise<ProxySelectionResult>> = new Map<string, Promise<ProxySelectionResult>>();
const selectionListeners: Set<(change: ProxySelectionChange) => void> = new Set<(change: ProxySelectionChange) => void>();

export function observeProxySelections(listener: (change: ProxySelectionChange) => void): () => void {
  selectionListeners.add(listener);
  return (): void => { selectionListeners.delete(listener); };
}

export async function flushProxySelections(filesDir: string): Promise<void> {
  const pending: Promise<ProxySelectionResult>[] = [];
  selectionOperations.forEach((promise: Promise<ProxySelectionResult>, key: string): void => {
    if (key.startsWith(`${filesDir}\u0000`)) {
      pending.push(promise);
    }
  });
  await Promise.all<ProxySelectionResult>(pending);
}

export async function submitProxySelection(filesDir: string, command: ProxySelectionCommand,
  group: ProxyNodeSnapshot, identity: ProxySelectionIdentity, stillCurrent: () => boolean): Promise<ProxySelectionResult> {
  if (identity.profile !== command.profile || (!identity.online && !identity.offlineWritable)) {
    throw new Error('proxy_selection_stale');
  }
  if (!['Selector', 'URLTest', 'Fallback'].includes(group.type) ||
    (!command.clearPin && !group.members.includes(command.nodeId)) ||
    (command.clearPin && group.type === 'Selector')) {
    throw new Error('proxy_selection_unsupported');
  }
  const queueKey = `${filesDir}\u0000${command.profile}`;
  const previous = selectionQueues.get(queueKey) ?? Promise.resolve();
  const operation = previous.then(async (): Promise<ProxySelectionResult> => {
    if (!stillCurrent() || (!identity.online && !identity.offlineWritable)) {
      throw new Error('proxy_selection_stale');
    }
    let result: ProxySelectionResult;
    if (identity.online) {
      result = JSON.parse(await call(filesDir, http.RequestMethod.POST, '/arkclash/selection',
        JSON.stringify(command), 15000)) as ProxySelectionResult;
      if (typeof result.changed !== 'boolean' || typeof result.selected !== 'string' ||
        typeof result.selectedId !== 'string' || typeof result.pinned !== 'string' || typeof result.cleanupFailed !== 'boolean') {
        throw new Error('proxy_selection_response');
      }
    } else {
      let selected = await readSelected(filesDir, command.profile);
      if (!stillCurrent() || !identity.offlineWritable) {
        throw new Error('proxy_selection_stale');
      }
      const target = command.clearPin ? '' : command.name;
      const changed = (selected[command.group] ?? '') !== target;
      if (target === '') {
        const retained: Record<string, string> = {};
        for (const name of Object.keys(selected)) {
          if (name !== command.group) { retained[name] = selected[name]; }
        }
        selected = retained;
      } else {
        selected[command.group] = target;
      }
      if (changed) {
        await writeSelected(filesDir, command.profile, selected,
          (): boolean => !identity.online && identity.offlineWritable && stillCurrent());
      }
      result = {
        changed: changed, selected: group.type === 'Selector' ? target : '',
        selectedId: group.type === 'Selector' ? command.nodeId : '',
        pinned: group.type === 'Selector' ? '' : target, cleanupFailed: false
      };
    }
    if (!stillCurrent()) {
      throw new Error('proxy_selection_stale');
    }
    const change: ProxySelectionChange = { command: command, result: result, identity: identity };
    for (const listener of selectionListeners) {
      listener(change);
    }
    return result;
  });
  const settled = operation.then((): void => {}, (): void => {});
  selectionQueues.set(queueKey, settled);
  const operationKey = `${queueKey}\u0000${command.operationId}`;
  selectionOperations.set(operationKey, operation);
  settled.then((): void => {
    if (selectionQueues.get(queueKey) === settled) {
      selectionQueues.delete(queueKey);
    }
    selectionOperations.delete(operationKey);
  });
  return await operation;
}

export type ProxyDelayPhase = 'idle' | 'queued' | 'running';

export interface ProxyDelayTarget {
  key: string;
  profile: string;
  name: string;
  id: string;
  expectedBootId: string;
  expectedRevision: number;
  group: string;
  url: string;
}

export interface ProxyDelayUpdate {
  key: string;
  phase: ProxyDelayPhase;
  delay?: number;
  noConclusion: boolean;
}

export class ProxyDelayBatch {
  id: string = newId('delay.');
  owner: string;
  pending: Set<string> = new Set<string>();
  cancelled: boolean = false;
  onUpdate: (update: ProxyDelayUpdate) => void;
  onFinish: () => void;

  constructor(owner: string, onUpdate: (update: ProxyDelayUpdate) => void, onFinish: () => void) {
    this.owner = owner;
    this.onUpdate = onUpdate;
    this.onFinish = onFinish;
  }
}

class ProxyDelayJob {
  target: ProxyDelayTarget;
  filesDir: string;
  phase: ProxyDelayPhase = 'queued';
  batches: Map<string, ProxyDelayBatch> = new Map<string, ProxyDelayBatch>();
  request?: rcp.Request;
  cancelled: boolean = false;

  constructor(filesDir: string, target: ProxyDelayTarget) {
    this.filesDir = filesDir;
    this.target = target;
  }
}

interface ProxyDelayWireResult {
  delay?: number;
}

export function proxyDelayResponse(status: number, text: string): number | undefined {
  if (status === 200) {
    const result = JSON.parse(text) as ProxyDelayWireResult;
    return typeof result.delay === 'number' && result.delay > 0 ? result.delay : undefined;
  }
  if (status === 504) {
    return -1;
  }
  return status === 503 ? -2 : undefined;
}

class ProxyDelayScheduler {
  private jobs: Map<string, ProxyDelayJob> = new Map<string, ProxyDelayJob>();
  private queue: ProxyDelayJob[] = [];
  private singles: ProxyDelayJob[] = [];
  private active: number = 0;
  private batches: Map<string, ProxyDelayBatch> = new Map<string, ProxyDelayBatch>();
  private transport?: rcp.Session;

  // 普通 HTTP 对同一地址只并发 6 路，排队也会消耗请求超时。只为手动测速单独开池。
  private session(): rcp.Session {
    if (this.transport === undefined) {
      this.transport = rcp.createSession({
        connectionConfiguration: { maxConnectionsPerHost: MAX_BATCH_TESTS + 1 },
        requestConfiguration: {
          proxy: 'no-proxy',
          transfer: { autoRedirect: false, timeout: { connectMs: 3000, transferMs: DELAY_TRANSFER_MS } }
        }
      });
    }
    return this.transport;
  }

  start(filesDir: string, owner: string, targets: Map<string, ProxyDelayTarget>,
    onUpdate: (update: ProxyDelayUpdate) => void, onFinish: () => void): ProxyDelayBatch {
    const batch = new ProxyDelayBatch(owner, onUpdate, onFinish);
    const single = targets.size === 1;
    let fresh = 0;
    targets.forEach((_target: ProxyDelayTarget, key: string): void => {
      if (!this.jobs.has(key)) {
        fresh++;
      }
    });
    if (this.queue.length + this.singles.length + fresh > MAX_QUEUED_TESTS) {
      throw new Error('proxy_delay_capacity');
    }
    this.batches.set(batch.id, batch);
    targets.forEach((target: ProxyDelayTarget, key: string): void => {
      let job = this.jobs.get(key);
      if (job === undefined) {
        job = new ProxyDelayJob(filesDir, target);
        this.jobs.set(key, job);
        (single ? this.singles : this.queue).push(job);
      } else if (single && job.phase === 'queued') {
        // 复用原任务和订阅者，已在单测队列里的任务保留先后顺序。
        const index = this.queue.indexOf(job);
        if (index >= 0) {
          this.queue.splice(index, 1);
          this.singles.push(job);
        }
      }
      batch.pending.add(key);
      job.batches.set(batch.id, batch);
      batch.onUpdate({ key: key, phase: job.phase, noConclusion: false });
    });
    if (batch.pending.size === 0) {
      Promise.resolve().then((): void => this.finishBatch(batch));
    }
    this.pump();
    return batch;
  }

  cancelOwner(owner: string): void {
    const owned: ProxyDelayBatch[] = [];
    this.batches.forEach((batch: ProxyDelayBatch): void => {
      if (batch.owner === owner) {
        owned.push(batch);
      }
    });
    for (const batch of owned) {
      batch.cancelled = true;
      for (const key of batch.pending) {
        const job = this.jobs.get(key);
        job?.batches.delete(batch.id);
        if (job !== undefined && job.batches.size === 0) {
          job.cancelled = true;
          // cancel 不传请求会取消整个会话，不能让排队中的任务影响其他页面。
          if (job.request !== undefined) {
            this.transport?.cancel(job.request);
          }
          this.jobs.delete(key);
        }
      }
      batch.pending.clear();
      this.batches.delete(batch.id);
    }
    this.queue = this.queue.filter((job: ProxyDelayJob): boolean => !job.cancelled);
    this.singles = this.singles.filter((job: ProxyDelayJob): boolean => !job.cancelled);
  }

  private pump(): void {
    while (this.active < MAX_BATCH_TESTS || (this.active === MAX_BATCH_TESTS && this.singles.length > 0)) {
      const job = this.singles.shift() ?? this.queue.shift();
      if (job === undefined) {
        return;
      }
      this.active++;
      job.phase = 'running';
      job.batches.forEach((batch: ProxyDelayBatch): void => {
        batch.onUpdate({ key: job.target.key, phase: 'running', noConclusion: false });
      });
      this.execute(job);
    }
  }

  private async execute(job: ProxyDelayJob): Promise<void> {
    let delay: number | undefined;
    try {
      const runtime = await readRuntime(job.filesDir);
      if (runtime === undefined || job.cancelled) {
        return;
      }
      const session = this.session();
      const path = `/arkclash/delay?profile=${encodeURIComponent(job.target.profile)}` +
        `&id=${encodeURIComponent(job.target.id)}&url=${encodeURIComponent(job.target.url)}` +
        `&group=${encodeURIComponent(job.target.group)}&expectedBootId=${encodeURIComponent(job.target.expectedBootId)}` +
        `&expectedRevision=${job.target.expectedRevision}`;
      job.request = new rcp.Request(`http://${CONTROLLER_ADDRESS}${path}`, 'GET', {
        authorization: `Bearer ${runtime.secret}`
      });
      const response = await session.fetch(job.request);
      delay = proxyDelayResponse(response.statusCode, response.toString() ?? '');
    } catch (e) {
      // controller 断连、客户端取消或请求未被受理都不是节点失败。
    } finally {
      job.request = undefined;
      this.active--;
      if (!job.cancelled) {
        if (this.jobs.get(job.target.key) === job) {
          this.jobs.delete(job.target.key);
        }
        if (delay !== undefined) {
          recordSharedProxyDelay(job.target.expectedBootId, job.target.expectedRevision,
            job.target.url, job.target.id, delay);
        }
        const update: ProxyDelayUpdate = {
          key: job.target.key, phase: 'idle', delay: delay, noConclusion: delay === undefined
        };
        job.batches.forEach((batch: ProxyDelayBatch): void => {
          if (!batch.cancelled) {
            batch.onUpdate(update);
            batch.pending.delete(job.target.key);
            if (batch.pending.size === 0) {
              this.finishBatch(batch);
            }
          }
        });
      }
      this.pump();
      if (this.active === 0) {
        this.transport?.close();
        this.transport = undefined;
      }
    }
  }

  private finishBatch(batch: ProxyDelayBatch): void {
    this.batches.delete(batch.id);
    if (!batch.cancelled) {
      batch.onFinish();
    }
  }
}

const proxyDelayScheduler: ProxyDelayScheduler = new ProxyDelayScheduler();

export function testProxyDelays(filesDir: string, owner: string, targets: Map<string, ProxyDelayTarget>,
  onUpdate: (update: ProxyDelayUpdate) => void, onFinish: () => void): ProxyDelayBatch {
  return proxyDelayScheduler.start(filesDir, owner, targets, onUpdate, onFinish);
}

export function cancelProxyDelayOwner(owner: string): void {
  proxyDelayScheduler.cancelOwner(owner);
}
