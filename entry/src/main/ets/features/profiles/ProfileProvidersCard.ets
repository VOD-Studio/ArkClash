import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { formatProviderSchedule, formatUpdatedAgo } from '../../components/Format';
import { ExpandChevron } from '../../components/InlineExpand';
import { uiResourceText } from '../../components/ResourceText';
import { SymbolIcon } from '../../components/SymbolIcon';
import { RuntimeProviderItem, runtimeProviderKey } from '../../client/RuntimeProviders';
import { DETAIL_CARD_RADIUS } from './ProfileDetailParts';

const COLLAPSED_PROVIDER_LIMIT = 5;

function providerErrorLabel(code: string): ResourceStr {
  switch (code) {
    case 'provider_unavailable': return $r('app.string.provider_err_unavailable');
    case 'provider_stale_config': return $r('app.string.provider_err_stale_config');
    case 'provider_not_found': return $r('app.string.provider_err_not_found');
    case 'provider_not_updatable': return $r('app.string.provider_err_not_updatable');
    case 'provider_not_replaceable': return $r('app.string.provider_err_not_replaceable');
    case 'provider_busy': return $r('app.string.provider_err_busy');
    case 'provider_invalid_content': return $r('app.string.provider_err_invalid_content');
    case 'provider_timeout': return $r('app.string.provider_err_timeout');
    case 'provider_io': return $r('app.string.provider_err_io');
    default: return $r('app.string.provider_err_update_failed');
  }
}

/** 配置详情底部的外部资源区块：按实际内容标明「规则集合 / 代理集合 / 外部资源」，与上方卡片统一字号尺度。 */
@ComponentV2
export struct ProfileProvidersCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param staticRuleProviders: number = 0;
  @Param staticProxyProviders: number = 0;
  @Param isRunningProfile: boolean = false;
  @Param connected: boolean = false;
  @Param providers: RuntimeProviderItem[] = [];
  @Param batchUpdating: boolean = false;
  @Param updatingKeys: string[] = [];
  @Param now: number = 0;
  @Param reduceMotion: boolean = false;
  @Event onRefreshOne: (item: RuntimeProviderItem) => void = (_item: RuntimeProviderItem): void => {};
  @Event onRefreshAll: () => void = (): void => {};
  @Local private expanded: boolean = false;

  private liveCount(kind: 'proxy' | 'rule'): number {
    let total = 0;
    for (const item of this.providers) {
      if (item.kind === kind) {
        total++;
      }
    }
    return total;
  }

  private hasMixedKinds(): boolean {
    return this.liveCount('proxy') > 0 && this.liveCount('rule') > 0;
  }

  private sectionTitle(): string {
    const context = this.getUIContext();
    const ruleCount = this.isRunningProfile && this.providers.length > 0 ?
      this.liveCount('rule') : this.staticRuleProviders;
    const proxyCount = this.isRunningProfile && this.providers.length > 0 ?
      this.liveCount('proxy') : this.staticProxyProviders;
    let base: Resource = $r('app.string.profile_detail_rules_section');
    if (ruleCount > 0 && proxyCount === 0) {
      base = $r('app.string.provider_rule_title');
    } else if (proxyCount > 0 && ruleCount === 0) {
      base = $r('app.string.provider_proxy_title');
    }
    const total = ruleCount + proxyCount;
    return total > 0 ?
      `${uiResourceText(context, base)} · ${uiResourceText(context, $r('app.string.dns_override_count', total))}` :
      uiResourceText(context, base);
  }

  private hasUpdatable(): boolean {
    for (const item of this.providers) {
      if (item.updatable) {
        return true;
      }
    }
    return false;
  }

  private isBusy(item: RuntimeProviderItem): boolean {
    return item.phase === 'updating' || this.updatingKeys.includes(runtimeProviderKey(item.kind, item.name));
  }

  private anyBusy(): boolean {
    if (this.batchUpdating || this.updatingKeys.length > 0) {
      return true;
    }
    for (const item of this.providers) {
      if (item.phase === 'updating') {
        return true;
      }
    }
    return false;
  }

  private visibleProviders(): RuntimeProviderItem[] {
    if (this.expanded || this.providers.length <= COLLAPSED_PROVIDER_LIMIT) {
      return this.providers;
    }
    return this.providers.slice(0, COLLAPSED_PROVIDER_LIMIT);
  }

  private badgeText(item: RuntimeProviderItem): string {
    const context = this.getUIContext();
    let vehicleRes: Resource = $r('app.string.provider_vehicle_inline');
    if (item.vehicleType === 'http') {
      vehicleRes = $r('app.string.provider_vehicle_http');
    } else if (item.vehicleType === 'file') {
      vehicleRes = $r('app.string.provider_vehicle_file');
    }
    const vehicleText = uiResourceText(context, vehicleRes);
    if (!this.hasMixedKinds()) {
      return vehicleText;
    }
    const kindText = uiResourceText(context,
      item.kind === 'proxy' ? $r('app.string.profile_detail_kind_proxy') : $r('app.string.profile_detail_kind_rule'));
    return `${kindText} · ${vehicleText}`;
  }

  private providerMetaText(item: RuntimeProviderItem): string {
    const context = this.getUIContext();
    const parts: string[] = [
      uiResourceText(context, item.kind === 'proxy' ?
        $r('app.string.provider_proxy_count', item.count) :
        $r('app.string.provider_rule_count', item.count)),
      uiResourceText(context, item.updatedAt > 0 ?
        formatUpdatedAgo(item.updatedAt, this.now) :
        $r('app.string.provider_never_updated'))
    ];
    const schedule = formatProviderSchedule(item.intervalSeconds, item.vehicleType);
    if (schedule !== '') {
      parts.push(uiResourceText(context, schedule));
    }
    return parts.join(' · ');
  }

  @Builder
  Separator() {
    Row()
      .height(0.5)
      .width('100%')
      .backgroundColor(this.appStyle.palette.divider)
      .margin({ left: 16, right: 16 })
  }

  @Builder
  ProviderRow(item: RuntimeProviderItem) {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Row({ space: 8 }) {
          Text(item.name)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(15)
            .lineHeight(20)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.badgeText(item))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            .backgroundColor(this.appStyle.palette.surfaceBlock)
            .borderRadius(8)
            .maxLines(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(this.providerMetaText(item))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .lineHeight(18)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        if (item.error !== '') {
          Text(providerErrorLabel(item.error))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(17)
            .fontColor($r('app.color.status_error'))
            .width('100%')
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (item.updatable || this.isBusy(item)) {
        Stack({ alignContent: Alignment.Center }) {
          if (this.isBusy(item)) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(this.appStyle.palette.brand)
              .accessibilityText($r('app.string.provider_updating'))
          } else {
            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
              SymbolIcon({
                symbol: $r('sys.symbol.arrow_clockwise'),
                iconSize: 16,
                iconColor: this.connected ? $r('sys.color.font_secondary') : $r('sys.color.font_tertiary')
              })
            }
            .width(36)
            .height(36)
            .backgroundColor(Color.Transparent)
            .accessibilityText($r('app.string.action_update'))
            .onClick((): void => { this.onRefreshOne(item); })
          }
        }
        .width(36)
        .height(36)
        .flexShrink(0)
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 58 })
    .padding({ left: 16, right: 12, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 12 }) {
        Text(this.sectionTitle())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .lineHeight(18)
          .fontWeight(600)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (this.isRunningProfile && this.hasUpdatable()) {
          Stack({ alignContent: Alignment.Center }) {
            if (this.anyBusy()) {
              LoadingProgress()
                .width(17)
                .height(17)
                .color(this.connected ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
                .accessibilityText($r('app.string.provider_updating'))
            } else {
              Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
                SymbolIcon({
                  symbol: $r('sys.symbol.arrow_clockwise'),
                  iconSize: 17,
                  iconColor: this.connected ? $r('sys.color.font_secondary') : $r('sys.color.font_tertiary')
                })
              }
              .width(32)
              .height(32)
              .backgroundColor(Color.Transparent)
              .accessibilityText($r('app.string.action_update_all'))
              .onClick((): void => { this.onRefreshAll(); })
            }
          }
          .width(32)
          .height(32)
          .flexShrink(0)
        }
      }
      .width('100%')
      .padding({ left: 4, right: 4, top: 4 })
      .alignItems(VerticalAlign.Center)

      Column() {
        if (this.isRunningProfile && this.providers.length > 0) {
          if (!this.connected && this.hasUpdatable()) {
            Text($r('app.string.profile_detail_providers_connect_hint'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .lineHeight(18)
              .fontColor($r('sys.color.font_secondary'))
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            this.Separator()
          }

          ForEach(this.visibleProviders(), (item: RuntimeProviderItem, index: number) => {
            if (index > 0) {
              this.Separator()
            }
            this.ProviderRow(item)
          }, (item: RuntimeProviderItem): string =>
            `${runtimeProviderKey(item.kind, item.name)}:${item.count}:${item.updatedAt}:${item.intervalSeconds}:${item.phase}:${item.error}`)

          if (this.providers.length > COLLAPSED_PROVIDER_LIMIT) {
            this.Separator()
            Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
              Row({ space: 6 }) {
                Text(this.expanded ?
                  $r('app.string.profile_detail_providers_collapse') :
                  $r('app.string.profile_detail_providers_expand', this.providers.length))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.appStyle.palette.brand)
                ExpandChevron({
                  expanded: this.expanded,
                  reduceMotion: this.reduceMotion,
                  iconSize: 12,
                  iconColor: this.appStyle.palette.brand
                })
              }
              .width('100%')
              .height(44)
              .justifyContent(FlexAlign.Center)
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .padding(0)
            .borderRadius(0)
            .backgroundColor(Color.Transparent)
            .onClick((): void => { this.expanded = !this.expanded; })
          }
        } else {
          Text($r('app.string.profile_detail_providers_inactive_hint'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .lineHeight(18)
            .fontColor($r('sys.color.font_secondary'))
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        }
      }
      .width('100%')
      .borderRadius(DETAIL_CARD_RADIUS)
      .backgroundColor(this.appStyle.palette.cardBackground)
      .clip(true)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
