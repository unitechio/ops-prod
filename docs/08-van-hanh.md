# 08. Vận hành: log, tải, sự cố

`ops.sh` là một cửa cho mọi việc, chạy không tham số để xem danh sách lệnh.

| Muốn | Lệnh |
| --- | --- |
| Bản đang chạy, trạng thái | `ops.sh status` |
| Kiểm tra tổng thể | `ops.sh health` |
| Xem log trực tiếp | `ops.sh logs api` |
| Tóm tắt lỗi 24 giờ | `sudo bash /opt/shop/scripts/ops.sh errors 24h` |
| Tải hiện tại | `ops.sh load` |
| Áp dụng env mới | `ops.sh apply api` |
| Mở psql | `ops.sh psql` |
| Dung lượng MinIO | `ops.sh minio info` |

`docker restart` không đọc lại file env; phải dùng `ops.sh apply`.

## Log

| Log | Ở đâu | Giữ |
| --- | --- | --- |
| Container | `docker logs`, `ops.sh logs` | 5 file x 20 MB mỗi container, **mất khi container bị thay lúc deploy** |
| HTTP | `/var/log/caddy/shop.log` (JSON, cần sudo) | 10 file x 50 MB, tối đa 30 ngày |
| Backup, health | `/opt/shop/logs/` | Cắt hằng tháng nếu quá 10 MB |
| Caddy, SSH, hệ thống | `journalctl -u caddy`, `journalctl -u ssh` | Theo journald |
| SQL chậm hơn 1 giây | log của `postgres`, hoặc `ops.sh errors` | Như container |

`ops.sh errors` cần API ghi log có `level=error` hoặc `"level":"error"`. Khi chạy bằng sudo có thêm: số request theo mã trạng thái, p50/p95/p99, đường dẫn 5xx, IP gọi nhiều nhất.

Lọc access log:

```bash
sudo jq -r 'select(.status>=500) | [.ts,.status,.request.host,.request.uri,.request.client_ip] | @tsv' /var/log/caddy/shop.log | tail
```

Không ghi mật khẩu, token, thông tin thẻ vào log ứng dụng.

## Giám sát và cảnh báo

`check-health.sh` chạy 5 phút một lần: container, HTTP nội bộ, domain public, ổ đĩa, RAM, tuổi backup. Chỉ nhắn khi tình trạng thay đổi và khi hồi phục.

Telegram: tạo bot qua `@BotFather`, nhắn cho bot một tin, lấy `chat_id` từ `https://api.telegram.org/bot<TOKEN>/getUpdates`, điền vào `ops.env`.

Script nằm trên VPS nên **VPS chết thì không ai báo**. Thêm một dịch vụ bên ngoài (UptimeRobot, Better Stack, Cloudflare Health Checks) gọi `https://shop.vn` và `https://api.shop.vn/readyz`.

Muốn có biểu đồ, lịch sử và theo dõi nhiều VM trên một màn hình thì cài Beszel + Arcane trên một VM quản lý: `beszel-arcane/README.md` trong bộ `deploy-vps-vm`.

## Đọc số liệu tải

| Dấu hiệu trong `ops.sh load` | Ý nghĩa | Xử lý |
| --- | --- | --- |
| Load average lớn hơn số CPU, PSI cpu cao | Thiếu CPU | Xem container nào, tối ưu hoặc tăng CPU |
| `oom=true`, `restart` tăng | Vượt `*_MEM_LIMIT` | Tăng giới hạn; tăng mãi là rò rỉ bộ nhớ |
| `ket_noi` gần `toi_da` | Hết kết nối Postgres | Giảm `DB_MAX_OPEN_CONNS`, tìm truy vấn treo |
| `cache_hit_pct` dưới 95 | DB đọc đĩa nhiều | Thêm index, tăng `PG_SHARED_BUFFERS` và `PG_MEM_LIMIT` |
| `evicted_keys` tăng | Redis đầy | Đặt TTL, tăng `REDIS_MAXMEMORY` và `REDIS_MEM_LIMIT` |
| PSI io cao | Đĩa chậm | Tìm truy vấn quét bảng lớn, kiểm tra backup trùng giờ cao điểm |

## Test tải

Chạy từ máy khác VPS. Nên test staging; nếu test production thì chọn giờ thấp điểm và chỉ với domain của bạn.

```bash
cd deploy/loadtest
docker run --rm -i -e BASE_URL=https://shop.vn -e PATHS=/,/bai-viet -e PROFILE=smoke grafana/k6 run - < k6.js
docker run --rm -i -e BASE_URL=https://shop.vn -e PROFILE=load -e VUS=50 grafana/k6 run - < k6.js
```

Đạt khi lỗi dưới 1% và p95 dưới 800 ms. Profile `stress` tăng tới 4 lần `VUS` để tìm điểm gãy. Trong lúc chạy, mở `ops.sh load` trên VPS. Nhiều lỗi 403/429 là Cloudflare chặn, không phải app chậm: thêm rule Skip cho IP của máy test và **xoá rule đó sau khi xong**.

## Xử lý sự cố

Thứ tự: `ops.sh health` → `ops.sh status` → `ops.sh errors 30m`. Vừa deploy xong mà lỗi thì **rollback trước, tìm nguyên nhân sau**.

| Triệu chứng | Kiểm tra | Xử lý |
| --- | --- | --- |
| Cloudflare 521/522 | `systemctl status caddy`; Security List/firewall mở 80, 443 | Khởi động Caddy, `cf-firewall update` |
| Cloudflare 526 | Chứng chỉ origin sai/hết hạn | Làm lại [04](04-cloudflare-domain.md) mục 3 |
| 502 / 503 từ Caddy | `ops.sh health` | `ops.sh logs <service>`, rollback |
| Lặp chuyển hướng vô hạn | SSL mode đang Flexible | Chuyển Full (strict) |
| API báo sai mật khẩu DB | Đổi `POSTGRES_PASSWORD` trong env không đổi mật khẩu DB đã tạo | `ALTER USER ... PASSWORD`, sửa cả `api.env` và `postgres.env` |
| Ổ đĩa đầy | `df -h`, `docker system df`, `du -sh /opt/*/backups` | `docker builder prune`, giảm `BACKUP_KEEP_DAYS` |
| Truy vấn treo | `ops.sh load` | `SELECT pg_cancel_backend(<pid>);` |

**Đừng chạy** `docker compose down -v`, `docker volume prune -a`, `docker system prune --volumes`: có thể xoá dữ liệu Postgres.

Kết nối DB từ máy bạn bằng DBeaver/TablePlus qua SSH tunnel, không mở cổng ra ngoài:

```bash
ssh -p <CỔNG_MỚI> -i ~/.ssh/shop_deploy -N -L 5433:127.0.0.1:15432 deploy@<IP>     # cổng là POSTGRES_PORT trong stack.env
```

## Bảo trì định kỳ

| Chu kỳ | Việc |
| --- | --- |
| Hằng tuần | `sudo ops.sh errors 24h`, xem Security Events trên Cloudflare, duyệt PR của Dependabot |
| Hằng tháng | `sudo ops.sh security`, reboot nếu có bản vá kernel, xem `logs/backup.log` |
| Hằng quý | Diễn tập restore từ R2, xoay key deploy và token R2, test tải lại |

Nâng phiên bản chính của Postgres (17 → 18) không chỉ là đổi tag image: phải dump rồi restore vào volume mới.
