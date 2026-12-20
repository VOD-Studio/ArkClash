import { AppearanceState, appAppearance } from './AppearanceState';
import { AppGlyph } from './AppGlyph';
import { headerMenuOptions, MenuSwitch } from './HeaderMenu';
import { uiResourceText } from './ResourceText';
import { COMPACT_TITLE_LINE_HEIGHT, COMPACT_TITLE_SIZE, HEADER_ACTION_SIZE, HEADER_GAP } from './Theme';

// 自定义标题不继承原生文字标题与返回按钮之间的留白。
const BACK_TITLE_GAP = 12;
// 可切换标题的按压高亮与顶部圆键同高，左右留出的内边距从标题留白里扣回，文字位置不变。
const SELECT_PRESS_INSET = 8;

@Builder
function emptyTitleMenu() {}

@ComponentV2
export struct DestinationTitle {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param titleText: ResourceStr = '';
  @Param selectable: boolean = false;
  @Param hasMenu: boolean = false;
  @Param actionGlyph: string = 'chevronDown';
  @BuilderParam menu: () => void = emptyTitleMenu;
  @Event onSelect: () => void = (): void => {};
  @Local private menuOpen: boolean = false;
  private menuSwitch: MenuSwitch = new MenuSwitch();

  @Builder
  TitleText() {
    Text(this.titleText)
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(COMPACT_TITLE_SIZE)
      .lineHeight(COMPACT_TITLE_LINE_HEIGHT)
      .fontWeight(600)
      .fontColor($r('sys.color.font_primary'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .flexShrink(1)
  }

  build() {
    Row() {
      if (this.hasMenu) {
        Button({ type: ButtonType.Capsule }) {
          Row({ space: HEADER_GAP }) {
            this.TitleText()
            AppGlyph({ name: this.actionGlyph, iconSize: 16 })
              .rotate({ angle: this.menuOpen ? 180 : 0 })
              .animation({ duration: 220, curve: Curve.EaseOut })
          }
        }
        .constraintSize({ maxWidth: '100%' })
        .height(HEADER_ACTION_SIZE)
        .buttonStyle(ButtonStyleMode.NORMAL)
        .backgroundColor(this.menuOpen ? $r('sys.color.interactive_pressed') : Color.Transparent)
        .padding({ left: SELECT_PRESS_INSET, right: SELECT_PRESS_INSET })
        .accessibilityText(uiResourceText(this.getUIContext(), this.titleText))
        .bindMenu(this.menuSwitch.shown, this.menu, headerMenuOptions(undefined, {
          placement: Placement.BottomLeft,
          onOpenChange: (open: boolean): void => {
            this.menuOpen = open;
            if (!open) {
              this.menuSwitch.markClosing();
            }
          },
          onDisappear: (): void => { this.menuSwitch.markClosed(); }
        }))
        .onClick((): void => { this.menuSwitch.toggle(); })
      } else if (this.selectable) {
        Button({ type: ButtonType.Capsule }) {
          Row({ space: HEADER_GAP }) {
            this.TitleText()
            AppGlyph({ name: this.actionGlyph, iconSize: 16 })
          }
        }
        .constraintSize({ maxWidth: '100%' })
        .height(HEADER_ACTION_SIZE)
        .buttonStyle(ButtonStyleMode.NORMAL)
        .backgroundColor(Color.Transparent)
        .padding({ left: SELECT_PRESS_INSET, right: SELECT_PRESS_INSET })
        .accessibilityText(uiResourceText(this.getUIContext(), this.titleText))
        .onClick((): void => { this.onSelect(); })
      } else {
        this.TitleText()
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: (this.selectable || this.hasMenu) ? BACK_TITLE_GAP - SELECT_PRESS_INSET : BACK_TITLE_GAP, right: HEADER_GAP })
    .alignItems(VerticalAlign.Center)
  }
}
