# hosts.awk — build the host table in ONE process.
#
# build_host_list() used to fork per host: uci per option, ip -6 neigh + awk +
# tr + sed per host for IPv6, three tr + three jsonfilter per host for the
# name, plus one awk per name source. On a 16-host LAN that was ~700 execs
# every sync tick, which on a single vCPU is the dominant load.
#
# Every source here is small (uci dump, ARP, leases, neighbour table, host
# hints), so the whole build is read in BEGIN and emitted once.

function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function lc(s)   { return tolower(s) }
function unq(s)  { gsub(/^'/, "", s); gsub(/'$/, "", s); return s }

function ip2int(a,   o) {
	split(a, o, ".")
	if (o[1] == "" || o[4] == "") return -1
	return o[1]*16777216 + o[2]*65536 + o[3]*256 + o[4]
}

# Insertion sort: the lists are a few dozen entries, this is cheaper than
# piping through sort(1) and it keeps the ordering deterministic, which the
# rebuild signature depends on.
function sortstr(a, n,   i, j, v) {
	for (i = 2; i <= n; i++) {
		v = a[i]; j = i - 1
		while (j >= 1 && a[j] > v) { a[j+1] = a[j]; j-- }
		a[j+1] = v
	}
}

BEGIN {
	# ---------------------------------------------------------------- uci
	while ((getline l < uci) > 0) {
		if (l !~ /^speedlimit\./) continue
		sub(/^speedlimit\./, "", l)
		p = index(l, "=")
		if (p < 2) continue
		lhs = substr(l, 1, p - 1)
		rhs = unq(substr(l, p + 1))
		d = index(lhs, ".")
		if (!d) { typ[lhs] = rhs; continue }
		s = substr(lhs, 1, d - 1)
		o = substr(lhs, d + 1)
		if (!(s in seen_sec)) { seen_sec[s] = 1; seclist[++nsec] = s }
		v[s, o] = rhs
	}

	# ---------------------------------------------------------------- hidden
	# 被「删除」的终端：ip|mac|until。抑制 ARP/KNOWN/配置来源的行，避免在线主机
	# 删了又被 ARP 立刻带回来；一旦它重新拿到 DHCP 租约（见下）就撤销隐藏。
	while ((getline l < hidden) > 0) {
		n = split(l, f, "|")
		if (n < 3) continue
		if (f[3] + 0 <= now) continue
		if (f[1] != "") hid_ip[f[1]] = 1
		if (f[2] != "" && f[2] != "?") hid_mac[lc(f[2])] = 1
	}
	close(hidden)

	# ---------------------------------------------------------------- leases
	while ((getline l < leases) > 0) {
		n = split(l, f, " ")
		if (n < 4) continue
		# 新的 DHCP 租约出现：主机重新上线，撤销删除隐藏
		if ((f[3] in hid_ip) || (lc(f[2]) in hid_mac)) {
			delete hid_ip[f[3]]; delete hid_mac[lc(f[2])]
		}
		if (f[4] != "*" && !(f[3] in lname)) lname[f[3]] = f[4]
		if (f[2] != "" && !(f[3] in lmac)) lmac[f[3]] = lc(f[2])
	}

	# ---------------------------------------------------------------- ARP
	while ((getline l < arp) > 0) {
		if (l ~ /^IP address/) continue
		n = split(l, f, " ")
		if (n < 4) continue
		if (f[4] == "00:00:00:00:00:00") continue
		arp_mac[f[1]] = lc(f[4])
	}

	# ---------------------------------------------------------------- host hints
	# Pretty-printed by ubus: one field per line, so the current MAC object is
	# tracked line by line. Keys are upper-case MACs.
	while ((getline l < hints) > 0) {
		if (match(l, /^[ \t]*"[0-9A-Fa-f:]{17}"/)) {
			cur = lc(substr(l, RSTART, RLENGTH))
			gsub(/[ \t"]/, "", cur)
			inmac = 1
			continue
		}
		if (inmac && l ~ /"name"[ \t]*:[ \t]*"/) {
			t = l
			sub(/.*"name"[ \t]*:[ \t]*"/, "", t)
			sub(/".*/, "", t)
			if (t != "") hname[cur] = t
		}
		if (inmac && l ~ /^[ \t]*\}[,]?[ \t]*$/) inmac = 0
	}

	# ---------------------------------------------------------------- IPv6 neighbours
	while ((getline l < neigh) > 0) {
		n = split(l, f, " ")
		if (n < 2) continue
		a6 = f[1]
		if (a6 !~ /:/ || a6 ~ /^fe80/) continue
		m = ""
		for (i = 2; i < n; i++) if (f[i] == "lladdr") { m = lc(f[i+1]); break }
		if (m == "") continue
		# busybox awk creates the array element when it sees the assignment
		# target, so "a[i] = (i in a) ? a[i] ..." always takes the true branch.
		if (m in v6) v6[m] = v6[m] "," a6
		else v6[m] = a6
	}

	# ---------------------------------------------------------------- retention
	# Offline hosts stay in the table for `keep` seconds so ARP jitter does not
	# rebuild the HTB tree; carry them forward from the previous KNOWN file.
	while ((getline l < known) > 0) {
		n = split(l, f, "|")
		if (n < 5) continue
		if (f[4] == "") continue
		if (f[5] + keep <= now) continue
		klist[++nk] = l
	}

	# ---------------------------------------------------------------- emit
	# 1) configured hosts, in config order
	down_i = 0
	for (i = 1; i <= nsec; i++) {
		s = seclist[i]
		if (typ[s] != "host") continue
		ip = v[s, "ip"]
		if (ip2int(ip) < 0) continue
		mac = v[s, "mac"]
		if (mac == "" || mac == "?") mac = (ip in arp_mac) ? arp_mac[ip] : "?"
		key = (mac != "" && mac != "?") ? mac : "ip:" ip
		if (key in seenkey) continue
		if (ip in seenip) continue
		seenkey[key] = 1; seenip[ip] = 1
		emit(key, mac, ip, v[s, "name"], v[s, "down"], v[s, "up"], v[s, "prio"],
		     (v[s, "guarantee_down"] != "" ? v[s, "guarantee_down"] : v[s, "gd"]),
		     (v[s, "guarantee_up"]   != "" ? v[s, "guarantee_up"]   : v[s, "gu"]), 1)
	}

	# 2) discovered hosts: leases first, then ARP, deduped and sorted by MAC|IP
	dn = 0
	for (ip in lname) {
		m = (ip in arp_mac) ? arp_mac[ip] : ((ip in lmac) ? lmac[ip] : "")
		if (m == "") continue
		dis[++dn] = m "|" ip "|" lname[ip]
	}
	for (ip in arp_mac) {
		if (ip in lname) continue
		dis[++dn] = arp_mac[ip] "|" ip "|"
	}
	sortstr(dis, dn)
	split(cidr, cinfo, "/")
	cbits = cinfo[2] + 0
	cnet = ip2int(cinfo[1])
	csz = 2 ^ (32 - cbits)
	for (i = 1; i <= dn; i++) {
		split(dis[i], f, "|")
		mac = f[1]; ip = f[2]; nm = f[3]
		if (ip2int(ip) < 0) continue
		if (cidr != "" && cbits > 0 && int(ip2int(ip) / csz) != int(cnet / csz)) continue
		key = mac
		if (key in seenkey) continue
		if (ip in seenip) continue
		seenkey[key] = 1; seenip[ip] = 1
		emit(key, mac, ip, nm, "", "", "", "", "", 0)
	}

	# 3) offline hosts still inside the retention window
	for (i = 1; i <= nk; i++) {
		split(klist[i], f, "|")
		key = f[1]; mac = f[2]; ip = f[3]; nm = f[4]
		if (key in seenkey) continue
		if (ip in seenip) continue
		seenkey[key] = 1; seenip[ip] = 1
		emit(key, mac, ip, nm, "", "", "", "", "", 1)
	}

	close(out)
	close(kout)
}

function emit(key, mac, ip, name, down, up, prio, gd, gu, asis,   nm, k) {
	# 删除后的隐藏窗口内不出现在表里
	if ((ip in hid_ip) || (mac != "" && mac != "?" && (lc(mac) in hid_mac))) return
	# Name precedence, same as host_name(): an operator override wins, then
	# the host-hints record, then the caller's name (DHCP lease), then the IP.
	nm = name
	k = (mac != "" && mac != "?") ? lc(mac) : ""
	if (!asis) {
		if (k != "" && (k in hname)) nm = hname[k]
		else if (nm == "" && (ip in lname)) nm = lname[ip]
	} else if (nm == "" && k != "" && (k in hname)) nm = hname[k]
	if (nm == "") nm = ip
	if (down == "") down = "0"
	if (up == "") up = "0"
	if (prio == "") prio = "1"
	if (gd == "") gd = "0"
	if (gu == "") gu = "0"
	k = (mac != "" && mac != "?") ? lc(mac) : ""
	print key "|" mac "|" ip "|" nm "|" down "|" up "|" prio "|" gd "|" gu "|" ((k != "" && (k in v6)) ? v6[k] : "") > out
	print key "|" mac "|" ip "|" nm "|" now > kout
}
