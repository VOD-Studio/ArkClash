import { AnimatorResult, curves } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from './AppearanceState';
import { AppGlyph } from './AppGlyph';
import { DestinationSearchState, destinationSearch } from './ScrollDestination';
import { uiResourceText } from './ResourceText';
import { HEADER_ACTION_SIZE, HEADER_ICON_SIZE } from './Theme';

// 宽度伸缩用弹簧，收起和展开可以中途反向。
const FIELD_SPRING: ICurve = curves.springMotion(0.38, 0.9);
const FIELD_ICON_SIZE = 20;
const COUNT_WIDTH = 30;
const CLEAR_SIZE = 28;
const CLEAR_ICON_SIZE = 14;
// 输入框等搜索框伸展起来再淡入，避免文字挤在半宽的框里。
const INPUT_FADE_DELAY = 120;

let headerSearchSequence = 0;

@Builder
function emptyHeaderTitle() {}

/**
 * 标题栏里的搜索。收起时就是一枚 40 圆键；点开后右缘不动，向左伸展盖住标题，标题只淡出。
 * 标题栏高度不变，正文、筛选行和其余圆键都不移动（docs/agents/ui.md「状态切换不抖动」）。
 * 放在标题栏的标题位置：title 是原来的标题，组件自己在标题右侧留出圆键的位置。
 */
@ComponentV2
export struct HeaderSearch {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private areaWidth: number = 0;
  @Local private focused: boolean = false;
  // 收起时搜索框向左缩回（视频里的做法）：宽度回到 40 的同时整体左移，左缘不动，缩成一枚圆后渐隐，再在右端渐显。
  @Local private shrinkOffset: number = 0;
  @Local private pillAlpha: number = 1;
  private morph?: AnimatorResult;
  private closingTimer: number = -1;
  private dest: DestinationSearchState = destinationSearch;
  @BuilderParam title: () => void = emptyHeaderTitle;
  @Param open: boolean = false;
  @Param query: string = '';
  @Param placeholder: ResourceStr = '';
  @Param searchLabel: ResourceStr = '';
  @Param clearLabel: ResourceStr = '';
  @Param closeLabel: ResourceStr = '';
  /** 命中条数；小于 0 时不显示。 */
  @Param matchCount: number = -1;
  /** 展开后左缘离标题区起点的距离：二级页留出与返回键的间隔，一级页为 0。 */
  @Param leadingGap: number = 0;
  /** 圆键与右侧下一个圆键之间的间隔；标题区右边紧接着别的圆键时传 HEADER_GAP。 */
  @Param trailingGap: number = 0;
  @Param available: boolean = true;
  @Param motionEnabled: boolean = true;
  @Event onOpen: () => void = (): void => {};
  @Event onClose: () => void = (): void => {};
  @Event onQuery: (query: string) => void = (_query: string): void => {};
  private readonly inputId: string = `header_search_${++headerSearchSequence}`;

  aboutToAppear(): void {
    this.syncDestination();
  }

  aboutToDisappear(): void {
    if (this.closingTimer >= 0) { clearTimeout(this.closingTimer); }
    this.morph?.finish();
    if (this.dest.provided && this.open) { this.dest.active = false; }
  }

  // 二级页里展开时，标题栏右侧换成一枚独立的 ✕，作用由这里登记。
  private syncDestination(): void {
    if (!this.dest.provided) { return; }
    this.dest.closeAction = (): void => this.clearOrClose();
    this.dest.closeLabel = this.query !== '' ? this.clearLabel : this.closeLabel;
    this.dest.active = this.open;
  }

  @Monitor('query')
  onQueryChanged(): void {
    this.syncDestination();
  }

  @Monitor('open')
  onOpenChanged(monitor: IMonitor): void {
    this.syncDestination();
    if (this.closingTimer >= 0) { clearTimeout(this.closingTimer); this.closingTimer = -1; }
    if (this.dest.provided && this.motionEnabled && this.dest.geom.ready && monitor.value()?.before !== undefined) {
      this.startMorph(this.open);
      return;
    }
    if (this.open) {
      this.shrinkOffset = 0;
      this.pillAlpha = 1;
      return;
    }
    if (monitor.value()?.before !== true || !this.motionEnabled) { return; }
    const ui = this.getUIContext();
    const distance = Math.max(0, this.areaWidth - this.leadingGap - this.trailingGap - HEADER_ACTION_SIZE);
    ui.animateTo({ curve: FIELD_SPRING }, (): void => { this.shrinkOffset = -distance; });
    ui.animateTo({ duration: 130, delay: 110, curve: Curve.Friction }, (): void => { this.pillAlpha = 0; });
    this.closingTimer = setTimeout((): void => {
      this.closingTimer = -1;
      ui.animateTo({ duration: 0 }, (): void => { this.shrinkOffset = 0; });
      ui.animateTo({ duration: 180, curve: Curve.Friction }, (): void => { this.pillAlpha = 1; });
    }, 320);
  }

  // 二级页里的搜索形变：由标题栏里的 SearchMorphLayer 逐帧画，这里只管起止和进度。
  private startMorph(opening: boolean): void {
    this.morph?.finish();
    this.dest.opening = opening;
    this.dest.progress = 0;
    this.dest.geom.leadingGap = this.leadingGap;
    this.dest.morphing = true;
    this.syncDestination();
    const animator = this.getUIContext().createAnimator({
      duration: opening ? 320 : 280,
      easing: 'cubic-bezier(0.2, 0.9, 0.25, 1)',
      delay: 0,
      fill: 'forwards',
      direction: 'normal',
      iterations: 1,
      begin: 0,
      end: 1
    });
    animator.onFrame = (value: number): void => { this.dest.progress = value; };
    animator.onFinish = (): void => { this.dest.morphing = false; };
    animator.onCancel = (): void => { this.dest.morphing = false; };
    this.morph = animator;
    animator.play();
  }

  private fieldWidth(): number {
    if (!this.open) {
      return HEADER_ACTION_SIZE;
    }
    return Math.max(HEADER_ACTION_SIZE, this.areaWidth - this.leadingGap - this.trailingGap);
  }

  private focusInput(): void {
    try {
      this.getUIContext().getFocusController().requestFocus(this.inputId);
    } catch (e) {
      // 页面已经离开时要不到焦点，忽略。
    }
  }

  private dismissKeyboard(): void {
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (e) {
      // 页面已经离开时没有焦点可清，忽略。
    }
  }

  private searchIconColor(): ResourceColor {
    if (this.open && this.focused) {
      return this.appStyle.palette.brand;
    }
    return this.open ? $r('sys.color.font_tertiary') : $r('sys.color.icon_primary');
  }

  // 有字先清空并保持输入；已经空了再点就收起。
  private clearOrClose(): void {
    if (this.query !== '') {
      this.onQuery('');
      this.focusInput();
    } else {
      this.onClose();
    }
  }

  build() {
    Stack({ alignContent: Alignment.End }) {
      Row() { this.title() }
        .width('100%')
        .height('100%')
        .padding({ right: HEADER_ACTION_SIZE + this.trailingGap })
        .opacity(this.open ? 0 : 1)
        .animation({ duration: this.motionEnabled ? (this.open ? 120 : 220) : 0, delay: this.open ? 0 : 90, curve: Curve.Friction })
        .hitTestBehavior(this.open ? HitTestMode.None : HitTestMode.Default)

      Row() {
        Button({ type: ButtonType.Circle }) {
          AppGlyph({
            name: 'search', iconSize: this.open ? FIELD_ICON_SIZE : HEADER_ICON_SIZE, iconColor: this.searchIconColor()
          })
        }
        .width(HEADER_ACTION_SIZE)
        .height(HEADER_ACTION_SIZE)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .stateEffect(!this.open)
        .enabled(this.open || this.available)
        .accessibilityText(uiResourceText(this.getUIContext(), this.open ? this.placeholder : this.searchLabel))
        .onClick((): void => {
          if (this.open) {
            this.focusInput();
          } else {
            this.onOpen();
          }
        })

        if (this.open) {
          TextInput({ text: this.query, placeholder: this.placeholder })
            .id(this.inputId)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(15)
            .placeholderFont({ size: 15, family: this.appStyle.fontFamily })
            .placeholderColor($r('sys.color.font_tertiary'))
            .layoutWeight(1)
            .height(HEADER_ACTION_SIZE)
            .padding(0)
            .borderRadius(0)
            .backgroundColor(Color.Transparent)
            .caretColor(this.appStyle.palette.brand)
            .enterKeyType(EnterKeyType.Search)
            .onChange((query: string): void => { this.onQuery(query); })
            .onFocus((): void => { this.focused = true; })
            .onBlur((): void => { this.focused = false; })
            .onSubmit((): void => { this.dismissKeyboard(); })
            .onAppear((): void => {
              // 挂载后的下一拍再要焦点，输入框此时才在焦点树里。
              setTimeout((): void => { this.focusInput(); }, 0);
            })
            .transition(this.motionEnabled ?
              TransitionEffect.OPACITY.animation({ duration: 200, delay: INPUT_FADE_DELAY, curve: Curve.Friction }) :
              TransitionEffect.IDENTITY)

          // 命中数和清除键宽度固定，数字变化不挤动输入区。
          Text(this.matchCount >= 0 ? this.matchCount.toString() : '')
            .width(COUNT_WIDTH)
            .textAlign(TextAlign.End)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .fontWeight(500)
            .fontFeature('"tnum" on')
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .visibility(this.query.trim() !== '' && this.matchCount >= 0 ? Visibility.Visible : Visibility.Hidden)

          if (!this.dest.provided) { Button({ type: ButtonType.Circle }) {
            AppGlyph({ name: 'close', iconSize: CLEAR_ICON_SIZE, iconColor: $r('sys.color.font_secondary') })
          }
          .width(CLEAR_SIZE)
          .height(CLEAR_SIZE)
          .padding(0)
          .margin({ left: 6, right: 6 })
          .backgroundColor(this.appStyle.palette.track)
          .accessibilityText(uiResourceText(this.getUIContext(), this.query !== '' ? this.clearLabel : this.closeLabel))
          .onClick((): void => { this.clearOrClose(); })
          .transition(this.motionEnabled ?
            TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.6, y: 0.6 }))
              .animation({ duration: 240, delay: INPUT_FADE_DELAY, curve: Curve.Friction }) :
            TransitionEffect.IDENTITY)
          }
        }
      }
      .width(this.fieldWidth())
      .height(HEADER_ACTION_SIZE)
      .borderRadius(HEADER_ACTION_SIZE / 2)
      .clip(true)
      .backgroundColor(this.appStyle.glass === 'none' ? $r('sys.color.comp_background_tertiary') : Color.Transparent)
      .systemMaterial(this.appStyle.headerMaterial())
      .margin({ right: this.trailingGap })
      .animation(this.motionEnabled ? { curve: FIELD_SPRING } : { duration: 0 })
      // 下面两项由 onOpenChanged 里的 animateTo 驱动，不走上面的弹簧。
      .translate({ x: this.shrinkOffset })
      .opacity(this.dest.provided && this.dest.morphing ? 0 : this.pillAlpha)
      .onAreaChange((_previous: Area, next: Area): void => {
        if (this.dest.provided && !this.open && !this.dest.morphing) {
          this.dest.geom.searchX = Number(next.globalPosition.x);
          this.dest.geom.centerY = Number(next.globalPosition.y) + Number(next.height) / 2;
          this.dest.geom.ready = true;
        }
      })
    }
    .width('100%')
    .height('100%')
    .onSizeChange((_previous: SizeOptions, next: SizeOptions): void => {
      const width = Number(next.width);
      if (width > 0 && width !== this.areaWidth) {
        this.areaWidth = width;
      }
    })
  }
}
