---
id: mitm-scripts-and-capture
title: MITM 抓包、重写、映射与模块脚本工作台指南
category: advanced
audience: power-user
tags: [MITM, 抓包, CA证书, HAR, 重放, Rewrite, Map Local, sgmodule, plugin, Stash, 脚本]
aliases: [怎么抓包, MITM怎么用, 安装根证书, 导出HAR, Surge模块, Loon插件]
updated: 2026-12-29
---

# MITM 抓包、重写、映射与模块脚本工作台指南

> 版本提示：嵌入内核 MITM 运行时与前端「MITM」工作台自 **v0.7.5-beta.1** 起提供（ADR-0063、ADR-0064），基于 Mahoro 的 `mahoro-mitm` 与 `mahoro-script` 能力。

## 核心能力与零开销设计

- **入口**：「工具 → 网络与内核 → MITM」；开启抓包后，「工具 → 记录」组也会条件露出「抓包」快捷入口。
- **零开销原则**：托管开关默认关闭（`mitm-settings.json` 中 `enabled: false`）。未启用 MITM、HTTP Engine、Rewrite、Map Local、Capture、Script 或 Module 时，走 `PreparedMitm::Disabled` 零开销路径，**不增加冷启动文件 I/O、不生成 CA、不启动后台任务或文件监听线程**。
- **两种配置方式**：
  1. **UI 托管工作台（推荐）**：开启托管开关后，在界面管理主机名列表、TLS 参数、抓包、重写规则、Map Local、脚本与第三方模块；保存在 `mitm-settings.json`（上限 128 KiB），较大本地模块/脚本/映射文件通过导入存放在沙箱隔离目录 `mitm/{modules,scripts,map-local}/`。
  2. **配置 YAML 原生声明**：托管开关关闭时，配置 YAML 中直接写的 `mitm:`、`http-engine:`、`rewrite:`、`map-local:`、`capture:`、`scripts:`、`modules:` 也会按沙箱路径校验规则直接生效。

## Root CA 证书管理与安全边界

- **自动生成**：启用 MITM 且未指定自定义证书时，内核自动在应用沙箱生成 `filesDir/mitm-ca.crt` 与私钥 `filesDir/mitm-ca.key`（权限 `0600`）。
- **安装引导**：在 MITM 总览页展开 Root CA 卡片，可导出证书并按页内「鸿蒙安装三步抽屉」完成系统用户凭据安装。
- **原地重置**：支持一键重新生成默认沙箱 CA（内部路由 `POST /arkclash/mitm/ca/regenerate`），原地热替换 `RootCaStore`，**无需重建 VPN 隧道**。
- **备份与隐私红线**：
  - `mitm-settings.json` 托管配置会纳入普通备份范围；
  - **Root CA 私钥 `mitm-ca.key` 严格排除在所有备份之外**，绝不会随本地 ZIP、WebDAV 或华为云空间同步外泄。

## 实时抓包、详情、重放与 HAR 导出

- **实时抓包引导与范围摘要**：工作台内置首次 HTTPS 抓包引导、独立解密域名编辑器与实际生效的抓包范围摘要；抓包列表为空时会按具体原因（未开启、未配域名、未装 CA 等）提示下一步操作；也可在「工具 → 连接」点开单条连接详情后直接将该域名加入解密列表。
- **按需流式采集**：抓包工作台通过有界 WebSocket 订阅实时流量，**仅在抓包页前台可见时订阅，离开页面立即断流**，避免后台持续占用内存与电量。
- **检视与重放**：点开单条记录可查看请求/响应头与正文（复用语法高亮查看器），支持编辑后原地重放请求。
- **脱敏 HAR 导出**：导出 HAR 时经由诊断导出抽屉处理，支持脱敏保护，分享前请确认已移除 Cookie、Authorization Token 等敏感凭据。
- **Pinning 绕过提示**：总览页提供证书固定（Certificate Pinning）说明与配置抽屉，需注意部分应用自带证书锁定，解密可能被客户端主动拒绝。

## 模块、重写、Map Local 与脚本

- **第三方模块编译器与策略映射**：支持导入与托管管理 Surge（`.sgmodule`）、Loon（`.plugin`）和 Stash Override 模块，支持热更新单个模块状态；支持**按配置为模块指定规则策略映射**，模块卡片会提示缺失的规则策略，并自动推荐仅大小写不同的已有代理组。
- **Rewrite 与 Map Local**：可视化管理 URL 重写、Header/Body 修改以及本地响应映射。
- **HTTP / 定时 / 事件 JS 脚本**：与配置覆写脚本共享同一份静态链接的 QuickJS-NG 引擎，内置脚本键值存储管理页。
- **事务热切换**：热切换时先用旧隧道抓取远端模块/脚本并准备新 `PreparedMitm`，只有全部校验与端口提交成功后才原子切换并停掉旧 `ScriptManager`；失败则完整保留旧状态。

## 沙箱路径隔离与控制面权限边界

为防止恶意配置或第三方模块越界读取应用沙箱里的 `runtime.json`、订阅配置或 CA 私钥，`ark-config::mitm::confine` 强制执行以下隔离规则：
- 严禁路径中包含 `..`、反斜杠、空字节或任何符号链接组件；
- `mitm.ca-cert` / `ca-key` 仅允许内联 PEM、默认 `mitm-ca.{crt,key}` 或 `mitm/` 下文件；`mitm.ca-p12` 仅允许内联 base64 或 `mitm/` 下文件；
- `map-local[].path` 仅允许 `mitm/map-local/` 及其子目录；
- `scripts[].script-path`（含模块展开出的脚本路径）仅允许 HTTP(S) 或 `mitm/scripts/`、`scripts/`；
- `modules[].path` 仅允许 `mitm/modules/`、`modules/`；
- **控制器隔离**：全部 `/mitm/*` 接口与 `/arkclash/mitm/*` 接口**仅对带内部 Bearer secret 的 `127.0.0.1:19090` 开放**，外置面板（如 `127.0.0.1:9090`）一律返回 `404`。
