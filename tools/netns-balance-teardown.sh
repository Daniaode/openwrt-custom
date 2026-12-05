#!/bin/sh
# 收尾：删掉 tools/netns-balance-test.sh 造出来的 netns、veth、nft 表、
# firewall zone 成员、multilink 里的临时 WAN 与聚合成员，并把 rp_filter
# 恢复成 1、高 metric 默认路由清掉，最后重启 wanmgr 让它回到干净状态。
for n in lan1 isp1 isp2 core; do ip netns del $n 2>/dev/null; done
ip link del vw1 2>/dev/null
ip link del vw2 2>/dev/null
ip link del vlan1 2>/dev/null
nft delete table ip tb 2>/dev/null
ip route del default via 10.99.1.2 dev vw1 metric 900 2>/dev/null
ip route del default via 10.99.2.2 dev vw2 metric 901 2>/dev/null
uci del_list firewall.@zone[0].device=vw1 2>/dev/null
uci del_list firewall.@zone[0].device=vw2 2>/dev/null
uci commit firewall
/etc/init.d/firewall reload >/dev/null 2>&1
uci -q delete multilink.w2
uci -q delete multilink.w3
uci -q delete multilink.m_w2
uci -q delete multilink.m_w3
uci commit multilink
sysctl -qw net.ipv4.conf.all.rp_filter=1 2>/dev/null
/etc/init.d/wanmgr restart >/dev/null 2>&1
sleep 8
echo "--- netns:"; ip netns list
echo "--- veth left:"; ip -o link show 2>/dev/null | grep -cE "vw1|vw2|vlan1"
echo "--- nft tb:"; nft list table ip tb 2>&1 | head -2
echo "--- zone0 devices:"; uci get firewall.@zone[0].device 2>&1
echo "--- rp_filter:"; cat /proc/sys/net/ipv4/conf/all/rp_filter
echo "--- multilink:"; uci show multilink | grep -E "=wan|=member" | head -6
echo "--- table 100:"; ip -4 route show table 100
echo "--- rules:"; ip -4 rule show
echo "--- main:"; ip -4 route show table main
echo "--- state:"; head -c 200 /var/run/wanmgr/state.json; echo
echo "--- END"
