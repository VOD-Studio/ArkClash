import { curves, UIUtils } from '@kit.ArkUI';
import { DASHBOARD_CARDS, dashboardCardHalf, dashboardDropOrder, DashboardSlot,
  dashboardSlots } from './DashboardLayout';

// 编辑态摆动的幅度和单程时长。
const TILT_ANGLE = 0.7;
const TILT_DURATION = 260;
// 相邻卡片错开起摆，避免整页同步晃动。
const TILT_STAGGER = 70;
// 换位前新落位至少要比当前落位近这么多。
const DROP_SLACK = 6;
// 手指进入上下边缘这个范围时页面自动滚动，越靠边越快。
const EDGE_ZONE = 72;
const EDGE_STEP = 12;
const EDGE_INTERVAL = 16;

export function dashboardCardNodeId(id: string): string {
  return `dash_card_${id}`;
}

export const DASHBOARD_GRID_ID = 'dash_card_grid';

/** 一张卡片在编辑态的位移、摆角和浮起状态。 */
@ObservedV2
export class DashboardCardMotion {
  @Trace x: number = 0;
  @Trace y: number = 0;
  @Trace tilt: number = 0;
  @Trace lifted: boolean = false;
}

interface DashboardOffset {
  x: number;
  y: number;
}

export interface DashboardDragBounds {
  top: number;
  bottom: number;
}

/**
 * 首页编辑态的拖动排序。拖动期间卡片顺序不变，只改位移：被拖卡片跟手，其余卡片弹向预排的落位；
 * 落定后才一次性提交新顺序并清零位移，手势所在节点不会在中途被重建。
 */
@ObservedV2
export class DashboardDrag {
  @Trace activeId: string = '';
  private motions: Map<string, DashboardCardMotion> = new Map<string, DashboardCardMotion>();
  private heights: Map<string, number> = new Map<string, number>();
  private origin: Map<string, DashboardSlot> = new Map<string, DashboardSlot>();
  private cards: string[] = [];
  private order: string[] = [];
  private width: number = 0;
  private gap: number = 0;
  private startX: number = 0;
  private startY: number = 0;
  private startScroll: number = 0;
  private fingerX: number = 0;
  private fingerY: number = 0;
  private bounds: DashboardDragBounds = { top: 0, bottom: 0 };
  private scrollTimer: number = -1;
  private settling: boolean = false;
  private generation: number = 0;
  private animated: boolean = true;
  private ui: UIContext | undefined = undefined;
  private scroller: Scroller | undefined = undefined;
  private commit: (cards: string[]) => void = (_cards: string[]): void => {};

  constructor() {
    for (const id of DASHBOARD_CARDS) {
      this.motions.set(id, new DashboardCardMotion());
    }
  }

  motion(id: string): DashboardCardMotion {
    return this.motions.get(id) as DashboardCardMotion;
  }

  attach(ui: UIContext, scroller: Scroller, commit: (cards: string[]) => void): void {
    this.ui = ui;
    this.scroller = scroller;
    this.commit = commit;
  }

  // 重新起摆；animated 为 false（减弱动态或系统关闭动画）时只归零。
  jiggle(cards: string[], editing: boolean, animated: boolean): void {
    const ui = this.ui;
    if (ui === undefined) {
      return;
    }
    // 零时长改同一属性以终止旧的无限动画。
    ui.animateTo({ duration: 0 }, (): void => {
      this.motions.forEach((motion: DashboardCardMotion): void => { motion.tilt = 0; });
      UIUtils.flushUIUpdates();
    });
    if (!editing || !animated) {
      return;
    }
    cards.forEach((id: string, index: number): void => {
      const motion = this.motion(id);
      const direction = index % 2 === 0 ? 1 : -1;
      ui.animateTo({ duration: 0 }, (): void => {
        motion.tilt = -TILT_ANGLE * direction;
        UIUtils.flushUIUpdates();
      });
      ui.animateTo({ duration: TILT_DURATION, delay: (index % 3) * TILT_STAGGER, iterations: -1,
        playMode: PlayMode.Alternate, curve: curves.cubicBezierCurve(0.37, 0, 0.63, 1) }, (): void => {
        motion.tilt = TILT_ANGLE * direction;
        UIUtils.flushUIUpdates();
      });
    });
  }

  pickUp(id: string, cards: string[], x: number, y: number, gap: number, bounds: DashboardDragBounds,
    animated: boolean): void {
    const ui = this.ui;
    if (ui === undefined || this.activeId !== '' || !cards.includes(id)) {
      return;
    }
    const utils = ui.getComponentUtils();
    this.width = ui.px2vp(utils.getRectangleById(DASHBOARD_GRID_ID).size.width);
    this.heights.clear();
    for (const card of cards) {
      this.heights.set(card, ui.px2vp(utils.getRectangleById(dashboardCardNodeId(card)).size.height));
    }
    this.gap = gap;
    this.cards = cards.slice();
    this.order = this.cards;
    this.origin = dashboardSlots(this.cards, this.heights, this.width, gap);
    this.startX = this.fingerX = x;
    this.startY = this.fingerY = y;
    this.startScroll = this.scroller?.currentOffset().yOffset ?? 0;
    this.bounds = bounds;
    this.animated = animated;
    this.settling = false;
    this.generation++;
    // 先停掉这张卡的摆动，浮起后保持端正。
    ui.animateTo({ duration: 0 }, (): void => {
      this.motion(id).tilt = 0;
      UIUtils.flushUIUpdates();
    });
    this.animate(curves.springMotion(0.28, 0.75), (): void => {
      this.activeId = id;
      this.motion(id).lifted = true;
    });
  }

  move(x: number, y: number): void {
    if (this.activeId === '' || this.settling) {
      return;
    }
    this.fingerX = x;
    this.fingerY = y;
    this.follow();
    this.autoScroll();
  }

  drop(): void {
    if (this.activeId === '' || this.settling) {
      return;
    }
    this.stopScroll();
    this.settling = true;
    const id = this.activeId;
    const generation = this.generation;
    const motion = this.motion(id);
    const target = this.slotOffset(this.order, id);
    if (!this.animated || this.ui === undefined) {
      this.finish();
      return;
    }
    UIUtils.flushUIUpdates();
    this.ui.animateTo({ curve: curves.springMotion(0.32, 0.82), onFinish: (): void => {
      if (generation === this.generation) {
        this.finish();
      }
    } }, (): void => {
      motion.x = target.x;
      motion.y = target.y;
      motion.lifted = false;
      UIUtils.flushUIUpdates();
    });
  }

  // 立即落定并提交预排顺序；编辑态结束时也走这里。flush 在 @Monitor 里必须为 false。
  finish(flush: boolean = true): void {
    if (this.activeId === '') {
      return;
    }
    const changed = this.order.join() !== this.cards.join();
    const order = this.order;
    this.reset();
    // 提交与清零在同一帧生效，卡片停在原处。
    this.commit(changed ? order : this.cards);
    if (flush) {
      UIUtils.flushUIUpdates();
    }
  }

  // 放弃本次拖动，卡片回到原位。
  reset(): void {
    this.stopScroll();
    this.generation++;
    this.settling = false;
    this.activeId = '';
    this.motions.forEach((motion: DashboardCardMotion): void => {
      motion.x = 0;
      motion.y = 0;
      motion.lifted = false;
    });
  }

  private animate(curve: ICurve, change: () => void): void {
    if (!this.animated || this.ui === undefined) {
      change();
      return;
    }
    UIUtils.flushUIUpdates();
    this.ui.animateTo({ curve: curve }, (): void => {
      change();
      UIUtils.flushUIUpdates();
    });
  }

  private slotOffset(order: string[], id: string): DashboardOffset {
    const from = this.origin.get(id);
    const to = dashboardSlots(order, this.heights, this.width, this.gap).get(id);
    return from === undefined || to === undefined ? { x: 0, y: 0 } : { x: to.x - from.x, y: to.y - from.y };
  }

  private follow(): void {
    const id = this.activeId;
    const slot = this.origin.get(id);
    if (slot === undefined) {
      return;
    }
    const motion = this.motion(id);
    const scrolled = (this.scroller?.currentOffset().yOffset ?? 0) - this.startScroll;
    // 整行卡片只有上下顺序，横向锁住。
    motion.x = dashboardCardHalf(id) ? this.fingerX - this.startX : 0;
    motion.y = this.fingerY - this.startY + scrolled;
    const next = dashboardDropOrder(this.order, id, slot.x + slot.width / 2 + motion.x,
      slot.y + slot.height / 2 + motion.y, this.heights, this.width, this.gap, DROP_SLACK);
    if (next === this.order) {
      return;
    }
    this.order = next;
    this.animate(curves.springMotion(0.32, 0.82), (): void => {
      for (const card of this.cards) {
        if (card !== id) {
          const offset = this.slotOffset(next, card);
          this.motion(card).x = offset.x;
          this.motion(card).y = offset.y;
        }
      }
    });
  }

  private edgeStep(): number {
    const above = this.bounds.top + EDGE_ZONE - this.fingerY;
    const below = this.fingerY - (this.bounds.bottom - EDGE_ZONE);
    // 只在手指朝边缘方向拖过时滚动，原地长按靠边的卡片不会自己滚走。
    if (above > 0 && this.fingerY < this.startY) {
      return -EDGE_STEP * Math.min(1, above / EDGE_ZONE);
    }
    if (below > 0 && this.fingerY > this.startY) {
      return EDGE_STEP * Math.min(1, below / EDGE_ZONE);
    }
    return 0;
  }

  private autoScroll(): void {
    if (this.scrollTimer !== -1 || this.edgeStep() === 0) {
      return;
    }
    this.scrollTimer = setInterval((): void => {
      const scroller = this.scroller;
      const step = this.edgeStep();
      if (scroller === undefined || step === 0 || (step < 0 && scroller.currentOffset().yOffset <= 0) ||
        (step > 0 && scroller.isAtEnd())) {
        this.stopScroll();
        return;
      }
      scroller.scrollBy(0, step);
      this.follow();
    }, EDGE_INTERVAL);
  }

  private stopScroll(): void {
    if (this.scrollTimer !== -1) {
      clearInterval(this.scrollTimer);
      this.scrollTimer = -1;
    }
  }
}
