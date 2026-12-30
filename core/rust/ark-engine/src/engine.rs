use std::fs::{File, OpenOptions};
use std::os::unix::fs::OpenOptionsExt;
use std::sync::{Arc, OnceLock, Weak};
use std::time::{Duration, Instant};

use arc_swap::{ArcSwap, ArcSwapOption};
use ark_backup_core::store;
use ark_config::{compose, options::StartOptions};
use ark_ctrl::{ApiError, Commands, EventBus};
use ark_diagnostics::events::{EventFields, EventLog, StartupStages};
use ark_geo::{Manager, Outcome};
use http::StatusCode;
use mahoro_common::constant::LogLevel;
use mahoro_core::{
    cache::{CacheError, CacheStore},
    logging::emit_log,
    script::MitmAssetPolicy,
    stats::ConnectionManager,
    tunnel::{ForwardingPause, Tunnel},
};
use mahoro_inbound::{CurrentTunnel, embed::Listeners};
use tokio::{
    sync::Mutex,
    task::{JoinHandle, spawn_blocking},
    time::{self, MissedTickBehavior},
};
use tokio_util::{sync::CancellationToken, task::AbortOnDropHandle};

use crate::{
    CaptureMemoryStats, EngineMemoryModules, GeoMemoryStats, Status, View,
    controller::Panel,
    io_pool_max_bytes,
    mitm::{MitmHost, MitmSpec},
    proxies::Proxies,
    release_idle_buffers,
    tun::{BufferPool, Tun},
    tun_pool_idle_bytes,
};

// UI 的就绪期限是 30 秒，保留时间给宿主交接、失败清理和错误回传。
const STARTUP_ASSET_BUDGET: Duration = Duration::from_secs(20);

fn open_cache(path: &std::path::Path) -> Result<(CacheStore, Duration), &'static str> {
    let start = Instant::now();
    match CacheStore::open_without_selections(path) {
        Ok(cache) => Ok((cache, start.elapsed())),
        Err(CacheError::Corrupt(_))
            if std::fs::symlink_metadata(path).is_ok_and(|meta| meta.is_file()) =>
        {
            // open_without_selections 不自动替换坏库；确认是常规文件损坏时隔离备份后重建，
            // 避免异常断电造成 mahoro.redb 损坏后每次启动永久卡在 cache_open_failed。
            let backup = path.with_added_extension("corrupt");
            std::fs::rename(path, &backup).map_err(|_| "cache_open_failed")?;
            emit_log(
                LogLevel::Warning,
                "[ArkClash] recreated corrupted cache database",
                "[ArkClash] recreated corrupted cache database",
            );
            let cache =
                CacheStore::open_without_selections(path).map_err(|_| "cache_open_failed")?;
            Ok((cache, start.elapsed()))
        }
        Err(_) => Err("cache_open_failed"),
    }
}

fn measure(fields: &mut EventFields, name: &'static str, duration: Duration) {
    fields
        .values
        .insert(name, (duration.as_millis() as u64).into());
}

pub struct Engine {
    pub commands: Arc<Commands>,
    pub events: EventBus,
    pub diagnostics: ark_diagnostics::Hub,
    pub providers: ark_providers::Hub,
    pub geo: Arc<Manager>,
    pub usage: ark_usage::Recorder,
    pub proxies: Proxies,
    pub shutdown: CancellationToken,
    pub(crate) latest: Arc<ArcSwap<View>>,
    // 与 Resources 共享无锁句柄，使内存压力回收不必竞争 lifecycle 互斥锁。
    pub(crate) tun_pool: Arc<ArcSwapOption<BufferPool>>,
    rule_count_cache: parking_lot::Mutex<Option<(String, u64, usize)>>,
    pub(crate) lifecycle: Mutex<Resources>,
    pub(crate) rule_set_lock: Mutex<()>,
    pub(crate) log: EventLog,
}

pub(crate) struct Resources {
    pub(crate) pause: Option<ForwardingPause>,
    pub(crate) tun: Option<Tun>,
    pub(crate) tun_pool: Arc<ArcSwapOption<BufferPool>>,
    pub(crate) listeners: Option<Listeners>,
    pub(crate) panel: Option<Panel>,
    pub(crate) traffic: Option<AbortOnDropHandle<()>>,
    pub(crate) routes: Option<JoinHandle<()>>,
    pub(crate) mitm: MitmHost,
    pub(crate) failure: Option<String>,
}

// 热重载复用同一个统计管理器。tick 会清空当前秒的计数，不能让每个 /traffic 订阅各自调用。
fn sample_traffic(
    stats: Arc<ConnectionManager>,
    shutdown: CancellationToken,
) -> AbortOnDropHandle<()> {
    let second = Duration::from_secs(1);
    let mut ticks = time::interval_at(time::Instant::now() + second, second);
    ticks.set_missed_tick_behavior(MissedTickBehavior::Skip);
    AbortOnDropHandle::new(tokio::spawn(async move {
        loop {
            tokio::select! {
                biased;
                _ = shutdown.cancelled() => break,
                _ = ticks.tick() => { stats.tick(); }
            }
        }
    }))
}

impl Engine {
    pub fn view(&self) -> Arc<View> {
        self.latest.load_full()
    }

    pub fn tun_buffer_pool(&self) -> Option<Arc<BufferPool>> {
        self.tun_pool.load_full()
    }

    pub fn release_idle_memory(&self) -> u64 {
        release_idle_buffers(self.tun_buffer_pool().as_deref())
    }

    /// 汇总当前内核各子系统的内存与容量快照，仅供内存详情页按需调用。
    pub fn memory_modules(&self) -> EngineMemoryModules {
        let view = self.view();
        let tunnel = &view.tunnel;
        let tun_pool = self.tun_buffer_pool();
        let tun_idle_bytes = tun_pool.as_deref().map_or(0, tun_pool_idle_bytes);
        let rule_count = {
            let mut cache = self.rule_count_cache.lock();
            if let Some((boot_id, revision, count)) = cache.as_ref()
                && boot_id == &view.status.boot_id
                && *revision == view.status.revision
            {
                *count
            } else {
                let count = tunnel.rules_info().len();
                *cache = Some((view.status.boot_id.clone(), view.status.revision, count));
                count
            }
        };
        let (rule_provider_count, rule_provider_rules, proxy_provider_count) =
            match self.providers.snapshot() {
                Ok(snapshot) => {
                    let mut rule_providers = 0usize;
                    let mut rule_entries = 0usize;
                    let mut proxy_providers = 0usize;
                    for item in &snapshot.items {
                        match item.kind {
                            ark_providers::Kind::Rule => {
                                rule_providers += 1;
                                rule_entries = rule_entries.saturating_add(item.count);
                            }
                            ark_providers::Kind::Proxy => {
                                proxy_providers += 1;
                            }
                        }
                    }
                    (rule_providers, rule_entries, proxy_providers)
                }
                Err(_) => (
                    tunnel.rule_providers().len(),
                    0,
                    tunnel.proxy_providers().len(),
                ),
            };
        let capture = tunnel.capture_store().map(|store| {
            let state = store.state();
            CaptureMemoryStats {
                recording: state.recording,
                entries: state.entry_count,
                max_entries: state.max_entries,
                bytes: state.memory_bytes as u64,
                max_bytes: state.max_memory as u64,
                evicted: state.evicted_count,
            }
        });
        let geo = match self.geo.current() {
            Ok(snapshot) => {
                let size_of = |id: ark_geo::ResourceId| {
                    let item = snapshot.item(id);
                    if item.exists { item.size } else { 0 }
                };
                let geoip_bytes = size_of(ark_geo::ResourceId::GeoIp);
                let geosite_bytes = size_of(ark_geo::ResourceId::GeoSite);
                let mmdb_bytes = size_of(ark_geo::ResourceId::Mmdb);
                let asn_bytes = size_of(ark_geo::ResourceId::Asn);
                GeoMemoryStats {
                    total_bytes: geoip_bytes
                        .saturating_add(geosite_bytes)
                        .saturating_add(mmdb_bytes)
                        .saturating_add(asn_bytes),
                    geoip_bytes,
                    geosite_bytes,
                    mmdb_bytes,
                    asn_bytes,
                }
            }
            Err(_) => GeoMemoryStats::default(),
        };
        EngineMemoryModules {
            tun_attached: view.status.tun_attached || tun_pool.is_some(),
            tun_idle_bytes,
            io_pool_max_bytes: io_pool_max_bytes(),
            active_connections: tunnel.stats().len(),
            dns_cache_budget: tunnel.resolver().response_cache_budget(),
            rule_count,
            rule_provider_count,
            rule_provider_rules,
            proxy_count: tunnel.proxies_snapshot().len(),
            proxy_provider_count,
            capture,
            diagnostics: self.diagnostics.memory_counts(),
            geo,
        }
    }

    pub fn snapshot_reader(&self) -> Arc<ArcSwap<View>> {
        self.latest.clone()
    }

    pub(crate) fn current(&self) -> CurrentTunnel {
        let latest = self.snapshot_reader();
        Arc::new(move || latest.load().tunnel.clone())
    }

    pub async fn start(opts: StartOptions, commands: Arc<Commands>) -> Result<Arc<Self>, String> {
        Self::start_with_log(opts, commands, EventLog::new()).await
    }

    pub async fn start_with_log(
        opts: StartOptions,
        commands: Arc<Commands>,
        log: EventLog,
    ) -> Result<Arc<Self>, String> {
        log.bind(&opts.home_dir, &opts.trace).await;
        let start = Instant::now();
        log.record(
            LogLevel::Info,
            "core_start_begin",
            EventFields {
                values: [("profile", (!opts.profile.is_empty()).into())].into(),
                ..Default::default()
            },
        )
        .await;
        let warnings = log.capture_warnings("core_start_log");
        let mut stages = StartupStages::new(&log);
        let mut fields = EventFields::default();
        let result = Box::pin(Self::boot(
            opts,
            commands,
            log.clone(),
            &mut stages,
            &mut fields,
        ))
        .await;
        stages.finish(result.is_ok()).await;
        warnings.finish().await;
        fields.duration = start.elapsed();
        let (level, event) = match &result {
            Ok(_) => (LogLevel::Info, "core_started"),
            Err(error) => {
                fields.message.clone_from(error);
                (LogLevel::Error, "core_start_failed")
            }
        };
        log.record(level, event, fields).await;
        result
    }

    async fn boot(
        opts: StartOptions,
        commands: Arc<Commands>,
        log: EventLog,
        stages: &mut StartupStages<'_>,
        fields: &mut EventFields,
    ) -> Result<Arc<Self>, String> {
        if !opts.home_dir.is_absolute() {
            return Err("invalid home directory".into());
        }
        let deadline = time::Instant::now() + STARTUP_ASSET_BUDGET;
        let shutdown = CancellationToken::new();
        stages.enter("parse_config").await;
        // 只预开已有的 Mahoro 库。首次建库仍在配置校验之后，不触碰 Go 的 cache.db。
        let path = opts.home_dir.join("mahoro.redb");
        let opening = spawn_blocking(move || path.is_file().then(|| open_cache(&path)));
        let candidate = compose::load(opts, &shutdown).await;
        if candidate.is_ok() {
            stages.enter("apply_config").await;
        }
        // 配置错误也等预开任务结束，避免下次启动与遗留的数据库句柄争锁。
        let waiting = Instant::now();
        let opened = opening.await;
        let candidate = candidate.map_err(|e| e.to_string())?;
        let opened = opened.map_err(|_| "core_start_failed")?;
        let wait = waiting.elapsed();
        let (mut view, mitm_spec, timings) = spawn_blocking(move || {
            let compose::Candidate {
                options,
                mut config,
                baseline,
            } = candidate;
            let (cache, open, wait) = match opened {
                Some(result) => {
                    let (cache, elapsed) = result?;
                    (cache, elapsed, wait)
                }
                None => {
                    let (cache, elapsed) = open_cache(&options.home_dir.join("mahoro.redb"))?;
                    (cache, elapsed, wait + elapsed)
                }
            };
            let mut timings = EventFields::default();
            measure(&mut timings, "cache_open", open);
            measure(&mut timings, "cache_wait", wait);
            let mut phase = "tunnel";
            let mut since = Instant::now();
            let mut begin = |next: &'static str| {
                let now = Instant::now();
                measure(&mut timings, phase, now - since);
                phase = next;
                since = now;
            };
            let tunnel = Tunnel::from_validated_config_at_observed(
                &config,
                Some(Arc::new(cache)),
                ConnectionManager::new(),
                &options.home_dir,
                &mut begin,
            )
            .map_err(|_| "invalid_yaml")?;
            begin("selection");
            Proxies::restore(&tunnel, &options)?;
            measure(&mut timings, "selection", since.elapsed());
            let mitm_spec = MitmSpec::take_from(&mut config);
            crate::view::trim_runtime_raw(&mut config.raw);
            Ok::<_, &str>((
                View {
                    status: Status::started(),
                    options: Arc::new(options),
                    baseline: Arc::new(baseline),
                    tunnel,
                    raw: Arc::new(config.raw),
                    cancel: CancellationToken::new(),
                    forward_cancel: CancellationToken::new(),
                    revision_cancel: CancellationToken::new(),
                },
                mitm_spec,
                timings,
            ))
        })
        .await
        .map_err(|_| "core_start_failed")??;
        *fields = timings;
        view.status.profile.clone_from(&view.options.profile);
        let pause = view.tunnel.suspend_forwarding();
        pause.allow_internal();
        let owner: Arc<OnceLock<Weak<Self>>> = Arc::default();
        let commit = owner.clone();
        stages.enter("geo_manager").await;
        let geo = Manager::with_committer(
            &view.options.home_dir,
            &view.status.boot_id,
            view.options.geo.clone(),
            view.tunnel.clone(),
            view.raw.clone(),
            move |swap| {
                let Some(engine) = commit.get().and_then(Weak::upgrade) else {
                    return Err(ark_geo::Error::Canceled);
                };
                // Geo 在阻塞线程回调；交换和解析配置必须串行，等待下载不能占用引擎锁。
                let mut state = engine.lifecycle.blocking_lock();
                let result = swap()?;
                if result == Outcome::Updated {
                    engine.publish(&mut state, (*engine.view()).clone());
                }
                Ok(result)
            },
        )
        .await
        .map_err(|e| e.to_string())?;
        stages.enter("usage").await;
        let usage = ark_usage::Recorder::start(
            &view.options.home_dir,
            view.tunnel.stats().clone(),
            view.options.traffic_app_attribution,
            commands.clone(),
            view.options.general.traffic_statistics_enabled(),
        )
        .await
        .map_err(|_| "usage_io")?;
        let diagnostics = ark_diagnostics::Hub::with_observer(usage.observer());
        let traffic = sample_traffic(view.tunnel.stats().clone(), shutdown.clone());
        let latest = Arc::new(ArcSwap::from_pointee(view));
        let tun_pool = Arc::new(ArcSwapOption::empty());
        let this = Arc::new(Self {
            commands,
            shutdown,
            log,
            usage,
            latest,
            tun_pool: tun_pool.clone(),
            rule_count_cache: parking_lot::Mutex::new(None),
            diagnostics,
            geo: Arc::new(geo),
            events: EventBus::default(),
            providers: ark_providers::Hub::new(),
            proxies: Proxies::default(),
            rule_set_lock: Mutex::new(()),
            lifecycle: Mutex::new(Resources {
                pause: Some(pause),
                tun: None,
                tun_pool,
                listeners: None,
                panel: None,
                traffic: Some(traffic),
                routes: None,
                mitm: MitmHost::default(),
                failure: None,
            }),
        });
        let mut state = this.lifecycle.lock().await;
        let _ = owner.set(Arc::downgrade(&this));
        let view = this.view();
        stages.enter("diagnostics").await;
        this.activate_dns(&view);
        this.diagnostics
            .start(view.diagnostics(), &view.tunnel)
            .wait()
            .await;
        stages.enter("providers").await;
        view.tunnel.initialize_providers().await;
        if let Some(cache) = view.tunnel.cache() {
            fields
                .values
                .insert("rule_cache_hits", cache.rule_cache_hits().into());
        }
        let prepared_mitm = match crate::mitm::prepare_mitm(
            &view.options,
            &view.raw,
            &mitm_spec,
            state.mitm.current_ca(),
            MitmAssetPolicy::PreferCache { deadline },
            &view.tunnel,
            &view.tunnel,
            &this.shutdown,
            Some(stages),
        )
        .await
        {
            Ok(prepared) => prepared,
            Err(error) => {
                // 释放生命周期锁后再调用 stop，避免与退出清理争同一把锁。
                drop(state);
                stages.finish(false).await;
                let _ = this.stop().await;
                return Err(error);
            }
        };
        state.mitm.install(&view.tunnel, prepared_mitm, false);
        stages.enter("publish").await;
        this.refresh_panel(&mut state, &view).await;
        let view = this.publish(&mut state, (*view).clone());
        this.observe(&mut state, &view).await;
        drop(state);
        emit_log(
            LogLevel::Info,
            "[ArkClash] core started",
            "[ArkClash] core started",
        );
        Ok(this)
    }

    pub(crate) fn activate_dns(&self, view: &View) {
        let latest = Arc::downgrade(&self.latest);
        view.tunnel
            .set_dns_service(move || Some(latest.upgrade()?.load().tunnel.resolver().clone()));
        if let Some(cache) = view.tunnel.cache() {
            cache.set_fakeip_ranges(view.tunnel.resolver().persistent_fakeip_ranges());
        }
    }

    pub async fn portable_lock(&self, restore: bool) -> Result<File, ApiError> {
        let latest = self.snapshot_reader();
        spawn_blocking(move || {
            let home = latest.load().options.home_dir.clone();
            let changed = || ApiError::new(StatusCode::CONFLICT, "backup_changed");
            let file = OpenOptions::new()
                .create(true)
                .truncate(false)
                .write(true)
                .read(true)
                .mode(0o600)
                .custom_flags(libc::O_NOFOLLOW)
                .open(home.join(".profile-storage.lock"))
                .map_err(|_| changed())?;
            file.try_lock().map_err(|_| changed())?;
            let view = latest.load();
            if !view.status.running
                || view.options.home_dir != home
                || (!restore && view.options.store_generation != store::generation(&home))
            {
                return Err(changed());
            }
            Ok(file)
        })
        .await
        .map_err(|_| ApiError::new(StatusCode::SERVICE_UNAVAILABLE, "backup_io"))?
    }

    pub async fn apply_geo_settings(
        self: &Arc<Self>,
        boot_id: &str,
        revision: &str,
    ) -> Result<Arc<ark_geo::Snapshot>, ApiError> {
        let this = self.clone();
        let request = ark_geo::SettingsRequest {
            expected_boot_id: boot_id.into(),
            revision: revision.into(),
        };
        spawn_blocking(move || {
            let mut state = this.lifecycle.blocking_lock();
            let (settings, snapshot) = this.geo.apply_saved_settings(&request)?;
            let mut view = (*this.view()).clone();
            Arc::make_mut(&mut view.options).geo = settings;
            this.publish(&mut state, view);
            Ok(snapshot)
        })
        .await
        .map_err(|_| ark_geo::Error::Io)?
    }
}

pub(crate) async fn record(
    log: &EventLog,
    start: Instant,
    success: &'static str,
    failure: &'static str,
    error: Option<&String>,
) {
    let (level, name) = if error.is_some() {
        (LogLevel::Error, failure)
    } else {
        (LogLevel::Info, success)
    };
    log.record(
        level,
        name,
        EventFields {
            duration: start.elapsed(),
            message: error.cloned().unwrap_or_default(),
            ..Default::default()
        },
    )
    .await;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn open_cache_quarantines_corrupt_file_but_preserves_locked_and_non_file_paths() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("mahoro.redb");
        let backup = path.with_added_extension("corrupt");

        // 坏文件会被隔离到 .corrupt 并自动重建，二次损坏同样可自愈。
        std::fs::write(&path, b"not a valid redb file at all").unwrap();
        let (store, _) = open_cache(&path).expect("corrupt cache should recover");
        assert_eq!(
            std::fs::read(&backup).unwrap(),
            b"not a valid redb file at all"
        );
        drop(store);

        std::fs::write(&path, b"second corrupted database payload").unwrap();
        let (store, _) = open_cache(&path).expect("second corrupt cache should also recover");
        assert_eq!(
            std::fs::read(&backup).unwrap(),
            b"second corrupted database payload"
        );

        // 正在被占用的库不能被误判为损坏，也不得动原文件。
        assert_eq!(open_cache(&path).unwrap_err(), "cache_open_failed");
        assert!(path.is_file());
        drop(store);

        // 非常规文件（目录）不得被重命名或删除。
        let dir_path = dir.path().join("dir.redb");
        std::fs::create_dir(&dir_path).unwrap();
        assert_eq!(open_cache(&dir_path).unwrap_err(), "cache_open_failed");
        assert!(dir_path.is_dir());
    }
}
