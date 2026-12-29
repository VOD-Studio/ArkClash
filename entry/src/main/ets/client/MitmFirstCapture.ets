import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { call } from '../shared/ControllerRequest';
import { ControllerSocket, ControllerSocketState } from '../shared/ControllerSocket';
import { MitmCaptureSummary } from './MitmCaptures';
import { MitmScope } from './MitmScope';

const GUIDE_KEY = 'mitmFirstCapture';
const HTTPS_FILTER = 'url=%5Ehttps%3A%2F%2F';
type GuidePhase = 'new' | 'active' | 'later' | 'done';

interface GuideEvent {
  type: string;
  entry?: MitmCaptureSummary;
}

interface GuideEntries {
  entries: MitmCaptureSummary[];
}

// 自定义重放没有 replayed_from，但和普通重放一样没有实际入站连接。
export function isCapturedHttps(entry: MitmCaptureSummary): boolean {
  return entry.is_tls && entry.connection_id > 0 && entry.replayed_from === null;
}

@ObservedV2
export class MitmFirstCapture {
  @Trace phase: GuidePhase = 'new';
  private prefs?: preferences.Preferences;
  private loading?: Promise<void>;

  load(context: common.UIAbilityContext): Promise<void> {
    if (this.loading === undefined) {
      this.loading = this.restore(context);
    }
    return this.loading;
  }

  private async restore(context: common.UIAbilityContext): Promise<void> {
    try {
      this.prefs = await preferences.getPreferences(context, { name: 'settings' });
      const saved = await this.prefs.get(GUIDE_KEY, 'new');
      if (saved === 'active' || saved === 'later' || saved === 'done') {
        this.phase = saved;
      }
    } catch (_error) {
      // 偏好不可用时只保留本次进程的引导进度，不影响抓包。
    }
  }

  offer(scope: MitmScope): void {
    if (this.phase === 'new' && scope.tlsEnabled && !scope.tlsTargets && !scope.httpTargets) {
      this.setPhase('active');
    }
  }

  setPhase(phase: GuidePhase): void {
    if (this.phase === phase || this.phase === 'done') { return; }
    this.phase = phase;
    const prefs = this.prefs;
    if (prefs !== undefined) {
      prefs.put(GUIDE_KEY, phase).then((): Promise<void> => prefs.flush()).catch((): void => {});
    }
  }
}

export const mitmFirstCapture: MitmFirstCapture = new MitmFirstCapture();

/** 只在总览的首次引导等待 HTTPS 时订阅，首条命中后立即退订，不在 UI 里保留抓包列表。 */
export class FirstHttpsWatch {
  private socket?: ControllerSocket;
  private generation: number = 0;

  stop(): void {
    ++this.generation;
    this.socket?.stop();
    this.socket = undefined;
  }

  start(filesDir: string, live: boolean, entryCount: number, onFirst: () => void): void {
    this.stop();
    const gen = this.generation;
    const finish = (): void => {
      if (gen !== this.generation) { return; }
      this.stop();
      onFirst();
    };
    const snapshot = (): void => {
      this.checkSnapshot(gen, filesDir, entryCount, finish).catch((): void => {});
    };
    if (!live) {
      if (entryCount > 0) { snapshot(); }
      return;
    }
    this.socket = new ControllerSocket(`/mitm/captures/stream?${HTTPS_FILTER}`, (text: string): void => {
      let frame: GuideEvent;
      try { frame = JSON.parse(text) as GuideEvent; } catch (_error) { return; }
      if (frame.type === 'lagged') { snapshot(); }
      else if (frame.entry !== undefined && isCapturedHttps(frame.entry)) { finish(); }
    }, (state: ControllerSocketState): void => {
      if (state === 'open') { snapshot(); }
    });
    this.socket.start(filesDir);
  }

  private async checkSnapshot(gen: number, filesDir: string, count: number, finish: () => void): Promise<void> {
    // 先订阅再读一页，覆盖从后台回来或建立订阅期间收到的请求。仅在前面全是重放时继续翻页。
    let since = 0;
    const limit = 16;
    do {
      const path = `/mitm/captures?${HTTPS_FILTER}&limit=${limit}&since_id=${since}`;
      const raw = await call(filesDir, http.RequestMethod.GET, path);
      if (gen !== this.generation) { return; }
      const entries = (JSON.parse(raw) as GuideEntries).entries;
      if (entries.some(isCapturedHttps)) { finish(); return; }
      if (entries.length < limit) { return; }
      since = entries[entries.length - 1].id;
      count -= entries.length;
    } while (count > 0);
  }
}
