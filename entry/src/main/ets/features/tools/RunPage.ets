import { common } from '@kit.AbilityKit';
import { BackgroundKeep, backgroundKeep } from '../../client/BackgroundKeep';
import { Connection, connection } from '../../client/Connection';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { DestinationTitle } from '../../components/DestinationTitle';
import { ListRow } from '../../components/ListRow';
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
    } catch (error) {
      this.toast((error as Error).message === 'keep_notification_disabled' ?
        $r('app.string.network_keep_alive_notification') : $r('app.string.network_save_failed'));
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

  private keepChannelText(): ResourceStr {
    return this.keep.channel === 'taskKeeping' ?
      $r('app.string.run_channel_task_keeping') : $r('app.string.run_channel_data_transfer');
  }

  private keepFooterText(): ResourceStr {
    return this.keep.channel === 'taskKeeping' ?
      $r('app.string.run_keep_footer_task_keeping') : $r('app.string.network_keep_alive_footer');
  }

  private keepStateText(): ResourceStr {
    switch (this.keep.state) {
      case 'active': return $r('app.string.run_keep_state_active');
      case 'idle': return $r('app.string.run_keep_state_idle');
      case 'suspended': return $r('app.string.network_keep_alive_suspended');
      case 'stopped': return $r('app.string.network_keep_alive_stopped');
      case 'removed': return $r('app.string.network_keep_alive_removed');
      case 'failed': return $r('app.string.network_keep_alive_failed');
      default: return '';
    }
  }

  private canRetryKeep(): boolean {
    const wantsConnection = this.conn.connected || this.conn.intent === 'started';
    return this.keep.enabled && wantsConnection &&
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

  @Builder
  BackgroundRows() {
    RunToggleRow({
      label: $r('app.string.run_keep_alive'),
      checked: this.keep.enabled,
      available: !this.keepSaving,
      onToggle: (isOn: boolean): void => { this.changeKeep(isOn); }
    })
    if (this.keep.enabled) {
      this.Rule()
      ListRow({
        title: $r('app.string.run_keep_channel'),
        value: this.keepChannelText(),
        chevron: false
      })
      if (this.keepStateText() !== '') {
        this.Rule()
        ListRow({
          title: $r('app.string.network_keep_alive_state'),
          value: this.keepStateText(),
          chevron: false
        })
      }
      if (this.canRetryKeep()) {
        this.Rule()
        ListRow({
          title: $r('app.string.run_keep_retry'),
          onTap: (): void => { this.keep.retry(); }
        })
      }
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
    ListRow({
      title: $r('app.string.run_permission_notification'),
      value: this.keep.notificationAllowed ?
        $r('app.string.run_permission_granted') : $r('app.string.run_permission_denied'),
      chevron: !this.keep.notificationAllowed,
      busy: this.requestingNotification,
      onTap: (): void => { this.authorizeNotification(); }
    })
  }

  build() {
    ScrollDestination({
      heading: (): void => this.HeaderTitle(),
      pageShown: (): void => {
        this.active = true;
        this.keep.refreshNotificationStatus().catch((): void => {});
      },
      pageHidden: (): void => { this.active = false; }
    }) {
      Scroll() {
        Column({ space: 16 }) {
          SettingsSection({
            footer: $r('app.string.run_auto_connect_footer'),
            rows: (): void => this.StartupRows()
          })
          SettingsSection({
            heading: $r('app.string.network_background'),
            footer: this.keepFooterText(),
            rows: (): void => this.BackgroundRows()
          })
          if (this.keep.needsNotification) {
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
