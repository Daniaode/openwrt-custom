#!/bin/sh
# 多拨结构测试：没有 BRAS 也能验证的那一半。
#
# 真正拨不通没关系——这里验的是「拨号前的全部环节」：
#   dial_save → 生成 netifd 的 macvlan 设备段 + pppoe 接口段 → netifd 真的把
#   macvlan 建出来 → pppd 真的被拉起 → 会话自动注册成 WAN → dial_clean 全回收。
#
# 用一对 veth 当上游：wd0 接 macvlan，wdp 保持 down，PADI 出去就丢，不会污染
# 真实的 eth1 上行，也不会让邻居交换机学到假 MAC。
#
#   sh dial-no-bras-test.sh          # 跑完自动收尾
#   FORCE=1 sh ...                   # 机器上已有真实多拨配置时强制覆盖
#   COUNT=2 V6=1                      # 会话数与是否带 v6
set -u

LOG="${LOG:-/tmp/dial-no-bras.log}"
COUNT="${COUNT:-2}"
V6="${V6:-1}"
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  PASS  $*" | tee -a "$LOG"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL  $*" | tee -a "$LOG"; }
say() { echo "$*" >> "$LOG"; }
chk() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

# 这台机器的 busybox grep 不支持 [p]pppd 这类括号表达式（对 "pppd" 也返回 0），
# 所以用 grep + grep -v grep 的老办法数进程。
pppd_count() { ps w 2>/dev/null | grep pppd | grep -v grep | wc -l; }

: > "$LOG"
MAIN_BEFORE=$(ip -4 route show table main | md5sum)

# logread 的环形缓冲里还留着上一轮测试的 PADO 超时，直接在 logread 里 grep
# 会把旧日志当成新证据；busybox 的 logread 又不支持 -f。用行号偏移取增量。
# 缓冲约 500 行，本测试只产生几十行，不会绕回。
SYSLOG=/tmp/dial-no-bras-syslog
LOGLINES=$(logread 2>/dev/null | wc -l)

# --- 安全闸 ---------------------------------------------------------------
existing=$(uci -q show multilink 2>/dev/null | grep -cE '=dial$|\.ml_auto=')
if [ "$existing" -gt 0 ] && [ "${FORCE:-0}" != "1" ]; then
	echo "机器上已有真实多拨配置（$existing 处），确认可覆盖请加 FORCE=1。" >&2
	exit 1
fi

cleanup() {
	# 生成物（macvlan 段、pppoe 接口段、自动 WAN）由 wm_dial_clean 精确回收，
	# dial 段本身留给用户决定，只在收尾时删掉测试用的那两段。
	logread 2>/dev/null | tail -n +$((LOGLINES + 1)) > "$SYSLOG"
	ubus call wanmgr dial_clean >/dev/null 2>&1
	uci -q delete multilink.vtest_d1
	uci -q delete multilink.vtest_w9
	uci -q commit multilink
	ip link del wd0 2>/dev/null
	/etc/init.d/wanmgr restart >/dev/null 2>&1
}
trap 'cleanup' EXIT INT TERM

cleanup

# =========================================================================
echo "== 1. 造一条假上游 + 一个 WAN ==" | tee -a "$LOG"
ip link add wd0 type veth peer name wdp
ip link set wd0 up
ip link set wdp down
uci set multilink.vtest_w9=wan
uci set multilink.vtest_w9.label=vtest
uci set multilink.vtest_w9.device=wd0
uci set multilink.vtest_w9.enabled=1
uci set multilink.vtest_w9.v4=1
uci set multilink.vtest_w9.v6="$V6"
uci set multilink.vtest_w9.arp=0
uci add_list multilink.vtest_w9.probe4=ping:10.99.99.1
uci commit multilink
chk "wd0 已建立" "[ -d /sys/class/net/wd0 ]"
say "wd0 mac: $(cat /sys/class/net/wd0/address)"

# =========================================================================
echo "== 2. dial_save：写配置并立刻下发 ==" | tee -a "$LOG"
out=$(ubus call wanmgr dial_save "{\"data\":\"{\\\"name\\\":\\\"vtest_d1\\\",\\\"enabled\\\":true,\\\"wan\\\":\\\"vtest_w9\\\",\\\"count\\\":$COUNT,\\\"metric\\\":40,\\\"v6\\\":$([ "$V6" = 1 ] && echo true || echo false),\\\"username\\\":\\\"u\\\",\\\"password\\\":\\\"p\\\"}\"}" 2>&1)
chk "dial_save 返回 ok" "printf '%s' \"\$out\" | grep -q '\"ok\": *true'"

# dial_save 是同步下发的，但守护进程可能正好在跑自己的 dial_sync：它会先删掉
# 生成物再按新配置重建，这个窗口里 uci 看不到段。等它稳定下来再断言。
n=0
while [ "$n" -lt 30 ]; do
	[ "$(uci -q get network.mlv_1.name)" = "mlv1" ] &&
	[ -n "$(uci -q get network.vwan1.proto)" ] && break
	sleep 1; n=$((n + 1))
done
say "--- 等待生成段稳定：${n}s"
chk "dial 段已写入" "[ \"\$(uci -q get multilink.vtest_d1)\" = dial ]"

i=1
while [ "$i" -le "$COUNT" ]; do
	d="mlv_$i"; n="vwan$i"
	chk "设备段 $d 是 macvlan" "[ \"\$(uci -q get network.$d.type)\" = macvlan ]"
	chk "设备段 $d 挂在 wd0" "[ \"\$(uci -q get network.$d.device)\" = wd0 ]"
	chk "设备段 $d 标记来源" "[ \"\$(uci -q get network.$d.ml_dialdev)\" = vtest_d1 ]"
	chk "接口段 $n 是 pppoe" "[ \"\$(uci -q get network.$n.proto)\" = pppoe ]"
	chk "接口段 $n 用 mlv$i" "[ \"\$(uci -q get network.$n.device)\" = mlv$i ]"
	chk "接口段 $n 有账号" "[ \"\$(uci -q get network.$n.username)\" = u ]"
	chk "接口段 $n 有密码" "[ \"\$(uci -q get network.$n.password)\" = p ]"
	chk "接口段 $n 不抢默认路由" "[ \"\$(uci -q get network.$n.defaultroute)\" = 0 ]"
	chk "接口段 $n metric 递增（$((40 + i))）" "[ \"\$(uci -q get network.$n.metric)\" = $((40 + i)) ]"
	chk "接口段 $n ipv6=$V6" "[ \"\$(uci -q get network.$n.ipv6)\" = $V6 ]"
	i=$((i + 1))
done

# MAC 方案：沿用父口前五段 + 末段从 0x10 往上数
prefix=$(cut -d: -f1-5 /sys/class/net/wd0/address)
i=1
while [ "$i" -le "$COUNT" ]; do
	want=$(printf '%s:%02x' "$prefix" $((0x10 + i)))
	chk "mlv_$i 的 MAC 是 $want" "[ \"\$(uci -q get network.mlv_$i.macaddr)\" = $want ]"
	i=$((i + 1))
done

# =========================================================================
echo "== 3. netifd 把 macvlan 真的建出来 ==" | tee -a "$LOG"
n=0
while [ "$n" -lt 20 ]; do
	[ -d /sys/class/net/mlv1 ] && [ -d /sys/class/net/mlv"$COUNT" ] && break
	sleep 1; n=$((n + 1))
done
i=1
while [ "$i" -le "$COUNT" ]; do
	if [ -d "/sys/class/net/mlv$i" ]; then
		ok "${n}s 后内核里出现 mlv$i"
		got=$(cat "/sys/class/net/mlv$i/address")
		want=$(uci -q get "network.mlv_$i.macaddr")
		[ "$got" = "$want" ] && ok "mlv$i 的 MAC 与配置一致（$got）" || bad "mlv$i MAC 实际 $got，配置 $want"
		[ "$(cat "/sys/class/net/mlv$i/type")" = 1 ] && ok "mlv$i 是普通以太设备" || bad "mlv$i type 异常"
	else
		bad "${n}s 后仍无 mlv$i"
	fi
	i=$((i + 1))
done

# =========================================================================
echo "== 4. pppd 被拉起，且没有 BRAS 时不会把守护进程拖死 ==" | tee -a "$LOG"
# netifd 要先把 macvlan 设备段吃进去才会拉起 pppd，实测可能要十几秒。
n=0
while [ "$n" -lt 60 ]; do
	pc=$(pppd_count)
	[ "$pc" -ge "$COUNT" ] && break
	sleep 1; n=$((n + 1))
done
[ "$pc" -ge "$COUNT" ] && ok "${n}s 后跑了 $pc 个 pppd（期望 ≥$COUNT）" || bad "60s 内只见到 $pc 个 pppd，期望 ≥$COUNT"
say "--- pppd cmdline:"
ps w 2>/dev/null | grep pppd | grep -v grep >> "$LOG" 2>&1

# 没 BRAS 时 pppd 会发 PADI（PADI 是二层广播，改不了用 netns 测），等不来 PADO
# 就超时退出，netifd 把接口标 down。这条日志是「pppd 真的摸到链路了」的证据。
n=0
while [ "$n" -lt 40 ]; do
	grep -q 'Timeout waiting for PADO' "$SYSLOG" && break
	sleep 1; n=$((n + 1))
done
chk "pppd 发出 PADI 并等到超时" "logread | tail -n +$((LOGLINES + 1)) | grep -q 'Timeout waiting for PADO'"
chk "没有 PADO 时会话起不来" "[ \"\$(ubus call network.interface.vwan1 status 2>/dev/null | jq -r '.up // false')\" != true ]"
chk "pppd 至少被拉起 $COUNT 次" \
	"[ \"\$(logread | tail -n +$((LOGLINES + 1)) | grep -c 'pppd .* started by root')\" -ge $COUNT ]"
chk "wanmgr 守护进程还活着" "pidof wanmgr"

# =========================================================================
echo "== 5. 会话自动注册成 WAN，进入页面和聚合视野 ==" | tee -a "$LOG"
i=1
while [ "$i" -le "$COUNT" ]; do
	n="vwan$i"
	chk "multilink.$n 是 WAN" "[ \"\$(uci -q get multilink.$n)\" = wan ]"
	chk "multilink.$n 带 ml_auto 标记" "[ \"\$(uci -q get multilink.$n.ml_auto)\" = 1 ]"
	chk "multilink.$n 设备是 pppoe-$n" "[ \"\$(uci -q get multilink.$n.device)\" = pppoe-$n ]"
	chk "multilink.$n 不抢 primary" "[ \"\$(uci -q get multilink.$n.primary)\" = 0 ]"
	chk "multilink.$n 有探针" "[ -n \"\$(uci -q get multilink.$n.probe4)\" ]"
	i=$((i + 1))
done
[ "$V6" = 1 ] && chk "v6 开启时带 v6 探针" "[ -n \"\$(uci -q get multilink.vwan1.probe6)\" ]"

zone=$(uci -q show firewall | sed -n 's/^firewall\.\([^.=]*\)=zone$/\1/p' | while read -r s; do
	[ "$(uci -q get "firewall.$s.name")" = wan ] && echo "$s"; done | head -1)
[ -n "$zone" ] && chk "会话进了 wan 防火墙 zone" \
	"uci -q get firewall.$zone.network | tr ' ' '\n' | grep -qx vwan1"

# 没有 BRAS 时会话永远 up 不起来，看门狗必须反复重拨；旧实现只看 macvlan
# 是否存在，会把死掉的会话当健康，永远不重拨。
n=0
while [ "$n" -lt 60 ]; do
	logread 2>/dev/null | tail -n +$((LOGLINES + 1)) | grep -q 're-dialing vwan1' && break
	sleep 1; n=$((n + 1))
done
chk "${n}s 后看门狗已在重拨 vwan1" \
	"logread | tail -n +$((LOGLINES + 1)) | grep -q 're-dialing vwan1'"
chk "会话数已登记（dial_list）" \
	"[ \"\$(ubus call wanmgr dial_list 2>/dev/null | grep -c 'vwan')\" -ge 2 ]"

# =========================================================================
echo "== 6. dial_clean：全部回收 ==" | tee -a "$LOG"
ubus call wanmgr dial_clean >/dev/null 2>&1
sleep 4

chk "设备段 mlv_1 已删" "[ -z \"\$(uci -q get network.mlv_1)\" ]"
chk "接口段 vwan1 已删" "[ -z \"\$(uci -q get network.vwan1)\" ]"
chk "自动 WAN vwan1 已删" "[ -z \"\$(uci -q get multilink.vwan1)\" ]"
[ -n "$zone" ] && chk "zone 里不再有 vwan1" \
	"! uci -q get firewall.$zone.network | tr ' ' '\n' | grep -qx vwan1"

n=0
while [ "$n" -lt 15 ]; do
	[ ! -d /sys/class/net/mlv1 ] && break
	sleep 1; n=$((n + 1))
done
chk "${n}s 后内核里的 mlv1 已消失" "[ ! -d /sys/class/net/mlv1 ]"
chk "pppd 已退出" "[ \"\$(pppd_count)\" = 0 ]"
chk "dial 段仍在（配置由用户决定，只清生成物）" "[ \"\$(uci -q get multilink.vtest_d1)\" = dial ]"

chk "主路由表未变" "[ \"\$(ip -4 route show table main | md5sum)\" = \"$MAIN_BEFORE\" ]"
chk "守护进程还活着" "pidof wanmgr"

echo ""
echo "== 多拨结构测试: PASS=$PASS FAIL=$FAIL ==" | tee -a "$LOG"
[ "$FAIL" -eq 0 ]
