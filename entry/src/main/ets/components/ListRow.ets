import { AppearanceState, appAppearance } from './AppearanceState';
import { AppIcon } from './AppIcon';
import { SymbolIcon } from './SymbolIcon';

/** 分组列表里的一行，单行 56vp、双行 64vp，点按时显示按压背景。 */
@ComponentV2
export struct ListRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param icon: Resource | undefined = undefined;
  // 设计稿图标集里的键；设了就优先用它。
  @Param iconName: string = '';
  @Param iconColor: ResourceColor = $r('sys.color.icon_secondary');
  @Param title: ResourceStr = '';
  @Param subtitle: ResourceStr = '';
  @Param value: ResourceStr = '';
  @Param valueDot: ResourceColor | undefined = undefined;
  @Param trailingIcon: Resource | undefined = undefined;
  @Param chevron: boolean = true;
  @Param busy: boolean = false;
  @Event onTap: () => void = () => {};

  build() {
    Row({ space: 14 }) {
      if (this.iconName !== '') {
        AppIcon({ name: this.iconName, iconSize: 24, iconColor: this.iconColor })
      } else if (this.icon !== undefined) {
        SymbolIcon({ symbol: this.icon, iconSize: 24, iconColor: this.iconColor })
      }
      Column({ space: 2 }) {
        Text(this.title)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .lineHeight(22)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subtitle !== '') {
          Text(this.subtitle)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .lineHeight(18)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.value !== '') {
        Row({ space: 6 }) {
          if (this.valueDot !== undefined) {
            Row()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.valueDot)
          }
          Text(this.value)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(14)
            .fontFeature('"tnum" on')
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(VerticalAlign.Center)
        .constraintSize({ maxWidth: '52%' })
      }
      if (this.busy) {
        LoadingProgress()
          .width(20)
          .height(20)
          .color(this.appStyle.palette.brand)
      } else {
        if (this.trailingIcon !== undefined) {
          SymbolIcon({ symbol: this.trailingIcon, iconSize: 22, iconColor: $r('sys.color.icon_secondary') })
        }
        if (this.chevron) {
          SymbolIcon({ symbol: $r('sys.symbol.chevron_right'), iconSize: 18, iconColor: $r('sys.color.font_tertiary') })
        }
      }
    }
    .width('100%')
    .constraintSize({ minHeight: this.subtitle !== '' ? 64 : 56 })
    .padding({ left: 16, right: 14, top: 8, bottom: 8 })
    .stateStyles({
      pressed: {
        .backgroundColor($r('sys.color.interactive_pressed'))
      },
      normal: {
        .backgroundColor(Color.Transparent)
      }
    })
    .onClick(() => this.onTap())
  }
}
