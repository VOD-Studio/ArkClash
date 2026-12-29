import { adaptiveSheet } from '../../components/WindowInsets';
import { ScrollControls } from '../../components/ScrollControls';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { accessibility } from '@kit.AccessibilityKit';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { connection, Connection } from '../../client/Connection';
import { mitmSummary } from '../../client/Mitm';
import { MITM_DOMAIN_LIMIT, mitmDomainHost } from '../../client/MitmDomains';
import { cloneMitmSettings, MitmSettings, readMitmSettings, saveMitmSettings } from '../../client/MitmSettings';
import { ObjectActionSheet, SheetActionItem, SheetObjectHeader } from '../../components/ActionSheet';
import { DestinationTitle } from '../../components/DestinationTitle';
import { HeaderMoreButton, MenuSwitch } from '../../components/HeaderMenu';
import { TieredMenu, TieredRow } from '../../components/TieredMenu';
import { HeaderSearch } from '../../components/HeaderSearch';
import { DestinationSearchState, destinationSearch, ScrollDestination } from '../../components/ScrollDestination';
import { EmptyState } from '../../components/EmptyState';
import { EmptyKind } from '../../components/IllustratedEmpty';
import { ScrollSheet } from '../../components/ScrollSheet';
import { HEADER_GAP, PAGE_GUTTER } from '../../components/Theme';
import { ConnectionMitmSheet } from './ConnectionMitmSheet';
import { ConnectionRecordDetails } from './RecordDetails';
import { RecordFilterChips } from './RecordFilters';
import {
  connectionRule, ConnectionRecordView, diagnosticEndpoint, recordHostOrIp, RequestFeed
} from './RecordLogic';
import { recordErrorText } from './RecordLabels';
import { ConnectionRecordList, RECORD_LIST_ANIMATION, recordListTransition } from './RecordList';
import { connectionRecords, ConnectionRecordsStore } from './RecordStores';
import { LatestPill } from './LatestPill';

let connectionPageOwnerSeq: number = 0;

// 连接元数据不能套用手动输入的 URL 提取逻辑，也不能回退到 IP 或远端地址。
function connectionMitmHost(host: string): string {
  return /[^a-zA-Z0-9.-]/.test(host) ? '' : mitmDomainHost(host);
}

interface ConnectionMitmPrompt {
  host: string;
  settings: MitmSettings;
}

@ComponentV2
export struct ConnectionsPage {
  private readonly owner: string = `connections-${++connectionPageOwnerSeq}`;
  @Local private appStyle: AppearanceState = appAppearance;
  @Param foreground: boolean = true;
  @Param initialFeed: RequestFeed = 'live';
  @Param initialQuery: string = '';
  @Param inSheet: boolean = false;
  @Event onAddRule: (target: string) => void = () => {};
  @Event onRuleTest: (target: string) => void = () => {};
  @Event onClose: () => void = () => {};
  @Local store: ConnectionRecordsStore = connectionRecords;
  @Local conn: Connection = connection;
  @Local shown: boolean = false;
  @Local searchShown: boolean = false;
  @Local detailsShown: boolean = false;
  @Local actionsShown: boolean = false;
  @Local actionRecord: ConnectionRecordView | undefined = undefined;
  @Local private mitmPrompt: ConnectionMitmPrompt | undefined = undefined;
  @Local private mitmShown: boolean = false;
  @Local private mitmSaving: boolean = false;
  private pendingMitmHost: string = '';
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
  private pendingConfirmKind: 'closeAll' | 'clearRecent' | undefined = undefined;
  private moreMenu: MenuSwitch = new MenuSwitch();
  // 抽屉内打开连接记录时隔离搜索状态，避免在宽屏分栏下覆写工具详情页标题栏的右侧操作键。
  private readonly sheetSearch: DestinationSearchState = new DestinationSearchState();
  private runtimeBoot: string = '';
  private runtimeRevision: number = 0;
  private runtimeReady: boolean = false;
  private readonly reduceMotionChanged = (enabled: boolean): void => { this.reduceMotion = enabled; };
  private readonly emptyTransition: TransitionEffect = recordListTransition();

  aboutToAppear(): void {
    this.reduceMotion = accessibility.isAnimationReduceEnabledSync();
    accessibility.onAnimationReduceStateChange(this.reduceMotionChanged);
    if (this.inSheet) {
      this.shown = true;
      this.syncLifecycle();
    }
  }

  aboutToDisappear(): void {
    accessibility.offAnimationReduceStateChange(this.reduceMotionChanged);
    this.shown = false;
    this.syncLifecycle();
    this.store.releaseRecords(this.owner);
  }

  @Monitor('foreground', 'conn.coreReady', 'conn.hostState', 'conn.bootId', 'conn.configRevision',
    'conn.state', 'conn.forward', 'conn.vpnCreated', 'conn.tunAttached', 'conn.listenersOpen')
  syncLifecycle(): void {
    const visible = this.shown && this.foreground;
    const ready = this.conn.coreReady && this.conn.hostState === 'running';
    const forwardingReady = this.conn.connected && !this.conn.busy;
    const changed = this.runtimeBoot !== this.conn.bootId || this.runtimeRevision !== this.conn.configRevision;
    const wasActive = this.active;
    const entering = visible && !wasActive;
    if (visible !== wasActive || changed || ready !== this.runtimeReady) {
      ++this.generation;
      if (visible && !this.mitmSaving && (this.mitmShown || this.pendingMitmHost !== '')) {
        this.toast($r('app.string.records_mitm_conflict'));
      }
      this.pendingMitmHost = '';
      // 写入成功也会触发同一内核的热重载，保留本次提交直到收到保存结果。
      if (!visible || !this.mitmSaving || this.runtimeBoot !== this.conn.bootId) { this.mitmShown = false; }
    }
    this.active = visible;
    this.runtimeReady = ready;
    if (changed) { this.runtimeBoot = this.conn.bootId; this.runtimeRevision = this.conn.configRevision; }
    if (!forwardingReady && this.confirmKind === 'closeAll') { this.confirmShown = false; }
    if (entering) {
      this.store.setListAnimation((apply: () => void): void => {
        if (this.active && !this.reduceMotion) {
          this.getUIContext().animateTo(RECORD_LIST_ANIMATION, apply);
        } else { apply(); }
      }, this.owner);
    }
    if (!visible) {
      this.store.setListAnimation(undefined, this.owner);
      this.store.setVisible(false, this.owner);
    }
    if (!visible || changed) {
      this.detailsShown = false;
      this.actionsShown = false;
      this.actionRecord = undefined;
      this.confirmShown = false;
      if (changed || (wasActive && !this.store.visible)) {
        this.store.select('');
        this.store.clearNotice();
      }
    }
    this.store.setConnection(ready, this.conn.bootId, this.conn.configRevision, forwardingReady);
    if (visible) { this.store.setVisible(true, this.owner); }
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
    else if (notice === 'cleared') { this.toast($r('app.string.records_cleared')); }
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
  get emptyKind(): EmptyKind {
    if (this.store.ready && (this.store.error !== '' || this.store.streamState === 'failed')) { return 'failed'; }
    return this.store.ready && this.store.synced && this.store.totalRecords > 0 ? 'noMatch' : 'empty';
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

  private canOpenSheet(): boolean {
    return this.active && !this.actionOpen && !this.detailsShown && !this.actionsShown && !this.confirmShown &&
      !this.detailOpen && !this.confirmationOpen && this.pendingMitmHost === '' &&
      this.mitmPrompt === undefined && !this.mitmSaving;
  }

  private openDetails(id: string): void {
    if (!this.canOpenSheet()) { return; }
    this.store.select(id);
    this.detailsShown = this.store.selected !== undefined;
  }

  private openRowActions(view: ConnectionRecordView): void {
    if (!this.canOpenSheet()) { return; }
    this.actionRecord = view;
    this.actionsShown = true;
  }

  private requestMitm(view: ConnectionRecordView | undefined): void {
    if (!this.active || view === undefined || (!this.detailsShown && !this.actionsShown)) { return; }
    this.pendingMitmHost = connectionMitmHost(view.connection.metadata.host);
    this.detailsShown = false;
    this.actionsShown = false;
  }

  private async openPendingMitm(): Promise<void> {
    const host = this.pendingMitmHost;
    if (!this.active || host === '') { return; }
    const generation = this.generation;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const settings = await readMitmSettings(context.filesDir);
      if (!this.isCurrent(generation)) { return; }
      if (settings.hostname.some((name: string): boolean => connectionMitmHost(name) === host)) {
        this.toast($r('app.string.records_mitm_duplicate'));
      } else if (settings.hostname.length >= MITM_DOMAIN_LIMIT) {
        this.toast($r('app.string.records_mitm_limit', MITM_DOMAIN_LIMIT));
      } else {
        this.mitmPrompt = { host: host, settings: settings };
        this.mitmShown = true;
      }
    } catch (_error) {
      if (this.isCurrent(generation)) { this.toast($r('app.string.records_mitm_load_failed')); }
    } finally {
      if (this.isCurrent(generation)) { this.pendingMitmHost = ''; }
    }
  }

  private async confirmMitm(): Promise<void> {
    const prompt = this.mitmPrompt;
    if (!this.active || !this.mitmShown || this.mitmSaving || prompt === undefined) { return; }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const generation = this.generation;
    this.mitmSaving = true;
    try {
      const next = cloneMitmSettings(prompt.settings);
      next.hostname.push(prompt.host);
      const saved = await saveMitmSettings(context, prompt.settings.revision, next);
      if (!this.active || !this.mitmShown || this.mitmPrompt !== prompt) { return; }
      this.mitmShown = false;
      if (!saved.enabled && !saved.tlsEnabled) { this.toast($r('app.string.records_mitm_saved_both_off')); }
      else if (!saved.enabled) { this.toast($r('app.string.records_mitm_saved_managed_off')); }
      else if (!saved.tlsEnabled) { this.toast($r('app.string.records_mitm_saved_tls_off')); }
      else { this.toast($r('app.string.records_mitm_saved')); }
      mitmSummary.refresh(context.filesDir, this.runtimeReady);
      if (this.isCurrent(generation) && this.runtimeReady && !this.conn.busy) {
        this.conn.recheck(context).catch((): void => {});
      }
    } catch (error) {
      if (!this.active || !this.mitmShown || this.mitmPrompt !== prompt) { return; }
      if ((error as Error).message === 'mitm_settings_conflict') {
        this.mitmShown = false;
        this.toast($r('app.string.records_mitm_conflict'));
      } else {
        this.toast($r('app.string.records_mitm_save_failed'));
      }
    } finally {
      this.mitmSaving = false;
    }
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

  // 确认弹窗按设计稿：贴底浮起的圆角卡，标题居中，左「取消」右红色确认。
  private openConfirm(kind: 'closeAll' | 'clearRecent'): void {
    if (!this.canOpenSheet()) { return; }
    if (kind === 'closeAll' && (!this.isLive() || !this.store.canAct)) { return; }
    if (kind === 'clearRecent' && (this.isLive() || !this.store.canClearRecent)) { return; }
    this.confirmKind = kind;
    this.confirmationOpen = true;
    const closeAll = kind === 'closeAll';
    this.getUIContext().showAlertDialog({
      title: closeAll ? $r('app.string.records_close_all_title') : $r('app.string.records_clear_requests_title'),
      message: closeAll ? $r('app.string.records_close_all_message', this.store.totalRecords) : '',
      alignment: DialogAlignment.Bottom,
      offset: { dx: 0, dy: -16 },
      cornerRadius: 32,
      transition: this.reduceMotion ? TransitionEffect.IDENTITY : undefined,
      autoCancel: true,
      buttons: [
        { value: $r('app.string.diagnostics_cancel'), fontColor: this.appStyle.palette.brand, action: (): void => {} },
        {
          value: closeAll ? $r('app.string.records_confirm_close_all') : $r('app.string.records_confirm_clear'),
          fontColor: $r('app.color.status_error'),
          action: (): void => { this.runConfirm(kind); }
        }
      ],
      cancel: (): void => {}
    });
    // 弹窗关闭不再回调，用一次延时放开重复点击的保护。
    setTimeout((): void => { this.confirmationOpen = false; }, 400);
  }

  private async runConfirm(kind: 'closeAll' | 'clearRecent'): Promise<void> {
    if (!this.active) { return; }
    if (kind === 'closeAll') {
      if (!this.store.canAct) { return; }
      await this.store.closeAll();
      return;
    }
    if (!this.store.canClearRecent) { return; }
    await this.store.clearRecent();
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
    if (key === 'mitm') { this.requestMitm(view); return; }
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
    if (connectionMitmHost(view.connection.metadata.host) !== '') {
      items.push({ key: 'mitm', label: $r('app.string.records_mitm_add'), icon: $r('sys.symbol.lock_shield') });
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
    if (this.inSheet) {
      Text(this.pageTitle())
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(20)
        .lineHeight(26)
        .fontWeight(600)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .flexShrink(1)
    } else {
      DestinationTitle({ titleText: this.pageTitle() })
    }
  }

  private sortKey(): string {
    return this.store.sort.column === 'time' ? 'time' : (this.store.sort.column === 'traffic' ? 'traffic' : 'speed');
  }

  // 菜单内容按设计稿：连接是 排序 / 只看 / 关闭全部连接，请求是 只看失败 / 清空记录。
  private moreRows(): TieredRow[] {
    const rows: TieredRow[] = [];
    if (this.isLive()) {
      rows.push({
        key: 'sort', label: $r('app.string.records_menu_sort'), icon: $r('sys.symbol.sort'),
        value: this.sortLabel(), selected: this.sortKey(),
        options: [
          { key: 'speed', label: $r('app.string.records_sort_speed') },
          { key: 'time', label: $r('app.string.records_sort_start_time') }
        ]
      });
      rows.push({
        key: 'route', label: $r('app.string.records_filter_only'), icon: $r('sys.symbol.slider_horizontal_2'),
        value: this.routeFilterLabel(), selected: this.activeRouteFilter(),
        options: [
          { key: '', label: $r('app.string.records_only_all') },
          { key: 'proxy', label: $r('app.string.records_only_proxy') },
          { key: 'direct', label: $r('app.string.records_only_direct') }
        ]
      });
      rows.push({
        key: 'closeAll', label: $r('app.string.diagnostics_close_all'), icon: $r('sys.symbol.xmark'),
        danger: true, divider: true, disabled: !this.store.canAct
      });
    } else {
      rows.push({
        key: 'failed', label: $r('app.string.records_only_failed'), icon: $r('sys.symbol.exclamationmark_circle'),
        checked: this.isOnlyFailed()
      });
      rows.push({
        key: 'clearRecent', label: $r('app.string.records_clear_requests'), icon: $r('sys.symbol.trash'),
        danger: true, divider: true, disabled: !this.store.canClearRecent
      });
    }
    return rows;
  }

  private onMoreRow(key: string): void {
    if (key === 'failed') {
      this.store.setFacetSingle('status', this.isOnlyFailed() ? '' : 'failed');
    } else if (key === 'closeAll' || key === 'clearRecent') {
      // 危险动作：等菜单完全消失（onMenuDisappear）后再弹确认框。
      this.pendingConfirmKind = key === 'closeAll' ? 'closeAll' : 'clearRecent';
    }
  }

  private onMoreOption(row: string, option: string): void {
    if (row === 'sort') {
      if (option === 'time') {
        this.store.setSort({ column: 'time', direction: 'desc' });
      } else {
        this.store.setSort({ column: '', direction: '' });
      }
    } else if (row === 'route') {
      this.store.setFacetSingle('route', option);
    }
  }

  @Builder
  MoreMenu() {
    TieredMenu({
      rows: this.moreRows(),
      motionEnabled: !this.reduceMotion,
      onRow: (key: string): void => this.onMoreRow(key),
      onOption: (row: string, option: string): void => this.onMoreOption(row, option),
      onClose: (): void => this.moreMenu.close()
    })
  }

  @Builder
  SearchHeading() {
    HeaderSearch({
      dest: this.inSheet ? this.sheetSearch : destinationSearch,
      title: (): void => this.PageTitle(),
      open: this.searchShown || this.store.query !== '',
      query: this.store.query,
      placeholder: this.searchPlaceholder(),
      searchLabel: this.searchPlaceholder(),
      clearLabel: $r('app.string.header_search_clear'),
      closeLabel: $r('app.string.header_search_close'),
      leadingGap: this.inSheet ? 0 : HEADER_GAP,
      trailingGap: this.inSheet ? 0 : HEADER_GAP,
      motionEnabled: !this.reduceMotion,
      onOpen: (): void => { this.searchShown = true; },
      onClose: (): void => { this.closeSearch(); },
      onQuery: (query: string): void => { this.store.setQuery(query); }
    })
  }

  @Builder
  HeaderMenus() {
    Row({ space: HEADER_GAP }) {
      HeaderMoreButton({
        menu: (): void => this.MoreMenu(),
        label: $r('app.string.diagnostics_more'),
        busy: this.store.actionPending,
        motionEnabled: !this.reduceMotion,
        menuSwitch: this.moreMenu,
        bareMenu: true,
        onMenuDisappear: (): void => {
          const kind = this.pendingConfirmKind;
          this.pendingConfirmKind = undefined;
          if (kind !== undefined) {
            this.openConfirm(kind);
          }
        }
      })
    }
    .height(this.inSheet ? 40 : '100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: this.inSheet ? 0 : PAGE_GUTTER })
  }

  @Builder
  DetailSheet() {
    ConnectionRecordDetails({
      record: this.store.selected,
      locationText: this.store.selectedLocation,
      live: this.isLive(),
      canClose: this.isLive() && this.store.canAct,
      canAddMitm: connectionMitmHost(this.store.selected?.connection.metadata.host ?? '') !== '',
      onAddMitm: (): void => { this.requestMitm(this.store.selected); },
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
  MitmSheetContent() {
    if (this.mitmPrompt !== undefined) {
      ConnectionMitmSheet({
        host: this.mitmPrompt.host,
        managed: this.mitmPrompt.settings.enabled,
        tlsEnabled: this.mitmPrompt.settings.tlsEnabled,
        saving: this.mitmSaving,
        onCancel: (): void => { if (!this.mitmSaving) { this.mitmShown = false; } },
        onConfirm: (): void => { this.confirmMitm(); }
      })
    }
  }

  @Builder
  ActionSheetContent() {
    if (this.actionRecord !== undefined) {
      Scroll() {
        ObjectActionSheet({
          header: this.actionHeader(this.actionRecord),
          actions: this.actionItems(this.actionRecord),
          dangerActions: this.actionDangerItems(),
          onAction: (key: string): void => { this.handleActionSheet(key); }
        })
      }
      .width('100%')
      .scrollBar(BarState.Off)
    }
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

  @Computed
  private get hasStatusContent(): boolean {
    if (this.store.preferenceError !== '') {
      return true;
    }
    return this.store.visibleRecords > 0 && (!this.store.ready ||
      this.store.error !== '' || this.store.streamState === 'failed' || this.store.streamState === 'retrying');
  }

  @Builder
  Body() {
    ScrollControls({ controls: (): void => this.FilterControls(), extendTop: !this.inSheet }) {
      Stack() {
          ConnectionRecordList({
            store: this.store,
            active: this.shown && this.foreground,
            reduceMotion: this.reduceMotion,
            outerControlsVisible: this.hasActiveFilters || this.hasStatusContent,
            onOpen: (id: string): void => { this.openDetails(id); },
            onActions: (record: ConnectionRecordView): void => { this.openRowActions(record); },
            onProxy: (name: string): void => { if (this.active) { this.store.toggleFacet('proxy', name); } }
          })
            .width('100%')
            .height('100%')
          if (this.store.visibleRecords === 0) {
            Scroll() {
              EmptyState({
                kind: this.emptyKind,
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
          // 暂停跟随且列表是空的时候，底部同样浮出「回到最新」胶囊。
          if (!this.isLive()) {
            Column() {
              LatestPill({
                shown: !this.store.following && this.store.visibleRecords === 0,
                label: $r('app.string.diagnostics_latest'),
                inspectorId: 'requests-follow-empty',
                reduceMotion: this.reduceMotion,
                onPress: (): void => { this.store.setFollowing(true); }
              })
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.End)
            .hitTestBehavior(HitTestMode.Transparent)
          }
        }
        .layoutWeight(1)
        .width('100%')
        Column().bindSheet($$this.detailsShown, this.DetailSheet, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.FIT_CONTENT,
          systemMaterial: this.appStyle.sheetMaterial(),
          showClose: false,
          onWillAppear: (): void => { this.detailOpen = true; },
          onDisappear: (): void => {
            this.detailOpen = false;
            this.store.select('');
            this.openPendingMitm();
          }
        }))
        Column().bindSheet($$this.actionsShown, this.ActionSheetContent, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.FIT_CONTENT,
          systemMaterial: this.appStyle.sheetMaterial(),
          showClose: false,
          onWillAppear: (): void => { this.actionOpen = true; },
          onDisappear: (): void => {
            this.actionOpen = false;
            this.actionRecord = undefined;
            this.openPendingMitm();
          }
        }))
        Column().bindSheet($$this.mitmShown, this.MitmSheetContent, adaptiveSheet({
          height: SheetSize.MEDIUM,
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          systemMaterial: this.appStyle.sheetMaterial(),
          showClose: false,
          dragBar: false,
          onWillDismiss: (action: DismissSheetAction): void => { if (!this.mitmSaving) { action.dismiss(); } },
          onDisappear: (): void => { this.mitmPrompt = undefined; }
        }))
    }
  }

  build() {
    if (this.inSheet) {
      ScrollSheet({
        titleContent: (): void => { this.SearchHeading(); },
        actions: this.searchShown || this.store.query !== '' ? undefined : (): void => { this.HeaderMenus(); },
        showClose: true,
        onClose: (): void => { this.onClose(); }
      }) {
        this.Body()
      }
    } else {
      ScrollDestination({
        heading: (): void => this.SearchHeading(),
        handleBack: (): boolean => this.closeSearchOnBack(),
        actions: (): void => this.HeaderMenus(),
        pageShown: (_reason: VisibilityChangeReason): void => { this.shown = true; this.syncLifecycle(); },
        pageHidden: (_reason: VisibilityChangeReason): void => { this.shown = false; this.syncLifecycle(); }
      }) {
        this.Body()
      }
    }
  }
}
