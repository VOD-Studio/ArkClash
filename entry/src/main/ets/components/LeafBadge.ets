import { AppearanceState, appAppearance } from './AppearanceState';
import { AppGlyph } from './AppGlyph';
import { NODE_BADGE, NODE_BADGE_VIEW } from './LeafShape';

/** 四叶徽章：浅色四叶底上放两位地区码或一个图标，首页卡片和代理页共用。 */
@ComponentV2
export struct LeafBadge {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param code: string = '';
  @Param leafSize: number = 36;
  @Param codeSize: number = 11;
  @Param active: boolean = true;
  // 非空时用图标代替地区码。
  @Param glyph: string = '';
  // 纯图标样式：不画四叶底，内容用品牌色。
  @Param plain: boolean = false;

  private ink(): ResourceColor {
    return this.active || this.plain ? this.appStyle.palette.brand : $r('sys.color.font_secondary');
  }

  build() {
    Stack() {
      if (!this.plain) {
        Shape() {
          Path().commands(NODE_BADGE)
            .fill(this.active ? this.appStyle.palette.brandSoft : this.appStyle.palette.track)
            .strokeWidth(0)
        }
        .viewPort({ x: '0px', y: '0px', width: `${NODE_BADGE_VIEW}px`, height: `${NODE_BADGE_VIEW}px` })
        .width(this.leafSize)
        .height(this.leafSize)
      }
      if (this.glyph !== '') {
        AppGlyph({ name: this.glyph, iconSize: this.leafSize / 2, iconColor: this.ink() })
      } else {
        Text(this.code)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(this.codeSize)
          .fontWeight(FontWeight.Bold)
          .letterSpacing(0.3)
          .fontColor(this.ink())
          .maxLines(1)
          .maxFontScale(1)
      }
    }
    .width(this.leafSize)
    .height(this.leafSize)
    .accessibilityLevel('no')
  }
}
