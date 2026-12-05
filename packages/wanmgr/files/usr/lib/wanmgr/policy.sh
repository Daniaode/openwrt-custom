#!/bin/sh
# Policy routing: send selected traffic out a chosen WAN.
#
# Every rule owns one table and one ip-rule priority, so rules never interact:
#
#   table 1000+i (v4)  /  1100+i (v6)     one per rule, i = 0..59
#   prio  900+i                            ip rule for that table
#
# A rule has two independent selectors:
#
#   source side       list src            source address / prefix
#   destination side  list dst            destination address / prefix
#                     list domain         hostnames, resolved to addresses
#                     option file         local file with IPs and/or hostnames
#                     option url          remote copy of such a file
#
# Both sides may be filled at once.  `ip rule from` alone cannot express
# "only for these destinations", so whenever a source selector meets a
# destination selector -- and always when hostnames are involved -- the match
# happens in nftables and the packet is marked.  Marks live in bits 16-23:
# rule i uses mark (i+1)<<16 with mask 0xff0000.
#
# Legacy rules written by older versions (`match` = src|dst|domain with a
# single `value` list) keep working: their value is folded into the matching
# side before anything else happens.

. /usr/lib/wanmgr/common.sh

# Deliberately above 256: table ids 253/254/255 alias the kernel's default,
# main and local tables, and flushing those takes the whole box offline.
WM_POLICY_T4=1000
WM_POLICY_T6=1100
WM_POLICY_PRIO=900
WM_POLICY_MAX=60
WM_NFT_TAB=ml
WM_NFT_CHAIN=pre
WM_POLICY_REMOTE=/etc/multilink/remote

wm_policy_sections() {
	uci -q show multilink 2>/dev/null |
		sed -n 's/^multilink\.\([^.=]*\)=rule$/\1/p'
}

wm_policy_mark() {
	# $1 = index -> mark / mask
	echo "0x$(printf '%x' $(( ($1 + 1) << 16 )))/0xff0000"
}

# --- selector accessors ---------------------------------------------------
# All of them print whitespace separated tokens, and fold the legacy
# match/value pair into the right side.

wm_policy_srcs() {
	local sec="$1" m v out=""

	[ "$(wm_conf_get "$sec" match)" = "src" ] && m=1
	for v in $(wm_conf_get "$sec" value); do
		[ -n "$m" ] && out="$out $v"
	done
	echo "$(wm_conf_get "$sec" src) $out"
}

wm_policy_dsts() {
	local sec="$1" m v out=""

	[ "$(wm_conf_get "$sec" match)" = "dst" ] && m=1
	for v in $(wm_conf_get "$sec" value); do
		[ -n "$m" ] && out="$out $v"
	done
	echo "$(wm_conf_get "$sec" dst) $out"
}

wm_policy_domains() {
	local sec="$1" m v out=""

	[ "$(wm_conf_get "$sec" match)" = "domain" ] && m=1
	for v in $(wm_conf_get "$sec" value); do
		[ -n "$m" ] && out="$out $v"
	done
	echo "$(wm_conf_get "$sec" domain) $out"
}

# A token is an address when it consists only of address characters.
# Plain string matching on purpose: the bundled jq has no regex support.
wm_token_family() {
	case "$1" in
		''|*[!0-9A-Fa-f.:/]*) echo ""; return ;;
	esac
	case "$1" in
		*:*) echo v6 ;;
		*.*) echo v4 ;;
		*)   echo "" ;;
	esac
}

# True when the list contains at least one hostname, i.e. when the rule needs
# DNS resolution and therefore nftables marking.
wm_list_has_host() {
	local t

	for t in "$@"; do
		[ -n "$t" ] || continue
		[ -z "$(wm_token_family "$t")" ] && return 0
	done
	return 1
}

# --- remote list files ----------------------------------------------------
# One file per rule, under /etc so it survives a reboot.  Format: one token
# per line, '#' starts a comment; anything that is not an address is treated
# as a hostname.

wm_policy_remote_file() {
	echo "$WM_POLICY_REMOTE/$1.txt"
}

wm_policy_url_due() {
	local sec="$1" iv f now last

	f=$(wm_policy_remote_file "$sec")
	iv=$(wm_conf_get "$sec" url_interval)
	case "$iv" in ''|*[!0-9]*) iv=3600 ;; esac
	[ "$iv" -ge 60 ] || iv=60

	now=$(date +%s)
	last=0
	[ -f "$f" ] && last=$(date -r "$f" +%s 2>/dev/null)
	case "$last" in ''|*[!0-9]*) last=0 ;; esac

	[ $((now - last)) -ge "$iv" ]
}

# Fetch one rule's list.  Never fails the cycle: an unreachable host keeps
# the previous file, which is the whole point of caching it locally.
wm_policy_fetch() {
	local sec="$1" url f tmp

	url=$(wm_conf_get "$sec" url)
	[ -n "$url" ] || return 0

	f=$(wm_policy_remote_file "$sec")
	tmp="$f.new"
	mkdir -p "$WM_POLICY_REMOTE"

	if uclient-fetch -q -T 15 -O "$tmp" "$url" 2>/dev/null && [ -s "$tmp" ]; then
		# Guard against a captive portal handing back an HTML page: keep a
		# list only if it looks like one.
		if grep -qv '^[[:space:]]*\(#\|$\)' "$tmp" 2>/dev/null; then
			mv -f "$tmp" "$f"
			# The rule may have had no selector at all while the file did not
			# exist yet; force one rebuild so it gets installed.
			rm -f "$WM_APPLY_SIG"
			wm_log "policy $sec: refreshed list from $url ($(wc -l < "$f") lines)"
			return 0
		fi
	fi

	rm -f "$tmp"
	wm_log "policy $sec: list refresh failed, keeping $( [ -f "$f" ] && echo cached || echo 'empty' )"
	return 1
}

# Called by the daemon *before* the apply pass, so a freshly downloaded list
# is already on disk when the rules are built.
wm_policy_fetch_due() {
	local sec

	for sec in $(wm_policy_sections); do
		[ -n "$(wm_conf_get "$sec" url)" ] || continue
		wm_policy_url_due "$sec" && wm_policy_fetch "$sec"
	done
}

# Called after the apply pass: re-resolve the marked sets every half hour,
# because DNS answers rotate.
wm_policy_tick() {
	local now last

	[ -n "$(wm_policy_sections)" ] || return 0

	now=$(date +%s)
	last=$(cat "$WM_RUN/policy.ts" 2>/dev/null)
	case "$last" in ''|*[!0-9]*) last=0 ;; esac

	if [ $((now - last)) -ge 1800 ]; then
		echo "$now" > "$WM_RUN/policy.ts"
		wm_policy_refresh_domains
	fi
}

# Print every token configured for the destination side of a rule: plain
# addresses from `dst`, addresses and hostnames from the file and the remote
# copy, and the `domain` list itself.
wm_policy_dst_tokens() {
	local sec="$1" f tok

	for tok in $(wm_policy_dsts "$sec"); do echo "$tok"; done
	for tok in $(wm_policy_domains "$sec"); do echo "$tok"; done

	for f in "$(wm_policy_remote_file "$sec")" "$(wm_conf_get "$sec" file)"; do
		[ -n "$f" ] && [ -f "$f" ] || continue
		sed -e 's/#.*$//' -e 's/\r$//' "$f" 2>/dev/null |
			tr -s ' \t' '\n\n' |
			while read -r tok; do
				[ -n "$tok" ] && echo "$tok"
			done
	done
}

# --- nft scaffolding ------------------------------------------------------

# Drop everything this module installs: rules, tables and the nft table.
#
# Only the indexes this box has ever used are touched, and the high-water mark
# is remembered in a file.  Walking the full 0..59 range means 240 `ip` calls
# per apply pass -- seconds of stall every time a rule changes, and 240 forks
# on a router that is supposed to idle.
wm_policy_clean() {
	local i=0 t n prev count

	n=$(wm_policy_sections | wc -l)
	prev=$(cat "$WM_RUN/policy.count" 2>/dev/null)
	case "$prev" in ''|*[!0-9]*) prev=0 ;; esac
	[ "$prev" -gt "$n" ] && n=$prev
	[ "$n" -ge "$WM_POLICY_MAX" ] && n=$WM_POLICY_MAX

	while [ "$i" -le "$n" ]; do
		t=$((WM_POLICY_PRIO + i))
		wm_del_rule "$t" 4
		wm_del_rule "$t" 6
		wm_flush_table $((WM_POLICY_T4 + i)) 4
		wm_flush_table $((WM_POLICY_T6 + i)) 6
		i=$((i + 1))
	done

	echo "$(wm_policy_sections | wc -l)" > "$WM_RUN/policy.count" 2>/dev/null
	nft delete table inet $WM_NFT_TAB 2>/dev/null
}

# Create the nft scaffolding for marked rules.  Priority -140 runs after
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

# Resolve hostnames through the system resolver, so the sets follow whatever
# dnsmasq currently answers.  Prints addresses of the requested family.
wm_resolve() {
	local fam="$1" typ=A a

	shift
	[ "$fam" = v6 ] && typ=AAAA
	for a in "$@"; do
		[ -n "$a" ] || continue
		timeout 6 nslookup -type=$typ "$a" 2>/dev/null |
			sed -n '/^Name:/,$p' | sed -n 's/^Address: *//p'
	done | awk -v fam="$fam" '
		fam == "v6" { if ($0 ~ /:/ && $0 !~ /^fe80/) print; next }
		{ if ($0 ~ /^[0-9][0-9.]*$/) print }
	'
}

# Fill one set from explicit elements; never fails when there is nothing to
# add, because an empty set is a valid state (the rule just matches nothing).
wm_nft_set_fill() {
	local set="$1" fam="$2" elts="" e

	shift 2
	nft flush set inet $WM_NFT_TAB "$set" 2>/dev/null
	[ -n "$*" ] || return 0

	# nft wants commas between elements.  Handing it a space separated list
	# is a syntax error, and because the exit status used to be ignored the
	# set silently stayed empty -- which looks exactly like "the rule matched
	# nothing" from the outside.
	for e in "$@"; do
		[ -n "$e" ] || continue
		elts="$elts${elts:+, }$e"
	done
	[ -n "$elts" ] || return 0

	nft add element inet $WM_NFT_TAB "$set" { $elts } 2>/dev/null
}

# Split a token list into "<family>\t<address|hostname>" pairs, keeping only
# what belongs to this family.  Hostnames stay for the resolver.
wm_policy_split() {
	local fam="$1" tok f

	shift
	for tok in "$@"; do
		[ -n "$tok" ] || continue
		f=$(wm_token_family "$tok")
		if [ -z "$f" ]; then
			echo "$tok"
		elif [ "$f" = "$fam" ]; then
			echo "$tok"
		fi
	done
}

# Build the address + hostname split for one selector list.
wm_policy_build_set() {
	local fam="$1" set="$2" addrs="" names="" a resolved

	shift 2
	for a in $(wm_policy_split "$fam" "$@"); do
		case "$(wm_token_family "$a")" in
			'') names="$names $a" ;;
			*)  addrs="$addrs $a" ;;
		esac
	done

	[ -n "$names" ] && resolved=$(wm_resolve "$fam" $names)

	wm_nft_set_create "$set" "$fam"
	# shellcheck disable=SC2086
	wm_nft_set_fill "$set" "$fam" $addrs $resolved
}

wm_policy_apply() {
	local idx=0 sec en fam match egress nh spec rule_prio table mark
	local srcs dsts dst_tokens dstset srcset have_dst have_src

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

		srcs=$(wm_policy_srcs "$sec")
		dsts=$(wm_policy_dst_tokens "$sec")

		have_src=0; [ -n "$(echo $srcs)" ] && have_src=1
		have_dst=0; [ -n "$(echo $dsts)" ] && have_dst=1

		if [ "$have_src" = "0" ] && [ "$have_dst" = "0" ]; then
			wm_log "rule $sec: no selector left, skipped"
			idx=$((idx + 1))
			continue
		fi

		# Cheap paths first: a single selector side that is plain addresses
		# needs no nft at all and survives a firewall flush.
		if [ "$have_src" = "1" ] && [ "$have_dst" = "0" ] &&
		   ! wm_list_has_host $srcs; then
			for v in $(wm_policy_split "$fam" $srcs); do
				if [ "$fam" = v6 ]; then
					ip -6 rule add from "$v" lookup "$table" prio "$rule_prio" 2>/dev/null
				else
					ip -4 rule add from "$v" lookup "$table" prio "$rule_prio" 2>/dev/null
				fi
			done
			idx=$((idx + 1))
			continue
		fi

		if [ "$have_src" = "0" ] && [ "$have_dst" = "1" ] &&
		   ! wm_list_has_host $dsts; then
			for v in $(wm_policy_split "$fam" $dsts); do
				if [ "$fam" = v6 ]; then
					ip -6 rule add to "$v" lookup "$table" prio "$rule_prio" 2>/dev/null
				else
					ip -4 rule add to "$v" lookup "$table" prio "$rule_prio" 2>/dev/null
				fi
			done
			idx=$((idx + 1))
			continue
		fi

		# Marked path: at least one side carries hostnames, or both sides
		# are constrained.  One nft rule per set, all OR-ing the same bits.
		wm_nft_init
		mark=$(( (idx + 1) << 16 ))
		dstset=""
		srcset=""

		if [ "$have_dst" = "1" ]; then
			dstset="d${idx}$([ "$fam" = v6 ] && echo 6 || echo 4)"
			# shellcheck disable=SC2086
			wm_policy_build_set "$fam" "$dstset" $dsts
		fi
		if [ "$have_src" = "1" ]; then
			srcset="s${idx}$([ "$fam" = v6 ] && echo 6 || echo 4)"
			# shellcheck disable=SC2086
			wm_policy_build_set "$fam" "$srcset" $srcs
		fi

		if [ -n "$srcset" ] && [ -n "$dstset" ]; then
			nft add rule inet $WM_NFT_TAB $WM_NFT_CHAIN \
				ip$([ "$fam" = v6 ] && echo 6) saddr @$srcset ip$([ "$fam" = v6 ] && echo 6) daddr @$dstset \
				meta mark set meta mark or $mark 2>/dev/null
		elif [ -n "$dstset" ]; then
			nft add rule inet $WM_NFT_TAB $WM_NFT_CHAIN \
				ip$([ "$fam" = v6 ] && echo 6) daddr @$dstset \
				meta mark set meta mark or $mark 2>/dev/null
		else
			nft add rule inet $WM_NFT_TAB $WM_NFT_CHAIN \
				ip$([ "$fam" = v6 ] && echo 6) saddr @$srcset \
				meta mark set meta mark or $mark 2>/dev/null
		fi

		if [ "$fam" = v6 ]; then
			ip -6 rule add fwmark "$(wm_policy_mark "$idx")" lookup "$table" prio "$rule_prio" 2>/dev/null
		else
			ip -4 rule add fwmark "$(wm_policy_mark "$idx")" lookup "$table" prio "$rule_prio" 2>/dev/null
		fi

		idx=$((idx + 1))
	done
}

# Re-resolve every marked rule without touching routes or other rules.  The
# daemon calls this on a timer because DNS answers rotate.
wm_policy_refresh_domains() {
	local idx=0 sec fam dstset srcset dsts srcs

	while :; do
		sec=$(wm_policy_sections | sed -n "$((idx + 1))p")
		[ -n "$sec" ] || break

		if [ "$(wm_conf_get "$sec" enabled)" != "0" ]; then
			fam=$(wm_conf_get "$sec" family); fam=${fam:-v4}
			dsts=$(wm_policy_dst_tokens "$sec")
			srcs=$(wm_policy_srcs "$sec")

			if [ -n "$(echo $dsts)" ]; then
				dstset="d${idx}$([ "$fam" = v6 ] && echo 6 || echo 4)"
				nft list set inet $WM_NFT_TAB "$dstset" >/dev/null 2>&1 && {
					# shellcheck disable=SC2086
					wm_policy_build_set "$fam" "$dstset" $dsts
				}
			fi
			if [ -n "$(echo $srcs)" ]; then
				srcset="s${idx}$([ "$fam" = v6 ] && echo 6 || echo 4)"
				nft list set inet $WM_NFT_TAB "$srcset" >/dev/null 2>&1 && {
					# shellcheck disable=SC2086
					wm_policy_build_set "$fam" "$srcset" $srcs
				}
			fi
		fi

		idx=$((idx + 1))
	done
}
