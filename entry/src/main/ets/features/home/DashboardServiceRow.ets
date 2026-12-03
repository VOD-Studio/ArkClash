import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ServiceResult } from '../../client/ServiceCheck';
import { ServiceAvailability } from '../../client/ServiceRuleTypes';
import { uiResourceText } from '../../components/ResourceText';
import { ServiceSlot, serviceInfo } from './Services';
import { AppGlyph } from '../../components/AppGlyph';

export function serviceAvailabilityLabel(status: ServiceAvailability): ResourceStr {
  switch (status) {
    case 'available': return $r('app.string.dash_unlock_available');
    case 'restricted': return $r('app.string.dash_unlock_restricted');
    case 'unavailable': return $r('app.string.dash_unlock_unavailable');
    case 'disallowed-isp': return $r('app.string.dash_unlock_isp');
    case 'blocked': return $r('app.string.dash_unlock_blocked');
    case 'unsupported-region': return $r('app.string.dash_unlock_region');
    case 'originals-only': return $r('app.string.dash_unlock_originals');
    case 'coming-soon': return $r('app.string.dash_unlock_soon');
    case 'timeout': return $r('app.string.dash_unlock_timeout');
    case 'failed': return $r('app.string.dash_unlock_failed');
    default: return '—';
  }
}

export function serviceConnectivityLabel(result: ServiceResult | undefined, checking: boolean): ResourceStr {
  if (checking) {
    return $r('app.string.services_checking');
  }
  if (result === undefined) {
    return $r('app.string.dash_service_untested');
  }
  if (result.availability === 'available') {
    return result.delay > 0 ? $r('app.string.dash_service_reachable', result.delay) :
      serviceAvailabilityLabel(result.availability);
  }
  if (result.availability !== 'unknown') { return serviceAvailabilityLabel(result.availability); }
  if (result.failure === 'capacity') {
    return $r('app.string.dash_probe_busy');
  }
  if (result.controlStatus > 0 || result.failure === 'controller' || result.failure === 'invalidResponse') {
    return result.failure === 'timeout' ? $r('app.string.dash_probe_timeout') : $r('app.string.dash_probe_failed');
  }
  switch (result.reachability) {
    case 'reachable': return $r('app.string.dash_service_reachable', result.delay);
    case 'restricted': return result.httpCode === 405 ?
      $r('app.string.dash_service_method_unsupported', result.httpCode) :
      $r('app.string.dash_service_restricted', result.httpCode);
    case 'timeout': return $r('app.string.dash_service_timeout');
    case 'unreachable': return $r('app.string.dash_service_unreachable', result.httpCode);
    default: return $r('app.string.dash_service_failed');
  }
}

/** 首页卡片格子里没有延迟时的短状态词；完整说明在抽屉里。 */
export function serviceShortLabel(result: ServiceResult | undefined): ResourceStr {
  if (result === undefined) { return $r('app.string.dash_svc_untested'); }
  switch (result.availability) {
    case 'restricted':
    case 'disallowed-isp': return $r('app.string.dash_svc_restricted');
    case 'blocked': return $r('app.string.dash_svc_blocked');
    case 'unsupported-region': return $r('app.string.dash_svc_region');
    case 'originals-only': return $r('app.string.dash_svc_originals');
    case 'coming-soon': return $r('app.string.dash_svc_soon');
    case 'unavailable': return $r('app.string.dash_svc_unavailable');
    case 'timeout': return $r('app.string.dash_service_timeout');
    case 'available': return $r('app.string.dash_svc_available');
    default: break;
  }
  if (result.failure === 'capacity') { return $r('app.string.dash_svc_busy'); }
  if (result.failure === 'timeout' || result.reachability === 'timeout') { return $r('app.string.dash_service_timeout'); }
  if (result.reachability === 'restricted') { return $r('app.string.dash_svc_restricted'); }
  return result.reachability === 'reachable' ? $r('app.string.dash_svc_available') : $r('app.string.dash_svc_failed');
}

/** 首页卡片显示的延迟毫秒数；没有可用延迟返回 0。「可达」判定与 serviceConnectivityLabel 保持一致。 */
export function serviceLatency(result: ServiceResult | undefined): number {
  if (result === undefined || result.delay <= 0) { return 0; }
  if (result.availability === 'available') { return result.delay; }
  if (result.availability !== 'unknown') { return 0; }
  if (result.failure === 'capacity' || result.failure === 'controller' || result.failure === 'invalidResponse' ||
    result.controlStatus > 0) {
    return 0;
  }
  return result.reachability === 'reachable' ? result.delay : 0;
}

/** 服务确实不可用（区别于受限、未检测）：用错误色显示。 */
export function serviceFailed(result: ServiceResult): boolean {
  switch (result.availability) {
    case 'unavailable':
    case 'blocked':
    case 'failed':
    case 'timeout':
      return true;
    case 'unknown':
      return result.reachability === 'unreachable' || result.reachability === 'timeout' || result.reachability === 'failed';
    default:
      return false;
  }
}

@ComponentV2
export struct DashboardServiceRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param slot: ServiceSlot = { id: '', visible: false, legacy: false, raw: {} };
  @Param result: ServiceResult | undefined = undefined;
  @Param checking: boolean = false;
  @Param managing: boolean = false;
  @Param saving: boolean = false;
  @Param canDisable: boolean = true;
  @Param shownOnDashboard: boolean = false;
  @Param failed: boolean = false;
  @Param canRun: boolean = true;
  // 未连接：不展示结果，点按只提示连接后可检测。
  @Param off: boolean = false;
  @Event onToggle: (visible: boolean) => void = () => {};
  @Event onRun: () => void = () => {};

  private accessibleName(): string {
    try {
      return uiResourceText(this.getUIContext(), serviceInfo(this.slot.id)?.name ?? this.slot.id);
    } catch (error) {
      return this.slot.id;
    }
  }

  private statusLabel(): ResourceStr {
    if (this.off) { return $r('app.string.dash_service_untested'); }
    return this.failed && this.result === undefined && !this.checking ?
      $r('app.string.dash_probe_failed') : serviceConnectivityLabel(this.result, this.checking);
  }

  private statusColor(): ResourceColor {
    if (this.off) { return $r('sys.color.font_tertiary'); }
    if (this.result === undefined) {
      return this.failed ? $r('app.color.status_error') : $r('sys.color.font_tertiary');
    }
    if (this.result.reachability === 'reachable') {
      return $r('app.color.success_foreground');
    }
    return this.result.reachability === 'restricted' || this.result.failure === 'capacity' ?
      $r('app.color.warning') : $r('app.color.status_error');
  }

  @Builder
  Content() {
    Row({ space: 12 }) {
      Stack() {
        if (serviceInfo(this.slot.id) !== undefined) {
          Image(serviceInfo(this.slot.id)?.icon)
            .width(24)
            .height(24)
            .objectFit(ImageFit.Contain)
        } else {
          Text(this.slot.id.slice(0, 1).toUpperCase()).fontFamily(this.appStyle.fontFamily).fontSize(18)
        }
      }
      .width(40)
      .height(40)
      .borderRadius(12)
      .backgroundColor($r('app.color.service_icon_background'))
      Column({ space: 2 }) {
        Text(serviceInfo(this.slot.id)?.name ?? this.slot.id)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .lineHeight(22)
          .fontWeight(500)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (this.managing) {
          Text(this.shownOnDashboard ? $r('app.string.dash_service_shown') : '')
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(11)
            .lineHeight(16)
            .height(16)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
        } else if (!this.off && this.result !== undefined && this.result.region !== '') {
          Text(this.result.region)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(16)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
      if (this.managing) {
        Toggle({ type: ToggleType.Switch, isOn: this.slot.visible })
          .enabled(!this.saving && (!this.slot.visible || this.canDisable))
          .accessibilityText(this.accessibleName())
          .onChange((visible: boolean): void => { this.onToggle(visible); })
        AppGlyph({ name: 'sort', iconSize: 18, iconColor: $r('sys.color.font_tertiary') })
      } else {
        Stack({ alignContent: Alignment.End }) {
          if (this.checking) {
            LoadingProgress().width(20).height(20).color(this.appStyle.palette.brand)
          } else {
            Text(this.statusLabel())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .lineHeight(16)
              .fontWeight(500)
              .fontFeature('"tnum" on')
              .fontColor(this.statusColor())
              .textAlign(TextAlign.End)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        }
        .width(108)
        .height(32)
      }
    }
    .width('100%')
    .padding({ left: 12, right: 16, top: 12, bottom: 12 })
    .constraintSize({ minHeight: 64 })
  }

  build() {
    if (this.managing) {
      this.Content()
    } else {
      Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
        this.Content()
      }
      .width('100%')
      .padding(0)
      .borderRadius(16)
      .stateStyles({ disabled: { .opacity(1) } })
      .enabled(this.canRun && serviceInfo(this.slot.id) !== undefined)
      .accessibilityText(this.accessibleName())
      .accessibilityDescription(uiResourceText(this.getUIContext(), this.statusLabel()))
      .onClick((): void => { this.onRun(); })
    }
  }
}
