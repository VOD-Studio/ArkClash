import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { Connection, connection } from '../../client/Connection';
import { documentFileName, pickDocumentFile } from '../../client/DocumentPicker';
import {
  fetchMitmRewrites, MitmRuleSummary, patchMitmRewriteById, patchMitmRewriteByTag
} from '../../client/Mitm';
import {
  cloneMitmSettings, emptyMitmSettings, importMitmSandboxAsset, MitmManagedMapLocal, MitmManagedRewrite,
  MitmSettings, readImportedDocumentText, readMitmSettings, saveMitmSettings
} from '../../client/MitmSettings';
import { ObjectActionSheet, SheetActionItem, SheetObjectHeader } from '../../components/ActionSheet';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { DestinationTitle } from '../../components/DestinationTitle';
import {
  HEADER_MENU_FONT, HEADER_MENU_RADIUS, HEADER_MENU_WIDTH, HeaderMenuActionButton, HeaderMoreButton, MenuSwitch
} from '../../components/HeaderMenu';
import { HeaderSearch } from '../../components/HeaderSearch';
import { EmptyAction, EmptyKind, IllustratedEmpty } from '../../components/IllustratedEmpty';
import { KeyedListSource } from '../../components/KeyedListSource';
import { menuIcon } from '../../components/MenuIcon';
import { PageLoad } from '../../components/PageLoad';
import { ScrollControls } from '../../components/ScrollControls';
import { ScrollDestination } from '../../components/ScrollDestination';
import { ScrollSheet } from '../../components/ScrollSheet';
import {
  ChoiceChip, ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, sectionTransition, SHEET_CARD_RADIUS
} from '../../components/SheetParts';
import { CARD_RADIUS, HEADER_GAP, PAGE_GUTTER } from '../../components/Theme';
import { TieredMenu, TieredRow } from '../../components/TieredMenu';
import { adaptiveSheet } from '../../components/WindowInsets';
import { newId } from '../../shared/profiles/Store';
import { mitmErrorText, mitmRuleKindBadge, mitmRuleKindShort } from './MitmLabels';

const REWRITE_SEGMENTS: CapsuleSegOption[] = [
  { key: 'all', label: $r('app.string.records_only_all') },
  { key: 'rewrite', label: $r('app.string.mitm_seg_rewrite') },
  { key: 'mapLocal', label: $r('app.string.mitm_seg_map_local') }
];

const REWRITE_ACTIONS: string[] = [
  'reject-200', 'reject', 'reject-img', 'reject-dict', 'reject-array', '302', '307',
  'request-header', 'response-header', 'request-body', 'response-body'
];

const HEADER_OPS: string[] = ['set', 'add', 'del'];
const STATUS_PRESETS: number[] = [200, 204, 403, 404, 500];
const CONTENT_TYPES: string[] = ['application/json', 'text/plain', 'text/html', 'application/javascript'];

/** 按规则 id 复用的视图模型：开关、命中数与编辑结果变化时原地刷新行卡片。 */
@ObservedV2
class MitmRuleViewItem {
  readonly id: string;
  @Trace name: string = '';
  @Trace tag: string = '';
  @Trace kind: string = '';
  @Trace pattern: string = '';
  @Trace enabled: boolean = false;
  @Trace hits: number = 0;
  @Trace isMapLocal: boolean = false;
  @Trace isManaged: boolean = false;
  @Trace managedRewrite: MitmManagedRewrite | undefined = undefined;
  @Trace managedMapLocal: MitmManagedMapLocal | undefined = undefined;

  constructor(id: string) {
    this.id = id;
  }
}

/** 虚拟列表行模型：分组头与规则卡片共用，增删同组兄弟规则时圆角与批量开关原位同步。 */
@ObservedV2
class MitmRewriteFlatRow {
  readonly key: string;
  readonly isHeader: boolean;
  readonly tag: string;
  @Trace allEnabled: boolean = false;
  @Trace canBatchToggle: boolean = false;
  @Trace isFirst: boolean = false;
  @Trace isLast: boolean = false;
  @Trace rule: MitmRuleViewItem | undefined = undefined;

  constructor(key: string, isHeader: boolean, tag: string) {
    this.key = key;
    this.isHeader = isHeader;
    this.tag = tag;
  }
}

@ReusableV2
@ComponentV2
struct MitmRewriteGroupHeader {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require row: MitmRewriteFlatRow;
  @Param coreReady: boolean = false;
  @Event onToggleAll: () => void = (): void => {};

  build() {
    Row() {
      Text(this.row.tag)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
        .layoutWeight(1)
      if (this.row.canBatchToggle && this.coreReady) {
        Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          Text(this.row.allEnabled ?
            $r('app.string.mitm_tag_disable_all') : $r('app.string.mitm_tag_enable_all'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .fontWeight(600)
            .fontColor(this.appStyle.palette.brand)
        }
        .height(26)
        .padding({ left: 8, right: 8 })
        .onClick((): void => this.onToggleAll())
      }
    }
    .width('100%')
    .padding({ left: 4, right: 4, bottom: 8 })
  }
}

@ReusableV2
@ComponentV2
struct MitmRewriteRowCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require row: MitmRewriteFlatRow;
  @Param @Require rule: MitmRuleViewItem;
  @Event onToggle: (val: boolean) => void = (_val: boolean): void => {};
  @Event onTap: () => void = (): void => {};
  @Event onLongPress: () => void = (): void => {};

  private cardRadius(): BorderRadiuses {
    return {
      topLeft: this.row.isFirst ? CARD_RADIUS : 0,
      topRight: this.row.isFirst ? CARD_RADIUS : 0,
      bottomLeft: this.row.isLast ? CARD_RADIUS : 0,
      bottomRight: this.row.isLast ? CARD_RADIUS : 0
    };
  }

  build() {
    Column() {
      if (!this.row.isFirst) {
        Divider().color(this.appStyle.palette.divider).margin({ left: 14, right: 14 })
      }
      Row({ space: 12 }) {
        Text(mitmRuleKindShort(this.rule.kind))
          .fontFamily('monospace')
          .fontSize(10.5)
          .fontWeight(700)
          .fontColor(mitmRuleKindBadge(this.rule.kind, this.appStyle.palette).ink)
          .padding({ left: 6, right: 6, top: 3, bottom: 3 })
          .borderRadius(7)
          .backgroundColor(mitmRuleKindBadge(this.rule.kind, this.appStyle.palette).tint)
          .flexShrink(0)

        Column({ space: 3 }) {
          Row({ space: 6 }) {
            Text(this.rule.name)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(15.5)
              .lineHeight(21)
              .fontWeight(600)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
            if (this.rule.hits > 0) {
              Text(`${this.rule.hits}`)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(11)
                .fontWeight(700)
                .fontFeature('"tnum" on')
                .fontColor(this.appStyle.palette.brand)
                .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
                .borderRadius(8)
                .backgroundColor(this.appStyle.palette.brandSoft)
                .flexShrink(0)
            }
          }
          .width('100%')

          Text(this.rule.pattern)
            .fontFamily('monospace')
            .fontSize(12)
            .lineHeight(16)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Toggle({ type: ToggleType.Switch, isOn: this.rule.enabled })
          .selectedColor(this.appStyle.palette.brand)
          .onChange((val: boolean): void => {
            if (val !== this.rule.enabled) {
              this.onToggle(val);
            }
          })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .borderRadius(this.cardRadius())
    .clip(true)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .margin({ bottom: this.row.isLast ? 16 : 0 })
    .onClick((): void => this.onTap())
    .gesture(LongPressGesture({ repeat: false }).onAction((): void => this.onLongPress()))
  }
}

@ComponentV2
struct MitmRuleEditorSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param mode: 'rewrite' | 'mapLocal' = 'rewrite';
  @Param existingRewrite: MitmManagedRewrite | undefined = undefined;
  @Param existingMapLocal: MitmManagedMapLocal | undefined = undefined;
  @Param saving: boolean = false;
  @Param issue: ResourceStr = '';
  @Param reduceMotion: boolean = true;
  @Event onSaveRewrite: (rule: MitmManagedRewrite) => void = (_rule: MitmManagedRewrite): void => {};
  @Event onSaveMapLocal: (rule: MitmManagedMapLocal) => void = (_rule: MitmManagedMapLocal): void => {};
  @Event onClose: () => void = (): void => {};

  @Local private entered: boolean = false;
  @Local private nameText: string = '';
  @Local private tagText: string = '';
  @Local private urlMatch: string = '^https://';
  @Local private action: string = 'reject-200';
  @Local private targetUrl: string = '';
  @Local private headerName: string = '';
  @Local private headerOp: string = 'set';
  @Local private headerVal: string = '';
  @Local private bodyPattern: string = '';
  @Local private bodyReplacement: string = '';

  @Local private mlStatus: number = 200;
  @Local private mlContentType: string = 'application/json';
  @Local private mlSource: 'body' | 'file' = 'body';
  @Local private mlBody: string = '{"ok":true}';
  @Local private mlPath: string = '';
  private readonly scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.entered = this.reduceMotion;
    if (this.mode === 'rewrite' && this.existingRewrite !== undefined) {
      const r = this.existingRewrite;
      this.nameText = r.name;
      this.tagText = r.tag;
      this.urlMatch = r.urlMatch;
      this.action = r.action;
      this.targetUrl = r.target ?? '';
      this.headerName = r.header ?? '';
      this.headerOp = r.op ?? 'set';
      this.headerVal = r.value ?? '';
      this.bodyPattern = r.pattern ?? r.regex ?? r.find ?? '';
      this.bodyReplacement = r.replacement ?? '';
    } else if (this.mode === 'mapLocal' && this.existingMapLocal !== undefined) {
      const m = this.existingMapLocal;
      this.nameText = m.name;
      this.tagText = m.tag;
      this.urlMatch = m.urlMatch;
      this.mlStatus = m.status;
      this.mlContentType = m.contentType ?? 'application/json';
      if (m.path !== undefined && m.path !== '') {
        this.mlSource = 'file';
        this.mlPath = m.path;
      } else {
        this.mlSource = 'body';
        this.mlBody = m.body ?? '';
      }
    }
  }

  private needsTarget(): boolean {
    return this.action === '301' || this.action === '302' || this.action === '307' ||
      this.action === '308' || this.action === 'header';
  }

  private needsHeader(): boolean {
    return this.action === 'request-header' || this.action === 'response-header';
  }

  private needsBodyReplace(): boolean {
    return this.action === 'request-body' || this.action === 'response-body';
  }

  private canSubmit(): boolean {
    if (this.urlMatch.trim() === '') { return false; }
    if (this.mode === 'rewrite') {
      if (this.needsTarget() && this.targetUrl.trim() === '') { return false; }
      if (this.needsHeader() && this.headerName.trim() === '') { return false; }
      if (this.needsBodyReplace() && this.bodyPattern.trim() === '') { return false; }
      return true;
    }
    return this.mlSource === 'file' ? this.mlPath.trim() !== '' : true;
  }

  private async pickLocalFile(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const uri = await pickDocumentFile(context);
      if (uri === undefined) { return; }
      const fileName = documentFileName(uri);
      const text = await readImportedDocumentText(uri);
      this.mlPath = await importMitmSandboxAsset(context.filesDir, 'map-local', fileName, text);
      if (this.nameText.trim() === '') {
        this.nameText = fileName;
      }
    } catch (_error) {}
  }

  private submit(): void {
    if (!this.canSubmit()) { return; }
    if (this.mode === 'rewrite') {
      const rule: MitmManagedRewrite = {
        id: this.existingRewrite?.id ?? newId('rw.'),
        name: this.nameText.trim() || this.action,
        tag: this.tagText.trim(),
        enabled: this.existingRewrite?.enabled ?? true,
        urlMatch: this.urlMatch.trim(),
        method: this.existingRewrite?.method ?? [],
        status: this.existingRewrite?.status ?? [],
        contentType: this.existingRewrite?.contentType ?? [],
        action: this.action
      };
      if (this.needsTarget()) { rule.target = this.targetUrl.trim(); }
      if (this.needsHeader()) {
        rule.header = this.headerName.trim();
        rule.op = this.headerOp;
        if (this.headerOp !== 'del') { rule.value = this.headerVal; }
      }
      if (this.needsBodyReplace()) {
        rule.regex = this.bodyPattern;
        rule.replacement = this.bodyReplacement;
      }
      this.onSaveRewrite(rule);
    } else {
      const rule: MitmManagedMapLocal = {
        id: this.existingMapLocal?.id ?? newId('ml.'),
        name: this.nameText.trim() || 'Map Local',
        tag: this.tagText.trim(),
        enabled: this.existingMapLocal?.enabled ?? true,
        urlMatch: this.urlMatch.trim(),
        method: this.existingMapLocal?.method ?? [],
        status: this.mlStatus,
        contentType: this.mlContentType.trim() || 'text/plain',
        headers: this.existingMapLocal?.headers ?? {}
      };
      if (this.mlSource === 'file') {
        rule.path = this.mlPath.trim();
      } else {
        rule.body = this.mlBody;
      }
      this.onSaveMapLocal(rule);
    }
  }

  build() {
    ScrollSheet({
      heading: this.mode === 'rewrite' ?
        (this.existingRewrite !== undefined ? $r('app.string.mitm_rw_edit_title') : $r('app.string.mitm_rw_add_title')) :
        (this.existingMapLocal !== undefined ? $r('app.string.mitm_ml_edit_title') : $r('app.string.mitm_ml_add_title')),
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
            TextInput({ text: this.nameText, placeholder: $r('app.string.mitm_rw_name_placeholder') })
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

            Text($r('app.string.mitm_field_url_regex'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor($r('sys.color.font_secondary'))
            TextInput({ text: this.urlMatch, placeholder: '^https://example\\.com/api/' })
              .fontFamily('monospace')
              .fontSize(13.5)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .caretColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .height(44)
              .padding({ left: 12, right: 12 })
              .onChange((v: string): void => { this.urlMatch = v; })

            Text($r('app.string.mitm_field_tag'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor($r('sys.color.font_secondary'))
            TextInput({ text: this.tagText, placeholder: 'adblock / debug' })
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .caretColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .height(42)
              .padding({ left: 12, right: 12 })
              .onChange((v: string): void => { this.tagText = v; })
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

          if (this.mode === 'rewrite') {
            Column({ space: 12 }) {
              Text($r('app.string.mitm_rw_action_label'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('sys.color.font_secondary'))
              List({ space: 8, initialIndex: Math.max(0, REWRITE_ACTIONS.indexOf(this.action) - 1) }) {
                ForEach(REWRITE_ACTIONS, (act: string): void => {
                  ListItem() {
                    ChoiceChip({
                      label: act,
                      selected: this.action === act,
                      tone: act.startsWith('reject') ? 'error' : 'brand',
                      motion: !this.reduceMotion,
                      onTap: (): void => { this.action = act; }
                    })
                  }
                }, (act: string): string => act)
              }
              .listDirection(Axis.Horizontal)
              .height(36)
              .scrollBar(BarState.Off)
              .width('100%')

              if (this.needsTarget()) {
                TextInput({ text: this.targetUrl, placeholder: 'https://target.example.com/$1' })
                  .fontFamily('monospace')
                  .fontSize(13.5)
                  .fontColor($r('sys.color.font_primary'))
                  .placeholderColor($r('sys.color.font_tertiary'))
                  .backgroundColor(this.appStyle.palette.surfaceBlock)
                  .borderRadius(12)
                  .height(44)
                  .padding({ left: 12, right: 12 })
                  .transition(sectionTransition(!this.reduceMotion))
                  .onChange((v: string): void => { this.targetUrl = v; })
              }

              if (this.needsHeader()) {
                Column({ space: 8 }) {
                  Row({ space: 8 }) {
                    ForEach(HEADER_OPS, (op: string): void => {
                      ChoiceChip({
                        label: op.toUpperCase(),
                        selected: this.headerOp === op,
                        tone: op === 'del' ? 'error' : 'brand',
                        motion: !this.reduceMotion,
                        onTap: (): void => { this.headerOp = op; }
                      })
                    }, (op: string): string => op)
                  }
                  TextInput({ text: this.headerName, placeholder: 'X-Custom-Header' })
                    .fontFamily('monospace')
                    .fontSize(13.5)
                    .fontColor($r('sys.color.font_primary'))
                    .placeholderColor($r('sys.color.font_tertiary'))
                    .backgroundColor(this.appStyle.palette.surfaceBlock)
                    .borderRadius(12)
                    .height(42)
                    .padding({ left: 12, right: 12 })
                    .onChange((v: string): void => { this.headerName = v; })
                  if (this.headerOp !== 'del') {
                    TextInput({ text: this.headerVal, placeholder: 'Header value' })
                      .fontFamily('monospace')
                      .fontSize(13.5)
                      .fontColor($r('sys.color.font_primary'))
                      .placeholderColor($r('sys.color.font_tertiary'))
                      .backgroundColor(this.appStyle.palette.surfaceBlock)
                      .borderRadius(12)
                      .height(42)
                      .padding({ left: 12, right: 12 })
                      .onChange((v: string): void => { this.headerVal = v; })
                  }
                }
                .width('100%')
                .transition(sectionTransition(!this.reduceMotion))
              }

              if (this.needsBodyReplace()) {
                Column({ space: 8 }) {
                  TextInput({ text: this.bodyPattern, placeholder: '"vip":false' })
                    .fontFamily('monospace')
                    .fontSize(13.5)
                    .fontColor($r('sys.color.font_primary'))
                    .placeholderColor($r('sys.color.font_tertiary'))
                    .backgroundColor(this.appStyle.palette.surfaceBlock)
                    .borderRadius(12)
                    .height(42)
                    .padding({ left: 12, right: 12 })
                    .onChange((v: string): void => { this.bodyPattern = v; })
                  TextInput({ text: this.bodyReplacement, placeholder: '"vip":true' })
                    .fontFamily('monospace')
                    .fontSize(13.5)
                    .fontColor($r('sys.color.font_primary'))
                    .placeholderColor($r('sys.color.font_tertiary'))
                    .backgroundColor(this.appStyle.palette.surfaceBlock)
                    .borderRadius(12)
                    .height(42)
                    .padding({ left: 12, right: 12 })
                    .onChange((v: string): void => { this.bodyReplacement = v; })
                }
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
            .animation(enterMotion(!this.reduceMotion, 1))
          } else {
            Column({ space: 12 }) {
              Text($r('app.string.mitm_metric_status'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('sys.color.font_secondary'))
              List({ space: 8, initialIndex: Math.max(0, STATUS_PRESETS.indexOf(this.mlStatus) - 1) }) {
                ForEach(STATUS_PRESETS, (st: number): void => {
                  ListItem() {
                    ChoiceChip({
                      label: `${st}`,
                      selected: this.mlStatus === st,
                      tone: st < 300 ? 'success' : 'error',
                      motion: !this.reduceMotion,
                      onTap: (): void => { this.mlStatus = st; }
                    })
                  }
                }, (st: number): string => `st-${st}`)
              }
              .listDirection(Axis.Horizontal)
              .height(36)
              .scrollBar(BarState.Off)
              .width('100%')

              List({ space: 8, initialIndex: Math.max(0, CONTENT_TYPES.indexOf(this.mlContentType) - 1) }) {
                ForEach(CONTENT_TYPES, (ct: string): void => {
                  ListItem() {
                    ChoiceChip({
                      label: ct,
                      selected: this.mlContentType === ct,
                      tone: 'brand',
                      motion: !this.reduceMotion,
                      onTap: (): void => { this.mlContentType = ct; }
                    })
                  }
                }, (ct: string): string => ct)
              }
              .listDirection(Axis.Horizontal)
              .height(36)
              .scrollBar(BarState.Off)
              .width('100%')

              Row({ space: 8 }) {
                ChoiceChip({
                  label: $r('app.string.mitm_ml_source_inline'),
                  selected: this.mlSource === 'body',
                  tone: 'brand',
                  mono: false,
                  motion: !this.reduceMotion,
                  onTap: (): void => { this.mlSource = 'body'; }
                })
                ChoiceChip({
                  label: $r('app.string.mitm_ml_source_file'),
                  selected: this.mlSource === 'file',
                  tone: 'brand',
                  mono: false,
                  motion: !this.reduceMotion,
                  onTap: (): void => { this.mlSource = 'file'; }
                })
              }

              if (this.mlSource === 'body') {
                TextArea({ text: this.mlBody, placeholder: '{"ok":true}' })
                  .fontFamily('monospace')
                  .fontSize(13)
                  .fontColor($r('sys.color.font_primary'))
                  .placeholderColor($r('sys.color.font_tertiary'))
                  .backgroundColor(this.appStyle.palette.surfaceBlock)
                  .borderRadius(12)
                  .padding(12)
                  .constraintSize({ minHeight: 108 })
                  .onChange((v: string): void => { this.mlBody = v; })
              } else {
                Row({ space: 8 }) {
                  Text(this.mlPath !== '' ? this.mlPath : $r('app.string.mitm_ml_pick_file_hint'))
                    .fontFamily(this.mlPath !== '' ? 'monospace' : this.appStyle.fontFamily)
                    .fontSize(12.5)
                    .fontColor($r('sys.color.font_secondary'))
                    .maxLines(2)
                    .layoutWeight(1)
                  Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                    Text($r('app.string.mitm_ml_pick_file'))
                      .fontFamily(this.appStyle.fontFamily)
                      .fontSize(13)
                      .fontWeight(600)
                      .fontColor(this.appStyle.palette.brand)
                  }
                  .height(34)
                  .padding({ left: 12, right: 12 })
                  .backgroundColor(this.appStyle.palette.brandSoft)
                  .onClick((): void => { this.pickLocalFile(); })
                }
                .width('100%')
                .padding(12)
                .borderRadius(12)
                .backgroundColor(this.appStyle.palette.surfaceBlock)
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
            .animation(enterMotion(!this.reduceMotion, 1))
          }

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

/** 重写与本地映射页：按标签分组，支持单条与整组实时热开关、命中统计及托管规则增删改。 */
@ComponentV2
export struct MitmRewritesPage {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = true;

  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private settings: MitmSettings = emptyMitmSettings();
  @Local private runtimeRules: MitmRuleSummary[] = [];
  @Local private totalCount: number = 0;
  @Local private visibleCount: number = 0;
  @Local private pageLoad: PageLoad = new PageLoad();
  @Local private searchShown: boolean = false;
  @Local private query: string = '';
  @Local private segmentIndex: number = 0;
  @Local private onlyHits: boolean = false;
  @Local private onlyEnabled: boolean = false;
  @Local private saving: boolean = false;
  @Local private editorShown: boolean = false;
  @Local private editorMode: 'rewrite' | 'mapLocal' = 'rewrite';
  @Local private editingRewrite: MitmManagedRewrite | undefined = undefined;
  @Local private editingMapLocal: MitmManagedMapLocal | undefined = undefined;
  @Local private editorIssue: ResourceStr = '';
  @Local private actionRule: MitmRuleViewItem | undefined = undefined;
  @Local private actionShown: boolean = false;
  // 按规则 id / 行 key 持久复用 @ObservedV2 实例，配合 KeyedListSource 做虚拟滚动与原地刷新。
  private readonly rulePool: Map<string, MitmRuleViewItem> = new Map<string, MitmRuleViewItem>();
  private readonly rowPool: Map<string, MitmRewriteFlatRow> = new Map<string, MitmRewriteFlatRow>();
  private readonly rows: KeyedListSource<MitmRewriteFlatRow> = new KeyedListSource<MitmRewriteFlatRow>();
  private readonly moreMenu: MenuSwitch = new MenuSwitch();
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

  private obtainRule(id: string): MitmRuleViewItem {
    let entry = this.rulePool.get(id);
    if (entry === undefined) {
      entry = new MitmRuleViewItem(id);
      this.rulePool.set(id, entry);
    }
    return entry;
  }

  private obtainRow(key: string, isHeader: boolean, tag: string): MitmRewriteFlatRow {
    let entry = this.rowPool.get(key);
    if (entry === undefined) {
      entry = new MitmRewriteFlatRow(key, isHeader, tag);
      this.rowPool.set(key, entry);
    }
    return entry;
  }

  private syncRows(): void {
    const orderedIds: string[] = [];
    const seen = new Set<string>();
    const rwMap = new Map<string, MitmManagedRewrite>();
    const mlMap = new Map<string, MitmManagedMapLocal>();
    for (const rw of this.settings.rewrites) { rwMap.set(rw.id, rw); }
    for (const ml of this.settings.mapLocals) { mlMap.set(ml.id, ml); }

    for (const r of this.runtimeRules) {
      seen.add(r.id);
      orderedIds.push(r.id);
      const entry = this.obtainRule(r.id);
      const rw = rwMap.get(r.id);
      const ml = mlMap.get(r.id);
      const name = r.name || r.id;
      const isMap = r.kind.toLowerCase().includes('map');
      const isManaged = rw !== undefined || ml !== undefined;
      if (entry.name !== name) { entry.name = name; }
      if (entry.tag !== r.tag) { entry.tag = r.tag; }
      if (entry.kind !== r.kind) { entry.kind = r.kind; }
      if (entry.pattern !== r.pattern) { entry.pattern = r.pattern; }
      if (entry.enabled !== r.enabled) { entry.enabled = r.enabled; }
      if (entry.hits !== r.hits) { entry.hits = r.hits; }
      if (entry.isMapLocal !== isMap) { entry.isMapLocal = isMap; }
      if (entry.isManaged !== isManaged) { entry.isManaged = isManaged; }
      entry.managedRewrite = rw;
      entry.managedMapLocal = ml;
    }
    for (const rw of this.settings.rewrites) {
      if (seen.has(rw.id)) { continue; }
      seen.add(rw.id);
      orderedIds.push(rw.id);
      const entry = this.obtainRule(rw.id);
      const name = rw.name || rw.id;
      if (entry.name !== name) { entry.name = name; }
      if (entry.tag !== rw.tag) { entry.tag = rw.tag; }
      if (entry.kind !== rw.action) { entry.kind = rw.action; }
      if (entry.pattern !== rw.urlMatch) { entry.pattern = rw.urlMatch; }
      if (entry.enabled !== rw.enabled) { entry.enabled = rw.enabled; }
      if (entry.hits !== 0) { entry.hits = 0; }
      if (entry.isMapLocal) { entry.isMapLocal = false; }
      if (!entry.isManaged) { entry.isManaged = true; }
      entry.managedRewrite = rw;
      entry.managedMapLocal = undefined;
    }
    for (const ml of this.settings.mapLocals) {
      if (seen.has(ml.id)) { continue; }
      seen.add(ml.id);
      orderedIds.push(ml.id);
      const entry = this.obtainRule(ml.id);
      const name = ml.name || ml.id;
      if (entry.name !== name) { entry.name = name; }
      if (entry.tag !== ml.tag) { entry.tag = ml.tag; }
      if (entry.kind !== 'map-local') { entry.kind = 'map-local'; }
      if (entry.pattern !== ml.urlMatch) { entry.pattern = ml.urlMatch; }
      if (entry.enabled !== ml.enabled) { entry.enabled = ml.enabled; }
      if (entry.hits !== 0) { entry.hits = 0; }
      if (!entry.isMapLocal) { entry.isMapLocal = true; }
      if (!entry.isManaged) { entry.isManaged = true; }
      entry.managedRewrite = undefined;
      entry.managedMapLocal = ml;
    }

    const q = this.query.trim().toLowerCase();
    const groups = new Map<string, MitmRuleViewItem[]>();
    for (const id of orderedIds) {
      const item = this.rulePool.get(id);
      if (item === undefined) { continue; }
      if (this.segmentIndex === 1 && item.isMapLocal) { continue; }
      if (this.segmentIndex === 2 && !item.isMapLocal) { continue; }
      if (this.onlyHits && item.hits === 0) { continue; }
      if (this.onlyEnabled && !item.enabled) { continue; }
      if (q !== '') {
        const hay = `${item.name} ${item.tag} ${item.kind} ${item.pattern}`.toLowerCase();
        if (!hay.includes(q)) { continue; }
      }
      const tagKey = item.tag || '';
      const arr = groups.get(tagKey) ?? [];
      arr.push(item);
      groups.set(tagKey, arr);
    }

    const flat: MitmRewriteFlatRow[] = [];
    groups.forEach((rules: MitmRuleViewItem[], tag: string): void => {
      if (tag !== '') {
        const hdr = this.obtainRow(`hdr:${tag}`, true, tag);
        const allEnabled = rules.every((r: MitmRuleViewItem): boolean => r.enabled);
        const canBatch = rules.length >= 2;
        if (hdr.allEnabled !== allEnabled) { hdr.allEnabled = allEnabled; }
        if (hdr.canBatchToggle !== canBatch) { hdr.canBatchToggle = canBatch; }
        flat.push(hdr);
      }
      const total = rules.length;
      for (let i = 0; i < total; i++) {
        const rule = rules[i];
        const row = this.obtainRow(`rule:${tag}:${rule.id}`, false, tag);
        const first = i === 0;
        const last = i === total - 1;
        if (row.isFirst !== first) { row.isFirst = first; }
        if (row.isLast !== last) { row.isLast = last; }
        if (row.rule !== rule) { row.rule = rule; }
        flat.push(row);
      }
    });

    this.totalCount = orderedIds.length;
    this.rows.replace(flat);
    this.visibleCount = flat.length;
  }

  private syncTagHeaderState(tag: string): void {
    if (tag === '') { return; }
    const hdr = this.rowPool.get(`hdr:${tag}`);
    if (hdr === undefined) { return; }
    const matching = this.rows.values()
      .filter((row: MitmRewriteFlatRow): boolean => !row.isHeader && row.tag === tag && row.rule !== undefined);
    const allEnabled = matching.length > 0 &&
      matching.every((row: MitmRewriteFlatRow): boolean => row.rule?.enabled === true);
    if (hdr.allEnabled !== allEnabled) { hdr.allEnabled = allEnabled; }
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
      const nextRules = online ? await fetchMitmRewrites(filesDir).catch((): MitmRuleSummary[] => []) : [];
      if (gen !== this.generation) { return; }
      this.settings = nextSettings;
      this.runtimeRules = nextRules;
      this.syncRows();
    } finally {
      if (gen === this.generation) {
        this.pageLoad.end(this.totalCount > 0, !this.reduceMotion && this.foreground);
      }
    }
  }

  private async toggleRule(item: MitmRuleViewItem, nextOn: boolean): Promise<void> {
    const filesDir = this.context().filesDir;
    const prev = item.enabled;
    item.enabled = nextOn;
    this.syncTagHeaderState(item.tag);
    try {
      if (this.conn.coreReady && this.runtimeRules.some((r: MitmRuleSummary): boolean => r.id === item.id)) {
        await patchMitmRewriteById(filesDir, item.id, nextOn);
      }
      if (item.isManaged) {
        const draft = cloneMitmSettings(this.settings);
        if (item.isMapLocal) {
          const f = draft.mapLocals.find((r: MitmManagedMapLocal): boolean => r.id === item.id);
          if (f !== undefined) { f.enabled = nextOn; }
        } else {
          const f = draft.rewrites.find((r: MitmManagedRewrite): boolean => r.id === item.id);
          if (f !== undefined) { f.enabled = nextOn; }
        }
        this.settings = await saveMitmSettings(this.context(), this.settings.revision, draft);
      }
      await this.refresh();
    } catch (error) {
      item.enabled = prev;
      this.syncTagHeaderState(item.tag);
      this.toast(mitmErrorText((error as Error).message));
    }
  }

  private async toggleTagGroup(tag: string): Promise<void> {
    if (tag === '' || !this.conn.coreReady) { return; }
    const matching = this.rows.values()
      .filter((row: MitmRewriteFlatRow): boolean => !row.isHeader && row.tag === tag && row.rule !== undefined);
    if (matching.length === 0) { return; }
    const allOn = matching.every((row: MitmRewriteFlatRow): boolean => row.rule?.enabled === true);
    const nextOn = !allOn;
    const managedIds = new Set<string>();
    for (const row of matching) {
      if (row.rule !== undefined && row.rule.isManaged) {
        managedIds.add(row.rule.id);
      }
    }
    try {
      await patchMitmRewriteByTag(this.context().filesDir, tag, nextOn);
      if (managedIds.size > 0) {
        const draft = cloneMitmSettings(this.settings);
        for (const rw of draft.rewrites) {
          if (managedIds.has(rw.id)) { rw.enabled = nextOn; }
        }
        for (const ml of draft.mapLocals) {
          if (managedIds.has(ml.id)) { ml.enabled = nextOn; }
        }
        this.settings = await saveMitmSettings(this.context(), this.settings.revision, draft);
      }
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    }
  }

  private async saveRewrite(rule: MitmManagedRewrite): Promise<void> {
    if (this.saving) { return; }
    this.saving = true;
    this.editorIssue = '';
    try {
      const draft = cloneMitmSettings(this.settings);
      draft.enabled = true;
      const idx = draft.rewrites.findIndex((r: MitmManagedRewrite): boolean => r.id === rule.id);
      if (idx >= 0) { draft.rewrites[idx] = rule; } else { draft.rewrites.push(rule); }
      this.settings = await saveMitmSettings(this.context(), this.settings.revision, draft);
      this.syncRows();
      this.editorShown = false;
      this.toast($r('app.string.mitm_saved'));
      await this.refresh();
    } catch (error) {
      this.editorIssue = mitmErrorText((error as Error).message);
    } finally {
      this.saving = false;
    }
  }

  private async saveMapLocal(rule: MitmManagedMapLocal): Promise<void> {
    if (this.saving) { return; }
    this.saving = true;
    this.editorIssue = '';
    try {
      const draft = cloneMitmSettings(this.settings);
      draft.enabled = true;
      const idx = draft.mapLocals.findIndex((r: MitmManagedMapLocal): boolean => r.id === rule.id);
      if (idx >= 0) { draft.mapLocals[idx] = rule; } else { draft.mapLocals.push(rule); }
      this.settings = await saveMitmSettings(this.context(), this.settings.revision, draft);
      this.syncRows();
      this.editorShown = false;
      this.toast($r('app.string.mitm_saved'));
      await this.refresh();
    } catch (error) {
      this.editorIssue = mitmErrorText((error as Error).message);
    } finally {
      this.saving = false;
    }
  }

  private async deleteManagedRule(item: MitmRuleViewItem): Promise<void> {
    if (this.saving || !item.isManaged) { return; }
    this.saving = true;
    try {
      const draft = cloneMitmSettings(this.settings);
      if (item.isMapLocal) {
        draft.mapLocals = draft.mapLocals.filter((r: MitmManagedMapLocal): boolean => r.id !== item.id);
      } else {
        draft.rewrites = draft.rewrites.filter((r: MitmManagedRewrite): boolean => r.id !== item.id);
      }
      this.settings = await saveMitmSettings(this.context(), this.settings.revision, draft);
      this.syncRows();
      this.toast($r('app.string.mitm_deleted'));
      await this.refresh();
    } catch (error) {
      this.toast(mitmErrorText((error as Error).message));
    } finally {
      this.saving = false;
    }
  }

  private async copyText(text: string): Promise<void> {
    if (text === '') { return; }
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      this.toast($r('app.string.diagnostics_copied'));
    } catch (_error) {}
  }

  private moreRows(): TieredRow[] {
    return [
      { key: 'onlyHits', label: $r('app.string.mitm_filter_only_hits'), icon: $r('sys.symbol.bolt'), checked: this.onlyHits },
      { key: 'onlyEnabled', label: $r('app.string.mitm_filter_only_enabled'), icon: $r('sys.symbol.checkmark_circle'),
        checked: this.onlyEnabled }
    ];
  }

  @Builder
  AddMenu() {
    Menu() {
      MenuItem({
        content: $r('app.string.mitm_rw_add_title'),
        startIcon: menuIcon($r('sys.symbol.wand_and_stars'))
      })
        .onClick((): void => {
          this.editorMode = 'rewrite';
          this.editingRewrite = undefined;
          this.editingMapLocal = undefined;
          this.editorIssue = '';
          this.editorShown = true;
        })
      MenuItem({
        content: $r('app.string.mitm_ml_add_title'),
        startIcon: menuIcon($r('sys.symbol.doc_plaintext'))
      })
        .onClick((): void => {
          this.editorMode = 'mapLocal';
          this.editingRewrite = undefined;
          this.editingMapLocal = undefined;
          this.editorIssue = '';
          this.editorShown = true;
        })
    }
    .font(HEADER_MENU_FONT)
    .width(HEADER_MENU_WIDTH)
    .radius(HEADER_MENU_RADIUS)
  }

  @Builder
  MoreMenuBuilder() {
    TieredMenu({
      rows: this.moreRows(),
      motionEnabled: !this.reduceMotion,
      onRow: (key: string): void => {
        if (key === 'onlyHits') { this.onlyHits = !this.onlyHits; }
        else if (key === 'onlyEnabled') { this.onlyEnabled = !this.onlyEnabled; }
        this.syncRows();
      },
      onClose: (): void => this.moreMenu.close()
    })
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.mitm_rewrites_title') })
  }

  @Builder
  SearchHeading() {
    HeaderSearch({
      title: (): void => this.HeaderTitle(),
      open: this.searchShown || this.query !== '',
      query: this.query,
      placeholder: $r('app.string.mitm_rewrites_search'),
      searchLabel: $r('app.string.mitm_rewrites_search'),
      clearLabel: $r('app.string.header_search_clear'),
      closeLabel: $r('app.string.header_search_close'),
      leadingGap: HEADER_GAP,
      trailingGap: HEADER_GAP,
      motionEnabled: !this.reduceMotion,
      onOpen: (): void => { this.searchShown = true; },
      onClose: (): void => {
        this.searchShown = false;
        this.query = '';
        this.syncRows();
      },
      onQuery: (q: string): void => {
        this.query = q;
        this.syncRows();
      }
    })
  }

  @Builder
  HeaderActions() {
    Row({ space: HEADER_GAP }) {
      HeaderMenuActionButton({
        icon: $r('sys.symbol.plus'),
        label: $r('app.string.mitm_rw_add_title'),
        menu: (): void => this.AddMenu(),
        motionEnabled: !this.reduceMotion
      })
      HeaderMoreButton({
        menu: (): void => this.MoreMenuBuilder(),
        label: $r('app.string.diagnostics_more'),
        motionEnabled: !this.reduceMotion,
        menuSwitch: this.moreMenu,
        bareMenu: true
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: PAGE_GUTTER })
  }

  @Builder
  FilterControls() {
    Column() {
      CapsuleSeg({
        options: REWRITE_SEGMENTS,
        selectedIndex: this.segmentIndex,
        reduceMotion: this.reduceMotion,
        onSelect: (idx: number): void => {
          this.segmentIndex = idx;
          this.syncRows();
        }
      })
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 4, bottom: 8 })
  }

  @Builder
  EditorSheetBuilder() {
    MitmRuleEditorSheet({
      mode: this.editorMode,
      existingRewrite: this.editingRewrite,
      existingMapLocal: this.editingMapLocal,
      saving: this.saving,
      issue: this.editorIssue,
      reduceMotion: this.reduceMotion,
      onSaveRewrite: (r: MitmManagedRewrite): void => { this.saveRewrite(r); },
      onSaveMapLocal: (r: MitmManagedMapLocal): void => { this.saveMapLocal(r); },
      onClose: (): void => { this.editorShown = false; }
    })
  }

  @Builder
  ActionSheetBuilder() {
    if (this.actionRule !== undefined) {
      ObjectActionSheet({
        header: {
          badgeText: mitmRuleKindShort(this.actionRule.kind),
          badgeTint: 'brand',
          title: this.actionRule.name,
          subtitle: this.actionRule.pattern
        } as SheetObjectHeader,
        actions: this.ruleActions(this.actionRule),
        dangerActions: this.actionRule.isManaged ?
          [{ key: 'delete', label: $r('app.string.action_delete'), icon: $r('sys.symbol.trash'), danger: true }] : [],
        onAction: (key: string): void => {
          const target = this.actionRule;
          this.actionShown = false;
          if (target === undefined) { return; }
          if (key === 'copy') {
            this.copyText(target.pattern);
          } else if (key === 'edit' && target.isManaged) {
            this.editorMode = target.isMapLocal ? 'mapLocal' : 'rewrite';
            this.editingRewrite = target.managedRewrite;
            this.editingMapLocal = target.managedMapLocal;
            this.editorIssue = '';
            this.editorShown = true;
          } else if (key === 'delete') {
            this.deleteManagedRule(target);
          }
        }
      })
    }
  }

  private ruleActions(rule: MitmRuleViewItem): SheetActionItem[] {
    const list: SheetActionItem[] = [
      { key: 'copy', label: $r('app.string.mitm_action_copy_pattern'), icon: $r('sys.symbol.rectangle_on_rectangle') }
    ];
    if (rule.isManaged) {
      list.push({ key: 'edit', label: $r('app.string.action_edit'), icon: $r('sys.symbol.square_and_pencil') });
    }
    return list;
  }

  @Builder
  EmptyActions() {
    if (this.totalCount === 0 && !this.pageLoad.holding) {
      EmptyAction({
        icon: $r('sys.symbol.plus'),
        label: $r('app.string.mitm_rw_add_title'),
        primary: true,
        motion: !this.reduceMotion,
        onPress: (): void => {
          this.editorMode = 'rewrite';
          this.editingRewrite = undefined;
          this.editorIssue = '';
          this.editorShown = true;
        }
      })
      EmptyAction({
        icon: $r('sys.symbol.doc_plaintext'),
        label: $r('app.string.mitm_ml_add_title'),
        primary: false,
        motion: !this.reduceMotion,
        onPress: (): void => {
          this.editorMode = 'mapLocal';
          this.editingMapLocal = undefined;
          this.editorIssue = '';
          this.editorShown = true;
        }
      })
    }
  }

  private emptyKind(): EmptyKind {
    if (this.pageLoad.holding) { return this.pageLoad.kind; }
    return this.totalCount > 0 ? 'noMatch' : 'empty';
  }

  build() {
    ScrollDestination({
      heading: (): void => this.SearchHeading(),
      actions: (): void => this.HeaderActions(),
      handleBack: (): boolean => {
        if (this.searchShown || this.query !== '') {
          this.searchShown = false;
          this.query = '';
          this.syncRows();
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
          if (this.visibleCount === 0 || this.pageLoad.holding) {
            IllustratedEmpty({
              kind: this.emptyKind(),
              motion: !this.reduceMotion && this.foreground,
              heading: this.totalCount > 0 ? $r('app.string.diagnostics_no_matches') :
                $r('app.string.mitm_rewrites_empty_title'),
              hint: this.totalCount > 0 ? $r('app.string.diagnostics_adjust_filters') :
                $r('app.string.mitm_rewrites_empty_hint'),
              actions: (): void => this.EmptyActions()
            })
          } else {
            List() {
              LazyForEach(this.rows, (row: MitmRewriteFlatRow): void => {
                ListItem() {
                  if (row.isHeader) {
                    MitmRewriteGroupHeader({
                      row: row,
                      coreReady: this.conn.coreReady,
                      onToggleAll: (): void => { this.toggleTagGroup(row.tag); }
                    })
                  } else if (row.rule !== undefined) {
                    MitmRewriteRowCard({
                      row: row,
                      rule: row.rule,
                      onToggle: (val: boolean): void => {
                        if (row.rule !== undefined) {
                          this.toggleRule(row.rule, val);
                        }
                      },
                      onTap: (): void => {
                        const target = row.rule;
                        if (target === undefined) { return; }
                        if (target.isManaged) {
                          this.editorMode = target.isMapLocal ? 'mapLocal' : 'rewrite';
                          this.editingRewrite = target.managedRewrite;
                          this.editingMapLocal = target.managedMapLocal;
                          this.editorIssue = '';
                          this.editorShown = true;
                        } else {
                          this.copyText(target.pattern);
                        }
                      },
                      onLongPress: (): void => {
                        if (row.rule !== undefined) {
                          this.actionRule = row.rule;
                          this.actionShown = true;
                        }
                      }
                    })
                  }
                }
                .width('100%')
                .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
              }, (row: MitmRewriteFlatRow): string => row.key)
            }
            .width('100%')
            .height('100%')
            .cachedCount(6)
            .contentStartOffset(4)
            .contentEndOffset(12)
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
        .layoutWeight(1)
      }
    }
  }
}
