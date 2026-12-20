# 02. Áp dụng vào một dự án

## 1. Chép template vào dự án

```bash
cd D:/Code/OWNER/Oracle/deploy-vps-vm     # Git Bash
bash init.sh D:/Code/OWNER/shop --name shop --domain shop.vn --storage minio --arch arm64
```

| Tham số | Ý nghĩa |
| --- | --- |
| `--name` | Tên container, volume, thư mục `/opt/shop`. Không đổi sau khi đã chạy production (volume DB gắn với tên này) |
| `--storage` | `minio` (mặc định) chạy trên VPS, `r2` dùng Cloudflare R2, `none` không lưu file |
| `--arch` | `arm64` (mặc định, Oracle Ampere A1) hoặc `amd64` (đa số VPS khác) |
| `--services` | Mặc định `api,web,admin`; bỏ cái không dùng |
| `--slot` | Số thứ tự dự án trên cùng VPS. Slot 0 trùng cổng của hahome |

File đã có trong dự án không bị ghi đè, script liệt kê ra để bạn tự gộp. Cuối cùng script in sẵn các biến GitHub cần đặt.

**Chọn MinIO hay R2?**

| | MinIO | R2 |
| --- | --- | --- |
| Chi phí | Dung lượng ổ đĩa VPS | Theo dung lượng, không tính băng thông tải ra |
| Vận hành | Tự lo backup, ổ đĩa, bảo mật | Cloudflare lo |
| Tải | Ảnh đi qua VPS (Cloudflare cache bớt) | Không đụng tới VPS |
| Rủi ro | Phần mềm đã ngừng vá ([11](11-minio.md)) | Phụ thuộc Cloudflare |

Nên chọn R2 cho dự án nhiều ảnh, video hoặc công khai rộng; MinIO khi dữ liệu phải nằm trên máy của bạn.

| Slot | api | api-2 | web | web-2 | admin | postgres | redis | minio / console |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 0 | 18080 | 18180 | 13000 | 13100 | 13001 | 15432 | 16379 | 19000 / 19001 |
| 1 | 18090 | 18190 | 13010 | 13110 | 13011 | 15442 | 16389 | 19010 / 19011 |
| 2 | 18100 | 18200 | 13020 | 13120 | 13021 | 15452 | 16399 | 19020 / 19021 |

## 2. Yêu cầu với code

Cấu trúc mặc định là monorepo như hahome: `apps/api` (Go), `apps/web`, `apps/admin` (Next.js), `packages/`.

| Service | Bắt buộc |
| --- | --- |
| api | Nghe `0.0.0.0:$PORT`; có `GET /readyz` trả 200 khi DB sẵn sàng; có lệnh con `healthcheck`; tắt êm khi nhận `SIGTERM` |
| web, admin | `output: 'standalone'` trong `next.config`; trang `/` trả 2xx; `name` trong `package.json` là `web` / `admin` |
| Cả repo | `pnpm-lock.yaml`, `pnpm-workspace.yaml`; script `lint` và `typecheck` ở `package.json` gốc |

Image API là distroless, không có `curl` hay `sh`, nên binary phải tự kiểm tra chính nó. Đặt ở đầu `main()`:

```go
if len(os.Args) > 1 && os.Args[1] == "healthcheck" {
	client := http.Client{Timeout: 4 * time.Second}
	resp, err := client.Get("http://127.0.0.1:" + os.Getenv("PORT") + "/readyz")
	if err != nil || resp.StatusCode != http.StatusOK {
		os.Exit(1)
	}
	os.Exit(0)
}
```

Tắt êm, để request đang chạy không bị cắt khi deploy:

```go
stop := make(chan os.Signal, 1)
signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
<-stop
ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second) // compose chờ 30s
defer cancel()
_ = srv.Shutdown(ctx)
```

### Dự án có cấu trúc khác

| Trường hợp | Cách làm |
| --- | --- |
| Go nằm ở gốc repo | GitHub variable `API_DIR=.` (và `API_MAIN_PKG` nếu khác `./cmd/server`) |
| Go cần build tag | Sửa mặc định `GO_TAGS` trong `Dockerfile.api` (hahome dùng `nodynamic`) |
| Chỉ có API | `--services api` |
| Next.js không phải monorepo | Đưa app vào `apps/web` và thêm `pnpm-workspace.yaml`, hoặc viết Dockerfile riêng |
| Ngôn ngữ khác | Thay `Dockerfile.api`: chạy user không phải root, có `HEALTHCHECK`, nghe cổng 8080. Sửa job `api` trong `ci.yml`. Phần còn lại giữ nguyên |

## 3. Thử trên máy trước

```bash
docker build -f Dockerfile.api -t shop-api .
docker build -f Dockerfile.next --build-arg APP=web \
  --build-arg NEXT_PUBLIC_SITE_URL=https://shop.vn \
  --build-arg NEXT_PUBLIC_API_BASE_URL=https://api.shop.vn \
  --build-arg API_BASE_URL=https://api.shop.vn \
  --build-arg NEXT_PUBLIC_MEDIA_URL=https://images.shop.vn -t shop-web .
```

## 4. Các file env

Commit `*.env.example`, **không bao giờ** commit file `.env` thật (`deploy/env/.gitignore` đã chặn). Chỉnh file mẫu cho khớp biến mà dự án dùng:

- `__DB_PASSWORD__`, `__REDIS_PASSWORD__`, `__JWT_SECRET__`, `__REVALIDATE_SECRET__`, `__S3_*__`, `__MINIO_*__`: được sinh ngẫu nhiên trên server, tự khớp giữa các file.
- `change-me`: giá trị phải điền tay (SMTP, cổng thanh toán). `deploy.sh` từ chối chạy khi còn sót.

| Loại biến | Đặt ở đâu | Muốn đổi thì |
| --- | --- | --- |
| Secret và runtime | `/opt/shop/env/*.env` | Sửa file rồi `ops.sh apply <service>` |
| `NEXT_PUBLIC_*` | GitHub Variables | Build lại (push hoặc re-run CI) |
| Cổng, domain, tài nguyên, bật/tắt service | `/opt/shop/env/stack.env` | `ops.sh apply`, và `apply-caddy.sh` nếu đổi domain, cổng, bản sao |

Tiếp: [03-vps.md](03-vps.md)
