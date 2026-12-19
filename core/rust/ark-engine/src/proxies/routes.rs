use std::sync::Arc;

use ark_ctrl::Commands;
use futures_util::{StreamExt, stream};
use mahoro_outbound::{adapter::ProxyType, provider::VehicleType};
use tokio::{sync::watch, task::JoinHandle};
use tokio_util::sync::CancellationToken;

use super::{Node, Proxies, View};

impl Proxies {
    /// 每代配置只启动一个观察任务。changed 在父层提交运行修订，参数为 true 时还须发
    /// providers 事件。父层取得生命周期锁后再核对代次；取消 view.cancel 后可在锁外等待句柄。
    pub fn watch<F, Fut>(
        &self,
        view: &View,
        latest: impl Fn() -> Arc<View> + Send + Sync + 'static,
        commands: Arc<Commands>,
        changed: F,
    ) -> JoinHandle<()>
    where
        F: Fn(bool) -> Fut + Send + Sync + 'static,
        Fut: Future<Output = ()> + Send + 'static,
    {
        let mut signals = Vec::new();
        let mut groups = Vec::new();
        for source in view.tunnel.proxy_providers().values() {
            if matches!(source.vehicle(), VehicleType::Http | VehicleType::File) {
                signals.push((source.content_updates(), true));
            }
        }
        for proxy in view.tunnel.proxies_snapshot().into_values() {
            if matches!(proxy.proxy_type(), ProxyType::UrlTest | ProxyType::Fallback)
                && let Some(updates) = proxy.route_updates()
            {
                signals.push((updates, false));
                groups.push(proxy);
            }
        }
        self.published(view);
        let alerts = self.health.observe(view, latest, commands);
        let cancel = view.cancel.clone();
        tokio::spawn(async move {
            tokio::join!(routes(&cancel, groups, signals, changed), alerts);
        })
    }
}

async fn routes<F, Fut>(
    cancel: &CancellationToken,
    groups: Vec<Node>,
    signals: Vec<(watch::Receiver<()>, bool)>,
    changed: F,
) where
    F: Fn(bool) -> Fut,
    Fut: Future<Output = ()>,
{
    if signals.is_empty() {
        return;
    }
    let count = signals.len();
    let mut updates = stream::select_all(signals.into_iter().map(|(signal, provider)| {
        Box::pin(stream::unfold(signal, move |mut signal| async move {
            signal.changed().await.ok()?;
            Some((provider, signal))
        }))
    }))
    .ready_chunks(count);
    let dispatch = async {
        while let Some(batch) = updates.next().await {
            if cancel.is_cancelled() {
                break;
            }
            let providers = batch.contains(&true);
            if providers {
                for group in &groups {
                    group.refresh_route_members();
                }
            }
            changed(providers).await;
        }
    };
    // 由组自身安排已有缓存的一次性到期，不重置选路缓存，也不额外创建网络探测。
    let monitors = stream::FuturesUnordered::from_iter(
        groups.iter().filter_map(|group| group.watch_route_health()),
    );
    cancel
        .run_until_cancelled(async {
            tokio::join!(dispatch, monitors.for_each(|()| async {}));
        })
        .await;
}
