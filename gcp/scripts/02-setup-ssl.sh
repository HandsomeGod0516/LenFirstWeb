#!/usr/bin/env bash
# ==============================================================================
# 申請免費 Let's Encrypt HTTPS (SSL) 憑證並切換 Nginx 到 HTTPS 設定
# 前置條件：
#   1. lenbotai.com 與 www.lenbotai.com 的 DNS A 紀錄已指向此 GCP VM 公網 IP
#   2. 若使用 Cloudflare，申請憑證當下建議先切 DNS Only（灰雲）或確認 80 port 通暢
#   3. GCP 防火牆已開通 TCP 80 與 TCP 443
#   4. /opt/lenbot 下已執行過 docker compose up -d（先跑 HTTP 設定）
#
# 用法：
#   cd /opt/lenbot
#   ./scripts/02-setup-ssl.sh you@example.com
# ==============================================================================
set -euo pipefail

EMAIL="${1:-}"
DOMAINS=("lenbotai.com" "www.lenbotai.com")
APP_ROOT="${APP_ROOT:-/opt/lenbot}"

if [ -z "${EMAIL}" ]; then
  echo "❌ 請提供 Let's Encrypt 通知用 Email："
  echo "   用法：$0 your-email@gmail.com"
  exit 1
fi

cd "${APP_ROOT}"

echo "🔍 [1/4] 檢查 HTTP 設定與 nginx 狀態..."
if [ ! -f "nginx/conf.d/default.conf" ]; then
  cp nginx/templates/lenbotai.http.conf nginx/conf.d/default.conf
fi
docker compose up -d nginx

echo "🔐 [2/4] 向 Let's Encrypt 申請 SSL 憑證 (${DOMAINS[*]})..."
DOMAIN_ARGS=()
for d in "${DOMAINS[@]}"; do
  DOMAIN_ARGS+=(-d "$d")
done

docker compose run --rm --entrypoint certbot certbot certonly \
  --webroot \
  --webroot-path=/var/www/certbot \
  --email "${EMAIL}" \
  --agree-tos \
  --no-eff-email \
  --rsa-key-size 4096 \
  "${DOMAIN_ARGS[@]}"

echo "🔁 [3/4] 切換 Nginx 為 HTTPS 設定並重載..."
cp nginx/templates/lenbotai.https.conf nginx/conf.d/default.conf
docker compose exec nginx nginx -t
docker compose exec nginx nginx -s reload

echo "⏰ [4/4] 設定每日自動檢查續約憑證 (cron)..."
CRON_CMD="15 3 * * * cd ${APP_ROOT} && docker compose run --rm --entrypoint certbot certbot renew --quiet && docker compose exec -T nginx nginx -s reload >> ${APP_ROOT}/backups/certbot-renew.log 2>&1"
(crontab -l 2>/dev/null | grep -v 'certbot renew' || true; echo "${CRON_CMD}") | crontab -

echo ""
echo "✅ HTTPS 憑證申請與自動續約設定完成！"
echo "   測試：curl -I https://lenbotai.com"
echo "   ⚠️  若網域掛在 Cloudflare 後方，請到 Cloudflare → SSL/TLS 設為「Full (strict)」。"
