import { Want } from '@kit.AbilityKit';
import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { refreshDesktopForm, rememberFormProcess } from '../pages/DesktopWidgets';

export default class DesktopFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId = String(want.parameters?.[formInfo.FormParam.IDENTITY_KEY] ?? '');
    const name = String(want.parameters?.[formInfo.FormParam.NAME_KEY] ?? '');
    this.refresh(formId, name);
    return formBindingData.createFormBindingData({ formId: formId });
  }

  onUpdateForm(formId: string): void {
    formProvider.getPublishedRunningFormInfoById(formId)
      .then((info: formInfo.RunningFormInfo): void => this.refresh(formId, info.formName))
      .catch((): void => hilog.debug(0x0A11, 'DesktopWidget', 'form unavailable'));
  }

  private refresh(formId: string, name: string): void {
    rememberFormProcess(this.context)
      .catch((): void => hilog.debug(0x0A11, 'DesktopWidget', 'process identity unavailable'))
      .then((): Promise<void> => refreshDesktopForm(this.context, formId, name))
      .catch((): void => hilog.debug(0x0A11, 'DesktopWidget', 'form update unavailable'));
  }
}
