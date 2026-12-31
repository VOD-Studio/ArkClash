package backup

import (
	"crypto/md5"
	"fmt"
	"strconv"
	"strings"
	"testing"
)

// 固定的是 HTTP Digest 互操作格式。仅以 Go 标准库为协议参考，不使用账号或网络。
func TestHistoryDAVWire(t *testing.T) {
	settings := DAVSettings{Username: "sample", Password: "fixture"}
	sum := func(s string) string { return fmt.Sprintf("%x", md5.Sum([]byte(s))) }
	for _, n := range []int{0, 1, 55, 56, 63, 64, 65, 119, 120, 128, 1024} {
		data := strings.Repeat("a", n)
		if digestMD5(data) != sum(data) {
			t.Fatalf("RFC 2617 H 格式错误，输入 %d 字节", n)
		}
	}
	for _, uri := range []string{"/", "/backup%20data/one.zip", "/%E5%BD%92%E6%A1%A3/name?part=2&sub=a%2Fb"} {
		for _, method := range []string{"OPTIONS", "MKCOL", "PUT", "GET"} {
			for _, qop := range []string{"", `, qop="auth-int, auth"`} {
				header := digestHeader([]string{`Digest realm="sample", nonce="example", algorithm=MD5` + qop}, settings, method, uri)
				fields := map[string]string{}
				for _, field := range strings.Split(strings.TrimPrefix(header, "Digest "), ", ") {
					key, value, ok := strings.Cut(field, "=")
					if !ok || fields[key] != "" {
						t.Fatal("重复或缺失的协议字段")
					}
					fields[key] = value
				}
				if !strings.HasPrefix(header, "Digest ") || fields["uri"] != strconv.Quote(uri) || fields["algorithm"] != "MD5" {
					t.Fatal("请求目标或协议标识丢失")
				}
				data := sum("sample:sample:fixture") + ":example:"
				if qop != "" {
					cnonce, err := strconv.Unquote(fields["cnonce"])
					if err != nil || cnonce == "" || fields["qop"] != "auth" || fields["nc"] != "00000001" {
						t.Fatal("qop=auth 字段错误")
					}
					data += "00000001:" + cnonce + ":auth:"
				} else if fields["cnonce"] != "" || fields["qop"] != "" || fields["nc"] != "" {
					t.Fatal("无 qop 时不应发送计数器")
				}
				if fields["response"] != strconv.Quote(sum(data+sum(method+":"+uri))) {
					t.Fatalf("DAV 响应字节不兼容：%s %s", method, uri)
				}
			}
		}
	}
}
