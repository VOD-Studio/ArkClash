import { canonicalExitAddress, exitIdentity, ExitIdentity, ExitSourceResponse } from './ExitSources';

export type ExitIpType = 'residential' | 'mobile' | 'business' | 'hosting';
export type ExitIpQualityLevel = 'good' | 'normal' | 'risky';

export interface ExitIpQuality extends ExitIdentity {
  type: ExitIpType;
  level: ExitIpQualityLevel;
  source: string;
  checkedAt: number;
  isProxy: boolean;
  isVpn: boolean;
  isTor: boolean;
  isAbuser: boolean;
}

interface QualityPrivacy {
  is_hosting?: boolean;
  is_proxy?: boolean;
  is_vpn?: boolean;
  is_tor?: boolean;
  is_abuser?: boolean;
}

interface QualityRisk {
  is_mobile?: boolean;
  is_vpn?: boolean;
  is_tor?: boolean;
  is_proxy?: boolean;
  is_datacenter?: boolean;
  is_abuser?: boolean;
}

interface QualityResponse extends ExitSourceResponse {
  type?: string;
  privacy?: QualityPrivacy;
  risk?: QualityRisk;
  is_datacenter?: boolean;
  is_mobile?: boolean;
  is_proxy?: boolean;
  is_vpn?: boolean;
  is_tor?: boolean;
  is_abuser?: boolean;
}

export const EXIT_IP_QUALITY_SOURCES: string[] = ['ipquery.io', 'iplocate.io', 'ident.me', 'ipapi.is'];

export function exitIpQualityUrl(source: string, address: string): string {
  switch (source) {
    case 'ipquery.io': return `https://api.ipquery.io/${encodeURIComponent(address)}`;
    // 按第一步查到的地址族选择 4/6.ident.me，避免双栈网络下返回不同 IP 被校验丢弃。
    case 'ident.me': return address.includes(':') ? 'https://6.ident.me/json' : 'https://4.ident.me/json';
    case 'ipapi.is': return `https://api.ipapi.is/?q=${encodeURIComponent(address)}`;
    default: return `https://iplocate.io/api/lookup/${encodeURIComponent(address)}`;
  }
}

function declaredType(value: string | undefined): ExitIpType | undefined {
  if (typeof value !== 'string') { return undefined; }
  switch (value.toLowerCase()) {
    case 'isp':
    case 'residential': return 'residential';
    case 'mobile':
    case 'cellular': return 'mobile';
    case 'business':
    case 'education':
    case 'government':
    case 'banking': return 'business';
    case 'hosting': return 'hosting';
    default: return undefined;
  }
}

export function parseExitIpQuality(text: string, address: string, source: string): ExitIpQuality | undefined {
  let body: QualityResponse;
  try {
    body = JSON.parse(text) as QualityResponse;
  } catch (e) {
    return undefined;
  }
  const expected = canonicalExitAddress(address);
  if (expected === '' || body?.success === false || typeof body?.ip !== 'string' ||
    canonicalExitAddress(body.ip) !== expected) {
    return undefined;
  }
  const privacy = body.privacy;
  const risk = body.risk;
  const network = typeof body.asn === 'object' ? body.asn : undefined;
  const declared = declaredType(body.type) ?? declaredType(body.company?.type) ?? declaredType(network?.type);
  const isHosting = body.is_datacenter === true || privacy?.is_hosting === true || risk?.is_datacenter === true ||
    declared === 'hosting';
  const isMobile = body.is_mobile === true || risk?.is_mobile === true;
  const hasRiskFlags = typeof risk?.is_datacenter === 'boolean' || typeof risk?.is_mobile === 'boolean';
  const type: ExitIpType | undefined = isHosting ? 'hosting' : isMobile ? 'mobile' :
    declared ?? (hasRiskFlags ? 'residential' : undefined);
  if (type === undefined) {
    return undefined;
  }
  const isTor = body.is_tor === true || privacy?.is_tor === true || risk?.is_tor === true;
  const isAbuser = body.is_abuser === true || privacy?.is_abuser === true || risk?.is_abuser === true;
  const identity = exitIdentity(body, address, source);
  return {
    ip: address, country: identity.country, countryCode: identity.countryCode, org: identity.org, asn: identity.asn,
    type: type, level: isTor || isAbuser ? 'risky' : type === 'hosting' ? 'normal' : 'good',
    source: source, checkedAt: Date.now(),
    isProxy: body.is_proxy === true || privacy?.is_proxy === true || risk?.is_proxy === true,
    isVpn: body.is_vpn === true || privacy?.is_vpn === true || risk?.is_vpn === true,
    isTor: isTor, isAbuser: isAbuser
  };
}
