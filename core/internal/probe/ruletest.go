package probe

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/VOD-Studio/ArkClash/core/internal/ctrl"
	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/component/resolver"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

const (
	ruleTestRequestLimit = 4 << 10
	ruleTestTimeout      = 5 * time.Second
	ruleTestDNSTimeout   = 2500 * time.Millisecond
)

type RuleTestRequest struct {
	Target     string `json:"target"`
	ResolveDNS *bool  `json:"resolveDns,omitempty"`
}

type RuleTestResponse struct {
	Target      string   `json:"target"`
	Host        string   `json:"host"`
	Port        uint16   `json:"port"`
	Mode        string   `json:"mode"`
	RuleType    string   `json:"ruleType"`
	RulePayload string   `json:"rulePayload"`
	RuleIndex   int      `json:"ruleIndex"`
	RuleTotal   int      `json:"ruleTotal"`
	Adapter     string   `json:"adapter"`
	Chain       []string `json:"chain"`
	ResolvedIP  string   `json:"resolvedIp"`
	DNSMode     string   `json:"dnsMode"`
	DNSError    string   `json:"dnsError"`
	Blocked     bool     `json:"blocked"`
	Direct      bool     `json:"direct"`
	Delay       int64    `json:"delay"`
	BootID      string   `json:"bootId"`
	Revision    uint64   `json:"revision"`
}

func parseRuleTestTarget(raw string) (host string, dstIP netip.Addr, port uint16, err error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" || len(trimmed) > 512 {
		return "", netip.Addr{}, 0, errors.New("invalid_rule_test_target")
	}
	for i := range len(trimmed) {
		if trimmed[i] <= ' ' || trimmed[i] == 127 {
			return "", netip.Addr{}, 0, errors.New("invalid_rule_test_target")
		}
	}
	port = 443
	candidate := trimmed
	if strings.Contains(trimmed, "://") {
		parsed, parseErr := url.Parse(trimmed)
		if parseErr != nil || parsed.Hostname() == "" {
			return "", netip.Addr{}, 0, errors.New("invalid_rule_test_target")
		}
		candidate = parsed.Hostname()
		if parsed.Port() != "" {
			p, pErr := strconv.ParseUint(parsed.Port(), 10, 16)
			if pErr != nil || p == 0 {
				return "", netip.Addr{}, 0, errors.New("invalid_rule_test_target")
			}
			port = uint16(p)
		} else if strings.EqualFold(parsed.Scheme, "http") {
			port = 80
		}
	} else {
		// 去掉路径段，仅保留主机与可选端口。
		if slash := strings.IndexByte(candidate, '/'); slash >= 0 {
			candidate = candidate[:slash]
		}
		if addr, addrErr := netip.ParseAddr(candidate); addrErr == nil {
			return "", addr, port, nil
		}
		if h, pStr, splitErr := net.SplitHostPort(candidate); splitErr == nil {
			p, pErr := strconv.ParseUint(pStr, 10, 16)
			if pErr != nil || p == 0 || h == "" {
				return "", netip.Addr{}, 0, errors.New("invalid_rule_test_target")
			}
			candidate = h
			port = uint16(p)
		}
	}
	candidate = strings.TrimSuffix(strings.Trim(candidate, "[]"), ".")
	if candidate == "" {
		return "", netip.Addr{}, 0, errors.New("invalid_rule_test_target")
	}
	if addr, addrErr := netip.ParseAddr(candidate); addrErr == nil {
		return "", addr, port, nil
	}
	return candidate, netip.Addr{}, port, nil
}

func readRuleTestRequest(r *http.Request) (RuleTestRequest, error) {
	var req RuleTestRequest
	body, err := io.ReadAll(io.LimitReader(r.Body, ruleTestRequestLimit+1))
	if err != nil || len(body) > ruleTestRequestLimit {
		return req, errors.New("invalid_rule_test_request")
	}
	dec := json.NewDecoder(bytes.NewReader(body))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		return req, errors.New("invalid_rule_test_request")
	}
	if err := dec.Decode(&struct{}{}); err != io.EOF {
		return req, errors.New("invalid_rule_test_request")
	}
	return req, nil
}

// ServeRuleTest 按当前内核配置干跑规则匹配与可选 DNS 解析，不建立实际连接。
func (h *Handler) ServeRuleTest(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		ctrl.WriteError(w, r, http.StatusMethodNotAllowed, errors.New("invalid_rule_test_method"))
		return
	}
	req, err := readRuleTestRequest(r)
	if err != nil {
		ctrl.WriteError(w, r, http.StatusBadRequest, err)
		return
	}
	host, dstIP, port, err := parseRuleTestTarget(req.Target)
	if err != nil {
		ctrl.WriteError(w, r, http.StatusBadRequest, err)
		return
	}
	start := h.observe()
	if !start.Running {
		ctrl.WriteError(w, r, http.StatusConflict, errors.New("rule_test_not_ready"))
		return
	}
	select {
	case h.slots <- struct{}{}:
		defer func() { <-h.slots }()
	default:
		ctrl.WriteError(w, r, http.StatusTooManyRequests, errors.New("probe_capacity"))
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), ruleTestTimeout)
	defer cancel()
	metadata := &C.Metadata{
		NetWork: C.TCP,
		Type:    C.INNER,
		DNSMode: C.DNSNormal,
		Host:    host,
		DstIP:   dstIP,
		DstPort: port,
		Process: C.MihomoName,
	}
	started := time.Now()
	matched, err := tunnel.ArkClashMatch(ctx, metadata)
	if err != nil {
		ctrl.WriteError(w, r, http.StatusServiceUnavailable, errors.New("rule_test_failed"))
		return
	}

	resolveDNS := req.ResolveDNS == nil || *req.ResolveDNS
	resolvedIP := matched.ResolvedIP
	dnsError := ""
	if resolveDNS && !matched.Blocked && resolvedIP == "" && host != "" {
		dnsCtx, dnsCancel := context.WithTimeout(resolver.WithInitiator(ctx, resolver.InitiatorRule), ruleTestDNSTimeout)
		ip, resolveErr := resolver.ResolveIP(dnsCtx, host)
		dnsCancel()
		if resolveErr != nil {
			dnsError = resolveErr.Error()
		} else if ip.IsValid() {
			resolvedIP = ip.String()
		}
	}
	delay := time.Since(started).Milliseconds()
	if r.Context().Err() != nil {
		return
	}
	current := h.observe()
	if !current.Running || current.BootID != start.BootID || current.Revision != start.Revision {
		ctrl.WriteError(w, r, http.StatusConflict, errors.New("rule_test_runtime_changed"))
		return
	}
	displayHost := host
	if displayHost == "" && dstIP.IsValid() {
		displayHost = dstIP.String()
	}
	chain := matched.Chain
	if chain == nil {
		chain = []string{}
	}
	render.JSON(w, r, RuleTestResponse{
		Target:      strings.TrimSpace(req.Target),
		Host:        displayHost,
		Port:        port,
		Mode:        matched.Mode,
		RuleType:    matched.RuleType,
		RulePayload: matched.RulePayload,
		RuleIndex:   matched.RuleIndex,
		RuleTotal:   matched.RuleTotal,
		Adapter:     matched.Adapter,
		Chain:       chain,
		ResolvedIP:  resolvedIP,
		DNSMode:     matched.DNSMode,
		DNSError:    dnsError,
		Blocked:     matched.Blocked,
		Direct:      matched.Direct,
		Delay:       delay,
		BootID:      start.BootID,
		Revision:    start.Revision,
	})
}
