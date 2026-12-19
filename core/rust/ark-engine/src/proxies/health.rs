use std::sync::Arc;
use std::time::{Duration, Instant};

use ark_ctrl::Commands;
use futures_util::{StreamExt, stream};
use mahoro_common::{constant::TunnelMode, metadata::Metadata};
use mahoro_core::proxy_provider::HealthCheckEvent;
use parking_lot::Mutex;
use serde_json::json;
use tokio::sync::{broadcast, watch};
use tokio::time::{Instant as Deadline, sleep_until};
use tokio_util::sync::CancellationToken;

use super::{Proxies, View, builtin, selectable};

// 让 URLTest 现有的十秒选路缓存自然过期，再确认首页仍指向失败的实例。
const GRACE: Duration = Duration::from_secs(10);

type Results = Vec<broadcast::Receiver<HealthCheckEvent>>;

#[derive(Clone, PartialEq, Eq)]
struct Target {
    node: u128,
    url: String,
    config: u64,
    forward: u64,
}

impl Target {
    fn main(view: &View) -> Option<Self> {
        if !view.options.general.notify_proxy_down
            || view.status.forward != "running"
            || !view.status.running
            || view.cancel.is_cancelled()
        {
            return None;
        }
        let mut node = match view.tunnel.mode() {
            TunnelMode::Direct => return None,
            TunnelMode::Global => view.tunnel.get_proxy("GLOBAL")?,
            TunnelMode::Rule => view
                .tunnel
                .proxy_providers()
                .get("default")?
                .snapshot()
                .proxies
                .iter()
                .find(|node| {
                    node.name() != "GLOBAL" && node.members().is_some() && !node.info().hidden
                })?
                .clone(),
        };
        let mut url = String::new();
        let meta = Metadata::default();
        // Mahoro 在建组时已拒绝循环；负载均衡没有唯一出口，不能在这里消费一次轮转。
        while selectable(node.proxy_type()) {
            if let Some(test_url) = node.health_check_url() {
                test_url.clone_into(&mut url);
            }
            node = node.unwrap_member(&meta)?;
        }
        if node.members().is_some() || builtin(node.proxy_type()) {
            return None;
        }
        Some(Self {
            node: node.id().as_u128(),
            url,
            config: view.status.config_revision,
            forward: view.status.forward_revision,
        })
    }

    fn subscribe(&self, view: &View) -> Results {
        view.tunnel
            .proxy_providers()
            .values()
            .filter(|source| {
                source.name() != "default"
                    && source
                        .snapshot()
                        .proxies
                        .iter()
                        .any(|p| p.id().as_u128() == self.node)
            })
            .map(|source| source.subscribe_health_checks())
            .collect()
    }

    fn matches(&self, event: &HealthCheckEvent, since: Instant) -> bool {
        event.proxy_id.as_u128() == self.node
            && event.started >= since
            && (self.url.is_empty() || self.url == *event.url)
    }
}

struct Observation {
    target: Target,
    since: Instant,
    receivers: Mutex<Results>,
}

#[derive(Default)]
struct Alerts {
    owner: Option<u64>,
    sequence: u64,
}

impl Alerts {
    fn transition(&mut self, config: u64, down: bool) -> Option<u64> {
        if down {
            if self.owner.is_some_and(|owner| owner >= config) {
                return None;
            }
            self.owner = Some(config);
        } else {
            // 新配置可能已经发布告警，旧任务收尾时不能撤销它。
            if self.owner != Some(config) {
                return None;
            }
            self.owner = None;
        }
        self.sequence += 1;
        Some(self.sequence)
    }
}

pub(super) struct Health {
    targets: watch::Sender<Option<Observation>>,
    alerts: Arc<Mutex<Alerts>>,
}

impl Default for Health {
    fn default() -> Self {
        Self {
            targets: watch::Sender::new(None),
            alerts: Arc::default(),
        }
    }
}

impl Proxies {
    /// 与运行快照同步交接订阅；不要等异步任务启动后再订阅，否则可能漏掉第一轮检查。
    pub fn published(&self, view: &View) {
        self.identities.lock().retire(view);
        let next = Target::main(view);
        self.health.targets.send_if_modified(|slot| {
            if slot.as_ref().map(|current| &current.target) == next.as_ref() {
                return false;
            }
            *slot = next.map(|target| Observation {
                since: Instant::now(),
                receivers: Mutex::new(target.subscribe(view)),
                target,
            });
            true
        });
    }
}

struct Monitor {
    boot: String,
    config: u64,
    commands: Arc<Commands>,
    alerts: Arc<Mutex<Alerts>>,
    cancel: CancellationToken,
}

impl Monitor {
    async fn signal(&self, down: bool) {
        let Some(sequence) = self.alerts.lock().transition(self.config, down) else {
            return;
        };
        let body =
            json!({ "bootId": self.boot, "sequence": sequence, "unavailable": down }).to_string();
        // 配置退休也需要通知宿主撤回；不能用已取消的令牌丢弃这条命令。
        let clear = CancellationToken::new();
        let cancel = if down { &self.cancel } else { &clear };
        let _ = self
            .commands
            .invoke("vpn/proxy-health", &body, cancel)
            .await;
    }

    async fn run(
        &self,
        mut targets: watch::Receiver<Option<Observation>>,
        latest: impl Fn() -> Arc<View>,
    ) {
        loop {
            let observation = targets
                .borrow_and_update()
                .as_ref()
                .filter(|obs| obs.target.config == self.config)
                .map(|obs| {
                    (
                        obs.target.clone(),
                        obs.since,
                        std::mem::take(&mut *obs.receivers.lock()),
                    )
                });
            let mut deadline = None;
            let mut events = stream::select_all(observation.into_iter().flat_map(
                |(target, since, receivers)| {
                    receivers.into_iter().map(move |rx| {
                        let target = target.clone();
                        Box::pin(stream::unfold(
                            (target, rx),
                            move |(target, mut rx)| async move {
                                let alive = loop {
                                    match rx.recv().await {
                                        Ok(event) if target.matches(&event, since) => {
                                            break Some(event.alive);
                                        }
                                        Ok(_) => continue,
                                        Err(broadcast::error::RecvError::Closed) => return None,
                                        Err(broadcast::error::RecvError::Lagged(_)) => break None,
                                    }
                                };
                                Some((alive, (target, rx)))
                            },
                        ))
                    })
                },
            ));
            let mut alerted = false;
            loop {
                tokio::select! {
                    biased;
                    _ = self.cancel.cancelled() => return,
                    result = targets.changed() => {
                        if result.is_err() { return }
                        if alerted { self.signal(false).await; }
                        break;
                    }
                    Some(alive) = events.next(), if !events.is_empty() => {
                        if alive == Some(false) {
                            if !alerted && deadline.is_none() {
                                deadline = Some(Deadline::now() + GRACE);
                            }
                        } else {
                            // 订阅落后时无法排除已恢复，宁可等下一次明确失败，也不保留旧告警。
                            deadline = None;
                            if alerted { self.signal(false).await; alerted = false; }
                        }
                    }
                    _ = async { sleep_until(deadline.unwrap()).await }, if deadline.is_some() => {
                        deadline = None;
                        let current = Target::main(&latest());
                        let valid = current.as_ref().is_some_and(|key| key.config == self.config &&
                            targets.borrow().as_ref().is_some_and(|obs| &obs.target == key))
                            && !targets.has_changed().unwrap_or(true);
                        if valid {
                            self.signal(true).await;
                            alerted = true;
                        }
                    }
                }
            }
        }
    }
}

impl Health {
    pub(super) fn observe<L>(
        &self,
        view: &View,
        latest: L,
        commands: Arc<Commands>,
    ) -> impl Future<Output = ()> + Send + 'static + use<L>
    where
        L: Fn() -> Arc<View> + Send + Sync + 'static,
    {
        let monitor = Monitor {
            boot: view.status.boot_id.clone(),
            config: view.status.config_revision,
            commands,
            alerts: self.alerts.clone(),
            cancel: view.cancel.clone(),
        };
        let targets = self.targets.subscribe();
        async move {
            monitor.run(targets, latest).await;
            monitor.signal(false).await;
        }
    }
}
