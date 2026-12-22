import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { Connection, connection } from '../../client/Connection';
import { documentFileName, pickDocumentFile } from '../../client/DocumentPicker';
import {
  fetchMitmModules, MitmModuleSummary, MitmModuleWarning, mitmSummary, refreshMitmModule, toggleMitmModule
} from '../../client/Mitm';
import {
  cloneMitmSettings, emptyMitmSettings, importMitmSandboxAsset, MitmManagedModule, MitmSettings,
  readImportedDocumentText, readMitmSettings, saveMitmSettings
} from '../../client/MitmSettings';
import { ObjectActionSheet, SheetActionItem, SheetObjectHeader } from '../../components/ActionSheet';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { DestinationTitle } from '../../components/DestinationTitle';
import { formatUpdatedAgo } from '../../components/Format';
import {
  HEADER_MENU_FONT, HEADER_MENU_RADIUS, HEADER_MENU_WIDTH, HeaderMenuActionButton
} from '../../components/HeaderMenu';
import { HeaderSearch } from '../../components/HeaderSearch';
import { EmptyAction, EmptyKind, IllustratedEmpty } from '../../components/IllustratedEmpty';
import { ExpandChevron, InlineExpand } from '../../components/InlineExpand';
import { menuIcon } from '../../components/MenuIcon';
import { PageLoad } from '../../components/PageLoad';
import { ScrollDestination } from '../../components/ScrollDestination';
import { ScrollSheet } from '../../components/ScrollSheet';
import {
  ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, SecondaryButton, sectionTransition,
  SETTLE_SPRING, SHEET_CARD_RADIUS, SheetIconButton
} from '../../components/SheetParts';
import { SymbolIcon } from '../../components/SymbolIcon';
import { CARD_RADIUS, HEADER_GAP, PAGE_GUTTER } from '../../components/Theme';
import { adaptiveSheet } from '../../components/WindowInsets';
import { mitmErrorText, mitmModuleFormatShort } from './MitmLabels';

interface MitmModuleViewItem {
  name: string;
  format: string | null;
  source: string;
  isRemote: boolean;
  isManaged: boolean;
  enabled: boolean;
  sha256: string | null;
  lastUpdated: number;
  mitmHostnames: number;
  rewrites: number;
  mapLocals: number;
  scripts: number;
  rules: number;
  warnings: MitmModuleWarning[];
  managedDef?: MitmManagedModule;
}

@ComponentV2
struct MitmModuleEditorSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param existing: MitmManagedModule | undefined = undefined;
  @Param initialLocalPath: string = '';
  @Param initialName: string = '';
  @Param saving: boolean = false;
  @Param issue: ResourceStr = '';
  @Param reduceMotion: boolean = true;
  @Event onSave: (module: MitmManagedModule, oldName: string) => void =
    (_module: MitmManagedModule, _oldName: string): void => {};
  @Event onClose: () => void = (): void => {};

  @Local private entered: boolean = false;
  @Local private nameText: string = '';
  @Local private sourceKind: 'url' | 'local' = 'url';
  @Local private urlText: string = '';
  @Local private localPathText: string = '';
  @Local private argsText: string = '';
  private readonly scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.entered = this.reduceMotion;
    if (this.existing !== undefined) {
      this.nameText = this.existing.name;
      if (this.existing.path !== undefined && this.existing.path !== '') {
        this.sourceKind = 'local';
        this.localPathText = this.existing.path;
      } else {
        this.sourceKind = 'url';
        this.urlText = this.existing.url ?? '';
      }
      const lines: string[] = [];
      for (const k of Object.keys(this.existing.arguments)) {
        lines.push(`${k} = ${this.existing.arguments[k]}`);
      }
      this.argsText = lines.join('\n');
    } else if (this.initialLocalPath !== '') {
      this.sourceKind = 'local';
      this.localPathText = this.initialLocalPath;
      this.nameText = this.initialName;
    }
  }

  private parseArguments(): Record<string, string> {
    const out: Record<string, string> = {};
    for (const raw of this.argsText.split(/\r?\n/)) {
      const line = raw.trim();
      if (line === '') { continue; }
      const idx = line.indexOf('=');
      if (idx <= 0) { continue; }
      const k = line.slice(0, idx).trim();
      const v = line.slice(idx + 1).trim();
      if (k !== '') {
        out[k] = v;
      }
    }
    return out;
  }

  private submit(): void {
    const cleanName = this.nameText.trim();
    if (cleanName === '') {
      return;
    }
    const mod: MitmManagedModule = {
      name: cleanName,
      enabled: this.existing?.enabled ?? true,
      arguments: this.parseArguments()
    };
    if (this.sourceKind === 'url') {
      mod.url = this.urlText.trim();
    } else {
      mod.path = this.localPathText.trim();
    }
    this.onSave(mod, this.existing?.name ?? '');
  }

  private canSubmit(): boolean {
    if (this.nameText.trim() === '') { return false; }
    if (this.sourceKind === 'url') {
      const u = this.urlText.trim();
      return u.startsWith('http://') || u.startsWith('https://');
    }
    return this.localPathText.trim() !== '';
  }

  build() {
    ScrollSheet({
      heading: this.existing !== undefined ? $r('app.string.mitm_module_edit_title') :
        $r('app.string.mitm_module_add_title'),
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
            TextInput({ text: this.nameText, placeholder: 'adblock-module' })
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

            if (this.sourceKind === 'url') {
              Text($r('app.string.mitm_module_url_label'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('sys.color.font_secondary'))
              TextInput({ text: this.urlText, placeholder: 'https://example.com/demo.sgmodule' })
                .fontFamily('monospace')
                .fontSize(13.5)
                .fontColor($r('sys.color.font_primary'))
                .placeholderColor($r('sys.color.font_tertiary'))
                .caretColor(this.appStyle.palette.brand)
                .backgroundColor(this.appStyle.palette.surfaceBlock)
                .borderRadius(12)
                .height(44)
                .padding({ left: 12, right: 12 })
                .onChange((v: string): void => { this.urlText = v; })
            } else {
              Text($r('app.string.mitm_module_path_label'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('sys.color.font_secondary'))
              Text(this.localPathText)
                .fontFamily('monospace')
                .fontSize(13)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
                .padding(12)
                .borderRadius(12)
                .backgroundColor(this.appStyle.palette.surfaceBlock)
            }

            Text($r('app.string.mitm_module_args_label'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor($r('sys.color.font_secondary'))
            TextArea({ text: this.argsText, placeholder: 'key = value' })
              .fontFamily('monospace')
              .fontSize(13)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .caretColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .padding(12)
              .constraintSize({ minHeight: 84 })
              .onChange((v: string): void => { this.argsText = v; })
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

          if (this.issue !== '') {
            NoteCard({
              icon: $r('sys.symbol.exclamationmark_circle'),
              text: this.issue,
              error: true
            })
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

/** MITM 模块管理页：支持 Surge(.sgmodule) / Loon(.plugin) / Stash 模块启停、远程刷新、警告展开与 URL/本地导入。 */
@ComponentV2
export struct MitmModulesPage {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = true;

  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private settings: MitmSettings = emptyMitmSettings();
  @Local private runtimeModules: MitmModuleSummary[] = [];
  @Local private loading: boolean = true;
  @Local private pageLoad: PageLoad = new PageLoad();
  @Local private searchShown: boolean = false;
  @Local private query: string = '';
  @Local private expandedNames: string[] = [];
  @Local private busyName: string = '';
  @Local private refreshingAll: boolean = false;
  @Local private saving: boolean = false;
  @Local private editorShown: boolean = false;
  @Local private editingModule: MitmManagedModule | undefined = undefined;
  @Local private importedLocalPath: string = '';
  @Local private importedLocalName: string = '';
  @Local private editorIssue: ResourceStr = '';
  @Local private actionTarget: MitmModuleViewItem | undefined = undefined;
  @Local private actionShown: boolean = false;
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
  get items(): MitmModuleViewItem[] {
    const map = new Map<string, MitmModuleViewItem>();
    for (const m of this.runtimeModules) {
      map.set(m.name, {
        name: m.name,
        format: m.format,
        source: m.source,
        isRemote: m.source.startsWith('http://') || m.source.startsWith('https://'),
        isManaged: false,
        enabled: m.enabled,
        sha256: m.sha256,
        lastUpdated: m.last_updated,
        mitmHostnames: m.mitm_hostnames,
        rewrites: m.rewrites,
        mapLocals: m.map_locals,
        scripts: m.scripts,
        rules: m.rules,
        warnings: m.warnings
      });
    }
    for (const managed of this.settings.modules) {
      const existing = map.get(managed.name);
      if (existing !== undefined) {
        existing.isManaged = true;
        existing.managedDef = managed;
      } else {
        const src = managed.url ?? managed.path ?? '';
        map.set(managed.name, {
          name: managed.name,
          format: managed.format ?? null,
          source: src,
          isRemote: managed.url !== undefined && managed.url !== '',
          isManaged: true,
          enabled: managed.enabled,
          sha256: null,
          lastUpdated: 0,
          mitmHostnames: 0,
          rewrites: 0,
          mapLocals: 0,
          scripts: 0,
          rules: 0,
          warnings: [],
          managedDef: managed
        });
      }
    }
    const q = this.query.trim().toLowerCase();
    const list = Array.from(map.values());
    if (q === '') {
      return list;
    }
    return list.filter((item: MitmModuleViewItem): boolean =>
      item.name.toLowerCase().includes(q) || item.source.toLowerCase().includes(q));
  }

  @Computed
  get hasRemoteModules(): boolean {
    return this.items.some((item: MitmModuleViewItem): boolean => item.isRemote);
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
      const nextRuntime = online ?
        await fetchMitmModules(filesDir).catch((): MitmModuleSummary[] => []) : [];
      if (gen !== this.generation) { return; }
      this.settings = nextSettings;
      this.runtimeModules = nextRuntime;
    } finally {
      if (gen === this.generation) {
        this.loading = false;
        this.pageLoad.end(this.items.length > 0, !this.reduceMotion && this.foreground);
      }
    }
  }

  private async toggleModule(item: MitmModuleViewItem, nextOn: boolean): Promise<void> {
    if (this.busyName !== '' || this.saving) {
      return;
    }
    this.busyName = item.name;
    const filesDir = this.context().filesDir;
    try {
      if (item.isManaged) {
        const draft = cloneMitmSettings(this.settings);
        const found = draft.modules.find((m: MitmManagedModule): boolean => m.name === item.name);
        if (found !== undefined) {
          found.enabled = nextOn;
        }
        const saved = await saveMitmSettings(this.context(), this.settings.revision, draft);
        this.settings = saved;
      } else if (this.conn.coreReady) {
        await toggleMitmModule(filesDir, item.name, nextOn);
      }
      await this.refresh();
      mitmSummary.refresh(filesDir, this.conn.coreReady).catch((): void => {});
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.busyName = '';
    }
  }

  private async refreshOne(item: MitmModuleViewItem): Promise<void> {
    if (this.busyName !== '' || !this.conn.coreReady) {
      return;
    }
    this.busyName = item.name;
    try {
      await refreshMitmModule(this.context().filesDir, item.name);
      this.toast($r('app.string.mitm_module_refreshed', item.name));
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.busyName = '';
    }
  }

  private async refreshAllRemote(): Promise<void> {
    if (this.refreshingAll || !this.conn.coreReady) {
      return;
    }
    this.refreshingAll = true;
    try {
      for (const item of this.items) {
        if (item.isRemote) {
          await refreshMitmModule(this.context().filesDir, item.name);
        }
      }
      this.toast($r('app.string.mitm_modules_refreshed_all'));
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.refreshingAll = false;
    }
  }

  private async importLocalFile(): Promise<void> {
    try {
      const uri = await pickDocumentFile(this.context());
      if (uri === undefined) { return; }
      const rawName = documentFileName(uri);
      const text = await readImportedDocumentText(uri);
      const relPath = await importMitmSandboxAsset(this.context().filesDir, 'modules', rawName, text);
      this.editingModule = undefined;
      this.importedLocalPath = relPath;
      this.importedLocalName = rawName.replace(/\.(sgmodule|plugin|stoverride|yaml|yml|txt)$/i, '');
      this.editorIssue = '';
      this.editorShown = true;
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    }
  }

  private async saveManagedModule(mod: MitmManagedModule, oldName: string): Promise<void> {
    if (this.saving) { return; }
    this.saving = true;
    this.editorIssue = '';
    try {
      const draft = cloneMitmSettings(this.settings);
      draft.enabled = true;
      const idx = draft.modules.findIndex((m: MitmManagedModule): boolean =>
        m.name === (oldName !== '' ? oldName : mod.name));
      if (idx >= 0) {
        draft.modules[idx] = mod;
      } else {
        draft.modules.push(mod);
      }
      const saved = await saveMitmSettings(this.context(), this.settings.revision, draft);
      this.settings = saved;
      this.editorShown = false;
      this.toast($r('app.string.mitm_saved'));
      await this.refresh();
    } catch (error) {
      this.editorIssue = mitmErrorText((error as Error).message);
    } finally {
      this.saving = false;
    }
  }

  private async deleteManagedModule(name: string): Promise<void> {
    if (this.saving) { return; }
    this.saving = true;
    try {
      const draft = cloneMitmSettings(this.settings);
      draft.modules = draft.modules.filter((m: MitmManagedModule): boolean => m.name !== name);
      const saved = await saveMitmSettings(this.context(), this.settings.revision, draft);
      this.settings = saved;
      this.toast($r('app.string.mitm_deleted'));
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.saving = false;
    }
  }

  private toggleExpand(name: string): void {
    const exists = this.expandedNames.includes(name);
    this.expandedNames = exists ?
      this.expandedNames.filter((n: string): boolean => n !== name) :
      [...this.expandedNames, name];
  }

  private async copyText(text: string): Promise<void> {
    if (text === '') { return; }
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      this.toast($r('app.string.diagnostics_copied'));
    } catch (_error) {}
  }

  @Builder
  AddMenu() {
    Menu() {
      MenuItem({
        content: $r('app.string.mitm_module_import_url'),
        startIcon: menuIcon($r('sys.symbol.link'))
      })
        .onClick((): void => {
          this.editingModule = undefined;
          this.importedLocalPath = '';
          this.importedLocalName = '';
          this.editorIssue = '';
          this.editorShown = true;
        })
      MenuItem({
        content: $r('app.string.mitm_module_import_file'),
        startIcon: menuIcon($r('sys.symbol.folder'))
      })
        .onClick((): void => { this.importLocalFile(); })
    }
    .font(HEADER_MENU_FONT)
    .width(HEADER_MENU_WIDTH)
    .radius(HEADER_MENU_RADIUS)
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.mitm_modules_title') })
  }

  @Builder
  SearchHeading() {
    HeaderSearch({
      title: (): void => this.HeaderTitle(),
      open: this.searchShown || this.query !== '',
      query: this.query,
      placeholder: $r('app.string.mitm_modules_search'),
      searchLabel: $r('app.string.mitm_modules_search'),
      clearLabel: $r('app.string.header_search_clear'),
      closeLabel: $r('app.string.header_search_close'),
      leadingGap: HEADER_GAP,
      trailingGap: HEADER_GAP,
      motionEnabled: !this.reduceMotion,
      onOpen: (): void => { this.searchShown = true; },
      onClose: (): void => {
        this.searchShown = false;
        this.query = '';
      },
      onQuery: (q: string): void => { this.query = q; }
    })
  }

  @Builder
  HeaderActions() {
    Row({ space: HEADER_GAP }) {
      if (this.hasRemoteModules && this.conn.coreReady) {
        SheetIconButton({
          icon: $r('sys.symbol.arrow_2_circlepath'),
          label: $r('app.string.mitm_modules_refresh_all'),
          busy: this.refreshingAll,
          motionEnabled: !this.reduceMotion,
          onPress: (): void => { this.refreshAllRemote(); }
        })
      }
      HeaderMenuActionButton({
        icon: $r('sys.symbol.plus'),
        label: $r('app.string.mitm_module_add_title'),
        menu: (): void => this.AddMenu(),
        motionEnabled: !this.reduceMotion
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: PAGE_GUTTER })
  }

  @Builder
  CapabilityChip(text: ResourceStr, warn: boolean = false) {
    Text(text)
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(11.5)
      .fontWeight(600)
      .fontFeature('"tnum" on')
      .fontColor(warn ? $r('app.color.warning') : $r('sys.color.font_secondary'))
      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      .borderRadius(9)
      .backgroundColor(warn ? $r('app.color.warning_soft') : this.appStyle.palette.surfaceBlock)
  }

  @Builder
  ModuleCard(item: MitmModuleViewItem) {
    Column() {
      Column({ space: 10 }) {
        Row({ space: 12 }) {
          Stack() {
            Text(mitmModuleFormatShort(item.format))
              .fontFamily('monospace')
              .fontSize(12)
              .fontWeight(700)
              .fontColor(item.enabled ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
          }
          .width(40)
          .height(40)
          .borderRadius(12)
          .backgroundColor(item.enabled ?
            this.appStyle.palette.brandSoft : this.appStyle.palette.tileBackground)
          .animation(this.reduceMotion ? { duration: 0 } : { curve: SETTLE_SPRING })

          Column({ space: 2 }) {
            Row({ space: 6 }) {
              Text(item.name)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(16)
                .lineHeight(22)
                .fontWeight(600)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
              if (item.isManaged) {
                Text($r('app.string.mitm_badge_managed'))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(10.5)
                  .fontWeight(600)
                  .fontColor(this.appStyle.palette.brand)
                  .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
                  .borderRadius(8)
                  .backgroundColor(this.appStyle.palette.brandSoft)
                  .flexShrink(0)
              }
            }
            .width('100%')

            Text(item.lastUpdated > 0 ?
              formatUpdatedAgo(item.lastUpdated * 1000, Date.now()) :
              (item.isRemote ? $r('app.string.mitm_source_remote') : $r('app.string.mitm_source_local')))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Stack({ alignContent: Alignment.Center }) {
            if (this.busyName === item.name) {
              LoadingProgress().width(20).height(20).color(this.appStyle.palette.brand)
            } else {
              Toggle({ type: ToggleType.Switch, isOn: item.enabled })
                .selectedColor(this.appStyle.palette.brand)
                .onChange((val: boolean): void => {
                  if (val !== item.enabled) {
                    this.toggleModule(item, val);
                  }
                })
            }
          }
          .width(46)
          .height(30)

          ExpandChevron({ expanded: this.expandedNames.includes(item.name), reduceMotion: this.reduceMotion })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (item.mitmHostnames > 0 || item.rewrites > 0 || item.mapLocals > 0 || item.scripts > 0 ||
          item.rules > 0 || item.warnings.length > 0) {
          Flex({ wrap: FlexWrap.Wrap, space: { main: { value: 6, unit: 1 }, cross: { value: 6, unit: 1 } } }) {
            if (item.mitmHostnames > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_hosts', item.mitmHostnames))
            }
            if (item.rewrites > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_rewrites', item.rewrites))
            }
            if (item.mapLocals > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_maplocal', item.mapLocals))
            }
            if (item.scripts > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_scripts', item.scripts))
            }
            if (item.rules > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_rules', item.rules))
            }
            if (item.warnings.length > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_warnings', item.warnings.length), true)
            }
          }
          .width('100%')
        }
      }
      .width('100%')
      .padding({ left: 16, right: 14, top: 13, bottom: 13 })
      .onClick((): void => this.toggleExpand(item.name))
      .gesture(LongPressGesture({ repeat: false }).onAction((): void => {
        this.actionTarget = item;
        this.actionShown = true;
      }))

      InlineExpand({ expanded: this.expandedNames.includes(item.name), reduceMotion: this.reduceMotion }) {
        Column({ space: 10 }) {
          Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
          Column({ space: 8 }) {
            if (item.source !== '') {
              Text(item.source)
                .fontFamily('monospace')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .wordBreak(WordBreak.BREAK_ALL)
                .onClick((): void => { this.copyText(item.source); })
            }
            if (item.sha256 !== null && item.sha256 !== '') {
              Text(`SHA-256: ${item.sha256.slice(0, 16)}…`)
                .fontFamily('monospace')
                .fontSize(11.5)
                .fontColor($r('sys.color.font_tertiary'))
                .onClick((): void => { this.copyText(item.sha256 ?? ''); })
            }
            if (item.warnings.length > 0) {
              Column({ space: 6 }) {
                ForEach(item.warnings, (w: MitmModuleWarning, idx: number): void => {
                  Row({ space: 6 }) {
                    SymbolIcon({ symbol: $r('sys.symbol.exclamationmark_triangle'), iconSize: 14,
                      iconColor: $r('app.color.warning') })
                    Text(w.section ? `[${w.section}] ${w.message}` : w.message)
                      .fontFamily(this.appStyle.fontFamily)
                      .fontSize(12)
                      .lineHeight(17)
                      .fontColor($r('app.color.warning'))
                      .layoutWeight(1)
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Top)
                }, (w: MitmModuleWarning, idx: number): string => `${idx}:${w.message}`)
              }
              .width('100%')
              .padding(10)
              .borderRadius(10)
              .backgroundColor($r('app.color.warning_soft'))
            }

            Row({ space: 8 }) {
              if (item.isRemote && this.conn.coreReady) {
                Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                  Text($r('app.string.mitm_module_refresh_one'))
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(13)
                    .fontWeight(600)
                    .fontColor(this.appStyle.palette.brand)
                }
                .height(32)
                .padding({ left: 12, right: 12 })
                .backgroundColor(this.appStyle.palette.brandSoft)
                .enabled(this.busyName === '')
                .onClick((): void => { this.refreshOne(item); })
              }
              if (item.isManaged && item.managedDef !== undefined) {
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
                  this.editingModule = item.managedDef;
                  this.importedLocalPath = '';
                  this.importedLocalName = '';
                  this.editorIssue = '';
                  this.editorShown = true;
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
                .onClick((): void => { this.deleteManagedModule(item.name); })
              }
            }
            .width('100%')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 16, right: 16, top: 2, bottom: 14 })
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
  EditorSheetBuilder() {
    MitmModuleEditorSheet({
      existing: this.editingModule,
      initialLocalPath: this.importedLocalPath,
      initialName: this.importedLocalName,
      saving: this.saving,
      issue: this.editorIssue,
      reduceMotion: this.reduceMotion,
      onSave: (mod: MitmManagedModule, oldName: string): void => { this.saveManagedModule(mod, oldName); },
      onClose: (): void => { this.editorShown = false; }
    })
  }

  @Builder
  ActionSheetBuilder() {
    if (this.actionTarget !== undefined) {
      ObjectActionSheet({
        header: {
          badgeText: mitmModuleFormatShort(this.actionTarget.format),
          badgeTint: 'brand',
          title: this.actionTarget.name,
          subtitle: this.actionTarget.source
        } as SheetObjectHeader,
        actions: this.moduleActions(this.actionTarget),
        dangerActions: this.actionTarget.isManaged ?
          [{ key: 'delete', label: $r('app.string.action_delete'), icon: $r('sys.symbol.trash'), danger: true }] : [],
        onAction: (key: string): void => {
          const target = this.actionTarget;
          this.actionShown = false;
          if (target === undefined) { return; }
          if (key === 'copy') {
            this.copyText(target.source);
          } else if (key === 'refresh') {
            this.refreshOne(target);
          } else if (key === 'edit' && target.managedDef !== undefined) {
            this.editingModule = target.managedDef;
            this.editorIssue = '';
            this.editorShown = true;
          } else if (key === 'delete') {
            this.deleteManagedModule(target.name);
          }
        }
      })
    }
  }

  private moduleActions(target: MitmModuleViewItem): SheetActionItem[] {
    const list: SheetActionItem[] = [
      { key: 'copy', label: $r('app.string.mitm_action_copy_source'), icon: $r('sys.symbol.rectangle_on_rectangle') }
    ];
    if (target.isRemote && this.conn.coreReady) {
      list.push({ key: 'refresh', label: $r('app.string.mitm_module_refresh_one'), icon: $r('sys.symbol.arrow_2_circlepath') });
    }
    if (target.isManaged) {
      list.push({ key: 'edit', label: $r('app.string.action_edit'), icon: $r('sys.symbol.square_and_pencil') });
    }
    return list;
  }

  @Builder
  EmptyActions() {
    if (this.query.trim() === '' && !this.pageLoad.holding) {
      EmptyAction({
        icon: $r('sys.symbol.link'),
        label: $r('app.string.mitm_module_import_url'),
        primary: true,
        motion: !this.reduceMotion,
        onPress: (): void => {
          this.editingModule = undefined;
          this.importedLocalPath = '';
          this.editorIssue = '';
          this.editorShown = true;
        }
      })
      EmptyAction({
        icon: $r('sys.symbol.folder'),
        label: $r('app.string.mitm_module_import_file'),
        primary: false,
        motion: !this.reduceMotion,
        onPress: (): void => { this.importLocalFile(); }
      })
    }
  }

  private emptyKind(): EmptyKind {
    if (this.pageLoad.holding) { return this.pageLoad.kind; }
    return this.query.trim() !== '' ? 'noMatch' : 'empty';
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
      Stack() {
        if (this.items.length === 0 || this.pageLoad.holding) {
          IllustratedEmpty({
            kind: this.emptyKind(),
            motion: !this.reduceMotion && this.foreground,
            heading: this.query.trim() !== '' ? $r('app.string.diagnostics_no_matches') :
              $r('app.string.mitm_modules_empty_title'),
            hint: this.query.trim() !== '' ? $r('app.string.diagnostics_adjust_filters') :
              $r('app.string.mitm_modules_empty_hint'),
            actions: (): void => this.EmptyActions()
          })
        } else {
          Scroll() {
            Column({ space: 10 }) {
              ForEach(this.items, (item: MitmModuleViewItem): void => {
                this.ModuleCard(item)
              }, (item: MitmModuleViewItem): string => item.name)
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
        }

        Column().bindSheet($$this.editorShown, this.EditorSheetBuilder, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.LARGE,
          dragBar: false,
          showClose: false,
          keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
          systemMaterial: this.appStyle.sheetMaterial(),
          onWillDismiss: (action: DismissSheetAction): void => { if (!this.saving) { action.dismiss(); } }
        }, true))

        Column().bindSheet($$this.actionShown, this.ActionSheetBuilder, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.FIT_CONTENT,
          showClose: false,
          systemMaterial: this.appStyle.sheetMaterial()
        }))
      }
      .width('100%')
      .height('100%')
    }
  }
}

export { SecondaryButton };
