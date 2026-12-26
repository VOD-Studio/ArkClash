import { DEFAULT_INTERVAL_MINUTES, SubscriptionState } from '../../shared/profiles/Store';

@ObservedV2
export class ProfileItem {
  @Trace id: string = '';
  @Trace name: string = '';
  @Trace nameEdited: boolean = false;
  @Trace subscription: string = '';
  @Trace type: string = '';
  @Trace url: string = '';
  @Trace ageSecretKey: string = '';
  @Trace autoUpdate: boolean = true;
  @Trace intervalMinutes: number = DEFAULT_INTERVAL_MINUTES;
  @Trace intervalHours: number = DEFAULT_INTERVAL_MINUTES / 60;
  @Trace state: SubscriptionState = { updatedAt: 0, failures: 0 };
  @Trace updating: boolean = false;
  @Trace contentRevision: string = '';
  @Trace updatedAt: number = 0;

  get isSubscription(): boolean {
    return this.subscription !== '';
  }
}

export interface ProfileEdit {
  name: string;
  url: string;
  ageSecretKey?: string;
  autoUpdate: boolean;
  intervalMinutes?: number;
  intervalHours?: number;
  content?: string;
  baseContentRevision?: string;
  baseName?: string;
  baseUrl?: string;
  baseAgeSecretKey?: string;
}

export interface ProfileBatchFailure {
  id: string;
  name: string;
  error: string;
  line?: number;
}

export interface ProfileBatchResult {
  total: number;
  succeeded: number;
  skipped: number;
  failures: ProfileBatchFailure[];
}

export interface ProfileLinkEntry {
  source: string;
  line: number;
}

export interface ProfileLinkInput {
  entries: ProfileLinkEntry[];
  skipped: number;
  errors: number[];
}

function sameSubscriptionState(a: SubscriptionState, b: SubscriptionState): boolean {
  if (a === b) {
    return true;
  }
  if (a.updatedAt !== b.updatedAt || a.failures !== b.failures || a.error !== b.error ||
    a.failedAt !== b.failedAt || a.name !== b.name) {
    return false;
  }
  if (a.usage === b.usage) {
    return true;
  }
  if (a.usage === undefined || b.usage === undefined) {
    return false;
  }
  return a.usage.upload === b.usage.upload && a.usage.download === b.usage.download &&
    a.usage.total === b.usage.total && a.usage.expire === b.usage.expire;
}

export function mergeProfileItem(previous: ProfileItem | undefined, fresh: ProfileItem): ProfileItem {
  if (previous === undefined) { return fresh; }
  // 仅在字段实际变化时写入 @Trace 属性，避免无变更的后台刷新唤醒离屏配置页与首页。
  if (previous.name !== fresh.name) { previous.name = fresh.name; }
  if (previous.nameEdited !== fresh.nameEdited) { previous.nameEdited = fresh.nameEdited; }
  if (previous.subscription !== fresh.subscription) { previous.subscription = fresh.subscription; }
  if (previous.type !== fresh.type) { previous.type = fresh.type; }
  if (previous.url !== fresh.url) { previous.url = fresh.url; }
  if (previous.ageSecretKey !== fresh.ageSecretKey) { previous.ageSecretKey = fresh.ageSecretKey; }
  if (previous.autoUpdate !== fresh.autoUpdate) { previous.autoUpdate = fresh.autoUpdate; }
  if (previous.intervalMinutes !== fresh.intervalMinutes) { previous.intervalMinutes = fresh.intervalMinutes; }
  if (previous.intervalHours !== fresh.intervalHours) { previous.intervalHours = fresh.intervalHours; }
  if (!sameSubscriptionState(previous.state, fresh.state)) { previous.state = fresh.state; }
  if (previous.contentRevision !== fresh.contentRevision) { previous.contentRevision = fresh.contentRevision; }
  if (previous.updatedAt !== fresh.updatedAt) { previous.updatedAt = fresh.updatedAt; }
  return previous;
}
