use std::panic::{self, AssertUnwindSafe};
use std::sync::{Arc, LazyLock, Once};
use std::time::Duration;

use arc_swap::{ArcSwap, ArcSwapOption};
use ark_api::Server;
use ark_config::options::StartOptions;
use ark_diagnostics::{crash::CrashOutput, events::EventLog};
use ark_engine::{Engine, MemoryPressure, Status, TunNetworkOptions};
use ark_subfetch::{Error, FetchResult, Request};
use parking_lot::{Mutex, RwLock};
use tokio::runtime::{Builder, Handle, Runtime};
use tokio_util::sync::CancellationToken;

use crate::{VERSION, bridge, guarded, memory};

// 只有启动和停止持有运行时所有权。同步查询、TSFN 回复和事件投递均不等待生命周期锁。
static OWNER: Mutex<Option<Boot>> = Mutex::new(None);
static LIVE: ArcSwapOption<Session> = ArcSwapOption::const_empty();
static STOPPED: LazyLock<ArcSwap<Stopped>> = LazyLock::new(|| {
    ArcSwap::from_pointee(Stopped {
        status: Status {
            intent: "stopped".into(),
            forward: "stopped".into(),
            session_mode: "tun".into(),
            version: VERSION.to_str().unwrap().into(),
            mode: "rule".into(),
            ..Default::default()
        },
        failure: None,
    })
});

struct Boot {
    binding: bridge::Binding,
    server: Server,
    #[cfg(target_env = "ohos")]
    hilog: crate::hilog::Sink,
    runtime: Runtime,
    // 放在 runtime 之后析构，收尾期间工作线程的 panic 仍归本代次。
    _reporter: Reporter,
}

struct Session {
    engine: Arc<Engine>,
    handle: Handle,
    calls: RwLock<()>,
    closing: CancellationToken,
    memory: memory::Reclaimer,
}

#[derive(Clone)]
struct Stopped {
    status: Status,
    // 不保留旧 Engine 和配置，只留下 ArkTS 退出前必须核对的资源事实和清理失败。
    failure: Option<String>,
}

impl Stopped {
    fn cleanup(&self) -> Result<(), String> {
        match &self.failure {
            Some(error) => Err(error.clone()),
            None => Ok(()),
        }
    }
}

// 钩子绝不等待；退出时须等正在写入的上一份报告完成，避免同路径换代时串用侧车。
static CRASH: Mutex<Option<CrashOutput>> = Mutex::new(None);
struct Reporter;

impl Reporter {
    fn install(log: &EventLog) -> Self {
        static HOOK: Once = Once::new();
        HOOK.call_once(|| {
            // 默认钩子会把含凭据的 panic 载荷写到 stderr，不能转调。
            #[cfg(test)]
            let previous = panic::take_hook();
            panic::set_hook(Box::new(move |info| {
                if let Some(guard) = CRASH.try_lock()
                    && let Some(output) = guard.as_ref()
                {
                    output.record_panic(info);
                }
                #[cfg(test)]
                previous(info);
            }));
        });
        *CRASH.lock() = Some(log.crash_output());
        Self
    }
}

impl Drop for Reporter {
    fn drop(&mut self) {
        CRASH.lock().take();
    }
}

pub(super) fn start(options: StartOptions) -> Result<(), String> {
    let mut owner = OWNER.lock();
    if owner.is_some() {
        return Err("core is already running".into());
    }
    {
        let stopped = STOPPED.load();
        stopped.cleanup()?;
        let status = &stopped.status;
        if status.vpn_created || status.tun_attached || status.listeners_open {
            return Err("previous VPN resources are not released".into());
        }
    }
    if !options.home_dir.is_absolute() {
        return Err("invalid home directory".into());
    }
    let log = EventLog::new();
    let reporter = Reporter::install(&log);
    #[cfg(target_env = "ohos")]
    ark_platform::install_network_hooks();

    let mut builder = Builder::new_multi_thread();
    builder
        .enable_all()
        .thread_name("arkclash-worker")
        .thread_keep_alive(Duration::from_secs(3))
        .worker_threads(std::thread::available_parallelism().map_or(1, |count| count.get().min(4)));
    #[cfg(target_env = "ohos")]
    builder.on_thread_park(memory::on_park).on_thread_stop(|| {
        // 阻塞线程池承载 YAML 解析、Geo 更新等大块分配；线程空闲退出前主动归还 tcache。
        ark_platform::release_memory();
    });
    let runtime = builder.build().map_err(|_| "runtime unavailable")?;
    let (binding, commands) = bridge::Binding::open();
    #[cfg(target_env = "ohos")]
    let hilog = crate::hilog::Sink::start(&runtime);
    let server = runtime.block_on(Server::start_with_log(options, commands, log))?;
    let session = Arc::new(Session {
        engine: server.engine.clone(),
        handle: runtime.handle().clone(),
        calls: RwLock::new(()),
        closing: CancellationToken::new(),
        memory: memory::Reclaimer::default(),
    });
    session.memory.schedule(&session.handle);
    *owner = Some(Boot {
        binding,
        server,
        #[cfg(target_env = "ohos")]
        hilog,
        runtime,
        _reporter: reporter,
    });
    LIVE.store(Some(session));
    Ok(())
}

pub(super) fn stop() -> Result<(), String> {
    let mut owner = OWNER.lock();
    let Some(boot) = owner.take() else {
        return STOPPED.load().cleanup();
    };
    let session = LIVE.load_full().unwrap();
    // 先结束长下载，再等已进入的同步事务退出。新的调用只会被拒绝，不会排队进入下个 boot。
    session.closing.cancel();
    drop(boot.binding);
    let drained = session.calls.write();
    let result = guarded(
        AssertUnwindSafe(|| boot.runtime.block_on(boot.server.stop())),
        || Err("core_panic".into()),
    );
    STOPPED.store(Arc::new(Stopped {
        status: session.engine.view().status.clone(),
        failure: result.as_ref().err().cloned(),
    }));
    #[cfg(target_env = "ohos")]
    ark_platform::set_tun_subnets(None, None);
    LIVE.store(None);
    drop(drained);
    drop(session);
    drop(boot.server);
    #[cfg(target_env = "ohos")]
    boot.hilog.finish(&boot.runtime);
    // Runtime 的析构等待阻塞池退出，不能在此之前放行下一次启动。
    drop(boot.runtime);
    memory::release_allocator();
    result
}

pub(super) fn with_status<T>(read: impl FnOnce(&Status) -> T) -> T {
    if let Some(session) = LIVE.load().as_ref() {
        read(&session.engine.view().status)
    } else {
        read(&STOPPED.load().status)
    }
}

pub(super) fn emit(event: &str) {
    if let Some(session) = LIVE.load().as_ref() {
        session.engine.events.emit_raw(event.to_owned());
    }
}

#[cfg(target_env = "ohos")]
pub(super) fn routes_enabled() -> bool {
    use mahoro_common::constant::LogLevel;
    LIVE.load().as_ref().is_some_and(|session| {
        matches!(
            session.engine.view().raw.log_level,
            LogLevel::Info | LogLevel::Debug
        )
    })
}

impl Session {
    fn enter<T>(&self, call: impl FnOnce() -> T) -> Option<T> {
        let _permit = self.calls.try_read()?;
        if self.closing.is_cancelled() {
            return None;
        }
        Some(call())
    }

    fn transaction<T>(&self, future: impl Future<Output = Result<T, String>>) -> Result<T, String> {
        self.enter(|| self.handle.block_on(future))
            .ok_or_else(|| Error::Canceled.to_string())?
    }
}

fn running() -> Result<Arc<Session>, String> {
    LIVE.load_full()
        .ok_or_else(|| Error::NotRunning.to_string())
}

pub(super) fn attach(
    fd: i32,
    network: TunNetworkOptions,
    boot: &str,
    profile: &str,
    revision: u64,
) -> Result<(), String> {
    let session = running()?;
    #[cfg(target_env = "ohos")]
    let subnets = network.resolved_subnets()?;
    #[cfg(target_env = "ohos")]
    ark_platform::set_tun_subnets(Some(subnets.ipv4), subnets.ipv6);
    let result = session.transaction(
        session
            .engine
            .attach_tun(fd, network, boot, profile, revision),
    );
    #[cfg(target_env = "ohos")]
    if result.is_err() && !session.engine.view().status.tun_attached {
        ark_platform::set_tun_subnets(None, None);
    }
    result
}

pub(super) fn detach() -> Result<(), String> {
    // 启动失败后扩展同样会走 detach、发布 stopped、stop、读取快照的清理流程。
    let Some(session) = LIVE.load_full() else {
        #[cfg(target_env = "ohos")]
        ark_platform::set_tun_subnets(None, None);
        return STOPPED.load().cleanup();
    };
    session.transaction(session.engine.detach_tun())?;
    #[cfg(target_env = "ohos")]
    ark_platform::set_tun_subnets(None, None);
    session.memory.schedule(&session.handle);
    Ok(())
}

pub(super) fn update_vpn_state(intent: &str, forward: &str, created: bool) -> Result<(), String> {
    if let Some(session) = LIVE.load_full() {
        return session.transaction(session.engine.update_vpn_state(intent, forward, created));
    }
    let owner = OWNER.lock();
    if owner.is_some() {
        return Err(Error::Canceled.to_string());
    }
    if !matches!(intent, "started" | "stopped") {
        return Err("invalid_vpn_intent".into());
    }
    if !matches!(
        forward,
        "stopped" | "preparing" | "running" | "paused" | "interrupted" | "failed"
    ) {
        return Err("invalid_vpn_forward".into());
    }
    let mut stopped = (*STOPPED.load_full()).clone();
    let status = &mut stopped.status;
    let inconsistent = matches!(forward, "running" | "preparing" | "interrupted")
        || (forward == "stopped" && (created || status.tun_attached || status.listeners_open))
        || stopped.failure.is_some();
    status.vpn_created = created;
    status.intent = intent.into();
    status.revision += 1;
    let next = if inconsistent { "failed" } else { forward };
    if status.forward != next {
        status.forward = next.into();
        status.forward_revision = status.revision;
    }
    STOPPED.store(Arc::new(stopped));
    if inconsistent && forward != "failed" {
        return Err("vpn_resources_inconsistent".into());
    }
    Ok(())
}

pub(super) fn reload(path: &str, profile: &str, expected: Option<&str>) -> Result<(), String> {
    let session = running()?;
    session.transaction(session.engine.reload(path, profile, expected))?;
    session.memory.schedule(&session.handle);
    Ok(())
}

pub(super) fn prefetch(path: &str) -> Result<usize, String> {
    let session = running()?;
    let count = session.transaction(async {
        session
            .closing
            .run_until_cancelled(ark_api::prefetch(&session.engine, path))
            .await
            .ok_or_else(|| Error::Canceled.to_string())?
    })?;
    if count > 0 {
        session.memory.schedule(&session.handle);
    }
    Ok(count)
}

pub(super) fn fetch(request: Request) -> FetchResult {
    let Some(session) = LIVE.load_full() else {
        return Error::NotRunning.into();
    };
    session
        .enter(|| {
            session.handle.block_on(
                session
                    .closing
                    .run_until_cancelled(ark_api::fetch(Some(&session.engine), request)),
            )
        })
        .flatten()
        .unwrap_or_else(|| Error::Canceled.into())
}

pub(super) fn reclaim(level: i32) -> bool {
    LIVE.load_full().is_some_and(|session| {
        session
            .enter(|| {
                session.memory.pressure(
                    &session.engine,
                    &session.handle,
                    &session.closing,
                    MemoryPressure::from_raw(level),
                )
            })
            .unwrap_or(false)
    })
}

#[cfg(all(test, not(target_env = "ohos")))]
pub(super) fn local_addr() -> std::net::SocketAddr {
    OWNER.lock().as_ref().unwrap().server.local_addr()
}
