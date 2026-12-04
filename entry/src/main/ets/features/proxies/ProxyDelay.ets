import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { PulseDots } from '../../components/PulseDots';
import { uiResourceText } from '../../components/ResourceText';
import { proxyDelayInk, proxyDelayText } from './ProxyLabels';
import { ProxyLatencyChip } from './ProxyLatencyChip';
import { ProxyNodeView } from './ProxyView';

/** 节点上的延迟读数，点它单独测这个节点。网格卡里是一行小字，单列行里是胶囊。 */
@ComponentV2
export struct ProxyDelay {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require node: ProxyNodeView;
  @Param active: boolean = true;
  @Param motionEnabled: boolean = false;
  @Param chip: boolean = false;
  @Param textScale: number = 1;
  @Param restriction: ResourceStr = '';
  @Event onTest: () => void = () => {};

  private statusLabel(): ResourceStr {
    if (this.node.phase === 'queued') {
      return $r('app.string.proxy_test_queued');
    }
    return this.node.phase === 'running' ? $r('app.string.proxy_test_running') : proxyDelayText(this.node.delay);
  }

  private accessibleState(): string {
    const status = uiResourceText(this.getUIContext(), this.statusLabel());
    const restriction = this.restriction !== '' ? this.restriction :
      !this.node.online ? $r('app.string.proxy_test_offline') : '';
    return restriction === '' ? status : `${status}，${uiResourceText(this.getUIContext(), restriction)}`;
  }

  build() {
    Button({ type: ButtonType.Normal }) {
      if (this.chip) {
        ProxyLatencyChip({ delayValue: this.node.delay, testing: this.node.phase !== 'idle',
          motionEnabled: this.motionEnabled && this.active, chipHeight: 26, minimumWidth: 64 })
      } else if (this.node.phase !== 'idle') {
        PulseDots({ motionEnabled: this.motionEnabled && this.active })
      } else {
        Text(proxyDelayText(this.node.delay))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(11.5)
          .lineHeight(15)
          .fontWeight(600)
          .fontFeature('"tnum" on')
          .fontColor(proxyDelayInk(this.node.delay))
          .maxLines(1)
      }
    }
    .constraintSize({ minHeight: 15 * this.textScale, maxWidth: 84 })
    .padding(0)
    .borderRadius(4)
    .backgroundColor(Color.Transparent)
    .enabled(this.active && this.node.testable && this.node.phase === 'idle')
    .accessibilityText($r('app.string.proxy_test_node'))
    .accessibilityDescription(this.accessibleState())
    .onClick(() => this.onTest())
    .visibility(this.node.testable || this.node.phase !== 'idle' || this.node.delay !== 0 ?
      Visibility.Visible : Visibility.None)
  }
}
