import { LengthMetrics } from '@kit.ArkUI';
import { AppGlyph } from './AppGlyph';
import { uiResourceText } from './ResourceText';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { AppearanceState, appAppearance } from './AppearanceState';
import { HEADER_ACTION_SIZE, HEADER_ICON_SIZE, PAGE_GUTTER, immersiveTitleStyle } from './Theme';
import { WindowInsets, windowInsets } from './WindowInsets';

const DEFAULT_TITLE_HEIGHT = 56;

@Builder
function emptyActions() {}

/** 搜索形变用到的实测位置，单位 vp，x / y 为窗口坐标。 */
export class SearchGeometry {
  originX: number = 0;
  originY: number = 0;
  width: number = 0;
  searchX: number = 0;
  centerY: number = 0;
  headingLeft: number = 0;
  leadingGap: number = 0;
  ready: boolean = false;
}

/**
 * 二级页的搜索展开状态，ScrollDestination 的标题栏与 HeaderSearch 共用：
 * 展开时右侧操作键让位给一枚独立的 ✕，搜索框长满返回键右边的整行；收起时反过来。
 * 标题 builder 属于页面而不是 ScrollDestination 的子节点，取不到 Provider，所以放在模块里共享。
 * depth 大于 0 表示当前有二级页在栈里，HeaderSearch 才走这套；一级页保持原样。
 * morphing 期间由 SearchMorphLayer 逐帧画搜索圆键、搜索框、✕ 之间的形变（含液体颈部），真实控件先藏起来。
 */
@ObservedV2
export class DestinationSearchState {
  @Trace active: boolean = false;
  @Trace depth: number = 0;
  @Trace morphing: boolean = false;
  @Trace progress: number = 0;
  opening: boolean = true;
  geom: SearchGeometry = new SearchGeometry();
  // ✕ 的作用由 HeaderSearch 登记：有字先清空，空了就收起。
  closeAction: () => void = (): void => {};
  closeLabel: ResourceStr = '';

  get provided(): boolean {
    return this.depth > 0;
  }
}

export const destinationSearch: DestinationSearchState = new DestinationSearchState();

const MORPH_RADIUS = 20;
const NECK_REACH = 8;

class MorphFrame {
  pillLeft: number = 0;
  pillRight: number = 0;
  pillAlpha: number = 1;
  circleLeft: number = 0;
  crossAlpha: number = 0;
  top: number = 0;
  neck: string = '';
}

function lerp(from: number, to: number, t: number): number {
  return from + (to - from) * t;
}

function clamp01(value: number): number {
  return Math.max(0, Math.min(1, value));
}

function smooth(from: number, to: number, value: number): number {
  const t = clamp01((value - from) / (to - from));
  return t * t * (3 - 2 * t);
}

// 两枚等大的圆（圆心相距 d）之间的液体颈部，d 越大颈越细，超过 NECK_REACH 就断开。
function neckPath(ax: number, bx: number, cy: number, pixel: number): string {
  const d = bx - ax;
  const reach = d - 2 * MORPH_RADIUS;
  if (reach <= 0 || reach >= NECK_REACH) { return ''; }
  const half = MORPH_RADIUS * (1 - reach / NECK_REACH);
  const mx = (ax + bx) / 2;
  const r = MORPH_RADIUS;
  const k = pixel;
  const p = (x: number, y: number): string => `${Math.round(x * k * 10) / 10} ${Math.round(y * k * 10) / 10}`;
  return `M${p(ax, cy - r)}C${p(ax + d * 0.35, cy - r)} ${p(mx - d * 0.2, cy - half)} ${p(mx, cy - half)}` +
    `C${p(mx + d * 0.2, cy - half)} ${p(bx - d * 0.35, cy - r)} ${p(bx, cy - r)}L${p(bx, cy + r)}` +
    `C${p(bx - d * 0.35, cy + r)} ${p(mx + d * 0.2, cy + half)} ${p(mx, cy + half)}` +
    `C${p(mx - d * 0.2, cy + half)} ${p(ax + d * 0.35, cy + r)} ${p(ax, cy + r)}Z`;
}

/**
 * 搜索展开 / 收起的形变，对照录屏逐帧还原：
 * 展开：搜索圆键右滑到 ⋯ 的位置变成 ✕，搜索框从它身上向左长出来，两者之间有一小段液体颈部，随后断开；
 * 收起：搜索框向左缩成一枚圆并渐隐，✕ 圆键向左滑到搜索键的位置，图标从 ✕ 变回放大镜。
 */
@ComponentV2
struct SearchMorphLayer {
  @Local private appStyle: AppearanceState = appAppearance;
  private search: DestinationSearchState = destinationSearch;

  @Computed
  get frame(): MorphFrame {
    const g = this.search.geom;
    const t = this.search.progress;
    const f = new MorphFrame();
    const sx = g.searchX - g.originX;
    const ex = g.width - PAGE_GUTTER - HEADER_ACTION_SIZE;
    const px0 = g.headingLeft - g.originX + g.leadingGap;
    const px1 = ex - 8;
    f.top = g.centerY - g.originY - MORPH_RADIUS;
    if (this.search.opening) {
      f.circleLeft = lerp(sx, ex, t);
      f.pillRight = lerp(sx + HEADER_ACTION_SIZE, px1, t);
      f.pillLeft = lerp(sx, px0, Math.min(1, t * 1.2));
      f.pillAlpha = 1;
      f.crossAlpha = smooth(0.3, 0.7, t);
      f.neck = neckPath(f.pillRight - MORPH_RADIUS, f.circleLeft + MORPH_RADIUS, g.centerY - g.originY,
        this.getUIContext().vp2px(1));
    } else {
      f.circleLeft = lerp(ex, sx, t);
      f.pillLeft = px0;
      f.pillRight = lerp(px1, px0 + HEADER_ACTION_SIZE, Math.min(1, t * 1.25));
      f.pillAlpha = 1 - smooth(0.45, 0.8, t);
      f.crossAlpha = 1 - smooth(0.25, 0.65, t);
    }
    return f;
  }

  private fill(): ResourceColor {
    return this.appStyle.isDark ? '#EE2C2C2E' : '#F2FAFBFD';
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.frame.neck !== '') {
        Path()
          .width('100%')
          .height('100%')
          .commands(this.frame.neck)
          .fill(this.fill())
          .stroke(Color.Transparent)
      }
      // 搜索框：左端是放大镜，宽度够了才露出来。
      Row() {
        AppGlyph({ name: 'search', iconSize: 20, iconColor: this.appStyle.palette.brand })
          .width(HEADER_ACTION_SIZE)
          .opacity(clamp01((this.frame.pillRight - this.frame.pillLeft - HEADER_ACTION_SIZE) / 24))
      }
      .width(Math.max(HEADER_ACTION_SIZE, this.frame.pillRight - this.frame.pillLeft))
      .height(HEADER_ACTION_SIZE)
      .borderRadius(MORPH_RADIUS)
      .backgroundColor(this.fill())
      .shadow({ radius: 6, color: '#14000000', offsetY: 1 })
      .position({ x: this.frame.pillLeft, y: this.frame.top })
      .opacity(this.frame.pillAlpha)
      // 圆键：搜索与 ✕ 两个图标叠着做交叉淡变。
      Stack() {
        AppGlyph({ name: 'search', iconSize: HEADER_ICON_SIZE, iconColor: $r('sys.color.icon_primary') })
          .opacity(1 - this.frame.crossAlpha)
        AppGlyph({ name: 'close', iconSize: HEADER_ICON_SIZE, iconColor: $r('sys.color.icon_primary') })
          .opacity(this.frame.crossAlpha)
      }
      .width(HEADER_ACTION_SIZE)
      .height(HEADER_ACTION_SIZE)
      .borderRadius(MORPH_RADIUS)
      .backgroundColor(this.fill())
      .shadow({ radius: 6, color: '#14000000', offsetY: 1 })
      .position({ x: this.frame.circleLeft, y: this.frame.top })
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.None)
  }
}

@ComponentV2
struct DestinationToolbar {
  @BuilderParam heading: () => void = emptyActions;
  @BuilderParam actions: () => void = emptyActions;
  @Local private appStyle: AppearanceState = appAppearance;
  private search: DestinationSearchState = destinationSearch;

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Row() {
        Row() { this.heading() }
          .layoutWeight(1)
          .height('100%')
          .onAreaChange((_previous: Area, next: Area): void => {
            if (!this.search.active && !this.search.morphing) {
              this.search.geom.headingLeft = Number(next.globalPosition.x);
            }
          })
        if (this.search.active) {
          // 搜索展开：右侧只留一枚 ✕，其余操作键让位；标题区随之变宽，搜索框跟着长。
          // 形变期间由 SearchMorphLayer 画，真实的 ✕ 等形变结束再显示。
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
          .opacity(this.search.morphing ? 0 : 1)
        } else {
          // 其余操作键：展开时先快速淡掉，收起时等圆键滑回去之后再淡入。
          Row() { this.actions() }
            .height('100%')
            .transition(TransitionEffect.asymmetric(
              TransitionEffect.OPACITY.animation({ duration: 200, delay: 150, curve: Curve.Friction }),
              TransitionEffect.OPACITY.animation({ duration: 80, curve: Curve.Friction })))
        }
      }
      .width('100%').height('100%')
      .padding({ left: PAGE_GUTTER + HEADER_ACTION_SIZE })

      if (this.search.morphing) {
        SearchMorphLayer()
      }
    }
    .width('100%').height('100%')
    .onAreaChange((_previous: Area, next: Area): void => {
      const geom = this.search.geom;
      geom.originX = Number(next.globalPosition.x);
      geom.originY = Number(next.globalPosition.y);
      geom.width = Number(next.width);
    })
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
