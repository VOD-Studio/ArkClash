use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::time::Duration;

use ark_diagnostics::events::{EventFields, EventLog};
use ark_diagnostics::logs::{LogCapture, LogLevel};
use mahoro_core::logging::emit_log;
use serde_json::{Value, json};

// Mahoro 的进程级观察者也能看到同一测试进程中规则拨号产生的警告。
static LOGS: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

fn lines(home: &Path) -> Vec<Value> {
    fs::read_to_string(home.join("logs/core.jsonl"))
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect()
}

#[tokio::test]
async fn lifecycle_records_mask_credentials_keep_local_context_and_rotate() {
    let dir = tempfile::tempdir().unwrap();
    let home = dir.path();
    let events = EventLog::new();
    events
        .record(LogLevel::Info, "before_bind", EventFields::default())
        .await;
    events.bind(home, "run-1").await;
    events.record(LogLevel::Error, "core_start_failed", EventFields {
        duration: Duration::from_millis(1500),
        message: format!("parse {}/profiles/test.yaml: fetch https://sub.test/path via 192.0.2.1:443 password=material", home.display()),
        values: BTreeMap::from([
            ("stage", json!("parse_config")), ("count", json!(3)), ("profile", json!(true)),
            ("float", json!(1.25)), ("nested", json!({"x":1})), ("controllerSecret", json!("material")),
        ]),
    }).await;
    events.bind(home, "run-2").await;
    events
        .record(
            LogLevel::Info,
            "core_started",
            EventFields {
                duration: Duration::from_micros(1),
                ..EventFields::default()
            },
        )
        .await;
    let rows = lines(home);
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0]["src"], "core");
    assert_eq!(rows[0]["lv"], "error");
    assert_eq!(rows[0]["pid"], std::process::id());
    assert_eq!(rows[0]["ev"], "core_start_failed");
    assert_eq!(rows[0]["run"], "run-1");
    assert_eq!(rows[0]["ms"], 1500);
    let msg = rows[0]["msg"].as_str().unwrap();
    assert!(msg.contains("~/profiles/test.yaml"));
    assert!(msg.contains("https://sub.test/path"));
    assert!(msg.contains("192.0.2.1:443"));
    assert!(!rows[0].to_string().contains("material"));
    assert_eq!(
        rows[0]["kv"],
        json!({"stage":"parse_config","count":3,"profile":true})
    );
    assert_eq!(rows[1]["run"], "run-2");
    assert_eq!(rows[1]["ms"], 0);
    assert!(rows[1].get("kv").is_none());
    assert!(rows[1].get("msg").is_none());

    for _ in 0..350 {
        events
            .record(
                LogLevel::Info,
                "core_stage",
                EventFields {
                    values: BTreeMap::from([("stage", Value::from("x".repeat(200)))]),
                    ..EventFields::default()
                },
            )
            .await;
    }
    let rotated = fs::metadata(home.join("logs/core.jsonl.1")).unwrap();
    assert!(rotated.len() >= 65536);
    assert_eq!(rotated.permissions().mode() & 0o777, 0o600);
    assert!(fs::metadata(home.join("logs/core.jsonl")).unwrap().len() < 65536);
    let current = lines(home);
    assert_eq!(
        current.last().unwrap()["kv"]["stage"],
        format!("{}…", "x".repeat(120))
    );
    events.bind("", "").await;
    events
        .record(LogLevel::Info, "after_unbind", EventFields::default())
        .await;
    assert_eq!(lines(home).len(), current.len());
}

#[tokio::test]
async fn warning_window_and_continuous_capture_do_not_overwrite_each_other() {
    let _serial = LOGS.lock().await;
    let dir = tempfile::tempdir().unwrap();
    let events = EventLog::new();
    events.bind(dir.path(), "run").await;
    let window = events.capture_warnings("core_start_log");
    emit_log(LogLevel::Info, "{}", "ignored");
    emit_log(LogLevel::Warning, "{}", "first password=material");
    let capture = LogCapture::default();
    capture.configure("boot", true, true);
    for _ in 0..40 {
        emit_log(
            LogLevel::Warning,
            "{}",
            "fetch https://sub.test/path token=material",
        );
    }
    window.finish().await;
    emit_log(LogLevel::Error, "{}", "after window");
    capture.flush().await;
    assert_eq!(capture.len(), 1);
    let rows = lines(dir.path());
    assert_eq!(rows.len(), 32);
    assert!(rows[0]["msg"].as_str().unwrap().contains("first"));
    for row in &rows {
        assert_eq!(row["lv"], "warning");
        assert_eq!(row["ev"], "core_start_log");
        assert!(!row["msg"].as_str().unwrap().contains("material"));
    }
    assert!(rows[1]["msg"].as_str().unwrap().contains("sub.test/path"));
}

#[tokio::test]
async fn crash_archives_truncate_payload_and_prune_old_files() {
    let dir = tempfile::tempdir().unwrap();
    let logs = dir.path().join("logs");
    let path = logs.join("core-crash.txt");
    let events = EventLog::new();
    events.bind(dir.path(), "first").await;
    for ms in 1_000_000_000_000_u64..1_000_000_000_003 {
        let fixture = logs.join(format!("core-crash-{ms}.txt"));
        fs::write(&fixture, b"old").unwrap();
    }
    drop(events);
    let mut crash = b"panic: fixture\n".to_vec();
    crash.resize(300 * 1024, b'x');
    fs::write(&path, crash).unwrap();
    let next = EventLog::new();
    next.bind(dir.path(), "third").await;
    let mut archives = fs::read_dir(&logs)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|p| p != &path && p.extension().is_some_and(|ext| ext == "txt"))
        .collect::<Vec<_>>();
    archives.sort();
    assert_eq!(archives.len(), 3);
    assert!(!logs.join("core-crash-1000000000000.txt").exists());
    let archived = archives.last().unwrap();
    assert_eq!(archived.metadata().unwrap().len(), 256 * 1024);
    assert!(fs::read(archived).unwrap().starts_with(b"panic: fixture\n"));
    assert_eq!(path.metadata().unwrap().len(), 0);
}
