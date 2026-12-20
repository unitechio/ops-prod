#!/usr/bin/env bash
# Quay về bản tốt gần nhất, dùng image còn trên VPS (không cần GitHub).
#   rollback.sh            bản tốt gần nhất
#   rollback.sh <git_sha>  bản chỉ định (image phải còn trên VPS; nếu không hãy dùng CD -> Run workflow)
# Rollback KHÔNG đưa schema DB về như cũ. Cần thì restore bản backup predeploy (restore.sh).
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[[ -f "${RELEASE}" ]] || die "Chưa có bản phát hành nào để quay về."
if [[ -n "${1:-}" ]]; then
  tag="$1"
elif [[ -f "${RELEASE_NEXT}" ]]; then
  tag="$(release_tag "${RELEASE}")" # deploy gần nhất hỏng giữa chừng: .release.env vẫn là bản tốt
else
  tag="$(release_tag "${RELEASE_PREVIOUS}")"
fi
[[ -n "${tag}" ]] || die "Không có bản trước đó."

prefix="$(sed -n 's/^API_IMAGE=\(.*\)-api:.*$/\1/p' "${RELEASE}")"
log "Rollback về ${tag}"
# Bỏ qua backup: rollback không được kẹt vì ổ đĩa đầy hay DB lỗi.
SKIP_BACKUP=1 exec bash "${ROOT}/scripts/deploy.sh" "${prefix}" "${tag}"
