use std::{path::Path, sync::Arc};

use ark_engine::Engine;
use ark_ruletunnel::RuleTransport;
use ark_subfetch::{Error, FetchResult, Request, Route, RuntimeView};
use tokio_util::sync::CancellationToken;

// 系统直连下载只绑定转发代次。经代理的下载还要在自动选路、手动切节点时立即取消。
async fn with_snapshot<T>(
    engine: &Engine,
    run: impl AsyncFnOnce(&RuntimeView<'_>, &RuleTransport<'_>, &CancellationToken) -> T,
) -> T {
    let view = engine.view();
    let status = &view.status;
    let route = Route {
        boot_id: status.boot_id.clone(),
        forward_revision: status.forward_revision,
    };
    let current = || engine.view().subscription_current(status);
    let runtime = RuntimeView {
        running: status.running,
        home_dir: &view.options.home_dir,
        forward: &status.forward,
        route: &route,
        still_current: &current,
    };
    let cancel = if status.forward == "running" {
        &view.revision_cancel
    } else {
        &view.forward_cancel
    };
    let generation = cancel.clone();
    let transport = RuleTransport::new(&view.tunnel, &view.raw, move || !generation.is_cancelled());
    run(&runtime, &transport, cancel).await
}

pub async fn fetch(engine: Option<&Arc<Engine>>, request: Request) -> FetchResult {
    let Some(engine) = engine else {
        return Error::NotRunning.into();
    };
    with_snapshot(engine, async move |runtime, transport, cancel| {
        ark_subfetch::fetch(request, runtime, transport, cancel).await
    })
    .await
}

pub async fn prefetch(engine: &Arc<Engine>, path: &str) -> Result<usize, String> {
    with_snapshot(engine, async |runtime, transport, cancel| {
        ark_subfetch::prefetch(Path::new(path), runtime, transport, cancel).await
    })
    .await
    .map_err(|e| e.to_string())
}
