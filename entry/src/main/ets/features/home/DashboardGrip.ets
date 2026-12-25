const DOT = 2.6;
// 16×16 里两列三行圆点的圆心。
const DOT_COLUMNS: number[] = [5.5, 10.5];
const DOT_ROWS: number[] = [3.5, 8, 12.5];

/** 编辑组件时卡片右上角的拖动提示点。 */
@ComponentV2
export struct DashboardGrip {
  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      ForEach(DOT_COLUMNS, (x: number): void => {
        ForEach(DOT_ROWS, (y: number): void => {
          Circle({ width: DOT, height: DOT })
            .fill($r('sys.color.font_tertiary'))
            .position({ x: x - DOT / 2, y: y - DOT / 2 })
        }, (y: number): string => `dot-${x}-${y}`)
      }, (x: number): string => `col-${x}`)
    }
    .width(16)
    .height(16)
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no')
  }
}
