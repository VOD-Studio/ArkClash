import BuildProfile from 'BuildProfile';
import { AbilityConstant, common } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hiAppEvent } from '@kit.PerformanceAnalysisKit';
import { EventValue, initEventLog, logEvent } from '../shared/EventLog';
import { removeFile } from '../shared/Files';
import { CrashProcess, FaultFrame, FaultParams } from '../client/CrashReport';
import { CrashReporting } from '../client/CrashReporting';

// 事件日志首批写盘推到首帧之后，冷启动路径上不做文件 I/O。
const EVENT_LOG_DELAY_MS = 1500;
const FAULT_MESSAGE_LIMIT = 200;
const FAULT_FRAME_LIMIT = 3;
// 栈回溯失败时系统把回溯器的提示放进 message，它不是崩溃原因。
const UNWIND_NOTICE = 'Failed to unwind';

function signalName(signo: number): string {
  switch (signo) {
    case 4: return 'SIGILL';
    case 5: return 'SIGTRAP';
    case 6: return 'SIGABRT';
    case 7: return 'SIGBUS';
    case 8: return 'SIGFPE';
    case 11: return 'SIGSEGV';
    case 31: return 'SIGSYS';
    default: return `SIG${signo}`;
  }
}

// 内核库去掉了符号，系统只能按最近的导出符号命名；带上函数内偏移，没有符号时记「库名@pc」，
// 配合内核库 build-id 可用同版本未裁剪的库按 AGENTS.md 的方法符号化。
function nativeFrames(frames: FaultFrame[] | undefined): string {
  if (frames === undefined) {
    return '';
  }
  return frames.slice(0, FAULT_FRAME_LIMIT).map((frame: FaultFrame): string => {
    const symbol = frame.symbol ?? '';
    if (symbol !== '') {
      return frame.offset !== undefined ? `${symbol}+${frame.offset}` : symbol;
    }
    const file = (frame.file ?? '').split('/').pop() ?? '';
    return `${file}@${frame.pc ?? '?'}`;
  }).join(' ← ');
}

// 崩溃栈里第一个属于内核库的帧的 build-id，对应到具体哪一次构建。
function coreBuildId(frames: FaultFrame[] | undefined): string {
  const frame = (frames ?? []).find((item: FaultFrame): boolean =>
    (item.file ?? '').endsWith('/libclash.so') && (item.buildId ?? '') !== '');
  return frame?.buildId ?? '';
}

// 取值与 features/tools/LogEventLabels.ets 的 lastExit 词表一致。
function lastExitName(reason: AbilityConstant.LastExitReason): string {
  switch (reason) {
    case AbilityConstant.LastExitReason.NORMAL: return 'normal';
    case AbilityConstant.LastExitReason.CPP_CRASH: return 'cpp_crash';
    case AbilityConstant.LastExitReason.JS_ERROR: return 'js_error';
    case AbilityConstant.LastExitReason.APP_FREEZE: return 'app_freeze';
    case AbilityConstant.LastExitReason.PERFORMANCE_CONTROL: return 'performance_control';
    case AbilityConstant.LastExitReason.RESOURCE_CONTROL: return 'resource_control';
    case AbilityConstant.LastExitReason.UPGRADE: return 'upgrade';
    case AbilityConstant.LastExitReason.USER_REQUEST: return 'user_request';
    case AbilityConstant.LastExitReason.SIGNAL: return 'signal';
    default: return 'unknown';
  }
}

// 取值与 features/tools/LogEventLabels.ets 的 process 词表一致。
export function faultProcess(params: FaultParams, uiPid: number): CrashProcess {
  const name = params.process_name ?? '';
  if (name.endsWith(':vpn')) {
    return 'vpn';
  }
  if (params.pid === uiPid || (name !== '' && !name.includes(':'))) {
    return 'ui';
  }
  return 'other';
}

/** 系统崩溃 / 冻屏事件转成运行事件：进程、类型、信号或异常、栈顶几帧、存活时长与内存；全文留在系统故障日志里。 */
export function recordFault(eventName: string, params: FaultParams, uiPid: number): void {
  const freeze = eventName === hiAppEvent.event.APP_FREEZE;
  const exception = params.exception;
  const values: Record<string, EventValue> = { 'process': faultProcess(params, uiPid) };
  const type = params.crash_type ?? exception?.name ?? '';
  if (type !== '') {
    values['type'] = type;
  }
  if (params.foreground !== undefined) {
    values['foreground'] = params.foreground;
  }
  let head = exception?.name ?? '';
  const signo = exception?.signal?.signo;
  if (signo !== undefined) {
    head = signalName(signo);
    values['signal'] = `${head}(${exception?.signal?.code ?? 0})`;
    const address = exception?.signal?.address ?? '';
    if (address !== '' && (signo === 7 || signo === 11)) {
      values['address'] = address;
    }
  }
  const frames = nativeFrames(exception?.frames);
  const jsFrame = (exception?.stack ?? '').split('\n').map((line: string): string => line.trim())
    .find((line: string): boolean => line !== '') ?? '';
  if (frames !== '' || jsFrame !== '') {
    values['frame'] = frames !== '' ? frames : jsFrame;
  }
  if ((exception?.thread_name ?? '') !== '') {
    values['thread'] = exception?.thread_name ?? '';
  }
  if (params.process_life_time !== undefined) {
    values['uptime'] = params.process_life_time;
  }
  if (params.memory?.rss !== undefined) {
    values['rss'] = params.memory.rss;
  }
  if ((params.bundle_version ?? '') !== '') {
    values['version'] = params.bundle_version ?? '';
  }
  if ((params.release_type ?? '') !== '') {
    values['release'] = params.release_type ?? '';
  }
  const build = coreBuildId(exception?.frames);
  if (build !== '') {
    values['build'] = build;
  }
  let message = (exception?.message ?? '').slice(0, FAULT_MESSAGE_LIMIT);
  if (message.startsWith(UNWIND_NOTICE)) {
    message = '';
  }
  logEvent(freeze ? 'warning' : 'error', freeze ? 'app_freeze' : 'app_crash', {
    at: params.time, msg: head !== '' && message !== '' ? `${head}: ${message}` : head || message, kv: values
  });
}

// 沙箱里的故障日志累计超过 5 MB 后系统不再写新的；摘要已记下，全文仍在系统 faultlog 目录，可按 AGENTS.md 拉取。
function releaseFaultLogs(params: FaultParams): void {
  for (const path of params.external_log ?? []) {
    fs.unlink(path).catch((): void => {});
  }
}

// 崩溃进程的事件由系统在应用下次启动、观察者注册后补报；界面进程活着时 :vpn 崩溃也会在采集完成后回调。
type FaultConsumer = (freeze: boolean, params: FaultParams, role: CrashProcess) => Promise<void>;

function watchFaults(consume?: FaultConsumer): void {
  const uiPid = process.pid;
  try {
    hiAppEvent.addWatcher({
      name: 'arkclash_faults',
      appEventFilters: [{ domain: hiAppEvent.domain.OS, names: [hiAppEvent.event.APP_CRASH, hiAppEvent.event.APP_FREEZE] }],
      onReceive: (_domain: string, groups: Array<hiAppEvent.AppEventGroup>): void => {
        for (const group of groups) {
          for (const info of group.appEventInfos) {
            const params = info.params as FaultParams;
            recordFault(group.name, params, uiPid);
            if (consume === undefined) {
              releaseFaultLogs(params);
            } else {
              consume(group.name === hiAppEvent.event.APP_FREEZE, params, faultProcess(params, uiPid))
                .catch((): void => {})
                .finally((): void => releaseFaultLogs(params));
            }
          }
        }
      }
    });
  } catch (_error) {
    logEvent('warning', 'fault_watch_failed');
  }
}

export interface AppFaultLifecycle {
  foreground(): void;
  background(): void;
}

/** 界面进程入口调用一次。上次退出原因只对界面进程有效；VPN 进程的异常退出由崩溃事件与宿主取证体现。 */
export function startAppEventLog(context: common.UIAbilityContext, launchParam: AbilityConstant.LaunchParam): AppFaultLifecycle | undefined {
  initEventLog(context.filesDir, 'ui', EVENT_LOG_DELAY_MS);
  const exit = lastExitName(launchParam.lastExitReason);
  logEvent(exit === 'normal' || exit === 'unknown' ? 'info' : 'warning', 'app_launch',
    { msg: launchParam.lastExitMessage ?? '', kv: { 'lastExit': exit } });
  const reporting = BuildProfile.DEBUG ? new CrashReporting(context.filesDir) : undefined;
  if (reporting !== undefined) {
    watchFaults((freeze, params, role): Promise<void> => reporting.fault(freeze, params, role));
  } else {
    watchFaults();
  }
  // 0.6.7 的单条启动失败记录已由事件日志取代。
  removeFile(`${context.filesDir}/last-core-error.json`).catch((): void => {});
  return reporting;
}
