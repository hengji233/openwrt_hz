include $(TOPDIR)/rules.mk

PKG_NAME:=xray-core
PKG_VERSION:=26.12.22
PKG_RELEASE:=1

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION)-arm64-v8a.zip
PKG_SOURCE_URL:=https://github.com/XTLS/Xray-core/releases/download/v$(PKG_VERSION)
PKG_SOURCE_URL_FILE:=Xray-linux-arm64-v8a.zip
PKG_HASH:=8285bb6947cd549abdee391ec022860bdf1230a410b4fc57bd2ecbedbe9c4bd6
PKG_LICENSE:=MPL-2.0
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

define Package/xray-core
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Xray core (official XTLS ARM64 release)
  URL:=https://github.com/XTLS/Xray-core
  DEPENDS:=@aarch64 +ca-bundle
endef

# Preserve the official executable as shipped.
RSTRIP:=:

define Build/Prepare
	printf '%s  %s\n' '$(PKG_HASH)' '$(DL_DIR)/$(PKG_SOURCE)' | sha256sum -c -
	$(INSTALL_DIR) $(PKG_BUILD_DIR)
	unzip -oq $(DL_DIR)/$(PKG_SOURCE) xray LICENSE -d $(PKG_BUILD_DIR)
endef

Build/Configure:=
Build/Compile:=

define Package/xray-core/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/xray $(1)/usr/bin/xray
endef

$(eval $(call BuildPackage,xray-core))
