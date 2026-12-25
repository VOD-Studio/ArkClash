use std::io;
use std::net::Ipv4Addr;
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
}

impl Default for TunNetworkOptions {
    fn default() -> Self {
        Self {
            stack: "gvisor".into(),
            ipv6: false,
            dns_hijacking: true,
            mtu: 1500,
            congestion_controller: "cubic".into(),
        }
    }
}

impl TunNetworkOptions {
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
            inet4_address: vec!["172.19.0.1/30".parse().unwrap()],
            inet6_address: if self.ipv6 {
                vec!["fdfe:dcba:9876::1/126".parse().unwrap()]
            } else {
                Vec::new()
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
