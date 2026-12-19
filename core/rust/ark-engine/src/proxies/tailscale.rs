use std::sync::Arc;

use ark_ctrl::ApiError;
use http::StatusCode;
use mahoro_outbound::adapter::{ProxyType, TailscaleLogin};
use serde::Serialize;
use url::Url;

use super::{Proxies, ProxyDefinitionRequest, View, bad_request, conflict};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TailscaleLoginResponse {
    pub boot_id: String,
    pub config_revision: u64,
    pub id: String,
    pub state: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub auth_url: Option<String>,
}

fn valid_auth_url(raw: &str) -> bool {
    // 控制端同源策略由设备执行。交给系统浏览器前再拒绝用户信息、控制符和歧义分隔符。
    raw.len() <= 8192
        && !raw.contains(['\\', ' '])
        && !raw.chars().any(char::is_control)
        && raw.split_once("://").is_some_and(|(_, rest)| {
            let authority = rest.split(['/', '?', '#']).next().unwrap_or_default();
            !authority.is_empty() && !authority.contains('@')
        })
        && Url::parse(raw).is_ok_and(|url| {
            matches!(url.scheme(), "https" | "http")
                && url.has_host()
                && url.username().is_empty()
                && url.password().is_none()
        })
}

impl Proxies {
    pub async fn tailscale_login(
        &self,
        view: &View,
        req: ProxyDefinitionRequest,
    ) -> Result<TailscaleLoginResponse, ApiError> {
        let proxy = self.lookup(view, &req)?;
        if proxy.proxy_type() != ProxyType::Tailscale {
            return Err(bad_request("tailscale_login_unavailable"));
        }
        let stale = || conflict("proxy_stale_config");
        // 设备的 8 秒超时返回 Pending，不能丢弃已开始的注册流程。
        let context = view.tunnel.dial_context();
        let result = view
            .cancel
            .run_until_cancelled(proxy.tailscale_login(&context))
            .await
            .ok_or_else(stale)?;
        let active = self.lookup(view, &req)?;
        if !Arc::ptr_eq(&active, &proxy) {
            return Err(stale());
        }
        let (state, auth_url) = match result {
            Ok(TailscaleLogin::Running) => ("running", None),
            Ok(TailscaleLogin::KeyConfigured) => ("key-configured", None),
            Ok(TailscaleLogin::NeedsApproval) => ("needs-approval", None),
            Ok(TailscaleLogin::Pending) => ("pending", None),
            Ok(TailscaleLogin::Authorize(url)) if valid_auth_url(&url) => ("authorize", Some(url)),
            _ => {
                return Err(ApiError::new(
                    StatusCode::SERVICE_UNAVAILABLE,
                    "tailscale_login_failed",
                ));
            }
        };
        Ok(TailscaleLoginResponse {
            boot_id: req.boot_id,
            config_revision: req.config_revision,
            id: req.id,
            state,
            auth_url,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn browser_rejects_ambiguous_authorities() {
        assert!(valid_auth_url(
            "https://example.invalid/login?continue=next"
        ));
        for url in [
            "https://user@example.invalid",
            "https://@example.invalid",
            "https:///example.invalid",
            "javascript:alert(1)",
            "https://example.invalid/a b",
            "https://example.invalid/\r\nx",
            "https://example.invalid\\other",
        ] {
            assert!(!valid_auth_url(url));
        }
    }
}
