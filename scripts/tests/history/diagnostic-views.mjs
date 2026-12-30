import assert from 'node:assert/strict';
import { comparisons, loadView, token, show } from './view.mjs';

const pair = comparisons('DiagnosticViews');
const tools = name => `features/tools/${name}`;
const component = name => `components/${name}`;
const common = Object.fromEntries(['Alignment','ButtonType','ButtonStyleMode','BarState','Color','Curve','DialogAlignment',
  'EdgeEffect','EnterKeyType','FlexAlign','FontWeight','HitTestMode','HorizontalAlign','NestedScrollMode','ScrollDirection',
  'TextOverflow','TransitionEffect','VerticalAlign','Visibility','TextAlign','ContentClipMode','ScrollSizeMode','SheetSize']
  .map(key => [key, token]));
const style = { palette: { pageBackground: 0xffeeeeee }, sheetMaterial: () => 'sheet', headerMaterial: () => 'header' };
function load(rev, path, classes = {}, scope = [], env = {}) {
  return loadView(rev, path, classes, scope, { ...common, $r: key => key, appAppearance: style,
    uiResourceText: (_, value) => String(value), ...env });
}

// 标题和菜单插槽在所属控件之后按需展开，不把折叠内容当成可操作入口。
function trace(...types) {
  const nodes = [];
  const env = Object.fromEntries([...new Set(['Column','Row','Stack','Text','Button','List','Scroll','ForEach', ...types])]
    .map(type => [type, (...args) => {
      const attrs = {};
      nodes.push({ type, args, attrs });
      const api = new Proxy({}, { get: (_, name) => (...values) => {
        if (name === 'attributeModifier') values[0].applyNormalAttribute(api);
        else attrs[name] = values.length === 1 ? values[0] : values;
        return api;
      } });
      return api;
    }]));
  return { env, all: type => nodes.filter(n => n.type === type), get: type => nodes.find(n => n.type === type),
    draw(fn, skip = []) {
      nodes.length = 0;
      fn();
      for (const { type, args, attrs } of nodes) {
        if (skip.includes(type)) continue;
        if (type === 'ForEach') args[0].forEach(args[1]);
        else attrs.children?.();
      }
      return nodes;
    } };
}
const theme = rev => load(rev, component('Theme'), {}, ['PAGE_GUTTER','HEADER_GAP','HEADER_ACTION_SIZE',
  'HEADER_ICON_SIZE','HeaderActionModifier','HEADER_ACTION']);
const horizontal = value => value.left + value.right;

// 拖动分栏，宽度回调仍是上次的宽屏值。只检查末端对齐的搜索框请求矩形，不预测系统裁剪。
// 同时观察 HDS 标题回调真正收到的操作插槽（旧版即使内部为空也仍参与 Row 间距分配）。
pair('001', '3b49f641', '连接抽屉缩窄时搜索不越界，清空后仍独占，退出才恢复更多', rev => {
  const ui = trace('ScrollSheet','HeaderSearch','SheetSlot','SymbolIcon','AppGlyph','TextInput','HeaderMoreButton',
    'DestinationTitle','TieredMenu');
  const env = { ...ui.env, ...theme(rev) };
  const { ConnectionsPage } = load(rev, tools('ConnectionsPage'), { ConnectionsPage: ['build','appStyle','initialFeed','isLive',
    'searchShown','SearchHeading','searchPlaceholder','closeSearch','SheetActions','HeaderMenus','PageTitle','pageTitle',
    'MoreMenu','moreRows','sortLabel','sortKey','routeFilterLabel','activeRouteFilter'] }, [], env);
  const { ScrollSheet } = load(rev, component('ScrollSheet'), { ScrollSheet: ['titleBarContent','Header','topPadding',
    'closable','appStyle'] }, ['SHEET_HEADER_TOP','SINGLE_LINE_HEADER_HEIGHT','MINI_TITLE_BAR_HEIGHT'], env);
  const { HeaderSearch } = load(rev, component('HeaderSearch'), { HeaderSearch: ['build','appStyle','areaWidth',
    'fieldAnimation','fieldWidth','searchIconColor','clearOrClose','focusInput','inputId','available'] },
    ['FIELD_DELAY','FIELD_ICON_SIZE','COUNT_WIDTH','CLEAR_SIZE','CLEAR_ICON_SIZE','headerSearchSequence'], env);
  const page = Object.assign(new ConnectionsPage(), { inSheet: true, reduceMotion: true, store: {
    query: '', visibleRecords: 23, sort: { column: 'time' }, facets: {}, canAct: true,
    setQuery(value) { this.query = value; }
  } });
  let focus;
  const search = Object.assign(new HeaderSearch(), { dest: { provided: false },
    getUIContext: () => ({ getFocusController: () => ({ requestFocus: id => { focus = id; } }) }) });
  const slots = [];
  function heading() {
    ui.draw(() => page.build(), ['ScrollSheet']);
    const sheet = Object.assign(new ScrollSheet(), ui.get('ScrollSheet').args[0]);
    ui.draw(sheet.titleBarContent().stackBuilderContent.builder, ['Column']);
    const row = ui.get('Row');
    const closeWidth = ui.get('Button').attrs.width;
    const menu = ui.get('SheetSlot')?.args[0].render;
    slots.push(Number(Boolean(menu)));
    const free = width => width - horizontal(row.attrs.padding) - closeWidth - row.args[0].space * (menu ? 2 : 1);
    ui.draw(ui.get('Column').attrs.children);
    ui.draw(ui.get('SheetSlot').args[0].render);
    Object.assign(search, ui.get('HeaderSearch').args[0]);
    ui.draw(() => search.build());
    return { free, menu };
  }
  heading();
  ui.get('Button').attrs.onClick();
  const { free } = heading();
  ui.get('Stack').attrs.onSizeChange({}, { width: free(640) });
  const query = 'wide.example.test/'.repeat(12);
  ui.get('TextInput').attrs.onChange(query);
  heading();
  assert.equal(ui.get('TextInput').args[0].text, query);
  const field = ui.all('Row').find(n => typeof n.attrs.width === 'number').attrs;
  const over = [272,320,360].map(width => {
    const available = free(width);
    const max = field.constraintSize?.maxWidth;
    const actual = Math.min(field.width, max === '100%' ? available : max ?? Infinity);
    return actual + field.margin.right > available;
  });
  ui.all('Button').at(-1).attrs.onClick();
  assert.equal(focus, search.inputId);
  heading();
  assert.equal(ui.get('TextInput').args[0].text, '');
  ui.all('Button').at(-1).attrs.onClick();
  const { menu } = heading();
  assert.equal(ui.get('TextInput'), undefined);
  ui.draw(menu);
  ui.draw(ui.get('HeaderMoreButton').args[0].menu);
  assert.ok(ui.get('TieredMenu').args[0].rows.some(r => r.key === 'closeAll'));
  return [slots, over];
}, [[1,1,1,1,1],[true,true,true]], [[1,0,0,0,1],[false,false,false]]);

// 对长值检查单个胶囊的最大请求宽度能否完整进入可滚动视口，首尾点击均走真实移除回调。
// 空栏量化为搜索行与零高度芯片栏之间额外产生的 Column 间距，不计搜索框自身留白。
pair('002', '3fb77f6e', '连接和 DNS 长条件可完整滑入，移除最后条件不再占空栏', rev => {
  const ui = trace('Search','RecordFilterChips','AppGlyph');
  const env = { ...ui.env, ...theme(rev), ...load(rev, tools('RecordLabels'), {}, ['recordColumnTitle','recordFacetText']) };
  const { recordFacetsAfterToggle } = load(rev, tools('RecordLogic'), {}, ['recordFacetsAfterToggle']);
  const { RecordFilterChips } = load(rev, tools('RecordFilters'), { RecordFilterChips: ['appStyle','chips','build'] }, [], env);
  return ['ConnectionsPage','DnsPage'].map(name => {
    const Page = load(rev, tools(name), { [name]: ['FilterControls','hasActiveFilters','StatusContent','appStyle'] }, [], env)[name];
    const key = name === 'DnsPage' ? 'domain' : 'host';
    const options = ['one','two','three'].map(value => `${value}.${'example.'.repeat(25)}test`);
    const page = Object.assign(new Page(), { searchShown: true, store: { query: '', visibleRecords: 0,
      preferenceError: '', facets: { [key]: options }, toggleFacet(field, value) {
        this.facets = recordFacetsAfterToggle(this.facets, field, value);
      } } });
    const result = [];
    for (const index of [-1,0,0]) {
      ui.draw(() => page.FilterControls());
      const padding = ui.get('Column').attrs.padding;
      const chips = Object.assign(new RecordFilterChips(), ui.get('RecordFilterChips').args[0], { getUIContext: () => ({}) });
      ui.draw(() => chips.build());
      const buttons = ui.all('Button');
      assert.deepEqual(buttons.map(b => b.attrs.accessibilityText), page.store.facets[key]);
      const selected = buttons.at(index).attrs;
      const available = 320 - (padding ? horizontal(padding) : 0);
      result.push(selected.constraintSize.maxWidth <= available);
      const left = page.store.facets[key].filter(value => value !== selected.accessibilityText);
      selected.onClick();
      assert.deepEqual(page.store.facets[key], left);
    }
    ui.draw(() => page.FilterControls());
    assert.ok(ui.get('Search'));
    return [...result, ui.get('RecordFilterChips') ? ui.get('Column').args[0].space : 0];
  });
}, [[false,false,false,8],[false,false,false,8]], [[true,true,true,0],[true,true,true,0]]);

// 用控件栏真实测高回调和安全区计算覆盖区间。坐标原点为标题下缘；不推断系统的模糊强度。
function backdrop(rev) {
  const ui = trace('ScrollControlsBar');
  const { ScrollControls } = load(rev, component('ScrollControls'), { ScrollControls: ['build','backdrop',
    'extendTop','content','controlsHeight'] }, ['emptyScrollContent','BACKDROP_EXTEND'], ui.env);
  return (params, heights, glass = 'standard') => {
    const controls = Object.assign(new ScrollControls(), params, { appStyle: { ...style, glass } });
    return heights.map(height => {
      ui.draw(() => controls.build());
      ui.get('ScrollControlsBar').attrs.onSizeChange({}, { height });
      const nodes = ui.draw(() => controls.build());
      assert.equal(ui.get('Column').attrs.safeAreaPadding.top, height);
      return nodes.filter(n => n.attrs.backdropBlur > 0 || n.attrs.backgroundColor === style.palette.pageBackground)
        .map(({ attrs }) => {
          const start = attrs.position?.y ?? 0;
          const end = start + (attrs.height ?? height);
          assert.equal(end, height);
          return { start, end };
        });
    });
  };
}
pair('003', 'b668943a', '测高变化后标题下缘和栏内连续覆盖，末端不盖首项，收起释放覆盖', rev => {
  const measure = backdrop(rev);
  return ['standard','none'].map(glass => {
    const spans = measure({}, [0,36,91,48,0], glass);
    assert.deepEqual([spans[0], spans.at(-1)], [[],[]]);
    assert.deepEqual(measure({ backdrop: 'none' }, [45], glass), [[]]);
    return spans.slice(1,-1).map(([span]) => span.start < 0 && span.end > 0);
  });
}, [[false,false,false],[false,false,false]], [[true,true,true],[true,true,true]]);

pair('004', '3531b629', '无筛选、筛选中、重试、断开和恢复时标题下缘最多一层磨砂', rev => {
  const measure = backdrop(rev);
  const ui = trace('ScrollDestination','ScrollControls','ConnectionRecordList','DnsRecordList','LatestPill',
    'RecordTableHeader','RecordFilterChips');
  const env = { ...theme(rev), ...ui.env, $$this: {}, adaptiveSheet: options => options };
  const lists = load(rev, tools('RecordList'), Object.fromEntries(['ConnectionRecordList','DnsRecordList'].map(name =>
    [name,['build','TableHeader','outerControlsVisible']])), [], env);
  return ['ConnectionsPage','DnsPage'].map((name, index) => {
    const kind = index === 0 ? 'ConnectionRecordList' : 'DnsRecordList';
    const Page = load(rev, tools(name), { [name]: ['build','FilterControls','hasActiveFilters','StatusContent',
      'hasStatusContent','appStyle','isLive','initialFeed'] }, [], env)[name];
    const page = new Page();
    return [{}, { facets: { host: ['example.test'] } }, { streamState: 'retrying' }, { ready: false },
      { facets: { host: [] } }].map(state => {
      page.store = { facets: {}, preferenceError: '', error: '', visibleRecords: 7, ready: true, streamState: 'ready', ...state };
      ui.draw(() => page.build());
      const outer = ui.get('ScrollControls').args[0];
      const list = Object.assign(new lists[kind](), ui.get(kind).args[0], { layout: { tableMode: true } });
      ui.draw(outer.controls);
      const barHeight = ui.get('Text') ? 24 : ui.get('RecordFilterChips') ? 50 : 0;
      ui.draw(() => list.build(), ['ScrollControls']);
      const inner = ui.get('ScrollControls').args[0];
      ui.draw(inner.controls);
      assert.ok(ui.get('RecordTableHeader'));
      const [outside] = measure(outer, [barHeight]);
      const [inside] = measure(inner, [40]);
      // 内栏随外栏安全区下移。取标题最后 1vp 的中点，不依赖具体上延距离。
      return outside.filter(s => s.start <= -0.5).length + inside.filter(s => s.start + barHeight <= -0.5).length;
    });
  });
}, [[1,2,2,2,1],[1,2,2,2,1]], [[1,1,1,1,1],[1,1,1,1,1]]);

// 人为挂起持久化边界，由页面自己的互斥、乐观状态和回滚路径决定结果。
function network(rev, ui, members) {
  const writes = [], messages = [];
  const { NetworkPage } = load(rev, tools('NetworkPage'), { NetworkPage: ['save','editable','context','toast',
    'errorText','saving','foreground','appStyle', ...members] }, [], { ...ui.env, saveVpnNetworkSettings: (_, next) =>
    new Promise((resolve, reject) => writes.push({ next, resolve, reject })) });
  const page = Object.assign(new NetworkPage(), { active: true, settings: { ipv6: false }, conn: { busy: false, connected: false },
    getUIContext: () => ({ getHostContext: () => ({}), getPromptAction: () => ({ showToast: event => messages.push(event.message) }) }) });
  return { page, writes, messages };
}
pair('005', '82b3bc6e', '网络设置写入中访问控制入口仍可用，但重复写入被拒绝', async rev => {
  const ui = trace('ListRow','NetworkToggleRow','Divider');
  const { page, writes } = network(rev, ui, ['VpnRows','Rule','accessControlSummary']);
  let opened = 0;
  page.onOpenAccessControl = () => { ++opened; };
  function tap() {
    ui.draw(() => page.VpnRows());
    const row = ui.get('ListRow');
    if (row.attrs.enabled !== false) row.args[0].onTap();
    return opened;
  }
  const before = tap();
  const pending = page.save({ ipv6: true }, false);
  const during = tap();
  const duplicate = page.save({ ipv6: false }, false);
  assert.equal(writes.length, 1);
  writes[0].resolve();
  await Promise.all([pending, duplicate]);
  assert.equal(page.settings.ipv6, true);
  return [before,during,tap()];
}, [1,1,2], [1,2,3]);

pair('006', '29a7fbe2', '本地成功静默，已连接仅提示重新连接，失败恢复旧值并提醒', async rev => {
  const { page, writes, messages } = network(rev, trace(), []);
  for (const [i, connected] of [false,false,true,true].entries()) {
    page.conn.connected = connected;
    const previous = page.settings;
    const next = { ipv6: !previous.ipv6 };
    const pending = page.save(next, false);
    assert.equal(page.settings, next);
    const duplicate = page.save(previous, false);
    assert.equal(writes.length, i + 1);
    assert.equal(writes[i].next, next);
    if (i === 3) writes[i].reject(new Error('invalid_cidr'));
    else writes[i].resolve();
    await Promise.all([pending, duplicate]);
    assert.equal(page.settings, i === 3 ? previous : next);
    assert.equal(page.saving, false);
  }
  return messages;
}, ['app.string.network_saved','app.string.network_saved','app.string.network_reconnect','app.string.network_invalid_cidr'],
['app.string.network_reconnect','app.string.network_invalid_cidr']);

for (const [id,sha,title,choicesList,before,after] of [
  ['007','bcb1adc9','继续编辑后迟到的放弃或保存不得再生效',
    [['cancel','discard'],['cancel','save'],[]], [['dismiss'],['save'],[]], [[],[],[]]],
  ['008','0a36e661','编辑离开时第一次选择优先，保存失败不关闭，双击只提交一次',
    [['save','discard'],['discard','save'],['save','save']], [['dismiss'],['save'],['save']], [['save'],['dismiss'],['save']]]
]) {
  pair(id, sha, title, async rev => {
    class ComponentContent {
      constructor(_, builder, params) { this.params = params; }
      dispose() { assert.ok(!this.disposed); this.disposed = true; }
    }
    const dialog = load(rev, component('ActionSheet'), {}, ['showConfirmSheet','buildConfirmDialog'],
      { ComponentContent, wrapBuilder: fn => fn, confirmDialogTransition: () => 'transition' });
    const { confirmProfileEditorDismiss } = load(rev, 'features/profiles/ProfileEditor', {}, ['confirmProfileEditorDismiss'], dialog);
    const outcomes = [];
    for (const choices of choicesList) {
      let actions, disappear, closes = 0;
      const calls = [];
      const prompt = {
        async openCustomDialog(content, options) {
          const params = content.params;
          actions = { save: () => params.onSelect(params.actions[0]), discard: () => params.onSelect(params.actions[1]),
            cancel: params.onCancel };
          disappear = options.onDidDisappear;
        },
        async closeCustomDialog() { ++closes; }
      };
      const context = { getPromptAction: () => prompt, showActionSheet(options) {
        actions = { save: options.sheets[0].action, discard: options.sheets[1].action, cancel: options.confirm.action };
        disappear = options.onDidDisappear;
      } };
      const draft = { dirty: () => true, async save() { calls.push('save'); return false; } };
      confirmProfileEditorDismiss(context, draft, () => calls.push('dismiss'));
      choices.forEach(choice => actions[choice]());
      assert.deepEqual(calls, []);
      assert.ok(closes <= 1);
      disappear();
      await Promise.resolve();
      outcomes.push(calls);
    }
    return outcomes;
  }, before, after);
}

pair('009', '76cb2ea1', '访问控制保存中可以退出空搜索，但不能改名单开关或提前关闭离开确认', rev => {
  const ui = trace('ScrollDestination','ListItem','ListItemGroup','SymbolIcon','TextInput');
  const { AccessControlPage } = load(rev, tools('AccessControlPage'), { AccessControlPage: ['appStyle','build',
    'FilterBar','closeSearch','animate','editable','setEnabled'] }, ['FILTER_HEIGHT','FILTER_CONTROL_SIZE',
    'SEARCH_INPUT_ID','SEARCH_SPRING'], { ...theme(rev), ...ui.env, $$this: {}, StickyStyle: token,
    SheetType: token, SheetKeyboardAvoidMode: token, ControlSize: token, curves: { springMotion: (...args) => args } });
  const page = Object.assign(new AccessControlPage(), { accessOn: true, query: '', reduceMotion: true });
  return [false,true,false].map(saving => {
    page.searchShown = true;
    page.saving = saving;
    ui.draw(() => page.build(), ['ListItem','ListItemGroup']);
    const enabled = ui.get('List').attrs.enabled !== false;
    let dismissed = 0;
    ui.all('Column').find(n => n.attrs.bindSheet?.[2].onWillDismiss).attrs.bindSheet[2]
      .onWillDismiss({ dismiss: () => { ++dismissed; } });
    assert.equal(dismissed, saving ? 0 : 1);
    if (saving) {
      page.setEnabled(false);
      assert.equal(page.accessOn, true);
    }
    ui.draw(ui.get('ListItemGroup').args[0].header);
    const cancel = ui.all('Button').find(b => b.args[0] === 'app.string.action_cancel');
    if (enabled && cancel.attrs.enabled !== false) cancel.attrs.onClick();
    return page.searchShown;
  });
}, [false,true,false], [false,false,false]);

// 中文全角字、符号各按一个字号宽，字号比例为 1；检查不压缩单行文案所需的宽度，
// 并非实测字形。宽度输入为列表项已扣除左右页边距后的可用空间。
pair('010', 'ea77f6eb', '访问控制空结果的选择及输入包名两个操作能并排放入窄栏', rev => {
  const strings = new Map(JSON.parse(show(rev, 'resources/zh_CN/element/string.json')).string.map(s => [`app.string.${s.name}`, s.value]));
  const ui = trace('IllustratedEmpty','EmptyAction','SymbolGlyph');
  const env = { ...ui.env, $r: key => strings.get(key) ?? key,
    ...load(rev, component('SheetParts'), {}, ['enterMotion','pressEffect','ENTER_OFFSET']) };
  const { AccessControlPage } = load(rev, tools('AccessControlPage'), { AccessControlPage: ['EntryView','EmptyActions'] },
    ['EMPTY_HEIGHT'], env);
  const { IllustratedEmpty, EmptyAction } = load(rev, component('IllustratedEmpty'), {
    IllustratedEmpty: ['build','appStyle','hint','CardStack','Glow','ArtCard','fan'],
    EmptyAction: ['build','appStyle','available']
  }, ['ACTION_HEIGHT','FRONT','BACK','MIDDLE','ART_WIDTH','ART_HEIGHT','FRONT_SHADOW','BACK_SHADOW'], env);
  const page = Object.assign(new AccessControlPage(), { pickerSupported: true, reduceMotion: true, picking: false });
  ui.draw(() => page.EntryView({ kind: 'empty' }));
  const empty = Object.assign(new IllustratedEmpty(), ui.get('IllustratedEmpty').args[0], { entered: true });
  ui.draw(() => empty.build(), ['Stack']);
  const inset = horizontal(ui.get('Column').attrs.padding);
  const gap = ui.get('Row').args[0].space;
  const actions = ui.all('EmptyAction');
  assert.equal(actions.length, 2);
  const widths = actions.map(({ args }) => {
    const action = Object.assign(new EmptyAction(), args[0]);
    ui.draw(() => action.build());
    const label = ui.get('Text');
    assert.match(label.args[0], /^\p{Script=Han}+$/u);
    assert.ok(ui.get('Button').attrs.enabled);
    return horizontal(ui.get('Button').attrs.padding) + ui.get('Row').args[0].space +
      ui.get('SymbolGlyph').attrs.fontSize + label.attrs.fontSize * label.args[0].length;
  });
  return [328,352,420].map(width => widths[0] + gap + widths[1] <= width - inset);
}, [false,false,true], [true,true,true]);

// 只按列表启用的渐隐长度推导首尾缓冲余量，不声称知道原生拖拽投影半径或合成结果。
pair('011', '3677433c', '拖动首项到末尾并移回，两端的可用缓冲覆盖渐隐区', rev => {
  const ui = trace('LazyForEach','ListItem','ProfileSortRow');
  const { ProfileSortSheet } = load(rev, 'features/profiles/ProfileSortSheet', { ProfileSortSheet: [
    'SortList','appStyle','rows','aboutToAppear','syncDirty','move','dirty','issue','saving'] },
  ['profileSortDirty','profileSortMove'], { ...ui.env, ...theme(rev), LengthMetrics: { vp: n => n },
    ...load(rev, component('KeyedListSource'), {}, ['KeyedListSource']),
    ...load(rev, component('SheetParts'), {}, ['SHEET_CARD_RADIUS']) });
  const items = Array.from({ length: 12 }, (_, i) => ({ id: String(i) }));
  const changed = [];
  const sheet = Object.assign(new ProfileSortSheet(), { compact: false, store: { items, selectedId: () => '0' },
    onDirtyChange: dirty => changed.push(dirty) });
  sheet.aboutToAppear();
  ui.draw(() => sheet.SortList());
  const { onMove } = ui.get('LazyForEach').attrs;
  const { contentStartOffset, contentEndOffset, fadingEdge } = ui.get('List').attrs;
  assert.ok(fadingEdge[0]);
  onMove(0,11);
  assert.equal(sheet.rows.getData(11).item, items[0]);
  onMove(11,0);
  assert.equal(sheet.rows.getData(0).item, items[0]);
  assert.deepEqual(changed, [true,false]);
  return [contentStartOffset,contentEndOffset].map(offset => Math.max(0, fadingEdge[1].fadingEdgeLength - offset));
}, [6,0], [0,0]);

// 取真实字段目录，检查矮抽屉提供的剩余高度是否能约束长列表；不把未约束等同于
// 系统必定裁切。搜索及末行交付单独走实际回调，不模拟上滑、回顶或系统关闭手势。
pair('012', '0efc5ae1', 'DNS 长目录可缩至末项、清空恢复，并在选择面板退出后交付编辑', rev => {
  const ui = trace('Search','DnsSectionChip','ListItem','SettingsSection','ListRow','DnsOverridePickerRow','Divider','EmptyState');
  const fields = load(rev, tools('DnsOverrideFields'), {}, ['DnsOverrideField','DnsOverrideSection','DNS_OVERRIDE_SECTIONS']);
  const { DnsOverridesPage } = load(rev, tools('DnsOverridesPage'), { DnsOverridesPage: ['Picker','Sections','SectionRows',
    'fields','entry','filteredPickerFields','totalAvailable','hasPickerMatches','PickerSectionRows','appStyle',
    'pickerQuery','pickerSection','addField','DividerLine','openPendingEditor','openEditor','editorShown','reduceMotion'] },
  ['SHEET_NESTED_SCROLL'], { ...ui.env, ...fields, ...theme(rev) });
  const page = Object.assign(new DnsOverridesPage(), { shown: true, pickerShown: true, settings: { entries: {} },
    getUIContext: () => ({}) });
  function picker() {
    ui.draw(() => page.Picker());
    const search = ui.get('Search');
    const list = ui.get('List');
    const parent = ui.get('Column');
    const sections = ui.all('SettingsSection');
    const rows = sections.flatMap(section => ui.draw(section.args[0].rows)
      .filter(row => ['ListRow','DnsOverridePickerRow'].includes(row.type)).map(row => row.args[0]));
    return { search, list, parent, rows };
  }
  const all = picker();
  const last = fields.DNS_OVERRIDE_SECTIONS.at(-1).fields.at(-1);
  assert.equal(all.rows.length, fields.DNS_OVERRIDE_SECTIONS.flatMap(s => s.fields).length);
  // 输入搜索栏和标签的合高及末行高度样本。唯一的带权子列表取剩余空间，
  // 滚到底后再扣除末端偏移才是末行能占的高度。无显式高度上界时不保证可见。
  const bounded = [[196,108,64],[312,120,72],[240,132,96]].map(([height,header,tailHeight]) => {
    if (all.parent.attrs.height !== '100%' || !(all.list?.attrs.layoutWeight > 0)) return false;
    const { contentEndOffset, nestedScroll } = all.list.attrs;
    return height - header - contentEndOffset >= tailHeight && nestedScroll.scrollBackward === 'SELF_FIRST' &&
      nestedScroll.scrollForward === 'PARENT_FIRST';
  });
  all.search?.attrs.onChange(`  ${last.key.toUpperCase()}  `);
  const narrowed = picker();
  narrowed.search?.attrs.onChange('');
  const restored = picker();
  assert.equal(restored.rows.length, all.rows.length);
  const tail = restored.rows.at(-1);
  (tail.onPick ?? tail.onTap)();
  assert.equal(page.pickerShown, false);
  assert.equal(page.editorShown, false);
  page.openPendingEditor();
  assert.equal(page.field.key, last.key);
  assert.equal(page.editorShown, true);
  return [bounded, narrowed.rows.length === 1 && narrowed.rows[0].field === last];
}, [[false,false,false],false], [[true,true,false],true]);

// 观测画笔与绘制指令。纯色圆边缘的源透明度非零即有阶跃；径向渐变要求
// 采样位置严格递增且在圆边缘降为零。不估计抗锯齿、量化或最终屏幕色带。
pair('013', 'ae5c2c15', '回顾拼合柔光在不同时间与缩放下没有同心非透明硬边', rev => {
  class Paint {
    setColor(...channels) { this.color = channels; }
    setAntiAlias(enabled) { this.antialias = enabled; }
    setAlpha(alpha) { this.alpha = alpha; }
    setPathEffect(effect) { this.path = effect; }
    setShaderEffect(effect) { this.shader = effect; }
  }
  const drawing = { Brush: Paint, Pen: Paint, PathEffect: { createDashPathEffect: (...args) => args }, TileMode: token,
    ShaderEffect: { createRadialGradient: (center,radius,colors,mode,stops) => ({ center,radius,colors,mode,stops }) } };
  const { ReplayScene } = load(rev, tools('ContributorReplayScene'), { ReplayScene: ['constructor','resetCursors',
    'imageBrush','fillBrush','glowBrush','solidPen','dashedPen','drawWaves','drawSoftGlow'] },
  ['SPRITE_VARIANTS','SPRITE_PX','SPRITE_PAD','SPRITE_CELL','GHOST_BUCKETS'], { drawing,
    ...load(rev, tools('ContributorReplayModel'), {}, ['ICON_SCALE']) });
  const scene = new ReplayScene({ people: [], tiles: [], ghostDots: [], assembleAt: 0, landedAt: 1000, endAt: 3300 }, 0, false);
  return [[0,1],[330,0.7],[800,1.5]].map(([elapsed,scale]) => {
    const hardEdges = new Set();
    let brush, dx = 0, dy = 0, zoom = 1, visible = false;
    const stack = [];
    const canvas = {
      attachBrush(value) { brush = value; }, detachBrush() { brush = undefined; },
      save() { stack.push([dx,dy,zoom]); }, restore() { [dx,dy,zoom] = stack.pop(); },
      translate(x,y) { dx += x; dy += y; }, scale(x,y) { assert.equal(x,y); zoom *= x; },
      drawCircle(x,y,r) {
        assert.deepEqual([dx + x * zoom,dy + y * zoom], [120,80]);
        assert.ok(r * zoom > 0 && brush.alpha > 0);
        visible = true;
        if (!brush.shader) { hardEdges.add(r * zoom); return; }
        const { center,radius,colors,stops } = brush.shader;
        assert.deepEqual(center, { x, y });
        assert.equal(radius, r);
        assert.equal(stops.length, colors.length);
        assert.ok((colors[0] >>> 24) > 0);
        assert.equal(stops[0], 0);
        assert.equal(stops.at(-1), 1);
        assert.ok(stops.every((s,i) => !i || (s > stops[i-1] && (colors[i] >>> 24) <= (colors[i-1] >>> 24))));
        if ((colors.at(-1) >>> 24) > 0) hardEdges.add(r * zoom);
      }
    };
    scene.elapsed = 1000 + elapsed;
    scene.drawWaves(canvas, 120, 80, scale);
    assert.ok(visible && stack.length === 0);
    return hardEdges.size;
  });
}, [5,5,5], [0,0,0]);
