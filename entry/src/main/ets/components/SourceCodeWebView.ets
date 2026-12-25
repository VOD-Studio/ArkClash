import lazy { webview } from '@kit.ArkWeb';
import {
  SourceEditorAppearance, SourceEditorCommandAction, SourceEditorSearchSummary
} from '../shared/SourceEditorBridge';

const EDITOR_TEXT_PREFIX = 'arkclash-src:';
const TRANSFER_CHUNK = 131072;

export interface SourceCodeWebViewHost {
  readText: () => Promise<string>;
  readSelection: () => Promise<string>;
  replaceText: (text: string) => Promise<boolean>;
  reloadText: (text: string) => Promise<boolean>;
  applyAppearance: (appearance: SourceEditorAppearance) => void;
  command: (action: SourceEditorCommandAction) => void;
  scrollToLine: (lineIndex: number) => void;
  find: (query: string) => Promise<SourceEditorSearchSummary>;
  stepMatch: (delta: number) => Promise<SourceEditorSearchSummary>;
  replaceCurrent: (value: string) => Promise<SourceEditorSearchSummary>;
  replaceAll: (value: string) => Promise<number>;
}

export class SourceCodeWebViewController {
  private host: SourceCodeWebViewHost | undefined = undefined;

  attach(host: SourceCodeWebViewHost | undefined): void {
    this.host = host;
  }

  async readText(): Promise<string> {
    if (this.host === undefined) {
      throw new Error('editor_not_attached');
    }
    return await this.host.readText();
  }

  async readSelection(): Promise<string> {
    if (this.host === undefined) {
      return '';
    }
    return await this.host.readSelection();
  }

  async replaceText(text: string): Promise<boolean> {
    if (this.host === undefined) {
      return false;
    }
    return await this.host.replaceText(text);
  }

  async reloadText(text: string): Promise<boolean> {
    if (this.host === undefined) {
      return false;
    }
    return await this.host.reloadText(text);
  }

  applyAppearance(appearance: SourceEditorAppearance): void {
    this.host?.applyAppearance(appearance);
  }

  command(action: SourceEditorCommandAction): void {
    this.host?.command(action);
  }

  scrollToLine(lineIndex: number): void {
    this.host?.scrollToLine(lineIndex);
  }

  async find(query: string): Promise<SourceEditorSearchSummary> {
    if (this.host === undefined) {
      return { total: 0, current: -1, truncated: false };
    }
    return await this.host.find(query);
  }

  async stepMatch(delta: number): Promise<SourceEditorSearchSummary> {
    if (this.host === undefined) {
      return { total: 0, current: -1, truncated: false };
    }
    return await this.host.stepMatch(delta);
  }

  async replaceCurrent(value: string): Promise<SourceEditorSearchSummary> {
    if (this.host === undefined) {
      return { total: 0, current: -1, truncated: false };
    }
    return await this.host.replaceCurrent(value);
  }

  async replaceAll(value: string): Promise<number> {
    if (this.host === undefined) {
      return 0;
    }
    return await this.host.replaceAll(value);
  }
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

/** 独立封装的 ArkWeb CodeMirror 编辑器视图；只在挂载该组件时才构造 WebviewController。 */
@ComponentV2
export struct SourceCodeWebView {
  @Param initialText: string = '';
  @Param @Require appearance: SourceEditorAppearance;
  @Param editorEnabled: boolean = true;
  @Param controller: SourceCodeWebViewController | undefined = undefined;
  @Event onReadyChange: (ready: boolean) => void = (_ready: boolean): void => {};
  @Event onPainted: () => void = (): void => {};
  @Event onLoadFailed: () => void = (): void => {};
  @Event onChanged: (dirty: boolean, undo: boolean, redo: boolean) => void =
    (_dirty: boolean, _undo: boolean, _redo: boolean): void => {};
  @Event onMeta: (lines: number, bytes: number, sectionsJson: string) => void =
    (_lines: number, _bytes: number, _sectionsJson: string): void => {};
  @Event onScrollLine: (lineIndex: number) => void = (_lineIndex: number): void => {};

  private web: webview.WebviewController = new webview.WebviewController();
  private mounted: boolean = false;
  private ready: boolean = false;
  private webStarted: boolean = false;
  private webPainted: boolean = false;
  private webGeneration: number = 0;
  private revealTimer: number = -1;
  private currentAppearance: SourceEditorAppearance | undefined = undefined;
  private pendingText: string = '';

  private readonly bridge: SourceEditorStatusBridge = new SourceEditorStatusBridge(
    (dirty: boolean, undo: boolean, redo: boolean): void => {
      if (!this.mounted) { return; }
      this.onChanged(dirty, undo, redo);
    },
    (): void => {
      if (!this.mounted) { return; }
      this.clearRevealTimer();
      this.webPainted = true;
      this.onPainted();
    },
    (lines: number, bytes: number, sectionsJson: string): void => {
      if (!this.mounted) { return; }
      this.onMeta(lines, bytes, sectionsJson);
    },
    (lineIndex: number): void => {
      if (!this.mounted) { return; }
      this.onScrollLine(lineIndex);
    }
  );

  aboutToAppear(): void {
    this.mounted = true;
    this.pendingText = this.initialText;
    this.currentAppearance = this.appearance;
    try {
      webview.WebviewController.setWebDestroyMode(webview.WebDestroyMode.FAST_MODE);
    } catch (_error) {}
    this.attachHost();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.clearRevealTimer();
    ++this.webGeneration;
    this.controller?.attach(undefined);
    // 解除 JS 桥引用并主动释放渲染进程与 ArkWeb 缓存，降低同进程回退时的内存滞留。
    try {
      this.web.deleteJavaScriptRegister('ArkEditorStatus');
    } catch (_error) {}
    try {
      this.web.removeCache(true);
      this.web.clearHistory();
    } catch (_error) {}
    try {
      this.web.loadUrl('about:blank');
    } catch (_error) {}
    try {
      this.web.terminateRenderProcess();
    } catch (_error) {}
    try {
      webview.WebviewController.trimMemoryByPressureLevel(
        webview.PressureLevel.MEMORY_PRESSURE_LEVEL_CRITICAL
      );
    } catch (_error) {}
  }

  @Monitor('appearance')
  onAppearancePropChanged(): void {
    this.applyAppearance(this.appearance);
  }

  private clearRevealTimer(): void {
    if (this.revealTimer !== -1) {
      clearTimeout(this.revealTimer);
      this.revealTimer = -1;
    }
  }

  private attachHost(): void {
    const host: SourceCodeWebViewHost = {
      readText: (): Promise<string> => this.readDocument(),
      readSelection: (): Promise<string> => this.readSelection(),
      replaceText: (text: string): Promise<boolean> => this.replaceDocument(text),
      reloadText: (text: string): Promise<boolean> => this.reloadDocument(text),
      applyAppearance: (appearance: SourceEditorAppearance): void => this.applyAppearance(appearance),
      command: (action: SourceEditorCommandAction): void => this.command(action),
      scrollToLine: (lineIndex: number): void => this.scrollToLine(lineIndex),
      find: (query: string): Promise<SourceEditorSearchSummary> => this.executeFind(query),
      stepMatch: (delta: number): Promise<SourceEditorSearchSummary> => this.stepMatch(delta),
      replaceCurrent: (value: string): Promise<SourceEditorSearchSummary> => this.replaceCurrent(value),
      replaceAll: (value: string): Promise<number> => this.replaceAll(value)
    };
    this.controller?.attach(host);
  }

  private activeAppearance(): SourceEditorAppearance {
    return this.currentAppearance ?? this.appearance;
  }

  private applyAppearance(appearance: SourceEditorAppearance): void {
    this.currentAppearance = appearance;
    if (this.ready && this.mounted) {
      this.web.runJavaScript(`window.arkScriptEditor.appearance(${JSON.stringify(appearance)})`)
        .catch((): void => {});
    }
  }

  private async openInWeb(text: string, generation: number): Promise<boolean> {
    await this.web.runJavaScriptExt(`window.arkScriptEditor.beginOpen(${JSON.stringify(this.activeAppearance())})`);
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
            if (this.mounted && generation === this.webGeneration && !this.webPainted) {
              this.webPainted = true;
              this.onPainted();
            }
          }, 300);
        }
      }
    } catch (_error) {
      if (this.mounted && generation === this.webGeneration) {
        this.ready = false;
        this.onReadyChange(false);
        this.onLoadFailed();
      }
    }
  }

  private async reloadDocument(text: string): Promise<boolean> {
    this.pendingText = text;
    if (!this.mounted || !this.ready) { return false; }
    const generation = ++this.webGeneration;
    try {
      const opened = await this.openInWeb(text, generation);
      if (this.mounted && generation === this.webGeneration) {
        this.onChanged(false, false, false);
      }
      return opened;
    } catch (_error) {
      return false;
    }
  }

  private async replaceDocument(text: string): Promise<boolean> {
    this.pendingText = text;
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

  private parseSearchSummary(rawWire: string): SourceEditorSearchSummary {
    try {
      const unwrapped = rawWire.startsWith('"') ? JSON.parse(rawWire) as string : rawWire;
      const summary = JSON.parse(unwrapped) as SourceEditorSearchSummary;
      return {
        total: summary.total ?? 0,
        current: summary.current ?? -1,
        truncated: Boolean(summary.truncated)
      };
    } catch (_error) {
      return { total: 0, current: -1, truncated: false };
    }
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
    if (!this.ready) { return ''; }
    const result = await this.web.runJavaScriptExt(
      `"${EDITOR_TEXT_PREFIX}" + window.arkScriptEditor.selection()`);
    return this.unwrapEditorString(result.getString());
  }

  private command(action: SourceEditorCommandAction): void {
    if (this.ready && this.editorEnabled) {
      this.web.runJavaScript(`window.arkScriptEditor.${action}()`).catch((): void => {});
    }
  }

  private scrollToLine(lineIndex: number): void {
    if (this.ready) {
      this.web.runJavaScript(`window.arkScriptEditor.scrollToLine(${lineIndex})`).catch((): void => {});
    }
  }

  private async executeFind(query: string): Promise<SourceEditorSearchSummary> {
    if (!this.ready) { return { total: 0, current: -1, truncated: false }; }
    const expr = query === '' ? 'window.arkScriptEditor.clearSearch()' :
      `window.arkScriptEditor.find(${JSON.stringify(query)})`;
    const result = await this.web.runJavaScriptExt(expr);
    return this.parseSearchSummary(result.getString());
  }

  private async stepMatch(delta: number): Promise<SourceEditorSearchSummary> {
    if (!this.ready) { return { total: 0, current: -1, truncated: false }; }
    const result = await this.web.runJavaScriptExt(`window.arkScriptEditor.stepMatch(${delta})`);
    return this.parseSearchSummary(result.getString());
  }

  private async replaceCurrent(value: string): Promise<SourceEditorSearchSummary> {
    if (!this.ready || !this.editorEnabled) { return { total: 0, current: -1, truncated: false }; }
    const result = await this.web.runJavaScriptExt(
      `window.arkScriptEditor.replaceCurrent(${JSON.stringify(value)})`);
    return this.parseSearchSummary(result.getString());
  }

  private async replaceAll(value: string): Promise<number> {
    if (!this.ready || !this.editorEnabled) { return 0; }
    const result = await this.web.runJavaScriptExt(
      `window.arkScriptEditor.replaceAll(${JSON.stringify(value)})`);
    const count = result.getNumber();
    return Number.isFinite(count) ? count : 0;
  }

  build() {
    Web({ src: $rawfile('script-editor/index.html'), controller: this.web })
      .width('100%')
      .height('100%')
      .enabled(this.editorEnabled)
      .backgroundColor(this.appearance.surface)
      .darkMode(this.appearance.dark ? WebDarkMode.On : WebDarkMode.Off)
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
          this.ready = false;
          this.onReadyChange(false);
          this.onLoadFailed();
        }
      })
  }
}
