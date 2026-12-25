import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { MemoryTrendPoint } from '../../client/Stats';

const CHART_HEIGHT = 96;
const PAD_LEFT = 4;
const PAD_RIGHT = 10;
const PAD_TOP = 10;
const PAD_BOTTOM = 10;
const MIN_SPAN_BYTES = 5 * 1024 * 1024;
const OUTER_GLOW_SIZE = 18;
const INNER_GLOW_SIZE = 11;
const DOT_SIZE = 6;

interface TrendPlotPoint {
  x: number;
  y: number;
}

/** Fritsch-Carlson 单调三次样条：平滑连接采样点且不在拐点产生过冲。 */
function monotoneCurveCommands(points: TrendPlotPoint[]): string {
  const n = points.length;
  if (n === 0) {
    return '';
  }
  if (n === 1) {
    return `M${points[0].x.toFixed(1)} ${points[0].y.toFixed(1)}`;
  }
  if (n === 2) {
    return `M${points[0].x.toFixed(1)} ${points[0].y.toFixed(1)} ` +
      `L${points[1].x.toFixed(1)} ${points[1].y.toFixed(1)}`;
  }
  const dx: number[] = new Array<number>(n - 1).fill(0);
  const slopes: number[] = new Array<number>(n - 1).fill(0);
  for (let i = 0; i < n - 1; i++) {
    dx[i] = Math.max(0.001, points[i + 1].x - points[i].x);
    slopes[i] = (points[i + 1].y - points[i].y) / dx[i];
  }
  const tangents: number[] = new Array<number>(n).fill(0);
  tangents[0] = slopes[0];
  tangents[n - 1] = slopes[n - 2];
  for (let i = 1; i < n - 1; i++) {
    if (slopes[i - 1] * slopes[i] <= 0) {
      tangents[i] = 0;
    } else {
      tangents[i] = (slopes[i - 1] + slopes[i]) / 2;
    }
  }
  for (let i = 0; i < n - 1; i++) {
    if (Math.abs(slopes[i]) < 0.0001) {
      tangents[i] = 0;
      tangents[i + 1] = 0;
      continue;
    }
    const alpha = tangents[i] / slopes[i];
    const beta = tangents[i + 1] / slopes[i];
    const norm = Math.hypot(alpha, beta);
    if (norm > 3) {
      const factor = 3 / norm;
      tangents[i] = factor * alpha * slopes[i];
      tangents[i + 1] = factor * beta * slopes[i];
    }
  }
  const commands: string[] = [`M${points[0].x.toFixed(1)} ${points[0].y.toFixed(1)}`];
  for (let i = 0; i < n - 1; i++) {
    const step = dx[i] / 3;
    const c1x = points[i].x + step;
    const c1y = points[i].y + tangents[i] * step;
    const c2x = points[i + 1].x - step;
    const c2y = points[i + 1].y - tangents[i + 1] * step;
    commands.push(`C${c1x.toFixed(1)} ${c1y.toFixed(1)} ${c2x.toFixed(1)} ${c2y.toFixed(1)} ` +
      `${points[i + 1].x.toFixed(1)} ${points[i + 1].y.toFixed(1)}`);
  }
  return commands.join(' ');
}

/** 内存详情抽屉顶部的实时趋势折线图：自适应纵轴（最小跨度 5 MiB），带末点参考虚线与光晕点。 */
@ComponentV2
export struct DashboardMemoryTrend {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param points: MemoryTrendPoint[] = [];
  @Param spanMs: number = 0;
  @Param lineColor: ResourceColor = Color.Transparent;
  @Local private plotWidth: number = 0;
  @Local private lineCommands: string = '';
  @Local private areaCommands: string = '';
  @Local private guideCommands: string = '';
  @Local private hasData: boolean = false;
  @Local private latestX: number = 0;
  @Local private latestY: number = CHART_HEIGHT / 2;
  private density: number = 0;

  aboutToAppear(): void {
    this.density = this.getUIContext().vp2px(1);
    this.rebuild();
  }

  @Monitor('points', 'plotWidth')
  rebuild(): void {
    if (this.plotWidth <= PAD_LEFT + PAD_RIGHT) {
      this.lineCommands = '';
      this.areaCommands = '';
      this.guideCommands = '';
      this.hasData = false;
      return;
    }
    const density = this.density > 0 ? this.density : this.getUIContext().vp2px(1);
    this.density = density;
    const leftVp = PAD_LEFT;
    const rightVp = this.plotWidth - PAD_RIGHT;
    const topVp = PAD_TOP;
    const bottomVp = CHART_HEIGHT - PAD_BOTTOM;
    const usableW = Math.max(1, rightVp - leftVp);
    const usableH = Math.max(1, bottomVp - topVp);

    if (this.points.length === 0) {
      const midVp = topVp + usableH / 2;
      const midPx = (midVp * density).toFixed(1);
      const leftPx = (leftVp * density).toFixed(1);
      const rightPx = (rightVp * density).toFixed(1);
      this.hasData = false;
      this.lineCommands = `M${leftPx} ${midPx} L${rightPx} ${midPx}`;
      this.areaCommands = '';
      this.guideCommands = `M${leftPx} ${midPx} L${rightPx} ${midPx}`;
      this.latestX = rightVp;
      this.latestY = midVp;
      return;
    }

    let low = this.points[0].totalBytes;
    let high = low;
    for (let i = 1; i < this.points.length; i++) {
      const bytes = this.points[i].totalBytes;
      if (bytes < low) { low = bytes; }
      if (bytes > high) { high = bytes; }
    }
    const span = Math.max(MIN_SPAN_BYTES, (high - low) * 1.25);
    const rangeBottom = Math.max(0, (low + high - span) / 2);
    const rangeTop = rangeBottom + span;
    const effectiveSpan = Math.max(1, rangeTop - rangeBottom);

    // 少于 2 个样本时在左端补一个同值辅助点，呈现平滑基线而非孤点。
    const plottedVp: TrendPlotPoint[] = [];
    if (this.points.length === 1) {
      const yVp = topVp + ((rangeTop - this.points[0].totalBytes) / effectiveSpan) * usableH;
      plottedVp.push({ x: leftVp, y: yVp });
      plottedVp.push({ x: rightVp, y: yVp });
    } else {
      const count = this.points.length;
      for (let i = 0; i < count; i++) {
        const nx = i / (count - 1);
        const xVp = leftVp + nx * usableW;
        const yVp = topVp + ((rangeTop - this.points[i].totalBytes) / effectiveSpan) * usableH;
        plottedVp.push({ x: xVp, y: yVp });
      }
    }

    const plottedPx: TrendPlotPoint[] = plottedVp.map((pt: TrendPlotPoint): TrendPlotPoint => {
      return { x: pt.x * density, y: pt.y * density };
    });
    const curve = monotoneCurveCommands(plottedPx);
    const lastVp = plottedVp[plottedVp.length - 1];
    const lastPx = plottedPx[plottedPx.length - 1];
    const firstPx = plottedPx[0];
    const bottomPx = (CHART_HEIGHT * density).toFixed(1);

    this.hasData = true;
    this.lineCommands = curve;
    this.areaCommands = `${curve} L${lastPx.x.toFixed(1)} ${bottomPx} L${firstPx.x.toFixed(1)} ${bottomPx} Z`;
    this.guideCommands = `M${(leftVp * density).toFixed(1)} ${lastPx.y.toFixed(1)} ` +
      `L${(rightVp * density).toFixed(1)} ${lastPx.y.toFixed(1)}`;
    this.latestX = lastVp.x;
    this.latestY = lastVp.y;
  }

  private spanLabel(): ResourceStr {
    const seconds = Math.floor(this.spanMs / 1000);
    if (seconds <= 0) {
      return '';
    }
    if (seconds >= 3600) {
      return $r('app.string.dash_memory_hours_ago', Math.floor(seconds / 3600));
    }
    if (seconds >= 60) {
      return $r('app.string.dash_memory_minutes_ago', Math.floor(seconds / 60));
    }
    return $r('app.string.dash_memory_seconds_ago', seconds);
  }

  build() {
    Column({ space: 4 }) {
      Stack({ alignContent: Alignment.TopStart }) {
        if (this.guideCommands !== '') {
          Path()
            .width('100%')
            .height(CHART_HEIGHT)
            .commands(this.guideCommands)
            .fillOpacity(0)
            .stroke(this.lineColor)
            .strokeOpacity(this.hasData ? 0.30 : 0.22)
            .strokeWidth(1)
            .strokeDashArray([3, 4])
            .strokeLineCap(LineCapStyle.Round)
        }
        if (this.hasData && this.areaCommands !== '') {
          Path()
            .width('100%')
            .height(CHART_HEIGHT)
            .commands(this.areaCommands)
            .fill(this.lineColor)
            .fillOpacity(0.10)
            .strokeWidth(0)
        }
        if (this.lineCommands !== '') {
          if (this.hasData) {
            Path()
              .width('100%')
              .height(CHART_HEIGHT)
              .commands(this.lineCommands)
              .fillOpacity(0)
              .stroke(this.lineColor)
              .strokeOpacity(0.14)
              .strokeWidth(5)
              .strokeLineCap(LineCapStyle.Round)
              .strokeLineJoin(LineJoinStyle.Round)
          }
          Path()
            .width('100%')
            .height(CHART_HEIGHT)
            .commands(this.lineCommands)
            .fillOpacity(0)
            .stroke(this.lineColor)
            .strokeOpacity(this.hasData ? 1 : 0.16)
            .strokeWidth(this.hasData ? 2.2 : 1.6)
            .strokeLineCap(LineCapStyle.Round)
            .strokeLineJoin(LineJoinStyle.Round)
        }
        if (this.hasData) {
          Row()
            .width(OUTER_GLOW_SIZE)
            .height(OUTER_GLOW_SIZE)
            .borderRadius(OUTER_GLOW_SIZE / 2)
            .backgroundColor(this.lineColor)
            .opacity(0.12)
            .position({ x: this.latestX - OUTER_GLOW_SIZE / 2, y: this.latestY - OUTER_GLOW_SIZE / 2 })
          Row()
            .width(INNER_GLOW_SIZE)
            .height(INNER_GLOW_SIZE)
            .borderRadius(INNER_GLOW_SIZE / 2)
            .backgroundColor(this.lineColor)
            .opacity(0.24)
            .position({ x: this.latestX - INNER_GLOW_SIZE / 2, y: this.latestY - INNER_GLOW_SIZE / 2 })
          Row()
            .width(DOT_SIZE)
            .height(DOT_SIZE)
            .borderRadius(DOT_SIZE / 2)
            .backgroundColor(this.lineColor)
            .position({ x: this.latestX - DOT_SIZE / 2, y: this.latestY - DOT_SIZE / 2 })
        }
      }
      .width('100%')
      .height(CHART_HEIGHT)
      .accessibilityLevel('no')
      .onSizeChange((_previous: SizeOptions, current: SizeOptions): void => {
        const nextWidth = Number(current.width);
        if (nextWidth > 0 && Math.abs(nextWidth - this.plotWidth) > 0.5) {
          this.plotWidth = nextWidth;
        }
      })

      Row() {
        Text(this.spanLabel())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(11)
          .lineHeight(14)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
        Blank().layoutWeight(1)
        Text($r('app.string.dash_memory_now'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(11)
          .lineHeight(14)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
      }
      .width('100%')
      .padding({ left: PAD_LEFT, right: PAD_RIGHT })
    }
    .width('100%')
  }
}
