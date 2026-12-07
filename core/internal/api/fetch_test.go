package api

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/VOD-Studio/ArkClash/core/internal/subfetch"
	"github.com/metacubex/http"
	"github.com/metacubex/http/httptest"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

func TestFetchAndPrefetchPathCheckConcurrentWithReload(t *testing.T) {
	options := apiLifecycleOptions(t)
	firstPath := apiWriteProfile(t, options, "one", apiLifecycleProfile)
	secondPath := apiWriteProfile(t, options, "two", apiLifecycleProfile)
	options.Profile = "one"
	options.ConfigPath = firstPath
	if err := testEng.Start(options); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := testEng.Stop(); err != nil {
			t.Fatal(err)
		}
	})

	outsidePath := filepath.Join(t.TempDir(), "escape.yaml")
	if err := os.WriteFile(outsidePath, []byte(apiLifecycleProfile), 0o600); err != nil {
		t.Fatal(err)
	}

	var wg sync.WaitGroup
	wg.Add(3)
	go func() {
		defer wg.Done()
		for i := range 8 {
			path, name := secondPath, "two"
			if i%2 == 1 {
				path, name = firstPath, "one"
			}
			if err := testEng.Reload(path, name, nil); err != nil {
				t.Errorf("reload %d: %v", i, err)
				return
			}
		}
	}()
	go func() {
		defer wg.Done()
		for range 20 {
			if _, err := subfetch.Prefetch(outsidePath, testSrv.subfetchView); err == nil || err.Error() != "invalid_profile_path" {
				t.Errorf("prefetch outside path=%v, want invalid_profile_path", err)
				return
			}
			if n, err := subfetch.Prefetch(firstPath, testSrv.subfetchView); err != nil || n != 0 {
				t.Errorf("prefetch valid path: n=%d err=%v", n, err)
				return
			}
		}
	}()
	go func() {
		defer wg.Done()
		for range 20 {
			res := subfetch.Fetch(subfetch.Request{URL: "http://127.0.0.1:1/sub", Path: outsidePath}, testSrv.subfetchView)
			if res.Error != "invalid_profile_path" {
				t.Errorf("fetch outside path=%+v, want invalid_profile_path", res)
				return
			}
		}
	}()
	wg.Wait()
}

func TestPrefetchHTTPProvidersWithoutForwarding(t *testing.T) {
	options := apiLifecycleOptions(t)
	firstPath := apiWriteProfile(t, options, "one", apiLifecycleProfile)
	options.Profile = "one"
	options.ConfigPath = firstPath
	if err := testEng.Start(options); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := testEng.Stop(); err != nil {
			t.Fatal(err)
		}
	})

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/prefetch.yaml" {
			_, _ = w.Write([]byte("payload:\n  - 'prefetched.example.test'\n"))
			return
		}
		http.NotFound(w, r)
	}))
	defer srv.Close()

	cachePath := filepath.Join(options.HomeDir, "prefetched-rules.yaml")
	prefetchCfg := fmt.Sprintf(`mode: rule
rule-providers:
  prefetched:
    type: http
    behavior: domain
    format: yaml
    url: %s/prefetch.yaml
    path: %s
rules:
  - RULE-SET,prefetched,DIRECT
  - MATCH,DIRECT
`, srv.URL, cachePath)
	secondPath := apiWriteProfile(t, options, "two", prefetchCfg)

	n, err := subfetch.Prefetch(secondPath, testSrv.subfetchView)
	if err != nil {
		t.Fatalf("prefetch without forwarding failed: %v", err)
	}
	if n != 1 {
		t.Fatalf("prefetch count=%d, want 1", n)
	}
	if _, err := os.Stat(cachePath); err != nil {
		t.Fatalf("expected prefetched provider cache file: %v", err)
	}
}

func TestGistSubscriptionURLImportStartAndReload(t *testing.T) {
	options := apiLifecycleOptions(t)
	bootstrapPath := apiWriteProfile(t, options, "bootstrap", apiLifecycleProfile)
	options.Profile = "bootstrap"
	options.ConfigPath = bootstrapPath
	if err := testEng.Start(options); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := testEng.Stop(); err != nil {
			t.Fatal(err)
		}
	})

	release := make(chan struct{})
	var closeOnce sync.Once
	unlock := func() { closeOnce.Do(func() { close(release) }) }
	defer unlock()

	var proxyServed atomic.Bool
	var ruleSawProxyFirst atomic.Bool
	var srvURL string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/gist/raw/config.yaml":
			w.Header().Set("Content-Type", "text/plain; charset=utf-8")
			var b strings.Builder
			fmt.Fprintf(&b, `mode: rule
pr: &pr { type: select, proxies: [Bootstrap-1, DIRECT], use: [airport] }
d: &d { type: http, behavior: domain, format: yaml, interval: 86400 }
proxies:
  - { name: Bootstrap-1, type: ss, server: 10.9.0.1, port: 8388, cipher: aes-128-gcm, password: pass }
proxy-providers:
  airport:
    type: http
    url: %s/airport.yaml
    path: ./providers/airport.yaml
    interval: 3600
rule-providers:
  fast_rules:
    <<: *d
    url: %s/fast-rules.yaml
    path: ./rules/fast.yaml
  blocked_github_rules:
    <<: *d
    url: %s/hanging-rules.yaml
    path: ./rules/blocked.yaml
proxy-groups:
`, srvURL, srvURL, srvURL)
			for i := 1; i <= 18; i++ {
				fmt.Fprintf(&b, "  - { name: Group-%02d, <<: *pr }\n", i)
			}
			b.WriteString("rules:\n  - RULE-SET,fast_rules,Group-01\n  - RULE-SET,blocked_github_rules,Group-02\n  - MATCH,DIRECT\n")
			_, _ = w.Write([]byte(b.String()))
		case "/airport.yaml":
			time.Sleep(40 * time.Millisecond)
			proxyServed.Store(true)
			_, _ = w.Write([]byte("proxies:\n  - { name: HK-01, type: ss, server: 10.5.0.1, port: 8388, cipher: aes-128-gcm, password: pass }\n  - { name: JP-01, type: ss, server: 10.5.0.2, port: 8388, cipher: aes-128-gcm, password: pass }\n"))
		case "/fast-rules.yaml":
			ruleSawProxyFirst.Store(proxyServed.Load())
			_, _ = w.Write([]byte("payload:\n  - 'gist-test.example.org'\n"))
		case "/hanging-rules.yaml":
			select {
			case <-r.Context().Done():
			case <-release:
			}
		default:
			http.NotFound(w, r)
		}
	}))
	srvURL = srv.URL
	defer func() {
		unlock()
		srv.Close()
	}()

	// 1. 模拟待机时系统下载 Gist 托管的 text/plain 订阅，内核处理已落盘的正文。
	gistPath := filepath.Join(options.HomeDir, "profiles", "gist.yaml")
	request, err := http.NewRequest(http.MethodGet, srv.URL+"/gist/raw/config.yaml", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("User-Agent", "ArkClash clash.meta")
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	source := gistPath + ".download"
	writeErr := subfetch.WriteBody(source, response.Body, subfetch.Limit)
	response.Body.Close()
	if response.StatusCode != http.StatusOK || writeErr != nil {
		t.Fatalf("system download: HTTP %d, write: %v", response.StatusCode, writeErr)
	}
	emptyKey := ""
	route := testSrv.subfetchView().Route
	res := subfetch.Fetch(subfetch.Request{
		Path:         gistPath,
		SourcePath:   source,
		AgeSecretKey: &emptyKey,
		Route:        &route,
	}, testSrv.subfetchView)
	if res.Error != "" || res.Status != http.StatusOK {
		t.Fatalf("subfetch Gist config failed: %+v", res)
	}

	// 2. 热切换到该 Gist 配置：即便存在挂起不回包的 GitHub rule-provider，也必须毫秒级完成。
	reloadAt := time.Now()
	if err := testEng.Reload(gistPath, "gist", nil); err != nil {
		t.Fatalf("reload Gist profile failed: %v", err)
	}
	if elapsed := time.Since(reloadAt); elapsed > 2*time.Second {
		t.Fatalf("reload Gist profile blocked for %v", elapsed)
	}

	// 3. 验证后台先加载 proxy-provider，再加载 rule-provider，且节点与规则均自动生效。
	deadline := time.Now().Add(3 * time.Second)
	for {
		pp := tunnel.Providers()["airport"]
		rp := tunnel.RuleProviders()["fast_rules"]
		if pp != nil && pp.Count() == 2 && rp != nil && rp.Match(&C.Metadata{Host: "gist-test.example.org"}, C.RuleMatchHelper{}) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for async Gist providers: proxyCount=%d ruleMatched=%v",
				tunnel.Providers()["airport"].Count(),
				tunnel.RuleProviders()["fast_rules"].Match(&C.Metadata{Host: "gist-test.example.org"}, C.RuleMatchHelper{}))
		}
		time.Sleep(15 * time.Millisecond)
	}
	if !ruleSawProxyFirst.Load() {
		t.Fatal("expected proxy-provider to load before rule-provider in background batch")
	}

	// 4. Stop 必须立刻取消挂起中的 blocked_github_rules，不能等待 20s HTTP 超时。
	stopAt := time.Now()
	if err := testEng.Stop(); err != nil {
		t.Fatalf("stop after Gist profile failed: %v", err)
	}
	if elapsed := time.Since(stopAt); elapsed > 2*time.Second {
		t.Fatalf("stop took %v waiting on hanging rule provider", elapsed)
	}
}
