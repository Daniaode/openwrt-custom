#!/bin/sh
# Install this repository's packages into a LEDE tree.
#
# Runs on the build host, next to /root/lede. Everything the image needs is in
# this repo; nothing is copied by hand any more:
#
#   packages/<name>/            -> package/custom/<name>/   (own packages)
#   packages/adguardhome/       -> package/adguardhome/     (replaces the feed
#                                  package: prebuilt v1.0.1 binary)
#   packages/base-files-extra/  -> package/base-files/files/etc/uci-defaults/
#                                  package/base-files/files/lib/upgrade/keep.d/
#
# Base-files extras are numbered scripts that run on first boot and after an
# upgrade; keep.d entries are files sysupgrade must preserve.
set -eu

TOP="${1:-/root/lede}"
SRC="$(cd "$(dirname "$0")/.." && pwd)"

[ -d "$TOP/package" ] || { echo "not a LEDE tree: $TOP" >&2; exit 1; }

for d in "$SRC"/packages/*; do
	[ -d "$d" ] || continue
	name=$(basename "$d")
	case "$name" in
		adguardhome|base-files-extra) continue ;;
	esac
	mkdir -p "$TOP/package/custom/$name"
	# -u: content is authoritative but mtimes must not churn, or make rebuilds
	# the package (and everything downstream) on every sync.
	# Mirror, do not just copy: a file deleted from the repo (the old
	# view/multilink/common.js, for one) otherwise stays in the tree and keeps
	# getting packaged, which makes a clean source tree produce a stale image.
	# -a keeps mtimes so an unchanged package does not look modified.
	if command -v rsync >/dev/null 2>&1; then
		rsync -a --delete \
			--exclude '.built' --exclude '.prepared' --exclude '.configured' \
			--exclude '.dep_*' --exclude 'ipkg-*' \
			"$d/" "$TOP/package/custom/$name/"
	else
		cp -au "$d/." "$TOP/package/custom/$name/"
		( cd "$TOP/package/custom/$name" && find . -type f ) | while read -r f; do
			[ -f "$d/$f" ] || { echo "pruning stale $name/$f"; rm -f "$TOP/package/custom/$name/$f"; }
		done
	fi
done

rm -rf "$TOP/package/adguardhome"
mkdir -p "$TOP/package/adguardhome"
cp -a "$SRC/packages/adguardhome/." "$TOP/package/adguardhome/"

UD="$TOP/package/base-files/files/etc/uci-defaults"
KD="$TOP/package/base-files/files/lib/upgrade/keep.d"
mkdir -p "$UD" "$KD"
# Prune first: a script deleted from the repo must also leave the tree,
# otherwise the image keeps running it after the feature is gone.
#
# Only names this repo installed last run are considered.  The directory also
# holds upstream base-files scripts (50-root-passwd and friends); deleting
# those would silently reset the root password.
MAN="$UD/.repo-manifest"
if [ -f "$MAN" ]; then
	while read -r n; do
		[ -n "$n" ] || continue
		[ -f "$SRC/packages/base-files-extra/$n" ] || {
			echo "pruning stale uci-default $n"
			rm -f "$UD/$n"
		}
	done < "$MAN"
fi
for f in "$SRC"/packages/base-files-extra/[0-9][0-9]-*; do
	[ -f "$f" ] || continue
	cmp -s "$f" "$UD/$(basename "$f")" || { cp -f "$f" "$UD/$(basename "$f")"; chmod 755 "$UD/$(basename "$f")"; }
done
# Remember what we own, for the next run's pruning.
for f in "$SRC"/packages/base-files-extra/[0-9][0-9]-*; do
	[ -f "$f" ] || continue
	basename "$f"
done > "$MAN"

for f in "$SRC"/packages/base-files-extra/keep.d/*; do
	[ -f "$f" ] || continue
	cp -f "$f" "$KD/$(basename "$f")"
done

# Whole-file additions for base-files (helpers, not uci-defaults). Kept in a
# mirror so their permissions survive: an install script that has to be
# executable must keep its mode, and cp without -p does not guarantee it.
if [ -d "$SRC/packages/base-files-extra/root" ]; then
	BF="$TOP/package/base-files/files"
	BMAN="$BF/.extra-manifest"
	if [ -f "$BMAN" ]; then
		while read -r n; do
			[ -n "$n" ] || continue
			[ -f "$SRC/packages/base-files-extra/root/$n" ] || {
				echo "pruning stale base-files extra $n"
				rm -f "$BF/$n"
			}
		done < "$BMAN"
	fi
	( cd "$SRC/packages/base-files-extra/root" && find . -type f ) | while read -r n; do
		n=${n#./}
		mkdir -p "$BF/$(dirname "$n")"
		cmp -s "$SRC/packages/base-files-extra/root/$n" "$BF/$n" || \
			cp -f "$SRC/packages/base-files-extra/root/$n" "$BF/$n"
	done
	( cd "$SRC/packages/base-files-extra/root" && find . -type f ) | sed 's|^\./||' > "$BMAN"
fi

# luci-app-onliner carries a hard dependency on luci-app-wrtbwmon from its
# upstream Makefile, but none of its Lua code references it: it only lists
# ARP entries. Keeping the dependency installs a second per-IP accounting
# daemon that duplicates nlbwmon and, on this firmware, was running twice.
# Drop the dependency, keep the app.
ONLINER="$TOP/package/custom/luci-app-onliner/Makefile"
if [ -f "$ONLINER" ] && grep -q '^LUCI_DEPENDS:=+luci-app-wrtbwmon' "$ONLINER"; then
	sed -i 's|^LUCI_DEPENDS:=+luci-app-wrtbwmon$|LUCI_DEPENDS:=|' "$ONLINER"
fi

# Run each package's own build-time guards here, not from the package
# Makefile. luci.mk defines Build/Compile itself and is included *after* any
# define in the package Makefile, so `define Build/Compile` there is silently
# replaced -- the guard never runs. That is how luci-app-online-update shipped
# without its menu entry, its ACL or its executable bits: no sidebar entry, and
# rpcd refused every call because the helper was 644.
for t in "$SRC"/packages/*/tests/check-*.sh; do
	[ -f "$t" ] || continue
	sh "$t" || { echo "guard FAILED: $t" >&2; exit 1; }
done

echo "packages installed into $TOP"
