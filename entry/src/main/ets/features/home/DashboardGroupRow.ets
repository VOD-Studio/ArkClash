import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { LeafBadge } from '../../components/LeafBadge';
import { nameMonogram } from '../../components/NameMonogram';
import { nodeRegionCode } from '../../components/NodeRegion';

// 延迟分档，和设计稿一致：低于 100 为优，低于 200 为一般，其余为慢。
const FAST_DELAY_MS = 100;
const SLOW_DELAY_MS = 200;

/** 首页代理组卡的一行：选中节点的地区四叶、组名、节点名和延迟胶囊。 */
@ComponentV2
export struct DashboardGroupRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param groupName: string = '';
  @Param nodeName: string = '';
  @Param delay: number = 0;
  @Param active: boolean = false;
  @Param interactive: boolean = true;
  @Event onPress: () => void = (): void => {};

  private leafCode(): string {
    const region = nodeRegionCode(this.nodeName);
    return region !== '' ? region : nameMonogram(this.groupName);
  }

  private tested(): boolean {
    return this.nodeName !== '' && this.delay > 0;
  }

  private tint(): ResourceColor {
    if (!this.tested()) { return $r('sys.color.font_tertiary'); }
    if (this.delay < FAST_DELAY_MS) { return $r('app.color.success_foreground'); }
    return this.delay < SLOW_DELAY_MS ? $r('app.color.warning') : $r('app.color.status_error');
  }

  private tintBackground(): ResourceColor {
    if (!this.tested()) { return this.appStyle.palette.tileBackground; }
    if (this.delay < FAST_DELAY_MS) { return $r('app.color.success_soft'); }
    return this.delay < SLOW_DELAY_MS ? $r('app.color.warning_soft') : $r('app.color.error_soft');
  }

  build() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
      Row({ space: 12 }) {
        LeafBadge({ code: this.leafCode(), leafSize: 36, codeSize: 11, active: this.active })
        Column() {
          Text(this.groupName)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(15)
            .lineHeight(20)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.nodeName !== '' ? this.nodeName : '—')
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(16)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Row({ space: 5 }) {
          if (this.tested()) {
            Circle({ width: 6, height: 6 }).fill(this.tint())
          }
          Text(this.tested() ? `${this.delay} ms` : '—')
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(16)
            .fontWeight(600)
            .fontFeature('"tnum" on')
            .fontColor(this.tint())
            .maxLines(1)
        }
        .justifyContent(FlexAlign.Center)
        .constraintSize({ minWidth: 58 })
        .height(26)
        .padding({ left: 9, right: 9 })
        .borderRadius(13)
        .backgroundColor(this.tintBackground())
      }
      .width('100%')
      .height(56)
    }
    .width('100%')
    .padding(0)
    .borderRadius(16)
    // 编辑态不用 enabled(false)：系统会把按钮内容整体调淡。
    .stateEffect(this.interactive)
    .hitTestBehavior(this.interactive ? HitTestMode.Default : HitTestMode.None)
    .accessibilityText(`${this.groupName} ${this.nodeName}`)
    .onClick((): void => { if (this.interactive) { this.onPress(); } })
  }
}
