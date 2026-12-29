import { ExitIpProbe } from '../../client/ExitIp';
import { ExitLookupFailure } from '../../client/ExitLookup';
import { proxyProbeInterrupted, RoutedProbeFailure } from '../../client/ProbeProtocol';

export function probeFailureLabel(reason: RoutedProbeFailure | '', compact: boolean = false): ResourceStr {
  switch (reason) {
    case 'proxyEof': return compact ? $r('app.string.dash_svc_proxy_eof') : $r('app.string.dash_probe_proxy_eof');
    case 'proxyClosed': return compact ? $r('app.string.dash_svc_proxy_closed') : $r('app.string.dash_probe_proxy_closed');
    case 'cooldown': return compact ? $r('app.string.dash_svc_cooldown') : $r('app.string.dash_probe_cooldown');
    case 'tlsClosed': return compact ? $r('app.string.dash_svc_tls_closed') : $r('app.string.dash_probe_tls_closed');
    case 'tls': return compact ? $r('app.string.dash_svc_tls') : $r('app.string.dash_probe_tls');
    case 'dial': return compact ? $r('app.string.dash_svc_dial') : $r('app.string.dash_connect_failed');
    case 'http': return $r('app.string.dash_probe_http');
    case 'transport': return $r('app.string.dash_probe_network');
    case 'controller': return $r('app.string.dash_probe_controller');
    case 'invalidResponse': return $r('app.string.dash_probe_invalid');
    case 'timeout': return compact ? $r('app.string.dash_service_timeout') : $r('app.string.dash_probe_timeout');
    case 'capacity': return compact ? $r('app.string.dash_svc_busy') : $r('app.string.dash_probe_busy');
    case 'routeChanged': return compact ? $r('app.string.dash_svc_changed') : $r('app.string.dash_probe_changed');
    default: return $r('app.string.dash_probe_failed');
  }
}

export function exitSourceError(failure: ExitLookupFailure): ResourceStr {
  if (failure.httpCode === 429) { return $r('app.string.dash_exit_throttled'); }
  if (failure.reason === 'http' && failure.httpCode > 0) {
    return $r('app.string.dash_service_unreachable', failure.httpCode);
  }
  return probeFailureLabel(failure.reason);
}

export function exitFailureLabel(probe: ExitIpProbe): ResourceStr {
  const failures = probe.lookupFailures;
  if (failures.length === 0 || proxyProbeInterrupted(probe.failure)) { return probeFailureLabel(probe.failure); }
  const first = failures[0];
  return failures.every((item: ExitLookupFailure): boolean =>
    item.reason === first.reason && item.httpCode === first.httpCode) ?
    exitSourceError(first) : $r('app.string.dash_exit_sources_failed');
}

export function exitQualityFailureLabel(probe: ExitIpProbe, compact: boolean = false): ResourceStr {
  if (probe.qualityFailure !== '') { return probeFailureLabel(probe.qualityFailure, compact); }
  return compact ? $r('app.string.dash_exit_failed') : $r('app.string.dash_ip_quality_failed');
}

export function exitIpv6Label(probe: ExitIpProbe): ResourceStr {
  if (probe.ipv6Failure !== '') { return probeFailureLabel(probe.ipv6Failure, true); }
  switch (probe.ipv6) {
    case 'available': return $r('app.string.dash_ipv6_available');
    case 'unreachable': return $r('app.string.dash_ipv6_unreachable');
    case 'unknown': return $r('app.string.dash_ipv6_unknown');
    default: return '—';
  }
}
