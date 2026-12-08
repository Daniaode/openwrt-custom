#!/bin/sh
# 把发版产物的机械部分同步到 GitHub 主页仓库（Daniaode/openwrt-x86）。
#
#   ./tools/sync-release-repo.sh v29-20261208 R26.12.8 [--push]
#
# 做的事：manifest、RELEASE_SHA256SUMS、README 的「当前版本」表。
# 不做的事：README 正文（introduction / 本版重点）与 RELEASE_NOTES.md 的
# 叙述，那些是人和模型写的，脚本不猜。
#
# 不加 --push 时只改工作区并打印 diff，方便先看一眼。
set -eu

TAG="${1:?usage: $0 <tag> <revision> [--push]}"
REV="${2:?usage: $0 <tag> <revision> [--push]}"
PUSH="${3:-}"

HOST="${BUILD_HOST:-root@172.16.99.13}"
TOKEN="$(ssh "$HOST" 'cat /root/.ghtoken')"
REPO="${REPO_DIR:-/root/openwrt-x86}"
BIN="/root/lede/bin/targets/x86/64"
SRC="$(cd "$(dirname "$0")/.." && pwd)"

if [ ! -d "$REPO/.git" ]; then
	git clone -q "https://x-access-token:$TOKEN@github.com/Daniaode/openwrt-x86.git" "$REPO"
fi
git -C "$REPO" pull -q --rebase

# manifest 与统计
ssh "$HOST" "cat $BIN/openwrt-x86-64-generic.manifest" > "$REPO/manifest/openwrt-x86-64-generic.manifest"
M="$REPO/manifest/openwrt-x86-64-generic.manifest"
total=$(wc -l < "$M" | tr -d ' ')
kmod=$(grep -c '^kmod-' "$M" || true)
luci=$(grep -c '^luci-app-' "$M" || true)
i18n=$(grep -c '^luci-i18n-.*-zh-cn' "$M" || true)

# 五个发布资产
ASSETS="openwrt-x86-64-generic-ext4-combined.img.gz
openwrt-x86-64-generic-ext4-combined-efi.img.gz
openwrt-x86-64-generic-squashfs-combined.img.gz
openwrt-x86-64-generic-squashfs-combined-efi.img.gz
openwrt-x86-64-generic.manifest"
: > "$REPO/RELEASE_SHA256SUMS"
for a in $ASSETS; do
	ssh "$HOST" "cd $BIN && sha256sum $a" >> "$REPO/RELEASE_SHA256SUMS"
done

# README 的「当前版本」表：只改值，不动结构
python3 - "$REPO/README.md" "$TAG" "$REV" "$total" "$kmod" "$luci" "$i18n" <<'PY'
import re, sys
p, tag, rev, total, kmod, luci, i18n = sys.argv[1:8]
s = open(p).read()
vals = {
    '版本标识': '`%s`' % rev,
    'baked tag': '`%s`' % tag,
    '软件包总数': '**%s**' % total,
    '其中内核模块': kmod,
    '其中 LuCI 应用': luci,
    '其中 LuCI 中文语言包': i18n,
}
for k, v in vals.items():
    s = re.sub(r'(\| ' + re.escape(k) + r' \| )[^|\n]+( \|)',
               lambda m: m.group(1) + v + m.group(2), s, count=1)
open(p, 'w').write(s)
PY

echo "== $REPO 变更"
git -C "$REPO" --no-pager diff --stat

if [ "$PUSH" = "--push" ]; then
	git -C "$REPO" add -A
	git -C "$REPO" -c user.name="Daniaode" \
		-c user.email="Daniaode@users.noreply.github.com" \
		commit -q -m "release: sync homepage metadata to $TAG"
	git -C "$REPO" push -q "https://x-access-token:$TOKEN@github.com/Daniaode/openwrt-x86.git" HEAD:master
	echo "pushed: $TAG ($REV, $total packages, $kmod kmod, $luci luci-app, $i18n i18n)"
else
	echo "dry run: 加 --push 才会提交并推送"
fi
