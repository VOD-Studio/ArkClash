#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ProcessMemory {
    pub pss_swap_bytes: u64,
    pub rss_bytes: u64,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct ProcessMemoryDetail {
    pub pss_swap_bytes: u64,
    pub rss_bytes: u64,
    pub vss_bytes: u64,
    pub private_dirty_bytes: u64,
    pub private_clean_bytes: u64,
    pub shared_dirty_bytes: u64,
    pub shared_clean_bytes: u64,
}

#[cfg(target_env = "ohos")]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct NativeHeapInfo {
    pub allocated_bytes: u64,
    pub free_bytes: u64,
    pub arena_bytes: u64,
    pub mmap_bytes: u64,
}

// API 26 hidebug/hidebug_type.h 的 HiDebug_NativeMemInfo，单位为 KiB。
#[repr(C)]
#[derive(Default)]
struct NativeMemInfo {
    pss: u32,
    vss: u32,
    rss: u32,
    shared_dirty: u32,
    private_dirty: u32,
    shared_clean: u32,
    private_clean: u32,
}

impl NativeMemInfo {
    fn detail(&self) -> Option<ProcessMemoryDetail> {
        (self.pss != 0 || self.rss != 0).then_some(ProcessMemoryDetail {
            // API 26 的 pss 已包含 SwapPss，不能再次累加。
            pss_swap_bytes: u64::from(self.pss) * 1024,
            rss_bytes: u64::from(self.rss) * 1024,
            vss_bytes: u64::from(self.vss) * 1024,
            private_dirty_bytes: u64::from(self.private_dirty) * 1024,
            private_clean_bytes: u64::from(self.private_clean) * 1024,
            shared_dirty_bytes: u64::from(self.shared_dirty) * 1024,
            shared_clean_bytes: u64::from(self.shared_clean) * 1024,
        })
    }

    #[cfg(test)]
    fn memory(&self) -> Option<ProcessMemory> {
        self.detail().map(|detail| ProcessMemory {
            pss_swap_bytes: detail.pss_swap_bytes,
            rss_bytes: detail.rss_bytes,
        })
    }
}

// API 20+ OHOS malloc.h 的 struct mallinfo2，字段全为 size_t。
#[cfg(target_env = "ohos")]
#[repr(C)]
#[derive(Default)]
struct Mallinfo2 {
    arena: usize,
    ordblks: usize,
    smblks: usize,
    hblks: usize,
    hblkhd: usize,
    usmblks: usize,
    fsmblks: usize,
    uordblks: usize,
    fordblks: usize,
    keepcost: usize,
}

#[cfg(target_env = "ohos")]
type ReadMallinfo2 = unsafe extern "C" fn() -> Mallinfo2;

// SAFETY: 与 API 26 hidebug/hidebug.h 的同步输出参数及返回值一致。
#[cfg(target_env = "ohos")]
type ReadNativeMemInfo = unsafe extern "C" fn(*mut NativeMemInfo);

#[cfg(target_env = "ohos")]
fn load_reader() -> Option<ReadNativeMemInfo> {
    // 不直接链接 HiDebug：其间接依赖 Ark 运行时，裸 hdc shell 无法装载。
    // SAFETY: 库名和符号名是静态 NUL 结尾字符串；成功时保留库引用直到进程退出。
    let handle = unsafe { libc::dlopen(c"libohhidebug.so".as_ptr(), libc::RTLD_LAZY) };
    if handle.is_null() {
        return None;
    }
    // SAFETY: handle 来自本次成功的 dlopen，期间没有释放。
    let reader = unsafe { libc::dlsym(handle, c"OH_HiDebug_GetAppNativeMemInfo".as_ptr()) };
    if reader.is_null() {
        // SAFETY: 未发布任何函数指针，只释放本次取得的库引用。
        unsafe { libc::dlclose(handle) };
        return None;
    }
    // SAFETY: 按 API 26 hidebug/hidebug.h 声明转换已解析的同名函数，句柄保持有效。
    Some(unsafe { std::mem::transmute::<*mut libc::c_void, ReadNativeMemInfo>(reader) })
}

#[cfg(target_env = "ohos")]
fn load_mallinfo2() -> Option<ReadMallinfo2> {
    // SAFETY: RTLD_DEFAULT 在已加载的 libc.so 中查找 mallinfo2，不转移所有权。
    let symbol = unsafe { libc::dlsym(libc::RTLD_DEFAULT, c"mallinfo2".as_ptr()) };
    if symbol.is_null() {
        return None;
    }
    // SAFETY: 符号签名与 API 20+ OHOS malloc.h 的 struct mallinfo2 mallinfo2(void) 一致。
    Some(unsafe { std::mem::transmute::<*mut libc::c_void, ReadMallinfo2>(symbol) })
}

/// 在工作线程读取当前 VPN 进程；系统库不可用或未提供读数时返回 None。
#[cfg(target_env = "ohos")]
pub fn read_process_memory() -> Option<ProcessMemory> {
    read_process_memory_detail().map(|detail| ProcessMemory {
        pss_swap_bytes: detail.pss_swap_bytes,
        rss_bytes: detail.rss_bytes,
    })
}

/// 在工作线程读取 HiDebug 完整进程内存明细；系统库不可用或未提供读数时返回 None。
#[cfg(target_env = "ohos")]
pub fn read_process_memory_detail() -> Option<ProcessMemoryDetail> {
    static READER: std::sync::LazyLock<Option<ReadNativeMemInfo>> =
        std::sync::LazyLock::new(load_reader);
    let reader = (*READER)?;
    let mut info = NativeMemInfo::default();
    // SAFETY: 同步调用写入完整的 HiDebug_NativeMemInfo，不留存该指针。
    unsafe { reader(&mut info) };
    info.detail()
}

/// 读取当前进程原生堆统计（mallinfo2）；接口不可用或无有效读数时返回 None。
#[cfg(target_env = "ohos")]
pub fn read_native_heap() -> Option<NativeHeapInfo> {
    static READER: std::sync::LazyLock<Option<ReadMallinfo2>> =
        std::sync::LazyLock::new(load_mallinfo2);
    let reader = (*READER)?;
    // SAFETY: mallinfo2 无参数、线程安全，按值返回完整的 Mallinfo2 结构。
    let info = unsafe { reader() };
    let heap = NativeHeapInfo {
        allocated_bytes: info.uordblks as u64,
        free_bytes: info.fordblks as u64,
        arena_bytes: info.arena as u64,
        mmap_bytes: info.hblkhd as u64,
    };
    (heap.allocated_bytes != 0 || heap.free_bytes != 0 || heap.arena_bytes != 0).then_some(heap)
}

/// 在完成大批分配和释放的线程调用。返回分配器是否接受请求，不代表 RSS 立即下降。
#[cfg(target_env = "ohos")]
pub fn release_memory() -> bool {
    // API 26 的 malloc.h 仅公开线程缓存回收，不提供 glibc 的 malloc_trim。
    const M_FLUSH_THREAD_CACHE: i32 = -1002;
    // SAFETY: 签名与 OHOS malloc.h 一致，仅传递两个整数。
    unsafe extern "C" {
        fn mallopt(param: i32, value: i32) -> i32;
    }
    // SAFETY: M_FLUSH_THREAD_CACHE 不使用第二个参数，无指针或所有权转移。
    unsafe { mallopt(M_FLUSH_THREAD_CACHE, 0) > 0 }
}

#[cfg(target_env = "ohos")]
static ALLOCATOR_GENERATION: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// 在工作线程即将挂起时按代次归还线程缓存，不额外定时唤醒线程。
#[cfg(target_env = "ohos")]
pub fn flush_thread_allocator_if_pending() -> bool {
    thread_local! {
        static LAST: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
    }
    let current = ALLOCATOR_GENERATION.load(std::sync::atomic::Ordering::Relaxed);
    if LAST.replace(current) != current {
        release_memory()
    } else {
        false
    }
}

/// 推进全局回收代次并立即刷新当前线程缓存；其余工作线程在下次 park 时自动跟进。
#[cfg(target_env = "ohos")]
pub fn request_allocator_release() -> bool {
    ALLOCATOR_GENERATION.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    flush_thread_allocator_if_pending()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn absent_readings_are_distinct_from_rss_only_and_conversion_widens_first() {
        let mut info = NativeMemInfo::default();
        assert_eq!(info.memory(), None);
        assert_eq!(info.detail(), None);
        info.rss = 4 * 1024 * 1024;
        info.vss = 10;
        info.private_dirty = 20;
        info.private_clean = 30;
        info.shared_dirty = 40;
        info.shared_clean = 50;
        assert_eq!(
            info.memory(),
            Some(ProcessMemory {
                pss_swap_bytes: 0,
                rss_bytes: 1 << 32
            })
        );
        info.pss = 123;
        let detail = info.detail().unwrap();
        assert_eq!(detail.pss_swap_bytes, 123 * 1024);
        assert_eq!(detail.vss_bytes, 10 * 1024);
        assert_eq!(detail.private_dirty_bytes, 20 * 1024);
        assert_eq!(detail.private_clean_bytes, 30 * 1024);
        assert_eq!(detail.shared_dirty_bytes, 40 * 1024);
        assert_eq!(detail.shared_clean_bytes, 50 * 1024);
    }
}
