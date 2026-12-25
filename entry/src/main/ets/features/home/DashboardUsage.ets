import { common } from '@kit.AbilityKit';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { connection, Connection } from '../../client/Connection';
import { cloneGeneralSettings, GeneralSettingsState, generalSettingsState } from '../../client/GeneralSettings';
import { TrafficUsage, trafficUsage, USAGE_DAYS } from '../../client/TrafficUsage';
import { uiResourceText } from '../../components/ResourceText';
import { DASHBOARD_CARD } from '../../components/Theme';
import { trafficStatisticsEnabled } from '../../shared/GeneralSettings';
import { DashboardCardHeader } from './DashboardCardHeader';
import { dashboardTraffic } from './DashboardFormat';

const BAR_AREA_WIDTH = 150;
const BAR_AREA_HEIGHT = 46;
// 用量很少或为零的日子也留一截，7 天的位置看得出来。
const BAR_MIN_HEIGHT = 4;
const DAY_INDICES: number[] = [0, 1, 2, 3, 4, 5, 6];

/** 流量使用卡：今日经内核的上下行合计，右侧是最近 7 天的柱状图；关闭流量统计时原位展示关闭态与开启按钮。 */
@ComponentV2
export struct DashboardUsage {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Local private conn: Connection = connection;
  @Local private general: GeneralSettingsState = generalSettingsState;
  @Local private usage: TrafficUsage = trafficUsage;
  @Local private savingToggle: boolean = false;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    if (!this.general.loaded) {
      this.general.load(this.context).catch((): void => {});
    }
    this.sync();
  }

  aboutToDisappear(): void {
    this.usage.stop();
  }

  private get recording(): boolean {
    return trafficStatisticsEnabled(this.general.saved);
  }

  @Monitor('visible', 'conn.coreReady', 'conn.hostState', 'conn.bootId', 'general.saved')
  sync(): void {
    if (!this.visible || !this.recording) {
      this.usage.stop();
      return;
    }
    this.usage.observe(this.context.filesDir, true,
      this.conn.coreReady && this.conn.hostState === 'running', this.conn.bootId, 'dashboard', true);
  }

  private async turnOnUsage(): Promise<void> {
    if (!this.interactive || this.savingToggle) {
      return;
    }
    this.savingToggle = true;
    try {
      if (!this.general.loaded) {
        await this.general.load(this.context);
      }
      const draft = cloneGeneralSettings(this.general.saved);
      draft.trafficStatistics = true;
      await this.general.save(this.context, draft);
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.traffic_stats_started') });
    } catch (_error) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.network_save_failed') });
    } finally {
      this.savingToggle = false;
    }
  }

  private today(): string {
    return this.usage.days.length === 0 ? '—' : dashboardTraffic(this.usage.days[this.usage.days.length - 1]);
  }

  @Computed
  get peak(): number {
    let max = 1;
    for (const value of this.usage.days) {
      if (value > max) {
        max = value;
      }
    }
    return max;
  }

  private barHeight(day: number): number {
    const days = this.usage.days;
    return Math.max(BAR_MIN_HEIGHT, BAR_AREA_HEIGHT * (day < days.length ? days[day] : 0) / this.peak);
  }

  private spoken(): string {
    const context = this.getUIContext();
    if (!this.recording) {
      return `${uiResourceText(context, $r('app.string.card_traffic_usage'))} ` +
        `${uiResourceText(context, $r('app.string.tools_state_off'))}`;
    }
    return `${uiResourceText(context, $r('app.string.card_traffic_usage'))} ` +
      `${uiResourceText(context, $r('app.string.dash_usage_today'))} ${this.today()}`;
  }

  build() {
    Column({ space: 12 }) {
      DashboardCardHeader({ title: $r('app.string.card_traffic_usage'), glyph: 'usage' })
      if (this.recording) {
        Row({ space: 16 }) {
          Column({ space: 2 }) {
            Text(this.today())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(17.5)
              .minFontSize(12)
              .maxFontSize(17.5)
              .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
              .lineHeight(23)
              .height(23)
              .width('100%')
              .fontWeight(600)
              .fontColor($r('sys.color.font_primary'))
              .fontFeature('"tnum" on')
              .maxLines(1)
            Text($r('app.string.dash_usage_today'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .lineHeight(17)
              .height(17)
              .fontColor($r('sys.color.font_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Row({ space: 6 }) {
            ForEach(DAY_INDICES, (day: number): void => {
              Column()
                .layoutWeight(1)
                .height(this.barHeight(day))
                .borderRadius(4)
                .backgroundColor(this.appStyle.palette.brand)
                .opacity(day === USAGE_DAYS - 1 ? 1 : 0.2)
            }, (day: number): string => `${day}`)
          }
          .width(BAR_AREA_WIDTH)
          .height(BAR_AREA_HEIGHT)
          .alignItems(VerticalAlign.Bottom)
        }
        .width('100%')
        .height(BAR_AREA_HEIGHT)
        .alignItems(VerticalAlign.Bottom)
      } else {
        Row({ space: 16 }) {
          Column({ space: 2 }) {
            Text($r('app.string.tools_state_off'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(17.5)
              .lineHeight(23)
              .height(23)
              .width('100%')
              .fontWeight(600)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
            Text($r('app.string.dash_usage_not_recording'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .lineHeight(17)
              .height(17)
              .fontColor($r('sys.color.font_tertiary'))
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Button({ type: ButtonType.Capsule, stateEffect: this.interactive && !this.savingToggle }) {
            if (this.savingToggle) {
              LoadingProgress().width(16).height(16).color(this.appStyle.palette.brand)
            } else {
              Text($r('app.string.traffic_stats_turn_on'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.appStyle.palette.brand)
            }
          }
          .height(34)
          .constraintSize({ minWidth: 64 })
          .padding({ left: 14, right: 14 })
          .backgroundColor(this.appStyle.palette.brandSoft)
          .hitTestBehavior(this.interactive && !this.savingToggle ? HitTestMode.Default : HitTestMode.None)
          .onClick((): void => { this.turnOnUsage(); })
        }
        .width('100%')
        .height(BAR_AREA_HEIGHT)
        .alignItems(VerticalAlign.Center)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .accessibilityGroup(true)
    .accessibilityText(this.spoken())
  }
}
