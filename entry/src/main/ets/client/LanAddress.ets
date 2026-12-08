import { connection } from '@kit.NetworkKit';
import { wifiManager } from '@kit.ConnectivityKit';

const FAMILY_IPV4 = 1;
const FAMILY_IPV6 = 2;
// 全球单播地址落在 2000::/3，链路本地和唯一本地地址不算可用。
const GLOBAL_IPV6 = /^[23]/;
// 拿不到热点名称时系统返回的占位值。
const UNKNOWN_SSID = 'unknown ssid';

export type LanBearer = 'wifi' | 'ethernet' | 'cellular' | '';

export interface LanNetwork {
  address: string;
  bearer: LanBearer;
  ssid: string; // 只有 Wi-Fi 且系统给出名称时非空
  ipv6: boolean;
}

function lanBearer(bearers: connection.NetBearType[]): LanBearer {
  if (bearers.includes(connection.NetBearType.BEARER_WIFI)) {
    return 'wifi';
  }
  if (bearers.includes(connection.NetBearType.BEARER_ETHERNET)) {
    return 'ethernet';
  }
  return bearers.includes(connection.NetBearType.BEARER_CELLULAR) ? 'cellular' : '';
}

async function wifiName(): Promise<string> {
  try {
    const ssid = (await wifiManager.getLinkedInfo()).ssid;
    return ssid.includes(UNKNOWN_SSID) ? '' : ssid;
  } catch (_e) {
    // 没有 Wi-Fi 能力的设备或系统拒绝读取时只显示网络类型。
    return '';
  }
}

/** 本机在局域网里的地址：优先 Wi-Fi 和以太网，没有时退到移动网络。VPN 网络不算。 */
export async function lanNetwork(): Promise<LanNetwork> {
  let cellular: LanNetwork = { address: '', bearer: '', ssid: '', ipv6: false };
  const networks = await connection.getAllNets();
  for (const network of networks) {
    const bearers = (await connection.getNetCapabilities(network)).bearerTypes;
    const bearer = lanBearer(bearers);
    if (bearer === '' || bearers.includes(connection.NetBearType.BEARER_VPN)) {
      continue;
    }
    const addresses = (await connection.getConnectionProperties(network)).linkAddresses;
    const ipv4 = addresses.find((link: connection.LinkAddress): boolean => link.address.family === FAMILY_IPV4);
    if (ipv4 === undefined) {
      continue;
    }
    const found: LanNetwork = {
      address: ipv4.address.address,
      bearer: bearer,
      ssid: '',
      ipv6: addresses.some((link: connection.LinkAddress): boolean =>
        link.address.family === FAMILY_IPV6 && GLOBAL_IPV6.test(link.address.address))
    };
    if (bearer !== 'cellular') {
      if (bearer === 'wifi') {
        found.ssid = await wifiName();
      }
      return found;
    }
    if (cellular.address === '') {
      cellular = found;
    }
  }
  return cellular;
}
