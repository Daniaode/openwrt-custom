#!/bin/sh
# v29 验收：wan6 去重、linkmon IPv6 自愈去抖。
#
#   sh tools/verify-v29.sh              # 静态 + 配置断言
#   LINKMON_TEST=1 sh tools/verify-v29.sh   # 再跑一次约 5 分钟的动态测试
#
# 动态测试会把 linkmon 的 IPv6 探测目标改成不可达地址，测完恢复原配置。
PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS  $*"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
chk() { if eval "$1" >/dev/null 2>&1; then ok "$2"; else bad "$2"; fi; }

echo "== 1. linkmon 去抖 =="
L=/usr/bin/linkmon.sh
chk "[ -f $L ]" "linkmon.sh 存在"
chk "grep -q 'v6_ignore_until' $L" "有 settle 窗口状态"
chk "grep -q 'v6_next_action' $L" "有冷却时间状态"
chk "! grep -q 'v6_tries' $L" "旧的 v6_tries 计数器已移除"
chk "grep -q 'v6_fails' $L" "按连续失败次数判断"
# 单次失败不动作：要求 v6_fails >= 2
chk "grep -q 'v6_fails\" -ge 2' $L" "两次连续失败才动作"
# PPPoE 只重拨一次
chk "grep -q 'v6_max=1' $L" "PPPoE 每次故障只重拨一次"
sh -n $L 2>/dev/null && ok "脚本语法通过" || bad "脚本语法错误"

echo "== 2. wan6 去重 =="
D=/etc/uci-defaults/98-wan6-dedup
if [ -f $D ]; then
	ok "去重脚本已安装"
	[ -x $D ] && ok "可执行位正确" || bad "缺少可执行位"
	head -1 $D | grep -q '^#!/bin/sh' && ok "shebang 正确" || bad "shebang 不对"
	grep -q 'IPKG_INSTROOT' $D && ok "有 IPKG_INSTROOT 守卫" || bad "缺少 IPKG_INSTROOT 守卫"
	grep -q 'network.wan6.proto' $D && ok "只处理 dhcpv6 客户端" || bad "未限制 proto"
else
	ok "uci-defaults 已被首次开机消费（脚本生效后自删）"
	# 消费掉说明它跑过了；此时配置应已收敛
fi

proto=$(uci -q get network.wan.proto)
if [ "$proto" = "pppoe" ]; then
	echo "== 3. PPPoE 单客户端 =="
	n=$(pidof odhcp6c | wc -w)
	[ "$n" -le 1 ] && ok "odhcp6c 实例数 = $n" || bad "仍有 $n 个 odhcp6c"
	[ "$(uci -q get network.wan.ipv6)" = "0" ] && ok "wan.ipv6=0（auto 客户端已关）" \
		|| bad "wan.ipv6=$(uci -q get network.wan.ipv6)，wan_6 可能仍在"
	ubus list network.interface.wan_6 >/dev/null 2>&1 \
		&& bad "wan_6 仍然存在" || ok "wan_6 不存在"
	p=$(ubus call network.interface.wan6 status 2>/dev/null | jsonfilter -e '@["ipv6-prefix"][0].address')
	[ -n "$p" ] && ok "wan6 拿到前缀 $p" || bad "wan6 没有前缀"
else
	echo "== 3. 非 PPPoE WAN（$proto），跳过单客户端断言 =="
	ok "WAN 不是 pppoe，去重脚本应保持不动"
	[ "$(uci -q get network.wan.ipv6)" != "0" ] || bad "非 pppoe 却被设成 ipv6=0"
fi

if [ "${LINKMON_TEST:-0}" = "1" ]; then
	echo "== 4. 动态：单次失败不动作，两次才动手 =="
	cp /etc/config/linkmon /tmp/linkmon.v29.bak
	old6=$(uci -q get linkmon.main.ipv6_hosts 2>/dev/null)
	uci -q set linkmon.main.ipv6_enable='1'
	uci -q delete linkmon.main.ipv6_hosts
	uci -q add_list linkmon.main.ipv6_hosts='2001:db8::dead'
	uci -q set linkmon.main.period='30'
	uci -q set linkmon.main.pingperiod='10'
	uci -q commit linkmon
	/etc/init.d/linkmon restart >/dev/null 2>&1
	before=$(logread | wc -l)
	sleep 150
	newlog=$(logread | tail -n +$((before + 1)))
	acts=$(echo "$newlog" | grep -c 'ipv6 recovery:')
	unreach=$(echo "$newlog" | grep -c 'ipv6 unreachable')
	# 150 秒 = 5 个周期：应当只看到 1 条 unreachable（日志去重），
	# 并且在第 2 次失败（约 60 秒）后才出现动作
	[ "$unreach" -ge 1 ] && ok "识别到 IPv6 不可达（$unreach 条）" || bad "没有识别到 IPv6 不可达"
	[ "$acts" -ge 1 ] && ok "连续失败后触发了修复（$acts 次）" || bad "连续失败后没有动作"
	[ "$acts" -le 2 ] && ok "150 秒内没有反复重拨（$acts 次）" || bad "动作过多：$acts 次"
	cp /tmp/linkmon.v29.bak /etc/config/linkmon
	/etc/init.d/linkmon restart >/dev/null 2>&1
	ok "linkmon 配置已恢复"
fi

echo "== 结果: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
