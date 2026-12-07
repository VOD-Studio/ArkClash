import { appManager, common } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { connection } from '../client/Connection';
import { getAllowLan } from '../client/Controller';
import { writeTextAsync } from '../shared/Files';
import { findProfile, readListAsync } from '../shared/profiles/Store';
import { readRuntimeInstance } from '../shared/Runtime';
import { homeRuntimeAppearsStarted } from '../features/home/HomeRunControls';
import { publishWidget, widgetSnapshot } from './DesktopWidgetData';
import { beginWidgetUpdate, publishIfCurrent, widgetEpoch } from './WidgetPublication';

interface WidgetRequest {
  formId: string;
  command: string;
}

let latestRefresh = 0;
let actionPending = false;
let refreshPending = false;
let actions: Promise<void> = Promise.resolve();
let formProcessRecorded = false;

export async function rememberFormProcess(context: common.Context): Promise<void> {
  if (formProcessRecorded) { return; }
  // 运行状态检查原先把主进程外的所有进程都视作可能的 VPN。只排除系统报告的卡片实例。
  const processes = await appManager.getRunningProcessInformation();
  const self = processes.find((info: appManager.ProcessInformation): boolean => info.pid === process.pid);
  if (self && self.processName && self.processName !== context.applicationInfo.name) {
    await writeTextAsync(`${context.filesDir}/desktop-form-process.json`,
      JSON.stringify({ pid: self.pid, name: self.processName }));
    formProcessRecorded = true;
  }
}

export function validWidgetCommand(name: string, command: string): boolean {
  if (name === 'TrafficWidget') { return command === 'refresh'; }
  if (name !== 'QuickWidget' && name !== 'LanWidget') { return false; }
  return command === 'refresh' || command === 'start' || command === 'stop' ||
    (name === 'LanWidget' && (command === 'lanOn' || command === 'lanOff'));
}

export async function refreshDesktopForm(context: common.Context, formId: string, name: string): Promise<void> {
  if (!formId || !validWidgetCommand(name, 'refresh')) { return; }
  const epoch = await widgetEpoch(context.filesDir);
  const data = await widgetSnapshot(context, name === 'LanWidget', name === 'TrafficWidget');
  await publishIfCurrent(context.filesDir, epoch, (): Promise<void> => publishWidget(formId, data));
}

async function updateInstalled(context: common.UIAbilityContext, problem: string = '', sourceId: string = ''): Promise<void> {
  const revision = ++latestRefresh;
  const forms = (await formProvider.getPublishedRunningFormInfos())
    .filter((info: formInfo.RunningFormInfo): boolean => validWidgetCommand(info.formName, 'refresh'));
  if (!forms.length || revision !== latestRefresh) { return; }
  const epoch = await beginWidgetUpdate(context.filesDir);
  if (revision !== latestRefresh) { return; }
  const has = (name: string): boolean => forms.some((info: formInfo.RunningFormInfo): boolean => info.formName === name);
  const data = await widgetSnapshot(context, has('LanWidget'), has('TrafficWidget'), true);
  if (revision !== latestRefresh) { return; }
  const connected = data.state === 'on' || data.state === 'proxy';
  data.problem = problem === 'open' && connected ? '' : problem;
  if (connection.busy) { data.state = 'busy'; data.vpnAction = 'busy'; }
  if (data.problem === 'open') { data.vpnAction = 'open'; }
  await publishIfCurrent(context.filesDir, epoch, async (): Promise<void> => {
    let sourceFailed = false;
    await Promise.all(forms.map(async (info: formInfo.RunningFormInfo): Promise<void> => {
      try { await publishWidget(info.formId, data); }
      catch (_error) {
        if (info.formId === sourceId) { sourceFailed = true; }
        else { hilog.debug(0x0A11, 'DesktopWidget', 'form removed or unavailable'); }
      }
    }));
    if (sourceFailed) { throw new Error('来源卡片更新失败'); }
  }, true);
}

export function syncDesktopWidgets(context: common.UIAbilityContext): void {
  if (actionPending) { refreshPending = true; return; }
  updateInstalled(context).catch((): void => hilog.debug(0x0A11, 'DesktopWidget', 'update unavailable'));
}

async function applyWidgetRequest(context: common.UIAbilityContext, request: WidgetRequest): Promise<string> {
  connection.restoreForWidget(context);
  const running = await connection.recheck(context);
  if (request.command === 'refresh') { return ''; }
  const started = homeRuntimeAppearsStarted(connection.intent, connection.forward, connection.listenersOpen,
    connection.tunAttached, connection.vpnCreated, connection.hostState);
  if (request.command === 'stop') {
    if (started) { await connection.disconnect(context); }
  } else if (request.command === 'start') {
    if (started) { return ''; }
    const list = await readListAsync(context.filesDir);
    if (!findProfile(list, list.current) || (!running && !await readRuntimeInstance(context.filesDir))) {
      return 'open';
    }
    await connection.connect(context);
  } else {
    const allow = request.command === 'lanOn';
    const current = running ? await getAllowLan(context.filesDir) : connection.allowLan;
    if (current !== allow) { await connection.changeAllowLan(allow); }
  }
  return '';
}

function showWidgetRetry(formId: string): Promise<void> {
  return formProvider.updateForm(formId, formBindingData.createFormBindingData({
    state: 'unknown', vpnAction: 'refresh', canShare: 'no', lan: 'unknown', endpoint: '',
    uploaded: '', downloaded: '', total: '', stamp: '', problem: 'retry'
  }));
}

async function runWidgetAction(context: common.UIAbilityContext, request: WidgetRequest): Promise<void> {
  const form = await formProvider.getPublishedRunningFormInfoById(request.formId);
  if (!validWidgetCommand(form.formName, request.command)) { return; }
  actionPending = true;
  ++latestRefresh;
  let problem = '';
  try {
    if (request.command !== 'refresh') {
      await formProvider.updateForm(request.formId, formBindingData.createFormBindingData({
        vpnAction: 'busy', canShare: 'no', problem: ''
      }));
    }
    problem = await applyWidgetRequest(context, request)
      .catch((): string => request.command === 'start' ? 'open' : 'retry');
    await updateInstalled(context, problem, request.formId);
  } catch (_error) {
    await showWidgetRetry(request.formId);
  } finally {
    try {
      while (refreshPending) {
        refreshPending = false;
        await updateInstalled(context, problem === 'open' ? problem : '', request.formId)
          .catch((): Promise<void> => showWidgetRetry(request.formId));
      }
    } finally { actionPending = false; }
  }
}

export function handleWidgetAction(context: common.UIAbilityContext, payload: string): void {
  let request: WidgetRequest;
  try { request = JSON.parse(payload) as WidgetRequest; } catch (_error) { return; }
  if (!request || typeof request.formId !== 'string' || typeof request.command !== 'string') { return; }
  actions = actions.then((): Promise<void> => runWidgetAction(context, request))
    .catch((): void => hilog.debug(0x0A11, 'DesktopWidget', 'form unavailable'));
}
