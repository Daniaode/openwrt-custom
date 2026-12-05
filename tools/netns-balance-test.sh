#!/bin/sh
# 双线测试台：在单 WAN 的机器上造两个「运营商」，验证聚合按连接分发、
# 成员故障剔除与恢复回切。跑完需执行 tools/netns-balance-teardown.sh 收尾。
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
# netns 双线测试台：验证聚合按连接分发 + 故障剔除/回切
LOG=/tmp/tb.out
RP_ORIG=$(cat /proc/sys/net/ipv4/conf/all/rp_filter 2>/dev/null)
: > $LOG
say() { echo "$*" >> $LOG; }

cleanup() {
	for n in lan1 isp1 isp2 core; do ip netns del $n 2>/dev/null; done
	ip link del vw1 2>/dev/null; ip link del vw2 2>/dev/null
	ip link del vlan1 2>/dev/null
	ip route del default via 10.99.1.2 dev vw1 metric 900 2>/dev/null
	ip route del default via 10.99.2.2 dev vw2 metric 901 2>/dev/null
	nft delete table ip tb 2>/dev/null
	[ -n "$RP_ORIG" ] && sysctl -qw net.ipv4.conf.all.rp_filter=$RP_ORIG 2>/dev/null
	uci del_list firewall.@zone[0].device=vw1 2>/dev/null
	uci del_list firewall.@zone[0].device=vw2 2>/dev/null
	uci commit firewall
	/etc/init.d/firewall reload >/dev/null 2>&1
	uci -q delete multilink.w2; uci -q delete multilink.w3
	uci -q delete multilink.m_w2; uci -q delete multilink.m_w3
	uci -q delete multilink.m_w1
	uci commit multilink
}
cleanup

say "=== 1. build netns ==="
ip netns add core; ip netns add isp1; ip netns add isp2; ip netns add lan1
ip link add vw1 type veth peer name vi1; ip link set vi1 netns isp1
ip link add vw2 type veth peer name vi2; ip link set vi2 netns isp2
ip link add vlan1 type veth peer name vl1; ip link set vlan1 netns lan1
ip link add ic1 type veth peer name ci1; ip link set ci1 netns core; ip link set ic1 netns isp1
ip link add ic2 type veth peer name ci2; ip link set ci2 netns core; ip link set ic2 netns isp2

ip link set vw1 up; ip addr add 10.99.1.1/24 dev vw1
# 回程包从 vw1/vw2 进来，但它们的反向路由在 main 里指向 eth1；严格 rp_filter 会丢掉
sysctl -qw net.ipv4.conf.vw1.rp_filter=0 2>/dev/null
sysctl -qw net.ipv4.conf.all.rp_filter=0 2>/dev/null
ip link set vw2 up; ip addr add 10.99.2.1/24 dev vw2
sysctl -qw net.ipv4.conf.vw2.rp_filter=0 2>/dev/null
ip link set vl1 up; ip link set vl1 master br-lan
ip addr add 192.168.1.1/24 dev br-lan 2>/dev/null

ip netns exec isp1 ip link set lo up
ip netns exec isp1 ip link set vi1 up; ip netns exec isp1 ip addr add 10.99.1.2/24 dev vi1
ip netns exec isp1 ip link set ic1 up; ip netns exec isp1 ip addr add 10.98.1.2/24 dev ic1
ip netns exec isp1 ip link set vi1 up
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

say "=== 2. connectivity per ISP ==="
say "isp1 ping core: $(ip netns exec isp1 ping -c1 -W2 10.98.1.1 2>&1 | tail -2 | head -1)"
say "isp2 ping core: $(ip netns exec isp2 ping -c1 -W2 10.98.2.1 2>&1 | tail -2 | head -1)"

# 高 metric 默认路由：只为让 wm_gw4 能读到网关，真实默认路由 metric 更低，不会被选中
ip route add default via 10.99.1.2 dev vw1 metric 900
ip route add default via 10.99.2.2 dev vw2 metric 901

say "=== 3. wanmgr config for two veth WANs ==="
uci set multilink.w2=wan
uci set multilink.w2.label=vw1
uci set multilink.w2.device=vw1
uci set multilink.w2.enabled=1
uci set multilink.w2.v4=1
uci set multilink.w2.v6=0
uci set multilink.w2.arp=0
uci add_list multilink.w2.probe4=ping:10.98.1.1
uci set multilink.w3=wan
uci set multilink.w3.label=vw2
uci set multilink.w3.device=vw2
uci set multilink.w3.enabled=1
uci set multilink.w3.v4=1
uci set multilink.w3.v6=0
uci set multilink.w3.arp=0
uci add_list multilink.w3.probe4=ping:10.98.2.1
uci commit multilink
say "gateway read for vw1: $(ip -4 route show default dev vw1)"

say "=== 4. nft counters + masq ==="
nft add table ip tb
nft add chain ip tb f '{ type filter hook forward priority 0; }'
nft add rule ip tb f oifname vw1 ct state new counter
nft add rule ip tb f oifname vw2 ct state new counter
uci add_list firewall.@zone[0].device=vw1
uci add_list firewall.@zone[0].device=vw2
uci commit firewall
/etc/init.d/firewall reload >/dev/null 2>&1
sleep 2
nft list table ip tb >> $LOG 2>&1

say "=== 5. enable balancing 2:1 ==="
uci set multilink.m_w2=member
uci set multilink.m_w2.wan=w2
uci set multilink.m_w2.weight=2
uci set multilink.m_w2.enabled=1
uci set multilink.m_w3=member
uci set multilink.m_w3.wan=w3
uci set multilink.m_w3.weight=1
uci set multilink.m_w3.enabled=1
uci commit multilink
/etc/init.d/wanmgr restart >/dev/null 2>&1
n=0
while [ $n -lt 20 ]; do
	ip -4 rule show | grep -q "lookup 100" && break
	sleep 2; n=$((n+1))
done
sleep 3
say "--- table 100:"
ip -4 route show table 100 >> $LOG 2>&1
say "--- rules:"
ip -4 rule show >> $LOG 2>&1

say "=== 6. 60 并发连接，看分发 ==="
say "single request http_code: $(ip netns exec lan1 curl -s -o /dev/null -w '%{http_code}' -m 5 http://10.98.1.1:8080/index.html)"
nft reset counters table ip tb >/dev/null 2>&1
pids=""
i=0
while [ $i -lt 60 ]; do
	ip netns exec lan1 curl -s -o /dev/null -m 5 http://10.98.1.1:8080/index.html &
	pids="$pids $!"
	i=$((i+1))
done
wait $pids
sleep 1
say "--- counters:"
nft list table ip tb >> $LOG 2>&1

say "=== 7. 断掉 vw2，等 20s，再打 60 条 ==="
ip link set vw2 down
sleep 20
nft reset counters table ip tb >/dev/null 2>&1
pids=""
i=0
while [ $i -lt 60 ]; do
	ip netns exec lan1 curl -s -o /dev/null -m 5 http://10.98.1.1:8080/index.html &
	pids="$pids $!"
	i=$((i+1))
done
wait $pids
sleep 1
say "--- table 100 after failure:"; ip -4 route show table 100 >> $LOG 2>&1
say "--- counters after failure:"; nft list table ip tb >> $LOG 2>&1

say "=== 8. 恢复 vw2，等 30s，再打 60 条 ==="
ip link set vw2 up
sleep 2
ip route add default via 10.99.2.2 dev vw2 metric 901 2>/dev/null
sleep 30
nft reset counters table ip tb >/dev/null 2>&1
pids=""
i=0
while [ $i -lt 60 ]; do
	ip netns exec lan1 curl -s -o /dev/null -m 5 http://10.98.1.1:8080/index.html &
	pids="$pids $!"
	i=$((i+1))
done
wait $pids
sleep 1
say "--- table 100 after recovery:"; ip -4 route show table 100 >> $LOG 2>&1
say "--- counters after recovery:"; nft list table ip tb >> $LOG 2>&1

say "=== 9. 主表完整性 ==="
ip -4 route show table main >> $LOG 2>&1
say "=== END ==="
