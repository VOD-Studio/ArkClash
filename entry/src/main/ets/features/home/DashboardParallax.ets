// 首页首屏和背后天色共用的滚动换算，单位 vp。offset 是页面纵向滚动偏移，顶部下拉回弹时为负。

// 滚动 200vp 内首屏带视差淡出：位移取滚动距离的 42%，同时缩小 6%。位移到 300vp 封顶。
const PARALLAX_RANGE = 200;
const PARALLAX_SHIFT = 0.42;
export const PARALLAX_SHRINK = 0.06;

/** 首屏滚动偏移独立可观察状态，避免滚动帧触发整个 HomePage 重建。 */
@ObservedV2
export class HeroScrollState {
  @Trace offset: number = 0;
}

export function parallaxProgress(offset: number): number {
  return Math.max(0, Math.min(1, offset / PARALLAX_RANGE));
}

/** 首屏在跟随页面滚动之外额外下移的距离。 */
export function parallaxShift(offset: number): number {
  return Math.max(0, Math.min(offset, PARALLAX_RANGE * 1.5)) * PARALLAX_SHIFT;
}
