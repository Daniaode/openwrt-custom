#!/bin/sh
# v30 验收：AdGuardHome（redirect 53）+ PassWall 的 DNS 链路
#
#   LAN:53 -> iptables(ADG redirect) -> AdGuardHome:5553 -> 127.0.0.1:53 dnsmasq
#         -> chinadns-ng:15353（passwall 开着时） / ISP DNS（关着时）
#
#   sh tools/verify-v30.sh
#
# dns-stack-sync 用桩 uci 跑脚本本体；运行时断言只在服务真在跑时做。
PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS  $*"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
chk() { if eval "$1" >/dev/null 2>&1; then ok "$2"; else bad "$2"; fi; }

echo "== 1. dns-stack-sync 在位 =="
chk "[ -x /usr/sbin/dns-stack-sync ]" "脚本可执行"
sh -n /usr/sbin/dns-stack-sync 2>/dev/null && ok "语法通过" || bad "语法错误"

echo "== 2. 桩 uci 单测 =="
T=/tmp/v30-unit
rm -rf $T; mkdir -p $T/bin
cat > $T/bin/uci <<'UCI'
#!/bin/sh
[ "$1" = "-q" ] && shift
key="$*"
case "$key" in
	set\ *)
		echo "SET $key" >> /tmp/v30-unit/sets
		case "$key" in *dns_redirect=*) echo "${key##*=}" > /tmp/v30-unit/pw_dns_redirect ;; esac
		;;
	commit*) echo "COMMIT $key" >> /tmp/v30-unit/sets ;;
	*AdGuardHome\[0\].enabled)    echo "${STUB_ADG_ENABLED:-1}" ;;
	*AdGuardHome\[0\].redirect)   echo "${STUB_ADG_REDIRECT:-redirect}" ;;
	*AdGuardHome\[0\].configpath) echo "${STUB_ADG_CFG:-/tmp/v30-unit/AdGuardHome.yaml}" ;;
	*passwall.@global\[0\])        [ "${STUB_NO_PASSWALL:-0}" = "1" ] && exit 1; echo global ;;
	*passwall.@global\[0\].dns_redirect)
		if [ -f /tmp/v30-unit/pw_dns_redirect ]; then cat /tmp/v30-unit/pw_dns_redirect; else echo "${STUB_PW_DNSREDIR:-1}"; fi ;;
esac
exit 0
UCI
chmod +x $T/bin/uci

mkcfg() {
	cat > $T/AdGuardHome.yaml <<'YAML'
http:
  address: 0.0.0.0:3000
dns:
  upstream_dns:
    - 223.5.5.5
  port: 5553
YAML
}

# A) 坏配置：上游 223.5.5.5、passwall dns_redirect=1 -> 两处都改
mkcfg; : > $T/sets; rm -f $T/pw_dns_redirect
PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if grep -q '^    - 127.0.0.1:53$' $T/AdGuardHome.yaml && ! grep -q '223.5.5.5' $T/AdGuardHome.yaml; then
	ok "上游改成 127.0.0.1:53"
else
	bad "上游没改对"
fi
grep -q 'SET set passwall.@global\[0\].dns_redirect=0' $T/sets \
	&& ok "passwall dns_redirect 压回 0" || bad "没压回 dns_redirect=0"

# B) 幂等：再跑一次不该再写（桩 uci 记住了上一次 set 的值）
: > $T/sets
PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
[ -s $T/sets ] && bad "重复执行仍写配置" || ok "幂等（已收敛不再写）"

# C) AdGuardHome 未启用 / 非 redirect 模式 -> 什么都不动
mkcfg; : > $T/sets; rm -f $T/pw_dns_redirect
STUB_ADG_ENABLED=0 PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if [ -s $T/sets ] || grep -q '127.0.0.1:53' $T/AdGuardHome.yaml; then
	bad "AdGuardHome 未启用却改了配置"
else
	ok "AdGuardHome 未启用时不动配置"
fi
: > $T/sets
STUB_ADG_REDIRECT=dnsmasq-upstream PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if [ -s $T/sets ] || grep -q '127.0.0.1:53' $T/AdGuardHome.yaml; then
	bad "非 redirect 模式却改了配置"
else
	ok "非 redirect 模式不动配置"
fi

# D) 没装 passwall -> 只改上游，不去碰不存在的 uci 段
mkcfg; : > $T/sets; rm -f $T/pw_dns_redirect
STUB_NO_PASSWALL=1 PATH=$T/bin:$PATH sh /usr/sbin/dns-stack-sync >/dev/null 2>&1
if grep -q '^    - 127.0.0.1:53$' $T/AdGuardHome.yaml && [ ! -s $T/sets ]; then
	ok "无 passwall 时只改上游"
else
	bad "无 passwall 时行为不对"
fi

echo "== 3. 运行时 DNS 链路 =="
adg_en=$(uci -q get AdGuardHome.AdGuardHome.enabled)
adg_rd=$(uci -q get AdGuardHome.AdGuardHome.redirect)
if [ "$adg_en" = "1" ] && [ "$adg_rd" = "redirect" ]; then
	cfg=$(uci -q get AdGuardHome.AdGuardHome.configpath)
	[ -n "$cfg" ] || cfg=/etc/AdGuardHome.yaml
	if [ -f "$cfg" ]; then
		up=$(awk '/^  upstream_dns:/{inb=1;next} inb&&/^    - /{print;next} inb{exit}' "$cfg")
		[ "$up" = "    - 127.0.0.1:53" ] && ok "AdGuardHome 上游 = 127.0.0.1:53" \
			|| bad "AdGuardHome 上游 = [$up]"
	else
		ok "AdGuardHome 还没有 yaml，跳过上游检查"
	fi
	iptables -t nat -S PREROUTING 2>/dev/null | grep -q -- '--dport 53 -j REDIRECT --to-ports' \
		&& ok "iptables 有 53 -> AdGuardHome 重定向" || bad "没有 AdGuardHome 的 53 重定向"
else
	ok "AdGuardHome 未启用或非 redirect 模式，跳过链路检查"
fi

if [ -x /etc/init.d/passwall ]; then
	[ "$(uci -q get passwall.@global[0].dns_redirect)" = "0" ] \
		&& ok "passwall dns_redirect=0" \
		|| bad "passwall dns_redirect=$(uci -q get passwall.@global[0].dns_redirect)"
	if [ "$(uci -q get passwall.@global[0].enabled)" = "1" ] && pidof chinadns-ng >/dev/null 2>&1; then
		nft list chain inet passwall PSW_DNS 2>/dev/null | grep -q 'redirect to' \
			&& bad "PSW_DNS 仍在劫持 LAN:53" || ok "PSW_DNS 不再劫持 LAN:53"
		cnp=$(awk '/^bind-port /{print $2; exit}' /tmp/etc/passwall/acl/default/chinadns_ng.conf 2>/dev/null); cnp=${cnp:-15353}
		grep -q "server=127.0.0.1#$cnp" /tmp/dnsmasq.d/dnsmasq-passwall.conf 2>/dev/null \
			&& ok "主 dnsmasq 已指向 chinadns-ng" || bad "主 dnsmasq 没挂到 chinadns-ng"
	else
		ok "passwall 未启用/未运行，跳过 nft 与 dnsmasq 检查"
	fi
else
	ok "镜像未装 passwall"
fi

# 从 LAN 侧发一次真实查询（没有 netns 就跳过）
if ip netns list 2>/dev/null | grep -q lantest; then
	ip netns exec lantest ip -4 addr show veth-cli 2>/dev/null | grep -q 192.168.1.50 \
		|| ip netns exec lantest ip addr add 192.168.1.50/24 dev veth-cli 2>/dev/null
	# 被墙域名：经过 chinadns-ng 才能拿到真实 IP，绕过去就是污染地址
	y=$(ip netns exec lantest nslookup -type=A www.youtube.com 192.168.1.1 2>&1)
	echo "$y" | grep -q '^Address: ' \
		&& ok "LAN 侧解析 www.youtube.com 有结果" || bad "LAN 侧解析失败"
	echo "$y" | grep -q '69\.171\.235\.22' \
		&& bad "拿到污染 IP（AdGuardHome 绕过了 chinadns-ng）" \
		|| ok "不是污染 IP"
	# 广告域名：AdGuardHome 拦下（0.0.0.0），绕过去会是真实地址
	d=$(ip netns exec lantest nslookup -type=A doubleclick.net 192.168.1.1 2>&1)
	echo "$d" | grep -q '0\.0\.0\.0' \
		&& ok "AdGuardHome 过滤生效（doubleclick.net -> 0.0.0.0）" \
		|| bad "AdGuardHome 过滤没生效"
else
	ok "没有 lantest netns，跳过 LAN 侧查询"
fi

echo "== 结果: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
