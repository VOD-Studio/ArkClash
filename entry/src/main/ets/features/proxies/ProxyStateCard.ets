import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { AppGlyph } from '../../components/AppGlyph';
import { PROXY_GROUP_RADIUS } from './ProxyMetrics';

export type ProxyNoticeState = '' | 'direct' | 'offline';

/** 列表顶部的状态卡：说明现在的选择为什么还没生效，直连模式下附一个切回规则的按钮。 */
@ComponentV2
export struct ProxyStateCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param kind: ProxyNoticeState = 'offline';
  @Param available: boolean = true;
  @Event onRuleMode: () => void = (): void => {};

  build() {
    Row({ space: 12 }) {
      AppGlyph({ name: this.kind === 'direct' ? 'arrowForward' : 'power', iconSize: 24,
        iconColor: $r('sys.color.font_secondary') })
      Column() {
        Text(this.kind === 'direct' ? $r('app.string.proxy_direct_title') : $r('app.string.proxy_offline_title'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15)
          .lineHeight(21)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
        Text(this.kind === 'direct' ? $r('app.string.proxy_direct_hint') : $r('app.string.proxy_offline_hint'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12.5)
          .lineHeight(18)
          .fontColor($r('sys.color.font_secondary'))
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (this.kind === 'direct') {
        Button({ type: ButtonType.Capsule, stateEffect: true }) {
          Text($r('app.string.proxy_switch_rule'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13.5)
            .fontWeight(600)
            .fontColor(this.appStyle.palette.brand)
        }
        .height(34)
        .padding({ left: 14, right: 14 })
        .backgroundColor(this.appStyle.palette.brandSoft)
        .enabled(this.available)
        .onClick((): void => { this.onRuleMode(); })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 68 })
    .padding({ left: 16, right: 14, top: 12, bottom: 12 })
    .borderRadius(PROXY_GROUP_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .shadow({ radius: 24, offsetY: 6, color: $r('app.color.dashboard_shadow') })
  }
}
