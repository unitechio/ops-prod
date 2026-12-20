#!/usr/bin/env bash
# Tạo các file env thật từ file mẫu, sinh mật khẩu ngẫu nhiên. Không ghi đè file đã có.
#   bash /opt/<project>/scripts/init-env.sh
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../env"
umask 077

existing=()
for f in api web admin postgres redis minio; do
  if [[ -f "$f.env" ]]; then existing+=("$f.env"); fi
done
if ((${#existing[@]})); then
  echo "Đã có: ${existing[*]}. Dừng, vì sinh mật khẩu mới sẽ lệch với DB/Redis đang chạy." >&2
  echo "Muốn thêm một file, hãy copy từ *.example và điền tay." >&2
  exit 1
fi

rand() { openssl rand -hex "$1"; } # hex: an toàn trong env file và chuỗi kết nối
db_password="$(rand 24)"
redis_password="$(rand 24)"
jwt_secret="$(rand 48)"
revalidate_secret="$(rand 24)"
minio_root_user="$(rand 8)"
minio_root_password="$(rand 24)"
s3_access_key="$(rand 10)" # access key dài 20, secret key tối đa 40 ký tự
s3_secret_key="$(rand 20)"

for example in *.env.example; do
  target="${example%.example}"
  if [[ -f "${target}" ]]; then continue; fi
  content="$(<"${example}")"
  content="${content//__DB_PASSWORD__/${db_password}}"
  content="${content//__REDIS_PASSWORD__/${redis_password}}"
  content="${content//__JWT_SECRET__/${jwt_secret}}"
  content="${content//__REVALIDATE_SECRET__/${revalidate_secret}}"
  content="${content//__MINIO_ROOT_USER__/${minio_root_user}}"
  content="${content//__MINIO_ROOT_PASSWORD__/${minio_root_password}}"
  content="${content//__S3_ACCESS_KEY__/${s3_access_key}}"
  content="${content//__S3_SECRET_KEY__/${s3_secret_key}}"
  printf '%s\n' "${content}" >"${target}"
  echo "Đã tạo ${target}"
done

echo
echo "Còn phải điền tay (nếu có):"
grep -nE '^[^#]*(change-me|__[A-Z_]+__)' ./*.env || echo "  không còn placeholder"
echo "Lưu một bản các file env vào trình quản lý mật khẩu: backup không chứa chúng."
