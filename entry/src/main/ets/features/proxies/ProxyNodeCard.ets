import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { uiResourceText } from '../../components/ResourceText';
import { ProxyDelay } from './ProxyDelay';
import { proxyNodeProtocol, proxyNodeRestriction } from './ProxyLabels';
import { ProxyDensity } from './ProxyLogic';
import { proxyCardHeight, proxyTextScale } from './ProxyMetrics';
import { ProxyNodeMark } from './ProxyNodeMark';
import { ProxyNodeName } from './ProxyNodeName';
import { ProxyPressFeedback, ProxyPressState } from './ProxyPressFeedback';
import { ProxyNodeView } from './ProxyView';

const CARD_RADIUS = 16;

/** 网格里的节点卡：节点名在上，协议和延迟在下。 */
@ReusableV2
@ComponentV2
export struct ProxyNodeCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require node: ProxyNodeView;
  @Param cardType: ProxyDensity = 'standard';
  // 紧凑布局列多卡窄：不显示协议，标记移到右下角。
  @Param tight: boolean = false;
  @Param active: boolean = true;
  @Param motionEnabled: boolean = false;
  @Param nestedSurface: boolean = false;
  @Local textScale: number = 1;
  private press: ProxyPressState = new ProxyPressState();
  @Event onChoose: () => void = () => {};
  @Event onTest: () => void = () => {};
  @Event onActions: () => void = () => {};

  aboutToAppear(): void {
    this.textScale = proxyTextScale(this.getUIContext());
  }

  aboutToDisappear(): void {
    this.press.reset();
  }

  aboutToRecycle(): void {
    this.press.recycle();
  }

  aboutToReuse(): void {
    this.press.reset();
  }

  @Monitor('node', 'active', 'motionEnabled')
  resetPress(): void {
    this.press.reset();
  }

  private chosen(): boolean {
    return this.node.selected || this.node.pinned;
  }

  private marked(): boolean {
    return this.chosen() || this.node.pending;
  }

  private selectionLabel(): ResourceStr {
    if (this.node.pending) {
      return $r('app.string.proxy_selection_pending');
    }
    if (this.node.pinned) {
      return $r('app.string.proxy_pinned');
    }
    return this.node.selected ? this.node.online ? $r('app.string.proxy_actual') : $r('app.string.proxy_selected') :
      $r('app.string.proxy_choose_node');
  }

  private accessibleState(): string {
    const state = uiResourceText(this.getUIContext(), this.selectionLabel());
    const restriction = proxyNodeRestriction(this.node);
    return restriction === '' ? state : `${state}，${uiResourceText(this.getUIContext(), restriction)}`;
  }

  private surface(): ResourceColor {
    return this.nestedSurface ? this.appStyle.palette.proxyNodeBackground : this.appStyle.palette.cardBackground;
  }

  build() {
    Stack({ alignContent: this.tight ? Alignment.BottomEnd : Alignment.TopEnd }) {
      Button({ type: ButtonType.Normal }) {
        ProxyPressFeedback({ feedback: this.press })
      }
        .width('100%')
        .height('100%')
        .padding(0)
        .backgroundColor(this.chosen() ? this.appStyle.palette.brandSoft : Color.Transparent)
        .borderRadius(CARD_RADIUS)
        .clip(true)
        .stateEffect(!this.motionEnabled)
        .onSizeChange((_before: SizeOptions, after: SizeOptions): void => {
          this.press.resize(Number(after.width), Number(after.height));
        })
        .onTouch((event: TouchEvent): void => this.press.touch(event, this.getUIContext(), this.motionEnabled))
        .accessibilityText(this.node.name)
        .accessibilityDescription(this.accessibleState())
        .accessibilitySelected(this.chosen())
        .enabled(this.active && this.node.selectable)
        .onClick(() => this.onChoose())
      Column() {
        Row() {
          ProxyNodeName({ node: this.node, textSize: this.tight ? 13 : 14.5, leading: this.tight ? 17 : 19,
            lines: this.cardType === 'compact' ? 1 : 2 })
        }
        .width('100%')
        .height((this.cardType === 'compact' ? 19 : 38) * this.textScale)
        .padding({ right: this.marked() && !this.tight ? 22 : 0 })
        .alignItems(VerticalAlign.Top)
        .hitTestBehavior(HitTestMode.None)
        Row({ space: 6 }) {
          if (!this.tight) {
            Text() {
              Span(proxyNodeProtocol(this.node))
              if (this.node.nested && this.node.leafName !== '' && this.node.leafName !== this.node.name) {
                Span(` · ${this.node.leafName}`)
              }
            }
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(11.5)
            .lineHeight(15)
            .fontColor(this.node.leafRetired ? $r('app.color.warning') : $r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .hitTestBehavior(HitTestMode.None)
          }
          Row() {
            ProxyDelay({ node: this.node, active: this.active, motionEnabled: this.motionEnabled,
              textScale: this.textScale, restriction: proxyNodeRestriction(this.node), onTest: () => this.onTest() })
          }
          .hitTestBehavior(HitTestMode.BLOCK_HIERARCHY)
        }
        .height(15 * this.textScale)
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .height('100%')
      .padding({
        left: this.tight ? 9 : 12, right: this.tight ? 9 : 12,
        top: this.cardType === 'compact' ? 9 : 11, bottom: this.cardType === 'compact' ? 8 : 10
      })
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(HorizontalAlign.Start)
      .hitTestBehavior(HitTestMode.None)
      if (this.marked()) {
        Column() {
          ProxyNodeMark({ node: this.node, markSize: this.tight ? 18 : 20, active: this.active })
        }
        .margin(this.tight ? 7 : 9)
        .hitTestBehavior(HitTestMode.None)
        .transition(this.active && this.motionEnabled ?
          TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.2, y: 0.2 })) : TransitionEffect.IDENTITY)
      }
    }
    .width('100%')
    .height(proxyCardHeight(this.cardType, this.textScale))
    .borderRadius(CARD_RADIUS)
    .border({
      width: this.node.located ? 2 : this.chosen() ? 1.5 : 0,
      color: this.node.located ? this.appStyle.palette.brand : this.appStyle.palette.brandPulse
    })
    .backgroundColor(this.surface())
    .shadow({ radius: this.node.located ? 12 : 0, color: this.appStyle.palette.brandPulse })
    .animation({ duration: this.active && this.motionEnabled ? 220 : 0, curve: Curve.EaseOut })
    // 长按优先于卡片自身的点击，松手早于阈值时仍按点击处理。
    .priorityGesture(LongPressGesture({ duration: 450 }).onAction((): void => {
      if (this.active) {
        this.press.reset();
        this.onActions();
      }
    }))
  }
}
