import { fileIo } from '@kit.CoreFileKit';
import { ControllerSocket } from './ControllerSocket';

// 文件名和字段与内核 core/internal/usage 一致，两边一起改。
const USAGE_FILE = 'traffic-usage.json';
const HOUR_MS = 3600000;
const DAY_MS = 86400000;
export const USAGE_DAYS = 7;

export type TrafficRange = 'today' | 'week' | 'month';

export interface TrafficUsageHour {
  hour: number;
  upload: number;
  download: number;
}

export interface TrafficNamedUsage {
  name: string;
  upload: number;
  download: number;
}

export interface TrafficDayBreakdown {
  day: number;
  outbounds: TrafficNamedUsage[];
  domains: TrafficNamedUsage[];
}

export interface TrafficUsageSnapshot {
  hours: TrafficUsageHour[];
  days: TrafficDayBreakdown[];
}

export interface TrafficBarPoint {
  key: string;
  label: string;
  upload: number;
  download: number;
  total: number;
}

export interface TrafficRangeReport {
  download: number;
  upload: number;
  total: number;
  bars: TrafficBarPoint[];
  outbounds: TrafficNamedUsage[];
  domains: TrafficNamedUsage[];
}

interface TrafficUsageDocument {
  version: number;
  hours: TrafficUsageHour[];
  days?: TrafficDayBreakdown[];
}

function usageCount(value: number): boolean {
  return Number.isSafeInteger(value) && value >= 0;
}

function validNamedUsage(item: TrafficNamedUsage): boolean {
  return typeof item.name === 'string' && item.name !== '' &&
    usageCount(item.upload) && usageCount(item.download);
}

function normalizeBreakdowns(raw: TrafficDayBreakdown[] | undefined): TrafficDayBreakdown[] {
  if (!Array.isArray(raw)) {
    return [];
  }
  const result: TrafficDayBreakdown[] = [];
  for (const entry of raw) {
    if (entry === null || typeof entry !== 'object' || !usageCount(entry.day)) {
      continue;
    }
    const outbounds = Array.isArray(entry.outbounds) ?
      entry.outbounds.filter((item: TrafficNamedUsage): boolean => validNamedUsage(item)) : [];
    const domains = Array.isArray(entry.domains) ?
      entry.domains.filter((item: TrafficNamedUsage): boolean => validNamedUsage(item)) : [];
    result.push({ day: entry.day, outbounds: outbounds, domains: domains });
  }
  return result;
}

export function parseTrafficUsageSnapshot(text: string): TrafficUsageSnapshot {
  const parsed = JSON.parse(text) as TrafficUsageDocument;
  if (parsed.version !== 1 || !Array.isArray(parsed.hours) || !parsed.hours.every((item: TrafficUsageHour): boolean =>
    usageCount(item.hour) && usageCount(item.upload) && usageCount(item.download))) {
    throw new Error('usage_invalid_data');
  }
  return {
    hours: parsed.hours,
    days: normalizeBreakdowns(parsed.days)
  };
}

export function parseTrafficUsage(text: string): TrafficUsageHour[] {
  return parseTrafficUsageSnapshot(text).hours;
}

/** 按本地日期汇总最近 7 天的上下行合计，末项是今天。小时桶按起始时刻归属日期，半小时时区的零点前后最多偏半小时。 */
export function dailyTrafficUsage(hours: TrafficUsageHour[], now: number): number[] {
  const midnight = new Date(now);
  midnight.setHours(0, 0, 0, 0);
  midnight.setDate(midnight.getDate() - (USAGE_DAYS - 1));
  // 8 个本地零点围出 7 天；逐日推进日期，夏令时切换日也对齐零点。
  const starts: number[] = [];
  for (let edge = 0; edge <= USAGE_DAYS; edge++) {
    starts.push(midnight.getTime());
    midnight.setDate(midnight.getDate() + 1);
  }
  const days: number[] = [];
  for (let day = 0; day < USAGE_DAYS; day++) {
    let total = 0;
    for (const item of hours) {
      const at = item.hour * HOUR_MS;
      if (at >= starts[day] && at < starts[day + 1]) { total += item.upload + item.download; }
    }
    days.push(total);
  }
  return days;
}

function sumHoursInWindow(hours: TrafficUsageHour[], startMs: number, endMs: number): TrafficNamedUsage {
  let upload = 0;
  let download = 0;
  for (const item of hours) {
    const at = item.hour * HOUR_MS;
    if (at >= startMs && at < endMs) {
      upload += item.upload;
      download += item.download;
    }
  }
  return { name: '', upload: upload, download: download };
}

function aggregateBreakdowns(days: TrafficDayBreakdown[], startMs: number, endMs: number,
  pick: (day: TrafficDayBreakdown) => TrafficNamedUsage[], limit: number): TrafficNamedUsage[] {
  const firstDay = Math.floor(startMs / DAY_MS);
  const lastDay = Math.floor(Math.max(startMs, endMs - 1) / DAY_MS);
  const totals: Map<string, TrafficNamedUsage> = new Map<string, TrafficNamedUsage>();
  for (const entry of days) {
    if (entry.day < firstDay || entry.day > lastDay) {
      continue;
    }
    for (const item of pick(entry)) {
      const existing = totals.get(item.name);
      if (existing === undefined) {
        totals.set(item.name, { name: item.name, upload: item.upload, download: item.download });
      } else {
        existing.upload += item.upload;
        existing.download += item.download;
      }
    }
  }
  const list = Array.from<TrafficNamedUsage>(totals.values());
  list.sort((a: TrafficNamedUsage, b: TrafficNamedUsage): number =>
    (b.upload + b.download) - (a.upload + a.download) || a.name.localeCompare(b.name));
  return list.slice(0, limit);
}

const WEEKDAY_SHORT: string[] = ['日', '一', '二', '三', '四', '五', '六'];

/** 按「今天 / 7 天 / 30 天」计算分柱、上下行汇总及按出口/域名 Top-N 排行。 */
export function trafficRangeReport(hours: TrafficUsageHour[], breakdowns: TrafficDayBreakdown[],
  range: TrafficRange, now: number): TrafficRangeReport {
  const todayStart = new Date(now);
  todayStart.setHours(0, 0, 0, 0);
  const todayEnd = new Date(todayStart.getTime());
  todayEnd.setDate(todayEnd.getDate() + 1);

  const bars: TrafficBarPoint[] = [];
  let windowStart = todayStart.getTime();
  const windowEnd = todayEnd.getTime();

  if (range === 'today') {
    for (let slot = 0; slot < 6; slot++) {
      // 末桶收尾对齐次日本地零点，避免夏令时 23/25 小时切换日多算或漏算 1 小时。
      const slotStart = Math.min(windowStart + slot * 4 * HOUR_MS, windowEnd);
      const slotEnd = slot === 5 ? windowEnd : Math.min(slotStart + 4 * HOUR_MS, windowEnd);
      const sum = sumHoursInWindow(hours, slotStart, slotEnd);
      bars.push({
        key: `h-${slot}`,
        label: slot === 0 ? '0 时' : `${slot * 4}`,
        upload: sum.upload,
        download: sum.download,
        total: sum.upload + sum.download
      });
    }
  } else if (range === 'week') {
    const startDate = new Date(todayStart.getTime());
    startDate.setDate(startDate.getDate() - 6);
    windowStart = startDate.getTime();
    for (let i = 0; i < 7; i++) {
      const d0 = new Date(startDate.getTime());
      d0.setDate(d0.getDate() + i);
      const d1 = new Date(d0.getTime());
      d1.setDate(d1.getDate() + 1);
      const sum = sumHoursInWindow(hours, d0.getTime(), d1.getTime());
      bars.push({
        key: `d-${i}`,
        label: WEEKDAY_SHORT[d0.getDay()],
        upload: sum.upload,
        download: sum.download,
        total: sum.upload + sum.download
      });
    }
  } else {
    const startDate = new Date(todayStart.getTime());
    startDate.setDate(startDate.getDate() - 29);
    windowStart = startDate.getTime();
    // 30 天按 4 个周期桶汇总（前 3 桶各 7 天，末桶 9 天覆盖至今日）。
    const spans: number[] = [7, 7, 7, 9];
    let cursor = new Date(startDate.getTime());
    for (let i = 0; i < spans.length; i++) {
      const next = new Date(cursor.getTime());
      next.setDate(next.getDate() + spans[i]);
      const sum = sumHoursInWindow(hours, cursor.getTime(), next.getTime());
      bars.push({
        key: `w-${i}`,
        label: `${i + 1} 周`,
        upload: sum.upload,
        download: sum.download,
        total: sum.upload + sum.download
      });
      cursor = next;
    }
  }

  let download = 0;
  let upload = 0;
  for (const bar of bars) {
    download += bar.download;
    upload += bar.upload;
  }
  return {
    download: download,
    upload: upload,
    total: download + upload,
    bars: bars,
    outbounds: aggregateBreakdowns(breakdowns, windowStart, windowEnd,
      (day: TrafficDayBreakdown): TrafficNamedUsage[] => day.outbounds, 12),
    domains: aggregateBreakdowns(breakdowns, windowStart, windowEnd,
      (day: TrafficDayBreakdown): TrafficNamedUsage[] => day.domains, 16)
  };
}

/** 首页流量使用卡与流量统计页共用数据源：先读内核落盘文件，内核运行时再订阅推送；页面不可见就退订。 */
@ObservedV2
export class TrafficUsage {
  // 空数组表示还没读到数据。
  @Trace days: number[] = [];
  @Trace revision: number = 0;
  private hours?: TrafficUsageHour[];
  private breakdowns: TrafficDayBreakdown[] = [];
  private bootId: string = '';
  private socket?: ControllerSocket;
  private generation: number = 0;
  // 推送帧比文件新，之后才读完的文件结果要丢掉。
  private frames: number = 0;
  private consumers: Set<string> = new Set<string>();

  observe(filesDir: string, visible: boolean, ready: boolean, bootId: string, consumer: string = 'dashboard'): void {
    if (visible) {
      this.consumers.add(consumer);
    } else {
      this.consumers.delete(consumer);
    }
    if (this.consumers.size === 0) {
      this.stopStream();
      return;
    }
    if (!ready || bootId !== this.bootId || this.socket?.state === 'failed') {
      this.stopStream();
    }
    this.bootId = bootId;
    // 离页期间可能跨天，先用手头的数据重新归类。
    this.publish();
    if (this.socket !== undefined) { return; }
    this.load(filesDir);
    if (ready) { this.start(filesDir); }
  }

  stop(consumer: string = 'dashboard'): void {
    this.consumers.delete(consumer);
    if (this.consumers.size === 0) {
      this.stopStream();
    }
  }

  report(range: TrafficRange, now: number = Date.now()): TrafficRangeReport {
    return trafficRangeReport(this.hours ?? [], this.breakdowns, range, now);
  }

  private stopStream(): void {
    ++this.generation;
    const socket = this.socket;
    this.socket = undefined;
    socket?.stop();
  }

  private start(filesDir: string): void {
    const generation = ++this.generation;
    const socket = new ControllerSocket('/arkclash/usage', (text: string): void => {
      if (generation !== this.generation) { return; }
      try {
        const snapshot = parseTrafficUsageSnapshot(text);
        this.hours = snapshot.hours;
        this.breakdowns = snapshot.days;
      } catch (_error) {
        socket.fail('usage_invalid_data');
        return;
      }
      this.frames++;
      this.publish();
    });
    this.socket = socket;
    socket.start(filesDir);
  }

  private async load(filesDir: string): Promise<void> {
    const frames = this.frames;
    try {
      const path = `${filesDir}/${USAGE_FILE}`;
      const snapshot: TrafficUsageSnapshot = await fileIo.access(path) ?
        parseTrafficUsageSnapshot(await fileIo.readText(path)) : { hours: [], days: [] };
      if (frames !== this.frames) { return; }
      this.hours = snapshot.hours;
      this.breakdowns = snapshot.days;
      this.publish();
    } catch (_error) {
      // 读不出缓存时保持原样，内核推送到达后覆盖。
    }
  }

  private publish(): void {
    if (this.hours !== undefined) {
      this.days = dailyTrafficUsage(this.hours, Date.now());
      ++this.revision;
    }
  }
}

export const trafficUsage: TrafficUsage = new TrafficUsage();
