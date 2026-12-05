import { LengthMetrics, curves } from '@kit.ArkUI';
import { AppGlyph } from './AppGlyph';
import { uiResourceText } from './ResourceText';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { AppearanceState, appAppearance } from './AppearanceState';
import { HEADER_ACTION_SIZE, HEADER_ICON_SIZE, PAGE_GUTTER, immersiveTitleStyle } from './Theme';
import { WindowInsets, windowInsets } from './WindowInsets';

const DEFAULT_TITLE_HEIGHT = 56;
// ✕ 分裂出来的起点：在搜索框右端往里 ✕ 圆键宽加间隔。
export const SPLIT_OFFSET = 48;

@Builder
function emptyActions() {}

/**
 * 二级页的搜索展开状态，ScrollDestination 的标题栏与 HeaderSearch 共用：
 * 展开时右侧操作键让位给一枚独立的 ✕，搜索框长满返回键右边的整行；收起时反过来。
 * 标题 builder 属于页面而不是 ScrollDestination 的子节点，取不到 Provider，所以放在模块里共享。
 * depth 大于 0 表示当前有二级页在栈里，HeaderSearch 才走这套；一级页保持原样。
 */
@ObservedV2
export class DestinationSearchState {
  @Trace active: boolean = false;
  @Trace depth: number = 0;
  // ✕ 的作用由 HeaderSearch 登记：有字先清空，空了就收起。
  closeAction: () => void = (): void => {};
  closeLabel: ResourceStr = '';

  get provided(): boolean {
    return this.depth > 0;
  }
}

export const destinationSearch: DestinationSearchState = new DestinationSearchState();

@ComponentV2
struct DestinationToolbar {
  @BuilderParam heading: () => void = emptyActions;
  @BuilderParam actions: () => void = emptyActions;
  @Local private appStyle: AppearanceState = appAppearance;
  private search: DestinationSearchState = destinationSearch;

  build() {
    Row() {
      Row() { this.heading() }.layoutWeight(1).height('100%')
      if (this.search.active) {
        // 搜索展开：右侧只留一枚 ✕，其余操作键让位；标题区随之变宽，搜索框跟着长。
        Row() {
          Button({ type: ButtonType.Circle }) {
            AppGlyph({ name: 'close', iconSize: HEADER_ICON_SIZE, iconColor: $r('sys.color.icon_primary') })
          }
          .width(HEADER_ACTION_SIZE)
          .height(HEADER_ACTION_SIZE)
          .padding(0)
          .backgroundColor(Color.Transparent)
          .systemMaterial(this.appStyle.headerMaterial())
          .accessibilityText(uiResourceText(this.getUIContext(), this.search.closeLabel))
          .onClick((): void => this.search.closeAction())
        }
        .height('100%')
        // 与原来的操作键一样，右边留出页面边距，✕ 才会落在 ⋯ 原来的位置。
        .padding({ right: PAGE_GUTTER })
        // ✕ 先藏在搜索框右端，再弹出来，像从框里分裂出去。
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: -SPLIT_OFFSET }))
          .combine(TransitionEffect.scale({ x: 0.8, y: 0.8 }))
          .animation({ curve: curves.springMotion(0.36, 0.78), delay: 40 }))
      } else {
        // 其余操作键先快速淡掉，不和 ✕ 叠在一起。
        Row() { this.actions() }
          .height('100%')
          .transition(TransitionEffect.OPACITY.animation({ duration: 90, curve: Curve.Friction }))
      }
    }
    .width('100%').height('100%')
    .padding({ left: PAGE_GUTTER + HEADER_ACTION_SIZE })
    .hitTestBehavior(HitTestMode.Transparent)
  }
}

@ComponentV2
export struct ScrollDestination {
  @Param @Require heading: () => void;
  @Param actions: () => void = emptyActions;
  @BuilderParam content: () => void = emptyActions;
  @Event pageShown: (reason: VisibilityChangeReason) => void = () => {};
  @Event pageHidden: (reason: VisibilityChangeReason) => void = () => {};
  @Event handleBack: () => boolean = () => false;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private insets: WindowInsets = windowInsets();
  @Local private titleAreaHeight: number = 0;
  private search: DestinationSearchState = destinationSearch;

  aboutToAppear(): void {
    this.search.depth++;
  }

  aboutToDisappear(): void {
    this.search.depth--;
    if (this.search.depth <= 0) { this.search.active = false; }
  }

  @Builder
  Toolbar() {
    DestinationToolbar({ heading: this.heading, actions: this.actions })
      .onSizeChange((_previous: SizeOptions, next: SizeOptions): void => {
        const height = Number(next.height);
        if (height > 0) { this.titleAreaHeight = height; }
      })
  }

  build() {
    HdsNavDestination() {
      Stack() { this.content() }
        .width('100%').height('100%')
        // HDS 自定义标题区的实测高度已经包含状态栏。首帧先按单行标题预留。
        .safeAreaPadding({
          top: this.titleAreaHeight || this.getUIContext().px2vp(this.insets.top) + DEFAULT_TITLE_HEIGHT,
          bottom: this.getUIContext().px2vp(this.insets.bottom)
        })
    }
    .titleBar({
      padding: { start: LengthMetrics.vp(PAGE_GUTTER), end: LengthMetrics.vp(PAGE_GUTTER) },
      avoidLayoutSafeArea: true,
      style: immersiveTitleStyle(this.appStyle.glass),
      content: { stackBuilderContent: { builder: (): void => this.Toolbar(), updated: true } }
    })
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .hideBackButton(false)
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
    .backgroundColor(this.appStyle.palette.pageBackground)
    .onShown((reason: VisibilityChangeReason): void => this.pageShown(reason))
    .onHidden((reason: VisibilityChangeReason): void => this.pageHidden(reason))
    .onBackPressed((): boolean => this.handleBack())
  }
}
