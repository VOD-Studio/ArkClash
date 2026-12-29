import { common } from '@kit.AbilityKit';
import { MitmSettings, saveMitmSettings } from '../../client/MitmSettings';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { adaptiveSheet } from '../../components/WindowInsets';
import { MitmConfigSectionKind, MitmConfigSheet } from './MitmConfigSheets';
import { MitmDomainDraft, MitmDomainsSheet } from './MitmDomainsSheet';
import { mitmErrorText } from './MitmLabels';

export type MitmEditKind = 'domains' | MitmConfigSectionKind;

@ObservedV2
export class MitmEditor {
  @Trace visible: boolean = false;
  @Trace saving: boolean = false;
  @Trace issue: ResourceStr = '';
  @Trace kind: MitmEditKind = 'domains';
  @Trace initial?: MitmSettings;
  @Trace domains?: MitmDomainDraft;

  open(kind: MitmEditKind, settings: MitmSettings): void {
    if (this.visible || this.saving) { return; }
    // 异步刷新可替换页面的 settings，编辑和提交始终使用打开时的同一份快照。
    this.kind = kind;
    this.initial = settings;
    this.domains = kind === 'domains' ? new MitmDomainDraft(settings) : undefined;
    this.issue = '';
    this.visible = true;
  }
}

@ComponentV2
export struct MitmEditorHost {
  @Param @Require editor: MitmEditor;
  @Param reduceMotion: boolean = true;
  @Event onSaved: (settings: MitmSettings) => void = (_settings: MitmSettings): void => {};
  @Local private appStyle: AppearanceState = appAppearance;

  private async save(next: MitmSettings): Promise<void> {
    const editor = this.editor;
    if (editor.saving || !editor.visible || editor.initial === undefined) { return; }
    editor.saving = true;
    editor.issue = '';
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const saved = await saveMitmSettings(ctx, editor.domains?.revision ?? editor.initial.revision, next);
      editor.visible = false;
      this.onSaved(saved);
    } catch (error) {
      editor.issue = mitmErrorText((error as Error).message);
    } finally {
      editor.saving = false;
    }
  }

  @Builder
  Sheet() {
    if (this.editor.domains !== undefined) {
      MitmDomainsSheet({
        draft: this.editor.domains, saving: this.editor.saving, issue: this.editor.issue,
        reduceMotion: this.reduceMotion,
        onSave: (next: MitmSettings): void => { this.save(next); },
        onClose: (): void => { this.editor.visible = false; }
      })
    } else if (this.editor.kind !== 'domains' && this.editor.initial !== undefined) {
      MitmConfigSheet({
        kind: this.editor.kind, initial: this.editor.initial, saving: this.editor.saving,
        issue: this.editor.issue, reduceMotion: this.reduceMotion,
        onSave: (next: MitmSettings): void => { this.save(next); },
        onClose: (): void => { this.editor.visible = false; }
      })
    }
  }

  build() {
    Column().bindSheet($$this.editor.visible, this.Sheet, adaptiveSheet({
      scrollSizeMode: ScrollSizeMode.CONTINUOUS,
      height: SheetSize.LARGE,
      dragBar: false,
      showClose: false,
      keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
      systemMaterial: this.appStyle.sheetMaterial(),
      onWillDismiss: (action: DismissSheetAction): void => {
        if (this.editor.saving) { return; }
        const draft = this.editor.domains;
        if (draft !== undefined && draft.isDirty()) {
          draft.confirmDiscard = true;
          return;
        }
        action.dismiss();
      },
      onDisappear: (): void => {
        this.editor.initial = undefined;
        this.editor.domains = undefined;
      }
    }, true))
  }
}
