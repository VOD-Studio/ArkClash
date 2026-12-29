use std::sync::Arc;

use ark_config::{dns, general, mitm};
use ark_ctrl::{ApiError, SETTINGS_LIMIT};
use ark_engine::{Engine, proxies::DelayRequest};
use axum::{
    Json, Router,
    body::Body,
    extract::{Query, Request, State},
    http::{StatusCode, header},
    response::{IntoResponse, Response},
    routing::{get, patch, post},
};
use serde::{Deserialize, Serialize};

use crate::subsystems::decode;

type Result<T> = std::result::Result<T, ApiError>;
type Host = State<Arc<Engine>>;

pub(super) fn router(engine: Arc<Engine>) -> Router {
    Router::new()
        .route("/status", get(status))
        .route("/proxies", get(proxies))
        .route("/proxies/definition", post(definition))
        .route("/proxies/tailscale-login", post(login))
        .route("/selections", get(selections))
        .route("/selection", post(select))
        .route("/delay", get(delay))
        .route("/configs", patch(configs))
        .route("/reload", post(reload))
        .route("/prefetch", post(prefetch))
        .route("/events", get(events))
        .route("/backup/apply", post(restore))
        .route("/dns/settings", post(dns_settings))
        .route("/mitm/scope", get(mitm_scope))
        .route("/mitm/settings", post(mitm_settings))
        .route("/mitm/ca/regenerate", post(mitm_regenerate_ca))
        .route("/general/settings", post(general_settings))
        .route("/rules/settings", post(added_rules))
        .route("/rule-sets", post(rule_set))
        .route("/scripts/apply", post(script))
        .route("/scripts/outbounds", get(outbounds))
        .route("/profiles/preview", get(preview))
        .route("/profiles/{name}", post(command))
        .route("/vpn/connect", post(command))
        .route("/vpn/disconnect", post(command))
        .route("/vpn/speed", post(command))
        .with_state(engine)
}

async fn status(State(engine): Host) -> Response {
    Json(&engine.view().status).into_response()
}

async fn proxies(State(engine): Host) -> Result<impl IntoResponse> {
    engine.proxies.snapshot(&engine.view()).map(Json)
}

async fn definition(State(engine): Host, body: Body) -> Result<impl IntoResponse> {
    let req = decode(body, 32 << 10, "proxy_invalid_request").await?;
    engine.proxies.definition(&engine.view(), req).map(Json)
}

async fn login(State(engine): Host, body: Body) -> Response {
    let result: Result<_> = async {
        let req = decode(body, 32 << 10, "proxy_invalid_request").await?;
        engine
            .proxies
            .tailscale_login(&engine.view(), req)
            .await
            .map(Json)
    }
    .await;
    ([(header::CACHE_CONTROL, "no-store")], result).into_response()
}

async fn selections(State(engine): Host) -> Result<impl IntoResponse> {
    engine.proxies.selections(&engine.view()).await.map(Json)
}

async fn select(State(engine): Host, body: Body) -> Result<impl IntoResponse> {
    let req = decode(body, 8192, "invalid_selection").await?;
    engine.select(req).await.map(Json)
}

#[derive(Serialize)]
struct Delay {
    delay: u16,
}

async fn delay(State(engine): Host, Query(req): Query<DelayRequest>) -> Result<Json<Delay>> {
    let delay = engine.proxies.delay(&engine.view(), req).await?;
    Ok(Json(Delay { delay }))
}

#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
struct Options {
    mode: Option<String>,
    allow_lan: Option<bool>,
}

async fn configs(State(engine): Host, body: Body) -> Result<StatusCode> {
    let req: Options = decode(body, SETTINGS_LIMIT, "invalid_config").await?;
    engine.set_runtime_options(req.mode, req.allow_lan).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Reload {
    path: String,
    profile: String,
    expected_profile: Option<String>,
}

async fn reload(State(engine): Host, body: Body) -> Result<StatusCode> {
    let req: Reload = decode(body, SETTINGS_LIMIT, "invalid_profile_path").await?;
    engine
        .reload(&req.path, &req.profile, req.expected_profile.as_deref())
        .await
        .map_err(|e| ApiError::new(StatusCode::BAD_REQUEST, e))?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct Prefetch {
    path: String,
}

#[derive(Serialize)]
struct Download {
    downloaded: usize,
}

async fn prefetch(State(engine): Host, body: Body) -> Result<Json<Download>> {
    let req: Prefetch = decode(body, SETTINGS_LIMIT, "invalid_profile_path").await?;
    let downloaded = crate::prefetch(&engine, &req.path)
        .await
        .map_err(|e| ApiError::new(StatusCode::BAD_REQUEST, e))?;
    Ok(Json(Download { downloaded }))
}

async fn events(State(engine): Host, request: Request) -> Result<Response> {
    engine.events.serve(request)
}

async fn command(State(engine): Host, request: Request) -> Result<impl IntoResponse> {
    engine.commands.forward(request).await
}

// 锁和写任务共同持有。即使 HTTP 请求被取消，也不能在文件改名和引擎换代之间解锁。
async fn portable<F: Future<Output = Result<()>> + Send + 'static>(
    engine: Arc<Engine>,
    restore: bool,
    apply: impl FnOnce(Arc<Engine>) -> F + Send + 'static,
) -> Result<StatusCode> {
    let storage = engine.portable_lock(restore).await?;
    tokio::spawn(async move {
        let _storage = storage;
        apply(engine).await
    })
    .await
    .map_err(|_| ApiError::new(StatusCode::SERVICE_UNAVAILABLE, "backup_io"))??;
    Ok(StatusCode::NO_CONTENT)
}

async fn restore(State(engine): Host, body: Body) -> Result<StatusCode> {
    let req = decode(body, SETTINGS_LIMIT, "backup_invalid").await?;
    portable(
        engine,
        true,
        |host| async move { host.apply_backup(req).await },
    )
    .await
}

async fn dns_settings(State(engine): Host, body: Body) -> Result<StatusCode> {
    let req = decode(body, SETTINGS_LIMIT, dns::INVALID).await?;
    portable(engine, false, |host| async move {
        host.update_dns_overrides(req).await
    })
    .await
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MitmScope<'a> {
    tls_enabled: bool,
    tls_targets: bool,
    tls_ports: &'a [String],
    http_enabled: bool,
    http_targets: bool,
    http_ports: &'a [String],
    include_plaintext: bool,
    filter_active: bool,
    filter_empty: bool,
}

async fn mitm_scope(State(engine): Host) -> Response {
    // 模块可在配置校验之后增减域名。只报告当前隧道的匹配器状态，不传域名或抓包内容。
    let view = engine.view();
    let tls = view.tunnel.mitm_runtime();
    let http = view.tunnel.http_engine_runtime();
    let store = view.tunnel.capture_store();
    let capture = store.as_ref().map(|s| s.config());
    let filter = capture.and_then(|c| c.hostname_matcher.as_ref());
    Json(MitmScope {
        tls_enabled: tls.is_some(),
        tls_targets: tls.is_some_and(|rt| !rt.matcher.is_empty()),
        tls_ports: &view.raw.mitm.ports,
        http_enabled: http.is_some(),
        http_targets: http.is_some_and(|rt| !rt.matcher.is_empty()),
        http_ports: &view.raw.http_engine.ports,
        include_plaintext: capture.is_some_and(|c| c.include_plaintext),
        filter_active: filter.is_some(),
        filter_empty: filter.is_some_and(|m| m.is_empty()),
    })
    .into_response()
}

async fn mitm_settings(State(engine): Host, body: Body) -> Result<StatusCode> {
    let req = decode(body, SETTINGS_LIMIT, mitm::INVALID).await?;
    portable(engine, false, |host| async move {
        host.update_mitm_settings(req).await
    })
    .await
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct BootIdRequest {
    boot_id: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CaRegenerateResponse {
    ca_fingerprint: String,
}

async fn mitm_regenerate_ca(State(engine): Host, body: Body) -> Result<Json<CaRegenerateResponse>> {
    let req: BootIdRequest = decode(body, 4096, mitm::INVALID).await?;
    let ca_fingerprint = engine.regenerate_mitm_ca(&req.boot_id).await?;
    Ok(Json(CaRegenerateResponse { ca_fingerprint }))
}

async fn general_settings(State(engine): Host, body: Body) -> Result<StatusCode> {
    let req = decode(body, SETTINGS_LIMIT, general::INVALID).await?;
    portable(engine, false, |host| async move {
        host.update_general_settings(req).await
    })
    .await
}

async fn added_rules(State(engine): Host, body: Body) -> Result<StatusCode> {
    let req = decode(body, SETTINGS_LIMIT, "profile_settings_invalid").await?;
    portable(engine, false, |host| async move {
        host.update_added_rules(req).await
    })
    .await
}

async fn rule_set(State(engine): Host, body: Body) -> Result<StatusCode> {
    let req = decode(body, SETTINGS_LIMIT, "rule_set_input").await?;
    engine.change_rule_set(req).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn script(State(engine): Host, body: Body) -> Result<StatusCode> {
    let req = decode(body, SETTINGS_LIMIT, "script_conflict").await?;
    engine.apply_profile_script(req).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Profile {
    profile: String,
}

async fn outbounds(State(engine): Host, Query(req): Query<Profile>) -> Result<impl IntoResponse> {
    engine.script_outbounds(&req.profile).await.map(Json)
}

async fn preview(State(engine): Host, Query(req): Query<Profile>) -> Result<impl IntoResponse> {
    engine.build_profile_preview(&req.profile).await.map(Json)
}
