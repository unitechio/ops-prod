#!/usr/bin/env bash
# Backup .env (chua encryption key) + data/ cua Beszel/Arcane.
# Dung service trong luc tar de SQLite nhat quan, xong start lai.
set -euo pipefail
cd "$(dirname "$0")"

restart_services() {
  docker compose start beszel arcane >/dev/null 2>&1 || true
  # Agent chi start lai neu container da tung duoc tao (da Add System xong).
  if docker container inspect beszel-agent >/dev/null 2>&1; then
    docker compose --profile agent start beszel-agent >/dev/null 2>&1 || true
  fi
}

OUT="backup-$(date +%Y%m%d-%H%M%S).tgz"
echo "Stop service..."
docker compose stop beszel arcane
if docker container inspect beszel-agent >/dev/null 2>&1; then
  docker compose --profile agent stop beszel-agent
fi
trap restart_services EXIT
tar czf "$OUT" .env data
chmod 600 "$OUT"
echo "Da tao $OUT (chmod 600, chua secret - cat noi an toan, dung commit len git)."
