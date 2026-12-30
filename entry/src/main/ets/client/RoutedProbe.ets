import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { CONTROLLER_ADDRESS, readRuntime } from '../shared/Runtime';
import { DirectProbeRequest } from './DirectProbe';
import { ExitIpv6Status, ProbeRequestOptions, ProbeResponse, ProbeStamp, RoutedProbeError,
  RoutedProbeFailure } from './ProbeProtocol';
import { RuleTestPayload, RuleTestResult } from './RuleTest';

export const PROBE_SLOTS = 4;
export const PROBE_SETTLE_MS = 300;
export const PROBE_THROTTLE_MS = 5000;
export const PROBE_CONFIRM_MS = 1000;
// 内核对连续断流的节点暂停新拨号约 10 秒；留一秒余量，不抢在恢复前再次探测。
export const PROBE_RESUME_MS = 11000;

export function transientProbeFailure(reason: RoutedProbeFailure | ''): boolean {
  return reason === 'tlsClosed' || reason === 'dial' || reason === 'transport' || reason === 'http';
}

export interface RoutedProbeResult extends ProbeResponse {
  bootId: string;
  revision: number;
}

interface RoutedProbeWire {
  status?: number;
  body?: string;
  bootId?: string;
  revision?: number;
  url?: string;
  location?: string;
  delay?: number;
}

interface ExitIpv6Command {
  url: string;
  bootId: string;
  revision: number;
}

interface ExitIpv6Reply {
  status: ExitIpv6Status;
  bootId: string;
  revision: number;
}

interface ProbeWireRequest extends ProbeRequestOptions {
  timeout: number;
}

interface ProbeWaiter {
  owner: RoutedProbeRequest;
  resolve: () => void;
  reject: (error: RoutedProbeError) => void;
}

interface ProbeErrorResponse {
  message?: string;
}

function routedProbeFailure(status: number, body: string): RoutedProbeFailure {
  switch (status) {
    case 409: return 'routeChanged';
    case 429: return 'capacity';
    case 504: return 'timeout';
    case 503: {
      // 只识别本机控制面的固定错误码。目标站的 HTTP 状态在成功响应的 status 字段中。
      let error: ProbeErrorResponse;
      try { error = JSON.parse(body) as ProbeErrorResponse; }
      catch (e) { return 'transport'; }
      switch (error?.message) {
        case 'probe_dial_failed': return 'dial';
        case 'probe_proxy_eof': return 'proxyEof';
        case 'probe_proxy_closed': return 'proxyClosed';
        case 'probe_cooldown': return 'cooldown';
        case 'probe_tls_closed': return 'tlsClosed';
        case 'probe_tls_failed': return 'tls';
        case 'probe_http_failed': return 'http';
        default: return 'transport';
      }
    }
    default: return 'controller';
  }
}

/** 运行时由核心规则拨号；停止时 SDK 直连。controller 凭据只发送给本机控制面。 */
export class RoutedProbeRequest {
  private static active: number = 0;
  private static waiting: ProbeWaiter[] = [];
  private acquired: boolean = false;
  private sending: boolean = false;
  private cancelled: boolean = false;
  private request?: http.HttpRequest;
  private direct?: DirectProbeRequest;
  private readonly primary: boolean;

  // 首个出口任务可在连续失败补位时沿用同一槽位，避免四个慢服务在两次请求之间占满队列。
  constructor(primary: boolean = false) {
    this.primary = primary;
  }

  cancelPending(): void {
    if (this.request === undefined && this.direct === undefined) { this.cancel(); }
  }

  cancel(): void {
    this.cancelled = true;
    if (!this.sending) { this.release(); }
    this.direct?.cancel();
    const index = RoutedProbeRequest.waiting.findIndex((waiter: ProbeWaiter): boolean => waiter.owner === this);
    if (index >= 0) {
      RoutedProbeRequest.waiting.splice(index, 1)[0].reject(new RoutedProbeError('cancelled'));
    }
    const request = this.request;
    this.request = undefined;
    request?.destroy();
  }

  private async acquire(priority: boolean): Promise<void> {
    // 同一轮挂载时把最后一槽让给首个出口请求；只有服务卡可见时仍可用满四槽。
    if (!priority && RoutedProbeRequest.active === PROBE_SLOTS - 1) {
      await Promise.resolve();
      if (this.cancelled) { throw new RoutedProbeError('cancelled'); }
    }
    if (RoutedProbeRequest.active < PROBE_SLOTS) {
      RoutedProbeRequest.active++;
      this.acquired = true;
      return;
    }
    return new Promise<void>((resolve, reject): void => {
      const waiter: ProbeWaiter = { owner: this, resolve: resolve, reject: reject };
      if (priority) { RoutedProbeRequest.waiting.unshift(waiter); }
      else { RoutedProbeRequest.waiting.push(waiter); }
    });
  }

  private release(): void {
    if (!this.acquired) { return; }
    this.acquired = false;
    const next = RoutedProbeRequest.waiting.shift();
    if (next === undefined) {
      RoutedProbeRequest.active--;
    } else {
      next.owner.acquired = true;
      next.resolve();
    }
  }

  private async post(filesDir: string, path: string, command: Object, timeoutMs: number,
    expiresAt?: number): Promise<string> {
    let request: http.HttpRequest | undefined = undefined;
    this.sending = true;
    try {
      if (!this.acquired) { await this.acquire(this.primary); }
      if (this.cancelled) { throw new RoutedProbeError('cancelled'); }
      const runtime = await readRuntime(filesDir);
      if (runtime === undefined || runtime.secret === '') { throw new RoutedProbeError('controller'); }
      if (this.cancelled) { throw new RoutedProbeError('cancelled'); }
      if (expiresAt !== undefined && Date.now() >= expiresAt) { throw new RoutedProbeError('timeout'); }
      const header: Record<string, string> = {
        'Authorization': `Bearer ${runtime.secret}`, 'Accept': 'application/json', 'Content-Type': 'application/json'
      };
      request = http.createHttp();
      this.request = request;
      const response = await request.request(`http://${CONTROLLER_ADDRESS}${path}`, {
        method: http.RequestMethod.POST,
        header: header,
        extraData: JSON.stringify(command),
        usingProxy: false,
        connectTimeout: 3000,
        readTimeout: timeoutMs,
        expectDataType: http.HttpDataType.STRING,
        maxLimit: 4 * 1024 * 1024,
        // 控制面不跟随重定向，避免 Authorization 被带到外部地址。
        maxRedirects: 0
      });
      if (this.cancelled) { throw new RoutedProbeError('cancelled'); }
      if (response.responseCode !== 200) {
        const reason = routedProbeFailure(response.responseCode, response.result as string);
        throw new RoutedProbeError(reason, response.responseCode);
      }
      return response.result as string;
    } catch (e) {
      if (e instanceof RoutedProbeError) { throw e; }
      if (this.cancelled) { throw new RoutedProbeError('cancelled'); }
      throw new RoutedProbeError((e as BusinessError).code === 2300028 ? 'timeout' : 'controller');
    } finally {
      if (request !== undefined && this.request === request) {
        this.request = undefined;
        request.destroy();
      }
      // 旧请求真正结束后，新出口才接手内核名额。
      this.sending = false;
      if (!this.primary || this.cancelled) { this.release(); }
    }
  }

  async ipv6(filesDir: string, url: string, stamp: ProbeStamp, expiresAt: number): Promise<ExitIpv6Status> {
    const command: ExitIpv6Command = { url: url, bootId: stamp.bootId, revision: stamp.revision };
    const response = await this.post(filesDir, '/arkclash/probe/ipv6', command, 11500, expiresAt);
    let reply: ExitIpv6Reply;
    try { reply = JSON.parse(response) as ExitIpv6Reply; }
    catch (e) { throw new RoutedProbeError('invalidResponse'); }
    if (reply?.bootId !== stamp.bootId || reply.revision !== stamp.revision) {
      throw new RoutedProbeError('routeChanged');
    }
    if (reply.status !== 'available' && reply.status !== 'unreachable' && reply.status !== 'unknown') {
      throw new RoutedProbeError('invalidResponse');
    }
    return reply.status;
  }

  // 规则预判与实测共用名额。只读现有选路，不额外请求目标站点或解析其地址。
  async routeChain(filesDir: string, host: string, bootId: string, revision: number): Promise<string[]> {
    const command: RuleTestPayload = { target: host, resolveDns: false };
    const response = await this.post(filesDir, '/arkclash/rule-test', command, 1000);
    const result = JSON.parse(response) as RuleTestResult;
    if (result?.bootId !== bootId || result.revision !== revision || result.host !== host ||
      result.port !== 443 || result.blocked !== false || !Array.isArray(result.chain) ||
      result.adapter !== result.chain[0] || result.chain.some((name: string): boolean => typeof name !== 'string' || name === '')) {
      return [];
    }
    return result.chain;
  }

  async run(filesDir: string, options: ProbeRequestOptions, timeoutMs: number,
    routed: boolean): Promise<RoutedProbeResult> {
    if (this.cancelled) { throw new RoutedProbeError('cancelled'); }
    try {
      if (!routed) {
        const direct = new DirectProbeRequest();
        this.direct = direct;
        const response = await direct.run(options, timeoutMs);
        if (this.cancelled) { throw new RoutedProbeError('cancelled'); }
        return { status: response.status, body: response.body, url: response.url, location: response.location,
          delay: response.delay, bootId: '', revision: 0 };
      }
      const command: ProbeWireRequest = {
        url: options.url, method: options.method, bodyMode: options.bodyMode, headers: options.headers,
        body: options.body, noRedirect: options.noRedirect, scanPattern: options.scanPattern, timeout: timeoutMs
      };
      const response = await this.post(filesDir, '/arkclash/probe', command, timeoutMs + 1500);
      let wire: RoutedProbeWire;
      try { wire = JSON.parse(response) as RoutedProbeWire; }
      catch (e) { throw new RoutedProbeError('invalidResponse'); }
      if (wire === null || typeof wire.status !== 'number' || !Number.isInteger(wire.status) ||
        wire.status < 100 || wire.status > 599 || typeof wire.body !== 'string' ||
        typeof wire.url !== 'string' || typeof wire.location !== 'string' ||
        typeof wire.delay !== 'number' || !Number.isFinite(wire.delay) || wire.delay < 0 ||
        typeof wire.bootId !== 'string' || wire.bootId === '' || typeof wire.revision !== 'number' ||
        !Number.isInteger(wire.revision) || wire.revision < 0) {
        throw new RoutedProbeError('invalidResponse');
      }
      return { status: wire.status, body: wire.body, url: wire.url, location: wire.location, delay: wire.delay,
        bootId: wire.bootId, revision: wire.revision };
    } catch (e) {
      if (e instanceof RoutedProbeError) { throw e; }
      const reason: RoutedProbeFailure = this.cancelled ? 'cancelled' :
        (e as BusinessError).code === 2300028 ? 'timeout' : routed ? 'controller' : 'transport';
      throw new RoutedProbeError(reason);
    } finally {
      this.direct = undefined;
    }
  }
}
