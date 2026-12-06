#!/usr/bin/env bash
# ==============================================================================
# GCP e2-micro (1GB RAM) 主機初始化腳本
# 用途：
#   1. 建立 2GB Swap 虛擬記憶體並調整 swappiness（防止 Docker + MySQL OOM）
#   2. 安裝 Docker Engine、Docker Compose v2 plugin、Git、curl、htop、apache2-utils
#   3. 建立 /opt/lenbot 部署目錄結構
#   4. 啟用基本系統安全設定（Docker log 大小上限，避免塞爆 30GB 磁碟）
#
# 執行方式（在全新的 Ubuntu 24.04 / Debian 12 GCP VM 上）：
#   chmod +x 01-init-vm.sh && sudo ./01-init-vm.sh
# ==============================================================================
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "❌ 請使用 sudo 執行：sudo $0"
  exit 1
fi

TARGET_USER="${SUDO_USER:-$USER}"
APP_ROOT="/opt/lenbot"
SWAP_SIZE="2G"

echo "=========================================="
echo "🚀 [1/5] 建立 ${SWAP_SIZE} Swap 虛擬記憶體"
echo "=========================================="
if swapon --show | grep -q '/swapfile'; then
  echo "✅ /swapfile 已存在且啟用中，略過建立。"
else
  if [ ! -f /swapfile ]; then
    fallocate -l "${SWAP_SIZE}" /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=progress
    chmod 600 /swapfile
    mkswap /swapfile
  fi
  swapon /swapfile
  if ! grep -q '^/swapfile ' /etc/fstab; then
    echo '/swapfile none swap sw 0 0' >> /etc/fstab
  fi
  echo "✅ 已啟用 ${SWAP_SIZE} Swap 並寫入 /etc/fstab"
fi

# 調整核心記憶體參數：降低非必要 swap 寫入、優先保留目錄快取
cat >/etc/sysctl.d/99-lenbot-swap.conf <<'EOF'
vm.swappiness=20
vm.vfs_cache_pressure=50
EOF
sysctl --system >/dev/null
free -h

echo ""
echo "=========================================="
echo "📦 [2/5] 更新系統與安裝基礎套件 (git, curl, htpasswd)"
echo "=========================================="
apt-get update -y
apt-get install -y \
  ca-certificates \
  curl \
  gnupg \
  lsb-release \
  git \
  rsync \
  htop \
  apache2-utils \
  cron

echo ""
echo "=========================================="
echo "🐳 [3/5] 安裝 Docker Engine 與 Docker Compose v2"
echo "=========================================="
if command -v docker >/dev/null 2>&1; then
  echo "✅ Docker 已安裝：$(docker --version)"
else
  install -m 0755 -d /etc/apt/keyrings
  . /etc/os-release
  DISTRO_ID="${ID}"
  curl -fsSL "https://download.docker.com/linux/${DISTRO_ID}/gpg" -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc

  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/${DISTRO_ID} \
    ${VERSION_CODENAME} stable" >/etc/apt/sources.list.d/docker.list

  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
  echo "✅ Docker 安裝完成：$(docker --version)"
fi

docker compose version

if [ "${TARGET_USER}" != "root" ] && id "${TARGET_USER}" >/dev/null 2>&1; then
  usermod -aG docker "${TARGET_USER}"
  echo "✅ 已將使用者 ${TARGET_USER} 加入 docker 群組（重新登入 SSH 後生效）"
fi

echo ""
echo "=========================================="
echo "📝 [4/5] 限制 Docker Log 大小（保護 30GB 磁碟）"
echo "=========================================="
mkdir -p /etc/docker
if [ ! -f /etc/docker/daemon.json ]; then
  cat >/etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF
  systemctl restart docker
  echo "✅ 已設定 Docker json-file log 上限（每個容器最多 30MB）"
else
  echo "ℹ️  /etc/docker/daemon.json 已存在，未覆蓋，請手動確認 log-opts。"
fi

echo ""
echo "=========================================="
echo "📁 [5/5] 建立部署目錄結構：${APP_ROOT}"
echo "=========================================="
mkdir -p \
  "${APP_ROOT}/app/.output/public" \
  "${APP_ROOT}/app/data/uploads" \
  "${APP_ROOT}/data/mysql" \
  "${APP_ROOT}/backups" \
  "${APP_ROOT}/certbot/conf" \
  "${APP_ROOT}/certbot/www" \
  "${APP_ROOT}/nginx/auth" \
  "${APP_ROOT}/nginx/conf.d" \
  "${APP_ROOT}/mysql"

if [ "${TARGET_USER}" != "root" ] && id "${TARGET_USER}" >/dev/null 2>&1; then
  chown -R "${TARGET_USER}:${TARGET_USER}" "${APP_ROOT}"
fi

echo ""
echo "=========================================="
echo "🎉 主機初始化完成！"
echo "=========================================="
echo "下一步："
echo "  1. 登出再重新 SSH 登入（讓 docker 群組生效）"
echo "  2. 將 LenFirstWeb/gcp/ 的設定檔與 migration-bundle 上傳到 ${APP_ROOT}"
echo "  3. 編輯 ${APP_ROOT}/.env 填入正式密碼與 SESSION_SECRET"
echo "  4. 執行 docker compose up -d 啟動服務，再跑 02-setup-ssl.sh 申請免費 HTTPS 憑證"
