#!/bin/sh
# v28 新增功能的设备侧验收：恢复出厂设置、在线更新、open-vm-tools。
#
#   sh verify-v28.sh            # 全部
#   sh verify-v28.sh ou         # 只验在线更新
#   sh verify-v28.sh reset      # 只验恢复出厂设置（不执行真正的重置）
#   RESET_GO=1 sh verify-v28.sh reset   # 连真正的重置也跑（会清 /etc/config）
#
# 重置那一步默认不做：它会真的把 /etc/config 解回首次开机快照，虽然这台
# 机器可以通过 guest ops 恢复（guest ops 走 VMCI，不依赖网络配置），但没人
# 盯着的时候不该自己动手。
set -u

PHASE="${1:-}"
FAIL=0
PASS=0

ok()  { PASS=$((PASS + 1)); echo "  PASS  $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL  $1"; }
chk() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

phase_ou() {
	echo "== 1. 在线更新 =="
	# 文件都在，而且可执行位是对的：644 的 helper 会让 rpcd 报 helper missing，
	# 页面照样渲染，点下去什么也不发生。
	chk "helper /usr/sbin/online-update 可执行" "[ -x /usr/sbin/online-update ]"
	# uci-defaults 在首次开机成功执行后会被删掉，所以「已经消费」也是正确状态；
	# 关键是它跑过（标签已写入、快照已生成，后面单独断言）。
	if [ -x /etc/uci-defaults/90-online-update ]; then
		ok "uci-defaults 可执行（尚未消费）"
	elif [ -d /etc/uci-defaults ] && [ -z "$(printf '%s' /etc/uci-defaults/[0-9][0-9]-* 2>/dev/null | grep -v '\*')" ]; then
		ok "uci-defaults 已被首次开机消费（目录里没有待执行脚本）"
	else
		bad "uci-defaults 状态异常：$(ls -l /etc/uci-defaults 2>&1 | head -3 | tr '\n' ' ')"
	fi
	chk "菜单注册文件存在" "[ -f /usr/share/luci/menu.d/luci-app-online-update.json ]"
	chk "ACL 文件存在" "[ -f /usr/share/rpcd/acl.d/luci-app-online-update.json ]"
	chk "视图文件存在" "[ -f /www/luci-static/resources/view/system/online-update.js ]"
	chk "菜单 JSON 合法" "jsonfilter -i /usr/share/luci/menu.d/luci-app-online-update.json -e '@'"
	chk "ACL JSON 合法" "jsonfilter -i /usr/share/rpcd/acl.d/luci-app-online-update.json -e '@'"

	chk "helper 能回答 status" "/usr/sbin/online-update status | grep -q '^CURRENT='"
	cur=$(/usr/sbin/online-update status 2>/dev/null | sed -n 's/^CURRENT=//p')
	# 只校验格式和序号下限：每次发版都会改这个标签，写死 v28 会把
	# 下一版的验收判成失败。
	seq=$(echo "$cur" | sed -n 's/^v\([0-9][0-9]*\)-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]$/\1/p')
	if [ -n "$seq" ] && [ "$seq" -ge 28 ]; then
		ok "内置版本标签是 $cur（序号 $seq ≥ 28）"
	else
		bad "内置版本标签不对：'$cur'"
	fi
	# rpcd 这一层：helper 不在 allowlist 里时前端只看到 "command not allowed"
	chk "rpcd 分族已注册" "ubus list luci.online-update | grep -q luci.online-update"
	chk "rpcd 允许 status 动词" \
		"ubus call luci.online-update exec '{\"command\":\"status\",\"args\":[]}' | grep -q 'CURRENT='"
	chk "rpcd 拒绝未知动词" \
		"ubus call luci.online-update exec '{\"command\":\"reboot\",\"args\":[]}' | grep -q 'not allowed'"
}

phase_reset() {
	echo "== 2. 恢复出厂设置 =="
	chk "helper /usr/sbin/factory-reset 可执行" "[ -x /usr/sbin/factory-reset ]"
	chk "首次开机快照存在" "[ -s /usr/lib/factory-defaults/config.tar.gz ]"
	chk "快照可读" "tar -tzf /usr/lib/factory-defaults/config.tar.gz"
	chk "快照里有 etc/config/network" \
		"tar -tzf /usr/lib/factory-defaults/config.tar.gz | grep -qx 'etc/config/network'"

	# flash.js 必须带 reset_available：上游判据在 ext4 上恒为假，按钮不会渲染
	chk "flash 视图带 reset_available" \
		"grep -q 'reset_available' /www/luci-static/resources/view/system/flash.js"
	chk "flash 视图调用 factory-reset" \
		"grep -q 'usr/sbin/factory-reset' /www/luci-static/resources/view/system/flash.js"

	# 把快照解到临时目录，跟当前 /etc/config 比：至少能解出结构，不是空包
	tmp=$(mktemp -d)
	tar -xzf /usr/lib/factory-defaults/config.tar.gz -C "$tmp" 2>/dev/null
	n=$(ls "$tmp/etc/config" 2>/dev/null | wc -l)
	[ "$n" -ge 5 ] && ok "快照解出 $n 个配置文件" || bad "快照只解出 $n 个配置文件"
	[ -f "$tmp/etc/config/network" ] && ok "快照里有 network" || bad "快照里没有 network"
	rm -rf "$tmp"

	# 非 VMware / 缺快照 时应当报错退出而不是半途删配置：用 -n 拿退出码
	if [ "${RESET_GO:-0}" = 1 ]; then
		echo "  -- 执行真正的重置（RESET_GO=1）"
		before=$(uci -q get system.@system[0].hostname)
		uci -q set system.@system[0].hostname='v28-reset-probe'
		uci -q commit system
		/bin/sh /usr/sbin/factory-reset -y -n >/tmp/reset-test.out 2>&1
		rc=$?
		after=$(uci -q get system.@system[0].hostname)
		[ "$rc" -eq 0 ] && ok "factory-reset -y -n 退出码 0" || bad "factory-reset -y -n 退出码 $rc"
		grep -q 'RESULT=restored' /tmp/reset-test.out \
			&& ok "输出 RESULT=restored" || bad "输出里没有 RESULT=restored"
		[ "$after" != 'v28-reset-probe' ] \
			&& ok "改过的配置被回滚（hostname=$after）" \
			|| bad "改过的配置没有被回滚"
		[ "$after" = "$before" ] \
			&& ok "回滚到的正是原值（$after）" \
			|| bad "回滚值 $after 与原值 $before 不同"
	fi
}

phase_vm() {
	echo "== 3. open-vm-tools =="
	v=$(/bin/vmtoolsd --version 2>/dev/null | sed -n 's/.*version \([0-9.]*\).*/\1/p' | head -n1)
	case "$v" in
		13.*) ok "vmtoolsd 版本 $v（13.x）" ;;
		"")   bad "vmtoolsd 没有输出版本" ;;
		*)    bad "vmtoolsd 还是旧版本 $v" ;;
	esac

	# 新版本必须真的能在本机跑起来，而不只是装上了
	chk "vmtoolsd 进程在跑" "pidof vmtoolsd"
	chk "libguestlib 存在" "[ -e /lib/libguestlib.so.0 ] || [ -e /usr/lib/libguestlib.so.0 ]"

	if [ -r /sys/class/dmi/id/sys_vendor ] && grep -qi vmware /sys/class/dmi/id/sys_vendor; then
		chk "VMware guest：开机自启链已建立" "[ -e /etc/rc.d/S10vmtoolsd ]"
	else
		chk "非 VMware 宿主：自启链已移除" "[ ! -e /etc/rc.d/S10vmtoolsd ]"
	fi
}

[ -n "$PHASE" ] || PHASE=all
case "$PHASE" in
	all|ou)    phase_ou ;;
esac
case "$PHASE" in
	all|reset) phase_reset ;;
esac
case "$PHASE" in
	all|vm)    phase_vm ;;
esac

echo ""
echo "== v28 验收: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
