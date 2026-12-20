#!/usr/bin/env bash
# Một cửa cho việc vận hành hằng ngày: ops.sh <lệnh>
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cmd="${1:-help}"
shift || true
run() { exec bash "${ROOT}/scripts/$1.sh" "${@:2}"; }
case "${cmd}" in
  status)
    echo "Bản đang chạy: $(release_tag "${RELEASE}")"
    echo "Bản trước:     $(release_tag "${RELEASE_PREVIOUS}")"
    dc ps
    ;;
  logs) dc logs -f --tail=200 "$@" ;;
  apply)
    take_lock
    if (($#)); then list=("$@"); else mapfile -t list < <(enabled_data; enabled_apps); fi
    for s in "${list[@]}"; do dc up -d --no-deps --wait --wait-timeout 300 "$s"; done
    ;;
  psql) exec docker exec -it "${PROJECT}-postgres" sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"' ;;
  compose) dc "$@" ;;
  health) run check-health "$@" ;;
  load) run check-load ;;
  errors) run check-logs "$@" ;;
  security) run check-security ;;
  backup) run backup manual ;;
  verify-backup) run verify-backup "$@" ;;
  restore) run restore "$@" ;;
  minio) run minio "$@" ;;
  rollback) run rollback "$@" ;;
  *)
    cat <<'HELP'
ops.sh status              bản đang chạy, trạng thái container
ops.sh logs [service]      xem log trực tiếp (api, api-2, web, admin, postgres, redis, minio)
ops.sh errors [1h|24h]     tóm tắt lỗi trong log (thêm sudo để có thống kê HTTP)
ops.sh health              kiểm tra container, HTTP, ổ đĩa, RAM, backup
ops.sh load                CPU, RAM, Postgres, Redis hiện tại
ops.sh security            rà soát bảo mật (chạy bằng sudo)
ops.sh apply [service]     áp dụng env mới, từng service một
ops.sh backup              backup ngay
ops.sh verify-backup       diễn tập restore vào Postgres tạm
ops.sh restore list|<file> restore database
ops.sh minio <lệnh>        init, backup, restore, info (dự án dùng MinIO)
ops.sh rollback [sha]      quay về bản trước
ops.sh psql                mở psql
ops.sh compose <...>       chạy lệnh docker compose bất kỳ
HELP
    ;;
esac
