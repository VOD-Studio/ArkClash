// Package subfetch 提供订阅下载、正文处理与 rule-provider 预下载能力，不接触核心互斥锁。
package subfetch

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/VOD-Studio/ArkClash/core/internal/ruletunnel"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"
)

// DefaultUserAgent 以当前编译进内核的 mihomo 版本号生成默认订阅 UA，避免面板按旧版 Clash 过滤新协议。
func DefaultUserAgent() string {
	version := strings.TrimPrefix(strings.TrimSpace(constant.Version), "v")
	if version == "" {
		return "clash.meta mihomo ArkClash"
	}
	return fmt.Sprintf("clash.meta/%s mihomo/%s ArkClash", version, version)
}

// 经内核下载的订阅最大字节数，超过就算失败，防止异常响应占满内存。
const Limit = 64 << 20

type Request struct {
	URL          string            `json:"url"`
	Header       map[string]string `json:"header"`
	Path         string            `json:"path"`       // 响应体写到这里，必须在配置目录下
	SourcePath   string            `json:"sourcePath"` // 系统已下载的临时正文，有值时只处理本地文件。
	TimeoutMs    int               `json:"timeoutMs"`  // 整个请求的上限
	MaxBytes     int64             `json:"maxBytes"`
	AgeSecretKey *string           `json:"ageSecretKey"` // 普通订阅传空串，加密订阅传私钥，其他资源省略。
	Route        *Route            `json:"route"`
}

type Route struct {
	BootID          string `json:"bootId"`
	ForwardRevision uint64 `json:"forwardRevision"`
}

type Result struct {
	Status int               `json:"status"`
	Header map[string]string `json:"header,omitempty"` // 键为小写，只保留第一个值
	Error  string            `json:"error,omitempty"`
}

// RuntimeView 为单次下载/预检提供无锁只读的运行状态与代次校验回调。
type RuntimeView struct {
	Running      bool
	HomeDir      string
	Forward      string
	Route        Route
	StillCurrent func() bool
}

// CheckProfilePath 校验落盘路径仅允许位于 profiles 或 profile-work 目录下。
func CheckProfilePath(home, path string) error {
	if home == "" {
		return errors.New("invalid_profile_path")
	}
	dir := filepath.Dir(filepath.Clean(path))
	if dir != filepath.Join(home, "profiles") && dir != filepath.Join(home, "profile-work") {
		return errors.New("invalid_profile_path")
	}
	return nil
}

func Fetch(req Request, observe func() RuntimeView) (result Result) {
	view := observe()
	if !view.Running {
		return Result{Error: "core is not running"}
	}
	if req.Route != nil && *req.Route != view.Route {
		return Result{Error: "canceled"}
	}
	if err := CheckProfilePath(view.HomeDir, req.Path); err != nil {
		return Result{Error: err.Error()}
	}
	limit := int64(Limit)
	if req.MaxBytes > 0 && req.MaxBytes < limit {
		limit = req.MaxBytes
	}
	var policy *ruletunnel.RoutePolicy
	if req.AgeSecretKey != nil {
		defer func() {
			if view.StillCurrent != nil && !view.StillCurrent() {
				if result.Status == http.StatusOK {
					_ = os.Remove(req.Path)
				}
				result = Result{Error: "canceled"}
			}
		}()
		if req.SourcePath != "" && (view.Forward == "stopped" || view.Forward == "paused") {
			if req.SourcePath != req.Path+".download" || req.Route == nil {
				return Result{Error: "invalid_profile_path"}
			}
			if err := prepareLocal(req.SourcePath, req.Path, *req.AgeSecretKey, limit); err != nil {
				return Result{Error: err.Error()}
			}
			return Result{Status: http.StatusOK}
		}
		if req.SourcePath != "" || view.Forward != "running" {
			return Result{Error: "busy"}
		}
		policy = &ruletunnel.RoutePolicy{StillCurrent: view.StillCurrent}
	}
	if req.TimeoutMs <= 0 || req.TimeoutMs > 20000 {
		req.TimeoutMs = 20000
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(req.TimeoutMs)*time.Millisecond)
	defer cancel()
	ctx, finishRuleRequest := ruletunnel.RequestContext(ctx, policy)
	defer finishRuleRequest()

	request, err := http.NewRequestWithContext(ctx, http.MethodGet, req.URL, nil)
	if err != nil {
		return Result{Error: "invalid_url"}
	}
	for key, item := range req.Header {
		request.Header.Set(key, item)
	}
	if request.Header.Get("User-Agent") == "" {
		request.Header.Set("User-Agent", DefaultUserAgent())
	}
	transport, err := ruletunnel.NewTransport()
	if err != nil {
		return Result{Error: "tls"}
	}
	if policy != nil {
		// 订阅的连接、TLS 握手和响应体共用请求期限。
		transport.TLSHandshakeTimeout = 0
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport}
	resp, err := client.Do(request)
	if err != nil {
		// url.Error 会带上完整链接，订阅链接不能出现在错误信息里（AGENTS.md「安全」）。
		var urlErr *url.Error
		if errors.As(err, &urlErr) {
			err = urlErr.Err
		}
		log.Warnln("[ArkClash] subscription fetch failed: %s", describeFetchError(err))
		return Result{Error: err.Error()}
	}
	defer resp.Body.Close()

	result = Result{Status: resp.StatusCode, Header: map[string]string{}}
	for k, v := range resp.Header {
		if len(v) > 0 {
			result.Header[strings.ToLower(k)] = v[0]
		}
	}
	if resp.StatusCode != http.StatusOK {
		log.Warnln("[ArkClash] subscription fetch returned HTTP %d", resp.StatusCode)
		return result
	}
	if req.AgeSecretKey != nil {
		err = writeSubscription(req.Path, resp.Body, *req.AgeSecretKey, limit)
	} else {
		err = WriteBody(req.Path, resp.Body, limit)
	}
	if err != nil {
		return Result{Error: err.Error()}
	}
	return result
}

func WriteBody(path string, body io.Reader, limit int64) error {
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	n, err := io.Copy(f, io.LimitReader(body, limit+1))
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err == nil && n > limit {
		err = errors.New("response too large")
	}
	if err != nil {
		_ = os.Remove(path)
	}
	return err
}

// describeFetchError 提取不含域名、IP 与链接的错误类别，供日志排查订阅刷新失败。
func describeFetchError(err error) string {
	if err == nil {
		return "none"
	}
	switch {
	case errors.Is(err, context.DeadlineExceeded):
		return "deadline_exceeded"
	case errors.Is(err, context.Canceled):
		return "canceled"
	case errors.Is(err, io.EOF):
		return "eof"
	case errors.Is(err, io.ErrUnexpectedEOF):
		return "unexpected_eof"
	}
	var dnsErr *net.DNSError
	if errors.As(err, &dnsErr) {
		switch {
		case dnsErr.IsTimeout:
			return "dns_timeout"
		case dnsErr.IsNotFound:
			return "dns_not_found"
		default:
			return "dns_error"
		}
	}
	var certErr x509.UnknownAuthorityError
	if errors.As(err, &certErr) {
		return "tls_unknown_authority"
	}
	var hostErr x509.HostnameError
	if errors.As(err, &hostErr) {
		return "tls_hostname_mismatch"
	}
	var invalidCertErr x509.CertificateInvalidError
	if errors.As(err, &invalidCertErr) {
		return fmt.Sprintf("tls_cert_invalid(%d)", invalidCertErr.Reason)
	}
	var recordErr tls.RecordHeaderError
	if errors.As(err, &recordErr) {
		return "tls_record_header_error"
	}
	var alertErr tls.AlertError
	if errors.As(err, &alertErr) {
		return fmt.Sprintf("tls_alert(%s)", alertErr.Error())
	}
	var errno syscall.Errno
	if errors.As(err, &errno) {
		return fmt.Sprintf("syscall(%s)", errno.Error())
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		return "net_timeout"
	}
	return fmt.Sprintf("%T", err)
}
