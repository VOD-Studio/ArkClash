import { common } from '@kit.AbilityKit';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { Connection } from '../../client/Connection';
import {
  CoreMemoryDetail,
  fetchCoreMemoryDetail,
  MemoryStats,
  memoryTrendHistory,
  MemoryTrendHistory,
  reclaimCoreMemory,
  UiMemoryStats
} from '../../client/Stats';
import { ExpandChevron, InlineExpand } from '../../components/InlineExpand';
import { ScrollSheet } from '../../components/ScrollSheet';
import { SHEET_CARD_RADIUS, SheetIconButton } from '../../components/SheetParts';
import { SymbolIcon } from '../../components/SymbolIcon';
import { PAGE_GUTTER } from '../../components/Theme';
import { dashboardCount, dashboardTraffic, dashboardTrafficValue } from './DashboardFormat';
import { DashboardMemoryTrend } from './DashboardMemoryTrend';

const DETAIL_POLL_MS = 5000;
const MIN_RELEASE_FEEDBACK_MS = 500;

function delayMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout(resolve, ms);
  });
}

function formatByteBudget(used: number, limit: number): string {
  const usedVal = dashboardTrafficValue(Math.max(0, used));
  const limitVal = dashboardTrafficValue(Math.max(0, limit));
  const left = usedVal.unit === limitVal.unit || used === 0 ? usedVal.amount : `${usedVal.amount} ${usedVal.unit}`;
  return `${left} / ${limitVal.amount} ${limitVal.unit}`;
}

function formatCountBudget(used: number, limit: number): string {
  return `${dashboardCount(used)} / ${dashboardCount(limit)}`;
}

function formatSampleClock(timestamp: number): string {
  if (timestamp <= 0) {
    return '';
  }
  const date = new Date(timestamp);
  const pad = (n: number): string => n < 10 ? `0${n}` : `${n}`;
  return `${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
}

/** 内存详情里的键值行：左说明、右等宽数值，不换行抖动。 */
@ComponentV2
struct MemoryMetricRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require label: ResourceStr;
  @Param @Require displayValue: ResourceStr;
  @Param emphasized: boolean = false;

  build() {
    Row({ space: 12 }) {
      Text(this.label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13.5)
        .lineHeight(19)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Text(this.displayValue)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(14)
        .lineHeight(19)
        .fontWeight(this.emphasized ? 600 : 500)
        .fontFeature('"tnum" on')
        .fontColor($r('sys.color.font_primary'))
        .textAlign(TextAlign.End)
        .maxLines(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }
}

/** 折叠诊断区内的分组小标题。 */
@ComponentV2
struct MemoryDiagHeading {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require title: ResourceStr;

  build() {
    Text(this.title)
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(12)
      .lineHeight(16)
      .fontWeight(600)
      .fontColor($r('sys.color.font_tertiary'))
      .width('100%')
  }
}

/** 内存详情抽屉：仅在打开期间按需拉取进程明细、内核模块占用并支持手动释放空闲内存。 */
@ComponentV2
export struct DashboardMemorySheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require conn: Connection;
  @Param @Require core: MemoryStats;
  @Param @Require ui: UiMemoryStats;
  @Param stale: boolean = false;
  @Param motionEnabled: boolean = true;
  @Event onClose: () => void = (): void => {};

  @Local private trend: MemoryTrendHistory = memoryTrendHistory;
  @Local private coreDetail?: CoreMemoryDetail = undefined;
  @Local private detailFailed: boolean = false;
  @Local private releasing: boolean = false;
  @Local private diagnosticsExpanded: boolean = false;

  private detailScroller: Scroller = new Scroller();
  private timer: number = -1;
  private mounted: boolean = false;
  private fetchGeneration: number = 0;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.mounted = true;
    this.refreshDetails();
    this.timer = setInterval((): void => {
      this.refreshDetails();
    }, DETAIL_POLL_MS);
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.fetchGeneration++;
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  @Monitor('conn.coreReady', 'conn.hostState')
  onCoreStateChange(): void {
    if (!this.conn.coreReady) {
      this.coreDetail = undefined;
      this.detailFailed = false;
    } else if (this.mounted) {
      this.refreshDetails();
    }
  }

  private toast(message: ResourceStr): void {
    if (this.mounted) {
      try {
        this.getUIContext().getPromptAction().showToast({ message: message });
      } catch (_e) {
        // 抽屉关闭竞态下忽略弹窗异常。
      }
    }
  }

  private async refreshDetails(): Promise<void> {
    if (!this.mounted) {
      return;
    }
    const generation = ++this.fetchGeneration;
    const uiTask = this.ui.refresh().then((): Promise<void> => this.ui.refreshDetail());
    if (!this.conn.coreReady) {
      await uiTask;
      return;
    }
    const coreTask = fetchCoreMemoryDetail(this.context.filesDir)
      .then((detail: CoreMemoryDetail): void => {
        if (this.mounted && generation === this.fetchGeneration) {
          this.coreDetail = detail;
          this.detailFailed = false;
        }
      })
      .catch((): void => {
        if (this.mounted && generation === this.fetchGeneration && this.conn.coreReady) {
          this.detailFailed = true;
        }
      });
    await Promise.all([uiTask, coreTask]);
  }

  private async releaseMemory(): Promise<void> {
    if (!this.conn.coreReady || this.releasing) {
      return;
    }
    const beforePss = this.corePssSwapBytes();
    const beforeRss = this.coreRssBytes();
    const comparePss = beforePss > 0;
    this.releasing = true;
    const startedAt = Date.now();
    try {
      const result = await reclaimCoreMemory(this.context.filesDir);
      const elapsed = Date.now() - startedAt;
      if (elapsed < MIN_RELEASE_FEEDBACK_MS) {
        await delayMs(MIN_RELEASE_FEEDBACK_MS - elapsed);
      }
      if (!this.mounted) {
        return;
      }
      await this.refreshDetails();
      if (!this.mounted) {
        return;
      }
      const afterPss = this.corePssSwapBytes() > 0 ? this.corePssSwapBytes() : result.pssSwap;
      const afterRss = this.coreRssBytes() > 0 ? this.coreRssBytes() : result.rss;
      let dropped = 0;
      if (comparePss && afterPss > 0) {
        dropped = beforePss - afterPss;
      } else if (!comparePss && beforeRss > 0 && afterRss > 0) {
        dropped = beforeRss - afterRss;
      }
      if (dropped < result.reclaimedBufferBytes) {
        dropped = result.reclaimedBufferBytes;
      }
      if (dropped >= 1024) {
        this.toast($r('app.string.dash_memory_released_size', dashboardTraffic(dropped)));
      } else {
        this.toast($r('app.string.dash_memory_released'));
      }
    } catch (_e) {
      if (this.mounted) {
        this.toast($r('app.string.dash_memory_release_failed'));
      }
    } finally {
      this.releasing = false;
    }
  }

  private corePssSwapBytes(): number {
    if (!this.conn.coreReady) {
      return 0;
    }
    if (this.coreDetail !== undefined && this.coreDetail.process.pssSwap > 0) {
      return this.coreDetail.process.pssSwap;
    }
    return this.core.received ? this.core.corePssSwapBytes : 0;
  }

  private coreRssBytes(): number {
    if (!this.conn.coreReady) {
      return 0;
    }
    if (this.coreDetail !== undefined && this.coreDetail.process.rss > 0) {
      return this.coreDetail.process.rss;
    }
    return this.core.received ? this.core.coreBytes : 0;
  }

  private coreSampledAt(): number {
    const detailAt = this.coreDetail?.sampledAt ?? 0;
    return Math.max(detailAt, this.core.sampledAt);
  }

  private usePss(): boolean {
    return !this.conn.coreReady || (!this.core.received && this.coreDetail === undefined) ||
      this.corePssSwapBytes() > 0;
  }

  private memoryReady(): boolean {
    const coreHasSample = this.core.received || this.coreDetail !== undefined;
    return this.ui.sampledAt > 0 && (this.conn.coreReady ? coreHasSample : this.conn.hostState === 'stopped');
  }

  private appPrimaryBytes(): number {
    return this.usePss() ? this.ui.pssSwapBytes : this.ui.rssBytes;
  }

  private corePrimaryBytes(): number {
    if (!this.conn.coreReady) {
      return 0;
    }
    return this.usePss() ? this.corePssSwapBytes() : this.coreRssBytes();
  }

  private totalPrimaryBytes(): number {
    return this.appPrimaryBytes() + this.corePrimaryBytes();
  }

  private totalRssBytes(): number {
    return this.ui.rssBytes + this.coreRssBytes();
  }

  private appSharePercent(): number {
    const total = this.totalPrimaryBytes();
    if (!this.memoryReady() || total <= 0) {
      return 0;
    }
    return Math.round((this.appPrimaryBytes() / total) * 1000) / 10;
  }

  private coreSharePercent(): number {
    const total = this.totalPrimaryBytes();
    if (!this.memoryReady() || !this.conn.coreReady || total <= 0) {
      return 0;
    }
    return Math.round((this.corePrimaryBytes() / total) * 1000) / 10;
  }

  private hasUiDiagnostics(): boolean {
    return this.ui.sampledAt > 0;
  }

  private hasCoreDiagnostics(): boolean {
    return this.conn.coreReady && this.coreDetail !== undefined;
  }

  @Builder
  HeaderActions() {
    SheetIconButton({
      icon: $r('sys.symbol.clean'),
      label: $r('app.string.dash_memory_release'),
      available: this.conn.coreReady,
      busy: this.releasing,
      motionEnabled: this.motionEnabled,
      onPress: (): void => { this.releaseMemory(); }
    })
  }

  @Builder
  OverviewSection() {
    Column({ space: 12 }) {
      Column({ space: 4 }) {
        Text(this.usePss() ? $r('app.string.dash_total_pss_swap') : $r('app.string.dash_total_rss'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .lineHeight(18)
          .fontColor($r('sys.color.font_secondary'))
        Row({ space: 6 }) {
          Text(this.memoryReady() ? dashboardTrafficValue(this.totalPrimaryBytes()).amount : '—')
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(28)
            .lineHeight(34)
            .fontWeight(600)
            .fontFeature('"tnum" on')
            .fontColor($r('sys.color.font_primary'))
          if (this.memoryReady()) {
            Text(dashboardTrafficValue(this.totalPrimaryBytes()).unit)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(15)
              .lineHeight(20)
              .fontWeight(500)
              .fontColor($r('sys.color.font_secondary'))
              .margin({ bottom: 3 })
          }
        }
        .alignItems(VerticalAlign.Bottom)
        if (this.usePss()) {
          Text($r('app.string.dash_memory_total_rss_inline',
            this.memoryReady() ? dashboardTraffic(this.totalRssBytes()) : '—'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(17)
            .fontFeature('"tnum" on')
            .fontColor($r('sys.color.font_tertiary'))
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      DashboardMemoryTrend({
        points: this.trend.points,
        spanMs: this.trend.spanMs,
        lineColor: this.appStyle.palette.brand,
        motionEnabled: this.motionEnabled
      })

      Column({ space: 8 }) {
        Row({ space: this.appSharePercent() > 0 && this.coreSharePercent() > 0 ? 2 : 0 }) {
          if (this.appSharePercent() > 0) {
            Row()
              .layoutWeight(Math.max(1, Math.round(this.appSharePercent() * 10)))
              .height(7)
              .borderRadius(3.5)
              .backgroundColor(this.appStyle.palette.brand)
          }
          if (this.coreSharePercent() > 0) {
            Row()
              .layoutWeight(Math.max(1, Math.round(this.coreSharePercent() * 10)))
              .height(7)
              .borderRadius(3.5)
              .backgroundColor(this.appStyle.palette.dashSeriesSecondary)
          }
        }
        .width('100%')
        .height(7)
        .borderRadius(3.5)
        .backgroundColor(this.appStyle.palette.track)
        .clip(true)

        Row({ space: 16 }) {
          Row({ space: 6 }) {
            Row()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.appStyle.palette.brand)
            Text($r('app.string.dash_memory_app'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .fontColor($r('sys.color.font_secondary'))
            Text(this.ui.sampledAt > 0 ? dashboardTraffic(this.appPrimaryBytes()) : '—')
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .fontWeight(600)
              .fontFeature('"tnum" on')
              .fontColor($r('sys.color.font_primary'))
          }
          Row({ space: 6 }) {
            Row()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.appStyle.palette.dashSeriesSecondary)
            Text($r('app.string.dash_memory_core'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .fontColor($r('sys.color.font_secondary'))
            Text(this.conn.coreReady && this.corePrimaryBytes() > 0 ?
              dashboardTraffic(this.corePrimaryBytes()) : '—')
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .fontWeight(600)
              .fontFeature('"tnum" on')
              .fontColor($r('sys.color.font_primary'))
          }
        }
        .width('100%')
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 4, right: 4 })
  }

  @Builder
  AppCard() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Row({ space: 6 }) {
          Row()
            .width(8)
            .height(8)
            .borderRadius(4)
            .backgroundColor(this.appStyle.palette.brand)
          Text($r('app.string.dash_memory_app'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(15)
            .lineHeight(20)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
          Text($r('app.string.dash_memory_ui_process'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(16)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .layoutWeight(1)
        Text(formatSampleClock(this.ui.sampledAt))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .lineHeight(16)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')

      MemoryMetricRow({
        label: $r('app.string.dash_memory_pss_swap'),
        displayValue: this.ui.sampledAt > 0 ? dashboardTraffic(this.ui.pssSwapBytes) : '—',
        emphasized: true
      })
      if (this.ui.detail !== undefined && this.ui.detail.nativeHeapAllocatedBytes > 0) {
        MemoryMetricRow({
          label: $r('app.string.dash_memory_native_heap'),
          displayValue: dashboardTraffic(this.ui.detail.nativeHeapAllocatedBytes)
        })
      }
      if (this.ui.detail !== undefined && this.ui.detail.vmTotalHeapBytes > 0) {
        MemoryMetricRow({
          label: $r('app.string.dash_memory_arkts_heap'),
          displayValue: formatByteBudget(this.ui.detail.vmHeapUsedBytes, this.ui.detail.vmTotalHeapBytes)
        })
      }
      if (this.ui.detail !== undefined && this.ui.detail.graphicsAvailable && this.ui.detail.graphicsTotalBytes > 0) {
        MemoryMetricRow({
          label: $r('app.string.dash_memory_graphics'),
          displayValue: dashboardTraffic(this.ui.detail.graphicsTotalBytes)
        })
      }
      MemoryMetricRow({
        label: $r('app.string.dash_memory_rss'),
        displayValue: this.ui.sampledAt > 0 ? dashboardTraffic(this.ui.rssBytes) : '—'
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.tileBackground)
  }

  @Builder
  CoreCard() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Row({ space: 6 }) {
          Row()
            .width(8)
            .height(8)
            .borderRadius(4)
            .backgroundColor(this.appStyle.palette.dashSeriesSecondary)
          Text($r('app.string.dash_memory_core'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(15)
            .lineHeight(20)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
          Text($r('app.string.dash_memory_vpn_process'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(16)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .layoutWeight(1)
        Text(this.conn.coreReady ? formatSampleClock(this.coreSampledAt()) : '')
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .lineHeight(16)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')

      if (!this.conn.coreReady) {
        Text(this.conn.coreStarting ? $r('app.string.dash_memory_core_starting') :
          $r('app.string.dash_memory_core_stopped'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13.5)
          .lineHeight(19)
          .fontColor($r('sys.color.font_secondary'))
      } else {
        if (this.corePssSwapBytes() > 0) {
          MemoryMetricRow({
            label: $r('app.string.dash_memory_pss_swap'),
            displayValue: dashboardTraffic(this.corePssSwapBytes()),
            emphasized: true
          })
        }
        if (this.coreDetail !== undefined && this.coreDetail.process.nativeHeapAllocated !== undefined) {
          MemoryMetricRow({
            label: $r('app.string.dash_memory_native_heap'),
            displayValue: dashboardTraffic(this.coreDetail.process.nativeHeapAllocated)
          })
        } else if (this.coreDetail !== undefined && this.coreDetail.process.rssAnon !== undefined) {
          MemoryMetricRow({
            label: $r('app.string.dash_memory_rss_anon'),
            displayValue: dashboardTraffic(this.coreDetail.process.rssAnon)
          })
        }
        MemoryMetricRow({
          label: $r('app.string.dash_memory_rss'),
          displayValue: this.coreRssBytes() > 0 ? dashboardTraffic(this.coreRssBytes()) : '—',
          emphasized: this.corePssSwapBytes() <= 0
        })
        if (this.coreDetail !== undefined && this.coreDetail.modules.capture !== undefined) {
          MemoryMetricRow({
            label: $r('app.string.dash_memory_capture'),
            displayValue: formatByteBudget(this.coreDetail.modules.capture.bytes,
              this.coreDetail.modules.capture.maxBytes)
          })
        }
        if (this.coreDetail !== undefined && this.coreDetail.modules.tunAttached) {
          MemoryMetricRow({
            label: $r('app.string.dash_memory_tun_buffers'),
            displayValue: dashboardTraffic(this.coreDetail.modules.tunIdleBytes)
          })
        }
        if (this.coreDetail !== undefined) {
          MemoryMetricRow({
            label: $r('app.string.dash_memory_active_connections'),
            displayValue: dashboardCount(this.coreDetail.modules.activeConnections)
          })
          MemoryMetricRow({
            label: $r('app.string.dash_memory_rule_count'),
            displayValue: dashboardCount(this.coreDetail.modules.ruleCount)
          })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.tileBackground)
  }

  @Builder
  DiagnosticsCard() {
    Column() {
      Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
        Row({ space: 10 }) {
          SymbolIcon({
            symbol: $r('sys.symbol.stethoscope'),
            iconSize: 18,
            iconColor: $r('sys.color.icon_secondary')
          })
          Text($r('app.string.dash_memory_diagnostics'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(15)
            .lineHeight(20)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
            .layoutWeight(1)
          ExpandChevron({
            expanded: this.diagnosticsExpanded,
            reduceMotion: !this.motionEnabled
          })
        }
        .width('100%')
        .height(52)
        .padding({ left: 16, right: 16 })
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding(0)
      .borderRadius(0)
      .backgroundColor(Color.Transparent)
      .onClick((): void => {
        this.diagnosticsExpanded = !this.diagnosticsExpanded;
      })

      InlineExpand({
        expanded: this.diagnosticsExpanded,
        reduceMotion: !this.motionEnabled
      }) {
        Column({ space: 16 }) {
          Divider()
            .color(this.appStyle.palette.divider)

          if (this.hasCoreDiagnostics() && this.coreDetail !== undefined) {
            Column({ space: 9 }) {
              MemoryDiagHeading({ title: $r('app.string.dash_memory_diag_modules') })
              MemoryMetricRow({
                label: $r('app.string.dash_memory_diag_recent'),
                displayValue: formatCountBudget(this.coreDetail.modules.diagnostics.recentConnections,
                  this.coreDetail.modules.diagnostics.recentLimit)
              })
              MemoryMetricRow({
                label: $r('app.string.dash_memory_diag_dns_history'),
                displayValue: formatCountBudget(this.coreDetail.modules.diagnostics.dnsRecords,
                  this.coreDetail.modules.diagnostics.dnsLimit)
              })
              MemoryMetricRow({
                label: $r('app.string.dash_memory_diag_logs'),
                displayValue: formatCountBudget(this.coreDetail.modules.diagnostics.logRecords,
                  this.coreDetail.modules.diagnostics.logLimit)
              })
              if (this.coreDetail.modules.capture !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_capture_entries'),
                  displayValue: formatCountBudget(this.coreDetail.modules.capture.entries,
                    this.coreDetail.modules.capture.maxEntries)
                })
              }
              MemoryMetricRow({
                label: $r('app.string.dash_memory_dns_budget'),
                displayValue: dashboardCount(this.coreDetail.modules.dnsCacheBudget)
              })
              MemoryMetricRow({
                label: $r('app.string.dash_memory_io_pool_cap'),
                displayValue: dashboardTraffic(this.coreDetail.modules.ioPoolMaxBytes)
              })
              if (this.coreDetail.modules.ruleProviderCount > 0) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_rule_providers'),
                  displayValue: this.coreDetail.modules.ruleProviderRules > 0 ?
                    $r('app.string.dash_memory_provider_summary',
                      dashboardCount(this.coreDetail.modules.ruleProviderCount),
                      dashboardCount(this.coreDetail.modules.ruleProviderRules)) :
                    dashboardCount(this.coreDetail.modules.ruleProviderCount)
                })
              }
              MemoryMetricRow({
                label: $r('app.string.dash_memory_proxies'),
                displayValue: this.coreDetail.modules.proxyProviderCount > 0 ?
                  $r('app.string.dash_memory_proxy_summary',
                    dashboardCount(this.coreDetail.modules.proxyCount),
                    dashboardCount(this.coreDetail.modules.proxyProviderCount)) :
                  dashboardCount(this.coreDetail.modules.proxyCount)
              })
              if (this.coreDetail.modules.geo.totalBytes > 0) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_geo_files'),
                  displayValue: dashboardTraffic(this.coreDetail.modules.geo.totalBytes)
                })
              }
            }
            .width('100%')

            Column({ space: 9 }) {
              MemoryDiagHeading({ title: $r('app.string.dash_memory_diag_core_process') })
              if (this.coreDetail.process.rssAnon !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_rss_anon'),
                  displayValue: dashboardTraffic(this.coreDetail.process.rssAnon)
                })
              }
              if (this.coreDetail.process.rssFile !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_rss_file'),
                  displayValue: dashboardTraffic(this.coreDetail.process.rssFile)
                })
              }
              if (this.coreDetail.process.rssShmem !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_rss_shmem'),
                  displayValue: dashboardTraffic(this.coreDetail.process.rssShmem)
                })
              }
              if (this.coreDetail.process.vmSwap !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_swap'),
                  displayValue: dashboardTraffic(this.coreDetail.process.vmSwap)
                })
              }
              if (this.coreDetail.process.vmHwm !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_peak_rss'),
                  displayValue: dashboardTraffic(this.coreDetail.process.vmHwm)
                })
              }
              if (this.coreDetail.process.nativeHeapAllocated !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_native_heap_used'),
                  displayValue: dashboardTraffic(this.coreDetail.process.nativeHeapAllocated)
                })
              }
              if (this.coreDetail.process.nativeHeapFree !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_native_heap_free'),
                  displayValue: dashboardTraffic(this.coreDetail.process.nativeHeapFree)
                })
              }
              if (this.coreDetail.process.vss > 0) {
                // 鸿蒙 HiDebug 的 privateDirty/privateClean 在部分系统版本存在口径对调，合并为私有/共享常驻更稳定。
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_private_total'),
                  displayValue: dashboardTraffic(this.coreDetail.process.privateDirty +
                    this.coreDetail.process.privateClean)
                })
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_shared_total'),
                  displayValue: dashboardTraffic(this.coreDetail.process.sharedDirty +
                    this.coreDetail.process.sharedClean)
                })
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_vss'),
                  displayValue: dashboardTraffic(this.coreDetail.process.vss)
                })
              }
              if (this.coreDetail.process.threads !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_threads'),
                  displayValue: dashboardCount(this.coreDetail.process.threads)
                })
              }
              if (this.coreDetail.process.openFds !== undefined) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_open_fds'),
                  displayValue: dashboardCount(this.coreDetail.process.openFds)
                })
              }
            }
            .width('100%')
          }

          if (this.hasUiDiagnostics()) {
            Column({ space: 9 }) {
              MemoryDiagHeading({ title: $r('app.string.dash_memory_diag_ui_process') })
              if (this.ui.detail !== undefined && this.ui.detail.nativeHeapAllocatedBytes > 0) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_native_heap_used'),
                  displayValue: dashboardTraffic(this.ui.detail.nativeHeapAllocatedBytes)
                })
              }
              if (this.ui.detail !== undefined && this.ui.detail.nativeHeapSizeBytes > 0) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_native_heap_free'),
                  displayValue: dashboardTraffic(this.ui.detail.nativeHeapFreeBytes)
                })
              }
              if (this.ui.detail !== undefined && this.ui.detail.vmObjectUsedBytes > 0) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_vm_objects'),
                  displayValue: dashboardTraffic(this.ui.detail.vmObjectUsedBytes)
                })
              }
              if (this.ui.detail !== undefined && this.ui.detail.vmAllArrayBytes > 0) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_vm_arrays'),
                  displayValue: dashboardTraffic(this.ui.detail.vmAllArrayBytes)
                })
              }
              if (this.ui.detail !== undefined && this.ui.detail.graphicsDetailAvailable) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_graphics_gl'),
                  displayValue: dashboardTraffic(this.ui.detail.graphicsGlBytes)
                })
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_graphics_graph'),
                  displayValue: dashboardTraffic(this.ui.detail.graphicsGraphBytes)
                })
              }
              if (this.ui.detail !== undefined && this.ui.detail.swapRssAvailable) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_swap'),
                  displayValue: dashboardTraffic(this.ui.detail.swapRssBytes)
                })
              }
              MemoryMetricRow({
                label: $r('app.string.dash_memory_private_total'),
                displayValue: dashboardTraffic(this.ui.privateDirtyBytes + this.ui.privateCleanBytes)
              })
              MemoryMetricRow({
                label: $r('app.string.dash_memory_shared_total'),
                displayValue: dashboardTraffic(this.ui.sharedDirtyBytes + this.ui.sharedCleanBytes)
              })
              if (this.ui.vssBytes > 0) {
                MemoryMetricRow({
                  label: $r('app.string.dash_memory_vss'),
                  displayValue: dashboardTraffic(this.ui.vssBytes)
                })
              }
            }
            .width('100%')
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 16 })
      }
    }
    .width('100%')
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.tileBackground)
    .clip(true)
  }

  build() {
    ScrollSheet({
      heading: $r('app.string.card_memory'),
      showClose: true,
      scroller: this.detailScroller,
      actions: (): void => { this.HeaderActions(); },
      onClose: (): void => { this.onClose(); }
    }) {
      Scroll(this.detailScroller) {
        Column({ space: 14 }) {
          this.OverviewSection()
          this.AppCard()
          this.CoreCard()
          if (this.hasUiDiagnostics() || this.hasCoreDiagnostics()) {
            this.DiagnosticsCard()
          }
          Text(this.stale || this.detailFailed ? $r('app.string.dash_memory_stale') :
            $r('app.string.dash_memory_pss_note'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(17)
            .fontColor(this.stale || this.detailFailed ? $r('app.color.warning') : $r('sys.color.font_tertiary'))
            .width('100%')
            .padding({ left: 4, right: 4 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 28 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.TopStart)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
    }
  }
}
