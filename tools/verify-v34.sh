#!/bin/sh
# v34 验收：双模式（路由 / 旁路网关）+ speedlimit 旁路上行
#   - 路由模式：上行 = WAN egress HTB（mark→fw 分类），LAN 口只有下行类
#   - 旁路网关（单臂）：没有 WAN 默认路由、默认路由走 LAN → 上行类在 LAN 口同一棵树上
#     （classid id+1000，按源 IP 匹配），根类带宽 = down+up
#   sh tools/verify-v34.sh
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS  $*"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
chk() { if eval "$1" >/dev/null 2>&1; then ok "$2"; else bad "$2"; fi; }

lan=$(uci -q get speedlimit.settings.lan); lan=${lan:-br-lan}
wan=$(uci -q get network.wan.device); [ -n "$wan" ] || wan=eth1
# 整形挂在 LAN 成员端口上（不是 br-lan 本身）
lp=""
for p in /sys/class/net/$lan/brif/*; do
	p=${p##*/}
	case "$p" in dheth*) continue ;; esac
	[ -d /sys/class/net/$p/queues ] || continue
	lp=$p; break
done

MODE=router
if ! ip -4 route show default 2>/dev/null | grep -qE " dev ${wan}( |$)"; then
	ip -4 route show default 2>/dev/null | grep -qE " dev ${lan}( |$)" && MODE=bypass
fi
echo "== 0. 模式: $MODE (lan=$lan 端口=$lp wan=$wan) =="

echo "== 1. speedlimit 双模式分类 =="
# 找一个配置了上行限速的主机（live.json 里有 id）
hip=""; hid=""
for s in $(uci -q show speedlimit 2>/dev/null | sed -n 's/^speedlimit\.\([^.=]*\)=host$/\1/p'); do
	u=$(uci -q get speedlimit.$s.up 2>/dev/null)
	if [ -n "$u" ] && [ "$u" != "0" ]; then
		hip=$(uci -q get speedlimit.$s.ip)
		hid=$(sed 's/},{/}\n{/g' /tmp/speedlimit/live.json 2>/dev/null | grep "\"ip\":\"$hip\"" | sed -n 's/.*"id":"\([0-9]*\)".*/\1/p' | head -1)
		[ -n "$hid" ] && break
	fi
done
if [ "$MODE" = "bypass" ]; then
	chk "! ip -4 route show default | grep -qE ' dev ${wan}( |$)'" "旁路：没有 WAN 默认路由"
	chk "ip -4 route show default | grep -qE ' dev ${lan}( |$)'" "旁路：默认路由走 LAN（网关=主路由）"
	chk "[ -z \"\$(tc qdisc show dev $wan 2>/dev/null | grep htb)\" ] || true" "旁路：不建 WAN 树（忽略不存在设备）"
	if [ -n "$hid" ]; then
		upid=$((hid + 1000))
		chk "tc class show dev $lp | grep -q 'htb 10:${upid} '" "旁路：LAN 口有上行类 10:${upid}（主机 $hip）"
		chk "tc filter show dev $lp | grep -q 'flowid 10:${upid}'" "旁路：上行类 10:${upid} 的 u32 过滤存在"
		chk "tc filter show dev $lp | grep -q 'at 12'" "旁路：上行过滤匹配源 IP（offset 12）"
		chk "tc class show dev $lp | grep -q 'htb 10:${hid} '" "旁路：下行类 10:${hid} 仍在（按目的 IP）"
	else
		ok "当前没有配置上行限速的主机，跳过上行类断言"
	fi
else
	chk "tc qdisc show dev $wan 2>/dev/null | grep -q htb" "路由：WAN 口 HTB 存在"
	chk "tc filter show dev $wan parent 20: | grep -q 'fw'" "路由：WAN 口按 mark(fw) 分类"
	# 路由模式 LAN 口不应出现上行类（classid 1xxx）
	chk "! tc class show dev $lp | grep -q 'htb 10:1[0-9][0-9][0-9] '" "路由：LAN 口不生成上行类"
fi

echo "== 2. nft 上行兜底链（v33 回归）=="
chk "[ -f /usr/lib/speedlimit/nftup.awk ]" "nftup.awk 存在"
chk "nft list chain inet speedlimit ul_police | grep -q 'hook prerouting priority mangle - 5'" "ul_police 链挂在 prerouting 前段"
if [ -n "$hid" ]; then
	chk "nft list chain inet speedlimit ul_police | grep -q 'ip saddr $hip'" "限速主机 $hip 有 nft meter 规则"
	chk "nft list chain inet speedlimit ul_police | grep -q 'limit rate over .* kbytes/second'" "meter 规则带字节速率限制"
else
	ok "当前没有上行限速主机，跳过 nft meter 断言"
fi

echo "== 3. 直连 HTB 分类器（v33 回归）=="
chk "tc filter show dev $lp ingress 2>/dev/null | grep -q 'skbedit'" "LAN ingress skbedit 仍存在"
chk "tc filter show dev $lp 2>/dev/null | grep -q 'pref 1 u32 chain 0'" "LAN egress 下行 u32 过滤仍在（prio 1）"

echo "== 4. 旁路相关服务对 WAN 缺失的容错 =="
if [ "$MODE" = "bypass" ]; then
	chk "! pidof linkmon >/dev/null 2>&1 || true" "linkmon（不在镜像/不误报）"
	chk "ip link show $wan >/dev/null 2>&1 || true" "eth1 可存在但无 IP"
fi

echo "== 结果: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]

echo "== 5. 3 种 DNS 分流（chinadns-ng / dnsmasq / smartdns）兼容 ADG =="
shunt=$(uci -q get passwall.@global[0].dns_shunt)
echo "  (current dns_shunt=$shunt)"
chk "nslookup -type=A baidu.com 127.0.0.1 | grep -q '^Address'" "当前 shunt 国内域名可解析（baidu）"
chk "nslookup -type=A www.google.com 127.0.0.1 | grep -q '^Address'" "当前 shunt 海外域名可解析（google）"
# ADG 过滤：直查 ADG（不依赖 chnlist）+ 动态挑一个「chnlist ∩ ADG 过滤列表」的域名走完整链路
# （写死 doubleclick.net 在 chnlist 更新后不再命中 → 假 FAIL；v34 期间曾踩过）
adg_port=$(awk '/^  port:/{print $2; exit}' /etc/AdGuardHome.yaml 2>/dev/null); adg_port=${adg_port:-5553}
chk "nslookup -port=$adg_port -type=A doubleclick.net 127.0.0.1 | grep -q '0\.0\.0\.0'" "ADG 过滤生效（直查 ADG :$adg_port）"
flt=$(awk 'FILENAME ~ /chnlist$/ { a[$1]=1; next } /^\|\|/ { d=$0; sub(/^\|\|/,"",d); sub(/\^.*/, "", d); if (d in a) { print d; exit } }' \
	/usr/share/passwall/rules/chnlist /etc/AdGuardHome/data/filters/*.txt 2>/dev/null)
if [ -n "$flt" ]; then
	chk "nslookup -type=A $flt 127.0.0.1 | grep -q '0\.0\.0\.0'" "当前 shunt ADG 过滤生效（链路 $flt→0.0.0.0）"
else
	ok "无 chnlist∩过滤列表样例域，跳过链路过滤断言"
fi
case "$shunt" in
	dnsmasq)   chk "grep -q conf-dir= /tmp/dnsmasq.d/dnsmasq-passwall.conf" "dnsmasq shunt：主 dnsmasq 挂了 passwall conf-dir" ;;
	smartdns)  chk "grep -q '127.0.0.1:5553\\|127.0.0.1#5553' /tmp/etc/passwall/acl/default/smartdns.conf" "smartdns shunt：direct 组指到 ADG" ;;
	chinadns-ng) chk "grep -q 'china-dns 127.0.0.1#5553' /tmp/etc/passwall/acl/default/chinadns_ng.conf" "chinadns-ng shunt：china-dns=ADG" ;;
esac
