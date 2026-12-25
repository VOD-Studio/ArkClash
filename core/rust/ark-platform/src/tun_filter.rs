use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::sync::{PoisonError, RwLock};

// 默认虚拟网段：即使尚未挂载或刚释放 TUN，也不把它们当作物理 DNS 或 Tailscale 端点。
const DEFAULT_V4: (Ipv4Addr, u8) = (Ipv4Addr::new(172, 19, 0, 1), 30);
const DEFAULT_V6: (Ipv6Addr, u8) = (Ipv6Addr::new(0xfdfe, 0xdcba, 0x9876, 0, 0, 0, 0, 1), 126);

#[derive(Clone, Copy, Default)]
struct ActiveTun {
    v4: Option<(Ipv4Addr, u8)>,
    v6: Option<(Ipv6Addr, u8)>,
}

static ACTIVE: RwLock<ActiveTun> = RwLock::new(ActiveTun { v4: None, v6: None });

fn in_v4_subnet(ip: Ipv4Addr, (base, prefix): (Ipv4Addr, u8)) -> bool {
    if prefix == 0 {
        return true;
    }
    let shift = 32 - prefix;
    (ip.to_bits() >> shift) == (base.to_bits() >> shift)
}

fn in_v6_subnet(ip: Ipv6Addr, (base, prefix): (Ipv6Addr, u8)) -> bool {
    if prefix == 0 {
        return true;
    }
    let shift = 128 - prefix;
    (ip.to_bits() >> shift) == (base.to_bits() >> shift)
}

fn next_v4(ip: Ipv4Addr) -> Option<Ipv4Addr> {
    ip.to_bits().checked_add(1).map(Ipv4Addr::from_bits)
}

fn next_v6(ip: Ipv6Addr) -> Option<Ipv6Addr> {
    ip.to_bits().checked_add(1).map(Ipv6Addr::from_bits)
}

pub(crate) fn update(v4: Option<(Ipv4Addr, u8)>, v6: Option<(Ipv6Addr, u8)>) {
    *ACTIVE.write().unwrap_or_else(PoisonError::into_inner) = ActiveTun { v4, v6 };
}

pub(crate) fn is_virtual_dns(ip: IpAddr) -> bool {
    let active = *ACTIVE.read().unwrap_or_else(PoisonError::into_inner);
    match ip {
        IpAddr::V4(v4) => {
            next_v4(DEFAULT_V4.0) == Some(v4)
                || active.v4.and_then(|(base, _)| next_v4(base)) == Some(v4)
        }
        IpAddr::V6(v6) => {
            next_v6(DEFAULT_V6.0) == Some(v6)
                || active.v6.and_then(|(base, _)| next_v6(base)) == Some(v6)
        }
    }
}

pub(crate) fn is_virtual_subnet_v4(ip: Ipv4Addr) -> bool {
    let active = *ACTIVE.read().unwrap_or_else(PoisonError::into_inner);
    in_v4_subnet(ip, DEFAULT_V4) || active.v4.is_some_and(|subnet| in_v4_subnet(ip, subnet))
}

pub(crate) fn is_virtual_subnet_v6(ip: Ipv6Addr) -> bool {
    let active = *ACTIVE.read().unwrap_or_else(PoisonError::into_inner);
    in_v6_subnet(ip, DEFAULT_V6) || active.v6.is_some_and(|subnet| in_v6_subnet(ip, subnet))
}

#[cfg(test)]
pub(crate) struct TestGuard {
    _lock: std::sync::MutexGuard<'static, ()>,
}

#[cfg(test)]
impl Drop for TestGuard {
    fn drop(&mut self) {
        update(None, None);
    }
}

#[cfg(test)]
pub(crate) fn with_test_subnets(
    v4: Option<(Ipv4Addr, u8)>,
    v6: Option<(Ipv6Addr, u8)>,
) -> TestGuard {
    use std::sync::Mutex;
    static TEST_LOCK: Mutex<()> = Mutex::new(());
    let lock = TEST_LOCK.lock().unwrap_or_else(PoisonError::into_inner);
    update(v4, v6);
    TestGuard { _lock: lock }
}
