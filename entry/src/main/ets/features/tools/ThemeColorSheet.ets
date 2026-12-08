import { appearanceHex } from '../../components/AppearancePalette';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { uiResourceText } from '../../components/ResourceText';

// 白字压在主题色上（按钮、选中态）至少要有的对比度，低于它不允许应用。
const MIN_CONTRAST = 3;
const HUE_STOPS: string[] = ['#FF0000', '#FFFF00', '#00FF00', '#00FFFF', '#0000FF', '#FF00FF', '#FF0000'];

export interface ColorHsv {
  hue: number;
  saturation: number;
  value: number;
}

/** HSV（色相 0–360，饱和度和明度 0–100）转 ARGB。 */
export function hsvToArgb(hue: number, saturation: number, value: number): number {
  const s = saturation / 100;
  const v = value / 100;
  const channel = (n: number): number => {
    const k = (n + hue / 60) % 6;
    return Math.round((v - v * s * Math.max(0, Math.min(k, 4 - k, 1))) * 255);
  };
  return (0xFF000000 | (channel(5) << 16) | (channel(3) << 8) | channel(1)) >>> 0;
}

export function argbToHsv(color: number): ColorHsv {
  const r = ((color >> 16) & 255) / 255;
  const g = ((color >> 8) & 255) / 255;
  const b = (color & 255) / 255;
  const max = Math.max(r, g, b);
  const delta = max - Math.min(r, g, b);
  let hue = 0;
  if (delta > 0) {
    hue = max === r ? ((g - b) / delta) % 6 : max === g ? (b - r) / delta + 2 : (r - g) / delta + 4;
    hue = Math.round(hue * 60);
    if (hue < 0) { hue += 360; }
  }
  return { hue: hue, saturation: Math.round(max > 0 ? delta / max * 100 : 0), value: Math.round(max * 100) };
}

function luminance(color: number): number {
  const linear = (shift: number): number => {
    const c = ((color >> shift) & 255) / 255;
    return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0);
}

/** 白字在这个颜色上的对比度。 */
export function whiteContrast(color: number): number {
  return 1.05 / (luminance(color) + 0.05);
}

function gradient(from: number, to: number): LinearGradient {
  const stops: ColorStop[] = [{ color: appearanceHex(from), offset: 0 }, { color: appearanceHex(to), offset: 1 }];
  return new LinearGradient(stops);
}

/** 一条带渐变轨道的滑杆：标签、滑杆、当前值。用独立组件承载，值变化才能随参数刷新。 */
@ComponentV2
struct ThemeColorSlider {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require label: ResourceStr;
  @Param max: number = 100;
  @Param current: number = 0;
  @Param @Require track: LinearGradient;
  @Param unit: string = '';
  @Event onChange: (value: number) => void = (_value: number): void => {};

  build() {
    Row({ space: 10 }) {
      Text(this.label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .width(56)
      Slider({ value: this.current, min: 0, max: this.max, step: 1, style: SliderStyle.OutSet })
        .layoutWeight(1)
        .trackThickness(8)
        .trackBorderRadius(4)
        .trackColor(this.track)
        .selectedColor(Color.Transparent)
        .blockColor(Color.White)
        .blockSize({ width: 24, height: 24 })
        .onChange((next: number): void => { this.onChange(Math.round(next)); })
      Text(`${this.current}${this.unit}`)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontFeature('"tnum" on')
        .fontColor($r('sys.color.font_tertiary'))
        .width(44)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .height(36)
  }
}

/**
 * 自定义主题色抽屉（设计稿「主题 · 自定义主题色」）：色块预览 + 色相 / 饱和度 / 明度三条滑杆 + 十六进制输入，
 * 点「应用」才生效，拖动时只改预览，不反复换主题。
 */
@ComponentV2
export struct ThemeColorSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param seed: number = 0xFF0A59F7;
  @Event onApply: (seed: number) => void = (_seed: number): void => {};
  @Local private hue: number = 0;
  @Local private saturation: number = 0;
  @Local private value: number = 0;
  // 当前颜色单独存：未动滑杆时保持传入的原值，不经 HSV 取整往返，否则预览和十六进制会差 1。
  @Local private current: number = 0;
  @Local private hexText: string = '';
  @Local private hexError: boolean = false;

  aboutToAppear(): void {
    this.current = (0xFF000000 | this.seed) >>> 0;
    const hsv = argbToHsv(this.seed);
    this.hue = hsv.hue;
    this.saturation = hsv.saturation;
    this.value = hsv.value;
    this.hexText = appearanceHex(this.seed);
  }

  private color(): number {
    return this.current;
  }

  private legible(): boolean {
    return whiteContrast(this.color()) >= MIN_CONTRAST;
  }

  private setFromSlider(): void {
    this.current = hsvToArgb(this.hue, this.saturation, this.value);
    this.hexText = appearanceHex(this.current);
    this.hexError = false;
  }

  private commitHex(text: string): void {
    let hex = text.trim().toUpperCase();
    if (!hex.startsWith('#')) { hex = '#' + hex; }
    if (!/^#[0-9A-F]{6}$/.test(hex)) {
      this.hexError = true;
      return;
    }
    this.current = (0xFF000000 | parseInt(hex.slice(1), 16)) >>> 0;
    const hsv = argbToHsv(this.current);
    this.hue = hsv.hue;
    this.saturation = hsv.saturation;
    this.value = hsv.value;
    this.hexText = hex;
    this.hexError = false;
  }

  private note(): string {
    const ratio = whiteContrast(this.color());
    return this.legible() ? `${uiResourceText(this.getUIContext(), $r('app.string.theme_custom_contrast'))} ${ratio.toFixed(1)}:1` :
      uiResourceText(this.getUIContext(), $r('app.string.theme_custom_too_light'));
  }

  build() {
    Column({ space: 12 }) {
      Column({ space: 2 }) {
        Text(appearanceHex(this.color()))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(22)
          .fontWeight(650)
          .fontFeature('"tnum" on')
          .fontColor(luminance(this.color()) > 0.5 ? '#FF14161B' : Color.White)
        Text(this.note())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12.5)
          .fontColor(luminance(this.color()) > 0.5 ? '#CC14161B' : '#D1FFFFFF')
      }
      .width('100%')
      .height(92)
      .padding({ left: 16, right: 16, bottom: 14 })
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.End)
      .borderRadius(22)
      .backgroundColor(this.color())
      .border({ width: 0.5, color: '#14000000', radius: 22 })

      ThemeColorSlider({ label: $r('app.string.theme_custom_hue'), max: 360, current: this.hue, track: this.hueTrack(), unit: '°',
        onChange: (next: number): void => { this.hue = next; this.setFromSlider(); } })
      ThemeColorSlider({ label: $r('app.string.theme_custom_saturation'), max: 100, current: this.saturation,
        track: gradient(hsvToArgb(this.hue, 0, this.value), hsvToArgb(this.hue, 100, this.value)), unit: '%',
        onChange: (next: number): void => { this.saturation = next; this.setFromSlider(); } })
      ThemeColorSlider({ label: $r('app.string.theme_custom_value'), max: 100, current: this.value,
        track: gradient(0xFF000000, hsvToArgb(this.hue, this.saturation, 100)), unit: '%',
        onChange: (next: number): void => { this.value = next; this.setFromSlider(); } })

      Column({ space: 6 }) {
        Text($r('app.string.theme_custom_hex'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
        TextInput({ text: this.hexText })
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontFeature('"tnum" on')
          .maxLength(7)
          .height(44)
          .borderRadius(14)
          .backgroundColor(this.appStyle.palette.track)
          .fontColor(this.hexError ? $r('app.color.status_error') : $r('sys.color.font_primary'))
          .onChange((text: string): void => { this.hexText = text; this.hexError = false; })
          .onSubmit((): void => { this.commitHex(this.hexText); })
          .onBlur((): void => { this.commitHex(this.hexText); })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .margin({ top: 4 })

      Button($r('app.string.theme_custom_apply'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontWeight(600)
        .width('100%')
        .height(48)
        .borderRadius(24)
        .backgroundColor(this.appStyle.palette.brand)
        .fontColor(this.appStyle.palette.onBrand)
        .opacity(this.legible() ? 1 : 0.4)
        .hitTestBehavior(this.legible() ? HitTestMode.Default : HitTestMode.None)
        .margin({ top: 8 })
        .onClick((): void => { this.onApply(this.color()); })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 24 })
  }

  private hueTrack(): LinearGradient {
    const stops: ColorStop[] = HUE_STOPS.map((color: string, index: number): ColorStop =>
      ({ color: color, offset: index / (HUE_STOPS.length - 1) }));
    return new LinearGradient(stops);
  }
}
