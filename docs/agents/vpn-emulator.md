# 在 Apple Silicon Mac 上复建 ArkClash VPN 模拟器

已有 `ArkClashVPN26` 时，运行 `Emulator -start ArkClashVPN26`，打开 ArkClash，选中 `ArkClash VPN Lab`，点连接。Mac 上的 HTTP 代理要在运行。换了代理端口就更新配置，不必重做授权。多人共用时先约好谁装包，覆盖安装用相同包名、签名和不低于已装版本的版本号。不要卸载、清数据或用 `-bootMode reset`。

换 Mac 时新建实例。旧 `userdata.img.qcow2` 依赖旧机 SDK 镜像的绝对路径，里面还有应用数据和授权，不能当作可移植安装包。不要把镜像、签名或真实代理配置放进仓库。

**适用范围**：实测为 HarmonyOS 7.0.0.107、API 26、Phone ARM64、Emulator 26.0.0.402。能验证 VPN 扩展、TUN、FakeIP 域名请求和 TCP 转发。浏览器直连 `192.0.2.17` 时仍从 `eth0` 发 SYN，没进 TUN。不能据此验收全局接管、裸 IP、防泄漏、UDP、切网或待机。华为 [Network Kit](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/net-mgmt-overview) 明确不支持模拟器 VPN，正式验收仍用真机。

## 1. 创建干净的测试机

按[首次准备](fork-setup.md)配好 CLT、ARM64 内核和本机调试签名。在 DevEco Studio 的 Device Manager 下载对应 Phone 镜像。安装 `brew install jq e2fsprogs qemu`，确认 `qemu-img` 在 PATH 中。预留构建空间，另给模拟器和临时磁盘副本留约 15 GB。数据分区选 6 GB，实测 2 GB 装调试包报 `9568288`。

下面的命令在仓库根目录、**同一个 Bash 会话**执行。`HARMONYOS_TOOLS_HOME` 指向新机的 CLT 根目录，`images` 按 Device Manager 的实际 SDK 目录修改。先确认没有同名实例，端口未占用。

```bash
source scripts/env.sh
export PATH="${HARMONYOS_TOOLS_HOME:?请先设置 CLT 根目录}/bin:$PATH"
images="$HOME/Library/Huawei/Sdk"
name=ArkClashVPN26
export HDC_TARGET=127.0.0.1:15261
phone() { "$HDC" -t "$HDC_TARGET" "$@"; }
boot() { Emulator -start "$name" -hdcPort "${HDC_TARGET##*:}" -bootMode coldboot & }
Emulator -list -details
Emulator -create "$name" -deviceType Phone -imageRoot "$images" \
  -osVersion 'HarmonyOS 7.0.0(26.0.0)' -storage 6 -memory 3 -hotBoot false \
  -screen '1080 2340 480 6.5' && boot
```

等模拟器窗口启动，再连接。所有装机和设备命令都指定这个实例，别把 USB 真机当成目标。`10106102` 表示屏幕仍锁着，先在窗口解锁。

```bash
"$HDC" tconn "$HDC_TARGET"
phone shell 'param wait bootevent.boot.completed true 90; param get const.product.software.version'
make hap && make run HDC_TARGET="$HDC_TARGET"
app=$(sed -nE 's/.*"bundleName": *"([a-zA-Z0-9_.]+)".*/\1/p' AppScope/app.json5)
phone shell "bm dump -n $app" | grep -E '"(debug|userId|versionName)"'
phone shell 'hidumper -ls | grep VPNManager; bm dump -a | grep vpndialog'
```

如果有系统授权弹窗，正常授权，跳到第 3 节。实测镜像有 `VPNManager`，缺 `com.huawei.hmos.vpndialog`，应用启动绑定报 `bootstrap_failed_16000002`。仅对自己新建的测试机、已确认 `debug: true` 的包做下一步。记下 `userId`，不要用应用的 `uid` 代替。

## 2. 在关机副本里预置授权

参考 [H-OpenConnect 的模拟器实验](https://github.com/harmony-contrib/h-openconnect/blob/main/docs/harmonyos-emulator-vpn.md)。只操作该实例的 `userdata`，不改 SDK 基础镜像、`system`、真机或 ArkClash 代码。先关机；`Emulator -stop` 返回后进程可能还没释放磁盘。

```bash
user_id=100  # 换成上一步查到的 userId
phone shell "aa force-stop $app; sync"
Emulator -stop "$name"
instance=$(Emulator -list -details | jq -er --arg n "$name" '.[] | select(.name==$n) | .instancePath')
disk="$instance/userdata.img.qcow2"
work=$(mktemp -d /private/tmp/ark-vpn.XXXXXXXX)
printf '实例：%s\n备份和临时文件：%s\n' "$instance" "$work"
```

核对路径再继续。以下命令只生成候选磁盘。主库和副库的权限不完全相同，不能互相覆盖。若文件名、属主、模式、扩展属性或表结构与下述基线不同，先停下核对镜像版本。任何检查失败都不要替换磁盘。

```bash
idle() {
  Emulator -list -details | jq -e --arg n "$name" --arg p "$instance" \
    '.[] | select(.name==$n and .instancePath==$p and .isRunning=="false")' >/dev/null &&
    test -f "$disk" && ! lsof "$disk"
}
export PATH="$(brew --prefix e2fsprogs)/sbin:$PATH"
(
  set -euo pipefail
  idle
  [[ $app =~ ^[a-zA-Z0-9_.]+$ && $user_id =~ ^[0-9]+$ ]]
  test -n "$work" && test -d "$work"
  test ! -e "$work/stock.qcow2"
  cd "${work:?}"
  qemu-img check "$disk"
  cp -p "$disk" stock.qcow2
  qemu-img convert -f qcow2 -O raw stock.qcow2 data.raw
  e2fsck -p -E journal_only data.raw || test "$?" -eq 1
  rdb=/app/el1/0/database/com.ohos.settingsdata/entry/rdb
  for db in settingsdata.db settingsdata_slave.db; do
    path="$rdb/$db"
    mode=0660
    attrs=(system.posix_acl_access security.selinux user.security)
    if [[ $db == settingsdata_slave.db ]]; then
      mode=0670
      attrs=(system.posix_acl_access security.selinux)
    fi
    debugfs -R "stat $path" data.raw > "$db.stat"
    grep -E "Mode: +$mode" "$db.stat"
    grep -E 'User: +20003 +Group: +20003' "$db.stat"
    test "$(grep -c '^  [a-z]*\.' "$db.stat")" -eq "${#attrs[@]}"
    for attr in "${attrs[@]}"; do
      debugfs -R "ea_get -f $db.$attr $path $attr" data.raw
      test -s "$db.$attr"
    done
    for ext in '' -wal; do
      debugfs -R "dump $path$ext $db$ext" data.raw
      test -f "$db$ext"
    done
    sqlite3 -bail "$db" "BEGIN IMMEDIATE;
      INSERT INTO SETTINGSDATA(KEYWORD,VALUE) VALUES ('$app','1'),('${app}_${user_id}','1');
      COMMIT; PRAGMA wal_checkpoint(TRUNCATE);"
    test ! -s "$db-wal"
    test "$(sqlite3 "file:$db?immutable=1" 'PRAGMA integrity_check;')" = ok
    {
      for ext in -shm -wal -dwr ''; do echo "rm $path$ext"; done
      echo "write $db $path"
      echo "sif $path uid 20003"
      echo "sif $path gid 20003"
      echo "sif $path mode 010$mode"
      for attr in "${attrs[@]}"; do echo "ea_set -f $db.$attr $path $attr"; done
    } > "$db.ops"
    debugfs -w -f "$db.ops" data.raw
    debugfs -R "stat $path" data.raw > "check.$db.stat"
    grep -E "Type: regular +Mode: +$mode" "check.$db.stat"
    grep -E 'User: +20003 +Group: +20003' "check.$db.stat"
    debugfs -R "dump $path check.$db" data.raw
    cmp "$db" "check.$db"
    for attr in "${attrs[@]}"; do
      debugfs -R "ea_get -f check.$db.$attr $path $attr" data.raw
      cmp "$db.$attr" "check.$db.$attr"
    done
  done
  echo '两库写入完成'
)
```

只在看到「两库写入完成」后继续。在交互终端里运行下一段，逐项确认 `e2fsck` 的修复提示。实测需要修正扩展属性块引用计数、空闲块和 inode 计数；若出现其他异常，放弃副本。保留原始 backing file 路径，不要把 `userdata.img` 当作输出。

```bash
(
  set -euo pipefail
  idle
  cd "${work:?}"
  e2fsck -f data.raw || test "$?" -eq 1
  e2fsck -fn data.raw
  for db in settingsdata.db settingsdata_slave.db; do
    debugfs -R "dump /app/el1/0/database/com.ohos.settingsdata/entry/rdb/$db final.$db" data.raw
    cmp "$db" "final.$db"
    test "$(sqlite3 "file:final.$db?immutable=1" "SELECT count(*) FROM SETTINGSDATA
      WHERE KEYWORD IN ('$app','${app}_${user_id}') AND VALUE='1';")" = 2
  done
  base=$(qemu-img info --output=json stock.qcow2 | jq -er '."backing-filename"')
  test "$base" -ef "$images/system-image/HarmonyOS-7.0.0/phone_all_arm/userdata.img"
  qemu-img convert -f raw -O qcow2 -B "$base" -o backing_fmt=raw data.raw ready.qcow2
  qemu-img check ready.qcow2
  qemu-img compare -f raw -F qcow2 data.raw ready.qcow2
  idle
  cmp stock.qcow2 "$disk"
  mv ready.qcow2 "$disk"
  echo '测试实例已更新'
)
```

看到「测试实例已更新」后，执行 `boot`，等桌面就绪后打开已安装的 ArkClash。若启动异常，先关机，再执行 `idle && cp -p "$work/stock.qcow2" "$disk"` 回滚。回滚会丢弃备份之后的实例数据。完成第 4 节验收后删除本次 `work` 目录，别把数据库副本留在共享目录里。

## 3. 让域名流量进 TUN

1. 在「工具 → 网络 → IPv4 地址（CIDR）」里填 `198.19.255.1/15`，保存后重新连接才生效。这是模拟器专用设置，不是给真机的新默认值。
2. 在 Mac 上启动支持 HTTP CONNECT 的本地代理。模拟器访问 Mac 回环服务用 `10.0.2.2`，不是 `127.0.0.1`。下例的 `7890` 是示例端口，换成新机的 HTTP 或 mixed 端口，不必打开局域网共享。
3. 把下面的测试 YAML 保存为 `ArkClash VPN Lab.yaml`，传到模拟器后通过「配置 → ＋ → 文件」导入并选中。DNS 保持跟随配置，出站使用规则模式。如需换成自己的配置，也要保留 FakeIP 地址池和防回环规则。

```yaml
mode: rule
ipv6: false
dns:
  enable: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  nameserver: [system]
proxies:
  - { name: HostHTTP, type: http, server: 10.0.2.2, port: 7890 }
proxy-groups:
  - { name: Emulator, type: select, proxies: [HostHTTP, DIRECT] }
rules:
  - IP-CIDR,198.18.0.0/15,REJECT,no-resolve
  - IP-CIDR,172.19.0.0/30,REJECT,no-resolve
  - IP-CIDR,10.0.2.0/24,DIRECT,no-resolve
  - MATCH,Emulator
```

默认 `172.19.0.1/30` 也能亮 VPN 图标，但这版模拟器仍把发往 FakeIP 的 TCP 交给 `eth0`。改成 `/15` 后，直连路由 `198.18.0.0/15` 覆盖 `198.18.0.0/16` 的 FakeIP 池，接口地址和 DNS 地址 `198.19.255.2` 又都在池外。不要把隧道自身地址直接交给 `DIRECT`，实测会递归拨号。

如果第 2 节预置授权后不方便用文件选择器，可在**尚无任何配置的新实例**里直接导入。把 YAML 放在 Mac 当前目录，按第 1 节重新 `tconn`。这条路径依赖调试包的沙箱结构；已有配置时不要执行。

```bash
files=/data/storage/el2/base/haps/entry/files
phone shell "aa force-stop $app"
if test -d "${work:?}" && test -s 'ArkClash VPN Lab.yaml' &&
   phone shell -b "$app" "test ! -e $files/profiles/list.json && echo empty" | grep -q '^empty'; then
  printf '%s\n' '{"version":1,"current":"lab","profiles":[{"id":"lab","name":"ArkClash VPN Lab","nameEdited":true,"subscription":"","contentRevision":"test1"}],"subscriptions":[],"revision":"local1"}' > "$work/list.json"
  phone file send -b "$app" 'ArkClash VPN Lab.yaml' "$files/profiles/lab.yaml" &&
    phone file send -b "$app" "$work/list.json" "$files/profiles/list.json" &&
    phone shell "aa start -a EntryAbility -b $app"
fi
```

## 4. 验收与日常复用

- 连接后用**模拟器系统浏览器**打开 `https://www.google.com/robots.txt` 和 `https://example.com`。每次加不同的查询参数避免命中缓存。在「工具 → 连接」查对应域名，确认入站是 `Tun`、出站经过 `HostHTTP` 且上传下载均非零。首页探测的 `Inner`、shell 请求和单独的 VPN 图标都不算。
- 需要看路由时，按第 1 节指定端口启动并重新 `tconn`，执行 `phone shell 'ifconfig vpn-tun; netstat -rn'`。应看到 `198.19.255.1` 和经 `vpn-tun` 的 `198.18.0.0/15`。`make log HDC_TARGET="$HDC_TARGET"` 用于查内核启动，具体出站看应用连接记录。
- 普通断开后网卡和路由应消失，内核可以保留。重连再打开新网址；冷关机后再启动一次，确认无需重新授权或设置端口转发。用完断开 VPN，执行 `Emulator -stop ArkClashVPN26`。
