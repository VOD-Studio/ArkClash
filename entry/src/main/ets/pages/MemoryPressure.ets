import { AbilityConstant } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { runMemoryTrimmers } from '../shared/MemoryTrim';

const DOMAIN = 0x0A11;
const TAG = 'MemoryPressure';

const TRIM_LEVELS: AbilityConstant.MemoryLevel[] = [
  AbilityConstant.MemoryLevel.MEMORY_LEVEL_LOW,
  AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL,
  AbilityConstant.MemoryLevel.MEMORY_LEVEL_BACKGROUND_LOW,
  AbilityConstant.MemoryLevel.MEMORY_LEVEL_BACKGROUND_CRITICAL
];

export function handleUiMemoryLevel(level: AbilityConstant.MemoryLevel): void {
  if (!TRIM_LEVELS.includes(level)) {
    return;
  }
  const critical = level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL ||
    level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_BACKGROUND_CRITICAL;
  const ran = runMemoryTrimmers(critical);
  hilog.info(DOMAIN, TAG, 'trimmed %{public}d UI caches (level=%{public}d, critical=%{public}s)',
    ran, level, critical ? 'true' : 'false');
}
