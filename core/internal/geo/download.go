package geo

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/VOD-Studio/ArkClash/core/internal/ruletunnel"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/component/geodata"
	"github.com/metacubex/mihomo/component/geodata/router"
	mihomoHttp "github.com/metacubex/mihomo/component/http"
	"github.com/metacubex/mihomo/component/mmdb"
	"github.com/oschwald/maxminddb-golang"
	"google.golang.org/protobuf/proto"
)

const DownloadLimit = 64 << 20

const maxGeoResumeRetries = 2

// 单次 Geo 下载的空闲超时：等待响应头或读流超过该时长无新字节时判为超时，
// 持续有数据到达时不会因固定总时长中断；同时保留总时长硬上限兜底。
var DownloadTimeout = 30 * time.Second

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

func geoUserAgent() string {
	if ua := strings.TrimSpace(mihomoHttp.UA()); ua != "" {
		return ua
	}
	return "ArkClash"
}

// parseContentRange 解析 206 的 Content-Range，返回本段末字节位置与资源总长（未知为 0）。
// 起点必须等于已收字节数，末位置不得早于起点，总长已知时末位置必须落在总长以内。
func parseContentRange(header string, expectedStart int64) (int64, int64, bool) {
	// 形如 "bytes 1024-2047/4096" 或 "bytes 1024-2047/*"。
	if !strings.HasPrefix(header, "bytes ") {
		return 0, 0, false
	}
	spec := strings.TrimSpace(header[len("bytes "):])
	slash := strings.IndexByte(spec, '/')
	if slash <= 0 {
		return 0, 0, false
	}
	dash := strings.IndexByte(spec[:slash], '-')
	if dash <= 0 {
		return 0, 0, false
	}
	start, err := strconv.ParseInt(spec[:dash], 10, 64)
	if err != nil || start != expectedStart {
		return 0, 0, false
	}
	end, err := strconv.ParseInt(spec[dash+1:slash], 10, 64)
	if err != nil || end < start {
		return 0, 0, false
	}
	totalText := spec[slash+1:]
	if totalText == "*" {
		return end, 0, true
	}
	total, err := strconv.ParseInt(totalText, 10, 64)
	if err != nil || total <= expectedStart || end >= total {
		return 0, 0, false
	}
	return end, total, true
}

// validResumeRange 确认续传返回的是从已收位置到资源末尾的完整尾段：返回半截尾段时，
// GeoIP / GeoSite 的前缀仍能通过解析校验，不拦下会用缺条目的数据库替换完整文件。
// knownTotal 是首次 200 响应给出的总长，与此次响应必须一致；两者都未知时无法确认完整，拒绝续传。
func validResumeRange(header string, received, knownTotal int64) (int64, bool) {
	end, total, ok := parseContentRange(header, received)
	if !ok {
		return 0, false
	}
	if total == 0 {
		total = knownTotal
	} else if knownTotal > 0 && total != knownTotal {
		return 0, false
	}
	if total <= 0 || end != total-1 {
		return 0, false
	}
	return total, true
}

func (m *Manager) cachedETagForJob(ctx context.Context, job *geoJob) (string, string) {
	m.mu.Lock()
	meta := m.metadata[job.id]
	ok := m.metadataOK[job.id]
	m.mu.Unlock()
	if !ok || meta.ETag == "" || meta.ETagURL != job.source || meta.SHA256 == "" {
		return "", ""
	}
	localSHA, exists, err := geoFileSHA256(ctx, job.path)
	if err != nil || !exists || localSHA != meta.SHA256 {
		return "", ""
	}
	return meta.ETag, meta.SHA256
}

func (m *Manager) update(job *geoJob) (outcome string, resultErr error) {
	idleTimeout := DownloadTimeout
	hardCap := idleTimeout * 10
	if idleTimeout >= time.Second {
		hardCap = max(idleTimeout*20, 10*time.Minute)
	}
	capCtx, cancelCap := context.WithTimeout(job.ctx, hardCap)
	defer cancelCap()
	defer func() {
		if resultErr == nil {
			return
		}
		if capCtx.Err() != nil {
			resultErr = geoContextError(capCtx)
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

	ifNoneMatch, cachedSHA := m.cachedETagForJob(capCtx, job)
	if capCtx.Err() != nil {
		return "", geoContextError(capCtx)
	}

	var (
		file           *os.File
		path           string
		received       int64
		total          int64
		supportsRanges bool
		responseETag   string
		resumeETag     string
	)
	hash := sha256.New()
	defer func() {
		if file != nil {
			_ = file.Close()
		}
		if path != "" {
			_ = os.Remove(path)
		}
	}()

	nextReport := time.Now().Add(time.Second)
	for attempt := 0; attempt <= maxGeoResumeRetries; attempt++ {
		attemptCtx, cancelAttempt := context.WithCancelCause(capCtx)
		idleTimer := time.AfterFunc(idleTimeout, func() {
			cancelAttempt(context.DeadlineExceeded)
		})
		requestCtx, finishRuleRequest := ruletunnel.RequestContext(attemptCtx, nil)

		resuming := attempt > 0 && received > 0 && file != nil && resumeETag != ""
		rangeHeader := ""
		if resuming {
			rangeHeader = fmt.Sprintf("bytes=%d-", received)
		}
		condETag := ""
		if attempt == 0 && ifNoneMatch != "" {
			condETag = ifNoneMatch
		}

		request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, job.source, nil)
		if err != nil {
			idleTimer.Stop()
			finishRuleRequest()
			cancelAttempt(nil)
			return "", errors.New("geo_invalid_url")
		}
		ua := geoUserAgent()
		request.Header.Set("User-Agent", ua)
		if condETag != "" {
			request.Header.Set("If-None-Match", condETag)
		}
		if resuming {
			request.Header.Set("Range", rangeHeader)
			request.Header.Set("If-Range", resumeETag)
		}

		transport, err := ruletunnel.NewTransport()
		if err != nil {
			idleTimer.Stop()
			finishRuleRequest()
			cancelAttempt(nil)
			return "", errors.New("geo_download_failed")
		}

		invalidRedirect := false
		client := &http.Client{Transport: transport, CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) > 10 {
				return errors.New("geo_download_failed")
			}
			if !ValidURL(req.URL.String()) {
				invalidRedirect = true
				return errors.New("geo_invalid_url")
			}
			idleTimer.Reset(idleTimeout)
			req.Header.Set("User-Agent", ua)
			if condETag != "" {
				req.Header.Set("If-None-Match", condETag)
			}
			if resuming {
				req.Header.Set("Range", rangeHeader)
				req.Header.Set("If-Range", resumeETag)
			}
			// 资源请求不继承 controller 的鉴权，也不向重定向站点转发凭据。
			req.Header.Del("Authorization")
			req.Header.Del("Proxy-Authorization")
			return nil
		}}

		response, err := client.Do(request)
		if err != nil {
			idleTimer.Stop()
			transport.CloseIdleConnections()
			finishRuleRequest()
			attemptErr := attemptCtx.Err()
			cause := context.Cause(attemptCtx)
			cancelAttempt(nil)
			if invalidRedirect {
				return "", errors.New("geo_invalid_url")
			}
			if capCtx.Err() != nil {
				return "", geoContextError(capCtx)
			}
			if resuming && attempt < maxGeoResumeRetries {
				continue
			}
			if attemptErr != nil {
				if errors.Is(cause, context.DeadlineExceeded) {
					return "", errors.New("geo_timeout")
				}
				return "", errors.New("geo_canceled")
			}
			return "", errors.New("geo_download_failed")
		}

		idleTimer.Reset(idleTimeout)
		if attempt == 0 && condETag != "" && response.StatusCode == http.StatusNotModified {
			etag := strings.TrimSpace(response.Header.Get("ETag"))
			if etag == "" {
				etag = condETag
			}
			idleTimer.Stop()
			_ = response.Body.Close()
			transport.CloseIdleConnections()
			finishRuleRequest()
			cancelAttempt(nil)
			req := geoSwapCommit{
				job:       job,
				unchanged: true,
				etag:      etag,
				etagURL:   job.source,
				sha256:    cachedSHA,
			}
			commit := func() (string, error) {
				out, _, commitErr := m.commitSwap(capCtx, req)
				return out, commitErr
			}
			if m.commitSwapFn != nil {
				return m.commitSwapFn(commit)
			}
			return commit()
		}

		var copyErr error
		if resuming && response.StatusCode == http.StatusPartialContent {
			parsedTotal, ok := validResumeRange(response.Header.Get("Content-Range"), received, total)
			if !ok || parsedTotal > DownloadLimit {
				copyErr = errors.New("geo_invalid_data")
			} else {
				total = parsedTotal
			}
		} else if response.StatusCode == http.StatusOK {
			if response.ContentLength > DownloadLimit {
				copyErr = errors.New("geo_invalid_data")
			} else {
				if file == nil {
					file, err = os.CreateTemp(filepath.Dir(job.path), "arkclash-geo-"+string(job.id)+"-*.tmp")
					if err != nil {
						copyErr = errors.New("geo_io")
					} else {
						path = file.Name()
					}
				} else {
					// 远端在续传期间退回 200 全量时，清空已有半截内容从头写入。
					if _, err := file.Seek(0, io.SeekStart); err != nil {
						copyErr = errors.New("geo_io")
					} else if err := file.Truncate(0); err != nil {
						copyErr = errors.New("geo_io")
					} else {
						hash.Reset()
						received = 0
					}
				}
				if copyErr == nil {
					total = max(0, response.ContentLength)
					supportsRanges = strings.Contains(strings.ToLower(response.Header.Get("Accept-Ranges")), "bytes")
					responseETag = strings.TrimSpace(response.Header.Get("ETag"))
					m.reportDownload(job, received, total)
				}
			}
		} else {
			idleTimer.Stop()
			_ = response.Body.Close()
			transport.CloseIdleConnections()
			finishRuleRequest()
			cancelAttempt(nil)
			return "", fmt.Errorf("geo_http_%03d", response.StatusCode)
		}

		if copyErr == nil {
			remainingLimit := (DownloadLimit - received) + 1
			reader := geoContextReader{ctx: attemptCtx, reader: response.Body, onRead: func(n int) {
				idleTimer.Reset(idleTimeout)
				received += int64(n)
				if now := time.Now(); !now.Before(nextReport) {
					m.reportDownload(job, received, total)
					nextReport = now.Add(time.Second)
				}
			}}
			_, copyErr = io.Copy(io.MultiWriter(file, hash), io.LimitReader(reader, remainingLimit))
			m.reportDownload(job, received, total)
			if copyErr == nil && (received == 0 || received > DownloadLimit) {
				copyErr = errors.New("geo_invalid_data")
			}
			// 总长已知时必须收满才算完整，短于总长的正常结束同样拒绝，不让截断内容进入校验与替换。
			if copyErr == nil && total > 0 && received != total {
				copyErr = errors.New("geo_invalid_data")
			}
		}

		idleTimer.Stop()
		_ = response.Body.Close()
		transport.CloseIdleConnections()
		finishRuleRequest()
		attemptErr := attemptCtx.Err()
		cause := context.Cause(attemptCtx)
		cancelAttempt(nil)

		if copyErr == nil {
			break
		}
		if capCtx.Err() != nil {
			return "", geoContextError(capCtx)
		}
		if copyErr.Error() == "geo_invalid_data" || copyErr.Error() == "geo_io" {
			return "", copyErr
		}
		var pathError *os.PathError
		if errors.As(copyErr, &pathError) {
			return "", errors.New("geo_io")
		}
		// 仅在服务端明确支持 Range + ETag 且已收到有效数据时尝试断点续传，避免放大无响应或截断错误。
		if attempt < maxGeoResumeRetries && received > 0 && received <= DownloadLimit && supportsRanges && responseETag != "" {
			resumeETag = responseETag
			continue
		}
		if attemptErr != nil {
			if errors.Is(cause, context.DeadlineExceeded) {
				return "", errors.New("geo_timeout")
			}
			return "", errors.New("geo_canceled")
		}
		return "", errors.New("geo_download_failed")
	}

	// 数据刷盘和候选校验都在锁外完成，提交阶段只换文件及 reader。
	if err := file.Sync(); err != nil {
		return "", errors.New("geo_io")
	}
	closeErr := file.Close()
	file = nil
	if closeErr != nil {
		return "", errors.New("geo_io")
	}

	candidate, err := validateGeoCandidate(capCtx, job.id, path)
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
	sum := hash.Sum(nil)
	sumHex := hex.EncodeToString(sum)
	unchanged := false
	if cachedSHA != "" && sumHex == cachedSHA {
		unchanged = true
	} else {
		unchanged, err = geoSameContent(capCtx, job.path, sum)
		if err != nil {
			return "", err
		}
	}
	if capCtx.Err() != nil {
		return "", geoContextError(capCtx)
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
		etag:      responseETag,
		etagURL:   job.source,
		sha256:    sumHex,
	}
	commit := func() (string, error) {
		out, installed, commitErr := m.commitSwap(capCtx, req)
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
	etag      string
	etagURL   string
	sha256    string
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
	if req.etag != "" && req.sha256 != "" {
		metadata.ETag = req.etag
		metadata.ETagURL = req.etagURL
		metadata.SHA256 = req.sha256
	} else if !req.unchanged {
		metadata.ETag = ""
		metadata.ETagURL = ""
		metadata.SHA256 = req.sha256
	}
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

func geoFileSHA256(ctx context.Context, path string) (string, bool, error) {
	file, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return "", false, nil
	}
	if err != nil {
		return "", false, errors.New("geo_io")
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return "", false, errors.New("geo_io")
	}
	if !info.Mode().IsRegular() {
		return "", false, errors.New("geo_io")
	}
	hash := sha256.New()
	if _, err := io.Copy(hash, geoContextReader{ctx: ctx, reader: file}); err != nil {
		if ctx.Err() != nil {
			return "", false, geoContextError(ctx)
		}
		return "", false, errors.New("geo_io")
	}
	return hex.EncodeToString(hash.Sum(nil)), true, nil
}

func geoSameContent(ctx context.Context, path string, candidateHash []byte) (bool, error) {
	localHex, exists, err := geoFileSHA256(ctx, path)
	if err != nil || !exists {
		return false, err
	}
	return localHex == hex.EncodeToString(candidateHash), nil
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
// 含描述的库走完整 Verify；省略描述的库校验元数据头、全量遍历搜索树并抽样解码数据区，避免百万次堆分配。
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
	networks := reader.Networks(maxminddb.SkipAliasedNetworks)
	var checked int
	for networks.Next() {
		if checked&0x3ff == 0 && ctx.Err() != nil {
			return geoContextError(ctx)
		}
		if checked < 64 || checked&0xff == 0 {
			var value any
			if _, err := networks.Network(&value); err != nil {
				return errors.New("geo_invalid_data")
			}
		}
		checked++
	}
	if networks.Err() != nil || checked == 0 {
		return errors.New("geo_invalid_data")
	}
	if ctx.Err() != nil {
		return geoContextError(ctx)
	}
	return nil
}
