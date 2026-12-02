import { BackgroundKeep, backgroundKeep } from '../../client/BackgroundKeep';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ListRow } from '../../components/ListRow';
import { TabPage } from '../../components/TabPage';
import { SettingsSection } from './SettingsSection';
import { ToolRoute } from './ToolRoutes';

@ComponentV2
export struct ToolsPage {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private keep: BackgroundKeep = backgroundKeep;
  @Param @Require scroller: Scroller;
  @Event onScrollDirection: (down: boolean) => void = () => {};
  @Param topInset: number = 0;
  @Event onOpen: (route: ToolRoute) => void = () => {};

  private entryValue(route: ToolRoute): ResourceStr {
    if (route !== ToolRoute.Run || !this.keep.enabled) {
      return '';
    }
    if (this.keep.permissionMissing) {
      return $r('app.string.run_keep_state_pending_auth');
    }
    switch (this.keep.state) {
      case 'active':
      case 'idle': return $r('app.string.run_keep_alive');
      case 'suspended': return $r('app.string.network_keep_alive_suspended');
      default: return $r('app.string.run_keep_state_attention');
    }
  }

  private entryValueDot(route: ToolRoute): ResourceColor | undefined {
    if (route !== ToolRoute.Run || !this.keep.enabled) {
      return undefined;
    }
    if (this.keep.permissionMissing) {
      return $r('app.color.status_error');
    }
    switch (this.keep.state) {
      case 'active': return $r('app.color.status_connected');
      case 'idle': return $r('app.color.status_idle');
      case 'suspended': return $r('app.color.warning');
      default: return $r('app.color.status_error');
    }
  }

  @Builder
  Content() {
    SettingsSection({ rows: (): void => this.Rows([
      new Entry(ToolRoute.Connections, $r('sys.symbol.list_bullet'), $r('app.string.tools_connections')),
      new Entry(ToolRoute.Dns, $r('sys.symbol.connection'), $r('app.string.tools_dns')),
      new Entry(ToolRoute.Resources, $r('sys.symbol.square_stack_3d'), $r('app.string.tools_resources')),
      new Entry(ToolRoute.Logs, $r('sys.symbol.doc_text'), $r('app.string.tools_logs'))
    ]) })
    SettingsSection({ heading: $r('app.string.tools_settings'), rows: (): void => this.Rows([
      new Entry(ToolRoute.Run, $r('sys.symbol.play_circle'), $r('app.string.tools_run')),
      new Entry(ToolRoute.General, $r('sys.symbol.slider_horizontal_2'), $r('app.string.tools_general')),
      new Entry(ToolRoute.Theme, $r('sys.symbol.paintpalette'), $r('app.string.tools_theme')),
      new Entry(ToolRoute.AccessControl, $r('sys.symbol.checkmark_shield'), $r('app.string.access_control_title')),
      new Entry(ToolRoute.AdvancedConfig, $r('sys.symbol.wrench_and_screwdriver'), $r('app.string.tools_advanced_config'))
    ]) })
    SettingsSection({ heading: $r('app.string.tools_other'), rows: (): void => this.Rows([
      new Entry(ToolRoute.Backup, $r('sys.symbol.doc_text'), $r('app.string.backup_title')),
      new Entry(ToolRoute.About, $r('sys.symbol.info_circle'), $r('app.string.tools_about'))
    ]) })
  }

  build() {
    TabPage({
      title: $r('app.string.tab_tools'),
      topInset: this.topInset,
      scroller: this.scroller,
      onScrollDirection: (down: boolean) => this.onScrollDirection(down),
      content: (): void => this.Content()
    })
  }

  @Builder
  Rows(entries: Entry[]) {
    ForEach(entries, (entry: Entry, index: number) => {
      if (index > 0) {
        Divider()
          .color(this.appStyle.palette.divider)
          .margin({ left: 50, right: 16 })
      }
      ListRow({
        icon: entry.icon,
        title: entry.title,
        value: this.entryValue(entry.route),
        valueDot: this.entryValueDot(entry.route),
        onTap: (): void => this.onOpen(entry.route)
      })
    }, (entry: Entry): string => entry.route)
  }
}

class Entry {
  route: ToolRoute;
  icon: Resource;
  title: Resource;

  constructor(route: ToolRoute, icon: Resource, title: Resource) {
    this.route = route;
    this.icon = icon;
    this.title = title;
  }
}
