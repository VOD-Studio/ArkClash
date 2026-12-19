// 日志页的结构化记录仍可含代理名称和规则正文。系统日志只使用固定文案，连入队都不复制原文。
struct PublicLog {
    template: &'static str,
    message: &'static str,
}

fn public_log(
    template: &'static str,
    payload: &str,
    routes_enabled: impl FnOnce() -> bool,
) -> Option<PublicLog> {
    let (template, message) = match template {
        "[ArkClash] core started" | "[ArkClash] external controller port unavailable" => {
            (template, template)
        }
        "[ArkClash] reloaded profile %s" | "[ArkClash] reloaded profile {}" => (
            "[ArkClash] reloaded profile %s",
            "[ArkClash] profile reloaded",
        ),
        "[ArkClash] core stopped with pending VPN resources: %s"
        | "[ArkClash] core stopped with pending VPN resources: {}" => (
            "[ArkClash] core stopped with pending VPN resources: %s",
            "[ArkClash] core stopped with pending VPN resources",
        ),
        "[{}] {} --> {} match {} using {}" | "[{}] {} --> {} using {}" => {
            if !routes_enabled() {
                return None;
            }
            let direct = payload.ends_with(" using DIRECT");
            let message = match (
                payload.starts_with("[TCP] "),
                payload.starts_with("[UDP] "),
                direct,
            ) {
                (true, _, true) => "[TCP] connection established using DIRECT",
                (true, _, false) => "[TCP] connection established using selected route",
                (_, true, true) => "[UDP] connection established using DIRECT",
                (_, true, false) => "[UDP] connection established using selected route",
                _ => return None,
            };
            ("[%s] %s --> %s using %s", message)
        }
        _ => return None,
    };
    Some(PublicLog { template, message })
}

#[cfg(target_env = "ohos")]
use ark_diagnostics::logs::{LogLevel, Registration};
#[cfg(target_env = "ohos")]
use tokio::runtime::Runtime;

#[cfg(target_env = "ohos")]
pub(super) struct Sink {
    registration: Registration,
    worker: tokio::task::JoinHandle<()>,
}

#[cfg(target_env = "ohos")]
impl Sink {
    pub fn start(runtime: &Runtime) -> Self {
        use ark_platform::{HilogLevel, write_hilog};
        let (tx, mut rx) = tokio::sync::mpsc::channel(64);
        let registration = Registration::new(
            LogLevel::Info,
            std::sync::Arc::new(move |record| {
                if let Some(item) =
                    public_log(record.template, record.message, crate::host::routes_enabled)
                {
                    let _ = tx.try_send((record.level, item));
                }
            }),
        );
        let worker = runtime.spawn(async move {
            while let Some((level, item)) = rx.recv().await {
                let level = match level {
                    LogLevel::Info => HilogLevel::Info,
                    LogLevel::Warning => HilogLevel::Warning,
                    LogLevel::Error => HilogLevel::Error,
                    LogLevel::Debug | LogLevel::Silent => continue,
                };
                write_hilog(level, item.template, true, || Some(item.message.to_owned()));
            }
        });
        Self {
            registration,
            worker,
        }
    }

    pub fn finish(self, runtime: &Runtime) {
        drop(self.registration);
        let _ = runtime.block_on(self.worker);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn route_privacy_does_not_depend_on_the_diagnostic_redaction_setting() {
        let template = "[{}] {} --> {} match {} using {}";
        let payload = "[TCP] 192.0.2.1 --> private.invalid match Domain(secret) using private-node";
        assert!(public_log(template, payload, || false).is_none());
        assert!(public_log("{}", payload, || true).is_none());
        let output = public_log(template, payload, || true).unwrap();
        assert_eq!(
            output.message,
            "[TCP] connection established using selected route"
        );
        assert!(!output.template.contains("private"));
        let stopped = public_log(
            "[ArkClash] core stopped with pending VPN resources: %s",
            payload,
            || false,
        )
        .unwrap();
        assert!(!stopped.message.contains("private"));
    }
}
