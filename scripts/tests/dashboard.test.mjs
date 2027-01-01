// 在宿主执行真实数据层和组件控制逻辑；系统接口替身用于故障注入，不进入 HAP。
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import { readFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import { createHash } from 'node:crypto';
import { EventEmitter, once } from 'node:events';
import vm from 'node:vm';
import { loadComponent } from './arkui-controls.mjs';

const require = createRequire(import.meta.url);
const compiler = process.argv[2] ?? process.env.ARKCLASH_TYPESCRIPT ??
  '/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript/lib/typescript.js';
assert.ok(existsSync(compiler), '请将 TypeScript 编译器路径作为第一个参数传入');
const ts = require(compiler);
const ets = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../entry/src/main/ets');
const homeSource = path.join(ets, 'features/home');
const sandbox = await fs.mkdtemp(path.join(tmpdir(), 'arkclash-dashboard-host-'));
const clock = { now: 100000 };
const timers = new Map();
const sockets = [];
const requests = [];
const handles = new Map();
let timerId = 0;
let legacyPreferences = {};
let failRename = false;
let updatePreference = true;
let updateDistribution = 'none';
let updateDeviceTypes = ['phone', 'tablet', '2in1'];
let galleryUpdates = 0;
let saveTarget = '';
const transfers = new Map();
const transferEvents = new EventEmitter();
const packageBytes = Buffer.from('synthetic HAP');
const appGallery = {
  UpdateAvailableCode: { LATER_VERSION_EXIST: 1 }, ShowUpdateResultCode: { SHOW_DIALOG_SUCCESS: 0 },
  checkAppUpdate: async () => ({ updateAvailable: 1 }),
  showUpdateDialog: async () => { galleryUpdates++; return 0; }
};
const transfer = { agent: {
  Action: { DOWNLOAD: 1 }, Mode: { FOREGROUND: 1 },
  create: async (_context, options) => {
    const events = new Map();
    const task = { tid: String(transfers.size + 1), options,
      on: (event, callback) => events.set(event, callback),
      start: async () => { transferEvents.emit('started', task); },
      emit: (event, value) => events.get(event)?.(value)
    };
    transfers.set(task.tid, task);
    return task;
  },
  remove: async (id) => { transfers.delete(id); }
} };
class FixtureDate extends Date { static now() { return clock.now; } }
class FixtureSocket {
  constructor(route, receive) { this.route = route; this.receive = receive; this.active = false; sockets.push(this); }
  start() { this.active = true; }
  stop() { this.active = false; }
  emit(payload) { this.receive(JSON.stringify(payload)); }
}
const io = {
  OpenMode: { CREATE: 1, WRITE_ONLY: 2, TRUNC: 4, READ_ONLY: 8, READ_WRITE: 16 },
  access: async (file) => { try { await fs.access(file); return true; } catch (error) {
    if (error.code === 'ENOENT') { return false; } throw error;
  } },
  readText: (file) => fs.readFile(file, 'utf8'),
  open: async (file, mode) => {
    const handle = await fs.open(file, mode === io.OpenMode.READ_ONLY ? 'r' : 'w');
    handles.set(handle.fd, handle);
    handle.lock = async () => {};
    return handle;
  },
  stat: (file) => fs.stat(file),
  copyFile: async (source, target) => { await handles.get(target).writeFile(await handles.get(source).readFile()); },
  write: (fd, text) => handles.get(fd).write(text),
  close: async (handle) => { handles.delete(handle.fd); await handle.close(); },
  rename: async (from, to) => { if (failRename) { throw new Error('injected rename failure'); } await fs.rename(from, to); },
  unlink: (file) => fs.unlink(file)
};
const http = {
  RequestMethod: { GET: 'GET', HEAD: 'HEAD', POST: 'POST' }, HttpDataType: { STRING: 0 },
  createHttp: () => {
    const request = {
      destroyed: false, settled: false,
      streaming: false, listeners: new Map(),
      on(name, callback) { this.listeners.set(name, callback); },
      off(name) { this.listeners.delete(name); },
      emit(name, value) { this.listeners.get(name)?.(value); },
      requestInStream(url, options) { this.streaming = true; return this.request(url, options); },
      request(url, options) {
        this.url = url; this.options = options;
        return new Promise((resolve, reject) => { this.resolve = resolve; this.reject = reject; });
      },
      destroy() { this.destroyed = true; }
    };
    requests.push(request); return request;
  }
};
const streams = [];
const webSocket = {
  createWebSocket() {
    const stream = new EventEmitter();
    stream.off = name => stream.removeAllListeners(name);
    stream.connect = async (_url, { pingInterval = 30, pongTimeout = 30 }) => {
      // 只推送数据、不应答 ping 的回环端点；模拟系统客户端默认 30s + 30s 断链。
      if (pingInterval || pongTimeout) {
        stream.deadline = scheduleTimer(() => stream.emit('close'), (pingInterval + pongTimeout) * 1000, false);
      }
      stream.emit('open');
      return true;
    };
    stream.close = async () => { timers.delete(stream.deadline); };
    streams.push(stream);
    return stream;
  }
};
const networks = [];
const networkKit = {
  NetBearType: { BEARER_WIFI: 1, BEARER_CELLULAR: 2, BEARER_VPN: 3, BEARER_ETHERNET: 4 },
  getAllNets: () => new Promise((resolve, reject) => networks.push({ resolve, reject })),
  getNetCapabilities: async net => net,
  getConnectionProperties: async net => net
};
const probeToken = 'probe-unit-fixture';
const runtimeFixture = { CONTROLLER_ADDRESS: '127.0.0.1:19090', readRuntime: async () => ({ secret: probeToken }) };
const modules = new Map();
const context = vm.createContext({
  console, Date: FixtureDate, Set, Map, JSON, Math, Number, String, Array, Object, Error, Uint8Array, ArrayBuffer,
  RegExp, encodeURIComponent, decodeURIComponent,
  Curve: { EaseOut: 'EaseOut', Linear: 'Linear' },
  PlayMode: { Alternate: 'Alternate', Normal: 'Normal' },
  $r: (key) => key,
  setInterval: (callback, ms) => scheduleTimer(callback, ms, true),
  clearInterval: (id) => timers.delete(id),
  setTimeout: (callback, ms) => scheduleTimer(callback, ms, false),
  clearTimeout: (id) => timers.delete(id)
});
let uiFlushes = 0;
const arkUiFixture = {
  curves: {
    cubicBezierCurve: (x1, y1, x2, y2) => ({ kind: 'bezier', x1, y1, x2, y2 }),
    springCurve: (v, m, s, d) => ({ kind: 'springCurve', v, m, s, d }),
    springMotion: (r, d) => ({ kind: 'springMotion', r, d })
  },
  UIUtils: { flushUIUpdates: () => { uiFlushes++; } }
};
function load(file) {
  const absolute = path.resolve(file);
  if (modules.has(absolute)) { return modules.get(absolute).exports; }
  const record = { exports: {} }; modules.set(absolute, record);
  const source = readFileSync(absolute, 'utf8').replace(/^\s*@ObservedV2\s*$/gm, '').replace(/@Trace\s+/g, '');
  const compiled = ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }, fileName: absolute + '.ts'
  }).outputText;
  const scopedRequire = (name) => {
    if (name === '@kit.AbilityKit') { return { bundleManager: {
      BundleFlag: { GET_BUNDLE_INFO_WITH_APPLICATION: 1, GET_BUNDLE_INFO_WITH_HAP_MODULE: 2 },
      getBundleInfoForSelf: async () => ({
        versionName: '0.5.1',
        appInfo: { appDistributionType: updateDistribution },
        hapModulesInfo: [{ name: 'entry', deviceTypes: updateDeviceTypes }]
      })
    } }; }
    if (name === '@kit.AppGalleryKit') { return { updateManager: appGallery }; }
    if (name === '@kit.BasicServicesKit') { return { request: transfer }; }
    if (name === '@kit.CoreFileKit') { return { fileIo: io,
      hash: { hash: async (file) => createHash('sha256').update(await fs.readFile(file)).digest('hex') },
      picker: { DocumentSaveOptions: class {}, DocumentViewPicker: class {
        async save() { return saveTarget === '' ? [] : [saveTarget]; }
      } }
    }; }
    if (name === '@kit.ArkData') { return { preferences: {
      getPreferences: async (_context, options) => options.name === 'app-update' ? {
        get: async () => updatePreference, put: async (_key, value) => { updatePreference = value; }, flush: async () => {}
      } : { getAll: async () => structuredClone(legacyPreferences) }
    } }; }
    if (name === '@kit.NetworkKit') { return { http, webSocket, connection: networkKit }; }
    if (name === '@kit.ConnectivityKit') { return { wifiManager: { getLinkedInfo: async () => ({ ssid: 'Test' }) } }; }
    if (name === '@kit.LocalizationKit') { return { i18n: { System: {
      getSystemLocaleInstance: () => new Intl.Locale('zh-CN'),
      getDisplayCountry: (code, locale) => new Intl.DisplayNames(locale, { type: 'region' }).of(code)
    } } }; }
    if (name === '@kit.ArkTS') { return {
      url: { URL: { parseURL: (address, base) => new URL(address, base) } },
      util: { TextDecoder: { create: () => {
        const decoder = new TextDecoder();
        return { decodeToString: (bytes, options) => decoder.decode(bytes, options) };
      } } }
    }; }
    if (name === '@kit.ArkUI') { return arkUiFixture; }
    if (name === '@kit.PerformanceAnalysisKit') { return { hilog: { info: () => {}, warn: () => {}, error: () => {} }, hidebug: {
      getAppNativeMemInfoAsync: async () => ({ pss: 11n, rss: 17n })
    } }; }
    if (name.endsWith('/Runtime')) { return runtimeFixture; }
    if (name.endsWith('/Controller') || name === './Controller') { throw new Error('探测不得查询代理端口'); }
    if (name.endsWith('/ControllerSocket') || name === './ControllerSocket') { return { ControllerSocket: FixtureSocket }; }
    return load(path.resolve(path.dirname(absolute), name + '.ets'));
  };
  new vm.Script(`(function(require,module,exports){${compiled}\n})`, { filename: absolute })
    .runInContext(context)(scopedRequire, record, record.exports);
  return record.exports;
}
// 和 profiles 宿主套件一样，只执行组件的状态、测量与事件处理；不模拟 ArkUI 渲染或装饰器调度。
function controls(name, inputs = {}) {
  const file = path.join(homeSource, name + '.ets');
  const source = readFileSync(file, 'utf8')
    .replace(/^import [^;]+;/gm, '')
    .replace(/^  (?:@Builder\n|build\(\) \{)[\s\S]*?^  \}/gm, '')
    .replace(/^@ComponentV2\n(?:export )?struct /gm, 'export class ')
    .replace(/@Monitor\([^)]*\)|@(Local|Param|Require|Event|BuilderParam|Computed|ObservedV2|Trace)\b/g, '');
  const compiled = ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS },
    fileName: file + '.ts', reportDiagnostics: true
  });
  assert.deepEqual(compiled.diagnostics.map(d => d.messageText), [], name);
  const bindings = { ...arkUiFixture, FrameCallback: class {}, ListScroller: class {}, appAppearance: {}, ...inputs };
  const exports = {};
  vm.compileFunction(compiled.outputText, ['exports', ...Object.keys(bindings)], {
    filename: file, parsingContext: context
  })(exports, ...Object.values(bindings));
  return exports;
}
const plain = (subject) => JSON.parse(JSON.stringify(subject));
const flush = () => new Promise((resolve) => setImmediate(resolve));
const stamped = revision => ({ bootId: 'host-boot', scope: 'wifi:config-1', revision });
function scheduleTimer(callback, ms, repeat) {
  const fire = () => callback();
  fire.due = clock.now + ms;
  fire.repeat = repeat ? ms : 0;
  timers.set(++timerId, fire);
  return timerId;
}
async function advance(ms) {
  const end = clock.now + ms;
  for (;;) {
    const next = [...timers.entries()].filter(([, fire]) => fire.due <= end).sort((a, b) => a[1].due - b[1].due)[0];
    if (!next) break;
    const [id, fire] = next;
    clock.now = Math.max(clock.now, fire.due);
    if (fire.repeat) fire.due = clock.now + fire.repeat;
    else timers.delete(id);
    fire();
    await flush();
  }
  clock.now = end;
  await flush();
}
async function startUpdateDownload(updates, context, name) {
  const started = once(transferEvents, 'started');
  const finished = updates.download(context, name);
  const startArgs = await Promise.race([started, finished]);
  assert.ok(startArgs, '预期文件下载已开始');
  const [task] = startArgs;
  return { task, finished };
}
function respond(request, payload, code = 200) {
  assert.ok(request && !request.settled, '预期存在一个待返回的请求');
  request.settled = true;
  if (request.streaming) {
    request.emit('headersReceive', { 'status-line': `HTTP/1.1 ${code} Result` });
    if (!request.destroyed) {
      request.emit('dataReceive', new TextEncoder().encode(typeof payload === 'string' ? payload : JSON.stringify(payload)).buffer);
      request.emit('dataEnd');
    }
    request.resolve(code);
  } else {
    request.resolve({ responseCode: code, result: JSON.stringify(payload) });
  }
}
function respondProbe(request, payload = {}, status = 200, revision = 7, bootId = 'host-boot') {
  const command = JSON.parse(request.options.extraData);
  respond(request, { status,
    body: command.bodyMode === 'none' ? '' : typeof payload === 'string' ? payload : JSON.stringify(payload),
    url: command.url, location: '', delay: 37, bootId, revision });
}
function assertCoreRequest(request, target, method, timeout = 5000) {
  const address = new URL(request.url);
  assert.equal(address.origin, 'http://127.0.0.1:19090');
  assert.equal(address.pathname, '/arkclash/probe');
  assert.equal(address.search, '');
  const command = JSON.parse(request.options.extraData);
  assert.equal(command.url, target);
  assert.equal(command.method, method);
  assert.equal(command.timeout, timeout);
  assert.equal(request.options.method, 'POST');
  assert.equal(request.options.usingProxy, false);
  assert.equal(request.options.header.Authorization, `Bearer ${probeToken}`);
  assert.equal(request.options.maxRedirects, 0);
  assert.equal(request.url.includes(probeToken), false);
}
async function makeContext(name) { const filesDir = path.join(sandbox, name); await fs.mkdir(filesDir); return { filesDir }; }

try {
  const { isNewerRelease, formatDisplayVersion, AppUpdateState } = load(path.join(ets, 'client/AppUpdate.ets'));
  const ordered = ['0.9.9', '1.0.0-alpha', '1.0.0-alpha.1', '1.0.0-alpha.beta', '1.0.0-beta',
    '1.0.0-beta.9', '1.0.0-beta.10', '1.0.0-beta.9007199254740992', '1.0.0-beta.9007199254740993',
    '1.0.0-rc.1', '1.0.0', '1.0.1-alpha'];
  for (const [i, installed] of ordered.entries()) {
    for (const [j, target] of ordered.entries()) {
      assert.equal(isNewerRelease(installed, `v${target}`), i < j, `预发布全序 ${installed} → ${target}`);
    }
  }
  for (let n = 1; n <= 98; n++) {
    const bundle = `0.9.9.${n}`;
    assert.equal(formatDisplayVersion(bundle), `0.9.9-beta.${n}`, '四段包名还原预发布序号');
    assert.equal(isNewerRelease(bundle, 'v0.9.9-beta.10'), n < 10);
    assert.equal(isNewerRelease(bundle, 'v0.9.9'), true);
  }
  assert.equal(isNewerRelease('0.9.9', 'v0.10.0'), true);
  assert.equal(isNewerRelease('0.10.0', 'v0.9.9'), false);
  assert.equal(isNewerRelease('0.5.1', 'v0.5.1'), false);
  assert.throws(() => isNewerRelease('0.5.1', 'latest'), /app_update_version/);
  const updateContext = { cacheDir: sandbox };
  const updates = new AppUpdateState();
  await updates.setForeground(updateContext, true);
  assert.equal(timers.size, 1);
  await updates.setForeground(updateContext, false);
  assert.equal(timers.size, 0);
  await updates.setForeground(updateContext, true);
  await updates.setAutomatic(updateContext, false);
  assert.equal(timers.size, 0);
  assert.equal(updatePreference, false);
  await updates.setAutomatic(updateContext, true);
  timers.values().next().value();
  await flush();
  const packageName = 'ArkClash-0.6.0-unsigned.hap';
  const digest = createHash('sha256').update(packageBytes).digest('hex');
  respond(requests.at(-1), { tag_name: 'v0.6.0', assets: [
    { name: packageName, digest: `sha256:${digest}`, size: packageBytes.length },
    { name: 'ArkClash-0.6.0-debug-signed.hap', digest: 'invalid', size: 1 },
    { name: '../other.hap', digest: `sha256:${digest}`, size: 1 }
  ] });
  await flush();
  assert.equal(updates.release.available, 'v0.6.0');
  assert.equal(updates.release.assets.length, 1);
  const asset = updates.release.assets[0];
  assert.equal(asset.url, `https://github.com/VOD-Studio/ArkClash/releases/download/v0.6.0/${packageName}`);
  const canceledDownload = await startUpdateDownload(updates, updateContext, asset.name);
  await updates.cancel();
  await canceledDownload.finished;
  assert.equal(updates.phase, 'idle');
  assert.equal(transfers.size, 0);
  const corruptDownload = await startUpdateDownload(updates, updateContext, asset.name);
  await fs.writeFile(corruptDownload.task.options.saveas, Buffer.alloc(packageBytes.length));
  corruptDownload.task.emit('completed');
  await assert.rejects(corruptDownload.finished, /app_update_checksum/);
  assert.equal(await io.access(corruptDownload.task.options.saveas), false);
  const validDownload = await startUpdateDownload(updates, updateContext, asset.name);
  await fs.writeFile(validDownload.task.options.saveas, packageBytes);
  validDownload.task.emit('completed');
  await validDownload.finished;
  assert.equal(updates.phase, 'ready');
  assert.equal(await updates.save(updateContext), false);
  assert.equal(updates.phase, 'ready');
  saveTarget = path.join(sandbox, packageName);
  assert.equal(await updates.save(updateContext), true);
  assert.deepEqual(await fs.readFile(saveTarget), packageBytes);
  assert.equal(await io.access(validDownload.task.options.saveas), false);
  updateDistribution = 'app_gallery';
  await updates.check(updateContext);
  assert.equal(updates.release.galleryUpdate, true);
  await updates.install(updateContext);
  assert.equal(galleryUpdates, 1);
  updateDistribution = 'none';
  // 平板/PC 专用包优先选择对应的 tablet-pc 发布资产，不回落到含 phone 声明的通用包。
  updateDeviceTypes = ['tablet', '2in1'];
  const tabletCheck = updates.check(updateContext);
  await flush();
  respond(requests.at(-1), { tag_name: 'v0.6.5', assets: [
    { name: 'ArkClash-0.6.5-unsigned.hap', digest: `sha256:${digest}`, size: packageBytes.length },
    { name: 'ArkClash-0.6.5-tablet-pc-unsigned.hap', digest: `sha256:${digest}`, size: packageBytes.length },
    { name: 'ArkClash-0.6.5-tablet-pc-debug-signed.hap', digest: `sha256:${digest}`, size: packageBytes.length }
  ] });
  await tabletCheck;
  assert.deepEqual(plain(updates.release.assets.map((item) => item.name)), [
    'ArkClash-0.6.5-tablet-pc-unsigned.hap',
    'ArkClash-0.6.5-tablet-pc-debug-signed.hap'
  ]);
  // 0.7.3 起跨平台命名（ohos-arm64-unsigned / ohos-tablet-2in1-arm64-unsigned）在两类安装包上均正确匹配。
  const modernTabletCheck = updates.check(updateContext);
  await flush();
  respond(requests.at(-1), { tag_name: 'v0.7.3', assets: [
    { name: 'ArkClash-0.7.3-ohos-arm64-unsigned.hap', digest: `sha256:${digest}`, size: packageBytes.length },
    { name: 'ArkClash-0.7.3-ohos-tablet-2in1-arm64-unsigned.hap', digest: `sha256:${digest}`, size: packageBytes.length }
  ] });
  await modernTabletCheck;
  assert.deepEqual(plain(updates.release.assets.map((item) => item.name)), [
    'ArkClash-0.7.3-ohos-tablet-2in1-arm64-unsigned.hap'
  ]);
  updateDeviceTypes = ['phone', 'tablet', '2in1'];
  const modernPhoneCheck = updates.check(updateContext);
  await flush();
  respond(requests.at(-1), { tag_name: 'v0.7.3', assets: [
    { name: 'ArkClash-0.7.3-ohos-arm64-unsigned.hap', digest: `sha256:${digest}`, size: packageBytes.length },
    { name: 'ArkClash-0.7.3-ohos-tablet-2in1-arm64-unsigned.hap', digest: `sha256:${digest}`, size: packageBytes.length }
  ] });
  await modernPhoneCheck;
  assert.deepEqual(plain(updates.release.assets.map((item) => item.name)), [
    'ArkClash-0.7.3-ohos-arm64-unsigned.hap'
  ]);
  // stable → prerelease → stable：只比较通道名无法识别第一轮 stable 的迟到响应。
  for (const staleStatus of [200, 503]) {
    const old = updates.check(updateContext); await flush();
    const oldRequest = requests.at(-1);
    await updates.setChannel(updateContext, 'prerelease');
    assert.equal(updates.release, undefined, '更新通道切换不能沿用旧版下载入口');
    const beta = updates.check(updateContext); await flush();
    respond(requests.at(-1), [
      { tag_name: 'v0.7.9', assets: [] }, { tag_name: 'v0.9.0', draft: true, assets: [] },
      { tag_name: 'v0.8.0-beta.10', assets: [] }, { tag_name: 'v0.8.0-beta.9', assets: [] }
    ]);
    await beta;
    assert.equal(updates.release?.available, 'v0.8.0-beta.10', '预发布按版本选最高非草稿');
    await updates.setChannel(updateContext, 'stable');
    const latest = updates.check(updateContext); await flush();
    respond(oldRequest, { tag_name: 'v0.7.1', assets: [] }, staleStatus);
    await old;
    assert.deepEqual([updates.checking, updates.checkFailed, updates.release], [true, false, undefined],
      '切回同名通道后旧检查不能结束或污染新检查');
    respond(requests.at(-1), { tag_name: 'v0.7.4', assets: [] }); await latest;
    assert.equal(updates.release.available, 'v0.7.4');
  }
  requests.length = 0;
  timers.clear();
  const runControls = load(path.join(homeSource, 'HomeRunControls.ets'));
  assert.equal(runControls.homeShouldStopRuntime('started', 'preparing', false, false, false, 'running'), true);
  for (const resources of [[true, false, false], [false, true, false], [false, false, true]]) {
    for (const forward of ['failed', 'stopped']) {
      assert.equal(runControls.homeHasPendingCleanup(forward, ...resources, 'running'), true);
      assert.equal(runControls.homeShouldStopRuntime('stopped', forward, ...resources, 'running'), true);
      assert.equal(runControls.homeRunActionLabel('stopped', forward, ...resources, 'running'),
        'app.string.dash_stop_retry');
    }
  }
  for (const host of ['running', 'stopped']) {
    assert.equal(runControls.homeShouldStopRuntime('stopped', 'stopped', false, false, false, host), false);
    assert.equal(runControls.homeRuntimeAppearsStarted('stopped', 'stopped', false, false, false, host), false);
    assert.equal(runControls.homeRunActionLabel('stopped', 'stopped', false, false, false, host),
      'app.string.action_connect');
  }
  assert.equal(runControls.homeRuntimeAppearsStarted('started', 'preparing', false, false, false, 'running'), true);
  assert.equal(runControls.homeHasPendingCleanup('running', true, true, true, 'running'), false);
  assert.equal(runControls.homeForwardInterrupted('interrupted', 'running'), true);
  assert.equal(runControls.homeForwardInterrupted('failed', 'running'), false);
  assert.equal(runControls.homeHasPendingCleanup('interrupted', true, true, true, 'running'), false);
  assert.equal(runControls.homeShouldStopRuntime('started', 'interrupted', true, true, true, 'running'), true);
  assert.equal(runControls.homeRunActionLabel('started', 'interrupted', true, true, true, 'running'),
    'app.string.action_disconnect');
  assert.equal(runControls.homeRunActionLabel('started', 'running', true, true, true, 'running'),
    'app.string.action_disconnect');
  assert.equal(runControls.homeShouldStopRuntime('stopped', 'failed', false, false, false, 'unknown'), true);
  assert.equal(runControls.homeRunActionLabel('stopped', 'stopped', false, false, false, 'unknown'),
    'app.string.dash_runtime_stop_confirm');
  assert.equal(runControls.homeShouldStopRuntime('started', 'stopped', false, false, false, 'running'), false);
  assert.equal(runControls.homeRunActionLabel('started', 'stopped', false, false, false, 'running'),
    'app.string.action_connect');
  assert.equal(runControls.homeRunActionLabel('stopped', 'failed', false, false, false, 'running'),
    'app.string.dash_stop_retry');
  const fallback = 'app.string.dash_vpn_connect_failed';
  assert.equal(runControls.homeRunFailureMessage('vpn_no_profile', false, fallback), 'app.string.dash_vpn_no_profile');
  assert.equal(runControls.homeRunFailureMessage('vpn_authorization_denied', false, fallback),
    'app.string.dash_vpn_authorization_denied');
  assert.equal(runControls.homeRunFailureMessage('vpn_already_exists', false, fallback),
    'app.string.dash_vpn_already_exists');
  assert.equal(runControls.homeRunFailureMessage('vpn_already_exists', true, fallback),
    'app.string.dash_cleanup_required');
  assert.equal(runControls.homeRunFailureMessage('vpn_create_failed', false, fallback),
    'app.string.dash_vpn_create_failed');
  assert.equal(runControls.homeRunFailureMessage('vpn_attach_failed', false, fallback),
    'app.string.dash_vpn_attach_failed');
  assert.equal(runControls.homeRunFailureMessage('vpn_create_failed;vpn_destroy_failed', false, fallback),
    'app.string.dash_cleanup_required');
  assert.equal(runControls.homeRunFailureMessage('conflict', true, fallback), 'app.string.dash_cleanup_required');
  assert.equal(runControls.homeRunFailureMessage('', false, fallback, true), 'app.string.dash_vpn_interrupted');
  assert.equal(runControls.homeRunFailureMessage('unexpected error', false, fallback, true),
    'app.string.dash_vpn_interrupted');
  assert.equal(runControls.homeRunFailureMessage('conflict', true, fallback, true), 'app.string.dash_cleanup_required');
  assert.equal(runControls.homeRunFailureMessage('invalid_yaml', false, fallback), 'app.string.err_invalid_yaml');
  assert.equal(runControls.homeRunFailureMessage('invalid_yaml:12:4', false, fallback),
    'app.string.err_invalid_yaml_position');
  assert.equal(runControls.homeRunFailureMessage('invalid_yaml:secret-leak', false, fallback),
    'app.string.err_invalid_yaml');
  assert.equal(runControls.homeRunFailureMessage('script_config', false, fallback), 'app.string.script_err_config');
  assert.equal(runControls.homeRunFailureMessage('script_syntax:3:9', false, fallback), 'app.string.script_err_syntax');
  assert.equal(runControls.homeRunFailureMessage('mitm_module_load_failed: module "demo": fetch "https://example.test": 500',
    false, fallback), 'app.string.mitm_err_module_load');
  assert.equal(runControls.homeRunFailureMessage('selected profile is missing', false, fallback),
    'app.string.err_not_found');
  assert.equal(runControls.homeRunFailureMessage('unexpected error', false, fallback), fallback);
  const layout = load(path.join(homeSource, 'DashboardLayout.ets'));
  const services = load(path.join(homeSource, 'Services.ets'));
  const { DashboardSettings } = load(path.join(homeSource, 'DashboardSettings.ets'));
  const freshContext = await makeContext('fresh');
  const fresh = new DashboardSettings(); await fresh.load(freshContext);
  assert.equal(fresh.ready, true);
  assert.deepEqual(plain(fresh.cards),
    ['mode', 'services', 'exit', 'lan', 'groups', 'profile', 'vpn', 'connections', 'memory']);
  assert.equal(layout.dashboardCardHalf('exit'), false);
  assert.equal(layout.dashboardCardHalf('lan'), false);
  assert.equal(layout.dashboardCardHalf('profile'), true);
  assert.equal(layout.dashboardCardHalf('vpn'), true);
  assert.equal(fresh.services.length, 13);
  assert.equal(fresh.services.filter((slot) => slot.visible).length, 13);
  assert.deepEqual(plain(fresh.services.slice(0, 2).map((slot) => slot.id)), ['google', 'github']);
  assert.equal(layout.DASHBOARD_CARDS.includes('lanp'), false);
  assert.deepEqual(plain(layout.dashboardCards(['lanp'])), ['lan']);
  assert.deepEqual(plain(layout.dashboardCards(['lan', 'lanp'])), ['lan']);
  // 旧的速率卡丢弃、状态卡改为出口卡，出站模式卡保留。
  await fresh.commit({ cards: ['speed', 'status', 'mode', 'groups'] }, fresh.revision);
  assert.deepEqual(plain(fresh.cards), ['exit', 'mode', 'groups']);
  assert.deepEqual(plain(layout.movedDashboardCards(fresh.cards, 0, 1)), ['mode', 'exit', 'groups']);
  // 拖动排序的落位推算：半宽卡并排取较高行高，被整行卡隔开时各占一行。
  const heights = new Map([['profile', 100], ['vpn', 80], ['groups', 200]]);
  const slots = layout.dashboardSlots(['profile', 'vpn', 'groups'], heights, 312, 12);
  assert.deepEqual(plain(slots.get('vpn')), { x: 162, y: 0, width: 150, height: 100 });
  assert.deepEqual(plain(slots.get('groups')), { x: 0, y: 112, width: 312, height: 200 });
  assert.equal(layout.dashboardSlots(['profile', 'groups', 'vpn'], heights, 312, 12).get('vpn').y, 324);
  function measuredGrid(cards, sizes, width, wide = false) {
    const grid = new layout.DashboardGridMetrics();
    grid.width = width;
    grid.columns = layout.dashboardColumns(wide, width);
    grid.heights = sizes;
    grid.slots = layout.dashboardSlots(cards, sizes, width, 12, grid.columns);
    return grid;
  }
  function dropped(cards, id, x, y, sizes) {
    const from = cards.indexOf(id);
    const targets = layout.dashboardDropTargets(cards, id, measuredGrid(cards, sizes, 312));
    return plain(layout.movedDashboardCards(cards, from, layout.dashboardDropIndex(targets, from, x, y, 6)));
  }
  const drop = (x, y) => dropped(['profile', 'vpn', 'groups'], 'groups', x, y, heights);
  assert.deepEqual(drop(156, 212), ['profile', 'vpn', 'groups']);
  assert.deepEqual(drop(156, 90), ['groups', 'profile', 'vpn']);
  assert.deepEqual(dropped(['profile', 'vpn'], 'profile', 237, 50, heights), ['vpn', 'profile']);
  // 整行卡越过落单的半宽卡：自身落位不变，按手偏移的方向换位。
  const lone = new Map([['profile', 100], ['services', 120], ['vpn', 100]]);
  const across = (y) => dropped(['profile', 'services', 'vpn'], 'services', 156, y, lone);
  assert.deepEqual(across(180), ['profile', 'services', 'vpn']);
  assert.deepEqual(across(215), ['profile', 'vpn', 'services']);

  // 600vp 窗口扣掉两边各 24vp，四列能并排两张整卡。固定窄条和左栏挤窄右栏时沿用手机宽度。
  const allCards = plain(layout.DEFAULT_DASHBOARD_CARDS);
  const cardSizes = new Map([['mode', 56], ['services', 120], ['exit', 138], ['lan', 175], ['groups', 220],
    ['profile', 138], ['vpn', 136], ['connections', 188], ['memory', 108]]);
  const wideSlots = measuredGrid(allCards, cardSizes, 552, true).slots;
  assert.deepEqual(plain(wideSlots.get('mode')), { x: 0, y: 0, width: 552, height: 56 });
  assert.deepEqual(plain(wideSlots.get('services')), { x: 0, y: 68, width: 270, height: 138 });
  assert.deepEqual(plain(wideSlots.get('exit')), { x: 282, y: 68, width: 270, height: 138 });
  assert.deepEqual(plain(wideSlots.get('groups')), { x: 282, y: 218, width: 270, height: 325 });
  assert.deepEqual(plain(wideSlots.get('vpn')), { x: 141, y: 405, width: 129, height: 138 });
  assert.equal(wideSlots.get('memory').y, 555);
  const narrowSlots = measuredGrid(allCards, cardSizes, 324, true).slots;
  assert.equal(narrowSlots.get('exit').width, 324);
  assert.equal(narrowSlots.get('exit').y, 200);
  assert.equal(measuredGrid(allCards, cardSizes, 560).slots.get('exit').width, 560);
  // 代理组可拖到第一列；不够放两列的位置顺延换行，后面的模式始终单占整行。
  const shifted = measuredGrid(['groups', 'lan', 'profile', 'vpn', 'mode'], cardSizes, 552, true).slots;
  assert.equal(shifted.get('profile').x, 282);
  assert.equal(shifted.get('vpn').x, 423);
  assert.equal(shifted.get('mode').y, 337);
  const middle = measuredGrid(['profile', 'groups', 'lan', 'mode'], cardSizes, 552, true).slots;
  assert.equal(middle.get('lan').y, 232);
  assert.equal(middle.get('mode').y, 419);
  assert.equal(measuredGrid(['groups', 'mode'], cardSizes, 552, true).slots.get('mode').y, 232);
  // 从整页滚动切到独立右栏，保留视野内卡片相对标题的偏移，首屏仍可见时从右栏顶部开始。
  const heroAnchor = new layout.DashboardScrollAnchor(112, 280, narrowSlots);
  assert.equal(heroAnchor.resolve(12, wideSlots), 0);
  assert.equal(heroAnchor.resolve(280, narrowSlots), 112);
  const exitAnchor = new layout.DashboardScrollAnchor(280 + 200 + 18, 280, narrowSlots);
  assert.equal(exitAnchor.resolve(12, wideSlots), 12 + 68 + 18);
  assert.equal(exitAnchor.resolve(280, narrowSlots), 280 + 200 + 18);
  assert.equal(new layout.DashboardScrollAnchor(12 + 405 + 8, 12, wideSlots).resolve(280, narrowSlots),
    280 + narrowSlots.get('profile').y + 8);

  // DashboardDrag 动画事务验证：同步置顶、控件独立短促显隐、定长落定与增量摆动。
  const { DashboardDrag } = load(path.join(homeSource, 'DashboardDrag.ets'));
  const dragEvents = [];
  const dragHeights = new Map([['groups', 200], ['vpn', 120], ['traffic', 130]]);
  const dragUi = {
    animateTo: (param, cb) => {
      const entry = { param, flushesBefore: uiFlushes };
      dragEvents.push(entry);
      cb();
      entry.flushesAfter = uiFlushes;
    }
  };
  let committed = [];
  const dragScroller = { currentOffset: () => ({ yOffset: 0 }), isAtEnd: () => false, scrollBy: () => {} };
  const drag = new DashboardDrag();
  drag.attach(dragUi, (order) => { committed = order.slice(); });
  const pickUp = (id, cards, x, y) => drag.pickUp(id, cards, x, y,
    measuredGrid(cards, dragHeights, 360), dragScroller, { top: 80, bottom: 720 }, true);
  // 进入编辑态：平滑从 0° 起摆（非 duration:0 硬跳），完成后衔接无限往返摆动。
  drag.jiggle(['groups', 'vpn', 'traffic'], true, true);
  assert.equal(dragEvents.length, 3);
  for (const ev of dragEvents) {
    assert.ok(ev.param.duration > 0 && ev.param.iterations === undefined);
  }
  dragEvents[0].param.onFinish();
  assert.equal(dragEvents.at(-1).param.iterations, -1);
  // 再次对同一组卡片调 jiggle，不应打断或重开已有摆动。
  const beforeRepeatJiggle = dragEvents.length;
  drag.jiggle(['groups', 'vpn', 'traffic'], true, true);
  assert.equal(dragEvents.length, beforeRepeatJiggle);
  // 抓起 traffic：raised 必须在进入任何 animateTo 之前同步置 true 并 flush，且控件隐藏与浮起弹簧分离。
  dragEvents.length = 0;
  const flushesPrePick = uiFlushes;
  let raisedBeforeFirstAnim = false;
  const origAnimateTo = dragUi.animateTo;
  dragUi.animateTo = (param, cb) => {
    if (dragEvents.length === 0) { raisedBeforeFirstAnim = drag.motion('traffic').raised && uiFlushes > flushesPrePick; }
    origAnimateTo(param, cb);
  };
  pickUp('traffic', ['groups', 'traffic', 'vpn'], 180, 360);
  dragUi.animateTo = origAnimateTo;
  assert.equal(raisedBeforeFirstAnim, true, 'zIndex 对应的 raised 必须在 animateTo 之前同步 flush');
  assert.equal(drag.activeId, 'traffic');
  assert.equal(drag.motion('traffic').tilt, 0);
  assert.equal(drag.motion('traffic').controlsHidden, true);
  assert.equal(drag.motion('traffic').lifted, true);
  // 3 段动画：0ms 停摆、短促隐藏控件、浮起弹簧；隐藏控件必须短于浮起且有界。
  assert.equal(dragEvents.length, 3);
  assert.equal(dragEvents[0].param.duration, 0);
  assert.ok(dragEvents[1].param.duration > 0 && dragEvents[1].param.duration <= 120);
  assert.equal(dragEvents[2].param.curve.kind, 'springMotion');
  // 向下拖过 vpn 换位，松手走定长弹簧回落，期间保持置顶，落定同帧清零并提交新顺序。
  drag.move(180, 480);
  dragEvents.length = 0;
  drag.drop();
  assert.equal(drag.isSettling(), true);
  assert.equal(drag.motion('traffic').raised, true, '回落动画期间保持置顶');
  assert.equal(drag.motion('traffic').controlsHidden, false);
  const dropAnim = dragEvents.find((ev) => typeof ev.param.onFinish === 'function');
  assert.ok(dropAnim && dropAnim.param.duration > 0 && dropAnim.param.curve.kind === 'springCurve');
  // 回落过程中如果提前 finish（连续拖动打断），旧 onFinish 必须被代次守卫忽略。
  drag.finish();
  assert.equal(drag.activeId, '');
  assert.equal(drag.isSettling(), false);
  assert.equal(drag.motion('traffic').raised, false);
  assert.deepEqual(committed, ['groups', 'vpn', 'traffic']);
  // 增量起摆：只恢复刚落定的 traffic，不打断 groups/vpn。
  dragEvents.length = 0;
  drag.jiggle(['groups', 'vpn', 'traffic'], true, true);
  assert.equal(dragEvents.length, 1);
  // 旧 drop 的 onFinish 晚到时不得误触发第二次提交或清除新状态。
  pickUp('vpn', ['groups', 'vpn', 'traffic'], 90, 360);
  dropAnim.param.onFinish();
  assert.equal(drag.activeId, 'vpn', '前一次回落不能结束新拖动');
  // 退出编辑态：零时长终止全部摆动并失效尚未触发的起摆 onFinish。
  drag.reset();
  const pendingEnter = dragEvents[0].param.onFinish;
  dragEvents.length = 0;
  drag.jiggle([], false, false);
  assert.equal(dragEvents.length, 1);
  assert.equal(dragEvents[0].param.duration, 0);
  pendingEnter();
  assert.equal(dragEvents.length, 1, '退出编辑态后过期起摆回调不得重开无限动画');
  // 卸载清理（detach）：不触发 animateTo/flushUIUpdates，并失效挂起的起摆与落定回调。
  drag.jiggle(['groups', 'vpn'], true, true);
  const detachEnter = dragEvents.at(-1).param.onFinish;
  pickUp('groups', ['groups', 'vpn'], 90, 200);
  drag.drop();
  const detachDrop = dragEvents.findLast((ev) => typeof ev.param.onFinish === 'function').param.onFinish;
  dragEvents.length = 0;
  const flushesBeforeDetach = uiFlushes;
  drag.detach();
  assert.equal(dragEvents.length, 0, 'detach 不得触发 animateTo');
  assert.equal(uiFlushes, flushesBeforeDetach, 'detach 不得调用 flushUIUpdates');
  assert.equal(drag.activeId, '');
  assert.equal(drag.motion('groups').tilt, 0);
  assert.equal(drag.motion('vpn').tilt, 0);
  detachEnter();
  detachDrop();
  drag.jiggle(['groups'], true, true);
  assert.equal(dragEvents.length, 0, 'detach 后过期回调和后续 jiggle 均应被忽略');

  // 四列中的普通卡片允许横向拖动。减弱动态时直接落定，模式卡仍只跟随纵向位移。
  const wideDrag = new DashboardDrag();
  wideDrag.attach(dragUi, (order) => { committed = order.slice(); });
  const trio = ['mode', 'services', 'exit'];
  wideDrag.pickUp('services', trio, 135, 240, measuredGrid(trio, cardSizes, 552, true), dragScroller,
    { top: 80, bottom: 720 }, false);
  wideDrag.move(417, 240);
  assert.equal(wideDrag.motion('services').x, 282);
  assert.equal(wideDrag.motion('exit').x, -282);
  wideDrag.drop();
  assert.deepEqual(plain(committed), ['mode', 'exit', 'services']);
  wideDrag.pickUp('mode', trio, 135, 240, measuredGrid(trio, cardSizes, 552, true), dragScroller,
    { top: 80, bottom: 720 }, false);
  wideDrag.move(417, 260);
  assert.equal(wideDrag.motion('mode').x, 0);
  wideDrag.reset();
  // 把代理组前的内网卡拖走时，边上的小卡换行，同一张卡片应取目标行的高度。
  wideDrag.pickUp('lan', allCards, 135, 320, measuredGrid(allCards, cardSizes, 552, true), dragScroller,
    { top: 80, bottom: 720 }, false);
  wideDrag.move(135, 170);
  assert.equal(wideDrag.preview.get('services').height, 175);
  wideDrag.drop();
  assert.equal(wideDrag.preview, undefined);
  wideDrag.detach();

  const frames = [];
  const notices = [];
  const ui = { ...dragUi, getHostContext: () => freshContext,
    getPromptAction: () => ({ showToast: ({ message }) => notices.push(message) }),
    postFrameCallback: callback => frames.push(callback) };
  const ConnectionState = { Disconnected: 0, Connecting: 1, Connected: 2, Disconnecting: 3 };
  const link = controls('DashboardLink', { ConnectionState });
  const dashboardLink = new link.DashboardLink();
  dashboardLink.follow(ui, 'on');
  frames.shift().onFrame();
  frames.shift().onFrame();
  assert.equal(dashboardLink.connected, true);
  dashboardLink.sync('off');
  frames.shift().onFrame();
  assert.deepEqual([dashboardLink.connected, dashboardLink.power], [false, 'off'], '离屏同步后迟到帧不能点亮背景');
  dashboardLink.follow(ui, 'on');
  await advance(120);
  assert.deepEqual([dashboardLink.connected, dashboardLink.power], [true, 'on'], '收不到帧时卡片也应跟上连接状态');
  while (frames.length) frames.shift().onFrame();

  const scroll = load(path.join(homeSource, 'DashboardParallax.ets'));
  const heroPin = { pinned: false };
  const connection = { connected: true, coreReady: true, mode: 'rule', state: ConnectionState.Connected,
    hostState: 'running', forward: 'running', intent: 'started', probeStamp: () => stamped(7) };
  const bindings = { connection, dashboardLink, dashboardSettings: fresh, ConnectionState };
  const effects = {
    opacity: opacity => ({ opacity, combine(effect) { return { animation: options => ({ opacity, effect, options }) }; } }),
    translate: offset => offset, scale: factor => factor
  };
  const { HomePage, DashboardCardGrid } = controls('HomePage', {
    ...layout, ...scroll, ...bindings, ...link, dashboardLink, DashboardDrag, heroPin,
    windowInsets: () => ({ large: false, wide: false }), Scroller: class {}, TransitionEffect: effects,
    TAB_HEADER_HEIGHT: 60, PAGE_GUTTER: 16, INTERACTIVE_FRAME_RATE: {},
    curves: { ...arkUiFixture.curves, responsiveSpringMotion: (...args) => args },
    animationsEnabled: () => true, accessibility: { offAnimationReduceStateChange() {} }
  });
  HomePage.prototype.getUIContext = () => ui;
  const page = new HomePage();
  page.appeared = true;
  page.visible = true;
  page.editing = true;
  page.reduceMotion = false;
  page.drag.attach(ui, cards => page.reorder(cards));
  const beforeMonitor = uiFlushes;
  page.updateDisplayedCards();
  page.editingChanged();
  page.motionChanged();
  assert.equal(uiFlushes, beforeMonitor, '卡片监听期间禁止同步刷新界面');
  await advance(0);
  assert.notEqual(page.drag.motion('groups').tilt, 0, '退出监听栈后才启动卡片摆动');
  page.reduceMotion = true;
  page.motionChanged();
  await advance(0);
  assert.equal(page.drag.motion('groups').tilt, 0, '减弱动态必须使编辑卡片回正');

  let yOffset = 0;
  page.pageBound = true;
  page.scroller = { currentOffset: () => ({ yOffset }), scrollTo: options => { yOffset = options.yOffset; } };
  page.heroHeight = 240;
  for (const reduced of [true, false]) {
    page.reduceMotion = reduced;
    page.editing = false;
    for (const [start, inside, change, end] of [[87, 0, 0, 87], [87, 0, 34, 274], [240, 0, 0, 240], [370, 130, 21, 391]]) {
      yOffset = start;
      page.editCards();
      assert.equal(yOffset, inside, '编辑收起首屏后原卡片不跳位');
      yOffset += change;
      page.editCards();
      assert.equal(yOffset, end, '退出编辑应保留编辑时滚动或恢复原首屏偏移');
    }
  }
  page.trackScroll(-80);
  assert.equal(page.heroScroll.offset, -80, '下拉回弹的负向位移须传到天色');
  assert.equal(scroll.parallaxProgress(page.heroScroll.offset), 0);
  page.trackScroll(120);
  assert.ok(scroll.parallaxShift(page.heroScroll.offset) > 0 && scroll.parallaxShift(page.heroScroll.offset) < 120);
  page.trackScroll(1000);
  assert.equal(scroll.parallaxProgress(page.heroScroll.offset), 1);

  // 子节点沿用上轮未显式覆盖的测量约束，模拟 ArkUI 换列后旧的等高值仍存在。
  const grid = new DashboardCardGrid();
  grid.wide = true;
  grid.cards = ['services', 'exit'];
  grid.measured = value => page.gridMeasured(value);
  const children = [80, 147].map(natural => ({
    measure(constraint) {
      this.limits = { ...this.limits, ...constraint };
      this.height = Math.min(this.limits.maxHeight ?? Infinity, Math.max(this.limits.minHeight ?? 0, natural));
      return { height: this.height };
    },
    layout(position) { this.position = position; }
  }));
  for (const width of [600, 340, 600, 340]) {
    const size = grid.onMeasureSize({}, children, { maxWidth: width, maxHeight: 900 });
    grid.onPlaceChildren({}, children, {});
    page.resetSlotHeights();
    while (frames.length) frames.shift().onIdle();
    if (width === 600) {
      assert.equal(size.height, 147);
      assert.equal(page.cardHeight('services'), 147, '首帧重置不得吞掉同行等高回调');
    } else {
      assert.equal(children[0].height, 80, '换列后须恢复内容自然高度');
      assert.equal(children[1].position.y, 92);
      assert.equal(page.cardHeight('services'), 'auto');
    }
  }
  page.reduceMotion = true;
  page.editing = true;
  page.closeEditing();
  const beforeUnmount = uiFlushes;
  page.aboutToDisappear();
  await advance(0);
  assert.equal(uiFlushes, beforeUnmount, '卸载必须丢弃待执行的退出编辑与摆动');

  await fresh.commit({ cards: [] }, fresh.revision);
  assert.deepEqual(plain(fresh.cards), []);
  const emptyPage = new HomePage();
  emptyPage.displayedCards = fresh.cards;
  emptyPage.pageHeight = 720;
  emptyPage.heroHeight = 250;
  assert.equal(emptyPage.hasCardSheet(), false, '所有卡片关闭后不展示空面板');
  emptyPage.editing = true;
  assert.equal(emptyPage.hasCardSheet(), true);
  emptyPage.editing = false;
  emptyPage.displayedCards = ['exit'];
  assert.equal(emptyPage.sheetMinHeight(), 410, '短面板应延伸至窗口底边');
  emptyPage.pageHeight = 200;
  assert.equal(emptyPage.sheetMinHeight(), 0);

  const legacyIds = ['google', 'youtube', 'github', 'telegram', 'x', 'instagram', 'netflix', 'spotify', 'wikipedia',
    'reddit', 'discord', 'tiktok', 'chatgpt', 'claude', 'gemini', 'perplexity', 'deepseek', 'poe', 'huggingface',
    'bilibili', 'baidu', 'netease', 'future-id'];
  const oldSlots = legacyIds.map((id, index) => ({ id, visible: index % 2 === 0, drawer: { custom: index } }));
  legacyPreferences = { serviceLayout: JSON.stringify(oldSlots), drawerOptions: { untouched: true }, hideIp: true };
  const legacyContext = await makeContext('legacy');
  const migrated = new DashboardSettings(); await migrated.load(legacyContext);
  assert.equal(migrated.ready, true);
  assert.deepEqual(plain(migrated.cards), ['mode', ...layout.LEGACY_DASHBOARD_CARDS]);
  assert.deepEqual(plain(migrated.services.slice(0, oldSlots.length).map((slot) => slot.id)), legacyIds);
  assert.equal(migrated.services.find((slot) => slot.id === 'youtube').visible, false);
  assert.equal(migrated.services.find((slot) => slot.id === 'future-id').legacy, true);
  const before = JSON.parse(await fs.readFile(path.join(legacyContext.filesDir, 'dashboard.json'), 'utf8'));
  assert.deepEqual(before.legacyPreferences, legacyPreferences);
  const reversed = migrated.services.slice().reverse();
  await migrated.commit({ services: reversed }, migrated.revision);
  assert.deepEqual(plain(services.encodeServiceSlots(migrated.services)).find((slot) => slot.id === 'future-id').drawer,
    { custom: 22 });
  const reopened = new DashboardSettings(); await reopened.load(legacyContext);
  assert.equal(reopened.services.length, migrated.services.length);
  assert.equal(reopened.hideIp, true);
  await assert.rejects(reopened.commit({ services: reopened.services.map((slot) => ({ ...slot, visible: false })) },
    reopened.revision));
  assert.ok(reopened.services.some((slot) => slot.visible));

  const documentPath = path.join(legacyContext.filesDir, 'dashboard.json');
  const external = JSON.parse(await fs.readFile(documentPath, 'utf8'));
  external.revision++; external.futureField = { keep: true };
  await fs.writeFile(documentPath, JSON.stringify(external));
  await assert.rejects(reopened.commit({ cards: ['exit', 'memory'] }, reopened.revision));
  assert.equal(reopened.failure, 'conflict'); assert.equal(reopened.hasDraft, true);
  await reopened.retryDraft();
  assert.deepEqual(plain(reopened.cards), ['exit', 'memory']);
  assert.deepEqual(JSON.parse(await fs.readFile(documentPath, 'utf8')).futureField, { keep: true });
  const stable = await fs.readFile(documentPath, 'utf8');
  failRename = true;
  await assert.rejects(reopened.commit({ cards: ['exit', 'services'] }, reopened.revision));
  assert.equal(await fs.readFile(documentPath, 'utf8'), stable);
  assert.deepEqual(plain(reopened.cards), ['exit', 'memory']);
  failRename = false; await reopened.retryDraft();
  assert.deepEqual(plain(reopened.cards), ['exit', 'services']);
  const retained = await fs.readFile(documentPath, 'utf8');
  failRename = true;
  const unsaved = reopened.commit({ hideIp: false }, reopened.revision);
  reopened.discardDraft();
  await assert.rejects(unsaved);
  assert.equal(reopened.hasDraft, true);
  assert.equal(reopened.hideIp, true);
  reopened.discardDraft();
  assert.equal(reopened.hasDraft, false, '放弃未保存更改后解除编辑阻塞');
  assert.equal(reopened.failure, '');
  failRename = false;
  await reopened.retryDraft();
  assert.equal(await fs.readFile(documentPath, 'utf8'), retained);
  legacyPreferences = { serviceLayout: '{broken' };
  const corruptContext = await makeContext('corrupt'); const corrupt = new DashboardSettings();
  await corrupt.load(corruptContext); assert.equal(corrupt.ready, false);
  assert.equal(await io.access(path.join(corruptContext.filesDir, 'dashboard.json')), false);
  assert.equal(legacyPreferences.serviceLayout, '{broken');
  corrupt.discardDraft();
  assert.equal(corrupt.failure, 'read');
  const retryPage = new HomePage();
  retryPage.settings = corrupt;
  retryPage.context = corruptContext;
  assert.equal(retryPage.hasCardSheet(), true);
  assert.equal(retryPage.canEditCards(), true, '首次读取失败应保留重试入口');
  legacyPreferences = {};
  await retryPage.loadSettings();
  assert.equal(corrupt.ready, true, '修复损坏配置后允许原位重载');

  const { ControllerSocket } = load(path.join(ets, 'shared/ControllerSocket.ets'));
  const delivered = [];
  const push = new ControllerSocket('/traffic', text => delivered.push(text));
  push.start('/unused'); await flush();
  const original = streams.at(-1);
  const late = original.listeners('message')[0];
  for (let second = 1; second <= 125; second++) {
    await advance(1000);
    original.emit('message', undefined, String(second));
  }
  assert.equal(delivered.at(-1), '125', '不回 pong 的推送端点不能每分钟被断开');
  original.emit('close'); await advance(2000);
  const reconnected = streams.at(-1);
  reconnected.emit('message', undefined, 'fresh');
  late(undefined, 'obsolete');
  assert.equal(delivered.at(-1), 'fresh', '真实断线要重连且拒绝旧会话消息');
  push.stop();

  const { Traffic, appendTrafficSample, HISTORY_SIZE } = load(path.join(ets, 'client/Traffic.ets'));
  const traffic = new Traffic(); traffic.start('/unused', 'shell'); traffic.start('/unused', 'card');
  const socket = sockets.at(-1);
  for (let index = 0; index < 35; index++) {
    clock.now += 1000; socket.emit({ up: index, down: index * 2, upTotal: index * 10, downTotal: index * 20 });
    for (const callback of timers.values()) { callback(); }
  }
  assert.equal(traffic.samples.length, HISTORY_SIZE); assert.equal(HISTORY_SIZE, 30);
  traffic.stop('shell'); assert.equal(socket.active, true);
  clock.now += 5000; for (const callback of timers.values()) { callback(); }
  assert.equal(traffic.stale, true);
  socket.emit({ up: 7, down: 11 }); for (const callback of timers.values()) { callback(); }
  assert.ok(traffic.samples.some((sample) => !sample.available));
  const chart = load(path.join(homeSource, 'TrafficChart.ets'));
  assert.ok((chart.dashboardTrafficPath(traffic.samples, true, 290, 56).match(/M/g) ?? []).length >= 2);
  traffic.stop('card'); assert.equal(socket.active, false); assert.equal(timers.size, 0);
  assert.equal(traffic.stale, false, '退订但未断开连接时保留最后速率，避免回前台闪成过期');
  socket.emit({ up: 999, down: 999 }); assert.equal(traffic.up, 7);
  traffic.start('/unused', 'card');
  assert.equal(traffic.stale, false, '回前台重新订阅时保留已有速率');
  const resumedSocket = sockets.at(-1);
  clock.now += 200;
  resumedSocket.emit({ up: 42, down: 84, upTotal: 420, downTotal: 840 });
  assert.equal(traffic.up, 42, '重连后的首条速率推送立即发布，不等待 1 秒定时器');
  assert.equal(traffic.down, 84);
  clock.now += 5000; for (const callback of timers.values()) { callback(); }
  assert.equal(traffic.stale, true, '重连后长时间无推送仍应标记过期');
  traffic.stop('card');
  traffic.reset(); assert.equal(traffic.upTotal, 0); assert.equal(traffic.samples.length, 0); assert.equal(traffic.stale, true);

  const rates = [];
  traffic.start('/unused', 'card');
  const shared = sockets.at(-1);
  traffic.watchSpeed('/unused', (...args) => rates.push(args));
  shared.emit({ up: 13, down: 42 });
  traffic.stop('card');
  shared.emit({ up: 22, down: 31 });
  assert.equal(traffic.samples.length, 1, '后台通知不刷新不可见的图表');
  clock.now += 5000;
  for (const callback of timers.values()) { callback(); }
  assert.deepEqual(rates, [[13, 42, true], [22, 31, true], [0, 0, false]]);
  traffic.unwatchSpeed();
  assert.equal(shared.active, false);

  // 跨整秒边界抖动（如 10.995s -> 12.015s -> 12.990s -> 14.020s）不得被误判为断档或覆写丢点。
  const jitter = new Traffic();
  jitter.start('/unused', 'card');
  const jitterSocket = sockets.at(-1);
  for (const [at, up, down] of [[200995, 100, 200], [202015, 0, 0], [202990, 0, 0], [204020, 300, 400]]) {
    clock.now = at;
    jitterSocket.emit({ up, down });
  }
  assert.equal(jitter.samples.length, 4, '跨整秒抖动应保留全部 4 个连续采样点');
  assert.ok(jitter.samples.every((sample) => sample.available), '正常每秒推送抖动不得插入假断档');
  const jitterGraph = chart.dashboardTrafficGraph(jitter.samples, true, 290, 56);
  assert.equal((jitterGraph.line.match(/M/g) ?? []).length, 1, '连续采样只应绘制一条完整曲线');
  assert.ok(jitterGraph.area.length > 0, '连续曲线应绘制闭合面积填充');
  const firstY = Number(/M[0-9.-]+ ([0-9.-]+)/.exec(jitterGraph.line)?.[1] ?? 56);
  assert.ok(firstY < 56, '0 B/s 基线应保留在底边裁剪线内');
  const orphanGraph = chart.dashboardTrafficGraph([
    { timestamp: 1000, up: 10, down: 10, available: true },
    { timestamp: 2000, up: 0, down: 0, available: false },
    { timestamp: 3000, up: 20, down: 20, available: true }
  ], true, 290, 56);
  assert.equal(orphanGraph.area, '', '孤立单点不应生成零宽面积毛刺');
  jitter.stop('card');

  // 短暂离开首页（如切后台或切页签 8 秒）恢复订阅时无缝续接曲线，不插入中间断档；久离超过 1 分钟重新起画。
  const resumedTraffic = new Traffic();
  resumedTraffic.start('/unused', 'card');
  const resumedFirstSocket = sockets.at(-1);
  for (let index = 0; index < 5; index++) {
    clock.now += 1000;
    resumedFirstSocket.emit({ up: 100 + index * 20, down: 200 + index * 30 });
  }
  resumedTraffic.stop('card');
  clock.now += 8000;
  resumedTraffic.start('/unused', 'card');
  const resumedSecondSocket = sockets.at(-1);
  clock.now += 1000;
  resumedSecondSocket.emit({ up: 220, down: 350 });
  assert.equal(resumedTraffic.samples.length, 6, '短暂离开恢复订阅应无缝接续采样');
  assert.ok(resumedTraffic.samples.every((sample) => sample.available), '短暂离开恢复订阅不得插入空白断档');
  assert.equal((chart.dashboardTrafficGraph(resumedTraffic.samples, false, 290, 56).line.match(/M/g) ?? []).length, 1,
    '短暂离开恢复后曲线保持单段连续');
  resumedTraffic.stop('card');
  clock.now += 70000;
  resumedTraffic.start('/unused', 'card');
  const resumedThirdSocket = sockets.at(-1);
  clock.now += 1000;
  resumedThirdSocket.emit({ up: 50, down: 90 });
  assert.equal(resumedTraffic.samples.length, 1, '离开超过 1 分钟后应清空旧曲线重新起画');
  assert.equal(resumedTraffic.samples[0].available, true);
  resumedTraffic.stop('card');

  for (const [gap, paused, expected] of [
    [499, false, [2]], [500, false, [1, 2]], [3499, false, [1, 2]], [3500, false, [1, null, null, null, 2]],
    [3500, true, [1, 2]], [59999, true, [1, 2]], [60000, true, [2]]
  ]) {
    const series = new Traffic();
    series.start('/unused');
    sockets.at(-1).emit({ up: 1, down: 0 });
    if (paused) series.stop();
    clock.now += gap;
    if (paused) series.start('/unused');
    sockets.at(-1).emit({ up: 2, down: 0 });
    assert.deepEqual(Array.from(series.samples, item => item.available ? item.up : null), expected,
      `流量分桶边界 gap=${gap} paused=${paused}`);
    series.stop();
  }
  for (const density of [1, 1.5, 3]) {
    const width = 290 * density, height = 46 * density;
    const samples = [true, true, false, true, true].map((available, index) =>
      ({ timestamp: index * 1000, available, up: 0, down: index < 2 ? 0 : 100000 }));
    const chartSegments = chart.dashboardTrafficGraph(samples, false, width, height);
    const segments = chartSegments.line.trim().split('M').slice(1).map(segment => segment.match(/[\d.]+/g).map(Number));
    assert.equal(segments.length, 2);
    assert.equal(segments[1].at(-2), width, '曲线末点应到达实际像素宽度');
    assert.ok(segments[0][1] < height && segments[0][1] === segments[0].at(-1), '纯零速率段不能贴边或被邻段峰值拉高');
    assert.ok(segments[1][1] < segments[0][1]);
    assert.equal((chartSegments.area.match(/Z/g) ?? []).length, 2, '缺测处必须分别封闭面积');
  }
  const duplicate = appendTrafficSample([{ timestamp: 1000, up: 2, down: 3, available: true }],
    { timestamp: 1900, up: 8, down: 9, available: true });
  assert.equal(duplicate.length, 1); assert.equal(duplicate[0].up, 8);

  const checks = load(path.join(ets, 'client/ServiceCheck.ets'));
  assert.equal(checks.serviceReachability(200), 'reachable');
  assert.equal(checks.serviceReachability(403), 'restricted');
  const task = new checks.ServiceCheckTask();
  const probeTarget = 'https://www.google.com/generate_204?first=one&second=two';
  const run = task.run('/unused', [{ id: 'legacy-test', url: probeTarget }], 'route-a', true);
  await flush(); assertCoreRequest(requests.at(-1), probeTarget, 'GET', 10000); respondProbe(requests.at(-1), {}, 403);
  const checked = await run;
  assert.equal(checked[0].reachability, 'restricted'); assert.equal(checked[0].availability, 'unknown');
  assert.equal(checked[0].bootId, 'host-boot'); assert.equal(checked[0].revision, 7);
  const methodRun = new checks.ServiceCheckTask().run('/unused', [{ id: 'legacy-test', url: probeTarget }], 'route-a', true);
  await flush(); respondProbe(requests.at(-1), {}, 405);
  const methodResult = (await methodRun)[0];
  assert.equal(methodResult.httpCode, 405); assert.equal(methodResult.reachability, 'restricted');
  assert.equal(methodResult.availability, 'unknown'); assert.equal(methodResult.failure, '');
  for (const code of [429, 504, 503, 403]) {
    const failedRun = new checks.ServiceCheckTask().run('/unused', [{ id: 'google', url: probeTarget }], 'route-a', true);
    await flush(); respond(requests.at(-1), { message: 'fixture-control-error' }, code);
    if (code === 504) {
      await flush();
      respond(requests.at(-1), { message: 'fixture-control-error' }, code);
    }
    const failed = (await failedRun)[0];
    assert.equal(failed.httpCode, 0);
    assert.equal(failed.controlStatus, code);
    assert.equal(failed.availability, code === 504 ? 'timeout' : code === 503 ? 'failed' : 'unknown');
    assert.equal(failed.failure, code === 429 ? 'capacity' : code === 504 ? 'timeout' : code === 503 ? 'transport' : 'controller');
    if (code === 429) { assert.equal(failed.reachability, 'notChecked'); }
  }
  const { probeFailureLabel, exitFailureLabel, exitSourceError, exitIpv6Label, exitQualityFailureLabel,
    exitCardLoading, exitCardQualityLoading, exitDetailsLoading, exitDetailsQualityLoading } =
    load(path.join(homeSource, 'DashboardProbe.ets'));
  const google = [{ id: 'google', url: probeTarget }];
  for (const [message, reason, short, detail] of [
    ['probe_proxy_eof', 'proxyEof', 'dash_svc_proxy_eof', 'dash_probe_proxy_eof'],
    ['probe_proxy_closed', 'proxyClosed', 'dash_svc_proxy_closed', 'dash_probe_proxy_closed'],
    ['probe_cooldown', 'cooldown', 'dash_svc_cooldown', 'dash_probe_cooldown'],
    ['probe_tls_closed', 'tlsClosed', 'dash_svc_tls_closed'], ['probe_tls_failed', 'tls', 'dash_svc_tls'],
    ['probe_dial_failed', 'dial', 'dash_svc_dial'], ['probe_http_failed', 'http', 'dash_probe_http'],
    ['untrusted error text', 'transport', 'dash_probe_network']
  ]) {
    const pending = new checks.ServiceCheckTask().run('/unused', google, 'route-a', true);
    await flush(); respond(requests.at(-1), { message }, 503);
    const [result] = await pending;
    assert.equal(result.failure, reason); assert.equal(result.controlStatus, 503);
    assert.equal(result.httpCode, 0); assert.equal(probeFailureLabel(result.failure, true), `app.string.${short}`);
    if (detail) assert.equal(probeFailureLabel(result.failure), `app.string.${detail}`);
    if (reason === 'cooldown') {
      assert.equal(result.availability, 'unknown');
      assert.equal(result.reachability, 'notChecked');
    }
    assert.equal(JSON.stringify(result).includes(message), false);
  }
  for (const id of ['chatgpt', 'netflix']) {
    const paused = new checks.ServiceCheckTask().run('/unused', [{ id, url: '' }], 'route-a', true);
    await flush();
    const primaryCheck = requests.at(-1);
    respond(primaryCheck, { message: 'probe_cooldown' }, 503);
    await flush();
    assert.equal(requests.at(-1), primaryCheck, '主判据未执行，不能立即发辅助请求或把熔断判成地区受限');
    const [item] = await paused;
    assert.equal(item.failure, 'cooldown');
    assert.equal(item.availability, 'unknown');
  }
  const siteError = new checks.ServiceCheckTask().run('/unused', google, 'route-a', true);
  await flush(); respondProbe(requests.at(-1), { message: 'probe_tls_closed' }, 503);
  const [siteResult] = await siteError;
  assert.equal(siteResult.httpCode, 503); assert.equal(siteResult.controlStatus, 0);
  assert.equal(siteResult.failure, ''); assert.equal(siteResult.availability, 'unavailable');
  const directTls = new checks.ServiceCheckTask().run('/unused', google, 'direct', false);
  await flush(); requests.at(-1).reject({ code: 2300060 });
  assert.equal((await directTls)[0].failure, 'tls');
  const changedRun = new checks.ServiceCheckTask().run('/unused', [{ id: 'google', url: probeTarget }], 'route-a', true);
  const changedFailure = assert.rejects(changedRun, (error) => error.reason === 'routeChanged');
  await flush(); respond(requests.at(-1), { message: 'route changed' }, 409); await changedFailure;
  const mixedRun = new checks.ServiceCheckTask().run('/unused', [
    { id: 'google', url: probeTarget }, { id: 'github', url: 'https://github.com/' }
  ], 'route-a', true);
  const mixedFailure = assert.rejects(mixedRun, (error) => error.reason === 'routeChanged');
  await flush(); respondProbe(requests.at(-2), {}, 200, 7); respondProbe(requests.at(-1), {}, 200, 8); await mixedFailure;
  const directRun = new checks.ServiceCheckTask().run('/unused', [{ id: 'legacy-test', url: probeTarget }], 'direct', false);
  await flush(); const directRequest = requests.at(-1);
  assert.equal(directRequest.url, probeTarget); assert.equal(directRequest.options.method, 'GET');
  assert.equal(directRequest.options.header.Authorization, undefined); assert.equal(directRequest.options.usingProxy, false);
  respond(directRequest, {}, 405); const directResult = (await directRun)[0];
  assert.equal(directResult.httpCode, 405); assert.equal(directResult.reachability, 'restricted');
  assert.equal(directResult.availability, 'unknown');
  assert.equal(directResult.routed, false); assert.equal(directResult.bootId, '');

  const claudeRun = new checks.ServiceCheckTask().run('/unused',
    [{ id: 'claude', url: 'https://claude.ai/' }], 'route-a', true);
  await flush();
  const claudeRequest = requests.at(-1);
  assertCoreRequest(claudeRequest, 'https://claude.ai/cdn-cgi/trace', 'GET', 10000);
  assert.match(JSON.parse(claudeRequest.options.extraData).headers['User-Agent'], /Chrome\/120/);
  respondProbe(claudeRequest, 'loc=JP\n');
  const claudeResult = (await claudeRun)[0];
  assert.equal(claudeResult.availability, 'available'); assert.equal(claudeResult.region, 'JP');
  assert.equal(claudeResult.reachability, 'reachable'); assert.equal(claudeResult.delay, 37);

  const chatRun = new checks.ServiceCheckTask().run('/unused',
    [{ id: 'chatgpt', url: 'https://chatgpt.com/' }], 'route-a', true);
  await flush(); respondProbe(requests.at(-1), 'Request is not allowed. Please try again later.', 403);
  await flush(); respondProbe(requests.at(-1), 'loc=JP\n');
  await flush(); respondProbe(requests.at(-1), '{}');
  const chatResult = (await chatRun)[0];
  assert.equal(chatResult.httpCode, 403); assert.equal(chatResult.availability, 'available');
  assert.equal(chatResult.reachability, 'reachable'); assert.equal(chatResult.region, 'JP');

  for (const primary of [true, false]) {
    const partial = new checks.ServiceCheckTask().run('/unused', [{ id: 'chatgpt', url: '' }], 'route-a', true);
    await flush();
    if (primary) { respond(requests.at(-1), { message: 'probe_tls_closed' }, 503); }
    else { respondProbe(requests.at(-1), 'Request is not allowed. Please try again later.', 403); }
    await flush(); respond(requests.at(-1), { message: 'probe_tls_failed' }, 503);
    await flush(); respondProbe(requests.at(-1), '{}');
    const [item] = await partial;
    assert.equal(item.failure, primary ? 'tlsClosed' : '');
    assert.equal(item.availability, primary ? 'failed' : 'available');
    assert.equal(item.controlStatus, primary ? 503 : 0);
  }
  const changingChat = new checks.ServiceCheckTask().run('/unused',
    [{ id: 'chatgpt', url: 'https://chatgpt.com/' }], 'route-a', true);
  const changingChatRejected = assert.rejects(changingChat, (error) => error.reason === 'routeChanged');
  await flush(); respondProbe(requests.at(-1), 'Request is not allowed. Please try again later.', 403);
  await flush(); const traceBeforeChange = requests.at(-1);
  respondProbe(traceBeforeChange, 'loc=JP\n', 200, 8);
  await changingChatRejected; await flush();
  assert.equal(requests.at(-1), traceBeforeChange, '多步检测切换路由后不能继续或发布混合出口结果');

  const { DashboardServiceState } = load(path.join(homeSource, 'DashboardServiceState.ets'));
  const sharedServices = new DashboardServiceState();
  const serviceInputs = { ...bindings, dashboardServiceState: sharedServices, probeFailureLabel,
    ...services, ...load(path.join(ets, 'components/KeyedListSource.ets')) };
  const rows = controls('DashboardServiceRow', serviceInputs);
  const { DashboardServices } = controls('DashboardServices', { ...serviceInputs, ...rows });
  DashboardServices.prototype.getUIContext = () => ui;
  const card = new DashboardServices();
  card.visible = true;
  card.syncManageRows();
  const bound = ['google', 'github', 'youtube', 'chatgpt', 'claude'].map(slotId =>
    Object.assign(new rows.DashboardServiceRow(), { slotId }));
  const preview = () => bound.filter(row => row.shownOnDashboard()).map(row => row.slotId);
  assert.deepEqual(preview(), ['google', 'github', 'youtube', 'chatgpt'], '预览名额应为四项');
  await card.setVisible('github', false);
  assert.equal(bound[1].slot().visible, false, '同键管理行必须读取新开关');
  assert.deepEqual(preview(), ['google', 'youtube', 'chatgpt', 'claude'], '隐藏一项后由下一可见服务补位');
  await card.move(4, 0);
  assert.equal(card.manageRows.getData(0).key, 'claude', '系统已移动的行应静默同步');
  failRename = true;
  await card.move(0, 4);
  failRename = false;
  assert.equal(card.manageRows.getData(0).key, 'claude', '排序未保存时管理行回到已提交顺序');
  await card.setVisible('github', true);
  assert.equal(bound[1].slot().visible, false, '草稿未处理前禁止覆盖');
  fresh.discardDraft();
  await card.setVisible('github', true);
  assert.equal(bound[1].slot().visible, true);
  const managed = new DashboardSettings(); await managed.load(freshContext);
  assert.deepEqual(plain(managed.services.slice(0, 5).map(slot => slot.id)),
    ['claude', 'google', 'github', 'youtube', 'chatgpt'], '显隐更新后必须保留用户顺序');
  const startPreview = requests.length;
  card.sync(); await flush();
  assert.equal(requests.length - startPreview, 4);
  const [previewClaude, previewGoogle, previewGithub, previewYoutube] = requests.slice(startPreview);
  respondProbe(previewClaude, 'loc=JP');
  respondProbe(previewGithub, {}, 200);
  respondProbe(previewYoutube, 'YouTube Premium');
  await flush();
  assert.equal(card.initialChecking(bound[0].slot()), true);
  respondProbe(previewGoogle, {}, 204); await flush();
  assert.equal(card.latencyOf(bound[0].slot()), 37);
  const again = sharedServices.runSingle('google'); await flush();
  assert.equal(card.latencyOf(bound[0].slot()), 37, '刷新期间预览应保留旧读数');
  assert.equal(bound[0].canRun(), false);
  assert.equal(bound[1].canRun(), true, '单项重测不能锁住兄弟行');
  respondProbe(requests.at(-1), {}, 503); await again;
  assert.equal(bound[0].statusLabel(), 'app.string.dash_service_unreachable', '目标 HTTP 错误应替换旧延迟');
  assert.equal(card.latencyOf(bound[0].slot()), 0);
  const all = sharedServices.run(['google', 'github']); await flush();
  const [batchGoogle, batchGithub] = requests.slice(-2);
  respondProbe(batchGithub, {}, 403); await flush();
  assert.equal(bound[1].statusLabel(), 'app.string.dash_service_restricted', '全量检测按完成顺序逐行提交');
  assert.equal(bound[0].checking(), true);
  respondProbe(batchGoogle, {}, 204); await all;
  card.aboutToDisappear();

  const state = new DashboardServiceState(); state.observe('/unused', 'route-a', true, true, []);
  const oldRun = state.run(['google']); await flush(); const oldRequest = requests.at(-1);
  state.observe('/unused', 'route-b', true, true, []); assert.equal(oldRequest.destroyed, true);
  const newRun = state.run(['google']); await flush(); const newRequest = requests.at(-1);
  respondProbe(oldRequest); respondProbe(newRequest); await Promise.all([oldRun, newRun]);
  assert.equal(state.results.google.route, 'route-b');
  // 离页不中断已有的一次性检测，切页期间返回的响应正常落盘；仅在路由变更或断开时中止。
  const backgroundRun = state.run(['google']); await flush(); const backgroundRequest = requests.at(-1);
  state.observe('/unused', 'route-b', true, false, []);
  assert.equal(backgroundRequest.destroyed, false, '切页不取消已发出的一次性检测');
  respondProbe(backgroundRequest, {}, 500); await backgroundRun;
  assert.equal(state.results.google.httpCode, 500);
  state.observe('/unused', 'route-b', true, true, []);
  const obsoleteRun = state.run(['google']); await flush(); respond(requests.at(-1), { message: 'route changed' }, 409);
  await obsoleteRun; assert.equal(state.failure, 'routeChanged'); assert.equal(Object.keys(state.results).length, 0);
  const singleBeforeChange = state.runSingle('google');
  const siblingBeforeChange = state.runSingle('github');
  await flush(); const staleSibling = requests.at(-1);
  respond(requests.at(-2), {}, 409); await flush();
  assert.equal(staleSibling.destroyed, true, '一个出口已失效必须撤回同代未完成探测');
  respondProbe(staleSibling); await Promise.all([singleBeforeChange, siblingBeforeChange]);
  assert.equal(state.failure, 'routeChanged'); assert.deepEqual(plain(state.results), {});

  const automatic = new DashboardServiceState();
  const beforeAutomatic = requests.length;
  automatic.observe('/unused', 'auto-a', true, false, ['google']);
  await flush(); assert.equal(requests.length, beforeAutomatic);
  automatic.observe('/unused', 'auto-a', true, true, ['google']);
  await flush(); const automaticGoogle = requests.at(-1);
  assertCoreRequest(automaticGoogle, 'https://www.google.com/generate_204', 'GET', 10000);
  automatic.observe('/unused', 'auto-a', true, true, ['google', 'github']);
  await flush();
  const automaticGithub = requests.at(-1);
  assertCoreRequest(automaticGithub, 'https://github.com/', 'GET', 10000);
  assert.equal(requests.length, beforeAutomatic + 2, '展开抽屉补测新服务，不等待或重复在途的行');
  respondProbe(automaticGoogle, {}, 204); await flush();
  assert.equal(automatic.results.google.httpCode, 204);
  automatic.observe('/unused', 'auto-a', true, true, ['google']);
  assert.equal(automaticGithub.destroyed, true);
  respondProbe(automaticGithub, {}, 403); await flush();
  assert.equal(automatic.results.github, undefined);
  automatic.observe('/unused', 'auto-a', true, false, ['google']);
  automatic.observe('/unused', 'auto-a', true, true, ['google']);
  await flush(); assert.equal(requests.at(-1), automaticGithub);

  clock.now += 60001;
  automatic.observe('/unused', 'auto-a', true, true, ['google', 'github']);
  await flush();
  const expiredGoogle = requests.at(-2); const expiredGithub = requests.at(-1);
  assertCoreRequest(expiredGoogle, 'https://www.google.com/generate_204', 'GET', 10000);
  assertCoreRequest(expiredGithub, 'https://github.com/', 'GET', 10000);
  respondProbe(expiredGoogle, {}, 204); await flush();
  assert.equal(automatic.results.google.checkedAt, clock.now, '单项检测完成后立即更新结果，不等待同批次其他服务');
  assert.equal(automatic.busy, true);
  assert.deepEqual(plain(automatic.busyIds), ['github']);
  respond(expiredGithub, {}, 429); await flush();
  assert.equal(automatic.results.github.reachability, 'notChecked');
  assert.equal(automatic.results.github.failure, 'capacity');
  assert.equal(automatic.busy, false);
  assert.deepEqual(plain(automatic.busyIds), []);
  automatic.observe('/unused', 'auto-a', true, true, ['google', 'github']);
  await flush(); assert.equal(requests.at(-1), expiredGithub);
  automatic.observe('/unused', 'auto-a', true, true, ['google', 'github', 'youtube']);
  await flush(); const cancelledAutomatic = requests.at(-1);
  automatic.cancel();
  automatic.observe('/unused', 'auto-a', true, true, ['google', 'github']);
  automatic.observe('/unused', 'auto-a', true, true, ['google', 'github', 'youtube']);
  respondProbe(cancelledAutomatic); await flush();
  assert.equal(cancelledAutomatic.destroyed, true);
  assert.equal(automatic.results.youtube, undefined);
  assert.equal(requests.at(-1), cancelledAutomatic);

  automatic.observe('/unused', 'auto-b', true, true, ['google']);
  await flush(); const routeBRequest = requests.at(-1);
  automatic.observe('/unused', 'auto-c', true, true, ['google']);
  await flush(); const routeCRequest = requests.at(-1);
  respondProbe(routeBRequest, {}, 200); respondProbe(routeCRequest, {}, 403); await flush();
  assert.equal(routeBRequest.destroyed, true);
  assert.equal(automatic.results.google.route, 'auto-c');
  assert.equal(automatic.results.google.httpCode, 403);
  assert.equal(automatic.results.google.availability, 'restricted');
  automatic.observe('/unused', 'auto-d', true, true, ['google', 'github']);
  await flush(); const rejectedBatch = requests.slice(-2);
  respond(rejectedBatch[0], {}, 409); await flush();
  respondProbe(rejectedBatch[1]); await flush();
  assert.equal(automatic.failure, 'routeChanged');
  assert.deepEqual(plain(automatic.results), {});
  assert.equal(rejectedBatch[1].destroyed, true, '一个出口已失效必须撤回同代未完成探测');
  assert.equal(requests.at(-1), rejectedBatch[1]);
  automatic.observe('/unused', 'auto-d', true, false, ['google']);

  const pausedServices = new DashboardServiceState();
  const watchPaused = (visible, ids = ['google', 'github']) =>
    pausedServices.observe('/unused', 'shared-route', true, visible, ids, stamped(7));
  watchPaused(true); await flush();
  const [earlyGoogle, pausedGithub] = requests.slice(-2);
  respond(earlyGoogle, { message: 'probe_proxy_eof' }, 503);
  respond(pausedGithub, { message: 'probe_cooldown' }, 503);
  await flush();
  assert.equal(pausedServices.results.google.failure, 'proxyEof');
  assert.equal(pausedServices.results.github.reachability, 'notChecked');
  assert.equal(pausedServices.busy, false, '等冷却时展示真实原因，不让服务格转圈');
  const beforeCooldown = requests.length;
  await advance(1000);
  watchPaused(false); watchPaused(true, ['google', 'github', 'youtube']); await flush();
  assert.equal(requests.length, beforeCooldown + 1);
  const otherNode = requests.at(-1);
  assertCoreRequest(otherNode, 'https://www.youtube.com/premium?hl=en', 'GET', 10000);
  respondProbe(otherNode, 'YouTube Premium'); await flush();
  assert.equal(pausedServices.results.youtube.availability, 'available');
  await advance(9999); assert.equal(requests.at(-1), otherNode, '切回首页不能绕过节点冷却');
  await advance(1);
  assert.equal(requests.length, beforeCooldown + 3);
  const [resumedGoogle, resumedGithub] = requests.slice(-2);
  respondProbe(resumedGoogle, {}, 204);
  respond(resumedGithub, { message: 'probe_proxy_closed' }, 503); await flush();
  assert.equal(pausedServices.results.google.availability, 'available');
  assert.equal(pausedServices.results.github.failure, 'proxyClosed');
  await advance(59999); assert.equal(requests.at(-1), resumedGithub, '短延迟复查只做一次');
  await advance(1); assertCoreRequest(requests.at(-1), 'https://github.com/', 'GET', 10000);
  respond(requests.at(-1), { message: 'probe_cooldown' }, 503); await flush();
  watchPaused(false); await advance(300000);
  assert.equal(requests.length, beforeCooldown + 4, '离屏后剩余复查均取消');

  const draining = new DashboardServiceState();
  draining.observe('/unused', 'drain', true, true, ['chatgpt', 'google']);
  await flush();
  const [firstStep, timedOut] = requests.slice(-2);
  draining.suspend();
  respondProbe(firstStep, 'Request is not allowed. Please try again later.', 403);
  respond(timedOut, {}, 504); await flush();
  assert.equal(requests.at(-1), timedOut, '后台不能继续多步协议或重试超时请求');
  assert.deepEqual(plain(draining.results), {});
  assert.equal(draining.busy, false);
  const occupying = new DashboardServiceState();
  const queuedService = new DashboardServiceState();
  const startOccupying = requests.length;
  occupying.observe('/unused', 'occupy', true, true, ['google', 'github', 'youtube', 'claude']);
  await flush();
  queuedService.observe('/unused', 'queued', true, true, ['google']);
  await flush(); queuedService.suspend();
  for (const request of requests.slice(startOccupying)) respondProbe(request, 'loc=JP\n');
  await flush();
  assert.equal(requests.length, startOccupying + 4, '页面离开后不能发送排队的服务请求');
  assert.equal(queuedService.busy, false);
  occupying.suspend();

  const recoveringServices = new DashboardServiceState();
  const watchRecovery = visible =>
    recoveringServices.observe('/unused', 'resume', true, visible, ['google', 'github', 'youtube']);
  watchRecovery(true); await flush();
  const [closedGoogle, restrictedGithub, busyYoutube] = requests.slice(-3);
  respond(closedGoogle, { message: 'probe_tls_closed' }, 503);
  respondProbe(restrictedGithub, {}, 403);
  respond(busyYoutube, {}, 429);
  await flush();
  assert.equal(recoveringServices.results.google, undefined, '首次断流不立即显示失败');
  assert.deepEqual(plain(recoveringServices.busyIds), ['google']);
  await advance(999); assert.equal(requests.at(-1), busyYoutube);
  await advance(1);
  assertCoreRequest(requests.at(-1), 'https://www.google.com/generate_204', 'GET', 10000);
  respond(requests.at(-1), { message: 'probe_tls_closed' }, 503); await flush();
  assert.equal(recoveringServices.results.google.failure, 'tlsClosed');
  assert.equal(recoveringServices.results.github.httpCode, 403);
  assert.equal(recoveringServices.results.youtube.failure, 'capacity');
  const beforeResume = requests.length;
  clock.now += 9999;
  watchRecovery(false); watchRecovery(true); await flush();
  assert.equal(requests.length, beforeResume, '短时间切回不重复请求');
  clock.now += 1;
  watchRecovery(true); await flush();
  assert.equal(requests.length, beforeResume, '停在首页不轮询');
  watchRecovery(false); watchRecovery(true); await flush();
  assert.equal(requests.length, beforeResume + 1, '仅补测瞬断，不重试目标拒绝和内核限频');
  const retryGoogle = requests.at(-1);
  assertCoreRequest(retryGoogle, 'https://www.google.com/generate_204', 'GET', 10000);
  respondProbe(retryGoogle, {}, 204); await flush();
  assert.equal(recoveringServices.results.google.httpCode, 204);
  clock.now += 10000;
  watchRecovery(false); watchRecovery(true); await flush();
  assert.equal(requests.at(-1), retryGoogle, '恢复后的检测结果沿用正常缓存');
  recoveringServices.suspend();

  const changingServices = new DashboardServiceState();
  const watchServices = (revision, ids = ['google'], network = 'wifi:config-1') =>
    changingServices.observe('/unused', `rev-${revision}`, true, true, ids, { ...stamped(revision), scope: network });
  watchServices(7); await flush();
  const oldGoogle = requests.at(-1);
  watchServices(7, ['google', 'github']); await flush();
  const oldGithub = requests.at(-1);
  watchServices(7); await flush();
  assert.equal(oldGithub.destroyed, true);
  assert.equal(oldGoogle.destroyed, false, '收起抽屉保留仍在首屏的在途行');
  respondProbe(oldGithub); respondProbe(oldGoogle, {}, 204); await flush();
  watchServices(8); await advance(100); watchServices(9);
  assert.equal(changingServices.results.google, undefined);
  await advance(4899); assert.equal(requests.at(-1), oldGithub, '自动组连续变化应聚合，五秒内不重复发包');
  await advance(1); const settledGoogle = requests.at(-1);
  assertCoreRequest(settledGoogle, 'https://www.google.com/generate_204', 'GET', 10000);
  respondProbe(settledGoogle, {}, 204, 9); await flush();
  assert.equal(changingServices.results.google.route, 'rev-9');
  await advance(5000);
  watchServices(10); await advance(299); assert.equal(requests.at(-1), settledGoogle);
  await advance(1); const mixedGoogle = requests.at(-1);
  respondProbe(mixedGoogle, {}, 204, 9); await flush();
  assert.equal(changingServices.failure, 'routeChanged'); assert.equal(changingServices.results.google, undefined);
  watchServices(11); await advance(50);
  const pickedGoogle = changingServices.runSingle('google'); await flush();
  const pickedRequest = requests.at(-1);
  assert.notEqual(pickedRequest, mixedGoogle, '手动检测不等自动节流');
  respondProbe(pickedRequest, {}, 204, 11); await pickedGoogle;
  await advance(5000); assert.equal(requests.at(-1), pickedRequest);
  watchServices(12, ['google'], 'cellular:config-1'); await flush();
  const cellular = requests.at(-1);
  assert.notEqual(cellular, pickedRequest, '物理网络切换不沿用上个网络的冷却');
  respond(cellular, { message: 'probe_dial_failed' }, 503); await flush();
  changingServices.suspend();
  await advance(60000); assert.equal(requests.at(-1), cellular, '离页取消待确认的失败');

  const slowServices = new DashboardServiceState();
  const watchSlow = (ids = ['google', 'github']) => slowServices.observe('/unused', 'slow', true, true, ids);
  watchSlow(); await flush();
  const [transientGoogle, slowGithub] = requests.slice(-2);
  respond(transientGoogle, { message: 'probe_tls_closed' }, 503); await flush();
  await advance(1000); const recoveredGoogle = requests.at(-1);
  respondProbe(recoveredGoogle, {}, 204); await flush();
  assert.equal(slowServices.results.google.httpCode, 204, '瞬断确认不等其他慢服务结束');
  assert.deepEqual(plain(slowServices.busyIds), ['github']);
  respond(slowGithub, {}, 504); await flush();
  const timeoutRetry = requests.at(-1);
  assertCoreRequest(timeoutRetry, 'https://github.com/', 'GET', 10000);
  respond(timeoutRetry, {}, 504); await flush();
  assert.equal(slowServices.results.github.failure, 'timeout');
  for (const delay of [60000, 120000, 300000]) {
    const before = requests.length;
    await advance(delay - 1); assert.equal(requests.length, before);
    await advance(1); assert.equal(requests.length, before + 1, '逐级复查只发给持续失败的服务');
    assertCoreRequest(requests.at(-1), 'https://github.com/', 'GET', 10000);
    assert.ok(slowServices.results.github.failure, '复查时保留最近一次真实失败');
    respond(requests.at(-1), { message: 'probe_tls_closed' }, 503); await flush();
  }
  const afterBackoff = requests.length;
  await advance(600000); assert.equal(requests.length, afterBackoff, '用尽预算不继续轮询');
  slowServices.suspend();

  const retryControls = new DashboardServiceState();
  const watchRetry = (route, ids) => retryControls.observe('/unused', route, true, true, ids);
  watchRetry('first', ['google', 'github']); await flush();
  for (const r of requests.slice(-2)) respond(r, { message: 'probe_tls_closed' }, 503);
  await flush(); await advance(1000);
  for (const r of requests.slice(-2)) respond(r, { message: 'probe_tls_closed' }, 503);
  await flush();
  watchRetry('first', ['google']);
  const beforeAutoRecovery = requests.length;
  await advance(60000); assert.equal(requests.length, beforeAutoRecovery + 1);
  respondProbe(requests.at(-1), {}, 204); await flush();
  assert.equal(retryControls.results.google.httpCode, 204);
  await advance(300000); assert.equal(requests.length, beforeAutoRecovery + 1, '恢复后取消复查，移出首屏的行也不再请求');
  watchRetry('second', ['google']); await flush();
  respond(requests.at(-1), { message: 'probe_tls_closed' }, 503); await flush();
  watchRetry('third', ['google']); await flush();
  const switchedService = requests.at(-1);
  respondProbe(switchedService, {}, 204); await flush();
  await advance(1000); assert.equal(requests.at(-1), switchedService);
  assert.equal(retryControls.results.google.route, 'third');
  watchRetry('fourth', ['google']); await flush();
  respond(requests.at(-1), { message: 'probe_dial_failed' }, 503); await flush();
  const beforeCancel = requests.length; retryControls.cancel();
  await advance(60000); assert.equal(requests.length, beforeCancel);
  assert.deepEqual(plain(retryControls.busyIds), []);

  const fourServices = new DashboardServiceState();
  const fourStart = requests.length;
  fourServices.observe('/unused', 'four', true, true, ['google', 'github', 'youtube', 'claude', 'chatgpt']);
  await flush(); assert.equal(requests.length, fourStart + 4, '四个独立服务并行');
  await fourServices.runSingle('google'); await flush();
  assert.equal(requests.length, fourStart + 4, '自动与单项点击不能重复检测同一服务');
  fourServices.suspend();
  for (const r of requests.slice(fourStart)) respondProbe(r, 'loc=JP\n', 200);
  await flush(); assert.equal(requests.length, fourStart + 4, '切离首页不再启动第五个服务');
  fourServices.cancel();

  const suspendedServices = new DashboardServiceState();
  suspendedServices.observe('/unused', 'suspend-a', true, true, ['google']);
  await flush(); respondProbe(requests.at(-1), {}, 204); await flush();
  assert.equal(suspendedServices.results.google.httpCode, 204);
  suspendedServices.suspend();
  suspendedServices.observe('/unused', 'suspend-a', true, true, ['google', 'github']);
  await flush();
  assert.equal(suspendedServices.results.google.httpCode, 204, '挂起再挂载保留同路由结果');
  const suspendedGithub = requests.at(-1);
  assertCoreRequest(suspendedGithub, 'https://github.com/', 'GET', 10000);
  respondProbe(suspendedGithub, {}, 200); await flush();
  assert.equal(suspendedServices.results.github.httpCode, 200, '挂起不锁死自动检测');
  suspendedServices.suspend();

  const singleClick = new DashboardServiceState();
  singleClick.observe('/unused', 'single-a', true, true, []);
  const singleGoogle = singleClick.runSingle('google');
  await flush();
  const singleGoogleReq = requests.at(-1);
  assert.equal(singleClick.busy, true);
  assert.equal(singleClick.bulkBusy, false, '单项点击不让顶部全部检测按钮进入 loading');
  assert.deepEqual(plain(singleClick.busyIds), ['google']);
  const singleGithub = singleClick.runSingle('github');
  await flush();
  const singleGithubReq = requests.at(-1);
  assert.equal(singleClick.bulkBusy, false);
  assert.deepEqual(plain(singleClick.busyIds), ['google', 'github']);
  respondProbe(singleGoogleReq, {}, 204);
  await singleGoogle;
  assert.deepEqual(plain(singleClick.busyIds), ['github']);
  assert.equal(singleClick.busy, true);
  const bulkRun = singleClick.run(['google', 'github']);
  await flush();
  assert.equal(singleGithubReq.destroyed, true, '触发顶部全量检测会中止未完单项任务');
  respondProbe(singleGithubReq, {}, 200);
  assert.equal(singleClick.bulkBusy, true);
  const bulkReqs = requests.slice(-2);
  respondProbe(bulkReqs[0], {}, 204);
  respondProbe(bulkReqs[1], {}, 200);
  await Promise.all([singleGithub, bulkRun]);
  assert.equal(singleClick.bulkBusy, false);
  assert.equal(singleClick.busy, false);
  assert.deepEqual(plain(singleClick.busyIds), []);

  const exits = load(path.join(ets, 'client/ExitIp.ets'));
  const controller = load(path.join(ets, 'client/Controller.ets'));
  const region = load(path.join(ets, 'components/NodeRegion.ets'));
  const { generalTestUrl } = load(path.join(ets, 'shared/GeneralSettingsModel.ets'));
  const groupInputs = { ...bindings, ...controller, ...runControls, ...region, ...scroll, generalTestUrl,
    traffic, exitIpProbe: new exits.ExitIpProbe(), proxyDelayState: {}, generalSettingsState: { saved: {} },
    getSharedProxyDelay: () => undefined };
  const groupRows = controls('DashboardGroupRow');
  const { DashboardGroups } = controls('DashboardGroups', { ...groupInputs, ...groupRows });
  const { ConnectionBar } = controls('ConnectionBar', groupInputs);
  const { DashboardHero } = controls('DashboardHero', groupInputs);
  for (const [delay, expected] of [[0, 'sys.color.font_tertiary'], [149, 'app.color.success_foreground'],
    [150, 'app.color.warning'], [299, 'app.color.warning'], [300, 'app.color.status_error'], [-2, 'app.color.status_error']]) {
    assert.equal(groupRows.dashboardDelayInk(delay), expected, `代理组延迟分档 ${delay}`);
  }
  const { DashboardLan } = controls('DashboardLan', { ...groupInputs, ...load(path.join(ets, 'client/LanAddress.ets')) });
  for (const Component of [DashboardGroups, ConnectionBar, DashboardHero, DashboardLan]) {
    Component.prototype.getUIContext = () => ui;
  }
  const graph = (name, delay) => ({
    groups: ['auto'], proxies: { auto: { id: 'group' } }, actual: { auto: 'leaf' },
    nodes: { group: { name: 'auto', type: 'Selector' },
      leaf: { name, type: 'Direct', history: [{ delay }], extra: { [generalTestUrl({})]: { history: [{ delay }] } } } }
  });
  async function requestGroup(view, profile) {
    view.profileId = profile;
    if (view instanceof DashboardGroups) view.sync();
    else view.refresh();
    await flush(); respond(requests.at(-1), { mode: 'rule' }); await flush();
    return requests.at(-1);
  }
  const groups = Object.assign(new DashboardGroups(), { visible: true, summaryGroups: ['auto'] });
  const firstGraph = await requestGroup(groups, 'first');
  const boundGroup = groups.visibleItems[0];
  respond(firstGraph, graph('A', 23)); await flush();
  assert.equal(boundGroup.node, 'A');
  const obsoleteGraph = await requestGroup(groups, 'first');
  const nextGraph = await requestGroup(groups, 'second');
  assert.equal(boundGroup.node, '', '切配置时同名行不得暴露旧节点');
  respond(nextGraph, graph('B', 71)); await flush();
  respond(obsoleteGraph, graph('late', 999)); await flush();
  assert.deepEqual([boundGroup.node, boundGroup.delay], ['B', 71], '复用中的代理组行只接收最新配置的响应');
  connection.coreReady = false;
  groups.sync();
  assert.equal(groups.visibleItems[0].node, 'B', '断开后保留最后一次节点读数');
  connection.coreReady = true;
  // 无配置时内核仍会预热就绪，代理组卡与连接栏不得请求 /arkclash/proxies（会返 409），也不得进入失败态或点击闪框。
  let openedEmptyGroup = 0;
  const emptyGroups = Object.assign(new DashboardGroups(), {
    visible: true, interactive: true, profileLoaded: true, profileReady: false, profileId: '', summaryGroups: [],
    onOpenGroup: () => { openedEmptyGroup++; }
  });
  const beforeEmptySync = requests.length;
  emptyGroups.sync();
  await flush();
  assert.equal(requests.length, beforeEmptySync, '无配置时代理组卡不得请求代理快照');
  assert.equal(emptyGroups.loading, false);
  assert.equal(emptyGroups.failed, false);
  assert.equal(emptyGroups.hint(), 'app.string.home_no_profile');
  assert.equal(emptyGroups.showChevron(), false);
  emptyGroups.handleCardClick();
  await flush();
  assert.equal(requests.length, beforeEmptySync, '无配置时点击代理组卡不得重试触发骨架闪框');
  assert.equal(emptyGroups.loading, false);
  assert.equal(emptyGroups.failed, false);
  assert.equal(openedEmptyGroup, 0, '无配置时点击代理组卡不得打开空节点抽屉');
  // 有配置时读取失败后删除最后一个配置，应立即退出失败态回到「未添加配置」。
  emptyGroups.profileReady = true;
  emptyGroups.profileId = 'only';
  const failedGraph = await requestGroup(emptyGroups, 'only');
  respond(failedGraph, { message: 'core_profile_unavailable' }, 409); await flush();
  assert.equal(emptyGroups.failed, true);
  assert.equal(emptyGroups.hint(), 'app.string.dash_groups_failed');
  assert.equal(emptyGroups.showChevron(), true);
  emptyGroups.profileReady = false;
  emptyGroups.profileId = '';
  const beforeClearSync = requests.length;
  emptyGroups.sync();
  await flush();
  assert.equal(requests.length, beforeClearSync);
  assert.equal(emptyGroups.failed, false);
  assert.equal(emptyGroups.loading, false);
  assert.equal(emptyGroups.hint(), 'app.string.home_no_profile');
  assert.equal(emptyGroups.showChevron(), false);

  const emptyBar = Object.assign(new ConnectionBar(), { expanded: true, profileId: '' });
  const beforeEmptyBar = requests.length;
  emptyBar.refresh();
  await flush();
  assert.equal(requests.length, beforeEmptyBar, '无配置时连接栏不得请求主代理组');

  const bar = Object.assign(new ConnectionBar(), { expanded: true });
  respond(await requestGroup(bar, 'second'), graph('B', 71)); await flush();
  const refreshing = await requestGroup(bar, 'second');
  assert.equal(bar.primaryText(), 'B', '在线刷新不清空同配置节点名');
  connection.connected = false;
  connection.forward = 'stopped';
  connection.state = ConnectionState.Disconnected;
  assert.equal(bar.primaryText(), 'app.string.status_disconnected', '核心仍活跃不等于已连接');
  const replacement = await requestGroup(bar, 'third');
  respond(replacement, graph('C', 50)); await flush();
  respond(refreshing, graph('late', 72)); await flush();
  connection.busy = true;
  assert.equal(bar.secondaryText(), 'C', '旧配置的迟到回包不能改写切换中的节点');
  connection.busy = false;

  const hero = Object.assign(new DashboardHero(), { visible: true, appeared: true, profileReady: true });
  connection.coreStarting = true;
  assert.equal(hero.statusText(), 'app.string.dash_core_starting', '内核启动中不能宣称连接已完成');
  assert.equal(hero.badgeLoading(), true);
  connection.coreStarting = false;
  connection.error = 'vpn_authorization_denied';
  connection.backgroundConnectFailureId = 0;
  hero.onBackgroundConnectFailure();
  connection.backgroundConnectFailureId = 1;
  hero.visible = false;
  hero.onBackgroundConnectFailure();
  hero.visible = true;
  hero.appeared = false;
  hero.onBackgroundConnectFailure();
  assert.deepEqual(notices, [], '仅可见首页提示后台连接失败，零代次和离屏事件均静默');
  hero.appeared = true;
  connection.backgroundConnectFailureId = 2;
  hero.onBackgroundConnectFailure();
  assert.deepEqual(notices, ['app.string.dash_vpn_authorization_denied'], '仅可见首页提示后台连接失败');

  const lan = Object.assign(new DashboardLan(), { visible: true });
  const net = (address, ...bearerTypes) => ({ bearerTypes, linkAddresses: [{ address: { family: 1, address } }] });
  const { BEARER_CELLULAR, BEARER_WIFI, BEARER_VPN } = networkKit.NetBearType;
  lan.syncNetwork();
  lan.syncNetwork();
  networks.at(-1).resolve([net('198.18.0.1', BEARER_WIFI, BEARER_VPN),
    net('10.1.0.1', BEARER_CELLULAR), net('192.168.1.2', BEARER_WIFI)]);
  await flush();
  networks.at(-2).resolve([net('192.168.1.3', BEARER_WIFI)]); await flush();
  assert.equal(lan.address(), '192.168.1.2', '迟到的网络快照不能覆盖新内网地址');
  lan.syncNetwork();
  assert.equal(lan.address(), '192.168.1.2', '后台读数刷新不应回到骨架');
  networks.at(-1).reject(new Error('offline')); await flush();
  assert.equal(lan.address(), '192.168.1.2', '暂时读不到网络时保留最后地址');
  lan.syncProxy(); await flush();
  respond(requests.at(-1), { 'mixed-port': 7890 }); await flush();
  respond(requests.at(-1), { 'allow-lan': true }); await flush();
  lan.syncProxy(); await flush(); respond(requests.at(-1), {}, 503); await flush();
  assert.equal(lan.proxyDetail(), '192.168.1.2:7890', '在线代理状态刷新失败不能误报端口关闭');
  const { regionDisplayName } = region;
  const { parseExitSource, canonicalExitAddress, EXIT_SOURCES } = load(path.join(ets, 'client/ExitSources.ets'));
  const { ExitLookup } = load(path.join(ets, 'client/ExitLookup.ets'));
  const traceUrl = 'https://www.cloudflare.com/cdn-cgi/trace';
  const traceBody = (ip, country = 'US') => `fl=unit\r\nip=${ip}\r\nloc=${country}\r\ntls=TLSv1.3\r\n`;
  function respondTrace(request, ip, country = 'US', revision = 7) {
    if (request.streaming) respond(request, traceBody(ip, country));
    else respondProbe(request, traceBody(ip, country), 200, revision);
  }
  const probeUrl = request => JSON.parse(request.options.extraData).url;
  async function fallThrough(target) {
    await flush();
    for (const source of EXIT_SOURCES) {
      const request = requests.at(-1);
      assertCoreRequest(request, source, 'GET', 6000);
      if (source === target) return request;
      respond(request, { message: 'probe_tls_closed' }, 503); await flush();
    }
    assert.fail(`未尝试 ${target}`);
  }
  async function failSources(transport = false) {
    await flush();
    for (const source of EXIT_SOURCES) {
      const request = requests.at(-1);
      assertCoreRequest(request, source, 'GET', 6000);
      if (transport) respond(request, { message: 'probe_tls_closed' }, 503);
      else respondProbe(request, {}, 503);
      await flush();
    }
  }
  const sourceIp = '203.0.113.151';
  const sourceJson = (url, fields) => parseExitSource(url, JSON.stringify({ ip: sourceIp, ...fields }));
  assert.equal(parseExitSource(traceUrl, traceBody('2001:db8::1', 'jp')).countryCode, 'JP');
  for (const invalid of ['', ':::', '999.1.2.3', '0.0.0.0', '0.1.2.3', '127.0.0.1', '172.16.0.1',
    '192.168.1.9', '10.0.0.1', '100.64.0.1', '100.127.255.254', '169.254.2.7', '198.18.8.2', '224.1.2.3',
    '::', '::1', 'fe80::abcd', 'fd00::1', 'ff02::2', '::ffff:127.0.0.1', '::ffff:c0a8:101',
    '2001:db8::1%eth0', '2001:db8:0:0:0:0:0::1', '1.2.3.4:443', '1.2.3.4 ', '4.5.6.7<script>']) {
    assert.equal(canonicalExitAddress(invalid), '', invalid);
    assert.equal(parseExitSource(traceUrl, traceBody(invalid)), undefined, invalid);
    assert.equal(sourceJson('https://api.ip.sb/geoip', { ip: invalid }), undefined, invalid);
  }
  assert.equal(canonicalExitAddress('::ffff:203.0.113.1'), canonicalExitAddress('0:0:0:0:0:FFFF:cb00:7101'));
  assert.equal(parseExitSource(traceUrl, `ip=${sourceIp}\n`), undefined);
  assert.equal(parseExitSource(traceUrl, JSON.stringify({ ip: sourceIp })), undefined);
  assert.equal(parseExitSource(traceUrl, '<html>\n' + traceBody(sourceIp)), undefined);
  assert.equal(sourceJson('https://api.country.is', { country: 'tw' }).countryCode, 'TW');
  const geo = sourceJson('https://get.geojs.io/v1/ip/geo.json',
    { country: 'United States', country_code: 'us', organization: 'Example', asn: 123 });
  assert.deepEqual(plain(geo), { ip: sourceIp, country: 'United States', countryCode: 'US', asn: 'AS123', org: 'Example' });
  const ipquery = sourceJson('https://api.ipquery.io/?format=json',
    { location: { country: 'Japan', country_code: 'jp' }, isp: { org: 'Example Network', asn: 'AS123', isp: 'Example' } });
  assert.deepEqual(plain(ipquery), { ip: sourceIp, country: 'Japan', countryCode: 'JP', org: 'Example Network', asn: 'AS123' });
  assert.equal(sourceJson('https://ipwho.is/', { success: false }), undefined);
  assert.equal(sourceJson('https://api.ip.sb/geoip', { asn: 'AS1 anything', cc: {}, country_code: 42 }).asn, '');
  const firstRace = new ExitLookup();
  const raceStart = requests.length;
  const race = firstRace.run('/unused', true);
  await flush(); const lagging = requests.at(-1);
  assertCoreRequest(lagging, traceUrl, 'GET', 6000);
  assert.match(JSON.parse(lagging.options.extraData).headers['User-Agent'], /Mozilla/);
  assert.equal(JSON.parse(lagging.options.extraData).headers.Authorization, undefined);
  await advance(799); assert.equal(requests.length, raceStart + 1);
  await advance(1); assertCoreRequest(requests.at(-1), 'https://api.ip.sb/geoip', 'GET', 5200);
  respondProbe(requests.at(-1), { ip: '10.1.2.3' }); await flush();
  assertCoreRequest(requests.at(-1), 'https://ipinfo.io/json', 'GET', 5200);
  await advance(800);
  const winning = requests.at(-2); const cancelled = requests.at(-1);
  assertCoreRequest(cancelled, 'https://ipwho.is/', 'GET', 4400);
  respondProbe(winning, { ip: sourceIp, country: 'JP' });
  const answer = await race;
  assert.equal(answer.identity.ip, sourceIp); assert.equal(answer.source, 'https://ipinfo.io/json');
  assert.ok(lagging.destroyed && cancelled.destroyed);
  respondTrace(lagging, '192.0.2.7'); respondProbe(cancelled, { ip: '192.0.2.8' });
  await advance(6000); assert.equal(requests.length, raceStart + 4, '已获胜的竞速没有尾部请求');
  assert.equal(answer.identity.ip, sourceIp); assert.deepEqual(plain(firstRace.failures), []);

  const deadline = new ExitLookup();
  const deadlineStart = requests.length;
  const expired = deadline.run('/unused', true);
  await flush(); await advance(5999);
  const unresponsive = requests.slice(deadlineStart);
  assert.equal(unresponsive.length, 4); assert.ok(unresponsive.every(r => !r.destroyed));
  const inQueue = new ExitLookup();
  const queued = inQueue.run('/unused', true);
  await advance(1); assert.equal(await expired, undefined, '总预算六秒，不按来源累加超时');
  assert.ok(unresponsive.every(r => r.destroyed));
  assert.deepEqual(plain(deadline.failures).map(item => item.reason), Array(4).fill('timeout'));
  await advance(5999); assert.equal(await queued, undefined);
  assert.equal(requests.length, deadlineStart + 4, '排队也计入总预算');
  for (const r of unresponsive) respondTrace(r, sourceIp);
  await flush(); assert.equal(requests.length, deadlineStart + 4, '超时的排队任务不会复活');
  const stopRace = new ExitLookup();
  const stopped = assert.rejects(stopRace.run('/unused', true), error => error.reason === 'cancelled');
  await flush(); await advance(800);
  const cancelledRequests = requests.slice(-2);
  stopRace.cancel(); await stopped;
  for (const r of cancelledRequests) { assert.ok(r.destroyed); respondTrace(r, sourceIp); }
  await flush();
  for (const [status, reason] of [[409, 'routeChanged'], [429, 'capacity'], [403, 'controller']]) {
    const refused = new ExitLookup();
    const refusal = assert.rejects(refused.run('/unused', true), error => error.reason === reason);
    await flush(); const rejected = requests.at(-1);
    respond(rejected, {}, status); await refusal; await advance(800);
    assert.equal(requests.at(-1), rejected, '控制面错误不能降级到其他来源或直连');
  }
  const { parseExitIpQuality, exitIpQualityUrl } = load(path.join(ets, 'client/ExitIpQuality.ets'));
  assert.equal(exitIpQualityUrl('ident.me', '198.51.100.2'), 'https://4.ident.me/json');
  assert.equal(exitIpQualityUrl('ident.me', '2001:db8::1'), 'https://6.ident.me/json', '质量探测必须匹配出口地址族');
  assert.equal(exitIpQualityUrl('ipquery.io', '198.51.100.2'), 'https://api.ipquery.io/198.51.100.2');
  const ipQuality = (body, ip = '198.51.100.2') => parseExitIpQuality(JSON.stringify(body), ip, 'test');
  assert.equal(ipQuality({ ip: '198.51.100.3', type: 'isp' }), undefined, '拒绝拼接不同地址的质量');
  for (const type of ['CELLULAR', 'Cellular', 'mObIlE']) {
    for (const body of [{ type }, { company: { type } }, { asn: { type } }]) {
      assert.equal(ipQuality({ ip: '198.51.100.2', ...body })?.type, 'mobile', '运营商类型应忽略大小写与字段层级');
    }
  }
  for (const [flag, expected] of [['is_tor', 'risky'], ['is_abuser', 'risky'], ['is_proxy', 'good'], ['is_vpn', 'good']]) {
    assert.equal(ipQuality({ ip: '198.51.100.2', type: 'isp', risk: { [flag]: true } }).level, expected,
      `质量源风险标志独立判读 ${flag}`);
  }
  assert.equal(ipQuality({ ip: '198.51.100.2', is_proxy: false }), undefined);
  assert.equal(parseExitIpQuality('{', '198.51.100.2', 'test'), undefined);
  assert.equal(ipQuality({ ip: '198.51.100.2', type: 'isp', is_vpn: true }).level, 'good');
  assert.equal(ipQuality({ ip: '198.51.100.2', company: { type: 'hosting' } }).level, 'normal');
  assert.equal(ipQuality({ ip: '198.51.100.2', is_mobile: true }).type, 'mobile');
  assert.equal(ipQuality({ ip: '198.51.100.2', type: 'government' }).type, 'business');
  assert.equal(ipQuality({ ip: '198.51.100.2', type: 'Residential' }).type, 'residential');
  assert.equal(ipQuality({ ip: '198.51.100.2', type: 'mobile' }).type, 'mobile');
  assert.equal(ipQuality({ ip: '198.51.100.2', risk: { is_datacenter: false, is_mobile: false } }).type, 'residential');
  assert.equal(ipQuality({ ip: '198.51.100.2', risk: { is_datacenter: true, is_mobile: false } }).type, 'hosting');
  assert.equal(ipQuality({ ip: '198.51.100.2', type: 'isp', privacy: { is_abuser: true } }).level, 'risky');
  assert.equal(ipQuality({ ip: '2001:0db8:0:0:0:0:0:1', type: 'isp' }, '2001:db8::1').type, 'residential');
  assert.equal(ipQuality({ ip: '2001:db8::2', type: 'isp' }, '2001:db8::1'), undefined);
  assert.equal(ipQuality({ ip: 'bad::ip', type: 'isp' }, 'bogus::ip'), undefined);
  assert.equal(ipQuality({ ip: '198.51.100.2', company: { type: {} }, risk: null }), undefined);
  const provider = ipQuality({ ip: '198.51.100.2', company: { type: 'isp' }, asn: { asn: 123, name: 'Example' } });
  assert.equal(provider.asn, 'AS123'); assert.equal(provider.org, 'Example');
  // 离页取消了进行中的探测，同一路由回来要立即重测，不能停在加载骨架等满 60 秒。
  const leaving = new exits.ExitIpProbe(); leaving.observe('/unused', 'leave-a', true, true);
  await flush(); const leftRequest = requests.at(-1);
  leaving.observe('/unused', 'leave-a', true, false); await flush();
  assert.equal(leftRequest.destroyed, true); assert.equal(leaving.busy, false);
  // 取消的请求结束后才释放探测名额。
  respondProbe(leftRequest, {}, 500); await flush();
  leaving.observe('/unused', 'leave-a', true, true); await flush();
  assert.notEqual(requests.at(-1), leftRequest, '回到页面应重新探测'); assert.equal(leaving.busy, true);
  respondTrace(requests.at(-1), '192.0.2.9'); await flush();
  assert.equal(leaving.result.ip, '192.0.2.9');
  const leavingQuality = requests.at(-1);
  leaving.cancel(); respondProbe(leavingQuality, {}, 500); await flush();

  const recovery = new exits.ExitIpProbe();
  const { DashboardExit } = controls('DashboardExit', { ...bindings, ...region, exitCardLoading, exitCardQualityLoading,
    exitFailureLabel, exitQualityFailureLabel, Scroller: class {}, exitIpProbe: recovery });
  const exitCard = Object.assign(new DashboardExit(), { visible: true });
  exitCard.aboutToAppear();
  exitCard.openDetails();
  assert.equal(exitCard.loadingExit(), true);
  const observeRecovery = (active) => recovery.observe('/unused', 'recovery', true, active);
  observeRecovery(true); await flush();
  respond(requests.at(-1), { message: 'probe_tls_closed' }, 503); await flush();
  const secondary = requests.at(-1);
  assertCoreRequest(secondary, 'https://api.ip.sb/geoip', 'GET', 6000);
  respond(secondary, { message: 'probe_timeout' }, 504); await flush();
  for (const status of [503, 502, 403, 404, 500]) {
    respondProbe(requests.at(-1), {}, status); await flush();
  }
  const lastLookup = requests.at(-1);
  respondProbe(lastLookup, { ip: 'invalid' }); await flush();
  assert.equal(recovery.current, undefined); assert.equal(recovery.failed, true);
  fresh.hideIp = true;
  assert.equal(exitCard.address(), 'app.string.dash_exit_sources_failed', '隐藏地址不应挡住出口查询错误');
  assert.equal(exitCard.origin(), 'app.string.dash_exit_retry_hint');
  assert.deepEqual(plain(recovery.lookupFailures), [
    { source: 'www.cloudflare.com', reason: 'tlsClosed', httpCode: 0 },
    { source: 'api.ip.sb', reason: 'timeout', httpCode: 0 },
    { source: 'ipinfo.io', reason: 'http', httpCode: 503 },
    { source: 'ipwho.is', reason: 'http', httpCode: 502 },
    { source: 'get.geojs.io', reason: 'http', httpCode: 403 },
    { source: 'api.country.is', reason: 'http', httpCode: 404 },
    { source: 'api.ipquery.io', reason: 'http', httpCode: 500 },
    { source: 'ident.me', reason: 'invalidResponse', httpCode: 200 }
  ]);
  observeRecovery(true); await flush();
  assert.equal(requests.at(-1), lastLookup, '页面未离开时不能循环重试');
  observeRecovery(false); observeRecovery(true); await flush();
  assertCoreRequest(requests.at(-1), traceUrl, 'GET', 6000);
  respondProbe(requests.at(-1), { ip: ['203.0.113.8'] }); await flush();
  assertCoreRequest(requests.at(-1), 'https://api.ip.sb/geoip', 'GET', 6000);
  respondProbe(requests.at(-1), { ip: '203.0.113.8', country_code: null, organization: 7 }); await flush();
  assert.equal(recovery.current.ip, '203.0.113.8'); assert.equal(recovery.current.org, '');
  assert.equal(recovery.failed, false); assert.deepEqual(plain(recovery.lookupFailures), []);
  const qualityCapacity = requests.at(-1);
  respond(qualityCapacity, { message: 'probe_capacity' }, 429); await flush();
  assert.equal(requests.at(-1), qualityCapacity, '控制面繁忙时不用其他质量源挤占名额');
  assert.equal(recovery.qualityFailed, true, '质量查询失败不能冒充地址未知'); assert.equal(recovery.failed, false);
  observeRecovery(false); observeRecovery(true); await flush();
  assert.equal(recovery.current.ip, '203.0.113.8'); assert.equal(requests.at(-1), qualityCapacity);
  const throttled = recovery.refresh(); await flush();
  assert.equal(recovery.current, undefined, '重查时不能把历史值当成当前出口');
  respondProbe(requests.at(-1), {}, 429); await flush();
  respondProbe(requests.at(-1), 'not json'); await flush();
  for (let i = 0; i < 5; i++) { respondProbe(requests.at(-1), {}, 502); await flush(); }
  const invalidSource = requests.at(-1); respondProbe(invalidSource, { success: false }); await throttled;
  assert.equal(recovery.result.ip, '203.0.113.8'); assert.equal(recovery.current, undefined);
  assert.deepEqual(plain(recovery.lookupFailures), [
    { source: 'www.cloudflare.com', reason: 'http', httpCode: 429 },
    { source: 'api.ip.sb', reason: 'invalidResponse', httpCode: 200 },
    ...['ipinfo.io', 'ipwho.is', 'get.geojs.io', 'api.country.is', 'api.ipquery.io'].map(source =>
      ({ source, reason: 'http', httpCode: 502 })),
    { source: 'ident.me', reason: 'invalidResponse', httpCode: 200 }
  ]);
  observeRecovery(false); observeRecovery(true); await flush();
  assert.equal(requests.at(-1), invalidSource, '查询源限频后回到页面仍尊重刷新间隔');
  const manuallyRecovered = recovery.refresh(); await flush();
  respondTrace(requests.at(-1), '203.0.113.9'); await flush();
  respondProbe(requests.at(-1), { ip: '203.0.113.9', type: 'isp' }); await manuallyRecovered;
  assert.equal(recovery.current.ip, '203.0.113.9'); assert.equal(recovery.quality.type, 'residential');
  assert.equal(exitCard.address(), '*****');
  fresh.hideIp = false;
  assert.equal(exitCard.address(), '203.0.113.9');
  exitCard.aboutToDisappear();
  assert.equal(recovery.failed, false); assert.equal(recovery.qualityFailed, false);
  assert.deepEqual(plain(recovery.lookupFailures), []);
  observeRecovery(false);

  const exit = new exits.ExitIpProbe(); exit.observe('/unused', 'route-a', true, true);
  await flush(); const oldExitRequest = requests.at(-1);
  exit.observe('/unused', 'route-b', true, true);
  respondTrace(oldExitRequest, '192.0.2.1');
  const newExitRequest = await fallThrough('https://ipwho.is/');
  respondProbe(newExitRequest, { ip: '198.51.100.2', country_code: 'us', country: 'United States',
    connection: { asn: 64512, org: 'AS123 Example' } });
  await flush(); assert.equal(oldExitRequest.destroyed, true);
  assert.equal(exit.result.countryCode, 'US');
  assert.equal(regionDisplayName(exit.result.countryCode, exit.result.country), '美国');
  assert.equal(exit.result.org, 'AS123 Example'); assert.equal(exit.result.asn, 'AS64512');
  assert.equal(exit.result.route, 'route-b'); assert.equal(exit.result.ip, '198.51.100.2');
  assert.equal(exit.result.source, 'https://ipwho.is/'); assert.equal(exit.result.bootId, 'host-boot');
  assert.equal(exit.qualityBusy, true); assert.equal(exit.quality, undefined);
  assertCoreRequest(requests.at(-1), 'https://api.ipquery.io/198.51.100.2', 'GET');
  respondProbe(requests.at(-1), { ip: '198.51.100.2', type: 'isp' }); await flush();
  assert.equal(exit.quality.type, 'residential'); assert.equal(exit.quality.level, 'good');
  assert.equal(exit.qualityBusy, false); assert.equal(exit.busy, false);
  // 已连接态下路由 revision 连续递增（如后台自动组测速完成）：保留已显示的 IP 与质量并标为 stale，不回退骨架屏。
  exit.observe('/unused', 'route-c', true, true); await flush();
  assert.equal(exit.result?.ip, '198.51.100.2', '在线换路应保留最后出口供历史展示');
  assert.equal(exit.quality.level, 'good');
  assert.equal(exit.stale, true); assert.equal(exit.busy, true);
  connection.connected = true;
  connection.state = ConnectionState.Connected;
  hero.probe = exit;
  assert.equal(hero.badgeLoading(), true, '换路期间不得展示历史出口的地区');
  respond(requests.at(-1), { message: 'route changed' }, 409); await flush();
  assert.equal(exit.failure, 'routeChanged'); assert.equal(exit.result.ip, '198.51.100.2');
  assert.equal(exit.current, undefined);
  assert.equal(exit.quality.level, 'good'); assert.equal(exit.stale, true);
  exit.observe('/unused', 'route-d', true, true); await flush();
  assert.equal(exit.result.ip, '198.51.100.2'); assert.equal(exit.quality.level, 'good');
  respondTrace(requests.at(-1), '198.51.100.2', 'US', 8); await flush();
  assert.equal(exit.current.org, 'AS123 Example', '同地址已知的运营商不因 trace 缺字段丢失');
  assert.equal(exit.stale, false); assert.equal(exit.quality.level, 'good'); assert.equal(exit.busy, false);
  // 真实换到新出口 IP 时替换为新 IP 并重查质量，同 boot 下的后续 revision 不丢弃匹配 result.ip 的质量结果。
  exit.observe('/unused', 'route-e', true, true); await flush();
  assert.equal(exit.result.ip, '198.51.100.2'); assert.equal(exit.stale, true);
  respondTrace(requests.at(-1), '198.51.100.8', 'JP', 9); await flush();
  assert.equal(exit.current.org, '', '地址变化不能带入上一个运营商');
  assert.equal(exit.result.ip, '198.51.100.8'); assert.equal(exit.quality, undefined); assert.equal(exit.qualityBusy, true);
  respondProbe(requests.at(-1), { ip: '198.51.100.8', type: 'business' }, 200, 10); await flush();
  assert.equal(exit.quality.ip, '198.51.100.8'); assert.equal(exit.quality.type, 'business'); assert.equal(exit.busy, false);
  // 手动刷新继续保持严格 409 失效语义；先切回原测试 IP 供后续断言复用。
  exit.observe('/unused', 'route-b', true, true); await flush();
  respondTrace(requests.at(-1), '198.51.100.2', 'US', 11); await flush();
  const retry = exit.refresh(); await failSources(); await retry;
  assert.equal(exit.failed, true); assert.equal(exit.stale, true); assert.equal(exit.result.ip, '198.51.100.2');
  assert.equal(exit.current, undefined);
  const fallbackIdent = exit.refresh();
  await fallThrough('https://ident.me/json');
  respondProbe(requests.at(-1), { ip: '198.51.100.20', country: 'Taiwan', cc: 'tw', aso: 'Kirino LLC', asn: 41378 }, 200, 11);
  await flush(); respondProbe(requests.at(-1), { ip: '198.51.100.20', type: 'hosting' }, 200, 11); await fallbackIdent;
  assert.equal(exit.failed, false); assert.equal(exit.current.ip, '198.51.100.20');
  assert.deepEqual(plain(exit.lookupFailures), []);
  assert.equal(exit.result.countryCode, 'TW'); assert.equal(exit.result.org, 'Kirino LLC'); assert.equal(exit.result.asn, 'AS41378');
  const identCountry = regionDisplayName(exit.result.countryCode, exit.result.country);
  async function fallbackIpinfo(country, org) {
    const refresh = exit.refresh();
    await fallThrough('https://ipinfo.io/json');
    const ip = '198.51.100.21';
    respondProbe(requests.at(-1), { ip, country, org }, 200, 11);
    await flush(); respondProbe(requests.at(-1), { ip, type: 'isp' }, 200, 11); await refresh;
    assert.equal(exit.failed, false); assert.equal(exit.result.ip, ip);
    return exit.result;
  }
  const ipinfo = await fallbackIpinfo('tw', 'AS3462 Data Communication Business Group');
  assert.equal(ipinfo.countryCode, 'TW');
  assert.equal(regionDisplayName(ipinfo.countryCode, ipinfo.country), identCountry);
  assert.equal(ipinfo.org, 'Data Communication Business Group', '备用源机构名应去掉独立的 ASN 前缀');
  assert.equal(ipinfo.asn, 'AS3462');
  const withoutPrefix = await fallbackIpinfo('Japan', 'AS123-NET');
  assert.equal(withoutPrefix.org, 'AS123-NET'); assert.equal(withoutPrefix.asn, '');
  assert.equal(withoutPrefix.countryCode, '');
  assert.equal(regionDisplayName(withoutPrefix.countryCode, withoutPrefix.country), 'Japan');
  const obsoleteExit = exit.refresh(); await flush(); respond(requests.at(-1), { message: 'route changed' }, 409);
  await obsoleteExit; assert.equal(exit.failure, 'routeChanged'); assert.equal(exit.result, undefined);
  exit.observe('/unused', 'direct', false, true); await flush(); const directExitRequest = requests.at(-1);
  assert.equal(directExitRequest.url, traceUrl);
  assert.equal(directExitRequest.options.header.Authorization, undefined); assert.equal(directExitRequest.options.usingProxy, false);
  respondTrace(directExitRequest, '203.0.113.9'); await flush();
  assert.equal(exit.result.ip, '203.0.113.9'); assert.equal(exit.result.routed, false);
  const directQualityRequest = requests.at(-1);
  assert.equal(directQualityRequest.options.header.Authorization, undefined);
  respond(directQualityRequest, { ip: '203.0.113.9', type: 'hosting' }); await flush();
  assert.equal(exit.quality.level, 'normal');
  exit.observe('/unused', 'direct-again', false, true); await flush();
  const cachedGeoRequest = requests.at(-1); respondTrace(cachedGeoRequest, '203.0.113.9'); await flush();
  assert.equal(exit.quality.level, 'normal'); assert.equal(exit.busy, false);
  assert.equal(requests.at(-1), cachedGeoRequest);
  const refreshQuality = exit.refresh(); await flush();
  respondTrace(requests.at(-1), '203.0.113.9'); await flush();
  respond(requests.at(-1), { ip: '203.0.113.9', type: 'hosting', is_tor: true }); await refreshQuality;
  assert.equal(exit.quality.level, 'risky');
  exit.observe('/unused', 'next-route', false, true); await flush();
  respondTrace(requests.at(-1), '203.0.113.10'); await flush();
  const obsoleteQualityRequest = requests.at(-1);
  exit.observe('/unused', 'last-route', false, true); await flush();
  assert.equal(obsoleteQualityRequest.destroyed, true);
  respondTrace(requests.at(-1), '203.0.113.11'); await flush();
  const lastQualityRequest = requests.at(-1);
  respond(obsoleteQualityRequest, { ip: '203.0.113.10', type: 'isp' }); await flush();
  assert.equal(exit.quality, undefined);
  respond(lastQualityRequest, { ip: '203.0.113.11' }); await flush();
  assert.equal(requests.at(-1).url, 'https://iplocate.io/api/lookup/203.0.113.11');
  respond(requests.at(-1), { ip: '203.0.113.11', company: { type: 'business' } }); await flush();
  assert.equal(exit.quality.ip, '203.0.113.11'); assert.equal(exit.quality.type, 'business');
  const cancelledQuality = exit.refresh(); await flush();
  respondTrace(requests.at(-1), '203.0.113.11'); await flush();
  const hiddenQualityRequest = requests.at(-1); exit.observe('/unused', 'last-route', false, false);
  respond(hiddenQualityRequest, { ip: '203.0.113.11', type: 'hosting' }); await cancelledQuality;
  assert.equal(hiddenQualityRequest.destroyed, true); assert.equal(exit.quality, undefined);
  // 质量源返回 429 后进入冷却，下一次自动探测直接跳过该源改用后备源。
  exit.observe('/unused', 'cooldown-a', false, true); await flush();
  respondTrace(requests.at(-1), '203.0.113.20'); await flush();
  assert.equal(requests.at(-1).url, 'https://api.ipquery.io/203.0.113.20');
  respond(requests.at(-1), {}, 429); await flush();
  assert.equal(requests.at(-1).url, 'https://iplocate.io/api/lookup/203.0.113.20');
  respond(requests.at(-1), { ip: '203.0.113.20', company: { type: 'isp' } }); await flush();
  assert.equal(exit.quality.type, 'residential');
  exit.observe('/unused', 'cooldown-b', false, true); await flush();
  respondTrace(requests.at(-1), '203.0.113.21'); await flush();
  assert.equal(requests.at(-1).url, 'https://iplocate.io/api/lookup/203.0.113.21', '自动质量刷新应跳过被限频的源');
  respond(requests.at(-1), { ip: '203.0.113.21', company: { type: 'isp' } }); await flush();
  const forceLimited = exit.refresh(); await flush();
  respondTrace(requests.at(-1), '203.0.113.21'); await flush();
  assert.equal(requests.at(-1).url, 'https://api.ipquery.io/203.0.113.21', '手动刷新可以重试限频源');
  respond(requests.at(-1), { ip: '203.0.113.21', type: 'mobile' }); await forceLimited;
  exit.observe('/unused', 'cooldown-c', false, true); await flush();
  respondTrace(requests.at(-1), '203.0.113.22'); await flush();
  assert.equal(requests.at(-1).url, 'https://api.ipquery.io/203.0.113.22', '手动恢复成功应解除此源冷却');
  respond(requests.at(-1), { ip: '203.0.113.22', type: 'isp' }); await flush();
  exit.cancel();

  const confirmingExit = new exits.ExitIpProbe();
  confirmingExit.observe('/unused', 'confirm', true, true);
  await failSources(true);
  const pendingConfirm = requests.length;
  assert.ok(confirmingExit.busy && !confirmingExit.failed);
  await advance(999); assert.equal(requests.length, pendingConfirm);
  await advance(1); assertCoreRequest(requests.at(-1), traceUrl, 'GET', 6000);
  respondTrace(requests.at(-1), sourceIp, 'JP'); await flush();
  respondProbe(requests.at(-1), { ip: sourceIp, type: 'business', isp: { org: 'Example Network', asn: 'AS22' } });
  await flush();
  assert.equal(confirmingExit.current.ip, sourceIp);
  assert.equal(confirmingExit.current.org, 'Example Network'); assert.equal(confirmingExit.current.asn, 'AS22');
  assert.deepEqual(plain(confirmingExit.lookupFailures), []);
  const cancelConfirm = confirmingExit.refresh();
  await failSources(true);
  const beforeCancelConfirm = requests.length;
  confirmingExit.cancel(); await cancelConfirm; await advance(1000);
  assert.equal(requests.length, beforeCancelConfirm, '离页立即结束等待确认的刷新');
  confirmingExit.observe('/unused', 'again', true, true);
  await failSources(true); await advance(1000); await failSources(true);
  assert.equal(confirmingExit.failure, 'tlsClosed');
  const exhausted = requests.length; await advance(60000); assert.equal(requests.length, exhausted);
  confirmingExit.cancel();

  const pausedExit = new exits.ExitIpProbe();
  const watchPausedExit = visible => pausedExit.observe('/unused', 'paused-exit', true, visible);
  async function interruptLookups() {
    await flush();
    for (const [index, url] of EXIT_SOURCES.entries()) {
      const lookup = requests.at(-1);
      assertCoreRequest(lookup, url, 'GET', 6000);
      const message = ['probe_proxy_eof', 'probe_proxy_closed'][index] ?? 'probe_cooldown';
      respond(lookup, { message }, 503);
      await flush();
    }
  }
  watchPausedExit(true);
  await interruptLookups();
  const interruptedAt = requests.length;
  assert.equal(pausedExit.busy, false);
  assert.equal(exitFailureLabel(pausedExit), 'app.string.dash_probe_cooldown');
  assert.equal(exitSourceError(pausedExit.lookupFailures[0]), 'app.string.dash_probe_proxy_eof');
  assert.equal(exitSourceError(pausedExit.lookupFailures[1]), 'app.string.dash_probe_proxy_closed');
  await advance(1000);
  watchPausedExit(false); watchPausedExit(true);
  await advance(9999);
  assert.equal(requests.length, interruptedAt, '出口断流不能按普通 TLS 断开立即重试');
  await advance(1);
  await interruptLookups();
  const afterExitRetry = requests.length;
  await advance(600000); assert.equal(requests.length, afterExitRetry, '出口冷却恢复没有后台轮询');
  const manualCheck = pausedExit.refresh();
  await interruptLookups(); await manualCheck;
  watchPausedExit(false);
  const afterLeaving = requests.length;
  await advance(11000); assert.equal(requests.length, afterLeaving);
  watchPausedExit(true); await flush();
  respond(requests.at(-1), { message: 'probe_cooldown' }, 503); await flush();
  respondProbe(requests.at(-1), { ip: sourceIp }); await flush();
  assert.equal(pausedExit.current.ip, sourceIp, '不同来源可能走其他节点，不能对全部出口来源熔断');
  for (let i = 0; i < 4; i++) {
    respond(requests.at(-1), { message: 'probe_cooldown' }, 503); await flush();
  }
  assert.equal(exitQualityFailureLabel(pausedExit), 'app.string.dash_probe_cooldown');
  assert.equal(pausedExit.failed, false);
  assert.equal(exitCardLoading(pausedExit), false);
  assert.equal(exitCardQualityLoading(pausedExit), false);
  assert.equal(exitDetailsLoading(pausedExit), false);
  assert.equal(exitDetailsQualityLoading(pausedExit), false);
  pausedExit.cancel();

  const routeExit = new exits.ExitIpProbe();
  // 首次尚未发起探测时，首页出口卡与详情抽屉均应显示骨架占位，不先露「正在获取」或「类型未知」。
  assert.equal(exitCardLoading(routeExit), true);
  assert.equal(exitCardQualityLoading(routeExit), true);
  assert.equal(exitDetailsLoading(routeExit), true);
  assert.equal(exitDetailsQualityLoading(routeExit), true);
  const setExitRoute = (revision, id = 'instance-a', scope = 'wifi:config-1') => {
    const key = `revision-${revision}`;
    routeExit.observe('/unused', key, true, true, { ...stamped(revision), scope });
    routeExit.updatePicks(key, new Map([
      ['Route', { name: 'Auto', id: 'group-id' }], ['Auto', { name: 'Shared', id }],
      ['Unrelated', { name: 'Other', id: `instance-${revision}` }]
    ]));
  };
  function replyRule(r, revision, chain = ['Route', 'Auto', 'Shared']) {
    assert.equal(new URL(r.url).pathname, '/arkclash/rule-test');
    assert.deepEqual(JSON.parse(r.options.extraData), { target: 'www.cloudflare.com', resolveDns: false });
    assert.equal(r.options.usingProxy, false); assert.equal(r.options.maxRedirects, 0);
    respond(r, { host: 'www.cloudflare.com', adapter: chain[0], port: 443, chain,
      bootId: 'host-boot', revision, blocked: false });
  }
  async function answerExit(revision, ip, chain) {
    const index = requests.length;
    const request = requests.at(-1);
    assertCoreRequest(request, traceUrl, 'GET', 6000);
    respondTrace(request, ip, 'JP', revision); await flush();
    const follows = requests.slice(index);
    replyRule(follows.find(r => r.url.endsWith('/rule-test')), revision, chain);
    const qualityRequest = follows.find(r => r.url.endsWith('/probe'));
    if (qualityRequest) {
      assertCoreRequest(qualityRequest, `https://api.ipquery.io/${ip}`, 'GET');
      respondProbe(qualityRequest, { ip, type: 'business', isp: { asn: 'AS12', org: 'Network' } }, 200, revision);
    }
    await flush();
  }
  setExitRoute(15); await flush();
  assert.equal(exitCardLoading(routeExit), true);
  assert.equal(exitCardQualityLoading(routeExit), true);
  const firstExitIndex = requests.length;
  respondTrace(requests.at(-1), '192.0.2.15', 'JP', 15); await flush();
  // IP 已返回但质量仍在拉取时：IP 与国家显示真实内容，类型质量仍保持骨架。
  assert.equal(exitCardLoading(routeExit), false);
  assert.equal(exitCardQualityLoading(routeExit), true);
  assert.equal(exitDetailsLoading(routeExit), false);
  assert.equal(exitDetailsQualityLoading(routeExit), true);
  const firstFollows = requests.slice(firstExitIndex);
  replyRule(firstFollows.find(r => r.url.endsWith('/rule-test')), 15);
  const firstQualityRequest = firstFollows.find(r => r.url.endsWith('/probe'));
  assertCoreRequest(firstQualityRequest, 'https://api.ipquery.io/192.0.2.15', 'GET');
  respondProbe(firstQualityRequest, { ip: '192.0.2.15', type: 'business', isp: { asn: 'AS12', org: 'Network' } }, 200, 15);
  await flush();
  assert.equal(exitCardLoading(routeExit), false);
  assert.equal(exitCardQualityLoading(routeExit), false);
  assert.equal(exitDetailsLoading(routeExit), false);
  assert.equal(exitDetailsQualityLoading(routeExit), false);
  const originalMeasurement = routeExit.current.checkedAt;
  const initialQuality = routeExit.quality;
  const beforeAutomaticChange = requests.length;
  setExitRoute(16);
  // 切换路由进入 stale 防抖期时，首页出口卡 IP、国家与类型质量须统一回骨架，不退回文字占位；详情保留「上次出口」。
  assert.equal(routeExit.stale, true);
  assert.equal(routeExit.busy, false);
  assert.equal(exitCardLoading(routeExit), true);
  assert.equal(exitCardQualityLoading(routeExit), true);
  assert.equal(exitDetailsLoading(routeExit), false);
  await advance(100); setExitRoute(17);
  assert.equal(routeExit.current, undefined, '未验证新路由前旧地址不能用于复制');
  await advance(299); assert.equal(requests.length, beforeAutomaticChange);
  await advance(1); replyRule(requests.at(-1), 17); await flush();
  assert.equal(requests.length, beforeAutomaticChange + 1, '只在本机确认路由，没有重复的外部请求');
  assert.equal(routeExit.current.ip, '192.0.2.15'); assert.equal(routeExit.current.revision, 17);
  assert.equal(routeExit.current.checkedAt, originalMeasurement, '复用不能伪造新检测时间');
  assert.equal(routeExit.quality, initialQuality);
  routeExit.showDetails(true); await flush();
  const crossRevisionSource = requests.at(-1);
  assertCoreRequest(crossRevisionSource, traceUrl, 'GET', 6000);
  respondTrace(crossRevisionSource, routeExit.current.ip, 'JP', 17); await flush();
  assertIpv6Request(requests.at(-1), 17);
  respond(requests.at(-1), { status: 'available', bootId: 'host-boot', revision: 17 }); await flush();
  assert.equal(routeExit.ipv6, 'available', '跨代复用 IP 仍须以新代的同源实测为准');
  assert.equal(routeExit.current.checkedAt, originalMeasurement);
  routeExit.showDetails(false);
  setExitRoute(18, 'instance-b'); await advance(300);
  const differentInstance = requests.at(-1);
  replyRule(differentInstance, 18); await advance(4299);
  assert.equal(routeExit.current, undefined); assert.equal(requests.at(-1), differentInstance);
  await advance(1); await answerExit(18, '192.0.2.18');
  assert.equal(routeExit.current.ip, '192.0.2.18', '同名新实例必须重新实测');
  setExitRoute(19, 'instance-b', 'cellular:config-1'); await flush();
  await answerExit(19, '192.0.2.19');
  assert.equal(routeExit.current.ip, '192.0.2.19', '同节点切网不复用出口');
  const forceCheck = routeExit.refresh(); await flush();
  await answerExit(19, '192.0.2.20', ['Balance', 'Shared']); await forceCheck;
  assert.equal(routeExit.current.ip, '192.0.2.20', '手动刷新绕过路由缓存');
  await advance(5100); setExitRoute(20, 'instance-b', 'cellular:config-1'); await advance(300);
  assertCoreRequest(requests.at(-1), traceUrl, 'GET', 6000);
  await answerExit(20, '192.0.2.21');
  setExitRoute(21, 'instance-b', 'cellular:config-1'); await advance(300);
  const retiredProof = requests.at(-1);
  setExitRoute(22, 'instance-b', 'cellular:config-1'); await advance(300);
  assert.equal(retiredProof.destroyed, true);
  replyRule(retiredProof, 21); await flush(); assert.equal(routeExit.current, undefined);
  replyRule(requests.at(-1), 21); await flush(); assert.equal(routeExit.current, undefined);
  await advance(4400);
  await answerExit(22, '192.0.2.22');
  await advance(30 * 60 * 1000);
  setExitRoute(23, 'instance-b', 'cellular:config-1'); await advance(300);
  await answerExit(23, '192.0.2.23'); assert.equal(routeExit.current.ip, '192.0.2.23');
  routeExit.cancel();

  const ipv6Exit = new exits.ExitIpProbe();
  const ipv6Reply = (status, revision = 7, bootId = 'host-boot') => ({ status, revision, bootId });
  function assertIpv6Request(request, revision = 7, url = traceUrl) {
    assert.equal(request.url, 'http://127.0.0.1:19090/arkclash/probe/ipv6');
    assert.equal(request.options.method, 'POST');
    assert.deepEqual(JSON.parse(request.options.extraData), { url, bootId: 'host-boot', revision });
    assert.equal(request.options.header.Authorization, `Bearer ${probeToken}`);
    assert.equal(request.options.usingProxy, false);
    assert.equal(request.options.maxRedirects, 0);
  }
  const ipv6Start = requests.length;
  ipv6Exit.observe('/unused', 'ipv6', true, true, stamped(7)); await flush();
  await answerExit(7, sourceIp);
  assert.equal(requests.length, ipv6Start + 3, '首页只有出口、规则和质量请求');
  ipv6Exit.showDetails(true);
  ipv6Exit.showDetails(true); await flush();
  assert.equal(requests.length, ipv6Start + 4);
  assertIpv6Request(requests.at(-1));
  assert.equal(ipv6Exit.ipv6, 'checking');
  respond(requests.at(-1), ipv6Reply('available')); await flush();
  assert.equal(exitIpv6Label(ipv6Exit), 'app.string.dash_ipv6_available');
  ipv6Exit.showDetails(false); await advance(59999);
  ipv6Exit.showDetails(true); await flush();
  assert.equal(requests.length, ipv6Start + 4, '同出口短时重入复用已完成的独立判定');
  await advance(60000);
  assert.equal(requests.length, ipv6Start + 4, '详情停留不轮询');
  ipv6Exit.showDetails(false); ipv6Exit.showDetails(true); await flush();
  const renewedSource = requests.at(-1);
  assertCoreRequest(renewedSource, traceUrl, 'GET', 6000);
  respondTrace(renewedSource, sourceIp); await flush();
  const expiredIpv6 = requests.at(-1);
  assertIpv6Request(expiredIpv6);
  ipv6Exit.showDetails(false);
  assert.equal(expiredIpv6.destroyed, true);
  ipv6Exit.showDetails(true); await flush();
  const reopenedIpv6 = requests.at(-1);
  assert.notEqual(reopenedIpv6, expiredIpv6);
  respond(reopenedIpv6, ipv6Reply('unreachable')); await flush();
  respond(expiredIpv6, ipv6Reply('available')); await flush();
  assert.equal(exitIpv6Label(ipv6Exit), 'app.string.dash_ipv6_unreachable', '旧抽屉的响应不能覆盖本次实测');

  ipv6Exit.showDetails(false); await advance(75000);
  ipv6Exit.showDetails(true); await flush();
  const mismatchSource = requests.at(-1);
  assertCoreRequest(mismatchSource, traceUrl, 'GET', 6000);
  respondTrace(mismatchSource, '203.0.113.254'); await flush();
  assert.equal(requests.at(-1), mismatchSource);
  assert.equal(ipv6Exit.ipv6, 'unknown', '复核来源返回其他地址时不能把新节点的 IPv6 能力关联给旧地址');
  assert.equal(ipv6Exit.current.ip, sourceIp);
  assert.equal(ipv6Exit.quality.type, 'business');
  ipv6Exit.showDetails(false); await advance(11000); ipv6Exit.showDetails(true); await flush();
  const verifyingSource = requests.at(-1);
  assertCoreRequest(verifyingSource, traceUrl, 'GET', 6000);
  ipv6Exit.showDetails(false);
  assert.equal(verifyingSource.destroyed, true);
  respondTrace(verifyingSource, sourceIp); await flush();
  assert.equal(requests.at(-1), verifyingSource, '收起详情取消来源复核，不能继续发 IPv6 请求');
  ipv6Exit.showDetails(true); await flush();
  respondTrace(requests.at(-1), sourceIp); await flush();
  assertIpv6Request(requests.at(-1));
  respond(requests.at(-1), ipv6Reply('available')); await flush();

  const refreshIpv6 = async () => {
    const start = requests.length;
    const pending = ipv6Exit.refresh();
    await flush();
    assert.equal(ipv6Exit.ipv6, '', '重查期间旧地址不能作为 IPv6 判定依据');
    await answerExit(7, sourceIp); await pending;
    const result = requests.slice(start).filter(r => r.url.endsWith('/probe/ipv6'));
    assert.equal(result.length, 1);
    assertIpv6Request(result[0]);
    return result[0];
  };
  const supersededIpv6 = await refreshIpv6();
  const currentIpv6 = await refreshIpv6();
  assert.ok(supersededIpv6.destroyed);
  respond(supersededIpv6, ipv6Reply('unreachable')); await flush();
  assert.equal(ipv6Exit.ipv6, 'checking');
  respond(currentIpv6, ipv6Reply('unknown')); await flush();
  assert.equal(exitIpv6Label(ipv6Exit), 'app.string.dash_ipv6_unknown');
  for (const [payload, code, reason] of [
    [ipv6Reply('available', 6), 200, 'routeChanged'], [ipv6Reply('available', 7, 'old'), 200, 'routeChanged'],
    [ipv6Reply('unsupported'), 200, 'invalidResponse'], [{}, 409, 'routeChanged'], [{}, 429, 'capacity'],
    [{ message: 'probe_cooldown' }, 503, 'cooldown'], [{}, 504, 'timeout']
  ]) {
    const request = await refreshIpv6();
    respond(request, payload, code); await flush();
    assert.equal(ipv6Exit.ipv6, 'unknown');
    assert.equal(ipv6Exit.ipv6Failure, reason);
    assert.equal(ipv6Exit.current.ip, sourceIp);
    assert.equal(ipv6Exit.quality.type, 'business');
    assert.equal(ipv6Exit.failed || ipv6Exit.qualityFailed, false);
  }
  const previousPath = await refreshIpv6();
  ipv6Exit.observe('/unused', 'ipv6-new', true, true, { ...stamped(8), scope: 'cellular:config-1' });
  assert.equal(previousPath.destroyed, true);
  respond(previousPath, ipv6Reply('available')); await flush();
  assert.equal(ipv6Exit.ipv6, '');
  await answerExit(8, '203.0.113.88');
  const newIpv6 = requests.findLast(r => r.url.endsWith('/probe/ipv6'));
  assertIpv6Request(newIpv6, 8);
  ipv6Exit.observe('/unused', 'ipv6-new', true, false, { ...stamped(8), scope: 'cellular:config-1' });
  assert.equal(newIpv6.destroyed, true);
  respond(newIpv6, ipv6Reply('available', 8)); await flush();
  assert.equal(ipv6Exit.ipv6, '');
  ipv6Exit.showDetails(false);
  ipv6Exit.cancel();

  const fallbackIpv6 = new exits.ExitIpProbe();
  fallbackIpv6.observe('/unused', 'other-source', true, true, stamped(7));
  fallbackIpv6.showDetails(true);
  const querySource = 'https://api.ipquery.io/?format=json';
  const selectedSource = await fallThrough(querySource);
  const afterSelection = requests.length;
  respondProbe(selectedSource, { ip: sourceIp }); await flush();
  const afterFallback = requests.slice(afterSelection);
  const otherIpv6 = afterFallback.find(r => r.url.endsWith('/probe/ipv6'));
  assertIpv6Request(otherIpv6, 7, querySource);
  respond(afterFallback.find(r => r.url.endsWith('/rule-test')), {}, 429);
  respondProbe(afterFallback.find(r => r.url.endsWith('/probe')), { ip: sourceIp, type: 'isp' });
  await flush();
  assert.equal(fallbackIpv6.quality.type, 'residential', 'IPv6 在途不能阻塞质量结果');
  fallbackIpv6.cancel();
  respond(otherIpv6, ipv6Reply('available')); await flush();
  assert.equal(fallbackIpv6.ipv6, '');
  fallbackIpv6.observe('/unused', 'other-source', true, true, stamped(7)); await flush();
  assert.equal(requests.length, afterSelection + 3, '中止后未重开详情，恢复首页不启动 IPv6 检测');
  const occupiedStart = requests.length;
  const heldSlots = new DashboardServiceState();
  heldSlots.observe('/unused', 'held', true, true, ['google', 'github', 'youtube', 'claude']);
  await flush();
  fallbackIpv6.showDetails(true); await flush();
  assert.equal(requests.length, occupiedStart + 4);
  await advance(85000);
  for (const request of requests.slice(occupiedStart)) respondProbe(request, 'loc=JP\n');
  await flush();
  assert.equal(requests.length, occupiedStart + 4, '排队至来源证据过期，不能再向内核发送关联请求');
  assert.equal(fallbackIpv6.ipv6Failure, 'timeout');
  assert.equal(fallbackIpv6.current.ip, sourceIp);
  heldSlots.suspend();
  fallbackIpv6.cancel();

  const redirectExit = new exits.ExitIpProbe();
  redirectExit.observe('/unused', 'redirect', true, true, stamped(7));
  redirectExit.showDetails(true); await flush();
  const beforeRedirect = requests.length;
  respond(requests.at(-1), { status: 200, body: traceBody(sourceIp), url: 'https://elsewhere.example/trace',
    location: '', delay: 30, bootId: 'host-boot', revision: 7 });
  await flush();
  respondProbe(requests.at(-1), { ip: sourceIp, type: 'isp' }); await flush();
  assert.equal(redirectExit.current.ip, sourceIp);
  assert.equal(redirectExit.ipv6, '');
  assert.equal(requests.length, beforeRedirect + 1, '跳转后的出口不能关联到原目标的选路');
  redirectExit.observe('/unused', 'offline', false, true); await flush();
  const beforeOffline = requests.length;
  respondTrace(requests.at(-1), sourceIp); await flush();
  assert.equal(redirectExit.current.routed, false);
  assert.equal(requests.length, beforeOffline, '本机直连测出的地址不触发节点 IPv6 检测');
  redirectExit.cancel();

  const contest = new DashboardServiceState();
  const lane = new ExitLookup();
  const laneStart = requests.length;
  contest.observe('/unused', 'shared', true, true, ['google', 'github', 'youtube', 'claude']);
  const fastExit = lane.run('/unused', true); await flush();
  const contestRequests = requests.slice(laneStart);
  assert.equal(contestRequests.length, 4);
  const primary = contestRequests.find(r => probeUrl(r) === traceUrl);
  assert.ok(primary, '先发起四项服务也不能堵住同帧的首个出口请求');
  respond(primary, { message: 'probe_tls_closed' }, 503); await flush();
  const immediate = requests.at(-1);
  assertCoreRequest(immediate, 'https://api.ip.sb/geoip', 'GET', 6000);
  respondProbe(immediate, { ip: sourceIp }); assert.equal((await fastExit).identity.ip, sourceIp);
  await flush(); assert.equal(requests.length, laneStart + 6, '补位成功后第四个服务立即接手名额');
  contest.cancel();
  for (const r of requests.slice(laneStart)) if (!r.settled) respondProbe(r);
  await flush();

  const coordinatedServices = new DashboardServiceState();
  const coordinatedExit = new exits.ExitIpProbe();
  const coordinatedStart = requests.length;
  const coordinatedIds = ['google', 'github', 'youtube'];
  coordinatedServices.observe('/unused', 'before-switch', true, true, coordinatedIds);
  coordinatedExit.observe('/unused', 'before-switch', true, true);
  await flush();
  const retiringRequests = requests.slice(coordinatedStart);
  assert.equal(retiringRequests.length, 4);
  coordinatedServices.observe('/unused', 'discarded-switch', true, true, coordinatedIds);
  coordinatedExit.observe('/unused', 'after-switch', true, true);
  await flush();
  assert.equal(requests.length, coordinatedStart + 4, '取消尚未返回时不得抢占内核的执行名额');
  coordinatedServices.observe('/unused', 'discarded-switch', true, false, coordinatedIds);
  coordinatedServices.observe('/unused', 'after-switch', true, true, coordinatedIds);
  await flush();
  const bypass = new checks.ServiceCheckTask().run('/unused',
    [{ id: 'legacy-test', url: probeTarget }], 'stopped', false);
  await flush();
  const bypassRequest = requests.at(-1);
  assert.equal(bypassRequest.url, probeTarget);
  respond(bypassRequest, {}, 204);
  assert.equal((await bypass)[0].httpCode, 204, '停止后的直连不能被旧内核请求阻塞');
  for (const request of retiringRequests) {
    assert.equal(request.destroyed, true);
    respondProbe(request, { ip: '192.0.2.4' });
  }
  await flush();
  const admittedRequests = requests.slice(coordinatedStart + 5);
  assert.equal(admittedRequests.length, 4, '已取消的排队任务不得再次发送');
  for (const request of admittedRequests) {
    if (probeUrl(request) === traceUrl) respondTrace(request, '198.51.100.7');
    else respondProbe(request, {}, 200);
  }
  await flush();
  respondProbe(requests.at(-1), { ip: '198.51.100.7', type: 'isp' });
  await flush();
  for (const id of coordinatedIds) {
    assert.equal(coordinatedServices.results[id].route, 'after-switch');
    assert.equal(coordinatedServices.results[id].reachability, 'reachable');
  }
  assert.equal(coordinatedExit.result.ip, '198.51.100.7');
  assert.equal(coordinatedExit.result.route, 'after-switch');
  assert.equal(coordinatedExit.quality.level, 'good');
  assert.equal(coordinatedExit.busy, false);
  coordinatedServices.observe('/unused', 'after-switch', true, false, coordinatedIds);
  coordinatedExit.observe('/unused', 'after-switch', true, false);

  const { MemoryStats, UiMemoryStats } = load(path.join(ets, 'client/Stats.ets'));
  const coreMemory = new MemoryStats();
  coreMemory.start('/unused', 'dashboard-memory');
  assert.equal(sockets.at(-1).route, '/arkclash/memory');
  sockets.at(-1).emit({ pssSwap: 48 * 1024 * 1024, rss: 64 * 1024 * 1024 });
  assert.equal(coreMemory.received, true);
  assert.equal(coreMemory.coreBytes, 64 * 1024 * 1024);
  assert.equal(coreMemory.corePssSwapBytes, 48 * 1024 * 1024);
  coreMemory.stop('dashboard-memory');
  assert.equal(coreMemory.received, true, '隐藏退订不清空核心内存缓存');
  const lastMemory = coreMemory.sampledAt;
  clock.now += 2000;
  coreMemory.start('/unused', 'dashboard-memory');
  for (const zero of [{ inuse: 0 }, { rss: 0, pssSwap: 0 }]) {
    sockets.at(-1).emit(zero);
    assert.deepEqual([coreMemory.sampledAt, coreMemory.coreBytes, coreMemory.corePssSwapBytes],
      [lastMemory, 64 * 1024 * 1024, 48 * 1024 * 1024], '重订阅零帧不能冲掉已显示的内存读数');
  }
  sockets.at(-1).emit({ rss: 96 * 1024 * 1024, pssSwap: 0 });
  assert.equal(coreMemory.coreBytes, 96 * 1024 * 1024, '有效 RSS 不依赖 PSS');
  coreMemory.stop('dashboard-memory');
  coreMemory.reset();
  assert.equal(coreMemory.received, false); assert.equal(coreMemory.coreBytes, 0);
  assert.equal(coreMemory.corePssSwapBytes, 0);
  const memory = new UiMemoryStats(); await memory.refresh();
  assert.equal(memory.pssSwapBytes, 11 * 1024); assert.equal(memory.rssBytes, 17 * 1024);

  const maskPaths = load(path.join(homeSource, 'DashboardMaskPaths.ets'));
  assert.equal(maskPaths.MASK_WAVE_WIDTH, maskPaths.MASK_VIEW_WIDTH * 2);
  const { DashboardMask } = controls('DashboardMask', { ...maskPaths,
    PathShape: class { constructor({ commands }) { this.commands = commands; } } });
  const observer = new EventEmitter();
  let density = 1;
  const mask = new DashboardMask();
  mask.getUIContext = () => ({ vp2px: vp => vp * density, getUIObserver: () => observer });
  mask.aboutToAppear();
  for (const [width, d] of [[304, 3], [245, 3], [245, 2.75], [328, 1.5]]) {
    if (mask.maskWidth !== width) { mask.maskWidth = width; mask.updatePaths(); }
    density = d;
    observer.emit('densityUpdate');
    const scale = width * d / 328;
    const scaled = mask.waveShape.commands;
    const points = [...scaled.matchAll(/[ML]([\d.]+) ([\d.]+)/g)].map(([, x, y]) => [Number(x), Number(y)]);
    const [right, bottom] = points.at(-1);
    assert.ok(Math.abs(right - 2 * width * d) < 0.01 && Math.abs(bottom - 152 * scale) < 0.01,
      `波浪轮廓须延伸到液身底角 ${width}vp × ${d}`);
    assert.equal(mask.outlineShape.commands, mask.outlinePath, '裁剪与描边换算必须一致');
    assert.ok(Math.abs(Number(/^M([\d.]+)/.exec(mask.nosePath)[1]) - 150.5 * scale) < 0.01, '缩窄后鼻子跟随眼罩');
    const surface = points.slice(1, -1);
    const half = (surface.length - 1) / 2;
    for (let i = 0; i <= half; i++) {
      const [x, y] = surface[i];
      const [nextX, nextY] = surface[i + half];
      assert.equal(nextY, y, '波浪平移半宽后上下轮廓应重合');
      assert.ok(Math.abs(nextX - x - 328 * scale) < 0.01, '波浪两个周期横向接缝必须对齐');
    }
  }
  mask.failedTrigger = 1;
  mask.shake();
  assert.equal(mask.rimAlert, true);
  mask.ambientActive = true;
  mask.power = 'busy'; mask.syncPowerAndWave();
  assert.equal(mask.rimAlert, false, '新连接尝试应清除上次失败提示');
  assert.ok(mask.waveDuration() > 0);
  mask.power = 'on'; mask.syncPowerAndWave();
  await advance(1500);
  assert.equal(mask.waveDuration(), 0, '注满后应停止波浪动画');
  mask.aboutToDisappear();
  const { DashboardSky } = controls('DashboardSky', scroll);
  const sky = new DashboardSky();
  sky.scroll.offset = -50;
  assert.ok(sky.stretch() > 1 && sky.rise() === 0, '下拉时天色应贴顶拉伸');
  sky.scroll.offset = 100;
  assert.ok(sky.rise() > 0 && sky.rise() < 100 && sky.stretch() === 1, '上滑时光晕应随眼罩做视差移动');
  assert.equal(maskPaths.MASK_WAVE_HEIGHT, 152, '波浪轮廓须覆盖整块液身高度，避免与液身拼接');
  assert.ok(maskPaths.MASK_WAVE.startsWith(`M0 ${maskPaths.MASK_WAVE_HEIGHT} L0 8.0 `));
  assert.ok(maskPaths.MASK_WAVE.includes(` L${maskPaths.MASK_VIEW_WIDTH} 8.0 `));
  assert.ok(maskPaths.MASK_WAVE.endsWith(` L${maskPaths.MASK_WAVE_WIDTH} 8.0 L${maskPaths.MASK_WAVE_WIDTH} ${maskPaths.MASK_WAVE_HEIGHT}Z`));
  assert.equal(maskPaths.scalePath('M0 152 L656 152Z', 2), 'M0.00 304.00 L1312.00 304.00Z');

  {
    const routes = loadComponent('../features/tools/ToolRoutes');
    const tiles = loadComponent('../features/home/DashboardConnections', {}, {}, {});
    const transition = loadComponent('RowExpandTransition', {}, {}, {
      scope: ['DestinationMaskState', 'destinationMask', 'measureRowRect', 'isRectVisibleInHost',
        'ROW_EXPAND_TIMEOUT_MS', 'RowExpandController']
    });
    const entries = loadComponent('../features/tools/ToolRowMeta', { './ToolRoutes': routes }, { $r: name => name }, {
      scope: ['ToolsEntry', 'ToolGroup', 'toolRecordEntries', 'toolGroupEntries']
    });
    const NavigationOperation = { PUSH: 'push', POP: 'pop' };
    const { Index } = loadComponent('../pages/Index', {
      '../components/RowExpandTransition': transition, '../features/home/DashboardConnections': tiles,
      '../client/GeneralSettings': {}, '../client/Mitm': {},
      '../features/tools/ToolRoutes': routes, '../features/tools/ToolRowMeta': entries
    }, { NavigationOperation }, {
      scope: ['Tab', 'TRANSITION_HOST_ID', 'DIAGNOSTIC_CARD_ID'],
      classes: { Index: ['currentTab', 'rowTransition', 'openDiagnostic', 'openHomeDiagnostic', 'customRouteTransition',
        'resolveCurrentToolRect', 'setGhost'] }
    });
    const box = (x, y, width, height) => ({ windowOffset: { x, y }, size: { width, height } });
    const rects = new Map([['main_transition_host', box(10, 50, 440, 800)], ['dashboard_diagnostics', box(22, 150, 410, 180)]]);
    const targets = ['live', 'recent', 'dns'];
    targets.forEach((target, i) => rects.set(tiles.connectionTileId(target), box(40 + i * 130, 210, 120, 100)));
    const paths = [];
    const root = Object.assign(new Index(), {
      shell: { reduceMotion: false }, appStyle: { palette: {} }, insets: { wide: false },
      stack: { size: () => paths.length, pushPath: route => paths.push(route) },
      getUIContext: () => ({ px2vp: px => px, getComponentUtils: () => ({ getRectangleById: id => rects.get(id) }) })
    });
    const home = { index: -1 };
    for (const [i, target] of targets.entries()) {
      root.openHomeDiagnostic(target, true);
      const detail = { ...paths.pop(), index: 0, navDestinationId: `detail-${i}` };
      assert.equal(detail.name, ['connections', 'requests', 'dns'][i]);
      const opening = root.customRouteTransition(home, detail, NavigationOperation.PUSH);
      opening.transition({ finishTransition: () => opening.onTransitionEnd(true) });
      const control = root.rowTransition;
      assert.deepEqual([control.rect.x, control.rect.y, control.rect.width], [30 + i * 130, 160, 120],
        `统计详情须从点击的磁贴展开：${target}`);
      control.complete(control.token);
      const closing = root.customRouteTransition(detail, home, NavigationOperation.POP);
      closing.transition({ finishTransition: () => closing.onTransitionEnd(true) });
      rects.set(tiles.connectionTileId(target), box(50 + i * 100, 280, 95, 100));
      const end = control.refreshRect();
      assert.deepEqual([end.x, end.y, end.width], [40 + i * 100, 230, 95], `收回时须追踪来源磁贴的新位置：${target}`);
      control.complete(control.token);
    }
  }
  {
    const { NodeSheet } = loadComponent('../pages/NodeSheet', {}, {}, {
      scope: ['ROWS_ABOVE_SELECTED'],
      classes: { NodeSheet: ['initialChip', 'startIndex', 'group', 'groupFor', 'syncGroupSelection'] }
    });
    const sheet = new NodeSheet();
    sheet.visible = true;
    sheet.selection = { name: '' };
    const group = name => {
      const nodes = Array.from({ length: 12 }, (_, id) => ({ id, pinned: false, selected: false }));
      return { name, nodes, allNodes: new Map(nodes.map(node => [node.id, node])) };
    };
    const first = group('first');
    const chosen = group('second');
    sheet.browser = { groups: [first, chosen] };
    sheet.current = sheet.initialGroup = chosen.name;
    assert.equal(sheet.initialChip(), 1, '节点抽屉须定位点击的组');
    for (const field of ['selected', 'pinned']) {
      for (const index of [0, 1, 2, 3, 7, 11]) {
        chosen.nodes[index][field] = true;
        assert.equal(sheet.startIndex(), Math.max(0, index - 2), '节点抽屉须为选中或固定节点保留前两行');
        chosen.nodes[index][field] = false;
      }
    }
    const old = chosen.nodes[3];
    assert.equal(sheet.groupFor(old), chosen, '当前节点仍可操作');
    assert.equal(sheet.groupFor(first.nodes[3]), undefined, '同名节点的旧组回调不能作用于新组');
    sheet.browser.groups = [first];
    sheet.syncGroupSelection();
    assert.equal(sheet.selection.name, first.name, '目标组消失后抽屉应回到有效组');
    assert.equal(sheet.groupFor(old), undefined, '组已移除不能再响应选择');
    sheet.visible = false;
    assert.equal(sheet.groupFor(first.nodes[3]), undefined, '关闭抽屉后拒绝延迟到达的点击');
  }
  console.log('dashboard host: defaults, lossless migration, atomic failure, conflict recovery, traffic gaps, cancellation and route isolation passed');
} finally {
  for (const handle of handles.values()) { await handle.close(); }
  await fs.rm(sandbox, { recursive: true, force: true });
}
