// Package usage 按小时累计经内核的流量并按天统计出口与域名分布，持久化供首页和流量统计页展示。
package usage

import (
	"cmp"
	"encoding/json"
	"errors"
	"io"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/VOD-Studio/ArkClash/core/internal/ctrl"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

const (
	// FileName 在内核主目录（应用沙箱 filesDir）下；界面进程在内核停止时直接读它。
	// 文件名和字段与 client/TrafficUsage.ets 一致，两边一起改。
	FileName = "traffic-usage.json"
	// 保留 31 天：流量统计页支持今天 / 7 天 / 30 天，按本地时区切天时最早一天会跨到第 31 个 UTC 日。
	retainHours = 31 * 24
	retainDays  = 31

	maxDayOutbounds = 16
	maxDayDomains   = 24
	maxMemOutbounds = 64
	maxMemDomains   = 128

	flushInterval  = time.Minute
	streamInterval = 2 * time.Second
)

// Hour 是一个小时内的流量，Hour 为 Unix 时间除以 3600。
// 按小时而不按天存：内核进程拿不到可靠的本地时区，由界面决定哪些小时算同一天。
type Hour struct {
	Hour     int64 `json:"hour"`
	Upload   int64 `json:"upload"`
	Download int64 `json:"download"`
}

// NamedUsage 是按出口或按域名聚合后的单条累计流量。
type NamedUsage struct {
	Name     string `json:"name"`
	Upload   int64  `json:"upload"`
	Download int64  `json:"download"`
}

// DayBreakdown 是单个 UTC 日（Unix 时间除以 86400）内的出口与域名 Top-N 分布。
type DayBreakdown struct {
	Day       int64        `json:"day"`
	Outbounds []NamedUsage `json:"outbounds,omitempty"`
	Domains   []NamedUsage `json:"domains,omitempty"`
}

type document struct {
	Version int            `json:"version"`
	Hours   []Hour         `json:"hours"`
	Days    []DayBreakdown `json:"days,omitempty"`
}

type frame struct {
	Type string `json:"type"`
	document
}

type trafficPair struct {
	upload   int64
	download int64
}

type dayAccumulator struct {
	outbounds map[string]trafficPair
	domains   map[string]trafficPair
}

// Options 的零值字段取默认实现，宿主测试按需替换。
type Options struct {
	Total          func() (upload, download int64)
	ActiveTrackers func(func(statistic.Tracker) bool)
	Now            func() time.Time
	FlushInterval  time.Duration
	StreamInterval time.Duration
	UseCloseHook   *bool
}

// Recorder 在内核运行期间采样 mihomo 的累计流量与出口/域名分布。
type Recorder struct {
	options Options
	mu      sync.Mutex
	current *session
}

type session struct {
	options      Options
	path         string
	useCloseHook bool
	mu           sync.Mutex
	stopped      bool
	hours        []Hour
	days         map[int64]*dayAccumulator
	seenTrackers map[string]trafficPair
	upload       int64
	download     int64
	dirty        bool
	flush        chan struct{}
	stop         chan struct{}
	done         chan struct{}
}

// New 创建未启动的记录器。
func New(options Options) *Recorder {
	customTotal := options.Total != nil
	if options.Total == nil {
		options.Total = statistic.DefaultManager.Total
	}
	if options.ActiveTrackers == nil {
		if customTotal {
			options.ActiveTrackers = func(func(statistic.Tracker) bool) {}
		} else {
			options.ActiveTrackers = statistic.DefaultManager.Range
		}
	}
	if options.UseCloseHook == nil {
		useHook := !customTotal
		options.UseCloseHook = &useHook
	}
	if options.Now == nil {
		options.Now = time.Now
	}
	if options.FlushInterval <= 0 {
		options.FlushInterval = flushInterval
	}
	if options.StreamInterval <= 0 {
		options.StreamInterval = streamInterval
	}
	return &Recorder{options: options}
}

// Start 载入已有用量并开始记录；mihomo 的累计值跨内核启停不清零，以当前值为起点。
func (r *Recorder) Start(home string) {
	stored := loadDocument(filepath.Join(home, FileName))
	s := &session{
		options:      r.options,
		path:         filepath.Join(home, FileName),
		useCloseHook: r.options.UseCloseHook != nil && *r.options.UseCloseHook,
		hours:        stored.Hours,
		days:         daysFromDocument(stored.Days),
		seenTrackers: make(map[string]trafficPair),
		flush:        make(chan struct{}, 1),
		stop:         make(chan struct{}),
		done:         make(chan struct{}),
	}
	s.upload, s.download = r.options.Total()
	r.mu.Lock()
	previous := r.current
	r.current = s
	r.mu.Unlock()
	if previous != nil {
		previous.markStopped()
		close(previous.stop)
	}
	if s.useCloseHook {
		statistic.SetUsageCloseObserver(s.recordClosed)
	}
	go s.run()
}

// Flush 请求尽快落盘，不等待写入完成。
func (r *Recorder) Flush() {
	if s := r.session(); s != nil {
		select {
		case s.flush <- struct{}{}:
		default:
		}
	}
}

// Stop 结束记录；返回的函数等待最后一次落盘完成。
func (r *Recorder) Stop() func() {
	r.mu.Lock()
	s := r.current
	r.current = nil
	r.mu.Unlock()
	if s == nil {
		return func() {}
	}
	if s.useCloseHook {
		statistic.SetUsageCloseObserver(nil)
	}
	s.markStopped()
	close(s.stop)
	return func() { <-s.done }
}

func (r *Recorder) session() *session {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.current
}

func (s *session) markStopped() {
	s.mu.Lock()
	s.stopped = true
	s.mu.Unlock()
}

func (s *session) recordClosed(tracker statistic.Tracker) {
	if tracker == nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.stopped {
		return
	}
	day := s.options.Now().Unix() / 86400
	s.recordTrackerLocked(day, tracker.ID(), tracker.Info(), true)
}

func (s *session) run() {
	defer close(s.done)
	ticker := time.NewTicker(s.options.FlushInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ticker.C:
			s.save()
		case <-s.flush:
			s.save()
		case <-s.stop:
			s.save()
			return
		}
	}
}

// 当前小时即使没有流量也建桶：跨整点时快照发生变化，订阅中的界面能及时换天。
func (s *session) sampleLocked() {
	upload, download := s.options.Total()
	sent, received := upload-s.upload, download-s.download
	// 累计值变小说明被清零过，清零后的全部读数都是新增。
	if sent < 0 {
		sent = upload
	}
	if received < 0 {
		received = download
	}
	s.upload, s.download = upload, download
	nowUnix := s.options.Now().Unix()
	hour := nowUnix / 3600
	day := nowUnix / 86400
	index, found := slices.BinarySearchFunc(s.hours, hour, func(h Hour, target int64) int { return int(h.Hour - target) })
	if !found {
		s.hours = slices.Insert(s.hours, index, Hour{Hour: hour})
	}
	s.hours[index].Upload += sent
	s.hours[index].Download += received
	s.dirty = s.dirty || sent > 0 || received > 0
	s.hours = slices.DeleteFunc(s.hours, func(h Hour) bool { return h.Hour <= hour-retainHours })

	activeIDs := make(map[string]struct{})
	s.options.ActiveTrackers(func(tracker statistic.Tracker) bool {
		if tracker == nil {
			return true
		}
		id := tracker.ID()
		activeIDs[id] = struct{}{}
		s.recordTrackerLocked(day, id, tracker.Info(), false)
		return true
	})
	for id := range s.seenTrackers {
		if _, alive := activeIDs[id]; !alive {
			delete(s.seenTrackers, id)
		}
	}
	s.pruneDaysLocked(day)
}

func (s *session) recordTrackerLocked(day int64, id string, info *statistic.TrackerInfo, closing bool) {
	if info == nil || id == "" {
		return
	}
	curUp := info.UploadTotal.Load()
	curDown := info.DownloadTotal.Load()
	if curUp < 0 {
		curUp = 0
	}
	if curDown < 0 {
		curDown = 0
	}
	prev := s.seenTrackers[id]
	deltaUp := curUp - prev.upload
	deltaDown := curDown - prev.download
	if deltaUp < 0 {
		deltaUp = curUp
	}
	if deltaDown < 0 {
		deltaDown = curDown
	}
	if closing {
		delete(s.seenTrackers, id)
	} else {
		s.seenTrackers[id] = trafficPair{upload: curUp, download: curDown}
	}
	if deltaUp == 0 && deltaDown == 0 {
		return
	}
	acc := s.days[day]
	if acc == nil {
		acc = &dayAccumulator{
			outbounds: make(map[string]trafficPair),
			domains:   make(map[string]trafficPair),
		}
		s.days[day] = acc
	}
	outbound := trackerOutbound(info)
	if outbound != "" {
		existing := acc.outbounds[outbound]
		acc.outbounds[outbound] = trafficPair{upload: existing.upload + deltaUp, download: existing.download + deltaDown}
		if len(acc.outbounds) > maxMemOutbounds {
			trimTrafficMap(acc.outbounds, maxDayOutbounds*2)
		}
	}
	domain := trackerDomain(info)
	if domain != "" {
		existing := acc.domains[domain]
		acc.domains[domain] = trafficPair{upload: existing.upload + deltaUp, download: existing.download + deltaDown}
		if len(acc.domains) > maxMemDomains {
			trimTrafficMap(acc.domains, maxDayDomains*2)
		}
	}
	s.dirty = true
}

func (s *session) pruneDaysLocked(currentDay int64) {
	for day := range s.days {
		if day <= currentDay-retainDays {
			delete(s.days, day)
		}
	}
}

func (s *session) buildDocumentLocked() document {
	return document{
		Version: 1,
		Hours:   slices.Clone(s.hours),
		Days:    s.exportDaysLocked(),
	}
}

func (s *session) exportDaysLocked() []DayBreakdown {
	if len(s.days) == 0 {
		return nil
	}
	keys := make([]int64, 0, len(s.days))
	for day := range s.days {
		keys = append(keys, day)
	}
	slices.Sort(keys)
	result := make([]DayBreakdown, 0, len(keys))
	for _, day := range keys {
		acc := s.days[day]
		outbounds := topNamedUsage(acc.outbounds, maxDayOutbounds)
		domains := topNamedUsage(acc.domains, maxDayDomains)
		if len(outbounds) == 0 && len(domains) == 0 {
			continue
		}
		result = append(result, DayBreakdown{Day: day, Outbounds: outbounds, Domains: domains})
	}
	return result
}

func (s *session) snapshot() document {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.sampleLocked()
	return s.buildDocumentLocked()
}

// 只有流量变化时才写盘，空闲时不产生 I/O。写入失败保留脏标记，下次重试。
func (s *session) save() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.sampleLocked()
	if !s.dirty {
		return
	}
	if write(s.path, s.buildDocumentLocked()) == nil {
		s.dirty = false
	}
}

func trackerOutbound(info *statistic.TrackerInfo) string {
	for _, hop := range info.Chain {
		trimmed := strings.TrimSpace(hop)
		if trimmed != "" {
			return trimmed
		}
	}
	return "DIRECT"
}

func trackerDomain(info *statistic.TrackerInfo) string {
	if info.Metadata == nil {
		return ""
	}
	if host := strings.TrimSpace(info.Metadata.Host); host != "" {
		return normalizeDomain(host)
	}
	if info.Metadata.DstIP.IsValid() {
		return info.Metadata.DstIP.String()
	}
	return ""
}

func normalizeDomain(raw string) string {
	host := strings.ToLower(strings.TrimSuffix(strings.Trim(strings.TrimSpace(raw), "[]"), "."))
	if host == "" {
		return ""
	}
	if _, err := netip.ParseAddr(host); err == nil {
		return host
	}
	parts := strings.Split(host, ".")
	if len(parts) <= 2 {
		return host
	}
	lastTwo := parts[len(parts)-2] + "." + parts[len(parts)-1]
	switch lastTwo {
	case "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "co.uk", "co.jp", "ne.jp", "or.jp", "com.hk", "com.tw", "com.sg":
		if len(parts) >= 3 {
			return strings.Join(parts[len(parts)-3:], ".")
		}
	}
	return lastTwo
}

func topNamedUsage(values map[string]trafficPair, limit int) []NamedUsage {
	if len(values) == 0 {
		return nil
	}
	list := make([]NamedUsage, 0, len(values))
	for name, pair := range values {
		if pair.upload <= 0 && pair.download <= 0 {
			continue
		}
		list = append(list, NamedUsage{Name: name, Upload: pair.upload, Download: pair.download})
	}
	slices.SortFunc(list, func(a, b NamedUsage) int {
		if diff := cmp.Compare(b.Upload+b.Download, a.Upload+a.Download); diff != 0 {
			return diff
		}
		return cmp.Compare(a.Name, b.Name)
	})
	if len(list) > limit {
		list = list[:limit]
	}
	return list
}

func trimTrafficMap(values map[string]trafficPair, keep int) {
	top := topNamedUsage(values, keep)
	clear(values)
	for _, entry := range top {
		values[entry.Name] = trafficPair{upload: entry.Upload, download: entry.Download}
	}
}

func daysFromDocument(days []DayBreakdown) map[int64]*dayAccumulator {
	result := make(map[int64]*dayAccumulator, len(days))
	for _, entry := range days {
		if entry.Day <= 0 {
			continue
		}
		acc := result[entry.Day]
		if acc == nil {
			acc = &dayAccumulator{
				outbounds: make(map[string]trafficPair),
				domains:   make(map[string]trafficPair),
			}
			result[entry.Day] = acc
		}
		for _, item := range entry.Outbounds {
			if item.Name == "" || item.Upload < 0 || item.Download < 0 {
				continue
			}
			prev := acc.outbounds[item.Name]
			acc.outbounds[item.Name] = trafficPair{upload: prev.upload + item.Upload, download: prev.download + item.Download}
		}
		for _, item := range entry.Domains {
			if item.Name == "" || item.Upload < 0 || item.Download < 0 {
				continue
			}
			prev := acc.domains[item.Name]
			acc.domains[item.Name] = trafficPair{upload: prev.upload + item.Upload, download: prev.download + item.Download}
		}
	}
	return result
}

// 文件缺失或损坏时从零开始：用量只是展示数据，不能因此挡住内核启动。
func load(path string) []Hour {
	return loadDocument(path).Hours
}

func loadDocument(path string) document {
	data, err := os.ReadFile(path)
	var stored document
	if err != nil || json.Unmarshal(data, &stored) != nil || stored.Version != 1 {
		return document{Version: 1}
	}
	hours := slices.DeleteFunc(stored.Hours, func(h Hour) bool { return h.Hour <= 0 || h.Upload < 0 || h.Download < 0 })
	slices.SortFunc(hours, func(a, b Hour) int { return int(a.Hour - b.Hour) })
	stored.Hours = slices.CompactFunc(hours, func(a, b Hour) bool { return a.Hour == b.Hour })
	return stored
}

func write(path string, value document) error {
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(path), FileName+".*.tmp")
	if err != nil {
		return err
	}
	_, err = file.Write(data)
	err = errors.Join(err, file.Close())
	if err == nil {
		err = os.Rename(file.Name(), path)
	}
	if err != nil {
		_ = os.Remove(file.Name())
	}
	return err
}

// ServeHTTP 推送用量快照：订阅时发一帧，之后只在内容变化时发。仅订阅期间按秒级采样。
func (r *Recorder) ServeHTTP(w http.ResponseWriter, request *http.Request) {
	if request.Method != http.MethodGet || !strings.EqualFold(request.Header.Get("Upgrade"), "websocket") ||
		request.Header.Get("Sec-WebSocket-Key") == "" {
		ctrl.WriteError(w, request, http.StatusBadRequest, errors.New("usage_invalid_request"))
		return
	}
	s := r.session()
	if s == nil {
		ctrl.WriteError(w, request, http.StatusServiceUnavailable, errors.New("usage_not_ready"))
		return
	}
	conn, rw, err := ctrl.UpgradeWebSocket(w, request)
	if err != nil {
		return
	}
	defer conn.Close()
	closed := make(chan struct{})
	go func() {
		_, _ = io.Copy(io.Discard, rw)
		close(closed)
	}()
	ticker := time.NewTicker(s.options.StreamInterval)
	defer ticker.Stop()
	last := ""
	for {
		data, err := json.Marshal(frame{Type: "usage", document: s.snapshot()})
		if err != nil {
			return
		}
		if string(data) != last {
			if conn.SetWriteDeadline(time.Now().Add(5*time.Second)) != nil || ctrl.WriteTextFrame(conn, data) != nil {
				return
			}
			last = string(data)
		}
		select {
		case <-ticker.C:
		case <-closed:
			return
		case <-s.stop:
			return
		}
	}
}
