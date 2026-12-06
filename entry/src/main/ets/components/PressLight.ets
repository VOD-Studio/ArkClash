/**
 * 点光源：按下时在触点处亮起一团柔光，松手淡出。放进卡片的 overlay，卡片自己负责按压缩放和松手回弹（脉冲）。
 * 设计规范「按压」：记录卡、活动卡、回顾卡用点光源 + 松手脉冲（缩放 0.97）。
 */
@ComponentV2
export struct PressLight {
  @Param on: boolean = false;
  /** 触点在卡片内的位置（vp）。 */
  @Param pointX: number = 0;
  @Param pointY: number = 0;
  @Param cornerRadius: number = 16;
  @Param reduceMotion: boolean = true;

  build() {
    Column()
      .width('100%')
      .height('100%')
      .borderRadius(this.cornerRadius)
      .radialGradient({
        center: [this.pointX, this.pointY],
        radius: 110,
        colors: [[$r('sys.color.interactive_pressed'), 0], [Color.Transparent, 1]]
      })
      .opacity(this.on && !this.reduceMotion ? 1 : 0)
      .animation(this.reduceMotion ? { duration: 0 } : { duration: this.on ? 80 : 260, curve: Curve.EaseOut })
      .hitTestBehavior(HitTestMode.None)
  }
}
