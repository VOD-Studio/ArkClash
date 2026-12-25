use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use ark_engine::{
    Engine, MemoryPressure, apply_io_pool_pressure, apply_memory_pressure, restore_io_pool_budget,
    restore_memory_budgets, trim_tun_pool,
};
use mahoro_common::buffer_pool::PoolBudget;
use parking_lot::Mutex;
use tokio::runtime::Handle;
use tokio::task::AbortHandle;
use tokio_util::sync::CancellationToken;

const COOLDOWN: Duration = Duration::from_secs(10);
// 鸿蒙不发内存恢复通知；压力静默 60 秒后一次性恢复限额，不设周期轮询。
const RESTORE_DELAY: Duration = Duration::from_secs(60);

#[derive(Default)]
struct PressureState {
    last: Option<(Instant, MemoryPressure)>,
    generation: u64,
    restore: Option<AbortHandle>,
    io_pool: PoolBudget,
}

pub(super) struct Reclaimer {
    state: Arc<Mutex<PressureState>>,
    scheduled: Arc<AtomicBool>,
    restore_delay: Duration,
}

impl Default for Reclaimer {
    fn default() -> Self {
        Self::with_restore_delay(RESTORE_DELAY)
    }
}

impl Drop for Reclaimer {
    fn drop(&mut self) {
        if let Some(task) = self.state.lock().restore.take() {
            task.abort();
        }
    }
}

impl Reclaimer {
    fn with_restore_delay(restore_delay: Duration) -> Self {
        Self {
            state: Arc::new(Mutex::new(PressureState::default())),
            scheduled: Arc::new(AtomicBool::new(false)),
            restore_delay,
        }
    }

    // 大配置的解析、替换和预下载可能连续发生，只安排一次延后回收；不驱逐有效 DNS 应答。
    pub fn schedule(&self, handle: &Handle) {
        if self.scheduled.swap(true, Ordering::Relaxed) {
            return;
        }
        let scheduled = self.scheduled.clone();
        handle.spawn(async move {
            tokio::time::sleep(Duration::from_secs(2)).await;
            release_allocator();
            scheduled.store(false, Ordering::Relaxed);
        });
    }

    pub fn pressure(
        &self,
        engine: &Engine,
        handle: &Handle,
        closing: &CancellationToken,
        level: MemoryPressure,
    ) -> bool {
        let Some(mut state) = self.state.try_lock() else {
            return false;
        };
        // 同级或更低等级在冷却窗口内防抖；压力升级（如 Idle→Low、Low→Critical）立即放行。
        if let Some((time, prev)) = state.last
            && time.elapsed() < COOLDOWN
            && level <= prev
        {
            return false;
        }
        if let Some(pool) = engine.tun_buffer_pool() {
            trim_tun_pool(&pool, level);
        }
        if level != MemoryPressure::Idle {
            state.generation = state.generation.wrapping_add(1);
            let generation = state.generation;
            if let Some(previous) = state.restore.take() {
                previous.abort();
            }
            let tunnel = engine.view().tunnel.clone();
            apply_memory_pressure(&tunnel, level);
            apply_io_pool_pressure(&mut state.io_pool, level);
            let weak_tunnel = Arc::downgrade(&tunnel);
            let weak_state = Arc::downgrade(&self.state);
            let token = closing.clone();
            let delay = self.restore_delay;
            let task = handle.spawn(async move {
                tokio::select! {
                    () = token.cancelled() => return,
                    () = tokio::time::sleep(delay) => {}
                }
                let (Some(state_lock), Some(tunnel)) =
                    (weak_state.upgrade(), weak_tunnel.upgrade())
                else {
                    return;
                };
                let mut guard = state_lock.lock();
                if guard.generation == generation && !token.is_cancelled() {
                    restore_memory_budgets(&tunnel);
                    restore_io_pool_budget(&mut guard.io_pool);
                    guard.restore = None;
                }
            });
            state.restore = Some(task.abort_handle());
        }
        release_allocator();
        state.last = Some((Instant::now(), level));
        true
    }
}

#[cfg(target_env = "ohos")]
static GENERATION: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

#[cfg(target_env = "ohos")]
pub(super) fn on_park() {
    // OHOS 的 mallopt 只处理调用线程的缓存。在各 worker 下次空闲时归还，不定时唤醒线程。
    thread_local! {
        static LAST: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
    }
    let current = GENERATION.load(Ordering::Relaxed);
    if LAST.replace(current) != current {
        ark_platform::release_memory();
    }
}

pub(super) fn release_allocator() {
    #[cfg(target_env = "ohos")]
    {
        GENERATION.fetch_add(1, Ordering::Relaxed);
        on_park();
    }
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    {
        // SAFETY: glibc 在内部同步堆访问，参数为保留字节数，不接管任何内存。
        unsafe { libc::malloc_trim(0) };
    }
}

#[cfg(all(test, not(target_env = "ohos")))]
mod tests {
    use std::fs;

    use ark_config::options::StartOptions;
    use tokio::runtime::Builder;

    use super::*;

    fn test_engine() -> (
        tempfile::TempDir,
        crate::bridge::Binding,
        tokio::runtime::Runtime,
        Arc<Engine>,
    ) {
        let home = tempfile::tempdir().unwrap();
        fs::create_dir(home.path().join("profiles")).unwrap();
        let runtime = Builder::new_multi_thread()
            .enable_all()
            .worker_threads(2)
            .build()
            .unwrap();
        let (binding, commands) = crate::bridge::Binding::open();
        let options = StartOptions {
            home_dir: home.path().to_path_buf(),
            controller: "127.0.0.1:0".into(),
            secret: "memory-test".into(),
            mode: "rule".into(),
            ..StartOptions::default()
        };
        let engine = runtime.block_on(Engine::start(options, commands)).unwrap();
        (home, binding, runtime, engine)
    }

    #[test]
    fn reclaimer_escalates_and_restores_once_after_quiet_window() {
        let (_home, _binding, runtime, engine) = test_engine();
        let handle = runtime.handle();
        let closing = CancellationToken::new();
        let reclaimer = Reclaimer::with_restore_delay(Duration::from_millis(40));
        let initial_dns = engine.view().tunnel.resolver().response_cache_budget();

        // Idle 不改变缓存预算，但会对重复 Idle 防抖。
        assert!(reclaimer.pressure(&engine, handle, &closing, MemoryPressure::Idle));
        assert!(!reclaimer.pressure(&engine, handle, &closing, MemoryPressure::Idle));
        assert_eq!(
            engine.view().tunnel.resolver().response_cache_budget(),
            initial_dns
        );

        // 冷却期内升级到 Low 立即生效，缩小缓存预算并安排一次性恢复。
        assert!(reclaimer.pressure(&engine, handle, &closing, MemoryPressure::Low));
        assert!(!reclaimer.pressure(&engine, handle, &closing, MemoryPressure::Low));
        assert_eq!(
            engine.view().tunnel.resolver().response_cache_budget(),
            initial_dns / 2
        );

        // 冷却期内再升级到 Critical 立即生效并替换恢复任务，随后降级请求被防抖拦截。
        assert!(reclaimer.pressure(&engine, handle, &closing, MemoryPressure::Critical));
        assert!(!reclaimer.pressure(&engine, handle, &closing, MemoryPressure::Low));
        assert_eq!(
            engine.view().tunnel.resolver().response_cache_budget(),
            initial_dns / 4
        );

        // 静默窗口结束后自动恢复原始预算，且不留存后台任务。
        std::thread::sleep(Duration::from_millis(120));
        assert_eq!(
            engine.view().tunnel.resolver().response_cache_budget(),
            initial_dns
        );
        assert!(reclaimer.state.lock().restore.is_none());
    }

    #[test]
    fn reclaimer_cancels_pending_restore_when_session_closes() {
        let (_home, _binding, runtime, engine) = test_engine();
        let handle = runtime.handle();
        let closing = CancellationToken::new();
        let reclaimer = Reclaimer::with_restore_delay(Duration::from_millis(40));
        let initial_dns = engine.view().tunnel.resolver().response_cache_budget();

        assert!(reclaimer.pressure(&engine, handle, &closing, MemoryPressure::Low));
        assert_eq!(
            engine.view().tunnel.resolver().response_cache_budget(),
            initial_dns / 2
        );

        closing.cancel();
        std::thread::sleep(Duration::from_millis(100));
        // 会话取消后恢复任务直接退出，不再触碰已关闭的隧道。
        assert_eq!(
            engine.view().tunnel.resolver().response_cache_budget(),
            initial_dns / 2
        );
    }
}
