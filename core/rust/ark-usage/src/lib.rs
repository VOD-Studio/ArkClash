#![forbid(unsafe_code)]

mod apps;
mod history;
mod ledger;
mod wire;

pub use wire::{
    AppUsage, BreakdownQuery, BreakdownResponse, DayBreakdown, Document, FILE_NAME, Hour,
    HourBreakdown, NamedUsage, UsageFrame,
};

use std::{
    fs::File,
    io::{self, BufReader, BufWriter, Read, Write},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use arc_swap::ArcSwapOption;
use ark_ctrl::{ApiError, Commands, Utf8Bytes};
use futures_util::{Stream, stream};
use http::StatusCode;
use mahoro_core::stats::{ConnectionManager, ConnectionObserver};
use tempfile::NamedTempFile;
use tokio::{
    sync::{Mutex as AsyncMutex, Notify, watch},
    task::spawn_blocking,
    time::{Instant, MissedTickBehavior, interval, interval_at},
};
use tokio_util::sync::CancellationToken;

use crate::{history::History, ledger::Ledger};

const FLUSH_INTERVAL: Duration = Duration::from_secs(60);
const STREAM_INTERVAL: Duration = Duration::from_secs(2);
const MAX_DOCUMENT_BYTES: u64 = 64 << 20;

fn current_hour() -> i64 {
    (SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
        / 3600) as i64
}

fn not_ready() -> ApiError {
    ApiError::new(StatusCode::SERVICE_UNAVAILABLE, "usage_not_ready")
}

fn disabled() -> ApiError {
    ApiError::new(StatusCode::SERVICE_UNAVAILABLE, "usage_disabled")
}

fn load(path: &Path, hour: i64) -> (History, bool) {
    // 数据仅供展示；丢失、损坏或版本不兼容都不能挡住启动。
    let doc = File::open(path).ok().and_then(|file| {
        if file.metadata().ok()?.len() > MAX_DOCUMENT_BYTES {
            return None;
        }
        serde_json::from_reader(BufReader::new(file.take(MAX_DOCUMENT_BYTES))).ok()
    });
    History::restore(doc.unwrap_or_default(), hour)
}

fn write(path: &Path, history: History) -> io::Result<()> {
    let document = history.document();
    let mut temp = NamedTempFile::new_in(path.parent().unwrap())?;
    {
        let mut writer = BufWriter::new(temp.as_file_mut());
        serde_json::to_writer(&mut writer, &document)?;
        writer.flush()?;
    }
    temp.persist(path).map_err(|error| error.error)?;
    Ok(())
}

struct Session {
    manager: Arc<ConnectionManager>,
    ledger: Mutex<Ledger>,
    rescan: AtomicBool,
    hour: Arc<dyn Fn() -> i64 + Send + Sync>,
    cancel: CancellationToken,
    flush: Notify,
}

impl Session {
    fn sample(&self, ledger: &mut Ledger) {
        ledger.sample(
            &self.manager,
            (self.hour)(),
            self.rescan.swap(false, Ordering::AcqRel),
        );
    }

    fn read<T>(&self, f: impl FnOnce(&History) -> T) -> Result<T, ApiError> {
        let mut ledger = self.ledger.lock().unwrap();
        if self.cancel.is_cancelled() {
            return Err(not_ready());
        }
        self.sample(&mut ledger);
        Ok(f(&ledger.history))
    }

    fn retire(&self) {
        let mut ledger = self.ledger.lock().unwrap();
        if !self.cancel.is_cancelled() {
            // 在当前 boot 结束前截断读数，不能让异步收尾采到下一轮的流量。
            self.cancel.cancel();
            ledger.disable_lookups();
            self.sample(&mut ledger);
        }
    }

    async fn save(&self, path: &Path) -> io::Result<()> {
        let history = {
            let mut ledger = self.ledger.lock().unwrap();
            if !self.cancel.is_cancelled() {
                self.sample(&mut ledger);
            }
            if !std::mem::take(&mut ledger.dirty) {
                return Ok(());
            }
            ledger.history.clone()
        };
        let path = path.to_owned();
        let result = spawn_blocking(move || write(&path, history))
            .await
            .map_err(io::Error::other)
            .and_then(|result| result);
        if result.is_err() {
            self.ledger.lock().unwrap().dirty = true;
        }
        result
    }

    async fn persist(&self, path: PathBuf, first_tick: Instant) -> io::Result<()> {
        let mut ticks = interval_at(first_tick, FLUSH_INTERVAL);
        ticks.set_missed_tick_behavior(MissedTickBehavior::Skip);
        loop {
            tokio::select! {
                biased;
                _ = self.cancel.cancelled() => break,
                _ = self.flush.notified() => (),
                _ = ticks.tick() => (),
            }
            // 临时写入失败保留脏标记；只在下一次采样、断开或停止时再试。
            let _ = self.save(&path).await;
        }
        self.save(&path).await
    }
}

struct Active {
    session: Arc<Session>,
    done: watch::Receiver<Option<Result<(), io::ErrorKind>>>,
}

impl Active {
    async fn wait(&mut self) -> io::Result<()> {
        let result = *self
            .done
            .wait_for(Option::is_some)
            .await
            .map_err(|_| io::Error::other("usage worker stopped"))?;
        result.unwrap().map_err(io::Error::from)
    }
}

#[derive(Default)]
struct State {
    active: Option<Active>,
    stopped: bool,
    final_result: Option<Result<(), io::ErrorKind>>,
}

/// 一个 boot 共用一个记录器；热切换和普通断开都不更换它，关闭时释放会话与定时任务。
pub struct Recorder {
    path: PathBuf,
    manager: Arc<ConnectionManager>,
    authorized: bool,
    commands: Arc<Commands>,
    hour: Arc<dyn Fn() -> i64 + Send + Sync>,
    slot: Arc<ArcSwapOption<Session>>,
    stopping: AtomicBool,
    state: Arc<AsyncMutex<State>>,
}

impl Recorder {
    /// `authorized` 必须来自 VPN 进程的实际授权检查。启动后由引擎把 observer 接入
    /// 对应管理器的统一分发，避免覆盖诊断观察者。上一个 boot 必须已等待 stop 完成。
    pub async fn start(
        home: impl AsRef<Path>,
        manager: Arc<ConnectionManager>,
        authorized: bool,
        commands: Arc<Commands>,
        enabled: bool,
    ) -> io::Result<Self> {
        Self::start_with_clock(
            home.as_ref().join(FILE_NAME),
            manager,
            authorized,
            commands,
            enabled,
            Arc::new(current_hour),
        )
        .await
    }

    async fn start_with_clock(
        path: PathBuf,
        manager: Arc<ConnectionManager>,
        authorized: bool,
        commands: Arc<Commands>,
        enabled: bool,
        hour: Arc<dyn Fn() -> i64 + Send + Sync>,
    ) -> io::Result<Self> {
        let active = if enabled {
            Some(
                Self::spawn_session(
                    path.clone(),
                    Arc::clone(&manager),
                    authorized,
                    Arc::clone(&commands),
                    Arc::clone(&hour),
                )
                .await?,
            )
        } else {
            None
        };
        let slot = Arc::new(ArcSwapOption::new(
            active.as_ref().map(|item| Arc::clone(&item.session)),
        ));
        Ok(Self {
            path,
            manager,
            authorized,
            commands,
            hour,
            slot,
            stopping: AtomicBool::new(false),
            state: Arc::new(AsyncMutex::new(State {
                active,
                stopped: false,
                final_result: None,
            })),
        })
    }

    async fn spawn_session(
        path: PathBuf,
        manager: Arc<ConnectionManager>,
        authorized: bool,
        commands: Arc<Commands>,
        hour: Arc<dyn Fn() -> i64 + Send + Sync>,
    ) -> io::Result<Active> {
        let now = hour();
        let (path, history, dirty) = spawn_blocking(move || {
            let (history, dirty) = load(&path, now);
            (path, history, dirty)
        })
        .await
        .map_err(io::Error::other)?;
        let (queue, receiver) = if authorized && commands.has_dispatcher() {
            let (tx, rx) = apps::queue();
            (Some(tx), Some(rx))
        } else {
            (None, None)
        };
        let session = Arc::new(Session {
            ledger: Mutex::new(Ledger::new(history, dirty, &manager, queue)),
            manager,
            rescan: AtomicBool::new(true),
            hour,
            cancel: CancellationToken::new(),
            flush: Notify::new(),
        });
        let (finished, done) = watch::channel(None);
        let worker = Arc::clone(&session);
        let first_tick = Instant::now() + FLUSH_INTERVAL;
        tokio::spawn(async move {
            let attribution = async {
                if let Some(rx) = receiver {
                    apps::run(&worker, commands, rx).await;
                }
            };
            let (result, ()) = tokio::join!(worker.persist(path, first_tick), attribution);
            finished.send_replace(Some(result.map_err(|error| error.kind())));
        });
        if dirty {
            session.flush.notify_one();
        }
        Ok(Active { session, done })
    }

    pub fn observer(&self) -> Arc<dyn ConnectionObserver> {
        Arc::new(ledger::Observer(Arc::downgrade(&self.slot)))
    }

    pub fn is_enabled(&self) -> bool {
        !self.stopping.load(Ordering::Acquire) && self.slot.load().is_some()
    }

    /// 在线启停流量统计：关闭时立即截断回调、刷盘退出后台任务；开启时按当前基线恢复历史记录。
    pub async fn set_enabled(&self, enabled: bool) -> io::Result<()> {
        if self.stopping.load(Ordering::Acquire) {
            return Ok(());
        }
        let mut state = self.state.lock().await;
        if state.stopped || enabled == state.active.is_some() {
            return Ok(());
        }
        if !enabled {
            self.slot.store(None);
            if let Some(mut active) = state.active.take() {
                active.session.retire();
                return active.wait().await;
            }
            return Ok(());
        }
        let mut active = Self::spawn_session(
            self.path.clone(),
            Arc::clone(&self.manager),
            self.authorized,
            Arc::clone(&self.commands),
            Arc::clone(&self.hour),
        )
        .await?;
        if self.stopping.load(Ordering::Acquire) || state.stopped {
            active.session.retire();
            let _ = active.wait().await;
            return Ok(());
        }
        self.slot.store(Some(Arc::clone(&active.session)));
        state.active = Some(active);
        Ok(())
    }

    /// 普通断开立即请求一次合并写盘，不在引擎锁内等待 I/O。
    pub fn flush(&self) {
        if let Some(session) = self.slot.load_full() {
            session.flush.notify_one();
        }
    }

    /// 关闭转发、移除观察者后调用。立即冻结采样，释放引擎锁后等待归因退出与最终写盘。
    pub fn stop(&self) -> impl Future<Output = io::Result<()>> + Send + 'static {
        self.stopping.store(true, Ordering::Release);
        if let Some(session) = self.slot.swap(None) {
            session.retire();
        }
        let state = Arc::clone(&self.state);
        async move {
            let mut guard = state.lock().await;
            guard.stopped = true;
            if let Some(mut active) = guard.active.take() {
                active.session.retire();
                let result = active.wait().await;
                guard.final_result = Some(result.as_ref().map(|&()| ()).map_err(io::Error::kind));
                return result;
            }
            match guard.final_result {
                Some(Ok(())) | None => Ok(()),
                Some(Err(kind)) => Err(io::Error::from(kind)),
            }
        }
    }

    fn active_session(&self) -> Result<Arc<Session>, ApiError> {
        if self.stopping.load(Ordering::Acquire) {
            return Err(not_ready());
        }
        self.slot.load_full().ok_or_else(disabled)
    }

    pub fn snapshot(&self) -> Result<UsageFrame, ApiError> {
        self.active_session()?.read(History::frame)
    }

    pub fn breakdown(&self, query: BreakdownQuery) -> Result<BreakdownResponse, ApiError> {
        let query = query.validated()?;
        let history = self.active_session()?.read(History::clone)?;
        Ok(history.query(query))
    }

    /// 交给 `ark_ctrl::SocketSessions::serve`。慢读端只取最新值；无订阅时没有两秒采样任务。
    pub fn frames(&self) -> Result<impl Stream<Item = Utf8Bytes> + Send + 'static, ApiError> {
        let session = self.active_session()?;
        if session.cancel.is_cancelled() {
            return Err(not_ready());
        }
        let mut ticks = interval(STREAM_INTERVAL);
        ticks.set_missed_tick_behavior(MissedTickBehavior::Skip);
        let state = (session, ticks, None);
        Ok(stream::unfold(
            state,
            |(session, mut ticks, mut last)| async move {
                loop {
                    tokio::select! {
                        biased;
                        _ = session.cancel.cancelled() => return None,
                        _ = ticks.tick() => (),
                    }
                    let frame = session
                        .read(|history| {
                            let stamp = history.stamp();
                            if last == Some(stamp) {
                                return None;
                            }
                            last = Some(stamp);
                            Some(history.frame())
                        })
                        .ok()?;
                    if let Some(frame) = frame {
                        let text = serde_json::to_string(&frame).ok()?;
                        return Some((Utf8Bytes::from(text), (session, ticks, last)));
                    }
                }
            },
        ))
    }

    #[cfg(test)]
    fn session(&self) -> Arc<Session> {
        self.slot.load_full().expect("usage session active")
    }
}

impl Drop for Recorder {
    fn drop(&mut self) {
        self.stopping.store(true, Ordering::Release);
        if let Some(session) = self.slot.swap(None) {
            session.retire();
        }
    }
}

#[cfg(test)]
mod tests;
