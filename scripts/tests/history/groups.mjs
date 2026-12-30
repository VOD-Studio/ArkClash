import assert from 'node:assert/strict';
import { comparisons, loadView, token, viewTree } from './view.mjs';

const pair = comparisons('GroupBounds', archive);
const common = {
  $r: (id, ...args) => [id, ...args].join(':'), appAppearance: { palette: {} },
  Color: { Transparent: 0 }, Curve: token, HitTestMode: token, ResponseType: token, ButtonType: token,
  TextOverflow: token, FontWeight: token, Visibility: token, WordBreak: token, EnterKeyType: token,
  Alignment: token, FlexAlign: token, VerticalAlign: token, HorizontalAlign: token, TransitionEffect: token,
  EdgeEffect: token, ContentClipMode: token, BarState: token, ListItemGroupHeaderFooterStyle: token,
  StickyStyle: token, DataOperationType: token, PAGE_GUTTER: 16, FLOATING_BAR_INSET: 80,
  curves: { springMotion: (...values) => values }, UIUtils: { applySync: fn => fn() },
  ForEach: (values, visit) => values.forEach(visit)
};

function archive(rev) {
  const names = ['Row','Column','Stack','Button','AppGlyph','Text','Blank','TextInput','LoadingProgress',
    'ProxyNodeLine','ProxyDelay','ProxyGroupHeader','ProxyPressFeedback','ProxyLatencyChip','Circle','PulseDots',
    'List','ListItem','ListItemGroup','LazyForEach'];
  const { ports: controls, draw, one } = viewTree(names);
  function load(file, { scope = [], classes = {}, ports = {} } = {}) {
    const path = file.includes('/') ? file : `features/proxies/${file}`;
    return loadView(rev, path, classes, scope, { ...common, ...controls, ...ports }, false);
  }
  return { load, draw, one };
}

const ui = scale => ({ getHostContext: () => ({ config: { fontSizeScale: scale } }),
  getMaxFontScale: () => 2, isFollowingSystemFontScale: () => true, animateToImmediately: (_, fn) => fn() });
const metrics = load => load('ProxyMetrics', { scope: true });
const resources = load => load('components/ResourceText', { scope: ['uiResourceText'] });
const text = (tree, value) => tree.one('Text', n => n.arg === value);

pair('001', 'c1e79854', '同组收起、反向展开、再次收起期间，标题始终挂在原生吸顶槽', ({ load, draw, one }) => {
  const client = load('client/Proxies', { scope: ['canonicalProxyType','isProxyGroup','emptyProxyNode','proxyMemberNode',
    'offlineProxySnapshot','snapshotRevision','PROXY_TEST_URL'] });
  const source = load('ProxyListSource', { classes: { ProxyListSource: true } });
  const logic = load('ProxyLogic', { scope: true, ports: client });
  const view = load('ProxyView', { classes: { ProxyGroupView: true, ProxyGroupReveal: true, ProxyNodeRow: true,
    ProxyNodeView: true }, scope: ['buildProxyViews'], ports: { ...client, ...logic, ...source } });
  const { ProxyBrowser } = load('Proxies', { classes: { ProxyBrowser: ['view','query','source','groups','listOffsets',
    'style','availableWidth','toggleGroup','persistView','rebuild'] }, ports: { ...logic, ...view, ...source } });
  const { ProxyGroupList } = load('ProxyGroupList', { classes: { ProxyGroupList: true },
    ports: { ...metrics(load), LazyForEach: (data, visit) => data.values().forEach(visit) } });
  const browser = new ProxyBrowser();
  const nodes = Array.from({ length: 36 }, (_, i) => ({ name: `N${i}`, type: 'Direct' }));
  browser.snapshot = client.offlineProxySnapshot('A', { nodes,
    groups: [{ name: 'G', type: 'Selector', members: nodes.map(n => n.name) }] }, {}, 'rule', false);
  browser.appearance = { style: logic.defaultProxyStyle() };
  const delays = new Map();
  browser.tests = { latest: delays, completedFor: () => delays, phases: new Map(), testingGroups: new Set() };
  browser.selection = { pending: new Map() };
  browser.toggleGroup('G');
  const group = browser.groups[0];
  const list = Object.assign(new ProxyGroupList(), { browser, active: true, motionEnabled: true, contentInset: 64,
    scroller: { currentOffset: () => ({ yOffset: 0 }) }, getUIContext: () => ui(1) });
  const start = draw(() => list.build());
  start.attrs.onAppear();
  start.attrs.onSizeChange({}, { height: 480 });
  one('ListItemGroup').attrs.onAreaChange({}, { globalPosition: { y: 64 }, height: 1800 });
  const slots = [];
  // 只断言标题归属和吸顶资格；不推断设备复用实例或动画帧。
  function frame(expanded, running) {
    const root = draw(() => list.build());
    const header = one('ProxyGroupHeader');
    assert.equal(header.arg.group, group);
    assert.deepEqual([group.expanded, group.reveal.running], [expanded, running]);
    slots.push(root.attrs.sticky === 'Header' && header.parent.parent.name === 'ListItemGroup');
    return header.arg;
  }
  frame(true, false).onToggle();
  frame(false, true).onToggle();
  frame(true, true);
  one('ListItem', n => !!n.attrs.animation).attrs.animation.onFinish();
  frame(true, false).onToggle();
  frame(false, true);
  one('ListItem', n => !!n.attrs.animation).attrs.animation.onFinish();
  frame(false, false);
  return slots;
}, [true,false,false,true,false,true], [true,true,true,true,true,true]);

function earlyHeader(tree) {
  const { ProxyGroupHeader } = tree.load('ProxyGroupHeader', { classes: { ProxyGroupHeader: true },
    ports: resources(tree.load) });
  const actions = [];
  const header = Object.assign(new ProxyGroupHeader(), { online: true, getUIContext: () => ui(1),
    group: { name: 'Group', type: 'Selector', now: 'Node', iconStyle: 'hidden', reveal: { running: false }, lift: 0, floating: 0 },
    onToggle: () => actions.push('toggle'), onLocate: () => actions.push('locate'), onTest: () => actions.push('test') });
  return { header, actions };
}
function owner(node) {
  while (node.name !== 'Button') node = node.parent;
  return node;
}

pair('002', 'd49d9530', '组名与箭头可切换；组头四边中部留白也在折叠键热区', tree => {
  const { header, actions } = earlyHeader(tree);
  const coverage = [];
  for (const scale of [1, 1.5]) for (const expanded of [false, true]) {
    header.textScale = scale;
    header.group.expanded = expanded;
    const root = tree.draw(() => header.build());
    const title = owner(text(tree, header.group.name));
    const arrow = owner(tree.one('AppGlyph', n => n.arg.name === 'chevronDown'));
    for (const target of [title, arrow]) {
      assert.equal(target.attrs.enabled, true);
      target.attrs.onClick();
    }
    assert.deepEqual(actions.splice(0), ['toggle','toggle']);
    // 容器内边距不是子按钮的命中区，按钮自身内边距仍属于按钮。只取边中点内侧 5vp，
    // 避开圆角及右侧工具层；不估算组名、图标或文字的原生测量宽度。
    const pad = root.attrs.padding ?? 0;
    assert.ok(Number.isFinite(pad));
    const gap = (root.attrs.height - title.attrs.height) / 2;
    assert.equal(gap, pad);
    if (expanded) {
      const test = tree.one('Button', n => n.attrs.accessibilityText === 'app.string.proxy_test_current_group');
      assert.ok(test.attrs.height < root.attrs.height - 10);
      if (root.name === 'Stack') assert.ok(test.parent.attrs.margin.right > 5);
    }
    coverage.push([gap < 5, pad < 5 && title.attrs.width === '100%' && arrow === title]);
  }
  return coverage;
}, Array(4).fill([false,false]), Array(4).fill([true,true]));

pair('003', '4e4756ae', '工具中心可达各自动作；测速中和离线禁用不触发折叠', tree => {
  const { header, actions } = earlyHeader(tree);
  header.group.expanded = true;
  const results = [];
  for (const [online, testing] of [[true,false],[true,true],[false,false]]) {
    header.online = online;
    header.group.testing = testing;
    const root = tree.draw(() => header.build());
    const toggle = owner(text(tree, header.group.name));
    const locate = owner(tree.one('AppGlyph', n => n.arg.name === 'locate'));
    const speed = tree.one('Button', n => n.attrs.accessibilityText === 'app.string.proxy_test_current_group');
    const tools = locate.parent;
    assert.equal(speed.parent, tools);
    assert.equal(root.children.at(-1), tools);
    assert.equal(root.children[0], toggle);
    assert.equal(toggle.attrs.enabled, true);
    // 仅讨论兄弟叠层中工具按钮中心。Block 拦子树，Default 允许子按钮；二者均挡下层。
    // 宿主检查可达回调，不替代原生事件分发或设备上的滚动与测速。
    assert.ok(['Block','Default'].includes(tools.attrs.hitTestBehavior));
    for (const tool of [locate, speed]) {
      assert.ok(tool.attrs.width > 0 && tool.attrs.height > 0);
      assert.equal(tool.attrs.enabled, tool === locate || (online && !testing));
      if (tools.attrs.hitTestBehavior === 'Default' && tool.attrs.enabled) tool.attrs.onClick();
      results.push(actions.splice(0));
    }
  }
  return results;
}, [[],[],[],[],[],[]], [['locate'],['test'],['locate'],[],['locate'],[]]);

pair('004', '374f43da', '三档节点卡中协议与延迟同行，宽松档定位不多算第三行', tree => {
  const { load, draw, one } = tree;
  const sizes = metrics(load);
  const ports = { ...resources(load), ...sizes, ...load('ProxyPressFeedback', { classes: { ProxyPressState: true } }) };
  const { ProxyNodeCard } = load('ProxyNodeCard', { classes: { ProxyNodeCard: true }, ports });
  const { ProxyDelay } = load('ProxyDelay', { classes: { ProxyDelay: true }, ports });
  const differences = [];
  for (const scale of [1,1.5,2]) {
    const heights = new Map();
    for (const cardType of ['compact','standard','loose']) {
      const node = { name: 'Edge', type: 'WireGuard', online: true, addressable: true, testable: true };
      const card = Object.assign(new ProxyNodeCard(), { node, cardType, getUIContext: () => ui(scale) });
      card.aboutToAppear();
      let sameLine;
      for (const [phase, delay] of [['idle',0],['running',0],['idle',42],['idle',-1]]) {
        Object.assign(node, { phase, delay });
        const stack = draw(() => card.build());
        const protocol = text(tree, node.type);
        const slot = one('ProxyDelay');
        const info = slot.parent.parent;
        const shared = info.name === 'Row' && protocol.parent === info;
        sameLine ??= shared;
        assert.equal(shared, sameLine);
        const column = one('Column');
        const pad = column.attrs.padding;
        const childrenHeight = column.children.reduce((h, n) => h + n.attrs.height + (n.attrs.margin?.top ?? 0), 0);
        const height = stack.attrs.height;
        assert.equal(height, pad.top + childrenHeight + pad.bottom);
        assert.equal(height, sizes.proxyCardHeight(cardType, scale));
        assert.equal(height, heights.get(cardType) ?? height);
        heights.set(cardType, height);
        const delayView = Object.assign(new ProxyDelay(), slot.arg, { getUIContext: card.getUIContext });
        const button = draw(() => delayView.build());
        assert.equal(button.attrs.visibility, 'Visible');
        assert.ok(button.attrs.height <= (shared ? info : slot.parent).attrs.height);
        if (shared) assert.equal(info.attrs.alignItems, 'Center');
      }
      if (cardType === 'loose') differences.push([sameLine, heights.get('loose') - heights.get('standard')]);
      else assert.ok(sameLine);
    }
    assert.ok(heights.get('compact') < heights.get('standard'));
  }
  return differences;
}, [[false,19],[false,25.5],[false,32]], [[true,0],[true,0],[true,0]]);

function laterHeader(tree) {
  const { load } = tree;
  const labels = load('ProxyLabels', { scope: ['proxyTypeLabel','proxyDelayText','proxyDelayTone','proxyDelayInk','proxyDelayFill'] });
  const { ProxyGroupHeader } = load('ProxyGroupHeader', { scope: true, classes: { ProxyGroupHeader: true },
    ports: { ...metrics(load), ...labels } });
  const group = { name: 'LongContinuousGroup'.repeat(3), chain: 'LongContinuousExit'.repeat(4), type: 'Selector',
    expanded: false, pinned: '', reveal: { running: false }, iconStyle: 'hidden', lift: 0, floating: 0, phase: 'idle', delay: 0 };
  return { group, header: Object.assign(new ProxyGroupHeader(), { group }), labels };
}

pair('005', '37553df4', '清空链路后，同行类型及首选标签回到行首', tree => {
  const { group, header, labels } = laterHeader(tree);
  const emptyGaps = [];
  for (const pin of ['', 'N']) for (const chain of ['', 'A', 'A → B', '']) {
    Object.assign(group, { chain, pinned: pin });
    tree.draw(() => header.titleColumn());
    const chip = text(tree, pin ? 'app.string.proxy_preferred' : labels.proxyTypeLabel(group.type));
    const row = chip.parent;
    const previous = row.children.slice(0, row.children.indexOf(chip));
    if (chain) assert.deepEqual(previous.map(n => n.arg), [chain]);
    else {
      assert.ok(previous.every(n => n.name === 'Text' && n.arg === ''));
      emptyGaps.push(previous.length * row.arg.space);
    }
  }
  return emptyGaps;
}, [6,6,6,6], [0,0,0,0]);

pair('006', '9552cb46', '代理搜索框渐隐终点保持背景色通道，仅透明度归零', ({ load, draw }) => {
  const palette = load('components/AppearancePalette', { scope: ['RGB_MASK','appearanceHex','appearanceFade'] });
  const { ProxySearchField } = load('ProxySearchField', { scope: true, classes: { ProxySearchField: true }, ports: palette });
  const search = new ProxySearchField();
  return [0xfff1f4ff,0xff053e02,0xff000001,0xff000000].map(background => {
    search.appStyle = { palette: { pageBackground: background } };
    const stops = draw(() => search.build()).attrs.linearGradient.colors;
    const [end, at] = stops.at(-1);
    const [start, from] = stops.at(-2);
    assert.equal(start, background);
    assert.ok(from < at && at === 1);
    const argb = typeof end === 'number' ? end : Number.parseInt(end.slice(1), 16);
    assert.ok(Number.isInteger(argb));
    assert.equal(argb >>> 24, 0);
    return (argb & 0xffffff) === (background & 0xffffff);
  });
}, [false,false,false,true], [true,true,true,true]);

// 只扣同一行上实际子项之间的间隔与其他子项的明确内边距。忽略字形宽度，
// 得到长文字即使占满其余空间也无法使用的宽度下界，不声称测出原生截断位置。
function reserved(node) {
  const row = node.parent;
  assert.equal(row.name, 'Row');
  assert.equal(row.attrs.width, '100%');
  return (row.arg?.space ?? 0) * (row.children.length - 1) + row.children.reduce((sum, other) => {
    if (node === other) return sum;
    const pad = other.attrs.padding;
    return sum + (pad?.left ?? 0) + (pad?.right ?? 0);
  }, 0);
}

pair('007', '71439522', '多种类型和手动首选不再分走长链路行的空间', tree => {
  const { group, header, labels } = laterHeader(tree);
  return ['Selector','LoadBalance','Fallback','URLTest'].map(type => {
    group.type = type;
    group.pinned = type === 'URLTest' ? 'A' : '';
    tree.draw(() => header.titleColumn());
    const chip = text(tree, group.pinned ? 'app.string.proxy_preferred' : labels.proxyTypeLabel(type));
    const chain = text(tree, group.chain);
    assert.equal(chain.attrs.flexShrink, 1);
    return [chip.parent === chain.parent, reserved(chain)];
  });
}, Array(4).fill([true,20]), Array(4).fill([false,0]));

pair('008', 'd8bc5ad0', '组名与链路分别独占一行，类型与延迟共享右槽，常见负载变化不挪动槽边界', tree => {
  const { group, header, labels } = laterHeader(tree);
  const { ProxyLatencyChip } = tree.load('ProxyLatencyChip', { classes: { ProxyLatencyChip: true }, ports: labels });
  const results = [];
  for (const pinned of ['', 'A']) {
    group.type = pinned ? 'URLTest' : 'LoadBalance';
    group.pinned = pinned;
    const widths = new Set();
    for (const [phase, delay, content] of [['idle',0,24],['running',0,20],['idle',527,42],['idle',-1,26]]) {
      Object.assign(group, { phase, delay });
      tree.draw(() => header.build());
      const name = text(tree, group.name);
      const chain = text(tree, group.chain);
      const type = text(tree, pinned ? 'app.string.proxy_preferred' : labels.proxyTypeLabel(group.type));
      const slot = tree.one('ProxyLatencyChip');
      assert.notEqual(name.parent, chain.parent);
      assert.equal(reserved(chain), 0);
      assert.equal(slot.arg.testing, phase !== 'idle');
      assert.equal(slot.arg.delayValue, delay);
      const alongside = slot.parent.name === 'Column' && slot.parent === type.parent;
      results.push([reserved(name), alongside]);
      const chip = Object.assign(new ProxyLatencyChip(), slot.arg);
      const row = tree.draw(() => chip.build());
      // 以不同的文字或圆点固有宽度为输入，计入实际构建的标记和间距。只验证这些
      // 输入下的最小宽度约束；不是字体测量，也不保证超长翻译不会撑大胶囊。
      const pad = row.attrs.padding;
      const dot = row.children.find(n => n.name === 'Circle');
      const intrinsic = pad.left + pad.right + content + (dot ? dot.arg.width + row.arg.space : 0);
      widths.add(Math.max(row.attrs.constraintSize.minWidth, intrinsic));
    }
    results.push(widths.size);
  }
  return results;
}, [...Array(4).fill([20,false]),4,...Array(4).fill([20,false]),4], [...Array(4).fill([0,true]),1,...Array(4).fill([0,true]),1]);

pair('009', '39e446b7', '双栏只在外沿保留滚动提示，合并后恢复主栏提示，两栏独立接收滚动', ({ load, draw }) => {
  const sizes = metrics(load);
  const { ProxyGroupList } = load('ProxyGroupList', { classes: { ProxyGroupList: ['build','appStyle','onScrollerReady',
    'onScrollerRelease','syncFloating','headerExtent','gutter','contentInset','textScale'] }, ports: sizes });
  const { KeyedListSource } = load('components/KeyedListSource', { classes: { KeyedListSource: true } });
  const browser = { primary: new KeyedListSource(), secondary: new KeyedListSource() };
  const received = [];
  const lists = [browser.primary,browser.secondary].map((lane, index) => {
    lane.replace([{ key: `G${index}`, expanded: false, floating: 0, lift: 0 }]);
    return Object.assign(new ProxyGroupList(), { lane, browser, scroller: { currentOffset: () => ({ yOffset: 0 }) },
      onListScroll: offset => received.push([index,offset]) });
  });
  return [false,true,false].map(split => {
    browser.split = split;
    const lanes = split ? lists : [lists[0]];
    const roots = lanes.map((list, index) => {
      const root = draw(() => list.build());
      assert.equal(root.arg.scroller, list.scroller);
      root.attrs.onAppear();
      root.attrs.onWillScroll(17 + index, 'Scroll', 'Drag');
      root.attrs.onDisAppear();
      return root;
    });
    assert.deepEqual(received.splice(0), split ? [[0,17],[1,18]] : [[0,17]]);
    if (split) assert.equal(roots[0].attrs.padding.right + roots[1].attrs.padding.left, sizes.PROXY_LANE_GAP);
    // 统计每次滚动时可申请显示的右边缘，按实际栏序区分中缝和外沿，不预测系统消隐时机。
    return roots.flatMap((root, i) => {
      assert.ok(['Off','Auto'].includes(root.attrs.scrollBar));
      return root.attrs.scrollBar === 'Off' ? [] : [i === roots.length - 1 ? '外沿' : '中缝'];
    });
  });
}, [['外沿'],['中缝','外沿'],['外沿']], [['外沿'],['外沿'],['外沿']]);
