import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { splitNodeTag } from '../../components/NodeRegion';
import { NodeTagChip } from '../../components/NodeTagChip';
import { LeafBadge } from '../../components/LeafBadge';
import { uiResourceText } from '../../components/ResourceText';
import { ProxyDelay } from './ProxyDelay';
import { proxyBadgeCode, proxyBadgeGlyph, proxyNodeProtocol, proxyNodeRestriction } from './ProxyLabels';
import { ProxyIconStyle } from './ProxyLogic';
import { proxyEntryHeight } from './ProxyMetrics';
import { ProxyNodeMark } from './ProxyNodeMark';
import { ProxyNodeName } from './ProxyNodeName';
import { ProxyPressFeedback, ProxyPressState } from './ProxyPressFeedback';
import { ProxyListEnv, ProxyNodeView } from './ProxyView';

const ENTRY_RADIUS = 18;

/** 单列布局的节点行：四叶徽章、名称与协议、延迟胶囊。由外层 ProxyNodeLine 统一复用。 */
@ComponentV2
export struct ProxyNodeEntry {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require node: ProxyNodeView;
  @Param @Require env: ProxyListEnv;
  @Param iconStyle: ProxyIconStyle = 'filled';
  private press: ProxyPressState = new ProxyPressState();
  @Event onChoose: () => void = () => {};
  @Event onTest: () => void = () => {};
  @Event onActions: () => void = () => {};

  aboutToDisappear(): void {
    this.press.reset();
  }

  aboutToRecycle(): void {
    this.press.recycle();
  }

  aboutToReuse(): void {
    this.press.reset();
  }

  @Monitor('node')
  resetPress(): void {
    this.press.reset();
  }

  private chosen(): boolean {
    return this.node.selected || this.node.pinned;
  }

  private accessibleState(): string {
    const restriction = proxyNodeRestriction(this.node);
    return restriction === '' ? uiResourceText(this.getUIContext(), proxyNodeProtocol(this.node)) :
      uiResourceText(this.getUIContext(), restriction);
  }

  build() {
    Stack() {
      Button({ type: ButtonType.Normal }) {
        ProxyPressFeedback({ feedback: this.press })
      }
        .width('100%')
        .height('100%')
        .padding(0)
        .backgroundColor(this.chosen() ? this.appStyle.palette.brandSoft : Color.Transparent)
        .borderRadius(ENTRY_RADIUS)
        .clip(true)
        .stateEffect(!this.env.motionEnabled)
        .onSizeChange((_before: SizeOptions, after: SizeOptions): void => {
          this.press.resize(Number(after.width), Number(after.height));
        })
        .onTouch((event: TouchEvent): void =>
          this.press.touch(event, this.getUIContext(), this.env.active && this.env.motionEnabled))
        .accessibilityText(this.node.name)
        .accessibilityDescription(this.accessibleState())
        .accessibilitySelected(this.chosen())
        .enabled(this.node.selectable)
        .onClick(() => {
          if (this.env.active && this.node.selectable) {
            this.onChoose();
          }
        })
      Row({ space: 12 }) {
        if (this.iconStyle !== 'hidden') {
          Stack({ alignContent: Alignment.BottomEnd }) {
            LeafBadge({ code: proxyBadgeCode(this.node.name),
              glyph: proxyBadgeGlyph(this.node.nested, this.node.type), leafSize: 40, codeSize: 12,
              active: this.chosen(), plain: this.iconStyle === 'icon' })
            if (this.chosen() || this.node.pending) {
              Column() {
                ProxyNodeMark({ node: this.node, env: this.env, markSize: 18 })
              }
              .borderRadius(11)
              .border({ width: 2, color: this.appStyle.palette.cardBackground })
              .offset({ x: 4, y: 4 })
            }
          }
          .width(40)
          .height(40)
          .hitTestBehavior(HitTestMode.None)
        }
        Column() {
          ProxyNodeName({ node: this.node, textSize: 15.5, leading: 21, lines: 1 })
          Row({ space: 6 }) {
            if (this.node.nested && this.node.leafName !== '' && this.node.leafName !== this.node.name) {
              Text() {
                Span(proxyNodeProtocol(this.node))
                Span(` · ${this.node.leafName}`)
              }
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .lineHeight(16)
              .fontColor(this.node.leafRetired ? $r('app.color.warning') : $r('sys.color.font_secondary'))
              .maxLines(1)
              .wordBreak(WordBreak.BREAK_ALL)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            } else {
              Text(proxyNodeProtocol(this.node))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12)
                .lineHeight(16)
                .fontColor(this.node.leafRetired ? $r('app.color.warning') : $r('sys.color.font_secondary'))
                .maxLines(1)
                .wordBreak(WordBreak.BREAK_ALL)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }

            if (splitNodeTag(this.node.name).tag !== '') {
              NodeTagChip({ tag: splitNodeTag(this.node.name).tag, multiplier: splitNodeTag(this.node.name).multiplier })
            }
          }
          .width('100%')
          .height(16 * this.env.textScale)
          .alignItems(VerticalAlign.Center)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .hitTestBehavior(HitTestMode.None)
        // 不显示徽章时，选中标记跟在名称后面。
        if (this.iconStyle === 'hidden' && (this.chosen() || this.node.pending)) {
          ProxyNodeMark({ node: this.node, env: this.env, markSize: 18 })
        }
        Row() {
          ProxyDelay({ node: this.node, env: this.env, chip: true,
            restriction: proxyNodeRestriction(this.node), onTest: () => this.onTest() })
        }
        .hitTestBehavior(HitTestMode.BLOCK_HIERARCHY)
      }
      .width('100%')
      .height('100%')
      .padding({ left: 8, right: 10 })
      .alignItems(VerticalAlign.Center)
      .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .height(proxyEntryHeight(this.env.textScale))
    .borderRadius(ENTRY_RADIUS)
    .border({ width: this.node.located ? 2 : 0, color: this.appStyle.palette.brand })
    .shadow(this.node.located ? { radius: 12, color: this.appStyle.palette.brandPulse } : undefined)
    .animation({ duration: this.env.motionEnabled ? 220 : 0, curve: Curve.EaseOut })
    // 长按优先于行自身的点击，松手早于阈值时仍按点击处理。
    .priorityGesture(LongPressGesture({ duration: 450 }).onAction((): void => {
      if (this.env.active) {
        this.press.reset();
        this.onActions();
      }
    }))
  }
}
