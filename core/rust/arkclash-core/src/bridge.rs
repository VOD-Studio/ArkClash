use std::ffi::{CString, c_char, c_longlong};
use std::sync::{Arc, LazyLock};

use ark_ctrl::{Commands, Dispatcher};
use bytes::Bytes;
use parking_lot::Mutex;

pub type CommandHandler = unsafe extern "C" fn(c_longlong, *const c_char, *const c_char);

// ID 在进程内单调递增。上一个 boot 的 TSFN 即使迟到也不能回复新命令。
static COMMANDS: LazyLock<Arc<Commands>> = LazyLock::new(Arc::default);
static REGISTRATION: Mutex<Registration> = Mutex::new(Registration {
    active: false,
    dispatcher: None,
});

struct Registration {
    active: bool,
    dispatcher: Option<Dispatcher>,
}

pub(super) unsafe fn register(handler: Option<CommandHandler>) {
    let mut registration = REGISTRATION.lock();
    registration.dispatcher = handler.map(|handler| -> Dispatcher {
        Arc::new(move |id, name, body| {
            // Commands::dispatch 已拒绝内含 NUL 的请求；回调期间不持有登记锁或命令锁。
            let name = CString::new(name).unwrap();
            let body = CString::new(body).unwrap();
            // SAFETY: NAPI 注册进程级函数地址；两个 CString 在返回前保持有效。
            unsafe { handler(id, name.as_ptr(), body.as_ptr()) };
        })
    });
    if registration.active {
        COMMANDS.set_dispatcher(registration.dispatcher.clone());
    }
}

pub(super) struct Binding;

impl Binding {
    pub fn open() -> (Self, Arc<Commands>) {
        let mut registration = REGISTRATION.lock();
        registration.active = true;
        COMMANDS.set_dispatcher(registration.dispatcher.clone());
        (Self, Arc::clone(&COMMANDS))
    }
}

impl Drop for Binding {
    fn drop(&mut self) {
        REGISTRATION.lock().active = false;
        // 同步唤醒等待回复和仍在接收正文的请求，启动失败时也不能遗留挂起命令。
        COMMANDS.shutdown();
    }
}

// Commands 先核对 ID 和状态码，只有真正交付时才需要复制宿主缓冲区。
struct Reply<'a>(&'a str);

impl From<Reply<'_>> for Bytes {
    fn from(body: Reply<'_>) -> Self {
        Bytes::copy_from_slice(body.0.as_bytes())
    }
}

pub(super) fn reply(id: i64, status: i32, body: Option<&str>) {
    match body {
        Some(text) => COMMANDS.reply(id, status, Reply(text)),
        None => COMMANDS.reply(id, 0, Bytes::new()),
    };
}
