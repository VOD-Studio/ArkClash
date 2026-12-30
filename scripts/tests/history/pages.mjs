import assert from 'node:assert/strict';
import { comparisons, loadView, token, show, ts, viewTree } from './view.mjs';

const pair = comparisons('PageBounds');
// 复杂抽屉页只投影 build 内各绑定的选项表达式，保留其原本的闭包和 adaptiveSheet 调用。
// 不据此判断页面是否可达或系统实际停靠位置。
function sheetOptions(n) {
  const options = [];
  function visit(node) {
    if (ts.isCallExpression(node) && ts.isPropertyAccessExpression(node.expression) &&
        node.expression.name.text === 'bindSheet') {
      const [, builder, argument] = node.arguments;
      options.push(`${builder.name.text}: ${argument.getText()}`);
    }
    ts.forEachChild(node, visit);
  }
  visit(n.body);
  return `options() { return { ${options.join(',\n')} }; }`;
}

const enums = Object.fromEntries(['Alignment', 'VerticalAlign', 'HorizontalAlign', 'ButtonStyleMode', 'ButtonType',
  'Color', 'FlexAlign', 'TextAlign', 'TextOverflow', 'BarState', 'FontWeight', 'ToggleType', 'Visibility', 'InputType',
  'SheetSize', 'SheetType', 'SheetKeyboardAvoidMode', 'ScrollSizeMode', 'Placement', 'EdgeEffect', 'ContentClipMode',
  'LayoutSafeAreaType', 'LayoutSafeAreaEdge', 'HdsNavigationTitleMode', 'NavigationMode', 'ScrollSource',
  'ScrollEffectType'].map(key => [key, token]));
function load(rev, file, classes = {}, scope = [], ports = {}) {
  return loadView(rev, file, classes, scope, { ...enums, $r: key => key, ForEach: (items, fn) => items.forEach(fn),
    LazyForEach: (source, fn) => { for (let i = 0; i < source.totalCount(); i++) fn(source.getData(i), i); },
    ...ports });
}

function recorder(...extra) {
  const tree = viewTree(['Column', 'Row', 'Text', 'Button', 'Stack', 'List', 'ListItem', 'Scroll', 'Divider',
    'LoadingProgress', 'SymbolGlyph', 'SymbolIcon', ...extra]);
  tree.ports.appAppearance = { fontFamily: '', palette: {} };
  return tree;
}

pair('001', '2149c2b3', '贡献回顾在读取未完成、空清单和有效清单上的点击结果', async rev => {
  const tree = recorder('ContributorAvatar');
  const data = load(rev, 'features/tools/ContributorsData', {}, ['personKey', 'earlierDate', 'buildContributorPeople',
    'contributorTotals', 'loadContributors', 'FALLBACK_CONTRIBUTORS', 'cachedContributors'], {
    util: { TextDecoder: { create: encoding => { const decoder = new TextDecoder(encoding);
      return { decodeToString: bytes => decoder.decode(bytes) }; } } }
  });
  const rect = load(rev, 'components/ExpandFromRect', {}, ['componentRect']);
  const { ContributorsPage } = load(rev, 'features/tools/ContributorsPage', { ContributorsPage: ['bundle', 'people',
    'coverOpen', 'coverRect', 'appStyle', 'context', 'load', 'fanItems', 'EntryCardBody', 'EntryCard', 'openFrom'] },
    ['CARD_ID', 'CARD_BIG_RADIUS', 'FAN_MAX', 'FAN_SIZES'], { ...tree.ports, ...rect, ...data,
      contributorAvatars: { prepare: async () => [] } });
  let complete;
  const pending = new Promise(resolve => { complete = resolve; });
  const context = { resourceManager: { getRawFileContent: () => pending } };
  const ui = { getHostContext: () => context, px2vp: n => n / 2, getComponentUtils: () => ({
    getRectangleById: () => ({ size: { width: 600, height: 360 }, windowOffset: { x: 12, y: 64 } }) }) };
  const page = Object.assign(new ContributorsPage(), { getUIContext: () => ui });
  const reading = page.load();
  const click = () => {
    page.coverOpen = false;
    tree.draw(() => page.EntryCard());
    tree.one('Button').attrs.onClick();
    if (page.coverOpen) assert.equal(page.coverRect.width, 300);
    return page.coverOpen;
  };
  const result = [click()];
  complete(Buffer.from(JSON.stringify({ code: [], issues: [] })));
  await reading;
  result.push(click());
  for (const section of ['issues', 'code']) {
    page.bundle = { code: [], issues: [], [section]: [{ name: '示例', count: 3 }] };
    page.people = data.buildContributorPeople(page.bundle);
    result.push(click());
  }
  return result;
}, [true, true, true, true], [false, false, true, true]);

pair('002', 'e42c6677', '混合清单中空许可明确占位，已知许可与对应行保持一致', rev => {
  const tree = recorder();
  const { AboutPage } = load(rev, 'features/tools/AboutPage', { AboutPage: ['SheetBody', 'appStyle'] }, [], tree.ports);
  const licenses = ['', 'MIT', 'Apache-2.0 OR BSD-3-Clause', ''];
  const page = Object.assign(new AboutPage(), { sheetKind: 'oss', ossItems: licenses.map((license, i) =>
    ({ name: `包${i}`, version: '2.3.4', license, url: '' })) });
  tree.draw(() => page.SheetBody());
  return tree.all('Row').map(({ children }, i) => {
    assert.equal(children[0].args[0], `包${i}`);
    return children[1].args[0];
  });
}, ['', 'MIT', 'Apache-2.0 OR BSD-3-Clause', ''], ['—', 'MIT', 'Apache-2.0 OR BSD-3-Clause', '—']);

function geo(rev, members, edit) {
  const tree = recorder('GeoResourceRow', 'GeoResourceEditor', 'NavDestination', 'Toggle');
  const theme = load(rev, 'components/Theme', { HeaderActionModifier: true }, ['PAGE_GUTTER', 'HEADER_ACTION', 'sheetMaterial'],
    { uiMaterial: { ImmersiveMaterial: class {}, ImmersiveStyle: token } });
  const shared = load(rev, 'shared/GeoResources', {}, ['GEO_RESOURCE_IDS', 'GEO_URL_BASE', 'GEO_DEFAULT_URLS',
    'defaultGeoSettings', 'validateGeoUrl'], { url: { URL: { parseURL: s => new URL(s) } } });
  const editor = edit ? load(rev, 'features/resources/GeoResourceEditor',
    { GeoEditorDraft: true, GeoResourceEditor: ['build'] }, [], { ...edit.ports, ...shared }) : {};
  const { ResourcesPage } = load(rev, 'features/resources/ResourcesPage', { ResourcesPage: members }, [],
    { ...tree.ports, ...theme, ...shared, GeoEditorDraft: editor.GeoEditorDraft });
  const ids = shared.GEO_RESOURCE_IDS;
  assert.deepEqual(ids, ['mmdb', 'asn', 'geoip', 'geosite']);
  const store = { items: ids.map(id => ({ id, phase: 'idle' })), loaded: true, saving: false, canSync: true,
    settings: shared.defaultGeoSettings(), settingsError: '', error: '' };
  return { tree, theme, shared, store, ...editor, page: Object.assign(new ResourcesPage(), { store, active: true }) };
}

// 视口与正文的高度差为输入，短正文默认居中，长正文回顶时没有剩余高度。
function leadingSpace(scroll, spare) {
  const align = scroll.attrs.align ?? 'Center';
  assert.ok(['Top', 'Center'].includes(align));
  return align === 'Top' ? 0 : Math.max(0, spare) / 2;
}

pair('003', 'af8ec8dc', '四项 Geo 首行回顶时额外空白不随可用高度变化（vp）', rev => {
  const { tree, page } = geo(rev, ['build']);
  tree.draw(() => page.build());
  const scroll = tree.one('Scroll');
  assert.deepEqual(tree.all('GeoResourceRow').map(row => row.args[0].item.id), ['mmdb', 'asn', 'geoip', 'geosite']);
  assert.equal(scroll.attrs.layoutWeight, 1);
  return [-100, 0, 128, 320, -100].map(spare => leadingSpace(scroll, spare));
}, [0, 0, 64, 160, 0], [0, 0, 0, 0, 0]);

pair('004', '3b8a1e32', '刷新、排队、离线与可用状态保持同一操作区，右缘与正文对齐', async rev => {
  const { page, tree, store, theme, shared } = geo(rev, ['HeaderMenus', 'syncResources', 'updating', 'isCurrent']);
  const requests = [];
  store.sync = async ids => requests.push(ids);
  const gaps = [];
  for (const [online, phase, available] of [[false, 'idle', false], [true, 'queued', false],
    [true, 'updating', false], [true, 'idle', true]]) {
    store.canSync = online;
    store.items[1].phase = phase;
    const row = tree.draw(() => page.HeaderMenus());
    const button = tree.one('Button').attrs;
    assert.equal(button.enabled, available);
    assert.equal(button.height, button.width);
    assert.equal(button.height, 40);
    assert.equal(tree.all('LoadingProgress').length, Number(phase !== 'idle'));
    const gap = row.attrs.padding?.right ?? 0;
    gaps.push(theme.PAGE_GUTTER - gap);
    if (gap > 0) {
      assert.equal(row.attrs.height, '100%');
      assert.equal(row.attrs.alignItems, 'Center');
    }
    if (button.enabled) { button.onClick(); button.onClick(); await Promise.resolve(); }
  }
  assert.deepEqual(requests, [shared.GEO_RESOURCE_IDS]);
  return gaps;
}, [16, 16, 16, 16], [0, 0, 0, 0]);

pair('005', 'c7c1a437', '四类地址进入编辑后随可用高度收缩时正文起点与按钮事件', async rev => {
  const edit = recorder('TextInput');
  const { page, tree, store, GeoResourceEditor } = geo(rev, ['build', 'EditorSheet', 'openUrl', 'source',
    'restoreDraft', 'saveDraft', 'dismissEditor'], edit);
  const saved = [];
  store.saveUrl = async (id, value) => saved.push([id, value]);
  tree.draw(() => page.build());
  const [, open, options] = tree.one('Scroll').attrs.bindSheet;
  const rows = tree.all('GeoResourceRow');
  assert.equal(rows.length, 4);
  const offsets = [];
  for (const { args: [row] } of rows) {
    const { id } = row.item;
    const build = () => {
      row.onEdit();
      assert.equal(page.editing, true);
      tree.draw(() => open.call(page));
      const editor = Object.assign(new GeoResourceEditor(), tree.one('GeoResourceEditor').args[0]);
      const scroll = edit.draw(() => editor.build());
      assert.equal(scroll.name, 'Scroll');
      assert.equal(scroll.attrs.height, '100%');
      return scroll;
    };
    const press = label => {
      const button = edit.all('Button').find(node => node.args[0] === `app.string.${label}`);
      assert.equal(button.attrs.enabled, true);
      button.attrs.onClick();
    };
    const scroll = build();
    // 用不同键盘占用量给出视口余量；不假定系统默认避让方式或键盘实际高度。
    offsets.push([240, 40, -80, 240].map(spare => leadingSpace(scroll, spare)));
    press('action_cancel');
    assert.equal(page.editing, false);
    build();
    const input = edit.one('TextInput').attrs;
    input.onChange('');
    press('geo_restore_default');
    assert.equal(page.draft.text, store.settings.urls[id]);
    const value = `https://example.invalid/${id}`;
    input.onChange(value);
    press('action_save');
    await Promise.resolve();
    assert.equal(page.editing, false);
    assert.deepEqual(saved.at(-1), [id, value]);
  }
  assert.equal(saved.length, 4);
  return [options.keyboardAvoidMode ?? null, offsets];
}, [null, Array(4).fill([120, 20, 0, 120])], ['RESIZE_ONLY', Array(4).fill([0, 0, 0, 0])]);

pair('006', '98975619', '集合行更新与恢复后标题和徽标列可用宽度变化（vp）', rev => {
  const tree = recorder();
  const { RuntimeProviderRow } = load(rev, 'features/resources/RuntimeProviderRow', { RuntimeProviderRow: true }, [], tree.ports);
  const shifts = [];
  for (const kind of ['proxy', 'rule']) for (const width of [294, 520]) {
    let refresh = 0, actions = 0;
    const item = { name: '集合'.repeat(width / 8), kind, count: 38, behavior: 'domain', format: 'yaml',
      vehicleType: 'http', error: '', updatable: true };
    const row = Object.assign(new RuntimeProviderRow(), { item, canRefresh: true,
      onRefresh: () => refresh++, onActions: () => actions++ });
    const widths = ['idle', 'updating', 'idle'].map(phase => {
      item.phase = phase;
      const root = tree.draw(() => row.build());
      const [column, slot] = root.children;
      assert.equal(column.attrs.layoutWeight, 1);
      assert.equal(column.children[0].children[0].args[0], item.name);
      root.attrs.onClick();
      if (phase === 'idle') tree.one('Button').attrs.onClick();
      else assert.equal(tree.all('Button').length, 0);
      const { left, right } = root.attrs.padding;
      return width - left - right - root.args[0].space - slot.attrs.width;
    });
    assert.equal(refresh, 2);
    assert.equal(actions, 2);
    assert.equal(widths[0], widths[2]);
    shifts.push(widths[1] - widths[0]);
  }
  return shifts;
}, [18, 18, 18, 18], [0, 0, 0, 0]);

function sheets(rev, folder, names) {
  let window;
  const { WindowInsets, adaptiveSheet } = load(rev, 'components/WindowInsets', { WindowInsets: true },
    ['windowInsets', 'adaptiveSheet'], { AppStorageV2: { connect: () => window } });
  window = new WindowInsets();
  const pages = names.map(name => {
    const cls = load(rev, `features/${folder}/${name}`, { [name]: sheetOptions }, [], { adaptiveSheet })[name];
    return Object.assign(new cls(), { appStyle: { palette: {}, sheetMaterial: () => ({}) } });
  });
  return (w, h) => { window.resize(w, h); return pages.map(page => [page, page.options()]); };
}

pair('007', 'a0626265', '窄屏大抽屉不能另停半屏；宽窄屏保存中均不能关闭正在编辑的内容', rev => {
  const open = sheets(rev, 'mitm', ['MitmPage', 'MitmCapturesPage', 'MitmModulesPage', 'MitmRewritesPage',
    'MitmScriptsPage', 'MitmCaptureDetailSheet']);
  return [390, 920].map(width => {
    let half = 0, interrupted = 0, continuous = 0, editable = 0;
    for (const [page, options] of open(width, 820)) {
      for (const [name, opt] of Object.entries(options)) {
        if (opt.height === 'LARGE' && opt.detents?.includes('MEDIUM')) half++;
        if (opt.scrollSizeMode === 'CONTINUOUS') continuous++;
        if (!['CaSheetBuilder', 'ConfigSheetBuilder', 'EditorSheetBuilder', 'ScriptEditorSheetBuilder',
          'StoreEditorSheetBuilder'].includes(name)) continue;
        editable++;
        if (name !== 'CaSheetBuilder') assert.equal(opt.keyboardAvoidMode, 'TRANSLATE_AND_RESIZE');
        for (const busy of [false, true, false]) {
          page.caBusy = page.saving = busy;
          let dismissed = 0;
          const action = { dismiss: () => dismissed++ };
          if (opt.onWillDismiss) opt.onWillDismiss(action);
          else action.dismiss();
          if (busy) interrupted += dismissed;
          else assert.equal(dismissed, 1);
        }
      }
    }
    assert.equal(editable, 6);
    return [half, interrupted, continuous];
  });
}, [[8, 6, 0], [0, 6, 0]], [[0, 0, 16], [0, 0, 16]]);

for (const [id, sha] of [['008', '0fa39b6e'], ['009', '944699b3']]) {
  pair(id, sha, '新增规则随内容定高；改变窗口高度时预设列表仍使用大抽屉', rev => {
    const open = sheets(rev, 'tools', ['AddedRulesPage']);
    return [[380, 780, 'LARGE'], [700, 800, 600], [700, 520, 390], [1024, 960, 720]].map(([width, height, large]) => {
      const [[, { EditorSheet: editor, PresetsSheet: presets }]] = open(width, height);
      assert.equal(editor.keyboardAvoidMode, 'TRANSLATE_AND_RESIZE');
      assert.equal(editor.scrollSizeMode, 'CONTINUOUS');
      assert.equal(presets.height, large);
      return editor.height;
    });
  }, ['LARGE', 600, 390, 720], Array(4).fill('FIT_CONTENT'));
}

pair('010', '2f900d97', '默认与安装字体分组，名称可换行，候选字体仅用于样张且选择返回原名', async rev => {
  const tree = recorder('ThemeFontRow', 'ListItemGroup');
  const families = ['字体'.repeat(32), 'Long Family '.repeat(12)];
  const source = load(rev, 'components/ListSource', {}, ['ListSource']);
  const theme = load(rev, 'components/Theme', {}, ['COMPACT_TITLE_SIZE', 'CARD_RADIUS', 'PAGE_GUTTER']);
  const { ThemeFonts } = load(rev, 'features/tools/ThemeFonts', { ThemeFonts: true }, [], { ...tree.ports,
    ...source, ...theme, text: { matchFontDescriptors: async () => families.map(fontFamily => ({ fontFamily })) } });
  const row = recorder();
  const resource = load(rev, 'components/ResourceText', {}, ['uiResourceText']);
  const { ThemeFontRow } = load(rev, 'features/tools/ThemeFonts', { ThemeFontRow: true }, [],
    { ...row.ports, ...theme, ...resource });
  const chosen = [];
  const page = Object.assign(new ThemeFonts(), { onChoose: name => chosen.push(name) });
  await page.load();
  tree.draw(() => page.build());
  const rows = tree.all('ThemeFontRow');
  assert.equal(rows.length, 3);
  let grouped = 0, preview = 0;
  for (const node of rows) {
    const instance = Object.assign(new ThemeFontRow(), node.args[0], { getUIContext: () => ({}) });
    const button = row.draw(() => instance.build());
    button.attrs.onClick();
    const [label, sample] = row.all('Text');
    assert.equal(label.args[0], instance.family || 'app.string.theme_default');
    assert.ok(label.attrs.maxLines >= 2);
    if (instance.family) {
      if (node.parent.parent.name === 'ListItemGroup') grouped++;
      if (label.attrs.fontFamily !== instance.family && sample?.attrs.fontFamily === instance.family &&
          sample.args[0] === 'app.string.theme_font_sample') preview++;
    } else assert.equal(node.parent.parent.name, 'List');
  }
  if (preview > 0) {
    for (const locale of ['base', 'zh_CN']) {
      const strings = JSON.parse(show(rev, `resources/${locale}/element/string.json`)).string;
      const sample = strings.find(entry => entry.name === 'theme_font_sample').value;
      assert.match(sample, /[a-z]/i);
      assert.match(sample, /\d/);
      if (locale === 'zh_CN') assert.match(sample, /\p{Script=Han}/u);
    }
  }
  assert.deepEqual(chosen.sort(), ['', ...families].sort());
  return [grouped, preview];
}, [0, 0], [2, 2]);

pair('011', '8532a8c0', '可点击标题不挤占返回间隙，文字起点不动且按压高度与相邻键一致', rev => {
  const tree = recorder('AppGlyph');
  const theme = load(rev, 'components/Theme', {}, ['HEADER_GAP', 'HEADER_ACTION_SIZE', 'COMPACT_TITLE_SIZE', 'COMPACT_TITLE_LINE_HEIGHT']);
  const resource = load(rev, 'components/ResourceText', {}, ['uiResourceText']);
  const { DestinationTitle } = load(rev, 'components/DestinationTitle', { DestinationTitle: true },
    ['BACK_TITLE_GAP', 'SELECT_PRESS_INSET'], { ...tree.ports, ...theme, ...resource });
  let hits = 0;
  const title = Object.assign(new DestinationTitle(), { getUIContext: () => ({}), onSelect: () => hits++ });
  const result = [];
  for (const [text, height] of [['日志', 56], ['很长的连接标题'.repeat(15), 72]]) {
    title.titleText = text;
    title.selectable = false;
    const plain = tree.draw(() => title.build());
    assert.equal(tree.all('Button').length, 0);
    title.selectable = true;
    const root = tree.draw(() => title.build());
    const button = tree.one('Button').attrs;
    button.onClick();
    assert.equal(button.accessibilityText, text);
    assert.equal(root.attrs.padding.left + button.padding.left, plain.attrs.padding.left);
    assert.ok(root.attrs.padding.left > 0);
    const pressed = button.height === '100%' ? height : button.height;
    result.push([pressed - theme.HEADER_ACTION_SIZE, Math.min(button.padding.left, button.padding.right) > 0]);
  }
  assert.equal(hits, 2);
  return result;
}, [[16, false], [32, false]], [[0, true], [0, true]]);

pair('012', '76555d6a', '配置从加载到空、加入一条再清空：空页不再接受列表手势，添加符号与实际操作相符', rev => {
  const tree = recorder('TabPage', 'HdsNavigation', 'EmptyState', 'EmptyAction', 'ProfileCard');
  const theme = load(rev, 'components/Theme', {}, ['PAGE_GUTTER', 'TAB_HEADER_HEIGHT', 'FLOATING_BAR_INSET',
    'TITLE_STYLE_NONE', 'HDS_NO_GLASS', 'TITLE_CONTENT_STYLE', 'immersiveTitleStyle'], { hdsMaterial: { MaterialType: token } });
  const ports = { ...tree.ports, ...theme, LengthMetrics: { vp: n => n } };
  const { ProfilesPage } = load(rev, 'features/profiles/ProfilesPage', { ProfilesPage: ['Content', 'ProfileList',
    'profileColumns', 'listScrollable', 'emptyBottomInset', 'showAddMenu', 'headerMenus', 'appStyle'] }, [], ports);
  const { TabPage: _tab, ...tabPorts } = ports;
  const { TabPage } = load(rev, 'components/TabPage', { TabPage: ['build', 'scrollable', 'headerContent', 'appStyle',
    'scrollDirection', 'down'] }, ['DIRECTION_THRESHOLD'], tabPorts);
  const { EmptyState: _empty, ...emptyPorts } = ports;
  const { EmptyState } = load(rev, 'components/EmptyState', { EmptyState: ['Actions', 'kind', 'actionIcon'] }, [], emptyPorts);
  const source = load(rev, 'components/ListSource', {}, ['ListSource']);
  const items = [{ id: 'sample' }];
  const page = Object.assign(new ProfilesPage(), { insets: { wide: true }, rows: new source.ListSource(),
    store: { loadError: '', selectedId: () => '', canRemove: () => true }, scroller: { currentOffset: () => ({ yOffset: 0 }) } });
  return [false, true].map(floating => {
    Object.assign(page.appStyle, { floating, glass: 'none' });
    page.topInset = floating ? 35 : 0;
    const drags = [], icons = [];
    for (const [loaded, list] of [[false, []], [true, []], [true, items], [true, []]]) {
      Object.assign(page.store, { loaded, items: list });
      page.rows.replace(list);
      page.onScrollDirection = down => {
        assert.equal(down, true);
        drags.push(!loaded ? 'loading' : list.length ? 'items' : 'empty');
      };
      const tab = Object.assign(new TabPage(), tree.draw(() => page.Content()).args[0]);
      tree.draw(() => tab.build());
      const attrs = tree.one('List').attrs;
      const enabled = attrs.enableScrollInteraction ?? true;
      if (enabled) attrs.onWillScroll(24, undefined, 'DRAG');
      else {
        assert.deepEqual([attrs.edgeEffect, attrs.contentStartOffset, attrs.contentEndOffset], ['None', 0, 0]);
        const padding = tree.one('Column').attrs.padding;
        assert.equal(padding.top, page.topInset + theme.TAB_HEADER_HEIGHT);
        assert.equal(padding.bottom, floating ? theme.FLOATING_BAR_INSET : 16);
      }
      if (list.length) assert.equal(tree.one('ProfileCard').args[0].item, items[0]);
      else if (loaded) {
        const state = Object.assign(new EmptyState(), tree.one('EmptyState').args[0]);
        const action = tree.draw(() => state.Actions()).args[0];
        page.addMenuShown = false;
        action.onPress();
        assert.equal(page.addMenuShown, true);
        icons.push(action.icon === page.headerMenus.at(-1).content.icon);
      }
    }
    return [drags, ...icons];
  });
}, Array(2).fill([['loading', 'empty', 'items', 'empty'], false, false]), Array(2).fill([['items'], true, true]));

pair('013', '76555d6a', '代理页骨架转空、搜索无结果及读取失败后不再接受滚动，分组复现仍可交互', rev => {
  const tree = recorder('ProxySkeleton', 'ProxyEmpty', 'ProxyGroupList');
  const theme = load(rev, 'components/Theme', {}, ['PAGE_GUTTER', 'TAB_HEADER_HEIGHT', 'FLOATING_BAR_INSET']);
  const metrics = load(rev, 'features/proxies/ProxyMetrics', {}, ['PROXY_LANE_GAP', 'PROXY_WIDE_GUTTER']);
  const { ProxiesPage } = load(rev, 'features/proxies/ProxiesPage', { ProxiesPage: ['pageContent', 'showingSkeleton',
    'contentInset', 'emptyBottomInset', 'motionEnabled', 'gutter', 'emptyKind', 'appStyle', 'didScroll', 'interact',
    'cancelReflow', 'reflowVersion', 'reflowPending'] }, [], { ...tree.ports, ...theme, ...metrics });
  const page = Object.assign(new ProxiesPage(), { visible: true, profileId: 'test', profileReady: true, topInset: 32,
    link: { coreReady: true }, browser: { groups: [], settled: true }, insets: { wide: false }, listOwner: 'empty',
    scroller: { currentOffset: () => ({ yOffset: 0 }) } });
  return [false, true].map(floating => {
    page.appStyle.floating = floating;
    const drags = [];
    page.browser.groups = [];
    for (const kind of ['loading', 'noGroups', 'noMatch', 'failed']) {
      page.onScrollDirection = down => { assert.equal(down, true); drags.push(kind); };
      page.scrollingDown = false;
      Object.assign(page.browser, { query: kind === 'noMatch' ? 'test' : '', loading: kind === 'loading',
        loadError: kind === 'failed' });
      tree.draw(() => page.pageContent());
      const attrs = tree.one('List').attrs;
      if (kind === 'loading') tree.one('ProxySkeleton');
      else assert.equal(tree.one('ProxyEmpty').args[0].kind, kind);
      if (attrs.enableScrollInteraction ?? true) attrs.onWillScroll(20, undefined, 'DRAG');
      else {
        assert.equal(attrs.contentEndOffset, 0);
        assert.equal(attrs.safeAreaPadding.top, 0);
        assert.equal(attrs.edgeEffect, 'None');
        const padding = tree.one('ProxyEmpty').parent.attrs.padding;
        assert.equal(padding.top, page.topInset + theme.TAB_HEADER_HEIGHT);
        assert.equal(padding.bottom, floating ? theme.FLOATING_BAR_INSET : 16);
      }
    }
    page.browser.groups = [{}];
    page.browser.loadError = false;
    tree.draw(() => page.pageContent());
    const group = tree.one('ProxyGroupList').args[0];
    assert.equal(group.active, true);
    assert.equal(group.scroller, page.scroller);
    return drags;
  });
}, Array(2).fill(['loading', 'noGroups', 'noMatch', 'failed']), Array(2).fill(['loading']));

pair('014', '76555d6a', '空态、无匹配和失败的插画正文相对可用区域中线的偏移（vp）', rev => {
  const tree = recorder();
  const motion = load(rev, 'components/SheetParts', {}, ['enterMotion', 'ENTER_OFFSET']);
  const { IllustratedEmpty } = load(rev, 'components/IllustratedEmpty', { IllustratedEmpty: true },
    ['noContent', 'ART_WIDTH', 'ART_HEIGHT', 'BACK', 'MIDDLE', 'FRONT', 'BACK_SHADOW', 'FRONT_SHADOW'],
    { ...tree.ports, ...motion });
  const page = Object.assign(new IllustratedEmpty(), { motion: false, heading: '合成空态' });
  page.aboutToAppear();
  return ['empty', 'noMatch', 'failed'].map(kind => {
    page.kind = kind;
    const { attrs } = tree.draw(() => page.build());
    assert.equal(attrs.justifyContent, 'Center');
    assert.equal(attrs.height, '100%');
    // 居中容器自身上下内距改变内容中线；与子项高度无关，不覆盖溢出情形。
    return ((attrs.padding.top ?? 0) - (attrs.padding.bottom ?? 0)) / 2;
  });
}, [-48, -48, -48], [0, 0, 0]);

pair('015', 'b7f8b6cd', '附加规则编辑器保护未保存草稿，键盘避让只作用于编辑抽屉', rev => {
  const { AddedRulesPage } = load(rev, 'features/tools/AddedRulesPage', { AddedRulesPage: sheetOptions });
  const { AddedRulesPage: Actions } = load(rev, 'features/tools/AddedRulesPage', {
    AddedRulesPage: ['requestCloseEditor']
  });
  const page = Object.assign(new AddedRulesPage(), { appStyle: { sheetMaterial: () => ({}) },
    requestCloseEditor: Actions.prototype.requestCloseEditor });
  const { EditorSheet, PresetsSheet, DeleteSheet } = page.options();
  let dismissed = 0;
  for (const [saving, dirty] of [[true, true], [false, true], [false, false]]) {
    Object.assign(page, { saving, draft: { dirty: () => dirty }, discardRequested: false });
    EditorSheet.onWillDismiss({ dismiss: () => dismissed++ });
    assert.equal(page.discardRequested, !saving && dirty);
    assert.equal(dismissed, Number(!saving && !dirty));
  }
  return [EditorSheet, PresetsSheet, DeleteSheet].map(sheet => sheet.keyboardAvoidMode ?? null);
}, [null, null, null], ['TRANSLATE_AND_RESIZE', null, null]);

pair('016', '2f5bde72', '规则时间线在未限定高度的内容列中不要求平分剩余高度', rev => {
  const tree = recorder();
  const { RuleTestPage, RuleTestStepItem } = load(rev, 'features/tools/RuleTestPage', {
    RuleTestPage: ['StepItem'], RuleTestStepItem: ['build']
  }, [], { ...tree.ports, WordBreak: token });
  const step = Object.assign(new (RuleTestStepItem ?? RuleTestPage)(), { appStyle: { palette: {} } });
  return [false, true].flatMap(isLast => ['', '多行说明\n'.repeat(4)].map(sub => {
    const value = '很长的测试目标'.repeat(12);
    Object.assign(step, { label: '规则', contentText: value, subText: sub, isLast, isFirst: false });
    tree.draw(() => RuleTestStepItem ? step.build() : step.StepItem('规则', value, sub, false, isLast));
    assert.deepEqual(tree.all('Text').map(n => n.arg), ['规则', value, ...sub ? [sub] : []]);
    // 同一行中文字的横向权重不参与纵向分配。这里只检验测量输入，不推断系统的实际高度。
    return tree.all('Column').some(column => column.attrs.height === undefined &&
      column.children.some(child => child.attrs.layoutWeight > 0));
  }));
}, [true, true, false, false], [false, false, false, false]);
