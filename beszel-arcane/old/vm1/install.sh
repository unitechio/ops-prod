#!/usr/bin/env bash
# Cai Beszel Hub + Arcane Manager tren VM1. Chay lai nhieu lan van an toan:
# .env da co thi giu nguyen (khong sinh lai encryption key).
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "LOI: $*" >&2; exit 1; }

# --- Preflight: kiem tra truoc khi thay doi bat cu thu gi ---
command -v docker >/dev/null || fail "chua co Docker. Cai Docker Engine + Compose plugin truoc."
docker compose version >/dev/null 2>&1 || fail "chua co Docker Compose plugin (docker compose)."
docker info >/dev/null 2>&1 || fail "khong ket noi duoc Docker daemon (user chua trong group docker, hoac daemon chua chay)."
command -v openssl >/dev/null || fail "chua co openssl."
command -v curl >/dev/null || fail "chua co curl."

ARCH="$(uname -m)"
case "$ARCH" in
  aarch64|arm64|x86_64) ;;
  *) fail "kien truc $ARCH khong nam trong danh sach image ho tro (arm64/amd64)." ;;
esac

# --- .env: chi sinh khi chua co ---
if [ ! -f .env ]; then
  umask 077
  cat > .env <<EOF
VM1_PRIVATE_IP=10.0.0.249
PUID=$(id -u)
PGID=$(id -g)
ARCANE_ENCRYPTION_KEY=$(openssl rand -hex 32)
BESZEL_KEY=
BESZEL_TOKEN=
EOF
  chmod 600 .env
  echo "Da sinh .env (chmod 600) voi ARCANE_ENCRYPTION_KEY ngau nhien."
  echo "QUAN TRONG: backup file .env nay. Mat encryption key = mat secret Arcane da luu."
else
  echo ".env da ton tai, giu nguyen."
fi

# shellcheck disable=SC1091
set -a; . ./.env; set +a
[ -n "${VM1_PRIVATE_IP:-}" ] || fail "VM1_PRIVATE_IP trong .env dang trong."
[ -n "${ARCANE_ENCRYPTION_KEY:-}" ] || fail "ARCANE_ENCRYPTION_KEY trong .env dang trong."
if ! ip -o addr show 2>/dev/null | grep -qw "$VM1_PRIVATE_IP"; then
  fail "VM1_PRIVATE_IP=$VM1_PRIVATE_IP khong phai IP cua may nay. Sua .env cho dung private IP roi chay lai."
fi

# --- Thu muc du lieu + projects ---
mkdir -p data/beszel data/beszel_socket data/beszel-agent data/arcane
if [ ! -d /opt/docker ]; then
  echo "Tao /opt/docker (can sudo, se hoi mat khau neu co)..."
  sudo mkdir -p /opt/docker
  sudo chown "$(id -u):$(id -g)" /opt/docker
fi

# --- Validate compose truoc khi start ---
docker compose config -q

echo "Pull image (pin version: Beszel 0.21.2, Arcane v3.3.1)..."
docker compose pull beszel arcane

echo "Start Beszel Hub + Arcane Manager..."
docker compose up -d beszel arcane

echo "Cho healthcheck..."
for i in $(seq 1 30); do
  ok=1
  curl -fsS -o /dev/null http://127.0.0.1:8090/ || ok=0
  curl -fsS -o /dev/null http://127.0.0.1:3552/api/health || ok=0
  [ "$ok" = 1 ] && break
  [ "$i" = 30 ] && fail "service chua healthy sau 90s. Xem log: docker compose logs --tail=50"
  sleep 3
done

docker compose ps
cat <<'NEXT'

Xong phan VM1. Buoc tiep theo (tu may cua bro, SSH tunnel):
  ssh -L 8090:127.0.0.1:8090 -L 3552:127.0.0.1:3552 ubuntu@129.221.228.49

1. Beszel: mo http://localhost:8090, tao admin dau tien.
   Add System 2 lan (VM1 va VM2), moi lan copy KEY + TOKEN vao .env tuong ung.
   VM1: Host/IP dien /beszel_socket/beszel.sock
   VM2: Host/IP dien 10.0.0.63 (chi la nhan, agent tu ket noi ve hub)
   Sau khi dien .env tren VM1:  docker compose --profile agent up -d beszel-agent

2. Arcane: mo http://localhost:3552, user: arcane
   Mat khau khoi tao:  docker compose cp arcane:/app/data/initial-admin-password ./initial-admin-password && cat ./initial-admin-password && rm ./initial-admin-password
   Dang nhap xong doi mat khau ngay, bat MFA/passkey.
   Agents -> Add Agent (ten: oracle-a1-free-2) -> copy enrollment token
   -> dien vao vm2/.env (ARCANE_AGENT_TOKEN) roi chay vm2/install.sh tren VM2.
NEXT
