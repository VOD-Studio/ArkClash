import { adaptiveSheet } from '../../components/WindowInsets';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { UIContext } from '@kit.ArkUI';
import { formatBytes, formatDateTime } from '../../components/Format';
import { SheetIconButton } from '../../components/SheetParts';
import {
  COMPACT_TITLE_LINE_HEIGHT, COMPACT_TITLE_SIZE, HEADER_GAP, PAGE_GUTTER, SHEET_HEADER_TOP
} from '../../components/Theme';
import { contextMenuOptions } from '../../components/HeaderMenu';
import { errorString } from '../../shared/profiles/Errors';
import { describeError } from './ProfileErrors';
import { ProfileDraft } from './ProfileDraft';
import { ProfileFilterPicker } from './ProfileFilterPicker';
import { ProfileIconPicker } from './ProfileIconPicker';
import { ProfileEdit, ProfileStore } from './Profiles';
import { ProfileAgeKeyField } from './ProfileAgeKeyField';
import { ProfileSheetHeader } from './ProfileSheetHeader';
import { SourceEditorExtraAction, YamlCodeEditor, YamlCodeEditorController } from './YamlCodeEditor';
import { SymbolIcon } from '../../components/SymbolIcon';

const YAML_EXTRA_ACTIONS: SourceEditorExtraAction[] = [
  { key: 'filter', icon: $r('sys.symbol.slider_horizontal_2'), label: $r('app.string.proxy_filter_insert') },
  { key: 'icon', icon: $r('sys.symbol.picture'), label: $r('app.string.icon_set_choose_icon') }
];

export function confirmProfileEditorDismiss(context: UIContext, draft: ProfileDraft | undefined,
  dismiss: () => void): void {
  if (draft === undefined) { dismiss(); return; }
  if (draft.saving) { return; }
  if (!draft.dirty()) { dismiss(); return; }
  let choice: 'save' | 'discard' | undefined = undefined;
  context.showActionSheet({
    title: $r('app.string.profile_unsaved_title'), message: $r('app.string.profile_unsaved_message'),
    alignment: DialogAlignment.Bottom, systemMaterial: appAppearance.sheetMaterial(), autoCancel: true,
    sheets: [
      { title: $r('app.string.action_save'), action: (): void => { choice = 'save'; } },
      { title: $r('app.string.profile_discard'), action: (): void => { choice = 'discard'; } }
    ],
    confirm: { value: $r('app.string.profile_keep_editing'), defaultFocus: true, action: (): void => {} },
    onWillDismiss: (action: DismissDialogAction): void => action.dismiss(),
    onDidDisappear: (): void => {
      if (choice === 'discard') { dismiss(); }
      if (choice === 'save') {
        draft.save?.().then((saved: boolean): void => { if (saved) { dismiss(); } });
      }
    }
  });
}

@ComponentV2
export struct ProfileEditor {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require store: ProfileStore;
  @Param @Require draft: ProfileDraft;
  @Param @Require visible: boolean;
  @Event onSaved: () => void = (): void => {};
  @Event onClose: () => void = (): void => {};
  @Local sourceShown: boolean = false;
  @Local private sourcePanel: 'text' | 'filter' | 'icon' = 'text';
  @Local sourceText: string = '';
  @Local sourceOriginal: string = '';
  @Local private sourceDirty: boolean = false;
  @Local private sourceError: ResourceStr = '';
  @Local loadingSource: boolean = false;
  @Local validating: boolean = false;
  @Local private sourceLineCount: number = 0;
  @Local private sourceByteSize: number = 0;
  private yamlController: YamlCodeEditorController = new YamlCodeEditorController();
  private cancelAutoUpdateChoice: (() => void) | undefined = undefined;
  private appeared: boolean = false;
  private pendingFailure: string | undefined = undefined;

  aboutToAppear(): void {
    this.appeared = true;
    this.draft.save = (): Promise<boolean> => this.save();
    this.consumeFailure();
  }
  aboutToDisappear(): void {
    this.appeared = false;
    this.pendingFailure = undefined;
    this.draft.save = undefined;
    this.cancelAutoUpdateChoice?.();
  }

  private toast(message: ResourceStr): void {
    if (this.appeared && this.visible) { this.getUIContext().getPromptAction().showToast({ message: message }); }
  }

  private reportFailure(failure: string): void {
    this.draft.error = failure;
    if (!this.appeared) { return; }
    this.pendingFailure = failure;
    this.consumeFailure();
  }

  @Monitor('visible')
  consumeFailure(): void {
    const failure = this.pendingFailure;
    if (!this.appeared || !this.visible || failure === undefined) { return; }
    this.toast(describeError(failure));
    this.pendingFailure = undefined;
  }

  private async openSource(): Promise<void> {
    if (this.loadingSource) { return; }
    this.loadingSource = true;
    this.draft.error = '';
    try {
      const text = this.draft.content ?? await this.store.source(this.draft.id);
      if (!this.appeared) { return; }
      this.sourceText = text;
      this.sourceOriginal = this.sourceText;
      this.sourceDirty = false;
      this.sourceError = '';
      this.yamlController.setFallback(text);
      this.sourcePanel = 'text';
      this.sourceShown = true;
    } catch (e) { this.reportFailure(errorString(e as Object)); }
    finally { this.loadingSource = false; }
  }

  private async pickSource(): Promise<void> {
    if (this.loadingSource) { return; }
    this.loadingSource = true;
    try {
      const text = await this.store.pickSource();
      if (text !== undefined) {
        const original = this.draft.content ?? await this.store.source(this.draft.id);
        if (!this.appeared) { return; }
        this.sourceOriginal = original;
        this.sourceText = text;
        this.sourceDirty = text !== original;
        this.sourceError = '';
        this.yamlController.setFallback(text);
        this.sourcePanel = 'text';
        this.sourceShown = true;
      }
    } catch (e) { this.reportFailure(errorString(e as Object)); }
    finally { this.loadingSource = false; }
  }

  private async openSourceTool(panel: 'filter' | 'icon'): Promise<void> {
    if (this.validating) { return; }
    try {
      this.sourceText = await this.yamlController.readText();
    } catch (_error) {
      // 读取失败时沿用已有文本，避免阻断选择面板。
    }
    if (this.appeared) { this.sourcePanel = panel; }
  }

  private applyToolUpdate(updated: string): void {
    this.sourceText = updated;
    this.sourceDirty = updated !== this.sourceOriginal;
    this.sourceError = '';
    this.sourcePanel = 'text';
    this.yamlController.replaceText(updated).catch((): void => {});
  }

  private async saveSource(): Promise<boolean> {
    if (this.validating) { return false; }
    this.validating = true;
    this.sourceError = '';
    try {
      const text = await this.yamlController.readText();
      if (!this.appeared) { return false; }
      this.sourceText = text;
      const failure = await this.store.validateSource(text);
      if (failure !== undefined) {
        this.sourceError = describeError(failure);
        this.reportFailure(failure);
        return false;
      }
      if (!this.appeared) { return false; }
      if (text !== this.sourceOriginal) { this.draft.content = text; }
      this.sourceOriginal = text;
      this.sourceDirty = false;
      this.sourceShown = false;
      return true;
    } catch (e) {
      const code = errorString(e as Object);
      this.sourceError = describeError(code);
      this.reportFailure(code);
      return false;
    } finally {
      this.validating = false;
    }
  }

  private closeSource(dismiss: () => void): void {
    if (this.sourcePanel !== 'text') {
      this.sourcePanel = 'text';
      return;
    }
    if (this.validating) { return; }
    if (!this.sourceDirty && this.sourceText === this.sourceOriginal) { dismiss(); return; }
    let choice: 'save' | 'discard' | undefined = undefined;
    this.getUIContext().showActionSheet({
      title: $r('app.string.profile_unsaved_title'), message: $r('app.string.profile_unsaved_message'),
      alignment: DialogAlignment.Bottom, systemMaterial: this.appStyle.sheetMaterial(), autoCancel: true,
      sheets: [
        { title: $r('app.string.action_save'), action: (): void => { choice = 'save'; } },
        { title: $r('app.string.profile_discard'), action: (): void => { choice = 'discard'; } }
      ],
      confirm: { value: $r('app.string.profile_keep_editing'), defaultFocus: true, action: (): void => {} },
      onWillDismiss: (action: DismissDialogAction): void => action.dismiss(),
      onDidDisappear: (): void => {
        if (choice === 'discard') { dismiss(); }
        if (choice === 'save') {
          this.saveSource().then((saved: boolean): void => { if (saved) { dismiss(); } });
        }
      }
    });
  }

  private async save(): Promise<boolean> {
    if (this.draft.saving) { return false; }
    this.draft.saving = true;
    this.draft.error = '';
    try {
      if (this.draft.content !== undefined && this.draft.subscription && this.draft.autoUpdate) {
        const disabled = await this.askDisableAutoUpdate();
        if (disabled === undefined) { return false; }
        this.draft.autoUpdate = !disabled;
      }
      const edit: ProfileEdit = { name: this.draft.name, url: this.draft.link, ageSecretKey: this.draft.ageSecretKey,
        autoUpdate: this.draft.autoUpdate, intervalMinutes: Number(this.draft.interval),
        content: this.draft.content, baseContentRevision: this.draft.baseContentRevision,
        baseName: this.draft.baseName, baseUrl: this.draft.baseLink, baseAgeSecretKey: this.draft.baseAgeSecretKey };
      const failure = await this.store.edit(this.draft.id, edit);
      if (failure !== undefined) {
        this.reportFailure(failure);
        if (failure === 'metadata_saved') { this.draft.saved(); }
        return false;
      }
      this.draft.saved();
      this.toast($r('app.string.profile_saved_toast'));
      if (this.appeared) { this.onSaved(); }
      return true;
    } catch (e) {
      this.reportFailure(errorString(e as Object));
      return false;
    } finally { this.draft.saving = false; }
  }

  private askDisableAutoUpdate(): Promise<boolean | undefined> {
    return new Promise<boolean | undefined>((resolve: (disabled: boolean | undefined) => void): void => {
      let settled = false;
      const finish = (disabled: boolean | undefined): void => {
        if (settled) { return; }
        settled = true;
        this.cancelAutoUpdateChoice = undefined;
        resolve(disabled);
      };
      this.cancelAutoUpdateChoice = (): void => finish(undefined);
      this.getUIContext().showActionSheet({
        title: $r('app.string.profile_source_title'), message: $r('app.string.profile_manual_auto_update'),
        alignment: DialogAlignment.Bottom, systemMaterial: this.appStyle.sheetMaterial(), autoCancel: true,
        sheets: [
          { title: $r('app.string.profile_keep_auto_update'), action: (): void => finish(false) },
          { title: $r('app.string.profile_disable_auto_update'), action: (): void => finish(true) }
        ],
        confirm: { value: $r('app.string.action_cancel'), defaultFocus: true,
          action: (): void => finish(undefined) },
        cancel: (): void => finish(undefined),
        onWillDismiss: (action: DismissDialogAction): void => { finish(undefined); action.dismiss(); },
        onDidDisappear: (): void => finish(undefined)
      });
    });
  }

  @Builder
  SourceEditorHeader() {
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text($r('app.string.profile_source_title'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(COMPACT_TITLE_SIZE)
          .lineHeight(COMPACT_TITLE_LINE_HEIGHT)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.draft.name !== '' || this.sourceLineCount > 0) {
          Row({ space: 5 }) {
            if (this.draft.name !== '') {
              Text(this.draft.name)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12.5)
                .lineHeight(17)
                .fontColor($r('sys.color.font_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
            }
            if (this.draft.name !== '' && this.sourceLineCount > 0) {
              Text('·')
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12.5)
                .lineHeight(17)
                .fontColor($r('sys.color.font_tertiary'))
                .flexShrink(0)
            }
            if (this.sourceLineCount > 0) {
              Text($r('app.string.source_viewer_meta', `${this.sourceLineCount}`, formatBytes(this.sourceByteSize)))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12.5)
                .lineHeight(17)
                .fontFeature('"tnum" on')
                .fontColor($r('sys.color.font_secondary'))
                .maxLines(1)
                .flexShrink(0)
            }
          }
          .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Row({ space: HEADER_GAP }) {
        SheetIconButton({
          icon: $r('sys.symbol.checkmark'),
          iconColor: this.appStyle.palette.brand,
          label: $r('app.string.action_save'),
          available: !this.validating,
          busy: this.validating,
          onPress: (): void => { this.saveSource(); }
        })
        SheetIconButton({
          icon: $r('sys.symbol.xmark'),
          label: $r('app.string.action_close'),
          available: !this.validating,
          onPress: (): void => this.closeSource((): void => { this.sourceShown = false; })
        })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: SHEET_HEADER_TOP, bottom: 10 })
  }

  @Builder
  SourceEditor() {
    Column() {
      if (this.sourcePanel === 'filter') {
        ProfileFilterPicker({ sourceText: this.sourceText,
          onApply: (updated: string): void => this.applyToolUpdate(updated),
          onClose: (): void => { this.sourcePanel = 'text'; } })
      } else if (this.sourcePanel === 'icon') {
        ProfileIconPicker({ sourceText: this.sourceText,
          onApply: (updated: string): void => this.applyToolUpdate(updated),
          onClose: (): void => { this.sourcePanel = 'text'; } })
      }
      Column() {
        this.SourceEditorHeader()
        if (this.sourceError !== '') {
          Text(this.sourceError)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .lineHeight(18)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 8 })
        }
        YamlCodeEditor({
          initialText: this.sourceText,
          readOnly: false,
          editorEnabled: !this.validating,
          foreground: this.visible && this.sourceShown,
          showMeta: false,
          extraActions: YAML_EXTRA_ACTIONS,
          controller: this.yamlController,
          onDirtyChange: (dirty: boolean): void => {
            this.sourceDirty = dirty || this.sourceText !== this.sourceOriginal;
            if (dirty && this.sourceError !== '') { this.sourceError = ''; }
          },
          onExtraAction: (key: string): void => {
            if (key === 'filter' || key === 'icon') {
              this.openSourceTool(key);
            }
          },
          onMetaChange: (lines: number, bytes: number): void => {
            this.sourceLineCount = lines;
            this.sourceByteSize = bytes;
          }
        })
      }
      .width('100%')
      .layoutWeight(1)
      .visibility(this.sourcePanel === 'text' ? Visibility.Visible : Visibility.None)
    }
    .height('100%')
  }

  @Builder
  FileMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.action_edit') })
        .onClick((): void => { this.openSource(); })
      MenuItem({ content: $r('app.string.profile_upload_source') })
        .onClick((): void => { this.pickSource(); })
    }
  }

  build() {
    Column() {
      ProfileSheetHeader({ titleText: $r('app.string.edit_profile_title'), saving: this.draft.saving,
        canSave: !this.loadingSource, onSave: (): void => { this.save(); }, onClose: (): void => this.onClose() })
      Scroll() {
        Column({ space: 24 }) {
          Column() {
            Row({ space: 16 }) {
              Text($r('app.string.field_name')).fontFamily(this.appStyle.fontFamily).fontSize(17).lineHeight(22).fontColor($r('sys.color.font_primary'))
              TextInput({ text: this.draft.name, placeholder: $r('app.string.profile_field_required') })
                .fontFamily(this.appStyle.fontFamily)
                .maxLength(64).fontSize(17).height(56).layoutWeight(1).textAlign(TextAlign.End).padding(0)
                .fontColor($r('sys.color.font_primary')).backgroundColor(Color.Transparent)
                .enterKeyType(EnterKeyType.Next)
                .onChange((text: string): void => { this.draft.name = text; })
            }
            .padding({ left: 16, right: 16 }).width('100%')
            if (this.draft.subscription) {
              Row().height(0.5).width('100%').backgroundColor(this.appStyle.palette.divider).margin({ left: 16, right: 14 })
              Row({ space: 16 }) {
                Text($r('app.string.field_link')).fontFamily(this.appStyle.fontFamily).fontSize(17).lineHeight(22).fontColor($r('sys.color.font_primary'))
                TextInput({ text: this.draft.link, placeholder: $r('app.string.profile_field_required') })
                  .fontFamily(this.appStyle.fontFamily)
                  .maxLength(2048).fontSize(17).height(56).layoutWeight(1).textAlign(TextAlign.End).padding(0)
                  .fontColor($r('sys.color.font_primary')).backgroundColor(Color.Transparent)
                  .enterKeyType(EnterKeyType.Next)
                  .onChange((text: string): void => { this.draft.link = text; })
              }
              .padding({ left: 16, right: 16 }).width('100%')
              Row().height(0.5).width('100%').backgroundColor(this.appStyle.palette.divider)
                .margin({ left: 16, right: 14 })
              ProfileAgeKeyField({ secretKey: this.draft.ageSecretKey,
                onKeyChange: (text: string): void => { this.draft.ageSecretKey = text; } })
            }
          }
          .backgroundColor(this.appStyle.palette.cardBackground)
          .borderRadius(24).clip(true)
          if (this.draft.subscription) {
            Column() {
              Row({ space: 16 }) {
                Text($r('app.string.field_auto_update')).fontFamily(this.appStyle.fontFamily).fontSize(17).lineHeight(22).layoutWeight(1)
                  .fontColor($r('sys.color.font_primary'))
                Toggle({ type: ToggleType.Switch, isOn: this.draft.autoUpdate })
                  .selectedColor(this.appStyle.palette.brand)
                  .onChange((enabled: boolean): void => { this.draft.autoUpdate = enabled; })
              }
              .height(56).padding({ left: 16, right: 16 }).width('100%')
              if (this.draft.autoUpdate) {
                Row().height(0.5).width('100%').backgroundColor(this.appStyle.palette.divider).margin({ left: 16, right: 14 })
                Row({ space: 16 }) {
                  Text($r('app.string.profile_update_interval')).fontFamily(this.appStyle.fontFamily).fontSize(17).lineHeight(22).fontColor($r('sys.color.font_primary'))
                  Row({ space: 4 }) {
                    TextInput({ text: this.draft.interval, placeholder: $r('app.string.profile_field_required') })
                      .fontFamily(this.appStyle.fontFamily)
                      .type(InputType.Number).fontSize(17).height(56).layoutWeight(1).textAlign(TextAlign.End).padding(0)
                      .fontColor($r('sys.color.font_primary')).backgroundColor(Color.Transparent)
                      .onChange((text: string): void => { this.draft.interval = text; })
                    Text($r('app.string.profile_minutes')).fontFamily(this.appStyle.fontFamily).fontSize(15).lineHeight(20).fontColor($r('sys.color.font_secondary'))
                  }
                  .layoutWeight(1)
                }
                .padding({ left: 16, right: 16 }).width('100%')
              }
            }
            .backgroundColor(this.appStyle.palette.cardBackground)
            .borderRadius(24).clip(true)
          }
          Row({ space: 8 }) {
            Column({ space: 4 }) {
              Text($r('app.string.profile_source_title')).fontFamily(this.appStyle.fontFamily).fontSize(17).lineHeight(22).fontColor($r('sys.color.font_primary'))
              if (this.draft.content !== undefined) {
                Text($r('app.string.profile_source_draft')).fontFamily(this.appStyle.fontFamily).fontSize(13).lineHeight(18).fontColor($r('sys.color.font_secondary'))
              } else if ((this.store.find(this.draft.id)?.updatedAt ?? 0) > 0) {
                Text($r('app.string.profile_updated', formatDateTime(this.store.find(this.draft.id)?.updatedAt ?? 0)))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(13).lineHeight(18)
                  .fontColor($r('sys.color.font_secondary'))
              }
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
            if (this.loadingSource) {
              LoadingProgress().width(20).height(20).color(this.appStyle.palette.brand)
            } else {
              SymbolIcon({ symbol: $r('sys.symbol.chevron_right'), iconSize: 16, iconColor: $r('sys.color.font_secondary') })
            }
          }
          .width('100%').padding({ left: 16, right: 16, top: 10, bottom: 10 })
          .constraintSize({ minHeight: 56 })
          .backgroundColor(this.appStyle.palette.cardBackground).borderRadius(24)
          .enabled(!this.loadingSource)
          .onClick((): void => { this.openSource(); })
          .bindContextMenu(this.FileMenu(), ResponseType.LongPress, contextMenuOptions(undefined, undefined, 24))
        }
        .enabled(!this.draft.saving)
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 12, bottom: 16 })
        .width('100%')
        .bindSheet($$this.sourceShown, this.SourceEditor(), adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.LARGE, systemMaterial: this.appStyle.sheetMaterial(), showClose: false, dragBar: false,
          keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
          onWillDismiss: (action: DismissSheetAction): void => this.closeSource((): void => action.dismiss())
        }))
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off)
      .align(Alignment.TopStart)
    }
    .width('100%').height('100%')
  }
}
