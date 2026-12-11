package engine

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/http"
	"github.com/metacubex/http/httptest"
)

func TestMuninDisabledByDefault(t *testing.T) {
	e := New()
	_, status, err := e.SendMuninReport(context.Background(), nil)
	if status != http.StatusForbidden || err == nil {
		t.Fatalf("disabled report: status=%d err=%v", status, err)
	}
}

func TestMuninRelayDoesNotRedirectOrForwardCredentials(t *testing.T) {
	var calls atomic.Int32
	body := `{"schema_version":1}`
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		data, err := io.ReadAll(r.Body)
		if err != nil || string(data) != body || r.Method != http.MethodPost || r.URL.Path != "/reports" ||
			r.Header.Get("Content-Type") != "application/json" || r.Header.Get("Authorization") != "" {
			t.Errorf("unexpected relay request: %s %s (%v)", r.Method, r.URL.Path, err)
		}
		w.Header().Set("Location", "/redirected")
		w.Header().Set("Retry-After", "31")
		w.WriteHeader(http.StatusTemporaryRedirect)
	}))
	defer server.Close()
	reply, err := sendMunin(context.Background(), server.Client().Transport, server.URL+"/reports", []byte(body))
	if err != nil || reply.Status != 307 || reply.RetryAfter != "31" || calls.Load() != 1 {
		t.Fatalf("reply=%+v calls=%d err=%v", reply, calls.Load(), err)
	}
}

func TestMuninConsentIsScopedToTheBuildProject(t *testing.T) {
	home := t.TempDir()
	since := time.Now().Add(-time.Second).UnixMilli()
	timestamp := []byte(strconv.FormatInt(since, 10))
	if err := os.WriteFile(filepath.Join(home, "munin-test-since"), timestamp, 0o600); err != nil {
		t.Fatal(err)
	}
	if got := muninConsentSince(home, false); got != 0 {
		t.Fatalf("release accepted test consent: %d", got)
	}
	if got := muninConsentSince(home, true); got != since {
		t.Fatalf("test consent: %d, want %d", got, since)
	}
	path := filepath.Join(home, "munin-since")
	if err := os.WriteFile(path, timestamp, 0o600); err != nil {
		t.Fatal(err)
	}
	if got := muninConsentSince(home, false); got != since {
		t.Fatalf("release consent: %d, want %d", got, since)
	}
	if err := os.WriteFile(path, []byte("0"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := muninConsentSince(home, false); got != 0 {
		t.Fatalf("release accepted revoked consent: %d", got)
	}
}
