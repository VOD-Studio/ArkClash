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

/** 按脚本名复用的视图模型：执行次数、日志与开关变化时原地刷新卡片。 */
@ObservedV2
class MitmScriptViewItem {
  readonly name: string;
  @Trace kind: string = '';
  @Trace source: string = '';
  @Trace module: string | null = null;
  @Trace enabled: boolean = false;
  @Trace runCount: number = 0;
  @Trace errorCount: number = 0;
  @Trace lastRunMs: number | null = null;
  @Trace lastDurationMs: number | null = null;
  @Trace lastError: string | null = null;
  @Trace recentLogs: MitmScriptConsoleEntry[] = [];
  @Trace isManaged: boolean = false;
  @Trace managedDef: MitmManagedScript | undefined = undefined;

  constructor(name: string) {
    this.name = name;
  }
}

/** 按键名复用的 `$persistentStore` 条目：编辑保存后值文本原地刷新。 */
@ObservedV2
class MitmStoreEntry {
  readonly key: string;
  @Trace val: string;

  constructor(key: string, val: string) {
    this.key = key;
    this.val = val;
  }
}

@ComponentV2
struct MitmStoreRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require entry: MitmStoreEntry;
  @Param showDivider: boolean = false;
  @Event onTap: () => void = (): void => {};

  build() {
    Column() {
      if (this.showDivider) {
        Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
      }
      Row({ space: 12 }) {
        Column({ space: 3 }) {
          Text(this.entry.key)
            .fontFamily('monospace')
            .fontSize(14.5)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.entry.val)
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
      .onClick((): void => this.onTap())
    }
    .width('100%')
  }
}

@ComponentV2
struct MitmScriptCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require item: MitmScriptViewItem;
  @Param running: boolean = false;
  @Param anyRunning: boolean = false;
  @Param expanded: boolean = false;
  @Param coreReady: boolean = false;
  @Param reduceMotion: boolean = true;
  @Event onToggleExpand: () => void = (): void => {};
  @Event onToggle: (val: boolean) => void = (_val: boolean): void => {};
  @Event onRunNow: () => void = (): void => {};
  @Event onCopyLogs: (text: string) => void = (_text: string): void => {};
  @Event onEdit: () => void = (): void => {};
  @Event onDelete: () => void = (): void => {};

  build() {
    Column() {
      Column({ space: 6 }) {
        Row({ space: 10 }) {
          Text(mitmScriptKindShort(this.item.kind))
            .fontFamily('monospace')
            .fontSize(10.5)
            .fontWeight(700)
            .fontColor(mitmScriptKindBadge(this.item.kind, this.appStyle.palette).ink)
            .padding({ left: 6, right: 6, top: 3, bottom: 3 })
            .borderRadius(7)
            .backgroundColor(mitmScriptKindBadge(this.item.kind, this.appStyle.palette).tint)
            .flexShrink(0)

          Column({ space: 2 }) {
            Row({ space: 6 }) {
              Text(this.item.name)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(15.5)
                .lineHeight(21)
                .fontWeight(600)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
              if (this.item.module !== null && this.item.module !== '') {
                Text(this.item.module)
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
              Text($r('app.string.mitm_script_runs', this.item.runCount))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12)
                .fontFeature('"tnum" on')
                .fontColor($r('sys.color.font_secondary'))
              if (this.item.lastDurationMs !== null) {
                Text(formatMillis(this.item.lastDurationMs))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .fontFeature('"tnum" on')
                  .fontColor($r('sys.color.font_tertiary'))
              }
              if (this.item.errorCount > 0) {
                Text($r('app.string.mitm_script_errors', this.item.errorCount))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .fontFeature('"tnum" on')
                  .fontColor($r('app.color.status_error'))
              }
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          if ((this.item.kind === 'cron' || this.item.kind === 'event') && this.coreReady) {
            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
              if (this.running) {
                LoadingProgress().width(16).height(16).color(this.appStyle.palette.brand)
              } else {
                SymbolIcon({ symbol: $r('sys.symbol.play_fill'), iconSize: 14, iconColor: this.appStyle.palette.brand })
              }
            }
            .width(32)
            .height(32)
            .padding(0)
            .backgroundColor(this.appStyle.palette.brandSoft)
            .enabled(!this.anyRunning)
            .onClick((): void => this.onRunNow())
          }

          Toggle({ type: ToggleType.Switch, isOn: this.item.enabled })
            .selectedColor(this.appStyle.palette.brand)
            .onChange((val: boolean): void => {
              if (val !== this.item.enabled) {
                this.onToggle(val);
              }
            })

          ExpandChevron({ expanded: this.expanded, reduceMotion: this.reduceMotion })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .onClick((): void => this.onToggleExpand())

      InlineExpand({ expanded: this.expanded, reduceMotion: this.reduceMotion }) {
        Column({ space: 10 }) {
          Divider().color(this.appStyle.palette.divider).margin({ left: 14, right: 14 })
          Column({ space: 8 }) {
            if (this.item.lastError !== null && this.item.lastError !== '') {
              NoteCard({ icon: $r('sys.symbol.exclamationmark_circle'), text: this.item.lastError, error: true })
            }
            if (this.item.recentLogs.length > 0) {
              Column({ space: 4 }) {
                Repeat<MitmScriptConsoleEntry>(this.item.recentLogs)
                  .each((ri: RepeatItem<MitmScriptConsoleEntry>): void => {
                    Text(`${ri.item.timestamp_unix_ms ? `${formatCaptureClock(ri.item.timestamp_unix_ms)} ` : ''}${ri.item.message}`)
                      .fontFamily('monospace')
                      .fontSize(11.5)
                      .lineHeight(17)
                      .fontColor(ri.item.level === 'error' ? $r('app.color.status_error') : $r('sys.color.font_primary'))
                      .wordBreak(WordBreak.BREAK_ALL)
                      .width('100%')
                  })
                  .key((entry: MitmScriptConsoleEntry, idx: number): string =>
                    `${idx}:${entry.timestamp_unix_ms}:${entry.message}`)
              }
              .width('100%')
              .padding(10)
              .borderRadius(10)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .onClick((): void => {
                const allText = this.item.recentLogs.map<string>((e: MitmScriptConsoleEntry): string => e.message).join('\n');
                this.onCopyLogs(allText);
              })
            } else {
              Text($r('app.string.mitm_script_no_logs'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12.5)
                .fontColor($r('sys.color.font_tertiary'))
            }

            if (this.item.isManaged && this.item.managedDef !== undefined) {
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
  @Local private visibleScripts: MitmScriptViewItem[] = [];
  @Local private visibleStore: MitmStoreEntry[] = [];
  @Local private totalScripts: number = 0;
  @Local private totalStore: number = 0;
  @Local private firstStoreKey: string = '';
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

  // 按脚本名 / 键名持久复用同一份 @ObservedV2 对象，保证字段变化时原地刷新。
  private readonly scriptPool: Map<string, MitmScriptViewItem> = new Map<string, MitmScriptViewItem>();
  private readonly storePool: Map<string, MitmStoreEntry> = new Map<string, MitmStoreEntry>();
  private rawStoreKeys: string[] = [];
  private rawStoreMap: Record<string, string> = {};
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

  private sameLogs(a: MitmScriptConsoleEntry[], b: MitmScriptConsoleEntry[]): boolean {
    if (a.length !== b.length) { return false; }
    for (let i = 0; i < a.length; i++) {
      if (a[i].timestamp_unix_ms !== b[i].timestamp_unix_ms ||
        a[i].level !== b[i].level || a[i].message !== b[i].message) {
        return false;
      }
    }
    return true;
  }

  private obtainScript(name: string): MitmScriptViewItem {
    let entry = this.scriptPool.get(name);
    if (entry === undefined) {
      entry = new MitmScriptViewItem(name);
      this.scriptPool.set(name, entry);
    }
    return entry;
  }

  private syncScripts(): void {
    const orderedNames: string[] = [];
    const seen = new Set<string>();
    const managedMap = new Map<string, MitmManagedScript>();
    for (const m of this.settings.scripts) {
      managedMap.set(m.name, m);
    }
    for (const s of this.runtimeScripts) {
      seen.add(s.name);
      orderedNames.push(s.name);
      const entry = this.obtainScript(s.name);
      const managed = managedMap.get(s.name);
      if (entry.kind !== s.type) { entry.kind = s.type; }
      if (entry.source !== s.source) { entry.source = s.source; }
      if (entry.module !== s.module) { entry.module = s.module; }
      if (entry.enabled !== s.enabled) { entry.enabled = s.enabled; }
      if (entry.runCount !== s.run_count) { entry.runCount = s.run_count; }
      if (entry.errorCount !== s.error_count) { entry.errorCount = s.error_count; }
      if (entry.lastRunMs !== s.last_run_at_unix_ms) { entry.lastRunMs = s.last_run_at_unix_ms; }
      if (entry.lastDurationMs !== s.last_duration_ms) { entry.lastDurationMs = s.last_duration_ms; }
      if (entry.lastError !== s.last_error) { entry.lastError = s.last_error; }
      if (!this.sameLogs(entry.recentLogs, s.recent_logs)) { entry.recentLogs = s.recent_logs; }
      if (entry.isManaged !== (managed !== undefined)) { entry.isManaged = managed !== undefined; }
      entry.managedDef = managed;
    }
    for (const m of this.settings.scripts) {
      if (seen.has(m.name)) { continue; }
      seen.add(m.name);
      orderedNames.push(m.name);
      const entry = this.obtainScript(m.name);
      const src = m.scriptPath ?? 'inline';
      if (entry.kind !== m.type) { entry.kind = m.type; }
      if (entry.source !== src) { entry.source = src; }
      if (entry.module !== null) { entry.module = null; }
      if (entry.enabled !== m.enabled) { entry.enabled = m.enabled; }
      if (entry.runCount !== 0) { entry.runCount = 0; }
      if (entry.errorCount !== 0) { entry.errorCount = 0; }
      if (entry.lastRunMs !== null) { entry.lastRunMs = null; }
      if (entry.lastDurationMs !== null) { entry.lastDurationMs = null; }
      if (entry.lastError !== null) { entry.lastError = null; }
      if (entry.recentLogs.length > 0) { entry.recentLogs = []; }
      if (!entry.isManaged) { entry.isManaged = true; }
      entry.managedDef = m;
    }

    const q = this.query.trim().toLowerCase();
    const next: MitmScriptViewItem[] = [];
    for (const name of orderedNames) {
      const item = this.scriptPool.get(name);
      if (item === undefined) { continue; }
      if (this.kindFilter !== '' && item.kind !== this.kindFilter) { continue; }
      if (q !== '') {
        const hay = `${item.name} ${item.kind} ${item.module ?? ''} ${item.source}`.toLowerCase();
        if (!hay.includes(q)) { continue; }
      }
      next.push(item);
    }
    this.totalScripts = orderedNames.length;
    const changed = next.length !== this.visibleScripts.length ||
      next.some((item: MitmScriptViewItem, idx: number): boolean => item !== this.visibleScripts[idx]);
    if (changed) {
      this.visibleScripts = next;
    }
  }

  private syncStore(): void {
    const q = this.query.trim().toLowerCase();
    const next: MitmStoreEntry[] = [];
    for (const k of this.rawStoreKeys) {
      const val = this.rawStoreMap[k] ?? '';
      let entry = this.storePool.get(k);
      if (entry === undefined) {
        entry = new MitmStoreEntry(k, val);
        this.storePool.set(k, entry);
      } else if (entry.val !== val) {
        entry.val = val;
      }
      if (q === '' || entry.key.toLowerCase().includes(q) || entry.val.toLowerCase().includes(q)) {
        next.push(entry);
      }
    }
    this.totalStore = this.rawStoreKeys.length;
    this.firstStoreKey = next.length > 0 ? next[0].key : '';
    const changed = next.length !== this.visibleStore.length ||
      next.some((item: MitmStoreEntry, idx: number): boolean => item !== this.visibleStore[idx]);
    if (changed) {
      this.visibleStore = next;
    }
  }

  private syncAll(): void {
    this.syncScripts();
    this.syncStore();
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
      let nextStoreKeys: string[] = [];
      let nextStoreMap: Record<string, string> = {};
      if (online) {
        await Promise.all([
          fetchMitmScripts(filesDir).then((res: MitmScriptSummary[]): void => { nextScripts = res; }).catch((): void => {}),
          fetchMitmScriptStore(filesDir).then((res: MitmScriptStoreList): void => {
            nextStoreKeys = Object.keys(res.entries);
            nextStoreMap = res.entries;
          }).catch((): void => {})
        ]);
      }
      if (gen !== this.generation) { return; }
      this.settings = nextSettings;
      this.runtimeScripts = nextScripts;
      this.rawStoreKeys = nextStoreKeys;
      this.rawStoreMap = nextStoreMap;
      this.syncAll();
    } finally {
      if (gen === this.generation) {
        this.pageLoad.end(this.totalScripts > 0 || this.totalStore > 0,
          !this.reduceMotion && this.foreground);
      }
    }
  }

  private async toggleScriptItem(item: MitmScriptViewItem, nextOn: boolean): Promise<void> {
    const filesDir = this.context().filesDir;
    const prev = item.enabled;
    item.enabled = nextOn;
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
      item.enabled = prev;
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
      this.syncScripts();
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
      this.syncScripts();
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
      const cached = this.storePool.get(key);
      if (cached !== undefined) { cached.val = val; }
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
      onClose: (): void => {
        this.searchShown = false;
        this.query = '';
        this.syncAll();
      },
      onQuery: (q: string): void => {
        this.query = q;
        this.syncAll();
      }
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
                onTap: (): void => {
                  this.kindFilter = k;
                  this.syncScripts();
                }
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
    if (this.totalScripts === 0 && !this.pageLoad.holding) {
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
    if (this.conn.coreReady && this.totalStore === 0) {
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
          this.syncAll();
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
                kind: this.emptyKind(this.totalScripts > 0),
                motion: !this.reduceMotion && this.foreground,
                heading: this.totalScripts > 0 ? $r('app.string.diagnostics_no_matches') :
                  $r('app.string.mitm_scripts_empty_title'),
                hint: this.totalScripts > 0 ? $r('app.string.diagnostics_adjust_filters') :
                  $r('app.string.mitm_scripts_empty_hint'),
                actions: (): void => this.ScriptsEmptyActions()
              })
            } else {
              Scroll() {
                Column({ space: 10 }) {
                  ForEach(this.visibleScripts, (item: MitmScriptViewItem): void => {
                    MitmScriptCard({
                      item: item,
                      running: this.runningScript === item.name,
                      anyRunning: this.runningScript !== '',
                      expanded: this.expandedScripts.includes(item.name),
                      coreReady: this.conn.coreReady,
                      reduceMotion: this.reduceMotion,
                      onToggleExpand: (): void => this.toggleExpand(item.name),
                      onToggle: (val: boolean): void => { this.toggleScriptItem(item, val); },
                      onRunNow: (): void => { this.runNow(item); },
                      onCopyLogs: (text: string): void => { this.copyText(text); },
                      onEdit: (): void => {
                        this.editingScript = item.managedDef;
                        this.scriptIssue = '';
                        this.scriptEditorShown = true;
                      },
                      onDelete: (): void => { this.deleteManagedScript(item.name); }
                    })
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
                kind: this.emptyKind(this.totalStore > 0),
                motion: !this.reduceMotion && this.foreground,
                heading: this.totalStore > 0 ? $r('app.string.diagnostics_no_matches') :
                  $r('app.string.mitm_store_empty_title'),
                hint: !this.conn.coreReady ? $r('app.string.diagnostics_connect_hint') :
                  $r('app.string.mitm_store_empty_hint'),
                actions: (): void => this.StoreEmptyActions()
              })
            } else {
              Scroll() {
                Column() {
                  ForEach(this.visibleStore, (entry: MitmStoreEntry): void => {
                    MitmStoreRow({
                      entry: entry,
                      showDivider: entry.key !== this.firstStoreKey,
                      onTap: (): void => {
                        this.editingStore = entry;
                        this.storeIssue = '';
                        this.storeEditorShown = true;
                      }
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
