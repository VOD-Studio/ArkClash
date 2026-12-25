// UI 进程可按需释放的静态缓存注册表；各模块首次写入缓存时再注册，不破坏 autoLazyImport。
export type MemoryTrimHandler = (critical: boolean) => void;

const trimmers: Map<string, MemoryTrimHandler> = new Map<string, MemoryTrimHandler>();

export function registerMemoryTrimmer(key: string, handler: MemoryTrimHandler): void {
  trimmers.set(key, handler);
}

export function runMemoryTrimmers(critical: boolean): number {
  let ran = 0;
  trimmers.forEach((handler: MemoryTrimHandler): void => {
    try {
      handler(critical);
      ran++;
    } catch (_error) {
      // 单个模块清理失败不阻断其余缓存释放。
    }
  });
  return ran;
}
