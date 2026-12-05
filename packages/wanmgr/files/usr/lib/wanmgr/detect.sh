#!/bin/sh
# WAN discovery: which netifd interfaces are plausible WANs, and what device
# and addresses do they currently carry.  Used by the "add WAN" dialog.
#
# Heuristics, in order:
#   * drop loopback and the LAN bridge
#   * drop "<name>6" when "<name>" exists (wan6 is the v6 half of wan; both
#     families are reported on the same row instead of two rows)
#   * keep proto dhcp / pppoe / static / dhcpv6 / none
#   * mark the interface that currently holds the main-table default route
#
# NOTE: the jq shipped in this image is built without ONIGURUMA, so test(),
# match() and friends do not exist.  Everything here uses plain string
# slicing and comparison instead.

. /usr/lib/wanmgr/common.sh

wm_detect_candidates() {
	local dump def used

	dump=$(ubus call network.interface dump 2>/dev/null)
	[ -n "$dump" ] || { echo '[]'; return; }

	def=$(ip -4 route show default 2>/dev/null | awk '{print $5}' | sort -u | tr '\n' ' ')

	used=$(uci -q show multilink 2>/dev/null |
		sed -n "s/^multilink\.\([^.]*\)\.iface='\(.*\)'$/\2/p" | tr '\n' ' ')

	echo "$dump" | jq -c --arg def "$def" --arg used "$used" '
		($def | split(" ") | map(select(length > 0))) as $defdev
		| ($used | split(" ") | map(select(length > 0))) as $usedif
		| ([ .interface[] | .interface ]) as $names
		| [ .interface[]
			| . as $it
			| ($it.l3_device // $it.device // "") as $dev
			| select($it.interface != "loopback" and $it.interface != "lan")
			| select($dev != "" and $dev != "br-lan")
			| select(($it.proto // "") | IN("dhcp", "pppoe", "static", "dhcpv6", "none"))
			| ($it.interface[-1:] == "6") as $is6
			| ($it.interface[0:-1]) as $base
			| (($names | map(select(. == $base)) | length) > 0) as $base_exists
			| select((($is6 and $base_exists)) | not)
			| {
				iface: $it.interface,
				device: $dev,
				proto: ($it.proto // ""),
				up: ($it.up // false),
				addr4: (($it."ipv4-address" // [])[0].address // ""),
				addr6: ([ ($it."ipv6-address" // [])[]
					| select(((.address // "")[0:5]) != "fe80:") ][0].address // ""),
				primary: (($defdev | index($dev)) != null),
				used: (($usedif | index($it.interface)) != null)
			}
		]'
}
