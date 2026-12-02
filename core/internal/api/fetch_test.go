package api

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/VOD-Studio/ArkClash/core/internal/subfetch"
	"github.com/metacubex/http"
	"github.com/metacubex/http/httptest"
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
