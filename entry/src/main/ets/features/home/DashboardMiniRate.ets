import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { AppGlyph } from '../../components/AppGlyph';
import { connection, Connection } from '../../client/Connection';
import { traffic, Traffic } from '../../client/Traffic';
import { dashboardRateValue } from './DashboardFormat';

/** 首屏是否已滚出视野。标题栏内容由 HDS 延后构建，用共享状态让小标签直接订阅，不经过构建参数传递。 */
@ObservedV2
export class HeroPin {
  @Trace pinned: boolean = false;
}

export const heroPin: HeroPin = new HeroPin();

/** 眼罩滚出视野后，标题旁显示实时下载速率；未连接时不出现。 */
@ComponentV2
export struct DashboardMiniRate {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private pin: HeroPin = heroPin;
  @Local private conn: Connection = connection;
  @Local private stats: Traffic = traffic;
  @Param motionEnabled: boolean = false;

  private shown(): boolean {
    return this.pin.pinned && this.conn.connected;
  }

  private label(): string {
    if (this.stats.stale) { return '—'; }
    const value = dashboardRateValue(this.stats.down);
    return `${value.amount} ${value.unit}`;
  }

  build() {
    Row({ space: 5 }) {
      AppGlyph({ name: 'arrowDown', iconSize: 12, iconColor: this.appStyle.palette.brand })
      Text(this.label())
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12.5)
        .fontWeight(600)
        .fontColor(this.appStyle.palette.brand)
        .fontFeature('"tnum" on')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .height(26)
    .constraintSize({ minWidth: 92 })
    .justifyContent(FlexAlign.Center)
    .padding({ left: 8, right: 10 })
    .borderRadius(13)
    .backgroundColor(this.appStyle.palette.brandSoft)
    // 隐藏时退出布局占位，避免未滚动或未连接时白白挤占标题区 92vp 宽度。
    .visibility(this.shown() ? Visibility.Visible : Visibility.None)
    .opacity(this.shown() ? 1 : 0)
    .translate({ y: this.shown() ? 0 : 6 })
    .animation({ duration: this.motionEnabled ? 280 : 0, curve: Curve.Friction })
    .accessibilityLevel(this.shown() ? 'auto' : 'no-hide-descendants')
    .hitTestBehavior(HitTestMode.None)
  }
}
