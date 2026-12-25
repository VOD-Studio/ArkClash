use std::io;
use std::net::{Ipv4Addr, Ipv6Addr};
use std::os::fd::{FromRawFd, OwnedFd, RawFd};
use std::sync::Arc;
use std::time::Duration;

use ark_ctrl::Commands;
use mahoro_inbound::CurrentTunnel;
pub use mahoro_inbound::tun::BufferPool;
use mahoro_inbound::tun::{Congestion, TunListener, TunOptions};
use serde::Deserialize;

mod health;
#[cfg(test)]
mod tests;

const DEFAULT_IPV4: (Ipv4Addr, u8) = (Ipv4Addr::new(172, 19, 0, 1), 30);
const DEFAULT_IPV6: (Ipv6Addr, u8) = (Ipv6Addr::new(0xfdfe, 0xdcba, 0x9876, 0, 0, 0, 0, 1), 126);

/// 只读取 VpnNetworkSettings 中影响内核的字段。路由和应用名单由系统 VPN 服务处理。
#[derive(Clone, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct TunNetworkOptions {
    #[serde(alias = "Stack")]
    pub stack: String,
    #[serde(alias = "IPv6")]
    pub ipv6: bool,
    #[serde(alias = "DNSHijacking")]
    pub dns_hijacking: bool,
    #[serde(alias = "MTU")]
    pub mtu: u32,
    #[serde(alias = "CongestionController")]
    pub congestion_controller: String,
    #[serde(alias = "Inet4Address")]
    pub inet4_address: String,
    #[serde(alias = "Inet6Address")]
    pub inet6_address: String,
}

impl Default for TunNetworkOptions {
    fn default() -> Self {
        Self {
            stack: "gvisor".into(),
            ipv6: false,
            dns_hijacking: true,
            mtu: 1500,
            congestion_controller: "cubic".into(),
            inet4_address: String::new(),
            inet6_address: String::new(),
        }
    }
}

fn parse_prefix_len(text: &str, max: u8) -> Option<u8> {
    if text.is_empty() || (text.len() > 1 && text.starts_with('0')) {
        return None;
    }
    let prefix = text.parse::<u8>().ok()?;
    (prefix <= max).then_some(prefix)
}

fn parse_tun_ipv4(raw: &str) -> Result<(Ipv4Addr, u8), String> {
    let text = raw.trim();
    if text.is_empty() {
        return Ok(DEFAULT_IPV4);
    }
    let (ip_str, prefix_str) = text
        .split_once('/')
        .ok_or_else(|| "invalid tun ipv4 address".to_owned())?;
    let prefix =
        parse_prefix_len(prefix_str, 32).ok_or_else(|| "invalid tun ipv4 address".to_owned())?;
    let ip: Ipv4Addr = ip_str
        .parse()
        .map_err(|_| "invalid tun ipv4 address".to_owned())?;
    if ip.is_unspecified() || ip.is_loopback() || ip.is_multicast() || ip.is_broadcast() {
        return Err("invalid tun ipv4 address".into());
    }
    if prefix >= 31 {
        return Err("tun ipv4 subnet has no room for dns".into());
    }
    let bits = ip.to_bits();
    let host_mask = u32::MAX >> prefix;
    let host = bits & host_mask;
    if host == 0 || host >= host_mask - 1 {
        return Err("tun ipv4 subnet has no room for dns".into());
    }
    let dns = Ipv4Addr::from_bits(bits + 1);
    if dns.is_unspecified() || dns.is_loopback() || dns.is_multicast() || dns.is_broadcast() {
        return Err("invalid tun ipv4 address".into());
    }
    Ok((ip, prefix))
}

fn parse_tun_ipv6(raw: &str) -> Result<(Ipv6Addr, u8), String> {
    let text = raw.trim();
    if text.is_empty() {
        return Ok(DEFAULT_IPV6);
    }
    let (ip_str, prefix_str) = text
        .split_once('/')
        .ok_or_else(|| "invalid tun ipv6 address".to_owned())?;
    let prefix =
        parse_prefix_len(prefix_str, 128).ok_or_else(|| "invalid tun ipv6 address".to_owned())?;
    let ip: Ipv6Addr = ip_str
        .parse()
        .map_err(|_| "invalid tun ipv6 address".to_owned())?;
    if ip.is_unspecified() || ip.is_loopback() || ip.is_multicast() || ip.to_ipv4_mapped().is_some()
    {
        return Err("invalid tun ipv6 address".into());
    }
    if prefix >= 128 {
        return Err("tun ipv6 subnet has no room for dns".into());
    }
    let bits = ip.to_bits();
    let host_mask = u128::MAX >> prefix;
    if (bits & host_mask) == host_mask {
        return Err("tun ipv6 subnet has no room for dns".into());
    }
    let dns = Ipv6Addr::from_bits(bits + 1);
    if dns.is_unspecified()
        || dns.is_loopback()
        || dns.is_multicast()
        || dns.to_ipv4_mapped().is_some()
    {
        return Err("invalid tun ipv6 address".into());
    }
    Ok((ip, prefix))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TunSubnets {
    pub ipv4: (Ipv4Addr, u8),
    pub ipv6: Option<(Ipv6Addr, u8)>,
}

impl TunNetworkOptions {
    /// 解析本次挂载使用的 IPv4 与（启用 IPv6 时的）IPv6 子网，用于同步平台过滤表。
    pub fn resolved_subnets(&self) -> Result<TunSubnets, String> {
        let ipv4 = parse_tun_ipv4(&self.inet4_address)?;
        let ipv6 = if self.ipv6 || !self.inet6_address.trim().is_empty() {
            let parsed = parse_tun_ipv6(&self.inet6_address)?;
            self.ipv6.then_some(parsed)
        } else {
            None
        };
        Ok(TunSubnets { ipv4, ipv6 })
    }

    fn options(mut self) -> Result<TunOptions, String> {
        // 旧快照中还可能有 system/mixed。鸿蒙的策略路由不支持依靠系统 TCP 回环接管。
        self.stack.make_ascii_lowercase();
        if !matches!(
            self.stack.as_str(),
            "gvisor" | "mips" | "tcpip" | "system" | "mixed"
        ) {
            return Err("unknown tun stack".into());
        }
        let minimum = if self.ipv6 { 1280 } else { 576 };
        if !(minimum..=1500).contains(&self.mtu) {
            return Err(format!("invalid tun mtu {}", self.mtu));
        }
        let subnets = self.resolved_subnets()?;
        let (v4_ip, v4_prefix) = subnets.ipv4;
        self.congestion_controller.make_ascii_lowercase();
        let congestion = match self.congestion_controller.as_str() {
            "" | "cubic" => Congestion::Cubic,
            "reno" => Congestion::Reno,
            "bbr" => Congestion::BbrV1,
            "bbr3" => Congestion::Bbr,
            _ => return Err("invalid TCP congestion control".into()),
        };
        // 地址须与 shared/VpnNetwork.ets 一致。Mahoro 自动接管每个接口地址的下一地址
        // 的 53 端口；关闭通用劫持时，系统配置的两条 VPN DNS 仍然可用。
        Ok(TunOptions {
            device: "arkclash".into(),
            mtu: self.mtu,
            gso: false,
            inet4_address: vec![
                format!("{v4_ip}/{v4_prefix}")
                    .parse()
                    .map_err(|_| "invalid tun ipv4 address".to_owned())?,
            ],
            inet6_address: match subnets.ipv6 {
                Some((v6_ip, v6_prefix)) => vec![
                    format!("{v6_ip}/{v6_prefix}")
                        .parse()
                        .map_err(|_| "invalid tun ipv6 address".to_owned())?,
                ],
                None => Vec::new(),
            },
            loopback_addresses: Vec::new(),
            dns_hijack: if self.dns_hijacking {
                vec![(Ipv4Addr::UNSPECIFIED, 53).into()]
            } else {
                Vec::new()
            },
            disable_icmp_forwarding: false,
            icmp_timeout: Duration::from_secs(10),
            congestion: Some(congestion),
            route: Default::default(),
        })
    }
}

#[must_use]
pub struct Tun {
    listener: TunListener,
    monitor: health::Monitor,
    ipv6: bool,
}

impl Tun {
    /// 系统保留原件及其关闭权。Mahoro 接管副本后，挂载期间不能清除共享的 O_NONBLOCK。
    pub async fn attach(
        fd: RawFd,
        network: TunNetworkOptions,
        current: CurrentTunnel,
        commands: Arc<Commands>,
    ) -> Result<Self, String> {
        if fd <= 0 {
            return Err("invalid tun fd".into());
        }
        let ipv6 = network.ipv6;
        let options = network.options()?;
        // SAFETY: 直接让内核校验来自 C ABI 的整数，不为可能无效的 fd 构造 BorrowedFd。
        let copy = unsafe { libc::fcntl(fd, libc::F_DUPFD_CLOEXEC, 0) };
        if copy < 0 {
            return Err(format!("duplicate tun fd: {}", io::Error::last_os_error()));
        }
        // SAFETY: F_DUPFD_CLOEXEC 返回本次调用独占的新描述符。
        let queue = unsafe { OwnedFd::from_raw_fd(copy) };
        #[cfg(target_os = "linux")]
        let (listener, observer) = {
            let (observer, driver) = health::Observer::new(queue.try_clone().ok());
            let listener = TunListener::start_from_fd_with_options(
                &options,
                current,
                queue,
                driver,
                Default::default(),
            )
            .await?;
            (listener, observer)
        };
        #[cfg(not(target_os = "linux"))]
        let (listener, observer) = (
            TunListener::start_from_fd(&options, current, queue)?,
            health::Observer {},
        );
        Ok(Self {
            listener,
            monitor: observer.start(commands),
            ipv6,
        })
    }

    pub fn ipv6(&self) -> bool {
        self.ipv6
    }

    pub fn buffer_pool(&self) -> BufferPool {
        self.listener.buffer_pool()
    }

    pub fn monitor(&mut self, boot_id: &str, started_at: i64) {
        self.monitor.activate(boot_id, started_at);
    }

    /// 监视任务失败也必须回收监听器，不能重试关闭可能已被复用的 fd。
    pub async fn close(self) -> Result<(), String> {
        let monitor = self.monitor.close().await;
        let listener = self
            .listener
            .close_checked()
            .await
            .map_err(|error| format!("close tun: {error}"));
        listener.and(monitor)
    }
}
