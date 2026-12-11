package engine

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	corecfg "github.com/VOD-Studio/ArkClash/core/internal/config"
	"github.com/VOD-Studio/ArkClash/core/internal/ruletunnel"
	"github.com/metacubex/http"
)

const (
	MuninReportLimit = 64 << 10
	muninReportURL   = "https://munin.rua.plus/v1/projects/arkclash/reports"
	muninTestURL     = "https://munin.rua.plus/v1/projects/arkclash-test/reports"
	muninReplyLimit  = 4096
)

type muninFrame struct {
	Type       string  `json:"type"`
	Module     *string `json:"module"`
	RelativePC *string `json:"relative_pc"`
	ELFBuildID *string `json:"elf_build_id"`
	Line       *uint32 `json:"line"`
	Column     *uint32 `json:"column"`
	Function   *string `json:"function"`
	File       *string `json:"file"`
}

type muninReport struct {
	SchemaVersion int       `json:"schema_version"`
	EventID       string    `json:"event_id"`
	OccurredAt    time.Time `json:"occurred_at"`
	IncidentID    *string   `json:"incident_id"`
	Kind          string    `json:"kind"`
	Source        string    `json:"source"`
	Process       string    `json:"process"`
	Build         struct {
		AppVersion string  `json:"app_version"`
		ABI        string  `json:"abi"`
		OSAPI      uint16  `json:"os_api"`
		ReleaseID  *string `json:"release_id"`
	} `json:"build"`
	Signal *struct {
		Number uint8 `json:"number"`
		Code   int32 `json:"code"`
	} `json:"signal"`
	Frames []muninFrame `json:"frames"`
}

type MuninReply struct {
	Status     int    `json:"status"`
	RetryAfter string `json:"retry_after,omitempty"`
	Body       string `json:"body"`
}

func muninConsentSince(home string, testProject bool) int64 {
	name := "munin-since"
	if testProject {
		name = "munin-test-since"
	}
	file, err := os.Open(filepath.Join(home, name))
	if err != nil {
		return 0
	}
	defer file.Close()
	text, err := io.ReadAll(io.LimitReader(file, 33))
	if err != nil || len(text) > 32 {
		return 0
	}
	since := strings.TrimSpace(string(text))
	ms, err := strconv.ParseInt(since, 10, 64)
	if err != nil || len(since) != 13 || ms < 1_000_000_000_000 || ms > time.Now().UnixMilli() {
		return 0
	}
	return ms
}

func (e *Engine) SendMuninReport(ctx context.Context, body []byte) (MuninReply, int, error) {
	view := e.View()
	if view == nil {
		return MuninReply{}, http.StatusForbidden, errors.New("munin_disabled")
	}
	since := muninConsentSince(view.HomeDir, view.MuninTest)
	if since == 0 {
		return MuninReply{}, http.StatusForbidden, errors.New("munin_disabled")
	}
	if !view.Status.Running || view.Status.Forward != "running" {
		return MuninReply{}, http.StatusServiceUnavailable, errors.New("munin_route_unavailable")
	}
	var report muninReport
	if len(body) > MuninReportLimit || corecfg.DecodeSettings(bytes.NewReader(body), &report) != nil ||
		report.SchemaVersion != 1 || report.EventID == "" || report.OccurredAt.IsZero() ||
		report.Frames == nil || len(report.Frames) > 64 {
		return MuninReply{}, http.StatusBadRequest, errors.New("munin_invalid_report")
	}
	if report.OccurredAt.UnixMilli() < since {
		return MuninReply{}, http.StatusForbidden, errors.New("munin_disabled")
	}
	if !e.muninBusy.CompareAndSwap(false, true) {
		return MuninReply{}, http.StatusTooManyRequests, errors.New("munin_busy")
	}
	defer e.muninBusy.Store(false)
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	routeCurrent := func() bool {
		return e.subscriptionRouteCurrent(&view.Status) && muninConsentSince(view.HomeDir, view.MuninTest) == since
	}
	ctx, stop := ruletunnel.RequestContext(ctx, &ruletunnel.RoutePolicy{StillCurrent: routeCurrent})
	defer stop()
	transport, err := ruletunnel.NewTransport()
	if err == nil {
		defer transport.CloseIdleConnections()
		var reply MuninReply
		target := muninReportURL
		if view.MuninTest {
			target = muninTestURL
		}
		reply, err = sendMunin(ctx, transport, target, body)
		if err == nil {
			return reply, http.StatusOK, nil
		}
	}
	return MuninReply{}, http.StatusServiceUnavailable, errors.New("munin_request_failed")
}

func sendMunin(ctx context.Context, transport http.RoundTripper, target string, body []byte) (MuninReply, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, target, bytes.NewReader(body))
	if err != nil {
		return MuninReply{}, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	client := &http.Client{Transport: transport, CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
		return http.ErrUseLastResponse
	}}
	response, err := client.Do(req)
	if err != nil {
		return MuninReply{}, err
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, muninReplyLimit+1))
	if err != nil {
		return MuninReply{}, err
	}
	if len(data) > muninReplyLimit {
		return MuninReply{}, errors.New("munin_reply_too_large")
	}
	return MuninReply{
		Status: response.StatusCode, RetryAfter: response.Header.Get("Retry-After"), Body: string(data),
	}, nil
}
