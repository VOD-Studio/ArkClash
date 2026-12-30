import assert from 'node:assert/strict';
import test from 'node:test';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join, relative, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const { loadComponent } = await import(pathToFileURL(resolve('scripts/tests/arkui-controls.mjs')));
const base = resolve('entry/src/main/ets/components');
function regression(key, fixed, title, run) {
  test(`${key} ${fixed} ${title}`, async t => {
    const tmp = mkdtempSync(join(tmpdir(), 'ark-prior-'));
    t.after(() => rmSync(tmp, { recursive: true, force: true }));
    const exercise = rev => run((file, imports = {}, globals = {}, selection, expose = '') => {
      const disk = join(tmp, file.split('/').at(-1));
      const source = execFileSync('git', ['show', `${rev}:${join('entry/src/main/ets/features', file)}.ets`]);
      writeFileSync(`${disk}.ets`, source + '\n' + expose);
      return loadComponent(relative(base, disk), imports, globals, selection);
    });
    await assert.rejects(async () => exercise(`${fixed}^`), error => {
      if (error.code !== 'ERR_ASSERTION' || !error.message.includes(title)) return false;
      t.diagnostic(`${fixed}^ ${JSON.stringify(error.actual)} != ${JSON.stringify(error.expected)}`);
      return true;
    });
    await exercise(fixed);
  });
}

regression('Retired-001', 'eb381075', '字号预览在写盘期间不能回跳', async load => {
  const { ThemePage } = load('tools/ThemePage', {}, { SliderChangeMode: { End: 'end', Click: 'click' } }, {
    scope: [], classes: { ThemePage: ['scaleDraft', 'scaleRevision', 'displayedScale', 'changeScale'] }
  });
  for (const mode of ['end', 'click']) {
    const page = new ThemePage();
    const config = { customScale: true, scale: 1 };
    page.appStyle = { config, systemScale: 1.15 };
    const pending = [];
    page.change = edit => new Promise(resolve => pending.push(() => { edit(config); resolve(); }));
    page.changeScale(125, mode);
    assert.equal(page.displayedScale, 1.25, '字号预览在写盘期间不能回跳');
    page.changeScale(140, 'moving');
    pending.shift()();
    await Promise.resolve();
    assert.equal(page.displayedScale, 1.40, '上一次完成不能清除下一次拖动');
    config.customScale = false;
    assert.equal(page.displayedScale, 1.15, '跟随系统后旧草稿不再生效');
  }
});

regression('Retired-002', 'cf2d8fe5', '流量曲线须覆盖实际像素宽高', load => {
  const chart = load('home/TrafficChart', { '../../client/Traffic': { HISTORY_SIZE: 30 } });
  const { DashboardSpeedTile } = load('home/DashboardSpeedTile', { './TrafficChart': chart }, {}, {
    scope: [], classes: { DashboardSpeedTile: ['redraw'] }
  });
  const tile = new DashboardSpeedTile();
  tile.samples = Array.from({ length: 30 }, (_, i) => ({ timestamp: i * 1000, available: i !== 5, up: 31 - i, down: i }));
  for (const d of [1, 1.5, 2, 3]) for (const upload of [false, true]) {
    tile.getUIContext = () => ({ vp2px: n => n * d });
    tile.upload = upload;
    tile.tileWidth = 136;
    tile.tileHeight = 98;
    tile.redraw();
    const end = tile.areaPath.match(/L([\d.]+) ([\d.]+) Z\s*$/);
    assert.deepEqual([Number(end[1]), Number(end[2])], [140 * d, 64 * d], '流量曲线须覆盖实际像素宽高');
    assert.equal(tile.linePath.split('M').length - 1, 2, '缺样处不得连线');
  }
});

regression('Retired-003', 'a3983318', '用量波形终点与轨道比例一致', load => {
  const { DashboardUsageMeter } = load('home/DashboardUsageMeter', {}, {}, {
    classes: { DashboardUsageMeter: ['redraw'] }
  });
  const gauge = new DashboardUsageMeter();
  for (const d of [1, 1.5, 2, 3]) for (const width of [28, 124]) for (const share of [0, 0.25, 0.5, 1]) {
    gauge.getUIContext = () => ({ vp2px: n => n * d });
    gauge.meterWidth = width;
    gauge.share = share;
    gauge.redraw();
    if (share === 0) { assert.equal(gauge.wavePath, ''); continue; }
    const last = [...gauge.wavePath.matchAll(/L([\d.]+) ([\d.]+)/g)].at(-1);
    assert.equal(Number(last[1]), d * (2 + share * (width - 4)), '用量波形终点与轨道比例一致');
    assert.equal(Number(last[2]), 6 * d);
  }
});

regression('Retired-004', 'c8c916e4', '旧协议栈必须能从工具搜索进入', load => {
  const routes = load('tools/ToolRoutes');
  const api = load('tools/ToolSearchIndex', { './ToolRoutes': routes }, { $r: id => id });
  const items = api.buildToolSearchIndex();
  for (const query of ['Mips', '  MIPSTACK  ', 'gvisor']) {
    const matches = api.filterToolSearchItems(items, query, item => item.title, item => item.section);
    assert.equal(matches.some(x => x.id === 'net_stack' && x.route === routes.ToolRoute.Network), true, '旧协议栈必须能从工具搜索进入');
  }
});

regression('Retired-005', '0f5de791', '未吸顶时阴影应跟随卡片圆角', load => {
  class RectShape {
    constructor(rect) { Object.assign(this, rect); }
    offset(position) { this.position = position; return this; }
  }
  const { ProxyGroupList } = load('proxies/ProxyGroupList', {
    '@kit.ArkUI': { RectShape }, './ProxyMetrics': { PROXY_GROUP_RADIUS: 12 }
  }, {}, { scope: [], classes: { ProxyGroupList: ['groupClip'] } });
  const list = new ProxyGroupList();
  for (const cover of [0, -2, 18, 64]) {
    const rect = list.groupClip({ cover, coverWidth: 320, coverExtent: 520 });
    assert.equal(rect.radius, 12, '未吸顶时阴影应跟随卡片圆角');
    if (cover > 0) assert.deepEqual(rect.position, { x: 0, y: cover });
    else assert.deepEqual([rect.width, rect.height], ['100%', '100%']);
  }
});

regression('Retired-006', 'fa13f7bb', '空闲取消不应使所有服务格失效', load => {
  const { DashboardServiceState } = load('home/DashboardServiceState', {}, {}, {
    scope: [], classes: { DashboardServiceState: ['abort', 'suspend', 'busyIds', 'generation'] }
  });
  const state = new DashboardServiceState();
  const initial = state.busyIds;
  state.suspend();
  state.suspend();
  assert.equal(state.busyIds, initial, '空闲取消不应使所有服务格失效');
  let canceled = 0;
  state.task = { cancel() { canceled++; } };
  state.busyIds = ['one', 'two'];
  state.suspend();
  state.suspend();
  assert.equal(canceled, 1);
  assert.deepEqual(state.busyIds, []);
});

regression('Retired-007', '290dbd5c', '离屏连续换路由不发布空结果', load => {
  const { DashboardServiceState } = load('home/DashboardServiceState', {}, {}, {
    scope: [], classes: { DashboardServiceState: ['observe', 'results', 'busyIds', 'abort', 'generation',
      'batchBusyIds', 'singleTasks', 'syncBusyState', 'watchedIds', 'attempted', 'staleRouteResults', 'clearResultsIfNeeded'] }
  });
  const state = new DashboardServiceState();
  state.observe('dir', 'first', false, true, []);
  const cached = { check: { delay: 105 } };
  state.results = cached;
  state.failed = true;
  for (const route of ['second', 'third', 'third']) {
    state.observe('dir', route, false, false, []);
    assert.equal(state.results, cached, '离屏连续换路由不发布空结果');
  }
  state.observe('dir', 'third', false, true, []);
  assert.deepEqual(state.results, {});
  assert.equal(state.failed, false);
  const empty = state.results;
  state.observe('dir', 'fourth', false, true, []);
  assert.equal(state.results, empty);
});

regression('Retired-008', '7d3a71a8', '首页同步不阻塞在进程内存采集', async load => {
  let synchronous = 0;
  const pending = [];
  const stats = { stop() {} };
  const { HomePage } = load('home/HomePage', {
    '@kit.PerformanceAnalysisKit': { hidebug: {
      getPss: () => { synchronous++; return 5; },
      getAppNativeMemInfoAsync: () => new Promise(resolve => pending.push(resolve))
    } },
    './LanAddress': { lanAddress: () => '' },
    '../../client/Stats': { connectionStats: stats, memoryStats: stats }
  }, {}, { scope: [], classes: { HomePage: ['sync', 'refreshUiMemory', 'readUiMemory'] } });
  const page = new HomePage();
  page.startTicker = () => {};
  page.conn = { connected: false, busy: true };
  page.uiMemoryBytes = 2048;
  for (const visible of [false, true]) {
    page.visible = true;
    page.sync();
    assert.equal(synchronous, 0, '首页同步不阻塞在进程内存采集');
    page.visible = visible;
    pending.shift()({ pss: 9 });
    await Promise.resolve();
    assert.equal(page.uiMemoryBytes, visible ? 9216 : 2048);
  }
});

regression('Retired-009', '261663b9', '没有检索条件时不应扫描每条日志正文', load => {
  const { LogListRow } = load('tools/LogHistory', {}, {}, { scope: ['LogListRow'] });
  let reads = 0;
  const rows = Array.from({ length: 256 }, (_, i) => new LogListRow({
    id: `item-${i}`, level: 'Info', get message() { reads++; return 'Marker'; }
  }, i, 1, 'Summary'));
  assert.equal(reads, 0, '没有检索条件时不应扫描每条日志正文');
  assert.ok(rows.every(row => row.matches([])));
  assert.equal(reads, 0);
  assert.ok(rows[0].matches(['info', 'marker', 'summary']));
  const cost = reads;
  assert.ok(cost > 0);
  assert.equal(rows[0].matches(['marker', 'absent']), false);
  assert.equal(reads, cost);
});

regression('Retired-010', 'c455c0c0', '无后台任务时也要观察运行状态变化', load => {
  const { BackgroundKeep } = load('../client/BackgroundKeep', {}, {}, {
    scope: [], classes: { BackgroundKeep: ['running'] }
  });
  const keep = new BackgroundKeep();
  let current = 'idle';
  const effects = new Set();
  let shown;
  const refresh = () => { shown = keep.running; };
  Object.defineProperty(keep, 'state', { get() { effects.add(refresh); return current; } });
  refresh();
  assert.equal(shown, false);
  keep.task = { id: 1 };
  current = 'active';
  effects.forEach(callback => callback());
  assert.equal(shown, true, '无后台任务时也要观察运行状态变化');
  current = 'suspended';
  effects.forEach(callback => callback());
  assert.equal(shown, false);
});

regression('Retired-012', 'c799d400', '切屏期间密度不可用不应打断窗口事件', load => {
  const sizes = [];
  const listeners = new Map();
  let failure;
  const { observeWindowInsets } = load('../pages/WindowInsets', {
    '@kit.ArkUI': { window: { AvoidAreaType: { TYPE_SYSTEM: 0, TYPE_NAVIGATION_INDICATOR: 1 } } },
    '@kit.PerformanceAnalysisKit': { hilog: { warn() {} } },
    '../components/WindowInsets': { windowInsets: () => ({ resize: (...size) => sizes.push(size) }) }
  });
  const detach = observeWindowInsets({
    isInFreeWindowMode: () => false,
    getWindowProperties: () => ({ windowRect: { width: 1080, height: 2400 } }),
    getWindowDensityInfo() {
      if (failure) throw failure;
      return { customDensity: 2, systemDensity: 3 };
    },
    getWindowAvoidArea: () => ({ topRect: { height: 78 }, bottomRect: { height: 60 } }),
    setWindowLayoutFullScreen: async () => {},
    on: (name, callback) => listeners.set(name, callback),
    off: name => listeners.delete(name)
  });
  const resize = listeners.get('windowSizeChange');
  const rect = { width: 1680, height: 1890 };
  assert.deepEqual(sizes, [[540, 1200]]);
  for (const code of [801, 1300002]) {
    failure = { code };
    let propagated = false;
    try { resize(rect); } catch (error) {
      if (error !== failure) throw error;
      propagated = true;
    }
    assert.equal(propagated, false, '切屏期间密度不可用不应打断窗口事件');
    assert.deepEqual(sizes, [[540, 1200]]);
  }
  failure = undefined;
  resize(rect);
  detach();
  resize(rect);
  assert.deepEqual(sizes, [[540, 1200], [840, 945]]);
});

for (const [key, rev, field, choices] of [
  ['Retired-013', 'a50ea440', 'glass', ['none', 'standard', 'ultra']],
  ['Retired-014', '0ecab4a4', 'motion', ['slide', 'fade']]
]) {
  regression(key, rev, '外观选项须逐项回显而不合并已保存的值', load => {
    const { ThemeSegRow } = load('tools/ThemePage', {}, {}, {
      scope: ['GLASS_KEYS'], classes: { ThemeSegRow: ['selectedIndex'] }
    });
    const row = new ThemeSegRow();
    row.field = field;
    const selected = choices.map(value => {
      row.appStyle = { config: {}, glass: 'none', [field]: value };
      return row.selectedIndex();
    });
    assert.deepEqual(selected, choices.map((_, i) => i), '外观选项须逐项回显而不合并已保存的值');
  });
}

regression('Retired-015', '59deaa00', 'Geo 安装不得同步阻塞扩展线程', async load => {
  const home = mkdtempSync(join(tmpdir(), 'ark-geo-'));
  const sources = new Map([['geo/geoip.metadb', Uint8Array.of(7, 17, 19, 0).subarray(1, 3)],
    ['geo/geosite.dat', Uint8Array.of(27, 41, 51)]]);
  let syncReads = 0;
  const resources = {
    getRawFdSync(name) { syncReads++; return { length: sources.get(name).length }; },
    async getRawFd(name) { return { length: sources.get(name).length }; },
    closeRawFdSync() {}, async closeRawFd() {},
    getRawFileContentSync: name => sources.get(name),
    getRawFileContent: async name => sources.get(name)
  };
  const handles = new Map();
  const fileIo = {
    OpenMode: { CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 },
    statSync: fs.statSync, stat: fs.promises.stat,
    access: async path => fs.promises.access(path).then(() => true, () => false),
    openSync: path => ({ fd: fs.openSync(path, 'w') }),
    writeSync: (fd, bytes) => fs.writeSync(fd, Buffer.from(bytes)),
    closeSync: file => fs.closeSync(file.fd),
    async open(path) {
      const handle = await fs.promises.open(path, 'w');
      handles.set(handle.fd, handle);
      return handle;
    },
    write: (fd, bytes) => handles.get(fd).write(Buffer.from(bytes)),
    async close(handle) {
      handles.delete(handle.fd);
      await handle.close();
    }
  };
  try {
    const { installGeoData } = load('../vpn/GeoData', {
      '@kit.CoreFileKit': { fileIo }, '../shared/Runtime': { hasFile: fs.existsSync }
    });
    const install = () => installGeoData({ resourceManager: resources }, home);
    const first = install();
    assert.equal(syncReads, 0, 'Geo 安装不得同步阻塞扩展线程');
    assert.equal(await first, 2);
    assert.deepEqual([...fs.readFileSync(join(home, 'geoip.metadb'))], [17, 19]);
    assert.equal(await install(), 0);
    sources.set('geo/geosite.dat', Uint8Array.of(23, 42));
    assert.equal(await install(), 1);
    assert.deepEqual([...fs.readFileSync(join(home, 'geosite.dat'))], [23, 42]);
    assert.equal(handles.size, 0);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
});

regression('Retired-016', '64a22220', '退出贡献者页应释放每张已解码头像且不重复释放', load => {
  const { ContributorAvatarStore } = load('tools/ContributorAvatars', {}, {}, {
    scope: [], classes: { ContributorAvatarStore: ['maps', 'version', 'generation', 'get', 'stop', 'releaseAll'] }
  });
  const avatars = new ContributorAvatarStore();
  const { ContributorsPage } = load('tools/ContributorsPage', {
    './ContributorAvatars': { contributorAvatars: avatars }
  }, { contributorAvatars: avatars }, { scope: [], classes: { ContributorsPage: ['aboutToDisappear'] } });
  const page = new ContributorsPage();
  const released = [];
  for (const name of ['one', 'two', 'three']) {
    const pixels = { release: async () => { released.push(name); } };
    avatars.maps.set(name, pixels);
    assert.equal(avatars.get(name.toUpperCase()), pixels);
  }
  avatars.stop();
  page.aboutToDisappear?.();
  page.aboutToDisappear?.();
  assert.deepEqual(released.sort(), ['one', 'three', 'two'], '退出贡献者页应释放每张已解码头像且不重复释放');
  assert.equal(avatars.get('two'), undefined);
});

regression('Retired-017', '3cc84d1e', '快速切回内存卡时不为新鲜样本重复发起采集', load => {
  const timers = new Set();
  const { DashboardMemory } = load('home/DashboardMemory', { './DashboardFormat': { dashboardTraffic: String } }, {
    Date: { now: () => 10000 },
    setInterval: callback => { timers.add(callback); return callback; },
    clearInterval: callback => timers.delete(callback)
  }, {
    scope: ['MEMORY_POLL_MS'],
    classes: { DashboardMemory: ['sync', 'stop', 'timer', 'refreshSnapshot', 'appMetricBytes', 'coreMetricBytes', 'usePss'] }
  });
  for (const [sampledAt, failed, expected] of [[9999, false, 0], [5001, false, 0],
    [5000, false, 1], [0, false, 1], [9999, true, 1]]) {
    let samples = 0;
    const card = new DashboardMemory();
    card.visible = true;
    card.conn = { coreReady: false };
    card.core = { stop() {}, sampledAt: 0 };
    card.ui = { sampledAt, failed, pssSwapBytes: 128, refresh: () => samples++, stop() {} };
    card.sync();
    card.sync();
    assert.equal(samples, expected, '快速切回内存卡时不为新鲜样本重复发起采集');
    assert.equal(timers.size, 1);
    for (const tick of timers) tick();
    assert.equal(samples, expected + 1);
    card.visible = false;
    card.sync();
    assert.equal(timers.size, 0);
  }
});

regression('Retired-018', '34eff584', '绘制同一条折线与填充的跨桥次数不随点数增长', load => {
  const { DashboardSparkline } = load('home/DashboardSparkline', {}, {}, {
    scope: ['SPARK_TOP', 'SPARK_BOTTOM', 'SPARK_HEIGHT'],
    classes: { DashboardSparkline: ['rebuildPaths', 'point', 'line', 'area', 'density'] }
  });
  for (const density of [1, 1.5, 3]) {
    const costs = [];
    for (const count of [2, 30, 128]) {
      const chart = new DashboardSparkline();
      chart.values = Array.from({ length: count }, (_, i) => i % 2);
      chart.trackWidth = 100;
      chart.minPeak = 1;
      let calls = 0;
      chart.getUIContext = () => ({ vp2px: value => { calls++; return value * density; } });
      chart.rebuildPaths?.();
      const line = chart.lineCommands ?? chart.line();
      const area = chart.areaCommands ?? chart.area();
      const points = line.split('L');
      assert.equal(points.length, count);
      assert.ok(area.startsWith(line) && area.endsWith(' Z'));
      const [x, y] = points.at(-1).trim().split(' ').map(Number);
      // 基线和顶点分别舍入到 0.1px，累计偏差至多一个刻度。
      assert.equal(Math.round(10 * x), 1000 * density);
      assert.ok(Math.abs(Math.round(10 * y) - 20 * density) <= 1, `${density}x ${count}: ${y}`);
      costs.push(calls);
    }
    assert.equal(Math.max(...costs), Math.min(...costs), '绘制同一条折线与填充的跨桥次数不随点数增长');
  }
});

regression('Retired-011', 'ccc18d1f', '离屏路径不得无限滞留在图标缓存', load => {
  const trim = [];
  const app = load('../components/AppIcon', { '../shared/MemoryTrim': {
    registerMemoryTrimmer: (_, callback) => trim.push(callback)
  } }, { Path2D: class { constructor(d) { this.data = d; } } }, {
    classes: {}, scope: ['TOKEN', 'scalePath', 'getCachedPath2D', 'cachedPath', 'PATH2D_CACHE',
      'PATH2D_CACHE_LIMIT', 'BITMAP_CACHE', 'RESOURCE_COLOR_CACHE', 'resourceColorGeneration',
      'ensureIconTrimmer', 'iconTrimmerRegistered']
  }, 'export const cachedPath = getCachedPath2D;');
  const draw = n => app.cachedPath(`M${n} 3 L2 4`, 2, 2);
  const oldest = draw(0);
  assert.equal(draw(0), oldest);
  for (let i = 1; i <= 512; i++) draw(i);
  assert.notEqual(draw(0), oldest, '离屏路径不得无限滞留在图标缓存');
  assert.equal(trim.length, 1);
  for (const critical of [false, true]) {
    const last = draw(3);
    trim[0](critical);
    assert.notEqual(draw(3), last);
    assert.equal(draw(3).data, last.data);
  }
});
