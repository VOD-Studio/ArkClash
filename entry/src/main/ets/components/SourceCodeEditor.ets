import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { pasteboard } from '@kit.BasicServicesKit';
import { i18n } from '@kit.LocalizationKit';
import { webview } from '@kit.ArkWeb';
import { LengthMetrics } from '@kit.ArkUI';
import { appearanceHex } from './AppearancePalette';
import { AppearanceState, appAppearance } from './AppearanceState';
import { AppGlyph } from './AppGlyph';
import { formatBytes } from './Format';
import {
  HEADER_MENU_FONT, HEADER_MENU_RADIUS, HEADER_MENU_WIDTH, headerMenuCheckMark, headerMenuOptions
} from './HeaderMenu';
import { menuIcon } from './MenuIcon';
import { pressEffect, sectionTransition, SETTLE_SPRING, SHEET_CARD_RADIUS } from './SheetParts';
import { SymbolIcon } from './SymbolIcon';
import { PAGE_GUTTER } from './Theme';
import { activeSectionForLine, extractYamlSections, utf8ByteLength, YamlSection } from './YamlSourceModel';
import {
  SOURCE_DEFAULT_FONT_INDEX, SOURCE_FONT_SIZES, SOURCE_LINE_HEIGHTS, SOURCE_PREFS_NAME
} from './YamlSourceStyle';

export type SourceCodeLanguage = 'yaml' | 'javascript' | 'rules';

const EDITOR_TEXT_PREFIX = 'arkclash-src:';
const TRANSFER_CHUNK = 131072;
const SEARCH_DEBOUNCE_MS = 140;

let editorSearchSeq = 0;

interface EditorAppearancePayload {
  dark: boolean;
  surface: string;
  accent: string;
  divider: string;
  selectionTonal: string;
  font: number;
  lineHeight: number;
  wrap: boolean;
  lineNumbers: boolean;
  chinese: boolean;
  language: SourceCodeLanguage;
  readOnly: boolean;
}

interface EditorSearchSummary {
  total: number;
  current: number;
  truncated: boolean;
}

interface EditorToolbarBtn {
  icon: Resource;
  label: Resource;
  available: boolean;
  active?: boolean;
  invoke: () => void;
}

interface SourceCodeEditorHost {
  readText: () => Promise<string>;
  replaceText: (text: string) => Promise<boolean>;
  reloadText: (text: string) => Promise<boolean>;
}

function appearanceRgba(color: number): string {
  const alpha = ((color >>> 24) & 0xFF) / 255;
  const red = (color >>> 16) & 0xFF;
  const green = (color >>> 8) & 0xFF;
  const blue = color & 0xFF;
  return `rgba(${red}, ${green}, ${blue}, ${alpha.toFixed(3)})`;
}

class SourceEditorStatusBridge {
  private readonly onChanged: (dirty: boolean, undo: boolean, redo: boolean) => void;
  private readonly onPainted: () => void;
  private readonly onMeta: (lines: number, bytes: number, sectionsJson: string) => void;
  private readonly onScrollLine: (lineIndex: number) => void;

  constructor(
    onChanged: (dirty: boolean, undo: boolean, redo: boolean) => void,
    onPainted: () => void,
    onMeta: (lines: number, bytes: number, sectionsJson: string) => void,
    onScrollLine: (lineIndex: number) => void
  ) {
    this.onChanged = onChanged;
    this.onPainted = onPainted;
    this.onMeta = onMeta;
    this.onScrollLine = onScrollLine;
  }

  changed(dirty: boolean, undo: boolean, redo: boolean): void { this.onChanged(dirty, undo, redo); }
  painted(): void { this.onPainted(); }
  meta(lines: number, bytes: number, sectionsJson: string): void { this.onMeta(lines, bytes, sectionsJson); }
  scrollLine(lineIndex: number): void { this.onScrollLine(lineIndex); }
}

/** 供父容器按需读写或重载源码编辑器内容，避免大文本同步回调阻塞主线程。 */
export class SourceCodeEditorController {
  private host: SourceCodeEditorHost | undefined = undefined;
  private fallbackText: string = '';

  attach(host: SourceCodeEditorHost | undefined, initial: string): void {
    this.host = host;
    this.fallbackText = initial;
  }

  setFallback(text: string): void {
    this.fallbackText = text;
  }

  async readText(): Promise<string> {
    if (this.host === undefined) { return this.fallbackText; }
    return await this.host.readText();
  }

  async replaceText(text: string): Promise<boolean> {
    this.fallbackText = text;
    if (this.host === undefined) { return false; }
    return await this.host.replaceText(text);
  }

  async reloadText(text: string): Promise<boolean> {
    this.fallbackText = text;
    if (this.host === undefined) { return false; }
    return await this.host.reloadText(text);
  }
}

/** 统一的可编辑源码组件：复用与 SourceCodeViewer 一致的圆角代码卡、配色、大纲跳转与原生搜索替换。 */
@ComponentV2
export struct SourceCodeEditor {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param initialText: string = '';
  @Param language: SourceCodeLanguage = 'yaml';
  @Param editorEnabled: boolean = true;
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = false;
  @Param controller: SourceCodeEditorController | undefined = undefined;
  @Event onDirtyChange: (dirty: boolean) => void = (_dirty: boolean): void => {};
  @Event onReadyChange: (ready: boolean) => void = (_ready: boolean): void => {};

  @Local private ready: boolean = false;
  @Local private webPainted: boolean = false;
  @Local private loadFailed: boolean = false;
  @Local private undoEnabled: boolean = false;
  @Local private redoEnabled: boolean = false;
  @Local private lineCount: number = 0;
  @Local private byteSize: number = 0;
  @Local private sections: YamlSection[] = [];
  @Local private activeSectionIndex: number = -1;

  @Local private fontIndex: number = SOURCE_DEFAULT_FONT_INDEX;
  @Local private wrapLines: boolean = true;
  @Local private showLineNumbers: boolean = true;

  @Local private searchOpen: boolean = false;
  @Local private replaceOpen: boolean = false;
  @Local private searchQuery: string = '';
  @Local private appliedQuery: string = '';
  @Local private replaceQuery: string = '';
  @Local private matchTotal: number = 0;
  @Local private matchCurrent: number = -1;
  @Local private matchTruncated: boolean = false;

  private readonly context = this.getUIContext().getHostContext() as common.UIAbilityContext;
  private readonly outlineScroller: Scroller = new Scroller();
  private readonly searchInputId: string = `source_editor_search_${++editorSearchSeq}`;

  private web: webview.WebviewController = new webview.WebviewController();
  private settings: preferences.Preferences | undefined = undefined;
  private revealTimer: number = -1;
  private searchTimer: number = -1;
  private mounted: boolean = false;
  private outlineAppeared: boolean = false;
  private webGeneration: number = 0;
  private webStarted: boolean = false;
  private pendingText: string = '';

  private bridge: SourceEditorStatusBridge = new SourceEditorStatusBridge(
    (dirty: boolean, undo: boolean, redo: boolean): void => {
      if (!this.mounted) { return; }
      this.undoEnabled = undo;
      this.redoEnabled = redo;
      this.onDirtyChange(dirty);
    },
    (): void => {
      if (!this.mounted) { return; }
      this.clearRevealTimer();
      this.webPainted = true;
    },
    (lines: number, bytes: number, sectionsJson: string): void => {
      if (!this.mounted) { return; }
      this.lineCount = lines;
      this.byteSize = bytes;
      if (this.language === 'yaml') {
        try {
          const parsed = JSON.parse(sectionsJson) as YamlSection[];
          if (Array.isArray(parsed)) {
            this.sections = parsed;
            if (this.activeSectionIndex >= parsed.length) {
              this.activeSectionIndex = parsed.length - 1;
            }
          }
        } catch (_error) {
          // 保持已有大纲。
        }
      }
    },
    (lineIndex: number): void => {
      if (!this.mounted || this.sections.length === 0) { return; }
      const next = activeSectionForLine(this.sections, lineIndex);
      if (next !== this.activeSectionIndex) {
        this.activeSectionIndex = next;
        if (next >= 0 && this.outlineAppeared) {
          this.outlineScroller.scrollToIndex(next, !this.reduceMotion, ScrollAlign.AUTO);
        }
      }
    }
  );

  aboutToAppear(): void {
    this.mounted = true;
    this.pendingText = this.initialText;
    this.seedInitialMeta(this.initialText);
    this.attachController();
    this.loadPreferences();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.outlineAppeared = false;
    this.clearRevealTimer();
    this.clearSearchTimer();
    ++this.webGeneration;
    this.controller?.attach(undefined, this.pendingText);
  }

  private seedInitialMeta(text: string): void {
    this.byteSize = utf8ByteLength(text);
    this.lineCount = text === '' ? 0 : text.split('\n').length;
    if (this.language === 'yaml') {
      this.sections = extractYamlSections(text);
      this.activeSectionIndex = this.sections.length > 0 && this.sections[0].lineIndex === 0 ? 0 : -1;
    } else {
      if (this.sections.length > 0) { this.sections = []; }
      this.activeSectionIndex = -1;
    }
  }

  private clearRevealTimer(): void {
    if (this.revealTimer !== -1) {
      clearTimeout(this.revealTimer);
      this.revealTimer = -1;
    }
  }

  private clearSearchTimer(): void {
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
  }

  private currentFontSize(): number {
    return SOURCE_FONT_SIZES[this.fontIndex] ?? SOURCE_FONT_SIZES[SOURCE_DEFAULT_FONT_INDEX];
  }

  private currentLineHeight(): number {
    return SOURCE_LINE_HEIGHTS[this.fontIndex] ?? SOURCE_LINE_HEIGHTS[SOURCE_DEFAULT_FONT_INDEX];
  }

  private attachController(): void {
    const host: SourceCodeEditorHost = {
      readText: (): Promise<string> => this.readDocument(),
      replaceText: (text: string): Promise<boolean> => this.replaceDocument(text),
      reloadText: (text: string): Promise<boolean> => this.reloadDocument(text)
    };
    this.controller?.attach(host, this.pendingText);
  }

  private async loadPreferences(): Promise<void> {
    try {
      this.settings = await preferences.getPreferences(this.context, { name: SOURCE_PREFS_NAME });
      const font = await this.settings.get('font', SOURCE_DEFAULT_FONT_INDEX) as number;
      const wrap = await this.settings.get('wrap', true) as boolean;
      const lineNums = await this.settings.get('lineNumbers', true) as boolean;
      if (!this.mounted) { return; }
      this.fontIndex = SOURCE_FONT_SIZES[font] !== undefined ? font : SOURCE_DEFAULT_FONT_INDEX;
      this.wrapLines = wrap;
      this.showLineNumbers = lineNums;
      this.updateAppearance();
    } catch (_error) {
      this.settings = undefined;
    }
  }

  private async savePreferences(): Promise<void> {
    try {
      await this.settings?.put('font', this.fontIndex);
      await this.settings?.put('wrap', this.wrapLines);
      await this.settings?.put('lineNumbers', this.showLineNumbers);
      await this.settings?.flush();
    } catch (_error) {
      this.toast($r('app.string.script_err_store'));
    }
  }

  private editorAppearance(): EditorAppearancePayload {
    return {
      dark: this.appStyle.isDark,
      surface: appearanceHex(this.appStyle.palette.cardBackground),
      accent: appearanceHex(this.appStyle.palette.brand),
      divider: appearanceRgba(this.appStyle.palette.divider),
      selectionTonal: appearanceRgba(this.appStyle.palette.selectionTonal),
      font: this.currentFontSize(),
      lineHeight: this.currentLineHeight(),
      wrap: this.wrapLines,
      lineNumbers: this.showLineNumbers,
      chinese: i18n.System.getSystemLanguage().startsWith('zh'),
      language: this.language,
      readOnly: false
    };
  }

  private async openInWeb(text: string, generation: number): Promise<boolean> {
    await this.web.runJavaScriptExt(`window.arkScriptEditor.beginOpen(${JSON.stringify(this.editorAppearance())})`);
    for (let offset = 0; offset < text.length; offset += TRANSFER_CHUNK) {
      if (!this.mounted || generation !== this.webGeneration) { return false; }
      const chunk = text.substring(offset, Math.min(text.length, offset + TRANSFER_CHUNK));
      await this.web.runJavaScriptExt(`window.arkScriptEditor.appendChunk(${JSON.stringify(chunk)})`);
    }
    if (!this.mounted || generation !== this.webGeneration) { return false; }
    const result = await this.web.runJavaScriptExt('window.arkScriptEditor.finishOpen()');
    return result.getBoolean();
  }

  private async startEditor(): Promise<void> {
    if (!this.mounted || this.webStarted) { return; }
    this.webStarted = true;
    this.webPainted = false;
    this.clearRevealTimer();
    const generation = ++this.webGeneration;
    try {
      const opened = await this.openInWeb(this.pendingText, generation);
      if (this.mounted && generation === this.webGeneration) {
        this.ready = opened;
        this.onReadyChange(opened);
        if (opened && !this.webPainted) {
          this.revealTimer = setTimeout((): void => {
            this.revealTimer = -1;
            if (this.mounted && generation === this.webGeneration) { this.webPainted = true; }
          }, 300);
        }
      }
    } catch (_error) {
      if (this.mounted && generation === this.webGeneration) {
        this.loadFailed = true;
        this.onReadyChange(false);
      }
    }
  }

  private async reloadDocument(text: string): Promise<boolean> {
    this.pendingText = text;
    this.seedInitialMeta(text);
    if (!this.mounted || !this.ready) { return false; }
    const generation = ++this.webGeneration;
    try {
      const opened = await this.openInWeb(text, generation);
      if (this.mounted && generation === this.webGeneration) {
        this.undoEnabled = false;
        this.redoEnabled = false;
        this.onDirtyChange(false);
      }
      return opened;
    } catch (_error) {
      return false;
    }
  }

  private async replaceDocument(text: string): Promise<boolean> {
    this.pendingText = text;
    this.seedInitialMeta(text);
    if (!this.mounted || !this.ready) { return false; }
    const generation = this.webGeneration;
    try {
      await this.web.runJavaScriptExt('window.arkScriptEditor.beginReplace()');
      for (let offset = 0; offset < text.length; offset += TRANSFER_CHUNK) {
        if (!this.mounted || generation !== this.webGeneration) { return false; }
        const chunk = text.substring(offset, Math.min(text.length, offset + TRANSFER_CHUNK));
        await this.web.runJavaScriptExt(`window.arkScriptEditor.appendReplaceChunk(${JSON.stringify(chunk)})`);
      }
      if (!this.mounted || generation !== this.webGeneration) { return false; }
      const result = await this.web.runJavaScriptExt('window.arkScriptEditor.finishReplace()');
      return result.getBoolean();
    } catch (_error) {
      return false;
    }
  }

  private unwrapEditorString(wire: string): string {
    const text = wire.startsWith('"') ? JSON.parse(wire) as string : wire;
    if (!text.startsWith(EDITOR_TEXT_PREFIX)) {
      throw new Error('io');
    }
    return text.substring(EDITOR_TEXT_PREFIX.length);
  }

  private unwrapJsonWire(wire: string): string {
    return wire.startsWith('"') ? JSON.parse(wire) as string : wire;
  }

  private async readDocument(): Promise<string> {
    if (!this.ready) { return this.pendingText; }
    const lengthResult = await this.web.runJavaScriptExt('window.arkScriptEditor.length()');
    const total = lengthResult.getNumber();
    if (!Number.isFinite(total) || total <= 0) { return ''; }
    const parts: string[] = [];
    for (let offset = 0; offset < total; offset += TRANSFER_CHUNK) {
      const end = Math.min(total, offset + TRANSFER_CHUNK);
      const result = await this.web.runJavaScriptExt(
        `"${EDITOR_TEXT_PREFIX}" + window.arkScriptEditor.slice(${offset}, ${end})`);
      parts.push(this.unwrapEditorString(result.getString()));
    }
    const full = parts.join('');
    this.pendingText = full;
    return full;
  }

  private async readSelection(): Promise<string> {
    const result = await this.web.runJavaScriptExt(
      `"${EDITOR_TEXT_PREFIX}" + window.arkScriptEditor.selection()`);
    return this.unwrapEditorString(result.getString());
  }

  @Monitor('appStyle.palette', 'appStyle.dark', 'fontIndex', 'wrapLines', 'showLineNumbers')
  updateAppearance(): void {
    if (this.ready) {
      this.web.runJavaScript(`window.arkScriptEditor.appearance(${JSON.stringify(this.editorAppearance())})`)
        .catch((): void => {});
    }
  }

  private toast(message: ResourceStr): void {
    if (this.mounted && this.foreground) {
      this.getUIContext().getPromptAction().showToast({ message: message });
    }
  }

  private command(action: 'undo' | 'redo' | 'selectAll' | 'complete'): void {
    if (this.ready && this.editorEnabled) {
      this.web.runJavaScript(`window.arkScriptEditor.${action}()`).catch((): void => {});
    }
  }

  private jumpToSection(index: number): void {
    if (!this.ready || index < 0 || index >= this.sections.length) { return; }
    this.activeSectionIndex = index;
    const lineIndex = this.sections[index].lineIndex;
    this.web.runJavaScript(`window.arkScriptEditor.scrollToLine(${lineIndex})`).catch((): void => {});
  }

  private applySearchSummary(rawWire: string): void {
    try {
      const summary = JSON.parse(this.unwrapJsonWire(rawWire)) as EditorSearchSummary;
      this.matchTotal = summary.total ?? 0;
      this.matchCurrent = summary.current ?? -1;
      this.matchTruncated = Boolean(summary.truncated);
    } catch (_error) {
      this.matchTotal = 0;
      this.matchCurrent = -1;
      this.matchTruncated = false;
    }
  }

  private scheduleSearch(): void {
    this.clearSearchTimer();
    const trimmed = this.searchQuery.trim();
    if (trimmed === '') {
      this.executeFind('');
      return;
    }
    this.searchTimer = setTimeout((): void => {
      this.searchTimer = -1;
      if (this.mounted) {
        this.executeFind(this.searchQuery.trim());
      }
    }, SEARCH_DEBOUNCE_MS);
  }

  private async executeFind(query: string): Promise<void> {
    this.appliedQuery = query;
    if (!this.ready) { return; }
    try {
      const expr = query === '' ? 'window.arkScriptEditor.clearSearch()' :
        `window.arkScriptEditor.find(${JSON.stringify(query)})`;
      const result = await this.web.runJavaScriptExt(expr);
      if (this.mounted && this.appliedQuery === query) {
        this.applySearchSummary(result.getString());
      }
    } catch (_error) {
      // 忽略已卸载时桥接报错。
    }
  }

  private async stepMatch(delta: number): Promise<void> {
    this.clearInputFocus();
    if (!this.ready || this.matchTotal === 0) { return; }
    try {
      const result = await this.web.runJavaScriptExt(`window.arkScriptEditor.stepMatch(${delta})`);
      if (this.mounted) {
        this.applySearchSummary(result.getString());
      }
    } catch (_error) {}
  }

  private async replaceOne(): Promise<void> {
    if (!this.ready || !this.editorEnabled || this.matchTotal === 0) { return; }
    try {
      const result = await this.web.runJavaScriptExt(
        `window.arkScriptEditor.replaceCurrent(${JSON.stringify(this.replaceQuery)})`);
      if (this.mounted) {
        this.applySearchSummary(result.getString());
      }
    } catch (_error) {}
  }

  private async replaceAllMatches(): Promise<void> {
    if (!this.ready || !this.editorEnabled || this.matchTotal === 0) { return; }
    try {
      const result = await this.web.runJavaScriptExt(
        `window.arkScriptEditor.replaceAll(${JSON.stringify(this.replaceQuery)})`);
      const count = result.getNumber();
      if (this.mounted && count > 0) {
        this.matchTotal = 0;
        this.matchCurrent = -1;
        this.matchTruncated = false;
        this.toast($r('app.string.source_editor_replaced', `${count}`));
      }
    } catch (_error) {}
  }

  private toggleSearch(): void {
    const opening = !this.searchOpen;
    if (this.reduceMotion) {
      this.searchOpen = opening;
      if (!opening) { this.replaceOpen = false; }
    } else {
      this.getUIContext().animateTo({ curve: SETTLE_SPRING }, (): void => {
        this.searchOpen = opening;
        if (!opening) { this.replaceOpen = false; }
      });
    }
    if (!opening) {
      this.clearSearchTimer();
      this.searchQuery = '';
      this.replaceQuery = '';
      this.executeFind('');
      this.clearInputFocus();
    }
  }

  private toggleReplace(): void {
    const opening = !this.replaceOpen;
    if (this.reduceMotion) {
      this.replaceOpen = opening;
    } else {
      this.getUIContext().animateTo({ curve: SETTLE_SPRING }, (): void => {
        this.replaceOpen = opening;
      });
    }
  }

  private focusSearchInput(): void {
    try {
      this.getUIContext().getFocusController().requestFocus(this.searchInputId);
    } catch (_error) {}
  }

  private clearInputFocus(): void {
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (_error) {}
  }

  private async copyText(all: boolean): Promise<void> {
    if (!this.ready || !this.editorEnabled) { return; }
    try {
      const text = all ? await this.readDocument() : await this.readSelection();
      if (text !== '') {
        await pasteboard.getSystemPasteboard().setData(
          pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
        this.toast($r('app.string.copied'));
      }
    } catch (_error) {
      this.toast($r('app.string.err_io'));
    }
  }

  private retryWeb(): void {
    this.webStarted = false;
    this.ready = false;
    this.webPainted = false;
    this.clearRevealTimer();
    this.loadFailed = false;
    this.web = new webview.WebviewController();
  }

  private matchCountSummary(): ResourceStr {
    if (this.matchTotal === 0) {
      return $r('app.string.source_viewer_no_matches');
    }
    const suffix = this.matchTruncated ? '+' : '';
    return `${this.matchCurrent + 1}/${this.matchTotal}${suffix}`;
  }

  @Builder
  ToolBtn($$: EditorToolbarBtn) {
    Button({ type: ButtonType.Circle }) {
      SymbolIcon({
        symbol: $$.icon,
        iconSize: 18,
        iconColor: $$.active === true ? this.appStyle.palette.brand : $r('sys.color.icon_primary')
      })
    }
    .width(36)
    .height(36)
    .padding(0)
    .borderRadius(18)
    .buttonStyle(ButtonStyleMode.NORMAL)
    .systemMaterial(this.appStyle.headerMaterial())
    .backgroundColor($$.active === true ?
      this.appStyle.palette.brandSoft : $r('sys.color.comp_background_tertiary'))
    .accessibilityText($$.label)
    .enabled($$.available)
    .onClick((): void => $$.invoke())
  }

  @Builder
  EditorMenu() {
    Menu() {
      if (this.language !== 'rules') {
        MenuItem({ content: $r('app.string.script_complete'), startIcon: menuIcon($r('sys.symbol.list_bullet')) })
          .onClick((): void => this.command('complete'))
      }
      MenuItem({ content: $r('app.string.added_rules_select_all'), startIcon: menuIcon($r('sys.symbol.checkmark_circle')) })
        .onClick((): void => this.command('selectAll'))
      MenuItem({ content: $r('app.string.script_copy_selection'), startIcon: menuIcon($r('sys.symbol.rectangle_on_rectangle')) })
        .onClick((): void => { this.copyText(false); })
      MenuItem({ content: $r('app.string.yaml_copy_all'), startIcon: menuIcon($r('sys.symbol.rectangle_on_rectangle')) })
        .onClick((): void => { this.copyText(true); })
      MenuItem({
        content: $r('app.string.script_editor_wrap'),
        startIcon: menuIcon($r('sys.symbol.doc_text')),
        symbolEndIcon: headerMenuCheckMark(this.wrapLines, this.appStyle.palette.brand)
      })
        .accessibilitySelected(this.wrapLines)
        .onClick((): void => { this.wrapLines = !this.wrapLines; this.savePreferences(); })
      MenuItem({
        content: $r('app.string.source_viewer_line_numbers'),
        startIcon: menuIcon($r('sys.symbol.list_bullet')),
        symbolEndIcon: headerMenuCheckMark(this.showLineNumbers, this.appStyle.palette.brand)
      })
        .accessibilitySelected(this.showLineNumbers)
        .onClick((): void => { this.showLineNumbers = !this.showLineNumbers; this.savePreferences(); })
      MenuItemGroup({ header: $r('app.string.script_editor_font') }) {
        MenuItem({
          content: $r('app.string.script_font_standard'),
          symbolEndIcon: headerMenuCheckMark(this.fontIndex === 0, this.appStyle.palette.brand)
        })
          .accessibilitySelected(this.fontIndex === 0)
          .onClick((): void => { this.fontIndex = 0; this.savePreferences(); })
        MenuItem({
          content: $r('app.string.script_font_large'),
          symbolEndIcon: headerMenuCheckMark(this.fontIndex === 1, this.appStyle.palette.brand)
        })
          .accessibilitySelected(this.fontIndex === 1)
          .onClick((): void => { this.fontIndex = 1; this.savePreferences(); })
        MenuItem({
          content: $r('app.string.script_font_extra_large'),
          symbolEndIcon: headerMenuCheckMark(this.fontIndex === 2, this.appStyle.palette.brand)
        })
          .accessibilitySelected(this.fontIndex === 2)
          .onClick((): void => { this.fontIndex = 2; this.savePreferences(); })
      }
    }
    .font(HEADER_MENU_FONT)
    .width(HEADER_MENU_WIDTH)
    .radius(HEADER_MENU_RADIUS)
  }

  @Builder
  ActionBar() {
    Row({ space: 6 }) {
      this.ToolBtn({
        icon: $r('sys.symbol.undo'),
        label: $r('app.string.script_undo'),
        available: this.ready && this.undoEnabled && this.editorEnabled,
        invoke: (): void => this.command('undo')
      })
      this.ToolBtn({
        icon: $r('sys.symbol.redo'),
        label: $r('app.string.script_redo'),
        available: this.ready && this.redoEnabled && this.editorEnabled,
        invoke: (): void => this.command('redo')
      })
      if (this.language !== 'rules') {
        this.ToolBtn({
          icon: $r('sys.symbol.list_bullet'),
          label: $r('app.string.script_complete'),
          available: this.ready && this.editorEnabled,
          invoke: (): void => this.command('complete')
        })
      }

      Text($r('app.string.source_viewer_meta', `${this.lineCount}`, formatBytes(this.byteSize)))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12)
        .fontFeature('"tnum" on')
        .fontColor($r('sys.color.font_secondary'))
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      this.ToolBtn({
        icon: $r('sys.symbol.magnifyingglass'),
        label: $r('app.string.source_viewer_search_action'),
        available: this.ready && this.editorEnabled,
        active: this.searchOpen,
        invoke: (): void => this.toggleSearch()
      })

      Button({ type: ButtonType.Circle }) {
        AppGlyph({ name: 'more', iconSize: 18 })
      }
      .width(36)
      .height(36)
      .padding(0)
      .borderRadius(18)
      .buttonStyle(ButtonStyleMode.NORMAL)
      .systemMaterial(this.appStyle.headerMaterial())
      .backgroundColor($r('sys.color.comp_background_tertiary'))
      .accessibilityText($r('app.string.action_more'))
      .enabled(this.ready && this.editorEnabled)
      .bindMenu((): void => this.EditorMenu(), headerMenuOptions(!this.reduceMotion))
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 4, bottom: 8 })
  }

  @Builder
  SearchAndReplaceBar() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Row({ space: 6 }) {
          SymbolIcon({
            symbol: $r('sys.symbol.magnifyingglass'),
            iconSize: 16,
            iconColor: $r('sys.color.font_tertiary')
          })
          TextInput({ text: this.searchQuery, placeholder: $r('app.string.source_viewer_search_hint') })
            .id(this.searchInputId)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(14)
            .placeholderFont({ size: 14, family: this.appStyle.fontFamily })
            .placeholderColor($r('sys.color.font_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .caretColor(this.appStyle.palette.brand)
            .backgroundColor(Color.Transparent)
            .padding(0)
            .borderRadius(0)
            .height(40)
            .layoutWeight(1)
            .enterKeyType(EnterKeyType.Search)
            .onChange((text: string): void => {
              this.searchQuery = text;
              this.scheduleSearch();
            })
            .onSubmit((): void => {
              this.clearInputFocus();
              if (this.searchQuery.trim() !== this.appliedQuery) {
                this.executeFind(this.searchQuery.trim());
              } else {
                this.stepMatch(1);
              }
            })
            .onAppear((): void => {
              setTimeout((): void => { this.focusSearchInput(); }, 0);
            })

          if (this.appliedQuery !== '') {
            Text(this.matchCountSummary())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontWeight(500)
              .fontFeature('"tnum" on')
              .fontColor(this.matchTotal > 0 ? $r('sys.color.font_secondary') : $r('app.color.status_error'))
              .maxLines(1)
          }

          if (this.searchQuery !== '') {
            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
              SymbolIcon({ symbol: $r('sys.symbol.xmark'), iconSize: 13, iconColor: $r('sys.color.font_secondary') })
            }
            .width(26)
            .height(26)
            .padding(0)
            .backgroundColor(this.appStyle.palette.track)
            .accessibilityText($r('app.string.source_viewer_search_clear'))
            .onClick((): void => {
              this.clearSearchTimer();
              this.searchQuery = '';
              this.executeFind('');
              this.focusSearchInput();
            })
          }

          Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            SymbolIcon({
              symbol: $r('sys.symbol.pencil_line'),
              iconSize: 15,
              iconColor: this.replaceOpen ? this.appStyle.palette.brand : $r('sys.color.font_secondary')
            })
          }
          .width(28)
          .height(28)
          .padding(0)
          .backgroundColor(this.replaceOpen ? this.appStyle.palette.brandSoft : Color.Transparent)
          .accessibilityText($r('app.string.source_editor_toggle_replace'))
          .onClick((): void => { this.toggleReplace(); })
        }
        .layoutWeight(1)
        .height(40)
        .padding({ left: 12, right: 6 })
        .borderRadius(20)
        .backgroundColor(this.appStyle.palette.tileBackground)

        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
          SymbolIcon({ symbol: $r('sys.symbol.chevron_up'), iconSize: 16, iconColor: $r('sys.color.font_primary') })
        }
        .width(36)
        .height(36)
        .padding(0)
        .enabled(this.matchTotal > 0)
        .accessibilityText($r('app.string.source_viewer_search_prev'))
        .onClick((): void => { this.stepMatch(-1); })

        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
          SymbolIcon({ symbol: $r('sys.symbol.chevron_down'), iconSize: 16, iconColor: $r('sys.color.font_primary') })
        }
        .width(36)
        .height(36)
        .padding(0)
        .enabled(this.matchTotal > 0)
        .accessibilityText($r('app.string.source_viewer_search_next'))
        .onClick((): void => { this.stepMatch(1); })
      }
      .width('100%')

      if (this.replaceOpen) {
        Row({ space: 8 }) {
          TextInput({ text: this.replaceQuery, placeholder: $r('app.string.source_editor_replace_hint') })
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(14)
            .placeholderFont({ size: 14, family: this.appStyle.fontFamily })
            .placeholderColor($r('sys.color.font_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .caretColor(this.appStyle.palette.brand)
            .backgroundColor(this.appStyle.palette.tileBackground)
            .borderRadius(18)
            .padding({ left: 14, right: 14 })
            .height(36)
            .layoutWeight(1)
            .onChange((text: string): void => { this.replaceQuery = text; })

          Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
            Text($r('app.string.source_editor_replace'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor($r('sys.color.font_primary'))
          }
          .height(36)
          .padding({ left: 12, right: 12 })
          .enabled(this.matchTotal > 0 && this.editorEnabled)
          .onClick((): void => { this.replaceOne(); })

          Button({ type: ButtonType.Capsule }) {
            Text($r('app.string.source_editor_replace_all'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor(this.appStyle.palette.onBrand)
          }
          .height(36)
          .padding({ left: 12, right: 12 })
          .backgroundColor(this.appStyle.palette.brand)
          .enabled(this.matchTotal > 0 && this.editorEnabled)
          .onClick((): void => { this.replaceAllMatches(); })
        }
        .width('100%')
        .transition(sectionTransition(!this.reduceMotion))
      }
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 10 })
  }

  @Builder
  OutlineBar() {
    List({ space: 6, scroller: this.outlineScroller }) {
      ForEach(this.sections, (section: YamlSection, index: number) => {
        ListItem() {
          Button({ type: ButtonType.Capsule, stateEffect: true }) {
            Text(section.key)
              .fontFamily('monospace')
              .fontSize(12)
              .fontWeight(600)
              .fontColor(this.activeSectionIndex === index ?
                this.appStyle.palette.onBrand : $r('sys.color.font_secondary'))
              .maxLines(1)
          }
          .height(30)
          .padding({ left: 11, right: 11 })
          .backgroundColor(this.activeSectionIndex === index ?
            this.appStyle.palette.brand : this.appStyle.palette.cardBackground)
          .clickEffect(pressEffect(!this.reduceMotion))
          .enabled(this.ready)
          .onClick((): void => { this.jumpToSection(index); })
        }
      }, (section: YamlSection, index: number): string => `${index}:${section.key}`)
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(20) })
    .contentStartOffset(PAGE_GUTTER)
    .contentEndOffset(PAGE_GUTTER)
    .width('100%')
    .height(32)
    .margin({ bottom: 10 })
    .onAppear((): void => { this.outlineAppeared = true; })
    .onDisAppear((): void => { this.outlineAppeared = false; })
  }

  build() {
    Column() {
      if (!this.loadFailed) {
        this.ActionBar()

        if (this.searchOpen) {
          Column() {
            this.SearchAndReplaceBar()
          }
          .width('100%')
          .transition(sectionTransition(!this.reduceMotion))
        }

        if (this.language === 'yaml' && this.sections.length > 0) {
          this.OutlineBar()
        }

        Column() {
          Stack() {
            Web({ src: $rawfile('script-editor/index.html'), controller: this.web })
              .width('100%')
              .height('100%')
              .enabled(this.editorEnabled)
              .backgroundColor(this.appStyle.palette.cardBackground)
              .darkMode(this.appStyle.isDark ? WebDarkMode.On : WebDarkMode.Off)
              .javaScriptAccess(true)
              .fileAccess(false)
              .domStorageAccess(false)
              .blockNetwork(true)
              .mixedMode(MixedMode.None)
              .javaScriptProxy({
                object: this.bridge,
                name: 'ArkEditorStatus',
                methodList: ['changed', 'painted', 'meta', 'scrollLine'],
                controller: this.web
              })
              .onLoadIntercept((event: OnLoadInterceptEvent): boolean => event.data.isMainFrame() &&
                !event.data.getRequestUrl().endsWith('/script-editor/index.html'))
              .onPageEnd((): void => { this.startEditor(); })
              .onErrorReceive((event: OnErrorReceiveEvent): void => {
                if (event.request.isMainFrame()) {
                  this.loadFailed = true;
                  this.onReadyChange(false);
                }
              })

            // 遮蔽 ArkWeb 首次绘制前的默认底色，避免入场闪烁。
            if (!this.ready || !this.webPainted) {
              Column() {
                LoadingProgress().width(28).height(28).color(this.appStyle.palette.brand)
              }
              .width('100%')
              .height('100%')
              .justifyContent(FlexAlign.Center)
              .backgroundColor(this.appStyle.palette.cardBackground)
              .hitTestBehavior(HitTestMode.None)
            }
          }
          .width('100%')
          .height('100%')
          .borderRadius(SHEET_CARD_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .border({ width: 0.5, color: this.appStyle.palette.divider })
          .clip(true)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 16 })
      } else {
        Column({ space: 12 }) {
          Text(this.language === 'javascript' ?
            $r('app.string.script_editor_failed') : $r('app.string.yaml_editor_failed'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(15)
            .fontColor($r('sys.color.font_secondary'))
          Button($r('app.string.action_retry'))
            .fontFamily(this.appStyle.fontFamily)
            .onClick((): void => this.retryWeb())
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding(PAGE_GUTTER)
      }
    }
    .width('100%')
    .layoutWeight(1)
  }
}
