import { adaptiveSheet } from '../../components/WindowInsets';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { connection, Connection } from '../../client/Connection';
import { exitIpProbe, ExitIpProbe } from '../../client/ExitIp';
import { DASHBOARD_CARD } from '../../components/Theme';
import { ScrollSheet } from '../../components/ScrollSheet';
import { DashboardCardHeader } from './DashboardCardHeader';
import { dashboardSettings, DashboardSettings } from './DashboardSettings';
import { DashboardExitDetails } from './DashboardExitDetails';
import { DashboardIpQuality } from './DashboardIpQuality';
import { exitFailureLabel, exitQualityFailureLabel } from './DashboardProbe';
import { dashboardLink, DashboardLink } from './DashboardLink';
import { LeafBadge } from '../../components/LeafBadge';
import { regionDisplayName } from '../../components/NodeRegion';

/** 出口卡：整行展示当前出口 IP、完整归属与类型质量；点按打开详情抽屉。探测由首屏统一驱动。 */
@ComponentV2
export struct DashboardExit {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Param motionEnabled: boolean = false;
  @Local conn: Connection = connection;
  // 卡片和出口探测都跟随隔帧的连接状态（DashboardLink），连接、断开那一帧不重算这张卡。
  @Local link: DashboardLink = dashboardLink;
  @Local settings: DashboardSettings = dashboardSettings;
  @Local probe: ExitIpProbe = exitIpProbe;
  @Local details: boolean = false;
  private detailScroller: Scroller = new Scroller();
  private appeared: boolean = false;
  private sheetShown: boolean = false;
  private refreshGeneration: number = 0;

  aboutToAppear(): void {
    this.appeared = true;
  }

  aboutToDisappear(): void {
    this.appeared = false;
    this.refreshGeneration++;
    this.sheetShown = false;
    this.probe.showDetails(false);
  }

  @Monitor('visible', 'details', 'interactive', 'conn.modePending', 'conn.state', 'conn.forward', 'conn.coreReady',
    'conn.vpnCreated', 'conn.tunAttached', 'link.connected')
  syncDetails(): void {
    if (!this.visible) { this.details = false; }
    this.probe.showDetails(this.appeared && this.visible && this.interactive && this.details && this.sheetShown &&
      this.link.connected && this.conn.connected && !this.conn.modePending);
  }

  private openDetails(): void {
    if (this.visible && this.interactive) { this.details = true; }
  }

  private address(): ResourceStr {
    if (this.probe.failed) { return exitFailureLabel(this.probe); }
    if (this.settings.hideIp) { return '*****'; }
    return this.probe.current?.ip ?? $r('app.string.exit_ip_loading');
  }

  private origin(): ResourceStr {
    if (this.probe.failed) { return $r('app.string.dash_exit_retry_hint'); }
    const result = this.probe.current;
    if (result === undefined) { return '—'; }
    const parts: string[] = [];
    const country = regionDisplayName(result.countryCode, result.country);
    if (country !== '') { parts.push(country); }
    if (result.org !== '') { parts.push(result.org); }
    if (result.asn !== '' && !result.org.includes(result.asn)) { parts.push(result.asn); }
    return parts.join(' · ') || '—';
  }

  private showError(message: ResourceStr): void {
    if (this.appeared && this.visible) {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 4000 });
    }
  }

  private async refresh(): Promise<void> {
    if (!this.appeared || !this.visible || !this.details || !this.interactive || this.conn.busy ||
      this.conn.modePending || this.probe.busy) {
      return;
    }
    const generation = ++this.refreshGeneration;
    await this.probe.refresh();
    if (generation !== this.refreshGeneration || !this.details) {
      return;
    }
    if (this.probe.failed) {
      this.showError(exitFailureLabel(this.probe));
    } else if (this.probe.qualityFailed) {
      this.showError(exitQualityFailureLabel(this.probe));
    }
  }

  @Builder
  Details() {
    ScrollSheet({
      heading: $r('app.string.dash_exit_details'),
      showClose: true,
      scroller: this.detailScroller,
      onClose: (): void => { this.details = false; }
    }) {
      DashboardExitDetails({ visible: this.visible && this.details, scroller: this.detailScroller,
        canRefresh: this.interactive && !this.conn.busy && !this.conn.modePending,
        onRefresh: (): void => { this.refresh(); } })
    }
  }

  private loadingExit(): boolean {
    return this.probe.result === undefined && !this.probe.failed;
  }

  build() {
    Column() {
      Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: false }) {
        DashboardCardHeader({
          title: $r('app.string.card_exit'),
          glyph: 'locate',
          chevron: true,
          chevronVisible: this.interactive
        })
      }
      .id('arkclash_exit_details')
      .width('100%')
      .height(18)
      .padding(0)
      .borderRadius(0)
      .accessibilityText($r('app.string.dash_exit_details'))
      .hitTestBehavior(this.interactive ? HitTestMode.Default : HitTestMode.None)
      .onClick((): void => { this.openDetails(); })
      Row({ space: 12 }) {
        Column() {
          if (this.loadingExit() && !this.settings.hideIp) {
            // 骨架容器与真实地址行同高（26vp），加载完成后不改变卡片高度。
            Row() {
              Row()
                .width(156)
                .height(18)
                .borderRadius(4)
                .backgroundColor(this.appStyle.palette.track)
                .opacity(0.55)
            }
            .width('100%')
            .height(26)
            .alignItems(VerticalAlign.Center)
          } else {
            Text(this.address())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(20)
              .minFontSize(14)
              .maxFontSize(20)
              .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
              .lineHeight(26)
              .height(26)
              .width('100%')
              .fontWeight(600)
              .letterSpacing(-0.2)
              .fontFeature('"tnum" on')
              .fontColor(this.probe.failed ?
                $r('app.color.status_error') : $r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (this.loadingExit()) {
            Row() {
              Row()
                .width('56%')
                .height(13)
                .borderRadius(4)
                .backgroundColor(this.appStyle.palette.track)
                .opacity(0.55)
            }
            .width('100%')
            .height(18)
            .alignItems(VerticalAlign.Center)
            .margin({ top: 3 })
          } else {
            Text(this.origin())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .lineHeight(18)
              .height(18)
              .width('100%')
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 3 })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        // 右侧固定 40×40 地区叶徽占位，与标题栏箭头及编辑态手柄错开，连接切换不挤动左侧文本。
        Stack() {
          if (this.probe.current !== undefined && this.probe.current.countryCode !== '') {
            LeafBadge({ code: this.probe.current.countryCode, leafSize: 40, codeSize: 12, active: this.link.connected })
          } else {
            LeafBadge({ leafSize: 40, ghost: true })
          }
        }
        .width(40)
        .height(40)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 12 })
      // 始终保留类型与质量行占位，避免加载与连接切换引起卡片高度跳动。
      Stack({ alignContent: Alignment.TopStart }) {
        if (!this.probe.failed) {
          DashboardIpQuality({ quality: this.probe.stale ? undefined : this.probe.quality,
            busy: (this.probe.stale || this.probe.quality === undefined) && this.probe.busy,
            failureLabel: this.probe.qualityFailed ? exitQualityFailureLabel(this.probe) : '' })
        }
      }
      .width('100%')
      .height(22)
      .margin({ top: 10 })
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .onClick((): void => { this.openDetails(); })
    .accessibilityDescription(this.probe.failed ? $r('app.string.dash_exit_retry_hint') : $r('app.string.dash_exit_hint'))
    .bindSheet($$this.details, this.Details, adaptiveSheet({
      detents: [SheetSize.MEDIUM, SheetSize.LARGE], scrollSizeMode: ScrollSizeMode.CONTINUOUS,
      systemMaterial: this.appStyle.sheetMaterial(), showClose: false, dragBar: false,
      onAppear: (): void => { this.sheetShown = true; this.syncDetails(); },
      onWillDisappear: (): void => {
        this.sheetShown = false;
        this.refreshGeneration++;
        this.probe.showDetails(false);
      }
    }))
  }
}
