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

/** 配置详情内的规则与外部集合卡片：展示规则计数、运行中集合与自动刷新周期，支持单项与一键刷新。 */
@ComponentV2
export struct ProfileProvidersCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param rulesCount: number = -1;
  @Param staticRuleProviders: number = 0;
  @Param staticProxyProviders: number = 0;
  @Param isRunningProfile: boolean = false;
  @Param connected: boolean = false;
  @Param providers: RuntimeProviderItem[] = [];
  @Param providersLoading: boolean = false;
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

  private summaryText(): string {
    const context = this.getUIContext();
    const parts: string[] = [];
    if (this.rulesCount >= 0) {
      parts.push(uiResourceText(context, $r('app.string.provider_rule_count', this.rulesCount)));
    }
    const ruleProviderCount = this.isRunningProfile && !this.providersLoading ?
      this.liveCount('rule') : this.staticRuleProviders;
    const proxyProviderCount = this.isRunningProfile && !this.providersLoading ?
      this.liveCount('proxy') : this.staticProxyProviders;
    if (ruleProviderCount > 0) {
      parts.push(uiResourceText(context, $r('app.string.profile_detail_rule_sets_count', ruleProviderCount)));
    }
    if (proxyProviderCount > 0) {
      parts.push(uiResourceText(context, $r('app.string.profile_detail_proxy_sets_count', proxyProviderCount)));
    }
    return parts.length > 0 ? parts.join(' · ') : '—';
  }

  private badgeText(item: RuntimeProviderItem): string {
    const context = this.getUIContext();
    const kindText = uiResourceText(context,
      item.kind === 'proxy' ? $r('app.string.profile_detail_kind_proxy') : $r('app.string.profile_detail_kind_rule'));
    let vehicleRes: Resource = $r('app.string.provider_vehicle_inline');
    if (item.vehicleType === 'http') {
      vehicleRes = $r('app.string.provider_vehicle_http');
    } else if (item.vehicleType === 'file') {
      vehicleRes = $r('app.string.provider_vehicle_file');
    }
    return `${kindText} · ${uiResourceText(context, vehicleRes)}`;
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
            .fontSize(14.5)
            .lineHeight(20)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.badgeText(item))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .backgroundColor(this.appStyle.palette.surfaceBlock)
            .borderRadius(8)
            .maxLines(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(this.providerMetaText(item))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12.5)
          .lineHeight(17)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        if (item.error !== '') {
          Text(providerErrorLabel(item.error))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(16)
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
                iconColor: this.connected ? this.appStyle.palette.brand : $r('sys.color.font_tertiary')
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
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 12, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text($r('app.string.profile_detail_rules_section'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .lineHeight(22)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
          Text(this.summaryText())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(17)
            .fontFeature('"tnum" on')
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.isRunningProfile && this.hasUpdatable()) {
          Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL, stateEffect: true }) {
            Row({ space: 5 }) {
              Stack() {
                if (this.anyBusy()) {
                  LoadingProgress()
                    .width(14)
                    .height(14)
                    .color(this.connected ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
                } else {
                  SymbolIcon({
                    symbol: $r('sys.symbol.arrow_2_circlepath'),
                    iconSize: 14,
                    iconColor: this.connected ? this.appStyle.palette.brand : $r('sys.color.font_secondary')
                  })
                }
              }
              .width(15)
              .height(15)
              Text($r('app.string.action_update_all'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor(this.connected ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
                .maxLines(1)
            }
            .alignItems(VerticalAlign.Center)
          }
          .height(32)
          .padding({ left: 12, right: 12 })
          .backgroundColor(this.connected ? this.appStyle.palette.brandSoft : this.appStyle.palette.surfaceBlock)
          .enabled(!this.anyBusy())
          .onClick((): void => { this.onRefreshAll(); })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .alignItems(VerticalAlign.Center)

      if (this.isRunningProfile && this.providers.length > 0) {
        if (!this.connected && this.hasUpdatable()) {
          this.Separator()
          Text($r('app.string.profile_detail_providers_connect_hint'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(18)
            .fontColor($r('sys.color.font_secondary'))
            .width('100%')
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
        }

        ForEach(this.visibleProviders(), (item: RuntimeProviderItem) => {
          this.Separator()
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
                .fontSize(13.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.appStyle.palette.brand)
              ExpandChevron({
                expanded: this.expanded,
                reduceMotion: this.reduceMotion,
                iconSize: 13,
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
      } else if (!this.isRunningProfile && (this.staticRuleProviders > 0 || this.staticProxyProviders > 0)) {
        this.Separator()
        Text($r('app.string.profile_detail_providers_inactive_hint'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .lineHeight(19)
          .fontColor($r('sys.color.font_secondary'))
          .width('100%')
          .padding({ left: 16, right: 16, top: 12, bottom: 14 })
      }
    }
    .width('100%')
    .borderRadius(DETAIL_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .clip(true)
  }
}
