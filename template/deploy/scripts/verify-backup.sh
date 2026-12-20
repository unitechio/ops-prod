#!/usr/bin/env bash
# Diễn tập restore: nạp bản backup mới nhất vào một Postgres tạm, đếm bảng, rồi xoá.
#   verify-backup.sh [file.dump]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
file="${1:-$(find "${BACKUP_DIR}" -maxdepth 1 -name "${PROJECT}-*.dump" -printf '%T@ %p\n' | sort -rn | head -1 | cut -d' ' -f2-)}"
[[ -f "${file}" ]] || { notify "Diễn tập restore: không có file backup"; exit 1; }

name="${PROJECT}-verify-backup"
cleanup() { docker rm -fv "${name}" >/dev/null 2>&1 || true; }
cleanup
trap cleanup EXIT
trap 'notify "Diễn tập restore THẤT BẠI: $(basename "${file}")"' ERR
docker run -d --name "${name}" --network none --memory 512m --cpus 1 \
  -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17-alpine >/dev/null
ready=false
for _ in {1..60}; do
  if docker exec "${name}" pg_isready -q -h 127.0.0.1 -U postgres; then ready=true; break; fi
  sleep 1
done
[[ "${ready}" == true ]] || { notify "Diễn tập restore: Postgres tạm không khởi động"; exit 1; }

docker exec -i "${name}" pg_restore -U postgres -d postgres --no-owner --no-privileges --exit-on-error <"${file}"
tables="$(docker exec "${name}" psql -U postgres -Atc "SELECT count(*) FROM pg_tables WHERE schemaname NOT IN ('pg_catalog','information_schema')")"
((tables > 0)) || { notify "Diễn tập restore: backup không có bảng nào"; exit 1; }
log "Backup $(basename "${file}") restore được: ${tables} bảng"
