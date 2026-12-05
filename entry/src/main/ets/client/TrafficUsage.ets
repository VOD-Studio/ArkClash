import { fileIo } from '@kit.CoreFileKit';
import { ControllerSocket } from './ControllerSocket';

// 文件名和字段与内核 core/internal/usage 一致，两边一起改。
const USAGE_FILE = 'traffic-usage.json';
const HOUR_MS = 3600000;
export const USAGE_DAYS = 7;

export interface TrafficUsageHour {
  hour: number;
  upload: number;
  download: number;
}

interface TrafficUsageDocument {
  version: number;
  hours: TrafficUsageHour[];
}

function usageCount(value: number): boolean {
  return Number.isSafeInteger(value) && value >= 0;
}

export function parseTrafficUsage(text: string): TrafficUsageHour[] {
  const parsed = JSON.parse(text) as TrafficUsageDocument;
  if (parsed.version !== 1 || !Array.isArray(parsed.hours) || !parsed.hours.every((item: TrafficUsageHour): boolean =>
    usageCount(item.hour) && usageCount(item.upload) && usageCount(item.download))) {
    throw new Error('usage_invalid_data');
  }
  return parsed.hours;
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

/** 首页流量使用卡的数据：先读内核落盘的文件，内核在运行时再订阅推送；页面不可见就退订。 */
@ObservedV2
export class TrafficUsage {
  // 空数组表示还没读到数据。
  @Trace days: number[] = [];
  private hours?: TrafficUsageHour[];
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
        this.hours = parseTrafficUsage(text);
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
      const hours = await fileIo.access(path) ? parseTrafficUsage(await fileIo.readText(path)) : [];
      if (frames !== this.frames) { return; }
      this.hours = hours;
      this.publish();
    } catch (_error) {
      // 读不出缓存时保持原样，内核推送到达后覆盖。
    }
  }

  private publish(): void {
    if (this.hours !== undefined) {
      this.days = dailyTrafficUsage(this.hours, Date.now());
    }
  }
}

export const trafficUsage: TrafficUsage = new TrafficUsage();
