use std::sync::Arc;

use ark_ctrl::Commands;
use tokio::sync::watch;
use tokio::task::JoinHandle;
use tokio_util::sync::CancellationToken;

#[cfg(target_os = "linux")]
use {
    mahoro_inbound::tun::{TunFdOptions, TunHealthCounters},
    std::io,
    std::os::fd::{AsRawFd, FromRawFd, OwnedFd},
    std::sync::atomic::{AtomicBool, Ordering},
    std::time::Duration,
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

#[cfg(target_os = "linux")]
struct PollWake {
    read: OwnedFd,
    write: OwnedFd,
}

#[cfg(target_os = "linux")]
impl PollWake {
    fn new() -> io::Result<Self> {
        let mut fds = [-1; 2];
        // SAFETY: 传入长度为 2 的有效数组，成功后两条描述符均由 OwnedFd 独占托管。
        if unsafe { libc::pipe(fds.as_mut_ptr()) } != 0 {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: pipe 刚返回的独立描述符，立刻交由 OwnedFd 防止中途失败泄漏。
        let read = unsafe { OwnedFd::from_raw_fd(fds[0]) };
        // SAFETY: 同上。
        let write = unsafe { OwnedFd::from_raw_fd(fds[1]) };
        for fd in [&read, &write] {
            // SAFETY: 仅为本管道端点设置 FD_CLOEXEC 与 O_NONBLOCK。
            if unsafe { libc::fcntl(fd.as_raw_fd(), libc::F_SETFD, libc::FD_CLOEXEC) } != 0 {
                return Err(io::Error::last_os_error());
            }
            // SAFETY: 读取当前状态标志；fd 由上面的 OwnedFd 持有且仍打开。
            let flags = unsafe { libc::fcntl(fd.as_raw_fd(), libc::F_GETFL) };
            if flags < 0 {
                return Err(io::Error::last_os_error());
            }
            // SAFETY: 仅为本管道端点附加 O_NONBLOCK。
            if unsafe { libc::fcntl(fd.as_raw_fd(), libc::F_SETFL, flags | libc::O_NONBLOCK) } != 0
            {
                return Err(io::Error::last_os_error());
            }
        }
        Ok(Self { read, write })
    }

    fn signal(&self) {
        let byte = [1u8];
        // SAFETY: 写端非阻塞；缓冲区满代表已有未读唤醒字节，忽略 EAGAIN。
        let _ = unsafe { libc::write(self.write.as_raw_fd(), byte.as_ptr().cast(), 1) };
    }

    fn drain(&self) {
        let mut buf = [0u8; 64];
        loop {
            // SAFETY: 读端非阻塞，排空历史唤醒字节后立刻返回 EAGAIN。
            let n =
                unsafe { libc::read(self.read.as_raw_fd(), buf.as_mut_ptr().cast(), buf.len()) };
            if n > 0 {
                continue;
            }
            if n < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            break;
        }
    }
}

#[cfg(target_os = "linux")]
enum PollOutcome {
    Readable,
    Woken,
    Error,
}

#[cfg(target_os = "linux")]
fn wait_readable(source: &OwnedFd, wake: &PollWake) -> PollOutcome {
    let mut fds = [
        libc::pollfd {
            fd: source.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        },
        libc::pollfd {
            fd: wake.read.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        },
    ];
    loop {
        fds[0].revents = 0;
        fds[1].revents = 0;
        // SAFETY: 两条描述符由 Arc<OwnedFd> 和 Arc<PollWake> 在本次 poll 期间保活。
        let rc = unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as libc::nfds_t, -1) };
        if rc < 0 {
            if io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            return PollOutcome::Error;
        }
        if fds[1].revents != 0 {
            return PollOutcome::Woken;
        }
        if fds[0].revents & libc::POLLNVAL != 0 {
            return PollOutcome::Error;
        }
        if fds[0].revents & (libc::POLLIN | libc::POLLERR | libc::POLLHUP) != 0 {
            return PollOutcome::Readable;
        }
    }
}

pub(super) struct Monitor {
    updates: watch::Sender<Session>,
    cancel: CancellationToken,
    #[cfg(target_os = "linux")]
    wake: Option<Arc<PollWake>>,
    task: JoinHandle<()>,
}

impl Monitor {
    pub(super) fn activate(&self, boot_id: &str, started_at: i64) {
        let changed = self.updates.send_if_modified(|session| {
            if session.boot_id == boot_id && session.started_at == started_at {
                return false;
            }
            session.boot_id.clear();
            session.boot_id.push_str(boot_id);
            session.started_at = started_at;
            true
        });
        #[cfg(target_os = "linux")]
        if changed && let Some(wake) = &self.wake {
            wake.signal();
        }
        #[cfg(not(target_os = "linux"))]
        let _ = changed;
    }

    pub(super) async fn close(self) -> Result<(), String> {
        self.cancel.cancel();
        #[cfg(target_os = "linux")]
        if let Some(wake) = &self.wake {
            wake.signal();
        }
        self.task.await.map_err(|_| "tun monitor failed".into())
    }
}

pub(super) struct Observer {
    #[cfg(target_os = "linux")]
    source: Option<Arc<OwnedFd>>,
    #[cfg(target_os = "linux")]
    wake: Option<Arc<PollWake>>,
    #[cfg(target_os = "linux")]
    window: Duration,
    #[cfg(target_os = "linux")]
    health: Arc<TunHealthCounters>,
    #[cfg(target_os = "linux")]
    write_faulted: Arc<AtomicBool>,
    #[cfg(target_os = "linux")]
    write_fault: Arc<Notify>,
}

impl Observer {
    #[cfg(target_os = "linux")]
    pub(super) fn new(source: Option<OwnedFd>) -> (Self, TunFdOptions) {
        Self::with_window(source, WINDOW)
    }

    #[cfg(target_os = "linux")]
    pub(super) fn with_window(source: Option<OwnedFd>, window: Duration) -> (Self, TunFdOptions) {
        let wake = source
            .as_ref()
            .and_then(|_| PollWake::new().ok().map(Arc::new));
        let source = wake.as_ref().and_then(|_| source.map(Arc::new));
        let write_faulted = Arc::new(AtomicBool::new(false));
        let write_fault = Arc::new(Notify::new());
        let flagged = write_faulted.clone();
        let signal = write_fault.clone();
        let wake_signal = wake.clone();
        let health = Arc::new(TunHealthCounters::new(window, move || {
            flagged.store(true, Ordering::Release);
            signal.notify_one();
            if let Some(wake) = &wake_signal {
                wake.signal();
            }
        }));
        let driver = TunFdOptions {
            allow_io_uring: false,
            health: Some(health.clone()),
        };
        (
            Self {
                source,
                wake,
                window,
                health,
                write_faulted,
                write_fault,
            },
            driver,
        )
    }

    pub(super) fn start(self, commands: Arc<Commands>) -> Monitor {
        let (updates, mut sessions) = watch::channel(Session::default());
        let cancel = CancellationToken::new();
        let stop = cancel.clone();
        #[cfg(target_os = "linux")]
        let wake = self.wake.clone();
        let task = tokio::spawn(async move {
            let mut active = false;
            let mut session = Session::default();
            loop {
                if stop.is_cancelled() {
                    break;
                }
                if !active {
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
                    }
                    continue;
                }
                match self.watch(&session, &mut sessions, &commands, &stop).await {
                    Some(next) => session = next,
                    None => active = false,
                }
            }
        });
        Monitor {
            updates,
            cancel,
            #[cfg(target_os = "linux")]
            wake,
            task,
        }
    }

    async fn watch(
        &self,
        session: &Session,
        sessions: &mut watch::Receiver<Session>,
        commands: &Commands,
        cancel: &CancellationToken,
    ) -> Option<Session> {
        #[cfg(target_os = "linux")]
        {
            let Some((source, wake)) = self.source.as_ref().zip(self.wake.as_ref()) else {
                return self
                    .watch_write_after_unavailable(session, sessions, commands, cancel)
                    .await;
            };
            let reason = loop {
                if cancel.is_cancelled() {
                    return None;
                }
                if sessions.has_changed().unwrap_or(false) {
                    return Some(sessions.borrow_and_update().clone());
                }
                if self.write_faulted.swap(false, Ordering::AcqRel) {
                    break "write";
                }
                let before = self.health.read_packets();
                // 先清唤醒管道再复查条件，保证取消、切会话或写故障不会在进入 poll 前丢失唤醒。
                wake.drain();
                if cancel.is_cancelled() {
                    return None;
                }
                if sessions.has_changed().unwrap_or(false) {
                    return Some(sessions.borrow_and_update().clone());
                }
                if self.write_faulted.swap(false, Ordering::AcqRel) {
                    break "write";
                }
                let poll_source = Arc::clone(source);
                let poll_wake = Arc::clone(wake);
                // 独立 poll 等待可读，不把 TUN 副本二次挂进 Tokio 全局 epoll，
                // 避免在鸿蒙内核上因同文件描述 ADD/DEL 破坏 Mahoro 侧 AsyncFd 的 EPOLLET 读唤醒。
                let polled =
                    tokio::task::spawn_blocking(move || wait_readable(&poll_source, &poll_wake))
                        .await
                        .unwrap_or(PollOutcome::Error);
                match polled {
                    PollOutcome::Woken => continue,
                    PollOutcome::Error => {
                        return self
                            .watch_write_after_unavailable(session, sessions, commands, cancel)
                            .await;
                    }
                    PollOutcome::Readable => {}
                }
                if self.write_faulted.swap(false, Ordering::AcqRel) {
                    break "write";
                }
                // 空闲时无定时器；观察窗内不调用 poll，避免持续下载时反复唤醒监测线程。
                tokio::select! {
                    biased;
                    _ = cancel.cancelled() => return None,
                    changed = sessions.changed() => {
                        return changed.ok().map(|()| sessions.borrow_and_update().clone());
                    }
                    () = self.write_fault.notified() => {
                        self.write_faulted.store(false, Ordering::Release);
                        break "write";
                    }
                    () = tokio::time::sleep(self.window) => {}
                }
                if self.write_faulted.swap(false, Ordering::AcqRel) {
                    break "write";
                }
                if self.health.read_packets() == before {
                    match pending(source) {
                        Ok(true) if self.health.read_packets() == before => break "read",
                        Ok(_) => {}
                        Err(()) => {
                            return self
                                .watch_write_after_unavailable(session, sessions, commands, cancel)
                                .await;
                        }
                    }
                }
            };
            tokio::select! {
                biased;
                _ = cancel.cancelled() => None,
                changed = sessions.changed() => {
                    changed.ok().map(|()| sessions.borrow_and_update().clone())
                }
                () = session.report(reason, commands, cancel) => None,
            }
        }
        #[cfg(not(target_os = "linux"))]
        tokio::select! {
            biased;
            _ = cancel.cancelled() => None,
            changed = sessions.changed() => {
                changed.ok().map(|()| sessions.borrow_and_update().clone())
            }
            () = session.report("unavailable", commands, cancel) => None,
        }
    }

    #[cfg(target_os = "linux")]
    async fn watch_write_after_unavailable(
        &self,
        session: &Session,
        sessions: &mut watch::Receiver<Session>,
        commands: &Commands,
        cancel: &CancellationToken,
    ) -> Option<Session> {
        tokio::select! {
            biased;
            _ = cancel.cancelled() => return None,
            changed = sessions.changed() => {
                return changed.ok().map(|()| sessions.borrow_and_update().clone());
            }
            () = session.report("unavailable", commands, cancel) => {}
        }
        if !self.write_faulted.swap(false, Ordering::AcqRel) {
            tokio::select! {
                biased;
                _ = cancel.cancelled() => return None,
                changed = sessions.changed() => {
                    return changed.ok().map(|()| sessions.borrow_and_update().clone());
                }
                () = self.write_fault.notified() => {
                    self.write_faulted.store(false, Ordering::Release);
                }
            }
        }
        tokio::select! {
            biased;
            _ = cancel.cancelled() => None,
            changed = sessions.changed() => {
                changed.ok().map(|()| sessions.borrow_and_update().clone())
            }
            () = session.report("write", commands, cancel) => None,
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
