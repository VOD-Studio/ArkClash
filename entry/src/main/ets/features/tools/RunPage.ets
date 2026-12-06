import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { BackgroundKeep, backgroundKeep } from '../../client/BackgroundKeep';
import { Connection, connection } from '../../client/Connection';
import { TrustedWifiState, trustedWifiState, normalizeWifiSsid } from '../../client/TrustedWifi';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { DestinationTitle } from '../../components/DestinationTitle';
import { InlineExpand } from '../../components/InlineExpand';
import { ScrollDestination } from '../../components/ScrollDestination';
import { uiResourceText } from '../../components/ResourceText';
import { PAGE_GUTTER } from '../../components/Theme';
import { SettingsSection } from './SettingsSection';
import { SymbolIcon } from '../../components/SymbolIcon';

type RunSheetKind = 'none' | 'addWifi' | 'removeWifi';

@ComponentV2
export struct RunPage {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = false;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private keep: BackgroundKeep = backgroundKeep;
  @Local private trustedWifi: TrustedWifiState = trustedWifiState;
  @Local private autoConnectSaving: boolean = false;
  @Local private keepSaving: boolean = false;
  @Local private onDemandSaving: boolean = false;
  @Local private requestingNotification: boolean = false;
  @Local private sheetOpen: boolean = false;
  @Local private sheetKind: RunSheetKind = 'none';
  @Local private wifiDraft: string = '';
  @Local private removingSsid: string = '';
  private active: boolean = false;

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(message: ResourceStr): void {
    if (this.active && this.foreground) {
      this.getUIContext().getPromptAction().showToast({ message: message });
    }
  }

  private async changeAutoConnect(isOn: boolean): Promise<void> {
    if (this.autoConnectSaving || isOn === this.conn.autoConnect) {
      return;
    }
    this.autoConnectSaving = true;
    try {
      await this.conn.setAutoConnect(isOn);
    } catch (_error) {
      this.toast($r('app.string.network_save_failed'));
    } finally {
      this.autoConnectSaving = false;
    }
  }

  private async changeKeep(isOn: boolean): Promise<void> {
    if (this.keepSaving || isOn === this.keep.enabled) {
      return;
    }
    this.keepSaving = true;
    try {
      await this.keep.setEnabled(this.context(), isOn);
    } catch (_error) {
      this.toast($r('app.string.network_save_failed'));
    } finally {
      this.keepSaving = false;
    }
  }

  private async changeTrustedWifi(isOn: boolean): Promise<void> {
    if (this.onDemandSaving || isOn === this.trustedWifi.enabled) {
      return;
    }
    this.onDemandSaving = true;
    try {
      await this.trustedWifi.setEnabled(isOn);
      if (isOn && !this.keep.enabled) {
        await this.keep.setEnabled(this.context(), true);
        this.toast($r('app.string.run_trusted_wifi_keep_enabled'));
      }
    } catch (_error) {
      this.toast($r('app.string.network_save_failed'));
    } finally {
      this.onDemandSaving = false;
    }
  }

  private async authorizeNotification(): Promise<void> {
    if (this.requestingNotification || this.keep.notificationAllowed) {
      return;
    }
    this.requestingNotification = true;
    try {
      const granted = await this.keep.requestNotificationPermission(this.context());
      if (!granted) {
        this.toast($r('app.string.network_keep_alive_notification'));
      }
    } finally {
      this.requestingNotification = false;
    }
  }

  private openAddWifi(): void {
    this.wifiDraft = '';
    this.sheetKind = 'addWifi';
    this.sheetOpen = true;
    this.trustedWifi.refreshCurrent().catch((): void => {});
    this.trustedWifi.refreshNearby().catch((): void => {});
  }

  private openRemoveWifi(ssid: string): void {
    this.removingSsid = ssid;
    this.sheetKind = 'removeWifi';
    this.sheetOpen = true;
  }

  private async submitWifi(raw: string): Promise<void> {
    const clean = normalizeWifiSsid(raw);
    if (clean === '') {
      return;
    }
    if (this.trustedWifi.ssids.includes(clean)) {
      this.toast($r('app.string.run_trusted_wifi_duplicate'));
      return;
    }
    try {
      const added = await this.trustedWifi.addSsid(clean);
      if (added) {
        this.sheetOpen = false;
        this.toast($r('app.string.run_trusted_wifi_added'));
      }
    } catch (_error) {
      this.toast($r('app.string.network_save_failed'));
    }
  }

  private async confirmRemoveWifi(): Promise<void> {
    const target = this.removingSsid;
    this.sheetOpen = false;
    if (target === '') {
      return;
    }
    try {
      await this.trustedWifi.removeSsid(target);
      this.toast($r('app.string.run_trusted_wifi_removed'));
    } catch (_error) {
      this.toast($r('app.string.network_save_failed'));
    }
  }

  private suggestedSsids(): string[] {
    const candidates: string[] = [];
    if (this.trustedWifi.currentSsid !== '' && !this.trustedWifi.ssids.includes(this.trustedWifi.currentSsid)) {
      candidates.push(this.trustedWifi.currentSsid);
    }
    for (const ssid of this.trustedWifi.nearbySsids) {
      if (!this.trustedWifi.ssids.includes(ssid) && !candidates.includes(ssid)) {
        candidates.push(ssid);
      }
      if (candidates.length >= 6) {
        break;
      }
    }
    return candidates;
  }

  private hasKeepIssue(): boolean {
    if (!this.keep.enabled || this.keep.permissionMissing) {
      return false;
    }
    return this.keep.state === 'suspended' || this.keep.state === 'stopped' ||
      this.keep.state === 'removed' || this.keep.state === 'failed';
  }

  private keepIssueText(): ResourceStr {
    switch (this.keep.state) {
      case 'suspended': return $r('app.string.network_keep_alive_suspended');
      case 'stopped': return $r('app.string.network_keep_alive_stopped');
      case 'removed': return $r('app.string.network_keep_alive_removed');
      default: return $r('app.string.network_keep_alive_failed');
    }
  }

  private keepIssueDot(): ResourceColor {
    return this.keep.state === 'suspended' ? $r('app.color.warning') : $r('app.color.status_error');
  }

  private canRetryKeep(): boolean {
    const wantsConnection = this.conn.connected || this.conn.intent === 'started';
    return this.hasKeepIssue() && wantsConnection;
  }

  private previewProgress(): number {
    const active = this.keep.state === 'active';
    const text = this.keep.lastTrafficText;
    const progress = this.keep.lastProgress;
    return active && text !== '' ? progress : 42;
  }

  private previewTraffic(): ResourceStr {
    const active = this.keep.state === 'active';
    const text = this.keep.lastTrafficText;
    return active && text !== '' ? text : $r('app.string.keep_notification_text', '1.2 MB', '36 MB');
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.tools_run') })
  }

  @Builder
  Rule() {
    Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
  }

  // 仅在保活任务被系统暂停、停止或拒绝时展示异常说明与重试入口；正常态不额外占行。
  @Builder
  IssueRow() {
    Row({ space: 12 }) {
      Row({ space: 8 }) {
        Circle({ width: 6, height: 6 })
          .fill(this.keepIssueDot())
          .strokeWidth(0)
        Text(this.keepIssueText())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
          .layoutWeight(1)
      }
      .alignItems(VerticalAlign.Center)
      .layoutWeight(1)
      if (this.canRetryKeep()) {
        Text($r('app.string.run_keep_retry_inline'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.appStyle.palette.brand)
          .padding({ left: 4, top: 8, bottom: 8 })
          .onClick((): void => { this.keep.retry(); })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 52 })
    .padding({ left: 16, right: 16 })
  }

  // 按实机 HarmonyOS 系统实况窗样式渲染预览（左图标、中标题与流量、右环形进度），运行时同步真实数据。
  @Builder
  KeepPreview() {
    Column() {
      Column() {
        if (this.keep.channel === 'taskKeeping') {
          Row({ space: 12 }) {
            Image($r('app.media.startIcon'))
              .width(38)
              .height(38)
              .borderRadius(10)
            Column({ space: 2 }) {
              Text($r('app.string.app_title'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
              Text($r('app.string.run_channel_task_keeping'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
                .maxLines(1)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ left: 14, right: 14, top: 14, bottom: 14 })
          .borderRadius(22)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .border({ width: 1, color: this.appStyle.palette.divider })
        } else {
          Row({ space: 12 }) {
            Image($r('app.media.startIcon'))
              .width(38)
              .height(38)
              .borderRadius(10)
            Column({ space: 2 }) {
              Text($r('app.string.keep_notification_title'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.previewTraffic())
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
                .fontFeature('"tnum" on')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Progress({ value: this.previewProgress(), total: 100, type: ProgressType.Ring })
              .width(38)
              .height(38)
              .style({ strokeWidth: 5 })
              .color(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.track)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ left: 14, right: 14, top: 14, bottom: 14 })
          .borderRadius(22)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .border({ width: 1, color: this.appStyle.palette.divider })
        }
      }
      .width('100%')
      .padding(10)
      .borderRadius(26)
      .backgroundColor(this.appStyle.palette.surfaceBlock)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 2, bottom: 14 })
  }

  @Builder
  ConnectionRows() {
    RunToggleRow({
      label: $r('app.string.run_auto_connect'),
      checked: this.conn.autoConnect,
      available: !this.autoConnectSaving,
      onToggle: (isOn: boolean): void => { this.changeAutoConnect(isOn); }
    })
    this.Rule()
    RunToggleRow({
      label: $r('app.string.run_keep_alive'),
      checked: this.keep.enabled,
      available: !this.keepSaving,
      onToggle: (isOn: boolean): void => { this.changeKeep(isOn); }
    })
    InlineExpand({
      expanded: this.keep.enabled,
      reduceMotion: this.reduceMotion,
      content: (): void => this.KeepExpandedBody()
    })
  }

  @Builder
  KeepExpandedBody() {
    this.KeepPreview()
    if (this.hasKeepIssue()) {
      this.Rule()
      this.IssueRow()
    }
  }

  @Builder
  TrustedWifiRows() {
    ForEach(this.trustedWifi.ssids, (ssid: string) => {
      this.Rule()
      Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
        Row({ space: 12 }) {
          SymbolIcon({ symbol: $r('sys.symbol.wifi'), iconSize: 20, iconColor: $r('sys.color.icon_secondary') })
          Column({ space: 2 }) {
            Text(ssid)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(16)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            if (ssid === this.trustedWifi.currentSsid) {
              Text($r('app.string.run_trusted_wifi_current'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12)
                .fontColor(this.appStyle.palette.brand)
                .maxLines(1)
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .constraintSize({ minHeight: 54 })
        .padding({ left: 16, right: 16, top: 8, bottom: 8 })
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding(0)
      .borderRadius(0)
      .backgroundColor(Color.Transparent)
      .onClick((): void => { this.openRemoveWifi(ssid); })
    }, (ssid: string): string => ssid)

    this.Rule()
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 12 }) {
        SymbolIcon({ symbol: $r('sys.symbol.plus'), iconSize: 20, iconColor: this.appStyle.palette.brand })
        Text($r('app.string.run_trusted_wifi_add'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.appStyle.palette.brand)
          .layoutWeight(1)
          .textAlign(TextAlign.Start)
      }
      .width('100%')
      .constraintSize({ minHeight: 54 })
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(0)
    .borderRadius(0)
    .backgroundColor(Color.Transparent)
    .onClick((): void => { this.openAddWifi(); })
  }

  @Builder
  OnDemandRows() {
    RunToggleRow({
      label: $r('app.string.run_trusted_wifi_toggle'),
      checked: this.trustedWifi.enabled,
      available: !this.onDemandSaving,
      onToggle: (isOn: boolean): void => { this.changeTrustedWifi(isOn); }
    })
    InlineExpand({
      expanded: this.trustedWifi.enabled,
      reduceMotion: this.reduceMotion,
      content: (): void => this.TrustedWifiRows()
    })
  }

  @Builder
  PermissionRows() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 12 }) {
        SymbolIcon({ symbol: $r('sys.symbol.checkmark_shield'), iconSize: 20, iconColor: $r('sys.color.icon_secondary') })
        Column({ space: 2 }) {
          Text($r('app.string.run_permission_notification'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .fontColor($r('sys.color.font_primary'))
          if (!this.keep.notificationAllowed) {
            Text($r('app.string.run_permission_notification_hint'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.requestingNotification) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(this.appStyle.palette.brand)
        } else {
          Row({ space: 6 }) {
            Circle({ width: 7, height: 7 })
              .fill(this.keep.notificationAllowed ? $r('app.color.status_connected') : $r('app.color.warning'))
              .strokeWidth(0)
            Text(this.keep.notificationAllowed ? $r('app.string.run_permission_allowed') : $r('app.string.run_permission_pending'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontColor($r('sys.color.font_secondary'))
            if (!this.keep.notificationAllowed) {
              SymbolIcon({ symbol: $r('sys.symbol.chevron_right'), iconSize: 14, iconColor: $r('sys.color.icon_secondary') })
            }
          }
          .alignItems(VerticalAlign.Center)
        }
      }
      .width('100%')
      .constraintSize({ minHeight: 56 })
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(0)
    .borderRadius(0)
    .backgroundColor(Color.Transparent)
    .enabled(!this.keep.notificationAllowed && !this.requestingNotification)
    .onClick((): void => { this.authorizeNotification(); })
  }

  @Builder
  SheetBody() {
    if (this.sheetKind === 'addWifi') {
      Column({ space: 14 }) {
        Text($r('app.string.run_trusted_wifi_add_title'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(19)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .width('100%')

        TextInput({ text: this.wifiDraft, placeholder: $r('app.string.run_trusted_wifi_placeholder') })
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15)
          .height(46)
          .borderRadius(12)
          .backgroundColor(this.appStyle.palette.surfaceBlock)
          .onChange((value: string): void => { this.wifiDraft = value; })
          .onSubmit((): void => { this.submitWifi(this.wifiDraft); })

        if (this.suggestedSsids().length > 0) {
          Column({ space: 8 }) {
            Text($r('app.string.run_trusted_wifi_nearby'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontWeight(600)
              .fontColor($r('sys.color.font_secondary'))
              .width('100%')
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
              ForEach(this.suggestedSsids(), (ssid: string) => {
                Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                  Row({ space: 6 }) {
                    SymbolIcon({ symbol: $r('sys.symbol.wifi'), iconSize: 13, iconColor: this.appStyle.palette.brand })
                    Text(ssid)
                      .fontFamily(this.appStyle.fontFamily)
                      .fontSize(13)
                      .fontColor($r('sys.color.font_primary'))
                      .maxLines(1)
                  }
                }
                .height(32)
                .padding({ left: 12, right: 12 })
                .backgroundColor(this.appStyle.palette.surfaceBlock)
                .onClick((): void => { this.wifiDraft = ssid; })
              }, (ssid: string): string => ssid)
            }
            .width('100%')
          }
          .width('100%')
        }

        Row({ space: 10 }) {
          Button($r('app.string.theme_cancel'))
            .fontFamily(this.appStyle.fontFamily)
            .layoutWeight(1)
            .constraintSize({ minHeight: 44 })
            .buttonStyle(ButtonStyleMode.NORMAL)
            .onClick((): void => { this.sheetOpen = false; })
          Button($r('app.string.run_trusted_wifi_confirm_add'))
            .fontFamily(this.appStyle.fontFamily)
            .layoutWeight(1)
            .constraintSize({ minHeight: 44 })
            .backgroundColor(this.appStyle.palette.brand)
            .fontColor(this.appStyle.palette.onBrand)
            .enabled(normalizeWifiSsid(this.wifiDraft) !== '')
            .onClick((): void => { this.submitWifi(this.wifiDraft); })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 20, bottom: 28 })
    } else if (this.sheetKind === 'removeWifi') {
      Column({ space: 16 }) {
        Text($r('app.string.run_trusted_wifi_remove_title', this.removingSsid))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(19)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .width('100%')
        Row({ space: 10 }) {
          Button($r('app.string.theme_cancel'))
            .fontFamily(this.appStyle.fontFamily)
            .layoutWeight(1)
            .constraintSize({ minHeight: 44 })
            .buttonStyle(ButtonStyleMode.NORMAL)
            .onClick((): void => { this.sheetOpen = false; })
          Button($r('app.string.run_trusted_wifi_remove_action'))
            .fontFamily(this.appStyle.fontFamily)
            .layoutWeight(1)
            .constraintSize({ minHeight: 44 })
            .role(ButtonRole.ERROR)
            .onClick((): void => { this.confirmRemoveWifi(); })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 20, bottom: 28 })
    }
  }

  build() {
    ScrollDestination({
      heading: (): void => this.HeaderTitle(),
      pageShown: (): void => {
        this.active = true;
        this.keep.foreground();
        this.trustedWifi.refreshCurrent().catch((): void => {});
      },
      pageHidden: (): void => { this.active = false; }
    }) {
      Scroll() {
        Column({ space: 16 }) {
          SettingsSection({
            heading: $r('app.string.run_section_connection'),
            rows: (): void => this.ConnectionRows()
          })
          SettingsSection({
            heading: $r('app.string.run_section_on_demand'),
            rows: (): void => this.OnDemandRows()
          })
          SettingsSection({
            heading: $r('app.string.run_permissions'),
            rows: (): void => this.PermissionRows()
          })
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 16, bottom: 28 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
      .bindSheet($$this.sheetOpen, this.SheetBody, {
        scrollSizeMode: ScrollSizeMode.CONTINUOUS,
        height: SheetSize.FIT_CONTENT,
        preferType: SheetType.BOTTOM,
        showClose: false,
        keyboardAvoidMode: SheetKeyboardAvoidMode.RESIZE_ONLY,
        systemMaterial: this.appStyle.sheetMaterial(),
        backgroundColor: this.appStyle.palette.cardBackground,
        onDisappear: (): void => { this.sheetKind = 'none'; }
      })
    }
  }
}

@ComponentV2
struct RunToggleRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require label: Resource;
  @Param checked: boolean = false;
  @Param available: boolean = true;
  @Event onToggle: (isOn: boolean) => void = (): void => {};

  build() {
    Row({ space: 12 }) {
      Text(this.label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontColor(this.available ? $r('sys.color.font_primary') : $r('sys.color.font_secondary'))
        .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.checked })
        .accessibilityText(uiResourceText(this.getUIContext(), this.label))
        .selectedColor(this.appStyle.palette.brand)
        .enabled(this.available)
        .onChange((isOn: boolean): void => this.onToggle(isOn))
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16 })
  }
}
