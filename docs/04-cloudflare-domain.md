# 04. Domain và Cloudflare

## 1. Đưa domain về Cloudflare

1. Cloudflare → **Add a site** → nhập domain.
2. So từng bản ghi DNS Cloudflare quét được với nơi cũ, nhất là **MX, SPF, DKIM, DMARC**. Thiếu là mất email. Hạ TTL xuống 300 một ngày trước khi chuyển.
3. Đổi nameserver tại nhà đăng ký (Mắt Bão, PA, Namecheap...) sang hai nameserver Cloudflare cấp. Tắt DNSSEC ở nơi cũ trước khi đổi.

## 2. Bản ghi DNS

| Tên | Loại | Giá trị | Proxy |
| --- | --- | --- | --- |
| `@` | A | IP VPS | Proxied |
| `www` | CNAME | `shop.vn` | Proxied |
| `cms` | A | IP VPS | Proxied |
| `api` | A | IP VPS | Proxied |
| `images` | Dùng MinIO: A → IP VPS. Dùng R2: tự tạo ở mục 5 | | Proxied |
| `s3` | A (chỉ khi dùng MinIO và upload từ trình duyệt) | IP VPS | Proxied |
| MX, `mail`, TXT email | giữ nguyên | | DNS only |

Bản ghi để DNS only làm lộ IP VPS và bỏ qua WAF.

## 3. TLS

**SSL/TLS → Overview: Full (strict).** Không dùng Flexible: đoạn Cloudflare → VPS sẽ không mã hoá và gây lặp chuyển hướng vô hạn.

**SSL/TLS → Origin Server → Create Certificate**: hostname `shop.vn`, `*.shop.vn`, 15 năm. Dán hai phần vào VPS:

```bash
sudo nano /etc/caddy/certs/shop.pem     # Origin Certificate
sudo nano /etc/caddy/certs/shop.key     # Private Key (chỉ hiện một lần)
sudo bash /opt/shop/server/apply-caddy.sh
```

Script tự đặt quyền file, kiểm tra cấu hình, và trả lại file cũ nếu lỗi. Xem trước bằng `apply-caddy.sh --print`.

Chứng chỉ này chỉ Cloudflare tin, đúng ý vì mọi truy cập đều qua Cloudflare. Muốn Caddy tự xin Let's Encrypt thì đặt `TLS_MODE=acme` trong `stack.env`.

**SSL/TLS → Edge Certificates**: bật Always Use HTTPS, Automatic HTTPS Rewrites, Minimum TLS 1.2. Caddy đã gửi HSTS 6 tháng; chưa bật `includeSubDomains`/`preload` cho tới khi mọi subdomain chắc chắn chạy HTTPS, vì rất khó rút lại.

## 4. Chỉ cho Cloudflare vào VPS

Chạy khi **mọi** domain trên VPS đã Proxied, kể cả của dự án khác:

```bash
sudo bash /opt/shop/server/cf-firewall.sh install
```

Không có bước này, ai biết IP VPS đều đi vòng qua WAF và rate limit. Danh sách IP tự cập nhật hằng ngày và áp dụng lại sau reboot. Gỡ bằng `cf-firewall.sh remove`.

## 5. R2 cho media

Dự án dùng MinIO thì bỏ qua mục này, đọc [11-minio.md](11-minio.md).

1. **R2 → Create bucket** `shop-media`. Không bật `r2.dev`.
2. **Settings → Custom Domains** → `images.shop.vn`.
3. **Manage R2 API Tokens**: Object Read & Write, chỉ bucket `shop-media`, giới hạn IP của VPS.
4. **CORS** (nếu trình duyệt upload thẳng bằng presigned URL):

```json
[
  {
    "AllowedOrigins": ["https://cms.shop.vn"],
    "AllowedMethods": ["PUT"],
    "AllowedHeaders": ["content-type", "cache-control"],
    "ExposeHeaders": ["ETag"],
    "MaxAgeSeconds": 3600
  }
]
```

5. Điền `STORAGE_PROVIDER=r2`, `R2_*`, `STORAGE_PUBLIC_URL=https://images.shop.vn` vào `api.env`, rồi `ops.sh apply api`.

Mọi object trong bucket này đọc công khai được nếu biết đường dẫn. Tài liệu riêng tư phải để bucket khác, không gắn domain. Bucket backup cũng là bucket riêng ([07](07-backup-restore.md)).

## 6. Cache

- **Cache Rule** cho `images.shop.vn` (MinIO càng cần, để ảnh không dội vào VPS): Eligible for cache, Edge TTL theo header, mặc định 1 năm, bỏ query string khỏi cache key. Bật Smart Tiered Cache.
- **Không** đặt "Cache Everything" cho `api.` hay `cms.`: dữ liệu của người này có thể bị trả cho người khác.

## 7. WAF và rate limit

**Security → WAF**: bật Cloudflare Managed Ruleset. OWASP (gói Pro) để chế độ Log 1–2 tuần rồi mới Block.

Rule gợi ý, sửa path theo API thật. Số rule và cửa sổ thời gian tuỳ gói; gói Free chỉ có một rate limit rule, ưu tiên đăng nhập:

| Rule | Biểu thức | Ngưỡng mỗi IP |
| --- | --- | --- |
| Đăng nhập | `http.host eq "api.shop.vn" and starts_with(http.request.uri.path, "/api/v1/auth/") and http.request.method eq "POST"` | 10 / phút, Block |
| Form công khai | `http.host eq "shop.vn" and http.request.method eq "POST"` | 20 / 10 phút, Managed Challenge |
| Đường dẫn nội bộ | `http.request.uri.path eq "/metrics" or starts_with(http.request.uri.path, "/debug/")` | Custom rule, Block |

Form gửi qua server action của Next thì API chỉ thấy IP của VPS, nên phải đặt rate limit ở domain web như bảng trên.

## 8. Turnstile (tuỳ chọn)

Turnstile → Add widget, mode Managed. Bật theo thứ tự để không chặn nhầm form: đặt variable `PROD_TURNSTILE_SITE_KEY` → deploy web → điền `TURNSTILE_*` trong `api.env` → `ops.sh apply api`.

## Kiểm tra

```bash
curl -sI https://shop.vn | grep -iE 'HTTP|cf-ray|strict'
curl -sI https://www.shop.vn | grep -i location
curl -m 5 -k https://<IP_VPS>            # phải timeout sau khi cài cf-firewall
```

Tiếp: [05-github-cicd.md](05-github-cicd.md)
