import { bundleManager, common } from '@kit.AbilityKit';
import { readAddedRules } from '../../client/AddedRules';
import { readBackupSettings } from '../../client/BackupService';
import { isDnsOverrideEnabled, readDnsOverrides } from '../../client/DnsOverrides';
import { generalSettingsState } from '../../client/GeneralSettings';
import { readRuleSets } from '../../client/RuleSets';
import { peekVpnNetworkSettings, readVpnNetworkSettings } from '../../client/VpnNetworkSettings';
import { readIconSets } from '../../shared/profiles/IconSets';
import { readLocalProxies } from '../../shared/profiles/LocalProxyStore';
import { readProxyFilters } from '../../shared/profiles/ProxyFilters';
import { readConfigScripts } from '../../shared/profiles/Scripts';
import { VpnAppAccessMode } from '../../shared/VpnNetwork';

/**
 * 工具一级页与扩展页的本地摘要缓存：刷新期间保留旧值避免界面抖动，全部文件读走异步。
 */
@ObservedV2
export class ToolsSummaryState {
  @Trace accessMode: VpnAppAccessMode = 'off';
  @Trace accessCount: number = 0;
  @Trace addedRulesCount: number = 0;
  @Trace ruleSetCount: number = 0;
  @Trace localProxyCount: number = 0;
  @Trace proxyFilterCount: number = 0;
  @Trace scriptCount: number = 0;
  @Trace iconSetCount: number = 0;
  @Trace dnsOverridden: boolean = false;
  @Trace backupDavBound: boolean = false;
  @Trace appVersion: string = '';
  @Trace loaded: boolean = false;
  private generation: number = 0;

  get extensionTotal(): number {
    return this.ruleSetCount + this.localProxyCount + this.proxyFilterCount + this.scriptCount + this.iconSetCount;
  }

  /** 首帧前先同步读内存缓存，减少切换页签时的空白闪烁。 */
  seedFromCache(): void {
    const net = peekVpnNetworkSettings();
    if (net !== undefined) {
      this.accessMode = net.appAccessMode;
      this.accessCount = net.appAccessMode === 'trusted' ? net.trustedApplications.length :
        net.appAccessMode === 'blocked' ? net.excludedApplications.length : 0;
    }
  }

  async refresh(context: common.UIAbilityContext): Promise<void> {
    const generation = ++this.generation;
    const filesDir = context.filesDir;
    const tasks: Promise<void>[] = [
      generalSettingsState.load(context).catch((): void => {}),
      readVpnNetworkSettings(context).then((net): void => {
        if (generation !== this.generation) { return; }
        this.accessMode = net.appAccessMode;
        this.accessCount = net.appAccessMode === 'trusted' ? net.trustedApplications.length :
          net.appAccessMode === 'blocked' ? net.excludedApplications.length : 0;
      }).catch((): void => {}),
      readAddedRules(filesDir).then((rules): void => {
        if (generation !== this.generation) { return; }
        this.addedRulesCount = rules.rules.length;
      }).catch((): void => {}),
      readRuleSets(filesDir).then((sets): void => {
        if (generation !== this.generation) { return; }
        this.ruleSetCount = sets.items.length;
      }).catch((): void => {}),
      readLocalProxies(filesDir).then((proxies): void => {
        if (generation !== this.generation) { return; }
        this.localProxyCount = proxies.proxies.length;
      }).catch((): void => {}),
      readProxyFilters(filesDir).then((filters): void => {
        if (generation !== this.generation) { return; }
        this.proxyFilterCount = filters.presets.length;
      }).catch((): void => {}),
      readConfigScripts(filesDir).then((scripts): void => {
        if (generation !== this.generation) { return; }
        this.scriptCount = scripts.scripts.length;
      }).catch((): void => {}),
      readIconSets(filesDir).then((icons): void => {
        if (generation !== this.generation) { return; }
        this.iconSetCount = icons.sets.length;
      }).catch((): void => {}),
      readDnsOverrides(filesDir).then((dns): void => {
        if (generation !== this.generation) { return; }
        this.dnsOverridden = isDnsOverrideEnabled(dns);
      }).catch((): void => {}),
      readBackupSettings(filesDir).then((backup): void => {
        if (generation !== this.generation) { return; }
        this.backupDavBound = backup.dav !== undefined && backup.dav.address.trim() !== '';
      }).catch((): void => {})
    ];
    if (this.appVersion === '') {
      tasks.push(bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).then((info): void => {
        if (generation !== this.generation) { return; }
        this.appVersion = info.versionName;
      }).catch((): void => {}));
    }
    await Promise.all(tasks);
    if (generation === this.generation) {
      this.loaded = true;
    }
  }
}

export const toolsSummary: ToolsSummaryState = new ToolsSummaryState();
