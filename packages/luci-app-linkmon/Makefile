#
# LuCI frontend for linkmon.
#
include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI support for the WAN link supervisor
LUCI_DESCRIPTION:=Detects the WAN interface at runtime, probes IPv4/IPv6 \
 reachability and heals a broken link in stages.
LUCI_DEPENDS:=+luci-base +linkmon
LUCI_PKGARCH:=all

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=Daniaode

include $(TOPDIR)/feeds/luci/luci.mk

# luci.mk does not emit the marker include/scan.mk greps for
# (`call BuildPackage`). Without this exact comment the package is never
# added to the index and `make package/<name>/compile` fails with
# "No rule to make target" even though the sources are present.

# call BuildPackage - OpenWrt buildroot signature
