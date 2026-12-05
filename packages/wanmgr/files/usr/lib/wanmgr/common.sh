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

	d=$(uci -q get "network.$ifn.device" 2>/dev/null)
	[ -n "$d" ] || d=$(ubus call "network.interface.$ifn" status 2>/dev/null | jq -r '.l3_device // empty' 2>/dev/null)
	[ -n "$d" ] || d=$(ubus call network.interface dump 2>/dev/null |
		jq -r --arg i "$ifn" '.interface[] | select(.interface==$i) | .l3_device // empty' 2>/dev/null)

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
