# 01. Kiến trúc

Cùng bộ công nghệ với hahome-latest: Docker multi-stage, Docker Compose, GHCR, GitHub Actions, SSH, Caddy, Cloudflare (DNS, CDN, WAF, R2, Turnstile), PostgreSQL 17, Redis 8. File lưu ở MinIO trên VPS hoặc Cloudflare R2, tuỳ dự án.

```text
Người dùng ──► Cloudflare (DNS, TLS, WAF, rate limit, cache)
                  │  chỉ IP Cloudflare vào được 80/443
                  ▼
              Caddy trên VPS (TLS, header, cân bằng tải, access log)
                  ├─ shop.vn      ──► web :13000   [web-2 :13100]
                  ├─ cms.shop.vn  ──► admin :13001
                  └─ api.shop.vn  ──► api :18080   [api-2 :18180]
                                        │ mạng Docker nội bộ
                                        ├─► postgres
                                        └─► redis
images.shop.vn ──► MinIO :19000 (qua Caddy)   hoặc   Cloudflare R2 (không qua VPS)
```

```text
push main ─► CI (lint, test, build) ─► CD: build image ─► GHCR ─► SSH vào VPS ─► deploy.sh
deploy.sh: kiểm tra env → pull → backup DB → thay từng container, chờ healthy → ghi nhận bản mới
```

## Hai script khởi tạo

| | `bootstrap.sh` | `init.sh` |
| --- | --- | --- |
| Chạy ở đâu | Trên VM, bằng sudo | Trên máy dev |
| Khi nào | Một lần cho mỗi VM | Một lần cho mỗi dự án |
| Làm gì | Cài Docker, Caddy, firewall, fail2ban, swap, user `deploy` | Chép Dockerfile, CI/CD, `deploy/` vào repo, điền tên, domain, cổng |

## Nguyên tắc

- **Image bất biến.** Tag là git SHA, không deploy `latest`. Rollback là chạy lại image cũ.
- **Secret chỉ nằm trên server** (`/opt/<project>/env`, quyền 600), không có trong git, image hay GitHub.
- **Container chỉ mở cổng trên `127.0.0.1`.** Docker đi vòng qua UFW, nên publish ra `0.0.0.0` là lộ ra Internet dù UFW đã chặn.
- **Cấu hình theo dự án nằm ở một file:** `env/stack.env`. Compose và script giống hệt nhau giữa các dự án, nên sửa một lần áp dụng được cho tất cả.

## Thư mục trên VPS

```text
/opt/<project>/
├── compose/  scripts/  server/  docs/  minio/   CD ghi đè mỗi lần deploy, đừng sửa tay
├── env/
│   ├── stack.env                          tên, domain, cổng, service bật/tắt, tài nguyên
│   ├── api|web|admin|postgres|redis|minio.env   runtime và secret
│   ├── ops.env                            backup R2, Telegram
│   └── .release.env, .release.previous.env   bản đang chạy, bản trước
├── backups/  logs/  state/
/etc/caddy/Caddyfile                 dùng chung cả VPS
/etc/caddy/sites/<project>.caddy     sinh bởi apply-caddy.sh
/etc/caddy/certs/<project>.{pem,key} Cloudflare Origin Certificate
```

## Khác với hahome-latest

| hahome-latest | Bộ này | Lý do |
| --- | --- | --- |
| Tên, cổng ghi cứng trong compose | `stack.env` | Dùng lại cho dự án khác, nhiều dự án trên một VPS |
| Script deploy nằm trong YAML | `scripts/deploy.sh` | Chạy và test được ngoài GitHub, rollback không cần GitHub |
| `up -d` cả ba service cùng lúc | Từng service một, chờ healthy | Không gián đoạn khi có hai bản sao |
| Ghi `.release.env` trước khi pull | Chỉ ghi khi deploy thành công | Deploy hỏng không làm mất thông tin bản tốt |
| Token GHCR là PAT, truyền trên command line | `GITHUB_TOKEN` ngắn hạn, truyền qua stdin | Không lộ trong danh sách tiến trình, không phải gia hạn |
| CD nhận mọi CI có nhánh tên `main` | Thêm điều kiện sự kiện `push` và cùng repo | Chặn PR từ fork kích hoạt deploy |
| Backup bằng cron một dòng | Backup, đẩy R2, diễn tập restore, cảnh báo | Backup chưa từng restore thử thì chưa chắc dùng được |
