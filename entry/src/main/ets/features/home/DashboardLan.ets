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
    if (this.failed) {
      return $r('app.string.dash_lan_failed');
    }
    if (this.network === undefined) {
      return '';
    }
    return this.network.address || $r('app.string.no_network');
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
        Row()
          .width('70%')
          .height(22)
          .borderRadius(6)
          .backgroundColor(this.appStyle.palette.track)
          .opacity(0.55)
          .margin({ top: 12 })
      } else {
        Text(this.address())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(17.5)
          .minFontSize(13)
          .maxFontSize(17.5)
          .lineHeight(22)
          .fontWeight(600)
          .fontFeature('"tnum" on')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 12 })
      }
      Text(this.networkName())
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12.5)
        .lineHeight(17)
        .fontColor(this.failed ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 2 })
      Row({ space: 5 }) {
        Circle({ width: 6, height: 6 })
          .fill(this.network?.ipv6 ? $r('sys.color.font_secondary') : $r('sys.color.font_tertiary'))
        Text(this.network?.ipv6 ? $r('app.string.dash_lan_ipv6') : $r('app.string.dash_lan_no_ipv6'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12.5)
          .lineHeight(17)
          .fontWeight(600)
          .fontColor(this.network?.ipv6 ? $r('sys.color.font_secondary') : $r('sys.color.font_tertiary'))
          .maxLines(1)
      }
      .margin({ top: 10 })
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .accessibilityDescription($r('app.string.dash_copy_address'))
    .onClick((): void => { this.tap(); })
  }
}
