# tcgen.awk — emit the per-host HTB classes and filters as one tc batch.
#
# rebuild_hosts() used to run ~15 tc processes per host (three LAN ports plus
# the WAN, each with class, qdisc and up to four filters). On a 16-host LAN
# that is ~240 execs every time the host set changes. tc -batch runs the same
# commands from one process.
#
# If the batch fails partway the caller falls back to the per-command loop, so
# a partially applied tree is always repaired.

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

function clamp(v, hi) { return ((v + 0) > (hi + 0)) ? (hi + 0) : (v + 0) }

BEGIN {
	gsub(/,/, " ", dl)
	gsub(/,/, " ", updev)
	n = split(dl, devs, " ")
	nu = split(updev, udevs, " ")
	td += 0; tu += 0
	id = 100

	# Truncate the outputs up front: an empty host list must leave an empty
	# batch, never the previous run's file, or tc -batch would rebuild classes
	# for hosts that are gone.
	printf "" > batch
	printf "" > ids

	while ((getline l < hosts) > 0) {
		split(l, f, "|")
		ip = f[3]
		if (ip == "") continue
		mac = tolower(f[2])
		name = f[4]; down = f[5]; up = f[6]; prio = f[7]; gd = f[8]; gu = f[9]; ip6 = f[10]
		key = f[1]

		# A matching time rule overrides the static limit while its window is open.
		if (hsched != "") {
			while ((getline h < hsched) > 0) {
				split(h, hf, "\t")
				if ((hf[1] != "" && hf[1] == ip) || (hf[2] != "" && tolower(hf[2]) == mac)) {
					split(hf[3], hv, " ")
					down = hv[1]; up = hv[2]
					break
				}
			}
			close(hsched)
		}

		rdk = kbit(down); ruk = kbit(up)
		gdk = kbit(gd);   guk = kbit(gu)

		if (gdk > 0) rate_dn = gdk
		else if (rdk > 0) rate_dn = int(rdk / 4)
		else rate_dn = int(td / 8)
		if (rate_dn < 100) rate_dn = 100
		ceil_dn = (rdk > 0) ? rdk : td
		ceil_dn = clamp(ceil_dn, td)
		rate_dn = clamp(rate_dn, ceil_dn)

		if (guk > 0) rate_up = guk
		else if (ruk > 0) rate_up = int(ruk / 4)
		else rate_up = int(tu / 8)
		if (rate_up < 100) rate_up = 100
		ceil_up = (ruk > 0) ? ruk : tu
		ceil_up = clamp(ceil_up, tu)
		rate_up = clamp(rate_up, ceil_up)

		if (prio == "0" || prio == "high") pn = 0
		else if (prio == "2" || prio == "low") pn = 2
		else pn = 1

		# downstream: LAN port egress, classified by destination
		for (i = 1; i <= n; i++) {
			d = devs[i]
			print "class add dev " d " parent " DL_H ":1 classid " DL_H ":" id \
				" htb rate " rate_dn "kbit ceil " ceil_dn "kbit prio " pn " burst 32k cburst 32k" > batch
			print "qdisc add dev " d " parent " DL_H ":" id " fq_codel" > batch
			print "filter add dev " d " parent " DL_H ": protocol ip prio 1 u32 match ip dst " ip "/32 flowid " DL_H ":" id > batch
			print "filter add dev " d " parent ffff: protocol ip prio 2 u32 match ip src " ip "/32 action skbedit mark " id > batch
			if (ip6 != "") {
				m = split(ip6, a6, ",")
				for (j = 1; j <= m; j++) {
					print "filter add dev " d " parent " DL_H ": protocol ipv6 prio 3 u32 match ip6 dst " a6[j] "/128 flowid " DL_H ":" id > batch
					print "filter add dev " d " parent ffff: protocol ipv6 prio 3 u32 match ip6 src " a6[j] "/128 action skbedit mark " id > batch
				}
			}
		}

		# upstream (router mode): WAN egress, classified by the mark set on LAN ingress
		for (i = 1; i <= nu; i++) {
			d = udevs[i]
			print "class add dev " d " parent " UP_H ":1 classid " UP_H ":" id \
				" htb rate " rate_up "kbit ceil " ceil_up "kbit prio " pn " burst 32k cburst 32k" > batch
			print "qdisc add dev " d " parent " UP_H ":" id " fq_codel" > batch
			print "filter add dev " d " parent " UP_H ": protocol ip prio 1 handle " id " fw flowid " UP_H ":" id > batch
		}

		# upstream (bypass / single-arm gateway mode): traffic leaves through the
		# same LAN port it came in from, so the per-host upload class lives on
		# the LAN port's DL_H tree (classid id+1000) and is matched by source IP.
		if (bypass == "1") {
			for (i = 1; i <= n; i++) {
				d = devs[i]
				print "class add dev " d " parent " DL_H ":1 classid " DL_H ":" (id + 1000) \
					" htb rate " rate_up "kbit ceil " ceil_up "kbit prio " pn " burst 32k cburst 32k" > batch
				print "qdisc add dev " d " parent " DL_H ":" (id + 1000) " fq_codel" > batch
				print "filter add dev " d " parent " DL_H ": protocol ip prio 2 u32 match ip src " ip "/32 flowid " DL_H ":" (id + 1000) > batch
			}
		}

		print key "|" id > ids
		id++
	}
	close(batch)
	close(ids)
}
