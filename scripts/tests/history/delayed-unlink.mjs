// 旧测试把一百轮事件循环当成下载启动屏障。让真正的缓存删除在此之后才完成，不依赖墙钟。
import fs from 'node:fs/promises';
import { setImmediate } from 'node:timers/promises';
import { basename } from 'node:path';

const unlink = fs.unlink;
let delayed = false;
fs.unlink = async path => {
  if (!delayed && basename(path) === 'arkclash-update.hap') {
    delayed = true;
    process.stdout.write('delayed-cache-removal\n');
    for (let turn = 0; turn < 160; turn++) await setImmediate();
  }
  return unlink(path);
};
