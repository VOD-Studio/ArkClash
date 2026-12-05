import { UIAbility } from '@kit.AbilityKit';
import { rpc } from '@kit.IPCKit';
import { handleWidgetAction } from '../pages/DesktopWidgets';

class WidgetReply implements rpc.Parcelable {
  marshalling(parcel: rpc.MessageSequence): boolean { parcel.writeInt(0); return true; }
  unmarshalling(parcel: rpc.MessageSequence): boolean { parcel.readInt(); return true; }
}

// 入口 Ability 还接收其他应用的导入链接。桌面启停留在独立、未导出的组件里。
export default class WidgetActionAbility extends UIAbility {
  onCreate(): void {
    this.callee.on('desktopWidget', (data: rpc.MessageSequence): WidgetReply => {
      handleWidgetAction(this.context, data.readString());
      return new WidgetReply();
    });
  }

  onDestroy(): void {
    this.callee.off('desktopWidget');
  }
}
