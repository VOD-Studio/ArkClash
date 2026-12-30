use std::fs;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixDatagram;
use std::sync::{Barrier, mpsc};
use std::thread;
use std::time::Duration;

use parking_lot::{Mutex, MutexGuard};
use serde_json::Value;
use tokio::runtime::Builder;
use tokio_tungstenite::tungstenite::{client, client::IntoClientRequest};

use super::*;

const BOUND: Duration = Duration::from_secs(3);
static SERIAL: Mutex<()> = Mutex::new(());

fn take(ptr: *mut c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: 仅接收真实 ABI 返回的字符串，模仿 NAPI 先复制再释放一次。
    let copy = unsafe {
        let copy = CStr::from_ptr(ptr).to_owned();
        ArkClashFree(ptr);
        copy
    };
    Some(copy.into_string().unwrap())
}

fn json_result(ptr: *mut c_char) -> Value {
    serde_json::from_str(&take(ptr).unwrap()).unwrap()
}

fn status() -> Value {
    json_result(ArkClashRuntimeStatus())
}

struct Core {
    home: tempfile::TempDir,
    options: CString,
    _serial: MutexGuard<'static, ()>,
}

impl Core {
    fn new() -> Self {
        let serial = SERIAL.lock();
        let home = tempfile::tempdir().unwrap();
        fs::create_dir(home.path().join("profiles")).unwrap();
        let options = CString::new(
            json!({
                "homeDir": home.path(), "controller": "127.0.0.1:0", "secret": "abi-test",
                "mode": "rule", "profile": "", "configPath": "", "trace": "abi"
            })
            .to_string(),
        )
        .unwrap();
        Self {
            home,
            options,
            _serial: serial,
        }
    }

    fn start(&self) -> Option<String> {
        // SAFETY: options 在整个调用期间由 Core 持有。
        take(unsafe { ArkClashStart(self.options.as_ptr()) })
    }

    fn profile(&self) -> CString {
        let path = self.home.path().join("profiles/p.yaml");
        fs::write(&path, "mode: rule\nrules: ['MATCH,DIRECT']\n").unwrap();
        CString::new(path.to_str().unwrap()).unwrap()
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        // SAFETY: 空指针只撤销注册，不交付任何回调。
        unsafe { ArkClashSetCommandHandler(None) };
        drop(take(ArkClashStop()));
    }
}

#[test]
fn invalid_native_inputs_and_failed_start_allow_host_cleanup_and_restart() {
    let core = Core::new();
    let invalid = CString::new(vec![0xff]).unwrap();
    // SAFETY: 不提供野指针；NULL、非法 UTF-8 和错误 JSON 都必须在边界拒绝。
    unsafe {
        ArkClashFree(ptr::null_mut());
        for raw in [
            ptr::null(),
            c"{".as_ptr(),
            invalid.as_ptr(),
            c"{\"trafficAppAttribution\":\"private-value\"}".as_ptr(),
        ] {
            let error = take(ArkClashStart(raw)).unwrap();
            assert!(!error.is_empty() && !error.contains("private-value"));
            assert_eq!(take(ArkClashRunningProfile()).unwrap(), "");
        }
        let failed = CString::new(
            json!({
                "homeDir": core.home.path(), "controller": "127.0.0.1:0", "secret": "",
            })
            .to_string(),
        )
        .unwrap();
        assert!(take(ArkClashStart(failed.as_ptr())).is_some());
        assert_eq!(take(ArkClashDetachTun()), None);
        assert_eq!(
            take(ArkClashUpdateVpnState(
                c"started".as_ptr(),
                c"interrupted".as_ptr(),
                0
            ))
            .as_deref(),
            Some("vpn_resources_inconsistent")
        );
        assert_eq!(status()["forward"], "failed");
        assert_eq!(
            take(ArkClashUpdateVpnState(
                c"stopped".as_ptr(),
                c"stopped".as_ptr(),
                0
            )),
            None
        );
        assert_eq!(take(ArkClashStop()), None);
        assert_eq!(status()["running"], false);
        assert!(json_result(ArkClashFetch(c"{".as_ptr()))["error"].is_string());
        assert_eq!(
            json_result(ArkClashFetch(c"{}".as_ptr()))["error"],
            "core is not running"
        );
        assert_eq!(
            json_result(ArkClashPrefetch(c"".as_ptr()))["error"],
            "core is not running"
        );
    }
    assert_eq!(core.start(), None);
    assert_eq!(status()["running"], true);
}

#[test]
fn detached_boot_reload_identity_and_cleanup_match_the_arkts_contract() {
    let core = Core::new();
    assert_eq!(core.start(), None);
    let first = status();
    assert_eq!(first["running"], true);
    assert_eq!(first["forward"], "stopped");
    assert_eq!(first["tunAttached"], false);
    assert_eq!(first["listenersOpen"], false);
    assert_eq!(first["version"], take(ArkClashVersion()).unwrap());
    assert!(!first["bootId"].as_str().unwrap().is_empty());
    let path = core.profile();
    let (tun, peer) = UnixDatagram::pair().unwrap();
    // SAFETY: 所有字符串及原始 fd 在调用期间有效；NULL 表示跳过配置身份检查。
    unsafe {
        assert_eq!(
            json_result(ArkClashPrefetch(path.as_ptr())),
            json!({"downloaded": 0})
        );
        assert_eq!(
            take(ArkClashReload(path.as_ptr(), c"p".as_ptr(), c"".as_ptr())),
            None
        );
        let loaded = status();
        assert_eq!(loaded["bootId"], first["bootId"]);
        assert_ne!(loaded["configRevision"], first["configRevision"]);
        assert_eq!(take(ArkClashRunningProfile()).unwrap(), "p");
        assert!(take(ArkClashReload(c"".as_ptr(), c"".as_ptr(), c"".as_ptr())).is_some());
        assert_eq!(take(ArkClashRunningProfile()).unwrap(), "p");
        let options = c"{\"stack\":\"mixed\",\"mtu\":1500,\"ipv6\":false,\"dnsHijacking\":true,\"congestionController\":\"cubic\"}";
        let boot = CString::new(loaded["bootId"].as_str().unwrap()).unwrap();
        let revision = loaded["configRevision"].as_u64().unwrap();
        for (id, profile, rev) in [
            (c"stale", c"p", revision),
            (&*boot, c"other", revision),
            (&*boot, c"p", revision - 1),
            (&*boot, c"p", revision + 1),
        ] {
            let error = ArkClashAttachTun(
                tun.as_raw_fd(),
                options.as_ptr(),
                id.as_ptr(),
                profile.as_ptr(),
                rev,
            );
            assert_eq!(take(error).as_deref(), Some("stale_attach_identity"));
            assert_eq!(status()["tunAttached"], false);
        }
        peer.send(b"x").unwrap();
        assert_eq!(tun.recv(&mut [0; 1]).unwrap(), 1);
        assert_eq!(
            take(ArkClashUpdateVpnState(
                c"started".as_ptr(),
                c"preparing".as_ptr(),
                1
            )),
            None
        );
        assert_eq!(status()["vpnCreated"], true);
        #[cfg(target_os = "linux")]
        {
            let attached = ArkClashAttachTun(
                tun.as_raw_fd(),
                options.as_ptr(),
                boot.as_ptr(),
                c"p".as_ptr(),
                loaded["configRevision"].as_u64().unwrap(),
            );
            assert_eq!(take(attached), None);
            assert_eq!(
                take(ArkClashUpdateVpnState(
                    c"started".as_ptr(),
                    c"running".as_ptr(),
                    1
                )),
                None
            );
            let forwarding = status();
            assert_eq!(forwarding["tunAttached"], true);
            assert_eq!(forwarding["forward"], "running");
            assert!(forwarding["startedAt"].as_i64().unwrap() > 0);
            let stale = ArkClashAttachTun(
                tun.as_raw_fd(),
                options.as_ptr(),
                boot.as_ptr(),
                c"p".as_ptr(),
                revision - 1,
            );
            assert_eq!(take(stale).as_deref(), Some("stale_attach_identity"));
            assert_eq!(status()["startedAt"], forwarding["startedAt"]);
            assert_eq!(status()["forward"], "running");
        }
        assert_eq!(take(ArkClashDetachTun()), None);
        assert_eq!(status()["tunAttached"], false);
        peer.send(b"y").unwrap();
        let mut byte = [0];
        assert_eq!(tun.recv(&mut byte).unwrap(), 1);
        assert_eq!(byte, *b"y");
        assert_eq!(
            take(ArkClashUpdateVpnState(
                c"stopped".as_ptr(),
                c"stopped".as_ptr(),
                0
            )),
            None
        );
        assert_eq!(
            take(ArkClashReload(c"".as_ptr(), c"".as_ptr(), ptr::null())),
            None
        );
    }
    assert_eq!(take(ArkClashRunningProfile()).unwrap(), "");
    assert_eq!(ArkClashReclaimMemory(0), 1);
    assert_eq!(ArkClashReclaimMemory(0), 0);
    assert_eq!(ArkClashReclaimMemory(1), 1);
    assert_eq!(ArkClashReclaimMemory(1), 0);
    assert_eq!(ArkClashReclaimMemory(2), 1);
    assert_eq!(ArkClashReclaimMemory(1), 0);
    assert_eq!(ArkClashReclaimMemory(2), 0);
    assert_eq!(take(ArkClashStop()), None);
    assert_eq!(ArkClashReclaimMemory(2), 0);
    let final_status = status();
    for key in ["running", "tunAttached", "listenersOpen", "vpnCreated"] {
        assert_eq!(final_status[key], false);
    }
    assert_eq!(core.start(), None);
    assert_ne!(status()["bootId"], first["bootId"]);
}

static PENDING: Mutex<Option<mpsc::Sender<i64>>> = Mutex::new(None);

unsafe extern "C" fn command(id: i64, name: *const c_char, body: *const c_char) {
    // SAFETY: 只在回调期间借用收到的字符串；回复引用固定字面量。
    unsafe {
        let name = CStr::from_ptr(name);
        let body = CStr::from_ptr(body);
        if name != c"vpn/disconnect" {
            ArkClashReply(id, 400, c"{}".as_ptr());
        } else if body == c"{\"immediate\":true}" {
            ArkClashReply(id, 202, c"{\"accepted\":true}".as_ptr());
        } else if body == c"{}"
            && let Some(sender) = PENDING.lock().take()
        {
            let _ = sender.send(id);
        }
    }
}

fn connect() -> TcpStream {
    let socket = TcpStream::connect_timeout(&host::local_addr(), BOUND).unwrap();
    socket.set_read_timeout(Some(BOUND)).unwrap();
    socket.set_write_timeout(Some(BOUND)).unwrap();
    socket
}

fn post(body: &str) -> TcpStream {
    let mut request = connect();
    write!(request, "POST /arkclash/vpn/disconnect HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer abi-test\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}", body.len()).unwrap();
    request
}

fn pending() -> (TcpStream, i64) {
    let (tx, rx) = mpsc::channel();
    *PENDING.lock() = Some(tx);
    let request = post("{}");
    (request, rx.recv_timeout(BOUND).unwrap())
}

fn response(mut socket: TcpStream) -> String {
    let mut response = String::new();
    socket.read_to_string(&mut response).unwrap();
    response
}

#[test]
fn controller_callback_survives_boot_but_stale_replies_and_sockets_do_not() {
    let core = Core::new();
    // SAFETY: command 是常驻函数，回调中不保留收到的指针。
    unsafe { ArkClashSetCommandHandler(Some(command)) };
    assert_eq!(core.start(), None);
    let immediate = response(post(r#"{"immediate":true}"#));
    assert!(immediate.starts_with("HTTP/1.1 202 "));
    assert!(immediate.contains(r#"{"accepted":true}"#));
    let mut request = format!("ws://{}/arkclash/events", host::local_addr())
        .into_client_request()
        .unwrap();
    request
        .headers_mut()
        .insert("Authorization", "Bearer abi-test".parse().unwrap());
    let (mut events, _) = client(request, connect()).unwrap();
    let event = c" {\"type\":\"profiles-updated\"} ";
    // SAFETY: 发布过程中事件字面量始终有效。
    unsafe { ArkClashEmit(event.as_ptr()) };
    assert_eq!(
        events.read().unwrap().to_text().unwrap(),
        event.to_str().unwrap()
    );
    let (mut old, old_id) = pending();
    assert_eq!(take(ArkClashStop()), None);
    assert_eq!(events.get_mut().read(&mut [0; 1]).unwrap(), 0);
    std::io::copy(&mut old, &mut std::io::sink()).unwrap();
    assert_eq!(core.start(), None);
    let (new, id) = pending();
    assert_ne!(old_id, id);
    // SAFETY: 宿主回复串均为静态字面量。重复和迟到的回复均不得影响当前请求。
    unsafe {
        ArkClashReply(old_id, 403, c"{}".as_ptr());
        ArkClashReply(id, 200, c"{\"current\":true}".as_ptr());
        ArkClashReply(id, 409, c"{}".as_ptr());
        ArkClashSetCommandHandler(None);
    }
    let answered = response(new);
    assert!(answered.starts_with("HTTP/1.1 200 "));
    assert!(answered.contains(r#"{"current":true}"#));
    assert!(response(post("{}")).starts_with("HTTP/1.1 503 "));
}

#[test]
fn concurrent_start_and_stop_cancel_a_real_inflight_fetch_before_rebinding() {
    let core = Core::new();
    let options = &core.options;
    let barrier = Barrier::new(2);
    let compete = || {
        barrier.wait();
        // SAFETY: 线程仅共享读取，作用域结束前 options 一直有效。
        take(unsafe { ArkClashStart(options.as_ptr()) })
    };
    thread::scope(|scope| {
        let other = scope.spawn(compete);
        let mut results = [compete(), other.join().unwrap()];
        results.sort();
        assert_eq!(results, [None, Some("core is already running".into())]);
    });
    let path = core.profile();
    // SAFETY: 本次热切换期间路径和编号均有效。
    let loaded = unsafe { ArkClashReload(path.as_ptr(), c"p".as_ptr(), ptr::null()) };
    assert_eq!(take(loaded), None);
    let runtime = Builder::new_current_thread().enable_all().build().unwrap();
    let listener = runtime
        .block_on(tokio::net::TcpListener::bind("127.0.0.1:0"))
        .unwrap();
    let target = core.home.path().join("profiles/incoming.yaml");
    let request = CString::new(
        json!({
            "url": format!("http://{}/test", listener.local_addr().unwrap()), "path": target,
        })
        .to_string(),
    )
    .unwrap();
    let fetch = thread::spawn(move || {
        // SAFETY: 工作线程拥有请求，阻塞到 ABI 返回后才释放。
        json_result(unsafe { ArkClashFetch(request.as_ptr()) })
    });
    let (upstream, _) = runtime.block_on(async {
        tokio::time::timeout(BOUND, listener.accept())
            .await
            .unwrap()
            .unwrap()
    });
    thread::scope(|scope| {
        let other = scope.spawn(|| take(ArkClashStop()));
        assert_eq!(take(ArkClashStop()), None);
        assert_eq!(other.join().unwrap(), None);
    });
    assert_eq!(fetch.join().unwrap()["error"], "canceled");
    drop(upstream);
    assert!(!target.exists());
    assert_eq!(core.start(), None);
    assert_eq!(take(ArkClashRunningProfile()).unwrap(), "");
}

#[test]
fn panic_is_contained_at_the_abi_and_each_boot_archives_its_own_incident() {
    let core = Core::new();
    assert_eq!(core.start(), None);
    let logs = core.home.path().join("logs");
    let path = logs.join("core-crash.txt");
    // 在异步上下文重入同步 ABI 会触发 Tokio 的嵌套 block_on panic，无需测试专用导出或故障开关。
    let current = Builder::new_current_thread().build().unwrap();
    let rejected = current.block_on(async { take(ArkClashDetachTun()) });
    assert_eq!(rejected.as_deref(), Some("core_panic"));
    let report = fs::read_to_string(&path).unwrap();
    assert!(report.starts_with("panic: Rust thread "));
    assert!(report.contains(" at "));
    assert_eq!(take(ArkClashDetachTun()), None);
    assert_eq!(take(ArkClashStop()), None);
    assert_eq!(core.start(), None);
    let archive = fs::read_dir(&logs)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .find(|file| file != &path && file.extension().is_some_and(|ext| ext == "txt"))
        .unwrap();
    assert_eq!(fs::read_to_string(&archive).unwrap(), report);
    assert_eq!(fs::metadata(&path).unwrap().len(), 0);
    let crashed = thread::Builder::new()
        .name("private-thread".into())
        .spawn(|| panic!("private-payload"))
        .unwrap();
    assert!(crashed.join().is_err());
    let next = fs::read_to_string(&path).unwrap();
    assert!(next.starts_with("panic: Rust thread "));
    assert!(!next.contains("private-"));
}
