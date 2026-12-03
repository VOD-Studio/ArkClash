import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { AppGlyph } from '../../components/AppGlyph';

@ComponentV2
export struct DashboardCardHeader {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param title: ResourceStr = '';
  @Param glyph: string = 'profiles';
  @Param chevron: boolean = false;

  build() {
    Row({ space: 6 }) {
      AppGlyph({ name: this.glyph, iconSize: 16, iconColor: $r('sys.color.font_secondary') })
      Text(this.title)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .lineHeight(18)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (this.chevron) {
        AppGlyph({ name: 'chevronForward', iconSize: 14, iconColor: $r('sys.color.font_tertiary') })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 18 })
  }
}
