use std::backtrace::Backtrace;
use std::fmt::Write as _;
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::panic::PanicHookInfo;
use std::path::{Path, PathBuf};
use std::sync::Arc;
#[cfg(debug_assertions)]
use std::time::Duration;
use std::time::UNIX_EPOCH;

use parking_lot::Mutex;

const ARCHIVE_BYTES: u64 = 256 * 1024;
const ARCHIVES: usize = 3;
const CRASH_FILE: &str = "core-crash.txt";

fn write_atomic(path: &Path, data: &[u8]) -> io::Result<()> {
    let temp = path.with_added_extension("tmp");
    let result = (|| {
        let mut file = File::options()
            .create(true)
            .truncate(true)
            .write(true)
            .mode(0o600)
            .open(&temp)?;
        file.write_all(data)?;
        drop(file);
        fs::rename(&temp, path)
    })();
    if result.is_err() {
        let _ = fs::remove_file(temp);
    }
    result
}

fn prune(directory: &Path) -> io::Result<()> {
    let mut files = Vec::new();
    for entry in fs::read_dir(directory)? {
        let entry = entry?;
        let name = entry.file_name();
        if let Some(ms) = name
            .to_str()
            .and_then(|name| name.strip_prefix("core-crash-"))
            .and_then(|name| name.strip_suffix(".txt"))
            .and_then(|stamp| stamp.parse::<u64>().ok())
        {
            files.push((ms, entry.path()));
        }
    }
    files.sort_unstable_by_key(|(ms, _)| *ms);
    for (_, old) in files.iter().take(files.len().saturating_sub(ARCHIVES)) {
        let _ = fs::remove_file(old);
    }
    Ok(())
}

fn archive(directory: &Path, current: &Path) -> io::Result<()> {
    let info = match current.metadata() {
        Ok(info) => info,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(e),
    };
    if info.len() == 0 {
        return Ok(());
    }
    let ms = info
        .modified()?
        .duration_since(UNIX_EPOCH)
        .map_err(io::Error::other)?
        .as_millis();
    let archived = directory.join(format!("core-crash-{ms}.txt"));
    let mut data = Vec::with_capacity(info.len().min(ARCHIVE_BYTES) as usize);
    File::open(current)?
        .take(ARCHIVE_BYTES)
        .read_to_end(&mut data)?;
    write_atomic(&archived, &data)?;
    let _ = prune(directory);
    Ok(())
}

/// 交给动态库入口安装的 panic 钩子，切换沙箱时不需要重装进程级钩子。
#[derive(Clone, Default)]
pub struct CrashOutput(Arc<Mutex<Option<PathBuf>>>);

impl CrashOutput {
    pub(crate) fn disarm(&self) {
        self.0.lock().take();
    }

    pub(crate) fn arm(&self, directory: &Path) -> io::Result<()> {
        let path = directory.join(CRASH_FILE);
        archive(directory, &path)?;
        write_atomic(&path, &[])?;
        *self.0.lock() = Some(path);
        Ok(())
    }

    /// 每次启动只保留首份完整栈。载荷和第三方线程名都可能包含凭据，不能写入。
    pub fn record_panic(&self, info: &PanicHookInfo<'_>) {
        let Some(mut output) = self.0.try_lock() else {
            return;
        };
        let Some(path) = output.as_deref() else {
            return;
        };
        let thread = std::thread::current();
        let name = match thread.name() {
            Some("arkclash-worker") => "arkclash-worker",
            Some("main") => "main",
            _ => "native",
        };
        let mut report = format!("panic: Rust thread {name} {:?}", thread.id());
        if let Some(location) = info.location() {
            let _ = write!(report, " at {location}");
        }
        report.push('\n');
        for line in Backtrace::force_capture().to_string().lines().take(64) {
            let _ = writeln!(report, "{}", crate::logs::truncate_log_utf8(line, 384));
        }
        if write_atomic(path, report.as_bytes()).is_ok() {
            *output = None;
        }
    }
}

#[cfg(debug_assertions)]
pub(crate) fn take_crash_marker(home: &Path) -> Option<&'static str> {
    let path = home.join("debug-crash");
    let mut text = String::new();
    File::open(&path)
        .ok()?
        .take(64)
        .read_to_string(&mut text)
        .ok()?;
    fs::remove_file(path).ok()?;
    Some(if text.trim() == "abort" {
        "abort"
    } else {
        "panic"
    })
}

#[cfg(debug_assertions)]
pub(crate) fn schedule_crash(mode: &'static str) {
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_secs(3));
        if mode != "abort" {
            // 子线程 panic 默认只结束线程；先让钩子记录栈，再模拟宿主终止。
            let _ = std::panic::catch_unwind(|| panic!("arkclash crash test"));
        }
        std::process::abort();
    });
}
