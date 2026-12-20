#!/usr/bin/env bash
# Hàm dùng chung. Các script khác source file này; không chạy trực tiếp.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_DIR="${ROOT}/env"
BACKUP_DIR="${ROOT}/backups"
STATE_DIR="${ROOT}/state"
COMPOSE_FILE_PATH="${ROOT}/compose/docker-compose.production.yml"
RELEASE="${ENV_DIR}/.release.env"
RELEASE_PREVIOUS="${ENV_DIR}/.release.previous.env"
RELEASE_NEXT="${ENV_DIR}/.release.next.env"
# Thứ tự cập nhật: api trước (chạy migration), từng bản một.
APP_SERVICES=(api api-2 web web-2 admin)

log() { printf '%s %s\n' "$(date '+%F %T')" "$*"; }
warn() { printf '%s CẢNH BÁO: %s\n' "$(date '+%F %T')" "$*" >&2; }
die() { printf '%s LỖI: %s\n' "$(date '+%F %T')" "$*" >&2; exit 1; }

[[ -f "${ENV_DIR}/stack.env" ]] || die "Thiếu ${ENV_DIR}/stack.env. Chạy init-env.sh trước."
set -a
source "${ENV_DIR}/stack.env"
set +a
[[ "${PROJECT:-}" =~ ^[a-z][a-z0-9-]*$ ]] || die "PROJECT không hợp lệ trong stack.env"
# Cổng Docker publish đi vòng qua UFW: bind ra mọi interface là lộ thẳng ra Internet.
for addr in "${BIND_ADDR:-127.0.0.1}" "${DATA_BIND_ADDR:-127.0.0.1}"; do
  [[ "${addr}" =~ ^(127\.|10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.)[0-9.]+$ ]] ||
    die "BIND_ADDR/DATA_BIND_ADDR chỉ được là 127.0.0.1 hoặc IP mạng riêng, không được là ${addr}"
done
if [[ -f "${ENV_DIR}/ops.env" ]]; then source "${ENV_DIR}/ops.env"; fi

enabled() { [[ ",${COMPOSE_PROFILES:-}," == *",$1,"* ]]; }

# Tên service -> profile bật nó.
profile_of() {
  case "$1" in
    api-2) echo api-lb ;;
    web-2) echo web-lb ;;
    *) echo "$1" ;;
  esac
}

enabled_apps() {
  local s
  for s in "${APP_SERVICES[@]}"; do
    if enabled "$(profile_of "$s")"; then echo "$s"; fi
  done
}

enabled_data() {
  local s
  for s in postgres redis minio; do
    if enabled "$s"; then echo "$s"; fi
  done
}

# dc_with <file release> <lệnh compose...>
dc_with() {
  local release="$1"
  shift
  docker compose --env-file "${ENV_DIR}/stack.env" --env-file "${release}" -f "${COMPOSE_FILE_PATH}" "$@"
}

dc() {
  [[ -f "${RELEASE}" ]] || die "Chưa có bản phát hành nào (${RELEASE})."
  dc_with "${RELEASE}" "$@"
}

release_tag() { sed -n 's/^RELEASE_TAG=//p' "$1" 2>/dev/null || true; }

# Cổng trên máy chủ của một service.
port_of() {
  case "$1" in
    api) echo "${API_PORT:-18080}" ;;
    api-2) echo "${API_2_PORT:-18180}" ;;
    web) echo "${WEB_PORT:-13000}" ;;
    web-2) echo "${WEB_2_PORT:-13100}" ;;
    admin) echo "${ADMIN_PORT:-13001}" ;;
  esac
}

health_path_of() {
  case "$1" in
    api | api-2) echo "${API_HEALTH_PATH:-/readyz}" ;;
    web | web-2) echo "${WEB_HEALTH_PATH:-/}" ;;
    admin) echo "${ADMIN_HEALTH_PATH:-/}" ;;
  esac
}

# Chạy lệnh trong container postgres, dùng POSTGRES_USER/POSTGRES_DB của chính nó.
pg_exec() { docker exec -i "${PROJECT}-postgres" sh -c "$1"; }

# Một thao tác deploy/backup/restore tại một thời điểm.
take_lock() {
  mkdir -p "${STATE_DIR}"
  [[ -n "${OPS_LOCK_HELD:-}" ]] && return 0
  exec 9>"${STATE_DIR}/ops.lock"
  flock -w "${1:-600}" 9 || die "Một thao tác deploy/backup/restore khác đang chạy."
  export OPS_LOCK_HELD=1
}

# Token đi qua stdin của curl (-K -), không xuất hiện trong danh sách tiến trình.
notify() {
  log "THÔNG BÁO: $*"
  [[ -n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}" ]] || return 0
  printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "${TELEGRAM_BOT_TOKEN}" |
    curl -fsS -m 15 -o /dev/null -K - \
      --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
      --data-urlencode "text=[${PROJECT}@$(hostname)] $*" ||
    warn "Không gửi được Telegram"
}
