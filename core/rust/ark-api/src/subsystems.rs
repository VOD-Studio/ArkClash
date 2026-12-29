mod dav;
mod telemetry;

use std::sync::Arc;

use ark_config::filters::{
    FILTER_LIMIT, LOCAL_PROXY_LIMIT, LocalProxyBody, ProxyFilterRequest, ProxyFilterResult,
};
use ark_ctrl::{ApiError, SocketSessions, SocketUpgrade};
use ark_diagnostics::{Action, Feed};
use ark_engine::{Engine, View};
use ark_ruletunnel::RuleTransport;
use axum::{
    Json, Router,
    body::{Body, Bytes, to_bytes},
    extract::{Path, Query, Request, State},
    http::{StatusCode, header},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use serde::de::DeserializeOwned;
use tokio::sync::Mutex;
use tokio::task::spawn_blocking;

struct Services {
    engine: Arc<Engine>,
    sockets: Arc<SocketSessions>,
    probes: ark_probe::Handler,
    dav: Mutex<()>,
}

type Shared = Arc<Services>;
type ApiResult<T> = Result<T, ApiError>;

pub(crate) fn router(engine: Arc<Engine>, sessions: Arc<SocketSessions>) -> Router {
    let services = Arc::new(Services {
        engine,
        sockets: sessions,
        probes: ark_probe::Handler::default(),
        dav: Mutex::new(()),
    });
    Router::new()
        .route("/diagnostics/capture", telemetry::feed(Feed::Capture))
        .route("/diagnostics/stats", telemetry::feed(Feed::Stats))
        .route(
            "/diagnostics/connections",
            telemetry::feed(Feed::Connections),
        )
        .route("/diagnostics/dns", telemetry::feed(Feed::Dns))
        .route("/diagnostics/logs", telemetry::feed(Feed::Logs))
        .route(
            "/diagnostics/logs/clear",
            telemetry::action(Action::ClearLogs),
        )
        .route(
            "/diagnostics/connections/location",
            post(telemetry::connection_location),
        )
        .route(
            "/diagnostics/connections/close",
            telemetry::action(Action::CloseConnections),
        )
        .route(
            "/diagnostics/connections/clear",
            telemetry::action(Action::ClearConnections),
        )
        .route(
            "/diagnostics/dns/clear-cache",
            telemetry::action(Action::ClearDnsCache),
        )
        .route("/usage", get(telemetry::usage))
        .route("/usage/breakdown", get(telemetry::breakdown))
        .route("/memory", get(telemetry::memory))
        .route("/memory/detail", get(telemetry::memory_detail))
        .route("/memory/reclaim", post(telemetry::memory_reclaim))
        .route("/providers", get(providers))
        .route("/providers/events", get(provider_events))
        .route("/providers/update", post(provider_update))
        .route("/providers/replace", post(provider_replace))
        .route("/geo", get(geo))
        .route("/geo/events", get(geo_events))
        .route("/geo/update", post(geo_update))
        .route("/geo/settings", post(geo_settings))
        .route("/probe", post(probe))
        .route("/probe/ipv6", post(probe_ipv6))
        .route("/rule-test", post(rule_test))
        .route("/speedtest", get(speedtest))
        .route("/backup/dav", post(dav::run))
        .route("/local-proxies/{operation}", post(local_proxies))
        .route("/proxy-filters/validate", post(proxy_filter))
        .with_state(services)
}

fn invalid(message: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, message)
}

// serde 也接受按字段顺序传参的数组。控制面要求具名字段，错误信封不回显解析内容。
async fn read_object(body: Body, limit: usize, code: &'static str) -> ApiResult<Bytes> {
    let data = to_bytes(body, limit).await.map_err(|_| invalid(code))?;
    if !data.trim_ascii_start().starts_with(b"{") {
        return Err(invalid(code));
    }
    Ok(data)
}

pub(super) async fn decode<T: DeserializeOwned>(
    body: Body,
    limit: usize,
    code: &'static str,
) -> ApiResult<T> {
    let data = read_object(body, limit, code).await?;
    serde_json::from_slice(&data).map_err(|_| invalid(code))
}

fn transport(view: &View) -> RuleTransport<'_> {
    let revision = view.revision_cancel.clone();
    RuleTransport::new(&view.tunnel, &view.raw, move || !revision.is_cancelled())
}

fn probe_runtime(view: &View) -> Option<ark_probe::Runtime> {
    view.status.running.then(|| {
        let mut runtime = ark_probe::Runtime::new(
            view.tunnel.clone(),
            view.raw.clone(),
            &view.status.boot_id,
            view.status.revision,
        );
        runtime.generation = view.revision_cancel.clone();
        #[cfg(target_env = "ohos")]
        runtime.bind_network(ark_platform::network_generation);
        runtime
    })
}

async fn probe(State(s): State<Shared>, request: Request) -> ApiResult<Json<ark_probe::Response>> {
    let (parts, body) = request.into_parts();
    let request = ark_probe::Request::decode(&parts.method, body).await?;
    let runtime = probe_runtime(&s.engine.view());
    s.probes
        .probe(runtime.as_ref(), request, &s.engine.shutdown)
        .await
        .map(Json)
}

async fn probe_ipv6(
    State(s): State<Shared>,
    request: Request,
) -> ApiResult<Json<ark_probe::Ipv6Response>> {
    let request = ark_probe::Ipv6Request::decode(request.into_body()).await?;
    let runtime = probe_runtime(&s.engine.view());
    s.probes
        .ipv6(runtime.as_ref(), request, &s.engine.shutdown)
        .await
        .map(Json)
}

async fn rule_test(
    State(s): State<Shared>,
    request: Request,
) -> ApiResult<Json<ark_probe::RuleTestResponse>> {
    let (parts, body) = request.into_parts();
    let request = ark_probe::RuleTestRequest::decode(&parts.method, body).await?;
    let runtime = probe_runtime(&s.engine.view());
    s.probes
        .rule_test(runtime.as_ref(), request, &s.engine.shutdown)
        .await
        .map(Json)
}

async fn speedtest(State(s): State<Shared>, request: Request) -> ApiResult<Response> {
    let Query(query) = Query::<ark_engine::proxies::SpeedTestQuery>::try_from_uri(request.uri())
        .map_err(|_| invalid("invalid_speedtest_request"))?;
    let req = query.parse()?;
    let upgrade = SocketUpgrade::new(request, "invalid_speedtest_request")?;
    let view = s.engine.view();
    let stream = s
        .engine
        .proxies
        .speedtest(&view, req, s.engine.shutdown.clone())?;
    s.sockets
        .serve_cancellable(upgrade, stream, view.cancel.clone())
}

type Providers = Json<Arc<ark_providers::Snapshot>>;

async fn providers(State(s): State<Shared>) -> ApiResult<Providers> {
    Ok(Json(s.engine.providers.snapshot()?))
}

async fn provider_events(State(s): State<Shared>, request: Request) -> ApiResult<Response> {
    s.engine.providers.serve(&s.sockets, request)
}

async fn provider_update(State(s): State<Shared>, body: Body) -> ApiResult<Providers> {
    let update = decode(
        body,
        ark_providers::REQUEST_LIMIT,
        ark_providers::Error::InvalidRequest.code(),
    )
    .await?;
    Ok(Json(
        s.engine
            .providers
            .update(update, &s.engine.shutdown)
            .await?,
    ))
}

async fn provider_replace(State(s): State<Shared>, body: Body) -> ApiResult<Providers> {
    let replace = decode(
        body,
        ark_providers::REQUEST_LIMIT,
        ark_providers::Error::InvalidRequest.code(),
    )
    .await?;
    Ok(Json(
        s.engine
            .providers
            .replace(replace, &s.engine.shutdown)
            .await?,
    ))
}

type Geo = Json<Arc<ark_geo::Snapshot>>;
const INVALID_GEO: &str = "geo_invalid_settings";

async fn geo(State(s): State<Shared>) -> ApiResult<Geo> {
    Ok(Json(s.engine.geo.current()?))
}

async fn geo_events(State(s): State<Shared>, request: Request) -> ApiResult<Response> {
    let upgrade = SocketUpgrade::new(request, INVALID_GEO)?;
    s.sockets
        .serve_cancellable(upgrade, s.engine.geo.events()?, s.engine.shutdown.clone())
}

async fn geo_update(State(s): State<Shared>, body: Body) -> ApiResult<(StatusCode, Geo)> {
    let req: ark_geo::UpdateRequest = decode(body, ark_geo::JSON_LIMIT, INVALID_GEO).await?;
    let snapshot = s.engine.geo.enqueue(&req.expected_boot_id, &req.ids)?;
    Ok((StatusCode::ACCEPTED, Json(snapshot)))
}

async fn geo_settings(State(s): State<Shared>, body: Body) -> ApiResult<Geo> {
    let req: ark_geo::SettingsRequest = decode(body, ark_geo::JSON_LIMIT, INVALID_GEO).await?;
    if req.expected_boot_id.is_empty() || req.revision.is_empty() {
        return Err(invalid(INVALID_GEO));
    }
    s.engine
        .apply_geo_settings(&req.expected_boot_id, &req.revision)
        .await
        .map(Json)
}

async fn local_proxies(Path(operation): Path<String>, body: Body) -> ApiResult<Response> {
    const INVALID: &str = "local_proxy_input";
    let bytes = read_object(body, LOCAL_PROXY_LIMIT, INVALID).await?;
    // 单批最多 5000 项，解析、校验和响应编码都不占用转发工作线程。
    spawn_blocking(move || {
        let body = LocalProxyBody::parse(&bytes).map_err(invalid)?;
        let response = match operation.as_str() {
            "validate" => Json(body.validate()).into_response(),
            "encode" => Json(body.encode()).into_response(),
            "decode" => Json(body.decode().map_err(invalid)?).into_response(),
            _ => return Ok(StatusCode::NOT_FOUND.into_response()),
        };
        Ok(([(header::CACHE_CONTROL, "no-store")], response).into_response())
    })
    .await
    .map_err(|_| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, INVALID))?
}

async fn proxy_filter(body: Body) -> ApiResult<Json<ProxyFilterResult>> {
    const INVALID: &str = "profile_settings_invalid";
    let req: ProxyFilterRequest = decode(body, FILTER_LIMIT, INVALID).await?;
    spawn_blocking(move || req.validate().map(Json).map_err(invalid))
        .await
        .map_err(|_| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, INVALID))?
}

#[cfg(test)]
mod tests {
    use super::*;
    use tower::ServiceExt;

    #[tokio::test]
    async fn local_proxy_payloads_preserve_item_boundaries_and_do_not_echo_invalid_input() {
        let app = Router::new().route("/local-proxies/{operation}", post(local_proxies));
        let submit = |body| {
            app.clone().oneshot(
                axum::http::Request::post("/local-proxies/decode")
                    .body(body)
                    .unwrap(),
            )
        };
        let response = submit(Body::from(
            r#"{"lines":["socks5://192.0.2.5:1234#example","invalid"]}"#,
        ))
        .await
        .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(response.headers()[header::CACHE_CONTROL], "no-store");
        let bytes = to_bytes(response.into_body(), 4096).await.unwrap();
        let data: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(data[0][0]["server"], "192.0.2.5");
        assert_eq!(data[1], serde_json::json!([]));
        for body in [
            r#"{"lines":[{"value":"sensitive"}]}"#,
            r#"[[],["sensitive"]]"#,
        ] {
            let response = submit(Body::from(body)).await.unwrap();
            assert_eq!(response.status(), StatusCode::BAD_REQUEST);
            assert_eq!(
                to_bytes(response.into_body(), 512).await.unwrap(),
                r#"{"message":"local_proxy_input"}"#
            );
        }
    }

    #[tokio::test]
    async fn malformed_filter_request_is_not_a_syntax_verdict() {
        let value = proxy_filter(Body::from(r#"{"expression":"ok`("}"#))
            .await
            .unwrap();
        assert_eq!(value.invalid_part, 2);
        for raw in [r#"{"expression":"ok","unexpected":1}"#, r#"["ok"]"#] {
            let error = proxy_filter(Body::from(raw)).await.err().unwrap();
            assert_eq!(error.status, StatusCode::BAD_REQUEST);
            assert_eq!(error.message, "profile_settings_invalid");
        }
    }
}
