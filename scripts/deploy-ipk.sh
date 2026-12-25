#!/usr/bin/env bash
# =====================================================================
# 将云端编译下载的 .ipk 软件包一键推送到路由器并安装测试
# 用法: ./scripts/deploy-ipk.sh path/to/hello-kwrt_1.0.0-r1_all.ipk [更多.ipk...]
# =====================================================================
set -euo pipefail

ROUTER_HOST="${ROUTER_HOST:-192.168.10.1}"
ROUTER_USER="${ROUTER_USER:-root}"

if [ "$#" -lt 1 ]; then
    echo "用法: $0 <package1.ipk> [package2.ipk ...]"
    exit 1
fi

REMOTE_FILES=()
for ipk in "$@"; do
    if [ ! -f "$ipk" ]; then
        echo "❌ 找不到文件: $ipk"
        exit 1
    fi
    base="$(basename "$ipk")"
    echo ">>> 上传 ${base} -> ${ROUTER_USER}@${ROUTER_HOST}:/tmp/${base}"
    scp -O "$ipk" "${ROUTER_USER}@${ROUTER_HOST}:/tmp/${base}" 2>/dev/null \
        || scp "$ipk" "${ROUTER_USER}@${ROUTER_HOST}:/tmp/${base}"
    REMOTE_FILES+=("/tmp/${base}")
done

echo ">>> 在路由器上执行 opkg install --force-reinstall ..."
ssh "${ROUTER_USER}@${ROUTER_HOST}" "opkg install --force-reinstall ${REMOTE_FILES[*]} && rm -f ${REMOTE_FILES[*]}"
echo "✅ 软件包部署与安装完成！"
