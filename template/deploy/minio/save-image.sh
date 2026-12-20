#!/usr/bin/env bash
# Build MinIO từ mã nguồn rồi lưu thành file để commit cùng dự án. Chạy trên máy dev.
#   bash deploy/minio/save-image.sh 2025-10-15 amd64     bản phát hành cuối, đã vá CVE-2025-62506
#   bash deploy/minio/save-image.sh 2025-10-15 arm64     cho VPS ARM (Oracle Ampere)
# deploy.sh lấy phiên bản từ tên file, nên mỗi kiến trúc chỉ giữ một file: xoá file cũ khi đổi bản.
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
version="${1:?Thiếu nhãn phiên bản, ví dụ 2025-10-15}"
arch="${2:-amd64}"
[[ "${arch}" =~ ^(amd64|arm64)$ ]] || { echo "Kiến trúc phải là amd64 hoặc arm64" >&2; exit 1; }
image="local/minio:${version}"
docker build --platform "linux/${arch}" -t "${image}" .
docker save "${image}" | gzip -9 >"minio-${version}-${arch}.tar.gz"
ls -lh "minio-${version}-${arch}.tar.gz"
echo "Image: ${image}"
