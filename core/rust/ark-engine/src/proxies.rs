//! 代理实例绑定配置代次，而非转发代次。断开 VPN 不清除身份、测速或选择事务。

mod delay;
mod graph;
mod health;
mod routes;
mod selection;
mod speedtest;
mod tailscale;
#[cfg(test)]
mod tests;

use std::sync::Arc;

use ark_ctrl::ApiError;
use http::StatusCode;
use mahoro_outbound::adapter::{ProxyAdapter, ProxyType};
use parking_lot::Mutex;
use tokio::sync::Semaphore;

pub use delay::DelayRequest;
pub use graph::{ProxyDefinitionRequest, ProxyDefinitionResponse, ProxySnapshot};
pub use selection::{SelectionRequest, SelectionResult, SelectionsResponse};
pub use speedtest::{
    DEFAULT_SPEEDTEST_DURATION_MS, DEFAULT_SPEEDTEST_MAX_BYTES, DEFAULT_SPEEDTEST_URL,
    SpeedTestFrame, SpeedTestQuery, SpeedTestRequest, SpeedTestStream,
};
pub use tailscale::TailscaleLoginResponse;

use crate::View;

type Node = Arc<dyn ProxyAdapter>;

// 与 UI 的 ProxyDelayScheduler 对齐：整组满载时另留一个手动单测名额。
const DELAY_SLOTS: usize = 16 + 1;

pub struct Proxies {
    identities: Mutex<graph::Identities>,
    operations: Mutex<selection::Operations>,
    slots: Semaphore,
    speedtest_slot: Arc<Semaphore>,
    health: health::Health,
}

impl Default for Proxies {
    fn default() -> Self {
        Self {
            identities: Mutex::default(),
            operations: Mutex::default(),
            slots: Semaphore::new(DELAY_SLOTS),
            speedtest_slot: Arc::new(Semaphore::new(1)),
            health: health::Health::default(),
        }
    }
}

fn conflict(message: &'static str) -> ApiError {
    ApiError::new(StatusCode::CONFLICT, message)
}

fn bad_request(message: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, message)
}

fn selectable(kind: ProxyType) -> bool {
    matches!(
        kind,
        ProxyType::Selector | ProxyType::UrlTest | ProxyType::Fallback
    )
}

fn builtin(kind: ProxyType) -> bool {
    matches!(
        kind,
        ProxyType::Direct
            | ProxyType::Reject
            | ProxyType::RejectDrop
            | ProxyType::Compatible
            | ProxyType::Pass
            | ProxyType::PassRule
            | ProxyType::Dns
    )
}

fn active(view: &View) -> Result<(), ApiError> {
    if !view.status.running {
        return Err(conflict("core_not_running"));
    }
    if view.status.profile.is_empty() {
        return Err(conflict("core_profile_unavailable"));
    }
    if view.cancel.is_cancelled() {
        return Err(conflict("proxy_stale_config"));
    }
    Ok(())
}
