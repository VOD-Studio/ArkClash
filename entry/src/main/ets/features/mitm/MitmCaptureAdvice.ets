import { MitmScope } from '../../client/MitmScope';

export type CaptureReason = 'filtered' | 'disconnected' | 'loading' | 'failed' | 'disabled' | 'paused' |
  'domains' | 'noEngine' | 'filterEmpty' | 'pinning' | 'waiting';

export interface CaptureFacts {
  hasRows: boolean;
  connected: boolean;
  loading: boolean;
  failed: boolean;
  enabled: boolean;
  recording: boolean;
  scope?: MitmScope;
  pinning: boolean;
}

export function hasCaptureTargets(scope: MitmScope): boolean {
  return !scope.filterEmpty && (scope.tlsTargets || (scope.httpTargets && scope.includePlaintext));
}

export function captureReason(facts: CaptureFacts): CaptureReason {
  // 历史记录在断开或暂停时仍可查看，筛选隐藏已有记录时优先给出清除入口。
  if (facts.hasRows) { return 'filtered'; }
  if (!facts.connected) { return 'disconnected'; }
  if (facts.loading) { return 'loading'; }
  if (facts.failed) { return 'failed'; }
  if (!facts.enabled) { return 'disabled'; }
  if (!facts.recording) { return 'paused'; }
  const scope = facts.scope;
  if (scope === undefined) { return 'failed'; }
  if (scope.filterEmpty) { return 'filterEmpty'; }
  if (!hasCaptureTargets(scope)) {
    return scope.tlsEnabled && scope.tlsPorts.length > 0 ? 'domains' : 'noEngine';
  }
  return scope.tlsTargets && facts.pinning ? 'pinning' : 'waiting';
}

export interface CapturePrompt {
  title: ResourceStr;
  hint: ResourceStr;
  action: ResourceStr;
  icon?: Resource;
}

export function capturePrompt(reason: CaptureReason): CapturePrompt {
  switch (reason) {
    case 'filtered':
      return { title: $r('app.string.diagnostics_no_matches'), hint: $r('app.string.diagnostics_adjust_filters'),
        action: $r('app.string.records_clear_filters') };
    case 'disconnected':
      return { title: $r('app.string.mitm_capture_connect'), hint: $r('app.string.mitm_capture_connect_hint'),
        action: $r('app.string.mitm_capture_go_connect'), icon: $r('sys.symbol.arrow_right') };
    case 'loading':
      return { title: $r('app.string.page_loading'), hint: '', action: '' };
    case 'failed':
      return { title: $r('app.string.mitm_capture_failed'), hint: $r('app.string.mitm_capture_failed_hint'),
        action: $r('app.string.action_retry') };
    case 'disabled':
      return { title: $r('app.string.mitm_capture_disabled_title'), hint: $r('app.string.mitm_capture_disabled_hint'),
        action: $r('app.string.mitm_capture_enable'), icon: $r('sys.symbol.play_fill') };
    case 'paused':
      return { title: $r('app.string.mitm_capture_paused'), hint: $r('app.string.mitm_capture_paused_hint'),
        action: $r('app.string.mitm_resume_capture'), icon: $r('sys.symbol.play_fill') };
    case 'domains':
      return { title: $r('app.string.mitm_capture_no_domains'), hint: $r('app.string.mitm_capture_domains_hint'),
        action: $r('app.string.mitm_capture_add_domain'), icon: $r('sys.symbol.plus') };
    case 'noEngine':
      return { title: $r('app.string.mitm_capture_no_targets'), hint: $r('app.string.mitm_capture_no_targets_hint'),
        action: $r('app.string.mitm_scope_view'), icon: $r('sys.symbol.scope') };
    case 'filterEmpty':
      return { title: $r('app.string.mitm_scope_filter_empty'), hint: $r('app.string.mitm_scope_filter_hint'),
        action: $r('app.string.mitm_cfg_capture_title'), icon: $r('sys.symbol.scope') };
    case 'pinning':
      return { title: $r('app.string.mitm_capture_rejected'), hint: $r('app.string.mitm_capture_rejected_hint'),
        action: $r('app.string.mitm_capture_details'), icon: $r('sys.symbol.info_circle') };
    default:
      return { title: $r('app.string.mitm_capture_empty_title'), hint: $r('app.string.mitm_capture_empty_hint'),
        action: $r('app.string.mitm_scope_view'), icon: $r('sys.symbol.scope') };
  }
}
