import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { wifiManager } from '@kit.ConnectivityKit';

const PREF_TRUSTED_WIFI_ENABLED = 'trustedWifiEnabled';
const PREF_TRUSTED_WIFI_SSIDS = 'trustedWifiSsids';
const UNKNOWN_SSID = 'unknown ssid';
const MAX_TRUSTED_SSIDS = 32;

export function normalizeWifiSsid(raw: string): string {
  const trimmed = raw.trim().replace(/^"+|"+$/g, '');
  if (trimmed === '' || trimmed.toLowerCase().includes(UNKNOWN_SSID)) {
    return '';
  }
  return trimmed;
}

export function parseTrustedWifiList(raw: string): string[] {
  if (raw.trim() === '') {
    return [];
  }
  try {
    const parsed = JSON.parse(raw) as string[];
    if (!Array.isArray(parsed)) {
      return [];
    }
    const seen = new Set<string>();
    const result: string[] = [];
    for (const item of parsed) {
      if (typeof item !== 'string') { continue; }
      const clean = normalizeWifiSsid(item);
      if (clean !== '' && !seen.has(clean)) {
        seen.add(clean);
        result.push(clean);
      }
      if (result.length >= MAX_TRUSTED_SSIDS) { break; }
    }
    return result;
  } catch (_error) {
    return [];
  }
}

// 信任 Wi-Fi 按需运行状态：只依赖已声明的 GET_WIFI_INFO，无额外位置权限。
@ObservedV2
export class TrustedWifiState {
  @Trace enabled: boolean = false;
  @Trace ssids: string[] = [];
  @Trace currentSsid: string = '';
  @Trace nearbySsids: string[] = [];
  private prefs?: preferences.Preferences;
  private watching: boolean = false;
  private onTrustedConnected?: () => void;
  private readonly wifiChanged = (state: number): void => {
    // 1 表示已连接 Wi-Fi，0 表示断开。
    if (state === 1) {
      this.refreshCurrent().then((): void => {
        if (this.enabled && this.currentSsid !== '' && this.ssids.includes(this.currentSsid)) {
          this.onTrustedConnected?.();
        }
      }).catch((): void => {});
    } else {
      this.currentSsid = '';
    }
  };

  restore(context: common.UIAbilityContext, onTrustedConnected?: () => void,
    sharedPrefs?: preferences.Preferences): void {
    if (onTrustedConnected !== undefined) {
      this.onTrustedConnected = onTrustedConnected;
    }
    this.prefs = sharedPrefs ?? preferences.getPreferencesSync(context, { name: 'settings' });
    this.enabled = this.prefs.getSync(PREF_TRUSTED_WIFI_ENABLED, false) as boolean;
    this.ssids = parseTrustedWifiList(this.prefs.getSync(PREF_TRUSTED_WIFI_SSIDS, '') as string);
    this.refreshCurrent().catch((): void => {});
    this.syncWatch();
  }

  async setEnabled(enabled: boolean): Promise<void> {
    this.prefs?.putSync(PREF_TRUSTED_WIFI_ENABLED, enabled);
    await this.prefs?.flush();
    this.enabled = enabled;
    this.syncWatch();
    if (enabled) {
      await this.refreshCurrent();
      if (this.currentSsid !== '' && this.ssids.includes(this.currentSsid)) {
        this.onTrustedConnected?.();
      }
    }
  }

  async addSsid(raw: string): Promise<boolean> {
    const clean = normalizeWifiSsid(raw);
    if (clean === '' || this.ssids.includes(clean) || this.ssids.length >= MAX_TRUSTED_SSIDS) {
      return false;
    }
    const next = [...this.ssids, clean];
    await this.persistSsids(next);
    if (this.enabled && this.currentSsid === clean) {
      this.onTrustedConnected?.();
    }
    return true;
  }

  async removeSsid(ssid: string): Promise<void> {
    const next = this.ssids.filter((item: string): boolean => item !== ssid);
    if (next.length === this.ssids.length) {
      return;
    }
    await this.persistSsids(next);
  }

  async refreshCurrent(): Promise<string> {
    if (!canIUse('SystemCapability.Communication.WiFi.STA')) {
      this.currentSsid = '';
      return '';
    }
    try {
      const info = await wifiManager.getLinkedInfo();
      const ssid = normalizeWifiSsid(info.ssid ?? '');
      this.currentSsid = ssid;
      return ssid;
    } catch (_error) {
      this.currentSsid = '';
      return '';
    }
  }

  async refreshNearby(): Promise<string[]> {
    if (!canIUse('SystemCapability.Communication.WiFi.STA')) {
      this.nearbySsids = [];
      return [];
    }
    try {
      const list = wifiManager.getScanInfoList();
      const seen = new Set<string>();
      const result: string[] = [];
      for (const item of list) {
        const ssid = normalizeWifiSsid(item.ssid ?? '');
        if (ssid !== '' && !seen.has(ssid)) {
          seen.add(ssid);
          result.push(ssid);
        }
        if (result.length >= 12) { break; }
      }
      this.nearbySsids = result;
      return result;
    } catch (_error) {
      this.nearbySsids = [];
      return [];
    }
  }

  private async persistSsids(next: string[]): Promise<void> {
    this.prefs?.putSync(PREF_TRUSTED_WIFI_SSIDS, JSON.stringify(next));
    await this.prefs?.flush();
    this.ssids = next;
  }

  private syncWatch(): void {
    if (!canIUse('SystemCapability.Communication.WiFi.STA')) {
      return;
    }
    if (this.enabled && !this.watching) {
      try {
        wifiManager.on('wifiConnectionChange', this.wifiChanged);
        this.watching = true;
      } catch (_error) {
        this.watching = false;
      }
    } else if (!this.enabled && this.watching) {
      try {
        wifiManager.off('wifiConnectionChange', this.wifiChanged);
      } catch (_error) {}
      this.watching = false;
    }
  }
}

export const trustedWifiState: TrustedWifiState = new TrustedWifiState();
