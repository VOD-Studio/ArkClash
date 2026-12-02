import { common } from '@kit.AbilityKit';
import { BackgroundKeep, backgroundKeep } from '../../client/BackgroundKeep';
import { Connection, connection } from '../../client/Connection';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { DestinationTitle } from '../../components/DestinationTitle';
import { ScrollDestination } from '../../components/ScrollDestination';
import { PAGE_GUTTER } from '../../components/Theme';
import { SettingsSection } from './SettingsSection';

@ComponentV2
export struct RunPage {
  @Param foreground: boolean = true;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private keep: BackgroundKeep = backgroundKeep;
  @Local private autoConnectSaving: boolean = false;
  @Local private keepSaving: boolean = false;
  @Local private requestingNotification: boolean = false;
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

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.tools_run') })
  }

  @Builder
  Rule() {
    Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
  }

  @Builder
  StartupRows() {
    RunToggleRow({
      label: $r('app.string.run_auto_connect'),
      checked: this.conn.autoConnect,
      available: !this.autoConnectSaving,
      onToggle: (isOn: boolean): void => { this.changeAutoConnect(isOn); }
    })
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
  BackgroundRows() {
    RunToggleRow({
      label: $r('app.string.run_keep_alive'),
      checked: this.keep.enabled,
      available: !this.keepSaving,
      onToggle: (isOn: boolean): void => { this.changeKeep(isOn); }
    })
    if (this.keep.enabled) {
      this.KeepPreview()
      if (this.hasKeepIssue()) {
        this.Rule()
        this.IssueRow()
      }
    }
  }

  @Builder
  PermissionRows() {
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text($r('app.string.run_permission_notification'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontColor($r('sys.color.font_primary'))
        Text($r('app.string.run_permission_notification_hint'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Button({ type: ButtonType.Capsule, stateEffect: true }) {
        if (this.requestingNotification) {
          LoadingProgress()
            .width(16)
            .height(16)
            .color(this.appStyle.palette.onBrand)
        } else {
          Text($r('app.string.run_permission_authorize'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.appStyle.palette.onBrand)
        }
      }
      .height(32)
      .padding({ left: 16, right: 16 })
      .backgroundColor(this.appStyle.palette.brand)
      .enabled(!this.requestingNotification)
      .onClick((): void => { this.authorizeNotification(); })
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
  }

  build() {
    ScrollDestination({
      heading: (): void => this.HeaderTitle(),
      pageShown: (): void => {
        this.active = true;
        this.keep.foreground();
      },
      pageHidden: (): void => { this.active = false; }
    }) {
      Scroll() {
        Column({ space: 16 }) {
          SettingsSection({
            rows: (): void => this.StartupRows()
          })
          SettingsSection({
            heading: $r('app.string.network_background'),
            rows: (): void => this.BackgroundRows()
          })
          // 仅在缺少通知权限时展示引导授权入口，已允许时不额外占位。
          if (this.keep.permissionMissing) {
            SettingsSection({
              heading: $r('app.string.run_permissions'),
              rows: (): void => this.PermissionRows()
            })
          }
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 16, bottom: 24 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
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
        .accessibilityText(this.label)
        .selectedColor(this.appStyle.palette.brand)
        .enabled(this.available)
        .onChange((isOn: boolean): void => this.onToggle(isOn))
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16 })
  }
}
