use std::{path::PathBuf, sync::Arc};

use ark_backup_core::store;
use ark_config::{
    GeneralSettings, SettingsRequest,
    compose::{self, ProfileDraft},
    dns::{self, DnsSettings},
    general::{self, GeneralBaseline},
    mitm::{self, MitmSettings},
    options::{StartOptions, stage_settings, valid_profile_id},
    panel::INTERNAL_CONTROLLER_PORT,
};
use ark_ctrl::ApiError;
use http::StatusCode;
use mahoro_core::config::RawConfig;
use serde::{Deserialize, Serialize};
use tempfile::TempPath;
use tokio::task::spawn_blocking;

use crate::{Change, Engine, View};

mod profiles;
mod rules;
#[cfg(test)]
mod tests;

pub use rules::AddedRulesUpdate;

const CONFLICT: &str = "profile_settings_conflict";
const INVALID: &str = "profile_settings_invalid";
const IO: &str = "profile_settings_io";
const APPLY: &str = "profile_settings_apply_failed";
const LISTEN: &str = "profile_settings_listen_failed";
const MATCH_TARGET: &str = "added_rules_match_target";
const DNS_CONFLICT: &str = "dns_override_conflict";
const MITM_CONFLICT: &str = "mitm_settings_conflict";
const GENERAL_CONFLICT: &str = "general_settings_conflict";
const PORT_BUSY: &str = "general_settings_port_busy";
const PANEL_BUSY: &str = "general_settings_controller_busy";
const SCRIPT_CONFLICT: &str = "script_conflict";
const BACKUP_APPLY: &str = "backup_apply";
const MITM_CA_LOAD: &str = "mitm_ca_load_failed";
const MITM_MODULE_LOAD: &str = "mitm_module_load_failed";
const MITM_CANCELED: &str = "mitm_canceled";

fn error(code: &'static str) -> ApiError {
    let status = match code {
        CONFLICT | DNS_CONFLICT | MITM_CONFLICT | GENERAL_CONFLICT | PORT_BUSY | PANEL_BUSY
        | SCRIPT_CONFLICT => StatusCode::CONFLICT,
        _ => StatusCode::BAD_REQUEST,
    };
    ApiError::new(status, code)
}

fn commit_error(err: ApiError) -> &'static str {
    match err.message.as_ref() {
        IO => IO,
        LISTEN => LISTEN,
        PORT_BUSY => PORT_BUSY,
        PANEL_BUSY => PANEL_BUSY,
        SCRIPT_CONFLICT => SCRIPT_CONFLICT,
        CONFLICT => CONFLICT,
        mitm::INVALID_PATH => mitm::INVALID_PATH,
        MITM_CA_LOAD => MITM_CA_LOAD,
        MITM_MODULE_LOAD => MITM_MODULE_LOAD,
        MITM_CANCELED => MITM_CANCELED,
        _ if err.status == StatusCode::CONFLICT => CONFLICT,
        _ => APPLY,
    }
}

fn dns_error(code: &'static str) -> ApiError {
    error(match code {
        CONFLICT => DNS_CONFLICT,
        INVALID | dns::INVALID => dns::INVALID,
        IO => "dns_override_io",
        LISTEN => "dns_override_listen_failed",
        dns::PROXY_SERVERS_REQUIRED => dns::PROXY_SERVERS_REQUIRED,
        _ => "dns_override_apply_failed",
    })
}

fn mitm_error(code: &'static str) -> ApiError {
    error(match code {
        CONFLICT => MITM_CONFLICT,
        INVALID | mitm::INVALID => mitm::INVALID,
        mitm::INVALID_PATH => mitm::INVALID_PATH,
        IO => "mitm_settings_io",
        MITM_CA_LOAD => MITM_CA_LOAD,
        MITM_MODULE_LOAD => MITM_MODULE_LOAD,
        MITM_CANCELED => MITM_CANCELED,
        _ => "mitm_settings_apply_failed",
    })
}

fn general_error(code: &'static str) -> ApiError {
    error(match code {
        CONFLICT => GENERAL_CONFLICT,
        IO => "general_settings_io",
        general::INVALID => general::INVALID,
        PORT_BUSY | LISTEN => PORT_BUSY,
        PANEL_BUSY => PANEL_BUSY,
        _ => general::APPLY_FAILED,
    })
}

fn current<T>(base: &View, req: &SettingsRequest<T>, previous: &str, next: &str) -> bool {
    base.status.running
        && !req.boot_id.is_empty()
        && req.boot_id == base.status.boot_id
        && req.expected_revision == previous
        && next != previous
}

struct Staged {
    path: PathBuf,
    temp: TempPath,
}

impl Staged {
    fn new(path: PathBuf, settings: &impl Serialize) -> Result<Self, &'static str> {
        let temp = stage_settings(&path, settings)?;
        Ok(Self { path, temp })
    }

    fn persist(self) -> Result<(), &'static str> {
        self.temp.persist(self.path).map_err(|_| IO)
    }
}

async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, &'static str> + Send + 'static,
) -> Result<T, &'static str> {
    spawn_blocking(work).await.map_err(|_| IO)?
}

async fn profile_change(
    base: &View,
    next: StartOptions,
    reload: bool,
) -> Result<Change, &'static str> {
    if !reload {
        return Ok(Change::Options(Arc::new(next)));
    }
    let invalid = |err| match err {
        _ if base.cancel.is_cancelled() => CONFLICT,
        compose::Error::Code(dns::PROXY_SERVERS_REQUIRED) => dns::PROXY_SERVERS_REQUIRED,
        compose::Error::Code(MATCH_TARGET) => MATCH_TARGET,
        compose::Error::Code(mitm::INVALID_PATH) => mitm::INVALID_PATH,
        compose::Error::Code(mitm::INVALID) => mitm::INVALID,
        _ => INVALID,
    };
    let draft = ProfileDraft::reopen(next, &base.cancel)
        .await
        .map_err(invalid)?;
    let candidate = draft.build(&base.cancel).await.map_err(invalid)?;
    Ok(Change::Reload(Box::new(candidate)))
}

fn needs_rebuild(
    baseline: &GeneralBaseline,
    old: &GeneralSettings,
    next: &GeneralSettings,
) -> bool {
    if old.ports.is_some() && next.ports.is_none()
        || old.authentication.is_some() && next.authentication.is_none()
    {
        return true;
    }
    let ipv6 = baseline.effective_ipv6(next);
    if ipv6 == baseline.effective_ipv6(old) {
        return false;
    }
    baseline.dns_config().is_none_or(|dns| {
        if ipv6 {
            baseline.dns_has_fake_ip_range6 && dns.fake_ip_range6.is_empty()
        } else {
            dns.uses_fake_ip() && dns.fake_ip_range.is_empty()
        }
    })
}

fn changes_raw(base: &View, next: &GeneralSettings) -> bool {
    let old = &base.options.general;
    let baseline = &base.baseline;
    old.ports != next.ports
        || old.authentication != next.authentication
        || old.hosts != next.hosts
        || old.log_level != next.log_level
        || old.append_system_dns != next.append_system_dns
            && !base.options.profile.is_empty()
            && !baseline.dns_already_has_system
        || baseline.effective_ua(old) != baseline.effective_ua(next)
        || old.effective_unified_delay() != next.effective_unified_delay()
        || baseline.effective_tcp_concurrent(old) != baseline.effective_tcp_concurrent(next)
        || baseline.effective_ipv6(old) != baseline.effective_ipv6(next)
        || baseline.effective_geodata_loader(old) != baseline.effective_geodata_loader(next)
}

fn check_ports(raw: &RawConfig, panel: u16) -> Result<(), &'static str> {
    let ports = [
        raw.mixed_port,
        raw.port,
        raw.socks_port,
        raw.redir_port,
        raw.tproxy_port,
    ];
    if ports.contains(&(INTERNAL_CONTROLLER_PORT as isize))
        || panel != 0 && ports.contains(&(panel as isize))
    {
        return Err(PORT_BUSY);
    }
    Ok(())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct BackupApplyRequest {
    pub boot_id: String,
    pub profile: String,
    pub revision: String,
    #[serde(default)]
    pub mode: String,
    pub allow_lan: Option<bool>,
}

impl Engine {
    pub async fn update_dns_overrides(
        self: &Arc<Self>,
        req: SettingsRequest<DnsSettings>,
    ) -> Result<(), ApiError> {
        let base = self.view();
        if !current(
            &base,
            &req,
            &base.options.dns.revision,
            &req.settings.revision,
        ) {
            return Err(error(DNS_CONFLICT));
        }
        let options = base.options.clone();
        let (next, staged) = blocking(move || {
            req.settings.validate()?;
            let path = store::data_path(&options.home_dir, dns::FILE_NAME);
            let staged = Staged::new(path, &req.settings)?;
            let mut next = (*options).clone();
            next.dns = req.settings;
            Ok((next, staged))
        })
        .await
        .map_err(dns_error)?;
        let change = profile_change(&base, next, !base.options.profile.is_empty())
            .await
            .map_err(dns_error)?;
        self.commit_change(&base, change, move || staged.persist())
            .await
            .map_err(|err| dns_error(commit_error(err)))
    }

    pub async fn update_mitm_settings(
        self: &Arc<Self>,
        req: SettingsRequest<MitmSettings>,
    ) -> Result<(), ApiError> {
        let base = self.view();
        if !current(
            &base,
            &req,
            &base.options.mitm.revision,
            &req.settings.revision,
        ) {
            return Err(error(MITM_CONFLICT));
        }
        let options = base.options.clone();
        let (next, staged) = blocking(move || {
            req.settings.validate(&options.home_dir)?;
            let path = store::data_path(&options.home_dir, mitm::FILE_NAME);
            let staged = Staged::new(path, &req.settings)?;
            let mut next = (*options).clone();
            next.mitm = req.settings;
            Ok((next, staged))
        })
        .await
        .map_err(mitm_error)?;
        let change = profile_change(&base, next, !base.options.profile.is_empty())
            .await
            .map_err(mitm_error)?;
        self.commit_change(&base, change, move || staged.persist())
            .await
            .map_err(|err| mitm_error(commit_error(err)))
    }

    pub async fn update_general_settings(
        self: &Arc<Self>,
        req: SettingsRequest<GeneralSettings>,
    ) -> Result<(), ApiError> {
        let base = self.view();
        if !current(
            &base,
            &req,
            &base.options.general.revision,
            &req.settings.revision,
        ) {
            return Err(error(GENERAL_CONFLICT));
        }
        let snapshot = base.clone();
        let (next, staged, rebuild, raw) = blocking(move || {
            let settings = req.settings;
            settings.validate()?;
            let baseline = &snapshot.baseline;
            let rebuild = needs_rebuild(baseline, &snapshot.options.general, &settings);
            // 原地更新只以运行中的配置为基线，不能重新读取尚未应用的草稿或执行脚本。
            let raw = if !rebuild && changes_raw(&snapshot, &settings) {
                let mut raw = (*snapshot.raw).clone();
                baseline.prepare_live(&mut raw, &settings)?;
                Some(Arc::new(raw))
            } else {
                None
            };
            if !rebuild {
                check_ports(
                    raw.as_deref().unwrap_or(&snapshot.raw),
                    baseline.panel(&settings).port(),
                )?;
            }
            let path = store::data_path(&snapshot.options.home_dir, general::FILE_NAME);
            let staged = Staged::new(path, &settings).map_err(|_| IO)?;
            let mut next = (*snapshot.options).clone();
            next.general = settings;
            Ok((next, staged, rebuild, raw))
        })
        .await
        .map_err(general_error)?;
        let change = if let Some(raw) = raw {
            Change::General(Arc::new(next), raw)
        } else {
            let change = profile_change(&base, next, rebuild)
                .await
                .map_err(general_error)?;
            if let Change::Reload(candidate) = &change {
                let panel = candidate.baseline.panel(&candidate.options.general);
                check_ports(&candidate.config.raw, panel.port()).map_err(general_error)?;
            }
            change
        };
        self.commit_change(&base, change, move || staged.persist())
            .await
            .map_err(|err| general_error(commit_error(err)))
    }

    /// UI 已交换整个 profiles 目录；这里不能按旧库的 store_generation 拒绝新库。
    pub async fn apply_backup(self: &Arc<Self>, req: BackupApplyRequest) -> Result<(), ApiError> {
        let base = self.view();
        let status = &base.status;
        if !status.running
            || req.boot_id != status.boot_id
            || if req.profile.is_empty() {
                status.tun_attached || status.vpn_created || status.listeners_open
            } else {
                !valid_profile_id(&req.profile)
            }
        {
            return Err(error(BACKUP_APPLY));
        }
        let options = base.options.clone();
        let next = blocking(move || {
            let mut next = (*options).clone();
            next.mode = req.mode;
            next.allow_lan = req.allow_lan;
            next.profile = req.profile;
            next.config_path = if next.profile.is_empty() {
                PathBuf::new()
            } else {
                next.home_dir
                    .join("profiles")
                    .join(format!("{}.yaml", next.profile))
            };
            next.restore(&req.revision).map_err(|_| BACKUP_APPLY)
        })
        .await
        .map_err(|_| error(BACKUP_APPLY))?;
        let candidate = compose::build(next, &base.cancel)
            .await
            .map_err(|_| error(BACKUP_APPLY))?;
        let home = candidate.options.home_dir.clone();
        let generation = candidate.options.store_generation.clone();
        self.commit_change(&base, Change::Reload(Box::new(candidate)), move || {
            if store::generation(&home) != generation {
                return Err(BACKUP_APPLY);
            }
            Ok(())
        })
        .await
        .map_err(|_| error(BACKUP_APPLY))
    }
}
