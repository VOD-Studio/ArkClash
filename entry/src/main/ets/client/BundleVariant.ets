import { bundleManager } from '@kit.AbilityKit';

/** 平板/PC 专用包不声明 phone；更新源与诊断导出共用它区分装的是哪个安装包。 */
export function isTabletPcBundle(bundle: bundleManager.BundleInfo): boolean {
  const modules = bundle.hapModulesInfo;
  if (!Array.isArray(modules) || modules.length === 0) {
    return false;
  }
  const entry = modules.find((item: bundleManager.HapModuleInfo): boolean => item.name === 'entry') ?? modules[0];
  return Array.isArray(entry?.deviceTypes) && entry.deviceTypes.length > 0 && !entry.deviceTypes.includes('phone');
}
