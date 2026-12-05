include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-multilink
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only

LUCI_TITLE:=LuCI multi-WAN manager (probe / policy / balance / multi-dial)
LUCI_DEPENDS:=+luci-base +wanmgr +jq +curl +iputils-arping +kmod-macvlan
LUCI_PKGARCH:=all

include $(TOPDIR)/feeds/luci/luci.mk

define Package/luci-app-multilink/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	chmod 755 /usr/libexec/rpcd/wanmgr /etc/init.d/wanmgr /usr/sbin/wanmgr 2>/dev/null
	/etc/init.d/wanmgr enable
	/etc/init.d/wanmgr restart >/dev/null 2>&1
	/etc/init.d/rpcd restart >/dev/null 2>&1
}
exit 0
endef

define Package/luci-app-multilink/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	/etc/init.d/wanmgr stop >/dev/null 2>&1
	/etc/init.d/wanmgr disable
}
exit 0
endef

# call BuildPackage - OpenWrt buildroot signature
