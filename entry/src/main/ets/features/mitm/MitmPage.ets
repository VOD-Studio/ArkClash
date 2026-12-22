import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { Connection, connection } from '../../client/Connection';
import {
  emptyMitmCaptureState, emptyMitmRuntimeStatus, exportMitmCaCertificate, fetchMitmCaptureState,
  fetchMitmModules, fetchMitmRewrites, fetchMitmScripts, fetchMitmScriptStore, fetchMitmStatus,
  MitmCaptureStateSnapshot, MitmModuleSummary, MitmRuleSummary, MitmRuntimeStatus, MitmScriptSummary,
  MitmScriptStoreList, mitmSummary, regenerateMitmCa
} from '../../client/Mitm';
import {
  cloneMitmSettings, emptyMitmSettings, MitmSettings, readMitmSettings, saveMitmSettings
} from '../../client/MitmSettings';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { DestinationTitle } from '../../components/DestinationTitle';
import { formatBytes } from '../../components/Format';
import { ExpandChevron, InlineExpand } from '../../components/InlineExpand';
import { ListRow } from '../../components/ListRow';
import { ScrollDestination } from '../../components/ScrollDestination';
import { SettingsSection } from '../../components/SettingsSection';
import { sectionTransition, SheetIconButton } from '../../components/SheetParts';
import { SourceCodeViewer } from '../../components/SourceCodeViewer';
import { SymbolIcon } from '../../components/SymbolIcon';
import { CARD_RADIUS, HEADER_GAP, PAGE_GUTTER } from '../../components/Theme';
import { adaptiveSheet } from '../../components/WindowInsets';
import { MitmCaSheet, MitmPinningSheet } from './MitmCaSheet';
import { MitmConfigSectionKind, MitmConfigSheet } from './MitmConfigSheets';
import {
  formatGroupedFingerprint, formatShortFingerprint, MITM_SAMPLE_YAML, mitmErrorText
} from './MitmLabels';
import { MitmReplaySheet } from './MitmReplaySheet';
import { MitmStatusCard } from './MitmStatusCard';

/** MITM 总览页：集中呈现 TLS 解密状态、Root CA 证书管理、Pinning 告警、工作区入口与托管参数。 */
@ComponentV2
export struct MitmPage {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = true;
  @Event onOpenCaptures: () => void = (): void => {};
  @Event onOpenModules: () => void = (): void => {};
  @Event onOpenRewrites: () => void = (): void => {};
  @Event onOpenScripts: () => void = (): void => {};

  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private settings: MitmSettings = emptyMitmSettings();
  @Local private status: MitmRuntimeStatus = emptyMitmRuntimeStatus();
  @Local private captureState: MitmCaptureStateSnapshot = emptyMitmCaptureState();
  @Local private rules: MitmRuleSummary[] = [];
  @Local private modules: MitmModuleSummary[] = [];
  @Local private scripts: MitmScriptSummary[] = [];
  @Local private storeCount: number = 0;
  @Local private refreshing: boolean = false;
  @Local private saving: boolean = false;
  @Local private caExpanded: boolean = false;
  @Local private caSheetShown: boolean = false;
  @Local private caBusy: boolean = false;
  @Local private pinningSheetShown: boolean = false;
  @Local private replaySheetShown: boolean = false;
  @Local private sampleSheetShown: boolean = false;
  @Local private configSheetKind: MitmConfigSectionKind = 'tls';
  @Local private configSheetShown: boolean = false;
  @Local private configIssue: ResourceStr = '';
  private shown: boolean = false;
  private generation: number = 0;

  @Computed
  get activePage(): boolean {
    return this.shown && this.foreground;
  }

  @Computed
  get totalRewriteHits(): number {
    let sum = 0;
    for (const r of this.rules) {
      sum += r.hits;
    }
    return sum;
  }

  @Computed
  get moduleWarningCount(): number {
    let sum = 0;
    for (const m of this.modules) {
      sum += m.warnings.length;
    }
    return sum;
  }

  @Computed
  get enabledModuleCount(): number {
    let sum = 0;
    for (const m of this.modules) {
      if (m.enabled) { sum++; }
    }
    return sum;
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(msg: ResourceStr): void {
    if (this.activePage) {
      this.getUIContext().getPromptAction().showToast({ message: msg });
    }
  }

  @Monitor('foreground', 'conn.coreReady', 'conn.bootId', 'conn.configRevision')
  onEnvironmentChanged(): void {
    if (this.activePage) {
      this.refresh();
    }
  }

  private async refresh(): Promise<void> {
    const gen = ++this.generation;
    const filesDir = this.context().filesDir;
    const online = this.conn.coreReady && this.conn.hostState === 'running';
    this.refreshing = true;
    try {
      const nextSettings = await readMitmSettings(filesDir).catch((): MitmSettings => this.settings);
      let nextStatus = emptyMitmRuntimeStatus();
      let nextCap = emptyMitmCaptureState();
      let nextRules: MitmRuleSummary[] = [];
      let nextModules: MitmModuleSummary[] = [];
      let nextScripts: MitmScriptSummary[] = [];
      let nextStoreCount = 0;

      if (online) {
        await Promise.all([
          fetchMitmStatus(filesDir).then((res: MitmRuntimeStatus): void => { nextStatus = res; }).catch((): void => {}),
          fetchMitmCaptureState(filesDir).then((res: MitmCaptureStateSnapshot): void => { nextCap = res; }).catch((): void => {}),
          fetchMitmRewrites(filesDir).then((res: MitmRuleSummary[]): void => { nextRules = res; }).catch((): void => {}),
          fetchMitmModules(filesDir).then((res: MitmModuleSummary[]): void => { nextModules = res; }).catch((): void => {}),
          fetchMitmScripts(filesDir).then((res: MitmScriptSummary[]): void => { nextScripts = res; }).catch((): void => {}),
          fetchMitmScriptStore(filesDir).then((res: MitmScriptStoreList): void => { nextStoreCount = res.count; }).catch((): void => {})
        ]);
      }
      if (gen !== this.generation) {
        return;
      }
      this.settings = nextSettings;
      this.status = nextStatus;
      this.captureState = nextCap;
      this.rules = nextRules;
      this.modules = nextModules;
      this.scripts = nextScripts;
      this.storeCount = nextStoreCount;
      mitmSummary.refresh(filesDir, online).catch((): void => {});
    } finally {
      if (gen === this.generation) {
        this.refreshing = false;
      }
    }
  }

  private async saveManaged(next: MitmSettings, closeSheet: boolean = false): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    this.configIssue = '';
    try {
      const saved = await saveMitmSettings(this.context(), this.settings.revision, next);
      this.settings = saved;
      if (closeSheet) {
        this.configSheetShown = false;
      }
      this.toast($r('app.string.mitm_saved'));
      await this.refresh();
    } catch (error) {
      const msg = mitmErrorText((error as Error).message);
      if (closeSheet) {
        this.configIssue = msg;
      } else {
        this.toast(msg);
      }
    } finally {
      this.saving = false;
    }
  }

  private toggleManaged(isOn: boolean): void {
    const next = cloneMitmSettings(this.settings);
    next.enabled = isOn;
    if (isOn && !next.tlsEnabled && !next.httpEngine.enabled && !next.capture.enabled) {
      next.tlsEnabled = true;
      next.capture.enabled = true;
    }
    this.saveManaged(next, false);
  }

  private async copyText(text: string): Promise<void> {
    if (text === '') {
      return;
    }
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      this.toast($r('app.string.diagnostics_copied'));
    } catch (_error) {
      this.toast($r('app.string.diagnostics_copy_failed'));
    }
  }

  private async exportCa(format: 'pem' | 'der'): Promise<void> {
    if (this.caBusy) {
      return;
    }
    this.caBusy = true;
    try {
      const ok = await exportMitmCaCertificate(this.context(), format);
      if (ok) {
        this.toast($r('app.string.mitm_ca_exported'));
      }
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.caBusy = false;
    }
  }

  private async rotateCa(): Promise<void> {
    if (this.caBusy || !this.conn.coreReady || this.conn.bootId === '') {
      return;
    }
    this.caBusy = true;
    try {
      await regenerateMitmCa(this.context().filesDir, this.conn.bootId);
      this.toast($r('app.string.mitm_ca_regenerated'));
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.caBusy = false;
    }
  }

  private openConfigSheet(kind: MitmConfigSectionKind): void {
    this.configSheetKind = kind;
    this.configIssue = '';
    this.configSheetShown = true;
  }

  private captureRowValue(): ResourceStr {
    if (!this.conn.coreReady) {
      return this.settings.enabled && this.settings.capture.enabled ? $r('app.string.mitm_state_ready') :
        $r('app.string.tools_state_off');
    }
    if (!this.captureState.enabled) {
      return $r('app.string.tools_state_off');
    }
    return $r('app.string.mitm_capture_row_value', this.captureState.entry_count,
      formatBytes(this.captureState.memory_bytes));
  }

  private modulesRowValue(): ResourceStr {
    const total = this.conn.coreReady ? this.modules.length : this.settings.modules.length;
    if (total === 0) {
      return $r('app.string.mitm_count_none');
    }
    const enabled = this.conn.coreReady ? this.enabledModuleCount :
      this.settings.modules.filter((m): boolean => m.enabled).length;
    return `${enabled}/${total}`;
  }

  private rewritesRowValue(): ResourceStr {
    const total = this.conn.coreReady ? this.rules.length :
      (this.settings.rewrites.length + this.settings.mapLocals.length);
    if (total === 0) {
      return $r('app.string.mitm_count_none');
    }
    return this.conn.coreReady && this.totalRewriteHits > 0 ?
      $r('app.string.mitm_rewrites_value_hits', total, this.totalRewriteHits) :
      $r('app.string.tools_count_rules', total);
  }

  private scriptsRowValue(): ResourceStr {
    const sc = this.conn.coreReady ? this.scripts.length : this.settings.scripts.length;
    if (sc === 0 && this.storeCount === 0) {
      return $r('app.string.mitm_count_none');
    }
    return $r('app.string.mitm_scripts_row_value', sc, this.storeCount);
  }

  private tlsSummaryValue(): ResourceStr {
    const hostCount = this.settings.hostname.length;
    const ports = this.settings.ports.length > 0 ? this.settings.ports.join(',') : '443';
    return $r('app.string.mitm_tls_summary_value', hostCount, ports);
  }

  private captureCfgValue(): ResourceStr {
    if (!this.settings.capture.enabled) {
      return $r('app.string.tools_state_off');
    }
    return `${this.settings.capture.maxEntries} · ${Math.round(this.settings.capture.maxMemory / (1024 * 1024))} MB`;
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.mitm_title') })
  }

  @Builder
  HeaderActions() {
    Row({ space: HEADER_GAP }) {
      SheetIconButton({
        icon: $r('sys.symbol.doc_text'),
        label: $r('app.string.mitm_yaml_sample'),
        motionEnabled: !this.reduceMotion,
        onPress: (): void => { this.sampleSheetShown = true; }
      })
      SheetIconButton({
        icon: $r('sys.symbol.arrow_clockwise'),
        label: $r('app.string.mitm_action_refresh'),
        busy: this.refreshing,
        motionEnabled: !this.reduceMotion,
        onPress: (): void => { this.refresh(); }
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: PAGE_GUTTER })
  }

  @Builder
  RootCaCard() {
    Column() {
      Row({ space: 12 }) {
        Stack() {
          SymbolIcon({
            symbol: $r('sys.symbol.checkmark_shield'),
            iconSize: 20,
            iconColor: this.status.enabled ? this.appStyle.palette.brand : $r('sys.color.icon_secondary')
          })
        }
        .width(38)
        .height(38)
        .borderRadius(12)
        .backgroundColor(this.status.enabled ?
          this.appStyle.palette.brandSoft : this.appStyle.palette.tileBackground)

        Column({ space: 2 }) {
          Text($r('app.string.mitm_ca_title'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .lineHeight(22)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(this.status.ca_fingerprint !== null ?
            `SHA-256 · ${formatShortFingerprint(this.status.ca_fingerprint)}` :
            $r('app.string.mitm_ca_idle_hint'))
            .fontFamily(this.status.ca_fingerprint !== null ? 'monospace' : this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(17)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL, stateEffect: true }) {
          Text($r('app.string.mitm_ca_install_btn'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .fontWeight(600)
            .fontColor(this.appStyle.palette.brand)
        }
        .height(32)
        .padding({ left: 12, right: 12 })
        .backgroundColor(this.appStyle.palette.brandSoft)
        .onClick((): void => { this.caSheetShown = true; })

        ExpandChevron({ expanded: this.caExpanded, reduceMotion: this.reduceMotion })
      }
      .width('100%')
      .constraintSize({ minHeight: 64 })
      .padding({ left: 14, right: 14, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.caExpanded = !this.caExpanded; })

      InlineExpand({ expanded: this.caExpanded, reduceMotion: this.reduceMotion }) {
        Column({ space: 10 }) {
          Divider().color(this.appStyle.palette.divider).margin({ left: 14, right: 14 })
          Column({ space: 10 }) {
            if (this.status.ca_fingerprint !== null) {
              Text(formatGroupedFingerprint(this.status.ca_fingerprint))
                .fontFamily('monospace')
                .fontSize(12.5)
                .lineHeight(19)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
                .padding(10)
                .borderRadius(10)
                .backgroundColor(this.appStyle.palette.surfaceBlock)
                .onClick((): void => { this.copyText(this.status.ca_fingerprint ?? ''); })
              Text($r('app.string.mitm_ca_cache_meta', this.status.leaf_cache_size))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12)
                .fontFeature('"tnum" on')
                .fontColor($r('sys.color.font_secondary'))
            } else {
              Text($r('app.string.mitm_ca_enable_first'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
            }
            Row({ space: 8 }) {
              Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                Text($r('app.string.mitm_ca_export_pem_short'))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(13)
                  .fontWeight(600)
                  .fontColor(this.appStyle.palette.brand)
              }
              .layoutWeight(1)
              .height(34)
              .backgroundColor(this.appStyle.palette.brandSoft)
              .enabled(this.status.enabled && !this.caBusy)
              .onClick((): void => { this.exportCa('pem'); })

              Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                Text($r('app.string.mitm_ca_guide_short'))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(13)
                  .fontWeight(500)
                  .fontColor($r('sys.color.font_primary'))
              }
              .layoutWeight(1)
              .height(34)
              .onClick((): void => { this.caSheetShown = true; })
            }
            .width('100%')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 14, right: 14, top: 4, bottom: 14 })
        }
        .width('100%')
      }
    }
    .width('100%')
    .borderRadius(CARD_RADIUS)
    .clip(true)
    .backgroundColor(this.appStyle.palette.cardBackground)
  }

  @Builder
  CaptureRows() {
    ListRow({
      iconName: 'record',
      title: $r('app.string.mitm_captures_title'),
      value: this.captureRowValue(),
      valueDot: this.conn.coreReady && this.captureState.enabled ?
        (this.captureState.recording ? $r('app.color.status_error') : $r('app.color.status_idle')) : undefined,
      onTap: (): void => this.onOpenCaptures()
    })
    Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
    ListRow({
      icon: $r('sys.symbol.paperplane'),
      title: $r('app.string.mitm_replay_custom'),
      onTap: (): void => { this.replaySheetShown = true; }
    })
  }

  @Builder
  ExtensionRows() {
    ListRow({
      iconName: 'ruleSets',
      title: $r('app.string.mitm_modules_title'),
      value: this.modulesRowValue(),
      valueDot: this.moduleWarningCount > 0 ? $r('app.color.warning') : undefined,
      onTap: (): void => this.onOpenModules()
    })
    Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
    ListRow({
      iconName: 'addedRules',
      title: $r('app.string.mitm_rewrites_title'),
      value: this.rewritesRowValue(),
      onTap: (): void => this.onOpenRewrites()
    })
    Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
    ListRow({
      iconName: 'script',
      title: $r('app.string.mitm_scripts_title'),
      value: this.scriptsRowValue(),
      onTap: (): void => this.onOpenScripts()
    })
  }

  @Builder
  ConfigRows() {
    ListRow({
      icon: $r('sys.symbol.lock_shield'),
      title: $r('app.string.mitm_cfg_tls_title'),
      value: this.tlsSummaryValue(),
      onTap: (): void => this.openConfigSheet('tls')
    })
    Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
    ListRow({
      iconName: 'network',
      title: $r('app.string.mitm_cfg_http_title'),
      value: this.settings.httpEngine.enabled ?
        $r('app.string.mitm_state_on') : $r('app.string.tools_state_off'),
      onTap: (): void => this.openConfigSheet('httpEngine')
    })
    Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
    ListRow({
      iconName: 'memory',
      title: $r('app.string.mitm_cfg_capture_title'),
      value: this.captureCfgValue(),
      onTap: (): void => this.openConfigSheet('capture')
    })
  }

  @Builder
  CaSheetBuilder() {
    MitmCaSheet({
      fingerprint: this.status.ca_fingerprint,
      leafCacheSize: this.status.leaf_cache_size,
      canExport: this.conn.coreReady && this.status.enabled,
      canRegenerate: this.conn.coreReady,
      busy: this.caBusy,
      reduceMotion: this.reduceMotion,
      onCopyFingerprint: (): void => { this.copyText(this.status.ca_fingerprint ?? ''); },
      onExport: (format: 'pem' | 'der'): void => { this.exportCa(format); },
      onRegenerate: (): void => { this.rotateCa(); },
      onClose: (): void => { this.caSheetShown = false; }
    })
  }

  @Builder
  PinningSheetBuilder() {
    MitmPinningSheet({
      bypasses: this.status.pinning_bypasses,
      events: this.status.pinning_events,
      reduceMotion: this.reduceMotion,
      onClose: (): void => { this.pinningSheetShown = false; }
    })
  }

  @Builder
  ReplaySheetBuilder() {
    MitmReplaySheet({
      reduceMotion: this.reduceMotion,
      onOpenCaptureId: (_id: number): void => {
        this.replaySheetShown = false;
        this.onOpenCaptures();
      },
      onClose: (): void => { this.replaySheetShown = false; }
    })
  }

  @Builder
  ConfigSheetBuilder() {
    MitmConfigSheet({
      kind: this.configSheetKind,
      initial: this.settings,
      saving: this.saving,
      issue: this.configIssue,
      reduceMotion: this.reduceMotion,
      onSave: (next: MitmSettings): void => { this.saveManaged(next, true); },
      onClose: (): void => { this.configSheetShown = false; }
    })
  }

  @Builder
  SampleSheetBuilder() {
    SourceCodeViewer({
      titleText: $r('app.string.mitm_yaml_sample'),
      subtitleText: 'YAML',
      sourceText: MITM_SAMPLE_YAML,
      mode: 'yaml',
      reduceMotion: this.reduceMotion,
      onClose: (): void => { this.sampleSheetShown = false; }
    })
  }

  build() {
    ScrollDestination({
      heading: (): void => this.HeaderTitle(),
      actions: (): void => this.HeaderActions(),
      pageShown: (): void => {
        this.shown = true;
        this.refresh();
      },
      pageHidden: (): void => {
        this.shown = false;
      }
    }) {
      Stack() {
        Scroll() {
          Column({ space: 20 }) {
            MitmStatusCard({
              coreReady: this.conn.coreReady,
              mitmRuntimeOn: this.status.enabled,
              managedOn: this.settings.enabled,
              saving: this.saving,
              captureOn: this.captureState.enabled,
              recording: this.captureState.recording,
              captureCount: this.captureState.entry_count,
              rewriteCount: this.conn.coreReady ? this.rules.length :
                (this.settings.rewrites.length + this.settings.mapLocals.length),
              rewriteHits: this.totalRewriteHits,
              moduleCount: this.conn.coreReady ? this.modules.length : this.settings.modules.length,
              scriptCount: this.conn.coreReady ? this.scripts.length : this.settings.scripts.length,
              activePage: this.activePage,
              reduceMotion: this.reduceMotion,
              onToggleManaged: (isOn: boolean): void => this.toggleManaged(isOn),
              onOpenCaptures: (): void => this.onOpenCaptures(),
              onOpenRewrites: (): void => this.onOpenRewrites(),
              onOpenModules: (): void => this.onOpenModules()
            })

            Column({ space: 8 }) {
              Text($r('app.string.mitm_section_security'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .lineHeight(18)
                .fontWeight(600)
                .fontColor($r('sys.color.font_secondary'))
                .padding({ left: 4, right: 4 })

              this.RootCaCard()

              if (this.status.pinning_bypasses.length > 0 || this.status.pinning_events.length > 0) {
                Row({ space: 10 }) {
                  SymbolIcon({ symbol: $r('sys.symbol.exclamationmark_triangle'), iconSize: 18,
                    iconColor: $r('app.color.warning') })
                  Text($r('app.string.mitm_pinning_banner',
                    this.status.pinning_bypasses.length, this.status.pinning_events.length))
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(14)
                    .fontWeight(500)
                    .fontColor($r('app.color.warning'))
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  SymbolIcon({ symbol: $r('sys.symbol.chevron_right'), iconSize: 16,
                    iconColor: $r('app.color.warning') })
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                .borderRadius(CARD_RADIUS)
                .backgroundColor($r('app.color.warning_soft'))
                .transition(sectionTransition(!this.reduceMotion))
                .onClick((): void => { this.pinningSheetShown = true; })
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            SettingsSection({
              heading: $r('app.string.mitm_section_capture'),
              rows: (): void => this.CaptureRows()
            })

            SettingsSection({
              heading: $r('app.string.mitm_section_extensions'),
              rows: (): void => this.ExtensionRows()
            })

            SettingsSection({
              heading: $r('app.string.mitm_section_config'),
              footer: $r('app.string.mitm_section_config_footer'),
              rows: (): void => this.ConfigRows()
            })
          }
          .width('100%')
          .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 12, bottom: 28 })
        }
        .width('100%')
        .height('100%')
        .align(Alignment.Top)
        .clipContent(ContentClipMode.SAFE_AREA)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)

        Column().bindSheet($$this.caSheetShown, this.CaSheetBuilder, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.LARGE,
          dragBar: false,
          showClose: false,
          systemMaterial: this.appStyle.sheetMaterial(),
          onWillDismiss: (action: DismissSheetAction): void => { if (!this.caBusy) { action.dismiss(); } }
        }))

        Column().bindSheet($$this.pinningSheetShown, this.PinningSheetBuilder, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.LARGE,
          dragBar: false,
          showClose: false,
          systemMaterial: this.appStyle.sheetMaterial()
        }))

        Column().bindSheet($$this.replaySheetShown, this.ReplaySheetBuilder, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.LARGE,
          dragBar: false,
          showClose: false,
          keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
          systemMaterial: this.appStyle.sheetMaterial()
        }, true))

        Column().bindSheet($$this.configSheetShown, this.ConfigSheetBuilder, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.LARGE,
          dragBar: false,
          showClose: false,
          keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
          systemMaterial: this.appStyle.sheetMaterial(),
          onWillDismiss: (action: DismissSheetAction): void => { if (!this.saving) { action.dismiss(); } }
        }, true))

        Column().bindSheet($$this.sampleSheetShown, this.SampleSheetBuilder, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.LARGE,
          dragBar: false,
          showClose: false,
          systemMaterial: this.appStyle.sheetMaterial()
        }, true))
      }
      .width('100%')
      .height('100%')
    }
  }
}
