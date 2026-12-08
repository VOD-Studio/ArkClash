import { AppearanceState, appAppearance } from './AppearanceState';
import { BOLD_ICONS, BoldIconDef } from './BoldIconData';

export interface IconStyle {
  base: number;   // 线性描边与实心里普通描边的粗细
  fillStroke: number; // 实心填充图层额外的描边
  ring: number;   // 实心里 ring / thick 图层的描边
  cut: number;    // 挖空线条的粗细
  gradient: string[] | undefined; // 渐变色（从左上到右下），没有则用传入的颜色
  filled: boolean; // 平时就用实心形态（圆润实心 / 通透玻璃 / 手绘贴纸）
}

// 各图标集的参数，数值来自设计稿「全套」各页的样式表。
const STYLES: Record<string, IconStyle> = {
  'line': { base: 1.5, fillStroke: 1.5, ring: 2.1, cut: 1.5, gradient: undefined, filled: false },
  'solid': { base: 2, fillStroke: 1.6, ring: 2.3, cut: 1.8, gradient: undefined, filled: true },
  'bold': { base: 2.2, fillStroke: 2.2, ring: 2.7, cut: 2, gradient: undefined, filled: false },
  'flow': { base: 1.6, fillStroke: 1.6, ring: 2.1, cut: 1.6, gradient: ['#18C8F0', '#0A4FE6'], filled: false },
  'glass': { base: 1.7, fillStroke: 1.7, ring: 2.3, cut: 1.6, gradient: ['#7CC8FF', '#3784FF', '#0A52E8'], filled: true },
  'sticker': { base: 2, fillStroke: 1.9, ring: 2.2, cut: 1.9, gradient: undefined, filled: true }
};
export const STICKER_INK: string = '#1F2633';
export const STICKER_EDGE: string = '#DCE1E8';
const CUT_WIDE: number = 4.6;

const TOKEN = new RegExp('([MmLlHhVvCcSsQqTtAaZz])|(-?\\d*\\.?\\d+)', 'g');

// 路径指令按像素绘制：把 24×24 坐标里的长度整体乘 scale。圆弧的旋转角和两个标志位保持原值。
function scalePath(d: string, scale: number): string {
  let out = '';
  let command = '';
  let index = 0;
  TOKEN.lastIndex = 0;
  let match: RegExpExecArray | null = TOKEN.exec(d);
  while (match !== null) {
    if (match[1] !== undefined) {
      command = match[1];
      index = 0;
      out += command;
    } else {
      const value = parseFloat(match[2]);
      const arcFlag = command.toLowerCase() === 'a' && (index % 7 === 2 || index % 7 === 3 || index % 7 === 4);
      out += (arcFlag ? `${value}` : `${Math.round(value * scale * 100) / 100}`) + ' ';
      index++;
    }
    match = TOKEN.exec(d);
  }
  return out;
}

// 设计稿「粗线圆润」图标：24×24 坐标系，描边 2.2、圆头圆角；实心态用挖空图层做出内部细节。
// 挖空靠离屏合成里的 DST_OUT，所以在任何底色上都是透出，不依赖背景色。
// 设计稿图标集：24×24 坐标系，圆头圆角；实心态用挖空图层做出内部细节。
// 挖空靠离屏合成里的 DST_OUT，所以在任何底色上都是透出，不依赖背景色。
// 流光 / 玻璃两套是渐变色，用 SRC_IN 把渐变铺在图形上，不再跟随传入的颜色。
@ComponentV2
export struct AppIcon {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param name: string = 'search';
  @Param iconSize: number = 24;
  @Param iconColor: ResourceColor = $r('sys.color.icon_primary');
  @Param solid: boolean = false;
  // 空表示用设置里选的图标集。
  @Param iconSet: string = '';

  @Computed
  get style(): IconStyle {
    const key = this.iconSet !== '' ? this.iconSet : this.appStyle.config.iconSet;
    return STYLES[key] ?? STYLES['bold'];
  }

  @Computed
  get layers(): string[][] {
    const def: BoldIconDef | undefined = BOLD_ICONS[this.name];
    if (def === undefined) { return []; }
    // 线性态没有挖空，cutw 本来就隐藏。
    return this.isSolid() ? def.f : def.l.filter((layer: string[]): boolean => layer[0] !== 'cutw');
  }

  // 圆润实心 / 通透玻璃 / 手绘贴纸平时就是实心；其余套只在选中时换实心。
  private isSolid(): boolean {
    return this.solid || this.style.filled;
  }

  @Computed
  get def(): BoldIconDef | undefined {
    return BOLD_ICONS[this.name];
  }

  private sticker(): boolean {
    return (this.iconSet !== '' ? this.iconSet : this.appStyle.config.iconSet) === 'sticker';
  }

  private strokeOf(kind: string): number {
    const style = this.style;
    if (kind === 'dot' || kind === 'cutdot') { return 0; }
    if (kind === 'cut') { return style.cut; }
    if (kind === 'cutw') { return CUT_WIDE; }
    if (kind === 'fill' || kind === 'cutfill') { return style.fillStroke; }
    return this.isSolid() && (kind === 'ring' || kind === 'thick') ? style.ring : style.base;
  }

  private filled(kind: string): boolean {
    return kind === 'fill' || kind === 'dot' || kind === 'cutdot' || kind === 'cutfill';
  }

  private isCut(kind: string): boolean {
    return kind.startsWith('cut');
  }

  // 渐变图标先用不透明黑色画形状，最后由渐变层覆盖。
  private ink(): ResourceColor {
    return this.style.gradient === undefined ? this.iconColor : Color.Black;
  }

  private gradientStops(): Array<[ResourceColor, number]> {
    const colors = this.style.gradient ?? [];
    return colors.map((color: string, index: number): [ResourceColor, number] =>
      [color, colors.length === 1 ? 0 : index / (colors.length - 1)]);
  }

  @Builder
  Layer(layer: string[]) {
    Path()
      .width(this.iconSize)
      .height(this.iconSize)
      .commands(scalePath(layer[1], this.px() / 24))
      .fill(this.filled(layer[0]) ? this.ink() : Color.Transparent)
      .stroke(this.strokeOf(layer[0]) > 0 ? this.ink() : Color.Transparent)
      .strokeWidth(this.strokeOf(layer[0]) * this.iconSize / 24)
      .strokeLineCap(LineCapStyle.Round)
      .strokeLineJoin(LineJoinStyle.Round)
      .blendMode(this.isCut(layer[0]) ? BlendMode.DST_OUT : BlendMode.SRC_OVER)
  }

  // 图标边长对应的像素数。
  private px(): number {
    return this.getUIContext().vp2px(this.iconSize);
  }

  // 贴纸图层：kind 决定填充 / 描边，color 为空表示不画。
  @Builder
  StickerLayer(layer: string[], fillColor: ResourceColor, strokeColor: ResourceColor, strokeWidth: number,
    shift: number, atop: boolean) {
    Path()
      .width(this.iconSize)
      .height(this.iconSize)
      .commands(scalePath(layer[1], this.px() / 24))
      .fill(fillColor)
      .stroke(strokeColor)
      .strokeWidth(strokeWidth * this.iconSize / 24)
      .strokeLineCap(LineCapStyle.Round)
      .strokeLineJoin(LineJoinStyle.Round)
      .translate({ x: shift * this.iconSize / 24, y: shift * this.iconSize / 24 })
      .blendMode(atop ? BlendMode.SRC_ATOP : BlendMode.SRC_OVER)
  }

  private shapeKind(kind: string): boolean {
    return kind === 'fill' || kind === 'ring' || kind === 'thick' || kind === 'stroke' || kind === 'cutfill' || kind === 'dot';
  }

  // 手绘贴纸：灰边、白边、深色描边加阴影色底，再叠一层偏移的主色做出立体感。
  // 原稿用位移滤镜做的手抖线条这里没有，边缘是干净的。
  @Builder
  StickerBody(def: BoldIconDef) {
    Stack() {
      ForEach(def.f.filter((layer: string[]): boolean => this.shapeKind(layer[0])), (layer: string[], index: number) => {
        this.StickerLayer(layer, STICKER_EDGE, STICKER_EDGE, 6.6, 0, false)
      }, (layer: string[], index: number): string => `e${index}`)
      ForEach(def.f.filter((layer: string[]): boolean => this.shapeKind(layer[0])), (layer: string[], index: number) => {
        this.StickerLayer(layer, Color.White, Color.White, 5.2, 0, false)
      }, (layer: string[], index: number): string => `w${index}`)
      Stack() {
        ForEach(def.f.filter((layer: string[]): boolean => layer[0] !== 'cut' && layer[0] !== 'cutdot' && layer[0] !== 'cutw'),
          (layer: string[], index: number) => {
          this.StickerLayer(layer, layer[0] === 'cutfill' ? Color.White : ((layer[0] === 'fill' || layer[0] === 'ring') ? def.sh : Color.Transparent),
            STICKER_INK, layer[0] === 'thick' ? 2.2 : 1.9, 0, false)
        }, (layer: string[], index: number): string => `b${index}`)
        ForEach(def.f.filter((layer: string[]): boolean => layer[0] === 'fill' || layer[0] === 'ring'), (layer: string[], index: number) => {
          this.StickerLayer(layer, def.c, Color.Transparent, 0, -1.3, true)
        }, (layer: string[], index: number): string => `c${index}`)
      }
      .width(this.iconSize)
      .height(this.iconSize)
      .blendMode(BlendMode.SRC_OVER, BlendApplyType.OFFSCREEN)
      ForEach(def.f, (layer: string[], index: number) => {
        this.StickerLayer(layer, layer[0] === 'cutdot' ? STICKER_INK : (layer[0] === 'cutfill' ? Color.White : Color.Transparent),
          layer[0] === 'dot' || layer[0] === 'cutdot' ? Color.Transparent : STICKER_INK,
          layer[0] === 'thick' ? 2.2 : (layer[0] === 'cut' ? 1.9 : 1.9), 0, false)
      }, (layer: string[], index: number): string => `o${index}`)
    }
    .width(this.iconSize)
    .height(this.iconSize)
    .rotate({ angle: def.rot })
    .shadow({ radius: 1.6, color: '#42141E3C', offsetY: 1.5 })
  }

  build() {
    if (this.sticker() && this.def !== undefined) {
      this.StickerBody(this.def)
    } else {
      this.GlyphBody()
    }
  }

  @Builder
  GlyphBody() {
    Stack() {
      ForEach(this.layers, (layer: string[], index: number) => {
        this.Layer(layer)
      }, (layer: string[], index: number): string => `${index}:${layer[0]}`)
      if (this.style.gradient !== undefined) {
        Column()
          .width(this.iconSize)
          .height(this.iconSize)
          .linearGradient({ angle: 135, colors: this.gradientStops() })
          .blendMode(BlendMode.SRC_IN)
      }
    }
    .width(this.iconSize)
    .height(this.iconSize)
    .blendMode(BlendMode.SRC_OVER, BlendApplyType.OFFSCREEN)
  }
}

export function iconStyleOf(set: string): IconStyle {
  return STYLES[set] ?? STYLES['bold'];
}
