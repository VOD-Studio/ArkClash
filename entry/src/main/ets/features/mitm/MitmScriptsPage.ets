import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { Connection, connection } from '../../client/Connection';
import {
  deleteMitmScriptStoreKey, fetchMitmScripts, fetchMitmScriptStore, MitmScriptConsoleEntry,
  MitmScriptStoreList, MitmScriptSummary, putMitmScriptStoreValue, runMitmScriptNow, toggleMitmScript
} from '../../client/Mitm';
import {
  cloneMitmSettings, emptyMitmSettings, MitmManagedScript, MitmSettings, readMitmSettings, saveMitmSettings
} from '../../client/MitmSettings';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { DestinationTitle } from '../../components/DestinationTitle';
import { HeaderSearch } from '../../components/HeaderSearch';
import { EmptyAction, EmptyKind, IllustratedEmpty } from '../../components/IllustratedEmpty';
import { ExpandChevron, InlineExpand } from '../../components/InlineExpand';
import { PageLoad } from '../../components/PageLoad';
import { ScrollControls } from '../../components/ScrollControls';
import { ScrollDestination } from '../../components/ScrollDestination';
import { ScrollSheet } from '../../components/ScrollSheet';
import {
  ChoiceChip, ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, SecondaryButton, sectionTransition,
  SHEET_CARD_RADIUS, SheetIconButton
} from '../../components/SheetParts';
import { SymbolIcon } from '../../components/SymbolIcon';
import { CARD_RADIUS, HEADER_GAP, PAGE_GUTTER } from '../../components/Theme';
import { adaptiveSheet } from '../../components/WindowInsets';
import {
  formatCaptureClock, formatMillis, mitmErrorText, mitmScriptKindBadge, mitmScriptKindShort
} from './MitmLabels';

const SCRIPT_TABS: CapsuleSegOption[] = [
  { key: 'scripts', label: $r('app.string.mitm_tab_scripts') },
  { key: 'store', label: $r('app.string.mitm_tab_store') }
];

const SCRIPT_KIND_FILTERS: string[] = ['', 'http-request', 'http-response', 'cron', 'event'];
const SCRIPT_TYPES: string[] = ['http-request', 'http-response', 'cron', 'event'];
const LIFECYCLE_EVENTS: string[] = ['startup', 'config-reloaded', 'network-changed'];

interface MitmScriptViewItem {
  name: string;
  kind: string;
  source: string;
  module: string | null;
  enabled: boolean;
  runCount: number;
  errorCount: number;
  lastRunMs: number | null;
  lastDurationMs: number | null;
  lastError: string | null;
  recentLogs: MitmScriptConsoleEntry[];
  isManaged: boolean;
  managedDef?: MitmManagedScript;
}

interface MitmStoreEntry {
  key: string;
  val: string;
}

@ComponentV2
struct MitmScriptEditorSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param existing: MitmManagedScript | undefined = undefined;
  @Param saving: boolean = false;
  @Param issue: ResourceStr = '';
  @Param reduceMotion: boolean = true;
  @Event onSave: (script: MitmManagedScript, oldName: string) => void =
    (_script: MitmManagedScript, _oldName: string): void => {};
  @Event onClose: () => void = (): void => {};

  @Local private entered: boolean = false;
  @Local private nameText: string = '';
  @Local private kind: string = 'http-request';
  @Local private urlMatch: string = '^https://';
  @Local private cronExpr: string = '0 8 * * *';
  @Local private eventName: string = 'startup';
  @Local private sourceMode: 'inline' | 'url' = 'inline';
  @Local private codeText: string = '$done({});';
  @Local private scriptPath: string = '';
  @Local private argText: string = '';
  @Local private requiresBody: boolean = false;
  private readonly scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.entered = this.reduceMotion;
    if (this.existing !== undefined) {
      this.nameText = this.existing.name;
      this.kind = this.existing.type;
      this.urlMatch = this.existing.urlMatch || '^https://';
      this.cronExpr = this.existing.cron ?? '0 8 * * *';
      this.eventName = this.existing.event ?? 'startup';
      this.argText = this.existing.argument;
      this.requiresBody = this.existing.requiresBody;
      if (this.existing.scriptPath !== undefined && this.existing.scriptPath !== '') {
        this.sourceMode = 'url';
        this.scriptPath = this.existing.scriptPath;
      } else {
        this.sourceMode = 'inline';
        this.codeText = this.existing.code ?? '$done({});';
      }
    }
  }

  private canSubmit(): boolean {
    if (this.nameText.trim() === '') { return false; }
    if ((this.kind === 'http-request' || this.kind === 'http-response') && this.urlMatch.trim() === '') { return false; }
    if (this.kind === 'cron' && this.cronExpr.trim() === '') { return false; }
    return this.sourceMode === 'inline' ? this.codeText.trim() !== '' : this.scriptPath.trim() !== '';
  }

  private submit(): void {
    if (!this.canSubmit()) { return; }
    const script: MitmManagedScript = {
      name: this.nameText.trim(),
      type: this.kind,
      enabled: this.existing?.enabled ?? true,
      urlMatch: this.kind === 'http-request' || this.kind === 'http-response' ? this.urlMatch.trim() : '',
      argument: this.argText,
      requiresBody: this.requiresBody,
      binaryBodyMode: this.existing?.binaryBodyMode ?? false
    };
    if (this.kind === 'cron') { script.cron = this.cronExpr.trim(); }
    if (this.kind === 'event') { script.event = this.eventName; }
    if (this.sourceMode === 'inline') {
      script.code = this.codeText;
    } else {
      script.scriptPath = this.scriptPath.trim();
    }
    this.onSave(script, this.existing?.name ?? '');
  }

  build() {
    ScrollSheet({
      heading: this.existing !== undefined ? $r('app.string.mitm_script_edit_title') :
        $r('app.string.mitm_script_add_title'),
      dragBar: false,
      showClose: true,
      closable: !this.saving,
      scroller: this.scroller,
      onClose: (): void => this.onClose()
    }) {
      Scroll(this.scroller) {
        Column({ space: 14 }) {
          Column({ space: 10 }) {
            Text($r('app.string.mitm_field_name'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor($r('sys.color.font_secondary'))
            TextInput({ text: this.nameText, placeholder: 'my-script' })
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(15)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .caretColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .height(44)
              .padding({ left: 12, right: 12 })
              .onChange((v: string): void => { this.nameText = v; })

            List({ space: 8 }) {
              ForEach(SCRIPT_TYPES, (t: string): void => {
                ListItem() {
                  ChoiceChip({
                    label: t,
                    selected: this.kind === t,
                    tone: 'brand',
                    motion: !this.reduceMotion,
                    onTap: (): void => { this.kind = t; }
                  })
                }
              }, (t: string): string => t)
            }
            .listDirection(Axis.Horizontal)
            .height(36)
            .scrollBar(BarState.Off)
            .width('100%')

            if (this.kind === 'http-request' || this.kind === 'http-response') {
              Column({ space: 8 }) {
                TextInput({ text: this.urlMatch, placeholder: '^https://example\\.com/api/' })
                  .fontFamily('monospace')
                  .fontSize(13.5)
                  .fontColor($r('sys.color.font_primary'))
                  .placeholderColor($r('sys.color.font_tertiary'))
                  .backgroundColor(this.appStyle.palette.surfaceBlock)
                  .borderRadius(12)
                  .height(42)
                  .padding({ left: 12, right: 12 })
                  .onChange((v: string): void => { this.urlMatch = v; })
                Row() {
                  Text($r('app.string.mitm_script_requires_body'))
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(14.5)
                    .fontColor($r('sys.color.font_primary'))
                    .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.requiresBody })
                    .selectedColor(this.appStyle.palette.brand)
                    .onChange((v: boolean): void => { this.requiresBody = v; })
                }
                .width('100%')
              }
              .width('100%')
              .transition(sectionTransition(!this.reduceMotion))
            } else if (this.kind === 'cron') {
              TextInput({ text: this.cronExpr, placeholder: '0 8 * * *' })
                .fontFamily('monospace')
                .fontSize(14)
                .fontColor($r('sys.color.font_primary'))
                .placeholderColor($r('sys.color.font_tertiary'))
                .backgroundColor(this.appStyle.palette.surfaceBlock)
                .borderRadius(12)
                .height(42)
                .padding({ left: 12, right: 12 })
                .transition(sectionTransition(!this.reduceMotion))
                .onChange((v: string): void => { this.cronExpr = v; })
            } else {
              List({ space: 8 }) {
                ForEach(LIFECYCLE_EVENTS, (ev: string): void => {
                  ListItem() {
                    ChoiceChip({
                      label: ev,
                      selected: this.eventName === ev,
                      tone: 'brand',
                      motion: !this.reduceMotion,
                      onTap: (): void => { this.eventName = ev; }
                    })
                  }
                }, (ev: string): string => ev)
              }
              .listDirection(Axis.Horizontal)
              .height(36)
              .scrollBar(BarState.Off)
              .width('100%')
              .transition(sectionTransition(!this.reduceMotion))
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .borderRadius(SHEET_CARD_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .enabled(!this.saving)
          .opacity(this.entered ? 1 : 0)
          .translate({ y: this.entered ? 0 : ENTER_OFFSET })
          .animation(enterMotion(!this.reduceMotion, 0))

          Column({ space: 10 }) {
            Row({ space: 8 }) {
              ChoiceChip({
                label: $r('app.string.mitm_script_source_inline'),
                selected: this.sourceMode === 'inline',
                tone: 'brand',
                mono: false,
                motion: !this.reduceMotion,
                onTap: (): void => { this.sourceMode = 'inline'; }
              })
              ChoiceChip({
                label: $r('app.string.mitm_script_source_path'),
                selected: this.sourceMode === 'url',
                tone: 'brand',
                mono: false,
                motion: !this.reduceMotion,
                onTap: (): void => { this.sourceMode = 'url'; }
              })
            }

            if (this.sourceMode === 'inline') {
              TextArea({ text: this.codeText, placeholder: '$done({});' })
                .fontFamily('monospace')
                .fontSize(12.5)
                .fontColor($r('sys.color.font_primary'))
                .placeholderColor($r('sys.color.font_tertiary'))
                .backgroundColor(this.appStyle.palette.surfaceBlock)
                .borderRadius(12)
                .padding(12)
                .constraintSize({ minHeight: 132 })
                .onChange((v: string): void => { this.codeText = v; })
            } else {
              TextInput({ text: this.scriptPath, placeholder: 'https://example.com/script.js 或 mitm/scripts/a.js' })
                .fontFamily('monospace')
                .fontSize(13.5)
                .fontColor($r('sys.color.font_primary'))
                .placeholderColor($r('sys.color.font_tertiary'))
                .backgroundColor(this.appStyle.palette.surfaceBlock)
                .borderRadius(12)
                .height(44)
                .padding({ left: 12, right: 12 })
                .onChange((v: string): void => { this.scriptPath = v; })
            }

            TextInput({ text: this.argText, placeholder: $r('app.string.mitm_script_arg_placeholder') })
              .fontFamily('monospace')
              .fontSize(13.5)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .height(42)
              .padding({ left: 12, right: 12 })
              .onChange((v: string): void => { this.argText = v; })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .borderRadius(SHEET_CARD_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .enabled(!this.saving)
          .opacity(this.entered ? 1 : 0)
          .translate({ y: this.entered ? 0 : ENTER_OFFSET })
          .animation(enterMotion(!this.reduceMotion, 1))

          if (this.issue !== '') {
            NoteCard({ icon: $r('sys.symbol.exclamationmark_circle'), text: this.issue, error: true })
              .transition(sectionTransition(!this.reduceMotion))
          }

          PrimaryButton({
            label: $r('app.string.action_save'),
            busyLabel: $r('app.string.access_control_saving'),
            busy: this.saving,
            available: this.canSubmit(),
            onPress: (): void => this.submit()
          })
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 28 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .onAppear((): void => { this.entered = true; })
    }
  }
}

@ComponentV2
struct MitmStoreEditorSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param existing: MitmStoreEntry | undefined = undefined;
  @Param saving: boolean = false;
  @Param issue: ResourceStr = '';
  @Param reduceMotion: boolean = true;
  @Event onSave: (key: string, val: string) => void = (_key: string, _val: string): void => {};
  @Event onDelete: (key: string) => void = (_key: string): void => {};
  @Event onClose: () => void = (): void => {};

  @Local private entered: boolean = false;
  @Local private keyText: string = '';
  @Local private valText: string = '';
  private readonly scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.entered = this.reduceMotion;
    if (this.existing !== undefined) {
      this.keyText = this.existing.key;
      this.valText = this.existing.val;
    }
  }

  build() {
    ScrollSheet({
      heading: this.existing !== undefined ? $r('app.string.mitm_store_edit_title') :
        $r('app.string.mitm_store_add_title'),
      dragBar: false,
      showClose: true,
      closable: !this.saving,
      scroller: this.scroller,
      onClose: (): void => this.onClose()
    }) {
      Scroll(this.scroller) {
        Column({ space: 14 }) {
          Column({ space: 10 }) {
            Text($r('app.string.mitm_store_key'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor($r('sys.color.font_secondary'))
            TextInput({ text: this.keyText, placeholder: 'token_key' })
              .fontFamily('monospace')
              .fontSize(14)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .caretColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .height(44)
              .padding({ left: 12, right: 12 })
              .enabled(this.existing === undefined && !this.saving)
              .onChange((v: string): void => { this.keyText = v; })

            Text($r('app.string.mitm_store_value'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor($r('sys.color.font_secondary'))
            TextArea({ text: this.valText, placeholder: 'value' })
              .fontFamily('monospace')
              .fontSize(13.5)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .caretColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .padding(12)
              .constraintSize({ minHeight: 120 })
              .enabled(!this.saving)
              .onChange((v: string): void => { this.valText = v; })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .borderRadius(SHEET_CARD_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .opacity(this.entered ? 1 : 0)
          .translate({ y: this.entered ? 0 : ENTER_OFFSET })
          .animation(enterMotion(!this.reduceMotion, 0))

          if (this.issue !== '') {
            NoteCard({ icon: $r('sys.symbol.exclamationmark_circle'), text: this.issue, error: true })
              .transition(sectionTransition(!this.reduceMotion))
          }

          PrimaryButton({
            label: $r('app.string.action_save'),
            busyLabel: $r('app.string.access_control_saving'),
            busy: this.saving,
            available: this.keyText.trim() !== '',
            onPress: (): void => this.onSave(this.keyText.trim(), this.valText)
          })

          if (this.existing !== undefined) {
            SecondaryButton({
              label: $r('app.string.action_delete'),
              danger: true,
              available: !this.saving,
              onPress: (): void => {
                if (this.existing !== undefined) {
                  this.onDelete(this.existing.key);
                }
              }
            })
          }
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 28 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .onAppear((): void => { this.entered = true; })
    }
  }
}

/** MITM 脚本与 `$persistentStore` 键值管理页。 */
@ComponentV2
export struct MitmScriptsPage {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = true;

  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private settings: MitmSettings = emptyMitmSettings();
  @Local private runtimeScripts: MitmScriptSummary[] = [];
  @Local private storeEntries: MitmStoreEntry[] = [];
  @Local private pageLoad: PageLoad = new PageLoad();
  @Local private activeTab: number = 0;
  @Local private kindFilter: string = '';
  @Local private searchShown: boolean = false;
  @Local private query: string = '';
  @Local private expandedScripts: string[] = [];
  @Local private runningScript: string = '';
  @Local private saving: boolean = false;

  @Local private scriptEditorShown: boolean = false;
  @Local private editingScript: MitmManagedScript | undefined = undefined;
  @Local private scriptIssue: ResourceStr = '';

  @Local private storeEditorShown: boolean = false;
  @Local private editingStore: MitmStoreEntry | undefined = undefined;
  @Local private storeIssue: ResourceStr = '';

  private shown: boolean = false;
  private generation: number = 0;

  aboutToAppear(): void {
    this.pageLoad.begin();
  }

  aboutToDisappear(): void {
    this.pageLoad.dispose();
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(msg: ResourceStr): void {
    if (this.shown && this.foreground) {
      this.getUIContext().getPromptAction().showToast({ message: msg });
    }
  }

  @Computed
  get allScripts(): MitmScriptViewItem[] {
    const map = new Map<string, MitmScriptViewItem>();
    for (const s of this.runtimeScripts) {
      map.set(s.name, {
        name: s.name,
        kind: s.type,
        source: s.source,
        module: s.module,
        enabled: s.enabled,
        runCount: s.run_count,
        errorCount: s.error_count,
        lastRunMs: s.last_run_at_unix_ms,
        lastDurationMs: s.last_duration_ms,
        lastError: s.last_error,
        recentLogs: s.recent_logs,
        isManaged: false
      });
    }
    for (const m of this.settings.scripts) {
      const existing = map.get(m.name);
      if (existing !== undefined) {
        existing.isManaged = true;
        existing.managedDef = m;
      } else {
        map.set(m.name, {
          name: m.name,
          kind: m.type,
          source: m.scriptPath ?? 'inline',
          module: null,
          enabled: m.enabled,
          runCount: 0,
          errorCount: 0,
          lastRunMs: null,
          lastDurationMs: null,
          lastError: null,
          recentLogs: [],
          isManaged: true,
          managedDef: m
        });
      }
    }
    return Array.from(map.values());
  }

  @Computed
  get visibleScripts(): MitmScriptViewItem[] {
    const q = this.query.trim().toLowerCase();
    return this.allScripts.filter((item: MitmScriptViewItem): boolean => {
      if (this.kindFilter !== '' && item.kind !== this.kindFilter) { return false; }
      if (q !== '') {
        const hay = `${item.name} ${item.kind} ${item.module ?? ''} ${item.source}`.toLowerCase();
        if (!hay.includes(q)) { return false; }
      }
      return true;
    });
  }

  @Computed
  get visibleStore(): MitmStoreEntry[] {
    const q = this.query.trim().toLowerCase();
    if (q === '') {
      return this.storeEntries;
    }
    return this.storeEntries.filter((entry: MitmStoreEntry): boolean =>
      entry.key.toLowerCase().includes(q) || entry.val.toLowerCase().includes(q));
  }

  @Monitor('foreground', 'conn.coreReady', 'conn.bootId', 'conn.configRevision')
  onEnvChange(): void {
    if (this.shown && this.foreground) {
      this.refresh();
    }
  }

  private async refresh(): Promise<void> {
    const gen = ++this.generation;
    const filesDir = this.context().filesDir;
    const online = this.conn.coreReady && this.conn.hostState === 'running';
    try {
      const nextSettings = await readMitmSettings(filesDir).catch((): MitmSettings => this.settings);
      let nextScripts: MitmScriptSummary[] = [];
      let nextStore: MitmStoreEntry[] = [];
      if (online) {
        await Promise.all([
          fetchMitmScripts(filesDir).then((res: MitmScriptSummary[]): void => { nextScripts = res; }).catch((): void => {}),
          fetchMitmScriptStore(filesDir).then((res: MitmScriptStoreList): void => {
            const list: MitmStoreEntry[] = [];
            for (const k of Object.keys(res.entries)) {
              list.push({ key: k, val: res.entries[k] });
            }
            nextStore = list;
          }).catch((): void => {})
        ]);
      }
      if (gen !== this.generation) { return; }
      this.settings = nextSettings;
      this.runtimeScripts = nextScripts;
      this.storeEntries = nextStore;
    } finally {
      if (gen === this.generation) {
        this.pageLoad.end(this.allScripts.length > 0 || this.storeEntries.length > 0,
          !this.reduceMotion && this.foreground);
      }
    }
  }

  private async toggleScriptItem(item: MitmScriptViewItem, nextOn: boolean): Promise<void> {
    const filesDir = this.context().filesDir;
    try {
      if (this.conn.coreReady && this.runtimeScripts.some((s: MitmScriptSummary): boolean => s.name === item.name)) {
        await toggleMitmScript(filesDir, item.name, nextOn);
      }
      if (item.isManaged) {
        const draft = cloneMitmSettings(this.settings);
        const found = draft.scripts.find((s: MitmManagedScript): boolean => s.name === item.name);
        if (found !== undefined) { found.enabled = nextOn; }
        this.settings = await saveMitmSettings(this.context(), this.settings.revision, draft);
      }
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    }
  }

  private async runNow(item: MitmScriptViewItem): Promise<void> {
    if (this.runningScript !== '' || !this.conn.coreReady) { return; }
    this.runningScript = item.name;
    try {
      const res = await runMitmScriptNow(this.context().filesDir, item.name);
      if (!this.expandedScripts.includes(item.name)) {
        this.expandedScripts = [...this.expandedScripts, item.name];
      }
      this.toast(res.error ? mitmErrorText(res.error) :
        $r('app.string.mitm_script_run_done', formatMillis(res.duration_ms)));
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.runningScript = '';
    }
  }

  private async saveManagedScript(script: MitmManagedScript, oldName: string): Promise<void> {
    if (this.saving) { return; }
    this.saving = true;
    this.scriptIssue = '';
    try {
      const draft = cloneMitmSettings(this.settings);
      draft.enabled = true;
      const idx = draft.scripts.findIndex((s: MitmManagedScript): boolean =>
        s.name === (oldName !== '' ? oldName : script.name));
      if (idx >= 0) { draft.scripts[idx] = script; } else { draft.scripts.push(script); }
      this.settings = await saveMitmSettings(this.context(), this.settings.revision, draft);
      this.scriptEditorShown = false;
      this.toast($r('app.string.mitm_saved'));
      await this.refresh();
    } catch (error) {
      this.scriptIssue = mitmErrorText((error as Error).message);
    } finally {
      this.saving = false;
    }
  }

  private async deleteManagedScript(name: string): Promise<void> {
    if (this.saving) { return; }
    this.saving = true;
    try {
      const draft = cloneMitmSettings(this.settings);
      draft.scripts = draft.scripts.filter((s: MitmManagedScript): boolean => s.name !== name);
      this.settings = await saveMitmSettings(this.context(), this.settings.revision, draft);
      this.toast($r('app.string.mitm_deleted'));
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.saving = false;
    }
  }

  private async saveStoreEntry(key: string, val: string): Promise<void> {
    if (this.saving || !this.conn.coreReady) { return; }
    this.saving = true;
    this.storeIssue = '';
    try {
      await putMitmScriptStoreValue(this.context().filesDir, key, val);
      this.storeEditorShown = false;
      this.toast($r('app.string.mitm_saved'));
      await this.refresh();
    } catch (error) {
      this.storeIssue = mitmErrorText((error as Error).message);
    } finally {
      this.saving = false;
    }
  }

  private async deleteStoreEntry(key: string): Promise<void> {
    if (this.saving || !this.conn.coreReady) { return; }
    this.saving = true;
    try {
      await deleteMitmScriptStoreKey(this.context().filesDir, key);
      this.storeEditorShown = false;
      this.toast($r('app.string.mitm_deleted'));
      await this.refresh();
    } catch (error) {
      this.storeIssue = mitmErrorText((error as Error).message);
    } finally {
      this.saving = false;
    }
  }

  private toggleExpand(name: string): void {
    const exists = this.expandedScripts.includes(name);
    this.expandedScripts = exists ?
      this.expandedScripts.filter((n: string): boolean => n !== name) :
      [...this.expandedScripts, name];
  }

  private async copyText(text: string): Promise<void> {
    if (text === '') { return; }
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      this.toast($r('app.string.diagnostics_copied'));
    } catch (_error) {}
  }

  private kindFilterLabel(kind: string): ResourceStr {
    switch (kind) {
      case 'http-request': return $r('app.string.mitm_script_kind_req');
      case 'http-response': return $r('app.string.mitm_script_kind_res');
      case 'cron': return $r('app.string.mitm_script_kind_cron');
      case 'event': return $r('app.string.mitm_script_kind_event');
      default: return $r('app.string.records_only_all');
    }
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.mitm_scripts_title') })
  }

  @Builder
  SearchHeading() {
    HeaderSearch({
      title: (): void => this.HeaderTitle(),
      open: this.searchShown || this.query !== '',
      query: this.query,
      placeholder: this.activeTab === 0 ? $r('app.string.mitm_scripts_search') : $r('app.string.mitm_store_search'),
      searchLabel: $r('app.string.mitm_scripts_search'),
      clearLabel: $r('app.string.header_search_clear'),
      closeLabel: $r('app.string.header_search_close'),
      leadingGap: HEADER_GAP,
      trailingGap: HEADER_GAP,
      motionEnabled: !this.reduceMotion,
      onOpen: (): void => { this.searchShown = true; },
      onClose: (): void => { this.searchShown = false; this.query = ''; },
      onQuery: (q: string): void => { this.query = q; }
    })
  }

  @Builder
  HeaderActions() {
    Row({ space: HEADER_GAP }) {
      SheetIconButton({
        icon: $r('sys.symbol.plus'),
        label: this.activeTab === 0 ? $r('app.string.mitm_script_add_title') : $r('app.string.mitm_store_add_title'),
        available: this.activeTab === 0 || this.conn.coreReady,
        motionEnabled: !this.reduceMotion,
        onPress: (): void => {
          if (this.activeTab === 0) {
            this.editingScript = undefined;
            this.scriptIssue = '';
            this.scriptEditorShown = true;
          } else {
            this.editingStore = undefined;
            this.storeIssue = '';
            this.storeEditorShown = true;
          }
        }
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: PAGE_GUTTER })
  }

  @Builder
  FilterControls() {
    Column({ space: 8 }) {
      CapsuleSeg({
        options: SCRIPT_TABS,
        selectedIndex: this.activeTab,
        reduceMotion: this.reduceMotion,
        onSelect: (idx: number): void => { this.activeTab = idx; }
      })

      if (this.activeTab === 0) {
        List({ space: 8 }) {
          ForEach(SCRIPT_KIND_FILTERS, (k: string): void => {
            ListItem() {
              ChoiceChip({
                label: this.kindFilterLabel(k),
                selected: this.kindFilter === k,
                tone: 'brand',
                mono: false,
                motion: !this.reduceMotion,
                onTap: (): void => { this.kindFilter = k; }
              })
            }
          }, (k: string): string => `sk-${k || 'all'}`)
        }
        .listDirection(Axis.Horizontal)
        .height(36)
        .scrollBar(BarState.Off)
        .width('100%')
        .transition(sectionTransition(!this.reduceMotion))
      }
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 4, bottom: 8 })
  }

  @Builder
  ScriptCard(item: MitmScriptViewItem) {
    Column() {
      Column({ space: 6 }) {
        Row({ space: 10 }) {
          Text(mitmScriptKindShort(item.kind))
            .fontFamily('monospace')
            .fontSize(10.5)
            .fontWeight(700)
            .fontColor(mitmScriptKindBadge(item.kind, this.appStyle.palette).ink)
            .padding({ left: 6, right: 6, top: 3, bottom: 3 })
            .borderRadius(7)
            .backgroundColor(mitmScriptKindBadge(item.kind, this.appStyle.palette).tint)
            .flexShrink(0)

          Column({ space: 2 }) {
            Row({ space: 6 }) {
              Text(item.name)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(15.5)
                .lineHeight(21)
                .fontWeight(600)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
              if (item.module !== null && item.module !== '') {
                Text(item.module)
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(10.5)
                  .fontWeight(600)
                  .fontColor($r('sys.color.font_secondary'))
                  .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
                  .borderRadius(8)
                  .backgroundColor(this.appStyle.palette.surfaceBlock)
                  .flexShrink(0)
              }
            }
            .width('100%')

            Row({ space: 8 }) {
              Text($r('app.string.mitm_script_runs', item.runCount))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12)
                .fontFeature('"tnum" on')
                .fontColor($r('sys.color.font_secondary'))
              if (item.lastDurationMs !== null) {
                Text(formatMillis(item.lastDurationMs))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .fontFeature('"tnum" on')
                  .fontColor($r('sys.color.font_tertiary'))
              }
              if (item.errorCount > 0) {
                Text($r('app.string.mitm_script_errors', item.errorCount))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .fontFeature('"tnum" on')
                  .fontColor($r('app.color.status_error'))
              }
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          if ((item.kind === 'cron' || item.kind === 'event') && this.conn.coreReady) {
            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
              if (this.runningScript === item.name) {
                LoadingProgress().width(16).height(16).color(this.appStyle.palette.brand)
              } else {
                SymbolIcon({ symbol: $r('sys.symbol.play_fill'), iconSize: 14, iconColor: this.appStyle.palette.brand })
              }
            }
            .width(32)
            .height(32)
            .padding(0)
            .backgroundColor(this.appStyle.palette.brandSoft)
            .enabled(this.runningScript === '')
            .onClick((): void => { this.runNow(item); })
          }

          Toggle({ type: ToggleType.Switch, isOn: item.enabled })
            .selectedColor(this.appStyle.palette.brand)
            .onChange((val: boolean): void => {
              if (val !== item.enabled) {
                this.toggleScriptItem(item, val);
              }
            })

          ExpandChevron({ expanded: this.expandedScripts.includes(item.name), reduceMotion: this.reduceMotion })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .onClick((): void => this.toggleExpand(item.name))

      InlineExpand({ expanded: this.expandedScripts.includes(item.name), reduceMotion: this.reduceMotion }) {
        Column({ space: 10 }) {
          Divider().color(this.appStyle.palette.divider).margin({ left: 14, right: 14 })
          Column({ space: 8 }) {
            if (item.lastError !== null && item.lastError !== '') {
              NoteCard({ icon: $r('sys.symbol.exclamationmark_circle'), text: item.lastError, error: true })
            }
            if (item.recentLogs.length > 0) {
              Column({ space: 4 }) {
                ForEach(item.recentLogs, (entry: MitmScriptConsoleEntry, idx: number): void => {
                  Text(`${entry.timestamp_unix_ms ? `${formatCaptureClock(entry.timestamp_unix_ms)} ` : ''}${entry.message}`)
                    .fontFamily('monospace')
                    .fontSize(11.5)
                    .lineHeight(17)
                    .fontColor(entry.level === 'error' ? $r('app.color.status_error') : $r('sys.color.font_primary'))
                    .wordBreak(WordBreak.BREAK_ALL)
                    .width('100%')
                }, (entry: MitmScriptConsoleEntry, idx: number): string => `${idx}:${entry.message}`)
              }
              .width('100%')
              .padding(10)
              .borderRadius(10)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .onClick((): void => {
                const allText = item.recentLogs.map<string>((e: MitmScriptConsoleEntry): string => e.message).join('\n');
                this.copyText(allText);
              })
            } else {
              Text($r('app.string.mitm_script_no_logs'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12.5)
                .fontColor($r('sys.color.font_tertiary'))
            }

            if (item.isManaged && item.managedDef !== undefined) {
              Row({ space: 8 }) {
                Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                  Text($r('app.string.action_edit'))
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(13)
                    .fontWeight(500)
                    .fontColor($r('sys.color.font_primary'))
                }
                .height(32)
                .padding({ left: 12, right: 12 })
                .onClick((): void => {
                  this.editingScript = item.managedDef;
                  this.scriptIssue = '';
                  this.scriptEditorShown = true;
                })
                Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                  Text($r('app.string.action_delete'))
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(13)
                    .fontWeight(500)
                    .fontColor($r('app.color.status_error'))
                }
                .height(32)
                .padding({ left: 12, right: 12 })
                .backgroundColor($r('app.color.error_soft'))
                .onClick((): void => { this.deleteManagedScript(item.name); })
              }
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 14, right: 14, top: 2, bottom: 14 })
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
  ScriptEditorSheetBuilder() {
    MitmScriptEditorSheet({
      existing: this.editingScript,
      saving: this.saving,
      issue: this.scriptIssue,
      reduceMotion: this.reduceMotion,
      onSave: (sc: MitmManagedScript, oldName: string): void => { this.saveManagedScript(sc, oldName); },
      onClose: (): void => { this.scriptEditorShown = false; }
    })
  }

  @Builder
  StoreEditorSheetBuilder() {
    MitmStoreEditorSheet({
      existing: this.editingStore,
      saving: this.saving,
      issue: this.storeIssue,
      reduceMotion: this.reduceMotion,
      onSave: (k: string, v: string): void => { this.saveStoreEntry(k, v); },
      onDelete: (k: string): void => { this.deleteStoreEntry(k); },
      onClose: (): void => { this.storeEditorShown = false; }
    })
  }

  @Builder
  ScriptsEmptyActions() {
    if (this.allScripts.length === 0 && !this.pageLoad.holding) {
      EmptyAction({
        icon: $r('sys.symbol.plus'),
        label: $r('app.string.mitm_script_add_title'),
        primary: true,
        motion: !this.reduceMotion,
        onPress: (): void => {
          this.editingScript = undefined;
          this.scriptIssue = '';
          this.scriptEditorShown = true;
        }
      })
    }
  }

  @Builder
  StoreEmptyActions() {
    if (this.conn.coreReady && this.storeEntries.length === 0) {
      EmptyAction({
        icon: $r('sys.symbol.plus'),
        label: $r('app.string.mitm_store_add_title'),
        primary: true,
        motion: !this.reduceMotion,
        onPress: (): void => {
          this.editingStore = undefined;
          this.storeIssue = '';
          this.storeEditorShown = true;
        }
      })
    }
  }

  private emptyKind(hasTotal: boolean): EmptyKind {
    if (this.pageLoad.holding) { return this.pageLoad.kind; }
    return hasTotal ? 'noMatch' : 'empty';
  }

  build() {
    ScrollDestination({
      heading: (): void => this.SearchHeading(),
      actions: (): void => this.HeaderActions(),
      handleBack: (): boolean => {
        if (this.searchShown || this.query !== '') {
          this.searchShown = false;
          this.query = '';
          return true;
        }
        return false;
      },
      pageShown: (): void => {
        this.shown = true;
        this.refresh();
      },
      pageHidden: (): void => {
        this.shown = false;
      }
    }) {
      ScrollControls({ controls: (): void => this.FilterControls(), extendTop: true }) {
        Stack() {
          if (this.activeTab === 0) {
            if (this.visibleScripts.length === 0 || this.pageLoad.holding) {
              IllustratedEmpty({
                kind: this.emptyKind(this.allScripts.length > 0),
                motion: !this.reduceMotion && this.foreground,
                heading: this.allScripts.length > 0 ? $r('app.string.diagnostics_no_matches') :
                  $r('app.string.mitm_scripts_empty_title'),
                hint: this.allScripts.length > 0 ? $r('app.string.diagnostics_adjust_filters') :
                  $r('app.string.mitm_scripts_empty_hint'),
                actions: (): void => this.ScriptsEmptyActions()
              })
            } else {
              Scroll() {
                Column({ space: 10 }) {
                  ForEach(this.visibleScripts, (item: MitmScriptViewItem): void => {
                    this.ScriptCard(item)
                  }, (item: MitmScriptViewItem): string => item.name)
                }
                .width('100%')
                .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 4, bottom: 28 })
              }
              .width('100%')
              .height('100%')
              .align(Alignment.Top)
              .clipContent(ContentClipMode.SAFE_AREA)
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring)
            }
          } else {
            if (this.visibleStore.length === 0) {
              IllustratedEmpty({
                kind: this.emptyKind(this.storeEntries.length > 0),
                motion: !this.reduceMotion && this.foreground,
                heading: this.storeEntries.length > 0 ? $r('app.string.diagnostics_no_matches') :
                  $r('app.string.mitm_store_empty_title'),
                hint: !this.conn.coreReady ? $r('app.string.diagnostics_connect_hint') :
                  $r('app.string.mitm_store_empty_hint'),
                actions: (): void => this.StoreEmptyActions()
              })
            } else {
              Scroll() {
                Column() {
                  ForEach(this.visibleStore, (entry: MitmStoreEntry, idx: number): void => {
                    if (idx > 0) {
                      Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
                    }
                    Row({ space: 12 }) {
                      Column({ space: 3 }) {
                        Text(entry.key)
                          .fontFamily('monospace')
                          .fontSize(14.5)
                          .fontWeight(600)
                          .fontColor($r('sys.color.font_primary'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        Text(entry.val)
                          .fontFamily('monospace')
                          .fontSize(12.5)
                          .fontColor($r('sys.color.font_secondary'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                      .layoutWeight(1)
                      .alignItems(HorizontalAlign.Start)
                      SymbolIcon({ symbol: $r('sys.symbol.chevron_right'), iconSize: 16,
                        iconColor: $r('sys.color.font_tertiary') })
                    }
                    .width('100%')
                    .padding({ left: 16, right: 14, top: 12, bottom: 12 })
                    .onClick((): void => {
                      this.editingStore = entry;
                      this.storeIssue = '';
                      this.storeEditorShown = true;
                    })
                  }, (entry: MitmStoreEntry): string => entry.key)
                }
                .width('100%')
                .borderRadius(CARD_RADIUS)
                .clip(true)
                .backgroundColor(this.appStyle.palette.cardBackground)
                .margin({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 4, bottom: 28 })
              }
              .width('100%')
              .height('100%')
              .align(Alignment.Top)
              .clipContent(ContentClipMode.SAFE_AREA)
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring)
            }
          }

          Column().bindSheet($$this.scriptEditorShown, this.ScriptEditorSheetBuilder, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            height: SheetSize.LARGE,
            dragBar: false,
            showClose: false,
            keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
            systemMaterial: this.appStyle.sheetMaterial(),
            onWillDismiss: (action: DismissSheetAction): void => { if (!this.saving) { action.dismiss(); } }
          }, true))

          Column().bindSheet($$this.storeEditorShown, this.StoreEditorSheetBuilder, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            height: SheetSize.LARGE,
            dragBar: false,
            showClose: false,
            keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
            systemMaterial: this.appStyle.sheetMaterial(),
            onWillDismiss: (action: DismissSheetAction): void => { if (!this.saving) { action.dismiss(); } }
          }, true))
        }
        .width('100%')
        .layoutWeight(1)
      }
    }
  }
}
