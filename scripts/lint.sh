#!/usr/bin/env bash
# 代码检查。用法：lint.sh [rust] [shell] [arch] [arkts] [actions] [commits] [vuln]，
# 不带参数（或 all）时跑除 vuln 以外的全部检查；vuln 要联网下载漏洞库，单独跑。
# 缺少某个工具时跳过对应检查并提示；CI 里这些工具都齐全。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/env.sh
source "$ROOT/scripts/env.sh"
cd "$ROOT"

checks=("$@")
if [[ ${#checks[@]} -eq 0 || "${checks[0]}" == "all" ]]; then
  checks=(rust shell arch arkts actions commits)
fi
failed=0

lint_rust() {
  if ! command -v cargo >/dev/null; then
    echo "跳过：没有安装 cargo"
    return
  fi
  echo "== rustfmt & clippy (core/rust)"
  scripts/core/rust.sh lint || failed=1
}

lint_shell() {
  echo "== shellcheck"
  if command -v shellcheck >/dev/null; then
    find scripts -name '*.sh' -print0 | xargs -0 shellcheck || failed=1
  else
    echo "跳过：没有安装 shellcheck"
  fi

  echo "== 变量后紧跟中文"
  # UTF-8 环境下 bash 会把紧跟在变量名后面的中文字节也算进变量名："$x，" 读的不是 x，
  # set -u 时直接报 unbound variable。shellcheck 查不出来，这里单独查：要写成 "${x}，"。
  local hits
  hits="$(LC_ALL=C grep -rnE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~[:space:]]' scripts .github Makefile \
    --include='*.sh' --include='*.yml' --include=Makefile | LC_ALL=C grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
  if [[ -n "$hits" ]]; then
    echo "$hits" >&2
    echo "变量后紧跟中文时加花括号，写成 \${var}" >&2
    failed=1
  fi
}

lint_arch() {
  echo "== 分层规则"
  python3 scripts/check-arch.py || failed=1

  echo "== scripts 目录"
  # 顶层只放跨领域的入口与共用环境，名单固定；领域入口和材料进各自子目录，见 docs/ci.md「脚本目录」。
  local entry name target
  for entry in scripts/*; do
    [[ -f "$entry" ]] || continue
    name="${entry#scripts/}"
    case "$name" in
      env.sh | check-arch.py | build-hap.sh | device.sh | lint.sh | test.sh) ;;
      *)
        echo "scripts/${name} 不属于顶层名单：按领域放进 scripts/ 的子目录（见 docs/ci.md「脚本目录」）" >&2
        failed=1
        ;;
    esac
  done
  # Makefile 引用的脚本必须存在，移动脚本时不会留下失效的目标。
  while IFS= read -r target; do
    if [[ ! -f "$target" ]]; then
      echo "Makefile 引用的 $target 不存在" >&2
      failed=1
    fi
  done < <(grep -oE 'scripts/[A-Za-z0-9_./-]+\.(sh|py|mjs)' Makefile | sort -u)
}

lint_arkts() {
  echo "== codelinter"
  if [[ -n "${CODELINTER:-}" && -x "$CODELINTER" ]]; then
    # CLT 26 可能吞掉错误位，或在检查中断后仍打印无缺陷。后面的汇总不能清除前面的错误。
    "$CODELINTER" -c code-linter.json5 -e error . 2>&1 | awk '
      { print }
      /Some error occurred during linting\./ { errors = 1 }
      /^-Defects: *[0-9]+; *Errors: *[1-9][0-9]*;/ { errors = 1 }
      END { exit errors + 0 }
    ' || failed=1
  else
    echo "跳过：codelinter 只在 Command Line Tools 里有（CI 会跑）"
  fi
}

# workflow 静态检查（actionlint）和安全审计（zizmor：注入、权限、凭据泄露等）。
ZIZMOR_VERSION="1.32.0"
lint_actions() {
  echo "== actionlint"
  if command -v actionlint >/dev/null; then
    actionlint || failed=1
  else
    echo "跳过：没有安装 actionlint（brew install actionlint）"
  fi

  echo "== zizmor"
  # 有 GH_TOKEN 时 zizmor 会联网检查，比如固定的 SHA 是否真的属于那个 action 仓库。
  local zizmor=()
  if command -v zizmor >/dev/null; then
    zizmor=(zizmor)
  elif command -v uvx >/dev/null; then
    zizmor=(uvx "zizmor@$ZIZMOR_VERSION")
  elif command -v pipx >/dev/null; then
    zizmor=(pipx run "zizmor==$ZIZMOR_VERSION")
  fi
  if [[ ${#zizmor[@]} -gt 0 ]]; then
    "${zizmor[@]}" --quiet .github || failed=1
  else
    echo "跳过：没有 zizmor、uvx 或 pipx"
  fi
}

lint_commits() {
  echo "== 提交信息"
  # CI 传入 PR 的范围；本机默认检查当前分支相对 origin/main 的提交。
  python3 scripts/ci/check-commits.py "${COMMIT_RANGE:-origin/main..HEAD}" || failed=1
}

lint_vuln() {
  echo "== cargo audit"
  local tools="$ROOT/.toolchain"
  cargo install --root "$tools" --locked --version '=0.23.0' cargo-audit || { failed=1; return; }
  "$tools/bin/cargo-audit" audit --file core/rust/Cargo.lock || failed=1
}

for check in "${checks[@]}"; do
  case "$check" in
    rust) lint_rust ;;
    shell) lint_shell ;;
    arch) lint_arch ;;
    arkts) lint_arkts ;;
    actions) lint_actions ;;
    commits) lint_commits ;;
    vuln) lint_vuln ;;
    *) echo "未知检查：$check" >&2; exit 2 ;;
  esac
done
exit "$failed"
