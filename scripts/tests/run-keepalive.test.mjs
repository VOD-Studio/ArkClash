import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import vm from 'node:vm';
import test from 'node:test';

const require = createRequire(import.meta.url);
const ts = require(process.env.ARKCLASH_TYPESCRIPT);

function loadModule(relative, bindings, extras = {}) {
  const file = new URL(relative, import.meta.url);
  const source = readFileSync(file, 'utf8')
    .replace(/^\s*@ObservedV2\s*$/gm, '')
    .replace(/@Trace\s+/g, '');
  const code = ts.transpileModule(source, {
    fileName: file.pathname.split('/').at(-1),
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 }
  }).outputText;
  const mod = { exports: {} };
  const context = {
    Date, Promise, Error, JSON, Number, Math, Set, Map, String,
    setTimeout, clearTimeout, setInterval, clearInterval,
    ...extras,
    require(name) {
      if (name === '@kit.PerformanceAnalysisKit') {
        return { hilog: { info() {}, warn() {}, error() {} } };
      }
      if (name in bindings) {
        return bindings[name];
      }
      assert.fail(`unexpected module ${name}`);
    },
    module: mod,
    exports: mod.exports
  };
  vm.runInNewContext(code, context);
  return mod.exports;
}

async function flushQueue() {
  for (let i = 0; i < 8; ++i) {
    await new Promise(resolve => setImmediate(resolve));
  }
}

function createKeepFixture(options = {}) {
  const env = {
    taskKeepingSupported: options.taskKeepingSupported ?? false,
    taskKeepingRefused: options.taskKeepingRefused ?? false,
    notificationEnabled: options.notificationEnabled ?? true,
    rejectActionButtons: options.rejectActionButtons ?? false,
    grantOnRequest: options.grantOnRequest ?? false,
    grantOnSettings: options.grantOnSettings ?? false,
    saved: { ...(options.saved ?? {}) },
    startedModes: [],
    stopCount: 0,
    wantAgents: [],
    published: [],
    settingsOpened: 0,
    intervals: [],
    clearedIntervals: [],
    listeners: new Map(),
    nextTaskId: 10
  };
  let nextTimer = 1;
  const prefs = {
    getSync(key, fallback) { return key in env.saved ? env.saved[key] : fallback; },
    putSync(key, value) { env.saved[key] = value; },
    async flush() {}
  };
  const abilityContext = {
    applicationInfo: { name: 'com.vodstudio.arkclash' },
    resourceManager: {
      getStringByNameSync(name, ...args) {
        if (name === 'keep_notification_title') return 'ArkClash 运行中';
        if (name === 'keep_notification_text') return `发送 ${args[0]} · 接收 ${args[1]}`;
        if (name === 'keep_notification_disconnect') return '断开';
        return name;
      }
    },
    getApplicationContext() {
      return { on() {} };
    }
  };
  class ContinuousTaskRequest {
    constructor() {
      this.backgroundTaskModes = [];
      this.backgroundTaskSubmodes = [];
    }
    isModeSupported() {
      return env.taskKeepingSupported && this.backgroundTaskModes.includes(9);
    }
  }
  const mod = loadModule('../../entry/src/main/ets/client/BackgroundKeep.ets', {
    '@kit.AbilityKit': {
      AbilityConstant: { MemoryLevel: { MEMORY_LEVEL_CRITICAL: 1, MEMORY_LEVEL_BACKGROUND_CRITICAL: 2 } },
      wantAgent: {
        OperationType: { START_ABILITY: 2 },
        WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
        async getWantAgent(info) {
          env.wantAgents.push(info);
          return { info };
        }
      }
    },
    '@kit.ArkData': { preferences: { getPreferencesSync: () => prefs } },
    '@kit.BasicServicesKit': {},
    '@kit.BackgroundTasksKit': {
      backgroundTaskManager: {
        ContinuousTaskRequest,
        BackgroundTaskMode: { MODE_TASK_KEEPING: 9 },
        BackgroundTaskSubmode: { SUBMODE_NORMAL_NOTIFICATION: 2 },
        ContinuousTaskCancelReason: { USER_CANCEL: 1, USER_CANCEL_REMOVE_NOTIFICATION: 2, SYSTEM_CANCEL: 3 },
        async startBackgroundRunning(_ctx, modes) {
          env.startedModes.push([...modes]);
          if (modes.includes('taskKeeping') && env.taskKeepingRefused) {
            throw Object.assign(new Error('refused'), { code: 9800005 });
          }
          const id = ++env.nextTaskId;
          return { notificationId: id + 100, continuousTaskId: id };
        },
        async stopBackgroundRunning() {
          env.stopCount++;
        },
        on(name, callback) {
          env.listeners.set(name, callback);
        }
      }
    },
    '@kit.NetworkKit': {
      statistics: {
        async getIfaceRxBytes() { return 2048; },
        async getIfaceTxBytes() { return 1024; }
      }
    },
    '@kit.NotificationKit': {
      notificationManager: {
        SlotType: { LIVE_VIEW: 5 },
        ContentType: { NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW: 5 },
        async isNotificationEnabled() { return env.notificationEnabled; },
        async requestEnableNotification() {
          if (env.grantOnRequest) {
            env.notificationEnabled = true;
            return;
          }
          throw Object.assign(new Error('denied'), { code: 1600004 });
        },
        async openNotificationSettingsWithResult() {
          env.settingsOpened++;
          if (env.grantOnSettings) {
            env.notificationEnabled = true;
          }
          return {};
        },
        async openNotificationSettings() {
          env.settingsOpened++;
        },
        async publish(request) {
          if (env.rejectActionButtons && request.actionButtons !== undefined) {
            throw Object.assign(new Error('button rejected'), { code: 1600001 });
          }
          env.published.push(request);
        }
      }
    },
    '../shared/Runtime': {
      APP_ACTION_PARAM: 'arkclashAction',
      APP_ACTION_DISCONNECT: 'disconnect'
    }
  }, {
    setInterval(fn, ms) {
      const id = nextTimer++;
      env.intervals.push({ id, fn, ms });
      return id;
    },
    clearInterval(id) {
      env.clearedIntervals.push(id);
    }
  });
  const keep = new mod.BackgroundKeep();
  keep.restore(abilityContext);
  return { env, keep, context: abilityContext };
}

test('支持 MODE_TASK_KEEPING 时直接走计算任务，无需通知权限也不起实况窗定时器', async () => {
  const { env, keep, context } = createKeepFixture({
    taskKeepingSupported: true,
    notificationEnabled: false
  });
  await flushQueue();
  assert.equal(keep.channel, 'taskKeeping');
  assert.equal(keep.needsNotification, false);

  await keep.setEnabled(context, true);
  keep.sync(true);
  await flushQueue();

  assert.deepEqual(env.startedModes, [['taskKeeping']]);
  assert.equal(keep.state, 'active');
  assert.equal(keep.running, true);
  assert.equal(env.published.length, 0);
  assert.equal(env.intervals.length, 0);
});

test('taskKeeping 被拒时自动切回 dataTransfer，补齐通知权限后可就地重试成功', async () => {
  const { env, keep, context } = createKeepFixture({
    taskKeepingSupported: true,
    taskKeepingRefused: true,
    notificationEnabled: false,
    grantOnSettings: true
  });
  await flushQueue();
  await keep.setEnabled(context, true);
  keep.sync(true);
  await flushQueue();

  assert.equal(keep.channel, 'dataTransfer');
  assert.equal(keep.needsNotification, true);
  assert.equal(keep.state, 'failed');
  assert.deepEqual(env.startedModes, [['taskKeeping']]);

  const granted = await keep.requestNotificationPermission(context);
  await flushQueue();
  assert.equal(granted, true);
  assert.equal(env.settingsOpened, 1);
  assert.equal(keep.notificationAllowed, true);
  assert.deepEqual(env.startedModes, [['taskKeeping'], ['dataTransfer']]);
  assert.equal(keep.state, 'active');
  assert.equal(env.published.length, 1);
  assert.equal(env.published[0].actionButtons.length, 1);
  assert.equal(env.published[0].actionButtons[0].title, '断开');
  assert.equal(env.wantAgents[1].requestCode, 1);
  assert.equal(env.wantAgents[1].wants[0].parameters.arkclashAction, 'disconnect');
});

test('dataTransfer 通知栏断开按钮可热切换，固件拒绝动作按钮时自动回退纯进度通知', async () => {
  const { env, keep, context } = createKeepFixture({
    taskKeepingSupported: false,
    notificationEnabled: true
  });
  await flushQueue();
  await keep.setEnabled(context, true);
  keep.sync(true);
  await flushQueue();

  assert.equal(keep.channel, 'dataTransfer');
  assert.equal(env.published.length, 1);
  assert.equal(env.published[0].tapDismissed, false);
  assert.equal(env.published[0].actionButtons.length, 1);
  assert.equal(env.intervals.length, 1);

  await keep.setDisconnectButton(false);
  await flushQueue();
  assert.equal(env.saved.backgroundKeepDisconnectButton, false);
  assert.equal(env.published.length, 2);
  assert.equal('actionButtons' in env.published[1], false);

  env.rejectActionButtons = true;
  await keep.setDisconnectButton(true);
  await flushQueue();
  assert.equal(env.saved.backgroundKeepDisconnectButton, true);
  assert.equal(env.published.length, 3);
  assert.equal('actionButtons' in env.published[2], false);
});

test('保活被系统暂停或通知被移除后，retry 可显式恢复运行', async () => {
  const { env, keep, context } = createKeepFixture({
    taskKeepingSupported: false,
    notificationEnabled: true
  });
  await flushQueue();
  await keep.setEnabled(context, true);
  keep.sync(true);
  await flushQueue();

  const firstTaskId = env.nextTaskId;
  env.listeners.get('continuousTaskSuspend')({ continuousTaskId: firstTaskId, suspendReason: 4 });
  assert.equal(keep.state, 'suspended');
  assert.equal(keep.running, false);

  keep.retry();
  await flushQueue();
  assert.equal(env.stopCount, 1);
  assert.equal(keep.state, 'active');
  assert.equal(keep.running, true);

  const secondTaskId = env.nextTaskId;
  env.listeners.get('continuousTaskCancel')({ id: secondTaskId, reason: 2 });
  assert.equal(keep.state, 'removed');
  assert.equal(keep.running, false);

  keep.retry();
  await flushQueue();
  assert.equal(keep.state, 'active');
  assert.equal(keep.running, true);
});

test('dataTransfer 开启时若缺少通知权限则进入待授权态，就地授权后自动转为连接后启动或运行中', async () => {
  const { env, keep, context } = createKeepFixture({
    taskKeepingSupported: false,
    notificationEnabled: false,
    grantOnSettings: true
  });
  await flushQueue();

  await keep.setEnabled(context, true);
  await flushQueue();
  assert.equal(keep.enabled, true);
  assert.equal(keep.permissionMissing, true);
  assert.equal(keep.state, 'failed');
  assert.equal(env.startedModes.length, 0);

  const granted = await keep.requestNotificationPermission(context);
  await flushQueue();
  assert.equal(granted, true);
  assert.equal(keep.permissionMissing, false);
  assert.equal(keep.state, 'idle');

  keep.sync(true);
  await flushQueue();
  assert.equal(keep.state, 'active');
  assert.deepEqual(env.startedModes, [['dataTransfer']]);
});

test('RunActionInbox 仅接收断开动作并按序号幂等消费', () => {
  const { RunActionInbox } = loadModule('../../entry/src/main/ets/pages/RunActionInbox.ets', {
    '@kit.AbilityKit': {},
    '../shared/Runtime': { APP_ACTION_PARAM: 'arkclashAction', APP_ACTION_DISCONNECT: 'disconnect' }
  });
  const inbox = new RunActionInbox();
  assert.equal(inbox.takeDisconnect(), false);
  inbox.offerWant({ parameters: { arkclashAction: 'other' } });
  assert.equal(inbox.disconnectSeq, 0);
  assert.equal(inbox.takeDisconnect(), false);

  inbox.offerWant({ parameters: { arkclashAction: 'disconnect' } });
  assert.equal(inbox.disconnectSeq, 1);
  assert.equal(inbox.takeDisconnect(), true);
  assert.equal(inbox.takeDisconnect(), false);

  inbox.offerWant({ parameters: { arkclashAction: 'disconnect' } });
  assert.equal(inbox.disconnectSeq, 2);
  assert.equal(inbox.takeDisconnect(), true);
});

test('WindowInsets 在自由多窗与非自由多窗间切换沉浸式布局和避让区，销毁时注销监听', async () => {
  const insets = { top: 0, bottom: 0 };
  const handlers = new Map();
  const fullScreenCalls = [];
  const offCalls = [];
  let avoidTop = 120;
  let avoidBottom = 84;
  const fakeWindow = {
    isInFreeWindowMode() { return false; },
    getWindowAvoidArea(type) {
      return type === 0 ? { topRect: { height: avoidTop } } : { bottomRect: { height: avoidBottom } };
    },
    async setWindowLayoutFullScreen(value) { fullScreenCalls.push(value); },
    on(event, fn) { handlers.set(event, fn); },
    off(event) { offCalls.push(event); handlers.delete(event); }
  };
  const { observeWindowInsets } = loadModule('../../entry/src/main/ets/pages/WindowInsets.ets', {
    '@kit.ArkUI': { window: { AvoidAreaType: { TYPE_SYSTEM: 0, TYPE_NAVIGATION_INDICATOR: 4 } } },
    '../components/WindowInsets': { windowInsets: () => insets }
  });

  const detach = observeWindowInsets(fakeWindow);
  await flushQueue();
  assert.deepEqual(fullScreenCalls, [true]);
  assert.deepEqual(insets, { top: 120, bottom: 84 });

  handlers.get('freeWindowModeChange')(true);
  await flushQueue();
  assert.deepEqual(fullScreenCalls, [true, false]);
  assert.deepEqual(insets, { top: 0, bottom: 0 });

  avoidTop = 96;
  handlers.get('avoidAreaChange')();
  assert.deepEqual(insets, { top: 0, bottom: 0 });

  handlers.get('freeWindowModeChange')(false);
  await flushQueue();
  assert.deepEqual(fullScreenCalls, [true, false, true]);
  assert.deepEqual(insets, { top: 96, bottom: 84 });

  detach();
  assert.deepEqual(offCalls, ['avoidAreaChange', 'freeWindowModeChange', 'windowStatusChange']);
});
