//! 探测与规则测试共用四个执行名额。调用方先解码，再取当前运行快照，不跨网络等待持有核心锁。

#![forbid(unsafe_code)]

mod body;
mod ipv6;
mod rules;
mod service;

use std::fmt;
use std::marker::PhantomData;
use std::sync::{Arc, Mutex, Weak};
use std::time::Duration;

use ark_ctrl::ApiError;
use ark_ruletunnel::{ProbePool, RuleTransport};
use axum::body::Body;
use axum::http::StatusCode;
use mahoro_core::{config::RawConfig, tunnel::Tunnel};
use serde::de::{DeserializeOwned, MapAccess, Visitor, value::MapAccessDeserializer};
use serde::{Deserialize, Deserializer};
use tokio::sync::{Semaphore, SemaphorePermit};
use tokio::time::{Instant, timeout_at};
use tokio_util::sync::CancellationToken;

pub use ipv6::{Ipv6Request, Ipv6Response};
pub use rules::{RuleTestRequest, RuleTestResponse};
pub use service::{Request, Response};

/// 一次发布的运行快照。替换 boot 或 revision 时取消旧 `generation`，
/// 自动选路标识或修订变化时取消旧 `route`。新快照不能复用已经退休的令牌。
#[derive(Clone)]
pub struct Runtime {
    tunnel: Arc<Tunnel>,
    raw: Arc<RawConfig>,
    boot_id: String,
    revision: u64,
    pub generation: CancellationToken,
    pub route: CancellationToken,
    network: fn() -> Option<u32>,
    network_id: Option<u32>,
}

impl Runtime {
    pub fn new(
        tunnel: Arc<Tunnel>,
        raw: Arc<RawConfig>,
        boot_id: impl Into<String>,
        revision: u64,
    ) -> Self {
        Self {
            tunnel,
            raw,
            boot_id: boot_id.into(),
            revision,
            generation: CancellationToken::new(),
            route: CancellationToken::new(),
            network: || Some(0),
            network_id: Some(0),
        }
    }

    pub fn bind_network(&mut self, generation: fn() -> Option<u32>) {
        self.network = generation;
        self.network_id = generation();
    }

    fn current(&self) -> bool {
        !self.generation.is_cancelled()
            && !self.route.is_cancelled()
            && (self.network)() == self.network_id
    }

    fn transport(&self) -> RuleTransport<'_> {
        let generation = self.generation.clone();
        let route = self.route.clone();
        let network = self.network;
        let id = self.network_id;
        RuleTransport::new(&self.tunnel, &self.raw, move || {
            !generation.is_cancelled() && !route.is_cancelled() && network() == id
        })
    }
}

struct Scope {
    tunnel: Weak<Tunnel>,
    boot_id: String,
    revision: u64,
    network_id: Option<u32>,
    pool: ProbePool,
    exits: ipv6::Evidence,
}

impl Scope {
    fn matches(&self, runtime: &Runtime) -> bool {
        self.network_id == runtime.network_id
            && self.revision == runtime.revision
            && self.boot_id == runtime.boot_id
            && self.tunnel.as_ptr() == Arc::as_ptr(&runtime.tunnel)
            && !self.pool.retired()
    }
}

/// 同一控制器的所有代次共享一个实例，退休中的请求仍占用自己的名额。
pub struct Handler {
    slots: Semaphore,
    scope: Mutex<Option<Arc<Scope>>>,
}

impl Default for Handler {
    fn default() -> Self {
        Self {
            slots: Semaphore::new(4),
            scope: Mutex::default(),
        }
    }
}

impl Handler {
    fn scope(&self, runtime: &Runtime) -> Result<Arc<Scope>, ApiError> {
        let mut saved = self.scope.lock().unwrap();
        if !runtime.current() {
            return Err(changed());
        }
        if let Some(scope) = saved.as_ref().filter(|scope| scope.matches(runtime)) {
            return Ok(scope.clone());
        }
        let scope = Arc::new(Scope {
            tunnel: Arc::downgrade(&runtime.tunnel),
            boot_id: runtime.boot_id.clone(),
            revision: runtime.revision,
            network_id: runtime.network_id,
            pool: ProbePool::new(runtime.generation.clone(), runtime.route.clone()),
            exits: ipv6::Evidence::default(),
        });
        *saved = runtime.network_id.map(|_| scope.clone());
        Ok(scope)
    }

    fn acquire(&self) -> Result<SemaphorePermit<'_>, ApiError> {
        self.slots
            .try_acquire()
            .map_err(|_| ApiError::new(StatusCode::TOO_MANY_REQUESTS, "probe_capacity"))
    }

    /// `None` 表示未运行。单个控制面请求的所有跳转共享一个期限。
    pub async fn probe(
        &self,
        runtime: Option<&Runtime>,
        request: Request,
        cancel: &CancellationToken,
    ) -> Result<Response, ApiError> {
        self.batch(runtime.ok_or_else(changed)?, cancel)
            .probe(request)
            .await
    }

    /// 多步骤服务检查只创建一批；等待下一步骤的时间也计入整批预算。
    pub fn batch<'a>(&'a self, runtime: &'a Runtime, cancel: &'a CancellationToken) -> Batch<'a> {
        Batch {
            handler: self,
            runtime,
            cancel,
            deadline: Instant::now() + Duration::from_secs(60),
        }
    }
}

pub struct Batch<'a> {
    handler: &'a Handler,
    runtime: &'a Runtime,
    cancel: &'a CancellationToken,
    deadline: Instant,
}

impl Batch<'_> {
    pub async fn probe(&self, request: Request) -> Result<Response, ApiError> {
        let runtime = self.runtime;
        if !runtime.current() {
            return Err(changed());
        }
        let now = Instant::now();
        if now >= self.deadline {
            return Err(expired());
        }
        let deadline = self.deadline.min(now + request.timeout);
        // 网络 Future 和响应体在当前任务内执行；取消、超时或丢弃时先释放连接，再归还名额。
        let _slot = self.handler.acquire()?;
        let scope = self.handler.scope(runtime)?;
        let result = tokio::select! {
            biased;
            () = self.cancel.cancelled() => return Err(canceled()),
            () = runtime.generation.cancelled() => return Err(changed()),
            () = runtime.route.cancelled() => return Err(changed()),
            result = timeout_at(deadline, service::send(runtime, &scope, request, self.cancel)) => result,
        };
        if !runtime.current() {
            return Err(changed());
        }
        if Instant::now() >= deadline {
            return Err(expired());
        }
        result.map_err(|_| expired())?
    }
}

fn changed() -> ApiError {
    ApiError::new(StatusCode::CONFLICT, "probe_runtime_changed")
}

fn expired() -> ApiError {
    ApiError::new(StatusCode::GATEWAY_TIMEOUT, "probe_timeout")
}

fn canceled() -> ApiError {
    ApiError::new(StatusCode::REQUEST_TIMEOUT, "canceled")
}

fn invalid(message: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, message)
}

// serde 派生的结构体也接受位置数组；控制面只能按字段名提交，不能绕过字段校验。
struct Object<T>(T);

impl<'de, T: Deserialize<'de>> Deserialize<'de> for Object<T> {
    fn deserialize<D: Deserializer<'de>>(decoder: D) -> Result<Self, D::Error> {
        struct Fields<T>(PhantomData<T>);

        impl<'de, T: Deserialize<'de>> Visitor<'de> for Fields<T> {
            type Value = Object<T>;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("JSON object")
            }

            fn visit_map<A: MapAccess<'de>>(self, map: A) -> Result<Self::Value, A::Error> {
                T::deserialize(MapAccessDeserializer::new(map)).map(Object)
            }
        }

        decoder.deserialize_map(Fields(PhantomData))
    }
}

async fn decode<T: DeserializeOwned>(
    body: Body,
    limit: usize,
    message: &'static str,
) -> Result<T, ApiError> {
    let Object(value) = ark_ctrl::decode_json(body, limit, message).await?;
    Ok(value)
}
