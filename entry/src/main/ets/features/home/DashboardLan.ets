import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { common } from '@kit.AbilityKit';
import { connection, Connection } from '../../client/Connection';
import { DASHBOARD_CARD } from '../../components/Theme';
import { DashboardCardHeader } from './DashboardCardHeader';
import { copyText } from './DashboardCopy';
import { dashboardSettings, DashboardSettings } from './DashboardSettings';
import { LanNetwork, lanNetwork } from '../../client/LanAddress';

@ComponentV2
export struct DashboardLan {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Param motionEnabled: boolean = false;
  @Param routeRevision: string = '';
  @Local conn: Connection = connection;
  @Local settings: DashboardSettings = dashboardSettings;
  @Local network?: LanNetwork = undefined;
  @Local failed: boolean = false;
  private generation: number = 0;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.refresh();
  }

  aboutToDisappear(): void {
    this.generation++;
  }

  @Monitor('visible', 'conn.state', 'routeRevision')
  sync(): void {
    this.refresh();
  }

  private async refresh(): Promise<void> {
    const generation = ++this.generation;
    if (!this.visible) {
      return;
    }
    this.failed = false;
    try {
      const network = await lanNetwork();
      if (generation === this.generation) {
        this.network = network;
      }
    } catch (e) {
      if (generation === this.generation) {
        this.failed = true;
      }
    }
  }

  private address(): ResourceStr {
    // 隐藏 IP 开关同时遮蔽内网 IP；刷新失败时保留已有的内网地址。
    if (this.settings.hideIp) {
      return '*****';
    }
    if (this.network !== undefined) {
      return this.network.address || $r('app.string.no_network');
    }
    return this.failed ? $r('app.string.dash_lan_failed') : '';
  }

  private networkName(): ResourceStr {
    if (this.failed) {
      return $r('app.string.dash_retry');
    }
    if (this.network?.bearer === 'wifi') {
      return this.network.ssid === '' ? 'Wi-Fi' : `Wi-Fi · ${this.network.ssid}`;
    }
    if (this.network?.bearer === 'ethernet') {
      return $r('app.string.dash_lan_ethernet');
    }
    return this.network?.bearer === 'cellular' ? $r('app.string.dash_lan_cellular') : '—';
  }

  private tap(): void {
    if (!this.interactive) {
      return;
    }
    if (this.failed) {
      this.refresh();
    } else if (!this.settings.hideIp && this.network !== undefined && this.network.address !== '') {
      copyText(this.getUIContext(), this.network.address);
    }
  }

  build() {
    Column() {
      DashboardCardHeader({ title: $r('app.string.card_lan_ip'), glyph: 'devices' })
      Row({ space: 12 }) {
        Column() {
          if (this.network === undefined && !this.failed && !this.settings.hideIp) {
            Row() {
              Row()
                .width(148)
                .height(18)
                .borderRadius(4)
                .backgroundColor(this.appStyle.palette.track)
                .opacity(0.55)
            }
            .width('100%')
            .height(24)
            .alignItems(VerticalAlign.Center)
          } else {
            Text(this.address())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(19)
              .minFontSize(14)
              .maxFontSize(19)
              .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
              .lineHeight(24)
              .height(24)
              .width('100%')
              .fontWeight(600)
              .letterSpacing(-0.2)
              .fontFeature('"tnum" on')
              .fontColor(this.failed && this.network === undefined && !this.settings.hideIp ?
                $r('app.color.status_error') : $r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          Text(this.networkName())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .lineHeight(18)
            .height(18)
            .width('100%')
            .fontColor(this.failed ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 3 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        // 右侧 IPv6 状态胶囊：整行布局下与地址并排，完整展示 Wi-Fi 名称且高度紧凑。
        Row({ space: 5 }) {
          Row()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.network?.ipv6 ? $r('app.color.success_foreground') : $r('sys.color.font_tertiary'))
            .animation({ duration: this.motionEnabled ? 200 : 0, curve: Curve.EaseOut })
          Text(this.network?.ipv6 ? $r('app.string.dash_lan_ipv6') : $r('app.string.dash_lan_no_ipv6'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(16)
            .height(16)
            .fontWeight(600)
            .fontColor(this.network?.ipv6 ? $r('app.color.success_foreground') : $r('sys.color.font_tertiary'))
            .maxLines(1)
        }
        .height(26)
        .padding({ left: 10, right: 10 })
        .borderRadius(13)
        .backgroundColor(this.network?.ipv6 ? $r('app.color.success_soft') : this.appStyle.palette.tileBackground)
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 12 })
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .accessibilityDescription($r('app.string.dash_copy_address'))
    .onClick((): void => { this.tap(); })
  }
}
