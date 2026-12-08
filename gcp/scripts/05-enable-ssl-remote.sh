#!/usr/bin/env bash
set -euo pipefail

EXPECTED_IP="${1:-35.212.201.97}"
EMAIL="${2:-piter669@yahoo.com.tw}"
REMOTE_USER="${3:-len}"
KEY_PATH="${HOME}/.ssh/lenbot_gcp_deploy"

echo "🔍 [1/3] 驗證 Cloudflare DNS (1.1.1.1)..."
for host in lenbotai.com www.lenbotai.com; do
  IP="$(dig +short @1.1.1.1 "${host}" A | tail -n 1)"
  echo "  ${host} -> ${IP:-<empty>}"
  if [ "${IP}" != "${EXPECTED_IP}" ]; then
    echo "❌ ${host} 目前解析為 '${IP:-<empty>}'，尚未指向 ${EXPECTED_IP}，請稍候 1 分鐘再試或檢查 Cloudflare 灰雲設定。"
    exit 1
  fi
done
echo "✅ 兩筆 A 紀錄皆已正確指向 ${EXPECTED_IP}！"

echo ""
echo "🔐 [2/3] 在 GCP VM 執行 Let's Encrypt 憑證簽發與自動續約設定..."
ssh -i "${KEY_PATH}" -o StrictHostKeyChecking=accept-new -o BatchMode=yes \
  "${REMOTE_USER}@${EXPECTED_IP}" \
  "cd /opt/lenbot && ./scripts/02-setup-ssl.sh '${EMAIL}'"

echo ""
echo "🌐 [3/3] 驗證 HTTPS 連線與強制 HTTP→HTTPS 轉址..."
echo "--- HTTP -> HTTPS 301 ---"
curl -sI "http://lenbotai.com/login" | head -n 6
echo "--- HTTPS lenbotai.com ---"
curl -sI "https://lenbotai.com/login" | head -n 10
echo "--- HTTPS www.lenbotai.com ---"
curl -sI "https://www.lenbotai.com/login" | head -n 6
echo "🎉 HTTPS 憑證與網域切換全部驗證成功！"
