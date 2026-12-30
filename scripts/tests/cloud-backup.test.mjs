import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import vm from 'node:vm';
import test from 'node:test';

const require = createRequire(import.meta.url);
const ts = require(process.env.ARKCLASH_TYPESCRIPT);

function loadCloudBackup(options = {}) {
  const file = new URL('../../entry/src/main/ets/client/CloudBackup.ets', import.meta.url);
  const source = readFileSync(file, 'utf8')
    .replace(/^\s*@ObservedV2\s*$/gm, '')
    .replace(/@Trace\s+/g, '');
  const code = ts.transpileModule(source, {
    fileName: 'CloudBackup.ets',
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 }
  }).outputText;

  const env = {
    supported: options.supported ?? true,
    cloudFileDir: options.cloudFileDir ?? '/data/storage/el2/cloud',
    dirExists: options.dirExists ?? true,
    profiles: options.profiles ?? [{ id: 'p1' }, { id: 'p2' }],
    rules: options.rules ?? [{ id: 'r1' }],
    files: new Map(Object.entries(options.files ?? {})),
    saved: { ...(options.saved ?? {}) },
    exported: [],
    syncStarts: 0,
    stickyOnRegister: options.stickyOnRegister ?? null,
    fileSyncState: options.fileSyncState ?? null,
    progressListeners: new Set(),
    syncAction: options.syncAction ?? (async (emit) => {
      emit({ state: 0, error: 0 });
      emit({ state: 4, error: 0 });
    }),
    downloadAction: options.downloadAction ?? (async (uri, emit, files) => {
      const p = uri.replace(/^file:\/\//, '');
      const prev = files.get(p);
      if (prev) files.set(p, { ...prev, location: 3 });
      emit({ uri, state: 1, processed: 100, size: 100, error: 0 });
    }),
    openLinkCalls: [],
    openLinkError: options.openLinkError ?? null,
    startAbilityCalls: [],
    startAbilityFailFirst: options.startAbilityFailFirst ?? false
  };

  const prefs = {
    async get(key, fallback) { return key in env.saved ? env.saved[key] : fallback; },
    putSync(key, value) { env.saved[key] = value; },
    async flush() {}
  };

  class FileSync {
    constructor() { this.listener = null; }
    on(event, cb) {
      assert.equal(event, 'progress');
      this.listener = cb;
      env.progressListeners.add(cb);
      if (env.stickyOnRegister) cb(env.stickyOnRegister);
    }
    off(event) {
      assert.equal(event, 'progress');
      if (this.listener) env.progressListeners.delete(this.listener);
      this.listener = null;
    }
    async start() {
      env.syncStarts++;
      await env.syncAction((pg) => { this.listener?.(pg); }, env.files, env.syncStarts);
    }
  }

  class CloudFileCache {
    constructor() { this.listener = null; }
    on(event, cb) { assert.equal(event, 'progress'); this.listener = cb; }
    off(event) { assert.equal(event, 'progress'); this.listener = null; }
    async start(uri) {
      await env.downloadAction(uri, (pg) => { this.listener?.(pg); }, env.files);
    }
  }

  const mod = { exports: {} };
  const bindings = {
    '@kit.AbilityKit': {},
    '@kit.ArkData': { preferences: { async getPreferences() { return prefs; } } },
    '@kit.BasicServicesKit': {},
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {}, error() {} } },
    '@kit.CoreFileKit': {
      cloudSync: {
        FileSync,
        CloudFileCache,
        SyncState: { UPLOADING: 0, UPLOAD_FAILED: 1, DOWNLOADING: 2, DOWNLOAD_FAILED: 3, COMPLETED: 4, STOPPED: 5 },
        ErrorType: {
          NO_ERROR: 0, NETWORK_UNAVAILABLE: 1, WIFI_UNAVAILABLE: 2, BATTERY_LEVEL_LOW: 3,
          BATTERY_LEVEL_WARNING: 4, CLOUD_STORAGE_FULL: 5, LOCAL_STORAGE_FULL: 6,
          DEVICE_TEMPERATURE_TOO_HIGH: 7, REMOTE_SERVER_ABNORMAL: 8
        },
        State: { RUNNING: 0, COMPLETED: 1, FAILED: 2, STOPPED: 3 },
        FileState: {
          INITIAL_AFTER_DOWNLOAD: 0, UPLOADING: 1, STOPPED: 2,
          TO_BE_UPLOADED: 3, UPLOAD_SUCCESS: 4, UPLOAD_FAILURE: 5
        },
        getCoreFileSyncState(uri) {
          if (env.fileSyncState) return env.fileSyncState(uri, env.files);
          throw Object.assign(new Error('not implemented'), { code: 13900031 });
        }
      },
      fileIo: {
        async access(p) { return p === env.cloudFileDir ? env.dirExists : env.files.has(p); },
        async mkdir(p) { if (p === env.cloudFileDir) env.dirExists = true; },
        async stat(p) {
          const item = env.files.get(p);
          if (!item) throw Object.assign(new Error('ENOENT'), { code: 13900002 });
          return item;
        }
      },
      fileUri: { getUriFromPath(p) { return `file://${p}`; } }
    },
    '../shared/backup/BackupModel': {},
    '../shared/profiles/Store': { async readListAsync() { return { profiles: env.profiles }; } },
    './AddedRules': { async readAddedRules() { return { rules: env.rules }; } },
    './BackupService': {
      async exportBackupToFile(_ctx, scope, targetPath) {
        env.exported.push({ scope, targetPath });
        env.files.set(targetPath, { size: 4096, mtime: Math.floor(Date.now() / 1000), location: 1 });
      }
    }
  };

  const timers = [];
  const context = {
    Date, Promise, Error, Number, Math, String, Map, Set,
    setTimeout(fn, ms) {
      const handle = { fn, ms, cleared: false };
      timers.push(handle);
      return timers.length;
    },
    clearTimeout(id) {
      if (timers[id - 1]) timers[id - 1].cleared = true;
    },
    canIUse: () => env.supported,
    require(name) {
      if (name in bindings) return bindings[name];
      assert.fail(`unexpected module ${name}`);
    },
    module: mod,
    exports: mod.exports
  };
  vm.runInNewContext(code, context);

  let abilityAttempt = 0;
  const abilityContext = {
    filesDir: '/data/storage/el2/base/files',
    cloudFileDir: env.cloudFileDir,
    async openLink(link, opts) {
      env.openLinkCalls.push({ link, opts: { ...opts } });
      if (env.openLinkError) throw env.openLinkError;
    },
    async startAbility(want) {
      abilityAttempt++;
      env.startAbilityCalls.push({ ...want });
      if (env.startAbilityFailFirst && abilityAttempt === 1) {
        throw Object.assign(new Error('restricted'), { code: 16000019 });
      }
    }
  };

  return { state: new mod.exports.CloudBackupState(), env, context: abilityContext, timers };
}

test('refresh 在云空间目录无真实归档时不伪造 synced（即使旧版本曾保存 enabled=true）', async () => {
  const { state, env, context } = loadCloudBackup({
    saved: { cloudSyncUserEnabled: true, cloudLastSyncedAt: Date.now() }
  });
  await state.refresh(context);
  assert.equal(state.status, 'disabled');
  assert.equal(state.archiveExists, false);
  assert.equal(state.profilesCount, 2);
  assert.equal(state.rulesCount, 1);
  assert.equal(env.syncStarts, 0);
});

test('syncNow 首次启用先做只读云端核验，确认无云端旧归档后写入 arkclash-backup.zip 并标记 synced', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  const { state, env, context } = loadCloudBackup({
    syncAction: async (emit, files, callIndex) => {
      if (callIndex === 1) {
        assert.equal(files.has(target), false, '首次只读预检不得提前覆写本地归档');
        emit({ state: 2, error: 0 });
        emit({ state: 4, error: 0 });
        return;
      }
      assert.equal(files.has(target), true);
      emit({ state: 0, error: 0 });
      files.set(target, { ...files.get(target), location: 3 });
      emit({ state: 4, error: 0 });
    }
  });
  const outcome = await state.syncNow(context);
  assert.equal(outcome, 'synced');
  assert.deepEqual(env.exported, [{ scope: 'all', targetPath: target }]);
  assert.equal(state.status, 'synced');
  assert.equal(state.localEnabled, true);
  assert.equal(state.archiveExists, true);
  assert.equal(state.archiveSize, 4096);
  assert.equal(state.lastError, '');
  assert.equal(env.saved.cloudSyncUserEnabled, true);
  assert.ok(env.saved.cloudLastSyncedAt > 0);
});

test('重装后首次 syncNow 发现云端已有归档时返回 cloud_exists 且绝不覆盖，确认 allowOverwrite 后才覆写', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  const { state, env, context } = loadCloudBackup({
    syncAction: async (emit, files, callIndex) => {
      if (callIndex === 1) {
        emit({ state: 2, error: 0 });
        files.set(target, { size: 16384, mtime: 1700000100, location: 2 });
        emit({ state: 4, error: 0 });
        return;
      }
      emit({ state: 0, error: 0 });
      files.set(target, { ...files.get(target), location: 3 });
      emit({ state: 4, error: 0 });
    }
  });

  const blocked = await state.syncNow(context);
  assert.equal(blocked, 'cloud_exists');
  assert.equal(env.exported.length, 0);
  assert.equal(state.archiveExists, true);
  assert.equal(state.archiveSize, 16384);
  assert.equal(state.localEnabled, false);

  const overwritten = await state.syncNow(context, 'all', undefined, true);
  assert.equal(overwritten, 'synced');
  assert.equal(env.exported.length, 1);
  assert.equal(state.archiveSize, 4096);
  assert.equal(state.localEnabled, true);
});

test('FileSync 报错 22400001 / 云空间已满 / 22400002 / 22400003 时准确映射错误且不伪装 synced', async () => {
  const off = loadCloudBackup({
    syncAction: async () => { throw Object.assign(new Error('not ready'), { code: 22400001 }); }
  });
  assert.equal(await off.state.syncNow(off.context), 'failed');
  assert.equal(off.state.lastError, 'switch_off');
  assert.equal(off.state.status, 'disabled');
  assert.equal(off.env.exported.length, 0, '云空间开关关闭时预检拦截，不写入空归档');

  const full = loadCloudBackup({
    saved: { cloudSyncUserEnabled: true },
    syncAction: async (emit) => { emit({ state: 1, error: 5 }); }
  });
  assert.equal(await full.state.syncNow(full.context), 'failed');
  assert.equal(full.state.lastError, 'storage_full');
  assert.equal(full.state.status, 'pending');

  const lowBat = loadCloudBackup({
    saved: { cloudSyncUserEnabled: true },
    syncAction: async () => { throw Object.assign(new Error('battery'), { code: 22400003 }); }
  });
  assert.equal(await lowBat.state.syncNow(lowBat.context), 'failed');
  assert.equal(lowBat.state.lastError, 'battery');
});

test('忽略 on(progress) 粘性历史 COMPLETED：不吞 start() 报错，且未真实上云时保持 pending', async () => {
  // 1) 注册监听瞬间回放历史 COMPLETED，随后 start() 抛 22400001：必须报 switch_off 而不是误标 synced。
  const off = loadCloudBackup({
    stickyOnRegister: { state: 4, error: 0 },
    syncAction: async () => { throw Object.assign(new Error('not ready'), { code: 22400001 }); }
  });
  assert.equal(await off.state.syncNow(off.context), 'failed');
  assert.equal(off.state.lastError, 'switch_off');
  assert.equal(off.state.status, 'disabled');

  // 2) 已启用状态下 start() 成功但仅有粘性 COMPLETED（无 UPLOADING）且文件仍为本地 TO_BE_UPLOADED：超时后诚实标记 pending。
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  const deferred = loadCloudBackup({
    saved: { cloudSyncUserEnabled: true },
    stickyOnRegister: { state: 4, error: 0 },
    fileSyncState: () => 3,
    syncAction: async (emit) => { emit({ state: 4, error: 0 }); }
  });
  const pendingRun = deferred.state.syncNow(deferred.context);
  await new Promise((r) => setImmediate(r));
  const settleTimer = deferred.timers.find((t) => !t.cleared && t.ms === 2500);
  assert.ok(settleTimer, '应设置短窗口等待真实上传启动');
  settleTimer.fn();
  assert.equal(await pendingRun, 'pending');
  assert.equal(deferred.state.status, 'pending');
  assert.equal(deferred.state.archiveExists, true);

  // 3) 即使 preferences 里留有旧时间戳，只要真实文件仍在待上传态，refresh 也不伪装 synced。
  deferred.env.saved.cloudLastSyncedAt = Date.now() + 60000;
  await deferred.state.refresh(deferred.context);
  assert.equal(deferred.state.status, 'pending');

  // 4) 后台上传完成后（location=3, UPLOAD_SUCCESS=4），refresh 自动转为 synced。
  deferred.env.files.set(target, { ...deferred.env.files.get(target), location: 3 });
  deferred.env.fileSyncState = () => 4;
  await deferred.state.refresh(deferred.context);
  assert.equal(deferred.state.status, 'synced');
});

test('端云先回放再上报活跃与完成，start 最终拒绝仍以真实错误为准且不推进同步时间', async () => {
  for (const [active, code, expected] of [[0, 22400002, 'network'], [2, 22400003, 'battery']]) {
    const { state, env, context, timers } = loadCloudBackup({
      saved: { cloudSyncUserEnabled: true, cloudLastSyncedAt: 123 },
      stickyOnRegister: { state: 5, error: 5 },
      syncAction: async emit => {
        emit({ state: active, error: 0 });
        emit({ state: 4, error: 0 });
        throw Object.assign(new Error('start rejected'), { code });
      }
    });
    assert.equal(await state.syncNow(context), 'failed');
    assert.equal(state.lastError, expected);
    assert.equal(state.status, 'pending');
    assert.equal(env.saved.cloudLastSyncedAt, 123);
    assert.equal(env.progressListeners.size, 0);
    assert.equal(timers.some(t => !t.cleared), false);
  }
});

test('目录仍有云端副本时本地修改以文件同步位为准，清空归档后撤销同步状态', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  const { state, context, env } = loadCloudBackup({
    saved: { cloudSyncUserEnabled: true, cloudLastSyncedAt: 1700000000001 },
    files: { [target]: { size: 500, location: 3, mtime: 1700000000 } }
  });
  for (const [fileState, expected] of [[0, 'synced'], [3, 'pending'], [1, 'pending'], [2, 'pending'],
    [5, 'pending'], [4, 'synced']]) {
    env.fileSyncState = () => fileState;
    await state.refresh(context);
    assert.equal(state.status, expected, `fileState=${fileState}`);
    assert.equal(state.archiveUpdatedAt, 1700000000000);
  }
  env.files.get(target).size = 0;
  await state.refresh(context);
  assert.equal(state.status, 'disabled');
  assert.equal(state.archiveExists, false);
  assert.equal(state.archiveUpdatedAt, 0);
  assert.equal(env.syncStarts, 0);
});

test('首次拉取无活动、中止或超时不能证明空目录，重试发现旧备份后仍须确认', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  for (const mode of ['inactive', 'timeout', 'stopped', 'interrupted']) {
    for (const action of ['syncNow', 'checkCloud', 'prepareRestoreFile']) {
      const { state, context, env, timers } = loadCloudBackup({
        syncAction: async (emit, files, n) => {
          if (n === 1) {
            if (mode === 'timeout' || mode === 'stopped') emit({ state: 2, error: 0 });
            if (mode === 'interrupted') emit({ state: 4, error: 0 });
            if (mode === 'stopped' || mode === 'interrupted') emit({ state: 5, error: 0 });
            return;
          }
          emit({ state: 2, error: 0 });
          files.set(target, { size: 555, mtime: 1700000100, location: 2 });
          emit({ state: 4, error: 0 });
        }
      });
      const pending = action === 'prepareRestoreFile'
        ? assert.rejects(state.prepareRestoreFile(context), /backup_cloud_sync_io/)
        : state[action](context);
      await new Promise(resolve => setImmediate(resolve));
      if (mode !== 'stopped') {
        const active = timers.filter(timer => !timer.cleared).sort((a, b) => a.ms - b.ms);
        assert.ok(active.length, mode);
        active[0].fn();
      }
      const outcome = await pending;
      if (action === 'syncNow') assert.equal(outcome, 'failed');
      if (action === 'checkCloud') assert.equal(outcome, false);
      assert.equal(state.lastError, 'io', `${action}/${mode}`);
      assert.equal(state.localEnabled, false);
      assert.deepEqual(env.exported, []);
      assert.equal(env.progressListeners.size, 0);
      assert.equal(await state.syncNow(context), 'cloud_exists');
      assert.equal(env.syncStarts, 2);
      assert.deepEqual(env.exported, []);
      assert.equal(state.archiveSize, 555);
    }
  }
});

test('空目录需本轮完成事件，已启用的上传超时仍为待同步', async () => {
  for (const enabled of [false, true]) {
    const { state, context, timers, env } = loadCloudBackup({
      saved: { cloudSyncUserEnabled: enabled },
      stickyOnRegister: { state: 2, error: 0 },
      syncAction: async (emit, _files, n) => {
        if (!enabled && n === 1) emit({ state: 4, error: 0 });
        else emit({ state: 0, error: 0 });
      }
    });
    const result = state.syncNow(context);
    const settle = async () => {
      await new Promise(resolve => setImmediate(resolve));
      const first = timers.filter(timer => !timer.cleared).sort((a, b) => a.ms - b.ms)[0];
      assert.ok(first);
      first.fn();
    };
    if (!enabled) await settle();
    await settle();
    assert.equal(await result, 'pending');
    assert.equal(env.exported.length, 1);
    assert.equal(env.syncStarts, enabled ? 1 : 2);
    assert.equal(state.lastSyncedAt, 0);
    assert.equal(env.progressListeners.size, 0);
  }
});

test('共享只读核验后并发首次写入只准一次导出', async () => {
  let resume;
  const { env, state, context } = loadCloudBackup({
    syncAction: async (emit, _files, n) => {
      emit({ state: n === 1 ? 2 : 0, error: 0 });
      if (n === 1) await new Promise(resolve => { resume = resolve; });
      emit({ state: 4, error: 0 });
    }
  });
  const reading = state.checkCloud(context, true);
  await new Promise(resolve => setImmediate(resolve));
  const writers = [state.syncNow(context), state.syncNow(context)];
  resume();
  assert.equal(await reading, false);
  assert.deepEqual((await Promise.all(writers)).sort(), ['failed', 'synced']);
  assert.equal(env.exported.length, 1);
  assert.equal(env.syncStarts, 2);
});

test('并发只读探测与首次写入共享拉取，迟到的旧归档阻止覆盖，失败预检可重试', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  let finish;
  const { state, context, env } = loadCloudBackup({
    syncAction: async (emit, files, attempt) => {
      if (attempt === 1) {
        emit({ state: 3, error: 1 });
        return;
      }
      emit({ state: 2, error: 0 });
      await new Promise(resolve => { finish = resolve; });
      files.set(target, { size: 555, mtime: 1700000100000, location: 2 });
      emit({ state: 4, error: 0 });
    }
  });
  assert.equal(await state.syncNow(context), 'failed');
  assert.equal(state.lastError, 'network');
  assert.deepEqual(env.exported, []);
  const first = state.checkCloud(context, true);
  const second = state.checkCloud(context, true);
  await new Promise(resolve => setImmediate(resolve));
  const pending = state.syncNow(context);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(env.syncStarts, 2);
  assert.equal(state.checking, true);
  assert.deepEqual(env.exported, []);
  finish();
  assert.deepEqual(await Promise.all([first, second, pending]), [true, true, 'cloud_exists']);
  assert.equal(state.archiveUpdatedAt, 1700000100000);
  assert.equal(state.archiveSize, 555);
  assert.equal(state.checking, false);
  assert.equal(state.lastError, '');
  assert.deepEqual(env.exported, []);
  assert.equal(env.saved.cloudSyncUserEnabled, undefined);
});

test('重装空态 checkCloud 与 probeForRestore 拉取云端元数据、触发恢复引导、支持暂不恢复和恢复后标记已同步', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  const { state, env, context } = loadCloudBackup({
    profiles: [],
    rules: [],
    syncAction: async (emit, files) => {
      emit({ state: 2, error: 0 });
      files.set(target, { size: 12288, mtime: 1700000500, location: 2 });
      emit({ state: 4, error: 0 });
    }
  });

  assert.equal(await state.probeForRestore(context), true);
  assert.equal(state.archiveExists, true);
  assert.equal(state.archiveCloudOnly, true);
  assert.equal(state.restoreOfferPending, true);

  // 暂不恢复后记录该归档签名，再次探测不再打扰。
  await state.dismissRestoreOffer(context);
  assert.equal(state.restoreOfferPending, false);
  assert.equal(await state.probeForRestore(context), false);

  // 云端出现更新的归档后允许再次提示。
  env.files.set(target, { size: 14000, mtime: 1700000900, location: 2 });
  assert.equal(await state.probeForRestore(context), true);
  assert.equal(state.restoreOfferPending, true);

  // 从云端恢复完成后标记本机已启用，状态转为 synced。
  env.files.set(target, { size: 14000, mtime: 1700000900, location: 3 });
  env.fileSyncState = () => 0;
  await state.markRestoredFromCloud(context);
  assert.equal(state.restoreOfferPending, false);
  assert.equal(state.localEnabled, true);
  assert.equal(state.status, 'synced');
});

test('prepareRestoreFile 拉取失败时透传 switch_off 错误码，不误报云空间暂无备份', async () => {
  const { state, context } = loadCloudBackup({
    syncAction: async () => { throw Object.assign(new Error('not ready'), { code: 22400001 }); }
  });
  await assert.rejects(state.prepareRestoreFile(context), /backup_cloud_sync_switch_off/);
  assert.equal(state.lastError, 'switch_off');
});

test('watch 订阅端云进度回调并自动刷新归档状态，忽略注册粘性态，退订后清理监听', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  const { state, env, context } = loadCloudBackup({
    profiles: [],
    rules: [],
    stickyOnRegister: { state: 4, error: 0 }
  });
  state.watch(context, true);
  assert.equal(env.progressListeners.size, 1);

  env.files.set(target, { size: 9000, mtime: 1700000200, location: 2 });
  const cb = [...env.progressListeners][0];
  cb({ state: 4, error: 0 });
  await new Promise((r) => setImmediate(r));
  await new Promise((r) => setImmediate(r));
  assert.equal(state.archiveExists, true);
  assert.equal(state.archiveSize, 9000);

  state.watch(context, false);
  assert.equal(env.progressListeners.size, 0);
});

test('prepareRestoreFile 对仅云端归档自动调用 CloudFileCache 下载后再返回路径', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  const { state, context } = loadCloudBackup({
    files: { [target]: { size: 8192, mtime: 1700000000, location: 2 } }
  });
  await state.refresh(context);
  assert.equal(state.archiveExists, true);
  assert.equal(state.archiveCloudOnly, true);

  const path = await state.prepareRestoreFile(context);
  assert.equal(path, target);
  assert.equal(state.archiveCloudOnly, false);
});

test('云缓存报告完成后重新核实归档，已删除或零字节都不能交给恢复流程', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  for (const size of [undefined, 0, 4096]) {
    const { state, context, timers } = loadCloudBackup({
      files: { [target]: { size: 4096, mtime: 1700000100, location: 2 } },
      downloadAction: async (uri, emit, files) => {
        if (size === undefined) files.delete(target);
        else files.set(target, { size, location: 1, mtime: 1700000200 });
        emit({ uri, state: 1 });
      }
    });
    if (size) assert.equal(await state.prepareRestoreFile(context), target);
    else await assert.rejects(state.prepareRestoreFile(context), /backup_cloud_download/);
    assert.equal(state.archiveExists, Boolean(size));
    assert.equal(timers.some(timer => !timer.cleared), false);
  }
});

test('云归档下载忽略其他 URI，完成后仍仅云端或下载失败都不能交付恢复路径', async () => {
  const target = '/data/storage/el2/cloud/arkclash-backup.zip';
  const { state, context, env, timers } = loadCloudBackup({
    files: { [target]: { size: 4096, mtime: 1700000100, location: 2 } },
    downloadAction: async (uri, emit) => { emit({ uri, state: 1 }); }
  });
  await assert.rejects(state.prepareRestoreFile(context), /backup_cloud_download/);
  for (const stop of [2, 3]) {
    env.downloadAction = async (uri, emit) => { emit({ uri, state: stop }); };
    await assert.rejects(state.prepareRestoreFile(context), /backup_cloud_download/);
  }
  env.downloadAction = async (uri, emit, files) => {
    emit({ uri: `${uri}.tmp`, state: 2 });
    files.get(target).location = 3;
    emit({ uri, state: 1 });
  };
  assert.equal(await state.prepareRestoreFile(context), target);
  assert.equal(state.archiveCloudOnly, false);
  assert.equal(timers.some(t => !t.cleared), false);
});

test('openCloudSettings 优先通过 hicloud DeepLink 打开华为云空间，失败回退系统设置首页且绝不传无效 uri', async () => {
  const primary = loadCloudBackup();
  assert.equal(await primary.state.openCloudSettings(primary.context), true);
  assert.deepEqual(primary.env.openLinkCalls, [{
    link: 'hicloud://cloudDrive/getInfo?path=MainActivity',
    opts: { appLinkingOnly: false }
  }]);
  assert.equal(primary.env.startAbilityCalls.length, 0);

  const fallback = loadCloudBackup({
    openLinkError: Object.assign(new Error('no handler'), { code: 16000019 }),
    startAbilityFailFirst: true
  });
  assert.equal(await fallback.state.openCloudSettings(fallback.context), true);
  assert.deepEqual(fallback.env.startAbilityCalls, [
    { bundleName: 'com.huawei.hmos.clouddrive', abilityName: 'MainAbility' },
    { bundleName: 'com.huawei.hmos.settings', abilityName: 'com.huawei.hmos.settings.MainAbility' }
  ]);
  for (const call of fallback.env.startAbilityCalls) {
    assert.equal('uri' in call, false);
  }
});

test('exportBackupToFile 在 rename 失败后遇到短写、取消或落盘失败均恢复旧归档或清除残片', async () => {
  const file = new URL('../../entry/src/main/ets/client/BackupService.ets', import.meta.url);
  const source = readFileSync(file, 'utf8')
    .replace(/^\s*import\s+lazy\s+/gm, 'import ');
  const code = ts.transpileModule(source, {
    fileName: 'BackupService.ets',
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 }
  }).outputText;

  const target = '/cloud/arkclash-backup.zip';
  const runCase = async (initialContent, fault) => {
    const store = new Map();
    if (initialContent !== null) store.set(target, Buffer.from(initialContent));
    let nextFd = 1;
    const fds = new Map();
    let canceled = false;
    let injected = false;
    const OpenMode = { READ_ONLY: 1, WRITE_ONLY: 2, CREATE: 4, TRUNC: 8 };
    const fsMock = {
      OpenMode,
      async mkdir() {},
      async rmdir(dir) {
        for (const k of [...store.keys()]) {
          if (k.startsWith(dir + '/')) store.delete(k);
        }
      },
      async access(p) { return store.has(p); },
      async unlink(p) { store.delete(p); },
      async rename() { throw Object.assign(new Error('EXDEV'), { code: 13900018 }); },
      async open(p, mode) {
        if ((mode & OpenMode.WRITE_ONLY) !== 0) {
          if ((mode & OpenMode.TRUNC) !== 0) store.set(p, Buffer.alloc(0));
          const fd = nextFd++;
          fds.set(fd, { path: p, pos: 0, mode });
          return { fd };
        }
        if (!store.has(p)) throw Object.assign(new Error('ENOENT'), { code: 13900002 });
        const fd = nextFd++;
        fds.set(fd, { path: p, pos: 0, mode });
        return { fd };
      },
      async stat(fd) {
        const entry = fds.get(fd);
        return { size: store.get(entry.path).length };
      },
      async read(fd, ab) {
        const entry = fds.get(fd);
        const buf = store.get(entry.path);
        const rem = buf.length - entry.pos;
        if (rem <= 0) return 0;
        const n = Math.min(rem, ab.byteLength, 5);
        buf.copy(Buffer.from(ab), 0, entry.pos, entry.pos + n);
        entry.pos += n;
        return n;
      },
      async write(fd, ab, opts) {
        const entry = fds.get(fd);
        let length = opts.length;
        if (entry.path === target && !injected && store.get(target).length > 0 && fault !== 'fsync') {
          injected = true;
          if (fault === 'write') throw Object.assign(new Error('ENOSPC'), { code: 13900028 });
          if (fault === 'short') length--;
          if (fault === 'cancel') canceled = true;
        }
        store.set(entry.path, Buffer.concat([store.get(entry.path), Buffer.from(ab, 0, length)]));
        return length;
      },
      async fsync(fd) {
        if (fault === 'fsync' && fds.get(fd).path === target && !injected) {
          injected = true;
          throw new Error('EIO');
        }
      },
      async close(f) { fds.delete(f.fd); }
    };
    const mod = { exports: {} };
    const bindings = {
      '@kit.AbilityKit': {},
      '@kit.CoreFileKit': { fileIo: fsMock, picker: {} },
      '@kit.NetworkKit': { http: { RequestMethod: { POST: 'POST' } } },
      '@kit.PerformanceAnalysisKit': { hilog: { warn() {} } },
      'libarkstore.so': {
        default: {
          async run(raw) {
            const req = JSON.parse(raw);
            if (req.action === 'pack') {
              store.set(`${req.home}/${req.work}/archive.zip`, Buffer.from('NEW-ARCHIVE-DATA'));
            }
            return JSON.stringify({ revision: 'r1' });
          }
        }
      },
      '../shared/backup/BackupModel': {},
      '../shared/Runtime': { async readRuntime() { return undefined; } },
      '../shared/profiles/Summary': { analyze() {} },
      '../shared/profiles/Store': {
        newId: () => 'backup-test',
        profileDataPath: (h, f) => `${h}/${f}`,
        readListAsync: async () => ({ profiles: [] }),
        readOptionalText: async () => undefined,
        readProfileListFile: async () => ({ profiles: [] }),
        withProfileStorage: async (_h, fn) => await fn(),
        writeProfileText: async () => {}
      },
      './BackupPreferences': {
        applyBackupPreferences: async () => {},
        exportBackupPreferences: async () => {},
        exportBackupViews: async () => {},
        planBackupViews: async () => ({}),
        validateBackupPreferences: () => {}
      },
      './Connection': { connection: { busy: false, connected: false } },
      './Controller': { call: async () => {} },
      './CoreClient': { readCoreHostStatus: async () => ({ state: 'stopped' }) }
    };
    vm.runInNewContext(code, {
      ArrayBuffer, Buffer, JSON, Error, Promise, Math, Number, String, Date,
      require: (id) => {
        if (id in bindings) return bindings[id];
        assert.fail(`unexpected module ${id}`);
      },
      module: mod, exports: mod.exports
    });
    const control = { phase() {}, canceled: () => canceled };
    const errors = { write: /ENOSPC/, short: /backup_io/, cancel: /backup_canceled/, fsync: /EIO/ };
    await assert.rejects(mod.exports.exportBackupToFile({ filesDir: '/sandbox' }, 'all', target, control), errors[fault]);
    assert.equal(fds.size, 0);
    assert.deepEqual([...store.keys()], initialContent === null ? [] : [target], fault);
    if (initialContent !== null) assert.deepEqual(store.get(target), initialContent, fault);
  };

  for (const fault of ['write', 'short', 'cancel', 'fsync']) {
    await runCase(Buffer.from('PREVIOUS-VALID-ZIP\0\xff'), fault);
    await runCase(null, fault);
  }
});
