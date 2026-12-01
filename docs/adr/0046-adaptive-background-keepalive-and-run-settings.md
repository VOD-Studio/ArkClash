# ADR-0046：设备自适应原生后台保活、独立运行页与平板/PC 运行期兼容

## 状态

已采纳（补充 [ADR-0038](0038-bind-vpn-host-and-background-keep.md)，关联 #136、#138、#139）。

## 背景

HarmonyOS 7（API 26）平板与 PC 用户反馈后台容易断连（#136），同时「后台保持连接」原位于「工具 → 进阶配置 → 网络」且默认关闭，入口隐蔽、缺少状态重试与通知栏快捷断开。

在评审多通道保活设计（下载 / 定位 / 画中画 / 音频）并核对 API 26 SDK 后，确认以下平台事实：

1. **模拟定位与静音音频已被 API 26 系统级封堵**：`ContinuousTaskSuspendReason` 在 API 26 新增 `SYSTEM_SUSPEND_POSITION_NOT_MOVED`（设备静止即暂停）与 `SYSTEM_SUSPEND_AUDIO_PLAYBACK_MUTE`（静音即暂停），且显著增加待机耗电、干扰音频焦点/播控中心；`2in1` 也缺少 GNSS 能力。
2. **画中画（`PiPWindow`）不是后台长时任务**：依赖常驻可见小窗维持前台态，用户关闭即失效，锁屏后仍退后台。
3. **PC（`2in1`）原生开放免 ACL 的计算任务长时任务**：`MODE_TASK_KEEPING`（`taskKeeping`）在 `2in1` 上只需普通权限 `ohos.permission.KEEP_BACKGROUND_RUNNING`，不要求 `LIVE_VIEW` 进度通知，也没有低速流量、静止或静音一致性校验；运行时可通过 `ContinuousTaskRequest.isModeSupported()` 探测是否可用。
4. **`2in1` 缺少部分手机 SysCap，自由多窗需动态切换沉浸式布局**：API 26 `2in1` 能力集不包含 `SystemCapability.Security.Antifraud` 与 `SystemCapability.Multimedia.Scan.ScanBarcode`；平板与 PC 在自由多窗模式下自带窗口装饰栏且不含状态栏/手势条，若无条件强制 `setWindowLayoutFullScreen(true)` 会导致上下留白或在退出自由多窗时状态栏与内容重叠，需通过 API 22+ 的 `isInFreeWindowMode()` 与 `freeWindowModeChange` 动态切换沉浸式与避让区。
5. **平板与 PC 的 `UIAbility` 后台策略受 `deviceTypes` 影响**：按 HarmonyOS《窗口生命周期》文档，只要安装包声明包含 `phone`，平板与 PC 上窗口退后台就会驱动 `UIAbility` 进入后台态；彻底去掉 `phone` 声明与 `USE_FRAUD_APP_PICKER` ACL 的平板/PC 专用构建目标由 #139 单独推进。

## 决定

1. **设备自适应原生保活，不引入定位 / 静音音频 / 假画中画 hack**：
   - `module.json5` 的 `EntryAbility.backgroundModes` 声明 `["dataTransfer", "taskKeeping"]`。
   - `BackgroundKeep` 在启动前通过 `ContinuousTaskRequest.isModeSupported()` 探测 `MODE_TASK_KEEPING`：支持时（如 `2in1`）直接使用 `taskKeeping`，不发 `LIVE_VIEW` 通知也不起 5 分钟进度定时器；不支持时（当前手机与平板单包）回退到 `dataTransfer` + `LIVE_VIEW` 进度通知。
   - HarmonyOS 7 真机验证确认：`DATA_TRANSFER` 强制使用的 `NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW`（`downloadTemplate`）会静默忽略 `NotificationRequest.actionButtons`，不渲染第三方操作按钮；因此不提供无效的「通知栏断开按钮」开关，也不另发第二条普通通知打扰通知栏。
   - `BackgroundKeep` 暴露显式 `retry()`，允许用户在系统暂停或拒绝后在「状态」行内就地重试。
2. **独立「工具 → 设置 → 运行」页与打开应用时连接**：
   - 新增二级页 `RunPage`（路由 `ToolRoute.Run`），置于「工具 → 设置」第一项，从 `NetworkPage` 迁出「后台保持连接」分组。
   - 提供「打开应用时连接」开关（存于 UI `settings` preferences，默认关闭）：冷启动进入前台、核心预热完成且存在当前配置时，异步触发一次自动连接，不进入首帧路径；若期间用户主动连接或断开，则取消本次自动连接。
   - 「运行」页保持克制与真实：展示打开应用时连接、后台保活开关和与实机系统实况窗一致的胶囊预览卡片（左应用图标、中标题与实时流量、右环形进度圈，无多余文字说明）；正常态不额外占「状态」行，仅在任务被系统暂停/停止/拒绝时显示异常提示与内联「重试」，仅在缺少系统通知权限（`待授权`）时显示「权限」区和「授权」按钮（先调 `requestEnableNotification`，仍未开启时拉起 `openNotificationSettingsWithResult`）。
   - 「打开应用时连接」属于设备运行偏好，和后台保活开关一样不进跨设备备份。
3. **平板 / PC 运行期兼容加固**：
   - `AccessControlPage` 对 `@kit.DeviceSecurityKit`、`ProfileQrScanner` 对 `@kit.ScanKit` 改为 `import lazy`，避免冷启动在缺失 SysCap 的 `2in1` 设备上同步加载对应模块；扫码与相册识码均补齐 `canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')` 守卫。
   - `WindowInsets` 接入 `isInFreeWindowMode()`、`freeWindowModeChange` 与 `windowStatusChange`：自由多窗下关闭 `setWindowLayoutFullScreen` 并清零状态栏/手势条避让，非自由多窗下恢复沉浸式全屏并重新读取避让区，保证平板切换自由多窗与 `2in1` 窗口布局无重叠、无多余留白。

## 后果

- 手机与平板用户在「工具 → 设置 → 运行」第一眼即可找到保活开关、查看状态圆点与内联重试，缺少通知权限时就地授权；`2in1` 设备零额外 ACL 自动切换到更稳定的 `taskKeeping`。
- 不增加定位或音频相关系统权限，不破坏 8 小时待机耗电底线。
- 手机 / 平板单包仍因包含 `phone` 声明与 `USE_FRAUD_APP_PICKER` ACL 受限于单包边界；彻底解除该边界的平板/PC 专用构建目标与 `EFFICIENCY_MODE` 权限在 #139 中独立验证与交付。
