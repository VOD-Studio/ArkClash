import { curves } from '@kit.ArkUI';
import { SymbolIcon } from './SymbolIcon';

// 展开面板与指示箭头共用临界阻尼响应式弹簧：跟手、无过冲回弹，中途反向时无缝继承当前高度和速度。
export const INLINE_EXPAND_CURVE: ICurve = curves.responsiveSpringMotion(0.30, 1.0);
const INLINE_EXPAND_FRAME_RATE: ExpectedFrameRateRange = { min: 60, max: 120, expected: 120 };

// 逐帧更新布局高度以驱动外层卡片与下方区块同步推开或收拢；普通 height 动画只插值绘制尺寸。
@AnimatableExtend(Scroll)
function inlineExpandHeight(value: number) {
  .height(value)
}

/** 与 InlineExpand 联动的旋转箭头，替代 chevron_up/chevron_down 硬切。 */
@ComponentV2
export struct ExpandChevron {
  @Param expanded: boolean = false;
  @Param reduceMotion: boolean = false;
  @Param iconSize: number = 14;
  @Param iconColor: ResourceColor = $r('sys.color.icon_secondary');

  build() {
    SymbolIcon({
      symbol: $r('sys.symbol.chevron_down'),
      iconSize: this.iconSize,
      iconColor: this.iconColor
    })
      .rotate({ angle: this.expanded ? 180 : 0 })
      .animation(this.reduceMotion ? { duration: 0 } : {
        curve: INLINE_EXPAND_CURVE,
        expectedFrameRateRange: INLINE_EXPAND_FRAME_RATE
      })
  }
}

/**
 * 行内平滑展开容器：
 * 借助禁用滚动交互的 Scroll 始终以无约束高度测量子内容，避免外层高度动画压扁子行或截断自然高度；
 * 目标高度严格由 expanded 唯一决定（0 或自然高度），无定时器和哨兵值，支持任意次展开收起与中途反切。
 */
@ComponentV2
export struct InlineExpand {
  @Param expanded: boolean = false;
  @Param reduceMotion: boolean = false;
  @BuilderParam content: () => void = this.emptyContent;
  @Local private naturalHeight: number = 0;
  // 首次测得自然高度前关闭动画，避免页面打开时已展开的面板从 0 弹开。
  @Local private ready: boolean = false;

  @Builder
  private emptyContent(): void {}

  @Monitor('expanded')
  onExpandedChange(): void {
    if (!this.ready && this.naturalHeight > 0) {
      this.ready = true;
    }
  }

  private heightAnimation(): AnimateParam {
    if (this.reduceMotion || !this.ready) {
      return { duration: 0 };
    }
    return {
      curve: INLINE_EXPAND_CURVE,
      expectedFrameRateRange: INLINE_EXPAND_FRAME_RATE
    };
  }

  private opacityAnimation(): AnimateParam {
    if (this.reduceMotion || !this.ready) {
      return { duration: 0 };
    }
    return this.expanded
      ? { duration: 220, curve: Curve.EaseOut }
      : { duration: 130, curve: Curve.EaseIn };
  }

  private shiftAnimation(): AnimateParam {
    if (this.reduceMotion || !this.ready) {
      return { duration: 0 };
    }
    return {
      curve: INLINE_EXPAND_CURVE,
      expectedFrameRateRange: INLINE_EXPAND_FRAME_RATE
    };
  }

  build() {
    Scroll() {
      Column() {
        this.content()
      }
      .width('100%')
      .opacity(this.expanded ? 1 : 0)
      .animation(this.opacityAnimation())
      .translate({ y: this.expanded ? 0 : -10 })
      .animation(this.shiftAnimation())
      .onSizeChange((_before: SizeOptions, after: SizeOptions): void => {
        const height = Number(after.height);
        if (height > 0 && Number.isFinite(height) && Math.abs(height - this.naturalHeight) > 0.5) {
          const hadHeight = this.naturalHeight > 0;
          this.naturalHeight = height;
          if (hadHeight) {
            this.ready = true;
          }
        }
      })
    }
    .width('100%')
    .align(Alignment.TopStart)
    .scrollable(ScrollDirection.Vertical)
    .enableScrollInteraction(false)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .inlineExpandHeight(this.expanded ? this.naturalHeight : 0)
    .animation(this.heightAnimation())
    .clip(true)
    .hitTestBehavior(this.expanded ? HitTestMode.Default : HitTestMode.None)
    .accessibilityLevel(this.expanded ? 'auto' : 'no-hide-descendants')
  }
}
