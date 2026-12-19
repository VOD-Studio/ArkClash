use std::{
    io,
    sync::{Arc, Weak},
};

use ark_config::panel::PanelEndpoint;
use axum::{
    Json,
    extract::{FromRequestParts, MatchedPath, Path, Request, State},
    http::{HeaderValue, Method, StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
};
use mahoro_api::RunningConfig;
use serde::Deserialize;
use serde_json::json;
use subtle::ConstantTimeEq;

use super::{HttpServer, standard_router};
use crate::{Engine, View};

pub struct Panel {
    pub endpoint: PanelEndpoint,
    server: HttpServer,
}

struct Policy {
    engine: Weak<Engine>,
    secret: String,
}

impl Panel {
    pub async fn bind(endpoint: PanelEndpoint, engine: Weak<Engine>) -> Result<Self, &'static str> {
        // 监听器由 Engine 持有，流只能持有快照源，不能反向延长 Engine 寿命。
        let reader = engine
            .upgrade()
            .ok_or("controller stopped")?
            .snapshot_reader();
        let router = standard_router(&endpoint.secret, move || {
            let view = reader.load();
            RunningConfig {
                raw: view.raw.clone(),
                tunnel: view.tunnel.clone(),
            }
        })?;
        let policy = Arc::new(Policy {
            engine,
            secret: endpoint.secret.clone(),
        });
        let router = router.layer(middleware::from_fn_with_state(policy, restrict));
        let server = HttpServer::bind(&endpoint.address, router)
            .await
            .map_err(|_| "general_settings_controller_busy")?;
        Ok(Self { endpoint, server })
    }

    pub async fn close(self) -> io::Result<()> {
        self.server.close().await
    }
}

enum Access {
    Standard,
    Configs,
    Select,
}

// 只放行已知的路由模板；不能让上游新增的测速、更新等子路径自动对外可用。
fn access(route: &str, method: &str) -> Option<Access> {
    match (method, route.strip_suffix('/').unwrap_or(route)) {
        (
            "GET",
            ""
            | "/version"
            | "/traffic"
            | "/memory"
            | "/rules"
            | "/connections"
            | "/proxies"
            | "/proxies/{name}"
            | "/group"
            | "/group/{name}"
            | "/providers/proxies"
            | "/providers/proxies/{name}"
            | "/providers/rules"
            | "/providers/rules/{name}",
        ) => Some(Access::Standard),
        ("GET", "/configs") => Some(Access::Configs),
        ("PUT" | "DELETE", "/proxies/{name}") => Some(Access::Select),
        _ => None,
    }
}

async fn restrict(
    State(policy): State<Arc<Policy>>,
    route: Option<MatchedPath>,
    request: Request,
    next: Next,
) -> Response {
    let preflight = request.method() == Method::OPTIONS;
    let method = if preflight {
        request
            .headers()
            .get(header::ACCESS_CONTROL_REQUEST_METHOD)
            .and_then(|v| v.to_str().ok())
            .unwrap_or_default()
    } else {
        request.method().as_str()
    };
    let Some(access) = route.and_then(|path| access(path.as_str(), method)) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    // Go 的 URL.Path 在分段前已经解码，转义斜线也不能藏进单个名称。
    if request
        .uri()
        .path()
        .as_bytes()
        .windows(3)
        .any(|s| s.eq_ignore_ascii_case(b"%2f"))
    {
        return StatusCode::NOT_FOUND.into_response();
    }
    if matches!(access, Access::Standard) {
        return next.run(request).await;
    }
    let origin = request
        .headers()
        .get(header::ORIGIN)
        .is_some_and(|v| !v.is_empty());
    let mut response = if preflight {
        StatusCode::NO_CONTENT.into_response()
    } else {
        policy.custom(request, access).await
    };
    if origin {
        let headers = response.headers_mut();
        headers.insert(
            header::ACCESS_CONTROL_ALLOW_ORIGIN,
            HeaderValue::from_static("*"),
        );
        headers.insert(
            "access-control-allow-private-network",
            HeaderValue::from_static("true"),
        );
        headers.insert(
            header::ACCESS_CONTROL_ALLOW_METHODS,
            HeaderValue::from_static("GET, PUT, DELETE"),
        );
        headers.insert(
            header::ACCESS_CONTROL_ALLOW_HEADERS,
            HeaderValue::from_static("Authorization, Content-Type"),
        );
    }
    response
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Selection {
    #[serde(default)]
    name: String,
}

impl Policy {
    async fn custom(&self, request: Request, access: Access) -> Response {
        // 这两类请求不进入 Mahoro，不能接受 WebSocket 的查询参数代替 Bearer。
        let authorized = request
            .headers()
            .get(header::AUTHORIZATION)
            .and_then(|v| v.as_bytes().strip_prefix(b"Bearer "))
            .is_some_and(|token| bool::from(token.ct_eq(self.secret.as_bytes())));
        if !authorized {
            return StatusCode::UNAUTHORIZED.into_response();
        }
        if matches!(access, Access::Configs) {
            return match self.engine.upgrade() {
                Some(engine) => configs(&engine.view()),
                None => StatusCode::SERVICE_UNAVAILABLE.into_response(),
            };
        }
        let (mut parts, body) = request.into_parts();
        let Ok(Path(group)) = Path::<String>::from_request_parts(&mut parts, &()).await else {
            return StatusCode::BAD_REQUEST.into_response();
        };
        let name = if parts.method == Method::DELETE {
            None
        } else {
            let Ok(selection) =
                ark_ctrl::decode_json::<Selection>(body, 8192, "invalid_selection").await
            else {
                return StatusCode::BAD_REQUEST.into_response();
            };
            Some(selection.name)
        };
        // 慢客户端迟迟不发完正文时，不能让请求与 Engine 的监听器相互持有。
        let Some(engine) = self.engine.upgrade() else {
            return StatusCode::SERVICE_UNAVAILABLE.into_response();
        };
        match engine.select_panel(&group, name, &self.secret).await {
            Ok(()) => StatusCode::NO_CONTENT.into_response(),
            Err(error) => error.into_response(),
        }
    }
}

fn configs(view: &View) -> Response {
    let status = &view.status;
    let raw = &view.raw;
    let listening = status.tun_attached && status.listeners_open;
    let port = |value| if listening { value } else { 0 };
    Json(json!({
        "mode": status.mode,
        "allow-lan": raw.allow_lan,
        "log-level": raw.log_level,
        "port": port(raw.port),
        "socks-port": port(raw.socks_port),
        "mixed-port": if status.skipped_mixed_port == 0 { port(raw.mixed_port) } else { 0 },
        "redir-port": port(raw.redir_port),
        "tproxy-port": port(raw.tproxy_port),
    }))
    .into_response()
}
