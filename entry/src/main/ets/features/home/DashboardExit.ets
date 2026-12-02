import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { connection, Connection } from '../../client/Connection';
import { exitIpProbe, ExitIpProbe } from '../../client/ExitIp';
import { DASHBOARD_CARD } from '../../components/Theme';
import { DashboardCardHeader } from './DashboardCardHeader';
import { dashboardSettings, DashboardSettings } from './DashboardSettings';
import { DashboardExitDetails } from './DashboardExitDetails';
import { DashboardIpQuality } from './DashboardIpQuality';

/** 出口卡：当前出口 IP、归属和类型质量；点开看详情和重新检测。探测由首屏统一驱动。 */
@ComponentV2
export struct DashboardExit {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Local conn: Connection = connection;
  @Local settings: DashboardSettings = dashboardSettings;
  @Local probe: ExitIpProbe = exitIpProbe;
  @Local details: boolean = false;
  private appeared: boolean = false;
  private refreshGeneration: number = 0;

  aboutToAppear(): void {
    this.appeared = true;
  }

  aboutToDisappear(): void {
    this.appeared = false;
    this.refreshGeneration++;
  }

  @Monitor('visible')
  hideDetails(): void {
    if (!this.visible) { this.details = false; }
  }

  private address(): ResourceStr {
    if (this.settings.hideIp) {
      return '*****';
    }
    if (this.probe.result !== undefined) {
      return this.probe.result.ip;
    }
    return this.probe.busy ? $r('app.string.exit_ip_loading') : $r('app.string.dash_exit_failed');
  }

  private origin(): string {
    const result = this.probe.result;
    if (result === undefined) { return '—'; }
    const owner = result.org || result.asn;
    return [result.country, owner].filter((part: string): boolean => part !== '').join(' · ') || '—';
  }

  private showError(message: ResourceStr): void {
    if (this.appeared && this.visible) {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 4000 });
    }
  }

  private async refresh(): Promise<void> {
    if (!this.appeared || !this.visible || !this.interactive || this.conn.busy || this.probe.busy) {
      return;
    }
    const generation = ++this.refreshGeneration;
    await this.probe.refresh();
    if (generation !== this.refreshGeneration) {
      return;
    }
    if (this.probe.failed) {
      this.showError(this.probe.failure === 'capacity' ? $r('app.string.dash_probe_busy') :
        this.probe.failure === 'routeChanged' ? $r('app.string.dash_probe_changed') :
        $r('app.string.dash_exit_failed'));
    } else if (this.probe.qualityFailed) {
      this.showError($r('app.string.dash_ip_quality_failed'));
    }
  }

  @Builder
  Details() {
    DashboardExitDetails({ visible: this.visible && this.details, onRefresh: (): void => { this.refresh(); } })
  }

  build() {
    Column() {
      DashboardCardHeader({ title: $r('app.string.card_exit'), glyph: 'locate', chevron: true })
      if (this.probe.result === undefined && !this.probe.failed && !this.settings.hideIp) {
        Row()
          .width('64%')
          .height(18)
          .borderRadius(4)
          .backgroundColor(this.appStyle.palette.track)
          .opacity(0.55)
          .margin({ top: 14, bottom: 2 })
      } else {
        Text(this.address())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(17.5)
          .minFontSize(14)
          .maxFontSize(17.5)
          .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
          .lineHeight(22)
          .height(22)
          .width('100%')
          .fontWeight(600)
          .fontFeature('"tnum" on')
          .fontColor(this.probe.failed && this.probe.result === undefined ? $r('app.color.status_error') :
            $r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 12 })
      }
      Text(this.origin())
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12.5)
        .lineHeight(17)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 2 })
      DashboardIpQuality({ quality: this.probe.quality,
        busy: this.probe.quality === undefined && (this.probe.busy || this.probe.qualityBusy || this.conn.busy) })
        .margin({ top: 10 })
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .onClick((): void => { if (this.interactive) { this.details = true; } })
    .bindSheet($$this.details, this.Details, {
      title: { title: $r('app.string.dash_exit_details') }, detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      systemMaterial: this.appStyle.sheetMaterial(), showClose: true
    })
  }
}
