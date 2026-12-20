#!/usr/bin/env bash
# Sinh /etc/caddy/sites/<project>.caddy từ stack.env, kiểm tra rồi reload Caddy.
# Cấu hình lỗi thì trả lại file cũ, site đang chạy không bị ảnh hưởng.
#   sudo bash /opt/<project>/server/apply-caddy.sh           áp dụng
#   bash /opt/<project>/server/apply-caddy.sh --print        chỉ in ra
source "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib.sh"

# Danh sách upstream: lấy <NAME>_UPSTREAMS nếu có, không thì các bản đang bật trên máy này.
upstreams() { # api|web|admin
  local var="${1^^}_UPSTREAMS" s list=()
  if [[ -n "${!var:-}" ]]; then echo "${!var}"; return; fi
  for s in "$1" "$1-2"; do
    if enabled "$(profile_of "$s")"; then list+=("${BIND_ADDR:-127.0.0.1}:$(port_of "$s")"); fi
  done
  echo "${list[*]}"
}

proxy() { # service
  local targets
  targets="$(upstreams "$1")"
  echo "	reverse_proxy ${targets} {"
  echo "		header_up X-Real-IP {client_ip}"
  # Backend đang khởi động lại: giữ request và thử lại thay vì trả 502 ngay.
  echo "		lb_try_duration 15s"
  echo "		lb_try_interval 250ms"
  if [[ "${targets}" == *" "* ]]; then
    echo "		lb_policy least_conn"
    echo "		fail_duration 3s"
    echo "		health_uri $(health_path_of "$1")"
    echo "		health_interval 3s"
    echo "		health_timeout 5s"
  fi
  echo "	}"
}

site() { # domain, service
  echo
  echo "$1 {"
  echo "	import ${PROJECT}_common"
  echo "	encode zstd gzip"
  if [[ "$2" == api ]]; then
    echo "	@internal path /metrics /debug/*"
    echo "	respond @internal 404"
  fi
  proxy "$2"
  echo "}"
}

# Ảnh công khai: images.shop.vn/<key> -> bucket. Chỉ GET/HEAD, không nhận request có ký.
media_site() {
  cat <<SITE

${MEDIA_DOMAIN} {
	import ${PROJECT}_common
	@blocked {
		not {
			method GET HEAD
			not path /
			not query X-Amz-Signature=* X-Amz-Credential=*
		}
	}
	respond @blocked 403
	rewrite * /${MEDIA_BUCKET}{uri}
	reverse_proxy ${DATA_BIND_ADDR:-127.0.0.1}:${MINIO_PORT:-19000} {
		header_up -Authorization
		lb_try_duration 15s
		lb_try_interval 250ms
	}
}
SITE
}

# Endpoint S3 công khai: CHỈ nhận presigned URL tới đúng bucket media.
# Các điều kiện chặn bên dưới là lớp chắn cho CVE-2026-40344, CVE-2026-41145, CVE-2026-34204,
# CVE-2026-39414: MinIO cộng đồng không có bản vá. Đừng nới ra.
s3_site() {
  cat <<SITE

${S3_DOMAIN} {
	import ${PROJECT}_common
	@preflight {
		method OPTIONS
		path /${MEDIA_BUCKET}/*
	}
	@presigned {
		method GET HEAD PUT
		path /${MEDIA_BUCKET}/*
		query X-Amz-Signature=*
		not header Authorization *
		not header X-Amz-Content-Sha256 STREAMING*
		not query X-Amz-Content-Sha256=STREAMING*
		not header X-Amz-Meta-Snowball-Auto-Extract *
		not header X-Minio-Meta-Snowball-Auto-Extract *
		not header_regexp X-Amz-Trailer .*
		not query select=*
	}
	handle @preflight {
		reverse_proxy ${DATA_BIND_ADDR:-127.0.0.1}:${MINIO_PORT:-19000}
	}
	handle @presigned {
		request_body {
			max_size 100MB
		}
		reverse_proxy ${DATA_BIND_ADDR:-127.0.0.1}:${MINIO_PORT:-19000} {
			header_up -X-Minio-*
		}
	}
	handle {
		respond 403
	}
}
SITE
}

# Khối "http:// { abort }" trong Caddyfile gốc tắt chuyển hướng tự động, nên phải ghi rõ cho domain của mình.
http_redirect() {
  local d list=()
  if enabled web && [[ -n "${WEB_DOMAIN:-}" ]]; then
    list+=("${WEB_DOMAIN}")
    if [[ "${WWW_REDIRECT:-false}" == true ]]; then list+=("www.${WEB_DOMAIN}"); fi
  fi
  if enabled admin; then list+=("${ADMIN_DOMAIN:-}"); fi
  if enabled api; then list+=("${API_DOMAIN:-}"); fi
  if enabled minio; then list+=("${MEDIA_DOMAIN:-}" "${S3_DOMAIN:-}"); fi
  for d in "${list[@]}"; do
    if [[ -n "$d" ]]; then printf '\nhttp://%s {\n\tredir https://{host}{uri} 308\n}\n' "$d"; fi
  done
}

render() {
  echo "# Sinh bởi apply-caddy.sh từ ${ENV_DIR}/stack.env. Đừng sửa tay."
  echo "(${PROJECT}_tls) {"
  if [[ "${TLS_MODE:-origin}" == origin ]]; then
    echo "	tls /etc/caddy/certs/${PROJECT}.pem /etc/caddy/certs/${PROJECT}.key"
  fi
  echo "}"
  cat <<SNIPPET
(${PROJECT}_common) {
	import ${PROJECT}_tls
	# Đường dẫn chỉ bot quét lỗ hổng mới gọi: ngắt kết nối ngay, không tới ứng dụng.
	@scanner path_regexp (?i)(^|/)(\.env|\.git|\.svn|\.aws|\.ssh|\.ds_store|\.htaccess|wp-admin|wp-login|wp-includes|wp-content|xmlrpc\.php|phpmyadmin|pma|adminer|cgi-bin|vendor/phpunit|actuator|server-status)|\.(php[0-9]?|aspx?|jsp|cgi|sql|bak|old|swp)$
	abort @scanner
	header {
		?Strict-Transport-Security "max-age=15552000"
		?X-Content-Type-Options "nosniff"
		?X-Frame-Options "SAMEORIGIN"
		?Referrer-Policy "strict-origin-when-cross-origin"
		?Permissions-Policy "camera=(), microphone=(), geolocation=()"
		-Server
	}
	log {
		output file /var/log/caddy/${PROJECT}.log {
			roll_size 50MiB
			roll_keep 10
			roll_keep_for 720h
		}
		format json
	}
}
SNIPPET
  if enabled web && [[ -n "${WEB_DOMAIN:-}" ]]; then
    site "${WEB_DOMAIN}" web
    if [[ "${WWW_REDIRECT:-false}" == true ]]; then
      printf '\nwww.%s {\n\timport %s_tls\n\tredir https://%s{uri} permanent\n}\n' "${WEB_DOMAIN}" "${PROJECT}" "${WEB_DOMAIN}"
    fi
  fi
  if enabled admin && [[ -n "${ADMIN_DOMAIN:-}" ]]; then site "${ADMIN_DOMAIN}" admin; fi
  if enabled api && [[ -n "${API_DOMAIN:-}" ]]; then site "${API_DOMAIN}" api; fi
  if enabled minio; then
    : "${MEDIA_BUCKET:?Thiếu MEDIA_BUCKET trong stack.env}"
    if [[ -n "${MEDIA_DOMAIN:-}" ]]; then media_site; fi
    if [[ -n "${S3_DOMAIN:-}" ]]; then s3_site; fi
  fi
  http_redirect
}

if [[ "${1:-}" == --print ]]; then render; exit 0; fi
((EUID == 0)) || die "Chạy bằng sudo."
if [[ "${TLS_MODE:-origin}" == origin ]]; then
  for f in "/etc/caddy/certs/${PROJECT}.pem" "/etc/caddy/certs/${PROJECT}.key"; do
    [[ -f "$f" ]] || die "Thiếu $f (xem deploy/docs/04-cloudflare-domain.md)"
    chown root:caddy "$f"
    chmod 640 "$f"
  done
fi

target="/etc/caddy/sites/${PROJECT}.caddy"
backup="$(mktemp)"
trap 'rm -f "${backup}"' EXIT
had_old=false
if [[ -f "${target}" ]]; then cp "${target}" "${backup}"; had_old=true; fi
restore_old() { if [[ "${had_old}" == true ]]; then cat "${backup}" >"${target}"; else rm -f "${target}"; fi; }

render >"${target}"
chmod 644 "${target}"
# Validate bằng user caddy: chạy bằng root sẽ tạo file log thuộc root và Caddy không ghi được nữa.
if ! runuser -u caddy -- env HOME=/var/lib/caddy caddy validate --config /etc/caddy/Caddyfile; then
  restore_old
  die "Cấu hình Caddy không hợp lệ, đã trả lại file cũ."
fi
if ! systemctl reload caddy; then
  restore_old
  systemctl reload caddy || true
  die "Reload Caddy thất bại, đã trả lại file cũ. Xem: journalctl -u caddy -n 50"
fi
log "Đã áp dụng ${target}"
