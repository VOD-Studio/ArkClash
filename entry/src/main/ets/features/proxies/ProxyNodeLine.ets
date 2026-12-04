import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { nodeRegionName } from '../../components/NodeRegion';
import { ProxyNodeCard } from './ProxyNodeCard';
import { ProxyNodeEntry } from './ProxyNodeEntry';
import { ProxyDensity, ProxyIconStyle } from './ProxyLogic';
import { PROXY_ROW_GAP, proxyHeadingHeight, proxyTextScale } from './ProxyMetrics';
import { PROXY_REGION_GROUPS, PROXY_REGION_OTHER, ProxyNodeRow, ProxyNodeView } from './ProxyView';

/** 展开分组里的一行：单列时是节点行（可带地区小标题），否则是一排节点卡。 */
@ReusableV2
@ComponentV2
export struct ProxyNodeLine {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require row: ProxyNodeRow;
  @Param cardType: ProxyDensity = 'standard';
  @Param iconStyle: ProxyIconStyle = 'filled';
  @Param active: boolean = true;
  @Param motionEnabled: boolean = false;
  @Param nestedSurface: boolean = false;
  @Local textScale: number = 1;
  @Event onChoose: (node: string) => void = () => {};
  @Event onTest: (node: string) => void = () => {};
  @Event onActions: (node: string) => void = () => {};

  aboutToAppear(): void {
    this.textScale = proxyTextScale(this.getUIContext());
  }

  private regionTitle(): ResourceStr {
    if (this.row.heading === PROXY_REGION_GROUPS) {
      return $r('app.string.proxy_region_groups');
    }
    if (this.row.heading === PROXY_REGION_OTHER) {
      return $r('app.string.proxy_region_other');
    }
    return nodeRegionName(this.row.nodes[0].name);
  }

  build() {
    Column() {
      if (this.row.heading !== '') {
        Row({ space: 6 }) {
          Text(this.regionTitle())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .lineHeight(18)
            .fontWeight(600)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
          Text($r('app.string.proxy_region_count', this.row.headingCount))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(18)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
        .height(proxyHeadingHeight(this.textScale))
        .padding({ left: 10, right: 10, top: 10, bottom: 4 })
      }
      if (this.row.columns === 1) {
        ForEach(this.row.nodes, (node: ProxyNodeView) => {
          ProxyNodeEntry({
            node: node,
            iconStyle: this.iconStyle,
            active: this.active,
            motionEnabled: this.motionEnabled,
            onChoose: () => this.onChoose(node.id),
            onTest: () => this.onTest(node.id),
            onActions: () => this.onActions(node.id)
          })
        }, (node: ProxyNodeView): string => node.key)
      } else {
        Row({ space: PROXY_ROW_GAP }) {
          ForEach(this.row.nodes, (node: ProxyNodeView) => {
            ProxyNodeCard({
              node: node,
              cardType: this.cardType,
              tight: this.row.tight,
              active: this.active,
              motionEnabled: this.motionEnabled,
              nestedSurface: this.nestedSurface,
              onChoose: () => this.onChoose(node.id),
              onTest: () => this.onTest(node.id),
              onActions: () => this.onActions(node.id)
            })
              .layoutWeight(1)
          }, (node: ProxyNodeView): string => node.key)
          ForEach(this.row.blanks, (blank: string) => {
            Blank()
              .layoutWeight(1)
          }, (blank: string): string => blank)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .padding({ bottom: PROXY_ROW_GAP })
      }
    }
    .width('100%')
  }
}
