// 后台保活（ADR-0038、ADR-0046）。用户开启后，连接期间由界面进程申请长时任务：
// 界面在后台不被挂起，回收优先级降到 200，绑定的 VPN 进程随之降到 300；
// 宿主被回收时界面能在后台立即恢复连接。支持 taskKeeping 的设备（如 PC/2in1）优先使用计算任务，
// 其余设备使用 dataTransfer 并以实况窗展示隧道流量（可选断开按钮）。
import { AbilityConstant, common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { statistics } from '@kit.NetworkKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { APP_ACTION_DISCONNECT, APP_ACTION_PARAM } from '../shared/Runtime';

const DOMAIN = 0x0A11;
const TAG = 'BackgroundKeep';
const PREF_KEEP = 'backgroundKeep';
const PREF_KEEP_DISCONNECT_BUTTON = 'backgroundKeepDisconnectButton';
const TUN_NAME = 'vpn-tun';
// 数据传输长时任务必须在 10 分钟内更新实况窗进度，否则系统取消任务。
const PROGRESS_INTERVAL_MS = 5 * 60 * 1000;
// 进度条按隧道累计流量循环，每 64 MiB 一圈。
const PROGRESS_WINDOW_BYTES = 64 * 1024 * 1024;
// 刚收到严重内存压力时推迟恢复，避免新宿主启动峰值再次触发回收。
const PRESSURE_DELAY_MS = 30000;
const PRESSURE_LEVELS: AbilityConstant.MemoryLevel[] = [
  AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL, AbilityConstant.MemoryLevel.MEMORY_LEVEL_BACKGROUND_CRITICAL
];

// off：未开启；idle：已开启但未连接；active：任务运行中；suspended：系统暂停；
// stopped：系统取消，回到前台重新申请；removed：用户移除通知，下次连接时恢复；failed：申请被拒。
export type BackgroundKeepState = 'off' | 'idle' | 'active' | 'suspended' | 'stopped' | 'removed' | 'failed';
export type BackgroundKeepChannel = 'taskKeeping' | 'dataTransfer';

function formatBytes(bytes: number): string {
  if (bytes < 1024) {
    return `${Math.max(0, Math.round(bytes))} B`;
  }
  const units = ['KB', 'MB', 'GB', 'TB'];
  let value = bytes / 1024;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    ++unit;
  }
  return `${value.toFixed(value < 10 ? 1 : 0)} ${units[unit]}`;
}

@ObservedV2
export class BackgroundKeep {
  @Trace enabled: boolean = false;
  @Trace state: BackgroundKeepState = 'off';
  @Trace channel: BackgroundKeepChannel = 'dataTransfer';
  @Trace disconnectButton: boolean = true;
  @Trace notificationAllowed: boolean = false;
  private context?: common.UIAbilityContext;
  private prefs?: preferences.Preferences;
  private wanted: boolean = false;
  private removedByUser: boolean = false;
  private task?: backgroundTaskManager.ContinuousTaskNotification;
  private activeChannel?: BackgroundKeepChannel;
  private agent?: WantAgent;
  private disconnectAgent?: WantAgent;
  private timer: number = -1;
  private work: Promise<void> = Promise.resolve();
  private listening: boolean = false;
  private pressureUntil: number = 0;

  /** 界面在后台时回调能否及时执行：任务被暂停时界面同样会被挂起。 */
  get running(): boolean {
    return this.task !== undefined && this.state === 'active';
  }

  /** 当前保活通道是否依赖系统通知权限与实况窗。 */
  get needsNotification(): boolean {
    return this.channel === 'dataTransfer';
  }

  /** 已开启保活但缺少通知权限，需在「运行」页就地授权。 */
  get permissionMissing(): boolean {
    return this.enabled && this.needsNotification && !this.notificationAllowed;
  }

  restore(context: common.UIAbilityContext): void {
    this.context = context;
    this.channel = this.detectChannel();
    this.prefs = preferences.getPreferencesSync(context, { name: 'settings' });
    this.enabled = this.prefs.getSync(PREF_KEEP, false) as boolean;
    this.disconnectButton = this.prefs.getSync(PREF_KEEP_DISCONNECT_BUTTON, true) as boolean;
    this.listen(context);
    this.refreshNotificationStatus().then((): void => { this.reconcile(); }).catch((): void => {});
    this.reconcile();
  }

  /** dataTransfer 通道依赖通知权限；首次开启先弹系统框，未授权时保留开启态并在运行页显示「待授权」与授权按钮。 */
  async setEnabled(context: common.UIAbilityContext, enabled: boolean): Promise<void> {
    if (enabled && this.needsNotification) {
      await this.notificationsAllowed(context);
    }
    this.prefs?.putSync(PREF_KEEP, enabled);
    await this.prefs?.flush();
    this.enabled = enabled;
    this.removedByUser = false;
    this.reconcile();
  }

  async setDisconnectButton(enabled: boolean): Promise<void> {
    this.prefs?.putSync(PREF_KEEP_DISCONNECT_BUTTON, enabled);
    await this.prefs?.flush();
    this.disconnectButton = enabled;
    if (this.task !== undefined && this.activeChannel === 'dataTransfer') {
      this.work = this.work.then((): Promise<void> => this.publish()).catch((): void => {});
    }
  }

  /** 用户希望保持连接时持有任务；宿主恢复期间保持不变。 */
  sync(wanted: boolean): void {
    if (wanted && !this.wanted) {
      this.removedByUser = false;
    }
    this.wanted = wanted;
    this.reconcile();
  }

  /** 系统取消、申请失败或从系统设置改完通知权限回到前台后，重新同步状态。 */
  foreground(): void {
    this.refreshNotificationStatus().then((): void => {
      if (this.enabled && (this.state === 'stopped' || this.state === 'failed' || this.permissionMissing)) {
        this.reconcile();
      }
    }).catch((): void => {});
  }

  /** 允许用户在「运行」页手动重试被暂停、停止或拒绝的保活任务。 */
  retry(): void {
    if (!this.enabled || !this.wanted) {
      return;
    }
    this.removedByUser = false;
    this.work = this.work.then(async (): Promise<void> => {
      const context = this.context;
      if (context === undefined) {
        return;
      }
      if (this.task !== undefined && this.state === 'suspended') {
        await this.stop(context);
      }
      await this.apply();
    }).catch((): void => {});
  }

  async refreshNotificationStatus(): Promise<boolean> {
    try {
      const allowed = await notificationManager.isNotificationEnabled();
      this.notificationAllowed = allowed;
      return allowed;
    } catch (_error) {
      return this.notificationAllowed;
    }
  }

  /** 首次弹系统授权框；此前拒绝过则直接打开应用通知设置页，返回后刷新状态。 */
  async requestNotificationPermission(context: common.UIAbilityContext): Promise<boolean> {
    if (await this.refreshNotificationStatus()) {
      return true;
    }
    try {
      await notificationManager.requestEnableNotification(context);
    } catch (_error) {
      // 用户此前拒绝过授权时 requestEnableNotification 不会再次弹窗，改由通知设置页兜底。
    }
    if (await this.refreshNotificationStatus()) {
      this.retryAfterPermission();
      return true;
    }
    try {
      await notificationManager.openNotificationSettingsWithResult(context);
    } catch (_error) {
      try {
        await notificationManager.openNotificationSettings(context);
      } catch (_fallbackError) {
        // 设备未提供通知设置半模态时保持当前状态，由页面提示用户到系统设置开启。
      }
    }
    const allowed = await this.refreshNotificationStatus();
    if (allowed) {
      this.retryAfterPermission();
    }
    return allowed;
  }

  pressureDelayMs(): number {
    return Math.max(0, this.pressureUntil - Date.now());
  }

  private retryAfterPermission(): void {
    if (this.enabled) {
      this.removedByUser = false;
      this.reconcile();
    }
  }

  private detectChannel(): BackgroundKeepChannel {
    try {
      const request = new backgroundTaskManager.ContinuousTaskRequest();
      request.backgroundTaskModes = [backgroundTaskManager.BackgroundTaskMode.MODE_TASK_KEEPING];
      request.backgroundTaskSubmodes = [backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_NORMAL_NOTIFICATION];
      if (request.isModeSupported()) {
        return 'taskKeeping';
      }
    } catch (_error) {
      // 非 2in1 设备未具备计算任务 ACL 时回退到 dataTransfer。
    }
    return 'dataTransfer';
  }

  private async notificationsAllowed(context: common.UIAbilityContext): Promise<boolean> {
    if (await this.refreshNotificationStatus()) {
      return true;
    }
    try {
      await notificationManager.requestEnableNotification(context);
    } catch (_error) {
      // 忽略拒绝异常，通过下方查询返回真实授权状态。
    }
    return await this.refreshNotificationStatus();
  }

  private reconcile(): void {
    this.work = this.work.then((): Promise<void> => this.apply()).catch((): void => {});
  }

  private desired(): boolean {
    return this.enabled && this.wanted && !this.removedByUser;
  }

  private async apply(): Promise<void> {
    const context = this.context;
    if (context === undefined) {
      return;
    }
    if (!this.enabled) {
      if (this.task !== undefined) {
        await this.stop(context);
      }
      this.state = 'off';
      return;
    }
    if (this.permissionMissing) {
      if (this.task !== undefined) {
        await this.stop(context);
      }
      this.state = 'failed';
      return;
    }
    if (this.desired() && this.task === undefined) {
      await this.start(context);
    } else if (!this.desired() && this.task !== undefined) {
      await this.stop(context);
    }
    if (this.permissionMissing) {
      this.state = 'failed';
    } else if (this.task === undefined &&
      (!this.wanted || this.state === 'active' || this.state === 'suspended' || this.state === 'failed')) {
      this.state = 'idle';
    }
  }

  private async ensureMainAgent(context: common.UIAbilityContext): Promise<WantAgent> {
    if (this.agent === undefined) {
      this.agent = await wantAgent.getWantAgent({
        wants: [{ bundleName: context.applicationInfo.name, abilityName: 'EntryAbility' }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
    }
    return this.agent;
  }

  private async ensureDisconnectAgent(context: common.UIAbilityContext): Promise<WantAgent> {
    if (this.disconnectAgent === undefined) {
      const parameters: Record<string, Object> = {};
      parameters[APP_ACTION_PARAM] = APP_ACTION_DISCONNECT;
      this.disconnectAgent = await wantAgent.getWantAgent({
        wants: [{ bundleName: context.applicationInfo.name, abilityName: 'EntryAbility', parameters: parameters }],
        actionType: wantAgent.OperationType.START_ABILITY,
        // 必须与主通知的 requestCode 区分，避免系统复用同一 WantAgent 冲掉断开参数。
        requestCode: 1,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
    }
    return this.disconnectAgent;
  }

  private async start(context: common.UIAbilityContext): Promise<void> {
    const agent = await this.ensureMainAgent(context);
    if (this.channel === 'taskKeeping') {
      try {
        const task = await backgroundTaskManager.startBackgroundRunning(context, ['taskKeeping'], agent);
        this.task = task;
        this.activeChannel = 'taskKeeping';
        this.state = 'active';
        hilog.info(DOMAIN, TAG, 'continuous task started (taskKeeping)');
        return;
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'taskKeeping refused %{public}d, checking fallback', (error as BusinessError).code ?? -1);
        this.channel = 'dataTransfer';
        if (!await this.refreshNotificationStatus()) {
          this.state = 'failed';
          return;
        }
      }
    }
    await this.startDataTransfer(context, agent);
  }

  private async startDataTransfer(context: common.UIAbilityContext, agent: WantAgent): Promise<void> {
    try {
      const task = await backgroundTaskManager.startBackgroundRunning(context, ['dataTransfer'], agent);
      this.task = task;
      this.activeChannel = 'dataTransfer';
      this.state = 'active';
      hilog.info(DOMAIN, TAG, 'continuous task started (dataTransfer)');
      await this.publish();
      clearInterval(this.timer);
      this.timer = setInterval((): void => { this.publish(); }, PROGRESS_INTERVAL_MS);
    } catch (error) {
      this.state = 'failed';
      hilog.warn(DOMAIN, TAG, 'continuous task refused %{public}d', (error as BusinessError).code ?? -1);
    }
  }

  private async stop(context: common.UIAbilityContext): Promise<void> {
    clearInterval(this.timer);
    this.timer = -1;
    this.task = undefined;
    this.activeChannel = undefined;
    try {
      await backgroundTaskManager.stopBackgroundRunning(context);
      hilog.info(DOMAIN, TAG, 'continuous task stopped');
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'continuous task stop failed %{public}d', (error as BusinessError).code ?? -1);
    }
  }

  private buildLiveViewRequest(notificationId: number, title: string, text: string, progress: number,
    actionButtons?: notificationManager.NotificationActionButton[]): notificationManager.NotificationRequest {
    const request: notificationManager.NotificationRequest = {
      id: notificationId,
      notificationSlotType: notificationManager.SlotType.LIVE_VIEW,
      isAlertOnce: true,
      tapDismissed: false,
      wantAgent: this.agent,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW,
        systemLiveView: { typeCode: 8, title: title, text: text }
      },
      template: { name: 'downloadTemplate', data: { title: title, fileName: text, progressValue: progress } }
    };
    if (actionButtons !== undefined) {
      request.actionButtons = actionButtons;
    }
    return request;
  }

  // 实况窗显示隧道累计流量，进度随流量前进，满足数据传输任务的进度更新要求。
  private async publish(): Promise<void> {
    const task = this.task;
    const context = this.context;
    if (task === undefined || context === undefined || this.activeChannel !== 'dataTransfer') {
      return;
    }
    let received = 0;
    let sent = 0;
    try {
      received = await statistics.getIfaceRxBytes(TUN_NAME);
      sent = await statistics.getIfaceTxBytes(TUN_NAME);
    } catch (_error) {
      // 隧道正在重建时读不到计数，照常更新进度。
    }
    if (this.task !== task) {
      return;
    }
    const title = context.resourceManager.getStringByNameSync('keep_notification_title');
    const text = context.resourceManager.getStringByNameSync('keep_notification_text', formatBytes(sent),
      formatBytes(received));
    const progress = Math.floor(((received + sent) % PROGRESS_WINDOW_BYTES) * 100 / PROGRESS_WINDOW_BYTES);
    let actionButtons: notificationManager.NotificationActionButton[] | undefined = undefined;
    if (this.disconnectButton) {
      try {
        const disconnectTitle = context.resourceManager.getStringByNameSync('keep_notification_disconnect');
        const disconnectAgent = await this.ensureDisconnectAgent(context);
        actionButtons = [{ title: disconnectTitle, wantAgent: disconnectAgent }];
      } catch (_error) {
        hilog.warn(DOMAIN, TAG, 'disconnect action button unavailable');
      }
    }
    const request = this.buildLiveViewRequest(task.notificationId, title, text, progress, actionButtons);
    try {
      await notificationManager.publish(request);
    } catch (error) {
      // 固件若拒绝给实况窗附带动作按钮，必须回退为纯进度通知，否则 10 分钟后长时任务会被系统取消。
      if (actionButtons !== undefined) {
        try {
          await notificationManager.publish(this.buildLiveViewRequest(task.notificationId, title, text, progress));
          hilog.warn(DOMAIN, TAG, 'live view action button rejected %{public}d, published without button',
            (error as BusinessError).code ?? -1);
          return;
        } catch (fallbackError) {
          hilog.warn(DOMAIN, TAG, 'progress update failed %{public}d', (fallbackError as BusinessError).code ?? -1);
          return;
        }
      }
      hilog.warn(DOMAIN, TAG, 'progress update failed %{public}d', (error as BusinessError).code ?? -1);
    }
  }

  private listen(context: common.UIAbilityContext): void {
    if (this.listening) {
      return;
    }
    this.listening = true;
    try {
      backgroundTaskManager.on('continuousTaskCancel', (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
        if (this.task === undefined || info.id !== this.task.continuousTaskId) {
          return;
        }
        clearInterval(this.timer);
        this.timer = -1;
        this.task = undefined;
        this.activeChannel = undefined;
        const byUser = info.reason === backgroundTaskManager.ContinuousTaskCancelReason.USER_CANCEL ||
          info.reason === backgroundTaskManager.ContinuousTaskCancelReason.USER_CANCEL_REMOVE_NOTIFICATION;
        this.removedByUser = byUser;
        this.state = byUser ? 'removed' : 'stopped';
        hilog.info(DOMAIN, TAG, 'continuous task cancelled %{public}d/%{public}d', info.reason,
          info.detailedReason ?? -1);
      });
      backgroundTaskManager.on('continuousTaskSuspend',
        (info: backgroundTaskManager.ContinuousTaskSuspendInfo): void => {
          if (this.task !== undefined && info.continuousTaskId === this.task.continuousTaskId) {
            this.state = 'suspended';
            hilog.info(DOMAIN, TAG, 'continuous task suspended %{public}d', info.suspendReason);
          }
        });
      backgroundTaskManager.on('continuousTaskActive', (info: backgroundTaskManager.ContinuousTaskActiveInfo): void => {
        if (this.task !== undefined && info.id === this.task.continuousTaskId) {
          this.state = 'active';
          hilog.info(DOMAIN, TAG, 'continuous task active');
        }
      });
    } catch (_error) {
      hilog.warn(DOMAIN, TAG, 'continuous task listeners unavailable');
    }
    try {
      context.getApplicationContext().on('environment', {
        onConfigurationUpdated: (): void => {},
        onMemoryLevel: (level: AbilityConstant.MemoryLevel): void => {
          if (PRESSURE_LEVELS.includes(level)) {
            this.pressureUntil = Date.now() + PRESSURE_DELAY_MS;
          }
        }
      });
    } catch (_error) {
      hilog.warn(DOMAIN, TAG, 'memory pressure listener unavailable');
    }
  }
}

export const backgroundKeep: BackgroundKeep = new BackgroundKeep();
