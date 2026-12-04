import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { accessibility } from '@kit.AccessibilityKit';
import { common } from '@kit.AbilityKit';
import { Connection, connection } from '../../client/Connection';
import { GeneralSettingsState, generalSettingsState } from '../../client/GeneralSettings';
import { TabPage } from '../../components/TabPage';
import { FLOATING_BAR_INSET, PAGE_GUTTER, TAB_HEADER_HEIGHT } from '../../components/Theme';
import { generalTestUrl } from '../../shared/GeneralSettings';
import { proxyNoticeLabel } from './ProxyNotice';
import { ProfileSummary } from '../../shared/profiles/Summary';
import { ProxyBrowser } from './Proxies';
import { ProxyEmpty, ProxyEmptyKind } from './ProxyEmpty';
import { ProxyGroupList } from './ProxyGroupList';
import { ProxyNodeActions } from './ProxyNodeActions';
import { PROXY_SEARCH_EXTENT, ProxySearchField } from './ProxySearchField';
import { ProxySkeleton } from './ProxySkeleton';
import { ProxyNoticeState } from './ProxyStateCard';
import {
  prepareSaveRuntimeProxy, proxySaveErrorText, resolveSaveProxyConflict, SaveProxyConflict
} from './ProxySaveToLibrary';
import { ProxyTabs } from './ProxyTabs';
import { ProxyToolbar } from './ProxyToolbar';
import { ProxyGroupView, ProxyNodeView } from './ProxyView';

@ComponentV2
export struct ProxiesPage {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require scroller: Scroller;
  @Param topInset: number = 0;
  @Param visible: boolean = false;
  @Param profileId: string = '';
  @Param summary: ProfileSummary | undefined = undefined;
  @Param profileReady: boolean = false;
  @Param online: boolean = false;
  @Param offlineWritable: boolean = false;
  @Param pickerMode: boolean = false;
  @Param initialGroup: string = '';
  @Event onScrollDirection: (down: boolean) => void = () => {};
  @Event onOpenProfiles: () => void = () => {};
  @Local browser: ProxyBrowser = new ProxyBrowser();
  @Local link: Connection = connection;
  @Local general: GeneralSettingsState = generalSettingsState;
  @Local boundScroller: Scroller = new Scroller();
  @Local reduceMotion: boolean = true;
  @Local saveConflictShown: boolean = false;
  @Local saveConflict: SaveProxyConflict | undefined = undefined;
  @Local actionsShown: boolean = false;
  @Local searchShown: boolean = false;
  @Local pageHeight: number = 0;
  @Local actionGroup: ProxyGroupView | undefined = undefined;
  @Local actionNode: ProxyNodeView | undefined = undefined;
  // 保存和登录会另起抽屉或跳出应用，等动作表收完再做。
  private afterActions: (() => void) | undefined = undefined;
  private saveConflictChoice: '' | 'overwrite' | 'rename' = '';
  private saveConflictGeneration: number = 0;
  private reductionListener: (enabled: boolean) => void = (enabled: boolean): void => {
    this.reduceMotion = enabled;
  };
  private availableWidth: number = 0;
  private scrollingDown: boolean = false;
  private savedProfile: string = '';
  private restoreListPending: boolean = true;
  private listOwner: string = '';
  private savingToLibrary: boolean = false;
  private saveConflictOpen: boolean = false;
  private saveGeneration: number = 0;

  aboutToAppear(): void {
    this.boundScroller = this.scroller;
    this.reduceMotion = accessibility.isAnimationReduceEnabledSync();
    accessibility.onAnimationReduceStateChange(this.reductionListener);
    if (!this.general.loaded) {
      this.general.load(this.getUIContext().getHostContext() as common.UIAbilityContext).catch((): void => {});
    }
    this.configureBrowser();
  }

  aboutToDisappear(): void {
    accessibility.offAnimationReduceStateChange(this.reductionListener);
    this.listOwner = '';
    this.saveGeneration++;
    this.browser.suspend();
  }

  @Monitor('visible', 'profileId', 'summary', 'profileReady', 'initialGroup', 'online', 'offlineWritable',
    'link.mode', 'link.bootId', 'link.coreReady', 'link.configRevision', 'general.saved')
  configureBrowser(): void {
    if (this.savedProfile !== this.profileId) {
      this.savedProfile = this.profileId;
      this.restoreListPending = true;
      this.searchShown = false;
      if (this.browser.query !== '') {
        this.browser.setQuery('');
      }
    }
    this.browser.configure({
      context: this.getUIContext().getHostContext() as common.UIAbilityContext,
      profile: this.profileId, summary: this.summary, ready: this.profileReady, visible: this.visible,
      online: this.link.coreReady, offlineWritable: this.offlineWritable,
      bootId: this.link.bootId, mode: this.link.mode === '' ? 'rule' : this.link.mode,
      configRevision: this.link.configRevision,
      picker: this.pickerMode, initialGroup: this.initialGroup,
      defaultTestUrl: generalTestUrl(this.general.saved)
    });
  }

  private toast(message: Resource): void {
    if (!this.visible || this.profileId === '') {
      return;
    }
    const ui = this.getUIContext();
    const context = ui.getHostContext();
    if (context !== undefined) {
      ui.getPromptAction().showToast({ message: context.resourceManager.getStringSync(message.id) });
    }
  }

  private toastMessage(message: ResourceStr): void {
    if (!this.visible || this.profileId === '') {
      return;
    }
    this.getUIContext().getPromptAction().showToast({ message: message });
  }

  private async saveNodeToLibrary(groupName: string, nodeId: string): Promise<void> {
    if (!this.visible || !this.link.coreReady || this.savingToLibrary || this.saveConflictOpen ||
      this.link.bootId === '' || this.link.configRevision <= 0) {
      return;
    }
    const generation = ++this.saveGeneration;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const bootId = this.link.bootId;
    const configRevision = this.link.configRevision;
    this.savingToLibrary = true;
    try {
      const result = await prepareSaveRuntimeProxy(context, bootId, configRevision, nodeId, groupName);
      if (!this.visible || generation !== this.saveGeneration) {
        return;
      }
      if (result.status === 'saved') {
        this.toastMessage($r('app.string.proxy_saved_to_library', result.savedName));
      } else if (result.conflict !== undefined) {
        this.presentSaveConflict(result.conflict, generation);
      }
    } catch (error) {
      if (this.visible && generation === this.saveGeneration) {
        this.toast(proxySaveErrorText((error as Error).message));
      }
    } finally {
      this.savingToLibrary = false;
    }
  }

  private presentSaveConflict(conflict: SaveProxyConflict, generation: number): void {
    if (!this.visible || this.saveConflictOpen || this.saveConflictShown) {
      return;
    }
    this.saveConflictOpen = true;
    this.saveConflict = conflict;
    this.saveConflictChoice = '';
    this.saveConflictGeneration = generation;
    this.saveConflictShown = true;
  }

  private handleSaveConflictDisappear(): void {
    this.saveConflictOpen = false;
    const conflict = this.saveConflict;
    const choice = this.saveConflictChoice;
    const generation = this.saveConflictGeneration;
    this.saveConflict = undefined;
    this.saveConflictChoice = '';
    if (!this.visible || conflict === undefined || choice === '' || generation !== this.saveGeneration) {
      return;
    }
    this.finishSaveConflict(conflict, choice, generation);
  }

  @Builder
  private SaveConflictOption(label: ResourceStr, icon: Resource, mode: 'overwrite' | 'rename') {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.NORMAL, stateEffect: true }) {
      Row({ space: 12 }) {
        SymbolGlyph(icon).fontSize(22).fontColor([$r('sys.color.font_primary')])
        Text(label)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(17)
          .lineHeight(24)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Start)
      }
      .width('100%')
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16, top: 16, bottom: 16 })
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(20)
    .onClick((): void => {
      this.saveConflictChoice = mode;
      this.saveConflictShown = false;
    })
  }

  @Builder
  private SaveConflictSheet() {
    Column({ space: 10 }) {
      if (this.saveConflict !== undefined) {
        Text($r('app.string.proxy_save_conflict_message', this.saveConflict.existingName))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .lineHeight(20)
          .fontColor($r('sys.color.font_secondary'))
          .width('100%')
          .padding({ left: 4, right: 4, bottom: 4 })
        this.SaveConflictOption($r('app.string.proxy_save_conflict_overwrite'),
          $r('sys.symbol.arrow_clockwise'), 'overwrite')
        this.SaveConflictOption($r('app.string.proxy_save_conflict_rename', this.saveConflict.suggestedName),
          $r('sys.symbol.plus_circle'), 'rename')
      }
      Button($r('app.string.action_cancel'))
        .fontFamily(this.appStyle.fontFamily)
        .width('100%')
        .constraintSize({ minHeight: 48 })
        .margin({ top: 4 })
        .buttonStyle(ButtonStyleMode.NORMAL)
        .onClick((): void => {
          this.saveConflictChoice = '';
          this.saveConflictShown = false;
        })
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 4, bottom: 24 })
  }

  private async finishSaveConflict(conflict: SaveProxyConflict, mode: 'overwrite' | 'rename',
    generation: number): Promise<void> {
    if (this.savingToLibrary) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.savingToLibrary = true;
    try {
      const savedName = await resolveSaveProxyConflict(context, conflict, mode);
      if (this.visible && generation === this.saveGeneration) {
        this.toastMessage(mode === 'overwrite' ?
          $r('app.string.proxy_saved_overwritten', savedName) :
          $r('app.string.proxy_saved_to_library', savedName));
      }
    } catch (error) {
      if (this.visible && generation === this.saveGeneration) {
        this.toast(proxySaveErrorText((error as Error).message));
      }
    } finally {
      this.savingToLibrary = false;
    }
  }

  @Monitor('browser.notice', 'browser.noticeVersion')
  showNotice(): void {
    if (this.browser.notice !== '') {
      this.toast(proxyNoticeLabel(this.browser.notice));
    }
  }

  @Monitor('browser.loadError')
  showLoadError(): void {
    if (this.browser.loadError && this.browser.stale) {
      this.toast($r('app.string.proxy_stale'));
    }
  }

  @Monitor('browser.appearance.error')
  showPreferenceError(): void {
    if (this.browser.preferenceError) {
      this.toast($r('app.string.proxy_preferences_failed'));
    }
  }

  @Monitor('browser.appearance.style')
  resetBoundScroller(): void {
    if (!this.pickerMode) {
      this.boundScroller = this.scroller;
      this.restoreListPending = true;
      this.restoreListScroll();
    }
    this.resizeNodes();
  }

  @Monitor('browser.groups')
  restoreListScroll(): void {
    if (this.restoreListPending && this.visible && !this.pickerMode &&
      this.browser.groups.length > 0 && this.listOwner === 'groups') {
      this.restoreListPending = false;
      this.scroller.scrollTo({ xOffset: 0, yOffset: this.browser.listOffsets.get(this.profileId) ?? 0, animation: false });
    }
  }

  private listReady(owner: string): void {
    this.listOwner = owner;
    this.boundScroller = this.scroller;
    this.restoreListScroll();
  }

  private listRelease(owner: string): void {
    if (this.listOwner === owner) {
      this.listOwner = '';
      this.restoreListPending = true;
    }
  }

  private didScroll(offset: number, source: ScrollSource, scroller: Scroller): void {
    if (scroller !== this.boundScroller ||
      (!this.pickerMode && this.listOwner === '')) {
      return;
    }
    if (this.listOwner === 'groups' && scroller === this.scroller) {
      this.browser.listOffsets.set(this.profileId, Math.max(0, scroller.currentOffset().yOffset + offset));
    }
    if (!this.visible || this.pickerMode || source === ScrollSource.EDGE_EFFECT) {
      return;
    }
    let down = this.scrollingDown;
    if (scroller.currentOffset().yOffset <= 0 && offset <= 0) {
      down = false;
    } else if ((source === ScrollSource.DRAG || source === ScrollSource.FLING) && Math.abs(offset) >= 2) {
      down = offset > 0;
    }
    if (down !== this.scrollingDown) {
      this.scrollingDown = down;
      this.onScrollDirection(down);
    }
  }

  private resizeNodes(): void {
    if (this.availableWidth > 0) {
      this.browser.resize(this.availableWidth - PAGE_GUTTER * 2 -
        (this.pickerMode ? 0 : 20));
    }
  }

  private presentActions(groupName: string, nodeId: string): void {
    const group = this.browser.groups.find((candidate: ProxyGroupView): boolean => candidate.name === groupName);
    const node = group?.nodes.find((candidate: ProxyNodeView): boolean => candidate.id === nodeId);
    if (!this.visible || this.actionsShown || group === undefined || node === undefined) {
      return;
    }
    this.afterActions = undefined;
    this.actionGroup = group;
    this.actionNode = node;
    this.actionsShown = true;
  }

  // 刷新后节点不在了，或页面已经离开，动作表跟着收起。
  @Monitor('browser.groups', 'visible')
  dismissStaleActions(): void {
    const group = this.actionGroup;
    const node = this.actionNode;
    if (this.actionsShown && (!this.visible || group === undefined || node === undefined ||
      !this.browser.groups.includes(group) || !group.nodes.includes(node))) {
      this.afterActions = undefined;
      this.actionsShown = false;
    }
  }

  private closeActions(then?: () => void): void {
    this.afterActions = then;
    this.actionsShown = false;
  }

  private handleActionsDisappear(): void {
    const then = this.afterActions;
    this.afterActions = undefined;
    this.actionsShown = false;
    this.actionGroup = undefined;
    this.actionNode = undefined;
    then?.();
  }

  @Builder
  private NodeActionSheet() {
    Column() {
      if (this.actionGroup !== undefined && this.actionNode !== undefined) {
        ProxyNodeActions({
          node: this.actionNode, groupType: this.actionGroup.type, active: this.visible,
          onTest: (): void => {
            const group = this.actionGroup?.name ?? '';
            const node = this.actionNode?.id ?? '';
            this.closeActions();
            this.browser.test(group, node);
          },
          onChoose: (): void => {
            const group = this.actionGroup?.name ?? '';
            const node = this.actionNode?.id ?? '';
            this.closeActions();
            this.browser.choose(group, node);
          },
          onLogin: (): void => {
            const group = this.actionGroup?.name ?? '';
            const node = this.actionNode?.id ?? '';
            this.closeActions((): void => { this.browser.loginTailscale(group, node); });
          },
          onSave: (): void => {
            const group = this.actionGroup?.name ?? '';
            const node = this.actionNode?.id ?? '';
            this.closeActions((): void => { this.saveNodeToLibrary(group, node); });
          }
        })
      }
    }
    .width('100%')
  }

  private motionEnabled(): boolean {
    return this.visible && !this.reduceMotion;
  }

  @Builder
  private titleToolbar() {
    ProxyToolbar({
      browser: this.browser,
      active: this.visible,
      motionEnabled: this.motionEnabled(),
      searching: this.searchShown,
      onSearch: (shown: boolean): void => this.showSearch(shown)
    })
  }

  private emptyKind(): ProxyEmptyKind {
    if (this.profileId === '') {
      return 'noProfile';
    }
    if (this.browser.query.trim() !== '') {
      return 'noMatch';
    }
    if (!this.link.coreReady) {
      return 'coreIdle';
    }
    return this.browser.loadError ? 'failed' : 'noGroups';
  }

  // 直连模式优先说明；否则只在没连接、但选择仍能保存时提示。
  private noticeState(): ProxyNoticeState {
    if (this.link.mode === 'direct') {
      return 'direct';
    }
    return !this.link.connected && !this.link.busy && !this.link.coreStarting &&
      (this.browser.online || this.browser.offlineWritable) ? 'offline' : '';
  }

  private async useRuleMode(): Promise<void> {
    try {
      await this.link.changeMode('rule');
      this.toast($r('app.string.proxy_rule_switched'));
    } catch (e) {
      this.toast($r('app.string.dash_mode_failed'));
    }
  }

  private showSearch(shown: boolean): void {
    this.searchShown = shown;
    if (!shown && this.browser.query !== '') {
      this.browser.setQuery('');
    }
    this.scroller.scrollTo({ xOffset: 0, yOffset: 0, animation: false });
  }

  private contentInset(): number {
    return this.topInset + TAB_HEADER_HEIGHT + (this.searchShown ? PROXY_SEARCH_EXTENT : 0);
  }

  @Builder
  private pageContent() {
    Stack({ alignContent: Alignment.Top }) {
    Column() {
      if (this.pickerMode) {
        ProxyToolbar({ browser: this.browser, pickerMode: true, active: this.visible,
          motionEnabled: this.motionEnabled() })
      }
      if (this.browser.groups.length === 0) {
        List({ scroller: this.scroller }) {
          ListItem() {
            if (!this.browser.loadError && (this.browser.loading || !this.profileReady) && this.profileId !== '') {
              ProxySkeleton({ motionEnabled: this.motionEnabled() })
            } else {
              Column() {
                ProxyEmpty({
                  kind: this.emptyKind(), motion: this.motionEnabled(),
                  available: !this.link.coreStarting,
                  onProfiles: (): void => this.onOpenProfiles(),
                  onStart: (): void => { this.browser.startCore(); },
                  onRetry: (): void => { this.browser.refresh(); }
                })
              }
              .width('100%')
              .height(Math.max(0, this.pageHeight - (this.pickerMode ? 0 : this.contentInset())))
            }
          }
        }
        .layoutWeight(1)
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
        .safeAreaPadding({ top: this.pickerMode ? 0 : this.contentInset() })
        .contentStartOffset(0)
        .contentEndOffset((this.appStyle.floating ? FLOATING_BAR_INSET : 16))
        .clipContent(ContentClipMode.BOUNDARY)
        .edgeEffect(EdgeEffect.Spring)
        .onWillScroll((offset: number, _state: ScrollState, source: ScrollSource): void => {
          if (this.listOwner === 'empty') { this.didScroll(offset, source, this.scroller); }
        })
        .onAppear((): void => this.listReady('empty'))
        .onDisAppear((): void => this.listRelease('empty'))
      } else if (this.pickerMode) {
        ProxyTabs({
          browser: this.browser, active: this.visible, profileId: this.profileId,
          contentInset: 0,
          motionEnabled: this.motionEnabled(),
          onNodeActions: (group: string, node: string): void => { this.presentActions(group, node); },
          onScrollerReady: (scroller: Scroller) => { this.listOwner = ''; this.boundScroller = scroller; },
          onListScroll: (offset: number, source: ScrollSource, scroller: Scroller) => this.didScroll(offset, source, scroller)
        })
          .layoutWeight(1)
      } else {
        ProxyGroupList({
          browser: this.browser, scroller: this.scroller, active: this.visible, pickerMode: this.pickerMode,
          contentInset: this.contentInset(),
          notice: this.noticeState(),
          modeBusy: this.link.modePending || this.link.busy,
          onRuleMode: (): void => { this.useRuleMode(); },
          motionEnabled: this.motionEnabled(),
          onNodeActions: (group: string, node: string): void => { this.presentActions(group, node); },
          onScrollerReady: (): void => this.listReady('groups'),
          onScrollerRelease: (): void => this.listRelease('groups'),
          onListScroll: (offset: number, source: ScrollSource) => this.didScroll(offset, source, this.scroller)
        })
          .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.pickerMode ? 8 : 0 })
      if (this.searchShown && !this.pickerMode) {
        ProxySearchField({
          query: this.browser.query,
          onQuery: (query: string): void => this.browser.setQuery(query),
          onClose: (): void => this.showSearch(false)
        })
          .margin({ top: this.topInset + TAB_HEADER_HEIGHT })
      }
    }
    .width('100%')
    .height('100%')
    .onSizeChange((_before: SizeOptions, after: SizeOptions): void => {
      this.availableWidth = Number(after.width);
      this.pageHeight = Number(after.height);
      this.resizeNodes();
    })
    // 一个节点只能挂一个 bindSheet，动作表挂在内容列上，和根节点的保存冲突抽屉分开。
    .bindSheet($$this.actionsShown, this.NodeActionSheet, {
      height: SheetSize.FIT_CONTENT, preferType: SheetType.BOTTOM, showClose: false,
      systemMaterial: this.appStyle.sheetMaterial(),
      onDisappear: (): void => { this.handleActionsDisappear(); }
    })
  }

  build() {
    Column() {
      if (this.pickerMode) {
        this.pageContent()
      } else {
        TabPage({
          title: $r('app.string.tab_proxies'),
          scroller: this.boundScroller,
          topInset: this.topInset,
          contentOwnsScroll: true,
          customTitle: true,
          titleContent: (): void => this.titleToolbar(),
          content: (): void => this.pageContent()
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.appStyle.palette.pageBackground)
    .bindSheet($$this.saveConflictShown, this.SaveConflictSheet, {
      title: { title: $r('app.string.proxy_save_conflict_title') },
      height: SheetSize.FIT_CONTENT, preferType: SheetType.BOTTOM,
      systemMaterial: this.appStyle.sheetMaterial(), showClose: true,
      onDisappear: (): void => { this.handleSaveConflictDisappear(); }
    })
  }
}
