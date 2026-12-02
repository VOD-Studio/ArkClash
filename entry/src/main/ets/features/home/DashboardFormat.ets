export interface DashboardTrafficValue {
  amount: string;
  unit: string;
}

const DASHBOARD_TRAFFIC_UNITS: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];
const DASHBOARD_COUNT_UNITS: string[] = ['', 'K', 'M', 'B', 'T'];

export function dashboardTrafficValue(bytes: number): DashboardTrafficValue {
  let amount = bytes;
  let unit = 0;
  while (amount >= 1024 && unit < DASHBOARD_TRAFFIC_UNITS.length - 1) {
    amount /= 1024;
    unit++;
  }
  const fixed = amount.toFixed(1);
  return { amount: fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed,
    unit: DASHBOARD_TRAFFIC_UNITS[unit] };
}

const DASHBOARD_RATE_UNITS: string[] = ['B/s', 'KB/s', 'MB/s', 'GB/s'];

/** 首页实时速率：最多三位有效数字，满 1000 进位，数字宽度有上限，每秒跳动不抖。 */
export function dashboardRateValue(bytesPerSecond: number): DashboardTrafficValue {
  let amount = Math.max(0, bytesPerSecond);
  let unit = 0;
  while (amount >= 1000 && unit < DASHBOARD_RATE_UNITS.length - 1) {
    amount /= 1024;
    unit++;
  }
  const text = amount >= 100 || unit === 0 ? Math.round(amount).toString() :
    amount >= 10 ? amount.toFixed(1) : amount.toFixed(2);
  return { amount: text, unit: DASHBOARD_RATE_UNITS[unit] };
}

export function dashboardTraffic(bytes: number): string {
  const show = dashboardTrafficValue(bytes);
  return `${show.amount} ${show.unit}`;
}

export function dashboardCount(count: number): string {
  if (count < 0) { return '—'; }
  if (count < 100000) {
    const digits = Math.floor(count).toString();
    let grouped = '';
    for (let i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 === 0) { grouped += ','; }
      grouped += digits.charAt(i);
    }
    return grouped;
  }
  let amount = count;
  let unit = 0;
  while (amount >= 1000 && unit < DASHBOARD_COUNT_UNITS.length - 1) {
    amount /= 1000;
    unit++;
  }
  let decimals = Math.max(0, 2 - Math.floor(Math.log10(amount)));
  let fixed = amount.toFixed(decimals);
  if (Number(fixed) >= 1000 && unit < DASHBOARD_COUNT_UNITS.length - 1) {
    amount /= 1000;
    unit++;
    decimals = Math.max(0, 2 - Math.floor(Math.log10(amount)));
    fixed = amount.toFixed(decimals);
  }
  while (fixed.includes('.') && fixed.endsWith('0')) { fixed = fixed.substring(0, fixed.length - 1); }
  if (fixed.endsWith('.')) { fixed = fixed.substring(0, fixed.length - 1); }
  return `${fixed}${DASHBOARD_COUNT_UNITS[unit]}`;
}
