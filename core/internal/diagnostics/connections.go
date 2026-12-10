package diagnostics

import (
	"net/netip"
	"sort"
	"strconv"
	"strings"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

type Metadata struct {
	Network           string   `json:"network"`
	Type              string   `json:"type"`
	SourceIP          string   `json:"sourceIP"`
	SourcePort        string   `json:"sourcePort"`
	DestinationIP     string   `json:"destinationIP"`
	DestinationPort   string   `json:"destinationPort"`
	Host              string   `json:"host"`
	DNSMode           string   `json:"dnsMode"`
	RemoteDestination string   `json:"remoteDestination"`
	SourceIPASN       string   `json:"sourceIPASN"`
	DestinationIPASN  string   `json:"destinationIPASN"`
	SpecialProxy      string   `json:"specialProxy"`
	SpecialRules      string   `json:"specialRules"`
	SniffHost         string   `json:"sniffHost"`
	SourceGeoIP       []string `json:"sourceGeoIP"`
	DestinationGeoIP  []string `json:"destinationGeoIP"`
}

type Connection struct {
	ID             string   `json:"id"`
	Start          string   `json:"start"`
	Metadata       Metadata `json:"metadata"`
	Chains         []string `json:"chains"`
	ProviderChains []string `json:"providerChains"`
	Rule           string   `json:"rule"`
	RulePayload    string   `json:"rulePayload"`
	Upload         int64    `json:"upload"`
	Download       int64    `json:"download"`
	Error          string   `json:"error"`
}

type Traffic struct {
	ID       string `json:"id"`
	Upload   int64  `json:"upload"`
	Download int64  `json:"download"`
}

type ConnectionsFrame struct {
	Header
	Live    []Connection `json:"live"`
	Recent  []Connection `json:"recent"`
	Opened  []Connection `json:"opened"`
	Traffic []Traffic    `json:"traffic"`
	Closed  []string     `json:"closed"`
}

type diagnosticConnectionEntry struct {
	dto    Connection
	info   *statistic.TrackerInfo
	live   bool
	recent bool
	closed bool
	failed bool
	stable int
}

func diagnosticStrings(values []string) []string { return append([]string{}, values...) }

func diagnosticAddress(address netip.Addr) string {
	if address.IsValid() {
		return address.String()
	}
	return ""
}

func diagnosticCounter(value int64) int64 {
	if value < 0 {
		return 0
	}
	return value
}

func diagnosticMetadata(m *C.Metadata) Metadata {
	if m == nil {
		return Metadata{
			SourcePort:       "0",
			DestinationPort:  "0",
			SourceGeoIP:      []string{},
			DestinationGeoIP: []string{},
		}
	}
	return Metadata{
		Network: m.NetWork.String(), Type: m.Type.String(), SourceIP: diagnosticAddress(m.SrcIP),
		SourcePort: strconv.FormatUint(uint64(m.SrcPort), 10), DestinationIP: diagnosticAddress(m.DstIP),
		DestinationPort: strconv.FormatUint(uint64(m.DstPort), 10), Host: m.Host, DNSMode: m.DNSMode.String(),
		RemoteDestination: m.RemoteDst, SourceIPASN: m.SrcIPASN, DestinationIPASN: m.DstIPASN,
		SpecialProxy: m.SpecialProxy, SpecialRules: m.SpecialRules, SniffHost: m.SniffHost,
		SourceGeoIP: diagnosticStrings(m.SrcGeoIP), DestinationGeoIP: diagnosticStrings(m.DstGeoIP),
	}
}

func newDiagnosticConnection(tracker statistic.Tracker) *diagnosticConnectionEntry {
	info := tracker.Info()
	dto := Connection{ID: tracker.ID(), Start: info.Start.Format(time.RFC3339Nano), Chains: diagnosticStrings(info.Chain),
		ProviderChains: diagnosticStrings(info.ProviderChain), Rule: info.Rule, RulePayload: info.RulePayload,
		Upload: diagnosticCounter(info.UploadTotal.Load()), Download: diagnosticCounter(info.DownloadTotal.Load()),
		Metadata: diagnosticMetadata(info.Metadata)}
	return &diagnosticConnectionEntry{dto: dto, info: info}
}

func newFailedConnection(failure statistic.DialFailure) *diagnosticConnectionEntry {
	start := failure.Start
	if start.IsZero() {
		start = time.Now()
	}
	ruleType := ""
	rulePayload := ""
	if failure.Rule != nil {
		ruleType = failure.Rule.RuleType().String()
		rulePayload = failure.Rule.Payload()
	}
	errText := strings.TrimSpace(failure.Error)
	if errText == "" {
		errText = "dial failed"
	}
	dto := Connection{
		ID:             "fail-" + diagnosticID(),
		Start:          start.Format(time.RFC3339Nano),
		Metadata:       diagnosticMetadata(failure.Metadata),
		Chains:         diagnosticStrings(failure.Chains),
		ProviderChains: []string{},
		Rule:           ruleType,
		RulePayload:    rulePayload,
		Error:          errText,
	}
	return &diagnosticConnectionEntry{dto: dto, recent: true, closed: true, failed: true}
}

func (c *diagnosticCollector) baselineConnection(tracker statistic.Tracker) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return
	}
	if _, exists := c.connections[tracker.ID()]; exists {
		return
	}
	entry := newDiagnosticConnection(tracker)
	entry.live = true
	c.liveCount++
	c.liveAtomic.Store(int64(c.liveCount))
	c.connections[entry.dto.ID] = entry
	c.hub.notifyStats()
}

func (c *diagnosticCollector) openConnection(tracker statistic.Tracker) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return
	}
	entry := c.connections[tracker.ID()]
	if entry != nil && (entry.recent || entry.closed) {
		return
	}
	if entry == nil {
		entry = newDiagnosticConnection(tracker)
		entry.live = true
		c.liveCount++
		c.liveAtomic.Store(int64(c.liveCount))
		c.connections[entry.dto.ID] = entry
	}
	entry.recent = true
	c.appendRecentLocked(entry)
	c.recentAtomic.Store(int64(len(c.recent)))
	c.failedAtomic.Store(int64(c.failedCount))
	c.openedAtomic.Add(1)
	c.hub.notifyStats()
	if len(c.sessions) != 0 {
		c.broadcastLocked(diagnosticEvent{kind: "opened", connection: entry.dto})
		c.scheduleSampleLocked(time.Now())
	}
}

// 拨号失败没有 tracker，只写入请求历史与失败计数，不进入活跃连接。
func (c *diagnosticCollector) failConnection(failure statistic.DialFailure) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return
	}
	entry := newFailedConnection(failure)
	c.appendRecentLocked(entry)
	c.recentAtomic.Store(int64(len(c.recent)))
	c.failedAtomic.Store(int64(c.failedCount))
	c.openedAtomic.Add(1)
	c.hub.notifyStats()
	if len(c.sessions) != 0 {
		c.broadcastLocked(diagnosticEvent{kind: "opened", connection: entry.dto})
	}
}

func (c *diagnosticCollector) appendRecentLocked(entry *diagnosticConnectionEntry) {
	if entry.failed {
		c.failedCount++
	}
	if len(c.recent) < diagnosticRecentLimit {
		c.recent = append(c.recent, entry)
		return
	}
	previous := c.recent[c.recentHead]
	previous.recent = false
	if previous.failed {
		c.failedCount--
	}
	c.evicted++
	if !previous.live {
		previous.info = nil
		delete(c.connections, previous.dto.ID)
	}
	c.recent[c.recentHead] = entry
	c.recentHead = (c.recentHead + 1) % diagnosticRecentLimit
}

func (c *diagnosticCollector) closeConnection(tracker statistic.Tracker) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return
	}
	entry := c.connections[tracker.ID()]
	if entry == nil {
		if !c.initializing {
			return
		}
		entry = newDiagnosticConnection(tracker)
		c.connections[entry.dto.ID] = entry
	}
	if entry.closed {
		return
	}
	entry.closed = true
	if entry.live {
		c.liveCount--
		c.liveAtomic.Store(int64(c.liveCount))
		c.hub.notifyStats()
	}
	entry.live = false
	visible := len(c.sessions) != 0
	if visible {
		c.readTrafficLocked(entry, true)
		c.broadcastLocked(diagnosticEvent{kind: "closed", id: entry.dto.ID})
	} else {
		entry.updateTraffic()
		entry.info = nil
	}
	if !entry.recent && !c.initializing {
		entry.info = nil
		delete(c.connections, entry.dto.ID)
	}
	if visible {
		c.scheduleSampleLocked(time.Now())
	}
}

func (c *diagnosticCollector) readTrafficLocked(entry *diagnosticConnectionEntry, force bool) bool {
	changed := entry.updateTraffic()
	if changed || force {
		c.broadcastLocked(diagnosticEvent{kind: "traffic", id: entry.dto.ID,
			traffic: Traffic{ID: entry.dto.ID, Upload: entry.dto.Upload, Download: entry.dto.Download}})
	}
	return changed
}

func (entry *diagnosticConnectionEntry) withCurrentTraffic() Connection {
	// 快照不能推进共享采样基线，否则其他已打开的页面会漏掉流量增量。
	dto := entry.dto
	if entry.info != nil {
		dto.Upload = diagnosticCounter(entry.info.UploadTotal.Load())
		dto.Download = diagnosticCounter(entry.info.DownloadTotal.Load())
	}
	return dto
}

func (entry *diagnosticConnectionEntry) updateTraffic() bool {
	if entry.info == nil {
		return false
	}
	upload := diagnosticCounter(entry.info.UploadTotal.Load())
	download := diagnosticCounter(entry.info.DownloadTotal.Load())
	changed := upload != entry.dto.Upload || download != entry.dto.Download
	entry.dto.Upload, entry.dto.Download = upload, download
	return changed
}

func (c *diagnosticCollector) stopSamplingLocked() {
	c.sampleDue = time.Time{}
	for _, entry := range c.recent {
		if !entry.live && entry.info != nil {
			entry.updateTraffic()
			entry.info = nil
		}
	}
	c.kickLocked()
}

func (c *diagnosticCollector) scheduleSampleLocked(now time.Time) {
	if c.feed != "connections" || len(c.sessions) == 0 || !c.sampleDue.IsZero() {
		return
	}
	if c.liveCount == 0 {
		for _, entry := range c.recent {
			if entry.info != nil {
				c.sampleDue = now.Add(time.Second)
				c.kickLocked()
				return
			}
		}
		return
	}
	c.sampleDue = now.Add(time.Second)
	c.kickLocked()
}

func (c *diagnosticCollector) sampleConnectionsLocked(now time.Time) {
	c.sampleDue = time.Time{}
	if len(c.sessions) == 0 {
		return
	}
	for _, entry := range c.connections {
		if entry.info == nil {
			continue
		}
		changed := c.readTrafficLocked(entry, false)
		if entry.live {
			continue
		}
		if !entry.recent {
			entry.info = nil
			continue
		}
		if changed {
			entry.stable = 0
		} else {
			entry.stable++
		}
		if entry.stable >= 2 {
			entry.info = nil
		}
	}
	if c.liveCount != 0 {
		for s := range c.sessions {
			s.heartbeat = true
		}
	}
	c.scheduleSampleLocked(now)
}

func (c *diagnosticCollector) releaseUnreferencedLocked() {
	for id, entry := range c.connections {
		if !entry.live && !entry.recent {
			entry.info = nil
			delete(c.connections, id)
		}
	}
}

func (c *diagnosticCollector) snapshotLocked(s *Session, kind string, now time.Time) any {
	if c.feed == "logs" {
		return c.logsFrameLocked(s, kind, now)
	}
	if c.feed == "dns" {
		return c.dnsSnapshotLocked(s, kind, now)
	}
	frame := ConnectionsFrame{Header: c.headerLocked(s, kind, now), Live: make([]Connection, 0, c.liveCount),
		Recent: make([]Connection, len(c.recent)), Opened: []Connection{},
		Traffic: []Traffic{}, Closed: []string{}}
	for _, entry := range c.connections {
		if entry.live {
			frame.Live = append(frame.Live, entry.withCurrentTraffic())
		}
	}
	sort.Slice(frame.Live, func(i, j int) bool {
		if frame.Live[i].Start == frame.Live[j].Start {
			return frame.Live[i].ID < frame.Live[j].ID
		}
		return frame.Live[i].Start < frame.Live[j].Start
	})
	for i := range c.recent {
		frame.Recent[i] = c.recent[(c.recentHead+i)%len(c.recent)].withCurrentTraffic()
	}
	return frame
}

func (c *diagnosticCollector) deltaLocked(s *Session, now time.Time) any {
	if c.feed == "logs" {
		return c.logsFrameLocked(s, "delta", now)
	}
	if c.feed == "dns" {
		return c.dnsDeltaLocked(s, now)
	}
	frame := ConnectionsFrame{Header: c.headerLocked(s, "delta", now), Live: []Connection{}, Recent: []Connection{},
		Opened: []Connection{}, Traffic: []Traffic{}, Closed: []string{}}
	for _, event := range s.queue {
		switch event.kind {
		case "opened":
			frame.Opened = append(frame.Opened, event.connection)
		case "traffic":
			frame.Traffic = append(frame.Traffic, event.traffic)
		case "closed":
			frame.Closed = append(frame.Closed, event.id)
		}
	}
	return frame
}
