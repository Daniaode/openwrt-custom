#
# LuCI frontend for the log black box.
#
include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI support for the log black box
LUCI_DESCRIPTION:=Configure persistent log retention and inspect what survived \
 the last reboot.
LUCI_DEPENDS:=+luci-base +logbox
LUCI_PKGARCH:=all

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=Daniaode

include $(TOPDIR)/feeds/luci/luci.mk

# luci.mk does not emit the marker that include/scan.mk greps for
# (`call BuildPackage`). Without this exact comment line the package is never
# added to the index and `make package/<name>/compile` fails with
# "No rule to make target", even though the sources are present.

# call BuildPackage - OpenWrt buildroot signature
