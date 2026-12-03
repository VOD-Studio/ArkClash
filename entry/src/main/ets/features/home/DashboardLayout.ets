// 节点、开关、速率和出站模式固定在首屏，不再作为卡片；旧布局里的 speed、mode 读取时丢弃，status 改为出口卡。
export const DEFAULT_DASHBOARD_CARDS: string[] = ['services', 'exit', 'profile', 'groups', 'connections', 'vpn',
  'lan', 'memory'];
export const LEGACY_DASHBOARD_CARDS: string[] = ['exit', 'lan', 'services', 'profile', 'groups', 'connections', 'memory'];
export const DASHBOARD_CARDS: string[] = ['services', 'exit', 'profile', 'groups', 'connections', 'vpn', 'lan',
  'memory', 'lanp'];

// 设计稿里占半宽的卡片：相邻的两张并排成一行，其余整行。
const HALF_WIDTH_CARDS: string[] = ['exit', 'profile', 'vpn', 'lan', 'lanp'];

export function dashboardCardHalf(id: string): boolean {
  return HALF_WIDTH_CARDS.includes(id);
}

const CARD_NAMES: Record<string, string> = {
  'status': 'exit', 'currentOutbound': 'exit', 'networkSpeed': 'speed', 'outboundMode': 'mode', 'outboundModeV2': 'mode',
  'profiles': 'profile', 'proxyGroups': 'groups', 'vpnButton': 'vpn', 'serviceStatus': 'services',
  'connectionStats': 'connections', 'intranetIp': 'lan', 'memoryInfo': 'memory',
  'connections': 'connections', 'requests': 'connections', 'dnsQueries': 'connections',
  'trafficUsage': 'speed', 'networkDetection': 'lan'
};

export function dashboardCards(stored: string[]): string[] {
  const cards: string[] = [];
  for (const name of stored) {
    const id = CARD_NAMES[name] ?? name;
    if (DASHBOARD_CARDS.includes(id) && !cards.includes(id)) {
      cards.push(id);
    }
  }
  return cards;
}

export function movedDashboardCards(cards: string[], from: number, to: number): string[] {
  if (from < 0 || from >= cards.length || to < 0 || to >= cards.length) {
    return cards.slice();
  }
  const changed = cards.slice();
  const moved = changed.splice(from, 1)[0];
  changed.splice(to, 0, moved);
  return changed;
}

export function dashboardCardTitle(id: string): ResourceStr {
  switch (id) {
    case 'exit': return $r('app.string.card_exit');
    case 'profile': return $r('app.string.card_profile');
    case 'groups': return $r('app.string.card_group');
    case 'vpn': return $r('app.string.dash_vpn');
    case 'services': return $r('app.string.card_services');
    case 'connections': return $r('app.string.card_conn_stats');
    case 'lan': return $r('app.string.card_lan_ip');
    case 'lanp': return $r('app.string.lan_proxy');
    case 'memory': return $r('app.string.card_memory');
    default: return id;
  }
}

export function dashboardCardGlyph(id: string): string {
  switch (id) {
    case 'exit': return 'locate';
    case 'profile': return 'profiles';
    case 'groups': return 'layers';
    case 'vpn': return 'vpn';
    case 'services': return 'verified';
    case 'connections': return 'connections';
    case 'lan': return 'devices';
    case 'lanp': return 'wifi';
    default: return 'memory';
  }
}

export function dashboardCardDescription(id: string): ResourceStr {
  switch (id) {
    case 'exit': return $r('app.string.dash_card_description_exit');
    case 'connections': return $r('app.string.dash_card_description_connections');
    case 'memory': return $r('app.string.dash_card_description_memory');
    default: return '';
  }
}

const DASHBOARD_CARD_SEEDS: Record<string, number> = { 'exit': 0, 'vpn': 3, 'services': 5,
  'profile': 6, 'groups': 7, 'connections': 8, 'lan': 9, 'memory': 10, 'lanp': 11 };

export function dashboardCardMotionSeed(id: string): number {
  return DASHBOARD_CARD_SEEDS[id] ?? 0;
}
