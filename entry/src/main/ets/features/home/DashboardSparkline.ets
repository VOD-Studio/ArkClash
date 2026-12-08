const SPARK_HEIGHT = 22;
// 描边宽 1.6，上下各留一点，峰值和零线不被裁掉。
const SPARK_TOP = 2;
const SPARK_BOTTOM = 20.5;

/** 首页统计块里的迷你走势图：折线加淡色面积；少于两个点时只画一条零线。 */
@ComponentV2
export struct DashboardSparkline {
  @Param values: number[] = [];
  @Param color: ResourceColor = Color.Transparent;
  @Param filled: boolean = true;
  // 纵轴满刻度的最小值：空闲时的零星数据不放大成尖峰。
  @Param minPeak: number = 1;
  @Local private trackWidth: number = 0;

  // Path 的坐标是物理像素。
  private point(x: number, y: number): string {
    const context = this.getUIContext();
    return `${context.vp2px(x)} ${context.vp2px(y)}`;
  }

  private line(): string {
    if (this.values.length < 2) {
      return `M${this.point(0, SPARK_BOTTOM)} L${this.point(this.trackWidth, SPARK_BOTTOM)}`;
    }
    let peak = this.minPeak;
    for (const value of this.values) {
      peak = Math.max(peak, value);
    }
    const step = this.trackWidth / (this.values.length - 1);
    return this.values.map((value: number, index: number): string => (index === 0 ? 'M' : 'L') +
      this.point(index * step, SPARK_BOTTOM - (SPARK_BOTTOM - SPARK_TOP) * Math.max(0, value) / peak)).join(' ');
  }

  private area(): string {
    return `${this.line()} L${this.point(this.trackWidth, SPARK_HEIGHT)} L${this.point(0, SPARK_HEIGHT)} Z`;
  }

  build() {
    Stack() {
      if (this.trackWidth > 0) {
        Path()
          .width('100%')
          .height(SPARK_HEIGHT)
          .commands(this.area())
          .fill(this.color)
          .fillOpacity(this.filled ? 0.12 : 0)
          .strokeWidth(0)
        Path()
          .width('100%')
          .height(SPARK_HEIGHT)
          .commands(this.line())
          .fillOpacity(0)
          .stroke(this.color)
          .strokeWidth(1.6)
          .strokeLineCap(LineCapStyle.Round)
          .strokeLineJoin(LineJoinStyle.Round)
      }
    }
    .width('100%')
    .height(SPARK_HEIGHT)
    .accessibilityLevel('no')
    .onSizeChange((_previous: SizeOptions, current: SizeOptions): void => {
      this.trackWidth = Number(current.width);
    })
  }
}
