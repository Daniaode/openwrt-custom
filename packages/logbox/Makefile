#
# Log black box for LEDE x86.
#
# Persists the kernel+syslog ring buffer to disk so the messages that precede a
# reboot (crash, power loss, watchdog reset) survive it, and flags the boot
# after an unclean shutdown.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=logbox
PKG_VERSION:=1.0.0
PKG_RELEASE:=1

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=Daniaode

include $(INCLUDE_DIR)/package.mk

define Package/logbox
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Persistent log black box with crash-boot detection
  PKGARCH:=all
  DEPENDS:=+busybox
endef

define Package/logbox/description
Writes the syslog ring buffer to persistent storage with a size cap and
rotation, so logs from before a reboot are still readable afterwards. Also
records whether the previous boot ended cleanly and preserves the last log
generation when it did not.
endef

define Package/logbox/conffiles
/etc/config/logbox
endef

# Required for a package with no src/: without an empty Build/Compile the
# buildroot still runs make inside PKG_BUILD_DIR, which does not exist, and the
# build fails with "No targets specified and no makefile found".
define Build/Compile
endef

define Package/logbox/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) ./files/logbox.sh $(1)/usr/bin/logbox.sh
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/logbox.init $(1)/etc/init.d/logbox
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_DATA) ./files/logbox.config $(1)/etc/config/logbox
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./files/90-logbox $(1)/etc/uci-defaults/90-logbox
endef

$(eval $(call BuildPackage,logbox))
