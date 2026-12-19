use std::sync::Arc;

use ark_config::{general::GeneralBaseline, options::StartOptions};
use mahoro_core::{config::RawConfig, tunnel::Tunnel};
use serde::Serialize;
use tokio_util::sync::CancellationToken;

#[derive(Default, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub profile: String,
    pub running: bool,
    pub intent: String,
    pub forward: String,
    pub session_mode: String,
    pub listeners_open: bool,
    #[serde(skip_serializing_if = "zero")]
    pub skipped_mixed_port: u16,
    pub tun_attached: bool,
    pub vpn_created: bool,
    pub started_at: i64,
    pub boot_id: String,
    pub revision: u64,
    pub config_revision: u64,
    pub forward_revision: u64,
    pub version: String,
    pub mode: String,
    pub panel_open: bool,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub panel_address: String,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub panel_address_from_profile: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub panel_secret_from_profile: bool,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub profile_extension: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub standard_rules_revision: String,
}

fn zero(port: &u16) -> bool {
    *port == 0
}

#[derive(Clone)]
pub struct View {
    pub status: Status,
    pub options: Arc<StartOptions>,
    pub baseline: Arc<GeneralBaseline>,
    pub raw: Arc<RawConfig>,
    pub tunnel: Arc<Tunnel>,
    pub cancel: CancellationToken,
    pub forward_cancel: CancellationToken,
    pub revision_cancel: CancellationToken,
}

impl View {
    pub fn subscription_current(&self, previous: &Status) -> bool {
        let now = &self.status;
        now.running
            && now.boot_id == previous.boot_id
            && now.forward_revision == previous.forward_revision
            && (previous.forward != "running"
                || now.revision == previous.revision && !self.revision_cancel.is_cancelled())
    }
}
