export const TUN_IPV4 = '172.19.0.1';
export const TUN_IPV4_PREFIX = 30;
export const TUN_IPV4_DNS = '172.19.0.2';
export const DEFAULT_TUN_IPV4_CIDR = `${TUN_IPV4}/${TUN_IPV4_PREFIX}`;
export const TUN_IPV6 = 'fdfe:dcba:9876::1';
export const TUN_IPV6_PREFIX = 126;
export const TUN_IPV6_DNS = 'fdfe:dcba:9876::2';
export const DEFAULT_TUN_IPV6_CIDR = `${TUN_IPV6}/${TUN_IPV6_PREFIX}`;
// 鸿蒙上本应用经 protectProcessNet 与 blockedApplications 排除出 VPN 且禁用 netlink，
// system/mixed 协议栈依赖本地 TCP 监听回环接管，会导致外部 App TCP 无法完成握手；
// 仅用于兼容已保存的偏好，实际转发统一使用 Mahoro 的 tcpip。
export const TUN_STACKS: string[] = ['gvisor', 'mips'];
const LEGACY_UNSUPPORTED_TUN_STACKS: string[] = ['system', 'mixed'];
export const TUN_CONGESTION_CONTROLLERS: string[] = ['cubic', 'reno', 'bbr', 'bbr3'];
export const MAX_TUN_MTU = 1500;
export const MAX_ROUTE_ENTRIES = 64;
// API 23 起系统名单上限 256：黑名单本应用占 1 个名额，白名单不含本应用。
export const MAX_VPN_EXCLUDED_APPS = 255;
export const MAX_VPN_TRUSTED_APPS = 256;

export type VpnAppAccessMode = 'off' | 'blocked' | 'trusted';
export const VPN_APP_ACCESS_MODES: VpnAppAccessMode[] = ['off', 'blocked', 'trusted'];

const MAX_VPN_ROUTES = 1024;
const PRIVATE_ROUTES = ['0.0.0.0/8', '10.0.0.0/8', '127.0.0.0/8', '169.254.0.0/16', '172.16.0.0/12',
  '192.168.0.0/16', '224.0.0.0/4', '255.255.255.255/32', 'fc00::/7', 'fe80::/10', 'ff00::/8'];
const BM_DUMP_HEADER = /^(?:ID|userId)\s*:\s*\d+:?$/i;

export interface VpnNetworkSnapshot {
  stack?: string;
  ipv6?: boolean;
  dnsHijacking?: boolean;
  mtu?: number;
  congestionController?: string;
  inet4Address?: string;
  inet6Address?: string;
  bypassPrivateRoute?: boolean;
  routeAddress?: string[];
  routeExcludeAddress?: string[];
  appAccessMode?: string;
  excludedApplications?: string[];
  trustedApplications?: string[];
}

export interface BundleImportResult {
  valid: string[];
  invalid: string[];
  skippedOwn: boolean;
}

export class VpnNetworkSettings implements VpnNetworkSnapshot {
  stack: string = 'gvisor';
  ipv6: boolean = false;
  dnsHijacking: boolean = true;
  mtu: number = MAX_TUN_MTU;
  congestionController: string = 'cubic';
  // 空串表示使用默认 TUN 地址（DEFAULT_TUN_IPV4_CIDR / DEFAULT_TUN_IPV6_CIDR），与 ark-engine 一致。
  inet4Address: string = '';
  inet6Address: string = '';
  bypassPrivateRoute: boolean = false;
  routeAddress: string[] = [];
  routeExcludeAddress: string[] = [];
  appAccessMode: VpnAppAccessMode = 'off';
  excludedApplications: string[] = [];
  trustedApplications: string[] = [];

  copy(): VpnNetworkSettings {
    const next = new VpnNetworkSettings();
    next.stack = this.stack;
    next.ipv6 = this.ipv6;
    next.dnsHijacking = this.dnsHijacking;
    next.mtu = this.mtu;
    next.congestionController = this.congestionController;
    next.inet4Address = this.inet4Address;
    next.inet6Address = this.inet6Address;
    next.bypassPrivateRoute = this.bypassPrivateRoute;
    next.routeAddress = this.routeAddress.slice();
    next.routeExcludeAddress = this.routeExcludeAddress.slice();
    next.appAccessMode = this.appAccessMode;
    next.excludedApplications = this.excludedApplications.slice();
    next.trustedApplications = this.trustedApplications.slice();
    return next;
  }
}

export function isValidBundleName(name: string): boolean {
  if (typeof name !== 'string' || name.length < 7 || name.length > 128 || !/^[a-z]/i.test(name)) {
    return false;
  }
  const segments = name.split('.');
  return segments.length >= 3 &&
    segments.every((segment: string): boolean => /^[a-z0-9](?:[a-z0-9_]*[a-z0-9])?$/i.test(segment));
}

export function vpnApplicationList(apps: string[] | undefined, own: string, limit: number): string[] {
  if (apps !== undefined && !Array.isArray(apps)) { throw new Error('invalid_bundle_name'); }
  const entries = new Set<string>();
  for (const name of apps ?? []) {
    if (name === own) { continue; }
    if (!isValidBundleName(name)) {
      throw new Error('invalid_bundle_name');
    }
    entries.add(name);
  }
  if (entries.size > limit) { throw new Error('too_many_apps'); }
  return Array.from(entries);
}

export function vpnExcludedApplications(apps: string[] | undefined, own: string): string[] {
  return vpnApplicationList(apps, own, MAX_VPN_EXCLUDED_APPS);
}

export function vpnTrustedApplications(apps: string[] | undefined, own: string): string[] {
  return vpnApplicationList(apps, own, MAX_VPN_TRUSTED_APPS);
}

export function inferAppAccessMode(mode: string | undefined, excluded: string[]): VpnAppAccessMode {
  if (mode === undefined || mode === '') {
    return excluded.length > 0 ? 'blocked' : 'off';
  }
  if (mode === 'off' || mode === 'blocked' || mode === 'trusted') {
    return mode;
  }
  throw new Error('invalid_option');
}

export function normalizeVpnNetworkSettings(raw: VpnNetworkSnapshot | undefined, own: string,
  strict: boolean = false): VpnNetworkSettings {
  const settings = new VpnNetworkSettings();
  if (raw === undefined) {
    return settings;
  }
  const rawStack = raw.stack ?? settings.stack;
  settings.stack = LEGACY_UNSUPPORTED_TUN_STACKS.includes(rawStack) ? 'gvisor' : rawStack;
  settings.ipv6 = raw.ipv6 ?? settings.ipv6;
  settings.dnsHijacking = raw.dnsHijacking ?? settings.dnsHijacking;
  settings.mtu = raw.mtu ?? settings.mtu;
  settings.congestionController = raw.congestionController ?? settings.congestionController;
  settings.inet4Address = typeof raw.inet4Address === 'string' ? raw.inet4Address.trim() : '';
  settings.inet6Address = typeof raw.inet6Address === 'string' ? raw.inet6Address.trim() : '';
  settings.bypassPrivateRoute = raw.bypassPrivateRoute ?? settings.bypassPrivateRoute;
  settings.routeAddress = Array.isArray(raw.routeAddress) ? raw.routeAddress.slice() : [];
  settings.routeExcludeAddress = Array.isArray(raw.routeExcludeAddress) ? raw.routeExcludeAddress.slice() : [];
  settings.excludedApplications = vpnExcludedApplications(raw.excludedApplications, own);
  settings.trustedApplications = vpnTrustedApplications(raw.trustedApplications, own);
  settings.appAccessMode = inferAppAccessMode(raw.appAccessMode, settings.excludedApplications);
  if (strict) {
    if (!Number.isInteger(settings.mtu) || settings.mtu < minTunMtu(settings.ipv6) || settings.mtu > MAX_TUN_MTU) {
      throw new Error('invalid_mtu');
    }
    if (!TUN_STACKS.includes(settings.stack) || !TUN_CONGESTION_CONTROLLERS.includes(settings.congestionController)) {
      throw new Error('invalid_option');
    }
    if (settings.inet4Address !== '') {
      settings.inet4Address = resolveTunAddress(settings.inet4Address, false).cidr;
    }
    if (settings.inet6Address !== '') {
      settings.inet6Address = resolveTunAddress(settings.inet6Address, true).cidr;
    }
    if (settings.appAccessMode === 'trusted' && settings.trustedApplications.length === 0) {
      throw new Error('empty_trusted_apps');
    }
    vpnRoutePrefixes(settings);
  }
  return settings;
}

function sameStringSet(left: string[], right: string[]): boolean {
  if (left.length !== right.length) {
    return false;
  }
  const set = new Set<string>(left);
  return set.size === right.length && right.every((entry: string): boolean => set.has(entry));
}

/** 仅比较当前生效的分应用模式与对应名单；调整未启用名单不触发重连提示。 */
export function vpnAccessEffectiveEqual(previous: VpnNetworkSettings, next: VpnNetworkSettings): boolean {
  if (previous.appAccessMode !== next.appAccessMode) {
    return false;
  }
  if (next.appAccessMode === 'blocked') {
    return sameStringSet(previous.excludedApplications, next.excludedApplications);
  }
  if (next.appAccessMode === 'trusted') {
    return sameStringSet(previous.trustedApplications, next.trustedApplications);
  }
  return true;
}

/** 解析多行包名或 hdc shell bm dump -a 输出，自动去重、跳过自身包名并收集非法项。 */
export function parseBundleImportText(raw: string, own: string): BundleImportResult {
  const valid = new Set<string>();
  const invalid = new Set<string>();
  let skippedOwn = false;
  for (const line of raw.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (trimmed === '' || trimmed.startsWith('#') || trimmed.startsWith('//') || BM_DUMP_HEADER.test(trimmed)) {
      continue;
    }
    for (const part of trimmed.split(/[\s,;，；]+/)) {
      const token = part.replace(/^["'`]+|["'`]+$/g, '');
      if (token === '') {
        continue;
      }
      if (token === own) {
        skippedOwn = true;
        continue;
      }
      if (isValidBundleName(token)) {
        valid.add(token);
      } else {
        invalid.add(token);
      }
    }
  }
  return { valid: Array.from(valid), invalid: Array.from(invalid), skippedOwn: skippedOwn };
}

export function minTunMtu(ipv6: boolean): number {
  return ipv6 ? 1280 : 576;
}

export class TunAddressEndpoint {
  readonly cidr: string;
  readonly address: string;
  readonly prefixLength: number;
  readonly dnsAddress: string;
  readonly ipv6: boolean;

  constructor(address: string, prefixLength: number, dnsAddress: string, ipv6: boolean) {
    this.address = address;
    this.prefixLength = prefixLength;
    this.cidr = `${address}/${prefixLength}`;
    this.dnsAddress = dnsAddress;
    this.ipv6 = ipv6;
  }
}

export class VpnRoutePrefix {
  readonly address: string;
  readonly length: number;
  readonly ipv6: boolean;

  constructor(address: string, length: number, ipv6: boolean) {
    this.address = address;
    this.length = length;
    this.ipv6 = ipv6;
  }
}

function ipv4Bits(address: string): string {
  const parts = address.split('.');
  if (parts.length !== 4 || parts.some((part: string): boolean =>
    !/^(0|[1-9][0-9]{0,2})$/.test(part) || Number(part) > 255)) {
    throw new Error('invalid_cidr');
  }
  return parts.map((part: string): string => Number(part).toString(2).padStart(8, '0')).join('');
}

function ipv6Bits(address: string): string {
  if (address.includes('.')) {
    const lastColon = address.lastIndexOf(':');
    const tail = ipv4Bits(address.slice(lastColon + 1));
    address = address.slice(0, lastColon + 1) + parseInt(tail.slice(0, 16), 2).toString(16) + ':' +
      parseInt(tail.slice(16), 2).toString(16);
  }
  const sides = address.split('::');
  const left = sides[0] === '' ? [] : sides[0].split(':');
  const right = sides.length === 2 && sides[1] !== '' ? sides[1].split(':') : [];
  const missing = 8 - left.length - right.length;
  if (sides.length > 2 || (sides.length === 1 ? missing !== 0 : missing < 1)) {
    throw new Error('invalid_cidr');
  }
  const words = left.concat(new Array<string>(missing).fill('0'), right);
  if (words.some((word: string): boolean => !/^[\da-fA-F]{1,4}$/.test(word))) {
    throw new Error('invalid_cidr');
  }
  return words.map((word: string): string => parseInt(word, 16).toString(2).padStart(16, '0')).join('');
}

function parsePrefixes(entries: string[], ipv6: boolean): string[] {
  return entries.filter((entry: string): boolean => entry.includes(':') === ipv6)
    .map((entry: string): string => {
      const parts = entry.split('/');
      const length = Number(parts[1]);
      if (entry.length > 49 || parts.length !== 2 || !/^(0|[1-9][0-9]{0,2})$/.test(parts[1]) ||
        length > (ipv6 ? 128 : 32)) {
        throw new Error('invalid_cidr');
      }
      return (ipv6 ? ipv6Bits(parts[0]) : ipv4Bits(parts[0])).slice(0, length);
    });
}

function subtractRoutes(included: string[], excluded: string[]): string[] {
  let routes: string[] = [];
  for (const prefix of included.sort()) {
    if (!routes.some((existing: string): boolean => prefix.startsWith(existing))) {
      routes.push(prefix);
    }
  }
  for (const exclusion of excluded.sort()) {
    const remaining: string[] = [];
    for (const route of routes) {
      if (route.startsWith(exclusion)) {
        continue;
      }
      if (!exclusion.startsWith(route)) {
        remaining.push(route);
        continue;
      }
      for (let bit = route.length; bit < exclusion.length; bit++) {
        remaining.push(exclusion.slice(0, bit) + (exclusion[bit] === '0' ? '1' : '0'));
      }
    }
    if (remaining.length > MAX_VPN_ROUTES) {
      throw new Error('too_many_routes');
    }
    routes = remaining;
  }
  return routes;
}

function incrementBits(bits: string): string | undefined {
  const chars = bits.split('');
  for (let i = chars.length - 1; i >= 0; i--) {
    if (chars[i] === '0') {
      chars[i] = '1';
      return chars.join('');
    }
    chars[i] = '0';
  }
  return undefined;
}

function isIpv4Special(bits: string): boolean {
  // 拒绝未指定、广播、回环（127/8）与组播（224/4）。
  return !bits.includes('1') || !bits.includes('0') || bits.startsWith('01111111') || bits.startsWith('1110');
}

function isIpv6Special(bits: string): boolean {
  // 拒绝未指定（::）、回环（::1）、组播（ff00::/8）与 IPv4 映射（::ffff:0:0/96）。
  const isZero = !bits.includes('1');
  const isLoopback = !bits.slice(0, 127).includes('1') && bits[127] === '1';
  const isMulticast = bits.startsWith('11111111');
  const isV4Mapped = !bits.slice(0, 80).includes('1') && bits.slice(80, 96) === '1111111111111111';
  return isZero || isLoopback || isMulticast || isV4Mapped;
}

function formatBitsAddress(bits: string, ipv6: boolean): string {
  if (!ipv6) {
    const octets: string[] = [];
    for (let offset = 0; offset < 32; offset += 8) {
      octets.push(parseInt(bits.slice(offset, offset + 8), 2).toString(10));
    }
    return octets.join('.');
  }
  const words: number[] = [];
  for (let offset = 0; offset < 128; offset += 16) {
    words.push(parseInt(bits.slice(offset, offset + 16), 2));
  }
  // 按 RFC 5952 压缩最长连续零段（至少两段），保证与 Rust IpNet 和系统接口地址格式一致。
  let bestStart = -1;
  let bestLen = 0;
  let curStart = -1;
  let curLen = 0;
  for (let i = 0; i < words.length; i++) {
    if (words[i] === 0) {
      if (curStart < 0) { curStart = i; }
      curLen++;
      if (curLen > bestLen) {
        bestStart = curStart;
        bestLen = curLen;
      }
    } else {
      curStart = -1;
      curLen = 0;
    }
  }
  if (bestLen < 2) {
    return words.map((word: number): string => word.toString(16)).join(':');
  }
  const left = words.slice(0, bestStart).map((word: number): string => word.toString(16)).join(':');
  const right = words.slice(bestStart + bestLen).map((word: number): string => word.toString(16)).join(':');
  return `${left}::${right}`;
}

/** 解析并校验自定义 TUN CIDR，空串返回默认地址，DNS 地址由接口地址 +1 推导。 */
export function resolveTunAddress(raw: string | undefined, ipv6: boolean): TunAddressEndpoint {
  const text = (raw ?? '').trim();
  if (text === '') {
    return ipv6 ?
      new TunAddressEndpoint(TUN_IPV6, TUN_IPV6_PREFIX, TUN_IPV6_DNS, true) :
      new TunAddressEndpoint(TUN_IPV4, TUN_IPV4_PREFIX, TUN_IPV4_DNS, false);
  }
  const invalidCode = ipv6 ? 'invalid_ipv6_address' : 'invalid_ipv4_address';
  const noRoomCode = ipv6 ? 'ipv6_address_no_room' : 'ipv4_address_no_room';
  if (text.length > 49 || text.includes('%') || /\s/.test(text)) {
    throw new Error(invalidCode);
  }
  const parts = text.split('/');
  if (parts.length !== 2 || !/^(0|[1-9][0-9]{0,2})$/.test(parts[1])) {
    throw new Error(invalidCode);
  }
  const ipText = parts[0];
  if (ipText.includes(':') !== ipv6) {
    throw new Error(invalidCode);
  }
  const size = ipv6 ? 128 : 32;
  const prefix = Number(parts[1]);
  if (prefix > size) {
    throw new Error(invalidCode);
  }
  let bits = '';
  try {
    bits = ipv6 ? ipv6Bits(ipText) : ipv4Bits(ipText);
  } catch (_error) {
    throw new Error(invalidCode);
  }
  if (ipv6 ? isIpv6Special(bits) : isIpv4Special(bits)) {
    throw new Error(invalidCode);
  }
  const nextBits = incrementBits(bits);
  if (nextBits === undefined || nextBits.slice(0, prefix) !== bits.slice(0, prefix)) {
    throw new Error(noRoomCode);
  }
  if (!ipv6) {
    const hostBits = bits.slice(prefix);
    const nextHostBits = nextBits.slice(prefix);
    // IPv4 接口地址不能是网络地址，且接口 +1 的 DNS 不能落到广播地址。
    if (hostBits.length < 2 || !hostBits.includes('1') || !nextHostBits.includes('0')) {
      throw new Error(noRoomCode);
    }
  }
  if (ipv6 ? isIpv6Special(nextBits) : isIpv4Special(nextBits)) {
    throw new Error(invalidCode);
  }
  return new TunAddressEndpoint(formatBitsAddress(bits, ipv6), prefix, formatBitsAddress(nextBits, ipv6), ipv6);
}

function routesForFamily(included: string[], excluded: string[], ipv6: boolean, dnsAddress: string): VpnRoutePrefix[] {
  const routes = subtractRoutes(included, excluded);
  const dns = ipv6 ? ipv6Bits(dnsAddress) : ipv4Bits(dnsAddress);
  // 私有网段及用户排除项也可能覆盖内置 DNS，需保留该地址的主机路由。
  if (!routes.some((route: string): boolean => dns.startsWith(route))) {
    routes.push(dns);
  }
  const size = ipv6 ? 128 : 32;
  const wordSize = ipv6 ? 16 : 8;
  return routes.map((route: string): VpnRoutePrefix => {
    const bits = route.padEnd(size, '0');
    const words: string[] = [];
    for (let offset = 0; offset < size; offset += wordSize) {
      words.push(parseInt(bits.slice(offset, offset + wordSize), 2).toString(ipv6 ? 16 : 10));
    }
    return new VpnRoutePrefix(words.join(ipv6 ? ':' : '.'), route.length, ipv6);
  });
}

export function vpnRoutePrefixes(settings: VpnNetworkSettings): VpnRoutePrefix[] {
  if (settings.routeAddress.length > MAX_ROUTE_ENTRIES || settings.routeExcludeAddress.length > MAX_ROUTE_ENTRIES) {
    throw new Error('too_many_entries');
  }
  const exclude = settings.bypassPrivateRoute ?
    settings.routeExcludeAddress.concat(PRIVATE_ROUTES) : settings.routeExcludeAddress;
  const allRoutes = settings.routeAddress.length === 0;
  const v4Dns = resolveTunAddress(settings.inet4Address, false).dnsAddress;
  const ipv4 = routesForFamily(allRoutes ? [''] : parsePrefixes(settings.routeAddress, false),
    parsePrefixes(exclude, false), false, v4Dns);
  const ipv6Includes = parsePrefixes(settings.routeAddress, true);
  const ipv6Excludes = parsePrefixes(exclude, true);
  const v6Dns = settings.ipv6 ? resolveTunAddress(settings.inet6Address, true).dnsAddress : TUN_IPV6_DNS;
  const routes = settings.ipv6 ?
    ipv4.concat(routesForFamily(allRoutes ? [''] : ipv6Includes, ipv6Excludes, true, v6Dns)) : ipv4;
  if (routes.length > MAX_VPN_ROUTES) {
    throw new Error('too_many_routes');
  }
  return routes;
}
