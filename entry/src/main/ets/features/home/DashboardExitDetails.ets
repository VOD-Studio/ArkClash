import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { pasteboard } from '@kit.BasicServicesKit';
import { exitIpProbe, ExitIpProbe } from '../../client/ExitIp';
import { ExitLookupFailure } from '../../client/ExitLookup';
import { regionDisplayName } from '../../components/NodeRegion';
import { PAGE_GUTTER } from '../../components/Theme';
import { uiResourceText } from '../../components/ResourceText';
import { dashboardSettings, DashboardSettings } from './DashboardSettings';
import { exitIpQualityLabel, exitIpTypeLabel } from './DashboardIpQuality';
import { exitFailureLabel, exitIpv6Label, exitQualityFailureLabel, exitSourceError } from './DashboardProbe';

interface DashboardExitDetailField {
  label: ResourceStr;
  content: ResourceStr;
  loading?: boolean;
  failed?: boolean;
}

@ComponentV2
export struct DashboardExitDetails {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param canRefresh: boolean = false;
  @Param scroller: Scroller = new Scroller();
  @Event onRefresh: () => void = (): void => {};
  @Local probe: ExitIpProbe = exitIpProbe;
  @Local settings: DashboardSettings = dashboardSettings;
  @Local copying: boolean = false;
  private appeared: boolean = false;

  aboutToAppear(): void { this.appeared = true; }
  aboutToDisappear(): void { this.appeared = false; }

  private toast(message: ResourceStr): void {
    if (this.appeared && this.visible) { this.getUIContext().getPromptAction().showToast({ message: message }); }
  }

  private checkedAtLabel(): ResourceStr {
    if (this.probe.failed) { return $r('app.string.dash_probe_checked_at_failed'); }
    return this.probe.stale ? $r('app.string.dash_probe_checked_at_stale') : $r('app.string.dash_probe_checked_at');
  }

  private refreshDescription(): string {
    if (this.probe.failed) { return uiResourceText(this.getUIContext(), exitFailureLabel(this.probe)); }
    if (this.probe.ipv6 === '') { return ''; }
    const label = uiResourceText(this.getUIContext(), $r('app.string.dash_exit_ipv6'));
    const status = this.probe.ipv6 === 'checking' ? $r('app.string.dash_ip_checking') : exitIpv6Label(this.probe);
    return `${label} · ${uiResourceText(this.getUIContext(), status)}`;
  }

  private address(): ResourceStr {
    return this.settings.hideIp ? '*****' : this.probe.result?.ip ?? $r('app.string.exit_ip_loading');
  }

  private country(): string {
    const result = this.probe.result;
    if (result === undefined) { return '—'; }
    return regionDisplayName(result.countryCode, result.country) || '—';
  }

  private async toggleHide(hidden: boolean): Promise<boolean> {
    if (!this.appeared || !this.visible || this.settings.saving || this.settings.hasDraft) { return false; }
    try {
      await this.settings.commit({ hideIp: hidden }, this.settings.revision);
      return true;
    } catch (e) {
      return false;
    }
  }

  private async copyExit(): Promise<void> {
    const result = this.probe.current;
    if (!this.appeared || !this.visible || this.copying || this.settings.hideIp ||
      result === undefined) {
      return;
    }
    this.copying = true;
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, result.ip));
      this.toast($r('app.string.copied'));
    } catch (e) {
      this.toast($r('app.string.dash_copy_failed'));
    } finally {
      this.copying = false;
    }
  }

  @Builder
  DetailField($$: DashboardExitDetailField) {
    Row({ space: 16 }) {
      Text($$.label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .lineHeight(18)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '38%' })
      if ($$.loading) {
        Blank().layoutWeight(1)
        Row() {
          Row()
            .width(88)
            .height(16)
            .borderRadius(5)
            .backgroundColor(this.appStyle.palette.track)
            .opacity(0.55)
        }
        .height(20)
        .alignItems(VerticalAlign.Center)
      } else {
        Text($$.content)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .lineHeight(20)
          .fontFeature('"tnum" on')
          .fontColor($$.failed ? $r('app.color.status_error') : $r('sys.color.font_primary'))
          .textAlign(TextAlign.End)
          .wordBreak(WordBreak.BREAK_ALL)
          .layoutWeight(1)
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  LookupError() {
    Column({ space: 12 }) {
      Text(exitFailureLabel(this.probe))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontWeight(600)
        .fontColor($r('app.color.status_error'))
      ForEach(this.probe.lookupFailures, (item: ExitLookupFailure): void => {
        this.DetailField({ label: item.source, content: exitSourceError(item) })
      }, (item: ExitLookupFailure): string => `${item.source}:${item.reason}:${item.httpCode}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(22)
    .backgroundColor(this.appStyle.palette.tileBackground)
  }

  build() {
    Column() {
      Scroll(this.scroller) {
        Column({ space: 16 }) {
          if (this.probe.failed) {
            this.LookupError()
          }
          Column({ space: 16 }) {
            Column({ space: 6 }) {
              Text(this.probe.stale ? $r('app.string.dash_exit_previous') : $r('app.string.exit_ip'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .lineHeight(18)
                .fontColor($r('sys.color.font_secondary'))
              if (this.probe.result === undefined && this.probe.busy && !this.settings.hideIp) {
                Row() {
                  Row()
                    .width('64%')
                    .height(22)
                    .borderRadius(6)
                    .backgroundColor(this.appStyle.palette.track)
                    .opacity(0.55)
                }
                .width('100%')
                .height(28)
                .alignItems(VerticalAlign.Center)
              } else {
                Text(this.address())
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(22)
                  .lineHeight(28)
                  .fontWeight(600)
                  .fontFeature('"tnum" on')
                  .fontColor(this.probe.stale ? $r('sys.color.font_secondary') : $r('sys.color.font_primary'))
                  .width('100%')
                  .wordBreak(WordBreak.BREAK_ALL)
                  .copyOption(this.settings.hideIp || this.probe.current === undefined ? CopyOptions.None : CopyOptions.LocalDevice)
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            this.DetailField({ label: $r('app.string.region_label'),
              content: this.country(),
              loading: this.probe.result === undefined && this.probe.busy })
            this.DetailField({ label: $r('app.string.dash_ip_organization'),
              content: this.probe.result?.org || '—',
              loading: this.probe.result === undefined && this.probe.busy })
            this.DetailField({ label: $r('app.string.dash_ip_asn'),
              content: this.probe.result?.asn || '—',
              loading: this.probe.result === undefined && this.probe.busy })
            if (this.probe.routed) {
              Row() {
                this.DetailField({ label: $r('app.string.dash_exit_ipv6'), content: exitIpv6Label(this.probe),
                  loading: this.probe.ipv6 === 'checking' })
              }
              .width('100%')
              .height(20)
              .visibility(this.probe.ipv6 === '' ? Visibility.Hidden : Visibility.Visible)
            }
            this.DetailField({ label: $r('app.string.dash_ip_type'),
              content: this.probe.qualityFailed ? exitQualityFailureLabel(this.probe, true) :
                exitIpTypeLabel(this.probe.quality, false),
              loading: this.probe.quality === undefined && (this.probe.busy || this.probe.qualityBusy),
              failed: this.probe.qualityFailed })
            this.DetailField({ label: $r('app.string.dash_ip_quality'),
              content: this.probe.qualityFailed ? exitQualityFailureLabel(this.probe, true) :
                exitIpQualityLabel(this.probe.quality, false),
              loading: this.probe.quality === undefined && (this.probe.busy || this.probe.qualityBusy),
              failed: this.probe.qualityFailed })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .borderRadius(22)
          .backgroundColor(this.appStyle.palette.tileBackground)
          .visibility(this.probe.failed && this.probe.result === undefined ? Visibility.None : Visibility.Visible)
          Column({ space: 16 }) {
            if (this.probe.result !== undefined) {
              this.DetailField({ label: $r('app.string.dash_probe_source'),
                content: this.probe.result.source })
              this.DetailField({ label: $r('app.string.dash_ip_quality_source'),
                content: this.probe.quality?.source || '—' })
              this.DetailField({ label: this.checkedAtLabel(),
                content: new Date(this.probe.result.checkedAt).toLocaleString() })
            }
            Row({ space: 16 }) {
              Text($r('app.string.dash_hide_ip'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(15)
                .lineHeight(20)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.settings.hideIp })
                .enabled(this.visible)
                .onChange((hidden: boolean): void => { this.toggleHide(hidden); })
            }
            .width('100%')
            .constraintSize({ minHeight: 40 })
          }
          .width('100%')
          .padding(16)
          .borderRadius(22)
          .backgroundColor(this.appStyle.palette.tileBackground)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ bottom: 16 })
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.TopStart)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
      Row({ space: 12 }) {
        if (this.probe.current !== undefined && !this.settings.hideIp) {
          Button($r('app.string.dash_copy_ip'), { buttonStyle: ButtonStyleMode.NORMAL })
            .fontFamily(this.appStyle.fontFamily)
            .layoutWeight(1)
            .height(40)
            .enabled(this.visible && !this.copying)
            .onClick((): void => { this.copyExit(); })
        }
        Button(this.probe.busy ? $r('app.string.dash_ip_checking') : $r('app.string.dash_exit_refresh'))
          .id('arkclash_exit_refresh')
          .fontFamily(this.appStyle.fontFamily)
          .layoutWeight(1)
          .height(40)
          .accessibilityText($r('app.string.dash_retry_exit'))
          .accessibilityDescription(this.refreshDescription())
          .enabled(this.visible && this.canRefresh && !this.probe.busy)
          .onClick((): void => { this.onRefresh(); })
      }
      .width('100%')
      .margin({ top: 8 })
    }
    .width('100%')
    .height('100%')
    .padding({ bottom: 24, left: PAGE_GUTTER, right: PAGE_GUTTER })
  }
}
