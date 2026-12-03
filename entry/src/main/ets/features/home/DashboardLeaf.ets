import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { NODE_BADGE, NODE_BADGE_VIEW } from './DashboardMaskPaths';

/** 首页卡片里的四叶徽标：浅色四叶底加两位地区码，出口卡右上角和代理组行共用。 */
@ComponentV2
export struct DashboardLeaf {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param code: string = '';
  @Param leafSize: number = 36;
  @Param codeSize: number = 11;
  @Param active: boolean = true;

  build() {
    Stack() {
      Shape() {
        Path().commands(NODE_BADGE)
          .fill(this.active ? this.appStyle.palette.brandSoft : this.appStyle.palette.track)
          .strokeWidth(0)
      }
      .viewPort({ x: '0px', y: '0px', width: `${NODE_BADGE_VIEW}px`, height: `${NODE_BADGE_VIEW}px` })
      .width(this.leafSize)
      .height(this.leafSize)
      Text(this.code)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(this.codeSize)
        .fontWeight(FontWeight.Bold)
        .letterSpacing(0.3)
        .fontColor(this.active ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
        .maxLines(1)
    }
    .width(this.leafSize)
    .height(this.leafSize)
    .accessibilityLevel('no')
  }
}
