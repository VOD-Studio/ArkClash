import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { common } from '@kit.AbilityKit';
import { connection, Connection, ConnectionState } from '../../client/Connection';
import { getMainGroup, GroupSummary } from '../../client/Controller';
import { traffic, Traffic } from '../../client/Traffic';
import { formatSpeed } from '../../components/Format';
import {
  homeHasPendingCleanup, homeRunActionLabel, homeRunFailureMessage, homeRuntimeAppearsStarted, homeShouldStopRuntime
} from './HomeRunControls';
import { SymbolIcon } from '../../components/SymbolIcon';

const BUTTON_SIZE = 40;
const PLAY_SIZE = 22;
const STOP_SIZE = 16;
const STOP_RADIUS = 4;

// 迷你栏会随页签栏重建，切换中要显示的节点名按配置缓存在模块里。
let lastNode: string = '';
let lastNodeProfile: string = '';

/**
 * 悬浮页签栏旁的迷你栏，对应音乐应用的「正在播放」。收起时只露出最左边的连接按钮；
 * 页面滚动、页签栏收起时展开，显示状态、当前节点和实时速率。
 */
@ComponentV2
export struct ConnectionBar {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param expanded: boolean = false;
  @Param visible: boolean = false;
  @Param profileId: string = '';
  @Event onOpen: () => void = () => {};
  @Local conn: Connection = connection;
  @Local stats: Traffic = traffic;
  @Local group: GroupSummary | undefined = undefined;
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
  private generation: number = 0;
  private groupProfile: string = '';

  @Monitor('expanded', 'profileId', 'conn.state', 'conn.coreReady', 'conn.routeRevision', 'conn.mode')
  refresh(): void {
    const generation = ++this.generation;
    const profile = this.profileId;
    // 同配置在线刷新保留上次节点名，新结果到达后再原地替换，避免闪成「已连接」。
    if (!this.conn.coreReady || profile !== this.groupProfile || this.conn.mode === 'direct') {
      this.group = undefined;
      this.groupProfile = profile;
    }
    if (this.expanded && this.conn.coreReady && this.conn.mode !== 'direct') {
      getMainGroup(this.context.filesDir).then((group: GroupSummary | undefined): void => {
        if (generation === this.generation && this.expanded && this.conn.coreReady) {
          this.group = group;
          this.groupProfile = profile;
          if (group !== undefined && group.node !== '') {
            lastNode = group.node;
            lastNodeProfile = profile;
          }
        }
      }).catch(() => {});
    }
  }

  build() {
    Row({ space: 2 }) {
      // 迷你栏重建时也能在首帧居中，展开时按钮仍在左端等高的正方形内。
      Stack({ alignContent: Alignment.Center }) {
        Button({ type: ButtonType.Circle }) {
          if (this.conn.busy) {
            // 切换中：淡色播放图标外面套一圈原生进度环。
            Stack() {
              SymbolIcon({ symbol: $r('sys.symbol.play_fill'), iconSize: PLAY_SIZE, iconColor: this.appStyle.palette.brand })
                .opacity(0.35)
              LoadingProgress()
                .width('100%')
                .height('100%')
                .color(this.appStyle.palette.brand)
            }
            .width(BUTTON_SIZE)
            .height(BUTTON_SIZE)
          } else if (this.connectedLike()) {
            // 系统图标库没有实心停止图标，直接画圆角方块。
            Row()
              .width(STOP_SIZE)
              .height(STOP_SIZE)
              .borderRadius(STOP_RADIUS)
              .backgroundColor(this.appStyle.palette.onBrand)
          } else {
            SymbolIcon({ symbol: $r('sys.symbol.play_fill'), iconSize: PLAY_SIZE, iconColor: this.appStyle.palette.brand })
          }
        }
        // 单独露出时整个圆钮就是按钮，连接后整圆填主题色；展开成迷你栏时缩成左端的小圆。
        .width(this.expanded ? BUTTON_SIZE : '100%')
        .height(this.expanded ? BUTTON_SIZE : '100%')
        .padding(0)
        .backgroundColor(!this.conn.busy && this.connectedLike() ? this.appStyle.palette.brand :
          this.expanded ? this.appStyle.palette.brandSoft : Color.Transparent)
        .enabled(this.conn.state !== ConnectionState.Disconnecting)
        .accessibilityText(homeRunActionLabel(this.conn.intent, this.conn.forward, this.conn.listenersOpen,
          this.conn.tunAttached, this.conn.vpnCreated, this.conn.hostState))
        .onClick((): void => {
          const shouldStop = homeShouldStopRuntime(this.conn.intent, this.conn.forward, this.conn.listenersOpen,
            this.conn.tunAttached, this.conn.vpnCreated, this.conn.hostState);
          const operation = shouldStop ? this.conn.disconnect(this.context) : this.conn.connect(this.context);
          operation.catch((error: Error): void => {
            if (this.visible) {
              const message = homeRunFailureMessage(error.message, this.cleanupPending(),
                shouldStop ? $r('app.string.dash_vpn_stop_failed') : $r('app.string.dash_vpn_connect_failed'));
              this.getUIContext().getPromptAction().showToast({ message: message, duration: 4000 });
            }
          });
        })
      }
      .height('100%')
      .aspectRatio(1)

      if (this.expanded) {
        Column({ space: 2 }) {
          Text(this.primaryText())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(14)
            .lineHeight(18)
            .height(18)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.secondaryText())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .lineHeight(16)
            .height(16)
            .fontColor($r('sys.color.font_secondary'))
            .fontFeature('"tnum" on')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ right: 12 })
        .onClick(() => this.onOpen())
      }
    }
    .height('100%')
  }

  private connectedLike(): boolean {
    return homeRuntimeAppearsStarted(this.conn.intent, this.conn.forward, this.conn.listenersOpen,
      this.conn.tunAttached, this.conn.vpnCreated, this.conn.hostState) ||
      this.conn.state === ConnectionState.Disconnecting;
  }

  private cleanupPending(): boolean {
    return homeHasPendingCleanup(this.conn.forward, this.conn.listenersOpen, this.conn.tunAttached,
      this.conn.vpnCreated, this.conn.hostState);
  }

  private primaryText(): ResourceStr {
    if (this.conn.hostState === 'unknown' && !this.conn.busy) {
      return $r('app.string.dash_runtime_unknown');
    }
    if (this.cleanupPending() && this.conn.state !== ConnectionState.Disconnecting) {
      return $r('app.string.dash_cleanup_required');
    }
    // 断开后内核可能仍在运行，第一行只在已连接时放节点名。
    if (this.conn.connected && this.group !== undefined) {
      return this.group.node;
    }
    switch (this.conn.state) {
      case ConnectionState.Connecting:
        return $r('app.string.status_connecting');
      case ConnectionState.Connected:
        return $r('app.string.status_connected');
      case ConnectionState.Disconnecting:
        return $r('app.string.status_disconnecting');
      default:
        return $r('app.string.status_disconnected');
    }
  }

  private secondaryText(): ResourceStr {
    if (this.conn.hostState === 'unknown' && !this.conn.busy) {
      return $r('app.string.dash_runtime_tap_to_confirm');
    }
    if (this.cleanupPending() && this.conn.state !== ConnectionState.Disconnecting) {
      return $r('app.string.dash_stop_retry');
    }
    // 切换中第一行是状态，这一行放节点名。
    if (this.conn.busy) {
      return lastNodeProfile === this.profileId && lastNode !== '' ? lastNode : $r('app.string.node_after_connect');
    }
    if (!this.conn.connected) {
      return $r('app.string.bar_tap_to_connect');
    }
    return this.stats.stale ? $r('app.string.bar_traffic_stale') :
      `↓ ${formatSpeed(this.stats.down)}  ↑ ${formatSpeed(this.stats.up)}`;
  }
}
