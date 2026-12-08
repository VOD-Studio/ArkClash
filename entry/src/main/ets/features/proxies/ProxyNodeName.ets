import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { displayNodeText, splitNodeTag } from '../../components/NodeRegion';
import { ProxyNodeView } from './ProxyView';

/** 节点名，搜索时把命中的部分标成品牌色。 */
@ComponentV2
export struct ProxyNodeName {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require node: ProxyNodeView;
  @Param textSize: number = 14.5;
  @Param leading: number = 19;
  @Param lines: number = 2;
  // 把「【1.5x】」这类前缀交给旁边的小标签，名字只留线路和地区；窄卡不显示标签时传 false，保留原名。
  @Param stripTag: boolean = true;
  // 选中态是否将名称染成品牌色；单列行对齐首页节点抽屉，保持主文字色靠底色与徽章对勾标识。
  @Param accentSelected: boolean = true;

  // 前缀被去掉的长度，搜索命中的位置要跟着前移。
  private prefix(): number {
    return this.stripTag ? this.node.name.length - splitNodeTag(this.node.name).name.length : 0;
  }

  private shown(): string {
    return displayNodeText(this.stripTag ? splitNodeTag(this.node.name).name : this.node.name);
  }

  private hitStart(): number {
    if (this.node.hitStart < 0) { return -1; }
    const end = this.node.hitStart + this.node.hitLength - this.prefix();
    return end <= 0 ? -1 : Math.max(0, this.node.hitStart - this.prefix());
  }

  private hitLength(): number {
    const start = this.node.hitStart - this.prefix();
    return start >= 0 ? this.node.hitLength : this.node.hitLength + start;
  }

  build() {
    if (this.hitStart() < 0) {
      Text(this.shown())
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(this.textSize)
        .lineHeight(this.leading)
        .fontWeight(600)
        .fontColor(this.accentSelected && (this.node.selected || this.node.pinned) ?
          this.appStyle.palette.brand : $r('sys.color.font_primary'))
        .maxLines(this.lines)
        .wordBreak(this.lines === 1 ? WordBreak.BREAK_ALL : WordBreak.BREAK_WORD)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    } else {
      Text() {
        Span(this.shown().slice(0, this.hitStart()))
        Span(this.shown().slice(this.hitStart(), this.hitStart() + this.hitLength()))
          .fontColor(this.appStyle.palette.brand)
        Span(this.shown().slice(this.hitStart() + this.hitLength()))
      }
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(this.textSize)
      .lineHeight(this.leading)
      .fontWeight(600)
      .fontColor(this.accentSelected && (this.node.selected || this.node.pinned) ?
        this.appStyle.palette.brand : $r('sys.color.font_primary'))
      .maxLines(this.lines)
      .wordBreak(this.lines === 1 ? WordBreak.BREAK_ALL : WordBreak.BREAK_WORD)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
  }
}
