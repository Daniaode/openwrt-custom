#
# linkmon — WAN link supervisor with staged self-healing.
#
# Shipped as its own package rather than as an override of feeds watchcat:
# in this LEDE tree include/scan.mk only records the override in a config
# string, it does not redirect the build path, so a same-named package under
# package/custom/ is silently never compiled. A distinct name has no such
# conflict.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=linkmon
PKG_VERSION:=1.0.0
PKG_RELEASE:=1

PKG_MAINTAINER:=Daniaode
PKG_LICENSE:=GPL-2.0

include $(INCLUDE_DIR)/package.mk

define Package/linkmon
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=WAN link supervisor: probes IPv4/IPv6, heals in stages
  PKGARCH:=all
  DEPENDS:=+jsonfilter
endef

define Package/linkmon/description
Probes upstream reachability over IPv4 and IPv6 and recovers a broken WAN by
escalating through ifup -> network reload -> reboot. The WAN interface is
discovered at runtime, so PPPoE and DHCP deployments need no configuration.
Escalation is staged, and reboot escalation is opt-in.
endef

define Package/linkmon/conffiles
/etc/config/linkmon
endef

define Build/Compile
endef

define Package/linkmon/install
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/linkmon.init $(1)/etc/init.d/linkmon
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) ./files/linkmon.sh $(1)/usr/bin/linkmon.sh
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_DATA) ./files/linkmon.config $(1)/etc/config/linkmon
endef

$(eval $(call BuildPackage,linkmon))
