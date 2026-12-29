import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ScrollSheet } from '../../components/ScrollSheet';
import { NoteCard, PrimaryButton, SecondaryButton, SHEET_CARD_RADIUS } from '../../components/SheetParts';
import { PAGE_GUTTER } from '../../components/Theme';

@ComponentV2
export struct ConnectionMitmSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require host: string;
  @Param @Require managed: boolean;
  @Param @Require tlsEnabled: boolean;
  @Param saving: boolean = false;
  @Event onConfirm: () => void = (): void => {};
  @Event onCancel: () => void = (): void => {};
  private readonly scroller: Scroller = new Scroller();

  private disabledHint(): ResourceStr {
    if (!this.managed && !this.tlsEnabled) { return $r('app.string.records_mitm_both_off'); }
    return this.managed ? $r('app.string.records_mitm_tls_off') : $r('app.string.records_mitm_managed_off');
  }

  build() {
    ScrollSheet({
      heading: $r('app.string.records_mitm_add'), dragBar: false,
      scroller: this.scroller, showClose: true, closable: !this.saving, onClose: (): void => this.onCancel()
    }) {
      Scroll(this.scroller) {
        this.Confirmation()
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }

  @Builder
  private Confirmation() {
    Column({ space: 14 }) {
      Text(this.host)
        .fontFamily('monospace')
        .fontSize(16)
        .lineHeight(22)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .wordBreak(WordBreak.BREAK_ALL)
        .width('100%')
        .padding(16)
        .backgroundColor(this.appStyle.palette.cardBackground)
        .borderRadius(SHEET_CARD_RADIUS)
      Text($r('app.string.records_mitm_scope'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(14)
        .lineHeight(20)
        .fontColor($r('sys.color.font_secondary'))
        .width('100%')
      if (!this.managed || !this.tlsEnabled) {
        NoteCard({ icon: $r('sys.symbol.info_circle'), text: this.disabledHint() })
      }
      Row({ space: 10 }) {
        SecondaryButton({ label: $r('app.string.action_cancel'), available: !this.saving,
          onPress: (): void => this.onCancel() })
          .layoutWeight(1)
        PrimaryButton({ label: $r('app.string.action_add'), busy: this.saving,
          onPress: (): void => this.onConfirm() })
          .layoutWeight(1)
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 24 })
  }
}
