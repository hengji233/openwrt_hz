#!/usr/bin/env bash
# =====================================================================
# 从路由器同步最新已安装软件包清单到 custom/snapshots/router-installed-packages.txt
# =====================================================================
set -euo pipefail

ROUTER_HOST="${ROUTER_HOST:-192.168.10.1}"
ROUTER_USER="${ROUTER_USER:-root}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SNAPSHOT_FILE="${REPO_ROOT}/custom/snapshots/router-installed-packages.txt"

echo ">>> 正在从 ${ROUTER_USER}@${ROUTER_HOST} 导出已安装软件包..."
ssh "${ROUTER_USER}@${ROUTER_HOST}" "opkg list-installed" | tr -d '\r' | sort > "${SNAPSHOT_FILE}"

echo "✅ 已更新快照: ${SNAPSHOT_FILE} (共 $(wc -l < "${SNAPSHOT_FILE}") 个包)"
echo ">>> 当前已安装的 LuCI 应用:"
grep '^luci-app-' "${SNAPSHOT_FILE}" || true
