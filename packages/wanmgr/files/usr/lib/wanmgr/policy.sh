#!/bin/sh
# Policy routing: send selected traffic out a chosen WAN.
#
# Every rule owns one table and one ip-rule priority, so rules never interact:
#
#   table 1000+i (v4)  /  1100+i (v6)     one per rule, i = 0..59
#   prio  900+i                            ip rule for that table
#
# Selector kinds:
#   src      source address / prefix      -> ip rule  from <cidr>
#   dst      destination address / prefix -> ip rule  to   <cidr>
#   domain   hostname list                -> nft set + fwmark + ip rule fwmark
#
# Domain rules need a mark because the address set is only known at runtime.
# Marks live in bits 16-23: rule i uses mark (i+1)<<16 with mask 0xff0000.

. /usr/lib/wanmgr/common.sh

# Deliberately above 256: table ids 253/254/255 alias the kernel's default,
# main and local tables, and flushing those takes the whole box offline.
WM_POLICY_T4=1000
WM_POLICY_T6=1100
WM_POLICY_PRIO=900
WM_POLICY_MAX=60
WM_NFT_TAB=ml
WM_NFT_CHAIN=pre

wm_policy_sections() {
	uci -q show multilink 2>/dev/null |
		sed -n 's/^multilink\.\([^.=]*\)=rule$/\1/p'
}

wm_policy_mark() {
	# $1 = index -> mark / mask
	echo "0x$(printf '%x' $(( ($1 + 1) << 16 )))/0xff0000"
}

# Drop everything this module installs: rules, tables and the nft table.
wm_policy_clean() {
	local i=0 t

	while [ $i -lt $WM_POLICY_MAX ]; do
		t=$((WM_POLICY_PRIO + i))
		wm_del_rule "$t" 4
		wm_del_rule "$t" 6
		wm_flush_table $((WM_POLICY_T4 + i)) 4
		wm_flush_table $((WM_POLICY_T6 + i)) 6
		i=$((i + 1))
	done

	nft delete table inet $WM_NFT_TAB 2>/dev/null
}

# Create the nft scaffolding for domain rules.  Priority -140 runs after
# fw4's mangle chain (-150) and before the routing decision.
wm_nft_init() {
	nft list table inet $WM_NFT_TAB >/dev/null 2>&1 && return 0

	nft -f - <<-EOF
	table inet $WM_NFT_TAB {
		chain $WM_NFT_CHAIN {
			type filter hook prerouting priority -140; policy accept;
		}
	}
	EOF
}

wm_nft_set_create() {
	# $1 = set name, $2 = v4|v6
	local typ=ipv4_addr
	[ "$2" = v6 ] && typ=ipv6_addr
	nft add set inet $WM_NFT_TAB "$1" "{ type $typ; flags interval; }" 2>/dev/null
}

# Fill one domain set.  Resolution goes through the system resolver, so it
# follows whatever dnsmasq currently hands out.
wm_nft_set_fill() {
	local set="$1" fam="$2" elts="" d addrs

	shift 2
	for d in "$@"; do
		[ -n "$d" ] || continue
		if [ "$fam" = v6 ]; then
			addrs=$(timeout 6 nslookup -type=AAAA "$d" 2>/dev/null |
				sed -n '/^Name:/,$p' | sed -n 's/^Address: *//p')
		else
			addrs=$(timeout 6 nslookup -type=A "$d" 2>/dev/null |
				sed -n '/^Name:/,$p' | sed -n 's/^Address: *//p')
		fi
		for a in $addrs; do
			case "$a" in
				*:*) [ "$fam" = v6 ] && elts="$elts $a" ;;
				*.*) [ "$fam" = v4 ] && elts="$elts $a" ;;
			esac
		done
	done

	[ -n "$elts" ] || return 1
	nft flush set inet $WM_NFT_TAB "$set" 2>/dev/null
	# shellcheck disable=SC2086
	nft add element inet $WM_NFT_TAB "$set" { $elts } 2>/dev/null
}

wm_policy_apply() {
	local idx=0 sec en fam match egress nh spec rule_prio table mark

	wm_policy_clean

	while :; do
		sec=$(wm_policy_sections | sed -n "$((idx + 1))p")
		[ -n "$sec" ] || break

		[ "$(wm_conf_get "$sec" enabled)" = "0" ] && { idx=$((idx + 1)); continue; }

		fam=$(wm_conf_get "$sec" family); fam=${fam:-v4}
		match=$(wm_conf_get "$sec" match); match=${match:-dst}
		egress=$(wm_conf_get "$sec" egress)
		nh=$(wm_conf_get "$sec" nexthop)

		spec=""
		if [ -n "$nh" ]; then
			spec="via $nh"
		else
			spec=$(wm_route_spec "$egress" "$fam")
		fi

		if [ -z "$spec" ]; then
			wm_log "rule $sec: egress '$egress' has no usable $fam route, skipped"
			idx=$((idx + 1))
			continue
		fi

		if [ "$fam" = v6 ]; then table=$((WM_POLICY_T6 + idx)); else table=$((WM_POLICY_T4 + idx)); fi
		rule_prio=$((WM_POLICY_PRIO + idx))

		if [ "$fam" = v6 ]; then
			ip -6 route replace default $spec table "$table" 2>/dev/null
		else
			ip -4 route replace default $spec table "$table" 2>/dev/null
		fi

		case "$match" in
		domain)
			wm_nft_init
			set="r${idx}_$([ "$fam" = v6 ] && echo 6 || echo 4)"
			wm_nft_set_create "$set" "$fam"
			# shellcheck disable=SC2046
			wm_nft_set_fill "$set" "$fam" $(wm_conf_get "$sec" value)
			mark=$(wm_policy_mark "$idx")
			if [ "$fam" = v6 ]; then
				nft add rule inet $WM_NFT_TAB $WM_NFT_CHAIN ip6 daddr @$set meta mark set meta mark or $(( (idx + 1) << 16 )) 2>/dev/null
				ip -6 rule add fwmark "$mark" lookup "$table" prio "$rule_prio" 2>/dev/null
			else
				nft add rule inet $WM_NFT_TAB $WM_NFT_CHAIN ip daddr @$set meta mark set meta mark or $(( (idx + 1) << 16 )) 2>/dev/null
				ip -4 rule add fwmark "$mark" lookup "$table" prio "$rule_prio" 2>/dev/null
			fi
			;;
		src)
			for v in $(wm_conf_get "$sec" value); do
				[ -n "$v" ] || continue
				if [ "$fam" = v6 ]; then
					ip -6 rule add from "$v" lookup "$table" prio "$rule_prio" 2>/dev/null
				else
					ip -4 rule add from "$v" lookup "$table" prio "$rule_prio" 2>/dev/null
				fi
			done
			;;
		*)
			for v in $(wm_conf_get "$sec" value); do
				[ -n "$v" ] || continue
				if [ "$fam" = v6 ]; then
					ip -6 rule add to "$v" lookup "$table" prio "$rule_prio" 2>/dev/null
				else
					ip -4 rule add to "$v" lookup "$table" prio "$rule_prio" 2>/dev/null
				fi
			done
			;;
		esac

		idx=$((idx + 1))
	done
}

# Re-resolve every domain rule without touching routes or other rules.  The
# daemon calls this on a timer because DNS answers rotate.
wm_policy_refresh_domains() {
	local idx=0 sec fam set

	while :; do
		sec=$(wm_policy_sections | sed -n "$((idx + 1))p")
		[ -n "$sec" ] || break

		if [ "$(wm_conf_get "$sec" enabled)" != "0" ] &&
		   [ "$(wm_conf_get "$sec" match)" = "domain" ]; then
			fam=$(wm_conf_get "$sec" family); fam=${fam:-v4}
			set="r${idx}_$([ "$fam" = v6 ] && echo 6 || echo 4)"
			wm_nft_set_create "$set" "$fam"
			# shellcheck disable=SC2046
			wm_nft_set_fill "$set" "$fam" $(wm_conf_get "$sec" value)
		fi

		idx=$((idx + 1))
	done
}
