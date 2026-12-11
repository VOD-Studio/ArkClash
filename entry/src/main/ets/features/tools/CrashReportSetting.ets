import { common } from '@kit.AbilityKit';
import { CrashReporting, crashReportingFor } from '../../client/CrashReporting';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, SheetHeader } from '../../components/SheetParts';
import { SymbolIcon } from '../../components/SymbolIcon';
import { PAGE_GUTTER } from '../../components/Theme';
import { SettingsSection } from './SettingsSection';

@ComponentV2
export struct CrashReportSetting {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = false;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private allowed: boolean = false;
  @Local private ready: boolean = false;
  @Local private saving: boolean = false;
  @Local private sheetOpen: boolean = false;
  @Local private entered: boolean = false;
  @Local private sheetError: boolean = false;
  private mounted: boolean = false;
  private reporting?: CrashReporting;

  aboutToAppear(): void {
    this.mounted = true;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const reporting = crashReportingFor(context.filesDir);
    this.reporting = reporting;
    reporting.enabled().then((allowed: boolean): void => {
      if (this.mounted) {
        this.allowed = allowed;
        this.ready = true;
      }
    }).catch((): void => {});
  }

  aboutToDisappear(): void {
    this.mounted = false;
  }

  private tapRow(): void {
    if (!this.ready || this.saving) { return; }
    if (this.allowed) {
      this.save(false);
    } else {
      this.entered = this.reduceMotion;
      this.sheetError = false;
      this.sheetOpen = true;
    }
  }

  private async save(allowed: boolean): Promise<void> {
    const reporting = this.reporting;
    if (this.saving || reporting === undefined) { return; }
    this.saving = true;
    this.sheetError = false;
    try {
      await reporting.setEnabled(allowed);
      if (this.mounted) {
        this.allowed = allowed;
        this.sheetOpen = false;
      }
    } catch (_error) {
      if (this.mounted) {
        if (this.sheetOpen) {
          this.sheetError = true;
        } else if (this.foreground) {
          this.getUIContext().getPromptAction().showToast({ message: $r('app.string.about_crash_save_failed') });
        }
      }
    } finally {
      if (this.mounted) { this.saving = false; }
    }
  }

  @Builder
  ReportRow() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 12 }) {
        Stack() {
          SymbolIcon({
            symbol: $r('sys.symbol.waveform_path_ecg_square'),
            iconSize: 20,
            iconColor: this.appStyle.palette.brand
          })
        }
        .width(40)
        .height(40)
        .borderRadius(14)
        .backgroundColor(this.appStyle.palette.brandSoft)
        .accessibilityLevel('no')

        Column({ space: 3 }) {
          Text($r('app.string.about_crash_toggle'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .lineHeight(22)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text($r('app.string.about_crash_summary'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .lineHeight(18)
            .fontColor($r('sys.color.font_secondary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Toggle({ type: ToggleType.Switch, isOn: this.allowed })
          .selectedColor(this.appStyle.palette.brand)
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
      }
      .width('100%')
      .constraintSize({ minHeight: 72 })
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(0)
    .borderRadius(0)
    .backgroundColor(Color.Transparent)
    .enabled(this.ready && !this.saving && !this.sheetOpen)
    .accessibilityText($r('app.string.about_crash_toggle'))
    .accessibilityRole(AccessibilityRoleType.SWITCH)
    .accessibilityChecked(this.allowed)
    .onClick((): void => this.tapRow())
  }

  @Builder
  ConsentSheet() {
    Scroll() {
      Column({ space: 14 }) {
        SheetHeader({
          icon: $r('sys.symbol.waveform_path_ecg_square'),
          heading: $r('app.string.about_crash_consent'),
          subheading: $r('app.string.about_crash_consent_hint'),
          closable: !this.saving,
          onClose: (): void => { this.sheetOpen = false; }
        })
        Column({ space: 8 }) {
          NoteCard({ icon: $r('sys.symbol.doc_text'), text: $r('app.string.about_crash_payload') })
          NoteCard({ icon: $r('sys.symbol.lock_shield'), text: $r('app.string.about_crash_privacy') })
        }
        .opacity(this.entered ? 1 : 0)
        .translate({ y: this.entered ? 0 : ENTER_OFFSET })
        .animation(enterMotion(!this.reduceMotion, 0))

        if (this.sheetError) {
          NoteCard({
            icon: $r('sys.symbol.info_circle'),
            text: $r('app.string.about_crash_save_failed'),
            error: true
          })
        }
        PrimaryButton({
          label: $r('app.string.about_crash_allow'),
          busy: this.saving,
          onPress: (): void => { this.save(true); }
        })
      }
      .width('100%')
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 24, bottom: 24 })
    }
    .scrollBar(BarState.Off)
    .onAppear((): void => { this.entered = true; })
  }

  build() {
    Column() {
      SettingsSection({ rows: (): void => this.ReportRow() })
    }
    .width('100%')
    .bindSheet($$this.sheetOpen, this.ConsentSheet, {
      height: SheetSize.FIT_CONTENT,
      preferType: SheetType.BOTTOM,
      showClose: false,
      systemMaterial: this.appStyle.sheetMaterial(),
      backgroundColor: this.appStyle.palette.cardBackground,
      onWillDismiss: (action: DismissSheetAction): void => { if (!this.saving) { action.dismiss(); } }
    })
  }
}
