#!/usr/bin/env bash
# ==============================================================================
# 方案 B：為 Adminer 啟用 Nginx Basic Auth 密碼保護（可選）
# 預設狀態下，Adminer 只綁定 127.0.0.1:8080（僅能透過方案 A 的 SSH Tunnel 連線）。
# 若需要透過瀏覽器直接連 https://lenbotai.com/db-admin/，執行此腳本即可加上雙層保護：
#   第一層：Nginx HTTP Basic Auth 帳號密碼
#   第二層：Adminer 登入頁的 MySQL 帳號密碼
#
# 用法（在 GCP VM 上）：
#   cd /opt/lenbot
#   ./scripts/03-setup-adminer-auth.sh <admin_username>
# 關閉方式：
#   ./scripts/03-setup-adminer-auth.sh --disable
# ==============================================================================
set -euo pipefail

APP_ROOT="${APP_ROOT:-/opt/lenbot}"
AUTH_FILE="${APP_ROOT}/nginx/auth/.htpasswd"
SNIPPET_DST="${APP_ROOT}/nginx/conf.d/adminer.inc"
SNIPPET_SRC="${APP_ROOT}/nginx/templates/adminer-basic-auth.inc"

cd "${APP_ROOT}"

if [ "${1:-}" = "--disable" ]; then
  cat >"${SNIPPET_DST}" <<'EOF'
# Adminer web route disabled (default). Use SSH Tunnel: ssh -L 8080:127.0.0.1:8080 <vm>
EOF
  docker compose exec nginx nginx -t
  docker compose exec nginx nginx -s reload
  echo "✅ 已關閉 /db-admin/ 網頁入口（仍可透過 SSH Tunnel 使用 Adminer）。"
  exit 0
fi

USERNAME="${1:-}"
if [ -z "${USERNAME}" ]; then
  echo "❌ 請指定 Basic Auth 帳號名稱："
  echo "   啟用：$0 dbadmin"
  echo "   關閉：$0 --disable"
  exit 1
fi

if ! command -v htpasswd >/dev/null 2>&1; then
  echo "❌ 找不到 htpasswd，請先安裝：sudo apt-get install -y apache2-utils"
  exit 1
fi

mkdir -p "$(dirname "${AUTH_FILE}")"
echo "🔑 請輸入要給 Nginx Basic Auth 使用者「${USERNAME}」設定的密碼："
if [ -f "${AUTH_FILE}" ]; then
  htpasswd -B "${AUTH_FILE}" "${USERNAME}"
else
  htpasswd -c -B "${AUTH_FILE}" "${USERNAME}"
fi
chmod 644 "${AUTH_FILE}"

cp "${SNIPPET_SRC}" "${SNIPPET_DST}"
docker compose exec nginx nginx -t
docker compose exec nginx nginx -s reload

echo ""
echo "✅ 已啟用受 Basic Auth 保護的 Adminer！"
echo "   網址：https://lenbotai.com/db-admin/"
echo "   登入畫面中："
echo "     System:   MySQL"
echo "     Server:   mysql"
echo "     Username: root"
echo "     Password: (.env 裡的 MYSQL_ROOT_PASSWORD)"
echo "     Database: lenbot_db"
