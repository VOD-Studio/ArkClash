import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ListRow } from '../../components/ListRow';
import { CARD_RADIUS } from '../../components/Theme';

@ComponentV2
export struct MitmGuideCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param hasDomains: boolean = false;
  @Param recording: boolean = false;
  @Event onCertificate: () => void = (): void => {};
  @Event onDomains: () => void = (): void => {};
  @Event onCaptures: () => void = (): void => {};
  @Event onLater: () => void = (): void => {};

  build() {
    Column() {
      Row({ space: 8 }) {
        Text($r('app.string.mitm_guide_title'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(17)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
        Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          Text($r('app.string.mitm_guide_later'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(14)
            .fontColor(this.appStyle.palette.brand)
        }
        .height(44)
        .onClick((): void => this.onLater())
      }
      .width('100%')
      .padding({ left: 16, right: 4, top: 4 })
      Text($r('app.string.mitm_guide_enabled'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .lineHeight(18)
        .fontColor($r('sys.color.font_secondary'))
        .padding({ left: 16, right: 16, bottom: 8 })
        .width('100%')
      ListRow({
        title: $r('app.string.mitm_guide_install'), icon: $r('sys.symbol.lock_shield'),
        subtitle: $r('app.string.mitm_guide_install_hint'), value: $r('app.string.mitm_guide_tutorial'),
        onTap: (): void => this.onCertificate()
      })
      Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
      ListRow({
        title: $r('app.string.mitm_guide_choose'), icon: $r('sys.symbol.link'),
        subtitle: this.hasDomains ? $r('app.string.mitm_state_ready') : $r('app.string.mitm_guide_choose_hint'),
        value: this.hasDomains ? '' : $r('app.string.action_add'),
        onTap: (): void => this.onDomains()
      })
      if (this.hasDomains) {
        Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
        ListRow({
          title: $r('app.string.mitm_captures_title'), iconName: 'record',
          subtitle: this.recording ? $r('app.string.mitm_guide_visit') : $r('app.string.mitm_guide_check'),
          onTap: (): void => this.onCaptures()
        })
      }
    }
    .width('100%')
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(CARD_RADIUS)
    .clip(true)
  }
}
