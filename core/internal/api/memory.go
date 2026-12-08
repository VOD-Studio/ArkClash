package api

import (
	"encoding/json"
	"io"
	"strings"
	"time"

	"github.com/VOD-Studio/ArkClash/core/internal/ctrl"
	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

// MemoryReader 读取当前进程的 PSS（含 SwapPss）与 RSS 字节数。
type MemoryReader func() (pssSwapBytes, rssBytes uint64, ok bool)

type processMemoryFrame struct {
	PSSSwapBytes uint64 `json:"pssSwap"`
	RSSBytes     uint64 `json:"rss"`
}

const defaultMemoryInterval = 2 * time.Second

// SetMemoryReader 注入平台进程内存读取器（如 OHOS 的 HiDebug），未设置时回退到 mihomo RSS。
func (s *Server) SetMemoryReader(reader MemoryReader) {
	if reader == nil {
		s.memoryReader.Store(nil)
		return
	}
	s.memoryReader.Store(&reader)
}

func (s *Server) sampleProcessMemory() processMemoryFrame {
	if ptr := s.memoryReader.Load(); ptr != nil && *ptr != nil {
		if pssSwap, rss, ok := (*ptr)(); ok {
			return processMemoryFrame{PSSSwapBytes: pssSwap, RSSBytes: rss}
		}
	}
	return processMemoryFrame{RSSBytes: statistic.DefaultManager.Memory()}
}

func (s *Server) memoryStreamInterval() time.Duration {
	if s.memoryInterval > 0 {
		return s.memoryInterval
	}
	return defaultMemoryInterval
}

// getMemory 推送 VPN 进程的 PSS（含 SwapPss）与 RSS：WebSocket 订阅后立即发首帧并按周期刷新，
// 非升级请求返回单次 JSON 快照。
func (s *Server) getMemory(w http.ResponseWriter, r *http.Request) {
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") || r.Header.Get("Sec-WebSocket-Key") == "" {
		render.JSON(w, r, s.sampleProcessMemory())
		return
	}
	conn, rw, err := ctrl.UpgradeWebSocket(w, r)
	if err != nil {
		return
	}
	defer conn.Close()
	closed := make(chan struct{})
	go func() {
		_, _ = io.Copy(io.Discard, rw)
		close(closed)
	}()
	ticker := time.NewTicker(s.memoryStreamInterval())
	defer ticker.Stop()
	for {
		data, err := json.Marshal(s.sampleProcessMemory())
		if err != nil {
			return
		}
		if conn.SetWriteDeadline(time.Now().Add(5*time.Second)) != nil || ctrl.WriteTextFrame(conn, data) != nil {
			return
		}
		select {
		case <-ticker.C:
		case <-closed:
			return
		case <-r.Context().Done():
			return
		}
	}
}
