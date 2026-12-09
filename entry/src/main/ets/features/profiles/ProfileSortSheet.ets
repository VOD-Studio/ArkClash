import { LengthMetrics } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { KeyedListSource } from '../../components/KeyedListSource';
import {
  ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, SecondaryButton, sectionTransition, SETTLE_SPRING,
  SHEET_CARD_RADIUS
} from '../../components/SheetParts';
import { SymbolIcon } from '../../components/SymbolIcon';
import { HEADER_ACTION, PAGE_GUTTER } from '../../components/Theme';
import { hostOf } from '../../shared/profiles/Download';
import { describeError } from './ProfileErrors';
import { ProfileItem, ProfileStore } from './Profiles';

export interface ProfileSortRowItem {
  readonly key: string;
  readonly item: ProfileItem;
}

/** 返回将下标 from 移动到 to 后的新列表；下标越界或未变化时原样返回原引用。 */
export function profileSortMove<T>(items: T[], from: number, to: number): T[] {
  if (from < 0 || to < 0 || from >= items.length || to >= items.length || from === to) {
    return items;
  }
  const next = items.slice();
  const moved = next.splice(from, 1)[0];
  next.splice(to, 0, moved);
  return next;
}

/** 比较当前顺序与打开抽屉时的初始顺序是否发生变化。 */
export function profileSortDirty(initialIds: string[], currentIds: string[]): boolean {
  if (initialIds.length !== currentIds.length) {
    return true;
  }
  for (let index = 0; index < initialIds.length; index++) {
    if (initialIds[index] !== currentIds[index]) {
      return true;
    }
  }
  return false;
}

/**
 * 配置排序抽屉：固定标题与底部保存栏，中间列表经 KeyedListSource.moveQuietly
 * 静默同步拖拽结果，避免全量重载造成的跳动，并支持未保存修改的内联放弃确认。
 */
@ComponentV2
export struct ProfileSortSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require store: ProfileStore;
  @Param motion: boolean = true;
  @Param discardRequested: boolean = false;
  @Event onDirtyChange: (dirty: boolean) => void = (_dirty: boolean): void => {};
  @Event onSavingChange: (saving: boolean) => void = (_saving: boolean): void => {};
  @Event onResume: () => void = (): void => {};
  @Event onDiscard: () => void = (): void => {};
  @Event onSaved: () => void = (): void => {};
  @Event onCancel: () => void = (): void => {};
  @Local private entered: boolean = false;
  @Local private saving: boolean = false;
  @Local private dirty: boolean = false;
  @Local private firstId: string = '';
  @Local private lastId: string = '';
  @Local private draggingId: string = '';
  @Local private issue: ResourceStr = '';
  private initialIds: string[] = [];
  private order: ProfileSortRowItem[] = [];
  private rows: KeyedListSource<ProfileSortRowItem> = new KeyedListSource<ProfileSortRowItem>();
  private visible: boolean = false;

  aboutToAppear(): void {
    this.visible = true;
    this.entered = !this.motion;
    this.order = this.store.items.map((item: ProfileItem): ProfileSortRowItem => ({ key: item.id, item: item }));
    this.initialIds = this.order.map((row: ProfileSortRowItem): string => row.key);
    this.rows.replace(this.order);
    this.syncBoundaries();
  }

  aboutToDisappear(): void {
    this.visible = false;
  }

  private syncBoundaries(): void {
    this.firstId = this.order[0]?.key ?? '';
    this.lastId = this.order[this.order.length - 1]?.key ?? '';
    const nextDirty = profileSortDirty(this.initialIds, this.order.map((row: ProfileSortRowItem): string => row.key));
    if (this.dirty !== nextDirty) {
      this.dirty = nextDirty;
      this.onDirtyChange(nextDirty);
    }
  }

  private move(from: number, to: number): void {
    if (this.saving) {
      return;
    }
    const next = profileSortMove<ProfileSortRowItem>(this.order, from, to);
    if (next === this.order) {
      return;
    }
    // List 拖拽已完成视觉移位，只静默同步数据源，不触发全量重载。
    this.order = next;
    this.rows.moveQuietly(from, to);
    if (this.issue !== '') {
      this.issue = '';
    }
    if (this.discardRequested) {
      this.onResume();
    }
    this.syncBoundaries();
  }

  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    if (!this.dirty) {
      this.onSaved();
      return;
    }
    this.issue = '';
    this.saving = true;
    this.onSavingChange(true);
    const failure = await this.store.reorder(this.order.map((row: ProfileSortRowItem): string => row.key));
    this.saving = false;
    this.onSavingChange(false);
    if (!this.visible) {
      return;
    }
    if (failure === undefined) {
      this.dirty = false;
      this.onDirtyChange(false);
      this.onSaved();
    } else {
      this.issue = describeError(failure);
    }
  }

  @Builder
  Header() {
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text($r('app.string.profile_sort'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(20)
          .lineHeight(26)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.profile_sort_hint'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .lineHeight(18)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Button({ type: ButtonType.Circle }) {
        SymbolIcon({ symbol: $r('sys.symbol.xmark'), iconSize: 20, iconColor: $r('sys.color.icon_primary') })
      }
      .attributeModifier(HEADER_ACTION)
      .systemMaterial(this.appStyle.headerMaterial())
      .accessibilityText($r('app.string.action_close'))
      .enabled(!this.saving)
      .onClick((): void => this.onCancel())
    }
    .width('100%')
  }

  @Builder
  Actions() {
    // 两套操作叠在同一格里交替出现，避免切换时先撑出两份高度。
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.discardRequested) {
        Column({ space: 12 }) {
          NoteCard({ icon: $r('sys.symbol.exclamationmark_circle'), text: $r('app.string.profile_unsaved_message') })
          Row({ space: 10 }) {
            SecondaryButton({ label: $r('app.string.profile_keep_editing'), onPress: (): void => this.onResume() })
              .layoutWeight(1)
            SecondaryButton({
              label: $r('app.string.profile_discard'),
              danger: true,
              onPress: (): void => this.onDiscard()
            })
              .layoutWeight(1)
          }
          .width('100%')
        }
        .width('100%')
        .transition(sectionTransition(this.motion))
      } else {
        Column() {
          PrimaryButton({
            label: $r('app.string.action_save'),
            busy: this.saving,
            available: this.dirty,
            onPress: (): void => { this.save(); }
          })
        }
        .width('100%')
        .transition(sectionTransition(this.motion))
      }
    }
    .width('100%')
  }

  build() {
    Column() {
      Column() {
        this.Header()
      }
      .width('100%')
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 20, bottom: 14 })
      .opacity(this.entered ? 1 : 0)
      .translate({ y: this.entered ? 0 : ENTER_OFFSET })
      .animation(enterMotion(this.motion, 0))

      Column() {
        List({ space: 0 }) {
          LazyForEach(this.rows, (row: ProfileSortRowItem) => {
            ListItem() {
              ProfileSortRow({
                item: row.item,
                active: this.store.selectedId() === row.key,
                first: row.key === this.firstId,
                last: row.key === this.lastId,
                dragging: row.key === this.draggingId,
                motion: this.motion
              })
            }
          }, (row: ProfileSortRowItem): string => row.key)
            .onMove((from: number, to: number): void => this.move(from, to), {
              onLongPress: (index: number): void => {
                if (!this.saving) {
                  this.draggingId = this.order[index]?.key ?? '';
                }
              },
              onDrop: (_index: number): void => {
                this.draggingId = '';
              }
            })
        }
        .width('100%')
        .height('100%')
        .enabled(!this.saving)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .cachedCount(2, true)
        .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(16) })
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
        .contentStartOffset(4)
        .contentEndOffset(16)
        .accessibilityText($r('app.string.profile_sort_hint'))
      }
      .width('100%')
      .layoutWeight(1)
      .opacity(this.entered ? 1 : 0)
      .translate({ y: this.entered ? 0 : ENTER_OFFSET })
      .animation(enterMotion(this.motion, 1))

      if (this.issue !== '') {
        Column() {
          NoteCard({ icon: $r('sys.symbol.exclamationmark_triangle'), text: this.issue, error: true })
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 8 })
        .transition(sectionTransition(this.motion))
      }

      Column() {
        this.Actions()
      }
      .width('100%')
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 8, bottom: 24 })
      .opacity(this.entered ? 1 : 0)
      .translate({ y: this.entered ? 0 : ENTER_OFFSET })
      .animation(enterMotion(this.motion, 2))
    }
    .width('100%')
    .height('100%')
    .onAppear((): void => { this.entered = true; })
  }
}

@ComponentV2
@ReusableV2
struct ProfileSortRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require item: ProfileItem;
  @Param active: boolean = false;
  @Param first: boolean = false;
  @Param last: boolean = false;
  @Param dragging: boolean = false;
  @Param motion: boolean = true;

  private titleText(): string {
    return this.item.name || hostOf(this.item.url) || this.item.id;
  }

  private sourceLabel(): ResourceStr {
    if (this.item.isSubscription) {
      return $r('app.string.profile_source_subscription');
    }
    return this.item.type === 'custom' ? $r('app.string.dash_profile_custom_type') :
      $r('app.string.profile_source_local');
  }

  private settle(): AnimateParam {
    return this.motion ? { curve: SETTLE_SPRING } : { duration: 0 };
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text(this.titleText())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .lineHeight(22)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.active ? this.appStyle.palette.brand : $r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.sourceLabel())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(17)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Stack() {
          SymbolIcon({
            symbol: $r('sys.symbol.line_3_horizontal'),
            iconSize: 20,
            iconColor: this.dragging ? this.appStyle.palette.brand : $r('sys.color.font_secondary')
          })
        }
        .width(40)
        .height(40)
        .accessibilityText($r('app.string.profile_sort'))
      }
      .width('100%')
      .constraintSize({ minHeight: 62 })
      .padding({ left: 16, right: 8, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)

      if (!this.last) {
        Divider()
          .color(this.appStyle.palette.divider)
          .margin({ left: 16, right: 16 })
          .opacity(this.dragging ? 0 : 1)
      }
    }
    .width('100%')
    .backgroundColor(this.dragging ? this.appStyle.palette.selectionTonal : this.appStyle.palette.cardBackground)
    .borderRadius({
      topLeft: this.first || this.dragging ? SHEET_CARD_RADIUS : 0,
      topRight: this.first || this.dragging ? SHEET_CARD_RADIUS : 0,
      bottomLeft: this.last || this.dragging ? SHEET_CARD_RADIUS : 0,
      bottomRight: this.last || this.dragging ? SHEET_CARD_RADIUS : 0
    })
    .scale(this.dragging ? { x: 1.015, y: 1.015 } : { x: 1, y: 1 })
    .shadow(this.dragging ? { radius: 20, offsetY: 6, color: $r('app.color.dashboard_shadow') } : undefined)
    .animation(this.settle())
    .clip(true)
  }
}
