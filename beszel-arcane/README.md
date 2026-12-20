# Monitoring: Beszel + Arcane

- **Beszel**: CPU, RAM, ổ đĩa, mạng, từng container, lịch sử, cảnh báo Telegram.
- **Arcane**: xem và quản trị Docker của mọi VM trên một giao diện.

Chỉ **một VM** làm hub. Các VM khác chạy agent nhẹ (tối đa 384 MB RAM), tự kết nối về hub qua mạng riêng, không mở cổng nào. Mọi thứ nằm trong một file: `bootstrap.sh`.

```text
VM hub (mạng riêng 10.0.0.x)                    VM khác
  beszel        127.0.0.1 + IP riêng :30090 ◄──── beszel-agent
  arcane        127.0.0.1 + IP riêng :30552 ◄──── arcane-agent
  beszel-agent  (theo dõi chính hub)
```

Cần trước: VM đã có Docker, tức là đã chạy [`../bootstrap.sh`](../bootstrap.sh).

## 1. Cài hub

```bash
scp -P <CỔNG_SSH> beszel-arcane/bootstrap.sh ubuntu@<IP_HUB>:monitoring.sh
ssh -t -p <CỔNG_SSH> ubuntu@<IP_HUB> "sudo bash monitoring.sh hub"
```

Script tự dò IP riêng, sinh mật khẩu, khởi động và thêm luôn chính VM này vào danh sách theo dõi.

## 2. Mở giao diện

Giao diện không mở ra Internet, chỉ vào qua SSH tunnel:

```bash
ssh -p <CỔNG_SSH> -N -L 30090:127.0.0.1:30090 -L 30552:127.0.0.1:30552 deploy@<IP_HUB>
```

- Beszel: <http://localhost:30090>
- Arcane: <http://localhost:30552>

Tài khoản: `sudo bash /opt/monitoring/bootstrap.sh password` trên hub. Đổi mật khẩu Arcane và bật passkey/MFA ngay. Đổi mật khẩu Beszel thì sửa cả `BESZEL_PASSWORD` trong `/opt/monitoring/.env`, vì các lệnh `alerts` và `status` dùng nó.

## 3. Thêm VM khác

1. Oracle: trong Security List của **hub**, thêm Ingress TCP `30090` và `30552`, nguồn là **IP riêng** của VM kia (ví dụ `10.0.0.63/32`). Không bao giờ để nguồn `0.0.0.0/0`.
2. Trên hub: `sudo bash /opt/monitoring/bootstrap.sh join` in ra một dòng lệnh.
3. Chép `bootstrap.sh` sang VM kia và chạy đúng dòng lệnh đó.

Mỗi VM cần một mã mới. Mã là bí mật: nó cho phép máy khác đăng ký vào hub.

Hai VM không chung mạng riêng (khác VCN, khác nhà cung cấp): cài Tailscale hoặc WireGuard trên cả hai, đặt `BIND_IP=<IP Tailscale của hub>` khi chạy lệnh `hub`. Script từ chối bind vào IP public.

## 4. Cảnh báo

```bash
sudo TELEGRAM_BOT_TOKEN=... TELEGRAM_CHAT_ID=... bash /opt/monitoring/bootstrap.sh alerts
```

| Cảnh báo | Ngưỡng |
| --- | --- |
| VM mất kết nối | 3 phút |
| CPU, RAM | trên 90% trong 10 phút |
| Ổ đĩa | trên 85% |

Script gửi một tin thử; token sai là báo ngay. Chạy lại (không cần `TELEGRAM_*`) mỗi khi thêm VM. Kênh khác: `ALERT_URL="discord://..."` theo cú pháp [Shoutrrr](https://beszel.dev/guide/notifications/).

**Hub chết thì không ai báo.** Vẫn cần một dịch vụ bên ngoài (UptimeRobot, Better Stack) theo dõi website.

## 5. Vận hành

| Việc | Lệnh (`/opt/monitoring/bootstrap.sh`) |
| --- | --- |
| Trạng thái mọi VM | `status` |
| Backup cấu hình | `backup`, tự chạy Chủ nhật, giữ 4 bản trong `/opt/monitoring/backups`. Chép một bản ra ngoài VM, file chứa secret |
| Nâng phiên bản | Sửa `BESZEL_VERSION`/`ARCANE_VERSION` ở đầu file, chạy `backup`, rồi `hub` trên hub và `agent` (không cần mã) trên VM khác |
| Gỡ | `docker compose --project-directory /opt/monitoring down`, rồi xoá `/opt/monitoring` |

Khôi phục hub: giải nén backup vào `/opt/monitoring` trên VM mới, rồi chạy `hub`. Nếu IP riêng đổi thì sửa `BIND_IP` trong `.env` trước và thêm lại các agent.

## Lưu ý

- **Vào được Arcane là có quyền root trên mọi VM.** Vì vậy nó chỉ mở ở `127.0.0.1` và IP riêng. Đừng đặt domain công khai cho nó, trừ khi có Cloudflare Access phía trước.
- Kết nối agent về hub là HTTP thường: chỉ dùng trong mạng riêng hoặc qua VPN.
- Dùng Arcane để **xem**, đừng sửa hay cập nhật container của `/opt/<dự án>` từ đó: lần deploy kế tiếp của CD sẽ ghi đè.
- `check-health.sh` của từng dự án vẫn cần: nó kiểm tra domain, HTTP và tuổi backup, những thứ Beszel không biết.

`old/` là bản cài tay trước đây (tách `vm1`/`vm2`), giữ để tham khảo. Bản đó không khởi động được vì compose đòi `BESZEL_TOKEN` trước khi hub kịp chạy để cấp.
