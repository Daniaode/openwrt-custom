# luci-app-speedlimit

基于 tc/HTB 的带宽限速与流量统计，**与 Turbo ACC 的 flow offload、BBR 同时开启仍然生效**。

## 功能

- 主机列表：设备名、IP、MAC、在线状态
- 实时速率（下行/上行）与累计流量（B/KB/MB/GB 自适应）
- 单机限速：数值 + 单位（Kbps / Mbps / Gbps），留空或 0 表示不限
- 优先级：高 / 中 / 低，链路拥塞时高优先级先获得带宽
- 踢下线：按 IP + MAC 丢弃（含 DHCP），默认 30 分钟，到期自动恢复，可手动恢复、时长可改、重启后仍生效
- 黑名单：永久禁止该 IP + MAC 接入，可在黑名单页解除

## 实现要点

| 方向 | 做法 |
|---|---|
| 下行 | 桥成员端口 egress 建 HTB，`u32 match ip dst <ip>` 分类 |
| 上行 | LAN 口 ingress `skbedit mark <id>`，WAN 出口 HTB + `tc filter fw handle <id>` 分类 |
| 统计 | 直接读 `tc -s class` 的字节计数器（不受 offload 影响），累加落盘 |
| 优先级 | HTB `rate`=保障、`ceil`=上限、`prio`=优先级 |

不能用 nft/iptables 限速的原因见仓库根目录 README 与 `docs/flow-offload-vs-qos.md`。

## 依赖

`tc-full`、`kmod-sched-core`、`kmod-ifb`、`kmod-sched-cake`、`conntrack`

> 注：`kmod-ifb` 目前仅为满足依赖保留，当前实现上行不依赖 ifb。

## 配置

`/etc/config/speedlimit`：

```
config settings 'settings'
    option enabled '1'
    option wan 'eth1'          # 留空则自动取 network.wan.device
    option lan 'br-lan'
    option total_down '1000'   # 线路下行总带宽（Mbit），用于保障带宽的分配
    option total_up '1000'
    option auto_class '1'      # 为未配置主机也建类，便于统计
    option interval '3'        # 采样/同步周期（秒）
```

单机配置由 LuCI 页面写入，形如：

```
config host 'h_192_168_1_50'
    option ip '192.168.1.50'
    option mac 'aa:bb:cc:dd:ee:ff'
    option name '手机'
    option down '8'      # Mbit
    option up '2'
    option prio '0'      # 0 高 / 1 中 / 2 低
```

## 实测数据（x86 / ESXi，flow offload 开启）

| 场景 | 结果 |
|---|---|
| 下行限 8 Mbit | 7.7 Mbps |
| 上行限 2 Mbit | 1.9 Mbps |
| 两机同抢 10 Mbit 上行 | 高优先级 8.6 Mbps / 低优先级 3.0 Mbps |
| 未限速主机 | 942 Mbps（千兆网卡打满） |

## 已知限制

- 多 LAN 端口时，下行总带宽按端口数均分（`total_down / 端口数`）；单 LAN 口部署为精确值。
- 若同时启用 mwan3 且其 mark 策略覆盖了上行分类标记，上行按 IP 限速可能失效；页面会有提示。
