import { AbilityConstant, common } from '@kit.AbilityKit';
import { initEventLog, logEvent } from '../shared/EventLog';
import { removeFile } from '../shared/Files';

// 事件日志首批写盘推到首帧之后，冷启动路径上不做文件 I/O。
const EVENT_LOG_DELAY_MS = 1500;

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

/** 界面进程入口调用一次。上次退出原因只对界面进程有效；VPN 进程的异常退出由宿主取证与恢复事件体现。 */
export function startAppEventLog(context: common.UIAbilityContext, launchParam: AbilityConstant.LaunchParam): void {
  initEventLog(context.filesDir, 'ui', EVENT_LOG_DELAY_MS);
  const exit = lastExitName(launchParam.lastExitReason);
  logEvent(exit === 'normal' || exit === 'unknown' ? 'info' : 'warning', 'app_launch',
    { msg: launchParam.lastExitMessage ?? '', kv: { 'lastExit': exit } });
  // 0.6.7 的单条启动失败记录已由事件日志取代。
  removeFile(`${context.filesDir}/last-core-error.json`).catch((): void => {});
}
