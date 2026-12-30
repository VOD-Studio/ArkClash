import assert from 'node:assert/strict';
import { comparisons, loadView, token, show, viewTree } from './view.mjs';

const pair = comparisons('CardStates', history);
const style = { fontFamily: 'system', palette: { brand: 0xff1060ee, pageBackground: 0xffeeeeee },
  headerMaterial: () => 'header', sheetMaterial: () => 'sheet' };
const primitives = ['Stack', 'Row', 'Column', 'Text', 'AppGlyph', 'SymbolIcon', 'Toggle', 'Button', 'Blank', 'Circle',
  'Shape', 'Path', 'TabPage', 'DashboardCardHeader', 'DashboardLeaf', 'DashboardSparkline', 'ConnectionStatTile',
  'DashboardGroupRow', 'DashboardEditMotion', 'DashboardStatus', 'DashboardSpeed', 'DashboardMiniRate', 'DashboardLiveStatus',
  'DashboardGrip', 'DashboardVpn', 'SkyBloom', 'DashboardCountryBadge', 'FlClashDashboardShadow', 'GestureGroup',
  'LongPressGesture', 'PanGesture'];
function history(rev) {
  const read = file => show(rev, file);
  const strings = new Map(JSON.parse(read('resources/zh_CN/element/string.json')).string.map(x => [`app.string.${x.name}`, x.value]));
  const tree = viewTree(primitives);
  const { all, one } = tree;
  const env = {
    $r: id => strings.get(id) ?? id, appAppearance: style, uiResourceText: (_, value) => value,
    ForEach: (items, body) => items.forEach(body), adaptiveSheet: opts => opts,
    curves: { springMotion: (...args) => args, cubicBezierCurve: (...args) => args },
    Curve: token, PlayMode: token, Alignment: token, ItemAlign: token, HorizontalAlign: token, HitTestMode: token,
    Color: token, FontWeight: token, ButtonType: token, ButtonStyleMode: token, ToggleType: token, TextOverflow: token,
    Visibility: token, FlexAlign: token, GestureMode: token, TransitionEffect: token, SheetSize: token, ScrollSizeMode: token
  };
  function load(file, classes = {}, scope = [], ports = {}) {
    const path = file.includes('/') ? file : `features/home/${file}`;
    return loadView(rev, path, classes, scope, { ...env, ...tree.ports, ...ports });
  }
  const draw = (owner, method = 'build', ...args) => tree.draw(() => owner[method](...args));
  const theme = () => load('components/Theme', {}, ['CARD_PADDING', 'CARD_RADIUS', 'CardModifier', 'DASHBOARD_CARD',
    'HEADER_ACTION_SIZE', 'HeaderActionModifier', 'HEADER_ACTION', 'HEADER_ICON_SIZE', 'TAB_TITLE_SIZE', 'HEADER_GAP',
    'TAB_TITLE_LINE_HEIGHT', 'PAGE_GUTTER', 'TAB_HEADER_HEIGHT', 'dashboardCardShadow']);
  return { load, read, theme, draw, one, all, lib: file => load(file, {}, true) };
}

pair('001', '2d472fe7', '连续开关编辑：标题切换不进入卡片动效事务，卡片隐藏或减弱动态时回正', h => {
  let animated = false;
  const captured = [];
  const ui = {
    animateTo: (_, change) => { animated = true; try { change(); } finally { animated = false; } },
    animateToImmediately: (_, change) => change()
  };
  const { HomePage } = h.load('HomePage', { HomePage: ['menus', 'build', 'setEditing', 'EditableCard', 'Card'] }, [], {
    ...h.lib('DashboardLayout'), UIUtils: { flushUIUpdates() { if (animated) captured.push(h.draw(page).arg.title); } }
  });
  const { DashboardEditMotion } = h.load('DashboardEditMotion', { DashboardEditMotion: true });
  const page = Object.assign(new HomePage(), { editing: false, appeared: true, visible: true, reduceMotion: false,
    settings: { ready: true, saving: false }, getUIContext: () => ui });
  function toggle(editing) {
    const menu = h.draw(page).arg.menus[0].content;
    assert.equal(menu.isEnabled, true);
    menu.action();
    assert.equal(page.editing, editing);
    assert.equal(h.draw(page).arg.title, editing ? '编辑卡片' : '仪表盘');
  }
  for (const id of ['status', 'speed']) {
    toggle(true);
    const card = Object.assign(new DashboardEditMotion(), { getUIContext: () => ui, content: () => page.Card(id) });
    const update = () => {
      Object.assign(card, h.draw(page, 'EditableCard', id).arg);
      card.syncAnimation();
      return h.draw(card).attrs;
    };
    const first = update();
    assert.equal(first.rotate.angle, 0);
    first.onAppear();
    const active = update();
    assert.notEqual(active.rotate.angle, 0);
    assert.ok(active.translate.y > 0);
    page.visible = false;
    assert.equal(update().rotate.angle, 0);
    page.visible = true;
    page.reduceMotion = true;
    assert.equal(update().translate.y, 0);
    page.reduceMotion = false;
    assert.equal(update().rotate.angle, active.rotate.angle);
    toggle(false);
    assert.equal(update().rotate.angle, 0);
    active.onDisAppear();
  }
  page.reduceMotion = true;
  toggle(true); toggle(false);
  return captured;
}, ['编辑卡片', '仪表盘', '编辑卡片', '仪表盘'], []);

pair('002', '37607d57', '编辑时代理组和统计项不进入禁用态，屏蔽按压与迟到的点击，退出后恢复原入口', h => {
  const { DashboardGroupRow } = h.load('DashboardGroupRow', { DashboardGroupRow: true }, ['FAST_DELAY_MS', 'SLOW_DELAY_MS'],
    { ...h.lib('GroupMonogram'), ...h.lib('NodeRegion') });
  const format = h.lib('DashboardFormat');
  const { DashboardConnections } = h.load('DashboardConnections', {
    DashboardConnections: ['appStyle', 'build', 'liveCaption', 'liveTrend']
  }, [], { ...h.theme(), ...format });
  const { ConnectionStatTile } = h.load('DashboardConnections', { ConnectionStatTile: true }, ['MIN_RATE_PEAK'], format);
  const routes = [];
  const group = Object.assign(new DashboardGroupRow(), { groupName: '组', nodeName: '甲', delay: 80,
    onPress: () => routes.push('group') });
  const stats = Object.assign(new DashboardConnections(), { conn: { connected: true }, flow: { down: 1800, samples: [] },
    stats: { live: 2, recent: 7, dns: 120 }, onOpen: target => routes.push(target) });
  const tiles = Array.from({ length: 3 }, () => Object.assign(new ConnectionStatTile(), { getUIContext: () => ({}) }));
  function buttons(interactive) {
    group.interactive = stats.interactive = interactive;
    h.draw(stats);
    const args = h.all('ConnectionStatTile').map(n => n.arg);
    return [group, ...tiles.map((tile, i) => Object.assign(tile, args[i]))].map(view => h.draw(view));
  }
  const normal = buttons(true);
  for (const { attrs } of normal) attrs.onClick();
  assert.deepEqual(routes.splice(0), ['group', 'live', 'recent', 'dns']);
  const edit = buttons(false);
  for (const { attrs } of normal) attrs.onClick();
  const delayed = routes.splice(0);
  for (const [i, node] of edit.entries()) assert.equal(node.attrs.accessibilityText, normal[i].attrs.accessibilityText);
  group.delay = 0;
  stats.conn.connected = false;
  for (const { attrs } of buttons(true)) {
    assert.notEqual(attrs.enabled, false);
    assert.notEqual(attrs.hitTestBehavior, 'None');
    attrs.onClick();
  }
  assert.deepEqual(routes, ['group', 'live', 'recent', 'dns']);
  return { delayed, disabled: edit.filter(n => n.attrs.enabled === false).length,
    shielded: edit.filter(n => n.attrs.hitTestBehavior === 'None' && n.attrs.stateEffect === false).length };
}, { delayed: ['group'], disabled: 4, shielded: 0 }, { delayed: [], disabled: 0, shielded: 4 });

// 输入是分给半宽卡的实际宽度。只算单行全角汉字按一字一 em 所需预算，
// 不推断系统字体字宽、基线、抗锯齿或系统额外扩大的触摸区域。
const fullWidth = (text, scale) => {
  assert.match(text.arg, /^\p{Script=Han}+$/u);
  return Array.from(text.arg).length * text.attrs.fontSize * scale;
};
pair('003', '0593e16a', '窄卡预留完整局域网代理标题和卡内开关；切换期间及编辑时不能重复提交', async h => {
  const { DashboardLanProxy } = h.load('DashboardLanProxy', { DashboardLanProxy: ['appStyle', 'build', 'desired',
    'detail', 'effectiveAllow', 'changing', 'changeAllow'] }, [], h.theme());
  const { DashboardCardHeader } = h.load('DashboardCardHeader', { DashboardCardHeader: true });
  const changes = [];
  const card = Object.assign(new DashboardLanProxy(), { interactive: true, conn: { connected: false,
    changeAllowLan: async allow => { changes.push(allow); } } });
  const { left, right } = h.draw(card).attrs.padding;
  const control = h.one('Toggle');
  const row = control.parent;
  const header = h.draw(Object.assign(new DashboardCardHeader(), h.one('DashboardCardHeader').arg));
  const glyph = h.one('AppGlyph').arg.iconSize;
  const title = h.one('Text');
  assert.ok(title.attrs.layoutWeight > 0 && row.children[0].attrs.layoutWeight > 0);
  assert.equal(control.attrs.accessibilityText, title.arg);
  assert.equal(control.attrs.enabled, true);
  const fits = [[156, 1], [162, 1], [172, 1.2], [179, 1.2], [190, 1.2]].map(([width, scale]) => {
    const end = width - right - (control.attrs.margin?.right ?? 0);
    const start = end - control.attrs.width;
    assert.ok(end <= width && start < end && control.attrs.height > 0);
    return left + glyph + header.arg.space + fullWidth(title, scale) + row.arg.space <= start;
  });
  for (const allow of [true, false]) {
    control.attrs.onChange(allow);
    h.draw(card);
    assert.equal(h.one('Toggle').attrs.enabled, false);
    control.attrs.onChange(!allow);
    await Promise.resolve();
    h.draw(card);
    assert.equal(h.one('Toggle').arg.isOn, allow);
    assert.equal(h.one('Toggle').attrs.enabled, true);
  }
  card.interactive = false;
  h.draw(card);
  assert.equal(h.one('Toggle').attrs.enabled, false);
  h.one('Toggle').attrs.onChange(true);
  assert.deepEqual(changes, [true, false]);
  return fits;
}, [false, false, false, false, true], [true, true, true, true, true]);

pair('004', '36f7af23', '连接中已可见的渐变层覆盖整个背景，断开和再次连接不露出内缩边界', h => {
  const { Connection, ConnectionState } = h.load('client/Connection', { Connection: ['busy', 'connected'] }, ['ConnectionState']);
  const { HomePage } = h.load('HomePage', { HomePage: ['power'] }, [], { ConnectionState });
  const { DashboardSky } = h.load('DashboardSky', { DashboardSky: ['appStyle', 'Glows', 'Layer', 'colors', 'layerOpacity',
    'bloom', 'offBloom', 'shown'] }, ['SKY_HEIGHT', 'MASK_CENTER', 'ENTER_CURVE'], h.lib('DashboardHeroColors'));
  const conn = Object.assign(new Connection(), { coreReady: true, vpnCreated: true, tunAttached: true, forward: 'running' });
  const page = Object.assign(new HomePage(), { conn });
  const sky = new DashboardSky();
  const gaps = [];
  for (const [width, top, motion] of [[320, 72, true], [412, 114, false], [720, 96, true]]) {
    Object.assign(sky, { skyWidth: width, contentTop: top, motionEnabled: motion });
    for (const state of ['Disconnected', 'Connecting', 'Connected', 'Disconnecting', 'Connecting']) {
      conn.state = ConnectionState[state];
      sky.power = page.power();
      const frame = h.draw(sky, 'Glows');
      const [base, glow] = frame.children;
      assert.equal(glow.attrs.opacity > 0, state === 'Connecting' || state === 'Connected');
      assert.equal(glow.attrs.animation.duration > 0, motion);
      // 只检查每个稳定目标矩形。缩放中心取自历史变换；不假定过渡中的帧率与曲线。
      for (const { attrs } of [base, glow]) {
        if (!attrs.opacity) continue;
        assert.equal(attrs.width, '100%');
        const { x = 1, y = 1, centerX = '50%', centerY = attrs.height / 2 } = attrs.scale ?? {};
        assert.equal(centerX, '50%');
        const left = width / 2 * (1 - x);
        const upper = centerY * (1 - y);
        const covers = left <= 0 && upper <= 0 && left + width * x >= width && upper + attrs.height * y >= frame.attrs.height;
        if (!covers) gaps.push(state);
      }
    }
  }
  return gaps;
}, Array(6).fill('Connecting'), []);

pair('005', '0ab74f2b', '代理组卡的可见入口和操作一致，直连、空组可打开，刷新失败即使保留旧行也重试', async h => {
  const { DashboardCardHeader } = h.load('DashboardCardHeader', { DashboardCardHeader: true });
  const rowTypes = h.load('DashboardGroupRow', { DashboardGroupItem: true }, ['DASHBOARD_GROUP_DELAY_MIN_WIDTH']);
  const events = [];
  const { DashboardGroups } = h.load('DashboardGroups', { DashboardGroups: ['appStyle', 'build', 'isDirect', 'hint',
    'refresh', 'syncItems', 'effectiveDelay', 'generation', 'itemPool', 'visibleItems'] },
  ['MAX_ROWS', 'DIRECT_OPACITY', 'GROUP_PLACEHOLDER_HEIGHT', 'GROUP_ROW_HEIGHT'], {
    ...rowTypes, ...h.theme(), ...h.lib('shared/GeneralSettingsModel'),
    getGroupRows: async () => { events.push('retry'); return []; }
  });
  const card = Object.assign(new DashboardGroups(), { visible: true, profileLoaded: true, profileReady: true,
    context: { filesDir: 'synthetic' }, general: { saved: {} }, conn: { coreReady: true },
    onOpenGroup: group => events.push(`open:${group}`) });
  async function press(names, mode, failed = false, interactive = true, loading = false) {
    card.conn.mode = mode;
    Object.assign(card, { rows: undefined, summaryGroups: names, failed, interactive, loading });
    card.syncItems();
    const root = h.draw(card);
    if (names.length && interactive && !failed && mode === 'rule') {
      h.one('DashboardGroupRow').arg.onPress();
      assert.deepEqual(events.splice(0), ['open:甲']);
    }
    h.draw(Object.assign(new DashboardCardHeader(), h.one('DashboardCardHeader').arg));
    const arrow = h.all('AppGlyph').some(n => n.arg.name === 'chevronForward' && n.attrs.visibility === 'Visible');
    root.attrs.onClick();
    await Promise.resolve();
    if (events.includes('retry')) {
      assert.equal(card.failed, false);
      assert.equal(card.loading, false);
      assert.deepEqual(card.visibleItems, []);
    }
    return [arrow, ...events.splice(0)];
  }
  assert.deepEqual(await press(['甲'], 'rule', false, false), [false]);
  assert.deepEqual(await press([], 'rule', true, false), [false]);
  return [await press(['甲'], 'rule'), await press(['甲'], 'direct'), await press([], 'rule'),
    await press([], 'rule', false, true, true), await press([], 'rule', true), await press(['甲'], 'rule', true)];
}, [[false, 'open:'], [false], [false], [false], [false, 'retry'], [false, 'open:']],
[[true, 'open:'], [true, 'open:'], [true, 'open:'], [true, 'open:'], [true, 'retry'], [true, 'retry']]);

function editor(h, methods = [], scope = [], ports = {}) {
  const theme = h.theme();
  const layout = h.lib('DashboardLayout');
  const { DashboardDrag } = h.load('DashboardDrag', { DashboardCardMotion: true, DashboardDrag: true }, [], layout);
  const { HomePage } = h.load('HomePage', { HomePage: ['HomeTitleBar', 'appStyle', 'editCards', 'canEditCards',
    'setEditing', 'scrollBound', 'editing', 'heroHeight', 'browseOffset', 'editOffset', 'loadingSettings', ...methods]
  }, scope, { ...theme, ...layout, ...ports });
  const scrolls = [];
  const page = Object.assign(new HomePage(), {
    appeared: true, visible: true, reduceMotion: true, pageBound: true, insets: { large: false, wide: false },
    scroller: { currentOffset: () => ({ yOffset: 0 }), scrollTo: next => scrolls.push(next) },
    getUIContext: () => ({}), settings: { ready: true, failure: '', saving: false }, drag: new DashboardDrag()
  });
  return { page, theme, layout };
}

pair('006', '514f5ddf', '拖动自动保存和写入失败保留草稿期间，完成键不改宽、移除键不禁用变暗，重复操作不改顺序', async h => {
  const queue = [];
  const { page, layout } = editor(h, ['EditableCard', 'Card', 'saveCards', 'presentCards', 'scheduleJiggle',
    'reorder', 'retrySave', 'savingCards', 'jiggleTimer'], ['PICK_UP_DELAY', 'LIFT_SCALE', 'CARD_RADIUS'], {
    setTimeout: job => queue.push(job), UIUtils: { flushUIUpdates: () => h.draw(page, 'HomeTitleBar') }
  });
  const original = ['vpn', 'connections', 'groups'];
  const reordered = ['connections', 'groups', 'vpn'];
  let disk = JSON.stringify({ version: 1, revision: 3, cards: original, services: [], hideIp: false, modeCard: true });
  // 挂起的是存储边界，保存中、回滚、草稿重试及版本号均由历史 DashboardSettings 处理。
  const writes = [];
  const { DashboardSettings } = h.load('DashboardSettings', { DashboardSettings: true }, [], {
    ...layout, ...h.lib('Services'), withProfileDataLock: (_, fn) => fn(), profileDataPath: async (_, name) => name,
    fs: { readText: async () => disk }, writeTextAsync: (_, text) => new Promise((resolve, reject) => {
      writes.push({ text, finish: () => { disk = text; resolve(); }, reject });
    })
  });
  const store = page.settings = new DashboardSettings();
  store.apply(store.decode(disk));
  store.ready = true;
  page.editing = true;
  page.displayedCards = store.cards;
  const barrier = () => new Promise(resolve => setImmediate(resolve));
  function controls(blocked) {
    h.draw(page, 'HomeTitleBar');
    const done = h.all('Button').find(n => typeof n.arg === 'string');
    h.draw(page, 'EditableCard', 'vpn');
    const remove = h.one('Button');
    const accepts = n => n.attrs.enabled !== false && n.attrs.hitTestBehavior !== 'None';
    assert.equal(accepts(done), !store.saving);
    assert.equal(accepts(remove), !blocked);
    assert.equal(remove.attrs.opacity, 1);
    assert.equal(done.attrs.opacity, 1);
    const padding = done.attrs.padding;
    const width = Math.max(done.attrs.constraintSize.minWidth, padding.left + padding.right + fullWidth(done, 1));
    return { done, remove, width };
  }
  const initial = controls(false);
  // 从拖动已落定的新顺序进入同一个业务回调，不模拟手势识别或触屏轨迹。
  page.reorder(reordered);
  queue.shift()();
  await barrier();
  assert.ok(store.saving && store.hasDraft);
  assert.deepEqual(page.displayedCards, reordered);
  const saving = controls(true);
  for (const { done, remove } of [initial, saving]) {
    done.attrs.onClick();
    remove.attrs.onClick();
    assert.equal(page.editing, true);
  }
  assert.equal(writes.length, 1);
  assert.deepEqual(JSON.parse(writes[0].text).cards, reordered);
  writes[0].reject(new Error('合成写入失败'));
  await barrier();
  assert.ok(!store.saving && store.hasDraft);
  assert.deepEqual(page.displayedCards, original);
  const draft = controls(true);
  draft.remove.attrs.onClick();
  const retry = page.retrySave();
  await barrier();
  assert.equal(writes.length, 2);
  assert.equal(writes[1].text, writes[0].text);
  const retrying = controls(true);
  retrying.remove.attrs.onClick();
  writes[1].finish();
  assert.equal(await retry, true);
  assert.deepEqual(page.displayedCards, reordered);
  assert.deepEqual(JSON.parse(disk).cards, reordered);
  assert.equal(store.revision, 4);
  assert.equal(store.hasDraft, false);
  const settled = controls(false);
  assert.equal(settled.width, initial.width);
  settled.remove.attrs.onClick();
  await barrier();
  assert.equal(writes.length, 3);
  writes[2].finish();
  await barrier();
  assert.deepEqual(JSON.parse(disk).cards, ['connections', 'groups']);
  controls(false).done.attrs.onClick();
  assert.equal(page.editing, false);
  return [saving, draft, retrying].map(({ width, remove }) => [width > initial.width, remove.attrs.enabled === false]);
}, [[true, true], [false, true], [true, true]], [[false, false], [false, false], [false, false]]);

pair('007', 'be2f9dce', '更新入口出现后窄屏保留编辑键整宽，未显示的速率不占标题预算，点击仍可进出编辑', h => {
  const { page, theme } = editor(h, [], [], { UIUtils: { flushUIUpdates: () => h.draw(page, 'HomeTitleBar') } });
  const { DashboardMiniRate } = h.load('DashboardMiniRate', {
    DashboardMiniRate: ['shown', 'label', 'appStyle', 'build']
  }, [], h.lib('DashboardFormat'));
  const { DashboardLiveStatus } = h.load('DashboardLiveStatus', {
    DashboardLiveStatus: ['appStyle', 'build', 'downloads', 'failures', 'noticeCount', 'statusCount', 'expanded']
  }, [], theme);
  const rate = new DashboardMiniRate();
  const status = new DashboardLiveStatus();
  function sample(width, scale, connected, pinned, release) {
    const row = h.draw(page, 'HomeTitleBar');
    const title = h.all('Text')[0];
    const edit = h.all('Button').find(n => n.attrs.accessibilityText === '编辑组件');
    const actions = edit.parent;
    const rateArgs = h.one('DashboardMiniRate').arg;
    const statusArgs = h.one('DashboardLiveStatus').arg;
    const notice = h.draw(Object.assign(status, statusArgs, { updates: { release }, resources: [], conn: { coreReady: true } }));
    const chip = h.draw(Object.assign(rate, rateArgs, { stats: { down: 9.99 * 1024 ** 2 }, pin: { pinned }, conn: { connected } }));
    assert.equal(chip.attrs.opacity > 0, connected && pinned);
    assert.equal(notice.attrs.visibility === 'Visible', Boolean(release));
    assert.equal(h.one('Text').arg, '9.99 MB/s');
    const hidden = chip.attrs.visibility === 'None';
    const reserved = hidden ? 0 : chip.attrs.constraintSize.minWidth;
    // 计算外层 Row 未分配权重的子项先量自然宽时的最低预算。速率仅取声明的下界，
    // 不对拉丁字符估宽；不声称能精确还原系统超约束后的裁剪位置。
    const { left, right } = row.attrs.padding;
    const inner = width - left - right;
    const gap = row.arg.space * (row.children.length - 1);
    const fixed = actions.children.filter(n => n.name === 'Button').map(n => n.attrs.width);
    if (notice.attrs.visibility === 'Visible') fixed.push(notice.attrs.width);
    const actionWidth = fixed.reduce((a, b) => a + b) + actions.arg.space * (fixed.length - 1);
    const minimum = fullWidth(title, scale) + (hidden ? 0 : reserved + title.parent.arg.space);
    const titleStack = title.parent.parent;
    const budget = inner - gap - actionWidth;
    assert.ok(budget > reserved && edit.attrs.width > 0 && edit.attrs.height > 0);
    const allocated = titleStack.attrs.layoutWeight > 0 ? budget : minimum;
    const fits = allocated + gap + actionWidth <= inner;
    assert.notEqual(actions.attrs.hitTestBehavior, 'None');
    edit.attrs.onClick();
    assert.equal(page.editing, true);
    h.draw(page, 'HomeTitleBar');
    const done = h.all('Button').find(n => n.arg === '完成');
    assert.notEqual(done.attrs.hitTestBehavior, 'None');
    done.attrs.onClick();
    assert.equal(page.editing, false);
    return [fits, !connected || !pinned ? reserved === 0 : reserved > 0];
  }
  assert.deepEqual(sample(390, 1, true, true), [true, true]);
  return [sample(320, 1, false, true, { available: true }), sample(320, 1, true, false, { galleryUpdate: true }),
    sample(320, 1, true, true, { available: true }), sample(360, 1.3, true, true, { galleryUpdate: true })];
}, [[false, false], [false, false], [false, true], [false, true]],
[[true, true], [true, true], [true, true], [true, true]]);

// 记录历史绘制器交给画布的几何约束。不计算模糊核或可见像素，只验证阴影外侧区域
// 与裁剪区域是否互斥：旧画布挖空整张圆角卡面后，若外层又只保留同一卡面，交集为空。
function legacyShadow(h, owner, color) {
  const operations = [];
  function record(name) { return (...args) => { operations.push({ name, args }); }; }
  const drawing = {
    Brush: class {
      setAntiAlias = record('抗锯齿');
      setColor = record('颜色');
      setMaskFilter = record('滤镜');
    },
    RoundRect: class {
      constructor(rect, xRadius, yRadius) { Object.assign(this, { rect, xRadius, yRadius }); }
    },
    MaskFilter: { createBlurMaskFilter: (type, sigma) => ({ type, sigma }) }, BlurType: token, ClipOp: token
  };
  const { FlClashDashboardShadow } = h.load('components/FlClashDashboardShadow', { FlClashDashboardShadow: true },
    ['FlClashDashboardShadowLayer', 'FlClashDashboardShadowPainter'], {
      drawing, DrawModifier: class { invalidate = record('刷新'); }, $r: id => ({ id }), resourceManager: { ColorMode: token }
    });
  const resourceManager = { getConfigurationSync: () => ({ colorMode: 'LIGHT' }), getColorSync: color };
  const shadow = Object.assign(new FlClashDashboardShadow(), { getUIContext: () => ({ getHostContext: () => ({ resourceManager }) }) });
  shadow.aboutToAppear();
  const { attrs } = h.draw(shadow);
  assert.equal(attrs.width, '100%');
  assert.equal(attrs.height, '100%');
  const canvas = Object.fromEntries(['save', 'clipRoundRect', 'attachBrush', 'drawRoundRect', 'detachBrush', 'restore']
    .map(key => [key, record(key)]));
  return (width, height, scale) => {
    operations.length = 0;
    const sizeInPixel = { width: width * scale, height: height * scale };
    attrs.drawModifier.drawOverlay({ canvas, size: { width, height }, sizeInPixel });
    const clip = operations.find(op => op.name === 'clipRoundRect');
    const [hole, mode] = clip.args;
    assert.equal(mode, 'DIFFERENCE');
    assert.deepEqual(hole.rect, { left: 0, top: 0, right: sizeInPixel.width, bottom: sizeInPixel.height });
    assert.equal(hole.xRadius, owner.borderRadius * scale);
    assert.equal(hole.yRadius, owner.borderRadius * scale);
    assert.ok(operations.some(op => op.name === 'drawRoundRect' && op.args[0].rect.bottom > sizeInPixel.height));
    return owner.clip !== true;
  };
}

pair('008', 'efc03439', '状态卡的装饰仍限于圆角内，卡面外侧的投影区域不与祖先裁剪互斥', h => {
  const colors = new Map(JSON.parse(h.read('resources/base/element/color.json')).color.map(x => [`app.color.${x.name}`, x.value]));
  const color = id => {
    const hex = colors.get(id);
    assert.match(hex, /^#[0-9a-f]{8}$/i);
    const rgba = Number.parseInt(hex.slice(1), 16);
    assert.ok(rgba >>> 24);
    return rgba;
  };
  const { DashboardStatus } = h.load('DashboardStatus', {
    DashboardStatus: ['build', 'Decoration', 'appearsStarted', 'shouldStop', 'statusText']
  }, [], { ...h.theme(), ...h.lib('HomeRunControls'), ...h.lib('DashboardShapePaths'), ConnectionState: token,
    sheetMaterial: () => 'sheet' });
  const status = Object.assign(new DashboardStatus(), { settings: { hideIp: false }, probe: {}, profileReady: true,
    interactive: true, conn: { connected: true, intent: 'started', state: 'Connected', error: '' } });
  const outer = h.draw(status);
  const decorated = h.all('Stack').find(n => n.attrs.background === status.Decoration);
  assert.equal(decorated.parent, outer);
  const clip = decorated.attrs.clip ? decorated : outer;
  assert.ok(clip.attrs.clip && clip.attrs.borderRadius > 0 && clip.attrs.borderRadius === outer.attrs.borderRadius);
  h.draw(status, 'Decoration');
  assert.ok(h.one('Shape').attrs.offset.y < 0);
  const sizes = [[280, 160, 1], [354, 180, 2.5], [488, 214, 3]];
  if (outer.attrs.background) {
    h.draw(outer.attrs, 'background');
    h.one('FlClashDashboardShadow');
    const outside = legacyShadow(h, outer.attrs, color);
    return sizes.map(args => outside(...args));
  }
  const { shadow } = outer.attrs;
  color(shadow.color);
  assert.ok(shadow.radius > 0 && shadow.offsetY > 0);
  return sizes.map(([, height, scale]) => outer.attrs.clip !== true &&
    (height + shadow.offsetY) * scale > height * scale);
}, [false, false, false], [true, true, true]);
