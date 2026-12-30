use std::fs;
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use ark_config::{general::GeneralBaseline, options::StartOptions};
use ark_ctrl::Commands;
use http::StatusCode;
use mahoro_core::{config::parse_and_validate_at, stats::ConnectionManager, tunnel::Tunnel};
use serde_json::Value;
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::TcpListener,
    sync::mpsc,
    time::timeout,
};
use tokio_util::sync::CancellationToken;

use super::{DELAY_SLOTS, DelayRequest, Proxies, ProxyDefinitionRequest, SelectionRequest};
use crate::{Status, View};

const LIMIT: Duration = Duration::from_secs(3);

fn build(home: &Path, text: &str) -> View {
    let config = parse_and_validate_at(text.as_bytes(), home).unwrap();
    let tunnel =
        Tunnel::from_validated_config_at(&config, None, ConnectionManager::new(), home).unwrap();
    let options = StartOptions {
        home_dir: home.into(),
        profile: "fixture".into(),
        ..Default::default()
    };
    let baseline = GeneralBaseline::capture(&Default::default(), &options.dns, true).unwrap();
    View {
        status: Status {
            boot_id: "boot".into(),
            profile: options.profile.clone(),
            config_revision: 1,
            forward_revision: 1,
            revision: 1,
            forward: "running".into(),
            running: true,
            ..Default::default()
        },
        options: Arc::new(options),
        baseline: Arc::new(baseline),
        raw: Arc::new(config.raw),
        tunnel,
        cancel: CancellationToken::new(),
        forward_cancel: CancellationToken::new(),
        revision_cancel: CancellationToken::new(),
    }
}

fn selection(group: &str, name: &str, node_id: &str, operation_id: &str) -> SelectionRequest {
    SelectionRequest {
        profile: "fixture".into(),
        group: group.into(),
        name: name.into(),
        node_id: node_id.into(),
        operation_id: operation_id.into(),
        expected_boot_id: "boot".into(),
        expected_revision: 1,
        clear_pin: name.is_empty(),
        close_connections: false,
    }
}

fn definition(group: &str, id: &str) -> ProxyDefinitionRequest {
    ProxyDefinitionRequest {
        boot_id: "boot".into(),
        config_revision: 1,
        group: group.into(),
        id: id.into(),
    }
}

fn delay(group: &str, id: &str, url: &str) -> DelayRequest {
    DelayRequest {
        profile: "fixture".into(),
        group: group.into(),
        id: id.into(),
        url: url.into(),
        timeout: "5000".into(),
        expected_boot_id: "boot".into(),
        expected_revision: "1".into(),
    }
}

#[tokio::test]
async fn duplicate_members_have_independent_definitions_and_no_name_only_selection() {
    let home = tempfile::tempdir().unwrap();
    let proxies = Proxies::default();
    let view = build(
        home.path(),
        "
proxy-providers:
  a: {type: inline, payload: [{name: duplicate, type: http, server: 127.0.0.1, port: 1001}]}
  b: {type: inline, payload: [{name: duplicate, type: http, server: 127.0.0.1, port: 1002}]}
proxy-groups:
  - {name: outer, type: select, proxies: [both]}
  - {name: both, type: select, use: [a, b]}
  - {name: only-a, type: select, use: [a]}
  - {name: GLOBAL, type: select, proxies: [outer]}
rules: ['MATCH,outer']",
    );
    let graph = proxies.snapshot(&view).unwrap();
    assert_eq!(graph.groups, ["outer", "both", "only-a", "GLOBAL"]);
    let members = &graph.members["both"];
    assert_eq!(members.len(), 2);
    assert_ne!(members[0].id, members[1].id);
    assert_eq!(members[0].id, graph.members["only-a"][0].id);
    assert_eq!(graph.actual["both"], members[0].id);
    for (i, member) in members.iter().enumerate() {
        assert!(!member.selectable);
        let exported = proxies
            .definition(&view, definition("both", &member.id))
            .unwrap();
        assert_eq!(exported.provider, member.provider);
        assert_eq!(exported.definition["port"], 1001 + i);
        let (selection, publish) = proxies.select(
            &view,
            selection("both", "duplicate", &member.id, "ambiguous"),
        );
        assert_eq!(
            selection.unwrap_err().message,
            "selection_node_not_addressable"
        );
        assert!(!publish);
    }
    assert_eq!(
        proxies
            .definition(&view, definition("only-a", &members[1].id))
            .err()
            .unwrap()
            .status,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        proxies
            .panel_request(&view, "both", Some("duplicate".into()), "panel".into())
            .err()
            .unwrap()
            .status,
        StatusCode::CONFLICT
    );
    let again = proxies.snapshot(&view).unwrap();
    assert_eq!(again.members["both"][1].id, members[1].id);
}

#[tokio::test]
async fn selection_persists_once_and_replays_without_publishing_a_new_revision() {
    let home = tempfile::tempdir().unwrap();
    let proxies = Proxies::default();
    let mut view = build(
        home.path(),
        "
proxy-groups:
  - {name: manual, type: select, proxies: [DIRECT, REJECT]}
  - {name: auto, type: url-test, proxies: [DIRECT, REJECT]}
rules: ['MATCH,manual']",
    );
    let group = view.tunnel.get_proxy("manual").unwrap();
    let request = proxies
        .panel_request(&view, "manual", Some("REJECT".into()), "one".into())
        .unwrap();
    assert!(request.close_connections);
    let (failed, publish) = proxies.select(&view, request.clone());
    assert_eq!(failed.unwrap_err().message, "selection_persist_failed");
    assert!(!publish);
    assert_eq!(group.now().as_deref(), Some("DIRECT"));
    fs::create_dir(home.path().join("profiles")).unwrap();
    let (result, publish) = proxies.select(&view, request.clone());
    let result = result.unwrap();
    assert!(publish && result.changed);
    assert_eq!(result.selected_id, request.node_id);
    assert_eq!(
        proxies.selections(&view).await.unwrap().selected["manual"],
        "REJECT"
    );
    let (replay, publish) = proxies.select(&view, request.clone());
    assert!(!publish);
    assert_eq!(result, replay.unwrap());
    let graph = proxies.snapshot(&view).unwrap();
    let conflict = selection("manual", "DIRECT", &graph.proxies["DIRECT"].id, "one");
    assert_eq!(
        proxies.select(&view, conflict).0.unwrap_err().message,
        "selection_operation_conflict"
    );
    group.select("DIRECT").unwrap();
    Proxies::restore(&view.tunnel, &view.options).unwrap();
    assert_eq!(group.now().as_deref(), Some("REJECT"));
    let pin = selection("auto", "REJECT", &graph.proxies["REJECT"].id, "pin");
    assert_eq!(proxies.select(&view, pin).0.unwrap().pinned, "REJECT");
    let clear = proxies
        .panel_request(&view, "auto", None, "clear".into())
        .unwrap();
    assert_eq!(proxies.select(&view, clear).0.unwrap().pinned, "");
    assert!(
        !proxies
            .selections(&view)
            .await
            .unwrap()
            .selected
            .contains_key("auto")
    );
    view.status.config_revision += 1;
    assert_eq!(
        proxies.select(&view, request).0.unwrap_err().message,
        "selection_revision_changed"
    );
    assert_ne!(
        graph.proxies["DIRECT"].id,
        proxies.snapshot(&view).unwrap().proxies["DIRECT"].id
    );
}

#[tokio::test]
async fn deferred_restore_and_provider_replacement_keep_cached_actual_but_reject_old_requests() {
    let home = tempfile::tempdir().unwrap();
    let proxies = Proxies::default();
    let view = Arc::new(build(
        home.path(),
        "
proxy-providers:
  local: {type: file, path: members.yaml}
proxy-groups:
  - {name: manual, type: select, proxies: [DIRECT], use: [local]}
  - {name: auto, type: url-test, use: [local]}
rules: ['MATCH,manual']",
    ));
    fs::create_dir(home.path().join("profiles")).unwrap();
    fs::write(
        home.path().join("profiles/fixture.selected.json"),
        br#"{"manual":"remote","auto":"remote"}"#,
    )
    .unwrap();
    Proxies::restore(&view.tunnel, &view.options).unwrap();
    let provider = &view.tunnel.proxy_providers()["local"];
    provider
        .replace_from_bytes(b"proxies: [{name: remote, type: direct}]".to_vec())
        .await
        .unwrap();
    let graph = proxies.snapshot(&view).unwrap();
    let old = &graph.actual["auto"];
    assert_eq!(old, &graph.actual["manual"]);
    let (tx, mut changes) = mpsc::unbounded_channel();
    let current = view.clone();
    let task = proxies.watch(
        &view,
        move || current.clone(),
        Arc::default(),
        move |provider| {
            tx.send(provider).unwrap();
            std::future::ready(())
        },
    );
    provider
        .replace_from_bytes(b"proxies: [{name: remote, type: reject}]".to_vec())
        .await
        .unwrap();
    assert_eq!(timeout(LIMIT, changes.recv()).await.unwrap(), Some(true));
    let next = proxies.snapshot(&view).unwrap();
    assert_ne!(old, &next.members["auto"][0].id);
    assert_eq!(old, &next.actual["auto"]);
    assert!(next.retired[old]);
    assert_eq!(next.nodes[old].info.proxy_type.as_str(), "Direct");
    let req = selection("manual", "remote", old, "retired");
    assert_eq!(
        proxies.select(&view, req).0.unwrap_err().message,
        "selection_node_unavailable"
    );
    for group in ["auto", ""] {
        let request = delay(group, old, "http://127.0.0.1/");
        assert_eq!(
            proxies.delay(&view, request).await.unwrap_err().message,
            "delay_node_unavailable"
        );
    }
    view.cancel.cancel();
    timeout(LIMIT, task).await.unwrap().unwrap();
}

#[tokio::test]
async fn manual_delay_moves_fallback_without_a_provider_update() {
    let home = tempfile::tempdir().unwrap();
    let proxies = Proxies::default();
    let view = Arc::new(build(
        home.path(),
        "
proxy-groups:
  - {name: backup, type: fallback, proxies: [REJECT, DIRECT], url: 'http://127.0.0.1/check'}
rules: ['MATCH,backup']",
    ));
    let (tx, mut changes) = mpsc::unbounded_channel();
    let current = view.clone();
    let task = proxies.watch(
        &view,
        move || current.clone(),
        Arc::default(),
        move |provider| {
            tx.send(provider).unwrap();
            std::future::ready(())
        },
    );
    let graph = proxies.snapshot(&view).unwrap();
    let id = &graph.proxies["REJECT"].id;
    assert_eq!(&graph.actual["backup"], id);
    let request = delay("backup", id, "http://127.0.0.1/check");
    assert_eq!(
        proxies.delay(&view, request).await.unwrap_err().status,
        StatusCode::SERVICE_UNAVAILABLE
    );
    assert_eq!(timeout(LIMIT, changes.recv()).await.unwrap(), Some(false));
    let graph = proxies.snapshot(&view).unwrap();
    assert_eq!(graph.actual["backup"], graph.proxies["DIRECT"].id);
    let wire = serde_json::to_value(graph).unwrap();
    assert_eq!(
        wire["nodes"][id]["extra"]["http://127.0.0.1/check"]["history"][0]["delay"],
        0
    );
    view.cancel.cancel();
    timeout(LIMIT, task).await.unwrap().unwrap();
}

#[tokio::test]
async fn unified_delay_distinguishes_a_stalled_second_head_from_a_closed_connection() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/check", listener.local_addr().unwrap());
    let home = tempfile::tempdir().unwrap();
    let view = build(home.path(), "unified-delay: true\nrules: ['MATCH,DIRECT']");
    let proxies = Proxies::default();
    let graph = proxies.snapshot(&view).unwrap();
    let id = &graph.proxies["DIRECT"].id;
    for stall in [false, true] {
        let serve = async {
            let mut peer = BufReader::new(listener.accept().await.unwrap().0);
            for attempt in 0..2 {
                let mut head = String::new();
                while !head.ends_with("\r\n\r\n") {
                    assert_ne!(peer.read_line(&mut head).await.unwrap(), 0);
                }
                assert!(head.starts_with("HEAD /check HTTP/1.1\r\n"));
                if attempt == 0 {
                    peer.get_mut()
                        .write_all(b"HTTP/1.1 204 No Content\r\n\r\n")
                        .await
                        .unwrap();
                }
            }
            tokio::time::pause();
            tokio::time::advance(Duration::from_secs(if stall { 6 } else { 2 })).await;
            tokio::time::resume();
            if stall {
                assert_eq!(peer.read(&mut [0]).await.unwrap(), 0);
            }
        };
        let (result, ()) = timeout(Duration::from_secs(10), async {
            tokio::join!(proxies.delay(&view, delay("", id, &url)), serve)
        })
        .await
        .unwrap();
        if stall {
            assert_eq!(result.unwrap_err().status, StatusCode::GATEWAY_TIMEOUT);
            let graph = proxies.snapshot(&view).unwrap();
            assert_eq!(graph.nodes[id].extra[&url].history.last().unwrap().delay, 0);
        } else {
            assert!(result.unwrap() < 2000);
        }
    }
}

#[tokio::test]
async fn live_delay_requests_hold_slots_until_client_or_configuration_cancels() {
    timeout(LIMIT, async {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/", listener.local_addr().unwrap());
        let home = tempfile::tempdir().unwrap();
        let view = Arc::new(build(
            home.path(),
            "unified-delay: false\nrules: ['MATCH,DIRECT']",
        ));
        let proxies = Arc::new(Proxies::default());
        let graph = proxies.snapshot(&view).unwrap();
        let id = &graph.proxies["DIRECT"].id;
        let node = view.tunnel.get_proxy("DIRECT").unwrap();
        let mut requests = Vec::new();
        for _ in 0..DELAY_SLOTS {
            let proxies = proxies.clone();
            let view = view.clone();
            let req = delay("", id, &url);
            let task = tokio::spawn(async move { proxies.delay(&view, req).await });
            let peer = listener.accept().await.unwrap().0;
            requests.push((task, peer));
        }
        assert_eq!(
            proxies
                .delay(&view, delay("", id, &url))
                .await
                .unwrap_err()
                .status,
            StatusCode::TOO_MANY_REQUESTS
        );
        let (task, mut peer) = requests.pop().unwrap();
        task.abort();
        assert!(task.await.unwrap_err().is_cancelled());
        peer.read_to_end(&mut Vec::new()).await.unwrap();
        assert_eq!(proxies.slots.available_permits(), 1);
        view.cancel.cancel();
        for (task, mut peer) in requests {
            assert_eq!(
                task.await.unwrap().unwrap_err().message,
                "delay_profile_changed"
            );
            peer.read_to_end(&mut Vec::new()).await.unwrap();
        }
        assert!(node.delay_history().is_empty());
        assert_eq!(proxies.slots.available_permits(), DELAY_SLOTS);
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn only_automatic_failure_alerts_after_grace_and_switching_withdraws_it() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let home = tempfile::tempdir().unwrap();
    let mut view = build(
        home.path(),
        &format!(
            "
mode: rule
proxy-providers:
  local:
    type: inline
    payload: [{{name: local-http, type: http, server: 127.0.0.1, port: {}}}]
    health-check: {{enable: true, interval: 3600, url: 'http://127.0.0.1/check'}}
proxy-groups:
  - {{name: hidden, type: select, hidden: true, proxies: [DIRECT]}}
  - {{name: outer, type: select, proxies: [manual, DIRECT]}}
  - {{name: manual, type: select, use: [local]}}
rules: ['MATCH,outer']",
            listener.local_addr().unwrap().port()
        ),
    );
    Arc::make_mut(&mut view.options).general.notify_proxy_down = true;
    let view = Arc::new(view);
    let proxies = Proxies::default();
    let commands = Arc::new(Commands::default());
    let (tx, mut alerts) = mpsc::unbounded_channel();
    let weak = Arc::downgrade(&commands);
    commands.set_dispatcher(Some(Arc::new(move |id, name, body| {
        assert_eq!(name, "vpn/proxy-health");
        tx.send(serde_json::from_str::<Value>(body).unwrap())
            .unwrap();
        weak.upgrade().unwrap().reply(id, 200, "{}");
    })));
    let now = view.clone();
    let task = proxies.watch(
        &view,
        move || now.clone(),
        commands,
        |_| async { panic!("health changed runtime revision") },
    );
    let provider = &view.tunnel.proxy_providers()["local"];
    let mut checks = provider.subscribe_health_checks();
    let context = view.tunnel.dial_context();
    timeout(LIMIT, async {
        tokio::join!(provider.health_check(&context), async {
            drop(listener.accept().await.unwrap());
        });
        assert!(checks.is_empty());
        view.tunnel.initialize_providers().await;
        drop(listener.accept().await.unwrap());
        assert!(!checks.recv().await.unwrap().alive);
    })
    .await
    .unwrap();
    tokio::task::yield_now().await;
    tokio::time::pause();
    tokio::time::advance(Duration::from_secs(9)).await;
    assert!(alerts.is_empty());
    tokio::time::advance(Duration::from_secs(2)).await;
    let down = timeout(LIMIT, alerts.recv()).await.unwrap().unwrap();
    assert_eq!(
        down,
        serde_json::json!({"bootId":"boot", "sequence":1, "unavailable":true})
    );
    view.tunnel
        .get_proxy("outer")
        .unwrap()
        .select("DIRECT")
        .unwrap();
    proxies.published(&view);
    let clear = timeout(LIMIT, alerts.recv()).await.unwrap().unwrap();
    assert_eq!(
        clear,
        serde_json::json!({"bootId":"boot", "sequence":2, "unavailable":false})
    );
    view.cancel.cancel();
    timeout(LIMIT, task).await.unwrap().unwrap();
    view.tunnel.shutdown_providers().await;
    assert!(alerts.is_empty());
}
