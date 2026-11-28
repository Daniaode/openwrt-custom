include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-speedlimit
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=MIT

LUCI_TITLE:=Bandwidth shaping (tc/HTB) that coexists with flow offload
LUCI_DEPENDS:=+tc-full +kmod-sched-core +kmod-ifb +kmod-sched-cake +conntrack
LUCI_PKGARCH:=all

include $(TOPDIR)/feeds/luci/luci.mk

define Package/luci-app-speedlimit/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	chmod 755 /usr/sbin/speedlimit /etc/init.d/speedlimit /usr/libexec/rpcd/luci.speedlimit
	chmod 644 /usr/lib/speedlimit/sample.awk
	/etc/init.d/speedlimit enable
	/etc/init.d/rpcd restart >/dev/null 2>&1
}
exit 0
endef

define Package/luci-app-speedlimit/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	/etc/init.d/speedlimit stop >/dev/null 2>&1
	/etc/init.d/speedlimit disable
	tc qdisc del dev $$(uci -q get network.lan.device || echo br-lan) root 2>/dev/null
}
exit 0
endef

# call BuildPackage - OpenWrt buildroot signature
