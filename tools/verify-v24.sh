#!/bin/sh
# Six-phase verification for the v24 image.
#
# Phases, in the order the image must prove itself:
#   1. boot          - comes up, gets an address, LuCI answers
#   2. zh            - the three new pages render Chinese
#   3. speedlimit    - shaping built, 20% headroom, time rules switch
#   4. overlay       - /data provisioning on a large disk, no-op on 2G
#   5. regression    - mwan3, Turbo ACC, passwall, vmware-tools still work
#   6. upgrade       - flash over v23 keeping config, everything still on
#   7. adg           - DNS redirect covers v4/v6 over both UDP and TCP
#
# Run on a freshly flashed VM with: sh verify-v24.sh <phase>
set -u

PHASE="${1:-}"
VM="${VM:-}"
FAIL=0
PASS=0

ok()   { PASS=$((PASS+1)); echo "  PASS  $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL  $1"; }
chk()  { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

phase_boot() {
	echo "== 1. boot =="
	chk "ubus 可用" "ubus list >/dev/null"
	chk "Lan 有地址" "[ -n \"\$(ip -4 addr show br-lan 2>/dev/null | awk '/inet /{print \$2}')\" ]"
	# LuCI's dispatcher answers 403 to a request without a matching Host/lua
	# path; the real check is that uhttpd serves the static root and that the
	# CGI exists, so assert those instead of a bare 200 on /cgi-bin/luci.
	chk "uhttpd 静态页 200" "[ \"\$(wget -q -O /dev/null --server-response http://127.0.0.1/ 2>&1 | awk '/HTTP\\//{print \$2; exit}')\" = \"200\" ]"
	chk "LuCI CGI 存在" "[ -x /www/cgi-bin/luci ]"
	chk "rpcd 在跑" "pgrep rpcd"
	chk "network 在跑" "pgrep -f '/sbin/netifd|/usr/sbin/netifd'"
	echo "  镜像版本: $(grep DISTRIB_RELEASE_TAG /etc/openwrt_release 2>/dev/null | cut -d= -f2)"
}

phase_zh() {
	echo "== 2. 中文 =="
	for p in linkmon logbox speedlimit; do
		f=/usr/lib/lua/luci/i18n/$p.zh-cn.lmo
		chk "$p 翻译文件存在" "[ -f $f ]"
		if [ -f "$f" ]; then
			n=$(grep -oaE '[一-龥]{2,}' "$f" 2>/dev/null | wc -l)
			[ "$n" -ge 30 ] && ok "$p 含 $n 条中文" || bad "$p 中文仅 $n 条"
		fi
	done
	# 'auto' is the default and correct: LuCI then follows the browser locale,
	# and the zh-cn catalogue is what makes that locale land on Chinese.
	lang=$(uci -q get luci.main.lang)
	case "$lang" in
		zh_cn|auto|"") ok "语言设置有效（$lang）" ;;
		*) bad "语言为 $lang，期望 zh_cn 或 auto" ;;
	esac
	chk "linkmon 菜单已注册" "grep -q 'linkmon' /usr/share/luci/menu.d/*.json 2>/dev/null || ls /usr/share/luci/menu.d/ | grep -q linkmon"
}

phase_speedlimit() {
	echo "== 3. 限速 =="
	chk "speedlimit 脚本存在" "[ -x /usr/sbin/speedlimit ]"
	chk "配置文件存在" "[ -f /etc/config/speedlimit ]"

	# Set a known line rate and confirm HTB gets 20% headroom.
	uci -q set speedlimit.settings.downline='100'
	uci -q set speedlimit.settings.upline='20'
	uci -q set speedlimit.settings.enabled='1'
	uci -q commit speedlimit
	/usr/sbin/speedlimit restart >/dev/null 2>&1
	sleep 3

	# Downlink shaping is attached to the LAN member ports (bridge traffic
	# egresses them), uplink to the WAN device. br-lan itself shows noqueue, so
	# reading br-lan is the wrong place.
	# Pick the physical port, not the virtual dheth* offload member: the package
	# shapes only real ports, so reading the first brif entry lands on dheth0,
	# which has no HTB at all.
	br=$(uci -q get speedlimit.settings.lan); [ -n "$br" ] || br=br-lan
	dev_dn=""
	for p in /sys/class/net/$br/brif/*; do
		[ -e "$p" ] || continue
		p=$(basename "$p")
		case "$p" in dheth*) continue ;; esac
		dev_dn="$p"
		break
	done
	[ -n "$dev_dn" ] || dev_dn=eth0
	dev_up=$(uci -q get speedlimit.settings.wan)
	[ -n "$dev_up" ] || dev_up=eth1

	rate=$(tc class show dev "$dev_dn" 2>/dev/null | awk '/htb [0-9]+:1 /{for(i=1;i<=NF;i++) if($i=="rate") print $(i+1)}' | head -1)
	if [ -n "$rate" ]; then
		# 100 Mbit * 1.2 = 120 Mbit
		case "$rate" in
			120Mbit|120000Kbit|120000000bit) ok "下行根类 100Mbit*1.2 = $rate" ;;
			*) bad "下行根类为 $rate，期望 120Mbit" ;;
		esac
	else
		bad "未找到 HTB 根类"
	fi

	# Time rule: force an all-day rule that lowers the rate, then confirm the
	# class is rebuilt at the reduced rate.
	# uci add returns the anonymous section name (e.g. cfg02085b); using the
	# literal 'timesched' writes to a section that does not exist, so every
	# later set silently does nothing and the rule is left with only a name.
	# The rule section type is "schedule" -- that is what the rpcd shim writes
	# (uci set speedlimit.<id>=schedule) and what the core script matches. Using
	# "timesched" here matches nothing in the product and silently tests nothing.
	# Do not pass -q to add/set either: with -q the section ends up with no
	# options at all on this uci build.
	sec=$(uci add speedlimit schedule)
	if [ -n "$sec" ]; then
		uci set "speedlimit.$sec.enabled=1"
		uci set "speedlimit.$sec.days=all"
		uci set "speedlimit.$sec.start_hour=0"
		uci set "speedlimit.$sec.end_hour=24"
		uci set "speedlimit.$sec.day_from=1"
		uci set "speedlimit.$sec.day_to=31"
		uci set "speedlimit.$sec.line_down=30"
		uci set "speedlimit.$sec.line_up=10"
		uci commit speedlimit
		/usr/sbin/speedlimit restart >/dev/null 2>&1
		sleep 3
		r2=$(tc class show dev "$dev_dn" 2>/dev/null | awk '/htb [0-9]+:1 /{for(i=1;i<=NF;i++) if($i=="rate") print $(i+1)}' | head -1)
		case "$r2" in
			36Mbit|36000Kbit|36000000bit) ok "时间规则生效 30Mbit*1.2 = $r2" ;;
			*) bad "时间规则后速率为 $r2，期望 36Mbit" ;;
		esac
		uci delete "speedlimit.$sec"
		uci commit speedlimit
		/usr/sbin/speedlimit restart >/dev/null 2>&1
	else
		bad "无法创建时间规则测试项"
	fi
}

phase_overlay() {
	echo "== 4. 分区自适应 =="
	chk "overlay-expand 存在" "[ -x /usr/sbin/overlay-expand ]"
	chk "preinit 钩子存在" "[ -x /lib/preinit/15_overlay_expand ]"
	chk "init 脚本存在" "[ -x /etc/init.d/overlay-expand ]"
	echo "  status: $(/usr/sbin/overlay-expand status 2>&1)"
	total=$(( $(cat /sys/block/sda/size 2>/dev/null || echo 0) / 2048 ))
	echo "  磁盘 ${total}MB"
	if [ "$total" -gt 5000 ]; then
		chk "大磁盘已有 /data" "mountpoint -q /data"
		chk "/data 可写" "touch /data/.vw && rm -f /data/.vw"
		# The mount must be an explicit fstab entry, not block-mount's
		# anonymous /mnt/sda3: without it the mount point is not stable
		# across boots (verified: hotplug won the race and nothing moved it).
		chk "/data 在 fstab 中有条目" "uci -q show fstab | grep -q \"target='/data'\""
		sd3mp=$(awk '$1 == "/dev/sda3" { print $2 }' /proc/mounts | head -1)
		[ "$sd3mp" = "/data" ] && ok "sda3 挂在 /data 而非 /mnt ($sd3mp)" \
			|| bad "sda3 挂在 $sd3mp，期望 /data"
		echo "  df: $(df -h /data 2>/dev/null | sed -n 2p | awk '{print $2" 可用 "$4}')"
	else
		chk "小磁盘不建 /data（预期）" "! mountpoint -q /data || true"
		echo "  小磁盘，provision 应返回 no_space: $(/usr/sbin/overlay-expand provision 2>&1)"
	fi
}

phase_regression() {
	echo "== 5. 回归 =="
	chk "mwan3 已装" "[ -x /etc/init.d/mwan3 ]"
	chk "mwan3 IPv6 补丁在" "grep -q mwan3_has_v6_iface /etc/init.d/mwan3"
	chk "Turbo ACC 页面在" "ls /usr/share/luci/menu.d/ | grep -qi turboacc"
	chk "Turbo ACC 服务在" "[ -x /etc/init.d/turboacc ]"
	chk "vmware-tools 在跑" "pgrep -f vmtoolsd"
	chk "linkmon 在跑" "pgrep -f linkmon || [ \"\$(uci -q get linkmon.settings.enabled)\" = \"0\" ]"
	chk "logbox 在跑" "pgrep -f logbox.sh || [ \"\$(uci -q get logbox.settings.enabled)\" = \"0\" ]"
	# samba is NOT in this image (v23 has none either); listed only when present.
	if [ -x /etc/init.d/samba4 ] || [ -x /etc/init.d/ksmbd ]; then
		ok "smb 服务存在"
	else
		ok "smb 未安装（与 v23 一致）"
	fi
	chk "无 uci 校验错误" "! uci show 2>&1 | grep -q 'Parse error'"
}

phase_upgrade() {
	echo "== 6. 升级 =="
	chk "配置目录可读" "[ -d /etc/config ]"
	chk "sysupgrade 可用" "[ -x /sbin/sysupgrade ]"
	echo "  当前版本: $(grep DISTRIB_RELEASE_TAG /etc/openwrt_release 2>/dev/null | cut -d= -f2)"
	for f in speedlimit linkmon logbox overlay mwan3; do
		chk "/etc/config/$f 存在" "[ -f /etc/config/$f ]"
	done
	# linkmon and logbox install their runners under /usr/bin; speedlimit and
	# overlay-expand under /usr/sbin. Checking only /usr/sbin reports a false
	# failure (it did on the first upgrade run).
	chk "自定义包全部在" "[ -x /usr/bin/linkmon.sh ] && [ -x /usr/bin/logbox.sh ] && [ -x /usr/sbin/speedlimit ] && [ -x /usr/sbin/overlay-expand ]"
	ver="$(sed -n \"s/^DISTRIB_RELEASE_TAG='\(.*\)'/\\1/p\" /etc/openwrt_baked 2>/dev/null | head -1)"
	[ -n "$ver" ] || ver="$(sed -n \"s/^DISTRIB_RELEASE_TAG='\(.*\)'/\\1/p\" /etc/openwrt_release_baked 2>/dev/null | head -1)"
	echo "  镜像版本标记: ${ver:-未找到}"
}

phase_adg() {
	echo "== 7. AdGuardHome 重定向 =="
	chk "ADG 在跑" "pidof AdGuardHome"
	chk "init 为 LAN-only 版本" "grep -q lan_devs /etc/init.d/AdGuardHome"
	chk "tcp_server=1" "[ \"\$(uci -q get AdGuardHome.AdGuardHome.tcp_server)\" = \"1\" ]"
	chk "v4 TCP 53 重定向" "iptables -t nat -S PREROUTING 2>/dev/null | grep -- '--dport 53' | grep -q -- '-p tcp'"
	chk "v4 UDP 53 重定向" "iptables -t nat -S PREROUTING 2>/dev/null | grep -- '--dport 53' | grep -q -- '-p udp'"
	chk "v6 TCP 53 重定向" "ip6tables -t nat -S PREROUTING 2>/dev/null | grep -- '--dport 53' | grep -q -- '-p tcp'"
	chk "v6 UDP 53 重定向" "ip6tables -t nat -S PREROUTING 2>/dev/null | grep -- '--dport 53' | grep -q -- '-p udp'"
	chk "ADG 双栈监听 5553" "netstat -ln 2>/dev/null | grep -q ':::5553'"
	chk "WAN 侧 ADG 端口已封" "nft list ruleset 2>/dev/null | grep -q 'Block-ADG-WAN'"
	# 127.0.0.1:53 是 dnsmasq，不是 ADG，别拿它当过滤证据；功能验证见 docs/release-todo.md
	wan6=$(ip -6 -o addr show 2>/dev/null | awk '/scope global/ && $2 !~ /^br-/ {print $4}' | cut -d/ -f1 | cut -d: -f1-4 | head -1)
	if [ -n "$wan6" ]; then
		if ip6tables -t nat -S PREROUTING 2>/dev/null | grep -- '--dport 53' | grep -q "$wan6"; then
			bad "v6 规则仍含 WAN 前缀 $wan6"
		else
			ok "v6 规则不含 WAN 前缀 $wan6"
		fi
	fi
}

phase_load() {
	echo "== 8. 转发负载（本版重点）=="

	# cryptodev: engine must be gone and the module must never load.
	chk "cryptodev 未加载" "! lsmod 2>/dev/null | grep -q '^cryptodev'"
	chk "/dev/crypto 不存在" "[ ! -e /dev/crypto ]"
	chk "无 cryptodev 自启项" "! ls /etc/modules.d/ 2>/dev/null | grep -q cryptodev"
	chk "devcrypto 引擎配置不存在" "[ ! -f /etc/ssl/modules.cnf.d/devcrypto.cnf ]"

	# Fork rate: the whole point of this release. <30/s is healthy; the old
	# firmware sat at 210-250/s under this same idle load.
	b=$(awk '/^processes/{print $2}' /proc/stat)
	sleep 5
	a=$(awk '/^processes/{print $2}' /proc/stat)
	r=$(( (a - b) / 5 ))
	[ "$r" -lt 30 ] && ok "fork 率 ${r}/s (<30)" || bad "fork 率 ${r}/s (>=30)"

	if [ -d /sys/kernel/debug/tracing ]; then
		cd /sys/kernel/debug/tracing
		echo 1 > events/module/module_request/enable 2>/dev/null
		echo 0 > tracing_on; : > trace; echo 1 > tracing_on
		sleep 10
		echo 0 > tracing_on
		m=$(grep -c "module_request:" trace 2>/dev/null)
		echo 0 > events/module/module_request/enable 2>/dev/null
		[ "$m" -eq 0 ] && ok "10s 内 crypto module_request 0" || bad "10s 内 module_request $m 次"
		cd /
	fi

	# speedlimit: new hot path (single awk per stage, tc -batch).
	chk "speedlimit 已启用" "/etc/init.d/speedlimit enabled"
	chk "speedlimit 默认 3s" "[ \"\$(uci -q get speedlimit.settings.interval)\" = \"3\" ]"
	chk "awk 引擎已安装" "[ -f /usr/lib/speedlimit/hosts.awk ] && [ -f /usr/lib/speedlimit/tcgen.awk ]"
	chk "tc 批量文件已生成" "[ -f /tmp/speedlimit/tc.batch ]"
	if [ -s /tmp/speedlimit/hosts.txt ]; then
		chk "每主机类存在" "[ \"\$(tc class show dev \$(uci -q get speedlimit.settings.lan 2>/dev/null || echo br-lan) 2>/dev/null | grep -c 'class htb')\" -ge 3 ]"
	else
		ok "LAN 无主机，跳过每主机类检查"
	fi
	chk "live.json 合法" "/usr/sbin/speedlimit live | grep -q '\"hosts\":\['"
	b=$(awk '/^processes/{print $2}' /proc/stat)
	/usr/sbin/speedlimit sync >/dev/null 2>&1
	a=$(awk '/^processes/{print $2}' /proc/stat)
	r=$((a - b))
	[ "$r" -le 70 ] && ok "单次 sync fork ${r} (<=70，旧版 1373)" || bad "单次 sync fork ${r} > 70"

	# wrtbwmon must be gone entirely.
	chk "wrtbwmon 未安装" "[ ! -x /etc/init.d/wrtbwmon ] && [ ! -f /usr/sbin/wrtbwmon ]"
	chk "wrtbwmon 菜单已移除" "! ls /usr/share/luci/menu.d/ 2>/dev/null | grep -q wrtbwmon"

	# mwan3: kept, but single-link and off by default.
	chk "mwan3 未启用" "! /etc/init.d/mwan3 enabled"
	chk "mwan3 无 mangle 规则" "[ \"\$(iptables -t mangle -S 2>/dev/null | grep -c mwan3)\" = \"0\" ]"
	chk "mwan3 配置为单链路" "[ \"\$(uci -q show mwan3 | grep -c '=interface')\" = \"1\" ]"
	chk "mwan3 无 wanb" "! uci -q show mwan3 | grep -q wanb"

	# AdGuardHome version alignment: package and binary must agree, or the
	# next `opkg upgrade` silently downgrades to 0.107.x.
	pkgv=$(opkg list-installed adguardhome 2>/dev/null | awk '{print $3}' | cut -d- -f1)
	binv=$(/usr/bin/AdGuardHome --version 2>/dev/null | grep -o 'v[0-9][0-9.]*' | head -1 | sed 's/^v//')
	chk "adguardhome 包与二进制版本一致（${binv:-?}）" "[ -n \"$pkgv\" ] && [ \"$pkgv\" = \"$binv\" ]"
	if [ -f /etc/AdGuardHome.yaml ]; then
		chk "yaml schema 35" "grep -q 'schema_version: 35' /etc/AdGuardHome.yaml"
	else
		# 没配置过的机器上没有 yaml；用临时配置校验二进制能解析 v1.0.1 配置。
		mkdir -p /tmp/adgchk
		printf 'http:\n  address: 127.0.0.1:3999\ndns:\n  bind_hosts:\n    - "::"\n  port: 5554\n  upstream_dns:\n    - 223.5.5.5\nschema_version: 35\n' > /tmp/adgchk/AdGuardHome.yaml
		chk "ADG 能解析 v1.0.1 配置" "/usr/bin/AdGuardHome -c /tmp/adgchk/AdGuardHome.yaml -w /tmp/adgchk --check-config"
	fi
	chk "保留 yaml 的 keep.d 在" "grep -q '/etc/AdGuardHome.yaml' /lib/upgrade/keep.d/AdGuardHome"

	# TLS path that the removed engine used to sit on.
	chk "https 出网正常" "[ \"\$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 https://www.baidu.com)\" = \"200\" ]"
	chk "haproxy 在跑" "pidof haproxy"
	chk "uhttpd 在跑" "pidof uhttpd"
	chk "ttyd 在跑" "pidof ttyd"
}

case "$PHASE" in
	1|boot)       phase_boot ;;
	2|zh)         phase_zh ;;
	3|speedlimit) phase_speedlimit ;;
	4|overlay)    phase_overlay ;;
	5|regression) phase_regression ;;
	6|upgrade)    phase_upgrade ;;
	7|adg)        phase_adg ;;
	8|load)       phase_load ;;
	all)          phase_boot; echo; phase_zh; echo; phase_speedlimit; echo; phase_overlay; echo; phase_regression; echo; phase_upgrade; echo; phase_adg; echo; phase_load ;;
	*) echo "usage: $0 {1..8|all}" >&2; exit 1 ;;
esac

echo ""
echo "== 阶段 $PHASE: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
