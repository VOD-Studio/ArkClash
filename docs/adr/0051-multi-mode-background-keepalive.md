# ADR-0051：支持通知、音频、定位、画中画四种可选后台保活方式

## 状态

已采纳（扩展 [ADR-0038](0038-bind-vpn-host-and-background-keep.md) 与 [ADR-0046](0046-adaptive-background-keepalive-and-run-settings.md)）。

## 背景

[ADR-0046](0046-adaptive-background-keepalive-and-run-settings.md) 引入了设备自适应原生保活（`2in1` 优先 `taskKeeping`，其余设备用 `dataTransfer` + 系统实况窗）。在实际使用中，部分用户因低速流量被系统暂停、不想常驻实况窗、或在不同机型/系统策略下测试留存效果，明确要求在「运行」页提供可选的四种保活方式：

1. **通知（默认）**：沿用现有自适应通道（`taskKeeping` / `dataTransfer` + `LIVE_VIEW`）。
2. **音频**：`audioPlayback` 长时任务 + `AVSession` + 静音混音 `AudioRenderer`。
3. **定位**：`location` 长时任务 + 低功耗 `locationChange` 订阅。
4. **画中画**：`PiPWindow` 悬浮小窗。

同时，HarmonyOS 7（API 26）仍存在 [ADR-0046](0046-adaptive-background-keepalive-and-run-settings.md) 记录的客观平台约束：静音音频可能触发 `SYSTEM_SUSPEND_AUDIO_PLAYBACK_MUTE`（16），静止定位可能触发 `SYSTEM_SUSPEND_POSITION_NOT_MOVED`（15），画中画并非 `backgroundTaskManager` 长时任务且锁屏或关闭小窗后失效。因此必须保留「通知」为默认项、按需声明普通权限、并在界面上如实呈现系统暂停原因与失败状态。

## 决定

1. **默认保活方式与偏好持久化**：
   - `BackgroundKeep` 新增 `mode: 'notice' | 'audio' | 'location' | 'pip'`，默认 `'notice'`，保存在 UI `settings` preferences 的 `backgroundKeepMode` 键中，与 `backgroundKeep` 一样不进跨设备备份。
   - 切换方式时先停掉旧方式的底层会话/订阅/小窗与长时任务，再按新方式 reconcile；仅刷新权限与能力状态，不在浏览分段时强行跳转系统设置。
2. **清单与运行期兼容**：
   - `EntryAbility` 与 `WidgetActionAbility` 的 `backgroundModes` 声明 `["dataTransfer", "taskKeeping", "audioPlayback", "location"]`，`scripts/ci/check-hap.py` 同步校验。
   - `requestPermissions` 新增两项普通 `user_grant` 权限（`availableLevel: normal`、`provisionEnable: false`，无需受限 ACL，兼容 `tablet-pc` 专用包）：`ohos.permission.APPROXIMATELY_LOCATION`（`when: "inuse"`）与 `ohos.permission.LOCATION_IN_BACKGROUND`（`when: "always"`）。
   - 音频与定位驱动拆分为 `client/BackgroundKeepAudio.ets` 与 `client/BackgroundKeepLocation.ets`，对 `@kit.AudioKit`、`@kit.AVSessionKit`、`@kit.LocationKit` 使用 `import lazy` 并配合 `canIUse(...)` 守卫，避免缺失 SysCap 的设备在冷启动或切换时崩溃。
3. **各方式实现与隐私边界**：
   - **通知（`notice`）**：保持 `taskKeeping` 优先、回退 `dataTransfer` + `LIVE_VIEW` 的既有行为。
   - **音频（`audio`）**：先创建并激活 `'audio'` 类型 `AVSession`（绑定 `WantAgent` 与 `play`/`pause`/`stop` 回调），启动 `STREAM_USAGE_MUSIC`、`16kHz` 单声道 `S16LE` 的 `AudioRenderer` 并调用 `setSilentModeAndMixWithOthers(true)` 输出零值 PCM（不抢占其他应用音频焦点），随后申请 `audioPlayback` 长时任务；若被拒或取消则立即释放渲染器与会话；用户在播控中心暂停/停止时同步结束任务并标记 `removed`。
   - **定位（`location`）**：授权流程遵循 HarmonyOS 规范——先通过 `requestPermissionsFromUser` 申请 `APPROXIMATELY_LOCATION`，获得前台权限后再通过 `requestPermissionOnSetting` 引导用户授予 `LOCATION_IN_BACKGROUND`（「始终允许」）；订阅使用 `LOW_POWER_CONSUMPTION`、`interval: 60` 秒以降低耗电；回调直接丢弃 `Location` 对象，不记录、不落盘、不上报任何坐标。
   - **画中画（`pip`）**：在 `pages/PipKeepHost.ets` 实现 `KeepPipHost` 接口并在 `Index.aboutToAppear` 注入 `BackgroundKeep`，保持 `client/` 层不依赖 ArkUI `BuilderNode` / `NodeController` / 主题模块（满足 `scripts/check-arch.py`）。使用 `PiPWindow.create(config, contentNode)`（`typeNode.XComponent` + `customUIController` 状态卡片、`VIDEO_LIVE`、`controlGroups: []`），调用 `setAutoStartEnabled(true)` 实现退到后台自动弹出小窗，同时在「运行」页提供手动「开启小窗 / 收起小窗」按钮。`running` 仅在小窗实际展开（`STARTED`）时返回 `true`；不调用 `startBackgroundRunning` / `stopBackgroundRunning`。
4. **运行页交互与如实状态反馈**：
   - `RunPage` 在「后台保活」展开区内加入「保活方式」四段 `CapsuleSeg`（`通知 | 音频 | 定位 | 画中画`）与等高胶囊预览卡，切换分段不产生垂直抖动。
   - `BackgroundKeep` 记录 `continuousTaskSuspend` 的 `suspendReason`，`RunPage` 映射展示具体暂停原因（低速流量 / 静音播放 / 音频未播放 / 定位未活动 / 设备静止 / 权限不足）与内联「重试」；选择「定位」且设备支持定位时，「权限」分组就地展示「后台定位」授权行。
   - 修正 `BackgroundKeep.apply()`：当 `wanted === true` 且启动失败（非权限缺失，例如系统拒绝、定位服务关闭或设备不支持）时保留 `state = 'failed'`，不再被覆写回 `'idle'`。

## 后果

- 默认体验与既有「通知 / 计算任务」完全一致，未选择定位保活的用户不会被索要定位权限。
- 音频与定位保活会比默认方式带来更高待机耗电，且在 API 26 下仍受系统静音/静止一致性校验约束；8 小时待机耗电数据需按实际所选方式分别测量。
- 后续若需移除或调整某一种保活方式，只需改动对应驱动模块与模式列表，不影响主连接状态机。
