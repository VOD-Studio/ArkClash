.PHONY: sync-kb check test build package clean

sync-kb:
	bash scripts/sync-kb.sh

check:
	@test -z "$$(gofmt -l .)" || { gofmt -l .; exit 1; }
	go vet ./...

test: sync-kb
	go test -race -v ./...

build: sync-kb
	CGO_ENABLED=0 go build -trimpath -o dist/plugin ./cmd/arkclash-kb

package:
	bash scripts/package.sh

clean:
	rm -rf dist
