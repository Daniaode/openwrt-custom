# Quickstart (prebuilt upstream 0.18.0 binary) — vendored from the kiddin9 feed
# ipk so the image ships the same quickstart the fleet runs.
include $(TOPDIR)/rules.mk

PKG_NAME:=quickstart
PKG_VERSION:=0.18.0
PKG_RELEASE:=9

include $(INCLUDE_DIR)/package.mk

define Package/quickstart
	SECTION:=net
	CATEGORY:=Network
	SUBMENU:=Web Servers/Proxies
	TITLE:=Quickstart, the quick start.
	DEPENDS:=@(x86_64||aarch64||arm) +shadow-utils +shadow-useradd +mount-utils +block-mount +lsblk +e2fsprogs +parted \
		+smartmontools +smartd +smartmontools-drivedb +mdadm +ip-full +ubus +uci +bash
	URL:=https://easepi.linkease.com/
endef

define Package/quickstart/description
  Quickstart is a dashboard & user guide
endef

define Package/quickstart/conffiles
/etc/config/quickstart
endef

define Build/Compile
endef

define Package/quickstart/install
	$(CP) ./files-root/. $(1)/
endef

$(eval $(call BuildPackage,quickstart))
