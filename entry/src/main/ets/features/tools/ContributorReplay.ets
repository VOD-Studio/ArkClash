import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ContributorsBundle, contributorInitial, contributorsTotal } from './ContributorsData';
import { SymbolIcon } from '../../components/SymbolIcon';

interface RaccoonPoint {
  x: number;
  y: number;
  region: string;
}

interface ReplayParticle {
  code: boolean;
  appearAt: number;
  label: string;
  personalColor: string;
  ox: number;
  oy: number;
  baseSize: number;
  tx: number;
  ty: number;
  region: string;
  assembleDelay: number;
}

// 288 个小浣熊图标采样点（与工具 v3 设计原型 comp_T3Replay.html 保持逐点一致）：w 白 / o 耳朵橙 / m 眼罩蓝 / n 鼻子。
const RAW_POINTS: number[][] = [
  [108,109,0],[128,109,0],[148,109,0],[348,109,0],[368,109,0],[388,109,0],
  [98,127,0],[118,127,0],[138,127,0],[158,127,0],[178,127,0],[258,127,0],[278,127,0],[338,127,0],[358,127,0],[378,127,0],[398,127,0],[418,127,0],
  [88,144,0],[108,144,0],[128,144,1],[148,144,1],[168,144,0],[188,144,0],[208,144,0],[228,144,0],[248,144,0],[268,144,0],[308,144,0],[328,144,0],[348,144,0],[368,144,1],[388,144,1],[408,144,0],[428,144,0],
  [78,161,0],[98,161,0],[118,161,1],[138,161,1],[158,161,1],[178,161,0],[198,161,0],[218,161,0],[238,161,0],[258,161,0],[278,161,0],[298,161,0],[318,161,0],[338,161,1],[358,161,1],[378,161,1],[398,161,1],[418,161,0],
  [88,179,0],[108,179,1],[128,179,1],[148,179,1],[168,179,0],[188,179,0],[208,179,0],[228,179,0],[248,179,0],[268,179,0],[288,179,0],[308,179,0],[328,179,0],[348,179,0],[368,179,1],[388,179,1],[408,179,0],[428,179,0],
  [78,196,0],[98,196,0],[118,196,1],[138,196,0],[158,196,0],[178,196,0],[198,196,0],[218,196,0],[238,196,0],[258,196,0],[278,196,0],[298,196,0],[318,196,0],[338,196,0],[358,196,0],[378,196,1],[398,196,1],[418,196,0],
  [88,213,0],[108,213,0],[128,213,0],[148,213,0],[168,213,0],[188,213,0],[208,213,0],[228,213,0],[248,213,0],[268,213,0],[288,213,0],[308,213,0],[328,213,0],[348,213,0],[368,213,0],[388,213,0],[408,213,0],[428,213,0],
  [98,231,0],[118,231,0],[138,231,0],[158,231,0],[178,231,2],[198,231,2],[218,231,0],[238,231,0],[258,231,0],[278,231,0],[298,231,0],[318,231,2],[338,231,0],[358,231,0],[378,231,0],[398,231,0],[418,231,0],
  [108,248,0],[128,248,0],[148,248,2],[168,248,2],[188,248,2],[208,248,2],[228,248,2],[248,248,0],[268,248,0],[288,248,2],[308,248,2],[328,248,2],[348,248,2],[368,248,2],[388,248,0],[408,248,0],
  [98,265,0],[118,265,2],[138,265,2],[158,265,2],[178,265,2],[198,265,2],[218,265,2],[238,265,2],[258,265,0],[278,265,0],[298,265,0],[318,265,0],[338,265,0],[358,265,2],[378,265,2],[398,265,0],[418,265,0],
  [88,282,0],[108,282,2],[128,282,2],[148,282,2],[168,282,2],[188,282,2],[208,282,2],[228,282,0],[248,282,0],[268,282,0],[288,282,2],[308,282,2],[328,282,2],[348,282,2],[368,282,2],[388,282,2],[408,282,0],[428,282,0],
  [78,300,0],[98,300,2],[118,300,2],[138,300,2],[158,300,2],[178,300,2],[198,300,0],[218,300,0],[238,300,0],[258,300,2],[278,300,2],[298,300,2],[318,300,2],[338,300,2],[358,300,2],[378,300,2],[398,300,2],[418,300,0],[438,300,0],
  [68,317,0],[88,317,0],[108,317,2],[128,317,2],[148,317,2],[168,317,2],[188,317,0],[208,317,0],[228,317,2],[248,317,0],[268,317,0],[288,317,2],[308,317,2],[328,317,2],[348,317,2],[368,317,2],[388,317,2],[408,317,2],[428,317,0],
  [78,334,0],[98,334,0],[118,334,2],[138,334,2],[158,334,2],[178,334,2],[198,334,2],[218,334,0],[238,334,0],[258,334,3],[278,334,0],[298,334,0],[318,334,2],[338,334,2],[358,334,2],[378,334,2],[398,334,0],[418,334,0],
  [88,352,0],[108,352,0],[128,352,0],[148,352,0],[168,352,0],[188,352,0],[208,352,0],[228,352,0],[248,352,0],[268,352,0],[288,352,0],[308,352,0],[328,352,0],[348,352,0],[368,352,0],[388,352,0],[408,352,0],
  [98,369,0],[118,369,0],[138,369,0],[158,369,0],[178,369,0],[198,369,0],[218,369,0],[238,369,0],[258,369,0],[278,369,0],[298,369,0],[318,369,0],[338,369,0],[358,369,0],[378,369,0],[398,369,0],
  [128,386,0],[148,386,0],[168,386,0],[188,386,0],[208,386,0],[228,386,0],[248,386,0],[268,386,0],[288,386,0],[308,386,0],[328,386,0],[348,386,0],[368,386,0],[388,386,0],
  [158,404,0],[178,404,0],[198,404,0],[218,404,0],[238,404,0],[258,404,0],[278,404,0],[298,404,0],[318,404,0],[338,404,0]
];

const REGION_CODE: string[] = ['w', 'o', 'm', 'n'];
const PERSONAL_COLORS: string[] = ['#DCE8FF', '#CFE0FF', '#E8EFFF', '#C2D6FF', '#D6E4FF', '#BFD3FF'];
const GOLD_ANGLE = 2.39996;
const T_REVEAL0 = 900;
const T_REVEAL = 9000;
const T_ASSEMBLE = 10800;
const T_DONE = 14200;

export function raccoonDotPoints(): RaccoonPoint[] {
  return RAW_POINTS.map((item: number[]): RaccoonPoint => ({
    x: item[0],
    y: item[1],
    region: REGION_CODE[item[2]] ?? 'w'
  }));
}

export function regionFillColor(region: string): string {
  switch (region) {
    case 'o': return '#FF9E4A';
    case 'm': return '#3454CC';
    case 'n': return '#16245E';
    default: return '#F4F7FF';
  }
}

export function regionInkColor(region: string): string {
  return region === 'w' ? '#0A59F7' : '#FFFFFF';
}

function easeOutCubic(t: number): number {
  const k = 1 - Math.max(0, Math.min(1, t));
  return 1 - k * k * k;
}

function buildParticles(bundle: ContributorsBundle): ReplayParticle[] {
  let seed = 20261205;
  const nextRand = (): number => {
    seed = (seed * 1664525 + 1013904223) >>> 0;
    return seed / 4294967296;
  };
  const points = raccoonDotPoints();
  const indices: number[] = [];
  for (let i = 0; i < points.length; i++) {
    indices.push(i);
  }
  for (let i = indices.length - 1; i > 0; i--) {
    const j = Math.floor(nextRand() * (i + 1));
    const tmp = indices[i];
    indices[i] = indices[j];
    indices[j] = tmp;
  }
  const names: string[] = [];
  for (const item of bundle.code) {
    names.push(contributorInitial(item.name));
  }
  for (const item of bundle.issues) {
    names.push(contributorInitial(item.name));
  }
  const fallbackChars = 'ABCDEFGHJKLMNPRSTUWXYZ';
  const codeCount = Math.max(12, bundle.code.length * 4);
  const particles: ReplayParticle[] = [];
  for (let i = 0; i < indices.length; i++) {
    const pt = points[indices[i]];
    const isCode = i < codeCount;
    const appearAt = T_REVEAL0 + T_REVEAL * Math.sqrt((i + 0.5) / indices.length);
    const label = names.length > 0 ?
      names[i % names.length] :
      fallbackChars.charAt(Math.floor(nextRand() * fallbackChars.length));
    particles.push({
      code: isCode,
      appearAt: appearAt,
      label: label,
      personalColor: PERSONAL_COLORS[Math.floor(nextRand() * PERSONAL_COLORS.length)],
      ox: Math.cos(i * GOLD_ANGLE) * 10.4 * Math.sqrt(i + 0.6),
      oy: Math.sin(i * GOLD_ANGLE) * 10.4 * Math.sqrt(i + 0.6),
      baseSize: isCode ? 20 : 14,
      tx: (pt.x - 253) * 0.72,
      ty: (pt.y - 256) * 0.72,
      region: pt.region,
      assembleDelay: (i / indices.length) * 1100
    });
  }
  return particles;
}

// 全屏贡献回顾动效：288 个贡献者节点按黄金角螺旋涌现并汇聚成 ArkClash 图标；减弱动效时直接展示终帧。
@ComponentV2
export struct ContributorReplay {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require bundle: ContributorsBundle;
  @Param reduceMotion: boolean = false;
  @Event onClose: () => void = () => {};
  @Local private elapsed: number = 0;
  @Local private canvasW: number = 360;
  @Local private canvasH: number = 720;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private particles: ReplayParticle[] = [];
  private timer: number = -1;
  private startedAt: number = 0;

  aboutToAppear(): void {
    this.particles = buildParticles(this.bundle);
    if (this.reduceMotion) {
      this.elapsed = T_DONE + 200;
    } else {
      this.startReplay();
    }
  }

  aboutToDisappear(): void {
    this.stopTimer();
  }

  private stopTimer(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private startReplay(): void {
    this.stopTimer();
    this.startedAt = Date.now();
    this.elapsed = 0;
    this.drawFrame();
    this.timer = setInterval((): void => {
      this.elapsed = Date.now() - this.startedAt;
      this.drawFrame();
      if (this.elapsed > T_DONE + 600) {
        this.stopTimer();
      }
    }, 33);
  }

  private skipToAssemble(): void {
    if (this.reduceMotion) {
      this.elapsed = T_DONE + 200;
      this.drawFrame();
      return;
    }
    this.startedAt = Date.now() - T_ASSEMBLE;
    this.elapsed = T_ASSEMBLE;
    this.drawFrame();
  }

  private progressRatio(): number {
    return Math.min(1, Math.max(0, (this.elapsed - T_REVEAL0) / T_REVEAL));
  }

  private isAssembling(): boolean {
    return this.elapsed >= T_ASSEMBLE;
  }

  private isDone(): boolean {
    return this.elapsed >= T_DONE;
  }

  private visibleCount(): number {
    if (this.isAssembling()) {
      return this.particles.length;
    }
    let count = 0;
    for (const p of this.particles) {
      if (p.appearAt <= this.elapsed) {
        count++;
      } else {
        break;
      }
    }
    return count;
  }

  private currentMilestone(): string {
    if (this.elapsed < T_REVEAL0 || this.isDone() || this.bundle.milestones.length === 0) {
      return '';
    }
    const ratio = this.progressRatio();
    let label = this.bundle.milestones[0].label;
    for (const m of this.bundle.milestones) {
      if (ratio >= m.progress) {
        label = m.label;
      }
    }
    return label;
  }

  private drawFrame(): void {
    const w = this.canvasW;
    const h = this.canvasH;
    if (w <= 0 || h <= 0) {
      return;
    }
    const ctx = this.ctx;
    ctx.clearRect(0, 0, w, h);

    const cx = w / 2;
    const cy = h * 0.47;
    const scale = Math.min(w / 390, h / 780);
    const p0 = this.progressRatio();
    const assembling = this.isAssembling();
    const done = this.isDone();

    // 中心柔光背景
    const glowRadius = (130 + 90 * p0) * scale;
    const grad = ctx.createRadialGradient(cx, cy, 8, cx, cy, glowRadius);
    grad.addColorStop(0, done ? 'rgba(56, 130, 255, 0.36)' : 'rgba(10, 89, 247, 0.28)');
    grad.addColorStop(1, 'rgba(7, 20, 58, 0)');
    ctx.fillStyle = grad;
    ctx.fillRect(0, 0, w, h);

    if (done) {
      ctx.beginPath();
      ctx.arc(cx, cy, 146 * scale, 0, Math.PI * 2);
      ctx.strokeStyle = 'rgba(160, 198, 255, 0.28)';
      ctx.lineWidth = 1.5;
      ctx.stroke();
    }

    const zoom = 1 + 1.45 * Math.pow(1 - p0, 1.6);
    const visible = this.visibleCount();

    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';

    for (let i = 0; i < visible; i++) {
      const p = this.particles[i];
      const startX = cx + p.ox * zoom * scale;
      const startY = cy + p.oy * zoom * scale;
      const targetX = cx + p.tx * scale;
      const targetY = cy + p.ty * scale;

      let x = startX;
      let y = startY;
      let diameter = p.baseSize * Math.min(1.65, 0.75 + zoom * 0.35) * scale;
      let fill = p.code ? '#FFFFFF' : p.personalColor;
      let ink = '#0A3FB0';

      if (assembling) {
        const localT = (this.elapsed - T_ASSEMBLE - p.assembleDelay) / 1400;
        const k = easeOutCubic(localT);
        x = startX + (targetX - startX) * k;
        y = startY + (targetY - startY) * k;
        const targetDiam = 13.5 * scale;
        diameter = diameter + (targetDiam - diameter) * k;
        if (k > 0.35) {
          fill = regionFillColor(p.region);
          ink = regionInkColor(p.region);
        }
      }

      const radius = Math.max(2.5, diameter / 2);
      ctx.beginPath();
      ctx.arc(x, y, radius, 0, Math.PI * 2);
      ctx.fillStyle = fill;
      ctx.fill();

      if (radius >= 5.2) {
        ctx.fillStyle = ink;
        ctx.font = `600 ${Math.max(8, Math.round(radius * 1.05))}px sans-serif`;
        ctx.fillText(p.label, x, y + 0.5);
      }
    }
  }

  build() {
    Stack() {
      // 深靛蓝星空底色
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 180,
          colors: [['#081844', 0], ['#050E2A', 1]]
        })

      Canvas(this.ctx)
        .width('100%')
        .height('100%')
        .onReady((): void => {
          this.drawFrame();
        })
        .onAreaChange((_oldArea: Area, newArea: Area): void => {
          const w = Number(newArea.width);
          const h = Number(newArea.height);
          if (Number.isFinite(w) && w > 0 && Number.isFinite(h) && h > 0) {
            this.canvasW = w;
            this.canvasH = h;
            this.drawFrame();
          }
        })

      // 顶部标题与关闭按钮
      Row() {
        Column({ space: 2 }) {
          Text($r('app.string.contributors_replay_subtitle'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .fontColor('#99C2FF')
          Text(this.bundle.generatedAt !== '' ? this.bundle.generatedAt : 'ArkClash')
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(20)
            .fontWeight(700)
            .fontColor('#FFFFFF')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .opacity(this.isAssembling() ? 0 : 1)

        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
          SymbolIcon({ symbol: $r('sys.symbol.xmark'), iconSize: 18, iconColor: '#FFFFFF' })
        }
        .width(38)
        .height(38)
        .backgroundColor('#24FFFFFF')
        .onClick((): void => {
          this.stopTimer();
          this.onClose();
        })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 52 })
      .position({ x: 0, y: 0 })

      // 底部里程碑、计数与操作栏
      Column({ space: 14 }) {
        if (!this.isDone()) {
          if (this.currentMilestone() !== '') {
            Text(this.currentMilestone())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor('#E8F0FF')
              .textAlign(TextAlign.Center)
          }
          if (!this.isAssembling()) {
            Row({ space: 22 }) {
              Column({ space: 2 }) {
                Text(`${Math.max(1, Math.round(contributorsTotal(this.bundle) * this.progressRatio()))}`)
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(22)
                  .fontWeight(700)
                  .fontFeature('"tnum" on')
                  .fontColor('#FFFFFF')
                Text($r('app.string.contributors_stat_people'))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .fontColor('#99B8E6')
              }
              Column({ space: 2 }) {
                Text(`${Math.round(this.bundle.totalCommits * Math.pow(this.progressRatio(), 1.2))}`)
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(22)
                  .fontWeight(700)
                  .fontFeature('"tnum" on')
                  .fontColor('#FFFFFF')
                Text($r('app.string.contributors_stat_commits'))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .fontColor('#99B8E6')
              }
              Column({ space: 2 }) {
                Text(`${Math.round(this.bundle.totalIssues * this.progressRatio())}`)
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(22)
                  .fontWeight(700)
                  .fontFeature('"tnum" on')
                  .fontColor('#FFFFFF')
                Text($r('app.string.contributors_stat_issues'))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .fontColor('#99B8E6')
              }
            }
            .justifyContent(FlexAlign.Center)

            Stack({ alignContent: Alignment.Start }) {
              Row()
                .width('100%')
                .height(3)
                .borderRadius(2)
                .backgroundColor('#28FFFFFF')
              Row()
                .width(`${Math.round(this.progressRatio() * 100)}%`)
                .height(3)
                .borderRadius(2)
                .backgroundColor('#6CA4FF')
            }
            .width('72%')

            Button($r('app.string.contributors_replay_skip'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .height(34)
              .padding({ left: 18, right: 18 })
              .backgroundColor('#24FFFFFF')
              .fontColor('#E8F0FF')
              .onClick((): void => this.skipToAssemble())
          }
        } else {
          Column({ space: 6 }) {
            Text($r('app.string.contributors_thank_title', contributorsTotal(this.bundle)))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(22)
              .fontWeight(700)
              .fontColor('#FFFFFF')
            Text($r('app.string.contributors_thank_sub', this.bundle.code.length, this.bundle.issues.length))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontColor('#B3CEFF')
          }
          .alignItems(HorizontalAlign.Center)

          Row({ space: 12 }) {
            Button($r('app.string.contributors_replay_again'))
              .fontFamily(this.appStyle.fontFamily)
              .height(42)
              .padding({ left: 22, right: 22 })
              .backgroundColor('#28FFFFFF')
              .fontColor('#FFFFFF')
              .onClick((): void => this.startReplay())
            Button($r('app.string.action_done'))
              .fontFamily(this.appStyle.fontFamily)
              .height(42)
              .padding({ left: 28, right: 28 })
              .backgroundColor('#FFFFFF')
              .fontColor('#0A3FB0')
              .onClick((): void => {
                this.stopTimer();
                this.onClose();
              })
          }
          .justifyContent(FlexAlign.Center)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({ left: 24, right: 24, bottom: 48 })
      .position({ x: 0, y: '72%' })
    }
    .width('100%')
    .height('100%')
  }
}
