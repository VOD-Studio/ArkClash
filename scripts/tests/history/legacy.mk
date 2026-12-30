# 与归档中的 Makefile 一起加载；仅在旧检出的隔离副本中使用。
export CGO_ENABLED=1
export GOMAXPROCS=3
export CGO_CPPFLAGS=-I $(CURDIR)/deps/quickjs
export GOMODCACHE=$(CURDIR)/mod-cache
export GOCACHE=$(CURDIR)/build-cache
export GOTOOLCHAIN=go1.27.4
COMMON=-mod=readonly -modfile=$(CURDIR)/deps/go.mod -count=1 -timeout=60s -v
.PHONY: prepare-replay go-replay
prepare-replay:
	scripts/core/prepare-deps.sh deps
	cp -R scripts/tests/mihomo/. deps/mihomo/
go-replay:
	cd core && go test $(COMMON) $(TAGS) -run '^($(TEST))$$' $(PKG)
