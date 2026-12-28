use std::sync::Arc;
use std::time::Instant;

use ark_config::panel::PanelEndpoint;
use ark_diagnostics::events::EventFields;
use mahoro_common::constant::LogLevel;
use mahoro_core::logging::emit_log;
use mahoro_inbound::embed::Listeners;

use crate::{
    Engine, Resources, View,
    controller::Panel,
    engine::record,
    tun::{Tun, TunNetworkOptions},
};

impl Resources {
    pub(crate) fn check(&self) -> Result<(), String> {
        match &self.failure {
            Some(error) => Err(error.clone()),
            None => Ok(()),
        }
    }

    pub(crate) async fn pause(&mut self, view: &View) {
        let pause = self
            .pause
            .get_or_insert_with(|| view.tunnel.suspend_forwarding());
        pause.wait().await;
    }

    pub(crate) async fn close_listeners(&mut self) {
        if let Some(listeners) = self.listeners.take()
            && listeners.close().await.is_err()
        {
            self.failure
                .get_or_insert_with(|| "listener cleanup failed".into());
        }
    }

    pub(crate) async fn close_tun(&mut self, view: &View) {
        self.tun_pool.store(None);
        if let Some(tun) = self.tun.take()
            && let Err(error) = tun.close().await
        {
            self.failure.get_or_insert(error);
        }
        view.sync_family(self);
        view.tunnel.resolver().reset_connections();
    }

    pub(crate) fn resume(&mut self) {
        if self.failure.is_none() && self.tun.is_some() {
            self.pause.take();
        } else if let Some(pause) = &self.pause {
            pause.allow_internal();
        }
    }
}

impl Engine {
    pub(crate) async fn bind_listeners(
        &self,
        view: &View,
        require_mixed: bool,
    ) -> Result<Listeners, &'static str> {
        let opts = &view.options;
        let dns =
            !opts.profile.is_empty() && opts.dns.is_enabled() && opts.dns.entries.listen.is_some();
        let listeners = Listeners::bind(
            &view.raw,
            &opts.home_dir,
            self.current(),
            require_mixed,
            dns,
        )
        .await
        .map_err(|_| "profile_settings_listen_failed")?;
        for (skipped, event) in [
            (listeners.skipped_dns(), "dns_listen_skipped"),
            (listeners.skipped_mixed_port() != 0, "mixed_port_skipped"),
        ] {
            if skipped {
                self.log
                    .record(LogLevel::Warning, event, EventFields::default())
                    .await;
            }
        }
        Ok(listeners)
    }

    pub(crate) async fn panel(
        self: &Arc<Self>,
        state: &mut Resources,
        endpoint: PanelEndpoint,
    ) -> Result<(), &'static str> {
        if let Some(panel) = &mut state.panel
            && panel.endpoint.address == endpoint.address
            && panel.endpoint.secret == endpoint.secret
        {
            panel.endpoint = endpoint;
            return Ok(());
        }
        if let Some(old) = state.panel.take() {
            old.close()
                .await
                .map_err(|_| "general_settings_controller_busy")?;
        }
        if !endpoint.address.is_empty() {
            state.panel = Some(Panel::bind(endpoint, Arc::downgrade(self)).await?);
        }
        Ok(())
    }

    pub(crate) async fn refresh_panel(self: &Arc<Self>, state: &mut Resources, view: &View) {
        if self
            .panel(state, view.baseline.panel(&view.options.general))
            .await
            .is_err()
        {
            const BUSY: &str = "[ArkClash] external controller port unavailable";
            emit_log(LogLevel::Warning, BUSY, BUSY);
        }
    }

    pub async fn update_vpn_state(
        &self,
        intent: &str,
        forward: &str,
        vpn_created: bool,
    ) -> Result<(), String> {
        if !matches!(intent, "started" | "stopped") {
            return Err("invalid_vpn_intent".into());
        }
        if !matches!(
            forward,
            "stopped" | "preparing" | "running" | "paused" | "interrupted" | "failed"
        ) {
            return Err("invalid_vpn_forward".into());
        }
        let mut state = self.lifecycle.lock().await;
        let mut view = (*self.view()).clone();
        intent.clone_into(&mut view.status.intent);
        forward.clone_into(&mut view.status.forward);
        view.status.vpn_created = vpn_created;
        if self.publish(&mut state, view).status.forward != forward {
            return Err("vpn_resources_inconsistent".into());
        }
        Ok(())
    }

    pub async fn attach_tun(
        &self,
        fd: i32,
        network: TunNetworkOptions,
        boot_id: &str,
        profile: &str,
        revision: u64,
    ) -> Result<(), String> {
        let start = Instant::now();
        let result = self.attach(fd, network, boot_id, profile, revision).await;
        record(
            &self.log,
            start,
            "tun_attached",
            "tun_attach_failed",
            result.as_ref().err(),
        )
        .await;
        result
    }

    async fn attach(
        &self,
        fd: i32,
        network: TunNetworkOptions,
        boot_id: &str,
        profile: &str,
        revision: u64,
    ) -> Result<(), String> {
        let mut state = self.lifecycle.lock().await;
        let view = self.view();
        if !view.status.running {
            return Err("core is not running".into());
        }
        if boot_id != view.status.boot_id
            || profile != view.status.profile
            || revision != view.status.config_revision
        {
            return Err("stale_attach_identity".into());
        }
        if profile.is_empty() || view.options.config_path.as_os_str().is_empty() {
            return Err("no profile is loaded".into());
        }
        if fd <= 0 {
            return Err("invalid tun fd".into());
        }
        state.check()?;
        if state.tun.is_some() {
            return Ok(());
        }
        let result = async {
            let tun = Tun::attach(fd, network, self.current(), self.commands.clone()).await?;
            state.tun_pool.store(Some(Arc::new(tun.buffer_pool())));
            state.tun = Some(tun);
            view.sync_family(&state);
            state.listeners = Some(self.bind_listeners(&view, false).await?);
            Ok::<_, String>(())
        }
        .await;
        if result.is_err() && state.tun.is_some() {
            state.close_tun(&view).await;
        }
        self.publish(&mut state, (*view).clone());
        state.resume();
        state.check().and(result)
    }

    pub async fn detach_tun(&self) -> Result<(), String> {
        let start = Instant::now();
        let result = {
            let mut state = self.lifecycle.lock().await;
            let view = self.view();
            state.pause(&view).await;
            state.close_listeners().await;
            state.close_tun(&view).await;
            self.usage.flush();
            self.publish(&mut state, (*view).clone());
            state.resume();
            state.check()
        };
        record(
            &self.log,
            start,
            "tun_detached",
            "tun_detach_failed",
            result.as_ref().err(),
        )
        .await;
        result
    }

    pub async fn stop(self: &Arc<Self>) -> Result<(), String> {
        let start = Instant::now();
        self.shutdown.cancel();
        self.commands.shutdown();
        let mut state = self.lifecycle.lock().await;
        let mut view = (*self.view()).clone();
        if !view.status.running {
            return state.check();
        }
        view.cancel.cancel();
        self.geo.close();
        let providers = self.providers.close();
        state.pause(&view).await;
        state.mitm.shutdown(&view.tunnel);
        if self
            .panel(&mut state, PanelEndpoint::default())
            .await
            .is_err()
        {
            state
                .failure
                .get_or_insert_with(|| "controller cleanup failed".into());
        }
        state.close_listeners().await;
        state.close_tun(&view).await;
        let traffic = state.traffic.take();
        let routes = state.routes.take();
        view.tunnel.stats().close_all();
        view.tunnel.stop_provider_updates();
        let retired = self.diagnostics.stop();
        let flush = self.usage.stop();
        view.status.running = false;
        view.status.intent = "stopped".into();
        view.status.forward = "stopped".into();
        let stopped = self.publish(&mut state, view);
        let result = state.check();
        drop(state);
        // Geo 提交回调、自动选路和最后一批用量写盘都可能等待旧请求释放资源。
        let (_, _, _, _, _, saved, _) = tokio::join!(
            providers,
            stopped.tunnel.shutdown_providers(),
            self.geo.wait(),
            retired.wait(),
            self.events.shutdown(),
            flush,
            async {
                if let Some(task) = traffic {
                    let _ = task.await;
                }
                if let Some(task) = routes {
                    let _ = task.await;
                }
            }
        );
        let result = result.and(saved.map_err(|_| "usage_io".to_owned()));
        if let Err(e) = &result {
            emit_log(
                LogLevel::Warning,
                "[ArkClash] core stopped with pending VPN resources: %s",
                &format!("[ArkClash] core stopped with pending VPN resources: {e}"),
            );
        }
        record(
            &self.log,
            start,
            "core_stopped",
            "core_stop_failed",
            result.as_ref().err(),
        )
        .await;
        result
    }
}
