# nftup.awk — 上行「代理路径」兜底限速：按源 IP 的 nft 令牌桶（police）。
#
# 为什么需要：tc 的上行限速靠 LAN 口 ingress 打 skb mark，再到 WAN 口 egress 的
# HTB 按 mark/fw 分类。走 passwall 代理（tproxy）的上传由路由器本地代理进程重新
# 发出（mark=0x50005731），每主机 mark 丢失 → 落到 HTB 默认类 → 不限速（下载不受
# 影响：下行按 LAN 口 egress 的目的 IP 分类，代理回来的包仍料到同一个类）。
#
# 这里对「配置了上行限速」的主机在 prerouting 前段（priority -155，先于 passwall
# 的 mangle - 1）按源 IP 做一次 meter 限速：超速丢包，TCP 自己回落。直连流量本来
# 还有 HTB 整形，两道一起在同一个限速附近；代理流量靠这道兜住。
#
# 输出给 `nft -f`：先 flush 链，再逐主机加规则。取值为 ceil_up（down/up 的 up，
# 或定时规则 gu）：与 tc 侧一致——up 的 ceil 就是 up 本身。
function kbit(v,   p, a, b) {
	if (v == "") return 0
	p = index(v, ".")
	if (p) {
		a = substr(v, 1, p - 1) + 0
		b = substr(v, p + 1) "000"
		b = substr(b, 1, 3) + 0
		return a * 1000 + b
	}
	return v * 1000
}

BEGIN {
	id = 100
	print "flush chain inet " tbl " " chain
	while ((getline l < hosts) > 0) {
		split(l, f, "|")
		ip = f[3]
		if (ip == "") continue
		mac = tolower(f[2])
		up = f[6]; gu = f[9]

		# 定时限速窗口打开时与 tcgen.awk 一样用窗口内的 up 覆盖
		if (hsched != "") {
			while ((getline h < hsched) > 0) {
				split(h, hf, "\t")
				if ((hf[1] != "" && hf[1] == ip) || (hf[2] != "" && tolower(hf[2]) == mac)) {
					split(hf[3], hv, " ")
					up = hv[2]
					break
				}
			}
			close(hsched)
		}

		ruk = kbit(up); guk = kbit(gu)
		lim = (guk > 0) ? guk : ruk
		if (lim > 0) {
			kb = int(lim / 8)
			if (kb < 1) kb = 1
			burst = int(kb / 4)
			if (burst < 4) burst = 4
			printf "add rule inet %s %s ip saddr %s meter sl_u_%d { ip saddr limit rate over %d kbytes/second burst %d kbytes } drop\n", \
				tbl, chain, ip, id, kb, burst
		}
		id++
	}
	close(hosts)
}
