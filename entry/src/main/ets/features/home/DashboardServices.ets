import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { common } from '@kit.AbilityKit';
import { connection, Connection } from '../../client/Connection';
import { AppGlyph } from '../../components/AppGlyph';
import { COMPACT_TITLE_LINE_HEIGHT, COMPACT_TITLE_SIZE, DASHBOARD_CARD, HEADER_ACTION, HEADER_GAP,
  HEADER_ICON_SIZE, PAGE_GUTTER, SHEET_HEADER_HEIGHT } from '../../components/Theme';
import { uiResourceText } from '../../components/ResourceText';
import { DashboardCardHeader } from './DashboardCardHeader';
import { DashboardServiceRow, serviceConnectivityLabel, serviceFailed, serviceLatency } from './DashboardServiceRow';
import { dashboardServiceState, DashboardServiceState } from './DashboardServiceState';
import { dashboardSettings, DashboardSettings } from './DashboardSettings';
import { serviceInfo, ServiceSlot } from './Services';

// 延迟达到这个值（毫秒）就按偏慢显示。
const SLOW_LATENCY_MS = 200;

@ComponentV2
export struct DashboardServices {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Param profileId: string = '';
  @Local conn: Connection = connection;
  @Local settings: DashboardSettings = dashboardSettings;
  @Local state: DashboardServiceState = dashboardServiceState;
  @Local details: boolean = false;
  @Local managing: boolean = false;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
  private manualGeneration: number = 0;

  aboutToAppear(): void {
    this.sync();
  }

  aboutToDisappear(): void {
    this.manualGeneration++;
    this.state.suspend();
  }

  @Monitor('visible', 'interactive', 'details', 'managing', 'settings.ready', 'settings.revision', 'profileId',
    'conn.routeRevision', 'conn.mode', 'conn.modePending', 'conn.sessionMode', 'conn.forward', 'conn.state')
  sync(): void {
    this.manualGeneration++;
    const route = `${this.profileId}:${this.conn.routeRevision}:${this.conn.mode}:` +
      `${this.conn.sessionMode}:${this.conn.forward}`;
    const ids = this.enabledIds();
    this.state.observe(this.context.filesDir, route, this.conn.connected,
      this.visible && this.interactive && this.settings.ready && !this.conn.busy && !this.conn.modePending && !this.managing,
      this.details ? ids : ids.slice(0, 4));
    if (!this.visible) {
      this.details = false;
      this.managing = false;
    }
  }

  private enabledSlots(): ServiceSlot[] {
    return this.settings.services.filter((slot: ServiceSlot): boolean => slot.visible);
  }

  private enabledIds(): string[] {
    return this.enabledSlots().map((slot: ServiceSlot): string => slot.id);
  }

  private async setVisible(id: string, visible: boolean): Promise<void> {
    if (this.settings.saving || this.settings.hasDraft) { return; }
    const slots = this.settings.services.map((slot: ServiceSlot): ServiceSlot => ({
      id: slot.id, visible: slot.id === id ? visible : slot.visible, legacy: slot.legacy, raw: slot.raw
    }));
    try {
      await this.settings.commit({ services: slots }, this.settings.revision);
    } catch (e) {
      // 首页统一消费 settings.failure，抽屉不重复提示。
    }
  }

  private async move(from: number, to: number): Promise<void> {
    if (this.settings.saving || this.settings.hasDraft) { return; }
    const slots = this.settings.services.slice();
    if (from < 0 || from >= slots.length || to < 0 || to >= slots.length || from === to) {
      return;
    }
    const moved = slots.splice(from, 1)[0];
    slots.splice(to, 0, moved);
    try {
      await this.settings.commit({ services: slots }, this.settings.revision);
    } catch (e) {
    }
  }

  private async run(ids: string[]): Promise<void> {
    if (!this.visible || !this.details || !this.interactive || this.conn.busy || this.conn.modePending || this.state.busy) {
      return;
    }
    const generation = ++this.manualGeneration;
    await this.state.run(ids);
    if (generation === this.manualGeneration && this.visible && this.details && this.state.failed) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.dash_probe_failed') });
    }
  }


  @Builder
  ServiceItem(slot: ServiceSlot) {
    DashboardServiceRow({
      slot: slot,
      result: this.state.results[slot.id],
      checking: this.state.busy && (this.state.busyIds.includes(slot.id) || this.state.results[slot.id] === undefined),
      failed: this.state.failed,
      canRun: !this.state.busy && !this.conn.busy && !this.conn.modePending,
      managing: this.managing,
      saving: this.settings.saving || this.settings.hasDraft,
      canDisable: this.enabledSlots().length > 1,
      shownOnDashboard: this.enabledIds().slice(0, 4).includes(slot.id),
      onToggle: (visible: boolean): void => { this.setVisible(slot.id, visible); },
      onRun: (): void => { this.run([slot.id]); }
    })
  }

  @Builder
  SheetHeader() {
    Row({ space: HEADER_GAP }) {
      Text(this.managing ? $r('app.string.dash_service_manage') : $r('app.string.card_services'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(COMPACT_TITLE_SIZE)
        .lineHeight(COMPACT_TITLE_LINE_HEIGHT)
        .fontWeight(600)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (!this.managing) {
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
          if (this.state.busy) {
            LoadingProgress().width(HEADER_ICON_SIZE).height(HEADER_ICON_SIZE).color(this.appStyle.palette.brand)
              .hitTestBehavior(HitTestMode.None)
          } else {
            AppGlyph({ name: 'sync', iconSize: HEADER_ICON_SIZE, iconColor: $r('sys.color.font_primary') })
          }
        }
        .attributeModifier(HEADER_ACTION)
        .systemMaterial(this.appStyle.headerMaterial())
        .enabled(!this.conn.busy && !this.conn.modePending)
        .accessibilityText(this.state.busy ? $r('app.string.action_cancel') : $r('app.string.dash_check_all'))
        .onClick((): void => {
          if (this.state.busy) {
            this.manualGeneration++;
            this.state.cancel();
          } else {
            this.run(this.enabledIds());
          }
        })
      }
      Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
        AppGlyph({ name: this.managing ? 'check' : 'edit', iconSize: HEADER_ICON_SIZE,
          iconColor: this.managing ? this.appStyle.palette.brand : $r('sys.color.font_primary') })
      }
      .attributeModifier(HEADER_ACTION)
      .systemMaterial(this.appStyle.headerMaterial())
      .enabled(!this.settings.saving && !this.settings.hasDraft)
      .accessibilityText(this.managing ? $r('app.string.dash_done') : $r('app.string.dash_service_manage'))
      .onClick((): void => { this.managing = !this.managing; })
      Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
        AppGlyph({ name: 'close', iconSize: HEADER_ICON_SIZE, iconColor: $r('sys.color.font_primary') })
      }
      .attributeModifier(HEADER_ACTION)
      .systemMaterial(this.appStyle.headerMaterial())
      .accessibilityText($r('app.string.action_close'))
      .onClick((): void => { this.details = false; })
    }
    .width('100%')
    .height(SHEET_HEADER_HEIGHT)
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
  }

  @Builder
  Details() {
    Column({ space: 8 }) {
      this.SheetHeader()
      List({ space: 0 }) {
        if (this.managing) {
          ForEach(this.settings.services, (slot: ServiceSlot): void => {
            ListItem() { this.ServiceItem(slot) }
          }, (slot: ServiceSlot): string => `${slot.id}:${slot.visible}`)
            .onMove((from: number, to: number): void => { this.move(from, to); })
        } else {
          ForEach(this.enabledSlots(), (slot: ServiceSlot): void => {
            ListItem() { this.ServiceItem(slot) }
          }, (slot: ServiceSlot): string => slot.id)
        }
      }
      .width('100%')
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .divider({ strokeWidth: 0.5, color: this.appStyle.palette.divider, startMargin: 64, endMargin: 16 })
      .enabled(!this.settings.saving && !this.settings.hasDraft)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .height('100%')
    .padding({ top: 8, bottom: 24 })
  }

  private dotColor(slot: ServiceSlot): ResourceColor {
    if (this.state.busyIds.includes(slot.id)) { return $r('sys.color.font_tertiary'); }
    const result = this.state.results[slot.id];
    if (result?.reachability === 'reachable') { return $r('app.color.status_connected'); }
    return result === undefined && !this.state.failed ? $r('sys.color.font_tertiary') : $r('app.color.warning');
  }

  // 数字延迟 200ms 以内用主色，更慢用告警色；没有延迟时显示状态文字，不可用类用错误色。
  private valueColor(slot: ServiceSlot, latency: number): ResourceColor {
    if (latency > 0) {
      return latency < SLOW_LATENCY_MS ? $r('sys.color.font_primary') : $r('app.color.warning');
    }
    const result = this.state.results[slot.id];
    if (result === undefined || this.state.busyIds.includes(slot.id)) { return $r('sys.color.font_tertiary'); }
    return serviceFailed(result) ? $r('app.color.status_error') : $r('app.color.warning');
  }

  /** 首页卡片里的单个服务：品牌图标带状态点，下面是大号延迟。 */
  @Builder
  ServiceCell(slot: ServiceSlot) {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        Stack() {
          if (serviceInfo(slot.id) !== undefined) {
            Image(serviceInfo(slot.id)?.icon)
              .width(22)
              .height(22)
              .objectFit(ImageFit.Contain)
          } else {
            Text(slot.id.slice(0, 1).toUpperCase()).fontFamily(this.appStyle.fontFamily).fontSize(16)
          }
        }
        .width(40)
        .height(40)
        .borderRadius(13)
        .backgroundColor($r('app.color.service_icon_background'))
        Circle({ width: 11, height: 11 })
          .fill(this.dotColor(slot))
          .stroke(this.appStyle.palette.cardBackground)
          .strokeWidth(2.5)
          .offset({ x: 3, y: 3 })
      }
      .width(40)
      .height(40)
      Row({ space: 1 }) {
        if (serviceLatency(this.state.results[slot.id]) > 0 && !this.state.busyIds.includes(slot.id)) {
          Text(serviceLatency(this.state.results[slot.id]).toString())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(serviceLatency(this.state.results[slot.id]) < SLOW_LATENCY_MS ? 17 : 14)
            .lineHeight(20)
            .fontWeight(600)
            .fontFeature('"tnum" on')
            .fontColor(this.valueColor(slot, serviceLatency(this.state.results[slot.id])))
            .maxLines(1)
          Text('ms')
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(11)
            .lineHeight(20)
            .fontColor($r('sys.color.font_tertiary'))
        } else {
          Text(this.state.failed && this.state.results[slot.id] === undefined ? $r('app.string.dash_probe_failed') :
            serviceConnectivityLabel(this.state.results[slot.id], this.state.busyIds.includes(slot.id)))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .lineHeight(20)
            .fontWeight(500)
            .fontColor(this.valueColor(slot, 0))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .constraintSize({ maxWidth: '100%' })
    }
    .width('25%')
    .padding({ left: 2, right: 2 })
    .accessibilityText(uiResourceText(this.getUIContext(), serviceInfo(slot.id)?.name ?? slot.id))
  }

  build() {
    Column({ space: 14 }) {
      DashboardCardHeader({ title: $r('app.string.card_services'), glyph: 'verified', chevron: true })
      Row() {
        ForEach(this.enabledSlots().slice(0, 4), (slot: ServiceSlot): void => {
          this.ServiceCell(slot)
        }, (slot: ServiceSlot): string => slot.id)
      }
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .onClick((): void => { if (this.interactive) { this.details = true; } })
    .bindSheet($$this.details, this.Details, {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      systemMaterial: this.appStyle.sheetMaterial(), showClose: false,
      onDisappear: (): void => { this.managing = false; }
    })
  }
}
