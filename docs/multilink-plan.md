# 多链路管理（multilink）重构规划

> 目标：用一套自研应用替代 mwan3 的复杂配置模型，四个页面覆盖
> WAN 识别与链路检测 / 策略路由 / 链路聚合 / 多线多拨。
> 全部以完整源文件进 `packages/`，不使用 patch。

---

## 0. 先说三条硬事实

### 0.1 「带宽叠加」的物理边界

单条 TCP 流**不能**跨两条不同公网链路叠加带宽。要让一个连接的包同时走两条线并在对端重组，
需要两端都支持 MP-TCP / MP-QUIC，或者运营商侧做链路聚合（家宽不可能）。

爱快、RouterOS、mwan3 的「多线负载」都是**按连接分发**（per-flow / per-connection）：

| 场景 | 效果 |
|---|---|
| 多线程下载（浏览器/aria2 8 线程） | 接近两条线之和 |
| 多客户端同时上网 | 总和接近两条线之和 |
| 单线程下载 / 单条 TCP 上传 | 仍受**单条线**上行或下行限制 |
| 单条 UDP 流（游戏、VoIP） | 固定一条线，不叠加 |

本方案实现的是**加权 ECMP 按流转发 + 每出口独立 SNAT + 故障成员自动剔除**，
效果对齐主流厂商。页面上会明确写这句限制，不制造「单线程翻倍」的预期。

如果要真正的单流叠加，唯一路径是 MP-TCP（需要服务端配合），列为后续可选，不进本版。

### 0.2 mwan3 不能简单删掉

第 4 页「多线多拨」保留原有功能，而原有功能是 `luci-app-syncdial`，它的依赖链是：

```
luci-app-syncdial → luci-app-mwan3 → mwan3
                  → 读 `mwan3 status` 判断拨号是否成功
                  → /root/bin/genwancfg 写 mwan3 interface 配置
```

所以 mwan3 包必须留在镜像里，且在多拨场景下要能运行。**共存规则**见 §2.3。

### 0.3 不用 patch

所有改动以完整文件形式放在 `packages/` 与 `overrides/`，由 `tools/sync-to-build.sh` 落到构建树。
mwan3 的上游文件一个都不改。

---

## 1. 组件划分

| 组件 | 语言 | 职责 |
|---|---|---|
| `wanmgr`（后端） | POSIX sh + `jq` | 读 UCI、跑探测、生成 nft/ip 规则、写状态 JSON |
| `/usr/lib/wanmgr/probe.sh` | sh | 单 WAN 单族探测，输出一行结果 |
| `/usr/lib/wanmgr/rules.sh` | sh | 由配置 + 状态生成 nft 规则与 ip rule/route |
| `/etc/init.d/wanmgr` | sh | procd 守护，10s 周期，netifd 事件触发即时重算 |
| `/var/run/wanmgr/state.json` | — | 每 WAN 每族状态，UI 轮询读取 |
| `luci-app-multilink` | JS (LuCI 2.x view) | 四个页面 + rpcd 接口 |

不引入 ucode 依赖：镜像里 `jq` 已有，sh + awk + jq 足够，也便于现场排查。

---

## 2. 规则分层与共存

### 2.1 标记位分工

| 使用者 | fwmark 掩码 | 说明 |
|---|---|---|
| mwan3 | `0x3F00`（`mmx_mask`） | 上游默认，不动 |
| wanmgr 策略路由 | `0x00040000` + 策略序号 | 与 mwan3 完全不重叠 |
| wanmgr 聚合 | 不标记，走独立路由表 | 靠 `ip rule` 优先级 |

### 2.2 ip rule / 路由表编号

| 优先级 | 规则 | 表 |
|---|---|---|
| 900–949 | `fwmark 0x40000/N lookup 100+N`（策略路由，N=策略序号） | 每策略一张 |
| 950 | `lookup 100`（聚合 ECMP 默认路由） | 100 |
| 951 | `lookup main`（兜底，主机自身/未匹配） | main |
| 1001+ | mwan3 自己的规则 | mwan3 自管 |

策略路由命中即终止，**不会**走到聚合；聚合只在没有策略命中时生效。
这就是「优先匹配策略路由」的实现方式，不靠配置顺序约定。

### 2.3 与 mwan3 共存（已作废）

原方案是让 mwan3 与 wanmgr 共存并隔离 mark / 优先级。实际实施时改为**直接把 mwan3
从镜像里移除**，理由见 §14.1：

- 「多拨场景需要 mwan3」这个前提不成立 —— syncdial 对 mwan3 的依赖只有写
  `/etc/config/mwan3` 和读状态显示两处，拨号本体（macvlan + PPPoE）与 mwan3 无关；
- 两套东西都要维护 `ip rule` / `ip route table`，共存意味着长期维护一张优先级对齐表，
  收益是零；
- 用户最早报的问题（升级后 mwan3 配置被 uci-defaults 无条件覆盖）只有移除才能根治。

所以当前固件里：策略（900+i）> 聚合（950）> main（32766），没有第三套规则参与。

---

## 3. IPv4 / IPv6：分开检测，合并展示

这是必须分开的，理由不是风格问题：

1. 一条链路可能只有 v4（家宽单栈）、只有 v6（部分校园网）、或双栈；
2. v6 的下一跳、探测目标、ECMP 成员与 v4 完全不同；
3. 混在一条规则里必然出现「v6 网关为空却生成 v6 ECMP」这类 bug。

**决策**

| 层 | 做法 |
|---|---|
| 探测 | 每 WAN 保存 `v4` / `v6` 两个独立探测列表，独立判定 |
| 状态 | `state.json` 里每 WAN 有 `v4`、`v6` 两个对象，各自 `status/latency/loss/since` |
| 展示 | 页面 1 每行一个**总灯** + 两枚小徽标（`v4 ●` `v6 ●`）；未配置的族显示灰点 |
| 总灯 | 已配置且已获地址的族里取**最差**；某族无地址 → 该族不计入 |
| 策略路由 | 一条策略只服务一个族（`family` 字段），不混配 |
| 聚合 | 每族一个独立 ECMP 组；没有 v6 网关的 WAN 自动排除出 v6 组 |

**ARP 检测的适用边界**：只有以太网型 WAN（DHCP / 静态 IP）才有 ARP。
PPPoE 是点对点，没有 ARP，选择 ARP 检测时自动降级为 ping 并在 UI 上说明。

---

## 4. 数据模型（`/etc/config/multilink`）

```uci
config globals 'globals'
	option enabled '1'
	option interval '5'        # 探测周期（秒）
	option timeout '2'         # 单次探测超时
	option loss_warn '20'      # 丢包率 > 20% → 橙
	option loss_fail '60'      # 丢包率 > 60% → 红
	option fail_threshold '3'  # 连续 3 次失败才判红（防抖）
	option recover_threshold '3'

config wan 'wan1'
	option label '电信 500M'
	option iface 'wan'             # netifd 逻辑接口名
	option device 'pppoe-wan'      # 实际设备（自动填入，可改）
	option primary '1'             # 是否是默认路由出口
	option enabled '1'
	option weight '1'              # 聚合权重 1-10
	option v4 '1'
	option v6 '1'
	option arp '0'                 # 是否用 ARP 探测网关
	list probe4 'ping:223.5.5.5'
	list probe4 'dns:www.qq.com'
	list probe6 'ping:2400:3200::1'
	list probe6 'dns:www.qq.com'

config policy 'p1'
	option name '公司走专线'
	option enabled '1'
	option order '10'              # 数字小优先
	option family 'ipv4'           # ipv4 | ipv6
	option src '192.168.8.0/24'    # 空 = 任意
	option dst_type 'ip'           # ip | domain | file
	option dst '1.2.3.0/24'        # dst_type=ip 时（可逗号分隔）
	option dst_file ''             # dst_type=file 时，/etc/multilink/lists/xxx
	list dst_domain 'example.com'
	option wan 'wan2'
	option nexthop ''              # 空 = 用该 WAN 的默认网关

config agg 'agg1'
	option enabled '1'
	option family 'ipv4'
	list wan 'wan1'
	list wan 'wan2'
	option mode 'weighted'         # weighted（按权重）| equal
```

---

## 5. 页面 1：WAN 识别与链路检测

### 5.1 布局

```
┌ WAN 接口 ──────────────────────────────────────────────┐
│ [＋ 添加 WAN]                                          │
│ □ 名称   接口/设备        默认  v4 ●  v6 ●   延迟  丢包 │
│ ☑ 电信   wan / pppoe-wan  是    ●    ●     12ms   0%   │
│ ☑ 联通   wanb / eth2      否    ●    ○     18ms   3%   │
└────────────────────────────────────────────────────────┘
```

- 默认**空列表**，不预置任何 WAN
- 添加弹窗：填接口名（下拉列出 netifd 接口 + 设备名，也可手输），自动带出 `device`、
  当前地址、是否有默认路由；`primary` 由「当前持有默认路由」自动勾选，可手动改

### 5.2 识别逻辑

1. `ubus call network.interface dump` 取全部逻辑接口
2. 排除 `br-lan`、`loopback`、`wan6`（v6 依附于同名 WAN）
3. 取 `l3_device` 作为 `device`；若为 `pppoe-xxx`，原始网口从 `/sys/class/net/*` 反查
4. 判断 `primary`：该接口的网关是否是 `ip route show default` 的默认网关
5. 用户确认后写入 UCI

### 5.3 链路检测弹窗

三个条件可任意组合，每个条件独立开关：

| 条件 | 实现 | 适用 |
|---|---|---|
| Ping | `ping -c 3 -W timeout -I device target` / `ping6` | 全部 |
| DNS | `nslookup -timeout=timeout domain <dns>`，绑定源地址 | 全部 |
| ARP | `arping -c 3 -w timeout -I device gateway` | 仅以太网型 |

保存后页面 1 每行出现实时状态，颜色规则：

- **绿**：所有启用的条件通过，丢包 < `loss_warn`
- **橙**：有丢包但未到 `loss_fail`，或部分条件失败
- **红**：连续 `fail_threshold` 次全部失败，或丢包 ≥ `loss_fail`

状态来自 `state.json`，UI 每 2s 拉取，不做页面内长轮询。

### 5.4 默认路由归属

- 有且仅有一个 `primary`；勾选新的会自动取消旧的
- `primary` 的 WAN 保持 netifd 默认路由不动
- 非 primary 的 WAN 由 wanmgr 写入独立表（`100+N`）并加 `ip rule`，
  **不碰 main 表**，避免和主路由打架
- 多 WAN 时页面顶部显示一条提示：「默认路由 = 电信（wan），其它 WAN 需通过策略或聚合使用」

---

## 6. 页面 2：策略路由

### 6.1 布局

```
┌ 策略路由 ──────────────────────────────────────────────┐
│ [＋ 添加策略]   顺序用小数字优先                        │
│ 序 名称        源            目的            出口  状态  │
│ 10 公司走专线 192.168.8.50  1.2.3.0/24      联通  ●绿  │
│ 20 视频走电信 192.168.8.0/24 domain:youku  电信  ●绿  │
└────────────────────────────────────────────────────────┘
```

- 默认空
- 「状态」列直接引用页面 1 的链路检测结果（同一份 `state.json`）

### 6.2 目的地址四种形态

| 形态 | 输入 | 存储 | 实现 |
|---|---|---|---|
| 单个 IP | `1.2.3.4` | `dst_type=ip` | nft `ip daddr` |
| 网段 | `1.2.3.0/24`，可逗号分隔多个 | 同上 | nft set |
| 域名 | `example.com`，可多个 | `list dst_domain` | dnsmasq `nftset` 动态填充 + 兜底定时解析 |
| 文件 | 上传或选 `/etc/multilink/lists/*.txt` | `dst_type=file` | 启动时载入 nft set，文件变更后重载 |

- 域名走 `dnsmasq` 的 `nftset=/example.com/4#inet#wanmgr#policy_p1_v4`，
  解析即入 set，无需轮询；另加 30 分钟兜底解析，防止 dnsmasq 重启丢 set
- 上传文件限制：≤ 512 KB、每行一个 IP/CIDR、去重后上限 20000 条

### 6.3 出口与下一跳

- 「出口」下拉直接引用页面 1 的 WAN（按 `family` 过滤：v4 策略只列有 v4 的 WAN）
- 「下一跳」可选：
  - 留空 → 用该 WAN 的默认网关
  - 手填 → 用于网关与接口不在同一广播域、或走固定下一跳的场景
- 选择 WAN 后实时显示该链路状态；红色链路在保存时提示「该出口当前不可用，是否仍保存」

### 6.4 v4 / v6

一条策略只服务一个族：

- v4 策略 → `nft` 里 `ip` 族匹配 + `ip rule` + IPv4 表
- v6 策略 → `nft` 里 `ip6` 族匹配 + `ip -6 rule` + IPv6 表
- 同一域名要同时走两族，需要建两条策略（UI 上加「复制为 IPv6」按钮，一键生成）

---

## 7. 页面 3：链路聚合

### 7.1 布局

```
┌ 链路聚合 ──────────────────────────────────────────────┐
│ [＋ 新建聚合组]                                        │
│ 组   协议  成员            权重      模式    状态       │
│ agg1 v4    电信(2) 联通(1) 2:1      加权    ● 2/2 在线 │
│ agg2 v6    电信(1)          1:1      加权    ● 1/1 在线 │
└────────────────────────────────────────────────────────┘
```

- 默认空
- 状态列引用页面 1：`● 2/2 在线` / `● 1/2 在线（联通断路，流量已转移）`
- 成员下拉只列页面 1 已添加且该族有地址的 WAN

### 7.2 实现

```
ip route add default \
  nexthop via <gw1> dev <dev1> weight <w1> \
  nexthop via <gw2> dev <dev2> weight <w2> table 100
ip rule add lookup 100 priority 950
```

配套：

| 项 | 规则 |
|---|---|
| SNAT | `oifname "pppoe-wan1" masquerade`，按出口选源地址（关键，否则回包被丢） |
| MSS | `oifname "pppoe-wan1" tcp option maxseg size set rt mtu`，逐口钳制 |
| conntrack | 成员故障时 `conntrack -D -s <该口地址>` 清掉旧流，迫使重新选路 |
| 回切 | 恢复后等 `recover_threshold` 次连续成功再回切，避免抖动 |

### 7.3 与策略路由的关系

`ip rule` 顺序保证：策略（900–949）→ 聚合（950）→ main（951）。
策略命中的流量带 fwmark，直接查自己的表，**永远不进 ECMP**。

### 7.4 双栈

- v4 组与 v6 组互相独立
- 某 WAN 没有 v6 地址 → 不进 v6 组，页面上该组显示「成员数少于 v4 组」的提示
- 全部成员都没有 v6 → v6 组不生成任何规则（不产生黑洞路由）

---

## 8. 页面 4：多线多拨

- 完全保留 `luci-app-syncdial` 现有页面与逻辑，不动它
- 本应用的新页面 1 会**自动发现** syncdial 生成的 `wanb*` 接口，可直接加入检测/策略/聚合
- 页面 4 顶部加一行说明：「多拨需 mwan3 运行；本页创建的多拨线路可在第 1 页加入检测」
- 若用户同时启用 mwan3 与聚合，页面 3 显示共存提示（见 §2.3）

---

## 9. nftables 结构

```
table inet wanmgr {
	set policy_p1_v4 { type ipv4_addr; flags interval; }
	set policy_p2_v6 { type ipv6_addr; flags interval; }
	set policy_p1_v4_dom { type ipv4_addr; flags interval; }

	chain mark {
		type filter hook prerouting priority mangle; policy accept;
		ip  saddr 192.168.8.50 ip daddr @policy_p1_v4 meta mark set 0x40001
		ip6 saddr 2408::/64   ip6 daddr @policy_p2_v6 meta mark set 0x40002
	}

	chain snat {
		type nat hook postrouting priority srcnat; policy accept;
		oifname "pppoe-wan1" masquerade
		oifname "pppoe-wan2" masquerade
	}

	chain mss {
		type filter hook forward priority mangle; policy accept;
		tcp flags syn tcp option maxseg size set rt mtu
	}
}
```

规则只由 `rules.sh` 生成，使用 `nft -f` 一次性原子替换整个表（先建临时表再 `nft delete table` + 载入，
或用 `nft -f` 的 `flush table` 语义），避免中间态。

---

## 10. 验收清单

### 10.1 功能

| # | 项 | 判定 |
|---|---|---|
| 1 | 页面 1 默认空 | 首次打开无任何 WAN 行 |
| 2 | 自动识别 | 添加弹窗能列出 `wan/wanb` 与对应 `pppoe-*`/`eth*` |
| 3 | 三种探测 | ping / dns / arp 各自单独启用有效 |
| 4 | 状态灯 | 断网 15s 内变红；恢复 15s 内变绿；人为 30% 丢包变橙 |
| 5 | v4/v6 分离 | 只配 v4 时 v6 显示灰点，不误判红 |
| 6 | PPPoE 选 ARP | 提示不支持并降级为 ping |
| 7 | 策略-IP | 源 192.168.8.50 走 wan2，`curl ifconfig.me` 返回 wan2 出口 IP |
| 8 | 策略-域名 | 指定域名走 wan1，解析结果进 nft set，实际出口正确 |
| 9 | 策略-文件 | 上传 100 条 CIDR，全部入 set，命中生效 |
| 10 | 策略优先级 | order 小的先命中；策略流量不进 ECMP |
| 11 | 聚合分发 | 20 条并发 TCP，按权重 2:1 分流（误差 < 15%） |
| 12 | 聚合故障 | down 掉 wan2，20s 内新连接全部走 wan1，存量流被清理 |
| 13 | 聚合回切 | wan2 恢复，30s 后新连接重新按 2:1 分发 |
| 14 | 双栈 | v6 组只用有 v6 的成员，无 v6 成员时不生成规则 |
| 15 | 共存 | ~~mwan3 启用时页面提示~~ 已作废：mwan3 不再进镜像，无共存场景 |
| 16 | 多拨 | syncdial 建的 wanb 出现在页面 1 可添加 |

### 10.2 测试台（VM 内，不依赖真实双线）

VM 只有一条 WAN，用 netns 造两个「运营商」：

```
ip netns add isp1 ; ip netns add isp2
ip link add veth1 type veth peer name veth1-isp ; ip link set veth1-isp netns isp1
...
# 在 netns 内起 NAT + 一个 http 服务，作为「外网」
```

- 用 `iperf3`（需编译进测试固件）或 `curl` 多线程拉文件验证分发比例
- 用 `ip link set veth2 down` 模拟断线，测故障切换时间
- 用 `tc qdisc netem loss 30%` 模拟丢包，测橙色阈值

### 10.3 回归

沿用 `tools/verify-v24.sh` 全部阶段，另加阶段 9「multilink」对应 10.1 的 16 项。

---

## 11. 分期

| 期 | 内容 | 交付 |
|---|---|---|
| P1 | 后端骨架 + 页面 1（识别、探测、状态灯） | 可编译，VM 实测探测与状态 |
| P2 | 页面 2 策略路由（ip/cidr/domain/file）+ 状态引用 | VM 实测出口 IP 与域名命中 |
| P3 | 页面 3 聚合（ECMP、SNAT、MSS、故障剔除/回切） | netns 双线实测分发与切换 |
| P4 | 页面 4 整合、共存检测、UI 打磨、验收脚本阶段 9 | 全量 16 项 + 回归全绿 |

每期独立编译、独立验证，不合并成大爆改。

---

## 12. 风险

| 风险 | 影响 | 对策 |
|---|---|---|
| 单流不叠加 | 用户预期落空 | 页面明示 + 发布说明写清 |
| PPPoE 源地址 | 回包被丢 | SNAT 按 `oifname`，不用 `masquerade` 全局 |
| 域名策略时效 | 首次解析前不生效 | dnsmasq nftset 即时填充 + 兜底解析 |
| mwan3 同开 | 规则互相覆盖 | mark 位与 rule 优先级硬隔离 |
| 只有一条真线 | 聚合无法真机验 | netns 模拟 + 物理机后续实测 |
| 频繁探测开销 | 多 WAN 时进程数上升 | 单进程循环内串行探测，不 per-WAN fork |

---

## 13. 实施记录

### 13.1 环境约束（实测踩到的坑）

| 约束 | 影响 | 处理 |
|---|---|---|
| 镜像里的 `jq` 编 译时**没有 ONIGURUMA** | `test()` / `match()` / `sub()` 全部不可用，直接报错 | 全部改用字符串切片与比较：`(.addr[0:5] != "fe80:")`、`(.iface[-1:] == "6")` |
| `busybox ping` 的 `-i` 只收整数 | `-i 0.3` 报 `invalid number` | 固定 `-c 3 -i 1` |
| rpcd 的 `call` 必须输出 **JSON 对象** | 返回裸数组时 `ubus call` 报 `Invalid argument` | 统一包一层 `{"candidates":[...]}` |
| 自定义包放在 `package/custom/` 后，任何 `.config` 改动会触发依赖重编（jq / luci-base） | 迭代一次十几分钟 | 迭代期用 ipk 热装验证，最后再整体出镜像 |

### 13.2 已确认的设计变更

- **mwan3 从镜像中移除**，`luci-app-syncdial` 一并由本应用接管（第 4 页 Fork 其
  macvlan + PPPoE 逻辑，去掉 `mwan3 status` 与 `mwan_cfg_*` 依赖）。
  这样 §2.3 的共存复杂度不再需要，规则层不需要给 mwan3 让位。
- 聚合确认按**连接**分发（用户已确认）。

### 13.3 P1 完成情况

- 后端 `wanmgr`：UCI 读写、netifd 接口发现、v4/v6 分族探测、去抖、状态 JSON
- 页面 1：添加 WAN（候选列表）、链路检测弹窗（ping / dns / arp + 单次测试）、
  实时状态灯（绿/橙/红/灰）、每 3 秒刷新
- VM 实测：探测 `ok 0% 15.9ms`；指向黑洞地址后按阈值转 `fail`；恢复后转回 `ok`；
  守护进程周期推进正常

---

## 14. P2/P3/P4 实施记录

### 14.1 结构变更：合并为单一模块

四个功能页收进同一个菜单 `网络 → 多链路`，作为四个子页：

| 页 | 路径 | 职责 |
|---|---|---|
| WAN 与链路检测 | `multilink/wan` | 接口发现、分族探测、状态灯 |
| 策略路由 | `multilink/policy` | 源/目的/域名 → 指定出口 |
| 链路聚合 | `multilink/balance` | 按连接分发、权重、故障剔除 |
| 多线多拨 | `multilink/dial` | macvlan + PPPoE 多会话 |

`luci-app-syncdial` 与 `mwan3` 从镜像移除，原 syncdial 的 macvlan + PPPoE 逻辑
并入 `wanmgr` 的 `dial.sh`。因此 §2.3 的 mwan3 共存隔离（mark 位、规则优先级
错开）不再需要。

### 14.2 路由实现

| 用途 | 表号 | 规则优先级 |
|---|---|---|
| 策略路由 v4 | 1000 + i | 900 + i |
| 策略路由 v6 | 1100 + i | 900 + i |
| 聚合 v4 | 100 | 950（`iif <lan>`） |
| 聚合 v6 | 106 | 950 |
| LAN 例外 | — | 800 + i，`to <lan cidr> lookup main` |

分发方式：`table 100` 放 multipath default，`net.ipv4.fib_multipath_hash_policy=1`
让内核按 **五元组** 哈希，即按连接分发。IPv6 的内核哈希策略不可调，仍按三层。

聚合规则用 `iif <lan 设备>` 而不是 catch-all，理由：路由器自身流量应留在
main 表，且 catch-all 会把「到 LAN 的包」也送进 WAN 表。

### 14.3 严重 bug：表号 253/254/255 是内核保留表

第一版策略表用了 `200 + i`（i = 0..59）。区间覆盖了 253/254/255，而这三个
是内核保留的 `default` / `main` / `local` 表。清理循环里的
`ip -4 route flush table 254` 等于 **清空 main 表**，255 清空 local 表，
结果整机 IPv4 路由全灭（`ping` 报 Network unreachable，IPv6 仍正常）。

定位过程：逐函数跑并比对 `ip -4 route | wc -l`，fail-fast 显示
`DROPPED after policy_clean`；再看 `/proc/net/route` 只剩表头，确认是真实清空。

修复：
1. 表号整体上移到 1000/1100 区间；
2. 所有 flush 统一走 `wm_flush_table`，拒绝表号 0、253、254、255 和 >4095，
   空变量也不会再拼出 `table` 空参；
3. 加 `wm_selfcheck_routes`：main 表丢了默认路由就请 netifd 重建。

### 14.4 其他实现要点

- **多拨幂等**：`wm_dial_apply` 先 `wm_dial_remove_generated` 再创建，重复应用
  不会产生重复的 firewall 成员或重复接口（第一版会，已修）。
- **多拨状态**：会话的 up 以 netifd 为准，不用设备存在性判断——PPPoE 未连上时
  macvlan 仍然存在，按设备判断会全部显示「在线」。
- **清理与成员**：删除 WAN 时同步删掉引用它的聚合成员；清空多拨时保留用户为
  vwan 配置的聚合成员（重新创建后同名，仍有效）。
- **域名规则**：nft 集合 + fwmark，优先于聚合规则；每 30 分钟重解析一次，
  由守护进程计时，不写 crontab。
- **防火墙**：有聚合成员或策略时才确保 wan zone 的 `masq` / `mtu_fix` 为 1，
  只开不关。

### 14.5 虚拟机验收（lede-openwrt，172.16.99.177）

| 项 | 方法 | 结果 |
|---|---|---|
| 接口发现 | `ubus call wanmgr candidates` | 正确列出 wan，标记默认路由 |
| 分族探测 | 黑洞目标 / 正常目标 | fail ↔ ok 按阈值切换 |
| 策略路由 | dst 1.1.1.1 → w2 | `ip route get 1.1.1.1` = mlvtest / table 1000 |
| 策略不影响其它 | `ip route get 8.8.8.8` | eth1 / main |
| 聚合 | w1:w2 = 2:1 | table 100 双 nexthop 带权重，`iif br-lan` 命中 |
| 策略优先于聚合 | 1.1.1.1 从 LAN 发起 | 仍走 table 1000（900 < 950） |
| 故障剔除 | 停掉成员 | 成员从 multipath 移除 |
| 多拨生成 | count=2 | mlv1/mlv2 + vwan1/vwan2，MAC 递增，firewall 去重 |
| 多拨幂等 | `dial_apply` 连跑两次 | 接口数仍为 2，firewall 无重复 |
| 清理 | dial_remove / policy_remove / 空聚合 | 规则、表、nft 全部回收，主表完好 |

**未验证**：真实 PPPoE 服务器下的多拨并发（VM 环境无 BRAS）；浏览器里的页面
交互（只验证了静态资源可达、JS 语法、接口返回）。

### 14.6 镜像改造：合并模块、移除 mwan3

四个功能页合到菜单 **网络 → 多链路** 一个模块下，`mwan3` / `luci-app-mwan3` /
`luci-app-syncdial` 从 `.config` 移除，`wanmgr` 接管全部四个能力。

删除的仓库文件（源码级，不是 override）：

| 文件 | 原因 |
|---|---|
| `packages/base-files-extra/91-mwan3-autoconf` | 只为 mwan3 存在 |
| `packages/base-files-extra/97-mwan3-single` | 无条件整文件覆盖 `/etc/config/mwan3`，就是「升级丢配置」的元凶 |
| `overrides/mwan3/etc/init.d/mwan3` | 与上游逐字节相同，无效 override |
| `overrides/91-mwan3-autoconf`、`overrides/base-files/91-mwan3-autoconf` | 同上，三份内容重复 |

`overrides/apply.sh` 里对应的 copy 段一并删除。

`tools/install-packages.sh` 原来只往构建树里拷 uci-defaults，不删旧的 ——
仓库里删掉的脚本仍会随固件下发。新增 prune 逻辑，用 `.repo-manifest` 记录
本仓库上次装了哪些脚本，**只删清单内且仓库已不存在的**。

> 第一版 prune 匹配了目录下所有 `[0-9][0-9]-*`，把上游 base-files 的
> `50-root-passwd`（设 root 密码）也删了。改成清单匹配后不会再有这种误伤；
> 被误删的文件已从打包产物还原并复查（510 字节，内容一致）。

`wanmgr/Makefile` 补装 `/etc/sysctl.d/99-multilink.conf`（`fib_multipath_hash_policy=1`）。
之前漏了，运行时守护进程每轮会自己写这个值，所以功能不受影响，但重启后守护进程
没起来就会退回三层哈希。

### 14.7 整机验收（升级后的 lede-openwrt，172.16.99.178）

用 `sysupgrade -v` 直接升级（不加 `-n`，保留配置），不是换盘。

| 项 | 结果 |
|---|---|
| 镜像 sha256 校验 | 与构建产物一致 `a2ac4de4…` |
| 版本串 | `r8201-0185dc581`，与 `version.buildinfo` 一致 |
| 包清单 | 573 包；wanmgr / luci-app-multilink 在，mwan3 / luci-app-mwan3 / luci-app-syncdial 不在 |
| 根目录 | `/etc/init.d/mwan3`、mwan3 菜单 JSON 不存在；`/etc/uci-defaults` 无 mwan3 脚本 |
| opkg 数据库 | `status` 573 条 `Package:` 记录（完整） |
| 守护进程 | 主进程 + 子进程在跑，`S95wanmgr` 已注册，`state.json` 时间戳持续递增 |
| rpcd | `ubus call wanmgr status` 返回分族状态 JSON（v4 ok / v6 none） |
| 静态资源 | 四个页面 JS 经 uhttpd 返回 8725 / 5567 / 4580 / 6340 字节 |
| 策略路由 | dst 1.1.1.1 → 规则 `900: to 1.1.1.1 lookup 1000`，表 1000 有默认路由，`ip route get` 命中 table 1000；8.8.8.8 仍走 main |
| 清理 | 删规则后 900 规则与表 1000 全部回收，main 表三条不变 |
| 配置保留 | 升级后 `/etc/config/multilink` 保留（w1 + probe4） |

遗留：`/etc/config/mwan3` 作为孤儿文件被 sysupgrade 保留下来（配置保留机制不删文件），
没有程序读它，不影响运行。

**未验证**：真实 PPPoE BRAS 下的多拨并发；浏览器内的页面交互。

### 14.8 双线测试台实测（netns，聚合分发 / 故障 / 回切）

单 WAN 的 VM 上用 netns 造两个「运营商」（拓扑见 `tools/netns-balance-test.sh`
文件头注释）。四个坑都实际踩过，已写进脚本注释：

| 坑 | 现象 | 处理 |
|---|---|---|
| `rp_filter` 有效值 = max(all, iface) | 只改 vw1/vw2 无效，回程包按 main 表反查指向 eth1 被丢，SYN 发得出去收不回来 | 同时改 `net.ipv4.conf.all.rp_filter` |
| `wm_gw4` 只读 main 表 | veth WAN 没有默认路由 → 读不到网关 → 聚合成员被跳过 | 加高 metric 默认路由（metric 900/901，真实默认 metric 0 仍优先） |
| fw4 不认未入 zone 的设备 | br-lan → vw1 被 forward 策略丢弃 | 测试期把两个 veth 加进 lan zone，不在 fw4 上开口子 |
| 接口 down/up 后静态路由不恢复 | 回切阶段看起来「聚合没恢复」，其实是网关读不到 | 恢复 link 后补回 metric 路由 |

**实测数据**（60 条并发 curl，nft 在 forward 钩子按 `ct state new` 计数，
即只统计握手前的包，反映新连接的分发）：

| 阶段 | vw1 | vw2 | 结论 |
|---|---|---|---|
| 正常，权重 2:1 | 59 | 28 | 2.11 : 1 ✓ |
| 断开 vw2，等 20s | 119（+60） | 28（+0） | 新连接全部走 vw1，配置面同时收敛为单 nexthop ✓ |
| 恢复 vw2，等 30s | 176（+57） | 60（+32） | multipath 恢复，1.78 : 1 ✓ |

单条请求 `http_code: 200`，说明整条 LAN → 聚合 → 运营商 → 回程链路通。

测试后已按 `tools/netns-balance-teardown.sh` 收尾：netns / veth / nft 表全部清除，
zone 成员移除，`rp_filter` 恢复 1，主路由表 3 条不变，`multilink` 只剩 w1。

**仍未覆盖**：真实 PPPoE BRAS 下的多拨并发；浏览器内的页面交互（弹窗、表单提交）。

### 14.9 一键验收（tools/verify-multilink.sh）

设备侧脚本，刷完机直接在机器上跑，不再依赖人肉敲命令：

```
sh verify-multilink.sh            # 全部五个阶段
sh verify-multilink.sh policy     # 单跑某个阶段
NETNS=/tmp/netns-balance-test.sh sh verify-multilink.sh balance
```

| 阶段 | 检查内容 | 通过标准 |
|---|---|---|
| `pkg` | wanmgr / luci-app-multilink 及 7 个运行时依赖在；mwan3、luci-app-mwan3、luci-app-syncdial 不在；init.d、菜单 JSON、uci-defaults 无残留 | 全中 |
| `svc` | 守护进程、rc.d 注册、state.json 连续两次 `ts` 递增、`ubus call wanmgr status` 返回分族 JSON | 全中 |
| `web` | 四个 js 各 >1 KB 可取、菜单 JSON 含四子页并挂在 `admin/network/multilink`、rpc 方法可列举 | 全中 |
| `policy` | 保存 → 自动下发 → 出口比对 → 删除 → 回收，前后主表条数不减少 | 全中 |
| `balance` | 调 `tools/netns-balance-test.sh` | 测试台 rc=0 |

**policy 阶段的三个教训**（都写进脚本注释了）：

1. `policy_save` 只写 uci，真正下发由守护进程在**下一周期（≤5s）**完成，页面靠 5s 轮询
   刷新生效状态。所以保存后必须等规则出现，不能立刻断言 —— 这就是 §10.2 里「commit 后
   规则没即时生效」的成因，不是 bug。
2. `ubus call` 的输出是带缩进的 JSON（`"ok": true`，冒号后有一个空格），写
   `grep '"ok":true'` 会永远匹不上。用 `'"ok": *true'`。
3. `ip route get` 不打印命中了哪张表，只能比对下一跳是否等于 `table N` 里的出口。

**balance 阶段的两个教训**：

1. `nft reset counters` 在设备上的 nft 1.1.6 里**静默失败**，计数不减，看起来像「剔除失败」。
   改成两次快照相减，稳态数据立刻正确。
2. 2:1 用「占比」而不是「比值」判定。vw2 样本量小，比值抖动 1.78 / 2.11 / 3.17 都正常，
   占比稳定在 62–77%；1:1 是 50%、单边是 100%，用 53–85% 能干净地把两种情况判掉。
3. 刚 apply 完的第一次连接可能碰上规则重装丢包（实测偶发 `http_code 000`），给 3 次机会
   并记录第几次通过，连续失败才算问题。

**整机实跑**（lede-openwrt，升级后配置保留的机器）：

```
== 阶段 all: PASS=44 FAIL=0 ==
```

其中 policy 阶段 `1s` 自动下发、主表 3→3 条不变；balance 阶段剔除 `14s`、回切 `6s`、
正常态 `56:34`（vw1 占 62%）。跑完自动收尾，复查：netns 0 个、veth 0 个、nft 表已删、
规则只剩 0/32766/32767、`table 100`/`1000` 皆空、主表 3 条、`rp_filter` 回 1、
zone 设备清空、`multilink` 只剩 `w1`、守护进程在跑。

