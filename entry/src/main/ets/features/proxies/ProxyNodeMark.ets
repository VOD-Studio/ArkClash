import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { AppGlyph } from '../../components/AppGlyph';
import { ProxyListEnv, ProxyNodeView } from './ProxyView';

/** 节点角上的选中标记：手选是品牌色勾，自动挑中是灰勾，手动首选是图钉，切换中转圈。 */
@ComponentV2
export struct ProxyNodeMark {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require node: ProxyNodeView;
  @Param @Require env: ProxyListEnv;
  @Param markSize: number = 20;

  // 首选与实际出站不一致时只用浅底，实际在用的节点另有实心标记。
  private waiting(): boolean {
    return this.node.pinned && !this.node.selected;
  }

  private fill(): ResourceColor {
    if (this.waiting()) {
      return this.appStyle.palette.selectionTonal;
    }
    return this.node.automatic && !this.node.pending ? $r('sys.color.font_tertiary') : this.appStyle.palette.brand;
  }

  build() {
    Stack() {
      if (this.node.pending && this.env.active) {
        LoadingProgress()
          .width(this.markSize - 6)
          .height(this.markSize - 6)
          .color(this.appStyle.palette.onBrand)
          .enableLoading(this.env.active)
      } else {
        AppGlyph({ name: this.node.pinned ? 'pin' : 'check', iconSize: this.markSize - 7,
          iconColor: this.waiting() ? this.appStyle.palette.brand : this.appStyle.palette.onBrand })
      }
    }
    .width(this.markSize)
    .height(this.markSize)
    .borderRadius(this.markSize / 2)
    .backgroundColor(this.fill())
    .hitTestBehavior(HitTestMode.None)
  }
}
