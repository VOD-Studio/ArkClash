//! 旧版脚本看到的是带默认值的 RawConfig；补入的字段只给脚本使用，不把默认值写回预览。

use std::sync::LazyLock;

use mahoro_core::config::RawConfig;
use serde_json::{Map, Value, json};

use crate::{compose::Error, document::normalize_bool};

type Document = Map<String, Value>;

// RawConfig 只支持反序列化。按旧脚本的 JSON 字段投影，不引入运行时设置和内部密钥。
static DEFAULTS: LazyLock<Value> = LazyLock::new(|| {
    macro_rules! fields {
        ($source:expr; $($key:ident),+ $(,)?) => {{
            let source = &$source;
            let mut map = Map::new();
            $(map.insert(stringify!($key).replace('_', "-"), json!(source.$key));)+
            Value::Object(map)
        }};
    }
    let raw = RawConfig::default();
    let mut root = fields!(raw;
        port, socks_port, redir_port, tproxy_port, mixed_port, ss_config, vmess_config,
        inbound_tfo, inbound_mptcp, authentication, lan_allowed_ips, allow_lan, bind_address,
        mode, unified_delay, log_level, ipv6, external_controller, external_controller_routing_mark,
        external_controller_pipe, external_controller_unix, external_controller_tls, external_ui,
        external_ui_url, external_ui_name, external_doh_server, secret, interface_name, routing_mark,
        geo_auto_update, geo_update_interval, geodata_mode, geodata_loader, geosite_matcher,
        tcp_concurrent, find_process_mode, global_client_fingerprint, global_ua, etag_support,
        keep_alive_idle, keep_alive_interval, disable_keep_alive, proxy_providers, rule_providers,
        proxies, proxy_groups, rules, hosts
    );
    // Go 的 nil 切片在 JS 中为 null，不能一律替换为真值 []。
    for key in [
        "skip-auth-prefixes",
        "lan-disallowed-ips",
        "tunnels",
        "sub-rules",
        "listeners",
    ] {
        root[key] = Value::Null;
    }
    root["external-controller-cors"] =
        fields!(raw.external_controller_cors; allow_origins, allow_private_network);
    let mut dns = fields!(raw.dns;
        enable, prefer_h3, ipv6, ipv6_timeout, use_hosts, use_system_hosts, respect_rules, nameserver,
        fallback_lazy_query, listen, listen_routing_mark, enhanced_mode, fake_ip_range, fake_ip_range6,
        fake_ip_filter, fake_ip_filter_mode, fake_ip_disable_mapping, fake_ip_ttl, default_nameserver,
        cache_algorithm, cache_max_size, direct_nameserver_follow_policy
    );
    for key in [
        "fallback",
        "nameserver-policy",
        "proxy-server-nameserver",
        "proxy-server-nameserver-policy",
        "direct-nameserver",
    ] {
        dns[key] = Value::Null;
    }
    dns["fallback-filter"] = fields!(raw.dns.fallback_filter; geoip, geoip_code, ipcidr, geosite);
    dns["fallback-filter"]["domain"] = Value::Null;
    root["dns"] = dns;
    root["ntp"] = fields!(raw.ntp; enable, server, port, interval, dialer_proxy, write_to_system);
    root["tun"] = fields!(raw.tun;
        enable, device, dns_mode, dns_hijack, auto_route, auto_detect_interface, inet6_address,
        file_descriptor, recvmsgx, processors_per_channel
    );
    root["tun"]["stack"] = raw.tun.stack_name().into();
    root["tuic-server"] = fields!(raw.tuic_server;
        enable, listen, certificate, private_key, max_idle_time, authentication_timeout, alpn,
        max_udp_relay_packet_size
    );
    root["tuic-server"]["token"] = Value::Null;
    root["iptables"] = fields!(raw.iptables; enable, inbound_interface, bypass, dns_redirect);
    root["experimental"] =
        fields!(raw.experimental; quic_go_disable_gso, quic_go_disable_ecn, dialer_ip4p_convert);
    root["experimental"]["fingerprints"] = Value::Null;
    root["profile"] = fields!(raw.profile; store_selected, store_fake_ip);
    root["geox-url"] = fields!(raw.geox_url; geoip, mmdb, asn, geosite);
    root["sniffer"] = fields!(raw.sniffer;
        enable, override_destination, force_domain, skip_domain, port_whitelist, force_dns_mapping, parse_pure_ip
    );
    root["sniffer"]["sniff"] = json!({});
    for key in ["sniffing", "skip-src-address", "skip-dst-address"] {
        root["sniffer"][key] = Value::Null;
    }
    root["tls"] =
        fields!(raw.tls; certificate, private_key, client_auth_type, client_auth_cert, ech_key);
    root["tls"]["custom-certifactes"] = Value::Null;
    root["clash-for-android"] = fields!(raw.clash_for_android; append_system_dns);
    root["clash-for-android"]["ui-subtitle-pattern"] = "".into();
    root
});

#[derive(Default)]
pub(crate) struct Inherited {
    fields: Vec<(&'static str, &'static Value)>,
    sections: Vec<(&'static str, Self)>,
}

impl Inherited {
    fn fill(doc: &mut Document, defaults: &'static Document) -> Self {
        static EMPTY: LazyLock<Value> = LazyLock::new(|| json!({}));
        let mut added = Self::default();
        for (key, default) in defaults {
            let section = default.as_object().filter(|map| !map.is_empty());
            // 显式空列表清掉非空默认值，不能与没写这个字段混淆。
            if default.is_array() && doc.get(key).is_some_and(Value::is_null) {
                doc.insert(key.clone(), Value::Array(Vec::new()));
                continue;
            }
            let value = doc.entry(key).or_insert(Value::Null);
            if value.is_null() {
                let initial = if section.is_some() { &*EMPTY } else { default };
                *value = initial.clone();
                added.fields.push((key, initial));
            }
            if let (Some(child), Some(template)) = (value.as_object_mut(), section) {
                added.sections.push((key, Self::fill(child, template)));
            } else if default.is_boolean() {
                normalize_bool(value);
            }
        }
        added
    }

    // 只比对补入的字段，不复制订阅，也不遍历代理、规则、用户自定义映射。
    pub(crate) fn remove_unchanged(self, doc: &mut Document) {
        for (key, section) in self.sections {
            if let Some(child) = doc.get_mut(key).and_then(Value::as_object_mut) {
                section.remove_unchanged(child);
            }
        }
        for (key, default) in self.fields.into_iter().rev() {
            if doc.get(key) == Some(default) {
                doc.shift_remove(key);
            }
        }
    }
}

pub(crate) fn prepare(mut doc: Document) -> Result<(Vec<u8>, Inherited), Error> {
    // RawConfig 历史 JSON 用 rule，脚本契约只暴露 rules。
    doc.shift_remove("rule");
    let added = Inherited::fill(&mut doc, DEFAULTS.as_object().unwrap());
    let bytes = serde_json::to_vec(&doc).map_err(|_| "script_config")?;
    Ok((bytes, added))
}
