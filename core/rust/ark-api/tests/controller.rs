#![cfg(not(target_env = "ohos"))]

use ark_api::Server;
use ark_config::options::StartOptions;
use ark_ctrl::Commands;
use serde_json::{Value, json};
use std::{fs, net::SocketAddr, sync::Arc, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    time::timeout,
};

async fn request(addr: SocketAddr, line: &str, secret: &str, body: Value, expected: u16) -> Value {
    let body = if body.is_null() {
        String::new()
    } else {
        body.to_string()
    };
    let mut socket = TcpStream::connect(addr).await.unwrap();
    socket.write_all(format!("{line} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nAuthorization: Bearer {secret}\r\nContent-Length: {}\r\n\r\n{body}", body.len()).as_bytes()).await.unwrap();
    let mut reply = String::new();
    socket.read_to_string(&mut reply).await.unwrap();
    let (head, data) = reply.split_once("\r\n\r\n").unwrap();
    assert!(
        head.starts_with(&format!("HTTP/1.1 {expected} ")),
        "{line}: {head}"
    );
    if data.is_empty() {
        Value::Null
    } else {
        serde_json::from_str(data).unwrap()
    }
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn occupied_mixed_port_does_not_mask_the_bound_http_port() {
    use ark_engine::TunNetworkOptions;
    use std::{os::fd::AsRawFd, os::unix::net::UnixDatagram};

    let home = tempfile::tempdir().unwrap();
    fs::create_dir(home.path().join("profiles")).unwrap();
    let path = home.path().join("profiles/p.yaml");
    let occupied = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let mixed = occupied.local_addr().unwrap().port();
    let reserved = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let http = reserved.local_addr().unwrap().port();
    fs::write(
        &path,
        format!("mixed-port: {mixed}\nport: {http}\nrules: ['MATCH,REJECT']\n"),
    )
    .unwrap();
    let options = StartOptions {
        home_dir: home.path().into(),
        controller: "127.0.0.1:0".into(),
        secret: "inside".into(),
        profile: "p".into(),
        config_path: path,
        ..Default::default()
    };
    let server = Server::start(options, Arc::new(Commands::default()))
        .await
        .unwrap();
    let addr = server.local_addr();
    let boot = server.engine.view();
    let (tun, _peer) = UnixDatagram::pair().unwrap();
    drop(reserved);
    server
        .engine
        .update_vpn_state("started", "preparing", true)
        .await
        .unwrap();
    server
        .engine
        .attach_tun(
            tun.as_raw_fd(),
            TunNetworkOptions::default(),
            &boot.status.boot_id,
            "p",
            boot.status.config_revision,
        )
        .await
        .unwrap();
    let live = request(addr, "GET /configs", "inside", Value::Null, 200).await;
    assert_eq!(live["mixed-port"], 0);
    assert_eq!(live["port"], http);
    assert_eq!(server.engine.view().status.skipped_mixed_port, mixed);
    server.engine.detach_tun().await.unwrap();
    let detached = request(addr, "GET /configs", "inside", Value::Null, 200).await;
    assert_eq!(detached["port"], 0);
    assert_eq!(
        server.engine.view().raw.port,
        isize::try_from(http).unwrap()
    );
    server.stop().await.unwrap();
}

#[tokio::test]
async fn loopback_controller_retains_authority_across_reload_but_not_restart() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let profiles = home.path().join("profiles");
        fs::create_dir(&profiles).unwrap();
        let path = profiles.join("p.yaml");
        fs::write(&path, "secret: incoming\nexternal-controller: 0.0.0.0:9090\nmixed-port: 7890\nrules: ['MATCH,DIRECT']\n").unwrap();
        let mut options = StartOptions { home_dir: home.path().into(), controller: "0.0.0.0:0".into(), secret: "inside".into(), ..Default::default() };
        let boot = |opts| Server::start(opts, Arc::new(Commands::default()));
        assert!(boot(options.clone()).await.is_err());
        let reservation = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = reservation.local_addr().unwrap();
        options.controller = addr.to_string();
        assert!(boot(options.clone()).await.is_err());
        drop(reservation);
        let server = boot(options.clone()).await.unwrap();
        let before = request(addr, "GET /arkclash/status", "inside", Value::Null, 200).await;
        assert_eq!(before["forward"], "stopped");
        assert_eq!(before["panelOpen"], false);
        let ipv6 = "POST /arkclash/probe/ipv6";
        let witness = json!({"url":"https://exit.test/ip", "bootId":before["bootId"], "revision":before["revision"]});
        request(addr, ipv6, "incoming", witness.clone(), 401).await;
        request(addr, ipv6, "inside", json!({"url":"https://exit.test/ip"}), 400).await;
        let absent = request(addr, ipv6, "inside", witness.clone(), 200).await;
        assert_eq!(absent["status"], "unknown");
        let location = "POST /arkclash/diagnostics/connections/location";
        let mut lookup = json!({
            "expectedBootId": before["bootId"],
            "expectedConfigRevision": before["configRevision"],
            "ip": "2001:db8::1",
        });
        request(addr, location, "incoming", lookup.clone(), 401).await;
        let missing = request(addr, location, "inside", lookup.clone(), 200).await;
        assert_eq!(missing, json!({"codes": [], "asn": ""}));
        lookup["ip"] = json!("example.org");
        let invalid = request(addr, location, "inside", lookup.clone(), 400).await;
        assert_eq!(invalid["message"], "diagnostics_invalid_request");
        let body = json!({"path": path, "profile":"p", "expectedProfile":""});
        request(addr, "POST /arkclash/reload", "inside", body.clone(), 204).await;
        lookup["ip"] = json!("192.0.2.1");
        let retired = request(addr, ipv6, "inside", witness, 409).await;
        assert_eq!(retired["message"], "probe_runtime_changed");
        let stale = request(addr, location, "inside", lookup, 409).await;
        assert_eq!(stale["message"], "diagnostics_stale_runtime");
        let conflict = request(addr, "POST /arkclash/reload", "inside", body, 400).await;
        assert_eq!(conflict["message"], "profile_changed");
        let detached = request(addr, "GET /configs", "inside", Value::Null, 200).await;
        assert_eq!(detached["mixed-port"], 0);
        assert_eq!(server.engine.view().raw.mixed_port, 7890);
        for line in ["GET /version", "GET /arkclash/status", "GET /arkclash/events", "GET /arkclash/usage", "POST /arkclash/diagnostics/logs/clear", "POST /arkclash/vpn/connect", "POST /arkclash/profiles/change"] {
            request(addr, line, "incoming", Value::Null, 401).await;
        }
        let mut request_body = json!({"bootId": before["bootId"], "expectedRevision":"default", "settings":{"revision":"next", "delayTimeout":4000, "logLevel":"info"}});
        let invalid = request(addr, "POST /arkclash/general/settings", "inside", request_body.clone(), 400).await;
        assert_eq!(invalid["message"], "general_settings_invalid");
        request_body["settings"]["delayTimeout"] = json!(5000);
        let lock = server.engine.portable_lock(false).await.unwrap();
        let error = request(addr, "POST /arkclash/general/settings", "inside", request_body.clone(), 409).await;
        assert_eq!(error["message"], "backup_changed");
        drop(lock);
        request(addr, "POST /arkclash/general/settings", "inside", request_body, 204).await;
        request(addr, "PATCH /arkclash/configs", "inside", json!({"mode":"global", "allow-lan":true}), 204).await;
        let status = request(addr, "GET /arkclash/status", "inside", Value::Null, 200).await;
        assert_eq!(status["bootId"], before["bootId"]);
        assert_eq!(status["profile"], "p");
        assert_eq!(status["mode"], "global");
        assert_eq!(status["configRevision"], 2);
        assert_eq!(server.engine.view().options.general.delay_timeout, 5000);
        assert!(!status.to_string().contains("inside"));
        server.stop().await.unwrap();
        drop(server);
        options.secret = "next".into();
        let server = boot(options).await.unwrap();
        request(addr, "GET /arkclash/status", "inside", Value::Null, 401).await;
        let status = request(addr, "GET /arkclash/status", "next", Value::Null, 200).await;
        assert_ne!(status["bootId"], before["bootId"]);
        server.stop().await.unwrap();
    }).await.unwrap();
}

#[tokio::test]
async fn memory_detail_and_reclaim_enforce_auth_and_report_modules() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let profiles = home.path().join("profiles");
        fs::create_dir(&profiles).unwrap();
        let path = profiles.join("p.yaml");
        fs::write(
            &path,
            "rules:\n  - DOMAIN,example.com,DIRECT\n  - MATCH,REJECT\n",
        )
        .unwrap();
        let options = StartOptions {
            home_dir: home.path().into(),
            controller: "127.0.0.1:0".into(),
            secret: "inside".into(),
            profile: "p".into(),
            config_path: path,
            ..Default::default()
        };
        let server = Server::start(options, Arc::new(Commands::default()))
            .await
            .unwrap();
        let addr = server.local_addr();

        for line in [
            "GET /arkclash/memory/detail",
            "POST /arkclash/memory/reclaim",
        ] {
            request(addr, line, "wrong", Value::Null, 401).await;
        }

        let detail = request(
            addr,
            "GET /arkclash/memory/detail",
            "inside",
            Value::Null,
            200,
        )
        .await;
        assert!(detail["sampledAt"].as_i64().unwrap() > 0);
        assert!(detail["process"]["rss"].is_u64());
        assert_eq!(detail["modules"]["ruleCount"], 2);
        assert_eq!(detail["modules"]["tunAttached"], false);
        assert!(detail["modules"]["dnsCacheBudget"].as_u64().unwrap() > 0);
        assert_eq!(
            detail["modules"]["diagnostics"]["recentLimit"],
            ark_diagnostics::RECENT_LIMIT
        );
        assert_eq!(
            detail["modules"]["diagnostics"]["dnsLimit"],
            ark_diagnostics::DNS_LIMIT
        );

        let reclaimed = request(
            addr,
            "POST /arkclash/memory/reclaim",
            "inside",
            Value::Null,
            200,
        )
        .await;
        assert!(reclaimed["reclaimedBufferBytes"].is_u64());
        assert!(reclaimed["pssSwap"].is_u64());
        assert!(reclaimed["rss"].is_u64());

        server.stop().await.unwrap();
    })
    .await
    .unwrap();
}
