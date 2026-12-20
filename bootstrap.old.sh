#!/bin/bash
# =====================================================================
# Bootstrap production stack cho VM Oracle A1 (Ubuntu 24.04 ARM64)
# Caddy (SSL tu dong + can bang tai) + API Go + Web Next.js + Admin
# + PostgreSQL + Redis + MinIO
#
# Cach chay (1 phat):
#   DOMAIN=example.com API_DOMAIN=api.example.com \
#   ADMIN_DOMAIN=admin.example.com MINIO_DOMAIN=files.example.com \
#   bash bootstrap.sh
#
# Tuy chon:
#   API_IMAGE / WEB_IMAGE / ADMIN_IMAGE : image GHCR cua bro
#     (mac dinh dung placeholder whoami de stack chay duoc ngay)
#   STACK_DIR : thu muc cai dat (mac dinh ~/stack-prod)
#   SWAP_GB   : dung luong swap (mac dinh 4)
#
# Bao mat:
#   - Chi mo cong 22/80/443 ra ngoai. Moi service con lai chi noi bo.
#   - Port noi bo doi khoi mac dinh: Postgres 15432, Redis 16379,
#     MinIO 19000/19001, API 18080, Web 13000, Admin 13001.
#   - Mat khau Postgres/Redis/MinIO tu sinh ngau nhien, luu trong .env (600).
#   - Mang backend (db/redis/minio) la internal, khong ra Internet.
#   - Container chay no-new-privileges, drop capabilities, gioi han RAM/log.
# =====================================================================
set -euo pipefail

STACK_DIR="${STACK_DIR:-$HOME/stack-prod}"
SWAP_GB="${SWAP_GB:-4}"
DOMAIN="${DOMAIN:-example.com}"
API_DOMAIN="${API_DOMAIN:-api.$DOMAIN}"
ADMIN_DOMAIN="${ADMIN_DOMAIN:-admin.$DOMAIN}"
MINIO_DOMAIN="${MINIO_DOMAIN:-files.$DOMAIN}"
API_IMAGE="${API_IMAGE:-traefik/whoami:latest}"
WEB_IMAGE="${WEB_IMAGE:-traefik/whoami:latest}"
ADMIN_IMAGE="${ADMIN_IMAGE:-traefik/whoami:latest}"

log() { echo "[bootstrap] $*"; }

# ---------- 1. Swap ----------
if [ ! -f /swapfile ]; then
  log "Tao swap ${SWAP_GB}GB..."
  sudo fallocate -l "${SWAP_GB}G" /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null
  sudo swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
  echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/99-swappiness.conf >/dev/null
  sudo sysctl --system >/dev/null
else
  log "Swap da co, bo qua."
fi

# ---------- 2. Docker ----------
if ! command -v docker >/dev/null 2>&1; then
  log "Cai Docker..."
  sudo apt-get update -qq
  sudo apt-get install -y -qq ca-certificates curl iptables-persistent fail2ban >/dev/null
  sudo install -m 0755 -d /etc/apt/keyrings
  sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  sudo chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
  sudo apt-get update -qq
  sudo apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null
  sudo usermod -aG docker "$USER" || true
else
  log "Docker da co: $(docker --version)"
fi
sudo systemctl enable --now docker >/dev/null 2>&1 || true
sudo systemctl enable --now fail2ban >/dev/null 2>&1 || true
sudo timedatectl set-timezone Asia/Ho_Chi_Minh || true

# ---------- 3. Firewall: chi 22/80/443 ----------
log "Cau hinh iptables (chi mo 22/80/443)..."
for port in 22 80 443; do
  sudo iptables -C INPUT -m state --state NEW -p tcp --dport "$port" -j ACCEPT 2>/dev/null \
    || sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport "$port" -j ACCEPT
done
sudo netfilter-persistent save >/dev/null 2>&1 || true

# ---------- 4. Thu muc + secrets ----------
mkdir -p "$STACK_DIR"
cd "$STACK_DIR"
if [ ! -f .env ]; then
  log "Sinh secrets ngau nhien vao .env..."
  gen() { openssl rand -hex 24; }
  cat > .env <<EOF
DOMAIN=$DOMAIN
API_DOMAIN=$API_DOMAIN
ADMIN_DOMAIN=$ADMIN_DOMAIN
MINIO_DOMAIN=$MINIO_DOMAIN
API_IMAGE=$API_IMAGE
WEB_IMAGE=$WEB_IMAGE
ADMIN_IMAGE=$ADMIN_IMAGE
POSTGRES_DB=app
POSTGRES_USER=app
POSTGRES_PASSWORD=$(gen)
REDIS_PASSWORD=$(gen)
MINIO_ROOT_USER=admin_$(openssl rand -hex 4)
MINIO_ROOT_PASSWORD=$(gen)
EOF
  chmod 600 .env
else
  log ".env da ton tai, giu nguyen secrets cu."
  # Cap nhat domain/image neu truyen vao khac mac dinh
  sed -i "s|^DOMAIN=.*|DOMAIN=$DOMAIN|; s|^API_DOMAIN=.*|API_DOMAIN=$API_DOMAIN|; s|^ADMIN_DOMAIN=.*|ADMIN_DOMAIN=$ADMIN_DOMAIN|; s|^MINIO_DOMAIN=.*|MINIO_DOMAIN=$MINIO_DOMAIN|" .env
fi

# ---------- 5. Caddyfile ----------
cat > Caddyfile <<'EOF'
{
	email admin@{$DOMAIN}
	servers {
		protocols h1 h2 h3
	}
}

(security_headers) {
	header {
		Strict-Transport-Security "max-age=31536000; includeSubDomains"
		X-Content-Type-Options "nosniff"
		X-Frame-Options "SAMEORIGIN"
		Referrer-Policy "strict-origin-when-cross-origin"
		Permissions-Policy "geolocation=(), microphone=(), camera=()"
		-Server
	}
}

# Web chinh - can bang tai round-robin giua cac replica cua web
{$DOMAIN} {
	import security_headers
	encode zstd gzip
	reverse_proxy {
		dynamic a {
			name web
			port 13000
			refresh 5s
		}
		lb_policy round_robin
		health_uri /health
		health_interval 10s
		header_up X-Real-IP {remote_host}
	}
}

# API - can bang tai round-robin giua cac replica cua api
{$API_DOMAIN} {
	import security_headers
	encode zstd gzip
	request_body {
		max_size 25MB
	}
	reverse_proxy {
		dynamic a {
			name api
			port 18080
			refresh 5s
		}
		lb_policy round_robin
		health_uri /health
		health_interval 10s
		header_up X-Real-IP {remote_host}
	}
}

# Admin - chi nen mo khi da co dang nhap o tang ung dung
{$ADMIN_DOMAIN} {
	import security_headers
	encode zstd gzip
	reverse_proxy {
		dynamic a {
			name admin
			port 13001
			refresh 5s
		}
		lb_policy round_robin
		header_up X-Real-IP {remote_host}
	}
}

# MinIO S3 API (upload/download file qua HTTPS)
{$MINIO_DOMAIN} {
	import security_headers
	reverse_proxy minio:19000 {
		header_up X-Real-IP {remote_host}
	}
}
EOF

# ---------- 6. docker-compose.yml ----------
cat > docker-compose.yml <<'EOF'
x-logging: &default-logging
  driver: json-file
  options:
    max-size: "10m"
    max-file: "3"

x-hardening: &hardening
  security_opt:
    - no-new-privileges:true
  restart: unless-stopped
  logging: *default-logging

services:
  caddy:
    image: caddy:2-alpine
    <<: *hardening
    cap_drop:
      - ALL
    cap_add:
      - NET_BIND_SERVICE
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"
    environment:
      DOMAIN: ${DOMAIN}
      API_DOMAIN: ${API_DOMAIN}
      ADMIN_DOMAIN: ${ADMIN_DOMAIN}
      MINIO_DOMAIN: ${MINIO_DOMAIN}
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy_data:/data
      - caddy_config:/config
    networks: [edge, app]
    mem_limit: 256m

  api:
    image: ${API_IMAGE}
    <<: *hardening
    # Placeholder whoami: khi thay image Go that, XOA dong command nay
    command: ["-port=18080"]
    environment:
      PORT: "18080"
      DATABASE_URL: postgres://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:15432/${POSTGRES_DB}?sslmode=disable
      REDIS_ADDR: redis:16379
      REDIS_PASSWORD: ${REDIS_PASSWORD}
      MINIO_ENDPOINT: minio:19000
      MINIO_ACCESS_KEY: ${MINIO_ROOT_USER}
      MINIO_SECRET_KEY: ${MINIO_ROOT_PASSWORD}
      MINIO_USE_SSL: "false"
    depends_on:
      postgres:
        condition: service_healthy
      redis:
        condition: service_healthy
      minio:
        condition: service_healthy
    networks: [app, backend]
    deploy:
      replicas: 2
    mem_limit: 768m

  web:
    image: ${WEB_IMAGE}
    <<: *hardening
    # Placeholder whoami: khi thay image Next.js that, XOA dong command nay
    command: ["-port=13000"]
    environment:
      NODE_ENV: production
      PORT: "13000"
      HOSTNAME: "0.0.0.0"
      API_INTERNAL_URL: http://api:18080
      NEXT_PUBLIC_API_URL: https://${API_DOMAIN}
    networks: [app]
    deploy:
      replicas: 2
    mem_limit: 768m

  admin:
    image: ${ADMIN_IMAGE}
    <<: *hardening
    # Placeholder whoami: khi thay image Admin that, XOA dong command nay
    command: ["-port=13001"]
    environment:
      NODE_ENV: production
      PORT: "13001"
      HOSTNAME: "0.0.0.0"
      API_INTERNAL_URL: http://api:18080
    networks: [app]
    mem_limit: 512m

  postgres:
    image: postgres:16-alpine
    <<: *hardening
    command: ["postgres", "-p", "15432", "-c", "shared_buffers=256MB", "-c", "max_connections=100"]
    environment:
      POSTGRES_DB: ${POSTGRES_DB}
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      PGPORT: "15432"
    volumes:
      - postgres_data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -p 15432 -U ${POSTGRES_USER} -d ${POSTGRES_DB}"]
      interval: 10s
      timeout: 5s
      retries: 5
    networks: [backend]
    mem_limit: 1280m

  redis:
    image: redis:7-alpine
    <<: *hardening
    command: >
      redis-server --port 16379 --requirepass ${REDIS_PASSWORD}
      --appendonly yes --maxmemory 384mb --maxmemory-policy allkeys-lru
      --protected-mode yes
    volumes:
      - redis_data:/data
    healthcheck:
      test: ["CMD-SHELL", "redis-cli -p 16379 -a $$REDIS_PASSWORD ping | grep PONG"]
      interval: 10s
      timeout: 5s
      retries: 5
    environment:
      REDIS_PASSWORD: ${REDIS_PASSWORD}
    networks: [backend]
    mem_limit: 512m

  minio:
    image: minio/minio:latest
    <<: *hardening
    command: server /data --address ":19000" --console-address ":19001"
    environment:
      MINIO_ROOT_USER: ${MINIO_ROOT_USER}
      MINIO_ROOT_PASSWORD: ${MINIO_ROOT_PASSWORD}
      MINIO_BROWSER_REDIRECT_URL: https://${MINIO_DOMAIN}
    volumes:
      - minio_data:/data
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:19000/minio/health/live"]
      interval: 15s
      timeout: 5s
      retries: 5
    networks: [app, backend]
    mem_limit: 768m

networks:
  edge:
  app:
  backend:
    internal: true

volumes:
  caddy_data:
  caddy_config:
  postgres_data:
  redis_data:
  minio_data:
EOF

# ---------- 7. Backup script ----------
cat > backup.sh <<'EOF'
#!/bin/bash
# Backup Postgres hang ngay, giu 7 ban. Them vao crontab: 0 3 * * * ~/stack-prod/backup.sh
set -euo pipefail
cd "$(dirname "$0")"
set -a; . ./.env; set +a
mkdir -p backups
docker compose exec -T postgres pg_dump -p 15432 -U "$POSTGRES_USER" "$POSTGRES_DB" \
  | gzip > "backups/db-$(date +%F-%H%M).sql.gz"
ls -t backups/db-*.sql.gz | tail -n +8 | xargs -r rm --
echo "Backup xong: $(ls -t backups | head -1)"
EOF
chmod +x backup.sh

# ---------- 8. Khoi dong ----------
log "Khoi dong stack..."
sudo docker compose up -d
sleep 5
sudo docker compose ps

cat <<EOF

=====================================================================
XONG. Stack dang chay tai $STACK_DIR
  Web   : https://$DOMAIN
  API   : https://$API_DOMAIN
  Admin : https://$ADMIN_DOMAIN
  MinIO : https://$MINIO_DOMAIN  (S3 API; console noi bo cong 19001)
Secrets nam trong $STACK_DIR/.env (quyen 600) - KHONG chia se file nay.

Luu y:
1. Tro DNS A cua 4 domain ve IP VM thi Caddy moi xin duoc SSL.
2. API/Web/Admin dang la placeholder whoami. Thay image that:
   sua API_IMAGE/WEB_IMAGE/ADMIN_IMAGE trong .env roi chay lai bootstrap
   hoac: docker compose pull && docker compose up -d
   Image Go nghe cong 18080, Next.js nghe 13000, Admin 13001,
   va API/Web can endpoint GET /health tra 200 de can bang tai dung.
3. Service goi nhau bang ten container + port noi bo:
   postgres:15432, redis:16379, minio:19000, api:18080.
4. Backup DB: ./backup.sh (nen dat cron 3h sang).
=====================================================================
EOF
#!/bin/bash
# =====================================================================
# Bootstrap production stack cho VM Oracle A1 (Ubuntu 24.04 ARM64)
# Caddy (SSL tu dong + can bang tai) + API Go + Web Next.js + Admin
# + PostgreSQL + Redis + MinIO
#
# Cach chay (1 phat):
#   DOMAIN=example.com API_DOMAIN=api.example.com \
#   ADMIN_DOMAIN=admin.example.com MINIO_DOMAIN=files.example.com \
#   bash bootstrap.sh
#
# Tuy chon:
#   API_IMAGE / WEB_IMAGE / ADMIN_IMAGE : image GHCR cua bro
#     (mac dinh dung placeholder whoami de stack chay duoc ngay)
#   STACK_DIR : thu muc cai dat (mac dinh ~/stack-prod)
#   SWAP_GB   : dung luong swap (mac dinh 4)
#
# Bao mat:
#   - Chi mo cong 22/80/443 ra ngoai. Moi service con lai chi noi bo.
#   - Port noi bo doi khoi mac dinh: Postgres 15432, Redis 16379,
#     MinIO 19000/19001, API 18080, Web 13000, Admin 13001.
#   - Mat khau Postgres/Redis/MinIO tu sinh ngau nhien, luu trong .env (600).
#   - Mang backend (db/redis/minio) la internal, khong ra Internet.
#   - Container chay no-new-privileges, drop capabilities, gioi han RAM/log.
# =====================================================================
set -euo pipefail

STACK_DIR="${STACK_DIR:-$HOME/stack-prod}"
SWAP_GB="${SWAP_GB:-4}"
DOMAIN="${DOMAIN:-example.com}"
API_DOMAIN="${API_DOMAIN:-api.$DOMAIN}"
ADMIN_DOMAIN="${ADMIN_DOMAIN:-admin.$DOMAIN}"
MINIO_DOMAIN="${MINIO_DOMAIN:-files.$DOMAIN}"
API_IMAGE="${API_IMAGE:-traefik/whoami:latest}"
WEB_IMAGE="${WEB_IMAGE:-traefik/whoami:latest}"
ADMIN_IMAGE="${ADMIN_IMAGE:-traefik/whoami:latest}"

log() { echo "[bootstrap] $*"; }

# ---------- 1. Swap ----------
if [ ! -f /swapfile ]; then
  log "Tao swap ${SWAP_GB}GB..."
  sudo fallocate -l "${SWAP_GB}G" /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null
  sudo swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
  echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/99-swappiness.conf >/dev/null
  sudo sysctl --system >/dev/null
else
  log "Swap da co, bo qua."
fi

# ---------- 2. Docker ----------
if ! command -v docker >/dev/null 2>&1; then
  log "Cai Docker..."
  sudo apt-get update -qq
  sudo apt-get install -y -qq ca-certificates curl iptables-persistent fail2ban >/dev/null
  sudo install -m 0755 -d /etc/apt/keyrings
  sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  sudo chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
  sudo apt-get update -qq
  sudo apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null
  sudo usermod -aG docker "$USER" || true
else
  log "Docker da co: $(docker --version)"
fi
sudo systemctl enable --now docker >/dev/null 2>&1 || true
sudo systemctl enable --now fail2ban >/dev/null 2>&1 || true
sudo timedatectl set-timezone Asia/Ho_Chi_Minh || true

# ---------- 3. Firewall: chi 22/80/443 ----------
log "Cau hinh iptables (chi mo 22/80/443)..."
for port in 22 80 443; do
  sudo iptables -C INPUT -m state --state NEW -p tcp --dport "$port" -j ACCEPT 2>/dev/null \
    || sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport "$port" -j ACCEPT
done
sudo netfilter-persistent save >/dev/null 2>&1 || true

# ---------- 4. Thu muc + secrets ----------
mkdir -p "$STACK_DIR"
cd "$STACK_DIR"
if [ ! -f .env ]; then
  log "Sinh secrets ngau nhien vao .env..."
  gen() { openssl rand -hex 24; }
  cat > .env <<EOF
DOMAIN=$DOMAIN
API_DOMAIN=$API_DOMAIN
ADMIN_DOMAIN=$ADMIN_DOMAIN
MINIO_DOMAIN=$MINIO_DOMAIN
API_IMAGE=$API_IMAGE
WEB_IMAGE=$WEB_IMAGE
ADMIN_IMAGE=$ADMIN_IMAGE
POSTGRES_DB=app
POSTGRES_USER=app
POSTGRES_PASSWORD=$(gen)
REDIS_PASSWORD=$(gen)
MINIO_ROOT_USER=admin_$(openssl rand -hex 4)
MINIO_ROOT_PASSWORD=$(gen)
EOF
  chmod 600 .env
else
  log ".env da ton tai, giu nguyen secrets cu."
  # Cap nhat domain/image neu truyen vao khac mac dinh
  sed -i "s|^DOMAIN=.*|DOMAIN=$DOMAIN|; s|^API_DOMAIN=.*|API_DOMAIN=$API_DOMAIN|; s|^ADMIN_DOMAIN=.*|ADMIN_DOMAIN=$ADMIN_DOMAIN|; s|^MINIO_DOMAIN=.*|MINIO_DOMAIN=$MINIO_DOMAIN|" .env
fi

# ---------- 5. Caddyfile ----------
cat > Caddyfile <<'EOF'
{
	email admin@{$DOMAIN}
	servers {
		protocols h1 h2 h3
	}
}

(security_headers) {
	header {
		Strict-Transport-Security "max-age=31536000; includeSubDomains"
		X-Content-Type-Options "nosniff"
		X-Frame-Options "SAMEORIGIN"
		Referrer-Policy "strict-origin-when-cross-origin"
		Permissions-Policy "geolocation=(), microphone=(), camera=()"
		-Server
	}
}

# Web chinh - can bang tai round-robin giua cac replica cua web
{$DOMAIN} {
	import security_headers
	encode zstd gzip
	reverse_proxy {
		dynamic a {
			name web
			port 13000
			refresh 5s
		}
		lb_policy round_robin
		health_uri /health
		health_interval 10s
		header_up X-Real-IP {remote_host}
	}
}

# API - can bang tai round-robin giua cac replica cua api
{$API_DOMAIN} {
	import security_headers
	encode zstd gzip
	request_body {
		max_size 25MB
	}
	reverse_proxy {
		dynamic a {
			name api
			port 18080
			refresh 5s
		}
		lb_policy round_robin
		health_uri /health
		health_interval 10s
		header_up X-Real-IP {remote_host}
	}
}

# Admin - chi nen mo khi da co dang nhap o tang ung dung
{$ADMIN_DOMAIN} {
	import security_headers
	encode zstd gzip
	reverse_proxy {
		dynamic a {
			name admin
			port 13001
			refresh 5s
		}
		lb_policy round_robin
		header_up X-Real-IP {remote_host}
	}
}

# MinIO S3 API (upload/download file qua HTTPS)
{$MINIO_DOMAIN} {
	import security_headers
	reverse_proxy minio:19000 {
		header_up X-Real-IP {remote_host}
	}
}
EOF

# ---------- 6. docker-compose.yml ----------
cat > docker-compose.yml <<'EOF'
x-logging: &default-logging
  driver: json-file
  options:
    max-size: "10m"
    max-file: "3"

x-hardening: &hardening
  security_opt:
    - no-new-privileges:true
  restart: unless-stopped
  logging: *default-logging

services:
  caddy:
    image: caddy:2-alpine
    <<: *hardening
    cap_drop:
      - ALL
    cap_add:
      - NET_BIND_SERVICE
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"
    environment:
      DOMAIN: ${DOMAIN}
      API_DOMAIN: ${API_DOMAIN}
      ADMIN_DOMAIN: ${ADMIN_DOMAIN}
      MINIO_DOMAIN: ${MINIO_DOMAIN}
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy_data:/data
      - caddy_config:/config
    networks: [edge, app]
    mem_limit: 256m

  api:
    image: ${API_IMAGE}
    <<: *hardening
    # Placeholder whoami: khi thay image Go that, XOA dong command nay
    command: ["-port=18080"]
    environment:
      PORT: "18080"
      DATABASE_URL: postgres://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:15432/${POSTGRES_DB}?sslmode=disable
      REDIS_ADDR: redis:16379
      REDIS_PASSWORD: ${REDIS_PASSWORD}
      MINIO_ENDPOINT: minio:19000
      MINIO_ACCESS_KEY: ${MINIO_ROOT_USER}
      MINIO_SECRET_KEY: ${MINIO_ROOT_PASSWORD}
      MINIO_USE_SSL: "false"
    depends_on:
      postgres:
        condition: service_healthy
      redis:
        condition: service_healthy
      minio:
        condition: service_healthy
    networks: [app, backend]
    deploy:
      replicas: 2
    mem_limit: 768m

  web:
    image: ${WEB_IMAGE}
    <<: *hardening
    # Placeholder whoami: khi thay image Next.js that, XOA dong command nay
    command: ["-port=13000"]
    environment:
      NODE_ENV: production
      PORT: "13000"
      HOSTNAME: "0.0.0.0"
      API_INTERNAL_URL: http://api:18080
      NEXT_PUBLIC_API_URL: https://${API_DOMAIN}
    networks: [app]
    deploy:
      replicas: 2
    mem_limit: 768m

  admin:
    image: ${ADMIN_IMAGE}
    <<: *hardening
    # Placeholder whoami: khi thay image Admin that, XOA dong command nay
    command: ["-port=13001"]
    environment:
      NODE_ENV: production
      PORT: "13001"
      HOSTNAME: "0.0.0.0"
      API_INTERNAL_URL: http://api:18080
    networks: [app]
    mem_limit: 512m

  postgres:
    image: postgres:16-alpine
    <<: *hardening
    command: ["postgres", "-p", "15432", "-c", "shared_buffers=256MB", "-c", "max_connections=100"]
    environment:
      POSTGRES_DB: ${POSTGRES_DB}
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      PGPORT: "15432"
    volumes:
      - postgres_data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -p 15432 -U ${POSTGRES_USER} -d ${POSTGRES_DB}"]
      interval: 10s
      timeout: 5s
      retries: 5
    networks: [backend]
    mem_limit: 1280m

  redis:
    image: redis:7-alpine
    <<: *hardening
    command: >
      redis-server --port 16379 --requirepass ${REDIS_PASSWORD}
      --appendonly yes --maxmemory 384mb --maxmemory-policy allkeys-lru
      --protected-mode yes
    volumes:
      - redis_data:/data
    healthcheck:
      test: ["CMD-SHELL", "redis-cli -p 16379 -a $$REDIS_PASSWORD ping | grep PONG"]
      interval: 10s
      timeout: 5s
      retries: 5
    environment:
      REDIS_PASSWORD: ${REDIS_PASSWORD}
    networks: [backend]
    mem_limit: 512m

  minio:
    image: minio/minio:latest
    <<: *hardening
    command: server /data --address ":19000" --console-address ":19001"
    environment:
      MINIO_ROOT_USER: ${MINIO_ROOT_USER}
      MINIO_ROOT_PASSWORD: ${MINIO_ROOT_PASSWORD}
      MINIO_BROWSER_REDIRECT_URL: https://${MINIO_DOMAIN}
    volumes:
      - minio_data:/data
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:19000/minio/health/live"]
      interval: 15s
      timeout: 5s
      retries: 5
    networks: [app, backend]
    mem_limit: 768m

networks:
  edge:
  app:
  backend:
    internal: true

volumes:
  caddy_data:
  caddy_config:
  postgres_data:
  redis_data:
  minio_data:
EOF

# ---------- 7. Backup script ----------
cat > backup.sh <<'EOF'
#!/bin/bash
# Backup Postgres hang ngay, giu 7 ban. Them vao crontab: 0 3 * * * ~/stack-prod/backup.sh
set -euo pipefail
cd "$(dirname "$0")"
set -a; . ./.env; set +a
mkdir -p backups
docker compose exec -T postgres pg_dump -p 15432 -U "$POSTGRES_USER" "$POSTGRES_DB" \
  | gzip > "backups/db-$(date +%F-%H%M).sql.gz"
ls -t backups/db-*.sql.gz | tail -n +8 | xargs -r rm --
echo "Backup xong: $(ls -t backups | head -1)"
EOF
chmod +x backup.sh

# ---------- 8. Khoi dong ----------
log "Khoi dong stack..."
sudo docker compose up -d
sleep 5
sudo docker compose ps

cat <<EOF

=====================================================================
XONG. Stack dang chay tai $STACK_DIR
  Web   : https://$DOMAIN
  API   : https://$API_DOMAIN
  Admin : https://$ADMIN_DOMAIN
  MinIO : https://$MINIO_DOMAIN  (S3 API; console noi bo cong 19001)
Secrets nam trong $STACK_DIR/.env (quyen 600) - KHONG chia se file nay.

Luu y:
1. Tro DNS A cua 4 domain ve IP VM thi Caddy moi xin duoc SSL.
2. API/Web/Admin dang la placeholder whoami. Thay image that:
   sua API_IMAGE/WEB_IMAGE/ADMIN_IMAGE trong .env roi chay lai bootstrap
   hoac: docker compose pull && docker compose up -d
   Image Go nghe cong 18080, Next.js nghe 13000, Admin 13001,
   va API/Web can endpoint GET /health tra 200 de can bang tai dung.
3. Service goi nhau bang ten container + port noi bo:
   postgres:15432, redis:16379, minio:19000, api:18080.
4. Backup DB: ./backup.sh (nen dat cron 3h sang).
=====================================================================
EOF
