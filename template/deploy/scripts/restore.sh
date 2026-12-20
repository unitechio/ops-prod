#!/usr/bin/env bash
# Restore database. DB hiện tại được đổi tên và giữ lại, không bị xoá.
#   restore.sh list             liệt kê backup trên VPS và R2
#   restore.sh <file.dump>      restore file trên VPS (đường dẫn, hoặc tên trong backups/)
#   restore.sh r2:<file.dump>   tải từ R2 rồi restore
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
source "${ROOT}/scripts/r2.sh"
source_arg="${1:-}"
[[ -n "${source_arg}" ]] || die "Dùng: restore.sh list | <file.dump> | r2:<file.dump>"

if [[ "${source_arg}" == list ]]; then
  echo "Trên VPS:"
  ls -lh "${BACKUP_DIR}" 2>/dev/null | tail -n +2 || true
  if [[ -n "${BACKUP_R2_ACCESS_KEY_ID:-}" ]]; then
    echo "Trên R2:"
    r2 lsl "r2:${BACKUP_R2_BUCKET}/${PROJECT}/"
  fi
  exit 0
fi
enabled postgres || die "Postgres không chạy trên máy này."

if [[ "${source_arg}" == r2:* ]]; then
  name="$(basename "${source_arg#r2:}")"
  file="${BACKUP_DIR}/${name}"
  mkdir -p "${BACKUP_DIR}"
  [[ -f "${file}" ]] || (umask 077; r2 copyto "r2:${BACKUP_R2_BUCKET}/${PROJECT}/${name}" "${file}")
elif [[ -f "${source_arg}" ]]; then
  file="${source_arg}"
else
  file="${BACKUP_DIR}/${source_arg}"
fi
[[ -f "${file}" ]] || die "Không thấy file ${file}"
docker exec -i "${PROJECT}-postgres" pg_restore --list <"${file}" >/dev/null || die "File dump hỏng"

echo "Sắp restore ${file}"
echo "vào production ${PROJECT}. API/web/admin sẽ dừng trong lúc đổi DB."
read -r -p "Gõ tên dự án (${PROJECT}) để tiếp tục: " answer
[[ "${answer}" == "${PROJECT}" ]] || die "Đã huỷ."

take_lock
old="before_restore_$(date +%Y%m%d_%H%M%S)"
log "Nạp dump vào DB tạm (site vẫn chạy)"
pg_exec 'dropdb -U "$POSTGRES_USER" --if-exists restore_tmp && createdb -U "$POSTGRES_USER" restore_tmp' </dev/null
pg_exec 'pg_restore -U "$POSTGRES_USER" -d restore_tmp --no-owner --exit-on-error' <"${file}" ||
  die "Restore thất bại. DB đang chạy không bị ảnh hưởng."

mapfile -t apps < <(enabled_apps)
log "Dừng ${apps[*]} và đổi DB"
dc stop "${apps[@]}"
swap_ok=true
pg_exec "psql -q -U \"\$POSTGRES_USER\" -d postgres -v ON_ERROR_STOP=1 -v db=\"\$POSTGRES_DB\" -v old=${old} -o /dev/null" <<'SQL' || swap_ok=false
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN (:'db', 'restore_tmp') AND pid <> pg_backend_pid();
BEGIN;
ALTER DATABASE :"db" RENAME TO :"old";
ALTER DATABASE restore_tmp RENAME TO :"db";
COMMIT;
SQL
log "Khởi động lại ứng dụng"
for s in "${apps[@]}"; do dc up -d --no-deps --wait --wait-timeout 300 "$s"; done
[[ "${swap_ok}" == true ]] || die "Đổi tên DB thất bại, ứng dụng đã chạy lại trên DB cũ."

log "Restore xong. DB cũ còn ở tên ${old}. Khi chắc chắn thì xoá:"
echo "  docker exec ${PROJECT}-postgres sh -c 'dropdb -U \"\$POSTGRES_USER\" ${old}'"
if enabled redis; then
  echo "Redis có thể còn cache của dữ liệu cũ. Xoá (sẽ mất cả session lưu trong Redis):"
  echo "  docker exec ${PROJECT}-redis sh -c 'REDISCLI_AUTH=\"\$REDIS_PASSWORD\" redis-cli FLUSHDB'"
fi
