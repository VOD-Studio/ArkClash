import { common, Want } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { cloudSync } from '@kit.CoreFileKit';
import { readListAsync } from '../shared/profiles/Store';
import { readAddedRules } from './AddedRules';

export type CloudBackupStatus = 'synced' | 'disabled' | 'unavailable';

const PREF_CLOUD_ENABLED = 'cloudSyncUserEnabled';
const PREF_CLOUD_SYNCED_AT = 'cloudLastSyncedAt';

// 华为云空间文件同步封装：在不支持云空间或未登录华为账号的设备上安全降级，避免抛出未捕获异常。
@ObservedV2
export class CloudBackupState {
  @Trace status: CloudBackupStatus = 'disabled';
  @Trace lastSyncedAt: number = 0;
  @Trace profilesCount: number = 0;
  @Trace rulesCount: number = 0;
  @Trace busy: boolean = false;
  private prefs?: preferences.Preferences;

  private supported(): boolean {
    return canIUse('SystemCapability.FileManagement.DistributedFileService.CloudSync.Core');
  }

  async refresh(context: common.UIAbilityContext): Promise<void> {
    try {
      this.prefs = await preferences.getPreferences(context, { name: 'settings' });
      this.lastSyncedAt = await this.prefs.get(PREF_CLOUD_SYNCED_AT, 0) as number;
    } catch (_error) {}

    const counts: Promise<void>[] = [
      readListAsync(context.filesDir).then((list): void => {
        this.profilesCount = list.profiles.length;
      }).catch((): void => {}),
      readAddedRules(context.filesDir).then((rules): void => {
        this.rulesCount = rules.rules.length;
      }).catch((): void => {})
    ];
    await Promise.all(counts);

    if (!this.supported()) {
      this.status = 'unavailable';
      return;
    }
    try {
      const enabled = await this.prefs?.get(PREF_CLOUD_ENABLED, false) as boolean;
      if (!enabled) {
        this.status = 'disabled';
        return;
      }
      const sync = new cloudSync.FileSync();
      await sync.start();
      const now = Date.now();
      this.lastSyncedAt = now;
      this.status = 'synced';
      this.prefs?.putSync(PREF_CLOUD_SYNCED_AT, now);
      await this.prefs?.flush();
    } catch (_error) {
      // 未开启云空间或系统返回 22400001 时保持安全未开启状态，由用户前往系统设置开启。
      this.status = 'disabled';
    }
  }

  async enableAndSync(context: common.UIAbilityContext): Promise<boolean> {
    if (this.busy) {
      return false;
    }
    if (!this.supported()) {
      this.status = 'unavailable';
      return false;
    }
    this.busy = true;
    try {
      const sync = new cloudSync.FileSync();
      await sync.start();
      const now = Date.now();
      this.lastSyncedAt = now;
      this.status = 'synced';
      this.prefs = this.prefs ?? await preferences.getPreferences(context, { name: 'settings' });
      this.prefs.putSync(PREF_CLOUD_ENABLED, true);
      this.prefs.putSync(PREF_CLOUD_SYNCED_AT, now);
      await this.prefs.flush();
      return true;
    } catch (_error) {
      this.status = 'disabled';
      return false;
    } finally {
      this.busy = false;
    }
  }

  openCloudSettings(context: common.UIAbilityContext): void {
    const want: Want = {
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri: 'cloud_space_settings'
    };
    context.startAbility(want).catch((): void => {
      const fallback: Want = {
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility'
      };
      context.startAbility(fallback).catch((): void => {});
    });
  }
}

export const cloudBackupState: CloudBackupState = new CloudBackupState();
