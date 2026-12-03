package usage

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

type meter struct {
	upload, download int64
	now              time.Time
}

func (m *meter) recorder() *Recorder {
	return New(Options{
		Total: func() (int64, int64) { return m.upload, m.download },
		Now:   func() time.Time { return m.now },
		// 测试只靠显式停止落盘。
		FlushInterval: time.Hour,
	})
}

func stored(t *testing.T, home string) []Hour {
	t.Helper()
	return load(filepath.Join(home, FileName))
}

func TestRecorderAccumulatesDeltasByHourAcrossRestarts(t *testing.T) {
	home := t.TempDir()
	m := &meter{upload: 1000, download: 5000, now: time.Unix(3600*500000, 0)}
	r := m.recorder()
	r.Start(home)
	m.upload, m.download = 1300, 5900
	r.session().snapshot()
	m.now = m.now.Add(time.Hour)
	m.upload, m.download = 1400, 6000
	r.Stop()()
	hours := stored(t, home)
	want := []Hour{{Hour: 500000, Upload: 300, Download: 900}, {Hour: 500001, Upload: 100, Download: 100}}
	if len(hours) != 2 || hours[0] != want[0] || hours[1] != want[1] {
		t.Fatalf("hours = %+v, want %+v", hours, want)
	}
	// 内核停止期间累计值的变化不计入；重启后接着同一个小时累加。
	m.upload, m.download = 9000, 9000
	r.Start(home)
	m.upload, m.download = 9001, 9002
	r.Stop()()
	hours = stored(t, home)
	if len(hours) != 2 || hours[1] != (Hour{Hour: 500001, Upload: 101, Download: 102}) {
		t.Fatalf("hours after restart = %+v", hours)
	}
}

func TestRecorderTreatsSmallerTotalAsResetAndPrunesOldHours(t *testing.T) {
	home := t.TempDir()
	m := &meter{upload: 100, download: 100, now: time.Unix(3600*500000, 0)}
	r := m.recorder()
	r.Start(home)
	m.upload, m.download = 150, 150
	r.session().snapshot()
	m.now = m.now.Add(retainHours * time.Hour)
	m.upload, m.download = 7, 8
	r.Stop()()
	hours := stored(t, home)
	if len(hours) != 1 || hours[0] != (Hour{Hour: 500000 + retainHours, Upload: 7, Download: 8}) {
		t.Fatalf("hours = %+v", hours)
	}
}

func TestRecorderSkipsWritesWithoutTrafficAndRecoversFromDamagedFile(t *testing.T) {
	home := t.TempDir()
	m := &meter{now: time.Unix(3600*500000, 0)}
	r := m.recorder()
	r.Start(home)
	r.Stop()()
	if _, err := os.Stat(filepath.Join(home, FileName)); !os.IsNotExist(err) {
		t.Fatalf("idle recorder wrote the file: %v", err)
	}
	if err := os.WriteFile(filepath.Join(home, FileName), []byte("{broken"), 0o600); err != nil {
		t.Fatal(err)
	}
	r.Start(home)
	m.download = 10
	r.Stop()()
	if hours := stored(t, home); len(hours) != 1 || hours[0].Download != 10 {
		t.Fatalf("hours = %+v", hours)
	}
}
