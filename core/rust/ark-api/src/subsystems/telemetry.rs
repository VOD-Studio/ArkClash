use std::{error::Error, time::Duration};

use ark_ctrl::{ApiError, SocketUpgrade, Utf8Bytes};
use ark_diagnostics::{
    Action, Feed,
    crash::{MUNIN_REPORT_LIMIT, MuninReply},
};
use ark_usage::{BreakdownQuery, BreakdownResponse};
use axum::{
    Json,
    body::{Body, Bytes, to_bytes},
    extract::{Query, Request, State},
    http::{StatusCode, Uri, header},
    response::{IntoResponse, Response},
    routing::{MethodRouter, get, post},
};
use futures_util::stream;
use http_body_util::LengthLimitError;
use serde::{Deserialize, Serialize};
use tokio::{
    task::spawn_blocking,
    time::{MissedTickBehavior, interval},
};

use super::{ApiResult, Shared, invalid, transport};

pub(super) fn feed(feed: Feed) -> MethodRouter<Shared> {
    get(
        move |State(s): State<Shared>, request: Request| async move {
            s.engine.diagnostics.serve(feed, request, &s.sockets)
        },
    )
}

pub(super) fn action(action: Action) -> MethodRouter<Shared> {
    post(move |State(s): State<Shared>, body: Body| async move {
        s.engine
            .diagnostics
            .apply(action, body)
            .await
            .map(|()| StatusCode::NO_CONTENT)
    })
}

async fn report_body(request: Request) -> ApiResult<Bytes> {
    let headers = request.headers();
    let mut content_types = headers.get_all(header::CONTENT_TYPE).iter();
    let json = content_types
        .next()
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.parse::<mime::Mime>().ok())
        .is_some_and(|value| value.essence_str() == "application/json");
    if !json
        || content_types.next().is_some()
        || headers
            .get_all(header::CONTENT_ENCODING)
            .iter()
            .any(|value| !value.is_empty())
    {
        return Err(ApiError::new(
            StatusCode::UNSUPPORTED_MEDIA_TYPE,
            "munin_invalid_content_type",
        ));
    }
    to_bytes(request.into_body(), MUNIN_REPORT_LIMIT)
        .await
        .map_err(|error| {
            if error.source().is_some_and(|e| e.is::<LengthLimitError>()) {
                ApiError::new(StatusCode::PAYLOAD_TOO_LARGE, "munin_report_too_large")
            } else {
                invalid("munin_invalid_report")
            }
        })
}

pub(super) async fn crash_report(
    State(s): State<Shared>,
    request: Request,
) -> ApiResult<Json<MuninReply>> {
    let bytes = report_body(request).await?;
    let view = s.engine.view();
    let route = (view.status.running && view.status.forward == "running").then(|| transport(&view));
    s.munin
        .send(route.as_ref(), bytes, &view.revision_cancel)
        .await
        .map(Json)
}

const INVALID_USAGE: &str = "usage_invalid_request";

pub(super) async fn usage(State(s): State<Shared>, request: Request) -> ApiResult<Response> {
    let upgrade = SocketUpgrade::new(request, INVALID_USAGE)?;
    s.sockets
        .serve_cancellable(upgrade, s.engine.usage.frames()?, s.engine.shutdown.clone())
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Window {
    start_hour: String,
    end_hour: String,
    outbound_limit: String,
    domain_limit: String,
}

fn window(uri: &Uri) -> ApiResult<BreakdownQuery> {
    let Query(q) = Query::<Window>::try_from_uri(uri).map_err(|_| invalid(INVALID_USAGE))?;
    BreakdownQuery::parse(
        &q.start_hour,
        &q.end_hour,
        &q.outbound_limit,
        &q.domain_limit,
    )
}

pub(super) async fn breakdown(
    State(s): State<Shared>,
    uri: Uri,
) -> ApiResult<Json<BreakdownResponse>> {
    let query = window(&uri)?;
    let engine = s.engine.clone();
    spawn_blocking(move || engine.usage.breakdown(query).map(Json))
        .await
        .map_err(|_| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "usage_not_ready"))?
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Memory {
    pss_swap: u64,
    rss: u64,
}

fn sample() -> Memory {
    #[cfg(target_env = "ohos")]
    if let Some(info) = ark_platform::read_process_memory() {
        return Memory {
            pss_swap: info.pss_swap_bytes,
            rss: info.rss_bytes,
        };
    }
    // HiDebug 无读数时保留 RSS。/proc 的 VmRSS 单位为 KiB，不能把它当成 PSS。
    let rss = std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|status| {
            let line = status
                .lines()
                .find_map(|line| line.strip_prefix("VmRSS:"))?;
            line.split_ascii_whitespace()
                .next()?
                .parse::<u64>()
                .ok()?
                .checked_mul(1024)
        })
        .unwrap_or_default();
    Memory { pss_swap: 0, rss }
}

pub(super) async fn memory(State(s): State<Shared>, request: Request) -> ApiResult<Response> {
    let headers = request.headers();
    if !headers
        .get(header::UPGRADE)
        .is_some_and(|value| value.as_bytes().eq_ignore_ascii_case(b"websocket"))
        || headers
            .get(header::SEC_WEBSOCKET_KEY)
            .is_none_or(|key| key.is_empty())
    {
        let frame = spawn_blocking(sample)
            .await
            .map_err(|_| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "memory_unavailable"))?;
        return Ok(Json(frame).into_response());
    }
    let upgrade = SocketUpgrade::new(request, "memory_invalid_request")?;
    let mut ticks = interval(Duration::from_secs(2));
    ticks.set_missed_tick_behavior(MissedTickBehavior::Skip);
    let frames = stream::unfold(ticks, |mut ticks| async move {
        ticks.tick().await;
        let frame = spawn_blocking(sample).await.ok()?;
        Some((Utf8Bytes::from(serde_json::to_string(&frame).ok()?), ticks))
    });
    s.sockets
        .serve_cancellable(upgrade, frames, s.engine.shutdown.clone())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn usage_window_keeps_both_limits_distinct_and_rejects_bad_ranges() {
        let query = window(
            &"/usage/breakdown?startHour=7&endHour=9&domainLimit=6&outboundLimit=2"
                .parse()
                .unwrap(),
        )
        .unwrap();
        assert_eq!(
            (
                query.start_hour,
                query.end_hour,
                query.domain_limit,
                query.outbound_limit
            ),
            (7, 9, 6, 2)
        );
        for raw in [
            "startHour=7",
            "startHour=7&endHour=6",
            "startHour=1&endHour=2&outboundLimit=0",
        ] {
            let error = window(&format!("/usage/breakdown?{raw}").parse().unwrap()).unwrap_err();
            assert_eq!(error.status, StatusCode::BAD_REQUEST);
            assert_eq!(error.message, INVALID_USAGE);
        }
    }

    #[tokio::test]
    async fn report_requires_plain_json_and_preserves_accepted_bytes() {
        let report = |kind: &'static str, coding: &'static str, len: usize| {
            axum::http::Request::post("/diagnostics/crash-report")
                .header(header::CONTENT_TYPE, kind)
                .header(header::CONTENT_ENCODING, coding)
                .body(Body::from(vec![b' '; len]))
                .unwrap()
        };
        let json = "application/json; charset=utf-8";
        let data = report_body(report(json, "", MUNIN_REPORT_LIMIT))
            .await
            .unwrap();
        assert_eq!(data.len(), MUNIN_REPORT_LIMIT);
        let error = report_body(report(json, "", MUNIN_REPORT_LIMIT + 1))
            .await
            .unwrap_err();
        assert_eq!(error.status, StatusCode::PAYLOAD_TOO_LARGE);
        assert_eq!(error.message, "munin_report_too_large");
        for request in [report("text/plain", "", 1), report(json, "gzip", 1)] {
            assert_eq!(
                report_body(request).await.unwrap_err().status,
                StatusCode::UNSUPPORTED_MEDIA_TYPE
            );
        }
    }
}
