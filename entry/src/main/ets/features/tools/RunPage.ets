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
  @Local private disconnectButtonSaving: boolean = false;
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

  private async changeDisconnectButton(isOn: boolean): Promise<void> {
    if (this.disconnectButtonSaving || isOn === this.keep.disconnectButton) {
      return;
    }
    this.disconnectButtonSaving = true;
    try {
      await this.keep.setDisconnectButton(isOn);
    } catch (_error) {
      this.toast($r('app.string.network_save_failed'));
    } finally {
      this.disconnectButtonSaving = false;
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

  private keepStateText(): ResourceStr {
    if (this.keep.permissionMissing) {
      return $r('app.string.run_keep_state_pending_auth');
    }
    switch (this.keep.state) {
      case 'active': return $r('app.string.run_keep_state_active');
      case 'idle': return $r('app.string.run_keep_state_idle');
      case 'suspended': return $r('app.string.network_keep_alive_suspended');
      case 'stopped': return $r('app.string.network_keep_alive_stopped');
      case 'removed': return $r('app.string.network_keep_alive_removed');
      case 'failed': return $r('app.string.network_keep_alive_failed');
      default: return $r('app.string.run_keep_state_idle');
    }
  }

  private keepStateDot(): ResourceColor {
    if (this.keep.permissionMissing) {
      return $r('app.color.status_error');
    }
    switch (this.keep.state) {
      case 'active': return $r('app.color.status_connected');
      case 'idle': return $r('app.color.status_idle');
      case 'suspended': return $r('app.color.warning');
      default: return $r('app.color.status_error');
    }
  }

  private canRetryKeep(): boolean {
    const wantsConnection = this.conn.connected || this.conn.intent === 'started';
    return this.keep.enabled && !this.keep.permissionMissing && wantsConnection &&
      (this.keep.state === 'suspended' || this.keep.state === 'stopped' ||
        this.keep.state === 'removed' || this.keep.state === 'failed');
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

  // 用微缩系统实景预览替代大段说明文字，直观展示当前保活方式在系统里的形态。
  @Builder
  KeepPreview() {
    Column() {
      Column({ space: 8 }) {
        if (this.keep.channel === 'taskKeeping') {
          Row({ space: 8 }) {
            Stack() {
              Text('A')
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(11)
                .fontWeight(700)
                .fontColor(this.appStyle.palette.onBrand)
            }
            .width(20)
            .height(20)
            .borderRadius(6)
            .backgroundColor(this.appStyle.palette.brand)
            Text('ArkClash')
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontWeight(600)
              .fontColor($r('sys.color.font_primary'))
              .layoutWeight(1)
            Row({ space: 5 }) {
              Circle({ width: 5, height: 5 })
                .fill($r('app.color.status_connected'))
                .strokeWidth(0)
              Text($r('app.string.run_channel_task_keeping'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(11)
                .fontColor($r('sys.color.font_secondary'))
            }
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 10, bottom: 10 })
          .borderRadius(10)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .border({ width: 1, color: this.appStyle.palette.divider })

          Text($r('app.string.run_preview_task_keeping'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(11)
            .fontColor($r('sys.color.font_secondary'))
            .width('100%')
        } else {
          Column({ space: 7 }) {
            Row({ space: 8 }) {
              Stack() {
                Text('A')
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(11)
                  .fontWeight(700)
                  .fontColor(this.appStyle.palette.onBrand)
              }
              .width(20)
              .height(20)
              .borderRadius(6)
              .backgroundColor(this.appStyle.palette.brand)
              Text('ArkClash')
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12)
                .fontWeight(600)
                .fontColor($r('sys.color.font_primary'))
                .layoutWeight(1)
              Text('↑1.2M ↓36M')
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(10)
                .fontColor($r('sys.color.font_secondary'))
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Stack({ alignContent: Alignment.Start }) {
              Row()
                .width('100%')
                .height(3)
                .borderRadius(1.5)
                .backgroundColor(this.appStyle.palette.track)
              Row()
                .width('42%')
                .height(3)
                .borderRadius(1.5)
                .backgroundColor(this.appStyle.palette.brand)
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 9 })
          .borderRadius(10)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .border({ width: 1, color: this.appStyle.palette.divider })

          Text($r('app.string.run_preview_data_transfer'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(11)
            .fontColor($r('sys.color.font_secondary'))
            .width('100%')
        }
      }
      .width('100%')
      .padding(10)
      .borderRadius(12)
      .backgroundColor(this.appStyle.palette.surfaceBlock)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 2, bottom: 12 })
  }

  @Builder
  StatusRow() {
    Row({ space: 12 }) {
      Text($r('app.string.network_keep_alive_state'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontColor($r('sys.color.font_primary'))
        .layoutWeight(1)
      Row({ space: 10 }) {
        Row({ space: 6 }) {
          Circle({ width: 6, height: 6 })
            .fill(this.keepStateDot())
            .strokeWidth(0)
          Text(this.keepStateText())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(14)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(VerticalAlign.Center)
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
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16 })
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
      this.Rule()
      this.StatusRow()
      if (this.keep.needsNotification) {
        this.Rule()
        RunToggleRow({
          label: $r('app.string.run_keep_disconnect_button'),
          checked: this.keep.disconnectButton,
          available: !this.disconnectButtonSaving,
          onToggle: (isOn: boolean): void => { this.changeDisconnectButton(isOn); }
        })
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
        if (!this.keep.notificationAllowed) {
          Text($r('app.string.run_permission_notification_hint'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.keep.notificationAllowed) {
        Text($r('app.string.run_permission_granted'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
      } else {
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
          if (this.keep.enabled && this.keep.needsNotification) {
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
