# openwrt-custom

LEDE / OpenWrt 自用定制集合：自研 LuCI 应用 + 上游组件覆盖。目标是「直接拉下来就能用」，便于换机器或重建构建环境后快速恢复。

构建基座：`coolsnowwolf/lede`，目标 `x86/64`，验证环境 ESXi 7.0 虚拟机。

## 目录

| 路径 | 说明 |
|---|---|
| `packages/linkmon/` | WAN 链路自愈守护（IPv4/IPv6 探测，分级恢复：ifup → network reload → reboot） |
| `packages/luci-app-linkmon/` | 上述守护的 LuCI 界面，自动识别 WAN 口 |
| `packages/logbox/` | 日志黑盒（落盘 + 容量上限 + 轮转 + 异常重启检测） |
| `packages/luci-app-logbox/` | 日志黑盒的 LuCI 界面 |
| `packages/luci-app-speedlimit/` | 带宽限速（tc/HTB），与 Turbo ACC flow offload 同时开启仍生效 |
| `packages/luci-app-online-update/` | LuCI 在线固件更新（校验 SHA256 后交给 sysupgrade） |
| `packages/luci-app-bridge/` | 透明网桥管理 |
| `packages/base-files-extra/` | `dns-stack-sync`（AdGuardHome+PassWall DNS 链路）、`factory-reset` |
| `packages/luci-app-memrelease/` | 定时释放内存（cron + memrelease） |
| `packages/luci-app-turboacc/` | BBR / flow offload / fullcone 开关 |
| `packages/luci-app-multilink/` + `packages/wanmgr/` | 多 WAN 探测与链路状态（wanmgr daemon） |
| `packages/luci-app-bridge/` | 透明网桥（L2 旁路）模式 |
| `packages/overlay-expand/` | overlay 扩容 |
| `packages/adguardhome/` | AdGuardHome 包与预置配置 |
| `packages/luci-app-online-update/` | 在线固件更新（校验 SHA256 后 sysupgrade） |
| `packages/luci-app-speedlimit/` | 带宽限速（tc/HTB），含代理上传兜底（nft meter）与旁路网关模式 |
| `overrides/` | 对 feeds 内已有包的整文件覆盖 |
| `docs/` | 背景结论与踩坑记录 |
| `docs/release-todo.md` | **下次发版必须确认的改动**，发版前逐条勾掉 |

## 用法

### 新增包（`packages/`）

直接拷进 LEDE 源码树的 `package/custom/`：

```sh
cp -a packages/linkmon            /path/to/lede/package/custom/
cp -a packages/luci-app-linkmon   /path/to/lede/package/custom/
cp -a packages/logbox             /path/to/lede/package/custom/
cp -a packages/luci-app-logbox    /path/to/lede/package/custom/
```

### 覆盖包（`overrides/`）

```sh
./overrides/apply.sh /path/to/lede
```

**为什么不放在 `package/custom/<同名>/`？**

这棵树的 `include/scan.mk` 只把 override 记录成配置字符串（`CONFIG_OVERRIDE_PKGS`），并不改变实际构建路径。放在 `package/custom/` 下的同名包**永远不会被编译**，而且没有任何报错——`make package/custom/xxx/compile` 直接提示 "No rule to make target"。所以凡是替换 feeds 已有包的，必须直接覆盖 feeds 内的文件。

**为什么用整文件覆盖而不是 patch？**

上游 feed 挪动一行，patch 就失效，而失败信息淹没在长编译日志里很容易漏掉。整文件覆盖要么精确落地，要么明显缺失。`./scripts/feeds update -a` 之后需要重新执行 `apply.sh`。

## 关键背景

### linkmon

上游 `watchcat` 的问题：

1. 只有一个共享的探测目标列表，IPv4/IPv6 混在一起，v4-only 的解析器会让每次 v6 探测都失败。
2. 任意一个目标无响应就判定断网，单个 DNS 限流 ICMP 就触发误判。
3. 恢复动作只有 `network restart` 或 `reboot`，没有中间档。
4. 接口靠手选设备名，PPPoE/DHCP 场景下设备名不固定。

`linkmon` 的做法：

- WAN 口运行时用 `ubus` 发现（优先有默认路由的接口），也可手动覆盖。
- 多目标"任一响应即算通"，并额外探测网关用于故障分类。
- 分级恢复：`period` 触发 `ifup`，`2×period` 触发 `network reload`，`4×period` 才可能重启，且重启默认关闭。
- IPv4 默认开、IPv6 默认关；双栈时"任一协议通即算通"，避免 v6 抖动误伤 v4。

### logbox

`/var` 是 `/tmp` 的软链（tmpfs），重启即清零；`logd` 只有 128 KB 环形缓冲。`option log_file` 虽能落盘但没有容量上限和轮转，在 1.7G 的 overlay 上会被刷爆。

`logbox` 的做法：

- `logread -f -F` 写盘，`max_size`（默认 2 MB）× `keep`（默认 3 代）封顶。
- 轮转用**截断**而非改名：`logread` 持有 fd，改名会让它继续写已 unlink 的 inode，实时文件停止增长。
- 轮转前只保留文件尾部 `max_size` 字节：两次检查之间可能有突发写入，整文件复制会让"64 KB"的文件变成 244 KB（实测）。
- 开机写 `dirty` 标记，正常停止写 `clean`。下次启动若读到 `dirty`，说明上次没干净关机，先把上一轮日志另存为 `crash-<时间>.log` 再覆盖。

### overrides

| 包 | 改动 |
|---|---|
| `mwan3` | `rtmon_ipv6` 的启动条件从 `command -v ip6tables`（只要有 IPv6 支持就为真）改成 `mwan3_has_v6_iface`（确有启用的 IPv6 接口）。原逻辑在纯 IPv4 网络下会让 `mwan3rtmon ipv6` 启动即退出，procd 无限重启，每次开机六条 `ipv6 not enabled on system`。 |
| `open-vm-tools` | 上游 `tools.conf` 把四个组件全开到 `debug` 并写 `/var/log/vmware-*.log`，在 tmpfs 上每天约 53 MB、10 个 5 MB 轮转文件。改为 `handler=syslog` + `level=warning`：日志进入 logd 环形缓冲，进而落到 logbox，重启后仍可查，实测 60 秒零增长。 |

## 编译

```sh
make menuconfig     # 选中对应包
make package/custom/linkmon/compile V=s
```

LuCI 包的 Makefile 末尾必须有这行注释，否则 `include/scan.mk` 不会把它收进索引：

```make
# call BuildPackage - OpenWrt buildroot signature
```


## 部署模式（v34 起双模式）

### 路由模式（默认）
WAN 口（`eth1`）拨号/上级，LAN 桥 `br-lan` 192.168.1.1。
DNS 链：`LAN:53 → dnsmasq → chinadns-ng → 国内: AdGuardHome(:5553) → 国内上游 / 其它: trust DNS 经 passwall 代理`。
`speedlimit` 上行 = WAN 口 egress HTB（LAN 口 ingress `skbedit mark` → WAN 口按 `fw` 分类）+ nft meter 兜底（覆盖代理上传）。

### 旁路网关（单臂 / 旁路由，v34 起支持）
WAN 口不用（可无 `network.wan`）；LAN 口接主路由，本机 LAN 静态 IP 与主路由同段、网关指向主路由；
客户端网关/DNS 指向本机。例：主路由 192.168.1.1，本机 192.168.1.2（`network.lan.ipaddr=192.168.1.2`、
`gateway=192.168.1.1`、`dns=192.168.1.1`，删 `network.wan`/`wan6`）。
- 默认路由走 LAN、无 WAN 默认路由时，`speedlimit` 自动进入旁路模式：
  LAN 口根类带宽 = down + up，上行类挂在 LAN 口同一棵树上（`classid id+1000`，按源 IP 过滤），不再建 WAN 树。
- 切换拓扑后执行一次 `/etc/init.d/passwall restart`，让 passwall 为新拓扑重建 nft / 策略路由。
- 旁路下 DNS 链、passwall 代理、flow offload（flowtable 自动为 `{br-lan}`）同样工作；linkmon 不在此镜像。

## 验收

| 脚本 | 范围 |
|---|---|
| `tools/verify-v32.sh` | DNS 双模式（ADG 同开 / 单开 / 关）+ 释放内存 + 回归（49 项） |
| `tools/verify-v33.sh` | 上行限速代理兜底（nft meter `ul_police`） |
| `tools/verify-v34.sh` | 双模式断言（路由: WAN HTB/无上行类；旁路: LAN 上行类 id+1000 / src 过滤 / 无 WAN 树） |

用法（设备上）：`sh /tmp/verify-v34.sh`。全部 PASS 后配合真机（Win10 虚拟机）实测：
DNS（baidu/youtube/google）、passwall 代理、speedlimit 上下行（5Mbit 限速 ≈ 4.5–4.8 Mbps）、旁路网关同样过一遍。

## 发布

- v33-20261220：修复上行限速对代理流量不生效（nft meter）
- v34-20261221：双模式兼容（路由 / 旁路网关）+ speedlimit 删除隐藏 + 提示 3s 自动消失 + verify 动态端口/过滤断言
— v35-20261222（历史）：留配置升级保留密码（删除 95-root-shadow-fix）+ passwall 三种 DNS 分流（chinadns-ng/dnsmasq/smartdns）都兼容 AdGuardHome

- v36-20261222：收尾版 — 3 种 DNS 分流回归 + AdGuardHome 空载默认优化（cache on / querylog 不落盘）
- v37-20261223：安全版 — uhttpd 预认证堆破坏（GHSA-788h-w5m4-j5xv，CVE-2026-53921）+ procd/rpcd/libubox/odhcpd/ustream-ssl 安全版本
- v38-20261230：passwall acl_config nil 兜底 + 在线更新代理回退/RELEASE_SHA256SUMS + 内核 6.18.71 + quickstart 0.18 + openclash 页面（ui.js tab-group 守卫）；r2 重发（全量最新 feeds + 51 页巡检 0 fail）
- v39-20270101：passwall 27.1.1 + 插件最新（sing-box 1.14.13 / smartdns 48.5 / geoview 0.2.9 / v2ray-geodata 12-31）+ ACL 崩溃自愈（passwall-acl-guard + rc.local/init 钩子，手动升级 passwall 后自动补） + 在线更新信道保存持久 + “Update online” 修复（luci 26.x createHandlerFn ev 参数最后）
