# 07. Backup và restore

| Việc | Khi nào | Lệnh |
| --- | --- | --- |
| Backup, đẩy R2 | 3:00 hằng ngày | `backup.sh daily` (cron) |
| Backup trước deploy | Mỗi lần CD chạy | Tự động trong `deploy.sh` |
| Backup media (MinIO) | 3:30 hằng ngày | `minio.sh backup` (cron) |
| Diễn tập restore | 4:30 Chủ nhật | `verify-backup.sh` (cron) |
| Backup tay | Trước khi sửa dữ liệu | `ops.sh backup` |

Cài cron bằng user `deploy`: `bash /opt/shop/scripts/install-cron.sh`. Backup lỗi hoặc quá 26 giờ không có bản mới thì gửi Telegram.

**Mất tối đa bao nhiêu dữ liệu?** Tới 24 giờ (từ lần backup gần nhất). Dự án có đơn hàng, thanh toán thì chạy `backup.sh daily` mỗi giờ hoặc dùng WAL archiving (pgBackRest, WAL-G), chưa có trong bộ này.

## Cấu hình R2

Backup nằm cùng VPS sẽ mất cùng VPS, nên bước này bắt buộc với production.

1. Tạo bucket **riêng** `shop-backup`, không custom domain, không `r2.dev`.
2. **Settings → Object lifecycle rules**: xoá object sau 30–90 ngày, **giới hạn prefix `shop/`**. Áp cho cả bucket sẽ xoá luôn bản backup media đang dùng (nằm ở `media/shop/`).
3. **Settings → Bucket lock rules**: khoá 14 ngày, cùng prefix `shop/`, để kẻ chiếm được VPS không xoá được backup.
4. API token: Object Read & Write, chỉ bucket này, khác token media.
5. Điền `BACKUP_R2_*` trong `/opt/shop/env/ops.env`, chạy thử:

```bash
bash /opt/shop/scripts/ops.sh backup
bash /opt/shop/scripts/ops.sh restore list
```

Không muốn dùng R2 thì đặt `BACKUP_R2_ENDPOINT` trỏ tới kho S3 khác, ví dụ MinIO trên **một VPS khác**. Đừng backup sang chính MinIO của VPS này.

## Media trên MinIO

```bash
bash /opt/shop/scripts/ops.sh minio backup      # chỉ chép file mới
bash /opt/shop/scripts/ops.sh minio restore     # chép từ backup về MinIO
```

File bị xoá trên MinIO vẫn còn trong backup. Vì vậy backup lớn dần; dọn tay khi cần.

## Không nằm trong backup

- **File env** (chứa secret): lưu ở trình quản lý mật khẩu. Mất `JWT_SECRET` thì mọi người phải đăng nhập lại; mất khoá mã hoá dữ liệu (như `AI_SECRET_KEY` của hahome) thì dữ liệu đã mã hoá không đọc lại được.
- **Media trên R2**: R2 không có versioning. Dữ liệu quan trọng thì bật Bucket lock hoặc chép định kỳ sang bucket khác.
- **Redis**: coi như cache. Nếu chứa dữ liệu không được phép mất thì chuyển sang Postgres.

## Restore database

```bash
cd /opt/shop/scripts
bash ops.sh restore list
bash ops.sh restore shop-daily-20261220-030000.dump          # file trên VPS
bash ops.sh restore r2:shop-daily-20261220-030000.dump       # tải từ R2
```

Dump được nạp vào DB tạm trong khi site vẫn chạy; lỗi thì dừng, dữ liệu hiện tại không đổi. Nạp xong mới dừng app vài giây để đổi tên DB. DB cũ được giữ với tên `before_restore_...`; muốn quay lại thì đổi tên ngược, chắc chắn rồi thì xoá theo lệnh script in ra.

Uploads trên đĩa (chỉ khi không dùng R2 cho media):

```bash
docker run --rm -i -v shop-api-uploads:/data postgres:17-alpine tar -C /data -xzf - < backups/<file>.uploads.tar.gz
```

## Mất cả VPS

1. Tạo VPS mới, làm lại [03](03-vps.md) mục 1–2, đưa file `deploy/` lên.
2. Chép các file env từ trình quản lý mật khẩu vào `/opt/shop/env` (`chmod 600`). **Không** chạy `init-env.sh`.
3. Đặt lại `/etc/caddy/certs`, chạy `apply-caddy.sh`.
4. Cập nhật `PROD_HOST`, `PROD_KNOWN_HOSTS`, rồi CD → Run workflow với SHA gần nhất.
5. `ops.sh restore r2:<bản mới nhất>`, và `ops.sh minio restore` nếu dùng MinIO.
6. Đổi bản ghi A trên Cloudflare sang IP mới (đang Proxied nên có hiệu lực gần như ngay), chạy `cf-firewall.sh install` và `install-cron.sh`.

Diễn tập một lần trên VPS tạm và ghi lại thời gian thực tế, đó mới là thời gian phục hồi thật.
