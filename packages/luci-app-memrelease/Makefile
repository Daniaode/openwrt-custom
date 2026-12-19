#
# Copyright (C) 2026
#
# This is free software, licensed under the Apache License, Version 2.0.
#

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-memrelease
PKG_VERSION:=1.0.0
PKG_RELEASE:=1

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=Daniaode

LUCI_TITLE:=LuCI memory release (drop caches) with schedule
LUCI_DESCRIPTION:=Drop page cache/dentries/inodes on demand or on a schedule (cron).
LUCI_DEPENDS:=+luci-base +rpcd +rpcd-mod-ucode +ucode
LUCI_PKGARCH:=all

define Package/luci-app-memrelease/conffiles
/etc/config/memrelease
endef

define Package/luci-app-memrelease/postinst
#!/bin/sh
[ -n "$$IPKG_INSTROOT" ] || {
	/etc/init.d/rpcd reload >/dev/null 2>&1 || true
}
exit 0
endef

define Build/Compile
	$(CURDIR)/tests/check-manifest.sh
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
