// 节点、开关和速率固定在首屏；出站模式是可添加 / 移除的卡片，默认排第一张；旧布局里的 speed 读取时丢弃，status 改为出口卡。
export const DEFAULT_DASHBOARD_CARDS: string[] = ['mode', 'services', 'exit', 'lan', 'groups', 'profile', 'vpn',
  'connections', 'memory'];
export const LEGACY_DASHBOARD_CARDS: string[] = ['exit', 'lan', 'services', 'profile', 'groups', 'connections', 'memory'];
export const DASHBOARD_CARDS: string[] = ['mode', 'services', 'exit', 'profile', 'groups', 'connections', 'vpn', 'lan',
  'memory', 'traffic', 'lanp'];

// 占半宽的卡片：相邻两张并排成一行，出口与内网 IP 占整行以完整显示地址与归属信息。
const HALF_WIDTH_CARDS: string[] = ['profile', 'vpn', 'lanp'];

export function dashboardCardHalf(id: string): boolean {
  return HALF_WIDTH_CARDS.includes(id);
}

export interface DashboardSlot {
  x: number;
  y: number;
  width: number;
  height: number;
}

// 按首页的换行规则推算每张卡片的位置：相邻两张半宽并排、取较高者为行高，其余各占一行。
export function dashboardSlots(cards: string[], heights: Map<string, number>, width: number,
  gap: number): Map<string, DashboardSlot> {
  const slots = new Map<string, DashboardSlot>();
  const half = (width - gap) / 2;
  let y = 0;
  let index = 0;
  while (index < cards.length) {
    const first = cards[index];
    if (!dashboardCardHalf(first)) {
      const height = heights.get(first) ?? 0;
      slots.set(first, { x: 0, y: y, width: width, height: height });
      y += height + gap;
      index++;
      continue;
    }
    const second = index + 1 < cards.length && dashboardCardHalf(cards[index + 1]) ? cards[index + 1] : '';
    const height = Math.max(heights.get(first) ?? 0, second === '' ? 0 : heights.get(second) ?? 0);
    slots.set(first, { x: 0, y: y, width: half, height: height });
    if (second !== '') {
      slots.set(second, { x: half + gap, y: y, width: half, height: height });
    }
    y += height + gap;
    index += second === '' ? 1 : 2;
  }
  return slots;
}

// 两种顺序下落位相同时，手要朝换位方向偏出这么远才换。
const SAME_SLOT_SHIFT = 32;

// 被拖卡片的中心落在 (x, y) 时应排成的顺序：取落位中心离手最近的插入点。
// 只有比当前顺序近出 slack 以上才换，避免在两个落位的分界上来回跳。
// 整行卡越过一张落单的半宽卡时自身落位不变，只有半宽卡换行，这种情况看手偏向哪边。
export function dashboardDropOrder(order: string[], id: string, x: number, y: number,
  heights: Map<string, number>, width: number, gap: number, slack: number): string[] {
  const from = order.indexOf(id);
  if (from < 0) {
    return order;
  }
  const current = dashboardSlots(order, heights, width, gap).get(id);
  if (current === undefined) {
    return order;
  }
  const distance = (cards: string[]): number => {
    const slot = dashboardSlots(cards, heights, width, gap).get(id);
    return slot === undefined ? Number.MAX_VALUE :
      Math.hypot(slot.x + slot.width / 2 - x, slot.y + slot.height / 2 - y);
  };
  let best = order;
  let nearest = distance(order) - slack;
  for (let to = 0; to < order.length; to++) {
    if (to === from) {
      continue;
    }
    const candidate = movedDashboardCards(order, from, to);
    const next = distance(candidate);
    if (next < nearest) {
      best = candidate;
      nearest = next;
    }
  }
  if (best !== order) {
    return best;
  }
  const offset = y - current.y - current.height / 2;
  const step = offset > 0 ? 1 : -1;
  if (Math.abs(offset) > SAME_SLOT_SHIFT && from + step >= 0 && from + step < order.length) {
    const candidate = movedDashboardCards(order, from, from + step);
    const slot = dashboardSlots(candidate, heights, width, gap).get(id);
    if (slot !== undefined && slot.x === current.x && slot.y === current.y) {
      return candidate;
    }
  }
  return best;
}

const CARD_NAMES: Record<string, string> = {
  'status': 'exit', 'currentOutbound': 'exit', 'networkSpeed': 'speed', 'outboundMode': 'mode', 'outboundModeV2': 'mode',
  'profiles': 'profile', 'proxyGroups': 'groups', 'vpnButton': 'vpn', 'serviceStatus': 'services',
  'connectionStats': 'connections', 'intranetIp': 'lan', 'memoryInfo': 'memory',
  'connections': 'connections', 'requests': 'connections', 'dnsQueries': 'connections',
  'trafficUsage': 'traffic', 'networkDetection': 'lan'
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
    case 'mode': return $r('app.string.card_mode');
    case 'exit': return $r('app.string.card_exit');
    case 'profile': return $r('app.string.card_profile');
    case 'groups': return $r('app.string.card_group');
    case 'vpn': return $r('app.string.dash_vpn');
    case 'services': return $r('app.string.card_services');
    case 'connections': return $r('app.string.card_conn_stats');
    case 'lan': return $r('app.string.card_lan_ip');
    case 'lanp': return $r('app.string.lan_proxy');
    case 'memory': return $r('app.string.card_memory');
    case 'traffic': return $r('app.string.card_traffic_usage');
    default: return id;
  }
}

export function dashboardCardGlyph(id: string): string {
  switch (id) {
    case 'mode': return 'split';
    case 'exit': return 'locate';
    case 'profile': return 'profiles';
    case 'groups': return 'layers';
    case 'vpn': return 'vpn';
    case 'services': return 'verified';
    case 'connections': return 'connections';
    case 'lan': return 'devices';
    case 'lanp': return 'wifi';
    case 'traffic': return 'usage';
    default: return 'memory';
  }
}
