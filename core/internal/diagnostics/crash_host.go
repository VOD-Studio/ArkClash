package diagnostics

import (
	"crypto/rand"
	"encoding/json"
	"fmt"
	"os"
	"runtime"
	"time"
)

type CrashHostBuild struct {
	AppVersion string `json:"appVersion"`
	OSAPI      int    `json:"osApi"`
}

type crashHost struct {
	CrashHostBuild
	IncidentID string `json:"incidentId"`
	PID        int    `json:"pid"`
	StartedAt  int64  `json:"startedAt"`
	ABI        string `json:"abi"`
}

func crashHostPath(path string) string { return path + ".host.json" }

func storeCrashHost(path string, pid int, build CrashHostBuild) {
	if build.AppVersion == "" || build.OSAPI < 1 || build.OSAPI > 255 {
		return
	}
	abi := "arm64-v8a"
	if runtime.GOARCH == "amd64" {
		abi = "x86_64"
	}
	var id [16]byte
	if _, err := rand.Read(id[:]); err != nil {
		return
	}
	id[6] = id[6]&0x0f | 0x40
	id[8] = id[8]&0x3f | 0x80
	host := crashHost{
		CrashHostBuild: build,
		IncidentID:     fmt.Sprintf("%x-%x-%x-%x-%x", id[:4], id[4:6], id[6:8], id[8:10], id[10:]),
		PID:            pid,
		StartedAt:      time.Now().UnixMilli(),
		ABI:            abi,
	}
	data, err := json.Marshal(host)
	if err == nil {
		_ = writeCrashFile(crashHostPath(path), data)
	}
}

func writeCrashFile(path string, data []byte) error {
	tmp := path + ".tmp"
	defer os.Remove(tmp)
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}
