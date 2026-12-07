import { LengthMetrics, SymbolGlyphModifier, curves } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { Connection, connection } from '../../client/Connection';
import { AppGlyph } from '../../components/AppGlyph';
import { menuIcon } from '../../components/MenuIcon';
import { HeaderSearch } from '../../components/HeaderSearch';
import {
  HEADER_ACTION, HEADER_GAP, HEADER_ICON_SIZE, PAGE_GUTTER, TAB_HEADER_HEIGHT,
  TAB_TITLE_LINE_HEIGHT, TAB_TITLE_SIZE
} from '../../components/Theme';
import { ProxyBrowser } from './Proxies';
import { copyProxyStyle, ProxyDensity, ProxyIconStyle, ProxySort } from './ProxyLogic';
import { ProxyGroupView } from './ProxyView';

const MENU_WIDTH = 236;
// 下拉按设计稿「标题栏 · 搜索与下拉」：二级卡在原位堆叠展开，比一级宽 20、右缘对齐，圆角 20。
const SUB_MENU_WIDTH = MENU_WIDTH + 20;
const MENU_RADIUS = 20;
// 卡片顶边压住「⋯」底边 4vp，右缘与它对齐。
const MENU_OFFSET_Y = -4;
// 缩放原点取录屏逐帧测得的卡片宽 91%、高 20% 处。
// 展开从 0.45 起，约 167ms 冲到 1.016 再落回 1（阻尼比约 0.75），内容 110ms 淡入；
// 收起 250ms 缩回「⋯」，后半程淡掉。系统菜单不能给内容加模糊，对焦模糊不做。
const MENU_TRANSITION: TransitionEffect = TransitionEffect.asymmetric(
  TransitionEffect.scale({ x: 0.45, y: 0.45, centerX: '91%', centerY: '20%' })
    .animation({ curve: curves.springMotion(0.22, 0.75) })
    .combine(TransitionEffect.OPACITY.animation({ duration: 110, curve: Curve.Linear })),
  TransitionEffect.scale({ x: 0.04, y: 0.04, centerX: '91%', centerY: '20%' })
    .animation({ duration: 250, curve: Curve.Linear })
    .combine(TransitionEffect.OPACITY.animation({ duration: 120, delay: 130, curve: Curve.Linear }))
);

@ComponentV2
export struct ProxyToolbar {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require browser: ProxyBrowser;
  @Param active: boolean = true;
  @Param motionEnabled: boolean = false;
  @Param searching: boolean = false;
  @Event onSearch: (shown: boolean) => void = (_shown: boolean): void => {};
  @Local link: Connection = connection;
  // 菜单打开期间「⋯」隐去，菜单像是从它所在的位置长出来；收起后再弹回。
  @Local private menuShown: boolean = false;
  private densities: ProxyDensity[] = ['loose', 'standard', 'compact'];
  private sorts: ProxySort[] = ['none', 'delay', 'name'];
  private icons: ProxyIconStyle[] = ['filled', 'icon', 'hidden'];

  private densityLabel(density: ProxyDensity): ResourceStr {
    switch (density) {
      case 'loose': return $r('app.string.proxy_density_loose');
      case 'compact': return $r('app.string.proxy_density_compact');
      default: return $r('app.string.proxy_density_standard');
    }
  }

  private sortLabel(sort: ProxySort): ResourceStr {
    switch (sort) {
      case 'name': return $r('app.string.proxy_sort_name');
      case 'delay': return $r('app.string.proxy_sort_delay');
      default: return $r('app.string.proxy_sort_none');
    }
  }

  private iconLabel(style: ProxyIconStyle): ResourceStr {
    switch (style) {
      case 'filled': return $r('app.string.proxy_icon_filled');
      case 'icon': return $r('app.string.proxy_icon_only');
      default: return $r('app.string.proxy_icon_hidden');
    }
  }

  private changeDensity(density: ProxyDensity, card: boolean): void {
    const style = copyProxyStyle(this.browser.style);
    if (card) {
      style.cardType = density;
    } else {
      style.layout = density;
    }
    this.browser.changeStyle(style);
  }

  private changeSort(sort: ProxySort): void {
    const style = copyProxyStyle(this.browser.style);
    style.sortType = sort;
    this.browser.changeStyle(style);
  }

  private changeIcon(icon: ProxyIconStyle): void {
    const style = copyProxyStyle(this.browser.style);
    style.iconStyle = icon;
    this.browser.changeStyle(style);
  }

  private toggleTimeout(): void {
    const style = copyProxyStyle(this.browser.style);
    style.hideTimeoutProxies = !style.hideTimeoutProxies;
    this.browser.changeStyle(style);
  }

  // 菜单里的“取消首选”针对展开着的那个组。
  private pinnedGroup(): string {
    const group = this.browser.groups.find((candidate: ProxyGroupView): boolean => candidate.pinned !== '' &&
      candidate.expanded);
    return group?.name ?? '';
  }

  private layoutLabel(density: ProxyDensity): ResourceStr {
    return density === 'compact' ? $r('app.string.proxy_layout_tight') : this.densityLabel(density);
  }

  // 选中标记放在右侧，主题色实心圆勾（设计稿），不用系统放在左侧的选中图标。
  private checkMark(on: boolean): SymbolGlyphModifier | undefined {
    if (!on) { return undefined; }
    return new SymbolGlyphModifier($r('sys.symbol.checkmark_circle_fill'))
      .fontSize(20)
      .fontColor([this.appStyle.palette.brand]);
  }

  private hasActions(): boolean {
    return !this.link.coreReady || this.pinnedGroup() !== '' || this.browser.loadError || this.browser.preferenceError;
  }

  private markMenu(shown: boolean): void {
    if (!this.motionEnabled) {
      this.menuShown = shown;
      return;
    }
    // 打开时 40ms 淡出；收起时等卡片缩回（150ms）再用带回弹的曲线 110ms 弹回。
    const options: AnimateParam = shown ? { duration: 40, curve: Curve.Linear } :
      { duration: 110, delay: 150, curve: curves.cubicBezierCurve(0.2, 1.4, 0.4, 1) };
    this.getUIContext().animateTo(options, (): void => { this.menuShown = shown; });
  }

  @Builder
  private sortMenu() {
    Menu() {
      ForEach(this.sorts, (sort: ProxySort) => {
        MenuItem({ content: this.sortLabel(sort), symbolEndIcon: this.checkMark(this.browser.style.sortType === sort) })
          .accessibilitySelected(this.browser.style.sortType === sort)
          .onClick(() => this.changeSort(sort))
      }, (sort: ProxySort): string => sort)
    }
    .font({ size: 15, weight: FontWeight.Normal })
    .width(SUB_MENU_WIDTH)
    .radius(MENU_RADIUS)
  }

  @Builder
  private gridMenu() {
    Menu() {
      ForEach(this.densities, (density: ProxyDensity) => {
        MenuItem({ content: this.layoutLabel(density), symbolEndIcon: this.checkMark(this.browser.style.layout === density) })
          .accessibilitySelected(this.browser.style.layout === density)
          .onClick(() => this.changeDensity(density, false))
      }, (density: ProxyDensity): string => density)
    }
    .font({ size: 15, weight: FontWeight.Normal })
    .width(SUB_MENU_WIDTH)
    .radius(MENU_RADIUS)
  }

  @Builder
  private cardMenu() {
    Menu() {
      ForEach(this.densities, (density: ProxyDensity) => {
        MenuItem({ content: this.densityLabel(density), symbolEndIcon: this.checkMark(this.browser.style.cardType === density) })
          .accessibilitySelected(this.browser.style.cardType === density)
          .onClick(() => this.changeDensity(density, true))
      }, (density: ProxyDensity): string => density)
    }
    .font({ size: 15, weight: FontWeight.Normal })
    .width(SUB_MENU_WIDTH)
    .radius(MENU_RADIUS)
  }

  @Builder
  private iconMenu() {
    Menu() {
      ForEach(this.icons, (icon: ProxyIconStyle) => {
        MenuItem({ content: this.iconLabel(icon), symbolEndIcon: this.checkMark(this.browser.style.iconStyle === icon) })
          .accessibilitySelected(this.browser.style.iconStyle === icon)
          .onClick(() => this.changeIcon(icon))
      }, (icon: ProxyIconStyle): string => icon)
    }
    .font({ size: 15, weight: FontWeight.Normal })
    .width(SUB_MENU_WIDTH)
    .radius(MENU_RADIUS)
  }

  // 一级：四个显示样式子菜单和一个开关；按状态出现的动作单独成组放在最后。
  @Builder
  private styleMenu() {
    Menu() {
      MenuItem({
        content: $r('app.string.proxy_sort'), labelInfo: this.sortLabel(this.browser.style.sortType),
        startIcon: menuIcon($r('sys.symbol.sort')), builder: this.sortMenu
      })
      MenuItem({
        content: $r('app.string.proxy_menu_layout'), labelInfo: this.layoutLabel(this.browser.style.layout),
        startIcon: menuIcon($r('sys.symbol.square_grid_2x2')), builder: this.gridMenu
      })
      MenuItem({
        content: $r('app.string.proxy_menu_size'), labelInfo: this.densityLabel(this.browser.style.cardType),
        startIcon: menuIcon($r('sys.symbol.textformat')), builder: this.cardMenu
      })
      MenuItem({
        content: $r('app.string.proxy_menu_icon_style'), labelInfo: this.iconLabel(this.browser.style.iconStyle),
        startIcon: menuIcon($r('sys.symbol.picture')), builder: this.iconMenu
      })
      MenuItem({
        content: $r('app.string.proxy_hide_timeout'), startIcon: menuIcon($r('sys.symbol.eye_slash')),
        symbolEndIcon: this.checkMark(this.browser.style.hideTimeoutProxies)
      })
        .accessibilitySelected(this.browser.style.hideTimeoutProxies)
        .onClick(() => this.toggleTimeout())
      if (this.hasActions()) {
        MenuItemGroup() {
          if (!this.link.coreReady) {
            MenuItem({ content: $r('app.string.proxy_start_core') })
              .enabled(this.active && !this.link.coreStarting)
              .onClick(() => this.browser.startCore())
          }
          if (this.pinnedGroup() !== '') {
            MenuItem({ content: $r('app.string.proxy_clear_pin') })
              .enabled(this.active && (this.browser.online || this.browser.offlineWritable))
              .onClick(() => this.browser.clearPin(this.pinnedGroup()))
          }
          if (this.browser.loadError || this.browser.preferenceError) {
            MenuItem({ content: $r('app.string.proxy_retry') })
              .onClick((): void => {
                if (this.browser.preferenceError) {
                  this.browser.retryPreferences();
                }
                if (this.browser.loadError) {
                  this.browser.refresh();
                }
              })
          }
        }
      }
    }
    .font({ size: 15, weight: FontWeight.Normal })
    .width(MENU_WIDTH)
    .radius(MENU_RADIUS)
    .subMenuExpandingMode(SubMenuExpandingMode.STACK_EXPAND)
  }

  @Builder
  private titleText() {
    Text($r('app.string.tab_proxies'))
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(TAB_TITLE_SIZE)
      .lineHeight(TAB_TITLE_LINE_HEIGHT)
      .fontWeight(600)
      .fontColor($r('sys.color.font_primary'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  private matchCount(): number {
    if (this.browser.query.trim() === '') {
      return -1;
    }
    let count = 0;
    this.browser.groups.forEach((group: ProxyGroupView): void => { count += group.nodes.length; });
    return count;
  }

  build() {
    Row({ space: HEADER_GAP }) {
      // 搜索圆键原地向左伸展成搜索框，盖住标题；标题栏高度和下面的列表都不动。
      HeaderSearch({
        title: (): void => this.titleText(),
        open: this.searching,
        query: this.browser.query,
        placeholder: $r('app.string.proxy_search'),
        searchLabel: $r('app.string.proxy_search'),
        clearLabel: $r('app.string.header_search_clear'),
        closeLabel: $r('app.string.header_search_close'),
        matchCount: this.matchCount(),
        motionEnabled: this.motionEnabled,
        onOpen: (): void => this.onSearch(true),
        onClose: (): void => this.onSearch(false),
        onQuery: (query: string): void => this.browser.setQuery(query)
      })
        .layoutWeight(1)
      Button({ type: ButtonType.Circle }) {
        AppGlyph({ name: 'more', iconSize: HEADER_ICON_SIZE })
      }
      .attributeModifier(HEADER_ACTION)
      .systemMaterial(this.appStyle.headerMaterial())
      .accessibilityText($r('app.string.proxy_style'))
      .opacity(this.menuShown ? 0 : 1)
      .scale(this.menuShown ? { x: 0.85, y: 0.85 } : { x: 1, y: 1 })
      .bindMenu(this.styleMenu, {
        placement: Placement.BottomRight,
        targetSpace: LengthMetrics.vp(0),
        offset: { x: 0, y: MENU_OFFSET_Y },
        transition: this.motionEnabled ? MENU_TRANSITION : TransitionEffect.IDENTITY,
        onWillAppear: (): void => this.markMenu(true),
        onWillDisappear: (): void => this.markMenu(false)
      })
    }
    .width('100%')
    .height(TAB_HEADER_HEIGHT)
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
  }
}
