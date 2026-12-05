#!/bin/sh
# Shared helpers for wanmgr.  Sourced by the daemon and by the rpcd backend.

WM_RUN=/var/run/wanmgr
WM_STATE=$WM_RUN/state.json
WM_TSV=$WM_RUN/state.tsv

wm_log() { logger -t wanmgr "$*"; }

# Runtime dir must exist before anything writes into it.
wm_ensure_run() {
	mkdir -p "$WM_RUN"
}

# Logical netifd interface -> kernel device.
#   wan  -> pppoe-wan
#   wanb -> eth2
wm_iface_device() {
	local ifn="$1" d=""

	[ -n "$ifn" ] || { echo ""; return; }

	# l3_device first: for PPPoE the uci "device" option is the *underlying*
	# port, while the address actually lives on pppoe-<name>.
	d=$(ubus call "network.interface.$ifn" status 2>/dev/null | jq -r '.l3_device // empty' 2>/dev/null)
	[ -n "$d" ] || d=$(ubus call network.interface dump 2>/dev/null |
		jq -r --arg i "$ifn" '.interface[] | select(.interface==$i) | .l3_device // empty' 2>/dev/null)
	[ -n "$d" ] || d=$(uci -q get "network.$ifn.device" 2>/dev/null)

	echo "$d"
}

# Current IPv4 address of a device (empty when there is none).
wm_addr4() {
	local dev="$1"
	[ -n "$dev" ] || { echo ""; return; }
	ip -4 -o addr show dev "$dev" scope global 2>/dev/null |
		awk '{split($4,a,"/"); print a[1]; exit}'
}

# Current global IPv6 address of a device.  Link-local is deliberately ignored:
# every interface has one whether or not IPv6 actually works.
wm_addr6() {
	local dev="$1"
	[ -n "$dev" ] || { echo ""; return; }
	ip -6 -o addr show dev "$dev" scope global 2>/dev/null |
		awk '{split($4,a,"/"); print a[1]; exit}'
}

# Default gateway of a device, per family.
wm_gw4() {
	local dev="$1"
	[ -n "$dev" ] || { echo ""; return; }
	ip -4 route show default dev "$dev" 2>/dev/null | awk '{print $3; exit}'
}

wm_gw6() {
	local dev="$1"
	[ -n "$dev" ] || { echo ""; return; }
	ip -6 route show default dev "$dev" 2>/dev/null | awk '{print $3; exit}'
}

# Is this device the one holding the main-table default route?
wm_is_primary_dev() {
	local dev="$1"
	[ -n "$dev" ] || return 1
	ip -4 route show default 2>/dev/null | awk '{print $5}' | grep -qx "$dev"
}

# True for Ethernet-like WANs (ARP exists).  PPPoE is point-to-point.
wm_is_ethernet_dev() {
	local dev="$1"
	case "$dev" in
		pppoe-*|ppp*|wwan*|3g*|4g*|5g*|tun*|tap*|wg*|ncm*|qmi*) return 1 ;;
	esac
	[ -d "/sys/class/net/$dev" ] && return 0
	return 1
}

# Tell the daemon something changed.  A flag file instead of a signature:
# rpcd knows it wrote the config, so the daemon does not need to fork uci
# every cycle to find out.
wm_mark_dirty() {
	wm_ensure_run
	: > "$WM_RUN/dirty"
}

# --- configuration access -------------------------------------------------
# Plain uci reads so helpers work even when no config_load has happened.
wm_conf_get() { uci -q get "multilink.$1.$2" 2>/dev/null; }

# --- live state -----------------------------------------------------------
# Per-family status of one WAN as recorded by the last probe cycle:
# ok | warn | fail | none
wm_state_status() {
	local w="$1" f="$2"
	[ -f "$WM_STATE" ] || { echo none; return; }
	jq -r --arg n "$w" --arg f "$f" \
		'(.wans[]? | select(.name == $n) | .families[$f].status) // "none"' \
		"$WM_STATE" 2>/dev/null || echo none
}

wm_state_up() {
	local w="$1" f="$2" dev="$3"
	[ -n "$dev" ] || { echo 0; return; }
	case "$(wm_state_status "$w" "$f")" in
		fail) echo 0; return ;;
	esac
	# No probe configured is not evidence of a broken link; trust the address.
	if [ "$f" = v6 ]; then [ -n "$(wm_addr6 "$dev")" ] && echo 1 || echo 0
	else [ -n "$(wm_addr4 "$dev")" ] && echo 1 || echo 0
	fi
}

# Route spec for an egress WAN, ready to append to "ip route replace default".
# Prints "via <gw> dev <dev>" or "dev <dev>" (point-to-point links have no gw).
wm_route_spec() {
	local w="$1" f="$2" dev gw

	dev=$(wm_conf_get "$w" device)
	[ -n "$dev" ] || return 1
	[ -d "/sys/class/net/$dev" ] || return 1

	if [ "$f" = v6 ]; then gw=$(wm_gw6 "$dev"); else gw=$(wm_gw4 "$dev"); fi
	if [ -n "$gw" ]; then echo "via $gw dev $dev"; else echo "dev $dev"; fi
}

# --- guarded destructive helpers -----------------------------------------
# "ip route flush table 0" wipes *every* IPv4 table, including main and local.
# A single empty variable in a flush call is therefore enough to unroute the
# box, so every table id goes through this guard.
wm_flush_table() {
	local t="$1" fam="$2"

	case "$t" in ''|*[!0-9]*) wm_log "refusing to flush table '$t'"; return 1 ;; esac
	[ "$t" -ge 1 ] 2>/dev/null || { wm_log "refusing to flush table $t"; return 1; }
	[ "$t" -le 4095 ] 2>/dev/null || { wm_log "refusing to flush table $t"; return 1; }

	# 253/254/255 are the kernel-reserved "default", "main" and "local"
	# tables.  Flushing them unroutes the whole box.
	case "$t" in
		253|254|255) wm_log "refusing to flush reserved table $t"; return 1 ;;
	esac

	if [ "$fam" = 6 ]; then
		ip -6 route flush table "$t" 2>/dev/null
	else
		ip -4 route flush table "$t" 2>/dev/null
	fi
}

# One priority can carry several rules: a rule with several source prefixes
# installs one `from` entry per prefix, all at the same prio.  `ip rule del
# prio N` removes only the first match, so keep going until none is left --
# otherwise removing a policy leaves its siblings behind forever.
wm_del_rule() {
	local prio="$1" fam="$2" n=0

	case "$prio" in ''|*[!0-9]*) return 1 ;; esac
	[ "$prio" -ge 1 ] 2>/dev/null || return 1

	while [ "$n" -lt 64 ]; do
		if [ "$fam" = 6 ]; then
			ip -6 rule del prio "$prio" 2>/dev/null || break
		else
			ip -4 rule del prio "$prio" 2>/dev/null || break
		fi
		n=$((n + 1))
	done
}
