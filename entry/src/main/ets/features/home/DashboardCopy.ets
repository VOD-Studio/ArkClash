import { pasteboard } from '@kit.BasicServicesKit';

/** 首页卡片点按复制：成功后用 Toast 说明复制了什么。 */
export async function copyText(ui: UIContext, text: string): Promise<void> {
  try {
    await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
    ui.getPromptAction().showToast({ message: $r('app.string.dash_copied_value', text) });
  } catch (e) {
    ui.getPromptAction().showToast({ message: $r('app.string.dash_copy_failed') });
  }
}
