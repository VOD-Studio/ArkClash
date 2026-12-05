import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { common } from '@kit.AbilityKit';
import { connection, Connection } from '../../client/Connection';
import { DASHBOARD_CARD } from '../../components/Theme';
import { DashboardCardHeader } from './DashboardCardHeader';
import { copyText } from './DashboardCopy';
import { LanNetwork, lanNetwork } from './LanAddress';

@ComponentV2
export struct DashboardLan {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Param motionEnabled: boolean = false;
  @Param routeRevision: string = '';
  @Local conn: Connection = connection;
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
    // 刷新失败时保留已有的内网地址，只在首次读取失败时在地址位显示错误。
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
    } else if (this.network !== undefined && this.network.address !== '') {
      copyText(this.getUIContext(), this.network.address);
    }
  }

  build() {
    Column() {
      DashboardCardHeader({ title: $r('app.string.card_lan_ip'), glyph: 'devices' })
      if (this.network === undefined && !this.failed) {
        Row() {
          Row()
            .width('70%')
            .height(18)
            .borderRadius(4)
            .backgroundColor(this.appStyle.palette.track)
            .opacity(0.55)
        }
        .width('100%')
        .height(22)
        .alignItems(VerticalAlign.Center)
        .margin({ top: 12 })
      } else {
        Text(this.address())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(17.5)
          .minFontSize(13)
          .maxFontSize(17.5)
          .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
          .lineHeight(22)
          .height(22)
          .width('100%')
          .fontWeight(600)
          .fontFeature('"tnum" on')
          .fontColor(this.failed && this.network === undefined ? $r('app.color.status_error') :
            $r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 12 })
      }
      Text(this.networkName())
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12.5)
        .lineHeight(17)
        .height(17)
        .width('100%')
        .fontColor(this.failed ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 2 })
      Row({ space: 5 }) {
        Row()
          .width(6)
          .height(6)
          .borderRadius(3)
          .backgroundColor(this.network?.ipv6 ? $r('sys.color.font_secondary') : $r('sys.color.font_tertiary'))
          .animation({ duration: this.motionEnabled ? 200 : 0, curve: Curve.EaseOut })
        Text(this.network?.ipv6 ? $r('app.string.dash_lan_ipv6') : $r('app.string.dash_lan_no_ipv6'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12.5)
          .lineHeight(17)
          .height(17)
          .fontWeight(600)
          .fontColor(this.network?.ipv6 ? $r('sys.color.font_secondary') : $r('sys.color.font_tertiary'))
          .maxLines(1)
      }
      .height(17)
      .margin({ top: 10 })
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .accessibilityDescription($r('app.string.dash_copy_address'))
    .onClick((): void => { this.tap(); })
  }
}
