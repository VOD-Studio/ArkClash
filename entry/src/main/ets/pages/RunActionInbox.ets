import { Want } from '@kit.AbilityKit';
import { APP_ACTION_DISCONNECT, APP_ACTION_PARAM } from '../shared/Runtime';

/** 由 EntryAbility 接收、交给首页消费的一次性运行动作（例如通知栏断开按钮）。 */
@ObservedV2
export class RunActionInbox {
  @Trace disconnectSeq: number = 0;
  private consumedDisconnectSeq: number = 0;

  offerWant(want: Want): void {
    if (want.parameters?.[APP_ACTION_PARAM] === APP_ACTION_DISCONNECT) {
      ++this.disconnectSeq;
    }
  }

  takeDisconnect(): boolean {
    if (this.disconnectSeq <= this.consumedDisconnectSeq) {
      return false;
    }
    this.consumedDisconnectSeq = this.disconnectSeq;
    return true;
  }
}
