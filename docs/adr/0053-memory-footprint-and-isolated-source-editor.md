# ADR-0053：源码编辑器独立子进程隔离、内核内存约束与统一 PSS 统计

## 状态

已采纳（扩展 [ADR-0008](0008-bind-core-sockets-to-physical-network.md)、[ADR-0013](0013-runtime-host-process-evidence.md)、[ADR-0019](0019-app-diagnostics-capture.md)）。

## 背景

在 API 26 真机（Pura 70 Ultra）长时间使用后，ArkClash 的 UI 与 VPN 两个进程合计常驻内存（RSS）可达约 732–749 MB（PSS 合计 489–505 MB）。通过 `hidumper --mem` 与 `ps -T` 逐项拆解，定位出四类根因：

1. **ArkWeb 源码编辑器（CodeMirror 6）加载后永久滞留 UI 进程**：打开一次配置/脚本/规则集编辑器即在主 UI 进程内 `dlopen` `libarkweb_engine.so`（约 84–96 MB）、分配 `arkweb-pa heap`（约 13.5 MB）、初始化进程内 GPU/Viz 线程与 GL/Graph 显存（约 20–39 MB）以及约 40–50 条 Chromium 线程；离开页面后即使组件卸载，引擎、线程与 `jemalloc` 缓存仍滞留进程内，且原先未解除 `ArkEditorStatus` JS 桥注册、未调用 ArkWeb 内存回收接口。
2. **VPN 进程 Go 堆冗余与出站 Cgo 线程膨胀**：内核使用默认 `GOGC=100` 且未设置 `GOMEMLIMIT`，启动/热切换解析配置后的峰值内存（`VmHWM` 可达 250 MB）与稳态堆冗余较大；每个代理节点在 `Proxy.rawDefinition` 中常驻深拷贝 `map[string]any` 树，增加堆占用与 GC 扫描负担；`core/internal/platform/socket.go` 每次出站拨号都经 Cgo 同步执行 `OH_NetConn_GetDefaultNet` Binder IPC，并发测速或突发连接时拉起 60 余条永不退出的 Go OS 线程。
3. **UI 诊断与头像缓存离页不释放**：`connectionRecords`、`dnsRecords`、`cachedLogsState` 与 `contributorAvatars`（解码后的 `PixelMap`）在页面销毁后仍常驻模块级单例。
4. **首页内存卡口径不一致导致读数偏大**：原先 `/memory` 仅提供 VPN 进程 RSS，卡片为了统一单位对界面和内核都展示了 RSS，将约 200+ MB 系统共享页一并计入主数值。

## 决定

1. **将 ArkWeb 源码编辑器隔离至独立子进程（支持多进程嵌入的设备），并为不支持设备补齐显式释放**：
   - 新增 `SourceEditorExtensionAbility`（`type: "embeddedUI"`, `exported: false`）与承载页 `pages/SourceEditorHost`，由 `components/SourceCodeEditor.ets` 在 `abilityManager.isEmbeddedUIExtensionSupported()` 为 `true` 时通过 `EmbeddedComponent` 嵌入加载，主 UI 进程不实例化 `WebviewController`。
   - 宿主与子进程通过 `shared/SourceEditorBridge.ets` 封装的沙箱内 `LocalSocket`（带单次随机会话令牌校验、分片 UTF-8 行解码）传输控制指令与状态事件，大文本读写经沙箱 `cacheDir/se/<sessionId>/` 临时文件交换并在会话结束时立即清理。
   - 子进程登记自身 `{ pid, name }` 到 `filesDir/source-editor-process.json`，`shared/Runtime.ets` 的 `runtimeMayBeActive` 将桌面卡片进程与独立编辑器子进程均纳入已知非核心进程白名单（仍严格核对 PID 与进程名，任何未知进程或损坏标记一律保守拦截）。
   - 当独立编辑器扩展最后一个会话销毁后延迟 350 ms 清理身份标记并调用 `ProcessManager.exit(0)`，由系统彻底回收 Chromium、GPU 与线程。
   - 在 `isEmbeddedUIExtensionSupported()` 为 `false` 或嵌入启动失败的设备上自动回退至内联 `SourceCodeWebView`，启用 `WebDestroyMode.FAST_MODE`，并在 `aboutToDisappear` 中依次执行 `deleteJavaScriptRegister('ArkEditorStatus')`、`removeCache(true)`、`clearHistory()`、`loadUrl('about:blank')`、`terminateRenderProcess()` 与 `trimMemoryByPressureLevel(MEMORY_PRESSURE_LEVEL_CRITICAL)`。
2. **约束 Go 内核堆内存并缓存出站默认物理网络句柄**：
   - `core/cmd/clash/lib.go` 在 `init()` 中配置 `debug.SetGCPercent(40)` 与 `debug.SetMemoryLimit(80 << 20)`，并在 `Start`、`Reload`、`DetachTun`、`Stop` 及有效 `Prefetch` 完成后延后 2 秒异步合并执行 `debug.FreeOSMemory()`，不影响冷启动或切换延迟。
   - `scripts/core/patches/mihomo/provider-manage.patch` 将 `Proxy.rawDefinition` 改为无指针紧凑 JSON `[]byte`，仅在用户主动导出节点定义（`ArkClashRawDefinition()`）时按需使用 `json.Decoder.UseNumber()` 反序列化。
   - `core/internal/platform/socket.go` 通过 `OH_NetConn_RegisterDefaultNetConnCallback` 监听默认网络变更，使用 64 位原子 `(gen32, netId32)` 缓存物理网络 ID（回调内无锁递增代次并清空缓存），缓存失效时单飞刷新；若使用缓存句柄调用 `OH_NetConn_BindSocket` 失败，强制刷新并仅重试一次，仍失败则继续严格 fail-closed 拒绝出站；同时在 Go 侧以 8 槽通道限制并发 Cgo 保护调用，避免测速突发拉起数十条常驻 Go OS 线程。
3. **离页销毁时释放 UI 侧诊断与头像缓存**：
   - `ConnectionRecordsStore` 与 `DnsRecordsStore` 新增 `releaseRecords()`，仅在页面 `aboutToDisappear()` 调用（保留 `setVisible(false)` 切后台不丢失状态的行为）；`LogsPage` 在 `aboutToDisappear()` 清空 `cachedLogsState` 与本地行缓冲；`ContributorAvatarStore` 新增 `releaseAll()` 并在 `ContributorsPage.aboutToDisappear()` 主动释放所有 `PixelMap`（保留磁盘文件，重进时快速本地解码）。
4. **内核与 UI 统一使用 HiDebug PSS + SwapPss 口径**：
   - 新增 `core/internal/platform/memory.go`（`//go:build ohos`，链接 `libohhidebug.so` 调用 `OH_HiDebug_GetAppNativeMemInfo`）和 `/arkclash/memory` WebSocket 推送接口（同时返回 `pssSwap` 与 `rss`）。
   - `MemoryStats` 改订阅 `/arkclash/memory`，`DashboardMemory` 主卡片优先以统一的 PSS + SwapPss 口径展示应用与内核占用，详情面板同时保留 PSS + SwapPss 合计与 RSS 合计。

## 后果

- **平板 / 2in1 设备**：源码编辑器的 ArkWeb 引擎完全隔离在 `SourceEditorExtensionAbility` 独立进程中，主 UI 进程不再加载 `libarkweb_engine.so`，关闭编辑器后子进程退出即可 100% 归还内存。
- **手机端平台约束（已在 Pura 70 Ultra API 26 真机实测确认）**：HarmonyOS 手机端对第三方应用关闭了多进程 UI 能力——`abilityManager.isEmbeddedUIExtensionSupported()` 返回 `false`，且为 `UIAbility` 配置 `isolationProcess: true` + `AbilityStage.onNewProcessRequest` 也会被系统忽略并合并运行在主 UI 同一 PID 中。因此手机端在打开基于 ArkWeb 的编辑器时仍需回退至同进程加载；不过不打开编辑器时 UI 常驻内存不再受影响，打开后离开编辑页也可立即释放约 20+ MB GPU/Graph 内存；若未来需要在手机端彻底消除编辑期的 ArkWeb 内存开销，可另行将手机端编辑体验迁移为原生编辑器。
- **内核与常驻指标**：Go 堆与峰值 `VmHWM` 明显收敛，VPN 进程常驻线程大幅减少（从 78 降至约 40），出站拨号省去每次 Binder IPC；首页内存卡不再因 RSS 共享页重复计数误导用户。
