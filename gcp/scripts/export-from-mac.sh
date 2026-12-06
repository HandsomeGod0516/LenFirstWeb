#!/usr/bin/env bash
# ==============================================================================
# 從舊 Mac 匯出完整搬移包（只讀取、絕不刪除或修改任何舊資料！）
# 匯出內容到 gcp/migration-bundle/<timestamp>/：
#   1. lenbot_db.sql.gz      — MySQL 8.0 完整熱備份 (single-transaction, utf8mb4, routines/triggers/events)
#   2. uploads.tar.gz        — portal-main/data/uploads/ 全部圖片與 Gather 資產
#   3. SHA256SUMS.txt        — 檔案完整性校驗碼
#
# 用法（在 Mac 的 LenFirstWeb 根目錄執行）：
#   ./gcp/scripts/export-from-mac.sh
# 選擇性自動傳送到 GCP VM：
#   ./gcp/scripts/export-from-mac.sh <gcp-user>@<gcp-ip>
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
CONTAINER="${MYSQL_CONTAINER:-lenbot-mysql}"
DB_NAME="${MYSQL_DATABASE:-lenbot_db}"
STAMP="$(date +%Y%m%d_%H%M%S)"
OUT_DIR="${REPO_ROOT}/gcp/migration-bundle/${STAMP}"
LATEST_LINK="${REPO_ROOT}/gcp/migration-bundle/latest"
UPLOADS_DIR="${REPO_ROOT}/portal-main/data/uploads"
REMOTE_TARGET="${1:-}"

mkdir -p "${OUT_DIR}"

echo "=========================================="
echo "📤 [1/3] 匯出 MySQL 資料庫 (${CONTAINER} / ${DB_NAME})"
echo "    （唯讀熱備份，不會影響或刪除任何現有資料）"
echo "=========================================="
if ! docker ps --format '{{.Names}}' | grep -qx "${CONTAINER}"; then
  echo "❌ 找不到正在執行的容器：${CONTAINER}"
  echo "   請先確認 Docker Desktop 與 MySQL 容器已啟動。"
  exit 1
fi

# --single-transaction 保證 InnoDB 一致性快照、不鎖表
# --routines --triggers --events --hex-blob --set-gtid-purged=OFF 確保跨主機匯入乾淨無錯
docker exec "${CONTAINER}" sh -c \
  'exec mysqldump \
    --single-transaction \
    --quick \
    --routines \
    --triggers \
    --events \
    --hex-blob \
    --set-gtid-purged=OFF \
    --default-character-set=utf8mb4 \
    -uroot -p"$MYSQL_ROOT_PASSWORD" \
    "${MYSQL_DATABASE:-lenbot_db}"' \
  | gzip -9 > "${OUT_DIR}/${DB_NAME}.sql.gz"

# 驗證 gzip 檔非空且包含 SQL 結尾標記
if ! gzip -t "${OUT_DIR}/${DB_NAME}.sql.gz"; then
  echo "❌ SQL 備份壓縮檔損毀！"
  exit 1
fi
if ! gunzip -c "${OUT_DIR}/${DB_NAME}.sql.gz" | tail -n 20 | grep -q "Dump completed"; then
  echo "❌ mysqldump 未正常完成（找不到 Dump completed 標記）！"
  exit 1
fi
echo "✅ 資料庫匯出完成：${OUT_DIR}/${DB_NAME}.sql.gz ($(du -h "${OUT_DIR}/${DB_NAME}.sql.gz" | awk '{print $1}'))"

echo ""
echo "=========================================="
echo "🖼️  [2/3] 打包上傳圖片與 Gather 資產"
echo "=========================================="
if [ -d "${UPLOADS_DIR}" ]; then
  tar -czf "${OUT_DIR}/uploads.tar.gz" -C "${UPLOADS_DIR}" .
  echo "✅ 圖片資產打包完成：${OUT_DIR}/uploads.tar.gz ($(du -h "${OUT_DIR}/uploads.tar.gz" | awk '{print $1}'))"
else
  echo "ℹ️  找不到 ${UPLOADS_DIR}，建立空的 uploads.tar.gz。"
  tar -czf "${OUT_DIR}/uploads.tar.gz" --files-from /dev/null
fi

echo ""
echo "=========================================="
echo "🔒 [3/3] 產生 SHA256 校驗碼"
echo "=========================================="
(
  cd "${OUT_DIR}"
  shasum -a 256 "${DB_NAME}.sql.gz" "uploads.tar.gz" > SHA256SUMS.txt
)
ln -sfn "${STAMP}" "${LATEST_LINK}"
cat "${OUT_DIR}/SHA256SUMS.txt"

echo ""
echo "✅ 本機搬移包已準備就緒：${OUT_DIR}"

if [ -n "${REMOTE_TARGET}" ]; then
  echo ""
  echo "=========================================="
  echo "🚀 上傳 GCP 設定檔與搬移包到 ${REMOTE_TARGET}:/opt/lenbot"
  echo "=========================================="
  rsync -avz --exclude 'migration-bundle' --exclude '.env' --exclude 'data' --exclude 'backups' --exclude 'certbot' \
    "${REPO_ROOT}/gcp/" "${REMOTE_TARGET}:/opt/lenbot/"
  ssh "${REMOTE_TARGET}" "mkdir -p /opt/lenbot/migration-bundle/${STAMP}"
  scp "${OUT_DIR}/${DB_NAME}.sql.gz" "${OUT_DIR}/uploads.tar.gz" "${OUT_DIR}/SHA256SUMS.txt" \
    "${REMOTE_TARGET}:/opt/lenbot/migration-bundle/${STAMP}/"
  echo "✅ 已全數上傳到 ${REMOTE_TARGET}:/opt/lenbot/"
  echo "下一步：SSH 進 GCP 執行："
  echo "  cd /opt/lenbot && ./scripts/import-to-gcp.sh /opt/lenbot/migration-bundle/${STAMP}"
else
  echo ""
  echo "📋 手動上傳到 GCP VM 的指令範例："
  echo "  # 1. 上傳 gcp/ 設定檔"
  echo "  rsync -avz --exclude 'migration-bundle' --exclude '.env' gcp/ <gcp-user>@<gcp-ip>:/opt/lenbot/"
  echo "  # 2. 上傳搬移資料包"
  echo "  scp -r \"${OUT_DIR}\" <gcp-user>@<gcp-ip>:/opt/lenbot/migration-bundle/"
fi
