#!/bin/sh
# Apply the source overrides to a LEDE tree.
#
#   ./apply.sh [/root/lede]
#
# Each override is a whole-file replacement of a file that lives in feeds/.
# Whole-file replacement is used instead of patches on purpose: a patch fails
# to apply as soon as the upstream feed moves a single line, and the failure is
# easy to miss in a long build log. Copying the file either lands exactly the
# intended content or is obviously absent.
#
# Re-run after `./scripts/feeds update -a`.
#
# Why not package/custom/<same-name>/?
#   In this tree include/scan.mk records an override only as a config string
#   (CONFIG_OVERRIDE_PKGS). It does not redirect the build path, so a
#   same-named package under package/custom/ is never compiled. Anything that
#   must replace a feed package therefore has to be copied into the feed
#   itself. Packages that are new (no feed counterpart) live in
#   package/custom/ as normal.
set -eu

TOPDIR="${1:-/root/lede}"
SRC="$(cd "$(dirname "$0")" && pwd)"

[ -d "$TOPDIR/feeds" ] || { echo "not a LEDE tree: $TOPDIR" >&2; exit 1; }

copy() {
	src="$1"
	dst="$2"
	if [ ! -f "$src" ]; then
		echo "missing source: $src" >&2
		return 1
	fi
	# Only touch the destination when the content differs. Re-running this
	# script must not bump mtimes: doing so invalidated the kernel's build
	# stamps and turned every sync into a full kernel rebuild.
	if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
		echo "unchanged $(basename "$dst")"
		return 0
	fi
	mkdir -p "$(dirname "$dst")"
	cp -f "$src" "$dst"
	echo "installed $(basename "$dst")"
}

# mwan3 is not part of this image any more; multi-WAN lives in wanmgr.
# The init.d override that used to live here was removed with it.

# /etc/openwrt_release_baked has no owning package. It was dropped into the
# staging rootfs by hand for a past release, and opkg only ever removes files
# it owns, so it survived every rebuild since. The uci-defaults script prefers
# it over the tag shipped in luci-app-online-update, which made a brand new
# image report the old release number and re-offer an upgrade it already had.
STAGE="$TOPDIR/build_dir/target-x86_64_musl/root-x86"
if [ -f "$STAGE/etc/openwrt_release_baked" ]; then
	rm -f "$STAGE/etc/openwrt_release_baked"
	echo "removed stale /etc/openwrt_release_baked from staging rootfs"
fi

# open-vm-tools: send logs to syslog at warning level instead of writing
# 5 MB debug files into tmpfs.
copy "$SRC/open-vm-tools/etc/vmware-tools/tools.conf" \
     "$TOPDIR/feeds/packages/utils/open-vm-tools/files/tools.conf"

# x86 target defaults: drop what this box cannot use.
#   amd64-microcode  - the router is Intel (intel-microcode is kept)
#   kmod-drm-amdgpu  - no AMD GPU; also pulls amdgpu-firmware
#   sound stack      - a router has no audio role
copy "$SRC/x86/Makefile" \
     "$TOPDIR/target/linux/x86/Makefile"

# luci-app-adguardhome (ruFeng): honour a uci tcp_server switch. Upstream
# hardcodes tcp_server=0, so DNS over TCP bypassed AdGuardHome entirely.
copy "$SRC/adguardhome/etc/init.d/AdGuardHome" \
     "$TOPDIR/package/luci-app-adguardhome-rufeng/root/etc/init.d/AdGuardHome"

echo "overrides applied"
