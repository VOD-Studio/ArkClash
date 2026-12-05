import { common } from '@kit.AbilityKit';
import { appUpdateState, AppUpdateState } from '../../client/AppUpdate';
import { BackgroundKeep, backgroundKeep } from '../../client/BackgroundKeep';
import { Connection, connection } from '../../client/Connection';
import { DiagnosticStats, diagnosticStats } from '../../client/Diagnostics';
import { GeneralSettingsState, generalSettingsState } from '../../client/GeneralSettings';
import { TrafficUsage, trafficUsage } from '../../client/TrafficUsage';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { formatBytes } from '../../components/Format';
import { HeaderSearch } from '../../components/HeaderSearch';
import { IllustratedEmpty } from '../../components/IllustratedEmpty';
import { ListRow } from '../../components/ListRow';
import { uiResourceText } from '../../components/ResourceText';
import { TabPage } from '../../components/TabPage';
import {
  CARD_RADIUS, PAGE_GUTTER, TAB_HEADER_HEIGHT, TAB_TITLE_LINE_HEIGHT, TAB_TITLE_SIZE
} from '../../components/Theme';
import { SettingsSection } from './SettingsSection';
import { ToolRoute } from './ToolRoutes';
import {
  buildToolSearchIndex, filterToolSearchItems, splitToolHighlight, ToolHighlightSegment, ToolSearchItem
} from './ToolSearchIndex';
import { toolsSummary, ToolsSummaryState } from './ToolsSummary';

class ToolsEntry {
  route: ToolRoute;
  icon: Resource;
  title: Resource;

  constructor(route: ToolRoute, icon: Resource, title: Resource) {
    this.route = route;
    this.icon = icon;
    this.title = title;
  }
}

/** 工具一级页：按工具 v3 设计稿分为 5 组，并支持标题栏原地展开搜索设置。 */
@ComponentV2
export struct ToolsPage {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private keep: BackgroundKeep = backgroundKeep;
  @Local private stats: DiagnosticStats = diagnosticStats;
  @Local private usage: TrafficUsage = trafficUsage;
  @Local private general: GeneralSettingsState = generalSettingsState;
  @Local private updates: AppUpdateState = appUpdateState;
  @Local private summary: ToolsSummaryState = toolsSummary;
  @Local private searching: boolean = false;
  @Local private searchQuery: string = '';
  @Param @Require scroller: Scroller;
  @Param topInset: number = 0;
  @Param visible: boolean = false;
  @Param reduceMotion: boolean = true;
  /** 系统返回时由宿主递增，搜索开着就先收起搜索。 */
  @Param closeSearchSignal: number = 0;
  @Event onScrollDirection: (down: boolean) => void = (_down: boolean): void => {};
  @Event onSearchingChanged: (searching: boolean) => void = (_searching: boolean): void => {};
  @Event onOpen: (route: ToolRoute) => void = (_route: ToolRoute): void => {};
  private readonly searchIndex: ToolSearchItem[] = buildToolSearchIndex();
  private readonly dailyEntries: ToolsEntry[] = [
    new ToolsEntry(ToolRoute.Run, $r('sys.symbol.play_circle'), $r('app.string.tools_run')),
    new ToolsEntry(ToolRoute.AccessControl, $r('sys.symbol.checkmark_shield'), $r('app.string.access_control_title')),
    new ToolsEntry(ToolRoute.LanSharing, $r('sys.symbol.nearby_devices'), $r('app.string.tools_lan_sharing')),
    new ToolsEntry(ToolRoute.Theme, $r('sys.symbol.paintpalette'), $r('app.string.tools_theme'))
  ];
  private readonly ruleEntries: ToolsEntry[] = [
    new ToolsEntry(ToolRoute.AddedRules, $r('sys.symbol.route'), $r('app.string.added_rules_title')),
    new ToolsEntry(ToolRoute.RuleTest, $r('sys.symbol.scope'), $r('app.string.tools_rule_test')),
    new ToolsEntry(ToolRoute.Extensions, $r('sys.symbol.square_stack_3d'), $r('app.string.tools_extensions'))
  ];
  private readonly networkKernelEntries: ToolsEntry[] = [
    new ToolsEntry(ToolRoute.Network, $r('sys.symbol.wifi'), $r('app.string.network_title')),
    new ToolsEntry(ToolRoute.DnsOverrides, $r('sys.symbol.wifi_router'), $r('app.string.tools_dns_settings')),
    new ToolsEntry(ToolRoute.SpeedSubscription, $r('sys.symbol.gauge_with_dots_needle_33percent'),
      $r('app.string.tools_speed_sub')),
    new ToolsEntry(ToolRoute.KernelResources, $r('sys.symbol.memory_module'), $r('app.string.tools_kernel_resources'))
  ];
  private readonly otherEntries: ToolsEntry[] = [
    new ToolsEntry(ToolRoute.Backup, $r('sys.symbol.cloud'), $r('app.string.backup_title')),
    new ToolsEntry(ToolRoute.About, $r('sys.symbol.info_circle'), $r('app.string.tools_about'))
  ];

  aboutToAppear(): void {
    this.summary.seedFromCache();
    this.syncVisibility();
  }

  aboutToDisappear(): void {
    this.stats.stop('tools');
    this.usage.stop('tools');
  }

  @Monitor('closeSearchSignal')
  handleCloseSearchSignal(): void {
    if (this.searching) {
      this.setSearchOpen(false);
    }
  }

  @Monitor('visible', 'conn.coreReady', 'conn.hostState', 'conn.bootId', 'conn.configRevision')
  syncVisibility(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context === undefined) {
      return;
    }
    const ready = this.conn.coreReady && this.conn.hostState === 'running';
    this.stats.observe(context.filesDir, this.visible, ready, this.conn.bootId, this.conn.configRevision, 'tools');
    this.usage.observe(context.filesDir, this.visible, ready, this.conn.bootId, 'tools');
    if (this.visible) {
      this.summary.refresh(context).catch((): void => {});
    }
  }

  private setSearchOpen(open: boolean): void {
    if (this.searching === open && (open || this.searchQuery === '')) {
      return;
    }
    this.searching = open;
    if (!open) {
      this.searchQuery = '';
    }
    this.onSearchingChanged(open);
  }

  private openFromSearch(route: ToolRoute): void {
    this.setSearchOpen(false);
    this.onOpen(route);
  }

  private recordEntries(): ToolsEntry[] {
    const list: ToolsEntry[] = [
      new ToolsEntry(ToolRoute.Connections, $r('sys.symbol.waveform_path_ecg_square'), $r('app.string.tools_connections')),
      new ToolsEntry(ToolRoute.Requests, $r('sys.symbol.list_bullet'), $r('app.string.tools_requests')),
      new ToolsEntry(ToolRoute.Dns, $r('sys.symbol.worldclock'), $r('app.string.tools_dns')),
      new ToolsEntry(ToolRoute.TrafficStats, $r('sys.symbol.histogram'), $r('app.string.tools_traffic_stats'))
    ];
    if (this.general.saved.captureLogs) {
      list.push(new ToolsEntry(ToolRoute.Logs, $r('sys.symbol.doc_plaintext'), $r('app.string.tools_logs')));
    }
    return list;
  }

  private lanPort(): number {
    const port = this.general.saved.ports?.mixed ?? 7890;
    return port > 0 ? port : 7890;
  }

  private hasAppUpdate(): boolean {
    const release = this.updates.release;
    return release !== undefined && (release.available !== '' || release.galleryUpdate);
  }

  private entryValue(route: ToolRoute): ResourceStr {
    switch (route) {
      case ToolRoute.Connections:
        return this.conn.connected && this.stats.synced ? `${this.stats.live}` : '';
      case ToolRoute.Requests:
        return this.conn.connected && this.stats.synced && this.stats.failed > 0 ?
          $r('app.string.tools_failed_count', this.stats.failed) : '';
      case ToolRoute.TrafficStats:
        return this.usage.days.length > 0 ?
          $r('app.string.tools_today_usage', formatBytes(this.usage.days[this.usage.days.length - 1])) : '';
      case ToolRoute.Run:
        if (!this.keep.enabled) {
          return $r('app.string.tools_run_foreground_only');
        }
        if (this.keep.permissionMissing) {
          return $r('app.string.run_keep_state_pending_auth');
        }
        switch (this.keep.state) {
          case 'active':
          case 'idle': return $r('app.string.run_keep_alive');
          case 'suspended': return $r('app.string.network_keep_alive_suspended');
          default: return $r('app.string.run_keep_state_attention');
        }
      case ToolRoute.AccessControl:
        if (this.summary.accessMode === 'trusted') {
          return $r('app.string.tools_access_whitelist', this.summary.accessCount);
        }
        if (this.summary.accessMode === 'blocked') {
          return $r('app.string.tools_access_blacklist', this.summary.accessCount);
        }
        return this.summary.loaded ? $r('app.string.tools_state_off') : '';
      case ToolRoute.LanSharing:
        return this.conn.allowLan ?
          $r('app.string.tools_lan_enabled', this.lanPort()) : $r('app.string.tools_state_off');
      case ToolRoute.AddedRules:
        return this.summary.loaded ? $r('app.string.tools_count_rules', this.summary.addedRulesCount) : '';
      case ToolRoute.Extensions:
        return this.summary.loaded ? $r('app.string.tools_count_items', this.summary.extensionTotal) : '';
      case ToolRoute.DnsOverrides:
        if (!this.summary.loaded) {
          return '';
        }
        return this.summary.dnsOverridden ? $r('app.string.tools_dns_overridden') : $r('app.string.tools_dns_follow');
      case ToolRoute.Backup:
        return this.summary.loaded && this.summary.backupDavBound ? $r('app.string.tools_backup_webdav_bound') : '';
      case ToolRoute.About:
        if (this.hasAppUpdate()) {
          return $r('app.string.tools_about_update_available');
        }
        return this.summary.appVersion !== '' ? `v${this.summary.appVersion}` : '';
      default:
        return '';
    }
  }

  private entryValueDot(route: ToolRoute): ResourceColor | undefined {
    switch (route) {
      case ToolRoute.Connections:
        return this.conn.connected && this.stats.synced ? $r('app.color.status_connected') : undefined;
      case ToolRoute.Requests:
        return this.conn.connected && this.stats.synced && this.stats.failed > 0 ?
          $r('app.color.status_error') : undefined;
      case ToolRoute.Run:
        if (!this.keep.enabled) {
          return $r('app.color.status_idle');
        }
        if (this.keep.permissionMissing) {
          return $r('app.color.status_error');
        }
        switch (this.keep.state) {
          case 'active':
          case 'idle': return $r('app.color.status_connected');
          case 'suspended': return $r('app.color.warning');
          default: return $r('app.color.status_error');
        }
      case ToolRoute.About:
        return this.hasAppUpdate() ? $r('app.color.status_error') : undefined;
      default:
        return undefined;
    }
  }

  private filteredSearchItems(): ToolSearchItem[] {
    const ui = this.getUIContext();
    return filterToolSearchItems(
      this.searchIndex,
      this.searchQuery,
      (item: ToolSearchItem): string => uiResourceText(ui, item.title),
      (item: ToolSearchItem): string => uiResourceText(ui, item.section)
    );
  }

  @Builder
  TitleText() {
    Text($r('app.string.tab_tools'))
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(TAB_TITLE_SIZE)
      .lineHeight(TAB_TITLE_LINE_HEIGHT)
      .fontWeight(600)
      .fontColor($r('sys.color.font_primary'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  @Builder
  Toolbar() {
    Row() {
      HeaderSearch({
        title: (): void => this.TitleText(),
        open: this.searching,
        query: this.searchQuery,
        placeholder: $r('app.string.tools_search_placeholder'),
        searchLabel: $r('app.string.tools_search_placeholder'),
        clearLabel: $r('app.string.header_search_clear'),
        closeLabel: $r('app.string.header_search_close'),
        matchCount: this.searchQuery.trim() !== '' ? this.filteredSearchItems().length : -1,
        motionEnabled: !this.reduceMotion,
        onOpen: (): void => this.setSearchOpen(true),
        onClose: (): void => this.setSearchOpen(false),
        onQuery: (nextQuery: string): void => { this.searchQuery = nextQuery; }
      })
        .layoutWeight(1)
    }
    .width('100%')
    .height(TAB_HEADER_HEIGHT)
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
  }

  @Builder
  SearchHitRow(item: ToolSearchItem) {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(item.icon)
          .fontSize(22)
          .fontColor([$r('sys.color.icon_secondary')])
      }
      .width(40)
      .height(40)
      .borderRadius(12)
      .backgroundColor(this.appStyle.palette.tileBackground)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)

      Column({ space: 2 }) {
        Text() {
          ForEach(splitToolHighlight(uiResourceText(this.getUIContext(), item.title), this.searchQuery),
            (segment: ToolHighlightSegment): void => {
              Span(segment.text)
                .fontColor(segment.highlighted ? this.appStyle.palette.brand : $r('sys.color.font_primary'))
            }, (segment: ToolHighlightSegment, index: number): string => `${index}:${segment.highlighted}:${segment.text}`)
        }
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .lineHeight(22)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(item.section)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .lineHeight(18)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(18)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .width('100%')
    .constraintSize({ minHeight: 64 })
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .stateStyles({
      pressed: {
        .backgroundColor($r('sys.color.interactive_pressed'))
      },
      normal: {
        .backgroundColor(Color.Transparent)
      }
    })
    .onClick((): void => this.openFromSearch(item.route))
  }

  @Builder
  SearchResults(hits: ToolSearchItem[]) {
    if (hits.length === 0) {
      Column() {
        IllustratedEmpty({
          kind: 'noMatch',
          motion: !this.reduceMotion,
          heading: $r('app.string.tools_search_empty_title'),
          hint: $r('app.string.tools_search_empty_hint')
        })
      }
      .width('100%')
      .height(420)
    } else {
      Column() {
        ForEach(hits, (item: ToolSearchItem, index: number): void => {
          if (index > 0) {
            Divider()
              .color(this.appStyle.palette.divider)
              .margin({ left: 66, right: 0 })
          }
          this.SearchHitRow(item)
        }, (item: ToolSearchItem): string => item.id)
      }
      .width('100%')
      .borderRadius(CARD_RADIUS)
      .clip(true)
      .backgroundColor(this.appStyle.palette.cardBackground)
    }
  }

  @Builder
  Content() {
    if (this.searchQuery.trim() !== '') {
      this.SearchResults(this.filteredSearchItems())
    } else {
      Column({ space: 20 }) {
        SettingsSection({
          heading: $r('app.string.tools_group_records'),
          rows: (): void => this.Rows(this.recordEntries())
        })
        SettingsSection({
          heading: $r('app.string.tools_group_daily'),
          rows: (): void => this.Rows(this.dailyEntries)
        })
        SettingsSection({
          heading: $r('app.string.tools_group_rules'),
          rows: (): void => this.Rows(this.ruleEntries)
        })
        SettingsSection({
          heading: $r('app.string.tools_group_network_kernel'),
          rows: (): void => this.Rows(this.networkKernelEntries)
        })
        SettingsSection({
          heading: $r('app.string.tools_other'),
          rows: (): void => this.Rows(this.otherEntries)
        })
      }
      .width('100%')
    }
  }

  build() {
    TabPage({
      customTitle: true,
      titleContent: (): void => this.Toolbar(),
      topInset: this.topInset,
      scroller: this.scroller,
      onScrollDirection: (down: boolean): void => this.onScrollDirection(down),
      content: (): void => this.Content()
    })
  }

  @Builder
  Rows(entries: ToolsEntry[]) {
    ForEach(entries, (entry: ToolsEntry, index: number): void => {
      if (index > 0) {
        Divider()
          .color(this.appStyle.palette.divider)
          .margin({ left: 54, right: 0 })
      }
      ListRow({
        icon: entry.icon,
        title: entry.title,
        value: this.entryValue(entry.route),
        valueDot: this.entryValueDot(entry.route),
        onTap: (): void => this.onOpen(entry.route)
      })
    }, (entry: ToolsEntry): string => entry.route)
  }
}
