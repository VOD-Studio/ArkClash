//! 与 core/arkclash.h 共用 ABI。所有非空返回串均归调用方，且只可用 ArkClashFree 释放。

mod bridge;
#[cfg(any(target_env = "ohos", test))]
mod hilog;
mod host;
mod memory;

use std::ffi::{CStr, CString, c_char, c_int, c_longlong, c_ulonglong};
use std::panic::{self, AssertUnwindSafe, UnwindSafe};
use std::ptr;
use std::sync::LazyLock;

use ark_config::options::StartOptions;
use ark_engine::TunNetworkOptions;
use serde_json::json;

pub use bridge::CommandHandler;

// SAFETY: 只读版本前缀没有导出符号或重定位；打包脚本按独立节识别内核，不能被链接器回收。
#[cfg_attr(target_env = "ohos", unsafe(link_section = ".arkclash.mahoro"))]
#[used]
static PREFIX: [u8; 7] = *b"mahoro-";

static VERSION: LazyLock<CString> = LazyLock::new(|| {
    let version = mahoro_common::constant::VERSION.as_bytes();
    let mut bytes = Vec::with_capacity(PREFIX.len() + version.len() + 1);
    bytes.extend_from_slice(std::hint::black_box(&PREFIX));
    bytes.extend_from_slice(version);
    CString::new(bytes).unwrap()
});

fn guarded<T>(work: impl FnOnce() -> T + UnwindSafe, fallback: impl FnOnce() -> T) -> T {
    match panic::catch_unwind(work) {
        Ok(result) => result,
        Err(payload) => {
            // panic_any 的自定义载荷在析构时也可能 panic，不能把第二次展开带出 C ABI。
            if let Err(second) = panic::catch_unwind(AssertUnwindSafe(|| drop(payload))) {
                std::mem::forget(second);
            }
            fallback()
        }
    }
}

fn operation(work: impl FnOnce() -> Result<(), String> + UnwindSafe) -> *mut c_char {
    guarded(
        || match work() {
            Ok(()) => ptr::null_mut(),
            Err(error) => CString::new(error)
                .ok()
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| c"core_error".to_owned())
                .into_raw(),
        },
        || c"core_panic".to_owned().into_raw(),
    )
}

fn result_string(
    fallback: &'static CStr,
    work: impl FnOnce() -> String + UnwindSafe,
) -> *mut c_char {
    guarded(
        || {
            CString::new(work())
                .unwrap_or_else(|_| fallback.to_owned())
                .into_raw()
        },
        || fallback.to_owned().into_raw(),
    )
}

unsafe fn text<'a>(ptr: *const c_char) -> Result<&'a str, &'static str> {
    if ptr.is_null() {
        return Err("null_argument");
    }
    // SAFETY: 各入口保证原串在本次同步调用期间有效，借用不交给后台任务。
    unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .map_err(|_| "invalid_utf8")
}

/// # Safety
/// options_json 须在调用期间指向有效的 NUL 结尾字符串。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashStart(options_json: *const c_char) -> *mut c_char {
    operation(|| {
        // SAFETY: 仅在调用期间借用宿主传入的启动参数。
        let raw = unsafe { text(options_json)? };
        // serde 的错误可能包含非法字段的原值，不能把它带到系统日志。
        let options: StartOptions =
            serde_json::from_str(raw).map_err(|_| "invalid_start_options")?;
        host::start(options)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn ArkClashStop() -> *mut c_char {
    operation(host::stop)
}

#[unsafe(no_mangle)]
pub extern "C" fn ArkClashReclaimMemory(level: c_int) -> c_int {
    guarded(|| c_int::from(host::reclaim(level)), || 0)
}

/// # Safety
/// 三个字符串在调用期间须有效且以 NUL 结尾。fd 归系统 VPN 持有，挂载期间不得提前关闭。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashAttachTun(
    fd: c_int,
    options_json: *const c_char,
    boot_id: *const c_char,
    profile: *const c_char,
    config_revision: c_ulonglong,
) -> *mut c_char {
    operation(|| {
        // SAFETY: 只借用到 attach_tun 返回，不接管任何入参。
        let (raw, boot, profile) = unsafe { (text(options_json)?, text(boot_id)?, text(profile)?) };
        let network: TunNetworkOptions =
            serde_json::from_str(raw).map_err(|_| "invalid_tun_options")?;
        host::attach(fd, network, boot, profile, config_revision)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn ArkClashDetachTun() -> *mut c_char {
    operation(host::detach)
}

/// # Safety
/// intent 和 forward 在调用期间须有效且以 NUL 结尾。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashUpdateVpnState(
    intent: *const c_char,
    forward: *const c_char,
    vpn_created: c_int,
) -> *mut c_char {
    operation(|| {
        // SAFETY: 只借用到更新完成，宿主保留两个字符串的所有权。
        let (intent, forward) = unsafe { (text(intent)?, text(forward)?) };
        host::update_vpn_state(intent, forward, vpn_created != 0)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn ArkClashRuntimeStatus() -> *mut c_char {
    result_string(c"null", || {
        host::with_status(|status| serde_json::to_string(status).unwrap())
    })
}

/// # Safety
/// path 和 profile 以及非空指针 expected_profile 在调用期间须有效且以 NUL 结尾。
/// NULL 表示不核对当前配置，空串表示只接受空配置。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashReload(
    path: *const c_char,
    profile: *const c_char,
    expected_profile: *const c_char,
) -> *mut c_char {
    operation(|| {
        // SAFETY: 这三个借用均在同步的热切换结束前使用完毕。
        let (path, profile, expected) = unsafe {
            (
                text(path)?,
                text(profile)?,
                if expected_profile.is_null() {
                    None
                } else {
                    Some(text(expected_profile)?)
                },
            )
        };
        host::reload(path, profile, expected)
    })
}

/// # Safety
/// path 在调用期间须有效且以 NUL 结尾。只能在工作线程调用。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashPrefetch(path: *const c_char) -> *mut c_char {
    result_string(c"{\"downloaded\":0,\"error\":\"core_panic\"}", || {
        // SAFETY: 路径只借用到预下载完成。
        let result = unsafe { text(path) }
            .map_err(String::from)
            .and_then(host::prefetch);
        match result {
            Ok(n) => format!("{{\"downloaded\":{n}}}"),
            Err(error) => json!({"downloaded": 0, "error": error}).to_string(),
        }
    })
}

/// # Safety
/// request_json 在调用期间须有效且以 NUL 结尾。只能在工作线程调用。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashFetch(request_json: *const c_char) -> *mut c_char {
    result_string(c"{\"status\":0,\"error\":\"core_panic\"}", || {
        // SAFETY: 反序列化后的请求独立持有数据，原串只在此处借用。
        let request = unsafe { text(request_json) }
            .ok()
            .and_then(|s| serde_json::from_str(s).ok());
        match request {
            Some(request) => serde_json::to_string(&host::fetch(request)).unwrap(),
            None => r#"{"status":0,"error":"invalid_request"}"#.into(),
        }
    })
}

/// # Safety
/// 回调地址须在进程内持续有效。回调只可同步复制 name/body 并非阻塞投递，允许直接调用
/// ArkClashReply。置空阻止后续派发，不打断已取到回调的线程。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashSetCommandHandler(handler: Option<CommandHandler>) {
    guarded(
        || {
            // SAFETY: 注册方保证回调可在工作线程调用且在进程生命周期内有效。
            unsafe { bridge::register(handler) }
        },
        || (),
    );
}

/// # Safety
/// body 在调用期间须有效且以 NUL 结尾，所有权仍归调用方。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashReply(id: c_longlong, status: c_int, body: *const c_char) {
    guarded(
        || {
            // SAFETY: 命令桥在返回前复制仍需交付的回复。
            bridge::reply(id, status, unsafe { text(body) }.ok());
        },
        || (),
    );
}

/// # Safety
/// event_json 在调用期间须有效且以 NUL 结尾，所有权仍归调用方。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashEmit(event_json: *const c_char) {
    guarded(
        || {
            // SAFETY: 发布时转为独立拥有的消息，不保留宿主的指针。
            if let Ok(event) = unsafe { text(event_json) } {
                host::emit(event);
            }
        },
        || (),
    );
}

#[unsafe(no_mangle)]
pub extern "C" fn ArkClashRunningProfile() -> *mut c_char {
    result_string(c"", || {
        host::with_status(|status| {
            if status.running {
                status.profile.clone()
            } else {
                String::new()
            }
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn ArkClashVersion() -> *mut c_char {
    guarded(
        || VERSION.as_c_str().to_owned().into_raw(),
        || c"".to_owned().into_raw(),
    )
}

/// # Safety
/// p 须为 NULL，或由本库返回、未被改动长度且尚未释放的字符串。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ArkClashFree(p: *mut c_char) {
    guarded(
        || {
            if !p.is_null() {
                // SAFETY: 对应本库的 CString::into_raw，调用方已转移唯一所有权。
                drop(unsafe { CString::from_raw(p) });
            }
        },
        || (),
    );
}

#[cfg(all(test, not(target_env = "ohos")))]
mod tests;
