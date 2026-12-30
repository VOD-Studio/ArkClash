// 只观察真实方法、构建时算出的属性和回调；不模拟 ArkUI 的排版、插值、合成或 HDS 渲染。
import assert from 'node:assert/strict';
import { loadView, token } from './view.mjs';
import { types } from 'node:util';
import { runInNewContext } from 'node:vm';

const probes = [];
function pair(id, sha, file, title, run, before, after) {
  probes.push({ id, sha, file, title, run, before, after });
}

function load(rev, file, { scope = [], classes = {}, ports = {} } = {}) {
  return loadView(rev, file, classes, scope, { ...common, ...ports });
}

// 每次读取 $r 返回一个值相同但身份独立的资源句柄。
const common = {
  $r: id => ({ id }), appAppearance: { isDark: true, palette: { pageBackground: 0xff111111, brand: 0xff886644 } },
  Curve: token, HitTestMode: token, ButtonType: token, Color: token, EdgeEffect: token, Alignment: token,
  HorizontalAlign: token, BarState: token, ScrollDirection: token, LayoutPolicy: token, LayoutSafeAreaType: token,
  LayoutSafeAreaEdge: token, NavigationMode: token, ContentClipMode: token, StickyStyle: token,
  ListItemGroupHeaderFooterStyle: token, ScrollEffectType: token, HdsNavigationTitleMode: token,
  hdsMaterial: { MaterialType: token, MaterialLevel: token }, HEADER_ICON_SIZE: 20, HEADER_ACTION_SIZE: 40,
  SECTION_GAP: 12, PAGE_GUTTER: 16, FLOATING_BAR_INSET: 80, TAB_HEADER_HEIGHT: 56,
  curves: { springMotion: (...x) => x, responsiveSpringMotion: (...x) => x, cubicBezierCurve: (...x) => x }
};
function recorder(...names) {
  const nodes = [];
  const ports = Object.fromEntries(names.map(name => [name, (...args) => {
    const attrs = {};
    nodes.push({ name, args, attrs });
    const api = new Proxy({}, { get: (_, key) => (...values) => {
      if (key === 'children') values[0]();
      else if (key === 'attributeModifier') values[0].applyNormalAttribute(api);
      else attrs[key] = values[0];
      return api;
    } });
    return api;
  }]));
  return { ports, draw(fn) { nodes.length = 0; fn(); return nodes; },
    get: name => nodes.find(x => x.name === name), all: name => nodes.filter(x => x.name === name) };
}

class Effect {
  static IDENTITY = new Effect();
  static get OPACITY() { return this.opacity(0); }
  static opacity(value) { return new Effect({ opacity: value }); }
  static translate(value) { return new Effect({ translate: value }); }
  static scale(value) { return new Effect({ scale: value }); }
  static asymmetric(enter, exit) { return { enter, exit }; }
  constructor(init = {}) { Object.assign(this, init); this.parts = []; }
  animation(timing) { this.timing = timing; return this; }
  combine(part) { this.parts.push(part); return this; }
}
const transition = { TransitionEffect: Effect };
const component = name => `components/${name}`;
const home = name => `features/home/${name}`;
const profile = name => `features/profiles/${name}`;
const proxies = name => `features/proxies/${name}`;

pair('Visual-003', '6df027a8', component('TabPage'), '标题菜单跨边界为普通快照，切页后首末动作仍对应原页', (read, file) => {
  const tree = recorder('HdsNavigation', 'Scroll', 'Column');
  const { TabPage } = read(file, { scope: ['CONTENT_STYLE', 'emptyContent', 'TITLE_BAR_HEIGHT'],
    classes: { TabPage: ['build', 'content', 'topInset'] }, ports: tree.ports });
  const tab = new TabPage();
  const taps = [];
  tab.menus = new Proxy([], {});
  const snapshots = [];
  for (const title of ['首页', '代理', '配置']) {
    tab.title = title;
    tab.menus.splice(0, tab.menus.length, ...['首', '中', '末'].map(item => ({ action: () => taps.push(title + item) })));
    tree.draw(() => tab.build());
    const { menu, title: header } = tree.get('HdsNavigation').attrs.titleBar.content;
    assert.equal(header.mainTitle, title);
    assert.deepEqual(Object.keys(menu.value), ['0', '1', '2']);
    snapshots.push(menu.value);
  }
  for (const items of snapshots) { items[0].action(); items.at(-1).action(); }
  return [snapshots.filter(types.isProxy).length, taps.join('、')];
}, [3, '配置首、配置末、配置首、配置末、配置首、配置末'], [0, '首页首、首页末、代理首、代理末、配置首、配置末']);

pair('Visual-007', '272585b3', home('ConnectionBar'), '重建迷你栏后首次测高不应改变连接按钮容器水平起点（vp）', (read, file) => {
  const tree = recorder('Row', 'Stack', 'Button', 'LoadingProgress', 'SymbolGlyph');
  const { ConnectionBar } = read(file, { scope: ['BUTTON_SIZE'],
    classes: { ConnectionBar: ['build', 'barHeight', 'appStyle', 'connectedLike'] },
    ports: { ...tree.ports, ...read(home('HomeRunControls'), { scope: true }), ConnectionState: token } });
  return [48, 60, 72].map((height, index) => {
    const bar = new ConnectionBar();
    bar.conn = { state: 'Disconnected', intent: 'stopped', busy: index === 1 };
    bar.expanded = false;
    const draw = () => tree.draw(() => bar.build())[0].attrs;
    const first = draw();
    first.onAreaChange?.({}, { height });
    const next = draw();
    assert.equal(tree.get('Button').attrs.width, tree.get('Button').attrs.height);
    return (next.padding?.left ?? 0) - (first.padding?.left ?? 0);
  });
}, [4, 10, 16], [0, 0, 0]);

pair('Visual-013', 'd0f12d75', 'features/tools/ConnectionsPage', '前进与返回两方向的入场和退场透明度时间窗重叠毫秒数', (read, file) => {
  const { ConnectionsPage } = read(file, { scope: ['menuLevelTransition'],
    classes: { ConnectionsPage: ['rootTransition', 'submenuTransition'] }, ports: transition });
  const { rootTransition: a, submenuTransition: b } = new ConnectionsPage();
  return [[a, b], [b, a]].map(([from, to]) => {
    const outgoing = from.exit ?? from;
    const incoming = to.enter ?? to;
    for (const effect of [outgoing, incoming]) assert.ok([effect, ...effect.parts].some(x => x.opacity === 0));
    const end = (outgoing.timing.delay ?? 0) + outgoing.timing.duration;
    return Math.max(0, end - (incoming.timing.delay ?? 0));
  });
}, [180, 180], [0, 0]);

pair('Visual-016', 'e2f307b8', profile('ScriptEditorPage'), '新建时标题不等就绪；系统浅色、应用深色时首个 Web 打开请求按应用主题并携带顶部避让', async (read, file) => {
  const tree = recorder('DestinationTitle', 'Stack', 'Column');
  const appearance = read(component('AppearancePalette'), { scope: true });
  const { AppearanceState } = read(component('AppearanceState'), { scope: ['resolvesDark', 'APPEARANCE_SWATCHES'],
    classes: { AppearanceState: ['dark', 'config', 'isDark', 'seed', 'systemSeed'], AppearanceSettings: true }, ports: appearance });
  const appAppearance = new AppearanceState();
  appAppearance.config.mode = 'dark';
  assert.equal(appAppearance.dark, false);
  assert.equal(appAppearance.isDark, true);
  appAppearance.palette = appearance.appearancePalette(appAppearance.seed, appAppearance.isDark, false, 'vivid');
  const { ScriptEditorPage } = read(file, { classes: { ScriptEditorPage: ['HeaderTitle', 'startEditor', 'editorAppearance',
    'clearRevealTimer', 'revealTimer', 'webStarted', 'webGeneration', 'ready', 'appStyle', 'fontSizes', 'fontIndex',
    'wrapLines', 'scriptName', 'loaded', 'initialSource', 'viewportInset', 'aboutToDisappear'] },
    ports: { ...tree.ports, ...appearance, appAppearance, i18n: { System: { getSystemLanguage: () => 'zh' } } } });
  const { EditorViewport } = read(profile('EditorViewport'), { classes: { EditorViewport: true },
    scope: ['emptyEditorViewport'], ports: tree.ports });
  const page = new ScriptEditorPage();
  page.mounted = true;
  const labels = ['', 'existing'].map(id => {
    page.scriptId = id;
    return tree.draw(() => page.HeaderTitle())[0].args[0].titleText.id;
  });
  assert.equal(labels[1], 'app.string.script_title');
  page.scriptId = '';
  const view = new EditorViewport();
  view.onInsetChange = inset => { page.viewportInset = inset; };
  tree.draw(() => view.build());
  const [outer, inner] = tree.all('Stack');
  outer.attrs.onSizeChange({}, { height: 596 });
  inner.attrs.onSizeChange({}, { height: 708 });
  let opening;
  page.web = { runJavaScriptExt: async script => {
    runInNewContext(script, { window: { arkScriptEditor: { open(text, options) { opening = options; } } } });
    return { getBoolean: () => true };
  } };
  try {
    await page.startEditor();
    assert.equal(page.ready, true);
    return [labels[0], opening.dark ?? null, opening.topInset ?? null];
  } finally { page.aboutToDisappear(); }
}, ['app.string.script_title', false, null], ['app.string.script_unnamed', true, 112]);

pair('Visual-033', '78c22977', component('ScrollDestination'), '操作键初挂、展开搜索、恢复操作键时实际选择的入场延迟（ms）', (read, file) => {
  const tree = recorder('Row', 'Button', 'AppGlyph');
  const { DestinationToolbar } = read(file, { scope: ['emptyActions', 'SPLIT_OFFSET', 'SPLIT_IN', 'SPLIT_OUT', 'ACTIONS_TRANSITION'],
    classes: { DestinationToolbar: ['build', 'motionReady', 'actions', 'heading'] },
    ports: { ...tree.ports, ...transition, uiResourceText: (_, value) => value } });
  const toolbar = new DestinationToolbar();
  toolbar.search = { active: false, closeLabel: '关闭' };
  toolbar.appStyle = { headerMaterial: () => 'header' };
  toolbar.getUIContext = () => ({});
  return [false, true, false].map((active, i) => {
    toolbar.search.active = active;
    const nodes = tree.draw(() => toolbar.build());
    const effect = nodes.find(n => n.attrs.transition).attrs.transition;
    if (i === 0) nodes[0].attrs.onAppear?.();
    return effect === Effect.IDENTITY ? 0 : effect.enter.timing.delay;
  });
}, [190, 100, 190], [0, 100, 190]);

pair('Visual-037', 'bf225b9d', component('InlineExpand'), '收起时替换内容，重开及中途再改高度后立即反向，外层目标高度跟随新内容并归零', (read, file) => {
  const tree = recorder('Scroll', 'Column');
  const { InlineExpand } = read(file, { scope: ['INLINE_EXPAND_CURVE', 'INLINE_EXPAND_FRAME_RATE', 'COLLAPSE_LOCK_FRAME_MS'],
    classes: { InlineExpand: true }, ports: tree.ports });
  const panel = new InlineExpand();
  panel.aboutToAppear?.();
  const draw = () => tree.draw(() => panel.build());
  const measure = height => draw().find(node => node.attrs.onSizeChange).attrs.onSizeChange({}, { height });
  const change = expanded => { panel.expanded = expanded; panel.onExpandedChange(); };
  const target = () => draw()[0].attrs.inlineExpandHeight;
  try {
    measure(72);
    change(true);
    assert.equal(target(), 72);
    change(false);
    draw()[0].attrs.animation.onFinish?.();
    assert.equal(target(), 0);
    measure(156);
    change(true);
    const first = target();
    measure(192);
    const changed = target();
    change(false);
    return [first, changed, target()];
  } finally { panel.aboutToDisappear?.(); }
}, [72, 72, 0], [156, 192, 0]);

pair('Visual-054', '330125cc', component('HeaderMenu'), '不同锚点入场时独立缩放修饰器最大横纵差（百分点），退出保持等比', (read, file) => {
  const { menuTransition } = read(file, { scope: ['MENU_ENTER_OPACITY_MS', 'MENU_EXIT_OPACITY_MS', 'MENU_EXIT_SCALE_MS',
    'menuTransition'], ports: transition });
  assert.equal(menuTransition(false), Effect.IDENTITY);
  return [['90%', 0], [0, '100%']].map(([x, y]) => {
    const { enter, exit } = menuTransition(true, x, y);
    const scales = enter.parts.filter(part => part.scale);
    assert.ok(scales.length && exit.parts.some(part => part.scale && part.scale.x === part.scale.y));
    for (const { scale } of scales) assert.deepEqual([scale.centerX, scale.centerY], [x, y]);
    return Math.round(Math.max(...scales.map(({ scale }) => Math.abs(scale.x - scale.y))) * 100);
  });
}, [55, 55], [5, 5]);

for (const sha of ['363c0c1f', '9a8e3499']) {
  pair('Visual-068', sha, component('TieredMenu'), '触发二级与返回时一级行有效不透明度：窄屏弱化不消失，宽屏不变', (read, file) => {
    const tree = recorder('Column', 'TieredMenuLine');
    const { TieredMenu } = read(file, { scope: ['PAD', 'MENU_SURFACE', 'MenuSurface'], classes: { TieredMenu: true },
      ports: { ...tree.ports, HEADER_MENU_WIDTH: 236, HEADER_MENU_RADIUS: 20, ShadowStyle: token,
        appAppearance: { glass: 'none' }, windowInsets: () => ({ wide: false }), ForEach: (items, render) => items.forEach(render) } });
    return [false, true].flatMap(wide => {
      const menu = new TieredMenu();
      menu.insets.wide = wide;
      menu.motionEnabled = false;
      menu.rows = [{ key: 'sort', label: '排序', options: [{ key: 'name', label: '名称' }] }, { key: 'reset', label: '重置' }];
      const draw = () => {
        tree.draw(() => menu.PrimaryPanel());
        const row = tree.all('TieredMenuLine')[1];
        return (tree.get('Column').attrs.opacity ?? 1) * (row.attrs.opacity ?? 1);
      };
      assert.equal(draw(), 1);
      tree.get('TieredMenuLine').args[0].onTap();
      assert.equal(menu.showingOptions, true);
      const active = draw();
      tree.get('TieredMenuLine').args[0].onTap();
      assert.equal(menu.showingOptions, false);
      return [active, draw()];
    });
  }, [0, 1, 1, 1], [0.45, 1, 1, 1]);
}

pair('Visual-077', 'b7a2e3ad', home('DashboardSky'), '滚出首屏、继续远滚和回滚时仍请求漂移动画的色晕数；减弱动态始终暂停', read => {
  const tree = recorder('Stack', 'DashboardSky', 'TabPage', 'SkyBloom');
  const scroll = read(home('DashboardParallax'), { scope: ['PARALLAX_RANGE', 'PARALLAX_SHIFT', 'parallaxProgress', 'parallaxShift'],
    classes: { HeroScrollState: true } });
  const { HomePage } = read(home('HomePage'), { scope: ['HERO_SCROLL_LIMIT', 'HERO_PIN_MARGIN', 'PAGE_ID'],
    classes: { HomePage: ['build', 'trackScroll', 'heroScroll', 'heroHeight'] }, ports: { ...tree.ports, ...scroll, heroPin: {} } });
  const { DashboardSky } = read(home('DashboardSky'), { scope: ['SKY_HEIGHT'],
    classes: { DashboardSky: ['appStyle', 'Layer', 'colors', 'bloom', 'bloomsActive', 'layerOpacity'] },
    ports: { Stack: tree.ports.Stack, SkyBloom: tree.ports.SkyBloom, ...read(home('DashboardHeroColors'), { scope: true }) } });
  const page = Object.assign(new HomePage(), { visible: true, topInset: 24, pageWidth: 390, link: { power: 'on' } });
  const sky = new DashboardSky();
  const count = (offset, reduced) => {
    page.reduceMotion = reduced;
    tree.draw(() => page.build());
    tree.get('TabPage').args[0].onScrollOffset(offset);
    tree.draw(() => page.build());
    Object.assign(sky, tree.get('DashboardSky').args[0]);
    tree.draw(() => sky.Layer(true));
    return tree.all('SkyBloom').filter(node => node.args[0].active).length;
  };
  assert.equal(count(0, true), 0);
  return [0, 245, 800, 30].map(offset => count(offset, false));
}, [5, 5, 5, 5], [5, 0, 0, 5]);

class RectShape {
  constructor(rect) { Object.assign(this, rect); }
  offset(pos) { this.position = pos; return this; }
}
class ComponentContent {
  constructor(ui, builder, slot) { this.slot = slot; this.disposed = false; }
  update(slot) { this.slot = slot; }
  dispose() { this.disposed = true; }
}
function groups(read, file) {
  const tree = recorder('List', 'ListItemGroup', 'Column', 'Stack', 'ProxyGroupHeader');
  const metrics = read(proxies('ProxyMetrics'), { scope: true });
  const { ProxyGroupReveal } = read(proxies('ProxyView'), { classes: { ProxyGroupReveal: true } });
  const { ProxyGroupList, ProxyHeaderHost } = read(file, { classes: { ProxyGroupList: true, ProxyGroupClip: true,
    ProxyGroupShadow: true, ProxyHeaderSlot: true, ProxyHeaderEnv: true, ProxyHeaderHost: true }, scope: ['proxyHeaderSlot'],
    ports: { ...tree.ports, ...transition, ...metrics, RectShape, ComponentContent, wrapBuilder: fn => fn,
      LazyForEach: (data, render) => data.forEach(render), UIUtils: { applySync: fn => fn() } } });
  const list = new ProxyGroupList();
  const group = { key: 'local', name: 'local', profile: 'A', expanded: true, rowCount: 32, rows: [], reveal: new ProxyGroupReveal() };
  list.browser = { groups: [group], source: [group], query: '', toggleGroup: () => { group.expanded = !group.expanded; } };
  list.active = true;
  list.contentInset = 72;
  list.scroller = { currentOffset: () => ({ yOffset: 320 }), scrollTo: args => { list.lastOffset = args.yOffset; } };
  list.getUIContext = () => ({ getHostContext: () => ({}), isFollowingSystemFontScale: () => false,
    animateToImmediately: (_, fn) => fn() });
  list.aboutToAppear();
  const draw = () => {
    tree.draw(() => list.build());
    return tree.get('ListItemGroup');
  };
  draw();
  const { onAreaChange, onAppear } = tree.get('List').attrs;
  onAreaChange({}, { globalPosition: { y: 12 } });
  onAppear();
  const move = y => {
    draw().attrs.onAreaChange({}, { globalPosition: { y }, width: 340, height: 1936 });
    return draw();
  };
  return { list, group, draw, move, ProxyHeaderHost, tree };
}

pair('Proxies-019', '2138526d', proxies('ProxyGroupList'), '分组越过吸顶线再返回时，额外裁切的上边界与滚过高度一致且不丢组尾（vp）', (read, file) => {
  const { move } = groups(read, file);
  return [112, 84, 51, -145, 88].map(y => {
    const shape = move(y).attrs.clipShape;
    const crop = shape?.position?.y ?? 0;
    if (crop > 0) assert.deepEqual([shape.width, shape.height + crop], [340, 1936]);
    return crop;
  });
}, [0, 0, 0, 0, 0], [0, 0, 33, 229, 0]);

pair('Proxies-021', 'dc9013be', proxies('ProxyGroupList'), '滚动往返时交付给分组的标题实例或构建回调身份数；同键替换后内容更新、移除释放', (read, file) => {
  const { list, group, draw, move } = groups(read, file);
  const headers = [66, 42, -150, 33, 91].map(y => {
    const input = move(y).args[0];
    const handle = input.headerComponent ?? input.header;
    assert.ok(handle);
    return handle;
  });
  const replacement = { ...group, chain: 'other' };
  list.browser.groups = list.browser.source = [replacement];
  list.retireGroups();
  const current = draw().args[0];
  if (current.headerComponent) {
    assert.equal(current.headerComponent, headers[0]);
    assert.equal(current.headerComponent.slot.group, replacement);
  }
  list.browser.groups = [];
  list.retireGroups();
  if (current.headerComponent) assert.equal(current.headerComponent.disposed, true);
  return new Set(headers).size;
}, 5, 1);

pair('Proxies-023', 'd070385b', proxies('ProxyGroupList'), '视口未上报高度时标题遮挡能否覆盖顶部间距；长组滚入后收起时旧裁切偏移及浮起状态', (read, file) => {
  const { list, group, move, tree, ProxyHeaderHost } = groups(read, file);
  const { headerComponent } = move(-115).args[0];
  const host = Object.assign(new ProxyHeaderHost(), { slot: headerComponent.slot });
  tree.draw(() => host.build());
  const mask = tree.get('Column').attrs;
  const covers = mask.position.y <= -list.contentInset && mask.position.y + mask.height >= 0;
  const rows = Array.from({ length: 32 }, (_, i) => ({ key: `${i}`, columns: 1, heading: '', first: i === 0, last: i === 31 }));
  group.rows = { values: () => rows };
  group.nodes = rows;
  list.motionEnabled = true;
  list.viewportHeight = 612;
  list.toggleGroup(group);
  assert.equal(group.expanded, false);
  assert.equal(list.lastOffset, 121);
  assert.equal(group.reveal.firstRow, 3);
  assert.equal(group.reveal.crop, 17);
  assert.equal(group.reveal.rows[0], rows[3]);
  assert.ok(group.reveal.rows.length < rows.length && group.reveal.fullExtent >= 468);
  list.finishReveal(true);
  group.rows = [];
  const crop = tree.draw(() => list.build()).find(x => x.name === 'ListItemGroup').attrs.clipShape?.position?.y ?? 0;
  return [covers, crop, group.floating, group.lift];
}, [false, 199, 1, 1], [true, 0, 0, 0]);

pair('Proxies-047', 'b0b57986', proxies('ProxiesPage'), '排序、分栏、节点过滤改变时相同标题传入的资源句柄身份数', (read, file) => {
  const tree = recorder('Column', 'TabPage', 'ProxyNodeMenu');
  const { ProxiesPage } = read(file, { scope: ['PROXIES_TITLE'], classes: { ProxiesPage: ['appStyle', 'build'] }, ports: tree.ports });
  const page = Object.assign(new ProxiesPage(), { browser: { groups: ['group'] }, rightScroller: {} });
  const titles = new Set();
  for (const change of [{ split: false }, { sort: 'delay' }, { split: true }, { hideTimeout: true }]) {
    Object.assign(page.browser, change);
    tree.draw(() => page.build());
    const params = tree.get('TabPage').args[0];
    assert.equal(params.title.id, 'app.string.tab_proxies');
    assert.equal(params.secondaryScroller, page.browser.split ? page.rightScroller : undefined);
    titles.add(params.title);
  }
  return titles.size;
}, 4, 1);

for (const [index, { id, sha, file, title, run, before, after }] of probes.entries()) {
  const key = `OldMenus-${String(index + 1).padStart(3, '0')}`;
  const exercise = revision => run((name, options) => load(revision, name, options), file);
  const bad = await exercise(`${sha}^`);
  const good = await exercise(sha);
  assert.deepEqual(bad, before, `${key} ${id} 旧版差异与记录不符`);
  assert.notDeepEqual(bad, after, `${key} ${id} 未复现`);
  assert.deepEqual(good, after, `${key} ${id} 修复版不符合预期`);
  const diff = `旧版 ${JSON.stringify(bad)}，修复后 ${JSON.stringify(good)}`;
  console.log(`${key} ${id} ${sha} ${title}：${diff}`);
}
