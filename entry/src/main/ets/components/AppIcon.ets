import { AppearanceState, appAppearance } from './AppearanceState';
import { BOLD_ICONS, BoldIconDef } from './BoldIconData';

interface IconStyle {
  base: number;   // 线性描边与实心里普通描边的粗细
  fillStroke: number; // 实心填充图层额外的描边
  ring: number;   // 实心里 ring / thick 图层的描边
  cut: number;    // 挖空线条的粗细
  gradient: string[] | undefined; // 渐变色（从左上到右下），没有则用传入的颜色
}

// 各图标集的参数，数值来自设计稿「全套」各页的样式表。
const STYLES: Record<string, IconStyle> = {
  'line': { base: 1.5, fillStroke: 1.5, ring: 2.1, cut: 1.5, gradient: undefined },
  'solid': { base: 2, fillStroke: 1.6, ring: 2.3, cut: 1.8, gradient: undefined },
  'bold': { base: 2.2, fillStroke: 2.2, ring: 2.7, cut: 2, gradient: undefined },
  'flow': { base: 1.6, fillStroke: 1.6, ring: 2.1, cut: 1.6, gradient: ['#18C8F0', '#0A4FE6'] },
  'glass': { base: 1.7, fillStroke: 1.7, ring: 2.3, cut: 1.6, gradient: ['#7CC8FF', '#3784FF', '#0A52E8'] }
};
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
    return this.solid ? def.f : def.l.filter((layer: string[]): boolean => layer[0] !== 'cutw');
  }

  private strokeOf(kind: string): number {
    const style = this.style;
    if (kind === 'dot' || kind === 'cutdot') { return 0; }
    if (kind === 'cut') { return style.cut; }
    if (kind === 'cutw') { return CUT_WIDE; }
    if (kind === 'fill' || kind === 'cutfill') { return style.fillStroke; }
    return this.solid && (kind === 'ring' || kind === 'thick') ? style.ring : style.base;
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

  build() {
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
