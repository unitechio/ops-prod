#!/usr/bin/env bash
# Tóm tắt lỗi trong log.
#   check-logs.sh [khoảng thời gian, mặc định 1h]     ví dụ: check-logs.sh 24h
#   sudo check-logs.sh 1h                             thêm phân tích access log của Caddy
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
since="${1:-1h}"
[[ "${since}" =~ ^[0-9]+[mh]$ ]] || die "Khoảng thời gian dạng 30m hoặc 24h"

pattern='"?level"?[=:] *"?(error|fatal|panic)|\b(ERROR|FATAL|PANIC)\b|panic:|unhandled|ECONNREFUSED'
for s in $(enabled_data) $(enabled_apps); do
  errors="$(docker logs --since "${since}" "${PROJECT}-${s}" 2>&1 | grep -E "${pattern}" || true)"
  if [[ -z "${errors}" ]]; then
    printf '\n== %s: không có dòng lỗi trong %s\n' "$s" "${since}"
  else
    printf '\n== %s: %s dòng lỗi trong %s, 5 dòng cuối:\n' "$s" "$(wc -l <<<"${errors}")" "${since}"
    tail -5 <<<"${errors}" | cut -c1-400
  fi
done

if enabled postgres; then
  slow="$(docker logs --since "${since}" "${PROJECT}-postgres" 2>&1 | grep -E 'duration: .* ms' || true)"
  if [[ -n "${slow}" ]]; then
    printf '\n== SQL chậm hơn 1 giây: %s câu, 5 câu cuối:\n' "$(wc -l <<<"${slow}")"
    tail -5 <<<"${slow}" | cut -c1-300
  fi
fi

access="${CADDY_ACCESS_LOG:-/var/log/caddy/${PROJECT}.log}"
if [[ ! -r "${access}" ]]; then
  printf '\nKhông đọc được %s. Chạy bằng sudo để xem thống kê HTTP.\n' "${access}"
  exit 0
fi
amount="${since%[mh]}"
if [[ "${since}" == *h ]]; then seconds=$((amount * 3600)); else seconds=$((amount * 60)); fi
tmp="$(mktemp)"
trap 'rm -f "${tmp}"' EXIT
jq -rR --argjson from "$(($(date +%s) - seconds))" \
  'fromjson? | select(.ts >= $from and .status != null) | [.status, (.duration * 1000 | floor), .request.host, (.request.uri | split("?")[0]), .request.client_ip] | @tsv' \
  "${access}" >"${tmp}"
total="$(wc -l <"${tmp}")"
printf '\n== HTTP qua Caddy trong %s: %s request\n' "${since}" "${total}"
if ((total == 0)); then exit 0; fi
# awk thay cho head: head đóng pipe sớm làm pipefail báo lỗi.
top() { sort | uniq -c | sort -rn | awk 'NR <= 10'; }
echo "Theo mã trạng thái:"
cut -f1 "${tmp}" | top
echo "Thời gian phản hồi (ms):"
cut -f2 "${tmp}" | sort -n | awk '
  function p(q,  i) { i = int(NR * q); return v[i < 1 ? 1 : i] }
  { v[NR] = $1 }
  END { print "  p50=" p(.5) " p95=" p(.95) " p99=" p(.99) " max=" v[NR] }'
echo "Lỗi 5xx nhiều nhất:"
awk -F'\t' '$1 >= 500 {print $1, $3 $4}' "${tmp}" | top
echo "IP gọi nhiều nhất:"
cut -f5 "${tmp}" | top
