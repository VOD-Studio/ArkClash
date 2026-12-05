import { BOLD_ICONS, BoldIconDef } from './BoldIconData';

const LINE_WIDTH: number = 2.2;
const BOLD_WIDTH: number = 2.7;
const CUT_WIDTH: number = 2;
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
@ComponentV2
export struct AppIcon {
  @Param name: string = 'search';
  @Param iconSize: number = 24;
  @Param iconColor: ResourceColor = $r('sys.color.icon_primary');
  @Param solid: boolean = false;

  @Computed
  get layers(): string[][] {
    const def: BoldIconDef | undefined = BOLD_ICONS[this.name];
    if (def === undefined) { return []; }
    // 线性态没有挖空，cutw 本来就隐藏。
    return this.solid ? def.f : def.l.filter((layer: string[]): boolean => layer[0] !== 'cutw');
  }

  private strokeOf(kind: string): number {
    if (kind === 'dot' || kind === 'cutdot') { return 0; }
    if (kind === 'cut') { return CUT_WIDTH; }
    if (kind === 'cutw') { return CUT_WIDE; }
    return this.solid && (kind === 'ring' || kind === 'thick') ? BOLD_WIDTH : LINE_WIDTH;
  }

  private filled(kind: string): boolean {
    return kind === 'fill' || kind === 'dot' || kind === 'cutdot' || kind === 'cutfill';
  }

  private isCut(kind: string): boolean {
    return kind.startsWith('cut');
  }

  @Builder
  Layer(layer: string[]) {
    Path()
      .width(this.iconSize)
      .height(this.iconSize)
      .commands(scalePath(layer[1], this.px() / 24))
      .fill(this.filled(layer[0]) ? this.iconColor : Color.Transparent)
      .stroke(this.strokeOf(layer[0]) > 0 ? this.iconColor : Color.Transparent)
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
    }
    .width(this.iconSize)
    .height(this.iconSize)
    .blendMode(BlendMode.SRC_OVER, BlendApplyType.OFFSCREEN)
  }
}
