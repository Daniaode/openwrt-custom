# openwrt-custom

LEDE / OpenWrt 自用定制集合：自研 LuCI 应用 + 上游组件补丁。目标是「直接拉下来就能用」，便于换机器或重建构建环境后快速恢复。

构建基座：`coolsnowwolf/lede`，目标 `x86/64`，验证环境 ESXi 7.0 虚拟机。

## 目录

| 路径 | 说明 |
|---|---|
| `packages/luci-app-speedlimit/` | 带宽限速（tc/HTB），与 Turbo ACC 的 flow offload、BBR 同时开启仍然生效 |
| `packages/luci-app-online-update/` | LuCI 在线固件更新（校验 SHA256 后交给 sysupgrade） |
| `packages/luci-app-bridge/` | 透明网桥管理（含 v20 的 zh-cn 翻译修复） |
| `patches/mwan3/` | mwan3 补丁修复 |
| `docs/` | 背景结论与踩坑记录 |

## 用法

把包目录拷进 LEDE 源码树的 `package/`：

```sh
cp -a packages/luci-app-speedlimit    /path/to/lede/package/
cp -a packages/luci-app-online-update /path/to/lede/package/
cp -a packages/luci-app-bridge        /path/to/lede/package/
```

补丁按 `patches/<组件>/README.md` 的说明套用到对应 feed 包。

编译（以 speedlimit 为例）：

```sh
make menuconfig     # LuCI -> Applications -> luci-app-speedlimit
make package/luci-app-speedlimit/compile V=s
```

## 关键背景

详细分析见 `docs/flow-offload-vs-qos.md`，这里是结论：

1. **软件 flow offload 会跳过 netfilter**。开启后 `nft limit/quota`、`iptables MARK + tc filter fw`
   的限速全部失效（实测：5 Mbit 规则仍跑 512 Mbps）。
2. **tc qdisc 不受 flow offload 影响**，所以限速必须做在 tc 层。
3. **桥内转发不经过 `br-lan` 自身的 root qdisc**，下行必须绑到桥成员端口（`eth0`/`lanX`）。
4. **上行在 NAT 之后源 IP 已改写**，无法在 WAN 出口按源 IP 分类；
   在 LAN 口 ingress 用 `tc action skbedit mark` 打标、WAN 出口用 `tc filter fw` 分类可用，
   且该 mark 由 tc 设置（不是 netfilter），offload 不会绕过。
5. `ifb` 重定向在本仓库的验证内核（6.18.58 / ESXi vmxnet3）下不能正常重注入转发，已放弃该路线。
