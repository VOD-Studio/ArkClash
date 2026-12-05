import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { curves } from '@kit.ArkUI';
import { AppGlyph } from '../../components/AppGlyph';
import { LeafBadge } from '../../components/LeafBadge';
import { SETTLE_SPRING } from '../../components/SheetParts';
import { uiResourceText } from '../../components/ResourceText';
import { ProxyLatencyChip } from './ProxyLatencyChip';
import { proxyBadgeCode, proxyBadgeGlyph, proxyTypeLabel } from './ProxyLabels';
import { PROXY_GROUP_RADIUS, proxyHeaderHeight, proxyTextScale } from './ProxyMetrics';
import { ProxyTestGlyph } from './ProxyTestGlyph';
import { ProxyGroupView } from './ProxyView';

const BADGE_SIZE = 40;
const PLAIN_BADGE_SIZE = 28;
const TOOL_SIZE = 38;
const TOOL_GAP = 6;
const HEADER_END = 12;
// 按压反馈和卡片边缘之间留出的一圈卡片色。
const PRESS_INSET = 4;

@ComponentV2
export struct ProxyGroupHeader {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require group: ProxyGroupView;
  @Param online: boolean = false;
  @Param offlineWritable: boolean = false;
  @Param searching: boolean = false;
  @Param active: boolean = true;
  @Param motionEnabled: boolean = false;
  @Event onToggle: () => void = () => {};
  @Event onLocate: () => void = () => {};
  @Event onTest: () => void = () => {};
  @Event onClearPin: () => void = () => {};
  @Local iconFailed: boolean = false;
  @Local textScale: number = 1;

  aboutToAppear(): void {
    this.textScale = proxyTextScale(this.getUIContext());
  }

  @Monitor('group.icon')
  resetIcon(): void {
    this.iconFailed = false;
  }

  private toolsShown(): boolean {
    return this.group.expanded && !this.searching;
  }

  private toolsWidth(): number {
    return TOOL_SIZE * 2 + TOOL_GAP;
  }

  private bottomRadius(): number {
    if (this.group.reveal.running) {
      return 0;
    }
    // 吸顶后下沿收成和上沿一样的圆角，和下面滚过的节点区分开。
    return this.group.expanded ? PROXY_GROUP_RADIUS * this.group.floating : PROXY_GROUP_RADIUS;
  }

  // 没有链路时不放空文字，换节点的翻入动画只在有新名字时触发。
  private chainItems(): string[] {
    return this.group.chain === '' ? [] : [this.group.chain];
  }

  private spring(): AnimateParam {
    return this.motionEnabled ? { curve: curves.springMotion(0.32, 1) } : { duration: 0 };
  }

  @Builder
  private groupMenu() {
    Menu() {
      if (this.group.actualRetired) {
        MenuItem({ content: $r('app.string.proxy_actual_retired') })
          .enabled(false)
      }
      if (this.group.pinned !== '') {
        MenuItem({ content: $r('app.string.proxy_pinned_name', this.group.pinned) })
          .enabled(false)
        MenuItem({ content: $r('app.string.proxy_clear_pin') })
          .enabled(this.active && (this.online || this.offlineWritable))
          .onClick(() => this.onClearPin())
      }
    }
    .font({ size: 15, weight: FontWeight.Normal })
  }

  @Builder
  private badge() {
    Stack() {
      if (this.group.icon !== '' && !this.iconFailed) {
        // 配置给了组图标时，图标放在徽章的位置上。
        LeafBadge({ leafSize: this.group.iconStyle === 'icon' ? PLAIN_BADGE_SIZE : BADGE_SIZE, active: false,
          plain: this.group.iconStyle === 'icon' })
        Image(this.group.icon)
          .width(this.group.iconStyle === 'icon' ? PLAIN_BADGE_SIZE : 22)
          .height(this.group.iconStyle === 'icon' ? PLAIN_BADGE_SIZE : 22)
          .objectFit(ImageFit.Contain)
          .onError(() => { this.iconFailed = true; })
      } else {
        LeafBadge({
          code: proxyBadgeCode(this.group.currentName === '' ? this.group.name : this.group.currentName),
          glyph: proxyBadgeGlyph(this.group.currentNested, this.group.currentType),
          leafSize: this.group.iconStyle === 'icon' ? PLAIN_BADGE_SIZE : BADGE_SIZE, codeSize: 12,
          active: false, plain: this.group.iconStyle === 'icon'
        })
      }
    }
    .margin({ right: 10 })
  }

  @Builder
  private pinnedChip() {
    Text($r('app.string.proxy_preferred'))
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(11)
      .lineHeight(14)
      .fontWeight(600)
      .fontColor(this.appStyle.palette.brand)
      .maxLines(1)
      .padding({ left: 7, right: 7, top: 3, bottom: 3 })
      .flexShrink(0)
      .borderRadius(10)
      .backgroundColor(this.appStyle.palette.brandSoft)
  }

  @Builder
  private titleColumn() {
    Column() {
      // 组名与链路各占整行，折叠态的类型移到右侧延迟下方，避免把组名或出口名挤短。
      Row({ space: 6 }) {
        Text(this.group.name)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .lineHeight(22)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .wordBreak(WordBreak.BREAK_ALL)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .flexShrink(1)
        // 展开后右侧切换为定位和测速按钮，仅在存在手动首选时在组名旁保留提示。
        if (this.toolsShown() && this.group.pinned !== '') {
          this.pinnedChip()
        }
      }
      .width('100%')
      if (this.group.chain !== '') {
        Row() {
          // 按出口名重建文字，换节点时新名字从下方翻上来。
          ForEach(this.chainItems(), (chain: string): void => {
            Text(chain)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .lineHeight(20)
              .fontColor(this.group.actualRetired ? $r('app.color.warning') : $r('sys.color.font_secondary'))
              .maxLines(1)
              .wordBreak(WordBreak.BREAK_ALL)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .transition(this.motionEnabled && this.active ?
                TransitionEffect.asymmetric(
                  TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 8 }))
                    .animation({ curve: SETTLE_SPRING }),
                  TransitionEffect.IDENTITY) : TransitionEffect.IDENTITY)
          }, (chain: string): string => chain)
        }
        .width('100%')
        .height(20 * this.textScale)
      }
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack({ alignContent: Alignment.End }) {
      Button({ type: ButtonType.Normal }) {
        Row() {
          if (this.group.iconStyle !== 'hidden') {
            this.badge()
          }
          this.titleColumn()
          if (!this.toolsShown()) {
            Column({ space: 3 }) {
              ProxyLatencyChip({
                delayValue: this.group.delay, testing: this.group.phase !== 'idle',
                motionEnabled: this.motionEnabled && this.active, chipHeight: 22, minimumWidth: 72
              })
              Text(this.group.pinned !== '' ? $r('app.string.proxy_preferred') : proxyTypeLabel(this.group.type))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(11)
                .lineHeight(14)
                .fontWeight(this.group.pinned !== '' ? 600 : 500)
                .fontColor(this.group.pinned !== '' ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
                .maxLines(1)
                .padding({ right: 2 })
            }
            .alignItems(HorizontalAlign.End)
            .margin({ left: 8, right: 2 })
            .transition(this.motionEnabled ? TransitionEffect.OPACITY.animation({ duration: 200 }) :
              TransitionEffect.IDENTITY)
          }
          // 定位和测速浮在整行按钮上面，这里只给它们让出宽度。
          Row()
            .width(this.toolsShown() ? this.toolsWidth() + TOOL_GAP : 0)
            .animation(this.spring())
          Stack() {
            AppGlyph({ name: 'chevronDown', iconSize: 20 })
              .rotate({ angle: this.group.expanded ? 180 : 0 })
              .animation(this.spring())
          }
          .width(TOOL_SIZE)
          .height(TOOL_SIZE)
          .borderRadius(TOOL_SIZE / 2)
          .backgroundColor(this.appStyle.palette.surfaceBlock)
          .margin({ left: TOOL_GAP })
        }
        .width('100%')
      }
      .width('100%')
      .height(proxyHeaderHeight(this.textScale))
      .padding({ left: (this.group.iconStyle === 'hidden' ? 18 : 14) - PRESS_INSET, right: HEADER_END - PRESS_INSET })
      .border({ width: PRESS_INSET, color: this.appStyle.palette.cardBackground })
      .borderRadius(PROXY_GROUP_RADIUS)
      .backgroundColor(Color.Transparent)
      .accessibilityText(this.group.name)
      .accessibilityDescription(this.group.actualRetired ?
        uiResourceText(this.getUIContext(), $r('app.string.proxy_actual_retired')) : this.group.chain)
      // 搜索时分组固定展开，标题只展示不响应。
      .enabled(this.active)
      .onClick(() => this.onToggle())
      if (!this.searching) {
        Row({ space: TOOL_GAP }) {
          Button({ type: ButtonType.Circle }) {
            AppGlyph({ name: 'locate', iconSize: 20 })
          }
          .width(TOOL_SIZE)
          .height(TOOL_SIZE)
          .padding(0)
          .backgroundColor(this.appStyle.palette.surfaceBlock)
          .accessibilityText($r('app.string.proxy_locate_selected'))
          .enabled(this.active && this.toolsShown())
          .onClick(() => this.onLocate())
          Button({ type: ButtonType.Circle }) {
            if (this.group.testing && this.active) {
              ProxyTestGlyph({ motionEnabled: this.motionEnabled })
            } else {
              AppGlyph({ name: 'bolt', iconSize: 20,
                iconColor: this.online ? $r('sys.color.icon_primary') : $r('sys.color.font_tertiary') })
            }
          }
          .width(TOOL_SIZE)
          .height(TOOL_SIZE)
          .padding(0)
          .backgroundColor(this.group.testing ? this.appStyle.palette.brand : this.appStyle.palette.surfaceBlock)
          .accessibilityText($r('app.string.proxy_test_current_group'))
          // 内核未就绪时仍可点，由页面提示连接后再测。
          .enabled(this.active && this.toolsShown() && !this.group.testing)
          .onClick(() => this.onTest())
        }
        .width(this.toolsShown() ? this.toolsWidth() : 0)
        .height(TOOL_SIZE)
        .justifyContent(FlexAlign.End)
        .clip(true)
        .opacity(this.toolsShown() ? 1 : 0)
        .animation(this.spring())
        // 默认命中保留子按钮并挡住下层的折叠按钮；收起时整行都归折叠按钮。
        .hitTestBehavior(this.toolsShown() ? HitTestMode.Default : HitTestMode.None)
        .margin({ right: HEADER_END + TOOL_SIZE + TOOL_GAP })
      }
    }
    .width('100%')
    .height(proxyHeaderHeight(this.textScale))
    .borderRadius({ topLeft: PROXY_GROUP_RADIUS, topRight: PROXY_GROUP_RADIUS,
      bottomLeft: this.bottomRadius(), bottomRight: this.bottomRadius() })
    .backgroundColor(this.appStyle.palette.cardBackground)
    .shadow({ radius: 16 * this.group.lift, offsetY: 4 * this.group.lift,
      color: $r('app.color.dashboard_shadow') })
    .bindContextMenu(this.groupMenu, ResponseType.LongPress)
  }
}
