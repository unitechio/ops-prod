# 10. Checklist trước khi go-live

Chép file này vào issue của dự án và tick từng mục.

**VPS**
- [ ] SSH bằng key vào được cả user quản trị và `deploy`; mật khẩu đã tắt
- [ ] IP tĩnh (Oracle: Reserved Public IP)
- [ ] `sudo ops.sh security` không còn mục `SỬA`
- [ ] Đã reboot thử một lần, sau đó `ops.sh health` toàn OK

- [ ] Đã chạy `bootstrap.sh --lock-ssh`, cổng 22 không còn vào được

**Domain và Cloudflare**
- [ ] `@`, `www`, `cms`, `api` đều Proxied; SSL Full (strict)
- [ ] `curl -m 5 -k https://<IP_VPS>` bị timeout
- [ ] Email của domain vẫn gửi và nhận được
- [ ] WAF Managed Ruleset bật, có rate limit cho đăng nhập

**Ứng dụng**
- [ ] Không còn tài khoản demo; mật khẩu admin đã đổi
- [ ] Gửi form, đăng nhập CMS, upload ảnh, gửi email đều chạy
- [ ] API ghi đúng IP thật của khách, không phải IP Cloudflare hay `172.x`
- [ ] `SITE_INDEXABLE=true` (staging thì `false`)

**CI/CD**
- [ ] `main` được bảo vệ, bắt buộc CI xanh
- [ ] Environment `production` chỉ cho phép nhánh `main`
- [ ] Đã rollback thử bằng `ops.sh rollback` **và** bằng CD → Run workflow

**Backup**
- [ ] `ops.sh backup` đẩy được lên R2; `ops.sh restore list` thấy file
- [ ] `ops.sh verify-backup` thành công
- [ ] Dùng MinIO: `ops.sh minio backup` thành công, đã thử `minio restore`
- [ ] Cron đã cài (`crontab -l`)
- [ ] File env đã lưu trong trình quản lý mật khẩu

**Giám sát và tải**
- [ ] Nhận được Telegram khi `docker stop shop-web` quá 5 phút, và tin hồi phục khi bật lại
- [ ] Có dịch vụ kiểm tra uptime từ bên ngoài
- [ ] k6 profile `load` đạt ngưỡng với lượng khách dự kiến
- [ ] Nếu bật `api-lb`: dừng `shop-api` thì site vẫn chạy
