---
id: troubleshooting-and-errors
title: 故障排查决策树、高频报错码索引与竞品迁移问答
category: troubleshooting
audience: all
tags: [排错, 报错码, 9568289, 2300023, 1017600002, 201, EADDRINUSE, mixed_port_skipped, 断流, 闪退, 迁移, FlClash]
aliases: [常见错误, 安装失败, 连不上网, 订阅下载失败, 端口冲突, 划掉后台掉线, 报错怎么修]
updated: 2026-12-29
---

# 故障排查决策树、高频报错码索引与竞品迁移问答

## 高频错误码速查表

| 错误码 / 标识 | 触发场景 | 真正原因 | 解决办法 |
|---|---|---|---|
| **`9568289`**（`grant request permissions failed`） | 安装通用包 HAP 时 `hdc install` 报错 | 调试 Profile（`.p7b`）缺少 `ohos.permission.USE_FRAUD_APP_PICKER` 或 `ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM` 任一项受限 ACL，或 `~/.ohos/config` 复用了未含新 ACL 的旧 `.p7b` | 1. 手机通用包：在 AGC 调试 Profile 同时勾选上述两项受限权限后重新签名；若用 DevEco 自动签名，**先移走 `~/.ohos/config` 下旧 `.p7b`** 再重新签。<br>2. 平板/`2in1` 设备：改下载无需受限 ACL 的 `*-tablet-2in1-arm64-unsigned.hap`。 |
| **`2300023`**（`CURLcode result 23` / `response data exceeds the maximum limit`） | 未连接时直连下载订阅报错 | 1. 旧版（0.7.4 及以前）调用 NetStack `http.request` 对 `maxLimit` 传入了显式 `undefined`，导致 OpenHarmony C++ 侧把响应上限设为 `0`；<br>2. 或订阅正文确实超过 64 MiB 上限 | 升级到 **0.7.5-beta.1** 或更高版本（已修复可选数值字段显式 `undefined` 陷阱并统一 64 MiB 上限）；若机场订阅文件本身超过 64 MiB，请精简订阅或分拆规则集。 |
| **`1017600002`** | 在「访问控制」使用系统已安装应用选择器 | 当前设备不具备 `SystemCapability.Security.Antifraud` 能力或系统拒绝调用 | 改用访问控制内置应用目录勾选、手动输入包名或剪贴板批量导入包名。 |
| **`201`**（流量统计「系统未授权识别访问应用」） | 打开流量统计域名详情查看访问应用 | 通过 UID 反查应用包名需要鸿蒙企业特权 `GET_BUNDLE_INFO_PRIVILEGED`，普通调试签名包无此权限 | 属于系统权限边界而非软件 Bug；域名总量、趋势与业务/CDN 归属统计仍正常可用。仅具备企业签名与对应 ACL 的特殊构建（`ARKCLASH_APP_ATTRIBUTION_ACL=1`）支持应用归因。 |
| **`EADDRINUSE` / `mixed_port_skipped`** | 启动连接或热切换后，局域网共享提示端口占用 | 本机已有其他程序占用了混合代理端口（默认 `7890` TCP 或 UDP） | **不影响本机 VPN 转发**（ADR-0058 会跳过被占用的混合端口并保持 TUN 正常转发）。若需使用局域网共享或本机 HTTP/SOCKS 端口，到「工具 → 局域网共享」更换一个空闲端口即可。 |
| **`140002`**（开发态 ArkUI 异常） | 开发修改 UI 代码时崩溃 | 在 `@Monitor` 回调内调用了 `flushUIUpdates` / `flushUpdates` | 遵循 `docs/agents/ui.md`，禁止在 `@Monitor` 中调用上述接口，改为用户异步保存完成后再开启动画事务。 |
| **`9568288` / `10106102` / `bootstrap_failed_16000002`** | 在 HarmonyOS 模拟器装包或启动 VPN | `9568288` 为模拟器数据分区过小（2 GB 不够，需 6 GB）；`10106102` 为模拟器处于锁屏；`bootstrap_failed_16000002` 为模拟器镜像缺 `com.huawei.hmos.vpndialog` | 见开发者文档 `docs/agents/vpn-emulator.md`：创建模拟器时设 `-storage 6`，安装前先解锁屏幕，模拟器仅能用于受限实验、正式验收须用真机。 |

## 按现象排查决策树

### 1. 安装失败 / 无法签名
1. 确认设备系统为 **HarmonyOS 7（API 26）及以上**、架构为 **ARM64**。
2. 核对安装包与设备是否匹配：手机/折叠屏用通用包；平板/`2in1` 推荐用 `tablet-2in1` 专用包（零受限 ACL）。
3. 校验 `SHA256SUMS` 确认下载文件未损坏。
4. 报 `9568289` → 检查 `.p7b` 是否同时包含 `USE_FRAUD_APP_PICKER` 与 `KEEP_BACKGROUND_RUNNING_SYSTEM`，或清理 `~/.ohos/config` 旧 `.p7b` 重签。
5. 华为账号无法给 `com.vodstudio.arkclash` 签 Profile → 从源码只改 `AppScope/app.json5` 的 `bundleName` 后自动签名构建。

### 2. 首次授权拒绝 / 无法启动内核
- 若首次弹窗点过「拒绝」VPN 授权：到「代理」页点「启动内核」重新触发授权。
- 若系统当前已有其他 VPN 正在运行：ArkClash 会明确提示 VPN 冲突，先断开其他 VPN 再连接。
- 查看「工具 → 内核与资源 → 运行事件」中的具体错误原因（如配置语法报错、残留宿主清理等）。

### 3. 导入或更新订阅失败
- **普通订阅**：未启动转发时走系统直连下载，已连接转发时按当前出站规则走代理下载。机场域名若被墙，可先导入可用临时节点并连接，或使用可直连订阅地址。
- **`age` 加密订阅**：解密依赖内核运行，先到「代理」页点「启动内核」确认内核就绪，并核对私钥格式是否正确。
- **0.7.4 直连报 `2300023`**：升级到 0.7.5-beta.1 及以上。
- **配置导入成功但热切换失败**：新配置有语法或字段错误时，ArkClash 会保留原运行配置并显示失败位置；按错误行列检查 YAML 或已绑定的 JS 覆写脚本。

### 4. 连上 VPN 后打不开网页 / 没流量 / 提示断流
1. **先看「代理」页与「出站模式」**：确认当前不是误切在「直连」模式；在代理页对选中节点执行延迟测试，排查节点本身是否不可用。
2. **查看「工具 → 请求」与「DNS 查询」**：检查目标域名命中了哪条规则、走哪个出站以及上游 DNS 是否解析超时；注意被 `REJECT` 规则拦截的请求不算拨号失败。
3. **检查「访问控制」**：确认是否误开「白名单」却没勾选浏览器/目标 App，或误将应用加入了「黑名单」（修改访问控制后需重连 VPN 生效）。
4. **确认是否触发 TUN 停滞或隧道丢失**：到「工具 → 内核与资源 → 运行事件」查看是否有「VPN 本地转发停滞」（连续 8 秒无读进展或写失败）或隧道丢失记录；状态栏暂时没显示 VPN 图标或 0 B/s 不一定代表断线，系统确认丢隧道后 1 分钟内会自动重连一次，未恢复可手动停止再重连。
5. **自定义网络参数**：若手动改过「工具 → 网络」里的 MTU 或自定义 CIDR，先恢复默认排查（MTU 必须在 576–1500，开启 IPv6 时为 1280–1500）。

### 5. 划掉多任务卡片或退后台一段时间后断连
- **划掉多任务界面即断连**：升级至 **v0.7.5-beta.1+**（ADR-0062 已改为由 VPN 进程发起系统启动，划掉 UI 卡片不断开原隧道）。
- **退后台久了被杀**：打开「工具 → 运行 → 后台保活」，手机通用包优先选 **「通知 → 计算任务」**（免低速/静音/静止暂停，且最省电）；避免在不适合场景使用易被系统挂起的下载/音频/定位/画中画模式。
- **检查「按需运行」**：确认是否配置了「连上信任 Wi-Fi 自动断开 VPN」。

### 6. MITM 抓不到包或部分 App 断网
- 确认已在「工具 → MITM」开启总开关、配置了目标主机名，并且已导出并在系统凭据中安装 Root CA 证书。
- 部分 App 启用了证书固定（Certificate Pinning），对这些域名做 MITM 解密会被 App 主动断开连接，应从 MITM 主机名中排除。
- 抓包记录仅在抓包页前台可见时流式采集，离开页面自动断流属节能设计。

## 从 FlClash / Clash Verge / Mihomo 迁移常见问答

- **问：为什么我在 YAML 里改了 `tun.stack: system` 或 `mixed` 没生效？**
  答：ArkClash 0.7.5-beta.1+ 使用 Mahoro 内置纯用户态 `tcpip` 协议栈（0.7.4 使用 gVisor）。HarmonyOS 上 `system` / `mixed` 协议栈在排除本应用后容易丢失外部 TCP 握手甚至挂起，因此旧值只作兼容保留，不会切换协议栈。
- **问：为什么 `profile.store-selected: true` 不起作用，切配置后节点不会串？**
  答：这是刻意设计。ArkClash 强制关闭内核全局 `store-selected`，改用按配置隔离的 `profiles/<id>.selected.json` 保存节点选择，防止不同机场配置间相互污染。
- **问：支持 `clash://` 一键导入链接吗？**
  答：支持 `clash://install-config?url=...`、`clashmeta://` 和 `flclash://`，会打开导入表单由用户确认后再下载。
- **问：为什么不能像 Android 一样下载 APK 直接装，而是要签名？**
  答：HarmonyOS NEXT 强制应用签名，ArkClash 属于社区开源项目，Release 只发布未签名 HAP 与 `SHA256SUMS`，用户需按自身设备 UDID 自签调试包或通过应用市场测试渠道安装。
- **问：旧版导出的备份恢复到新版会丢失数据吗？**
  答：支持兼容迁移；恢复采用先校验清单与 SHA-256、再原子切换的机制（ADR-0031）。注意导出 ZIP 未加密，请妥善保管；另外 `mitm-ca.key` 私钥与日志不会进入备份。
