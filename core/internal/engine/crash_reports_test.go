package engine

import (
	"context"
	"io"
	"sync/atomic"
	"testing"

	"github.com/metacubex/http"
	"github.com/metacubex/http/httptest"
)

func TestMuninDisabledByDefault(t *testing.T) {
	e := New()
	_, status, err := e.SendMuninTestReport(context.Background(), nil)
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
