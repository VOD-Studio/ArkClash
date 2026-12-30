#![cfg(not(target_env = "ohos"))]

#[cfg(target_os = "linux")]
use std::os::unix::fs::PermissionsExt;
use std::{fs, net::SocketAddr, sync::Arc, time::Duration};

use ark_api::Server;
use ark_config::options::StartOptions;
use ark_ctrl::Commands;
#[cfg(target_os = "linux")]
use ark_engine::TunNetworkOptions;
#[cfg(target_os = "linux")]
use mahoro_common::metadata::{InboundType, Metadata, Network};
#[cfg(target_os = "linux")]
use mahoro_tls::{ca::build_root_store, client::TlsClient};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::{TcpListener, TcpStream},
    time::timeout,
};

async fn http_raw(
    addr: SocketAddr,
    line: &str,
    secret: &str,
    body: Option<&str>,
    expected: u16,
) -> (String, Vec<u8>) {
    let payload = body.unwrap_or_default();
    let mut socket = TcpStream::connect(addr).await.unwrap();
    let request = format!(
        "{line} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nAuthorization: Bearer {secret}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{payload}",
        payload.len()
    );
    socket.write_all(request.as_bytes()).await.unwrap();
    let mut reply = Vec::new();
    socket.read_to_end(&mut reply).await.unwrap();
    let split = reply
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .expect("HTTP response delimiter");
    let head = String::from_utf8(reply[..split].to_vec()).unwrap();
    assert!(
        head.starts_with(&format!("HTTP/1.1 {expected} ")),
        "{line}: expected {expected}, got {head}"
    );
    (head, reply[split + 4..].to_vec())
}

async fn http_json(
    addr: SocketAddr,
    line: &str,
    secret: &str,
    body: Value,
    expected: u16,
) -> Value {
    let serialized = (!body.is_null()).then(|| body.to_string());
    let (_, data) = http_raw(addr, line, secret, serialized.as_deref(), expected).await;
    if data.is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&data).unwrap()
    }
}

#[cfg(target_os = "linux")]
async fn https_via_tunnel(server: &Server, ca_pem: &str, host: &str, path: &str) -> String {
    let roots = build_root_store(false, &[ca_pem.to_owned()]).unwrap();
    let tls = TlsClient::new_with_trust_roots(roots).unwrap();
    let (client_io, inbound_io) = tokio::io::duplex(64 * 1024);
    let tunnel = server.engine.view().tunnel.clone();
    let metadata = Metadata {
        network: Network::Tcp,
        inbound_type: InboundType::Tun,
        host: host.to_owned(),
        dst_port: 443,
        ..Default::default()
    };
    let handle = tokio::spawn(async move { tunnel.handle_tcp(inbound_io, metadata).await });
    let mut stream = tls.connect(client_io, host).await.unwrap();
    let req = format!("GET {path} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n");
    stream.write_all(req.as_bytes()).await.unwrap();
    stream.flush().await.unwrap();
    let mut response = String::new();
    stream.read_to_string(&mut response).await.unwrap();
    drop(stream);
    let _ = handle.await;
    response
}

async fn accept_asset(listener: &TcpListener, path: &str) -> (TcpStream, String) {
    let (mut socket, _) = listener.accept().await.unwrap();
    let mut input = BufReader::new(&mut socket);
    let mut headers = String::new();
    while !headers.ends_with("\r\n\r\n") {
        assert_ne!(input.read_line(&mut headers).await.unwrap(), 0);
    }
    assert!(headers.starts_with(&format!("GET {path} HTTP/1.1\r\n")));
    (socket, headers.to_ascii_lowercase())
}

async fn send_asset(mut socket: TcpStream, body: &str, etag: &str) {
    let response = format!(
        "HTTP/1.1 200 OK\r\n{etag}Connection: close\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    );
    socket.write_all(response.as_bytes()).await.unwrap();
}

async fn remote_profile(home: &tempfile::TempDir) -> (StartOptions, TcpListener, String) {
    let root = home.path();
    fs::create_dir(root.join("profiles")).unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let profile = root.join("profiles/remote.yaml");
    fs::write(
        &profile,
        format!(
            "etag-support: true\nmodules: [{{name: demo, url: 'http://{addr}/demo.sgmodule'}}]\nrules: ['MATCH,DIRECT']\n"
        ),
    )
    .unwrap();
    let options = StartOptions {
        home_dir: root.into(),
        controller: "127.0.0.1:0".into(),
        secret: "internal".into(),
        profile: "remote".into(),
        config_path: profile,
        trace: "remote-start".into(),
        ..Default::default()
    };
    let module = format!(
        "#!name=demo\n[Rule]\nDOMAIN,old.test,REJECT\n[Script]\ncheck = type=http-request,pattern=^https://old\\.test/,script-path=http://{addr}/check.js\n"
    );
    (options, listener, module)
}

#[tokio::test]
async fn cached_module_and_nested_script_boot_offline_and_refresh_on_request() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let (options, listener, module) = remote_profile(&home).await;
        let start = || Server::start(options.clone(), Arc::new(Commands::default()));
        let (first, ()) = tokio::join!(start(), async {
            let (socket, _) = accept_asset(&listener, "/demo.sgmodule").await;
            send_asset(socket, &module, "ETag: \"v1\"\r\n").await;
            let (socket, _) = accept_asset(&listener, "/check.js").await;
            send_asset(socket, "$done({});", "").await;
        });
        let first = first.unwrap();
        first.stop().await.unwrap();
        drop(first);

        // 保留监听器但不返回响应，误发请求不能借网络失败回退来通过本次冷启动。
        let second = tokio::select! {
            result = start() => result.unwrap(),
            _ = listener.accept() => panic!("warm assets triggered a startup request"),
        };
        let addr = second.local_addr();
        let scripts = http_json(addr, "GET /mitm/scripts", "internal", Value::Null, 200).await;
        assert_eq!(scripts["scripts"].as_array().unwrap().len(), 1);
        assert_eq!(
            second.engine.view().tunnel.rules_info()[0].payload,
            "old.test"
        );
        let refresh = |expected| {
            http_json(
                addr,
                "PUT /mitm/modules/demo",
                "internal",
                Value::Null,
                expected,
            )
        };
        let (failed, ()) = tokio::join!(refresh(502), async {
            let (mut socket, headers) = accept_asset(&listener, "/demo.sgmodule").await;
            assert!(!headers.contains("if-none-match"));
            socket
                .write_all(b"HTTP/1.1 503 Unavailable\r\nConnection: close\r\n\r\n")
                .await
                .unwrap();
        });
        assert_eq!(failed["message"], "mitm_module_http_failed");
        assert_eq!(
            second.engine.view().tunnel.rules_info()[0].payload,
            "old.test"
        );
        // 失败的强制刷新不能销毁校验信息；下一次热重载仍能用旧 ETag 验证本地正文。
        let reload = http_json(
            addr,
            "POST /arkclash/reload",
            "internal",
            json!({"path": options.config_path, "profile":"remote"}),
            204,
        );
        let (_, ()) = tokio::join!(reload, async {
            let (mut socket, headers) = accept_asset(&listener, "/demo.sgmodule").await;
            assert!(headers.contains("if-none-match: \"v1\""));
            socket
                .write_all(b"HTTP/1.1 304 Not Modified\r\nConnection: close\r\n\r\n")
                .await
                .unwrap();
            let (socket, _) = accept_asset(&listener, "/check.js").await;
            send_asset(socket, "$done({});", "").await;
        });
        assert_eq!(
            second.engine.view().tunnel.rules_info()[0].payload,
            "old.test"
        );
        let (_, ()) = tokio::join!(refresh(200), async {
            let (socket, headers) = accept_asset(&listener, "/demo.sgmodule").await;
            assert!(!headers.contains("if-none-match"));
            send_asset(socket, "#!name=demo\n[Rule]\nDOMAIN,new.test,REJECT\n", "").await;
        });
        assert_eq!(
            second.engine.view().tunnel.rules_info()[0].payload,
            "new.test"
        );
        second.stop().await.unwrap();
        drop(second);
        let third = tokio::select! {
            result = start() => result.unwrap(),
            _ = listener.accept() => panic!("missing cache metadata without an ETag"),
        };
        assert_eq!(
            third.engine.view().tunnel.rules_info()[0].payload,
            "new.test"
        );
        third.stop().await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn changed_module_source_cannot_boot_from_another_urls_cached_rules() {
    timeout(Duration::from_secs(8), async {
        let home = tempfile::tempdir().unwrap();
        let (options, listener, _) = remote_profile(&home).await;
        let start = || Server::start(options.clone(), Arc::new(Commands::default()));
        let (first, ()) = tokio::join!(start(), async {
            let (socket, _) = accept_asset(&listener, "/demo.sgmodule").await;
            send_asset(socket, "#!name=demo\n[Rule]\nDOMAIN,old.test,REJECT\n", "").await;
        });
        let first = first.unwrap();
        first.stop().await.unwrap();
        drop(first);

        let profile = fs::read_to_string(&options.config_path).unwrap();
        fs::write(
            &options.config_path,
            profile.replace("/demo.sgmodule", "/other.sgmodule"),
        )
        .unwrap();
        let (failed, ()) = tokio::join!(start(), async {
            let (mut socket, headers) = accept_asset(&listener, "/other.sgmodule").await;
            assert!(!headers.contains("if-none-match"));
            socket
                .write_all(b"HTTP/1.1 503 Unavailable\r\nConnection: close\r\n\r\n")
                .await
                .unwrap();
        });
        let error = failed.err().unwrap();
        assert!(error.contains("mitm_module_load_failed"), "{error}");

        // 失败后立即退回原来源；不能遗留数据库锁，也不能清空原来的离线资源。
        fs::write(&options.config_path, profile).unwrap();
        let recovered = tokio::select! {
            result = start() => result.unwrap(),
            _ = listener.accept() => panic!("original verified module was discarded"),
        };
        assert_eq!(
            recovered.engine.view().tunnel.rules_info()[0].payload,
            "old.test"
        );
        recovered.stop().await.unwrap();
    })
    .await
    .unwrap();
}

fn startup_events(home: &tempfile::TempDir) -> Vec<Value> {
    fs::read_to_string(home.path().join("logs/core.jsonl"))
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .filter(|event: &Value| event["ev"] == "core_stage" && event["run"] == "remote-start")
        .collect()
}

#[tokio::test]
async fn slow_module_and_script_share_deadline_and_report_the_pending_stage() {
    let home = tempfile::tempdir().unwrap();
    let (options, listener, module) = remote_profile(&home).await;
    let commands = Arc::new(Commands::default());
    commands.set_dispatcher(Some(Arc::new(|_, _, _| panic!("unexpected host command"))));
    let startup = Server::start(options, commands.clone());
    tokio::pin!(startup);
    for path in ["/demo.sgmodule", "/check.js"] {
        let (socket, _) = tokio::select! {
            result = timeout(Duration::from_secs(4), accept_asset(&listener, path)) => result.unwrap(),
            result = &mut startup => panic!("unexpected early completion: {:?}", result.err()),
        };
        let events = startup_events(&home);
        let pending = events.last().unwrap();
        assert_eq!(
            pending["kv"],
            json!({"stage":"mitm_assets","state":"begin"})
        );
        assert!(pending.get("ms").is_none());
        // 只推进网络请求期间的时钟，文件 I/O 和本地响应仍在真实时间下执行。
        tokio::time::pause();
        tokio::time::advance(Duration::from_secs(11)).await;
        tokio::time::resume();
        if path == "/demo.sgmodule" {
            send_asset(socket, &module, "").await;
        } else {
            // 到期后应主动中断。若仍在等响应，关闭对端使其返回不同的业务错误，不能报成超时。
            let result = tokio::select! {
                result = &mut startup => result,
                () = tokio::time::sleep(Duration::from_secs(1)) => {
                    drop(socket);
                    timeout(Duration::from_secs(2), &mut startup).await.unwrap()
                }
            };
            let error = result.err().unwrap();
            assert!(error.contains("mitm_module_load_failed"), "{error}");
            assert!(error.contains("timed out"), "{error}");
        }
    }
    let events = startup_events(&home);
    assert!(!commands.has_dispatcher());
    let failed = events.last().unwrap();
    assert_eq!(
        failed["kv"],
        json!({"stage":"mitm_assets","state":"failed"})
    );
    assert_eq!(failed["lv"], "error");
    assert!(failed["ms"].as_u64().unwrap() >= 20_000);
    assert!(
        events
            .iter()
            .any(|e| e["kv"] == json!({"stage":"providers","state":"done"}) && e["ms"].is_number())
    );
}

#[tokio::test]
async fn invalid_profile_does_not_create_or_retain_the_database_on_retry() {
    let home = tempfile::tempdir().unwrap();
    let (options, _listener, _) = remote_profile(&home).await;
    let start = || Server::start(options.clone(), Arc::new(Commands::default()));
    let path = home.path().join("mahoro.redb");
    for existing in [false, true] {
        fs::write(&options.config_path, "rules: [").unwrap();
        let error = start().await.err().unwrap();
        assert!(error.contains("invalid_yaml"), "{error}");
        assert_eq!(path.exists(), existing);
        fs::write(&options.config_path, "rules: ['MATCH,DIRECT']\n").unwrap();
        let server = start().await.unwrap();
        let view = server.engine.view();
        assert!(view.status.running && !view.status.tun_attached && !view.status.listeners_open);
        drop(view);
        server.stop().await.unwrap();
        drop(server);
    }
}

#[tokio::test]
async fn startup_logs_distinguish_controller_bind_failure_from_engine_success() {
    let home = tempfile::tempdir().unwrap();
    let (mut options, listener, _) = remote_profile(&home).await;
    fs::write(&options.config_path, "rules: ['MATCH,DIRECT']\n").unwrap();
    options.controller = listener.local_addr().unwrap().to_string();
    let commands = Arc::new(Commands::default());
    commands.set_dispatcher(Some(Arc::new(|_, _, _| panic!("unexpected host command"))));
    let error = Server::start(options, commands.clone())
        .await
        .err()
        .unwrap();
    assert!(error.contains("controller unavailable"), "{error}");
    assert!(!commands.has_dispatcher());
    let events = startup_events(&home);
    for stage in [
        "parse_config",
        "apply_config",
        "providers",
        "publish",
        "controller",
    ] {
        let mut steps = events.iter().filter(|e| e["kv"]["stage"] == stage);
        assert_eq!(steps.next().unwrap()["kv"]["state"], "begin");
        let end = steps.next().unwrap();
        let expected = if stage == "controller" {
            "failed"
        } else {
            "done"
        };
        assert_eq!(end["kv"]["state"], expected);
        assert!(end["ms"].is_number());
    }
}

#[tokio::test]
async fn mitm_disabled_has_zero_ca_side_effects_and_panel_blocks_mitm_routes() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let root = home.path();
        fs::create_dir(root.join("profiles")).unwrap();
        let panel_reservation = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let panel_addr = panel_reservation.local_addr().unwrap();
        drop(panel_reservation);

        let profile = root.join("profiles/plain.yaml");
        fs::write(
            &profile,
            format!(
                "external-controller: {panel_addr}\nsecret: panel-secret\nrules: ['MATCH,REJECT']\n"
            ),
        )
        .unwrap();
        fs::write(
            root.join("general-settings.json"),
            json!({
                "revision": "r1",
                "delayTimeout": 5000,
                "logLevel": "error",
                "controllerSecret": "fallback-secret",
                "controllerFromProfile": true
            })
            .to_string(),
        )
        .unwrap();

        let options = StartOptions {
            home_dir: root.into(),
            controller: "127.0.0.1:0".into(),
            secret: "internal-secret".into(),
            profile: "plain".into(),
            config_path: profile,
            ..Default::default()
        };
        let server = Server::start(options, Arc::new(Commands::default()))
            .await
            .unwrap();
        let addr = server.local_addr();

        assert!(!root.join("mitm-ca.crt").exists());
        assert!(!root.join("mitm-ca.key").exists());

        let status = http_json(
            addr,
            "GET /mitm/status",
            "internal-secret",
            Value::Null,
            200,
        )
        .await;
        assert_eq!(status["enabled"], false);
        http_raw(addr, "GET /mitm/ca", "internal-secret", None, 404).await;
        let scripts = http_json(
            addr,
            "GET /mitm/scripts",
            "internal-secret",
            Value::Null,
            200,
        )
        .await;
        assert_eq!(scripts["scripts"], json!([]));

        // 外置面板即使持有效面板密钥也绝不暴露任何 /mitm/* 路由。
        let version = http_json(panel_addr, "GET /version", "panel-secret", Value::Null, 200).await;
        assert!(version["version"].as_str().unwrap().starts_with("mahoro-"));
        for path in [
            "GET /arkclash/mitm/scope",
            "GET /mitm/status",
            "GET /mitm/ca",
            "GET /mitm/captures",
            "GET /mitm/scripts",
            "GET /mitm/modules",
        ] {
            http_raw(panel_addr, path, "panel-secret", None, 404).await;
        }

        server.stop().await.unwrap();
    })
    .await
    .unwrap();
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn mitm_tls_intercept_rewrite_map_local_capture_script_and_reload_lifecycle() {
    use std::os::fd::AsRawFd;
    use std::os::unix::net::UnixDatagram;

    timeout(Duration::from_secs(15), async {
        let home = tempfile::tempdir().unwrap();
        let root = home.path();
        fs::create_dir_all(root.join("profiles")).unwrap();
        fs::create_dir_all(root.join("mitm/map-local")).unwrap();
        fs::write(
            root.join("mitm/map-local/hello.txt"),
            "hello-from-map-local",
        )
        .unwrap();

        let mitm_profile = root.join("profiles/mitm.yaml");
        let mitm_yaml = r#"
mitm:
  enable: true
  hostname:
    - mitm.test
capture:
  enable: true
  recording: true
map-local:
  - id: ml-file
    name: file mock
    match: '^https://mitm\.test/local$'
    path: mitm/map-local/hello.txt
    content-type: text/plain
rewrite:
  - id: rw-ok
    name: quick ok
    match: '^https://mitm\.test/reject$'
    action: reject-200
scripts:
  - name: kv-responder
    type: http-request
    match: '^https://mitm\.test/script$'
    code: |
      $persistentStore.write("saved-by-script", "mitm_key");
      $done({
        response: {
          status: 200,
          headers: { "Content-Type": "text/plain" },
          body: "script:" + $persistentStore.read("mitm_key")
        }
      });
rules:
  - MATCH,REJECT
"#;
        fs::write(&mitm_profile, mitm_yaml).unwrap();

        let options = StartOptions {
            home_dir: root.into(),
            controller: "127.0.0.1:0".into(),
            secret: "internal".into(),
            profile: "mitm".into(),
            config_path: mitm_profile.clone(),
            ..Default::default()
        };
        let server = Server::start(options, Arc::new(Commands::default()))
            .await
            .unwrap();
        let addr = server.local_addr();

        // 自动生成默认 Root CA，且私钥权限为 0600。
        assert!(root.join("mitm-ca.crt").is_file());
        let key_mode = fs::metadata(root.join("mitm-ca.key"))
            .unwrap()
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(key_mode, 0o600);

        let status = http_json(addr, "GET /mitm/status", "internal", Value::Null, 200).await;
        assert_eq!(status["enabled"], true);
        let first_fp = status["ca_fingerprint"].as_str().unwrap().to_owned();
        assert_eq!(first_fp.len(), 64);

        let (_, ca_pem_bytes) = http_raw(addr, "GET /mitm/ca", "internal", None, 200).await;
        let ca_pem = String::from_utf8(ca_pem_bytes).unwrap();
        assert!(ca_pem.contains("-----BEGIN CERTIFICATE-----"));
        let (_, ca_der) = http_raw(addr, "GET /mitm/ca?format=der", "internal", None, 200).await;
        assert!(!ca_der.is_empty());

        // 挂载占位 TUN 解除转发暂停，走真实 Tunnel Pre-dial TLS MITM。
        let boot = server.engine.view();
        let (tun, _peer) = UnixDatagram::pair().unwrap();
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
                "mitm",
                boot.status.config_revision,
            )
            .await
            .unwrap();

        let local_resp = https_via_tunnel(&server, &ca_pem, "mitm.test", "/local").await;
        assert!(local_resp.starts_with("HTTP/1.1 200"), "{local_resp}");
        assert!(local_resp.ends_with("hello-from-map-local"), "{local_resp}");

        let script_resp = https_via_tunnel(&server, &ca_pem, "mitm.test", "/script").await;
        assert!(script_resp.starts_with("HTTP/1.1 200"), "{script_resp}");
        assert!(
            script_resp.ends_with("script:saved-by-script"),
            "{script_resp}"
        );

        let reject_resp = https_via_tunnel(&server, &ca_pem, "mitm.test", "/reject").await;
        assert!(reject_resp.starts_with("HTTP/1.1 200"), "{reject_resp}");

        // 验证重写统计、抓包、HAR 与脚本持久化存储控制器 API。
        let rewrites = http_json(addr, "GET /mitm/rewrites", "internal", Value::Null, 200).await;
        assert_eq!(rewrites["rules"].as_array().unwrap().len(), 2);

        let captures = http_json(addr, "GET /mitm/captures", "internal", Value::Null, 200).await;
        assert!(captures["entries"].as_array().unwrap().len() >= 3);

        let har = http_json(addr, "GET /mitm/captures/har", "internal", Value::Null, 200).await;
        assert_eq!(har["log"]["version"], "1.2");

        let store_val = http_json(
            addr,
            "GET /mitm/scripts/store/mitm_key",
            "internal",
            Value::Null,
            200,
        )
        .await;
        assert_eq!(store_val["value"], "saved-by-script");
        http_json(
            addr,
            "PUT /mitm/scripts/store/manual",
            "internal",
            json!({"value": "v1"}),
            200,
        )
        .await;
        http_raw(
            addr,
            "DELETE /mitm/scripts/store/manual",
            "internal",
            None,
            204,
        )
        .await;

        // 越界路径热切换失败不得破坏当前运行中的 MITM。
        let bad_profile = root.join("profiles/bad.yaml");
        fs::write(
            &bad_profile,
            "map-local:\n  - {match: '.*', path: 'mitm-ca.key'}\nrules: ['MATCH,REJECT']\n",
        )
        .unwrap();
        let failed = http_json(
            addr,
            "POST /arkclash/reload",
            "internal",
            json!({"path": bad_profile, "profile": "bad"}),
            400,
        )
        .await;
        assert_eq!(failed["message"], "mitm_invalid_path");
        let still_on = http_json(addr, "GET /mitm/status", "internal", Value::Null, 200).await;
        assert_eq!(still_on["enabled"], true);
        assert_eq!(still_on["ca_fingerprint"], first_fp);

        // 热切换到关闭 MITM 的配置后，状态关闭；再切回时复用同一张磁盘 Root CA。
        let plain_profile = root.join("profiles/plain.yaml");
        fs::write(&plain_profile, "rules: ['MATCH,REJECT']\n").unwrap();
        http_json(
            addr,
            "POST /arkclash/reload",
            "internal",
            json!({"path": plain_profile, "profile": "plain"}),
            204,
        )
        .await;
        let off = http_json(addr, "GET /mitm/status", "internal", Value::Null, 200).await;
        assert_eq!(off["enabled"], false);
        http_raw(addr, "GET /mitm/ca", "internal", None, 404).await;

        http_json(
            addr,
            "POST /arkclash/reload",
            "internal",
            json!({"path": mitm_profile, "profile": "mitm"}),
            204,
        )
        .await;
        let back_on = http_json(addr, "GET /mitm/status", "internal", Value::Null, 200).await;
        assert_eq!(back_on["enabled"], true);
        assert_eq!(back_on["ca_fingerprint"], first_fp);

        server.engine.detach_tun().await.unwrap();
        server.stop().await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn missing_module_policy_warns_once_and_recovers_with_the_profile() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    fs::create_dir_all(root.join("profiles")).unwrap();
    fs::create_dir_all(root.join("mitm/modules")).unwrap();
    fs::write(
        root.join("mitm/modules/store.sgmodule"),
        "[Rule]\nDOMAIN-SUFFIX,store.test,PROXY\nDOMAIN,api.test,PROXY\nDOMAIN,blocked.test,REJECT\n[Unsupported]\n",
    )
    .unwrap();
    let profile = root.join("profiles/store.yaml");
    let base =
        "modules: [{name: store, path: mitm/modules/store.sgmodule}]\nrules: ['MATCH,DIRECT']\n";
    fs::write(&profile, base).unwrap();
    let options = StartOptions {
        home_dir: root.into(),
        controller: "127.0.0.1:0".into(),
        secret: "internal".into(),
        profile: "store".into(),
        config_path: profile.clone(),
        ..Default::default()
    };
    let server = Server::start(options, Arc::new(Commands::default()))
        .await
        .unwrap();
    let addr = server.local_addr();
    let result = http_json(addr, "GET /mitm/modules", "internal", Value::Null, 200).await;
    let module = &result["modules"][0];
    assert_eq!(module["rules"], 1);
    let warnings = module["warnings"].as_array().unwrap();
    assert_eq!(warnings.len(), 2);
    assert_eq!(warnings[0]["line"], 5);
    assert_eq!(warnings[1]["reason"], "unknown_rule_policy");
    assert_eq!(warnings[1]["directive"], "PROXY");
    let rules = server.engine.view().tunnel.rules_info();
    assert_eq!(rules.len(), 2);
    assert_eq!(rules[0].payload, "blocked.test");
    assert_eq!(rules[1].rule_type, "Match");

    fs::write(
        &profile,
        format!("{base}proxy-groups: [{{name: PROXY, type: select, proxies: [DIRECT]}}]\n"),
    )
    .unwrap();
    http_json(
        addr,
        "POST /arkclash/reload",
        "internal",
        json!({"path": profile, "profile": "store"}),
        204,
    )
    .await;
    let result = http_json(addr, "GET /mitm/modules", "internal", Value::Null, 200).await;
    let module = &result["modules"][0];
    assert_eq!(module["rules"], 3);
    assert_eq!(module["warnings"].as_array().unwrap().len(), 1);
    assert_eq!(
        server.engine.view().tunnel.rules_info()[0].payload,
        "store.test"
    );
    server.stop().await.unwrap();
}

#[tokio::test]
async fn capture_scope_distinguishes_tls_plaintext_and_capture_filters() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    fs::create_dir_all(root.join("profiles")).unwrap();
    let path = root.join("profiles/scope.yaml");
    fs::write(
        &path,
        r#"
mitm: {enable: true, hostname: ['-excluded.test']}
http-engine: {enable: true, hostname: [plain.test], ports: [8080]}
capture: {enable: true, include-plaintext: false, hostname: ['-excluded.test']}
rules: ['MATCH,REJECT']
"#,
    )
    .unwrap();
    let options = StartOptions {
        home_dir: root.into(),
        controller: "127.0.0.1:0".into(),
        secret: "internal".into(),
        profile: "scope".into(),
        config_path: path,
        ..Default::default()
    };
    let server = Server::start(options, Arc::new(Commands::default()))
        .await
        .unwrap();
    let addr = server.local_addr();
    http_raw(addr, "GET /arkclash/mitm/scope", "wrong", None, 401).await;
    let scope = capture_scope(addr).await;
    assert_eq!(scope["tlsEnabled"], true);
    assert_eq!(scope["tlsTargets"], false);
    assert_eq!(scope["httpTargets"], true);
    assert_eq!(scope["httpPorts"], json!(["8080"]));
    assert_eq!(scope["includePlaintext"], false);
    assert_eq!(scope["filterActive"], true);
    assert_eq!(scope["filterEmpty"], true);
    assert!(!scope.to_string().contains(".test"));
    server.stop().await.unwrap();
}

async fn capture_scope(addr: SocketAddr) -> Value {
    http_json(
        addr,
        "GET /arkclash/mitm/scope",
        "internal",
        Value::Null,
        200,
    )
    .await
}

#[tokio::test]
async fn mitm_module_toggle_rebuilds_runtime_through_engine_controller() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let root = home.path();
        fs::create_dir_all(root.join("profiles")).unwrap();
        fs::create_dir_all(root.join("mitm/modules")).unwrap();
        fs::create_dir_all(root.join("mitm/scripts")).unwrap();

        fs::write(
            root.join("mitm/scripts/mod.js"),
            "$done({ response: { status: 200, body: 'from-module' } });",
        )
        .unwrap();
        fs::write(
            root.join("mitm/modules/demo.sgmodule"),
            r#"#!name=demo
#!desc=test module
[URL Rewrite]
^https://mod\.test/ad$ - reject-200
"(?i)\b\/ad\/" - reject-dict
"^https://mod\.test/old/(.*)" "https://mod.test/new/$1" 302

[Header Rewrite]
http-request "^https://mod\.test/v1" header-del "X-Ad-Track"

[Body Rewrite]
http-response "^https://mod\.test/feed" "ads":true "ads":false

[Script]
demo-req = type=http-request,pattern=^https://mod\.test/api$,script-path=mitm/scripts/mod.js

[MITM]
hostname = %APPEND% mod.test
"#,
        )
        .unwrap();

        let profile = root.join("profiles/mod.yaml");
        fs::write(
            &profile,
            r#"
mitm:
  enable: true
modules:
  - name: demo
    path: mitm/modules/demo.sgmodule
rules:
  - MATCH,REJECT
"#,
        )
        .unwrap();

        let options = StartOptions {
            home_dir: root.into(),
            controller: "127.0.0.1:0".into(),
            secret: "internal".into(),
            profile: "mod".into(),
            config_path: profile,
            ..Default::default()
        };
        let server = Server::start(options, Arc::new(Commands::default()))
            .await
            .unwrap();
        let addr = server.local_addr();

        let modules = http_json(addr, "GET /mitm/modules", "internal", Value::Null, 200).await;
        let list = modules["modules"].as_array().unwrap();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0]["name"], "demo");
        assert_eq!(list[0]["enabled"], true);
        assert_eq!(list[0]["rewrites"], 5);
        assert_eq!(list[0]["scripts"], 1);
        assert_eq!(capture_scope(addr).await["tlsTargets"], true);

        let rewrites_on = http_json(addr, "GET /mitm/rewrites", "internal", Value::Null, 200).await;
        let rules_on = rewrites_on["rules"].as_array().unwrap();
        assert_eq!(rules_on.len(), 5);
        assert_eq!(rules_on[0]["pattern"], r"^https://mod\.test/ad$");
        assert_eq!(rules_on[1]["pattern"], r"(?i)\b\/ad\/");
        assert_eq!(rules_on[2]["pattern"], r"^https://mod\.test/old/(.*)");
        assert_eq!(rules_on[3]["pattern"], r"^https://mod\.test/v1");
        assert_eq!(rules_on[4]["pattern"], r"^https://mod\.test/feed");
        let scripts_on = http_json(addr, "GET /mitm/scripts", "internal", Value::Null, 200).await;
        assert_eq!(scripts_on["scripts"].as_array().unwrap().len(), 1);

        // 通过控制器关闭模块，规则与脚本立即原子卸载。
        let disabled = http_json(
            addr,
            "PATCH /mitm/modules/demo",
            "internal",
            json!({"enabled": false}),
            200,
        )
        .await;
        assert_eq!(disabled["enabled"], false);
        assert_eq!(capture_scope(addr).await["tlsTargets"], false);
        let rewrites_off =
            http_json(addr, "GET /mitm/rewrites", "internal", Value::Null, 200).await;
        assert_eq!(rewrites_off["rules"].as_array().unwrap().len(), 0);
        let scripts_off = http_json(addr, "GET /mitm/scripts", "internal", Value::Null, 200).await;
        assert_eq!(scripts_off["scripts"].as_array().unwrap().len(), 0);

        // 重新启用模块后规则与脚本恢复。
        let enabled = http_json(
            addr,
            "PATCH /mitm/modules/demo",
            "internal",
            json!({"enabled": true}),
            200,
        )
        .await;
        assert_eq!(enabled["enabled"], true);
        assert_eq!(capture_scope(addr).await["tlsTargets"], true);
        let rewrites_back =
            http_json(addr, "GET /mitm/rewrites", "internal", Value::Null, 200).await;
        assert_eq!(rewrites_back["rules"], rewrites_on["rules"]);

        // 未知模块返回 404。
        http_json(
            addr,
            "PATCH /mitm/modules/missing",
            "internal",
            json!({"enabled": false}),
            404,
        )
        .await;

        server.stop().await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn module_policy_mapping_is_scoped_and_rechecked_on_refresh_and_reload() {
    let home = tempfile::tempdir().unwrap();
    let root = home.path();
    fs::create_dir_all(root.join("profiles")).unwrap();
    fs::create_dir_all(root.join("mitm/modules")).unwrap();
    let source = "[Rule]\nDOMAIN-SUFFIX,store.test,PROXY\nDOMAIN,api.test,PROXY\n\
                  DOMAIN-REGEX,^a{1,3}\\.test$,PROXY\nIP-CIDR,192.0.2.0/24,PROXY,no-resolve\n";
    let file = root.join("mitm/modules/store.sgmodule");
    fs::write(&file, source).unwrap();
    fs::write(
        root.join("mitm/modules/other.sgmodule"),
        "[Rule]\nDOMAIN,other.test,PROXY\n",
    )
    .unwrap();
    let profile = root.join("profiles/one.yaml");
    let other = root.join("profiles/two.yaml");
    let base = "mode: rule\nmodules: [{name: other, path: mitm/modules/other.sgmodule}]\n\
                rules: ['MATCH,DIRECT']\n";
    fs::write(
        &profile,
        format!("{base}proxy-groups: [{{name: 节点选择, type: select, proxies: [REJECT]}}]\n"),
    )
    .unwrap();
    fs::write(&other, base).unwrap();
    let options = StartOptions {
        home_dir: root.into(),
        controller: "127.0.0.1:0".into(),
        secret: "internal".into(),
        profile: "one".into(),
        config_path: profile,
        ..Default::default()
    };
    let server = Server::start(options, Arc::new(Commands::default()))
        .await
        .unwrap();
    let addr = server.local_addr();
    let boot = server.engine.view().status.boot_id.clone();
    let mut settings = json!({
        "revision": "mapped",
        "enabled": true,
        "tlsEnabled": false,
        "modules": [{"name":"store","path":"mitm/modules/store.sgmodule","enabled":true}],
        "policyMappings": [
            {"profile":"one","module":"store","source":"PROXY","target":"节点选择"},
            {"profile":"one","module":"store","source":"节点选择","target":"DIRECT"},
            {"profile":"two","module":"store","source":"PROXY","target":"REJECT"}
        ]
    });
    http_json(
        addr,
        "POST /arkclash/mitm/settings",
        "internal",
        json!({"bootId":boot,"expectedRevision":"default","settings":settings}),
        204,
    )
    .await;
    let loaded = http_json(addr, "GET /mitm/modules", "internal", Value::Null, 200).await;
    assert_eq!(loaded["modules"][0]["warnings"][0]["directive"], "PROXY");
    assert_eq!(loaded["modules"][1]["warnings"], json!([]));
    let rules = server.engine.view().tunnel.rules_info();
    assert_eq!(rules.len(), 5);
    assert!(rules[..4].iter().all(|r| r.proxy == "节点选择"));
    assert_eq!(rules[2].payload, r"^a{1,3}\.test$");
    assert_eq!(rules[4].proxy, "DIRECT");
    #[cfg(target_os = "linux")]
    {
        let matched = server
            .engine
            .view()
            .tunnel
            .dry_run_match(Metadata {
                network: Network::Tcp,
                inbound_type: InboundType::Tun,
                host: "www.store.test".into(),
                dst_port: 443,
                ..Default::default()
            })
            .await
            .unwrap();
        assert_eq!(matched.adapter, "节点选择");
        assert!(matched.blocked);
    }
    assert!(!root.join("mitm-ca.crt").exists());
    assert_eq!(fs::read_to_string(&file).unwrap(), source);

    settings["revision"] = json!("bad");
    settings["policyMappings"][0]["target"] = json!("DIRECT,no-resolve");
    http_json(
        addr,
        "POST /arkclash/mitm/settings",
        "internal",
        json!({"bootId":boot,"expectedRevision":"mapped","settings":settings}),
        400,
    )
    .await;
    let refreshed = http_json(
        addr,
        "PUT /mitm/modules/store",
        "internal",
        Value::Null,
        200,
    )
    .await;
    assert_eq!(refreshed["warnings"], json!([]));
    assert_eq!(
        server.engine.view().tunnel.rules_info()[0].proxy,
        "节点选择"
    );

    http_json(
        addr,
        "POST /arkclash/reload",
        "internal",
        json!({"path":other,"profile":"two"}),
        204,
    )
    .await;
    assert_eq!(server.engine.view().tunnel.rules_info()[0].proxy, "REJECT");
    settings["revision"] = json!("missing");
    settings["policyMappings"][0]["target"] = json!("节点选择");
    settings["policyMappings"][2]["target"] = json!("Gone");
    http_json(
        addr,
        "POST /arkclash/mitm/settings",
        "internal",
        json!({"bootId":boot,"expectedRevision":"mapped","settings":settings}),
        204,
    )
    .await;
    let loaded = http_json(addr, "GET /mitm/modules", "internal", Value::Null, 200).await;
    assert_eq!(loaded["modules"][1]["warnings"][0]["directive"], "Gone");
    assert_eq!(
        server.engine.view().tunnel.rules_info()[0].rule_type,
        "Match"
    );
    server.stop().await.unwrap();
}

#[tokio::test]
async fn managed_mitm_settings_hot_apply_and_ca_regeneration() {
    timeout(Duration::from_secs(12), async {
        let home = tempfile::tempdir().unwrap();
        let root = home.path();
        fs::create_dir_all(root.join("profiles")).unwrap();
        let profile = root.join("profiles/plain.yaml");
        fs::write(&profile, "rules: ['MATCH,REJECT']\n").unwrap();

        let options = StartOptions {
            home_dir: root.into(),
            controller: "127.0.0.1:0".into(),
            secret: "internal".into(),
            profile: "plain".into(),
            config_path: profile,
            ..Default::default()
        };
        let server = Server::start(options, Arc::new(Commands::default()))
            .await
            .unwrap();
        let addr = server.local_addr();
        let boot_id = server.engine.view().status.boot_id.clone();

        // 初始无托管设置，MITM 关闭且不生成 CA。
        let initial = http_json(addr, "GET /mitm/status", "internal", Value::Null, 200).await;
        assert_eq!(initial["enabled"], false);
        assert!(!root.join("mitm-ca.crt").exists());

        // 通过 /arkclash/mitm/settings 热启用托管 MITM、抓包与重写规则，无需修改配置 YAML。
        http_json(
            addr,
            "POST /arkclash/mitm/settings",
            "internal",
            json!({
                "bootId": boot_id,
                "expectedRevision": "default",
                "settings": {
                    "revision": "m1",
                    "enabled": true,
                    "tlsEnabled": true,
                    "hostname": ["managed.test"],
                    "h2": true,
                    "quicDowngrade": true,
                    "skipCertVerify": false,
                    "autoBypassOnPinning": true,
                    "httpEngine": { "enabled": false, "maxBodySize": 16777216 },
                    "capture": {
                        "enabled": true,
                        "recording": true,
                        "maxEntries": 200,
                        "maxMemory": 16777216,
                        "maxBodySize": 262144,
                        "maxWsFrames": 128,
                        "includePlaintext": true,
                        "redactHeaders": ["authorization", "cookie"]
                    },
                    "rewrites": [{
                        "id": "rw-managed-1",
                        "name": "managed reject",
                        "tag": "ui",
                        "enabled": true,
                        "urlMatch": "^https://managed\\.test/ad$",
                        "action": "reject-200"
                    }]
                }
            }),
            204,
        )
        .await;

        assert!(root.join("mitm-settings.json").is_file());
        let active = http_json(addr, "GET /mitm/status", "internal", Value::Null, 200).await;
        assert_eq!(active["enabled"], true);
        let fp1 = active["ca_fingerprint"].as_str().unwrap().to_owned();
        assert_eq!(fp1.len(), 64);

        let cap_state = http_json(
            addr,
            "GET /mitm/capture/state",
            "internal",
            Value::Null,
            200,
        )
        .await;
        assert_eq!(cap_state["enabled"], true);
        assert_eq!(cap_state["max_entries"], 200);
        let scope = capture_scope(addr).await;
        assert_eq!(scope["tlsTargets"], true);
        assert_eq!(scope["tlsPorts"], json!(["443"]));
        assert_eq!(scope["httpEnabled"], false);
        assert_eq!(scope["includePlaintext"], true);
        assert_eq!(scope["filterActive"], false);

        let rewrites = http_json(addr, "GET /mitm/rewrites", "internal", Value::Null, 200).await;
        assert_eq!(rewrites["rules"].as_array().unwrap().len(), 1);
        assert_eq!(rewrites["rules"][0]["id"], "rw-managed-1");

        // 修订号冲突返回 409 且不影响运行态。
        http_json(
            addr,
            "POST /arkclash/mitm/settings",
            "internal",
            json!({
                "bootId": boot_id,
                "expectedRevision": "stale",
                "settings": { "revision": "m2", "enabled": false }
            }),
            409,
        )
        .await;

        // 越界路径被拒绝且不破坏运行态。
        let bad = http_json(
            addr,
            "POST /arkclash/mitm/settings",
            "internal",
            json!({
                "bootId": boot_id,
                "expectedRevision": "m1",
                "settings": {
                    "revision": "m-bad",
                    "enabled": true,
                    "mapLocals": [{
                        "id": "ml-bad",
                        "name": "leak",
                        "enabled": true,
                        "urlMatch": "^https://managed\\.test/",
                        "path": "mitm-ca.key",
                        "status": 200
                    }]
                }
            }),
            400,
        )
        .await;
        assert_eq!(bad["message"], "mitm_invalid_path");

        // 重新生成 Root CA 原地生效并改变指纹。
        let rotated = http_json(
            addr,
            "POST /arkclash/mitm/ca/regenerate",
            "internal",
            json!({ "bootId": boot_id }),
            200,
        )
        .await;
        let fp2 = rotated["caFingerprint"].as_str().unwrap().to_owned();
        assert_eq!(fp2.len(), 64);
        assert_ne!(fp1, fp2);
        let after_rotate = http_json(addr, "GET /mitm/status", "internal", Value::Null, 200).await;
        assert_eq!(after_rotate["ca_fingerprint"], fp2);

        // 关闭托管开关后立即恢复关闭态。
        http_json(
            addr,
            "POST /arkclash/mitm/settings",
            "internal",
            json!({
                "bootId": boot_id,
                "expectedRevision": "m1",
                "settings": { "revision": "m2", "enabled": false }
            }),
            204,
        )
        .await;
        let disabled = http_json(addr, "GET /mitm/status", "internal", Value::Null, 200).await;
        assert_eq!(disabled["enabled"], false);

        server.stop().await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn managed_module_failures_preserve_the_last_commit_and_hide_asset_details() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let root = home.path();
        fs::create_dir_all(root.join("profiles")).unwrap();
        let profile = root.join("profiles/base.yaml");
        fs::write(&profile, "rules: ['MATCH,DIRECT']\n").unwrap();

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let asset_addr = listener.local_addr().unwrap();

        let options = StartOptions {
            home_dir: root.into(),
            controller: "127.0.0.1:0".into(),
            secret: "internal".into(),
            profile: "base".into(),
            config_path: profile,
            ..Default::default()
        };
        let server = Server::start(options, Arc::new(Commands::default()))
            .await
            .unwrap();
        let addr = server.local_addr();
        let boot_id = server.engine.view().status.boot_id.clone();

        let save = |path: &str, previous: &str, expected| {
            http_json(
                addr,
                "POST /arkclash/mitm/settings",
                "internal",
                json!({
                    "bootId": boot_id,
                    "expectedRevision": previous,
                    "settings": {
                        "revision": if previous == "default" { "saved" } else { "rejected" },
                        "enabled": true,
                        "tlsEnabled": false,
                        "modules": [{
                            "name": "test\": 404",
                            "url": format!("http://{asset_addr}/{path}?ref=404"),
                            "enabled": true
                        }]
                    }
                }),
                expected,
            )
        };
        tokio::join!(save("old.module", "default", 204), async {
            let (socket, _) = accept_asset(&listener, "/old.module?ref=404").await;
            send_asset(socket, "[Rule]\nDOMAIN,old.test,REJECT\n", "").await;
        });
        let file = root.join("mitm-settings.json");
        let saved = fs::read(&file).unwrap();
        let modules = http_json(addr, "GET /mitm/modules", "internal", Value::Null, 200).await;
        assert_eq!(modules["modules"][0]["rules"], 1);
        for (path, expected) in [
            ("gone.srmodule", "mitm_module_not_found"),
            ("server.module", "mitm_module_http_failed"),
            ("closed.module", "mitm_module_network_failed"),
            ("empty.sgmodule", "mitm_module_compile_failed"),
            ("bad.stoverride", "mitm_module_compile_failed"),
            ("nested.module", "mitm_module_not_found"),
        ] {
            let (err, ()) = tokio::join!(save(path, "saved", 400), async {
                let (mut socket, _) = accept_asset(&listener, &format!("/{path}?ref=404")).await;
                match path {
                    "closed.module" => return,
                    "empty.sgmodule" => return send_asset(socket, "", "").await,
                    "bad.stoverride" => return send_asset(socket, "[invalid", "").await,
                    "nested.module" => {
                        let script = format!(
                            "[Script]\ncheck = type=http-request,pattern=^https://old\\.test/,script-path=http://{asset_addr}/missing.js\n"
                        );
                        send_asset(socket, &script, "").await;
                        (socket, _) = accept_asset(&listener, "/missing.js").await;
                    }
                    _ => {}
                }
                let status = if path == "server.module" {
                    "503 Not a 404"
                } else {
                    "404 Missing"
                };
                let reply =
                    format!("HTTP/1.1 {status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                socket.write_all(reply.as_bytes()).await.unwrap();
            });
            assert_eq!(err["message"], expected, "{path}");
            assert_eq!(fs::read(&file).unwrap(), saved);
            assert_eq!(
                http_json(addr, "GET /mitm/modules", "internal", Value::Null, 200).await,
                modules
            );
            assert_eq!(
                server.engine.view().tunnel.rules_info()[0].payload,
                "old.test"
            );
        }
        server.stop().await.unwrap();
    })
    .await
    .unwrap();
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn managed_shadowrocket_modules_load_jq_rules_duplicate_scripts_and_rewrite_https() {
    use std::os::fd::AsRawFd;
    use std::os::unix::net::UnixDatagram;
    use std::sync::atomic::{AtomicUsize, Ordering};

    timeout(Duration::from_secs(15), async {
        let home = tempfile::tempdir().unwrap();
        let root = home.path();
        fs::create_dir_all(root.join("profiles")).unwrap();

        let script_hits = Arc::new(AtomicUsize::new(0));
        let script_hits_srv = Arc::clone(&script_hits);
        let asset_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let asset_addr = asset_listener.local_addr().unwrap();

        // 预先绑定本地 HTTPS 源站端口，待托管 MITM 生成证书后再启动 TLS 接受循环。
        let origin_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin_port = origin_listener.local_addr().unwrap().port();

        let asset_server = tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = asset_listener.accept().await else {
                    break;
                };
                let hits = Arc::clone(&script_hits_srv);
                tokio::spawn(async move {
                    let mut buf = [0u8; 4096];
                    let n = sock.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let path = req
                        .lines()
                        .next()
                        .and_then(|l| l.split_whitespace().nth(1))
                        .unwrap_or("/");
                    let body = match path {
                        "/moyu.srmodule" => format!(
                            "#!name=墨鱼去广告模块\n\
                             [MITM]\n\
                             hostname = %APPEND% jq.shadow.test:{origin_port}, reject.shadow.test\n\
                             [Body Rewrite]\n\
                             http-response-jq ^https://jq\\.shadow\\.test(:{origin_port})?/feed '.items |= map(select(.ad | not))'\n\
                             [Rule]\n\
                             DOMAIN-WILDCARD,*-ad-*.shadow.test,REJECT,extended-matching,pre-matching\n\
                             AND,((DOMAIN,api.pdd.test,extended-matching),(PROTOCOL,QUIC)),REJECT-NO-DROP,pre-matching\n\
                             URL-REGEX,\"^https://reject\\.shadow\\.test/ad$\",REJECT-200,extended-matching\n\
                             [Script]\n\
                             dup.js = type=http-response, pattern=^https://unused\\.shadow\\.test/a, requires-body=1, max-size=0, script-path=http://{asset_addr}/shared.js\n\
                             dup.js = type=http-response, pattern=^https://unused\\.shadow\\.test/b, requires-body=1, max-size=-1, script-path=http://{asset_addr}/shared.js\n"
                        ),
                        "/weibo.module" => "#!name=微博去广告模块\n\
                             [URL Rewrite]\n\
                             ^https://weibo\\.shadow\\.test/splash _ reject-tinygif\n"
                            .to_owned(),
                        "/shared.js" => {
                            hits.fetch_add(1, Ordering::SeqCst);
                            "$done({});".to_owned()
                        }
                        _ => {
                            let _ = sock
                                .write_all(
                                    b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                                )
                                .await;
                            return;
                        }
                    };
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                });
            }
        });

        let profile = root.join("profiles/sr.yaml");
        fs::write(
            &profile,
            "hosts:\n  jq.shadow.test: 127.0.0.1\nrules:\n  - MATCH,DIRECT\n",
        )
        .unwrap();

        let options = StartOptions {
            home_dir: root.into(),
            controller: "127.0.0.1:0".into(),
            secret: "internal".into(),
            profile: "sr".into(),
            config_path: profile,
            ..Default::default()
        };
        let server = Server::start(options, Arc::new(Commands::default()))
            .await
            .unwrap();
        let addr = server.local_addr();
        let boot_id = server.engine.view().status.boot_id.clone();

        http_json(
            addr,
            "POST /arkclash/mitm/settings",
            "internal",
            json!({
                "bootId": boot_id,
                "expectedRevision": "default",
                "settings": {
                    "revision": "sr-1",
                    "enabled": true,
                    "tlsEnabled": true,
                    "ports": ["443"],
                    "skipCertVerify": true,
                    "modules": [
                        {
                            "name": "墨鱼去广告模块",
                            "url": format!("http://{asset_addr}/moyu.srmodule"),
                            "enabled": true
                        },
                        {
                            "name": "微博去广告模块",
                            "url": format!("http://{asset_addr}/weibo.module"),
                            "enabled": true
                        }
                    ]
                }
            }),
            204,
        )
        .await;

        assert_eq!(
            script_hits.load(Ordering::SeqCst),
            1,
            "同一模块重复引用同一脚本 URL 时只应拉取一次"
        );
        let modules = http_json(addr, "GET /mitm/modules", "internal", Value::Null, 200).await;
        let list = modules["modules"].as_array().unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!(list[0]["name"], "墨鱼去广告模块");
        assert_eq!(list[0]["rewrites"], 2);
        assert_eq!(list[0]["scripts"], 2);
        assert_eq!(list[0]["rules"], 2);
        assert_eq!(list[0]["warnings"].as_array().unwrap().len(), 0);
        assert_eq!(list[1]["name"], "微博去广告模块");
        assert_eq!(list[1]["rewrites"], 1);

        // 复用刚生成的测试证书启动本地 HTTPS 源站，验证上游响应经 MITM `http-response-jq` 重写。
        let origin_cert = fs::read(root.join("mitm-ca.crt")).unwrap();
        let origin_key = fs::read(root.join("mitm-ca.key")).unwrap();
        let origin_cfg = mahoro_tls::ca::build_server_config(
            &origin_cert,
            &origin_key,
            vec![b"http/1.1".to_vec()],
        )
        .unwrap();
        let origin_server = tokio::spawn(async move {
            loop {
                let Ok((sock, _)) = origin_listener.accept().await else {
                    break;
                };
                let cfg = Arc::clone(&origin_cfg);
                tokio::spawn(async move {
                    let Ok(mut tls) =
                        mahoro_tls::record_tls::RecordTlsStream::accept_server(sock, cfg).await
                    else {
                        return;
                    };
                    let mut buf = [0u8; 4096];
                    let _ = tls.read(&mut buf).await;
                    let body = r#"{"items":[{"id":1,"ad":true},{"id":2,"ad":false}]}"#;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = tls.write_all(resp.as_bytes()).await;
                    let _ = tls.shutdown().await;
                });
            }
        });

        // 挂载占位 TUN 解除转发暂停，走真实 Tunnel 验证 `host:port` + `http-response-jq` 和 `URL-REGEX`。
        let boot = server.engine.view();
        let (tun, _peer) = UnixDatagram::pair().unwrap();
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
                "sr",
                boot.status.config_revision,
            )
            .await
            .unwrap();

        let (_, ca_pem_bytes) = http_raw(addr, "GET /mitm/ca", "internal", None, 200).await;
        let ca_pem = String::from_utf8(ca_pem_bytes).unwrap();

        // 1. 验证 `URL-REGEX` 拦截规则通过 MITM 返回 200 空响应。
        let rejected = https_via_tunnel(&server, &ca_pem, "reject.shadow.test", "/ad").await;
        assert!(rejected.starts_with("HTTP/1.1 200"), "{rejected}");

        // 2. 验证 `host:port`（非 443 端口）命中 MITM 且 `http-response-jq` 删除广告条目。
        let roots = build_root_store(false, &[ca_pem]).unwrap();
        let tls = TlsClient::new_with_trust_roots(roots).unwrap();
        let (client_io, inbound_io) = tokio::io::duplex(64 * 1024);
        let tunnel = server.engine.view().tunnel.clone();
        let metadata = Metadata {
            network: Network::Tcp,
            inbound_type: InboundType::Tun,
            host: "jq.shadow.test".to_owned(),
            dst_port: origin_port,
            ..Default::default()
        };
        let handle = tokio::spawn(async move { tunnel.handle_tcp(inbound_io, metadata).await });
        let mut stream = tls.connect(client_io, "jq.shadow.test").await.unwrap();
        let req = format!(
            "GET /feed HTTP/1.1\r\nHost: jq.shadow.test:{origin_port}\r\nConnection: close\r\n\r\n"
        );
        stream.write_all(req.as_bytes()).await.unwrap();
        stream.flush().await.unwrap();
        let mut response = String::new();
        stream.read_to_string(&mut response).await.unwrap();
        drop(stream);
        let _ = handle.await;

        assert!(response.starts_with("HTTP/1.1 200"), "{response}");
        let body = response.split("\r\n\r\n").nth(1).unwrap_or("");
        let parsed: Value = serde_json::from_str(body).unwrap();
        assert_eq!(parsed, json!({"items": [{"id": 2, "ad": false}]}));

        origin_server.abort();
        asset_server.abort();
        server.stop().await.unwrap();
    })
    .await
    .unwrap();
}
