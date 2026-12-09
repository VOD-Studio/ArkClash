import { curves } from '@kit.ArkUI';
import { SymbolIcon } from './SymbolIcon';

// 展开面板与指示箭头共用临界阻尼响应式弹簧：跟手、无过冲回弹，中途反向时无缝继承当前高度和速度。
export const INLINE_EXPAND_CURVE: ICurve = curves.responsiveSpringMotion(0.30, 1.0);
const INLINE_EXPAND_FRAME_RATE: ExpectedFrameRateRange = { min: 60, max: 120, expected: 120 };
// 仅在首次由自适应高度切入收起动画前，用一帧把外层高度锁定为真实像素值，避免直接从 'auto' 跳到 0。
const COLLAPSE_LOCK_FRAME_MS = 16;

type ExpandPhase = 'collapsed' | 'opening' | 'open' | 'closing';

// 逐帧更新布局高度以驱动外层卡片与下方区块同步推开或收拢；普通 height 动画只插值绘制尺寸。
@AnimatableExtend(Column)
function inlineExpandHeight(value: number) {
  .height(value >= 0 ? value : 'auto')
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
 * - 展开稳态使用自然高度，动态增删行时自动适配且永不截断；
 * - 动画期间锁定内部内容自然高度，防止外层裁剪高度把子行压扁或把自然高度覆盖成中间帧高度；
 * - 支持中途快速反切与系统减弱动效设置。
 */
@ComponentV2
export struct InlineExpand {
  @Param expanded: boolean = false;
  @Param reduceMotion: boolean = false;
  @BuilderParam content: () => void = this.emptyContent;
  @Local private phase: ExpandPhase = 'collapsed';
  @Local private displayHeight: number = 0;
  @Local private naturalHeight: number = 0;
  @Local private locking: boolean = false;
  private animVersion: number = 0;
  private lockTimer: number = -1;

  @Builder
  private emptyContent(): void {}

  aboutToAppear(): void {
    if (this.expanded) {
      this.phase = 'open';
      this.displayHeight = -1;
    } else {
      this.phase = 'collapsed';
      this.displayHeight = 0;
    }
  }

  aboutToDisappear(): void {
    this.clearLockTimer();
  }

  private clearLockTimer(): void {
    if (this.lockTimer !== -1) {
      clearTimeout(this.lockTimer);
      this.lockTimer = -1;
    }
  }

  private isAnimating(): boolean {
    return this.phase === 'opening' || this.phase === 'closing';
  }

  @Monitor('expanded')
  onExpandedChange(): void {
    this.clearLockTimer();
    this.animVersion++;
    const version = this.animVersion;
    if (this.reduceMotion) {
      this.locking = false;
      this.phase = this.expanded ? 'open' : 'collapsed';
      this.displayHeight = this.expanded ? -1 : 0;
      return;
    }
    if (this.expanded) {
      this.locking = false;
      if (this.naturalHeight > 0) {
        this.phase = 'opening';
        this.displayHeight = this.naturalHeight;
      } else {
        this.phase = 'open';
        this.displayHeight = -1;
      }
      return;
    }
    // 收起：若当前正处于中途展开，直接从当前实时高度折返到 0；若处于稳态 'auto'，先用零时长帧锁成真实高度再收起。
    if (this.phase === 'opening') {
      this.locking = false;
      this.phase = 'closing';
      this.displayHeight = 0;
      return;
    }
    if (this.naturalHeight <= 0) {
      this.locking = false;
      this.phase = 'collapsed';
      this.displayHeight = 0;
      return;
    }
    this.locking = true;
    this.phase = 'closing';
    this.displayHeight = this.naturalHeight;
    this.lockTimer = setTimeout((): void => {
      this.lockTimer = -1;
      if (this.animVersion === version && !this.expanded && this.phase === 'closing') {
        this.locking = false;
        this.displayHeight = 0;
      }
    }, COLLAPSE_LOCK_FRAME_MS);
  }

  private onHeightFinished(version: number): void {
    if (this.animVersion !== version || this.locking) {
      return;
    }
    if (this.expanded && this.phase === 'opening') {
      this.phase = 'open';
      this.displayHeight = -1;
    } else if (!this.expanded && this.phase === 'closing') {
      this.phase = 'collapsed';
      this.displayHeight = 0;
    }
  }

  private heightAnimation(): AnimateParam {
    if (this.reduceMotion || this.locking || !this.isAnimating()) {
      return { duration: 0 };
    }
    const version = this.animVersion;
    return {
      curve: INLINE_EXPAND_CURVE,
      expectedFrameRateRange: INLINE_EXPAND_FRAME_RATE,
      onFinish: (): void => this.onHeightFinished(version)
    };
  }

  private opacityAnimation(): AnimateParam {
    if (this.reduceMotion || this.locking) {
      return { duration: 0 };
    }
    return this.expanded
      ? { duration: 220, curve: Curve.EaseOut }
      : { duration: 130, curve: Curve.EaseIn };
  }

  private shiftAnimation(): AnimateParam {
    if (this.reduceMotion || this.locking) {
      return { duration: 0 };
    }
    return {
      curve: INLINE_EXPAND_CURVE,
      expectedFrameRateRange: INLINE_EXPAND_FRAME_RATE
    };
  }

  private recordHeight(height: number): void {
    if (height <= 0 || !Number.isFinite(height)) {
      return;
    }
    // 只在完全展开稳态或首次尚未测得高度时记录自然高度，绝不用折叠/展开中间帧的裁剪高度覆盖。
    if (this.phase === 'open' || (this.phase === 'collapsed' && this.naturalHeight <= 0)) {
      if (Math.abs(height - this.naturalHeight) > 0.5) {
        this.naturalHeight = height;
      }
    }
  }

  build() {
    Column() {
      Column() {
        this.content()
      }
      .width('100%')
      // 动画期间固定内部内容高度，避免外层高度收敛时把子行压扁。
      .height(this.isAnimating() && this.naturalHeight > 0 ? this.naturalHeight : undefined)
      .opacity(this.expanded ? 1 : 0)
      .animation(this.opacityAnimation())
      .translate({ y: this.expanded ? 0 : -10 })
      .animation(this.shiftAnimation())
      .onSizeChange((_before: SizeOptions, after: SizeOptions): void => {
        this.recordHeight(Number(after.height));
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .inlineExpandHeight(this.displayHeight)
    .animation(this.heightAnimation())
    .clip(true)
    .hitTestBehavior(this.expanded ? HitTestMode.Default : HitTestMode.None)
    .accessibilityLevel(this.expanded ? 'auto' : 'no-hide-descendants')
  }
}
