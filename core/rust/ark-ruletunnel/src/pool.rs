use std::collections::VecDeque;
use std::net::IpAddr;
use std::sync::Weak;

use futures::future::FusedFuture;
use http::header::AUTHORIZATION;
use http::uri::Authority;
use http_body_util::Full;
use mahoro_core::inner::InnerNode;
use mahoro_tls::record_tls::ProxyClose;
use tokio::sync::oneshot;
use tokio::time::sleep_until;

use super::*;
use ProbeError as Error;

#[derive(Clone, Copy, Debug, Eq, PartialEq, thiserror::Error)]
pub enum ProbeError {
    #[error(transparent)]
    Transport(#[from] super::Error),
    #[error("proxy_eof")]
    ProxyEof,
    #[error("proxy_closed")]
    ProxyClosed,
    #[error("probe_cooldown")]
    Cooldown,
}

const IDLE_LIMIT: usize = 12;
const IDLE_TIME: Duration = Duration::from_secs(45);
const FAILURE_WINDOW: Duration = Duration::from_secs(10);
const COOLDOWN: Duration = Duration::from_secs(10);
const FAILURE_LIMIT: u8 = 3;
const NODE_LIMIT: usize = 64;

type ProbeSession = Session<Full<Bytes>>;

#[derive(Clone, Copy)]
pub struct ProbeConnection {
    pub reused: bool,
    pub node: Option<InnerNode>,
}

#[derive(Eq, PartialEq)]
struct Key {
    node: InnerNode,
    authority: Authority,
    secure: bool,
    mapped_host: String,
    mapped_ip: Option<IpAddr>,
}

struct Idle {
    key: Key,
    expires: Instant,
    checkout: oneshot::Sender<oneshot::Sender<ProbeSession>>,
}

/// 每个运行和物理网络代次独占。活动请求独占连接，不在锁内等待网络或排队。
pub struct ProbePool {
    idle: Arc<Mutex<VecDeque<Idle>>>,
    failures: Mutex<Vec<Failure>>,
    generation: CancellationToken,
    route: CancellationToken,
}

impl ProbePool {
    pub fn new(generation: CancellationToken, route: CancellationToken) -> Self {
        Self {
            idle: Arc::default(),
            failures: Mutex::default(),
            generation,
            route,
        }
    }

    pub fn retired(&self) -> bool {
        self.generation.is_cancelled() || self.route.is_cancelled()
    }

    async fn checkout(&self, key: &Key) -> Option<ProbeSession> {
        let idle = {
            let mut entries = self.idle.lock().unwrap();
            let i = entries.iter().position(|entry| entry.key == *key)?;
            entries.remove(i)?
        };
        if idle.expires <= Instant::now() || idle.checkout.is_closed() {
            return None;
        }
        let (tx, rx) = oneshot::channel();
        idle.checkout.send(tx).ok()?;
        let mut session = rx.await.ok()?;
        // 仅允许在提交前丢掉过期连接。提交后即使是 GET，失败也不自行重放。
        poll_fn(|cx| {
            if Pin::new(&mut session.driver).poll(cx).is_ready() {
                return Poll::Ready(None);
            }
            let ready = match &mut session.sender {
                Sender::H1(sender) => sender.poll_ready(cx),
                Sender::H2(sender) => sender.poll_ready(cx),
            };
            Poll::Ready(ready!(ready).ok())
        })
        .await?;
        Some(session)
    }
}

pub(super) struct Recycle {
    key: Key,
    sender: Sender<Full<Bytes>>,
    first_byte: Option<FirstByte>,
    idle: Weak<Mutex<VecDeque<Idle>>>,
    generation: CancellationToken,
    route: CancellationToken,
}

impl Recycle {
    pub(super) fn release(self, driver: Driver, discard: bool) {
        if driver.is_terminated() || (discard && matches!(self.sender, Sender::H1(_))) {
            return;
        }
        let Some(idle) = self.idle.upgrade() else {
            return;
        };
        let mut session = Session {
            sender: self.sender,
            driver,
            first_byte: self.first_byte,
        };
        let expires = Instant::now() + IDLE_TIME;
        let (checkout, request) = oneshot::channel();
        {
            let mut entries = idle.lock().unwrap();
            entries.retain(|entry| entry.key != self.key && !entry.checkout.is_closed());
            if entries.len() == IDLE_LIMIT {
                entries.pop_front();
            }
            entries.push_back(Idle {
                key: self.key,
                expires,
                checkout,
            });
        }
        // 空闲时只处理协议关闭/控制帧，不发保活。移除、换代或池销毁都会唤醒并释放连接。
        tokio::spawn(async move {
            tokio::select! {
                biased;
                () = self.generation.cancelled() => (),
                () = self.route.cancelled() => (),
                () = sleep_until(expires) => (),
                () = &mut session.driver => (),
                reply = request => {
                    if let Ok(receiver) = reply {
                        let _ = receiver.send(session);
                    }
                }
            }
        });
    }
}

struct Failure {
    node: InnerNode,
    since: Instant,
    count: u8,
    trial: bool,
}

struct Admission<'a> {
    pool: &'a ProbePool,
    node: InnerNode,
    trial: bool,
}

impl ProbePool {
    fn admit(
        &self,
        node: Option<InnerNode>,
        diagnostic: bool,
    ) -> Result<Option<Admission<'_>>, Error> {
        let Some(node) = node.filter(|n| !n.direct) else {
            return Ok(None);
        };
        let mut failures = self.failures.lock().unwrap();
        let started = Instant::now();
        let mut trial = false;
        if let Some(state) = failures.iter_mut().find(|s| s.node == node)
            && state.count >= FAILURE_LIMIT
        {
            // 首次恢复应让普通检测确认，不用可能原本就不可达的 IPv6 作为试探。
            if state.trial || started < state.since + COOLDOWN {
                return Err(Error::Cooldown);
            }
            if diagnostic {
                return Ok(None);
            }
            state.trial = true;
            trial = true;
        }
        Ok((!diagnostic).then_some(Admission {
            pool: self,
            node,
            trial,
        }))
    }
}

fn state_reset_trial(failures: &mut [Failure], node: InnerNode) {
    if let Some(state) = failures.iter_mut().find(|s| s.node == node) {
        state.trial = false;
    }
}

impl Drop for Admission<'_> {
    fn drop(&mut self) {
        if self.trial {
            state_reset_trial(&mut self.pool.failures.lock().unwrap(), self.node);
        }
    }
}

impl Admission<'_> {
    fn finish(mut self, outcome: Result<(), Error>) {
        let mut failures = self.pool.failures.lock().unwrap();
        let now = Instant::now();
        let current = failures.iter().position(|s| s.node == self.node);
        if let Some(index) = current {
            let state = &mut failures[index];
            if state.count >= FAILURE_LIMIT && !self.trial {
                return;
            }
            self.trial = false;
            state.trial = false;
            match outcome {
                Ok(()) => {
                    failures.swap_remove(index);
                }
                Err(Error::ProxyClosed | Error::ProxyEof) => {
                    if state.count < FAILURE_LIMIT && now >= state.since + FAILURE_WINDOW {
                        state.since = now;
                        state.count = 0;
                    }
                    state.count = (state.count + 1).min(FAILURE_LIMIT);
                    if state.count >= FAILURE_LIMIT {
                        state.since = now;
                    }
                }
                // 已进入目标协议的错误不是连续的代理首响应断流。
                Err(Error::Transport(
                    super::Error::Tls | super::Error::TlsClosed | super::Error::Http,
                )) => {
                    failures.swap_remove(index);
                }
                Err(_) => (),
            }
        } else if matches!(outcome, Err(Error::ProxyClosed | Error::ProxyEof)) {
            failures.retain(|s| s.trial || now < s.since + FAILURE_WINDOW + COOLDOWN);
            if failures.len() == NODE_LIMIT
                && let Some(oldest) = failures.iter().position(|s| !s.trial)
            {
                failures.swap_remove(oldest);
            }
            failures.push(Failure {
                node: self.node,
                since: now,
                count: 1,
                trial: false,
            });
        }
    }
}

// 只接收 Mahoro 在响应头零字节处附带的类型证据。TLS 与 Hyper 可能丢失底层错误链，
// 因此在交给二者前观察；握手失败、证书错误、目标站断流不能按字符串推断来源。
struct Observed<S> {
    stream: S,
    close: Arc<OnceLock<ProxyClose>>,
}

impl<S: AsyncRead + Unpin> AsyncRead for Observed<S> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let result = ready!(Pin::new(&mut self.stream).poll_read(cx, buf));
        if let Err(error) = &result
            && let Some(close) = ProxyClose::from_error(error)
        {
            let _ = self.close.set(close);
        }
        Poll::Ready(result)
    }
}

impl<S: AsyncWrite + Unpin> AsyncWrite for Observed<S> {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.stream).poll_write(cx, buf)
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.stream).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.stream).poll_shutdown(cx)
    }
}

impl RuleTransport<'_> {
    /// 仅用于控制面探测。指定出口的能力验证也必须经规则命中该实例和原始 IP，不能强制改道。
    pub async fn probe(
        &self,
        pool: &ProbePool,
        request: Request<Full<Bytes>>,
        cancel: &CancellationToken,
        timed: bool,
        expected: Option<InnerNode>,
    ) -> Result<Response<RuleBody>, Error> {
        let mut guard = Guard {
            canceled: Box::pin(cancel.clone().cancelled_owned()),
            still_current: self.still_current.clone(),
        };
        let mut work = Box::pin(self.send_probe(pool, request, cancel, timed, expected));
        let head = poll_fn(|cx| {
            guard.check(cx)?;
            let result = ready!(work.as_mut().poll(cx));
            guard.check(cx)?;
            Poll::Ready(result)
        })
        .await?;
        Ok(head.map(|(incoming, driver, recycle)| RuleBody::new(incoming, driver, guard, recycle)))
    }

    async fn send_probe(
        &self,
        pool: &ProbePool,
        request: Request<Full<Bytes>>,
        cancel: &CancellationToken,
        timed: bool,
        expected: Option<InnerNode>,
    ) -> Result<Response<(Incoming, Driver, Option<Box<Recycle>>)>, Error> {
        let (secure, host, port) = destination(request.uri())?;
        if request.method() == Method::CONNECT {
            return Err(super::Error::InvalidUrl.into());
        }
        let route = inner::prepare_inner_tcp(self.tunnel, host, port, cancel)
            .await
            .map_err(|e| super::Error::Dial(e.kind()))?;
        let node = route.node();
        let (mapped_host, mapped_ip) = route.destination();
        let literal = host.parse::<IpAddr>().ok();
        if expected.is_some()
            && (expected != node
                || !mapped_host.is_empty()
                || literal.is_none()
                || mapped_ip != literal)
        {
            return Err(super::Error::Canceled.into());
        }
        let key = node
            .filter(|_| {
                expected.is_none()
                    && matches!(*request.method(), Method::GET | Method::HEAD)
                    && request.body().is_end_stream()
                    && !request.headers().contains_key(AUTHORIZATION)
            })
            .map(|node| Key {
                node,
                authority: request.uri().authority().unwrap().clone(),
                secure,
                mapped_host: mapped_host.to_owned(),
                mapped_ip,
            });
        let idle = match &key {
            Some(key) => pool.checkout(key).await,
            None => None,
        };
        if !(self.still_current)()
            || pool.retired()
            || (idle.is_some() && route.node() != node)
            || cancel.is_cancelled()
        {
            return Err(super::Error::Canceled.into());
        }
        let reused = idle.is_some();
        let admission = if reused {
            None
        } else {
            pool.admit(
                node,
                expected.is_some() || literal.is_some_and(|ip| ip.is_ipv6()),
            )?
        };
        let mut close = None;
        let result = async {
            let mut session = if let Some(session) = idle {
                session
            } else {
                let stream = route
                    .dial(node, cancel)
                    .await
                    .map_err(|e| super::Error::Dial(e.kind()))?;
                let stream = Box::new(Observed {
                    stream,
                    close: close.insert(Arc::new(OnceLock::new())).clone(),
                });
                let options = Options {
                    timed,
                    ..Options::default()
                };
                let (_, host, _) = destination(request.uri())?;
                self.connect(stream, secure, host, options, cancel).await?
            };
            if !(self.still_current)() || cancel.is_cancelled() {
                return Err(super::Error::Canceled.into());
            }
            let mut head = session.exchange(request, timed, key.is_some()).await?;
            head.extensions_mut()
                .insert(ProbeConnection { node, reused });
            let recycle = key.map(|key| {
                Box::new(Recycle {
                    key,
                    sender: session.sender,
                    first_byte: session.first_byte,
                    idle: Arc::downgrade(&pool.idle),
                    generation: pool.generation.clone(),
                    route: pool.route.clone(),
                })
            });
            Ok(head.map(|incoming| (incoming, session.driver, recycle)))
        }
        .await
        .map_err(|e| match close.as_ref().and_then(|c| c.get()) {
            Some(ProxyClose::Eof) => Error::ProxyEof,
            Some(ProxyClose::Notify) => Error::ProxyClosed,
            None => e,
        });
        if let Some(admission) = admission {
            admission.finish(result.as_ref().map(|_| ()).map_err(|e| *e));
        }
        result
    }
}

#[cfg(all(test, not(target_env = "ohos")))]
mod tests {
    use super::*;
    use mahoro_core::{config::parse_and_validate, stats::ConnectionManager};
    use tokio::time::advance;

    #[tokio::test(start_paused = true)]
    async fn failure_window_ignores_stale_results_and_releases_canceled_trials() {
        let config = parse_and_validate(b"proxies: [{name: local, type: http, server: 127.0.0.1, port: 8888}]\nrules: ['MATCH,local']").unwrap();
        let tunnel =
            Tunnel::from_validated_config(&config, None, ConnectionManager::new()).unwrap();
        let token = CancellationToken::new();
        let node = inner::prepare_inner_tcp(&tunnel, "example.test", 443, &token)
            .await
            .unwrap()
            .node();
        let pool = ProbePool::new(token.clone(), token.clone());
        let start = || pool.admit(node, false).unwrap().unwrap();
        start().finish(Err(Error::ProxyClosed));
        start().finish(Err(Error::ProxyEof));
        advance(FAILURE_WINDOW).await;
        start().finish(Err(Error::ProxyEof));
        start().finish(Err(Error::ProxyClosed));
        start().finish(Err(crate::Error::Tls.into()));
        let late = start();
        for _ in 0..3 {
            start().finish(Err(Error::ProxyClosed));
        }
        late.finish(Ok(()));
        assert!(matches!(pool.admit(node, false), Err(Error::Cooldown)));
        advance(COOLDOWN).await;
        let trial = start();
        assert!(matches!(pool.admit(node, false), Err(Error::Cooldown)));
        drop(trial);
        start().finish(Err(Error::ProxyClosed));
        assert!(matches!(pool.admit(node, false), Err(Error::Cooldown)));
        advance(COOLDOWN).await;
        start().finish(Ok(()));
        let first = start();
        let second = start();
        first.finish(Ok(()));
        second.finish(Ok(()));
    }
}
