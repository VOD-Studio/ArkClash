# ArkClash 知识库私有 MofuBot 插件（`arkclash-kb`）

面向 **MofuBot**（`v0.2.30+`）的私有全渠道插件，基于官方 Go SDK（`github.com/VOD-Studio/mofubot/sdk/plugin`）开发，支持 **Telegram、QQ、微信、网站挂件与 API** 全渠道。

## 核心能力

- **离线开箱 + 外部源热更新**：编译时自动内嵌仓库 [docs/kb/](../../docs/kb/README.md) 全部结构化知识文档；在 MofuBot 后台可按需切换为 `local_dir`（服务器挂载目录）或 `github`（支持私有仓库只读令牌 + 本地缓存兜底 + 可选定时自动同步）。
- **混合检索引擎**：融合中英词元与 CJK 二元组、BM25 打分、ArkClash 领域同义词（如 测速/延迟测试、分应用/访问控制、签包/p7b/ACL、杀后台/计算任务保活、抓包/MITM）以及高频错误码精确置顶（`9568289`、`2300023`、`1017600002`、`201`、`EADDRINUSE`、`mixed_port_skipped`）。
- **5 个模型工具（Function Calling）**：
  - `arkclash_search`：综合检索全套知识库（支持按分类筛选）
  - `arkclash_lookup_error`：报错码与故障症状定向诊断（自动附带隐私脱敏提醒）
  - `arkclash_get_doc`：按文档 ID 或标题阅读完整知识文档/指定章节
  - `arkclash_list_topics`：列出全部知识主题、自定义 FAQ 与同步状态
  - `arkclash_manage_faq`（管理员）：增删改查自定义 FAQ，持久化在 MofuBot `storage` 并立即可检
- **6 个斜杠命令**：
  - `/arkkb <问题>`（别名 `/akb`、`/arkfaq`、`/查文档`）：直查知识库（授予可选 `models` 权限时自动归纳回答，不授予时零模型开销返回精选摘录）
  - `/arkerr <错误码或症状>`（别名 `/aerr`、`/排错`）：快速排错
  - `/arktopics`（别名 `/atopics`、`/知识目录`）：查看文档目录与当前同步来源
  - `/arksync`（管理员）：立即从本地目录或 GitHub 同步最新知识库
  - `/arkfaq-add 标题 | 回答`（管理员）：按完整标题新增或更新问答。要改标题，在后台填写已有 ID。
  - `/arkfaq-del <ID>`（管理员）：可直接使用 `/arktopics` 中的 `faq:…` 或后台显示的 ID。同步时若读不到自定义问答，保留上次索引并提示告警。
- **智能 `context` 上下文钩子**：仅在用户消息包含 ArkClash 强相关信号（产品名、错误码、鸿蒙/Mahoro/MITM/保活/签包等）时自动注入最相关知识摘录，不污染日常闲聊。
- **原生后台管理界面（`ui.tree/1`）**：在 MofuBot 后台「插件应用 → ArkClash 知识库」查看文档/章节/自定义 FAQ 统计、点击「立即同步」、原地测试关键词检索命中、浏览文档全文以及可视化增删自定义问答。

## 本地测试与打包上传

```sh
cd tools/mofubot-plugin

# 1. 同步 docs/kb/ 知识库并运行完整单测（含 MofuBot plugintest 协议与 UI 校验）
make test

# 2. 编译 linux/amd64、linux/arm64、darwin/arm64 静态二进制并打包 ZIP
make package
```

打包产物位于 `tools/mofubot-plugin/dist/`：
- `arkclash-kb-1.0.0.zip`（可直接上传至 MofuBot 后台「能力 → 插件 → 上传 zip」）
- `arkclash-kb-1.0.0.zip.sha256`

> 注意：`dist/` 为构建产物目录，不建议提交到 Git。

## 在 MofuBot 后台配置

1. 打开 **能力 → 插件 → 上传 zip**，选择 `arkclash-kb-1.0.0.zip`。
2. 检查权限：
   - `storage`（必需）：保存管理员补充的自定义 FAQ；
   - `models`（可选）：启用后 `/arkkb`、`/arkerr` 会调用后台模型把命中的知识段落整理为更自然的回答，不启用则零成本直接返回摘录；
   - `schedule`（可选）：启用后按 `sync_interval_minutes` 自动定时刷新外部知识源。
3. 在插件「设置」中按需配置：
   - **纯离线模式（默认）**：`sync_mode = embedded`，无需额外配置，直接启用即可。
   - **本地目录热更新**：`sync_mode = local_dir`，填写 `local_kb_dir`（Docker 部署时把 `docs/kb` 挂载到容器内只读路径，例如 `/kb/arkclash`）。
   - **GitHub 自动同步**：`sync_mode = github`，填写 `github_repo`（默认 `VOD-Studio/ArkClash`）、`github_ref`（默认 `main`）、`github_path`（默认 `docs/kb`），私有仓库额外填只读 `github_token`。
4. 设置「谁可以用」（支持全渠道）并打开插件开关。
5. （推荐）同时在 **能力 → 技能** 中导入 [docs/kb/mofubot-skill.md](../../docs/kb/mofubot-skill.md)，进一步统一机器人的术语口径与隐私脱敏红线。
