import { hilog } from '@kit.PerformanceAnalysisKit';
import { ProxySummaryReference } from './Controller';
import { ExitLookup, ExitLookupFailure } from './ExitLookup';
import { ExitRoute } from './ExitRoute';
import { exitCountryCode, ExitIdentity } from './ExitSources';
import { PROBE_CONFIRM_MS, PROBE_SETTLE_MS, PROBE_THROTTLE_MS, RoutedProbeRequest,
  transientProbeFailure } from './RoutedProbe';
import { ProbeStamp, RoutedProbeError, RoutedProbeFailure } from './ProbeProtocol';
import { EXIT_IP_QUALITY_SOURCES, ExitIpQuality, exitIpQualityUrl, parseExitIpQuality } from './ExitIpQuality';

const LOOKUP_HEADERS: Record<string, string> = { 'Accept': 'application/json', 'User-Agent': 'ArkClash' };
const TIMEOUT_MS = 5000;
const REFRESH_MS = 60000;
const REUSE_MS = 30 * 60 * 1000;
const QUALITY_MAX_AGE_MS = 3 * 24 * 60 * 60 * 1000;
const QUALITY_TIMEOUT_MS = 15000;
const QUALITY_CACHE_LIMIT = 32;
const QUALITY_RATE_LIMIT_COOLDOWN_MS = 30 * 60 * 1000;

export interface ExitIp extends ExitIdentity {
  source: string;
  checkedAt: number;
  route: string;
  routed: boolean;
  bootId: string;
  revision: number;
}

function combineExit(identity: ExitIdentity, previous: ExitIdentity | undefined, source: string, checkedAt: number,
  route: string, routed: boolean, bootId: string, revision: number): ExitIp {
  const same = previous?.ip === identity.ip ? previous : undefined;
  const compatible = identity.countryCode === '' || same?.countryCode === identity.countryCode;
  const networkMatches = identity.org === '' || identity.org === same?.org;
  return {
    ip: identity.ip, country: identity.country || (compatible ? same?.country ?? '' : ''),
    countryCode: identity.countryCode || (identity.country === '' ? same?.countryCode ?? '' : ''),
    org: identity.org || same?.org || '', asn: identity.asn || (networkMatches ? same?.asn ?? '' : ''),
    source: source, checkedAt: checkedAt, route: route, routed: routed,
    bootId: bootId, revision: revision
  };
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
  @Trace routed: boolean = false;
  private generation: number = 0;
  private filesDir: string = '';
  private route: string = '';
  private stamp?: ProbeStamp;
  private observing: boolean = false;
  private lastStartedAt: number = 0;
  private moving: boolean = false;
  private timer: number = -1;
  private confirm?: () => void;
  private proof: ExitRoute = new ExitRoute();
  private lookup?: ExitLookup;
  private request?: RoutedProbeRequest;
  private qualityCache: Map<string, ExitIpQuality> = new Map();
  private sourceCooldownUntil: Map<string, number> = new Map();

  get failed(): boolean { return this.failure !== ''; }

  get current(): ExitIp | undefined { return this.stale ? undefined : this.result; }

  updatePicks(route: string, picks: Map<string, ProxySummaryReference>): void {
    if (this.observing && route === this.route) { this.proof.update(picks); }
  }

  private clearFailure(): void {
    this.failure = '';
    if (this.lookupFailures.length > 0) { this.lookupFailures = []; }
  }

  observe(filesDir: string, route: string, routed: boolean, active: boolean, stamp?: ProbeStamp): void {
    const transition = routed !== this.routed || filesDir !== this.filesDir;
    const changed = transition || route !== this.route || stamp?.scope !== this.stamp?.scope;
    if (changed) {
      this.moving = !transition && routed && stamp !== undefined && stamp.scope === this.stamp?.scope;
      const started = this.lastStartedAt;
      this.cancel();
      this.proof.move(this.moving);
      this.filesDir = filesDir;
      this.route = route;
      this.routed = routed;
      this.stamp = stamp;
      if (transition || !routed) {
        this.result = undefined;
        this.quality = undefined;
      }
      this.stale = this.result !== undefined;
      this.qualityFailed = false;
      this.clearFailure();
      this.lastStartedAt = this.moving ? started : 0;
    }
    if (!active) { this.cancel(); return; }
    const entering = !this.observing;
    this.observing = true;
    if (this.busy || this.timer !== -1 || (!changed && !entering)) { return; }
    if (this.moving) {
      this.timer = setTimeout((): void => {
        this.timer = -1;
        this.revalidate();
      }, PROBE_SETTLE_MS);
      return;
    }
    const throttled = this.lookupFailures.some((item: ExitLookupFailure): boolean => item.httpCode === 429);
    const age = Date.now() - this.lastStartedAt;
    if (changed || this.lastStartedAt === 0 || age < 0 || (this.failed && (!throttled || age >= REFRESH_MS)) ||
      (this.current !== undefined && Date.now() - this.current.checkedAt >= REUSE_MS)) {
      this.refresh(false);
    } else if (this.current !== undefined && this.quality === undefined && !this.qualityFailed) {
      this.completeQuality(this.generation, this.current, false);
    }
  }

  cancel(): void {
    this.observing = false;
    if (this.busy && this.current === undefined) { this.lastStartedAt = 0; }
    this.generation++;
    clearTimeout(this.timer);
    this.finishConfirmation();
    this.proof.cancel();
    this.lookup?.cancel();
    this.lookup = undefined;
    this.request?.cancel();
    this.request = undefined;
    this.busy = false;
    this.qualityBusy = false;
  }

  private async revalidate(): Promise<void> {
    const generation = this.generation;
    const stamp = this.stamp;
    const previous = this.result;
    if (this.proof.reusable && previous !== undefined && stamp !== undefined &&
      previous.bootId === stamp.bootId && Date.now() >= previous.checkedAt && Date.now() - previous.checkedAt < REUSE_MS) {
      const same = await this.proof.check(this.filesDir, previous.source, stamp, false);
      if (generation !== this.generation) { return; }
      if (same) {
        this.moving = false;
        this.result = combineExit(previous, undefined, previous.source, previous.checkedAt, this.route, true,
          stamp.bootId, stamp.revision);
        this.stale = false;
        if (this.quality === undefined) { await this.completeQuality(generation, this.result, false); }
        return;
      }
    }
    const remaining = this.lastStartedAt + PROBE_THROTTLE_MS - Date.now();
    if (remaining > 0 && remaining <= PROBE_THROTTLE_MS) {
      this.timer = setTimeout((): void => { this.refresh(false); }, remaining);
    } else {
      this.refresh(false);
    }
  }

  private async detect(generation: number): Promise<ExitIp | undefined> {
    for (let attempt = 0; attempt < 2; attempt++) {
      const lookup = new ExitLookup();
      this.lookup = lookup;
      const answer = await lookup.run(this.filesDir, this.routed);
      if (generation !== this.generation) { return undefined; }
      this.lookup = undefined;
      if (answer !== undefined) {
        const stamp = this.stamp;
        if (stamp !== undefined) {
          if (answer.bootId !== stamp.bootId || answer.revision !== stamp.revision) {
            throw new RoutedProbeError('routeChanged');
          }
          if (!answer.redirected) { this.proof.check(this.filesDir, answer.source, stamp, true); }
        }
        return combineExit(answer.identity, this.result, answer.source, Date.now(), this.route, this.routed,
          answer.bootId, answer.revision);
      }
      const transient = lookup.failures.every((item: ExitLookupFailure): boolean =>
        item.httpCode === 0 && transientProbeFailure(item.reason));
      if (attempt !== 0 || !transient) {
        this.lookupFailures = lookup.failures;
        this.failure = lookup.failures[lookup.failures.length - 1].reason;
        return undefined;
      }
      await new Promise<void>((resolve): void => {
        this.confirm = resolve;
        this.timer = setTimeout((): void => this.finishConfirmation(), PROBE_CONFIRM_MS);
      });
      if (generation !== this.generation) { return undefined; }
    }
    return undefined;
  }

  private finishConfirmation(): void {
    this.timer = -1;
    this.confirm?.();
    this.confirm = undefined;
  }

  async refresh(forceQuality: boolean = true): Promise<void> {
    if (!this.observing || this.busy) { return; }
    const generation = ++this.generation;
    clearTimeout(this.timer);
    this.timer = -1;
    this.proof.clearMeasurement();
    this.moving = false;
    this.busy = true;
    this.clearFailure();
    this.stale = this.result !== undefined;
    this.qualityFailed = false;
    this.lastStartedAt = Date.now();
    try {
      const result = await this.detect(generation);
      if (generation !== this.generation || result === undefined) { return; }
      this.result = result;
      this.stale = false;
      await this.completeQuality(generation, this.result, forceQuality);
    } catch (e) {
      if (generation === this.generation) { this.fail(e as Error, forceQuality); }
    } finally {
      if (generation === this.generation) {
        this.lookup = undefined;
        this.busy = false;
      }
    }
  }

  private fail(error: Error, force: boolean): void {
    this.failure = error instanceof RoutedProbeError ? error.reason : 'transport';
    if (this.failure === 'routeChanged' && (force || !this.routed)) {
      this.result = undefined;
      this.quality = undefined;
    }
    this.stale = this.result !== undefined;
  }

  private async completeQuality(generation: number, result: ExitIp, force: boolean): Promise<void> {
    this.busy = true;
    try {
      await this.refreshQuality(generation, result, force);
    } catch (e) {
      if (generation === this.generation) { this.fail(e as Error, force); }
    } finally {
      if (generation === this.generation) { this.busy = false; }
    }
  }

  private applyQuality(result: ExitIp, quality: ExitIpQuality): void {
    this.quality = quality;
    // trace 只有 IP 与地区；已有的同地址质量响应还可能给出运营商和 ASN。
    if ((!result.org && quality.org) || (!result.asn && quality.asn) || (!result.countryCode && quality.countryCode)) {
      this.result = combineExit(result, quality, result.source, result.checkedAt, result.route, result.routed,
        result.bootId, result.revision);
    }
  }

  private async refreshQuality(generation: number, result: ExitIp, force: boolean): Promise<void> {
    const cached = this.qualityCache.get(result.ip);
    if (force || this.quality?.ip !== result.ip) { this.quality = undefined; }
    this.qualityFailed = false;
    if (!force && cached !== undefined && Date.now() - cached.checkedAt < QUALITY_MAX_AGE_MS) {
      this.applyQuality(result, cached);
      return;
    }
    this.qualityBusy = true;
    const deadline = Date.now() + QUALITY_TIMEOUT_MS;
    try {
      for (const source of EXIT_IP_QUALITY_SOURCES) {
        if (generation !== this.generation || this.result !== result) { return; }
        if (Date.now() >= deadline) { break; }
        if (!force && (this.sourceCooldownUntil.get(source) ?? 0) > Date.now()) { continue; }
        const request = new RoutedProbeRequest();
        this.request = request;
        const startedAt = Date.now();
        try {
          const response = await request.run(this.filesDir,
            { url: exitIpQualityUrl(source, result.ip), method: 'GET', bodyMode: 'json', headers: LOOKUP_HEADERS },
            Math.min(TIMEOUT_MS, deadline - Date.now()), result.routed);
          if (generation !== this.generation || this.result !== result) { return; }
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
          this.applyQuality(result, quality);
          if (this.qualityCache.size >= QUALITY_CACHE_LIMIT && !this.qualityCache.has(result.ip)) {
            for (const oldest of this.qualityCache.keys()) {
              this.qualityCache.delete(oldest);
              break;
            }
          }
          this.qualityCache.set(result.ip, quality);
          return;
        } catch (e) {
          if (generation !== this.generation) { return; }
          if (e instanceof RoutedProbeError && e.reason === 'routeChanged') { throw e; }
          if (e instanceof RoutedProbeError && (e.reason === 'capacity' || e.reason === 'controller' ||
            e.reason === 'cancelled')) { break; }
          const reason = e instanceof RoutedProbeError ? e.reason : 'error';
          hilog.warn(0x0A11, 'ArkClashExit', 'quality source=%{public}s routed=%{public}s err=%{public}s ms=%{public}d',
            source, String(result.routed), reason, Date.now() - startedAt);
        } finally {
          if (this.request === request) { this.request = undefined; }
        }
      }
      this.qualityFailed = true;
    } finally {
      if (generation === this.generation) { this.qualityBusy = false; }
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
