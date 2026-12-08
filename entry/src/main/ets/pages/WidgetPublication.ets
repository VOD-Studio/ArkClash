import { fileIo as fs } from '@kit.CoreFileKit';
import { readText, writeTextAsync } from '../shared/Files';

// 读取快照不占锁。主进程开始刷新后，卡片进程较早发起的查询不得覆盖新状态。
export function widgetEpoch(filesDir: string): Promise<string | undefined> {
  return readText(`${filesDir}/desktop-widget-epoch`);
}

async function withPublicationLock(filesDir: string, operation: () => Promise<void>): Promise<void> {
  const file = await fs.open(`${filesDir}/.desktop-widget.lock`, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
  try {
    await file.lock(true);
    await operation();
  } finally { await fs.close(file); }
}

export async function beginWidgetUpdate(filesDir: string): Promise<string> {
  const epoch = `${Date.now()}-${Math.random()}`;
  await withPublicationLock(filesDir, (): Promise<void> =>
    writeTextAsync(`${filesDir}/desktop-widget-epoch`, epoch));
  return epoch;
}

export function publishIfCurrent(filesDir: string, epoch: string | undefined,
  publish: () => Promise<void>, finishUpdate: boolean = false): Promise<void> {
  return withPublicationLock(filesDir, async (): Promise<void> => {
    if (await widgetEpoch(filesDir) !== epoch) { return; }
    if (finishUpdate) {
      // 也淘汰在主进程开始采样之后、结果发布之前发起的卡片侧读取。
      await writeTextAsync(`${filesDir}/desktop-widget-epoch`, `${epoch}-published`);
    }
    await publish();
  });
}
