#!/bin/sh
# Load balancing across several WANs, distributed per connection.
#
# Mechanism: one multipath default route in a dedicated table, and an ip rule
# that steers traffic *arriving from the LAN* into that table.
#
#   table 100 (v4) / 106 (v6)   multipath default
#   prio  950                   iif <lan device> -> table 100/106
#
# Distribution is per flow, not per packet: the kernel hashes the 5-tuple, so
# one TCP stream always uses one path.  To get that the L4 hash policy has to
# be on (sysctl net.ipv4.fib_multipath_hash_policy=1) -- see sysctl.sh.
#
# Locally generated traffic keeps using the main table on purpose: the router's
# own DNS/NTP does not need to be spread over links.

. /usr/lib/wanmgr/common.sh

WM_BAL_T4=100
WM_BAL_T6=106
WM_BAL_PRIO=950
WM_EXC_PRIO=800
WM_EXC_MAX=60

# Devices that belong to the lan zone, i.e. the ones whose traffic we balance.
wm_lan_devs() {
	local sec net dev

	{
	for sec in $(uci -q show firewall 2>/dev/null | sed -n 's/^firewall\.\([^.=]*\)=zone$/\1/p'); do
		[ "$(uci -q get "firewall.$sec.name")" = "lan" ] || continue
		for net in $(uci -q get "firewall.$sec.network"); do
			dev=$(wm_iface_device "$net")
			[ -n "$dev" ] && echo "$dev"
		done
	done

	[ -d /sys/class/net/br-lan ] && echo br-lan
	} | awk '!seen[$0]++'
}


wm_lan_cidrs() {
	local dev

	for dev in $(wm_lan_devs); do
		# Connected routes carry the network prefix; "ip addr" would give the
		# host address (192.168.1.1/24, not 192.168.1.0/24).
		ip -4 route show dev "$dev" scope link 2>/dev/null | awk '{print $1}'
	done
}

wm_lan_cidrs6() {
	local dev

	for dev in $(wm_lan_devs); do
		ip -6 route show dev "$dev" 2>/dev/null | awk '$1 ~ /:/ && $1 !~ /^(fe80|ff00)/ {print $1}'
	done
}

wm_balance_clean() {
	local i=0 n prev

	wm_del_rule "$WM_BAL_PRIO" 4
	wm_del_rule "$WM_BAL_PRIO" 6
	wm_flush_table "$WM_BAL_T4" 4
	wm_flush_table "$WM_BAL_T6" 6

	# Same high-water-mark trick as the policy tables: only the exception
	# priorities that were actually used are probed.
	n=$( { wm_lan_cidrs; wm_lan_cidrs6; } | wc -l )
	n=$((n + 2))
	prev=$(cat "$WM_RUN/exc.count" 2>/dev/null)
	case "$prev" in ''|*[!0-9]*) prev=0 ;; esac
	[ "$prev" -gt "$n" ] && n=$prev
	[ "$n" -ge "$WM_EXC_MAX" ] && n="$WM_EXC_MAX"

	while [ $i -le "$n" ]; do
		wm_del_rule $((WM_EXC_PRIO + i)) 4
		wm_del_rule $((WM_EXC_PRIO + i)) 6
		i=$((i + 1))
	done
	echo "$((n))" > "$WM_RUN/exc.count" 2>/dev/null
}

# Traffic destined for the LAN must never be pulled into a WAN table.
wm_exceptions_apply() {
	local i=0 c

	for c in $(wm_lan_cidrs); do
		ip -4 rule add to "$c" lookup main prio $((WM_EXC_PRIO + i)) 2>/dev/null
		i=$((i + 1))
	done
	for c in $(wm_lan_cidrs6); do
		ip -6 rule add to "$c" lookup main prio $((WM_EXC_PRIO + i)) 2>/dev/null
		i=$((i + 1))
	done

	# Link-local and multicast never leave the box.
	ip -6 rule add to fe80::/10 lookup main prio $((WM_EXC_PRIO + i)) 2>/dev/null
	i=$((i + 1))
	ip -6 rule add to ff00::/8 lookup main prio $((WM_EXC_PRIO + i)) 2>/dev/null
}

wm_balance_enabled() {
	[ "$(wm_conf_get globals enabled)" = "0" ] && return 1
	return 0
}

# Drop members whose WAN no longer exists (e.g. after multi-dial cleanup).
wm_prune_members() {
	local s w

	for s in $(uci -q show multilink 2>/dev/null | sed -n 's/^multilink\.\([^.=]*\)=member$/\1/p'); do
		w=$(wm_conf_get "$s" wan)
		if [ -z "$w" ] || ! uci -q get "multilink.$w" >/dev/null 2>&1; then
			uci -q delete "multilink.$s"
		fi
	done
}

# Emit "wan weight" for every member that is currently usable.
wm_balance_members() {
	local sec wan w ok dev

	for sec in $(uci -q show multilink 2>/dev/null | sed -n 's/^multilink\.\([^.=]*\)=member$/\1/p'); do
		[ "$(wm_conf_get "$sec" enabled)" = "0" ] && continue
		wan=$(wm_conf_get "$sec" wan)
		w=$(wm_conf_get "$sec" weight); case "$w" in ''|*[!0-9]*) w=1 ;; esac
		[ "$w" -ge 1 ] 2>/dev/null || w=1
		[ "$w" -le 10 ] 2>/dev/null || w=10
		[ -n "$wan" ] || continue
		echo "$wan $w"
	done
}

wm_balance_apply() {
	local fam wan w dev gw hops=0 spec n=0 list4="" list6=""

	wm_balance_clean

	# The LAN exceptions only matter when some table of ours could catch
	# locally-destined traffic; with nothing configured, leave main alone.
	if [ -n "$(wm_balance_members)" ] || [ -n "$(wm_policy_sections)" ]; then
		wm_exceptions_apply
	fi

	wm_balance_members > "$WM_RUN/members.txt"

	[ "$(wm_conf_get globals enabled)" = "0" ] && return 0

	for fam in v4 v6; do
		hops=0
		list4=""
		list6=""
		while read -r wan w; do
			[ -n "$wan" ] || continue
			dev=$(wm_conf_get "$wan" device)
			[ -n "$dev" ] || continue

			[ "$(wm_state_up "$wan" "$fam" "$dev")" = "1" ] || continue
			spec=$(wm_route_spec "$wan" "$fam") || continue
			[ -n "$spec" ] || continue

			hops=$((hops + 1))
			if [ "$fam" = v6 ]; then
				list6="$list6 nexthop $spec weight $w"
			else
				list4="$list4 nexthop $spec weight $w"
			fi
		done < "$WM_RUN/members.txt"

		[ "$hops" -ge 1 ] || continue

		if [ "$fam" = v6 ]; then
			# shellcheck disable=SC2086
			ip -6 route replace default scope global table $WM_BAL_T6 $list6 2>/dev/null || continue
			for dev in $(wm_lan_devs); do
				ip -6 rule add iif "$dev" lookup $WM_BAL_T6 prio $WM_BAL_PRIO 2>/dev/null
			done
		else
			# shellcheck disable=SC2086
			ip -4 route replace default scope global table $WM_BAL_T4 $list4 2>/dev/null || continue
			for dev in $(wm_lan_devs); do
				ip -4 rule add iif "$dev" lookup $WM_BAL_T4 prio $WM_BAL_PRIO 2>/dev/null
			done
		fi

		wm_log "balance $fam: $hops member(s)"
	done
}

# Human readable summary for the UI / status endpoint.
wm_balance_report() {
	local fam wan w dev st usable out

	wm_balance_members > "$WM_RUN/members.txt"

	for fam in v4 v6; do
		usable=0
		out=""
		while read -r wan w; do
			[ -n "$wan" ] || continue
			dev=$(wm_conf_get "$wan" device)
			st=$(wm_state_status "$wan" "$fam")
			if [ "$(wm_state_up "$wan" "$fam" "$dev")" = "1" ]; then
				usable=$((usable + 1))
				up=true
			else
				up=false
			fi
			out="$out{\"wan\":\"$wan\",\"weight\":$w,\"status\":\"$st\",\"up\":$up},"
		done < "$WM_RUN/members.txt"
		printf '{"family":"%s","usable":%s,"members":[%s]}\n' "$fam" "$usable" "${out%,}"
	done
}
