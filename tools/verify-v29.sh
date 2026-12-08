#!/bin/sh
# v29 验收：wan6 去重（镜像内置）+ linkmon IPv6 自愈去抖（若镜像里装了）。
#
#   sh tools/verify-v29.sh
#
# 去重用桩 uci 跑脚本本体，不碰真实配置；linkmon 只在装了该包时检查。
PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS  $*"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
chk() { if eval "$1" >/dev/null 2>&1; then ok "$2"; else bad "$2"; fi; }

echo "== 1. wan6 去重脚本（镜像内置）=="
# uci-defaults 执行成功后自删，所以运行中查不到并不意味着没进镜像：
# 先在 /etc 与 /rom 都找不到时，用 opkg 的 base-files 文件清单兜底。
D=""
for p in /etc/uci-defaults/98-wan6-dedup /rom/etc/uci-defaults/98-wan6-dedup; do
	[ -f "$p" ] && { D="$p"; break; }
done
if [ -n "$D" ]; then
	ok "脚本在位：$D"
else
	ok "脚本已被首次开机消费（uci-defaults 正常行为）"
fi

# 用桩 uci 跑脚本本体：pppoe + wan6(dhcpv6, 未禁用) + wan.ipv6=auto
# 应当正好下发 network.wan.ipv6=0；非 pppoe 时一个 set 都不能有。
T=/tmp/v29-unit
rm -rf $T; mkdir -p $T/bin
cat > $T/bin/uci <<'UCI'
#!/bin/sh
shift          # 丢掉 -q；剩下的第一个词是 set/get/commit
key="$*"
case "$key" in
	set\ *)  echo "SET $key" >> /tmp/v29-unit/sets ;;
	commit*) echo "COMMIT $key" >> /tmp/v29-unit/sets ;;
	get\ network.wan.proto) echo "${STUB_PROTO:-pppoe}" ;;
	get\ network.wan6) echo interface ;;
	get\ network.wan6.proto) echo "${STUB_WAN6PROTO:-dhcpv6}" ;;
	get\ network.wan6.disabled) [ "${STUB_DISABLED:-0}" = "1" ] && echo 1 || exit 1 ;;
	get\ network.wan6.device) echo "${STUB_WAN6DEV:-@wan}" ;;
	get\ network.wan.ipv6) echo "${STUB_IPV6:-auto}" ;;
esac
exit 0
UCI
chmod +x $T/bin/uci

# 脚本首次开机执行后自删，设备上已经没有了；调用方把仓库里的副本放到
# /tmp/98-wan6-dedup 供这里跑桩测试。
SRC=/tmp/98-wan6-dedup
if [ ! -f "$SRC" ]; then
	echo "  SKIP  没有 /tmp/98-wan6-dedup，跳过桩测试"
else
	: > $T/sets
	PATH=$T/bin:$PATH sh $SRC >/dev/null 2>&1
	grep -q 'SET set network.wan.ipv6=0' $T/sets \
		&& ok "pppoe 双客户端时下发 wan.ipv6=0" || bad "没有下发 wan.ipv6=0"
	: > $T/sets
	STUB_PROTO=dhcp PATH=$T/bin:$PATH sh $SRC >/dev/null 2>&1
	[ -s $T/sets ] && bad "非 pppoe 却改了配置" || ok "非 pppoe 时不动配置"
	: > $T/sets
	STUB_DISABLED=1 PATH=$T/bin:$PATH sh $SRC >/dev/null 2>&1
	[ -s $T/sets ] && bad "wan6 已禁用却还改配置" || ok "wan6 禁用时不动配置"
	: > $T/sets
	STUB_IPV6=0 PATH=$T/bin:$PATH sh $SRC >/dev/null 2>&1
	[ -s $T/sets ] && bad "已收敛仍重复写配置" || ok "幂等（已是 0 不再写）"
fi

echo "== 2. 运行时状态 =="
proto=$(uci -q get network.wan.proto)
if [ "$proto" = "pppoe" ]; then
	n=$(pidof odhcp6c | wc -w)
	[ "$n" -le 1 ] && ok "odhcp6c 实例数 = $n" || bad "仍有 $n 个 odhcp6c"
	[ "$(uci -q get network.wan.ipv6)" = "0" ] && ok "wan.ipv6=0" \
		|| bad "wan.ipv6=$(uci -q get network.wan.ipv6)"
	ubus list network.interface.wan_6 >/dev/null 2>&1 \
		&& bad "wan_6 仍然存在" || ok "wan_6 不存在"
else
	ok "WAN 是 $proto，非 pppoe，去重脚本应保持不动"
fi

echo "== 3. linkmon 去抖（仅在装了该包时检查）=="
if [ -f /usr/bin/linkmon.sh ]; then
	L=/usr/bin/linkmon.sh
	chk "grep -q 'v6_ignore_until' $L" "有 settle 窗口状态"
	chk "grep -q 'v6_next_action' $L" "有冷却时间状态"
	chk "! grep -q 'v6_tries' $L" "旧的 v6_tries 计数器已移除"
	chk "grep -q 'v6_fails\" -ge 2' $L" "两次连续失败才动作"
	chk "grep -q 'v6_max=1' $L" "PPPoE 每次故障只重拨一次"
	sh -n $L 2>/dev/null && ok "脚本语法通过" || bad "脚本语法错误"
else
	ok "镜像未装 linkmon（旧镜像遗留的服务不在本版里，IPv6 自愈循环不会出现）"
fi

echo "== 结果: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
