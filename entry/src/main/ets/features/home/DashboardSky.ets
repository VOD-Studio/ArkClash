import { curves } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { clearColor, MaskPower, skyColors, SkyColors } from './DashboardHeroColors';

// 设计稿以 390 宽画板、首屏内容从 114 开始为基准，光晕位置都换算成相对首屏顶部的偏移。
const SKY_HEIGHT = 446;
const MASK_CENTER = 134;
const EAR_X = 34;
const EAR_Y = 14;
// 入场：光晕从 1.08 倍收回并淡入，像眼罩的光亮起来。
const ENTER_CURVE = curves.cubicBezierCurve(0.2, 0.7, 0.2, 1);

/**
 * 首页背后静态的径向光晕，画面是一张抽象的浣熊脸：浅色底是脸，眼罩下透出主题色的光，
 * 左右上角两团暖光对应图标的橘色耳朵。不用模糊滤镜也没有无限动画，只在连接状态切换时淡入淡出。
 */
@ComponentV2
export struct DashboardSky {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param power: MaskPower = 'off';
  @Param contentTop: number = 0;
  @Param skyWidth: number = 0;
  @Param motionEnabled: boolean = false;
  @Param entering: boolean = false;
  @Local private shown: boolean = true;

  aboutToAppear(): void {
    this.shown = !this.entering;
  }

  private colors(): SkyColors {
    return skyColors(this.appStyle.palette.brand, this.appStyle.isDark, this.appStyle.palette.pageBackground);
  }

  @Builder
  Glow(centerX: number, centerY: number, radiusX: number, radiusY: number, inner: string, middle: string,
    middleStop: number) {
    Column()
      .width(radiusX * 2)
      .height(radiusX * 2)
      .radialGradient({
        center: [radiusX, radiusX],
        radius: radiusX,
        colors: [[inner, 0], [middle, middleStop], [clearColor(middle), 1]]
      })
      .scale({ y: radiusY / radiusX })
      .position({ x: centerX - radiusX, y: centerY - radiusX })
  }

  @Builder
  Layer(on: boolean, colors: SkyColors, layerOpacity: number) {
    Stack({ alignContent: Alignment.TopStart }) {
      if (on) {
        this.Glow(this.skyWidth / 2, this.contentTop + MASK_CENTER - 10, 340, 230, colors.onOuter, colors.onOuter, 0)
        this.Glow(this.skyWidth / 2, this.contentTop + MASK_CENTER + 2, 220, 104, colors.onInner, colors.onInnerEdge,
          0.55)
        this.Glow(EAR_X, this.contentTop + EAR_Y, 150, 125, colors.ear, colors.earEdge, 0.5)
        this.Glow(this.skyWidth - EAR_X, this.contentTop + EAR_Y, 150, 125, colors.ear, colors.earEdge, 0.5)
        this.Glow(this.skyWidth - 50, this.contentTop + 226, 220, 150, colors.accent, colors.accent, 0)
      } else {
        this.Glow(this.skyWidth / 2, this.contentTop + MASK_CENTER - 12, 330, 220, colors.offOuter, colors.offOuter, 0)
        this.Glow(this.skyWidth / 2, this.contentTop + MASK_CENTER, 240, 118, colors.offInner, colors.offInnerEdge,
          0.55)
      }
    }
    .width('100%')
    .height(this.contentTop + SKY_HEIGHT)
    .linearGradient({
      angle: 180,
      colors: [[on ? colors.onTop : colors.offTop, 0], [on ? colors.onMid : colors.offMid, on ? 0.5 : 0.6],
        [this.appStyle.palette.pageBackground, 1]]
    })
    .opacity(layerOpacity)
    .animation({ duration: this.motionEnabled ? 1200 : 0, curve: Curve.EaseInOut })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.Layer(false, this.colors(), this.power === 'on' ? 0 : 1)
      this.Layer(true, this.colors(), this.power === 'on' ? 1 : this.power === 'busy' ? 0.45 : 0)
    }
    .width('100%')
    .height(this.contentTop + SKY_HEIGHT)
    .clip(true)
    .opacity(this.shown ? 1 : 0)
    .scale({ x: this.shown ? 1 : 1.08, y: this.shown ? 1 : 1.08, centerX: '50%',
      centerY: this.contentTop + MASK_CENTER })
    .animation({ duration: this.entering ? 800 : 0, curve: ENTER_CURVE })
    .onAppear((): void => { this.shown = true; })
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no')
  }
}
