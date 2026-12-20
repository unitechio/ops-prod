#!/usr/bin/env bash
# Backup Postgres + volume uploads, kiểm tra, đẩy lên R2, dọn bản cũ.
#   backup.sh [daily|predeploy|manual]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
kind="${1:-manual}"
[[ "${kind}" =~ ^(daily|predeploy|manual)$ ]] || die "Loại backup không hợp lệ: ${kind}"
take_lock

on_error() {
  rm -f "${BACKUP_DIR}"/*.partial
  notify "Backup ${kind} THẤT BẠI"
}
trap on_error ERR
umask 077
mkdir -p "${BACKUP_DIR}"
stamp="$(date +%Y%m%d-%H%M%S)"
files=()

if enabled postgres; then
  dump="${BACKUP_DIR}/${PROJECT}-${kind}-${stamp}.dump"
  pg_exec 'exec pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' </dev/null >"${dump}.partial"
  # Đọc được mục lục = file không bị cụt.
  docker exec -i "${PROJECT}-postgres" pg_restore --list <"${dump}.partial" >/dev/null
  mv "${dump}.partial" "${dump}"
  files+=("${dump}")
fi

# Volume uploads chỉ có dữ liệu khi không dùng R2 cho media; rỗng thì bỏ qua.
volume="${PROJECT}-api-uploads"
if [[ "${kind}" != predeploy ]] && docker volume inspect "${volume}" >/dev/null 2>&1; then
  if docker run --rm -v "${volume}:/data:ro" postgres:17-alpine sh -c '[ -n "$(ls -A /data)" ]'; then
    archive="${BACKUP_DIR}/${PROJECT}-${kind}-${stamp}.uploads.tar.gz"
    docker run --rm -v "${volume}:/data:ro" postgres:17-alpine tar -C /data -czf - . >"${archive}.partial"
    mv "${archive}.partial" "${archive}"
    files+=("${archive}")
  fi
fi
if ((${#files[@]} == 0)); then log "Không có gì để backup"; exit 0; fi

if [[ "${kind}" != predeploy && -n "${BACKUP_R2_ACCESS_KEY_ID:-}" ]]; then
  source "${ROOT}/scripts/r2.sh"
  for f in "${files[@]}"; do
    r2 copyto "$f" "r2:${BACKUP_R2_BUCKET}/${PROJECT}/$(basename "$f")"
  done
  log "Đã đẩy lên R2 bucket ${BACKUP_R2_BUCKET}"
elif [[ "${kind}" == daily ]]; then
  warn "Chưa cấu hình BACKUP_R2_*: backup chỉ nằm trên VPS này."
fi

# Chỉ dọn sau khi bản mới đã thành công.
find "${BACKUP_DIR}" -maxdepth 1 -type f -name "${PROJECT}-*" -mtime "+${BACKUP_KEEP_DAYS:-14}" -delete
if [[ "${kind}" != predeploy ]]; then touch "${STATE_DIR}/last-backup"; fi
log "Backup ${kind} xong: $(du -ch "${files[@]}" | tail -1 | cut -f1) ($(basename "${files[0]}"))"
