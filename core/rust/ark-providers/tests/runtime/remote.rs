use super::*;
use futures_util::FutureExt;
use mahoro_core::cache::CacheStore;
use mahoro_rules::geodata::router::DomainMatcher;
use std::fs;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};

async fn request(listener: &TcpListener) -> (String, TcpStream) {
    let mut stream = BufReader::new(listener.accept().await.unwrap().0);
    let mut header = String::new();
    while !header.ends_with("\r\n\r\n") {
        assert_ne!(stream.read_line(&mut header).await.unwrap(), 0);
    }
    let path = header.split_ascii_whitespace().nth(1).unwrap().to_owned();
    (path, stream.into_inner())
}

async fn reply(mut conn: TcpStream, status: &str, body: &str, usage: &str) {
    let response = format!(
        "HTTP/1.1 {status}\r\nConnection: close\r\nContent-Length: {}\r\nSubscription-Userinfo: {usage}\r\n\r\n{body}",
        body.len()
    );
    conn.write_all(response.as_bytes()).await.unwrap();
}

fn config(listener: &TcpListener) -> String {
    let addr = listener.local_addr().unwrap();
    format!("find-process-mode: 'off'
proxy-providers:
  shared: {{type: http, path: nodes, url: 'http://{addr}/nodes', interval: 3600, header: {{User-Agent: [fixture-a]}}}}
rule-providers:
  shared: {{type: http, path: domains, url: 'http://{addr}/domains', interval: 86400, behavior: domain, format: text}}
rules: ['MATCH,DIRECT']")
}

#[tokio::test]
async fn automatic_updates_publish_nodes_rules_and_usage_independently() {
    timeout(LIMIT, async {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let yaml = config(&listener);
        let cache = Arc::new(CacheStore::open_without_selections(home.join("cache.db")).unwrap());
        let load = |text: &str| {
            let profile = parse_and_validate_at(text.as_bytes(), home).unwrap();
            Tunnel::from_validated_config_at(
                &profile,
                Some(cache.clone()),
                ConnectionManager::new(),
                home,
            )
            .unwrap()
        };
        let tunnel = load(&yaml);
        let hub = Hub::new();
        tunnel.initialize_providers().await;
        hub.reset(identity(home, 1), tunnel.clone()).await;
        let mut stream = Box::pin(hub.events().unwrap());
        let initial = frame(&mut stream).await;
        assert_eq!(initial["items"][0]["count"], 0);
        assert_eq!(initial["items"][0]["updatedAt"], 0);
        assert_eq!(initial["items"][0]["intervalSeconds"], 3600);
        assert_eq!(initial["items"][1]["intervalSeconds"], 86400);
        let (path, socket) = request(&listener).await;
        assert_eq!(path, "/nodes");
        reply(socket, "200 OK", ONE, "").await;
        let (path, socket) = request(&listener).await;
        assert_eq!(path, "/domains");
        // 后续请求证明节点已装入。扣住规则响应，等就绪任务排空，不能靠另一种更新捎带发布节点。
        tokio::time::pause();
        let nodes = timeout(Duration::from_secs(1), frame(&mut stream)).await;
        tokio::time::resume();
        assert_eq!(
            nodes.ok().and_then(|v| v["items"][0]["count"].as_u64()),
            Some(1),
            "node publication before rule response"
        );
        reply(socket, "200 OK", "one.test\n", "total=99").await;
        let rules = frame(&mut stream).await;
        assert_eq!(rules["items"][1]["count"], 1);
        assert!(rules["items"][1].get("subscriptionInfo").is_none());
        let source = &tunnel.proxy_providers()["shared"];
        let id = source.snapshot().proxies[0].id();
        for download in [200, 450] {
            let usage = format!("upload=100; download={download}; total=1000; expire=1900000000");
            let (changed, ()) = tokio::join!(source.update_with_changed(&tunnel), async {
                let (_, socket) = request(&listener).await;
                reply(socket, "200 OK", ONE, &usage).await;
            });
            assert!(!changed.unwrap());
            let current = frame(&mut stream).await;
            assert_eq!(
                current["items"][0]["subscriptionInfo"],
                serde_json::json!({
                    "upload":100, "download":download, "total":1000, "expire":1900000000
                })
            );
            assert_eq!(source.snapshot().proxies[0].id(), id);
        }
        hub.invalidate().await;
        tunnel.shutdown_providers().await;
        let other = load(&yaml.replace("fixture-a", "fixture-b"));
        other.initialize_providers().await;
        hub.reset(identity(home, 2), other.clone()).await;
        let reset = frame(&mut stream).await;
        assert_eq!(reset["configRevision"], 2);
        assert_eq!(reset["items"][0]["count"], 1);
        assert!(reset["items"][0].get("subscriptionInfo").is_none());
        hub.close().await;
        assert!(stream.next().await.is_none());
        other.shutdown_providers().await;
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn damaged_cache_recovers_through_udp_dns_while_forwarding_is_paused() {
    timeout(LIMIT, async {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let dns = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let yaml = format!(
            "find-process-mode: 'off'
ipv6: false
dns: {{enable: true, ipv6: false, use-system-hosts: false, nameserver: ['udp://{}']}}
proxy-providers:
  feed: {{type: http, url: 'http://provider.test:{}/nodes', path: nodes}}
rule-providers:
  later: {{type: http, url: 'http://{}/rules', path: rules, behavior: domain, format: text}}
rules: ['MATCH,DIRECT']",
            dns.local_addr().unwrap(),
            listener.local_addr().unwrap().port(),
            listener.local_addr().unwrap()
        );
        fs::write(home.join("nodes"), "proxies: [{{").unwrap();
        let tunnel = build(home, &yaml);
        let pause = tunnel.suspend_forwarding();
        pause.wait().await;
        tunnel.initialize_providers().await;
        let hub = Hub::new();
        hub.reset(identity(home, 1), tunnel.clone()).await;
        let mut stream = Box::pin(hub.events().unwrap());
        assert_eq!(frame(&mut stream).await["items"][0]["count"], 0);
        // UDP 的第一字节就是 DNS 报文，不能加 TCP 的双字节长度前缀。
        let mut wire = [0; 1024];
        // 跳过损坏的代理缓存会让规则请求先抵达，不能把它误认为恢复成功。
        let query = tokio::select! {
            result = dns.recv_from(&mut wire) => Some(result.unwrap()),
            _ = listener.accept() => None,
        };
        assert!(query.is_some(), "corrupt cache bypassed the proxy refresh");
        let (len, client) = query.unwrap();
        let question = b"\x08provider\x04test\0\0\x01\0\x01";
        let end = 12 + question.len();
        assert!(len >= end);
        assert_eq!(&wire[4..6], &[0, 1]);
        assert_eq!(&wire[12..end], question);
        wire[2..12].copy_from_slice(&[0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0]);
        wire[end..end + 16]
            .copy_from_slice(&[0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 127, 0, 0, 1]);
        dns.send_to(&wire[..end + 16], client).await.unwrap();
        let (path, conn) = request(&listener).await;
        assert_eq!(path, "/nodes");
        reply(conn, "200 OK", TWO, "").await;
        let recovered = frame(&mut stream).await;
        assert_eq!(recovered["items"][0]["count"], 2);
        assert_eq!(fs::read_to_string(home.join("nodes")).unwrap(), TWO);
        let nodes = tunnel.proxy_providers()["feed"].snapshot();
        assert_eq!(nodes.proxies[0].name(), "two");
        hub.close().await;
        tunnel.shutdown_providers().await;
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn unavailable_feed_keeps_filtered_fallback_nodes_and_rules_after_refresh() {
    let dir = tempfile::tempdir().unwrap();
    let home = dir.path();
    let tunnel = build(
        home,
        r#"proxies:
proxy-providers:
  feed:
    type: http
    url: nodes.yaml
    filter: '(?I)^hk-'
    exclude-filter: '(?iM-S:TEST)$'
    payload:
      - {name: HK-on, type: socks5, server: 127.0.0.1, port: 1080, UDP: 1}
      - {name: hk-off, type: socks5, server: 127.0.0.1, port: 1080, UDP: true, udp: 0}
      - {name: HK-test, type: direct}
      - {name: US-off, type: direct}
rule-providers:
  feed: {type: http, url: '', behavior: domain, payload: [fallback.test]}
rules: ['MATCH,DIRECT']"#,
    );
    tunnel.initialize_providers().await;
    let hub = Hub::new();
    hub.reset(identity(home, 1), tunnel.clone()).await;
    let cancel = CancellationToken::new();
    for kind in [Kind::Proxy, Kind::Rule] {
        assert_eq!(
            hub.update(update(kind, "feed"), &cancel).await.unwrap_err(),
            Error::UpdateFailed
        );
        let nodes = tunnel.proxy_providers()["feed"].snapshot();
        assert_eq!(nodes.proxies.len(), 2);
        assert_eq!(nodes.proxies[0].name(), "HK-on");
        assert!(nodes.proxies[0].support_udp());
        assert_eq!(nodes.proxies[1].name(), "hk-off");
        assert!(!nodes.proxies[1].support_udp());
        assert!(tunnel.rule_providers()["feed"].apply_domain("fallback.test"));
        let snapshot = hub.snapshot().unwrap();
        assert_eq!(snapshot.items[0].count, 2);
        assert_eq!(snapshot.items[1].count, 1);
    }
    hub.close().await;
    tunnel.shutdown_providers().await;
}

#[tokio::test]
async fn same_content_refresh_repairs_missing_disk_bytes_without_replacing_live_nodes() {
    timeout(LIMIT, async {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let tunnel = build(home, &config(&listener));
        let pause = tunnel.suspend_forwarding();
        pause.wait().await;
        let source = &tunnel.proxy_providers()["shared"];
        let refresh = async |body: &'static str| {
            let update = source.update_with_changed(&tunnel);
            tokio::pin!(update);
            let (_, conn) = tokio::select! {
                result = &mut update => return result,
                request = request(&listener) => request,
            };
            reply(conn, "200 OK", body, "").await;
            update.await
        };
        assert_eq!(refresh(ONE).await, Ok(true));
        let id = source.snapshot().proxies[0].id();
        fs::remove_file(home.join("nodes")).unwrap();
        assert!(!refresh(ONE).await.unwrap());
        assert_eq!(source.snapshot().proxies[0].id(), id);
        assert_eq!(fs::read_to_string(home.join("nodes")).unwrap(), ONE);
        assert!(refresh(TWO).await.unwrap());
        assert_eq!(source.snapshot().proxies[0].name(), "two");
        assert_eq!(fs::read_to_string(home.join("nodes")).unwrap(), TWO);
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn concurrent_manual_actions_reject_busy_cancel_and_retire_stale_writes() {
    timeout(LIMIT, async {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let tunnel = build(home, &config(&listener));
        let hub = Arc::new(Hub::new());
        hub.reset(identity(home, 1), tunnel.clone()).await;
        let cancel = CancellationToken::new();
        let target = || update(Kind::Proxy, "shared");
        let spawn = || {
            let hub = hub.clone();
            tokio::spawn(async move {
                hub.update(update(Kind::Proxy, "shared"), &CancellationToken::new())
                    .await
            })
        };
        let pending = spawn();
        let (_, mut blocked) = request(&listener).await;
        assert_eq!(hub.snapshot().unwrap().items[0].phase, Phase::Updating);
        assert_eq!(
            hub.update(target(), &cancel).await.unwrap_err(),
            Error::Busy
        );
        let replace = replace(Kind::Proxy, "shared", &home.join("profiles/new"));
        assert_eq!(
            hub.replace(replace, &cancel).await.unwrap_err(),
            Error::Busy
        );
        let rule = || hub.update(update(Kind::Rule, "shared"), &cancel);
        let (result, ()) = tokio::join!(rule(), async {
            let (path, conn) = request(&listener).await;
            assert_eq!(path, "/domains");
            reply(conn, "200 OK", "new.test\n", "").await;
        });
        assert_eq!(result.unwrap().items[1].outcome, Outcome::Updated);
        let (error, ()) = tokio::join!(rule(), async {
            let (_, conn) = request(&listener).await;
            reply(conn, "503 private-marker", "private-body", "").await;
        });
        assert_eq!(error.unwrap_err(), Error::UpdateFailed);
        let snapshot = hub.snapshot().unwrap();
        assert_eq!(snapshot.items[1].error, "provider_update_failed");
        assert_eq!(snapshot.items[1].outcome, Outcome::Failed);
        assert!(
            !serde_json::to_string(&snapshot)
                .unwrap()
                .contains("private-")
        );
        assert!(tunnel.rule_providers()["shared"].apply_domain("new.test"));
        assert_eq!(
            fs::read_to_string(home.join("domains")).unwrap(),
            "new.test\n"
        );
        let (error, ()) = tokio::join!(rule(), async {
            let (_, mut conn) = request(&listener).await;
            cancel.cancel();
            assert_eq!(conn.read(&mut [0]).await.unwrap(), 0);
        });
        assert_eq!(error.unwrap_err(), Error::Cancelled);
        assert_eq!(hub.snapshot().unwrap().items[1].phase, Phase::Idle);
        fs::create_dir(home.join("profile-work")).unwrap();
        let staged = home.join("profile-work/override");
        fs::write(&staged, "local.test\n").unwrap();
        let request = super::replace(Kind::Rule, "shared", &staged);
        hub.replace(request, &CancellationToken::new())
            .await
            .unwrap();
        assert!(tunnel.rule_providers()["shared"].apply_domain("local.test"));
        assert_eq!(
            fs::read_to_string(home.join("domains")).unwrap(),
            "local.test\n"
        );
        let next = build(home, "rules: ['MATCH,DIRECT']");
        hub.reset(identity(home, 2), next).await;
        assert_eq!(pending.await.unwrap().unwrap_err(), Error::StaleConfig);
        assert_eq!(blocked.read(&mut [0]).await.unwrap(), 0);
        assert!(!home.join("nodes").exists());
        assert!(hub.snapshot().unwrap().items.is_empty());
        assert_eq!(
            hub.update(target(), &CancellationToken::new())
                .await
                .unwrap_err(),
            Error::StaleConfig
        );
        hub.close().await;
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn a_late_success_cannot_install_after_the_controller_request_is_dropped() {
    timeout(LIMIT, async {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let hub = Arc::new(Hub::new());
        hub.reset(identity(home, 1), build(home, &config(&listener)))
            .await;
        let mut events = Box::pin(hub.events().unwrap());
        let owner = hub.clone();
        let task = tokio::spawn(async move {
            owner
                .update(update(Kind::Proxy, "shared"), &CancellationToken::new())
                .await
        });
        let (_, mut connection) = request(&listener).await;
        assert_eq!(frame(&mut events).await["items"][0]["phase"], "updating");
        task.abort();
        assert!(task.await.unwrap_err().is_cancelled());
        // 撤销后对端仍可返回完整的 200，此时连接也可能已被本端关闭。
        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{ONE}",
            ONE.len()
        );
        if let Err(e) = connection.write_all(response.as_bytes()).await {
            assert!(matches!(
                e.kind(),
                std::io::ErrorKind::BrokenPipe | std::io::ErrorKind::ConnectionReset
            ));
        }
        drop(connection);
        let idle = frame(&mut events).await;
        assert_eq!(idle["items"][0]["outcome"], "none");
        assert_eq!(idle["items"][0]["count"], 0);
        assert!(!home.join("nodes").exists());
        hub.close().await;
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn dropping_a_controller_request_cancels_its_download_and_releases_the_key() {
    timeout(LIMIT, async {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let hub = Arc::new(Hub::new());
        hub.reset(identity(home, 1), build(home, &config(&listener)))
            .await;
        let mut events = Box::pin(hub.events().unwrap());
        let task = {
            let hub = hub.clone();
            tokio::spawn(async move {
                hub.update(update(Kind::Proxy, "shared"), &CancellationToken::new())
                    .await
            })
        };
        let (_, mut connection) = request(&listener).await;
        assert_eq!(frame(&mut events).await["items"][0]["phase"], "updating");
        task.abort();
        assert!(task.await.unwrap_err().is_cancelled());
        assert_eq!(connection.read(&mut [0]).await.unwrap(), 0);
        let idle = frame(&mut events).await;
        assert_eq!(idle["items"][0]["phase"], "idle");
        assert_eq!(idle["items"][0]["outcome"], "none");
        assert!(!home.join("nodes").exists());
        let drain = hub.invalidate();
        assert_eq!(hub.snapshot().unwrap_err(), Error::Unavailable);
        drain.await;
        hub.close().await;
        assert!(events.next().await.is_none());
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn update_all_shares_four_slots_and_collects_individual_failures() {
    timeout(LIMIT, async {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let mut yaml = String::from(
            "find-process-mode: 'off'\nproxy-providers:\n  local: {type: file, path: local}\n",
        );
        for index in 0..6 {
            yaml.push_str(&format!(
                "  p{index}: {{type: http, url: 'http://{addr}/p{index}', path: p{index}}}\n"
            ));
        }
        let tunnel = build(home, &yaml);
        let hub = Arc::new(Hub::new());
        hub.reset(identity(home, 1), tunnel.clone()).await;
        let cancel = CancellationToken::new();
        let batch = {
            let hub = hub.clone();
            tokio::spawn(async move { hub.update_all("boot", 1, &CancellationToken::new()).await })
        };
        let mut active = Vec::new();
        for _ in 0..4 {
            active.push(request(&listener).await);
        }
        active.sort_unstable_by(|a, b| a.0.cmp(&b.0));
        assert_eq!(active[3].0, "/p3");
        assert_eq!(
            hub.update(update(Kind::Proxy, "p0"), &cancel)
                .await
                .unwrap_err(),
            Error::Busy
        );
        assert!(listener.accept().now_or_never().is_none());
        reply(active.pop().unwrap().1, "500 failure", "", "").await;
        let (path, conn) = request(&listener).await;
        assert_eq!(path, "/p4");
        reply(conn, "200 OK", TWO, "").await;
        let (path, conn) = request(&listener).await;
        assert_eq!(path, "/p5");
        reply(conn, "200 OK", ONE, "").await;
        for (_, conn) in active {
            reply(conn, "200 OK", ONE, "").await;
        }
        let result = batch.await.unwrap().unwrap();
        assert_eq!(result.entries.len(), 6);
        assert_eq!(result.entries[3].result, Err(Error::UpdateFailed));
        assert_eq!(result.entries[4].result, Ok(Outcome::Updated));
        assert_eq!(tunnel.proxy_providers()["p4"].snapshot().proxies.len(), 2);
        assert_eq!(result.snapshot.items[0].outcome, Outcome::None);
        let (same, ()) = tokio::join!(hub.update(update(Kind::Proxy, "p4"), &cancel), async {
            let (_, conn) = request(&listener).await;
            reply(conn, "200 OK", TWO, "").await;
        });
        assert_eq!(same.unwrap().items[5].outcome, Outcome::Unchanged);
        hub.close().await;
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn upstream_timeout_releases_the_flight_and_maps_to_gateway_timeout() {
    let dir = tempfile::tempdir().unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let hub = Hub::new();
    hub.reset(
        identity(dir.path(), 1),
        build(dir.path(), &config(&listener)),
    )
    .await;
    let cancel = CancellationToken::new();
    let (result, _conn) = tokio::join!(hub.update(update(Kind::Proxy, "shared"), &cancel), async {
        let (_, conn) = timeout(LIMIT, request(&listener)).await.unwrap();
        tokio::time::pause();
        tokio::time::advance(Duration::from_secs(21)).await;
        conn
    });
    let error = result.unwrap_err();
    assert_eq!(error, Error::Timeout);
    assert_eq!(error.status(), 504);
    let snapshot = hub.snapshot().unwrap();
    assert_eq!(snapshot.items[0].phase, Phase::Idle);
    assert_eq!(snapshot.items[0].error, "provider_timeout");
    hub.close().await;
}
