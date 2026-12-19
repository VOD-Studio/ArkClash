use std::{io::ErrorKind, sync::Arc, time::Duration};

use ark_ctrl::ApiError;
use http::StatusCode;
use mahoro_outbound::adapter::url_test_delay_expected_cancellable;
use serde::Deserialize;
use url::Url;

use super::{Proxies, View, bad_request, conflict};

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct DelayRequest {
    pub profile: String,
    pub id: String,
    pub group: String,
    pub url: String,
    pub timeout: String,
    pub expected_boot_id: String,
    pub expected_revision: String,
}

impl DelayRequest {
    fn timeout(&self, view: &View) -> Result<Duration, ApiError> {
        let millis = if self.timeout.is_empty() {
            match view.options.general.delay_timeout {
                0 => 8000,
                ms => ms as u64,
            }
        } else {
            self.timeout
                .parse::<u64>()
                .ok()
                .filter(|ms| (1..=10_000).contains(ms))
                .ok_or_else(|| bad_request("invalid_delay_timeout"))?
        };
        Ok(Duration::from_millis(millis))
    }

    fn target(&self) -> Result<Url, ApiError> {
        let invalid = || bad_request("invalid_delay_url");
        if self.url.len() > 2048
            || self.url.chars().any(char::is_control)
            || self.url.contains('\\')
            || !self
                .url
                .split_once("://")
                .is_some_and(|(_, rest)| !rest.starts_with('/'))
        {
            return Err(invalid());
        }
        let mut url = Url::parse(&self.url).map_err(|_| invalid())?;
        if !matches!(url.scheme(), "https" | "http") || !url.has_host() {
            return Err(invalid());
        }
        url.set_fragment(None);
        Ok(url)
    }
}

impl Proxies {
    /// 拨号直接借用请求 future，HTTP 断开时先丢弃网络工作再释放名额，不留脱离请求的任务。
    pub async fn delay(&self, view: &View, req: DelayRequest) -> Result<u16, ApiError> {
        let timeout = req.timeout(view)?;
        let url = req.target()?;
        let _permit = self
            .slots
            .try_acquire()
            .map_err(|_| ApiError::new(StatusCode::TOO_MANY_REQUESTS, "delay_capacity"))?;
        let changed = || conflict("delay_profile_changed");
        let status = &view.status;
        if !status.running
            || status.profile.is_empty()
            || req.profile != status.profile
            || req.expected_boot_id != status.boot_id
            || req.expected_revision != status.config_revision.to_string()
            || view.cancel.is_cancelled()
        {
            return Err(changed());
        }
        let proxy = self
            .member(view, &req.id, &req.group)
            .ok_or_else(|| conflict("delay_node_unavailable"))?;
        // Mahoro 以 URL 原文作健康历史键；裸域名不应被 URL 库补上的斜杠分到另一份历史。
        let target = if url.as_str().strip_suffix('/') == Some(req.url.as_str()) {
            &req.url
        } else {
            url.as_str()
        };
        let result = url_test_delay_expected_cancellable(
            proxy.as_ref(),
            &view.tunnel.dial_context(),
            target,
            timeout,
            &[],
            &view.cancel,
        )
        .await;
        if view.cancel.is_cancelled()
            || !self
                .member(view, &req.id, &req.group)
                .is_some_and(|current| Arc::ptr_eq(&current, &proxy))
        {
            return Err(changed());
        }
        match result {
            Ok(delay) if delay != 0 => Ok(delay),
            Err(e) if e.kind() == ErrorKind::TimedOut => {
                Err(ApiError::new(StatusCode::GATEWAY_TIMEOUT, "delay_timeout"))
            }
            _ => Err(ApiError::new(
                StatusCode::SERVICE_UNAVAILABLE,
                "delay_failed",
            )),
        }
    }
}
