use std::{fs, net::IpAddr, path::Path, sync::Arc};

use ark_config::{
    Authentication, CoreOverrides, GeneralSettings, Ports, SettingsRequest,
    dns::{self, DnsSettings},
    mitm::MitmSettings,
    options::StartOptions,
    rulesets::{RuleSetCatalog, RuleSetRequest},
    scripts::ScriptApplyRequest,
};
use ark_ctrl::Commands;
use http::StatusCode;
use serde_json::{Value, json};
use tempfile::tempdir;

use super::{AddedRulesUpdate, BackupApplyRequest};
use crate::Engine;

const SOURCE: &str = "global-ua: original\nexternal-controller: 127.0.0.1:9876\nhosts: {local.test: 192.0.2.1}\ndns: {enable: true, use-system-hosts: false, nameserver: ['rcode://success']}\nrules: ['MATCH,DIRECT']\n";

async fn start(home: &Path) -> Arc<Engine> {
    fs::create_dir(home.join("profiles")).unwrap();
    fs::create_dir(home.join("profile-work")).unwrap();
    fs::write(home.join("profiles/list.json"), r#"{"current":"p","profiles":[{"id":"p","contentRevision":"source"},{"id":"custom","type":"custom"}]}"#).unwrap();
    let config_path = home.join("profile-work/incoming.yaml");
    fs::write(&config_path, SOURCE).unwrap();
    let options = StartOptions {
        home_dir: home.into(),
        profile: "p".into(),
        config_path: config_path.clone(),
        controller: "127.0.0.1:0".into(),
        secret: "local-test-controller".into(),
        ..Default::default()
    };
    let engine = Engine::start(options, Arc::new(Commands::default()))
        .await
        .unwrap();
    fs::rename(config_path, home.join("profiles/p.yaml")).unwrap();
    engine
}

fn request<T>(engine: &Engine, previous: &str, settings: T) -> SettingsRequest<T> {
    SettingsRequest {
        boot_id: engine.view().status.boot_id.clone(),
        expected_revision: previous.into(),
        settings,
    }
}

fn rule_lines(view: &crate::View) -> Vec<String> {
    view.tunnel
        .rules_info()
        .into_iter()
        .map(|rule| {
            let kind = rule.rule_type.to_ascii_uppercase();
            if rule.payload.is_empty() {
                format!("{kind},{}", rule.proxy)
            } else {
                format!("{kind},{},{}", rule.payload, rule.proxy)
            }
        })
        .collect()
}

#[tokio::test]
async fn dns_reopens_renamed_candidate_and_rolls_back_on_publish_failure() {
    let home = tempdir().unwrap();
    let engine = start(home.path()).await;
    let before = engine.view();
    let file = home.path().join(dns::FILE_NAME);
    let mut dns = DnsSettings {
        revision: "rejected".into(),
        ..Default::default()
    };
    dns.entries.respect_rules = Some(true);
    let err = engine
        .update_dns_overrides(request(&engine, "default", dns.clone()))
        .await
        .unwrap_err();
    assert_eq!(err.message, dns::PROXY_SERVERS_REQUIRED);
    assert!(!file.exists());

    dns.entries.respect_rules = None;
    dns.entries.nameserver = Some(vec!["192.0.2.53".into()]);
    fs::create_dir(&file).unwrap();
    let err = engine
        .update_dns_overrides(request(&engine, "default", dns.clone()))
        .await
        .unwrap_err();
    assert_eq!(err.message, "dns_override_io");
    assert_eq!(engine.view().options.dns.revision, "default");
    assert_eq!(engine.view().raw.dns.nameserver, ["rcode://success"]);
    assert_eq!(
        engine.view().status.config_revision,
        before.status.config_revision
    );
    fs::remove_dir(&file).unwrap();

    dns.revision = "accepted".into();
    engine
        .update_dns_overrides(request(&engine, "default", dns.clone()))
        .await
        .unwrap();
    let saved: DnsSettings = serde_json::from_slice(&fs::read(&file).unwrap()).unwrap();
    assert!(saved == dns);
    let view = engine.view();
    assert_eq!(view.raw.dns.nameserver, ["192.0.2.53"]);
    assert_eq!(
        view.options.config_path,
        home.path().join("profiles/p.yaml")
    );
    assert_eq!(
        view.status.config_revision,
        before.status.config_revision + 1
    );
    for expected in ["default", "accepted"] {
        let err = engine
            .update_dns_overrides(request(&engine, expected, dns.clone()))
            .await
            .unwrap_err();
        assert_eq!(err.status, StatusCode::CONFLICT);
        assert_eq!(err.message, "dns_override_conflict");
    }
    engine.stop().await.unwrap();
}

#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
#[tokio::test]
async fn failed_persistence_and_listener_rollback_retire_forwarding_until_restart() {
    use std::{net::TcpListener, os::fd::AsRawFd, os::unix::net::UnixDatagram};

    let home = tempdir().unwrap();
    let engine = start(home.path()).await;
    let reservation = TcpListener::bind("127.0.0.1:0").unwrap();
    let dns = reservation.local_addr().unwrap();
    let udp = std::net::UdpSocket::bind(dns).unwrap();
    let mut settings = DnsSettings {
        revision: "original".into(),
        ..Default::default()
    };
    settings.entries.listen = Some(dns.to_string());
    engine
        .update_dns_overrides(request(&engine, "default", settings))
        .await
        .unwrap();
    let (tun, owner) = UnixDatagram::pair().unwrap();
    let boot = engine.view();
    engine
        .update_vpn_state("started", "preparing", true)
        .await
        .unwrap();
    drop((reservation, udp));
    engine
        .attach_tun(
            tun.as_raw_fd(),
            crate::TunNetworkOptions::default(),
            &boot.status.boot_id,
            "p",
            boot.status.config_revision,
        )
        .await
        .unwrap();
    engine
        .update_vpn_state("started", "running", true)
        .await
        .unwrap();
    let base = engine.view();
    assert!(base.status.listeners_open);
    let mut next = (*base.options).clone();
    next.dns.revision = "candidate".into();
    next.dns.entries.listen = None;
    let file = home.path().join(dns::FILE_NAME);
    let staged = super::Staged::new(file.clone(), &next.dns).unwrap();
    let change = super::profile_change(&base, next, true).await.unwrap();
    let (claim, held) = std::sync::mpsc::channel();
    // 持久化是候选已绑定、旧端口已释放的确定时刻；同时制造改名失败和旧端口丢失。
    let err = engine
        .commit_change(&base, change, move || {
            claim.send(TcpListener::bind(dns).unwrap()).unwrap();
            fs::remove_file(&staged.temp).unwrap();
            staged.persist()
        })
        .await
        .unwrap_err();
    assert_eq!(err.message, "profile_settings_io");
    drop(held.try_recv().unwrap());
    let failed = engine.view();
    assert_eq!(failed.status.forward, "failed");
    assert!(!failed.status.listeners_open && !failed.status.tun_attached);
    assert_eq!(failed.status.started_at, 0);
    assert_eq!(failed.status.config_revision, base.status.config_revision);
    assert_eq!(failed.options.dns.revision, "original");
    let saved: DnsSettings = serde_json::from_slice(&fs::read(file).unwrap()).unwrap();
    assert_eq!(saved.revision, "original");
    assert!(
        !failed
            .tunnel
            .allows_inbound(mahoro_common::metadata::InboundType::Tun)
    );
    owner.send(b"owned").unwrap();
    assert_eq!(tun.recv(&mut [0; 5]).unwrap(), 5);
    assert_eq!(
        engine
            .attach_tun(
                tun.as_raw_fd(),
                crate::TunNetworkOptions::default(),
                &boot.status.boot_id,
                "p",
                boot.status.config_revision,
            )
            .await
            .unwrap_err(),
        "listener rollback failed"
    );
    assert_eq!(engine.stop().await.unwrap_err(), "listener rollback failed");
}

#[tokio::test]
async fn general_live_changes_preserve_the_running_source_and_restore_its_baseline() {
    let home = tempdir().unwrap();
    let engine = start(home.path()).await;
    let revision = engine.view().status.config_revision;
    assert!(engine.view().raw.unified_delay);
    fs::write(home.path().join("profiles/p.yaml"), "rules: [broken").unwrap();
    let mut change = GeneralSettings {
        revision: "conflict".into(),
        ports: Some(Ports {
            mixed: 9876,
            ..Default::default()
        }),
        controller_from_profile: true,
        controller_secret: "panel-test".into(),
        ..GeneralSettings::initial()
    };
    let err = engine
        .update_general_settings(request(&engine, "default", change.clone()))
        .await
        .unwrap_err();
    assert_eq!(err.status, StatusCode::CONFLICT);
    assert_eq!(err.message, "general_settings_port_busy");
    change.revision = "live".into();
    change.controller_secret.clear();
    change.authentication = Some(Authentication {
        enabled: true,
        username: "user".into(),
        password: "pass".into(),
    });
    change.hosts = Some([("local.test".into(), vec!["192.0.2.2".into()])].into());
    change.user_agent = "overridden".into();
    change.append_system_dns = true;
    change.log_level = "warning".into();
    change.core_overrides = Some(CoreOverrides {
        tcp_concurrent: Some(true),
        unified_delay: Some(false),
        ipv6: Some(false),
        ..Default::default()
    });
    engine
        .update_general_settings(request(&engine, "default", change.clone()))
        .await
        .unwrap();
    let live = engine.view();
    assert_eq!(live.status.config_revision, revision);
    assert_eq!(live.raw.mixed_port, 9876);
    assert!(live.raw.authentication == ["user:pass"] && live.raw.skip_auth_prefixes.is_empty());
    assert_eq!(live.raw.log_level.as_str(), "warning");
    assert_eq!(live.raw.global_ua, "overridden");
    assert!(live.raw.tcp_concurrent && !live.raw.ipv6 && !live.raw.unified_delay);
    assert_eq!(live.raw.dns.nameserver, ["rcode://success", "system://"]);
    let answer = live
        .tunnel
        .resolver()
        .resolve_real_ip("local.test")
        .await
        .unwrap();
    assert_eq!(answer.ips, [IpAddr::from([192, 0, 2, 2])]);

    let file = home.path().join("general-settings.json");
    fs::remove_file(&file).unwrap();
    fs::create_dir(&file).unwrap();
    let restore = GeneralSettings {
        revision: "restored".into(),
        ports: change.ports.clone(),
        authentication: change.authentication.clone(),
        ..GeneralSettings::initial()
    };
    let err = engine
        .update_general_settings(request(&engine, "live", restore.clone()))
        .await
        .unwrap_err();
    assert_eq!(err.message, "general_settings_io");
    assert_eq!(engine.view().raw.global_ua, "overridden");
    assert_eq!(engine.view().options.general.revision, "live");
    let retained = engine.view();
    assert!(!retained.raw.unified_delay);
    assert_eq!(
        retained
            .tunnel
            .resolver()
            .resolve_real_ip("local.test")
            .await
            .unwrap()
            .ips,
        [IpAddr::from([192, 0, 2, 2])]
    );
    fs::remove_dir(&file).unwrap();
    engine
        .update_general_settings(request(&engine, "live", restore))
        .await
        .unwrap();
    let view = engine.view();
    assert_eq!(view.raw.global_ua, "original");
    assert!(view.raw.unified_delay);
    assert_eq!(view.raw.dns.nameserver, ["rcode://success"]);
    assert_eq!(view.status.config_revision, revision);
    let answer = view
        .tunnel
        .resolver()
        .resolve_real_ip("local.test")
        .await
        .unwrap();
    assert_eq!(answer.ips, [IpAddr::from([192, 0, 2, 1])]);
    let err = engine
        .update_general_settings(request(&engine, "restored", GeneralSettings::initial()))
        .await
        .unwrap_err();
    assert_eq!(err.message, "general_settings_apply_failed");
    assert_eq!(engine.view().raw.mixed_port, 9876);

    // 开关流量统计在原地提交，不重建隧道也不推进配置代次。
    assert!(engine.usage.is_enabled());
    let disable_usage = GeneralSettings {
        revision: "usage-off".into(),
        ports: change.ports.clone(),
        authentication: change.authentication.clone(),
        traffic_statistics: Some(false),
        ..GeneralSettings::initial()
    };
    engine
        .update_general_settings(request(&engine, "restored", disable_usage))
        .await
        .unwrap();
    assert_eq!(engine.view().status.config_revision, revision);
    assert!(!engine.usage.is_enabled());
    assert_eq!(
        engine.usage.snapshot().unwrap_err().message,
        "usage_disabled"
    );
    let enable_usage = GeneralSettings {
        revision: "usage-on".into(),
        ports: change.ports,
        authentication: change.authentication,
        traffic_statistics: Some(true),
        ..GeneralSettings::initial()
    };
    engine
        .update_general_settings(request(&engine, "usage-off", enable_usage))
        .await
        .unwrap();
    assert_eq!(engine.view().status.config_revision, revision);
    assert!(engine.usage.is_enabled());
    assert!(engine.usage.snapshot().is_ok());

    engine.stop().await.unwrap();
}

#[tokio::test(start_paused = true)]
async fn stop_persists_the_last_delta_of_live_and_already_closed_connections() {
    use mahoro_common::metadata::{InboundType, Metadata, Network};
    use mahoro_core::stats::NewTrackerParams;

    let home = tempdir().unwrap();
    let engine = start(home.path()).await;
    let stats = engine.view().tunnel.stats().clone();
    let track = || {
        stats.track(NewTrackerParams {
            metadata: Metadata {
                host: "cdn.example.test".into(),
                inbound_type: InboundType::Tun,
                network: Network::Tcp,
                ..Default::default()
            },
            chains: vec!["DIRECT".into()],
            provider_chains: Vec::new(),
            rule: String::new(),
            rule_payload: String::new(),
            initial_upload: 0,
            initial_download: 0,
            push_to_manager: true,
        })
    };
    let live = track();
    let closed = track();
    live.record_upload(7);
    closed.record_download(11);
    engine.usage.snapshot().unwrap();
    live.record_upload(13);
    closed.record_download(17);
    closed.close();
    engine.stop().await.unwrap();

    let file = fs::read(home.path().join(ark_usage::FILE_NAME)).unwrap();
    let doc: Value = serde_json::from_slice(&file).unwrap();
    // 真正的 UTC 时钟可能恰好跨过小时边界，合计所有桶而不是假定只有一个。
    for field in ["domains", "outbounds"] {
        let lines = doc["hourBreakdowns"]
            .as_array()
            .unwrap()
            .iter()
            .flat_map(|hour| hour[field].as_array().unwrap());
        let total = lines.fold((0, 0), |(up, down), line| {
            (
                up + line["upload"].as_i64().unwrap(),
                down + line["download"].as_i64().unwrap(),
            )
        });
        assert_eq!(total, (20, 28), "{field}");
    }
}

#[tokio::test(start_paused = true)]
async fn traffic_rates_survive_mitm_reload_without_usage_history() {
    let home = tempdir().unwrap();
    let engine = start(home.path()).await;
    engine.usage.set_enabled(false).await.unwrap();
    // 虚拟时钟越过整秒边界，避免断言和采样任务在同一时刻唤醒。
    let window = std::time::Duration::from_millis(1050);
    let stats = engine.view().tunnel.stats().clone();

    for (previous, revision, enabled) in [("default", "on", true), ("on", "off", false)] {
        let settings = MitmSettings {
            revision: revision.into(),
            enabled,
            hostname: vec!["managed.test".into()],
            ..Default::default()
        };
        engine
            .update_mitm_settings(request(&engine, previous, settings))
            .await
            .unwrap();
        let view = engine.view();
        let current = view.tunnel.stats();
        let down = if enabled { 4096 } else { 8192 };
        current.push_uploaded(1024);
        current.push_downloaded(down);
        tokio::time::sleep(window).await;
        let rate = current.now();
        assert_eq!((rate.up, rate.down), (1024, down));
    }

    tokio::time::sleep(window).await;
    let idle = stats.now();
    assert_eq!((idle.up, idle.down), (0, 0));
    assert_eq!(stats.total(), (2048, 12288));

    engine.stop().await.unwrap();
    stats.push_downloaded(512);
    tokio::time::sleep(window).await;
    assert_eq!(stats.now().down, 0);
}

fn rules(value: Value) -> AddedRulesUpdate {
    serde_json::from_value(value).unwrap()
}

fn apply(engine: &Engine, identity: &str, revision: Option<&str>) -> ScriptApplyRequest {
    ScriptApplyRequest {
        boot_id: engine.view().status.boot_id.clone(),
        profile: "p".into(),
        identity: identity.into(),
        standard_revision: revision.map(String::from),
    }
}

#[tokio::test]
async fn rule_drafts_script_identity_and_preview_follow_the_applied_generation() {
    let home = tempdir().unwrap();
    let engine = start(home.path()).await;
    let globals =
        json!([{"id":"global", "kind":"DOMAIN", "payload":"global.test", "target":"REJECT"}]);
    let initial = rules(json!({"revision":"all", "rules":globals}));
    engine
        .update_added_rules(request(&engine, "default", initial))
        .await
        .unwrap();
    let before = engine.view();
    assert!(before.raw.rules.is_empty());
    assert_eq!(
        rule_lines(&before),
        ["DOMAIN,global.test,REJECT", "MATCH,DIRECT"]
    );
    let mut entry = json!({"profile":"p", "revision":"local", "disabled":["global"],
        "rules":[{"id":"local", "kind":"DOMAIN", "payload":"local.test", "target":"MATCH"}]});
    let update =
        |entry: &Value| rules(json!({"revision":"draft", "rules":globals, "profiles":[entry]}));
    engine
        .update_added_rules(request(&engine, "all", update(&entry)))
        .await
        .unwrap();
    assert_eq!(
        engine.view().status.config_revision,
        before.status.config_revision
    );
    let preview = engine.build_profile_preview("p").await.unwrap();
    assert!(!preview.applied && preview.yaml.contains("DOMAIN,local.test,DIRECT"));
    assert_eq!(preview.content_revision, "source");
    assert!(!preview.yaml.contains(&before.options.secret));
    assert_eq!(
        engine
            .build_profile_preview("missing")
            .await
            .err()
            .unwrap()
            .status,
        StatusCode::NOT_FOUND
    );
    entry["disabled"] = json!([]);
    let mut stale = update(&entry);
    stale.revision = "stale".into();
    let err = engine
        .update_added_rules(request(&engine, "draft", stale))
        .await
        .unwrap_err();
    assert_eq!(err.message, "profile_settings_conflict");
    let err = engine
        .apply_profile_script(apply(&engine, "", Some("obsolete")))
        .await
        .unwrap_err();
    assert_eq!(err.status, StatusCode::CONFLICT);
    engine
        .apply_profile_script(apply(&engine, "", Some("local")))
        .await
        .unwrap();
    let applied = engine.view();
    assert!(applied.raw.rules.is_empty());
    assert_eq!(
        rule_lines(&applied),
        ["DOMAIN,local.test,DIRECT", "MATCH,DIRECT"]
    );
    engine
        .apply_profile_script(apply(&engine, "", Some("local")))
        .await
        .unwrap();
    let removed = rules(json!({"revision":"removed", "rules":[]}));
    engine
        .update_added_rules(request(&engine, "draft", removed))
        .await
        .unwrap();
    let view = engine.view();
    assert_eq!(view.status.config_revision, applied.status.config_revision);
    assert!(
        view.options
            .profile_rules
            .as_ref()
            .unwrap()
            .disabled
            .is_empty()
    );
    assert!(
        view.options
            .added_rules
            .for_profile("p")
            .unwrap()
            .disabled
            .is_empty()
    );
    assert!(engine.build_profile_preview("p").await.unwrap().applied);

    let save = |revision: &str, source: &str| {
        fs::write(
            home.path().join("profiles/scripts.json"),
            json!({"version":1,
            "scripts":[{"id":"s", "revision":revision, "source":source}],
            "bindings":[{"profile":"p", "mode":"script", "scriptId":"s"}]})
            .to_string(),
        )
        .unwrap();
    };
    save("bad", "function main(c) { throw Error('private-marker'); }");
    let err = engine
        .apply_profile_script(apply(&engine, "script:s:bad", None))
        .await
        .unwrap_err();
    assert!(err.message.starts_with("script_execution") && !err.message.contains("private-marker"));
    assert_eq!(
        engine.view().status.config_revision,
        applied.status.config_revision
    );
    save(
        "good",
        "function main(c) { c['proxy-groups']=[{name:'Route',type:'select',proxies:['DIRECT']}]; c.rules=['mAtCh,Route,no-resolve']; return c; }",
    );
    let outbounds = engine.script_outbounds("p").await.unwrap();
    assert_eq!(outbounds.groups[0].name, "Route");
    engine
        .apply_profile_script(apply(&engine, "script:s:good", None))
        .await
        .unwrap();
    assert_eq!(
        rule_lines(&engine.view()),
        ["DOMAIN,local.test,Route", "MATCH,Route"]
    );
    assert!(engine.build_profile_preview("p").await.unwrap().applied);
    engine.stop().await.unwrap();
}

#[tokio::test]
async fn rule_sets_publish_only_after_storage_and_runtime_accept_the_version() {
    let dir = tempdir().unwrap();
    let home = dir.path();
    let engine = start(home).await;
    let initial = engine.view();
    let import = |previous: &str, revision: &str| -> RuleSetRequest {
        serde_json::from_value(
            json!({"bootId": initial.status.boot_id, "expectedRevision": previous,
            "revision":revision, "candidate":revision, "action":"save",
            "item":{"id":"demo", "name":"Demo", "behavior":"domain", "format":"yaml"}}),
        )
        .unwrap()
    };
    fs::write(
        home.join("profile-work/first.ruleset"),
        "payload: [first.test]\n",
    )
    .unwrap();
    let storage = engine.portable_lock(false).await.unwrap();
    let err = engine
        .change_rule_set(import("default", "first"))
        .await
        .unwrap_err();
    assert_eq!(err.status, StatusCode::CONFLICT);
    assert!(!home.join("rule-sets/demo.first.source").exists());
    drop(storage);
    engine
        .change_rule_set(import("default", "first"))
        .await
        .unwrap();
    assert_eq!(
        engine.view().status.config_revision,
        initial.status.config_revision
    );
    let uses = json!([{"id":"r", "kind":"RULE-SET", "payload":"demo", "target":"REJECT"}]);
    let draft = rules(
        json!({"revision":"draft", "rules":[], "profiles":[{"profile":"p", "revision":"local", "disabled":[], "rules":uses}]}),
    );
    engine
        .update_added_rules(request(&engine, "default", draft))
        .await
        .unwrap();
    let delete = || {
        let mut req = import("first", "delete");
        req.action = "delete".into();
        req
    };
    let err = engine.change_rule_set(delete()).await.unwrap_err();
    assert_eq!(err.status, StatusCode::CONFLICT);
    assert_eq!(err.message, "rule_set_in_use");
    engine
        .apply_profile_script(apply(&engine, "", Some("local")))
        .await
        .unwrap();
    let remove = rules(json!({"revision":"removed", "rules":[], "profiles":[]}));
    engine
        .update_added_rules(request(&engine, "draft", remove))
        .await
        .unwrap();
    assert!(engine.view().options.added_rules.profiles.is_empty());
    let err = engine.change_rule_set(delete()).await.unwrap_err();
    assert_eq!(err.message, "rule_set_in_use");
    let active = engine.view();
    assert_eq!(active.raw.rule_providers.len(), 1);
    fs::write(
        home.join("profile-work/bad.ruleset"),
        "payload: [https://bad.test/path]\n",
    )
    .unwrap();
    let err = engine
        .change_rule_set(import("first", "bad"))
        .await
        .unwrap_err();
    assert_eq!(err.message, "rule_set_content");
    assert_eq!(RuleSetCatalog::read(home).unwrap().revision, "first");
    fs::write(
        home.join("profile-work/next.ruleset"),
        "payload: [next.test]\n",
    )
    .unwrap();
    engine
        .change_rule_set(import("first", "next"))
        .await
        .unwrap();
    assert_eq!(
        engine.view().status.config_revision,
        active.status.config_revision + 1
    );
    assert_eq!(RuleSetCatalog::read(home).unwrap().items[0].content, "next");
    assert!(!home.join("rule-sets/demo.first.rules").exists());
    assert!(home.join("rule-sets/demo.next.rules").exists());
    engine.stop().await.unwrap();
}

#[tokio::test]
async fn backup_requires_the_restored_list_and_loads_the_new_store_including_empty_profile() {
    let home = tempdir().unwrap();
    let engine = start(home.path()).await;
    let before = engine.view();
    let profiles = home.path().join("profiles");
    fs::write(profiles.join(".backup-store"), "restored").unwrap();
    fs::write(
        profiles.join("list.json"),
        r#"{"current":"p","revision":"restored","profiles":[{"id":"p"}]}"#,
    )
    .unwrap();
    fs::write(profiles.join("p.yaml"), "rules: ['MATCH,REJECT']\n").unwrap();
    fs::write(
        profiles.join("general-settings.json"),
        r#"{"revision":"new-general","delayTimeout":5000,"logLevel":"error","captureLogs":true}"#,
    )
    .unwrap();
    let restore = |profile: &str, revision: &str| BackupApplyRequest {
        boot_id: before.status.boot_id.clone(),
        profile: profile.into(),
        revision: revision.into(),
        mode: "global".into(),
        allow_lan: Some(true),
    };
    let _storage = engine.portable_lock(true).await.unwrap();
    for invalid in [
        restore("p", "old"),
        restore("other", "restored"),
        restore("../p", "restored"),
    ] {
        let err = engine.apply_backup(invalid).await.unwrap_err();
        assert_eq!(err.message, "backup_apply");
        assert_eq!(
            engine.view().status.config_revision,
            before.status.config_revision
        );
    }
    let boot = before.status.boot_id.as_str();
    assert!(engine.diagnostics.logs(boot).is_err());
    engine.apply_backup(restore("p", "restored")).await.unwrap();
    let after = engine.view();
    let log_session = engine.diagnostics.logs(boot).unwrap();
    assert_eq!(after.options.store_generation, "restored");
    assert_eq!(after.options.general.revision, "new-general");
    assert!(after.raw.allow_lan);
    assert_eq!(rule_lines(&after), ["MATCH,REJECT"]);
    assert_eq!(after.status.boot_id, before.status.boot_id);
    assert_eq!(
        after.status.config_revision,
        before.status.config_revision + 1
    );
    fs::write(
        profiles.join("list.json"),
        r#"{"current":"","revision":"empty","profiles":[]}"#,
    )
    .unwrap();
    fs::remove_file(profiles.join("general-settings.json")).unwrap();
    engine.apply_backup(restore("", "empty")).await.unwrap();
    let empty = engine.view();
    assert!(engine.diagnostics.logs(boot).is_err());
    drop(log_session);
    assert!(empty.options.profile.is_empty() && rule_lines(&empty).is_empty());
    assert!(
        empty.options.content_hash.is_empty() && empty.options.config_path.as_os_str().is_empty()
    );
    drop(_storage);
    let dns = DnsSettings {
        revision: "saved".into(),
        ..Default::default()
    };
    engine
        .update_dns_overrides(request(&engine, "default", dns))
        .await
        .unwrap();
    assert_eq!(
        engine.view().status.config_revision,
        empty.status.config_revision
    );
    assert!(profiles.join(dns::FILE_NAME).exists());
    engine.stop().await.unwrap();
}
