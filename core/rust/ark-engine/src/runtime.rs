use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use ark_diagnostics::Identity;
use serde::Serialize;

use crate::{Engine, Resources, Status, View, tun::Tun};

impl Status {
    pub(crate) fn started() -> Self {
        Self {
            boot_id: uuid::Uuid::new_v4().simple().to_string(),
            config_revision: 1,
            running: true,
            intent: "stopped".into(),
            forward: "stopped".into(),
            session_mode: "tun".into(),
            version: format!("mahoro-{}", mahoro_common::constant::VERSION),
            ..Self::default()
        }
    }

    fn consistent(&self) -> bool {
        match self.forward.as_str() {
            "running" | "interrupted" => {
                self.running && self.intent == "started" && self.tun_attached && self.vpn_created
            }
            "preparing" => self.running && self.intent == "started",
            "stopped" => !self.tun_attached && !self.listeners_open && !self.vpn_created,
            _ => true,
        }
    }
}

impl View {
    pub(crate) fn diagnostics(&self) -> Identity {
        Identity {
            boot_id: self.status.boot_id.as_str().into(),
            config_revision: self.status.config_revision,
            capture_logs: self.options.general.capture_logs,
            redact_logs: self.options.general.redact_logs,
            log_level: self.raw.log_level,
        }
    }

    pub(crate) fn sync_family(&self, state: &Resources) {
        self.baseline
            .sync_tun_fake_ipv6(&self.tunnel, state.tun.as_ref().map(Tun::ipv6));
    }
}

#[derive(Serialize)]
struct RuntimeEvent<'a> {
    r#type: &'static str,
    status: &'a Status,
}

#[derive(Serialize)]
struct ProfileEvent<'a> {
    r#type: &'static str,
    profile: &'a str,
}

impl Engine {
    pub(crate) fn profile_event(&self, name: &'static str, view: &View) {
        self.events.emit(&ProfileEvent {
            r#type: name,
            profile: &view.status.profile,
        });
    }

    // 所有写入在生命周期锁下完成；查询只读取一次不可变快照，不能拼接不同代次的字段。
    pub(crate) fn publish(&self, state: &mut Resources, mut next: View) -> Arc<View> {
        let previous = self.view();
        let old = &previous.status;
        let s = &mut next.status;
        s.revision = old.revision + 1;
        s.mode = next.tunnel.mode().to_string();
        s.tun_attached = state.tun.is_some();
        s.listeners_open = state.listeners.as_ref().is_some_and(|set| set.is_open());
        s.skipped_mixed_port = state
            .listeners
            .as_ref()
            .map_or(0, |set| set.skipped_mixed_port());
        s.panel_open = state.panel.is_some();
        let endpoint = if s.running {
            next.options.profile.clone_into(&mut s.profile);
            next.options
                .script
                .identity
                .clone_into(&mut s.profile_extension);
            s.standard_rules_revision = next
                .options
                .profile_rules
                .as_ref()
                .map(|r| r.revision.clone())
                .unwrap_or_default();
            next.baseline.panel(&next.options.general)
        } else {
            s.profile.clear();
            s.profile_extension.clear();
            s.standard_rules_revision.clear();
            Default::default()
        };
        s.panel_address = endpoint.address;
        s.panel_address_from_profile = endpoint.address_from_profile;
        s.panel_secret_from_profile = endpoint.secret_from_profile;
        if !s.consistent() || state.failure.is_some() {
            s.forward = "failed".into();
        }
        if s.forward == "running" {
            if s.started_at == 0 {
                s.started_at = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_millis() as i64;
                if let Some(tun) = &mut state.tun {
                    tun.monitor(&s.boot_id, s.started_at);
                }
            }
        } else {
            s.started_at = 0;
        }
        s.forward_revision = if old.revision != 0
            && s.forward == old.forward
            && s.config_revision == old.config_revision
        {
            old.forward_revision
        } else {
            s.revision
        };
        if old.forward_revision != s.forward_revision {
            previous.forward_cancel.cancel();
            next.forward_cancel = next.cancel.child_token();
        }
        previous.revision_cancel.cancel();
        next.revision_cancel = next.cancel.child_token();
        let next = Arc::new(next);
        self.latest.store(next.clone());
        self.proxies.published(&next);
        self.events.emit(&RuntimeEvent {
            r#type: "runtime",
            status: &next.status,
        });
        next
    }

    pub(crate) async fn observe(self: &Arc<Self>, state: &mut Resources, view: &View) {
        self.providers
            .reset(
                ark_providers::Identity {
                    boot_id: view.status.boot_id.clone(),
                    config_revision: view.status.config_revision,
                    profile: view.options.profile.clone(),
                    home_dir: view.options.home_dir.clone(),
                },
                view.tunnel.clone(),
            )
            .await;
        let latest = self.snapshot_reader();
        let engine = Arc::downgrade(self);
        let revision = view.status.config_revision;
        state.routes = Some(self.proxies.watch(
            view,
            move || latest.load_full(),
            self.commands.clone(),
            move |providers| {
                let engine = engine.clone();
                async move {
                    let Some(engine) = engine.upgrade() else {
                        return;
                    };
                    let before = engine.view();
                    if before.status.config_revision != revision {
                        return;
                    }
                    before.revision_cancel.cancel();
                    let mut state = engine.lifecycle.lock().await;
                    let view = engine.view();
                    if !view.status.running || view.status.config_revision != revision {
                        return;
                    }
                    let next = engine.publish(&mut state, (*view).clone());
                    if providers {
                        engine.profile_event("providers", &next);
                    }
                }
            },
        ));
    }
}
