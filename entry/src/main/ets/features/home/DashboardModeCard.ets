import { common } from '@kit.AbilityKit';
import {
  CapsuleSegmentButtonV2, ColorMetrics, LengthMetrics, SegmentButtonV2ItemOptions, SegmentButtonV2Items, TextModifier
} from '@kit.ArkUI';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { connection, Connection } from '../../client/Connection';
import { OutboundMode } from '../../client/Controller';
import { DASHBOARD_MODE_CARD } from '../../components/Theme';

const MODES: OutboundMode[] = ['rule', 'global', 'direct'];
// 卡片圆角 28 减内边距 5，里面的轨道和选中项都按 23 画，选中项的圆角才和卡片对得上。
const INNER_RADIUS = 23;
// 分段的高度。文字不随系统字号放大（组件默认 itemMaxFontScale 为 1），固定高度不会裁字。
const SEGMENT_HEIGHT = 46;

/**
 * 出站模式卡：规则 / 全局 / 直连，放在首屏下面卡片列表的第一张，不再钉在首屏的渐变背景上（设计稿「首页」）。
 * 沿用原生分段组件，只是轨道透明、选中项用淡主题色底，整张卡一行高。
 */
@ComponentV2
export struct DashboardModeCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private items: SegmentButtonV2Items = new SegmentButtonV2Items([]);
  // 上次生成分段项用的字体和文案；没变就不重建，免得切回首页那一帧整组分段跟着重建。
  private itemsKey: string = '';
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Param motionEnabled: boolean = false;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.buildItems();
  }

  // 分段组件同时给图标和文字时固定上下排；设计稿是同一行，所以把系统图标的字符拼在文字前面。
  // 拼出的字符串不随资源自动更新，页面重新可见时按当前语言重取。
  @Monitor('visible', 'appStyle.fontFamily')
  buildItems(): void {
    if (!this.visible && this.itemsKey !== '') { return; }
    const texts: string[] = [
      this.text($r('sys.symbol.list_bullet'), $r('app.string.mode_rule')),
      this.text($r('sys.symbol.worldclock'), $r('app.string.mode_global')),
      this.text($r('sys.symbol.arrow_right'), $r('app.string.mode_direct'))
    ];
    const key = `${this.appStyle.fontFamily}\n${texts.join('\n')}`;
    if (key === this.itemsKey) { return; }
    this.itemsKey = key;
    this.items = new SegmentButtonV2Items([
      this.item(texts[0], $r('app.string.mode_rule')),
      this.item(texts[1], $r('app.string.mode_global')),
      this.item(texts[2], $r('app.string.mode_direct'))
    ]);
  }

  private text(symbol: Resource, label: Resource): string {
    const manager = this.context.resourceManager;
    return `${String.fromCodePoint(manager.getSymbol(symbol.id))} ${manager.getStringSync(label.id)}`;
  }

  private item(text: string, label: Resource): SegmentButtonV2ItemOptions {
    return {
      text: text,
      accessibilityText: label,
      textModifier: new TextModifier().fontFamily(this.appStyle.fontFamily)
    };
  }

  private async choose(index: number): Promise<void> {
    const mode = MODES[index];
    if (!this.visible || !this.interactive || mode === undefined || mode === this.conn.mode ||
      this.conn.modePending || this.conn.busy) {
      return;
    }
    try {
      await this.conn.changeMode(mode);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.dash_mode_failed') });
    }
  }

  build() {
    Column() {
      // 原生分段在 onAreaChange 里记下每一项的 globalPosition。页面滚动、切页签时这个值每帧都变，
      // 组件每帧重建，并改写选中底板的位置和尺寸，测量请求一路传到整个首页，整页文字每帧重排一遍
      // （真机上 UI 线程每帧多出约 5ms）。外面套一层定宽定高的容器当测量边界，重排只限在分段内部。
      Column() {
        CapsuleSegmentButtonV2({
          items: this.items,
          selectedIndex: Math.max(0, MODES.indexOf(this.conn.mode as OutboundMode)),
          $selectedIndex: (index: number): void => { this.choose(index); },
          enableStateAnimation: this.motionEnabled,
          buttonMinHeight: LengthMetrics.vp(SEGMENT_HEIGHT),
          buttonPadding: LengthMetrics.vp(0),
          buttonBorderRadius: LengthMetrics.vp(INNER_RADIUS),
          itemBorderRadius: LengthMetrics.vp(INNER_RADIUS),
          itemMinHeight: LengthMetrics.vp(SEGMENT_HEIGHT),
          itemFontSize: LengthMetrics.fp(14.5),
          itemSelectedFontSize: LengthMetrics.fp(14.5),
          itemFontWeight: FontWeight.Medium,
          itemSelectedFontWeight: FontWeight.Medium,
          itemFontColor: ColorMetrics.resourceColor($r('sys.color.font_secondary')),
          itemSelectedBackgroundColor: ColorMetrics.numeric(this.appStyle.palette.brandSoft),
          itemSelectedFontColor: ColorMetrics.numeric(this.appStyle.palette.brand),
          itemSelectedSymbolFontColor: ColorMetrics.numeric(this.appStyle.palette.brand),
          // 轨道透明：整张卡就是底，选中项是淡主题色滑块。
          buttonBackgroundColor: ColorMetrics.rgba(255, 255, 255, 0.01)
        })
          .width('100%')
          .enabled(!this.conn.modePending && !this.conn.busy)
          .hitTestBehavior(this.interactive ? HitTestMode.Default : HitTestMode.None)
          .accessibilityDescription(this.conn.modeError)
      }
      .width('100%')
      .height(SEGMENT_HEIGHT)
    }
    .attributeModifier(DASHBOARD_MODE_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
  }
}
