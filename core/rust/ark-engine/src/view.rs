use std::sync::Arc;

use ark_config::{general::GeneralBaseline, options::StartOptions};
use mahoro_common::structure::DynValue;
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

/// 隧道编译完成后释放运行期不再读取的大块原始配置，降低常驻堆占用。
///
/// 保留 `hosts`（供热更新 `prepare_runtime_update` 重建 hosts 表）、
/// `proxies` 中的 Tailscale 定义（供热重载按定义复用已有节点）、
/// 以及 `rule_providers` 中可跨重载复用的非 `inline`/非 `classical` 提供者元数据。
pub(crate) fn trim_runtime_raw(raw: &mut RawConfig) {
    drop(std::mem::take(&mut raw.rules));
    drop(std::mem::take(&mut raw.sub_rules));
    drop(std::mem::take(&mut raw.proxy_groups));
    drop(std::mem::take(&mut raw.proxy_providers));
    raw.proxies.retain(|entry| {
        matches!(
            entry.get("type"),
            Some(DynValue::String(kind)) if kind.eq_ignore_ascii_case("tailscale")
        )
    });
    raw.proxies.shrink_to_fit();
    raw.rule_providers.retain(|_, definition| {
        let is_inline = matches!(
            definition.get("type"),
            Some(DynValue::String(kind)) if kind.eq_ignore_ascii_case("inline")
        );
        let is_classical = matches!(
            definition.get("behavior"),
            Some(DynValue::String(kind)) if kind.eq_ignore_ascii_case("classical")
        );
        !is_inline && !is_classical
    });
    raw.rule_providers.shrink_to_fit();
}

#[cfg(test)]
mod tests {
    use mahoro_core::config::unmarshal_raw_config;

    use super::trim_runtime_raw;

    #[test]
    fn trim_runtime_raw_frees_compiled_collections_and_preserves_reload_inputs() {
        let yaml = br#"
global-ua: ArkClash-Test
hosts:
  keep.test: 192.0.2.1
proxies:
  - {name: node-a, type: ss, server: 198.51.100.1, port: 8388, cipher: aes-128-gcm, password: secret}
  - {name: ts-node, type: Tailscale, state-dir: ts-state}
proxy-groups:
  - {name: Proxy, type: select, proxies: [node-a, DIRECT]}
proxy-providers:
  sub: {type: file, path: providers/sub.yaml}
rule-providers:
  inline-domain: {type: inline, behavior: domain, payload: [a.test, b.test]}
  file-classical: {type: file, behavior: classical, path: rules/c.yaml}
  file-domain: {type: file, behavior: domain, format: mrs, path: rules/d.mrs}
  http-ipcidr: {type: http, behavior: ipcidr, url: 'https://example.com/ip.mrs', path: rules/ip.mrs}
sub-rules:
  sub:
    - DOMAIN,sub.test,DIRECT
rules:
  - DOMAIN,a.test,Proxy
  - MATCH,DIRECT
"#;
        let mut raw = unmarshal_raw_config(yaml).unwrap();
        trim_runtime_raw(&mut raw);

        assert!(raw.rules.is_empty() && raw.rules.capacity() == 0);
        assert!(raw.sub_rules.is_empty() && raw.sub_rules.capacity() == 0);
        assert!(raw.proxy_groups.is_empty() && raw.proxy_groups.capacity() == 0);
        assert!(raw.proxy_providers.is_empty() && raw.proxy_providers.capacity() == 0);

        // 只保留 Tailscale 定义供重载连续性比对。
        assert_eq!(raw.proxies.len(), 1);
        assert_eq!(raw.proxies.capacity(), 1);
        assert_eq!(
            raw.proxies[0].get("name").and_then(|v| match v {
                super::DynValue::String(s) => Some(s.as_str()),
                _ => None,
            }),
            Some("ts-node")
        );

        // 仅保留可跨重载复用的 file/http 非 classical 提供者。
        assert_eq!(raw.rule_providers.len(), 2);
        assert!(raw.rule_providers.contains_key("file-domain"));
        assert!(raw.rule_providers.contains_key("http-ipcidr"));
        assert!(!raw.rule_providers.contains_key("inline-domain"));
        assert!(!raw.rule_providers.contains_key("file-classical"));

        // 热更新与控制面仍依赖的字段保持不变。
        assert_eq!(raw.global_ua, "ArkClash-Test");
        assert!(raw.hosts.contains_key("keep.test"));
    }
}
