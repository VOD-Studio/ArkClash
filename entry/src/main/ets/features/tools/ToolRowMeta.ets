import { appUpdateState, AppUpdateState, formatDisplayVersion } from '../../client/AppUpdate';
import { BackgroundKeep, backgroundKeep } from '../../client/BackgroundKeep';
import { Connection, connection } from '../../client/Connection';
import { DiagnosticStats, diagnosticStats } from '../../client/Diagnostics';
import { GeneralSettingsState, generalSettingsState } from '../../client/GeneralSettings';
import { MitmSummaryState, mitmSummary } from '../../client/Mitm';
import { TrafficUsage, trafficUsage } from '../../client/TrafficUsage';
import { trafficStatisticsEnabled } from '../../shared/GeneralSettings';
import { formatBytes } from '../../components/Format';
import { ListRow } from '../../components/ListRow';
import {
  RowCornerRadii, RowExpandController, RowExpandRect, rowCornerRadii
} from '../../components/RowExpandTransition';
import { CARD_RADIUS } from '../../components/Theme';
import { ToolRoute } from './ToolRoutes';
import { toolsSummary, ToolsSummaryState } from './ToolsSummary';

export class ToolsEntry {
  route: ToolRoute;
  icon: string;
  title: Resource;

  constructor(route: ToolRoute, icon: string, title: Resource) {
    this.route = route;
    this.icon = icon;
    this.title = title;
  }
}

export interface ToolRowOrigin {
  entry: ToolsEntry;
  rowId: string;
  rect: RowExpandRect;
}

export function toolRowId(route: ToolRoute): string {
  return `tools_row_${route}`;
}

export const TOOLS_DAILY_ENTRIES: ToolsEntry[] = [
  new ToolsEntry(ToolRoute.Run, 'run', $r('app.string.tools_run')),
  new ToolsEntry(ToolRoute.AccessControl, 'verified', $r('app.string.access_control_title')),
  new ToolsEntry(ToolRoute.LanSharing, 'lan', $r('app.string.tools_lan_sharing')),
  new ToolsEntry(ToolRoute.Theme, 'theme', $r('app.string.tools_theme'))
];

export const TOOLS_RULE_ENTRIES: ToolsEntry[] = [
  new ToolsEntry(ToolRoute.AddedRules, 'addedRules', $r('app.string.added_rules_title')),
  new ToolsEntry(ToolRoute.RuleTest, 'locate', $r('app.string.tools_rule_test')),
  new ToolsEntry(ToolRoute.Extensions, 'ruleSets', $r('app.string.tools_extensions'))
];

export const TOOLS_NETWORK_KERNEL_ENTRIES: ToolsEntry[] = [
  new ToolsEntry(ToolRoute.Network, 'intranet', $r('app.string.network_title')),
  new ToolsEntry(ToolRoute.DnsOverrides, 'advanced', $r('app.string.tools_dns_settings')),
  new ToolsEntry(ToolRoute.Mitm, 'encrypted', $r('app.string.mitm_title')),
  new ToolsEntry(ToolRoute.SpeedSubscription, 'speedtest', $r('app.string.tools_speed_sub')),
  new ToolsEntry(ToolRoute.KernelResources, 'memory', $r('app.string.tools_kernel_resources'))
];

export const TOOLS_OTHER_ENTRIES: ToolsEntry[] = [
  new ToolsEntry(ToolRoute.Backup, 'backup', $r('app.string.backup_title')),
  new ToolsEntry(ToolRoute.About, 'about', $r('app.string.tools_about'))
];

function toolRecordEntries(captureLogs: boolean, showMitmCaptures: boolean): ToolsEntry[] {
  const list: ToolsEntry[] = [
    new ToolsEntry(ToolRoute.Connections, 'connections', $r('app.string.tools_connections')),
    new ToolsEntry(ToolRoute.Requests, 'record', $r('app.string.tools_requests')),
    new ToolsEntry(ToolRoute.Dns, 'network', $r('app.string.tools_dns')),
    new ToolsEntry(ToolRoute.TrafficStats, 'traffic', $r('app.string.tools_traffic_stats'))
  ];
  if (showMitmCaptures) {
    list.push(new ToolsEntry(ToolRoute.MitmCaptures, 'encrypted', $r('app.string.mitm_captures_short')));
  }
  if (captureLogs) {
    list.push(new ToolsEntry(ToolRoute.Logs, 'logs', $r('app.string.tools_logs')));
  }
  return list;
}

/** 工具页的分组，按页面自上而下的顺序。 */
export enum ToolGroup {
  Records,
  Daily,
  Rules,
  NetworkKernel,
  Other
}

const TOOL_GROUPS: ToolGroup[] = [
  ToolGroup.Records, ToolGroup.Daily, ToolGroup.Rules, ToolGroup.NetworkKernel, ToolGroup.Other
];

/** 某一组当前要显示的行；记录组的日志与抓包行分别跟随「记录日志」与 MITM 抓包开关。 */
export function toolGroupEntries(group: ToolGroup, captureLogs: boolean, showMitmCaptures: boolean = false): ToolsEntry[] {
  switch (group) {
    case ToolGroup.Records:
      return toolRecordEntries(captureLogs, showMitmCaptures);
    case ToolGroup.Daily:
      return TOOLS_DAILY_ENTRIES;
    case ToolGroup.Rules:
      return TOOLS_RULE_ENTRIES;
    case ToolGroup.NetworkKernel:
      return TOOLS_NETWORK_KERNEL_ENTRIES;
    default:
      return TOOLS_OTHER_ENTRIES;
  }
}

/** 按当前分组实时算出行圆角；若该行已隐藏（如关闭日志采集后的日志行），返回 undefined。 */
export function toolRowCorners(route: ToolRoute, captureLogs: boolean, showMitmCaptures: boolean = false): RowCornerRadii | undefined {
  for (let g = 0; g < TOOL_GROUPS.length; g++) {
    const group = toolGroupEntries(TOOL_GROUPS[g], captureLogs, showMitmCaptures);
    for (let i = 0; i < group.length; i++) {
      if (group[i].route === route) {
        return rowCornerRadii(i, group.length, CARD_RADIUS);
      }
    }
  }
  return undefined;
}

function hasAppUpdate(updates: AppUpdateState): boolean {
  const release = updates.release;
  return release !== undefined && (release.available !== '' || release.galleryUpdate);
}

function lanPort(general: GeneralSettingsState): number {
  const port = general.saved.ports?.mixed ?? 7890;
  return port > 0 ? port : 7890;
}

export function toolEntryValue(route: ToolRoute, conn: Connection, keep: BackgroundKeep,
  stats: DiagnosticStats, usage: TrafficUsage, general: GeneralSettingsState,
  updates: AppUpdateState, summary: ToolsSummaryState, mitm: MitmSummaryState = mitmSummary): ResourceStr {
  switch (route) {
    case ToolRoute.Mitm:
      if (!mitm.loaded) {
        return '';
      }
      if (conn.coreReady && (mitm.runtimeEnabled || mitm.captureEnabled)) {
        return mitm.captureEnabled && mitm.recording ?
          $r('app.string.mitm_tools_recording', mitm.captureCount) : $r('app.string.mitm_state_on');
      }
      return mitm.managedEnabled ? $r('app.string.mitm_state_on') : $r('app.string.tools_state_off');
    case ToolRoute.MitmCaptures:
      if (!conn.coreReady || !mitm.captureEnabled) {
        return '';
      }
      return mitm.recording ? $r('app.string.mitm_tools_recording', mitm.captureCount) :
        `${mitm.captureCount}`;
    case ToolRoute.Connections:
      return conn.connected && stats.synced ? `${stats.live}` : '';
    case ToolRoute.Requests:
      return conn.connected && stats.synced && stats.failed > 0 ?
        $r('app.string.tools_failed_count', stats.failed) : '';
    case ToolRoute.TrafficStats:
      if (!trafficStatisticsEnabled(general.saved)) {
        return $r('app.string.tools_state_off');
      }
      return usage.days.length > 0 ?
        $r('app.string.tools_today_usage', formatBytes(usage.days[usage.days.length - 1])) : '';
    case ToolRoute.Run:
      if (!keep.enabled) {
        return $r('app.string.tools_run_foreground_only');
      }
      if (keep.permissionMissing) {
        return $r('app.string.run_keep_state_pending_auth');
      }
      switch (keep.state) {
        case 'active':
        case 'idle': return $r('app.string.run_keep_alive');
        case 'suspended': return $r('app.string.network_keep_alive_suspended');
        default: return $r('app.string.run_keep_state_attention');
      }
    case ToolRoute.AccessControl:
      if (summary.accessMode === 'trusted') {
        return $r('app.string.tools_access_whitelist', summary.accessCount);
      }
      if (summary.accessMode === 'blocked') {
        return $r('app.string.tools_access_blacklist', summary.accessCount);
      }
      return summary.loaded ? $r('app.string.tools_state_off') : '';
    case ToolRoute.LanSharing:
      return conn.allowLan ?
        $r('app.string.tools_lan_enabled', lanPort(general)) : $r('app.string.tools_state_off');
    case ToolRoute.AddedRules:
      return summary.loaded ? $r('app.string.tools_count_rules', summary.addedRulesCount) : '';
    case ToolRoute.Extensions:
      return summary.loaded ? $r('app.string.tools_count_items', summary.extensionTotal) : '';
    case ToolRoute.DnsOverrides:
      if (!summary.loaded) {
        return '';
      }
      return summary.dnsOverridden ? $r('app.string.tools_dns_overridden') : $r('app.string.tools_dns_follow');
    case ToolRoute.Backup:
      return summary.loaded && summary.backupDavBound ? $r('app.string.tools_backup_webdav_bound') : '';
    case ToolRoute.About:
      if (hasAppUpdate(updates)) {
        return $r('app.string.tools_about_update_available');
      }
      return summary.appVersion !== '' ? `v${formatDisplayVersion(summary.appVersion)}` : '';
    default:
      return '';
  }
}

export function toolEntryValueDot(route: ToolRoute, conn: Connection, keep: BackgroundKeep,
  stats: DiagnosticStats, updates: AppUpdateState, mitm: MitmSummaryState = mitmSummary): ResourceColor | undefined {
  switch (route) {
    case ToolRoute.Mitm:
      if (conn.coreReady && (mitm.runtimeEnabled || mitm.captureEnabled)) {
        return $r('app.color.status_connected');
      }
      return undefined;
    case ToolRoute.MitmCaptures:
      if (!conn.coreReady || !mitm.captureEnabled) {
        return undefined;
      }
      return mitm.recording ? $r('app.color.status_error') : $r('app.color.status_idle');
    case ToolRoute.Connections:
      return conn.connected && stats.synced ? $r('app.color.status_connected') : undefined;
    case ToolRoute.Requests:
      return conn.connected && stats.synced && stats.failed > 0 ?
        $r('app.color.status_error') : undefined;
    case ToolRoute.Run:
      if (!keep.enabled) {
        return $r('app.color.status_idle');
      }
      if (keep.permissionMissing) {
        return $r('app.color.status_error');
      }
      switch (keep.state) {
        case 'active':
        case 'idle': return $r('app.color.status_connected');
        case 'suspended': return $r('app.color.warning');
        default: return $r('app.color.status_error');
      }
    case ToolRoute.About:
      return hasAppUpdate(updates) ? $r('app.color.status_error') : undefined;
    default:
      return undefined;
  }
}

/** 转场外框里的行影子：复用 ListRow 与实时状态源，确保在二级页改过开关或主题后落位仍与真实行完全重合。 */
@ComponentV2
export struct ToolRowGhost {
  @Param @Require entry: ToolsEntry;
  @Param @Require controller: RowExpandController;
  @Local private conn: Connection = connection;
  @Local private keep: BackgroundKeep = backgroundKeep;
  @Local private stats: DiagnosticStats = diagnosticStats;
  @Local private usage: TrafficUsage = trafficUsage;
  @Local private general: GeneralSettingsState = generalSettingsState;
  @Local private updates: AppUpdateState = appUpdateState;
  @Local private summary: ToolsSummaryState = toolsSummary;
  @Local private mitm: MitmSummaryState = mitmSummary;

  build() {
    ListRow({
      iconName: this.entry.icon,
      title: this.entry.title,
      value: toolEntryValue(this.entry.route, this.conn, this.keep, this.stats,
        this.usage, this.general, this.updates, this.summary, this.mitm),
      valueDot: toolEntryValueDot(this.entry.route, this.conn, this.keep, this.stats, this.updates, this.mitm),
      accessoryOpacity: this.controller.accessoryAlpha,
      titleOpacity: this.controller.titleAlpha,
      titleScale: this.controller.titleScale,
      titleShiftX: this.controller.titleShiftX
    })
      .hitTestBehavior(HitTestMode.None)
  }
}
