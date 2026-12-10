import { dashboardSettings } from '../features/home/DashboardSettings';
import { BackupPage } from '../features/backup/BackupPage';
import { applyBackupPreferences } from '../client/BackupPreferences';
import { clearVpnNetworkSettingsCache } from '../client/VpnNetworkSettings';
import { GeneralPage } from '../features/tools/GeneralPage';
import { LogsPage } from '../features/tools/LogsPage';
import { common } from '@kit.AbilityKit';
import { accessibility } from '@kit.AccessibilityKit';
import { AppStorageV2 } from '@kit.ArkUI';
import { HdsBarStyle, HdsTabs, HdsTabsBarChangeMode, HdsAnimationMode, HdsTabsController, HdsTabsFloatingStyle } from '@kit.UIDesignKit';
import { appUpdateState } from '../client/AppUpdate';
import { backgroundKeep } from '../client/BackgroundKeep';
import { connection, Connection } from '../client/Connection';
import { DiagnosticFeedTarget } from '../client/Diagnostics';
import { generalSettingsState } from '../client/GeneralSettings';
import { traffic } from '../client/Traffic';
import { AppearanceState, appAppearance } from '../components/AppearanceState';
import {
  ROW_EXPAND_TIMEOUT_MS, RowExpandController, RowExpandLayer, RowExpandRect, destinationMask,
  isRectVisibleInHost, measureRowRect
} from '../components/RowExpandTransition';
import {
  DOCKED_BAR_HEIGHT, FLOATING_BAR_HEIGHT, FLOATING_BAR_MARGIN, TAB_LABEL_SIZE, hdsGlass
} from '../components/Theme';
import { ConnectionBar } from '../features/home/ConnectionBar';
import { ProfileItem, ProfileStore } from '../features/profiles/Profiles';
import { ProfilesPage } from '../features/profiles/ProfilesPage';
import { ProfileImportSheet } from '../features/profiles/ProfileImportSheet';
import { ProfileInstallInbox } from './ProfileInstallInbox';
import { ProxiesPage } from '../features/proxies/ProxiesPage';
import { AboutPage } from '../features/tools/AboutPage';
import { ContributorsPage } from '../features/tools/ContributorsPage';
import { AccessControlPage } from '../features/tools/AccessControlPage';
import { ExtensionsPage } from '../features/tools/ExtensionsPage';
import { LanSharingPage } from '../features/tools/LanSharingPage';
import { NetworkPage } from '../features/tools/NetworkPage';
import { RunPage } from '../features/tools/RunPage';
import { SpeedSubscriptionPage } from '../features/tools/SpeedSubscriptionPage';
import { ThemePage } from '../features/tools/ThemePage';
import { ToolRowGhost, ToolRowOrigin, ToolsEntry, toolRowCorners } from '../features/tools/ToolRowMeta';
import { ToolRoute } from '../features/tools/ToolRoutes';
import { ToolsPage } from '../features/tools/ToolsPage';
import { KernelResourcesPage } from '../features/resources/KernelResourcesPage';
import { ResourcesPage, ResourcesScope } from '../features/resources/ResourcesPage';
import { ConnectionsPage } from '../features/tools/ConnectionsPage';
import { RequestFeed } from '../features/tools/RecordLogic';
import { DnsPage } from '../features/tools/DnsPage';
import { DnsOverridesPage } from '../features/tools/DnsOverridesPage';
import { ProfileExtensionPage } from '../features/profiles/ProfileExtensionPage';
import { ProfileRuntimePreviewPage } from '../features/profiles/ProfileRuntimePreviewPage';
import { ScriptEditorPage } from '../features/profiles/ScriptEditorPage';
import { LocalProxiesPage } from '../features/profiles/LocalProxiesPage';
import { ScriptsPage } from '../features/profiles/ScriptsPage';
import { AddedRulesPage } from '../features/tools/AddedRulesPage';
import { RuleSetsPage } from '../features/tools/RuleSetsPage';
import { RuleTestPage } from '../features/tools/RuleTestPage';
import { TrafficStatsPage } from '../features/tools/TrafficStatsPage';
import { ProxyFiltersPage } from '../features/tools/ProxyFiltersPage';
import { IconSetPreviewPage, IconSetsPage } from '../features/tools/IconSetsPage';
import { AppIcon } from '../components/AppIcon';
import { WindowInsets, windowInsets } from '../components/WindowInsets';
import { DashboardTab } from './DashboardTab';
import { PipKeepHost } from './PipKeepHost';
import lazy { syncDesktopWidgets } from './DesktopWidgets';

enum Tab {
  Home,
  Proxies,
  Profiles,
  Tools
}

interface IconSetRouteArgument {
  id: string;
}

interface ScriptRouteArgument { id: string; }

interface ProfilePreviewRouteArgument {
  id: string;
  name: string;
}

interface ConnectionsRouteArgument {
  feed?: RequestFeed;
  query?: string;
}

interface LogsRouteArgument {
  initialView?: string;
}

interface ResourcesRouteArgument {
  scope?: ResourcesScope;
}

interface RuleTestRouteArgument {
  target?: string;
}

interface ActiveToolOrigin {
  destId: string;
  origin: ToolRowOrigin;
}

const TRANSITION_HOST_ID = 'main_transition_host';

@Entry
@ComponentV2
struct Index {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private tabAlpha: number = 1;
  @Local stack: NavPathStack = new NavPathStack();
  @Local tab: number = Tab.Home;
  // 滑动转场进行中的目标页签：仅用于提前唤醒代理页加载，不修改绑定给 HdsTabs.index 的 tab 以免打断滑动动画。
  @Local private enteringTab: number = -1;
  @Local foreground: boolean = true;
  @Local private mainVisible: boolean = true;
  @Local profiles: ProfileStore = new ProfileStore();
  @Local private installInbox: ProfileInstallInbox = AppStorageV2.connect(ProfileInstallInbox,
    () => new ProfileInstallInbox())!;
  @Local private installSource: string = '';
  @Local private installShown: boolean = false;
  @Local private installingProfile: boolean = false;
  @Local homeEditing: boolean = false;
  @Local closeEditSignal: number = 0;
  @Local proxySearching: boolean = false;
  @Local closeProxySearchSignal: number = 0;
  @Local toolsSearching: boolean = false;
  @Local closeToolsSearchSignal: number = 0;
  @Local conn: Connection = connection;
  @Local insets: WindowInsets = windowInsets();
  @Local miniBarExpanded: boolean = false;
  @Local reduceMotion: boolean = true;
  @Local private rowTransition: RowExpandController = new RowExpandController();
  @Local private ghostEntry: ToolsEntry | undefined = undefined;
  private pendingToolOrigin: ToolRowOrigin | undefined = undefined;
  private activeRootOrigin: ActiveToolOrigin | undefined = undefined;
  private reductionListener: (enabled: boolean) => void = (enabled: boolean): void => {
    this.reduceMotion = enabled;
    if (enabled) {
      if (this.tabAlpha !== 1) {
        this.getUIContext().animateTo({ duration: 0 }, () => { this.tabAlpha = 1; });
      }
      this.pendingToolOrigin = undefined;
      this.rowTransition.cancelImmediately();
      this.ghostEntry = undefined;
    }
  };
  private tabs: HdsTabsController = new HdsTabsController();
  // 每个页签一个 Scroller，绑定给 HdsTabs：首页之外的页面滚动时页签栏收起、连接条展开。
  private scrollers: Scroller[] = [new Scroller(), new ListScroller(), new ListScroller(), new Scroller()];
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
  private warmRequested: boolean = false;
  private proxiesPreloaded: boolean = false;
  private proxiesPreloadTimer: number = -1;
  private pipHost?: PipKeepHost;

  aboutToAppear(): void {
    this.reduceMotion = accessibility.isAnimationReduceEnabledSync();
    accessibility.onAnimationReduceStateChange(this.reductionListener);
    this.profiles.load(this.context);
    this.pipHost = new PipKeepHost(this.context, this.getUIContext());
    backgroundKeep.setPipHost(this.pipHost);
    this.conn.restore(this.context);
    applyBackupPreferences(this.context).then((changed: boolean): void => {
      if (changed) { this.backupChanged(); }
    }).catch((): void => {});
    this.conn.setDiagnosticsReceiverMounted(true);
    this.syncProfiles();
    this.scrollers.forEach((scroller: Scroller, index: number) => this.tabs.bindScroller(index, scroller));
  }

  aboutToDisappear(): void {
    this.cancelProxiesPreload();
    this.rowTransition.cancelImmediately();
    this.pendingToolOrigin = undefined;
    this.activeRootOrigin = undefined;
    this.ghostEntry = undefined;
    this.conn.setDiagnosticsReceiverMounted(false);
    this.foreground = false;
    accessibility.offAnimationReduceStateChange(this.reductionListener);
    this.scrollers.forEach((scroller: Scroller) => this.tabs.unbindScroller(scroller));
    traffic.stop('shell');
    this.conn.observe(this.context, false);
    this.profiles.setForeground(false);
    this.installInbox.finish();
    appUpdateState.setForeground(this.context, false);
    backgroundKeep.setPipHost(undefined);
    this.pipHost = undefined;
  }

  // 画中画状态卡由 BuilderNode 构建，不随系统深浅色或语言切换刷新，需手动下发。
  @Monitor('appStyle.configEpoch')
  refreshPipColors(): void {
    this.pipHost?.refreshColors();
  }

  @Monitor('installInbox.pending', 'foreground', 'profiles.loaded', 'profiles.loadError')
  showPendingInstall(): void {
    if (!this.foreground || !this.profiles.loaded || this.profiles.loadError !== '' || this.installSource !== '' ||
      this.installInbox.pending === '') { return; }
    this.installSource = this.installInbox.take();
    this.installShown = true;
  }

  private finishInstall(): void {
    this.installSource = '';
    this.installInbox.finish();
    this.showPendingInstall();
  }

  // 配置的更新由谁负责、要不要订阅 VPN 进程的推送，取决于连接状态和应用是否在前台（ADR-0009）。
  // @Monitor 不在初始化时触发，aboutToAppear 里先按缓存的状态调一次。
  @Monitor('conn.state', 'conn.hostState', 'conn.coreReady', 'foreground', 'profiles.loaded', 'profiles.loadError')
  syncProfiles(): void {
    this.conn.observe(this.context, this.foreground);
    if (!this.profiles.loaded) {
      return;
    }
    this.profiles.setCoreReady(this.conn.coreReady, this.conn.offlineWritable);
    // 交接：正在连接、正在断开时界面不发起新的更新。
    this.profiles.setForeground(this.foreground && !this.conn.busy);
    if (this.foreground && this.profiles.loadError === '' && !this.warmRequested) {
      this.warmRequested = true;
      this.conn.ensureReady(this.context, true).catch((): void => {});
    }
  }

  private backupChanged(): void {
    clearVpnNetworkSettingsCache();
    this.profiles.retryLoad();
    dashboardSettings.refresh(this.context).catch((): void => {});
    this.conn.restore(this.context);
    this.appStyle.load(this.context).catch((): void => {});
  }

  private activeProfile(): ProfileItem | undefined {
    return this.profiles.active();
  }

  private proxyProfileResolving(): boolean {
    if (!this.profiles.loaded) {
      return true;
    }
    return this.profiles.coreReady && this.profiles.running === '' &&
      this.profiles.current !== '' && this.profiles.applyError === '';
  }

  private cancelProxiesPreload(): void {
    if (this.proxiesPreloadTimer !== -1) {
      clearTimeout(this.proxiesPreloadTimer);
      this.proxiesPreloadTimer = -1;
    }
  }

  // 首屏就绪后延后挂载代理页签，让 ProxyBrowser 能在用户选完配置时后台预热，不影响冷启动耗时。
  private scheduleProxiesPreload(): void {
    if (this.proxiesPreloaded || this.proxiesPreloadTimer !== -1 || this.tab === Tab.Proxies) {
      return;
    }
    this.proxiesPreloadTimer = setTimeout((): void => {
      this.proxiesPreloadTimer = -1;
      if (!this.foreground || this.proxiesPreloaded) {
        return;
      }
      this.proxiesPreloaded = true;
      this.tabs.preloadItems([Tab.Proxies]).catch((): void => {
        this.proxiesPreloaded = false;
      });
    }, 350);
  }

  @Monitor('conn.state', 'conn.hostState', 'conn.allowLan', 'conn.configRevision', 'conn.forward', 'profiles.current')
  updateDesktopForms(): void {
    syncDesktopWidgets(this.context);
  }


  // 流量推送只在有人看的时候订阅：首页可见，或者连接条展开着。
  @Monitor('tab', 'foreground', 'miniBarExpanded', 'conn.state')
  syncTraffic(): void {
    const watching = this.foreground && this.miniBarExpanded;
    if (watching && this.conn.connected) {
      traffic.start(this.context.filesDir, 'shell');
    } else {
      traffic.stop('shell');
    }
  }

  onPageShow(): void {
    // 从后台经桌面图标切回时收起画中画小窗，保留退后台自动拉起；应用内手动点「开启小窗」不触发此处。
    if (!this.foreground && backgroundKeep.pipWindowVisible) {
      backgroundKeep.stopPipWindow().catch((): void => {});
    }
    this.foreground = true;
    appUpdateState.setForeground(this.context, true);
    this.scheduleProxiesPreload();
  }

  onPageHide(): void {
    this.cancelProxiesPreload();
    this.enteringTab = -1;
    this.warmRequested = false;
    this.foreground = false;
    appUpdateState.setForeground(this.context, false);
  }

  onBackPress(): boolean {
    if (this.tab === Tab.Home && this.homeEditing) {
      ++this.closeEditSignal;
      return true;
    }
    if (this.tab === Tab.Proxies && this.proxySearching) {
      ++this.closeProxySearchSignal;
      return true;
    }
    if (this.tab === Tab.Tools && this.toolsSearching) {
      ++this.closeToolsSearchSignal;
      return true;
    }
    return false;
  }

  // 往下看内容时展开连接条、收起页签栏，往回滚时恢复。滚动不会自动触发，要应用自己调控制器。
  private onScrollDirection(down: boolean): void {
    if (this.appStyle.floating && down !== this.miniBarExpanded) {
      this.tabs.applyMiniBarStyle(down ? HdsBarStyle.EXPAND : HdsBarStyle.COLLAPSE);
    }
  }

  private topInset(): number {
    return this.getUIContext().px2vp(this.insets.top);
  }

  private floatingStyle(): HdsTabsFloatingStyle | undefined {
    if (!this.appStyle.floating) { return undefined; }
    return {
      barBottomMargin: FLOATING_BAR_MARGIN,
      adaptToHandedness: true,
      systemMaterialEffect: hdsGlass(this.appStyle.glass),
      // 设置里关掉连接按钮就不放迷你栏，只剩页签。
      miniBar: this.appStyle.runButton ? {
        miniBarBuilder: () => this.MiniBar(),
        onBarStyleChange: (miniBarStyle: HdsBarStyle, _tabBarStyle: HdsBarStyle, _miniBarWidth: number,
          _tabBarWidth: number, _mode: HdsTabsBarChangeMode) => {
          this.miniBarExpanded = this.appStyle.floating && miniBarStyle === HdsBarStyle.EXPAND;
        }
      } : undefined
    };
  }

  private switchTab(index: number): void {
    if (index === this.tab) { return; }
    if (this.appStyle.motion === 'fade' && !this.reduceMotion) {
      const ui = this.getUIContext();
      ui.animateTo({ duration: 0 }, () => { this.tabAlpha = 0; this.tab = index; });
      ui.animateTo({ duration: 220, curve: Curve.EaseOut }, () => { this.tabAlpha = 1; });
    } else {
      this.tab = index;
    }
    if (index === Tab.Proxies) {
      this.proxiesPreloaded = true;
      this.cancelProxiesPreload();
    }
    if (index !== Tab.Home && this.homeEditing) { ++this.closeEditSignal; }
    if (index !== Tab.Tools && this.toolsSearching) { ++this.closeToolsSearchSignal; }
    this.onScrollDirection(false);
  }

  // 编辑首页组件时浮动栏滑出，让出屏幕底部。
  @Monitor('homeEditing')
  syncHomeBar(): void {
    if (this.homeEditing) {
      this.tabs.applyHideAnimation(HdsAnimationMode.CLICK_ANIMATION);
    } else {
      this.tabs.applyShowAnimation(HdsAnimationMode.CLICK_ANIMATION);
    }
  }

  @Monitor('appStyle.floating')
  resetMiniBar(): void {
    this.miniBarExpanded = false;
  }

  private openProfileExtension(profile: string): void {
    const argumentsForPage: ScriptRouteArgument = { id: profile };
    this.stack.pushPath({ name: ToolRoute.ProfileExtension, param: argumentsForPage });
  }

  private openProfileRuntimePreview(profile: string, name: string): void {
    const argumentsForPage: ProfilePreviewRouteArgument = { id: profile, name: name };
    this.stack.pushPath({ name: ToolRoute.ProfileRuntimePreview, param: argumentsForPage });
  }

  private openScriptEditor(id: string): void {
    const argumentsForPage: ScriptRouteArgument = { id: id };
    this.stack.pushPath({ name: ToolRoute.ScriptEditor, param: argumentsForPage });
  }

  private openIconSet(id: string): void {
    const argument: IconSetRouteArgument = { id: id };
    this.stack.pushPath({ name: ToolRoute.IconSetPreview, param: argument });
  }

  private openDiagnostic(target: DiagnosticFeedTarget, query: string = ''): void {
    if (target === 'dns') {
      this.stack.pushPath({ name: ToolRoute.Dns });
      return;
    }
    const argument: ConnectionsRouteArgument = { feed: target, query: query };
    this.stack.pushPath({ name: target === 'recent' ? ToolRoute.Requests : ToolRoute.Connections, param: argument });
  }

  private openAddRuleForTarget(target: string): void {
    const argument: RuleTestRouteArgument = { target: target };
    this.stack.pushPath({ name: ToolRoute.AddedRules, param: argument });
  }

  private openRuleTestForTarget(target: string): void {
    const argument: RuleTestRouteArgument = { target: target };
    this.stack.pushPath({ name: ToolRoute.RuleTest, param: argument });
  }

  private openToolRoute(route: ToolRoute, origin?: ToolRowOrigin): void {
    if (origin !== undefined && this.rowTransition.active) {
      return;
    }
    if (origin !== undefined && !this.reduceMotion && this.tab === Tab.Tools && this.stack.size() === 0) {
      this.pendingToolOrigin = origin;
      destinationMask.pendingHiddenRoute = route;
    } else {
      this.pendingToolOrigin = undefined;
      destinationMask.pendingHiddenRoute = '';
    }
    if (route === ToolRoute.Connections) {
      this.openDiagnostic('live');
      return;
    }
    if (route === ToolRoute.Requests) {
      this.openDiagnostic('recent');
      return;
    }
    this.stack.pushPath({ name: route });
  }

  private resolveCurrentToolRect(origin: ToolRowOrigin): RowExpandRect | undefined {
    const corners = toolRowCorners(origin.entry.route, generalSettingsState.saved.captureLogs);
    if (corners === undefined) {
      return undefined;
    }
    const ui = this.getUIContext();
    const fresh = measureRowRect(ui, origin.rowId, TRANSITION_HOST_ID, corners);
    if (fresh !== undefined) {
      return isRectVisibleInHost(fresh) ? fresh : undefined;
    }
    // 返回首帧 NavBar 尚未完成布局时沿用进入时记录的位置；若窗口尺寸已变（如旋转或分屏）则退回系统默认转场。
    try {
      const host = ui.getComponentUtils().getRectangleById(TRANSITION_HOST_ID);
      if (host !== undefined && origin.rect.hostWidth > 0 && origin.rect.hostHeight > 0) {
        const curW = ui.px2vp(host.size.width);
        const curH = ui.px2vp(host.size.height);
        if (Math.abs(curW - origin.rect.hostWidth) > 1 || Math.abs(curH - origin.rect.hostHeight) > 1) {
          return undefined;
        }
      }
    } catch (e) {
      return undefined;
    }
    const fallback: RowExpandRect = {
      x: origin.rect.x,
      y: origin.rect.y,
      width: origin.rect.width,
      height: origin.rect.height,
      topRadius: corners.top,
      bottomRadius: corners.bottom,
      hostWidth: origin.rect.hostWidth,
      hostHeight: origin.rect.hostHeight
    };
    return isRectVisibleInHost(fallback) ? fallback : undefined;
  }

  private customRouteTransition(from: NavContentInfo, to: NavContentInfo,
    operation: NavigationOperation): NavigationAnimatedTransition | undefined {
    if (operation === NavigationOperation.PUSH && from.index === -1) {
      const pending = this.pendingToolOrigin;
      this.pendingToolOrigin = undefined;
      if (pending === undefined || this.reduceMotion || this.tab !== Tab.Tools ||
        to.name !== pending.entry.route || to.navDestinationId === undefined || to.navDestinationId === '') {
        destinationMask.pendingHiddenRoute = '';
        this.activeRootOrigin = undefined;
        return undefined;
      }
      const destId = to.navDestinationId;
      this.activeRootOrigin = { destId: destId, origin: pending };
      let token = 0;
      const animation: NavigationAnimatedTransition = {
        timeout: ROW_EXPAND_TIMEOUT_MS,
        transition: (proxy: NavigationTransitionProxy): void => {
          this.ghostEntry = pending.entry;
          token = this.rowTransition.beginOpen(pending.rect, destId, proxy);
        },
        onTransitionEnd: (_success: boolean): void => {
          this.rowTransition.onSystemEnd(token);
        }
      };
      return animation;
    }
    if (operation === NavigationOperation.POP && to.index === -1) {
      this.pendingToolOrigin = undefined;
      const tracked = this.activeRootOrigin;
      this.activeRootOrigin = undefined;
      if (tracked === undefined || this.reduceMotion || this.tab !== Tab.Tools ||
        from.navDestinationId !== tracked.destId) {
        destinationMask.clear();
        return undefined;
      }
      const initialRect = this.resolveCurrentToolRect(tracked.origin);
      if (initialRect === undefined) {
        destinationMask.clear();
        return undefined;
      }
      const destId = tracked.destId;
      const origin = tracked.origin;
      let token = 0;
      const animation: NavigationAnimatedTransition = {
        timeout: ROW_EXPAND_TIMEOUT_MS,
        transition: (proxy: NavigationTransitionProxy): void => {
          this.ghostEntry = origin.entry;
          const live = this.resolveCurrentToolRect(origin) ?? initialRect;
          token = this.rowTransition.beginClose(live, destId, proxy,
            (): RowExpandRect | undefined => this.resolveCurrentToolRect(origin));
        },
        onTransitionEnd: (_success: boolean): void => {
          this.rowTransition.onSystemEnd(token);
        }
      };
      return animation;
    }
    if (operation === NavigationOperation.REPLACE && (from.index <= 0 || to.index <= 0)) {
      this.pendingToolOrigin = undefined;
      this.activeRootOrigin = undefined;
      destinationMask.clear();
    }
    return undefined;
  }

  @Builder
  TransitionRowGhost() {
    if (this.ghostEntry !== undefined) {
      ToolRowGhost({ entry: this.ghostEntry, controller: this.rowTransition })
    }
  }

  @Builder
  Routes(name: string, param: Object) {
    if (name === ToolRoute.Run) {
      RunPage({ foreground: this.foreground, reduceMotion: this.reduceMotion })
    } else if (name === ToolRoute.LanSharing) {
      LanSharingPage({
        foreground: this.foreground,
        reduceMotion: this.reduceMotion,
        onOpenDevice: (ip: string): void => this.openDiagnostic('live', ip)
      })
    } else if (name === ToolRoute.Theme) {
      ThemePage({ reduceMotion: this.reduceMotion })
    } else if (name === ToolRoute.AccessControl) {
      AccessControlPage({ foreground: this.foreground, reduceMotion: this.reduceMotion,
        onClose: (): void => { this.stack.pop(); } })
    } else if (name === ToolRoute.General) {
      GeneralPage()
    } else if (name === ToolRoute.Logs) {
      LogsPage({
        foreground: this.foreground,
        reduceMotion: this.reduceMotion,
        initialView: param !== undefined ? ((param as LogsRouteArgument).initialView ?? '') : ''
      })
    } else if (name === ToolRoute.Extensions) {
      ExtensionsPage({ onOpen: (route: ToolRoute): void => { this.stack.pushPath({ name: route }); } })
    } else if (name === ToolRoute.Network) {
      NetworkPage({
        foreground: this.foreground,
        reduceMotion: this.reduceMotion
      })
    } else if (name === ToolRoute.SpeedSubscription) {
      SpeedSubscriptionPage({ foreground: this.foreground, reduceMotion: this.reduceMotion })
    } else if (name === ToolRoute.KernelResources) {
      KernelResourcesPage({
        foreground: this.foreground,
        reduceMotion: this.reduceMotion,
        onOpenResources: (scope: ResourcesScope): void => {
          const argument: ResourcesRouteArgument = { scope: scope };
          this.stack.pushPath({ name: ToolRoute.Resources, param: argument });
        },
        onOpenEvents: (): void => {
          const argument: LogsRouteArgument = { initialView: 'events' };
          this.stack.pushPath({ name: ToolRoute.Logs, param: argument });
        }
      })
    } else if (name === ToolRoute.DnsOverrides) {
      DnsOverridesPage({ foreground: this.foreground, reduceMotion: this.reduceMotion })
    } else if (name === ToolRoute.AddedRules) {
      AddedRulesPage({
        foreground: this.foreground,
        reduceMotion: this.reduceMotion,
        initialTarget: param !== undefined ? ((param as RuleTestRouteArgument).target ?? '') : ''
      })
    } else if (name === ToolRoute.LocalProxies) {
      LocalProxiesPage({ foreground: this.foreground })
    } else if (name === ToolRoute.RuleSets) {
      RuleSetsPage({ foreground: this.foreground })
    } else if (name === ToolRoute.ProxyFilters) {
      ProxyFiltersPage({ foreground: this.foreground })
    } else if (name === ToolRoute.IconSets) {
      IconSetsPage({ foreground: this.foreground, onPreview: (id: string): void => this.openIconSet(id) })
    } else if (name === ToolRoute.IconSetPreview) {
      IconSetPreviewPage({ setId: (param as IconSetRouteArgument).id })
    } else if (name === ToolRoute.Scripts) {
      ScriptsPage({ foreground: this.foreground, reduceMotion: this.reduceMotion,
        onEdit: (id: string): void => this.openScriptEditor(id) })
    } else if (name === ToolRoute.ScriptEditor) {
      ScriptEditorPage({ scriptId: (param as ScriptRouteArgument).id, foreground: this.foreground,
        onClose: (): void => { this.stack.pop(); } })
    } else if (name === ToolRoute.ProfileExtension) {
      ProfileExtensionPage({ profileId: (param as ScriptRouteArgument).id, currentProfile: this.profiles.current,
        foreground: this.foreground, onScripts: (): void => { this.stack.pushPath({ name: ToolRoute.Scripts }); },
        onStandardRules: (): void => { this.stack.pushPath({ name: ToolRoute.ProfileRules, param: param }); } })
    } else if (name === ToolRoute.ProfileRuntimePreview) {
      ProfileRuntimePreviewPage({ profileId: (param as ProfilePreviewRouteArgument).id,
        profileName: (param as ProfilePreviewRouteArgument).name, foreground: this.foreground })
    } else if (name === ToolRoute.ProfileRules) {
      AddedRulesPage({ profileId: (param as ScriptRouteArgument).id,
        foreground: this.foreground, reduceMotion: this.reduceMotion,
        onGlobalRules: (): void => { this.stack.pushPath({ name: ToolRoute.AddedRules }); } })
    } else if (name === ToolRoute.Resources) {
      ResourcesPage({
        foreground: this.foreground,
        scope: param !== undefined ? ((param as ResourcesRouteArgument).scope ?? 'all') : 'all',
        onScript: (id: string): void => this.openScriptEditor(id)
      })
    } else if (name === ToolRoute.Connections) {
      ConnectionsPage({
        foreground: this.foreground,
        initialFeed: 'live',
        initialQuery: param !== undefined ? ((param as ConnectionsRouteArgument).query ?? '') : '',
        onAddRule: (target: string): void => this.openAddRuleForTarget(target),
        onRuleTest: (target: string): void => this.openRuleTestForTarget(target)
      })
    } else if (name === ToolRoute.Requests) {
      ConnectionsPage({
        foreground: this.foreground,
        initialFeed: 'recent',
        initialQuery: param !== undefined ? ((param as ConnectionsRouteArgument).query ?? '') : '',
        onAddRule: (target: string): void => this.openAddRuleForTarget(target),
        onRuleTest: (target: string): void => this.openRuleTestForTarget(target)
      })
    } else if (name === ToolRoute.Dns) {
      DnsPage({
        foreground: this.foreground,
        onAddRule: (target: string): void => this.openAddRuleForTarget(target),
        onRuleTest: (target: string): void => this.openRuleTestForTarget(target)
      })
    } else if (name === ToolRoute.RuleTest) {
      RuleTestPage({
        foreground: this.foreground,
        initialTarget: param !== undefined ? ((param as RuleTestRouteArgument).target ?? '') : '',
        onAddRule: (target: string): void => this.openAddRuleForTarget(target)
      })
    } else if (name === ToolRoute.TrafficStats) {
      TrafficStatsPage({
        foreground: this.foreground,
        reduceMotion: this.reduceMotion,
        onAddRule: (target: string): void => this.openAddRuleForTarget(target),
        onRuleTest: (target: string): void => this.openRuleTestForTarget(target)
      })
    } else if (name === ToolRoute.Backup) {
      BackupPage({ reduceMotion: this.reduceMotion, onChanged: (): void => this.backupChanged() })
    } else if (name === ToolRoute.About) {
      AboutPage({
        foreground: this.foreground,
        reduceMotion: this.reduceMotion,
        onOpenContributors: (): void => { this.stack.pushPath({ name: ToolRoute.Contributors }); }
      })
    } else if (name === ToolRoute.Contributors) {
      ContributorsPage({ foreground: this.foreground, reduceMotion: this.reduceMotion })
    }
  }

  @Builder
  InstallSheet() {
    ProfileImportSheet({ store: this.profiles, initialSource: this.installSource,
      onBusy: (busy: boolean): void => { this.installingProfile = busy; },
      onClose: (): void => { if (!this.installingProfile) { this.installShown = false; } },
      onDone: (): void => {
        this.installShown = false;
        if (this.mainVisible) { this.tabs.changeIndex(Tab.Profiles); }
      } })
  }

  // 页签：设计稿图标集，选中换实心并用主题色。
  @Builder
  TabItem(icon: string, label: Resource, index: number) {
    Column({ space: 3 }) {
      AppIcon({
        name: icon, iconSize: 24, solid: this.tab === index,
        iconColor: this.tab === index ? this.appStyle.palette.brand : $r('sys.color.font_secondary')
      })
      Text(label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(TAB_LABEL_SIZE)
        .fontWeight(600)
        .fontColor(this.tab === index ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
    }
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .height('100%')
  }

  build() {
    // 动态换色走界面主题作用域，弹出的菜单可从宿主节点继承主题。
    WithTheme({ theme: this.appStyle.componentTheme }) {
      this.PageContent()
    }
  }

  @Builder
  PageContent() {
    // 窗口是沉浸式布局（EntryAbility）：背景和 Tabs 铺满整个窗口，悬浮栏的 barBottomMargin
    // 从屏幕底边算起；各页签用 TabPage 让开状态栏，内容从标题栏下面滚过去。
    Stack() {
      this.Backdrop()
      Navigation(this.stack) {
        HdsTabs({ barPosition: BarPosition.End, controller: this.tabs, index: this.tab }) {
          TabContent() {
            DashboardTab({
              store: this.profiles, scroller: this.scrollers[Tab.Home], topInset: this.topInset(),
              visible: this.tab === Tab.Home && this.foreground && this.mainVisible, closeEditSignal: this.closeEditSignal,
              onEditingChanged: (editing: boolean) => { this.homeEditing = editing; },
              onOpenProfiles: () => this.tabs.changeIndex(Tab.Profiles),
              onOpenResources: (): void => { this.stack.pushPath({ name: ToolRoute.Resources }); },
              onOpenDiagnostic: (target: DiagnosticFeedTarget): void => this.openDiagnostic(target),
              onRuntimePreview: (profile: string, name: string): void => this.openProfileRuntimePreview(profile, name)
            })
          }
          .tabBar(this.TabItem('dashboard', $r('app.string.tab_home'), Tab.Home))
          .opacity(this.tabAlpha)

          TabContent() {
            ProxiesPage({
              scroller: this.scrollers[Tab.Proxies],
              topInset: this.topInset(),
              visible: this.foreground && (this.tab === Tab.Proxies || this.enteringTab === Tab.Proxies),
              profileId: this.activeProfile()?.id ?? '',
              profileReady: this.profiles.ready && (this.conn.coreReady || !this.profiles.summaryPending),
              profileResolving: this.proxyProfileResolving(),
              summary: this.profiles.summary,
              online: this.conn.coreReady,
              offlineWritable: this.conn.offlineWritable,
              onOpenProfiles: () => this.tabs.changeIndex(Tab.Profiles),
              onScrollDirection: (down: boolean) => this.onScrollDirection(down),
              closeSearchSignal: this.closeProxySearchSignal,
              onSearchingChanged: (searching: boolean): void => { this.proxySearching = searching; }
            })
          }
          .tabBar(this.TabItem('proxies', $r('app.string.tab_proxies'), Tab.Proxies))
          .opacity(this.tabAlpha)

          TabContent() {
            ProfilesPage({
              scroller: this.scrollers[Tab.Profiles],
              onScrollDirection: (down: boolean) => this.onScrollDirection(down),
              store: this.profiles,
              topInset: this.topInset(),
              visible: this.foreground && this.tab === Tab.Profiles,
              reduceMotion: this.reduceMotion,
              onExtension: (profile: string): void => this.openProfileExtension(profile),
              onRuntimePreview: (profile: string, name: string): void => this.openProfileRuntimePreview(profile, name),
            })
          }
          .tabBar(this.TabItem('profiles', $r('app.string.tab_profiles'), Tab.Profiles))
          .opacity(this.tabAlpha)

          TabContent() {
            ToolsPage({
              scroller: this.scrollers[Tab.Tools],
              onScrollDirection: (down: boolean): void => this.onScrollDirection(down),
              topInset: this.topInset(),
              // 行展开/收回动画期间工具页仍露在屏幕外侧，延后退订避免「连接」等实时数值在首帧突然消失。
              visible: this.tab === Tab.Tools && this.foreground && (this.mainVisible || this.rowTransition.active),
              reduceMotion: this.reduceMotion,
              transitionHostId: TRANSITION_HOST_ID,
              closeSearchSignal: this.closeToolsSearchSignal,
              onSearchingChanged: (searching: boolean): void => { this.toolsSearching = searching; },
              onOpen: (route: ToolRoute, origin?: ToolRowOrigin): void => this.openToolRoute(route, origin)
            })
          }
          .tabBar(this.TabItem('tools', $r('app.string.tab_tools'), Tab.Tools))
          .opacity(this.tabAlpha)
        }
        .scrollable(false)
        .animationDuration(this.reduceMotion || this.appStyle.motion === 'fade' ? 0 : 300)
        .barOverlap(this.appStyle.floating)
        .barHeight(this.appStyle.floating ? FLOATING_BAR_HEIGHT : DOCKED_BAR_HEIGHT)
        .barBackgroundColor(this.appStyle.floating ? Color.Transparent : this.appStyle.palette.cardBackground)
        .vertical(false)
        .barFloatingStyle(this.floatingStyle())
        .onAnimationStart((_index: number, targetIndex: number): void => {
          this.enteringTab = !this.reduceMotion && this.appStyle.motion !== 'fade' && targetIndex !== this.tab
            ? targetIndex : -1;
        })
        .onChange((index: number) => {
          this.enteringTab = -1;
          this.switchTab(index);
        })
        // 不避让键盘：输入法弹出时页签栏留在键盘后面，不被顶到屏幕中间。
        .expandSafeArea([SafeAreaType.KEYBOARD])
        .height(LayoutPolicy.matchParent)
        .safeAreaPadding({ bottom: this.appStyle.floating ? 0 : this.getUIContext().px2vp(this.insets.bottom) })
        .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], this.appStyle.floating ?
          [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM] : [LayoutSafeAreaEdge.TOP])
      }
      .id(TRANSITION_HOST_ID)
      .expandSafeArea([SafeAreaType.KEYBOARD])
      // 转场蒙层跟随整页铺到状态栏背后，标题和按钮在各个 NavDestination 内避让。
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
      .backgroundColor(Color.Transparent)
      .mode(NavigationMode.Stack)
      .hideTitleBar(true)
      .hideToolBar(true)
      .onNavBarStateChange((visible: boolean): void => {
        this.mainVisible = visible;
        if (visible && !this.rowTransition.active && this.stack.size() === 0) {
          this.activeRootOrigin = undefined;
          this.pendingToolOrigin = undefined;
          destinationMask.clear();
        } else if (!visible && !this.rowTransition.active && this.pendingToolOrigin === undefined &&
          destinationMask.pendingHiddenRoute !== '') {
          destinationMask.pendingHiddenRoute = '';
        }
      })
      .customNavContentTransition((from: NavContentInfo, to: NavContentInfo,
        operation: NavigationOperation): NavigationAnimatedTransition | undefined => {
        return this.customRouteTransition(from, to, operation);
      })
      .navDestination(this.Routes)
      .bindSheet($$this.installShown, this.InstallSheet(), {
        scrollSizeMode: ScrollSizeMode.CONTINUOUS,
        height: SheetSize.LARGE, systemMaterial: this.appStyle.sheetMaterial(), showClose: false,
        onWillDismiss: (action: DismissSheetAction): void => { if (!this.installingProfile) { action.dismiss(); } },
        onDisappear: (): void => this.finishInstall()
      })
      if (this.rowTransition.active) {
        RowExpandLayer({
          controller: this.rowTransition,
          topInset: this.topInset(),
          ghost: (): void => this.TransitionRowGhost()
        })
      }
    }
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.KEYBOARD])
  }

  @Builder
  MiniBar() {
    ConnectionBar({
      expanded: this.miniBarExpanded,
      visible: this.foreground && this.mainVisible,
      profileId: this.activeProfile()?.id ?? '',
      motionEnabled: !this.reduceMotion,
      onOpen: () => this.tabs.changeIndex(Tab.Proxies)
    })
  }
  @Builder
  Backdrop() {
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor(this.appStyle.palette.pageBackground)
  }
}
