export type ProbeMethod = 'GET' | 'HEAD' | 'POST';
export type ProbeBodyMode = 'none' | 'small' | 'html' | 'scan' | 'json';

// scope 只在配置、内核、模式或物理网络切换时变化；自动组切换只推进 revision。
export interface ProbeStamp {
  scope: string;
  bootId: string;
  revision: number;
}

export interface ProbeRequestOptions {
  url: string;
  method: ProbeMethod;
  bodyMode: ProbeBodyMode;
  headers?: Record<string, string>;
  body?: string;
  noRedirect?: boolean;
  scanPattern?: string;
}

export interface ProbeResponse {
  status: number;
  body: string;
  url: string;
  location: string;
  delay: number;
}

export type RoutedProbeFailure = 'cancelled' | 'capacity' | 'routeChanged' | 'timeout' | 'transport' | 'controller' |
  'dial' | 'proxyEof' | 'proxyClosed' | 'cooldown' | 'tls' | 'tlsClosed' | 'http' | 'invalidResponse';

export function proxyProbeInterrupted(reason: RoutedProbeFailure | ''): boolean {
  return reason === 'proxyEof' || reason === 'proxyClosed' || reason === 'cooldown';
}

export type ExitIpv6Status = 'available' | 'unreachable' | 'unknown';

export class RoutedProbeError extends Error {
  reason: RoutedProbeFailure;
  controlStatus: number;

  constructor(reason: RoutedProbeFailure, controlStatus: number = 0) {
    super('probe request failed');
    this.reason = reason;
    this.controlStatus = controlStatus;
  }
}
