import BuildProfile from 'BuildProfile';
import { fileIo as fs } from '@kit.CoreFileKit';

export async function debugCrashReportsSince(filesDir: string): Promise<number> {
  if (!BuildProfile.DEBUG) { return 0; }
  try {
    const text = await fs.readText(`${filesDir}/munin-test-since`, { offset: 0, length: 32 });
    if (!/^\d{13}\s*$/.test(text)) { return 0; }
    const since = Number(text.trim());
    return since <= Date.now() ? since : 0;
  } catch (_error) {
    return 0;
  }
}
