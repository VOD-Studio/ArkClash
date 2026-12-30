import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { resolve } from 'node:path';

const sharp = createRequire(resolve('website/package.json'))('sharp');

// 独立进程和临时配置；仅走匿名管道，所有页面请求都从本地文件应答或拒绝。
export async function withBrowser(run) {
  const dir = mkdtempSync(resolve(tmpdir(), 'arkclash-render-'));
  const chrome = spawn(process.env.CHROMIUM || '/usr/bin/chromium', [
    '--headless', '--remote-debugging-pipe', `--user-data-dir=${dir}/profile`, '--no-first-run',
    '--disable-background-networking', '--disable-sync', '--disable-component-update', '--disable-extensions',
    '--no-default-browser-check', '--host-resolver-rules=MAP * ~NOTFOUND', '--no-proxy-server',
    '--force-color-profile=srgb', '--disable-dev-shm-usage', 'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'],
    env: { ...process.env, HOME: dir, TMPDIR: dir, XDG_CONFIG_HOME: dir, XDG_CACHE_HOME: dir } });
  let stderr = '';
  chrome.stderr.setEncoding('utf8').on('data', s => { stderr = (stderr + s).slice(-2048); });
  const pending = new Map();
  let next = 0, buffer = '', sessionId, loaded, resources;
  const errors = [];
  const send = (method, params = {}) => {
    const id = ++next;
    const result = Promise.withResolvers();
    pending.set(id, result);
    chrome.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + '\0');
    return result.promise;
  };
  const stopped = new Promise(resolve => chrome.once('close', resolve));
  chrome.once('error', error => { stderr = error.message; });
  const timeout = setTimeout(() => chrome.kill('SIGKILL'), 45000);
  chrome.once('close', () => {
    const error = new Error(`Chromium closed: ${stderr}`);
    for (const request of pending.values()) request.reject(error);
    loaded?.reject(error);
  });
  chrome.stdio[4].setEncoding('utf8').on('data', chunk => {
    const frames = (buffer + chunk).split('\0');
    buffer = frames.pop();
    for (const frame of frames) {
      const { id, method, params, result, error } = JSON.parse(frame);
      if (id) {
        const request = pending.get(id);
        pending.delete(id);
        if (error) request.reject(new Error(error.message));
        else request.resolve(result);
      } else if (method === 'Page.loadEventFired') loaded?.resolve();
      else if (method === 'Runtime.exceptionThrown') errors.push(params.exceptionDetails.exception?.description);
      else if (method === 'Fetch.requestPaused') {
        const { requestId, request } = params;
        const url = new URL(request.url);
        const asset = url.origin === 'https://render.invalid' && resources(url.pathname);
        if (asset) {
          const [type, bytes] = asset;
          send('Fetch.fulfillRequest', { requestId, responseCode: 200,
            responseHeaders: [{ name: 'Content-Type', value: type }, { name: 'Cache-Control', value: 'no-store' }],
            body: Buffer.from(bytes).toString('base64') });
        } else send('Fetch.failRequest', { requestId, errorReason: 'BlockedByClient' });
      }
    }
  });
  async function evaluate(fn, ...args) {
    const expression = `(${fn})(...${JSON.stringify(args)})`;
    const { result, exceptionDetails } = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description || exceptionDetails.text);
    if (errors.length) throw new Error(errors.join('\n'));
    return result.value;
  }
  async function open(path, serve) {
    resources = serve;
    loaded = Promise.withResolvers();
    const { errorText } = await send('Page.navigate', { url: `https://render.invalid/${path}` });
    if (errorText) throw new Error(errorText);
    await loaded.promise;
    await evaluate(() => document.fonts.ready.then(() => true));
  }
  async function pixels(x, y, width, height) {
    const clip = { x, y, width, height, scale: 1 };
    const { data } = await send('Page.captureScreenshot', { format: 'png', clip, captureBeyondViewport: false });
    const { data: rgb, info } = await sharp(Buffer.from(data, 'base64')).removeAlpha().raw().toBuffer({ resolveWithObject: true });
    if (info.width !== width || info.height !== height || info.channels !== 3) throw new Error('Invalid capture geometry');
    return (px, py) => {
      const i = ((py - y) * width + px - x) * 3;
      return [rgb[i], rgb[i + 1], rgb[i + 2]];
    };
  }
  try {
    console.log((await send('Browser.getVersion')).product);
    const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
    ({ sessionId } = await send('Target.attachToTarget', { targetId, flatten: true }));
    await send('Page.enable');
    await send('Runtime.enable');
    await send('Fetch.enable');
    await send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1080, deviceScaleFactor: 1, mobile: false });
    await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'no-preference' }] });
    await run({ send, open, evaluate, pixels });
  } finally {
    chrome.kill('SIGTERM');
    await stopped;
    clearTimeout(timeout);
    rmSync(dir, { recursive: true, force: true });
  }
}
