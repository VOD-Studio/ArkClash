import { RoutedProbeFailure } from '../../client/ProbeProtocol';

export function probeFailureLabel(reason: RoutedProbeFailure | '', compact: boolean = false): ResourceStr {
  switch (reason) {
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
