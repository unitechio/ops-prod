# 05. GitHub CI/CD

## 1. Repository variables

**Settings → Secrets and variables → Actions → Variables → Repository.** Các biến này dùng ở điều kiện của job nên phải đặt ở cấp repository, không phải environment.

| Tên | Ví dụ | Ghi chú |
| --- | --- | --- |
| `DEPLOY_SERVICES` | `api web admin` | Cách nhau bằng dấu cách. Mặc định cả ba |
| `PROD_WEB_SITE_URL` | `https://shop.vn` | Bắt buộc nếu có web/admin |
| `PROD_PUBLIC_API_BASE_URL` | `https://api.shop.vn` | Bắt buộc nếu có web/admin |
| `PROD_MEDIA_URL` | `https://images.shop.vn` | |
| `PROD_TURNSTILE_SITE_KEY` | | Tuỳ chọn |
| `WEB_BUILD_SKIP_API_FETCH` | `true` | Build web không gọi API |
| `API_DIR`, `API_MAIN_PKG` | `apps/api`, `./cmd/server` | Chỉ đặt khi khác mặc định |
| `BUILD_RUNNER`, `BUILD_PLATFORM` | `ubuntu-24.04-arm`, `linux/arm64` | **Bắt buộc với Oracle A1 (ARM)**; `init.sh` in sẵn giá trị |

## 2. Environment `production`

**Settings → Environments → New environment → `production`.** Deployment branches: chỉ `main`. Muốn duyệt tay trước khi lên production thì bật Required reviewers (repo private cần gói trả phí phù hợp).

| Loại | Tên | Giá trị |
| --- | --- | --- |
| Variable | `PROD_DEPLOY_PATH` | `/opt/shop` |
| Secret | `PROD_HOST` | IP VPS |
| Secret | `PROD_USER` | `deploy` |
| Secret | `PROD_SSH_PORT` | Cổng SSH mới do `bootstrap.sh` in ra |
| Secret | `PROD_SSH_KEY` | Nội dung `~/.ssh/shop_deploy` (private key) |
| Secret | `PROD_KNOWN_HOSTS` | Kết quả `ssh-keyscan -p <CỔNG_MỚI> <IP>` |

Bằng `gh` trong Git Bash:

```bash
export MSYS_NO_PATHCONV=1      # thiếu dòng này /opt/shop bị đổi thành C:/Program Files/Git/opt/shop
gh variable set DEPLOY_SERVICES --body "api web admin"
gh variable set PROD_WEB_SITE_URL --body "https://shop.vn"
gh variable set PROD_PUBLIC_API_BASE_URL --body "https://api.shop.vn"
gh variable set PROD_MEDIA_URL --body "https://images.shop.vn"
gh api -X PUT "repos/{owner}/{repo}/environments/production" >/dev/null
gh variable set PROD_DEPLOY_PATH --env production --body "/opt/shop"
gh secret set PROD_HOST --env production --body "<IP>"
gh secret set PROD_USER --env production --body "deploy"
gh secret set PROD_SSH_PORT --env production --body "<CỔNG_MỚI>"
gh secret set PROD_SSH_KEY --env production < ~/.ssh/shop_deploy
ssh-keyscan -p <CỔNG_MỚI> <IP> 2>/dev/null | gh secret set PROD_KNOWN_HOSTS --env production
```

So dấu vân tay host key với `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` chạy trên VPS, để chắc không bị chen giữa.

Không cần PAT: CD dùng `GITHUB_TOKEN` của chính lần chạy để VPS pull image. Chỉ khi package bị gắn với repo khác mới thêm `GHCR_PULL_USERNAME` và `GHCR_PULL_TOKEN` (PAT classic, quyền `read:packages`).

## 3. Bảo vệ nhánh `main`

**Settings → Rules → Rulesets**: yêu cầu pull request, yêu cầu check `api`, `frontend`, `deploy-assets` xanh, chặn force push. Ai push được vào `main` là deploy được lên production.

## 4. Luồng chạy

| Sự kiện | Chạy gì |
| --- | --- |
| Pull request vào `main` | CI |
| Merge / push vào `main` | CI, xanh thì CD build image và deploy |
| Actions → CD → Run workflow | Deploy lại hoặc rollback về `image_tag` (SHA đầy đủ 40 ký tự), không build |

CD chạy bằng workflow trên nhánh mặc định, nên lần đầu phải merge `ci.yml` và `cd.yml` vào `main` trước.

## 5. Lần deploy đầu tiên

1. `init-env.sh` đã chạy, env đã điền ([03](03-vps.md)).
2. Push lên `main`, theo dõi bằng `gh run watch`.
3. Trên VPS: `ops.sh status`, rồi `sudo bash /opt/shop/server/apply-caddy.sh` nếu chưa chạy.
4. Cài cron: `bash /opt/shop/scripts/install-cron.sh` (user `deploy`).
5. Đi hết [10-checklist-go-live.md](10-checklist-go-live.md).

## 6. Rollback

| Cách | Khi nào |
| --- | --- |
| `ops.sh rollback` trên VPS | Nhanh nhất, không cần GitHub. Về bản tốt gần nhất |
| CD → Run workflow với SHA cũ | Bản cũ hơn, image không còn trên VPS |
| `git revert` rồi push | Sửa lâu dài, để `main` khớp với production |

**Rollback không đưa schema DB về như cũ.** Nếu API tự chạy migration khi khởi động (như hahome), bản cũ phải chạy được trên schema mới. Viết migration theo hai bước: bản N thêm cột mới, bản N+1 mới xoá cột cũ. Mỗi lần deploy đều có backup `predeploy` để quay về khi thật sự cần.

Deploy hỏng thì CD báo đỏ và gửi Telegram; mặc định không tự rollback, vì lý do trên. Migration luôn tương thích ngược thì đặt `AUTO_ROLLBACK=true` trong `stack.env`.

## 7. Lỗi thường gặp

| Triệu chứng | Xử lý |
| --- | --- |
| `Thiếu PROD_... trong environment production` | Thêm secret/variable đúng cấp (mục 1 và 2) |
| `Permission denied (publickey)` | Public key chưa có trong `/home/deploy/.ssh/authorized_keys` |
| `Host key verification failed` | VPS cài lại, đổi IP hoặc đổi cổng SSH: chạy lại `ssh-keyscan`, cập nhật secret |
| `Thiếu file env trên server` | Chưa chạy `init-env.sh`, hoặc `COMPOSE_PROFILES` bật service không có env |
| `còn giá trị change-me` | Điền nốt file env được nêu |
| `denied` / `403` khi pull | Package → Package settings → Manage Actions access: thêm repo này |
| `exec format error` | Image sai kiến trúc: xem `BUILD_PLATFORM` |
| `container ... is unhealthy` | Log 200 dòng cuối nằm ngay trong output CD; thường là sai DB password hoặc thiếu biến env |
| `bad interpreter: ^M` | File `.sh` bị CRLF: kiểm tra `.gitattributes`, rồi `git add --renormalize .` |

Tiếp: [06-can-bang-tai.md](06-can-bang-tai.md)
