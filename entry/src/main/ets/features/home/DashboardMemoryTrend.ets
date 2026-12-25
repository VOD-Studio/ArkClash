import { AnimatorOptions, AnimatorResult } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { MAX_MEMORY_TREND_POINTS, MemoryTrendPoint } from '../../client/Stats';

const CHART_HEIGHT = 96;
const PAD_LEFT = 4;
const PAD_RIGHT = 10;
const PAD_TOP = 10;
const PAD_BOTTOM = 10;
const MIN_SPAN_BYTES = 5 * 1024 * 1024;
const OUTER_GLOW_SIZE = 18;
const INNER_GLOW_SIZE = 11;
const DOT_SIZE = 6;
const AUX_POINT_ID = 0;

// 对齐 FlClash 趋势图节奏：采样点滑入 400ms，纵轴扩张 240ms、收缩 560ms。
const SAMPLE_DURATION_MS = 400;
const Y_EXPAND_DURATION_MS = 240;
const Y_CONTRACT_DURATION_MS = 560;
const CHART_FRAME_RATE: ExpectedFrameRateRange = { min: 60, max: 120, expected: 120 };

interface TrendPlotPoint {
  x: number;
  y: number;
}

interface TrendPlotNode {
  id: number;
  nx: number;
  bytes: number;
}

interface TrendRange {
  low: number;
  high: number;
}

interface TrendFrame {
  points: TrendPlotNode[];
  opacity: number;
  low: number;
  high: number;
}

const EMPTY_FRAME: TrendFrame = { points: [], opacity: 0, low: 0, high: 0 };

function lerp(start: number, end: number, t: number): number {
  return start + (end - start) * t;
}

function easeOutCubic(elapsedMs: number, durationMs: number): number {
  if (durationMs <= 0 || elapsedMs >= durationMs) {
    return 1;
  }
  const t = Math.max(0, elapsedMs / durationMs);
  const inv = 1 - t;
  return 1 - inv * inv * inv;
}

function samePlotNodes(a: TrendPlotNode[], b: TrendPlotNode[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i].id !== b[i].id || a[i].nx !== b[i].nx || a[i].bytes !== b[i].bytes) {
      return false;
    }
  }
  return true;
}

function buildPlottedNodes(chart: MemoryTrendPoint[]): TrendPlotNode[] {
  if (chart.length === 0) {
    return [];
  }
  const offset = chart.length < MAX_MEMORY_TREND_POINTS ? 1 : 0;
  const last = chart.length + offset - 1;
  const result: TrendPlotNode[] = [];
  if (offset === 1) {
    result.push({ id: AUX_POINT_ID, nx: 0, bytes: chart[0].totalBytes });
  }
  for (let i = 0; i < chart.length; i++) {
    result.push({
      id: chart[i].id,
      nx: (i + offset) / last,
      bytes: chart[i].totalBytes
    });
  }
  return result;
}

function rangeForNodes(points: TrendPlotNode[]): TrendRange {
  let low = points[0].bytes;
  let high = low;
  for (let i = 1; i < points.length; i++) {
    const bytes = points[i].bytes;
    if (bytes < low) { low = bytes; }
    if (bytes > high) { high = bytes; }
  }
  const span = Math.max(MIN_SPAN_BYTES, (high - low) * 1.25);
  const bottom = Math.max(0, (low + high - span) / 2);
  return { low: bottom, high: bottom + span };
}

/** 按采样点稳定 ID 计算两帧间的平滑补间（左移退出、右端滑入、纵轴扩缩）。 */
class MemoryTrendInterpolator {
  private fromFrame: TrendFrame = EMPTY_FRAME;
  private targetFrame: TrendFrame = EMPTY_FRAME;
  private survivors: TrendPlotNode[] = [];
  private exitDurationMs: number = 0;
  private durationMs: number = 0;
  private elapsedMs: number = 0;
  private settled: boolean = true;

  sync(chart: MemoryTrendPoint[], immediate: boolean): number {
    const points = buildPlottedNodes(chart);
    if (samePlotNodes(points, this.targetFrame.points)) {
      return 0;
    }
    const previous = this.frame();
    this.survivors = points;
    this.exitDurationMs = 0;
    if (points.length === 0) {
      this.fromFrame = EMPTY_FRAME;
      this.targetFrame = EMPTY_FRAME;
      this.durationMs = 0;
      this.elapsedMs = 0;
      this.settled = true;
      return 0;
    }
    const range = rangeForNodes(points);
    this.targetFrame = { points: points, opacity: 1, low: range.low, high: range.high };
    if (immediate) {
      this.fromFrame = this.targetFrame;
      this.durationMs = 0;
      this.elapsedMs = 0;
      this.settled = true;
      return 0;
    }

    const old = previous.points;
    const firstSample = old.findIndex((p: TrendPlotNode): boolean => p.id === chart[0].id);
    const first = firstSample - (points.length - chart.length);
    const count = old.length - first;
    let idsAligned = first >= 0 && count > 0 && count <= points.length;
    if (idsAligned) {
      for (let i = 0; i < count; i++) {
        if (old[first + i].id !== points[i].id) {
          idsAligned = false;
          break;
        }
      }
    }
    if (!idsAligned) {
      this.fromFrame = { points: points, opacity: 0, low: range.low, high: range.high };
      this.durationMs = SAMPLE_DURATION_MS;
      this.elapsedMs = 0;
      this.settled = false;
      return this.durationMs;
    }

    this.fromFrame = previous;
    this.survivors = old;
    if (first > 0) {
      // 最左侧过期采样先平滑汇入首留存点，再由右侧新采样滑入，避免整条曲线折角跳动。
      let flatRight = count >= 2;
      if (flatRight) {
        const lastOldBytes = old[old.length - 1].bytes;
        for (let i = count - 2; i < points.length; i++) {
          if (points[i].bytes !== lastOldBytes) {
            flatRight = false;
            break;
          }
        }
      }
      let flatLeft = true;
      const leftCheckEnd = Math.min(old.length, first + 2);
      for (let i = 0; i < leftCheckEnd; i++) {
        if (old[i].bytes !== old[0].bytes) {
          flatLeft = false;
          break;
        }
      }
      this.exitDurationMs = flatRight ? SAMPLE_DURATION_MS : (flatLeft ? 0 : Math.floor(SAMPLE_DURATION_MS / 2));
      const nextSurvivors: TrendPlotNode[] = [];
      for (let i = 0; i < count; i++) {
        let nx: number;
        if (i === 0) {
          nx = 0;
        } else if (i === count - 1) {
          nx = 1;
        } else if (flatRight) {
          nx = points[i].nx;
        } else if (flatLeft) {
          nx = old[first + i].nx;
        } else {
          nx = i / (count - 1);
        }
        nextSurvivors.push({ id: old[first + i].id, nx: nx, bytes: old[first + i].bytes });
      }
      this.survivors = nextSurvivors;
    }

    const contracts = range.low > previous.low || range.high < previous.high;
    this.durationMs = contracts ? Y_CONTRACT_DURATION_MS : SAMPLE_DURATION_MS;
    this.elapsedMs = 0;
    this.settled = false;
    return this.durationMs;
  }

  advance(elapsedMs: number): void {
    this.elapsedMs = Math.max(0, elapsedMs);
    if (this.elapsedMs >= this.durationMs) {
      this.settle();
    }
  }

  settle(): void {
    this.fromFrame = this.targetFrame;
    this.survivors = this.targetFrame.points;
    this.exitDurationMs = 0;
    this.elapsedMs = this.durationMs;
    this.settled = true;
  }

  private pointsAt(elapsedMs: number, progress: number): TrendPlotNode[] {
    const next = this.targetFrame.points;
    if (elapsedMs >= SAMPLE_DURATION_MS) {
      return next;
    }
    const seam = easeOutCubic(this.exitDurationMs, SAMPLE_DURATION_MS);
    if (elapsedMs < this.exitDurationMs) {
      const old = this.fromFrame.points;
      const offset = old.length - this.survivors.length;
      const t = easeOutCubic(elapsedMs, this.exitDurationMs);
      const left = lerp(this.survivors[0].bytes, next[0].bytes, seam);
      const out: TrendPlotNode[] = [];
      for (let i = 0; i < old.length; i++) {
        const survivorIdx = Math.max(0, i - offset);
        out.push({
          id: old[i].id,
          nx: i === old.length - 1 ? 1 : lerp(old[i].nx, this.survivors[survivorIdx].nx, t),
          bytes: i < offset ? lerp(old[i].bytes, left, t) :
            lerp(this.survivors[survivorIdx].bytes, next[survivorIdx].bytes, progress)
        });
      }
      return out;
    }

    const t = easeOutCubic(elapsedMs - this.exitDurationMs, SAMPLE_DURATION_MS - this.exitDurationMs);
    const count = this.survivors.length;
    const right = lerp(this.survivors[count - 1].bytes, next[count - 1].bytes, seam);
    const out: TrendPlotNode[] = [];
    for (let i = 0; i < next.length; i++) {
      out.push({
        id: next[i].id,
        nx: lerp(i < count ? this.survivors[i].nx : 1, next[i].nx, t),
        bytes: i < count ? lerp(this.survivors[i].bytes, next[i].bytes, progress) :
          lerp(right, next[i].bytes, t)
      });
    }
    return out;
  }

  frame(): TrendFrame {
    if (this.settled || this.targetFrame.points.length === 0) {
      return this.targetFrame;
    }
    const elapsed = this.elapsedMs;
    const progress = easeOutCubic(elapsed, SAMPLE_DURATION_MS);
    const points = this.pointsAt(elapsed, progress);
    const visible = rangeForNodes(points);
    const lowT = easeOutCubic(elapsed,
      this.targetFrame.low < this.fromFrame.low ? Y_EXPAND_DURATION_MS : Y_CONTRACT_DURATION_MS);
    const highT = easeOutCubic(elapsed,
      this.targetFrame.high > this.fromFrame.high ? Y_EXPAND_DURATION_MS : Y_CONTRACT_DURATION_MS);
    return {
      points: points,
      opacity: lerp(this.fromFrame.opacity, 1, progress),
      low: Math.min(visible.low, lerp(this.fromFrame.low, this.targetFrame.low, lowT)),
      high: Math.max(visible.high, lerp(this.fromFrame.high, this.targetFrame.high, highT))
    };
  }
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

/** 内存详情抽屉顶部的实时趋势折线图：支持新样本平滑滑入、自适应纵轴补间与减弱动态关闭。 */
@ComponentV2
export struct DashboardMemoryTrend {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param points: MemoryTrendPoint[] = [];
  @Param spanMs: number = 0;
  @Param lineColor: ResourceColor = Color.Transparent;
  @Param motionEnabled: boolean = true;

  @Local private plotWidth: number = 0;
  @Local private lineCommands: string = '';
  @Local private areaCommands: string = '';
  @Local private guideCommands: string = '';
  @Local private hasData: boolean = false;
  @Local private curveOpacity: number = 1;
  @Local private latestX: number = 0;
  @Local private latestY: number = CHART_HEIGHT / 2;

  private interpolator: MemoryTrendInterpolator = new MemoryTrendInterpolator();
  private animator: AnimatorResult | undefined = undefined;
  private animGen: number = 0;
  private density: number = 0;
  private mounted: boolean = false;
  private seeded: boolean = false;

  aboutToAppear(): void {
    this.mounted = true;
    this.density = this.getUIContext().vp2px(1);
    this.interpolator.sync(this.points, true);
    this.seeded = this.points.length > 0;
    this.renderFrame();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.stopAnimator();
  }

  @Monitor('points')
  onPointsChanged(): void {
    const immediate = !this.motionEnabled || !this.seeded || this.plotWidth <= PAD_LEFT + PAD_RIGHT;
    const duration = this.interpolator.sync(this.points, immediate);
    if (this.points.length > 0) {
      this.seeded = true;
    }
    if (duration <= 0 || immediate) {
      this.stopAnimator();
      this.renderFrame();
      return;
    }
    this.startTransition(duration);
  }

  @Monitor('plotWidth')
  onWidthChanged(): void {
    this.renderFrame();
  }

  @Monitor('motionEnabled')
  onMotionChanged(): void {
    if (!this.motionEnabled) {
      this.stopAnimator();
      this.interpolator.settle();
      this.renderFrame();
    }
  }

  private stopAnimator(): void {
    this.animGen++;
    const current = this.animator;
    this.animator = undefined;
    if (current !== undefined) {
      current.onFrame = (_progress: number): void => {};
      current.onFinish = (): void => {};
      current.cancel();
    }
  }

  private startTransition(durationMs: number): void {
    this.stopAnimator();
    const generation = this.animGen;
    const options: AnimatorOptions = {
      duration: durationMs,
      easing: 'linear',
      delay: 0,
      fill: 'forwards',
      direction: 'normal',
      iterations: 1,
      begin: 0,
      end: durationMs
    };
    try {
      const next = this.getUIContext().createAnimator(options);
      next.setExpectedFrameRateRange(CHART_FRAME_RATE);
      next.onFrame = (progressMs: number): void => {
        if (!this.mounted || generation !== this.animGen) {
          return;
        }
        this.interpolator.advance(progressMs);
        this.renderFrame();
      };
      next.onFinish = (): void => {
        if (!this.mounted || generation !== this.animGen) {
          return;
        }
        this.animator = undefined;
        this.interpolator.settle();
        this.renderFrame();
      };
      this.animator = next;
      next.play();
    } catch (_e) {
      this.interpolator.settle();
      this.renderFrame();
    }
  }

  private renderFrame(): void {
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
    const frame = this.interpolator.frame();

    if (frame.points.length === 0) {
      const midVp = topVp + usableH / 2;
      const midPx = (midVp * density).toFixed(1);
      const leftPx = (leftVp * density).toFixed(1);
      const rightPx = (rightVp * density).toFixed(1);
      this.hasData = false;
      this.curveOpacity = 1;
      this.lineCommands = `M${leftPx} ${midPx} L${rightPx} ${midPx}`;
      this.areaCommands = '';
      this.guideCommands = `M${leftPx} ${midPx} L${rightPx} ${midPx}`;
      this.latestX = rightVp;
      this.latestY = midVp;
      return;
    }

    const effectiveSpan = Math.max(1, frame.high - frame.low);
    const plottedVp: TrendPlotPoint[] = [];
    const plottedPx: TrendPlotPoint[] = [];
    for (let i = 0; i < frame.points.length; i++) {
      const node = frame.points[i];
      const xVp = leftVp + node.nx * usableW;
      const yVp = topVp + ((frame.high - node.bytes) / effectiveSpan) * usableH;
      plottedVp.push({ x: xVp, y: yVp });
      plottedPx.push({ x: xVp * density, y: yVp * density });
    }

    const curve = monotoneCurveCommands(plottedPx);
    const lastVp = plottedVp[plottedVp.length - 1];
    const lastPx = plottedPx[plottedPx.length - 1];
    const firstPx = plottedPx[0];
    const bottomPx = (CHART_HEIGHT * density).toFixed(1);

    this.hasData = true;
    this.curveOpacity = frame.opacity;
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
            .fillOpacity(0.10 * this.curveOpacity)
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
              .strokeOpacity(0.14 * this.curveOpacity)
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
            .strokeOpacity(this.hasData ? this.curveOpacity : 0.16)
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
            .opacity(0.12 * this.curveOpacity)
            .position({ x: this.latestX - OUTER_GLOW_SIZE / 2, y: this.latestY - OUTER_GLOW_SIZE / 2 })
          Row()
            .width(INNER_GLOW_SIZE)
            .height(INNER_GLOW_SIZE)
            .borderRadius(INNER_GLOW_SIZE / 2)
            .backgroundColor(this.lineColor)
            .opacity(0.24 * this.curveOpacity)
            .position({ x: this.latestX - INNER_GLOW_SIZE / 2, y: this.latestY - INNER_GLOW_SIZE / 2 })
          Row()
            .width(DOT_SIZE)
            .height(DOT_SIZE)
            .borderRadius(DOT_SIZE / 2)
            .backgroundColor(this.lineColor)
            .opacity(this.curveOpacity)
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
