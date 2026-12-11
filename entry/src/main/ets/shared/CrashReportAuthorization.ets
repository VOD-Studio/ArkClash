import BuildProfile from 'BuildProfile';
import { fileIo as fs } from '@kit.CoreFileKit';
import { writeTextAsync } from './Files';

function consentPath(filesDir: string): string {
  return `${filesDir}/${BuildProfile.DEBUG ? 'munin-test-since' : 'munin-since'}`;
}

export function crashReportOutboxDirectory(filesDir: string): string {
  // 正式构建覆盖安装调试包时，两套队列只送各自的项目。
  return `${filesDir}/${BuildProfile.DEBUG ? 'munin-outbox' : 'munin-production-outbox'}`;
}

export async function readCrashReportConsent(filesDir: string): Promise<number> {
  try {
    const text = await fs.readText(consentPath(filesDir), { offset: 0, length: 33 });
    const since = Number(text.trim());
    return text.length <= 32 && /^\d{13}\s*$/.test(text) && since >= 1000000000000 &&
      since <= Date.now() ? since : 0;
  } catch (_error) {
    return 0;
  }
}

export function writeCrashReportConsent(filesDir: string, since: number): Promise<void> {
  return writeTextAsync(consentPath(filesDir), String(since));
}
