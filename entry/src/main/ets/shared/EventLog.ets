// 落盘的低频生命周期与故障事件，内核没起来、卡住或被回收时仍可在日志页回看（ADR-0047）。
// 每个写入方独占一个文件：UI 进程写 ui，VPN 扩展写 vpn，Mahoro 写 core；跨进程不共用写句柄，读取方按时间合并。
// 行格式与 ark-diagnostics 一致，两边一起改。
import { process } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { readText, writeTextAsync } from './Files';

export type EventLevel = 'debug' | 'info' | 'warning' | 'error';
export type EventValue = string | number | boolean;

export interface AppEvent {
  t: number; // 毫秒时间戳
  src: string; // 'ui' | 'vpn' | 'core'
  lv: string; // EventLevel
  ev: string; // 固定事件名，不含用户数据
  run?: string; // 同一次内核启动尝试在三方共用的关联号，由 UI 写入 runtime.json
  pid?: number;
  ms?: number; // 耗时
  msg?: string; // 已脱敏的错误正文
  kv?: Record<string, EventValue>; // 已脱敏的取值，键名固定
}

export interface EventDetail {
  at?: number; // 事件实际发生的毫秒时间戳，缺省为记录时刻；系统补报的崩溃用它
  run?: string;
  ms?: number;
  msg?: string;
  kv?: Record<string, EventValue>;
}

export const EVENT_SOURCES: string[] = ['ui', 'vpn', 'core'];
const EVENT_LEVELS: string[] = ['debug', 'info', 'warning', 'error'];
// 单文件写满后整份改名为 .1，每个写入方最多占 2 × 64 KiB。
const EVENT_FILE_LIMIT = 64 * 1024;
// 写盘失败或初始化前最多暂存的条数，超出丢最旧的，不让诊断拖住业务。
const EVENT_PENDING_LIMIT = 256;
const EVENT_TEXT_LIMIT = 300;
// 崩溃栈帧带偏移后两三帧就过百字符，上限放宽到 200。
const EVENT_VALUE_LIMIT = 200;
export const EVENT_READ_LIMIT = 2000;
// Go 崩溃原文只读开头：panic 行和出错协程的栈在最前面，后面是其余协程。
const CRASH_READ_BYTES = 64 * 1024;
const CRASH_FILE_PATTERN = new RegExp('^core-crash(?:-([0-9]+))?\\.txt$');

// 成对方括号属于 URL（IPv6 主机或查询参数），外层日志的右括号仍是分隔符。
const URL_PATTERN = new RegExp('([A-Za-z][A-Za-z0-9+.-]*)://(?:\\[[^\\s\\[\\]"\'<>]*\\]|[^\\s"\'<>)\\]])+', 'g');
const BEARER_PATTERN = new RegExp('\\bbearer\\s+\\S+', 'gi');
const SECRET_PATTERN = new RegExp(
  '\\b(authorization|token|password|passwd|pwd|secret|private_key|preshared_key|api[_-]?key|access[_-]?key|auth)\\s*[:=]\\s*\\S+',
  'gi');
const USERINFO_PATTERN = new RegExp('[^\\s/@:]+:[^\\s/@]+@[^\\s"\'<>)\\]]+', 'g');
const LOOKUP_HOST_PATTERN = new RegExp('\\blookup\\s+[^\\s:]+', 'gi');
const IPV4_PATTERN = new RegExp('\\b(?:\\d{1,3}\\.){3}\\d{1,3}(?::\\d+)?\\b', 'g');
const IPV6_BRACKET_PATTERN = new RegExp('\\[[0-9a-fA-F:]+(?:%[^\\]]+)?\\](?::\\d+)?', 'g');
// 裸 IPv6 至少三段冒号或含双冒号，避开 HH:MM:SS 时间戳；结尾不能紧跟标识符字符，
// 否则 OHOS::AppExecFwk、Foo::create 这类 C++/Rust 作用域会被当成地址抹掉。
const IPV6_BARE_PATTERN = new RegExp(
  '(?:\\b(?:(?:[0-9a-f]{1,4}:){3,}[0-9a-f:]*|(?:[0-9a-f]{1,4}:){1,7}:[0-9a-f:]*)|::[0-9a-f:]+)(?:%[a-z0-9_.-]+)?' +
    '(?![0-9a-z_])',
  'gi');
const AGE_KEY_PATTERN = new RegExp('AGE-SECRET-KEY-1[0-9A-Za-z]+', 'gi');
const CONTROL_PATTERN = new RegExp('[\\u0000-\\u001f\\u007f]+', 'g');
const SPACES_PATTERN = new RegExp(' {2,}', 'g');

export function eventLogDir(filesDir: string): string {
  return `${filesDir}/logs`;
}

function eventLogPath(filesDir: string, source: string): string {
  return `${filesDir}/logs/${source}.jsonl`;
}

function clearedMarkerPath(filesDir: string): string {
  return `${filesDir}/logs/cleared-at`;
}

function clipText(text: string, limit: number): string {
  const line = text.replace(CONTROL_PATTERN, ' ').replace(SPACES_PATTERN, ' ').trim();
  return line.length > limit ? `${line.slice(0, limit - 1)}…` : line;
}

/** 写盘时始终做的一层：遮凭据（键值形式的密码与令牌、Bearer、age 私钥），沙箱路径缩成 ~，压成一行。 */
export function maskDiagnosticCredentials(raw: string, filesDir: string = '', limit: number = EVENT_TEXT_LIMIT): string {
  let text = typeof raw === 'string' ? raw : '';
  if (filesDir !== '') {
    text = text.split(filesDir).join('~');
  }
  text = text.replace(AGE_KEY_PATTERN, 'AGE-SECRET-KEY-…')
    .replace(BEARER_PATTERN, 'Bearer …')
    .replace(SECRET_PATTERN, '$1=…');
  return clipText(text, limit);
}

/** 日志页「脱敏」开关打开时的显示与导出：在遮凭据之外再抹掉链接、用户信息、解析域名和 IP。 */
export function sanitizeDiagnosticText(raw: string, filesDir: string = '', limit: number = EVENT_TEXT_LIMIT): string {
  const text = maskDiagnosticCredentials(raw, filesDir, Number.MAX_SAFE_INTEGER)
    .replace(URL_PATTERN, '$1://…')
    .replace(USERINFO_PATTERN, '…')
    .replace(LOOKUP_HOST_PATTERN, 'lookup …')
    .replace(IPV6_BRACKET_PATTERN, '…')
    .replace(IPV4_PATTERN, '…')
    .replace(IPV6_BARE_PATTERN, '…');
  return clipText(text, limit);
}

/** 按开关处理一条事件的正文和字符串取值，返回副本。 */
export function redactAppEvent(event: AppEvent): AppEvent {
  const copy: AppEvent = { t: event.t, src: event.src, lv: event.lv, ev: event.ev };
  if (event.run !== undefined) { copy.run = event.run; }
  if (event.pid !== undefined) { copy.pid = event.pid; }
  if (event.ms !== undefined) { copy.ms = event.ms; }
  if (event.msg !== undefined) { copy.msg = sanitizeDiagnosticText(event.msg); }
  const values = event.kv;
  if (values !== undefined) {
    const clean: Record<string, EventValue> = {};
    Object.keys(values).forEach((key: string): void => {
      const value = values[key];
      clean[key] = typeof value === 'string' ? sanitizeDiagnosticText(value, '', EVENT_VALUE_LIMIT) : value;
    });
    copy.kv = clean;
  }
  return copy;
}

/** 关联号只用于把一次启动在三方的事件串起来，不是凭据。 */
export function newEventRun(): string {
  return Math.floor(Math.random() * 0xffffffff).toString(16).padStart(8, '0');
}

function cleanValues(values: Record<string, EventValue>, filesDir: string): Record<string, EventValue> {
  const clean: Record<string, EventValue> = {};
  Object.keys(values).forEach((key: string): void => {
    const value = values[key];
    if (typeof value === 'string') {
      clean[key] = maskDiagnosticCredentials(value, filesDir, EVENT_VALUE_LIMIT);
    } else if (typeof value === 'number') {
      clean[key] = Number.isFinite(value) ? value : 0;
    } else if (typeof value === 'boolean') {
      clean[key] = value;
    }
  });
  return clean;
}

class EventLogWriter {
  private filesDir: string = '';
  private source: string = '';
  private ready: boolean = false;
  private pid: number = 0;
  private pending: AppEvent[] = [];
  private draining?: Promise<void>;
  private file?: fs.File;
  private size: number = 0;

  init(filesDir: string, source: string, delayMs: number): void {
    if (this.filesDir !== '' || filesDir === '') {
      return;
    }
    this.filesDir = filesDir;
    this.source = source;
    this.pid = process.pid;
    this.pending.forEach((event: AppEvent): void => {
      event.src = source;
      event.pid = this.pid;
    });
    if (delayMs <= 0) {
      this.ready = true;
      this.schedule();
      return;
    }
    setTimeout((): void => {
      this.ready = true;
      this.schedule();
    }, delayMs);
  }

  record(level: EventLevel, name: string, detail?: EventDetail): void {
    const at = detail?.at;
    const time = at !== undefined && Number.isSafeInteger(at) && at > 0 ? at : Date.now();
    const event: AppEvent = { t: time, src: this.source, lv: level, ev: name, pid: this.pid };
    if (detail?.run !== undefined && detail.run !== '') {
      event.run = detail.run;
    }
    if (detail?.ms !== undefined && Number.isFinite(detail.ms)) {
      event.ms = Math.max(0, Math.round(detail.ms));
    }
    if (detail?.msg !== undefined && detail.msg !== '') {
      event.msg = detail.msg;
    }
    if (detail?.kv !== undefined) {
      event.kv = detail.kv;
    }
    if (this.pending.length >= EVENT_PENDING_LIMIT) {
      this.pending.shift();
    }
    this.pending.push(event);
    this.schedule();
  }

  flush(): Promise<void> {
    if (this.filesDir !== '') {
      this.ready = true;
    }
    this.schedule();
    return this.draining ?? Promise.resolve();
  }

  private schedule(): void {
    if (!this.ready || this.draining !== undefined || this.pending.length === 0) {
      return;
    }
    this.draining = this.drain().then((): void => {
      this.draining = undefined;
      this.schedule();
    });
  }

  private encode(event: AppEvent): string {
    // 文件里存原文（仅在应用沙箱内）；链接、IP 是否抹掉由界面按开关在显示和导出时处理。
    if (event.msg !== undefined) {
      event.msg = maskDiagnosticCredentials(event.msg, this.filesDir);
    }
    if (event.kv !== undefined) {
      event.kv = cleanValues(event.kv, this.filesDir);
    }
    return `${JSON.stringify(event)}\n`;
  }

  private async drain(): Promise<void> {
    while (this.pending.length > 0) {
      const batch = this.pending;
      this.pending = [];
      const text = batch.map((event: AppEvent): string => this.encode(event)).join('');
      try {
        await this.append(text);
      } catch (_error) {
        // 写不进去就丢弃本批，诊断失败不能影响业务，也不能无限重试耗电。
        await this.closeFile();
      }
    }
  }

  private async append(text: string): Promise<void> {
    const path = eventLogPath(this.filesDir, this.source);
    if (this.file === undefined) {
      const dir = eventLogDir(this.filesDir);
      if (!await fs.access(dir)) {
        try {
          await fs.mkdir(dir, true);
        } catch (_error) {
          // 另一个进程可能刚建好目录。
        }
      }
      this.file = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.APPEND);
      this.size = (await fs.stat(path)).size;
    }
    this.size += await fs.write(this.file.fd, text);
    if (this.size >= EVENT_FILE_LIMIT) {
      await this.closeFile();
      await fs.rename(path, `${path}.1`);
      this.size = 0;
    }
  }

  private async closeFile(): Promise<void> {
    const file = this.file;
    this.file = undefined;
    if (file !== undefined) {
      try {
        await fs.close(file);
      } catch (_error) {
        // 已失效的句柄无需处理。
      }
    }
  }
}

const writer: EventLogWriter = new EventLogWriter();

/**
 * 每个进程入口调用一次；之前记录的事件先暂存，初始化后一起写入。
 * delayMs 让界面进程把首批写盘推到首帧之后；VPN 进程传 0，卡住前的每一步都要尽快落盘。
 */
export function initEventLog(filesDir: string, source: string, delayMs: number = 0): void {
  writer.init(filesDir, source, delayMs);
}

/** 只用于低频事件；写盘异步串行，不等待、不抛错。 */
export function logEvent(level: EventLevel, name: string, detail?: EventDetail): void {
  writer.record(level, name, detail);
}

export function flushEventLog(): Promise<void> {
  return writer.flush();
}

function validEvent(event: AppEvent): boolean {
  if (event === null || typeof event !== 'object' || !Number.isSafeInteger(event.t) || event.t <= 0 ||
    !EVENT_SOURCES.includes(event.src) || !EVENT_LEVELS.includes(event.lv) ||
    typeof event.ev !== 'string' || event.ev === '' || event.ev.length > 64) {
    return false;
  }
  if ((event.run !== undefined && typeof event.run !== 'string') ||
    (event.pid !== undefined && !Number.isSafeInteger(event.pid)) ||
    (event.ms !== undefined && typeof event.ms !== 'number') ||
    (event.msg !== undefined && typeof event.msg !== 'string')) {
    return false;
  }
  if (event.kv !== undefined) {
    if (event.kv === null || typeof event.kv !== 'object' || Array.isArray(event.kv)) {
      return false;
    }
    const values = event.kv;
    return Object.keys(values).every((key: string): boolean => {
      const value = values[key];
      return typeof value === 'string' || typeof value === 'number' || typeof value === 'boolean';
    });
  }
  return true;
}

function parseEvents(text: string, after: number, into: AppEvent[]): void {
  for (const line of text.split('\n')) {
    if (line === '') {
      continue;
    }
    try {
      const event = JSON.parse(line) as AppEvent;
      if (validEvent(event) && event.t > after) {
        into.push(event);
      }
    } catch (_error) {
      // 进程被杀时可能留下半行，跳过即可。
    }
  }
}

/** 运行中或已归档的内核崩溃原文。 */
export interface CoreCrashReport {
  t: number;
  name: string;
  message: string; // panic 或 fatal error 那一行
  frame: string; // Go 业务栈顶或 Rust panic 位置
  text: string; // 原文开头，导出用
}

interface CrashSummary {
  message: string;
  frame: string;
}

export function parseCoreCrash(text: string): CrashSummary {
  if (text.startsWith('panic: Rust thread ')) {
    // 发布库剥离了符号，直接取钩子记录的源码位置，摘要不带构建机路径。
    const header = text.split('\n', 1)[0].trim();
    const at = header.indexOf(' at ');
    return {
      message: at < 0 ? header : header.slice(0, at),
      frame: at < 0 ? '' : header.slice(at + 4).split('/').pop() ?? ''
    };
  }
  const lines = text.split('\n').map((line: string): string => line.replace(new RegExp('\\r$'), ''));
  let message = '';
  let frame = '';
  let inStack = false;
  for (const line of lines) {
    const trimmed = line.trim();
    if (message === '' && trimmed !== '' && (trimmed.startsWith('panic: ') || trimmed.startsWith('fatal error: ') ||
      trimmed.startsWith('runtime: ') || trimmed.startsWith('SIG'))) {
      message = trimmed;
      continue;
    }
    if (!inStack) {
      // 库模式崩溃时协程头带 gp=… m=… 等字段：goroutine 57 gp=0x… m=0 mp=0x… [running]:
      inStack = new RegExp('^goroutine [0-9]+ ').test(trimmed) && trimmed.endsWith(':');
      continue;
    }
    if (trimmed === '') {
      break;
    }
    if (line.startsWith('\t') || line.startsWith(' ') || trimmed.startsWith('panic(') ||
      trimmed.startsWith('runtime.') || trimmed.startsWith('created by ') || trimmed.startsWith('[')) {
      continue;
    }
    frame = trimmed.replace(new RegExp('\\([^()]*\\)$'), '');
    break;
  }
  if (message === '') {
    message = (lines.find((line: string): boolean => line.trim() !== '') ?? '').trim();
  }
  return { message: message, frame: frame };
}

/** 当前崩溃文件（尚未被下次启动归档）与归档文件都读；空文件表示没有崩溃。 */
export async function readCoreCrashes(filesDir: string): Promise<CoreCrashReport[]> {
  const dir = eventLogDir(filesDir);
  let names: string[] = [];
  try {
    names = await fs.listFile(dir);
  } catch (_error) {
    return [];
  }
  const reports: CoreCrashReport[] = [];
  for (const name of names) {
    const match = CRASH_FILE_PATTERN.exec(name);
    if (match === null) {
      continue;
    }
    const path = `${dir}/${name}`;
    try {
      const text = await fs.readText(path, { offset: 0, length: CRASH_READ_BYTES });
      if (text.trim() === '') {
        continue;
      }
      const archived = match[1] !== undefined ? Number.parseInt(match[1], 10) : 0;
      const t = archived > 0 ? archived : Math.round((await fs.stat(path)).mtime * 1000);
      const summary = parseCoreCrash(text);
      reports.push({ t: t, name: name, message: summary.message, frame: summary.frame, text: text });
    } catch (_error) {
      // 读不到的文件跳过。
    }
  }
  return reports.sort((left: CoreCrashReport, right: CoreCrashReport): number => left.t - right.t);
}

function crashEvent(report: CoreCrashReport): AppEvent {
  const values: Record<string, EventValue> = { 'file': report.name };
  if (report.frame !== '') {
    values['frame'] = report.frame;
  }
  return { t: report.t, src: 'core', lv: 'error', ev: 'core_crash', msg: report.message, kv: values };
}

/** 多行原文逐行按开关脱敏，保留换行，供诊断导出。 */
export function redactDiagnosticLines(text: string): string {
  return text.split('\n').map((line: string): string => sanitizeDiagnosticText(line, '', Number.MAX_SAFE_INTEGER))
    .join('\n');
}

/** 合并三个写入方的当前与上一份文件，以及内核崩溃原文，按时间升序返回最近 limit 条。 */
export async function readEventLog(filesDir: string, limit: number = EVENT_READ_LIMIT): Promise<AppEvent[]> {
  const paths: string[] = [];
  EVENT_SOURCES.forEach((source: string): void => {
    const path = eventLogPath(filesDir, source);
    paths.push(`${path}.1`, path);
  });
  const texts = await Promise.all<string | undefined>(
    paths.map((path: string): Promise<string | undefined> => readText(path)));
  const marker = Number.parseInt((await readText(clearedMarkerPath(filesDir)) ?? '').trim(), 10);
  const after = Number.isSafeInteger(marker) && marker > 0 ? marker : 0;
  const events: AppEvent[] = [];
  texts.forEach((text: string | undefined): void => {
    if (text !== undefined) {
      parseEvents(text, after, events);
    }
  });
  // 崩溃原文在读取时现场转成事件，内核一崩溃界面就能看到，不等下次启动。
  (await readCoreCrashes(filesDir)).forEach((report: CoreCrashReport): void => {
    if (report.t > after) {
      events.push(crashEvent(report));
    }
  });
  // sort 稳定，同一毫秒内保留各文件的写入顺序。
  events.sort((left: AppEvent, right: AppEvent): number => left.t - right.t);
  return events.length > limit ? events.slice(events.length - limit) : events;
}

/** 其他进程可能正持有自己的文件，只写清空时间点，读取时过滤，旧内容随滚动淘汰。 */
export async function clearEventLog(filesDir: string): Promise<void> {
  const dir = eventLogDir(filesDir);
  if (!await fs.access(dir)) {
    await fs.mkdir(dir, true);
  }
  await writeTextAsync(clearedMarkerPath(filesDir), `${Date.now()}`);
}
