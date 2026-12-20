# 06. Cân bằng tải

Đi theo từng mức, chỉ lên mức sau khi `ops.sh load` cho thấy cần.

| Mức | Cách làm | Giải quyết được |
| --- | --- | --- |
| 1 | Tăng `*_MEM_LIMIT`, `*_CPUS`, cấu hình VPS | Thiếu tài nguyên |
| 2 | Hai bản sao trên một VPS | Deploy không gián đoạn, một bản chết vẫn chạy |
| 3 | Nhiều VPS app, một VPS DB | Vượt sức một máy |

Mức 2 không chống được việc cả VPS chết, và không tăng sức nếu CPU đã kín.

## Mức 2: hai bản sao trên một VPS

Trong `stack.env` thêm profile, rồi áp dụng:

```bash
COMPOSE_PROFILES=postgres,redis,api,web,admin,api-lb
```

```bash
bash /opt/shop/scripts/ops.sh apply
sudo bash /opt/shop/server/apply-caddy.sh
```

Caddy chia request theo `least_conn`, 3 giây kiểm tra `/readyz` một lần, loại bản hỏng và tự thử bản còn lại. Trong mạng Docker, tên `api` trỏ tới cả hai bản nên web và admin cũng được chia tải. Tắt thì bỏ `api-lb`, chạy `apply-caddy.sh` **trước**, container thừa được gỡ ở lần deploy kế tiếp.

### Điều kiện để chạy nhiều bản

| Thứ cần kiểm tra | Vì sao |
| --- | --- |
| Session, cache, khoá | Phải nằm trong Redis/DB, không trong bộ nhớ tiến trình |
| Rate limit trong bộ nhớ | Mỗi bản đếm riêng, ngưỡng thực tế nhân đôi. Chuyển sang Redis |
| Cron, job nền trong API | Chạy hai lần. Cần khoá (Redis lock, `pg_advisory_lock`) |
| WebSocket / SSE | Cần pub/sub qua Redis để bản này đẩy tin cho client của bản kia |
| `DB_MAX_OPEN_CONNS` | Nhân với số bản phải nhỏ hơn `PG_MAX_CONNECTIONS` trừ 10 |
| File upload ghi đĩa | Hai bản cùng VPS dùng chung volume; nhiều VPS thì dùng MinIO hoặc R2 |

**`web-lb` và ISR:** mỗi bản Next.js có cache ISR riêng. Khi API gọi `/api/revalidate` chỉ một bản được làm mới, bản kia còn trả trang cũ. Web dùng ISR theo yêu cầu (như hahome) thì giữ một bản web, hoặc cài `cacheHandler` dùng Redis trước. Một bản vẫn ổn khi deploy: Caddy giữ request tối đa 15 giây và thử lại trong lúc container đổi.

## Mức 3: nhiều VPS

Ví dụ VPS-1 (`10.0.0.11`) chạy Caddy, app, Postgres, Redis; VPS-2 (`10.0.0.12`) chỉ chạy app. Hai máy phải có **mạng riêng** (VCN của Oracle, private network của nhà cung cấp, hoặc WireGuard/Tailscale).

VPS-1 `stack.env`:

```bash
DATA_BIND_ADDR=10.0.0.11
API_UPSTREAMS="127.0.0.1:18080 10.0.0.12:18080"
WEB_UPSTREAMS="127.0.0.1:13000 10.0.0.12:13000"
```

VPS-2 `stack.env`:

```bash
COMPOSE_PROFILES=api,web
BIND_ADDR=10.0.0.12
DB_HOST=10.0.0.11
REDIS_HOST=10.0.0.11
```

Dùng MinIO thì nó chỉ chạy ở VPS-1; trong `api.env` của VPS-2 đặt `S3_ENDPOINT=10.0.0.11:19000`.

1. Chép `api.env`, `web.env` từ VPS-1 sang VPS-2 (cùng mật khẩu, cùng `JWT_SECRET`).
2. Chỉ cho hai máy gọi nhau qua mạng riêng. Cổng Docker publish **đi vòng qua UFW**, nên phải chặn ở Security List / firewall của nhà cung cấp. Không bao giờ bind vào IP public.
3. `PROD_HOST="<IP-1> <IP-2>"`, máy có Postgres đứng đầu để migration chạy trước. `PROD_KNOWN_HOSTS` chứa host key của cả hai. CD deploy lần lượt từng máy.
4. VPS-1: `ops.sh apply`, `sudo bash server/apply-caddy.sh`.

VPS-1 vẫn là điểm chết duy nhất (Caddy, Postgres). Bước tiếp theo khi cần: Cloudflare Load Balancing (trả phí) trước hai Caddy, và PostgreSQL replica hoặc dịch vụ Postgres quản lý sẵn.

## Kiểm tra

```bash
for i in $(seq 10); do curl -s -o /dev/null -w '%{http_code} ' https://api.shop.vn/readyz; done
docker stop shop-api && curl -s -o /dev/null -w '%{http_code}\n' https://api.shop.vn/readyz; docker start shop-api
```

Lệnh thứ hai phải trả 200 nhờ `api-2`.
