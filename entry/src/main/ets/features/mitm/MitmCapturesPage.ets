import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { Connection, connection } from '../../client/Connection';
import {
  emptyMitmCaptureState, emptyMitmRuntimeStatus, fetchMitmCaptureState, fetchMitmStatus, MitmCaptureStateSnapshot,
  MitmRuntimeStatus, mitmSummary
} from '../../client/Mitm';
import {
  clearMitmCaptures, deleteMitmCapture, exportMitmHar, fetchMitmCaptures, MitmCaptureDetail,
  MitmCaptureRowItem, MitmCaptureStreamController, patchMitmCaptureRecording
} from '../../client/MitmCaptures';
import {
  DiagnosticExportSheet, ObjectActionSheet, SheetActionItem, SheetObjectHeader, showConfirmSheet
} from '../../components/ActionSheet';
import { isCapturedHttps, mitmFirstCapture } from '../../client/MitmFirstCapture';
import { fetchMitmScope, MitmScope } from '../../client/MitmScope';
import { cloneMitmSettings, MitmSettings, readMitmSettings, saveMitmSettings } from '../../client/MitmSettings';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { DestinationTitle } from '../../components/DestinationTitle';
import { EmptyState } from '../../components/EmptyState';
import { formatBytes } from '../../components/Format';
import { HeaderMoreButton, MenuSwitch } from '../../components/HeaderMenu';
import { HeaderSearch } from '../../components/HeaderSearch';
import { EmptyKind } from '../../components/IllustratedEmpty';
import { KeyedListSource } from '../../components/KeyedListSource';
import { LatestPill } from '../../components/LatestPill';
import { AMBIENT_FRAME_RATE } from '../../components/Motion';
import {
  RECORD_LIST_ANIMATION, recordListTransition, RecordListViewport
} from '../../components/RecordListBase';
import { PageLoad } from '../../components/PageLoad';
import { ScrollControls } from '../../components/ScrollControls';
import { ScrollDestination } from '../../components/ScrollDestination';
import { SheetIconButton } from '../../components/SheetParts';
import { HEADER_GAP, PAGE_GUTTER } from '../../components/Theme';
import { TieredMenu, TieredRow } from '../../components/TieredMenu';
import { adaptiveSheet } from '../../components/WindowInsets';
import { MitmPinningSheet } from './MitmCaSheet';
import { CapturePrompt, capturePrompt, CaptureReason, captureReason } from './MitmCaptureAdvice';
import { MitmEditKind, MitmEditor, MitmEditorHost } from './MitmEditor';
import { MitmScopeSheet } from './MitmScopeSheet';
import { MitmCaptureDetailSheet } from './MitmCaptureDetailSheet';
import { MitmCaptureRow } from './MitmCaptureRow';
import { mitmErrorText } from './MitmLabels';
import { MitmReplaySheet } from './MitmReplaySheet';

const CAPTURE_SEGMENTS: CapsuleSegOption[] = [
  { key: 'all', label: $r('app.string.records_only_all') },
  { key: '2xx', label: '2xx' },
  { key: 'err', label: '4xx·5xx' },
  { key: 'mod', label: $r('app.string.mitm_filter_modified') }
];

/** MITM 实时抓包工作台：支持 WebSocket 实时流、录制切换、多维筛选、内存水位线、详情抽屉、重放与脱敏 HAR 导出。 */
@ComponentV2
export struct MitmCapturesPage {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = true;
  @Event onGoConnect: () => void = (): void => {};
  @Event onOverview: () => void = (): void => {};

  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private capState: MitmCaptureStateSnapshot = emptyMitmCaptureState();
  @Local private pageLoad: PageLoad = new PageLoad();
  @Local private failed: boolean = false;
  @Local private scope?: MitmScope;
  @Local private status: MitmRuntimeStatus = emptyMitmRuntimeStatus();
  @Local private editor: MitmEditor = new MitmEditor();
  @Local private scopeSettings?: MitmSettings;
  @Local private scopeShown: boolean = false;
  @Local private pinningShown: boolean = false;
  private afterScope?: MitmEditKind | 'overview';
  private actionBusy: boolean = false;
  @Local private searchShown: boolean = false;
  @Local private query: string = '';
  @Local private segmentIndex: number = 0;
  @Local private methodFilter: string = '';
  @Local private onlyModified: boolean = false;
  @Local private visibleCount: number = 0;
  @Local private totalCount: number = 0;
  @Local private following: boolean = true;
  @Local private pendingCount: number = 0;
  @Local private animatedBatch: number = 0;
  @Local private togglingRecord: boolean = false;
  @Local private exporting: boolean = false;
  @Local private recordDotOpacity: number = 1;

  @Local private detailId: number = -1;
  @Local private detailShown: boolean = false;
  @Local private actionRow: MitmCaptureRowItem | undefined = undefined;
  @Local private actionShown: boolean = false;
  @Local private replayDetail: MitmCaptureDetail | undefined = undefined;
  @Local private replayShown: boolean = false;
  @Local private harSheetShown: boolean = false;

  private shown: boolean = false;
  @Local private active: boolean = false;
  private generation: number = 0;
  private pulseGen: number = 0;
  private pendingHarIds: number[] | undefined = undefined;
  private pendingHarRedact: boolean | undefined = undefined;
  private pendingMenuAction: 'exportHar' | 'replay' | 'clearAll' | undefined = undefined;
  private readonly moreMenu: MenuSwitch = new MenuSwitch();
  private readonly rows: KeyedListSource<MitmCaptureRowItem> = new KeyedListSource<MitmCaptureRowItem>();
  private readonly viewport: RecordListViewport = new RecordListViewport();
  private readonly arrivalTransition: TransitionEffect = recordListTransition(-8);
  private readonly emptyTransition: TransitionEffect = recordListTransition();
  private stream?: MitmCaptureStreamController;

  aboutToAppear(): void {
    this.stream = new MitmCaptureStreamController(
      (allRows: MitmCaptureRowItem[], isDelta: boolean, batch: number): void => {
        this.applyRows(allRows, isDelta, batch);
        if (isDelta && this.active) {
          if (mitmFirstCapture.phase !== 'done' && isCapturedHttps(allRows[0].summary)) {
            mitmFirstCapture.setPhase('done');
          }
          this.refreshCaptureStateOnly();
        }
      },
      (state: string): void => {
        if (!this.active) { return; }
        if (state === 'open') { this.loadEntries(); }
        if (state === 'failed') {
          this.failed = true;
          this.pageLoad.end(false, false);
        }
      },
      (): void => { if (this.active) { this.loadEntries(); } }
    );
  }

  aboutToDisappear(): void {
    this.shown = false;
    this.syncLifecycle();
    this.stopPulse();
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(message: ResourceStr): void {
    if (this.active) {
      this.getUIContext().getPromptAction().showToast({ message: message });
    }
  }

  @Monitor('foreground', 'conn.coreReady', 'conn.hostState', 'conn.bootId', 'conn.configRevision')
  syncLifecycle(): void {
    const visible = this.shown && this.foreground;
    const online = this.conn.coreReady && this.conn.hostState === 'running';
    this.active = visible;
    this.viewport.activate(visible);
    ++this.generation;
    this.stream?.stop();
    if (!visible || !online) {
      this.pageLoad.dispose();
      this.stopPulse();
      if (!online) {
        this.capState = emptyMitmCaptureState();
        this.scope = undefined;
        this.status = emptyMitmRuntimeStatus();
        this.stream?.clear();
      }
      return;
    }
    this.loadSnapshot();
  }

  @Computed
  get pulseEnabled(): boolean {
    return this.active && this.capState.enabled && this.capState.recording && !this.reduceMotion &&
      (this.totalCount > 0 || this.reason === 'waiting');
  }

  @Monitor('pulseEnabled')
  syncRecordPulse(): void {
    if (this.pulseEnabled) {
      const gen = ++this.pulseGen;
      this.getUIContext().animateTo({
        duration: 850,
        curve: Curve.EaseInOut,
        iterations: -1,
        playMode: PlayMode.Alternate,
        expectedFrameRateRange: AMBIENT_FRAME_RATE
      }, (): void => {
        if (gen === this.pulseGen) {
          this.recordDotOpacity = 0.32;
        }
      });
    } else {
      this.stopPulse();
    }
  }

  private stopPulse(): void {
    ++this.pulseGen;
    if (this.recordDotOpacity !== 1) {
      this.getUIContext().animateTo({ duration: 0 }, (): void => {
        this.recordDotOpacity = 1;
      });
    }
  }

  private async refreshCaptureStateOnly(): Promise<void> {
    const gen = this.generation;
    try {
      const filesDir = this.context().filesDir;
      const st = await fetchMitmCaptureState(filesDir);
      if (gen === this.generation && this.active) {
        this.capState = st;
      }
    } catch (_error) {}
  }

  private async loadSnapshot(): Promise<void> {
    const gen = this.generation;
    const filesDir = this.context().filesDir;
    this.failed = false;
    if (this.totalCount === 0) { this.pageLoad.begin(); }
    try {
      const st = await fetchMitmCaptureState(filesDir);
      if (st.enabled && gen === this.generation) { await mitmFirstCapture.load(this.context()); }
      if (gen !== this.generation || !this.active) { return; }
      this.capState = st;
      if (!st.enabled) {
        this.stream?.clear();
        this.pageLoad.end(false, false);
        return;
      }
      // 先建立订阅，等打开后再取快照，首次请求不会落在两者的间隙中。
      this.stream?.start(filesDir);
    } catch (_error) {
      if (gen === this.generation) {
        this.failed = true;
        this.pageLoad.end(false, false);
      }
    }
  }

  private async loadEntries(): Promise<void> {
    const gen = this.generation;
    const filesDir = this.context().filesDir;
    try {
      const batch = this.stream?.currentBatch;
      const entries = await fetchMitmCaptures(filesDir, 300);
      if (gen !== this.generation || !this.active) { return; }
      if (mitmFirstCapture.phase !== 'done' && entries.some(isCapturedHttps)) {
        mitmFirstCapture.setPhase('done');
      }
      if (batch === this.stream?.currentBatch || entries.length > 0) { this.stream?.loadSnapshot(entries); }
      if (this.totalCount === 0) { await this.loadScope(gen); }
      if (gen !== this.generation || !this.active) { return; }
      this.failed = false;
      mitmSummary.refresh(filesDir, true).catch((): void => {});
    } catch (_error) {
      if (gen === this.generation) { this.failed = true; }
    } finally {
      if (gen === this.generation) { this.pageLoad.end(this.totalCount > 0, !this.reduceMotion); }
    }
  }

  private async loadScope(gen: number): Promise<void> {
    const filesDir = this.context().filesDir;
    const scope = await fetchMitmScope(filesDir);
    if (gen !== this.generation || !this.active) { return; }
    const status = scope.tlsTargets ? await fetchMitmStatus(filesDir) : emptyMitmRuntimeStatus();
    if (gen !== this.generation || !this.active) { return; }
    this.scope = scope;
    this.status = status;
  }

  private matchesFilters(item: MitmCaptureRowItem): boolean {
    const s = item.summary;
    if (this.segmentIndex === 1) {
      if (s.response_status === null || s.response_status < 200 || s.response_status >= 300) {
        return false;
      }
    } else if (this.segmentIndex === 2) {
      const isErr = s.status === 'error' || s.status === 'failed' ||
        (s.response_status !== null && s.response_status >= 400);
      if (!isErr) {
        return false;
      }
    } else if (this.segmentIndex === 3) {
      const modified = s.short_circuited || s.rule_tags.length > 0 || s.effective_url !== s.original_url;
      if (!modified) {
        return false;
      }
    }
    if (this.onlyModified) {
      const modified = s.short_circuited || s.rule_tags.length > 0 || s.effective_url !== s.original_url;
      if (!modified) {
        return false;
      }
    }
    if (this.methodFilter !== '') {
      const isWs = s.ws_frame_count > 0 || s.response_status === 101;
      if (this.methodFilter === 'WS') {
        if (!isWs) { return false; }
      } else if (s.method.toUpperCase() !== this.methodFilter) {
        return false;
      }
    }
    const q = this.query.trim().toLowerCase();
    if (q !== '') {
      const hay = `${s.method} ${s.host} ${s.effective_url} ${s.original_url} ${s.response_status ?? ''} ${s.rule_tags.join(' ')}`.toLowerCase();
      if (!hay.includes(q)) {
        return false;
      }
    }
    return true;
  }

  private applyRows(allRows: MitmCaptureRowItem[], isDelta: boolean, batch: number, forceTop: boolean = false): void {
    this.totalCount = allRows.length;
    const filtered = allRows.filter((item: MitmCaptureRowItem): boolean => this.matchesFilters(item));
    if (isDelta && !this.following) {
      this.pendingCount++;
    }
    const animate = isDelta && this.active && !this.reduceMotion && this.following;
    this.animatedBatch = animate ? batch : 0;
    this.rows.replace(filtered, animate ? (apply: () => void): void => {
      this.getUIContext().animateTo(RECORD_LIST_ANIMATION, apply);
    } : undefined, isDelta);
    this.visibleCount = filtered.length;
    this.viewport.reconcile<MitmCaptureRowItem>(this.getUIContext(), this.rows, this.following, '', forceTop);
  }

  private refilter(forceTop: boolean = true): void {
    this.applyRows(this.stream?.currentRows ?? [], false, 0, forceTop);
  }

  private async toggleRecording(): Promise<void> {
    if (this.togglingRecord || !this.capState.enabled) {
      return;
    }
    this.togglingRecord = true;
    try {
      const next = await patchMitmCaptureRecording(this.context().filesDir, !this.capState.recording);
      this.capState = next;
      this.toast(next.recording ? $r('app.string.mitm_capture_resumed') : $r('app.string.mitm_capture_paused'));
      mitmSummary.refresh(this.context().filesDir, true).catch((): void => {});
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.togglingRecord = false;
    }
  }

  private async copyText(text: string): Promise<void> {
    if (text === '') { return; }
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      this.toast($r('app.string.diagnostics_copied'));
    } catch (_error) {
      this.toast($r('app.string.diagnostics_copy_failed'));
    }
  }

  private openClearConfirm(): void {
    if (this.totalCount === 0) {
      return;
    }
    this.getUIContext().showAlertDialog({
      title: $r('app.string.mitm_clear_captures_title'),
      message: $r('app.string.mitm_clear_captures_msg', this.totalCount),
      alignment: DialogAlignment.Bottom,
      offset: { dx: 0, dy: -16 },
      cornerRadius: 32,
      transition: this.reduceMotion ? TransitionEffect.IDENTITY : undefined,
      autoCancel: true,
      buttons: [
        { value: $r('app.string.action_cancel'), fontColor: this.appStyle.palette.brand, action: (): void => {} },
        {
          value: $r('app.string.mitm_clear_captures_confirm'),
          fontColor: $r('app.color.status_error'),
          action: (): void => { this.clearAll(); }
        }
      ],
      cancel: (): void => {}
    });
  }

  private async clearAll(): Promise<void> {
    try {
      await clearMitmCaptures(this.context().filesDir);
      this.stream?.clear();
      this.pendingCount = 0;
      this.following = true;
      this.syncLifecycle();
      this.toast($r('app.string.records_cleared'));
      mitmSummary.refresh(this.context().filesDir, true).catch((): void => {});
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    }
  }

  private async removeOne(id: number): Promise<void> {
    try {
      await deleteMitmCapture(this.context().filesDir, id);
      if (this.detailId === id) {
        this.detailShown = false;
      }
      this.stream?.removeById(id);
      if (this.totalCount === 0) { this.syncLifecycle(); }
      else { await this.refreshCaptureStateOnly(); }
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    }
  }

  private openHarExport(ids?: number[]): void {
    if (this.exporting) { return; }
    this.pendingHarIds = ids;
    this.pendingHarRedact = undefined;
    this.harSheetShown = true;
  }

  private async runHarExport(redact: boolean, ids?: number[]): Promise<void> {
    if (this.exporting) { return; }
    this.exporting = true;
    try {
      const ok = await exportMitmHar(this.context(), redact, ids);
      if (ok) {
        this.toast($r('app.string.mitm_har_exported'));
      }
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.exporting = false;
    }
  }

  private memoryRatio(): number {
    if (!this.capState.enabled || this.capState.max_memory <= 0) {
      return 0;
    }
    return Math.min(1, Math.max(0, this.capState.memory_bytes / this.capState.max_memory));
  }

  private moreRows(): TieredRow[] {
    return [
      {
        key: 'method',
        label: $r('app.string.mitm_filter_method'),
        icon: $r('sys.symbol.slider_horizontal_2'),
        value: this.methodFilter === '' ? $r('app.string.records_only_all') : this.methodFilter,
        selected: this.methodFilter,
        options: [
          { key: '', label: $r('app.string.records_only_all') },
          { key: 'GET', label: 'GET' },
          { key: 'POST', label: 'POST' },
          { key: 'PUT', label: 'PUT' },
          { key: 'DELETE', label: 'DELETE' },
          { key: 'WS', label: 'WebSocket' }
        ]
      },
      {
        key: 'modified',
        label: $r('app.string.mitm_filter_modified_only'),
        icon: $r('sys.symbol.wand_and_stars'),
        checked: this.onlyModified
      },
      {
        key: 'exportHar',
        label: $r('app.string.mitm_action_export_har'),
        icon: $r('sys.symbol.arrow_down_circle'),
        divider: true,
        disabled: this.totalCount === 0
      },
      {
        key: 'replay',
        label: $r('app.string.mitm_replay_custom'),
        icon: $r('sys.symbol.paperplane')
      },
      {
        key: 'clearAll',
        label: $r('app.string.mitm_clear_captures_title'),
        icon: $r('sys.symbol.trash'),
        danger: true,
        divider: true,
        disabled: this.totalCount === 0
      }
    ];
  }

  private onMoreRow(key: string): void {
    if (key === 'modified') {
      this.onlyModified = !this.onlyModified;
      this.refilter(true);
    } else if (key === 'exportHar' || key === 'replay' || key === 'clearAll') {
      this.pendingMenuAction = key as 'exportHar' | 'replay' | 'clearAll';
    }
  }

  private onMoreOption(row: string, option: string): void {
    if (row === 'method') {
      this.methodFilter = option;
      this.refilter(true);
    }
  }

  private closeSearch(): void {
    this.searchShown = false;
    if (this.query !== '') {
      this.query = '';
      this.refilter(true);
    }
  }

  private handleBack(): boolean {
    if (this.searchShown || this.query !== '') {
      this.closeSearch();
      return true;
    }
    return false;
  }

  @Computed
  get reason(): CaptureReason {
    return captureReason({
      hasRows: this.totalCount > 0, connected: this.conn.connected, loading: this.pageLoad.holding,
      failed: this.failed, enabled: this.capState.enabled, recording: this.capState.recording,
      scope: this.scope, pinning: this.status.pinning_events.length > 0 || this.status.pinning_bypasses.length > 0
    });
  }

  @Computed
  get prompt(): CapturePrompt {
    return capturePrompt(this.reason);
  }

  private emptyKind(): EmptyKind {
    if (this.reason === 'filtered') { return 'noMatch'; }
    if (this.reason === 'failed') { return 'failed'; }
    return this.reason === 'loading' ? this.pageLoad.kind : 'empty';
  }

  private async enableCapture(settings: MitmSettings, gen: number): Promise<void> {
    if (!this.active || gen !== this.generation || this.actionBusy) { return; }
    this.actionBusy = true;
    try {
      const next = cloneMitmSettings(settings);
      next.enabled = true;
      next.capture.enabled = true;
      await saveMitmSettings(this.context(), settings.revision, next);
      this.settingsSaved();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.actionBusy = false;
    }
  }

  private settingsSaved(): void {
    if (!this.active) { return; }
    this.toast($r('app.string.mitm_settings_saved'));
    this.syncLifecycle();
  }

  private async actOnEmpty(): Promise<void> {
    if (!this.active || this.actionBusy) { return; }
    const reason = this.reason;
    if (reason === 'filtered') {
      this.query = '';
      this.searchShown = false;
      this.segmentIndex = 0;
      this.methodFilter = '';
      this.onlyModified = false;
      this.refilter(true);
      return;
    }
    if (reason === 'disconnected') { this.onGoConnect(); return; }
    if (reason === 'failed') { this.syncLifecycle(); return; }
    if (reason === 'paused') { this.toggleRecording(); return; }
    if (reason === 'pinning') { this.pinningShown = true; return; }
    if (reason === 'loading') { return; }
    const gen = this.generation;
    this.actionBusy = true;
    try {
      const settings = await readMitmSettings(this.context().filesDir);
      if (gen !== this.generation || !this.active || this.reason !== reason || this.totalCount > 0) { return; }
      if (reason === 'disabled') {
        showConfirmSheet(this.getUIContext(), {
          title: $r('app.string.mitm_capture_enable'),
          message: settings.enabled ? $r('app.string.mitm_capture_enable_hint') :
            $r('app.string.mitm_capture_enable_managed_hint'),
          actions: [{
            label: settings.enabled ? $r('app.string.mitm_capture_enable') : $r('app.string.mitm_capture_enable_managed'),
            role: 'primary', action: (): void => { this.enableCapture(settings, gen); }
          }],
          cancelLabel: $r('app.string.action_cancel')
        });
      } else if (reason === 'domains' || reason === 'filterEmpty') {
        this.editor.open(reason === 'domains' ? 'domains' : 'capture', settings);
      } else {
        this.scopeSettings = settings;
        this.scopeShown = true;
      }
    } catch (_error) {
      this.toast($r('app.string.mitm_settings_unavailable'));
    } finally {
      this.actionBusy = false;
    }
  }

  private actionHeader(row: MitmCaptureRowItem): SheetObjectHeader {
    return {
      badgeText: row.summary.method.slice(0, 3).toUpperCase(),
      badgeTint: 'brand',
      title: row.summary.host,
      subtitle: row.summary.effective_url || row.summary.original_url
    };
  }

  private actionItems(): SheetActionItem[] {
    return [
      { key: 'copyUrl', label: $r('app.string.mitm_action_copy_url'), icon: $r('sys.symbol.rectangle_on_rectangle') },
      { key: 'detail', label: $r('app.string.mitm_action_open_detail'), icon: $r('sys.symbol.info_circle') },
      { key: 'exportHar', label: $r('app.string.mitm_action_export_har'), icon: $r('sys.symbol.arrow_down_circle') }
    ];
  }

  @Builder
  PageTitle() {
    DestinationTitle({ titleText: $r('app.string.mitm_captures_title') })
  }

  @Builder
  SearchHeading() {
    HeaderSearch({
      title: (): void => this.PageTitle(),
      open: this.searchShown || this.query !== '',
      query: this.query,
      placeholder: $r('app.string.mitm_captures_search'),
      searchLabel: $r('app.string.mitm_captures_search'),
      clearLabel: $r('app.string.header_search_clear'),
      closeLabel: $r('app.string.header_search_close'),
      leadingGap: HEADER_GAP,
      trailingGap: HEADER_GAP,
      motionEnabled: !this.reduceMotion,
      onOpen: (): void => { this.searchShown = true; },
      onClose: (): void => this.closeSearch(),
      onQuery: (q: string): void => {
        this.query = q;
        this.refilter(true);
      }
    })
  }

  @Builder
  MoreMenuBuilder() {
    TieredMenu({
      rows: this.moreRows(),
      motionEnabled: !this.reduceMotion,
      onRow: (key: string): void => this.onMoreRow(key),
      onOption: (row: string, opt: string): void => this.onMoreOption(row, opt),
      onClose: (): void => this.moreMenu.close()
    })
  }

  @Builder
  HeaderActions() {
    Row({ space: HEADER_GAP }) {
      if (this.capState.enabled) {
        SheetIconButton({
          icon: this.capState.recording ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'),
          iconColor: this.capState.recording ? $r('app.color.status_error') : this.appStyle.palette.brand,
          label: this.capState.recording ? $r('app.string.mitm_pause_capture') : $r('app.string.mitm_resume_capture'),
          busy: this.togglingRecord,
          motionEnabled: !this.reduceMotion,
          onPress: (): void => { this.toggleRecording(); }
        })
          .opacity(this.capState.recording ? this.recordDotOpacity : 1)
      }
      HeaderMoreButton({
        menu: (): void => this.MoreMenuBuilder(),
        label: $r('app.string.diagnostics_more'),
        busy: this.exporting,
        motionEnabled: !this.reduceMotion,
        menuSwitch: this.moreMenu,
        bareMenu: true,
        onMenuDisappear: (): void => {
          const act = this.pendingMenuAction;
          this.pendingMenuAction = undefined;
          if (act === 'exportHar') {
            this.openHarExport();
          } else if (act === 'replay') {
            this.replayDetail = undefined;
            this.replayShown = true;
          } else if (act === 'clearAll') {
            this.openClearConfirm();
          }
        }
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: PAGE_GUTTER })
  }

  @Builder
  FilterBar() {
    Column({ space: 8 }) {
      CapsuleSeg({
        options: CAPTURE_SEGMENTS,
        selectedIndex: this.segmentIndex,
        reduceMotion: this.reduceMotion,
        onSelect: (idx: number): void => {
          this.segmentIndex = idx;
          this.refilter(true);
        }
      })

      if (this.capState.enabled) {
        Row({ space: 10 }) {
          Stack({ alignContent: Alignment.Start }) {
            Row()
              .width('100%')
              .height(3)
              .borderRadius(1.5)
              .backgroundColor(this.appStyle.palette.track)
            Row()
              .width(`${Math.max(this.capState.entry_count > 0 ? 3 : 0, Math.round(this.memoryRatio() * 100))}%`)
              .height(3)
              .borderRadius(1.5)
              .backgroundColor(this.memoryRatio() > 0.85 ? $r('app.color.warning') : this.appStyle.palette.brand)
              .animation(this.reduceMotion ? { duration: 0 } : { duration: 240, curve: Curve.EaseOut })
          }
          .layoutWeight(1)

          Text(`${this.capState.entry_count}/${this.capState.max_entries} · ${formatBytes(this.capState.memory_bytes)}`)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(11.5)
            .fontFeature('"tnum" on')
            .fontColor($r('sys.color.font_tertiary'))
            .flexShrink(0)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 4, bottom: 8 })
  }

  @Builder
  DetailSheetBuilder() {
    if (this.detailId > 0) {
      MitmCaptureDetailSheet({
        captureId: this.detailId,
        reduceMotion: this.reduceMotion,
        onCopy: (text: string): void => { this.copyText(text); },
        onReplay: (d: MitmCaptureDetail): void => {
          this.detailShown = false;
          this.replayDetail = d;
          setTimeout((): void => { this.replayShown = true; }, 160);
        },
        onExportHar: (id: number): void => {
          this.detailShown = false;
          setTimeout((): void => { this.openHarExport([id]); }, 160);
        },
        onDelete: (id: number): void => { this.removeOne(id); },
        onClose: (): void => { this.detailShown = false; }
      })
    }
  }

  @Builder
  ActionSheetBuilder() {
    if (this.actionRow !== undefined) {
      ObjectActionSheet({
        header: this.actionHeader(this.actionRow),
        actions: this.actionItems(),
        dangerActions: [{ key: 'delete', label: $r('app.string.action_delete'), icon: $r('sys.symbol.trash'), danger: true }],
        onAction: (key: string): void => {
          const target = this.actionRow;
          this.actionShown = false;
          if (target === undefined) { return; }
          if (key === 'copyUrl') {
            this.copyText(target.summary.effective_url || target.summary.original_url);
          } else if (key === 'detail') {
            this.detailId = target.id;
            this.detailShown = true;
          } else if (key === 'exportHar') {
            setTimeout((): void => { this.openHarExport([target.id]); }, 160);
          } else if (key === 'delete') {
            this.removeOne(target.id);
          }
        }
      })
    }
  }

  @Builder
  ReplaySheetBuilder() {
    MitmReplaySheet({
      sourceDetail: this.replayDetail,
      reduceMotion: this.reduceMotion,
      onOpenCaptureId: (id: number): void => {
        this.replayShown = false;
        setTimeout((): void => {
          this.detailId = id;
          this.detailShown = true;
        }, 160);
      },
      onClose: (): void => { this.replayShown = false; }
    })
  }

  @Builder
  ScopeSheetBuilder() {
    if (this.scope !== undefined && this.scopeSettings !== undefined) {
      MitmScopeSheet({
        scope: this.scope, settings: this.scopeSettings,
        onEdit: (kind: MitmEditKind): void => { this.afterScope = kind; this.scopeShown = false; },
        onOverview: (): void => { this.afterScope = 'overview'; this.scopeShown = false; },
        onClose: (): void => { this.scopeShown = false; }
      })
    }
  }

  @Builder
  PinningSheetBuilder() {
    MitmPinningSheet({
      bypasses: this.status.pinning_bypasses, events: this.status.pinning_events,
      reduceMotion: this.reduceMotion, onClose: (): void => { this.pinningShown = false; }
    })
  }

  @Builder
  HarExportSheetBuilder() {
    DiagnosticExportSheet({
      titleText: $r('app.string.mitm_export_har_title'),
      subtitleText: $r('app.string.mitm_export_har_hint'),
      onSelect: (redact: boolean): void => {
        this.pendingHarRedact = redact;
        this.harSheetShown = false;
      }
    })
  }

  build() {
    ScrollDestination({
      heading: (): void => this.SearchHeading(),
      actions: (): void => this.HeaderActions(),
      handleBack: (): boolean => this.handleBack(),
      pageShown: (): void => {
        this.shown = true;
        this.syncLifecycle();
      },
      pageHidden: (): void => {
        this.shown = false;
        this.syncLifecycle();
      }
    }) {
      ScrollControls({ controls: (): void => this.FilterBar(), extendTop: true }) {
        Stack({ alignContent: Alignment.Bottom }) {
          List({ space: 8, scroller: this.viewport.scroller }) {
            LazyForEach(this.rows, (row: MitmCaptureRowItem): void => {
              ListItem() {
                MitmCaptureRow({
                  item: row,
                  activePage: this.active,
                  reduceMotion: this.reduceMotion,
                  onOpen: (id: number): void => {
                    this.detailId = id;
                    this.detailShown = true;
                  },
                  onActions: (target: MitmCaptureRowItem): void => {
                    this.actionRow = target;
                    this.actionShown = true;
                  }
                })
              }
              .transition(!this.reduceMotion && this.animatedBatch > 0 && row.arrivedBatch === this.animatedBatch ?
                this.arrivalTransition : TransitionEffect.IDENTITY)
            }, (row: MitmCaptureRowItem): string => row.key)
          }
          .width('100%')
          .height('100%')
          .cachedCount(6)
          .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 4, bottom: 28 })
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .clipContent(ContentClipMode.SAFE_AREA)
          .onAppear((): void => this.viewport.bind(this.active))
          .onDisAppear((): void => this.viewport.release())
          .onWillScroll((offsetY: number, _state: ScrollState, source: ScrollSource): void => {
            if (this.viewport.isUserAway(offsetY, source) && this.following) {
              this.following = false;
              this.viewport.pauseForUser();
            }
          })
          .onScrollIndex((first: number, last: number): void => {
            this.viewport.capture<MitmCaptureRowItem>(this.rows, first, last, (): void => {});
            if (first === 0 && !this.following && this.pendingCount === 0) {
              this.following = true;
            }
          })

          if (this.visibleCount === 0) {
            Scroll() {
              EmptyState({
                kind: this.emptyKind(),
                title: this.prompt.title,
                hint: this.prompt.hint,
                actionLabel: this.prompt.action,
                actionIcon: this.prompt.icon,
                motion: this.active && !this.reduceMotion,
                onAction: (): void => { this.actOnEmpty(); }
              })
            }
            .width('100%')
            .height('100%')
            .clipContent(ContentClipMode.SAFE_AREA)
            .transition(this.reduceMotion ? TransitionEffect.IDENTITY : this.emptyTransition)
          }

          LatestPill({
            shown: !this.following,
            label: this.pendingCount > 0 ?
              $r('app.string.mitm_back_to_latest_count', this.pendingCount) :
              $r('app.string.diagnostics_latest'),
            inspectorId: 'mitm-captures-latest',
            reduceMotion: this.reduceMotion,
            onPress: (): void => {
              this.following = true;
              this.pendingCount = 0;
              this.viewport.reconcile<MitmCaptureRowItem>(this.getUIContext(), this.rows, true, '', true);
            }
          })

          MitmEditorHost({
            editor: this.editor, reduceMotion: this.reduceMotion, onSaved: (): void => this.settingsSaved()
          })

          Column().bindSheet($$this.scopeShown, this.ScopeSheetBuilder, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS, height: SheetSize.LARGE, dragBar: false, showClose: false,
            systemMaterial: this.appStyle.sheetMaterial(),
            onDisappear: (): void => {
              const kind = this.afterScope;
              const settings = this.scopeSettings;
              this.afterScope = undefined;
              this.scopeSettings = undefined;
              if (!this.active || kind === undefined || settings === undefined) { return; }
              if (kind === 'overview') { this.onOverview(); }
              else { this.editor.open(kind, settings); }
            }
          }))

          Column().bindSheet($$this.pinningShown, this.PinningSheetBuilder, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS, height: SheetSize.LARGE, dragBar: false, showClose: false,
            systemMaterial: this.appStyle.sheetMaterial()
          }))

          Column().bindSheet($$this.detailShown, this.DetailSheetBuilder, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            height: SheetSize.LARGE,
            dragBar: false,
            showClose: false,
            systemMaterial: this.appStyle.sheetMaterial()
          }, true))

          Column().bindSheet($$this.actionShown, this.ActionSheetBuilder, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            height: SheetSize.FIT_CONTENT,
            showClose: false,
            systemMaterial: this.appStyle.sheetMaterial()
          }))

          Column().bindSheet($$this.replayShown, this.ReplaySheetBuilder, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            height: SheetSize.LARGE,
            dragBar: false,
            showClose: false,
            keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
            systemMaterial: this.appStyle.sheetMaterial()
          }, true))

          Column().bindSheet($$this.harSheetShown, this.HarExportSheetBuilder, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            height: SheetSize.FIT_CONTENT,
            showClose: false,
            systemMaterial: this.appStyle.sheetMaterial(),
            onDisappear: (): void => {
              const redact = this.pendingHarRedact;
              const ids = this.pendingHarIds;
              this.pendingHarRedact = undefined;
              this.pendingHarIds = undefined;
              if (redact !== undefined) {
                this.runHarExport(redact, ids);
              }
            }
          }))
        }
        .width('100%')
        .layoutWeight(1)
      }
    }
  }
}
