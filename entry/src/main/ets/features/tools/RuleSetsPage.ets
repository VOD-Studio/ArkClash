import { common } from '@kit.AbilityKit';
import { url } from '@kit.ArkTS';
import {
  changeRuleSets, newRuleSet, readRuleSetPreview, readRuleSets, RULE_SET_EDITOR_LIMIT, RuleSetCatalog, RuleSetItem
} from '../../client/RuleSets';
import { ObjectActionSheet, SheetActionItem, SheetObjectHeader } from '../../components/ActionSheet';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { DestinationTitle } from '../../components/DestinationTitle';
import {
  HEADER_MENU_FONT, HEADER_MENU_RADIUS, HEADER_MENU_WIDTH, HeaderMoreButton, headerMenuOptions
} from '../../components/HeaderMenu';
import { HeaderSearch } from '../../components/HeaderSearch';
import { menuIcon } from '../../components/MenuIcon';
import { ScrollDestination } from '../../components/ScrollDestination';
import { EmptyState } from '../../components/EmptyState';
import { formatUpdatedAgo } from '../../components/Format';
import { KeyedListSource } from '../../components/KeyedListSource';
import { HEADER_ACTION, HEADER_GAP, HEADER_ICON_SIZE, PAGE_GUTTER } from '../../components/Theme';
import { pickDocumentFile, documentFileName } from '../../client/DocumentPicker';
import { SymbolIcon } from '../../components/SymbolIcon';

type RuleSetSheet = 'new' | 'remote' | 'file' | 'edit' | 'options' | 'preview' | 'delete';

const RULE_SET_BEHAVIORS: string[] = ['auto', 'domain', 'ipcidr', 'classical'];
const RULE_SET_FORMATS: string[] = ['auto', 'yaml', 'text', 'mrs'];
const RULE_SET_BEHAVIOR_OPTIONS: SelectOption[] = [
  { value: $r('app.string.rule_set_auto') }, { value: 'domain' }, { value: 'ipcidr' }, { value: 'classical' }
];
const RULE_SET_FORMAT_OPTIONS: SelectOption[] = [
  { value: $r('app.string.rule_set_auto') }, { value: 'YAML' }, { value: 'Text' }, { value: 'MRS' }
];

class RuleSetRowItem {
  readonly key: string;
  readonly item: RuleSetItem;
  readonly updated: ResourceStr;

  constructor(item: RuleSetItem) {
    this.item = item;
    this.key = item.id;
    this.updated = formatUpdatedAgo(item.updatedAt, Date.now());
  }
}

let cachedRuleSetCatalog: RuleSetCatalog | undefined = undefined;

@ComponentV2
export struct RuleSetsPage {
  @Param foreground: boolean = true;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private loading: boolean = cachedRuleSetCatalog === undefined;
  @Local private failed: boolean = false;
  @Local private busy: boolean = false;
  @Local private sheetShown: boolean = false;
  @Local private sheetMode: RuleSetSheet = 'new';
  @Local private selected: RuleSetItem = newRuleSet();
  @Local private nameText: string = '';
  @Local private urlText: string = '';
  @Local private sourceText: string = '';
  @Local private behavior: string = 'auto';
  @Local private format: string = 'auto';
  @Local private issue: ResourceStr = '';
  @Local private truncated: boolean = false;
  @Local private dirty: boolean = false;
  @Local private confirmDiscard: boolean = false;
  @Local private count: number = 0;
  @Local private visibleCount: number = 0;
  @Local private searchShown: boolean = false;
  @Local private query: string = '';
  @Local private sorting: boolean = false;
  @Local private first: string = '';
  @Local private last: string = '';
  @Local private actionItem?: RuleSetItem;
  @Local private actionSheetShown: boolean = false;

  private catalog: RuleSetCatalog = cachedRuleSetCatalog ?? { revision: 'default', items: [] };
  private shown: boolean = false;
  private rows: KeyedListSource<RuleSetRowItem> = new KeyedListSource<RuleSetRowItem>();
  private fileUri: string = '';

  aboutToAppear(): void {
    if (cachedRuleSetCatalog !== undefined) {
      this.publish(cachedRuleSetCatalog);
    }
  }

  @Computed
  get behaviorIndex(): number {
    return Math.max(0, RULE_SET_BEHAVIORS.indexOf(this.behavior));
  }

  @Computed
  get formatIndex(): number {
    return Math.max(0, RULE_SET_FORMATS.indexOf(this.format));
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private publish(catalog: RuleSetCatalog): void {
    cachedRuleSetCatalog = catalog;
    this.catalog = catalog;
    this.count = catalog.items.length;
    this.refreshRows();
  }

  private refreshRows(): void {
    const keyword = this.query.trim().toLowerCase();
    const filtered = keyword === '' ? this.catalog.items : this.catalog.items.filter((item: RuleSetItem): boolean =>
      item.name.toLowerCase().includes(keyword) || item.behavior.toLowerCase().includes(keyword) ||
      item.url.toLowerCase().includes(keyword));
    this.visibleCount = filtered.length;
    this.first = filtered[0]?.id ?? '';
    this.last = filtered[filtered.length - 1]?.id ?? '';
    this.rows.replace(filtered.map((item: RuleSetItem): RuleSetRowItem => new RuleSetRowItem(item)));
  }

  private async syncAllRemote(): Promise<void> {
    if (this.busy) { return; }
    const remotes = this.catalog.items.filter((item: RuleSetItem): boolean => item.url !== '');
    if (remotes.length === 0) {
      this.toast($r('app.string.ext_no_remote_to_sync'));
      return;
    }
    this.busy = true;
    let synced = 0;
    try {
      for (const item of remotes) {
        const latest = this.catalog.items.find((entry: RuleSetItem): boolean => entry.id === item.id);
        if (latest === undefined || latest.url === '') { continue; }
        this.publish(await changeRuleSets(this.context(), this.catalog, 'sync', latest));
        synced++;
      }
      if (synced > 0) {
        this.toast($r('app.string.rule_set_synced'));
      }
    } catch (error) {
      if ((error as Error).message === 'profile_settings_conflict') { await this.load(); }
      this.toast(this.errorText(error as Error));
    } finally {
      this.busy = false;
    }
  }

  private openRowActions(item: RuleSetItem): void {
    if (this.sorting || this.busy) { return; }
    this.actionItem = item;
    this.actionSheetShown = true;
  }

  private handleRowAction(key: string): void {
    const item = this.actionItem;
    this.actionSheetShown = false;
    if (item === undefined) { return; }
    if (key === 'open') {
      this.openItem(item);
    } else if (key === 'sync') {
      this.run('sync', item);
    } else if (key === 'options') {
      this.open('options', item);
    } else if (key === 'delete') {
      this.open('delete', item);
    }
  }

  private async load(): Promise<void> {
    const silent = cachedRuleSetCatalog !== undefined;
    if (!silent) {
      this.loading = true;
    }
    try {
      this.publish(await readRuleSets(this.context().filesDir));
      this.failed = false;
    } catch (_error) {
      if (!silent) {
        this.failed = true;
      }
    } finally {
      this.loading = false;
    }
  }

  private toast(message: ResourceStr): void {
    if (this.shown && this.foreground) {
      this.getUIContext().getPromptAction().showToast({ message: message });
    }
  }

  private errorText(error: Error): Resource {
    switch (error.message) {
      case 'rule_set_input': return $r('app.string.rule_set_invalid');
      case 'rule_set_content': return $r('app.string.rule_set_bad_content');
      case 'rule_set_download': return $r('app.string.rule_set_download_error');
      case 'rule_set_in_use': return $r('app.string.rule_set_in_use');
      case 'rule_set_core': return $r('app.string.added_rules_unavailable');
      case 'profile_settings_conflict': return $r('app.string.added_rules_conflict');
      default: return $r('app.string.rule_set_failed');
    }
  }

  private open(mode: RuleSetSheet, item: RuleSetItem = newRuleSet(), source: string = '',
    uri: string = '', truncated: boolean = false): void {
    this.sheetMode = mode;
    this.selected = item;
    this.nameText = item.name;
    this.urlText = item.url;
    this.behavior = item.behavior;
    this.format = item.format;
    this.sourceText = source;
    this.fileUri = uri;
    this.truncated = truncated;
    this.dirty = false;
    this.confirmDiscard = false;
    this.issue = '';
    this.sheetShown = true;
  }

  private async openItem(item: RuleSetItem): Promise<void> {
    if (this.busy) { return; }
    this.busy = true;
    try {
      const page = await readRuleSetPreview(this.context().filesDir, item);
      if (this.shown) {
        const editable = item.url === '' && item.format !== 'mrs' && !page.truncated;
        this.open(editable ? 'edit' : 'preview', item, page.text, '', page.truncated);
      }
    } catch (error) {
      this.toast(this.errorText(error as Error));
    } finally {
      this.busy = false;
    }
  }

  private markChanged(): void {
    this.dirty = true;
    this.issue = '';
  }

  private closeSheet(dismiss: () => void): void {
    if (this.busy) { return; }
    if (this.dirty && this.sheetMode !== 'preview') {
      this.confirmDiscard = !this.confirmDiscard;
      return;
    }
    dismiss();
  }

  private uniqueName(name: string): string {
    const base = name.trim().slice(0, 70) || 'Rule Set';
    let candidate = base;
    let suffix = 2;
    while (this.catalog.items.some((item: RuleSetItem): boolean => item.name === candidate)) {
      candidate = `${base} (${suffix++})`;
    }
    return candidate;
  }

  private async importFile(): Promise<void> {
    if (this.busy) { return; }
    this.busy = true;
    try {
      const uri = await pickDocumentFile(this.context());
      if (uri !== undefined && this.shown) {
        const name = this.uniqueName(documentFileName(uri).replace(/\.[^.]+$/, ''));
        this.open('file', newRuleSet(name), '', uri);
      }
    } catch (error) {
      this.toast(this.errorText(error as Error));
    } finally {
      this.busy = false;
    }
  }

  private itemForSave(): RuleSetItem {
    const item = this.selected;
    return { id: item.id, name: this.nameText.trim(), url: this.urlText.trim(), behavior: this.behavior,
      format: this.format, content: item.content, count: item.count, updatedAt: item.updatedAt };
  }

  private urlName(source: string): string {
    const target = url.URL.parseURL(source);
    return this.uniqueName(documentFileName(target.pathname).replace(/\.[^.]+$/, '') || target.hostname);
  }

  private async importUrls(): Promise<void> {
    const urls = Array.from(new Set<string>(this.urlText.trim().split(/\s+/).filter((line: string): boolean => line !== '')));
    if (urls.length === 0 || urls.length > 20) {
      throw new Error('rule_set_input');
    }
    const failed: string[] = [];
    for (let index = 0; index < urls.length; index++) {
      const source = urls[index];
      try {
        const generated = this.urlName(source);
        const name = urls.length === 1 && this.nameText.trim() !== '' ? this.nameText.trim() : generated;
        const item = newRuleSet(name, source);
        item.behavior = this.behavior;
        item.format = this.format;
        this.publish(await changeRuleSets(this.context(), this.catalog, 'save', item));
      } catch (error) {
        if (urls.length === 1 || (error as Error).message === 'profile_settings_conflict') { throw error as Error; }
        failed.push(String(index + 1));
      }
    }
    if (failed.length > 0) {
      this.urlText = failed.map((index: string): string => urls[Number(index) - 1]).join('\n');
      this.issue = $r('app.string.rule_set_batch_failed', failed.join(', '));
      return;
    }
    this.sheetShown = false;
    this.toast($r('app.string.rule_set_saved'));
  }

  private async save(): Promise<void> {
    if (this.busy) { return; }
    if (!this.dirty && (this.sheetMode === 'edit' || this.sheetMode === 'options')) {
      this.sheetShown = false;
      return;
    }
    this.busy = true;
    this.issue = '';
    try {
      if (this.sheetMode === 'remote') {
        await this.importUrls();
        return;
      }
      const item = this.itemForSave();
      const editing = this.sheetMode === 'new' || this.sheetMode === 'edit';
      const text = editing ? this.sourceText : undefined;
      if (item.name === '' || (this.selected.url !== '' && item.url === '') || (editing && (this.sourceText.trim() === '' ||
        this.sourceText.length > RULE_SET_EDITOR_LIMIT))) {
        throw new Error('rule_set_invalid_form');
      }
      this.publish(await changeRuleSets(this.context(), this.catalog, 'save', item, text,
        this.fileUri === '' ? undefined : this.fileUri));
      this.sheetShown = false;
      this.toast($r('app.string.rule_set_saved'));
    } catch (error) {
      const message = (error as Error).message;
      if (message === 'profile_settings_conflict') { await this.load(); }
      this.issue = message === 'rule_set_invalid_form' ?
        $r('app.string.rule_set_invalid') : this.errorText(error as Error);
    } finally {
      this.busy = false;
    }
  }

  private async run(action: string, item?: RuleSetItem, order?: string[]): Promise<void> {
    if (this.busy) { return; }
    this.busy = true;
    try {
      this.publish(await changeRuleSets(this.context(), this.catalog, action, item, undefined, undefined, order));
      this.sheetShown = false;
      this.toast(action === 'sync' ? $r('app.string.rule_set_synced') : $r('app.string.rule_set_saved'));
    } catch (error) {
      if ((error as Error).message === 'profile_settings_conflict') { await this.load(); }
      this.publish(this.catalog);
      const message = this.errorText(error as Error);
      if (this.sheetShown) { this.issue = message; } else { this.toast(message); }
    } finally {
      this.busy = false;
    }
  }

  private move(from: number, to: number): void {
    if (from === to || from < 0 || to < 0 || from >= this.count || to >= this.count) { return; }
    const ids = this.catalog.items.map((item: RuleSetItem): string => item.id);
    const moved = ids.splice(from, 1)[0];
    ids.splice(to, 0, moved);
    this.run('reorder', undefined, ids);
  }

  private sheetTitle(): ResourceStr {
    switch (this.sheetMode) {
      case 'new': return $r('app.string.rule_set_new');
      case 'file': return $r('app.string.action_import_file');
      case 'remote': return $r('app.string.script_import_url');
      case 'options': return $r('app.string.network_options');
      case 'delete': return $r('app.string.action_delete');
      default: return this.selected.name;
    }
  }

  @Builder
  AddMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.rule_set_new') })
        .onClick((): void => this.open('new'))
      MenuItem({ content: $r('app.string.script_import_url') }).onClick((): void => { this.open('remote'); })
      MenuItem({ content: $r('app.string.action_import_file') }).onClick((): void => { this.importFile(); })
    }
  }

  @Builder
  RowMenu(item: RuleSetItem) {
    Menu() {
      if (item.url !== '') {
        MenuItem({ content: $r('app.string.rule_set_sync'), startIcon: menuIcon($r('sys.symbol.arrow_clockwise')) })
          .onClick((): void => { this.run('sync', item); })
      }
      MenuItem({ content: $r('app.string.network_options'), startIcon: menuIcon($r('sys.symbol.slider_horizontal_2')) })
        .onClick((): void => this.open('options', item))
      MenuItemGroup() {
        MenuItem({ content: $r('app.string.action_delete'), startIcon: menuIcon($r('sys.symbol.trash'), true) })
          .contentFontColor($r('app.color.status_error'))
          .onClick((): void => this.open('delete', item))
      }
    }
    .font(HEADER_MENU_FONT)
    .width(HEADER_MENU_WIDTH)
    .radius(HEADER_MENU_RADIUS)
  }

  private hasMoreActions(): boolean {
    return this.catalog.items.some((item: RuleSetItem): boolean => item.url !== '') ||
      (this.count > 1 && this.query.trim() === '');
  }

  @Builder
  MoreMenu() {
    Menu() {
      if (this.catalog.items.some((item: RuleSetItem): boolean => item.url !== '')) {
        MenuItem({ content: $r('app.string.ext_sync_all'), startIcon: menuIcon($r('sys.symbol.arrow_2_circlepath')) })
          .onClick((): void => { this.syncAllRemote(); })
      }
      if (this.count > 1 && this.query.trim() === '') {
        MenuItem({
          content: this.sorting ? $r('app.string.action_done') : $r('app.string.profile_sort'),
          startIcon: menuIcon(this.sorting ? $r('sys.symbol.checkmark') : $r('sys.symbol.sort'))
        })
          .onClick((): void => { this.sorting = !this.sorting; })
      }
    }
    .font(HEADER_MENU_FONT)
    .width(HEADER_MENU_WIDTH)
    .radius(HEADER_MENU_RADIUS)
  }

  @Builder
  SearchHeading() {
    HeaderSearch({
      title: (): void => this.HeaderTitle(),
      open: this.searchShown,
      query: this.query,
      placeholder: $r('app.string.ext_search_hint'),
      searchLabel: $r('app.string.diagnostics_search'),
      clearLabel: $r('app.string.header_search_clear'),
      closeLabel: $r('app.string.header_search_close'),
      matchCount: this.query.trim() !== '' ? this.visibleCount : -1,
      leadingGap: HEADER_GAP,
      trailingGap: HEADER_GAP,
      available: !this.loading && !this.failed && !this.sorting,
      onOpen: (): void => { this.searchShown = true; },
      onClose: (): void => { this.searchShown = false; this.query = ''; this.refreshRows(); },
      onQuery: (text: string): void => { this.query = text; this.refreshRows(); }
    })
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.rule_set_title') })
  }

  @Builder
  HeaderMenus() {
    Row({ space: HEADER_GAP }) {
      if (this.busy) {
        LoadingProgress().width(24).height(24).color(this.appStyle.palette.brand)
      }
      if (this.sorting) {
        Button({ type: ButtonType.Circle }) {
          SymbolIcon({ symbol: $r('sys.symbol.checkmark'), iconSize: HEADER_ICON_SIZE, iconColor: $r('sys.color.font_primary') })
        }
        .attributeModifier(HEADER_ACTION).systemMaterial(this.appStyle.headerMaterial())
        .accessibilityText($r('app.string.action_done'))
        .enabled(!this.busy)
        .onClick((): void => { this.sorting = false; })
      } else {
        Button({ type: ButtonType.Circle }) {
          SymbolIcon({ symbol: $r('sys.symbol.plus'), iconSize: HEADER_ICON_SIZE, iconColor: $r('sys.color.font_primary') })
        }
        .attributeModifier(HEADER_ACTION)
        .systemMaterial(this.appStyle.headerMaterial())
        .accessibilityText($r('app.string.action_add'))
        .enabled(!this.busy && !this.loading && !this.failed)
        .bindMenu(this.AddMenu)
        if (this.hasMoreActions()) {
          HeaderMoreButton({
            menu: (): void => this.MoreMenu(),
            available: !this.busy && !this.loading && !this.failed
          })
        }
      }
    }
    .height('100%').alignItems(VerticalAlign.Center).padding({ right: PAGE_GUTTER })
  }

  @Builder
  SetRow(row: RuleSetRowItem) {
    Row({ space: 12 }) {
      Stack() {
        SymbolIcon({ symbol: $r('sys.symbol.list_bullet'), iconSize: 22, iconColor: row.item.url !== '' ? this.appStyle.palette.brand : $r('sys.color.icon_secondary') })
      }
      .width(40)
      .height(40)
      .flexShrink(0)

      Column({ space: 4 }) {
        Row({ space: 8 }) {
          Text(row.item.name).fontFamily(this.appStyle.fontFamily).fontSize(16).fontWeight(FontWeight.Medium).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '68%' })
          Text(row.item.behavior).fontSize(11).fontColor(this.appStyle.palette.brand)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor(this.appStyle.palette.selectionTonal).borderRadius(6)
        }.width('100%')
        Text(row.item.url === '' ? $r('app.string.rule_set_local') : $r('app.string.rule_set_remote'))
          .fontSize(13).fontColor($r('sys.color.font_secondary'))
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start).padding({ top: 10, bottom: 10 }).onClick((): void => {
        if (!this.sorting) { this.openItem(row.item); }
      })
      if (this.sorting) {
        SymbolIcon({ symbol: $r('sys.symbol.line_3_horizontal'), iconSize: 20, iconColor: $r('sys.color.font_secondary') })
          .accessibilityText($r('app.string.profile_sort'))
      } else {
        Text(row.updated).fontSize(12).fontColor($r('sys.color.font_secondary'))
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolIcon({ symbol: $r('sys.symbol.ellipsis_circle'), iconSize: 21, iconColor: $r('sys.color.font_secondary') })
        }
        .width(40).height(40).accessibilityText($r('app.string.action_more'))
        .bindMenu((): void => this.RowMenu(row.item), headerMenuOptions())
      }
    }
    .width('100%').constraintSize({ minHeight: 64 }).padding({ left: 14, right: 8 })
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius({ topLeft: row.key === this.first ? 20 : 0, topRight: row.key === this.first ? 20 : 0,
      bottomLeft: row.key === this.last ? 20 : 0, bottomRight: row.key === this.last ? 20 : 0 })
    .gesture(LongPressGesture().onAction((): void => { this.openRowActions(row.item); }))
  }

  @Builder
  RowActionSheet() {
    if (this.actionItem !== undefined) {
      ObjectActionSheet({
        header: {
          badgeIcon: $r('sys.symbol.list_bullet'),
          badgeTint: this.actionItem.url !== '' ? 'brand' : 'neutral',
          title: this.actionItem.name,
          subtitle: this.actionItem.behavior
        } as SheetObjectHeader,
        actions: this.actionItem.url !== '' ? [
          { key: 'open', label: $r('app.string.action_edit'), icon: $r('sys.symbol.square_and_pencil') },
          { key: 'sync', label: $r('app.string.rule_set_sync'), icon: $r('sys.symbol.arrow_2_circlepath') },
          { key: 'options', label: $r('app.string.network_options'), icon: $r('sys.symbol.slider_horizontal_2') }
        ] as SheetActionItem[] : [
          { key: 'open', label: $r('app.string.action_edit'), icon: $r('sys.symbol.square_and_pencil') },
          { key: 'options', label: $r('app.string.network_options'), icon: $r('sys.symbol.slider_horizontal_2') }
        ] as SheetActionItem[],
        dangerActions: [
          { key: 'delete', label: $r('app.string.action_delete'), icon: $r('sys.symbol.trash'), danger: true }
        ] as SheetActionItem[],
        onAction: (key: string): void => this.handleRowAction(key)
      })
    }
  }

  @Builder
  FormFields() {
    if (this.sheetMode !== 'preview' && this.sheetMode !== 'delete') {
      TextInput({ text: this.nameText, placeholder: $r('app.string.rule_set_name') })
        .maxLength(80).height(48).onChange((input: string): void => { this.nameText = input; this.markChanged(); })
      if (this.sheetMode === 'remote') {
        TextArea({ text: this.urlText, placeholder: $r('app.string.rule_set_urls') })
          .height(128).maxLength(42000).onChange((input: string): void => { this.urlText = input; this.markChanged(); })
      } else if (this.sheetMode === 'options' && this.selected.url !== '') {
        TextInput({ text: this.urlText, placeholder: $r('app.string.script_url') })
          .type(InputType.URL).maxLength(2048).height(48)
          .onChange((input: string): void => { this.urlText = input; this.markChanged(); })
      }
      Row({ space: 12 }) {
        Text($r('app.string.rule_set_behavior')).layoutWeight(1)
        Select(RULE_SET_BEHAVIOR_OPTIONS).selected(this.behaviorIndex)
          .value(RULE_SET_BEHAVIOR_OPTIONS[this.behaviorIndex].value)
          .onSelect((index: number): void => {
            this.behavior = RULE_SET_BEHAVIORS[index] ?? 'auto';
            this.markChanged();
          })
      }.width('100%')
      Row({ space: 12 }) {
        Text($r('app.string.rule_set_format')).layoutWeight(1)
        Select(RULE_SET_FORMAT_OPTIONS).selected(this.formatIndex)
          .value(RULE_SET_FORMAT_OPTIONS[this.formatIndex].value)
          .onSelect((index: number): void => {
            this.format = RULE_SET_FORMATS[index] ?? 'auto';
            this.markChanged();
          })
      }.width('100%')
    }
    if (this.sheetMode === 'edit' || this.sheetMode === 'new') {
      TextArea({ text: this.sourceText, placeholder: $r('app.string.rule_set_content_hint') })
        .height(260).maxLength(RULE_SET_EDITOR_LIMIT).fontFamily('monospace').fontSize(13)
        .onChange((input: string): void => { this.sourceText = input; this.markChanged(); })
    } else if (this.sheetMode === 'preview') {
      if (this.truncated) {
        Text($r('app.string.rule_set_preview_partial')).fontSize(13).fontColor($r('sys.color.font_secondary'))
      }
      Text(this.sourceText).fontFamily('monospace').fontSize(13)
        .copyOption(CopyOptions.LocalDevice).width('100%')
    } else if (this.sheetMode === 'delete') {
      Text($r('app.string.rule_set_delete', this.selected.name)).fontColor($r('sys.color.font_secondary'))
    }
  }

  @Builder
  SheetBody() {
    Scroll() {
      Column({ space: 12 }) {
        this.FormFields()
        if (this.issue !== '') {
          Text(this.issue).fontSize(14).fontColor($r('app.color.status_error'))
        }
        if (this.confirmDiscard) {
          Text($r('app.string.added_rules_unsaved')).fontSize(14).fontColor($r('sys.color.font_secondary'))
          Row({ space: 12 }) {
            Button($r('app.string.added_rules_resume')).buttonStyle(ButtonStyleMode.NORMAL).layoutWeight(1)
              .fontColor(this.appStyle.palette.brand)
              .onClick((): void => { this.confirmDiscard = false; })
            Button($r('app.string.added_rules_discard')).role(ButtonRole.ERROR).layoutWeight(1)
              .onClick((): void => { this.sheetShown = false; })
          }.width('100%')
        } else if (this.sheetMode !== 'preview') {
          Row({ space: 12 }) {
            Button($r('app.string.action_cancel')).buttonStyle(ButtonStyleMode.NORMAL).layoutWeight(1)
              .fontColor(this.appStyle.palette.brand)
              .onClick((): void => this.closeSheet((): void => { this.sheetShown = false; }))
            if (this.sheetMode === 'delete') {
              Button($r('app.string.action_delete')).role(ButtonRole.ERROR).layoutWeight(1)
                .onClick((): void => { this.run('delete', this.selected); })
            } else {
              Button($r('app.string.action_save')).layoutWeight(1).onClick((): void => { this.save(); })
            }
          }.width('100%')
        }
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 16, bottom: 24 })
    }
    .width('100%')
    .height(this.sheetMode === 'delete' ? 'auto' : '100%')
    .align(Alignment.Top)
    .nestedScroll({ scrollForward: NestedScrollMode.PARENT_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
  }

  build() {
    ScrollDestination({
      heading: (): void => this.SearchHeading(),
      actions: (): void => this.HeaderMenus(),
      pageShown: (): void => { this.shown = true; if (!this.busy) { this.load(); } },
      pageHidden: (): void => { this.shown = false; },
      handleBack: (): boolean => {
        if (this.sheetShown) {
          this.closeSheet((): void => { this.sheetShown = false; });
          return true;
        }
        if (this.sorting) {
          this.sorting = false;
          return true;
        }
        if (this.searchShown) {
          this.searchShown = false;
          this.query = '';
          this.refreshRows();
          return true;
        }
        return false;
      }
    }) {
      Stack() {
        if (this.loading) {
          LoadingProgress().width(30).height(30)
        } else if (this.failed || this.visibleCount === 0) {
          EmptyState({
            icon: $r('sys.symbol.list_bullet'),
            title: this.failed ? $r('app.string.rule_set_failed') :
              this.query.trim() !== '' ? $r('app.string.diagnostics_no_matches') : $r('app.string.rule_set_empty'),
            actionLabel: this.failed ? $r('app.string.dns_override_retry') : '',
            onAction: (): void => { this.load(); }
          })
        } else {
          List({ space: 1 }) {
            LazyForEach(this.rows, (row: RuleSetRowItem) => {
              ListItem() { this.SetRow(row) }
            }, (row: RuleSetRowItem): string => row.key)
              .onMove(this.sorting && !this.busy && this.query.trim() === '' ? (from: number, to: number): void => this.move(from, to) : undefined)
          }
          .width('100%').height('100%')
          .scrollBar(BarState.Off).cachedCount(2, true).contentStartOffset(12).contentEndOffset(24)
          .clipContent(ContentClipMode.SAFE_AREA)
          .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
        }
        Column().bindSheet($$this.sheetShown, this.SheetBody, {
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          title: { title: this.sheetTitle() }, height: this.sheetMode === 'delete' ? SheetSize.FIT_CONTENT : SheetSize.LARGE,
          systemMaterial: this.appStyle.sheetMaterial(), showClose: true,
          onWillDismiss: (action: DismissSheetAction): void => this.closeSheet((): void => action.dismiss())
        })
        Column().bindSheet($$this.actionSheetShown, this.RowActionSheet, {
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.FIT_CONTENT, preferType: SheetType.BOTTOM,
          systemMaterial: this.appStyle.sheetMaterial(), showClose: false,
          backgroundColor: this.appStyle.palette.pageBackground
        })
      }.width('100%').height('100%')
    }
  }
}
