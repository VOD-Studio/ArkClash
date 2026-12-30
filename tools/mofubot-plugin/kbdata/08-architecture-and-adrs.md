---
id: architecture-and-adrs
title: 系统架构、双进程边界、Mahoro 内核与 67 份 ADR 精要
category: architecture
audience: developer
tags: [架构, 双进程, EntryAbility, ClashVpnAbility, external-controller, Mahoro, Rust, NAPI, ADR, 沙箱文件]
aliases: [双进程架构, 进程通信, 沙箱目录, ADR清单, 内核架构, 状态归属]
updated: 2026-12-29
---

# 系统架构、双进程边界、Mahoro 内核与 67 份 ADR 精要

## 双进程隔离与通信模型

ArkClash 严格区分 **UI 进程** 与 **VPN 进程**，核心原则是 **UI 进程永不加载 `libclash.so`**（ADR-0001、ADR-0003）：

```text
[UI 进程 EntryAbility]
  pages/ -> features/* -> client/CoreClient
      ├── HTTP / WebSocket (127.0.0.1:19090 + Bearer secret, Mahoro API & /arkclash/*)
      ├── 应用沙箱 filesDir 文件 (runtime.json, profiles/, .profile-storage.lock 等)
      └── 临时启动绑定 / 运行期绑定 (ADR-0062 / ADR-0038)
                        │
                        ▼
[VPN 进程 ClashVpnAbility]
  vpn/ClashVpnAbility -> libarkclash.so (C++ NAPI) -> libclash.so (Mahoro Rust 内核)
      └── 系统 VPN 服务 (startVpnExtensionAbility -> create(VpnConfig) -> TUN fd 副本)
```

### 关键架构不变量

1. **进程通信仅走两条通道**：
   - **内核控制面**：`127.0.0.1:19090` + 随机内部 Bearer secret，承载运行快照、节点选择事务、延迟测试、规则/服务探测（`POST /arkclash/probe`）、流量/连接/日志 WebSocket 与 `/arkclash/*` 控制命令（ADR-0009）。独立进程专用的 `PUT/PATCH /configs`、`/restart`、`/upgrade` 保持关闭；外置面板 `127.0.0.1:9090` 使用严格白名单，绝不暴露 `/mitm/*`。
   - **文件通道**：通过 `filesDir` 下的原子文件与跨进程存储锁（`.profile-storage.lock`，ArkTS 文件锁与 Rust `flock` 共用）协调持久化状态；下载任务用独立资源任务锁，不在持提交锁时等待网络。
2. **核心预热与 VPN 转发解耦（ADR-0017）**：
   - 可先启动无 TUN 的空/就绪内核，允许连接前选节点和延迟测试；连接时才创建系统 VPN 并 `attachTun`；普通断开只关闭 TUN 与业务入口，保留内核、resolver、选择与测速缓存。
3. **启动归属与防划掉断连（ADR-0062）**：
   - UI 先写 `runtime.json`，再经 `connectServiceExtensionAbility` 携带启动关联号临时绑定 `ClashVpnAbility`，由 VPN 进程自己调用 `startVpnExtensionAbility`，使系统登记的 VPN PID 归属 VPN 进程；划掉 UI 卡片不会触发系统立即销毁隧道。
4. **独立备份库（ADR-0031）**：
   - 备份/恢复与离线 WebDAV 由独立异步 NAPI 库 `libarkstore.so`（`core/rust/arkstore`）承载，首次备份操作才按需加载，保持 UI 进程不加载 `libclash.so`。
5. **ArkTS 七层单向依赖（`scripts/check-arch.py` 强制门禁）**：
   - `shared`（零依赖）← `components` / `client` / `vpn`（仅 `vpn/` 允许加载 `libarkclash.so`）← `features`（feature 之间禁止互相 import）← `pages` ← `entryability`。

## 应用沙箱关键文件归属

| 文件 / 目录 | 归属与用途 | 写入方 | 是否入备份 |
|---|---|---|---|
| `profiles/list.json` | 订阅和配置列表、当前配置 | UI | 是 |
| `profiles/<id>.selected.json` | 每配置独立节点选择（关闭全局 `store-selected`） | 离线 UI / 在线 Mahoro 事务 | 是 |
| `profiles/scripts.json`、`local-proxies.json` | 覆写脚本绑定、自定义节点库 | UI / VPN（持存储锁） | 是 |
| `runtime.json` | secret、网络设置、应用排除名单、出站模式、LAN、VPN 意图与 operation token | UI 短锁提交（新扩展实例复位 stopped） | 否 |
| `runtime-instance.json` / `runtime-stopped.json` | VPN 扩展实例标识与完整清理回执（用于崩溃进程取证 ADR-0013） | VPN 进程 | 否 |
| `core_error.txt` | VPN 进程写入的启动/运行错误（UI 读后删） | VPN 进程 | 否 |
| `logs/ui\|vpn\|core.jsonl` | 落盘运行事件（各 64 KiB × 2 滚动） | 各进程只写自己的文件 | 否 |
| `logs/core-crash.txt`（及最近 3 份归档） | Rust panic 钩子记录的内核崩溃原文 | Mahoro 内核 | 否 |
| `mitm-settings.json` / `mitm/{modules,scripts,map-local}/` | UI 托管 MITM 配置（上限 128 KiB）与隔离资产 | 在线控制器 / 离线 UI | 是 |
| `mitm-ca.crt` / `mitm-ca.key` | 默认沙箱 Root CA（私钥 `0600`） | Mahoro 内核 | **私钥严禁入备份** |
| `dns-overrides.json`、`general-settings.json`、`added-rules.json`、`geo-settings.json` | 各类持久化覆写与常规设置 | 在线 Mahoro / 离线 UI | 是 |
| `traffic-usage.json` | 内核按小时落盘的 31 天流量用量与域名/应用明细 | Mahoro 内核 | 否 |
| `desktop-form-process.json`、`source-editor-process.json` | 已知非核心扩展进程 `{pid, name}`，用于进程取证排除 | 对应扩展进程 | 否 |

## Mahoro Rust 内核结构（ADR-0061）

自 0.7.5-beta.1 起，ArkClash 全面切换至纯 Rust 的 `libclash.so`（通过 Git Submodule `third_party/mahoro` 引入 `VOD-Studio/mahoro` 库 crate，**不依赖 `mahoro-cli`**），彻底移除私有 Go TLS 补丁工具链与 27 个下游补丁：

- **5 层单向无环 Rust 工作区（`core/rust/`）**：
  - L0 C ABI 入口（`arkclash-core`，保持 `core/arkclash.h` 的 16 个 C 符号，全入口 `catch_unwind` + 自定义 panic hook 写 `logs/core-crash.txt`）
  - L1 控制面路由（`ark-api`）
  - L2 核心状态机（`ark-engine`：`Engine`、`ReloadTx`、事务性 `MitmHost`、TUN 停滞监测）
  - L3 配置域（`ark-config`：覆写合成、平台强制项、`mitm::confine` 路径沙箱）
  - L4 独立业务子系统（`ark-script` 共享单份 QuickJS-NG、`ark-backup-core` 等）
  - L5 基础与 OHOS 平台层（`ark-platform`：`OH_NetConn_BindSocket` fail-closed 物理网络绑定、系统 DNS 读取、懒加载 `libohhidebug.so`）

## 67 份 ADR 分类速查

- **进程边界、冷启动与内核迁移**：
  - `0001` VPN 扩展承载内核 · `0003`/`0009` controller + `/arkclash/*` 命令 · `0010`/`0012`/`0017` 无 TUN 预热、热切换与运行态分离 · `0013` 进程取证恢复异常宿主 · `0041`/`0042` 深度模块与 `Engine`/`ReloadTx` 锁序 · `0053` 源码编辑器隔离与内存约束 · **`0061` 纯 Rust Mahoro 内核（取代 0002/0005/0014/0040/0044）** · `0062` VPN 进程发起系统启动防划掉断连 · `0066` 冷启动复用规则匹配结构编译缓存（上限 64 MiB / 单项 16 MiB / 最多 512 项）与首屏提前受理可取消连接请求
- **网络、DNS、探测、Tailscale 与端口**：
  - `0008` 逐 socket 绑定物理网络（取代 0004） · `0020` VPN 网络设置重连生效 · `0021` 全局 DNS 逐项覆写 · `0034` 读取鸿蒙系统 DNS · `0035` Tailscale 默认网络监听 · `0058` 混合端口冲突不阻塞 VPN · `0067` 只在同一出口复用检测连接（最多 12 条空闲 / 45 秒过期）、代理断流证据与节点 IPv6 连通性判定
- **配置、覆写、脚本与资源**：
  - `0015` Geo 进程所有权与原子热换 · `0022`/`0028`/`0030` 附加规则与覆写组合顺序 · `0023` VPN 进程 QuickJS 覆写脚本 · `0024` 本地节点库 · `0025` 规则集库 · `0026` 代理过滤器 · `0027` 图标库 · `0032` 结构化自定义配置 · `0033` `age` 加密订阅 · `0043` 热切换复用未变 rule-provider · `0050` 未转发时系统直连下载订阅 · `0057` 代理集合订阅用量
- **MITM 与脚本工作台**：
  - `0063` 嵌入 Mahoro MITM 与脚本/模块运行时、单一 QuickJS-NG 与沙箱隔离 · `0064` MITM 托管覆写设置与前端工作台
- **保活、系统集成、诊断、统计与备份**：
  - `0007` 最低 API 26 · `0018` 外观由 UI 管理 · `0019`/`0039`/`0047`/`0065` 应用级诊断采集、落盘运行事件、脱敏开关与采集中断保留当前配置代次历史 · `0029`/`0056` 常规设置与外置控制器从配置读取 · `0031` 原子备份与 WebDAV · `0036`/`0037`/`0038`/`0046`/`0051`/`0059` 内存压力、回收恢复、多模式保活与手机计算任务 ACL（含拒绝后回退下载并允许手动重试） · `0045` 系统应用选择器 ACL · `0048`/`0055` 小时流量统计与企业权限应用归因 · `0049` 桌面服务卡片 · `0060` 节点健康提醒 · `0061-speed-notification` 实时网速通知
- **工程与发版**：
  - `0006`/`0052` 分层 CI、移除 CI 调试签名与双层发版说明
