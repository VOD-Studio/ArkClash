package diagnostics

import (
	"strings"
	"testing"

	"github.com/metacubex/mihomo/log"
)

func TestDiagnosticLogDescriptionsOnlyUseKnownTemplatesAndCauses(t *testing.T) {
	const dialTemplate = "[%s] dial %s %s --> %s error: %s"
	const dialMatchTemplate = "[%s] dial %s (match %s/%s) %s --> %s error: %s"
	const routeMatchTemplate = "[%s] %s --> %s match %s using %s"
	const routeDirectTemplate = "[%s] %s --> %s using DIRECT"

	// 结构化路由与拨号失败解析。DescribeLog 走全量脱敏：域名、规则与节点名保留，结构化字段里的 IP 也抹掉（ADR-0047）。
	routeGot := DescribeLog(log.Event{
		Template: routeMatchTemplate,
		Payload:  "[TCP] 198.18.0.1:54321(proc, uid=100) --> www.example.com:443 match DOMAIN-SUFFIX(example.com) using Proxy[HK-01]",
	})
	if routeGot.Event != "route_selected" || routeGot.Tag != "TCP" || routeGot.Target != "www.example.com:443" ||
		routeGot.Rule != "DOMAIN-SUFFIX(example.com)" || routeGot.Proxy != "Proxy[HK-01]" ||
		routeGot.Source != "…" || strings.Contains(routeGot.Message, "uid=100") {
		t.Fatalf("unexpected structured route log: %+v", routeGot)
	}

	directGot := DescribeLog(log.Event{
		Template: routeDirectTemplate,
		Payload:  "[UDP] 198.18.0.1:53000 --> 223.5.5.5:53 using DIRECT",
	})
	if directGot.Event != "route_direct" || directGot.Tag != "UDP" || directGot.Target != "…" ||
		directGot.Proxy != "DIRECT" || directGot.Source != "…" || strings.Contains(directGot.Message, "223.5.5.5") {
		t.Fatalf("unexpected direct route log: %+v", directGot)
	}

	dialGot := DescribeLog(log.Event{
		Template: dialMatchTemplate,
		Payload:  "[TCP] dial Proxy (match DOMAIN-SUFFIX/example.com) 198.18.0.1:54321 --> www.example.com:443 error: dial tcp 203.0.113.10:443: connect: connection refused",
	})
	if dialGot.Event != "dial_failed" || dialGot.Tag != "TCP" || dialGot.Proxy != "Proxy" ||
		dialGot.Rule != "DOMAIN-SUFFIX(example.com)" || dialGot.Target != "www.example.com:443" ||
		dialGot.Reason != "connection refused" || strings.Contains(dialGot.Detail, "203.0.113.10") ||
		strings.Contains(dialGot.Message, "203.0.113.10") {
		t.Fatalf("unexpected dial failure log: %+v", dialGot)
	}

	// DNS 结构化解析与上游 DoH 凭据/路径脱敏。
	dnsQueryGot := DescribeLog(log.Event{
		Template: "[DNS] resolve %s %s from %s",
		Payload:  "[DNS] resolve api.example.com AAAA from https://user:pass@dns.example.net/secret-id?token=abc",
	})
	if dnsQueryGot.Event != "dns_query" || dnsQueryGot.Tag != "DNS" || dnsQueryGot.Target != "api.example.com" ||
		strings.Contains(dnsQueryGot.Detail, "pass") || strings.Contains(dnsQueryGot.Detail, "secret-id") ||
		strings.Contains(dnsQueryGot.Detail, "abc") || !strings.Contains(dnsQueryGot.Detail, "https://dns.example.net/…") {
		t.Fatalf("unexpected dns query log: %+v", dnsQueryGot)
	}

	sniffGot := DescribeLog(log.Event{
		Template: "[Sniffer] Sniff %s [%s]-->[%s] success, replace domain [%s]-->[%s]",
		Payload:  "[Sniffer] Sniff tls [172.19.0.1:43852]-->[1.2.3.4:443] success, replace domain [1.2.3.4]-->[api.example.com]",
	})
	if sniffGot.Event != "sniffer" || sniffGot.Tag != "Sniffer" || sniffGot.Target != "api.example.com" ||
		sniffGot.Source != "…" || !strings.Contains(sniffGot.Detail, "tls") || strings.Contains(sniffGot.Detail, "1.2.3.4") {
		t.Fatalf("unexpected sniffer log: %+v", sniffGot)
	}

	hopGot := DescribeLog(log.Event{
		Template: "Hopped to 203.0.113.10:34567",
		Payload:  "Hopped to 203.0.113.10:34567",
	})
	if hopGot.Event != "port_hop" || hopGot.Tag != "QUIC" || strings.Contains(hopGot.Message, "203.0.113.10") {
		t.Fatalf("unexpected port hop log: %+v", hopGot)
	}

	// 组件动态日志脱敏：保留诊断语义，遮蔽链接、凭据、私钥和裸地址，不误伤 HH:MM:SS 时间。
	wgGot := DescribeLog(log.Event{
		Template: "[WG](secret-node) created wireguard ipc conf: \n private_key=ABCDEF123456\nendpoint=1.2.3.4:51820",
		Payload:  "[WG](secret-node) created wireguard ipc conf: \n private_key=ABCDEF123456\nendpoint=1.2.3.4:51820",
	})
	if wgGot.Event != "component" || wgGot.Tag != "WG" || strings.Contains(wgGot.Message, "ABCDEF") ||
		strings.Contains(wgGot.Message, "secret-node") || strings.Contains(wgGot.Message, "1.2.3.4") {
		t.Fatalf("wireguard ipc conf leaked: %+v", wgGot)
	}

	compGot := DescribeLog(log.Event{
		Template: "dynamic",
		Payload:  "[TUN] read packet from 198.18.0.1:52341 to [2001:db8::1]:443 at 20:05:12 via https://u:p@sub.example/path?token=xyz Bearer supersecret",
	})
	if compGot.Event != "component" || compGot.Tag != "TUN" ||
		strings.Contains(compGot.Message, "198.18.0.1") || strings.Contains(compGot.Message, "2001:db8") ||
		strings.Contains(compGot.Message, "sub.example") || strings.Contains(compGot.Message, "supersecret") ||
		!strings.Contains(compGot.Message, "20:05:12") {
		t.Fatalf("component log redaction failed: %+v", compGot)
	}

	// 畸形路由/拨号载荷走安全回退，不回显原始文本。
	for _, item := range []struct{ template, payload, event, reason string }{
		{routeMatchTemplate, "private node and endpoint", "route_selected", ""},
		{"[DNS] hijack udp:%s from %s", "private endpoints", "dns_udp", ""},
		{"[Rule] use default rules", "", "default_rules", ""},
		{"Parse age-secret-key error: %s", "private AGE-SECRET-KEY-1QQQ", "template", ""},
		{dialTemplate, "[TCP] dial timeout-node private error: connect: connection refused", "dial_failed", "connection refused"},
		{dialTemplate, "[TCP] dial private error: context deadline exceeded", "dial_failed", "timeout"},
		{dialTemplate, "[TCP] dial private error: x509: certificate has expired", "dial_failed", "certificate"},
		{dialTemplate, "[TCP] dial timeout-node private error: EOF", "dial_failed", "dial error"},
	} {
		got := DescribeLog(log.Event{Template: item.template, Payload: item.payload})
		if got.Event != item.event || got.Reason != item.reason ||
			strings.Contains(got.Message, "private") || strings.Contains(got.Message, "timeout-node") {
			t.Fatalf("unexpected fallback classification for %s: %+v", item.event, got)
		}
	}
}

// 非敏感模板保留参数，只抹掉链接路径、凭据和裸 IP；敏感模板仍只显示字面量。
func TestStaticTemplatesKeepSanitizedArguments(t *testing.T) {
	got := DescribeLog(log.Event{
		Template: "[%s] using HTTP/2 for this upstream: %v",
		Payload:  "[dns.google] using HTTP/2 for this upstream: https://dns.google/dns-query?token=abc via 8.8.8.8:443",
	})
	if got.Event != "template" || !strings.Contains(got.Message, "using HTTP/2 for this upstream") ||
		!strings.Contains(got.Message, "dns.google") || strings.Contains(got.Message, "token=abc") ||
		strings.Contains(got.Message, "8.8.8.8") {
		t.Fatalf("static template lost or leaked arguments: %+v", got)
	}
	sensitive := DescribeLog(log.Event{
		Template: "Auth success from %s -> %s",
		Payload:  "Auth success from 10.0.0.2:5555 -> alice",
	})
	if sensitive.Message != "Auth success from … -> …" {
		t.Fatalf("sensitive template must stay literal: %+v", sensitive)
	}
}

// 关闭脱敏：保留链接、地址与模板参数，凭据与 WireGuard 私钥配置仍遮盖；hilog 用的 DescribeLog 始终全量脱敏。
func TestPlainLogPolicyKeepsAddressesButMasksCredentials(t *testing.T) {
	event := log.Event{
		Template: "[%s] dial %s %s --> %s error: %s",
		Payload:  "[TCP] dial HK (match DomainSuffix/example.com) 198.18.0.1:5000 --> example.com:443 error: dial tcp 203.0.113.9:443: connect: connection refused token=abc",
	}
	plain := describeLog(event, logPolicy{})
	if !strings.Contains(plain.Detail, "203.0.113.9:443") || strings.Contains(plain.Detail, "token=abc") {
		t.Fatalf("plain dial detail = %q", plain.Detail)
	}
	redacted := DescribeLog(event)
	if strings.Contains(redacted.Detail, "203.0.113.9") {
		t.Fatalf("redacted dial detail leaks address: %q", redacted.Detail)
	}
	wg := describeLog(log.Event{Template: "dynamic", Payload: "[WG](x) private_key=abcd public_key=efgh"}, logPolicy{})
	if strings.Contains(wg.Message, "abcd") {
		t.Fatalf("plain policy leaked WireGuard private key: %+v", wg)
	}
	sensitive := describeLog(log.Event{Template: "Auth success from %s -> %s",
		Payload: "Auth success from 10.0.0.2:5555 -> alice"}, logPolicy{})
	if !strings.Contains(sensitive.Message, "10.0.0.2:5555") {
		t.Fatalf("plain policy should keep template arguments: %+v", sensitive)
	}
}

// 开启脱敏时结构化字段与正文一致地抹掉 IP；域名、规则与节点名是日志页的用途，保留（ADR-0047）。
func TestRedactedPolicyMasksAddressesInStructuredFields(t *testing.T) {
	redact := logPolicy{redact: true}
	route := describeLog(log.Event{
		Template: "[%s] %s --> %s match %s using %s",
		Payload:  "[TCP] 192.168.1.20:52341 --> 203.0.113.7:443 match IPCIDR(203.0.113.0/24) using Proxy[HK-01]",
	}, redact)
	if strings.Contains(route.Source, "192.168.1.20") || strings.Contains(route.Target, "203.0.113.7") ||
		strings.Contains(route.Message, "192.168.1.20") || strings.Contains(route.Message, "203.0.113.7:443") ||
		route.Proxy != "Proxy[HK-01]" || route.Rule != "IPCIDR(203.0.113.0/24)" {
		t.Fatalf("redacted route = %+v", route)
	}
	domain := describeLog(log.Event{
		Template: "[%s] %s --> %s using %s",
		Payload:  "[TCP] 198.18.0.1:5000 --> www.example.com:443 using Proxy[HK-01]",
	}, redact)
	if domain.Target != "www.example.com:443" {
		t.Fatalf("domain targets stay readable when redacted: %+v", domain)
	}
	answer := describeLog(log.Event{
		Template: "[DNS] %s --> %s from %s",
		Payload:  "[DNS] www.example.com --> [93.184.216.34 2606:2800:220:1:248:1893:25c8:1946] from udp://1.1.1.1:53",
	}, redact)
	if answer.Target != "www.example.com" || strings.Contains(answer.Detail, "93.184.216.34") ||
		strings.Contains(answer.Detail, "2606:2800") || strings.Contains(answer.Message, "93.184.216.34") {
		t.Fatalf("redacted dns answer = %+v", answer)
	}
	plain := describeLog(log.Event{
		Template: "[%s] %s --> %s match %s using %s",
		Payload:  "[TCP] 192.168.1.20:52341 --> 203.0.113.7:443 match IPCIDR(203.0.113.0/24) using Proxy[HK-01]",
	}, logPolicy{})
	if plain.Source != "192.168.1.20:52341" || plain.Target != "203.0.113.7:443" {
		t.Fatalf("plain route must keep addresses: %+v", plain)
	}
	if got := sanitizeLogText("abort in OHOS::AppExecFwk::EventQueueBase::GetEvent() via fe80::1%eth0 and ::1"); !strings.Contains(got, "OHOS::AppExecFwk::EventQueueBase::GetEvent()") ||
		strings.Contains(got, "fe80::1") || strings.Contains(got, "::1") {
		t.Fatalf("C++ scopes must survive and IPv6 must not: %q", got)
	}
}
