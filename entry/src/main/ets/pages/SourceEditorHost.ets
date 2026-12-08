import { common, Want } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { SourceCodeWebView, SourceCodeWebViewController } from '../components/SourceCodeWebView';
import { readText, writeTextAsync } from '../shared/Files';
import {
  clearSourceEditorProcess, isSafeSessionFile, rememberSourceEditorProcess, SOURCE_EDITOR_PARAM_DIR,
  SOURCE_EDITOR_PARAM_SESSION, SOURCE_EDITOR_PARAM_SOCKET, SOURCE_EDITOR_PARAM_TOKEN, SourceEditorAppearance,
  SourceEditorHostMessage, SourceEditorInitConfig, SourceEditorIpcClient
} from '../shared/SourceEditorBridge';

const DEFAULT_APPEARANCE: SourceEditorAppearance = {
  dark: false,
  surface: '#FFFFFF',
  accent: '#0A59F7',
  divider: 'rgba(0, 0, 0, 0.080)',
  selectionTonal: 'rgba(10, 89, 247, 0.140)',
  font: 13.5,
  lineHeight: 21,
  wrap: true,
  lineNumbers: true,
  chinese: true,
  language: 'yaml',
  readOnly: false
};

export function sourceEditorHostStorage(want: Want): LocalStorage {
  const storage = new LocalStorage();
  storage.setOrCreate(SOURCE_EDITOR_PARAM_SESSION, String(want.parameters?.[SOURCE_EDITOR_PARAM_SESSION] ?? ''));
  storage.setOrCreate(SOURCE_EDITOR_PARAM_SOCKET, String(want.parameters?.[SOURCE_EDITOR_PARAM_SOCKET] ?? ''));
  storage.setOrCreate(SOURCE_EDITOR_PARAM_DIR, String(want.parameters?.[SOURCE_EDITOR_PARAM_DIR] ?? ''));
  storage.setOrCreate(SOURCE_EDITOR_PARAM_TOKEN, String(want.parameters?.[SOURCE_EDITOR_PARAM_TOKEN] ?? ''));
  return storage;
}

export function rememberSourceEditorHostProcess(context: common.Context): Promise<void> {
  return rememberSourceEditorProcess(context);
}

export function clearSourceEditorHostProcess(filesDir: string): Promise<void> {
  return clearSourceEditorProcess(filesDir);
}

@Entry
@ComponentV2
struct SourceEditorHost {
  @Local private loaded: boolean = false;
  @Local private initialText: string = '';
  @Local private appearance: SourceEditorAppearance = DEFAULT_APPEARANCE;
  @Local private editorEnabled: boolean = true;

  private readonly webController: SourceCodeWebViewController = new SourceCodeWebViewController();
  private client?: SourceEditorIpcClient;
  private sessionDir: string = '';
  private mounted: boolean = false;

  aboutToAppear(): void {
    this.mounted = true;
    this.bootstrap().catch((): void => {
      this.client?.send({ kind: 'failed' });
    });
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.client?.close();
    this.client = undefined;
  }

  private async bootstrap(): Promise<void> {
    const storage = this.getUIContext().getSharedLocalStorage();
    const socketPath = storage?.get<string>(SOURCE_EDITOR_PARAM_SOCKET) ?? '';
    const sessionDir = storage?.get<string>(SOURCE_EDITOR_PARAM_DIR) ?? '';
    const token = storage?.get<string>(SOURCE_EDITOR_PARAM_TOKEN) ?? '';
    const context = this.getUIContext().getHostContext() as common.Context;
    if (socketPath === '' || sessionDir === '' || token === '' ||
      !socketPath.startsWith(`${context.cacheDir}/`) || socketPath.includes('..') ||
      !sessionDir.startsWith(`${context.cacheDir}/`) || sessionDir.includes('..')) {
      return;
    }
    this.sessionDir = sessionDir;

    const client = new SourceEditorIpcClient(
      socketPath,
      token,
      (message: SourceEditorHostMessage): void => {
        this.handleHostMessage(message).catch((): void => {});
      },
      (): void => {
        if (this.mounted) {
          this.loaded = false;
        }
      }
    );
    this.client = client;

    const initRaw = await readText(`${sessionDir}/init.json`);
    const initialText = await readText(`${sessionDir}/initial.txt`);
    if (!this.mounted || initRaw === undefined) {
      return;
    }
    const initConfig = JSON.parse(initRaw) as SourceEditorInitConfig;
    await client.connect();
    if (!this.mounted) {
      return;
    }
    this.appearance = initConfig.appearance;
    this.editorEnabled = initConfig.enabled;
    this.initialText = initialText ?? '';
    this.loaded = true;
  }

  private async handleHostMessage(message: SourceEditorHostMessage): Promise<void> {
    if (!this.mounted) {
      return;
    }
    if (message.kind === 'appearance' && message.appearance !== undefined) {
      this.appearance = message.appearance;
      this.webController.applyAppearance(message.appearance);
      return;
    }
    if (message.kind === 'enabled' && message.enabled !== undefined) {
      this.editorEnabled = message.enabled;
      return;
    }
    if (message.kind === 'command' && message.action !== undefined) {
      this.webController.command(message.action);
      return;
    }
    if (message.kind === 'scrollToLine' && message.lineIndex !== undefined) {
      this.webController.scrollToLine(message.lineIndex);
      return;
    }
    if (message.kind === 'close') {
      this.loaded = false;
      this.client?.close();
      return;
    }
    const id = message.id;
    if (id === undefined) {
      return;
    }
    try {
      if (message.kind === 'find') {
        const summary = await this.webController.find(message.query ?? '');
        this.client?.send({ kind: 'reply', id: id, ok: true, summary: summary });
        return;
      }
      if (message.kind === 'stepMatch') {
        const summary = await this.webController.stepMatch(message.delta ?? 1);
        this.client?.send({ kind: 'reply', id: id, ok: true, summary: summary });
        return;
      }
      if (message.kind === 'replaceCurrent') {
        const summary = await this.webController.replaceCurrent(message.value ?? '');
        this.client?.send({ kind: 'reply', id: id, ok: true, summary: summary });
        return;
      }
      if (message.kind === 'replaceAll') {
        const count = await this.webController.replaceAll(message.value ?? '');
        this.client?.send({ kind: 'reply', id: id, ok: true, count: count });
        return;
      }
      if (message.kind === 'readText' && message.file !== undefined && isSafeSessionFile(this.sessionDir, message.file)) {
        const text = await this.webController.readText();
        await writeTextAsync(message.file, text);
        this.client?.send({ kind: 'reply', id: id, ok: true });
        return;
      }
      if (message.kind === 'readSelection' && message.file !== undefined &&
        isSafeSessionFile(this.sessionDir, message.file)) {
        const text = await this.webController.readSelection();
        await writeTextAsync(message.file, text);
        this.client?.send({ kind: 'reply', id: id, ok: true });
        return;
      }
      if ((message.kind === 'replaceText' || message.kind === 'reloadText') &&
        message.file !== undefined && isSafeSessionFile(this.sessionDir, message.file)) {
        const text = await readText(message.file) ?? '';
        try {
          await fs.unlink(message.file);
        } catch (_error) {}
        const ok = message.kind === 'replaceText' ?
          await this.webController.replaceText(text) : await this.webController.reloadText(text);
        this.client?.send({ kind: 'reply', id: id, ok: ok });
        return;
      }
      this.client?.send({ kind: 'reply', id: id, ok: false });
    } catch (_error) {
      this.client?.send({ kind: 'reply', id: id, ok: false });
    }
  }

  build() {
    Column() {
      if (this.loaded) {
        SourceCodeWebView({
          initialText: this.initialText,
          appearance: this.appearance,
          editorEnabled: this.editorEnabled,
          controller: this.webController,
          onReadyChange: (ready: boolean): void => {
            this.client?.send({ kind: 'ready', ready: ready });
          },
          onPainted: (): void => {
            this.client?.send({ kind: 'painted' });
          },
          onLoadFailed: (): void => {
            this.client?.send({ kind: 'failed' });
          },
          onChanged: (dirty: boolean, undo: boolean, redo: boolean): void => {
            this.client?.send({ kind: 'changed', dirty: dirty, undo: undo, redo: redo });
          },
          onMeta: (lines: number, bytes: number, sectionsJson: string): void => {
            this.client?.send({ kind: 'meta', lines: lines, bytes: bytes, sectionsJson: sectionsJson });
          },
          onScrollLine: (lineIndex: number): void => {
            this.client?.send({ kind: 'scrollLine', lineIndex: lineIndex });
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.appearance.surface)
  }
}
