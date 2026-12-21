import BuildProfile from 'BuildProfile';
import { generalUserAgent } from '../GeneralSettings';
import { util, url as urlKit } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { logEvent } from '../EventLog';
import { errorCode, errorDetail, errorString, ProfileError } from './Errors';
import { SubscriptionUsage } from './Store';

function defaultUserAgent(coreVersion: string): string {
  const version = coreVersion.trim().replace(new RegExp('^v', 'i'), '');
  return version !== '' ? `clash.meta/${version} ArkClash` : 'clash.meta ArkClash';
}

// 将 clash.meta/<内核版本> 放在首位，满足 XBoard/V2Board 对 Hysteria2、AnyTLS、ECH 的版本号识别。
export const USER_AGENT = defaultUserAgent(BuildProfile.MAHORO_VERSION);
export const DOWNLOAD_TIMEOUT_MS = 20000;
export const CONNECT_TIMEOUT_MS = DOWNLOAD_TIMEOUT_MS;
export const READ_TIMEOUT_MS = DOWNLOAD_TIMEOUT_MS;
// 与 ark-subfetch::LIMIT 一致，且在 Network Kit maxLimit（100 MiB）上限内。
export const SUBSCRIPTION_MAX_BYTES = 64 * 1024 * 1024;
const AGE_ARMOR_HEADER = '-----BEGIN AGE ENCRYPTED FILE-----';
const AGE_BINARY_HEADER = 'age-encryption.org/v1\n';
// 与 ark-subfetch 的分享链接探测窗口一致。
const SHARE_LINK_PEEK = 4096;

/** 与 ark-proxylink 同一判定：分享链接列表或其 Base64，两边一起改。 */
export function looksLikeShareLinks(head: string): boolean {
  const text = head.replace(new RegExp('^\\ufeff'), '').replace(new RegExp('^[ \\t\\r\\n]+'), '');
  if (text === '') {
    return false;
  }
  const line = text.split('\n')[0];
  return new RegExp('^[A-Za-z][A-Za-z0-9+.-]*://').test(line) || new RegExp('^[A-Za-z0-9+/=_\\- \\t\\r\\n]+$').test(text);
}

export interface DownloadInfo {
  name?: string;
  usage?: SubscriptionUsage;
}

export interface DownloadRequestIdentity {
  canceled: () => boolean;
  maxBytes?: number;
  ageSecretKey?: string;
  bypassProxy?: boolean;
}

export interface Downloader {
  readonly supportsAge?: boolean;
  download(url: string, path: string, identity?: DownloadRequestIdentity): Promise<DownloadInfo>;
}

export function nameFromDisposition(header: string | undefined): string | undefined {
  if (header === undefined) {
    return undefined;
  }
  const encoded = new RegExp("filename\\*\\s*=\\s*[^']*''([^;]+)", 'i').exec(header);
  let name: string | undefined = undefined;
  if (encoded !== null) {
    try {
      name = decodeURIComponent(encoded[1].trim());
    } catch (e) {
      name = undefined;
    }
  }
  if (name === undefined) {
    const plain = new RegExp('filename\\s*=\\s*(?:"([^"\\r\\n]+)"|([^;\\r\\n]+))', 'i').exec(header);
    name = plain !== null ? (plain[1] ?? plain[2]).trim() : undefined;
  }
  const trimmed = name?.trim();
  return trimmed !== undefined && trimmed.length > 0 ? trimmed : undefined;
}

export function parseUsage(header: string | undefined): SubscriptionUsage {
  const usage: SubscriptionUsage = { upload: 0, download: 0, total: 0, expire: 0 };
  for (const part of (header ?? '').split(';')) {
    const separator = part.indexOf('=');
    if (separator < 0) {
      continue;
    }
    const raw = part.substring(separator + 1).trim();
    if (raw === '') {
      continue;
    }
    const parsed = Number(raw);
    if (!Number.isFinite(parsed)) {
      continue;
    }
    const amount = Math.max(0, Math.trunc(parsed));
    switch (part.substring(0, separator).trim().toLowerCase()) {
      case 'upload':
        usage.upload = amount;
        break;
      case 'download':
        usage.download = amount;
        break;
      case 'total':
        usage.total = amount;
        break;
      case 'expire':
        usage.expire = amount;
        break;
      default:
        break;
    }
  }
  return usage;
}

export function infoFromHeaders(header: Record<string, string>): DownloadInfo {
  const normalized: Record<string, string> = {};
  for (const key of Object.keys(header)) {
    normalized[key.toLowerCase()] = header[key];
  }
  return {
    name: nameFromDisposition(normalized['content-disposition']),
    usage: parseUsage(normalized['subscription-userinfo'])
  };
}

export function validSubscriptionUrl(raw: string): boolean {
  if (raw.length === 0 || raw.length > 2048 || new RegExp('\\s').test(raw)) {
    return false;
  }
  try {
    const parsed = new urlKit.URL(raw);
    return ['http:', 'https:', 'ftp:'].includes(parsed.protocol.toLowerCase()) && parsed.hostname.length > 0;
  } catch (e) {
    return false;
  }
}

export function hostOf(raw: string): string {
  try {
    return new urlKit.URL(raw).hostname;
  } catch (e) {
    return '';
  }
}

export interface ProfileDownloadAddress {
  address: string;
  headers: Record<string, string>;
}

export async function prepareDownloadAddress(raw: string, userAgent: string = USER_AGENT):
  Promise<ProfileDownloadAddress> {
  if (!validSubscriptionUrl(raw)) {
    throw new ProfileError('url_invalid');
  }
  const headers: Record<string, string> = { 'User-Agent': userAgent };
  const authority = new RegExp('^([a-z]+://)([^/?#]*)', 'i').exec(raw);
  const separator = authority?.[2].lastIndexOf('@') ?? -1;
  if (authority !== null && separator >= 0) {
    const userinfo = authority[2].substring(0, separator);
    let credentials: string;
    try {
      credentials = decodeURIComponent(userinfo);
    } catch (e) {
      throw new ProfileError('url_invalid');
    }
    const encoded = await new util.Base64Helper().encodeToString(new util.TextEncoder().encodeInto(credentials));
    headers['Authorization'] = `Basic ${encoded}`;
    return { address: `${authority[1]}${authority[2].substring(separator + 1)}${raw.substring(authority[0].length)}`,
      headers: headers };
  }
  return { address: raw, headers: headers };
}

function lowerCaseHeaders(headers: Object): Record<string, string> {
  const record = headers as Record<string, string | string[]>;
  const result: Record<string, string> = {};
  for (const key of Object.keys(record)) {
    const header = record[key];
    result[key.toLowerCase()] = typeof header === 'string' ? header : header[0];
  }
  return result;
}

async function writeBuffer(path: string, data: ArrayBuffer): Promise<void> {
  const file = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    if (await fs.write(file.fd, data) !== data.byteLength) {
      throw new ProfileError('io');
    }
    await fs.fsync(file.fd);
  } finally {
    await fs.close(file);
  }
}

function directDownloadError(error: Object, expired: boolean): ProfileError {
  if (expired) {
    return new ProfileError('timeout');
  }
  const rawCode = (error as BusinessError).code;
  const code = typeof rawCode === 'number' && Number.isInteger(rawCode) && rawCode > 0 ? rawCode : -1;
  switch (code) {
    case 2300028:
      return new ProfileError('timeout');
    case 2300005:
    case 2300006:
      return new ProfileError('dns');
    case 2300035:
    case 2300058:
    case 2300059:
    case 2300060:
    case 2300077:
      return new ProfileError('tls');
    case 2300023:
    case 2300063:
      return new ProfileError('too_large', `${code}`);
    case 2300003:
      return new ProfileError('url_invalid');
    default: {
      const fallback = errorString(error);
      const kind = errorCode(fallback);
      const detail = errorDetail(fallback);
      if (kind === 'network' && detail === '' && code > 0) {
        return new ProfileError('network', `${code}`);
      }
      return new ProfileError(kind, detail === '' ? undefined : detail);
    }
  }
}

export class DirectDownloader implements Downloader {
  readonly supportsAge: boolean = false;
  private filesDir: string;

  constructor(filesDir: string = '') { this.filesDir = filesDir; }
  async download(raw: string, path: string, identity?: DownloadRequestIdentity): Promise<DownloadInfo> {
    const address = await prepareDownloadAddress(raw, await generalUserAgent(this.filesDir));
    const request = http.createHttp();
    const begin = Date.now();
    let expired = false;
    let rejectTimeout: ((error: Error) => void) | undefined = undefined;
    const deadline = new Promise<http.HttpResponse>((_resolve: (response: http.HttpResponse) => void,
      reject: (error: Error) => void): void => { rejectTimeout = reject; });
    const timer = setTimeout((): void => {
      expired = true;
      request.destroy();
      rejectTimeout?.(new ProfileError('timeout') as Error);
    }, DOWNLOAD_TIMEOUT_MS);
    try {
      if (identity?.canceled() === true) {
        throw new ProfileError('canceled');
      }
      const maxLimit = identity?.maxBytes !== undefined && Number.isFinite(identity.maxBytes) && identity.maxBytes > 0 ?
        Math.trunc(identity.maxBytes) : undefined;
      let response: http.HttpResponse;
      try {
        const options: http.HttpRequestOptions = {
          method: http.RequestMethod.GET,
          header: address.headers,
          connectTimeout: DOWNLOAD_TIMEOUT_MS,
          readTimeout: DOWNLOAD_TIMEOUT_MS,
          expectDataType: http.HttpDataType.ARRAY_BUFFER
        };
        if (identity?.bypassProxy === true || identity?.ageSecretKey !== undefined) {
          options.usingProxy = false;
        }
        if (maxLimit !== undefined) {
          // NetStack 仅判断 HasNamedProperty，不能将 undefined 写入 maxLimit，否则会被当成 0 并触发 2300023。
          options.maxLimit = maxLimit;
        }
        const pending: Promise<http.HttpResponse> = request.request(address.address, options);
        response = await Promise.race<http.HttpResponse>([pending, deadline]);
        clearTimeout(timer);
      } catch (e) {
        const failure = directDownloadError(e as Object, expired);
        const rawCode = (e as BusinessError).code;
        // 「要开着代理才能下载」时，系统错误码区分 DNS 解析失败、连不上、连接被重置、超时和 TLS；正文写盘只遮凭据。
        logEvent('warning', 'profile_fetch', { ms: Date.now() - begin, msg: (e as Error).message ?? '',
          kv: { 'via': 'direct', 'error': errorCode(failure.message),
            'code': typeof rawCode === 'number' ? rawCode : -1 } });
        throw failure;
      }
      if (expired) {
        throw new ProfileError('timeout');
      }
      if (identity?.canceled() === true) {
        throw new ProfileError('canceled');
      }
      if (response.responseCode !== 200) {
        logEvent('warning', 'profile_fetch', { ms: Date.now() - begin,
          kv: { 'via': 'direct', 'status': response.responseCode } });
        throw new ProfileError('http', `${response.responseCode}`);
      }
      const data = response.result as ArrayBuffer;
      if (maxLimit !== undefined && data.byteLength > maxLimit) {
        logEvent('warning', 'profile_fetch', { ms: Date.now() - begin,
          kv: { 'via': 'direct', 'status': response.responseCode, 'error': 'too_large' } });
        throw new ProfileError('too_large');
      }
      logEvent('info', 'profile_fetch', { ms: Date.now() - begin,
        kv: { 'via': 'direct', 'status': response.responseCode } });
      if (identity?.ageSecretKey !== undefined) {
        const header = new util.TextDecoder().decodeToString(new Uint8Array(data, 0,
          Math.min(data.byteLength, AGE_ARMOR_HEADER.length)));
        if (header.startsWith(AGE_ARMOR_HEADER) || header.startsWith(AGE_BINARY_HEADER)) {
          throw new ProfileError(identity.ageSecretKey === '' ? 'age_required' : 'age_core_unavailable');
        }
        // 分享链接订阅要经内核转换成 Clash 配置（#129），UI 进程不加载内核。
        if (looksLikeShareLinks(new util.TextDecoder().decodeToString(new Uint8Array(data, 0,
          Math.min(data.byteLength, SHARE_LINK_PEEK))))) {
          throw new ProfileError('links_core_unavailable');
        }
      }
      try { await writeBuffer(path, data); }
      catch (e) { throw new ProfileError('io'); }
      return infoFromHeaders(lowerCaseHeaders(response.header));
    } finally {
      clearTimeout(timer);
      if (!expired) { request.destroy(); }
    }
  }
}
