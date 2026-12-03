import { AppearanceState, appAppearance } from '../../components/AppearanceState';

const DOT_SIZE = 5;
const DOT_PERIOD = 450;
const DOT_STAGGER = 150;
const DOT_DIM = 0.25;

/** 测速中的三个跳动圆点。只在测速期间挂载，卸载后动画随组件一起结束。 */
@ComponentV2
export struct DashboardDots {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param motionEnabled: boolean = true;
  @Local private lit: boolean = false;

  build() {
    Row({ space: 4 }) {
      ForEach([0, 1, 2], (index: number): void => {
        Circle({ width: DOT_SIZE, height: DOT_SIZE })
          .fill($r('sys.color.font_tertiary'))
          .opacity(this.lit || !this.motionEnabled ? 1 : DOT_DIM)
          .animation(this.motionEnabled ?
            { duration: DOT_PERIOD, delay: index * DOT_STAGGER, iterations: -1, playMode: PlayMode.Alternate } :
            { duration: 0 })
      }, (index: number): string => `${index}`)
    }
    .height(16)
    .accessibilityText($r('app.string.proxy_test_running'))
    .onAppear((): void => { this.lit = true; })
  }
}
