#!/usr/bin/env bash
# 经根目录的 make test TESTS=history 进入，使用已经解析的项目工具链。
set -euo pipefail
here=scripts/tests/history
export PYTHONDONTWRITEBYTECODE=1
read -r -a cases <<< "${CASES:-}"
case "${HISTORY_SET:-archive}" in
  archive)
    node --test "$here"/{home,menus,tools,retired,groups,cards,pages,diagnostic-views,tabs,pending-actions}.mjs
    python3 "$here/process_group_test.py"
    python3 "$here/harness.py"
    ;;
  replay) python3 "$here/replay.py" "${cases[@]}" ;;
  native|upstream) bwrap --unshare-net --bind / / --dev-bind /dev /dev -- python3 "$here/$HISTORY_SET.py" ;;
  compiler) python3 "$here/compile.py" ;;
  attributes|auxv|dav|queue) python3 "$here/$HISTORY_SET.py" ;;
  pins) python3 "$here/pins.py" "${cases[@]}" ;;
  screens) python3 "$here/screens.py" "${HDC_TARGET:?指定独立测试机}" "${cases[@]}" ;;
  ci|go-build) node --test "$here/$HISTORY_SET.mjs" ;;
  go) python3 "$here/legacy.py" "${cases[@]}" ;;
  locks) bash "$here/locks.sh" ;;
  arm|abi) uv run --no-project --with unicorn==2.1.4 python "$here/$HISTORY_SET.py" ;;
  phone) python3 "$here/phone.py" "${SCENE:?指定 before、after 或 current}" "${HDC_TARGET:?指定独立测试机}" ;;
  *) echo "未知历史测试组：$HISTORY_SET" >&2; exit 2 ;;
esac
