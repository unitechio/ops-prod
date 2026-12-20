# Deploy VPS/VM: bộ mẫu production

Rút ra từ hệ thống deploy của `hahome-latest`, tham số hoá để dùng lại cho dự án khác. Docker Compose, GHCR, GitHub Actions, Caddy, Cloudflare, PostgreSQL 17, Redis 8, lưu file bằng **MinIO hoặc R2**.

```text
bootstrap.sh   chạy trên VM mới tinh: cài mọi thứ máy cần, siết bảo mật, đổi cổng SSH. Mỗi VM một lần
init.sh        chạy trên máy dev: đưa bộ deploy vào một dự án. Mỗi dự án một lần
beszel-arcane/ bootstrap riêng cho monitoring: một VM quản lý, các VM khác chạy agent
template/      Dockerfile, workflow CI/CD, compose, env mẫu, script server, image MinIO
docs/          hướng dẫn theo đúng thứ tự thực hiện
```

## Chạy nhanh

```bash
# 1. Máy dev: đưa bộ deploy vào dự án
bash init.sh D:/Code/OWNER/shop --name shop --domain shop.vn --storage minio --arch arm64

# 2. VM mới: cài đặt
ssh-keygen -t ed25519 -f ~/.ssh/shop_deploy -N "" -C "shop deploy"
scp bootstrap.sh ubuntu@<IP>:
ssh ubuntu@<IP> "sudo DEPLOY_PUBKEY='$(cat ~/.ssh/shop_deploy.pub)' bash bootstrap.sh shop"

# bootstrap in ra cổng SSH mới. Vào bằng cổng đó, rồi đóng cổng 22:
ssh -t -p <CỔNG_MỚI> ubuntu@<IP> "sudo bash bootstrap.sh --lock-ssh"

# 3. Đưa file lên, sinh mật khẩu (chạy từ thư mục dự án)
D="ssh -p <CỔNG_MỚI> -i $HOME/.ssh/shop_deploy deploy@<IP>"
(cd deploy && tar -czf - --exclude='*.env' .) | $D "tar -xzf - -C /opt/shop && bash /opt/shop/scripts/init-env.sh"

# 4. Cloudflare + chứng chỉ (docs/04), GitHub (docs/05), rồi push lên main

# 5. Trên VM, sau khi có chứng chỉ
sudo bash /opt/shop/server/apply-caddy.sh
sudo bash /opt/shop/server/cf-firewall.sh install      # khi mọi domain đã Proxied
bash /opt/shop/scripts/install-cron.sh                 # user deploy
```

Hằng ngày: `bash /opt/shop/scripts/ops.sh status | health | logs api | load | errors 24h | security | backup | rollback`

## Tài liệu

| | Nội dung |
| --- | --- |
| [01](docs/01-kien-truc.md) | Kiến trúc |
| [02](docs/02-ap-dung-du-an.md) | Áp dụng vào dự án, chọn MinIO hay R2 |
| [03](docs/03-vps.md) | VPS, Oracle Cloud |
| [04](docs/04-cloudflare-domain.md) | Domain, TLS, WAF, R2 |
| [05](docs/05-github-cicd.md) | GitHub CI/CD |
| [06](docs/06-can-bang-tai.md) | Cân bằng tải |
| [07](docs/07-backup-restore.md) | Backup và restore |
| [08](docs/08-van-hanh.md) | Log, tải, cảnh báo, sự cố |
| [09](docs/09-bao-mat.md) | Bảo mật |
| [10](docs/10-checklist-go-live.md) | Checklist go-live |
| [11](docs/11-minio.md) | MinIO |
| [Monitoring](beszel-arcane/README.md) | Beszel + Arcane |

## Cập nhật template

Sửa script ở `template/` trước, rồi chép `deploy/compose`, `deploy/scripts`, `deploy/server` sang từng dự án: các thư mục này không chứa gì riêng của dự án. Không ghi đè `deploy/env`.
