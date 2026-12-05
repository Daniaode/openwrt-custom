#!/bin/sh
# Link probes.  Every function is silent and returns its result on stdout so
# the caller can decide thresholds; nothing here logs.
#
# Probe grammar (stored in UCI as list probe4 / probe6):
#   ping:<address>     ICMP echo, 3 packets, bound to the device
#   dns:<domain>       resolve A (v4) or AAAA (v6) through the system resolver
#   arp:auto           ARP the device's default gateway (Ethernet WANs only)

[ -n "$WM_RUN" ] || . /usr/lib/wanmgr/common.sh

# -> "<loss%> <rtt_ms>"   loss 0..100, rtt 0 when nothing came back
wm_probe_ping() {
	local dev="$1" target="$2" fam="$3" tmo="${4:-2}"
	local bin=ping out loss rtt

	[ "$fam" = "v6" ] && bin=ping6
	[ -n "$dev" ] && [ -n "$target" ] || { echo "100 0"; return; }

	out=$($bin -c 3 -i 1 -W "$tmo" -I "$dev" "$target" 2>/dev/null)

	loss=$(printf '%s\n' "$out" | sed -n 's/.*, \([0-9][0-9]*\)% packet loss.*/\1/p' | tail -n 1)
	rtt=$(printf '%s\n' "$out" | sed -n 's#.*round-trip min/avg/max = [0-9.]*/\([0-9.]*\)/.*#\1#p' | tail -n 1)
	[ -n "$rtt" ] && rtt=$(printf "%.1f" "$rtt" 2>/dev/null)

	echo "${loss:-100} ${rtt:-0}"
}

# -> exit 0 when the name resolves to at least one address of that family
wm_probe_dns() {
	local domain="$1" fam="$2" tmo="${3:-2}"
	local type=A

	[ "$fam" = "v6" ] && type=AAAA
	[ -n "$domain" ] || return 1

	# The first "Address:" line is the server itself, the rest are answers.
	timeout $((tmo + 1)) nslookup -type=$type "$domain" 2>/dev/null |
		awk '/^Address: /{ n++ } END { exit (n > 1 ? 0 : 1) }'
}

# -> exit 0 when the gateway answers ARP
wm_probe_arp() {
	local dev="$1" gw="$2" tmo="${3:-2}"

	[ -n "$dev" ] && [ -n "$gw" ] || return 1
	arping -c 2 -w "$tmo" -I "$dev" "$gw" >/dev/null 2>&1
}

# Run one configured probe, echo a single token:
#   "ok <loss> <rtt>" | "warn <loss> <rtt>" | "fail <loss> <rtt>"
# For dns/arp loss and rtt are 0.
wm_probe_one() {
	local spec="$1" dev="$2" fam="$3" tmo="$4" gw="$5"
	local type="${spec%%:*}" arg="${spec#*:}"
	local loss rtt

	case "$type" in
		ping)
			loss=$(wm_probe_ping "$dev" "$arg" "$fam" "$tmo")
			rtt="${loss#* }"; loss="${loss%% *}"
			echo "ok $loss $rtt"
			;;
		dns)
			if wm_probe_dns "$arg" "$fam" "$tmo"; then
				echo "ok 0 0"
			else
				echo "fail 0 0"
			fi
			;;
		arp)
			[ "$arg" = "auto" ] && arg="$gw"
			[ -n "$arg" ] || { echo "fail 0 0"; return; }
			# PPPoE is point-to-point: there is no ARP neighbour.  Falling
			# back to ICMP keeps the check meaningful instead of always red.
			if wm_is_ethernet_dev "$dev"; then
				if wm_probe_arp "$dev" "$arg" "$tmo"; then
					echo "ok 0 0"
				else
					echo "fail 0 0"
				fi
			else
				loss=$(wm_probe_ping "$dev" "$arg" "$fam" "$tmo")
				rtt="${loss#* }"; loss="${loss%% *}"
				echo "ok $loss $rtt"
			fi
			;;
		*)
			echo "fail 0 0"
			;;
	esac
}
