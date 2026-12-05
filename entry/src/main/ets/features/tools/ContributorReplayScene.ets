import {
  CENTER_Y_RATIO, DESIGN_WIDTH, FLY_MS, ICON_SCALE, REGION_COLORS, REGION_TINT, ReplayModel, ReplayPerson, ReplayTile,
  TILE_FLIGHT_MS
} from './ContributorReplayModel';

const TAU = Math.PI * 2;
// 方块预合成图的边长（px，画布单位）
const SPRITE_PX = 72;
const RING_WIDTH = 3;
// 手指推开方块的半径（设计单位）与弹簧参数
const PUSH_RADIUS = 74;
const SPRING_STIFFNESS = 90;
const SPRING_DAMPING = 7.5;

function clamp(v: number, lo: number, hi: number): number {
  return Math.max(lo, Math.min(hi, v));
}

function easeInOut(u: number): number {
  return u < 0.5 ? 4 * u * u * u : 1 - Math.pow(-2 * u + 2, 3) / 2;
}

/** 回顾的一次触发：声音和触感按它对时，同一帧里最多出现几种。 */
export enum ReplayCue {
  Arrive = 1,
  Assemble = 2,
  Land = 3,
  Finish = 4
}

export interface ReplayCueEvent {
  kind: ReplayCue;
  personIndex: number;
  // 落位的方块序号（Land 用）
  count: number;
}

/**
 * 回顾的画面状态与绘制：时间轴、头像环、方块飞向图标、手指推开方块、点选高亮。
 * 不碰界面组件，坐标以设计画布（390 宽）等比放缩到实际 Canvas。
 */
export class ReplayScene {
  readonly model: ReplayModel;
  // 减弱动态：不扫光、不微闪
  private readonly reduceMotion: boolean;
  elapsed: number = 0;
  playing: boolean = true;
  scrubbing: boolean = false;
  selected: number = -1;
  // 手指在画布上的位置；on 为 false 时方块自己弹回
  private pointerOn: boolean = false;
  private pointerX: number = 0;
  private pointerY: number = 0;
  private pointerVX: number = 0;
  private pointerVY: number = 0;
  private width: number = 0;
  private height: number = 0;
  private unit: number = 1;
  private clock: number = 0;
  private ringRotation: number = 0;
  private camera: number = 0;
  private bitmaps: Array<ImageBitmap | undefined> = [];
  // 每个人的方块预先合成好：[人][0..3 = 各区域色圈 + 色罩, 4 = 白圈无色罩]，一帧里每块只画一次
  private sprites: Array<Array<ImageBitmap | undefined>> = [];
  private spriteSettings: RenderingContextSettings | undefined = undefined;
  private avatarX: Float64Array;
  private avatarY: Float64Array;
  private avatarSlotX: Float64Array;
  private avatarSlotY: Float64Array;
  private avatarProgress: Float64Array;
  private avatarEase: Float64Array;
  private offsetX: Float32Array;
  private offsetY: Float32Array;
  private velocityX: Float32Array;
  private velocityY: Float32Array;
  private glow: Float32Array;
  private landedSeen: number = 0;
  private dragging: boolean = false;
  private downX: number = 0;
  private downY: number = 0;
  private lastElapsed: number = 0;

  constructor(model: ReplayModel, startAt: number, reduceMotion: boolean) {
    this.model = model;
    this.reduceMotion = reduceMotion;
    const n = model.tiles.length;
    this.offsetX = new Float32Array(n);
    this.offsetY = new Float32Array(n);
    this.velocityX = new Float32Array(n);
    this.velocityY = new Float32Array(n);
    this.glow = new Float32Array(n);
    const people = model.people.length;
    this.avatarX = new Float64Array(people);
    this.avatarY = new Float64Array(people);
    this.avatarSlotX = new Float64Array(people);
    this.avatarSlotY = new Float64Array(people);
    this.avatarProgress = new Float64Array(people);
    this.avatarEase = new Float64Array(people);
    this.elapsed = startAt;
    this.lastElapsed = startAt;
    this.playing = startAt < model.endAt;
    this.bitmaps = model.people.map((): ImageBitmap | undefined => undefined);
  }

  /** 换头像：同时把用到的「头像 + 色圈 + 色罩」合成成小图，之后每块只做一次 drawImage。 */
  setBitmaps(list: Array<ImageBitmap | undefined>, settings: RenderingContextSettings): void {
    this.bitmaps = list;
    this.spriteSettings = settings;
    this.releaseSprites();
    const model = this.model;
    this.sprites = model.people.map((): Array<ImageBitmap | undefined> => [undefined, undefined, undefined, undefined, undefined]);
    for (const tile of model.tiles) {
      if (this.sprites[tile.personIndex][tile.region] === undefined) {
        this.sprites[tile.personIndex][tile.region] = this.makeSprite(tile.personIndex, tile.region);
      }
    }
    for (const entry of model.people) {
      this.sprites[entry.index][4] = this.makeSprite(entry.index, 4);
    }
  }

  releaseSprites(): void {
    for (const group of this.sprites) {
      for (const sprite of group) {
        sprite?.close();
      }
    }
    this.sprites = [];
  }

  private makeSprite(personIndex: number, variant: number): ImageBitmap | undefined {
    const bmp = this.bitmaps[personIndex];
    if (bmp === undefined || this.spriteSettings === undefined) {
      return undefined;
    }
    const off = new OffscreenCanvas(SPRITE_PX, SPRITE_PX);
    const c = off.getContext('2d', this.spriteSettings);
    const half = SPRITE_PX / 2;
    const ringColor = variant === 4 ? '#FFFFFF' : REGION_COLORS[variant];
    const inner = half * this.model.tileSize / 2 / (this.model.tileSize / 2 + RING_WIDTH);
    c.fillStyle = ringColor;
    c.beginPath();
    c.arc(half, half, half, 0, TAU);
    c.fill();
    c.save();
    c.beginPath();
    c.arc(half, half, inner, 0, TAU);
    c.clip();
    c.drawImage(bmp, half - inner, half - inner, inner * 2, inner * 2);
    const tint = variant === 4 ? 0 : REGION_TINT[variant];
    if (tint > 0) {
      c.globalAlpha = tint;
      c.fillStyle = ringColor;
      c.fillRect(0, 0, SPRITE_PX, SPRITE_PX);
    }
    c.restore();
    return off.transferToImageBitmap();
  }

  resize(width: number, height: number): void {
    this.width = width;
    this.height = height;
    this.unit = width / DESIGN_WIDTH;
  }

  /** 手指推方块的力度 0~1，声音的沙沙声按它走。 */
  rustleLevel(): number {
    if (!this.pointerOn || !this.dragging) {
      return 0;
    }
    return clamp(Math.hypot(this.pointerVX, this.pointerVY) / 2500, 0, 1);
  }

  /** 离开时释放预合成图。 */
  release(): void {
    this.releaseSprites();
  }

  isFinished(): boolean {
    return this.elapsed >= this.model.landedAt;
  }

  // 选中某人时镜头上移、图标缩小，给底部详情卡让位。
  cameraProgress(): number {
    return this.camera;
  }

  /** 空闲（拼完、没人碰、镜头不动）时不必每帧重画，只在扫光和微闪需要时画。 */
  needsFastFrames(): boolean {
    return this.playing || this.scrubbing || this.pointerOn || this.dragging || this.elapsed < this.model.endAt ||
      Math.abs(this.camera - (this.selected >= 0 ? 1 : 0)) > 0.002 || this.hasMotion();
  }

  private hasMotion(): boolean {
    for (let i = 0; i < this.offsetX.length; i++) {
      if (Math.abs(this.offsetX[i]) > 0.3 || Math.abs(this.offsetY[i]) > 0.3 || this.glow[i] > 0.02) {
        return true;
      }
    }
    return false;
  }

  seek(ms: number): void {
    this.elapsed = clamp(ms, 0, this.model.endAt + 1);
    this.lastElapsed = this.elapsed;
    this.selected = -1;
    // 从新位置继续播时，已经落位的方块不再补发落位声
    let landed = 0;
    for (const tile of this.model.tiles) {
      if (this.elapsed >= tile.launchAt + TILE_FLIGHT_MS) {
        landed++;
      }
    }
    this.landedSeen = landed;
  }

  restart(): void {
    this.elapsed = 0;
    this.lastElapsed = 0;
    this.playing = true;
    this.selected = -1;
    this.landedSeen = 0;
  }

  /** 推进一帧，返回这一帧跨过的触发点（只在正向播放时有）。 */
  step(deltaMs: number): ReplayCueEvent[] {
    const dt = Math.min(0.05, deltaMs / 1000);
    this.clock += dt;
    this.ringRotation += dt * 0.1;
    const cues: ReplayCueEvent[] = [];
    if (this.playing && !this.scrubbing) {
      this.elapsed += deltaMs;
      if (this.elapsed >= this.model.endAt) {
        this.elapsed = this.model.endAt + 1;
        this.playing = false;
      }
      this.collectCues(this.lastElapsed, this.elapsed, cues);
    }
    this.lastElapsed = this.elapsed;
    const target = this.selected >= 0 ? 1 : 0;
    this.camera += (target - this.camera) * Math.min(1, dt * 7);
    this.stepTiles(dt);
    return cues;
  }

  private collectCues(from: number, to: number, out: ReplayCueEvent[]): void {
    const model = this.model;
    for (const entry of model.people) {
      const at = entry.arriveAt + FLY_MS;
      if (from < at && to >= at) {
        out.push({ kind: ReplayCue.Arrive, personIndex: entry.index, count: 0 });
      }
    }
    if (from < model.assembleAt && to >= model.assembleAt) {
      out.push({ kind: ReplayCue.Assemble, personIndex: -1, count: 0 });
    }
    let landed = 0;
    for (const tile of model.tiles) {
      if (to >= tile.launchAt + TILE_FLIGHT_MS) {
        landed++;
      }
    }
    if (landed > this.landedSeen) {
      out.push({ kind: ReplayCue.Land, personIndex: -1, count: landed });
      this.landedSeen = landed;
    }
    if (from < model.landedAt && to >= model.landedAt) {
      out.push({ kind: ReplayCue.Finish, personIndex: -1, count: 0 });
    }
  }

  private iconCenterX(): number {
    return this.width / 2;
  }

  private iconCenterY(): number {
    return this.height * CENTER_Y_RATIO - 100 * this.unit * this.camera;
  }

  private viewUnit(): number {
    return this.unit * (1 - 0.14 * this.camera);
  }

  private stepTiles(dt: number): void {
    const model = this.model;
    const cx = this.iconCenterX();
    const cy = this.iconCenterY();
    const su = ICON_SCALE * this.viewUnit();
    const radius = PUSH_RADIUS * this.unit;
    const decay = Math.exp(-dt * 1.6);
    for (let i = 0; i < model.tiles.length; i++) {
      const tile = model.tiles[i];
      if (this.elapsed < tile.launchAt + TILE_FLIGHT_MS) {
        this.offsetX[i] = 0;
        this.offsetY[i] = 0;
        this.velocityX[i] = 0;
        this.velocityY[i] = 0;
        this.glow[i] = 0;
        continue;
      }
      const tx = cx + tile.ix * su;
      const ty = cy + tile.iy * su;
      let vx = this.velocityX[i];
      let vy = this.velocityY[i];
      let ox = this.offsetX[i];
      let oy = this.offsetY[i];
      if (this.pointerOn) {
        const dx = tx + ox - this.pointerX;
        const dy = ty + oy - this.pointerY;
        const d = Math.hypot(dx, dy);
        if (d < radius) {
          const w = Math.pow(1 - d / radius, 2);
          const nx = d > 0.1 ? dx / d : 0;
          const ny = d > 0.1 ? dy / d : 1;
          vx += (nx * 1500 * w + this.pointerVX * 0.9 * w) * dt;
          vy += (ny * 1500 * w + this.pointerVY * 0.9 * w) * dt;
          this.glow[i] = Math.max(this.glow[i], 1 - d / radius);
        }
      }
      vx += (-SPRING_STIFFNESS * ox - SPRING_DAMPING * vx) * dt;
      vy += (-SPRING_STIFFNESS * oy - SPRING_DAMPING * vy) * dt;
      ox += vx * dt;
      oy += vy * dt;
      this.offsetX[i] = ox;
      this.offsetY[i] = oy;
      this.velocityX[i] = vx;
      this.velocityY[i] = vy;
      this.glow[i] *= decay;
    }
    if (this.pointerOn) {
      this.pointerVX *= 0.8;
      this.pointerVY *= 0.8;
    }
  }

  // ---------- 手势 ----------
  pointerDown(x: number, y: number): void {
    this.pointerOn = this.elapsed >= this.model.assembleAt;
    this.pointerX = x;
    this.pointerY = y;
    this.pointerVX = 0;
    this.pointerVY = 0;
    this.downX = x;
    this.downY = y;
    this.dragging = false;
  }

  pointerMove(x: number, y: number, deltaMs: number): void {
    if (!this.dragging && Math.hypot(x - this.downX, y - this.downY) > 6) {
      this.dragging = true;
    }
    const dt = Math.max(0.008, deltaMs / 1000);
    this.pointerVX = clamp((x - this.pointerX) / dt, -2500, 2500);
    this.pointerVY = clamp((y - this.pointerY) / dt, -2500, 2500);
    this.pointerX = x;
    this.pointerY = y;
  }

  /** 抬手：没拖动就是点按，返回点中的人（没点中返回 -1）；拖动过返回 -2。 */
  pointerUp(): number {
    const moved = this.dragging;
    this.pointerOn = false;
    this.dragging = false;
    if (moved) {
      return -2;
    }
    return this.hitPerson(this.downX, this.downY);
  }

  private hitPerson(x: number, y: number): number {
    const model = this.model;
    const unit = this.unit;
    if (this.elapsed >= model.landedAt) {
      const cx = this.iconCenterX();
      const cy = this.iconCenterY();
      const su = ICON_SCALE * this.viewUnit();
      let best = -1;
      let bestDistance = 20 * unit;
      for (let i = 0; i < model.tiles.length; i++) {
        const tile = model.tiles[i];
        const d = Math.hypot(cx + tile.ix * su + this.offsetX[i] - x, cy + tile.iy * su + this.offsetY[i] - y);
        if (d < bestDistance) {
          bestDistance = d;
          best = tile.personIndex;
        }
      }
      return best;
    }
    if (this.elapsed < model.assembleAt) {
      this.computeAvatars();
      for (const entry of model.people) {
        const i = entry.index;
        if (this.avatarProgress[i] >= 1 &&
          Math.hypot(this.avatarX[i] - x, this.avatarY[i] - y) < entry.size * this.viewUnit() / 2 + 10) {
          return i;
        }
      }
    }
    return -1;
  }

  // ---------- 绘制 ----------
  // 每帧算一次所有头像的位置，方块飞行和点选命中都读这几个数组，避免每块分配对象。
  private computeAvatars(): void {
    const vu = this.viewUnit();
    const cx = this.iconCenterX();
    const cy = this.iconCenterY();
    for (const entry of this.model.people) {
      const i = entry.index;
      const progress = clamp((this.elapsed - entry.arriveAt) / FLY_MS, 0, 1);
      const e = 1 - Math.pow(1 - progress, 3);
      const spread = 1 + (1 - e) * 1.5;
      const theta = entry.angle + (entry.galaxy ? 0.35 : 1) * this.ringRotation;
      const a = theta + (1 - e) * 0.9;
      this.avatarProgress[i] = progress;
      this.avatarEase[i] = e;
      this.avatarX[i] = cx + vu * entry.radiusX * spread * Math.cos(a);
      this.avatarY[i] = cy + vu * entry.radiusY * spread * Math.sin(a);
      this.avatarSlotX[i] = cx + vu * entry.radiusX * Math.cos(theta);
      this.avatarSlotY[i] = cy + vu * entry.radiusY * Math.sin(theta);
    }
  }

  private sweepValue(): number {
    if (this.reduceMotion) {
      return NaN;
    }
    const model = this.model;
    let phase = (this.elapsed - (model.landedAt - 250)) / 1200;
    if (!(phase >= 0 && phase <= 1) && this.elapsed >= model.endAt) {
      phase = (this.clock % 8) / 1.2;
    }
    if (phase < 0 || phase > 1) {
      return NaN;
    }
    return -160 + phase * 780;
  }

  private drawCircleImage(ctx: CanvasRenderingContext2D, bmp: ImageBitmap | undefined, x: number, y: number,
    r: number, fallback: string): void {
    ctx.save();
    ctx.beginPath();
    ctx.arc(x, y, r, 0, TAU);
    ctx.closePath();
    ctx.clip();
    if (bmp !== undefined) {
      ctx.drawImage(bmp, x - r, y - r, r * 2, r * 2);
    } else {
      ctx.fillStyle = fallback;
      ctx.fillRect(x - r, y - r, r * 2, r * 2);
    }
    ctx.restore();
  }

  draw(ctx: CanvasRenderingContext2D): void {
    const model = this.model;
    const w = this.width;
    const h = this.height;
    if (w <= 0 || h <= 0) {
      return;
    }
    ctx.clearRect(0, 0, w, h);
    const cx = this.iconCenterX();
    const cy = this.iconCenterY();
    const vu = this.viewUnit();
    const el = this.elapsed;
    const assembled = el >= model.assembleAt;

    this.computeAvatars();

    // 拼合前先给出图标轮廓：很淡的点
    if (!assembled) {
      const su = ICON_SCALE * vu;
      for (const dot of model.ghostDots) {
        const a = 0.16 + 0.1 * Math.sin(this.clock * 2 + dot.x * 0.05 + dot.y * 0.07);
        ctx.fillStyle = `rgba(255,255,255,${a.toFixed(3)})`;
        ctx.beginPath();
        ctx.arc(cx + dot.x * su, cy + dot.y * su, 1.5 * vu, 0, TAU);
        ctx.fill();
      }
    }

    this.drawAvatars(ctx);
    this.drawTiles(ctx);
    this.drawWaves(ctx);
  }

  private drawWaves(ctx: CanvasRenderingContext2D): void {
    const model = this.model;
    const cx = this.iconCenterX();
    const cy = this.iconCenterY();
    const vu = this.viewUnit();
    for (const delay of [0, 220]) {
      const t = this.elapsed - model.landedAt - delay;
      if (t < 0 || t > 1100) {
        continue;
      }
      const k = t / 1100;
      const eased = 1 - Math.pow(1 - k, 3);
      ctx.strokeStyle = `rgba(255,255,255,${(0.8 * (1 - k)).toFixed(3)})`;
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.arc(cx, cy, 150 * vu * (0.5 + 2.6 * eased), 0, TAU);
      ctx.stroke();
    }
  }

  private drawAvatars(ctx: CanvasRenderingContext2D): void {
    const model = this.model;
    const vu = this.viewUnit();
    const count = model.people.length;
    for (const entry of model.people) {
      const i = entry.index;
      const progress = this.avatarProgress[i];
      if (progress <= 0) {
        continue;
      }
      const ease = this.avatarEase[i];
      const x = this.avatarX[i];
      const y = this.avatarY[i];
      const leaveAt = model.assembleAt + (count > 1 ? 700 * i / (count - 1) : 0);
      const fade = 1 - clamp((this.elapsed - leaveAt) / 600, 0, 1);
      if (fade <= 0.01) {
        continue;
      }
      const dim = this.selected >= 0 && this.selected !== i ? 0.3 : 1;
      const alpha = Math.min(1, progress * 2.5) * fade * dim;
      const size = entry.size * vu * (0.35 + 0.65 * ease) * (1 - 0.25 * (1 - fade));
      const r = size / 2;
      // 飞行时的彗尾
      if (progress < 1) {
        const theta = entry.angle + (entry.galaxy ? 0.35 : 1) * this.ringRotation;
        for (let k = 1; k <= 3; k++) {
          const e = Math.max(0, ease - k * 0.07);
          const spread = 1 + (1 - e) * 1.5;
          const a = theta + (1 - e) * 0.9;
          ctx.globalAlpha = (0.4 - k * 0.1) * alpha;
          ctx.fillStyle = '#FFFFFF';
          ctx.beginPath();
          ctx.arc(this.iconCenterX() + vu * entry.radiusX * spread * Math.cos(a),
            this.iconCenterY() + vu * entry.radiusY * spread * Math.sin(a), r * (0.5 - k * 0.1), 0, TAU);
          ctx.fill();
        }
      }
      ctx.globalAlpha = alpha;
      this.drawCircleImage(ctx, this.bitmaps[i], x, y, r, entry.person.color);
      ctx.lineWidth = this.selected === i ? 3 : 2;
      ctx.strokeStyle = '#FFFFFF';
      ctx.setLineDash(entry.person.codeCount > 0 ? [] : [5, 4]);
      ctx.beginPath();
      ctx.arc(x, y, r, 0, TAU);
      ctx.stroke();
      ctx.setLineDash([]);
      // 落位时的波纹
      const since = this.elapsed - entry.arriveAt - FLY_MS;
      if (since > 0 && since < 620 && this.playing) {
        const k = since / 620;
        ctx.globalAlpha = 0.9 * (1 - k) * alpha;
        ctx.beginPath();
        ctx.arc(x, y, r * (1 + 1.1 * k), 0, TAU);
        ctx.stroke();
      }
      ctx.globalAlpha = alpha;
      if (progress >= 1 && entry.labelLevel > 0) {
        this.drawLabel(ctx, entry, x, y + r + 6 * vu, alpha);
      }
      ctx.globalAlpha = 1;
    }
  }

  private drawLabel(ctx: CanvasRenderingContext2D, entry: ReplayPerson, x: number, y: number, alpha: number): void {
    const vu = this.viewUnit();
    const big = entry.labelLevel === 2;
    ctx.fillStyle = `rgba(255,255,255,${(0.95 * alpha).toFixed(3)})`;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'top';
    ctx.font = `${big ? 600 : 500} ${(big ? 13 : 11) * vu}px sans-serif`;
    ctx.fillText(entry.person.name, x, y, 92 * vu);
    if (big) {
      ctx.fillStyle = `rgba(255,255,255,${(0.78 * alpha).toFixed(3)})`;
      ctx.font = `400 ${11 * vu}px sans-serif`;
      const total = entry.person.codeCount + entry.person.issueCount;
      ctx.fillText(`${total}`, x, y + 17 * vu, 92 * vu);
    }
  }

  private drawTiles(ctx: CanvasRenderingContext2D): void {
    const model = this.model;
    const cx = this.iconCenterX();
    const cy = this.iconCenterY();
    const vu = this.viewUnit();
    const su = ICON_SCALE * vu;
    const sweep = this.sweepValue();
    const hasSweep = !Number.isNaN(sweep);
    const baseRadius = model.tileSize / 2 * vu;
    const ringW = RING_WIDTH * vu;
    for (let i = 0; i < model.tiles.length; i++) {
      const tile: ReplayTile = model.tiles[i];
      const progress = clamp((this.elapsed - tile.launchAt) / TILE_FLIGHT_MS, 0, 1);
      if (progress <= 0) {
        continue;
      }
      const tx = cx + tile.ix * su;
      const ty = cy + tile.iy * su;
      let x = tx;
      let y = ty;
      let scale = 1;
      let alpha = 1;
      const flying = progress < 1;
      const owner = tile.personIndex;
      if (flying) {
        const e = easeInOut(progress);
        const ox = this.avatarSlotX[owner] + tile.jitterX * vu;
        const oy = this.avatarSlotY[owner] + tile.jitterY * vu;
        const dx = tx - ox;
        const dy = ty - oy;
        const len = Math.hypot(dx, dy) || 1;
        const bend = Math.sin(Math.PI * e) * tile.arc * vu;
        x = ox + dx * e + (-dy / len) * bend;
        y = oy + dy * e + (dx / len) * bend;
        scale = 0.3 + 0.7 * e;
        alpha = Math.min(1, progress * 5);
      } else {
        x += this.offsetX[i];
        y += this.offsetY[i];
      }
      const mine = this.selected === owner;
      // 扫光、手指经过、随机微闪、选中：色罩褪去，头像露出来
      let pop = 0;
      if (this.selected >= 0) {
        pop = mine ? 1 : 0;
      } else if (!flying) {
        pop = this.glow[i];
        if (hasSweep) {
          const px = x / this.unit;
          const py = (y - cy) / this.unit + 388;
          pop = Math.max(pop, Math.exp(-Math.pow((px * 0.8 + py * 0.6 - sweep) / 46, 2)));
        }
        if (!this.reduceMotion) {
          pop = Math.max(pop, Math.min(1, Math.max(0, Math.sin(this.clock * 1.1 + tile.phase * 3) - 0.93) * 12));
        }
      }
      scale *= 1 + (flying ? 0 : 0.38 * pop) + (mine ? 0.2 : 0);
      if (this.selected >= 0 && !mine) {
        alpha *= 0.28;
      }
      const radius = (baseRadius * scale + ringW);
      const sprites = this.sprites[owner];
      const base = flying || mine ? sprites[4] : sprites[tile.region];
      if (base === undefined) {
        continue;
      }
      ctx.globalAlpha = alpha;
      ctx.drawImage(base, x - radius, y - radius, radius * 2, radius * 2);
      if (!flying && !mine && pop > 0.03 && sprites[4] !== undefined) {
        ctx.globalAlpha = alpha * pop;
        ctx.drawImage(sprites[4], x - radius, y - radius, radius * 2, radius * 2);
      }
    }
    ctx.globalAlpha = 1;
  }
}
