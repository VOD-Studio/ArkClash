//! 按系统内存压力等级收缩和恢复内核可选缓存，不中断活跃转发连接。

use std::num::NonZeroUsize;

use mahoro_common::buffer_pool::PoolBudget;
use mahoro_core::tunnel::Tunnel;
use serde::Serialize;

use crate::tun::BufferPool;

// Idle 仅收缩用户态协议栈的空闲块缓存（约 448 KiB），不改变池子长期上限，也不驱逐 DNS/抓包。
const TUN_POOL_IDLE_KEEP: [usize; 3] = [32, 8, 4];
const TUN_POOL_LOW_KEEP: [usize; 3] = [16, 4, 2];
const TUN_POOL_CRITICAL_KEEP: [usize; 3] = [0, 0, 0];
// 与 third_party/mahoro/vendor/tcpip/src/buffer.rs 的 CLASSES 三档规格一致。
const TUN_POOL_BLOCK_BYTES: [u64; 3] = [2 * 1024, 16 * 1024, 64 * 1024];
const IO_POOL_LOW_MAX_BYTES: usize = 4 * 1024;
const IO_POOL_DEFAULT_MAX_BYTES: usize = 64 * 1024;

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CaptureMemoryStats {
    pub recording: bool,
    pub entries: usize,
    pub max_entries: usize,
    pub bytes: u64,
    pub max_bytes: u64,
    pub evicted: u64,
}

#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GeoMemoryStats {
    pub total_bytes: u64,
    pub geoip_bytes: u64,
    pub geosite_bytes: u64,
    pub mmdb_bytes: u64,
    pub asn_bytes: u64,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineMemoryModules {
    pub tun_attached: bool,
    pub tun_idle_bytes: u64,
    pub io_pool_max_bytes: u64,
    pub active_connections: usize,
    pub dns_cache_budget: usize,
    pub rule_count: usize,
    pub rule_provider_count: usize,
    pub rule_provider_rules: usize,
    pub proxy_count: usize,
    pub proxy_provider_count: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub capture: Option<CaptureMemoryStats>,
    pub diagnostics: ark_diagnostics::MemoryCounts,
    pub geo: GeoMemoryStats,
}

/// 宿主传入的内存压力等级，取值与 core/arkclash.h 的 ArkClashReclaimMemory(level) 一致。
#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub enum MemoryPressure {
    /// 预热或空闲收尾，仅归还分配器缓存，不驱逐 DNS 或抓包记录。
    Idle = 0,
    /// 低内存：收缩 DNS 回答缓存与 MITM 抓包预算至 1/2，保留热条目。
    Low = 1,
    /// 严重低内存：清空 DNS 回答缓存并暂停后台刷新，清空 MITM 抓包缓冲并暂禁积存。
    Critical = 2,
}

impl MemoryPressure {
    #[must_use]
    pub const fn from_raw(level: i32) -> Self {
        match level {
            ..=0 => Self::Idle,
            1 => Self::Low,
            2.. => Self::Critical,
        }
    }
}

/// 按压力等级收缩当前隧道的 DNS 回答缓存与 MITM 抓包预算；不改动 FakeIP、bootstrap 与活跃连接。
pub fn apply_memory_pressure(tunnel: &Tunnel, level: MemoryPressure) {
    match level {
        MemoryPressure::Idle => {}
        MemoryPressure::Low => {
            tunnel
                .resolver()
                .trim_response_caches(NonZeroUsize::new(2).unwrap(), false);
            if let Some(store) = tunnel.capture_store() {
                store.set_memory_budget(store.config().max_memory / 2, false);
            }
        }
        MemoryPressure::Critical => {
            tunnel.resolver().flush_answer_caches();
            tunnel
                .resolver()
                .trim_response_caches(NonZeroUsize::new(4).unwrap(), true);
            if let Some(store) = tunnel.capture_store() {
                // 不置 pressure_paused，避免与 UI 的录制开关冲突；0 字节上限即可清空并阻止压力期再积存。
                store.set_memory_budget(0, false);
            }
        }
    }
}

/// 压力窗口结束后恢复该隧道的 DNS 缓存容量与 MITM 抓包内存上限。
pub fn restore_memory_budgets(tunnel: &Tunnel) {
    tunnel
        .resolver()
        .trim_response_caches(NonZeroUsize::MIN, false);
    if let Some(store) = tunnel.capture_store() {
        store.set_memory_budget(store.config().max_memory, false);
    }
}

/// 按压力等级裁剪用户态 TUN 协议栈的空闲缓冲块，返回本次释放的字节数；不影响在途数据包。
pub fn trim_tun_pool(pool: &BufferPool, level: MemoryPressure) -> usize {
    let keep = match level {
        MemoryPressure::Idle => TUN_POOL_IDLE_KEEP,
        MemoryPressure::Low => TUN_POOL_LOW_KEEP,
        MemoryPressure::Critical => TUN_POOL_CRITICAL_KEEP,
    };
    pool.trim(keep)
}

/// 按压力等级收紧全局工作线程的临时 I/O 缓冲规格上限并立即释放超限空闲块。
pub fn apply_io_pool_pressure(budget: &mut PoolBudget, level: MemoryPressure) -> usize {
    match level {
        MemoryPressure::Idle => 0,
        MemoryPressure::Low => budget.set_max_bytes(IO_POOL_LOW_MAX_BYTES),
        MemoryPressure::Critical => budget.set_max_bytes(0),
    }
}

/// 压力窗口结束后恢复全局工作线程的临时 I/O 缓冲规格上限。
pub fn restore_io_pool_budget(budget: &mut PoolBudget) {
    budget.set_max_bytes(IO_POOL_DEFAULT_MAX_BYTES);
}

/// 计算用户态 TUN 协议栈缓冲池当前滞留的空闲块总字节数。
#[must_use]
pub fn tun_pool_idle_bytes(pool: &BufferPool) -> u64 {
    pool.free()
        .into_iter()
        .zip(TUN_POOL_BLOCK_BYTES)
        .fold(0u64, |total, (count, size)| {
            total.saturating_add((count as u64).saturating_mul(size))
        })
}

/// 当前工作线程临时 I/O 缓冲池允许保留的最大单块规格。
#[must_use]
pub fn io_pool_max_bytes() -> u64 {
    PoolBudget::max_bytes() as u64
}

/// 手动释放可回收的空闲网络缓冲（TUN 空闲块与工作线程 I/O 缓冲），不中断活跃连接也不清空用户抓包。
pub fn release_idle_buffers(pool: Option<&BufferPool>) -> u64 {
    let mut released = pool.map_or(0, |pool| {
        trim_tun_pool(pool, MemoryPressure::Critical) as u64
    });
    // 借一次性租约将各线程已注册的空闲 I/O 缓冲清零，随后 Drop 恢复原先限额。
    let mut budget = PoolBudget::default();
    released = released.saturating_add(budget.set_max_bytes(0) as u64);
    drop(budget);
    released
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use mahoro_core::config::parse_and_validate;
    use mahoro_core::stats::ConnectionManager;
    use mahoro_mitm::capture::{CaptureConfig, CaptureEntry, CaptureStore, CapturedBody};

    use super::*;

    fn tunnel_with_capture(max_memory: usize) -> (Arc<Tunnel>, Arc<CaptureStore>) {
        let config = parse_and_validate(b"mode: rule\nrules: ['MATCH,DIRECT']\n").unwrap();
        let tunnel =
            Tunnel::from_validated_config(&config, None, ConnectionManager::new()).unwrap();
        let store = Arc::new(CaptureStore::new(CaptureConfig {
            max_entries: 64,
            max_memory,
            max_body_size: max_memory,
            ..CaptureConfig::default()
        }));
        tunnel.set_capture_store(Some(Arc::clone(&store)));
        (tunnel, store)
    }

    fn insert_payload(store: &CaptureStore, bytes: usize) -> Option<u64> {
        let entry = CaptureEntry {
            host: "example.com".into(),
            port: 443,
            original_url: "https://example.com/".into(),
            response_body: CapturedBody {
                data: vec![b'a'; bytes].into(),
                total_bytes: bytes as u64,
                content_type: Some("text/plain".into()),
                ..CapturedBody::default()
            },
            ..CaptureEntry::default()
        };
        store.insert(entry)
    }

    #[test]
    fn memory_pressure_levels_clamp_out_of_range_inputs() {
        assert_eq!(MemoryPressure::from_raw(-5), MemoryPressure::Idle);
        assert_eq!(MemoryPressure::from_raw(0), MemoryPressure::Idle);
        assert_eq!(MemoryPressure::from_raw(1), MemoryPressure::Low);
        assert_eq!(MemoryPressure::from_raw(2), MemoryPressure::Critical);
        assert_eq!(MemoryPressure::from_raw(99), MemoryPressure::Critical);
    }

    #[test]
    fn graded_pressure_trims_and_restores_dns_and_capture_budgets() {
        let max_memory = 128 * 1024;
        let (tunnel, store) = tunnel_with_capture(max_memory);
        let initial_dns_budget = tunnel.resolver().response_cache_budget();
        assert!(initial_dns_budget >= 4);

        for _ in 0..4 {
            assert!(insert_payload(&store, 24 * 1024).is_some());
        }
        let filled = store.state();
        assert_eq!(filled.entry_count, 4);
        assert!(filled.memory_bytes > max_memory / 2);

        // Idle 不得驱逐抓包条目或缩小缓存预算。
        apply_memory_pressure(&tunnel, MemoryPressure::Idle);
        assert_eq!(store.state().entry_count, 4);
        assert_eq!(store.state().max_memory, max_memory);
        assert_eq!(
            tunnel.resolver().response_cache_budget(),
            initial_dns_budget
        );

        // Low 收缩至一半并淘汰最旧条目，仍保持录制状态。
        apply_memory_pressure(&tunnel, MemoryPressure::Low);
        let low = store.state();
        assert!(low.recording);
        assert_eq!(low.max_memory, max_memory / 2);
        assert!(low.memory_bytes <= max_memory / 2);
        assert!(low.entry_count > 0 && low.entry_count < 4);
        assert_eq!(
            tunnel.resolver().response_cache_budget(),
            initial_dns_budget / 2
        );

        // Critical 立即释放全部抓包并阻止继续积存，但用户开关仍可操作。
        apply_memory_pressure(&tunnel, MemoryPressure::Critical);
        let critical = store.state();
        assert!(critical.recording);
        assert_eq!(critical.max_memory, 0);
        assert_eq!(critical.entry_count, 0);
        assert_eq!(critical.memory_bytes, 0);
        assert!(insert_payload(&store, 1024).is_none());
        assert_eq!(
            tunnel.resolver().response_cache_budget(),
            initial_dns_budget / 4
        );

        // 压力期结束后恢复原始限额，新抓包重新生效。
        restore_memory_budgets(&tunnel);
        let restored = store.state();
        assert_eq!(restored.max_memory, max_memory);
        assert_eq!(
            tunnel.resolver().response_cache_budget(),
            initial_dns_budget
        );
        assert!(insert_payload(&store, 4 * 1024).is_some());
        assert_eq!(store.state().entry_count, 1);
    }

    #[test]
    fn tun_pool_trimming_scales_with_pressure_without_touching_live_blocks() {
        let pool = BufferPool::keeping([128, 32, 16]);
        let live = {
            let mut block = pool.whole(2048);
            block.put(b"hello");
            block.freeze().0
        };
        let fill = |count: usize, size: usize| {
            let blocks: Vec<_> = (0..count).map(|_| pool.whole(size).freeze().0).collect();
            drop(blocks);
        };
        fill(64, 2048);
        fill(20, 16_384);
        fill(10, 65_536);
        assert_eq!(pool.free(), [64, 20, 10]);
        assert_eq!(
            tun_pool_idle_bytes(&pool),
            64 * 2048 + 20 * 16_384 + 10 * 65_536
        );

        assert!(trim_tun_pool(&pool, MemoryPressure::Idle) > 0);
        assert_eq!(pool.free(), TUN_POOL_IDLE_KEEP);

        assert!(trim_tun_pool(&pool, MemoryPressure::Low) > 0);
        assert_eq!(pool.free(), TUN_POOL_LOW_KEEP);

        assert!(trim_tun_pool(&pool, MemoryPressure::Critical) > 0);
        assert_eq!(pool.free(), TUN_POOL_CRITICAL_KEEP);
        assert_eq!(tun_pool_idle_bytes(&pool), 0);

        // 在途数据包仍可正常读取并在释放后回收到缓冲池。
        assert_eq!(&live[..], b"hello");
        drop(live);
        assert_eq!(pool.free(), [1, 0, 0]);
        assert_eq!(release_idle_buffers(Some(&pool)), 2048);
        assert_eq!(pool.free(), [0, 0, 0]);
    }

    #[test]
    fn io_pool_budget_shrinks_under_pressure_and_restores_default_cap() {
        let mut budget = PoolBudget::default();
        assert_eq!(apply_io_pool_pressure(&mut budget, MemoryPressure::Idle), 0);
        assert_eq!(PoolBudget::max_bytes(), IO_POOL_DEFAULT_MAX_BYTES);

        // 预热一个 16 KiB 空闲缓冲，验证 Low 压力立即丢弃超限槽位。
        drop(mahoro_common::buffer_pool::PooledBuffer::new(16 * 1024));
        assert!(apply_io_pool_pressure(&mut budget, MemoryPressure::Low) >= 16 * 1024);
        assert_eq!(PoolBudget::max_bytes(), IO_POOL_LOW_MAX_BYTES);

        drop(mahoro_common::buffer_pool::PooledBuffer::new(4 * 1024));
        assert!(apply_io_pool_pressure(&mut budget, MemoryPressure::Critical) >= 4 * 1024);
        assert_eq!(PoolBudget::max_bytes(), 0);

        restore_io_pool_budget(&mut budget);
        assert_eq!(PoolBudget::max_bytes(), IO_POOL_DEFAULT_MAX_BYTES);
    }
}
