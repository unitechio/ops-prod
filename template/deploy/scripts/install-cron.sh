#!/usr/bin/env bash
# Cài (hoặc cập nhật) cron của dự án vào crontab của user hiện tại. Chạy bằng user deploy.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
((EUID != 0)) || die "Chạy bằng user deploy, không dùng sudo."
mkdir -p "${ROOT}/logs"
begin="# BEGIN ${PROJECT}"
end="# END ${PROJECT}"
s="${ROOT}/scripts"
l="${ROOT}/logs"
media_cron=""
if enabled minio; then
  media_cron="30 3 * * * bash ${s}/minio.sh backup >> ${l}/backup.log 2>&1"$'\n'
fi
others="$(crontab -l 2>/dev/null | sed "/^${begin}\$/,/^${end}\$/d" || true)"
{
  if [[ -n "${others}" ]]; then printf '%s\n' "${others}"; fi
  cat <<CRON
${begin}
0 3 * * * bash ${s}/backup.sh daily >> ${l}/backup.log 2>&1
30 4 * * 0 bash ${s}/verify-backup.sh >> ${l}/backup.log 2>&1
${media_cron}*/5 * * * * bash ${s}/check-health.sh --notify > ${l}/health.log 2>&1
0 8 * * 1 bash ${s}/check-security.sh --notify > ${l}/security.log 2>&1
0 5 1 * * find ${l} -name '*.log' -size +10M -exec truncate -s 0 {} +
${end}
CRON
} | crontab -
crontab -l
