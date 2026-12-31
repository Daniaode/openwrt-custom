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

# Removing a feed file. Same reasoning as copy(): a deletion that only lives in
# this repo has to be re-applied after every `feeds update`.
remove() {
	if [ -e "$1" ]; then
		rm -f "$1"
		echo "removed $(basename "$1")"
	else
		echo "already absent $(basename "$1")"
	fi
}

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

# Whole-directory replacement, for a package whose feed copy is just an older
# snapshot of upstream. rsync keeps unchanged mtimes, so a re-run is a no-op.
copy_tree() {
	src="$1"
	dst="$2"
	if [ ! -d "$src" ]; then
		echo "missing source dir: $src" >&2
		return 1
	fi
	if command -v rsync >/dev/null 2>&1; then
		rsync -a --delete "$src/" "$dst/"
	else
		mkdir -p "$dst"
		cp -a "$src/." "$dst/"
	fi
	echo "synced $(basename "$dst")"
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

# 0015-i386-time.patch is dropped: every hunk lives inside #ifdef __i386__,
# which is not compiled on this x86_64 target, and upstream restructured
# HgfsConvertFromNtTimeNsec() so the patch no longer applies at all.
remove "$TOPDIR/feeds/packages/utils/open-vm-tools/patches/0015-i386-time.patch"

# ... and the one patch that stops applying once the version moves.
copy "$SRC/open-vm-tools/patches/0005-Use-configure-to-test-for-feature-instead-of-platfor.patch" \
     "$TOPDIR/feeds/packages/utils/open-vm-tools/patches/0005-Use-configure-to-test-for-feature-instead-of-platfor.patch"

# open-vm-tools: the feed pins 12.0.0 (2021); upstream is 13.1.10. Bump the
# whole Makefile so the version, source name, hash and build dir stay in step.
copy "$SRC/open-vm-tools/Makefile" \
     "$TOPDIR/feeds/packages/utils/open-vm-tools/Makefile"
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

# luci-mod-system flash view: offer "恢复出厂设置" on an ext4 root.
# Upstream only shows the button when /proc/mtd has rootfs_data or /proc/mounts
# has an overlayfs root, so a combined ext4 image never gets it -- and the stock
# firstboot cannot reset such a system anyway. The override delegates to
# /usr/sbin/factory-reset (base-files-extra), which restores a first-boot
# snapshot. Everything else in the file is identical to the feed version.
copy "$SRC/luci-mod-system/htdocs/luci-static/resources/view/system/flash.js" \
     "$TOPDIR/feeds/luci/modules/luci-mod-system/htdocs/luci-static/resources/view/system/flash.js"

# luci-app-adguardhome (ruFeng): honour a uci tcp_server switch. Upstream
# hardcodes tcp_server=0, so DNS over TCP bypassed AdGuardHome entirely.
copy "$SRC/adguardhome/etc/init.d/AdGuardHome" \
     "$TOPDIR/package/luci-app-adguardhome-rufeng/root/etc/init.d/AdGuardHome"

# luci-app-adguardhome (ruFeng) update_core.sh: `stop nobackup` makes rc.common
# pass the argument to procd as an instance name -> "instance nobackup not
# found" error every time "Update core" is clicked. Use the NOBACKUP env var
# the init's stop_service now also honours.
copy "$SRC/adguardhome/usr/share/AdGuardHome/update_core.sh" \
     "$TOPDIR/package/luci-app-adguardhome-rufeng/root/usr/share/AdGuardHome/update_core.sh"

# ---- plugin versions bumped to the latest upstream (2026-12-18)

# luci-app-passwall: feed snapshot is 26.11.23, upstream main is 26.12.13.
# Vendor the whole package (same tree layout, rsync keeps it identical).
copy_tree "$SRC/passwall-pkg/luci-app-passwall" \
          "$TOPDIR/feeds/luci/applications/luci-app-passwall"

# xray-core: package/xray-core was 26.10.17; the feed carries 26.11.9 with
# matching patches (including the Cronet build fixes). Replace it wholesale.
copy "$SRC/xray-core/Makefile" "$TOPDIR/package/xray-core/Makefile"
for p in "$SRC"/xray-core/patches/*.patch; do
	copy "$p" "$TOPDIR/package/xray-core/patches/$(basename "$p")"
done

# microsocks 1.0.4 -> 1.0.5 (hash from the helloworld feed copy of the same upstream tag)
copy "$SRC/microsocks/Makefile" "$TOPDIR/feeds/packages/net/microsocks/Makefile"

# sing-box 1.14.6 -> 1.14.10, mihomo 1.19.32 -> 1.19.35, hysteria 2.13.0 -> 2.14.1
copy "$SRC/sing-box/Makefile" "$TOPDIR/feeds/packages/net/sing-box/Makefile"
copy "$SRC/mihomo/Makefile" "$TOPDIR/feeds/helloworld/mihomo/Makefile"
copy "$SRC/hysteria/Makefile" "$TOPDIR/feeds/helloworld/hysteria/Makefile"

# smartdns 47.1 -> 48.5.20261230 (passwall-packages main; DNS shunt smartdns uses it)
copy "$SRC/smartdns/Makefile" "$TOPDIR/feeds/packages/net/smartdns/Makefile"

# passwall plugins bumped to latest upstream passwall-packages (2027-01-01):
# geoview 0.2.6 -> 0.2.9, v2ray-geodata -> Loyalsoldier 2026-12-31
copy "$SRC/geoview/Makefile" "$TOPDIR/feeds/packages/net/geoview/Makefile"
copy "$SRC/v2ray-geodata/Makefile" "$TOPDIR/feeds/packages/net/v2ray-geodata/Makefile"
# sing-box 1.14.10 -> 1.14.13, xray-core 26.11.9 -> 26.12.31 (Makefiles above)

# luci-app-passwall: run dns-stack-sync before the app reads its config. With
# AdGuardHome in redirect mode both services claim LAN:53; whichever wins
# disables the other (see /usr/sbin/dns-stack-sync in base-files-extra).
copy "$SRC/passwall/etc/init.d/passwall" \
     "$TOPDIR/feeds/luci/applications/luci-app-passwall/root/etc/init.d/passwall"

echo "overrides applied"

# dnsmasq: this tree's init never reads uci `addnmount` (passwall uses it to
# mount /tmp/etc/passwall/acl/default/dnsmasq.d into the ujail); without it
# dns_shunt=dnsmasq crash-loops with "cannot access directory".
copy "$SRC/dnsmasq/files/dnsmasq.init" \
     "$TOPDIR/package/network/services/dnsmasq/files/dnsmasq.init"

# luci-base ui.js: guard the tab group init against non-pane data-tab elements
# (openclash's config_upload template puts data-tab on buttons -> new luci
# 26.361 initTabGroup() dereferences a missing childNode and throws, making
# /admin/services/openclash page error out).
copy "$SRC/luci-base/ui.js" \
     "$TOPDIR/feeds/luci/modules/luci-base/htdocs/luci-static/resources/ui.js"
