import { ProfileLibrarySnapshot, readProfileSnapshot } from '../features/profiles/ProfileSnapshot';

// Ability 创建时只读配置。页面确认宿主已停后才可复用，在线变更和旧版迁移走正常加载路径。
let initialLibrary: Promise<ProfileLibrarySnapshot | undefined> | undefined = undefined;

export function prepareLibrary(filesDir: string): void {
  initialLibrary = readProfileSnapshot(filesDir).catch((): undefined => undefined);
}

export function takeLibrary(): Promise<ProfileLibrarySnapshot | undefined> | undefined {
  const initial = initialLibrary;
  initialLibrary = undefined;
  return initial;
}
