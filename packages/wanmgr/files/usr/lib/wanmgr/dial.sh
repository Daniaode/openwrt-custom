#!/bin/sh
# Multi-dial: several PPPoE sessions over one physical uplink.
#
# This replaces luci-app-syncdial.  Its logic was: put N macvlan devices with
# distinct MACs on the physical port, run an independent PPPoE session on each,
# and tell mwan3 about them.  We keep the first half and drop mwan3 entirely --
# the resulting interfaces are ordinary netifd interfaces, so wanmgr can probe
# them and the balance/policy code can use them like any other WAN.
#
# Differences to syncdial, on purpose:
#   * netifd device sections instead of "ip link add" from hotplug scripts, so
#     macvlans are recreated by netifd itself after a reboot or port flap
#   * generated sections are tagged in uci (ml_dial / ml_dialdev), so cleanup
#     is exact instead of matching a name prefix
#   * each session is auto-registered as a multilink WAN (tagged ml_auto), so
#     it becomes visible on page 1 immediately
#
# Config:
#   config dial 'd1'
#       option enabled  '1'
#       option wan      'w1'      parent WAN section on page 1
#       option count    '3'
#       option username 'user'
#       option password 'pass'
#       option metric   '40'
#       option v6       '0'

. /usr/lib/wanmgr/common.sh
. /usr/lib/wanmgr/balance.sh

WM_DIAL_DEV_PREFIX=mlv
WM_DIAL_IF_PREFIX=vwan

wm_wan_zone() {
	local sec

	for sec in $(uci -q show firewall 2>/dev/null | sed -n 's/^firewall\.\([^.=]*\)=zone$/\1/p'); do
		[ "$(uci -q get "firewall.$sec.name")" = "wan" ] && { echo "$sec"; return; }
	done
}

# Signature of the dial *configuration* only (never of the sections this code
# generates).  Dial apply is driven by this, so removing generated sections must
# not look like a config change - otherwise the daemon dutifully regenerates
# what was just cleaned.
# Only the *dial* sections take part.  A plain `grep -E '\.(wan|v6)='` also
# matches the generated multilink.vwanN sections, so the signature changed
# every time those were written and each save triggered one extra rebuild --
# which tears the sessions down and creates them again for no reason.
wm_dial_sig() {
	local list
	list=$(wm_dial_sections | tr '\n' ' ')
	[ -n "$list" ] || { echo none; return; }

	# shellcheck disable=SC2086
	uci -q show multilink 2>/dev/null | awk -v list="$list" '
		BEGIN { n = split(list, a, " "); for (i = 1; i <= n; i++) keep[a[i]] = 1 }
		{
			split($0, p, "=")
			split(p[1], q, ".")
			if (keep[q[2]]) print
		}' | md5sum
}

wm_dial_sections() {
	uci -q show multilink 2>/dev/null |
		sed -n 's/^multilink\.\([^.=]*\)=dial$/\1/p'
}

wm_dial_ifaces() {
	uci -q show network 2>/dev/null |
		sed -n 's/^network\.\([^.=]*\)\.ml_dial=.*$/\1/p'
}

wm_dial_devs() {
	uci -q show network 2>/dev/null |
		sed -n 's/^network\.\([^.=]*\)\.ml_dialdev=.*$/\1/p'
}

wm_dial_autowans() {
	uci -q show multilink 2>/dev/null |
		sed -n 's/^multilink\.\([^.=]*\)\.ml_auto=.*$/\1/p'
}

# Macvlan MAC: keep the vendor prefix of the parent (first five octets) and
# count up in the last octet starting at 0x10.  Same scheme syncdial used, so
# traffic from existing users keeps the same OUI.
wm_dial_mac() {
	local parent="$1" idx="$2" mac prefix

	[ -r "/sys/class/net/$parent/address" ] || { echo ""; return; }
	mac=$(cat "/sys/class/net/$parent/address")
	prefix=$(echo "$mac" | cut -d: -f1-5)
	printf '%s:%02x' "$prefix" $((0x10 + idx))
}

# Remove every generated section.  No commit, no pruning: wm_dial_apply calls
# this on each run, and dropping the user's balance members on a re-apply would
# be wrong.
wm_dial_remove_generated() {
	local sec name zone

	zone=$(wm_wan_zone)

	for sec in $(wm_dial_ifaces); do
		[ -n "$zone" ] && uci -q del_list "firewall.$zone.network=$sec"
		uci -q delete "network.$sec"
	done

	for sec in $(wm_dial_devs); do
		uci -q delete "network.$sec"
	done

	for sec in $(wm_dial_autowans); do
		uci -q delete "multilink.$sec"
	done
}

wm_dial_clean() {
	wm_dial_remove_generated

	# Members pointing at the sessions we just removed are dead weight.
	wm_prune_members

	uci -q commit network
	uci -q commit firewall
	uci -q commit multilink

	# Make netifd drop the interfaces and macvlans right away.
	/etc/init.d/network reload >/dev/null 2>&1
}

# Runtime state from netifd, one JSON object per generated interface.
wm_dial_status() {
	local sec ifn dev up addr4 addr6 out=""

	for sec in $(wm_dial_ifaces); do
		ifn="$sec"
		dev=""
		up=false

		# Ask netifd, not the kernel: a configured-but-not-connected PPPoE
		# session still has a macvlan at the device layer.
		st=$(ubus call "network.interface.$ifn" status 2>/dev/null)
		if [ -n "$st" ] && [ "$(printf '%s' "$st" | jq -r '.up // false' 2>/dev/null)" = "true" ]; then
			up=true
			dev=$(printf '%s' "$st" | jq -r '.l3_device // empty' 2>/dev/null)
		fi
		[ -n "$dev" ] || dev=$(wm_iface_device "$ifn")

		addr4=$(wm_addr4 "$dev")
		addr6=$(wm_addr6 "$dev")
		out="$out{\"iface\":\"$ifn\",\"device\":\"$dev\",\"up\":$up,\"addr4\":\"$addr4\",\"addr6\":\"$addr6\"},"
	done

	printf '[%s]\n' "${out%,}"
}

wm_dial_apply() {
	local sec wan count user pass metric v6 dev idx=0 n zone name dsec ifsec out=""

	wm_dial_remove_generated
	zone=$(wm_wan_zone)

	for sec in $(wm_dial_sections); do
		[ "$(wm_conf_get "$sec" enabled)" = "0" ] && continue

		wan=$(wm_conf_get "$sec" wan)
		count=$(wm_conf_get "$sec" count)
		case "$count" in ''|*[!0-9]*) count=1 ;; esac
		[ "$count" -ge 1 ] 2>/dev/null || count=1
		[ "$count" -le 16 ] || count=16

		user=$(wm_conf_get "$sec" username)
		pass=$(wm_conf_get "$sec" password)
		metric=$(wm_conf_get "$sec" metric)
		case "$metric" in ''|*[!0-9]*) metric=40 ;; esac
		v6=$(wm_conf_get "$sec" v6)

		dev=$(wm_conf_get "$wan" device)
		if [ -z "$dev" ] || [ ! -d "/sys/class/net/$dev" ]; then
			wm_log "dial $sec: parent WAN '$wan' has no device, skipped"
			continue
		fi
		if [ -z "$user" ] || [ -z "$pass" ]; then
			wm_log "dial $sec: username/password missing, skipped"
			continue
		fi

		n=1
		while [ "$n" -le "$count" ]; do
			idx=$((idx + 1))
			name="${WM_DIAL_IF_PREFIX}${idx}"
			dsec="mlv_${idx}"

			uci -q set "network.$dsec=device"
			uci -q set "network.$dsec.name=${WM_DIAL_DEV_PREFIX}${idx}"
			uci -q set "network.$dsec.type=macvlan"
			uci -q set "network.$dsec.device=$dev"
			uci -q set "network.$dsec.ifname=$dev"
			uci -q set "network.$dsec.macaddr=$(wm_dial_mac "$dev" "$n")"
			uci -q set "network.$dsec.ml_dialdev=$sec"

			uci -q set "network.$name=interface"
			uci -q set "network.$name.proto=pppoe"
			uci -q set "network.$name.device=${WM_DIAL_DEV_PREFIX}${idx}"
			uci -q set "network.$name.username=$user"
			uci -q set "network.$name.password=$pass"
			uci -q set "network.$name.metric=$((metric + idx))"
			uci -q set "network.$name.ipv6=$([ "$v6" = "1" ] && echo 1 || echo 0)"
			uci -q set "network.$name.peerdns=1"
			uci -q set "network.$name.defaultroute=0"
			uci -q set "network.$name.ml_dial=$sec"

			if [ -n "$zone" ]; then
				case " $(uci -q get "firewall.$zone.network") " in
					*" $name "*) ;;
					*) uci -q add_list "firewall.$zone.network=$name" ;;
				esac
			fi

			# Register as a WAN so page 1 / policy / balance see it.
			uci -q set "multilink.$name=wan"
			uci -q set "multilink.$name.label=$name"
			uci -q set "multilink.$name.iface=$name"
			uci -q set "multilink.$name.device=pppoe-${name}"
			uci -q set "multilink.$name.enabled=1"
			uci -q set "multilink.$name.primary=0"
			uci -q set "multilink.$name.v4=1"
			uci -q set "multilink.$name.v6=$([ "$v6" = "1" ] && echo 1 || echo 0)"
			uci -q set "multilink.$name.arp=0"
			uci -q del_list "multilink.$name.probe4"
			uci -q add_list "multilink.$name.probe4=ping:223.5.5.5"
			[ "$v6" = "1" ] && {
				uci -q del_list "multilink.$name.probe6"
				uci -q add_list "multilink.$name.probe6=ping:2400:3200::1"
			}
			uci -q set "multilink.$name.ml_auto=1"

			n=$((n + 1))
		done
	done

	uci -q commit network
	uci -q commit firewall
	uci -q commit multilink

	# Bring the new sessions up without a full network restart.
	for sec in $(wm_dial_ifaces); do
		ubus call network.interface."$sec" up >/dev/null 2>&1 || ifup "$sec" 2>/dev/null
	done

	# A hold entry for an interface that no longer exists would silence the
	# next session that reuses that name, so prune them here.
	if [ -f "$WM_DIAL_HOLD" ]; then
		for sec in $(cat "$WM_DIAL_HOLD" 2>/dev/null); do
			[ -d "/sys/class/net/$sec" ] || [ -n "$(wm_iface_device "$sec")" ] ||
				[ -n "$(uci -q get "network.$sec")" ] || wm_dial_hold_del "$sec"
		done
	fi

	wm_log "dial: $(wm_dial_ifaces | wc -l) session(s) configured"
}

# Manual control of single sessions.  A session the user deliberately took
# down must stay down: the watchdog would otherwise re-dial it after four
# failed probes, which looks like the button did nothing.
WM_DIAL_HOLD=$WM_RUN/hold

wm_dial_held() {
	[ -f "$WM_DIAL_HOLD" ] && grep -qx "$1" "$WM_DIAL_HOLD" 2>/dev/null
}

wm_dial_hold_add() {
	touch "$WM_DIAL_HOLD"
	grep -qx "$1" "$WM_DIAL_HOLD" 2>/dev/null || echo "$1" >> "$WM_DIAL_HOLD"
}

wm_dial_hold_del() {
	[ -f "$WM_DIAL_HOLD" ] || return 0
	grep -vx "$1" "$WM_DIAL_HOLD" > "$WM_DIAL_HOLD.new" 2>/dev/null
	mv -f "$WM_DIAL_HOLD.new" "$WM_DIAL_HOLD"
}

wm_dial_session_down() {
	wm_dial_hold_add "$1"
	rm -f "$WM_RUN/d_$1"
	ubus call network.interface."$1" down >/dev/null 2>&1 || ifdown "$1" 2>/dev/null
	wm_log "dial: session $1 taken down by hand"
}

wm_dial_session_up() {
	wm_dial_hold_del "$1"
	rm -f "$WM_RUN/d_$1"
	ubus call network.interface."$1" up >/dev/null 2>&1 || ifup "$1" 2>/dev/null
	wm_log "dial: session $1 brought up"
}

# Re-dial sessions that are down.  Called from the daemon loop; the counter
# keeps a flapping pppd from being poked every single cycle.
wm_dial_watchdog() {
	local sec up c file

	[ -n "$(wm_dial_ifaces)" ] || return 0

	for sec in $(wm_dial_ifaces); do
		file="$WM_RUN/d_$sec"

		wm_dial_held "$sec" && continue

		# Judge the *session*, not the device.  The macvlan stays in the
		# kernel even when the PPPoE session behind it is dead, so watching
		# /sys/class/net would consider a session healthy forever and never
		# re-dial one whose BRAS was down at boot.  netifd marks such an
		# interface disabled and does not retry on its own.
		up=$(ubus call "network.interface.$sec" status 2>/dev/null | jq -r '.up // false')
		if [ "$up" = "true" ]; then
			rm -f "$file"
			continue
		fi

		c=0
		[ -f "$file" ] && c=$(cat "$file" 2>/dev/null)
		case "$c" in ''|*[!0-9]*) c=0 ;; esac

		c=$((c + 1))
		if [ "$c" -ge 3 ]; then
			wm_log "dial: re-dialing $sec"
			ifup "$sec" 2>/dev/null || ubus call network.interface."$sec" up >/dev/null 2>&1
			c=0
		fi
		echo "$c" > "$file"
	done
}
