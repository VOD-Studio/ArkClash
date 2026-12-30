import assert from 'node:assert/strict';
import { isDeepStrictEqual } from 'node:util';

import { comparisons, loadView, token, viewTree } from './view.mjs';
const pair = comparisons('LegacyTabs');
const enums = Object.fromEntries(['Alignment', 'BarPosition', 'BarState', 'ButtonRole', 'ButtonStyleMode', 'ButtonType',
  'Color', 'ContentClipMode', 'EdgeEffect', 'FlexAlign', 'FontWeight', 'GestureMode', 'HdsNavigationTitleMode',
  'HorizontalAlign', 'InputType', 'ItemAlign', 'LayoutPolicy', 'LayoutSafeAreaEdge', 'LayoutSafeAreaType',
  'NavigationMode', 'Placement', 'SafeAreaType', 'ScrollEffectType', 'ScrollSource', 'ScrollSizeMode', 'SheetSize',
  'SheetType', 'SubMenuExpandingMode', 'TextOverflow', 'TransitionEffect', 'VerticalAlign', 'Visibility'].map(k => [k, token]));
function load(rev, file, classes, scope, ports = {}) {
  return loadView(rev, file, classes, scope, { ...enums, $r: key => key, LengthMetrics: { vp: n => n },
    ForEach: (items, fn) => items.forEach(fn), ...ports });
}
function recorder(...extra) {
  const tree = viewTree(['Button', 'Column', 'Row', 'Stack', 'List', 'ListItem', 'Scroll', 'Text', 'Blank',
    'SymbolGlyph', 'SymbolIcon', 'AppGlyph', 'Divider', ...extra]);
  tree.ports.appAppearance = { palette: {}, glass: 'none', headerMaterial: () => 'header',
    sheetMaterial: () => 'sheet', regularMaterial: () => 'regular' };
  return tree;
}
function theme(rev) {
  return load(rev, 'components/Theme', { HeaderActionModifier: true, CardModifier: true }, ['PAGE_GUTTER',
    'HEADER_GAP', 'HEADER_ACTION_SIZE', 'HEADER_ICON_SIZE', 'HEADER_ACTION', 'TAB_HEADER_HEIGHT', 'TAB_TITLE_SIZE',
    'TAB_TITLE_LINE_HEIGHT', 'SECTION_GAP', 'FLOATING_BAR_INSET', 'DASHBOARD_CARD', 'TITLE_CONTENT_STYLE',
    'HDS_NO_GLASS', 'hdsGlass', 'immersiveTitleStyle'], { hdsMaterial: { MaterialType: token } });
}

pair('001', 'c717f33c', '脚本页转场容器顶部留白归零，标题及添加入口仍避让一次（vp）', rev => {
  const tree = recorder('Navigation', 'HdsTabs', 'TabContent', 'DashboardTab', 'ProxiesPage', 'ProfilesPage', 'ToolsPage',
    'ProfileImportSheet', 'ScriptsPage', 'tabBar', 'NavDestination', 'DestinationTitle', 'EmptyState', 'Menu', 'MenuItem', 'TextInput');
  const ports = { ...tree.ports, ...theme(rev), ToolRoute: token };
  const { Index } = load(rev, 'pages/Index', { Index: ['build', 'Routes', 'Backdrop', 'ProfilePicker', 'InstallSheet',
    'ProxyPicker', 'activeProfile', 'topInset', 'floatingStyle', 'openScriptEditor', 'appStyle'] }, ['Tab'], ports);
  const { ScriptsPage } = load(rev, 'features/profiles/ScriptsPage', { ScriptsPage: ['build', 'HeaderTitle',
    'HeaderMenus', 'AddMenu', 'UrlSheet', 'DeleteSheet', 'appStyle', 'urlDraft', 'urlError', 'affected'] }, [], ports);
  const pushed = [];
  const index = Object.assign(new Index(), { profiles: { active: () => undefined }, conn: {}, scrollers: [],
    stack: { pushPath: route => pushed.push(route) }, getUIContext: () => ({ px2vp: px => px / 3 }) });
  return [0, 102, 141, 0].map(top => {
    index.insets = { top, bottom: 60 };
    tree.draw(() => index.build());
    const nav = tree.one('Navigation').attrs;
    const gap = nav.safeAreaPadding?.top ?? 0;
    if (top && gap === 0) assert.deepEqual(nav.ignoreLayoutSafeArea, [['SYSTEM'], ['TOP']]);
    const route = tree.draw(() => nav.navDestination.call(index, 'Scripts', {}));
    const page = Object.assign(new ScriptsPage(), route.arg, { snapshot: { scripts: [] } });
    const destination = tree.draw(() => page.build()).attrs;
    assert.equal(gap + (destination.padding?.top ?? 0), top / 3);
    const title = tree.draw(() => destination.title[0].call(page));
    assert.equal(title.arg.titleText, 'app.string.script_title');
    tree.draw(() => destination.menus.call(page));
    const add = tree.one('Button').attrs;
    assert.equal(add.enabled, true);
    assert.equal(add.height, 40);
    tree.draw(() => add.bindMenu.call(page));
    tree.one('MenuItem', n => n.arg.content === 'app.string.script_new').attrs.onClick();
    assert.deepEqual(pushed.pop(), { name: 'ScriptEditor', param: { id: '' } });
    return gap;
  });
}, [0, 34, 47, 0], [0, 0, 0, 0]);

function tabPage(rev, tree, inputs = {}) {
  const resources = load(rev, 'components/ResourceText', {}, ['uiResourceText']);
  const { TabPage } = load(rev, 'components/TabPage', { TabPage: true }, ['DIRECTION_THRESHOLD', 'emptyContent'],
    { ...tree.ports, ...theme(rev), ...resources, ...inputs });
  return Object.assign(new TabPage(), { getUIContext: () => ({}), scroller: { currentOffset: () => ({ yOffset: 0 }) } });
}

pair('002', 'cfb45283', '列表、普通滚动、代理空态与选择器相对非空代理正文的首项偏移（vp）', rev => {
  const tree = recorder('HdsNavigation', 'EmptyState', 'ProxyGroupList', 'ProxyToolbar', 'ProxyTabs');
  const tab = tabPage(rev, tree);
  const style = theme(rev);
  const { ProxiesPage } = load(rev, 'features/proxies/ProxiesPage', { ProxiesPage: ['pageContent', 'motionEnabled',
    'emptyContent', 'appStyle'] }, [], { ...tree.ports, ...style });
  const proxy = Object.assign(new ProxiesPage(), { profileId: '', browser: { groups: [] }, scroller: tab.scroller });
  return [0, 36, 51].map(top => {
    tab.topInset = proxy.topInset = top;
    const offsets = [false, true].map(list => {
      const changes = [];
      tab.listMode = list;
      tab.content = () => tree.ports.Text('首项');
      tab.onScrollDirection = down => changes.push(down);
      const nav = tree.draw(() => tab.build());
      assert.equal(nav.attrs.titleBar.avoidLayoutSafeArea, true);
      assert.equal(tree.one('Text').arg, '首项');
      const scroll = tree.one(list ? 'List' : 'Scroll').attrs;
      for (const delta of [24, -24]) scroll.onWillScroll(...(list ? [] : [0]), delta, undefined, 'DRAG');
      assert.deepEqual(changes, [true, false]);
      return list ? scroll.contentStartOffset : tree.one('Column').attrs.padding.top;
    });
    for (const picker of [false, true]) {
      proxy.pickerMode = picker;
      proxy.browser.groups = [];
      tree.draw(() => proxy.pageContent());
      assert.equal(tree.one('EmptyState').arg.title, 'app.string.home_no_profile');
      const empty = tree.one('List').attrs;
      proxy.browser.groups = [{}];
      tree.draw(() => proxy.pageContent());
      const inset = tree.one(picker ? 'ProxyTabs' : 'ProxyGroupList').arg.contentInset;
      if (!picker) {
        assert.equal(inset, top + style.TAB_HEADER_HEIGHT);
        offsets.forEach((y, i) => { offsets[i] = y - inset; });
      }
      offsets.push(empty.safeAreaPadding.top + empty.contentStartOffset - inset);
    }
    return offsets;
  });
}, Array(3).fill([12, 12, 12, 12]), Array(3).fill([0, 0, 0, 0]));

// 只观察用户打开后组件交出的滚动尺寸策略和实际生命周期回调；不合成拖动帧或推断原生裁剪结果。
function dashboard(rev) {
  const tree = recorder('HomePage', 'NodeSheet', 'ProfileDetailsSheet', 'ProfileImportSheet');
  const { DashboardTab } = load(rev, 'pages/DashboardTab', { DashboardTab: ['build', 'activeProfile', 'Nodes', 'Details',
    'Import', 'appStyle', 'latencyRevision', 'detailShown', 'nodeShown', 'addShown', 'adding'] }, [], tree.ports);
  const item = { id: 'local', name: '本地', state: {} };
  const page = Object.assign(new DashboardTab(), { visible: true, conn: {}, store: { active: () => item, ready: true } });
  const open = launch => {
    tree.draw(() => page.build());
    launch(tree.one('HomePage').arg);
    tree.draw(() => page.build());
    const [, build, options] = tree.one('Column', n => n.attrs.bindSheet[0] === true).attrs.bindSheet;
    const content = tree.draw(() => build.call(page));
    return { options, content };
  };
  return { open, page, item };
}

pair('003', '3c7a774c', '首页打开配置详情及分组，两种跨档抽屉返回的内容尺寸策略', rev => {
  const { open, page, item } = dashboard(rev);
  const detail = open(home => home.onOpenProfile());
  assert.deepEqual(detail.options.detents, ['MEDIUM', 'LARGE']);
  assert.equal(detail.content.arg.item, item);
  assert.equal(detail.content.arg.visible, true);
  page.detailShown = false;
  detail.options.onDisappear();
  assert.equal(page.detailItem, undefined);
  const group = open(home => home.onOpenNodes('分组甲'));
  assert.deepEqual(group.options.detents, ['76%', 'LARGE']);
  assert.equal(group.content.arg.initialGroup, '分组甲');
  group.content.arg.onClose();
  assert.equal(page.nodeShown, false);
  group.options.onDisappear();
  assert.equal(page.latencyRevision, 1);
  return [detail, group].map(sheet => sheet.options.scrollSizeMode ?? null);
}, [null, null], ['CONTINUOUS', 'CONTINUOUS']);

pair('004', '0dafc064', '首页单档导入抽屉在忙碌及解锁时的滚动尺寸策略与退出保护', rev => {
  const { open, page } = dashboard(rev);
  const { content, options } = open(home => home.onAddProfile());
  assert.equal(options.height, 'LARGE');
  assert.equal(options.detents, undefined);
  for (const busy of [true, false]) {
    content.arg.onBusy(busy);
    let dismissed = 0;
    options.onWillDismiss({ dismiss: () => dismissed++ });
    assert.equal(dismissed, busy ? 0 : 1);
    content.arg.onClose();
    assert.equal(page.addShown, busy);
  }
  return options.scrollSizeMode ?? null;
}, null, 'CONTINUOUS');

pair('005', '0dafc064', '同一抽屉在长许可列表、短声明与返回长列表时的滚动尺寸策略', rev => {
  const tree = recorder('ScrollDestination', 'SettingsSection', 'Image', 'ListRow');
  const { AboutPage } = load(rev, 'features/tools/AboutPage', { AboutPage: ['build', 'appStyle', 'heroTip',
    'HeroSection', 'LegalRows', 'Rule', 'openSheet', 'SheetBody'] }, ['PAGE_GUTTER'], { ...tree.ports, ...theme(rev) });
  const page = Object.assign(new AboutPage(), { ossItems: Array.from({ length: 40 }, (_, i) =>
    ({ name: `包${i}`, license: 'MIT', url: '' })) });
  return ['oss_components', 'disclaimer', 'oss_components'].map(key => {
    tree.draw(() => page.LegalRows());
    tree.one('ListRow', row => row.arg.title === `app.string.about_${key}`).arg.onTap();
    tree.draw(() => page.build());
    const [open, build, options] = tree.one('Scroll').attrs.bindSheet;
    assert.equal(open, true);
    tree.draw(() => build.call(page));
    if (key === 'disclaimer') {
      assert.equal(options.height, 'FIT_CONTENT');
      tree.one('Button').attrs.onClick();
      assert.equal(page.sheetOpen, false);
    } else {
      assert.equal(options.height, 'LARGE');
      assert.equal(tree.one('List').attrs.layoutWeight, 1);
      assert.equal(tree.all('ListItem').length, page.ossItems.length);
      page.sheetOpen = false;
    }
    options.onDisappear();
    assert.equal(page.sheetKind, 'none');
    return options.scrollSizeMode ?? null;
  });
}, [null, null, null], Array(3).fill('CONTINUOUS'));

// 主动投递色板变更并排空真实监视方法安排的任务，比较交给延迟标题构建器的数据。
// 两版均显式调用构建器；不把宿主重建当成 HDS 自动重绘、也不指定刷新字段的名字或数值。
pair('006', '95b1f1af', '连续换色后自绘标题获得新的构建输入，标题文字、图标、操作保持可用', rev => {
  const tree = recorder('HdsNavigation');
  const tasks = [];
  const tab = tabPage(rev, tree, { setTimeout: fn => tasks.push(fn), Repeat: items => ({ each: fn => {
    items.forEach(item => fn({ item }));
    return { key: key => items.map(key) };
  } }) });
  const actions = [];
  tab.title = '首页';
  tab.menus = [{ content: { label: '编辑', icon: 'edit', action: () => actions.push(tab.appStyle.palette.brand) } }];
  let input;
  const header = tab.Header.bind(tab);
  tab.Header = state => { input = state; header(state); };
  const draw = () => {
    const bar = tree.draw(() => tab.build()).attrs.titleBar;
    tree.draw(bar.content.stackBuilderContent.builder);
    assert.equal(tree.one('Text').arg, '首页');
    assert.equal(tree.one('SymbolIcon').arg.symbol, 'edit');
    const button = tree.one('Button').attrs;
    assert.equal(button.accessibilityText, '编辑');
    assert.equal(button.enabled, true);
    button.onClick();
    return input;
  };
  const colors = ['#204060', '#CF7912', '#204060'];
  tab.appStyle.palette = { brand: colors[0] };
  let previous = draw();
  const refreshed = [];
  for (const brand of colors.slice(1)) {
    tab.appStyle.palette = { brand };
    tab.repaintHeader?.();
    while (tasks.length) tasks.shift()();
    const next = draw();
    refreshed.push(!isDeepStrictEqual(previous, next));
    previous = next;
  }
  assert.deepEqual(actions, colors);
  return refreshed;
}, [false, false], [true, true]);

pair('007', '078c1aa2', '两列并排及四列跨行测量后，卡片行声明高度与目标槽位的缺口（vp）', rev => {
  const tree = recorder('DashboardCardGrid', 'DashboardProfile', 'DashboardVpn', 'DashboardGroups', 'DashboardExit');
  const layout = load(rev, 'features/home/DashboardLayout', { DashboardGridMetrics: true }, ['DASHBOARD_CARDS',
    'DASHBOARD_GAP', 'DASHBOARD_WIDE_GUTTER', 'FOUR_COLUMN_WIDTH', 'HALF_WIDTH_CARDS', 'dashboardCardHalf',
    'dashboardSpan', 'dashboardColumns', 'dashboardCardWidth', 'dashboardSlots']);
  const { DashboardDrag } = load(rev, 'features/home/DashboardDrag', { DashboardDrag: ['constructor', 'motions',
    'motion', 'preview'], DashboardCardMotion: true }, [], layout);
  const { DashboardCardGrid } = load(rev, 'features/home/HomePage', { DashboardCardGrid: true }, [], layout);
  const gestures = viewTree(['GestureGroup', 'PanGesture', 'LongPressGesture']);
  const { HomePage } = load(rev, 'features/home/HomePage', { HomePage: ['Cards', 'CardItems', 'Card', 'EditableCard',
    'reduceMotion', 'gridMeasured', 'grid', 'gridLarge', 'heightEpoch', 'heightSyncPending', 'slotHeights', 'cardHeight',
    'collectStretchedHeights', 'syncSlotHeights', 'resetSlotHeights'] }, ['DashboardLayoutFrame', 'CARD_RADIUS',
    'CONTENT_MAX_WIDTH', 'PICK_UP_DELAY'], { ...tree.ports, ...gestures.ports, ...layout, FrameCallback: class {} });
  function gaps(width, heights) {
    const cards = Object.keys(heights);
    const frames = [];
    const page = Object.assign(new HomePage(), { displayedCards: cards, appeared: true, settings: { ready: true },
      drag: new DashboardDrag(), insets: { wide: width > 500, large: false },
      getUIContext: () => ({ postFrameCallback: frame => frames.push(frame) }) });
    tree.draw(() => page.Cards());
    const grid = Object.assign(new DashboardCardGrid(), tree.one('DashboardCardGrid').arg);
    const rows = () => {
      tree.draw(() => grid.build());
      return tree.all('Row').filter(row => !row.parent);
    };
    const natural = rows();
    assert.equal(natural.length, cards.length);
    // 子组件只提供输入的自然尺寸；槽位、跨行分配、帧回调和外层 Row 的高度均由历史实现计算。
    const children = cards.map(id => ({ measure: c => ({ width: c.maxWidth,
      height: Math.min(c.maxHeight, Math.max(c.minHeight, heights[id])) }) }));
    grid.onMeasureSize({}, children, { maxWidth: width, maxHeight: 900 });
    frames.splice(0).forEach(frame => frame.onIdle(0));
    const result = rows().map(({ attrs, children }, i) => {
      const id = cards[i];
      assert.equal(children[0].attrs.alignSelf, 'Stretch');
      const target = page.grid.slots.get(id).height;
      return target - (attrs.height === 'auto' ? heights[id] : attrs.height);
    });
    page.drag.preview = new Map(cards.map(id => [id, { height: 200 }]));
    assert.ok(rows().every(row => row.attrs.height === 200));
    return result;
  }
  return [gaps(348, { profile: 136, vpn: 162 }), gaps(648, { groups: 210, profile: 120, vpn: 158, exit: 132 })];
}, [[26, 0], [92, 38, 0, 0]], [[0, 0], [0, 0, 0, 0]]);

pair('008', '078c1aa2', '窄卡装载、空订阅、已有订阅再清空时，添加文字允许的字号收缩量（fp）', rev => {
  const tree = recorder('DashboardCardHeader', 'DashboardFigure');
  const format = load(rev, 'features/home/DashboardFormat', {}, ['dashboardCount']);
  const { DashboardProfile } = load(rev, 'features/home/DashboardProfile', { DashboardProfile: true },
    ['DASHBOARD_DAY_MS', 'EXPIRY_WARNING_DAYS'], { ...tree.ports, ...theme(rev), ...format, windowInsets: () => ({ wide: true }) });
  const actions = [];
  const profile = Object.assign(new DashboardProfile(), { profileName: '配置甲', onAdd: () => actions.push('add'),
    onDetails: () => actions.push('details') });
  const result = [];
  for (const [loaded, ready] of [[false, false], [true, false], [true, true], [true, false]]) {
    profile.profileLoaded = loaded;
    profile.profileReady = ready;
    const root = tree.draw(() => profile.build());
    root.attrs.onSizeChange({}, { width: 138 });
    root.attrs.onClick();
    if (!loaded) continue;
    const label = tree.one('Text', n => n.arg === (ready ? '配置甲' : 'app.string.action_add_subscription')).attrs;
    assert.equal(label.maxLines, 1);
    assert.equal(label.width, '100%');
    if (!ready) result.push((label.maxFontSize ?? label.fontSize) - (label.minFontSize ?? label.fontSize));
  }
  assert.deepEqual(actions, ['add', 'details', 'add']);
  return result;
}, [0, 0], [5, 5]);

pair('009', '176b67f8', '更多及添加菜单消失时释放按压，重置按钮背景不再波及外层材质', rev => {
  const tree = recorder('LoadingProgress');
  const resource = load(rev, 'components/ResourceText', {}, ['uiResourceText']);
  const { HeaderMoreButton, HeaderMenuActionButton } = load(rev, 'components/HeaderMenu', { HeaderMoreButton: true,
    HeaderMenuActionButton: true, MenuSwitch: true }, ['HEADER_MENU_TARGET_SPACE', 'resolveMotion', 'menuTransition',
    'headerMenuOptions', 'emptyHeaderMenu'], { ...tree.ports, ...theme(rev), ...resource });
  return [new HeaderMoreButton(), new HeaderMenuActionButton()].map(anchor => {
    let closed = 0;
    Object.assign(anchor, { getUIContext: () => ({}), motionEnabled: false, icon: 'plus', label: '操作',
      onMenuDisappear: () => closed++ });
    function draw(pressed) {
      const root = tree.draw(() => anchor.build());
      const button = tree.one('Button');
      assert.equal(button.attrs.enabled, true);
      assert.equal(button.children[0].attrs.backgroundColor, pressed ? 'sys.color.interactive_pressed' : 'Transparent');
      assert.equal(root.attrs.systemMaterial, 'header');
      assert.equal(root.attrs.clip, true);
      return button;
    }
    const isolated = [];
    // 覆盖完整消失序列、只收到最终回调，以及菜单内容主动关开关三种路径。
    for (const close of anchor.menuSwitch ? ['both', 'final', 'switch'] : ['both', 'final']) {
      const initial = draw(false);
      initial.attrs.onClick?.();
      const button = draw(false);
      if (anchor.menuSwitch) assert.equal(button.attrs.bindMenu[0], true);
      const options = button.attrs.bindMenu.at(-1);
      options.onWillAppear();
      draw(true);
      if (close === 'switch') anchor.menuSwitch.close();
      if (close !== 'final') {
        options.aboutToDisappear();
        draw(false);
      }
      options.onDisappear();
      const released = draw(false);
      if (anchor.menuSwitch) assert.equal(anchor.menuSwitch.shown, false);
      // 只检查背景重置目标以外的材质与常态底色，不模拟系统合成结果。
      isolated.push(released.parent?.attrs.systemMaterial === 'header' &&
        released.attrs.backgroundColor === 'sys.color.comp_background_tertiary');
    }
    assert.equal(closed, isolated.length);
    return isolated;
  });
}, [[false, false, false], [false, false]], [[true, true, true], [true, true]]);
