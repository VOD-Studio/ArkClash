//! 嵌入式 MITM、明文 HTTP Engine、抓包与脚本/模块的事务性装配和生命周期管理。

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use ark_config::mitm::{check_script_path, check_validated_modules, resolve_module_rules};
use ark_config::options::StartOptions;
use ark_ctrl::ApiError;
use ark_diagnostics::events::StartupStages;
use http::StatusCode;
use mahoro_common::constant::LogLevel;
use mahoro_core::config::{
    DEFAULT_HTTP_ENGINE_MAX_BODY_SIZE, RawConfig, RawMitm, ValidatedCapture, ValidatedConfig,
    ValidatedHttpEngine, ValidatedMitm, ValidatedModule, ValidatedScriptRule, compile_mitm_rules,
    validate_capture, validate_http_engine, validate_mitm, validate_modules, validate_scripts,
};
use mahoro_core::logging::emit_log;
use mahoro_core::mitm::{
    CaptureInterceptor, CaptureStore, HttpEngineRuntime, MitmRules, MitmRuntime,
};
use mahoro_core::script::{
    LifecycleEvent, MitmAssetPolicy, ModuleRegistry, ModuleSummary, ScriptManager,
    resolve_modules_and_scripts,
};
use mahoro_core::tunnel::Tunnel;
use mahoro_mitm::ca::{
    DEFAULT_CA_CERT_FILENAME, DEFAULT_CA_KEY_FILENAME, P12Source, PemSource, RootCa, RootCaStore,
};
use mahoro_mitm::interceptor::{Interceptor, InterceptorChain, NoopInterceptor};
use mahoro_mitm::matcher::HostPortMatcher;
use tokio::task::spawn_blocking;
use tokio_util::sync::CancellationToken;

use crate::Engine;

const MODULE_LOAD: &str = "mitm_module_load_failed";
const MODULE_NOT_FOUND: &str = "mitm_module_not_found";
const MODULE_HTTP: &str = "mitm_module_http_failed";
const MODULE_NETWORK: &str = "mitm_module_network_failed";
const MODULE_COMPILE: &str = "mitm_module_compile_failed";

// Mahoro 用 Rust 的 {:?} 包裹名称和 URL，只解析引号后的原因，不能把名称或查询参数里的 404 当成状态码。
fn after_quoted_label(value: &str) -> Option<&str> {
    let mut chars = value.strip_prefix('"')?.chars();
    while let Some(ch) = chars.next() {
        match ch {
            '\\' => {
                chars.next()?;
            }
            '"' => return chars.as_str().strip_prefix(": "),
            _ => {}
        }
    }
    None
}

fn asset_error_code(reason: &str) -> &'static str {
    let Some(detail) = reason
        .strip_prefix("module ")
        .or_else(|| reason.strip_prefix("script "))
        .and_then(after_quoted_label)
    else {
        return MODULE_LOAD;
    };
    if let Some(cause) = detail.strip_prefix("fetch ").and_then(after_quoted_label) {
        if cause.starts_with("asset exceeds ") {
            return MODULE_LOAD;
        }
        return match cause
            .split_once(' ')
            .and_then(|(code, _)| StatusCode::from_bytes(code.as_bytes()).ok())
        {
            Some(StatusCode::NOT_FOUND) => MODULE_NOT_FOUND,
            Some(_) => MODULE_HTTP,
            None => MODULE_NETWORK,
        };
    }
    if detail == "module content is empty"
        || detail.starts_with("remote payload is not valid UTF-8:")
        || detail.starts_with("invalid Stash YAML override:")
        || detail == "Stash override root must be a YAML mapping"
        || detail.starts_with("scripts[")
    {
        return MODULE_COMPILE;
    }
    MODULE_LOAD
}

/// 控制器只返回稳定错误码，不把上游错误里的模块链接、脚本内容或本地路径传给界面。
pub(crate) fn apply_error_code(reason: &str) -> Option<&'static str> {
    if let Some(detail) = reason.strip_prefix("mitm_module_load_failed: ") {
        return Some(asset_error_code(detail));
    }
    [
        ark_config::mitm::INVALID_PATH,
        "mitm_ca_load_failed",
        "mitm_canceled",
        MODULE_LOAD,
        MODULE_NOT_FOUND,
        MODULE_HTTP,
        MODULE_NETWORK,
        MODULE_COMPILE,
    ]
    .into_iter()
    .find(|&code| code == reason)
}

/// 从已校验配置提取的 MITM 静态输入，在真正提交到新 Tunnel 之前不触发磁盘写入或网络请求。
pub(crate) struct MitmSpec {
    pub(crate) mitm: Option<ValidatedMitm>,
    pub(crate) http_engine: Option<ValidatedHttpEngine>,
    pub(crate) rules: Option<Arc<MitmRules>>,
    pub(crate) capture: Option<ValidatedCapture>,
    pub(crate) scripts: Vec<ValidatedScriptRule>,
    pub(crate) modules: Vec<ValidatedModule>,
}

impl MitmSpec {
    pub(crate) fn take_from(config: &mut ValidatedConfig) -> Self {
        Self {
            mitm: config.mitm.take(),
            http_engine: config.http_engine.take(),
            rules: config.mitm_rules.take(),
            capture: config.capture.take(),
            scripts: std::mem::take(&mut config.scripts),
            modules: std::mem::take(&mut config.modules),
        }
    }

    fn is_inactive(&self, raw: &RawConfig) -> bool {
        !raw.mitm.enable
            && !raw.http_engine.enable
            && raw.rewrite.is_empty()
            && raw.map_local.is_empty()
            && !raw.capture.enable
            && raw.scripts.is_empty()
            && raw.modules.is_empty()
            && self.mitm.is_none()
            && self.http_engine.is_none()
            && self.rules.is_none()
            && self.capture.is_none()
            && self.scripts.is_empty()
            && self.modules.is_empty()
    }
}

#[derive(Clone, PartialEq, Eq)]
enum CaIdentitySource {
    Pem {
        cert: PemSource,
        key: PemSource,
    },
    P12 {
        source: P12Source,
        passphrase: String,
    },
}

#[derive(Clone)]
pub(crate) struct ActiveCa {
    source: CaIdentitySource,
    store: Arc<RootCaStore>,
}

struct LoadedIdentity {
    source: CaIdentitySource,
    ca: RootCa,
    generated: bool,
}

impl LoadedIdentity {
    fn load(home: &Path, raw: &RawMitm) -> Result<Self, String> {
        if !raw.ca_p12.trim().is_empty() {
            if !raw.ca_cert.is_empty() || !raw.ca_key.is_empty() {
                return Err("mitm_invalid_config".into());
            }
            let p12 = P12Source::from_config(home, &raw.ca_p12)
                .map_err(|_| "mitm_ca_load_failed".to_owned())?;
            let ca = RootCa::from_p12_source(&p12, &raw.ca_passphrase)
                .map_err(|_| "mitm_ca_load_failed".to_owned())?;
            return Ok(Self {
                source: CaIdentitySource::P12 {
                    source: p12,
                    passphrase: raw.ca_passphrase.clone(),
                },
                ca,
                generated: false,
            });
        }
        if raw.ca_cert.is_empty() && raw.ca_key.is_empty() {
            let cert_path = std::path::absolute(home.join(DEFAULT_CA_CERT_FILENAME))
                .unwrap_or_else(|_| home.join(DEFAULT_CA_CERT_FILENAME));
            let key_path = std::path::absolute(home.join(DEFAULT_CA_KEY_FILENAME))
                .unwrap_or_else(|_| home.join(DEFAULT_CA_KEY_FILENAME));
            let (ca, generated) = RootCa::load_or_generate(&cert_path, &key_path)
                .map_err(|_| "mitm_ca_load_failed".to_owned())?;
            return Ok(Self {
                source: CaIdentitySource::Pem {
                    cert: PemSource::File(cert_path),
                    key: PemSource::File(key_path),
                },
                ca,
                generated,
            });
        }
        let cert = PemSource::from_config(home, &raw.ca_cert)
            .map_err(|_| "mitm_ca_load_failed".to_owned())?;
        let key = PemSource::from_config(home, &raw.ca_key)
            .map_err(|_| "mitm_ca_load_failed".to_owned())?;
        let ca = RootCa::from_sources(&cert, &key).map_err(|_| "mitm_ca_load_failed".to_owned())?;
        Ok(Self {
            source: CaIdentitySource::Pem { cert, key },
            ca,
            generated: false,
        })
    }
}

/// 已经准备就绪、尚未激活定时任务或修改旧 Tunnel 的 MITM 运行态包。
pub(crate) enum PreparedMitm {
    Disabled,
    Active(Box<PreparedActive>),
}

pub(crate) struct PreparedActive {
    active_ca: Option<ActiveCa>,
    ca_generated: bool,
    mitm_runtime: Option<Arc<MitmRuntime>>,
    http_engine_runtime: Option<Arc<HttpEngineRuntime>>,
    rules: Option<Arc<MitmRules>>,
    capture_store: Option<Arc<CaptureStore>>,
    script_manager: Option<Arc<ScriptManager>>,
    module_registry: Option<Arc<ModuleRegistry>>,
    module_rules: Vec<String>,
    module_hosts: BTreeMap<String, String>,
}

/// 归 Engine 生命周期锁保护，负责在热切换与关闭时回收旧的定时脚本任务与 CA 引用。
#[derive(Default)]
pub(crate) struct MitmHost {
    active_ca: Option<ActiveCa>,
    script_manager: Option<Arc<ScriptManager>>,
}

impl Drop for MitmHost {
    fn drop(&mut self) {
        if let Some(prev) = self.script_manager.take() {
            prev.shutdown();
        }
    }
}

impl MitmHost {
    pub(crate) fn current_ca(&self) -> Option<ActiveCa> {
        self.active_ca.clone()
    }

    /// 在提交点把已准备好的 MITM 组件原子挂到 `tunnel`，并只在此时切换定时脚本生命周期。
    pub(crate) fn install(
        &mut self,
        tunnel: &Arc<Tunnel>,
        prepared: PreparedMitm,
        is_reload: bool,
    ) {
        if let Some(prev) = self.script_manager.take() {
            prev.shutdown();
        }
        match prepared {
            PreparedMitm::Disabled => {
                self.active_ca = None;
                clear_tunnel(tunnel);
            }
            PreparedMitm::Active(bundle) => {
                if bundle.ca_generated {
                    emit_log(
                        LogLevel::Info,
                        "[ArkClash] MITM Root CA generated",
                        "[ArkClash] MITM Root CA generated",
                    );
                }
                self.active_ca = bundle.active_ca;
                tunnel.set_mitm_runtime(bundle.mitm_runtime);
                tunnel.set_http_engine_runtime(bundle.http_engine_runtime);
                tunnel.set_mitm_rules(bundle.rules);
                tunnel.set_capture_store(bundle.capture_store);
                tunnel.replace_module_rule_lines(&bundle.module_rules);
                tunnel.replace_module_hosts(&bundle.module_hosts);
                tunnel.set_module_registry(bundle.module_registry);
                tunnel.set_script_manager(bundle.script_manager.clone());
                if let Some(mgr) = bundle.script_manager
                    && mgr.has_scheduled_scripts()
                {
                    mgr.start();
                    let event = if is_reload {
                        LifecycleEvent::ConfigReloaded
                    } else {
                        LifecycleEvent::Startup
                    };
                    let scheduled = Arc::clone(&mgr);
                    tokio::spawn(async move {
                        let _ = scheduled.trigger_event(event).await;
                    });
                    self.script_manager = Some(mgr);
                }
            }
        }
    }

    pub(crate) fn shutdown(&mut self, tunnel: &Arc<Tunnel>) {
        if let Some(prev) = self.script_manager.take() {
            prev.shutdown();
        }
        self.active_ca = None;
        clear_tunnel(tunnel);
    }
}

fn clear_tunnel(tunnel: &Tunnel) {
    tunnel.set_mitm_runtime(None);
    tunnel.set_http_engine_runtime(None);
    tunnel.set_mitm_rules(None);
    tunnel.set_capture_store(None);
    tunnel.replace_module_rule_lines(&[]);
    tunnel.replace_module_hosts(&BTreeMap::new());
    tunnel.set_module_registry(None);
    tunnel.set_script_manager(None);
}

/// 准备 MITM 运行态：`fetch_tunnel` 用于拉取远程模块/脚本，`target_tunnel` 绑定运行期上游拨号。
///
/// 全程不修改旧 `MitmHost` 与旧 `Tunnel`，取消或出错时可直接丢弃返回值。
#[allow(clippy::too_many_arguments)]
pub(crate) async fn prepare_mitm(
    options: &StartOptions,
    raw: &RawConfig,
    spec: &MitmSpec,
    existing_ca: Option<ActiveCa>,
    policy: MitmAssetPolicy<'_>,
    fetch_tunnel: &Arc<Tunnel>,
    target_tunnel: &Arc<Tunnel>,
    cancel: &CancellationToken,
    mut stages: Option<&mut StartupStages<'_>>,
) -> Result<PreparedMitm, String> {
    if spec.is_inactive(raw) {
        return Ok(PreparedMitm::Disabled);
    }
    let home = options.home_dir.as_path();

    let default_max_body = spec
        .http_engine
        .as_ref()
        .map_or(raw.http_engine.max_body_size, |he| he.max_body_size)
        .max(1);

    let mut resolved_bundle = if !spec.modules.is_empty() || !spec.scripts.is_empty() {
        if let Some(progress) = stages.as_deref_mut() {
            progress.enter("mitm_assets").await;
        }
        let mut bundle = tokio::select! {
            biased;
            () = cancel.cancelled() => return Err("mitm_canceled".into()),
            result = resolve_modules_and_scripts(
                home,
                raw,
                &spec.modules,
                &spec.scripts,
                fetch_tunnel,
                target_tunnel.cache(),
                policy,
            ) => result.map_err(|e| format!("{MODULE_LOAD}: {e}"))?,
        };
        // 远程模块也可能内嵌本地 script-path，必须二次校验防止逃出脚本隔离目录。
        for item in &bundle.scripts {
            if item.source_label != "inline" {
                check_script_path(home, &item.source_label).map_err(str::to_owned)?;
            }
        }
        resolve_module_rules(&mut bundle, options, |name| {
            target_tunnel.get_proxy(name).is_some()
        });
        Some(bundle)
    } else {
        None
    };

    if let Some(progress) = stages {
        progress.enter("mitm_runtime").await;
    }
    let rules: Option<Arc<MitmRules>> = match &resolved_bundle {
        Some(bundle) if !spec.modules.is_empty() => compile_mitm_rules(
            &bundle.rewrites,
            &bundle.map_locals,
            if raw.http_engine.enable || bundle.has_module_http_engine_hosts {
                default_max_body
            } else {
                DEFAULT_HTTP_ENGINE_MAX_BODY_SIZE
            },
            Some(home),
        )
        .map_err(|_| MODULE_COMPILE.to_owned())?,
        _ => match &spec.rules {
            Some(existing) => Some(Arc::clone(existing)),
            None => compile_mitm_rules(
                &raw.rewrite,
                &raw.map_local,
                if raw.http_engine.enable {
                    default_max_body
                } else {
                    DEFAULT_HTTP_ENGINE_MAX_BODY_SIZE
                },
                Some(home),
            )
            .map_err(|e| e.to_string())?,
        },
    };

    let capture_store: Option<Arc<CaptureStore>> = if raw.capture.enable {
        let cap_cfg = match &spec.capture {
            Some(validated) => validated.config.clone(),
            None => validate_capture(&raw.capture)
                .map_err(|e| e.to_string())?
                .map(|v| v.config)
                .ok_or_else(|| "capture: configuration unavailable".to_owned())?,
        };
        Some(Arc::new(CaptureStore::new(cap_cfg)))
    } else {
        None
    };

    let scripts = resolved_bundle
        .as_mut()
        .map_or_else(Vec::new, |b| std::mem::take(&mut b.scripts));

    let script_manager = if scripts.is_empty() {
        None
    } else {
        Some(Arc::new(ScriptManager::new(
            raw,
            target_tunnel,
            target_tunnel.cache().cloned(),
            scripts,
        )?))
    };

    let script_interceptor: Option<Arc<dyn Interceptor>> =
        script_manager.as_ref().and_then(|mgr| mgr.interceptor());

    let interceptor: Arc<dyn Interceptor> = match (&rules, script_interceptor, &capture_store) {
        (Some(bundle), extra, cap) => bundle.build_interceptor_full(extra, cap.clone()),
        (None, Some(extra), Some(store)) => Arc::new(
            InterceptorChain::new()
                .with_interceptor(extra)
                .with_observer(Arc::new(CaptureInterceptor::new(Arc::clone(store)))),
        ),
        (None, Some(extra), None) => extra,
        (None, None, Some(store)) => Arc::new(
            InterceptorChain::new()
                .with_observer(Arc::new(CaptureInterceptor::new(Arc::clone(store)))),
        ),
        (None, None, None) => Arc::new(NoopInterceptor),
    };

    let (active_ca, ca_generated) = if raw.mitm.enable {
        let home_buf: PathBuf = home.to_path_buf();
        let raw_mitm = raw.mitm.clone();
        let loaded = spawn_blocking(move || LoadedIdentity::load(&home_buf, &raw_mitm))
            .await
            .map_err(|_| "mitm_ca_load_failed".to_owned())??;
        let same_existing = existing_ca.filter(|active| {
            active.source == loaded.source
                && active.store.current().ca.fingerprint_sha256() == loaded.ca.fingerprint_sha256()
                && active.store.current().ca.key_pem() == loaded.ca.key_pem()
        });
        let active = match same_existing {
            Some(reused) => reused,
            None => ActiveCa {
                source: loaded.source,
                store: Arc::new(RootCaStore::new(Arc::new(loaded.ca))),
            },
        };
        (Some(active), loaded.generated)
    } else {
        (None, false)
    };

    let mitm_runtime = if raw.mitm.enable {
        let store = active_ca
            .as_ref()
            .map(|a| Arc::clone(&a.store))
            .ok_or_else(|| "mitm_ca_load_failed".to_owned())?;
        let matcher = match &resolved_bundle {
            Some(bundle) if !spec.modules.is_empty() => Arc::new(
                HostPortMatcher::new(&bundle.mitm_hostnames, &raw.mitm.ports)
                    .map_err(|_| MODULE_COMPILE.to_owned())?,
            ),
            _ => match &spec.mitm {
                Some(validated) => Arc::clone(&validated.matcher),
                None => Arc::new(
                    HostPortMatcher::new(&raw.mitm.hostname, &raw.mitm.ports)
                        .map_err(|e| format!("mitm: {e}"))?,
                ),
            },
        };
        let runtime = Arc::new(
            MitmRuntime::from_config(raw, matcher, store, target_tunnel, Arc::clone(&interceptor))
                .map_err(|e| format!("mitm: {e}"))?,
        );
        Some(runtime)
    } else {
        None
    };

    let http_engine_enabled = raw.http_engine.enable
        || resolved_bundle
            .as_ref()
            .is_some_and(|b| b.has_module_http_engine_hosts);

    let http_engine_runtime = if http_engine_enabled {
        let (matcher, max_body_size) = match &resolved_bundle {
            Some(bundle) if bundle.has_module_http_engine_hosts => {
                let matcher =
                    HostPortMatcher::new(&bundle.http_engine_hostnames, &raw.http_engine.ports)
                        .map_err(|_| MODULE_COMPILE.to_owned())?;
                (Arc::new(matcher), default_max_body)
            }
            _ => match &spec.http_engine {
                Some(validated) => (Arc::clone(&validated.matcher), validated.max_body_size),
                None => {
                    let matcher =
                        HostPortMatcher::new(&raw.http_engine.hostname, &raw.http_engine.ports)
                            .map_err(|e| format!("http-engine: {e}"))?;
                    (Arc::new(matcher), raw.http_engine.max_body_size)
                }
            },
        };
        let http_rt = match &mitm_runtime {
            Some(rt) => HttpEngineRuntime::from_mitm_runtime(matcher, rt, max_body_size),
            None => HttpEngineRuntime::from_config(
                raw,
                matcher,
                target_tunnel,
                interceptor,
                max_body_size,
            )
            .map_err(|e| format!("http-engine: {e}"))?,
        };
        Some(Arc::new(http_rt))
    } else {
        None
    };

    let (module_registry, module_rules, module_hosts) = match resolved_bundle {
        Some(bundle) => (Some(bundle.module_registry), bundle.rules, bundle.hosts),
        None => (None, Vec::new(), BTreeMap::new()),
    };
    Ok(PreparedMitm::Active(Box::new(PreparedActive {
        active_ca,
        ca_generated,
        mitm_runtime,
        http_engine_runtime,
        rules,
        capture_store,
        script_manager,
        module_registry,
        module_rules,
        module_hosts,
    })))
}

impl Engine {
    /// 支持 Mahoro 控制器 `PATCH`/`PUT /mitm/modules/{name}`，在引擎锁下事务性开关或刷新模块。
    pub(crate) async fn update_mitm_module(
        self: &Arc<Self>,
        name: &str,
        enabled: Option<bool>,
        refresh: bool,
    ) -> Result<ModuleSummary, (u16, String)> {
        let mut state = self.lifecycle.lock().await;
        let view = self.view();
        if !view.status.running || self.shutdown.is_cancelled() {
            return Err((503, "core is not running".into()));
        }
        let mut raw = (*view.raw).clone();
        let Some(index) = raw.modules.iter().position(|m| m.name == name) else {
            return Err((404, format!("module {name:?} not found")));
        };
        if let Some(en) = enabled {
            raw.modules[index].enabled = en;
        }
        let home = view.options.home_dir.clone();
        let (raw, spec) = spawn_blocking(move || {
            let spec = validate_spec(&raw, &home)?;
            Ok::<_, (u16, String)>((raw, spec))
        })
        .await
        .map_err(|_| (500, "module validation aborted".to_owned()))??;
        let policy = match raw.modules[index].url.as_deref() {
            Some(url) if refresh => MitmAssetPolicy::Refresh(url),
            _ => MitmAssetPolicy::Revalidate,
        };

        let prepared = prepare_mitm(
            &view.options,
            &raw,
            &spec,
            state.mitm.current_ca(),
            policy,
            &view.tunnel,
            &view.tunnel,
            &self.shutdown,
            None,
        )
        .await
        .map_err(|e| (502, apply_error_code(&e).unwrap_or(MODULE_LOAD).to_owned()))?;

        state.mitm.install(&view.tunnel, prepared, true);
        let mut next = (*view).clone();
        next.raw = Arc::new(raw);
        let published = self.publish(&mut state, next);
        published
            .tunnel
            .module_registry()
            .and_then(|reg| reg.summaries().into_iter().find(|m| m.name == name))
            .ok_or_else(|| (404, format!("module {name:?} not found")))
    }

    /// 重新生成默认沙箱 Root CA 并原地热替换到当前运行中的 `RootCaStore`，不重建 TUN。
    pub async fn regenerate_mitm_ca(self: &Arc<Self>, boot_id: &str) -> Result<String, ApiError> {
        let mut state = self.lifecycle.lock().await;
        let view = self.view();
        if !view.status.running || self.shutdown.is_cancelled() {
            return Err(ApiError::new(
                StatusCode::SERVICE_UNAVAILABLE,
                "core is not running",
            ));
        }
        if boot_id.is_empty() || boot_id != view.status.boot_id {
            return Err(ApiError::new(
                StatusCode::CONFLICT,
                "mitm_settings_conflict",
            ));
        }
        if !view.raw.mitm.ca_cert.is_empty()
            || !view.raw.mitm.ca_key.is_empty()
            || !view.raw.mitm.ca_p12.trim().is_empty()
        {
            return Err(ApiError::new(StatusCode::BAD_REQUEST, "mitm_ca_custom"));
        }
        let home = view.options.home_dir.clone();
        let new_ca = spawn_blocking(move || -> Result<RootCa, &'static str> {
            let cert_path = std::path::absolute(home.join(DEFAULT_CA_CERT_FILENAME))
                .unwrap_or_else(|_| home.join(DEFAULT_CA_CERT_FILENAME));
            let key_path = std::path::absolute(home.join(DEFAULT_CA_KEY_FILENAME))
                .unwrap_or_else(|_| home.join(DEFAULT_CA_KEY_FILENAME));
            let ca = RootCa::generate().map_err(|_| "mitm_ca_generate_failed")?;
            ca.write_to_files(&cert_path, &key_path, true)
                .map_err(|_| "mitm_ca_write_failed")?;
            Ok(ca)
        })
        .await
        .map_err(|_| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "mitm_ca_generate_failed"))?
        .map_err(|code| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, code))?;

        let fingerprint = new_ca.fingerprint_sha256().to_owned();
        if let Some(active) = &state.mitm.active_ca {
            active.store.replace(Arc::new(new_ca));
        } else {
            let cert_path =
                std::path::absolute(view.options.home_dir.join(DEFAULT_CA_CERT_FILENAME))
                    .unwrap_or_else(|_| view.options.home_dir.join(DEFAULT_CA_CERT_FILENAME));
            let key_path = std::path::absolute(view.options.home_dir.join(DEFAULT_CA_KEY_FILENAME))
                .unwrap_or_else(|_| view.options.home_dir.join(DEFAULT_CA_KEY_FILENAME));
            state.mitm.active_ca = Some(ActiveCa {
                source: CaIdentitySource::Pem {
                    cert: PemSource::File(cert_path),
                    key: PemSource::File(key_path),
                },
                store: Arc::new(RootCaStore::new(Arc::new(new_ca))),
            });
        }
        emit_log(
            LogLevel::Info,
            "[ArkClash] MITM Root CA regenerated",
            "[ArkClash] MITM Root CA regenerated",
        );
        Ok(fingerprint)
    }
}

fn validate_spec(raw: &RawConfig, home: &Path) -> Result<MitmSpec, (u16, String)> {
    let mitm = validate_mitm(&raw.mitm, Some(home)).map_err(|e| (400, e.to_string()))?;
    let http_engine = validate_http_engine(&raw.http_engine).map_err(|e| (400, e.to_string()))?;
    let default_max_body = http_engine
        .as_ref()
        .map_or(DEFAULT_HTTP_ENGINE_MAX_BODY_SIZE, |h| h.max_body_size);
    let rules = compile_mitm_rules(&raw.rewrite, &raw.map_local, default_max_body, Some(home))
        .map_err(|e| (400, e.to_string()))?;
    let capture = validate_capture(&raw.capture).map_err(|e| (400, e.to_string()))?;
    let scripts = validate_scripts(&raw.scripts, Some(home)).map_err(|e| (400, e.to_string()))?;
    let modules = validate_modules(&raw.modules, Some(home)).map_err(|e| (400, e.to_string()))?;
    check_validated_modules(home, &modules).map_err(|e| (400, e.to_owned()))?;
    Ok(MitmSpec {
        mitm,
        http_engine,
        rules,
        capture,
        scripts,
        modules,
    })
}
