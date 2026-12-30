#![cfg(all(target_os = "linux", not(target_env = "ohos")))]

use std::{
    fs, net::SocketAddr, os::fd::AsRawFd, os::unix::net::UnixDatagram, sync::Arc, time::Duration,
};

use ark_config::{SettingsRequest, dns::DnsSettings, options::StartOptions};
use ark_ctrl::Commands;
use ark_engine::{Engine, TunNetworkOptions};
use mahoro_common::metadata::InboundType;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream, UdpSocket},
    time::timeout,
};

const LOCAL: &str = "127.0.0.1:0";

async fn connect(proxy: SocketAddr, target: &TcpListener) -> (TcpStream, TcpStream) {
    let mut client = TcpStream::connect(proxy).await.unwrap();
    let address = target.local_addr().unwrap();
    client
        .write_all(format!("CONNECT {address} HTTP/1.1\r\nHost: {address}\r\n\r\n").as_bytes())
        .await
        .unwrap();
    let (mut peer, _) = target.accept().await.unwrap();
    let mut head = Vec::new();
    while !head.ends_with(b"\r\n\r\n") {
        head.push(client.read_u8().await.unwrap());
    }
    assert!(head.starts_with(b"HTTP/1.1 200"));
    peer.write_all(b"hello").await.unwrap();
    let mut response = [0; 5];
    client.read_exact(&mut response).await.unwrap();
    assert_eq!(&response, b"hello");
    (client, peer)
}

#[tokio::test]
async fn inherited_dns_conflict_degrades_but_an_explicit_listener_must_bind_both_transports() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let profiles = home.path().join("profiles");
        fs::create_dir(&profiles).unwrap();
        let reservation = TcpListener::bind(LOCAL).await.unwrap();
        let dns = reservation.local_addr().unwrap();
        let busy_udp = UdpSocket::bind(dns).await.unwrap();
        let http = TcpListener::bind(LOCAL).await.unwrap();
        let proxy = http.local_addr().unwrap();
        let target = TcpListener::bind(LOCAL).await.unwrap();
        let path = profiles.join("p.yaml");
        fs::write(
            &path,
            format!(
                "port: {}\ndns: {{enable: true, listen: '{dns}', nameserver: ['rcode://success']}}\nrules: ['MATCH,DIRECT']\n",
                proxy.port()
            ),
        )
        .unwrap();
        let engine = Engine::start(
            StartOptions {
                home_dir: home.path().into(),
                config_path: path,
                profile: "p".into(),
                controller: LOCAL.into(),
                secret: "local".into(),
                ..Default::default()
            },
            Arc::new(Commands::default()),
        )
        .await
        .unwrap();
        let (tun, owner) = UnixDatagram::pair().unwrap();
        let boot = engine.view();
        let attach = |revision| {
            engine.attach_tun(
                tun.as_raw_fd(),
                TunNetworkOptions::default(),
                &boot.status.boot_id,
                "p",
                revision,
            )
        };
        drop(http);
        drop(reservation);
        engine
            .update_vpn_state("started", "preparing", true)
            .await
            .unwrap();
        attach(boot.status.config_revision).await.unwrap();
        engine
            .update_vpn_state("started", "running", true)
            .await
            .unwrap();
        TcpListener::bind(dns).await.unwrap();
        let log = fs::read_to_string(home.path().join("logs/core.jsonl")).unwrap();
        assert!(log.lines().any(|line| {
            serde_json::from_str::<serde_json::Value>(line).unwrap()["ev"] == "dns_listen_skipped"
        }));
        let (_client, _peer) = connect(proxy, &target).await;
        let update = || {
            let mut settings = DnsSettings {
                revision: "strict".into(),
                ..Default::default()
            };
            settings.entries.listen = Some(dns.to_string());
            engine.update_dns_overrides(SettingsRequest {
                boot_id: boot.status.boot_id.clone(),
                expected_revision: "default".into(),
                settings,
            })
        };
        let err = update().await.unwrap_err();
        assert_eq!(err.message, "dns_override_listen_failed");
        assert!(!home.path().join(ark_config::dns::FILE_NAME).exists());
        let old = engine.view();
        assert_eq!(old.status.config_revision, boot.status.config_revision);
        assert_eq!(old.status.forward, "running");
        assert!(old.status.tun_attached);
        let (_client, _peer) = connect(proxy, &target).await;

        drop(busy_udp);
        update().await.unwrap();
        let revision = engine.view().status.config_revision;
        assert_eq!(revision, boot.status.config_revision + 1);
        engine.detach_tun().await.unwrap();
        engine
            .update_vpn_state("started", "preparing", true)
            .await
            .unwrap();
        let busy_tcp = TcpListener::bind(dns).await.unwrap();
        assert_eq!(
            attach(revision).await.unwrap_err(),
            "profile_settings_listen_failed"
        );
        let failed = engine.view();
        assert!(!failed.status.tun_attached && !failed.status.listeners_open);
        assert!(!failed.tunnel.allows_inbound(InboundType::Tun));
        TcpListener::bind(proxy).await.unwrap();
        UdpSocket::bind(dns).await.unwrap();
        owner.send(b"owned").unwrap();
        assert_eq!(tun.recv(&mut [0; 5]).unwrap(), 5);

        drop(busy_tcp);
        attach(revision).await.unwrap();
        let client = UdpSocket::bind(LOCAL).await.unwrap();
        let query = b"\x12\x34\x01\0\0\x01\0\0\0\0\0\0\x01a\x04test\0\0\x01\0\x01";
        client.send_to(query, dns).await.unwrap();
        let mut answer = [0; 512];
        let (len, source) = client.recv_from(&mut answer).await.unwrap();
        assert_eq!(source, dns);
        assert!(len >= 12 && answer[..2] == query[..2] && answer[2] & 128 != 0);
        let mut tcp = TcpStream::connect(dns).await.unwrap();
        tcp.write_u16(query.len() as u16).await.unwrap();
        tcp.write_all(query).await.unwrap();
        let len = tcp.read_u16().await.unwrap() as usize;
        tcp.read_exact(&mut answer[..len]).await.unwrap();
        assert!(len >= 12 && answer[..2] == query[..2] && answer[2] & 128 != 0);
        engine.stop().await.unwrap();
        TcpListener::bind(dns).await.unwrap();
        UdpSocket::bind(dns).await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn active_profile_swap_rebinds_ports_or_rolls_back_without_replacing_the_host_tun() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let profiles = home.path().join("profiles");
        fs::create_dir(&profiles).unwrap();
        let reserved = TcpListener::bind(LOCAL).await.unwrap();
        let busy = TcpListener::bind(LOCAL).await.unwrap();
        let target = TcpListener::bind(LOCAL).await.unwrap();
        let occupied = TcpListener::bind(LOCAL).await.unwrap();
        let mixed = occupied.local_addr().unwrap();
        let udp = UdpSocket::bind(mixed).await.unwrap();
        let proxy = reserved.local_addr().unwrap();
        let next = busy.local_addr().unwrap();
        let config = |port| format!("port: {port}\nrules: ['MATCH,DIRECT']\n");
        let first = profiles.join("first.yaml");
        let second = profiles.join("second.yaml");
        fs::write(
            &first,
            format!("mixed-port: {}\n{}", mixed.port(), config(proxy.port())),
        )
        .unwrap();
        fs::write(&second, config(next.port())).unwrap();
        let engine = Engine::start(
            StartOptions {
                home_dir: home.path().into(),
                config_path: first,
                profile: "first".into(),
                controller: LOCAL.into(),
                secret: "local".into(),
                ..Default::default()
            },
            Arc::new(Commands::default()),
        )
        .await
        .unwrap();
        let warm = engine.view();
        assert!(!warm.status.listeners_open);
        assert!(!warm.tunnel.allows_inbound(InboundType::Tun));
        assert!(warm.tunnel.allows_inbound(InboundType::Inner));
        let (tun, owner) = UnixDatagram::pair().unwrap();
        drop(reserved);
        engine
            .update_vpn_state("started", "preparing", true)
            .await
            .unwrap();
        engine
            .attach_tun(
                tun.as_raw_fd(),
                TunNetworkOptions::default(),
                &warm.status.boot_id,
                "first",
                warm.status.config_revision,
            )
            .await
            .unwrap();
        engine
            .update_vpn_state("started", "running", true)
            .await
            .unwrap();
        let before = engine.view();
        assert!(before.status.tun_attached && before.status.listeners_open);
        assert!(warm.forward_cancel.is_cancelled());
        let (mut client, _peer) = connect(proxy, &target).await;
        assert_eq!(before.status.skipped_mixed_port, mixed.port());
        drop(occupied);
        drop(udp);
        let reload = || engine.reload(second.to_str().unwrap(), "second", Some("first"));
        assert!(reload().await.is_err());
        let failed = engine.view();
        assert_eq!(failed.status.config_revision, before.status.config_revision);
        assert_eq!(failed.status.forward, "running");
        assert!(!before.cancel.is_cancelled());
        assert_eq!(client.read(&mut [0]).await.unwrap(), 0);
        let (_client, _peer) = connect(proxy, &target).await;
        let (_mixed_client, _mixed_peer) = connect(mixed, &target).await;
        drop(busy);
        reload().await.unwrap();
        let after = engine.view();
        assert!(before.cancel.is_cancelled());
        assert!(after.status.tun_attached && after.status.listeners_open);
        assert_eq!(after.status.started_at, before.status.started_at);
        assert_eq!(
            after.status.config_revision,
            before.status.config_revision + 1
        );
        assert_eq!(after.status.profile, "second");
        assert_eq!(after.status.forward, "running");
        TcpListener::bind(proxy).await.unwrap();
        let (_client, _peer) = connect(next, &target).await;
        assert!(engine.reload("", "", None).await.is_err());
        engine
            .update_vpn_state("started", "interrupted", true)
            .await
            .unwrap();
        assert_eq!(engine.view().status.forward, "interrupted");
        assert_eq!(engine.view().status.started_at, 0);
        engine.detach_tun().await.unwrap();
        assert!(
            engine
                .update_vpn_state("started", "interrupted", true)
                .await
                .is_err()
        );
        assert_eq!(engine.view().status.forward, "failed");
        engine
            .update_vpn_state("stopped", "stopped", false)
            .await
            .unwrap();
        assert_eq!(engine.view().status.started_at, 0);
        TcpListener::bind(next).await.unwrap();
        owner.send(b"original").unwrap();
        assert_eq!(tun.recv(&mut [0; 8]).unwrap(), 8);
        engine.stop().await.unwrap();
        // 比较失败时刻的不可变快照；断言失败也必须先唤醒并回收 TUN 监测线程。
        assert_eq!(
            failed.listener_ports().mixed,
            isize::try_from(mixed.port()).unwrap()
        );
        assert_eq!(failed.status.skipped_mixed_port, 0);
        assert!(!engine.view().status.running);
    })
    .await
    .unwrap();
}
