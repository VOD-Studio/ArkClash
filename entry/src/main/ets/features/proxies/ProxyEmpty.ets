import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { EmptyAction, IllustratedEmpty } from '../../components/IllustratedEmpty';
import { SymbolIcon } from '../../components/SymbolIcon';

export type ProxyEmptyKind = 'noProfile' | 'coreIdle' | 'noMatch' | 'failed' | 'noGroups';

/** 代理页没有分组可列时的占位。 */
@ComponentV2
export struct ProxyEmpty {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param kind: ProxyEmptyKind = 'noGroups';
  @Param motion: boolean = true;
  @Param available: boolean = true;
  @Event onProfiles: () => void = (): void => {};
  @Event onStart: () => void = (): void => {};
  @Event onRetry: () => void = (): void => {};

  private heading(): ResourceStr {
    switch (this.kind) {
      case 'noProfile': return $r('app.string.home_no_profile');
      case 'coreIdle': return $r('app.string.proxy_core_idle');
      case 'noMatch': return $r('app.string.proxy_search_empty');
      case 'failed': return $r('app.string.proxy_read_failed');
      default: return $r('app.string.proxy_groups_empty');
    }
  }

  private hint(): ResourceStr {
    switch (this.kind) {
      case 'noProfile': return $r('app.string.proxy_no_profile_hint');
      case 'coreIdle': return $r('app.string.proxy_core_idle_hint');
      case 'noMatch': return $r('app.string.proxy_search_empty_hint');
      case 'failed': return $r('app.string.proxy_read_failed_hint');
      default: return $r('app.string.proxy_groups_empty_hint');
    }
  }

  @Builder
  private Bar(barWidth: number, barHeight: number, color: ResourceColor) {
    Row().width(barWidth).height(barHeight).borderRadius(barHeight / 2).backgroundColor(color)
  }

  /** 插画最前面的分组卡：图标、两道文字骨架和绿色的延迟胶囊。 */
  @Builder
  private FrontContent() {
    Row({ space: 12 }) {
      Stack() {
        SymbolIcon({ symbol: $r('sys.symbol.paperplane'), iconSize: 18, iconColor: this.appStyle.palette.brand })
      }
      .width(34)
      .height(34)
      .borderRadius(17)
      .backgroundColor(this.appStyle.palette.brandSoft)
      Column({ space: 6 }) {
        this.Bar(86, 8, this.appStyle.palette.track)
        this.Bar(52, 6, this.appStyle.palette.divider)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Row() {
        Circle({ width: 6, height: 6 }).fill($r('app.color.status_connected'))
      }
      .width(40)
      .height(20)
      .borderRadius(10)
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.success_soft'))
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private Actions() {
    if (this.kind === 'coreIdle') {
      EmptyAction({ icon: $r('sys.symbol.power'), label: $r('app.string.proxy_start_core'), primary: true,
        motion: this.motion, available: this.available, onPress: (): void => this.onStart() })
    } else if (this.kind === 'failed') {
      EmptyAction({ icon: $r('sys.symbol.arrow_clockwise'), label: $r('app.string.proxy_retry'), primary: true,
        motion: this.motion, available: this.available, onPress: (): void => this.onRetry() })
    } else {
      EmptyAction({ icon: $r('sys.symbol.doc_text'), label: $r('app.string.proxy_open_profiles'), primary: true,
        motion: this.motion, available: this.available, onPress: (): void => this.onProfiles() })
    }
  }

  build() {
    IllustratedEmpty({
      kind: this.kind === 'noMatch' ? 'noMatch' : this.kind === 'failed' ? 'failed' : 'empty',
      motion: this.motion, heading: this.heading(), hint: this.hint(),
      front: (): void => this.FrontContent(),
      actions: (): void => this.Actions()
    })
  }
}
