use std::time::{Duration, SystemTime, UNIX_EPOCH};

use ark_ctrl::{ApiError, SocketUpgrade, Utf8Bytes};
use ark_diagnostics::{Action, Feed};
use ark_engine::EngineMemoryModules;
use ark_usage::{BreakdownQuery, BreakdownResponse};
use axum::{
    Json,
    body::Body,
    extract::{Query, Request, State},
    http::{StatusCode, Uri, header},
    response::{IntoResponse, Response},
    routing::{MethodRouter, get, post},
};
use futures_util::stream;
use serde::{Deserialize, Serialize};
use tokio::{
    task::spawn_blocking,
    time::{MissedTickBehavior, interval},
};

use super::{ApiResult, Shared, invalid};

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

pub(super) async fn connection_location(
    State(s): State<Shared>,
    body: Body,
) -> ApiResult<Json<ark_diagnostics::ConnectionLocation>> {
    s.engine
        .diagnostics
        .connection_location(body)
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

#[derive(Default, Debug, PartialEq, Eq)]
struct ProcStatus {
    vm_rss: Option<u64>,
    rss_anon: Option<u64>,
    rss_file: Option<u64>,
    rss_shmem: Option<u64>,
    vm_swap: Option<u64>,
    vm_hwm: Option<u64>,
    threads: Option<u64>,
}

fn parse_kib_field(line: &str) -> Option<u64> {
    line.split_ascii_whitespace()
        .next()?
        .parse::<u64>()
        .ok()?
        .checked_mul(1024)
}

fn parse_proc_status(status: &str) -> ProcStatus {
    let mut parsed = ProcStatus::default();
    for line in status.lines() {
        if let Some(rest) = line.strip_prefix("VmRSS:") {
            parsed.vm_rss = parse_kib_field(rest);
        } else if let Some(rest) = line.strip_prefix("RssAnon:") {
            parsed.rss_anon = parse_kib_field(rest);
        } else if let Some(rest) = line.strip_prefix("RssFile:") {
            parsed.rss_file = parse_kib_field(rest);
        } else if let Some(rest) = line.strip_prefix("RssShmem:") {
            parsed.rss_shmem = parse_kib_field(rest);
        } else if let Some(rest) = line.strip_prefix("VmSwap:") {
            parsed.vm_swap = parse_kib_field(rest);
        } else if let Some(rest) = line.strip_prefix("VmHWM:") {
            parsed.vm_hwm = parse_kib_field(rest);
        } else if let Some(rest) = line.strip_prefix("Threads:") {
            parsed.threads = rest
                .split_ascii_whitespace()
                .next()
                .and_then(|v| v.parse().ok());
        }
    }
    parsed
}

fn read_proc_status() -> ProcStatus {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .map(|text| parse_proc_status(&text))
        .unwrap_or_default()
}

fn count_open_fds() -> Option<u64> {
    let entries = std::fs::read_dir("/proc/self/fd").ok()?;
    let count = entries.filter_map(Result::ok).count() as u64;
    // read_dir 本身占用 1 个目录描述符，避免虚报。
    Some(count.saturating_sub(1))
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
    let rss = read_proc_status().vm_rss.unwrap_or_default();
    Memory { pss_swap: 0, rss }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ProcessMemoryPayload {
    pss_swap: u64,
    rss: u64,
    vss: u64,
    private_dirty: u64,
    private_clean: u64,
    shared_dirty: u64,
    shared_clean: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    rss_anon: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    rss_file: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    rss_shmem: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    vm_swap: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    vm_hwm: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    native_heap_allocated: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    native_heap_free: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    native_heap_arena: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    native_heap_mmap: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    threads: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    open_fds: Option<u64>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct MemoryDetail {
    sampled_at: i64,
    process: ProcessMemoryPayload,
    modules: EngineMemoryModules,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct MemoryReclaim {
    reclaimed_buffer_bytes: u64,
    pss_swap: u64,
    rss: u64,
}

fn sample_process_detail() -> ProcessMemoryPayload {
    let status = read_proc_status();
    let open_fds = count_open_fds();
    #[cfg(target_env = "ohos")]
    let (hidebug, heap) = (
        ark_platform::read_process_memory_detail(),
        ark_platform::read_native_heap(),
    );
    #[cfg(not(target_env = "ohos"))]
    let (hidebug, heap): (Option<()>, Option<()>) = (None, None);

    #[cfg(target_env = "ohos")]
    let (pss_swap, rss, vss, private_dirty, private_clean, shared_dirty, shared_clean) =
        match hidebug {
            Some(detail) => (
                detail.pss_swap_bytes,
                detail.rss_bytes,
                detail.vss_bytes,
                detail.private_dirty_bytes,
                detail.private_clean_bytes,
                detail.shared_dirty_bytes,
                detail.shared_clean_bytes,
            ),
            None => (0, status.vm_rss.unwrap_or_default(), 0, 0, 0, 0, 0),
        };
    #[cfg(not(target_env = "ohos"))]
    let (pss_swap, rss, vss, private_dirty, private_clean, shared_dirty, shared_clean) = {
        let _ = hidebug;
        (0, status.vm_rss.unwrap_or_default(), 0, 0, 0, 0, 0)
    };

    #[cfg(target_env = "ohos")]
    let (native_heap_allocated, native_heap_free, native_heap_arena, native_heap_mmap) = match heap
    {
        Some(info) => (
            Some(info.allocated_bytes),
            Some(info.free_bytes),
            Some(info.arena_bytes),
            Some(info.mmap_bytes),
        ),
        None => (None, None, None, None),
    };
    #[cfg(not(target_env = "ohos"))]
    let (native_heap_allocated, native_heap_free, native_heap_arena, native_heap_mmap) = {
        let _ = heap;
        (None, None, None, None)
    };

    ProcessMemoryPayload {
        pss_swap,
        rss,
        vss,
        private_dirty,
        private_clean,
        shared_dirty,
        shared_clean,
        rss_anon: status.rss_anon,
        rss_file: status.rss_file,
        rss_shmem: status.rss_shmem,
        vm_swap: status.vm_swap,
        vm_hwm: status.vm_hwm,
        native_heap_allocated,
        native_heap_free,
        native_heap_arena,
        native_heap_mmap,
        threads: status.threads,
        open_fds,
    }
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

pub(super) async fn memory_detail(State(s): State<Shared>) -> ApiResult<Json<MemoryDetail>> {
    let engine = s.engine.clone();
    let detail = spawn_blocking(move || MemoryDetail {
        sampled_at: now_ms(),
        process: sample_process_detail(),
        modules: engine.memory_modules(),
    })
    .await
    .map_err(|_| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "memory_unavailable"))?;
    Ok(Json(detail))
}

pub(super) async fn memory_reclaim(State(s): State<Shared>) -> ApiResult<Json<MemoryReclaim>> {
    let engine = s.engine.clone();
    let result = spawn_blocking(move || {
        let reclaimed_buffer_bytes = engine.release_idle_memory();
        #[cfg(target_env = "ohos")]
        ark_platform::request_allocator_release();
        let current = sample();
        MemoryReclaim {
            reclaimed_buffer_bytes,
            pss_swap: current.pss_swap,
            rss: current.rss,
        }
    })
    .await
    .map_err(|_| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "memory_unavailable"))?;
    Ok(Json(result))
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
    fn proc_status_parser_extracts_rss_breakdown_swap_peak_and_threads() {
        let sample = "\
Name:\tarkclash
VmHWM:\t  120000 kB
VmRSS:\t   96000 kB
RssAnon:\t   60000 kB
RssFile:\t   32000 kB
RssShmem:\t    4000 kB
VmSwap:\t    1024 kB
Threads:\t28
";
        let parsed = parse_proc_status(sample);
        assert_eq!(parsed.vm_hwm, Some(120_000 * 1024));
        assert_eq!(parsed.vm_rss, Some(96_000 * 1024));
        assert_eq!(parsed.rss_anon, Some(60_000 * 1024));
        assert_eq!(parsed.rss_file, Some(32_000 * 1024));
        assert_eq!(parsed.rss_shmem, Some(4_000 * 1024));
        assert_eq!(parsed.vm_swap, Some(1024 * 1024));
        assert_eq!(parsed.threads, Some(28));
    }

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
}
