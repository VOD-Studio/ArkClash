#!/usr/bin/env bash
# 带退避重试的 ohpm 依赖安装，缓解 ohpm.openharmony.cn 偶发 503 导致的 CI 抖动。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/env.sh
source "$ROOT/scripts/env.sh"
cd "$ROOT"

delays=(5 15)
for attempt in 1 2 3; do
  if "$OHPM" install --all; then
    exit 0
  fi
  if [[ "$attempt" -eq 3 ]]; then
    echo "ohpm install 连续 3 次失败" >&2
    exit 1
  fi
  wait_sec="${delays[$((attempt - 1))]}"
  echo "ohpm install 第 ${attempt} 次失败，${wait_sec}s 后重试..." >&2
  sleep "$wait_sec"
done
