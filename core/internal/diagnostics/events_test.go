package diagnostics

import (
	"bufio"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime/debug"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/log"
)

func readEventLines(t *testing.T, path string) []eventLine {
	t.Helper()
	file, err := os.Open(path)
	if err != nil {
		t.Fatalf("open %s: %v", path, err)
	}
	defer file.Close()
	var lines []eventLine
	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		var line eventLine
		if err := json.Unmarshal(scanner.Bytes(), &line); err != nil {
			t.Fatalf("invalid line %q: %v", scanner.Text(), err)
		}
		lines = append(lines, line)
	}
	return lines
}

// 事件文件存原文：只遮凭据、缩短沙箱路径；链接与地址留给界面按脱敏开关处理。
func TestEventLogKeepsTextButMasksCredentials(t *testing.T) {
	home := t.TempDir()
	events := NewEventLog()
	events.Record("info", "ignored_before_bind", EventFields{})
	events.Bind(home, "run-1", nil)
	events.Record("error", "core_start_failed", EventFields{
		Duration: 1500 * time.Millisecond,
		Message:  "parse " + home + "/profiles/p1.yaml: fetch https://sub.example/token?x=1 failed via 1.2.3.4:443 password=hunter2",
		Values:   map[string]any{"stage": "parse_config", "profile": true, "count": 3, "skip": 1.5},
	})
	lines := readEventLines(t, filepath.Join(home, "logs", "core.jsonl"))
	if len(lines) != 1 {
		t.Fatalf("lines = %d, want 1 (records before Bind are dropped)", len(lines))
	}
	line := lines[0]
	if line.Source != "core" || line.Level != "error" || line.Event != "core_start_failed" || line.Run != "run-1" {
		t.Fatalf("unexpected header %+v", line)
	}
	if line.Elapsed == nil || *line.Elapsed != 1500 {
		t.Fatalf("elapsed = %v, want 1500", line.Elapsed)
	}
	for _, leaked := range []string{home, "hunter2", "token=x"} {
		if strings.Contains(line.Message, leaked) {
			t.Fatalf("message leaks %q: %s", leaked, line.Message)
		}
	}
	for _, kept := range []string{"sub.example", "1.2.3.4:443"} {
		if !strings.Contains(line.Message, kept) {
			t.Fatalf("message should keep %q: %s", kept, line.Message)
		}
	}
	if !strings.Contains(line.Message, "~/profiles/p1.yaml") {
		t.Fatalf("sandbox path should be shortened: %s", line.Message)
	}
	if line.Values["stage"] != "parse_config" || line.Values["profile"] != true || line.Values["count"] != float64(3) {
		t.Fatalf("values = %#v", line.Values)
	}
	if _, ok := line.Values["skip"]; ok {
		t.Fatalf("float values must be dropped: %#v", line.Values)
	}
}

func TestEventLogRotatesAtLimit(t *testing.T) {
	home := t.TempDir()
	events := NewEventLog()
	events.Bind(home, "", nil)
	filler := strings.Repeat("x", 200)
	for i := 0; i < eventFileLimit/200+20; i++ {
		events.Record("info", "core_stage", EventFields{Values: map[string]any{"stage": filler}})
	}
	path := filepath.Join(home, "logs", "core.jsonl")
	rotated, err := os.Stat(path + ".1")
	if err != nil {
		t.Fatalf("rotated file missing: %v", err)
	}
	if rotated.Size() < eventFileLimit {
		t.Fatalf("rotated size = %d, want >= %d", rotated.Size(), eventFileLimit)
	}
	current, err := os.Stat(path)
	if err != nil || current.Size() >= eventFileLimit {
		t.Fatalf("current file should restart small: %v %v", current, err)
	}
}

func TestEventLogCapturesOnlyWarningsWithinWindow(t *testing.T) {
	home := t.TempDir()
	events := NewEventLog()
	events.Bind(home, "", nil)
	stop := events.CaptureWarnings("core_start_log")
	log.Infoln("[ArkClash] core started")
	for i := 0; i < eventWindowLimit+5; i++ {
		log.Warnln("initial provider failed: %s password=%s", "https://sub.example/path", "hunter2")
	}
	stop()
	log.Errorln("after window")
	lines := readEventLines(t, filepath.Join(home, "logs", "core.jsonl"))
	if len(lines) != eventWindowLimit {
		t.Fatalf("captured = %d, want %d", len(lines), eventWindowLimit)
	}
	for _, line := range lines {
		if line.Event != "core_start_log" || line.Level != "warning" {
			t.Fatalf("unexpected captured line %+v", line)
		}
		if !strings.Contains(line.Message, "sub.example/path") || strings.Contains(line.Message, "hunter2") {
			t.Fatalf("captured log should keep url and mask password: %s", line.Message)
		}
	}
}

// 上次崩溃留下的原文在新进程绑定目录时归档，当前文件清空后重新挂为崩溃输出；归档只留最近几份。
func TestEventLogArchivesCrashOutput(t *testing.T) {
	home := t.TempDir()
	logs := filepath.Join(home, "logs")
	if err := os.MkdirAll(logs, 0o700); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < crashArchiveLimit; i++ {
		name := filepath.Join(logs, "core-crash-100000000000"+string(rune('0'+i))+".txt")
		if err := os.WriteFile(name, []byte("old"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	current := filepath.Join(logs, crashFileName)
	if err := os.WriteFile(current, []byte("panic: boom\n\ngoroutine 1 [running]:\nmain.f()\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	events := NewEventLog()
	events.Bind(home, "", nil)
	t.Cleanup(func() { _ = debug.SetCrashOutput(nil, debug.CrashOptions{}) })
	if info, err := os.Stat(current); err != nil || info.Size() != 0 {
		t.Fatalf("current crash file must be re-armed empty: %v %v", info, err)
	}
	archives, _ := filepath.Glob(filepath.Join(logs, "core-crash-*.txt"))
	if len(archives) != crashArchiveLimit {
		t.Fatalf("archives = %v, want %d", archives, crashArchiveLimit)
	}
	newest, err := os.ReadFile(archives[len(archives)-1])
	if err != nil || !strings.HasPrefix(string(newest), "panic: boom") {
		t.Fatalf("newest archive = %q, %v", newest, err)
	}
}

// 调试标记只触发一次：读到即删除，记一条事件，延时后按内容选择崩溃方式。
func TestEventLogCrashTestMarkerIsOneShot(t *testing.T) {
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, crashTestMarker), []byte("abort\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	modes := make(chan string, 2)
	events := NewEventLog()
	events.crash = func(mode string) { modes <- mode }
	events.crashDelay = 0
	events.Bind(home, "run-crash", nil)
	t.Cleanup(func() { _ = debug.SetCrashOutput(nil, debug.CrashOptions{}) })
	select {
	case mode := <-modes:
		if mode != "abort" {
			t.Fatalf("mode = %q", mode)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("crash test did not fire")
	}
	if _, err := os.Stat(filepath.Join(home, crashTestMarker)); !os.IsNotExist(err) {
		t.Fatalf("marker must be consumed: %v", err)
	}
	lines := readEventLines(t, filepath.Join(home, "logs", "core.jsonl"))
	if len(lines) != 1 || lines[0].Event != "core_crash_test" || lines[0].Values["mode"] != "abort" || lines[0].Run != "run-crash" {
		t.Fatalf("lines = %+v", lines)
	}
	other := t.TempDir()
	events.Bind(other, "", nil)
	events.Bind(home, "", nil)
	select {
	case mode := <-modes:
		t.Fatalf("marker fired twice: %s", mode)
	case <-time.After(100 * time.Millisecond):
	}
}

func TestCrashHostIdentityFollowsGoOutputAcrossRestart(t *testing.T) {
	home := t.TempDir()
	path := filepath.Join(home, "logs", crashFileName)
	log := NewEventLog()
	log.Bind(home, "", &CrashHostBuild{AppVersion: "0.7.3.1", OSAPI: 26})
	t.Cleanup(func() { _ = debug.SetCrashOutput(nil, debug.CrashOptions{}) })
	var host crashHost
	metadata, err := os.ReadFile(crashHostPath(path))
	if err != nil || json.Unmarshal(metadata, &host) != nil || len(host.IncidentID) != 36 ||
		host.PID != os.Getpid() || host.AppVersion != "0.7.3.1" || host.OSAPI != 26 || host.StartedAt == 0 {
		t.Fatalf("invalid host metadata: %+v (%v)", host, err)
	}
	if err := os.WriteFile(path, []byte("panic: fixture\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	restarted := NewEventLog()
	restarted.Bind(home, "", &CrashHostBuild{AppVersion: "0.7.3", OSAPI: 26})
	archives, err := filepath.Glob(filepath.Join(home, "logs", "core-crash-*.txt"))
	if err != nil || len(archives) != 1 {
		t.Fatalf("archived crashes: %v (%v)", archives, err)
	}
	archived, err := os.ReadFile(crashHostPath(archives[0]))
	if err != nil || string(archived) != string(metadata) {
		t.Fatal("archived crash lost its original host identity")
	}
	current, err := os.ReadFile(crashHostPath(path))
	if err != nil || string(current) == string(metadata) {
		t.Fatal("new host did not get a new crash identity")
	}
}
