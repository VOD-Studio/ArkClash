import { curves } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { clearColor, MaskPower, skyColors, SkyColors } from './DashboardHeroColors';
import { PARALLAX_SHRINK, parallaxProgress, parallaxShift } from './DashboardParallax';

// 设计稿以 390 宽画板、首屏内容从 114 开始为基准，光晕位置都换算成相对首屏顶部的偏移。
const SKY_HEIGHT = 446;
const MASK_CENTER = 134;
const EAR_X = 34;
const EAR_Y = 14;
// 首屏淡没时天色保留四成，标题栏背后还留一点主题色。
const SCROLL_FADE = 0.6;
// 入场：光晕从 1.08 倍收回并淡入，像眼罩的光亮起来。
const ENTER_CURVE = curves.cubicBezierCurve(0.2, 0.7, 0.2, 1);

/** 一团椭圆光晕。用子组件而不是 @Builder：按值传参的 @Builder 不随页面宽度和主题刷新。 */
@ComponentV2
struct SkyGlow {
  @Param centerX: number = 0;
  @Param centerY: number = 0;
  @Param radiusX: number = 1;
  @Param radiusY: number = 1;
  @Param inner: string = '#00000000';
  @Param middle: string = '#00000000';
  @Param middleStop: number = 0;

  build() {
    Column()
      .width(this.radiusX * 2)
      .height(this.radiusX * 2)
      .radialGradient({
        center: [this.radiusX, this.radiusX],
        radius: this.radiusX,
        colors: [[this.inner, 0], [this.middle, this.middleStop], [clearColor(this.middle), 1]]
      })
      .scale({ y: this.radiusY / this.radiusX })
      .position({ x: this.centerX - this.radiusX, y: this.centerY - this.radiusX })
  }
}

/**
 * 首页背后的径向光晕，画面是一张抽象的浣熊脸：浅色底是脸，眼罩下透出主题色的光，
 * 左右上角两团暖光对应图标的橘色耳朵。整层跟着首屏的眼罩滚动。不用模糊滤镜也没有无限动画，
 * 只在连接状态切换时淡入淡出。
 */
@ComponentV2
export struct DashboardSky {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param power: MaskPower = 'off';
  @Param contentTop: number = 0;
  @Param skyWidth: number = 0;
  @Param motionEnabled: boolean = false;
  @Param entering: boolean = false;
  @Param scrollOffset: number = 0;
  @Local private shown: boolean = true;

  aboutToAppear(): void {
    this.shown = !this.entering;
  }

  private colors(): SkyColors {
    return skyColors(this.appStyle.palette.brand, this.appStyle.isDark, this.appStyle.palette.pageBackground);
  }

  private layerOpacity(on: boolean): number {
    if (on) {
      return this.power === 'on' ? 1 : this.power === 'busy' ? 0.45 : 0;
    }
    return this.power === 'on' ? 0 : 1;
  }

  // 参数只用来区分两层；随状态变化的值都在内部读 this，按值传参的 @Builder 才能刷新。
  @Builder
  Layer(on: boolean) {
    Stack({ alignContent: Alignment.TopStart }) {
      if (on) {
        SkyGlow({ centerX: this.skyWidth / 2, centerY: this.contentTop + MASK_CENTER - 10, radiusX: 340, radiusY: 230,
          inner: this.colors().onOuter, middle: this.colors().onOuter, middleStop: 0 })
        SkyGlow({ centerX: this.skyWidth / 2, centerY: this.contentTop + MASK_CENTER + 2, radiusX: 220, radiusY: 104,
          inner: this.colors().onInner, middle: this.colors().onInnerEdge, middleStop: 0.55 })
        SkyGlow({ centerX: EAR_X, centerY: this.contentTop + EAR_Y, radiusX: 150, radiusY: 125,
          inner: this.colors().ear, middle: this.colors().earEdge, middleStop: 0.5 })
        SkyGlow({ centerX: this.skyWidth - EAR_X, centerY: this.contentTop + EAR_Y, radiusX: 150, radiusY: 125,
          inner: this.colors().ear, middle: this.colors().earEdge, middleStop: 0.5 })
        SkyGlow({ centerX: this.skyWidth - 50, centerY: this.contentTop + 226, radiusX: 220, radiusY: 150,
          inner: this.colors().accent, middle: this.colors().accent, middleStop: 0 })
      } else {
        SkyGlow({ centerX: this.skyWidth / 2, centerY: this.contentTop + MASK_CENTER - 12, radiusX: 330, radiusY: 220,
          inner: this.colors().offOuter, middle: this.colors().offOuter, middleStop: 0 })
        SkyGlow({ centerX: this.skyWidth / 2, centerY: this.contentTop + MASK_CENTER, radiusX: 240, radiusY: 118,
          inner: this.colors().offInner, middle: this.colors().offInnerEdge, middleStop: 0.55 })
      }
    }
    .width('100%')
    .height(this.contentTop + SKY_HEIGHT)
    .linearGradient({
      angle: 180,
      colors: [[on ? this.colors().onTop : this.colors().offTop, 0],
        [on ? this.colors().onMid : this.colors().offMid, on ? 0.5 : 0.6],
        [this.appStyle.palette.pageBackground, 1]]
    })
    .opacity(this.layerOpacity(on))
    .animation({ duration: this.motionEnabled ? 1200 : 0, curve: Curve.EaseInOut })
  }

  // 上滑时让光晕中心和眼罩中心走同样的距离，包括首屏缩小带来的那一段。
  private rise(): number {
    const offset = Math.max(0, this.scrollOffset);
    return offset - parallaxShift(offset) + MASK_CENTER * PARALLAX_SHRINK * parallaxProgress(offset);
  }

  // 顶部下拉时不能整层下移，否则屏幕顶端露出页面底色：以顶边为锚点拉长，让光晕中心跟上眼罩。
  private stretch(): number {
    return 1 + Math.max(0, -this.scrollOffset) / (this.contentTop + MASK_CENTER);
  }

  @Builder
  Glows() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.Layer(false)
      this.Layer(true)
    }
    .width('100%')
    .height(this.contentTop + SKY_HEIGHT)
    .clip(true)
    .opacity(this.shown ? 1 : 0)
    .scale({ x: this.shown ? 1 : 1.08, y: this.shown ? 1 : 1.08, centerX: '50%',
      centerY: this.contentTop + MASK_CENTER })
    .animation({ duration: this.entering ? 800 : 0, curve: ENTER_CURVE })
    .onAppear((): void => { this.shown = true; })
  }

  // 滚动变换放在外层，不受内层入场动画的影响。
  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.Glows()
    }
    .width('100%')
    .height(this.contentTop + SKY_HEIGHT)
    .translate({ y: -this.rise() })
    .scale({ y: this.stretch(), centerY: 0 })
    .opacity(1 - SCROLL_FADE * parallaxProgress(this.scrollOffset))
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no')
  }
}
