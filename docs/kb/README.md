---
id: kb-index
title: ArkClash 知识库总览与 MofuBot 接入指南
category: overview
audience: all
tags: [arkclash, mofubot, 知识库, 索引, 接入]
aliases: [知识库目录, 文档总览, mofubot接入]
updated: 2026-12-29
---

# ArkClash 知识库总览与 MofuBot 接入指南

本目录（`docs/kb/`）是面向 **MofuBot** 与社区/开发答疑场景整理的结构化知识库，内容均取材自仓库真实文档、67 份架构决策记录（ADR）、平台陷阱记录与近期发布说明，覆盖从普通用户安装排错到架构源码开发的完整知识体系。

## 知识库目录

| 文档 | 主题 | 主要面向 |
|---|---|---|
| [01-overview-and-glossary.md](01-overview-and-glossary.md) | 产品定位、四大性能底线、标准术语表、多设备形态与功能矩阵 | 所有用户与开发者 |
| [02-install-signing-and-quickstart.md](02-install-signing-and-quickstart.md) | 通用包与平板/2in1 专用包选择、签名、受限 ACL、升级与首次连接 | 普通用户、新装用户 |
| [03-profiles-proxies-and-tailscale.md](03-profiles-proxies-and-tailscale.md) | 配置与订阅导入、URL Scheme、age 加密订阅、热切换、节点测速与 Tailscale | 普通用户、进阶用户 |
| [04-advanced-overrides-rules-dns.md](04-advanced-overrides-rules-dns.md) | JS 覆写脚本、附加规则与命名出口、全局 DNS、访问控制、自定义资源与局域网共享 | 进阶用户 |
| [05-mitm-scripts-and-capture.md](05-mitm-scripts-and-capture.md) | MITM 托管工作台、Root CA 证书、流式抓包/重放/HAR、模块/重写/脚本与安全隔离 | 进阶用户、调试人员 |
| [06-keepalive-diagnostics-backup-theme.md](06-keepalive-diagnostics-backup-theme.md) | 后台保活策略、划掉界面与断流恢复、诊断观测、流量统计、Geo、云备份/WebDAV 与主题卡片 | 普通用户、进阶用户 |
| [07-troubleshooting-and-errors.md](07-troubleshooting-and-errors.md) | 高频报错码索引（9568289/2300023/1017600002/201 等）、故障排查决策树与竞品迁移对照 | 社区答疑、排错 |
| [08-architecture-and-adrs.md](08-architecture-and-adrs.md) | UI/VPN 双进程边界、控制面与沙箱状态归属、Mahoro Rust 内核与 64 份 ADR 分类速查 | 开发者、维护者 |
| [09-developer-build-pitfalls-and-releases.md](09-developer-build-pitfalls-and-releases.md) | 源码构建、Fork 首次准备、HarmonyOS 五大平台陷阱、CI/CD 与 v0.7.x 版本演进 | 开发者、贡献者 |
| [10-support-playbook-and-privacy.md](10-support-playbook-and-privacy.md) | 社区答疑口径、隐私脱敏红线、诊断导出指引与高质量 Issue 反馈清单 | MofuBot 角色与群管 |
| [mofubot-skill.md](mofubot-skill.md) | 可直接导入 MofuBot「能力 → 技能」的单文件 `SKILL.md` 行为规范 | MofuBot 管理员 |

## 四种接入 MofuBot 的方式

1. **私有全渠道插件（推荐，支持 Telegram / QQ / 微信 / 网站挂件）**
   - 配套 Go 插件位于 [tools/mofubot-plugin/](../../tools/mofubot-plugin/README.md)（ID：`arkclash-kb`）。
   - 编译时自动将 `docs/kb/*.md` 内嵌进二进制，开箱即用；同时支持在 MofuBot 后台配置本地目录或 GitHub 仓库进行热更新同步，并支持管理员在群里或后台补充自定义 FAQ。
2. **MofuBot 后台「内容检索 / 补充资料」直接导入**
   - 在 MofuBot 后台打开「渠道 → 对应网站 → 内容检索」，直接上传 `docs/kb/01-*.md` 至 `10-*.md`（均为标准 UTF-8 Markdown），即可让网站挂件与站内检索直接引用。
3. **配合对话技能（`SKILL.md`）约束答疑质量与隐私红线**
   - 在 MofuBot 后台「能力 → 技能 → 添加技能」导入 [mofubot-skill.md](mofubot-skill.md)，启用并按需授权给对应网站或聊天室，用于约束机器人的术语口径、版本区分与隐私保护原则。
4. **Telegram 官方 `github` 插件 `/docs`**
   - 若已在 Telegram 群启用官方 `github` 插件并绑定 `VOD-Studio/ArkClash`，本目录下的 Markdown 文件也会自动被 `/docs` 索引。

## 维护约定

- 本目录与仓库权威文档（`README.zh-CN.md`、`docs/usage.md`、`docs/architecture.md`、`docs/adr/`、`docs/agents/`、`docs/releases/`）保持事实一致；新增重要能力、报错码或架构决策后，同步更新对应主题文件。
- 知识库内禁止写入任何真实订阅链接、节点地址、证书私钥、控制器密钥或用户隐私信息。
- 更新 `docs/kb/` 后，若使用静态内嵌版插件，可在 `tools/mofubot-plugin/` 运行 `make sync-kb package` 重新打包；若已开启本地目录或 GitHub 同步，直接在插件后台点「立即同步」或等定时同步生效即可。
