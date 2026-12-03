import { common } from '@kit.AbilityKit';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { connection, Connection } from '../../client/Connection';
import { DiagnosticFeedTarget, diagnosticStats, DiagnosticStats } from '../../client/Diagnostics';
import { uiResourceText } from '../../components/ResourceText';
import { DASHBOARD_CARD } from '../../components/Theme';
import { AppGlyph } from '../../components/AppGlyph';
import { traffic, Traffic, TrafficSample } from '../../client/Traffic';
import { DashboardCardHeader } from './DashboardCardHeader';
import { dashboardCount, dashboardRateValue } from './DashboardFormat';
import { DashboardSparkline } from './DashboardSparkline';

// 下行走势图的满刻度至少 16 KB/s。
const MIN_RATE_PEAK = 16 * 1024;

@ComponentV2
export struct DashboardConnections {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Event onOpen: (target: DiagnosticFeedTarget) => void = (_target: DiagnosticFeedTarget): void => {};
  @Local private conn: Connection = connection;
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

  @Monitor('visible', 'conn.state', 'conn.coreReady', 'conn.hostState', 'conn.bootId', 'conn.configRevision')
  sync(): void {
    const ready = this.conn.coreReady && this.conn.hostState === 'running';
    this.stats.observe(this.context.filesDir, this.visible, ready, this.conn.bootId, this.conn.configRevision);
    if (this.visible && this.conn.connected) {
      this.flow.start(this.context.filesDir, 'dashboard-connections');
    } else {
      this.flow.stop('dashboard-connections');
    }
  }

  private liveCaption(): ResourceStr {
    if (!this.conn.connected) {
      return $r('app.string.status_disconnected');
    }
    if (this.flow.stale) {
      return '—';
    }
    const rate = dashboardRateValue(this.flow.down);
    return `↓ ${rate.amount} ${rate.unit}`;
  }

  private liveTrend(): number[] {
    if (!this.conn.connected) {
      return [];
    }
    return this.flow.samples.map((sample: TrafficSample): number => sample.available ? sample.down : 0);
  }

  build() {
    Column({ space: 12 }) {
      DashboardCardHeader({ title: $r('app.string.card_conn_stats'), glyph: 'connections' })
      Row({ space: 8 }) {
        ConnectionStatTile({
          label: $r('app.string.dash_conn_live'),
          count: this.stats.live,
          caption: this.liveCaption(),
          active: this.conn.connected,
          charted: true,
          trend: this.liveTrend(),
          interactive: this.interactive,
          onPress: (): void => { this.onOpen('live'); }
        })
          .layoutWeight(1)
        ConnectionStatTile({
          label: $r('app.string.dash_conn_recent'),
          count: this.stats.recent,
          interactive: this.interactive,
          onPress: (): void => { this.onOpen('recent'); }
        })
          .layoutWeight(1)
        ConnectionStatTile({
          label: $r('app.string.dash_conn_dns'),
          count: this.stats.dns,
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
  // 数值下面的说明行和走势图只有部分统计块有数据，没有的也占着位置，三块等高、数字对齐。
  @Param caption: ResourceStr = '';
  @Param charted: boolean = false;
  @Param trend: number[] = [];
  @Param active: boolean = false;
  @Param interactive: boolean = true;
  @Event onPress: () => void = (): void => {};

  private accent(): ResourceColor {
    return this.active ? this.appStyle.palette.brand : $r('sys.color.font_tertiary');
  }

  private spoken(): string {
    const context = this.getUIContext();
    const caption = this.charted ? ` ${typeof this.caption === 'string' ? this.caption :
      uiResourceText(context, this.caption)}` : '';
    return `${uiResourceText(context, this.label)} ${dashboardCount(this.count)}${caption}`;
  }

  build() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Column({ space: 2 }) {
        Row({ space: 4 }) {
          Text(this.label)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(17)
            .fontWeight(500)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          AppGlyph({ name: 'chevronForward', iconSize: 12, iconColor: $r('sys.color.font_tertiary') })
            // 编辑组件时磁贴不能点开，箭头一并收起。
            .opacity(this.interactive ? 1 : 0)
        }
        .width('100%')
        Text(dashboardCount(this.count))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(22)
          .minFontSize(16)
          .maxFontSize(22)
          .lineHeight(28)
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
          .height(16)
          .fontColor(this.accent())
          .fontFeature('"tnum" on')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Stack() {
          if (this.charted) {
            DashboardSparkline({ values: this.trend, color: this.accent(), filled: this.active,
              minPeak: MIN_RATE_PEAK })
          }
        }
        .width('100%')
        .height(22)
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
