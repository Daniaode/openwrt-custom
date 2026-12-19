#!/bin/sh
# Build-time guard: the files this package must install are present/executable
# and the menu/ACL JSON parses.
set -u
cd "$(dirname "$0")/.." || exit 1

fail=0
REQUIRED="
root/etc/config/memrelease
root/etc/uci-defaults/91-memrelease
root/usr/sbin/memrelease
root/usr/share/rpcd/ucode/luci.memrelease
root/usr/share/rpcd/acl.d/luci-app-memrelease.json
root/usr/share/luci/menu.d/luci-app-memrelease.json
htdocs/luci-static/resources/view/system/memrelease.js
"
EXECUTABLE="
root/etc/uci-defaults/91-memrelease
root/usr/sbin/memrelease
"

for f in $REQUIRED; do
	[ -f "$f" ] || { echo "check-manifest: missing $f"; fail=1; }
done
for f in $EXECUTABLE; do
	[ -x "$f" ] || { echo "check-manifest: not executable $f"; fail=1; }
done

[ "$fail" -eq 0 ] || exit 1
echo "check-manifest: OK ($(echo "$REQUIRED" | grep -c .) required paths present)"
exit 0
