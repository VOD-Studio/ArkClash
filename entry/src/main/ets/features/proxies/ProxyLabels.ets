import { nameMonogram } from '../../components/NameMonogram';
import { nodeRegionCode } from '../../components/NodeRegion';
import { formatProxySpeed } from './ProxyLogic';
import { ProxyNodeView } from './ProxyView';

export type ProxyDelayTone = 'good' | 'warn' | 'bad' | 'none';

// 延迟分档按代理页设计稿：150ms 以内绿，300ms 以内黄，其余和超时、失败一样标红。
export function proxyDelayTone(delay: number): ProxyDelayTone {
  if (delay === 0) {
    return 'none';
  }
  if (delay < 0 || delay >= 300) {
    return 'bad';
  }
  return delay < 150 ? 'good' : 'warn';
}

export function proxyDelayInk(delay: number): ResourceColor {
  switch (proxyDelayTone(delay)) {
    case 'good': return $r('app.color.success_foreground');
    case 'warn': return $r('app.color.warning');
    case 'bad': return $r('app.color.status_error');
    default: return $r('sys.color.font_tertiary');
  }
}

export function proxyDelayFill(delay: number, neutral: ResourceColor): ResourceColor {
  switch (proxyDelayTone(delay)) {
    case 'good': return $r('app.color.success_soft');
    case 'warn': return $r('app.color.warning_soft');
    case 'bad': return $r('app.color.error_soft');
    default: return neutral;
  }
}

export function proxyDelayText(delay: number): ResourceStr {
  if (delay === -1) {
    return $r('app.string.proxy_test_timeout');
  }
  if (delay === -2) {
    return $r('app.string.proxy_test_failed');
  }
  return delay > 0 ? $r('app.string.proxy_delay_short', delay) : $r('app.string.delay_untested');
}

export function proxySpeedText(bps: number): ResourceStr {
  if (bps === -1) {
    return $r('app.string.proxy_test_timeout');
  }
  if (bps === -2) {
    return $r('app.string.proxy_test_failed');
  }
  return bps > 0 ? formatProxySpeed(bps) : '';
}

export function proxySpeedInk(bps: number): ResourceColor {
  if (bps < 0) {
    return $r('app.color.status_error');
  }
  if (bps >= 5 * 1024 * 1024) {
    return $r('app.color.success_foreground');
  }
  if (bps >= 1024 * 1024) {
    return $r('app.color.warning');
  }
  return $r('sys.color.font_secondary');
}

export function proxyTypeLabel(type: string): ResourceStr {
  switch (type) {
    case 'Selector': return $r('app.string.proxy_type_selector');
    case 'URLTest': return $r('app.string.proxy_type_urltest');
    case 'Fallback': return $r('app.string.proxy_type_fallback');
    case 'LoadBalance': return $r('app.string.proxy_type_loadbalance');
    default: return type;
  }
}

/** 节点徽章里的内容：代理组用层叠图标，直连用箭头，其余用地区码或首字。 */
export function proxyBadgeGlyph(nested: boolean, type: string): string {
  if (nested) {
    return 'layers';
  }
  return type === 'Direct' ? 'arrowForward' : '';
}

export function proxyBadgeCode(name: string): string {
  const region = nodeRegionCode(name);
  return region !== '' ? region : nameMonogram(name);
}

export function proxyNodeProtocol(node: ProxyNodeView): ResourceStr {
  if (node.type === '') {
    return $r('app.string.proxy_type_unknown');
  }
  if (node.type === 'Direct') {
    return $r('app.string.proxy_direct_node');
  }
  return node.nested ? proxyTypeLabel(node.type) : node.type;
}

export function proxyNodeRestriction(node: ProxyNodeView): ResourceStr {
  if (!node.addressable) {
    return $r('app.string.proxy_node_not_addressable');
  }
  if (node.leafRetired) {
    return $r('app.string.proxy_actual_retired');
  }
  return node.unresolved ? $r('app.string.proxy_leaf_unresolved') : '';
}
