use std::{sync::Arc, time::Duration};

use ark_backup_core::store;
use ark_config::{
    compose::{self, PreviewResponse, ProfileDraft},
    dns,
    options::valid_profile_id,
    scripts::{self, ProfileScript, ScriptApplyRequest, ScriptOutbounds},
};
use ark_ctrl::ApiError;
use http::StatusCode;
use tokio::time::timeout;

use super::{
    CONFLICT, INVALID, LISTEN, MATCH_TARGET, SCRIPT_CONFLICT, blocking, commit_error, error,
};
use crate::{Change, Engine};

const READ_TIMEOUT: Duration = Duration::from_secs(15);
const SCRIPT_CONFIG: &str = "script_config";
const PREVIEW_UNAVAILABLE: &str = "preview_core_unavailable";

fn read_error(err: compose::Error) -> ApiError {
    let status = if matches!(err, compose::Error::Code("not_found")) {
        StatusCode::NOT_FOUND
    } else {
        StatusCode::BAD_REQUEST
    };
    ApiError::new(status, err.to_string())
}

impl Engine {
    pub async fn apply_profile_script(
        self: &Arc<Self>,
        req: ScriptApplyRequest,
    ) -> Result<(), ApiError> {
        if req.boot_id.is_empty() || req.profile.is_empty() {
            return Err(ApiError::new(StatusCode::BAD_REQUEST, SCRIPT_CONFLICT));
        }
        let base = self.view();
        let current = &base.options;
        if !base.status.running
            || req.boot_id != base.status.boot_id
            || req.profile != current.profile
            || current.custom_rules
        {
            return Err(error(SCRIPT_CONFLICT));
        }
        let options = current.clone();
        let selection = blocking(move || ProfileScript::read(&options.home_dir, &options.profile))
            .await
            .map_err(error)?;
        if selection.identity != req.identity {
            return Err(error(SCRIPT_CONFLICT));
        }
        let standard = req.selected_rules(current).map_err(error)?;
        if current.script.identity == selection.identity
            && current.profile_rules.as_ref().map(|r| &r.revision) == standard.map(|r| &r.revision)
        {
            return Ok(());
        }

        let mut next = (**current).clone();
        next.script = selection;
        let mut draft = ProfileDraft::reopen(next, &base.cancel)
            .await
            .map_err(|err| {
                if base.cancel.is_cancelled() {
                    error(SCRIPT_CONFLICT)
                } else if let compose::Error::Script(script) = err {
                    ApiError::new(StatusCode::BAD_REQUEST, script.to_string())
                } else {
                    error(SCRIPT_CONFIG)
                }
            })?;
        let latest = self.view();
        if !latest.status.running
            || latest.status.boot_id != req.boot_id
            || latest.status.config_revision != base.status.config_revision
        {
            return Err(error(SCRIPT_CONFLICT));
        }
        // 模式、局域网与常规设置可在脚本运行期间热改，不改变配置代次。
        if !Arc::ptr_eq(current, &latest.options) {
            let mut fresh = (*latest.options).clone();
            fresh.config_path = draft.options.config_path;
            fresh.content_hash = draft.options.content_hash;
            fresh.script = draft.options.script;
            draft.options = fresh;
        }
        draft.options.profile_rules = req.selected_rules(&latest.options).map_err(error)?.cloned();
        let scripted = draft.options.script.enabled();
        let candidate = draft.build(&latest.cancel).await.map_err(|err| {
            error(match err {
                _ if latest.cancel.is_cancelled() => SCRIPT_CONFLICT,
                compose::Error::Code(MATCH_TARGET) => MATCH_TARGET,
                compose::Error::Code(dns::PROXY_SERVERS_REQUIRED) => dns::PROXY_SERVERS_REQUIRED,
                _ if scripted => SCRIPT_CONFIG,
                _ => INVALID,
            })
        })?;
        let options = latest.options.clone();
        self.commit_change(&latest, Change::Reload(Box::new(candidate)), move || {
            // 脚本是 UI 已保存的文件。提交点重新核对绑定，避免把执行期间已换掉的草稿标为生效。
            let home = &options.home_dir;
            if store::generation(home) != options.store_generation
                || !ProfileScript::read(home, &req.profile)
                    .is_ok_and(|s| s.identity == req.identity)
            {
                return Err(SCRIPT_CONFLICT);
            }
            Ok(())
        })
        .await
        .map_err(|err| {
            error(match commit_error(err) {
                CONFLICT | SCRIPT_CONFLICT => SCRIPT_CONFLICT,
                LISTEN => SCRIPT_CONFIG,
                _ => "script_apply",
            })
        })
    }

    pub async fn build_profile_preview(
        self: &Arc<Self>,
        profile: &str,
    ) -> Result<PreviewResponse, ApiError> {
        if !valid_profile_id(profile) {
            return Err(error("preview_invalid_profile"));
        }
        let base = self.view();
        if !base.status.running {
            return Err(ApiError::new(
                StatusCode::SERVICE_UNAVAILABLE,
                PREVIEW_UNAVAILABLE,
            ));
        }
        let preview = timeout(
            READ_TIMEOUT,
            compose::preview(&base.options, profile, &self.shutdown),
        )
        .await
        .map_err(|_| error("preview_build_failed"))?
        .map_err(read_error)?;
        let latest = self.view();
        if !latest.status.running {
            return Err(ApiError::new(
                StatusCode::SERVICE_UNAVAILABLE,
                PREVIEW_UNAVAILABLE,
            ));
        }
        Ok(preview.response(
            &latest.options,
            &latest.status.boot_id,
            latest.status.config_revision,
        ))
    }

    pub async fn script_outbounds(
        self: &Arc<Self>,
        profile: &str,
    ) -> Result<ScriptOutbounds, ApiError> {
        if !valid_profile_id(profile) {
            return Err(ApiError::new(StatusCode::BAD_REQUEST, SCRIPT_CONFLICT));
        }
        let base = self.view();
        if !base.status.running {
            return Err(ApiError::new(
                StatusCode::SERVICE_UNAVAILABLE,
                SCRIPT_CONFLICT,
            ));
        }
        timeout(
            READ_TIMEOUT,
            scripts::outbounds(&base.options.home_dir, profile, &self.shutdown),
        )
        .await
        .map_err(|_| error(SCRIPT_CONFIG))?
        .map_err(read_error)
    }
}
