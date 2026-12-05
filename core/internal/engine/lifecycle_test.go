package engine

import (
	"bytes"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	corecfg "github.com/VOD-Studio/ArkClash/core/internal/config"
	"github.com/VOD-Studio/ArkClash/core/internal/geo"
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/tunnel"
)

const lifecycleProfile = `mode: direct
log-level: silent
proxy-groups:
  - name: Manual
    type: select
    proxies: [DIRECT, REJECT]
rules: ['MATCH,DIRECT']
`

func lifecycleOptions(t *testing.T) corecfg.StartOptions {
	t.Helper()
	// 先注册的后执行，确保用例清理（stop）结束后一次性 TUN 关闭标记也已复位。
	t.Cleanup(func() {
		hostTunStartError = nil
		hostTunStopError = nil
		setHostTun(false)
		eng.cleanupFailure = nil
	})
	home := t.TempDir()
	if err := os.Mkdir(filepath.Join(home, "profiles"), 0700); err != nil {
		t.Fatal(err)
	}
	reserved, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	address := reserved.Addr().String()
	if err := reserved.Close(); err != nil {
		t.Fatal(err)
	}
	return corecfg.StartOptions{HomeDir: home, Controller: address, Geo: geo.DefaultSettings()}
}

func lifecycleController(t *testing.T, address string, wantOpen bool) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for {
		connection, err := net.DialTimeout("tcp", address, 50*time.Millisecond)
		if connection != nil {
			connection.Close()
		}
		if (err == nil) == wantOpen {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("controller open=%v, want %v: %v", err == nil, wantOpen, err)
		}
		time.Sleep(time.Millisecond)
	}
}

func lifecycleVpnState(t *testing.T, intent, forward string, created bool) {
	t.Helper()
	eng.mu.Lock()
	err := updateVpnState(intent, forward, created)
	eng.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
}

func lifecycleWriteProfile(t *testing.T, options corecfg.StartOptions, name, content string) string {
	t.Helper()
	path := filepath.Join(options.HomeDir, "profiles", name+".yaml")
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	return path
}

func hostAttachIdentity() attachIdentity {
	state := eng.Status()
	if state == nil {
		return attachIdentity{}
	}
	return attachIdentity{BootID: state.BootID, Profile: state.Profile, ConfigRevision: state.ConfigRevision}
}

func TestLifecycleWarmReloadAttachDetachPreservesCore(t *testing.T) {
	options := lifecycleOptions(t)
	// 空内核不能把空编号当成一份配置，更不能恢复它的选择文件。
	if err := os.WriteFile(selectionPath(options.HomeDir, ""), []byte("invalid JSON"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := start(options); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		hostTunStartError = nil
		hostTunStopError = nil
		stop()
		lifecycleVpnState(t, "stopped", "stopped", false)
		lifecycleController(t, options.Controller, false)
	})
	lifecycleController(t, options.Controller, true)
	warm := *eng.Status()
	if !warm.Running || warm.Profile != "" || warm.TunAttached || warm.VpnCreated || warm.ListenersOpen ||
		warm.Intent != "stopped" || warm.Forward != "stopped" || warm.StartedAt != 0 || warm.BootID == "" {
		t.Fatalf("invalid warm state: %+v", warm)
	}
	if profile, online := runningProfile(); profile != "" || !online {
		t.Fatalf("empty warm core is not online: %q %v", profile, online)
	}
	if _, err := os.Stat(filepath.Join(options.HomeDir, "config.yaml")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("warm start created a fake configuration: %v", err)
	}
	if err := attachTun(11, tunNetworkOptions{Stack: "gvisor", MTU: 1500, DNSHijacking: true}, hostAttachIdentity()); err == nil {
		t.Fatal("empty core accepted a TUN")
	}
	if err := start(options); err == nil {
		t.Fatal("second start replaced a live core")
	}

	path := lifecycleWriteProfile(t, options, "one", lifecycleProfile)
	if err := saveSelections(options.HomeDir, "one", map[string]string{"Manual": "REJECT"}); err != nil {
		t.Fatal(err)
	}
	if err := reload(path, "one", new("")); err != nil {
		t.Fatal(err)
	}
	loaded := *eng.Status()
	if loaded.BootID != warm.BootID || loaded.ConfigRevision != warm.ConfigRevision+1 || loaded.Profile != "one" || loaded.TunAttached {
		t.Fatalf("first profile did not activate warm core: %+v", loaded)
	}
	before, err := captureProxySnapshot()
	if err != nil {
		t.Fatal(err)
	}
	if before.Actual["Manual"] != before.Proxies["REJECT"].ID {
		t.Fatal("selected profile did not restore its own choice")
	}
	mapper := resolver.DefaultHostMapper
	if mapper == nil {
		t.Fatal("warm core has no fake-IP mapper")
	}
	if err := attachTun(0, tunNetworkOptions{Stack: "gvisor", MTU: 1500, DNSHijacking: true}, hostAttachIdentity()); err == nil {
		t.Fatal("invalid TUN fd accepted")
	}
	attachFailure := errors.New("fixture attach failure")
	hostTunStartError = attachFailure
	if err := attachTun(11, tunNetworkOptions{Stack: "gvisor", MTU: 1500, DNSHijacking: true}, hostAttachIdentity()); !errors.Is(err, attachFailure) || eng.tun != nil {
		t.Fatalf("failed attach changed resource facts: %v", err)
	}
	hostTunStartError = nil

	mode, allowLan := "global", true
	if err := setRuntimeOptions(&mode, &allowLan); err != nil {
		t.Fatal(err)
	}
	lifecycleVpnState(t, "started", "preparing", true)
	if err := attachTun(11, tunNetworkOptions{Stack: "gvisor", MTU: 1500, DNSHijacking: true}, hostAttachIdentity()); err != nil {
		t.Fatal(err)
	}
	attached := eng.tun
	if attached == nil {
		t.Fatal("successful attach did not publish a TUN")
	}
	if err := attachTun(11, tunNetworkOptions{Stack: "gvisor", MTU: 1500, DNSHijacking: true}, hostAttachIdentity()); err != nil || eng.tun != attached {
		t.Fatal("duplicate attach rebuilt the TUN")
	}
	lifecycleVpnState(t, "started", "running", true)
	if state := eng.Status(); !state.TunAttached || !state.VpnCreated || state.Forward != "running" || state.StartedAt == 0 {
		t.Fatalf("attached state is not forwarding: %+v", state)
	}

	if err := detachTun(); err != nil {
		t.Fatal(err)
	}
	pending := eng.Status()
	if pending.TunAttached || !pending.VpnCreated || pending.Forward == "stopped" {
		t.Fatalf("detach hid the platform VPN resource: %+v", pending)
	}
	lifecycleVpnState(t, "stopped", "stopped", false)
	after, err := captureProxySnapshot()
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(before.Proxies, after.Proxies) || !reflect.DeepEqual(before.Members, after.Members) ||
		!reflect.DeepEqual(before.Actual, after.Actual) || resolver.DefaultHostMapper != mapper {
		t.Fatal("attach/detach changed identities, selection or fake-IP mapper")
	}
	detached := eng.Status()
	if detached.BootID != loaded.BootID || detached.ConfigRevision != loaded.ConfigRevision || detached.Revision <= loaded.Revision ||
		!detached.Running || detached.Forward != "stopped" || detached.StartedAt != 0 || detached.Mode != "global" || eng.current.AllowLan == nil || !*eng.current.AllowLan {
		t.Fatalf("detach restarted or reconfigured core: %+v", detached)
	}

	lifecycleVpnState(t, "started", "preparing", true)
	if err := attachTun(12, tunNetworkOptions{Stack: "system", MTU: 1500, DNSHijacking: true}, hostAttachIdentity()); err != nil {
		t.Fatal(err)
	}
	attached = eng.tun
	lifecycleVpnState(t, "started", "running", true)
	badPath := lifecycleWriteProfile(t, options, "broken", "proxy-groups: [")
	if err := reload(badPath, "broken", new("one")); err == nil {
		t.Fatal("invalid selected profile fell back to empty core")
	}
	if state := eng.Status(); state.Profile != "one" || state.ConfigRevision != loaded.ConfigRevision || eng.tun != attached {
		t.Fatal("failed reload altered the live core")
	}
	if err := reload(path, "one", new("one")); err != nil {
		t.Fatal(err)
	}
	if state := eng.Status(); state.BootID != loaded.BootID || state.ConfigRevision != loaded.ConfigRevision+1 || eng.tun != attached {
		t.Fatal("connected reload rebuilt the platform TUN")
	}
	stale := attachIdentity{BootID: loaded.BootID, Profile: "one", ConfigRevision: loaded.ConfigRevision}
	if err := attachTun(12, tunNetworkOptions{Stack: "system", MTU: 1500, DNSHijacking: true}, stale); err == nil || eng.tun != attached {
		t.Fatal("same-profile reload accepted stale attach identity")
	}
	if err := detachTun(); err != nil {
		t.Fatal(err)
	}
	lifecycleVpnState(t, "stopped", "stopped", false)
	if err := detachTun(); err != nil {
		t.Fatalf("duplicate detach failed: %v", err)
	}
	lifecycleVpnState(t, "started", "preparing", true)
	stop()
	if state := eng.Status(); !state.VpnCreated || state.Forward != "failed" {
		t.Fatalf("full stop hid the platform VPN resource: %+v", state)
	}
	if err := start(options); err == nil {
		t.Fatal("new core started before the old platform VPN was released")
	}
	lifecycleVpnState(t, "stopped", "stopped", false)
	lifecycleController(t, options.Controller, false)
	if profile, online := runningProfile(); profile != "" || online {
		t.Fatal("full stop retained the active profile")
	}
	if state := eng.Status(); state.Running || state.TunAttached || state.ListenersOpen || state.Forward != "stopped" {
		t.Fatalf("full stop retained forwarding resources: %+v", state)
	}
	if eng.geo.Load() != nil || eng.routes.Load() != nil || len(tunnel.Proxies()) != 0 {
		t.Fatal("full stop retained core-owned workers or proxies")
	}
}

func TestLifecycleUncertainCloseCannotBecomeSuccessfulRetry(t *testing.T) {
	fixture(t)
	closeFailure := errors.New("fixture close failure")
	hostTunStopError = closeFailure
	if err := detachTun(); !errors.Is(err, closeFailure) {
		t.Fatalf("detach swallowed the TUN close error: %v", err)
	}
	hostTunStopError = nil
	if err := detachTun(); !errors.Is(err, closeFailure) {
		t.Fatalf("retry lost the cleanup uncertainty: %v", err)
	}
	eng.mu.Lock()
	err := updateVpnState("stopped", "stopped", false)
	state := *eng.Status()
	eng.mu.Unlock()
	if err == nil || state.Forward != "failed" {
		t.Fatal("platform cleanup concealed an uncertain Go release")
	}
	if err := stop(); !errors.Is(err, closeFailure) {
		t.Fatalf("full stop lost cleanup error: %v", err)
	}
	if err := start(lifecycleOptions(t)); err == nil {
		t.Fatal("uncertain cleanup allowed a new core")
	}
}

func TestLifecycleSelectedConfigurationErrorsDoNotWarmFallback(t *testing.T) {
	options := lifecycleOptions(t)
	options.Profile = "selected"
	cases := []struct {
		name string
		path string
	}{
		{"missing path", ""},
		{"missing file", filepath.Join(options.HomeDir, "profiles", "missing.yaml")},
		{"empty file", lifecycleWriteProfile(t, options, "empty", "")},
		{"malformed YAML", lifecycleWriteProfile(t, options, "malformed", "rules: [")},
		{"invalid proxy", lifecycleWriteProfile(t, options, "invalid", "proxies: [{name: invalid, type: unknown}]\n")},
	}
	for _, item := range cases {
		t.Run(item.name, func(t *testing.T) {
			next := options
			next.ConfigPath = item.path
			if err := start(next); err == nil {
				stop()
				t.Fatal("selected configuration error started an empty core")
			}
			if _, online := runningProfile(); online || eng.running || eng.tun != nil {
				t.Fatal("failed start published a running core")
			}
		})
	}
	if err := attachTun(11, tunNetworkOptions{Stack: "gvisor", MTU: 1500, DNSHijacking: true}, hostAttachIdentity()); err == nil {
		t.Fatal("stopped core accepted a TUN")
	}
}

func TestLifecycleOverridesPreventPlatformTunOwnershipBypass(t *testing.T) {
	options := lifecycleOptions(t)
	raw := config.DefaultRawConfig()
	raw.Tun.Enable = true
	raw.Tun.AutoRoute = true
	raw.Tun.AutoRedirect = true
	raw.Tun.AutoDetectInterface = true
	raw.IPTables.Enable = true
	corecfg.ApplyOverrides(raw, options)
	if raw.Tun.Enable || raw.Tun.AutoRoute || raw.Tun.AutoRedirect || raw.Tun.AutoDetectInterface || raw.IPTables.Enable {
		t.Fatal("subscription retained automatic TUN/routing ownership")
	}
	options.Profile = "custom"
	options.ConfigPath = lifecycleWriteProfile(t, options, "custom", "listeners:\n  - name: forbidden\n    type: tun\n    auto-route: true\n")
	if _, err := parseConfig(options.ConfigPath, options); err == nil {
		t.Fatal("custom TUN listener bypassed the platform fd")
	}
}

func TestLifecycleSelectedStartWithoutTunRestoresChoice(t *testing.T) {
	options := lifecycleOptions(t)
	options.Profile = "selected"
	options.ConfigPath = lifecycleWriteProfile(t, options, options.Profile, lifecycleProfile)
	if err := saveSelections(options.HomeDir, options.Profile, map[string]string{"Manual": "REJECT"}); err != nil {
		t.Fatal(err)
	}
	if err := start(options); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		stop()
		lifecycleController(t, options.Controller, false)
	})
	lifecycleController(t, options.Controller, true)
	graph, err := captureProxySnapshot()
	if err != nil {
		t.Fatal(err)
	}
	if graph.Actual["Manual"] != graph.Proxies["REJECT"].ID {
		t.Fatal("selected start did not restore the profile choice")
	}
	if state := eng.Status(); !state.Running || state.Profile != options.Profile ||
		state.TunAttached || state.VpnCreated || state.Forward != "stopped" || state.StartedAt != 0 {
		t.Fatalf("selected start unexpectedly attached forwarding: %+v", state)
	}
}

func TestLifecycleEmptyProfileExpectationCannotOverwriteNewSelection(t *testing.T) {
	options := lifecycleOptions(t)
	if err := start(options); err != nil {
		t.Fatal(err)
	}
	defer stop()
	path := lifecycleWriteProfile(t, options, "first", lifecycleProfile)
	if err := reload(path, "first", new("")); err != nil {
		t.Fatal(err)
	}
	before := *eng.Status()
	if err := reload(path, "first", new("")); err == nil {
		t.Fatal("late empty-core activation overwrote an already loaded profile")
	}
	after := *eng.Status()
	if before != after {
		t.Fatal("rejected empty-core activation changed runtime state")
	}
	if err := reload("", "", new("first")); err != nil {
		t.Fatal(err)
	}
	empty := eng.Status()
	if !empty.Running || empty.Profile != "" || empty.BootID != before.BootID ||
		empty.ConfigRevision != before.ConfigRevision+1 || empty.TunAttached || empty.VpnCreated || empty.ListenersOpen {
		t.Fatalf("clearing last detached profile did not retain warm core: %+v", empty)
	}
	if err := reload(path, "first", nil); err != nil {
		t.Fatal(err)
	}
	if err := attachTun(11, tunNetworkOptions{Stack: "gvisor", MTU: 1500, DNSHijacking: true}, hostAttachIdentity()); err != nil {
		t.Fatal(err)
	}
	if err := reload("", "", new("first")); err == nil {
		t.Fatal("clearing last profile discarded a live TUN")
	}
}

func TestTunNetworkOptionsIgnoresAppAccessFields(t *testing.T) {
	payload := `{"stack":"gvisor","ipv6":true,"dnsHijacking":false,"mtu":1400,"congestionController":"bbr","bypassPrivateRoute":true,"routeAddress":["192.0.2.0/24"],"routeExcludeAddress":[],"appAccessMode":"trusted","excludedApplications":["com.example.direct"],"trustedApplications":["com.example.browser"]}`
	var got tunNetworkOptions
	if err := json.Unmarshal([]byte(payload), &got); err != nil {
		t.Fatalf("tunNetworkOptions failed to ignore app access fields: %v", err)
	}
	want := tunNetworkOptions{
		Stack:                "gvisor",
		IPv6:                 true,
		DNSHijacking:         false,
		MTU:                  1400,
		CongestionController: "bbr",
	}
	if got != want {
		t.Fatalf("decoded tunNetworkOptions = %+v, want %+v", got, want)
	}
}

func TestParseConfigAcceptsSanitizedDesktopConfig(t *testing.T) {
	options := lifecycleOptions(t)
	options.Profile = "desktop"
	options.ConfigPath = lifecycleWriteProfile(t, options, "desktop", `mode: rule
mixed-port: 7890
port: 7890
socks-port: 80
redir-port: 7892
tproxy-port: 7893
interface-name: eth0
routing-mark: 6666
external-ui: /usr/share/metacubexd
external-ui-name: ../ui
external-ui-url: https://example.com/ui.zip
ntp:
  enable: true
  write-to-system: true
dns:
  enable: false
  listen: 0.0.0.0:53
  nameserver: []
  default-nameserver: []
  fake-ip-range: ""
proxies:
  - name: reality-node
    type: vless
    server: 198.51.100.1
    port: 443
    uuid: 11111111-1111-1111-1111-111111111111
    tls: true
    network: tcp
    servername: example.com
    reality-opts:
      public-key: 6b48802222222222222222222222222222222222222
      short-id: 0123
proxy-providers:
  abs:
    type: http
    url: https://example.com/abs.yaml
    path: /etc/mihomo/abs.yaml
rule-providers:
  escape:
    type: http
    behavior: domain
    url: https://example.com/rules.yaml
    path: ../escape.yaml
proxy-groups:
  - name: Proxy
    type: select
    use: [abs]
    proxies: [reality-node, DIRECT]
rules:
  - RULE-SET,escape,Proxy
  - MATCH,Proxy
`)
	cfg, err := parseConfig(options.ConfigPath, options)
	if err != nil {
		t.Fatalf("parseConfig rejected sanitized desktop config: %v", err)
	}
	if cfg.DNS.Listen != "" || !cfg.DNS.Enable || len(cfg.DNS.NameServer) == 0 {
		t.Fatalf("unexpected parsed DNS: %+v", cfg.DNS)
	}
	if cfg.General.TProxyPort != 0 || cfg.General.RedirPort != 0 || cfg.General.Port != 0 ||
		cfg.General.SocksPort != 0 || cfg.General.MixedPort != 7890 {
		t.Fatalf("unexpected parsed ports: %+v", cfg.General.Inbound)
	}
}

// 启动失败时 controller 不会起来，落盘事件日志必须留下关联号、最后到达的阶段和脱敏后的原因（ADR-0047）。
func TestLifecycleStartRecordsEventTrail(t *testing.T) {
	options := lifecycleOptions(t)
	options.Profile = "selected"
	options.Trace = "trace-1"
	options.ConfigPath = lifecycleWriteProfile(t, options, "malformed", "rules: [")
	if err := start(options); err == nil {
		stop()
		t.Fatal("malformed configuration started")
	}
	good := options
	good.Profile = "good"
	good.Trace = "trace-2"
	good.ConfigPath = lifecycleWriteProfile(t, options, "good", lifecycleProfile)
	if err := start(good); err != nil {
		t.Fatalf("start: %v", err)
	}
	if err := stop(); err != nil {
		t.Fatalf("stop: %v", err)
	}
	data, err := os.ReadFile(filepath.Join(options.HomeDir, "logs", "core.jsonl"))
	if err != nil {
		t.Fatal(err)
	}
	type line struct {
		Run    string         `json:"run"`
		Event  string         `json:"ev"`
		Msg    string         `json:"msg"`
		Values map[string]any `json:"kv"`
	}
	var events []line
	for _, raw := range bytes.Split(bytes.TrimSpace(data), []byte("\n")) {
		var item line
		if err := json.Unmarshal(raw, &item); err != nil {
			t.Fatalf("invalid event %q: %v", raw, err)
		}
		events = append(events, item)
	}
	var failed, started, stopped bool
	for _, item := range events {
		switch item.Event {
		case "core_start_failed":
			failed = item.Run == "trace-1" && item.Values["stage"] == "parse_config" &&
				!strings.Contains(item.Msg, options.HomeDir)
		case "core_started":
			started = item.Run == "trace-2"
		case "core_stop":
			stopped = true
		}
	}
	if !failed || !started || !stopped {
		t.Fatalf("missing lifecycle events (failed=%v started=%v stopped=%v): %s", failed, started, stopped, data)
	}
}
