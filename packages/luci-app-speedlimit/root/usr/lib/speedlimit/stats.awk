# stats.awk — recompute per-host rates and cumulative usage in one process.
#
# sync_stats() used to run five awks per host (four counter lookups plus the
# usage lookup). With 16 hosts that is 80 execs per sync tick just to subtract
# two numbers. All the inputs are tiny; read them once here.

BEGIN {
	while ((getline l < ids) > 0) {
		split(l, f, "|")
		if (f[2] != "") id[f[1]] = f[2]
	}
	while ((getline l < dln) > 0) { split(l, f, " "); cdl[f[1]] += f[2] }
	while ((getline l < dlp) > 0) { split(l, f, " "); pdl[f[1]] += f[2] }
	while ((getline l < upn) > 0) { split(l, f, " "); cup[f[1]] += f[2] }
	while ((getline l < upp) > 0) { split(l, f, " "); pup[f[1]] += f[2] }

	# Cumulative usage: same key may appear twice; the largest sum wins, which
	# is what usage_norm() did with a whole extra awk pass.
	while ((getline l < usage) > 0) {
		split(l, f, "|")
		s = f[2] + f[3]
		if (!(f[1] in usum) || s > usum[f[1]]) { usum[f[1]] = s; uline[f[1]] = l }
	}

	for (k in id) {
		i = id[k]
		d = cdl[i] - pdl[i]
		if (d < 0) d = cdl[i]          # counter reset (tree rebuild)
		u = cup[i] - pup[i]
		if (u < 0) u = cup[i]

		bd = uline[k] ? substr(uline[k], index(uline[k], "|") + 1) : ""
		bdo = bd; sub(/\|.*/, "", bdo); bdo += 0
		bup = bd; sub(/^[^|]*\|/, "", bup); bup += 0

		printf "%s|%d|%d\n", k, bdo + d, bup + u > unew
		printf "%s %d\n", k, int(d / dt) > rdl
		printf "%s %d\n", k, int(u / dt) > rup
	}

	# Keys that no longer have a class keep their history.
	for (k in uline) if (!(k in id)) print uline[k] > unew

	close(unew); close(rdl); close(rup)
}
