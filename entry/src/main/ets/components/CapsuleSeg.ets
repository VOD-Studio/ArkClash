import { curves } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from './AppearanceState';
import { uiResourceText } from './ResourceText';

export interface CapsuleSegOption {
  key: string;
  label: ResourceStr;
}

// 胶囊分段选择器：滑块在轨道内弹簧平移动画，支持无障碍减弱动效。
@ComponentV2
export struct CapsuleSeg {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param options: CapsuleSegOption[] = [];
  @Param selectedIndex: number = 0;
  @Param reduceMotion: boolean = false;
  @Event onSelect: (index: number) => void = () => {};
  @Local private trackWidth: number = 0;

  private activeIndex(): number {
    if (this.options.length === 0) {
      return 0;
    }
    return Math.max(0, Math.min(this.selectedIndex, this.options.length - 1));
  }

  private thumbWidth(): number {
    if (this.trackWidth <= 6 || this.options.length === 0) {
      return 0;
    }
    return (this.trackWidth - 6) / this.options.length;
  }

  private thumbOffset(): number {
    return this.thumbWidth() * this.activeIndex();
  }

  build() {
    Stack({ alignContent: Alignment.Start }) {
      if (this.thumbWidth() > 0) {
        Row()
          .width(this.thumbWidth())
          .height(34)
          .borderRadius(100)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .shadow({ radius: 6, offsetY: 1, color: $r('app.color.dashboard_shadow') })
          .translate({ x: this.thumbOffset() })
          .animation(this.reduceMotion ? { duration: 0 } :
            { curve: curves.springMotion(0.32, 0.86) })
      }
      Row() {
        ForEach(this.options, (option: CapsuleSegOption, index: number) => {
          Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            Text(option.label)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontWeight(this.activeIndex() === index ? FontWeight.Medium : FontWeight.Normal)
              // 设计稿：选中项用主题色，其余用次要色。
              .fontColor(this.activeIndex() === index ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .height(34)
          .padding({ left: 6, right: 6 })
          .borderRadius(100)
          .backgroundColor(Color.Transparent)
          .accessibilityText(uiResourceText(this.getUIContext(), option.label))
          .accessibilitySelected(this.activeIndex() === index)
          .onClick((): void => {
            if (index !== this.activeIndex()) {
              this.onSelect(index);
            }
          })
        }, (option: CapsuleSegOption): string => option.key)
      }
      .width('100%')
      .height(34)
    }
    .width('100%')
    .height(40)
    .padding(3)
    .borderRadius(100)
    .backgroundColor(this.appStyle.palette.surfaceBlock)
    .onSizeChange((_oldSize: SizeOptions, newSize: SizeOptions): void => {
      const nextWidth = Number(newSize.width ?? 0);
      if (Number.isFinite(nextWidth) && nextWidth > 0 && Math.abs(nextWidth - this.trackWidth) > 0.5) {
        this.trackWidth = nextWidth;
      }
    })
  }
}
