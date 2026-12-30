import assert from 'node:assert/strict';
import { comparisons, loadView, show, token, viewTree } from './view.mjs';

const pair = comparisons('PendingActions', history);
const accepts = n => n.attrs.enabled !== false && n.attrs.hitTestBehavior !== 'None';
const drain = () => new Promise(resolve => setImmediate(resolve));

function history(rev) {
  const strings = new Map(JSON.parse(show(rev, 'resources/zh_CN/element/string.json')).string.map(x => [x.name, x.value]));
  const tree = viewTree(['Stack', 'Column', 'Row', 'Text', 'Button', 'SymbolGlyph', 'SymbolIcon', 'AppGlyph',
    'LoadingProgress', 'List', 'ListItem', 'DashboardServiceRow', 'Scroll', 'Toggle', 'EditorToolButton', 'EditorMoreButton']);
  const inputs = {
    ...tree.ports, $r: key => strings.get(key.replace(/^app\.string\./, '')) ?? key, uiResourceText: (_, text) => text,
    appAppearance: { palette: { brand: 0xff1060ee }, headerMaterial: () => 'header', fontFamily: 'system' },
    ButtonType: token, ButtonStyleMode: token, HitTestMode: token, Color: token, Alignment: token, HorizontalAlign: token,
    VerticalAlign: token, TextOverflow: token, TextAlign: token, Visibility: token, LengthMetrics: { vp: x => x },
    BarState: token, EdgeEffect: token, ContentClipMode: token, ToggleType: token, CopyOptions: token, WordBreak: token,
    TransitionEffect: token, Placement: token, ClickEffectLevel: token, BlurStyle: token, uiMaterial: { Material: token }
  };
  const load = (path, classes = {}, scope = [], ports = {}) => loadView(rev, path, classes, scope, { ...inputs, ...ports });
  const theme = () => load('components/Theme', {}, ['HEADER_ACTION', 'HeaderActionModifier', 'HEADER_ACTION_SIZE',
    'HEADER_ICON_SIZE', 'HEADER_GAP', 'PAGE_GUTTER']);
  const draw = (owner, method = 'build') => tree.draw(() => owner[method]());
  return { load, theme, draw, strings, one: tree.one, all: tree.all };
}

pair('001', '14a17829', '下载保活进度更新不再附带断开动作，应用内连接栏仍能请求断开', async h => {
  // 截止发布请求和应用内断开调用边界，不代替系统通知渲染、授权或真实 VPN 停止。
  const requests = [];
  let rx = 0;
  const { BackgroundKeep } = h.load('client/BackgroundKeep', { BackgroundKeep: true },
    ['TUN_NAME', 'PROGRESS_WINDOW_BYTES', 'formatBytes', 'DOMAIN', 'TAG'], {
      ...h.load('shared/Runtime', {}, ['APP_ACTION_PARAM', 'APP_ACTION_DISCONNECT']),
      statistics: { getIfaceRxBytes: async () => rx, getIfaceTxBytes: async () => 8 * 1024 ** 2 },
      wantAgent: { OperationType: token, WantAgentFlags: token, getWantAgent: async request => request },
      notificationManager: { SlotType: token, ContentType: token, publish: async request => requests.push(request) },
      hilog: { warn: (...args) => assert.fail(args.join(' ')) }
    });
  const context = { applicationInfo: { name: 'example.synthetic' }, resourceManager: {
    getStringByNameSync: (key, ...args) => h.strings.get(key).replace(/%s/g, () => args.shift())
  } };
  const keep = Object.assign(new BackgroundKeep(), { context, activeChannel: 'dataTransfer', task: { notificationId: 41 } });
  await keep.ensureMainAgent(context);
  for (const mib of [8, 40]) {
    rx = mib * 1024 ** 2;
    await keep.publish();
  }
  assert.deepEqual(requests.map(r => r.template.data.progressValue), [25, 75]);
  assert.deepEqual(requests.map(r => r.content.systemLiveView.text), ['↑ 8.0 MB  ↓ 8.0 MB', '↑ 8.0 MB  ↓ 40 MB']);
  for (const request of requests) {
    assert.equal(request.id, 41);
    assert.equal(request.content.notificationContentType, 'NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW');
    assert.deepEqual(request.wantAgent.wants, [{ bundleName: 'example.synthetic', abilityName: 'EntryAbility' }]);
  }
  const { ConnectionState } = h.load('client/Connection', {}, ['ConnectionState']);
  const { ConnectionBar } = h.load('features/home/ConnectionBar', { ConnectionBar: ['appStyle', 'build', 'connectedLike'] },
    ['BUTTON_SIZE'], { ConnectionState, ...h.load('features/home/HomeRunControls', {}, true) });
  const calls = [];
  const bar = Object.assign(new ConnectionBar(), { context, expanded: false, visible: true, conn: {
    state: ConnectionState.Connected, hostState: 'running', forward: 'running', intent: 'started', tunAttached: true,
    vpnCreated: true, busy: false, disconnect: async ctx => calls.push(ctx), connect: async () => calls.push('connect')
  } });
  h.draw(bar);
  const stop = h.one('Button');
  assert.ok(accepts(stop));
  assert.equal(stop.attrs.accessibilityText, '断开');
  stop.attrs.onClick();
  assert.deepEqual(calls, [context]);
  return requests.map(r => (r.actionButtons ?? []).map(b => [b.title, b.wantAgent.wants[0].parameters.arkclashAction]));
}, [[['断开', 'disconnect']], [['断开', 'disconnect']]], [[], []]);

// 仅在写盘边界挂起，乐观更新、版本递增、失败回滚和重试由历史存储实现完成。
function dashboard(h) {
  let disk = JSON.stringify({ version: 1, revision: 5, cards: ['services', 'exit'], modeCard: true,
    services: [{ id: 'github', visible: true }, { id: 'google', visible: true }], hideIp: false });
  const writes = [];
  const { DashboardSettings } = h.load('features/home/DashboardSettings', { DashboardSettings: true }, [], {
    ...h.load('features/home/DashboardLayout', {}, true), ...h.load('features/home/Services', {}, true),
    withProfileDataLock: (_, job) => job(), profileDataPath: async (_, file) => file, fs: { readText: async () => disk },
    writeTextAsync: (_, text) => new Promise((resolve, reject) => {
      writes.push({ finish() { disk = text; resolve(); }, reject });
    })
  });
  const settings = new DashboardSettings();
  settings.apply(settings.decode(disk));
  settings.ready = true;
  async function settle(success = true) {
    await drain();
    assert.ok(settings.saving && settings.hasDraft);
    assert.equal(writes.length, 1);
    const pending = writes.shift();
    if (success) pending.finish(); else pending.reject(new Error('写盘失败'));
    await drain();
    assert.equal(settings.saving, false);
    assert.equal(settings.hasDraft, !success);
    assert.equal(settings.failure, success ? '' : 'write');
    return JSON.parse(disk);
  }
  return { settings, settle };
}

pair('002', 'a7146f47', '服务显隐和排序写盘时保留完成键，迟到的完成事件不能退出管理', async h => {
  const { settings, settle } = dashboard(h);
  let move;
  const { DashboardServices } = h.load('features/home/DashboardServices', { DashboardServices: ['appStyle', 'manageRows',
    'syncManageRows', 'managing', 'Details', 'SheetHeader', 'enabledIds', 'enabledSlots', 'setVisible', 'move', 'run',
    'manualGeneration'] }, [], {
    ...h.theme(), ...h.load('components/KeyedListSource', { KeyedListSource: true }),
    ...h.load('components/SheetParts', {}, ['SHEET_CARD_RADIUS']), ForEach: (items, body) => items.forEach(body),
    LazyForEach: (source, body) => { source.values().forEach(body); return { onMove: fn => { move = fn; } }; }
  });
  const checks = [];
  const view = Object.assign(new DashboardServices(), { settings, interactive: true, visible: true, details: true,
    conn: { busy: false, modePending: false }, link: { connected: true }, state: { busy: false, run: async ids => checks.push(ids) } });
  const button = label => h.one('Button', n => n.attrs.accessibilityText === label);
  h.draw(view, 'Details');
  button('管理').attrs.onClick();
  assert.equal(view.managing, true);
  const changes = [];
  for (const reorder of [false, true]) {
    h.draw(view, 'Details');
    const done = button('完成');
    assert.ok(accepts(done));
    const toggle = h.one('DashboardServiceRow', n => n.arg.slotId === 'github').arg.onToggle;
    if (reorder) move(1, 0); else toggle(false);
    await drain();
    h.draw(view, 'Details');
    const active = accepts(button('完成'));
    // 在写盘前已发出的回调到达时，原生控件的禁用态不能替代业务保护。
    toggle(true);
    move(0, 2);
    done.attrs.onClick();
    changes.push([active, view.managing]);
    const disk = await settle();
    assert.equal(disk.revision, reorder ? 7 : 6);
    const hidden = { id: 'github', visible: false };
    const shown = { id: 'google', visible: true };
    assert.deepEqual(disk.services.slice(0, 2), reorder ? [shown, hidden] : [hidden, shown]);
    h.draw(view, 'Details');
    if (!view.managing) button('管理').attrs.onClick();
  }
  h.draw(view, 'Details');
  button('完成').attrs.onClick();
  assert.equal(view.managing, false);
  h.draw(view, 'Details');
  button('全部检测').attrs.onClick();
  assert.deepEqual(checks, [settings.services.filter(slot => slot.visible).map(slot => slot.id)]);
  return changes;
}, [[false, false], [false, false]], [[true, true], [true, true]]);

pair('003', 'a7146f47', '隐藏出口地址写入及失败重试期间开关不禁用，反向事件不覆盖草稿', async h => {
  const { settings, settle } = dashboard(h);
  const { DashboardExitDetails } = h.load('features/home/DashboardExitDetails', { DashboardExitDetails: ['appStyle',
    'build', 'checkedAtLabel', 'address', 'country', 'DetailField', 'toggleHide'] }, [], {
    ...h.theme(), ...h.load('features/home/DashboardIpQuality', {}, ['exitIpTypeLabel', 'exitIpQualityLabel'])
  });
  const view = Object.assign(new DashboardExitDetails(), { visible: true, appeared: true, settings,
    probe: { result: { ip: '192.0.2.8', countryCode: '', country: '示例', checkedAt: 10000 } } });
  function toggle(hidden) {
    h.draw(view);
    const control = h.one('Toggle');
    assert.equal(control.arg.isOn, hidden);
    assert.equal(h.one('Button').attrs.enabled, !hidden);
    assert.equal(h.one('Text', n => n.arg === (hidden ? '*****' : '192.0.2.8')).attrs.copyOption, hidden ? 'None' : 'LocalDevice');
    return control;
  }
  const start = toggle(false);
  assert.ok(accepts(start));
  start.attrs.onChange(true);
  await drain();
  const pending = toggle(true);
  start.attrs.onChange(false);
  assert.equal((await settle(false)).hideIp, false);
  const failed = toggle(false);
  start.attrs.onChange(false);
  assert.equal(settings.saving, false);
  const retry = settings.retryDraft();
  await drain();
  const retrying = toggle(true);
  const saved = await settle();
  await retry;
  assert.equal(saved.revision, 6);
  assert.equal(saved.hideIp, true);
  assert.ok(accepts(toggle(true)));
  view.visible = false;
  assert.ok(!accepts(toggle(true)));
  return [pending, failed, retrying].map(accepts);
}, [false, false, false], [true, true, true]);

function menus(h) {
  return h.load('components/HeaderMenu', { HeaderMoreButton: true, MenuSwitch: true },
    ['emptyHeaderMenu', 'resolveMotion', 'HEADER_MENU_TARGET_SPACE', 'headerMenuOptions'], h.theme());
}

pair('004', '37d86f54', '更多菜单在载入中或内容不可用时拒绝迟到的点击，恢复后可开关', h => {
  const { HeaderMoreButton } = menus(h);
  const button = Object.assign(new HeaderMoreButton(), { getUIContext: () => ({}), motionEnabled: false });
  function render(available, busy) {
    Object.assign(button, { available, busy });
    h.draw(button);
    assert.equal(h.all('LoadingProgress').length, Number(busy));
    return h.one('Button');
  }
  const results = [];
  for (const [available, busy] of [[true, true], [false, false]]) {
    const normal = render(true, false);
    assert.ok(accepts(normal));
    normal.attrs.onClick();
    assert.equal(button.menuSwitch.shown, true);
    normal.attrs.bindMenu[2].onDisappear();
    assert.equal(button.menuSwitch.shown, false);
    const pending = render(available, busy);
    normal.attrs.onClick();
    results.push([accepts(pending), button.menuSwitch.shown]);
    button.menuSwitch.close();
  }
  return results;
}, [[true, true], [false, true]], [[false, false], [false, false]]);

pair('005', '60cd34fa', '撤销和重做额度用尽后迟到事件不重发编辑命令，相邻搜索仍可用', h => {
  const menu = menus(h);
  const { SourceCodeEditor } = h.load('components/SourceCodeEditor', { SourceCodeEditor: ['ActionBar', 'ToolBtn',
    'appStyle', 'handleEditorChanged', 'command', 'toggleSearch', 'editorMenu', 'searchOpen', 'extraActions', 'showMeta'] },
  [], { ...menu, ...h.theme(), ...h.load('components/Format', {}, ['formatBytes', 'UNITS']) });
  const { EditorToolButton } = h.load('components/SourceCodeEditor', { EditorToolButton: true }, [],
    h.load('components/SheetParts', {}, ['PRESS_EFFECT', 'pressEffect']));
  const commands = [];
  const dirty = [];
  const editor = Object.assign(new SourceCodeEditor(), { mounted: true, ready: true, editorEnabled: true, reduceMotion: true,
    language: 'yaml', lineCount: 1, byteSize: 10, onDirtyChange: changed => dirty.push(changed),
    useEmbedded: true, ipcServer: { send: message => commands.push(message) } });
  // 每次显式构建工具条，独立按钮按同一标签复用实例并接收本轮参数；不模拟 V2 的刷新调度。
  const tools = new Map();
  function update(undo, redo) {
    editor.handleEditorChanged(undo, undo, redo);
    h.draw(editor, 'ActionBar');
    const buttons = new Map(h.all('Button').map(node => [node.attrs.accessibilityText, node]));
    for (const { arg } of h.all('EditorToolButton')) {
      if (!tools.has(arg.label)) tools.set(arg.label, new EditorToolButton());
      const tool = Object.assign(tools.get(arg.label), arg, { getUIContext: () => ({}) });
      const button = h.draw(tool);
      buttons.set(button.attrs.accessibilityText, button);
    }
    assert.equal(accepts(buttons.get('撤销')), undo);
    assert.equal(accepts(buttons.get('重做')), redo);
    assert.ok(accepts(buttons.get('搜索源码')));
    return buttons;
  }
  update(false, false);
  const undo = update(true, false).get('撤销');
  undo.attrs.onClick();
  const redo = update(false, true).get('重做');
  undo.attrs.onClick();
  redo.attrs.onClick();
  const current = update(true, false);
  redo.attrs.onClick();
  current.get('搜索源码').attrs.onClick();
  assert.equal(editor.searchOpen, true);
  assert.deepEqual(dirty, [false, true, false, true]);
  assert.ok(commands.every(message => message.kind === 'command'));
  return commands.map(message => message.action);
}, ['undo', 'undo', 'redo', 'redo'], ['undo', 'redo']);
