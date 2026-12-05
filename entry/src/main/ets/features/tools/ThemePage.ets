import { AppearanceColorStyle, appearanceHex } from '../../components/AppearancePalette';
import {
  AppearanceGlass, AppearanceMode, AppearanceSettings, AppearanceState, appAppearance
} from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { DestinationTitle } from '../../components/DestinationTitle';
import { ScrollDestination } from '../../components/ScrollDestination';
import { uiResourceText } from '../../components/ResourceText';
import { PAGE_GUTTER } from '../../components/Theme';
import { SettingsSection } from './SettingsSection';
import { ThemeFonts } from './ThemeFonts';
import { SymbolIcon } from '../../components/SymbolIcon';

// 设计稿的 6 个主题色：系统蓝、青、紫、橙、玫红、石板。
const THEME_SEEDS: number[] = [0xFF0A59F7, 0xFF0F8A6B, 0xFF7A4CD9, 0xFFE0620F, 0xFFC2185B, 0xFF5F6B7A];

const MODE_OPTIONS: CapsuleSegOption[] = [
  { key: 'system', label: $r('app.string.theme_system') },
  { key: 'light', label: $r('app.string.theme_light') },
  { key: 'dark', label: $r('app.string.theme_dark') }
];

const DARK_BG_OPTIONS: CapsuleSegOption[] = [
  { key: 'standard', label: $r('app.string.theme_standard') },
  { key: 'pureBlack', label: $r('app.string.theme_pure_black') }
];

const STYLE_OPTIONS: CapsuleSegOption[] = [
  { key: 'vivid', label: $r('app.string.theme_vivid') },
  { key: 'tinted', label: $r('app.string.theme_tinted') },
  { key: 'soft', label: $r('app.string.theme_soft') },
  { key: 'monochrome', label: $r('app.string.theme_monochrome') }
];

const STYLE_KEYS: AppearanceColorStyle[] = ['vivid', 'tinted', 'soft', 'monochrome'];

const NAV_OPTIONS: CapsuleSegOption[] = [
  { key: 'floating', label: $r('app.string.theme_floating') },
  { key: 'docked', label: $r('app.string.theme_docked') }
];

const SCALE_OPTIONS: CapsuleSegOption[] = [
  { key: 'small', label: $r('app.string.theme_scale_small') },
  { key: 'standard', label: $r('app.string.theme_standard') },
  { key: 'large', label: $r('app.string.theme_scale_large') }
];

const GLASS_OPTIONS: CapsuleSegOption[] = [
  { key: 'none', label: $r('app.string.theme_none') },
  { key: 'on', label: $r('app.string.theme_ultra') }
];

@ComponentV2
export struct ThemePage {
  @Param reduceMotion: boolean = true;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private fontsOpen: boolean = false;
  private shown: boolean = false;

  @Computed
  get displayedScale(): number {
    const scale = this.appStyle.config.customScale ? this.appStyle.config.scale : this.appStyle.systemScale;
    return Math.min(1.75, scale);
  }

  private modeIndex(): number {
    const mode = this.appStyle.config.mode;
    return mode === 'light' ? 1 : (mode === 'dark' ? 2 : 0);
  }

  private styleIndex(): number {
    const idx = STYLE_KEYS.indexOf(this.appStyle.config.style);
    return idx >= 0 ? idx : 0;
  }

  // 文字大小三档：按当前生效的缩放归到小 / 标准 / 大。
  private scaleIndex(): number {
    const scale = this.displayedScale;
    return scale <= 0.92 ? 0 : (scale >= 1.1 ? 2 : 1);
  }

  private async change(update: (config: AppearanceSettings) => void): Promise<void> {
    try {
      await this.appStyle.save(update);
    } catch (_error) {
      if (this.shown) {
        this.getUIContext().getPromptAction().showToast({ message: $r('app.string.theme_save_failed') });
      }
    }
  }

  private selectScale(index: number): void {
    const preset = index === 0 ? 0.85 : (index === 2 ? 1.15 : 1.0);
    this.change((config: AppearanceSettings): void => {
      config.customScale = true;
      config.scale = preset;
    });
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.tools_theme') })
  }

  @Builder
  Rule() {
    Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
  }

  // 预览卡：主题色方块、一句示例文字和两根进度条，字号跟着文字大小走。
  @Builder
  PreviewCard() {
    Row({ space: 12 }) {
      Column()
        .width(44)
        .height(44)
        .borderRadius(12)
        .backgroundColor(this.appStyle.palette.brand)
      Column({ space: 6 }) {
        Text($r('app.string.theme_text_sample'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(`${16 * this.displayedScale}vp`)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 6 }) {
          Column().width(64).height(4).borderRadius(2).backgroundColor(this.appStyle.palette.brand)
          Column().width(40).height(4).borderRadius(2).backgroundColor(this.appStyle.palette.track)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(16)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(16)
  }

  @Builder
  SegmentRow(label: Resource, options: CapsuleSegOption[], selected: number, onSelect: (idx: number) => void) {
    Column({ space: 10 }) {
      Text(label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
      CapsuleSeg({
        options: options,
        selectedIndex: selected,
        reduceMotion: this.reduceMotion,
        onSelect: onSelect
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }

  @Builder
  AppearanceRows() {
    this.SegmentRow($r('app.string.theme_mode'), MODE_OPTIONS, this.modeIndex(), (index: number): void => {
      const modes: AppearanceMode[] = ['system', 'light', 'dark'];
      this.change((config: AppearanceSettings): void => { config.mode = modes[index] ?? 'system'; });
    })
    this.Rule()
    this.SegmentRow($r('app.string.theme_pure_black_mode'), DARK_BG_OPTIONS, this.appStyle.config.pureBlack ? 1 : 0,
      (index: number): void => {
        this.change((config: AppearanceSettings): void => { config.pureBlack = index === 1; });
      })
  }

  // 跟随系统（seed 为 0）时，系统蓝那一格视为选中。
  private swatchOn(seed: number): boolean {
    const current = this.appStyle.config.seed;
    return current === seed || (current === 0 && seed === THEME_SEEDS[0]);
  }

  @Builder
  Swatch(seed: number) {
    Stack() {
      if (this.swatchOn(seed)) {
        Circle().width(44).height(44).fill(Color.Transparent).stroke(seed).strokeWidth(2)
      }
      Circle().width(36).height(36).fill(seed)
    }
    .width(44)
    .height(44)
    .id(`theme-swatch-${appearanceHex(seed).slice(1)}`)
    .accessibilityText(appearanceHex(seed))
    .accessibilitySelected(this.swatchOn(seed))
    .animation(this.reduceMotion ? { duration: 0 } : { duration: 200, curve: Curve.EaseOut })
    .onClick((): void => { this.change((config: AppearanceSettings): void => { config.seed = seed; }); })
  }

  @Builder
  ColorRows() {
    Column({ space: 10 }) {
      Text($r('app.string.theme_color'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
      Row({ space: 4 }) {
        ForEach(THEME_SEEDS, (seed: number) => {
          this.Swatch(seed)
        }, (seed: number): string => `${seed}`)
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })

    this.Rule()
    this.SegmentRow($r('app.string.theme_color_style'), STYLE_OPTIONS, this.styleIndex(), (index: number): void => {
      const style = STYLE_KEYS[index] ?? 'vivid';
      this.change((config: AppearanceSettings): void => { config.style = style; });
    })
  }

  @Builder
  TypographyRows() {
    Row({ space: 12 }) {
      Text($r('app.string.theme_font'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontColor($r('sys.color.font_primary'))
        .layoutWeight(1)
      Text(this.appStyle.fontFamily || $r('app.string.theme_default'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(14)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      SymbolIcon({ symbol: $r('sys.symbol.chevron_right'), iconSize: 14, iconColor: $r('sys.color.icon_secondary') })
    }
    .width('100%')
    .height(56)
    .padding({ left: 16, right: 16 })
    .id('theme-font-open')
    .onClick((): void => { this.fontsOpen = true; })

    this.Rule()
    this.SegmentRow($r('app.string.theme_text_scale'), SCALE_OPTIONS, this.scaleIndex(),
      (index: number): void => { this.selectScale(index); })
  }

  @Builder
  InterfaceRows() {
    this.SegmentRow($r('app.string.theme_navigation'), NAV_OPTIONS, this.appStyle.floating ? 0 : 1,
      (index: number): void => {
        this.change((config: AppearanceSettings): void => { config.floating = index === 0; });
      })
    this.Rule()
    this.SegmentRow($r('app.string.theme_glass'), GLASS_OPTIONS, this.appStyle.glass === 'none' ? 0 : 1,
      (index: number): void => {
        const glass: AppearanceGlass = index === 0 ? 'none' : (this.appStyle.glass === 'ultra' ? 'ultra' : 'standard');
        this.change((config: AppearanceSettings): void => { config.glass = glass; });
      })
  }

  @Builder
  FontSheet() {
    ThemeFonts({ onChoose: (family: string): void => {
      this.change((config: AppearanceSettings): void => { config.font = family; });
    } })
  }

  build() {
    ScrollDestination({
      heading: (): void => this.HeaderTitle(),
      pageShown: (): void => { this.shown = true; },
      pageHidden: (): void => { this.shown = false; }
    }) {
      Scroll() {
        Column({ space: 16 }) {
          this.PreviewCard()
          SettingsSection({
            heading: $r('app.string.theme_section_appearance'),
            rows: (): void => this.AppearanceRows()
          })
          SettingsSection({
            heading: $r('app.string.theme_section_color'),
            rows: (): void => this.ColorRows()
          })
          SettingsSection({
            heading: $r('app.string.theme_section_text'),
            rows: (): void => this.TypographyRows()
          })
          SettingsSection({
            heading: $r('app.string.theme_section_interface'),
            rows: (): void => this.InterfaceRows()
          })
        }
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 16, bottom: 32 })
        .width('100%')
        .constraintSize({ maxWidth: 640 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .clipContent(ContentClipMode.SAFE_AREA)
      .bindSheet($$this.fontsOpen, this.FontSheet, {
        height: SheetSize.LARGE,
        preferType: SheetType.BOTTOM,
        showClose: true,
        title: { title: $r('app.string.theme_font') },
        systemMaterial: this.appStyle.sheetMaterial(),
        backgroundColor: this.appStyle.palette.pageBackground
      })
    }
  }
}
