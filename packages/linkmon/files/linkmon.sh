#!/bin/sh
# Link supervisor — probes upstream reachability and heals the WAN in stages.
#
# Invoked by /etc/init.d/linkmon as:
#   linkmon.sh probe <period> <forcedelay> <pinghosts4> <pinghosts6> <pingperiod> <family>
#
# Design notes
#   * Every configured host is tried; the link counts as up if ANY host answers.
#     The upstream linkmon treated one silent host as an outage, which fired
#     false positives whenever a single DNS resolver rate-limited ICMP.
#   * Escalation is staged and cumulative: a short outage only re-ups the WAN,
#     a longer one reloads the network, and only a sustained outage may reboot
#     (and only when reboot_enable=1). Each stage has its own grace period, so
#     a 2-minute blip can never reach the reboot stage.
#   * The WAN is discovered at runtime (ubus network.interface.*), never
#     hard-coded, because PPPoE/DHCP deployments name it differently.
#   * The gateway is probed too. Gateway unreachable = local L2/L3 problem,
#     which is exactly the case where `ifup wan` is the right first action.
#
# All state lives in $STATE_DIR so a restart mid-outage does not reset timers.

. /lib/functions.sh 2>/dev/null

STATE_DIR="/var/run/linkmon"
LOG_TAG="linkmon"

log() {
	logger -p daemon.notice -t "$LOG_TAG" "$*"
}

# ---------------------------------------------------------------- helpers ----

time_to_seconds() {
	local t="$1"
	case "$t" in
		*d) echo $(( ${t%d} * 86400 )) ;;
		*h) echo $(( ${t%h} * 3600 )) ;;
		*m) echo $(( ${t%m} * 60 )) ;;
		*s) echo "${t%s}" ;;
		''|*[!0-9]*) echo 0 ;;
		*) echo "$t" ;;
	esac
}

# Logical name of the WAN interface, discovered via ubus.
# Returns the first interface that has a default route; falls back to any
# interface named wan* so a down WAN (no route yet) is still found.
find_wan_iface() {
	local i st gw ovr

	# An explicit override wins. Validate it still exists so a renamed
	# interface does not silently disable supervision.
	ovr="$(uci -q get linkmon.@linkmon[0].wan_override)"
	if [ -n "$ovr" ]; then
		if ubus list "network.interface.$ovr" >/dev/null 2>&1; then
			echo "$ovr"
			return 0
		fi
		logger -p daemon.warn -t linkmon "wan_override=$ovr does not exist; falling back to auto-detect"
	fi

	for i in $(ubus list 'network.interface.*' 2>/dev/null | sed 's/^network\.interface\.//'); do
		case "$i" in
			lan|loopback) continue ;;
		esac
		st="$(ubus call "network.interface.$i" status 2>/dev/null)" || continue
		gw="$(echo "$st" | jsonfilter -e '@.route[@.target="0.0.0.0"].nexthop' 2>/dev/null | head -1)"
		if [ -n "$gw" ]; then
			echo "$i"
			return 0
		fi
	done

	for i in $(ubus list 'network.interface.*' 2>/dev/null | sed 's/^network\.interface\.//'); do
		case "$i" in
			wan|wan[0-9]*|wwan*|pppoe*|lte*|usb*)
				echo "$i"
				return 0
				;;
		esac
	done

	return 1
}

wan_l3_device() {
	ubus call "network.interface.$1" status 2>/dev/null |
		jsonfilter -e '@.l3_device' 2>/dev/null
}

# Gateways to probe: IPv4 nexthop(s) plus the IPv6 one when present.
wan_gateways() {
	local st
	st="$(ubus call "network.interface.$1" status 2>/dev/null)" || return 0
	echo "$st" | jsonfilter -e '@.route[@.target="0.0.0.0"].nexthop' 2>/dev/null
	echo "$st" | jsonfilter -e '@.route[@.target="::"].nexthop' 2>/dev/null
}

# A ping target is usable only if it is a v4 address in v4 mode and vice versa.
ping_one() {
	local host="$1" fam="$2" dev="$3" flag

	case "$fam" in
		ipv4) flag="-4" ;;
		ipv6) flag="-6" ;;
		*)    flag="" ;;
	esac

	if [ -n "$dev" ]; then
		ping $flag -c 1 -W 2 -I "$dev" "$host" >/dev/null 2>&1
	else
		ping $flag -c 1 -W 2 "$host" >/dev/null 2>&1
	fi
}

# Returns 0 when at least one host answers, 1 when every host failed.
# Logs a per-host line on failure so the black box shows WHICH target died.
probe_hosts() {
	local hosts="$1" fam="$2" dev="$3"
	local host ok=1 total=0 failed=""

	for host in $hosts; do
		total=$((total + 1))
		if ping_one "$host" "$fam" "$dev"; then
			ok=0
		else
			failed="$failed $host"
		fi
	done

	[ "$total" -eq 0 ] && return 2      # nothing configured
	[ "$ok" -eq 0 ] && return 0

	STATE_LAST_FAILED="$failed"
	return 1
}

# ------------------------------------------------------------- recovery ------

stage_ifup() {
	local wan="$1"
	log "recovery stage 1/3: ifup $wan"
	ifup "$wan" >/dev/null 2>&1
	# Give netifd a moment, then re-check before escalating.
	sleep 5
}

stage_reload() {
	log "recovery stage 2/3: /etc/init.d/network reload"
	/etc/init.d/network reload >/dev/null 2>&1
	sleep 10
}

# Bring IPv6 back without touching IPv4 when possible.
#
# Order matters: on a dual-stack DHCP WAN the DHCPv6 client runs on the <wan>6
# alias, so re-upping just that alias refreshes the prefix/address without
# dropping IPv4 traffic. PPPoE carries IPv6 inside the session, so there the
# only way is to renegotiate the link. A bare `renew` is tried for everything
# else before falling back to a full ifdown/ifup.
v6_renew() {
	local wan="$1" proto

	proto=$(uci -q get "network.$wan.proto")
	log "ipv6 recovery: refreshing IPv6 on $wan (proto=${proto:-?})"

	if ubus list "network.interface.${wan}6" >/dev/null 2>&1; then
		ifdown "${wan}6" >/dev/null 2>&1
		ifup "${wan}6" >/dev/null 2>&1
		ubus call "network.interface.${wan}6" renew >/dev/null 2>&1
		sleep 3
	fi

	case "$proto" in
		pppoe)
			# IPv6 rides inside the PPP session; a renew cannot recreate it.
			log "ipv6 recovery: reconnecting PPPoE $wan"
			ifdown "$wan" >/dev/null 2>&1
			sleep 2
			ifup "$wan" >/dev/null 2>&1
			;;
		*)
			ubus call "network.interface.$wan" renew >/dev/null 2>&1 || {
				ifdown "$wan" >/dev/null 2>&1
				sleep 2
				ifup "$wan" >/dev/null 2>&1
			}
			;;
	esac

	sleep 5
}

stage_reboot() {
	log "recovery stage 3/3: reboot (link down for $(( NOW - DOWN_SINCE ))s)"
	sync
	reboot
}

# --------------------------------------------------------------- main loop ---

main() {
	local period="$1" forcedelay="$2" hosts4="$3" hosts6="$4"
	local pingperiod="$5" family="$6"

	period="$(time_to_seconds "$period")"
	pingperiod="$(time_to_seconds "$pingperiod")"
	forcedelay="$(time_to_seconds "$forcedelay")"

	[ "$period" -lt 10 ] && period=10
	[ "$pingperiod" -lt 5 ] && pingperiod=5
	[ "$pingperiod" -gt "$period" ] && pingperiod=$(( period / 2 ))

	# Grace periods: 1x period -> ifup, 2x -> reload, 4x -> reboot.
	local grace_ifup grace_reload grace_reboot
	grace_ifup="$period"
	grace_reload=$(( period * 2 ))
	grace_reboot=$(( period * 4 ))

	local reboot_enable
	reboot_enable="$(uci -q get linkmon.@linkmon[0].reboot_enable)"
	[ -z "$reboot_enable" ] && reboot_enable=0

	mkdir -p "$STATE_DIR"

	# Wait out the boot settling time; probing during netifd bring-up is noise.
	local uptime_now
	uptime_now="$(cut -d. -f1 /proc/uptime)"
	[ "$uptime_now" -lt "$period" ] && sleep $(( period - uptime_now ))

	local down_since=0 stage_done=0 wan last_family
	# IPv6 repair state. A single failed probe is noise -- the delegated
	# prefix may be mid-renumber, a DNS answer may be missing -- so act only
	# after two consecutive failures. Every action is followed by a settle
	# window: PPPoE needs 30-180s to come back with a prefix, and deciding
	# inside that window is what turns one bad minute into a redial loop,
	# with a fresh PD (and a LAN renumbering) on every attempt.
	local v6_fail_since=0 v6_fails=0 v6_actions=0
	local v6_next_action=0 v6_ignore_until=0
	local NOW

	log "started: period=${period}s ping=${pingperiod}s family=$family reboot_enable=$reboot_enable"

	while true; do
		NOW="$(cut -d. -f1 /proc/uptime)"
		wan="$(find_wan_iface)"

		if [ -z "$wan" ]; then
			log "no WAN interface found, waiting"
			sleep "$pingperiod"
			continue
		fi

		local dev up=1
		dev="$(wan_l3_device "$wan")"

		# Probe each family once and keep both results; the decision below and
		# the IPv6 repair block both need them.
		local v4_ok=-1 v6_ok=-1 gw_ok=0
		if [ -n "$hosts4" ]; then
			if probe_hosts "$hosts4" ipv4 "$dev"; then v4_ok=1; else v4_ok=0; fi
		fi
		if [ -n "$hosts6" ]; then
			if probe_hosts "$hosts6" ipv6 "$dev"; then v6_ok=1; else v6_ok=0; fi
		fi

		# Family policy:
		#   only IPv4 enabled -> IPv4 decides
		#   only IPv6 enabled -> IPv6 decides
		#   both enabled      -> EITHER family answering means the link is up
		#
		# The last rule matters: a dual-stack WAN whose IPv6 prefix went stale
		# while IPv4 still works is not an outage, and bouncing the interface
		# for it would be worse than doing nothing.
		if [ "$family" = "ipv6" ]; then
			up=0
			[ "$v6_ok" = "0" ] && up=1
		else
			if [ "$v4_ok" = "-1" ]; then
				# No IPv4 targets configured: treat IPv4 as healthy rather than
				# declaring an outage on every single loop iteration.
				up=0
			elif [ "$v4_ok" = "1" ]; then
				up=0
			else
				# Classify the outage for the log, but do NOT suppress recovery.
				# "Upstream targets dead while the gateway still answers" is the
				# most common real outage (ISP side broken), so treating it as a
				# reason to stand down would make the supervisor useless.
				local gw
				for gw in $(wan_gateways "$wan"); do
					if ping_one "$gw" ipv4 "$dev"; then
						gw_ok=1
						break
					fi
				done

				up=1
				[ "$v6_ok" = "1" ] && up=0
			fi
		fi

		# IPv6 repair, for a v6-only failure: IPv4 is fine, but the prefix or the
		# address is gone. Debounced and rate-limited (see the state notes at
		# the top of the loop) so the repair itself cannot become the outage.
		if [ "$v6_ok" = "0" ] && [ "$v4_ok" != "0" ] && [ "$NOW" -ge "$v6_ignore_until" ]; then
			if [ "$v6_fail_since" -eq 0 ]; then
				v6_fail_since="$NOW"
				v6_fails=0
				v6_actions=0
			fi
			v6_fails=$(( v6_fails + 1 ))
			[ "$v6_fails" -eq 1 ] && \
				log "ipv6 unreachable (wan=$wan dev=${dev:-?}) failed:$STATE_LAST_FAILED"
			if [ "$v6_fails" -ge 2 ] && [ "$NOW" -ge "$v6_next_action" ]; then
				# PPPoE gets exactly one redial per outage: a second one lands in
				# the same provider state and only costs the LAN another prefix.
				local v6_max=3
				[ "$(uci -q get "network.$wan.proto")" = "pppoe" ] && v6_max=1
				if [ "$v6_actions" -lt "$v6_max" ]; then
					v6_actions=$(( v6_actions + 1 ))
					v6_next_action=$(( NOW + 300 ))
					v6_ignore_until=$(( NOW + 180 ))
					v6_renew "$wan"
				fi
			fi
		elif [ "$v6_ok" = "1" ] && [ "$v6_fail_since" -ne 0 ]; then
			log "ipv6 recovered after $(( NOW - v6_fail_since ))s (wan=$wan)"
			v6_fail_since=0
			v6_fails=0
			v6_actions=0
			v6_next_action=0
			v6_ignore_until=0
		fi

		if [ "$up" -eq 0 ]; then
			if [ "$down_since" -ne 0 ]; then
				log "link recovered after $(( NOW - down_since ))s (wan=$wan)"
				down_since=0
				stage_done=0
			fi
		else
			if [ "$down_since" -eq 0 ]; then
				down_since="$NOW"
				stage_done=0
				if [ "$gw_ok" -eq 1 ]; then
					log "link DOWN (wan=$wan dev=${dev:-?}): gateway answers but upstream targets do not - failed:$STATE_LAST_FAILED"
				else
					log "link DOWN (wan=$wan dev=${dev:-?}): gateway unreachable too - failed:$STATE_LAST_FAILED"
				fi
			fi

			local down_for=$(( NOW - down_since ))

			if [ "$stage_done" -lt 1 ] && [ "$down_for" -ge "$grace_ifup" ]; then
				stage_ifup "$wan"
				stage_done=1
			elif [ "$stage_done" -lt 2 ] && [ "$down_for" -ge "$grace_reload" ]; then
				stage_reload
				stage_done=2
			elif [ "$stage_done" -lt 3 ] && [ "$down_for" -ge "$grace_reboot" ]; then
				if [ "$reboot_enable" = "1" ]; then
					stage_reboot
				else
					log "link still down after ${down_for}s but reboot escalation is disabled (reboot_enable=0)"
					stage_done=3
				fi
			fi
		fi

		sleep "$pingperiod"
	done
}

# Enumerate WAN candidates for the LuCI picker. Printed as
#   <logical-name><TAB><proto><TAB><device><TAB><gateway><TAB><up>
# so the frontend can show what was actually detected instead of making the
# operator guess a name (PPPoE/DHCP deployments differ).
list_wan() {
	local i st proto dev gw up a4 a6 gw6

	for i in $(ubus list 'network.interface.*' 2>/dev/null | sed 's/^network\.interface\.//'); do
		case "$i" in
			lan|loopback) continue ;;
		esac

		st="$(ubus call "network.interface.$i" status 2>/dev/null)" || continue
		proto="$(echo "$st" | jsonfilter -e '@.proto' 2>/dev/null)"
		dev="$(echo "$st" | jsonfilter -e '@.l3_device' 2>/dev/null)"
		up="$(echo "$st" | jsonfilter -e '@.up' 2>/dev/null)"
		gw="$(echo "$st" | jsonfilter -e '@.route[@.target="0.0.0.0"].nexthop' 2>/dev/null | head -1)"
		gw6="$(echo "$st" | jsonfilter -e '@.route[@.target="::"].nexthop' 2>/dev/null | head -1)"
		a4="$(echo "$st" | jsonfilter -e '@["ipv4-address"][*].address' 2>/dev/null | head -1)"
		a6="$(echo "$st" | jsonfilter -e '@["ipv6-address"][*].address' 2>/dev/null | head -1)"

		printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$i" "${proto:-?}" "${dev:--}" "${gw:--}" "${up:-?}" "${a4:--}" "${a6:--}" "${gw6:--}"
	done
}

case "$1" in
	probe)    shift; main "$@" ;;
	list-wan) list_wan ;;
	*) echo "usage: $0 probe <period> <forcedelay> <hosts4> <hosts6> <pingperiod> <family>" >&2; exit 1 ;;
esac
