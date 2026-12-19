#!/bin/sh
# v33 验收：上行限速对「走 passwall 代理（tproxy）的上传」也生效
#   - speedlimit 给配置了上传限速的主机在 prerouting 前段加 nft meter（按源 IP 丢包限速）
#   - 直连 HTB 仍然生效
#   sh tools/verify-v33.sh
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS  $*"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
chk() { if eval "$1" >/dev/null 2>&1; then ok "$2"; else bad "$2"; fi; }

echo "== 1. nft 上行兜底链 =="
chk "[ -f /usr/lib/speedlimit/nftup.awk ]" "nftup.awk 存在"
chk "nft list chain inet speedlimit ul_police | grep -q 'hook prerouting priority mangle - 5'" "ul_police 链挂在 prerouting 前段"
exp=$(uci -q get speedlimit.h_192_168_1_118.up)
if [ -n "$exp" ] && [ "$exp" != "0" ]; then
	chk "nft list chain inet speedlimit ul_police | grep -q 'ip saddr 192.168.1.118'" "限速主机 .118 有 nft meter 规则"
	chk "nft list chain inet speedlimit ul_police | grep -q 'limit rate over .* kbytes/second'" "meter 规则带字节速率限制"
else
	ok "当前没有上传限速主机，跳过规则断言"
fi
chk "nft list table inet speedlimit | grep -q 'set sl_u_'" "动态限速集合已建"

echo "== 2. 直连 HTB 仍生效（分类器在）=="
chk "tc filter show dev eth0 ingress | grep -q 'skbedit mark'" "LAN ingress skbedit 仍存在"
chk "tc filter show dev eth1 parent 20: | grep -q 'fw'" "WAN egress fw 分类仍存在"

echo "== 3. download 限速仍生效（原链路回归）=="
chk "tc class show dev eth0 | grep -q 'rate 1250Kbit ceil 5Mbit'" "eth0 限速类仍在（如有 5Mbit 主机）"

echo "== 结果: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
