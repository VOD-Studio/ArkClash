import { common } from '@kit.AbilityKit';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { connection, Connection } from '../../client/Connection';
import { DiagnosticFeedTarget, diagnosticStats, DiagnosticStats } from '../../client/Diagnostics';
import { uiResourceText } from '../../components/ResourceText';
import { DASHBOARD_CARD } from '../../components/Theme';
import { AppGlyph } from '../../components/AppGlyph';
import { traffic, Traffic, TrafficSample } from '../../client/Traffic';
import { DashboardCardHeader } from './DashboardCardHeader';
import { dashboardLink, DashboardLink } from './DashboardLink';
import { dashboardCount, dashboardRateValue } from './DashboardFormat';
import { DashboardSparkline } from './DashboardSparkline';

// 下行走势图的满刻度至少 16 KB/s。
const MIN_RATE_PEAK = 16 * 1024;
// 请求和 DNS 走势的满刻度至少为每秒 4 次，零星一次不顶满。
const MIN_COUNT_PEAK = 4;

@ComponentV2
export struct DashboardConnections {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Event onOpen: (target: DiagnosticFeedTarget) => void = (_target: DiagnosticFeedTarget): void => {};
  @Local private conn: Connection = connection;
  // 卡片和采样都跟随隔帧的连接状态（DashboardLink），连接、断开那一帧不重算这张卡。
  @Local private link: DashboardLink = dashboardLink;
  @Local private stats: DiagnosticStats = diagnosticStats;
  @Local private flow: Traffic = traffic;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.sync();
  }

  aboutToDisappear(): void {
    this.stats.stop();
    this.flow.stop('dashboard-connections');
  }

  @Monitor('flow.sampledAt')
  sample(): void {
    if (this.visible && this.link.connected) { this.stats.sample(); }
  }

  @Monitor('visible', 'conn.state', 'conn.coreReady', 'conn.hostState', 'conn.bootId', 'conn.configRevision',
    'link.connected')
  sync(): void {
    const ready = this.conn.coreReady && this.conn.hostState === 'running';
    this.stats.observe(this.context.filesDir, this.visible, ready, this.conn.bootId, this.conn.configRevision);
    if (this.visible && this.link.connected) {
      this.flow.start(this.context.filesDir, 'dashboard-connections');
    } else {
      this.flow.stop('dashboard-connections');
    }
  }

  private liveCaption(): ResourceStr {
    if (!this.link.connected) {
      return $r('app.string.status_disconnected');
    }
    if (this.flow.stale) {
      return '—';
    }
    const rate = dashboardRateValue(this.flow.down);
    return `↓ ${rate.amount} ${rate.unit}`;
  }

  private liveTrend(): number[] {
    if (!this.link.connected) {
      return [];
    }
    return this.flow.samples.map((sample: TrafficSample): number => sample.available ? sample.down : 0);
  }

  private failedCaption(): ResourceStr {
    return this.link.connected ? $r('app.string.dash_conn_failed', this.stats.failed) : '—';
  }

  private cachedCaption(): ResourceStr {
    if (!this.link.connected || this.stats.dns === 0) {
      return '—';
    }
    // 两个计数分别读取，极端时缓存数可能比总数多一条。
    const percent = Math.min(100, Math.round(this.stats.dnsCached * 100 / this.stats.dns));
    return $r('app.string.dash_conn_cached', `${percent}%`);
  }

  private trendColor(connected: ResourceColor): ResourceColor {
    return this.link.connected ? connected : $r('sys.color.font_tertiary');
  }

  build() {
    Column({ space: 12 }) {
      DashboardCardHeader({ title: $r('app.string.card_conn_stats'), glyph: 'connections' })
      Row({ space: 8 }) {
        ConnectionStatTile({
          label: $r('app.string.dash_conn_live'),
          count: this.stats.live,
          caption: this.liveCaption(),
          captionColor: this.trendColor(this.appStyle.palette.brand),
          trendColor: this.trendColor(this.appStyle.palette.brand),
          filled: this.link.connected,
          trend: this.liveTrend(),
          minPeak: MIN_RATE_PEAK,
          interactive: this.interactive,
          onPress: (): void => { this.onOpen('live'); }
        })
          .layoutWeight(1)
        ConnectionStatTile({
          label: $r('app.string.dash_conn_recent'),
          count: this.stats.recent,
          caption: this.failedCaption(),
          captionColor: this.link.connected && this.stats.failed > 0 ? $r('app.color.status_error') :
            $r('sys.color.font_tertiary'),
          trendColor: this.trendColor($r('app.color.warning')),
          filled: this.link.connected,
          trend: this.link.connected ? this.stats.requestTrend : [],
          minPeak: MIN_COUNT_PEAK,
          interactive: this.interactive,
          onPress: (): void => { this.onOpen('recent'); }
        })
          .layoutWeight(1)
        ConnectionStatTile({
          label: $r('app.string.dash_conn_dns'),
          count: this.stats.dns,
          caption: this.cachedCaption(),
          captionColor: $r('sys.color.font_tertiary'),
          trendColor: this.trendColor(this.appStyle.palette.brand),
          filled: this.link.connected,
          trend: this.link.connected ? this.stats.dnsTrend : [],
          minPeak: MIN_COUNT_PEAK,
          interactive: this.interactive,
          onPress: (): void => { this.onOpen('dns'); }
        })
          .layoutWeight(1)
      }
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .accessibilityText($r('app.string.card_conn_stats'))
  }
}

@ComponentV2
struct ConnectionStatTile {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require label: ResourceStr;
  @Param count: number = 0;
  @Param caption: ResourceStr = '';
  @Param captionColor: ResourceColor = Color.Transparent;
  @Param trend: number[] = [];
  @Param trendColor: ResourceColor = Color.Transparent;
  @Param filled: boolean = false;
  @Param minPeak: number = 1;
  @Param interactive: boolean = true;
  @Event onPress: () => void = (): void => {};

  private spoken(): string {
    const context = this.getUIContext();
    return `${uiResourceText(context, this.label)} ${dashboardCount(this.count)} ` +
      uiResourceText(context, this.caption);
  }

  build() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Column({ space: 2 }) {
        Row({ space: 4 }) {
          Text(this.label)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(17)
            .height(17)
            .fontWeight(500)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          AppGlyph({ name: 'chevronForward', iconSize: 12, iconColor: $r('sys.color.font_tertiary') })
            // 编辑组件时磁贴不能点开，箭头一并收起。
            .visibility(this.interactive ? Visibility.Visible : Visibility.Hidden)
        }
        .width('100%')
        .height(17)
        Text(dashboardCount(this.count))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(22)
          .minFontSize(16)
          .maxFontSize(22)
          .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
          .lineHeight(28)
          .height(28)
          .width('100%')
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .fontFeature('"tnum" on')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.caption)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .minFontSize(9)
          .maxFontSize(12)
          .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
          .height(16)
          .width('100%')
          .fontColor(this.captionColor)
          .fontFeature('"tnum" on')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Column() {
          DashboardSparkline({ values: this.trend, color: this.trendColor, filled: this.filled,
            minPeak: this.minPeak })
        }
        .width('100%')
        .margin({ top: 4 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 14, right: 12, top: 12, bottom: 11 })
    .borderRadius(18)
    .backgroundColor(this.appStyle.palette.tileBackground)
    // 编辑态不用 enabled(false)：系统会把按钮内容整体调淡。
    .stateEffect(this.interactive)
    .hitTestBehavior(this.interactive ? HitTestMode.Default : HitTestMode.None)
    .accessibilityText(this.spoken())
    .onClick((): void => { if (this.interactive) { this.onPress(); } })
  }
}
