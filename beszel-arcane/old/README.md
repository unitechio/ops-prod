# Beszel + Arcane cho 2 VM Oracle A1

Monitoring nhẹ (Beszel) + quản trị Docker (Arcane), không MongoDB, không panel nặng.
Pin version: **Beszel 0.21.2**, **Arcane v3.3.1** (cả 4 image đều có `linux/arm64`, đã check manifest registry ngày 2026-12-20).

## Kiến trúc

```
VM1 oracle-a1-free   (private 10.0.0.249, public 129.221.228.49, 100 GB)
  beszel        Hub,        bind 127.0.0.1:8090 + 10.0.0.249:8090
  arcane        Manager,    bind 127.0.0.1:3552 + 10.0.0.249:3552
  beszel-agent  monitor VM1 (profile "agent", bật sau khi Add System)

VM2 oracle-a1-free-2 (private 10.0.0.63, public 140.245.121.65, 50 GB)
  beszel-agent  -> tự kết nối về Hub VM1 qua private IP
  arcane-agent  -> tự kết nối về Manager VM1 qua private IP
  (không mở port inbound nào trên VM2)
```

RAM ước tính idle: VM1 ~200–300 MB (Arcane ~123 MB + Beszel Hub <100 MB + agent ~18 MB), VM2 <100 MB. Giới hạn cứng trong compose: VM1 tổng 896 MB, VM2 tổng 384 MB — thoải mái trên 6 GB.

## Bảo mật — đọc trước khi chạy

- UI **không bind public IP**, chỉ loopback + private IP trong VCN. Truy cập bằng SSH tunnel (bên dưới). Đừng mở 8090/3552 trong Oracle Security List.
- Arcane giữ `docker.sock` = quyền tương đương root trên host. Ai vào được Arcane là điều khiển được mọi container. Đổi mật khẩu admin ngay lần đầu, bật MFA/passkey, cân nhắc OIDC sau.
- `vm1/.env` chứa `ARCANE_ENCRYPTION_KEY` (script tự sinh, chmod 600). Mất key này là mất secret Arcane đã lưu — backup bằng `./backup.sh` và cất file backup ở nơi an toàn, đừng commit `.env`/`data/` lên git (đã có `.gitignore`).
- Traffic agent ↔ hub/manager đi qua private IP trong VCN bằng HTTP thường. Chấp nhận được trong VCN riêng; khi có domain + Caddy/Tailscale thì chuyển sang HTTPS và sửa `ARCANE_APP_URL`, `ARCANE_AGENT_URL`, `HUB_URL`.
- Không bật auto-update. Nâng version bằng tay: sửa tag trong compose, đọc changelog (Arcane release rất nhanh, v2→v3 từng breaking), backup trước, `docker compose pull && docker compose up -d`.

## Cài đặt

Điều kiện: cả 2 VM đã có Docker Engine + Compose plugin, user trong group `docker`.

### 1. VM1

```bash
# copy thư mục vm1/ lên VM1, ví dụ ~/beszel-arcane/vm1
cd ~/beszel-arcane/vm1
chmod +x install.sh backup.sh
./install.sh
```

Script tự: preflight (Docker, arch, private IP có đúng của máy không) → sinh `.env` + encryption key (chỉ lần đầu) → tạo `data/` và `/opt/docker` → validate compose → pull → start Beszel + Arcane → chờ healthcheck. Chạy lại không ghi đè `.env`.

### 2. Mở UI qua SSH tunnel (từ máy của bro)

```bash
ssh -L 8090:127.0.0.1:8090 -L 3552:127.0.0.1:3552 ubuntu@129.221.228.49
```

- Beszel: http://localhost:8090 — tạo admin đầu tiên.
- Arcane: http://localhost:3552 — user `arcane`, mật khẩu khởi tạo lấy bằng lệnh script in ra cuối bước 1. Đăng nhập xong đổi mật khẩu ngay.

### 3. Thêm 2 system vào Beszel

Trong Beszel → **Add System**, làm 2 lần, mỗi lần copy `KEY` + `TOKEN`:

| System | Host / IP điền trong UI | Điền KEY/TOKEN vào |
|---|---|---|
| oracle-a1-free (VM1) | `/beszel_socket/beszel.sock` | `vm1/.env` (`BESZEL_KEY`, `BESZEL_TOKEN`) |
| oracle-a1-free-2 (VM2) | `10.0.0.63` (chỉ là nhãn, agent tự kết nối về) | `vm2/.env` (`BESZEL_KEY`, `BESZEL_TOKEN`) |

Xong VM1 thì bật agent local:

```bash
cd ~/beszel-arcane/vm1
docker compose --profile agent up -d beszel-agent
```

### 4. Thêm VM2 vào Arcane

Arcane → **Agents → Add Agent** → tên `oracle-a1-free-2` → (nên bật **Enable manager mTLS**) → **Generate Agent Configuration** → copy enrollment token (chỉ hiện 1 lần) → điền vào `vm2/.env` ở `ARCANE_AGENT_TOKEN`.

### 5. VM2

```bash
# copy thư mục vm2/ lên VM2
cd ~/beszel-arcane/vm2
cp .env.example .env && chmod 600 .env
nano .env   # điền BESZEL_KEY, BESZEL_TOKEN, ARCANE_AGENT_TOKEN
chmod +x install.sh backup.sh
./install.sh
```

Script kiểm tra token không trống, curl thử Hub/Manager qua private IP trước khi start, fail sớm nếu VM1 chưa chạy.

### 6. Kiểm tra

- Beszel: cả 2 system **up**, thấy CPU/RAM/disk/network + từng container.
- Arcane: **Agents** thấy `oracle-a1-free-2` **Online**, chuyển qua lại 2 host quản trị container/compose project trong `/opt/docker`.
- Log khi trục trặc: `docker compose logs --tail=50` (ở thư mục tương ứng).

## Vận hành

- Backup: `./backup.sh` ở mỗi VM (stop → tar `.env` + `data/` → start lại). File backup chứa secret.
- Rollback/gỡ: `docker compose down` (VM1 thêm `--profile agent`). Dữ liệu nằm trong `data/`, xóa thư mục là xóa sạch.
- Alert: Beszel hỗ trợ Telegram/webhook/email trong Settings của Hub — cấu hình sau khi 2 system đã up.
- Khi có domain: đặt Caddy/Tailscale/Cloudflare Access trước 2 UI, sửa `APP_URL` (Beszel) và `ARCANE_APP_URL`/`ARCANE_AGENT_URL` (Arcane) trong compose rồi `docker compose up -d`. Enrollment token cũ giữ URL cũ; agent đã enroll vẫn chạy, chỉ token mới dùng URL mới.
