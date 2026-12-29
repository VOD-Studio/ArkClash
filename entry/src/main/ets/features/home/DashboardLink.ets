import { FrameCallback, UIContext } from '@kit.ArkUI';
import { Connection, ConnectionState } from '../../client/Connection';
import { MaskPower } from './DashboardHeroColors';

// 后台收不到帧回调，超过这个时间还没跟上就直接写入。
const LINK_FALLBACK_MS = 120;

/** 眼罩、天色共用的三态：已连接、切换中（不含断开）、未连接。 */
export function connectionPower(conn: Connection): MaskPower {
  if (conn.connected) { return 'on'; }
  return conn.connectQueued || (conn.busy && conn.state !== ConnectionState.Disconnecting) ? 'busy' : 'off';
}

class LinkFrame extends FrameCallback {
  private action: () => void;

  constructor(action: () => void) {
    super();
    this.action = action;
  }

  onFrame(_frameTimeInNano: number): void { this.action(); }
}

/**
 * 首页下方卡片和天色看的连接状态，比首屏晚几帧跟上。
 * 连接、断开那一帧原本首屏、眼罩、天色和每张卡片一起重算，单帧 18~24ms。眼罩和首屏是点按的直接反馈，
 * 留在第一帧；卡片（connected）下一帧，天色（power）再下一帧。天色的淡入淡出有 1.2 秒，晚一帧看不出来，
 * 和卡片同帧时它的属性动画会先把卡片的布局同步做掉。
 */
@ObservedV2
export class DashboardLink {
  @Trace power: MaskPower = 'off';
  @Trace connected: boolean = false;
  private target: MaskPower = 'off';
  private generation: number = 0;
  private fallback: number = -1;

  /** 立即对齐：首页挂载时、页面不可见时用。 */
  sync(power: MaskPower): void {
    this.target = power;
    ++this.generation;
    this.clearFallback();
    this.apply(power);
  }

  /**
   * 隔帧对齐。第一跳的回调可能落在首屏那一帧的构建之前，所以卡片跳两次，保证写入落在之后的帧里。
   */
  follow(ui: UIContext, power: MaskPower): void {
    // 同一目标已在路上或已写入时不重排，免得状态字段接连变化把写入一直往后推。
    if (power === this.target) { return; }
    this.target = power;
    const generation = ++this.generation;
    this.clearFallback();
    const current = (): boolean => generation === this.generation;
    this.after(ui, 2, (): void => {
      if (!current()) { return; }
      this.connected = power === 'on';
      this.after(ui, 1, (): void => {
        if (!current()) { return; }
        this.clearFallback();
        this.power = power;
      });
    });
    this.fallback = setTimeout((): void => {
      this.fallback = -1;
      if (current()) { this.apply(power); }
    }, LINK_FALLBACK_MS);
  }

  private after(ui: UIContext, frames: number, action: () => void): void {
    ui.postFrameCallback(new LinkFrame(frames <= 1 ? action : (): void => { this.after(ui, frames - 1, action); }));
  }

  private apply(power: MaskPower): void {
    this.power = power;
    this.connected = power === 'on';
  }

  private clearFallback(): void {
    if (this.fallback !== -1) {
      clearTimeout(this.fallback);
      this.fallback = -1;
    }
  }
}

export const dashboardLink: DashboardLink = new DashboardLink();
