package subfetch

import (
	"bufio"
	"errors"
	"io"
	"os"

	"github.com/VOD-Studio/ArkClash/core/internal/proxylink"
)

func prepareLocal(source, path, secretKey string, limit int64) error {
	file, err := os.Open(source)
	if err != nil {
		return errors.New("io")
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return errors.New("io")
	}
	if info.Size() > limit {
		return errors.New("response too large")
	}
	body := bufio.NewReaderSize(file, shareLinkPeek)
	head, err := body.Peek(shareLinkPeek)
	if err != nil && !errors.Is(err, io.EOF) {
		return errors.New("io")
	}
	if isAgeHeader(head) || proxylink.LooksLikeShareLinks(head) {
		return writeSubscription(path, body, secretKey, limit)
	}
	// 普通 YAML 已由系统下载器落盘，移动候选文件即可。
	if err := os.Rename(source, path); err != nil {
		return errors.New("io")
	}
	return nil
}

func writeSubscription(path string, body io.Reader, secretKey string, limit int64) error {
	body, err := SubscriptionBody(body, secretKey, limit)
	if err != nil {
		return err
	}
	body, err = ShareLinkBody(body, limit)
	if err != nil {
		return err
	}
	return WriteBody(path, body, limit)
}
