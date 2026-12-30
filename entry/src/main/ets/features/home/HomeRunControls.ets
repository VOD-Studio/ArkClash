export function homeForwardInterrupted(forward: string, hostState: string): boolean {
  return hostState === 'running' && forward === 'interrupted';
}

export function homeHasPendingCleanup(forward: string, listenersOpen: boolean, tunAttached: boolean,
  vpnCreated: boolean, hostState: string): boolean {
  return (hostState === 'running' && forward === 'failed') ||
    (forward !== 'running' && forward !== 'preparing' && forward !== 'interrupted' &&
      (listenersOpen || tunAttached || vpnCreated));
}

export function homeRuntimeAppearsStarted(intent: string, forward: string, listenersOpen: boolean,
  tunAttached: boolean, vpnCreated: boolean, hostState: string): boolean {
  return (intent === 'started' && forward !== 'stopped') ||
    homeHasPendingCleanup(forward, listenersOpen, tunAttached, vpnCreated, hostState);
}

export function homeShouldStopRuntime(intent: string, forward: string, listenersOpen: boolean,
  tunAttached: boolean, vpnCreated: boolean, hostState: string): boolean {
  return hostState === 'unknown' ||
    homeRuntimeAppearsStarted(intent, forward, listenersOpen, tunAttached, vpnCreated, hostState);
}

export function homeRunActionLabel(intent: string, forward: string, listenersOpen: boolean,
  tunAttached: boolean, vpnCreated: boolean, hostState: string): Resource {
  if (hostState === 'unknown') {
    return $r('app.string.dash_runtime_stop_confirm');
  }
  if (homeHasPendingCleanup(forward, listenersOpen, tunAttached, vpnCreated, hostState)) {
    return $r('app.string.dash_stop_retry');
  }
  return homeRuntimeAppearsStarted(intent, forward, listenersOpen, tunAttached, vpnCreated, hostState) ?
    $r('app.string.action_disconnect') : $r('app.string.action_connect');
}

export function homeRunFailureMessage(message: string | undefined, cleanupPending: boolean, fallback: Resource,
  interrupted: boolean = false): Resource {
  if (cleanupPending || message === 'vpn_detach_failed' || message === 'vpn_destroy_failed' ||
    message?.includes(';vpn_') === true) {
    return $r('app.string.dash_cleanup_required');
  }
  const raw = message ?? '';
  const colon = raw.indexOf(':');
  const code = colon > 0 ? raw.slice(0, colon) : raw;
  switch (code) {
    case 'vpn_no_profile': return $r('app.string.dash_vpn_no_profile');
    case 'vpn_authorization_denied': return $r('app.string.dash_vpn_authorization_denied');
    case 'vpn_already_exists': return $r('app.string.dash_vpn_already_exists');
    case 'vpn_create_failed': return $r('app.string.dash_vpn_create_failed');
    case 'vpn_attach_failed': return $r('app.string.dash_vpn_attach_failed');
    case 'invalid_yaml': {
      const detail = colon > 0 ? raw.slice(colon + 1) : '';
      const pos = new RegExp('^([1-9][0-9]*):([1-9][0-9]*)$').exec(detail);
      if (pos !== null) {
        return $r('app.string.err_invalid_yaml_position', pos[1], pos[2]);
      }
      return $r('app.string.err_invalid_yaml');
    }
    case 'selected profile is missing': return $r('app.string.err_not_found');
    case 'script_config':
    case 'script_input': return $r('app.string.script_err_config');
    case 'script_syntax': return $r('app.string.script_err_syntax');
    case 'script_execution':
    case 'script_rejection': return $r('app.string.script_err_execution');
    case 'script_entry': return $r('app.string.script_err_entry');
    case 'script_pending': return $r('app.string.script_err_pending');
    case 'script_return': return $r('app.string.script_err_return');
    case 'script_timeout': return $r('app.string.script_err_timeout');
    case 'script_memory': return $r('app.string.script_err_memory');
    case 'script_stack': return $r('app.string.script_err_stack');
    case 'script_missing': return $r('app.string.script_err_missing');
    case 'added_rules_match_target': return $r('app.string.standard_match_target_missing');
    case 'dns_override_proxy_servers_required': return $r('app.string.dns_override_proxy_servers_required');
    case 'mitm_module_not_found': return $r('app.string.mitm_err_module_not_found');
    case 'mitm_module_http_failed': return $r('app.string.mitm_err_module_http');
    case 'mitm_module_network_failed': return $r('app.string.mitm_err_module_network');
    case 'mitm_module_compile_failed': return $r('app.string.mitm_err_module_compile');
    case 'mitm_module_load_failed': return $r('app.string.mitm_err_module_load');
    case 'mitm_ca_load_failed': return $r('app.string.mitm_err_ca_failed');
    default: return interrupted ? $r('app.string.dash_vpn_interrupted') : fallback;
  }
}
