# 0062 由 VPN 进程发起系统启动

## 状态

已采纳。补充 [ADR-0038](0038-bind-vpn-host-and-background-keep.md) 的启动路径，保留运行期绑定和后台保持策略。

## 背景

HBP-AL00、HarmonyOS 7.0.0.130 上，由界面调用 `startVpnExtensionAbility` 时，系统 `SetSelfVpnPid` 登记的是界面进程。划掉多任务卡片后，系统收到该进程的 `OnProcessDied`，随即销毁虚拟网络并停止扩展。此时应用没有请求断开。ADR-0038 在旧环境观察到界面主动退出后隧道仍然存在，不能据此假定所有系统和退出方式都有相同行为。

## 决定

界面先写入运行配置，再通过 `connectServiceExtensionAbility` 临时绑定 `ClashVpnAbility`。绑定只传本次启动关联号，不传控制器凭据。扩展核对关联号后，在 VPN 进程调用 `startVpnExtensionAbility`，仍由系统决定是否授权。授权期间不持有配置锁，返回后再次核对启动代次，才写入实例证据和预热内核。系统直接拉起且没有临时绑定参数时，不重复发起启动。

在首次安装或尚未获批系统 VPN 授权的设备上，AMS `ConnectLocalAbility` 经 `CheckSupportVpn` 检查到应用未获 VPN 授权，会直接以 `16000002`（`TARGET_ABILITY_NOT_SERVICE`）拒绝 `connectServiceExtensionAbility` 且不拉起系统授权窗。命中 `16000002` 时，界面先释放临时绑定，再回退调用 `vpnExtension.startVpnExtensionAbility`（不带临时绑定参数）以拉起系统授权弹窗；若用户拒绝（Promise 以 `undefined` 拒绝）则按 `vpn_authorization_denied` 结束启动，授权通过后由扩展读取运行配置完成内核预热，后续启动即恢复走临时绑定路径。

临时绑定成功不代表授权或内核就绪。界面以本代认证快照确认就绪，退出启动流程或完整停止前释放临时绑定。运行期绑定仍按 `bootId` 建立，误拉起扩展时不能启动新宿主。解绑不等于用户断开 VPN，主动断开和系统停止仍按原流程清理。

## 验证边界

同机已授权、后台保持关闭时，实验包的系统登记 PID 与 VPN 进程一致。三次划掉界面后原宿主和隧道仍在，界面退出后新请求仍可经隧道转发。首次未授权回退路径已补宿主回归用例，但仍须在未授权真机上完成首次弹窗授权、拒绝重试与后续划掉卡片不断连的真机验收；结果同样不涵盖其他固件、强行停止应用、内存回收或长期驻留。
