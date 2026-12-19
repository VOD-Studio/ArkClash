use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use ark_engine::Engine;
use parking_lot::Mutex;
use tokio::runtime::Handle;

#[derive(Default)]
pub(super) struct Reclaimer {
    last_pressure: Mutex<Option<Instant>>,
    scheduled: Arc<AtomicBool>,
}

impl Reclaimer {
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

    pub fn pressure(&self, engine: &Engine) -> bool {
        let Some(mut last) = self.last_pressure.try_lock() else {
            return false;
        };
        if last.is_some_and(|time| time.elapsed() < Duration::from_secs(10)) {
            return false;
        }
        // 只释放回答缓存；FakeIP 映射和已建立的上游连接仍属于活跃配置。
        engine.view().tunnel.resolver().flush_cache();
        release_allocator();
        *last = Some(Instant::now());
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
