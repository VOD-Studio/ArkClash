# ADR-0052：精简 CI/CD 流水线、移除 CI 调试签名包与双层发布说明

## 状态

已采纳（扩展 [ADR-0006](0006-layered-ci.md)）。

## 背景

随着官网、CodeQL、PR 标题检查与多变体 HAP 陆续接入，原有 CI/CD 暴露出几个问题：

1. **Workflow 数量过多且运行刷屏**：仓库内有 9 个 `.yml`（加上 GitHub 动态项共 11 栏）。`core.yml`、`hap.yml` 只是纯复用单元却长期占据左侧栏；`pr-title.yml` 缺少 `concurrency` 且监听 `edited`（编辑 PR 描述也会触发）；含文档改动的 PR 每次推送会同时触发 `CI`、`PR 标题`、`Website` 三条运行，外部 fork PR 等待批准期间极易堆积大量超时失败记录。
2. **变更粒度过粗与单测缺口**：`changes.py` 只有 `build=true|false`，纯改 ArkTS UI 也会重跑 Go 编译与 `-race` 竞态测试；`RELEASE_MERGE` 正则只匹配 merge commit，未匹配实际使用的 squash 合并（`chore(main): release x.y.z`），导致每次发版在 `main` 上重复跑完整 CI；同时 `scripts/tests/*.test.mjs` 的客户端与界面宿主单测未接入 CI。
3. **多余的 CI 调试签名包与依赖抖动**：CI 与 Release 注入 `HARMONYOS_SIGNING_BUNDLE` 生成 `debug-signed.hap`，仅能装在维护者调试 Profile 登记的设备上，增加密钥维护面；打包 `default` 与 `tablet-pc` 重复跑两遍 `ohpm install` 与 `script-editor/build.sh`，且缺少 `ohpm` 缓存与重试，上游 503 易拖挂整条 CI。
4. **Release 更新日志偏开发者视角**：`release-please` 直接输出英文 `**scope:**`、长 commit SHA 链接与 `refactor`/`toolchain` 等内部提交，在应用商店或更新说明中阅读体验差。

## 决定

1. **9 个 workflow 精简为 4 个 + 2 个 composite actions**：
   - 将 `core.yml`、`hap.yml` 下沉为 `.github/actions/build-core` 与 `.github/actions/build-hap`。
   - `ci.yml`（`CI`）：合并原 `pr-title.yml`（转为快速检查中的非阻断 warning）与 `website.yml` 的 PR 预检；`pull_request` 仅监听 `opened`、`reopened`、`synchronize`，不再监听 `edited`；保持 `CI 通过` 汇总检查名不变，兼容现有 `main 保护` ruleset。
   - `release.yml`（`Release`）：合并原 `release-please.yml` 与 `release.yml`，**改为默认手动发版 + Draft Release**——普通 PR 合并到 `main` 不再触发；手动 `Run workflow (action=prepare)` 才创建/更新发版 PR；合并发版 PR 改动 `.release-please-manifest.json` 后自动构建并生成 **Draft Release**（`release-please-config.json` 开启 `"draft": true`），预览确认后手动点击 Publish 公开并打 tag。
   - `pages.yml`（`Pages`）：仅负责 `main` 命中官网/文档路径或手动触发时的 GitHub Pages 部署。
   - `maintenance.yml`（`Maintenance`）：合并原 `scheduled.yml` 与 `codeql.yml` 的每周定时任务；`vuln` 在存量漏洞（#8）修复前使用 `continue-on-error: true`，不把整条定时运行标红。
2. **细粒度变更检测、缓存与单测接入**：
   - `scripts/ci/changes.py` 输出 `core` / `ui` / `build` / `website` / `deps`，同时识别 merge commit 与 squash 合并的 `release-please` 提交。
   - `build-core` 与 `build-hap` 支持分层缓存与两档干净开关（`fresh-tools` / `fresh-build`）：
     - 内部 PR / `main` / 发版 / 每周维护单机连续执行 `build-core`（`upload-artifact: false`）与 `build-hap`（`download-artifact: false`），免去 73 MB `libclash` artifact 跨 job 倒手与额外 runner 启动；`setup-harmonyos-tools` 在可用磁盘低于 18 GB 时自动清理预装 Android/.NET/GHC；外部 fork PR 仍走独立的只读无 secret `core` 任务。
     - `build-core` 缓存 `.so` 产物、`.toolchain/go*-ohos-arm64` + `quickjs*` 补丁工具链与 `~/.cache/go-build` 增量编译缓存；`build-hap` 缓存 Geo、`ohpm`（锁文件精确命中时跳过联网，未命中时由 `scripts/ci/ohpm-install.sh` 退避重试）、`script-editor` 打包产物与 `hvigor`/`entry/.cxx` 增量输出；`website` 与 `pages.yml` 缓存 `~/.bun/install/cache`。
     - 发版使用 `fresh-tools: false` + `fresh-build: true`（复用经 SHA-256 校验的 NDK/CLT 下载缓存，编译产物 100% 干净重编）；每周维护保持双 `true`，持续验证上游下载地址可用性。
     - `build-hap` 单次执行依赖安装与脚本编辑器打包（`SKIP_PREP=1`、`SKIP_OHPM=1`），并在 `ui=true` 时运行 14 个客户端/界面宿主单测；`checks` 每次执行 `scripts/tests/ci.test.mjs`。
3. **移除 CI 调试签名包（`debug-signed.hap`）**：
   - 删除 `scripts/ci/setup-signing.sh`、`scripts/ci/export-signing-bundle.sh` 及全部 workflow 中的 `HARMONYOS_SIGNING_BUNDLE` 注入。
   - CI 与 GitHub Release 仅产出未签名包（`ArkClash-<版本>-unsigned.hap`、`ArkClash-<版本>-tablet-pc-unsigned.hap`）、`SHA256SUMS` 与来源证明。
   - 本机 `make hap` / `make run` 仍读取开发者本机未提交的 `build-profile.json5` 自动签名，不受影响；`AppUpdate.ets` 保留对历史 Release 资产名的兼容。
4. **简洁正式的双层发布说明**：
   - `release-please-config.json` 统一分组为「新增功能 / 体验优化 / 问题修复」，隐藏 `refactor`。
   - 新增 `scripts/ci/format-release-notes.py`：若存在 `docs/releases/<tag>.md` 则直接采用手写/润色正文，否则自动清洗 `release-please` 输出（去除英文 scope、commit SHA / PR 链接、去重、隐藏内部 scope 与重构项，全内部提交时提供默认摘要）；**不使用表情符号，不插入安装包说明表**；底部以 `<details>` 折叠保留原始技术变更与 `SHA256SUMS` / `gh attestation verify` 校验命令，并通过 HTML 注释标记保证补传幂等。

## 后果

- 每次 PR 推送只产生 1 条 `CI` 运行，编辑 PR 正文不再刷屏，侧边栏 workflow 数量减半。
- 纯 UI PR 跳过 Go `-race` 测试并可命中内核 `.so` 缓存，同时获得 ArkTS 客户端宿主单测保障。
- 发版页面与复制给应用市场的更新说明简洁规范，且仓库不再需要在 CI 中托管调试私钥（`HARMONYOS_SIGNING_BUNDLE` 可在 GitHub Secrets 中移除）。
- CodeQL 由 PR/push 调整为每周定时与手动触发；如需在每次 `main` 合并内核时即时扫描，可另增轻量 `security.yml`。
