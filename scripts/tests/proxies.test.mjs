import assert from 'node:assert/strict';
import fs from 'node:fs';
import fsp, { readFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

// 加载实际业务模块；平台文件接口绑定本机临时目录，HTTP 由消费者控制响应时机。
async function sourceModule(relative, prelude = '') {
  const source = await readFile(new URL(relative, import.meta.url), 'utf8');
  const withoutImports = source.replace(/^import[\s\S]*?from\s+['"][^'"]+['"];\s*/gm, '');
  const withoutObservers = withoutImports.replace(/^@(ObservedV2|Concurrent)\s*$/gm, '').replace(/@Trace\s+/g, '');
  return `data:text/javascript;base64,${Buffer.from(prelude + stripTypeScriptTypes(withoutObservers)).toString('base64')}`;
}

const clientUrl = await sourceModule('../../entry/src/main/ets/client/Proxies.ets',
  'const registerMemoryTrimmer = () => {};\n');
const client = await import(clientUrl);
const logicUrl = await sourceModule('../../entry/src/main/ets/features/proxies/ProxyLogic.ets',
  `import { isProxyGroup, proxyMemberNode, PROXY_TEST_URL } from ${JSON.stringify(clientUrl)};\n`);
const logic = await import(logicUrl);
const listUrl = await sourceModule('../../entry/src/main/ets/components/KeyedListSource.ets',
  `const DataOperationType = { ADD: 'add', DELETE: 'delete', CHANGE: 'change', EXCHANGE: 'exchange' };\n`);
const proxyList = await import(listUrl);
const regionUrl = await sourceModule('../../entry/src/main/ets/components/NodeRegion.ets');
const viewUrl = await sourceModule('../../entry/src/main/ets/features/proxies/ProxyView.ets',
  `import { KeyedListSource } from ${JSON.stringify(listUrl)};\n` +
  `import { nodeRegionCode } from ${JSON.stringify(regionUrl)};\n` +
  `import { isProxyGroup, proxyMemberNode, PROXY_TEST_URL } from ${JSON.stringify(clientUrl)};\n` +
  `import { canTestProxy, proxyDelayKey, proxyGroupNames, proxyMembers, proxyPinnedMemberId, resolveProxyLeaf, selectableProxyGroup } from ${JSON.stringify(logicUrl)};\n`);
const view = await import(viewUrl);
const proxyMetrics = await import(await sourceModule('../../entry/src/main/ets/features/proxies/ProxyMetrics.ets'));

const selectedRenameGates = new Map();
const openFiles = new Map();
const fileIo = {
  OpenMode: { READ_ONLY: fs.constants.O_RDONLY, WRITE_ONLY: fs.constants.O_WRONLY,
    READ_WRITE: fs.constants.O_RDWR, CREATE: fs.constants.O_CREAT, TRUNC: fs.constants.O_TRUNC },
  async access(file) { try { await fsp.access(file); return true; } catch (error) {
    if (error.code === 'ENOENT') return false;
    throw error;
  } },
  mkdir: (file, recursive) => fsp.mkdir(file, { recursive }),
  async readText(file) { try { return await fsp.readFile(file, 'utf8'); } catch (error) {
    if (error.code === 'ENOENT') error.code = 13900002;
    throw error;
  } },
  async unlink(file) { try { await fsp.unlink(file); } catch (error) {
    if (error.code === 'ENOENT') error.code = 13900002;
    throw error;
  } },
  async open(file, flags) {
    const handle = await fsp.open(file, flags, 0o600);
    openFiles.set(handle.fd, handle);
    return { fd: handle.fd, handle, async lock(exclusive) { assert.equal(exclusive, true); } };
  },
  async close(file) { openFiles.delete(file.fd); await file.handle.close(); },
  async write(fd, bytes) { return (await openFiles.get(fd).write(Buffer.from(bytes))).bytesWritten; },
  async fsync(fd) { await openFiles.get(fd).sync(); },
  async rename(from, to) {
    const gate = selectedRenameGates.get(to);
    if (gate !== undefined) {
      selectedRenameGates.delete(to);
      if (gate.stage === 'before') { gate.enter(); await gate.released; }
    }
    await fsp.rename(from, to);
    if (gate?.stage === 'after') { gate.enter(); await gate.released; }
  }
};
const fileBridgeKey = Symbol('proxySelectedFileIo');
globalThis[fileBridgeKey] = fileIo;
const errorsUrl = await sourceModule('../../entry/src/main/ets/shared/profiles/Errors.ets');
const storeUrl = await sourceModule('../../entry/src/main/ets/shared/profiles/Store.ets',
  `import { ProfileError } from ${JSON.stringify(errorsUrl)};\n` +
  `const fs = globalThis[Object.getOwnPropertySymbols(globalThis).find(key => key.description === 'proxySelectedFileIo')];\n` +
  `const util = { TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } } };\n`);
const store = await import(storeUrl);

function holdSelectedRename(file, stage) {
  let enter;
  let release;
  const entered = new Promise(resolve => { enter = resolve; });
  const released = new Promise(resolve => { release = resolve; });
  selectedRenameGates.set(file, { stage, enter, released });
  return { entered, release };
}

let consumerFixtureId = 0;

async function consumerHarness() {
  const fixtureSource = `
    const fixtureId = ${++consumerFixtureId};
    let nextId = 0;
    let failures = 0;
    let heldFlush;
    const values = new Map();
    export { readSelected, writeSelected } from ${JSON.stringify(storeUrl)};
    export const commands = [];
    export const requests = [];
    export const sockets = [];
    export const eventSockets = [];
    export const CONTROLLER_ADDRESS = '127.0.0.1:19090';
    export function newId(prefix) { return prefix + fixtureId + '.' + (++nextId); }
    export async function readRuntime() { return { secret: 'fixture-only' }; }
    export async function getMode() { return 'rule'; }
    export function registerMemoryTrimmer() {}
    export function call(_dir, method, path, body) {
      return new Promise((resolve, reject) => commands.push({ method, path, body, resolve, reject }));
    }
    export function failNextFlush() { failures++; }
    export function holdNextFlush() {
      let release;
      const promise = new Promise(resolve => { release = resolve; });
      heldFlush = promise;
      return release;
    }
    const prefs = {
      async get(key, fallback) { return values.get(key) ?? fallback; },
      async put(key, next) { values.set(key, next); },
      async flush() {
        if (heldFlush !== undefined) {
          const pending = heldFlush;
          heldFlush = undefined;
          await pending;
        }
        if (failures > 0) {
          failures--;
          throw new Error('fixture_flush_failed');
        }
      }
    };
    export const preferences = { async getPreferences() { return prefs; } };
    export const webSocket = {
      createWebSocket() {
        const handlers = new Map();
        const entry = {
          url: '',
          options: undefined,
          closed: false,
          emit(event, ...args) {
            const fn = handlers.get(event);
            if (fn) { fn(...args); }
          },
          sendFrame(frame) {
            this.emit('message', undefined, typeof frame === 'string' ? frame : JSON.stringify(frame));
          },
          drop() {
            this.emit('close', undefined, { code: 1000, reason: '' });
          }
        };
        return {
          on(event, fn) { handlers.set(event, fn); },
          off(event) { handlers.delete(event); },
          async connect(url, options) {
            entry.url = url;
            entry.options = options;
            (new URL(url).pathname === '/arkclash/events' ? eventSockets : sockets).push(entry);
            return true;
          },
          async close() {
            entry.closed = true;
            return true;
          }
        };
      }
    };
    export const http = {
      RequestMethod: { GET: 'GET', POST: 'POST' },
      HttpDataType: { STRING: 0 },
      createHttp() {
        let done = false;
        let rejectPending;
        return {
          request(url, options) {
            return new Promise((resolve, reject) => {
              rejectPending = reject;
              requests.push({
                url, options,
                reply(status, payload = '') {
                  if (!done) {
                    done = true;
                    resolve({ responseCode: status, result: payload });
                  }
                }
              });
            });
          },
          destroy() {
            if (!done && rejectPending !== undefined) {
              done = true;
              rejectPending(new Error('fixture_request_cancelled'));
            }
          }
        };
      }
    };
    export const rcp = {
      Request: class {
        constructor(url, method, headers) { Object.assign(this, { url, method, headers }); }
      },
      createSession() {
        const active = new Map();
        let closed = false;
        return {
          async fetch(request) {
            if (closed) throw new Error('session_closed');
            const transport = http.createHttp();
            active.set(request, transport);
            try {
              const response = await transport.request(request.url, request);
              return { statusCode: response.responseCode, toString: () => response.result };
            } finally {
              active.delete(request);
            }
          },
          cancel(request) {
            if (request === undefined) {
              for (const transport of active.values()) transport.destroy();
            } else {
              active.get(request)?.destroy();
            }
          },
          close() {
            closed = true;
            this.cancel();
          }
        };
      }
    };
  `;
  const fixtureUrl = `data:text/javascript;base64,${Buffer.from(fixtureSource).toString('base64')}`;
  const native = await import(fixtureUrl);
  const boundClientUrl = await sourceModule('../../entry/src/main/ets/client/Proxies.ets',
    `import { http, rcp, CONTROLLER_ADDRESS, readRuntime, newId, readSelected, writeSelected, call, getMode, registerMemoryTrimmer } from ${JSON.stringify(fixtureUrl)};\n`);
  const speedClientUrl = await sourceModule('../../entry/src/main/ets/client/SpeedTest.ets',
    `import { webSocket, CONTROLLER_ADDRESS, readRuntime, newId, registerMemoryTrimmer } from ${JSON.stringify(fixtureUrl)};\n`);
  const preferencesUrl = await sourceModule('../../entry/src/main/ets/features/proxies/ProxyPreferences.ets',
    `import { preferences } from ${JSON.stringify(fixtureUrl)};\n` +
    `import { copyProxyStyle, defaultProxyStyle } from ${JSON.stringify(logicUrl)};\n`);
  const selectionUrl = await sourceModule('../../entry/src/main/ets/features/proxies/ProxySelection.ets',
    `import { observeProxySelections, submitProxySelection, proxyMemberNode, proxySelectionIdentity, matchesProxySelectionIdentity } from ${JSON.stringify(boundClientUrl)};\n` +
    `import { newId } from ${JSON.stringify(fixtureUrl)};\n` +
    `import { proxySelectionIntent, selectableProxyGroup } from ${JSON.stringify(logicUrl)};\n`);
  const appearanceUrl = await sourceModule('../../entry/src/main/ets/features/proxies/ProxyAppearance.ets',
    `import { copyProxyStyle, defaultProxyStyle } from ${JSON.stringify(logicUrl)};\n` +
    `import { loadProxyPreferences, saveProxyStyle, saveProxyView } from ${JSON.stringify(preferencesUrl)};\n`);
  const probesUrl = await sourceModule('../../entry/src/main/ets/features/proxies/ProxyTests.ets',
    `import { cancelProxyDelayOwner, getSharedProxyDelay, proxyMemberNode, PROXY_TEST_URL, testProxyDelays } from ${JSON.stringify(boundClientUrl)};\n` +
    `import { newId } from ${JSON.stringify(fixtureUrl)};\n` +
    `import { canTestProxy, defaultProxyStyle, proxyDelayKey, proxyGroupNames, proxyMembers, resolveProxyLeaf } from ${JSON.stringify(logicUrl)};\n`);
  const speedSessionUrl = await sourceModule('../../entry/src/main/ets/features/proxies/ProxySpeedTests.ets',
    `import { proxyMemberNode, PROXY_TEST_URL } from ${JSON.stringify(boundClientUrl)};\n` +
    `import { cancelProxySpeedOwner, DEFAULT_SPEED_TEST_MAX_BYTES, getSharedProxySpeed, MAX_QUEUED_SPEED_TESTS, testProxySpeeds } from ${JSON.stringify(speedClientUrl)};\n` +
    `import { newId } from ${JSON.stringify(fixtureUrl)};\n` +
    `import { canTestProxy, resolveProxyLeaf } from ${JSON.stringify(logicUrl)};\n`);
  return { fixtureUrl, native, client: await import(boundClientUrl), speedClient: await import(speedClientUrl),
    preferences: await import(preferencesUrl),
    selectionUrl, appearanceUrl, probesUrl, speedSessionUrl,
    ...await import(selectionUrl), ...await import(appearanceUrl), ...await import(probesUrl), ...await import(speedSessionUrl) };
}

async function drainConsumers() {
  await new Promise(resolve => setImmediate(resolve));
}

function snapshot(profile = 'one') {
  return client.offlineProxySnapshot(profile, {
    revision: 'fixture.1',
    proxies: 4,
    nodes: [
      { name: 'Alpha US', type: 'VLESS' }, { name: 'beta HK', type: 'VMess' },
      { name: 'Gamma JP', type: 'Trojan' }, { name: 'REJECT', type: 'Reject' }
    ],
    groups: [
      { name: 'Main', type: 'select', members: ['Alpha US', 'beta HK', 'Gamma JP', 'REJECT'], dynamic: false },
      { name: 'Auto', type: 'url-test', members: ['Alpha US', 'beta HK'], dynamic: false, url: 'https://example.org/204' },
      { name: 'Fallback', type: 'fallback', members: ['Alpha US'], dynamic: false },
      { name: 'Balance', type: 'load-balance', members: ['Alpha US'], dynamic: false },
      { name: 'Chain', type: 'relay', members: ['Alpha US'], dynamic: false },
      { name: 'Hidden', type: 'select', members: ['Gamma JP'], hidden: true, dynamic: false }
    ]
  }, { Main: 'Alpha US', Auto: 'beta HK' }, 'rule', true);
}

function putDelay(state, group, name, delay, map) {
  const leaf = logic.resolveProxyLeaf(state, name, group.url);
  map.set(logic.proxyDelayKey(state, leaf), delay);
}

test('独立定位和测速操作保留重复失败通知', async () => {
  const { browser } = await warmBrowserHarness();
  browser.groups = view.buildProxyViews({
    snapshot: snapshot(), style: browser.style, view: { expanded: ['Main'], currentGroup: 'Main' },
    query: 'no-matching-node', columns: 2, latest: new Map(), completedForGroup: () => new Map(),
    phases: new Map(), pending: new Map(), testingGroups: new Set(), previous: [], picker: false
  });
  const notifications = [];
  let observedNotice = browser.notice;
  let observedVersion = browser.noticeVersion;
  const consume = () => {
    if ((observedNotice !== browser.notice || observedVersion !== browser.noticeVersion) && browser.notice !== '') {
      notifications.push(browser.notice);
    }
    observedNotice = browser.notice;
    observedVersion = browser.noticeVersion;
  };
  for (let attempt = 0; attempt < 2; attempt++) {
    assert.equal(browser.locate('Main'), undefined);
    consume();
  }
  for (let attempt = 0; attempt < 2; attempt++) {
    browser.test('Main');
    consume();
  }
  assert.deepEqual(notifications, ['filtered', 'filtered', 'offline', 'offline']);
});

test('旧页签偏好恢复为可折叠列表，保留排序、尺寸和图标设置', async () => {
  const harness = await consumerHarness();
  const context = { filesDir: '/fixture' };
  const prefs = await harness.native.preferences.getPreferences();
  await prefs.put('proxyStyle', JSON.stringify({
    revision: 3,
    style: { type: 'tab', sortType: 'name', layout: 'compact', cardType: 'loose',
      iconStyle: 'hidden', hideTimeoutProxies: false }
  }));
  const saved = await harness.preferences.loadProxyPreferences(context, 'one');
  const groups = view.buildProxyViews({
    snapshot: snapshot(), style: saved.style, view: saved.view, query: '', columns: 3,
    latest: new Map(), completedForGroup: () => new Map(), phases: new Map(), pending: new Map(),
    testingGroups: new Set(), previous: [], picker: false
  });
  const main = groups.find(group => group.name === 'Main');
  assert.equal(main.expanded, false);
  assert.equal(main.rows.totalCount(), 0);
  assert.equal(main.cardType, 'loose');
  assert.equal(main.iconStyle, 'hidden');
  assert.equal(saved.style.layout, 'compact');
  const next = logic.copyProxyStyle(saved.style);
  next.cardType = 'compact';
  assert.equal(await harness.preferences.saveProxyStyle(context, saved.styleRevision, next), 4);
  const reloaded = await harness.preferences.loadProxyPreferences(context, 'one');
  assert.equal(reloaded.style.cardType, 'compact');
  assert.equal(reloaded.style.sortType, 'name');
  assert.equal(reloaded.style.iconStyle, 'hidden');
});

test('真实视图展开和快速反向保留组身份，向LazyForEach发送局部增删而非重载', () => {
  const state = snapshot();
  const style = logic.defaultProxyStyle();
  let previous = [];
  const rebuild = expanded => {
    previous = view.buildProxyViews({
      snapshot: state, style, view: { expanded, currentGroup: 'Main' }, query: '', columns: 2,
      latest: new Map(), completedForGroup: () => new Map(), phases: new Map(), pending: new Map(),
      testingGroups: new Set(), previous, picker: false
    });
    return previous;
  };
  const source = new proxyList.KeyedListSource();
  source.replace(rebuild([]));
  const group = previous.find(candidate => candidate.name === 'Main');
  const groupEvents = [];
  const rowEvents = [];
  const listener = events => ({
    onDatasetChange(operations) { events.push(operations); },
    onDataReloaded() { assert.fail('展开更新不应整表重载'); }
  });
  source.registerDataChangeListener(listener(groupEvents));
  group.rows.registerDataChangeListener(listener(rowEvents));
  source.replace(rebuild(['Main']));
  assert.equal(previous.find(candidate => candidate.name === 'Main'), group);
  assert.equal(group.rowCount, 2);
  assert.deepEqual(rowEvents, [[{ type: 'add', index: 0, count: 2 }]]);
  assert.deepEqual(groupEvents, []);
  const firstRow = group.rows.getData(0);
  const firstItems = group.rowItems;
  source.replace(rebuild(['Main']));
  assert.equal(group.rows.getData(0), firstRow);
  assert.equal(group.rowItems, firstItems);
  assert.equal(rowEvents.length, 1);
  source.replace(rebuild([]));
  source.replace(rebuild(['Main']));
  assert.equal(group.expanded, true);
  assert.equal(group.rowCount, 2);
  assert.deepEqual(rowEvents.slice(1), [
    [{ type: 'delete', index: 0, count: 2 }], [{ type: 'add', index: 0, count: 2 }]
  ]);
  assert.deepEqual(groupEvents, []);
  state.nodes.Main.members = ['Alpha US', 'Gamma JP', 'beta HK', 'REJECT'];
  const beforeMembershipChange = group.rows.getData(0);
  source.replace(rebuild(['Main']));
  assert.notEqual(group.rows.getData(0).key, beforeMembershipChange.key);
  assert.equal(group.rows.getData(0).nodes[1].name, 'Gamma JP');
  const retainedRow = group.rows.getData(0);
  assert.equal(retainedRow.last, false);
  state.nodes.Main.members = ['Alpha US', 'Gamma JP'];
  source.replace(rebuild(['Main']));
  assert.equal(group.rows.getData(0), retainedRow);
  assert.equal(retainedRow.last, true);
  state.nodes.Main.members.push('beta HK', 'REJECT');
  source.replace(rebuild(['Main']));
  assert.equal(retainedRow.last, false);
  assert.equal(group.rows.getData(1).last, true);
});

test('千节点折叠只绘制可见窗口并保留滚动锚点，组尾补齐外层留白', () => {
  const state = snapshot();
  state.nodes.Main.members = [];
  for (let index = 0; index < 1000; index++) {
    const id = `bounded-${index}`;
    state.nodes.Main.members.push(id);
    state.nodes[id] = { ...state.nodes['Alpha US'], id, name: id };
  }
  const groups = buildConsumerViews(state, {
    latest: new Map(), phases: new Map(), testingGroups: new Set(), completedFor: () => new Map()
  });
  const group = groups.find(candidate => candidate.name === 'Main');
  const rows = group.rows.values();
  assert.equal(rows.length, 500);
  group.reveal.firstRow = 120;
  group.reveal.crop = 15;
  group.reveal.anchorOffset = 320;
  const extents = rows.map(() => 94);
  group.reveal.begin(rows, extents, 500, true);
  assert.equal(group.reveal.rows.length, 7);
  assert.equal(group.reveal.rows[0], rows[120]);
  assert.equal(group.reveal.rows.at(-1), rows[126]);
  assert.equal(group.reveal.fullExtent, 7 * 94 - 15);
  assert.equal(group.reveal.anchorOffset + group.reveal.skipped + group.reveal.crop,
    320 + 120 * 94 + 15);
  group.reveal.firstRow = 499;
  group.reveal.crop = 0;
  group.reveal.begin(rows, extents, 500, true);
  assert.equal(group.reveal.rows.length, 1);
  assert.equal(group.reveal.fullExtent, 94);
  group.reveal.seek(extents, 120 * 94 + 15);
  assert.deepEqual([group.reveal.firstRow, group.reveal.crop], [120, 15]);
  assert.equal(group.rows.totalCount(), 500);
});

test('五种组类型与手动选择权限，自动首选不冒充actual now', () => {
  const state = snapshot();
  for (const type of ['Selector', 'URLTest', 'Fallback']) assert.equal(logic.selectableProxyGroup(type), true);
  for (const type of ['LoadBalance', 'Relay']) assert.equal(logic.selectableProxyGroup(type), false);
  assert.equal(state.nodes.Main.now, 'Alpha US');
  assert.equal(state.nodes.Auto.now, '');
  assert.equal(state.selected.Auto, 'beta HK');
  assert.equal(client.canonicalProxyType('load-balance'), 'LoadBalance');
  assert.deepEqual(logic.proxySelectionIntent('Selector', 'A', 'A'), { changed: false, clearPin: false, name: 'A' });
  for (const type of ['URLTest', 'Fallback']) {
    assert.deepEqual(logic.proxySelectionIntent(type, '', 'A'), { changed: true, clearPin: false, name: 'A' });
    assert.deepEqual(logic.proxySelectionIntent(type, 'A', 'A'), { changed: true, clearPin: true, name: '' });
  }
  for (const type of ['LoadBalance', 'Relay']) {
    assert.equal(logic.proxySelectionIntent(type, 'A', 'B').changed, false);
  }
});

test('英文分组标题沿用内核的 Selector 类型名，不与手动选择动作混淆', async () => {
  const base = JSON.parse(await readFile(new URL('../../entry/src/main/resources/base/element/string.json', import.meta.url)));
  const labels = await import(await sourceModule('../../entry/src/main/ets/features/proxies/ProxyLabels.ets',
    `const strings = ${JSON.stringify(Object.fromEntries(base.string.filter(item => item.name.startsWith('proxy_type_'))
      .map(item => ['app.string.' + item.name, item.value])))}; const $r = key => strings[key];\n`));
  for (const type of ['select', 'Selector']) {
    assert.equal(labels.proxyTypeLabel(client.canonicalProxyType(type)), 'Selector');
  }
});

test('名称和类型按多词且不区分大小写匹配，不匹配组名', () => {
  const state = snapshot();
  assert.equal(logic.proxyMatches(state.nodes['Alpha US'], '  us  vLeSs '), true);
  assert.equal(logic.proxyMatches(state.nodes['Alpha US'], 'us vmess'), false);
  assert.equal(logic.proxyMembers(state, state.nodes.Main, 'Main', logic.defaultProxyStyle(), new Map()).length, 0);
  assert.equal(logic.proxyGroupNames(state).includes('Main'), true);
});

test('none保留核心顺序；name使用确定的字符串比较', () => {
  const state = snapshot();
  const style = logic.defaultProxyStyle();
  assert.deepEqual(logic.proxyMembers(state, state.nodes.Main, '', style, new Map()).map(node => node.name),
    ['Alpha US', 'beta HK', 'Gamma JP', 'REJECT']);
  style.sortType = 'name';
  assert.deepEqual(logic.proxyMembers(state, state.nodes.Main, '', style, new Map()).map(node => node.name),
    ['Alpha US', 'Gamma JP', 'REJECT', 'beta HK']);
});

test('599/600及0/-1/-2状态和颜色边界', () => {
  assert.equal(logic.proxyDelayDisplay(599).kind, 'success');
  assert.equal(logic.proxyDelayDisplay(600).kind, 'warning');
  assert.equal(logic.proxyDelayDisplay(0).kind, 'untested');
  assert.equal(logic.proxyDelayDisplay(-1).kind, 'timeout');
  assert.equal(logic.proxyDelayDisplay(-2).kind, 'failed');
});

test('HTTP未执行、取消与无结论不误报节点失败', () => {
  assert.equal(client.proxyDelayResponse(200, '{"delay":599}'), 599);
  assert.equal(client.proxyDelayResponse(200, '{"delay":0}'), undefined);
  assert.equal(client.proxyDelayResponse(504, ''), -1);
  assert.equal(client.proxyDelayResponse(503, ''), -2);
  for (const status of [400, 404, 409, 429, 500]) {
    assert.equal(client.proxyDelayResponse(status, ''), undefined);
  }
});

test('delay按正值、未测、超时、失败分层，同层保留核心顺序', () => {
  const state = snapshot();
  const group = state.nodes.Main;
  const style = logic.defaultProxyStyle();
  style.sortType = 'delay';
  const completed = new Map();
  putDelay(state, group, 'Alpha US', -2, completed);
  putDelay(state, group, 'beta HK', -1, completed);
  putDelay(state, group, 'Gamma JP', 600, completed);
  const groups = view.buildProxyViews({
    snapshot: state, style, view: { expanded: ['Main'], currentGroup: 'Main' }, query: '', columns: 2,
    latest: completed, completedForGroup: () => completed, phases: new Map(), pending: new Map(),
    testingGroups: new Set(), previous: [], picker: false
  });
  assert.deepEqual(groups.find(item => item.name === 'Main').rowItems.flatMap(row => row.nodes.map(node => node.name)),
    ['Gamma JP', 'REJECT', 'beta HK', 'Alpha US']);
});

test('隐藏使用完成批次，保留选择、未测及不可测；全失败和单一搜索仍可重测', () => {
  const state = snapshot();
  const group = state.nodes.Main;
  const style = logic.defaultProxyStyle();
  style.hideTimeoutProxies = true;
  const completed = new Map();
  putDelay(state, group, 'Alpha US', -1, completed);
  putDelay(state, group, 'beta HK', -2, completed);
  assert.deepEqual(logic.proxyMembers(state, group, '', style, completed).map(node => node.name),
    ['Alpha US', 'Gamma JP', 'REJECT']);
  assert.deepEqual(logic.proxyMembers(state, group, 'beta', style, completed).map(node => node.name), ['beta HK']);
  assert.equal(logic.proxyMembers(state, group, '', style, new Map()).length, 4);
  group.members = ['beta HK', 'Gamma JP'];
  group.now = '';
  state.selected.Main = '';
  putDelay(state, group, 'Gamma JP', -1, completed);
  assert.equal(logic.proxyMembers(state, group, '', style, completed).length, 2);
});

test('结果按配置、revision、URL与真实叶子隔离', () => {
  const one = snapshot('one');
  const two = snapshot('two');
  const first = logic.resolveProxyLeaf(one, 'Alpha US', 'https://a.example/204');
  const second = logic.resolveProxyLeaf(two, 'Alpha US', 'https://a.example/204');
  assert.notEqual(logic.proxyDelayKey(one, first), logic.proxyDelayKey(two, second));
  assert.notEqual(logic.proxyDelayKey(one, first),
    logic.proxyDelayKey(one, logic.resolveProxyLeaf(one, 'Alpha US', 'https://b.example/204')));
  const old = logic.proxyDelayKey(one, first);
  one.revision = 'updated';
  assert.notEqual(old, logic.proxyDelayKey(one, first));
  one.nodes.Auto.now = 'beta HK';
  const nested = logic.resolveProxyLeaf(one, 'Auto', 'https://outer.example/204');
  assert.equal(nested.name, 'beta HK');
  assert.equal(nested.url, 'https://example.org/204');
});

test('嵌套组环、缺失和未选择有明确结果，不递归卡死', () => {
  const state = snapshot();
  state.nodes.Main.now = 'Auto';
  state.nodes.Auto.now = 'Main';
  assert.equal(logic.resolveProxyLeaf(state, 'Main', '').reason, 'cycle');
  assert.equal(logic.resolveProxyLeaf(state, 'missing', '').reason, 'missing');
  state.nodes.Auto.now = '';
  assert.equal(logic.resolveProxyLeaf(state, 'Auto', '').reason, 'unselected');
});

test('订阅删当前组后回退有效组；规则/直连导航与搜索独立', () => {
  const state = snapshot();
  assert.equal(logic.proxyGroupNames(state).includes('Hidden'), false);
  assert.deepEqual(logic.validProxyView({ expanded: ['Main', 'deleted'], currentGroup: 'deleted' }, ['Main', 'Auto'], 'rule'),
    { expanded: ['Main'], currentGroup: 'Main' });
  const ruled = logic.proxyGroupNames(state);
  state.mode = 'direct';
  assert.deepEqual(logic.proxyGroupNames(state), ruled);
});

test('网格布局及千节点排序保持完整稳定', () => {
  assert.equal(logic.proxyColumnCount(360, 'standard'), 2);
  assert.equal(logic.proxyColumnCount(360, 'loose'), 1);
  assert.equal(logic.proxyColumnCount(360, 'compact'), 3);
  assert.equal(logic.proxyColumnCount(800, 'standard'), 4);
  const state = snapshot();
  const group = state.nodes.Main;
  group.members = [];
  for (let index = 0; index < 1000; index++) {
    const name = `node-${String(index).padStart(4, '0')}`;
    group.members.unshift(name);
    state.nodes[name] = { ...state.nodes['Alpha US'], id: name, name };
  }
  const style = logic.defaultProxyStyle();
  style.sortType = 'name';
  const members = logic.proxyMembers(state, group, '', style, new Map());
  assert.equal(members.length, 1000);
  assert.equal(members[0].name, 'node-0000');
  assert.equal(members.at(-1).name, 'node-0999');
});

test('迟到选择广播不能修改同配置的新boot或新配置revision', async () => {
  for (const identity of [
    { bootId: 'boot.two', revision: 'config.one' },
    { bootId: 'boot.one', revision: 'config.two' },
    { bootId: 'boot.one', revision: 'config.one', configRevision: 2 }
  ]) {
    const harness = await consumerHarness();
    const previous = snapshot();
    previous.online = true;
    previous.bootId = 'boot.one';
    previous.revision = 'config.one';
    previous.configRevision = 1;
    let current = previous;
    let reloads = 0;
    const session = new harness.ProxySelectionSession(() => {}, () => {}, () => { reloads++; });
    session.observe(() => current);
    session.choose('/fixture', previous, 'Main', 'beta HK', true, () => current === previous);
    await drainConsumers();
    assert.equal(harness.native.commands.length, 1);
    current = snapshot();
    current.online = true;
    current.bootId = identity.bootId;
    current.revision = identity.revision;
    current.configRevision = identity.configRevision ?? 1;
    current.nodes.Main.now = 'Gamma JP';
    current.selected.Main = 'Gamma JP';
    harness.native.commands[0].resolve(JSON.stringify({
      changed: true, selected: 'beta HK', selectedId: 'beta HK', pinned: '', cleanupFailed: false
    }));
    await drainConsumers();
    assert.equal(current.nodes.Main.now, 'Gamma JP');
    assert.equal(current.selected.Main, 'Gamma JP');
    assert.ok(reloads > 0);
    session.unobserve();
  }
});

test('同一身份的选择成功仍同步实际采用节点', async () => {
  const harness = await consumerHarness();
  const current = snapshot();
  current.online = true;
  current.bootId = 'boot.one';
  const session = new harness.ProxySelectionSession(() => {}, () => {}, () => {});
  session.observe(() => current);
  session.choose('/fixture', current, 'Main', 'beta HK', true, () => true);
  await drainConsumers();
  harness.native.commands[0].resolve(JSON.stringify({
    changed: true, selected: 'beta HK', selectedId: 'beta HK', pinned: '', cleanupFailed: false
  }));
  await drainConsumers();
  assert.equal(current.nodes.Main.now, 'beta HK');
  assert.equal(session.pending.size, 0);
  session.unobserve();
});

test('展开草稿重试保留picker后来保存的当前组', async () => {
  const harness = await consumerHarness();
  const context = { filesDir: '/fixture' };
  const page = new harness.ProxyAppearance(() => {});
  const picker = new harness.ProxyAppearance(() => {});
  await Promise.all([page.load(context, 'one', () => true), picker.load(context, 'one', () => true)]);
  harness.native.failNextFlush();
  await page.persistView(context, 'one', { expanded: ['Main'] }, () => true);
  assert.equal(page.error, true);
  await picker.persistView(context, 'one', { currentGroup: 'Auto' }, () => true);
  const restored = await page.retry(context, 'one', () => true);
  assert.deepEqual(restored, { expanded: ['Main'], currentGroup: 'Auto' });
  const saved = await harness.preferences.loadProxyPreferences(context, 'one');
  assert.deepEqual(saved.view, { expanded: ['Main'], currentGroup: 'Auto' });
  assert.equal(page.error, false);
});

test('迟到视图重试不能覆盖重试期间的新展开意图', async () => {
  const harness = await consumerHarness();
  const context = { filesDir: '/fixture' };
  const page = new harness.ProxyAppearance(() => {});
  await page.load(context, 'one', () => true);
  harness.native.failNextFlush();
  await page.persistView(context, 'one', { expanded: ['Main'] }, () => true);
  const release = harness.native.holdNextFlush();
  const retry = page.retry(context, 'one', () => true);
  await drainConsumers();
  const newer = page.persistView(context, 'one', { expanded: ['Auto'] }, () => true);
  release();
  const result = await retry;
  await newer;
  assert.equal(result, undefined);
  const saved = await harness.preferences.loadProxyPreferences(context, 'one');
  assert.deepEqual(saved.view.expanded, ['Auto']);
});

test('取消一页的在途和排队任务不打断另一页独立的点测，空闲后可继续测', async t => {
  const harness = await consumerHarness();
  const current = snapshot();
  current.online = true;
  current.bootId = 'boot.cancel';
  current.nodes.Main.members = Array.from({ length: 48 }, (_, i) => `other-${i}`);
  for (const id of current.nodes.Main.members) current.nodes[id] = { ...current.nodes['Alpha US'], id, name: id };
  const group = new harness.ProxyTestSession(() => {}, () => {});
  const picker = new harness.ProxyTestSession(() => {}, () => {});
  t.after(() => { group.cancel(); picker.cancel(); });
  const { requests } = harness.native;
  group.start('/fixture', current, 'Main', '');
  await drainConsumers();
  const first = current.nodes.Main.members[0];
  picker.start('/fixture', current, 'Main', '', first);
  await drainConsumers();
  const sent = requests.length;
  group.cancel();
  await drainConsumers();
  requests.find(req => new URL(req.url).searchParams.get('id') === first).reply(200, '{"delay":31}');
  await drainConsumers();
  assert.equal(requests.length, sent);
  assert.deepEqual([...picker.latest.values()], [31]);
  picker.start('/fixture', current, 'Main', '', first);
  await drainConsumers();
  requests.at(-1).reply(200, '{"delay":58}');
  await drainConsumers();
  assert.deepEqual([...picker.latest.values()], [58]);
});

test('整组满载时点测排队节点立即启动，后续点测先于普通队列且共享原请求', async t => {
  const harness = await consumerHarness();
  const current = snapshot();
  current.online = true;
  current.bootId = 'boot.priority';
  const ids = Array.from({ length: 64 }, (_, i) => `leaf-${i}`);
  current.nodes.Main.members = ids;
  for (const id of ids) current.nodes[id] = { ...current.nodes['Alpha US'], id, name: id };
  const group = new harness.ProxyTestSession(() => {}, () => {});
  const picker = new harness.ProxyTestSession(() => {}, () => {});
  t.after(() => { group.cancel(); picker.cancel(); });
  const { requests } = harness.native;
  const target = req => new URL(req.url).searchParams.get('id');
  group.start('/fixture', current, 'Main', '');
  await drainConsumers();
  const full = requests.length;
  assert.ok(full > 1 && full < ids.length - 2);
  picker.start('/fixture', current, 'Main', '', ids.at(-1));
  group.start('/fixture', current, 'Main', '', ids.at(-2));
  await drainConsumers();
  assert.deepEqual(requests.slice(full).map(target), [ids.at(-1)]);
  picker.cancel();
  requests[full].reply(200, '{"delay":74}');
  await drainConsumers();
  assert.equal(target(requests[full + 1]), ids.at(-2));
  for (const req of requests.slice(0, full)) req.reply(200, '{"delay":90}');
  requests[full + 1].reply(200, '{"delay":68}');
  await drainConsumers();
  for (let i = full + 2; i < requests.length; i++) {
    requests[i].reply(200, '{"delay":100}');
    await drainConsumers();
  }
  assert.deepEqual(requests.map(target).sort(), ids.slice().sort());
  assert.equal(group.running(), false);
  const promoted = logic.resolveProxyLeaf(current, ids.at(-1), '', 'Main');
  assert.equal(group.latest.get(logic.proxyDelayKey(current, promoted)), 74);
});

test('重叠单节点和组测试不提前改变活动组的隐藏快照', async () => {
  for (const firstGroup of ['Quick', 'Main']) {
    const harness = await consumerHarness();
    const current = snapshot();
    current.online = true;
    current.bootId = 'boot.one';
    current.nodes.Main.members = ['beta HK', 'Gamma JP'];
    current.nodes.Main.now = 'Gamma JP';
    current.nodes.Main.nowId = 'Gamma JP';
    current.selected.Main = 'Gamma JP';
    current.nodes.Quick = { ...current.nodes.Main, id: 'Quick', name: 'Quick', members: ['beta HK'], now: 'beta HK', nowId: 'beta HK' };
    current.groups.push('Quick');
    const session = new harness.ProxyTestSession(() => {}, () => {});
    session.start('/fixture', current, firstGroup, '', 'beta HK');
    session.start('/fixture', current, 'Main', '');
    await drainConsumers();
    const style = logic.defaultProxyStyle();
    style.hideTimeoutProxies = true;
    const beta = harness.native.requests.find(request => new URL(request.url).searchParams.get('id') === 'beta HK');
    const gamma = harness.native.requests.find(request => new URL(request.url).searchParams.get('id') === 'Gamma JP');
    assert.ok(beta);
    assert.ok(gamma);
    beta.reply(503);
    await drainConsumers();
    assert.equal(session.testingGroups.has('Main'), true);
    assert.deepEqual(logic.proxyMembers(current, current.nodes.Main, '', style, session.completedFor('Main'))
      .map(node => node.name), ['beta HK', 'Gamma JP']);
    gamma.reply(200, '{"delay":120}');
    await drainConsumers();
    assert.equal(session.testingGroups.has('Main'), false);
    assert.deepEqual(logic.proxyMembers(current, current.nodes.Main, '', style, session.completedFor('Main'))
      .map(node => node.name), ['Gamma JP']);
    session.cancel();
  }
});

test('过期视图提交保留草稿，重试按最新revision只提交自己的字段', async () => {
  const harness = await consumerHarness();
  const context = { filesDir: '/fixture' };
  const page = new harness.ProxyAppearance(() => {});
  const picker = new harness.ProxyAppearance(() => {});
  await Promise.all([page.load(context, 'one', () => true), picker.load(context, 'one', () => true)]);
  await page.persistView(context, 'one', { expanded: ['Main'] }, () => true);
  await picker.persistView(context, 'one', { currentGroup: 'Auto' }, () => true);
  assert.equal(picker.error, true);
  const beforeRetry = await harness.preferences.loadProxyPreferences(context, 'one');
  assert.deepEqual(beforeRetry.view, { expanded: ['Main'], currentGroup: '' });
  const merged = await picker.retry(context, 'one', () => true);
  assert.deepEqual(merged, { expanded: ['Main'], currentGroup: 'Auto' });
  assert.equal(picker.error, false);
});

test('在线provider同名节点保留真实协议、历史和嵌套测速归属', async () => {
  const harness = await consumerHarness();
  const status = { running: true, profile: 'one', bootId: 'fixture', revision: 1, configRevision: 1 };
  const url = 'https://example.org/204';
  const ref = (id, name, provider = '') => ({ id, name, provider, selectable: true });
  const graph = {
    proxies: { Outer: ref('outer', 'Outer'), AutoA: ref('auto.a', 'AutoA'), AutoB: ref('auto.b', 'AutoB') },
    nodes: {
      outer: { name: 'Outer', type: 'Selector' },
      'auto.a': { name: 'AutoA', type: 'URLTest', testUrl: url },
      'auto.b': { name: 'AutoB', type: 'Fallback', testUrl: url },
      'node.a': { name: 'Shared', type: 'VLESS', extra: { [url]: { history: [{ delay: 55 }] } } },
      'node.b': { name: 'Shared', type: 'Trojan', extra: { [url]: { history: [{ delay: 123 }] } } }
    },
    members: {
      Outer: [ref('auto.a', 'AutoA'), ref('auto.b', 'AutoB')],
      AutoA: [ref('node.a', 'Shared', 'First')],
      AutoB: [ref('node.b', 'Shared', 'Second')]
    },
    actual: { Outer: 'auto.a', AutoA: 'node.a', AutoB: 'node.b' }
  };
  const pending = harness.client.readOnlineProxies('/fixture', 'one', undefined);
  await drainConsumers();
  harness.native.commands.shift().resolve(JSON.stringify(status));
  await drainConsumers();
  for (const command of harness.native.commands.splice(0)) {
    if (command.path === '/arkclash/proxies') command.resolve(JSON.stringify(graph));
    else if (command.path === '/arkclash/selections') command.resolve('{"profile":"one","selected":{}}');
    else assert.fail(`unexpected snapshot request ${command.path}`);
  }
  await drainConsumers();
  harness.native.commands.shift().resolve(JSON.stringify(status));
  const current = await pending;
  const first = logic.resolveProxyLeaf(current, 'auto.a', url, 'Outer');
  const second = logic.resolveProxyLeaf(current, 'auto.b', url, 'Outer');
  assert.equal(first.type, 'VLESS');
  assert.equal(second.type, 'Trojan');
  assert.equal(first.group, 'AutoA');
  assert.equal(second.group, 'AutoB');
  assert.notEqual(logic.proxyDelayKey(current, first), logic.proxyDelayKey(current, second));
  assert.equal(logic.proxyMembers(current, current.nodes.AutoA, 'vless', logic.defaultProxyStyle(), new Map())[0].name,
    'Shared');
  const session = new harness.ProxyTestSession(() => {}, () => {});
  session.seed(current);
  assert.equal(session.latest.get(logic.proxyDelayKey(current, first)), 55);
  assert.equal(session.latest.get(logic.proxyDelayKey(current, second)), 123);
  session.start('/fixture', current, 'Outer', '');
  await drainConsumers();
  assert.deepEqual(harness.native.requests.map(request => new URL(request.url).searchParams.get('group')).sort(),
    ['AutoA', 'AutoB']);
  session.cancel();
});

async function readConsumerGraph(harness, graph, summary) {
  const status = { running: true, profile: 'one', bootId: 'fixture', revision: 1, configRevision: 1,
    tunAttached: false, vpnCreated: false, forward: 'stopped' };
  const pending = harness.client.readOnlineProxies('/fixture', 'one', summary);
  await drainConsumers();
  harness.native.commands.shift().resolve(JSON.stringify(status));
  await drainConsumers();
  for (const command of harness.native.commands.splice(0)) {
    if (command.path === '/arkclash/proxies') command.resolve(JSON.stringify(graph));
    else if (command.path === '/arkclash/selections') command.resolve('{"profile":"one","selected":{}}');
    else assert.fail(`unexpected snapshot request ${command.path}`);
  }
  await drainConsumers();
  harness.native.commands.shift().resolve(JSON.stringify({ ...status, revision: status.revision + 1,
    tunAttached: true, vpnCreated: true, forward: 'running' }));
  return await pending;
}

test('同一实例跨组保留各自的可选状态，修订区分成员结构而非当前选择', async () => {
  const harness = await consumerHarness();
  const ref = (id, name, selectable = true) => ({ id, name, provider: 'pool', selectable });
  const single = '1';
  const mixed = '组"🌐';
  const a = ref('a', '同名');
  const b = ref('b', '同名');
  const graph = {
    proxies: { [single]: ref('g1', single), [mixed]: ref('g2', mixed) },
    nodes: { g1: { name: single, type: 'Selector' }, g2: { name: mixed, type: 'Selector' },
      a: { name: a.name, type: 'Direct' }, b: { name: b.name, type: 'Direct' } },
    members: { [single]: [a], [mixed]: [{ ...a, selectable: false }, { ...b, selectable: false }] },
    actual: { [single]: 'a', [mixed]: 'b' }
  };
  const snapshot = await readConsumerGraph(harness, graph);
  const lookup = (group, id) => harness.client.proxyMemberNode(snapshot, group, id);
  assert.equal(lookup(single, 'a').selectable, true);
  assert.equal(lookup(mixed, 'a').selectable, false);
  assert.equal(lookup(mixed, 'b').selectable, false);
  graph.actual[mixed] = 'a';
  assert.equal((await readConsumerGraph(harness, graph)).revision, snapshot.revision);
  graph.members[mixed].reverse();
  assert.notEqual((await readConsumerGraph(harness, graph)).revision, snapshot.revision);
  graph.members[mixed] = [a, b];
  graph.actual[mixed] = 'b';
  graph.retired = { a: true };
  const retired = await readConsumerGraph(harness, graph);
  assert.equal(retired.actualNodes[single].retired, true);
  assert.equal(retired.actualNodes[single].selectable, false);
  assert.equal(harness.client.proxyMemberNode(retired, mixed, 'a').selectable, true);
});

test('在线节点页按生效配置排序，旧内核快照沿用原配置摘要', async () => {
  const harness = await consumerHarness();
  const names = ['Alpha', 'GLOBAL', 'Script', 'Zed'];
  const graph = {
    proxies: Object.fromEntries(names.map(name => [name, { id: name, name, selectable: true }])),
    nodes: Object.fromEntries(names.map(name => [name, { name, type: 'Selector' }])),
    members: {}, actual: {}
  };
  const summary = { groups: [{ name: 'Alpha' }, { name: 'Zed' }] };
  const controller = await controllerConsumer(harness.fixtureUrl);
  const live = await readConsumerGraph(harness, { ...graph, groups: ['GLOBAL', 'Zed', 'Script', 'Alpha'] }, summary);
  assert.deepEqual(logic.proxyGroupNames(live), ['Zed', 'Script', 'Alpha']);
  const legacy = await readConsumerGraph(harness, graph, summary);
  assert.deepEqual(logic.proxyGroupNames(legacy), ['Alpha', 'Zed', 'Script']);
  // 自定义 GLOBAL 只是子集；脚本可能移除组，空列表也不能触发旧版回退。
  for (const order of [[], ['Script'], ['Zed', 'Alpha'], ['Alpha', 'Script', 'Zed']]) {
    const active = { ...graph, groups: order, members: { GLOBAL: [graph.proxies.Zed] } };
    const live = await readConsumerGraph(harness, active, summary);
    assert.deepEqual(logic.proxyGroupNames(live), order);
    const rows = controller.getGroupRows('/fixture');
    await drainConsumers();
    harness.native.requests.shift().reply(200, '{"mode":"rule"}');
    await drainConsumers();
    harness.native.requests.shift().reply(200, JSON.stringify(active));
    assert.deepEqual((await rows ?? []).map(row => row.name), order);
  }
});

function buildConsumerViews(current, session) {
  return view.buildProxyViews({
    snapshot: current, style: logic.defaultProxyStyle(), view: { expanded: current.groups, currentGroup: current.groups[0] },
    query: '', columns: 2, latest: session.latest, completedForGroup: name => session.completedFor(name),
    phases: session.phases, pending: new Map(), testingGroups: session.testingGroups, previous: [], picker: false
  });
}

test('同一URLTest和Fallback的两个provider同名项保留第二actual与独立结果，跨组同实例共享测速', async () => {
  const harness = await consumerHarness();
  const url = 'https://example.org/204';
  const ref = (id, name, provider = '', selectable = true) => ({ id, name, provider, selectable });
  const members = [ref('shared.first', 'Shared', 'First', false), ref('shared.second', 'Shared', 'Second', false)];
  const current = await readConsumerGraph(harness, {
    proxies: { Auto: ref('auto', 'Auto'), Fallback: ref('fallback', 'Fallback') },
    nodes: {
      auto: { name: 'Auto', type: 'URLTest', testUrl: url },
      fallback: { name: 'Fallback', type: 'Fallback', testUrl: url },
      'shared.first': { name: 'Shared', type: 'VLESS', extra: { [url]: { history: [{ delay: 55 }] } } },
      'shared.second': { name: 'Shared', type: 'Trojan', extra: { [url]: { history: [{ delay: 123 }] } } }
    },
    members: { Auto: members, Fallback: members }, actual: { Auto: 'shared.second', Fallback: 'shared.second' }
  });
  const tests = new harness.ProxyTestSession(() => {}, () => {});
  tests.seed(current);
  for (const group of buildConsumerViews(current, tests)) {
    assert.equal(group.nodes.length, 2);
    assert.deepEqual(group.nodes.map(node => node.name), ['Shared', 'Shared']);
    assert.deepEqual(group.nodes.map(node => node.selected), [false, true]);
    assert.deepEqual(group.nodes.map(node => node.selectable), [false, false]);
    assert.deepEqual(group.nodes.map(node => node.addressable), [false, false]);
    assert.deepEqual(group.nodes.map(node => node.testable), [true, true]);
    assert.deepEqual(group.nodes.map(node => node.delay), [55, 123]);
    assert.equal(group.rows.getData(0).nodes.length, 2);
    assert.notEqual(group.nodes[0].key, group.nodes[1].key);
  }
  const notices = [];
  const selection = new harness.ProxySelectionSession(() => {}, notice => notices.push(notice), () => {});
  selection.choose('/fixture', current, 'Auto', 'shared.second', true, () => true);
  selection.choose('/fixture', current, 'Auto', 'shared.first', true, () => true);
  assert.deepEqual(notices, ['notAddressable', 'notAddressable']);
  assert.equal(harness.native.commands.length, 0);
  tests.start('/fixture', current, 'Auto', '');
  tests.start('/fixture', current, 'Fallback', '');
  await drainConsumers();
  assert.equal(harness.native.requests.length, 2);
  for (const request of harness.native.requests) {
    const query = new URL(request.url).searchParams;
    assert.equal(query.get('expectedBootId'), 'fixture');
    assert.equal(query.get('expectedRevision'), '1');
    assert.equal(query.get('group'), 'Auto');
    if (query.get('id') === 'shared.first') request.reply(503);
    else if (query.get('id') === 'shared.second') request.reply(200, '{"delay":112}');
    else assert.fail(`wrong real member ID: ${query.get('id')}`);
  }
  await drainConsumers();
  for (const group of buildConsumerViews(current, tests)) {
    assert.deepEqual(group.nodes.map(node => node.delay), [-2, 112]);
    assert.deepEqual(group.nodes.map(node => node.selected), [false, true]);
  }
  current.online = false;
  current.offlineWritable = false;
  for (const group of buildConsumerViews(current, tests)) {
    assert.equal(group.nodes.length, 2);
    assert.deepEqual(group.nodes.map(node => node.selected), [false, true]);
    assert.deepEqual(group.nodes.map(node => node.selectable), [false, false]);
    assert.deepEqual(group.nodes.map(node => node.testable), [false, false]);
  }
  assert.equal(logic.resolveProxyLeaf(current, 'shared.second', url, 'Auto').id, 'shared.second');
  tests.cancel();
});

async function withSelectedProfile(operation) {
  const dir = await fsp.mkdtemp(path.join(os.tmpdir(), 'arkclash-proxy-consumer-'));
  try {
    await store.writeList(dir, { version: 1, current: 'one', subscriptions: [], profiles: [
      { id: 'one', name: 'One', nameEdited: false, subscription: '', type: 'local' }
    ] });
    await store.writeSelected(dir, 'one', { Main: 'Alpha US' });
    await operation(dir, store.selectedPath(dir, 'one'));
  } finally {
    await fsp.rm(dir, { recursive: true, force: true });
  }
}

test('unknown在真实Session入口和client最后写入均拒绝selected.json，确认stopped恢复', async () => {
  await withSelectedProfile(async (dir, file) => {
    const harness = await consumerHarness();
    let current = snapshot();
    current.offlineWritable = false;
    const before = await fsp.readFile(file, 'utf8');
    const notices = [];
    const session = new harness.ProxySelectionSession(() => {}, notice => notices.push(notice), () => {});
    session.observe(() => current);
    session.choose(dir, current, 'Main', 'beta HK', true, () => true);
    await drainConsumers();
    assert.deepEqual(notices, ['hostUnknown']);
    assert.equal(session.pending.size, 0);
    const command = {
      profile: 'one', group: 'Main', name: 'beta HK', nodeId: 'beta HK', clearPin: false,
      closeConnections: true, operationId: 'bypass-session', expectedBootId: '', expectedRevision: 0
    };
    await assert.rejects(harness.client.submitProxySelection(dir, command, current.nodes.Main,
      harness.client.proxySelectionIdentity(current), () => true), /proxy_selection_stale/);
    assert.equal(await fsp.readFile(file, 'utf8'), before);
    current = snapshot();
    session.choose(dir, current, 'Main', 'beta HK', true, () => current.offlineWritable);
    await harness.client.flushProxySelections(dir);
    await drainConsumers();
    assert.deepEqual(JSON.parse(await fsp.readFile(file, 'utf8')), { Main: 'beta HK' });
    assert.equal(current.nodes.Main.now, 'beta HK');
    session.unobserve();
  });
});

test('离线选择在rename前后身份变化均取消真实提交并保留旧文件，之后stopped可恢复', async () => {
  for (const stage of ['before', 'after']) {
    for (const change of ['unknown', 'running', 'revision']) {
      await withSelectedProfile(async (dir, file) => {
        const harness = await consumerHarness();
        let current = snapshot();
        const identity = harness.client.proxySelectionIdentity(current);
        const before = await fsp.readFile(file, 'utf8');
        const session = new harness.ProxySelectionSession(() => {}, () => {}, () => {});
        session.observe(() => current);
        const gate = holdSelectedRename(file, stage);
        session.choose(dir, current, 'Main', 'beta HK', true,
          () => harness.client.matchesProxySelectionIdentity(current, identity));
        const settling = harness.client.flushProxySelections(dir).then(() => undefined, error => error);
        await gate.entered;
        current = snapshot();
        if (change === 'unknown') current.offlineWritable = false;
        else if (change === 'running') { current.online = true; current.offlineWritable = false; current.bootId = 'new'; }
        else current.revision = 'new';
        gate.release();
        const error = await settling;
        assert.match(error?.message ?? '', /canceled|proxy_selection_stale/);
        assert.equal(await fsp.readFile(file, 'utf8'), before);
        assert.deepEqual((await fsp.readdir(path.dirname(file))).filter(name => name.endsWith('.tmp')), []);
        current = snapshot();
        session.choose(dir, current, 'Main', 'beta HK', true, () => current.offlineWritable);
        await harness.client.flushProxySelections(dir);
        await drainConsumers();
        assert.deepEqual(JSON.parse(await fsp.readFile(file, 'utf8')), { Main: 'beta HK' });
        session.unobserve();
      });
    }
  }
});

test('已有同名自动首选可明确清除组pin，actual仍标记第二实例', async () => {
  const harness = await consumerHarness();
  const current = snapshot();
  current.online = true;
  current.offlineWritable = false;
  current.bootId = 'fixture';
  current.nodes.Auto.members = ['first', 'second'];
  current.nodes.Auto.now = 'Shared';
  current.nodes.Auto.nowId = 'second';
  current.memberNodes.Auto = {
    first: { ...current.nodes['Alpha US'], id: 'first', name: 'Shared', selectable: false },
    second: { ...current.nodes['beta HK'], id: 'second', name: 'Shared', selectable: false }
  };
  current.selected.Auto = 'Shared';
  const tests = new harness.ProxyTestSession(() => {}, () => {});
  let group = buildConsumerViews(current, tests).find(item => item.name === 'Auto');
  assert.equal(group.pinned, 'Shared');
  assert.deepEqual(group.nodes.map(node => node.pinned), [false, false]);
  assert.deepEqual(group.nodes.map(node => node.selected), [false, true]);
  const session = new harness.ProxySelectionSession(() => {}, () => {}, () => {});
  session.observe(() => current);
  session.clearPin('/fixture', current, 'Auto', true, () => true);
  await drainConsumers();
  const command = harness.native.commands[0];
  assert.equal(command.path, '/arkclash/selection');
  assert.equal(JSON.parse(command.body).clearPin, true);
  assert.equal(JSON.parse(command.body).name, '');
  assert.equal(JSON.parse(command.body).nodeId, '');
  command.resolve('{"changed":true,"selected":"Shared","selectedId":"second","pinned":"","cleanupFailed":false}');
  await drainConsumers();
  group = buildConsumerViews(current, tests).find(item => item.name === 'Auto');
  assert.equal(group.pinned, '');
  assert.deepEqual(group.nodes.map(node => node.selected), [false, true]);
  session.unobserve();
  tests.cancel();
});

async function controllerConsumer(fixtureUrl) {
  const request = await sourceModule('../../entry/src/main/ets/shared/ControllerRequest.ets',
    `import { http, CONTROLLER_ADDRESS, readRuntime } from ${JSON.stringify(fixtureUrl)};\n`);
  return import(await sourceModule('../../entry/src/main/ets/client/Controller.ets',
    `import { http } from ${JSON.stringify(fixtureUrl)};\nimport { call } from ${JSON.stringify(request)};\n`));
}

test('实际Controller首页摘要按运行顺序列出可见组，保留自动组第二同名实例历史', async () => {
  const harness = await consumerHarness();
  const controller = await controllerConsumer(harness.fixtureUrl);
  let picks;
  const pending = controller.getMainGroup('/fixture', '', value => { picks = value; });
  await drainConsumers();
  const mode = harness.native.requests.shift();
  assert.equal(new URL(mode.url).pathname, '/configs');
  mode.reply(200, '{"mode":"rule"}');
  await drainConsumers();
  const graph = harness.native.requests.shift();
  assert.equal(new URL(graph.url).pathname, '/arkclash/proxies');
  graph.reply(200, JSON.stringify({
    groups: ['GLOBAL', 'Auto', 'Extra', 'Hidden'],
    proxies: { GLOBAL: { id: 'global', name: 'GLOBAL' }, Auto: { id: 'auto', name: 'Auto' },
      Extra: { id: 'extra', name: 'Extra' }, Hidden: { id: 'hidden', name: 'Hidden' } },
    nodes: {
      global: { name: 'GLOBAL', type: 'Selector' },
      auto: { name: 'Auto', type: 'URLTest', icon: 'https://example.org/auto.svg' },
      extra: { name: 'Extra', type: 'Selector' },
      hidden: { name: 'Hidden', type: 'Selector', hidden: true, icon: 'https://example.org/hidden.svg' },
      first: { name: 'Shared', type: 'VLESS', history: [{ delay: 55 }] },
      second: { name: 'Shared', type: 'Trojan', history: [{ delay: 123 }] }
    },
    members: { GLOBAL: [{ id: 'auto', name: 'Auto' }, { id: 'hidden', name: 'Hidden' }], Auto: [
      { id: 'first', name: 'Shared' }, { id: 'second', name: 'Shared' }
    ] }, actual: { Auto: 'second' }
  }));
  assert.deepEqual(await pending, { group: 'Auto', node: 'Shared', nodeId: 'second', testUrl: '',
    type: 'Trojan', delay: 123, retired: false, groups: ['Auto', 'Extra'] });
  assert.deepEqual(picks.get('Auto'), { id: 'second', name: 'Shared' });
});

test('实际Controller代理组行从按测试地址分开记录的历史里取最新延迟', async () => {
  const harness = await consumerHarness();
  const controller = await controllerConsumer(harness.fixtureUrl);
  const pending = controller.getGroupRows('/fixture');
  await drainConsumers();
  harness.native.requests.shift().reply(200, '{"mode":"rule"}');
  await drainConsumers();
  harness.native.requests.shift().reply(200, JSON.stringify({
    proxies: { GLOBAL: { id: 'global', name: 'GLOBAL' }, Auto: { id: 'auto', name: 'Auto' } },
    nodes: {
      global: { name: 'GLOBAL', type: 'Selector' },
      auto: { name: 'Auto', type: 'URLTest' },
      node: { name: 'Node', type: 'Trojan', history: [], extra: {
        'https://a.example/204': { history: [{ delay: 300, time: '2026-01-02T10:00:00.5+08:00' }] },
        'https://b.example/204': { history: [{ delay: 120, time: '2026-01-02T10:00:01+08:00' }] }
      } }
    },
    members: { GLOBAL: [{ id: 'auto', name: 'Auto' }], Auto: [{ id: 'node', name: 'Node' }] },
    actual: { Auto: 'node' }
  }));
  assert.deepEqual(await pending, [{ name: 'Auto', node: 'Node', nodeId: 'node', testUrl: '', delay: 120 }]);
});

test('首页与代理页沿嵌套组采用同一出口实例和测速地址，共享失败不污染其他身份', async () => {
  const harness = await consumerHarness();
  const controller = await controllerConsumer(harness.fixtureUrl);
  const graph = retiredActualWireGraph();
  const url = graph.nodes.auto.testUrl;
  const outer = 'https://outer.example/204';
  graph.groups = ['Outer', 'Auto'];
  graph.nodes.outer.testUrl = outer;
  graph.actual.Auto = 'new.shared';
  graph.nodes['new.shared'].extra = {
    [outer]: { history: [{ delay: 12 }] },
    [url]: { history: [{ delay: 100 }, { delay: 59 }] }
  };
  const current = await readConsumerGraph(harness, graph);
  const pending = controller.getMainGroup('/fixture', 'https://default.example/204');
  await drainConsumers();
  harness.native.requests.shift().reply(200, '{"mode":"rule"}');
  await drainConsumers();
  harness.native.requests.shift().reply(200, JSON.stringify(graph));
  const home = await pending;
  assert.deepEqual([home.group, home.nodeId, home.testUrl, home.delay], ['Outer', 'new.shared', url, 59]);

  const session = new harness.ProxyTestSession(() => {}, () => {});
  const displayed = () => {
    session.seed(current);
    return buildConsumerViews(current, session).map(group => [group.name, group.delay, group.nodes[0].delay]);
  };
  const { bootId, configRevision } = current;
  harness.client.recordSharedProxyDelay(bootId, configRevision, home.testUrl, home.nodeId, -1);
  for (const key of [
    ['other', configRevision, url, home.nodeId], [bootId, configRevision + 1, url, home.nodeId],
    [bootId, configRevision, outer, home.nodeId], [bootId, configRevision, url, 'old.shared']
  ]) {
    harness.client.recordSharedProxyDelay(...key, 99);
    assert.deepEqual(displayed(), [['Outer', -1, -1], ['Auto', -1, -1]], JSON.stringify(key));
  }
  harness.client.recordSharedProxyDelay(bootId, configRevision, home.testUrl, home.nodeId, 35);
  assert.deepEqual(displayed(), [['Outer', 35, 35], ['Auto', 35, 35]]);
});

function retiredActualWireGraph() {
  const ref = (id, name, provider = '') => ({ id, name, provider, selectable: true });
  const url = 'https://example.org/204';
  return {
    proxies: { GLOBAL: ref('global', 'GLOBAL'), Outer: ref('outer', 'Outer'), Auto: ref('auto', 'Auto') },
    nodes: {
      global: { name: 'GLOBAL', type: 'Selector' },
      outer: { name: 'Outer', type: 'Selector' },
      auto: { name: 'Auto', type: 'URLTest', testUrl: url },
      'old.shared': { name: 'Shared', type: 'Direct', history: [{ delay: 77 }],
        extra: { [url]: { history: [{ delay: 77 }] } } },
      'new.shared': { name: 'Shared', type: 'Trojan' }
    },
    members: {
      GLOBAL: [ref('outer', 'Outer'), ref('auto', 'Auto')],
      Outer: [ref('auto', 'Auto')],
      Auto: [ref('new.shared', 'Shared', 'Remote')]
    },
    actual: { GLOBAL: 'outer', Outer: 'auto', Auto: 'old.shared' },
    retired: { 'old.shared': true }
  };
}

test('URLTest缓存中的退休actual保持摘要和嵌套解析，当前成员与实际出站分离且不重启旧测速', async () => {
  const harness = await consumerHarness();
  const current = await readConsumerGraph(harness, retiredActualWireGraph());
  assert.equal(current.nodes.Auto.now, 'Shared', '旧实例仍被实际采用时不能清空组摘要');
  assert.equal(current.nodes.Auto.nowId, 'old.shared');
  assert.deepEqual(current.nodes.Auto.members, ['new.shared']);
  const leaf = logic.resolveProxyLeaf(current, 'auto', 'https://outer.example/204', 'Outer');
  assert.equal(leaf.resolved, true);
  assert.equal(leaf.reason, '');
  assert.equal(leaf.id, 'old.shared');
  assert.equal(leaf.name, 'Shared');
  assert.equal(leaf.type, 'Direct');
  assert.equal(leaf.retired, true);
  const actual = harness.client.proxyMemberNode(current, 'Auto', 'old.shared');
  assert.equal(actual.retired, true);
  assert.equal(logic.canTestProxy(actual), false);
  const tests = new harness.ProxyTestSession(() => {}, () => {});
  tests.seed(current);
  const views = buildConsumerViews(current, tests);
  const automatic = views.find(group => group.name === 'Auto');
  assert.equal(automatic.now, 'Shared');
  assert.equal(automatic.actualRetired, true);
  assert.deepEqual(automatic.nodes.map(node => node.id), ['new.shared']);
  assert.equal(automatic.nodes[0].selected, false);
  const outer = views.find(group => group.name === 'Outer').nodes[0];
  assert.equal(outer.leafName, 'Shared');
  assert.equal(outer.leafRetired, true);
  assert.equal(outer.unresolved, false);
  assert.equal(outer.delay, 77);
  assert.equal(outer.testable, false);
  const selection = new harness.ProxySelectionSession(() => {}, () => {}, () => {});
  selection.choose('/fixture', current, 'Auto', 'old.shared', true, () => true);
  tests.start('/fixture', current, 'Auto', '', 'old.shared');
  tests.start('/fixture', current, 'Outer', '');
  await drainConsumers();
  assert.equal(harness.native.commands.length, 0);
  assert.equal(harness.native.requests.length, 0);
  tests.start('/fixture', current, 'Auto', '', 'new.shared');
  await drainConsumers();
  assert.equal(harness.native.requests.length, 1);
  assert.equal(new URL(harness.native.requests[0].url).searchParams.get('id'), 'new.shared');
  harness.native.requests[0].reply(200, '{"delay":112}');
  await drainConsumers();
  const refreshed = buildConsumerViews(current, tests);
  assert.equal(refreshed.find(group => group.name === 'Auto').nodes[0].delay, 112);
  assert.equal(refreshed.find(group => group.name === 'Outer').nodes[0].delay, 77);
  tests.cancel();
});

test('实际Controller摘要沿URLTest退休actual取旧实例，明确retired且不误取新同名历史', async () => {
  const harness = await consumerHarness();
  const controller = await controllerConsumer(harness.fixtureUrl);
  let picks;
  const pending = controller.getMainGroup('/fixture', '', value => { picks = value; });
  await drainConsumers();
  const mode = harness.native.requests.shift();
  assert.equal(new URL(mode.url).pathname, '/configs');
  mode.reply(200, '{"mode":"rule"}');
  await drainConsumers();
  const graph = harness.native.requests.shift();
  assert.equal(new URL(graph.url).pathname, '/arkclash/proxies');
  graph.reply(200, JSON.stringify(retiredActualWireGraph()));
  await drainConsumers();
  assert.equal(picks.has('Auto'), false, '退休的同名实例不能证明出口仍可复用');
  const summary = await pending;
  assert.equal(summary.group, 'Outer');
  assert.equal(summary.node, 'Shared');
  assert.equal(summary.delay, 77);
  assert.equal(summary.retired, true);
});

async function warmBrowserHarness() {
  const harness = await consumerHarness();
  const socketUrl = await sourceModule('../../entry/src/main/ets/shared/ControllerSocket.ets',
    `import { webSocket, CONTROLLER_ADDRESS, readRuntime } from ${JSON.stringify(harness.fixtureUrl)};\n`);
  const eventsUrl = await sourceModule('../../entry/src/main/ets/client/ProfileCommands.ets',
    `import { ControllerSocket } from ${JSON.stringify(socketUrl)};\n`);
  const loginUrl = await sourceModule('../../entry/src/main/ets/client/LocalProxyCore.ets',
    `import { call, http } from ${JSON.stringify(harness.fixtureUrl)};\n` +
    `const url = { URL: { parseURL: input => new URL(input) } };\n`);
  const browserUrl = await sourceModule('../../entry/src/main/ets/features/proxies/Proxies.ets',
    `import { requestTailscaleLogin } from ${JSON.stringify(loginUrl)};\n` +
    `import { ProfileEvents } from ${JSON.stringify(eventsUrl)};\n` +
    `import { KeyedListSource } from ${JSON.stringify(listUrl)};\n` +
    `import { ProxyAppearance } from ${JSON.stringify(harness.appearanceUrl)};\n` +
    `import { ProxySelectionSession } from ${JSON.stringify(harness.selectionUrl)};\n` +
    `import { ProxySpeedSession } from ${JSON.stringify(harness.speedSessionUrl)};\n` +
    `import { ProxyTestSession } from ${JSON.stringify(harness.probesUrl)};\n` +
    `import { proxyColumnCount, proxyGroupNames, validProxyView } from ${JSON.stringify(logicUrl)};\n` +
    `import { applyProxyDelayViews, applyProxyPickedViews, buildProxyViews, proxyPickKey, syncProxyGroupRows } from ${JSON.stringify(viewUrl)};\n` +
    `const PROXY_TEST_URL = ${JSON.stringify(client.PROXY_TEST_URL)};\n` +
    `let current; let readError = null; export function setSnapshot(next) { current = next; } export function setReadError(err) { readError = err; }\n` +
    `export let attempts = 0; export let reads = 0;\n` +
    `export const connection = { coreReady: true, coreStarting: false, connected: false, busy: false,
      offlineWritable: false, bootId: 'warm', configRevision: 7, mode: 'rule',
      async ensureReady(_context, automatic) {
        assertExplicit(automatic); attempts++;
        if (attempts === 1) throw new Error('authorization_denied');
        this.coreReady = true;
      } };\n` +
    `function assertExplicit(automatic) { if (automatic !== false) throw new Error('not_explicit'); }\n` +
    `async function readOnlineProxies() { reads++; if (readError) throw readError; return current; }\n` +
    `async function readOfflineProxies() { return { ...current, online: false }; }\n`);
  const module = await import(browserUrl);
  const current = snapshot();
  current.online = true;
  current.offlineWritable = false;
  current.bootId = 'warm';
  current.configRevision = 7;
  module.setSnapshot(current);
  const browser = new module.ProxyBrowser();
  const input = {
    context: { filesDir: '/fixture' }, profile: 'one', summary: undefined, ready: true,
    visible: true, online: true, offlineWritable: false, bootId: 'warm', configRevision: 7, mode: 'rule',
    picker: false, initialGroup: 'Main'
  };
  return { harness, module, current, browser, input, eventSockets: harness.native.eventSockets };
}

test('分组按顺序平分两栏，宽度跨过 250 的倍数只重排行，切换、搜索不丢展开状态或重新订阅', async t => {
  const { module, browser, input, eventSockets } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  browser.configure(input);
  await browser.refresh();
  const { reads } = module;
  const main = browser.groups.find(group => group.name === 'Main');
  const balance = browser.groups.find(group => group.name === 'Balance');
  if (!main.expanded) browser.toggleGroup(main.name);
  if (!balance.expanded) browser.toggleGroup(balance.name);
  const node = main.rowItems[1].nodes[0];
  let anchor;
  browser.resize(501, true, () => {
    anchor = new proxyMetrics.ProxyScrollAnchor(main, proxyMetrics.proxyRowExtent(main.rowItems[0], main.cardType, 1) + 5, 1);
  });
  assert.deepEqual(browser.primary.values().map(group => group.name), ['Main', 'Auto', 'Fallback']);
  assert.deepEqual(browser.secondary.values().map(group => group.name), ['Balance', 'Chain']);
  assert.equal(browser.secondary.getData(0), balance);
  assert.equal(main.rowItems[0].columns, 3);
  assert.equal(main.rowItems[0].nodes[2], node);
  assert.equal(anchor.offsetIn(main, 1), 5);
  browser.resize(500, true, () => {});
  assert.equal(main.rowItems[0].columns, 2);
  assert.equal(anchor.offsetIn(main, 1), proxyMetrics.proxyRowExtent(main.rowItems[0], main.cardType, 1) + 5);
  browser.toggleGroup(balance.name);
  assert.equal(balance.expanded, false);
  assert.equal(main.expanded, true);
  browser.setQuery('beta');
  assert.deepEqual(browser.primary.values().map(group => group.name), ['Main']);
  assert.deepEqual(browser.secondary.values().map(group => group.name), ['Auto']);
  assert.equal(browser.secondary.getData(0).expanded, true);
  browser.toggleGroup('Main');
  browser.setQuery('');
  assert.equal(browser.primary.getData(0).expanded, true);
  assert.equal(browser.secondary.getData(0).expanded, false);
  browser.resize(752, false, () => {});
  assert.equal(browser.primary.getData(0), main);
  assert.equal(browser.primary.getData(3).name, 'Balance');
  assert.equal(browser.secondary.totalCount(), 0);
  assert.equal(main.rowItems[0].columns, 4);
  assert.equal(module.reads, reads);
  assert.equal(eventSockets.length, 1);
  assert.equal(eventSockets[0].closed, false);
});

test('宽松布局变宽后节点行仍按地区分段，地区末尾留空且标题只占一行', () => {
  const group = new view.ProxyGroupView('one', 'Main');
  group.expanded = true;
  group.nodes = ['US 01', 'US 02', 'US 03', 'HK 01'].map(name => new view.ProxyNodeView(name, name, name));
  const style = { ...logic.defaultProxyStyle(), layout: 'loose' };
  view.syncProxyGroupRows(group, logic.proxyColumnCount(660, style.layout), style, false);
  assert.deepEqual(group.rowItems.map(row => [row.entry, row.heading, row.nodes.length, row.blanks.length]),
    [[true, 'US', 2, 0], [true, '', 1, 1], [true, 'HK', 1, 1]]);
  assert.deepEqual(group.rowItems.map(row => proxyMetrics.proxyRowExtent(row, 'standard', 1)), [102, 68, 104]);
});

test('预热未连接的节点页与picker支持选择和测速，连断不清结果，拒绝后缓存页可显式重试', async () => {
  const { harness, module, current, browser, input } = await warmBrowserHarness();
  browser.configure(input);
  await browser.refresh();
  const selected = current.nodes.Main.now;
  browser.test('Main', 'beta HK');
  await drainConsumers();
  assert.equal(new URL(harness.native.requests[0].url).searchParams.get('id'), 'beta HK');
  const pending = harness.native.requests[0];
  module.connection.connected = true;
  module.connection.busy = true;
  browser.configure({ ...input });
  await browser.refresh();
  assert.equal(browser.tests.activeBatches.size, 1);
  pending.reply(200, '{"delay":42}');
  await drainConsumers();
  assert.equal([...browser.tests.latest.values()][0], 42);
  module.connection.connected = false;
  browser.configure({ ...input, picker: true });
  await browser.refresh();
  assert.equal([...browser.tests.latest.values()][0], 42);
  browser.test('Main');
  await drainConsumers();
  assert.deepEqual(harness.native.requests.slice(1).map(request =>
    new URL(request.url).searchParams.get('id')).sort(), ['Alpha US', 'Gamma JP', 'beta HK'].sort());
  assert.equal(current.nodes.Main.now, selected);
  assert.equal(harness.native.commands.length, 0, '测速不得修改出口');
  browser.choose('Main', 'beta HK');
  await drainConsumers();
  const command = harness.native.commands.shift();
  assert.equal(command.path, '/arkclash/selection');
  assert.equal(JSON.parse(command.body).nodeId, 'beta HK');
  command.resolve(JSON.stringify({
    changed: true, selected: 'beta HK', selectedId: 'beta HK', pinned: '', cleanupFailed: false
  }));
  await drainConsumers();
  assert.equal(current.nodes.Main.now, 'beta HK');
  module.setSnapshot({ ...current, configRevision: 8 });
  await browser.refresh();
  assert.equal(browser.tests.latest.size, 0);
  assert.equal(browser.tests.activeBatches.size, 0);
  module.connection.coreReady = false;
  browser.configure({ ...input, online: false });
  await browser.refresh();
  assert.ok(browser.groups.length > 0, '拒绝后保留缓存节点');
  await browser.startCore();
  assert.equal(module.attempts, 1);
  assert.equal(browser.notice, 'notReady');
  module.connection.coreStarting = true;
  await browser.startCore();
  assert.equal(module.attempts, 1);
  module.connection.coreStarting = false;
  await browser.startCore();
  assert.equal(module.attempts, 2);
  assert.equal(browser.online, true);
  browser.suspend();
});

test('Tailscale 登录按组内实例身份打开授权链接，切换配置或离开页面时丢弃旧响应', async () => {
  const { harness, module, current, browser, input } = await warmBrowserHarness();
  const opened = [];
  input.context.openLink = async address => { opened.push(address); };
  const member = { ...current.nodes['Alpha US'], type: 'Tailscale', selectable: false };
  current.memberNodes.Main = {
    a: { ...member, id: 'a', provider: 'first' }, b: { ...member, id: 'b', provider: 'second' }
  };
  current.nodes.Main.members = ['a', 'b'];
  browser.configure(input);
  await browser.refresh();
  const target = { bootId: 'warm', configRevision: 7, id: 'b', group: 'Main' };
  const address = 'https://login.example.test/a/fixture';
  function request() {
    const reply = browser.loginTailscale('Main', 'b');
    const command = harness.native.commands.shift();
    assert.equal(command.method, 'POST');
    assert.equal(command.path, '/arkclash/proxies/tailscale-login');
    assert.deepEqual(JSON.parse(command.body), target);
    return { reply, command };
  }
  async function answer(fields) {
    const { reply, command } = request();
    command.resolve(JSON.stringify({ ...target, ...fields }));
    await reply;
  }
  const first = request();
  await browser.loginTailscale('Main', 'b');
  assert.equal(harness.native.commands.length, 0);
  first.command.resolve(JSON.stringify({ ...target, state: 'authorize', authUrl: address }));
  await first.reply;
  await answer({ state: 'authorize', authUrl: 'http://headscale.example.test/register/fixture' });
  assert.deepEqual(opened, [address, 'http://headscale.example.test/register/fixture']);
  for (const state of ['running', 'key-configured', 'needs-approval', 'pending']) {
    await answer({ state, authUrl: address });
    assert.equal(browser.notice, 'tailscale-' + state);
  }
  for (const authUrl of ['file:///tmp/test', 'javascript:test()', 'https://name@host.test/x',
    'https://@host.test/', 'https:////host.test/', 'https://first.test\\@second.test/', 'https://host.test/\n']) {
    await answer({ state: 'authorize', authUrl });
    assert.equal(browser.notice, 'tailscale-failed');
  }
  for (const changed of [{ id: 'a' }, { bootId: 'other' }, { configRevision: 8 }]) {
    await answer({ state: 'authorize', authUrl: address, ...changed });
    assert.equal(browser.notice, 'tailscale-stale');
  }
  const switched = request();
  module.connection.configRevision++;
  switched.command.resolve(JSON.stringify({ ...target, state: 'authorize', authUrl: address }));
  await switched.reply;
  module.connection.configRevision--;
  const hidden = request();
  browser.suspend();
  browser.configure({ ...input, visible: true });
  await browser.refresh();
  hidden.command.resolve(JSON.stringify({ ...target, state: 'authorize', authUrl: address }));
  await hidden.reply;
  assert.equal(opened.length, 2);
  assert.equal(harness.native.commands.length, 0);
  browser.suspend();
});

test('代理节点保存到本地节点库按实例身份提取、校验并处理同名冲突', async () => {
  const dir = await fsp.mkdtemp(path.join(os.tmpdir(), 'arkclash-save-proxy-'));
  try {
    await fsp.mkdir(path.join(dir, 'profiles'), { recursive: true });
    const schemaUrl = await sourceModule('../../entry/src/main/ets/shared/profiles/LocalProxySchema.ets');
    const localProxiesUrl = await sourceModule('../../entry/src/main/ets/shared/profiles/LocalProxies.ets',
      `const util = { TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } } };\n` +
      `import { newId, validProfileId } from ${JSON.stringify(storeUrl)};\n` +
      `import { copyProxyKey, PROXY_TYPES, proxyMap, proxyText, proxyValue, REQUIRED_PROXY_KEYS, withProxyValue } from ${JSON.stringify(schemaUrl)};\n`);
    const localProxyStoreUrl = await sourceModule('../../entry/src/main/ets/shared/profiles/LocalProxyStore.ets',
      `const taskpool = { async execute(fn, ...args) { return fn(...args); } };\n` +
      `import { newId, profilesDir, readOptionalText, withProfileStorage, writeProfileText } from ${JSON.stringify(storeUrl)};\n` +
      `import { applyProxyLinkPlan, decodeProxyStore, emptyLocalProxies, encodeProxyStore, localProxyProblem, newLocalProxy, planProxyLinks } from ${JSON.stringify(localProxiesUrl)};\n` +
      `import { proxyText, withProxyValue } from ${JSON.stringify(schemaUrl)};\n`);
    const definitionsById = new Map([
      ['boot.1.a', {
        bootId: 'boot', configRevision: 1, id: 'boot.1.a', name: 'HK-01', provider: 'prov-a',
        definition: {
          name: 'HK-01', type: 'vless', server: 'a.example.test', port: 443,
          uuid: '11111111-1111-1111-1111-111111111111', tls: true, network: 'grpc',
          'grpc-opts': { 'grpc-service-name': 'svc-a' }
        }
      }],
      ['boot.1.b', {
        bootId: 'boot', configRevision: 1, id: 'boot.1.b', name: 'HK-01', provider: 'prov-b',
        definition: {
          name: 'HK-01', type: 'trojan', server: 'b.example.test', port: 8443,
          password: 'pass-b', network: 'ws', 'ws-opts': { path: '/ws-b', headers: { Host: 'b.cdn.test' } }
        }
      }]
    ]);
    let rejectNext = false;
    const fetchedIds = [];
    const bridgeKey = Symbol('saveProxyCoreBridge');
    globalThis[bridgeKey] = {
      async fetchRuntimeProxyDefinition(_dir, bootId, configRevision, id, _group) {
        fetchedIds.push(id);
        const entry = definitionsById.get(id);
        if (!entry || entry.bootId !== bootId || entry.configRevision !== configRevision) {
          throw new Error('proxy_not_found');
        }
        return structuredClone(entry);
      },
      async validateProxyDefinitions(_ctx, defs) {
        return defs.map(() => rejectNext ? 'local_proxy_rejected' : '');
      }
    };
    const saveUrl = await sourceModule('../../entry/src/main/ets/features/proxies/ProxySaveToLibrary.ets',
      `const bridge = globalThis[Object.getOwnPropertySymbols(globalThis).find(k => k.description === 'saveProxyCoreBridge')];\n` +
      `const { fetchRuntimeProxyDefinition, validateProxyDefinitions } = bridge;\n` +
      `import { checkProxyName, localProxyName, localProxyProblem } from ${JSON.stringify(localProxiesUrl)};\n` +
      `import { proxyText, withProxyValue } from ${JSON.stringify(schemaUrl)};\n` +
      `import { readLocalProxies, saveLocalProxy } from ${JSON.stringify(localProxyStoreUrl)};\n`);
    const saveMod = await import(saveUrl);
    const localProxyStore = await import(localProxyStoreUrl);

    assert.equal(saveMod.isExportableProxyNode({ online: true, nested: false, leafRetired: false, type: 'Vless' }), true);
    assert.equal(saveMod.isExportableProxyNode({ online: true, nested: true, leafRetired: false, type: 'Selector' }), false);
    assert.equal(saveMod.isExportableProxyNode({ online: true, nested: false, leafRetired: false, type: 'Direct' }), false);
    assert.equal(saveMod.isExportableProxyNode({ online: false, nested: false, leafRetired: false, type: 'Vless' }), false);

    const context = { filesDir: dir };
    // 1. 校验失败时不写入本地节点库。
    rejectNext = true;
    await assert.rejects(() => saveMod.prepareSaveRuntimeProxy(context, 'boot', 1, 'boot.1.a', 'Proxy'),
      /local_proxy_rejected/);
    assert.equal((await localProxyStore.readLocalProxies(dir)).proxies.length, 0);
    rejectNext = false;

    // 2. 首次保存 prov-a 的 HK-01 成功入库并完整保留 grpc-opts。
    const first = await saveMod.prepareSaveRuntimeProxy(context, 'boot', 1, 'boot.1.a', 'Proxy');
    assert.equal(first.status, 'saved');
    assert.equal(first.savedName, 'HK-01');
    let stored = await localProxyStore.readLocalProxies(dir);
    assert.equal(stored.proxies.length, 1);
    assert.equal(stored.proxies[0].definition.server, 'a.example.test');
    assert.equal(stored.proxies[0].definition['grpc-opts']['grpc-service-name'], 'svc-a');

    // 3. 保存 prov-b 同名 HK-01：按实例 ID 取到 b 的定义，并触发同名冲突提示。
    const second = await saveMod.prepareSaveRuntimeProxy(context, 'boot', 1, 'boot.1.b', 'Proxy');
    assert.equal(second.status, 'conflict');
    assert.equal(second.conflict.existingName, 'HK-01');
    assert.equal(second.conflict.suggestedName, 'HK-01 (2)');
    assert.equal(second.conflict.definition.server, 'b.example.test');
    assert.equal(second.conflict.definition['ws-opts'].path, '/ws-b');

    // 4. 选择重命名保存 -> 两条并存且各自传输参数完整。
    const renamed = await saveMod.resolveSaveProxyConflict(context, second.conflict, 'rename');
    assert.equal(renamed, 'HK-01 (2)');
    stored = await localProxyStore.readLocalProxies(dir);
    assert.equal(stored.proxies.length, 2);
    assert.equal(stored.proxies[0].definition.name, 'HK-01');
    assert.equal(stored.proxies[0].definition.server, 'a.example.test');
    assert.equal(stored.proxies[1].definition.name, 'HK-01 (2)');
    assert.equal(stored.proxies[1].definition.server, 'b.example.test');
    assert.equal(stored.proxies[1].definition['ws-opts'].path, '/ws-b');

    // 5. 选择覆盖保存 -> 覆盖原 HK-01 为 prov-b 的定义。
    const overwritten = await saveMod.resolveSaveProxyConflict(context, second.conflict, 'overwrite');
    assert.equal(overwritten, 'HK-01');
    stored = await localProxyStore.readLocalProxies(dir);
    assert.equal(stored.proxies.length, 2);
    assert.equal(stored.proxies[0].definition.name, 'HK-01');
    assert.equal(stored.proxies[0].definition.server, 'b.example.test');
    assert.deepEqual(fetchedIds, ['boot.1.a', 'boot.1.a', 'boot.1.b']);
  } finally {
    await fsp.rm(dir, { recursive: true, force: true });
  }
});

test('全局测速地址作为无自定义 url 代理组的默认测速地址，代理组自带 url 仍优先', async () => {
  const customUrl = 'https://cp.cloudflare.com/generate_204';
  assert.equal(logic.proxyTestUrl('', customUrl), customUrl);
  assert.equal(logic.proxyTestUrl('https://group.example/204', customUrl), 'https://group.example/204');
  assert.equal(logic.proxyTestUrl('', 'not-a-url'), client.PROXY_TEST_URL);
  const state = snapshot();
  state.online = true;
  state.bootId = 'boot-test-url';
  state.configRevision = 3;
  const mainLeaf = logic.resolveProxyLeaf(state, 'Alpha US', state.nodes.Main.url, 'Main', customUrl);
  assert.equal(mainLeaf.url, customUrl);
  const autoLeaf = logic.resolveProxyLeaf(state, 'Alpha US', state.nodes.Auto.url, 'Auto', customUrl);
  assert.equal(autoLeaf.url, 'https://example.org/204');
  const harness = await consumerHarness();
  const tests = new harness.ProxyTestSession(() => {}, () => {});
  tests.start('/fixture', state, 'Main', '', 'Alpha US', customUrl);
  await drainConsumers();
  assert.equal(harness.native.requests.length, 1);
  assert.equal(new URL(harness.native.requests[0].url).searchParams.get('url'), customUrl);
  harness.native.requests[0].reply(200, '{"delay":55}');
  await drainConsumers();
  const views = view.buildProxyViews({
    snapshot: state, style: logic.defaultProxyStyle(), view: { expanded: ['Main'], currentGroup: 'Main' },
    query: '', columns: 2, latest: tests.latest, completedForGroup: name => tests.completedFor(name),
    phases: tests.phases, pending: new Map(), testingGroups: tests.testingGroups, previous: [], picker: false,
    defaultTestUrl: customUrl
  });
  const alpha = views.find(group => group.name === 'Main').nodes.find(node => node.id === 'Alpha US');
  assert.equal(alpha.delay, 55);
  tests.cancel();
});

test('代理集合 providers 事件仅对当前配置自动刷新节点列表', async t => {
  const { module, current, browser, input, eventSockets } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  browser.configure(input);
  await drainConsumers();
  const initialReads = module.reads;
  const [socket] = eventSockets;
  socket.sendFrame('not-json');
  socket.sendFrame({ type: 'providers', profile: 'other' });
  await drainConsumers();
  assert.equal(module.reads, initialReads);

  // 当前配置的 providers 事件刷新出新拉取到的节点。
  const updated = client.offlineProxySnapshot('one', {
    revision: 'fixture.2',
    proxies: 5,
    nodes: [
      { name: 'Alpha US', type: 'VLESS' }, { name: 'beta HK', type: 'VMess' },
      { name: 'Gamma JP', type: 'Trojan' }, { name: 'Delta SG', type: 'Shadowsocks' },
      { name: 'REJECT', type: 'Reject' }
    ],
    groups: [
      { name: 'Main', type: 'select', members: ['Alpha US', 'beta HK', 'Gamma JP', 'Delta SG', 'REJECT'], dynamic: false }
    ]
  }, { Main: 'Alpha US' }, 'rule', true);
  updated.online = true;
  updated.offlineWritable = false;
  updated.bootId = 'warm';
  updated.configRevision = 7;
  updated.revision = (current.revision ?? 1) + 1;
  const stale = Promise.withResolvers();
  module.setSnapshot(stale.promise);
  socket.sendFrame({ type: 'providers', profile: 'one' });
  await drainConsumers();
  assert.equal(module.reads, initialReads + 1);
  module.setSnapshot(updated);
  socket.sendFrame({ type: 'providers', profile: 'one' });
  await drainConsumers();
  const visible = () => browser.groups.flatMap(group => group.nodes.map(node => node.id));
  assert.ok(visible().includes('Delta SG'));
  stale.resolve(current);
  await drainConsumers();
  assert.ok(visible().includes('Delta SG'), '迟到的旧集合不得覆盖新增节点');
  browser.configure({ ...input, visible: false });
  socket.sendFrame({ type: 'providers', profile: 'one' });
  await drainConsumers();
  assert.equal(socket.closed, true);
  assert.equal(module.reads, initialReads + 2);
});

test('切回已缓存代理页签延后后台刷新，未变样式不触发重建通知', async t => {
  const { harness, module, current, browser, input } = await warmBrowserHarness();
  t.mock.timers.enable({ apis: ['setTimeout'] });
  t.after(() => browser.suspend());
  browser.configure(input);
  await drainConsumers();
  const initialReads = module.reads;
  const loadedStyle = browser.appearance.style;

  // 切走再切回且上下文未变：先复用缓存视图，不同步在转场首帧拉起刷新。
  browser.configure({ ...input, visible: false });
  browser.configure({ ...input, visible: true });
  await drainConsumers();
  assert.equal(module.reads, initialReads);

  // 未等延迟到期就离开页签时取消待执行的刷新。
  browser.configure({ ...input, visible: false });
  t.mock.timers.tick(320);
  await drainConsumers();
  assert.equal(module.reads, initialReads);

  // 再次切回并等待延迟到期后自动补刷，且样式未变时保留原对象引用。
  browser.configure({ ...input, visible: true });
  t.mock.timers.tick(320);
  await drainConsumers();
  assert.equal(module.reads, initialReads + 1);
  assert.equal(browser.appearance.style, loadedStyle);

  // 另一页面（如首页节点抽屉或首屏测速）更新同一节点延迟后，切回代理页首帧即同步新延迟（含超时），不再固守旧缓存。
  browser.configure({ ...input, visible: false });
  const drawerTests = new harness.ProxyTestSession(() => {}, () => {});
  drawerTests.start('/fixture', current, 'Main', '', 'beta HK');
  await drainConsumers();
  const drawerReq = harness.native.requests.pop();
  drawerReq.reply(200, '{"delay":188}');
  await drainConsumers();
  drawerTests.cancel();
  browser.configure({ ...input, visible: true });
  await drainConsumers();
  assert.equal(browser.groups.find(group => group.name === 'Main').nodes.find(node => node.id === 'beta HK').delay, 188);
  assert.equal(harness.client.getSharedProxyDelay('warm', 7, client.PROXY_TEST_URL, 'beta HK'), 188);
});

test('台湾地区旗在展示文本中替换为中国国旗，保留地区码、长度与相邻旗帜边界', async () => {
  const region = await import(regionUrl);
  const raw = '🇹🇼 节点-01🇹🇼|直连';
  const shown = region.displayNodeText(raw);
  assert.equal(shown, '🇨🇳 节点-01🇨🇳|直连');
  assert.equal(shown.length, raw.length);
  assert.equal(region.nodeRegionCode(raw), 'TW');
  assert.equal(region.displayNodeText('🇦🇹🇼🇸 跨边界不误替'), '🇦🇹🇼🇸 跨边界不误替');
  assert.equal(region.displayNodeText('🇯🇵 东京'), '🇯🇵 东京');
});

test('节点倍率解析兼容多位置、多括号、中文倍率与分隔写法且避免编号误判', async () => {
  const region = await import(regionUrl);
  const cases = [
    ['【1.5x】中转|节点A', '中转|节点A', '1.5x', 1.5],
    ['【1x】 示例-01', '示例-01', '1x', 1],
    ['🇨🇦 节点01 - 普通 【倍率0.5】', '🇨🇦 节点01 - 普通', '0.5x', 0.5],
    ['🇩🇪 节点02 - 华北中转 【倍率2.0】 解锁', '🇩🇪 节点02 - 华北中转 解锁', '2x', 2],
    ['🇸🇬 节点03 - 直连 【倍率1.0】 100M', '🇸🇬 节点03 - 直连 100M', '1x', 1],
    ['🇭🇰 示例01 [1.5x]', '🇭🇰 示例01', '1.5x', 1.5],
    ['🇺🇸 示例02 (0.25X)', '🇺🇸 示例02', '0.25x', 0.25],
    ['🇯🇵 示例03 「2倍」', '🇯🇵 示例03', '2x', 2],
    ['🇸🇬 示例04 『×0.5』', '🇸🇬 示例04', '0.5x', 0.5],
    ['🇭🇰 示例05 【0x】', '🇭🇰 示例05', '0x', 0],
    ['🇭🇰 示例06 【0.5倍流量】', '🇭🇰 示例06', '0.5x', 0.5],
    ['🇭🇰 示例07 【流量倍率:1.5】', '🇭🇰 示例07', '1.5x', 1.5],
    ['🇭🇰 示例08 [rate:0.5]', '🇭🇰 示例08', '0.5x', 0.5],
    ['🇭🇰 【1.5x】 | 示例09', '🇭🇰 示例09', '1.5x', 1.5],
    ['1.5x | 🇭🇰 示例10', '🇭🇰 示例10', '1.5x', 1.5],
    ['🇭🇰 示例11 [IPLC | 2x]', '🇭🇰 示例11 [IPLC]', '2x', 2],
    ['🇭🇰 示例12 [2x | IPLC]', '🇭🇰 示例12 [IPLC]', '2x', 2],
    ['🇭🇰 示例13 (流媒体 0.5x)', '🇭🇰 示例13 (流媒体)', '0.5x', 0.5],
    ['🇭🇰 示例14 【中转 | 倍率: 1.5 | 原生】', '🇭🇰 示例14 【中转 | 原生】', '1.5x', 1.5],
    ['🇭🇰 示例15 | 2x | IPLC', '🇭🇰 示例15 | IPLC', '2x', 2],
    ['🇭🇰 示例16 | 1.5x', '🇭🇰 示例16', '1.5x', 1.5],
    ['🇺🇸 示例17 - 0.5倍', '🇺🇸 示例17', '0.5x', 0.5],
    ['🇯🇵 示例18 ×3', '🇯🇵 示例18', '3x', 3],
    ['🇯🇵 示例18 × 2', '🇯🇵 示例18', '2x', 2],
    ['🇸🇬 示例19 x0.5', '🇸🇬 示例19', '0.5x', 0.5],
    ['🇸🇬 示例19 x 0.5', '🇸🇬 示例19', '0.5x', 0.5],
    ['🇸🇬 示例20 x2', '🇸🇬 示例20', '2x', 2],
    ['🇭🇰 节点1.5x', '🇭🇰 节点', '1.5x', 1.5],
    ['🇭🇰 示例21 倍率:0.5', '🇭🇰 示例21', '0.5x', 0.5],
    ['🇭🇰 示例21 倍率0.5', '🇭🇰 示例21', '0.5x', 0.5],
    ['🇭🇰 示例21 倍率 2.0', '🇭🇰 示例21', '2x', 2],
    ['🇭🇰 示例22 2.0倍率', '🇭🇰 示例22', '2x', 2],
    ['【专线】示例23 【2x】', '【专线】示例23', '2x', 2],
    ['【IPLC】示例24', '示例24', 'IPLC', -1],
    ['【剩余流量：381 GB】', '【剩余流量：381 GB】', '', -1]
  ];
  for (const [raw, expectedName, expectedTag, expectedRate] of cases) {
    const parts = region.splitNodeTag(raw);
    assert.equal(parts.name, expectedName, `name mismatch for ${raw}`);
    assert.equal(parts.tag, expectedTag, `tag mismatch for ${raw}`);
    assert.equal(parts.multiplier, expectedRate, `multiplier mismatch for ${raw}`);
  }

  const unchanged = [
    '🇭🇰 节点-X1',
    '🇺🇸 节点-X02',
    '🇯🇵 节点 x86',
    '🇸🇬 节点 x64',
    '🇩🇪 节点 x264',
    '🇭🇰 节点 0x1F',
    '🇺🇸 节点 4x4',
    '🇯🇵 节点 2倍速',
    '🇭🇰 节点 HY2-01',
    '🇺🇸 节点 v2ray-01',
    '🇸🇬 节点 100M',
    '🇩🇪 节点 VIP2',
    '🇺🇸 节点 hk-x2',
    '🇺🇸 节点 100x'
  ];
  for (const raw of unchanged) {
    const parts = region.splitNodeTag(raw);
    assert.equal(parts.name, raw, `false positive strip for ${raw}`);
    assert.equal(parts.tag, '', `false positive tag for ${raw}`);
    assert.equal(parts.multiplier, -1, `false positive multiplier for ${raw}`);
  }
});

test('代理组链路拆解与搜索高亮下标在前缀、中间、末尾去标签后保持对齐', async () => {
  const region = await import(regionUrl);
  const chainedPrefix = region.splitChainTag('🇺🇸 自动组 → 【1.5x】 示例线路');
  assert.equal(chainedPrefix.name, '🇺🇸 自动组 → 示例线路');
  assert.equal(chainedPrefix.tag, '1.5x');
  assert.equal(chainedPrefix.multiplier, 1.5);

  const chainedMiddle = region.splitChainTag('默认组 → 🇨🇦 节点01 【倍率0.5】 100M');
  assert.equal(chainedMiddle.name, '默认组 → 🇨🇦 节点01 100M');
  assert.equal(chainedMiddle.tag, '0.5x');
  assert.equal(chainedMiddle.multiplier, 0.5);

  const chainedDirect = region.splitChainTag('默认组 → DIRECT');
  assert.equal(chainedDirect.name, '默认组 → DIRECT');
  assert.equal(chainedDirect.tag, '');

  const rawMid = '🇩🇪 节点01 - 普通 【倍率0.5】 100M';
  const midParts = region.splitNodeTag(rawMid);
  assert.equal(midParts.name, '🇩🇪 节点01 - 普通 100M');
  const beforeHit = region.mapNodeHitRange(midParts, rawMid.indexOf('普通'), 2);
  assert.equal(midParts.name.slice(beforeHit.start, beforeHit.start + beforeHit.length), '普通');
  const afterHit = region.mapNodeHitRange(midParts, rawMid.indexOf('100M'), 4);
  assert.equal(midParts.name.slice(afterHit.start, afterHit.start + afterHit.length), '100M');
  const insideHit = region.mapNodeHitRange(midParts, rawMid.indexOf('倍率0.5'), 5);
  assert.equal(insideHit.start, -1);
  const straddleHit = region.mapNodeHitRange(midParts, rawMid.indexOf('普通 【倍率'), 6);
  assert.equal(midParts.name.slice(straddleHit.start, straddleHit.start + straddleHit.length), '普通 ');

  const rawPre = '【1.5x】 中转|节点A';
  const preParts = region.splitNodeTag(rawPre);
  const preHit = region.mapNodeHitRange(preParts, rawPre.indexOf('节点A'), 3);
  assert.equal(preParts.name.slice(preHit.start, preHit.start + preHit.length), '节点A');
});

test('多跳链路只摘出口倍率，跨标签的每种搜索区间都保留原命中文字', async () => {
  const { splitChainTag, mapNodeHitRange } = await import(regionUrl);
  const prefix = '入口[5x] → 中转[3x] → ';
  const leaf = '𠮷野A东京';
  for (const [tag, rate] of [['【倍率0】', 0], ['〔0.125倍流量〕', 0.125], ['[rate:50]', 50], ['(×2)', 2]]) {
    for (const index of [0, 3, leaf.length]) {
      const before = prefix + leaf.slice(0, index);
      const raw = before + tag + leaf.slice(index);
      const parts = splitChainTag(raw);
      assert.deepEqual([parts.name, parts.tag, parts.multiplier], [prefix + leaf, `${rate}x`, rate], raw);
      // 以原字符是否存留为准，枚举跨过标签两端的命中，避免按 code point 而不是 UTF-16 偏移移位。
      const offsets = [0];
      for (const char of raw.slice(prefix.length)) offsets.push(offsets.at(-1) + char.length);
      for (const start of offsets) {
        for (const end of offsets) {
          if (end <= start) continue;
          const hit = mapNodeHitRange(parts, prefix.length + start, end - start);
          const expected = Array.from({ length: end - start }, (_, i) => start + i)
            .filter(i => i < index || i >= index + tag.length).map(i => raw[prefix.length + i]).join('');
          const shown = parts.name.slice(hit.start, hit.start + hit.length);
          assert.equal(shown, expected, `${raw} [${start},${end})`);
          if (!expected) assert.deepEqual(hit, { start: -1, length: 0 });
        }
      }
    }
  }
});

test('完整地区名优先于相同前缀的城市或国家，旗帜仍高于关键词', async () => {
  const { nodeRegionCode } = await import(regionUrl);
  for (const [name, code] of [
    ['罗马尼亚', 'RO'], ['羅馬尼亞', 'RO'], ['Romania', 'RO'], ['罗马', 'IT'], ['羅馬', 'IT'],
    ['印度尼西亚', 'ID'], ['印度尼西亞', 'ID'], ['印度', 'IN'], ['North Korea', 'KP'], ['Korea', 'KR']
  ]) {
    for (const label of [name, `${name} 01`, `线路 [${name}] 2x`]) {
      assert.equal(nodeRegionCode(label), code, label);
      assert.equal(nodeRegionCode(`\u{1F1EF}\u{1F1F5} ${label}`), 'JP', label);
    }
  }
});

test('无国旗节点按多语言地区词与标准地区码识别，不误判中转词与协议缩写', async () => {
  const region = await import(regionUrl);
  assert.equal(region.nodeRegionCode('🇯🇵 港转日本'), 'JP');
  assert.equal(region.nodeRegionCode('香港 01 | 2x'), 'HK');
  assert.equal(region.nodeRegionCode('台灣 台北 01'), 'TW');
  assert.equal(region.nodeRegionCode('东京 专线 02'), 'JP');
  assert.equal(region.nodeRegionCode('新加坡 01 - 华南中转'), 'SG');
  assert.equal(region.nodeRegionCode('德国02 - 华北中转 【倍率2.0】'), 'DE');
  assert.equal(region.nodeRegionCode('洛杉矶 CN2 GIA'), 'US');
  assert.equal(region.nodeRegionCode('印度尼西亚 雅加达'), 'ID');
  assert.equal(region.nodeRegionCode('印度 孟买'), 'IN');
  assert.equal(region.nodeRegionCode('North Korea Test'), 'KP');
  assert.equal(region.nodeRegionCode('韩国 首尔'), 'KR');
  assert.equal(region.nodeRegionCode('HK-01'), 'HK');
  assert.equal(region.nodeRegionCode('us-01'), 'US');
  assert.equal(region.nodeRegionCode('US 02'), 'US');
  assert.equal(region.nodeRegionCode('UK-London'), 'GB');
  assert.equal(region.nodeRegionCode('SGP-01'), 'SG');
  assert.equal(region.nodeRegionCode('回国直连 01'), 'CN');
  assert.equal(region.nodeRegionCode('contact us'), '');
  assert.equal(region.nodeRegionCode('IEPL-CN2-VIP2'), '');
  assert.equal(region.nodeRegionCode('DIRECT'), '');
  assert.equal(region.nodeRegionCode('REJECT'), '');
  assert.equal(region.nodeRegionCode('国外默认'), '');
});

test('离屏选中配置后延迟预热代理组且不订阅事件，切入首帧即有数据且未完成前不置 settled', async t => {
  const { module, current, browser, input, eventSockets } = await warmBrowserHarness();
  t.mock.timers.enable({ apis: ['setTimeout'] });
  t.after(() => browser.suspend());
  browser.configure({ ...input, visible: false });
  assert.equal(browser.settled, false);
  assert.equal(browser.loading, false);
  assert.equal(browser.groups.length, 0);
  assert.equal(eventSockets.length, 0);

  t.mock.timers.tick(180);
  await drainConsumers();
  assert.equal(browser.settled, true);
  assert.ok(browser.groups.length > 0);
  assert.equal(module.reads, 1);
  assert.equal(eventSockets.length, 0, '离屏预热期间不得订阅事件流');

  // 切入可见页签复用已预热快照，转场首帧不重复发同步请求。
  browser.configure({ ...input, visible: true });
  await drainConsumers();
  assert.equal(module.reads, 1);
  assert.ok(browser.groups.length > 0);

  // 离屏期间发生出站模式变化时预热缓存快照，避免切回首帧跳变；
  // 仅配置代次变化（如工具页开关 DNS 覆写）延后到切回可见再刷新，避免后台重建隐藏 Repeat 列表导致掉帧。
  browser.configure({ ...input, visible: false });
  browser.configure({ ...input, visible: false, configRevision: input.configRevision + 1 });
  t.mock.timers.tick(180);
  await drainConsumers();
  assert.equal(module.reads, 1, '离屏期间仅配置代次变化不应在后台重拉并重建隐藏列表');
  assert.equal(eventSockets.length, 0, '离屏期间不得订阅事件流');

  browser.configure({ ...input, visible: true, configRevision: input.configRevision + 1 });
  await drainConsumers();
  assert.equal(module.reads, 2, '切回代理页签后再刷新离屏期间延后的配置代次变更');

  browser.configure({ ...input, visible: false, configRevision: input.configRevision + 1 });
  module.setSnapshot({ ...current, configRevision: input.configRevision + 1, mode: 'global' });
  browser.configure({ ...input, visible: false, configRevision: input.configRevision + 1, mode: 'global' });
  t.mock.timers.tick(180);
  await drainConsumers();
  assert.equal(module.reads, 3, '离屏期间出站模式变化仍按需预热快照');
  assert.ok(eventSockets.every(socket => socket.closed));
});

test('核心切换 running 瞬态为空时保留已有代理组且拦截写入，真正清空配置后才复位', async () => {
  const { browser, input } = await warmBrowserHarness();
  browser.configure(input);
  await drainConsumers();
  assert.ok(browser.groups.length > 0);

  // coreReady 刚就绪、running 尚未返回：保留画面不闪空状态，但写入必须拒绝。
  browser.configure({ ...input, profile: '', ready: false, resolving: true });
  assert.ok(browser.groups.length > 0);
  browser.choose('Main', 'beta HK');
  assert.equal(browser.notice, 'notReady');

  // running 恢复为原配置后原地升级，不清空列表也不进入 loading 骨架屏。
  browser.configure({ ...input, resolving: false });
  assert.equal(browser.loading, false);
  assert.ok(browser.groups.length > 0);
  await drainConsumers();
  assert.ok(browser.groups.length > 0);

  // 真正删光配置（resolving=false）：清空列表并置 settled=true 以显示无配置空态。
  browser.configure({ ...input, profile: '', ready: false, resolving: false });
  assert.equal(browser.groups.length, 0);
  assert.equal(browser.settled, true);
  browser.suspend();
});

test('在线热切换遇 proxy_profile_changed 且已有摘要时先展示只读预览，不闪失败空态', async () => {
  const { module, browser, input } = await warmBrowserHarness();
  module.setReadError(new Error('proxy_profile_changed'));
  browser.configure({ ...input, summary: { revision: 's1', groups: [], nodes: [] } });
  await drainConsumers();
  assert.equal(browser.loadError, false);
  assert.equal(browser.settled, true);
  assert.ok(browser.groups.length > 0);
  browser.choose('Main', 'beta HK');
  assert.equal(browser.notice, 'notReady', '只读预览期间禁止提交选择');

  // 核心热切换完成后自动恢复为可写的在线快照。
  module.setReadError(null);
  browser.configure({ ...input, configRevision: 8, summary: { revision: 's1', groups: [], nodes: [] } });
  await drainConsumers();
  assert.equal(browser.loadError, false);
  assert.ok(browser.groups.length > 0);
  browser.suspend();
});

async function groupListClass(applySync = fn => fn(), rowExtent = proxyMetrics.proxyRowExtent) {
  const source = await readFile(new URL('../../entry/src/main/ets/features/proxies/ProxyGroupList.ets', import.meta.url), 'utf8');
  const start = source.indexOf('export struct ProxyGroupList');
  const buildAt = source.indexOf('\n  build()', start);
  const body = source.slice(start, buildAt)
    .replace('export struct ProxyGroupList', 'class ProxyGroupList')
    .replace(/@(?:Local|Param|Require|Event|Monitor\([^)]*\))\s*/g, '');
  const frame = source.slice(source.indexOf('const PROXY_LOCATE_CURVE'), source.indexOf('@AnimatableExtend'));
  const stripped = stripTypeScriptTypes(`${frame}\n${body}\n}`);
  const curves = {
    cubicBezierCurve: () => ({ kind: 'bezier' }),
    responsiveSpringMotion: (response, damping) => ({ kind: 'responsiveSpring', response, damping })
  };
  const PROXY_FOLD_CURVE = curves.responsiveSpringMotion(0.25, 1.0);
  return new Function(
    'UIUtils', 'curves', 'PROXY_FOLD_CURVE', 'FrameCallback',
    'PROXY_GROUP_GAP', 'PROXY_GROUP_RADIUS', 'proxyHeaderHeight', 'proxyRowExtent', 'proxyTextScale',
    'appAppearance', 'ProxyHeaderEnv', 'ProxyListEnv', 'PAGE_GUTTER',
    `${stripped}; return ProxyGroupList;`
  )(
    { applySync }, curves, PROXY_FOLD_CURVE, class {},
    proxyMetrics.PROXY_GROUP_GAP, proxyMetrics.PROXY_GROUP_RADIUS, proxyMetrics.proxyHeaderHeight, rowExtent,
    () => 1, {}, class {}, view.ProxyListEnv, 16
  );
}

test('定位按地区行而非节点序号滚到吸顶标题下，换列和直连提示均不偏移', async t => {
  const { current, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  current.nodes['US 2'] = { ...current.nodes['Alpha US'], id: 'US 2', name: 'US 2' };
  current.nodes.Main.members.push('US 2');
  current.nodes.Main.now = current.nodes.Main.nowId = current.selected.Main = 'Gamma JP';
  browser.configure(input);
  await browser.refresh();
  browser.changeStyle({ ...browser.style, layout: 'loose' });
  const group = browser.groups.find(item => item.name === 'Main');
  const ProxyGroupList = await groupListClass();
  const list = new ProxyGroupList();
  Object.assign(list, { browser, lane: browser.primary, listBound: true, active: true, contentInset: 100 });
  // 先出现 US 两个节点，再是 HK；变宽后两个 US 同行，但 HK 不补前一地区的空位。
  for (const [width, above] of [[500, 102 + 68 + 100], [501, 102 + 100], [360, 102 + 68 + 100]]) {
    browser.resize(width, false, () => {});
    for (const direct of [false, true]) {
      list.showDirectMode = direct;
      const calls = [];
      list.scroller = {
        currentOffset: () => ({ yOffset: 50 }),
        getItemRect: index => index === Number(direct) ? { y: 140, height: 640 } : undefined,
        scrollTo: options => calls.push([options.yOffset, options.animation])
      };
      list.locate(group);
      assert.deepEqual(calls, [[90 + above, false]], `width=${width}, direct=${direct}`);
      assert.equal(group.rowItems.find(row => row.heading === 'JP').nodes[0].located, true);
    }
  }
  browser.setQuery('HK');
  assert.equal(browser.locate('Main'), undefined);
  assert.equal(browser.notice, 'filtered');
  browser.setQuery('');
  assert.equal(browser.groups.find(item => item.name === 'Main').expanded, true);
});

test('长距离双向定位只在本栏滑入，改布局、拖动或解绑后过期帧不能抢滚', async t => {
  const { current, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  current.groups = ['Auto', 'Main'];
  browser.configure(input);
  await browser.refresh();
  browser.resize(400, true, () => {});
  const group = browser.secondary.getData(0);
  const ProxyGroupList = await groupListClass();
  for (const [start, interrupt] of [[0, ''], [4500, ''], [0, 'layout'], [4500, 'drag'], [0, 'unbind']]) {
    const list = new ProxyGroupList();
    let offset = start;
    const calls = [];
    const frames = [];
    Object.assign(list, { browser, lane: browser.secondary, listBound: true, active: true, contentInset: 100,
      motionEnabled: true, viewportHeight: 420 });
    list.getUIContext = () => ({ postFrameCallback: frame => frames.push(frame) });
    list.scroller = {
      currentOffset: () => ({ yOffset: offset }),
      getItemRect: index => index === 0 ? { y: 2100 - offset, height: 600 } : undefined,
      scrollTo(options) { offset = options.yOffset; calls.push(options); }
    };
    list.locate(browser.primary.getData(0));
    assert.deepEqual(calls, []);
    list.locate(group);
    assert.equal(calls.length, 1);
    assert.equal(calls[0].animation, false);
    assert.ok(start < 2000 ? offset > start && offset < 2000 : offset < start && offset > 2000);
    assert.ok(Math.abs(offset - 2000) <= list.viewportHeight);
    if (interrupt === 'layout') list.settleReveal();
    if (interrupt === 'drag') list.listDragging = true;
    if (interrupt === 'unbind') list.aboutToDisappear();
    const before = calls.length;
    frames.shift().onFrame(0);
    if (interrupt) {
      assert.equal(calls.length, before, interrupt);
    } else {
      assert.equal(offset, 2000);
      assert.ok(calls.at(-1).animation);
    }
  }
});

test('不同密度与字号的折叠窗口恰好覆盖视口，行边界和组尾均可还原锚点', () => {
  const group = new view.ProxyGroupView('one', 'Main');
  group.expanded = true;
  group.nodes = ['US 1', 'US 2', 'HK 1', 'JP 1', 'JP 2'].map(id => new view.ProxyNodeView(id, id, id));
  for (const layout of ['loose', 'standard', 'compact']) {
    const style = { ...logic.defaultProxyStyle(), layout };
    view.syncProxyGroupRows(group, logic.proxyColumnCount(360, layout), style, false);
    const rows = group.rowItems;
    for (const density of ['loose', 'standard', 'compact']) {
      group.cardType = density;
      for (const scale of [1, 1.25]) {
        const extents = rows.map(row => proxyMetrics.proxyRowExtent(row, density, scale));
        const edges = [0];
        for (const height of extents) edges.push(edges.at(-1) + height);
        for (const edge of edges) {
          for (const distance of [edge - 0.5, edge, edge + 0.5]) {
            if (distance < 0 || distance >= edges.at(-1)) continue;
            const anchor = new proxyMetrics.ProxyScrollAnchor(group, distance, scale);
            assert.equal(anchor.offsetIn(group, scale), distance);
            for (const viewport of [1, 85, 300]) {
              const visible = rows.filter((_, i) => edges[i] < distance + viewport && edges[i + 1] > distance);
              const reveal = group.reveal;
              reveal.seek(extents, distance);
              reveal.begin(rows, extents, viewport, true, false);
              assert.deepEqual(reveal.rows, visible, `${layout}/${density}/${scale}/${distance}/${viewport}`);
              assert.equal(reveal.skipped + reveal.crop, distance);
              assert.equal(distance + reveal.fullExtent, edges[rows.indexOf(visible.at(-1)) + 1]);
            }
          }
        }
      }
    }
  }
});

test('代理分组折叠动画中途反切单次提交、拖动不瞬切且吸顶反切按实时偏移延后复位', async () => {
  let applySyncCalls = 0;
  const ProxyGroupList = await groupListClass(fn => { applySyncCalls++; return fn(); }, () => 94);

  const state = snapshot();
  state.nodes.Main.members = Array.from({ length: 40 }, (_, i) => {
    const id = `n-${i}`;
    state.nodes[id] = { ...state.nodes['Alpha US'], id, name: id };
    return id;
  });
  const makeGroup = (expanded) => {
    const groups = buildConsumerViews(state, {
      view: { expanded: expanded ? ['Main'] : [], currentGroup: '' },
      latest: new Map(), phases: new Map(), testingGroups: new Set(), completedFor: () => new Map()
    });
    return groups.find(candidate => candidate.name === 'Main');
  };

  // 1. 中途反切：第二次点击单次 applySync 同步状态与目标高度，旧 onFinish 被代次过滤。
  let currentOffset = 0;
  const scrollCalls = [];
  const list = new ProxyGroupList();
  const group = makeGroup(true);
  group.expanded = false;
  group.rows.replace([]);
  group.rowItems = [];
  group.rowCount = 0;
  list.lane = { values: () => [group], offsets: new Map() };
  list.browser = {
    groups: [group],
    query: '',
    toggleGroup() {
      group.expanded = !group.expanded;
      if (group.expanded) {
        const expanded = makeGroup(true);
        group.rows.replace(expanded.rows.values());
        group.rowItems = expanded.rowItems;
        group.rowCount = expanded.rowCount;
      } else {
        group.rows.replace([]);
        group.rowItems = [];
        group.rowCount = 0;
      }
    }
  };
  list.scroller = {
    currentOffset: () => ({ xOffset: 0, yOffset: currentOffset }),
    getItemRect: () => ({ x: 0, y: 120, width: 360, height: 64 }),
    scrollTo: (opts) => {
      scrollCalls.push(opts);
      currentOffset = opts.yOffset;
    },
    isAtEnd: () => false
  };
  list.getUIContext = () => ({ animateToImmediately: (_opts, fn) => fn() });
  list.listBound = true;
  list.active = true;
  list.motionEnabled = true;
  list.viewportHeight = 800;
  list.contentInset = 100;

  list.toggleGroup(group);
  const firstAnim = list.foldAnimation(group);
  assert.equal(group.reveal.running, true);
  assert.equal(group.expanded, true);
  assert.equal(group.reveal.extent, group.reveal.fullExtent);
  assert.equal(firstAnim.curve.kind, 'responsiveSpring');

  applySyncCalls = 0;
  list.toggleGroup(group);
  assert.equal(applySyncCalls, 1, '动画中途反切应合并为单次 applySync');
  assert.equal(group.expanded, false);
  assert.equal(group.reveal.extent, 0);
  const secondAnim = list.foldAnimation(group);

  // 旧动画的 onFinish 不能提前结束反切后的新动画。
  firstAnim.onFinish();
  assert.equal(group.reveal.running, true);
  assert.equal(list.movingGroup, group);

  // 新动画结束后正常收尾，不再调用 settleUnderTitle。
  secondAnim.onFinish();
  assert.equal(group.reveal.running, false);
  assert.equal(list.movingGroup, undefined);
  assert.equal(scrollCalls.length, 0);

  // 2. 中下部展开按整屏可用高度准备动画窗口（支持点击后立即上滑拖动），正常结束后自动滚到页面标题下方吸附；收起仍按可见高度裁剪。
  currentOffset = 0;
  list.scroller.getItemRect = () => ({ x: 0, y: 500, width: 360, height: 64 });
  list.toggleGroup(group);
  assert.equal(group.reveal.rows.length, 7, '中下部展开应按整屏可用高度预留行窗口，避免立即上拖时只展出一两行就停住');
  const snapAnim = list.foldAnimation(group);
  snapAnim.onFinish();
  assert.equal(group.reveal.running, false);
  assert.equal(scrollCalls.length, 1, '展开结束后自动吸附到页面标题下方');
  assert.equal(scrollCalls[0].yOffset, 400);

  // 收起仍仅按标题下方可见高度裁剪，避免屏幕外多余行造成收起起手空跑。
  list.scroller.getItemRect = () => ({ x: 0, y: 500, width: 360, height: 64 + 94 * 20 });
  list.toggleGroup(group);
  assert.equal(group.expanded, false);
  assert.equal(group.reveal.rows.length, 3, '收起应仅构建标题下方可见窗口内的行，避免屏幕外多余行空跑');
  list.finishReveal(true);

  // 2b. 展开中途拖动：延后切换 Repeat，且收尾不再抢滚回顶。
  group.expanded = false;
  group.rows.replace([]);
  group.rowItems = [];
  group.rowCount = 0;
  currentOffset = 0;
  list.locateTargetOffset = undefined;
  scrollCalls.length = 0;
  list.toggleGroup(group);
  const expandAnim = list.foldAnimation(group);
  list.revealDragged = true;
  list.listDragging = true;
  expandAnim.onFinish();
  assert.equal(group.reveal.running, true, '普通展开在拖动中结束也必须延后切换 Repeat，避免手势中重排错位');
  list.listDragging = false;
  list.flushPendingFinish();
  assert.equal(group.reveal.running, false);
  assert.equal(scrollCalls.length, 0, '拖动干预过展开动画时不得再用 settleUnderTitle 抢滚');

  // 2c. 展开中途拖动且在动画结束前松手：revealDragged 仍应阻止 settleUnderTitle 抢滚。
  group.expanded = false;
  group.rows.replace([]);
  group.rowItems = [];
  group.rowCount = 0;
  currentOffset = 0;
  scrollCalls.length = 0;
  list.toggleGroup(group);
  const releasedDragAnim = list.foldAnimation(group);
  list.revealDragged = true;
  releasedDragAnim.onFinish();
  assert.equal(group.reveal.running, false);
  assert.equal(scrollCalls.length, 0, '拖动在动画结束前松手也不得再触发 settleUnderTitle 抢滚');

  // 3. 吸顶长组折叠中途反切回展开 + 用户拖动：延后到滚动停稳并按实时偏移复位，不跳回旧锚点。
  currentOffset = 500;
  list.scroller.getItemRect = () => ({ x: 0, y: -300, width: 360, height: 1800 });
  list.toggleGroup(group);
  assert.equal(group.expanded, false);
  assert.equal(group.reveal.running, true);
  assert.ok(group.reveal.firstRow > 0 || group.reveal.crop > 0);
  assert.equal(currentOffset, 100, '折叠开始时先对齐到 anchorOffset');

  // 中途反切回展开，同时用户在动画期间手动把列表再往下拖了 60vp。
  list.toggleGroup(group);
  assert.equal(group.expanded, true);
  const reverseAnim = list.foldAnimation(group);
  currentOffset = 160;
  list.listDragging = true;
  list.listScrolling = true;
  scrollCalls.length = 0;

  reverseAnim.onFinish();
  assert.equal(group.reveal.running, true, '拖动中延后吸顶复位，不打断当前手势');
  assert.equal(scrollCalls.length, 0);

  list.listDragging = false;
  list.listScrolling = false;
  list.flushPendingFinish();
  assert.equal(group.reveal.running, false);
  assert.equal(currentOffset, 160 + group.reveal.skipped + group.reveal.crop,
    '复位偏移应基于实时偏移而非旧 anchorOffset');

  // 吸顶后收起时，组标题回到原位，后续滚动不能把已折叠的组重新浮起。
  list.syncFloating();
  assert.equal(group.floating, 1);
  assert.equal(group.lift, 1);
  list.toggleGroup(group);
  assert.equal(group.floating, 0);
  assert.equal(group.lift, 0);
  list.foldAnimation(group).onFinish();
  list.syncFloating();
  assert.equal(group.expanded, false);
  assert.equal(group.floating, 0);
  assert.equal(group.lift, 0);

  // 右栏的第一个组对应全局第二个组，吸顶只能读本栏索引，不能改动左栏。
  list.toggleGroup(group);
  list.foldAnimation(group).onFinish();
  const other = makeGroup(true);
  other.floating = 0.5;
  list.browser.groups = [other, group];
  list.scroller.getItemRect = index => index === 0 ? { x: 0, y: -300, width: 422, height: 1800 } : undefined;
  list.syncFloating();
  assert.equal(group.floating, 1);
  assert.equal(group.lift, 1);
  assert.equal(other.floating, 0.5);
  list.showDirectMode = true;
  list.scroller.getItemRect = index => index === 1 ? { x: 0, y: -1700, width: 422, height: 1800 } : undefined;
  list.syncFloating();
  assert.equal(group.floating, 1);
  assert.equal(group.lift, 0);
  list.showDirectMode = false;
  list.scroller.getItemRect = () => ({ x: 0, y: 100, width: 422, height: 1800 });
  list.syncFloating();
  assert.equal(group.lift, 0);
  assert.equal(group.floating, 0);

  // 标题接近组尾时先收掉阴影，反向滚回时恢复；原生布局暂不可查时不残留吸顶态。
  for (const [y, floating, lift] of [[92, 0.5, 0.5], [44, 1, 1], [8, 1, 0.5], [0, 1, 0], [44, 1, 1]]) {
    list.scroller.getItemRect = () => ({ x: 0, y, width: 422, height: 164 });
    list.syncFloating();
    assert.deepEqual([group.floating, group.lift], [floating, lift], `y=${y}`);
  }
  list.scroller.getItemRect = () => { throw new Error('layout_pending'); };
  list.syncFloating();
  assert.deepEqual([group.floating, group.lift], [0, 0]);
});

test('应用内切页不中断进行中的组/单节点测速，离屏不刷隐藏列表，切回首帧立刻呈现结果与进行态', async t => {
  const { harness, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  browser.configure({ ...input, foreground: true });
  await browser.refresh();
  const main = browser.groups.find(group => group.name === 'Main');
  const nodeById = id => main.nodes.find(node => node.id === id);

  // 1. 整组测速中切到其他页签（visible=false, foreground=true）：请求不得取消。
  browser.test('Main');
  await drainConsumers();
  assert.equal(harness.native.requests.length, 3);
  const byId = new Map(harness.native.requests.map(req => [new URL(req.url).searchParams.get('id'), req]));

  browser.configure({ ...input, visible: false, foreground: true });
  // 离屏期间先完成一个节点（尚在 300ms 缓冲窗内）：隐藏视图不被改写、不发离屏通知。
  byId.get('Alpha US').reply(200, '{"delay":68}');
  await drainConsumers();
  assert.equal(nodeById('Alpha US').delay, 0, '离屏期间不应改动隐藏节点的视图字段');
  assert.equal(browser.notice, '');

  // 立即切回代理页（早于 300ms 缓冲定时器）：首帧立刻刷出已完成延迟，且未测完节点保留进行态不退化成 0。
  browser.configure({ ...input, visible: true, foreground: true });
  assert.equal(nodeById('Alpha US').delay, 68);
  assert.equal(nodeById('Alpha US').phase, 'idle');
  assert.equal(nodeById('beta HK').phase, 'running');
  assert.equal(nodeById('Gamma JP').phase, 'running');
  assert.equal(main.testing, true);

  // 剩余请求继续完成，不产生任何退化为 0 的节点。
  byId.get('beta HK').reply(200, '{"delay":115}');
  byId.get('Gamma JP').reply(504);
  await drainConsumers();
  assert.equal(nodeById('Alpha US').delay, 68);
  assert.equal(nodeById('beta HK').delay, 115);
  assert.equal(nodeById('Gamma JP').delay, -1);
  assert.equal(main.testing, false);
  assert.equal(browser.notice, 'tested');

  // 2. 单节点测速跨页签同样不中断，且完成后直接呈现新延迟。
  browser.test('Main', 'Gamma JP');
  await drainConsumers();
  const singleReq = harness.native.requests.at(-1);
  assert.equal(new URL(singleReq.url).searchParams.get('id'), 'Gamma JP');
  browser.configure({ ...input, visible: false, foreground: true });
  singleReq.reply(200, '{"delay":92}');
  await drainConsumers();
  assert.equal(nodeById('Gamma JP').delay, -1, '离屏期间单节点完成结果先缓存在会话中');
  browser.configure({ ...input, visible: true, foreground: true });
  assert.equal(nodeById('Gamma JP').delay, 92);
  assert.equal(nodeById('Gamma JP').phase, 'idle');
});

test('复测的所有返回顺序都让已测节点优先，跨页后同延迟恢复原序且失败只在收尾隐藏', async t => {
  const { harness, browser, input } = await warmBrowserHarness();
  t.mock.timers.enable({ apis: ['setTimeout'] });
  t.after(() => browser.suspend());
  browser.configure(input);
  await browser.refresh();
  const main = browser.groups.find(group => group.name === 'Main');
  if (!main.expanded) browser.toggleGroup('Main');
  const ids = ['Alpha US', 'beta HK', 'Gamma JP'];
  const visible = () => main.rowItems.flatMap(row => row.nodes.map(node => node.id));
  for (const first of ids) {
    for (const second of ids) {
      if (second === first) continue;
      const last = ids.find(id => id !== first && id !== second);
      browser.changeStyle({ ...browser.style, sortType: 'delay', hideTimeoutProxies: false });
      browser.test('Main');
      await drainConsumers();
      const byId = new Map(harness.native.requests.splice(0).map(req => [new URL(req.url).searchParams.get('id'), req]));
      browser.configure({ ...input, visible: false, foreground: true });
      byId.get(first).reply(200, '{"delay":200}');
      await drainConsumers();
      browser.configure(input);
      assert.equal(visible()[0], first, `${first} 先于尚在复测的旧结果`);
      assert.equal(main.testing, true);
      byId.get(second).reply(200, '{"delay":200}');
      await drainConsumers();
      t.mock.timers.tick(300);
      await drainConsumers();
      assert.deepEqual(visible().slice(0, 2), ids.filter(id => id !== last));
      browser.changeStyle({ ...browser.style, hideTimeoutProxies: true });
      byId.get(last).reply(504);
      await drainConsumers();
      assert.equal(main.testing, false);
      assert.deepEqual(visible(), [...ids.filter(id => id !== last), 'REJECT', ...(last === ids[0] ? [last] : [])]);
    }
  }
});

test('增量测速逐项追平不同旧延迟时，所有并列项按配置原序展示，列表和抽屉相同', () => {
  const ids = ['Alpha US', 'beta HK', 'Gamma JP'];
  const style = { ...logic.defaultProxyStyle(), sortType: 'delay' };
  for (const picker of [false, true]) {
    for (const first of ids) {
      for (const second of ids.filter(id => id !== first)) {
        const order = [first, second, ids.find(id => id !== first && id !== second)];
        const groups = view.buildProxyViews({
          snapshot: snapshot(), style, view: { expanded: ['Main'], currentGroup: 'Main' }, query: '', columns: 2,
          latest: new Map(), completedForGroup: () => new Map(), phases: new Map(), pending: new Map(),
          testingGroups: new Set(), previous: [], picker
        });
        const main = groups.find(group => group.name === 'Main');
        const latest = new Map();
        const apply = () => view.applyProxyDelayViews(groups, latest, new Map(), new Set(['Main']), style, picker);
        const visible = () => (picker ? main.nodes : main.rowItems.flatMap(row => row.nodes))
          .map(card => card.id).filter(id => ids.includes(id));
        for (const [i, id] of order.entries()) latest.set(main.allNodes.get(id).delayKey, 50 + i);
        apply();
        assert.deepEqual(visible(), order);
        for (const [i, id] of order.entries()) {
          latest.set(main.allNodes.get(id).delayKey, 42);
          apply();
          const arrived = order.slice(0, i + 1);
          assert.deepEqual(visible(), [...ids.filter(name => arrived.includes(name)), ...order.slice(i + 1)]);
        }
      }
    }
  }
});

test('按延迟排序逐批展示结果，重排保留卡片和原序，隐藏等到整组完成', async t => {
  const { harness, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  browser.configure(input);
  await browser.refresh();
  browser.changeStyle({ ...browser.style, sortType: 'delay', hideTimeoutProxies: true });
  await drainConsumers();
  const main = browser.groups.find(group => group.name === 'Main');
  if (!main.expanded) browser.toggleGroup('Main');
  const gamma = main.allNodes.get('Gamma JP');
  const visible = () => main.rowItems.flatMap(row => row.nodes.map(node => node.id));
  t.mock.timers.enable({ apis: ['setTimeout'] });
  browser.test('Main');
  await drainConsumers();
  const byId = new Map(harness.native.requests.map(req => [new URL(req.url).searchParams.get('id'), req]));
  byId.get('Gamma JP').reply(200, '{"delay":72}');
  await drainConsumers();
  t.mock.timers.tick(300);
  assert.equal(main.testing, true);
  assert.equal(main.rowItems[0].nodes[0], gamma);
  assert.deepEqual(visible(), ['Gamma JP', 'Alpha US', 'beta HK', 'REJECT']);
  byId.get('beta HK').reply(504);
  await drainConsumers();
  t.mock.timers.tick(300);
  assert.deepEqual(visible(), ['Gamma JP', 'Alpha US', 'REJECT', 'beta HK']);
  byId.get('Alpha US').reply(200, '{"delay":72}');
  await drainConsumers();
  assert.deepEqual(visible(), ['Alpha US', 'Gamma JP', 'REJECT']);
  assert.equal(main.testing, false);
});

test('离屏期间整组测速完成在按延迟排序/隐藏超时下切回首帧重建，且不弹过时完成提示', async t => {
  const { harness, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  browser.configure({ ...input, foreground: true });
  await browser.refresh();
  const style = logic.copyProxyStyle(browser.style);
  style.sortType = 'delay';
  style.hideTimeoutProxies = true;
  browser.changeStyle(style);
  await drainConsumers();

  browser.test('Main');
  await drainConsumers();
  const byId = new Map(harness.native.requests.map(req => [new URL(req.url).searchParams.get('id'), req]));
  browser.configure({ ...input, visible: false, foreground: true });
  const groupsBefore = browser.groups;

  byId.get('Alpha US').reply(200, '{"delay":220}');
  byId.get('beta HK').reply(504);
  byId.get('Gamma JP').reply(200, '{"delay":45}');
  await drainConsumers();
  assert.equal(browser.groups, groupsBefore, '离屏完成批次不应在后台重建隐藏分组');
  assert.equal(browser.notice, '', '离屏完成测速不得记录待弹提示');

  browser.configure({ ...input, visible: true, foreground: true });
  const main = browser.groups.find(group => group.name === 'Main');
  assert.deepEqual(main.nodes.map(node => node.id), ['Gamma JP', 'Alpha US', 'REJECT']);
  assert.equal(main.testing, false);
});

test('退后台或关闭节点抽屉取消剩余测速，同时保留 300ms 缓冲窗内已测完节点的结果', async t => {
  for (const mode of ['background', 'picker']) {
    const { harness, browser, input } = await warmBrowserHarness();
    t.after(() => browser.suspend());
    const baseInput = { ...input, picker: mode === 'picker', foreground: true };
    browser.configure(baseInput);
    await browser.refresh();
    browser.test('Main');
    await drainConsumers();
    const byId = new Map(harness.native.requests.map(req => [new URL(req.url).searchParams.get('id'), req]));
    // 先完成 Alpha US（仍在 300ms 缓冲窗内），其余两个请求尚在途。
    byId.get('Alpha US').reply(200, '{"delay":77}');
    await drainConsumers();
    browser.configure({ ...baseInput, visible: false, foreground: mode === 'background' ? false : true });
    assert.equal(browser.tests.activeBatches.size, 0, `${mode} 场景应取消剩余测速任务`);
    assert.equal(browser.tests.phases.size, 0);

    // 切回可见时 Alpha US 刚测完的 77ms 必须完整保留在 latest 与 completed 中。
    browser.configure({ ...baseInput, visible: true, foreground: true });
    const main = browser.groups.find(group => group.name === 'Main');
    assert.equal(main.nodes.find(node => node.id === 'Alpha US').delay, 77);
    assert.equal(browser.tests.completed.get(main.nodes.find(node => node.id === 'Alpha US').delayKey), 77);
  }
});

test('测速进行中 seed 吸收其他组的共享延迟，不覆盖进行中节点或破坏冻结隐藏快照', async () => {
  const harness = await consumerHarness();
  const current = snapshot();
  current.online = true;
  current.bootId = 'boot.seed';
  current.configRevision = 3;
  current.nodes.Main.members = ['Alpha US', 'Gamma JP'];
  current.nodes.Main.now = 'Alpha US';
  current.nodes.Main.nowId = 'Alpha US';
  current.selected.Main = 'Alpha US';
  current.nodes.Auto.members = ['beta HK'];
  current.nodes.Auto.now = 'beta HK';
  current.nodes.Auto.nowId = 'beta HK';
  current.nodes['Alpha US'].extra = { [client.PROXY_TEST_URL]: { history: [{ delay: 333 }] } };

  const session = new harness.ProxyTestSession(() => {}, () => {});
  session.start('/fixture', current, 'Main', '');
  await drainConsumers();
  const betaUrl = current.nodes.Auto.url;
  harness.client.recordSharedProxyDelay('boot.seed', 3, betaUrl, 'beta HK', 88);

  // Main 仍在测速（Gamma JP 尚在途、Alpha US 已完成为 -1），seed 应同步 Auto 的 88ms 且不覆盖 Main 的进行态和冻结快照。
  const alphaReq = harness.native.requests.find(req => new URL(req.url).searchParams.get('id') === 'Alpha US');
  alphaReq.reply(504);
  await drainConsumers();
  session.flushPending();
  session.seed(current);

  const alphaKey = logic.proxyDelayKey(current, logic.resolveProxyLeaf(current, 'Alpha US', current.nodes.Main.url, 'Main'));
  const gammaKey = logic.proxyDelayKey(current, logic.resolveProxyLeaf(current, 'Gamma JP', current.nodes.Main.url, 'Main'));
  const betaKey = logic.proxyDelayKey(current, logic.resolveProxyLeaf(current, 'beta HK', betaUrl, 'Auto'));
  assert.equal(session.latest.get(betaKey), 88);
  assert.equal(session.completed.get(betaKey), 88);
  assert.equal(session.latest.get(alphaKey), -1, 'seed 不得用旧内核历史覆写已测得的超时结果');
  assert.equal(session.phases.get(gammaKey), 'running', '进行中节点的 phase 不得被 seed 清除');
  assert.equal(session.completedFor('Main').has(alphaKey), false, '冻结组隐藏快照在批次完成前不得提前写入');
  session.cancel();
});

async function proxyPageHarness(t) {
  const { module } = await warmBrowserHarness();
  const notice = await import(await sourceModule('../../entry/src/main/ets/features/proxies/ProxyNotice.ets',
    'const $r = key => key;\n'));
  const pageSource = await readFile(new URL('../../entry/src/main/ets/features/proxies/ProxiesPage.ets', import.meta.url), 'utf8');

  const start = pageSource.indexOf('export struct ProxiesPage');
  const buildAt = pageSource.indexOf('\n  @Builder', start);
  const tailStart = pageSource.indexOf('@Monitor(\'closeSearchSignal\')', start);
  const tailEnd = pageSource.indexOf('\n  private contentInset()', tailStart);
  const classCode = `${pageSource.slice(start, buildAt)}\n${pageSource.slice(tailStart, tailEnd)}\n}`
    .replace('export struct ProxiesPage', 'class ProxiesPage')
    .replace(/@(?:Local|Param|Require|Event|Monitor\([^)]*\))\s*/g, '');
  const stripped = stripTypeScriptTypes(classCode);
  const ProxiesPage = new Function(
    'appAppearance', 'windowInsets', 'ProxyBrowser', 'connection', 'generalSettingsState', 'ProxyNodeMenuState',
    'ProxyScrollAnchor', 'ProxyAfterLayout', 'accessibility', 'generalTestUrl', 'proxyNoticeLabel', 'showProxyToast',
    'proxyTextScale', 'PROXY_GROUP_GAP', 'PROXY_LANE_GAP', 'PROXY_WIDE_GUTTER', 'PAGE_GUTTER', 'ScrollSource', 'Scroller',
    `${stripped}; return ProxiesPage;`
  )(
    {}, () => ({ wide: false, large: false }),
    module.ProxyBrowser, module.connection,
    { loaded: true, saved: {} },
    class {},
    class {},
    class {},
    { isAnimationReduceEnabledSync: () => false, onAnimationReduceStateChange() {}, offAnimationReduceStateChange() {} },
    () => client.PROXY_TEST_URL, notice.proxyNoticeLabel, notice.showProxyToast, () => 1, 8, 12, 20, 16, {}, class {}
  );

  const page = new ProxiesPage();
  t.after(() => page.aboutToDisappear());
  const focusChanges = [];
  const toasts = [];
  page.getUIContext = () => ({
    getHostContext: () => ({ filesDir: '/fixture' }),
    getPromptAction: () => ({ showToast: ({ message }) => toasts.push(message) }),
    getFocusController: () => ({ clearFocus: () => focusChanges.push(page.searchShown) })
  });
  page.profileId = 'one';
  page.visible = true;
  page.foreground = true;
  page.profileReady = true;
  page.configureBrowser();
  await drainConsumers();
  return { page, focusChanges, toasts };
}

test('滚动器只恢复已绑定的分组，搜索位移和离屏通知不污染左右栏', async t => {
  const { page, toasts } = await proxyPageHarness(t);
  const { browser } = page;
  browser.resize(360, true, () => {});
  const left = [];
  const right = [];
  const scroller = target => ({
    scrollTo: ({ yOffset }) => target.push(yOffset),
    currentOffset: () => ({ yOffset: target.at(-1) })
  });
  page.scroller = scroller(left);
  page.rightScroller = scroller(right);
  browser.primary.offsets.set('one', 90);
  browser.secondary.offsets.set('one', 40);
  page.restoreListScroll();
  page.listReady('empty');
  assert.deepEqual(left, []);
  page.listReady('groups');
  page.rightReady();
  page.listRelease('empty');
  page.showSearch(true);
  assert.deepEqual([left, right], [[90], [40]]);
  browser.setQuery('HK');
  page.resetSearchScroll();
  page.didScroll(30, 0);
  page.didScroll(10, 0, true);
  browser.locate('Main');
  page.showNotice();
  assert.equal(toasts.length, 1);
  page.closeSearchOnBack();
  page.resetSearchScroll();
  assert.deepEqual([left, right], [[90, 0, 90], [40, 0, 40]]);
  page.listRelease('groups');
  page.didScroll(35, 0);
  page.restoreListScroll();
  assert.deepEqual(left, [90, 0, 90]);
  page.visible = false;
  page.showNotice();
  assert.equal(toasts.length, 1);
  page.visible = true;
  page.listReady('groups');
  assert.deepEqual(left, [90, 0, 90, 90]);
});

test('代理页切出应用内页签或子页时收起搜索、清空关键词并清除焦点，退后台保留搜索态', async t => {
  const { page, focusChanges } = await proxyPageHarness(t);
  const searchingEvents = [];
  page.onSearchingChanged = shown => searchingEvents.push(shown);

  // 1. 打开搜索并输入文字 -> 切走应用内页签（visible=false, foreground=true）-> 关闭搜索、清词、清焦点。
  page.showSearch(true);
  page.browser.setQuery('HK');
  page.visible = false;
  page.configureBrowser();
  assert.equal(page.searchShown, false);
  assert.equal(page.browser.query, '');
  assert.deepEqual(focusChanges, [false]);
  assert.deepEqual(searchingEvents, [true, false]);

  // 2. 仅打开搜索未输入文字 -> closeSearchSignal 递增 -> 同样关闭搜索并清焦点。
  page.visible = true;
  page.showSearch(true);
  page.closeSearchOnBack();
  assert.equal(page.searchShown, false);
  assert.deepEqual(focusChanges, [false, false]);

  // 3. 退到后台（visible=false, foreground=false）-> 保留搜索框与关键词。
  page.showSearch(true);
  page.browser.setQuery('US');
  page.visible = false;
  page.foreground = false;
  page.configureBrowser();
  assert.equal(page.searchShown, true);
  assert.equal(page.browser.query, 'US');
});

test('代理搜索优先消费系统返回，切页与进入子页各触发一次收起，滑入不提前切换活动页', async () => {
  const source = await readFile(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8');
  const between = (from, to) => {
    const start = source.indexOf(from);
    return source.slice(start, source.indexOf(to, start));
  };
  // 工具栏内嵌导航也有同名回调，只取外层 Navigation 的处理函数。
  const callback = key => {
    const start = source.lastIndexOf(`.${key}(`) + key.length + 2;
    return source.slice(start).split(/\n\s*}\)/, 1)[0] + '\n}';
  };
  const code = stripTypeScriptTypes(`
    ${between('class MainTabShell', 'interface MainTabItemArgs').replaceAll('@Trace ', '')}
    class Host {
      shell = new MainTabShell();
      appStyle = { motion: 'slide' };
      preloadedTabs = new Set();
      onScrollDirection() {}
      rowTransition = { active: true };
      animationStart = ${callback('onAnimationStart')};
      navChanged = ${callback('onNavBarStateChange')};
      ${between('onBackPress(): boolean', 'private onScrollDirection(')}
      ${between('private switchTab(', "@Monitor('shell.homeEditing')")}
    }`);
  const Tab = { Home: 0, Proxies: 1, Profiles: 2, Tools: 3 };
  const host = new Function('Tab', `${code}; return new Host();`)(Tab);
  const { shell } = host;
  shell.reduceMotion = false;
  host.animationStart(Tab.Home, Tab.Proxies);
  assert.equal(shell.enteringProxies, true);
  assert.equal(shell.activeTab, Tab.Home);
  host.switchTab(Tab.Proxies);
  host.proxySearching = true;
  host.proxySelecting = true;
  assert.equal(host.onBackPress(), true);
  assert.deepEqual([shell.closeProxySearchSignal, shell.closeProxySelectSignal], [1, 0]);
  host.navChanged(false);
  assert.equal(shell.closeProxySearchSignal, 2);
  host.switchTab(Tab.Tools);
  assert.equal(shell.closeProxySearchSignal, 3);
  assert.equal(host.onBackPress(), false);
});

test('节点按压从触点覆盖四角，拖动撤销、连续重按和复用不会留下旧波纹', async () => {
  const ripple = await readFile(new URL('../../entry/src/main/ets/components/PressRipple.ets', import.meta.url), 'utf8');
  const card = await readFile(new URL('../../entry/src/main/ets/features/proxies/ProxyNodeCard.ets', import.meta.url), 'utf8');
  const script = stripTypeScriptTypes((
    ripple.slice(ripple.indexOf('const RIPPLE_EXPAND_MS'), ripple.indexOf('@ComponentV2')) +
    card.slice(card.indexOf('export struct ProxyNodeCard'), card.indexOf('private chosen()')) + '}'
  ).replaceAll('export ', '').replace('struct ProxyNodeCard', 'class ProxyNodeCard')
    .replace(/@(?:ObservedV2|Trace|Local|Param|Require|Event|Monitor\([^)]*\))\s*/g, ''));
  const TouchType = { Down: 1, Move: 2, Cancel: 3, Up: 4 };
  const instance = new Function('TouchType', 'UIUtils', 'curves', 'Curve', 'INTERACTIVE_FRAME_RATE', 'appAppearance',
    `${script}; return new ProxyNodeCard();`)(TouchType, { applySync: fn => fn() }, { cubicBezierCurve: () => 0 }, {}, {}, {});
  const ui = { animateTo: (_, fn) => fn(), animateToImmediately: (_, fn) => fn() };
  const press = instance.press;
  const touch = (type, x, y, motion = true) =>
    press.touch({ type, changedTouches: [{ x, y }], touches: [] }, ui, motion);
  instance.node = { name: 'first' };
  instance.aboutToAppear();
  press.resize(120, 60);
  for (const [x, y] of [[0, 0], [40, 50], [120, 60]]) {
    touch(TouchType.Down, x, y);
    assert.deepEqual([press.originX, press.originY, press.inkOpacity], [x, y, 1]);
    for (const a of [0, 120]) for (const b of [0, 60]) {
      assert.ok(press.diameter * press.inkScale >= 2 * Math.hypot(x - a, y - b));
    }
    touch(TouchType.Move, x + 8, y);
    assert.equal(press.inkOpacity, 1);
    touch(TouchType.Move, x + 8, y + 1);
    assert.equal(press.inkOpacity, 0);
  }
  touch(TouchType.Down, 12, 25);
  touch(TouchType.Up, 12, 25);
  assert.equal(press.inkOpacity, 0);
  touch(TouchType.Down, 90, 9, false);
  assert.equal(press.flat && press.visible, true);
  instance.aboutToRecycle();
  instance.node = { name: 'second' };
  instance.aboutToReuse();
  assert.equal(press.visible, false);
  touch(TouchType.Down, 12, 25);
  assert.equal(press.flat, false);
  instance.aboutToDisappear();
  assert.equal(press.visible, false);
});

test('多选测速支持跨组勾选、全选清空、过滤不可测节点并批量测延迟', async t => {
  const { harness, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  browser.configure(input);
  await browser.refresh();
  await drainConsumers();

  const main = browser.groups.find(group => group.name === 'Main');
  const auto = browser.groups.find(group => group.name === 'Auto');
  assert.ok(main && auto);
  // 展开 Main 和 Auto 分组以验证全选范围。
  browser.toggleGroup('Main');
  browser.toggleGroup('Auto');

  // 从节点菜单进入多选并预选 Alpha US。
  browser.enterMultiSelect('Main', 'Alpha US');
  assert.equal(browser.selecting, true);
  assert.equal(browser.pickedCount, 1);
  assert.equal(main.allNodes.get('Alpha US').picked, true);

  // REJECT 不可测，勾选应被忽略。
  browser.togglePick('Main', 'REJECT');
  assert.equal(browser.pickedCount, 1);
  assert.equal(main.allNodes.get('REJECT').picked, false);

  // 全选展开组内所有可测节点（Main 3 个 + Auto 2 个 = 5 个），再点一次清空。
  browser.toggleSelectAllVisible();
  assert.equal(browser.pickedCount, 5);
  assert.equal(browser.allVisiblePicked(), true);
  browser.toggleSelectAllVisible();
  assert.equal(browser.pickedCount, 0);
  assert.equal(browser.allVisiblePicked(), false);

  // 空选直接发起测速给出提示且保持多选态。
  browser.testPickedDelays();
  assert.equal(browser.notice, 'pickEmpty');
  assert.equal(browser.selecting, true);

  // 跨组勾选 Main/Alpha US 与 Auto/beta HK，发起批量延迟测速后自动退出多选。
  browser.togglePick('Main', 'Alpha US');
  browser.togglePick('Auto', 'beta HK');
  assert.equal(browser.pickedCount, 2);
  browser.testPickedDelays();
  assert.equal(browser.selecting, false);
  assert.equal(browser.pickedCount, 0);

  await drainConsumers();
  assert.equal(harness.native.requests.length, 2);
  harness.native.requests[0].reply(200, JSON.stringify({ delay: 42 }));
  harness.native.requests[1].reply(200, JSON.stringify({ delay: 88 }));
  await drainConsumers();
  assert.equal(main.allNodes.get('Alpha US').delay, 42);
  assert.equal(auto.allNodes.get('beta HK').delay, 88);
  assert.equal(browser.notice, 'tested');

  // 应用内切走页签（visible=false, foreground=true）自动退出多选态。
  browser.enterMultiSelect('Main', 'Gamma JP');
  assert.equal(browser.selecting, true);
  browser.configure({ ...input, visible: false, foreground: true });
  assert.equal(browser.selecting, false);
  assert.equal(browser.pickedCount, 0);
});

test('多选下载按实例提示，取消保留选择，改选、离屏和换配置使旧确认失效', async t => {
  const { harness, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  browser.configure(input);
  await browser.refresh();
  browser.enterMultiSelect('Main', 'Alpha US');
  browser.togglePick('Auto', 'Alpha US');
  const requests = [];
  const prompt = (count, start) => requests.push({ count, start });
  browser.speedTestPicked(prompt);
  assert.equal(requests[0].count, 1);
  await drainConsumers();
  assert.equal(harness.native.sockets.length, 0);
  assert.equal(browser.selecting, true);
  assert.equal(browser.pickedCount, 2);
  browser.togglePick('Main', 'beta HK');
  requests[0].start();
  browser.speedTestPicked(prompt);
  assert.equal(requests[1].count, 2);
  browser.configure({ ...input, visible: false, foreground: false });
  browser.configure({ ...input });
  requests[1].start();
  browser.speedTestPicked(prompt);
  browser.configure({ ...input, configRevision: 8 });
  requests[2].start();
  await drainConsumers();
  assert.equal(browser.speedTesting, false);
  assert.equal(harness.native.sockets.length, 0);
});

test('批量下载拒绝超限选择，不截断队列；满额确认后停止不再启动剩余节点', async t => {
  const { harness, current, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  const members = {};
  const limit = harness.speedClient.MAX_QUEUED_SPEED_TESTS;
  for (let index = 0; index <= limit; index++) {
    const id = `instance-${index}`;
    members[id] = { ...current.nodes['Alpha US'], id, name: `Node ${index}` };
  }
  current.groups = ['Main'];
  current.memberNodes.Main = members;
  current.nodes.Main.members = Object.keys(members);
  current.nodes.Main.nowId = 'instance-0';
  browser.configure(input);
  await browser.refresh();
  browser.enterMultiSelect();
  browser.toggleSelectAllVisible();
  browser.speedTestPicked(() => assert.fail('超限时不能提示开始'));
  assert.equal(browser.notice, 'capacity');
  assert.equal(browser.pickedCount, limit + 1);
  browser.togglePick('Main', `instance-${limit}`);
  browser.speedTestPicked((count, start) => {
    assert.equal(count, limit);
    start();
  });
  await drainConsumers();
  const last = browser.groups[0].allNodes.get(`instance-${limit - 1}`);
  assert.equal(last.speedPhase, 'queued');
  browser.stopSpeedTest();
  await drainConsumers();
  assert.equal(last.speedPhase, 'idle');
  assert.equal(harness.native.sockets.length, 1);
  assert.equal(harness.native.sockets[0].closed, true);
});

test('首页抽屉不展示已缓存的下载结果，也不能开启单节点或多选下载', async t => {
  const { harness, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  harness.speedClient.recordSharedProxySpeed('warm', 7, 'Alpha US', 65536);
  browser.configure({ ...input, picker: true });
  await browser.refresh();
  const alpha = browser.groups.find(group => group.name === 'Main').allNodes.get('Alpha US');
  assert.equal(alpha.speedBps, 0);
  browser.speedTest('Main', alpha.id);
  browser.enterMultiSelect('Main', alpha.id);
  assert.equal(browser.selecting, false);
  await drainConsumers();
  assert.equal(harness.native.sockets.length, 0);
});

test('下载测速严格单并发串行执行，实时更新速率并支持中途取消立即关闭套接字', async t => {
  const { harness, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  browser.configure(input);
  await browser.refresh();
  await drainConsumers();

  const main = browser.groups.find(group => group.name === 'Main');
  const alpha = main.allNodes.get('Alpha US');
  const beta = main.allNodes.get('beta HK');

  browser.enterMultiSelect('Main', 'Alpha US');
  browser.togglePick('Main', 'beta HK');
  browser.togglePick('Auto', 'Alpha US');
  browser.speedTestPicked((count, start) => {
    assert.equal(count, 2);
    start();
    start();
  });
  assert.equal(browser.selecting, false);
  assert.equal(browser.speedTesting, true);
  assert.equal(browser.speedTotal, 2);
  assert.equal(browser.speedDone, 0);

  await drainConsumers();
  // 严格单并发：同时只建立 1 条 WebSocket。
  assert.equal(harness.native.sockets.length, 1);
  const firstSocket = harness.native.sockets[0];
  assert.match(firstSocket.url, /\/arkclash\/speedtest\?/);
  assert.match(firstSocket.url, /id=Alpha%20US/);
  assert.match(firstSocket.url, /expectedBootId=warm/);
  assert.match(firstSocket.url, /expectedRevision=7/);
  assert.equal(Number(new URL(firstSocket.url).searchParams.get('maxBytes')), 25 * 1024 * 1024);
  assert.equal(firstSocket.options.header.Authorization, 'Bearer fixture-only');
  assert.equal(alpha.speedPhase, 'running');
  assert.equal(beta.speedPhase, 'queued');

  // 实时进度帧刷新瞬时速率。
  firstSocket.sendFrame({ bytes: 5242880, elapsedMs: 500, instantBps: 10485760, avgBps: 10485760, done: false });
  assert.equal(browser.speedCurrentBps, 10485760);
  assert.equal(alpha.speedBps, 10485760);
  const alias = browser.groups.find(group => group.name === 'Auto').allNodes.get('Alpha US');
  assert.equal(alias.speedBps, 10485760);
  firstSocket.sendFrame({ elapsedMs: 750, instantBps: 256, done: false });
  assert.equal(browser.speedCurrentBps, 10485760);
  assert.equal(alias.speedBps, 10485760);
  browser.setQuery('beta');
  firstSocket.sendFrame({ elapsedMs: 1500, instantBps: 4096, done: false });
  browser.setQuery('');
  assert.equal(alpha.speedBps, 4096);
  assert.equal(alias.speedBps, 4096);

  // 首节点终帧不受进度限频影响，到达后立即串行启动第二个节点。
  firstSocket.sendFrame({ bytes: 10485760, elapsedMs: 1600, instantBps: 10485760, avgBps: 12582912, done: true });
  await drainConsumers();
  assert.equal(firstSocket.closed, true);
  assert.equal(alpha.speedPhase, 'idle');
  assert.equal(alpha.speedBps, 12582912);
  assert.equal(browser.speedDone, 1);
  assert.equal(harness.native.sockets.length, 2);
  const secondSocket = harness.native.sockets[1];
  assert.match(secondSocket.url, /id=beta%20HK/);
  assert.equal(beta.speedPhase, 'running');

  // 中途取消立即关闭当前 WebSocket，保留已完成节点结果。
  browser.stopSpeedTest();
  assert.equal(secondSocket.closed, true);
  assert.equal(browser.speedTesting, false);
  assert.equal(beta.speedPhase, 'idle');
  assert.equal(alpha.speedBps, 12582912);
  assert.equal(browser.notice, 'speedStopped');
});

test('下载测速离屏立即取消，速率格式化与超时失败状态映射正确', async t => {
  const { harness, browser, input } = await warmBrowserHarness();
  t.after(() => browser.suspend());
  browser.configure(input);
  await browser.refresh();
  await drainConsumers();

  assert.equal(logic.formatProxySpeed(0), '');
  assert.equal(logic.formatProxySpeed(512), '512 B/s');
  assert.equal(logic.formatProxySpeed(204800), '200 KB/s');
  assert.equal(logic.formatProxySpeed(15.5 * 1024 * 1024), '15.5 MB/s');
  assert.equal(logic.formatProxySpeed(120 * 1024 * 1024), '120 MB/s');
  assert.equal(harness.speedClient.speedTestErrorCode('speedtest_timeout'), -1);
  assert.equal(harness.speedClient.speedTestErrorCode('speedtest_failed'), -2);
  assert.equal(harness.speedClient.parseSpeedTestFrame('not-json'), undefined);

  const main = browser.groups.find(group => group.name === 'Main');
  const alpha = main.allNodes.get('Alpha US');
  browser.speedTest('Main', 'Alpha US');
  await drainConsumers();
  assert.equal(harness.native.sockets.length, 1);
  harness.native.sockets[0].sendFrame({ bytes: 0, elapsedMs: 8000, instantBps: 0, avgBps: 0, done: true, error: 'speedtest_timeout' });
  await drainConsumers();
  assert.equal(alpha.speedBps, -1);
  assert.equal(browser.speedTesting, false);

  // 再次启动后切离代理页，立即中止下载并关闭套接字。
  browser.speedTest('Main', 'Alpha US');
  await drainConsumers();
  assert.equal(harness.native.sockets.length, 2);
  assert.equal(browser.speedTesting, true);
  assert.equal(alpha.speedBps, 0);
  browser.configure({ ...input, visible: false, foreground: true });
  assert.equal(browser.speedTesting, false);
  assert.equal(harness.native.sockets[1].closed, true);
  assert.equal(alpha.speedPhase, 'idle');
  assert.equal(alpha.speedBps, -1);
});

