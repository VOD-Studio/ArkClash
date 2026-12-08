import { AppearanceState, appAppearance } from '../../components/AppearanceState';

/** 配置卡的用量圆环：已用占总量的比例，起点在正上方，环宽 5。 */
@ComponentV2
export struct DashboardUsageRing {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param share: number = 0;
  @Param ringSize: number = 40;

  build() {
    Progress({ value: Math.round(this.share * 100), total: 100, type: ProgressType.Ring })
      .width(this.ringSize)
      .height(this.ringSize)
      .color(this.appStyle.palette.brand)
      .backgroundColor(this.appStyle.palette.track)
      .style({ strokeWidth: 5 })
      .accessibilityLevel('no')
  }
}
