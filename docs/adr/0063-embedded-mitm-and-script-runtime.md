# ADR-0063：在嵌入内核中启用 Mahoro MITM 与脚本/模块运行时

## 状态

已采纳（内核层已接入，客户端 UI 后续接入）。扩展 [ADR-0061](0061-mahoro-rust-core.md)。

## 背景

Mahoro 内核已在 `mahoro-mitm` 与 `mahoro-script` 中实现预拨号 TLS MITM、明文 HTTP Engine、Rewrite、Map Local、有界内存抓包/HAR/重放、HTTP/定时/事件 JS 脚本及第三方模块编译器（`.sgmodule`、`.plugin`、Stash Override），并在 `mahoro-api` 下提供对应的 `/mitm/*` 控制器接口。此前 ArkClash 的 `core/rust/Cargo.toml` 未启用 `mitm` / `mitm-script` 特性，导致配置里声明相关段时在校验阶段即被拒绝。

在把该能力嵌入鸿蒙 VPN 进程的 `libclash.so` 时，存在四类工程约束：

1. **QuickJS-NG 单一静态链接与 OHOS 交叉编译**：`ark-script`（配置覆写脚本沙箱）与 `mahoro-script`（`rquickjs 0.15`）均使用 QuickJS-NG；直接并存会产生 `JS_*` 重复符号冲突，且上游 `rquickjs-sys 0.15.0` 未随包提供 `aarch64-unknown-linux-ohos` / `x86_64-unknown-linux-ohos` 预生成绑定。
2. **沙箱文件隔离**：Mahoro 独立守护进程允许 `mitm.ca-*`、`map-local[].path`、`scripts[].script-path` 和 `modules[].path` 指向任意路径；但在移动应用沙箱中，`filesDir` 同时存放 `runtime.json`、`profiles/` 与默认 `mitm-ca.key`，必须防止配置或模块通过这些字段越界读取应用敏感文件。
3. **嵌入式事务与冷启动零开销**：`Tunnel::from_validated_config_at` 不自动装配 MITM 运行态；未启用 MITM 的配置不得因本次接入增加冷启动文件 I/O、CA 生成或后台任务；热切换失败必须完整保留旧隧道、旧监听器和旧脚本调度器。
4. **控制面权限边界**：`/mitm/*` 包含 CA 导出、抓包正文、重放与脚本持久化读写，只能开放给带内部 Bearer 密钥的 `127.0.0.1:19090` 控制器，不得通过外置面板（`127.0.0.1:9090`）暴露。

## 决定

1. **启用完整 `mitm-script`（含 `mitm`）并共享单一 QuickJS-NG 静态库**：
   - 在 `core/rust/Cargo.toml` 为 `mahoro-core` 与 `mahoro-api` 开启 `mitm-script`，并由 `ark-engine` 直接依赖 `mahoro-mitm`（不依赖 `mahoro-cli`）。
   - 将 `scripts/core/prepare-quickjs.sh` 对齐至 `rquickjs-sys 0.15.0` 归档，在 `core/rust/vendor/rquickjs-sys` 提供极简 `[patch.crates-io]` 补丁：以 `-fvisibility=hidden` 编译唯一一份 `libquickjs.a`，并将 OHOS 64 位目标映射至等价的 LP64 Linux musl 预生成绑定（零 `bindgen` / `libclang` 依赖）。
   - `ark-script` 改为依赖 `rquickjs-sys` 且仅编译自身 `bridge.c`，在保留 `SCRIPT_STEP_LIMIT`、内存上限与隔离错误位置提取的同时彻底消除重复 QuickJS 目标代码与符号冲突。
2. **先按配置 YAML 生效，并强制隔离所有本地文件路径**：
   - UI 托管配置层尚未落地前，允许配置 YAML 中的 `mitm:`、`http-engine:`、`rewrite:`、`map-local:`、`capture:`、`scripts:`、`modules:` 直接生效；开启 `mitm.enable` 且未指定自定义证书时，按 Mahoro 约定自动加载或生成 `filesDir/mitm-ca.crt` 与 `filesDir/mitm-ca.key`（私钥 `0600`，不在 `ark-backup-core` 的白名单内，不会随普通备份外泄）。
   - `ark-config::mitm::confine` 拒绝 `..`、反斜杠、空字节与任意符号链接组件，并把各文件字段限制在独立目录：`mitm.ca-cert`/`ca-key` 仅允许内联 PEM、默认 `mitm-ca.{crt,key}` 或 `mitm/` 下文件；`mitm.ca-p12` 仅允许内联 base64 或 `mitm/` 下文件；`map-local[].path` 仅允许 `mitm/map-local/` 及其子路径；`scripts[].script-path` 仅允许 HTTP(S) 或 `mitm/scripts/`、`scripts/`；`modules[].path` 仅允许 `mitm/modules/`、`modules/`。
   - 本地与远端模块编译展开出的 `script-path` 同样经二次路径检查，防止第三方模块引用沙箱敏感文件。
3. **在 `ark-engine` 中实现事务性 `MitmHost` 生命周期管理**：
   - 未启用任何 MITM / HTTP Engine / Rewrite / Map Local / Capture / Script / Module 时走 `PreparedMitm::Disabled` 零开销路径。
   - 热切换时借用旧 `Tunnel` 抓取远端模块/脚本、面向新 `Tunnel` 准备 `PreparedMitm`，且该阶段不修改旧 `MitmHost` 也不启动新定时任务；仅在端口与持久化提交成功后原子安装，切换并关停旧 `ScriptManager`。失败或关闭时干净释放所有后台任务。
   - 不在移动沙箱引入常驻 CA 文件监听线程，CA 变更随配置加载/热切换生效，保持待机零轮询与低耗电。
4. **控制面边界**：
   - `ark-api` 使用 `ark_engine::controller::engine_router`，保留内部控制器对 `/mitm/*` 的 Bearer 鉴权，并将 `PATCH`/`PUT /mitm/modules/{name}` 接入 `Engine::update_mitm_module` 事务。
   - 外置面板 `Panel` 继续采用严格路由白名单，所有 `/mitm/*` 请求均返回 404。

## 后果

- **正面**：内核完整具备 TLS MITM、明文 HTTP 引擎、重写、Map Local、抓包/HAR/重放以及 Surge/Loon/Stash 模块与 JS 脚本能力；QuickJS-NG 仅编入一份且动态符号表保持洁净；为后续 UI 层（CA 证书安装引导、抓包列表、重写与模块开关、托管覆写配置）打通底层闭环。
- **代价与后续**：`libclash.so` 引入 `mahoro-mitm` 与 `mahoro-script` 后体积与依赖略有增加；当前仅通过配置 YAML 与内部 `/mitm/*` 接口驱动，UI 与独立的宿主 MITM 托管覆写设置将在后续单独设计与交付。
