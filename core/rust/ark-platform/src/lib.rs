#[cfg(any(target_env = "ohos", test))]
mod dns;
#[cfg(any(target_env = "ohos", test))]
mod hilog;
#[cfg(any(target_env = "ohos", test))]
mod memory;
#[cfg(any(target_env = "ohos", test))]
mod network;
#[cfg(target_env = "ohos")]
mod ohos;
#[cfg(any(target_env = "ohos", test))]
mod tailscale;
#[cfg(any(target_env = "ohos", test))]
mod tun_filter;

#[cfg(target_env = "ohos")]
pub use hilog::{HilogLevel, write_hilog};
#[cfg(target_env = "ohos")]
pub use memory::{
    NativeHeapInfo, ProcessMemory, ProcessMemoryDetail, flush_thread_allocator_if_pending,
    read_native_heap, read_process_memory, read_process_memory_detail, release_memory,
    request_allocator_release,
};

#[cfg(target_env = "ohos")]
pub use ohos::{install_network_hooks, network_generation, set_tun_subnets};
