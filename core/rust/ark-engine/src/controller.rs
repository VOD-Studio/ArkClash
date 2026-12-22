use std::sync::{Arc, Weak};

use arc_swap::ArcSwap;
use axum::Router;
use mahoro_api::{ConfigChange, ConfigRuntime, Controller, ListenerPorts, RunningConfig};
use mahoro_core::{config::RawConfig, script::ModuleSummary};
use mahoro_outbound::adapter::BoxFuture;

mod panel;
mod server;
#[cfg(test)]
mod tests;

pub use panel::Panel;
pub use server::HttpServer;

use crate::{Engine, View};

impl crate::View {
    pub fn listener_ports(&self) -> ListenerPorts {
        if !self.status.tun_attached || !self.status.listeners_open {
            return ListenerPorts::default();
        }
        let mut ports = ListenerPorts::from(self.raw.as_ref());
        if self.status.skipped_mixed_port != 0 {
            ports.mixed = 0;
        }
        ports
    }

    pub fn controller_snapshot(&self) -> (RunningConfig, ListenerPorts) {
        let config = RunningConfig {
            raw: self.raw.clone(),
            tunnel: self.tunnel.clone(),
        };
        (config, self.listener_ports())
    }
}

struct Embedded<F>(F);

impl<F: Fn() -> (RunningConfig, ListenerPorts) + Send + Sync> ConfigRuntime for Embedded<F> {
    fn current(&self) -> RunningConfig {
        (self.0)().0
    }

    fn listener_snapshot(&self) -> (Arc<RawConfig>, ListenerPorts) {
        let (config, ports) = (self.0)();
        (config.raw, ports)
    }

    fn apply(&self, _: ConfigChange) -> BoxFuture<'_, Result<(), String>> {
        // 即使上游增加写路由，也不能绕过 ArkClash 的覆写和热切换事务。
        Box::pin(async { Err("embedded configuration is read-only".into()) })
    }
}

struct EmbeddedEngine {
    latest: Arc<ArcSwap<View>>,
    engine: Weak<Engine>,
}

impl ConfigRuntime for EmbeddedEngine {
    fn current(&self) -> RunningConfig {
        self.latest.load().controller_snapshot().0
    }

    fn listener_snapshot(&self) -> (Arc<RawConfig>, ListenerPorts) {
        let (config, ports) = self.latest.load().controller_snapshot();
        (config.raw, ports)
    }

    fn apply(&self, _: ConfigChange) -> BoxFuture<'_, Result<(), String>> {
        Box::pin(async { Err("embedded configuration is read-only".into()) })
    }

    fn update_module(
        &self,
        name: String,
        enabled: Option<bool>,
        refresh: bool,
    ) -> BoxFuture<'_, Result<ModuleSummary, (u16, String)>> {
        let engine = self.engine.clone();
        Box::pin(async move {
            let Some(engine) = engine.upgrade() else {
                return Err((503, "core is not running".into()));
            };
            engine.update_mitm_module(&name, enabled, refresh).await
        })
    }
}

/// 鉴权和公开挂载点只取自宿主，不继承订阅的 UI、DoH 或 CORS 设置。
/// Mahoro 的鉴权只覆盖它自己的路由，另行合并的路由必须独立鉴权。
pub fn standard_router(
    secret: &str,
    current: impl Fn() -> (RunningConfig, ListenerPorts) + Send + Sync + 'static,
) -> Result<Router, &'static str> {
    if secret.trim().is_empty() {
        return Err("missing controller secret");
    }
    let policy = RawConfig {
        secret: secret.to_owned(),
        ..Default::default()
    };
    Ok(Controller::new(Arc::new(Embedded(current)))
        .with_embed_mode(true)
        .router_with_config(&policy))
}

/// 内部控制器路由，在标准路由基础上把 MITM 模块启停与远程刷新委托给 Engine 事务。
pub fn engine_router(secret: &str, engine: &Arc<Engine>) -> Result<Router, &'static str> {
    if secret.trim().is_empty() {
        return Err("missing controller secret");
    }
    let policy = RawConfig {
        secret: secret.to_owned(),
        ..Default::default()
    };
    let runtime = EmbeddedEngine {
        latest: engine.snapshot_reader(),
        engine: Arc::downgrade(engine),
    };
    Ok(Controller::new(Arc::new(runtime))
        .with_embed_mode(true)
        .router_with_config(&policy))
}
