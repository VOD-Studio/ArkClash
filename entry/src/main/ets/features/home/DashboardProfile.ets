import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { dashboardCount, dashboardTraffic } from './DashboardFormat';
import { formatUpdatedAgo } from '../../components/Format';
import { DASHBOARD_CARD } from '../../components/Theme';
import { DashboardUsageRing } from './DashboardUsageRing';
import { AppGlyph } from '../../components/AppGlyph';
import { DashboardFigure } from './DashboardFigure';
import { DashboardHeaderAction } from './DashboardHeaderAction';

const DASHBOARD_DAY_MS = 24 * 60 * 60 * 1000;

@ComponentV2
export struct DashboardProfile {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Param profileReady: boolean = false;
  @Param canSwitchProfile: boolean = false;
  @Param profileName: string = '';
  @Param profileUpdatedAt: number = 0;
  @Param profileUpdating: boolean = false;
  @Param profileUpdatable: boolean = true;
  @Param profileSource: string = '';
  @Param usedBytes: number = 0;
  @Param totalBytes: number = 0;
  @Param expireAt: number = 0;
  @Param groupCount: number = -1;
  @Param proxyCount: number = -1;
  @Param ruleCount: number = -1;
  @Event onAdd: () => void = () => {};
  @Event onOpen: () => void = () => {};
  @Event onSwitch: () => void = () => {};
  @Event onUpdate: () => void = () => {};
  @Local clock: number = Date.now();
  private timer: number = -1;

  aboutToAppear(): void {
    this.sync();
  }

  aboutToDisappear(): void {
    this.stopTimer();
  }

  @Monitor('visible')
  sync(): void {
    if (this.visible && this.timer === -1) {
      this.clock = Date.now();
      this.timer = setInterval((): void => { this.clock = Date.now(); }, 60000);
    } else if (!this.visible) {
      this.stopTimer();
    }
  }

  private stopTimer(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private usedRatio(): number {
    return this.totalBytes > 0 ? Math.max(0, Math.min(1, this.usedBytes / this.totalBytes)) : 0;
  }

  private daysLeft(): number {
    return Math.max(0, Math.floor((this.expireAt * 1000 - this.clock) / DASHBOARD_DAY_MS));
  }

  private source(): ResourceStr {
    if (this.profileSource === 'custom') {
      return $r('app.string.dash_profile_custom_type');
    }
    return this.profileUpdatable ? $r('app.string.dash_profile_remote') : $r('app.string.profile_source_local');
  }

  @Builder
  Usage() {
    Row({ space: 10 }) {
      DashboardUsageRing({ share: this.usedRatio(), ringSize: 40 })
      Column() {
        Text(dashboardTraffic(Math.max(0, this.usedBytes)))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .lineHeight(18)
          .fontWeight(600)
          .fontFeature('"tnum" on')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.dash_quota_total', dashboardTraffic(this.totalBytes)))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(11.5)
          .lineHeight(15)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.expireAt > 0) {
          Text($r('app.string.days_left', this.daysLeft()))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(11.5)
            .lineHeight(15)
            .fontColor(this.daysLeft() <= 7 ? $r('app.color.warning') : $r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
  }

  build() {
    Column() {
      Row({ space: 6 }) {
        AppGlyph({ name: 'profiles', iconSize: 16, iconColor: $r('sys.color.font_secondary') })
        Text($r('app.string.card_profile'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .lineHeight(18)
          .fontWeight(600)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .layoutWeight(1)
        if (this.profileReady && this.profileUpdatable) {
          DashboardHeaderAction({ glyph: 'sync', actionLabel: $r('app.string.action_update'), xShift: 8,
            busy: this.profileUpdating, active: this.interactive, onPress: (): void => { this.onUpdate(); } })
            .margin({ top: -4, bottom: -4 })
        }
      }
      .width('100%')
      .constraintSize({ minHeight: 18 })
      Row() {
        Text(this.profileReady ? this.profileName : $r('app.string.action_add_subscription'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(17)
          .lineHeight(22)
          .fontWeight(600)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.profileReady && this.canSwitchProfile) {
          Button({ type: ButtonType.Circle }) {
            AppGlyph({ name: 'swap', iconSize: 18, iconColor: $r('sys.color.font_secondary') })
          }
          .width(28)
          .height(22)
          .padding(0)
          .backgroundColor(Color.Transparent)
          .enabled(this.interactive)
          .accessibilityText($r('app.string.dash_profile_switch'))
          .hitTestBehavior(HitTestMode.Block)
          .onClick((): void => { this.onSwitch(); })
        }
      }
      .width('100%')
      .margin({ top: 14 })
      if (this.profileReady) {
        Text() {
          if (this.profileUpdatedAt > 0) {
            Span($r('app.string.dash_profile_updated_prefix'))
              .fontFamily(this.appStyle.fontFamily)
            Span(formatUpdatedAgo(this.profileUpdatedAt, this.clock))
              .fontFamily(this.appStyle.fontFamily)
          } else {
            Span('—')
              .fontFamily(this.appStyle.fontFamily)
          }
        }
          .accessibilityDescription(this.profileUpdatedAt > 0 ? new Date(this.profileUpdatedAt).toLocaleString() : '—')
          .fontSize(12)
          .lineHeight(16)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
        Column() {
          if (this.totalBytes > 0) {
            this.Usage()
          } else {
            Text(this.expireAt > 0 ? $r('app.string.days_left', this.daysLeft()) : this.source())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .lineHeight(16)
              .fontColor(this.expireAt > 0 && this.daysLeft() <= 7 ? $r('app.color.warning') :
                $r('sys.color.font_secondary'))
              .maxLines(1)
              .margin({ bottom: 8 })
            Row({ space: 8 }) {
              DashboardFigure({ figureText: dashboardCount(this.groupCount),
                label: $r('app.string.card_group') })
              DashboardFigure({ figureText: dashboardCount(this.proxyCount),
                label: $r('app.string.tab_proxies') })
              DashboardFigure({ figureText: dashboardCount(this.ruleCount),
                label: $r('app.string.dash_rules') })
            }
            .width('100%')
            .justifyContent(FlexAlign.SpaceBetween)
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 12 })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .onClick((): void => {
      if (this.interactive) {
        if (this.profileReady) { this.onOpen(); } else { this.onAdd(); }
      }
    })
  }
}
