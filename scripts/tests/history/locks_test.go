package main

import (
	"bytes"
	"net/http"
	"runtime"
	"testing"
)

// 模拟引擎在临界区等待诊断回调退出。只有明确观察到订阅操作等待互斥锁才算命中旧问题，
// 调度慢、没有返回、错误响应都不能代替锁反转证据。
func TestShutdownAllowsDiagnosticsToRejectAStaleSubscription(t *testing.T) {
	eng.mu.Lock()
	result := make(chan int, 1)
	go func() {
		session, status, err := subscribeDiagnosticStats("stopped-boot", 1)
		if session != nil || err == nil || err.Error() != "diagnostics_not_ready" {
			result <- 0
			return
		}
		result <- status
	}()
	stack := make([]byte, 128*1024)
	for {
		select {
		case status := <-result:
			eng.mu.Unlock()
			if status != http.StatusServiceUnavailable {
				t.Fatalf("停止态应拒绝订阅，得到 %d", status)
			}
			return
		default:
		}
		runtime.Gosched()
		n := runtime.Stack(stack, true)
		for _, trace := range bytes.Split(stack[:n], []byte("\n\n")) {
			if bytes.Contains(trace, []byte(".subscribeDiagnosticStats(")) && bytes.Contains(trace, []byte("[sync.Mutex.Lock")) {
				eng.mu.Unlock()
				if status := <-result; status != http.StatusServiceUnavailable {
					t.Fatalf("解锁后应拒绝订阅，得到 %d", status)
				}
				t.Fatal("停止态诊断订阅反取了引擎锁")
			}
		}
	}
}
