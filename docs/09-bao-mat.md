# 09. Bảo mật

## Đã có sẵn trong bộ này

| Lớp | Biện pháp |
| --- | --- |
| Mạng | Chỉ IP Cloudflare vào 80/443; Postgres, Redis, app chỉ nghe `127.0.0.1` |
| SSH | Cổng ngẫu nhiên thay cho 22, chỉ dùng key, fail2ban: sai 3 lần cấm 1 giờ, tái phạm cấm 1 tuần |
| Hệ điều hành | Tự động vá bảo mật; kernel chống SYN flood, giả mạo IP, giấu thông tin |
| Container | Không chạy root, `cap_drop: ALL`, `no-new-privileges`, giới hạn RAM/CPU/số tiến trình |
| Chống quét | Gọi thẳng IP hoặc tên miền lạ: ngắt kết nối. `/.env`, `/.git`, `wp-login.php`, `*.php`, `*.sql`...: chặn tại Caddy |
| Deploy | Từ chối chạy nếu DB/app bị mở ra IP public, hoặc env còn placeholder; tự đặt quyền 600 cho file env |
| Web | HTTPS bắt buộc, HSTS, security headers, chặn `/metrics` và `/debug` |
| IP khách | `X-Real-IP` chỉ lấy từ `CF-Connecting-IP` khi kết nối đến từ Cloudflare, không giả mạo được |
| CI/CD | Token ngắn hạn, chỉ deploy từ push vào `main` của chính repo, ghim host key SSH |
| Phụ thuộc | Dependabot, `govulncheck` trong CI (chỉ cảnh báo) |

## Các cổng

| Cổng | Từ Internet | Ghi chú |
| --- | --- | --- |
| 80, 443 | Chỉ Cloudflare vào được | Không đổi: Cloudflare và trình duyệt cần đúng cổng này. Sau `cf-firewall.sh`, người quét IP không thấy chúng |
| SSH | Mở, cổng ngẫu nhiên 20000–29999 | Cổng 22 đóng sau `--lock-ssh` |
| Postgres 15432, Redis 16379, MinIO 19000/19001, app 18080/13000/13001 | **Không** | Đã khác mặc định và chỉ nghe `127.0.0.1` |
| 5432, 6379, 9000 trong container | **Không** | Chỉ có trong mạng Docker nội bộ, quét từ ngoài không thấy nên giữ nguyên |

Dự án dùng PHP hoặc có đường dẫn trùng danh sách chặn thì sửa `@scanner` trong `server/apply-caddy.sh`.

## Rà soát

Cron tự rà soát mỗi sáng thứ Hai và báo Telegram nếu có mục cần sửa. Chạy tay bằng sudo sẽ kiểm tra được nhiều hơn:

```bash
sudo bash /opt/shop/scripts/ops.sh security
```

Dòng `SỬA` phải xử lý, dòng `XEM` cần xác nhận. Script kiểm tra cổng mở, SSH, firewall, quyền file env và backup, container chạy root, header, domain có qua Cloudflare không, `/metrics` có lộ không.

Kiểm tra thêm từ máy khác:

```bash
nmap -Pn -p- <IP_VPS>          # chỉ cổng SSH mới được mở
git log --all --oneline -- '*.env' '**/.env*'                                         # env từng bị commit chưa
pnpm audit --prod
```

Quét cổng và test tải chỉ làm với máy chủ của bạn.

## Việc phải làm trong ứng dụng

Hạ tầng không che được lỗi trong code:

- API tự kiểm tra quyền ở từng endpoint, không dựa vào việc giao diện ẩn nút.
- Rate limit đăng nhập trong API, vì rule Cloudflare có thể bị tắt nhầm.
- `TRUSTED_PROXIES` đúng dải mạng Docker, nếu không API ghi nhận sai IP khách.
- `CORS_ALLOW_ORIGINS` liệt kê domain cụ thể, không dùng `*`.
- Không có tài khoản demo hay mật khẩu mặc định trên production.
- CMS bật xác thực hai lớp. Có thể đặt Cloudflare Access trước `cms.`, nhưng không đặt trước `api.`.

## Khi lộ secret

Xoá khỏi git **không đủ**, phải coi như đã lộ và thay mới. Thay xong mới thu hồi cái cũ.

| Secret | Cách thay |
| --- | --- |
| DB password | `ALTER USER shop PASSWORD '...'`, sửa `api.env` + `postgres.env`, `ops.sh apply api` |
| Redis password | Sửa `api.env` + `redis.env`, `ops.sh apply` |
| `JWT_SECRET` | Sửa `api.env`, `ops.sh apply api`. Mọi người phải đăng nhập lại |
| MinIO | Sửa `minio.env` + `S3_*` trong `api.env`, `ops.sh apply minio`, `ops.sh minio init`, `ops.sh apply api`; rồi xoá user cũ bằng `mc admin user rm` |
| Token R2, Turnstile | Tạo mới trên Cloudflare, cập nhật env, rồi xoá token cũ |
| SSH deploy key | Thêm key mới vào `authorized_keys`, đổi `PROD_SSH_KEY`, deploy thử, rồi xoá key cũ |

Đang chạy `api-2` thì thêm nó vào lệnh: `ops.sh apply api api-2`.

## Nghi ngờ bị xâm nhập

1. Cô lập: chặn vào trên Security List, chỉ chừa IP của bạn. Đừng tắt máy vội, sẽ mất dấu vết trong RAM.
2. Giữ bằng chứng: snapshot ổ đĩa, sao lưu `/var/log`, `docker logs`, `last`.
3. Dựng VPS mới theo [07](07-backup-restore.md), restore từ bản backup trước thời điểm bị xâm nhập. Không dọn dẹp rồi dùng tiếp máy cũ.
4. Thay toàn bộ secret ở bảng trên.
