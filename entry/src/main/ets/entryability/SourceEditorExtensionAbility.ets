import { EmbeddedUIExtensionAbility, UIExtensionContentSession, Want } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  clearSourceEditorHostProcess, rememberSourceEditorHostProcess, sourceEditorHostStorage
} from '../pages/SourceEditorHost';

const DOMAIN = 0x0A11;
const TAG = 'SourceEditorExt';
// 关闭编辑器后稍等片刻再结束扩展进程：兼顾连续切换编辑器与彻底归还 Chromium/GPU 内存。
const IDLE_EXIT_DELAY_MS = 350;

export default class SourceEditorExtensionAbility extends EmbeddedUIExtensionAbility {
  private activeSessions: number = 0;
  private exitTimer: number = -1;

  onSessionCreate(want: Want, session: UIExtensionContentSession): void {
    this.cancelScheduledExit();
    this.activeSessions++;
    hilog.info(DOMAIN, TAG, 'session create pid=%{public}d active=%{public}d', process.pid, this.activeSessions);
    rememberSourceEditorHostProcess(this.context).catch((): void => {
      hilog.warn(DOMAIN, TAG, 'process identity record failed');
    });
    session.loadContent('pages/SourceEditorHost', sourceEditorHostStorage(want));
  }

  onSessionDestroy(_session: UIExtensionContentSession): void {
    this.activeSessions = Math.max(0, this.activeSessions - 1);
    hilog.info(DOMAIN, TAG, 'session destroy pid=%{public}d active=%{public}d', process.pid, this.activeSessions);
    if (this.activeSessions === 0) {
      this.scheduleExit();
    }
  }

  onDestroy(): void {
    this.activeSessions = 0;
    this.cancelScheduledExit();
    this.exitHostProcess();
  }

  private cancelScheduledExit(): void {
    if (this.exitTimer !== -1) {
      clearTimeout(this.exitTimer);
      this.exitTimer = -1;
    }
  }

  private scheduleExit(): void {
    this.cancelScheduledExit();
    this.exitTimer = setTimeout((): void => {
      this.exitTimer = -1;
      if (this.activeSessions === 0) {
        this.exitHostProcess();
      }
    }, IDLE_EXIT_DELAY_MS);
  }

  private exitHostProcess(): void {
    clearSourceEditorHostProcess(this.context.filesDir)
      .catch((): void => {})
      .then((): void => {
        if (this.activeSessions === 0) {
          hilog.info(DOMAIN, TAG, 'exiting isolated editor process pid=%{public}d', process.pid);
          new process.ProcessManager().exit(0);
        }
      });
  }
}
