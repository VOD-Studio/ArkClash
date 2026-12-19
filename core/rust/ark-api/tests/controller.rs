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

#[tokio::test]
async fn loopback_controller_retains_authority_across_reload_but_not_restart() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let profiles = home.path().join("profiles");
        fs::create_dir(&profiles).unwrap();
        let path = profiles.join("p.yaml");
        fs::write(&path, "secret: incoming\nexternal-controller: 0.0.0.0:9090\nrules: ['MATCH,DIRECT']\n").unwrap();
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
        let body = json!({"path": path, "profile":"p", "expectedProfile":""});
        request(addr, "POST /arkclash/reload", "inside", body.clone(), 204).await;
        let conflict = request(addr, "POST /arkclash/reload", "inside", body, 400).await;
        assert_eq!(conflict["message"], "profile_changed");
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
