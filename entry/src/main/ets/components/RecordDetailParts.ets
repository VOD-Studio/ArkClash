import { AppearanceState, appAppearance } from './AppearanceState';
import { uiResourceText } from './ResourceText';
import { SymbolIcon } from './SymbolIcon';

export interface RecordDetailField {
  key: string;
  title: ResourceStr;
  text: ResourceStr;
  copyText: string;
  danger?: boolean;
  mono?: boolean;
}

export interface DetailActionItem {
  key: string;
  label: ResourceStr;
  icon: Resource;
  danger?: boolean;
}

/** 抽屉小节标题：13fp/600 次要色，统一左右留白与段间距。 */
@ComponentV2
export struct DetailLabel {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param text: ResourceStr = '';
  @Param first: boolean = false;

  build() {
    Text(this.text)
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(13)
      .lineHeight(18)
      .fontWeight(600)
      .fontColor($r('sys.color.font_secondary'))
      .width('100%')
      .padding({ left: 4, right: 4, top: this.first ? 4 : 16, bottom: 8 })
  }
}

/** 键值卡：左 76 宽次要色键名，右侧 15/20 主色值，点按整行复制。 */
@ComponentV2
export struct DetailKvSection {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param fields: RecordDetailField[] = [];
  @Param keyWidth: number = 76;
  @Event onCopy: (text: string) => void = () => {};

  build() {
    Column() {
      Repeat<RecordDetailField>(this.fields).each((ri: RepeatItem<RecordDetailField>): void => {
        Column() {
          if (ri.index > 0) {
            Divider().color(this.appStyle.palette.divider).strokeWidth(0.5)
          }
          Row({ space: 12 }) {
            Text(ri.item.title)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .lineHeight(20)
              .fontColor($r('sys.color.font_secondary'))
              .width(this.keyWidth)
            Text(ri.item.text)
              .fontFamily(ri.item.mono === true ? 'monospace' : this.appStyle.fontFamily)
              .fontSize(ri.item.mono === true ? 13.5 : 15)
              .lineHeight(20)
              .fontWeight(FontWeight.Medium)
              .fontColor(ri.item.danger === true ? $r('app.color.status_error') : $r('sys.color.font_primary'))
              .fontFeature('"tnum" on')
              .wordBreak(WordBreak.BREAK_ALL)
              .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .padding({ left: 16, right: 16, top: 12, bottom: 12 })
          .onClick((): void => {
            if (ri.item.copyText !== '') {
              this.onCopy(ri.item.copyText);
            }
          })
        }
        .width('100%')
      }).key((field: RecordDetailField): string => field.key)
    }
    .width('100%')
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(16)
    .clip(true)
  }
}

/** 紧凑数值格：用于速率、状态码、耗时与正文体积快览。 */
@ComponentV2
export struct DetailMetricTile {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param label: ResourceStr = '';
  @Param valueText: string = '';
  @Param valueColor: ResourceColor = $r('sys.color.font_primary');

  build() {
    Column({ space: 2 }) {
      Text(this.label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
      Text(this.valueText)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(18)
        .lineHeight(24)
        .fontWeight(600)
        .fontColor(this.valueColor)
        .fontFeature('"tnum" on')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(14)
  }
}

/** 动作卡：每行 56 高，24 的图标，分隔线从文字左缘起。 */
@ComponentV2
export struct DetailActionCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param items: DetailActionItem[] = [];
  @Event onTrigger: (key: string) => void = () => {};

  build() {
    Column() {
      ForEach(this.items, (item: DetailActionItem, index: number) => {
        if (index > 0) {
          Divider().color(this.appStyle.palette.divider).strokeWidth(0.5).margin({ left: 54 })
        }
        Row({ space: 14 }) {
          SymbolIcon({ symbol: item.icon, iconSize: 24, iconColor: item.danger === true ? $r('app.color.status_error') : $r('sys.color.icon_secondary') })
          Text(item.label)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .fontColor(item.danger === true ? $r('app.color.status_error') : $r('sys.color.font_primary'))
            .layoutWeight(1)
        }
        .width('100%')
        .height(56)
        .padding({ left: 16, right: 16 })
        .accessibilityText(uiResourceText(this.getUIContext(), item.label))
        .onClick((): void => { this.onTrigger(item.key); })
      }, (item: DetailActionItem): string => item.key)
    }
    .width('100%')
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(16)
    .clip(true)
  }
}
