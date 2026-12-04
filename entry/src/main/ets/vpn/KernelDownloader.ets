import { logEvent } from '../shared/EventLog';
import { generalUserAgent } from '../shared/GeneralSettings';
import core from 'libarkclash.so';
import { DOWNLOAD_TIMEOUT_MS, DownloadInfo, DownloadRequestIdentity, Downloader, infoFromHeaders,
  prepareDownloadAddress } from '../shared/profiles/Download';
import { errorString, ProfileError } from '../shared/profiles/Errors';

// 和 core/fetch.go 的 fetchRequest、fetchResult 一致。
interface FetchRequest {
  url: string;
  header: Record<string, string>;
  path: string;
  timeoutMs: number;
  maxBytes?: number;
  ageSecretKey?: string;
}

interface FetchResult {
  status: number;
  header?: Record<string, string>;
  error?: string;
}

// 内核按实际转发状态选择订阅出口，下载失败时保留原配置。
export class KernelDownloader implements Downloader {
  private filesDir: string;

  constructor(filesDir: string) { this.filesDir = filesDir; }

  async download(url: string, path: string, identity?: DownloadRequestIdentity): Promise<DownloadInfo> {
    if (identity?.canceled()) {
      throw new ProfileError('canceled');
    }
    const address = await prepareDownloadAddress(url, await generalUserAgent(this.filesDir));
    const request: FetchRequest = {
      url: address.address,
      header: address.headers,
      path: path,
      timeoutMs: DOWNLOAD_TIMEOUT_MS, maxBytes: identity?.maxBytes, ageSecretKey: identity?.ageSecretKey
    };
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
      logEvent('info', 'profile_fetch', { ms: Date.now() - begin, kv: { 'via': 'core', 'status': result.status } });
      return infoFromHeaders(result.header ?? {});
    } catch (error) {
      const code = errorString(error as Error);
      // 错误码用于归类，原始错误正文保留在事件里（写盘只遮凭据，显示时按脱敏开关处理）。
      logEvent('warning', 'profile_fetch', { ms: Date.now() - begin, msg: raw, kv: { 'via': 'core', 'error': code } });
      throw new ProfileError(code);
    }
  }
}
