import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ProxyNodeView } from './ProxyView';

/** 节点名，搜索时把命中的部分标成品牌色。 */
@ComponentV2
export struct ProxyNodeName {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require node: ProxyNodeView;
  @Param textSize: number = 14.5;
  @Param leading: number = 19;
  @Param lines: number = 2;

  build() {
    if (this.node.hitStart < 0) {
      Text(this.node.name)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(this.textSize)
        .lineHeight(this.leading)
        .fontWeight(600)
        .fontColor(this.node.selected || this.node.pinned ? this.appStyle.palette.brand : $r('sys.color.font_primary'))
        .maxLines(this.lines)
        .wordBreak(this.lines === 1 ? WordBreak.BREAK_ALL : WordBreak.BREAK_WORD)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    } else {
      Text() {
        Span(this.node.name.slice(0, this.node.hitStart))
        Span(this.node.name.slice(this.node.hitStart, this.node.hitStart + this.node.hitLength))
          .fontColor(this.appStyle.palette.brand)
        Span(this.node.name.slice(this.node.hitStart + this.node.hitLength))
      }
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(this.textSize)
      .lineHeight(this.leading)
      .fontWeight(600)
      .fontColor(this.node.selected || this.node.pinned ? this.appStyle.palette.brand : $r('sys.color.font_primary'))
      .maxLines(this.lines)
      .wordBreak(this.lines === 1 ? WordBreak.BREAK_ALL : WordBreak.BREAK_WORD)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
  }
}
