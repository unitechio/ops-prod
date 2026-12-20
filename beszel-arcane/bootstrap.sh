#!/usr/bin/env bash
# Hệ thống monitoring: Beszel (CPU, RAM, ổ đĩa, container, cảnh báo) + Arcane (quản trị Docker).
# MỘT VM làm hub, mọi VM khác chỉ chạy agent. Chỉ cần file này; máy đã có Docker (../bootstrap.sh).
#
#   Trên VM quản lý:
#     sudo bash bootstrap.sh hub                  cài hub, theo dõi luôn chính VM này
#     sudo bash bootstrap.sh join                 in mã tham gia cho MỘT VM khác (mỗi VM một mã)
#     sudo TELEGRAM_BOT_TOKEN=... TELEGRAM_CHAT_ID=... bash bootstrap.sh alerts
#                                                 bật cảnh báo cho mọi VM; chạy lại khi thêm VM
#                                                 kênh khác: ALERT_URL=discord://... (cú pháp Shoutrrr)
#     sudo bash bootstrap.sh password             xem tài khoản đăng nhập
#     sudo bash bootstrap.sh backup               backup cấu hình (hub tự chạy mỗi Chủ nhật)
#   Trên mỗi VM khác:
#     sudo bash bootstrap.sh agent <mã tham gia>
#   Cả hai:
#     sudo bash bootstrap.sh status
#
# Tuỳ chọn cho hub: BIND_IP=10.0.0.249 (IP mạng riêng, mặc định tự dò)  BESZEL_PORT=30090  ARCANE_PORT=30552
# Giao diện KHÔNG mở ra Internet, chỉ vào qua SSH tunnel.
set -Eeuo pipefail
trap 'echo "LỖI ở dòng ${LINENO}." >&2' ERR
umask 077

# Nâng phiên bản: đọc changelog, chạy backup, sửa số ở đây rồi chạy lại hub/agent.
BESZEL_VERSION=0.21.2
ARCANE_VERSION=v3.3.1

dir=/opt/monitoring
projects=/opt/docker
die() { trap - ERR; echo "LỖI: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }
cmd="${1:-}"
case "${cmd}" in
  hub | join | alerts | password | backup | agent | status) ;;
  *) sed -n '2,21p' "${BASH_SOURCE[0]}"; exit 1 ;;
esac
((EUID == 0)) || die "Chạy bằng sudo."
for tool in docker curl jq openssl ip; do
  command -v "${tool}" >/dev/null || die "Thiếu ${tool}. Chạy bootstrap.sh của VM (deploy-vps-vm/bootstrap.sh) trước."
done
docker compose version >/dev/null 2>&1 || die "Thiếu Docker Compose plugin."

role="$(cat "${dir}/role" 2>/dev/null || true)"
need_hub() { [[ "${role}" == hub ]] || die "Lệnh này chỉ chạy trên VM hub."; }
dc() { docker compose --project-directory "${dir}" "$@"; }
private_ip() { grep -qE '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.)' <<<"$1"; }
load_env() {
  set -a
  # shellcheck disable=SC1091
  source "${dir}/.env"
  set +a
}
pull() { # registry thỉnh thoảng lỗi mạng: thử lại vài lần
  local i
  for i in 1 2 3 4 5; do
    if dc pull --quiet; then return; fi
    echo "Pull lỗi, thử lại (${i}/5)..."
    sleep 5
  done
  die "Không pull được image."
}

beszel_login() {
  load_env
  beszel="http://127.0.0.1:${BESZEL_PORT}"
  token="$(jq -n '{identity: env.BESZEL_EMAIL, password: env.BESZEL_PASSWORD}' |
    curl -fsS "${beszel}/api/collections/users/auth-with-password" -H 'Content-Type: application/json' -d @- | jq -r .token)" ||
    die "Không đăng nhập được Beszel. Nếu đã đổi mật khẩu trên giao diện, sửa BESZEL_PASSWORD trong ${dir}/.env."
}
# Header chứa token đi qua file descriptor, không nằm trên command line.
beszel_api() { curl -fsS -H @<(echo "Authorization: ${token}") -H 'Content-Type: application/json' "${beszel}$1" "${@:2}"; }

# compose dùng chung cho phần theo dõi máy
beszel_agent_service() {
  cat <<YAML
  beszel-agent:
    image: henrygd/beszel-agent:${BESZEL_VERSION}
    container_name: beszel-agent
    restart: unless-stopped
    network_mode: host
    logging: *logging
    mem_limit: 128m
    security_opt: ["no-new-privileges:true"]
    cap_drop: [ALL]
    volumes:
      - ./data/beszel-agent:/var/lib/beszel-agent
      - /var/run/docker.sock:/var/run/docker.sock:ro
    environment:
      HUB_URL: \${HUB_URL}
      KEY: \${BESZEL_KEY}
      TOKEN: \${BESZEL_TOKEN}
      SYSTEM_NAME: \${SYSTEM_NAME}
      # Agent chỉ tự kết nối ra hub, không mở cổng nào.
      DISABLE_SSH: "true"
YAML
}
compose_head() {
  cat <<YAML
# Sinh bởi bootstrap.sh. Đừng sửa tay.
name: monitoring
x-logging: &logging
  driver: json-file
  options: { max-size: "10m", max-file: "3" }
services:
YAML
}

# Beszel nhận diện máy bằng ID phần cứng; VM tạo từ cùng một snapshot có thể trùng ID và tranh chỗ nhau.
seed_fingerprint() {
  local file="${dir}/data/beszel-agent/fingerprint"
  if [[ ! -s "${file}" ]]; then printf '%s' "$(openssl rand -hex 24)" >"${file}"; fi
}

wait_agent() { # tên service: container phải còn chạy sau vài giây
  sleep 6
  [[ "$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' "$1" 2>/dev/null || true)" == "running 0" ]] ||
    { docker logs --tail 30 "$1" >&2 || true; die "$1 không chạy được."; }
}

install_hub() {
  [[ "${role}" != agent ]] || die "VM này đang là agent. Gỡ trước: docker compose --project-directory ${dir} down && rm -rf ${dir}"
  mkdir -p "${dir}/data/beszel" "${dir}/data/arcane" "${dir}/data/beszel-agent" "${projects}"

  if [[ ! -f "${dir}/.env" ]]; then
    local bind="${BIND_IP:-}"
    if [[ -z "${bind}" ]]; then
      bind="$(ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')"
      private_ip "${bind}" || bind=""
    fi
    if [[ -n "${bind}" ]]; then
      private_ip "${bind}" || die "BIND_IP=${bind} không phải IP mạng riêng. Arcane điều khiển được Docker nên không được mở ra Internet."
      grep -qw -- "${bind}" <<<"$(ip -4 -o addr show)" || die "BIND_IP=${bind} không phải IP của máy này."
    fi
    cat >"${dir}/.env" <<ENV
BIND_IP=${bind}
BESZEL_PORT=${BESZEL_PORT:-30090}
ARCANE_PORT=${ARCANE_PORT:-30552}
BESZEL_EMAIL=admin@monitor.local
BESZEL_PASSWORD=$(openssl rand -hex 16)
ARCANE_PASSWORD=Aa1!$(openssl rand -hex 16)
ARCANE_ENCRYPTION_KEY=$(openssl rand -hex 32)
ARCANE_API_KEY=arc_$(openssl rand -hex 32)
SYSTEM_NAME=$(hostname)
HUB_URL=http://127.0.0.1:${BESZEL_PORT:-30090}
BESZEL_KEY=
BESZEL_TOKEN=
ENV
  fi
  load_env
  if [[ -z "${BIND_IP}" ]]; then
    echo "!! Máy không có IP mạng riêng: hub chỉ theo dõi chính nó. Muốn thêm VM, cài Tailscale/WireGuard,"
    echo "   đặt BIND_IP trong ${dir}/.env rồi chạy lại."
  fi

  local beszel_lan="" arcane_lan=""
  if [[ -n "${BIND_IP}" ]]; then
    beszel_lan="      - \"${BIND_IP}:${BESZEL_PORT}:8090\""
    arcane_lan="      - \"${BIND_IP}:${ARCANE_PORT}:3552\""
  fi
  {
    compose_head
    cat <<YAML
  beszel:
    image: henrygd/beszel:${BESZEL_VERSION}
    container_name: beszel
    restart: unless-stopped
    logging: *logging
    mem_limit: 256m
    security_opt: ["no-new-privileges:true"]
    cap_drop: [ALL]
    ports:
      - "127.0.0.1:${BESZEL_PORT}:8090"
${beszel_lan}
    volumes: ["./data/beszel:/beszel_data"]
    environment:
      APP_URL: http://localhost:${BESZEL_PORT}
      USER_EMAIL: \${BESZEL_EMAIL}
      USER_PASSWORD: \${BESZEL_PASSWORD}
      DISABLE_SSH: "true"
    healthcheck:
      test: ["CMD", "/beszel", "health", "--url", "http://127.0.0.1:8090"]
      interval: 30s
      timeout: 5s
      start_period: 60s
      start_interval: 2s
  arcane:
    image: ghcr.io/getarcaneapp/manager:${ARCANE_VERSION}
    container_name: arcane
    restart: unless-stopped
    logging: *logging
    mem_limit: 512m
    ports:
      - "127.0.0.1:${ARCANE_PORT}:3552"
${arcane_lan}
    volumes:
      # docker.sock = quyền root trên máy này.
      - /var/run/docker.sock:/var/run/docker.sock
      - ./data/arcane:/app/data
      - ${projects}:${projects}
    environment:
      ARCANE_APP_URL: http://localhost:${ARCANE_PORT}
      ARCANE_ENCRYPTION_KEY: \${ARCANE_ENCRYPTION_KEY}
      ARCANE_DEFAULT_ADMIN_PASSWORD: \${ARCANE_PASSWORD}
      ARCANE_ADMIN_STATIC_API_KEY: \${ARCANE_API_KEY}
      ARCANE_PROJECTS_DIRECTORY: ${projects}
      ARCANE_ANALYTICS_ENABLED: "false"
      TZ: Asia/Ho_Chi_Minh
    healthcheck:
      test: ["CMD", "./arcane", "health", "--timeout", "2s"]
      interval: 30s
      timeout: 5s
      start_period: 60s
      start_interval: 2s
YAML
    beszel_agent_service
  } | sed '/^$/d' >"${dir}/compose.yaml"

  step "Khởi động hub"
  pull
  dc up -d --wait --wait-timeout 180 beszel arcane

  step "Theo dõi chính VM này"
  beszel_login
  if [[ -z "${BESZEL_TOKEN}" ]]; then
    BESZEL_KEY="$(beszel_api /api/beszel/info | jq -r .key)"
    BESZEL_TOKEN="$(beszel_api '/api/beszel/universal-token?enable=1&permanent=1' | jq -r .token)"
    [[ "${BESZEL_KEY}" == ssh-* && "${BESZEL_TOKEN}" != null ]] || die "Beszel không trả về key/token."
    sed -i -e "s|^BESZEL_KEY=.*|BESZEL_KEY=\"${BESZEL_KEY}\"|" -e "s|^BESZEL_TOKEN=.*|BESZEL_TOKEN=${BESZEL_TOKEN}|" "${dir}/.env"
    export BESZEL_KEY BESZEL_TOKEN
  fi
  seed_fingerprint
  dc up -d beszel-agent
  wait_agent beszel-agent

  echo hub >"${dir}/role"
  if [[ ! "${BASH_SOURCE[0]}" -ef "${dir}/bootstrap.sh" ]]; then install -m 700 "${BASH_SOURCE[0]}" "${dir}/bootstrap.sh"; fi
  if [[ -d /etc/cron.d ]]; then
    echo "15 4 * * 0 root bash ${dir}/bootstrap.sh backup >>/var/log/monitoring-backup.log 2>&1" >/etc/cron.d/monitoring
    chmod 644 /etc/cron.d/monitoring
  fi

  cat <<DONE

Hub đã chạy. Từ máy của bạn:
  ssh -p <CỔNG_SSH> -N -L ${BESZEL_PORT}:127.0.0.1:${BESZEL_PORT} -L ${ARCANE_PORT}:127.0.0.1:${ARCANE_PORT} deploy@<IP>
  Beszel  http://localhost:${BESZEL_PORT}
  Arcane  http://localhost:${ARCANE_PORT}
Tài khoản:      sudo bash ${dir}/bootstrap.sh password
Thêm VM khác:   sudo bash ${dir}/bootstrap.sh join
Bật cảnh báo:   sudo TELEGRAM_BOT_TOKEN=... TELEGRAM_CHAT_ID=... bash ${dir}/bootstrap.sh alerts
DONE
}

make_join_code() {
  need_hub
  load_env
  [[ -n "${BIND_IP}" ]] || die "Hub không có IP mạng riêng nên VM khác không kết nối tới được."
  local arcane_token
  # Token Arcane dùng được một lần, vì nó cho phép điều khiển Docker.
  arcane_token="$(curl -fsS -X POST "http://127.0.0.1:${ARCANE_PORT}/api/enrollment-tokens" \
    -H @<(echo "X-Api-Key: ${ARCANE_API_KEY}") -H 'Content-Type: application/json' \
    -d "{\"name\":\"join-$(date +%Y%m%d-%H%M%S)\",\"maxUses\":1}" | jq -r .data.token)"
  [[ "${arcane_token}" == arc_* ]] || die "Arcane không trả về token."
  echo "Mở cổng trên firewall/Security List của hub: TCP ${BESZEL_PORT} và ${ARCANE_PORT}, nguồn là IP RIÊNG của VM kia (/32)."
  echo "Rồi chạy trên VM kia (mã là bí mật, dùng cho một VM):"
  echo
  echo "sudo bash bootstrap.sh agent $(printf '%s\n' "${BIND_IP}" "${BESZEL_PORT}" "${ARCANE_PORT}" "${BESZEL_KEY}" "${BESZEL_TOKEN}" "${arcane_token}" | base64 -w0)"
}

install_agent() {
  [[ "${role}" != hub ]] || die "VM này đang là hub, đã tự theo dõi chính nó."
  local fields=()
  if [[ -n "${1:-}" ]]; then
    mapfile -t fields < <(base64 -d <<<"$1" 2>/dev/null || true)
    ((${#fields[@]} == 6)) && private_ip "${fields[0]}" && [[ "${fields[1]}${fields[2]}" =~ ^[0-9]+$ && "${fields[3]}" == ssh-* ]] ||
      die "Mã tham gia không hợp lệ. Lấy mã trên hub: sudo bash bootstrap.sh join"
    local url
    for url in "http://${fields[0]}:${fields[1]}/" "http://${fields[0]}:${fields[2]}/api/health"; do
      curl -fsS -m 8 -o /dev/null "${url}" || die "Không tới được ${url}. Kiểm tra Security List/firewall của hub cho phép IP riêng của VM này."
    done
    mkdir -p "${dir}"
    cat >"${dir}/.env" <<ENV
HUB_URL=http://${fields[0]}:${fields[1]}
ARCANE_URL=http://${fields[0]}:${fields[2]}
BESZEL_KEY="${fields[3]}"
BESZEL_TOKEN=${fields[4]}
ARCANE_TOKEN=${fields[5]}
SYSTEM_NAME=$(hostname)
ENV
  elif [[ "${role}" != agent ]]; then
    die "Dùng: sudo bash bootstrap.sh agent <mã tham gia>"
  fi # đã là agent mà không có mã: chỉ cập nhật phiên bản
  mkdir -p "${dir}/data/beszel-agent" "${dir}/data/arcane-agent" "${projects}"
  seed_fingerprint
  load_env
  {
    compose_head
    beszel_agent_service
    cat <<YAML
  arcane-agent:
    image: ghcr.io/getarcaneapp/agent:${ARCANE_VERSION}
    container_name: arcane-agent
    restart: unless-stopped
    logging: *logging
    mem_limit: 256m
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      # Giữ khoá của agent sau khi đăng ký; mất thư mục này phải xin mã mới.
      - ./data/arcane-agent:/app/data
      - ${projects}:${projects}
    environment:
      ARCANE_AGENT: "true"
      ARCANE_AGENT_TRANSPORT: auto
      ARCANE_AGENT_TOKEN: \${ARCANE_TOKEN}
      ARCANE_MANAGER_API_URL: \${ARCANE_URL}
      ARCANE_PROJECTS_DIRECTORY: ${projects}
      TZ: Asia/Ho_Chi_Minh
    healthcheck:
      test: ["CMD", "./arcane-agent", "health", "--timeout", "2s"]
      interval: 30s
      timeout: 5s
      start_period: 60s
      start_interval: 2s
YAML
  } >"${dir}/compose.yaml"
  step "Khởi động agent"
  pull
  dc up -d --wait --wait-timeout 120
  wait_agent beszel-agent
  echo agent >"${dir}/role"
  if [[ ! "${BASH_SOURCE[0]}" -ef "${dir}/bootstrap.sh" ]]; then install -m 700 "${BASH_SOURCE[0]}" "${dir}/bootstrap.sh"; fi
  echo "Xong. Kiểm tra trên hub: sudo bash ${dir}/bootstrap.sh status"
}

set_alerts() {
  need_hub
  beszel_login
  local user settings id systems url result
  user="$(beszel_api "/api/collections/users/records?perPage=1" | jq -r '.items[0].id')"
  if [[ -n "${ALERT_URL:-}" || (-n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}") ]]; then
    url="${ALERT_URL:-telegram://${TELEGRAM_BOT_TOKEN}@telegram?chats=${TELEGRAM_CHAT_ID}}"
    result="$(jq -n --rawfile u <(printf '%s' "${url}") '{url: $u}' | beszel_api /api/beszel/test-notification -X POST -d @- | jq -r '.err')"
    [[ "${result}" == false ]] || die "Telegram từ chối: ${result}. Kiểm tra token, chat_id, và đã nhắn cho bot ít nhất một tin."
    # Bản ghi mới luôn bị hub đặt về mặc định, nên phải tạo trước rồi mới cập nhật.
    id="$(beszel_api "/api/collections/user_settings/records?perPage=1" | jq -r '.items[0].id // empty')"
    if [[ -z "${id}" ]]; then
      id="$(beszel_api /api/collections/user_settings/records -X POST -d "{\"user\":\"${user}\",\"settings\":{}}" | jq -r .id)"
    fi
    # Đọc từng bản ghi chỉ superuser mới được, nên lấy qua danh sách.
    settings="$(beszel_api "/api/collections/user_settings/records?perPage=1" |
      jq -c --rawfile u <(printf '%s' "${url}") '{settings: ((.items[0].settings // {}) + {webhooks: [$u]})}')"
    beszel_api "/api/collections/user_settings/records/${id}" -X PATCH -d @- <<<"${settings}" |
      jq -e '.settings.webhooks | length == 1' >/dev/null || die "Beszel không lưu được kênh thông báo."
    echo "Đã gửi tin thử và lưu kênh thông báo."
  else
    echo "Không có TELEGRAM_* hay ALERT_URL: giữ nguyên kênh thông báo hiện tại."
  fi
  systems="$(beszel_api "/api/collections/systems/records?perPage=200" | jq -c '[.items[].id]')"
  [[ "${systems}" != "[]" ]] || die "Chưa có VM nào."
  # tên, ngưỡng (%), kéo dài bao nhiêu phút
  while read -r name value min; do
    jq -nc --arg n "${name}" --argjson v "${value}" --argjson m "${min}" --argjson s "${systems}" \
      '{name: $n, value: $v, min: $m, systems: $s, overwrite: true}' |
      beszel_api /api/beszel/user-alerts -X POST -d @- -o /dev/null
    echo "  ${name}: ngưỡng ${value}, ${min} phút"
  done <<'ALERTS'
Status 0 3
CPU 90 10
Memory 90 10
Disk 85 10
ALERTS
  echo "Đã bật cảnh báo cho $(jq length <<<"${systems}") VM."
}

backup() {
  need_hub
  mkdir -p "${dir}/backups"
  local out
  out="${dir}/backups/monitoring-$(date +%Y%m%d-%H%M%S).tgz"
  # SQLite: dừng vài giây để file nhất quán.
  trap 'dc start beszel arcane >/dev/null 2>&1 || true' EXIT
  dc stop beszel arcane
  tar -C "${dir}" -czf "${out}" .env role compose.yaml data
  find "${dir}/backups" -name 'monitoring-*.tgz' | sort -r | tail -n +5 | xargs -r rm --
  echo "Đã tạo ${out} (chứa secret, giữ 4 bản gần nhất). Chép một bản ra ngoài VM."
}

status() {
  [[ -n "${role}" ]] || die "Máy này chưa cài monitoring."
  dc ps --format 'table {{.Name}}\t{{.Status}}'
  if [[ "${role}" == hub ]]; then
    beszel_login
    echo
    echo "Beszel:"
    beszel_api "/api/collections/systems/records?perPage=200" |
      jq -r '.items[] | "  \(.name)  \(.status)  CPU \(.info.cpu // "-")%  RAM \(.info.mp // "-")%  đĩa \(.info.dp // "-")%"'
    echo "Arcane:"
    curl -fsS -H @<(echo "X-Api-Key: ${ARCANE_API_KEY}") "http://127.0.0.1:${ARCANE_PORT}/api/agents" | jq -r '.data[] | "  \(.name)  \(.status)"'
  fi
}

case "${cmd}" in
  hub) install_hub ;;
  join) make_join_code ;;
  alerts) set_alerts ;;
  agent) install_agent "${2:-}" ;;
  backup) backup ;;
  status) status ;;
  password)
    need_hub
    load_env
    printf 'Beszel  %s / %s\nArcane  arcane / %s\n' "${BESZEL_EMAIL}" "${BESZEL_PASSWORD}" "${ARCANE_PASSWORD}"
    echo "Đổi mật khẩu Arcane và bật passkey/MFA ngay sau lần đăng nhập đầu."
    ;;
esac
