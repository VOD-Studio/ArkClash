import { common } from '@kit.AbilityKit';
import { accessibility } from '@kit.AccessibilityKit';
import { i18n } from '@kit.LocalizationKit';
import { connection, Connection } from '../client/Connection';
import { generalSettingsState, GeneralSettingsState } from '../client/GeneralSettings';
import { AppearanceState, appAppearance } from '../components/AppearanceState';
import { AppGlyph } from '../components/AppGlyph';
import { HEADER_ACTION, HEADER_ICON_SIZE } from '../components/Theme';
import { DashboardDots } from '../features/home/DashboardDots';
import { DashboardLeaf } from '../features/home/DashboardLeaf';
import { dashboardGroupMonogram } from '../features/home/GroupMonogram';
import { nodeRegionCode } from '../features/home/NodeRegion';
import { ProxyBrowser } from '../features/proxies/Proxies';
import { proxyNoticeLabel } from '../features/proxies/ProxyNotice';
import { ProxyGroupView, ProxyNodeView } from '../features/proxies/ProxyView';
import { generalTestUrl } from '../shared/GeneralSettings';
import { ProfileSummary } from '../shared/profiles/Summary';

// 选中的勾先出现，稍停再收起抽屉。
const CLOSE_DELAY_MS = 280;
// 打开或切换代理组时滚到选中的节点，上方留两行做上下文。
const ROWS_ABOVE_SELECTED = 2;
// 延迟分档和代理组卡一致。
const FAST_DELAY_MS = 100;
const SLOW_DELAY_MS = 200;

/** 首页节点抽屉：上方切换代理组，点节点即切换。选择和测速沿用代理页的 ProxyBrowser。 */
@ComponentV2
export struct NodeSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param profileId: string = '';
  @Param profileReady: boolean = false;
  @Param summary: ProfileSummary | undefined = undefined;
  @Param initialGroup: string = '';
  @Event onClose: () => void = (): void => {};
  @Local private browser: ProxyBrowser = new ProxyBrowser();
  @Local private conn: Connection = connection;
  @Local private general: GeneralSettingsState = generalSettingsState;
  @Local private current: string = '';
  @Local private reduceMotion: boolean = true;
  private picking: string = '';
  private closeTimer: number = -1;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.current = this.initialGroup;
    this.reduceMotion = accessibility.isAnimationReduceEnabledSync();
    if (!this.general.loaded) {
      this.general.load(this.context).catch((): void => {});
    }
    this.configure();
  }

  aboutToDisappear(): void {
    if (this.closeTimer !== -1) {
      clearTimeout(this.closeTimer);
      this.closeTimer = -1;
    }
    this.browser.suspend();
  }

  @Monitor('visible', 'profileId', 'summary', 'profileReady', 'conn.coreReady', 'conn.offlineWritable', 'conn.mode',
    'conn.bootId', 'conn.configRevision', 'general.saved')
  configure(): void {
    this.browser.configure({
      context: this.context, profile: this.profileId, summary: this.summary, ready: this.profileReady,
      visible: this.visible, online: this.conn.coreReady, offlineWritable: this.conn.offlineWritable,
      bootId: this.conn.bootId, configRevision: this.conn.configRevision,
      mode: this.conn.mode === '' ? 'rule' : this.conn.mode, picker: true, initialGroup: this.initialGroup,
      defaultTestUrl: generalTestUrl(this.general.saved)
    });
  }

  @Monitor('browser.notice', 'browser.noticeVersion')
  showNotice(): void {
    if (this.visible && this.browser.notice !== '') {
      this.toast(proxyNoticeLabel(this.browser.notice));
    }
  }

  // 切换成功（待定标记消失且节点已选中或固定）后收起抽屉；失败时留在抽屉里并给提示。
  @Monitor('browser.groups')
  settlePick(): void {
    const node = this.group()?.nodes.find((candidate: ProxyNodeView): boolean => candidate.id === this.picking);
    if (node === undefined || node.pending) {
      return;
    }
    this.picking = '';
    if (node.selected || node.pinned) {
      this.closeSoon();
    }
  }

  private toast(message: ResourceStr): void {
    this.getUIContext().getPromptAction().showToast({ message: message });
  }

  private closeSoon(): void {
    if (this.closeTimer === -1) {
      this.closeTimer = setTimeout((): void => {
        this.closeTimer = -1;
        this.onClose();
      }, CLOSE_DELAY_MS);
    }
  }

  private group(): ProxyGroupView | undefined {
    return this.browser.groups.find((candidate: ProxyGroupView): boolean => candidate.name === this.current) ??
      this.browser.groups[0];
  }

  private pick(node: ProxyNodeView): void {
    const group = this.group();
    if (group === undefined) {
      return;
    }
    if (!node.selectable) {
      this.toast(proxyNoticeLabel(node.addressable ? 'unsupported' : 'notAddressable'));
      return;
    }
    if (node.selected && group.type === 'Selector') {
      this.closeSoon();
      return;
    }
    this.picking = node.id;
    this.browser.choose(group.name, node.id);
  }

  private testAll(): void {
    const group = this.group();
    if (group === undefined) {
      return;
    }
    if (!this.browser.online) {
      this.toast($r('app.string.dash_test_after_connect'));
      return;
    }
    this.browser.test(group.name);
  }

  private initialChip(): number {
    return Math.max(0, this.browser.groups.findIndex((group: ProxyGroupView): boolean => group.name === this.initialGroup));
  }

  private startIndex(): number {
    const index = this.group()?.nodes.findIndex((node: ProxyNodeView): boolean => node.selected || node.pinned) ?? -1;
    return Math.max(0, index - ROWS_ABOVE_SELECTED);
  }

  private leafCode(node: ProxyNodeView): string {
    const region = nodeRegionCode(node.name);
    return region !== '' ? region : dashboardGroupMonogram(node.name);
  }

  // 副标题是地区和协议；嵌套的代理组显示类型和它当前落到的节点。
  private subtitle(node: ProxyNodeView): string {
    if (node.nested) {
      return [node.type, node.leafName].filter((part: string): boolean => part !== '').join(' · ');
    }
    const code = nodeRegionCode(node.name);
    let region = '';
    if (code !== '') {
      try {
        region = i18n.System.getDisplayCountry(code, i18n.System.getSystemLocaleInstance().toString(), true);
      } catch (e) {
        region = code;
      }
    }
    return [region, node.type].filter((part: string): boolean => part !== '').join(' · ');
  }

  @Builder
  Header() {
    Row({ space: 12 }) {
      Column({ space: 1 }) {
        Text(this.group()?.name ?? this.initialGroup)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(20)
          .lineHeight(26)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.dash_node_count', this.group()?.nodes.length ?? 0))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12.5)
          .lineHeight(17)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
        AppGlyph({ name: 'bolt', iconSize: HEADER_ICON_SIZE,
          iconColor: this.group()?.testing ? this.appStyle.palette.brand : $r('sys.color.font_primary') })
      }
      .attributeModifier(HEADER_ACTION)
      .systemMaterial(this.appStyle.headerMaterial())
      .enabled(!(this.group()?.testing ?? false))
      .opacity(this.group()?.testing ? 0.5 : 1)
      .accessibilityText($r('app.string.dash_test_all'))
      .onClick((): void => { this.testAll(); })
    }
    .width('100%')
    .padding({ left: 20, right: 16, top: 24, bottom: 8 })
  }

  @Builder
  GroupChips() {
    // 从代理组卡打开靠后的组时，标签条直接定位到它。
    List({ space: 8, initialIndex: this.initialChip() }) {
      ForEach(this.browser.groups, (group: ProxyGroupView): void => {
        ListItem() {
          NodeGroupChip({ name: group.name, selected: this.group()?.name === group.name,
            onPress: (): void => { this.current = group.name; } })
        }
      }, (group: ProxyGroupView): string => `${group.key}.${this.group()?.name === group.name}`)
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(50)
    .contentStartOffset(20)
    .contentEndOffset(20)
    .edgeEffect(EdgeEffect.Spring)
  }

  @Builder
  NodeList() {
    List({ initialIndex: this.startIndex() }) {
      Repeat<ProxyNodeView>(this.group()?.nodes ?? [])
        .each((item: RepeatItem<ProxyNodeView>): void => {
          ListItem() {
            NodeSheetRow({ node: item.item, code: this.leafCode(item.item), subtitle: this.subtitle(item.item),
              connected: this.conn.connected, motionEnabled: !this.reduceMotion,
              onPress: (): void => { this.pick(item.item); } })
          }
        })
        .key((node: ProxyNodeView): string => node.key)
        .virtualScroll()
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 8, right: 8 })
    .contentEndOffset(24)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  build() {
    Column() {
      this.Header()
      if (this.browser.groups.length > 1) {
        this.GroupChips()
      }
      if (this.browser.groups.length === 0) {
        Column() {
          if (this.browser.loading) {
            LoadingProgress().width(32).height(32).color(this.appStyle.palette.brand)
          } else {
            Text(this.browser.loadError ? $r('app.string.proxy_load_failed') : $r('app.string.dash_groups_empty'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontColor($r('sys.color.font_secondary'))
          }
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        // 按代理组重建列表，initialIndex 才会对新的组生效。
        ForEach([this.group()?.key ?? ''], (_key: string): void => {
          this.NodeList()
        }, (key: string): string => key)
      }
    }
    .width('100%')
    .height('100%')
  }
}

@ComponentV2
struct NodeGroupChip {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param name: string = '';
  @Param selected: boolean = false;
  @Event onPress: () => void = (): void => {};

  build() {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Text(this.name)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13.5)
        .fontWeight(600)
        .fontColor(this.selected ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
        .maxLines(1)
    }
    .height(34)
    .padding({ left: 15, right: 15 })
    .backgroundColor(this.selected ? this.appStyle.palette.brandSoft : this.appStyle.palette.tileBackground)
    .accessibilitySelected(this.selected)
    .onClick((): void => { this.onPress(); })
  }
}

@ComponentV2
struct NodeSheetRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require node: ProxyNodeView;
  @Param code: string = '';
  @Param subtitle: string = '';
  @Param connected: boolean = false;
  @Param motionEnabled: boolean = true;
  @Event onPress: () => void = (): void => {};

  private chosen(): boolean {
    return this.node.selected || this.node.pinned;
  }

  private delayLabel(): ResourceStr {
    if (this.node.delay === -1) { return $r('app.string.proxy_test_timeout'); }
    if (this.node.delay === -2) { return $r('app.string.proxy_test_failed'); }
    return this.node.delay > 0 ? `${this.node.delay} ms` : '—';
  }

  // 未连接时的延迟是旧结果，统一用次要色。
  private delayColor(): ResourceColor {
    if (!this.connected || this.node.delay <= 0) { return $r('sys.color.font_tertiary'); }
    if (this.node.delay < FAST_DELAY_MS) { return $r('app.color.success_foreground'); }
    return this.node.delay < SLOW_DELAY_MS ? $r('app.color.warning') : $r('app.color.status_error');
  }

  build() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
      Row({ space: 12 }) {
        DashboardLeaf({ code: this.code, leafSize: 40, codeSize: 12, active: this.chosen() })
        Column() {
          Text(this.node.name)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(15.5)
            .lineHeight(20)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.subtitle)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(17)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Row() {
          if (this.node.phase !== 'idle') {
            DashboardDots({ motionEnabled: this.motionEnabled })
          } else {
            Text(this.delayLabel())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13.5)
              .fontWeight(600)
              .fontFeature('"tnum" on')
              .fontColor(this.delayColor())
              .maxLines(1)
          }
        }
        .constraintSize({ minWidth: 54 })
        .justifyContent(FlexAlign.End)
        Stack() {
          if (this.node.pending) {
            LoadingProgress().width(20).height(20).color(this.appStyle.palette.brand)
          } else if (this.chosen()) {
            Circle({ width: 22, height: 22 }).fill(this.appStyle.palette.brand)
            AppGlyph({ name: 'check', iconSize: 14, iconColor: this.appStyle.palette.onBrand })
          }
        }
        .width(22)
        .height(22)
      }
      .width('100%')
      .height(62)
      .padding({ left: 12, right: 12 })
    }
    .width('100%')
    .padding(0)
    .borderRadius(20)
    .backgroundColor(this.chosen() ? this.appStyle.palette.brandSoft : Color.Transparent)
    .accessibilityText(`${this.node.name} ${this.subtitle}`)
    .accessibilitySelected(this.chosen())
    .onClick((): void => { this.onPress(); })
  }
}
