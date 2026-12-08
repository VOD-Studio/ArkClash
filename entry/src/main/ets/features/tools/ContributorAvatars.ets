import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { image } from '@kit.ImageKit';

const AVATAR_DIR = 'contributor-avatars';
const AVATAR_PX = 96;
const MAX_AVATAR_BYTES = 512 * 1024;
const FETCH_TIMEOUT_MS = 8000;

// GitHub 账号只含字母数字和连字符；不合规的不拼进路径或网址。
function safeLogin(login: string): string {
  return new RegExp('^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$').test(login) ? login : '';
}

function avatarFile(context: common.Context, login: string): string {
  return `${context.filesDir}/${AVATAR_DIR}/${login}.img`;
}

/**
 * 贡献者头像：只在打开贡献者页时按需下载，缓存在应用沙箱；取不到就一直用首字母头像。
 * 请求只带公开的 GitHub 账号名，不带任何本机或订阅信息。
 */
@ObservedV2
export class ContributorAvatarStore {
  // 每解码出一张新头像加一，界面据此刷新。
  @Trace version: number = 0;
  private maps: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  private running: boolean = false;
  private generation: number = 0;

  get(login: string): image.PixelMap | undefined {
    // 读一下 version，让调用它的界面在新头像到达时刷新。
    if (this.version < 0 || login === '') {
      return undefined;
    }
    return this.maps.get(login.toLowerCase());
  }

  /** 先读缓存，再把缺的依次下载；页面不可见时调用 stop() 终止。 */
  async prepare(context: common.Context, logins: string[]): Promise<void> {
    const wanted: string[] = [];
    for (const login of logins) {
      const safe = safeLogin(login);
      if (safe !== '' && !this.maps.has(safe.toLowerCase()) && wanted.indexOf(safe) < 0) {
        wanted.push(safe);
      }
    }
    if (wanted.length === 0 || this.running) {
      return;
    }
    this.running = true;
    const generation = ++this.generation;
    try {
      fs.mkdirSync(`${context.filesDir}/${AVATAR_DIR}`);
    } catch (e) {
      // 目录已存在
    }
    try {
      for (const login of wanted) {
        if (generation !== this.generation) {
          return;
        }
        const path = avatarFile(context, login);
        let ready = this.exists(path);
        if (!ready) {
          ready = await this.download(login, path);
        }
        if (ready && generation === this.generation) {
          await this.decode(login, path, generation);
        }
      }
    } finally {
      this.running = false;
    }
  }

  stop(): void {
    this.generation++;
  }

  /** 离页销毁时释放全部解码后的 PixelMap；沙箱磁盘文件保留，重进页面直接本地解码。 */
  releaseAll(): void {
    this.generation++;
    for (const pixels of this.maps.values()) {
      pixels.release().catch((): void => {});
    }
    this.maps.clear();
    this.version++;
  }

  private exists(path: string): boolean {
    try {
      return fs.accessSync(path) && fs.statSync(path).size > 0;
    } catch (e) {
      return false;
    }
  }

  private async download(login: string, path: string): Promise<boolean> {
    const request = http.createHttp();
    try {
      const response = await request.request(`https://github.com/${login}.png?size=${AVATAR_PX}`, {
        method: http.RequestMethod.GET,
        connectTimeout: FETCH_TIMEOUT_MS,
        readTimeout: FETCH_TIMEOUT_MS,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        header: { 'User-Agent': 'ArkClash' }
      });
      if (response.responseCode !== 200 || !(response.result instanceof ArrayBuffer)) {
        return false;
      }
      const bytes: ArrayBuffer = response.result;
      if (bytes.byteLength === 0 || bytes.byteLength > MAX_AVATAR_BYTES) {
        return false;
      }
      const temp = `${path}.part`;
      const file = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, bytes);
      } finally {
        fs.closeSync(file);
      }
      fs.renameSync(temp, path);
      return true;
    } catch (e) {
      return false;
    } finally {
      request.destroy();
    }
  }

  private async decode(login: string, path: string, generation: number): Promise<void> {
    try {
      const source = image.createImageSource(path);
      const pixels = await source.createPixelMap({ desiredSize: { width: AVATAR_PX, height: AVATAR_PX } });
      await source.release();
      if (generation !== this.generation) {
        pixels.release().catch((): void => {});
        return;
      }
      const key = login.toLowerCase();
      const previous = this.maps.get(key);
      if (previous !== undefined) {
        previous.release().catch((): void => {});
      }
      this.maps.set(key, pixels);
      this.version++;
    } catch (e) {
      // 文件损坏：删掉，下次重新取
      try {
        fs.unlinkSync(path);
      } catch (ignored) {
        // 已不存在
      }
    }
  }
}

export const contributorAvatars: ContributorAvatarStore = new ContributorAvatarStore();
