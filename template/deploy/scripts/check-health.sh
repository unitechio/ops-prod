#!/usr/bin/env bash
# Kiểm tra toàn bộ hệ thống. Cron chạy 5 phút/lần; chỉ cảnh báo khi danh sách lỗi thay đổi.
#   check-health.sh            in kết quả, exit 1 nếu có lỗi
#   check-health.sh --notify   thêm: gửi Telegram khi có lỗi mới hoặc khi hồi phục
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
problems=()
ok() { printf '  OK    %s\n' "$*"; }
# bad <nội dung cố định, dùng để so sánh giữa các lần> [chi tiết thay đổi]
bad() { printf '  LỖI   %s\n' "$*"; problems+=("$1"); }

echo "Container"
for s in $(enabled_data) $(enabled_apps); do
  status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "${PROJECT}-${s}" 2>/dev/null || true)"
  case "${status}" in
    healthy | running) ok "${s}: ${status}" ;;
    *) bad "container ${s} không healthy" "(${status:-không tồn tại})" ;;
  esac
done

echo "HTTP nội bộ"
for s in $(enabled_apps); do
  url="http://${BIND_ADDR:-127.0.0.1}:$(port_of "$s")$(health_path_of "$s")"
  if curl -fsS -m 10 -o /dev/null "${url}" 2>/dev/null; then ok "${s} ${url}"; else bad "${s} không trả lời HTTP" "${url}"; fi
done
if enabled minio; then
  url="http://${DATA_BIND_ADDR:-127.0.0.1}:${MINIO_PORT:-19000}/minio/health/live"
  if curl -fsS -m 10 -o /dev/null "${url}" 2>/dev/null; then ok "minio ${url}"; else bad "minio không trả lời HTTP" "${url}"; fi
fi

echo "Public (qua Cloudflare)"
check_public() { # tên/profile, domain, path
  if [[ -z "$2" ]] || ! enabled "$1"; then return 0; fi
  local code
  code="$(curl -sS -m 15 -o /dev/null -w '%{http_code}' "https://$2$3" 2>/dev/null)" || code=000
  case "${code}" in
    2* | 3*) ok "$1 https://$2$3 ${code}" ;;
    # Trang gốc của domain media/S3 cố ý trả 403/404: có trả lời là đủ.
    403 | 404) if [[ "$1" == minio ]]; then ok "$1 https://$2$3 ${code}"; else bad "$1 public lỗi" "https://$2$3 HTTP ${code}"; fi ;;
    *) bad "$1 ${2%%.*} public lỗi" "https://$2$3 HTTP ${code}" ;;
  esac
}
check_public web "${WEB_DOMAIN:-}" "${WEB_HEALTH_PATH:-/}"
check_public admin "${ADMIN_DOMAIN:-}" "${ADMIN_HEALTH_PATH:-/}"
check_public api "${API_DOMAIN:-}" "${API_HEALTH_PATH:-/readyz}"
check_public minio "${MEDIA_DOMAIN:-}" /
check_public minio "${S3_DOMAIN:-}" /

echo "Máy chủ"
disk="$(df --output=pcent "${ROOT}" | tail -1 | tr -dc '0-9')"
if ((disk >= ${ALERT_DISK_PERCENT:-85})); then bad "ổ đĩa sắp đầy" "(${disk}%)"; else ok "ổ đĩa ${disk}%"; fi
mem="$(free | awk '/^Mem:/ {printf "%d", ($2-$7)*100/$2}')"
if ((mem >= ${ALERT_MEM_PERCENT:-90})); then bad "RAM sắp hết" "(${mem}%)"; else ok "RAM ${mem}%"; fi

check_backup_age() { # tên, file mốc thời gian
  local last age
  last="$(stat -c %Y "${STATE_DIR}/$2" 2>/dev/null || echo 0)"
  age=$((($(date +%s) - last) / 3600))
  if ((last == 0)); then
    bad "chưa có backup $1"
  elif ((age >= ${ALERT_BACKUP_MAX_AGE_HOURS:-26})); then
    bad "backup $1 quá cũ" "(${age} giờ)"
  else
    ok "backup $1 cách đây ${age} giờ"
  fi
}
if enabled postgres; then check_backup_age database last-backup; fi
if enabled minio; then check_backup_age media last-media-backup; fi

current=""
for p in "${problems[@]}"; do current+="${current:+; }${p}"; done
if [[ "${1:-}" == --notify ]]; then
  mkdir -p "${STATE_DIR}"
  previous="$(cat "${STATE_DIR}/health" 2>/dev/null || true)"
  if [[ "${current}" != "${previous}" ]]; then
    if [[ -n "${current}" ]]; then notify "SỰ CỐ: ${current}"; else notify "Đã hồi phục"; fi
    printf '%s' "${current}" >"${STATE_DIR}/health"
  fi
fi
if [[ -n "${current}" ]]; then exit 1; fi
