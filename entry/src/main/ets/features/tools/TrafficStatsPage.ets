import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { Connection, connection } from '../../client/Connection';
import {
  TrafficBarPoint, TrafficNamedUsage, TrafficRange, TrafficRangeReport, TrafficUsage, trafficUsage
} from '../../client/TrafficUsage';
import { ObjectActionSheet, SheetActionItem, SheetObjectHeader } from '../../components/ActionSheet';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { DestinationTitle } from '../../components/DestinationTitle';
import { formatBytes } from '../../components/Format';
import { ScrollDestination } from '../../components/ScrollDestination';
import { PAGE_GUTTER } from '../../components/Theme';
import { SettingsSection } from './SettingsSection';
import { SymbolIcon } from '../../components/SymbolIcon';

const TRAFFIC_RANGES: TrafficRange[] = ['today', 'week', 'month'];
const RANGE_OPTIONS: CapsuleSegOption[] = [
  { key: 'today', label: $r('app.string.traffic_range_today') },
  { key: 'week', label: $r('app.string.traffic_range_week') },
  { key: 'month', label: $r('app.string.traffic_range_month') }
];
const BAR_MAX_HEIGHT = 96;
const BAR_MIN_HEIGHT = 6;

function outboundBadgeText(name: string): string {
  const upper = name.trim().toUpperCase();
  if (upper === 'DIRECT' || upper === 'REJECT' || upper === 'REJECT-DROP') {
    return '';
  }
  const letters = name.replace(/[^A-Za-z]/g, '');
  if (letters.length >= 2) {
    return letters.slice(0, 2).toUpperCase();
  }
  return name.trim().slice(0, 2).toUpperCase();
}

function isDirectOutbound(name: string): boolean {
  return name.trim().toUpperCase() === 'DIRECT';
}

function isRejectOutbound(name: string): boolean {
  const upper = name.trim().toUpperCase();
  return upper === 'REJECT' || upper === 'REJECT-DROP';
}

// 流量统计页：支持今天 / 7 天 / 30 天维度查看下载与上传总量、分时段柱状图、按出口与按域名排行。
@ComponentV2
export struct TrafficStatsPage {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private usage: TrafficUsage = trafficUsage;
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = true;
  @Event onAddRule: (target: string) => void = () => {};
  @Event onRuleTest: (target: string) => void = () => {};
  @Local private rangeIndex: number = 0;
  @Local private selectedBar: number = -1;
  @Local private actionDomain: string = '';
  @Local private actionShown: boolean = false;
  private shown: boolean = false;

  aboutToDisappear(): void {
    this.shown = false;
    this.usage.stop('traffic-stats');
  }

  @Monitor('foreground', 'conn.coreReady', 'conn.bootId')
  syncObserver(): void {
    const visible = this.shown && this.foreground;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!visible || context === undefined) {
      this.usage.stop('traffic-stats');
      return;
    }
    this.usage.observe(context.filesDir, true, this.conn.coreReady, this.conn.bootId, 'traffic-stats');
    this.usage.setRange(TRAFFIC_RANGES[this.rangeIndex] ?? 'today');
  }

  @Computed
  get activeReport(): TrafficRangeReport {
    // 同时读取 usage.revision 与 rangeIndex，确保推送与切换分段都会触发重算。
    const revision = this.usage.revision;
    const range = TRAFFIC_RANGES[this.rangeIndex] ?? 'today';
    return revision >= 0 ? this.usage.report(range) : this.usage.report(range);
  }

  @Computed
  get activeBarIdx(): number {
    const bars = this.activeReport.bars;
    if (this.selectedBar >= 0 && this.selectedBar < bars.length) {
      return this.selectedBar;
    }
    let best = bars.length - 1;
    let bestValue = -1;
    for (let i = 0; i < bars.length; i++) {
      if (bars[i].total >= bestValue) {
        bestValue = bars[i].total;
        best = i;
      }
    }
    return Math.max(0, best);
  }

  @Computed
  get activeBar(): TrafficBarPoint | undefined {
    const bars = this.activeReport.bars;
    return bars.length > 0 ? bars[this.activeBarIdx] : undefined;
  }

  @Computed
  get maxBarTotal(): number {
    let maxVal = 0;
    for (const bar of this.activeReport.bars) {
      if (bar.total > maxVal) {
        maxVal = bar.total;
      }
    }
    return maxVal;
  }

  @Computed
  get maxOutboundTotal(): number {
    let maxVal = 0;
    for (const item of this.activeReport.outbounds) {
      const total = item.upload + item.download;
      if (total > maxVal) {
        maxVal = total;
      }
    }
    return maxVal;
  }

  private barHeight(bar: TrafficBarPoint, maxVal: number): number {
    if (maxVal <= 0 || bar.total <= 0) {
      return BAR_MIN_HEIGHT;
    }
    return Math.max(BAR_MIN_HEIGHT, Math.round((bar.total / maxVal) * BAR_MAX_HEIGHT));
  }

  private outboundMeterPercent(item: TrafficNamedUsage, maxVal: number): string {
    const total = item.upload + item.download;
    if (maxVal <= 0 || total <= 0) {
      return '0%';
    }
    return `${Math.max(4, Math.min(100, Math.round((total / maxVal) * 100)))}%`;
  }

  private toast(message: ResourceStr): void {
    if (this.shown && this.foreground) {
      this.getUIContext().getPromptAction().showToast({ message: message });
    }
  }

  private async copyDomain(domain: string): Promise<void> {
    if (domain === '') { return; }
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, domain));
      this.toast($r('app.string.diagnostics_copied'));
    } catch (_error) {
      this.toast($r('app.string.diagnostics_copy_failed'));
    }
  }

  private domainActionHeader(): SheetObjectHeader {
    return {
      badgeText: this.actionDomain !== '' ? this.actionDomain.charAt(0).toUpperCase() : 'D',
      badgeTint: 'brand',
      title: this.actionDomain
    };
  }

  private domainActionItems(): SheetActionItem[] {
    return [
      { key: 'copy', label: $r('app.string.records_action_copy_target'), icon: $r('sys.symbol.rectangle_on_rectangle') },
      { key: 'rule', label: $r('app.string.records_action_add_rule'), icon: $r('sys.symbol.list_bullet') },
      { key: 'test', label: $r('app.string.records_action_test_address'), icon: $r('sys.symbol.scope') }
    ];
  }

  private handleDomainAction(key: string): void {
    const domain = this.actionDomain;
    this.actionShown = false;
    if (domain === '') { return; }
    if (key === 'copy') {
      this.copyDomain(domain);
    } else if (key === 'rule') {
      this.onAddRule(domain);
    } else if (key === 'test') {
      this.onRuleTest(domain);
    }
  }

  @Builder
  private PageTitle() {
    DestinationTitle({ titleText: $r('app.string.tools_traffic_stats') })
  }

  @Builder
  private ActionSheetContent() {
    if (this.actionDomain !== '') {
      ObjectActionSheet({
        header: this.domainActionHeader(),
        actions: this.domainActionItems(),
        onAction: (key: string): void => { this.handleDomainAction(key); }
      })
    }
  }

  @Builder
  private SummaryCard() {
    Column({ space: 18 }) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text($r('app.string.diagnostics_download'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Text(formatBytes(this.activeReport.download))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(26)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
            .fontFeature('"tnum" on')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 4 }) {
          Text($r('app.string.diagnostics_upload'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Text(formatBytes(this.activeReport.upload))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(26)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
            .fontFeature('"tnum" on')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      // 交互式柱状图：点选任意柱条查看对应时段的下载/上传细分。
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Repeat<TrafficBarPoint>(this.activeReport.bars).each((ri: RepeatItem<TrafficBarPoint>): void => {
            Column({ space: 8 }) {
              Stack({ alignContent: Alignment.Bottom }) {
                Row()
                  .width('100%')
                  .constraintSize({ maxWidth: 32 })
                  .height(this.barHeight(ri.item, this.maxBarTotal))
                  .borderRadius(8)
                  .backgroundColor(this.activeBarIdx === ri.index ?
                    this.appStyle.palette.brand : this.appStyle.palette.surfaceBlock)
                  .animation(this.reduceMotion ? { duration: 0 } : { duration: 180, curve: Curve.EaseOut })
              }
              .width('100%')
              .height(BAR_MAX_HEIGHT)
              Text(ri.item.label)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12)
                .fontWeight(this.activeBarIdx === ri.index ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(this.activeBarIdx === ri.index ?
                  $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
                .fontFeature('"tnum" on')
                .maxLines(1)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Center)
            .onClick((): void => { this.selectedBar = ri.index; })
          }).key((bar: TrafficBarPoint): string => bar.key)
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)

        if (this.activeBar !== undefined) {
          Row({ space: 8 }) {
            Text(this.activeBar?.label ?? '')
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_secondary'))
            Text(`↓ ${formatBytes(this.activeBar?.download ?? 0)}`)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontColor(this.appStyle.palette.brand)
              .fontFeature('"tnum" on')
            Text(`↑ ${formatBytes(this.activeBar?.upload ?? 0)}`)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontColor($r('app.color.upload'))
              .fontFeature('"tnum" on')
          }
          .width('100%')
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(16)
  }

  @Builder
  private OutboundSection() {
    Column({ space: 8 }) {
      Row() {
        Text($r('app.string.traffic_by_outbound'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontWeight(600)
          .fontColor($r('sys.color.font_secondary'))
          .layoutWeight(1)
        Text($r('app.string.traffic_total_note', formatBytes(this.activeReport.total)))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
          .fontFeature('"tnum" on')
      }
      .width('100%')
      .padding({ left: 4, right: 4 })

      Column() {
        if (this.activeReport.outbounds.length === 0) {
          Text($r('app.string.traffic_breakdown_empty'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(14)
            .fontColor($r('sys.color.font_tertiary'))
            .width('100%')
            .padding({ left: 16, right: 16, top: 18, bottom: 18 })
        } else {
          Repeat<TrafficNamedUsage>(this.activeReport.outbounds).each((ri: RepeatItem<TrafficNamedUsage>): void => {
            Column() {
              if (ri.index > 0) {
                Divider().color(this.appStyle.palette.divider).margin({ left: 66, right: 16 })
              }
              Row({ space: 12 }) {
                Stack() {
                  if (isDirectOutbound(ri.item.name)) {
                    SymbolIcon({ symbol: $r('sys.symbol.arrow_left_arrow_right'), iconSize: 18, iconColor: $r('sys.color.icon_secondary') })
                  } else if (isRejectOutbound(ri.item.name)) {
                    SymbolIcon({ symbol: $r('sys.symbol.exclamationmark_circle'), iconSize: 18, iconColor: $r('app.color.status_error') })
                  } else {
                    Text(outboundBadgeText(ri.item.name))
                      .fontFamily(this.appStyle.fontFamily)
                      .fontSize(13)
                      .fontWeight(600)
                      .fontColor(this.appStyle.palette.brand)
                  }
                }
                .width(38)
                .height(38)
                .borderRadius(10)
                .backgroundColor(isRejectOutbound(ri.item.name) ? $r('app.color.error_soft') :
                  (isDirectOutbound(ri.item.name) ? this.appStyle.palette.surfaceBlock : this.appStyle.palette.brandSoft))

                Column({ space: 5 }) {
                  Row({ space: 8 }) {
                    Text(isDirectOutbound(ri.item.name) ? $r('app.string.records_exit_direct') :
                      (isRejectOutbound(ri.item.name) ? $r('app.string.records_exit_reject') : ri.item.name))
                      .fontFamily(this.appStyle.fontFamily)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('sys.color.font_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    Text(formatBytes(ri.item.upload + ri.item.download))
                      .fontFamily(this.appStyle.fontFamily)
                      .fontSize(14)
                      .fontColor($r('sys.color.font_secondary'))
                      .fontFeature('"tnum" on')
                  }
                  .width('100%')

                  Stack({ alignContent: Alignment.Start }) {
                    Row()
                      .width('100%')
                      .height(4)
                      .borderRadius(2)
                      .backgroundColor(this.appStyle.palette.surfaceBlock)
                    Row()
                      .width(this.outboundMeterPercent(ri.item, this.maxOutboundTotal))
                      .height(4)
                      .borderRadius(2)
                      .backgroundColor(isRejectOutbound(ri.item.name) ? $r('app.color.status_error') :
                        this.appStyle.palette.brand)
                  }
                  .width('100%')
                  .height(4)
                }
                .layoutWeight(1)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
          }).key((item: TrafficNamedUsage): string => item.name)
        }
      }
      .width('100%')
      .backgroundColor(this.appStyle.palette.cardBackground)
      .borderRadius(16)
      .clip(true)
    }
    .width('100%')
  }

  @Builder
  private DomainSection() {
    SettingsSection({ heading: $r('app.string.traffic_by_domain') }) {
      if (this.activeReport.domains.length === 0) {
        Text($r('app.string.traffic_breakdown_empty'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
          .padding({ left: 16, right: 16, top: 18, bottom: 18 })
      } else {
        Repeat<TrafficNamedUsage>(this.activeReport.domains).each((ri: RepeatItem<TrafficNamedUsage>): void => {
          Column() {
            if (ri.index > 0) {
              Divider().color(this.appStyle.palette.divider).margin({ left: 66, right: 16 })
            }
            Row({ space: 12 }) {
              Stack() {
                Text(ri.item.name.charAt(0).toUpperCase())
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(14)
                  .fontWeight(600)
                  .fontColor(this.appStyle.palette.brand)
              }
              .width(38)
              .height(38)
              .borderRadius(10)
              .backgroundColor(this.appStyle.palette.brandSoft)

              Text(ri.item.name)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)

              Text(formatBytes(ri.item.upload + ri.item.download))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(14)
                .fontColor($r('sys.color.font_secondary'))
                .fontFeature('"tnum" on')
            }
            .width('100%')
            .constraintSize({ minHeight: 58 })
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .alignItems(VerticalAlign.Center)
            .onClick((): void => {
              this.actionDomain = ri.item.name;
              this.actionShown = true;
            })
            .gesture(LongPressGesture({ repeat: false }).onAction((): void => {
              this.actionDomain = ri.item.name;
              this.actionShown = true;
            }))
          }
          .width('100%')
        }).key((item: TrafficNamedUsage): string => item.name)
      }
    }
  }

  build() {
    ScrollDestination({
      heading: (): void => this.PageTitle(),
      pageShown: (): void => {
        this.shown = true;
        this.syncObserver();
      },
      pageHidden: (): void => {
        this.shown = false;
        this.syncObserver();
      }
    }) {
      Scroll() {
        Column({ space: 20 }) {
          CapsuleSeg({
            options: RANGE_OPTIONS,
            selectedIndex: this.rangeIndex,
            reduceMotion: this.reduceMotion,
            onSelect: (index: number): void => {
              this.rangeIndex = index;
              this.selectedBar = -1;
              this.usage.setRange(TRAFFIC_RANGES[index] ?? 'today');
            }
          })

          this.SummaryCard()
          this.OutboundSection()
          this.DomainSection()
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 8, bottom: 28 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .edgeEffect(EdgeEffect.Spring)
      .scrollBar(BarState.Off)
      .bindSheet($$this.actionShown, this.ActionSheetContent, {
        scrollSizeMode: ScrollSizeMode.CONTINUOUS,
        height: SheetSize.FIT_CONTENT,
        preferType: SheetType.BOTTOM,
        systemMaterial: this.appStyle.sheetMaterial(),
        showClose: false,
        onDisappear: (): void => { this.actionDomain = ''; }
      })
    }
  }
}
