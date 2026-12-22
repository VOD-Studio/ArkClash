# ADR-0064：MITM 托管覆写设置与前端工作台

## 状态

已采纳。扩展 [ADR-0063](0063-embedded-mitm-and-script-runtime.md)。

## 背景

[ADR-0063](0063-embedded-mitm-and-script-runtime.md) 已在 `libclash.so` 中接入 Mahoro 的 TLS MITM、明文 HTTP Engine、Rewrite、Map Local、内存抓包/HAR/重放以及 Surge/Loon/Stash 模块与 JS 脚本运行时，并开放内部 `/mitm/*` 控制器接口。此前这些能力仅能通过手写配置 YAML 启用，用户在客户端界面内既无法直接开关和配置 MITM，也缺少证书导出引导、实时抓包检视、重放和模块/重写/脚本管理页面。

## 决定

1. **独立的托管覆写层 `mitm-settings.json` 与控制面接口**：
   - 在 `ark-config::mitm` 定义 `MitmSettings`（默认 `enabled: false`），持久化在 `mitm-settings.json` 并纳入 `ark-backup-core` 常规设置白名单（私钥 `mitm-ca.key` 仍严格排除在备份外）。
   - `enabled: false` 时 `mitm::apply` 为零开销空操作，完全保留配置 YAML 自身声明；`enabled: true` 时在配置合成阶段将托管的 TLS 参数/域名、HTTP Engine、Capture、Rewrite、Map Local、Script 与 Module 合并入文档，随后统一经 `mitm::confine` 校验沙箱隔离路径。
   - 在内部控制器 `/arkclash/` 下新增 `POST /arkclash/mitm/settings`（修订冲突保护 + 便携存储锁 + 原子热切换提交）与 `POST /arkclash/mitm/ca/regenerate`（仅允许默认沙箱 CA，原地热替换 `RootCaStore` 且不重建 TUN）；两条路由严格限于带内部密钥的 `127.0.0.1:19090`，不暴露给外置面板。
2. **遵循分层约束的前端架构**：
   - 将被 `features/tools/` 与 `features/mitm/` 共用的界面基元（`SettingsSection`、`LatestPill`、`RecordListBase`、`RecordDetailParts`）上提至 `components/`，保持 `scripts/check-arch.py` 零跨 feature 依赖。
   - `client/MitmSettings.ets`、`client/Mitm.ets`、`client/MitmCaptures.ets` 封装控制面请求、离线锁提交、隔离资产导入（`mitm/{modules,scripts,map-local}/`）与有界 WebSocket 抓包流（仅抓包页可见且前台时订阅，离页即断流）。
   - `features/mitm/` 按「一核四翼 + 抓包工作台」组织：总览页（`MitmPage`，24vp 状态主卡 + `InlineExpand` Root CA 卡片与鸿蒙安装三步抽屉 + Pinning 绕过抽屉 + 托管参数抽屉）、抓包工作台（`MitmCapturesPage` + `MitmCaptureDetailSheet` + `MitmReplaySheet`，复用 `PressLight`、`PulseDots`、`SourceCodeViewer`、`DiagnosticExportSheet` 脱敏 HAR 导出）、模块管理（`MitmModulesPage`）、重写与映射（`MitmRewritesPage`）及脚本与键值存储（`MitmScriptsPage`）。
   - 工具页在「网络与内核」组增加「MITM」主入口，并在抓包启用时于「记录」组条件露出「抓包」快捷入口；动效全链路复用 `RowExpandTransition`、`HeaderSearch`、`CapsuleSeg`、`InlineExpand`、`PressLight`、`SheetParts` 弹簧参数并完整支持减弱动态。

## 后果

- **正面**：用户无需手写 YAML 即可在应用内完成 TLS 解密配置、根证书导出安装、实时抓包/重放/HAR 脱敏导出与第三方模块/重写/脚本管理；视觉与动效与现有界面保持一致，未开启 MITM 时保持零冷启动和零待机开销。
- **代价与后续**：`mitm-settings.json` 受 128 KiB 常规设置上限约束，较大本地模块与脚本通过文件导入写入沙箱隔离目录 `mitm/{modules,scripts,map-local}/` 并以相对路径引用。
