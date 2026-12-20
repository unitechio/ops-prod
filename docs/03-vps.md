# 03. Chuẩn bị VPS / VM

Ubuntu 22.04 hoặc 24.04, amd64 hoặc arm64. Cấu hình mặc định (api, web, admin, postgres, redis) đặt giới hạn tổng khoảng 3,3 GB RAM; thêm MinIO là 4,3 GB, thêm `api-2` và `web-2` nữa là khoảng 5,8 GB.

| VPS | Phù hợp |
| --- | --- |
| 2 vCPU / 4 GB | Một dự án, không bản sao |
| 4 vCPU / 8 GB | Một dự án có cân bằng tải, hoặc hai dự án nhỏ |
| 1 GB RAM | Không đủ cho cả bộ; chỉ chạy `--services api` và giảm các `*_MEM_LIMIT` |

## Nếu dùng Oracle Cloud

1. **Networking → Reserved Public IP**: gán IP tĩnh. IP mặc định là ephemeral, mất khi tạo lại VM.
2. **VCN → Security List → Ingress**: thêm TCP `80` và `443` từ `0.0.0.0/0` (`bootstrap.sh` mở iptables trên VM, `cf-firewall.sh` sẽ lọc theo IP Cloudflare). Cổng 22 nên giới hạn về IP của bạn nếu IP cố định.
3. User đăng nhập là `ubuntu`.
4. Shape **Ampere A1** là ARM: dùng `init.sh --arch arm64` và đặt GitHub variable `BUILD_RUNNER=ubuntu-24.04-arm` và `BUILD_PLATFORM=linux/arm64`. Image amd64 sẽ báo `exec format error`.
5. `bootstrap.sh` nhận ra image Oracle và **không bật UFW**: Oracle có sẵn iptables chặn mọi cổng trừ SSH, đè UFW lên có thể làm VM không boot được.
6. VM Always Free để không (CPU, mạng thấp kéo dài) có thể bị Oracle thu hồi. Chuyển tài khoản sang Pay As You Go để tránh, và luôn có backup ngoài VM.

File private key (`ssh-key-*.key`) không được để trong thư mục có thể commit. Chuyển vào `~/.ssh`:

```powershell
Move-Item D:\Code\OWNER\Oracle\ssh-key-2026-12-15.key $HOME\.ssh\oracle.key
icacls $HOME\.ssh\oracle.key /inheritance:r /grant:r "$($env:USERNAME):(R)"
ssh -i $HOME\.ssh\oracle.key ubuntu@<IP>
```

## 1. Tạo key riêng cho deploy

Mỗi dự án một key, không dùng key cá nhân. Chạy trong Git Bash:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/shop_deploy -N "" -C "shop deploy"
```

## 2. Chạy bootstrap

`bootstrap.sh` là một file độc lập, không cần gì khác. Từ thư mục `deploy-vps-vm`:

```bash
VPS=ubuntu@<IP>                                     # thêm -i ~/.ssh/oracle.key nếu cần
scp bootstrap.sh $VPS:
ssh $VPS "sudo DEPLOY_PUBKEY='$(cat ~/.ssh/shop_deploy.pub)' bash bootstrap.sh shop"
```

Script cập nhật hệ thống; cài Docker, Caddy, fail2ban, rclone và công cụ cơ bản; tạo swap 4 GB, user `deploy`, `/opt/shop`; chỉ mở cổng SSH, 80, 443; tắt đăng nhập SSH bằng mật khẩu (chỉ khi bạn đã có key). Chạy lại được nhiều lần. Thêm dự án thứ hai vào cùng VM: chạy lại với tên mới.

Nếu VM đã chạy stack từ bản `bootstrap.sh` cũ (`~/stack-prod`), script sẽ dừng vì cổng 80/443 bị chiếm. Backup DB cũ nếu cần, rồi `cd ~/stack-prod && docker compose down` (**không** thêm `-v`, nếu không sẽ mất dữ liệu).

**Trước khi đóng phiên SSH hiện tại**, mở cửa sổ khác kiểm tra cả hai đường vào:

```bash
ssh $VPS
ssh -p <CỔNG_MỚI> -i ~/.ssh/shop_deploy deploy@<IP> docker ps
```

### Đổi cổng SSH

Cổng 22 bị bot quét liên tục. Bootstrap chọn một cổng ngẫu nhiên (hoặc `SSH_PORT=24822` do bạn đặt) và in ra ở cuối. Lúc này **cả hai cổng đều mở**, để bạn không tự khoá mình ngoài VM:

1. Oracle: thêm Ingress TCP cho cổng mới trong Security List.
2. Vào bằng cổng mới: `ssh -p <CỔNG_MỚI> ubuntu@<IP>`.
3. **Trong chính phiên đó**: `sudo bash bootstrap.sh --lock-ssh`. Script từ chối nếu chưa có phiên nào đi qua cổng mới.
4. Xoá luật Ingress cổng 22 trong Security List.

Cho gọn, thêm vào `~/.ssh/config` trên máy bạn, sau đó chỉ cần `ssh shop`:

```text
Host shop
  HostName <IP>
  Port <CỔNG_MỚI>
  User deploy
  IdentityFile ~/.ssh/shop_deploy
```

Quên cổng: xem `/etc/ssh/sshd_config.d/00-port.conf` qua Serial Console của nhà cung cấp. Cổng lạ chỉ giảm nhiễu từ bot; thứ thật sự bảo vệ là chỉ cho đăng nhập bằng key.

### VPS đã chạy dự án khác (ví dụ hahome)

- Docker, Caddy đã có thì giữ nguyên, không khởi động lại.
- `/etc/caddy/Caddyfile` có nội dung riêng thì **không bị ghi đè**. Tự thêm khối `servers { ... }` và dòng `import /etc/caddy/sites/*.caddy` (xem phần Caddy trong `bootstrap.sh`), rồi `sudo systemctl reload caddy`.
- UFW đang tắt sẽ được bật với các cổng SSH, 80, 443. Dịch vụ khác cần mở cổng thì `ufw allow` trước.

## 3. Đưa file lên và sinh env

Từ thư mục gốc của dự án (đã chạy `init.sh`):

```bash
D="ssh -p <CỔNG_MỚI> -i $HOME/.ssh/shop_deploy deploy@<IP>"
(cd deploy && tar -czf - --exclude='*.env' .) | $D "tar -xzf - -C /opt/shop"
$D "bash /opt/shop/scripts/init-env.sh"
```

Đăng nhập bằng user `deploy`, điền các giá trị script liệt kê, rồi lưu một bản vào trình quản lý mật khẩu:

```bash
nano /opt/shop/env/api.env
nano /opt/shop/env/ops.env
```

Thêm vào `~/.bashrc` của `deploy` cho gọn:

```bash
alias shop='bash /opt/shop/scripts/ops.sh'      # shop status, shop logs api, shop backup...
```

> User `deploy` thuộc nhóm `docker`, tương đương quyền root trên VPS. Bảo vệ key deploy như key root.

Tiếp: [04-cloudflare-domain.md](04-cloudflare-domain.md)
