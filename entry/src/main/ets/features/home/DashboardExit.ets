import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { pasteboard } from '@kit.BasicServicesKit';
import { connection, Connection } from '../../client/Connection';
import { exitIpProbe, ExitIpProbe } from '../../client/ExitIp';
import { DASHBOARD_CARD } from '../../components/Theme';
import { DashboardCardHeader } from './DashboardCardHeader';
import { dashboardSettings, DashboardSettings } from './DashboardSettings';
import { DashboardExitDetails } from './DashboardExitDetails';
import { DashboardIpQuality } from './DashboardIpQuality';
import { DashboardLeaf } from './DashboardLeaf';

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
    if (!this.conn.connected) {
      return '—';
    }
    if (this.settings.hideIp) {
      return '*****';
    }
    if (this.probe.result !== undefined) {
      return this.probe.result.ip;
    }
    return this.probe.busy ? $r('app.string.exit_ip_loading') : $r('app.string.dash_exit_failed');
  }

  private origin(): ResourceStr {
    if (!this.conn.connected) { return $r('app.string.dash_exit_after_connect'); }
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

  // 点按复制出口 IP；IP 已隐藏或还没查到时打开详情。未连接时没有出口可看。
  private async tap(): Promise<void> {
    if (!this.interactive || !this.conn.connected) {
      return;
    }
    const result = this.probe.result;
    if (result === undefined || this.settings.hideIp) {
      this.details = true;
      return;
    }
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, result.ip));
      this.showError($r('app.string.dash_copied_value', result.ip));
    } catch (e) {
      this.showError($r('app.string.dash_copy_failed'));
    }
  }

  private countryCode(): string {
    if (!this.conn.connected) { return ''; }
    const code = this.probe.result?.countryCode ?? '';
    return new RegExp('^[A-Za-z]{2}$').test(code) ? code.toUpperCase() : '';
  }

  // 地区码和连接状态作为参数传入：overlay 内容只在属性重新求值时刷新，直接读状态不会随之更新。
  @Builder
  Leaf(code: string, active: boolean) {
    if (code !== '') {
      DashboardLeaf({ code: code, leafSize: 30, codeSize: 10, active: active })
    }
  }

  @Builder
  Details() {
    DashboardExitDetails({ visible: this.visible && this.details, onRefresh: (): void => { this.refresh(); } })
  }

  build() {
    Column() {
      DashboardCardHeader({ title: $r('app.string.card_exit'), glyph: 'locate' })
      if (this.conn.connected && this.probe.result === undefined && !this.probe.failed && !this.settings.hideIp) {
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
          .fontColor(this.conn.connected && this.probe.failed && this.probe.result === undefined ?
            $r('app.color.status_error') : $r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 14 })
      }
      Text(this.origin())
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12.5)
        .lineHeight(17)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 2 })
      if (this.conn.connected) {
        DashboardIpQuality({ quality: this.probe.quality,
          busy: this.probe.quality === undefined && (this.probe.busy || this.probe.qualityBusy) })
          .margin({ top: 10 })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .overlay(this.Leaf(this.countryCode(), this.conn.connected), { align: Alignment.TopEnd, offset: { x: -14, y: 12 } })
    .onClick((): void => { this.tap(); })
    .gesture(LongPressGesture().onAction((): void => {
      if (this.interactive && this.conn.connected) { this.details = true; }
    }))
    .accessibilityDescription($r('app.string.dash_exit_hint'))
    .bindSheet($$this.details, this.Details, {
      title: { title: $r('app.string.dash_exit_details') }, detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      systemMaterial: this.appStyle.sheetMaterial(), showClose: true
    })
  }
}
