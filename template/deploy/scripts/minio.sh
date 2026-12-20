#!/usr/bin/env bash
# Quản lý MinIO của dự án.
#   minio.sh init      tạo bucket, quyền đọc công khai, tài khoản ứng dụng (deploy.sh tự gọi, chạy lại được)
#   minio.sh backup    chép file mới sang R2 (cron hằng ngày)
#   minio.sh restore   chép từ R2 về MinIO
#   minio.sh info      dung lượng, số object
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
enabled minio || die "Dự án này không bật MinIO (COMPOSE_PROFILES)."
bucket="${MEDIA_BUCKET:?Thiếu MEDIA_BUCKET trong stack.env}"
[[ "${bucket}" =~ ^[a-z0-9][a-z0-9-]{2,62}$ ]] || die "MEDIA_BUCKET không hợp lệ: ${bucket}"

# Chạy script sh trong container; alias "local" dùng tài khoản root của chính container.
mc_exec() {
  docker exec -i "${PROJECT}-minio" sh -euc \
    'export MC_HOST_local="http://${MINIO_ROOT_USER}:${MINIO_ROOT_PASSWORD}@127.0.0.1:9000"; . /dev/stdin'
}

# rclone với hai đầu: minio (cổng loopback, tài khoản ứng dụng) và r2 (bucket backup).
sync_media() {
  [[ -n "${BACKUP_R2_ACCESS_KEY_ID:-}" ]] || die "Chưa cấu hình BACKUP_R2_* trong ops.env: media KHÔNG có backup."
  source "${ROOT}/scripts/r2.sh"
  local key secret
  key="$(sed -n 's/^MINIO_APP_ACCESS_KEY=//p' "${ENV_DIR}/minio.env")"
  secret="$(sed -n 's/^MINIO_APP_SECRET_KEY=//p' "${ENV_DIR}/minio.env")"
  # copy, không sync: file bị xoá nhầm trên MinIO vẫn còn trong backup.
  RCLONE_CONFIG_MINIO_TYPE=s3 \
    RCLONE_CONFIG_MINIO_PROVIDER=Minio \
    RCLONE_CONFIG_MINIO_ENDPOINT="http://${DATA_BIND_ADDR:-127.0.0.1}:${MINIO_PORT:-19000}" \
    RCLONE_CONFIG_MINIO_NO_CHECK_BUCKET=true \
    RCLONE_CONFIG_MINIO_ACCESS_KEY_ID="${key}" \
    RCLONE_CONFIG_MINIO_SECRET_ACCESS_KEY="${secret}" \
    r2 copy --transfers 8 --checkers 16 --stats-one-line --stats 5m -v "$@"
}
# Lifecycle của bucket backup chỉ áp dụng cho tiền tố <project>/ (dump DB), không cho media/.
remote="r2:${BACKUP_R2_BUCKET:-}/media/${PROJECT}"

case "${1:-}" in
  init)
    mc_exec <<SH
b='${bucket}'
mc mb -q --ignore-existing "local/\$b"
# Công khai: chỉ đọc từng object khi biết đường dẫn, không liệt kê được bucket.
cat >/tmp/public.json <<JSON
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"AWS":["*"]},"Action":["s3:GetObject"],"Resource":["arn:aws:s3:::\$b/*"]}]}
JSON
mc anonymous set-json /tmp/public.json "local/\$b"
cat >/tmp/app.json <<JSON
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Action":["s3:ListBucket","s3:GetBucketLocation","s3:ListBucketMultipartUploads"],"Resource":["arn:aws:s3:::\$b"]},
 {"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],"Resource":["arn:aws:s3:::\$b/*"]}]}
JSON
mc admin policy create local "app-\$b" /tmp/app.json
mc admin user add local "\${MINIO_APP_ACCESS_KEY}" "\${MINIO_APP_SECRET_KEY}" >/dev/null
# Image không có grep nên so khớp bằng case.
case "\$(mc admin user info local "\${MINIO_APP_ACCESS_KEY}")" in
  *"app-\$b"*) ;;
  *) mc admin policy attach local "app-\$b" --user "\${MINIO_APP_ACCESS_KEY}" >/dev/null ;;
esac
rm -f /tmp/public.json /tmp/app.json
SH
    log "MinIO sẵn sàng, bucket ${bucket}"
    ;;
  backup)
    mkdir -p "${STATE_DIR}"
    # Khoá riêng: chép media có thể lâu, không được chặn deploy.
    exec 8>"${STATE_DIR}/media.lock"
    flock -n 8 || die "Lần backup media trước chưa xong."
    trap 'notify "Backup media THẤT BẠI"' ERR
    sync_media "minio:${bucket}" "${remote}"
    touch "${STATE_DIR}/last-media-backup"
    log "Backup media xong"
    ;;
  restore)
    read -r -p "Chép media từ R2 vào bucket ${bucket}, ghi đè file trùng tên nhưng khác nội dung. Gõ ${PROJECT} để tiếp tục: " answer
    [[ "${answer}" == "${PROJECT}" ]] || die "Đã huỷ."
    sync_media "${remote}" "minio:${bucket}"
    log "Restore media xong"
    ;;
  info)
    mc_exec <<SH
mc du "local/${bucket}"
mc admin info local
SH
    ;;
  *) sed -n '3,6p' "${BASH_SOURCE[0]}"; exit 1 ;;
esac
