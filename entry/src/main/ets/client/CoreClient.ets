// UI 通过 ClashVpnAbility 启停内核，通过 Mahoro 控制面通信，不加载 libclash.so。
import { common, Want } from '@kit.AbilityKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { http, vpnExtension } from '@kit.NetworkKit';
import { EventValue, logEvent, newEventRun } from '../shared/EventLog';
import {
  clearCoreStartupStage, CONTROLLER_ADDRESS, HOST_BOOTSTRAP_PARAM, HostEvidence, readCoreStartupStage, readHostEvidence,
  readRuntime, readRuntimeInstance, runtimeMayBeActive, RuntimeConfig, takeCoreError, wasRuntimeStopped,
  watchCoreStartup, writeRuntime
} from '../shared/Runtime';
import { RuntimeStatus } from './Controller';
import { readVpnNetworkSettings } from './VpnNetworkSettings';
import { withProfileStorage } from '../shared/profiles/Store';
import { vpnHostBinding } from './VpnHostBinding';

// Generous until Geo data is bundled: the first start may download it.
const READY_TIMEOUT_MS = 30000;
const READY_POLL_MS = 200;
const MISSED_NOTIFICATION_MS = 1000;
// 绑定回调或停止请求可能一直不返回，不能锁死 readyPending / recheck。
const AUTO_EXTENSION_START_TIMEOUT_MS = 15000;
const MANUAL_EXTENSION_START_TIMEOUT_MS = READY_TIMEOUT_MS;
const STOP_TIMEOUT_MS = 5000;
// 应用尚未获批 VPN 授权时，AMS 会以 16000002 拒绝绑定 VPN 扩展且不弹出授权窗。
const BOOTSTRAP_TYPE_ERROR = 16000002;

let pendingStart: Promise<CoreStart> | undefined = undefined;
let hostGeneration: number = 0;

// 在认证请求途中到达的通知也要保留；同一次启动最多挂一个定时器。
class StartupSignal {
  notified: boolean = false;
  private pending: boolean = false;
  private resume?: () => void;

  wake(): void {
    this.notified = true;
    if (this.resume !== undefined) {
      this.resume();
    } else {
      this.pending = true;
    }
  }

  async wait(ms: number): Promise<void> {
    if (this.pending) {
      this.pending = false;
      return;
    }
    await new Promise<void>((resolve: () => void): void => {
      const done = (): void => {
        this.resume = undefined;
        clearTimeout(timer);
        resolve();
      };
      const timer = setTimeout(done, ms);
      this.resume = done;
    });
  }
}

interface BootstrapBinding {
  context: common.UIAbilityContext;
  id: number;
}

// 与 pendingStart 一样只允许一个。停止时必须先解绑，否则系统可能等到最后一个绑定释放才销毁扩展。
let bootstrapBinding: BootstrapBinding | undefined = undefined;

async function releaseBootstrap(): Promise<void> {
  const binding = bootstrapBinding;
  bootstrapBinding = undefined;
  if (binding === undefined) {
    return;
  }
  let timer = -1;
  try {
    await Promise.race<void>([
      binding.context.disconnectServiceExtensionAbility(binding.id),
      new Promise<void>((resolve: () => void): void => {
        timer = setTimeout(resolve, STOP_TIMEOUT_MS);
      })
    ]);
  } catch (_error) {
    // 系统已断开或扩展已退出时，绑定号已经失效。
  } finally {
    clearTimeout(timer);
  }
}

function vpnWant(context: common.UIAbilityContext): Want {
  return { bundleName: context.applicationInfo.name, abilityName: 'ClashVpnAbility' };
}

function randomSecret(): string {
  const bytes = cryptoFramework.createRandom().generateRandomSync(16).data;
  let hex = '';
  bytes.forEach((b: number) => {
    hex += b.toString(16).padStart(2, '0');
  });
  return hex;
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(resolve, ms));
}

async function fetchStatus(secret: string, timeoutMs: number): Promise<RuntimeStatus | undefined> {
  const request = http.createHttp();
  try {
    const header: Record<string, string> = { 'Authorization': `Bearer ${secret}` };
    const response = await request.request(`http://${CONTROLLER_ADDRESS}/arkclash/status`, {
      method: http.RequestMethod.GET,
      header: header,
      connectTimeout: timeoutMs,
      readTimeout: timeoutMs,
      expectDataType: http.HttpDataType.STRING
    });
    if (response.responseCode !== 200) {
      return undefined;
    }
    const status = JSON.parse(response.result as string) as RuntimeStatus;
    if (typeof status.running !== 'boolean' || typeof status.tunAttached !== 'boolean' ||
      typeof status.vpnCreated !== 'boolean' ||
      typeof status.listenersOpen !== 'boolean' || typeof status.profile !== 'string' ||
      typeof status.bootId !== 'string' || status.bootId === '' ||
      !Number.isInteger(status.revision) || !Number.isInteger(status.configRevision)) {
      return undefined;
    }
    return status;
  } catch (e) {
    return undefined;
  } finally {
    request.destroy();
  }
}

/** 只读取核心提交后的运行事实，controller 可达不等于转发已就绪。 */
export async function probeCore(context: common.Context): Promise<RuntimeStatus | undefined> {
  const runtime = await readRuntime(context.filesDir);
  return runtime === undefined ? undefined : fetchCurrentStatus(context.filesDir, runtime.secret, 1000);
}

async function fetchCurrentStatus(filesDir: string, secret: string,
  timeoutMs: number): Promise<RuntimeStatus | undefined> {
  const generation = hostGeneration;
  const instance = await readRuntimeInstance(filesDir);
  const runtime = await readRuntime(filesDir);
  if (runtime?.secret !== secret || instance === undefined || instance.secret !== secret) {
    return undefined;
  }
  const status = await fetchStatus(secret, timeoutMs);
  const current = await readRuntimeInstance(filesDir);
  const latest = await readRuntime(filesDir);
  if (generation !== hostGeneration || secret !== latest?.secret ||
    instance?.secret !== current?.secret || instance?.instance !== current?.instance ||
    (current !== undefined && current.secret !== secret)) {
    return undefined;
  }
  return status;
}

export type CoreHostState = 'unknown' | 'stopped' | 'running';

export interface CoreHostSnapshot {
  state: CoreHostState;
  status?: RuntimeStatus;
}

/** 启动交接期间没有进程不等于停止，查询途中发生的启停也使旧证据失效。 */
export async function readCoreHostStatus(context: common.UIAbilityContext): Promise<CoreHostSnapshot> {
  const generation = hostGeneration;
  if (pendingStart !== undefined) {
    return { state: 'unknown' };
  }
  const active = await runtimeMayBeActive(context.filesDir);
  if (generation !== hostGeneration || pendingStart !== undefined) {
    return { state: 'unknown' };
  }
  if (!active) {
    return { state: 'stopped' };
  }
  const status = await probeCore(context);
  if (generation !== hostGeneration || pendingStart !== undefined) {
    return { state: 'unknown' };
  }
  return status?.running === true ? { state: 'running', status: status } : { state: 'unknown' };
}

export interface CoreStart {
  status: RuntimeStatus;
  // 上一个宿主在已连接时被系统回收或崩溃，本次启动可在前台恢复一次连接。
  resumeVpn: boolean;
}

/** 最近一个宿主在持有连接意图时退出且没有留下停止回执：它被系统回收或崩溃，而不是被用户、系统设置或其他 VPN 正常停止。 */
export async function hostInterrupted(filesDir: string): Promise<boolean> {
  try {
    const runtime = await readRuntime(filesDir);
    return runtime?.vpnIntent === 'started' && !await wasRuntimeStopped(filesDir, runtime.secret);
  } catch (_error) {
    return false;
  }
}

/** 宿主已退出或失联时由 UI 断开路径调用，防止磁盘残留 started 意图被误判为异常中断。 */
export async function clearRuntimeIntent(filesDir: string): Promise<void> {
  await withProfileStorage<void>(filesDir, async (): Promise<void> => {
    const runtime = await readRuntime(filesDir);
    if (runtime === undefined || runtime.vpnIntent === 'stopped') {
      return;
    }
    runtime.vpnIntent = 'stopped';
    runtime.vpnOperation = randomSecret();
    await writeRuntime(filesDir, runtime);
  });
}

export class CoreStartError extends Error {
  extensionStarted: boolean;

  constructor(message: string, extensionStarted: boolean) {
    super(message);
    this.extensionStarted = extensionStarted;
  }
}

/**
 * 一次有界启动；取消代次不会将晚到的成功交给界面。
 * recoverUnconfirmed 只给用户主动发起的启动：宿主可能存活却连不上 controller 时，先停掉残留宿主再重新启动，
 * 自动预热不这样做，避免打断仍在转发、只是一时没响应的内核。
 */
export function startCore(context: common.UIAbilityContext, mode: string,
  allowLan: boolean | undefined, isCurrent: () => boolean, recoverUnconfirmed: boolean = false): Promise<CoreStart> {
  if (pendingStart !== undefined) {
    return pendingStart.then((start: CoreStart): CoreStart => {
      if (!isCurrent()) {
        throw new CoreStartError('启动已取消', true);
      }
      // 恢复只交给发起启动的调用方，避免并发调用各自重连。
      return { status: start.status, resumeVpn: false };
    });
  }
  const generation = hostGeneration;
  const pending = performStartCore(context, mode, allowLan,
    (): boolean => generation === hostGeneration && isCurrent(), recoverUnconfirmed);
  pendingStart = pending;
  return pending.finally((): void => {
    if (pendingStart === pending) {
      pendingStart = undefined;
    }
  });
}

function evidenceValues(evidence: HostEvidence): Record<string, EventValue> {
  return { 'others': evidence.others, 'instance': evidence.instance, 'receipt': evidence.receipt };
}

async function performStartCore(context: common.UIAbilityContext, mode: string,
  allowLan: boolean | undefined, isCurrent: () => boolean, recoverUnconfirmed: boolean): Promise<CoreStart> {
  let extensionStarted = false;
  let resumeVpn = false;
  const run = newEventRun();
  const begin = Date.now();
  let reported = false;
  let stopWatching: (() => void) | undefined = undefined;
  logEvent('info', 'core_start_request', { run: run, kv: { 'manual': recoverUnconfirmed } });
  try {
    const filesDir = context.filesDir;
    if (!isCurrent()) {
      throw new Error('启动已取消');
    }
    const generation = hostGeneration;
    if (await runtimeMayBeActive(filesDir)) {
      const existing = await probeCore(context);
      if (generation !== hostGeneration || !isCurrent()) {
        throw new Error('启动已取消');
      }
      if (existing?.running === true) {
        logEvent('info', 'core_start_reused', { run: run, ms: Date.now() - begin });
        return { status: existing, resumeVpn: false };
      }
      const evidence = await readHostEvidence(filesDir);
      if (!recoverUnconfirmed) {
        reported = true;
        logEvent('warning', 'core_start_blocked', { run: run, kv: evidenceValues(evidence) });
        throw new Error('尚未确认代理状态，请先确认停止');
      }
      // 宿主进程还在但 controller 不应答：多半是上一次启动卡住。停掉它，确认停止后照常启动。
      logEvent('warning', 'host_recover_stop', { run: run, kv: evidenceValues(evidence) });
      await stopRuntimeResources(context, 'recover');
      if (generation !== hostGeneration || !isCurrent()) {
        throw new Error('启动已取消');
      }
    }
    if (generation !== hostGeneration || !isCurrent()) {
      throw new Error('启动已取消');
    }
    const secret = randomSecret();
    await withProfileStorage<void>(filesDir, async (): Promise<void> => {
      if (!isCurrent()) {
        throw new Error('启动已取消');
      }
      if (await runtimeMayBeActive(filesDir)) {
        throw new Error('代理宿主已变化，请重试');
      }
      if (!isCurrent()) {
        throw new Error('启动已取消');
      }
      resumeVpn = await hostInterrupted(filesDir);
      await takeCoreError(filesDir);
      await clearCoreStartupStage(filesDir);
      await writeRuntime(filesDir, { secret: secret, stack: 'gvisor', mode: mode, allowLan: allowLan,
        vpnIntent: 'stopped', vpnOperation: randomSecret(), attempt: run });
    });
    if (resumeVpn) {
      logEvent('warning', 'host_interrupted', { run: run });
    }

    if (!isCurrent()) {
      throw new Error('启动已取消');
    }
    // 系统跟踪正式启动者的 PID。UI 先尝试临时绑定由 VPN 进程自启，避免划掉界面时系统连带拆除隧道；
    // 首次未授权时 AMS 会以 16000002 拒绝绑定且不弹窗，此时回退到 startVpnExtensionAbility 完成授权。
    const startTimeoutMs = recoverUnconfirmed ? MANUAL_EXTENSION_START_TIMEOUT_MS : AUTO_EXTENSION_START_TIMEOUT_MS;
    const want = vpnWant(context);
    const parameters: Record<string, Object> = {};
    parameters[HOST_BOOTSTRAP_PARAM] = run;
    want.parameters = parameters;
    let disconnected = false;
    let fallbackToDirectStart = false;
    let startTimedOut = false;
    const signal = new StartupSignal();
    const bindBootstrap = (): Promise<void> => new Promise<void>(
      (resolve: () => void, reject: (error: Error) => void): void => {
        const id = context.connectServiceExtensionAbility(want, {
          onConnect: (): void => { resolve(); },
          onDisconnect: (): void => {
            if (!fallbackToDirectStart) {
              disconnected = true;
              signal.wake();
            }
            reject(new Error('bootstrap_disconnected'));
          },
          onFailed: (code: number): void => { reject(new Error(`bootstrap_failed_${code}`)); }
        });
        bootstrapBinding = { context: context, id: id };
      });
    const startPromise = bindBootstrap().catch(async (error: Error): Promise<void> => {
      const bootstrapCode = (error as BusinessError).code;
      if (error.message !== `bootstrap_failed_${BOOTSTRAP_TYPE_ERROR}` && bootstrapCode !== BOOTSTRAP_TYPE_ERROR) {
        throw error;
      }
      fallbackToDirectStart = true;
      await releaseBootstrap();
      if (startTimedOut || !isCurrent()) {
        throw new Error('启动已取消');
      }
      try {
        await vpnExtension.startVpnExtensionAbility(vpnWant(context));
      } catch (startError) {
        if (startError === undefined) {
          throw new Error('vpn_authorization_denied');
        }
        throw startError as Error;
      }
    });
    let startTimer = -1;
    try {
      await Promise.race<void>([
        startPromise,
        new Promise<void>((_resolve: () => void, reject: (error: Error) => void): void => {
          startTimer = setTimeout((): void => {
            startTimedOut = true;
            reject(new Error('extension_start_timeout'));
          }, startTimeoutMs);
        })
      ]);
    } catch (error) {
      if (startTimedOut) {
        startPromise.then((): void => {
          // 仅清理仍属于本次超时代次的晚到扩展，避免误停后续新启动的宿主。
          readRuntime(filesDir).then((latest: RuntimeConfig | undefined): Promise<void> | undefined => {
            if (latest?.secret === secret) {
              return stopRuntimeResources(context, 'timeout');
            }
            return undefined;
          }).catch((): void => {});
        }).catch((): void => {});
        reported = true;
        logEvent('error', 'extension_start_failed', { run: run, ms: Date.now() - begin,
          msg: 'extension_start_timeout', kv: { 'code': -1, 'timeout': true, 'manual': recoverUnconfirmed } });
        throw new Error('代理启动超时，请重试');
      }
      if (!isCurrent()) {
        throw new Error('启动已取消');
      }
      const code = error === undefined ? -1 : (error as BusinessError).code;
      const fallbackMessage = error === undefined ? 'vpn_authorization_denied' : (error as Error).message;
      const message = await takeCoreError(filesDir) ?? fallbackMessage;
      reported = true;
      logEvent('error', 'extension_start_failed', { run: run, ms: Date.now() - begin,
        msg: message, kv: { 'code': typeof code === 'number' ? code : -1 } });
      throw new Error(message);
    } finally {
      if (startTimer !== -1) {
        clearTimeout(startTimer);
      }
    }
    extensionStarted = true;
    if (fallbackToDirectStart) {
      logEvent('info', 'extension_started', { run: run, ms: Date.now() - begin, kv: { 'fallback': true } });
    } else {
      logEvent('info', 'extension_started', { run: run, ms: Date.now() - begin });
    }
    if (!isCurrent()) {
      if ((await readRuntime(filesDir))?.secret === secret) {
        await stopRuntimeResources(context, 'canceled');
      }
      throw new Error('启动已取消');
    }

    // 先订阅再读一次，覆盖 onConnect 前扩展已完成启动的情况。系统无法监听时保留有界探测。
    stopWatching = watchCoreStartup(filesDir, (): void => signal.wake());
    const deadline = Date.now() + READY_TIMEOUT_MS;
    while (Date.now() < deadline) {
      if (!isCurrent()) {
        await stopRuntimeResources(context, 'canceled');
        throw new Error('启动已取消');
      }
      // onConnect 只确认临时绑定；系统授权结果由扩展写回，成功仍以本代 controller 的认证快照为准。
      const error = await takeCoreError(filesDir) ?? (disconnected ? 'bootstrap_disconnected' : undefined);
      if (error !== undefined) {
        reported = true;
        logEvent('error', 'core_start_failed', { run: run, ms: Date.now() - begin, msg: error });
        throw new Error(error);
      }
      const status = await fetchCurrentStatus(filesDir, secret, READY_POLL_MS);
      if (!isCurrent()) {
        await stopRuntimeResources(context, 'canceled');
        throw new Error('启动已取消');
      }
      if (status?.running === true) {
        logEvent('info', 'core_ready', { run: run, ms: Date.now() - begin,
          kv: { 'boot': status.bootId.slice(0, 8), 'profile': status.profile !== '', 'notified': signal.notified } });
        return { status: status, resumeVpn: resumeVpn };
      }
      const fallback = stopWatching === undefined || signal.notified ? READY_POLL_MS : MISSED_NOTIFICATION_MS;
      await signal.wait(Math.min(fallback, Math.max(0, deadline - Date.now())));
    }
    const stage = await readCoreStartupStage(filesDir, secret);
    reported = true;
    logEvent('error', 'core_start_timeout', { run: run, ms: Date.now() - begin,
      kv: { 'stage': stage ?? 'host_not_started' } });
    await stopRuntimeResources(context, 'timeout');
    throw new Error('代理启动超时，请重试');
  } catch (error) {
    if (!reported && (error as Error).message !== '启动已取消') {
      logEvent('warning', 'core_start_aborted', { run: run, ms: Date.now() - begin, msg: (error as Error).message,
        kv: { 'extensionStarted': extensionStarted } });
    }
    throw new CoreStartError((error as Error).message, extensionStarted);
  } finally {
    stopWatching?.();
    await releaseBootstrap();
  }
}

interface VpnCommandBody {
  bootId: string;
  operationId: string;
  profile?: string;
  configRevision?: number;
}

export async function connectVpn(context: common.UIAbilityContext, status: RuntimeStatus,
  isCurrent: () => boolean): Promise<RuntimeStatus> {
  if (status.profile === '') {
    throw new Error('vpn_no_profile');
  }
  return changeVpn(context, status, true, isCurrent);
}

export async function disconnectVpn(context: common.UIAbilityContext, status: RuntimeStatus,
  isCurrent: () => boolean): Promise<RuntimeStatus> {
  return changeVpn(context, status, false, isCurrent);
}

async function changeVpn(context: common.UIAbilityContext, status: RuntimeStatus, connect: boolean,
  isCurrent: () => boolean): Promise<RuntimeStatus> {
  const generation = hostGeneration;
  const filesDir = context.filesDir;
  const instance = await readRuntimeInstance(filesDir);
  const runtime = await readRuntime(filesDir);
  if (runtime === undefined || instance === undefined || instance.secret !== runtime.secret || !isCurrent()) {
    throw new Error('代理实例已变化，请重试');
  }
  const network = connect ? await readVpnNetworkSettings(context) : undefined;
  const operation = randomSecret();
  const current = async (): Promise<boolean> => {
    const latest = await readRuntime(filesDir);
    const proof = await readRuntimeInstance(filesDir);
    return isCurrent() && generation === hostGeneration && latest?.secret === runtime.secret &&
      latest.vpnOperation === operation && proof?.secret === instance.secret &&
      proof?.instance === instance.instance;
  };
  await withProfileStorage<void>(filesDir, async (): Promise<void> => {
    const latest = await readRuntime(filesDir);
    const proof = await readRuntimeInstance(filesDir);
    if (!isCurrent() || generation !== hostGeneration || latest?.secret !== runtime.secret ||
      proof?.instance !== instance.instance || proof?.secret !== runtime.secret) {
      throw new Error('代理实例已变化，请重试');
    }
    latest.vpnIntent = connect ? 'started' : 'stopped';
    latest.vpnOperation = operation;
    if (network !== undefined) {
      latest.network = network;
    }
    await writeRuntime(filesDir, latest);
  });
  if (!await current()) {
    throw new Error('VPN 操作尚未确认，请重试');
  }
  const body: VpnCommandBody = { bootId: status.bootId, operationId: operation };
  if (connect) {
    body.profile = status.profile;
    body.configRevision = status.configRevision;
  }
  const request = http.createHttp();
  let failure = 'VPN 操作尚未确认，请重试';
  let rejected = false;
  try {
    const response = await request.request(
      `http://${CONTROLLER_ADDRESS}/arkclash/vpn/${connect ? 'connect' : 'disconnect'}`, {
        method: http.RequestMethod.POST,
        header: { 'Authorization': `Bearer ${runtime.secret}`, 'Content-Type': 'application/json' },
        extraData: JSON.stringify(body), connectTimeout: 3000, readTimeout: 3000,
        expectDataType: http.HttpDataType.STRING
      });
    if (response.responseCode !== 200) {
      rejected = true;
      const error = JSON.parse(response.result as string) as Record<string, string>;
      failure = error.message ?? failure;
    }
  } catch (_error) {
    // A transport timeout cannot cancel native work; authenticate bounded readback.
  } finally {
    request.destroy();
  }
  if (rejected) {
    throw new Error(failure);
  }
  const deadline = Date.now() + 5000;
  while (Date.now() < deadline && await current()) {
    const snapshot = await fetchCurrentStatus(filesDir, runtime.secret, READY_POLL_MS);
    if (!await current()) {
      break;
    }
    if (snapshot !== undefined && (snapshot.bootId !== status.bootId ||
      (connect && snapshot.configRevision !== status.configRevision))) {
      throw new Error('代理配置已变化，请重试');
    }
    // 连接只确认转发和 TUN；没有入站端口的配置 listenersOpen 恒为 false。断开仍要求入站全部关闭。
    if (snapshot?.running === true && (connect ?
      snapshot.intent === 'started' && snapshot.forward === 'running' &&
        snapshot.vpnCreated && snapshot.tunAttached :
      snapshot.intent === 'stopped' && snapshot.forward === 'stopped' &&
        !snapshot.vpnCreated && !snapshot.tunAttached && !snapshot.listenersOpen)) {
      return snapshot;
    }
    await sleep(READY_POLL_MS);
  }
  throw new Error(failure);
}

/** 连接中改了模式或局域网代理时调用，VPN 进程被系统重新拉起时也能用上（secret 不变）。 */
export async function updateRuntimeOptions(filesDir: string, mode: string, allowLan: boolean | undefined): Promise<void> {
  await withProfileStorage<void>(filesDir, async (): Promise<void> => {
    const runtime = await readRuntime(filesDir);
    if (runtime === undefined) {
      return;
    }
    runtime.mode = mode;
    runtime.allowLan = allowLan;
    await writeRuntime(filesDir, runtime);
  });
}

export async function stopCore(context: common.UIAbilityContext): Promise<void> {
  ++hostGeneration;
  const pending = pendingStart;
  let failure: Error | undefined = undefined;
  try {
    await stopRuntimeResources(context, 'stop');
  } catch (error) {
    failure = error as Error;
  }
  await pending?.catch((): void => {});
  if (!await runtimeMayBeActive(context.filesDir)) {
    return;
  }
  throw failure ?? new Error('尚未确认代理已停止，请重试');
}

async function stopRuntimeResources(context: common.UIAbilityContext, reason: string): Promise<void> {
  let stopError: Error | undefined = undefined;
  const begin = Date.now();
  logEvent('info', 'host_stop_request', { kv: { 'reason': reason } });
  await releaseBootstrap();
  await vpnHostBinding.release();
  let stopTimer = -1;
  try {
    await Promise.race<void>([
      vpnExtension.stopVpnExtensionAbility(vpnWant(context)),
      new Promise<void>((_resolve: () => void, reject: (error: Error) => void): void => {
        stopTimer = setTimeout((): void => {
          reject(new Error('extension_stop_timeout'));
        }, STOP_TIMEOUT_MS);
      })
    ]);
  } catch (error) {
    stopError = error as Error;
  } finally {
    if (stopTimer !== -1) {
      clearTimeout(stopTimer);
    }
  }
  const deadline = Date.now() + 5000;
  while (Date.now() < deadline) {
    if (!await runtimeMayBeActive(context.filesDir)) {
      logEvent('info', 'host_stopped', { ms: Date.now() - begin, kv: { 'reason': reason } });
      return;
    }
    if (stopError !== undefined) {
      break;
    }
    await sleep(READY_POLL_MS);
  }
  const evidence = await readHostEvidence(context.filesDir).catch((): undefined => undefined);
  const values: Record<string, EventValue> = { 'reason': reason };
  if (evidence !== undefined) {
    values['others'] = evidence.others;
    values['instance'] = evidence.instance;
    values['receipt'] = evidence.receipt;
  }
  logEvent('error', 'host_stop_unconfirmed', { ms: Date.now() - begin, msg: stopError?.message ?? '', kv: values });
  throw stopError ?? new Error('尚未确认代理已停止，请重试');
}
