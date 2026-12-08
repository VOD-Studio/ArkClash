import { ContributorPerson, personWeight } from './ContributorsData';

// 图标取样点（和设计稿 comp_T3Mosaic 一致）：x、y 是 512 画布里的坐标，region 0 白 / 1 耳朵橙 / 2 眼罩蓝 / 3 鼻子。
// 288 个点按 20 的间距排成蜂窝，回顾里按间距抽稀成 83 块（人少）或 288 块（人多）。
const ICON_POINTS: number[][] = [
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

export const REGION_COLORS: string[] = ['#F2F6FF', '#FF9440', '#17339F', '#0B1646'];
// 各区域盖在头像上的色罩强度：白色区不盖，眼罩和鼻子盖深一点，远看才读得出图标。
export const REGION_TINT: number[] = [0, 0.16, 0.3, 0.4];

const TAU = Math.PI * 2;
const GOLD_ANGLE = 2.39996;
// 螺旋纵向拉长的倍数
const SPIRAL_STRETCH = 1.25;
const ICON_CENTER_X = 253;
const ICON_CENTER_Y = 256;

export const START_DELAY_MS = 900;
export const FLY_MS = 800;
export const TILE_FLIGHT_MS = 900;
// 方块飞行弧线的弯曲度（相对飞行距离），所有方块同向同幅，画面才整齐。
const TILE_CURL = 0.16;
// 方块出发的起始延迟与扫过整个图标的时长。
const SWEEP_START_MS = 500;
const SWEEP_SPAN_MS = 1500;
// 图标相对设计画布（390 宽）的缩放。
export const ICON_SCALE = 0.9;
// 设计画布尺寸，所有布局坐标按它给，画布实际尺寸按宽度等比放缩。
export const DESIGN_WIDTH = 390;
export const DESIGN_HEIGHT = 844;
export const CENTER_Y_RATIO = 388 / 844;

export type ReplayMode = 'solo' | 'few' | 'two' | 'many';

export interface ReplayPerson {
  person: ContributorPerson;
  index: number;
  // 登场时刻：头像落位的时间点是 arriveAt + FLY_MS。
  arriveAt: number;
  // 登场位置：黄金角螺旋上的参数角与半径（先加入的靠中心），galaxy 为 true 的是外围小点。
  angle: number;
  radiusX: number;
  radiusY: number;
  galaxy: boolean;
  size: number;
  // 0 不标名字，1 标名字，2 标名字和数字
  labelLevel: number;
  tileCount: number;
}

export interface ReplayTile {
  personIndex: number;
  // 图标画布坐标（相对中心）
  ix: number;
  iy: number;
  region: number;
  launchAt: number;
  // 飞行弧线的弯曲度，相对飞行距离
  arc: number;
  phase: number;
}

export interface ReplayDot {
  x: number;
  y: number;
  region: number;
}

function rng(seed: number): () => number {
  let state = seed >>> 0;
  return (): number => {
    state = (state * 1664525 + 1013904223) >>> 0;
    return state / 4294967296;
  };
}

/** 按贡献量的平方根分块：大户不会吞掉全部，只有 1 次贡献的人也至少占一块。 */
export function allocateTiles(weights: number[], total: number): number[] {
  const share: number[] = weights.map((w: number): number => Math.sqrt(w) + 0.6);
  let sum = 0;
  for (const value of share) {
    sum += value;
  }
  const counts: number[] = share.map((v: number): number => Math.max(1, Math.floor(total * v / sum)));
  let assigned = 0;
  for (const c of counts) {
    assigned += c;
  }
  let diff = total - assigned;
  while (diff > 0) {
    let best = 0;
    let bestGap = -1;
    for (let i = 0; i < share.length; i++) {
      const gap = total * share[i] / sum - counts[i];
      if (gap > bestGap) {
        bestGap = gap;
        best = i;
      }
    }
    counts[best]++;
    diff--;
  }
  while (diff < 0) {
    let best = 0;
    for (let i = 0; i < counts.length; i++) {
      if (counts[i] > counts[best]) {
        best = i;
      }
    }
    counts[best]--;
    diff++;
  }
  return counts;
}

function indexList(n: number): number[] {
  const list: number[] = [];
  for (let i = 0; i < n; i++) {
    list.push(i);
  }
  return list;
}

function thinPoints(gap: number): number[][] {
  const kept: number[][] = [];
  for (const pt of ICON_POINTS) {
    let free = true;
    for (const q of kept) {
      if (Math.hypot(q[0] - pt[0], q[1] - pt[1]) < gap) {
        free = false;
        break;
      }
    }
    if (free) {
      kept.push(pt);
    }
  }
  return kept;
}

/** 回顾的排布与时间线：不碰界面，只回答「谁在什么时候出现在哪、图标每一块是谁」。 */
export class ReplayModel {
  readonly mode: ReplayMode;
  readonly people: ReplayPerson[] = [];
  readonly tiles: ReplayTile[] = [];
  // 登场结束、开始拆分的时刻；方块全部落位的时刻；整段结束的时刻
  readonly assembleAt: number;
  readonly landedAt: number;
  readonly endAt: number;
  // 方块的设计尺寸（画布单位，未乘缩放）
  readonly tileSize: number;
  readonly ghostDots: ReplayDot[] = [];
  readonly clockOrder: number[] = [];

  constructor(list: ContributorPerson[]) {
    const count = list.length;
    this.mode = count === 1 ? 'solo' : count <= 5 ? 'few' : count <= 40 ? 'two' : 'many';
    const maxWeight = Math.max(1, ...list.map((p: ContributorPerson): number => personWeight(p)));
    const byWeight: number[] = indexList(count)
      .sort((a: number, b: number): number => personWeight(list[b]) - personWeight(list[a]));

    const span = Math.min(6000, 450 * (count - 1));
    list.forEach((person: ContributorPerson, i: number): void => {
      const arriveAt = START_DELAY_MS + (count > 1 ? span * Math.pow(i / (count - 1), 0.92) : 0);
      this.people.push({
        person: person, index: i, arriveAt: arriveAt, angle: 0, radiusX: 0, radiusY: 0, galaxy: false,
        size: 40, labelLevel: 1, tileCount: 0
      });
    });
    this.layoutRing(byWeight, maxWeight);

    const last = this.people[count - 1];
    this.assembleAt = last.arriveAt + FLY_MS + 500;

    // 方块：人少时间距大、头像看得清；人多时更密，每人至少一块
    const gap = count <= 40 ? 24 : 19;
    const kept = thinPoints(gap);
    // 出发顺序按方块在图标里的位置沿左上到右下扫过去（和落地后的扫光同一方向）
    let keyMin = Number.POSITIVE_INFINITY;
    let keyMax = Number.NEGATIVE_INFINITY;
    for (const pt of kept) {
      const key = pt[0] * 0.8 + pt[1] * 0.6;
      keyMin = Math.min(keyMin, key);
      keyMax = Math.max(keyMax, key);
    }
    const keySpan = Math.max(1, keyMax - keyMin);
    this.tileSize = Math.round(gap * ICON_SCALE * 0.78 * 10) / 10;
    const counts = allocateTiles(list.map((p: ContributorPerson): number => personWeight(p)), kept.length);
    const next = rng(20261206);
    const order: number[] = indexList(kept.length);
    for (let i = order.length - 1; i > 0; i--) {
      const j = Math.floor(next() * (i + 1));
      const tmp = order[i];
      order[i] = order[j];
      order[j] = tmp;
    }
    let cursor = 0;
    let latest = 0;
    this.people.forEach((entry: ReplayPerson, i: number): void => {
      entry.tileCount = counts[i];
      for (let c = 0; c < counts[i]; c++) {
        const pt = kept[order[cursor++]];
        const sweepKey = (pt[0] * 0.8 + pt[1] * 0.6 - keyMin) / keySpan;
        const launchAt = this.assembleAt + SWEEP_START_MS + SWEEP_SPAN_MS * sweepKey + next() * 30;
        latest = Math.max(latest, launchAt);
        this.tiles.push({
          personIndex: i,
          ix: pt[0] - ICON_CENTER_X,
          iy: pt[1] - ICON_CENTER_Y,
          region: pt[2],
          launchAt: launchAt,
          arc: TILE_CURL,
          phase: next() * TAU
        });
      }
    });
    for (const pt of ICON_POINTS) {
      this.ghostDots.push({ x: pt[0] - ICON_CENTER_X, y: pt[1] - ICON_CENTER_Y, region: pt[2] });
    }
    this.landedAt = latest + TILE_FLIGHT_MS;
    this.endAt = this.landedAt + 1700;
  }

  // 登场排布：黄金角螺旋散成一簇，先加入的靠近中心、后加入的往外长；纵向略拉长贴合竖屏。不排圆圈。
  private layoutRing(byWeight: number[], maxWeight: number): void {
    const count = this.people.length;
    if (this.mode === 'many') {
      const topSet: Set<number> = new Set<number>(byWeight.slice(0, 14));
      const top: ReplayPerson[] = this.people.filter((p: ReplayPerson): boolean => topSet.has(p.index));
      const rest: ReplayPerson[] = this.people.filter((p: ReplayPerson): boolean => !topSet.has(p.index));
      top.forEach((entry: ReplayPerson, k: number): void => {
        const f = Math.sqrt((k + 0.5) / top.length) * 128;
        entry.angle = k * GOLD_ANGLE;
        entry.radiusX = f;
        entry.radiusY = f * SPIRAL_STRETCH;
        entry.size = 36;
        entry.labelLevel = byWeight.indexOf(entry.index) < 3 ? 1 : 0;
        this.clockOrder.push(entry.index);
      });
      rest.forEach((entry: ReplayPerson, j: number): void => {
        const f = 56 + 134 * Math.sqrt((j + 0.5) / rest.length);
        entry.angle = j * GOLD_ANGLE + 1;
        entry.radiusX = f;
        entry.radiusY = f * SPIRAL_STRETCH;
        entry.galaxy = true;
        entry.size = Math.round(9 + 5 * Math.sqrt(personWeight(entry.person) / maxWeight));
        entry.labelLevel = 0;
        this.clockOrder.push(entry.index);
      });
      return;
    }
    const reach = this.mode === 'few' ? 150 : 178;
    this.people.forEach((entry: ReplayPerson, k: number): void => {
      const f = count === 1 ? 0 : Math.sqrt((k + 0.5) / count) * reach;
      entry.angle = k * GOLD_ANGLE - 0.6;
      entry.radiusX = f;
      entry.radiusY = f * SPIRAL_STRETCH;
      const ratio = Math.sqrt(personWeight(entry.person) / maxWeight);
      if (this.mode === 'solo') {
        entry.size = 88;
        entry.labelLevel = 2;
      } else if (this.mode === 'few') {
        entry.size = Math.round(64 + 16 * ratio);
        entry.labelLevel = 2;
      } else {
        entry.size = Math.round(34 + 12 * ratio);
        entry.labelLevel = 1;
      }
      this.clockOrder.push(entry.index);
    });
  }

  /** 到 elapsed 为止已经落位的人数。 */
  arrivedCount(elapsed: number): number {
    let n = 0;
    for (const entry of this.people) {
      if (elapsed >= entry.arriveAt + FLY_MS) {
        n++;
      }
    }
    return n;
  }
}
