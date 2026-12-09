import { AppStorageV2 } from '@kit.ArkUI';

/** 主窗口沉浸式布局后的避让区域与软键盘高度，px。由 EntryAbility 随窗口变化更新。 */
@ObservedV2
export class WindowInsets {
  @Trace top: number = 0;
  @Trace bottom: number = 0;
  @Trace keyboard: number = 0;
}

/** 计算短输入半模态的底部内边距（vp）：收起键盘时按常规底部留白，弹起时在键盘上方保持与顶部一致的完整间距。 */
export function sheetKeyboardBottom(ui: UIContext, insets: WindowInsets, restingBottom: number = 28,
  keyboardGap: number = 20): number {
  if (insets.keyboard <= 0) {
    return restingBottom;
  }
  return ui.px2vp(insets.keyboard) + keyboardGap;
}

export function windowInsets(): WindowInsets {
  return AppStorageV2.connect(WindowInsets, () => new WindowInsets())!;
}
