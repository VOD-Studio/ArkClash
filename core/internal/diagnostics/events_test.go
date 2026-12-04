package diagnostics

import (
	"bufio"
	"encoding/json"
	"os"
	"path/filepath"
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
	events.Bind(home, "run-1")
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
	events.Bind(home, "")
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
	events.Bind(home, "")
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
