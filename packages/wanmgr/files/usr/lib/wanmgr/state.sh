#!/bin/sh
# Render /var/run/wanmgr/state.tsv into state.json.
#
# TSV columns, one line per (wan, family):
#   name  label  iface  device  primary  family  status  loss  rtt  since  detail
#
# Status values: ok | warn | fail | none (family not configured/has no address)

. /usr/lib/wanmgr/common.sh

wm_state_write() {
	local ts
	ts=$(date +%s)

	[ -f "$WM_TSV" ] || : > "$WM_TSV"

	jq -R -s --argjson ts "$ts" '
		def rank: if . == "fail" then 3 elif . == "warn" then 2 elif . == "ok" then 1 else 0 end;

		split("\n")
		| map(select(length > 0) | split("\t"))
		| map({
			name: .[0], label: .[1], iface: .[2], device: .[3],
			primary: (.[4] == "1"),
			fam: .[5], status: .[6],
			loss: ((.[7] // "0") | tonumber? // 0),
			rtt:  ((.[8] // "0") | tonumber? // 0),
			since: ((.[9] // "0") | tonumber? // 0),
			detail: (.[10] // "")
		})
		| group_by(.name)
		| map(
			. as $g
			| {
				name: $g[0].name,
				label: $g[0].label,
				iface: $g[0].iface,
				device: $g[0].device,
				primary: $g[0].primary,
				families: ($g | map({ key: .fam, value: {
					status: .status, loss: .loss, rtt: .rtt,
					since: .since, detail: .detail } }) | from_entries),
				overall: (
					[ $g[] | select(.status != "none") ]
					| if length == 0 then "none"
					  else (max_by(.status | rank) | .status)
					  end
				)
			}
		)
		| { ts: $ts, wans: . }
	' < "$WM_TSV" > "$WM_STATE.tmp" 2>/dev/null && mv "$WM_STATE.tmp" "$WM_STATE"
}
