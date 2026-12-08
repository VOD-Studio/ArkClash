import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { PulseDots } from '../../components/PulseDots';
import { proxyDelayFill, proxyDelayInk, proxyDelayText } from './ProxyLabels';

/** 延迟胶囊：分组标题和单列节点行共用，底色按延迟分档，测速中换成三个圆点。 */
@ComponentV2
export struct ProxyLatencyChip {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param delayValue: number = 0;
  @Param testing: boolean = false;
  @Param motionEnabled: boolean = false;
  @Param chipHeight: number = 24;
  @Param minimumWidth: number = 0;

  build() {
    Row({ space: 5 }) {
      if (this.testing) {
        PulseDots({ motionEnabled: this.motionEnabled })
      } else {
        if (this.delayValue !== 0) {
          Circle({ width: 6, height: 6 }).fill(proxyDelayInk(this.delayValue))
        }
        Text(proxyDelayText(this.delayValue))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontWeight(600)
          .fontFeature('"tnum" on')
          .fontColor(this.delayValue === 0 ? $r('sys.color.font_secondary') : proxyDelayInk(this.delayValue))
          .maxLines(1)
      }
    }
    .constraintSize({ minHeight: this.chipHeight, minWidth: this.minimumWidth })
    .padding({ left: 8, right: 8 })
    .borderRadius(this.chipHeight / 2)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.testing ? this.appStyle.palette.track :
      proxyDelayFill(this.delayValue, this.appStyle.palette.track))
  }
}
