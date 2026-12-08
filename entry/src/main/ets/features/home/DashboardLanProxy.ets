import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { common } from '@kit.AbilityKit';
import { connection, Connection } from '../../client/Connection';
import { getAllowLan, getProxyPort } from '../../client/Controller';
import { DASHBOARD_CARD } from '../../components/Theme';
import { DashboardCardHeader } from './DashboardCardHeader';
import { dashboardLink, DashboardLink } from './DashboardLink';
import { copyText } from './DashboardCopy';
import { lanNetwork } from '../../client/LanAddress';

/** 局域网代理卡：开关局域网内其他设备访问本机代理端口；生效后点卡片复制代理地址。 */
@ComponentV2
export struct DashboardLanProxy {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Local conn: Connection = connection;
  // 卡片跟随隔帧的连接状态（DashboardLink），连接、断开那一帧不重算这张卡。
  @Local link: DashboardLink = dashboardLink;
  @Local port: number = 0;
  @Local effectiveAllow: boolean = false;
  @Local changing: boolean = false;
  private generation: number = 0;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.refresh();
  }

  aboutToDisappear(): void {
    this.generation++;
  }

  @Monitor('visible', 'conn.state', 'conn.coreReady', 'conn.configRevision', 'link.connected')
  sync(): void {
    this.refresh();
  }

  private async refresh(): Promise<void> {
    const generation = ++this.generation;
    if (!this.visible) {
      return;
    }
    if (!this.link.connected) {
      this.port = 0;
      this.effectiveAllow = false;
      return;
    }
    try {
      const port = await getProxyPort(this.context.filesDir);
      const allow = await getAllowLan(this.context.filesDir);
      if (generation === this.generation) {
        this.port = port;
        this.effectiveAllow = allow;
      }
    } catch (e) {
      // 在线刷新偶发失败时保留已有端口与状态，避免界面闪回「未开放端口」。
    }
  }

  private async changeAllow(allow: boolean): Promise<void> {
    if (!this.interactive || this.changing || allow === this.desired()) {
      return;
    }
    const previous = this.effectiveAllow;
    this.changing = true;
    this.effectiveAllow = allow;
    try {
      await this.conn.changeAllowLan(allow);
      if (this.conn.connected) {
        if (this.port <= 0) {
          this.port = await getProxyPort(this.context.filesDir);
        }
        const effective = await getAllowLan(this.context.filesDir);
        this.effectiveAllow = effective;
        if (effective !== allow) {
          throw new Error('allow-lan not applied');
        }
      }
    } catch (e) {
      this.effectiveAllow = previous;
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.dash_lan_failed') });
    } finally {
      this.changing = false;
    }
  }

  private desired(): boolean {
    return this.conn.allowLan ?? this.effectiveAllow;
  }

  private detail(): ResourceStr {
    if (!this.link.connected) {
      return this.desired() ? $r('app.string.lan_proxy_pending') : '—';
    }
    return this.port > 0 ? $r('app.string.dash_lan_port', this.port) : $r('app.string.dash_lan_no_port');
  }

  private async copy(): Promise<void> {
    if (!this.interactive || !this.link.connected || !this.effectiveAllow || this.port <= 0) {
      return;
    }
    try {
      const address = (await lanNetwork()).address;
      if (address !== '') {
        await copyText(this.getUIContext(), `${address}:${this.port}`);
      }
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.dash_copy_failed') });
    }
  }

  build() {
    Column() {
      Row({ space: 4 }) {
        Column() {
          DashboardCardHeader({ title: $r('app.string.lan_proxy'), glyph: 'wifi' })
        }
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.desired() })
          // 窄屏半宽卡要放下完整标题：开关略小，并借用一点右侧内边距。
          .width(40)
          .height(24)
          .margin({ right: -8 })
          .selectedColor(this.appStyle.palette.brand)
          .enabled(this.interactive && !this.changing)
          // 编辑态右上角让给拖动提示点。
          .opacity(this.interactive ? 1 : 0)
          .accessibilityText($r('app.string.lan_proxy'))
          .onChange((allow: boolean): void => { this.changeAllow(allow); })
      }
      .width('100%')
      .height(18)
      Text(this.desired() ? $r('app.string.dash_lan_on') : $r('app.string.lan_proxy_off'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(17.5)
        .lineHeight(22)
        .height(22)
        .fontWeight(600)
        .maxLines(1)
        .margin({ top: 12 })
      Text(this.detail())
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12.5)
        .lineHeight(17)
        .height(17)
        .fontFeature('"tnum" on')
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 2 })
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .accessibilityDescription($r('app.string.dash_lan_proxy_hint'))
    .onClick((): void => { this.copy(); })
  }
}
