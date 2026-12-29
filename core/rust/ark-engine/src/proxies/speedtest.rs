use std::future::{Future, poll_fn};
use std::net::IpAddr;
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::Duration;

use ark_ctrl::{ApiError, Utf8Bytes};
use ark_ruletunnel::{Error as TransportError, RuleBody, RuleTransport};
use axum::body::Body;
use futures_util::Stream;
use http::header::{ACCEPT_ENCODING, HeaderValue, LOCATION};
use http::{Method, Request as HttpRequest, Response as HttpResponse, StatusCode};
use hyper::body::Body as HyperBody;
use mahoro_common::metadata::{InboundType, Metadata, Network};
use mahoro_core::{config::RawConfig, tunnel::Tunnel};
use mahoro_outbound::adapter::ProxyAdapter;
use serde::{Deserialize, Serialize};
use tokio::sync::{OwnedSemaphorePermit, mpsc};
use tokio::time::{Instant, MissedTickBehavior, interval_at, sleep_until, timeout_at};
use tokio_util::sync::CancellationToken;
use url::{Position, Url};

use super::{Proxies, View, bad_request, conflict};

pub const DEFAULT_SPEEDTEST_URL: &str = "https://speed.cloudflare.com/__down?bytes=25000000";
pub const DEFAULT_SPEEDTEST_DURATION_MS: u64 = 8_000;
pub const DEFAULT_SPEEDTEST_MAX_BYTES: u64 = 25 * 1024 * 1024;

const MIN_DURATION_MS: u64 = 1_000;
const MAX_DURATION_MS: u64 = 15_000;
const MIN_MAX_BYTES: u64 = 1024 * 1024;
const MAX_MAX_BYTES: u64 = 100 * 1024 * 1024;
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
const PROGRESS_INTERVAL: Duration = Duration::from_millis(250);
const MAX_REDIRECTS: usize = 5;

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct SpeedTestQuery {
    pub profile: String,
    pub id: String,
    pub group: String,
    pub url: String,
    pub duration_ms: String,
    pub max_bytes: String,
    pub expected_boot_id: String,
    pub expected_revision: String,
}

pub struct SpeedTestRequest {
    pub profile: String,
    pub id: String,
    pub group: String,
    pub url: Url,
    pub duration: Duration,
    pub max_bytes: u64,
    pub expected_boot_id: String,
    pub expected_revision: String,
}

fn valid_target(raw: &str, base: Option<&Url>) -> Option<Url> {
    if raw.len() > 2048
        || raw.trim() != raw
        || raw.bytes().any(|b| b == b'\\' || b.is_ascii_control())
    {
        return None;
    }
    let authority = if let Some((scheme, rest)) = raw.split_once("://")
        && !scheme.contains(['/', '?', '#'])
    {
        Some(rest)
    } else if base.is_some() {
        raw.strip_prefix("//")
    } else {
        return None;
    };
    if let Some(authority) = authority {
        let host = authority.split(['/', '?', '#']).next()?;
        if host.is_empty() || host.contains('@') {
            return None;
        }
    }
    let url = Url::options().base_url(base).parse(raw).ok()?;
    (matches!(url.scheme(), "http" | "https")
        && url.has_host()
        && url.username().is_empty()
        && url.password().is_none()
        && url.port() != Some(0)
        && url.as_str().len() <= 2048)
        .then_some(url)
}

impl SpeedTestQuery {
    pub fn parse(self) -> Result<SpeedTestRequest, ApiError> {
        if self.profile.is_empty()
            || self.id.is_empty()
            || self.expected_boot_id.is_empty()
            || self.expected_revision.is_empty()
        {
            return Err(bad_request("invalid_speedtest_request"));
        }
        let raw_url = if self.url.is_empty() {
            DEFAULT_SPEEDTEST_URL
        } else {
            self.url.as_str()
        };
        let url =
            valid_target(raw_url, None).ok_or_else(|| bad_request("invalid_speedtest_url"))?;
        let duration_ms = if self.duration_ms.is_empty() {
            DEFAULT_SPEEDTEST_DURATION_MS
        } else {
            self.duration_ms
                .parse::<u64>()
                .ok()
                .filter(|ms| (MIN_DURATION_MS..=MAX_DURATION_MS).contains(ms))
                .ok_or_else(|| bad_request("invalid_speedtest_duration"))?
        };
        let max_bytes = if self.max_bytes.is_empty() {
            DEFAULT_SPEEDTEST_MAX_BYTES
        } else {
            self.max_bytes
                .parse::<u64>()
                .ok()
                .filter(|bytes| (MIN_MAX_BYTES..=MAX_MAX_BYTES).contains(bytes))
                .ok_or_else(|| bad_request("invalid_speedtest_max_bytes"))?
        };
        Ok(SpeedTestRequest {
            profile: self.profile,
            id: self.id,
            group: self.group,
            url,
            duration: Duration::from_millis(duration_ms),
            max_bytes,
            expected_boot_id: self.expected_boot_id,
            expected_revision: self.expected_revision,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeedTestFrame {
    pub bytes: u64,
    pub elapsed_ms: u64,
    pub instant_bps: u64,
    pub avg_bps: u64,
    pub done: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// 下载测速流：网络下载由流自身驱动，WebSocket 关闭或换代取消时先释放连接再归还单并发名额。
pub struct SpeedTestStream {
    driver: Option<Pin<Box<dyn Future<Output = ()> + Send>>>,
    rx: mpsc::Receiver<Utf8Bytes>,
    permit: Option<OwnedSemaphorePermit>,
}

impl Stream for SpeedTestStream {
    type Item = Utf8Bytes;

    fn poll_next(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Option<Self::Item>> {
        let this = self.get_mut();
        if let Poll::Ready(Some(frame)) = this.rx.poll_recv(cx) {
            return Poll::Ready(Some(frame));
        }
        if let Some(driver) = this.driver.as_mut()
            && driver.as_mut().poll(cx).is_ready()
        {
            this.driver = None;
            // 下载连接已释放且终帧已入队，立即归还单并发名额，避免串行队列下一节点撞上 429。
            this.permit = None;
        }
        match this.rx.poll_recv(cx) {
            Poll::Ready(item) => Poll::Ready(item),
            Poll::Pending if this.driver.is_none() => Poll::Ready(None),
            Poll::Pending => Poll::Pending,
        }
    }
}

impl Proxies {
    /// 启动指定节点实例的单并发流式下载测速；不经连接统计，不占用延迟测速名额。
    pub fn speedtest(
        &self,
        view: &View,
        request: SpeedTestRequest,
        shutdown: CancellationToken,
    ) -> Result<SpeedTestStream, ApiError> {
        let status = &view.status;
        if !status.running
            || status.profile.is_empty()
            || request.profile != status.profile
            || request.expected_boot_id != status.boot_id
            || request.expected_revision != status.config_revision.to_string()
            || view.cancel.is_cancelled()
        {
            return Err(conflict("speedtest_profile_changed"));
        }
        let adapter = self
            .member(view, &request.id, &request.group)
            .ok_or_else(|| conflict("speedtest_node_unavailable"))?;
        let permit = Arc::clone(&self.speedtest_slot)
            .try_acquire_owned()
            .map_err(|_| ApiError::new(StatusCode::TOO_MANY_REQUESTS, "speedtest_busy"))?;
        let (tx, rx) = mpsc::channel(4);
        let tunnel = view.tunnel.clone();
        let raw = view.raw.clone();
        let generation = view.cancel.clone();
        let driver = Box::pin(run_speedtest(
            tunnel, raw, generation, adapter, request, shutdown, tx,
        ));
        Ok(SpeedTestStream {
            driver: Some(driver),
            rx,
            permit: Some(permit),
        })
    }
}

fn calc_bps(bytes: u64, elapsed_ms: u64) -> u64 {
    if bytes == 0 || elapsed_ms == 0 {
        return 0;
    }
    ((u128::from(bytes) * 1000) / u128::from(elapsed_ms)).min(u128::from(u64::MAX)) as u64
}

async fn send_frame(tx: &mpsc::Sender<Utf8Bytes>, frame: SpeedTestFrame) -> bool {
    let Ok(text) = serde_json::to_string(&frame) else {
        return false;
    };
    tx.send(Utf8Bytes::from(text)).await.is_ok()
}

fn map_transport_error(error: TransportError, generation: &CancellationToken) -> &'static str {
    match error {
        TransportError::Canceled => {
            if generation.is_cancelled() {
                "speedtest_profile_changed"
            } else {
                "speedtest_canceled"
            }
        }
        TransportError::HandshakeTimeout => "speedtest_timeout",
        TransportError::Tls => "speedtest_tls_failed",
        _ => "speedtest_failed",
    }
}

async fn open_stream(
    tunnel: &Tunnel,
    raw: &RawConfig,
    generation: &CancellationToken,
    adapter: &dyn ProxyAdapter,
    initial: Url,
    shutdown: &CancellationToken,
) -> Result<HttpResponse<RuleBody>, &'static str> {
    let check = generation.clone();
    let transport = RuleTransport::new(tunnel, raw, move || !check.is_cancelled());
    let deadline = Instant::now() + HANDSHAKE_TIMEOUT;
    let mut url = initial;
    let mut redirects = 0;
    let context = tunnel.dial_context();
    loop {
        let host = url
            .host_str()
            .ok_or("speedtest_failed")?
            .trim_matches(['[', ']']);
        let port = url
            .port_or_known_default()
            .filter(|port| *port != 0)
            .ok_or("speedtest_failed")?;
        let dst_ip = host.parse::<IpAddr>().ok().map(|ip| ip.to_canonical());
        let target = Metadata {
            network: Network::Tcp,
            inbound_type: InboundType::Inner,
            dst_ip,
            host: dst_ip.map_or_else(|| host.trim_end_matches('.').to_owned(), |_| String::new()),
            dst_port: port,
            skip_mitm: true,
            ..Default::default()
        };
        let stream = tokio::select! {
            biased;
            () = shutdown.cancelled() => return Err("speedtest_canceled"),
            () = generation.cancelled() => return Err("speedtest_profile_changed"),
            result = timeout_at(deadline, adapter.dial_tcp(&target, &context)) => {
                result
                    .map_err(|_| "speedtest_timeout")?
                    .map_err(|_| "speedtest_failed")?
            }
        };
        let request = HttpRequest::builder()
            .method(Method::GET)
            .uri(&url[..Position::AfterQuery])
            .header(ACCEPT_ENCODING, HeaderValue::from_static("identity"))
            .body(Body::empty())
            .map_err(|_| "speedtest_failed")?;
        let response = transport
            .request_stream(request, shutdown, stream, deadline)
            .await
            .map_err(|error| map_transport_error(error, generation))?;
        let status = response.status();
        if matches!(
            status,
            StatusCode::MOVED_PERMANENTLY
                | StatusCode::FOUND
                | StatusCode::SEE_OTHER
                | StatusCode::TEMPORARY_REDIRECT
                | StatusCode::PERMANENT_REDIRECT
        ) {
            if redirects >= MAX_REDIRECTS {
                return Err("speedtest_failed");
            }
            let location = response
                .headers()
                .get(LOCATION)
                .map(|value| String::from_utf8_lossy(value.as_bytes()))
                .unwrap_or_default();
            if location.is_empty() {
                return Err("speedtest_failed");
            }
            url = valid_target(&location, Some(&url)).ok_or("speedtest_failed")?;
            redirects += 1;
            continue;
        }
        if !status.is_success() {
            return Err("speedtest_http_status");
        }
        return Ok(response);
    }
}

async fn run_speedtest(
    tunnel: Arc<Tunnel>,
    raw: Arc<RawConfig>,
    generation: CancellationToken,
    adapter: Arc<dyn ProxyAdapter>,
    request: SpeedTestRequest,
    shutdown: CancellationToken,
    tx: mpsc::Sender<Utf8Bytes>,
) {
    let response = open_stream(
        &tunnel,
        &raw,
        &generation,
        adapter.as_ref(),
        request.url,
        &shutdown,
    )
    .await;
    let response = match response {
        Ok(response) => response,
        Err(code) => {
            if code != "speedtest_canceled" {
                let _ = send_frame(
                    &tx,
                    SpeedTestFrame {
                        bytes: 0,
                        elapsed_ms: 0,
                        instant_bps: 0,
                        avg_bps: 0,
                        done: true,
                        error: Some(code.into()),
                    },
                )
                .await;
            }
            return;
        }
    };

    let mut body = response.into_body();
    let started = Instant::now();
    let transfer_deadline = started + request.duration;
    let deadline_sleep = sleep_until(transfer_deadline);
    tokio::pin!(deadline_sleep);
    let mut tick = interval_at(started + PROGRESS_INTERVAL, PROGRESS_INTERVAL);
    tick.set_missed_tick_behavior(MissedTickBehavior::Skip);

    let mut total_bytes: u64 = 0;
    let mut last_bytes: u64 = 0;
    let mut last_tick = started;
    let mut hit_deadline = false;
    let mut stream_error: Option<&'static str> = None;

    loop {
        tokio::select! {
            biased;
            () = shutdown.cancelled() => return,
            () = generation.cancelled() => {
                stream_error = Some("speedtest_profile_changed");
                break;
            }
            () = &mut deadline_sleep => {
                hit_deadline = true;
                break;
            }
            _ = tick.tick() => {
                let now = Instant::now();
                let elapsed_ms = now.saturating_duration_since(started).as_millis() as u64;
                let window_ms = now.saturating_duration_since(last_tick).as_millis() as u64;
                let window_bytes = total_bytes.saturating_sub(last_bytes);
                let frame = SpeedTestFrame {
                    bytes: total_bytes,
                    elapsed_ms,
                    instant_bps: calc_bps(window_bytes, window_ms),
                    avg_bps: calc_bps(total_bytes, elapsed_ms),
                    done: false,
                    error: None,
                };
                if !send_frame(&tx, frame).await {
                    return;
                }
                last_bytes = total_bytes;
                last_tick = now;
            }
            frame = poll_fn(|cx| Pin::new(&mut body).poll_frame(cx)) => match frame {
                Some(Ok(frame)) => {
                    if let Some(data) = frame.data_ref() {
                        total_bytes += (data.len() as u64).min(request.max_bytes - total_bytes);
                    }
                    if total_bytes == request.max_bytes {
                        break;
                    }
                }
                Some(Err(error)) => {
                    stream_error = Some(map_transport_error(error, &generation));
                    break;
                }
                None => break,
            }
        }
    }
    // 先释放响应流与底层连接再发终帧，确保串行队列收到终帧后立刻测下一节点时连接已释放。
    drop(body);

    let now = Instant::now();
    let elapsed_ms = (now.saturating_duration_since(started).as_millis() as u64).max(1);
    let window_ms = now.saturating_duration_since(last_tick).as_millis() as u64;
    let avg_bps = calc_bps(total_bytes, elapsed_ms);
    let instant_bps = if window_ms > 0 {
        calc_bps(total_bytes.saturating_sub(last_bytes), window_ms)
    } else {
        avg_bps
    };
    let error = stream_error.or(if total_bytes == 0 {
        Some(if hit_deadline {
            "speedtest_timeout"
        } else {
            "speedtest_empty"
        })
    } else {
        None
    });
    let _ = send_frame(
        &tx,
        SpeedTestFrame {
            bytes: total_bytes,
            elapsed_ms,
            instant_bps,
            avg_bps,
            done: true,
            error: error.map(str::to_owned),
        },
    )
    .await;
}

#[cfg(all(test, not(target_env = "ohos")))]
mod tests {
    use super::*;
    use crate::view::Status;
    use ark_config::{general::GeneralBaseline, options::StartOptions};
    use futures_util::StreamExt;
    use mahoro_core::{config::parse_and_validate, stats::ConnectionManager};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};
    use tokio::time::timeout;

    const LIMIT: Duration = Duration::from_secs(5);

    fn make_view(yaml: &str) -> (Proxies, View, String) {
        let config =
            parse_and_validate(format!("find-process-mode: 'off'\n{yaml}").as_bytes()).unwrap();
        let tunnel =
            Tunnel::from_validated_config(&config, None, ConnectionManager::new()).unwrap();
        let options = StartOptions::default();
        let baseline = GeneralBaseline::capture(&Default::default(), &options.dns, true).unwrap();
        let view = View {
            status: Status {
                running: true,
                boot_id: "boot-1".into(),
                profile: "p1".into(),
                config_revision: 7,
                revision: 7,
                ..Default::default()
            },
            options: Arc::new(options),
            baseline: Arc::new(baseline),
            raw: Arc::new(config.raw),
            tunnel,
            cancel: CancellationToken::new(),
            forward_cancel: CancellationToken::new(),
            revision_cancel: CancellationToken::new(),
        };
        let proxies = Proxies::default();
        let snapshot = proxies.snapshot(&view).unwrap();
        let direct_id = snapshot.proxies["DIRECT"].id.clone();
        (proxies, view, direct_id)
    }

    async fn read_head(stream: &mut TcpStream) -> String {
        let mut head = Vec::new();
        while !head.ends_with(b"\r\n\r\n") {
            assert!(head.len() < 16 << 10);
            head.push(stream.read_u8().await.unwrap());
        }
        String::from_utf8(head).unwrap()
    }

    fn make_req(id: &str, url: String, duration_ms: &str, max_bytes: &str) -> SpeedTestRequest {
        SpeedTestQuery {
            profile: "p1".into(),
            id: id.into(),
            group: String::new(),
            url,
            duration_ms: duration_ms.into(),
            max_bytes: max_bytes.into(),
            expected_boot_id: "boot-1".into(),
            expected_revision: "7".into(),
        }
        .parse()
        .unwrap()
    }

    #[test]
    fn speedtest_query_applies_defaults_and_rejects_invalid_inputs() {
        let base = SpeedTestQuery {
            profile: "p1".into(),
            id: "node.1".into(),
            group: "Main".into(),
            url: String::new(),
            duration_ms: String::new(),
            max_bytes: String::new(),
            expected_boot_id: "boot-1".into(),
            expected_revision: "1".into(),
        };
        let parsed = base.parse().unwrap();
        assert_eq!(parsed.url.as_str(), DEFAULT_SPEEDTEST_URL);
        assert_eq!(
            parsed.duration,
            Duration::from_millis(DEFAULT_SPEEDTEST_DURATION_MS)
        );
        assert_eq!(parsed.max_bytes, DEFAULT_SPEEDTEST_MAX_BYTES);

        let err = SpeedTestQuery {
            profile: "p1".into(),
            id: "node.1".into(),
            url: "ftp://example.com/down".into(),
            expected_boot_id: "boot-1".into(),
            expected_revision: "1".into(),
            ..Default::default()
        }
        .parse()
        .err()
        .unwrap();
        assert_eq!(err.message, "invalid_speedtest_url");

        let err = SpeedTestQuery {
            profile: "p1".into(),
            id: "node.1".into(),
            duration_ms: "500".into(),
            expected_boot_id: "boot-1".into(),
            expected_revision: "1".into(),
            ..Default::default()
        }
        .parse()
        .err()
        .unwrap();
        assert_eq!(err.message, "invalid_speedtest_duration");

        let err = SpeedTestQuery {
            profile: "p1".into(),
            id: "node.1".into(),
            max_bytes: "999999999".into(),
            expected_boot_id: "boot-1".into(),
            expected_revision: "1".into(),
            ..Default::default()
        }
        .parse()
        .err()
        .unwrap();
        assert_eq!(err.message, "invalid_speedtest_max_bytes");
    }

    #[tokio::test]
    async fn speedtest_streams_bytes_enforces_max_bytes_and_skips_connection_stats() {
        let server = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = server.local_addr().unwrap();
        let (proxies, view, direct_id) = make_view("rules: ['MATCH,DIRECT']");

        let server_task = tokio::spawn(async move {
            let (mut stream, _) = server.accept().await.unwrap();
            let head = read_head(&mut stream).await;
            assert!(head.starts_with("GET /down HTTP/1.1\r\n"));
            assert!(
                head.to_ascii_lowercase()
                    .contains("accept-encoding: identity")
            );
            let total = 3 * 1024 * 1024usize;
            let header =
                format!("HTTP/1.1 200 OK\r\nContent-Length: {total}\r\nConnection: close\r\n\r\n");
            stream.write_all(header.as_bytes()).await.unwrap();
            let chunk = vec![b'a'; 64 * 1024];
            for _ in 0..(total / chunk.len()) {
                if stream.write_all(&chunk).await.is_err() {
                    break;
                }
            }
        });

        // 故意让上限落在响应块中间，末帧的字节数和平均速率都不能计入超出部分。
        let limit = 1024 * 1024 + 123;
        let req = make_req(
            &direct_id,
            format!("http://{addr}/down"),
            "5000",
            &limit.to_string(),
        );
        let mut stream = proxies
            .speedtest(&view, req, CancellationToken::new())
            .unwrap();

        let mut frames = Vec::new();
        timeout(LIMIT, async {
            while let Some(raw) = stream.next().await {
                frames.push(serde_json::from_str::<SpeedTestFrame>(raw.as_str()).unwrap());
            }
        })
        .await
        .unwrap();

        let last = frames.last().expect("final frame");
        assert!(last.done);
        assert!(last.error.is_none(), "unexpected error: {:?}", last.error);
        assert!(frames.iter().all(|frame| frame.bytes <= limit));
        assert_eq!(last.bytes, limit);
        assert_eq!(last.avg_bps, calc_bps(limit, last.elapsed_ms));
        assert_eq!(view.tunnel.stats().snapshot().connections.len(), 0);

        timeout(LIMIT, server_task).await.unwrap().unwrap();
    }

    #[tokio::test]
    async fn speedtest_is_single_concurrency_and_drop_releases_slot_immediately() {
        let server = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = server.local_addr().unwrap();
        let (proxies, view, direct_id) = make_view("rules: ['MATCH,DIRECT']");

        let server_task = tokio::spawn(async move {
            let (mut first, _) = server.accept().await.unwrap();
            let _ = read_head(&mut first).await;
            let _ = first
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 10485760\r\n\r\n")
                .await;
            let mut buf = [0u8; 64];
            let _ = first.read(&mut buf).await;

            let (mut second, _) = server.accept().await.unwrap();
            let _ = read_head(&mut second).await;
            let body = vec![b'b'; 16 * 1024];
            let head = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            second.write_all(head.as_bytes()).await.unwrap();
            second.write_all(&body).await.unwrap();
        });

        let shutdown = CancellationToken::new();
        let mut first_stream = proxies
            .speedtest(
                &view,
                make_req(&direct_id, format!("http://{addr}/slow"), "5000", "2097152"),
                shutdown.clone(),
            )
            .unwrap();

        let busy = proxies
            .speedtest(
                &view,
                make_req(&direct_id, format!("http://{addr}/busy"), "5000", "2097152"),
                shutdown.clone(),
            )
            .err()
            .unwrap();
        assert_eq!(busy.status, StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(busy.message, "speedtest_busy");

        let _ = timeout(Duration::from_millis(350), first_stream.next()).await;
        drop(first_stream);

        let mut second_stream = proxies
            .speedtest(
                &view,
                make_req(&direct_id, format!("http://{addr}/fast"), "5000", "2097152"),
                shutdown,
            )
            .unwrap();
        let mut last = None;
        timeout(LIMIT, async {
            while let Some(raw) = second_stream.next().await {
                last = Some(serde_json::from_str::<SpeedTestFrame>(raw.as_str()).unwrap());
            }
        })
        .await
        .unwrap();
        let last = last.unwrap();
        assert!(last.done);
        assert!(last.error.is_none());
        assert_eq!(last.bytes, 16 * 1024);

        timeout(LIMIT, server_task).await.unwrap().unwrap();
    }

    #[tokio::test]
    async fn speedtest_follows_redirect_and_reports_http_error_status() {
        let server = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = server.local_addr().unwrap();
        let (proxies, view, direct_id) = make_view("rules: ['MATCH,DIRECT']");

        let server_task = tokio::spawn(async move {
            let (mut first, _) = server.accept().await.unwrap();
            let _ = read_head(&mut first).await;
            first
                .write_all(
                    b"HTTP/1.1 302 Found\r\nLocation: /final\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                )
                .await
                .unwrap();

            let (mut second, _) = server.accept().await.unwrap();
            let head = read_head(&mut second).await;
            assert!(head.starts_with("GET /final HTTP/1.1\r\n"));
            second
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 4096\r\nConnection: close\r\n\r\n")
                .await
                .unwrap();
            second.write_all(&vec![b'z'; 4096]).await.unwrap();

            let (mut third, _) = server.accept().await.unwrap();
            let _ = read_head(&mut third).await;
            third
                .write_all(
                    b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                )
                .await
                .unwrap();
        });

        let shutdown = CancellationToken::new();
        let mut stream = proxies
            .speedtest(
                &view,
                make_req(
                    &direct_id,
                    format!("http://{addr}/start"),
                    "5000",
                    "2097152",
                ),
                shutdown.clone(),
            )
            .unwrap();
        let mut last = None;
        timeout(LIMIT, async {
            while let Some(raw) = stream.next().await {
                last = Some(serde_json::from_str::<SpeedTestFrame>(raw.as_str()).unwrap());
            }
        })
        .await
        .unwrap();
        let last = last.unwrap();
        assert!(last.done);
        assert!(last.error.is_none());
        assert_eq!(last.bytes, 4096);

        let mut err_stream = proxies
            .speedtest(
                &view,
                make_req(
                    &direct_id,
                    format!("http://{addr}/missing"),
                    "5000",
                    "2097152",
                ),
                shutdown,
            )
            .unwrap();
        let mut err_last = None;
        timeout(LIMIT, async {
            while let Some(raw) = err_stream.next().await {
                err_last = Some(serde_json::from_str::<SpeedTestFrame>(raw.as_str()).unwrap());
            }
        })
        .await
        .unwrap();
        let err_last = err_last.unwrap();
        assert!(err_last.done);
        assert_eq!(err_last.error.as_deref(), Some("speedtest_http_status"));

        timeout(LIMIT, server_task).await.unwrap().unwrap();
    }
}
