import { FrameCallback, LengthMetrics, UIContext } from '@kit.ArkUI';
import { KeyedListSource } from './KeyedListSource';

export const RECORD_LIST_ANIMATION: AnimateParam = { duration: 220, curve: Curve.EaseOut };

export function recordListTransition(offsetY: number = 0): TransitionEffect {
  const fade = TransitionEffect.opacity(0);
  const effect = offsetY === 0 ? fade : fade.combine(TransitionEffect.translate({ y: offsetY }));
  // 新行从顶部长出：先淡入并从上方落下，同时从 0.96 弹到 1，其余行随之让位。
  return (offsetY === 0 ? effect : effect.combine(TransitionEffect.scale({ x: 0.96, y: 0.96 })))
    .animation({ duration: 180, curve: Curve.EaseOut });
}

export interface RecordViewportItem {
  key: string;
}

class RecordAfterLayout extends FrameCallback {
  private action: () => void;

  constructor(action: () => void) {
    super();
    this.action = action;
  }

  onIdle(_timeLeftInNano: number): void { this.action(); }
}

/** 诊断与抓包列表的视口锚点控制器：暂停跟随后在增量更新时保住当前可见首行不跳动。 */
export class RecordListViewport {
  readonly scroller: Scroller = new Scroller();
  private bound: boolean = false;
  private active: boolean = false;
  private generation: number = 0;
  private scheduled: boolean = false;
  private first: number = 0;
  private last: number = -1;
  private anchor: string = '';
  private anchorY: number = 0;
  private offset: number = 0;
  private skipPauseRestore: boolean = false;
  private topRequested: boolean = false;

  bind(active: boolean): void { this.bound = true; this.active = active; }
  release(): void { this.bound = false; this.scheduled = false; ++this.generation; }
  activate(active: boolean): void { this.active = active; this.scheduled = false; ++this.generation; }

  pauseForUser(): void {
    this.scheduled = false;
    this.skipPauseRestore = true;
    this.topRequested = false;
    ++this.generation;
  }

  captureCurrent<T extends RecordViewportItem>(source: KeyedListSource<T>, setAnchor: (key: string) => void): void {
    this.capture<T>(source, this.first, this.last, setAnchor);
  }

  isUserAway(delta: number, source: ScrollSource): boolean {
    if (!this.bound || !this.active) { return false; }
    const user = source === ScrollSource.DRAG || source === ScrollSource.FLING ||
      source === ScrollSource.OTHER_USER_INPUT || source === ScrollSource.SCROLL_BAR ||
      source === ScrollSource.SCROLL_BAR_FLING;
    if (!user || delta === 0) { return false; }
    this.scheduled = false;
    this.topRequested = false;
    ++this.generation;
    this.offset = this.scroller.currentOffset().yOffset;
    return Math.max(0, this.offset + delta) > 1;
  }

  capture<T extends RecordViewportItem>(source: KeyedListSource<T>, first: number, last: number,
    setAnchor: (key: string) => void): void {
    if (!this.bound || !this.active) { return; }
    this.first = first;
    this.last = last;
    if (this.scheduled || first < 0 || last < first || source.totalCount() === 0) { return; }
    let index = first;
    while (index <= last && index < source.totalCount() && source.getData(index).key.startsWith('group:')) { ++index; }
    if (index < 0 || index > last || index >= source.totalCount()) { return; }
    const rect = this.scroller.getItemRect(index);
    if (rect.height <= 0) { return; }
    this.anchor = source.getData(index).key;
    this.anchorY = rect.y;
    this.offset = this.scroller.currentOffset().yOffset;
    setAnchor(this.anchor);
  }

  reconcile<T extends RecordViewportItem>(ui: UIContext, source: KeyedListSource<T>,
    following: boolean, anchor: string, forceTop: boolean = false): void {
    if (!this.bound || !this.active) { return; }
    if (this.skipPauseRestore && !following && !forceTop) { this.skipPauseRestore = false; return; }
    this.skipPauseRestore = false;
    this.topRequested = this.topRequested || forceTop;
    const generation = ++this.generation;
    this.scheduled = true;
    ui.postFrameCallback(new RecordAfterLayout((): void => {
      if (!this.bound || !this.active || generation !== this.generation) { return; }
      this.scheduled = false;
      if (source.totalCount() === 0) { return; }
      const resetTop = this.topRequested;
      this.topRequested = false;
      if (following || resetTop) {
        this.anchor = '';
        this.anchorY = 0;
        if (this.offset !== 0 || resetTop) {
          this.offset = 0;
          this.scroller.scrollToIndex(0, false, ScrollAlign.START);
        }
        return;
      }
      const key = anchor === '' ? this.anchor : anchor;
      let index = source.values().findIndex((row: T): boolean => row.key === key);
      if (index < 0) { index = Math.min(this.first, source.totalCount() - 1); }
      const retained = source.getData(index).key === this.anchor;
      const desiredY = retained ? this.anchorY : 0;
      if (index >= this.first && index <= this.last) {
        const rect = this.scroller.getItemRect(index);
        if (rect.height > 0 && Math.abs(rect.y - desiredY) < 0.5) { return; }
      }
      this.anchor = source.getData(index).key;
      this.anchorY = desiredY;
      this.scroller.scrollToIndex(index, false, ScrollAlign.START,
        { extraOffset: LengthMetrics.vp(-desiredY) });
    }));
  }
}
