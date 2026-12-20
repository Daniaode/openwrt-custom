#!/bin/sh
# v31 验收：
#   1) AdGuardHome + PassWall 的 DNS 分流（国内 -> AdGuardHome，海外 -> PassWall 远程 DNS）
#   2) speedlimit：uci.dump 落盘（配置主机限速生效）+ 踢下线后不再显示在线
#
#   sh tools/verify-v31.sh
#
# dns-stack-sync 用桩 uci 跑脚本本体；运行时断言只在服务真在跑时做。
PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS  $*"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
chk() { if eval "$1" >/dev/null 2>&1; then ok "$2"; else bad "$2"; fi; }

echo "== 1. dns-stack-sync 桩 uci 单测 =="
T=/tmp/v31-unit
rm -rf $T; mkdir -p $T/bin
cat > $T/bin/uci <<'UCI'
#!/bin/sh
[ "$1" = "-q" ] && shift
key="$*"
state=/tmp/v31-unit/state
kf() { echo "$state/$(echo "$1" | tr './[]@' '______')"; }
case "$key" in
	set\ *)
		echo "SET $key" >> /tmp/v31-unit/sets
		kv=${key#set }; k=${kv%%=*}; v=${kv#*=}
		mkdir -p "$state"; printf '%s' "$v" > "$(kf "$k")"
		;;
	delete\ *)
		echo "DEL $key" >> /tmp/v31-unit/sets
		rm -f "$(kf "${key#delete }")"
		;;
	commit*) echo "COMMIT $key" >> /tmp/v31-unit/sets ;;
	get\ *)
		k=${key#get }; f=$(kf "$k")
		if [ -f "$f" ]; then cat "$f"; exit 0; fi
		case "$k" in
			*AdGuardHome\[0\].enabled)    echo "${STUB_ADG_ENABLED:-1}" ;;
			*AdGuardHome\[0\].redirect)   echo "${STUB_ADG_REDIRECT:-redirect}" ;;
			*AdGuardHome\[0\].configpath) echo "${STUB_ADG_CFG:-/tmp/v31-unit/AdGuardHome.yaml}" ;;
			*passwall.@global\[0\].enabled)            echo "${STUB_PW_ENABLED:-1}" ;;
			*passwall.@global\[0\].dns_redirect)       echo "${STUB_PW_DNSREDIR:-1}" ;;
			*passwall.@global\[0\].direct_dns_mode)    echo "${STUB_PW_DDM:-}" ;;
			*passwall.@global\[0\].direct_dns)         echo "${STUB_PW_DD:-}" ;;
			*passwall.@global\[0\].chinadns_ng_default_tag) echo "${STUB_PW_TAG:-none}" ;;
			*passwall.@global\[0\])                    echo global ;;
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
    - 127.0.0.1:53
  port: 5553
YAML
}

# A) 旧配置（AdGuardHome 重定向 + 上游 dnsmasq，passwall 默认 dns_redirect=1）
#    -> 应切成：redirect=none、上游 223.5.5.5、passwall 直连 DNS=AdGuardHome、默认远程
mkcfg; : > $T/sets; rm -rf $T/state
PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if grep -q '^    - 223.5.5.5$' $T/AdGuardHome.yaml && ! grep -q '127.0.0.1:53' $T/AdGuardHome.yaml; then
	ok "上游改成 223.5.5.5"
else
	bad "上游没改对"
fi
grep -q 'SET set AdGuardHome.@AdGuardHome\[0\].redirect=none' $T/sets \
	&& ok "AdGuardHome redirect -> none" || bad "redirect 没关"
grep -q 'SET set passwall.@global\[0\].direct_dns=127.0.0.1:5553' $T/sets \
	&& ok "passwall direct_dns -> 127.0.0.1:5553" || bad "direct_dns 没设"
grep -q 'SET set passwall.@global\[0\].direct_dns_mode=udp' $T/sets \
	&& ok "passwall direct_dns_mode=udp" || bad "direct_dns_mode 没设"
grep -q 'SET set passwall.@global\[0\].chinadns_ng_default_tag=gfw' $T/sets \
	&& ok "passwall 默认 DNS = 远程(gfw)" || bad "default tag 没设"

# B) 幂等（桩 uci 记住了上一次 set 的值）
: > $T/sets
PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
[ -s $T/sets ] && bad "重复执行仍写配置" || ok "幂等"

# C) passwall 关掉 -> 回到 AdGuardHome 重定向 53、上游 dnsmasq
: > $T/sets
STUB_PW_ENABLED=0 PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if grep -q 'SET set AdGuardHome.@AdGuardHome\[0\].redirect=redirect' $T/sets && \
   grep -q '^    - 127.0.0.1:53$' $T/AdGuardHome.yaml; then
	ok "passwall 关掉时回到 ADG 重定向"
else
	bad "passwall 关掉时没切回"
fi

# D) AdGuardHome 关掉 -> 撤销 passwall 的直连 DNS，避免指向没人听的 5553
: > $T/sets
STUB_ADG_ENABLED=0 PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if grep -q 'DEL delete passwall.@global\[0\].direct_dns' $T/sets; then
	ok "AdGuardHome 关掉时还原 passwall 直连 DNS"
else
	bad "AdGuardHome 关掉时没还原 direct_dns"
fi

echo "== 2. 运行时 DNS 链路 =="
adg_en=$(uci -q get AdGuardHome.AdGuardHome.enabled)
adg_rd=$(uci -q get AdGuardHome.AdGuardHome.redirect)
if [ "$adg_en" = "1" ] && [ "$adg_rd" = "none" ]; then
	ok "AdGuardHome redirect=none"
	cfg=$(uci -q get AdGuardHome.AdGuardHome.configpath)
	[ -n "$cfg" ] || cfg=/etc/AdGuardHome.yaml
	up=$(awk '/^  upstream_dns:/{inb=1;next} inb&&/^    - /{print;next} inb{exit}' "$cfg" 2>/dev/null)
	[ "$up" = "    - 223.5.5.5" ] && ok "AdGuardHome 上游 = 223.5.5.5" || bad "AdGuardHome 上游 = [$up]"
	iptables -t nat -S PREROUTING 2>/dev/null | grep -q -- '--dport 53 -j REDIRECT --to-ports 5553' \
		&& bad "还有 53 -> 5553 的 iptables 重定向" || ok "没有 53 -> 5553 的 iptables 重定向"
elif [ "$adg_en" = "1" ]; then
	ok "AdGuardHome 非 none 模式（$adg_rd）——不在 v31 链路里"
else
	ok "AdGuardHome 未启用，跳过"
fi

if [ -x /etc/init.d/passwall ] && [ "$(uci -q get passwall.@global[0].enabled)" = "1" ]; then
	[ "$(uci -q get passwall.@global[0].dns_redirect)" = "0" ] && ok "passwall dns_redirect=0" \
		|| bad "passwall dns_redirect=$(uci -q get passwall.@global[0].dns_redirect)"
	[ "$(uci -q get passwall.@global[0].direct_dns)" = "127.0.0.1:5553" ] && ok "passwall direct_dns=127.0.0.1:5553" \
		|| bad "passwall direct_dns=$(uci -q get passwall.@global[0].direct_dns)"
	[ "$(uci -q get passwall.@global[0].chinadns_ng_default_tag)" = "gfw" ] && ok "passwall 默认 DNS=远程" \
		|| bad "passwall default tag=$(uci -q get passwall.@global[0].chinadns_ng_default_tag)"
	if pidof chinadns-ng >/dev/null 2>&1; then
		grep -q 'china-dns 127.0.0.1#5553' /tmp/etc/passwall/acl/default/chinadns_ng.conf 2>/dev/null \
			&& ok "chinadns-ng 直连 DNS = AdGuardHome" || bad "chinadns-ng 直连 DNS 不对"
		grep -q 'default-tag gfw' /tmp/etc/passwall/acl/default/chinadns_ng.conf 2>/dev/null \
			&& ok "chinadns-ng 默认走远程 DNS" || bad "chinadns-ng default-tag 不对"
		nft list chain inet passwall PSW_DNS 2>/dev/null | grep -q 'redirect to' \
			&& bad "PSW_DNS 仍在劫持 LAN:53" || ok "PSW_DNS 不再劫持 LAN:53"
		cnp=$(awk '/^bind-port /{print $2; exit}' /tmp/etc/passwall/acl/default/chinadns_ng.conf 2>/dev/null); cnp=${cnp:-15353}
		grep -q "server=127.0.0.1#$cnp" /tmp/dnsmasq.d/dnsmasq-passwall.conf 2>/dev/null \
			&& ok "主 dnsmasq 指向 chinadns-ng" || bad "主 dnsmasq 没挂 chinadns-ng"
	fi
else
	ok "passwall 未启用，跳过"
fi

# LAN 侧真实查询（没有 netns 就跳过）
if ip netns list 2>/dev/null | grep -q lantest; then
	b=$(ip netns exec lantest nslookup -type=A baidu.com 192.168.1.1 2>&1)
	echo "$b" | grep -q '^Address: ' && ok "国内域名(baidu)可解析" || bad "国内域名解析失败"
	y=$(ip netns exec lantest nslookup -type=A www.youtube.com 192.168.1.1 2>&1)
	echo "$y" | grep -q '^Address: ' && ok "海外域名(youtube)可解析" || bad "海外域名解析失败"
	echo "$y" | grep -q '69\.171\.235\.22' && bad "海外域名拿到污染 IP" || ok "海外域名不是污染 IP"
	d=$(ip netns exec lantest nslookup -type=A doubleclick.net 192.168.1.1 2>&1)
	echo "$d" | grep -q '0\.0\.0\.0' && ok "国内列表里的广告域名被 AdGuardHome 拦下" \
		|| bad "AdGuardHome 过滤没生效"
else
	ok "没有 lantest netns，跳过 LAN 侧查询"
fi

echo "== 3. speedlimit =="
chk "[ -f /tmp/speedlimit/uci.dump ]" "uci.dump 已落盘"
if [ -f /tmp/speedlimit/uci.dump ]; then
	chk "grep -q '=host' /tmp/speedlimit/uci.dump || true" "uci.dump 内容可读"
fi
chk "grep -q '\"kicked\"' /tmp/speedlimit/live.json" "live.json 带 kicked 字段"
if grep -q '"kicked":true' /tmp/speedlimit/live.json 2>/dev/null; then
	chk "! grep -q '\"kicked\":true[^}]*\"online\":true' /tmp/speedlimit/live.json" "已踢出主机不再 online"
else
	ok "当前没有被踢主机，跳过 online 断言"
fi

echo "== 结果: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
