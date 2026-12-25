use super::*;
use mahoro_inbound::tun::dns_hijack_addresses;
use std::net::SocketAddr;

#[test]
fn vpn_snapshot_keeps_system_dns_when_general_hijacking_is_off() {
    let network: TunNetworkOptions = serde_json::from_str(
        r#"{"stack":"mips","ipv6":true,"mtu":1280,"dnsHijacking":false,
            "congestionController":"bbr3","bypassPrivateRoute":true,"excludedApplications":[]}"#,
    )
    .unwrap();
    let options = network.options().unwrap();
    let dns = dns_hijack_addresses(
        &options.dns_hijack,
        options.inet4_address.iter().chain(&options.inet6_address),
    );
    assert_eq!(
        dns,
        [
            "172.19.0.2:53".parse::<SocketAddr>().unwrap(),
            "[fdfe:dcba:9876::2]:53".parse().unwrap()
        ]
    );
    assert_eq!(options.congestion, Some(Congestion::Bbr));
    assert_eq!(options.mtu, 1280);
}

#[test]
fn legacy_stacks_apply_user_congestion_and_validate_address_family_mtu() {
    for (stack, algorithm, expected) in [
        ("GVisor", "bbr", Congestion::BbrV1),
        ("mips", "BBR3", Congestion::Bbr),
        ("system", "reno", Congestion::Reno),
        ("mixed", "cubic", Congestion::Cubic),
        ("tcpip", "bbr3", Congestion::Bbr),
    ] {
        let settings = TunNetworkOptions {
            stack: stack.into(),
            congestion_controller: algorithm.into(),
            mtu: 576,
            ..Default::default()
        };
        let options = settings.options().unwrap();
        assert_eq!(options.congestion, Some(expected));
        assert!(options.inet6_address.is_empty());
        assert_eq!(
            options.dns_hijack,
            ["0.0.0.0:53".parse::<SocketAddr>().unwrap()]
        );
    }
    for json in [
        r#"{"stack":"unknown"}"#,
        r#"{"congestionController":"invalid"}"#,
        r#"{"mtu":575}"#,
        r#"{"ipv6":true,"mtu":1279}"#,
        r#"{"mtu":1501}"#,
        r#"{"inet4Address":"10.0.0.1"}"#,
        r#"{"inet4Address":"10.0.0.0/30"}"#,
        r#"{"inet4Address":"10.0.0.2/30"}"#,
        r#"{"inet4Address":"10.0.0.1/31"}"#,
        r#"{"inet4Address":"127.0.0.1/24"}"#,
        r#"{"inet4Address":"224.0.0.1/24"}"#,
        r#"{"inet4Address":"fd12::1/64"}"#,
        r#"{"ipv6":true,"inet6Address":"10.0.0.1/24"}"#,
        r#"{"ipv6":true,"inet6Address":"::1/64"}"#,
        r#"{"ipv6":true,"inet6Address":"::ffff:10.0.0.1/120"}"#,
        r#"{"ipv6":true,"inet6Address":"fd12::3/126"}"#,
        r#"{"ipv6":true,"inet6Address":"fd12::1/128"}"#,
    ] {
        let settings: TunNetworkOptions = serde_json::from_str(json).unwrap();
        assert!(settings.options().is_err(), "{json}");
    }
}

#[test]
fn custom_tun_cidr_sets_interface_addresses_and_derived_dns() {
    let network: TunNetworkOptions = serde_json::from_str(
        r#"{"ipv6":true,"dnsHijacking":false,"congestionController":"bbr3",
            "inet4Address":"10.1.0.255/23","inet6Address":"fd12::ffff/96"}"#,
    )
    .unwrap();
    let subnets = network.resolved_subnets().unwrap();
    assert_eq!(subnets.ipv4, (Ipv4Addr::new(10, 1, 0, 255), 23));
    assert_eq!(
        subnets.ipv6,
        Some((Ipv6Addr::new(0xfd12, 0, 0, 0, 0, 0, 0, 0xffff), 96))
    );
    let options = network.options().unwrap();
    assert_eq!(options.inet4_address, ["10.1.0.255/23".parse().unwrap()]);
    assert_eq!(options.inet6_address, ["fd12::ffff/96".parse().unwrap()]);
    let dns = dns_hijack_addresses(
        &options.dns_hijack,
        options.inet4_address.iter().chain(&options.inet6_address),
    );
    assert_eq!(
        dns,
        [
            "10.1.1.0:53".parse::<SocketAddr>().unwrap(),
            "[fd12::1:0]:53".parse().unwrap(),
        ]
    );
}

#[cfg(target_os = "linux")]
mod device {
    use super::*;
    use mahoro_core::config::parse_and_validate;
    use mahoro_core::stats::ConnectionManager;
    use mahoro_core::tunnel::Tunnel;
    use serde_json::{Value, json};
    use socket2::{Domain, Socket, Type};
    use std::io::Read;
    use std::net::Shutdown;
    use std::os::fd::{AsFd, AsRawFd};
    use tokio::io::{Interest, unix::AsyncFd};
    use tokio::sync::mpsc;
    use tokio::time::{Instant, sleep, timeout};

    // 发往 VPN 网段内的地址，由用户态协议栈应答，不需要 ICMP 出站权限。
    const ECHO: [u8; 32] = [
        0x45, 0, 0, 32, 0, 0, 0, 0, 64, 1, 0x22, 0xb4, 172, 19, 0, 1, 172, 19, 0, 2, 8, 0, 0x06,
        0xfa, 0x12, 0x34, 0, 1, b'p', b'i', b'n', b'g',
    ];

    fn current() -> CurrentTunnel {
        let config = parse_and_validate(b"find-process-mode: 'off'\nprofile: {store-selected: false}\nrules:\n  - MATCH,REJECT\n").unwrap();
        let tunnel =
            Tunnel::from_validated_config(&config, None, ConnectionManager::new()).unwrap();
        Arc::new(move || tunnel.clone())
    }

    fn pair() -> (Socket, Socket) {
        // OHOS shell 禁止 AF_UNIX 数据报收发，SEQPACKET 同样保留包边界。
        let (owner, peer) = Socket::pair(Domain::UNIX, Type::SEQPACKET, None).unwrap();
        peer.set_nonblocking(true).unwrap();
        (owner, peer)
    }

    fn reports() -> (Arc<Commands>, mpsc::UnboundedReceiver<(i64, Value)>) {
        let (tx, rx) = mpsc::unbounded_channel();
        let commands = Arc::new(Commands::default());
        commands.set_dispatcher(Some(Arc::new(move |id, name, body| {
            assert_eq!(name, "vpn/stalled");
            tx.send((id, serde_json::from_str(body).unwrap())).unwrap();
        })));
        (commands, rx)
    }

    #[tokio::test]
    async fn icmp_round_trip_and_detach_release_both_copies_not_the_original() {
        let (mut owner, peer) = pair();
        // SAFETY: AsyncFd 独占 peer，直到注销都不关闭或替换它。
        let peer = unsafe { AsyncFd::register(peer) }.unwrap();
        let (commands, mut faults) = reports();
        let settings = TunNetworkOptions {
            ipv6: true,
            ..Default::default()
        };
        let mut tun = Tun::attach(owner.as_raw_fd(), settings, current(), commands)
            .await
            .unwrap();
        assert!(tun.ipv6());
        tun.monitor("boot", 1);
        assert_eq!(peer.get_ref().send(&ECHO).unwrap(), ECHO.len());
        let mut reply = [0; 1500];
        let length = timeout(
            Duration::from_secs(2),
            peer.async_io(Interest::READABLE, |mut fd| fd.read(&mut reply)),
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(&reply[12..16], &ECHO[16..20]);
        assert_eq!(&reply[16..20], &ECHO[12..16]);
        assert_eq!(reply[20], 0);
        assert_eq!(&reply[24..length], &ECHO[24..]);
        timeout(Duration::from_secs(1), tun.close())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            faults.try_recv(),
            Err(mpsc::error::TryRecvError::Disconnected)
        );
        assert_eq!(peer.get_ref().send(b"owned").unwrap(), 5);
        assert_eq!(owner.read(&mut reply).unwrap(), 5);
        assert_eq!(&reply[..5], b"owned");
        drop(owner);
        assert_eq!(peer.get_ref().read(&mut reply).unwrap(), 0);
    }

    #[tokio::test]
    async fn invalid_or_unregistrable_descriptors_fail_without_taking_ownership() {
        let current = current();
        let file = std::fs::File::open("/dev/null").unwrap();
        let flags = || {
            // SAFETY: 仅查询存活的 file 的文件状态标志。
            unsafe { libc::fcntl(file.as_raw_fd(), libc::F_GETFL) }
        };
        let before = flags();
        assert!(before >= 0);
        for fd in [-1, 0, i32::MAX, file.as_raw_fd()] {
            assert!(
                Tun::attach(fd, Default::default(), current.clone(), Arc::default())
                    .await
                    .is_err()
            );
        }
        assert_eq!(flags(), before);
    }

    #[tokio::test]
    async fn queued_input_survives_read_watch_and_only_a_new_session_rearms_it() {
        let (mut owner, peer) = pair();
        owner.set_nonblocking(true).unwrap();
        let window = Duration::from_millis(60);
        let (observer, _) = health::Observer::with_window(
            Some(owner.as_fd().try_clone_to_owned().unwrap()),
            window,
        );
        let (commands, mut faults) = reports();
        let monitor = observer.start(commands.clone());
        monitor.activate("one", 41);
        sleep(Duration::from_millis(120)).await;
        assert!(faults.is_empty());
        peer.send(b"drained").unwrap();
        sleep(Duration::from_millis(20)).await;
        let mut buf = [0; 16];
        assert_eq!(owner.read(&mut buf).unwrap(), 7);
        sleep(Duration::from_millis(100)).await;
        assert!(faults.is_empty());
        let queued = Instant::now();
        peer.send(b"queued").unwrap();
        let (id, fault) = timeout(Duration::from_secs(2), faults.recv())
            .await
            .unwrap()
            .unwrap();
        assert!(queued.elapsed() >= window);
        assert_eq!(
            fault,
            json!({"bootId":"one", "startedAt":41,"reason":"read"})
        );
        assert!(commands.reply(id, 200, "{}"));
        monitor.activate("one", 41);
        sleep(Duration::from_millis(120)).await;
        assert!(faults.is_empty());
        monitor.activate("two", 42);
        let (id, fault) = timeout(Duration::from_secs(2), faults.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            fault,
            json!({"bootId":"two", "startedAt":42,"reason":"read"})
        );
        timeout(Duration::from_secs(1), monitor.close())
            .await
            .unwrap()
            .unwrap();
        assert!(!commands.reply(id, 200, "{}"));
        let n = owner.read(&mut buf).unwrap();
        assert_eq!(&buf[..n], b"queued");
    }

    #[tokio::test]
    async fn independent_poll_watch_does_not_starve_concurrent_async_fd_reader() {
        let (owner, peer) = pair();
        owner.set_nonblocking(true).unwrap();
        let watch_copy = owner.as_fd().try_clone_to_owned().unwrap();
        let reader_copy = owner.try_clone().unwrap();
        let window = Duration::from_millis(40);
        let (observer, _) = health::Observer::with_window(Some(watch_copy), window);
        let (commands, mut faults) = reports();
        let monitor = observer.start(commands.clone());
        monitor.activate("boot", 7);
        // SAFETY: AsyncFd 独占 reader_copy，直到注销不关闭或替换。
        let reader = unsafe { AsyncFd::register(reader_copy) }.unwrap();
        let mut buf = [0u8; 8];
        for i in 1u8..=4 {
            peer.send(&[i]).unwrap();
            let n = timeout(
                Duration::from_secs(1),
                reader.async_io(Interest::READABLE, |mut fd| fd.read(&mut buf)),
            )
            .await
            .unwrap()
            .unwrap();
            assert_eq!(&buf[..n], &[i]);
            sleep(Duration::from_millis(60)).await;
            assert!(faults.is_empty(), "active reader stalled on round {i}");
        }
        peer.send(&[99]).unwrap();
        let (_, fault) = timeout(Duration::from_secs(2), faults.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            fault,
            json!({"bootId":"boot", "startedAt":7,"reason":"read"})
        );
        monitor.close().await.unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn unavailable_read_watch_still_delivers_sustained_driver_write_failure() {
        let (owner, peer) = pair();
        let (observer, driver) = health::Observer::new(None);
        let (commands, mut faults) = reports();
        let listener = TunListener::start_from_fd_with_options(
            &TunNetworkOptions::default().options().unwrap(),
            current(),
            owner.as_fd().try_clone_to_owned().unwrap(),
            driver,
            Default::default(),
        )
        .await
        .unwrap();
        let monitor = observer.start(commands.clone());
        monitor.activate("boot", 17);
        let (id, fault) = timeout(Duration::from_secs(1), faults.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(fault["reason"], "unavailable");
        assert!(commands.reply(id, 200, "{}"));
        peer.shutdown(Shutdown::Read).unwrap();
        for _ in 0..2 {
            peer.send(&ECHO).unwrap();
            sleep(Duration::from_secs(4)).await;
            assert!(faults.is_empty());
        }
        peer.send(&ECHO).unwrap();
        let (_, fault) = timeout(Duration::from_secs(1), faults.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            fault,
            json!({"bootId":"boot", "startedAt":17,"reason":"write"})
        );
        monitor.close().await.unwrap();
        listener.close_checked().await.unwrap();
    }
}
