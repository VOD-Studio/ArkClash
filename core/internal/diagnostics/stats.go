package diagnostics

import (
	"encoding/json"
	"net"
	"time"

	"github.com/VOD-Studio/ArkClash/core/internal/ctrl"
	"github.com/metacubex/http"
)

// StatsInterval 是仪表盘统计流推送最小间隔，默认每秒一次，无变化时不发帧；测试可调小加速验证。
var StatsInterval = time.Second

type StatsFrame struct {
	Type           string `json:"type"`
	BootID         string `json:"bootId"`
	ConfigRevision uint64 `json:"configRevision"`
	Live           int    `json:"live"`
	Recent         int    `json:"recent"`
	DNS            int    `json:"dns"`
	// Opened、Queried 是本次采集以来的累计值；Recent、DNS 到历史上限后不再增长。
	Opened    int `json:"opened"`
	Failed    int `json:"failed"`
	Queried   int `json:"queried"`
	DNSCached int `json:"dnsCached"`
}

type StatsSession struct {
	hub         *Hub
	bootID      string
	revision    uint64
	connections *diagnosticCollector
	dns         *diagnosticCollector
	dirty       chan struct{}
	done        chan struct{}
	workerDone  chan struct{}
	conn        net.Conn
	closed      bool
}

func (s *StatsSession) CloseWorkerDone() { close(s.workerDone) }

func (h *Hub) hasStats() bool {
	h.statsMu.Lock()
	active := len(h.stats) != 0
	h.statsMu.Unlock()
	return active
}

func (h *Hub) notifyStats() {
	h.statsMu.Lock()
	for s := range h.stats {
		select {
		case s.dirty <- struct{}{}:
		default:
		}
	}
	h.statsMu.Unlock()
}

func (h *Hub) SubscribeStats(expectedBootID string, expectedConfigRevision uint64) (*StatsSession, int, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if status, err := h.runtimeErrorLocked(expectedBootID, expectedConfigRevision); err != nil {
		return nil, status, err
	}
	// 仅挂观察器而不向 collector.sessions 注册，避免仪表盘触发连接页的 1Hz 流量采样。
	connections := h.ensureCollectorLocked(&h.connections, "connections")
	queries := h.ensureCollectorLocked(&h.dns, "dns")
	s := &StatsSession{
		hub:         h,
		bootID:      expectedBootID,
		revision:    expectedConfigRevision,
		connections: connections,
		dns:         queries,
		dirty:       make(chan struct{}, 1),
		done:        make(chan struct{}),
		workerDone:  make(chan struct{}),
	}
	h.statsMu.Lock()
	h.stats[s] = struct{}{}
	h.statsMu.Unlock()
	return s, 0, nil
}

func (s *StatsSession) snapshot() StatsFrame {
	return StatsFrame{
		Type:           "stats",
		BootID:         s.bootID,
		ConfigRevision: s.revision,
		Live:           int(s.connections.liveAtomic.Load()),
		Recent:         int(s.connections.recentAtomic.Load()),
		DNS:            int(s.dns.dnsAtomic.Load()),
		Opened:         int(s.connections.openedAtomic.Load()),
		Failed:         int(s.connections.failedAtomic.Load()),
		Queried:        int(s.dns.queriedAtomic.Load()),
		DNSCached:      int(s.dns.dnsCachedAtomic.Load()),
	}
}

func (s *StatsSession) attach(conn net.Conn) bool {
	h := s.hub
	h.statsMu.Lock()
	if s.closed {
		h.statsMu.Unlock()
		_ = conn.Close()
		return false
	}
	s.conn = conn
	h.statsMu.Unlock()
	return true
}

func (s *StatsSession) Close() {
	h := s.hub
	h.mu.Lock()
	h.statsMu.Lock()
	if s.closed {
		h.statsMu.Unlock()
		h.mu.Unlock()
		return
	}
	s.closed = true
	close(s.done)
	conn := s.conn
	s.conn = nil
	delete(h.stats, s)
	last := len(h.stats) == 0
	h.statsMu.Unlock()
	var workers []<-chan struct{}
	if last && h.capture == nil {
		workers = h.retireCollectorsLocked(true)
	}
	h.mu.Unlock()
	if conn != nil {
		_ = conn.Close()
	}
	waitDiagnosticWorkers(workers)
}

func (h *Hub) retireStatsLocked() []<-chan struct{} {
	h.statsMu.Lock()
	workers := make([]<-chan struct{}, 0, len(h.stats))
	conns := make([]net.Conn, 0, len(h.stats))
	for s := range h.stats {
		if !s.closed {
			s.closed = true
			close(s.done)
		}
		if s.conn != nil {
			conns = append(conns, s.conn)
			s.conn = nil
		}
		workers = append(workers, s.workerDone)
	}
	clear(h.stats)
	h.statsMu.Unlock()
	for _, conn := range conns {
		_ = conn.Close()
	}
	return workers
}

func writeDiagnosticStatsFrame(writer *diagnosticSocketWriter, frame StatsFrame) error {
	data, err := json.Marshal(frame)
	if err != nil {
		return err
	}
	return writer.text(data)
}

func (h *Hub) GetStats(w http.ResponseWriter, r *http.Request) {
	bootID, revision, err := diagnosticStreamRuntime(r, true)
	if err != nil {
		ctrl.WriteError(w, r, http.StatusBadRequest, err)
		return
	}
	session, status, err := h.SubscribeStats(bootID, revision)
	if err != nil {
		ctrl.WriteError(w, r, status, err)
		return
	}
	defer close(session.workerDone)
	defer session.Close()
	conn, rw, err := ctrl.UpgradeWebSocket(w, r)
	if err != nil {
		return
	}
	defer conn.Close()
	if !session.attach(conn) {
		return
	}
	writer, readerDone, stop := startDiagnosticSocket(r, conn, rw.Reader)
	defer stop()

	last := session.snapshot()
	if writeDiagnosticStatsFrame(writer, last) != nil {
		return
	}
	lastSent := time.Now()
	var timer *time.Timer
	var timerCh <-chan time.Time
	defer func() {
		if timer != nil {
			timer.Stop()
		}
	}()
	pending := false
	for {
		select {
		case <-r.Context().Done():
			return
		case <-session.done:
			return
		case <-readerDone:
			return
		case <-session.dirty:
			now := time.Now()
			wait := lastSent.Add(StatsInterval).Sub(now)
			if wait <= 0 {
				if pending && timer != nil {
					if !timer.Stop() {
						select {
						case <-timer.C:
						default:
						}
					}
					timerCh = nil
				}
				pending = false
				current := session.snapshot()
				if current != last {
					if writeDiagnosticStatsFrame(writer, current) != nil {
						return
					}
					last = current
					lastSent = now
				}
			} else if !pending {
				pending = true
				if timer == nil {
					timer = time.NewTimer(wait)
				} else {
					timer.Reset(wait)
				}
				timerCh = timer.C
			}
		case <-timerCh:
			timerCh = nil
			pending = false
			current := session.snapshot()
			if current != last {
				if writeDiagnosticStatsFrame(writer, current) != nil {
					return
				}
				last = current
				lastSent = time.Now()
			}
		}
	}
}
