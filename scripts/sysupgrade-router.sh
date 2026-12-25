#!/usr/bin/env bash
# =====================================================================
# 安全刷机脚本：校验机型 board_name、MTD UBI 分区布局及 sysupgrade -T 元数据后升级
# 用法:
#   ./scripts/sysupgrade-router.sh <*-squashfs-sysupgrade.bin>          # 默认保留配置升级
#   ./scripts/sysupgrade-router.sh <*-squashfs-sysupgrade.bin> --clean  # 不保留配置（恢复默认配置）
# =====================================================================
set -euo pipefail

ROUTER_HOST="${ROUTER_HOST:-192.168.10.1}"
ROUTER_USER="${ROUTER_USER:-root}"
EXPECTED_BOARD="cmcc,rax3000m-nand"
EXPECTED_UBI_HEX="07200000"

if [ "$#" -lt 1 ]; then
    echo "用法: $0 <kwrt-*-cmcc_rax3000m-nand-squashfs-sysupgrade.bin> [--clean]"
    exit 1
fi

FW_FILE="$1"
CLEAN_MODE="${2:-}"

if [ ! -f "$FW_FILE" ]; then
    echo "❌ 找不到固件文件: $FW_FILE"
    exit 1
fi

if [[ "$(basename "$FW_FILE")" != *sysupgrade* ]]; then
    echo "❌ 请传入 *-sysupgrade.bin 升级镜像（不要用 factory.bin 执行 sysupgrade）"
    exit 1
fi

echo ">>> [1/4] 检查目标路由器 (${ROUTER_HOST}) 硬件型号与闪存分区..."
REMOTE_INFO="$(ssh "${ROUTER_USER}@${ROUTER_HOST}" 'cat /tmp/sysinfo/board_name; grep "\"ubi\"" /proc/mtd')"
REMOTE_BOARD="$(echo "$REMOTE_INFO" | sed -n '1p' | tr -d '\r')"
REMOTE_MTD="$(echo "$REMOTE_INFO" | sed -n '2p' | tr -d '\r')"

echo "    路由器 board_name : ${REMOTE_BOARD}"
echo "    路由器 UBI 分区   : ${REMOTE_MTD}"

if [ "$REMOTE_BOARD" != "$EXPECTED_BOARD" ]; then
    echo "❌ 机型不匹配！期望 ${EXPECTED_BOARD}，实际为 ${REMOTE_BOARD}，已中止刷机。"
    exit 1
fi

if [[ "$REMOTE_MTD" != *"${EXPECTED_UBI_HEX}"* ]]; then
    echo "❌ UBI 分区大小不是 ${EXPECTED_UBI_HEX} (114MB 布局)！为防止变砖已中止刷机。"
    exit 1
fi

echo ">>> [2/4] 上传固件到路由器内存盘 /tmp/firmware-sysupgrade.bin ..."
scp -O "$FW_FILE" "${ROUTER_USER}@${ROUTER_HOST}:/tmp/firmware-sysupgrade.bin" 2>/dev/null \
    || scp "$FW_FILE" "${ROUTER_USER}@${ROUTER_HOST}:/tmp/firmware-sysupgrade.bin"

echo ">>> [3/4] 调用路由器 sysupgrade -T 校验固件完整性与硬件兼容性..."
ssh "${ROUTER_USER}@${ROUTER_HOST}" "sysupgrade -T /tmp/firmware-sysupgrade.bin"

UPGRADE_ARGS="-v"
MODE_DESC="保留现有配置"
if [ "$CLEAN_MODE" = "--clean" ]; then
    UPGRADE_ARGS="-n -v"
    MODE_DESC="不保留配置（应用固件内置默认配置）"
fi

echo ""
echo "✅ 固件校验全部通过！准备执行系统升级（模式: ${MODE_DESC}）"
read -r -p "确认立即刷入并重启路由器 ${ROUTER_HOST} 吗？[y/N] " confirm
if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "已取消刷机，清理远端临时文件..."
    ssh "${ROUTER_USER}@${ROUTER_HOST}" "rm -f /tmp/firmware-sysupgrade.bin"
    exit 0
fi

echo ">>> [4/4] 开始执行 sysupgrade ${UPGRADE_ARGS}（路由器将自动重启，请等待约 1~2 分钟重连）..."
ssh "${ROUTER_USER}@${ROUTER_HOST}" "sysupgrade ${UPGRADE_ARGS} /tmp/firmware-sysupgrade.bin" || true
