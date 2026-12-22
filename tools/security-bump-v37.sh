#!/bin/sh
# v37：修 GHSA-788h-w5m4-j5xv（uhttpd /ubus 预认证堆破坏，CVE-2026-53921 类）+ 同批 OpenWrt 安全公告。
# 对 LEDE 树 package/ 下这些包做 source 版本 bump（25.12.7 / upstream 安全提交）。
# 用法：sh tools/security-bump-v37.sh /root/lede
set -e
T="${1:-/root/lede}"
setv() { # file date version
	sed -i "s/^PKG_SOURCE_DATE:=.*/PKG_SOURCE_DATE:=$2/; s/^PKG_SOURCE_VERSION:=.*/PKG_SOURCE_VERSION:=$3/; /^PKG_MIRROR_HASH:=/d" "$1"
}
sver() { # file release
	sed -i "s/^PKG_RELEASE:=.*/PKG_RELEASE:=$2/" "$1"
}
# uhttpd: 2026-11-05 93b05e0b — ubus list response bounds / repeated path / size cap (GHSA-788h-w5m4-j5xv, CVSS 9.8)
setv "$T/package/network/services/uhttpd/Makefile" 2026-11-05 93b05e0b65d91c23c5aa8fdde378df1f174ec71d
sver "$T/package/network/services/uhttpd/Makefile" 2
# procd: 2026-12-14 e9c33ebe — hotplug env var injection / forged uevents (GHSA-prm4-4v9v-r56r, GHSA-mj72-jhc6-x82j)
setv "$T/package/system/procd/Makefile" 2026-12-14 e9c33ebee813ec41021537ec912969db541d8665
rm -f "$T/package/system/procd/patches/002-system-update-RISC-V-CPU-info.patch"
# rpcd: 2026-10-04 d99f703e — session id in runtime file names (GHSA-r2w2-q7cw-cfp2)；symlink ACL fix e37ed9d8 已在原版
setv "$T/package/system/rpcd/Makefile" 2026-10-04 d99f703e4035d03fbcfbada3cb697db346c2b984
# libubox: 2026-11-03 20bea2ba — blobmsg_format_json OOB read (GHSA-r59q-rcp6-w5j2)
setv "$T/package/libs/libubox/Makefile" 2026-11-03 20bea2ba777dec6e62e15415ded5ffd8be1a5f18
# odhcpd: 2026-12-20 666cf43f — 2026-12 批次修复
setv "$T/package/network/services/odhcpd/Makefile" 2026-12-20 666cf43f94699e55f2dcbe87b805e1548e4d658e
# ustream-ssl: 2026-12-16 56be6cb4 — 只向通过证书校验的对端发 pending data (GHSA-w2jm-pvcf-5gwp)
setv "$T/package/libs/ustream-ssl/Makefile" 2026-12-16 56be6cb483d6dc241a46a01b477e45af062123dd
echo "security bumps applied to $T"
