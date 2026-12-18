# live.awk — render live.json in one process.
#
# json_hosts() forked seven times per host: id lookup, two rate lookups, usage,
# online check, connection count, schedule lookup. That is ~110 execs per sync
# tick on a 16-host LAN, all to print one line of JSON.

function esc(s) {
	gsub(/\\/, "\\\\", s)
	gsub(/"/, "\\\"", s)
	return s
}

BEGIN {
	while ((getline l < ids) > 0) { split(l, f, "|"); if (f[2] != "") id[f[1]] = f[2] }
	while ((getline l < rdl) > 0) { split(l, f, " "); rate_dn[f[1]] = f[2] }
	while ((getline l < rup) > 0) { split(l, f, " "); rate_up[f[1]] = f[2] }
	while ((getline l < usage) > 0) {
		split(l, f, "|")
		s = f[2] + f[3]
		if (!(f[1] in usum) || s > usum[f[1]]) { usum[f[1]] = s; u2[f[1]] = f[2]; u3[f[1]] = f[3] }
	}
	while ((getline l < conn) > 0) { split(l, f, " "); nconn[f[1]] = f[2] }
	while ((getline l < arp) > 0) {
		if (l ~ /^IP address/) continue
		split(l, f, " ")
		if (f[1] != "") online[f[1]] = 1
	}
	# Kick list from the uci dump: a kicked host is still in the ARP table
	# (the kick drops its IP packets, not its ARP entry), so ARP alone keeps
	# reporting it as online. Anything whose kick has not expired counts as
	# kicked and therefore offline.
	while ((getline l < uci) > 0) {
		if (l !~ /^speedlimit\./) continue
		sub(/^speedlimit\./, "", l)
		p = index(l, "=")
		if (p < 2) continue
		lhs = substr(l, 1, p - 1)
		rhs = substr(l, p + 1)
		gsub(/^'/, "", rhs); gsub(/'$/, "", rhs)
		d = index(lhs, ".")
		if (!d) { typ[lhs] = rhs; continue }
		s = substr(lhs, 1, d - 1)
		o = substr(lhs, d + 1)
		v[s, o] = rhs
	}
	for (s in typ) {
		if (typ[s] != "kick") continue
		u = v[s, "until"] + 0
		if (u > now) {
			if (v[s, "ip"] != "") kip[v[s, "ip"]] = 1
			if (v[s, "mac"] != "") kmac[tolower(v[s, "mac"])] = 1
		}
	}
	while ((getline l < hsched) > 0) {
		split(l, f, "\t")
		if (f[1] != "") hs_ip[f[1]] = 1
		if (f[2] != "") hs_mac[tolower(f[2])] = 1
	}

	printf "{\"ts\":%d,\"total_down\":\"%s\",\"total_up\":\"%s\",", now, esc(td), esc(tu)
	printf "\"up_perip\":true,\"wan\":\"%s\",", esc(wan)
	printf "\"mwan3\":%s,", ((mw3 + 0) ? "true" : "false")
	printf "\"lan_cidr\":\"%s\",", esc(cidr)
	printf "\"hosts\":["

	first = 1
	while ((getline l < hosts) > 0) {
		n = split(l, f, "|")
		if (n < 3 || f[3] == "") continue
		key = f[1]; mac = f[2]; ip = f[3]; name = f[4]
		down = f[5]; up = f[6]; prio = f[7]; gd = f[8]; gu = f[9]; ip6 = f[10]

		if (!first) printf ","
		first = 0

		k = tolower(mac)
		kicked = ((ip in kip) || (k in kmac)) ? 1 : 0
		printf "{\"key\":\"%s\",\"mac\":\"%s\",\"ip\":\"%s\",\"ip6\":\"%s\",\"name\":\"%s\",", \
			esc(key), esc(mac), esc(ip), esc(ip6), esc(name)
		printf "\"down\":\"%s\",\"up\":\"%s\",\"prio\":\"%s\",\"gd\":\"%s\",\"gu\":\"%s\",", \
			esc(down), esc(up), esc(prio), esc(gd), esc(gu)
		printf "\"id\":\"%s\",", esc(id[key] != "" ? id[key] : "0")
		printf "\"rate_down\":%d,\"rate_up\":%d,", rate_dn[key] + 0, rate_up[key] + 0
		printf "\"bytes_down\":%d,\"bytes_up\":%d,", u2[key] + 0, u3[key] + 0
		printf "\"online\":%s,\"kicked\":%s,\"conn\":%d,\"sched\":%d}", \
			((ip in online) && !kicked) ? "true" : "false", kicked ? "true" : "false", \
			nconn[ip] + 0, ((ip in hs_ip) || (k in hs_mac)) ? 1 : 0
	}
	printf "]}\n"
}
