use std::sync::Arc;
use std::time::Instant;

use ark_config::{
    compose::{self, Candidate},
    options::StartOptions,
};
use ark_ctrl::ApiError;
use http::StatusCode;
use mahoro_common::constant::{LogLevel, TunnelMode};
use mahoro_core::{
    config::RawConfig,
    logging::emit_log,
    script::MitmAssetPolicy,
    tunnel::{RuntimeUpdate, Tunnel},
};
use subtle::ConstantTimeEq;
use tokio::task::spawn_blocking;
use tokio_util::sync::CancellationToken;

use crate::{
    Engine, Resources, View,
    engine::record,
    mitm::{MitmSpec, PreparedMitm, prepare_mitm},
    proxies::{Proxies, SelectionRequest, SelectionResult},
};

pub(crate) enum Change {
    Profile(Box<Candidate>),
    Reload(Box<Candidate>),
    Options(Arc<StartOptions>),
    General(Arc<StartOptions>, Arc<RawConfig>),
    Mode(Arc<StartOptions>, Arc<RawConfig>),
}

const CONFLICT: &str = "profile_settings_conflict";
const APPLY: &str = "profile_settings_apply_failed";
const IO: &str = "profile_settings_io";
const PANEL: &str = "general_settings_controller_busy";

fn error(code: &'static str) -> ApiError {
    let status = if matches!(code, CONFLICT | PANEL) {
        StatusCode::CONFLICT
    } else {
        StatusCode::BAD_REQUEST
    };
    ApiError::new(status, code)
}

fn rebind(old: &RawConfig, new: &RawConfig) -> bool {
    old.mixed_port != new.mixed_port
        || old.port != new.port
        || old.socks_port != new.socks_port
        || old.redir_port != new.redir_port
        || old.tproxy_port != new.tproxy_port
        || old.allow_lan != new.allow_lan
        || old.authentication != new.authentication
        || old.skip_auth_prefixes != new.skip_auth_prefixes
}

impl Engine {
    pub async fn reload(
        self: &Arc<Self>,
        path: &str,
        profile: &str,
        expected: Option<&str>,
    ) -> Result<(), String> {
        let start = Instant::now();
        let warnings = self.log.capture_warnings("core_reload_log");
        let result = self.reload_profile(path, profile, expected).await;
        warnings.finish().await;
        record(
            &self.log,
            start,
            "core_reloaded",
            "core_reload_failed",
            result.as_ref().err(),
        )
        .await;
        result
    }

    async fn reload_profile(
        self: &Arc<Self>,
        path: &str,
        profile: &str,
        expected: Option<&str>,
    ) -> Result<(), String> {
        let base = self.view();
        let status = &base.status;
        if !status.running {
            return Err("core is not running".into());
        }
        if expected.is_some_and(|name| name != status.profile) {
            return Err("profile_changed".into());
        }
        if profile.is_empty()
            && (!path.is_empty()
                || status.tun_attached
                || status.vpn_created
                || status.listeners_open)
        {
            return Err("empty profile requires a fully detached core".into());
        }
        if !profile.is_empty() && path.is_empty() {
            return Err("invalid_profile_path".into());
        }
        let mut opts = (*base.options).clone();
        opts.config_path = path.into();
        profile.clone_into(&mut opts.profile);
        let candidate = compose::load(opts, &base.cancel)
            .await
            .map_err(|e| e.to_string())?;
        self.commit_change(&base, Change::Profile(Box::new(candidate)), || Ok(()))
            .await
            .map_err(|e| {
                if e.message == CONFLICT {
                    "profile_changed".to_owned()
                } else {
                    e.message.into_owned()
                }
            })
    }

    pub async fn set_runtime_options(
        self: &Arc<Self>,
        mode: Option<String>,
        allow_lan: Option<bool>,
    ) -> Result<(), ApiError> {
        let base = self.view();
        let mut options = (*base.options).clone();
        let mut raw = (*base.raw).clone();
        if let Some(mode) = mode {
            raw.mode = TunnelMode::parse(&mode).map_err(|_| error("unknown mode"))?;
            options.mode = mode;
        }
        if let Some(allow) = allow_lan {
            raw.allow_lan = allow;
            options.allow_lan = Some(allow);
        }
        self.commit_change(
            &base,
            Change::Mode(Arc::new(options), Arc::new(raw)),
            || Ok(()),
        )
        .await
    }

    // 进入提交后不再借用请求。HTTP 断开不能让取消落在关端口、改名和换代之间。
    pub(crate) async fn commit_change(
        self: &Arc<Self>,
        base: &Arc<View>,
        change: Change,
        persist: impl FnOnce() -> Result<(), &'static str> + Send + 'static,
    ) -> Result<(), ApiError> {
        let engine = self.clone();
        let base = base.clone();
        tokio::spawn(async move {
            let mut state = engine.lifecycle.lock().await;
            let current = engine.view();
            if !current.status.running
                || current.status.config_revision != base.status.config_revision
                || !Arc::ptr_eq(&base.options, &current.options)
                || engine.shutdown.is_cancelled()
            {
                return Err(error(CONFLICT));
            }
            state.check().map_err(|_| error(APPLY))?;
            engine.apply(&mut state, &current, change, persist).await
        })
        .await
        .map_err(|_| error(APPLY))?
    }

    async fn apply(
        self: &Arc<Self>,
        state: &mut Resources,
        old: &Arc<View>,
        change: Change,
        persist: impl FnOnce() -> Result<(), &'static str> + Send + 'static,
    ) -> Result<(), ApiError> {
        let reload = matches!(change, Change::Profile(_) | Change::Reload(_));
        let profile = matches!(change, Change::Profile(_));
        let mut next = (**old).clone();
        let mut live: Option<RuntimeUpdate> = None;
        let mut prepared_mitm: Option<PreparedMitm> = None;
        match change {
            Change::Options(options) => next.options = options,
            Change::Mode(options, raw) => {
                next.options = options;
                next.raw = raw;
            }
            Change::General(options, raw) => {
                let source = raw.clone();
                let tunnel = old.tunnel.clone();
                live = Some(
                    spawn_blocking(move || tunnel.prepare_runtime_update(&source))
                        .await
                        .map_err(|_| error(APPLY))?
                        .map_err(|_| error(APPLY))?,
                );
                next.options = options;
                next.raw = raw;
            }
            Change::Reload(candidate) | Change::Profile(candidate) => {
                if candidate.options.profile.is_empty()
                    && (state.tun.is_some() || old.status.vpn_created || old.status.listeners_open)
                {
                    return Err(error(CONFLICT));
                }
                let previous = old.clone();
                let (candidate_view, mitm_spec) =
                    spawn_blocking(move || prepare_reload(&previous, *candidate))
                        .await
                        .map_err(|_| error(APPLY))??;
                // 远端模块/脚本抓取借用旧 Tunnel 通道，但运行期拨号绑定到新 Tunnel；
                // 失败发生在暂停和换端口之前，不会破坏旧运行态。
                let prepared = prepare_mitm(
                    &candidate_view.options,
                    &candidate_view.raw,
                    &mitm_spec,
                    state.mitm.current_ca(),
                    MitmAssetPolicy::Revalidate,
                    &old.tunnel,
                    &candidate_view.tunnel,
                    &self.shutdown,
                    None,
                )
                .await
                .map_err(mitm_apply_error)?;
                next = candidate_view;
                prepared_mitm = Some(prepared);
            }
        }
        let port_change = state.tun.is_some() && (reload || rebind(&old.raw, &next.raw));
        let panel_target = next.baseline.panel(&next.options.general);
        let panel_change = !profile
            && (old.options.general != next.options.general
                || panel_target != old.baseline.panel(&old.options.general));
        if reload {
            state.pause(old).await;
        }
        let commit = async {
            if port_change {
                state.close_listeners().await;
                state.check().map_err(|_| error(APPLY))?;
            }
            if panel_change {
                self.panel(state, panel_target)
                    .await
                    .map_err(|_| error(PANEL))?;
            }
            if port_change {
                let strict = !profile && old.raw.mixed_port != next.raw.mixed_port;
                state.listeners = Some(self.bind_listeners(&next, strict).await.map_err(error)?);
            }
            spawn_blocking(persist)
                .await
                .map_err(|_| error(IO))?
                .map_err(error)
        }
        .await;
        if let Err(err) = commit {
            // 旧隧道尚未退休，失败只需撤回候选监听；恢复失败则禁止再转发。
            if port_change {
                state.close_listeners().await;
            }
            if panel_change {
                self.refresh_panel(state, old).await;
            }
            if port_change && state.failure.is_none() {
                match self
                    .bind_listeners(old, old.status.skipped_mixed_port == 0)
                    .await
                {
                    Ok(listeners) => state.listeners = Some(listeners),
                    Err(_) => state.failure = Some("listener rollback failed".into()),
                }
            }
            if state.failure.is_some() {
                state.pause(old).await;
                state.close_tun(old).await;
            }
            if state.failure.is_some() || state.panel.is_some() != old.status.panel_open {
                self.publish(state, (**old).clone());
            }
            state.resume();
            return Err(err);
        }
        if reload {
            old.cancel.cancel();
            let retired = self.diagnostics.begin_reload();
            let providers = self.providers.invalidate();
            if let Some(routes) = state.routes.take() {
                let _ = routes.await;
            }
            tokio::join!(retired.wait(), providers);
            old.tunnel.resolver().reset_connections();
            next.tunnel
                .resolver()
                .inherit_address_mappings(old.tunnel.resolver());
            next.sync_family(state);
            self.activate_dns(&next);
            self.geo
                .replace_runtime(next.tunnel.clone(), next.raw.clone())?;
            self.geo.apply_settings(next.options.geo.clone())?;
            if let Some(pause) = &state.pause {
                pause.allow_internal();
            }
            next.tunnel.initialize_providers().await;
            if let Some(prepared) = prepared_mitm.take() {
                state.mitm.install(&next.tunnel, prepared, true);
            }
            self.diagnostics
                .end_reload(next.diagnostics(), &next.tunnel)
                .wait()
                .await;
            if profile {
                self.refresh_panel(state, &next).await;
            }
        } else {
            if let Some(update) = live {
                update.apply();
                next.sync_family(state);
            }
            if next.raw.mode != old.raw.mode {
                next.tunnel.set_mode(next.raw.mode);
            }
            let identity = next.diagnostics();
            if old.options.general != next.options.general {
                self.diagnostics
                    .configure_logs(
                        identity.capture_logs,
                        identity.redact_logs,
                        identity.log_level,
                    )
                    .wait()
                    .await;
            }
        }
        let usage_enabled = next.options.general.traffic_statistics_enabled();
        if old.options.general.traffic_statistics_enabled() != usage_enabled
            && let Err(error) = self.usage.set_enabled(usage_enabled).await
        {
            emit_log(
                LogLevel::Warning,
                "[ArkClash] failed to switch traffic statistics: %s",
                &format!("[ArkClash] failed to switch traffic statistics: {error}"),
            );
        }
        let next = self.publish(state, next);
        if reload {
            self.observe(state, &next).await;
            self.profile_event("reloaded", &next);
            emit_log(
                LogLevel::Info,
                "[ArkClash] reloaded profile %s",
                &format!("[ArkClash] reloaded profile {}", next.status.profile),
            );
        }
        state.resume();
        Ok(())
    }

    pub async fn select(
        self: &Arc<Self>,
        request: SelectionRequest,
    ) -> Result<SelectionResult, ApiError> {
        self.commit_selection(move |_, _, _| Ok(request)).await
    }

    pub async fn select_panel(
        self: &Arc<Self>,
        group: &str,
        name: Option<String>,
        secret: &str,
    ) -> Result<(), ApiError> {
        let group = group.to_owned();
        let secret = secret.to_owned();
        let result = self
            .commit_selection(move |proxies, view, state| {
                if !state.panel.as_ref().is_some_and(|p| {
                    bool::from(p.endpoint.secret.as_bytes().ct_eq(secret.as_bytes()))
                }) {
                    return Err(ApiError::new(StatusCode::UNAUTHORIZED, "Unauthorized"));
                }
                proxies.panel_request(
                    view,
                    &group,
                    name,
                    format!("panel-{}", uuid::Uuid::new_v4().simple()),
                )
            })
            .await?;
        if result.cleanup_failed {
            return Err(ApiError::new(
                StatusCode::INTERNAL_SERVER_ERROR,
                "selection_cleanup_failed",
            ));
        }
        Ok(())
    }

    async fn commit_selection(
        self: &Arc<Self>,
        request: impl FnOnce(&Proxies, &View, &Resources) -> Result<SelectionRequest, ApiError>
        + Send
        + 'static,
    ) -> Result<SelectionResult, ApiError> {
        let lock = self.portable_lock(false).await?;
        let this = self.clone();
        spawn_blocking(move || {
            let _storage = lock;
            let mut state = this.lifecycle.blocking_lock();
            let view = this.view();
            let request = request(&this.proxies, &view, &state)?;
            let (result, publish) = this.proxies.select(&view, request);
            if publish {
                this.publish(&mut state, (*view).clone());
            }
            result
        })
        .await
        .map_err(|_| error("selection_persist_failed"))?
    }
}

fn mitm_apply_error(reason: String) -> ApiError {
    let code = if reason == "mitm_invalid_path" {
        "mitm_invalid_path"
    } else if reason == "mitm_ca_load_failed" {
        "mitm_ca_load_failed"
    } else if reason == "mitm_canceled" {
        "mitm_canceled"
    } else if reason.starts_with("mitm_module_load_failed") {
        "mitm_module_load_failed"
    } else {
        APPLY
    };
    error(code)
}

fn prepare_reload(old: &View, candidate: Candidate) -> Result<(View, MitmSpec), ApiError> {
    let Candidate {
        options,
        baseline,
        mut config,
    } = candidate;
    let tunnel = Tunnel::reload_validated_config_at(
        &config,
        old.tunnel.cache().cloned(),
        &old.tunnel,
        &old.raw,
        &options.home_dir,
    )
    .map_err(|_| error("invalid_yaml"))?;
    let mitm_spec = MitmSpec::take_from(&mut config);
    tunnel.inherit_forwarding_status(&old.tunnel);
    tunnel.inherit_geodata_usage(&old.tunnel);
    Proxies::restore(&tunnel, &options).map_err(error)?;
    crate::view::trim_runtime_raw(&mut config.raw);
    let mut status = old.status.clone();
    status.config_revision += 1;
    Ok((
        View {
            options: Arc::new(options),
            baseline: Arc::new(baseline),
            raw: Arc::new(config.raw),
            tunnel,
            status,
            cancel: CancellationToken::new(),
            forward_cancel: CancellationToken::new(),
            revision_cancel: CancellationToken::new(),
        },
        mitm_spec,
    ))
}
