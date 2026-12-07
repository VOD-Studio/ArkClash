import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { AppGlyph } from '../../components/AppGlyph';

const BLINK_PERIOD = 400;
const BLINK_DIM = 0.35;

/** 测速中闪烁的闪电。只在测速期间挂载，卸载后动画随组件一起结束。 */
@ComponentV2
export struct ProxyTestGlyph {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param motionEnabled: boolean = false;
  @Local private dim: boolean = false;

  build() {
    Stack() {
      AppGlyph({ name: 'bolt', iconSize: 20, iconColor: this.appStyle.palette.onBrand })
    }
    .opacity(this.dim ? BLINK_DIM : 1)
    .animation(this.motionEnabled ?
      { duration: BLINK_PERIOD, iterations: -1, playMode: PlayMode.Alternate } : { duration: 0 })
    .onAppear((): void => { this.dim = this.motionEnabled; })
  }
}
