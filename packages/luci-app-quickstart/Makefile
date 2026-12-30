# LuCI app for Quickstart 0.18.0 (prebuilt assets, vendored from the kiddin9 ipk)
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-quickstart
PKG_VERSION:=0.18.0-r1
PKG_RELEASE:=58
PKGARCH:=all

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-quickstart
	SECTION:=luci
	CATEGORY:=LuCI
	SUBMENU:=3. Applications
	TITLE:=LuCI support for quickstart
	DEPENDS:=+quickstart +ttyd +luci-lua-runtime
endef

define Package/luci-app-quickstart/description
  LuCI support for quickstart
endef

define Build/Compile
endef

define Package/luci-app-quickstart/install
	$(CP) ./files-root/. $(1)/
endef

$(eval $(call BuildPackage,luci-app-quickstart))
