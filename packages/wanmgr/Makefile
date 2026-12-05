include $(TOPDIR)/rules.mk

PKG_NAME:=wanmgr
PKG_VERSION:=1.0.0
PKG_RELEASE:=1

PKG_MAINTAINER:=Daniaode
PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk

define Package/wanmgr
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Multi-WAN manager: link probe, policy routing, load balancing
  DEPENDS:=+jq +ip-full +iputils-arping +curl +kmod-macvlan +nftables-json +kmod-pppoe +ppp-mod-pppoe
  PKGARCH:=all
endef

define Package/wanmgr/description
  Multi-WAN manager for this firmware. Owns four things mwan3 used to do in
  one opaque pile of shell:

    * WAN discovery and per-family (IPv4/IPv6) link probing with debounce
    * policy routing (source/destination based egress selection)
    * weighted per-flow load balancing across several WANs
    * multi-dial (macvlan + PPPoE) without a dependency on mwan3

  State is published as JSON in /var/run/wanmgr/state.json.
endef

define Package/wanmgr/conffiles
/etc/config/multilink
endef

define Build/Compile
endef

define Package/wanmgr/install
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/etc/config/multilink $(1)/etc/config/multilink

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/wanmgr $(1)/etc/init.d/wanmgr

	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) ./files/usr/sbin/wanmgr $(1)/usr/sbin/wanmgr

	$(INSTALL_DIR) $(1)/usr/lib/wanmgr
	$(INSTALL_DATA) ./files/usr/lib/wanmgr/*.sh $(1)/usr/lib/wanmgr/

	$(INSTALL_DIR) $(1)/etc/sysctl.d
	$(INSTALL_CONF) ./files/etc/sysctl.d/99-multilink.conf $(1)/etc/sysctl.d/99-multilink.conf

	$(INSTALL_DIR) $(1)/usr/libexec/rpcd
	$(INSTALL_BIN) ./files/usr/libexec/rpcd/wanmgr $(1)/usr/libexec/rpcd/wanmgr
endef

$(eval $(call BuildPackage,wanmgr))
