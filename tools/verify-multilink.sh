#!/bin/sh
# 多链路（v25+）设备侧验收。在刷好的机器上直接跑：
#
#   sh verify-multilink.sh            # 全部阶段
#   sh verify-multilink.sh pkg        # 只跑某一阶段
#   NETNS=/tmp/netns-balance-test.sh sh verify-multilink.sh balance
#
# 阶段：
#   1 pkg      - 包在/不在、mwan3 残留清干净
#   2 svc      - wanmgr 守护进程、state.json 推进、ubus 分族状态
#   3 web      - 四个页面资源可达、菜单注册
#   4 policy   - 建规则→生效→删规则→回收，且主表不受影响
#   5 balance  - netns 双线测试台（分发 2:1 / 剔除 / 回切）
#   6 dial     - 多拨结构测试（macvlan / pppoe / pppd / 看门狗 / 回收）
#
# 4 与 5 会临时改配置：4 建一条临时策略后立刻删掉，5 由测试台自行收尾
# （机器上已有真实多链路配置时 5 会拒绝运行，除非 FORCE=1）。
set -u

PHASE="${1:-}"
NETNS="${NETNS:-/tmp/netns-balance-test.sh}"
DIALTEST="${DIALTEST:-/tmp/dial-no-bras-test.sh}"
FAIL=0
PASS=0

ok()  { PASS=$((PASS + 1)); echo "  PASS  $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL  $1"; }
chk() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

phase_pkg() {
	echo "== 1. 包与残留 =="
	for p in wanmgr luci-app-multilink; do
		chk "$p 已安装" "grep -q '^Package: $p\$' /usr/lib/opkg/status"
	done
	for p in nftables-json kmod-macvlan kmod-pppoe ppp-mod-pppoe jq ip-full iputils-arping; do
		chk "依赖 $p 已安装" "grep -q '^Package: $p\$' /usr/lib/opkg/status"
	done

	# mwan3 已整体移除：包、init 脚本、菜单、uci-defaults 都不该在。
	for p in mwan3 luci-app-mwan3 luci-app-syncdial; do
		chk "$p 未被安装" "! grep -q '^Package: $p\$' /usr/lib/opkg/status"
	done
	chk "无 /etc/init.d/mwan3" "[ ! -e /etc/init.d/mwan3 ]"
	chk "无 mwan3 菜单 JSON" "! ls /usr/share/luci/menu.d/ | grep -q mwan3"
	chk "uci-defaults 无 mwan3/syncdial 脚本" \
		"! ls /etc/uci-defaults/ | grep -Eq 'mwan3|syncdial'"

	# 孤儿配置：sysupgrade 保留 /etc/config 下旧文件，没有任何程序读它。
	if [ -e /etc/config/mwan3 ]; then
		echo "  WARN  /etc/config/mwan3 是孤儿文件（无程序读取），建议清掉"
	fi
}

phase_svc() {
	echo "== 2. 守护进程 =="
	chk "wanmgr 主进程在跑" "pgrep -f '/usr/sbin/wanmgr'"
	chk "开机脚本已注册" "ls /etc/rc.d/ | grep -q wanmgr"
	chk "state.json 存在" "[ -s /var/run/wanmgr/state.json ]"

	t1=$(sed -n 's/.*"ts": *\([0-9]*\).*/\1/p' /var/run/wanmgr/state.json 2>/dev/null | head -1)
	# state.json 现在每个探针周期才写一次（默认 30 秒），而写状态本身要 fork，
	# 所以不能再假设它 6 秒内必变。等一个周期再断言。
	sleep 35
	t2=$(sed -n 's/.*"ts": *\([0-9]*\).*/\1/p' /var/run/wanmgr/state.json 2>/dev/null | head -1)
	if [ -n "$t1" ] && [ -n "$t2" ] && [ "$t2" -gt "$t1" ]; then
		ok "state.json 在推进（$t1 → $t2）"
	else
		bad "state.json 未推进（$t1 → $t2）"
	fi

	js=$(ubus call wanmgr status 2>/dev/null)
	chk "ubus 返回 JSON 对象" "printf '%s' \"\$js\" | grep -q '^{'"
	chk "返回按协议族分层" "printf '%s' \"\$js\" | grep -q '\"families\"'"
	chk "看到默认路由上的 WAN" "printf '%s' \"\$js\" | grep -q '\"primary\"'"
}

phase_web() {
	echo "== 3. 四个页面 =="
	for f in wan policy balance dial; do
		n=$(uclient-fetch -q -O - "http://127.0.0.1/luci-static/resources/view/multilink/$f.js" 2>/dev/null | wc -c)
		[ "$n" -gt 1000 ] && ok "$f.js 可下载（$n 字节）" || bad "$f.js 只有 $n 字节"
	done
	m=/usr/share/luci/menu.d/luci-app-multilink.json
	chk "菜单 JSON 存在" "[ -f $m ]"
	[ -f "$m" ] && {
		for p in wan policy balance dial; do
			chk "菜单含 $p 子页" "grep -q 'multilink/$p' $m"
		done
		chk "父菜单挂在 网络/多链路" "grep -q 'admin/network/multilink' $m"
	}
	chk "rpc 声明可读" "ubus -v list wanmgr 2>/dev/null | grep -q 'policy_save'"
}

# 等 prio 900 出现，最多 $1 秒；回显实际耗时秒数。
wait_rule() {
	_n=0
	while [ "$_n" -lt "$1" ]; do
		ip -4 rule show | grep -q '^900:.*lookup 1000' && { echo "$_n"; return 0; }
		sleep 1
		_n=$((_n + 1))
	done
	echo "$_n"
	return 1
}

phase_policy() {
	echo "== 4. 策略路由生命周期 =="
	# 主表基线：任何一步都不该让它变少。
	base=$(ip -4 route show table main | wc -l)
	base_def=$(ip -4 route show default | head -1)
	uci -q delete multilink.vtmp
	uci -q delete multilink.vtmp2
	uci -q commit multilink

	# 起始必须没有 900，否则后面的「0s 生效」可能只是前一条策略的残留。
	n=0
	while [ "$n" -lt 15 ] && ip -4 rule show | grep -q '^900:'; do
		sleep 1; n=$((n + 1))
	done
	chk "起始无 900 规则" "! ip -4 rule show | grep -q '^900:'"

	# policy_save 只写 uci，真正下发靠守护进程下一周期（≤5s）；页面也一样靠
	# 轮询刷新生效状态。所以这里必须等，不能保存完立刻断言规则存在。
	out=$(ubus call wanmgr policy_save '{"data":"{\"name\":\"vtmp\",\"match\":\"dst\",\"family\":\"v4\",\"egress\":\"w1\",\"value\":[\"1.1.1.1\"]}"}' 2>&1)
	# ubus 的输出是带缩进的 JSON（`"ok": true`），模式里要留空格余量。
	chk "policy_save 返回 ok" "printf '%s' \"\$out\" | grep -q '\"ok\": *true'"

	t=$(wait_rule 20) && ok "${t}s 后自动下发 prio 900 规则" || bad "20s 内规则未下发"
	chk "table 1000 有默认路由" "ip -4 route show table 1000 | grep -q 'default via'"

	# iproute2 的 `route get` 不打印命中了哪张表，所以比对下一跳：策略表里的
	# 出口必须就是 1.1.1.1 实际走的出口，否则说明规则没生效或表里没路由。
	t1000=$(ip -4 route show table 1000 | sed -n 's/^default via \([^ ]*\) dev \([^ ]*\).*/\1 \2/p' | head -1)
	got=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/^1.1.1.1 via \([^ ]*\) dev \([^ ]*\).*/\1 \2/p' | head -1)
	if [ -n "$t1000" ] && [ "$t1000" = "$got" ]; then
		ok "1.1.1.1 实际出口与 table 1000 一致（$t1000）"
	else
		bad "1.1.1.1 出口 \"$got\" 与 table 1000 \"$t1000\" 不一致"
	fi

	# 单 WAN 机器上两张表的下一跳本来就相同，这项没有区分力；多 WAN 机器上
	# 才有意义（8.8.8.8 必须仍按主表走）。
	chk "control: 8.8.8.8 仍能出网" "ip -4 route get 8.8.8.8"

	# policy_remove 只标记待应用，真正回收由守护进程在 2 秒内完成。
	ubus call wanmgr policy_remove '{"name":"vtmp"}' >/dev/null 2>&1
	n=0
	while [ "$n" -lt 20 ]; do
		if ! ip -4 rule show | grep -q '^900:.*lookup 1000' &&
		   [ -z "$(ip -4 route show table 1000)" ]; then
			break
		fi
		sleep 1
		n=$((n + 1))
	done
	chk "规则已回收" "! ip -4 rule show | grep -q '^900:.*lookup 1000'"
	chk "table 1000 已清空" "[ -z \"\$(ip -4 route show table 1000)\" ]"

	now=$(ip -4 route show table main | wc -l)
	[ "$now" -ge "$base" ] && ok "主表条数未减少（$base → $now）" || bad "主表从 $base 掉到 $now"
	chk "原默认路由仍在" "ip -4 route show table main | grep -Fq '$base_def'"
}

phase_balance() {
	echo "== 5. netns 双线测试台 =="
	if [ ! -f "$NETNS" ]; then
		echo "  SKIP  找不到 $NETNS（先把它拷到机器上，或用 NETNS= 指定）"
		return 0
	fi
	if ! command -v nft >/dev/null 2>&1 || [ ! -d /sys/class/net/br-lan ]; then
		echo "  SKIP  缺少 nft 或 br-lan，跳过"
		return 0
	fi
	LOG=/tmp/netns-balance.log sh "$NETNS"
	rc=$?
	if [ "$rc" -eq 0 ]; then
		ok "netns 聚合测试台全部通过"
	else
		bad "netns 聚合测试台失败（rc=$rc，详见 /tmp/netns-balance.log）"
	fi
}

phase_dial() {
	echo "== 6. 多拨结构（无 BRAS）=="
	if [ ! -f "$DIALTEST" ]; then
		echo "  SKIP  找不到 $DIALTEST（先拷到机器上，或用 DIALTEST= 指定）"
		return 0
	fi
	LOG=/tmp/dial-no-bras.log sh "$DIALTEST"
	rc=$?
	[ "$rc" -eq 0 ] && ok "多拨结构测试全部通过" \
		|| bad "多拨结构测试失败（rc=$rc，详见 /tmp/dial-no-bras.log）"
}

case "$PHASE" in
	1|pkg)     phase_pkg ;;
	2|svc)     phase_svc ;;
	3|web)     phase_web ;;
	4|policy)  phase_policy ;;
	5|balance) phase_balance ;;
	6|dial)    phase_dial ;;
	"")        phase_pkg; echo; phase_svc; echo; phase_web; echo; phase_policy; echo; phase_balance; echo; phase_dial ;;
	*) echo "usage: $0 {pkg|svc|web|policy|balance|dial}" >&2; exit 1 ;;
esac

echo ""
echo "== 阶段 ${PHASE:-all}: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
