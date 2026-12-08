import { abilityManager, appManager, common } from '@kit.AbilityKit';
import { process, util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { socket } from '@kit.NetworkKit';
import { readText, writeTextAsync } from './Files';
import { SOURCE_EDITOR_PROCESS_FILE } from './Runtime';

export const SOURCE_EDITOR_ABILITY_NAME = 'SourceEditorExtensionAbility';
export const SOURCE_EDITOR_PARAM_SESSION = 'arkclashEditorSession';
export const SOURCE_EDITOR_PARAM_SOCKET = 'arkclashEditorSocket';
export const SOURCE_EDITOR_PARAM_DIR = 'arkclashEditorDir';
export const SOURCE_EDITOR_PARAM_TOKEN = 'arkclashEditorToken';

export type SourceEditorLanguage = 'yaml' | 'javascript' | 'rules';
export type SourceEditorCommandAction = 'undo' | 'redo' | 'selectAll' | 'complete';

export interface SourceEditorAppearance {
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
  language: SourceEditorLanguage;
  readOnly: boolean;
}

export interface SourceEditorSearchSummary {
  total: number;
  current: number;
  truncated: boolean;
}

export interface SourceEditorInitConfig {
  appearance: SourceEditorAppearance;
  enabled: boolean;
}

export interface SourceEditorHostMessage {
  kind: string;
  id?: number;
  token?: string;
  appearance?: SourceEditorAppearance;
  enabled?: boolean;
  action?: SourceEditorCommandAction;
  lineIndex?: number;
  query?: string;
  delta?: number;
  value?: string;
  file?: string;
}

export interface SourceEditorWorkerMessage {
  kind: string;
  id?: number;
  token?: string;
  ready?: boolean;
  dirty?: boolean;
  undo?: boolean;
  redo?: boolean;
  lines?: number;
  bytes?: number;
  sectionsJson?: string;
  lineIndex?: number;
  ok?: boolean;
  summary?: SourceEditorSearchSummary;
  count?: number;
}

export interface SourceEditorSessionFiles {
  sessionId: string;
  token: string;
  sessionDir: string;
  socketPath: string;
  initialFile: string;
  initFile: string;
}

interface SourceEditorProcessIdentity {
  pid: number;
  name: string;
}

interface PendingIpcRequest {
  resolve: (message: SourceEditorWorkerMessage) => void;
  reject: (error: Error) => void;
  timer: number;
}

const SESSION_ROOT_NAME = 'se';
const SOCKET_PREFIX = 'se_';
const SOCKET_SUFFIX = '.sock';
const STALE_SESSION_MS = 60 * 60 * 1000;
const IPC_REQUEST_TIMEOUT_MS = 10000;
const CLIENT_CONNECT_RETRY_LIMIT = 20;
const CLIENT_CONNECT_RETRY_DELAY_MS = 30;

let sessionSeq = 0;
let editorProcessRecorded = false;

function randomTag(): string {
  const part = Math.floor(Math.random() * 0x100000000).toString(36);
  return `${Date.now().toString(36)}${part}`;
}

export function isEmbeddedSourceEditorSupported(): boolean {
  try {
    return abilityManager.isEmbeddedUIExtensionSupported();
  } catch (_error) {
    return false;
  }
}

export async function rememberSourceEditorProcess(context: common.Context): Promise<void> {
  if (editorProcessRecorded) {
    return;
  }
  const processes = await appManager.getRunningProcessInformation();
  const self = processes.find((info: appManager.ProcessInformation): boolean => info.pid === process.pid);
  if (self !== undefined && self.processName !== '' && self.processName !== context.applicationInfo.name) {
    const identity: SourceEditorProcessIdentity = { pid: self.pid, name: self.processName };
    await writeTextAsync(`${context.filesDir}/${SOURCE_EDITOR_PROCESS_FILE}`, JSON.stringify(identity));
    editorProcessRecorded = true;
  }
}

export async function clearSourceEditorProcess(filesDir: string): Promise<void> {
  const path = `${filesDir}/${SOURCE_EDITOR_PROCESS_FILE}`;
  try {
    const text = await readText(path);
    if (text === undefined) {
      return;
    }
    const identity = JSON.parse(text) as SourceEditorProcessIdentity;
    if (identity.pid === process.pid) {
      await fs.unlink(path);
    }
  } catch (_error) {
    // 清理标记失败不影响进程退出。
  } finally {
    editorProcessRecorded = false;
  }
}

async function ensureDir(path: string): Promise<void> {
  try {
    await fs.mkdir(path);
  } catch (_error) {
    // 目录已存在时忽略。
  }
}

async function removeFileQuiet(path: string): Promise<void> {
  try {
    await fs.unlink(path);
  } catch (_error) {
    // 文件不存在时忽略。
  }
}

async function removeSessionDirQuiet(dir: string): Promise<void> {
  try {
    const entries = await fs.listFile(dir);
    for (const name of entries) {
      await removeFileQuiet(`${dir}/${name}`);
    }
  } catch (_error) {
    // 目录可能尚未创建。
  }
  try {
    await fs.rmdir(dir);
  } catch (_error) {
    // 目录已删除时忽略。
  }
}

export async function createSourceEditorSession(
  cacheDir: string,
  initialText: string,
  init: SourceEditorInitConfig
): Promise<SourceEditorSessionFiles> {
  const rootDir = `${cacheDir}/${SESSION_ROOT_NAME}`;
  await ensureDir(rootDir);
  const id = `${(++sessionSeq).toString(36)}_${Date.now().toString(36).slice(-5)}`;
  const sessionDir = `${rootDir}/${id}`;
  await ensureDir(sessionDir);
  const initialFile = `${sessionDir}/initial.txt`;
  const initFile = `${sessionDir}/init.json`;
  const socketPath = `${cacheDir}/${SOCKET_PREFIX}${id}${SOCKET_SUFFIX}`;
  await Promise.all<void>([
    writeTextAsync(initialFile, initialText),
    writeTextAsync(initFile, JSON.stringify(init))
  ]);
  return {
    sessionId: id,
    token: `${randomTag()}_${randomTag()}`,
    sessionDir: sessionDir,
    socketPath: socketPath,
    initialFile: initialFile,
    initFile: initFile
  };
}

export async function cleanupSourceEditorSession(session: SourceEditorSessionFiles): Promise<void> {
  await Promise.all<void>([
    removeFileQuiet(session.socketPath),
    removeSessionDirQuiet(session.sessionDir)
  ]);
}

export async function sweepStaleSourceEditorSessions(cacheDir: string): Promise<void> {
  const now = Date.now();
  try {
    const cacheEntries = await fs.listFile(cacheDir);
    for (const name of cacheEntries) {
      if (!name.startsWith(SOCKET_PREFIX) || !name.endsWith(SOCKET_SUFFIX)) {
        continue;
      }
      const path = `${cacheDir}/${name}`;
      try {
        const stat = await fs.stat(path);
        if (now - stat.mtime * 1000 > STALE_SESSION_MS) {
          await removeFileQuiet(path);
        }
      } catch (_error) {}
    }
  } catch (_error) {}
  const rootDir = `${cacheDir}/${SESSION_ROOT_NAME}`;
  try {
    const sessionDirs = await fs.listFile(rootDir);
    for (const name of sessionDirs) {
      const dir = `${rootDir}/${name}`;
      try {
        const stat = await fs.stat(dir);
        if (now - stat.mtime * 1000 > STALE_SESSION_MS) {
          await removeSessionDirQuiet(dir);
        }
      } catch (_error) {}
    }
  } catch (_error) {}
}

export function isSafeSessionFile(sessionDir: string, file: string): boolean {
  return sessionDir !== '' && file.startsWith(`${sessionDir}/`) && !file.includes('..');
}

export class JsonLineDecoder {
  private readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  private pending: string = '';

  push(buffer: ArrayBuffer, size: number): string[] {
    if (size <= 0) {
      return [];
    }
    const bytes = new Uint8Array(buffer, 0, Math.min(size, buffer.byteLength));
    this.pending += this.decoder.decodeToString(bytes, { stream: true });
    const lines: string[] = [];
    let newlineIndex = this.pending.indexOf('\n');
    while (newlineIndex >= 0) {
      const line = this.pending.substring(0, newlineIndex).trim();
      this.pending = this.pending.substring(newlineIndex + 1);
      if (line !== '') {
        lines.push(line);
      }
      newlineIndex = this.pending.indexOf('\n');
    }
    return lines;
  }
}

export class SourceEditorIpcServer {
  private readonly socketPath: string;
  private readonly token: string;
  private readonly onEvent: (message: SourceEditorWorkerMessage) => void;
  private readonly onDisconnect: () => void;
  private server?: socket.LocalSocketServer;
  private client?: socket.LocalSocketConnection;
  private authenticated: boolean = false;
  private closed: boolean = false;
  private requestSeq: number = 0;
  private readonly queued: SourceEditorHostMessage[] = [];
  private readonly pending: Map<number, PendingIpcRequest> = new Map<number, PendingIpcRequest>();
  private readonly decoder: JsonLineDecoder = new JsonLineDecoder();

  constructor(
    socketPath: string,
    token: string,
    onEvent: (message: SourceEditorWorkerMessage) => void,
    onDisconnect: () => void
  ) {
    this.socketPath = socketPath;
    this.token = token;
    this.onEvent = onEvent;
    this.onDisconnect = onDisconnect;
  }

  async start(): Promise<void> {
    await removeFileQuiet(this.socketPath);
    const server = socket.constructLocalSocketServerInstance();
    this.server = server;
    await server.listen({ address: this.socketPath });
    if (this.closed) {
      server.close().catch((): void => {});
      return;
    }
    server.on('connect', (connection: socket.LocalSocketConnection): void => {
      if (this.closed || this.client !== undefined) {
        connection.close().catch((): void => {});
        return;
      }
      this.attachClient(connection);
    });
    server.on('error', (_err: BusinessError): void => {
      if (!this.closed) {
        this.onDisconnect();
      }
    });
  }

  send(message: SourceEditorHostMessage): void {
    if (this.closed) {
      return;
    }
    if (!this.authenticated || this.client === undefined) {
      this.queued.push(message);
      return;
    }
    const line = `${JSON.stringify(message)}\n`;
    this.client.send({ data: line, encoding: 'utf-8' }).catch((): void => {});
  }

  request(message: SourceEditorHostMessage): Promise<SourceEditorWorkerMessage> {
    if (this.closed) {
      return Promise.reject(new Error('editor_ipc_closed'));
    }
    const id = ++this.requestSeq;
    message.id = id;
    return new Promise<SourceEditorWorkerMessage>(
      (resolve: (value: SourceEditorWorkerMessage) => void, reject: (reason: Error) => void): void => {
        const timer = setTimeout((): void => {
          this.pending.delete(id);
          reject(new Error('editor_ipc_timeout'));
        }, IPC_REQUEST_TIMEOUT_MS);
        this.pending.set(id, { resolve: resolve, reject: reject, timer: timer });
        this.send(message);
      }
    );
  }

  close(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    this.queued.length = 0;
    this.rejectPending(new Error('editor_ipc_closed'));
    const client = this.client;
    this.client = undefined;
    this.authenticated = false;
    if (client !== undefined) {
      try {
        client.off('message');
        client.off('close');
        client.off('error');
      } catch (_error) {}
      client.close().catch((): void => {});
    }
    const server = this.server;
    this.server = undefined;
    if (server !== undefined) {
      try {
        server.off('connect');
        server.off('error');
      } catch (_error) {}
      server.close().catch((): void => {});
    }
  }

  private attachClient(connection: socket.LocalSocketConnection): void {
    this.client = connection;
    connection.on('message', (info: socket.LocalSocketMessageInfo): void => {
      if (this.closed || this.client !== connection) {
        return;
      }
      const lines = this.decoder.push(info.message, info.size);
      for (const line of lines) {
        this.handleLine(line, connection);
      }
    });
    connection.on('close', (): void => {
      if (this.client === connection) {
        this.client = undefined;
        this.authenticated = false;
        this.rejectPending(new Error('editor_ipc_disconnected'));
        if (!this.closed) {
          this.onDisconnect();
        }
      }
    });
    connection.on('error', (_err: BusinessError): void => {
      if (this.client === connection) {
        this.client = undefined;
        this.authenticated = false;
        this.rejectPending(new Error('editor_ipc_error'));
        if (!this.closed) {
          this.onDisconnect();
        }
      }
    });
  }

  private handleLine(line: string, connection: socket.LocalSocketConnection): void {
    let message: SourceEditorWorkerMessage;
    try {
      message = JSON.parse(line) as SourceEditorWorkerMessage;
    } catch (_error) {
      return;
    }
    if (!this.authenticated) {
      if (message.kind === 'hello' && message.token === this.token) {
        this.authenticated = true;
        this.flushQueued();
        return;
      }
      if (this.client === connection) {
        this.client = undefined;
      }
      try {
        connection.off('message');
        connection.off('close');
        connection.off('error');
      } catch (_error) {}
      connection.close().catch((): void => {});
      return;
    }
    if (message.kind === 'reply' && message.id !== undefined) {
      const pending = this.pending.get(message.id);
      if (pending !== undefined) {
        this.pending.delete(message.id);
        clearTimeout(pending.timer);
        pending.resolve(message);
      }
      return;
    }
    this.onEvent(message);
  }

  private flushQueued(): void {
    if (!this.authenticated || this.client === undefined || this.queued.length === 0) {
      return;
    }
    const items = this.queued.splice(0, this.queued.length);
    for (const item of items) {
      this.send(item);
    }
  }

  private rejectPending(error: Error): void {
    for (const entry of this.pending.values()) {
      clearTimeout(entry.timer);
      entry.reject(error);
    }
    this.pending.clear();
  }
}

export class SourceEditorIpcClient {
  private readonly socketPath: string;
  private readonly token: string;
  private readonly onMessage: (message: SourceEditorHostMessage) => void;
  private readonly onClosed: () => void;
  private client?: socket.LocalSocket;
  private connected: boolean = false;
  private closed: boolean = false;
  private readonly queued: SourceEditorWorkerMessage[] = [];
  private readonly decoder: JsonLineDecoder = new JsonLineDecoder();

  constructor(
    socketPath: string,
    token: string,
    onMessage: (message: SourceEditorHostMessage) => void,
    onClosed: () => void
  ) {
    this.socketPath = socketPath;
    this.token = token;
    this.onMessage = onMessage;
    this.onClosed = onClosed;
  }

  async connect(): Promise<void> {
    let lastError: Error = new Error('editor_connect_failed');
    for (let attempt = 0; attempt < CLIENT_CONNECT_RETRY_LIMIT; attempt++) {
      if (this.closed) {
        return;
      }
      const instance = socket.constructLocalSocketInstance();
      try {
        await instance.connect({ address: { address: this.socketPath }, timeout: 2000 });
        if (this.closed) {
          instance.close().catch((): void => {});
          return;
        }
        this.attach(instance);
        this.connected = true;
        this.sendImmediate({ kind: 'hello', token: this.token });
        this.flushQueued();
        return;
      } catch (error) {
        lastError = error instanceof Error ? error : new Error('editor_connect_failed');
        instance.close().catch((): void => {});
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, CLIENT_CONNECT_RETRY_DELAY_MS);
        });
      }
    }
    throw lastError;
  }

  send(message: SourceEditorWorkerMessage): void {
    if (this.closed) {
      return;
    }
    if (!this.connected || this.client === undefined) {
      this.queued.push(message);
      return;
    }
    this.sendImmediate(message);
  }

  close(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    this.connected = false;
    this.queued.length = 0;
    const client = this.client;
    this.client = undefined;
    if (client !== undefined) {
      try {
        client.off('message');
        client.off('close');
        client.off('error');
      } catch (_error) {}
      client.close().catch((): void => {});
    }
  }

  private attach(instance: socket.LocalSocket): void {
    this.client = instance;
    instance.on('message', (info: socket.LocalSocketMessageInfo): void => {
      if (this.closed || this.client !== instance) {
        return;
      }
      const lines = this.decoder.push(info.message, info.size);
      for (const line of lines) {
        try {
          const parsed = JSON.parse(line) as SourceEditorHostMessage;
          this.onMessage(parsed);
        } catch (_error) {}
      }
    });
    instance.on('close', (): void => {
      if (this.client === instance) {
        this.connected = false;
        this.client = undefined;
        if (!this.closed) {
          this.onClosed();
        }
      }
    });
    instance.on('error', (_err: BusinessError): void => {
      if (this.client === instance) {
        this.connected = false;
        this.client = undefined;
        if (!this.closed) {
          this.onClosed();
        }
      }
    });
  }

  private sendImmediate(message: SourceEditorWorkerMessage): void {
    if (this.client === undefined) {
      return;
    }
    const line = `${JSON.stringify(message)}\n`;
    this.client.send({ data: line, encoding: 'utf-8' }).catch((): void => {});
  }

  private flushQueued(): void {
    if (!this.connected || this.client === undefined || this.queued.length === 0) {
      return;
    }
    const items = this.queued.splice(0, this.queued.length);
    for (const item of items) {
      this.sendImmediate(item);
    }
  }
}
