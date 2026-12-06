#!/usr/bin/env bash
# ==============================================================================
# GCP 每日 MySQL 自動備份腳本（保留最近 14 天，不佔爆 30GB 磁碟）
# 建議加入 crontab（在 GCP VM 執行）：
#   (crontab -l 2>/dev/null; echo "0 4 * * * /opt/lenbot/scripts/backup-gcp.sh >> /opt/lenbot/backups/backup.log 2>&1") | crontab -
# ==============================================================================
set -euo pipefail

APP_ROOT="${APP_ROOT:-/opt/lenbot}"
CONTAINER="${MYSQL_CONTAINER:-lenbot-mysql}"
DB_NAME="${MYSQL_DATABASE:-lenbot_db}"
BACKUP_DIR="${APP_ROOT}/backups"
KEEP_DAYS="${KEEP_DAYS:-14}"
STAMP="$(date +%Y%m%d_%H%M%S)"
OUT_FILE="${BACKUP_DIR}/${DB_NAME}_${STAMP}.sql.gz"

mkdir -p "${BACKUP_DIR}"

docker exec "${CONTAINER}" sh -c \
  'exec mysqldump --single-transaction --quick --routines --triggers --events --hex-blob --set-gtid-purged=OFF --default-character-set=utf8mb4 -uroot -p"$MYSQL_ROOT_PASSWORD" "${MYSQL_DATABASE:-lenbot_db}"' \
  | gzip -9 > "${OUT_FILE}"

gzip -t "${OUT_FILE}"
echo "[$(date -Iseconds)] ✅ Backup OK: ${OUT_FILE} ($(du -h "${OUT_FILE}" | awk '{print $1}'))"

# 清理超過 KEEP_DAYS 天的舊備份（不動 pre_import_*）
find "${BACKUP_DIR}" -maxdepth 1 -type f -name "${DB_NAME}_*.sql.gz" -mtime +"${KEEP_DAYS}" -delete
