package probe

import (
	"bytes"
	"encoding/json"
	"testing"

	"github.com/metacubex/http"
	"github.com/metacubex/http/httptest"
)

func TestParseRuleTestTarget(t *testing.T) {
	cases := []struct {
		raw      string
		wantHost string
		wantIP   string
		wantPort uint16
		wantErr  bool
	}{
		{raw: "www.youtube.com", wantHost: "www.youtube.com", wantPort: 443},
		{raw: "api.openai.com:8443", wantHost: "api.openai.com", wantPort: 8443},
		{raw: "http://example.com/path", wantHost: "example.com", wantPort: 80},
		{raw: "https://github.com/VOD-Studio/ArkClash", wantHost: "github.com", wantPort: 443},
		{raw: "1.1.1.1", wantIP: "1.1.1.1", wantPort: 443},
		{raw: "1.1.1.1:53", wantIP: "1.1.1.1", wantPort: 53},
		{raw: "[2001:4860:4860::8888]:443", wantIP: "2001:4860:4860::8888", wantPort: 443},
		{raw: "2001:4860:4860::8888", wantIP: "2001:4860:4860::8888", wantPort: 443},
		{raw: "", wantErr: true},
		{raw: "bad host", wantErr: true},
		{raw: "example.com:99999", wantErr: true},
	}
	for _, tc := range cases {
		host, ip, port, err := parseRuleTestTarget(tc.raw)
		if tc.wantErr {
			if err == nil {
				t.Fatalf("parseRuleTestTarget(%q) succeeded unexpectedly", tc.raw)
			}
			continue
		}
		if err != nil {
			t.Fatalf("parseRuleTestTarget(%q) error = %v", tc.raw, err)
		}
		gotIP := ""
		if ip.IsValid() {
			gotIP = ip.String()
		}
		if host != tc.wantHost || gotIP != tc.wantIP || port != tc.wantPort {
			t.Fatalf("parseRuleTestTarget(%q) = (%q, %q, %d), want (%q, %q, %d)",
				tc.raw, host, gotIP, port, tc.wantHost, tc.wantIP, tc.wantPort)
		}
	}
}

func TestServeRuleTestRejectsInvalidAndStoppedRuntime(t *testing.T) {
	handler := NewHandler(func() RuntimeToken {
		return RuntimeToken{Running: false}
	})
	body, _ := json.Marshal(RuleTestRequest{Target: "www.youtube.com"})
	req := httptest.NewRequest(http.MethodPost, "/arkclash/rule-test", bytes.NewReader(body))
	rec := httptest.NewRecorder()
	handler.ServeRuleTest(rec, req)
	if rec.Code != http.StatusConflict {
		t.Fatalf("stopped runtime status = %d, want %d", rec.Code, http.StatusConflict)
	}

	reqBad := httptest.NewRequest(http.MethodPost, "/arkclash/rule-test", bytes.NewReader([]byte(`{"target":" "}`)))
	recBad := httptest.NewRecorder()
	handler.ServeRuleTest(recBad, reqBad)
	if recBad.Code != http.StatusBadRequest {
		t.Fatalf("blank target status = %d, want %d", recBad.Code, http.StatusBadRequest)
	}
}
