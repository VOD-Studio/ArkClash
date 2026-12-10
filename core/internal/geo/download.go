package geo

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/VOD-Studio/ArkClash/core/internal/ruletunnel"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/component/geodata"
	"github.com/metacubex/mihomo/component/geodata/router"
	"github.com/metacubex/mihomo/component/mmdb"
	"github.com/oschwald/maxminddb-golang"
	"google.golang.org/protobuf/proto"
)

const DownloadLimit = 64 << 20

// 单次 Geo 下载的空闲超时：等待响应头或读流超过该时长无新字节时判为超时，
// 持续有数据到达时不会因固定总时长中断；同时保留总时长硬上限兜底。
var DownloadTimeout = 60 * time.Second

type geoContextReader struct {
	ctx    context.Context
	reader io.Reader
	onRead func(int)
}

func (reader geoContextReader) Read(buffer []byte) (int, error) {
	if err := reader.ctx.Err(); err != nil {
		return 0, err
	}
	n, err := reader.reader.Read(buffer)
	if reader.onRead != nil && n > 0 {
		reader.onRead(n)
	}
	return n, err
}

func (m *Manager) reportDownload(job *geoJob, received, total int64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.jobValidLocked(job) {
		return
	}
	item := &m.items[geoIndex(job.id)]
	if item.ReceivedBytes != received || item.TotalBytes != total {
		item.ReceivedBytes, item.TotalBytes = received, total
		m.publishLocked()
	}
}

func geoContextError(ctx context.Context) error {
	if errors.Is(context.Cause(ctx), context.DeadlineExceeded) {
		return errors.New("geo_timeout")
	}
	return errors.New("geo_canceled")
}

func (m *Manager) jobValidLocked(job *geoJob) bool {
	return !m.closed && job.bootID == m.bootID && job.ctx.Err() == nil && m.jobs[job.id] == job && m.settings.source(job.id) == job.source
}

// 开始尝试先落盘时间戳；下载失败也不能令调度器立即再次唤醒。
func (m *Manager) beginAttempt(job *geoJob) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.jobValidLocked(job) {
		return errors.New("geo_canceled")
	}
	item := &m.items[geoIndex(job.id)]
	item.Phase = "updating"
	if job.path == "" {
		path, err := Path(m.home, job.id)
		if err != nil {
			m.publishLocked()
			return errors.New("geo_io")
		}
		job.path, m.paths[job.id], item.FileName = path, path, filepath.Base(path)
	}
	metadata := m.metadata[job.id]
	if !m.metadataOK[job.id] {
		metadata = Metadata{Version: 1}
	}
	metadata.LastAttemptAt = m.now().UnixMilli()
	m.metadata[job.id] = metadata
	if err := writeGeoMetadata(m.home, job.id, metadata); err != nil {
		m.publishLocked()
		return err
	}
	m.metadataOK[job.id] = true
	m.publishLocked()
	return nil
}

func (m *Manager) update(job *geoJob) (outcome string, resultErr error) {
	idleTimeout := DownloadTimeout
	hardCap := idleTimeout * 10
	if idleTimeout >= time.Second {
		hardCap = max(hardCap, 10*time.Minute)
	}
	capCtx, cancelCap := context.WithTimeout(job.ctx, hardCap)
	defer cancelCap()
	ctx, cancelIdle := context.WithCancelCause(capCtx)
	defer cancelIdle(nil)
	idleTimer := time.AfterFunc(idleTimeout, func() {
		cancelIdle(context.DeadlineExceeded)
	})
	defer idleTimer.Stop()
	defer func() {
		if resultErr == nil {
			return
		}
		if ctx.Err() != nil {
			resultErr = geoContextError(ctx)
		}
		outcome = "failed"
		if resultErr.Error() == "geo_canceled" {
			outcome = "canceled"
		}
	}()
	if err := m.beginAttempt(job); err != nil {
		return "", err
	}
	if !ValidURL(job.source) {
		return "", errors.New("geo_invalid_url")
	}
	requestCtx, finishRuleRequest := ruletunnel.RequestContext(ctx, nil)
	defer finishRuleRequest()
	request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, job.source, nil)
	if err != nil {
		return "", errors.New("geo_invalid_url")
	}
	transport, err := ruletunnel.NewTransport()
	if err != nil {
		return "", errors.New("geo_download_failed")
	}
	defer transport.CloseIdleConnections()
	invalidRedirect := false
	client := &http.Client{Transport: transport, CheckRedirect: func(request *http.Request, via []*http.Request) error {
		if len(via) > 10 {
			return errors.New("geo_download_failed")
		}
		if !ValidURL(request.URL.String()) {
			invalidRedirect = true
			return errors.New("geo_invalid_url")
		}
		idleTimer.Reset(idleTimeout)
		// 资源请求不继承 controller 的鉴权，也不向重定向站点转发凭据。
		request.Header.Del("Authorization")
		request.Header.Del("Proxy-Authorization")
		return nil
	}}
	response, err := client.Do(request)
	if err != nil {
		if invalidRedirect {
			return "", errors.New("geo_invalid_url")
		}
		return "", errors.New("geo_download_failed")
	}
	defer response.Body.Close()
	idleTimer.Reset(idleTimeout)
	if response.StatusCode != http.StatusOK {
		return "", fmt.Errorf("geo_http_%03d", response.StatusCode)
	}
	if response.ContentLength > DownloadLimit {
		return "", errors.New("geo_invalid_data")
	}
	file, err := os.CreateTemp(filepath.Dir(job.path), "arkclash-geo-"+string(job.id)+"-*.tmp")
	if err != nil {
		return "", errors.New("geo_io")
	}
	path := file.Name()
	defer os.Remove(path)
	hash := sha256.New()
	total := max(0, response.ContentLength)
	m.reportDownload(job, 0, total)
	var received int64
	nextReport := time.Now().Add(time.Second)
	reader := geoContextReader{ctx: ctx, reader: response.Body, onRead: func(n int) {
		idleTimer.Reset(idleTimeout)
		received += int64(n)
		if now := time.Now(); !now.Before(nextReport) {
			m.reportDownload(job, received, total)
			nextReport = now.Add(time.Second)
		}
	}}
	n, copyErr := io.Copy(io.MultiWriter(file, hash), io.LimitReader(reader, DownloadLimit+1))
	idleTimer.Stop()
	m.reportDownload(job, received, total)
	if copyErr == nil && (n == 0 || n > DownloadLimit) {
		copyErr = errors.New("geo_invalid_data")
	}
	// 数据刷盘和候选校验都在锁外完成，提交阶段只换文件及 reader。
	if copyErr == nil {
		if err := file.Sync(); err != nil {
			copyErr = errors.New("geo_io")
		}
	}
	if err := file.Close(); copyErr == nil && err != nil {
		copyErr = errors.New("geo_io")
	}
	if copyErr != nil {
		if copyErr.Error() == "geo_invalid_data" || copyErr.Error() == "geo_io" {
			return "", copyErr
		}
		var pathError *os.PathError
		if errors.As(copyErr, &pathError) {
			return "", errors.New("geo_io")
		}
		return "", errors.New("geo_download_failed")
	}
	candidate, err := validateGeoCandidate(ctx, job.id, path)
	if err != nil {
		return "", err
	}
	if candidate != nil {
		defer func() {
			if candidate != nil {
				_ = candidate.Close()
			}
		}()
	}
	unchanged, err := geoSameContent(ctx, job.path, hash.Sum(nil))
	if err != nil {
		return "", err
	}
	if ctx.Err() != nil {
		return "", geoContextError(ctx)
	}
	info, err := os.Stat(path)
	if err != nil {
		return "", errors.New("geo_io")
	}

	req := geoSwapCommit{
		job:       job,
		tempPath:  path,
		candidate: candidate,
		info:      info,
		unchanged: unchanged,
	}
	commit := func() (string, error) {
		out, installed, commitErr := m.commitSwap(ctx, req)
		if installed {
			candidate = nil
		}
		return out, commitErr
	}
	if m.commitSwapFn != nil {
		return m.commitSwapFn(commit)
	}
	return commit()
}

type geoSwapCommit struct {
	job       *geoJob
	tempPath  string
	candidate *maxminddb.Reader
	info      os.FileInfo
	unchanged bool
}

// commitSwap 由核心引擎在持 e.mu 时回调进入，内部只锁 m.mu，维持严格单向锁序。
func (m *Manager) commitSwap(ctx context.Context, req geoSwapCommit) (string, bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.jobValidLocked(req.job) || ctx.Err() != nil {
		return "", false, geoContextError(ctx)
	}
	now := m.now().UnixMilli()
	metadata := m.metadata[req.job.id]
	metadata.Managed = true
	metadata.LastUpdatedAt = now
	if err := writeGeoMetadata(m.home, req.job.id, metadata); err != nil {
		return "", false, err
	}
	m.metadata[req.job.id] = metadata
	if ctx.Err() != nil {
		return "", false, geoContextError(ctx)
	}
	item := &m.items[geoIndex(req.job.id)]
	if req.unchanged {
		item.Managed = true
		if now > item.ModifiedAt {
			item.ModifiedAt = now
		}
		return "unchanged", false, nil
	}
	if err := os.Rename(req.tempPath, req.job.path); err != nil {
		return "", false, errors.New("geo_io")
	}
	installed := false
	switch req.job.id {
	case MMDB:
		mmdb.InstallIPReader(req.candidate)
		installed = true
	case ASN:
		mmdb.InstallASNReader(req.candidate)
		installed = true
	case GeoIP:
		geodata.ClearGeoIPCache()
	case GeoSite:
		geodata.ClearGeoSiteCache()
	}
	modifiedAt := req.info.ModTime().UnixMilli()
	if now > modifiedAt {
		modifiedAt = now
	}
	item.Exists, item.Managed, item.Size, item.ModifiedAt = true, true, req.info.Size(), modifiedAt
	return "updated", installed, nil
}

func geoSameContent(ctx context.Context, path string, candidateHash []byte) (bool, error) {
	file, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, errors.New("geo_io")
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return false, errors.New("geo_io")
	}
	if !info.Mode().IsRegular() {
		return false, errors.New("geo_io")
	}
	hash := sha256.New()
	if _, err := io.Copy(hash, geoContextReader{ctx: ctx, reader: file}); err != nil {
		if ctx.Err() != nil {
			return false, geoContextError(ctx)
		}
		return false, errors.New("geo_io")
	}
	return bytes.Equal(hash.Sum(nil), candidateHash), nil
}

func validateGeoCandidate(ctx context.Context, id ResourceID, path string) (*maxminddb.Reader, error) {
	if ctx.Err() != nil {
		return nil, geoContextError(ctx)
	}
	if id == MMDB || id == ASN {
		reader, err := maxminddb.Open(path)
		if err != nil {
			return nil, errors.New("geo_invalid_data")
		}
		validType := false
		if id == ASN {
			switch reader.Metadata.DatabaseType {
			case "GeoLite2-ASN", "DBIP-ASN-Lite (compat=GeoLite2-ASN)", "ipinfo generic_asn_free.mmdb":
				validType = true
			}
		} else {
			// IPReader 除两种专用格式外使用通用 MaxMind 分支，不额外收窄数据库类型。
			validType = reader.Metadata.DatabaseType != ""
		}
		if !validType {
			_ = reader.Close()
			return nil, errors.New("geo_invalid_data")
		}
		if err := verifyMMDBReader(ctx, reader); err != nil {
			_ = reader.Close()
			return nil, err
		}
		return reader, nil
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, errors.New("geo_io")
	}
	if id == GeoIP {
		var list router.GeoIPList
		if proto.Unmarshal(data, &list) != nil || len(list.Entry) == 0 {
			return nil, errors.New("geo_invalid_data")
		}
		for _, entry := range list.Entry {
			if ctx.Err() != nil {
				return nil, geoContextError(ctx)
			}
			if entry == nil || strings.TrimSpace(entry.CountryCode) == "" || len(entry.Cidr) == 0 {
				return nil, errors.New("geo_invalid_data")
			}
			for _, cidr := range entry.Cidr {
				if cidr == nil || (len(cidr.Ip) != 4 && len(cidr.Ip) != 16) || cidr.Prefix > uint32(len(cidr.Ip)*8) {
					return nil, errors.New("geo_invalid_data")
				}
			}
		}
	} else if id == GeoSite {
		var list router.GeoSiteList
		if proto.Unmarshal(data, &list) != nil || len(list.Entry) == 0 {
			return nil, errors.New("geo_invalid_data")
		}
		for _, entry := range list.Entry {
			if ctx.Err() != nil {
				return nil, geoContextError(ctx)
			}
			if entry == nil || strings.TrimSpace(entry.CountryCode) == "" || len(entry.Domain) == 0 {
				return nil, errors.New("geo_invalid_data")
			}
			for _, domain := range entry.Domain {
				if domain == nil || strings.TrimSpace(domain.Value) == "" {
					return nil, errors.New("geo_invalid_data")
				}
				switch domain.Type {
				case router.Domain_Plain, router.Domain_Domain, router.Domain_Full:
				case router.Domain_Regex:
					if _, err := regexp.Compile(domain.Value); err != nil {
						return nil, errors.New("geo_invalid_data")
					}
				default:
					return nil, errors.New("geo_invalid_data")
				}
			}
		}
	} else {
		return nil, errors.New("geo_invalid_settings")
	}
	if ctx.Err() != nil {
		return nil, geoContextError(ctx)
	}
	return nil, nil
}

// Meta-geoip0 等社区 MMDB 允许省略 metadata.description，而 maxminddb.Reader.Verify 会将其判错；
// 元数据校验通过后，含描述的库继续走完整 Verify，省略描述的库遍历全树并解码每条记录。
func verifyMMDBReader(ctx context.Context, reader *maxminddb.Reader) error {
	meta := reader.Metadata
	if meta.BinaryFormatMajorVersion != 2 || meta.BinaryFormatMinorVersion != 0 ||
		(meta.IPVersion != 4 && meta.IPVersion != 6) ||
		(meta.RecordSize != 24 && meta.RecordSize != 28 && meta.RecordSize != 32) ||
		meta.NodeCount == 0 {
		return errors.New("geo_invalid_data")
	}
	if len(meta.Description) > 0 {
		if reader.Verify() != nil {
			return errors.New("geo_invalid_data")
		}
		if ctx.Err() != nil {
			return geoContextError(ctx)
		}
		return nil
	}
	networks := reader.Networks()
	var checked int
	for networks.Next() {
		if checked&0x3ff == 0 && ctx.Err() != nil {
			return geoContextError(ctx)
		}
		checked++
		var value any
		if _, err := networks.Network(&value); err != nil {
			return errors.New("geo_invalid_data")
		}
	}
	if networks.Err() != nil {
		return errors.New("geo_invalid_data")
	}
	if ctx.Err() != nil {
		return geoContextError(ctx)
	}
	return nil
}
