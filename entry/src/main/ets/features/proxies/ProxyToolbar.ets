import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { Connection, connection } from '../../client/Connection';
import { AppGlyph } from '../../components/AppGlyph';
import {
  HEADER_ACTION, HEADER_ACTION_SIZE, HEADER_GAP, HEADER_ICON_SIZE, PAGE_GUTTER, SHEET_HEADER_HEIGHT, TAB_HEADER_HEIGHT,
  TAB_TITLE_LINE_HEIGHT, TAB_TITLE_SIZE
} from '../../components/Theme';
import { ProxyBrowser } from './Proxies';
import { copyProxyStyle, ProxyDensity, ProxyIconStyle, ProxySort } from './ProxyLogic';
import { ProxyGroupView } from './ProxyView';

const MENU_WIDTH = 236;

@ComponentV2
export struct ProxyToolbar {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require browser: ProxyBrowser;
  @Param pickerMode: boolean = false;
  @Param active: boolean = true;
  @Param motionEnabled: boolean = false;
  @Param searching: boolean = false;
  @Event onSearch: (shown: boolean) => void = (_shown: boolean): void => {};
  @Local link: Connection = connection;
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

  // 菜单里的“取消首选”针对眼前这个组：代理页是展开着的那个，节点抽屉是当前页签。
  private pinnedGroup(): string {
    const group = this.browser.groups.find((candidate: ProxyGroupView): boolean => candidate.pinned !== '' &&
      (this.pickerMode ? candidate.name === this.browser.currentGroup : candidate.expanded));
    return group?.name ?? '';
  }

  private layoutLabel(density: ProxyDensity): ResourceStr {
    return density === 'compact' ? $r('app.string.proxy_layout_tight') : this.densityLabel(density);
  }

  @Builder
  private sortMenu() {
    Menu() {
      ForEach(this.sorts, (sort: ProxySort) => {
        MenuItem({ content: this.sortLabel(sort) })
          .selected(this.browser.style.sortType === sort)
          .selectIcon(true)
          .onClick(() => this.changeSort(sort))
      }, (sort: ProxySort): string => sort)
    }
    .font({ size: 15, weight: FontWeight.Normal })
  }

  @Builder
  private gridMenu() {
    Menu() {
      ForEach(this.densities, (density: ProxyDensity) => {
        MenuItem({ content: this.layoutLabel(density) })
          .selected(this.browser.style.layout === density)
          .selectIcon(true)
          .onClick(() => this.changeDensity(density, false))
      }, (density: ProxyDensity): string => density)
    }
    .font({ size: 15, weight: FontWeight.Normal })
  }

  @Builder
  private cardMenu() {
    Menu() {
      ForEach(this.densities, (density: ProxyDensity) => {
        MenuItem({ content: this.densityLabel(density) })
          .selected(this.browser.style.cardType === density)
          .selectIcon(true)
          .onClick(() => this.changeDensity(density, true))
      }, (density: ProxyDensity): string => density)
    }
    .font({ size: 15, weight: FontWeight.Normal })
  }

  @Builder
  private iconMenu() {
    Menu() {
      ForEach(this.icons, (icon: ProxyIconStyle) => {
        MenuItem({ content: this.iconLabel(icon) })
          .selected(this.browser.style.iconStyle === icon)
          .selectIcon(true)
          .onClick(() => this.changeIcon(icon))
      }, (icon: ProxyIconStyle): string => icon)
    }
    .font({ size: 15, weight: FontWeight.Normal })
  }

  @Builder
  private styleMenu() {
    Menu() {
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
      MenuItem({
        content: $r('app.string.proxy_sort'), labelInfo: this.sortLabel(this.browser.style.sortType),
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.sort')), builder: this.sortMenu
      })
      MenuItem({
        content: $r('app.string.proxy_menu_layout'), labelInfo: this.layoutLabel(this.browser.style.layout),
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.square_grid_2x2')), builder: this.gridMenu
      })
      MenuItem({
        content: $r('app.string.proxy_menu_size'), labelInfo: this.densityLabel(this.browser.style.cardType),
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.textformat')), builder: this.cardMenu
      })
      MenuItem({
        content: $r('app.string.proxy_menu_icon_style'), labelInfo: this.iconLabel(this.browser.style.iconStyle),
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.picture')), builder: this.iconMenu
      })
      MenuItem({ content: $r('app.string.proxy_hide_timeout'), symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.eye_slash')) })
        .selected(this.browser.style.hideTimeoutProxies)
        .selectIcon(true)
        .onClick(() => this.toggleTimeout())
    }
    .font({ size: 15, weight: FontWeight.Normal })
    .width(MENU_WIDTH)
    .subMenuExpandingMode(SubMenuExpandingMode.EMBEDDED_EXPAND)
  }

  @Builder
  private testAction() {
    Button({ type: ButtonType.Circle }) {
      if (this.browser.groups[this.browser.groupIndex]?.testing === true && this.active) {
        LoadingProgress()
          .width(HEADER_ICON_SIZE)
          .height(HEADER_ICON_SIZE)
          .color($r('sys.color.font_primary'))
          .enableLoading(this.active)
      } else {
        AppGlyph({ name: 'bolt', iconSize: HEADER_ICON_SIZE })
      }
    }
    .attributeModifier(HEADER_ACTION)
    .systemMaterial(this.appStyle.headerMaterial())
    .accessibilityText(this.link.coreReady ?
      $r('app.string.proxy_test_current_group') : $r('app.string.proxy_start_core'))
    .enabled(this.active && !this.link.coreStarting &&
      (!this.link.coreReady || !(this.browser.groups[this.browser.groupIndex]?.testing ?? false)))
    .onClick(() => {
      if (this.link.coreReady) {
        this.browser.test(this.browser.currentGroup);
      } else {
        this.browser.startCore();
      }
    })
  }

  build() {
    Row({ space: HEADER_GAP }) {
      if (this.pickerMode) {
        TextInput({ text: this.browser.query, placeholder: $r('app.string.proxy_search') })
          .fontFamily(this.appStyle.fontFamily)
          .layoutWeight(1)
          .height(44)
          .fontSize(17)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .borderRadius(22)
          .enterKeyType(EnterKeyType.Search)
          .onChange((query: string) => this.browser.setQuery(query))
        this.testAction()
      } else {
        Text($r('app.string.tab_proxies'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(TAB_TITLE_SIZE)
          .lineHeight(TAB_TITLE_LINE_HEIGHT)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.searching) {
          // 搜索打开时按钮换成品牌底，不叠系统材质。
          Button({ type: ButtonType.Circle }) {
            AppGlyph({ name: 'search', iconSize: HEADER_ICON_SIZE, iconColor: this.appStyle.palette.onBrand })
          }
          .width(HEADER_ACTION_SIZE)
          .height(HEADER_ACTION_SIZE)
          .padding(0)
          .backgroundColor(this.appStyle.palette.brand)
          .accessibilityText($r('app.string.proxy_search_close'))
          .onClick(() => this.onSearch(false))
        } else {
          Button({ type: ButtonType.Circle }) {
            AppGlyph({ name: 'search', iconSize: HEADER_ICON_SIZE })
          }
          .attributeModifier(HEADER_ACTION)
          .systemMaterial(this.appStyle.headerMaterial())
          .accessibilityText($r('app.string.proxy_search'))
          .onClick(() => this.onSearch(true))
        }
        Button({ type: ButtonType.Circle }) {
          AppGlyph({ name: 'more', iconSize: HEADER_ICON_SIZE })
        }
        .attributeModifier(HEADER_ACTION)
        .systemMaterial(this.appStyle.headerMaterial())
        .accessibilityText($r('app.string.proxy_style'))
        .bindMenu(this.styleMenu, {
          placement: Placement.BottomRight,
          transition: this.motionEnabled ? undefined : TransitionEffect.IDENTITY
        })
      }
    }
    .width('100%')
    .height(this.pickerMode ? SHEET_HEADER_HEIGHT : TAB_HEADER_HEIGHT)
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
  }
}
