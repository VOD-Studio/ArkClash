import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { Connection, connection } from '../../client/Connection';
import { getMainGroup, getRunningProfile } from '../../client/Controller';
import { findProfile, readListAsync } from '../../shared/profiles/Store';
import { readSummary, SummaryGroup } from '../../shared/profiles/Summary';
import { documentFileName, pickDocumentFile } from '../../client/DocumentPicker';
import {
  fetchMitmModules, MitmModuleSummary, MitmModuleWarning, mitmSummary, refreshMitmModule, toggleMitmModule
} from '../../client/Mitm';
import {
  cloneMitmSettings, emptyMitmSettings, importMitmSandboxAsset, MitmManagedModule, MitmPolicyMapping, MitmSettings,
  readImportedDocumentText, readMitmSettings, saveMitmSettings
} from '../../client/MitmSettings';
import {
  applyMitmModuleEdit, mitmModuleNameIssue, suggestMitmFileName, suggestMitmModuleName, unwrapMitmModuleUrl
} from '../../client/MitmModuleInput';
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
  ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, sectionTransition,
  SETTLE_SPRING, SHEET_CARD_RADIUS, SheetIconButton
} from '../../components/SheetParts';
import { SymbolIcon } from '../../components/SymbolIcon';
import { CARD_RADIUS, HEADER_GAP, PAGE_GUTTER } from '../../components/Theme';
import { adaptiveSheet } from '../../components/WindowInsets';
import { mitmErrorText, mitmModuleFormatShort } from './MitmLabels';
import { MitmPolicyDraft } from './MitmPolicyDraft';
import { MitmPolicySheet } from './MitmPolicySheet';

function moduleWarningText(warning: MitmModuleWarning): ResourceStr {
  switch (warning.reason) {
    case 'unknown_rule_policy': return $r('app.string.mitm_module_unknown_policy', warning.directive);
    case 'missing_rule_policy': return $r('app.string.mitm_module_missing_policy');
    case 'more_unknown_rule_policies': return $r('app.string.mitm_module_more_unknown_policies');
    default: return warning.line > 0 ? `L${warning.line}: ${warning.reason}` : warning.reason;
  }
}

/** 按模块名复用的视图模型：运行时元数据、开关与告警变化时原地刷新卡片，不打断展开状态。 */
@ObservedV2
class MitmModuleViewItem {
  readonly name: string;
  @Trace format: string | null = null;
  @Trace source: string = '';
  @Trace isRemote: boolean = false;
  @Trace isManaged: boolean = false;
  @Trace enabled: boolean = false;
  @Trace sha256: string | null = null;
  @Trace lastUpdated: number = 0;
  @Trace mitmHostnames: number = 0;
  @Trace rewrites: number = 0;
  @Trace mapLocals: number = 0;
  @Trace scripts: number = 0;
  @Trace rules: number = 0;
  @Trace warnings: MitmModuleWarning[] = [];
  @Trace managedDef: MitmManagedModule | undefined = undefined;

  constructor(name: string) {
    this.name = name;
  }
}

@ComponentV2
struct MitmModuleCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require item: MitmModuleViewItem;
  @Param busy: boolean = false;
  @Param anyBusy: boolean = false;
  @Param expanded: boolean = false;
  @Param coreReady: boolean = false;
  @Param reduceMotion: boolean = true;
  @Event onToggleExpand: () => void = (): void => {};
  @Event onLongPress: () => void = (): void => {};
  @Event onToggle: (val: boolean) => void = (_val: boolean): void => {};
  @Event onCopy: (text: string) => void = (_text: string): void => {};
  @Event onRefresh: () => void = (): void => {};
  @Event onEdit: () => void = (): void => {};
  @Event onPolicies: () => void = (): void => {};
  @Event onDelete: () => void = (): void => {};

  @Builder
  private CapabilityChip(text: ResourceStr, warn: boolean = false) {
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

  build() {
    Column() {
      Column({ space: 10 }) {
        Row({ space: 12 }) {
          Stack() {
            Text(mitmModuleFormatShort(this.item.format, this.item.source))
              .fontFamily('monospace')
              .fontSize(12)
              .fontWeight(700)
              .fontColor(this.item.enabled ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
          }
          .width(40)
          .height(40)
          .borderRadius(12)
          .backgroundColor(this.item.enabled ?
            this.appStyle.palette.brandSoft : this.appStyle.palette.tileBackground)
          .animation(this.reduceMotion ? { duration: 0 } : { curve: SETTLE_SPRING })

          Column({ space: 2 }) {
            Row({ space: 6 }) {
              Text(this.item.name)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(16)
                .lineHeight(22)
                .fontWeight(600)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
              if (this.item.isManaged) {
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

            Text(this.item.lastUpdated > 0 ?
              formatUpdatedAgo(this.item.lastUpdated * 1000, Date.now()) :
              (this.item.isRemote ? $r('app.string.mitm_source_remote') : $r('app.string.mitm_source_local')))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Stack({ alignContent: Alignment.Center }) {
            if (this.busy) {
              LoadingProgress().width(20).height(20).color(this.appStyle.palette.brand)
            } else {
              Toggle({ type: ToggleType.Switch, isOn: this.item.enabled })
                .selectedColor(this.appStyle.palette.brand)
                .onChange((val: boolean): void => {
                  if (val !== this.item.enabled) {
                    this.onToggle(val);
                  }
                })
            }
          }
          .width(46)
          .height(30)

          ExpandChevron({ expanded: this.expanded, reduceMotion: this.reduceMotion })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.item.mitmHostnames > 0 || this.item.rewrites > 0 || this.item.mapLocals > 0 || this.item.scripts > 0 ||
          this.item.rules > 0 || this.item.warnings.length > 0) {
          Flex({ wrap: FlexWrap.Wrap, space: { main: { value: 6, unit: 1 }, cross: { value: 6, unit: 1 } } }) {
            if (this.item.mitmHostnames > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_hosts', this.item.mitmHostnames))
            }
            if (this.item.rewrites > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_rewrites', this.item.rewrites))
            }
            if (this.item.mapLocals > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_maplocal', this.item.mapLocals))
            }
            if (this.item.scripts > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_scripts', this.item.scripts))
            }
            if (this.item.rules > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_rules', this.item.rules))
            }
            if (this.item.warnings.length > 0) {
              this.CapabilityChip($r('app.string.mitm_cap_warnings', this.item.warnings.length), true)
            }
          }
          .width('100%')
        }
      }
      .width('100%')
      .padding({ left: 16, right: 14, top: 13, bottom: 13 })
      .onClick((): void => this.onToggleExpand())
      .gesture(LongPressGesture({ repeat: false }).onAction((): void => this.onLongPress()))

      InlineExpand({ expanded: this.expanded, reduceMotion: this.reduceMotion }) {
        Column({ space: 10 }) {
          Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
          Column({ space: 8 }) {
            if (this.item.source !== '') {
              Text(this.item.source)
                .fontFamily('monospace')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .wordBreak(WordBreak.BREAK_ALL)
                .onClick((): void => this.onCopy(this.item.source))
            }
            if (this.item.sha256 !== null && this.item.sha256 !== '') {
              Text(`SHA-256: ${this.item.sha256.slice(0, 16)}…`)
                .fontFamily('monospace')
                .fontSize(11.5)
                .fontColor($r('sys.color.font_tertiary'))
                .onClick((): void => this.onCopy(this.item.sha256 ?? ''))
            }
            if (this.item.warnings.length > 0) {
              Column({ space: 6 }) {
                Repeat<MitmModuleWarning>(this.item.warnings)
                  .each((ri: RepeatItem<MitmModuleWarning>): void => {
                    Row({ space: 6 }) {
                      SymbolIcon({ symbol: $r('sys.symbol.exclamationmark_triangle'), iconSize: 14,
                        iconColor: $r('app.color.warning') })
                      Text(moduleWarningText(ri.item))
                        .fontFamily(this.appStyle.fontFamily)
                        .fontSize(12)
                        .lineHeight(17)
                        .fontColor($r('app.color.warning'))
                        .layoutWeight(1)
                    }
                    .width('100%')
                    .alignItems(VerticalAlign.Top)
                  })
                  .key((w: MitmModuleWarning, idx: number): string => `${idx}:${w.line}:${w.reason}:${w.directive}`)
              }
              .width('100%')
              .padding(10)
              .borderRadius(10)
              .backgroundColor($r('app.color.warning_soft'))
            }

            Button($r('app.string.mitm_policy_title'), { buttonStyle: ButtonStyleMode.NORMAL })
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.brandSoft)
              .width('100%')
              .height(40)
              .enabled(!this.anyBusy)
              .onClick((): void => this.onPolicies())

            Row({ space: 8 }) {
              if (this.item.isRemote && this.coreReady) {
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
                .enabled(!this.anyBusy)
                .onClick((): void => this.onRefresh())
              }
              if (this.item.isManaged && this.item.managedDef !== undefined) {
                Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                  Text($r('app.string.action_edit'))
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(13)
                    .fontWeight(500)
                    .fontColor($r('sys.color.font_primary'))
                }
                .height(32)
                .padding({ left: 12, right: 12 })
                .onClick((): void => this.onEdit())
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
                .onClick((): void => this.onDelete())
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
}

@ComponentV2
struct MitmModuleEditorSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param existing: MitmManagedModule | undefined = undefined;
  @Param initialLocalPath: string = '';
  @Param initialName: string = '';
  @Param @Require takenNames: Set<string>;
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
  private lastAutoName: string = '';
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
      this.nameText = suggestMitmFileName(this.initialName, this.takenNames);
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

  @Computed
  private get nameIssue(): string {
    return mitmModuleNameIssue(this.nameText.trim(), this.existing?.name ?? '', this.takenNames);
  }

  private submit(): void {
    const cleanName = this.nameText.trim();
    if (this.nameIssue !== '') {
      return;
    }
    const mod: MitmManagedModule = {
      name: cleanName,
      enabled: this.existing?.enabled ?? true,
      arguments: this.parseArguments()
    };
    if (this.sourceKind === 'url') {
      const cleanUrl = unwrapMitmModuleUrl(this.urlText);
      if (cleanUrl === '') {
        return;
      }
      mod.url = cleanUrl;
    } else {
      mod.path = this.localPathText.trim();
    }
    this.onSave(mod, this.existing?.name ?? '');
  }

  private canSubmit(): boolean {
    if (this.nameIssue !== '') { return false; }
    if (this.sourceKind === 'url') {
      return unwrapMitmModuleUrl(this.urlText) !== '';
    }
    return this.localPathText.trim() !== '';
  }

  private handleUrlChange(raw: string): void {
    this.urlText = raw;
    if (this.existing !== undefined) {
      return;
    }
    // 仅在名称为空或仍为上次自动推导值时补全名称，不覆盖用户手工输入。
    if (this.nameText.trim() === '' || this.nameText === this.lastAutoName) {
      this.lastAutoName = suggestMitmModuleName(raw, this.takenNames);
      this.nameText = this.lastAutoName;
    }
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
            if (this.nameText.trim() !== '' && this.nameIssue !== '') {
              Text(mitmErrorText(this.nameIssue))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontColor($r('app.color.status_error'))
            }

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
                .onChange((v: string): void => { this.handleUrlChange(v); })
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
  @Local private visibleItems: MitmModuleViewItem[] = [];
  @Local private takenNames: Set<string> = new Set<string>();
  @Local private hasRemoteModules: boolean = false;
  @Local private totalCount: number = 0;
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
  @Local private policyDraft?: MitmPolicyDraft = undefined;
  @Local private policyShown: boolean = false;
  @Local private actionTarget: MitmModuleViewItem | undefined = undefined;
  @Local private actionShown: boolean = false;
  // 按模块名持久复用同一份 @ObservedV2 对象，ForEach 保留卡片实例，@Trace 字段原位更新。
  private readonly itemPool: Map<string, MitmModuleViewItem> = new Map<string, MitmModuleViewItem>();
  private shown: boolean = false;
  private generation: number = 0;
  private editorRevision: string = '';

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

  private sameWarnings(a: MitmModuleWarning[], b: MitmModuleWarning[]): boolean {
    if (a.length !== b.length) { return false; }
    for (let i = 0; i < a.length; i++) {
      if (a[i].line !== b[i].line || a[i].reason !== b[i].reason || a[i].directive !== b[i].directive) {
        return false;
      }
    }
    return true;
  }

  private obtainItem(name: string): MitmModuleViewItem {
    let entry = this.itemPool.get(name);
    if (entry === undefined) {
      entry = new MitmModuleViewItem(name);
      this.itemPool.set(name, entry);
    }
    return entry;
  }

  private syncItems(): void {
    const orderedNames: string[] = [];
    const seen = new Set<string>();
    const managedMap = new Map<string, MitmManagedModule>();
    for (const managed of this.settings.modules) {
      managedMap.set(managed.name, managed);
    }
    for (const m of this.runtimeModules) {
      seen.add(m.name);
      orderedNames.push(m.name);
      const entry = this.obtainItem(m.name);
      const managed = managedMap.get(m.name);
      const isRemote = m.source.startsWith('http://') || m.source.startsWith('https://');
      if (entry.format !== m.format) { entry.format = m.format; }
      if (entry.source !== m.source) { entry.source = m.source; }
      if (entry.isRemote !== isRemote) { entry.isRemote = isRemote; }
      if (entry.isManaged !== (managed !== undefined)) { entry.isManaged = managed !== undefined; }
      if (entry.enabled !== m.enabled) { entry.enabled = m.enabled; }
      if (entry.sha256 !== m.sha256) { entry.sha256 = m.sha256; }
      if (entry.lastUpdated !== m.last_updated) { entry.lastUpdated = m.last_updated; }
      if (entry.mitmHostnames !== m.mitm_hostnames) { entry.mitmHostnames = m.mitm_hostnames; }
      if (entry.rewrites !== m.rewrites) { entry.rewrites = m.rewrites; }
      if (entry.mapLocals !== m.map_locals) { entry.mapLocals = m.map_locals; }
      if (entry.scripts !== m.scripts) { entry.scripts = m.scripts; }
      if (entry.rules !== m.rules) { entry.rules = m.rules; }
      if (!this.sameWarnings(entry.warnings, m.warnings)) { entry.warnings = m.warnings; }
      entry.managedDef = managed;
    }
    for (const managed of this.settings.modules) {
      if (seen.has(managed.name)) { continue; }
      seen.add(managed.name);
      orderedNames.push(managed.name);
      const entry = this.obtainItem(managed.name);
      const src = managed.url ?? managed.path ?? '';
      const fmt = managed.format ?? null;
      const isRemote = managed.url !== undefined && managed.url !== '';
      if (entry.format !== fmt) { entry.format = fmt; }
      if (entry.source !== src) { entry.source = src; }
      if (entry.isRemote !== isRemote) { entry.isRemote = isRemote; }
      if (!entry.isManaged) { entry.isManaged = true; }
      if (entry.enabled !== managed.enabled) { entry.enabled = managed.enabled; }
      if (entry.sha256 !== null) { entry.sha256 = null; }
      if (entry.lastUpdated !== 0) { entry.lastUpdated = 0; }
      if (entry.mitmHostnames !== 0) { entry.mitmHostnames = 0; }
      if (entry.rewrites !== 0) { entry.rewrites = 0; }
      if (entry.mapLocals !== 0) { entry.mapLocals = 0; }
      if (entry.scripts !== 0) { entry.scripts = 0; }
      if (entry.rules !== 0) { entry.rules = 0; }
      if (entry.warnings.length > 0) { entry.warnings = []; }
      entry.managedDef = managed;
    }

    const q = this.query.trim().toLowerCase();
    const next: MitmModuleViewItem[] = [];
    let anyRemote = false;
    for (const name of orderedNames) {
      const entry = this.itemPool.get(name);
      if (entry === undefined) { continue; }
      if (q === '' || entry.name.toLowerCase().includes(q) || entry.source.toLowerCase().includes(q)) {
        next.push(entry);
        if (entry.isRemote) { anyRemote = true; }
      }
    }
    this.takenNames = seen;
    this.totalCount = orderedNames.length;
    this.hasRemoteModules = anyRemote;
    const changed = next.length !== this.visibleItems.length ||
      next.some((item: MitmModuleViewItem, idx: number): boolean => item !== this.visibleItems[idx]);
    if (changed) {
      this.visibleItems = next;
    }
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
      this.syncItems();
    } finally {
      if (gen === this.generation) {
        this.loading = false;
        this.pageLoad.end(this.totalCount > 0, !this.reduceMotion && this.foreground);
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
      // 先落地已确认的开关态，避免并发 configRevision 刷新竞态时 Toggle 短暂闪回旧值。
      item.enabled = nextOn;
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
      for (const item of this.visibleItems) {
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

  private openEditor(existing?: MitmManagedModule, path: string = '', fileName: string = ''): void {
    this.editorRevision = this.settings.revision;
    this.editingModule = existing;
    this.importedLocalPath = path;
    this.importedLocalName = fileName;
    this.editorIssue = '';
    this.editorShown = true;
  }

  private async importLocalFile(): Promise<void> {
    try {
      const uri = await pickDocumentFile(this.context());
      if (uri === undefined) { return; }
      const rawName = documentFileName(uri);
      const text = await readImportedDocumentText(uri);
      const relPath = await importMitmSandboxAsset(this.context().filesDir, 'modules', rawName, text);
      this.openEditor(undefined, relPath, rawName);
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
      applyMitmModuleEdit(draft, mod, oldName, this.takenNames);
      const saved = await saveMitmSettings(this.context(), this.editorRevision, draft);
      this.settings = saved;
      this.syncItems();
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
      draft.policyMappings = draft.policyMappings.filter((m: MitmPolicyMapping): boolean => m.module !== name);
      const saved = await saveMitmSettings(this.context(), this.settings.revision, draft);
      this.settings = saved;
      this.syncItems();
      this.toast($r('app.string.mitm_deleted'));
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.saving = false;
    }
  }

  private async openPolicies(item: MitmModuleViewItem): Promise<void> {
    if (this.busyName !== '' || this.saving || this.policyShown) { return; }
    const filesDir = this.context().filesDir;
    const gen = this.generation;
    const online = this.conn.coreReady;
    this.busyName = item.name;
    try {
      const list = await readListAsync(filesDir);
      const profile = online ? await getRunningProfile(filesDir) : list.current;
      if (gen !== this.generation || !this.shown || !this.foreground) { return; }
      const record = findProfile(list, profile);
      if (record === undefined) {
        this.toast($r('app.string.home_no_profile'));
        return;
      }
      const draft = new MitmPolicyDraft(profile, record.name, item.name, this.settings, item.warnings);
      this.policyDraft = draft;
      this.editorIssue = '';
      this.policyShown = true;
      // 组名仅作快捷选项；内核未运行时也能按名称保存，加载时再核对实际出口。
      const names = online ? (await getMainGroup(filesDir))?.groups :
        (await readSummary(filesDir, profile))?.groups.map((group: SummaryGroup): string => group.name);
      if (gen === this.generation && names !== undefined) {
        draft.groups = names;
      }
    } catch (_error) {
      if (!this.policyShown) { this.toast($r('app.string.mitm_err_unavailable')); }
    } finally {
      this.busyName = '';
    }
  }

  private async savePolicies(draft: MitmPolicyDraft): Promise<void> {
    if (this.saving) { return; }
    this.saving = true;
    this.editorIssue = '';
    try {
      const next = cloneMitmSettings(this.settings);
      next.policyMappings = draft.updatedMappings(next.policyMappings);
      this.settings = await saveMitmSettings(this.context(), draft.revision, next);
      this.policyShown = false;
      this.toast($r('app.string.mitm_policy_saved'));
      await this.refresh();
    } catch (error) {
      this.editorIssue = mitmErrorText((error as Error).message);
    } finally {
      this.saving = false;
    }
  }

  private canDismissPolicies(): boolean {
    if (this.saving) { return false; }
    if (this.policyDraft !== undefined && this.policyDraft.isDirty()) {
      this.policyDraft.confirmDiscard = true;
      return false;
    }
    return true;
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
        .onClick((): void => this.openEditor())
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
        this.syncItems();
      },
      onQuery: (q: string): void => {
        this.query = q;
        this.syncItems();
      }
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
  EditorSheetBuilder() {
    MitmModuleEditorSheet({
      existing: this.editingModule,
      initialLocalPath: this.importedLocalPath,
      initialName: this.importedLocalName,
      takenNames: this.takenNames,
      saving: this.saving,
      issue: this.editorIssue,
      reduceMotion: this.reduceMotion,
      onSave: (mod: MitmManagedModule, oldName: string): void => { this.saveManagedModule(mod, oldName); },
      onClose: (): void => { this.editorShown = false; }
    })
  }

  @Builder
  PolicySheetBuilder() {
    if (this.policyDraft !== undefined) {
      MitmPolicySheet({
        draft: this.policyDraft,
        saving: this.saving,
        issue: this.editorIssue,
        reduceMotion: this.reduceMotion,
        onSave: (draft: MitmPolicyDraft): void => { this.savePolicies(draft); },
        onClose: (): void => { if (this.canDismissPolicies()) { this.policyShown = false; } },
        onDiscard: (): void => { this.policyShown = false; }
      })
    }
  }

  @Builder
  ActionSheetBuilder() {
    if (this.actionTarget !== undefined) {
      ObjectActionSheet({
        header: {
          badgeText: mitmModuleFormatShort(this.actionTarget.format, this.actionTarget.source),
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
            this.openEditor(target.managedDef);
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
      Flex({
        wrap: FlexWrap.Wrap,
        justifyContent: FlexAlign.Center,
        space: { main: { value: 12, unit: 1 }, cross: { value: 8, unit: 1 } }
      }) {
        EmptyAction({
          icon: $r('sys.symbol.link'),
          label: $r('app.string.mitm_module_import_url'),
          primary: true,
          motion: !this.reduceMotion,
          onPress: (): void => this.openEditor()
        })
        EmptyAction({
          icon: $r('sys.symbol.folder'),
          label: $r('app.string.mitm_module_import_file'),
          primary: false,
          motion: !this.reduceMotion,
          onPress: (): void => { this.importLocalFile(); }
        })
      }
      .width('100%')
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
          this.syncItems();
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
        if (this.visibleItems.length === 0 || this.pageLoad.holding) {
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
              ForEach(this.visibleItems, (item: MitmModuleViewItem): void => {
                MitmModuleCard({
                  item: item,
                  busy: this.busyName === item.name,
                  anyBusy: this.busyName !== '',
                  expanded: this.expandedNames.includes(item.name),
                  coreReady: this.conn.coreReady,
                  reduceMotion: this.reduceMotion,
                  onToggleExpand: (): void => this.toggleExpand(item.name),
                  onLongPress: (): void => {
                    this.actionTarget = item;
                    this.actionShown = true;
                  },
                  onToggle: (val: boolean): void => { this.toggleModule(item, val); },
                  onCopy: (text: string): void => { this.copyText(text); },
                  onRefresh: (): void => { this.refreshOne(item); },
                  onPolicies: (): void => { this.openPolicies(item); },
                  onEdit: (): void => this.openEditor(item.managedDef),
                  onDelete: (): void => { this.deleteManagedModule(item.name); }
                })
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

        Column().bindSheet($$this.policyShown, this.PolicySheetBuilder, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.LARGE,
          dragBar: false,
          showClose: false,
          keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
          systemMaterial: this.appStyle.sheetMaterial(),
          onWillDismiss: (action: DismissSheetAction): void => { if (this.canDismissPolicies()) { action.dismiss(); } },
          onDisappear: (): void => { this.policyDraft = undefined; }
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
