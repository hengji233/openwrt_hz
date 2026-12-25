#!/usr/bin/env bash
# =====================================================================
# 一键配置本机到 Kwrt 路由器 (默认 root@192.168.10.1) 的 SSH 免密公钥登录
# OpenWrt/Kwrt (Dropbear) 公钥路径: /etc/dropbear/authorized_keys
# =====================================================================
set -euo pipefail

ROUTER_HOST="${ROUTER_HOST:-192.168.10.1}"
ROUTER_USER="${ROUTER_USER:-root}"
KEY_FILE="${HOME}/.ssh/id_ed25519"

if [ ! -f "${KEY_FILE}.pub" ]; then
    echo ">>> 本机尚未生成 ED25519 SSH 密钥，正在自动生成: ${KEY_FILE}"
    mkdir -p "${HOME}/.ssh"
    chmod 700 "${HOME}/.ssh"
    ssh-keygen -t ed25519 -N "" -f "${KEY_FILE}" -C "${USER}@kwrt-dev"
fi

PUBKEY="$(cat "${KEY_FILE}.pub")"
echo ">>> 正在将公钥写入 ${ROUTER_USER}@${ROUTER_HOST}:/etc/dropbear/authorized_keys (按提示输入一次路由器密码)..."

ssh -o StrictHostKeyChecking=accept-new "${ROUTER_USER}@${ROUTER_HOST}" \
    "mkdir -p /etc/dropbear && chmod 700 /etc/dropbear && touch /etc/dropbear/authorized_keys && grep -qxF '${PUBKEY}' /etc/dropbear/authorized_keys || echo '${PUBKEY}' >> /etc/dropbear/authorized_keys && chmod 600 /etc/dropbear/authorized_keys"

echo ">>> 验证免密登录..."
ssh -o BatchMode=yes "${ROUTER_USER}@${ROUTER_HOST}" "echo '✅ 免密 SSH 登录成功: ' && uname -a"
