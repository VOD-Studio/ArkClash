import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { SheetIconButton } from '../../components/SheetParts';
import {
  COMPACT_TITLE_LINE_HEIGHT, COMPACT_TITLE_SIZE, HEADER_GAP, PAGE_GUTTER, SHEET_HEADER_TOP
} from '../../components/Theme';

@ComponentV2
export struct ProfileSheetHeader {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param titleText: ResourceStr = '';
  @Param confirmLabel: ResourceStr = $r('app.string.action_save');
  @Param saving: boolean = false;
  @Param canSave: boolean = true;
  @BuilderParam actions: () => void = profileHeaderActions;
  @Event onSave: () => void = (): void => {};
  @Event onClose: () => void = (): void => {};

  build() {
    Row({ space: HEADER_GAP }) {
      SheetIconButton({
        icon: $r('sys.symbol.xmark'),
        label: $r('app.string.action_cancel'),
        available: !this.saving,
        onPress: (): void => this.onClose()
      })
      Text(this.titleText)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(COMPACT_TITLE_SIZE).lineHeight(COMPACT_TITLE_LINE_HEIGHT).fontWeight(600)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center).layoutWeight(1)
      this.actions()
      SheetIconButton({
        icon: $r('sys.symbol.checkmark'),
        iconColor: this.appStyle.palette.brand,
        label: this.confirmLabel,
        available: this.canSave && !this.saving,
        busy: this.saving,
        onPress: (): void => this.onSave()
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: SHEET_HEADER_TOP, bottom: 10 })
  }
}

@Builder
function profileHeaderActions() {}
