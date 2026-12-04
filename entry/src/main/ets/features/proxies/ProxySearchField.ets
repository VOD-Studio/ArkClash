import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { AppGlyph } from '../../components/AppGlyph';
import { appearanceFade } from '../../components/AppearancePalette';
import { PAGE_GUTTER } from '../../components/Theme';

const FIELD_HEIGHT = 40;
const FIELD_ID = 'proxy_search_field';
/** 搜索框在标题栏下方占的高度，列表顶部要多让出这一段。 */
export const PROXY_SEARCH_EXTENT = 48;

/** 标题栏下方的搜索框。清除键先清空搜索词，已经是空的就收起搜索。 */
@ComponentV2
export struct ProxySearchField {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param query: string = '';
  @Event onQuery: (query: string) => void = (_query: string): void => {};
  @Event onClose: () => void = (): void => {};

  build() {
    Column() {
      Row({ space: 8 }) {
        AppGlyph({ name: 'search', iconSize: 18, iconColor: $r('sys.color.font_tertiary') })
        TextInput({ text: this.query, placeholder: $r('app.string.proxy_search') })
          .id(FIELD_ID)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15)
          .layoutWeight(1)
          .height(FIELD_HEIGHT - 4)
          .padding(0)
          .borderRadius(0)
          .backgroundColor(Color.Transparent)
          .caretColor(this.appStyle.palette.brand)
          .enterKeyType(EnterKeyType.Search)
          .onChange((query: string): void => { this.onQuery(query); })
          .onAppear((): void => {
            // 挂载后的下一拍再要焦点，输入框此时才在焦点树里。
            setTimeout((): void => {
              try {
                this.getUIContext().getFocusController().requestFocus(FIELD_ID);
              } catch (e) {
                // 页面已经离开时要不到焦点，忽略。
              }
            }, 0);
          })
        Button({ type: ButtonType.Circle }) {
          AppGlyph({ name: 'close', iconSize: 14, iconColor: $r('sys.color.font_secondary') })
        }
        .width(28)
        .height(28)
        .padding(0)
        .backgroundColor(this.appStyle.palette.track)
        .accessibilityText($r('app.string.proxy_search_close'))
        .onClick((): void => {
          if (this.query === '') {
            this.onClose();
          } else {
            this.onQuery('');
          }
        })
      }
      .width('100%')
      .height(FIELD_HEIGHT)
      .padding({ left: 12, right: 6 })
      .borderRadius(FIELD_HEIGHT / 2)
      .border({ width: 1.5, color: this.appStyle.palette.brand })
      .backgroundColor(this.appStyle.palette.cardBackground)
    }
    .width('100%')
    .height(PROXY_SEARCH_EXTENT + 8)
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
    // 正文从搜索框背后滚过时淡出，和上面的标题栏连成一片。
    .linearGradient({
      colors: [[this.appStyle.palette.pageBackground, 0], [this.appStyle.palette.pageBackground, 0.7],
        [appearanceFade(this.appStyle.palette.pageBackground), 1]]
    })
    .hitTestBehavior(HitTestMode.Transparent)
  }
}
