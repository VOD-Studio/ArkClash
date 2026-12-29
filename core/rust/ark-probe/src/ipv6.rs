use std::collections::VecDeque;
use std::hash::{BuildHasher, RandomState};
use std::sync::Mutex;
use std::time::Duration;

use ark_ctrl::ApiError;
use ark_ruletunnel::{ProbeError as Error, RuleTransport};
use axum::body::Body;
use axum::http::Request;
use http_body_util::Full;
use mahoro_core::inner::{InnerNode, prepare_inner_tcp};
use serde::{Deserialize, Serialize};
use tokio::time::{Instant, timeout};
use tokio_util::sync::CancellationToken;
use url::Url;

use crate::{Handler, Runtime, Scope, canceled, changed, decode, expired, invalid, service};

const SOURCES: usize = 16;
const FRESH: Duration = Duration::from_secs(90);
const IPV6: [&str; 2] = [
    "https://[2606:4700:4700::1111]/cdn-cgi/trace",
    "https://[2001:4860:4860::8888]/",
];
const CONTROL: &str = "https://1.1.1.1/cdn-cgi/trace";

struct Witness {
    source: u64,
    node: InnerNode,
    at: Instant,
}

/// 仅留短期来源摘要和已拨通的实例，不保存 URL、地址、响应或凭据。
#[derive(Default)]
pub(super) struct Evidence {
    hash: RandomState,
    recent: Mutex<VecDeque<Witness>>,
}

impl Evidence {
    pub(super) fn record(&self, url: &Url, node: Option<InnerNode>) {
        let source = self.hash.hash_one(url);
        let mut recent = self.recent.lock().unwrap();
        recent.retain(|item| item.source != source && item.at.elapsed() < FRESH);
        if let Some(node) = node.filter(|n| !n.direct) {
            if recent.len() == SOURCES {
                recent.pop_front();
            }
            recent.push_back(Witness {
                source,
                node,
                at: Instant::now(),
            });
        }
    }

    fn lookup(&self, url: &Url) -> Option<InnerNode> {
        let source = self.hash.hash_one(url);
        self.recent
            .lock()
            .unwrap()
            .iter()
            .find(|item| item.source == source && item.at.elapsed() < FRESH)
            .map(|item| item.node)
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct WireRequest {
    url: String,
    boot_id: String,
    revision: u64,
}

pub struct Ipv6Request {
    url: Url,
    boot_id: String,
    revision: u64,
}

impl Ipv6Request {
    pub async fn decode(body: Body) -> Result<Self, ApiError> {
        let wire: WireRequest = decode(body, 4096, "invalid_probe_request").await?;
        Ok(Self {
            url: service::target(&wire.url, None).ok_or_else(|| invalid("invalid_probe_url"))?,
            boot_id: wire.boot_id,
            revision: wire.revision,
        })
    }
}

#[derive(Serialize)]
#[serde(rename_all = "lowercase")]
enum Status {
    Available,
    Unreachable,
    Unknown,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Ipv6Response {
    status: Status,
    boot_id: String,
    revision: u64,
}

impl Handler {
    pub async fn ipv6(
        &self,
        runtime: Option<&Runtime>,
        request: Ipv6Request,
        cancel: &CancellationToken,
    ) -> Result<Ipv6Response, ApiError> {
        let runtime = runtime.ok_or_else(changed)?;
        if request.boot_id != runtime.boot_id || request.revision != runtime.revision {
            return Err(changed());
        }
        let _slot = self.acquire()?;
        let scope = self.scope(runtime)?;
        let check = inspect(runtime, &scope, &request.url, cancel);
        let result = tokio::select! {
            biased;
            () = cancel.cancelled() => return Err(canceled()),
            () = runtime.generation.cancelled() => return Err(changed()),
            () = runtime.route.cancelled() => return Err(changed()),
            result = timeout(Duration::from_secs(10), check) => result,
        };
        if !runtime.current() {
            return Err(changed());
        }
        Ok(Ipv6Response {
            status: result.map_err(|_| expired())??,
            boot_id: request.boot_id,
            revision: request.revision,
        })
    }
}

async fn inspect(
    runtime: &Runtime,
    scope: &Scope,
    url: &Url,
    cancel: &CancellationToken,
) -> Result<Status, ApiError> {
    let Some(node) = scope.exits.lookup(url) else {
        return Ok(Status::Unknown);
    };
    let host = url.host_str().unwrap().trim_matches(['[', ']']);
    let port = url.port_or_known_default().unwrap();
    let Ok(source) = prepare_inner_tcp(&runtime.tunnel, host, port, cancel).await else {
        return Ok(Status::Unknown);
    };
    if source.node() != Some(node) {
        return Ok(Status::Unknown);
    }
    let transport = runtime.transport();
    let mut closed = 0;
    for target in IPV6 {
        match check(&transport, scope, node, target, cancel).await? {
            Outcome::Http => return Ok(Status::Available),
            Outcome::Notified => closed += 1,
            Outcome::Unknown => (),
        }
    }
    // 裸断流在双栈目标上都能发生。两处明确关闭且同时能新建同节点 IPv4，才标记本次不可达。
    if closed == IPV6.len()
        && matches!(
            check(&transport, scope, node, CONTROL, cancel).await?,
            Outcome::Http
        )
    {
        return Ok(Status::Unreachable);
    }
    Ok(Status::Unknown)
}

enum Outcome {
    Http,
    Notified,
    Unknown,
}

async fn check(
    transport: &RuleTransport<'_>,
    scope: &Scope,
    node: InnerNode,
    url: &'static str,
    cancel: &CancellationToken,
) -> Result<Outcome, ApiError> {
    let request = Request::get(url).body(Full::default()).unwrap();
    let probe = transport.probe(&scope.pool, request, cancel, false, Some(node));
    match timeout(Duration::from_secs(3), probe).await {
        Ok(Ok(_)) => Ok(Outcome::Http),
        Ok(Err(Error::ProxyClosed)) => Ok(Outcome::Notified),
        Ok(Err(Error::Cooldown)) => Err(service::transport_error(Error::Cooldown)),
        _ => Ok(Outcome::Unknown),
    }
}
