//go:build ohos

package platform

/*
#cgo LDFLAGS: -lohhidebug
#include <stdbool.h>
#include <stdint.h>
#include <hidebug/hidebug.h>

static void arkclash_read_process_memory(uint64_t *pss_swap_bytes, uint64_t *rss_bytes) {
	HiDebug_NativeMemInfo info = {0};
	OH_HiDebug_GetAppNativeMemInfo(&info);
	// OHOS API 26 下 NativeMemInfo.pss 已含 SwapPss，与界面进程 hidebug.getAppNativeMemInfoAsync() 口径一致。
	*pss_swap_bytes = (uint64_t)info.pss * 1024ULL;
	*rss_bytes = (uint64_t)info.rss * 1024ULL;
}
*/
import "C"

// ReadProcessMemory 读取当前 VPN 进程的 PSS（含 SwapPss）与 RSS 字节数。
func ReadProcessMemory() (pssSwapBytes, rssBytes uint64, ok bool) {
	var pss, rss C.uint64_t
	C.arkclash_read_process_memory(&pss, &rss)
	if pss == 0 && rss == 0 {
		return 0, 0, false
	}
	return uint64(pss), uint64(rss), true
}
