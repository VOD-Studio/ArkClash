---
id: install-signing-and-quickstart
title: ArkClash 安装、签名、升级与首次连接指南
category: getting-started
audience: user
tags: [安装, 签名, hap-sign-tool, hdc, ACL, 9568289, 首次连接, 升级, 桌面卡片, 预发布]
aliases: [怎么安装, 怎么签名, 签名报错, 9568289怎么解决, 新手入门, 怎么升级]
updated: 2026-12-29
---

# ArkClash 安装、签名、升级与首次连接指南

## 安装前提

- **设备要求**：HarmonyOS 7（API 26）及以上的 ARM64 设备。
- **电脑工具**：安装带 HarmonyOS SDK API 26 的 **DevEco Studio** 或 **Command Line Tools**。
- **`hdc` 位置**：位于安装目录的 `sdk/default/openharmony/toolchains/` 下（macOS 的 DevEco Studio 从 `/Applications/DevEco-Studio.app/Contents/` 开始找）。建议将该目录加入系统 `PATH`。
- **包获取与校验**：从 [GitHub Releases](https://github.com/VOD-Studio/ArkClash/releases) 下载对应变体的未签名 HAP 与同版本 `SHA256SUMS`，保留原始文件名并核对 SHA-256（Linux 可执行 `sha256sum -c SHA256SUMS --ignore-missing`）。

> 注意：CI 与 GitHub Releases **只分发未签名 HAP**（`*-unsigned.hap`），不提供官方已签名调试包，用户需要自行签名后安装，或通过维护者发布的华为应用市场邀请测试/公开测试获取。

## 选择正确的安装包

1. **手机 / 折叠屏（宽折、双折、三折）**：下载 `ArkClash-<版本>-ohos-arm64-unsigned.hap`。
   - 调试 Profile（`.p7b`）**必须同时包含两项受限权限**：
     - `ohos.permission.USE_FRAUD_APP_PICKER`（访问控制里「从已安装应用选择」使用）
     - `ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM`（手机端「计算任务」低耗电后台保活使用）
   - **缺少任意一项都会导致整包安装失败并报错 `9568289`**（`grant request permissions failed`），而不是仅对应功能不可用。
2. **平板 / HarmonyOS PC（`2in1`）**：下载 `ArkClash-<版本>-ohos-tablet-2in1-arm64-unsigned.hap`。
   - 不包含 `phone` 声明与上述两项受限 ACL，无需在 AGC 勾选受限权限即可直接自签安装。

## 签名方法

### 方法一：使用 `hap-sign-tool.jar` 给 Release 未签名 HAP 签名

准备与包名 `com.vodstudio.arkclash` 匹配的调试密钥库（`.p12`）、签名证书（`.cer`）和含目标设备 UDID 的调试 Profile（`.p7b`）。`hap-sign-tool.jar` 位于 `hdc` 同目录的 `lib/` 下：

```sh
java -jar "/path/to/hap-sign-tool.jar" sign-app \
  -mode localSign -signAlg SHA256withECDSA -compatibleVersion 26 -pwdInputMode 1 \
  -keystoreFile "/path/to/debug.p12" -keyAlias "debugKey" \
  -appCertFile "/path/to/debug.cer" -profileFile "/path/to/debug.p7b" \
  -inFile "/path/to/ArkClash-<版本>-ohos-arm64-unsigned.hap" \
  -outFile "ArkClash-<版本>-signed.hap"
```

### 方法二：修改包名后通过 DevEco Studio 自动签名构建

如果华为账号无法为上游包名 `com.vodstudio.arkclash` 申请调试 Profile：
1. 获取同版本源码，只修改 `AppScope/app.json5` 中的 `bundleName` 为你自己的包名（脚本和代码统一从此处读取）。
2. 用 DevEco Studio 打开项目，数据线直连手机（避免经过扩展坞导致识别异常），在 **File → Project Structure → Signing Configs** 登录华为账号点击自动签名。
3. 弹出受限 ACL 申请提示时点击「继续」。
4. **常见陷阱**：如果 `~/.ohos/config` 下已有同名旧 `.p7b` 文件，DevEco 会直接复用旧文件而不会补申请新加的 ACL（如 `KEEP_BACKGROUND_RUNNING_SYSTEM`），导致装机报 `9568289`。解决办法是**先把旧的 `.p7b` 移走再重新自动签名**。

### 方法三：图形化工具与其他渠道

- **小白调试助手**提供图形化的 HAP 签名和安装（在 HarmonyOS 7 上通过该工具安装 ArkClash 的流程仍待更多真机验证）。
- **华为应用市场邀请测试 / 公开测试**：维护者上架测试版本后，可直接通过邀请链接或应用市场测试专区获取。

## 通过 `hdc` 安装与覆盖升级

1. 设备开启**开发者模式**和 **USB 调试**，数据线连接电脑并确认弹窗授权。
2. 终端执行 `hdc list targets` 确认设备在线。
3. 执行覆盖安装：
   ```sh
   hdc install -r "ArkClash-<版本>-signed.hap"
   ```
4. **从旧版本升级（如 0.7.3 / 0.7.4 升级到 0.7.5-beta.1）**：只要**沿用原包名和签名**直接 `hdc install -r` 覆盖安装，现有订阅、配置、每配置节点选择和大部分设置都会完整保留。
5. **预发布更新通道**：侧载用户可在「工具 → 关于 → 更新通道」切换为「预发布」以检测后续 beta 测试版；应用启动后默认检查一次更新，也可在「关于」里关闭。
6. 若已解压同版本源码，也可将已签名包放到 `dist/ArkClash-<版本>-release-signed.hap`（平板/PC 专用包为 `dist/ArkClash-<版本>-release-tablet-pc-signed.hap`），在仓库根目录运行 `make install MODE=release`（或附加 `VARIANT=tablet-pc`）。

## 首次连接三步法

1. **允许系统 VPN 授权**：首次打开 ArkClash 时同意系统 VPN 授权。若之前点过拒绝，可前往「代理」页点击「启动内核」重新触发授权。
2. **导入并启用配置**：打开「配置」页，点击右上角「＋」导入订阅链接、本地 YAML、分享链接或扫码导入，点击配置卡片将其设为当前配置。内核就绪后，无需先开启 VPN 即可在「代理」页选节点和延迟测试。
3. **点击连接**：回到「仪表盘」，选择合适的出站模式（规则 / 全局 / 直连），点按顶部护目镜控件启动连接；再次点按即可断开 VPN（普通断开保留内核、节点选择和测试结果）。

## 桌面服务卡片

先在应用内完成 VPN 授权并选中一份配置，再在系统桌面长按 ArkClash 图标即可添加三类桌面卡片：

- **VPN 控制**：展示当前连接状态并一键启动/停止代理。
- **局域网代理**：快捷开关局域网共享；只有在实际允许共享、监听已打开且地址端口均有效时，才显示可给其他设备使用的本机代理地址。
- **网络流量**：显示累计上下行流量，点击刷新按钮按需采样一次（桌面卡片不做后台周期轮询，节省电量），点击标题可跳转应用查看实时网速。
