#!/usr/bin/env bash
# ==============================================================================
# 安全自動套用 MySQL 增量 Migration（供 CI/CD 與手動執行使用）
#
# 安全與防呆設計：
#   1. 僅套用檔名符合 NNN-*.sql（三位數字開頭）的增量補丁，絕不執行 init.sql。
#   2. 以 schema_migrations 表追蹤已套用紀錄，每支 migration 最多只執行一次。
#   3. 執行前靜態檢查：若含 DROP TABLE / DROP DATABASE / TRUNCATE / DELETE FROM
#      會直接拒絕自動執行，杜絕誤刪資料風險。
#   4. 只要偵測到有待套用的 migration，先自動做一次熱備份（pre_migration_*.sql.gz）
#      才開始套用；無待套用檔案時直接略過，不鎖表、不浪費磁碟。
#   5. 密碼僅在 mysql 容器內透過 MYSQL_PWD 讀取，不出現在 host 指令列或 CI log。
#
# 用法：
#   ./scripts/run-migrations.sh [/opt/lenbot/migrations]
# ==============================================================================
set -euo pipefail

APP_ROOT="${APP_ROOT:-/opt/lenbot}"
MIGRATIONS_DIR="${1:-${APP_ROOT}/migrations}"
CONTAINER="${MYSQL_CONTAINER:-lenbot-mysql}"
BACKUP_DIR="${APP_ROOT}/backups"

if [ ! -d "${MIGRATIONS_DIR}" ]; then
  echo "ℹ️  找不到 migrations 目錄（${MIGRATIONS_DIR}），略過。"
  exit 0
fi

# 收集檔名符合 NNN-*.sql 的檔案並依檔名排序
mapfile -t FILES < <(
  find "${MIGRATIONS_DIR}" -maxdepth 1 -type f -name '[0-9][0-9][0-9]-*.sql' -printf '%f\n' | LC_ALL=C sort
)

if [ "${#FILES[@]}" -eq 0 ]; then
  echo "ℹ️  沒有 NNN-*.sql 檔案，略過。"
  exit 0
fi

# 檔名白名單檢查（防止任何異常字元進入 SQL）
for f in "${FILES[@]}"; do
  if [[ ! "${f}" =~ ^[0-9]{3}-[A-Za-z0-9._-]+\.sql$ ]]; then
    echo "❌ 不合法的 migration 檔名：${f}"
    exit 1
  fi
done

mysql_query() {
  docker exec "${CONTAINER}" sh -c \
    'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql --default-character-set=utf8mb4 --batch --skip-column-names -uroot "${MYSQL_DATABASE:-lenbot_db}" "$@"' -- "$@"
}

mysql_stdin() {
  docker exec -i "${CONTAINER}" sh -c \
    'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql --default-character-set=utf8mb4 --batch --skip-column-names -uroot "${MYSQL_DATABASE:-lenbot_db}"'
}

# 等待 MySQL 容器就緒
for i in $(seq 1 20); do
  if docker exec "${CONTAINER}" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysqladmin ping -h 127.0.0.1 -uroot --silent' >/dev/null 2>&1; then
    break
  fi
  if [ "$i" -eq 20 ]; then
    echo "❌ MySQL 容器（${CONTAINER}）未就緒，取消套用 migration。"
    exit 1
  fi
  sleep 2
done

# 建立追蹤表（冪等、不影響既有資料表）
mysql_stdin <<'SQL'
SET NAMES utf8mb4;
CREATE TABLE IF NOT EXISTS schema_migrations (
  filename VARCHAR(255) PRIMARY KEY,
  applied_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
SQL

# 找出尚未套用的 migration
PENDING=()
for f in "${FILES[@]}"; do
  applied="$(mysql_query -e "SELECT COUNT(*) FROM schema_migrations WHERE filename='${f}';")"
  if [ "${applied}" = "0" ]; then
    PENDING+=("${f}")
  fi
done

if [ "${#PENDING[@]}" -eq 0 ]; then
  echo "✅ 資料庫結構已是最新（共 ${#FILES[@]} 支 migration 皆已套用）。"
  exit 0
fi

echo "📋 偵測到 ${#PENDING[@]} 支待套用 migration：${PENDING[*]}"

# 破壞性 SQL 靜態防護（去除 -- 註解行後比對）
for f in "${PENDING[@]}"; do
  path="${MIGRATIONS_DIR}/${f}"
  if sed -E 's/--.*$//' "${path}" | grep -iEq '\b(DROP[[:space:]]+(TABLE|DATABASE|SCHEMA)|TRUNCATE([[:space:]]+TABLE)?|DELETE[[:space:]]+FROM)\b'; then
    echo "❌ 安全攔截：${f} 包含破壞性 SQL（DROP TABLE/DATABASE、TRUNCATE 或 DELETE FROM），禁止 CI/CD 自動執行！"
    echo "   如確認需要執行，請手動檢視並於主機執行。"
    exit 1
  fi
done

# 套用前自動熱備份（確保隨時可還原）
mkdir -p "${BACKUP_DIR}"
STAMP="$(date +%Y%m%d_%H%M%S)"
PRE_BACKUP="${BACKUP_DIR}/pre_migration_${STAMP}.sql.gz"
echo "💾 套用前建立熱備份：${PRE_BACKUP}"
docker exec "${CONTAINER}" sh -c \
  'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump --single-transaction --quick --routines --triggers --events --hex-blob --set-gtid-purged=OFF --default-character-set=utf8mb4 -uroot "${MYSQL_DATABASE:-lenbot_db}"' \
  | gzip -9 > "${PRE_BACKUP}"
gzip -t "${PRE_BACKUP}"
echo "✅ 備份完成（$(du -h "${PRE_BACKUP}" | awk '{print $1}')）"

# 只保留最近 10 份 pre_migration 備份，避免長期累積佔滿磁碟
mapfile -t OLD_BACKUPS < <(
  ls -1t "${BACKUP_DIR}"/pre_migration_*.sql.gz 2>/dev/null | tail -n +11 || true
)
if [ "${#OLD_BACKUPS[@]}" -gt 0 ]; then
  rm -f "${OLD_BACKUPS[@]}"
fi

# 依序套用並記錄
for f in "${PENDING[@]}"; do
  path="${MIGRATIONS_DIR}/${f}"
  echo "➡️  套用 migration：${f}"
  mysql_stdin < "${path}"
  mysql_query -e "INSERT INTO schema_migrations (filename) VALUES ('${f}');"
  echo "✅ 已完成：${f}"
done

echo "🎉 所有待套用 migration 執行完成！"
