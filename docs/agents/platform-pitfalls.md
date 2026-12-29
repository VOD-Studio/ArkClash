# 平台陷阱

内核由 `core/rust/arkclash-core` 嵌入 Mahoro。升级子模块或工具链时，先按[构建与验证](../ci.md#mahoro-嵌入验证)检查两个 ABI，再按 [ADR-0061](../adr/0061-mahoro-rust-core.md) 在 ARM64 真机验收。旧 Go 版本的真机结果不能代替 Mahoro 验收。

## 1. 动态加载

鸿蒙 musl 不允许 `dlopen` 的共享库依赖 initial-exec TLS。`make core` 检查 TLS 重定位、SONAME、架构、Mahoro 标记和 16 个 C 入口。HiDebug 必须按需加载，否则裸 `hdc shell` 会因缺少传递依赖 `libark_jsruntime.so` 加载失败。`make core-smoke` 检查多线程调用，不覆盖应用权限。

鸿蒙 `vpn_isolate_hap` 沙箱禁止读取 `/proc/self/auxv` 且内核不支持 `PR_GET_AUXV`，`rustix` 默认 `linux_raw` 后端初始化 `auxv` 会直接 `panic`（`SIGABRT`）。在 `target_env = "ohos"` 依赖上启用 `rustix/use-libc-auxv`，改走 OHOS musl 的 `sysconf(_SC_PAGESIZE)` / `sysconf(_SC_CLK_TCK)`。

## 2. 防止内核流量绕回 VPN

`protectProcessNet()` 和应用排除名单不能替代逐 socket 保护。`ark-platform` 在首次拨号前安装出站和系统 DNS 钩子，通过 Network Kit 获取默认物理网络并绑定 socket，失败时拒绝出站。不能依赖受限的 netlink 枚举接口。切网后检查 DNS 刷新、Tailscale 链路快照、外部应用的 TCP/UDP 连接，确认没有递归拨号、连接数或内存持续增长。模拟器 shell 的权限拒绝不是绑定成功的证据。

## 3. TUN 所有权与协议栈

系统 VPN 服务销毁时关闭原始 fd。内核只接收并关闭副本，不依赖对设备做 `fstat` 或探测 `io_uring`。关闭失败不能盲目重试，fd 可能已复用。`make mahoro-smoke` 的本地队列可验证副本释放，但系统 VPN 需要另测。

- 使用纯用户态 `tcpip`，保留旧配置的 `gvisor`、`mips` 存储值。依赖系统回环转发的协议栈在应用排除后可能丢失外部 TCP 握手。
- 读队列停滞监测（`ark-engine/src/tun/health.rs`）必须使用独立 `libc::poll` 与取消管道在副本上等待可读，禁止把 TUN 副本二次挂进 Tokio 全局 `epoll`（`AsyncFd`），否则鸿蒙内核的同文件描述 `EPOLL_CTL_ADD/DEL` 会破坏 Mahoro 侧 `AsyncFd` 的 `EPOLLET` 读唤醒，导致 TUN 队列溢出断流。
- `shared/VpnNetwork.ets` 和 `ark-engine` 的地址、路由和 DNS 参数必须一致。MTU 范围 576–1500，启用 IPv6 时为 1280–1500。
- 连续 20 轮连接、断开和热切换，核对 fd、线程和 PSS+SwapPss；必须从外部应用实际访问站点并确认代理命中。

API 26 Phone 模拟器可能缺少 VPN 授权弹窗。即使创建了 `vpn-tun`，浏览器到 FakeIP 的 TCP 也可能仍走 `eth0`。见 [Mac 模拟器的授权、路由与验收](vpn-emulator.md)。

## 4. 手机端第三方应用禁止独立 UI 子进程

- **现象**：在 API 26 真机（Pura 70 Ultra，`bm dump` 显示 `allowMultiProcess: false`）上，`abilityManager.isEmbeddedUIExtensionSupported()` 返回 `false`；即使为 `UIAbility` 配置 `isolationProcess: true` 与 `AbilityStage.onNewProcessRequest`，系统也不会回调 `onNewProcessRequest`，而是直接将目标 `UIAbility` 运行在与 `EntryAbility` 相同的 PID 中。
- **原因**：HarmonyOS 手机形态不对第三方应用开放多进程 UI（`EmbeddedUIExtensionAbility` 与 `UIAbility` 多进程隔离主要面向平板与 2in1 设备）。
- **做法**：`SourceCodeEditor` 通过 `abilityManager.isEmbeddedUIExtensionSupported()` 动态分流：支持设备上走 `EmbeddedComponent` + `SourceEditorExtensionAbility` 独立进程，关闭即退出进程回收 ArkWeb；手机端自动回退至同进程 `SourceCodeWebView` 并启用 `WebDestroyMode.FAST_MODE`、`deleteJavaScriptRegister`、`removeCache(true)`、`terminateRenderProcess()` 与 `trimMemoryByPressureLevel(CRITICAL)`（[ADR-0053](../adr/0053-memory-footprint-and-isolated-source-editor.md)）。
- **复查**：升级系统或新增多进程 UI 能力时，先在手机真机核对 `isEmbeddedUIExtensionSupported()` 与实际 PID，再确认 `Runtime.ets` 的非核心进程取证逻辑覆盖新增扩展进程。

## 5. Network Kit `HttpRequestOptions` 可选数值字段禁止显式赋 `undefined`

- **现象**：调用 `http.createHttp().request(url, { ..., maxLimit: maybeUndefined })` 时，即使响应体远小于默认上限（如 350 KB），也会在收到首个响应体块时立即失败，hilog 报 `NETSTACK: [http_exec.cpp] response data exceeds the maximum limit` / `CURLcode result 23`，ArkTS 收到 `BusinessError 2300023`。
- **原因**：OpenHarmony `communication_netstack` 的 `RequestContext::ParseNumberOptions` 对 `maxLimit`、`readTimeout`、`connectTimeout` 仅用 `NapiUtils::HasNamedProperty` 判键是否存在，未检查值类型是否为 `napi_number`；当自有属性值为 `undefined` 时 `GetUint32Property` 返回 `0`，`SetMaxLimit(0)` 直接把上限置为 `0`。
- **做法**：构造 `http.HttpRequestOptions` 时，仅在值有效且已定义时按条件赋值 `options.maxLimit`、`options.usingProxy` 等可选字段，不得在对象字面量里写成 `maxLimit: optionalVar`。
