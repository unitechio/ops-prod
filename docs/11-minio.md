# 11. MinIO

Dùng khi dự án tạo bằng `init.sh --storage minio`.

## Đọc trước: tình trạng của MinIO

Bản cộng đồng **đã ngừng phát triển** (repo GitHub archived từ 2026). Hệ quả:

- Docker Hub và Quay **không còn image** `minio/minio`. Vì vậy image được lưu thành file trong `deploy/minio/` và đi cùng dự án.
- Lỗ hổng mới **không được vá** ở bản cộng đồng. Đáng ngại nhất là [CVE-2026-40344](https://github.com/minio/minio/security/advisories/GHSA-9c4q-hq6p-c237) và [CVE-2026-41145](https://github.com/minio/minio/security/advisories/GHSA-hv4r-mvr4-25vw): chỉ cần biết access key (lộ trong mọi presigned URL) là ghi được file mà không cần secret.

Bộ này giảm rủi ro bằng cách không để MinIO tiếp xúc trực tiếp với Internet:

| Đường vào | Cho phép |
| --- | --- |
| `images.shop.vn` | Chỉ GET/HEAD từng file trong bucket media |
| `s3.shop.vn` | Chỉ presigned URL tới đúng bucket media; chặn các header mà hai CVE trên cần |
| Cổng 19000, 19001 | Chỉ `127.0.0.1` |
| Ứng dụng | Tài khoản riêng, chỉ có quyền trên bucket media, không phải root |

Đừng nới các luật trong `apply-caddy.sh`, đừng publish cổng MinIO ra ngoài. Không cần upload thẳng từ trình duyệt thì để trống `S3_DOMAIN`, cho API nhận file rồi ghi vào MinIO: an toàn hơn hẳn.

Đây là biện pháp giảm thiểu, không phải bản vá. Về lâu dài nên chuyển sang R2, hoặc MinIO AIStor (bản thương mại của hãng, có gói miễn phí cần license) bằng cách đặt `MINIO_IMAGE` trong `stack.env`; AIStor chưa được thử với bộ này.

## File image đi kèm

| File | Nguồn | Dùng cho |
| --- | --- | --- |
| `minio-2025-09-07-amd64.tar.gz` (58 MB) | Image có sẵn trên máy dev | VPS Intel/AMD |
| `minio-2025-10-15-arm64.tar.gz` (51 MB) | Tự build từ mã nguồn chính thức | Oracle A1 và VPS ARM |

`init.sh --arch` chỉ chép file đúng kiến trúc. `deploy.sh` tự nạp trên VPS khi chưa có, không cần mạng. GitHub sẽ cảnh báo file trên 50 MB nhưng vẫn nhận (giới hạn 100 MB).

Bản 2025-09-07 còn [CVE-2025-62506](https://github.com/minio/minio/security/advisories/GHSA-jjjj-jwhf-8rgr) (leo thang quyền từ service account), bản 2025-10-15 đã vá. Bộ này không tạo service account, nhưng nên đổi bản amd64 luôn:

```bash
bash deploy/minio/save-image.sh 2025-10-15 amd64
rm deploy/minio/minio-2025-09-07-amd64.tar.gz
```

## Cấu hình

`init-env.sh` sinh tài khoản ngẫu nhiên vào `minio.env` và `api.env`. Mỗi lần deploy, `minio.sh init` bảo đảm bucket, quyền và tài khoản ứng dụng tồn tại.

| Biến trong `api.env` | Dùng để |
| --- | --- |
| `S3_ENDPOINT=minio:9000` | Server đọc/ghi trong mạng Docker |
| `S3_PUBLIC_ENDPOINT=https://s3.shop.vn` | Ký presigned URL cho trình duyệt |
| `STORAGE_PUBLIC_URL=https://images.shop.vn` | Link ảnh công khai: `<URL>/<key>`, không có tên bucket |

Cần **hai client**, vì chữ ký gắn với tên miền: URL ký bằng `minio:9000` thì trình duyệt không mở được.

```go
opts := func(secure bool) *minio.Options {
	return &minio.Options{
		Creds:        credentials.NewStaticV4(accessKey, secretKey, ""),
		Secure:       secure,
		Region:       "us-east-1", // phải đặt, để lúc ký không gọi mạng
		BucketLookup: minio.BucketLookupPath,
	}
}
internal, err := minio.New("minio:9000", opts(false)) // PutObject, RemoveObject, StatObject
public, err := minio.New("s3.shop.vn", opts(true))    // chỉ PresignedPutObject, PresignedGetObject
```

Dùng lại code storage của hahome thì phải sửa hai chỗ: `config.Validate` đang từ chối `STORAGE_PROVIDER=s3` ở production, và code chỉ có một client.

Giới hạn cần nhớ: `s3.shop.vn` nhận tối đa 100 MB mỗi file (cũng là giới hạn của Cloudflare gói Free/Pro). Mọi file trong bucket media đều xem được nếu biết đường dẫn, nên key phải có UUID và tài liệu riêng tư không để ở đây.

## Vận hành

```bash
bash /opt/shop/scripts/ops.sh minio info       # dung lượng, số file
bash /opt/shop/scripts/ops.sh minio backup     # cron 3:30 hằng ngày, xem 07
bash /opt/shop/scripts/ops.sh logs minio
```

Mở console qua SSH tunnel, rồi vào `http://localhost:19001`, đăng nhập bằng `MINIO_ROOT_*` trong `minio.env`:

```bash
ssh -p <CỔNG_MỚI> -i ~/.ssh/shop_deploy -N -L 19001:127.0.0.1:19001 deploy@<IP>     # cổng là MINIO_CONSOLE_PORT
```

## Thêm MinIO vào dự án đang chạy

1. Chạy `init.sh --storage minio` vào một thư mục trống, cùng `--name`, `--domain`, `--slot`.
2. Chép `deploy/minio/` và `deploy/env/minio.env.example` sang dự án.
3. Trên VPS, tạo `/opt/shop/env/minio.env` (chmod 600), thay mỗi `__...__` bằng `openssl rand -hex 10` (access key), `openssl rand -hex 20` (secret key), `openssl rand -hex 24` (mật khẩu root).
4. Thêm khối `S3_*` vào `api.env` với cùng access key và secret key.
5. Thêm vào `stack.env`: `minio` trong `COMPOSE_PROFILES`, cùng `MEDIA_DOMAIN`, `S3_DOMAIN`, `MEDIA_BUCKET`, `MINIO_PORT`, `MINIO_CONSOLE_PORT`.
6. Push để CD chạy (nó gửi file image lên VPS), rồi `apply-caddy.sh` và `install-cron.sh`.

## Chuyển từ MinIO sang R2

`STORAGE_PUBLIC_URL` và key giữ nguyên nên không phải sửa dữ liệu: chép file bằng `rclone copy` sang bucket R2, gắn domain `images.shop.vn` cho bucket, đổi khối storage trong `api.env` sang `R2_*`, bỏ `minio` khỏi `COMPOSE_PROFILES`.
