import { LengthMetrics } from '@kit.ArkUI';
import {
  AppearanceColorStyle, appearanceHex, appearanceInk, DEFAULT_APPEARANCE_SEED
} from '../../components/AppearancePalette';
import {
  APPEARANCE_SWATCHES, AppearanceGlass, AppearanceMode, AppearanceMotion, AppearanceSettings,
  AppearanceState, appAppearance, TEXT_SCALE_MAX, TEXT_SCALE_MIN, TEXT_SCALE_STEP
} from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { DestinationTitle } from '../../components/DestinationTitle';
import { InlineExpand } from '../../components/InlineExpand';
import { ScrollDestination } from '../../components/ScrollDestination';
import { uiResourceText } from '../../components/ResourceText';
import { PAGE_GUTTER } from '../../components/Theme';
import { SettingsSection } from './SettingsSection';
import { ThemeColorEditor } from './ThemeColorEditor';
import { ThemeFonts } from './ThemeFonts';
import { ThemePreview } from './ThemePreview';

interface ThemeSwatchOptions {
  seed: number;
  fill: number;
}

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

const SCALE_PRESET_OPTIONS: CapsuleSegOption[] = [
  { key: 'system', label: $r('app.string.theme_system') },
  { key: 'small', label: $r('app.string.theme_scale_small') },
  { key: 'standard', label: $r('app.string.theme_standard') },
  { key: 'large', label: $r('app.string.theme_scale_large') }
];

const NAV_OPTIONS: CapsuleSegOption[] = [
  { key: 'floating', label: $r('app.string.theme_floating') },
  { key: 'docked', label: $r('app.string.theme_docked') }
];

const MOTION_OPTIONS: CapsuleSegOption[] = [
  { key: 'slide', label: $r('app.string.theme_slide') },
  { key: 'fade', label: $r('app.string.theme_fade') }
];

const GLASS_OPTIONS: CapsuleSegOption[] = [
  { key: 'none', label: $r('app.string.theme_none') },
  { key: 'standard', label: $r('app.string.theme_standard') },
  { key: 'ultra', label: $r('app.string.theme_ultra') }
];

const GLASS_KEYS: AppearanceGlass[] = ['none', 'standard', 'ultra'];

type ThemeSheet = 'color' | 'delete' | 'reset' | 'fonts';

@ComponentV2
export struct ThemePage {
  @Param reduceMotion: boolean = true;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private previewTab: number = 0;
  @Local private previewX: number = 0;
  @Local private previewOpacity: number = 1;
  @Local private sheetOpen: boolean = false;
  @Local private sheet: ThemeSheet = 'color';
  @Local private colorTarget: number = 0;
  @Local private colorInitial: number = DEFAULT_APPEARANCE_SEED;
  @Local private scaleDraft: number = 0;
  private scaleRevision: number = 0;
  private pending?: (config: AppearanceSettings) => void;
  private shown: boolean = false;

  @Computed
  get displayedScale(): number {
    if (this.appStyle.config.customScale && this.scaleDraft > 0) {
      return this.scaleDraft;
    }
    const scale = this.appStyle.config.customScale ? this.appStyle.config.scale : this.appStyle.systemScale;
    return Math.min(1.75, scale);
  }

  @Computed
  get defaultColors(): boolean {
    const config = this.appStyle.config;
    return config.seed === DEFAULT_APPEARANCE_SEED && config.style === 'vivid' &&
      config.swatches.length === APPEARANCE_SWATCHES.length &&
      config.swatches.every((seed: number, index: number): boolean => seed === APPEARANCE_SWATCHES[index]);
  }

  private modeIndex(): number {
    const mode = this.appStyle.config.mode;
    return mode === 'light' ? 1 : (mode === 'dark' ? 2 : 0);
  }

  private styleIndex(): number {
    const idx = STYLE_KEYS.indexOf(this.appStyle.config.style);
    return idx >= 0 ? idx : 0;
  }

  private glassIndex(): number {
    const idx = GLASS_KEYS.indexOf(this.appStyle.glass);
    return idx >= 0 ? idx : 1;
  }

  private scalePresetIndex(): number {
    if (!this.appStyle.config.customScale) {
      return 0;
    }
    const scale = this.displayedScale;
    if (scale <= 0.92) {
      return 1;
    }
    if (scale >= 1.1) {
      return 3;
    }
    return 2;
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

  private openSheet(sheet: ThemeSheet, seed: number = 0): void {
    this.pending = undefined;
    this.sheet = sheet;
    this.colorTarget = seed;
    this.colorInitial = seed || this.appStyle.seed;
    this.sheetOpen = true;
  }

  private saveColor(seed: number): void {
    const previous = this.colorTarget;
    this.pending = (config: AppearanceSettings): void => {
      const index = config.swatches.indexOf(previous);
      if (previous === 0) {
        if (!config.swatches.includes(seed)) { config.swatches.push(seed); }
        config.seed = seed;
      } else if (index >= 0 && seed !== previous) {
        if (config.swatches.includes(seed)) { config.swatches.splice(index, 1); }
        else { config.swatches[index] = seed; }
        if (config.seed === previous) { config.seed = seed; }
      }
    };
    this.sheetOpen = false;
  }

  private confirmColors(): void {
    const target = this.colorTarget;
    if (this.sheet === 'reset') {
      this.pending = (config: AppearanceSettings): void => {
        config.seed = DEFAULT_APPEARANCE_SEED;
        config.swatches = APPEARANCE_SWATCHES.slice();
        config.style = 'vivid';
      };
    } else {
      this.pending = (config: AppearanceSettings): void => {
        config.swatches = config.swatches.filter((seed: number): boolean => seed !== target);
        if (config.seed === target) {
          config.seed = config.swatches.includes(DEFAULT_APPEARANCE_SEED) ? DEFAULT_APPEARANCE_SEED : 0;
        }
      };
    }
    this.sheetOpen = false;
  }

  private finishSheet(): void {
    const pending = this.pending;
    this.pending = undefined;
    if (pending !== undefined) { this.change(pending); }
  }

  private preview(index: number, motion: AppearanceMotion = this.appStyle.motion): void {
    if (this.previewTab === index || this.reduceMotion) {
      this.previewTab = index;
      return;
    }
    const offset = index > this.previewTab ? 20 : -20;
    const ui = this.getUIContext();
    ui.animateTo({ duration: 0 }, () => {
      this.previewTab = index;
      this.previewOpacity = motion === 'fade' ? 0 : 1;
      this.previewX = motion === 'slide' ? offset : 0;
    });
    ui.animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
      this.previewOpacity = 1;
      this.previewX = 0;
    });
  }

  private selectScalePreset(index: number): void {
    this.scaleDraft = 0;
    if (index === 0) {
      this.change((config: AppearanceSettings): void => { config.customScale = false; });
      return;
    }
    const presetScale = index === 1 ? 0.85 : (index === 3 ? 1.15 : 1.0);
    this.change((config: AppearanceSettings): void => {
      config.customScale = true;
      config.scale = presetScale;
    });
  }

  private changeScale(value: number, mode: SliderChangeMode): void {
    const revision = ++this.scaleRevision;
    const scale = value / 100;
    this.scaleDraft = scale;
    if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
      this.change((config: AppearanceSettings): void => {
        config.customScale = true;
        config.scale = scale;
      }).then((): void => {
        if (revision === this.scaleRevision) { this.scaleDraft = 0; }
      });
    }
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.tools_theme') })
  }

  @Builder
  Rule() {
    Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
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

  @Builder
  SwatchMenu(seed: number) {
    Menu() {
      MenuItem({ content: $r('app.string.theme_edit') }).onClick(() => this.openSheet('color', seed))
      MenuItem({ content: $r('app.string.theme_delete') }).onClick(() => this.openSheet('delete', seed))
    }
  }

  @Builder
  Swatch($$: ThemeSwatchOptions) {
    if ($$.seed === 0) {
      this.SwatchButton({ seed: $$.seed, fill: $$.fill })
    } else {
      Row() {
        this.SwatchButton({ seed: $$.seed, fill: $$.fill })
      }
      .bindContextMenu(this.SwatchMenu($$.seed), ResponseType.LongPress)
    }
  }

  @Builder
  SwatchButton($$: ThemeSwatchOptions) {
    Button({ type: ButtonType.Circle }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle().width(32).height(32).fill($$.fill)
          .stroke(this.appStyle.palette.divider).strokeWidth(1)
        if (this.appStyle.config.seed === $$.seed) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([appearanceInk($$.fill)])
        } else if ($$.seed === 0) {
          Text('A').fontSize(15).fontWeight(600).fontColor(appearanceInk($$.fill))
        }
      }
      .width(36).height(36)
    }
    .width(44).height(44).padding(0).buttonStyle(ButtonStyleMode.NORMAL).backgroundColor(Color.Transparent)
    .border({ width: 2, color: this.appStyle.config.seed === $$.seed ? $$.fill : Color.Transparent })
    .id($$.seed === 0 ? 'theme-swatch-system' : `theme-swatch-${appearanceHex($$.seed).slice(1)}`)
    .accessibilityText($$.seed === 0 ? uiResourceText(this.getUIContext(), $r('app.string.theme_system')) :
      appearanceHex($$.seed))
    .accessibilitySelected(this.appStyle.config.seed === $$.seed)
    .onClick(() => this.change((config: AppearanceSettings) => { config.seed = $$.seed; }))
  }

  @Builder
  ColorRows() {
    Column({ space: 10 }) {
      Row() {
        Text($r('app.string.theme_color'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
        if (!this.defaultColors) {
          Button($r('app.string.theme_reset'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .height(28)
            .padding({ left: 8, right: 8 })
            .buttonStyle(ButtonStyleMode.TEXTUAL)
            .fontColor(this.appStyle.palette.brand)
            .onClick((): void => this.openSheet('reset'))
        }
      }
      .width('100%')

      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        this.Swatch({ seed: 0, fill: this.appStyle.systemSeed })
        ForEach(this.appStyle.config.swatches, (seed: number) => {
          this.Swatch({ seed: seed, fill: seed })
        }, (seed: number): string => `${seed}`)
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.plus')).fontSize(18).fontColor([this.appStyle.palette.brand])
        }
        .width(44).height(44).padding(0).buttonStyle(ButtonStyleMode.NORMAL)
        .backgroundColor(this.appStyle.palette.tileBackground)
        .id('theme-color-add')
        .accessibilityText(uiResourceText(this.getUIContext(), $r('app.string.theme_add_color')))
        .onClick(() => this.openSheet('color'))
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
  CustomScaleSlider() {
    Column({ space: 8 }) {
      Row({ space: 12 }) {
        Text($r('app.string.theme_text_sample'))
          .fontSize(`${17 * this.displayedScale}vp`)
          .fontFamily(this.appStyle.fontFamily)
          .layoutWeight(1)
          .fontColor($r('sys.color.font_primary'))
        Text(`${Math.round(this.displayedScale * 100)}%`)
          .fontSize('14vp')
          .fontFamily(this.appStyle.fontFamily)
          .fontFeature('"tnum" on')
          .fontColor(this.appStyle.palette.brand)
      }
      .width('100%')
      Slider({
        value: Math.round(Math.max(TEXT_SCALE_MIN, Math.min(TEXT_SCALE_MAX, this.displayedScale)) * 100),
        min: TEXT_SCALE_MIN * 100,
        max: TEXT_SCALE_MAX * 100,
        step: TEXT_SCALE_STEP * 100
      })
        .width('100%')
        .selectedColor(this.appStyle.palette.brand)
        .blockColor(this.appStyle.palette.brand)
        .accessibilityText(uiResourceText(this.getUIContext(), $r('app.string.theme_text_scale')))
        .id('theme-text-scale')
        .onChange((value: number, mode: SliderChangeMode): void => this.changeScale(value, mode))
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 14 })
  }

  @Builder
  TypographyRows() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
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
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([$r('sys.color.icon_secondary')])
      }
      .width('100%')
      .constraintSize({ minHeight: 56 })
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(0)
    .borderRadius(0)
    .backgroundColor(Color.Transparent)
    .id('theme-font-open')
    .onClick((): void => this.openSheet('fonts'))

    this.Rule()
    this.SegmentRow($r('app.string.theme_text_scale'), SCALE_PRESET_OPTIONS, this.scalePresetIndex(),
      (index: number): void => { this.selectScalePreset(index); })
    InlineExpand({
      expanded: this.appStyle.config.customScale,
      reduceMotion: this.reduceMotion,
      content: (): void => this.CustomScaleSlider()
    })
  }

  @Builder
  InterfaceRows() {
    this.SegmentRow($r('app.string.theme_navigation'), NAV_OPTIONS, this.appStyle.floating ? 0 : 1,
      (index: number): void => {
        this.change((config: AppearanceSettings): void => { config.floating = index === 0; });
      })
    this.Rule()
    this.SegmentRow($r('app.string.theme_tab_motion'), MOTION_OPTIONS, this.appStyle.motion === 'slide' ? 0 : 1,
      (index: number): void => {
        const motion: AppearanceMotion = index === 0 ? 'slide' : 'fade';
        this.change((config: AppearanceSettings): void => { config.motion = motion; });
        this.preview((this.previewTab + 1) % 4, motion);
      })
    this.Rule()
    this.SegmentRow($r('app.string.theme_glass'), GLASS_OPTIONS, this.glassIndex(), (index: number): void => {
      const glass = GLASS_KEYS[index] ?? 'standard';
      this.change((config: AppearanceSettings): void => { config.glass = glass; });
    })
  }

  @Builder
  SheetBody() {
    if (this.sheet === 'color') {
      ThemeColorEditor({
        seed: this.colorInitial,
        pureBlack: this.appStyle.config.pureBlack,
        colorStyle: this.appStyle.config.style,
        onCancel: (): void => { this.sheetOpen = false; },
        onConfirm: (seed: number): void => this.saveColor(seed)
      })
    } else if (this.sheet === 'fonts') {
      ThemeFonts({ onChoose: (family: string): void => {
        this.change((config: AppearanceSettings): void => { config.font = family; });
      } })
    } else {
      Column({ space: 16 }) {
        Text(this.sheet === 'reset' ? $r('app.string.theme_reset_colors') : $r('app.string.theme_delete_color'))
          .fontSize(20).fontWeight(600).fontFamily(this.appStyle.fontFamily)
        if (this.sheet === 'delete') {
          Text(appearanceHex(this.colorTarget)).fontFamily(this.appStyle.fontFamily).fontSize(16)
        }
        Row({ space: 8 }) {
          Button($r('app.string.theme_cancel')).fontFamily(this.appStyle.fontFamily).layoutWeight(1)
            .constraintSize({ minHeight: 48 }).buttonStyle(ButtonStyleMode.NORMAL)
            .onClick((): void => { this.sheetOpen = false; })
          Button(this.sheet === 'reset' ? $r('app.string.theme_reset') : $r('app.string.theme_delete'))
            .fontFamily(this.appStyle.fontFamily).layoutWeight(1).constraintSize({ minHeight: 48 })
            .role(ButtonRole.ERROR).onClick((): void => this.confirmColors())
        }
        .width('100%')
      }
      .padding(24).width('100%')
    }
  }

  build() {
    ScrollDestination({
      heading: (): void => this.HeaderTitle(),
      pageShown: (): void => { this.shown = true; },
      pageHidden: (): void => { this.shown = false; }
    }) {
      Scroll() {
        Column({ space: 16 }) {
          ThemePreview({
            colors: this.appStyle.palette,
            floating: this.appStyle.floating,
            glass: this.appStyle.glass,
            compact: false,
            pageIndex: this.previewTab,
            onPreviewTab: (index: number): void => this.preview(index)
          })
            .translate({ x: this.previewX })
            .opacity(this.previewOpacity)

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
      .bindSheet($$this.sheetOpen, this.SheetBody, {
        height: this.sheet === 'color' || this.sheet === 'fonts' ? SheetSize.LARGE : SheetSize.FIT_CONTENT,
        preferType: SheetType.BOTTOM,
        showClose: this.sheet === 'fonts',
        title: this.sheet === 'fonts' ? { title: $r('app.string.theme_font') } : undefined,
        keyboardAvoidMode: SheetKeyboardAvoidMode.RESIZE_ONLY,
        systemMaterial: this.appStyle.sheetMaterial(),
        backgroundColor: this.sheet === 'fonts' ? this.appStyle.palette.pageBackground : this.appStyle.palette.cardBackground,
        onDisappear: (): void => this.finishSheet()
      })
    }
  }
}
