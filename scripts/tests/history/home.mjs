import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';

const ts = createRequire(import.meta.url)(process.env.ARKCLASH_TYPESCRIPT);
const prefix = 'entry/src/main/ets/';
const path = file => prefix + (file.includes('/') ? file : 'features/home/' + file) + '.ets';
let caseNumber = 0;

// 只读取两棵历史树中的指定文件，不检出、不执行历史构建脚本。每例分别断言旧错误和新行为，
// 解析错误、缺少依赖、意外异常均直接中断，不计为复现成功。
async function pair(row, sha, file, title, run, bad, good) {
  const id = `OldHome-${String(++caseNumber).padStart(3, '0')}`;
  const before = await run(historical(sha + '^'));
  const after = await run(historical(sha));
  assert.deepEqual(before, bad, `${id} ${sha}^ ${title}`);
  assert.deepEqual(after, good, `${id} ${sha} ${title}`);
  assert.notDeepEqual(before, after);
  const diff = `${JSON.stringify(before)} → ${JSON.stringify(after)}`;
  console.log(`${id} Home-${row} ${sha}^ → ${sha} ${title}：${diff}`);
}

// 将所测文件里 ArkUI 的容器子块改成同步回调；属性链、分支、参数表达式和事件回调
// 均执行原代码。记录交给组件的参数，不模拟渲染、依赖跟踪、动画插值或系统返回栈。
function lower(source) {
  const blocks = [];
  return source.replace(/\bstruct(?=\s+\w+\s*\{)/g, 'class').replaceAll('$$this.', 'this.')
    .replace(/(normal|pressed|disabled): \{\s*\./g, '$1: () => { style.')
    .replace(/(DashboardLoadingRotation\(\{[^\n]+,)\n +/g, '$1 ')
    .split('\n').map(line => {
      const opening = line.match(/^( {4,})[A-Z]\w*\(.*\) \{$/);
      if (opening) {
        blocks.push(opening[1]);
        return line.slice(0, -2) + '.children(() => {';
      }
      if (blocks.length && line === blocks.at(-1) + '}') {
        blocks.pop();
        return line + ')';
      }
      return line;
    }).join('\n');
}

function historical(rev) {
  const read = file => execFileSync('git', ['show', `${rev}:${file}`], { encoding: 'utf8' });
  const calls = [];
  let parent;
  const all = name => calls.filter(c => c.name === name);
  const one = name => { const matches = all(name); assert.equal(matches.length, 1, name); return matches[0]; };
  const env = {
    $r: (name, ...args) => args.length ? [name, ...args] : name,
    uiResourceText: (_, resource) => resource,
    curves: { cubicBezierCurve: (...args) => args }, ReplaceSymbolEffect: class {},
    sheetMaterial: () => 'sheet', DASHBOARD_CARD: 'card', HEADER_ACTION: 'action', HEADER_ICON_SIZE: 22,
    appAppearance: { fontFamily: 'system', palette: { brand: 'brand', track: 'track', tileBackground: 'tile', cardBackground: 'card' } },
    ObservedV2: type => type, Trace: () => {},
    ForEach: (items, body, key) => {
      calls.push({ name: 'ForEach', keys: items.map((item, index) => key(item, index)), parent });
      items.forEach((item, index) => body(item, index));
    }
  };
  for (const name of ['Curve', 'PlayMode', 'HitTestMode', 'ButtonType', 'ButtonStyleMode', 'Color', 'EffectScope',
    'SheetSize', 'TextOverflow', 'TextHeightAdaptivePolicy', 'HorizontalAlign', 'VerticalAlign', 'Alignment',
    'FontWeight', 'TextAlign', 'Axis', 'BarState', 'EdgeEffect', 'FlexAlign', 'Visibility', 'WordBreak']) {
    env[name] = new Proxy({}, { get: (_, prop) => `${name}.${prop}` });
  }
  for (const name of ['Button', 'Column', 'Row', 'Stack', 'Text', 'Span', 'Circle', 'List', 'ListItem', 'Shape',
    'Path', 'SymbolGlyph', 'LoadingProgress', 'DashboardGroupAvatar', 'DashboardGroupRow', 'DashboardCardHeader',
    'DashboardFigure', 'DashboardRunButton', 'DashboardLoadingRotation', 'DashboardIpQuality', 'DashboardCountryBadge',
    'AppGlyph', 'HomePage', 'DashboardTab', 'ProfileDetailsSheet', 'ProfileImportSheet', 'NodeSheet', 'NodeGroupChip',
    'LeafBadge', 'LongPressGesture']) {
    env[name] = (...args) => {
      const call = { name, arg: args[0], attrs: {}, parent };
      calls.push(call);
      const chain = new Proxy({}, { get: (_, prop) => (...values) => {
        if (prop === 'children') {
          parent = call;
          try { values[0](); } finally { parent = call.parent; }
        } else {
          call.attrs[prop] = values.length === 1 ? values[0] : values;
        }
        return chain;
      } });
      return chain;
    };
  }
  function compile(text, globals = {}) {
    const result = ts.transpileModule(text, {
      reportDiagnostics: true,
      compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS, experimentalDecorators: true }
    });
    assert.deepEqual(result.diagnostics.map(d => d.messageText), []);
    const scope = { ...env, ...globals };
    const exports = {};
    new Function(...Object.keys(scope), 'exports', `(() => {${result.outputText}\n})();`)(...Object.values(scope), exports);
    return exports;
  }
  function load(file, fields = [], globals = {}, scope = [], type = file.split('/').at(-1)) {
    const text = lower(read(path(file)));
    const ast = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);
    const keep = [];
    for (const node of ast.statements) {
      const name = ts.isVariableStatement(node) ? node.declarationList.declarations[0].name.getText(ast) : node.name?.text;
      if (scope.includes(name)) keep.push(node.getText(ast));
      if (ts.isClassDeclaration(node) && name === type && fields.length) {
        const methods = node.members.filter(m => fields.includes(m.name?.getText(ast))).map(m => {
          const start = ts.getDecorators(m)?.at(-1)?.end ?? m.getStart(ast);
          // Index 只运行首页 Tab 的实参和闭包，排除其它页签、工具、系统窗口。
          if (type === 'Index' && m.name.text === 'build') {
            const home = [];
            const visit = n => {
              if (ts.isCallExpression(n) && ['HomePage', 'DashboardTab'].includes(n.expression.getText(ast))) home.push(n.getText(ast));
              ts.forEachChild(n, visit);
            };
            visit(m);
            assert.equal(home.length, 1);
            return `build() { ${home[0]} }`;
          }
          return text.slice(start, m.end);
        });
        keep.push(`export class ${name} {\n${methods.join('\n')}\n}`);
      }
    }
    return compile(keep.join('\n'), globals);
  }
  return { all, one, calls, read, load, module: file => compile(read(path(file))),
    draw: (owner, method = 'build') => { calls.length = 0; owner[method](); return calls; } };
}

const uiContext = () => ({ px2vp: x => x });
const appearance = ['appStyle', 'build'];
const labels = h => h.load('DashboardIpQuality', [...appearance, 'Labels', 'qualityColor', 'qualityTextColor',
  'qualityBackgroundColor'], {}, ['exitIpTypeLabel', 'exitIpQualityLabel']).DashboardIpQuality;

await pair('032', '416f1847', 'DashboardIpQuality', '无质量时只保留类型；忙态、恢复和再次失去结果不残留等级', h => {
  const card = new (labels(h))();
  card.getUIContext = uiContext;
  const show = (busy, quality) => {
    Object.assign(card, { busy, quality });
    h.draw(card);
    return h.all('Text').map(t => t.arg.replace('app.string.dash_ip_', ''));
  };
  assert.deepEqual(show(true), []);
  const unknown = show(false);
  for (const level of ['good', 'normal', 'risky']) {
    assert.deepEqual(show(false, { type: 'mobile', level }), ['mobile', `quality_${level}`]);
    assert.deepEqual(show(false), unknown);
  }
  return unknown;
}, ['type_unknown', 'quality_unknown'], ['type_unknown']);

await pair('010', 'c4ebb2f1', 'DashboardConnections', '无统计样本时点击不再打开明细，卡片明确提示开发中', h => {
  const { DashboardConnections } = h.load('DashboardConnections', ['build', 'details', 'Counts', 'count', 'stale', 'Details']);
  const card = Object.assign(new DashboardConnections(), { interactive: true, visible: true,
    conn: { connected: false }, stats: { received: false, failed: false, sampledAt: 0 } });
  const root = h.draw(card)[0];
  root.attrs.onClick?.();
  return [Boolean(card.details), h.all('Text').some(t => t.arg === 'app.string.coming_soon')];
}, [true, false], [false, true]);

await pair('011', '7823523e', 'pages/Index', '从首页打开当前配置详情或添加配置均不请求跳转页签', h => {
  const { Index } = h.load('pages/Index', ['tab', 'topInset', 'activeProfile', 'summaryGroupIcons', 'build'], {}, ['Tab']);
  const item = { id: 'local', name: 'Local', state: {} };
  const profiles = { items: [item], active: () => item, ready: true };
  const requests = [];
  const page = Object.assign(new Index(), { profiles, getUIContext: uiContext, insets: { top: 0 }, scrollers: [{}],
    conn: {}, foreground: true, tabs: { changeIndex: i => requests.push(i) } });
  h.draw(page);
  let owner = page;
  if (h.all('DashboardTab').length) {
    const { DashboardTab } = h.load('pages/DashboardTab', ['activeProfile', 'summaryGroupIcons', 'Details', 'Import', 'build']);
    owner = Object.assign(new DashboardTab(), h.one('DashboardTab').arg, { conn: page.conn });
    h.draw(owner);
  }
  const home = h.one('HomePage').arg;
  assert.equal(home.profileId, item.id);
  home.onOpenProfile();
  if (owner !== page) {
    assert.equal(owner.detailShown, true);
    h.draw(owner, 'Details');
    assert.equal(h.one('ProfileDetailsSheet').arg.item, item);
    owner.detailShown = false;
    const sheet = h.draw(owner).find(c => c.attrs?.bindSheet?.[2].onDisappear);
    sheet.attrs.bindSheet[2].onDisappear();
    assert.equal(owner.detailItem, undefined);
  } else assert.equal(page.profileDetailRequested, item.id);
  profiles.items = []; profiles.ready = false; profiles.active = () => undefined;
  h.draw(owner);
  h.one('HomePage').arg.onAddProfile();
  assert.equal(owner.addShown ?? page.profileSheetRequested, true);
  return requests;
}, [2, 2], []);

function runtime(h) {
  const { ConnectionState, Connection } = h.load('client/Connection', ['connected', 'busy'], {}, ['ConnectionState']);
  const controls = h.module('HomeRunControls');
  const { DashboardStatus } = h.load('DashboardStatus', ['build', 'appearsStarted', 'shouldStop', 'statusText', 'Details', 'Decoration'],
    { ...controls, ConnectionState, ...h.module('DashboardShapePaths') }, ['START_CURVE', 'STOP_CURVE']);
  const conn = Object.assign(new Connection(), { state: ConnectionState.Connected, intent: 'started', forward: 'running',
    sessionMode: 'tun', tunAttached: true, listenersOpen: true, hostState: 'running', error: '' });
  const status = Object.assign(new DashboardStatus(), { conn, visible: true, motionEnabled: true, probe: {},
    settings: { hideIp: false }, interactive: true, profileReady: true });
  return { conn, status, ConnectionState };
}

await pair('016', '8701631d', 'DashboardStatus', '进入断开状态即撤掉已启动反馈，不等待运行意图或残留资源清空', h => {
  const { conn, status, ConnectionState } = runtime(h);
  assert.equal(status.appearsStarted(), true);
  conn.state = ConnectionState.Disconnecting;
  const result = [status.appearsStarted()];
  Object.assign(conn, { intent: 'stopped', forward: 'failed', tunAttached: false });
  result.push(status.appearsStarted());
  conn.state = ConnectionState.Disconnected;
  assert.equal(status.appearsStarted(), true);
  conn.listenersOpen = false;
  assert.equal(status.appearsStarted(), false);
  return result;
}, [true, true], [false, false]);

await pair('017', 'b94fbbb3', 'DashboardStatus', '浅色和深色资源中，运行中与优质出口标签的前景和底色一致', h => {
  const { status } = runtime(h);
  const quality = Object.assign(new (labels(h))(), { quality: { type: 'mobile', level: 'good' } });
  h.draw(status);
  const chip = h.all('Text').find(t => t.arg === 'app.string.chip_running');
  h.draw(quality);
  const label = h.all('Span').find(t => t.arg === 'app.string.dash_ip_quality_good').parent;
  return ['base', 'dark'].map(theme => {
    const colors = JSON.parse(h.read(`entry/src/main/resources/${theme}/element/color.json`)).color;
    const resolve = id => colors.find(e => `app.color.${e.name}` === id).value;
    assert.equal(resolve(chip.attrs.fontColor), resolve(label.attrs.fontColor));
    return resolve(chip.parent.attrs.backgroundColor) === resolve(label.attrs.backgroundColor);
  });
}, [false, false], [true, true]);

await pair('014', 'cffbbf3c', 'DashboardRunButton', '忙态结束后保留可淡出的加载图形；旧结束回调不打断新一轮', h => {
  const { DashboardRunButton } = h.load('DashboardRunButton', ['build', 'loadingGeneration', 'loadingShown', 'syncLoading',
    'loadingAnimation', 'aboutToAppear', 'aboutToDisappear'], h.module('DashboardShapePaths'), ['START_CURVE', 'RUN_BUTTON_SHAPE']);
  const button = Object.assign(new DashboardRunButton(), { getUIContext: uiContext, motionEnabled: true, visible: true,
    available: true, busy: true, running: false });
  button.aboutToAppear?.();
  function loading(busy) {
    button.busy = busy;
    button.syncLoading?.();
    h.draw(button);
    return h.all('LoadingProgress')[0]?.attrs;
  }
  assert.equal(loading(true).enableLoading, true);
  const fade = loading(false);
  const next = loading(true);
  fade?.animation.onFinish();
  assert.equal(next.enableLoading, true);
  h.draw(button);
  assert.equal(h.one('LoadingProgress').attrs.enableLoading, true);
  const stop = loading(false);
  stop?.animation.onFinish();
  h.draw(button);
  assert.ok(!h.all('LoadingProgress')[0]?.attrs.enableLoading);
  return Boolean(fade?.enableLoading && fade.opacity === 0 && fade.animation.duration > 0);
}, false, true);

await pair('023', 'cf425a1a', 'DashboardStatus', '背景和拨片仅在可见启停时请求循环旋转；稳定、隐藏和减弱动画时停止', h => {
  const { status, conn, ConnectionState } = runtime(h);
  const { RunButtonFace } = h.load('DashboardRunButton', ['build', 'loadingGeneration', 'loadingShown', 'syncLoading',
    'loadingAnimation'], {}, ['RUN_BUTTON_SHAPE', 'START_CURVE', 'STOP_CURVE'], 'RunButtonFace');
  let Rotation;
  const loops = {};
  function spinning(owner) {
    const container = h.all('DashboardLoadingRotation')[0];
    if (container) {
      Rotation ??= h.load('DashboardLoadingRotation', ['build', 'looping', 'duration', 'appeared', 'syncAnimation']).DashboardLoadingRotation;
      const loop = loops[owner] ??= new Rotation();
      Object.assign(loop, container.arg, { content: () => {} });
      if (!loop.appeared) h.draw(loop)[0].attrs.onAppear();
      loop.syncAnimation();
      h.draw(loop);
    }
    return h.calls.some(c => c.attrs?.rotate?.angle !== 0 && c.attrs?.animation?.iterations === -1 && c.attrs.animation.duration > 0);
  }
  function sample(state, visible = true, motion = true) {
    conn.state = state;
    status.visible = visible; status.motionEnabled = motion;
    h.draw(status);
    const face = Object.assign(new RunButtonFace(), h.one('DashboardRunButton').arg);
    const background = spinning('background');
    face.syncLoading(); h.draw(face);
    const button = spinning('button');
    assert.equal(button, background);
    return button;
  }
  const { Disconnected, Connecting, Connected, Disconnecting } = ConnectionState;
  const states = [sample(Connected), sample(Disconnecting), sample(Disconnecting, false), sample(Disconnecting, true, false)];
  for (const loop of Object.values(loops)) {
    loop.motionEnabled = true; loop.syncAnimation(); assert.equal(loop.looping, true);
    h.draw(loop)[0].attrs.onDisAppear(); assert.equal(loop.looping, false);
  }
  Object.assign(conn, { intent: 'stopped', forward: 'stopped', listenersOpen: false, tunAttached: false });
  states.push(sample(Disconnected));
  Object.assign(conn, { intent: 'started', forward: 'preparing' });
  states.push(sample(Connecting));
  Object.assign(conn, { forward: 'running', tunAttached: true });
  states.push(sample(Connected));
  return states;
}, [false, false, false, false, false, false, false], [false, true, false, false, false, true, false]);

await pair('006', '5bdeb702', 'DashboardGroups', '四头像与余数的声明宽度不超过窄栏，在线与离线摘要总数及余数正确', h => {
  const { DashboardGroups } = h.load('DashboardGroups', ['build', 'names', 'avatarSize', 'avatarCount', 'iconSource', 'figureWidth']);
  const { DashboardGroupAvatar } = h.load('DashboardGroupAvatar', ['build', 'Monogram', 'mark', 'badgeSize', 'iconSource'],
    {}, ['dashboardGroupMonogram', 'DASHBOARD_GROUP_LETTER', 'DASHBOARD_GROUP_EXTEND', 'DASHBOARD_GROUP_PICTURE', 'DASHBOARD_GROUP_GRAPHEME']);
  const results = [];
  for (const [count, width, connected] of [[4, 120, false], [5, 144, true], [17, 160, false], [5, 384, true]]) {
    const names = Array.from({ length: count }, (_, i) => `G${i}`);
    const owner = Object.assign(new DashboardGroups(), { conn: { connected, mode: 'rule' },
      summaryGroups: connected ? [] : names, summary: connected ? { groups: names, delay: 0 } : undefined });
    const area = h.draw(owner).find(c => c.attrs?.onAreaChange);
    area?.attrs.onAreaChange({}, { width });
    h.draw(owner);
    assert.equal(h.all('Span')[0].arg, String(count));
    const avatars = h.all('DashboardGroupAvatar');
    assert.deepEqual(avatars.map(a => a.arg.groupName), names.slice(0, 4));
    const remainder = h.all('Text').filter(t => t.arg?.startsWith('+'));
    assert.deepEqual(remainder.map(t => t.arg), count === 4 ? [] : [`+${count - 4}`]);
    // 比较传入的实际尺寸及间距预算，不断言 ArkUI 的像素位置。旧版即便完全兑现负间距也超宽。
    let right = 0;
    for (const badge of [...avatars, ...remainder]) {
      const w = badge.name === 'Text' ? badge.attrs.width :
        h.draw(Object.assign(new DashboardGroupAvatar(), badge.arg))[0].attrs.width;
      const x = badge.attrs.position?.x ?? (right ? right + badge.parent.arg.space : 0);
      assert.ok(w > 0 && x >= 0 && (right === 0 || x < right && x + w > right));
      right = x + w;
    }
    results.push(right <= width);
  }
  return results;
}, [false, false, false, true], [true, true, true, true]);

await pair('042', '8cf6b6ca', 'DashboardLan', '内网地址首次失败可重试；有地址后刷新失败不覆盖读数，随后可恢复', async h => {
  const samples = [null, '192.0.2.1', null, '192.0.2.2'];
  const { DashboardLan } = h.load('DashboardLan', ['refresh', 'generation', 'address', 'networkName'], {
    lanNetwork: async () => {
      const address = samples.shift();
      if (address === null) throw new Error('offline');
      return { address, bearer: 'wifi', ssid: '' };
    }
  });
  const card = Object.assign(new DashboardLan(), { visible: true });
  const labels = [];
  for (let i = 0; i < 4; i++) {
    await card.refresh();
    assert.equal(card.networkName(), i % 2 ? 'Wi-Fi' : 'app.string.dash_retry');
    labels.push(card.address());
  }
  return labels;
}, ['app.string.dash_lan_failed', '192.0.2.1', 'app.string.dash_lan_failed', '192.0.2.2'],
   ['app.string.dash_lan_failed', '192.0.2.1', '192.0.2.1', '192.0.2.2']);

await pair('042', '8cf6b6ca', 'DashboardLanProxy', '读取端口或局域网开关失败时保留最后完整读数，断开则清空', async h => {
  let fault = '';
  const { DashboardLanProxy } = h.load('DashboardLanProxy', ['refresh', 'generation', 'detail', 'desired'], {
    getProxyPort: async () => {
      if (fault === 'port') throw new Error('offline');
      return fault === 'allow' ? 8081 : 8080;
    },
    getAllowLan: async () => {
      if (fault === 'allow') throw new Error('offline');
      return true;
    }
  });
  const card = Object.assign(new DashboardLanProxy(), { visible: true, context: {}, conn: { connected: true } });
  const results = [];
  for (const stage of ['port', 'allow']) {
    fault = ''; await card.refresh();
    assert.deepEqual(card.detail(), ['app.string.dash_lan_port', 8080]);
    fault = stage; await card.refresh();
    results.push([card.port, card.desired()]);
  }
  card.conn.connected = false;
  await card.refresh();
  assert.deepEqual([card.port, card.desired()], [0, false]);
  return results;
}, [[0, false], [0, false]], [[8080, true], [8080, true]]);

await pair('042', '8cf6b6ca', 'DashboardUsage', '今日流量改变时更新柱高和读数，七天的行标识保持不变', h => {
  const { DashboardUsage } = h.load('DashboardUsage', [...appearance, 'today', 'barHeight', 'bars', 'spoken'],
    { ...h.module('DashboardFormat'), ...h.load('client/TrafficUsage', [], {}, ['USAGE_DAYS']) },
    ['BAR_AREA_WIDTH', 'BAR_AREA_HEIGHT', 'BAR_MIN_HEIGHT', 'DAY_INDICES']);
  const owner = Object.assign(new DashboardUsage(), { getUIContext: uiContext, usage: { days: [100, 0, 0, 0, 0, 0, 10] } });
  const sample = amount => {
    owner.usage.days[6] = amount;
    h.draw(owner);
    const keys = h.one('ForEach').keys;
    assert.equal(new Set(keys).size, 7);
    assert.equal(h.all('Text')[0].arg, `${amount} B`);
    return { keys, height: h.all('Column').at(-1).attrs.height };
  };
  const first = sample(10), second = sample(50), third = sample(200);
  assert.ok(first.height < second.height && second.height < third.height);
  return [second, third].map(frame => frame.keys.filter((key, i) => key !== first.keys[i]).length);
}, [1, 2], [0, 0]);

function groups(h, getGroupRows) {
  const row = h.load('DashboardGroupRow', [], {}, ['DashboardGroupItem', 'DashboardGroupRowContext', 'DASHBOARD_GROUP_DELAY_MIN_WIDTH']);
  const { DashboardGroups } = h.load('DashboardGroups', [...appearance, 'aboutToAppear', 'sync', 'syncItems', 'syncRowContext',
    'refresh', 'generation', 'target', 'rows', 'itemPool', 'visibleItems', 'totalCount', 'rowContext', 'names', 'hint',
    'isDirect', 'displayRows'], { ...row, getGroupRows }, ['MAX_ROWS', 'GROUP_ROW_HEIGHT', 'GROUP_PLACEHOLDER_HEIGHT', 'DIRECT_OPACITY']);
  const card = Object.assign(new DashboardGroups(), { context: {}, visible: true, profileReady: true, profileLoaded: true,
    profileId: 'local', interactive: true, summaryGroups: [], conn: { connected: true, coreReady: true, mode: 'rule' } });
  card.aboutToAppear();
  return card;
}

await pair('043', 'add20121', 'DashboardGroups', '在线摘要断开时保持行数、节点和超额数量，切换配置才清空', async h => {
  const rows = Array.from({ length: 7 }, (_, i) => ({ name: `G${i}`, node: `N${i}`, delay: 10 }));
  const card = groups(h, async () => rows);
  assert.equal(card.loading, true);
  await Promise.resolve();
  const sample = () => {
    h.draw(card);
    const names = h.all('DashboardGroupRow').map(c => c.arg.item?.node ?? c.arg.nodeName);
    const more = h.all('Text').find(t => t.arg[0] === 'app.string.dash_groups_more')?.arg[1] ?? 0;
    return [names.join(','), more];
  };
  assert.deepEqual(sample(), ['N0,N1,N2,N3', 3]);
  card.conn.connected = card.conn.coreReady = false; card.sync();
  const disconnected = sample();
  card.profileId = 'other'; card.sync();
  assert.deepEqual(sample(), ['', 0]);
  return disconnected;
}, ['', 0], ['N0,N1,N2,N3', 3]);

await pair('043', 'add20121', 'DashboardGroups', '组数据返回、延迟更新和切换直连模式时保留同组行标识', async h => {
  let rows = [{ name: 'A', node: 'A1', delay: 20 }, { name: 'B', node: 'B1', delay: 5 }];
  const card = groups(h, async () => rows);
  await Promise.resolve();
  const sample = () => {
    h.draw(card);
    return h.all('ForEach')[0]?.keys ?? [];
  };
  const keys = sample();
  assert.equal(keys.length, 2);
  rows = [{ name: 'A', node: 'A2', delay: 140 }, { name: 'B', node: 'B1', delay: 10 }];
  await card.refresh();
  const refreshed = sample();
  const first = h.all('DashboardGroupRow')[0].arg;
  assert.deepEqual([first.item?.node ?? first.nodeName, first.item?.delay ?? first.delay], ['A2', 140]);
  card.conn.mode = 'direct'; card.sync();
  const direct = sample();
  return [refreshed, direct].map(frame => frame.filter((key, i) => key === keys[i]).length);
}, [0, 0], [2, 2]);

function sheetFor(h) {
  const { NodeSheet } = h.load('pages/NodeSheet', [...appearance, 'selection', 'current', 'Header', 'GroupChips', 'initialChip',
    'SkeletonList', 'SkeletonChips', 'group', 'settlePick'], {}, ['NodeGroupSelection', 'NODE_ROW_HEIGHT', 'SKELETON_ROWS',
      'SKELETON_CHIPS', 'NODE_DELAY_MIN_WIDTH']);
  return Object.assign(new NodeSheet(), { initialGroup: 'A', current: 'A', summary: { groups: [{ name: 'A' }, { name: 'B' }] },
    browser: { loading: true, groups: [] }, appStyle: { palette: {}, headerMaterial: () => 'header' } });
}
const sheetGroups = () => ['A', 'B'].map(name => ({ name, key: `group-${name}`, nodes: [] }));
await pair('046', 'cfaa18e2', 'pages/NodeSheet', '多组摘要加载时预留与就绪胶囊栏等高的行；单组不预留', h => {
  const sheet = sheetFor(h);
  const space = () => {
    const root = h.draw(sheet)[0];
    const children = h.calls.filter(c => c.parent === root);
    assert.equal(children[0].name, 'Row');
    return children.slice(1, -1).map(c => c.attrs.height);
  };
  const loading = space();
  sheet.summary.groups.pop();
  assert.deepEqual(space(), []);
  sheet.browser.groups = sheetGroups();
  h.draw(sheet, 'GroupChips');
  const height = h.one('List').attrs.height;
  assert.ok(height > 0);
  return loading.length === 1 && loading[0] === height;
}, false, true);

await pair('046', 'cfaa18e2', 'pages/NodeSheet', '往返切换代理组，选中状态变化不重建同组胶囊标识', h => {
  const sheet = sheetFor(h);
  sheet.browser.groups = sheetGroups();
  sheet.browser.loading = false;
  sheet.settlePick();
  const sample = () => { h.draw(sheet, 'GroupChips'); return h.one('ForEach').keys; };
  const before = sample();
  assert.equal(new Set(before).size, 2);
  h.all('NodeGroupChip')[1].arg.onPress();
  assert.equal(sheet.group().name, 'B');
  const next = sample();
  h.all('NodeGroupChip')[0].arg.onPress();
  assert.equal(sheet.group().name, 'A');
  assert.deepEqual(sample(), before);
  return next.filter((key, i) => key === before[i]).length;
}, 0, 2);

for (const sha of ['af2be444', '088e9b54']) {
  await pair('063', sha, 'pages/NodeSheet', '选中、固定或再点已选节点均不关闭；待定和失败也保持打开', h => {
    const timers = new Map();
    let id = 0;
    const flush = () => { for (const fn of timers.values()) fn(); timers.clear(); };
    const { DashboardTab } = h.load('pages/DashboardTab', ['Nodes']);
    const { NodeSheet } = h.load('pages/NodeSheet', ['group', 'pick', 'picking', 'closeTimer', 'closeSoon',
      'settlePick', 'syncGroupSelection', 'selection'], {
      setTimeout: fn => { timers.set(++id, fn); return id; }, clearTimeout: handle => timers.delete(handle)
    }, ['NodeGroupSelection', 'CLOSE_DELAY_MS']);
    const results = [];
    for (const mode of ['selected', 'pinned', 'already', 'failed']) {
      const owner = Object.assign(new DashboardTab(), { visible: true, nodeShown: true, nodeGroup: 'B', store: { ready: true } });
      h.draw(owner, 'Nodes');
      const group = { name: 'B', type: mode === 'pinned' ? 'URLTest' : 'Selector', nodes: [] };
      const picks = [];
      const sheet = Object.assign(new NodeSheet(), h.one('NodeSheet').arg, { browser: { groups: [{ name: 'A' }, group],
        choose: (...args) => picks.push(args) } });
      sheet.current = sheet.initialGroup;
      const publish = node => {
        group.nodes = [node];
        (sheet.syncGroupSelection ?? sheet.settlePick).call(sheet);
        flush();
        assert.equal(sheet.selection.name, 'B');
      };
      const node = { id: 'N', selectable: true, selected: mode === 'already' };
      publish(node);
      sheet.pick(node);
      if (mode !== 'already') {
        assert.deepEqual(picks, [['B', 'N']]);
        publish({ ...node, pending: true });
        assert.equal(owner.nodeShown, true);
        publish({ ...node, selected: mode === 'selected', pinned: mode === 'pinned' });
      } else flush();
      results.push(owner.nodeShown);
    }
    return results;
  }, [false, false, false, true], [true, true, true, true]);
}

await pair('042', '8cf6b6ca', 'DashboardExit', '出口地址行加载到失败或长地址恢复时声明占高不变，断开仍留质量行', h => {
  const { DashboardExit } = h.load('DashboardExit', ['build', 'Details', 'Leaf', 'loadingExit', 'countryCode', 'address', 'origin']);
  const card = Object.assign(new DashboardExit(), { interactive: true, settings: { hideIp: false },
    conn: { connected: true }, appStyle: { palette: {}, sheetMaterial: () => 'sheet' } });
  const sample = probe => {
    card.probe = probe;
    const root = h.draw(card)[0];
    const line = h.calls.filter(c => c.parent === root)[1];
    const { height, margin } = line.attrs;
    assert.ok(height > 0 && margin.top >= 0);
    return height + margin.top + (margin.bottom ?? 0);
  };
  const loading = sample({ busy: true });
  const failed = sample({ failed: true });
  assert.equal(h.all('Text')[0].arg, 'app.string.dash_exit_failed');
  const result = { ip: '2001:db8:ffff:ffff:ffff:ffff:ffff:ffff', countryCode: 'GB', country: 'GB', org: 'example' };
  assert.equal(sample({ result }), failed);
  assert.equal(h.all('Text')[0].arg, result.ip);
  card.settings.hideIp = true;
  assert.equal(sample({ result }), failed);
  assert.equal(h.all('Text')[0].arg, '*****');
  card.conn.connected = false;
  assert.equal(sample({}), failed);
  return [loading - failed, h.all('DashboardIpQuality')[0]?.attrs.visibility === 'Visibility.Hidden'];
}, [-4, false], [0, true]);

await pair('043', 'add20121', 'DashboardGroups', '双行加载骨架与两条真实分组行同高，按组件声明高度和行距比较', async h => {
  const deps = { ...h.module('components/NameMonogram'),
    ...h.load('components/NodeRegion', [], {}, ['NODE_FLAG', 'REGIONAL_INDICATOR_A', 'nodeRegionCode']) };
  const { DashboardGroupRow } = h.load('DashboardGroupRow', [...appearance, 'leafCode', 'tested', 'tint', 'tintBackground'],
    deps, ['FAST_DELAY_MS', 'SLOW_DELAY_MS', 'DASHBOARD_GROUP_DELAY_MIN_WIDTH']);
  const card = groups(h, async () => [{ name: 'A', node: 'A1', delay: 999 }, { name: 'B', node: '', delay: 0 }]);
  assert.equal(card.loading, true);
  h.draw(card);
  const skeleton = h.one('ForEach').parent;
  const lines = h.all('Row').filter(c => c.parent === skeleton);
  assert.equal(lines.length, 2);
  const budget = lines[0].attrs.height + lines[1].attrs.height + (skeleton.arg?.space ?? 0);
  if (skeleton.attrs.height !== undefined) assert.equal(budget, skeleton.attrs.height);
  await Promise.resolve();
  assert.equal(card.loading, false);
  h.draw(card);
  const items = h.all('DashboardGroupRow');
  assert.equal(items.length, 2);
  const real = items.map(item => {
    const button = h.draw(Object.assign(new DashboardGroupRow(), item.arg))[0];
    assert.equal(button.attrs.padding, 0);
    const row = h.all('Row').find(c => c.parent === button);
    assert.ok(row.attrs.height > 0);
    return row.attrs.height;
  });
  return [budget, real[0] + real[1]];
}, [104, 112], [112, 112]);

console.log(`首页历史回放通过 ${caseNumber} 组`);
