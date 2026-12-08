import { common } from '@kit.AbilityKit';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { animationsEnabled } from '../../components/Motion';
import { PROXY_GROUP_GAP, PROXY_GROUP_RADIUS } from './ProxyMetrics';

const PLACEHOLDERS = 6;
const PULSE_PERIOD = 700;
const PULSE_DIM = 0.45;

/** 代理组读取中的占位卡，尺寸和真实分组标题一致，数据到了不跳动。 */
@ComponentV2
export struct ProxySkeleton {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param motionEnabled: boolean = false;
  @Local private dim: boolean = false;
  private pulsing: boolean = false;

  aboutToAppear(): void {
    this.pulsing = this.motionEnabled &&
      animationsEnabled(this.getUIContext().getHostContext() as common.UIAbilityContext);
  }

  @Builder
  private Bar(barWidth: number, barHeight: number, radius: number) {
    Row()
      .width(barWidth)
      .height(barHeight)
      .borderRadius(radius)
      .backgroundColor(this.appStyle.palette.track)
  }

  build() {
    Column({ space: PROXY_GROUP_GAP }) {
      ForEach(Array.from<number, number>({ length: PLACEHOLDERS }, (_value: number, index: number): number => index),
        (_index: number): void => {
          Row({ space: 12 }) {
            this.Bar(36, 36, 13)
            Column({ space: 8 }) {
              this.Bar(96, 12, 6)
              this.Bar(140, 10, 5)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            this.Bar(60, 24, 12)
          }
          .width('100%')
          .height(64)
          .padding({ left: 14, right: 14 })
          .borderRadius(PROXY_GROUP_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
        }, (index: number): string => `${index}`)
    }
    .width('100%')
    .opacity(this.dim ? PULSE_DIM : 1)
    .animation(this.pulsing ?
      { duration: PULSE_PERIOD, iterations: -1, playMode: PlayMode.Alternate } : { duration: 0 })
    .onAppear((): void => { this.dim = this.pulsing; })
    .accessibilityText($r('app.string.proxy_loading'))
  }
}
