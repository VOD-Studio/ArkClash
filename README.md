<p align="center">
  <img src="docs/assets/readme-hero.webp" alt="ArkClash：原生 HarmonyOS NEXT 代理客户端，左侧是图标和名称，右侧是仪表盘、贡献回顾和工具三张界面截图">
</p>

<p align="center">
  <a href="https://github.com/VOD-Studio/ArkClash/actions/workflows/ci.yml"><img src="https://github.com/VOD-Studio/ArkClash/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue.svg" alt="License: GPL-3.0"></a>
  <a href="https://github.com/VOD-Studio/ArkClash/releases/latest"><img src="https://img.shields.io/github/v/release/VOD-Studio/ArkClash?label=release" alt="最新版本"></a>
</p>

**ArkClash** 是为 HarmonyOS NEXT 原生写的代理客户端：界面用 ArkTS / ArkUI，内核是 [mihomo](https://github.com/MetaCubeX/mihomo)（Go，交叉编译成 `libclash.so`）。交互参考 [FlClash](https://github.com/chen08209/FlClash)，目标是在同一台真机上比同类客户端更快、更省电、更稳。

- **原生**：界面进程只管界面，内核和 TUN 在独立的 VPN 进程里，两边只通过 mihomo controller 和文件通信。
- **轻**：先用缓存状态渲染，内核状态异步获取；流量、连接和日志走推送，页面不可见就退订。
- **全**：订阅、节点链接、本地 YAML、Tailscale 出站、规则覆写、应用黑白名单、备份与恢复都在应用里完成。

## 看一眼

<p align="center">
  <img src="docs/assets/readme-gallery.webp" alt="ArkClash 的四个界面：仪表盘、工具、主题和贡献回顾">
</p>

仪表盘一屏看完速率、服务状态和出口；工具页把连接、请求、DNS 和规则收在一起；主题支持浅色、深色和自定义主题色。

「关于 → 贡献者」里还藏着一段用贡献者头像做的动画：头像依次登场，拆成方块，一道幕扫过去，拼成 ArkClash 的图标。拼好之后可以用手指划开方块，点一块看这位贡献者的详情。

<p align="center">
  <img src="docs/assets/readme-replay.webp" alt="贡献回顾的三个阶段：头像依次登场、拆成方块、拼成 ArkClash 图标">
</p>

## 安装

需要 **HarmonyOS 7（API 26）及以上的 ARM64 设备**。目前通过 GitHub 分发。有匹配原包名的调试 Profile 时，可以给发布包签名安装。也可以换成自己的包名，用 DevEco Studio 自动签名并从源码构建。[下载最新版本](https://github.com/VOD-Studio/ArkClash/releases/latest) · [从源码构建](#从源码构建)

| 文件 | 适用于 |
|---|---|
| `ArkClash-<版本>-unsigned.hap` | 手机 / 通用：用匹配包名、证书和设备的调试 Profile（含 `USE_FRAUD_APP_PICKER`）签名后安装 |
| `ArkClash-<版本>-tablet-pc-unsigned.hap` | 平板 / PC（`2in1`）：不含 `phone` 声明与受限 ACL，免受限权限即可自行签名安装 |

下载后可用同一版本的 `SHA256SUMS` 校验文件。[发布包签名与安装](docs/usage.md#安装发布包)

## 首次连接

1. 打开 ArkClash，在系统弹窗中允许 VPN 授权。如果之前拒绝过，可在「代理」点「启动内核」重试。
2. 在「配置」点右上角「＋」，导入订阅、节点分享链接或本地 Clash / mihomo YAML，再点配置卡片选中它。
3. 回到「仪表盘」，点状态卡片右侧的连接按钮。状态变为「运行中」后，VPN 按所选模式处理系统流量。

[查看进阶使用指南](docs/usage.md#配置与订阅)

长按桌面的 ArkClash 图标，在服务卡片中可选「VPN 控制」「局域网代理」或「网络流量」。首次使用请先在应用里授权并选好配置。局域网卡片显示其他设备可用的代理地址。流量卡显示内核累计上传、下载、合计用量及更新时间。点刷新可更新读数，点标题可打开应用查看实时网速。

## 功能

**连接与节点**
- 内核就绪后可在连接 VPN 前选择节点和执行延迟测试。每份配置单独保存节点选择。
- 支持 Tailscale 出站、MagicDNS 和出口节点。首次使用时可在「代理」长按 Tailscale 节点，通过浏览器登录。
- VPN 进程被系统回收后自动重连。在「工具 → 运行」可开启「打开应用时连接」与「后台保活」（手机与平板使用数据传输实况窗，PC/2in1 自动优先使用计算任务），退到后台也能立即重连。

**配置与订阅**
- 支持扫码、从相册导入二维码、更新 age 加密订阅，也可编辑 YAML 或组装自定义配置。
- 可用附加规则和 JavaScript 覆写配置，管理本地节点库、规则集、筛选预设及代理组图标。

**观测与排查**
- 仪表盘显示实时速率、连接统计和出口 IP，支持检查连通性与应用更新。
- 工具页提供实时连接、近期请求、DNS 查询和日志。

**系统与外观**
- 内置 MMDB 和 GEOSITE，支持自定义 Geo 下载源和自动更新。
- 可调整 VPN 网络设置、应用黑白名单（可从系统应用选择器直接选已安装应用）和主题，并通过本地 ZIP 或 WebDAV 备份与恢复。

## 真机验证

基础 VPN 连接和代理转发已在 Pura 70 Ultra（API 26）上验证。冷启动到可操作、开代理待机 8 小时的耗电、新连接延迟和 24 小时内核稳定性暂无公开的同机对照结果。[转发验证记录](docs/adr/0013-runtime-host-process-evidence.md#验证) · [性能测量方法](docs/adr/0017-core-ready-without-vpn.md)

## 从源码构建

需要 DevEco Studio 或 Command Line Tools（带 HarmonyOS SDK API 26）、Go（版本见 `.go-version`）和 Python 3。使用 Command Line Tools 时设置 `HARMONYOS_TOOLS_HOME`。单独指定内核编译使用的 OpenHarmony SDK 时，设置 `OHOS_SDK`。

要装到手机上，先在 DevEco Studio 打开项目，通过 File → Project Structure → Signing Configs 配置自动签名，再执行以下命令。首次搭建环境可参照[配置指南](docs/agents/fork-setup.md)。

```sh
make geodata   # 下载 Geo 数据，打包进 HAP
make core      # 交叉编译 mihomo 内核
make hap       # 打包 HAP 到 dist/
make run       # 安装到连着的手机并启动
```

默认构建 ARM64 通用包。需要不含 `phone` 声明与受限 ACL 的平板/PC 专用包时，为 `make hap` 与 `make run` 加上 `VARIANT=tablet-pc`。针对 x86_64 模拟器，给 `make core`、`make hap` 和 `make run` 加上 `ABI=x86_64`。不同架构需依次打包。`make help` 列出全部命令。[模拟器验证记录](docs/adr/0014-x86-emulator-toolchain.md#验证与边界)

## 文档

| 文档 | 内容 |
|---|---|
| [使用指南](docs/usage.md) | 安装发布包、配置与订阅、进阶设置 |
| [更新日志](CHANGELOG.md) | 各版本的功能与修复 |
| [架构](docs/architecture.md) | 进程划分、连接流程、目录分层 |
| [决策记录](docs/adr/) | 关键技术取舍和理由 |
| [CI/CD](docs/ci.md) | 流水线、密钥配置、发版流程 |
| [AGENTS.md](AGENTS.md) | 开发规范，人和 AI agent 共用 |

## 参与贡献

欢迎提 issue 和 PR，先读[贡献指南](CONTRIBUTING.md)。安全漏洞请按[安全策略](SECURITY.md)私密报告。

## 致谢

- [mihomo](https://github.com/MetaCubeX/mihomo)：代理内核
- [FlClash v0.9.3](https://github.com/chen08209/FlClash/tree/be84736605527034689c95bf27828ff27d912c5e)：交互设计参考
- [sing-tun](https://github.com/SagerNet/sing-tun) 和 [gVisor](https://github.com/google/gvisor)：TUN 协议栈
- [meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat)：内置的 Geo 数据

## 许可证

[GPL-3.0](LICENSE)

## 免责声明

本项目仅用于学习和研究网络技术。请遵守你所在地区的法律法规，使用本软件产生的后果由使用者自行承担。
