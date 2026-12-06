#!/usr/bin/env bash
# ==============================================================================
# 自動設定 GitHub Actions 部署金鑰、GitHub Secrets 並觸發首次部署
# 特色：
#   - 絕不印出任何私鑰或 Token 到終端機
#   - 只 commit .gitignore / .github/workflows/deploy-gcp.yml / gcp/，絕不動任何 submodule
#
# 用法：
#   ./gcp/scripts/04-setup-github-deploy.sh <PROJECT_ID> <ZONE> <VM_NAME> <GITHUB_REPO>
# ==============================================================================
set -euo pipefail

export CLOUDSDK_CORE_DISABLE_PROMPTS=1

PROJECT_ID="${1:-lenbotai-prod-0516}"
ZONE="${2:-us-west1-b}"
VM_NAME="${3:-lenbot-vm}"
GH_REPO="${4:-HandsomeGod0516/LenFirstWeb}"
GCLOUD="${GCLOUD_BIN:-$(command -v gcloud || echo /opt/homebrew/bin/gcloud)}"
GH="${GH_BIN:-$(command -v gh || echo /opt/homebrew/bin/gh)}"
KEY_PATH="${HOME}/.ssh/lenbot_gcp_deploy"

echo "🔍 [1/5] 取得 GCP VM 外部 IP 與 SSH 使用者名稱..."
EXTERNAL_IP="$("${GCLOUD}" compute instances describe "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --format='get(networkInterfaces[0].accessConfigs[0].natIP)')"
REMOTE_USER="$("${GCLOUD}" compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --quiet --command='whoami' | tr -d '\r\n')"
echo "✅ GCP_HOST=${EXTERNAL_IP}, GCP_USER=${REMOTE_USER}"

echo "🔑 [2/5] 建立並安裝 GitHub Actions 專用部署 SSH Key..."
mkdir -p "${HOME}/.ssh"
chmod 700 "${HOME}/.ssh"
if [ ! -f "${KEY_PATH}" ]; then
  ssh-keygen -t ed25519 -C "github-actions-lenbot" -f "${KEY_PATH}" -N "" >/dev/null
  chmod 600 "${KEY_PATH}"
fi
PUB_KEY="$(cat "${KEY_PATH}.pub")"

"${GCLOUD}" compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --quiet --command="\
  mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && \
  grep -qxF '${PUB_KEY}' ~/.ssh/authorized_keys || echo '${PUB_KEY}' >> ~/.ssh/authorized_keys"

# 驗證剛裝好的 SSH Key 可直連 VM，順便清理 macOS AppleDouble 檔並用精確 COUNT(*) 驗收資料庫
ssh -i "${KEY_PATH}" -o StrictHostKeyChecking=accept-new -o BatchMode=yes \
  "${REMOTE_USER}@${EXTERNAL_IP}" "bash -s" <<'EOF'
  set -euo pipefail
  echo "✅ Deploy SSH key 驗證成功"
  rm -f /opt/lenbot/app/data/uploads/._*
  echo "🖼️  實際圖片檔案數：$(find /opt/lenbot/app/data/uploads -maxdepth 1 -type f | wc -l)"
  echo "📊 MySQL 精確筆數驗證 (SELECT COUNT(*))："
  docker exec lenbot-mysql sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" lenbot_db -e "
    SELECT '\''users'\'' AS tbl, COUNT(*) AS cnt FROM users
    UNION ALL SELECT '\''projects'\'', COUNT(*) FROM projects
    UNION ALL SELECT '\''workout_menus'\'', COUNT(*) FROM workout_menus
    UNION ALL SELECT '\''workout_logs'\'', COUNT(*) FROM workout_logs
    UNION ALL SELECT '\''workout_log_sets'\'', COUNT(*) FROM workout_log_sets
    UNION ALL SELECT '\''chat_messages'\'', COUNT(*) FROM chat_messages
    UNION ALL SELECT '\''wishlist_items'\'', COUNT(*) FROM wishlist_items
    UNION ALL SELECT '\''gather_profiles'\'', COUNT(*) FROM gather_profiles;
  "'
EOF

echo "🔐 [3/5] 寫入 GitHub Actions Secrets (${GH_REPO})..."
printf '%s' "${EXTERNAL_IP}" | "${GH}" secret set GCP_HOST --repo "${GH_REPO}"
printf '%s' "${REMOTE_USER}" | "${GH}" secret set GCP_USER --repo "${GH_REPO}"
"${GH}" secret set GCP_SSH_KEY --repo "${GH_REPO}" < "${KEY_PATH}"
"${GH}" auth token | "${GH}" secret set SUBMODULES_PAT --repo "${GH_REPO}"
"${GH}" secret list --repo "${GH_REPO}"

echo "📦 [4/5] Commit 並推送 GCP 設定與 Workflow（不動任何子專案與本機未提交修改）..."
git add .gitignore .github/workflows/deploy-gcp.yml gcp
if ! git diff --cached --quiet; then
  git commit -m "feat(gcp): add e2-micro Docker Compose, migration scripts, and GitHub Actions deploy"
else
  echo "ℹ️  無新增 staged 變更，直接推送。"
fi
git push origin main

echo "🚀 [5/5] 等待 GitHub Actions 觸發並監看首次部署完成..."
sleep 8
RUN_ID="$("${GH}" run list --repo "${GH_REPO}" --workflow="deploy-gcp.yml" --limit 1 --json databaseId --jq '.[0].databaseId')"
echo "🔗 GitHub Actions Run ID: ${RUN_ID}"
"${GH}" run watch "${RUN_ID}" --repo "${GH_REPO}" --exit-status
echo "🎉 GitHub Actions 首次編譯與 GCP 部署成功！"
echo "🌐 測試 HTTP 回應 (http://${EXTERNAL_IP}/login)："
curl -sI -H "Host: lenbotai.com" "http://${EXTERNAL_IP}/login" | head -n 10
