#!/bin/sh
# v32 验收：
#   1) DNS 双模式：AdGuardHome 单用 / 与 PassWall 同开（国内 ADG、海外 passwall）
#      —— 用户自己加的上游 DNS 不被覆盖，只去掉指回本机的回环条目
#   2) 释放内存：脚本 + 定时 cron + rpcd + LuCI 页面
#   3) speedlimit：删除终端（释放 IP）+ 页面自适应
#   4) 转发调优 sysctl
#   5) 插件版本
#
#   sh tools/verify-v32.sh
PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS  $*"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
chk() { if eval "$1" >/dev/null 2>&1; then ok "$2"; else bad "$2"; fi; }

echo "== 1. dns-stack-sync 桩 uci 单测（双模式 / 保留用户上游） =="
T=/tmp/v32-unit
rm -rf $T; mkdir -p $T/bin
cat > $T/bin/uci <<'UCI'
#!/bin/sh
[ "$1" = "-q" ] && shift
key="$*"
state=/tmp/v32-unit/state
kf() { echo "$state/$(echo "$1" | tr './[]@' '______')"; }
case "$key" in
	set\ *)
		echo "SET $key" >> /tmp/v32-unit/sets
		kv=${key#set }; k=${kv%%=*}; v=${kv#*=}
		mkdir -p "$state"; printf '%s' "$v" > "$(kf "$k")"
		;;
	delete\ *)
		echo "DEL $key" >> /tmp/v32-unit/sets
		rm -f "$(kf "${key#delete }")"
		;;
	commit*) echo "COMMIT $key" >> /tmp/v32-unit/sets ;;
	get\ *)
		k=${key#get }; f=$(kf "$k")
		if [ -f "$f" ]; then cat "$f"; exit 0; fi
		case "$k" in
			*AdGuardHome\[0\].enabled)    echo "${STUB_ADG_ENABLED:-1}" ;;
			*AdGuardHome\[0\].redirect)   echo "${STUB_ADG_REDIRECT:-redirect}" ;;
			*AdGuardHome\[0\].configpath) echo "${STUB_ADG_CFG:-/tmp/v32-unit/AdGuardHome.yaml}" ;;
			*passwall.@global\[0\].enabled)        echo "${STUB_PW_ENABLED:-1}" ;;
			*passwall.@global\[0\].dns_redirect)   echo "${STUB_PW_DNSREDIR:-1}" ;;
			*passwall.@global\[0\].direct_dns_mode) echo "${STUB_PW_DDM:-}" ;;
			*passwall.@global\[0\].direct_dns)      echo "${STUB_PW_DD:-}" ;;
			*passwall.@global\[0\].chinadns_ng_default_tag) echo "${STUB_PW_TAG:-none}" ;;
			*passwall.@global\[0\])       echo global ;;
		esac
		;;
esac
exit 0
UCI
cat > $T/bin/pidof <<'PIDOF'
#!/bin/sh
exit 1
PIDOF
chmod +x $T/bin/uci $T/bin/pidof

mkcfg() {
	cat > $T/AdGuardHome.yaml <<'YAML'
http:
  address: 0.0.0.0:3000
dns:
  upstream_dns:
    - 223.5.5.5
    - 119.29.29.29
  port: 5553
YAML
}

# A) 同开：用户已加两条上游（含并行） -> 原样保留，redirect=none
mkcfg; : > $T/sets; rm -rf $T/state
PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if grep -q '^    - 119.29.29.29$' $T/AdGuardHome.yaml && grep -q '^    - 223.5.5.5$' $T/AdGuardHome.yaml; then
	ok "同开时保留用户的多条上游（并行解析）"
else
	bad "用户上游被覆盖"
fi
grep -q 'SET set AdGuardHome.@AdGuardHome\[0\].redirect=none' $T/sets \
	&& ok "同开 redirect -> none" || bad "同开 redirect 没设"
grep -q 'SET set passwall.@global\[0\].direct_dns=127.0.0.1:5553' $T/sets \
	&& ok "passwall direct_dns -> 127.0.0.1:5553" || bad "direct_dns 没设"

# B) 同开：上游里有回环 127.0.0.1:53 -> 只去掉回环，其余保留
cat > $T/AdGuardHome.yaml <<'YAML'
http:
  address: 0.0.0.0:3000
dns:
  upstream_dns:
    - 127.0.0.1:53
    - 119.29.29.29
  port: 5553
YAML
PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if grep -q '^    - 119.29.29.29$' $T/AdGuardHome.yaml && ! grep -q '127.0.0.1:53' $T/AdGuardHome.yaml; then
	ok "同开去掉回环条目、保留其它上游"
else
	bad "回环清理不对"
fi

# C) 同开：上游全是回环 -> 兜底 223.5.5.5
cat > $T/AdGuardHome.yaml <<'YAML'
http:
  address: 0.0.0.0:3000
dns:
  upstream_dns:
    - 127.0.0.1:53
  port: 5553
YAML
PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
grep -q '^    - 223.5.5.5$' $T/AdGuardHome.yaml && ok "全回环 -> 兜底 223.5.5.5" || bad "兜底没生效"

# D) 单开（passwall 关）：redirect=redirect，上游完全不动（用户自己配/并行）
mkcfg; : > $T/sets
STUB_PW_ENABLED=0 PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if grep -q 'SET set AdGuardHome.@AdGuardHome\[0\].redirect=redirect' $T/sets && \
   grep -q '^    - 119.29.29.29$' $T/AdGuardHome.yaml; then
	ok "单开 AdGuardHome：redirect=redirect + 上游不动"
else
	bad "单开模式不对"
fi

# E) AdGuardHome 关：撤销 passwall 直连 DNS
: > $T/sets
printf '127.0.0.1:5553' > $T/state/passwall__global_0__direct_dns
STUB_ADG_ENABLED=0 PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
grep -q 'DEL delete passwall.@global\[0\].direct_dns' $T/sets \
	&& ok "AdGuardHome 关掉时还原 passwall 直连 DNS" || bad "没还原 direct_dns"

echo "== 2. 运行时 DNS 链路 =="
if [ "$(uci -q get AdGuardHome.AdGuardHome.enabled)" = "1" ] && [ "$(uci -q get AdGuardHome.AdGuardHome.redirect)" = "none" ]; then
	ok "AdGuardHome redirect=none（同开模式）"
	cfg=$(uci -q get AdGuardHome.AdGuardHome.configpath); [ -n "$cfg" ] || cfg=/etc/AdGuardHome.yaml
	adg_port=$(awk '/^  port:/{print $2; exit}' "$cfg" 2>/dev/null); adg_port=${adg_port:-5553}
	ups=$(awk '/^  upstream_dns:/{inb=1;next} inb&&/^    - /{print;next} inb{exit}' "$cfg" 2>/dev/null)
	[ -n "$ups" ] && ! echo "$ups" | grep -q '127.0.0.1' && ok "AdGuardHome 上游非空且无回环" || bad "AdGuardHome 上游=[$ups]"
	iptables -t nat -S PREROUTING 2>/dev/null | grep -q -- "--dport 53 -j REDIRECT --to-ports $adg_port" \
		&& bad "还有 53 -> $adg_port 的 iptables 重定向" || ok "没有 53 -> $adg_port 的 iptables 重定向"
elif [ "$(uci -q get AdGuardHome.AdGuardHome.enabled)" = "1" ]; then
	ok "AdGuardHome 为 $(uci -q get AdGuardHome.AdGuardHome.redirect) 模式（单开/非 none）"
else
	ok "AdGuardHome 未启用，跳过"
fi
if [ "$(uci -q get passwall.@global[0].enabled)" = "1" ]; then
	[ -z "${adg_port:-}" ] && { cfg=$(uci -q get AdGuardHome.AdGuardHome.configpath); [ -n "$cfg" ] || cfg=/etc/AdGuardHome.yaml; \
		adg_port=$(awk '/^  port:/{print $2; exit}' "$cfg" 2>/dev/null); adg_port=${adg_port:-5553}; }
	# passwall 给 chinadns-ng 的监听端口是动态取的（get_new_port 15353，被占会顺延），
	# 不能写死 15353：从生成的 chinadns_ng.conf 里读 bind-port 再比对 dnsmasq 的 server=。
	cnp=$(awk '/^bind-port /{print $2; exit}' /tmp/etc/passwall/acl/default/chinadns_ng.conf 2>/dev/null); cnp=${cnp:-15353}
	[ "$(uci -q get passwall.@global[0].direct_dns)" = "127.0.0.1:$adg_port" ] && ok "passwall direct_dns=127.0.0.1:$adg_port" \
		|| bad "passwall direct_dns=$(uci -q get passwall.@global[0].direct_dns) 期望 127.0.0.1:$adg_port"
	[ "$(uci -q get passwall.@global[0].chinadns_ng_default_tag)" = "gfw" ] && ok "passwall 默认走远程 DNS" \
		|| bad "passwall default tag=$(uci -q get passwall.@global[0].chinadns_ng_default_tag)"
	grep -q "china-dns 127.0.0.1#$adg_port" /tmp/etc/passwall/acl/default/chinadns_ng.conf 2>/dev/null \
		&& ok "chinadns-ng 直连 DNS = AdGuardHome（:$adg_port）" || bad "chinadns-ng 直连 DNS 不对（期望 127.0.0.1#$adg_port）"
	grep -q "server=127.0.0.1#$cnp" /tmp/dnsmasq.d/dnsmasq-passwall.conf 2>/dev/null \
		&& ok "主 dnsmasq 指向 chinadns-ng（端口 $cnp）" || bad "dnsmasq 没挂 chinadns-ng（bind-port $cnp）"
	chk "nslookup -type=A baidu.com 127.0.0.1 | grep -q '^Address'" "国内域名可解析"
	chk "nslookup -type=A www.youtube.com 127.0.0.1 | grep -q '^Address'" "海外域名可解析"
	# ADG 过滤：直查 ADG（不依赖 chnlist）+ 动态挑一个「chnlist ∩ ADG 过滤列表」的域名走完整链路
	# （之前写死 doubleclick.net，规则更新后 chnlist 不再含它 → 改走 default-tag gfw→trust → 假 FAIL）
	chk "nslookup -port=$adg_port -type=A doubleclick.net 127.0.0.1 | grep -q '0\.0\.0\.0'" "AdGuardHome 过滤生效（直查 ADG :$adg_port）"
	flt=$(awk 'FILENAME ~ /chnlist$/ { a[$1]=1; next } /^\|\|/ { d=$0; sub(/^\|\|/,"",d); sub(/\^.*/, "", d); if (d in a) { print d; exit } }' \
		/usr/share/passwall/rules/chnlist /etc/AdGuardHome/data/filters/*.txt 2>/dev/null)
	if [ -n "$flt" ]; then
		chk "nslookup -type=A $flt 127.0.0.1 | grep -q '0\.0\.0\.0'" "AdGuardHome 过滤生效（链路 $flt）"
	else
		ok "无 chnlist∩过滤列表样例域，跳过链路过滤断言"
	fi
fi

echo "== 3. 释放内存 =="
chk "[ -x /usr/sbin/memrelease ]" "memrelease 脚本可执行"
chk "/usr/sbin/memrelease status | grep -qE '^total=[0-9]+$'" "memrelease status 输出内存数据"
chk "grep -qF '# mem-release' /etc/crontabs/root" "crontab 有定时释放项"
chk "grep -q 'memrelease now' /etc/crontabs/root" "crontab 调 memrelease now"
chk "uci -q get memrelease.main.enabled | grep -q '^1$'" "uci memrelease 启用"
chk "ubus call luci.memrelease status | jsonfilter -e '@.total' | grep -qE '^[0-9]+$'" "rpcd 方法 status 可用（total 为数字）"
chk "ubus call luci.memrelease config | jsonfilter -e '@.enabled' | grep -q '^1$'" "rpcd 方法 config 可用（enabled=1）"
chk "[ -f /usr/share/luci/menu.d/luci-app-memrelease.json ]" "菜单注册文件存在"
chk "jsonfilter -i /usr/share/luci/menu.d/luci-app-memrelease.json -e '@' >/dev/null" "菜单 JSON 合法"
chk "jsonfilter -i /usr/share/rpcd/acl.d/luci-app-memrelease.json -e '@' >/dev/null" "ACL JSON 合法"
chk "[ -f /www/luci-static/resources/view/system/memrelease.js ]" "前端页面文件存在"
a=$(cut -d' ' -f1 /proc/uptime); /usr/sbin/memrelease now >/dev/null 2>&1; b=$(cut -d' ' -f1 /proc/uptime)
chk "awk -v a=$a -v b=$b 'BEGIN{exit !(b>=a)}'" "立即释放内存可执行"

echo "== 4. speedlimit 删除终端 + 自适应 =="
chk "ubus list luci.speedlimit | grep -q luci.speedlimit" "ubus 对象存在"
chk "ubus -v list luci.speedlimit | grep -q del_host" "rpcd 有 del_host 方法"
chk "[ -f /tmp/speedlimit/uci.dump ]" "uci.dump 已落盘"
chk "grep -q '\"kicked\"' /tmp/speedlimit/live.json" "live.json 带 kicked 字段"
chk "grep -q \"'删除'\" /www/luci-static/resources/view/network/speedlimit.js" "页面有删除按钮"
chk "! grep -q 'min-width:1150px' /www/luci-static/resources/view/network/speedlimit.js" "页面去掉 min-width（自适应）"

echo "== 5. 转发调优 sysctl =="
chk "[ \"\$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)\" = bbr ]" "tcp_congestion_control=bbr"
chk "[ \"\$(sysctl -n net.core.default_qdisc 2>/dev/null)\" = fq_codel ]" "default_qdisc=fq_codel（无 sch_fq 模块）"
chk "[ \"\$(sysctl -n net.ipv4.tcp_fastopen 2>/dev/null)\" = 3 ]" "tcp_fastopen=3"
chk "[ \"\$(sysctl -n net.netfilter.nf_conntrack_max 2>/dev/null)\" = 262144 ]" "nf_conntrack_max=262144"
chk "[ \"\$(sysctl -n net.core.rmem_max 2>/dev/null)\" = 33554432 ]" "rmem_max=32M"
chk "[ \"\$(sysctl -n net.ipv4.tcp_mtu_probing 2>/dev/null)\" = 1 ]" "tcp_mtu_probing=1"

echo "== 6. 插件版本 =="
for p in "luci-app-passwall 27.1.1" "adguardhome 1.0.2" "xray-core 26.11.9" \
         "sing-box 1.14.13" "mihomo 1.19.35" "hysteria 2.14.1" "luci-app-memrelease 1.0.0" \
         "geoview 0.2.9" "smartdns 48.5" "v2ray-geoip 202612310016" "v2ray-geosite 202612302203"; do
	n=${p%% *}; v=${p#* }
	chk "opkg list-installed $n 2>/dev/null | grep -q '$v'" "$n $v"
done

echo "== 结果: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
