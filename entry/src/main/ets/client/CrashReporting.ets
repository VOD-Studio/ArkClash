import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { connection, http } from '@kit.NetworkKit';
import { readCrashReportConsent, writeCrashReportConsent } from '../shared/CrashReportAuthorization';
import { CONTROLLER_ADDRESS, readRuntime } from '../shared/Runtime';
import { arktsFrames, CrashProcess, FaultParams, systemEvidence } from './CrashReport';
import { CrashReportOutbox, OutboxFile } from './CrashReportOutbox';
import { associateNativeAbort, collectGoCrashes, GoCrashEvidence } from './GoCrashReports';

const START_DELAY_MS = 1500;
const RETRY_MAX_MS = 60 * 60 * 1000;
const TERMINAL_STATUSES = [400, 409, 413, 415, 422];

interface RelayReply {
  status: number;
  retry_after?: string;
  body: string;
}

interface MuninAck {
  schema_version: number;
  event_id: string;
  status: string;
}

export function crashRetryAt(attempts: number, retryAfter: string, now: number): number {
  const serverTime = /^\d{1,9}$/.test(retryAfter) ? now + Number(retryAfter) * 1000 : Date.parse(retryAfter);
  const delay = Math.min(RETRY_MAX_MS, 5000 * Math.pow(2, Math.min(attempts, 10)));
  return Math.max(now + Math.round(delay * (0.8 + Math.random() * 0.2)), Number.isFinite(serverTime) ? serverTime : 0);
}

export function confirmsReport(reply: RelayReply, id: string): boolean {
  if (reply.status !== 200 && reply.status !== 201) { return false; }
  try {
    const ack = JSON.parse(reply.body) as MuninAck;
    return ack.schema_version === 1 && ack.event_id === id &&
      ack.status === (reply.status === 201 ? 'accepted' : 'duplicate');
  } catch (_error) { return false; }
}

export class CrashReporting {
  private filesDir: string;
  private outbox: CrashReportOutbox;
  private authorization: Promise<number>;
  private changingConsent: boolean = false;
  private foregroundActive: boolean = false;
  private sending: boolean = false;
  private wakeAgain: boolean = false;
  private timer: number = -1;
  private paused: boolean = false;
  private request?: http.HttpRequest;
  private network?: connection.NetConnection;

  constructor(filesDir: string) {
    this.filesDir = filesDir;
    this.outbox = new CrashReportOutbox(filesDir);
    this.authorization = this.initialize();
  }

  private async initialize(): Promise<number> {
    const since = await readCrashReportConsent(this.filesDir);
    if (since === 0) {
      await this.outbox.clear();
      return 0;
    }
    await new Promise<void>((resolve): void => {
      setTimeout(resolve, START_DELAY_MS);
    });
    try {
      await this.outbox.open(since, Date.now());
      return since;
    } catch (_error) {
      return 0;
    }
  }

  async enabled(): Promise<boolean> {
    return (await readCrashReportConsent(this.filesDir)) > 0;
  }

  async setEnabled(enabled: boolean): Promise<void> {
    if (this.changingConsent) { throw new Error('munin_consent_busy'); }
    this.changingConsent = true;
    try {
      if (!enabled) { this.cancelUpload(); }
      const previous = await this.authorization;
      const stored = await readCrashReportConsent(this.filesDir);
      if (enabled && previous > 0 && previous === stored) { return; }
      this.cancelUpload();
      this.paused = false;
      if (enabled) {
        const since = Date.now();
        await this.outbox.open(since, since);
        await writeCrashReportConsent(this.filesDir, since);
        this.authorization = Promise.resolve(since);
      } else {
        this.authorization = Promise.resolve(0);
        try {
          await writeCrashReportConsent(this.filesDir, 0);
        } finally {
          await this.outbox.clear();
        }
      }
    } finally {
      this.changingConsent = false;
      this.wake();
    }
  }

  async fault(freeze: boolean, params: FaultParams, role: CrashProcess): Promise<void> {
    const since = await this.authorization;
    if (since === 0 || (params.time ?? 0) < since || !(await this.authorized(since))) { return; }
    const fallbackAbi = deviceInfo.abiList.split(',')[0].trim();
    const evidence = systemEvidence(freeze, params, role, deviceInfo.sdkApiVersion, fallbackAbi);
    if (evidence === undefined) { return; }
    if (evidence.frames.length === 0 && evidence.kind !== 'native_crash') {
      // 系统摘要可能省略冻屏调用栈。只读沙箱副本的有限前缀，并且只提取应用模块位置。
      const path = params.external_log?.[0] ?? '';
      if (/^\/data\/storage\/el\d+\/log\/hiappevent\/[A-Za-z0-9_.-]+\.log$/.test(path)) {
        try {
          evidence.frames = arktsFrames(await fs.readText(path, { offset: 0, length: 64 * 1024 }));
        } catch (_error) {}
      }
    }
    if (role === 'vpn') {
      const go = await this.queueGoCrashes(since);
      associateNativeAbort(evidence, params, go);
    }
    if (!await this.authorized(since)) { return; }
    try {
      await this.outbox.enqueue(evidence, since, Date.now());
    } catch (_error) {
      // 系统副本仍由观察者及时释放，短暂的文件错误允许一次重试。
      await new Promise<void>((resolve): void => { setTimeout(resolve, 250); });
      if (await this.authorized(since)) { await this.outbox.enqueue(evidence, since, Date.now()); }
    }
    this.wake();
  }

  foreground(): void {
    this.foregroundActive = true;
    this.paused = false;
    this.authorization.then(async (since: number): Promise<void> => {
      await this.queueGoCrashes(since);
    }).catch((): void => {}).finally((): void => this.wake());
  }

  background(): void {
    this.foregroundActive = false;
    this.cancelUpload();
  }

  private cancelUpload(): void {
    this.cancelTimer();
    const request = this.request;
    this.request = undefined;
    request?.destroy();
    this.unwatchNetwork();
  }

  private async queueGoCrashes(since: number): Promise<GoCrashEvidence[]> {
    if (!await this.authorized(since)) { return []; }
    const now = Date.now();
    const reports = await collectGoCrashes(this.filesDir, since, now);
    for (const report of reports) {
      if (!await this.authorized(since)) { break; }
      await this.outbox.enqueue(report.evidence, since, now).catch((): void => {});
    }
    return reports;
  }

  private async authorized(since: number): Promise<boolean> {
    const current = this.authorization;
    if (since <= 0 || this.changingConsent || await current !== since) { return false; }
    const stored = await readCrashReportConsent(this.filesDir);
    if (this.authorization !== current || this.changingConsent) { return false; }
    if (stored === since) { return true; }
    this.authorization = Promise.resolve(0);
    this.cancelUpload();
    await this.outbox.clear();
    return false;
  }

  private cancelTimer(): void {
    if (this.timer >= 0) { clearTimeout(this.timer); }
    this.timer = -1;
  }

  private schedule(at: number): void {
    this.cancelTimer();
    const interval = Math.min(RETRY_MAX_MS, Math.max(0, at - Date.now()));
    this.timer = setTimeout((): void => {
      this.timer = -1;
      this.wake();
    }, interval);
  }

  private watchNetwork(): void {
    if (this.network !== undefined) { return; }
    const observer = connection.createNetConnection();
    this.network = observer;
    observer.on('netAvailable', (): void => {
      if (this.network === observer) { this.wake(); }
    });
    observer.register((error): void => {
      if (error && this.network === observer) { this.network = undefined; }
    });
  }

  private unwatchNetwork(): void {
    const observer = this.network;
    this.network = undefined;
    observer?.unregister((): void => {});
  }

  private wake(): void {
    if (!this.foregroundActive || this.paused || this.changingConsent) { return; }
    if (this.sending) {
      this.wakeAgain = true;
      return;
    }
    this.sending = true;
    this.cancelTimer();
    this.drain().catch((): void => {
      if (this.foregroundActive && !this.paused) { this.schedule(Date.now() + 5000); }
    }).finally((): void => {
      this.sending = false;
      if (this.wakeAgain) {
        this.wakeAgain = false;
        this.wake();
      }
    });
  }

  private async drain(): Promise<void> {
    const since = await this.authorization;
    if (!this.foregroundActive || !await this.authorized(since) || !this.foregroundActive) { return; }
    while (this.foregroundActive && !this.paused && !this.changingConsent &&
      await this.authorization === since) {
      const entry = await this.outbox.next(since, Date.now());
      if (!this.foregroundActive) { return; }
      if (entry === undefined) {
        this.unwatchNetwork();
        return;
      }
      try {
        this.watchNetwork();
      } catch (_error) {
        // 网络监听是唤醒提示；注册失败仍按队列的重试时刻运行。
        this.network = undefined;
      }
      if (entry.record.next > Date.now()) {
        this.schedule(entry.record.next);
        return;
      }
      await this.sendEntry(entry, since);
    }
  }

  private async sendEntry(entry: OutboxFile, since: number): Promise<void> {
    const reply = await this.post(entry.record.body, since).catch((): undefined => undefined);
    if (!this.foregroundActive || !await this.authorized(since)) { return; }
    if (reply?.status === 404) {
      this.paused = true;
      this.unwatchNetwork();
      return;
    }
    if (reply !== undefined && (confirmsReport(reply, entry.record.id) || TERMINAL_STATUSES.includes(reply.status))) {
      await this.outbox.finish(entry, undefined);
    } else {
      await this.outbox.finish(entry, crashRetryAt(entry.record.attempts, reply?.retry_after ?? '', Date.now()));
    }
  }

  private async post(body: string, since: number): Promise<RelayReply | undefined> {
    const runtime = await readRuntime(this.filesDir);
    if (runtime === undefined || runtime.secret === '' || !await this.authorized(since) || !this.foregroundActive) {
      return undefined;
    }
    const request = http.createHttp();
    this.request = request;
    try {
      const response = await request.request(`http://${CONTROLLER_ADDRESS}/arkclash/diagnostics/crash-report`, {
        method: http.RequestMethod.POST,
        header: { 'Authorization': `Bearer ${runtime.secret}`, 'Content-Type': 'application/json' },
        extraData: body, usingProxy: false, connectTimeout: 1500, readTimeout: 6500,
        expectDataType: http.HttpDataType.STRING, maxRedirects: 0, maxLimit: 16 * 1024
      });
      if (response.responseCode !== 200) {
        return [400, 413, 415].includes(response.responseCode) ?
          { status: response.responseCode, body: '' } : undefined;
      }
      const reply = JSON.parse(response.result as string) as RelayReply;
      return typeof reply.status === 'number' && typeof reply.body === 'string' ? reply : undefined;
    } finally {
      if (this.request === request) {
        this.request = undefined;
        request.destroy();
      }
    }
  }
}


let appCrashReporting: CrashReporting | undefined;

export function crashReportingFor(filesDir: string): CrashReporting {
  if (appCrashReporting === undefined) {
    appCrashReporting = new CrashReporting(filesDir);
  }
  return appCrashReporting;
}
