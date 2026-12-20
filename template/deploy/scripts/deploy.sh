#!/usr/bin/env bash
# Deploy một bản image bất biến. CD gọi script này qua SSH.
#   deploy.sh <image_prefix> <git_sha> [registry_user]
# Có registry_user thì token đọc từ stdin. Ví dụ image_prefix: ghcr.io/owner/repo
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

prefix="${1:?Thiếu image_prefix}"
tag="${2:?Thiếu git sha}"
registry_user="${3:-}"
[[ "${tag}" =~ ^[0-9a-f]{7,40}$ ]] || die "Tag phải là git SHA: ${tag}"
[[ "${prefix}" =~ ^[a-z0-9][a-z0-9./:_-]+$ ]] || die "image_prefix không hợp lệ: ${prefix}"

token=""
if [[ -n "${registry_user}" ]]; then token="$(cat)"; fi
# Từ đây không gì được đọc stdin của phiên SSH.
exec </dev/null

take_lock
mapfile -t apps < <(enabled_apps)
mapfile -t data < <(enabled_data)
((${#apps[@]})) || die "COMPOSE_PROFILES không bật service ứng dụng nào."

# 1. Kiểm tra env trước khi đụng vào container.
find "${ENV_DIR}" -maxdepth 1 -type f -name '*.env' ! -perm 600 -exec chmod 600 {} +
for s in "${apps[@]}" "${data[@]}"; do
  f="${ENV_DIR}/${s%-2}.env"
  [[ -f "$f" ]] || die "Thiếu file env trên server: $f"
  if grep -qE '^[^#]*(change-me|__[A-Z_]+__)' "$f"; then die "$f còn giá trị change-me / __PLACEHOLDER__"; fi
done

# 2. Pull. Đăng nhập trong thư mục tạm để token không nằm lại trên server.
umask 077
# MinIO có phiên bản riêng, không theo git sha: deploy ứng dụng không làm khởi động lại MinIO.
# Phiên bản lấy từ tên file: minio/minio-<phiên bản>-<kiến trúc>.tar.gz
minio_archive="$(find "${ROOT}/minio" -maxdepth 1 -name "minio-*-$(dpkg --print-architecture).tar.gz" 2>/dev/null | sort | tail -1)"
minio_version="$(basename "${minio_archive}" | sed -E 's/^minio-(.*)-(amd64|arm64)\.tar\.gz$/\1/')"
minio_image="${MINIO_IMAGE:-local/minio:${minio_version:-none}}"
printf 'MINIO_IMAGE=%s\nRELEASE_TAG=%s\nAPI_IMAGE=%s\nWEB_IMAGE=%s\nADMIN_IMAGE=%s\n' \
  "${minio_image}" "${tag}" "${prefix}-api:${tag}" "${prefix}-web:${tag}" "${prefix}-admin:${tag}" >"${RELEASE_NEXT}"

docker_config="$(mktemp -d)"
trap 'rm -rf "${docker_config}"' EXIT
log "Pull ${prefix}-*:${tag}"
if [[ -n "${token}" ]]; then
  if ! printf '%s' "${token}" | DOCKER_CONFIG="${docker_config}" docker login "${prefix%%/*}" -u "${registry_user}" --password-stdin >/dev/null; then
    rm -f "${RELEASE_NEXT}"
    die "Không đăng nhập được registry. Bản đang chạy không bị ảnh hưởng."
  fi
fi
images=()
for s in "${apps[@]}"; do images+=("${prefix}-${s%-2}:${tag}"); done
if enabled minio; then
  # Image local/... nạp từ file đi kèm dự án; image khác (MINIO_IMAGE trong stack.env) thì pull.
  if [[ "${minio_image}" == local/* ]] && ! docker image inspect "${minio_image}" >/dev/null 2>&1; then
    if [[ -z "${minio_archive}" ]] || ! docker load --quiet --input "${minio_archive}"; then
      rm -f "${RELEASE_NEXT}"
      die "Không nạp được image MinIO cho $(dpkg --print-architecture) từ ${ROOT}/minio. Bản đang chạy không bị ảnh hưởng."
    fi
  fi
  images+=("${minio_image}")
fi
for image in "${images[@]}"; do
  # Tag là SHA nên bất biến: đã có trên máy thì không cần pull (rollback không cần mạng).
  if docker image inspect "${image}" >/dev/null 2>&1; then continue; fi
  if ! DOCKER_CONFIG="${docker_config}" docker pull --quiet "${image}"; then
    rm -f "${RELEASE_NEXT}"
    die "Pull ${image} thất bại. Bản đang chạy không bị ảnh hưởng."
  fi
done

# 3. DB, Redis, MinIO: khởi động nếu chưa chạy.
if ((${#data[@]})); then
  dc_with "${RELEASE_NEXT}" up -d --wait --wait-timeout 180 "${data[@]}"
fi
if enabled minio; then bash "${ROOT}/scripts/minio.sh" init; fi

# 4. Backup trước khi API mới chạy migration.
if [[ "${BACKUP_BEFORE_DEPLOY:-true}" == true && -z "${SKIP_BACKUP:-}" && -f "${RELEASE}" ]] && enabled postgres; then
  if ! bash "${ROOT}/scripts/backup.sh" predeploy; then
    rm -f "${RELEASE_NEXT}"
    die "Backup trước deploy thất bại, dừng deploy."
  fi
fi

# 5. Cập nhật từng service, chờ healthy rồi mới sang service kế tiếp.
rollout() {
  local release="$1" s
  for s in "${apps[@]}"; do
    log "Cập nhật ${s}"
    if ! dc_with "${release}" up -d --no-deps --wait --wait-timeout 300 "${s}"; then
      docker logs --tail 200 "${PROJECT}-${s}" >&2 || true
      return 1
    fi
    # Có bản sao thứ hai: chờ Caddy công nhận bản này đã sống lại rồi mới thay bản kia.
    if [[ " ${apps[*]} " == *" ${s}-2 "* ]]; then sleep 8; fi
  done
}

if ! rollout "${RELEASE_NEXT}"; then
  # .release.next.env được giữ lại: rollback.sh dựa vào nó để biết deploy gần nhất đã hỏng.
  good="$(release_tag "${RELEASE}")"
  if [[ "${AUTO_ROLLBACK:-false}" == true && -n "${good}" ]]; then
    warn "Deploy ${tag} hỏng, tự quay về ${good}"
    if rollout "${RELEASE}"; then
      rm -f "${RELEASE_NEXT}"
      notify "Deploy ${tag} hỏng, đã tự quay về ${good}"
    else
      notify "Deploy ${tag} hỏng và tự rollback CŨNG hỏng. Cần xử lý ngay."
    fi
  else
    notify "Deploy ${tag} hỏng. Bản tốt gần nhất: ${good:-chưa có}. Quay về: ${ROOT}/scripts/rollback.sh"
  fi
  exit 1
fi

# 6. Ghi nhận bản phát hành.
if [[ -f "${RELEASE}" && "$(release_tag "${RELEASE}")" != "${tag}" ]]; then
  cp "${RELEASE}" "${RELEASE_PREVIOUS}"
fi
mv "${RELEASE_NEXT}" "${RELEASE}"

# 7. Dọn: service đã tắt trong COMPOSE_PROFILES, và image cũ của riêng dự án này.
for s in "${APP_SERVICES[@]}"; do
  if enabled "$(profile_of "$s")"; then continue; fi
  if docker container inspect "${PROJECT}-${s}" >/dev/null 2>&1; then
    log "Gỡ ${PROJECT}-${s} (không còn trong COMPOSE_PROFILES)"
    docker stop "${PROJECT}-${s}" >/dev/null
    docker rm "${PROJECT}-${s}" >/dev/null
  fi
done
previous="$(release_tag "${RELEASE_PREVIOUS}")"
for app in api web admin; do
  while read -r image; do
    case "${image##*:}" in
      "${tag}" | "${previous:-none}") ;;
      *) docker image rm "${image}" >/dev/null 2>&1 || true ;;
    esac
  done < <(docker image ls --format '{{.Repository}}:{{.Tag}}' "${prefix}-${app}")
done

log "Deploy xong ${tag}"
