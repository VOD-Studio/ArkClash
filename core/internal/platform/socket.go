//go:build ohos

package platform

/*
#cgo LDFLAGS: -lnet_connection
#include <network/netmanager/net_connection.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>

// 缓存默认物理网络句柄并由 Network Kit 回调驱动失效，避免每次出站拨号都经 Binder 查询默认网络。
static pthread_mutex_t arkclash_net_mu = PTHREAD_MUTEX_INITIALIZER;
static int arkclash_watch_attempted = 0;
static atomic_int arkclash_net_watched = 0;
// 高 32 位为网络代次，低 32 位为正数 netId；0 表示缓存为空。
static atomic_uint_fast32_t arkclash_net_gen = 1;
static atomic_uint_fast64_t arkclash_cached_entry = 0;

static void arkclash_socket_net_invalidate(void) {
	// 回调只操作无锁原子量，不持有互斥锁，避免与 Network Kit 注册或系统 IPC 线程重入死锁。
	atomic_fetch_add_explicit(&arkclash_net_gen, 1, memory_order_acq_rel);
	atomic_store_explicit(&arkclash_cached_entry, 0, memory_order_release);
}

static void arkclash_socket_net_available(NetConn_NetHandle *handle) {
	(void) handle;
	arkclash_socket_net_invalidate();
}

static void arkclash_socket_net_properties(NetConn_NetHandle *handle, NetConn_ConnectionProperties *properties) {
	(void) handle;
	(void) properties;
	arkclash_socket_net_invalidate();
}

static void arkclash_socket_net_capabilities(NetConn_NetHandle *handle, NetConn_NetCapabilities *capabilities) {
	(void) handle;
	(void) capabilities;
}

static void arkclash_socket_net_lost(NetConn_NetHandle *handle) {
	(void) handle;
	arkclash_socket_net_invalidate();
}

static void arkclash_socket_net_unavailable(void) {
	arkclash_socket_net_invalidate();
}

static void arkclash_socket_net_block(NetConn_NetHandle *handle, bool blocked) {
	(void) handle;
	(void) blocked;
}

static int arkclash_try_read_cached(NetConn_NetHandle *out) {
	if (atomic_load_explicit(&arkclash_net_watched, memory_order_acquire) == 0) {
		return 0;
	}
	uint32_t gen = atomic_load_explicit(&arkclash_net_gen, memory_order_acquire);
	uint64_t entry = atomic_load_explicit(&arkclash_cached_entry, memory_order_acquire);
	if (entry == 0 || (uint32_t)(entry >> 32) != gen) {
		return 0;
	}
	int32_t net_id = (int32_t)(entry & 0xFFFFFFFFu);
	if (net_id <= 0) {
		return 0;
	}
	out->netId = net_id;
	return 1;
}

static int32_t arkclash_resolve_default_net(NetConn_NetHandle *out, int force_refresh, int *from_cache) {
	*from_cache = 0;
	if (!force_refresh && arkclash_try_read_cached(out)) {
		*from_cache = 1;
		return 0;
	}
	pthread_mutex_lock(&arkclash_net_mu);
	if (!arkclash_watch_attempted) {
		static NetConn_NetConnCallback callbacks = {
			.onNetworkAvailable = arkclash_socket_net_available,
			.onNetCapabilitiesChange = arkclash_socket_net_capabilities,
			.onConnetionProperties = arkclash_socket_net_properties,
			.onNetLost = arkclash_socket_net_lost,
			.onNetUnavailable = arkclash_socket_net_unavailable,
			.onNetBlockStatusChange = arkclash_socket_net_block,
		};
		uint32_t callbackId = 0;
		arkclash_watch_attempted = 1;
		if (OH_NetConn_RegisterDefaultNetConnCallback(&callbacks, &callbackId) == 0) {
			atomic_store_explicit(&arkclash_net_watched, 1, memory_order_release);
		}
	}
	if (force_refresh) {
		atomic_store_explicit(&arkclash_cached_entry, 0, memory_order_release);
	} else if (arkclash_try_read_cached(out)) {
		pthread_mutex_unlock(&arkclash_net_mu);
		*from_cache = 1;
		return 0;
	}
	int watched = atomic_load_explicit(&arkclash_net_watched, memory_order_acquire);
	uint32_t gen_before = atomic_load_explicit(&arkclash_net_gen, memory_order_acquire);
	NetConn_NetHandle handle = {0};
	int32_t result = OH_NetConn_GetDefaultNet(&handle);
	if (result == 0 && watched != 0 && handle.netId > 0) {
		uint32_t gen_after = atomic_load_explicit(&arkclash_net_gen, memory_order_acquire);
		if (gen_before == gen_after) {
			uint64_t packed = ((uint64_t)gen_before << 32) | (uint32_t)handle.netId;
			atomic_store_explicit(&arkclash_cached_entry, packed, memory_order_release);
		}
	}
	pthread_mutex_unlock(&arkclash_net_mu);
	if (result != 0) {
		return result;
	}
	*out = handle;
	return 0;
}

static int32_t arkclash_bind_socket(int32_t fd) {
	NetConn_NetHandle handle = {0};
	int from_cache = 0;
	int32_t result = arkclash_resolve_default_net(&handle, 0, &from_cache);
	if (result != 0) {
		return result;
	}
	result = OH_NetConn_BindSocket(fd, &handle);
	if (result != 0 && from_cache) {
		// 缓存句柄失效时仅强制刷新并重试一次；仍失败则 fail-closed 拒绝出站。
		result = arkclash_resolve_default_net(&handle, 1, &from_cache);
		if (result != 0) {
			return result;
		}
		result = OH_NetConn_BindSocket(fd, &handle);
	}
	return result;
}
*/
import "C"

import (
	"fmt"
	"syscall"

	"github.com/metacubex/mihomo/component/dialer"
)

// 并发进入 Cgo 保护出站 socket 的上限：防止测速或首屏并发拨号瞬间拉起数十条常驻 Go OS 线程。
var protectSlots = make(chan struct{}, 8)

func init() {
	// Go 绕过 libc 的进程保护；在 connect/send 前逐个绑定默认物理网络，避免出站重新进入 TUN。
	dialer.DefaultSocketHook = protectSocket
}

func protectSocket(_, _ string, raw syscall.RawConn) error {
	protectSlots <- struct{}{}
	defer func() { <-protectSlots }()
	var result C.int32_t
	if err := raw.Control(func(fd uintptr) {
		result = C.arkclash_bind_socket(C.int32_t(fd))
	}); err != nil {
		return err
	}
	if result != 0 {
		return fmt.Errorf("protect outbound socket: %d", int32(result))
	}
	return nil
}
