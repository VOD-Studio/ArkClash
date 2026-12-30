use std::{fs, path::Path};

use ark_config::{
    GeneralSettings,
    compose::{self, apply_overrides},
    dns::DnsSettings,
    options::{PROFILE_SETTINGS_LIMIT, StartOptions, stage_settings},
    scripts::{self, ProfileScript},
};
use serde_json::{Value, json};
use tokio_util::sync::CancellationToken;

fn base(home: &Path, profile: &str) -> StartOptions {
    StartOptions {
        home_dir: home.into(),
        config_path: home.join("profiles").join(format!("{profile}.yaml")),
        profile: profile.into(),
        controller: "127.0.0.1:19090".into(),
        secret: "private-controller-token".into(),
        allow_lan: Some(false),
        mode: "DiRECT".into(),
        general: GeneralSettings::initial(),
        dns: DnsSettings::initial(),
        ..Default::default()
    }
}

#[test]
fn inherited_ports_and_provider_cache_paths_are_isolated() {
    let home = tempfile::tempdir().unwrap();
    let mut opts = base(home.path(), "p");
    opts.general.controller_secret = "fixture".into();
    let mut doc = json!({
        "mixed-port":7890,"port":7890,"socks-port":80,"redir-port":7892,"tproxy-port":7893,
        "interface-name":"eth0","routing-mark":6666,"external-ui":"/etc/web","external-ui-url":"https://example.test/ui",
        "external-doh-server":"/dns-query","external-controller-routing-mark":123,"ntp":{"enable":true,"write-to-system":true},
        "dns":{"enable":false,"listen":"0.0.0.0:7890","nameserver":[],"default-nameserver":[],"listen-routing-mark":123},
        "proxy-providers":{
            "abs":{"type":"http","path":"/etc/proxy.yaml"},"win":{"type":"HTTP","path":".\\providers\\win.yaml"},
            "safe":{"type":"http","path":"./proxies/safe.yaml"},"local":{"type":"file","path":"./local.yaml"},
            "one":{"type":"http","url":"https://example.test/one"},"two":{"type":"http","url":"https://example.test/one"},
            "no-path":{"type":"http","url":"https://example.test/only"}
        },"rule-providers":{"rule":{"type":"http","path":"../escape.yaml"}}
    });
    apply_overrides(doc.as_object_mut().unwrap(), &opts).unwrap();
    assert_eq!(doc["mixed-port"], 7890);
    for port in [
        "port",
        "socks-port",
        "redir-port",
        "tproxy-port",
        "routing-mark",
        "external-controller-routing-mark",
    ] {
        assert_eq!(doc[port], 0);
    }
    for name in [
        "interface-name",
        "external-ui",
        "external-ui-url",
        "external-doh-server",
    ] {
        assert_eq!(doc[name], "");
    }
    assert_eq!(doc["ntp"]["write-to-system"], false);
    assert_eq!(doc["dns"]["listen-routing-mark"], 0);
    assert_eq!(doc["dns"]["listen"], "");
    assert_eq!(doc["dns"]["fake-ip-range"], "198.18.0.1/16");
    let providers = &doc["proxy-providers"];
    for name in ["abs", "win", "one", "two"] {
        assert!(
            providers[name]["path"]
                .as_str()
                .unwrap()
                .starts_with("providers/proxies/")
        );
    }
    assert_ne!(providers["one"]["path"], providers["two"]["path"]);
    assert!(providers["no-path"]["path"].is_null());
    assert_eq!(providers["safe"]["path"], "./proxies/safe.yaml");
    assert_eq!(providers["local"]["path"], "./local.yaml");
    assert!(
        doc["rule-providers"]["rule"]["path"]
            .as_str()
            .unwrap()
            .starts_with("providers/rules/")
    );
    for port in [9090, 19090, 7891, 7892, 7893, 1053] {
        let addr = format!("[::1]:{port}");
        let mut input = json!({"mixed-port":9090,"socks-port":7891,"dns":{"listen":addr},"listeners":[{"port":"7892"}],"tunnels":["tcp,localhost:7893,example.test:443"]});
        apply_overrides(input.as_object_mut().unwrap(), &opts).unwrap();
        assert_eq!(input["mixed-port"], 0);
        assert_eq!(
            input["dns"]["listen"],
            if port == 1053 { addr.as_str() } else { "" }
        );
    }
}

#[cfg(unix)]
#[test]
fn provider_paths_cannot_cross_symlinks_or_alias_other_feeds() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    std::os::unix::fs::symlink(outside.path(), home.path().join("linked")).unwrap();
    let opts = base(home.path(), "p");
    let mut paths = std::collections::HashSet::new();
    for url in ["https://feed.test/a", "https://feed.test/b"] {
        let mut doc = json!({});
        for key in ["proxy-providers", "rule-providers"] {
            doc[key] = json!({
                "same": {"type":"http","url":url,"path":"linked/file.yaml"},
                "also": {"type":"http","url":url,"path":"sub/../../escape.yaml"},
                "safe": {"type":"http","url":url,"path":"sub/../cache.yaml"}
            });
        }
        apply_overrides(doc.as_object_mut().unwrap(), &opts).unwrap();
        let once = doc.clone();
        apply_overrides(doc.as_object_mut().unwrap(), &opts).unwrap();
        for key in ["proxy-providers", "rule-providers"] {
            assert_eq!(doc[key], once[key]);
            assert_eq!(doc[key]["safe"]["path"], "sub/../cache.yaml");
            for name in ["same", "also"] {
                let path = Path::new(doc[key][name]["path"].as_str().unwrap());
                assert!(path.starts_with("providers"));
                assert!(
                    path.components()
                        .all(|c| matches!(c, std::path::Component::Normal(_)))
                );
                assert!(paths.insert(path.to_owned()));
            }
        }
    }
}

fn put(home: &Path, name: &str, data: Value) {
    fs::write(home.join(name), data.to_string()).unwrap();
}

fn scripts_file(home: &Path, source: &str) {
    put(
        home,
        "profiles/scripts.json",
        json!({"version":1,"scripts":[{"id":"s","revision":"r","source":source}],"bindings":[
            {"profile":"p","mode":"script","scriptId":"s"},{"profile":"custom","mode":"script","scriptId":"gone"},
            {"profile":"pending","mode":"script"},{"profile":"legacy","mode":"standard","scriptId":"gone"}
        ]}),
    );
}

#[tokio::test]
async fn preview_enforces_platform_ownership_without_publishing_or_exposing_ipc() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    fs::create_dir(root.join("profiles")).unwrap();
    put(
        root,
        "profiles/list.json",
        json!({"profiles":[{"id":"p","contentRevision":"rev-1"},{"id":"custom","type":"custom"}]}),
    );
    scripts_file(
        root,
        r#"const main = async c => {
        if(c.rule !== undefined || !c['proxy-providers'] || c.proxies[0]['reality-opts']['short-id'] !== '0123' ||
           JSON.stringify(c.ids['short-id']) !== '["0011","00","10","1e80"]' || c.ids.another !== 83) throw Error();
        return {...c, 'external-controller':'0.0.0.0:7777',secret:'fake',tun:{enable:true,'auto-route':true},'allow-lan':true,
            mode:'global', 'find-process-mode':'always',profile:{'store-selected':true},rules:['DOMAIN,script.test,DIRECT', ...c.rules]};
    }"#,
    );
    put(
        root,
        "added-rules.json",
        json!({"revision":"r","rules":[{"id":"g","kind":"DOMAIN","payload":"global.test","target":"REJECT"}],
        "profiles":[{"profile":"p","revision":"l","rules":[{"id":"l","kind":"DOMAIN","payload":"local.test","target":"MATCH"}],"disabled":[]}]}),
    );
    put(
        root,
        "dns-overrides.json",
        json!({"revision":"dns","entries":{"ipv6":true,"nameserver":["https://1.1.1.1/dns-query"]}}),
    );
    let opts = base(root, "p");
    let profile = "proxies: [{name: 节点, type: direct, reality-opts: {short-id: 0123}}]\nids: {short-id: [0011, 00, 10, 1e80], another: 0123}\nproxy-groups: [{name: 组, type: select, proxies: [节点, DIRECT]}]\nrules: ['MATCH,组']\n";
    fs::write(&opts.config_path, profile).unwrap();
    fs::write(root.join("profiles/custom.yaml"), "rules: ['MATCH,REJECT']").unwrap();
    let cancel = CancellationToken::new();
    let candidate = compose::load(opts, &cancel).await.unwrap();
    let raw = candidate.config.raw;
    let live = candidate.options;
    assert_eq!(raw.secret, live.secret);
    assert!(
        !raw.tun.enable && !raw.tun.auto_route && !raw.profile.store_selected && !raw.allow_lan
    );
    assert_eq!(raw.external_controller, "127.0.0.1:19090");
    assert!(raw.dns.enable && raw.dns.ipv6);
    assert_eq!(raw.dns.nameserver, ["https://1.1.1.1/dns-query"]);
    assert_eq!(
        raw.rules,
        [
            "DOMAIN,local.test,组",
            "DOMAIN,global.test,REJECT",
            "DOMAIN,script.test,DIRECT",
            "MATCH,组"
        ]
    );
    let out = scripts::outbounds(root, "p", &cancel).await.unwrap();
    assert_eq!(out.nodes[0].name, "节点");
    assert_eq!(out.groups[0].name, "组");
    let preview = compose::preview(&live, "p", &cancel).await.unwrap();
    let rendered = preview.response(&live, "boot", 7);
    assert!(rendered.applied);
    assert_eq!(rendered.content_revision, "rev-1");
    assert_eq!(rendered.content_hash, live.content_hash[..12]);
    assert!(!rendered.yaml.contains(&live.secret));
    let value: Value = mahoro_common::yaml::from_str(&rendered.yaml).unwrap();
    assert_eq!(value["secret"], "");
    assert_eq!(value["find-process-mode"], "off");
    assert_eq!(value["mode"], "direct");
    assert_eq!(value["proxies"][0]["reality-opts"]["short-id"], "0123");
    let custom = compose::preview(&live, "custom", &cancel)
        .await
        .unwrap()
        .response(&live, "boot", 7);
    assert!(custom.custom_rules && !custom.applied && custom.script_identity.is_empty());
    assert_eq!(
        mahoro_common::yaml::from_str::<Value>(&custom.yaml).unwrap()["rules"],
        json!(["MATCH,REJECT"])
    );
    assert_eq!(fs::read_to_string(&live.config_path).unwrap(), profile);
    assert!(!root.join("rule-sets").exists());
    fs::write(&live.config_path, format!("{profile}# revised\n")).unwrap();
    assert!(
        !compose::preview(&live, "p", &cancel)
            .await
            .unwrap()
            .matches(&live)
    );
    assert_eq!(
        ProfileScript::read(root, "pending").unwrap().identity,
        "script"
    );
    assert!(!ProfileScript::read(root, "legacy").unwrap().enabled());
    assert_eq!(
        ProfileScript::read(root, "custom").err().unwrap(),
        "script_missing"
    );
}

#[tokio::test]
async fn legacy_script_edits_missing_sections_without_publishing_synthetic_defaults() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    fs::create_dir(root.join("profiles")).unwrap();
    put(root, "profiles/list.json", json!({"profiles":[{"id":"p"}]}));
    let opts = base(root, "p");
    let source = "rule: ignored\nproxies:\nproxy-groups:\nhosts: {keep.test: '192.0.2.1'}\n";
    fs::write(&opts.config_path, source).unwrap();
    scripts_file(
        root,
        r#"function main(c) {
        if (c.rule !== undefined || c.secret || c['external-controller'] ||
            c.dns.enable !== false || c.dns['enhanced-mode'] !== 'redir-host' ||
            !c.dns['use-hosts'] || c.dns.fallback || !c.ipv6 || c.mode !== 'rule' ||
            !c.profile['store-selected'] || !c.tun['auto-route'] || !c.sniffer['parse-pure-ip'])
            throw Error();
        c.dns.enable = true;
        c.dns['fallback-filter'].domain = ['+.example.test'];
        c.dns.nameserver.unshift('192.0.2.53');
        c.hosts['added.test'] = '192.0.2.2';
        c['proxy-groups'].push({name:'Legacy', type:'select', proxies:['DIRECT']});
        c.rules.push('MATCH,Legacy');
        return c;
    }"#,
    );
    let cancel = CancellationToken::new();
    let live = compose::load(opts, &cancel).await.unwrap();
    let raw = &live.config.raw;
    assert!(raw.dns.enable && !raw.dns.uses_fake_ip());
    assert_eq!(raw.dns.nameserver[0], "192.0.2.53");
    assert_eq!(raw.dns.fallback_filter.domain, ["+.example.test"]);
    assert!(raw.hosts.contains_key("keep.test") && raw.hosts.contains_key("added.test"));
    assert_eq!(live.config.rules[0].adapter(), "Legacy");
    let out = scripts::outbounds(root, "p", &cancel).await.unwrap();
    assert_eq!(out.groups[0].name, "Legacy");
    let preview = compose::preview(&live.options, "p", &cancel).await.unwrap();
    let yaml = preview.response(&live.options, "boot", 1).yaml;
    let rendered: Value = mahoro_common::yaml::from_str(&yaml).unwrap();
    assert_eq!(rendered["dns"]["nameserver"][0], "192.0.2.53");
    assert_eq!(rendered["rules"], json!(["MATCH,Legacy"]));
    assert!(rendered.get("sniffer").is_none() && rendered.get("tuic-server").is_none());
    assert_eq!(
        fs::read_to_string(&live.options.config_path).unwrap(),
        source
    );
}

#[tokio::test]
async fn empty_profile_sections_clear_lists_but_keep_typed_sibling_settings() {
    let home = tempfile::tempdir().unwrap();
    fs::create_dir(home.path().join("profiles")).unwrap();
    let opts = base(home.path(), "p");
    let cancel = CancellationToken::new();
    for empty in ["", "~", "null"] {
        let yaml = format!(
            "proxies: {empty}
proxy-groups: {empty}
listeners: {empty}
dns:
  enable: On
  use-hosts: Off
  fake-ip-filter: {empty}
sniffer:
  skip-domain: {empty}
  force-domain: [inspect.test]
rules: ['MATCH,REJECT']
"
        );
        fs::write(&opts.config_path, yaml).unwrap();
        let live = compose::build(opts.clone(), &cancel).await.unwrap();
        let raw = &live.config.raw;
        assert!(raw.proxies.is_empty() && raw.proxy_groups.is_empty());
        assert!(raw.dns.enable && !raw.dns.use_hosts && raw.dns.fake_ip_filter.is_empty());
        assert!(raw.sniffer.skip_domain.is_empty());
        assert_eq!(raw.sniffer.force_domain, ["inspect.test"]);
        assert_eq!(live.config.rules[0].adapter(), "REJECT");
    }
}

#[tokio::test]
async fn script_result_controls_hot_settings_without_erasing_explicit_defaults() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    fs::create_dir(root.join("profiles")).unwrap();
    put(root, "profiles/list.json", json!({"profiles":[{"id":"p"}]}));
    let opts = base(root, "p");
    fs::write(
        &opts.config_path,
        "ipv6: yes\ndns: {use-hosts: true}\nsniffer: {enable: false}\ncustom: {enabled: NO}\n",
    )
    .unwrap();
    scripts_file(
        root,
        r#"function main(c) {
            c.ipv6 = 'Off';
            c['tcp-concurrent'] = 'Y';
            c.profile['store-fake-ip'] = 'ON';
            c.dns.enable = 'yes';
            c.dns['fallback-filter'].domain = ['+.test'];
            c.rules = ['MATCH,REJECT'];
            return c;
        }"#,
    );
    let cancel = CancellationToken::new();
    let live = compose::load(opts, &cancel).await.unwrap();
    let restored = GeneralSettings::initial();
    assert!(!live.baseline.effective_ipv6(&restored));
    assert!(live.baseline.effective_tcp_concurrent(&restored));
    assert!(live.baseline.store_fake_ip);
    let raw = &live.config.raw;
    assert!(!raw.ipv6 && raw.tcp_concurrent && raw.profile.store_fake_ip);
    assert!(raw.dns.enable && !raw.dns.uses_fake_ip());
    let preview = compose::preview(&live.options, "p", &cancel).await.unwrap();
    let yaml = preview.response(&live.options, "boot", 1).yaml;
    let doc: Value = mahoro_common::yaml::from_str(&yaml).unwrap();
    assert_eq!(doc["custom"]["enabled"], "NO");
    assert_eq!(doc["sniffer"], json!({"enable":false}));
    assert_eq!(doc["dns"]["use-hosts"], true);
    assert_eq!(doc["dns"]["fallback-filter"], json!({"domain":["+.test"]}));
}

#[tokio::test]
async fn script_preserves_explicit_overrides_and_user_maps_between_runs() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    fs::create_dir(root.join("profiles")).unwrap();
    let opts = base(root, "p");
    fs::write(
        &opts.config_path,
        r#"
ipv6: NO
dns:
  enable: Yes
  use-hosts: off
  ipv6-timeout: 0
  fake-ip-filter:
  fallback-filter: {geoip: false, domain: []}
  nameserver-policy: {z.test: '192.0.2.2', a.test: '192.0.2.3'}
sniffer: {skip-domain: [keep.test]}
custom: {enable: NO}
proxies: [{name: NO, type: direct}]
rules: ['MATCH,NO']
"#,
    )
    .unwrap();
    scripts_file(
        root,
        r#"function main(c) {
        const d = c.dns, f = d['fallback-filter'];
        if (c.ipv6 !== false || d.enable !== true || d['use-hosts'] !== false ||
            d['ipv6-timeout'] !== 0 || d['fake-ip-filter'].length || f.geoip !== false ||
            f['geoip-code'] !== 'CN' || f.domain.length || c.custom.enable !== 'NO' ||
            c.proxies[0].name !== 'NO' || Object.keys(d['nameserver-policy']).join() !== 'z.test,a.test')
            throw Error();
        c.sniffer['skip-domain'].push('new.test');
        c.profile['store-fake-ip'] = true;
        d['fallback-filter']['geoip-code'] = 'JP';
        return c;
    }"#,
    );
    let cancel = CancellationToken::new();
    let live = compose::load(opts, &cancel).await.unwrap();
    let next = compose::ProfileDraft::reopen(live.options.clone(), &cancel)
        .await
        .unwrap()
        .build(&cancel)
        .await
        .unwrap();
    for candidate in [live, next] {
        let raw = candidate.config.raw;
        assert!(!raw.ipv6 && !raw.dns.use_hosts && !raw.dns.uses_fake_ip());
        assert!(raw.dns.fake_ip_filter.is_empty() && !raw.dns.fallback_filter.geoip);
        assert_eq!(raw.dns.fallback_filter.geoip_code, "JP");
        assert_eq!(raw.sniffer.skip_domain, ["keep.test", "new.test"]);
        assert!(candidate.baseline.store_fake_ip);
    }
}

#[tokio::test]
async fn preview_rejects_bad_paths_secrets_yaml_scripts_and_custom_tun() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    fs::create_dir(root.join("profiles")).unwrap();
    let opts = base(root, "p");
    let cancel = CancellationToken::new();
    for (id, code) in [("../p", "preview_invalid_profile"), ("p", "not_found")] {
        assert_eq!(
            compose::preview(&opts, id, &cancel)
                .await
                .err()
                .unwrap()
                .to_string(),
            code
        );
    }
    for (body, code) in [
        ("secret: [broken-secret", "invalid_yaml"),
        ("listeners: [{type: tun}]", "preview_custom_tun"),
    ] {
        fs::write(&opts.config_path, body).unwrap();
        assert_eq!(
            compose::preview(&opts, "p", &cancel)
                .await
                .err()
                .unwrap()
                .to_string(),
            code
        );
    }
    fs::write(&opts.config_path, "rules: ['MATCH,REJECT']").unwrap();
    scripts_file(
        root,
        "const main = () => {throw Error('private-script-marker')}",
    );
    let error = compose::preview(&opts, "p", &cancel)
        .await
        .err()
        .unwrap()
        .to_string();
    assert!(error.starts_with("script_execution") && !error.contains("private-script-marker"));
    cancel.cancel();
    assert_eq!(
        compose::preview(&opts, "p", &cancel)
            .await
            .err()
            .unwrap()
            .to_string(),
        "script_canceled"
    );
}

#[test]
fn settings_staging_is_atomic_bounded_and_does_not_serialize_runtime_secrets() {
    let home = tempfile::tempdir().unwrap();
    let path = home.path().join("general-settings.json");
    fs::write(&path, "old").unwrap();
    let tmp = stage_settings(&path, &GeneralSettings::initial()).unwrap();
    assert_eq!(fs::read_to_string(&path).unwrap(), "old");
    let temp_path = tmp.to_path_buf();
    drop(tmp);
    assert!(!temp_path.exists());
    assert!(stage_settings(&path, &"x".repeat(PROFILE_SETTINGS_LIMIT)).is_err());
    stage_settings(&path, &GeneralSettings::initial())
        .unwrap()
        .persist(&path)
        .unwrap();
    let saved: GeneralSettings = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
    assert_eq!(saved.revision, "default");
    let opts: StartOptions = serde_json::from_value(json!({"homeDir":"sandbox","configPath":"p","trafficAppAttribution":true,"allowLan":false,"script":{"source":"bad"}})).unwrap();
    assert!(opts.traffic_app_attribution);
    assert_eq!(opts.allow_lan, Some(false));
    assert!(!opts.script.enabled());
    assert!(
        serde_json::to_value(&opts)
            .unwrap()
            .get("general")
            .is_none()
    );
}

#[test]
fn mitm_paths_are_confined_inside_dedicated_sandbox_subdirectories() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    let opts = base(root, "p");

    let mut allowed = json!({
        "mitm": {
            "enable": true,
            "ca-cert": "mitm/ca.crt",
            "ca-key": "mitm/ca.key",
            "hostname": ["example.test"]
        },
        "map-local": [
            {"match": "^https://example\\.test/a$", "path": "mitm/map-local/a.json"},
            {"match": "^https://example\\.test/dir/", "path": "mitm/map-local"},
            {"match": "^https://example\\.test/b$", "body": "inline"}
        ],
        "scripts": [
            {"name": "local", "type": "http-request", "match": "^https://example\\.test/", "script-path": "mitm/scripts/a.js"},
            {"name": "cached", "type": "http-request", "match": "^https://example\\.test/", "script-path": "scripts/b.js"},
            {"name": "remote", "type": "http-request", "match": "^https://example\\.test/", "script-path": "https://cdn.example.test/s.js"}
        ],
        "modules": [
            {"name": "m1", "path": "mitm/modules/a.sgmodule"},
            {"name": "m2", "path": "modules/b.plugin"},
            {"name": "m3", "url": "https://cdn.example.test/c.sgmodule"}
        ]
    });
    apply_overrides(allowed.as_object_mut().unwrap(), &opts).unwrap();

    // 默认根目录 CA 与内联 PEM / base64 均放行。
    let mut inline = json!({
        "mitm": {
            "enable": true,
            "ca-cert": "mitm-ca.crt",
            "ca-key": "mitm-ca.key"
        }
    });
    apply_overrides(inline.as_object_mut().unwrap(), &opts).unwrap();
    let mut inline_p12 = json!({
        "mitm": {
            "enable": true,
            "ca-p12": "base64:MIIBAg=="
        }
    });
    apply_overrides(inline_p12.as_object_mut().unwrap(), &opts).unwrap();

    for mut bad in [
        json!({"mitm": {"enable": true, "ca-cert": "profiles/list.json", "ca-key": "mitm/ca.key"}}),
        json!({"mitm": {"enable": true, "ca-cert": "mitm/../runtime.json", "ca-key": "mitm/ca.key"}}),
        json!({"mitm": {"enable": true, "ca-p12": "/etc/passwd"}}),
        json!({"map-local": [{"match": "^https://example\\.test/", "path": "runtime.json"}]}),
        json!({"map-local": [{"match": "^https://example\\.test/", "path": "mitm-ca.key"}]}),
        json!({"map-local": [{"match": "^https://example\\.test/", "path": "mitm/ca.key"}]}),
        json!({"map-local": [{"match": "^https://example\\.test/", "path": "mitm/map-local/../ca.key"}]}),
        json!({"scripts": [{"name": "s", "type": "http-request", "match": ".*", "script-path": "profiles/p.yaml"}]}),
        json!({"modules": [{"name": "m", "path": "../outside.sgmodule"}]}),
    ] {
        assert_eq!(
            apply_overrides(bad.as_object_mut().unwrap(), &opts).unwrap_err(),
            "mitm_invalid_path",
            "should reject {bad}"
        );
    }

    #[cfg(unix)]
    {
        use std::os::unix::fs::symlink;
        fs::create_dir_all(root.join("mitm/map-local")).unwrap();
        fs::write(root.join("runtime.json"), "{\"secret\":\"s\"}").unwrap();
        symlink(
            root.join("runtime.json"),
            root.join("mitm/map-local/leak.json"),
        )
        .unwrap();
        let mut linked = json!({
            "map-local": [{"match": "^https://example\\.test/", "path": "mitm/map-local/leak.json"}]
        });
        assert_eq!(
            apply_overrides(linked.as_object_mut().unwrap(), &opts).unwrap_err(),
            "mitm_invalid_path"
        );
    }
}

#[tokio::test]
async fn local_module_cannot_reference_script_outside_sandbox() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    fs::create_dir_all(root.join("profiles")).unwrap();
    fs::create_dir_all(root.join("mitm/modules")).unwrap();
    fs::write(root.join("runtime.json"), "const secret = 1;").unwrap();
    fs::write(
        root.join("mitm/modules/escape.sgmodule"),
        "#!name=escape\n[Script]\nsteal = type=http-request,pattern=^https://example\\.test/,script-path=runtime.json\n",
    )
    .unwrap();
    let opts = base(root, "p");
    fs::write(
        &opts.config_path,
        "modules:\n  - {name: escape, path: mitm/modules/escape.sgmodule}\nrules: ['MATCH,DIRECT']\n",
    )
    .unwrap();
    let err = compose::load(opts, &CancellationToken::new())
        .await
        .err()
        .unwrap()
        .to_string();
    assert_eq!(err, "mitm_invalid_path");
}
