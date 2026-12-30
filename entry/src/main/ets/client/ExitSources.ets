const CLOUDFLARE = 'https://www.cloudflare.com/cdn-cgi/trace';
const IPINFO = 'https://ipinfo.io/json';
export const EXIT_SOURCES: string[] = [
  CLOUDFLARE,
  'https://api.ip.sb/geoip',
  IPINFO,
  'https://ipwho.is/',
  'https://get.geojs.io/v1/ip/geo.json',
  'https://api.country.is',
  'https://api.ipquery.io/?format=json',
  'https://ident.me/json'
];

export interface ExitIdentity {
  ip: string;
  country: string;
  countryCode: string;
  org: string;
  asn: string;
}

interface ExitNetwork {
  type?: string;
  name?: string;
  org?: string;
  isp?: string;
  asn?: number | string;
}

interface ExitLocation {
  country?: string;
  country_code?: string;
}

export interface ExitSourceResponse extends ExitLocation {
  success?: boolean;
  ip?: string;
  cc?: string;
  loc?: string;
  location?: ExitLocation;
  connection?: ExitNetwork;
  isp?: ExitNetwork | string;
  organization?: string;
  asn_organization?: string;
  aso?: string;
  org?: string;
  company?: ExitNetwork;
  asn?: number | string | ExitNetwork;
}

const OCTET = new RegExp('^(0|[1-9][0-9]{0,2})$');
const HEX_GROUP = new RegExp('^[0-9a-fA-F]{1,4}$');
const COUNTRY_CODE = new RegExp('^[A-Za-z]{2}$');
const AS_NUMBER = new RegExp('^(?:AS)?([0-9]{1,10})$', 'i');
const IPINFO_ORG = new RegExp('^(AS[0-9]+)\\s+(\\S.*)$', 'i');
const TRACE_LINE = new RegExp('\\r\\n|\\r|\\n');

function exitIPv4(first: number, second: number): boolean {
  return first > 0 && first < 224 && first !== 10 && first !== 127 &&
    !(first === 100 && second >= 64 && second <= 127) && !(first === 169 && second === 254) &&
    !(first === 172 && second >= 16 && second <= 31) && !(first === 192 && second === 168) &&
    !(first === 198 && (second === 18 || second === 19));
}

export function canonicalExitAddress(address: string): string {
  if (address.length > 45) { return ''; }
  const colon = address.lastIndexOf(':');
  let literal = address;
  if (address.includes('.')) {
    const bytes = address.slice(colon + 1).split('.');
    if (bytes.length !== 4 || !bytes.every((part: string): boolean => OCTET.test(part) && Number(part) <= 255)) {
      return '';
    }
    if (colon < 0) { return exitIPv4(Number(bytes[0]), Number(bytes[1])) ? address : ''; }
    const high = Number(bytes[0]) * 256 + Number(bytes[1]);
    const low = Number(bytes[2]) * 256 + Number(bytes[3]);
    literal = address.slice(0, colon + 1) + high.toString(16) + ':' + low.toString(16);
  }
  const halves = literal.split('::');
  if (halves.length > 2) { return ''; }
  const groups = halves[0] === '' ? [] : halves[0].split(':');
  if (halves.length === 2) {
    const tail = halves[1] === '' ? [] : halves[1].split(':');
    if (groups.length + tail.length >= 8) { return ''; }
    while (groups.length + tail.length < 8) { groups.push('0'); }
    for (const part of tail) { groups.push(part); }
  }
  if (groups.length !== 8 || !groups.every((part: string): boolean => HEX_GROUP.test(part))) { return ''; }
  // 全球单播地址为 2000::/3；IPv4 映射地址的末两组也可能用十六进制表示。
  const first = parseInt(groups[0], 16);
  if (first < 0x2000 || first >= 0x4000) {
    for (let i = 0; i < 5; i++) {
      if (parseInt(groups[i], 16) !== 0) { return ''; }
    }
    const high = parseInt(groups[6], 16);
    if (parseInt(groups[5], 16) !== 0xffff || !exitIPv4(high >> 8, high & 255)) { return ''; }
  }
  return groups.map((part: string): string => parseInt(part, 16).toString(16)).join(':');
}

function field(text?: string): string {
  return typeof text === 'string' ? text.trim() : '';
}

export function exitCountryCode(text?: string): string {
  const code = field(text);
  return COUNTRY_CODE.test(code) ? code.toUpperCase() : '';
}

function asNumber(raw?: number | string): string {
  const match = typeof raw === 'string' ? AS_NUMBER.exec(raw.trim()) : null;
  const number = typeof raw === 'number' ? raw : Number(match?.[1]);
  return Number.isInteger(number) && number > 0 && number <= 0xffffffff ? `AS${number}` : '';
}

function parseTrace(text: string): ExitIdentity | undefined {
  if (text.includes('<')) { return undefined; }
  let ip = '';
  let code = '';
  for (const line of text.split(TRACE_LINE)) {
    if (line.startsWith('ip=')) {
      if (ip !== '') { return undefined; }
      ip = line.slice(3);
    } else if (line.startsWith('loc=')) {
      code = exitCountryCode(line.slice(4));
    }
  }
  if (code === '' || canonicalExitAddress(ip) === '') { return undefined; }
  return { ip: ip, country: '', countryCode: code, org: '', asn: '' };
}

export function parseExitSource(source: string, text: string): ExitIdentity | undefined {
  if (source === CLOUDFLARE) { return parseTrace(text); }
  if (!EXIT_SOURCES.includes(source)) { return undefined; }
  let body: ExitSourceResponse;
  try { body = JSON.parse(text) as ExitSourceResponse; }
  catch (_e) { return undefined; }
  if (body?.success === false || typeof body?.ip !== 'string' || canonicalExitAddress(body.ip) === '') {
    return undefined;
  }
  return exitIdentity(body, body.ip, source);
}

export function exitIdentity(body: ExitSourceResponse, ip: string, source: string): ExitIdentity {
  const country = field(body.country) || field(body.location?.country);
  const code = exitCountryCode(country);
  const network = typeof body.asn === 'object' ? body.asn : undefined;
  const asn = typeof body.asn === 'object' ? network?.asn : body.asn;
  const isp = typeof body.isp === 'string' ? undefined : body.isp;
  const org = field(body.org);
  const parts = source === IPINFO ? IPINFO_ORG.exec(org) : null;
  return {
    ip: ip,
    country: code === '' ? country : '',
    countryCode: exitCountryCode(body.country_code) || exitCountryCode(body.location?.country_code) ||
      exitCountryCode(body.cc) || code || exitCountryCode(body.loc),
    org: field(body.connection?.org) || field(body.connection?.isp) || field(isp?.org) || field(isp?.isp) ||
      field(body.asn_organization) || field(body.organization) || field(body.aso) || field(parts?.[2]) || org ||
      field(network?.org) || field(network?.name) || field(body.company?.name) ||
      (typeof body.isp === 'string' ? body.isp.trim() : ''),
    asn: asNumber(body.connection?.asn) || asNumber(isp?.asn) || asNumber(asn) || asNumber(parts?.[1])
  };
}
