#!/usr/bin/env bash
# Chép bộ deploy vào một dự án, điền sẵn tên, domain, cổng và nơi lưu file. Không ghi đè file đã có.
#   bash init.sh <thư mục dự án> --name shop --domain shop.vn [--storage minio|r2|none] [--arch arm64|amd64] [--services api,web,admin] [--slot 1]
# --storage : minio (mặc định, chạy trên VPS, image đi kèm) | r2 (Cloudflare R2) | none
# --arch    : CPU của VPS. arm64 (mặc định, Oracle Ampere A1) | amd64 (đa số VPS khác). Xem bằng: dpkg --print-architecture
# --services: bỏ service không dùng, ví dụ --services api
# --slot    : số thứ tự dự án trên CÙNG một VPS (0-9) để cổng không trùng. Slot 0 là bộ cổng của hahome.
set -Eeuo pipefail
export LC_ALL=C # để [a-z] không khớp chữ hoa
root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
src="${root}/template"
usage() { sed -n '2,7p' "${BASH_SOURCE[0]}"; exit 1; }
die() { echo "LỖI: $*" >&2; exit 1; }

target="${1:-}"
[[ -n "${target}" && "${target}" != --* ]] || usage
[[ -d "${target}" ]] || die "Không có thư mục ${target}"
shift
name="" domain="" services="api,web,admin" storage=minio arch=arm64 slot=0
while (($#)); do
  (($# >= 2)) || usage
  case "$1" in
    --name) name="$2" ;;
    --domain) domain="$2" ;;
    --services) services="$2" ;;
    --storage) storage="$2" ;;
    --arch) arch="$2" ;;
    --slot) slot="$2" ;;
    *) usage ;;
  esac
  shift 2
done
[[ "${name}" =~ ^[a-z][a-z0-9-]{1,30}$ ]] || die "--name: chữ thường, số, gạch ngang"
[[ "${domain}" =~ ^[a-z0-9.-]+\.[a-z]+$ ]] || die "--domain không hợp lệ"
[[ "${storage}" =~ ^(minio|r2|none)$ ]] || die "--storage: minio, r2 hoặc none"
[[ "${arch}" =~ ^(arm64|amd64)$ ]] || die "--arch: arm64 hoặc amd64"
[[ "${slot}" =~ ^[0-9]$ ]] || die "--slot từ 0 đến 9"
[[ "${services}" =~ ^(api|web|admin)(,(api|web|admin))*$ ]] || die "--services chỉ gồm api, web, admin, cách nhau bằng dấu phẩy"
has() { [[ ",${services}," == *",$1,"* ]]; }

profiles="postgres,redis,${services}"
if [[ "${storage}" == minio ]]; then profiles="postgres,redis,minio,${services}"; fi
off=$((slot * 10))

edits=(-e "s/__PROJECT__/${name}/g" -e "s/__DOMAIN__/${domain}/g" -e "s/__DB_IDENT__/${name//-/_}/g")
stack=(-e "s/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=${profiles}/")
for port in 18080 18180 13000 13100 13001 15432 16379 19000 19001; do
  stack+=(-e "s/\\b${port}\\b/$((port + off))/g")
done
if [[ "${storage}" != minio ]]; then
  stack+=(-e '/^# MinIO (bỏ qua/d' -e '/^# Không upload thẳng/d' -e '/^\(MEDIA_DOMAIN\|S3_DOMAIN\|MEDIA_BUCKET\|MINIO_[A-Z_]*\)=/d')
fi
minio_block='/^# MinIO (deploy/,/^S3_SECRET_ACCESS_KEY=/'
r2_block='/^# Cloudflare R2 (deploy/,/^# R2_PRESIGNED_EXPIRY=/'
api=(-e 's/^# Lưu file: chọn MỘT.*/# Lưu file/')
case "${storage}" in
  minio) api+=(-e "${r2_block}d") ;;
  r2) api+=(-e "${minio_block}d" -e 's/^# Cloudflare R2 (\(.*\)):.*/# Cloudflare R2 (\1)/' -e 's/^# \(STORAGE_PROVIDER=r2\|R2_[A-Z_]*=.*\)$/\1/') ;;
  none) api+=(-e "${r2_block}d" -e "${minio_block}c STORAGE_PROVIDER=disabled") ;;
esac

render() { # file mẫu env
  case "$(basename "$1")" in
    stack.env.example) sed "${edits[@]}" "${stack[@]}" "$1" ;;
    api.env.example) sed "${edits[@]}" "${api[@]}" "$1" ;;
    *) sed "${edits[@]}" "$1" ;;
  esac
}

skip_file() { # đường dẫn tương đối: dự án này có cần file đó không
  case "$1" in
    Dockerfile.api | deploy/env/api.env.example) ! has api ;;
    Dockerfile.next) ! has web && ! has admin ;;
    deploy/env/web.env.example) ! has web ;;
    deploy/env/admin.env.example) ! has admin ;;
    deploy/minio/*-amd64.tar.gz) [[ "${storage}" != minio || "${arch}" != amd64 ]] ;;
    deploy/minio/*-arm64.tar.gz) [[ "${storage}" != minio || "${arch}" != arm64 ]] ;;
    deploy/minio/* | deploy/env/minio.env.example) [[ "${storage}" != minio ]] ;;
    *) return 1 ;;
  esac
}

existing=()
# Script shell phải giữ LF: bổ sung luật vào .gitattributes có sẵn thay vì bỏ qua.
if [[ -f "${target}/.gitattributes" ]] && ! grep -q '^\*\.sh .*eol=lf' "${target}/.gitattributes"; then
  printf '\n*.sh text eol=lf\n*.tar.gz binary\n' >>"${target}/.gitattributes"
  echo "~ .gitattributes (thêm *.sh eol=lf)"
fi
while IFS= read -r -d '' file; do
  rel="${file#"${src}"/}"
  if skip_file "${rel}"; then continue; fi
  if [[ -e "${target}/${rel}" ]]; then existing+=("${rel}"); continue; fi
  mkdir -p "$(dirname "${target}/${rel}")"
  case "${rel}" in
    *.env.example) render "${file}" >"${target}/${rel}" ;;
    *) cp "${file}" "${target}/${rel}" ;;
  esac
  echo "+ ${rel}"
done < <(find "${src}" -type f -print0 | sort -z)
mkdir -p "${target}/deploy/docs"
cp "${root}"/docs/*.md "${target}/deploy/docs/"

if ((${#existing[@]})); then
  echo
  echo "ĐÃ CÓ SẴN, KHÔNG GHI ĐÈ. Tự so sánh với ${src}:"
  printf '  %s\n' "${existing[@]}"
fi
if [[ "${storage}" == minio ]]; then
  for archive in "${target}"/deploy/minio/*.tar.gz; do
    if git -C "${target}" check-ignore -q "deploy/minio/$(basename "${archive}")" 2>/dev/null; then
      echo
      echo "!! .gitignore của dự án đang chặn file image MinIO. Thêm dòng:  !/deploy/minio/*.tar.gz"
    fi
  done
fi
runner=ubuntu-latest
if [[ "${arch}" == arm64 ]]; then runner=ubuntu-24.04-arm; fi
cat <<DONE

GitHub → Settings → Secrets and variables → Actions → Variables:
  DEPLOY_SERVICES           ${services//,/ }
  PROD_WEB_SITE_URL         https://${domain}
  PROD_PUBLIC_API_BASE_URL  https://api.${domain}
  PROD_MEDIA_URL            https://images.${domain}
  BUILD_PLATFORM            linux/${arch}
  BUILD_RUNNER              ${runner}
Environment "production" → variable:
  PROD_DEPLOY_PATH          /opt/${name}

Bước tiếp: deploy/docs/02-ap-dung-du-an.md
DONE
