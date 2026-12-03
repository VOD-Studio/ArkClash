import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { common } from '@kit.AbilityKit';
import { accessibility } from '@kit.AccessibilityKit';
import { curves, LengthMetrics, UIUtils } from '@kit.ArkUI';
import { HdsNavigationMenuItemOptions } from '@kit.UIDesignKit';
import { TabPage } from '../../components/TabPage';
import { uiResourceText } from '../../components/ResourceText';
import { DiagnosticFeedTarget } from '../../client/Diagnostics';
import { DashboardConnections } from './DashboardConnections';
import { DashboardGroups } from './DashboardGroups';
import { DashboardLan } from './DashboardLan';
import { DashboardLanProxy } from './DashboardLanProxy';
import { dashboardCardHalf, DASHBOARD_CARDS,
  movedDashboardCards } from './DashboardLayout';
import { DashboardMemory } from './DashboardMemory';
import { DashboardUsage } from './DashboardUsage';
import { DashboardProfile } from './DashboardProfile';
import { DashboardServices } from './DashboardServices';
import { dashboardSettings, DashboardSettings } from './DashboardSettings';
import { DashboardVpn } from './DashboardVpn';
import { AppGlyph } from '../../components/AppGlyph';
import { DashboardAddSheet } from './DashboardAddSheet';
import { DashboardGrip } from './DashboardGrip';
import { DashboardLiveStatus } from './DashboardLiveStatus';
import { DashboardExit } from './DashboardExit';
import { DashboardHero } from './DashboardHero';
import { MaskPower } from './DashboardHeroColors';
import { DashboardSky } from './DashboardSky';
import { DashboardMiniRate, heroPin } from './DashboardMiniRate';
import { connection, Connection, ConnectionState } from '../../client/Connection';
import { HEADER_ACTION, HEADER_GAP, HEADER_ICON_SIZE, PAGE_GUTTER, TAB_HEADER_HEIGHT } from '../../components/Theme';

// 首屏视差在滚动 200vp 内完成，再往下只需记住已越过的位置，不再逐帧刷新首屏和天色。
const HERO_SCROLL_LIMIT = 320;
// 卡片面板顶部圆角，从首屏下方盖上来。
const SHEET_RADIUS = 28;
// 卡片之间的横纵间距，设计稿「首页」是 12。
const CARD_GAP = 12;
// 与 DASHBOARD_CARD 的圆角一致，编辑态描边沿卡片外沿走。
const CARD_RADIUS = 28;
// 添加完最后一张卡片后抽屉停留的时间。
const ADD_CLOSE_DELAY = 320;
const CONTENT_MAX_WIDTH = 560;
// 卡片面板顶边离标题栏不到这个距离时，眼罩已滚出视野，标题旁改显示实时速率。
const HERO_PIN_MARGIN = 40;
// 入场动画总长约 0.9 秒；结束后把各属性的动画参数还原，不影响之后的状态过渡和滚动跟手。
const ENTER_WINDOW = 1300;
const ENTER_SHEET_CURVE = curves.cubicBezierCurve(0.2, 0.8, 0.2, 1);

// 入场只在本次进程首次构建首页时播放，切页签回来走原生页签转场。
let homeEnterPlayed = false;

@ComponentV2
export struct HomePage {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require scroller: Scroller;
  @Param topInset: number = 0;
  @Param profileReady: boolean = false;
  @Param profileId: string = '';
  @Param profileName: string = '';
  @Param profileUpdatable: boolean = true;
  @Param profileSource: string = '';
  @Param profileProxyCount: number = -1;
  @Param profileRuleCount: number = -1;
  @Param routeRevision: string = '';
  @Param summaryGroups: string[] = [];
  @Param usedBytes: number = 0;
  @Param totalBytes: number = 0;
  @Param expireAt: number = 0;
  @Param visible: boolean = false;
  @Param closeEditSignal: number = 0;
  @Event onAddProfile: () => void = () => {};
  @Event onOpenProfiles: () => void = () => {};
  @Event onOpenProfile: () => void = (): void => { this.onOpenProfiles(); };
  @Event onOpenProxies: () => void = () => {};
  @Event onOpenNodes: (group: string) => void = (_group: string): void => {};
  @Event onTestLatency: (group: string) => void = (_group: string): void => {};
  @Param latencyTesting: boolean = false;
  @Param latencyRevision: number = 0;
  @Event onOpenResources: () => void = () => {};
  @Event onOpenDiagnostic: (target: DiagnosticFeedTarget) => void = (_target: DiagnosticFeedTarget): void => {};
  @Event onEditingChanged: (editing: boolean) => void = () => {};
  @Local settings: DashboardSettings = dashboardSettings;
  @Local editing: boolean = false;
  @Local private addShown: boolean = false;
  @Local displayedCards: string[] = [];
  @Local reduceMotion: boolean = true;
  @Local loadingSettings: boolean = false;
  @Local conn: Connection = connection;
  @Local heroScroll: number = 0;
  @Local pageWidth: number = 0;
  @Local entering: boolean = false;
  @Local private sheetShown: boolean = true;
  private heroHeight: number = 0;
  private enterTimer: number = -1;
  private addCloseTimer: number = -1;
  private readonly cardTransition: TransitionEffect = TransitionEffect.opacity(0)
    .combine(TransitionEffect.translate({ y: 8 }))
    .animation({ curve: curves.springMotion(0.3, 0.9) });
  private readonly controlTransition: TransitionEffect = TransitionEffect.opacity(0)
    .combine(TransitionEffect.scale({ x: 0.8, y: 0.8 }))
    .animation({ curve: curves.responsiveSpringMotion() });
  private reductionListener: (enabled: boolean) => void = (enabled: boolean): void => {
    this.reduceMotion = enabled;
  };
  private dragging: string = '';
  private appeared: boolean = false;
  private savingCards: boolean = false;
  private recoveryShown: boolean = false;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.appeared = true;
    this.reduceMotion = accessibility.isAnimationReduceEnabledSync();
    accessibility.onAnimationReduceStateChange(this.reductionListener);
    if (!homeEnterPlayed) {
      homeEnterPlayed = true;
      this.entering = !this.reduceMotion;
      this.sheetShown = !this.entering;
      if (this.entering) {
        this.enterTimer = setTimeout((): void => {
          this.enterTimer = -1;
          this.entering = false;
        }, ENTER_WINDOW);
      }
    }
    this.displayedCards = this.settings.cards;
    this.loadSettings();
  }

  aboutToDisappear(): void {
    this.appeared = false;
    if (this.enterTimer !== -1) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
    if (this.addCloseTimer !== -1) {
      clearTimeout(this.addCloseTimer);
      this.addCloseTimer = -1;
    }
    heroPin.pinned = false;
    accessibility.offAnimationReduceStateChange(this.reductionListener);
    this.onEditingChanged(false);
  }

  @Monitor('closeEditSignal')
  closeEditing(): void {
    this.editing = false;
  }

  @Monitor('editing')
  editingChanged(): void {
    if (!this.editing) {
      this.addShown = false;
    }
    this.onEditingChanged(this.editing);
  }


  @Monitor('settings.cards')
  updateDisplayedCards(): void {
    if (!this.savingCards) {
      this.displayedCards = this.settings.cards;
    }
  }

  private presentCards(): void {
    const cards = this.settings.cards;
    if (!this.appeared || !this.visible || !this.editing || this.reduceMotion || this.displayedCards.length === 0) {
      this.displayedCards = cards;
      return;
    }
    // Monitor 不能同步刷新 UI；只在用户保存完成后提交呈现动画。
    this.getUIContext().animateTo({ curve: curves.springMotion(0.3, 0.9) }, (): void => {
      this.displayedCards = cards;
      UIUtils.flushUIUpdates();
    });
  }

  @Monitor('settings.failure')
  settingsFailureChanged(): void {
    if (!this.appeared || !this.visible || this.settings.failure === '') { return; }
    this.getUIContext().getPromptAction().showToast({ message: this.settings.failure === 'conflict' ?
      $r('app.string.dash_save_conflict') : this.settings.failure === 'lastService' ?
      $r('app.string.dash_service_keep_one') : $r('app.string.dash_save_failed') });
  }

  private async loadSettings(): Promise<void> {
    if (this.settings.ready || this.loadingSettings) { return; }
    this.loadingSettings = true;
    try {
      await this.settings.load(this.context);
    } finally {
      this.loadingSettings = false;
    }
  }

  private editCards(): void {
    if (!this.appeared || !this.visible || this.settings.saving || this.loadingSettings) { return; }
    if (!this.settings.ready) { this.loadSettings(); return; }
    if (this.settings.hasDraft) { this.recoverDraft(); return; }
    this.setEditing(!this.editing);
  }

  private recoverDraft(): void {
    if (this.recoveryShown) { return; }
    this.recoveryShown = true;
    const nextEditing = !this.editing;
    let choice: 'retry' | 'discard' | undefined = undefined;
    this.getUIContext().showActionSheet({
      title: $r('app.string.profile_unsaved_title'),
      message: this.settings.failure === 'conflict' ? $r('app.string.dash_save_conflict') :
        $r('app.string.profile_unsaved_message'),
      alignment: DialogAlignment.Bottom, systemMaterial: this.appStyle.sheetMaterial(), autoCancel: true,
      sheets: [
        { title: $r('app.string.dash_retry_save'), action: (): void => { choice = 'retry'; } },
        { title: $r('app.string.profile_discard'), action: (): void => { choice = 'discard'; } }
      ],
      confirm: { value: $r('app.string.action_cancel'), defaultFocus: true, action: (): void => {} },
      onWillDismiss: (action: DismissDialogAction): void => action.dismiss(),
      onDidDisappear: (): void => {
        this.recoveryShown = false;
        if (!this.appeared || !this.visible || this.settings.saving) { return; }
        if (choice === 'discard') {
          this.settings.discardDraft();
          this.setEditing(nextEditing);
        } else if (choice === 'retry') {
          this.retrySave().then((saved: boolean): void => {
            if (saved && this.appeared && this.visible) { this.setEditing(nextEditing); }
          });
        }
      }
    });
  }

  // 编辑态右上角换成「完成」胶囊（见 HeaderActions），菜单只在浏览态提供铅笔。
  private menus(): HdsNavigationMenuItemOptions[] {
    if (this.editing) { return []; }
    return [{
      content: {
        label: !this.settings.ready && this.settings.failure !== '' ? $r('app.string.dash_retry') :
          $r('app.string.dash_edit_cards'),
        icon: $r('sys.symbol.pencil_line'),
        isEnabled: !this.settings.saving && !this.loadingSettings &&
          (this.settings.ready || this.settings.failure !== ''),
        action: (): void => { this.editCards(); }
      }
    }];
  }

  private async saveCards(cards: string[]): Promise<boolean> {
    if (!this.appeared || !this.visible || !this.editing || this.settings.saving || this.savingCards ||
      this.settings.hasDraft) {
      return false;
    }
    this.savingCards = true;
    try {
      await this.settings.commit({ cards: cards }, this.settings.revision);
      return true;
    } catch (e) {
      return false;
    } finally {
      this.savingCards = false;
      this.presentCards();
    }
  }


  private async addCard(id: string): Promise<void> {
    if (!await this.saveCards([...this.settings.cards, id]) || this.availableCards().length > 0) {
      return;
    }
    // 全部加完后让用户看到最后一张进了首页，再收起抽屉。
    this.addCloseTimer = setTimeout((): void => {
      this.addCloseTimer = -1;
      this.addShown = false;
    }, ADD_CLOSE_DELAY);
  }

  // 编辑态收起首屏和浮动栏；进入时先回到顶部，卡片不会因首屏收起而跳走。
  private setEditing(editing: boolean): void {
    if (editing) {
      this.scroller.scrollTo({ xOffset: 0, yOffset: 0 });
    }
    if (this.reduceMotion) {
      this.editing = editing;
      return;
    }
    this.getUIContext().animateTo({ curve: curves.springMotion(0.35, 0.95) }, (): void => {
      this.editing = editing;
      UIUtils.flushUIUpdates();
    });
  }

  private drop(target: string): void {
    if (this.dragging === '' || this.dragging === target) {
      return;
    }
    this.saveCards(movedDashboardCards(this.settings.cards, this.settings.cards.indexOf(this.dragging),
      this.settings.cards.indexOf(target)));
    this.dragging = '';
  }

  private availableCards(): string[] {
    return DASHBOARD_CARDS.filter((id: string): boolean => !this.settings.cards.includes(id));
  }

  private async retrySave(): Promise<boolean> {
    if (!this.appeared || !this.visible || this.settings.saving || this.savingCards || !this.settings.hasDraft) {
      return false;
    }
    this.savingCards = true;
    try {
      await this.settings.retryDraft();
      return true;
    } catch (e) {
      return false;
    } finally {
      this.savingCards = false;
      this.presentCards();
    }
  }


  // 卡片自上而下每层都是单子项的 Row，子项 alignSelf(Stretch) 撑满所在行：半宽并排的两张据此等高。
  @Builder
  EditableCard(id: string) {
    Row() {
      Row() { this.Card(id) }
        .width('100%')
        .alignSelf(ItemAlign.Stretch)
        .enabled(!this.editing)
      if (this.editing) {
        DashboardGrip()
          .position({ x: '100%', y: 0 })
          .markAnchor({ x: '100%', y: 0 })
          .translate({ x: -11.5, y: 17 })
          .transition(this.reduceMotion ? TransitionEffect.IDENTITY : this.controlTransition)
        // 骑在卡片左上角，外圈一道页面底色把它和卡片分开。
        Button({ type: ButtonType.Circle }) {
          AppGlyph({ name: 'remove', iconSize: 14, iconColor: Color.White })
        }
        .width(31)
        .height(31)
        .padding(0)
        .backgroundColor($r('app.color.dash_remove_background'))
        .border({ width: 2.5, color: this.appStyle.palette.pageBackground, radius: 16 })
        .enabled(!this.settings.saving && !this.settings.hasDraft)
        .accessibilityText($r('app.string.dash_remove'))
        .position({ x: 0, y: 0 })
        .translate({ x: -9.5, y: -9.5 })
        .onClick((): void => {
          this.saveCards(this.settings.cards.filter((card: string): boolean => card !== id));
        })
        .transition(this.reduceMotion ? TransitionEffect.IDENTITY : this.controlTransition)
      }
    }
    .width('100%')
    .alignSelf(ItemAlign.Stretch)
    .outline({ width: this.editing ? 1 : 0, color: this.appStyle.isDark ? '#0FFFFFFF' : '#14141E3C',
      radius: CARD_RADIUS })
    .draggable(this.editing && !this.settings.saving && !this.settings.hasDraft)
    .onDragStart((): DragItemInfo => {
      this.dragging = id;
      return { extraInfo: id };
    })
    .onDragEnd((): void => { this.dragging = ''; })
    .onDrop((): void => { if (this.editing) { this.drop(id); } })
    .accessibilityDescription(uiResourceText(this.getUIContext(), this.editing ? $r('app.string.dash_drag_hint') : ''))
    .transition(this.reduceMotion ? TransitionEffect.IDENTITY : this.cardTransition)
  }

  @Builder
  Card(id: string) {
    if (id === 'exit') {
      DashboardExit({ visible: this.visible, interactive: !this.editing })
    } else if (id === 'profile') {
      DashboardProfile({
        visible: this.visible, interactive: !this.editing, profileReady: this.profileReady, profileName: this.profileName,
        profileUpdatable: this.profileUpdatable, profileSource: this.profileSource, usedBytes: this.usedBytes,
        totalBytes: this.totalBytes, expireAt: this.expireAt, groupCount: this.profileReady ? this.summaryGroups.length : -1,
        proxyCount: this.profileProxyCount, ruleCount: this.profileRuleCount,
        onAdd: (): void => { this.onAddProfile(); }, onOpen: (): void => { this.onOpenProfiles(); },
        onDetails: (): void => { this.onOpenProfile(); }
      })
    } else if (id === 'groups') {
      DashboardGroups({ visible: this.visible, interactive: !this.editing, profileReady: this.profileReady,
        profileId: this.profileId, summaryGroups: this.summaryGroups, latencyRevision: this.latencyRevision,
        onOpen: (): void => { this.onOpenProxies(); },
        onOpenGroup: (group: string): void => { this.onOpenNodes(group); } })
    } else if (id === 'vpn') {
      DashboardVpn({ visible: this.visible, interactive: !this.editing })
    } else if (id === 'services') {
      DashboardServices({ visible: this.visible, interactive: !this.editing, profileId: this.profileId })
    } else if (id === 'connections') {
      DashboardConnections({ visible: this.visible, interactive: !this.editing,
        onOpen: (target: DiagnosticFeedTarget): void => { this.onOpenDiagnostic(target); } })
    } else if (id === 'lan') {
      DashboardLan({ visible: this.visible, interactive: !this.editing, routeRevision: this.routeRevision })
    } else if (id === 'lanp') {
      DashboardLanProxy({ visible: this.visible, interactive: !this.editing })
    } else if (id === 'memory') {
      DashboardMemory({ visible: this.visible, interactive: !this.editing })
    } else if (id === 'traffic') {
      DashboardUsage({ visible: this.visible })
    }
  }

  private power(): MaskPower {
    if (this.conn.connected) { return 'on'; }
    return this.conn.busy && this.conn.state !== ConnectionState.Disconnecting ? 'busy' : 'off';
  }

  private trackScroll(offset: number): void {
    const pinned = this.heroHeight > 0 && offset > this.heroHeight - HERO_PIN_MARGIN;
    if (pinned !== heroPin.pinned) {
      heroPin.pinned = pinned;
    }
    // 顶部下拉回弹的负偏移要保留，天色靠它跟手。
    const next = Math.min(HERO_SCROLL_LIMIT, offset);
    if (next !== this.heroScroll) {
      this.heroScroll = next;
    }
  }

  @Builder
  DashboardContent() {
    Column() {
      DashboardHero({
        visible: this.visible, interactive: !this.editing,
        motionEnabled: this.visible && !this.editing && !this.reduceMotion,
        profileReady: this.profileReady, profileId: this.profileId, scrollOffset: this.heroScroll,
        entering: this.entering,
        latencyTesting: this.latencyTesting, latencyRevision: this.latencyRevision,
        onOpenNodes: (group: string): void => { this.onOpenNodes(group); },
        onTestLatency: (group: string): void => { this.onTestLatency(group); }
      })
        .width('100%')
        .constraintSize({ maxWidth: CONTENT_MAX_WIDTH })
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
        .visibility(this.editing ? Visibility.None : Visibility.Visible)
        .onAreaChange((_previous: Area, current: Area): void => { this.heroHeight = Number(current.height); })
      Column() {
        this.Cards()
      }
      .width('100%')
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: PAGE_GUTTER })
      .borderRadius({ topLeft: SHEET_RADIUS, topRight: SHEET_RADIUS })
      .backgroundColor(this.appStyle.palette.pageBackground)
      // 上沿一道发丝线加柔影，面板和首屏背景同色时仍能看出是盖上来的一层；编辑态首屏收起，不需要。
      .border({ width: { top: this.editing ? 0 : 0.5 }, color: this.appStyle.isDark ? '#0DFFFFFF' : '#0D141E3C' })
      .shadow({ radius: this.editing ? 0 : 24, offsetY: -6, color: this.appStyle.isDark ? '#66000000' : '#14141E3C' })
      .opacity(this.sheetShown ? 1 : 0)
      .translate({ y: this.sheetShown ? 0 : 28 })
      .animation({ duration: this.entering ? 600 : 0, delay: this.entering ? 360 : 0, curve: ENTER_SHEET_CURVE })
      .onAppear((): void => { this.sheetShown = true; })
    }
    .width('100%')
  }

  @Builder
  AddButton() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 8 }) {
        AppGlyph({ name: 'add', iconSize: 20, iconColor: $r('sys.color.font_secondary') })
        Text($r('app.string.dash_add_cards'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15)
          .fontWeight(600)
          .fontColor($r('sys.color.font_secondary'))
      }
    }
    .width('100%')
    .height(64)
    .backgroundColor(Color.Transparent)
    .borderRadius(24)
    .border({ width: 1.5, style: BorderStyle.Dashed, color: this.appStyle.isDark ? '#24FFFFFF' : '#29141E3C',
      radius: 24 })
    .onClick((): void => { this.addShown = true; })
    .bindSheet($$this.addShown, this.AddSheet, {
      height: SheetSize.FIT_CONTENT, preferType: SheetType.BOTTOM, showClose: false,
      systemMaterial: this.appStyle.sheetMaterial()
    })
    .transition(this.reduceMotion ? TransitionEffect.IDENTITY : this.controlTransition)
  }

  @Builder
  AddSheet() {
    DashboardAddSheet({ cards: this.availableCards(), busy: this.settings.saving || this.settings.hasDraft,
      onAdd: (id: string): void => { this.addCard(id); } })
  }

  @Builder
  Cards() {
      if (this.settings.ready) {
        Column({ space: 12 }) {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Stretch,
            space: { cross: LengthMetrics.vp(CARD_GAP) } }) {
            ForEach(this.displayedCards, (id: string): void => {
              Row() { this.EditableCard(id) }
                .width(dashboardCardHalf(id) ? `calc(50% - ${CARD_GAP / 2}vp)` : '100%')
            }, (id: string): string => id)
          }
          .width('100%')
          if (this.editing) {
            this.AddButton()
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: CONTENT_MAX_WIDTH })
      } else if (this.settings.failure === '') {
        LoadingProgress().width(32).height(32)
      }
    }

  @Builder
  TitleRate() {
    if (!this.editing) {
      DashboardMiniRate({ motionEnabled: this.visible && !this.reduceMotion })
    }
  }

  @Builder
  HeaderActions() {
    if (this.editing) {
      Button(this.settings.saving ? $r('app.string.dash_saving') : $r('app.string.dash_done'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(15)
        .fontWeight(600)
        .height(38)
        .padding({ left: 18, right: 18 })
        .backgroundColor(this.appStyle.palette.brand)
        .fontColor(this.appStyle.palette.onBrand)
        .enabled(!this.settings.saving)
        .onClick((): void => { this.editCards(); })
    } else {
      Row({ space: HEADER_GAP }) {
        DashboardLiveStatus({ visible: this.visible, onOpenResources: (): void => this.onOpenResources() })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.waveform_path_ecg_square'))
            .fontSize(HEADER_ICON_SIZE)
            .fontColor([$r('sys.color.icon_primary')])
        }
        .attributeModifier(HEADER_ACTION)
        .systemMaterial(this.appStyle.headerMaterial())
        .accessibilityText($r('app.string.dash_records'))
        .onClick((): void => { this.onOpenDiagnostic('live'); })
      }
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      DashboardSky({ power: this.power(), contentTop: this.topInset + TAB_HEADER_HEIGHT, skyWidth: this.pageWidth,
        motionEnabled: this.visible && !this.reduceMotion, entering: this.entering, scrollOffset: this.heroScroll })
        .opacity(this.editing ? 0 : 1)
      TabPage({ title: this.editing ? $r('app.string.dash_edit_cards') : $r('app.string.tab_home'),
        topInset: this.topInset, scroller: this.scroller, content: (): void => this.DashboardContent(),
        gutter: 0, menus: this.menus(), headerAction: (): void => this.HeaderActions(),
        titleAccessory: (): void => this.TitleRate(),
        onScrollOffset: (offset: number): void => { this.trackScroll(offset); } })
    }
    .width('100%')
    .height('100%')
    .onAreaChange((_previous: Area, current: Area): void => { this.pageWidth = Number(current.width); })
  }
}
