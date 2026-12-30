// 运行事件详情里字段名与常见取值的本地化，未登记的键或取值原样显示。词表来自各写入方的固定事件字段，两边一起改。
import { EventValue } from '../../shared/EventLog';

export function eventFieldTitle(key: string): ResourceStr {
  switch (key) {
    case 'stage': return $r('app.string.event_field_stage');
    case 'state': return $r('app.string.event_field_state');
    case 'reason': return $r('app.string.event_field_reason');
    case 'via': return $r('app.string.event_field_via');
    case 'host': return $r('app.string.event_field_host');
    case 'offline': return $r('app.string.event_field_offline');
    case 'error': return $r('app.string.event_field_error');
    case 'from': return $r('app.string.event_field_from');
    case 'to': return $r('app.string.event_field_to');
    case 'code': return $r('app.string.event_field_code');
    case 'boot': return $r('app.string.event_field_boot');
    case 'profile': return $r('app.string.event_field_profile');
    case 'manual': return $r('app.string.event_field_manual');
    case 'binding': return $r('app.string.event_field_binding');
    case 'others': return $r('app.string.event_field_others');
    case 'instance': return $r('app.string.event_field_instance');
    case 'receipt': return $r('app.string.event_field_receipt');
    case 'level': return $r('app.string.event_field_level');
    case 'startupPending': return $r('app.string.event_field_startupPending');
    case 'step': return $r('app.string.event_field_step');
    case 'foreground': return $r('app.string.event_field_foreground');
    case 'wantConnected': return $r('app.string.event_field_wantConnected');
    case 'op': return $r('app.string.event_field_op');
    case 'extensionStarted': return $r('app.string.event_field_extensionStarted');
    case 'lastExit': return $r('app.string.event_field_lastExit');
    case 'phase': return $r('app.string.event_field_phase');
    case 'launch': return $r('app.string.event_field_launch');
    case 'status': return $r('app.string.event_field_status');
    case 'version': return $r('app.string.event_field_version');
    case 'release': return $r('app.string.event_field_release');
    case 'build': return $r('app.string.event_field_build');
    case 'frame': return $r('app.string.event_field_frame');
    case 'file': return $r('app.string.event_field_file');
    case 'process': return $r('app.string.event_field_process');
    case 'type': return $r('app.string.event_field_type');
    case 'mode': return $r('app.string.event_field_mode');
    case 'signal': return $r('app.string.event_field_signal');
    case 'address': return $r('app.string.event_field_address');
    case 'thread': return $r('app.string.event_field_thread');
    case 'uptime': return $r('app.string.event_field_uptime');
    case 'rss': return $r('app.string.event_field_rss');
    default: return key;
  }
}

function eventHostValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'running': return $r('app.string.event_value_host_running');
    case 'stopped': return $r('app.string.event_value_host_stopped');
    case 'unknown': return $r('app.string.event_value_host_unknown');
    default: return undefined;
  }
}

function eventViaValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'core': return $r('app.string.event_value_via_core');
    case 'direct': return $r('app.string.event_value_via_direct');
    case 'none': return $r('app.string.event_value_via_none');
    case 'core_start': return $r('app.string.event_value_via_core_start');
    default: return undefined;
  }
}

function eventOpValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'add': return $r('app.string.event_value_op_add');
    case 'update': return $r('app.string.event_value_op_update');
    default: return undefined;
  }
}

function eventReasonValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'stop': return $r('app.string.event_value_reason_stop');
    case 'timeout': return $r('app.string.event_value_reason_timeout');
    case 'canceled': return $r('app.string.event_value_reason_canceled');
    case 'recover': return $r('app.string.event_value_reason_recover');
    case 'cleanup_timeout': return $r('app.string.event_value_reason_cleanup_timeout');
    case 'cleanup_failed': return $r('app.string.event_value_reason_cleanup_failed');
    case 'startup_cleanup_failed': return $r('app.string.event_value_reason_startup_cleanup_failed');
    default: return undefined;
  }
}

function eventStageValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'created': return $r('app.string.event_value_stage_created');
    case 'profile_check': return $r('app.string.event_value_stage_profile_check');
    case 'geo_install': return $r('app.string.event_value_stage_geo_install');
    case 'protect_net': return $r('app.string.event_value_stage_protect_net');
    case 'core_start': return $r('app.string.event_value_stage_core_start');
    case 'core_status': return $r('app.string.event_value_stage_core_status');
    case 'ready': return $r('app.string.event_value_stage_ready');
    case 'lock': return $r('app.string.event_value_stage_lock');
    case 'load_settings': return $r('app.string.event_value_stage_load_settings');
    case 'parse_config': return $r('app.string.event_value_stage_parse_config');
    case 'controller': return $r('app.string.event_value_stage_controller');
    case 'apply_config': return $r('app.string.event_value_stage_apply_config');
    case 'geo_manager': return $r('app.string.event_value_stage_geo_manager');
    case 'providers': return $r('app.string.event_value_stage_providers');
    case 'usage': return $r('app.string.event_value_stage_usage');
    case 'diagnostics': return $r('app.string.event_value_stage_diagnostics');
    case 'mitm_assets': return $r('app.string.event_value_stage_mitm_assets');
    case 'mitm_runtime': return $r('app.string.event_value_stage_mitm_runtime');
    case 'publish': return $r('app.string.event_value_stage_publish');
    case 'host_not_started': return $r('app.string.event_value_stage_host_not_started');
    default: return undefined;
  }
}

function eventStateValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'begin': return $r('app.string.event_value_state_begin');
    case 'done': return $r('app.string.event_value_step_done');
    case 'failed': return $r('app.string.event_value_state_failed');
    default: return undefined;
  }
}

function eventStepValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'memory_listener': return $r('app.string.event_value_step_memory_listener');
    case 'await_startup': return $r('app.string.event_value_step_await_startup');
    case 'await_operation': return $r('app.string.event_value_step_await_operation');
    case 'forwarding': return $r('app.string.event_value_step_forwarding');
    case 'core_stop': return $r('app.string.event_value_step_core_stop');
    case 'verify': return $r('app.string.event_value_step_verify');
    case 'receipt': return $r('app.string.event_value_step_receipt');
    case 'done': return $r('app.string.event_value_step_done');
    default: return undefined;
  }
}

function eventLastExitValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'normal': return $r('app.string.event_value_lastexit_normal');
    case 'cpp_crash': return $r('app.string.event_value_lastexit_cpp_crash');
    case 'js_error': return $r('app.string.event_value_lastexit_js_error');
    case 'app_freeze': return $r('app.string.event_value_lastexit_app_freeze');
    case 'performance_control': return $r('app.string.event_value_lastexit_performance_control');
    case 'resource_control': return $r('app.string.event_value_lastexit_resource_control');
    case 'upgrade': return $r('app.string.event_value_lastexit_upgrade');
    case 'user_request': return $r('app.string.event_value_lastexit_user_request');
    case 'signal': return $r('app.string.event_value_lastexit_signal');
    case 'unknown': return $r('app.string.event_value_lastexit_unknown');
    default: return undefined;
  }
}

function eventPhaseValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'vpn_state_failed': return $r('app.string.event_value_phase_vpn_state_failed');
    case 'vpn_create_failed': return $r('app.string.event_value_phase_vpn_create_failed');
    case 'vpn_attach_failed': return $r('app.string.event_value_phase_vpn_attach_failed');
    case 'vpn_destroy_failed': return $r('app.string.event_value_phase_vpn_destroy_failed');
    default: return undefined;
  }
}

function eventProcessValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'ui': return $r('app.string.event_value_process_ui');
    case 'vpn': return $r('app.string.event_value_process_vpn');
    case 'other': return $r('app.string.event_value_process_other');
    default: return undefined;
  }
}

function eventModeValue(value: string): ResourceStr | undefined {
  switch (value) {
    case 'panic': return $r('app.string.event_value_mode_panic');
    case 'abort': return $r('app.string.event_value_mode_abort');
    default: return undefined;
  }
}

export function eventValueLabel(key: string, value: EventValue): ResourceStr {
  if (typeof value === 'boolean') {
    return value ? $r('app.string.logs_value_yes') : $r('app.string.logs_value_no');
  }
  const text = typeof value === 'string' ? value : `${value}`;
  let label: ResourceStr | undefined = undefined;
  switch (key) {
    case 'host':
    case 'from':
    case 'to':
      label = eventHostValue(text);
      break;
    case 'via':
      label = eventViaValue(text);
      break;
    case 'op':
      label = eventOpValue(text);
      break;
    case 'reason':
      label = eventReasonValue(text);
      break;
    case 'stage':
      label = eventStageValue(text);
      break;
    case 'state':
      label = eventStateValue(text);
      break;
    case 'step':
      label = eventStepValue(text);
      break;
    case 'lastExit':
      label = eventLastExitValue(text);
      break;
    case 'phase':
      label = eventPhaseValue(text);
      break;
    case 'process':
      label = eventProcessValue(text);
      break;
    case 'mode':
      label = eventModeValue(text);
      break;
    default:
      break;
  }
  return label ?? text;
}
