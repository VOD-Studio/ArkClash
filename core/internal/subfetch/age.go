package subfetch

import (
	"bufio"
	"bytes"
	"errors"
	"io"
	"strings"

	"github.com/metacubex/age"
	"github.com/metacubex/age/armor"
)

const ageBinaryHeader = "age-encryption.org/v1\n"

var (
	ErrAgeRequired = errors.New("age_required")
	ErrAgeDecrypt  = errors.New("age_decrypt")
)

func isAgeHeader(header []byte) bool {
	return bytes.HasPrefix(header, []byte(armor.Header)) || bytes.HasPrefix(header, []byte(ageBinaryHeader))
}

func SubscriptionBody(body io.Reader, secretKey string, limit int64) (io.Reader, error) {
	buffered := bufio.NewReader(io.LimitReader(body, limit+1))
	header, _ := buffered.Peek(len(armor.Header))
	if !isAgeHeader(header) {
		return buffered, nil
	}
	if strings.TrimSpace(secretKey) == "" {
		return nil, ErrAgeRequired
	}
	identities, err := age.ParseIdentities(strings.NewReader(secretKey))
	if err != nil {
		return nil, ErrAgeDecrypt
	}
	var encrypted io.Reader = buffered
	if bytes.HasPrefix(header, []byte(armor.Header)) {
		encrypted = armor.NewReader(buffered)
	}
	plain, err := age.Decrypt(encrypted, identities...)
	if err != nil {
		return nil, ErrAgeDecrypt
	}
	return ageSubscriptionReader{plain}, nil
}

type ageSubscriptionReader struct{ io.Reader }

func (r ageSubscriptionReader) Read(p []byte) (int, error) {
	n, err := r.Reader.Read(p)
	if err != nil && err != io.EOF {
		return n, ErrAgeDecrypt
	}
	return n, err
}
