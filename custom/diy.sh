#!/bin/bash
# =====================================================================
# 用户自定义编译预处理脚本 (在官方 common/diy.sh 和 mediatek_filogic/diy.sh 之后执行)
# 当前工作目录: OpenWrt 源码根目录 (openwrt/)
# =====================================================================
set -euo pipefail

CUSTOM_DIR="${GITHUB_WORKSPACE:-$(cd .. && pwd)}/custom"
LAN_IP="${CUSTOM_LAN_IP:-192.168.10.1}"

echo ">>> [custom/diy.sh] 应用用户专属定制 (默认 LAN IP: ${LAN_IP})"

# 1. 修改固件默认管理 IP (替换 common/diy.sh 写入的 10.0.0.1)
if [ -f package/base-files/files/bin/config_generate ]; then
    LAN_PREFIX="${LAN_IP%.*}"
    sed -i "s/10\.0\.0\.1/${LAN_IP}/g" package/base-files/files/bin/config_generate
    sed -i "s/10\.0\.0/${LAN_PREFIX}/g" package/base-files/files/bin/config_generate
fi

# 2. 拉取最新 Loyalsoldier 版 geoip.dat / geosite.dat 内置进固件 /rom/usr/share/v2ray/ (方案一兜底基线)
echo ">>> [custom/diy.sh] 下载最新 Loyalsoldier v2ray-rules-dat 规则库内置进 ROM..."
mkdir -p files/usr/share/v2ray
wget -q --tries=3 --timeout=30 \
    https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat \
    -O files/usr/share/v2ray/geoip.dat
wget -q --tries=3 --timeout=30 \
    https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat \
    -O files/usr/share/v2ray/geosite.dat
ls -lh files/usr/share/v2ray/*.dat

# 3. 注入 custom/packages/ 下的自研或覆盖软件包
if [ -d "${CUSTOM_DIR}/packages" ] && [ -n "$(ls -A "${CUSTOM_DIR}/packages" 2>/dev/null)" ]; then
    echo ">>> [custom/diy.sh] 同步自定义软件包 -> package/custom/"
    mkdir -p package/custom
    cp -rf "${CUSTOM_DIR}/packages/"* package/custom/
    # Keep only the local xray-core recipe so PassWall2 cannot pull the feed build.
    rm -f package/feeds/{kiddin9,packages}/xray-core
fi

# 4. 注入 custom/files/ 下的固件内置覆盖文件 (打包到路由器根目录 /)
if [ -d "${CUSTOM_DIR}/files" ] && [ -n "$(ls -A "${CUSTOM_DIR}/files" 2>/dev/null)" ]; then
    echo ">>> [custom/diy.sh] 同步自定义 rootfs 覆盖文件 -> files/"
    mkdir -p files
    cp -rf "${CUSTOM_DIR}/files/"* files/
    chmod +x \
        files/etc/uci-defaults/* \
        files/etc/init.d/* \
        files/etc/hotplug.d/*/* \
        files/usr/libexec/* 2>/dev/null || true
fi

# 4. 应用 custom/patches/ 下的自定义源码补丁 (*.patch)
if [ -d "${CUSTOM_DIR}/patches" ]; then
    shopt -s nullglob
    for patch_file in "${CUSTOM_DIR}/patches/"*.patch; do
        echo ">>> [custom/diy.sh] 应用自定义补丁: $(basename "$patch_file")"
        patch -d ./ --no-backup-if-mismatch -p1 < "$patch_file"
    done
    shopt -u nullglob
fi

echo ">>> [custom/diy.sh] 用户定制注入完成"
