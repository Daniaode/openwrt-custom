#!/bin/sh
# Push this repo to the build host and install it into the LEDE tree.
#
#   ./tools/sync-to-build.sh [root@172.16.99.13] [--build]
#
# The repo is mirrored to /root/openwrt-custom on the build host so that
# overrides/apply.sh can run there too. Without --build only the tree is
# updated; with --build the driver runs afterwards.
set -eu

HOST="${1:-root@172.16.99.13}"
BUILD="${2:-}"
SRC="$(cd "$(dirname "$0")/.." && pwd)"
DST="$(ssh "$HOST" 'printf %s "$HOME"')/openwrt-custom"

if command -v rsync >/dev/null 2>&1; then
	rsync -a --delete --exclude .git "$SRC/" "$HOST:$DST/"
else
	ssh "$HOST" "mkdir -p '$DST'"
	tar -C "$SRC" -czf - . | ssh "$HOST" "tar -C '$DST' -xzf -"
fi

ssh "$HOST" "$DST/overrides/apply.sh /root/lede && $DST/tools/install-packages.sh /root/lede"

if [ "$BUILD" = "--build" ]; then
	ssh "$HOST" /root/lede/build.sh
fi
