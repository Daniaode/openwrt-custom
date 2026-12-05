#!/bin/sh
# Orchestrator.  Called once per probe cycle by the daemon; does real work only
# when something actually changed, because tearing down and rebuilding ip rules
# every 5 seconds would drop packets.
#
# Idempotency contract: wm_apply() starts from a clean slate, so calling it
# twice in a row is safe and the second call is a no-op.

. /usr/lib/wanmgr/common.sh
. /usr/lib/wanmgr/policy.sh
. /usr/lib/wanmgr/balance.sh
. /usr/lib/wanmgr/dial.sh

WM_APPLY_SIG=$WM_RUN/apply.sig
WM_DIAL_SIG=$WM_RUN/dial.sig

# ECMP hashes layer 3 only by default, which would pin every host to one link.
# Policy 1 = include the L4 ports, i.e. distribute per connection.
wm_sysctl_apply() {
	[ -f /proc/sys/net/ipv4/fib_multipath_hash_policy ] || return 0
	[ "$(cat /proc/sys/net/ipv4/fib_multipath_hash_policy 2>/dev/null)" = "1" ] && return 0
	echo 1 > /proc/sys/net/ipv4/fib_multipath_hash_policy 2>/dev/null &&
		wm_log "enabled L4 multipath hashing (per-connection distribution)"
}

# Masquerading and MSS clamping live on the wan zone.  Only flip them on when
# there is something to route, and never turn a user's setting off.
wm_firewall_ensure() {
	local zone sec changed=0

	[ -n "$(wm_balance_members)" ] || [ -n "$(wm_policy_sections)" ] || return 0
	zone=$(wm_wan_zone)
	[ -n "$zone" ] || return 0

	if [ "$(uci -q get "firewall.$zone.masq")" != "1" ]; then
		uci -q set "firewall.$zone.masq=1"; changed=1
	fi
	if [ "$(uci -q get "firewall.$zone.mtu_fix")" != "1" ]; then
		uci -q set "firewall.$zone.mtu_fix=1"; changed=1
	fi

	[ "$changed" = "1" ] && {
		uci -q commit firewall
		/etc/init.d/firewall reload >/dev/null 2>&1
		wm_log "firewall: enabled masq + mtu_fix on zone '$zone'"
	}
}

# Safety net: if the main table lost its default route (identical symptom after
# a table-wide flush, or after netifd's cache went stale), ask netifd to
# rebuild.  Rate limited so a genuinely offline WAN does not trigger a storm.
wm_selfcheck_routes() {
	local dev needs=0 f now

	ip -4 route show default 2>/dev/null | grep -q . && return 0

	for dev in $(uci -q show multilink 2>/dev/null | sed -n "s/^multilink\.[^.]*\.device='\\(.*\\)'$/\\1/p"); do
		[ -n "$(wm_gw4 "$dev")" ] && { needs=1; break; }
	done
	[ "$needs" = "1" ] || return 0

	f=$WM_RUN/selfheal
	now=$(date +%s)
	if [ -f "$f" ] && [ $((now - $(cat "$f" 2>/dev/null || echo 0))) -lt 120 ]; then
		return 0
	fi
	echo "$now" > "$f"

	wm_log "main table has no default route; reinstalling via netifd"
	ubus call network reload >/dev/null 2>&1
	sleep 2
	ip -4 route show default 2>/dev/null | grep -q . && { wm_log "routes restored"; return 0; }
	wm_log "netifd reload did not restore routes; restarting network"
	/etc/init.d/network restart >/dev/null 2>&1
}

wm_apply_clean() {
	wm_policy_clean
	wm_balance_clean
	rm -f "$WM_APPLY_SIG"
}

wm_apply() {
	if [ "$(wm_conf_get globals enabled)" = "0" ]; then
		wm_apply_clean
		return 0
	fi

	wm_sysctl_apply
	wm_firewall_ensure
	wm_policy_apply
	wm_balance_apply
	wm_selfcheck_routes
}

# Run dial changes only when the dial sections themselves changed.
#
# The double check matters: this runs inside the probe cycle, so the signature
# was computed a few hundred milliseconds ago.  If rpcd saved a dial line in
# the meantime it has already applied and written the new signature, and
# rebuilding here would tear down the sessions it just created -- a visible
# flap, and a window in which the generated uci sections simply do not exist.
wm_dial_sync() {
	local sig cur

	# No multi-dial lines at all: skip the signature work entirely.
	[ -n "$(wm_dial_sections)" ] || { wm_dial_watchdog; return 0; }

	sig=$(wm_dial_sig)
	if [ "$sig" = "$(cat "$WM_DIAL_SIG" 2>/dev/null)" ]; then
		wm_dial_watchdog
		return 0
	fi

	cur=$(wm_dial_sig)
	if [ "$cur" = "$(cat "$WM_DIAL_SIG" 2>/dev/null)" ]; then
		wm_dial_watchdog
		return 0
	fi

	wm_dial_apply
	# Recomputed after the apply: the generated sections are excluded from
	# the signature now, but writing it fresh keeps this correct even if they
	# ever become part of it again.
	wm_dial_sig > "$WM_DIAL_SIG"
	# New sessions appear as WANs; force a full re-apply next cycle.
	rm -f "$WM_APPLY_SIG"
	wm_dial_watchdog
}

wm_apply_if_changed() {
	WM_APPLY_N=$(( ${WM_APPLY_N:-0} + 1 ))

	if [ -f "$WM_APPLY_SIG" ] && cmp -s "$WM_TSV" "$WM_RUN/state.prev" &&
	   [ "$WM_APPLY_N" -lt 10 ]; then
		return 0
	fi

	wm_apply
	cp -f "$WM_TSV" "$WM_RUN/state.prev" 2>/dev/null
	echo "$WM_CYCLE_TS" > "$WM_APPLY_SIG"
	WM_APPLY_N=0
}

# Full boot application: dial first (it creates interfaces), then rules.
wm_apply_start() {
	wm_ensure_run
	rm -f "$WM_DIAL_SIG" "$WM_APPLY_SIG"
	wm_dial_sync
	wm_apply
}
