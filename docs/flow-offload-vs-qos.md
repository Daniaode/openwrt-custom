# flow offload 与限速/整形的关系（实测记录）

测试环境：ESXi 7.0 虚拟机，LEDE x86/64，内核 6.18.58，CPU Xeon X5670，
千兆 vmxnet3 网卡，压测客户端为同机 netns + veth 挂入 `br-lan`。

## 1. 加速是否有效

| 场景 | 转发吞吐 | softirq 占比 | 每 Mbps 的 softirq |
|---|---|---|---|
| 软件 flow offload 开 | 348–472 Mbps | 3.0–4.2% | ≈0.009 %/Mbps |
| 软件 flow offload 关 | 243–282 Mbps | 4.2–5.0% | ≈0.018 %/Mbps |

结论：软件 offload 的收益是**省 CPU**，单位流量转发开销约减半；吞吐随之提升。
（该组数据里压测客户端与路由器同机，绝对差距被放大，比例关系仍成立。）

硬路由的硬件 offload（HNAT/PPE/NSS）不同：把转发交给 SoC 引擎，CPU 几乎零参与，
但**连 qdisc 都不经过**，任何 tc/netfilter 限速、QoS、流量统计都会失效。
硬路由要限速通常必须关硬件加速。

## 2. 为什么开了 offload 限速就失效

flow offload 命中后，后续报文在 flowtable 里直接转发，**不再经过 netfilter 的 forward 钩子**。

| 限速方式 | offload 开（实测） | 结论 |
|---|---|---|
| `nft ... limit rate over 625 kbytes/second drop` | 512.9 Mbps（规则 5 Mbit） | ❌ 失效 |
| `nft meta mark set` + `tc filter fw`（qos-scripts 打法） | 386.1 Mbps（规则 2 Mbit） | ❌ 失效（offload 后 mark 丢失） |
| `tc` HTB 根类 5 Mbit（WAN egress） | 4.8 Mbps | ✅ 生效 |
| `tc` HTB + `u32 match ip dst` 3 Mbit（LAN 端口 egress） | 2.9 Mbps | ✅ 生效 |

对照：关掉 offload 后同一条 nft 规则实测 5.5 Mbps（正常生效），证明差异确实来自 offload。

## 3. 踩过的坑

1. **规则顺序**：`nft` 里把 `accept` 插到 `flow add @ft` 之前，会导致连接不产生 flowtable 条目，
   offload 实际没生效，从而得出错误结论。验证 offload 是否真的生效要单独确认。
2. **`limit ... accept` 不是限速**：超限包会落到后续 `established accept`，形同放行，
   必须用 `limit rate over ... drop` 才是限速。
3. **桥内转发不过 `br-lan` 的 root qdisc**：把 HTB 绑在 `br-lan` 上完全不生效
   （class 计数只有 2 个包，实测仍跑 5.3 Gbps），必须绑到桥成员端口。
4. **`ifb` 重注入**：本环境（6.18.58 + vmxnet3）下 `mirred ingress redirect` 到 ifb 后
   报文能进 ifb（rx 计数增长）但不再转发，等同断网。已放弃 ifb 路线。
5. **uplink 分类**：NAT 在 postrouting 改写源地址，WAN 出口看不到客户端 IP；
   在 LAN 口 ingress 用 `tc action skbedit mark` 打标（tc 层，offload 不绕过），
   WAN 出口 `tc filter fw` 分类可用——实测限 2 Mbit 得 1.9 Mbps。
6. **HTB 借带宽**：类直接挂在 qdisc 下时 `rate < ceil` 不会借用（实测被卡在 rate）；
   需要先建 root class（`classid X:1`），业务类挂到 `X:1` 下才会按 ceil 借用。
7. **BusyBox awk**：`"?"` 字面量会被当成三元运算符；`$1=="100"` 之类比较注意整数化；
   `tc -s class` 输出的 classid 要取第一个匹配（`parent 10:1` 也会匹配 `^[0-9]+:[0-9]+$`）。
