// 行内平滑展开容器：展开与收起尊重系统减弱动效设置。
@ComponentV2
export struct InlineExpand {
  @Param expanded: boolean = false;
  @Param reduceMotion: boolean = false;
  @BuilderParam content: () => void = this.emptyContent;

  @Builder
  private emptyContent(): void {}

  private expandTransition(): TransitionEffect {
    if (this.reduceMotion) {
      return TransitionEffect.IDENTITY;
    }
    return TransitionEffect.asymmetric(
      TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -6 }))
        .animation({ duration: 200, curve: Curve.EaseOut }),
      TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -4 }))
        .animation({ duration: 150, curve: Curve.EaseIn })
    );
  }

  build() {
    Column() {
      if (this.expanded) {
        Column() {
          this.content()
        }
        .width('100%')
        .transition(this.expandTransition())
      }
    }
    .width('100%')
    .clip(true)
  }
}
