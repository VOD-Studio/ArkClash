#![cfg(all(target_os = "linux", not(target_env = "ohos")))]

use std::{
    fs, net::SocketAddr, os::fd::AsRawFd, os::unix::net::UnixDatagram, sync::Arc, time::Duration,
};

use ark_config::options::StartOptions;
use ark_ctrl::Commands;
use ark_engine::{Engine, TunNetworkOptions};
use mahoro_common::metadata::InboundType;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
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
async fn active_profile_swap_rebinds_ports_or_rolls_back_without_replacing_the_host_tun() {
    timeout(Duration::from_secs(10), async {
        let home = tempfile::tempdir().unwrap();
        let profiles = home.path().join("profiles");
        fs::create_dir(&profiles).unwrap();
        let reserved = TcpListener::bind(LOCAL).await.unwrap();
        let busy = TcpListener::bind(LOCAL).await.unwrap();
        let target = TcpListener::bind(LOCAL).await.unwrap();
        let proxy = reserved.local_addr().unwrap();
        let next = busy.local_addr().unwrap();
        let config = |port| format!("port: {port}\nrules: ['MATCH,DIRECT']\n");
        let first = profiles.join("first.yaml");
        let second = profiles.join("second.yaml");
        fs::write(&first, config(proxy.port())).unwrap();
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
        let reload = || engine.reload(second.to_str().unwrap(), "second", Some("first"));
        assert!(reload().await.is_err());
        let failed = engine.view();
        assert_eq!(failed.status.config_revision, before.status.config_revision);
        assert_eq!(failed.status.forward, "running");
        assert!(!before.cancel.is_cancelled());
        assert_eq!(client.read(&mut [0]).await.unwrap(), 0);
        let (_client, _peer) = connect(proxy, &target).await;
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
        assert!(!engine.view().status.running);
    })
    .await
    .unwrap();
}
