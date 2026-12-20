#!/usr/bin/env bash
# Ảnh chụp tải hiện tại của VPS, container, Postgres, Redis.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
section() { printf '\n== %s\n' "$*"; }

section "VPS: $(nproc) CPU"
uptime
free -h
df -h "${ROOT}" | tail -2
if [[ -r /proc/pressure/cpu ]]; then
  echo "Nghẽn tài nguyên (PSI, % thời gian có tiến trình phải chờ trong 60s):"
  for r in cpu memory io; do printf '  %-7s %s\n' "$r" "$(awk '/^some/ {print $3}' "/proc/pressure/$r")"; done
fi

section "Container ${PROJECT}"
mapfile -t names < <(docker ps --filter "label=com.docker.compose.project=${PROJECT}-production" --format '{{.Names}}')
if ((${#names[@]})); then
  docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.PIDs}}' "${names[@]}"
  echo "Số lần tự khởi động lại / bị OOM:"
  docker inspect -f '  {{.Name}} restart={{.RestartCount}} oom={{.State.OOMKilled}}' "${names[@]}"
fi

if enabled postgres; then
  section "Postgres"
  pg_exec 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -P pager=off' <<'SQL'
SELECT pg_size_pretty(pg_database_size(current_database())) AS dung_luong,
       (SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend') AS ket_noi,
       current_setting('max_connections') AS toi_da,
       (SELECT round(100.0 * blks_hit / nullif(blks_hit + blks_read, 0), 1) FROM pg_stat_database WHERE datname = current_database()) AS cache_hit_pct;
SELECT pid, state, date_trunc('second', now() - query_start) AS da_chay, left(query, 80) AS cau_lenh
FROM pg_stat_activity
WHERE state <> 'idle' AND pid <> pg_backend_pid() AND now() - query_start > interval '5 seconds'
ORDER BY query_start;
SQL
fi

if enabled redis; then
  section "Redis"
  docker exec "${PROJECT}-redis" sh -c 'export REDISCLI_AUTH="$REDIS_PASSWORD"; redis-cli info memory; redis-cli info stats; redis-cli info clients' |
    tr -d '\r' | grep -E '^(used_memory_human|maxmemory_human|evicted_keys|keyspace_hits|keyspace_misses|connected_clients|instantaneous_ops_per_sec):'
fi

if enabled minio; then
  section "MinIO"
  docker exec "${PROJECT}-minio" du -sh /data
fi
