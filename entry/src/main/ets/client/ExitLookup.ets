import { EXIT_SOURCES, ExitIdentity, parseExitSource } from './ExitSources';
import { RoutedProbeError, RoutedProbeFailure } from './ProbeProtocol';
import { PROBE_SLOTS, RoutedProbeRequest, RoutedProbeResult } from './RoutedProbe';
import { SERVICE_BROWSER_UA } from './ServiceRuleCommon';

const LOOKUP_TIMEOUT_MS = 6000;
const STAGGER_MS = 800;
const LOOKUP_HEADERS: Record<string, string> = { 'User-Agent': SERVICE_BROWSER_UA };

export interface ExitLookupFailure {
  source: string;
  reason: RoutedProbeFailure;
  httpCode: number;
}

export interface ExitLookupAnswer {
  identity: ExitIdentity;
  source: string;
  redirected: boolean;
  bootId: string;
  revision: number;
}

function sourceFailure(index: number, reason: RoutedProbeFailure, httpCode: number = 0): ExitLookupFailure {
  return { source: EXIT_SOURCES[index].split('/', 3)[2], reason: reason, httpCode: httpCode };
}

export function probeExitSource(request: RoutedProbeRequest, filesDir: string, source: string,
  routed: boolean, timeoutMs: number = LOOKUP_TIMEOUT_MS): Promise<RoutedProbeResult> {
  return request.run(filesDir, {
    url: source, method: 'GET', bodyMode: source === EXIT_SOURCES[0] ? 'small' : 'json', headers: LOOKUP_HEADERS
  }, timeoutMs, routed);
}

// 每轮查询独占一个实例。排队也计入总时限，取消后不等待底层请求回调。
export class ExitLookup {
  failures: ExitLookupFailure[] = [];
  private active: Map<number, RoutedProbeRequest> = new Map<number, RoutedProbeRequest>();
  private next: number = 0;
  private deadline: number = 0;
  private finish?: (answer?: ExitLookupAnswer, error?: RoutedProbeError) => void;

  cancel(): void {
    this.finish?.(undefined, new RoutedProbeError('cancelled'));
  }

  run(filesDir: string, routed: boolean): Promise<ExitLookupAnswer | undefined> {
    this.deadline = Date.now() + LOOKUP_TIMEOUT_MS;
    return new Promise<ExitLookupAnswer | undefined>((resolve, reject): void => {
      const failures: ExitLookupFailure[] = [];
      const timeout = setTimeout((): void => this.finish?.(), LOOKUP_TIMEOUT_MS);
      // 只有定时器增加并发；单个来源失败时由原来的任务立即补位，不重置间隔。
      const stagger = setInterval((): void => {
        this.worker(filesDir, routed, failures);
        if (this.active.size >= PROBE_SLOTS || this.next === EXIT_SOURCES.length) { clearInterval(stagger); }
      }, STAGGER_MS);
      this.finish = (answer?: ExitLookupAnswer, error?: RoutedProbeError): void => {
        this.finish = undefined;
        clearTimeout(timeout);
        clearInterval(stagger);
        this.active.forEach((request: RoutedProbeRequest, index: number): void => {
          request.cancel();
          if (answer === undefined && error === undefined) { failures[index] = sourceFailure(index, 'timeout'); }
        });
        this.active.clear();
        if (error !== undefined) { reject(error); return; }
        if (answer === undefined) { this.failures = failures; }
        resolve(answer);
      };
      this.worker(filesDir, routed, failures);
    });
  }

  private async worker(filesDir: string, routed: boolean, failures: ExitLookupFailure[]): Promise<void> {
    const request = new RoutedProbeRequest(this.next === 0);
    try {
      await this.trySources(request, filesDir, routed, failures);
    } finally {
      request.cancel();
    }
  }

  private async trySources(request: RoutedProbeRequest, filesDir: string, routed: boolean,
    failures: ExitLookupFailure[]): Promise<void> {
    while (this.finish !== undefined && this.next < EXIT_SOURCES.length) {
      const remaining = this.deadline - Date.now();
      if (remaining <= 0) { this.finish(); return; }
      const index = this.next++;
      const source = EXIT_SOURCES[index];
      this.active.set(index, request);
      let response: RoutedProbeResult | undefined = undefined;
      let error: RoutedProbeError | undefined = undefined;
      try {
        response = await probeExitSource(request, filesDir, source, routed, remaining);
      } catch (e) {
        error = e as RoutedProbeError;
      }
      if (this.finish === undefined) { return; }
      if (Date.now() >= this.deadline) { this.finish(); return; }
      this.active.delete(index);
      if (response !== undefined) {
        const identity = response.status === 200 ? parseExitSource(source, response.body) : undefined;
        if (identity !== undefined) {
          this.finish({ identity: identity, source: source, redirected: source !== response.url,
            bootId: response.bootId, revision: response.revision });
          return;
        }
        failures[index] = sourceFailure(index, response.status === 200 ? 'invalidResponse' : 'http', response.status);
      } else if (error instanceof RoutedProbeError && error.reason !== 'routeChanged' && error.reason !== 'controller' &&
        error.reason !== 'capacity' && error.reason !== 'cancelled') {
        failures[index] = sourceFailure(index, error.reason);
      } else {
        this.finish(undefined, error);
        return;
      }
    }
    if (this.active.size === 0) { this.finish?.(); }
  }
}
