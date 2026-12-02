#
# overlay-expand - grow the writable overlay into unused disk space.
#
# Why a separate package rather than a patch to base-files:
#   The behaviour is opt-in and must be removable. A device that does not want
#   it should be able to opkg remove it and keep booting on the embedded
#   overlay, which a base-files patch cannot offer.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=overlay-expand
PKG_VERSION:=1.0.0
PKG_RELEASE:=1

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=Daniaode

include $(INCLUDE_DIR)/package.mk

define Package/overlay-expand
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Grow the overlay filesystem into unused disk space
  PKGARCH:=all
  DEPENDS:=+parted +mkf2fs +kmod-fs-f2fs
endef

define Package/overlay-expand/description
Creates a partition in the unused tail of the boot disk and uses it as the
writable overlay, so an image flashed to a 20 GB or 50 GB disk uses the whole
disk instead of the 1.9 GB the image itself occupies. The embedded overlay is
left untouched and is used whenever the extra partition is absent, so a device
without free space behaves exactly as before.
endef

define Package/overlay-expand/conffiles
/etc/config/overlay
endef

define Build/Compile
endef

define Package/overlay-expand/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) ./files/overlay-expand.sh $(1)/usr/sbin/overlay-expand

	$(INSTALL_DIR) $(1)/lib/preinit
	$(INSTALL_BIN) ./files/15_overlay_expand $(1)/lib/preinit/15_overlay_expand

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/overlay-expand.init $(1)/etc/init.d/overlay-expand

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_DATA) ./files/overlay.config $(1)/etc/config/overlay

	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./files/90-overlay-expand $(1)/etc/uci-defaults/90-overlay-expand
endef

$(eval $(call BuildPackage,overlay-expand))
