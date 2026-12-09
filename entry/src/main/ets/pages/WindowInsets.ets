import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { windowInsets } from '../components/WindowInsets';

const DOMAIN = 0x0A11;
const TAG = 'WindowInsets';

/**
 * 同步并监听主窗口的沉浸式布局与系统避让区。
 * 自由多窗（PC 或平板自由窗口）自带窗口标题栏且无状态栏/手势条，关闭全屏布局并清零避让，
 * 避免上下留白或退出自由多窗时状态栏与内容重叠。
 */
export function observeWindowInsets(win: window.Window): () => void {
  const insets = windowInsets();
  let freeWindow = false;
  let detached = false;

  const readAvoidAreas = (): void => {
    if (detached) { return; }
    if (freeWindow) {
      insets.top = 0;
      insets.bottom = 0;
      return;
    }
    try {
      insets.top = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height;
      insets.bottom = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'read avoid area failed: %{public}s', JSON.stringify(e));
    }
  };

  const applyFreeWindow = (enabled: boolean): void => {
    if (detached) { return; }
    freeWindow = enabled;
    readAvoidAreas();
    win.setWindowLayoutFullScreen(!enabled).then((): void => {
      readAvoidAreas();
    }).catch((e: Error): void => {
      hilog.warn(DOMAIN, TAG, 'setWindowLayoutFullScreen(%{public}s) failed: %{public}s',
        String(!enabled), e.message);
    });
  };

  const onAvoidAreaChange = (): void => { readAvoidAreas(); };
  const onWindowStatusChange = (): void => { readAvoidAreas(); };
  const onKeyboardHeightChange = (height: number): void => {
    if (!detached) {
      insets.keyboard = Math.max(0, height);
    }
  };

  try {
    freeWindow = win.isInFreeWindowMode();
  } catch (_e) {
    freeWindow = false;
  }
  applyFreeWindow(freeWindow);

  try {
    win.on('avoidAreaChange', onAvoidAreaChange);
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'listen avoidAreaChange failed: %{public}s', JSON.stringify(e));
  }
  try {
    win.on('freeWindowModeChange', applyFreeWindow);
  } catch (_e) {
    // 非自由多窗设备不支持该事件时保持默认全屏避让。
  }
  try {
    win.on('windowStatusChange', onWindowStatusChange);
  } catch (_e) {
  }
  try {
    win.on('keyboardHeightChange', onKeyboardHeightChange);
  } catch (_e) {
  }

  return (): void => {
    detached = true;
    insets.keyboard = 0;
    try { win.off('avoidAreaChange', onAvoidAreaChange); } catch (_e) {}
    try { win.off('freeWindowModeChange', applyFreeWindow); } catch (_e) {}
    try { win.off('windowStatusChange', onWindowStatusChange); } catch (_e) {}
    try { win.off('keyboardHeightChange', onKeyboardHeightChange); } catch (_e) {}
  };
}
