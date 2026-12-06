#!/usr/bin/env bash
# ==============================================================================
# 在 GCP VM 上匯入從舊 Mac 匯出的 MySQL 資料與圖片資產
# 特點：
#   - 匯入前先驗 SHA256SUMS.txt 確保檔案傳輸無損
#   - 若 GCP MySQL 內已有舊資料，會先自動備份一份到 /opt/lenbot/backups/ 再匯入
#   - 匯入完成後自動列出各資料表筆數供對帳
#
# 用法（在 GCP VM 的 /opt/lenbot 執行）：
#   cd /opt/lenbot
#   ./scripts/import-to-gcp.sh /opt/lenbot/migration-bundle/<timestamp>
# ==============================================================================
set -euo pipefail

BUNDLE_DIR="${1:-}"
APP_ROOT="${APP_ROOT:-/opt/lenbot}"
CONTAINER="${MYSQL_CONTAINER:-lenbot-mysql}"
DB_NAME="${MYSQL_DATABASE:-lenbot_db}"

if [ -z "${BUNDLE_DIR}" ] || [ ! -d "${BUNDLE_DIR}" ]; then
  echo "❌ 請指定搬移包目錄："
  echo "   用法：$0 /opt/lenbot/migration-bundle/<timestamp>"
  exit 1
fi

SQL_GZ="${BUNDLE_DIR}/${DB_NAME}.sql.gz"
UPLOADS_TGZ="${BUNDLE_DIR}/uploads.tar.gz"

if [ ! -f "${SQL_GZ}" ]; then
  echo "❌ 找不到資料庫檔案：${SQL_GZ}"
  exit 1
fi

echo "🔒 [1/4] 校驗檔案完整性..."
if [ -f "${BUNDLE_DIR}/SHA256SUMS.txt" ]; then
  (cd "${BUNDLE_DIR}" && sha256sum -c SHA256SUMS.txt)
else
  gzip -t "${SQL_GZ}"
fi

echo "🩺 [2/4] 確認 MySQL 容器已啟動且健康..."
cd "${APP_ROOT}"
docker compose up -d mysql
for i in $(seq 1 30); do
  if docker exec "${CONTAINER}" sh -c 'mysqladmin ping -h localhost -uroot -p"$MYSQL_ROOT_PASSWORD" --silent' >/dev/null 2>&1; then
    echo "✅ MySQL 已就緒"
    break
  fi
  if [ "$i" -eq 30 ]; then
    echo "❌ 等待 MySQL 逾時，請查看：docker compose logs mysql"
    exit 1
  fi
  sleep 2
done

# 匯入前先對目標庫做一次保險備份（如果已有資料表）
mkdir -p "${APP_ROOT}/backups"
PRE_BACKUP="${APP_ROOT}/backups/pre_import_$(date +%Y%m%d_%H%M%S).sql.gz"
docker exec "${CONTAINER}" sh -c \
  'exec mysqldump --single-transaction --default-character-set=utf8mb4 -uroot -p"$MYSQL_ROOT_PASSWORD" "${MYSQL_DATABASE:-lenbot_db}"' \
  | gzip -9 > "${PRE_BACKUP}" || true
echo "ℹ️  已保留匯入前快照：${PRE_BACKUP}"

echo "📥 [3/4] 匯入 MySQL 資料 (${SQL_GZ})..."
gunzip -c "${SQL_GZ}" | docker exec -i "${CONTAINER}" sh -c \
  'exec mysql --default-character-set=utf8mb4 -uroot -p"$MYSQL_ROOT_PASSWORD" "${MYSQL_DATABASE:-lenbot_db}"'
echo "✅ MySQL 資料匯入完成！"

echo "🖼️  [4/4] 還原上傳圖片與 Gather 資產..."
if [ -f "${UPLOADS_TGZ}" ]; then
  mkdir -p "${APP_ROOT}/app/data/uploads"
  tar -xzf "${UPLOADS_TGZ}" -C "${APP_ROOT}/app/data/uploads"
  echo "✅ 圖片資產已還原至 ${APP_ROOT}/app/data/uploads（共 $(find "${APP_ROOT}/app/data/uploads" -type f | wc -l) 個檔案）"
fi

echo ""
echo "📊 匯入後資料表筆數驗證："
docker exec "${CONTAINER}" sh -c \
  'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SELECT table_name, table_rows FROM information_schema.tables WHERE table_schema = \"${MYSQL_DATABASE:-lenbot_db}\" ORDER BY table_name;"'
