import { ScrollControls } from '../../components/ScrollControls';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { accessibility } from '@kit.AccessibilityKit';
import { common } from '@kit.AbilityKit';
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { connection, Connection } from '../../client/Connection';
import { ObjectActionSheet, SheetActionItem, SheetObjectHeader } from '../../components/ActionSheet';
import { AppGlyph } from '../../components/AppGlyph';
import { DestinationTitle } from '../../components/DestinationTitle';
import { HeaderSearch } from '../../components/HeaderSearch';
import { ScrollDestination } from '../../components/ScrollDestination';
import { EmptyState } from '../../components/EmptyState';
import {
  COMPACT_TITLE_LINE_HEIGHT, COMPACT_TITLE_SIZE, HEADER_ACTION, HEADER_GAP, HEADER_ICON_SIZE, PAGE_GUTTER
} from '../../components/Theme';
import { ConnectionRecordDetails } from './RecordDetails';
import { RecordFilterChips, recordGroupingText } from './RecordFilters';
import {
  connectionRule, ConnectionRecordView, diagnosticEndpoint, RecordGrouping, recordHostOrIp, RequestFeed
} from './RecordLogic';
import { recordErrorText } from './RecordLabels';
import { ConnectionRecordList, RECORD_LIST_ANIMATION, recordListTransition } from './RecordList';
import { connectionRecords, ConnectionRecordsStore } from './RecordStores';

const CONNECTION_GROUPINGS: RecordGrouping[] = ['none', 'host', 'rule', 'exit'];
const MORE_MENU_WIDTH = 228;

@ComponentV2
export struct ConnectionsPage {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param foreground: boolean = true;
  @Param initialFeed: RequestFeed = 'live';
  @Param initialQuery: string = '';
  @Event onAddRule: (target: string) => void = () => {};
  @Event onRuleTest: (target: string) => void = () => {};
  @Local store: ConnectionRecordsStore = connectionRecords;
  @Local conn: Connection = connection;
  @Local shown: boolean = false;
  @Local searchShown: boolean = false;
  @Local detailsShown: boolean = false;
  @Local actionsShown: boolean = false;
  @Local actionRecord: ConnectionRecordView | undefined = undefined;
  @Local confirmKind: '' | 'closeAll' | 'clearRecent' = '';
  @Local confirmShown: boolean = false;
  @Local preferencePending: boolean = false;
  @Local reduceMotion: boolean = true;
  private active: boolean = false;
  private initialQueryApplied: boolean = false;
  private generation: number = 0;
  private consumedNotice: number = 0;
  private detailOpen: boolean = false;
  private actionOpen: boolean = false;
  private confirmationOpen: boolean = false;
  private runtimeBoot: string = '';
  private runtimeRevision: number = 0;
  private runtimeReady: boolean = false;
  private readonly reduceMotionChanged = (enabled: boolean): void => { this.reduceMotion = enabled; };
  private readonly emptyTransition: TransitionEffect = recordListTransition();

  aboutToAppear(): void {
    this.reduceMotion = accessibility.isAnimationReduceEnabledSync();
    accessibility.onAnimationReduceStateChange(this.reduceMotionChanged);
  }

  aboutToDisappear(): void {
    accessibility.offAnimationReduceStateChange(this.reduceMotionChanged);
    this.shown = false;
    this.syncLifecycle();
  }

  @Monitor('foreground', 'conn.coreReady', 'conn.hostState', 'conn.bootId', 'conn.configRevision',
    'conn.state', 'conn.forward', 'conn.vpnCreated', 'conn.tunAttached', 'conn.listenersOpen')
  syncLifecycle(): void {
    const visible = this.shown && this.foreground;
    const ready = this.conn.coreReady && this.conn.hostState === 'running';
    const forwardingReady = this.conn.connected && !this.conn.busy;
    const changed = this.runtimeBoot !== this.conn.bootId || this.runtimeRevision !== this.conn.configRevision;
    const entering = visible && !this.active;
    if (visible !== this.active || changed || ready !== this.runtimeReady) { ++this.generation; }
    this.active = visible;
    this.runtimeReady = ready;
    if (changed) { this.runtimeBoot = this.conn.bootId; this.runtimeRevision = this.conn.configRevision; }
    if (!forwardingReady && this.confirmKind === 'closeAll') { this.confirmShown = false; }
    if (!visible || changed) {
      this.detailsShown = false;
      this.actionsShown = false;
      this.actionRecord = undefined;
      this.confirmShown = false;
      this.store.select('');
      this.store.clearNotice();
    }
    if (entering) {
      this.store.setListAnimation((apply: () => void): void => {
        if (this.active && !this.reduceMotion) {
          this.getUIContext().animateTo(RECORD_LIST_ANIMATION, apply);
        } else { apply(); }
      });
    }
    if (!visible) {
      this.store.setListAnimation();
      this.store.setVisible(false);
    }
    this.store.setConnection(ready, this.conn.bootId, this.conn.configRevision, forwardingReady);
    if (visible) { this.store.setVisible(true); }
    if (entering) { this.restore(this.generation); }
  }

  private isCurrent(generation: number): boolean {
    return this.active && generation === this.generation;
  }

  private async restore(generation: number): Promise<void> {
    if (!this.initialQueryApplied && this.initialQuery !== '') {
      this.initialQueryApplied = true;
      this.store.setQuery(this.initialQuery);
      this.searchShown = true;
    }
    try {
      await this.store.load(this.getUIContext().getHostContext() as common.UIAbilityContext,
        this.initialFeed, true);
    } catch (_error) {
      if (this.isCurrent(generation)) { this.toast($r('app.string.diagnostics_preferences_failed')); }
    }
  }

  private toast(message: ResourceStr): void {
    if (this.active) { this.getUIContext().getPromptAction().showToast({ message: message }); }
  }

  @Monitor('store.noticeSerial')
  consumeNotice(): void {
    if (this.store.noticeSerial === this.consumedNotice) { return; }
    this.consumedNotice = this.store.noticeSerial;
    const notice = this.store.notice;
    const error = this.store.noticeError;
    this.store.clearNotice();
    if (!this.active) { return; }
    if (notice === 'closed') { this.toast($r('app.string.diagnostics_closed')); }
    else if (notice === 'error') { this.toast(recordErrorText(error)); }
  }

  @Monitor('store.selectedId', 'store.version')
  syncSelection(): void {
    if (this.store.selected === undefined) { this.detailsShown = false; }
  }

  private isLive(): boolean {
    return this.initialFeed === 'live';
  }

  private pageTitle(): ResourceStr {
    return this.isLive() ? $r('app.string.tools_connections') : $r('app.string.tools_requests');
  }

  private searchPlaceholder(): ResourceStr {
    return this.isLive() ? $r('app.string.records_search_connections') : $r('app.string.records_search_requests');
  }

  @Computed
  get emptyTitle(): ResourceStr {
    if (!this.store.ready) { return $r('app.string.diagnostics_disconnected'); }
    if (this.store.error !== '') { return recordErrorText(this.store.error); }
    if (this.store.streamState === 'failed') { return $r('app.string.diagnostics_stream_failed'); }
    if (!this.store.synced) { return $r('app.string.diagnostics_connecting'); }
    return this.store.totalRecords > 0 ? $r('app.string.diagnostics_no_matches') :
      $r('app.string.diagnostics_no_records');
  }

  @Computed
  get emptyHint(): ResourceStr {
    if (!this.store.ready) { return $r('app.string.diagnostics_connect_hint'); }
    if (this.store.totalRecords > 0 && this.store.error === '' && this.store.synced) {
      return $r('app.string.diagnostics_adjust_filters');
    }
    return $r('app.string.diagnostics_collect_hint');
  }

  @Computed
  get emptyAction(): ResourceStr {
    if (this.store.ready && (this.store.error !== '' || this.store.streamState === 'failed')) {
      return $r('app.string.diagnostics_retry');
    }
    if (this.store.totalRecords > 0 && this.hasActiveFilters) {
      return $r('app.string.records_clear_filters');
    }
    return '';
  }

  @Computed
  get hasActiveFilters(): boolean {
    return Object.keys(this.store.facets).some((key: string): boolean => this.store.facets[key].length > 0);
  }

  private activeRouteFilter(): string {
    const selected = this.store.facets['route'];
    return selected !== undefined && selected.length > 0 ? selected[0] : '';
  }

  private isOnlyFailed(): boolean {
    const selected = this.store.facets['status'];
    return selected !== undefined && selected.includes('failed');
  }

  private sortLabel(): ResourceStr {
    if (this.store.sort.column === 'time') { return $r('app.string.records_sort_start_time'); }
    if (this.store.sort.column === 'traffic') { return $r('app.string.records_sort_traffic'); }
    return $r('app.string.records_sort_speed');
  }

  private routeFilterLabel(): ResourceStr {
    const value = this.activeRouteFilter();
    if (value === 'proxy') { return $r('app.string.records_only_proxy'); }
    if (value === 'direct') { return $r('app.string.records_only_direct'); }
    return $r('app.string.records_only_all');
  }

  private openDetails(id: string): void {
    if (!this.active || this.actionOpen || this.detailsShown || this.actionsShown ||
      this.confirmShown || this.detailOpen || this.confirmationOpen) { return; }
    this.store.select(id);
    this.detailsShown = this.store.selected !== undefined;
  }

  private openRowActions(view: ConnectionRecordView): void {
    if (!this.active || this.actionOpen || this.detailsShown || this.actionsShown ||
      this.confirmShown || this.detailOpen || this.confirmationOpen) { return; }
    this.actionRecord = view;
    this.actionsShown = true;
  }

  private async copyText(text: string): Promise<void> {
    if (!this.active || text === '') { return; }
    const generation = this.generation;
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      if (this.isCurrent(generation)) { this.toast($r('app.string.diagnostics_copied')); }
    } catch (_error) {
      if (this.isCurrent(generation)) { this.toast($r('app.string.diagnostics_copy_failed')); }
    }
  }

  private openConfirm(kind: 'closeAll' | 'clearRecent'): void {
    if (!this.active || this.detailsShown || this.actionsShown || this.confirmShown ||
      this.detailOpen || this.actionOpen || this.confirmationOpen) { return; }
    if (kind === 'closeAll' && (!this.isLive() || !this.store.canAct)) { return; }
    this.confirmKind = kind;
    this.confirmShown = true;
  }

  private async runConfirm(): Promise<void> {
    if (!this.active || !this.confirmShown) { return; }
    const generation = this.generation;
    if (this.confirmKind === 'closeAll') {
      if (!this.store.canAct) { return; }
      await this.store.closeAll();
      if (this.isCurrent(generation)) { this.confirmShown = false; }
      return;
    }
    if (this.confirmKind === 'clearRecent') {
      this.store.clearRecent();
      this.confirmShown = false;
      this.toast($r('app.string.records_cleared'));
    }
  }

  private async retryPreferences(): Promise<void> {
    if (!this.active || this.preferencePending) { return; }
    const generation = this.generation;
    this.preferencePending = true;
    try { await this.store.retryPreferences(); }
    catch (_error) {
      if (this.isCurrent(generation)) { this.toast($r('app.string.diagnostics_preferences_failed')); }
    } finally { this.preferencePending = false; }
  }

  private handleActionSheet(key: string): void {
    const view = this.actionRecord;
    this.actionsShown = false;
    if (view === undefined) { return; }
    const target = recordHostOrIp(view.connection);
    const endpoint = diagnosticEndpoint(
      view.connection.metadata.destinationIP || view.connection.metadata.host,
      view.connection.metadata.destinationPort
    );
    if (key === 'copy') {
      this.copyText(target || endpoint);
    } else if (key === 'rule' && target !== '') {
      this.onAddRule(target);
    } else if (key === 'test' && target !== '') {
      this.onRuleTest(target);
    } else if (key === 'close' && this.isLive() && this.store.canAct) {
      this.store.closeOne(view.connection.id);
    }
  }

  private actionHeader(view: ConnectionRecordView): SheetObjectHeader {
    const target = recordHostOrIp(view.connection);
    const exit = view.connection.chains[0] ?? '';
    const rule = connectionRule(view.connection);
    const sub = rule !== '' && exit !== '' ? `${rule} → ${exit}` : (rule || exit);
    return {
      badgeText: target !== '' ? target.charAt(0).toUpperCase() : '?',
      badgeTint: 'brand',
      title: target || $r('app.string.diagnostics_unknown'),
      subtitle: sub
    };
  }

  private actionItems(view: ConnectionRecordView): SheetActionItem[] {
    const items: SheetActionItem[] = [
      { key: 'copy', label: $r('app.string.records_action_copy_target'), icon: $r('sys.symbol.rectangle_on_rectangle') }
    ];
    if (recordHostOrIp(view.connection) !== '') {
      items.push({ key: 'rule', label: $r('app.string.records_action_add_rule'), icon: $r('sys.symbol.list_bullet') });
      items.push({ key: 'test', label: $r('app.string.records_action_test_address'), icon: $r('sys.symbol.scope') });
    }
    return items;
  }

  private actionDangerItems(): SheetActionItem[] {
    if (!this.isLive() || !this.store.canAct) { return []; }
    return [{ key: 'close', label: $r('app.string.diagnostics_close_one'), icon: $r('sys.symbol.xmark'), danger: true }];
  }

  private closeSearch(): void {
    this.searchShown = false;
    if (this.store.query !== '') { this.store.setQuery(''); }
  }

  private closeSearchOnBack(): boolean {
    if (!this.searchShown && this.store.query === '') { return false; }
    this.closeSearch();
    return true;
  }

  @Builder
  PageTitle() {
    DestinationTitle({ titleText: this.pageTitle() })
  }

  @Builder
  SortSubmenu() {
    Menu() {
      MenuItem({ content: $r('app.string.records_sort_speed') })
        .selected(this.store.sort.column === '' || this.store.sort.column === 'downloadSpeed')
        .selectIcon(true)
        .onClick((): void => { this.store.setSort({ column: '', direction: '' }); })
      MenuItem({ content: $r('app.string.records_sort_start_time') })
        .selected(this.store.sort.column === 'time')
        .selectIcon(true)
        .onClick((): void => { this.store.setSort({ column: 'time', direction: 'desc' }); })
      MenuItem({ content: $r('app.string.records_sort_traffic') })
        .selected(this.store.sort.column === 'traffic')
        .selectIcon(true)
        .onClick((): void => { this.store.setSort({ column: 'traffic', direction: 'desc' }); })
    }
    .font({ size: 15, weight: FontWeight.Normal })
  }

  @Builder
  RouteFilterSubmenu() {
    Menu() {
      MenuItem({ content: $r('app.string.records_only_all') })
        .selected(this.activeRouteFilter() === '')
        .selectIcon(true)
        .onClick((): void => { this.store.setFacetSingle('route', ''); })
      MenuItem({ content: $r('app.string.records_only_proxy') })
        .selected(this.activeRouteFilter() === 'proxy')
        .selectIcon(true)
        .onClick((): void => { this.store.setFacetSingle('route', 'proxy'); })
      MenuItem({ content: $r('app.string.records_only_direct') })
        .selected(this.activeRouteFilter() === 'direct')
        .selectIcon(true)
        .onClick((): void => { this.store.setFacetSingle('route', 'direct'); })
    }
    .font({ size: 15, weight: FontWeight.Normal })
  }

  @Builder
  GroupingSubmenu() {
    Menu() {
      ForEach(CONNECTION_GROUPINGS, (grouping: RecordGrouping) => {
        MenuItem({ content: recordGroupingText(grouping) })
          .selected(this.store.grouping === grouping)
          .selectIcon(true)
          .onClick((): void => { this.store.setGrouping(grouping); })
      }, (grouping: RecordGrouping): string => grouping)
    }
    .font({ size: 15, weight: FontWeight.Normal })
  }

  @Builder
  MoreMenu() {
    Menu() {
      if (this.isLive()) {
        MenuItem({
          content: $r('app.string.records_menu_sort'),
          labelInfo: this.sortLabel(),
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.sort')),
          builder: this.SortSubmenu
        })
      } else {
        MenuItem({
          content: $r('app.string.records_only_failed'),
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.exclamationmark_circle'))
        })
          .selected(this.isOnlyFailed())
          .selectIcon(true)
          .onClick((): void => {
            this.store.setFacetSingle('status', this.isOnlyFailed() ? '' : 'failed');
          })
      }
      MenuItem({
        content: $r('app.string.records_filter_only'),
        labelInfo: this.routeFilterLabel(),
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.slider_horizontal_2')),
        builder: this.RouteFilterSubmenu
      })
      MenuItem({
        content: $r('app.string.diagnostics_grouping'),
        labelInfo: recordGroupingText(this.store.grouping),
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.layer')),
        builder: this.GroupingSubmenu
      })
      MenuItemGroup() {
        if (this.isLive()) {
          MenuItem({
            content: $r('app.string.diagnostics_close_all'),
            symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.xmark')).fontColor([$r('app.color.status_error')])
          })
            .contentFontColor($r('app.color.status_error'))
            .enabled(this.store.canAct)
            .onClick((): void => { this.openConfirm('closeAll'); })
        } else {
          MenuItem({
            content: $r('app.string.records_clear_requests'),
            symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')).fontColor([$r('app.color.status_error')])
          })
            .contentFontColor($r('app.color.status_error'))
            .enabled(this.store.totalRecords > 0)
            .onClick((): void => { this.openConfirm('clearRecent'); })
        }
      }
    }
    .font({ size: 15, weight: FontWeight.Normal })
    .width(MORE_MENU_WIDTH)
    .subMenuExpandingMode(SubMenuExpandingMode.EMBEDDED_EXPAND)
  }

  @Builder
  SearchHeading() {
    HeaderSearch({
      title: (): void => this.PageTitle(),
      open: this.searchShown || this.store.query !== '',
      query: this.store.query,
      placeholder: this.searchPlaceholder(),
      searchLabel: this.searchPlaceholder(),
      clearLabel: $r('app.string.header_search_clear'),
      closeLabel: $r('app.string.header_search_close'),
      matchCount: this.store.query.trim() !== '' ? this.store.visibleRecords : -1,
      leadingGap: HEADER_GAP,
      trailingGap: HEADER_GAP,
      motionEnabled: !this.reduceMotion,
      onOpen: (): void => { this.searchShown = true; },
      onClose: (): void => { this.closeSearch(); },
      onQuery: (query: string): void => { this.store.setQuery(query); }
    })
  }

  @Builder
  HeaderMenus() {
    Row({ space: HEADER_GAP }) {
      Button({ type: ButtonType.Circle }) {
        if (this.store.actionPending) {
          LoadingProgress().width(HEADER_ICON_SIZE).height(HEADER_ICON_SIZE)
        } else {
          AppGlyph({ name: 'more', iconSize: HEADER_ICON_SIZE })
        }
      }
      .attributeModifier(HEADER_ACTION)
      .systemMaterial(this.appStyle.headerMaterial())
      .accessibilityText($r('app.string.diagnostics_more'))
      .bindMenu(this.MoreMenu)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: PAGE_GUTTER })
  }

  @Builder
  DetailSheet() {
    ConnectionRecordDetails({
      record: this.store.selected,
      live: this.isLive(),
      canClose: this.isLive() && this.store.canAct,
      onCopy: (text: string): void => { this.copyText(text); },
      onAddRule: (target: string): void => {
        this.detailsShown = false;
        this.onAddRule(target);
      },
      onRuleTest: (target: string): void => {
        this.detailsShown = false;
        this.onRuleTest(target);
      },
      onCloseConnection: (): void => {
        const id = this.store.selected?.connection.id ?? '';
        this.detailsShown = false;
        if (id !== '') { this.store.closeOne(id); }
      }
    })
  }

  @Builder
  ActionSheetContent() {
    if (this.actionRecord !== undefined) {
      ObjectActionSheet({
        header: this.actionHeader(this.actionRecord),
        actions: this.actionItems(this.actionRecord),
        dangerActions: this.actionDangerItems(),
        onAction: (key: string): void => { this.handleActionSheet(key); }
      })
    }
  }

  @Builder
  ConfirmSheet() {
    Scroll() {
      Column({ space: 18 }) {
        Text(this.confirmKind === 'closeAll' ?
          $r('app.string.diagnostics_close_all') : $r('app.string.records_clear_requests_title'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(COMPACT_TITLE_SIZE)
          .lineHeight(COMPACT_TITLE_LINE_HEIGHT)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
        Text(this.confirmKind === 'closeAll' ?
          $r('app.string.diagnostics_close_all_hint') : $r('app.string.records_clear_requests_hint'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15)
          .fontColor($r('sys.color.font_secondary'))
        Button() {
          Row({ space: 8 }) {
            if (this.store.actionPending) { LoadingProgress().width(18).height(18) }
            Text(this.confirmKind === 'closeAll' ?
              $r('app.string.records_confirm_close') : $r('app.string.records_confirm_clear'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.appStyle.palette.onBrand)
          }
        }
        .width('100%')
        .constraintSize({ minHeight: 48 })
        .backgroundColor($r('app.color.status_error'))
        .enabled(this.confirmKind === 'clearRecent' || this.store.canAct)
        .onClick((): void => { this.runConfirm(); })
        Button($r('app.string.diagnostics_cancel'))
          .fontFamily(this.appStyle.fontFamily)
          .width('100%')
          .constraintSize({ minHeight: 48 })
          .buttonStyle(ButtonStyleMode.NORMAL)
          .enabled(!this.store.actionPending)
          .onClick((): void => { this.confirmShown = false; })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 24, bottom: 28 })
    }
    .width('100%')
  }

  @Builder
  StatusContent() {
    if (this.store.visibleRecords > 0) {
      if (!this.store.ready) {
        Text($r('app.string.diagnostics_disconnected'))
          .fontFamily(this.appStyle.fontFamily).fontSize(13).fontColor($r('sys.color.font_secondary'))
          .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 6 })
      } else if (this.store.error !== '' || this.store.streamState === 'failed') {
        Row({ space: 8 }) {
          Text(this.emptyTitle).fontFamily(this.appStyle.fontFamily).fontSize(13)
            .fontColor($r('app.color.status_error')).layoutWeight(1)
          Button($r('app.string.diagnostics_retry')).fontFamily(this.appStyle.fontFamily).buttonStyle(ButtonStyleMode.NORMAL)
            .onClick((): void => { this.store.retry(); })
        }
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 6 })
      } else if (this.store.streamState === 'retrying') {
        Text($r('app.string.diagnostics_connecting'))
          .fontFamily(this.appStyle.fontFamily).fontSize(13).fontColor($r('sys.color.font_secondary'))
          .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 6 })
      }
    }
    if (this.store.interruptions > 0 || this.store.dropped > 0 || this.store.evicted > 0) {
      Text($r('app.string.diagnostics_gap', this.store.interruptions, this.store.dropped, this.store.evicted))
        .fontFamily(this.appStyle.fontFamily).fontSize(12).fontColor($r('sys.color.font_secondary'))
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 6 })
    }
    if (this.store.preferenceError !== '') {
      Row({ space: 8 }) {
        Text(recordErrorText(this.store.preferenceError)).fontFamily(this.appStyle.fontFamily).fontSize(13)
          .fontColor($r('app.color.status_error')).layoutWeight(1)
        Button($r('app.string.diagnostics_retry_preferences')).fontFamily(this.appStyle.fontFamily)
          .buttonStyle(ButtonStyleMode.NORMAL).enabled(!this.preferencePending)
          .onClick((): void => { this.retryPreferences(); })
      }
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 6 })
    }
  }

  @Builder
  FilterControls() {
    Column() {
      if (this.hasActiveFilters) {
        RecordFilterChips({
          facets: this.store.facets,
          onRemove: (field: string, option: string): void => { this.store.toggleFacet(field, option); }
        })
      }
      this.StatusContent()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    ScrollDestination({
      heading: (): void => this.SearchHeading(),
      handleBack: (): boolean => this.closeSearchOnBack(),
      actions: (): void => this.HeaderMenus(),
      pageShown: (_reason: VisibilityChangeReason): void => { this.shown = true; this.syncLifecycle(); },
      pageHidden: (_reason: VisibilityChangeReason): void => { this.shown = false; this.syncLifecycle(); }
    }) {
      ScrollControls({ controls: (): void => this.FilterControls() }) {
        Stack() {
          ConnectionRecordList({
            store: this.store,
            active: this.shown && this.foreground,
            reduceMotion: this.reduceMotion,
            onOpen: (id: string): void => { this.openDetails(id); },
            onActions: (record: ConnectionRecordView): void => { this.openRowActions(record); },
            onProxy: (name: string): void => { if (this.active) { this.store.toggleFacet('proxy', name); } }
          })
            .width('100%')
            .height('100%')
          if (this.store.visibleRecords === 0) {
            Scroll() {
              EmptyState({
                icon: $r('sys.symbol.connection'),
                title: this.emptyTitle,
                hint: this.emptyHint,
                actionLabel: this.emptyAction,
                onAction: (): void => {
                  if (this.store.error !== '' || this.store.streamState === 'failed') {
                    this.store.retry();
                  } else {
                    this.store.clearFacets();
                  }
                }
              })
            }
            .width('100%')
            .height('100%')
            .clipContent(ContentClipMode.SAFE_AREA)
            .transition(this.reduceMotion ? TransitionEffect.IDENTITY : this.emptyTransition)
          }
        }
        .layoutWeight(1)
        .width('100%')
        if (!this.store.following && !this.isLive() && this.store.visibleRecords === 0) {
          Button($r('app.string.diagnostics_latest'))
            .fontFamily(this.appStyle.fontFamily)
            .buttonStyle(ButtonStyleMode.NORMAL)
            .accessibilityDescription($r('app.string.diagnostics_paused'))
            .onClick((): void => { this.store.setFollowing(true); })
            .margin({ bottom: 8 })
        }
        Column().bindSheet($$this.detailsShown, this.DetailSheet, {
          height: SheetSize.FIT_CONTENT,
          preferType: SheetType.BOTTOM,
          systemMaterial: this.appStyle.sheetMaterial(),
          showClose: false,
          onWillAppear: (): void => { this.detailOpen = true; },
          onDisappear: (): void => { this.detailOpen = false; this.store.select(''); }
        })
        Column().bindSheet($$this.actionsShown, this.ActionSheetContent, {
          height: SheetSize.FIT_CONTENT,
          preferType: SheetType.BOTTOM,
          systemMaterial: this.appStyle.sheetMaterial(),
          showClose: false,
          onWillAppear: (): void => { this.actionOpen = true; },
          onDisappear: (): void => { this.actionOpen = false; this.actionRecord = undefined; }
        })
        Column().bindSheet($$this.confirmShown, this.ConfirmSheet, {
          height: SheetSize.FIT_CONTENT,
          preferType: SheetType.BOTTOM,
          systemMaterial: this.appStyle.sheetMaterial(),
          showClose: false,
          onWillAppear: (): void => { this.confirmationOpen = true; },
          onDisappear: (): void => { this.confirmationOpen = false; },
          onWillDismiss: (action: DismissSheetAction): void => {
            if (!this.store.actionPending || !this.active || !this.store.ready) { action.dismiss(); }
          }
        })
      }
    }
  }
}
