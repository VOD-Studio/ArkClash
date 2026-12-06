import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  CapsuleSegmentButtonV2, ColorMetrics, curves, display, LengthMetrics, SegmentButtonV2ItemOptions,
  SegmentButtonV2Items, TextModifier
} from '@kit.ArkUI';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { AppGlyph } from '../../components/AppGlyph';
import { uiResourceText } from '../../components/ResourceText';
import { PAGE_GUTTER } from '../../components/Theme';
import { connection, Connection, ConnectionState } from '../../client/Connection';
import { getMainGroup, GroupSummary, OutboundMode } from '../../client/Controller';
import { exitIpProbe, ExitIpProbe } from '../../client/ExitIp';
import { traffic, Traffic } from '../../client/Traffic';
import { dashboardRateValue, dashboardTraffic, DashboardTrafficValue } from './DashboardFormat';
import { MaskPower } from './DashboardHeroColors';
import { PulseDots } from '../../components/PulseDots';
import { DashboardMask } from './DashboardMask';
import { NodeNameParts, nodeRegionCode, nodeRegionName, splitNodeTag } from '../../components/NodeRegion';
import { MASK_VIEW_HEIGHT, MASK_VIEW_WIDTH } from './DashboardMaskPaths';
import { NODE_BADGE, NODE_BADGE_VIEW } from '../../components/LeafShape';
import { PARALLAX_SHRINK, parallaxProgress, parallaxShift } from './DashboardParallax';
import {
  homeHasPendingCleanup, homeRunActionLabel, homeRunFailureMessage, homeRuntimeAppearsStarted, homeShouldStopRuntime
} from './HomeRunControls';

const HERO_MODES: OutboundMode[] = ['rule', 'global', 'direct'];
// 设计稿 390 宽画板里眼罩宽 304、左右各让 27，速率列与两只眼睛对齐。
const MASK_MAX_WIDTH = 304;
const MASK_SIDE = 27;
// 与 HomePage 的内容区上限一致，首帧按屏宽预估眼罩宽度，避免 onAreaChange 后二次改高度。
const HERO_CONTENT_MAX_WIDTH = 560;
// 延迟列与累计流量预留常见最大位数宽度，避免数字或标签变化带着相邻元素横移。
const LATENCY_PILL_MIN_WIDTH = 64;
// 时长（00:00:00）的固定宽度，秒数变化不推挤后面的标签。
const UPTIME_MIN_WIDTH = 64;
// 节点行固定高度：名称一行 + 状态一行，名称长短都不影响下面的眼罩位置。
const NODE_ROW_HEIGHT = 56;
const TOTAL_TRAFFIC_MIN_WIDTH = 62;
// 入场（设计稿 v2.7）：节点行 60ms、眼罩 120ms、速率 240ms、出站模式 300ms 依次上浮出现，
// 眼罩带一点回弹放大到位。只动 opacity / transform，第一帧就是真实内容、可以点。
const ENTER_RISE = 12;
// 直连时节点行除状态外整体变淡。
const DIRECT_OPACITY = 0.36;
const ENTER_MASK_SCALE = 0.92;
const ENTER_CURVE = curves.cubicBezierCurve(0.2, 0.8, 0.2, 1);
const ENTER_MASK_CURVE = curves.cubicBezierCurve(0.22, 1.25, 0.36, 1);

// 本次运行最后一次拿到的主代理组，断开后仍显示上次的节点和延迟。
let lastGroup: GroupSummary | undefined = undefined;

function heroUptime(milliseconds: number): string {
  const seconds = Math.max(0, Math.floor(milliseconds / 1000));
  const hours = Math.floor(seconds / 3600);
  if (hours > 999) { return '999:59:59'; }
  const pad = (number: number): string => number.toString().padStart(2, '0');
  return `${pad(hours)}:${pad(Math.floor(seconds / 60) % 60)}:${pad(seconds % 60)}`;
}

/**
 * 首页首屏：节点行、眼罩开关、实时速率和出站模式。下方卡片面板从它后面盖上来，
 * 首屏随滚动带视差淡出。只在页面可见时订阅流量和刷新计时。
 */
@ComponentV2
export struct DashboardHero {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Param motionEnabled: boolean = false;
  @Param profileLoaded: boolean = true;
  @Param profileReady: boolean = false;
  @Param profileId: string = '';
  @Param scrollOffset: number = 0;
  @Param entering: boolean = false;
  @Param latencyTesting: boolean = false;
  // 测速结束后递增，首屏重读内核里的最新延迟。
  @Param latencyRevision: number = 0;
  @Event onOpenNodes: (group: string) => void = (_group: string): void => {};
  @Event onTestLatency: (group: string) => void = (_group: string): void => {};
  @Local conn: Connection = connection;
  @Local stats: Traffic = traffic;
  @Local probe: ExitIpProbe = exitIpProbe;
  @Local group: GroupSummary | undefined = lastGroup;
  @Local clock: number = Date.now();
  @Local heroWidth: number = 0;
  @Local private shown: boolean = true;
  @Local private modeItems: SegmentButtonV2Items = new SegmentButtonV2Items([]);
  private timer: number = -1;
  private appeared: boolean = false;
  private groupGeneration: number = 0;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.shown = !this.entering;
    this.appeared = true;
    this.heroWidth = this.initialHeroWidth();
    this.buildModeItems();
    this.sync();
    this.refreshGroup();
  }

  private initialHeroWidth(): number {
    try {
      const screenWidth = this.getUIContext().px2vp(display.getDefaultDisplaySync().width);
      if (screenWidth > PAGE_GUTTER * 2) {
        return Math.min(HERO_CONTENT_MAX_WIDTH, screenWidth) - PAGE_GUTTER * 2;
      }
    } catch (_error) {
      // 拿不到屏幕宽度时回退到 onAreaChange 回填。
    }
    return 0;
  }

  aboutToDisappear(): void {
    this.appeared = false;
    this.groupGeneration++;
    this.probe.cancel();
    this.stats.stop('dashboard-hero');
    this.stopTimer();
  }

  @Monitor('visible', 'profileId', 'conn.routeRevision', 'conn.forward', 'conn.mode', 'conn.sessionMode', 'conn.state',
    'conn.intent')
  sync(): void {
    if (!this.appeared) { return; }
    const route = `${this.profileId}:${this.conn.routeRevision}:${this.conn.mode}:` +
      `${this.conn.sessionMode}:${this.conn.forward}`;
    // 出口只在连接后探测，未连接时出口卡显示连接后获取。
    this.probe.observe(this.context.filesDir, route, this.conn.connected,
      this.visible && this.conn.connected && !this.conn.busy);
    if (this.visible && this.conn.connected) {
      this.stats.start(this.context.filesDir, 'dashboard-hero');
    } else {
      this.stats.stop('dashboard-hero');
    }
    if (this.conn.forward === 'stopped' && this.conn.intent === 'stopped') {
      this.stats.reset();
    }
    if (this.visible && this.timer === -1) {
      this.clock = Date.now();
      this.timer = setInterval((): void => { this.clock = Date.now(); }, 1000);
    } else if (!this.visible) {
      this.stopTimer();
    }
  }

  @Monitor('visible', 'profileId', 'conn.coreReady', 'conn.routeRevision', 'conn.mode', 'conn.state', 'latencyRevision')
  refreshGroup(): void {
    const generation = ++this.groupGeneration;
    if (this.profileId === '') {
      lastGroup = undefined;
      this.group = undefined;
      return;
    }
    if (!this.appeared || !this.visible || !this.conn.coreReady) { return; }
    getMainGroup(this.context.filesDir).then((group: GroupSummary | undefined): void => {
      // 直连模式没有可见的组，保留上一次的节点，变淡显示。
      if (generation === this.groupGeneration && this.appeared && !(group === undefined && this.conn.mode === 'direct')) {
        lastGroup = group;
        this.group = group;
      }
    }).catch((): void => {});
  }

  // 分段组件同时给图标和文字时固定上下排；设计稿是同一行，所以把系统图标的字符拼在文字前面。
  // 拼出的字符串不随资源自动更新，页面重新可见时按当前语言重取。
  @Monitor('visible', 'appStyle.fontFamily')
  buildModeItems(): void {
    this.modeItems = new SegmentButtonV2Items([
      this.modeItem($r('sys.symbol.list_bullet'), $r('app.string.mode_rule')),
      this.modeItem($r('sys.symbol.worldclock'), $r('app.string.mode_global')),
      this.modeItem($r('sys.symbol.arrow_right'), $r('app.string.mode_direct'))
    ]);
  }

  private modeItem(symbol: Resource, label: Resource): SegmentButtonV2ItemOptions {
    const manager = this.context.resourceManager;
    return {
      text: `${String.fromCodePoint(manager.getSymbol(symbol.id))} ${manager.getStringSync(label.id)}`,
      accessibilityText: label,
      textModifier: new TextModifier().fontFamily(this.appStyle.fontFamily)
    };
  }

  private stopTimer(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private power(): MaskPower {
    if (this.conn.connected) { return 'on'; }
    return this.conn.busy && this.conn.state !== ConnectionState.Disconnecting ? 'busy' : 'off';
  }

  private cleanupPending(): boolean {
    return homeHasPendingCleanup(this.conn.forward, this.conn.listenersOpen, this.conn.tunAttached,
      this.conn.vpnCreated, this.conn.hostState);
  }

  private shouldStop(): boolean {
    return homeShouldStopRuntime(this.conn.intent, this.conn.forward, this.conn.listenersOpen, this.conn.tunAttached,
      this.conn.vpnCreated, this.conn.hostState);
  }

  private canToggle(): boolean {
    return this.interactive && (this.profileReady || this.shouldStop()) &&
      this.conn.state !== ConnectionState.Disconnecting;
  }

  private showError(message: ResourceStr): void {
    if (this.appeared && this.visible) {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 4000 });
    }
  }

  private async toggleRun(): Promise<void> {
    if (!this.canToggle() || (this.conn.busy && !this.shouldStop())) {
      return;
    }
    const shouldStop = this.shouldStop();
    try {
      if (shouldStop) {
        await this.conn.disconnect(this.context);
      } else {
        hilog.info(0x0A11, 'ArkClashBench', 'vpn_connect_click');
        await this.conn.connect(this.context);
      }
    } catch (e) {
      this.showError(homeRunFailureMessage((e as Error).message, this.cleanupPending(),
        shouldStop ? $r('app.string.dash_vpn_stop_failed') : $r('app.string.dash_vpn_connect_failed')));
    }
  }

  private failed(): boolean {
    return (this.conn.connectFailed || this.conn.forward === 'failed') && !this.conn.connected && !this.conn.busy &&
      !this.cleanupPending() && this.conn.hostState !== 'unknown';
  }

  private statusText(): ResourceStr {
    if (this.conn.hostState === 'unknown' && !this.conn.busy) {
      return $r('app.string.dash_runtime_unknown');
    }
    if (this.cleanupPending() && this.conn.state !== ConnectionState.Disconnecting) {
      return $r('app.string.dash_cleanup_required');
    }
    if (this.conn.forward === 'paused') {
      return $r('app.string.dash_paused');
    }
    if (this.conn.connected) {
      return $r('app.string.status_connected');
    }
    if (this.conn.state === ConnectionState.Disconnecting) {
      return $r('app.string.status_disconnecting');
    }
    if (this.conn.forward === 'preparing' || this.conn.state === ConnectionState.Connecting) {
      return $r('app.string.status_connecting');
    }
    return this.failed() ? $r('app.string.dash_connect_failed') : $r('app.string.status_disconnected');
  }

  private statusColor(): ResourceColor {
    if (this.failed()) {
      return $r('app.color.status_error');
    }
    if (this.cleanupPending() || this.conn.forward === 'failed' ||
      (this.conn.hostState === 'unknown' && !this.conn.busy)) {
      return $r('app.color.warning');
    }
    if (this.conn.connected) {
      return $r('app.color.success_foreground');
    }
    return this.power() === 'busy' ? this.appStyle.palette.brand : $r('sys.color.font_secondary');
  }

  private statusTap(): void {
    if (!this.interactive) { return; }
    if ((this.cleanupPending() || this.conn.hostState === 'unknown') &&
      this.conn.state !== ConnectionState.Disconnecting) {
      this.toggleRun();
    } else if (this.conn.error !== '') {
      this.showError(homeRunFailureMessage(this.conn.error, this.cleanupPending(),
        $r('app.string.dash_runtime_error')));
    }
  }

  private nodeName(): ResourceStr {
    // 列表还在读取或内核刚就绪尚未查到运行配置时，不提前闪成「未添加配置」。
    if (this.profileLoaded && !this.profileReady && !this.conn.busy && !this.conn.coreReady) {
      return $r('app.string.home_no_profile');
    }
    if (this.group !== undefined && this.group.node !== '') {
      return this.group.node;
    }
    return this.conn.mode === 'direct' ? $r('app.string.mode_direct') : $r('app.string.node_after_connect');
  }

  private nodeKey(): string {
    return this.group?.node ?? '';
  }

  private nodeOpacity(): number {
    return this.conn.mode === 'direct' ? DIRECT_OPACITY : 1;
  }

  // 已连接显示时长；未连接和切换中显示节点的地区和协议；失败时让位给重试。
  private statusDetail(): string {
    if (this.conn.connected && this.conn.connectedAt > 0) {
      return heroUptime(this.clock - this.conn.connectedAt);
    }
    if (this.failed() || this.group === undefined) {
      return '';
    }
    const detail = [nodeRegionName(this.group.node), this.group.type]
      .filter((part: string): boolean => part !== '').join(' · ');
    return detail !== '' ? detail : this.group.group;
  }

  private latency(): string {
    const delay = this.group?.delay ?? 0;
    return delay > 0 ? `${delay}` : '—';
  }

  private openNodes(): void {
    if (this.interactive && this.profileReady && this.conn.mode !== 'direct') {
      this.onOpenNodes(this.group?.group ?? '');
    }
  }

  private testLatency(): void {
    if (!this.interactive || this.latencyTesting || this.conn.mode === 'direct') { return; }
    if (!this.conn.connected || this.group === undefined) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.dash_test_after_connect') });
      return;
    }
    this.onTestLatency(this.group.group);
  }

  // 连接后以实测出口为准；未连接、直连或还没测到时用节点名里的地区。
  private countryCode(): string {
    const measured = this.conn.connected && this.conn.mode !== 'direct' ?
      (this.probe.result?.countryCode ?? '').toUpperCase() : '';
    return measured !== '' ? measured : nodeRegionCode(this.group?.node ?? '');
  }

  private maskWidth(): number {
    if (this.heroWidth <= 0) { return MASK_MAX_WIDTH; }
    return Math.min(MASK_MAX_WIDTH, this.heroWidth - MASK_SIDE * 2);
  }

  private async chooseMode(index: number): Promise<void> {
    const mode = HERO_MODES[index];
    if (!this.appeared || !this.visible || !this.interactive || mode === undefined || mode === this.conn.mode ||
      this.conn.modePending || this.conn.busy) {
      return;
    }
    try {
      await this.conn.changeMode(mode);
    } catch (e) {
      this.showError($r('app.string.dash_mode_failed'));
    }
  }

  @Builder
  NodeBadge() {
    Stack() {
      Shape() {
        Path().commands(NODE_BADGE)
          .fill(this.conn.connected ? this.appStyle.palette.brandSoft : this.appStyle.palette.track)
          .strokeWidth(0)
          .animation({ duration: this.motionEnabled ? 500 : 0, curve: Curve.EaseOut })
      }
      .viewPort({ x: '0px', y: '0px', width: `${NODE_BADGE_VIEW}px`, height: `${NODE_BADGE_VIEW}px` })
      .width(52)
      .height(52)
      if (this.countryCode() === '') {
        AppGlyph({ name: 'proxies', iconSize: 22,
          iconColor: this.conn.connected ? this.appStyle.palette.brand : $r('sys.color.font_secondary') })
      } else {
        Text(this.countryCode())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .letterSpacing(0.4)
          .fontColor(this.conn.connected ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
          .maxLines(1)
      }
    }
    .width(52)
    .height(52)
    .accessibilityLevel('no')
  }

  // 名称拆出倍率前缀；占位文案（Resource）不拆。
  private nodeParts(): NodeNameParts {
    const name = this.nodeName();
    return typeof name === 'string' ? splitNodeTag(name) : { name: '', tag: '', multiplier: 0 };
  }

  private nodeTitle(): ResourceStr {
    const name = this.nodeName();
    return typeof name === 'string' ? splitNodeTag(name).name : name;
  }

  // 倍率标签：大于 1 偏暖（更耗流量），小于 1 偏绿，其余是中性灰。
  private tagColor(multiplier: number): ResourceColor {
    if (multiplier > 1) { return this.appStyle.dark ? '#FFB566' : '#B4630A'; }
    if (multiplier > 0 && multiplier < 1) { return this.appStyle.dark ? '#5FD79A' : '#12804A'; }
    return $r('sys.color.font_secondary');
  }

  private tagBackground(multiplier: number): ResourceColor {
    if (multiplier > 1) { return this.appStyle.dark ? '#2EFFAA3C' : '#26FF9E28'; }
    if (multiplier > 0 && multiplier < 1) { return this.appStyle.dark ? '#293CC882' : '#1F12A150'; }
    return this.appStyle.palette.track;
  }

  @Builder
  NodeTagChip(parts: NodeNameParts) {
    Text(parts.tag)
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(11)
      .lineHeight(14)
      .fontWeight(600)
      .fontFeature('"tnum" on')
      .fontColor(this.tagColor(parts.multiplier))
      .maxLines(1)
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .borderRadius(9)
      .backgroundColor(this.tagBackground(parts.multiplier))
      .flexShrink(0)
  }

  // 延迟胶囊：状态点 + 数字 + ms；测速中换成三个点。固定最小宽度，数字变长不挤旁边。
  @Builder
  LatencyPill() {
    Row({ space: 5 }) {
      Row()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(this.conn.connected ? $r('app.color.status_connected') : $r('sys.color.font_tertiary'))
        .animation({ duration: this.motionEnabled ? 250 : 0, curve: Curve.EaseOut })
      if (this.latencyTesting) {
        PulseDots({ motionEnabled: this.motionEnabled })
      } else {
        Text() {
          Span(this.latency())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13.5)
            .fontWeight(600)
            .fontColor((this.group?.delay ?? 0) < 0 ? $r('app.color.warning') : $r('sys.color.font_primary'))
          Span((this.group?.delay ?? 0) > 0 ? ' ms' : '')
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(10.5)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .lineHeight(18)
        .height(18)
        .fontFeature('"tnum" on')
        .maxLines(1)
      }
    }
    .height(26)
    .constraintSize({ minWidth: LATENCY_PILL_MIN_WIDTH })
    .padding({ left: 9, right: 10 })
    .justifyContent(FlexAlign.Center)
    .borderRadius(13)
    .backgroundColor(this.appStyle.palette.track)
    .accessibilityGroup(true)
    .accessibilityText(this.conn.connected ? $r('app.string.dash_latency') : $r('app.string.dash_last_latency'))
    .onClick((): void => { this.testLatency(); })
    .opacity(this.nodeOpacity())
    .animation({ duration: this.motionEnabled ? 350 : 0 })
  }

  // 节点行：国家徽章 + 名称（单行省略）；下面一行是状态 / 时长（固定宽度，秒数变化不推挤）、倍率标签，延迟胶囊靠右。
  @Builder
  NodeRow() {
    Row({ space: 12 }) {
      Column() {
        this.NodeBadge()
      }
      .opacity(this.nodeOpacity())
      .animation({ duration: this.motionEnabled ? 350 : 0 })
      Column({ space: 4 }) {
        Row({ space: 4 }) {
          // 以节点名为键：换节点时旧名上移淡出、新名从下方翻入。占位文案之间切换不换键，避免叠影。
          Stack({ alignContent: Alignment.Start }) {
            ForEach([this.nodeKey()], (_key: string): void => {
              Text(this.nodeTitle())
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(21)
                .lineHeight(26)
                .fontWeight(600)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                // 按字符截断，省略号紧挨着下拉箭头。
                .wordBreak(WordBreak.BREAK_ALL)
                .transition(this.motionEnabled ? TransitionEffect.asymmetric(
                  TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 12 })),
                  TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -12 })))
                  .animation({ duration: 350, curve: ENTER_CURVE }) : TransitionEffect.IDENTITY)
            }, (key: string): string => key)
          }
          .flexShrink(1)
          AppGlyph({ name: 'chevronDown', iconSize: 16, iconColor: $r('sys.color.font_tertiary') })
            .visibility(this.profileReady ? Visibility.Visible : Visibility.Hidden)
        }
        // 给定整行宽度，长节点名才会让出箭头的位置。
        .width('100%')
        .height(26)
        .opacity(this.nodeOpacity())
        .animation({ duration: this.motionEnabled ? 350 : 0 })
        .onClick((): void => { this.openNodes(); })
        .accessibilityGroup(true)
        Row({ space: 8 }) {
          Row({ space: 6 }) {
            Row({ space: 5 }) {
              // 用背景色画圆点：Circle.fill 不参与属性动画，状态切色时会跳变。
              Row()
                .width(6)
                .height(6)
                .borderRadius(3)
                .backgroundColor(this.statusColor())
                .animation({ duration: this.motionEnabled ? 250 : 0, curve: Curve.EaseOut })
              Text(this.statusText())
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .lineHeight(18)
                .height(18)
                .fontWeight(600)
                .fontColor(this.statusColor())
                .maxLines(1)
            }
            .flexShrink(0)
            .onClick((): void => { this.statusTap(); })
            .accessibilityGroup(true)
            .accessibilityDescription(this.conn.error === '' ? '' : uiResourceText(this.getUIContext(),
              homeRunFailureMessage(this.conn.error, this.cleanupPending(), $r('app.string.dash_runtime_error'))))
            if (this.failed()) {
              Text($r('app.string.dash_retry'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .lineHeight(18)
                .height(18)
                .fontWeight(600)
                .fontColor(this.appStyle.palette.brand)
                .padding({ left: 2, right: 2, top: 4, bottom: 4 })
                .margin({ top: -4, bottom: -4 })
                .onClick((): void => { if (this.canToggle()) { this.toggleRun(); } })
            } else {
              // 已连接时是时长：给固定最小宽度，秒数变化不会推着后面的倍率标签左右抖。
              Text(this.statusDetail())
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .lineHeight(18)
                .height(18)
                .fontColor($r('sys.color.font_secondary'))
                .fontFeature('"tnum" on')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ minWidth: this.conn.connected ? UPTIME_MIN_WIDTH : 0 })
                .flexShrink(1)
            }
            if (this.nodeParts().tag !== '') {
              this.NodeTagChip(this.nodeParts())
            }
          }
          .layoutWeight(1)
          .clip(true)
          this.LatencyPill()
        }
        .width('100%')
        .height(26)
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .height(NODE_ROW_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
  }

  @Builder
  Rate(upload: boolean) {
    Column({ space: 3 }) {
      Row({ space: 4 }) {
        AppGlyph({ name: upload ? 'arrowUp' : 'arrowDown', iconSize: 12,
          iconColor: !upload && this.conn.connected ? this.appStyle.palette.brand : $r('sys.color.font_secondary') })
        Text(upload ? $r('app.string.traffic_upload') : $r('app.string.traffic_download'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .lineHeight(16)
          .height(16)
          .letterSpacing(0.4)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
        Row({ space: 4 }) {
          Text('·')
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(16)
            .height(16)
            .fontColor($r('sys.color.font_tertiary'))
          Text($r('app.string.traffic_total',
            dashboardTraffic(this.conn.connected ? (upload ? this.stats.upTotal : this.stats.downTotal) : 0)))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(16)
            .height(16)
            .fontColor($r('sys.color.font_tertiary'))
            .fontFeature('"tnum" on')
            .textAlign(TextAlign.Start)
            .constraintSize({ minWidth: TOTAL_TRAFFIC_MIN_WIDTH })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
        }
        .opacity(this.conn.connected ? 1 : 0.65)
        .animation({ duration: this.motionEnabled ? 200 : 0, curve: Curve.EaseOut })
      }
      .height(16)
      .justifyContent(FlexAlign.Center)
      Text() {
        Span(this.rateAmount(upload))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(30)
          .fontWeight(600)
          .letterSpacing(-0.5)
          .fontColor(this.conn.connected && !this.stats.stale ? $r('sys.color.font_primary') :
            $r('sys.color.font_tertiary'))
        Span(this.rateUnit(upload))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12.5)
          .fontWeight(500)
          .fontColor($r('sys.color.font_secondary'))
      }
      .lineHeight(34)
      .height(34)
      .fontFeature('"tnum" on')
      .maxLines(1)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
    .accessibilityGroup(true)
  }

  private rateValue(upload: boolean): DashboardTrafficValue {
    return dashboardRateValue(this.conn.connected ? (upload ? this.stats.up : this.stats.down) : 0);
  }

  private rateAmount(upload: boolean): string {
    return this.conn.connected && this.stats.stale ? '—' : this.rateValue(upload).amount;
  }

  private rateUnit(upload: boolean): string {
    return this.conn.connected && this.stats.stale ? '' : ` ${this.rateValue(upload).unit}`;
  }

  private enterMotion(duration: number, delay: number, curve: ICurve = ENTER_CURVE): AnimateParam {
    return this.entering ? { duration: duration, delay: delay, curve: curve } : { duration: 0 };
  }

  build() {
    Column() {
      Column() {
        this.NodeRow()
      }
      .width('100%')
      .opacity(this.shown ? 1 : 0)
      .translate({ y: this.shown ? 0 : ENTER_RISE })
      .animation(this.enterMotion(500, 60))
      Row() {
        DashboardMask({
          power: this.power(),
          stale: this.conn.connected && this.stats.stale,
          failed: this.failed(),
          motionEnabled: this.motionEnabled,
          interactive: this.canToggle(),
          maskWidth: this.maskWidth(),
          label: homeRunActionLabel(this.conn.intent, this.conn.forward, this.conn.listenersOpen, this.conn.tunAttached,
            this.conn.vpnCreated, this.conn.hostState),
          entering: this.entering,
          onToggle: (): void => { this.toggleRun(); }
        })
      }
      .width('100%')
      .height(this.maskWidth() * MASK_VIEW_HEIGHT / MASK_VIEW_WIDTH)
      .justifyContent(FlexAlign.Center)
      .margin({ top: 18 })
      .opacity(this.shown ? 1 : 0)
      .scale({ x: this.shown ? 1 : ENTER_MASK_SCALE, y: this.shown ? 1 : ENTER_MASK_SCALE })
      .animation(this.enterMotion(700, 120, ENTER_MASK_CURVE))
      Row() {
        this.Rate(false)
        this.Rate(true)
      }
      .width('100%')
      .padding({ left: MASK_SIDE, right: MASK_SIDE })
      .margin({ top: 8 })
      .opacity(this.shown ? 1 : 0)
      .translate({ y: this.shown ? 0 : ENTER_RISE })
      .animation(this.enterMotion(500, 240))
      Column() {
        CapsuleSegmentButtonV2({
          items: this.modeItems,
          selectedIndex: Math.max(0, HERO_MODES.indexOf(this.conn.mode as OutboundMode)),
          $selectedIndex: (index: number): void => { this.chooseMode(index); },
          enableStateAnimation: this.motionEnabled,
          buttonMinHeight: LengthMetrics.vp(48),
          buttonPadding: LengthMetrics.vp(4),
          itemMinHeight: LengthMetrics.vp(40),
          itemFontSize: LengthMetrics.fp(14.5),
          itemSelectedFontSize: LengthMetrics.fp(14.5),
          itemFontWeight: FontWeight.Medium,
          itemSelectedFontWeight: FontWeight.Medium,
          itemFontColor: ColorMetrics.resourceColor($r('sys.color.font_secondary')),
          itemSelectedBackgroundColor: ColorMetrics.numeric(this.appStyle.palette.cardBackground),
          itemSelectedFontColor: this.conn.connected ? ColorMetrics.numeric(this.appStyle.palette.brand) :
            ColorMetrics.resourceColor($r('sys.color.font_primary')),
          itemSelectedSymbolFontColor: this.conn.connected ? ColorMetrics.numeric(this.appStyle.palette.brand) :
            ColorMetrics.resourceColor($r('sys.color.font_primary')),
          backgroundSystemMaterial: this.appStyle.regularMaterial()
        })
          .width('100%')
          // 不把 visible 和 interactive 放进 enabled：离场和收起首屏期间 enabled(false) 会把分段条瞬时调淡。
          .enabled(!this.conn.modePending && !this.conn.busy)
          .hitTestBehavior(this.interactive ? HitTestMode.Default : HitTestMode.None)
          .accessibilityDescription(this.conn.modeError)
      }
      .width('100%')
      .margin({ top: 18 })
      .opacity(this.shown ? 1 : 0)
      .translate({ y: this.shown ? 0 : ENTER_RISE })
      .animation(this.enterMotion(500, 300))
    }
    .width('100%')
    .padding({ bottom: 22 })
    .onAppear((): void => { this.shown = true; })
    .translate({ y: parallaxShift(this.scrollOffset) })
    .scale({ x: 1 - parallaxProgress(this.scrollOffset) * PARALLAX_SHRINK,
      y: 1 - parallaxProgress(this.scrollOffset) * PARALLAX_SHRINK, centerY: 0 })
    .opacity(1 - parallaxProgress(this.scrollOffset))
    .onAreaChange((_previous: Area, current: Area): void => { this.heroWidth = Number(current.width); })
  }
}
