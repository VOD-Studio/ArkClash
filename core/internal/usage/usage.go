// Package usage 按小时累计经内核的流量并持久化，供首页统计今日和近几天的用量。
package usage

import (
	"encoding/json"
	"errors"
	"io"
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
	// 保留 8 天：首页画 7 天，按本地时区切天时最早一天会跨到第 8 个 UTC 日。
	retainHours = 8 * 24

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

type document struct {
	Version int    `json:"version"`
	Hours   []Hour `json:"hours"`
}

type frame struct {
	Type string `json:"type"`
	document
}

// Options 的零值字段取默认实现，宿主测试按需替换。
type Options struct {
	Total          func() (upload, download int64)
	Now            func() time.Time
	FlushInterval  time.Duration
	StreamInterval time.Duration
}

// Recorder 在内核运行期间采样 mihomo 的累计流量。
type Recorder struct {
	options Options
	mu      sync.Mutex
	current *session
}

type session struct {
	options  Options
	path     string
	mu       sync.Mutex
	hours    []Hour
	upload   int64
	download int64
	dirty    bool
	flush    chan struct{}
	stop     chan struct{}
	done     chan struct{}
}

// New 创建未启动的记录器。
func New(options Options) *Recorder {
	if options.Total == nil {
		options.Total = statistic.DefaultManager.Total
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
	s := &session{options: r.options, path: filepath.Join(home, FileName),
		flush: make(chan struct{}, 1), stop: make(chan struct{}), done: make(chan struct{})}
	s.hours = load(s.path)
	s.upload, s.download = r.options.Total()
	r.mu.Lock()
	previous := r.current
	r.current = s
	r.mu.Unlock()
	if previous != nil {
		close(previous.stop)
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
	close(s.stop)
	return func() { <-s.done }
}

func (r *Recorder) session() *session {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.current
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
	hour := s.options.Now().Unix() / 3600
	index, found := slices.BinarySearchFunc(s.hours, hour, func(h Hour, target int64) int { return int(h.Hour - target) })
	if !found {
		s.hours = slices.Insert(s.hours, index, Hour{Hour: hour})
	}
	s.hours[index].Upload += sent
	s.hours[index].Download += received
	s.dirty = s.dirty || sent > 0 || received > 0
	s.hours = slices.DeleteFunc(s.hours, func(h Hour) bool { return h.Hour <= hour-retainHours })
}

func (s *session) snapshot() document {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.sampleLocked()
	return document{Version: 1, Hours: slices.Clone(s.hours)}
}

// 只有流量变化时才写盘，空闲时不产生 I/O。写入失败保留脏标记，下次重试。
func (s *session) save() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.sampleLocked()
	if !s.dirty {
		return
	}
	if write(s.path, document{Version: 1, Hours: s.hours}) == nil {
		s.dirty = false
	}
}

// 文件缺失或损坏时从零开始：用量只是展示数据，不能因此挡住内核启动。
func load(path string) []Hour {
	data, err := os.ReadFile(path)
	var stored document
	if err != nil || json.Unmarshal(data, &stored) != nil || stored.Version != 1 {
		return nil
	}
	hours := slices.DeleteFunc(stored.Hours, func(h Hour) bool { return h.Hour <= 0 || h.Upload < 0 || h.Download < 0 })
	slices.SortFunc(hours, func(a, b Hour) int { return int(a.Hour - b.Hour) })
	return slices.CompactFunc(hours, func(a, b Hour) bool { return a.Hour == b.Hour })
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
