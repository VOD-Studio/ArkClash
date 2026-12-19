use std::sync::Arc;

use ark_ctrl::Commands;
use tokio::sync::watch;
use tokio::task::JoinHandle;
use tokio_util::sync::CancellationToken;

#[cfg(target_os = "linux")]
use {
    mahoro_inbound::tun::{TunFdOptions, TunHealthCounters},
    std::io,
    std::os::fd::{AsFd, AsRawFd, OwnedFd},
    std::time::Duration,
    tokio::io::{Interest, unix::AsyncFd},
    tokio::sync::Notify,
};

#[cfg(target_os = "linux")]
const WINDOW: Duration = Duration::from_secs(8);

#[derive(Clone, Default)]
struct Session {
    boot_id: String,
    started_at: i64,
}

impl Session {
    async fn report(&self, reason: &str, commands: &Commands, cancel: &CancellationToken) {
        let body = serde_json::json!({
            "bootId": self.boot_id,
            "startedAt": self.started_at,
            "reason": reason,
        });
        // 宿主可能在回复前就回调 detach。Commands 限时三秒，关闭时立即取消等待。
        let _ = commands
            .invoke("vpn/stalled", &body.to_string(), cancel)
            .await;
    }
}

pub(super) struct Monitor {
    updates: watch::Sender<Session>,
    cancel: CancellationToken,
    task: JoinHandle<()>,
}

impl Monitor {
    pub(super) fn activate(&self, boot_id: &str, started_at: i64) {
        self.updates.send_if_modified(|session| {
            if session.boot_id == boot_id && session.started_at == started_at {
                return false;
            }
            session.boot_id.clear();
            session.boot_id.push_str(boot_id);
            session.started_at = started_at;
            true
        });
    }

    pub(super) async fn close(self) -> Result<(), String> {
        self.cancel.cancel();
        self.task.await.map_err(|_| "tun monitor failed".into())
    }
}

pub(super) struct Observer {
    #[cfg(target_os = "linux")]
    source: Option<OwnedFd>,
    #[cfg(target_os = "linux")]
    health: Arc<TunHealthCounters>,
    #[cfg(target_os = "linux")]
    write_fault: Arc<Notify>,
}

impl Observer {
    #[cfg(target_os = "linux")]
    pub(super) fn new(source: Option<OwnedFd>) -> (Self, TunFdOptions) {
        let write_fault = Arc::new(Notify::new());
        let signal = write_fault.clone();
        let health = Arc::new(TunHealthCounters::new(WINDOW, move || signal.notify_one()));
        let driver = TunFdOptions {
            allow_io_uring: false,
            health: Some(health.clone()),
        };
        (
            Self {
                source,
                health,
                write_fault,
            },
            driver,
        )
    }

    pub(super) fn start(self, commands: Arc<Commands>) -> Monitor {
        let (updates, mut sessions) = watch::channel(Session::default());
        let cancel = CancellationToken::new();
        let stop = cancel.clone();
        let task = tokio::spawn(async move {
            let mut active = false;
            let mut session = Session::default();
            loop {
                tokio::select! {
                    biased;
                    _ = stop.cancelled() => break,
                    changed = sessions.changed() => {
                        if changed.is_err() {
                            break;
                        }
                        session = sessions.borrow_and_update().clone();
                        active = true;
                    }
                    _ = self.watch(&session, &commands, &stop), if active => active = false,
                }
            }
        });
        Monitor {
            updates,
            cancel,
            task,
        }
    }

    async fn watch(&self, session: &Session, commands: &Commands, cancel: &CancellationToken) {
        #[cfg(target_os = "linux")]
        {
            let reason = tokio::select! {
                _ = self.write_fault.notified() => "write",
                result = self.watch_reads() => match result {
                    Ok(()) => "read",
                    Err(()) => {
                        session.report("unavailable", commands, cancel).await;
                        self.write_fault.notified().await;
                        "write"
                    }
                },
            };
            session.report(reason, commands, cancel).await;
        }
        #[cfg(not(target_os = "linux"))]
        session.report("unavailable", commands, cancel).await;
    }

    #[cfg(target_os = "linux")]
    async fn watch_reads(&self) -> Result<(), ()> {
        let source = self.source.as_ref().ok_or(())?;
        loop {
            let before = self.health.read_packets();
            {
                // SAFETY: 只借用监视器独占的副本，注销前不关闭、不替换，也不从队列取包。
                let ready =
                    unsafe { AsyncFd::register_with_interest(source.as_fd(), Interest::READABLE) }
                        .map_err(|_| ())?;
                drop(ready.readable().await.map_err(|_| ())?);
            }
            // 空闲时无定时器。观察窗内先注销可读事件，避免持续下载时每个包都唤醒监视器。
            tokio::time::sleep(WINDOW).await;
            if self.health.read_packets() == before
                && pending(source)?
                && self.health.read_packets() == before
            {
                return Ok(());
            }
        }
    }
}

#[cfg(target_os = "linux")]
fn pending(source: &OwnedFd) -> Result<bool, ()> {
    let mut fd = libc::pollfd {
        fd: source.as_raw_fd(),
        events: libc::POLLIN,
        revents: 0,
    };
    loop {
        // SAFETY: 传入单个存活的 pollfd，超时为零，不阻塞运行时。
        if unsafe { libc::poll(&mut fd, 1, 0) } >= 0 {
            if fd.revents & libc::POLLNVAL != 0 {
                return Err(());
            }
            return Ok(fd.revents & (libc::POLLIN | libc::POLLERR | libc::POLLHUP) != 0);
        }
        if io::Error::last_os_error().kind() != io::ErrorKind::Interrupted {
            return Err(());
        }
    }
}
