// 低功耗定位保活驱动（ADR-0051）：仅用于满足 location 长时任务一致性检查，
// 回调直接丢弃位置对象，不记录、不落盘、不上报任何坐标。
// API 26 在设备长时间静止时可能发出 SYSTEM_SUSPEND_POSITION_NOT_MOVED（15）暂停任务。
import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import lazy { geoLocationManager } from '@kit.LocationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0A11;
const TAG = 'BackgroundKeep';
const PERM_APPROX_LOCATION: Permissions = 'ohos.permission.APPROXIMATELY_LOCATION';
const PERM_BG_LOCATION: Permissions = 'ohos.permission.LOCATION_IN_BACKGROUND';
// 拉长定位间隔以降低待机耗电。
const LOCATION_INTERVAL_SEC = 60;

export interface LocationKeepStatus {
  supported: boolean;
  foreground: boolean;
  background: boolean;
  serviceEnabled: boolean;
}

export function isLocationKeepSupported(): boolean {
  return canIUse('SystemCapability.Location.Location.Core');
}

export class LocationKeepDriver {
  private watching: boolean = false;
  private readonly onLocation = (_location: geoLocationManager.Location): void => {};

  async checkStatus(): Promise<LocationKeepStatus> {
    if (!canIUse('SystemCapability.Location.Location.Core')) {
      return { supported: false, foreground: false, background: false, serviceEnabled: false };
    }
    let foreground = false;
    let background = false;
    let serviceEnabled = false;
    try {
      const info = await bundleManager.getBundleInfoForSelf(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const tokenId = info.appInfo.accessTokenId;
      const atManager = abilityAccessCtrl.createAtManager();
      foreground = atManager.checkAccessTokenSync(tokenId, PERM_APPROX_LOCATION) ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
      background = atManager.checkAccessTokenSync(tokenId, PERM_BG_LOCATION) ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'location permission check failed %{public}d', (error as BusinessError).code ?? -1);
    }
    try {
      serviceEnabled = geoLocationManager.isLocationEnabled();
    } catch (_error) {
      serviceEnabled = false;
    }
    return {
      supported: true,
      foreground: foreground,
      background: background,
      serviceEnabled: serviceEnabled
    };
  }

  /** 先申请前台模糊定位，再通过系统权限半模态引导开启「始终允许」（HarmonyOS 不允许直接弹窗授予后台定位）。 */
  async requestPermission(context: common.UIAbilityContext): Promise<LocationKeepStatus> {
    let status = await this.checkStatus();
    if (!status.supported || (status.foreground && status.background)) {
      return status;
    }
    const atManager = abilityAccessCtrl.createAtManager();
    if (!status.foreground) {
      try {
        await atManager.requestPermissionsFromUser(context, [PERM_APPROX_LOCATION]);
      } catch (_error) {
        // 此前拒绝过时 requestPermissionsFromUser 不再弹窗，转由系统权限半模态兜底。
      }
      status = await this.checkStatus();
      if (!status.foreground) {
        try {
          await atManager.requestPermissionOnSetting(context, [PERM_APPROX_LOCATION]);
        } catch (_error) {}
        status = await this.checkStatus();
      }
    }
    if (status.foreground && !status.background) {
      try {
        await atManager.requestPermissionOnSetting(context, [PERM_BG_LOCATION]);
      } catch (_error) {}
      status = await this.checkStatus();
    }
    return status;
  }

  start(): boolean {
    if (!canIUse('SystemCapability.Location.Location.Core')) {
      return false;
    }
    if (this.watching) {
      return true;
    }
    try {
      if (!geoLocationManager.isLocationEnabled()) {
        return false;
      }
      const request: geoLocationManager.ContinuousLocationRequest = {
        interval: LOCATION_INTERVAL_SEC,
        locationScenario: geoLocationManager.PowerConsumptionScenario.LOW_POWER_CONSUMPTION
      };
      geoLocationManager.on('locationChange', request, this.onLocation);
      this.watching = true;
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'location driver start failed %{public}d', (error as BusinessError).code ?? -1);
      return false;
    }
  }

  stop(): void {
    if (!this.watching || !canIUse('SystemCapability.Location.Location.Core')) {
      this.watching = false;
      return;
    }
    this.watching = false;
    try {
      geoLocationManager.off('locationChange', this.onLocation);
    } catch (_error) {}
  }
}
