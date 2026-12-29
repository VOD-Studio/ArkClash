---
id: developer-build-pitfalls-and-releases
title: 源码构建、HarmonyOS 平台陷阱、CI/CD 与版本演进
category: development
audience: developer
tags: [构建, Makefile, Rust, Mahoro, 平台陷阱, musl, TLS, epoll, NetStack, CI, Release, 0.7.5, 0.7.4]
aliases: [怎么编译, 从源码构建, 平台坑, 版本更新记录, 怎么跑测试, fork指南]
updated: 2026-12-29
---

# 源码构建、HarmonyOS 平台陷阱、CI/CD 与版本演进

## 从源码构建（统一通过根目录 `Makefile`）

### 环境依赖
- **DevEco Studio** 或 **HarmonyOS Command Line Tools**（HarmonyOS SDK API 26；CLT 设置 `HARMONYOS_TOOLS_HOME`，独立 OpenHarmony SDK 可设 `OHOS_SDK`）
- **Rust 1.97+**（含 `rustfmt`、`clippy`）与 Cargo
- **`protoc`**（Mahoro 的 EasyTier 构建依赖）
- **Python 3**（及推荐安装 `shellcheck`、`gh`）

### 标准构建步骤

```sh
# 1. 初始化 Mahoro 子模块与 OHOS Rust 目标（按 gitlink 锁定，不要用 --remote）
git submodule update --init third_party/mahoro
rustup target add aarch64-unknown-linux-ohos
# 如需在 x86_64 模拟器构建：
rustup target add x86_64-unknown-linux-ohos

# 2. 下载 Geo 数据、编译内核、打包 HAP、安装运行
make geodata   # 按 geodata.lock 下载并校验内置 Geo 到 rawfile/geo/
make core      # 交叉编译 Mahoro (libclash.so) 与 arkstore，校验 TLS/SONAME/16个C入口
make hap       # 打包 HAP 到 dist/
make run       # 安装并启动到已连接设备
```

### 常用 `Makefile` 目标与参数

| 命令 | 用途 |
|---|---|
| `make hap VARIANT=tablet-pc` | 构建不含 `phone` 声明与受限 ACL 的平板/2in1 专用包 |
| `make core hap run ABI=x86_64` | 面向 x86_64 模拟器构建并运行 |
| `make lint` | 跑全套检查（`CHECKS=rust\|shell\|arch\|arkts\|actions\|commits\|vuln`） |
| `make test` | 宿主回归测试（`TESTS=contracts\|core\|rust\|local`，`RUST_PACKAGE=ark-engine` 可单测） |
| `make mahoro-check` / `make mahoro-smoke ABI=x86_64` | 交叉编译或在设备运行 Mahoro 嵌入测试（不改写 `entry/libs/`） |
| `make core-smoke` | 在设备上验证 `libclash.so` 动态加载与多线程调用 |
| `make log` / `make vpn-exits` | 跟踪内核与 VPN 日志 / 查看设备留存的 VPN 退出记录（多设备传 `HDC_TARGET`） |
| `make site-dev` / `make site-check` / `make site-build` | 官网与文档站预览、校验和构建 |

### Fork 开发者关键规则
- 修改包名时只改 `AppScope/app.json5` 的 `bundleName`。
- DevEco 自动签名会把证书路径和加密密码写入 `build-profile.json5` 的 `signingConfigs`，**这部分改动永远不要暂存或提交**。
- 涉及内核、NAPI 或 VPN 的改动，**以真机跑通为完成标准**：`make hap && make run`，连接后用浏览器打开被墙站点，并在 `make log` 中确认连接命中代理节点。
- 崩溃地址符号化：保留未剥离的 Rust 构建产物，使用 `llvm-symbolizer --obj` 解析；拉取设备崩溃日志只精确拉取 `cppcrash-com.vodstudio.arkclash-*`。
- 在 Apple Silicon Mac 上复建 API 26 ARM64 VPN 模拟器用于受限实验的步骤见 `docs/agents/vpn-emulator.md`（正式验收仍须在真机完成）。

## HarmonyOS 五大平台陷阱（改内核/VPN/UI 必读）

1. **musl 禁止 initial-exec TLS 与 `auxv` 沙箱拦截**
   - 鸿蒙 musl 拒绝 `dlopen` 依赖 initial-exec TLS 的共享库，`make core` 会静态检查零静态 TLS 重定位。
   - HiDebug（`libohhidebug.so`）必须运行期 `dlopen(..., RTLD_LAZY)` 懒加载，避免裸 `hdc shell` 因缺 `libark_jsruntime.so` 加载失败。
   - `vpn_isolate_hap` 沙箱禁止读 `/proc/self/auxv` 且内核无 `PR_GET_AUXV`，必须在 `target_env = "ohos"` 启用 `rustix/use-libc-auxv` 改走 `sysconf`，否则 `rustix` 直接 `SIGABRT`。
2. **防止内核流量绕回 VPN**
   - 仅靠 `protectProcessNet()` 和应用排除名单不够；`ark-platform` 在首次拨号前挂接出站与系统 DNS 钩子，通过 Network Kit 回调缓存默认物理网络句柄并逐 socket 调用 `OH_NetConn_BindSocket`，故障时 **fail-closed 拒绝出站**；不能依赖受限的 netlink 枚举接口。
3. **TUN fd 所有权与禁止二次挂入 Tokio epoll**
   - 系统 VPN 销毁时关闭原始 fd；内核只持有 `F_DUPFD_CLOEXEC` 副本，不做 `fstat` 或探测 `io_uring`，关闭失败不盲目重试。
   - **关键陷阱**：TUN 读队列停滞监测（`ark-engine/src/tun/health.rs`）必须使用独立 `libc::poll` + 取消管道，**严禁把 TUN 副本二次挂进 Tokio 全局 `epoll`（`AsyncFd`）**，否则同文件描述的 `EPOLL_CTL_ADD/DEL` 会破坏 Mahoro 侧 `EPOLLET` 读唤醒，导致 TUN 队列溢出断流。
4. **手机端三方应用禁止独立 UI 子进程**
   - API 26 手机真机 `isEmbeddedUIExtensionSupported()` 为 `false`（即使设 `isolationProcess: true` 系统也放回主进程）。源码编辑器按能力动态分流：平板/2in1 走独立子进程，手机端回退同进程 WebView 并用 `FAST_MODE` + `terminateRenderProcess()` + `CRITICAL` 内存裁剪回收。
5. **Network Kit `HttpRequestOptions` 可选数值禁止显式赋 `undefined`**
   - OpenHarmony `communication_netstack` 仅检查属性键是否存在而不检查值类型，若对象字面量写成 `{ maxLimit: undefined }` 会把 `maxLimit` 设成 `0`，直接触发 `BusinessError 2300023`（`CURLcode 23`）。可选数值字段只能按条件动态赋值。

## CI/CD 与发版要点

- 仓库精简为 **4 条顶层 Workflow**：`ci.yml`（汇总为单一必过检查「CI 通过」）、`release.yml`（`prepare` 正式发版 PR / `prerelease` 预发布草稿，公开后可选发 Telegram 通知）、`pages.yml`（官网部署）、`maintenance.yml`（每周一自动镜像 Geo 数据、CodeQL、漏洞审计与无缓存全量构建）。
- `scripts/` 顶层仅允许固定 6 个跨领域脚本（`env.sh`、`check-arch.py`、`build-hap.sh`、`device.sh`、`lint.sh`、`test.sh`），其余按领域放入子目录；`make lint CHECKS=arch` 强制校验。
- `scripts/ci/check-hap.py` 对 HAP、`libclash.so` 与 `libarkstore.so` 设有体积预算上限；Geo 数据通过 `geodata.lock` 固定内容哈希镜像到本仓库预发布。

## 版本演进速查（v0.7.x 里程碑）

- **v0.7.0**：全新「面罩仪表盘」、桌面代理服务卡片、四种后台保活（通知/音频/定位/画中画）与信任 Wi-Fi 断开、规则测试与 31 天流量统计、华为云空间同步、6 套应用图标、离线代码高亮编辑器。
- **v0.7.2**：未连接出口探测、Geo 并行更新与 ETag 304/Range 断点续传、配置详情外部资源一键刷新、修复 `system`/`mixed` 协议栈挂起与 UDP `PacketConn` 问题。
- **v0.7.3**：节点异常提醒（默认关闭）、手机通用包默认「计算任务」保活、域名归属与企业权限应用归因、代理集合订阅用量、外部控制器从配置读取、隧道丢失与本地转发停滞自动恢复、混合端口占用不阻塞 VPN。
- **v0.7.4**：手机/宽折/双折/三折/平板/`2in1` 全形态自适应布局、统一扁平浣熊加载/空状态、应用内图标切换与 24 色底板、通知栏实时网速、华为云重装自动恢复引导与防误覆盖确认、修复 TUN 停滞监测干扰 epoll 唤醒问题（当时使用 Go mihomo v1.19.35）。
- **v0.7.5-beta（`release/0.7.5-beta` 持续演进中）**：**正式切换纯 Rust Mahoro 内核**、新增「MITM」抓包/重放/HAR/模块策略映射/独立解密域名编辑器与首次抓包引导、首页内存趋势图与空闲释放、自定义 VPN 网段（CIDR）与 TCP 拥塞控制（`cubic`/`reno`/`bbr`/`bbr3`）、流量统计在线开关、多选节点批量测速、出口节点 IPv6 连通性状态与断流原因检测（ADR-0067）、冷启动规则匹配缓存与提前受理连接（ADR-0066）、计算任务拒绝后手动重试（ADR-0059）、修复划掉多任务界面导致 VPN 断连（ADR-0062）及直连导入订阅 `2300023` 失败。
