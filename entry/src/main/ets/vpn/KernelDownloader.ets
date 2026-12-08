import { logEvent } from '../shared/EventLog';
import { generalUserAgent } from '../shared/GeneralSettings';
import core from 'libarkclash.so';
import { DirectDownloader, DOWNLOAD_TIMEOUT_MS, DownloadInfo, DownloadRequestIdentity, Downloader, infoFromHeaders,
  prepareDownloadAddress } from '../shared/profiles/Download';
import { errorString, ProfileError } from '../shared/profiles/Errors';
import { removeProfileFile } from '../shared/profiles/Store';

// 和 core/internal/subfetch/fetch.go 的 Limit 一致。
const SUBSCRIPTION_MAX_BYTES = 64 * 1024 * 1024;

interface FetchRoute {
  bootId: string;
  forwardRevision: number;
}

interface SubscriptionRuntime {
  running: boolean;
  bootId: string;
  forwardRevision: number;
  forward: string;
}

// 和 core/internal/subfetch/fetch.go 的 Request、Result 一致。
interface FetchRequest {
  url?: string;
  header?: Record<string, string>;
  path: string;
  sourcePath?: string;
  timeoutMs?: number;
  maxBytes?: number;
  ageSecretKey?: string;
  route?: FetchRoute;
}

interface FetchResult {
  status: number;
  header?: Record<string, string>;
  error?: string;
}

export class KernelDownloader implements Downloader {
  private filesDir: string;

  constructor(filesDir: string) { this.filesDir = filesDir; }

  async download(url: string, path: string, identity?: DownloadRequestIdentity): Promise<DownloadInfo> {
    if (identity?.canceled()) {
      throw new ProfileError('canceled');
    }
    let route: FetchRoute | undefined;
    if (identity !== undefined && identity.ageSecretKey !== undefined) {
      const pending: Promise<string> = core.runtimeStatus();
      const status = JSON.parse(await pending) as SubscriptionRuntime;
      if (!status.running || (status.forward !== 'running' && status.forward !== 'stopped' &&
        status.forward !== 'paused')) { throw new ProfileError('busy'); }
      route = { bootId: status.bootId, forwardRevision: status.forwardRevision };
      if (status.forward !== 'running') {
        return await this.downloadDirect(url, path, identity, identity.ageSecretKey, route);
      }
    }
    const address = await prepareDownloadAddress(url, await generalUserAgent(this.filesDir));
    const request: FetchRequest = {
      url: address.address,
      header: address.headers,
      path: path,
      timeoutMs: DOWNLOAD_TIMEOUT_MS, maxBytes: identity?.maxBytes, ageSecretKey: identity?.ageSecretKey, route: route
    };
    return infoFromHeaders((await this.fetch(request, identity)).header ?? {});
  }

  private async downloadDirect(url: string, path: string, identity: DownloadRequestIdentity, key: string,
    route: FetchRoute): Promise<DownloadInfo> {
    const sourcePath = `${path}.download`;
    const limit = Math.min(identity.maxBytes ?? SUBSCRIPTION_MAX_BYTES, SUBSCRIPTION_MAX_BYTES);
    try {
      // VPN 扩展已调用 protectProcessNet，系统下载器沿用物理网络的 DNS。
      const info = await new DirectDownloader(this.filesDir).download(url, sourcePath,
        { canceled: identity.canceled, maxBytes: limit, bypassProxy: true });
      await this.fetch({ path: path, sourcePath: sourcePath, maxBytes: limit, ageSecretKey: key, route: route }, identity);
      return info;
    } finally {
      await removeProfileFile(sourcePath);
    }
  }

  private async fetch(request: FetchRequest, identity?: DownloadRequestIdentity): Promise<FetchResult> {
    if (identity?.canceled()) { throw new ProfileError('canceled'); }
    const begin = Date.now();
    let raw = '';
    try {
      const pending: Promise<string> = core.fetch(JSON.stringify(request));
      const result = JSON.parse(await pending) as FetchResult;
      if (identity?.canceled()) {
        throw new ProfileError('canceled');
      }
      if (result.error !== undefined) {
        raw = result.error;
        throw new ProfileError(errorString(new Error(result.error)));
      }
      if (result.status !== 200) {
        throw new ProfileError('http', `${result.status}`);
      }
      if (request.sourcePath === undefined) {
        logEvent('info', 'profile_fetch', { ms: Date.now() - begin, kv: { 'via': 'core', 'status': result.status } });
      }
      return result;
    } catch (error) {
      const code = errorString(error as Error);
      // 错误码用于归类，原始错误正文保留在事件里（写盘只遮凭据，显示时按脱敏开关处理）。
      logEvent('warning', 'profile_fetch', { ms: Date.now() - begin, msg: raw,
        kv: { 'via': request.sourcePath === undefined ? 'core' : 'direct', 'error': code } });
      throw new ProfileError(code);
    }
  }
}
