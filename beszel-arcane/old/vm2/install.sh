#!/usr/bin/env bash
# Cai Beszel Agent + Arcane Agent tren VM2.
# Can dien .env truoc (copy tu .env.example):
#   BESZEL_KEY / BESZEL_TOKEN  : lay tu Beszel Hub -> Add System (VM2)
#   ARCANE_AGENT_TOKEN         : lay tu Arcane -> Agents -> Add Agent
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "LOI: $*" >&2; exit 1; }

command -v docker >/dev/null || fail "chua co Docker. Cai Docker Engine + Compose plugin truoc."
docker compose version >/dev/null 2>&1 || fail "chua co Docker Compose plugin (docker compose)."
docker info >/dev/null 2>&1 || fail "khong ket noi duoc Docker daemon (user chua trong group docker, hoac daemon chua chay)."
command -v curl >/dev/null || fail "chua co curl."

ARCH="$(uname -m)"
case "$ARCH" in
  aarch64|arm64|x86_64) ;;
  *) fail "kien truc $ARCH khong nam trong danh sach image ho tro (arm64/amd64)." ;;
esac

[ -f .env ] || fail "chua co .env. Chay: cp .env.example .env && chmod 600 .env, dien 3 token roi chay lai."
# shellcheck disable=SC1091
set -a; . ./.env; set +a
[ -n "${VM1_PRIVATE_IP:-}" ] || fail "VM1_PRIVATE_IP trong .env dang trong."
[ -n "${BESZEL_KEY:-}" ] || fail "BESZEL_KEY trong .env dang trong (Beszel Hub -> Add System)."
[ -n "${BESZEL_TOKEN:-}" ] || fail "BESZEL_TOKEN trong .env dang trong (Beszel Hub -> Add System)."
[ -n "${ARCANE_AGENT_TOKEN:-}" ] || fail "ARCANE_AGENT_TOKEN trong .env dang trong (Arcane -> Agents -> Add Agent)."

echo "Kiem tra ket noi toi VM1 ($VM1_PRIVATE_IP) qua private IP..."
curl -fsS -o /dev/null --connect-timeout 5 "http://$VM1_PRIVATE_IP:8090/" \
  || fail "khong toi duoc Beszel Hub http://$VM1_PRIVATE_IP:8090 - VM1 da chay vm1/install.sh chua? Cung VCN/subnet chua?"
curl -fsS -o /dev/null --connect-timeout 5 "http://$VM1_PRIVATE_IP:3552/api/health" \
  || fail "khong toi duoc Arcane Manager http://$VM1_PRIVATE_IP:3552"

mkdir -p data/beszel-agent data/beszel_socket data/arcane-agent
if [ ! -d /opt/docker ]; then
  echo "Tao /opt/docker (can sudo, se hoi mat khau neu co)..."
  sudo mkdir -p /opt/docker
  sudo chown "$(id -u):$(id -g)" /opt/docker
fi

docker compose config -q

echo "Pull image (pin version: Beszel 0.21.2, Arcane v3.3.1)..."
docker compose pull

echo "Start 2 agent..."
docker compose up -d

sleep 5
docker compose ps
cat <<'NEXT'

Xong VM2. Kiem tra:
  - Beszel (http://localhost:8090 qua SSH tunnel): system VM2 chuyen sang up sau vai giay.
  - Arcane (http://localhost:3552 qua SSH tunnel): Agents -> oracle-a1-free-2 trang thai Online.
  - Log neu chua len: docker compose logs --tail=50
NEXT
