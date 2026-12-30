#!/usr/bin/env bash
set -euo pipefail
repo=$PWD
mkdir -p .toolchain dist/history-runs
temp=$(mktemp -d "$repo/.toolchain/diag-history-XXXXXXXX")
trap 'chmod -R u+w "$temp"; rm -rf -- "$temp"' EXIT
export GOMODCACHE="$temp/modules" GOCACHE="$temp/build-cache" GOMAXPROCS=4 CGO_ENABLED=1
mkdir -p "$temp/.toolchain"
for cache in .toolchain/quickjs-hidden-v1-0.12.2-*; do
  if [[ -d $cache ]]; then cp -R "$cache" "$temp/.toolchain/"; fi
done
cd "$temp"
# 两版使用同一组依赖锁和准备脚本，仅替换归档中的内核源文件。
git -C "$repo" archive 30f0984c .go-version scripts core/go.mod core/go.sum | tar -xf -
GOTOOLCHAIN="go$(<.go-version)"
export GOTOOLCHAIN
bash scripts/prepare-core-modfile.sh "$temp/deps"
quickjs=$(bash scripts/prepare-quickjs.sh)
export CGO_CPPFLAGS="-I $quickjs"
name=TestShutdownAllowsDiagnosticsToRejectAStaleSubscription
for rev in '30f0984c^' '30f0984c'; do
  dest="$temp/$rev"
  mkdir -p "$dest"
  git -C "$repo" archive "$rev" core | tar -x -C "$dest"
  cp "$repo/scripts/tests/history/locks_test.go" "$dest/core/"
  log="$repo/dist/history-runs/locks-$rev.log"
  rc=0
  (cd "$dest/core"; go test -mod=readonly -modfile="$temp/deps/go.mod" -timeout=10s -count=1 -run "^$name\$" -v .) > "$log" 2>&1 || rc=$?
  if [[ $rev == *'^' ]]; then
    if [[ $rc != 1 ]] || ! grep -Fq -- "--- FAIL: $name (" "$log" || ! grep -Fq '停止态诊断订阅反取了引擎锁' "$log"; then
      tail -24 "$log"
      exit 1
    fi
  elif [[ $rc != 0 ]] || ! grep -Fq -- "--- PASS: $name (" "$log"; then
    tail -24 "$log"
    exit 1
  fi
  echo "Locks-001 $rev 通过指定对照"
done
