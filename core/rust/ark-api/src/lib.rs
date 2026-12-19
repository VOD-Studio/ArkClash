#![forbid(unsafe_code)]

mod downloads;
mod routes;
mod subsystems;

use std::{net::SocketAddr, sync::Arc};

use ark_config::options::StartOptions;
use ark_ctrl::{ApiError, Commands, SocketSessions};
use ark_diagnostics::events::EventLog;
use ark_engine::{
    Engine,
    controller::{HttpServer, standard_router},
};
use axum::{
    Router,
    extract::{Request, State},
    http::{StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
};
use mahoro_api::RunningConfig;
use subtle::ConstantTimeEq;

pub use downloads::{fetch, prefetch};

pub struct Server {
    pub engine: Arc<Engine>,
    sockets: Arc<SocketSessions>,
    http: tokio::sync::Mutex<Option<HttpServer>>,
    address: SocketAddr,
}

impl Server {
    pub async fn start(options: StartOptions, commands: Arc<Commands>) -> Result<Self, String> {
        Self::start_with_log(options, commands, EventLog::new()).await
    }

    pub async fn start_with_log(
        options: StartOptions,
        commands: Arc<Commands>,
        log: EventLog,
    ) -> Result<Self, String> {
        if options.secret.trim().is_empty()
            || !options
                .controller
                .parse::<SocketAddr>()
                .is_ok_and(|addr| addr.ip().is_loopback())
        {
            return Err("invalid internal controller".into());
        }
        let engine = Engine::start_with_log(options, commands, log).await?;
        let sockets = Arc::new(SocketSessions::default());
        let router = router(engine.clone(), sockets.clone());
        let bind = match router {
            Ok(router) => HttpServer::bind(&engine.view().options.controller, router)
                .await
                .map_err(|_| "controller unavailable"),
            Err(error) => Err(error),
        };
        let http = match bind {
            Ok(server) => server,
            Err(error) => {
                engine.stop().await?;
                return Err(error.into());
            }
        };
        Ok(Self {
            address: http.local_addr(),
            engine,
            sockets,
            http: tokio::sync::Mutex::new(Some(http)),
        })
    }

    pub fn local_addr(&self) -> SocketAddr {
        self.address
    }

    pub async fn stop(&self) -> Result<(), String> {
        let mut server = self.http.lock().await;
        let Some(http) = server.take() else {
            return self.engine.stop().await;
        };
        // HTTP 关闭会取消半开请求，已升级的诊断连接由独立会话表等待退出。
        self.engine.shutdown.cancel();
        let (closed, (), stopped) =
            tokio::join!(http.close(), self.sockets.shutdown(), self.engine.stop());
        stopped?;
        closed.map_err(|_| "controller cleanup failed".into())
    }
}

fn router(engine: Arc<Engine>, sockets: Arc<SocketSessions>) -> Result<Router, &'static str> {
    let view = engine.view();
    let secret = view.options.secret.as_str();
    let latest = engine.snapshot_reader();
    let standard = standard_router(secret, move || {
        let current = latest.load();
        RunningConfig {
            raw: current.raw.clone(),
            tunnel: current.tunnel.clone(),
        }
    })?;
    // 标准路由自带鉴权；在嵌套前独立保护应用路由，订阅与外置面板密钥不能访问它们。
    let app = routes::router(engine.clone())
        .merge(subsystems::router(engine, sockets))
        .layer(middleware::from_fn_with_state(
            Arc::<str>::from(secret),
            authenticate,
        ));
    Ok(standard.nest("/arkclash", app))
}

async fn authenticate(State(secret): State<Arc<str>>, request: Request, next: Next) -> Response {
    let authorized = request
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|h| h.as_bytes().strip_prefix(b"Bearer "))
        .is_some_and(|token| bool::from(token.ct_eq(secret.as_bytes())));
    if !authorized {
        return ApiError::new(StatusCode::UNAUTHORIZED, "Unauthorized").into_response();
    }
    next.run(request).await
}
