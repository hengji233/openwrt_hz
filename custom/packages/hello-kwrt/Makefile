include $(TOPDIR)/rules.mk

PKG_NAME:=hello-kwrt
PKG_VERSION:=1.0.0
PKG_RELEASE:=1

PKG_MAINTAINER:=Custom Builder
PKG_LICENSE:=MIT

include $(INCLUDE_DIR)/package.mk

define Package/hello-kwrt
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Custom Kwrt package template for RAX3000M
  PKGARCH:=all
endef

define Package/hello-kwrt/description
  A minimal custom package template for testing Kwrt cloud builds and SSH deployment.
endef

define Build/Prepare
	true
endef

define Build/Configure
	true
endef

define Build/Compile
	true
endef

define Package/hello-kwrt/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) ./files/hello-kwrt $(1)/usr/bin/hello-kwrt
endef

$(eval $(call BuildPackage,hello-kwrt))
