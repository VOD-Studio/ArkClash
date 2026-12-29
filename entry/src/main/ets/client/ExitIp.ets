import { hilog } from '@kit.PerformanceAnalysisKit';
import { RoutedProbeRequest } from './RoutedProbe';
import { RoutedProbeError, RoutedProbeFailure } from './ProbeProtocol';
import { EXIT_IP_QUALITY_SOURCES, ExitIpQuality, exitIpQualityUrl, parseExitIpQuality } from './ExitIpQuality';

const IPINFO_URL = 'https://ipinfo.io/json';
const LOOKUP_URLS: string[] = [
  'https://ipwho.is/',
  'https://api.ip.sb/geoip',
  'https://ident.me/json',
  IPINFO_URL
];
const LOOKUP_HEADERS: Record<string, string> = { 'Accept': 'application/json', 'User-Agent': 'ArkClash' };
const COUNTRY_CODE = new RegExp('^[A-Za-z]{2}$');
const IPINFO_ORG = new RegExp('^(AS[0-9]+)\\s+(\\S.*)$');
const TIMEOUT_MS = 5000;
const REFRESH_MS = 60000;
const QUALITY_MAX_AGE_MS = 3 * 24 * 60 * 60 * 1000;
const QUALITY_TIMEOUT_MS = 15000;
const QUALITY_CACHE_LIMIT = 32;
const QUALITY_RATE_LIMIT_COOLDOWN_MS = 30 * 60 * 1000;

interface ExitIpConnection {
  org?: string;
  isp?: string;
  asn?: number;
}

interface ExitLookupResponse {
  success?: boolean;
  ip?: string;
  country?: string;
  country_code?: string;
  cc?: string;
  connection?: ExitIpConnection;
  organization?: string;
  asn_organization?: string;
  aso?: string;
  org?: string;
  asn?: number;
}

export interface ExitLookupFailure {
  source: string;
  reason: RoutedProbeFailure;
  httpCode: number;
}

export interface ExitIp {
  ip: string;
  country: string;
  countryCode: string;
  org: string;
  asn: string;
  source: string;
  checkedAt: number;
  route: string;
  routed: boolean;
  bootId: string;
  revision: number;
}

function exitCountryCode(value?: string): string {
  const code = typeof value === 'string' ? value.trim() : '';
  return COUNTRY_CODE.test(code) ? code.toUpperCase() : '';
}

export function validExitAddress(address: string): boolean {
  if (new RegExp('^[0-9]{1,3}(\\.[0-9]{1,3}){3}$').test(address)) {
    return address.split('.').every((part: string): boolean => Number(part) <= 255);
  }
  if (!address.includes(':') || address.length > 39 || !new RegExp('^[0-9a-fA-F:]+$').test(address)) {
    return false;
  }
  const halves = address.split('::');
  if (halves.length > 2 || halves.some((half: string): boolean => half.startsWith(':') || half.endsWith(':'))) {
    return false;
  }
  const groups = address.split(':').filter((part: string): boolean => part !== '');
  if (!groups.every((part: string): boolean => part.length <= 4)) {
    return false;
  }
  return halves.length === 2 ? groups.length < 8 : groups.length === 8 &&
    !address.startsWith(':') && !address.endsWith(':');
}

function parseLookup(text: string): ExitLookupResponse | undefined {
  let body: ExitLookupResponse;
  try { body = JSON.parse(text) as ExitLookupResponse; }
  catch (e) { return undefined; }
  if (body?.success === false || typeof body?.ip !== 'string' || !validExitAddress(body.ip)) {
    return undefined;
  }
  return body;
}

@ObservedV2
export class ExitIpProbe {
  @Trace result: ExitIp | undefined = undefined;
  @Trace busy: boolean = false;
  @Trace stale: boolean = false;
  @Trace failure: RoutedProbeFailure | '' = '';
  @Trace lookupFailures: ExitLookupFailure[] = [];
  @Trace quality: ExitIpQuality | undefined = undefined;
  @Trace qualityBusy: boolean = false;
  @Trace qualityFailed: boolean = false;
  private generation: number = 0;
  private filesDir: string = '';
  private route: string = '';
  @Trace routed: boolean = false;
  private observing: boolean = false;
  private lastStartedAt: number = 0;
  private request?: RoutedProbeRequest;
  private qualityCache: Map<string, ExitIpQuality> = new Map();
  private sourceCooldownUntil: Map<string, number> = new Map();

  get failed(): boolean {
    return this.failure !== '';
  }

  get current(): ExitIp | undefined {
    return this.stale ? undefined : this.result;
  }

  private clearFailure(): void {
    this.failure = '';
    if (this.lookupFailures.length > 0) { this.lookupFailures = []; }
  }

  observe(filesDir: string, route: string, routed: boolean, active: boolean): void {
    const routedChanged = routed !== this.routed;
    const changed = route !== this.route || routedChanged;
    this.filesDir = filesDir;
    if (changed) {
      this.cancel();
      this.route = route;
      this.routed = routed;
      // 保持在已连接转发态时（如刚连上后后台自动测速组陆续更新 revision），保留已显示的出口 IP 与质量并标为 stale，
      // 待新探测返回后原地替换，避免出口卡片反复回退骨架屏。
      if (routedChanged || !routed) {
        this.result = undefined;
        this.quality = undefined;
        this.stale = false;
      } else {
        this.stale = this.result !== undefined;
      }
      this.qualityFailed = false;
      this.clearFailure();
      this.lastStartedAt = 0;
    }
    if (!active) {
      this.cancel();
      return;
    }
    const retry = !this.observing && this.failed && !this.lookupFailures.some(
      (failure: ExitLookupFailure): boolean => failure.httpCode === 429);
    this.observing = true;
    if (!this.busy && (retry || this.lastStartedAt === 0 || Date.now() - this.lastStartedAt >= REFRESH_MS)) {
      this.refresh(false);
    }
  }

  cancel(): void {
    this.observing = false;
    if (this.busy) { this.lastStartedAt = 0; }
    this.generation++;
    this.request?.cancel();
    this.request = undefined;
    this.busy = false;
    this.qualityBusy = false;
  }

  private async lookup(generation: number): Promise<ExitIp | undefined> {
    const failures: ExitLookupFailure[] = [];
    for (const source of LOOKUP_URLS) {
      const request = new RoutedProbeRequest();
      this.request = request;
      try {
        const response = await request.run(this.filesDir,
          { url: source, method: 'GET', bodyMode: 'json', headers: LOOKUP_HEADERS }, TIMEOUT_MS, this.routed);
        if (generation !== this.generation) { return undefined; }
        const body = response.status === 200 ? parseLookup(response.body) : undefined;
        if (body === undefined) {
          failures.push({ source: source.split('/')[2], reason: response.status === 200 ? 'invalidResponse' : 'http',
            httpCode: response.status });
          continue;
        }
        const country = typeof body.country === 'string' ? body.country.trim() : '';
        const codeInCountry = exitCountryCode(country);
        const ipinfoOrg = source === IPINFO_URL && typeof body.org === 'string' ? body.org.trim() : '';
        const parts = ipinfoOrg !== '' ? IPINFO_ORG.exec(ipinfoOrg) : null;
        const org = body.connection?.org ?? body.connection?.isp ?? body.asn_organization ??
          body.organization ?? body.aso ?? parts?.[2] ?? ipinfoOrg;
        const asn = body.connection?.asn ?? body.asn;
        return {
          ip: body.ip ?? '',
          country: codeInCountry === '' ? country : '',
          countryCode: exitCountryCode(body.country_code) || exitCountryCode(body.cc) || codeInCountry,
          org: typeof org === 'string' ? org : '',
          asn: typeof asn === 'number' ? `AS${asn}` : (parts?.[1] ?? ''),
          source: source, checkedAt: Date.now(), route: this.route, routed: this.routed,
          bootId: response.bootId, revision: response.revision
        };
      } catch (e) {
        if (generation !== this.generation) { return undefined; }
        if (!(e instanceof RoutedProbeError) || e.reason === 'routeChanged' || e.reason === 'capacity' ||
          e.reason === 'controller' || e.reason === 'cancelled') {
          throw e as Error;
        }
        failures.push({ source: source.split('/')[2], reason: e.reason, httpCode: 0 });
      } finally {
        if (this.request === request) { this.request = undefined; }
      }
    }
    this.lookupFailures = failures;
    this.failure = failures[failures.length - 1].reason;
    return undefined;
  }

  async refresh(forceQuality: boolean = true): Promise<void> {
    if (!this.observing || this.busy) { return; }
    const generation = ++this.generation;
    this.busy = true;
    this.clearFailure();
    this.stale = this.result !== undefined;
    this.qualityFailed = false;
    this.lastStartedAt = Date.now();
    try {
      const result = await this.lookup(generation);
      if (generation !== this.generation || result === undefined) { return; }
      this.result = result;
      this.stale = false;
      await this.refreshQuality(generation, this.result, forceQuality);
    } catch (e) {
      if (generation !== this.generation) { return; }
      this.failure = e instanceof RoutedProbeError ? e.reason : 'transport';
      if (this.failure === 'routeChanged' && (forceQuality || !this.routed)) {
        this.result = undefined;
        this.quality = undefined;
      }
      this.stale = this.result !== undefined;
    } finally {
      if (generation === this.generation) { this.busy = false; }
    }
  }

  private async refreshQuality(generation: number, result: ExitIp, force: boolean): Promise<void> {
    const cached = this.qualityCache.get(result.ip);
    if (force || this.quality?.ip !== result.ip) {
      this.quality = undefined;
    }
    this.qualityFailed = false;
    if (!force && cached !== undefined && Date.now() - cached.checkedAt < QUALITY_MAX_AGE_MS) {
      this.quality = cached;
      return;
    }
    this.qualityBusy = true;
    const deadline = Date.now() + QUALITY_TIMEOUT_MS;
    try {
      for (const source of EXIT_IP_QUALITY_SOURCES) {
        if (generation !== this.generation || this.result !== result) {
          return;
        }
        if (Date.now() >= deadline) {
          break;
        }
        if (!force && (this.sourceCooldownUntil.get(source) ?? 0) > Date.now()) {
          continue;
        }
        const request = new RoutedProbeRequest();
        this.request = request;
        const startedAt = Date.now();
        try {
          const response = await request.run(this.filesDir,
            { url: exitIpQualityUrl(source, result.ip), method: 'GET', bodyMode: 'json', headers: LOOKUP_HEADERS },
            Math.min(TIMEOUT_MS, deadline - Date.now()), result.routed);
          if (generation !== this.generation || this.result !== result) {
            return;
          }
          // 质量结果按 result.ip 强校验且跨路由缓存；后台自动探测时同 boot 的无关自动组 revision 递增不应丢弃有效结果。
          if (response.bootId !== result.bootId || (force && response.revision !== result.revision)) {
            throw new RoutedProbeError('routeChanged');
          }
          if (response.status !== 200) {
            if (response.status === 429) {
              this.sourceCooldownUntil.set(source, Date.now() + QUALITY_RATE_LIMIT_COOLDOWN_MS);
            }
            hilog.warn(0x0A11, 'ArkClashExit', 'quality source=%{public}s routed=%{public}s status=%{public}d ms=%{public}d',
              source, String(result.routed), response.status, Date.now() - startedAt);
            continue;
          }
          this.sourceCooldownUntil.delete(source);
          const quality = parseExitIpQuality(response.body, result.ip, source);
          if (quality === undefined) {
            hilog.warn(0x0A11, 'ArkClashExit', 'quality source=%{public}s routed=%{public}s parsed=none len=%{public}d ms=%{public}d',
              source, String(result.routed), response.body.length, Date.now() - startedAt);
            continue;
          }
          hilog.info(0x0A11, 'ArkClashExit', 'quality source=%{public}s routed=%{public}s type=%{public}s ms=%{public}d',
            source, String(result.routed), quality.type, Date.now() - startedAt);
          this.quality = quality;
          if (this.qualityCache.size >= QUALITY_CACHE_LIMIT && !this.qualityCache.has(result.ip)) {
            for (const oldest of this.qualityCache.keys()) {
              this.qualityCache.delete(oldest);
              break;
            }
          }
          this.qualityCache.set(result.ip, quality);
          return;
        } catch (e) {
          if (generation !== this.generation) {
            return;
          }
          if (e instanceof RoutedProbeError && e.reason === 'routeChanged') {
            throw e;
          }
          if (e instanceof RoutedProbeError && (e.reason === 'capacity' || e.reason === 'controller' ||
            e.reason === 'cancelled')) {
            break;
          }
          const reason = e instanceof RoutedProbeError ? e.reason : 'error';
          hilog.warn(0x0A11, 'ArkClashExit', 'quality source=%{public}s routed=%{public}s err=%{public}s ms=%{public}d',
            source, String(result.routed), reason, Date.now() - startedAt);
        } finally {
          if (this.request === request) {
            this.request = undefined;
          }
        }
      }
      this.qualityFailed = true;
    } finally {
      if (generation === this.generation) {
        this.qualityBusy = false;
      }
    }
  }
}

export function flagOf(countryCode: string): string {
  const upper = exitCountryCode(countryCode);
  if (upper === '') {
    return '';
  }
  // 鸿蒙中文系统字体不绘制台湾地区旗表情，展示时回退为中国国旗。
  const normalized = upper === 'TW' ? 'CN' : upper;
  return String.fromCodePoint(0x1F1E6 + normalized.charCodeAt(0) - 65, 0x1F1E6 + normalized.charCodeAt(1) - 65);
}

export const exitIpProbe: ExitIpProbe = new ExitIpProbe();
