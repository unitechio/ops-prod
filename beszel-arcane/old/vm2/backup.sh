#!/usr/bin/env bash
# Backup .env (chua token) + data/ cua 2 agent (gom Arcane agent key).
set -euo pipefail
cd "$(dirname "$0")"

OUT="backup-$(date +%Y%m%d-%H%M%S).tgz"
echo "Stop agent..."
docker compose stop
trap 'docker compose start >/dev/null 2>&1 || true' EXIT
tar czf "$OUT" .env data
chmod 600 "$OUT"
echo "Da tao $OUT (chmod 600, chua secret - cat noi an toan, dung commit len git)."
