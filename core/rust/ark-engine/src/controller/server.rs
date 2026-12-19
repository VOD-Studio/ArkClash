use std::{
    io::{self, IoSlice},
    net::SocketAddr,
    pin::Pin,
    task::{Context, Poll},
    time::Duration,
};

use axum::Router;
use hyper::server::conn::http1;
use hyper_util::{
    rt::{TokioIo, TokioTimer},
    service::TowerToHyperService,
};
use tokio::{
    io::{AsyncRead, AsyncWrite, ReadBuf},
    net::{TcpListener, TcpStream},
    task::JoinHandle,
};
use tokio_util::{
    sync::{CancellationToken, DropGuard, WaitForCancellationFutureOwned},
    task::task_tracker::{TaskTracker, TaskTrackerToken},
};

pub struct HttpServer {
    address: SocketAddr,
    shutdown: DropGuard,
    task: JoinHandle<io::Result<()>>,
}

impl HttpServer {
    pub async fn bind(address: &str, router: Router) -> io::Result<Self> {
        let listener = if let Some(port) = address.strip_prefix(':') {
            // 配置里的 :端口 与 Go 的 tcp 通配监听一致，优先使用双栈。
            let port = port.parse().map_err(|_| io::ErrorKind::InvalidInput)?;
            TcpListener::bind(
                &[
                    SocketAddr::from(([0; 8], port)),
                    SocketAddr::from(([0; 4], port)),
                ][..],
            )
            .await?
        } else {
            TcpListener::bind(address).await?
        };
        let address = listener.local_addr()?;
        let stop = CancellationToken::new();
        let task = tokio::spawn(serve(listener, router, stop.clone()));
        Ok(Self {
            address,
            shutdown: stop.drop_guard(),
            task,
        })
    }

    pub fn local_addr(&self) -> SocketAddr {
        self.address
    }

    /// 返回时监听端口、半开请求、流式响应和已升级的连接均已释放。
    pub async fn close(self) -> io::Result<()> {
        drop(self.shutdown);
        self.task.await.map_err(io::Error::other)?
    }
}

async fn serve(listener: TcpListener, router: Router, stop: CancellationToken) -> io::Result<()> {
    let mut http = http1::Builder::new();
    http.timer(TokioTimer::new())
        .header_read_timeout(Duration::from_secs(5))
        .max_header_size(16 << 10);
    let tasks = TaskTracker::new();
    let result = loop {
        let accepted = tokio::select! {
            biased;
            _ = stop.cancelled() => break Ok(()),
            accepted = listener.accept() => accepted,
        };
        let stream = match accepted {
            Ok((stream, _)) => stream,
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::ConnectionAborted
                        | io::ErrorKind::ConnectionReset
                        | io::ErrorKind::Interrupted
                ) =>
            {
                continue;
            }
            Err(e) if matches!(e.raw_os_error(), Some(libc::EMFILE | libc::ENFILE)) => {
                // 暂时耗尽描述符时不能忙轮询，也不能让控制器永久失联。
                if stop
                    .run_until_cancelled(tokio::time::sleep(Duration::from_secs(1)))
                    .await
                    .is_none()
                {
                    break Ok(());
                }
                continue;
            }
            Err(e) => break Err(e),
        };
        let io = OwnedSocket {
            stream,
            shutdown: Some(Box::pin(stop.clone().cancelled_owned())),
            _lifetime: tasks.token(),
        };
        let connection = http
            .serve_connection(TokioIo::new(io), TowerToHyperService::new(router.clone()))
            .with_upgrades();
        let stop = stop.clone();
        tasks.spawn(async move {
            // 没有数据的响应流、等锁的请求都可能完全不再轮询底层 socket。
            tokio::select! {
                biased;
                _ = stop.cancelled() => (),
                _ = connection => (),
            }
        });
    };
    drop(listener);
    stop.cancel();
    tasks.close();
    tasks.wait().await;
    result
}

// 101 后 hyper 将 IO 移交给独立的 WebSocket 任务。令取消和寿命凭据随 IO 转移，
// 无论是 Mahoro 的 on_upgrade 还是 ArkClash 的 SocketSessions 都不能脱离监听器。
struct OwnedSocket {
    stream: TcpStream,
    shutdown: Option<Pin<Box<WaitForCancellationFutureOwned>>>,
    _lifetime: TaskTrackerToken,
}

impl OwnedSocket {
    fn active(&mut self, cx: &mut Context<'_>) -> io::Result<Pin<&mut TcpStream>> {
        if self
            .shutdown
            .as_mut()
            .is_some_and(|stop| stop.as_mut().poll(cx).is_pending())
        {
            return Ok(Pin::new(&mut self.stream));
        }
        self.shutdown = None;
        Err(io::ErrorKind::ConnectionAborted.into())
    }
}

impl AsyncRead for OwnedSocket {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        self.active(cx)?.poll_read(cx, buf)
    }
}

impl AsyncWrite for OwnedSocket {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        self.active(cx)?.poll_write(cx, buf)
    }

    fn poll_write_vectored(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        self.active(cx)?.poll_write_vectored(cx, bufs)
    }

    fn is_write_vectored(&self) -> bool {
        self.stream.is_write_vectored()
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        self.active(cx)?.poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.stream).poll_shutdown(cx)
    }
}
