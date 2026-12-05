import { dashboardSettings } from '../features/home/DashboardSettings';
import { BackupPage } from '../features/backup/BackupPage';
import { applyBackupPreferences } from '../client/BackupPreferences';
import { clearVpnNetworkSettingsCache } from '../client/VpnNetworkSettings';
import { GeneralPage } from '../features/tools/GeneralPage';
import { LogsPage } from '../features/tools/LogsPage';
import { common } from '@kit.AbilityKit';
import { accessibility } from '@kit.AccessibilityKit';
import { AppStorageV2, SymbolGlyphModifier } from '@kit.ArkUI';
import { HdsBarStyle, HdsTabs, HdsTabsBarChangeMode, HdsAnimationMode, HdsTabsController, HdsTabsFloatingStyle } from '@kit.UIDesignKit';
import { appUpdateState } from '../client/AppUpdate';
import { connection, Connection } from '../client/Connection';
import { DiagnosticFeedTarget } from '../client/Diagnostics';
import { traffic } from '../client/Traffic';
import { AppearanceState, appAppearance } from '../components/AppearanceState';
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
import { ToolRoute } from '../features/tools/ToolRoutes';
import { ToolsPage } from '../features/tools/ToolsPage';
import { KernelResourcesPage } from '../features/resources/KernelResourcesPage';
import { ResourcesPage } from '../features/resources/ResourcesPage';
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
import { WindowInsets, windowInsets } from '../components/WindowInsets';
import { DashboardTab } from './DashboardTab';

enum Tab {
  Home,
  Proxies,
  Profiles,
  Tools
}

function tabBar(icon: Resource, selectedIcon: Resource, label: Resource, accent: number,
  family: string): BottomTabBarStyle {
  return new BottomTabBarStyle({
    normal: new SymbolGlyphModifier(icon).fontColor([$r('sys.color.font_secondary')]),
    selected: new SymbolGlyphModifier(selectedIcon).fontColor([accent])
  }, label).labelStyle({
    selectedColor: accent,
    unselectedColor: $r('sys.color.font_secondary'),
    font: { size: TAB_LABEL_SIZE, weight: 600, family: family }
  });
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

interface RuleTestRouteArgument {
  target?: string;
}

@Entry
@ComponentV2
struct Index {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private tabAlpha: number = 1;
  @Local stack: NavPathStack = new NavPathStack();
  @Local tab: number = Tab.Home;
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
  private reductionListener: (enabled: boolean) => void = (enabled: boolean): void => {
    this.reduceMotion = enabled;
    if (enabled && this.tabAlpha !== 1) {
      this.getUIContext().animateTo({ duration: 0 }, () => { this.tabAlpha = 1; });
    }
  };
  private tabs: HdsTabsController = new HdsTabsController();
  // 每个页签一个 Scroller，绑定给 HdsTabs：首页之外的页面滚动时页签栏收起、连接条展开。
  private scrollers: Scroller[] = [new Scroller(), new ListScroller(), new ListScroller(), new Scroller()];
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
  private warmRequested: boolean = false;

  aboutToAppear(): void {
    this.reduceMotion = accessibility.isAnimationReduceEnabledSync();
    accessibility.onAnimationReduceStateChange(this.reductionListener);
    this.profiles.load(this.context);
    this.conn.restore(this.context);
    applyBackupPreferences(this.context).then((changed: boolean): void => {
      if (changed) { this.backupChanged(); }
    }).catch((): void => {});
    this.conn.setDiagnosticsReceiverMounted(true);
    this.syncProfiles();
    this.scrollers.forEach((scroller: Scroller, index: number) => this.tabs.bindScroller(index, scroller));
  }

  aboutToDisappear(): void {
    this.conn.setDiagnosticsReceiverMounted(false);
    this.foreground = false;
    accessibility.offAnimationReduceStateChange(this.reductionListener);
    this.scrollers.forEach((scroller: Scroller) => this.tabs.unbindScroller(scroller));
    traffic.stop('shell');
    this.conn.observe(this.context, false);
    this.profiles.setForeground(false);
    this.installInbox.finish();
    appUpdateState.setForeground(this.context, false);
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
    this.foreground = true;
    appUpdateState.setForeground(this.context, true);
  }

  onPageHide(): void {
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
      miniBar: {
        miniBarBuilder: () => this.MiniBar(),
        onBarStyleChange: (miniBarStyle: HdsBarStyle, _tabBarStyle: HdsBarStyle, _miniBarWidth: number,
          _tabBarWidth: number, _mode: HdsTabsBarChangeMode) => {
          this.miniBarExpanded = this.appStyle.floating && miniBarStyle === HdsBarStyle.EXPAND;
        }
      }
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

  private openToolRoute(route: ToolRoute): void {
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
        reduceMotion: this.reduceMotion,
        onOpenAccessControl: (): void => { this.stack.pushPath({ name: ToolRoute.AccessControl }); }
      })
    } else if (name === ToolRoute.SpeedSubscription) {
      SpeedSubscriptionPage({ foreground: this.foreground, reduceMotion: this.reduceMotion })
    } else if (name === ToolRoute.KernelResources) {
      KernelResourcesPage({
        foreground: this.foreground,
        reduceMotion: this.reduceMotion,
        onOpenResources: (): void => { this.stack.pushPath({ name: ToolRoute.Resources }); },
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
      ResourcesPage({ foreground: this.foreground, onScript: (id: string): void => this.openScriptEditor(id) })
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
      ContributorsPage({ reduceMotion: this.reduceMotion })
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

  build() {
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
          .tabBar(tabBar($r('sys.symbol.house'), $r('sys.symbol.house_fill'), $r('app.string.tab_home'),
            this.appStyle.palette.brand, this.appStyle.fontFamily))
          .opacity(this.tabAlpha)

          TabContent() {
            ProxiesPage({
              scroller: this.scrollers[Tab.Proxies],
              topInset: this.topInset(),
              visible: this.foreground && this.tab === Tab.Proxies,
              profileId: this.activeProfile()?.id ?? '',
              profileReady: this.profiles.ready,
              summary: this.profiles.summary,
              online: this.conn.coreReady,
              offlineWritable: this.conn.offlineWritable,
              onOpenProfiles: () => this.tabs.changeIndex(Tab.Profiles),
              onScrollDirection: (down: boolean) => this.onScrollDirection(down),
              closeSearchSignal: this.closeProxySearchSignal,
              onSearchingChanged: (searching: boolean): void => { this.proxySearching = searching; }
            })
          }
          .tabBar(tabBar($r('sys.symbol.paperplane'), $r('sys.symbol.paperplane_fill'), $r('app.string.tab_proxies'),
            this.appStyle.palette.brand, this.appStyle.fontFamily))
          .opacity(this.tabAlpha)

          TabContent() {
            ProfilesPage({
              scroller: this.scrollers[Tab.Profiles],
              onScrollDirection: (down: boolean) => this.onScrollDirection(down),
              store: this.profiles,
              topInset: this.topInset(),
              visible: this.foreground && this.tab === Tab.Profiles,
              onExtension: (profile: string): void => this.openProfileExtension(profile),
              onRuntimePreview: (profile: string, name: string): void => this.openProfileRuntimePreview(profile, name),
            })
          }
          .tabBar(tabBar($r('sys.symbol.doc_text'), $r('sys.symbol.doc_text_fill'), $r('app.string.tab_profiles'),
            this.appStyle.palette.brand, this.appStyle.fontFamily))
          .opacity(this.tabAlpha)

          TabContent() {
            ToolsPage({
              scroller: this.scrollers[Tab.Tools],
              onScrollDirection: (down: boolean): void => this.onScrollDirection(down),
              topInset: this.topInset(),
              visible: this.tab === Tab.Tools && this.foreground && this.mainVisible,
              reduceMotion: this.reduceMotion,
              closeSearchSignal: this.closeToolsSearchSignal,
              onSearchingChanged: (searching: boolean): void => { this.toolsSearching = searching; },
              onOpen: (route: ToolRoute): void => this.openToolRoute(route)
            })
          }
          .tabBar(tabBar($r('sys.symbol.square_grid_2x2'), $r('sys.symbol.square_grid_2x2'),
            $r('app.string.tab_tools'), this.appStyle.palette.brand, this.appStyle.fontFamily))
          .opacity(this.tabAlpha)
        }
        .scrollable(false)
        .animationDuration(this.reduceMotion || this.appStyle.motion === 'fade' ? 0 : 300)
        .barOverlap(this.appStyle.floating)
        .barHeight(this.appStyle.floating ? FLOATING_BAR_HEIGHT : DOCKED_BAR_HEIGHT)
        .barBackgroundColor(this.appStyle.floating ? Color.Transparent : this.appStyle.palette.cardBackground)
        .vertical(false)
        .barFloatingStyle(this.floatingStyle())
        .onChange((index: number) => this.switchTab(index))
        // 不避让键盘：输入法弹出时页签栏留在键盘后面，不被顶到屏幕中间。
        .expandSafeArea([SafeAreaType.KEYBOARD])
        .height(LayoutPolicy.matchParent)
        .safeAreaPadding({ bottom: this.appStyle.floating ? 0 : this.getUIContext().px2vp(this.insets.bottom) })
        .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], this.appStyle.floating ?
          [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM] : [LayoutSafeAreaEdge.TOP])
      }
      .expandSafeArea([SafeAreaType.KEYBOARD])
      // 转场蒙层跟随整页铺到状态栏背后，标题和按钮在各个 NavDestination 内避让。
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
      .backgroundColor(Color.Transparent)
      .mode(NavigationMode.Stack)
      .hideTitleBar(true)
      .hideToolBar(true)
      .onNavBarStateChange((visible: boolean): void => { this.mainVisible = visible; })
      .navDestination(this.Routes)
      .bindSheet($$this.installShown, this.InstallSheet(), {
        height: SheetSize.LARGE, systemMaterial: this.appStyle.sheetMaterial(), showClose: false,
        onWillDismiss: (action: DismissSheetAction): void => { if (!this.installingProfile) { action.dismiss(); } },
        onDisappear: (): void => this.finishInstall()
      })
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
