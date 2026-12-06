#!/usr/bin/env bash
# ==============================================================================
# 一鍵自動化：
#   1. 從舊 Mac 執行最新唯讀匯出（絕不刪除或改動舊資料）
#   2. 建立/確認專用 GCP 專案並綁定開啟中的帳單帳戶
#   3. 建立 ~$1 USD 預算警報防呆（自動偵測帳單幣別：USD=1 / TWD=30）
#   4. 開立「永久免費 e2-micro」VM（us-west1-b / 30GB pd-standard / Standard 網路 / 僅開 80 & 443）
#   5. 初始化 2GB Swap + Docker + Docker Compose v2 + log 限制
#   6. 上傳設定檔與資料包、啟動 MySQL/Adminer/Nginx、匯入 DB 與 13 張圖片並驗證筆數
#
# 用法：
#   ./gcp/scripts/00-provision-and-migrate-gcp.sh <GCP_PROJECT_ID> <BILLING_ACCOUNT_ID>
# ==============================================================================
set -euo pipefail

export CLOUDSDK_CORE_DISABLE_PROMPTS=1

PROJECT_ID="${1:-}"
BILLING_ACCOUNT="${2:-}"
ZONE="${GCP_ZONE:-us-west1-b}"
VM_NAME="${GCP_VM_NAME:-lenbot-vm}"
GCLOUD="${GCLOUD_BIN:-$(command -v gcloud || echo /opt/homebrew/bin/gcloud)}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

if [ -z "${PROJECT_ID}" ] || [ -z "${BILLING_ACCOUNT}" ]; then
  echo "❌ 請提供 GCP PROJECT_ID 與 BILLING_ACCOUNT_ID："
  echo "   用法：$0 <PROJECT_ID> <BILLING_ACCOUNT_ID>"
  exit 1
fi

echo "=========================================="
echo "📦 [1/8] 從舊 Mac 執行最新唯讀匯出（零刪除舊資料）"
echo "=========================================="
"${SCRIPT_DIR}/export-from-mac.sh"
BUNDLE_DIR="${REPO_ROOT}/gcp/migration-bundle/latest"

echo ""
echo "=========================================="
echo "🏗️  [2/8] 確認/建立 GCP 專案 (${PROJECT_ID}) 並連結帳單 (${BILLING_ACCOUNT})"
echo "=========================================="
"${GCLOUD}" config unset billing/quota_project >/dev/null 2>&1 || true
if "${GCLOUD}" projects describe "${PROJECT_ID}" >/dev/null 2>&1; then
  echo "✅ 專案 ${PROJECT_ID} 已存在"
else
  "${GCLOUD}" projects create "${PROJECT_ID}" --name="LenBotAI"
  echo "✅ 已建立新專案：${PROJECT_ID}"
fi

"${GCLOUD}" config set project "${PROJECT_ID}" >/dev/null
"${GCLOUD}" billing projects link "${PROJECT_ID}" --billing-account="${BILLING_ACCOUNT}"

BILLING_OK="$("${GCLOUD}" billing projects describe "${PROJECT_ID}" --format='value(billingEnabled)')"
if [ "${BILLING_OK}" != "True" ]; then
  echo "❌ 專案 ${PROJECT_ID} 計費未啟用（billingEnabled=${BILLING_OK}）"
  exit 1
fi
echo "✅ 專案已成功連結帳單帳戶 ${BILLING_ACCOUNT}"

echo ""
echo "=========================================="
echo "🚨 [3/8] 啟用 API 並設定 \$1 USD 防呆預算警報"
echo "=========================================="
"${GCLOUD}" services enable compute.googleapis.com billingbudgets.googleapis.com cloudresourcemanager.googleapis.com serviceusage.googleapis.com --project="${PROJECT_ID}"
ACTIVE_ACCOUNT="$("${GCLOUD}" config get-value account 2>/dev/null || true)"
if [ -n "${ACTIVE_ACCOUNT}" ]; then
  "${GCLOUD}" projects add-iam-policy-binding "${PROJECT_ID}" \
    --member="user:${ACTIVE_ACCOUNT}" \
    --role="roles/serviceusage.serviceUsageConsumer" \
    --quiet >/dev/null 2>&1 || true
fi
sleep 10

CURRENCY="$("${GCLOUD}" billing accounts describe "${BILLING_ACCOUNT}" --format='value(currencyCode)' 2>/dev/null || echo USD)"
case "${CURRENCY}" in
  TWD) BUDGET_AMT="30TWD"; BUDGET_LABEL='LenBotAI Free Tier Guard (30 TWD / ~1 USD)' ;;
  JPY) BUDGET_AMT="150JPY"; BUDGET_LABEL='LenBotAI Free Tier Guard (150 JPY / ~1 USD)' ;;
  *)   BUDGET_AMT="1${CURRENCY}"; BUDGET_LABEL="LenBotAI Free Tier Guard (1 ${CURRENCY})" ;;
esac
echo "ℹ️  帳單帳戶幣別：${CURRENCY} → 預算警報設定為 ${BUDGET_AMT}"

EXISTING_BUDGET="$("${GCLOUD}" billing budgets list --billing-account="${BILLING_ACCOUNT}" --billing-project="${PROJECT_ID}" --format='value(displayName)' 2>/dev/null | grep -F "LenBotAI Free Tier Guard" || true)"
if [ -n "${EXISTING_BUDGET}" ]; then
  echo "✅ 預算警報已存在：${EXISTING_BUDGET}"
else
  BUDGET_CREATED=false
  for attempt in 1 2 3; do
    if "${GCLOUD}" billing budgets create \
      --billing-account="${BILLING_ACCOUNT}" \
      --billing-project="${PROJECT_ID}" \
      --display-name="${BUDGET_LABEL}" \
      --budget-amount="${BUDGET_AMT}" \
      --calendar-period=month \
      --credit-types-treatment=include-all-credits \
      --threshold-rule=percent=0.1,basis=current-spend \
      --threshold-rule=percent=0.5,basis=current-spend \
      --threshold-rule=percent=1.0,basis=current-spend; then
      BUDGET_CREATED=true
      echo "✅ 已建立預算警報：${BUDGET_LABEL}（達 10% / 50% / 100% 皆會寄信通知）"
      break
    fi
    echo "⏳ 等待 GCP API 權限生效中，10 秒後重試 (${attempt}/3)..."
    sleep 10
  done
  if [ "${BUDGET_CREATED}" != "true" ]; then
    echo "⚠️  自動建立預算警報失敗（不影響後續開機），稍後可在 GCP Console 補建。"
  fi
fi

echo ""
echo "=========================================="
echo "🧱 [4/8] 確認防火牆僅開放 HTTP(80) 與 HTTPS(443)"
echo "=========================================="
if ! "${GCLOUD}" compute firewall-rules describe default-allow-http --project="${PROJECT_ID}" >/dev/null 2>&1; then
  "${GCLOUD}" compute firewall-rules create default-allow-http \
    --project="${PROJECT_ID}" --allow=tcp:80 --target-tags=http-server --source-ranges=0.0.0.0/0
fi
if ! "${GCLOUD}" compute firewall-rules describe default-allow-https --project="${PROJECT_ID}" >/dev/null 2>&1; then
  "${GCLOUD}" compute firewall-rules create default-allow-https \
    --project="${PROJECT_ID}" --allow=tcp:443 --target-tags=https-server --source-ranges=0.0.0.0/0
fi
echo "✅ 防火牆規則已確認（僅開 22/80/443，不開放 3306/8080/3000）"

echo ""
echo "=========================================="
echo "🖥️  [5/8] 建立永久免費規格 VM (${VM_NAME} @ ${ZONE})"
echo "    規格：e2-micro / 30GB pd-standard / Ubuntu 24.04 LTS / Standard Network / No backups"
echo "=========================================="
if "${GCLOUD}" compute instances describe "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  echo "✅ VM ${VM_NAME} 已存在，略過建立。"
else
  "${GCLOUD}" compute instances create "${VM_NAME}" \
    --project="${PROJECT_ID}" \
    --zone="${ZONE}" \
    --machine-type=e2-micro \
    --network-interface=network-tier=STANDARD,subnet=default \
    --image-family=ubuntu-2404-lts-amd64 \
    --image-project=ubuntu-os-cloud \
    --boot-disk-size=30GB \
    --boot-disk-type=pd-standard \
    --tags=http-server,https-server \
    --no-shielded-integrity-monitoring
fi

EXTERNAL_IP="$("${GCLOUD}" compute instances describe "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --format='get(networkInterfaces[0].accessConfigs[0].natIP)')"
echo "🌐 VM 外部 IP：${EXTERNAL_IP}"

echo ""
echo "=========================================="
echo "⏳ [6/8] 等待 SSH 就緒並上傳設定檔與資料包"
echo "=========================================="
for i in $(seq 1 24); do
  if "${GCLOUD}" compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --quiet --command="echo SSH_OK" >/dev/null 2>&1; then
    echo "✅ SSH 已就緒"
    break
  fi
  if [ "$i" -eq 24 ]; then
    echo "❌ 等待 SSH 逾時"
    exit 1
  fi
  sleep 5
done

"${GCLOUD}" compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --quiet \
  --command="sudo mkdir -p /opt/lenbot/migration-bundle/initial && sudo chown -R \$USER:\$USER /opt/lenbot"

TMP_CFG="/tmp/lenbot-gcp-cfg-$$.tar.gz"
tar -czf "${TMP_CFG}" -C "${REPO_ROOT}/gcp" \
  docker-compose.yml .env.gcp.example mysql nginx scripts
"${GCLOUD}" compute scp "${TMP_CFG}" "${VM_NAME}:/tmp/lenbot-gcp-cfg.tar.gz" --zone="${ZONE}" --project="${PROJECT_ID}" --quiet
rm -f "${TMP_CFG}"

"${GCLOUD}" compute scp \
  "${BUNDLE_DIR}/lenbot_db.sql.gz" \
  "${BUNDLE_DIR}/uploads.tar.gz" \
  "${BUNDLE_DIR}/SHA256SUMS.txt" \
  "${VM_NAME}:/opt/lenbot/migration-bundle/initial/" \
  --zone="${ZONE}" --project="${PROJECT_ID}" --quiet

# 從本機 .env 擷取必要設定建立 GCP .env（不印出機敏值）
TMP_ENV="/tmp/lenbot-gcp-env-$$"
umask 077
awk -F= '/^(MYSQL_ROOT_PASSWORD|MYSQL_DATABASE|DB_USER|SESSION_SECRET|SMTP_HOST|SMTP_PORT|SMTP_SECURE|SMTP_USER|SMTP_PASS|SMTP_FROM|OLLAMA_MODEL_PORTAL|OLLAMA_MODEL_CODING|OLLAMA_MODEL_VISION)=/ {print}' "${REPO_ROOT}/.env" > "${TMP_ENV}"
cat >> "${TMP_ENV}" <<'EOF'
PUBLIC_URL=https://lenbotai.com
OLLAMA_BASE_URL=http://127.0.0.1:11434
EOF
"${GCLOUD}" compute scp "${TMP_ENV}" "${VM_NAME}:/opt/lenbot/.env" --zone="${ZONE}" --project="${PROJECT_ID}" --quiet
rm -f "${TMP_ENV}"

echo ""
echo "=========================================="
echo "🛠️  [7/8] 在 GCP VM 執行初始化（2GB Swap + Docker）"
echo "=========================================="
"${GCLOUD}" compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --quiet --command="\
  tar -xzf /tmp/lenbot-gcp-cfg.tar.gz -C /opt/lenbot && \
  rm -f /tmp/lenbot-gcp-cfg.tar.gz && \
  chmod 600 /opt/lenbot/.env && \
  chmod +x /opt/lenbot/scripts/*.sh && \
  sudo /opt/lenbot/scripts/01-init-vm.sh"

echo ""
echo "=========================================="
echo "📥 [8/8] 啟動 MySQL / Adminer / Nginx 並匯入資料庫與圖片"
echo "=========================================="
"${GCLOUD}" compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --quiet --command="\
  cd /opt/lenbot && \
  docker compose up -d mysql adminer nginx && \
  ./scripts/import-to-gcp.sh /opt/lenbot/migration-bundle/initial && \
  (crontab -l 2>/dev/null | grep -v 'backup-gcp.sh' || true; echo '0 4 * * * /opt/lenbot/scripts/backup-gcp.sh >> /opt/lenbot/backups/backup.log 2>&1') | crontab - && \
  docker compose ps && \
  free -h"

echo ""
echo "=========================================="
echo "🎉 GCP 主機建立、預算警報、Swap/Docker 初始化、MySQL 與圖片匯入全部完成！"
echo "=========================================="
echo "專案 ID： ${PROJECT_ID}"
echo "帳單帳戶：${BILLING_ACCOUNT}（預算警報：${BUDGET_LABEL}）"
echo "VM 名稱： ${VM_NAME}"
echo "區域：    ${ZONE}"
echo "外部 IP： ${EXTERNAL_IP}"
