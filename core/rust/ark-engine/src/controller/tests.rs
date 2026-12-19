use std::{fs, io, net::SocketAddr, sync::Arc, time::Duration};

use ark_config::{GeneralSettings, SettingsRequest, options::StartOptions, panel::PanelEndpoint};
use ark_ctrl::{Commands, EventBus};
use axum::{Router, routing::get};
use mahoro_api::RunningConfig;
use mahoro_core::{config::parse_and_validate, stats::ConnectionManager, tunnel::Tunnel};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::{TcpListener, TcpStream},
    time::{self, timeout},
};

use super::{HttpServer, Panel, standard_router};
use crate::Engine;

const LIMIT: Duration = Duration::from_secs(3);
const LOOPBACK: &str = "127.0.0.1:0";
const ORIGIN: &str = "Origin: https://dashboard.test\r\n";

type Client = BufReader<TcpStream>;

async fn send(addr: SocketAddr, request: &str) -> Client {
    let mut client = TcpStream::connect(addr).await.unwrap();
    client.write_all(request.as_bytes()).await.unwrap();
    BufReader::new(client)
}

async fn headers(client: &mut Client, code: u16) -> String {
    timeout(LIMIT, async {
        let mut head = String::new();
        while !head.ends_with("\r\n\r\n") {
            assert_ne!(client.read_line(&mut head).await.unwrap(), 0);
        }
        assert!(head.starts_with(&format!("HTTP/1.1 {code} ")), "{head}");
        head
    })
    .await
    .unwrap()
}

async fn request(
    addr: SocketAddr,
    line: &str,
    extra: &str,
    body: &str,
    code: u16,
) -> (String, String) {
    let mut client = send(addr, &format!("{line} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n{extra}Content-Length: {}\r\n\r\n{body}", body.len())).await;
    let head = headers(&mut client, code).await;
    let mut result = String::new();
    timeout(LIMIT, client.read_to_string(&mut result))
        .await
        .unwrap()
        .unwrap();
    (head, result)
}

async fn websocket(addr: SocketAddr, path: &str) -> Client {
    let mut client = send(addr, &format!("GET {path} HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n")).await;
    headers(&mut client, 101).await;
    client
}

async fn closed(mut client: Client) {
    let result = timeout(LIMIT, tokio::io::copy(&mut client, &mut tokio::io::sink()))
        .await
        .unwrap();
    if let Err(error) = result {
        assert_eq!(error.kind(), io::ErrorKind::ConnectionReset);
    }
}

#[tokio::test]
async fn rejects_oversized_headers_and_times_out_partial_keep_alive_requests() {
    let router = Router::new().route("/", get(|| async {}));
    let server = HttpServer::bind(LOOPBACK, router).await.unwrap();
    let addr = server.local_addr();
    let mut large = send(
        addr,
        &format!(
            "GET / HTTP/1.1\r\nHost: localhost\r\nX: {}\r\n\r\n",
            "x".repeat(16 << 10)
        ),
    )
    .await;
    headers(&mut large, 431).await;
    closed(large).await;
    let mut client = send(
        addr,
        "GET / HTTP/1.1\r\nHost: localhost\r\n\r\nGET / HTTP/1.1\r\nHost: ",
    )
    .await;
    headers(&mut client, 200).await;
    time::pause();
    time::advance(Duration::from_secs(4)).await;
    assert_eq!(
        client.get_ref().try_read(&mut [0]).unwrap_err().kind(),
        io::ErrorKind::WouldBlock
    );
    time::advance(Duration::from_millis(1100)).await;
    time::resume();
    closed(client).await;
    server.close().await.unwrap();
}

#[tokio::test]
async fn close_reclaims_partial_headers_http_streams_and_both_websocket_owners() {
    let config = parse_and_validate(b"find-process-mode: 'off'\nrules: ['MATCH,REJECT']").unwrap();
    let tunnel = Tunnel::from_validated_config(&config, None, ConnectionManager::new()).unwrap();
    let state = RunningConfig {
        raw: Arc::new(config.raw),
        tunnel,
    };
    let released = Arc::downgrade(&state.raw);
    let events = Arc::new(EventBus::default());
    let bus = events.clone();
    let router = standard_router("internal", move || (state.clone(), Default::default()))
        .unwrap()
        .route(
            "/arkclash/events",
            get(move |req| async move { bus.serve(req) }),
        );
    let server = HttpServer::bind(LOOPBACK, router).await.unwrap();
    let addr = server.local_addr();
    let partial = send(addr, "GET /version HTTP/1.1\r\nHost:").await;
    let mut stream = send(
        addr,
        "GET /logs HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer internal\r\n\r\n",
    )
    .await;
    headers(&mut stream, 200).await;
    let logs = websocket(addr, "/logs?token=internal").await;
    let mut connections = websocket(addr, "/connections?interval=60000&token=internal").await;
    assert_eq!(
        timeout(LIMIT, connections.read_u8())
            .await
            .unwrap()
            .unwrap(),
        0x81
    );
    let mut custom = websocket(addr, "/arkclash/events").await;
    events.emit_raw("ready");
    let mut frame = [0; 7];
    timeout(LIMIT, custom.read_exact(&mut frame))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(&frame, b"\x81\x05ready");
    custom.get_mut().write_all(&[0x89, 0x81]).await.unwrap();
    timeout(LIMIT, server.close()).await.unwrap().unwrap();
    assert!(released.upgrade().is_none());
    for client in [partial, stream, logs, connections, custom] {
        closed(client).await;
    }
    timeout(LIMIT, events.shutdown()).await.unwrap();
    TcpListener::bind(addr).await.unwrap();
}

#[tokio::test]
async fn panel_enforces_its_own_authority_and_retires_streams_on_key_rotation() {
    let reserved = TcpListener::bind(LOOPBACK).await.unwrap();
    let addr = reserved.local_addr().unwrap();
    let home = tempfile::tempdir().unwrap();
    let profiles = home.path().join("profiles");
    fs::create_dir(&profiles).unwrap();
    let config_path = profiles.join("p.yaml");
    fs::write(
        &config_path,
        format!(
            "external-controller: {addr}\n\
        mixed-port: 7890\n\
        allow-lan: true\n\
        authentication: ['private:credential']\n\
        dns: {{enable: true, nameserver: ['rcode://success']}}\n\
        proxy-groups:\n\
        - {{name: 'Main Group', type: select, proxies: [DIRECT, REJECT]}}\n\
        - {{name: auto, type: url-test, proxies: [DIRECT, REJECT]}}\n\
        rules: ['MATCH,Main Group']\n"
        ),
    )
    .unwrap();
    let options = StartOptions {
        home_dir: home.path().into(),
        config_path,
        profile: "p".into(),
        controller: LOOPBACK.into(),
        secret: "internal".into(),
        ..Default::default()
    };
    let engine = Engine::start(options, Arc::new(Commands::default()))
        .await
        .unwrap();
    let endpoint = PanelEndpoint {
        address: addr.to_string(),
        secret: "external".into(),
        ..Default::default()
    };
    assert_eq!(
        Panel::bind(endpoint, Arc::downgrade(&engine)).await.err(),
        Some("general_settings_controller_busy")
    );
    let update = |secret: &str| {
        let view = engine.view();
        SettingsRequest {
            boot_id: view.status.boot_id.clone(),
            expected_revision: view.options.general.revision.clone(),
            settings: GeneralSettings {
                controller_secret: secret.into(),
                controller_from_profile: true,
                revision: format!("next-{}", view.status.revision),
                ..GeneralSettings::initial()
            },
        }
    };
    drop(reserved);
    engine
        .update_general_settings(update("external"))
        .await
        .unwrap();
    let auth = "Authorization: Bearer external\r\n";
    for line in [
        "GET /version",
        "GET /configs",
        "PUT /proxies/auto",
        "DELETE /proxies/auto",
    ] {
        request(addr, line, "Authorization: Bearer internal\r\n", "", 401).await;
    }
    for line in [
        "GET /arkclash/status",
        "GET /logs",
        "GET /storage/key",
        "GET /dns/query",
        "GET /proxies/auto/delay",
        "GET /group/auto/delay",
        "GET /providers/proxies/p/healthcheck",
        "GET /proxies/auto%2Fdelay",
        "PUT /providers/rules/p",
        "PATCH /configs",
        "DELETE /connections",
        "HEAD /proxies",
    ] {
        request(addr, line, auth, "", 404).await;
    }
    request(addr, "GET /version", auth, "", 200).await;
    request(addr, "GET /proxies/Main%20Group", auth, "", 200).await;
    let (head, body) = request(addr, "GET /configs/", &format!("{auth}{ORIGIN}"), "", 200).await;
    assert!(head.contains("access-control-allow-origin: *"));
    assert_eq!(
        serde_json::from_str::<Value>(&body).unwrap(),
        json!({
            "mode": engine.view().status.mode, "allow-lan": true, "log-level": "error",
            "port": 0, "socks-port": 0, "mixed-port": 0, "redir-port": 0, "tproxy-port": 0,
        })
    );
    let preflight = format!("{ORIGIN}Access-Control-Request-Method: PUT\r\n");
    let (head, _) = request(addr, "OPTIONS /proxies/auto", &preflight, "", 204).await;
    assert!(head.contains("access-control-allow-private-network: true"));
    assert!(head.contains("access-control-allow-headers: Authorization, Content-Type"));
    request(addr, "OPTIONS /configs", &preflight, "", 404).await;
    let get = format!(
        "{ORIGIN}Access-Control-Request-Method: GET\r\nAccess-Control-Request-Private-Network: true\r\n"
    );
    let (head, _) = request(addr, "OPTIONS /version", &get, "", 200).await;
    assert!(head.contains("access-control-allow-private-network: true"));
    let selected_file = profiles.join("p.selected.json");
    let selected = || serde_json::from_slice::<Value>(&fs::read(&selected_file).unwrap()).unwrap();
    let target = r#"{"name":"REJECT"}"#;
    request(
        addr,
        "PUT /proxies/auto",
        auth,
        r#"{"name":"REJECT","pin":true}"#,
        400,
    )
    .await;
    request(
        addr,
        "PUT /proxies/auto",
        auth,
        &format!("{target}{}", " ".repeat(8192)),
        400,
    )
    .await;
    assert!(!selected_file.exists());
    request(addr, "PUT /proxies/Main%20Group", auth, target, 204).await;
    request(addr, "PUT /proxies/auto", auth, target, 204).await;
    assert_eq!(selected(), json!({"Main Group":"REJECT","auto":"REJECT"}));
    request(addr, "DELETE /proxies/auto", auth, "", 204).await;
    request(addr, "DELETE /proxies/Main%20Group", auth, "", 409).await;
    assert_eq!(selected(), json!({"Main Group":"REJECT"}));
    let mut stalled = send(addr, &format!("PUT /proxies/auto HTTP/1.1\r\nHost: localhost\r\n{auth}Expect: 100-continue\r\nContent-Length: 256\r\n\r\n")).await;
    headers(&mut stalled, 100).await;
    let old = websocket(addr, "/traffic?token=external").await;
    timeout(LIMIT, engine.update_general_settings(update("rotated")))
        .await
        .unwrap()
        .unwrap();
    closed(old).await;
    closed(stalled).await;
    assert_eq!(selected(), json!({"Main Group":"REJECT"}));
    request(addr, "GET /version", auth, "", 401).await;
    request(
        addr,
        "GET /version",
        "Authorization: Bearer rotated\r\n",
        "",
        200,
    )
    .await;
    let current = websocket(addr, "/memory?token=rotated").await;
    timeout(LIMIT, engine.stop()).await.unwrap().unwrap();
    closed(current).await;
    TcpListener::bind(addr).await.unwrap();
}
