use std::collections::HashSet;

use ark_config::dns::{DnsSettings, INVALID, PROXY_SERVERS_REQUIRED, apply};
use mahoro_core::config::RawDns;
use serde_json::{Value, json};

fn settings(entries: Value) -> DnsSettings {
    serde_json::from_value(json!({"revision":"r", "entries":entries})).unwrap()
}

fn compose(
    profile: Value,
    settings: &DnsSettings,
    selected: bool,
    append: bool,
) -> Result<Value, &'static str> {
    let mut doc = json!({"dns":profile});
    apply(
        doc.as_object_mut().unwrap(),
        settings,
        selected,
        append,
        &HashSet::from([7890, 19090]),
    )?;
    Ok(doc["dns"].take())
}

#[test]
fn ordered_policies_and_fallback_subfields_preserve_explicit_empty_zero_and_false() {
    let original = json!({
        "enable":false, "ipv6":true, "use-hosts":true, "fallback":["192.0.2.2"],
        "nameserver-policy":{"old.test":"192.0.2.1"},
        "fallback-filter":{"geoip":true,"geoip-code":"US","domain":["+.example.test"]}
    });
    let entries = json!({
        "ipv6":false, "ipv6-timeout":10, "use-system-hosts":false, "cache-algorithm":"arc",
        "cache-max-size":0, "enhanced-mode":"redir-host", "fake-ip-range":"198.19.0.1/16",
        "fake-ip-range6":"fd00::1/64", "fake-ip-ttl":23, "fake-ip-filter-mode":"rule",
        "fallback":[], "fallback-filter.geoip":false, "fallback-filter.ipcidr":["192.0.2.0/24"],
        "direct-nameserver-follow-policy":true,
        "nameserver-policy":[
            {"pattern":"z.test","servers":["192.0.2.1","192.0.2.2"]},
            {"pattern":"+.a.test","servers":["192.0.2.3"]}
        ]
    });
    let mut s = settings(entries.clone());
    assert_eq!(
        serde_json::to_value(&s).unwrap(),
        json!({"revision":"r", "entries":entries})
    );
    let merged = compose(original.clone(), &s, true, false).unwrap();
    let raw: RawDns = serde_json::from_value(merged.clone()).unwrap();
    assert!(raw.enable && !raw.ipv6 && raw.use_hosts && !raw.use_system_hosts);
    assert!(raw.fallback.is_empty() && raw.direct_nameserver_follow_policy);
    assert_eq!(raw.fake_ip_ttl, 23);
    assert_eq!(raw.cache_max_size, 0);
    assert_eq!(raw.cache_algorithm, "arc");
    assert_eq!(merged["enhanced-mode"], "redir-host");
    assert_eq!(
        merged["fallback-filter"],
        json!({"geoip":false,"geoip-code":"US","domain":["+.example.test"],"ipcidr":["192.0.2.0/24"]})
    );
    assert_eq!(
        merged["nameserver-policy"]["z.test"],
        json!(["192.0.2.1", "192.0.2.2"])
    );
    assert_eq!(
        raw.nameserver_policy
            .keys()
            .map(String::as_str)
            .collect::<Vec<_>>(),
        ["z.test", "+.a.test"]
    );
    s.entries.nameserver_policy = Some(Vec::new());
    assert_eq!(
        compose(original, &s, true, false).unwrap()["nameserver-policy"],
        json!({})
    );
}

#[test]
fn resolver_baseline_repairs_empty_profile_but_preserves_ipv6_only_fake_pool() {
    let restored = compose(
        json!({"enable":false, "listen":"0.0.0.0:53", "listen-routing-mark":42,
        "nameserver":[], "default-nameserver":[], "fake-ip-range":""}),
        &DnsSettings::initial(),
        true,
        false,
    )
    .unwrap();
    let raw: RawDns = serde_json::from_value(restored).unwrap();
    assert!(raw.enable && raw.uses_fake_ip() && raw.listen.is_empty());
    assert_eq!(raw.listen_routing_mark, 0);
    assert_eq!(raw.nameserver, RawDns::default().nameserver);
    assert_eq!(raw.default_nameserver, RawDns::default().default_nameserver);
    assert_eq!(raw.fake_ip_range, "198.18.0.1/16");
    let only6 = compose(
        json!({"fake-ip-range":"", "fake-ip-range6":"fd00::1/64"}),
        &DnsSettings::initial(),
        true,
        false,
    )
    .unwrap();
    assert_eq!(only6["fake-ip-range"], "");
    assert_eq!(only6["fake-ip-range6"], "fd00::1/64");
}

#[test]
fn legacy_dns_switches_preserve_mapping_and_obey_explicit_overrides() {
    let initial = DnsSettings::initial();
    for flag in ["y", "Y", "yes", "Yes", "YES", "on", "On", "ON"] {
        let profile = json!({"enable":flag, "enhanced-mode":"redir-host"});
        let enabled = compose(profile.clone(), &initial, true, false).unwrap();
        assert_eq!(enabled["enable"], true);
        assert_eq!(enabled["enhanced-mode"], "redir-host");
        let forced = settings(json!({"enhanced-mode":"fake-ip"}));
        let merged = compose(profile, &forced, true, false).unwrap();
        assert_eq!(merged["enhanced-mode"], "fake-ip");
    }
    for flag in ["n", "N", "no", "No", "NO", "off", "Off", "OFF"] {
        let profile = json!({"enable":flag, "enhanced-mode":"redir-host"});
        let disabled = compose(profile, &initial, true, false).unwrap();
        assert_eq!(disabled["enable"], true);
        assert_eq!(disabled["enhanced-mode"], "fake-ip");
    }
    for flag in [json!("yEs"), json!("true"), json!(1), json!([])] {
        assert_eq!(
            compose(json!({"enable":flag}), &initial, true, false),
            Err(INVALID)
        );
    }
    let inherited = json!({"respect-rules":"ON", "proxy-server-nameserver":["192.0.2.1"]});
    let remove = settings(json!({"proxy-server-nameserver":[]}));
    assert_eq!(
        compose(inherited, &remove, true, false),
        Err(PROXY_SERVERS_REQUIRED)
    );
}

#[tokio::test]
async fn plain_profile_keeps_legacy_flags_in_preview_and_live_baseline() {
    use ark_config::{GeneralSettings, compose, options::StartOptions};
    use tokio_util::sync::CancellationToken;

    let home = tempfile::tempdir().unwrap();
    let profiles = home.path().join("profiles");
    std::fs::create_dir(&profiles).unwrap();
    std::fs::write(profiles.join("list.json"), r#"{"profiles":[{"id":"p"}]}"#).unwrap();
    let opts = StartOptions {
        profile: "p".into(),
        home_dir: home.path().into(),
        config_path: profiles.join("p.yaml"),
        ..Default::default()
    };
    std::fs::write(
        &opts.config_path,
        "\
ipv6: &disabled NO
tcp-concurrent: On
profile: {store-fake-ip: y}
dns: {enable: yes, enhanced-mode: redir-host}
proxies: [{name: *disabled, type: direct}]
rules: ['MATCH,NO']
",
    )
    .unwrap();
    let cancel = CancellationToken::new();
    let live = compose::load(opts, &cancel).await.unwrap();
    let raw = &live.config.raw;
    assert!(raw.dns.enable && !raw.dns.uses_fake_ip());
    assert!(!raw.ipv6 && raw.tcp_concurrent && raw.profile.store_fake_ip);
    assert_eq!(live.config.rules[0].adapter(), "NO");
    let restored = GeneralSettings::initial();
    assert!(!live.baseline.effective_ipv6(&restored));
    assert!(live.baseline.effective_tcp_concurrent(&restored) && live.baseline.store_fake_ip);
    let preview = compose::preview(&live.options, "p", &cancel).await.unwrap();
    let yaml = preview.response(&live.options, "boot", 1).yaml;
    let rendered: Value = mahoro_common::yaml::from_str(&yaml).unwrap();
    assert_eq!(rendered["dns"]["enhanced-mode"], "redir-host");
    assert_eq!(rendered["proxies"][0]["name"], "NO");
}

#[test]
fn system_server_is_appended_once_after_overrides_only_on_selected_profiles() {
    let profile = json!({"nameserver":["192.0.2.1"]});
    for manual in ["system", "dhcp://system", "system://#DIRECT", "system://"] {
        let entries = json!({"nameserver":["192.0.2.2", manual]});
        let s = settings(entries.clone());
        assert_eq!(
            compose(profile.clone(), &s, true, true).unwrap()["nameserver"],
            entries["nameserver"]
        );
    }
    let mut s = settings(json!({"nameserver":["tls://192.0.2.2"]}));
    assert_eq!(
        compose(profile.clone(), &s, true, true).unwrap()["nameserver"],
        json!(["tls://192.0.2.2", "system://"])
    );
    assert_eq!(
        compose(profile.clone(), &s, false, true).unwrap()["nameserver"],
        profile["nameserver"]
    );
    s.enabled = Some(false);
    assert_eq!(
        compose(profile, &s, true, true).unwrap()["nameserver"],
        json!(["192.0.2.1", "system://"])
    );
}

#[test]
fn proxy_upstream_dependency_is_checked_against_the_merged_candidate() {
    let profile = json!({"respect-rules":true, "proxy-server-nameserver":["192.0.2.1"]});
    let remove = settings(json!({"proxy-server-nameserver":[]}));
    assert_eq!(
        compose(profile.clone(), &remove, true, false),
        Err(PROXY_SERVERS_REQUIRED)
    );
    let policy = settings(
        json!({"proxy-server-nameserver-policy":[{"pattern":"a.test","servers":["192.0.2.1"]}]}),
    );
    assert_eq!(
        compose(json!({}), &policy, true, false),
        Err(PROXY_SERVERS_REQUIRED)
    );
    let merged = compose(profile, &policy, true, false).unwrap();
    assert_eq!(
        merged["proxy-server-nameserver-policy"]["a.test"],
        json!(["192.0.2.1"])
    );
    let inherited = json!({"respect-rules":true});
    assert_eq!(
        compose(
            inherited.clone(),
            &settings(json!({"ipv6":false})),
            true,
            false
        )
        .unwrap()["respect-rules"],
        true
    );
    assert_eq!(
        compose(
            inherited,
            &settings(json!({"respect-rules":false})),
            true,
            false
        )
        .unwrap()["respect-rules"],
        false
    );
}

#[test]
fn inherited_listen_conflicts_are_sanitized_but_user_selection_reaches_preflight() {
    for bad in [
        "0.0.0.0:53",
        "127.0.0.1:1023",
        "router.lan:1053",
        "127.0.0.1:0",
        "[::1]:65536",
    ] {
        let entry = json!({"listen":bad});
        assert_eq!(settings(entry.clone()).validate(), Err(INVALID));
        assert_eq!(
            compose(entry, &DnsSettings::initial(), true, false).unwrap()["listen"],
            ""
        );
    }
    for good in [
        "",
        "127.0.0.1:1053",
        "0.0.0.0:1053",
        "localhost:1053",
        "[::1]:1053",
        ":1053",
    ] {
        let entry = json!({"listen":good});
        assert!(settings(entry.clone()).validate().is_ok());
        assert_eq!(
            compose(entry, &DnsSettings::initial(), true, false).unwrap()["listen"],
            good
        );
    }
    let inherited = json!({"listen":":7890"});
    let mut s = settings(json!({"listen":"[::]:19090"}));
    assert_eq!(
        compose(inherited.clone(), &s, true, false).unwrap()["listen"],
        "[::]:19090"
    );
    s.enabled = Some(false);
    assert_eq!(compose(inherited, &s, true, false).unwrap()["listen"], "");
}

#[test]
fn invalid_limits_prefixes_patterns_and_nameservers_reject_without_echo() {
    for entries in [
        json!({"nameserver":[]}),
        json!({"default-nameserver":[]}),
        json!({"enhanced-mode":"hosts"}),
        json!({"cache-algorithm":"other"}),
        json!({"fake-ip-ttl":-1}),
        json!({"cache-max-size":2147483648_i64}),
        json!({"ipv6-timeout":2147483648_u32}),
        json!({"fake-ip-range":"198.18.0.1/30"}),
        json!({"fake-ip-range6":"::ffff:192.0.2.1/120"}),
        json!({"fake-ip-range6":"192.0.2.0/24"}),
        json!({"fake-ip-range6":"fd00::1/126"}),
        json!({"fallback-filter.ipcidr":["192.0.2.0/33"]}),
        json!({"fallback-filter.domain":["bad..test"]}),
        json!({"fallback-filter.domain":["a*.test"]}),
        json!({"fallback-filter.geoip-code":" US"}),
        json!({"fake-ip-filter":vec!["a.test";257]}),
        json!({"direct-nameserver":["unsupported://invalid.test"]}),
        json!({"nameserver-policy":[{"pattern":"a.test","servers":[]}]}),
        json!({"nameserver-policy":[{"pattern":"a.test","servers":["192.0.2.1"]},{"pattern":"a.test","servers":["192.0.2.2"]}]}),
    ] {
        assert_eq!(settings(entries).validate(), Err(INVALID));
    }
    assert!(
        serde_json::from_value::<DnsSettings>(json!({"revision":"r","entries":{"unknown":true}}))
            .is_err()
    );
    let modes = settings(json!({"enhanced-mode":"Fake-IP", "fake-ip-filter-mode":"WhiteList"}));
    assert_eq!(modes.entries.enhanced_mode.as_deref(), Some("fake-ip"));
    assert_eq!(
        modes.entries.fake_ip_filter_mode.as_deref(),
        Some("whitelist")
    );
    assert!(settings(json!({"fake-ip-range":"198.18.0.1/29", "fake-ip-range6":"fd00::1/125", "fallback-filter.domain":["+.test", "*.example.test", ".example.test"]})).validate().is_ok());
}
