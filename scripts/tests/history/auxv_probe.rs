use tokio_util::sync::CancellationToken;

unsafe extern "C" {
    fn restrict_auxv(deny_proc: bool);
}

include!("mappings.rs");

fn parameters() -> (usize, u64) {
    (rustix::param::page_size(), rustix::param::clock_ticks_per_second())
}

async fn translations() {
    // 两版的错误翻译接收同一个真实的阻塞线程 panic，而不是人为构造错误码。
    let panic = tokio::task::spawn_blocking(parameters).await.map(|_| ());
    assert!(panic.as_ref().unwrap_err().is_panic());
    let cancel = CancellationToken::new();
    println!("panic {}", mappings(&panic, &cancel).join(" "));
    cancel.cancel();
    println!("panic+cancel {}", mappings(&panic, &cancel).join(" "));
    let task = tokio::spawn(std::future::pending::<()>());
    task.abort();
    let aborted = task.await;
    assert!(aborted.as_ref().unwrap_err().is_cancelled());
    println!("cancel {}", mappings(&aborted, &cancel).join(" "));
}

fn main() {
    let mode = std::env::args().nth(1).unwrap();
    // 只传布尔值；本进程尚未创建工作线程，随后启动的线程继承限制。
    unsafe { restrict_auxv(mode != "fallback") };
    match mode.as_str() {
        "fallback" | "restricted" => {
            let (page, ticks) = parameters();
            println!("{page} {ticks}");
        }
        "translation" => tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap()
            .block_on(translations()),
        _ => panic!("未知回放模式"),
    }
}
