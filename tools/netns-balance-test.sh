#!/bin/sh
# 双线测试台：在单 WAN 的机器上造两个「运营商」，验证聚合按连接分发、
# 成员故障剔除与恢复回切。自检通过返回 0，任何一项不达标返回 1。
#
#   sh netns-balance-test.sh          # 跑完自动收尾
#   LOG=/tmp/xx.out sh ...            # 换日志路径
#
# 造出来的拓扑：
#
#   lan1(192.168.1.50) --- br-lan --- 路由器 --- vw1(10.99.1.1) --- isp1(10.99.1.2)
#                                          \--- vw2(10.99.2.1) --- isp2(10.99.2.2)
#                                                                  |          |
#                                                            ic1 10.98.1.2  ic2 10.98.2.2
#                                                                  +----+-----+
#                                                                       |
#                                                              core 10.98.1.1:8080
#
# 四个必须踩过才知道的坑（本脚本已处理）：
#
# 1. rp_filter 的有效值是 max(all, iface)，只把 vw1/vw2 设成 0 没用，必须同时
#    改 net.ipv4.conf.all.rp_filter，否则回程包按 main 表反查（指向 eth1）被丢。
# 2. wm_gw4 用 `ip route show default dev <dev>` 取网关，只读 main 表。所以给
#    vw1/vw2 各加一条高 metric 默认路由让它能读到；metric 更高，真实默认路由
#    仍然优先，不影响本机上网。
# 3. fw4 会因为 vw1/vw2 不属于任何 zone 而丢弃 br-lan → vw1 的转发。测试期间把
#    两个 veth 加进 lan zone，不要在 fw4 上开口子。
# 4. 接口 down 再 up 之后内核不会恢复手工加的静态路由，回切测试前要补回来，
#    否则会被误判成「聚合没恢复」。
#
# 计分方式：nft 在 forward 钩子上按 ct state new 计数，只统计握手前的包
# （SYN 及其重传），不统计已建立连接的后续流量，所以比值反映的是新连接的分发。
# 用 `nft list table ip tb` 看 packets 计数；断线阶段 vw2 计数不动即为剔除成功。
#
# 安全闸：脚本会临时删除 multilink 的 w2/w3 与全部 member、并改 firewall zone。
# 机器上已有真实多链路配置时拒绝运行，需 FORCE=1 显式覆盖。
set -u

LOG="${LOG:-/tmp/netns-balance.log}"
SAMPLES="${SAMPLES:-60}"
PASS=0
FAIL=0

ok()  { PASS=$((PASS+1)); echo "  PASS  $*" | tee -a "$LOG"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*" | tee -a "$LOG"; }
say() { echo "$*" >> "$LOG"; }
chk() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

RP_ORIG=$(cat /proc/sys/net/ipv4/conf/all/rp_filter 2>/dev/null)
MAIN_DEFAULT=$(ip -4 route show default | grep -v 'metric 90' | head -1)
: > "$LOG"

# --- 安全闸 ---------------------------------------------------------------
real_wans=$(uci -q show multilink 2>/dev/null | grep -c '=wan$')
real_member=$(uci -q show multilink 2>/dev/null | grep -c '=member$')
if [ "$real_wans" -gt 1 ] || [ "$real_member" -gt 0 ]; then
	if [ "${FORCE:-0}" != "1" ]; then
		echo "机器上已有 $real_wans 条 WAN / $real_member 个聚合成员，" >&2
		echo "本脚本会临时改写它们。确认可覆盖请加 FORCE=1。" >&2
		exit 1
	fi
fi

# --- 清理 -----------------------------------------------------------------
cleanup() {
	for n in lan1 isp1 isp2 core; do ip netns del "$n" 2>/dev/null; done
	ip link del vw1 2>/dev/null
	ip link del vw2 2>/dev/null
	ip link del vlan1 2>/dev/null
	ip route del default via 10.99.1.2 dev vw1 metric 900 2>/dev/null
	ip route del default via 10.99.2.2 dev vw2 metric 901 2>/dev/null
	nft delete table ip tb 2>/dev/null
	[ -n "$RP_ORIG" ] && sysctl -qw net.ipv4.conf.all.rp_filter="$RP_ORIG" 2>/dev/null
	uci -q del_list firewall.@zone[0].device=vw1
	uci -q del_list firewall.@zone[0].device=vw2
	uci -q commit firewall
	/etc/init.d/firewall reload >/dev/null 2>&1
	uci -q delete multilink.w2
	uci -q delete multilink.w3
	uci -q delete multilink.m_w2
	uci -q delete multilink.m_w3
	uci -q delete multilink.m_w1
	uci -q commit multilink
}

# 无论正常结束、失败还是被打断，都把机器还原成干净状态。
restore() {
	cleanup
	/etc/init.d/wanmgr restart >/dev/null 2>&1
}
trap 'restore' EXIT INT TERM

cleanup

# --- 计数器 ---------------------------------------------------------------
# nft 行形如: oifname "vw1" ct state new counter packets 59 bytes 3540
cnt() {
	nft list table ip tb 2>/dev/null | awk -v d="oifname \"$1\"" '
		index($0, d) && index($0, "counter") {
			for (i = 1; i < NF; i++) if ($i == "packets") { print $(i + 1); exit }
		}' | grep . || echo 0
}
# 取一次快照；后面用两次快照相减得到本阶段增量。
# 不用 `nft reset counters`：在这台机器的 nft 1.1.6 上它静默失败，计数不减，
# 会被误读成「上一阶段的流量属于这一阶段」。
snap() { C1=$(cnt vw1); C2=$(cnt vw2); }

# 打 N 条并发连接；$1 = 条数
burst() {
	pids=""
	i=0
	while [ "$i" -lt "$1" ]; do
		ip netns exec lan1 curl -s -o /dev/null -m 5 http://10.98.1.1:8080/index.html &
		pids="$pids $!"
		i=$((i + 1))
	done
	# shellcheck disable=SC2086
	wait $pids
	sleep 1
}

has_nh() { ip -4 route show table 100 2>/dev/null | grep -q "via $1 dev $2"; }

# 等 table 100 到达期望状态：$1=want（single|dual），超时 $2 秒。回显耗时秒数。
wait_state() {
	_want="$1"; _to="$2"; _n=0
	while [ "$_n" -lt "$_to" ]; do
		case "$_want" in
			single) has_nh 10.99.1.2 vw1 && ! has_nh 10.99.2.2 vw2 && { echo "$_n"; return 0; } ;;
			dual)   has_nh 10.99.1.2 vw1 && has_nh 10.99.2.2 vw2 && { echo "$_n"; return 0; } ;;
		esac
		sleep 1
		_n=$((_n + 1))
	done
	echo "$_n"
	return 1
}

# 2:1 时 vw1 应占 2/3。用「占比」而不是「比值」判定：vw2 的样本量小，
# 比值抖动大（实测 1.78 / 2.11 / 3.17 都是对的）。占比 0.53..0.85 既能把
# 1:1（0.50）和全走单边（1.00）判掉，又不会因几个包的重传误报。
SHARE_MIN=53
SHARE_MAX=85
share_ok() {
	_t=$(($1 + $2))
	[ "$_t" -gt 0 ] || return 1
	[ $(($1 * 100)) -ge $((SHARE_MIN * _t)) ] && [ $(($1 * 100)) -le $((SHARE_MAX * _t)) ]
}
share_of() {
	_t=$(($1 + $2))
	[ "$_t" -gt 0 ] && echo "$(($1 * 100 / _t))" || echo 0
}

# =========================================================================
echo "== 1. 建 netns 拓扑 ==" | tee -a "$LOG"
ip netns add core; ip netns add isp1; ip netns add isp2; ip netns add lan1
ip link add vw1 type veth peer name vi1; ip link set vi1 netns isp1
ip link add vw2 type veth peer name vi2; ip link set vi2 netns isp2
ip link add vlan1 type veth peer name vl1; ip link set vlan1 netns lan1
ip link add ic1 type veth peer name ci1; ip link set ci1 netns core; ip link set ic1 netns isp1
ip link add ic2 type veth peer name ci2; ip link set ci2 netns core; ip link set ic2 netns isp2

ip link set vw1 up; ip addr add 10.99.1.1/24 dev vw1
ip link set vw2 up; ip addr add 10.99.2.1/24 dev vw2
# 坑 1
sysctl -qw net.ipv4.conf.vw1.rp_filter=0 2>/dev/null
sysctl -qw net.ipv4.conf.vw2.rp_filter=0 2>/dev/null
sysctl -qw net.ipv4.conf.all.rp_filter=0 2>/dev/null
ip link set vl1 up; ip link set vl1 master br-lan
ip addr add 192.168.1.1/24 dev br-lan 2>/dev/null

ip netns exec isp1 ip link set lo up
ip netns exec isp1 ip link set vi1 up; ip netns exec isp1 ip addr add 10.99.1.2/24 dev vi1
ip netns exec isp1 ip link set ic1 up; ip netns exec isp1 ip addr add 10.98.1.2/24 dev ic1
ip netns exec isp1 ip route add 192.168.1.0/24 via 10.99.1.1
ip netns exec isp1 sysctl -qw net.ipv4.ip_forward=1
ip netns exec isp1 sysctl -qw net.ipv4.conf.all.rp_filter=0

ip netns exec isp2 ip link set lo up
ip netns exec isp2 ip link set vi2 up; ip netns exec isp2 ip addr add 10.99.2.2/24 dev vi2
ip netns exec isp2 ip link set ic2 up; ip netns exec isp2 ip addr add 10.98.2.2/24 dev ic2
ip netns exec isp2 ip route add 192.168.1.0/24 via 10.99.2.1
ip netns exec isp2 sysctl -qw net.ipv4.ip_forward=1
ip netns exec isp2 sysctl -qw net.ipv4.conf.all.rp_filter=0

ip netns exec core ip link set lo up
ip netns exec core ip link set ci1 up; ip netns exec core ip addr add 10.98.1.1/24 dev ci1
ip netns exec core ip link set ci2 up; ip netns exec core ip addr add 10.98.2.1/24 dev ci2
ip netns exec core ip route add 10.99.1.0/24 via 10.98.1.2
ip netns exec core ip route add 10.99.2.0/24 via 10.98.2.2
ip netns exec core ip route add 192.168.1.0/24 via 10.98.1.2
ip netns exec core ip route add 192.168.1.0/24 via 10.98.2.2 metric 100
ip netns exec core sysctl -qw net.ipv4.conf.all.rp_filter=0

ip netns exec lan1 ip link set lo up
ip netns exec lan1 ip link set vlan1 up; ip netns exec lan1 ip addr add 192.168.1.50/24 dev vlan1
ip netns exec lan1 ip route add default via 192.168.1.1
ip netns exec lan1 sysctl -qw net.ipv4.conf.all.rp_filter=0

mkdir -p /tmp/webroot; echo hello > /tmp/webroot/index.html
ip netns exec core /usr/sbin/uhttpd -f -p 10.98.1.1:8080 -h /tmp/webroot >/dev/null 2>&1 &
sleep 2

chk "两个 veth WAN 已建立" "[ -d /sys/class/net/vw1 ] && [ -d /sys/class/net/vw2 ]"
chk "isp1 能到 core" "ip netns exec isp1 ping -c1 -W2 10.98.1.1"
chk "isp2 能到 core" "ip netns exec isp2 ping -c1 -W2 10.98.2.1"

# 坑 2：高 metric 默认路由只为让 wm_gw4 读得到网关
ip route add default via 10.99.1.2 dev vw1 metric 900
ip route add default via 10.99.2.2 dev vw2 metric 901

say "=== 3. 两条 WAN + 2:1 聚合 ==="
for n in 2 3; do
	dev="vw$((n - 1))"
	uci set "multilink.w$n=wan"
	uci set "multilink.w$n.label=$dev"
	uci set "multilink.w$n.device=$dev"
	uci set "multilink.w$n.enabled=1"
	uci set "multilink.w$n.v4=1"
	uci set "multilink.w$n.v6=0"
	uci set "multilink.w$n.arp=0"
	uci add_list "multilink.w$n.probe4=ping:10.98.$((n - 1)).1"
done
uci set multilink.m_w2=member
uci set multilink.m_w2.wan=w2
uci set multilink.m_w2.weight=2
uci set multilink.m_w2.enabled=1
uci set multilink.m_w3=member
uci set multilink.m_w3.wan=w3
uci set multilink.m_w3.weight=1
uci set multilink.m_w3.enabled=1
uci commit multilink

# 坑 3：veth 不入 zone 会被 fw4 丢掉转发
uci add_list firewall.@zone[0].device=vw1
uci add_list firewall.@zone[0].device=vw2
uci commit firewall
/etc/init.d/firewall reload >/dev/null 2>&1
sleep 2

nft add table ip tb
nft add chain ip tb f '{ type filter hook forward priority 0; }'
nft add rule ip tb f oifname vw1 ct state new counter
nft add rule ip tb f oifname vw2 ct state new counter

/etc/init.d/wanmgr restart >/dev/null 2>&1
t=$(wait_state dual 40) || bad "40s 内未生成双 nexthop 聚合路由"
sleep 2
say "--- table 100:"; ip -4 route show table 100 >> "$LOG" 2>&1
say "--- rules:"; ip -4 rule show >> "$LOG" 2>&1

chk "聚合路由为双 nexthop" "has_nh 10.99.1.2 vw1 && has_nh 10.99.2.2 vw2"
chk "权重 2:1 已写入" "ip -4 route show table 100 | grep -q 'weight 2' && ip -4 route show table 100 | grep -q 'weight 1'"
chk "rule 950 按入接口分流" "ip -4 rule show | grep -q '950:.*iif br-lan lookup 100'"
chk "LAN 例外 prio 800 在" "ip -4 rule show | grep -q '800:.*lookup main'"

# =========================================================================
echo "== 4. 正常态：60 条并发，新连接应按 2:1 分到两条线 ==" | tee -a "$LOG"
# 刚 apply 完的第一次连接可能撞上规则重装，丢一两个包；这是瞬时的，
# 所以给 3 次机会并记录第几次通，连续失败才算问题。
i=1; code=000
while [ "$i" -le 3 ]; do
	code=$(ip netns exec lan1 curl -s -o /dev/null -w '%{http_code}' -m 5 http://10.98.1.1:8080/index.html)
	[ "$code" = 200 ] && break
	say "warmup attempt $i: http_code=$code"
	sleep 1
	i=$((i + 1))
done
[ "$code" = 200 ] && ok "单条请求 http_code 200（第 $i 次尝试）" || bad "单条请求连续 3 次失败，最后 http_code=$code"

snap; b1=$C1; b2=$C2
burst "$SAMPLES"
snap; c1=$((C1 - b1)); c2=$((C2 - b2))
say "baseline: vw1=$c1 vw2=$c2"
[ $((c1 + c2)) -ge 55 ] && ok "共 $((c1 + c2)) 个新连接包（样本 $SAMPLES）" || bad "只数到 $((c1 + c2)) 个新连接包，期望 ≥55"
[ "$c2" -gt 0 ] && ok "两条线都在用（vw2=$c2）" || bad "vw2 完全没流量"
if share_ok "$c1" "$c2"; then
	ok "分配 $c1:$c2，vw1 占 $(share_of "$c1" "$c2")%（2:1 期望 67%）"
else
	bad "分配 $c1:$c2，vw1 占 $(share_of "$c1" "$c2")%，不在 53..85%"
fi

# =========================================================================
echo "== 5. 故障剔除：断开 vw2 ==" | tee -a "$LOG"
ip link set vw2 down
# v27 起探测是自适应的：健康时 30 秒一次，一旦有链路报错立刻切回
# 10 秒一次，再按 fail_threshold=3 次确认，最坏 60 秒左右收敛。
t=$(wait_state single 100) && ok "${t}s 后收敛为单 nexthop" || bad "100s 内没剔除 vw2"
say "--- table 100 after failure:"; ip -4 route show table 100 >> "$LOG" 2>&1

snap; b1=$C1; b2=$C2
burst "$SAMPLES"
snap; f1=$((C1 - b1)); f2=$((C2 - b2))
say "failover: vw1=$f1 vw2=$f2"
[ "$f2" -le 3 ] && ok "vw2 上只剩 $f2 个新连接（已剔除）" || bad "vw2 仍有 $f2 个新连接，剔除失败"
[ "$f1" -ge 45 ] && ok "vw1 承接 $f1 个新连接" || bad "vw1 只承接 $f1 个新连接，期望 ≥45"

# =========================================================================
echo "== 6. 回切：恢复 vw2 ==" | tee -a "$LOG"
ip link set vw2 up
sleep 2
# 坑 4：接口 down/up 内核不恢复手工静态路由，少了它 wm_gw4 读不到网关
ip route add default via 10.99.2.2 dev vw2 metric 901 2>/dev/null

t=$(wait_state dual 100) && ok "${t}s 后恢复双 nexthop" || bad "100s 内没回切"
say "--- table 100 after recovery:"; ip -4 route show table 100 >> "$LOG" 2>&1

snap; b1=$C1; b2=$C2
burst "$SAMPLES"
snap; r1=$((C1 - b1)); r2=$((C2 - b2))
say "recovery: vw1=$r1 vw2=$r2"
[ "$r2" -ge 10 ] && ok "vw2 重新分到 $r2 个新连接" || bad "vw2 只分到 $r2 个新连接，回切失败"
if share_ok "$r1" "$r2"; then
	ok "回切后分配 $r1:$r2，vw1 占 $(share_of "$r1" "$r2")%"
else
	bad "回切后分配 $r1:$r2，vw1 占 $(share_of "$r1" "$r2")%，不在 53..85%"
fi

# =========================================================================
echo "== 7. 主路由表未被破坏 ==" | tee -a "$LOG"
say "--- main:"; ip -4 route show table main >> "$LOG" 2>&1
if [ -n "$MAIN_DEFAULT" ]; then
	chk "原默认路由仍在（$MAIN_DEFAULT）" "ip -4 route show table main | grep -Fq '$MAIN_DEFAULT'"
else
	bad "测试前没读到原默认路由，无法比对"
fi
chk "rule 32766/main 仍在" "ip -4 rule show | grep -q '32766:'"
chk "lib 0 内置策略表未被占用" "! ip -4 route show table 253 2>/dev/null | grep -q ."

echo ""
echo "== netns 聚合测试: PASS=$PASS FAIL=$FAIL ==" | tee -a "$LOG"
[ "$FAIL" -eq 0 ]
