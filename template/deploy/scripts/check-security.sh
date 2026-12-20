#!/usr/bin/env bash
# Rà soát bảo mật VPS và dự án. Chỉ đọc, không sửa gì.
#   sudo bash /opt/<project>/scripts/check-security.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fails=0
first_bad=""
ssh_ports=" $(sed -n 's/^Port //p' /etc/ssh/sshd_config.d/00-port.conf 2>/dev/null | paste -sd ' ') "
ok() { printf '  OK    %s\n' "$*"; }
bad() { printf '  SỬA   %s\n' "$*"; fails=$((fails + 1)); first_bad="${first_bad:-$*}"; }
note() { printf '  XEM   %s\n' "$*"; }
if ((EUID != 0)); then note "Không chạy bằng sudo: bỏ qua một số mục"; fi

echo "Cổng nghe ngoài loopback"
while read -r addr proc; do
  if [[ "${addr##*:}" == 22 ]]; then bad "SSH còn nghe cổng 22: chạy bootstrap.sh --lock-ssh"; continue; fi
  if [[ "${ssh_ports}" == *" ${addr##*:} "* ]]; then ok "${addr} SSH"; continue; fi
  case "${addr##*:}" in
    80 | 443) ok "${addr} ${proc}" ;;
    *) note "${addr} ${proc:-?} (xác nhận cổng này cần mở và firewall đã chặn từ ngoài)" ;;
  esac
done < <(ss -H -tlnp | awk '$4 !~ /^(127\.|\[::1\])/ {print $4, $6}' | sort -u)
while read -r name ports; do
  case "${ports}" in
    *0.0.0.0:* | *'[::]:'* | *:::*) bad "container ${name} mở cổng trên mọi interface (Docker đi vòng qua UFW): ${ports}" ;;
  esac
done < <(docker ps --format '{{.Names}} {{.Ports}}')

echo "SSH"
if ((EUID == 0)); then
  sshd="$(sshd -T 2>/dev/null || true)"
  if grep -q '^passwordauthentication no' <<<"${sshd}"; then ok "tắt đăng nhập bằng mật khẩu"; else bad "SSH còn cho đăng nhập bằng mật khẩu"; fi
  if grep -qE '^permitrootlogin (no|without-password|prohibit-password)' <<<"${sshd}"; then ok "root không đăng nhập được bằng mật khẩu"; else bad "PermitRootLogin yes"; fi
fi
if systemctl is-active -q fail2ban; then ok "fail2ban đang chạy"; else bad "fail2ban không chạy"; fi

echo "Firewall web"
if ((EUID == 0)); then
  if iptables -C INPUT -p tcp -m multiport --dports 80,443 -j CF-WEB 2>/dev/null; then ok "80/443 chỉ nhận từ Cloudflare"; else bad "80/443 mở cho mọi IP: chạy cf-firewall.sh"; fi
fi

echo "Cập nhật hệ điều hành"
if systemctl is-enabled -q unattended-upgrades 2>/dev/null; then ok "unattended-upgrades bật"; else bad "unattended-upgrades tắt"; fi
if [[ -f /var/run/reboot-required ]]; then bad "cần khởi động lại VPS để áp dụng bản vá kernel"; fi

echo "File nhạy cảm"
while read -r mode file; do
  if [[ "${mode}" == 600 ]]; then ok "${file##*/} 600"; else bad "${file} quyền ${mode}: chmod 600"; fi
done < <(find "${ENV_DIR}" -name '*.env' ! -name stack.env ! -name '.release*' -printf '%m %p\n')
leftover="$(grep -lE '^[^#]*(change-me|__[A-Z_]+__)' "${ENV_DIR}"/*.env 2>/dev/null || true)"
if [[ -n "${leftover}" ]]; then bad "còn placeholder: ${leftover}"; fi
exposed="$(find "${BACKUP_DIR}" -type f -perm /077 2>/dev/null | awk 'NR <= 3' || true)"
if [[ -n "${exposed}" ]]; then bad "backup đọc được bởi user khác: ${exposed}"; fi

echo "Container"
for s in $(enabled_apps); do
  user="$(docker inspect -f '{{.Config.User}}' "${PROJECT}-${s}" 2>/dev/null || true)"
  case "${user}" in
    '' | root | 0 | 0:*) bad "${s} chạy bằng root (hoặc không tồn tại)" ;;
    *) ok "${s} chạy bằng ${user}" ;;
  esac
done

echo "Nhìn từ Internet"
check_domain() { # profile, domain
  if [[ -z "$2" ]] || ! enabled "$1"; then return 0; fi
  local headers h
  headers="$(curl -sS -m 15 -D - -o /dev/null "https://$2/" 2>/dev/null | tr -d '\r' | tr '[:upper:]' '[:lower:]' || true)"
  if [[ -z "${headers}" ]]; then bad "$2 không truy cập được"; return 0; fi
  if grep -q '^cf-ray:' <<<"${headers}"; then ok "$2 đi qua Cloudflare"; else bad "$2 không qua Cloudflare (bật Proxied)"; fi
  for h in strict-transport-security x-content-type-options referrer-policy; do
    if ! grep -q "^${h}:" <<<"${headers}"; then bad "$2 thiếu header ${h}"; fi
  done
}
check_domain web "${WEB_DOMAIN:-}"
check_domain admin "${ADMIN_DOMAIN:-}"
check_domain api "${API_DOMAIN:-}"
if enabled api && [[ -n "${API_DOMAIN:-}" ]]; then
  for path in /metrics /debug/pprof/; do
    code="$(curl -sS -m 15 -o /dev/null -w '%{http_code}' "https://${API_DOMAIN}${path}" 2>/dev/null || true)"
    if [[ "${code}" == 2* ]]; then bad "https://${API_DOMAIN}${path} đang công khai"; else ok "${path} không công khai (HTTP ${code})"; fi
  done
fi
if enabled web && [[ -n "${WEB_DOMAIN:-}" ]]; then
  for path in /.env /.git/config /wp-login.php; do
    code="$(curl -sS -m 15 -o /dev/null -w '%{http_code}' "https://${WEB_DOMAIN}${path}" 2>/dev/null || true)"
    if [[ "${code}" == 2* ]]; then bad "https://${WEB_DOMAIN}${path} trả về HTTP ${code}"; else ok "${path} bị chặn (${code})"; fi
  done
fi

if enabled minio; then
  echo "MinIO"
  status() { curl -sS -m 15 -o /dev/null -w '%{http_code}' "$@" 2>/dev/null || true; }
  expect_blocked() { # mô tả, mã HTTP
    case "$2" in
      401 | 403 | 404 | 405) ok "$1: bị chặn ($2)" ;;
      *) bad "$1: KHÔNG bị chặn (HTTP $2)" ;;
    esac
  }
  if [[ -n "${MEDIA_DOMAIN:-}" ]]; then
    check_domain minio "${MEDIA_DOMAIN}"
    expect_blocked "liệt kê file qua ${MEDIA_DOMAIN}" "$(status "https://${MEDIA_DOMAIN}/?list-type=2")"
    expect_blocked "ghi file qua ${MEDIA_DOMAIN}" "$(status -X PUT -d x "https://${MEDIA_DOMAIN}/security-check")"
  fi
  if [[ -n "${S3_DOMAIN:-}" ]]; then
    check_domain minio "${S3_DOMAIN}"
    expect_blocked "liệt kê bucket qua ${S3_DOMAIN}" "$(status "https://${S3_DOMAIN}/${MEDIA_BUCKET}/?list-type=2")"
    expect_blocked "API quản trị qua ${S3_DOMAIN}" "$(status "https://${S3_DOMAIN}/minio/admin/v3/info")"
    expect_blocked "upload kiểu STREAMING không ký (CVE-2026-41145)" "$(status -X PUT -H 'X-Amz-Content-Sha256: STREAMING-UNSIGNED-PAYLOAD-TRAILER' -d x "https://${S3_DOMAIN}/${MEDIA_BUCKET}/security-check?X-Amz-Signature=x")"
  fi
fi

echo
if ((fails)) && [[ "${1:-}" == --notify ]]; then notify "Rà soát bảo mật: ${fails} mục cần sửa, ví dụ: ${first_bad}. Chạy: sudo ops.sh security"; fi
if ((fails)); then echo "${fails} mục cần sửa"; exit 1; fi
echo "Không có mục nào cần sửa"
