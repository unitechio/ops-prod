#!/usr/bin/env bash
# Khởi tạo một VM/VPS Ubuntu 22.04/24.04 MỚI TINH (amd64 hoặc arm64). Mỗi máy chạy một lần.
# Chỉ cần đúng file này. Chạy lại được nhiều lần, không phá cấu hình đã có.
#   scp bootstrap.sh ubuntu@<IP>: && ssh ubuntu@<IP> "sudo bash bootstrap.sh shop"
#   sudo bash bootstrap.sh [dự án ...]      tạo /opt/<dự án>; thêm dự án sau này thì chạy lại với tên mới
#   sudo bash bootstrap.sh --lock-ssh       đóng cổng SSH 22, chạy SAU khi đã vào được bằng cổng mới
# Tuỳ chọn (biến môi trường, đặt sau sudo):
#   DEPLOY_PUBKEY="ssh-ed25519 AAAA..."     public key cho GitHub Actions
#   SSH_PORT=24822                          cổng SSH mới; không đặt thì chọn ngẫu nhiên 20000-29999
#   SWAP_SIZE=4G  SERVER_TZ=Asia/Ho_Chi_Minh  DEPLOY_USER=deploy  SKIP_UPGRADE=1
# Cài: Docker + Compose, Caddy, firewall, fail2ban, tự động vá bảo mật, swap, rclone và công cụ cơ bản.
# KHÔNG dựng ứng dụng: việc đó của init.sh (máy dev) và deploy.sh (CD gọi).
set -Eeuo pipefail
trap 'echo "LỖI ở dòng ${LINENO}. Sửa xong chạy lại script được." >&2' ERR
deploy_user="${DEPLOY_USER:-deploy}"
step() { printf '\n==> %s\n' "$*"; }
die() { echo "LỖI: $*" >&2; exit 1; }
notes=()

((EUID == 0)) || die "Chạy bằng sudo."
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID}" == ubuntu ]] || die "Script chỉ hỗ trợ Ubuntu (đang là ${ID})."

ssh_port_conf=/etc/ssh/sshd_config.d/00-port.conf
oracle_rules=/etc/iptables/rules.v4
is_oracle() { grep -qs InstanceServices "${oracle_rules}"; }
listening() { [[ -n "$(ss -H -tln "( sport = :$1 )")" ]]; }

# Ghi danh sách cổng SSH rồi nạp lại. Ubuntu 24.04 nghe qua ssh.socket, 22.04 qua ssh.service.
set_ssh_ports() {
  mkdir -p /run/sshd
  # Port cộng dồn giữa các file, nên phải tắt dòng Port ở nơi khác.
  sed -i -E 's/^[[:space:]]*Port[[:space:]]/#&/' /etc/ssh/sshd_config
  printf 'Port %s\n' "$@" >"${ssh_port_conf}"
  sshd -t
  systemctl daemon-reload
  if systemctl is-active -q ssh.socket; then systemctl restart ssh.socket; else systemctl reload-or-restart ssh; fi
  sleep 1
}

open_port() { # mở một cổng TCP trên firewall của máy
  local rule line
  if ! is_oracle; then ufw allow "$1/tcp" >/dev/null; return; fi
  rule=(-p tcp -m state --state NEW -m tcp --dport "$1" -j ACCEPT)
  if ! iptables -C INPUT "${rule[@]}" 2>/dev/null; then
    # Chèn ngay trước luật REJECT, sau các luật khác (kể cả chain của cf-firewall.sh).
    line="$(iptables -L INPUT --line-numbers -n | awk '$2 == "REJECT" {print $1; exit}')"
    if [[ -n "${line}" ]]; then iptables -I INPUT "${line}" "${rule[@]}"; else iptables -A INPUT "${rule[@]}"; fi
  fi
  # Sửa thẳng file lưu: netfilter-persistent save sẽ lưu lẫn cả luật tạm của Docker.
  if ! grep -qE -- "^-A INPUT .*--dport $1 -j ACCEPT" "${oracle_rules}"; then
    sed -i "0,/^-A INPUT -j REJECT/s//-A INPUT ${rule[*]}\n&/" "${oracle_rules}"
  fi
}

close_port() {
  if ! is_oracle; then
    ufw delete allow "$1/tcp" >/dev/null 2>&1 || true
    if [[ "$1" == 22 ]]; then ufw delete allow OpenSSH >/dev/null 2>&1 || true; fi
    return
  fi
  while iptables -D INPUT -p tcp -m state --state NEW -m tcp --dport "$1" -j ACCEPT 2>/dev/null; do :; done
  sed -i -E "/^-A INPUT .*--dport $1 -j ACCEPT/d" "${oracle_rules}"
}

if [[ "${1:-}" == --lock-ssh ]]; then
  port="$(sed -n 's/^Port //p' "${ssh_port_conf}" 2>/dev/null | grep -vx 22 | tail -1 || true)"
  [[ -n "${port}" ]] || die "Chưa có cổng SSH mới. Chạy bootstrap.sh trước."
  # Bằng chứng cổng mới dùng được từ ngoài (kể cả Security List): đang có phiên SSH đi qua nó.
  [[ -n "$(ss -H -tn state established "( sport = :${port} )")" ]] ||
    die "Chưa có phiên SSH nào vào bằng cổng ${port}. Mở: ssh -p ${port} ... rồi chạy lại lệnh này trong phiên đó."
  set_ssh_ports "${port}"
  listening "${port}" || { set_ssh_ports 22 "${port}"; die "sshd không nghe cổng ${port}, đã mở lại 22."; }
  close_port 22
  echo "Xong: SSH chỉ còn cổng ${port}. Oracle Cloud: xoá luật Ingress cổng 22 trong Security List."
  exit 0
fi

for project in "$@"; do
  LC_ALL=C grep -qE '^[a-z][a-z0-9-]*$' <<<"${project}" || die "Tên dự án chỉ gồm chữ thường, số, gạch ngang: ${project}"
done
# Cổng 80/443 phải trống cho Caddy của máy này.
if command -v ss >/dev/null; then
  holder="$(ss -H -tlnp '( sport = :80 or sport = :443 )' | grep -v '"caddy"' || true)"
  [[ -z "${holder}" ]] || die "Cổng 80/443 đang bị chiếm, dừng dịch vụ đó trước (stack cũ: docker compose down, KHÔNG thêm -v):
${holder}"
fi
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

step "Cập nhật hệ thống và gói cơ bản"
apt-get update -q
if [[ -z "${SKIP_UPGRADE:-}" ]]; then apt-get -yq -o Dpkg::Options::=--force-confold upgrade; fi
apt-get install -yq ca-certificates curl gnupg jq rclone cron fail2ban unattended-upgrades openssl \
  iptables iproute2 git make unzip htop ncdu nano dnsutils
timedatectl set-timezone "${SERVER_TZ:-Asia/Ho_Chi_Minh}"
systemctl enable --now cron

step "Docker"
if command -v docker >/dev/null; then
  echo "Đã có: $(docker --version). Giữ nguyên cấu hình hiện tại."
else
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
    >/etc/apt/sources.list.d/docker.list
  mkdir -p /etc/docker
  # live-restore: nâng cấp Docker không làm dừng container.
  [[ -f /etc/docker/daemon.json ]] ||
    echo '{"live-restore": true, "log-driver": "json-file", "log-opts": {"max-size": "20m", "max-file": "5"}}' >/etc/docker/daemon.json
  apt-get update -q
  apt-get install -yq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker
docker compose version

step "Caddy"
if ! command -v caddy >/dev/null; then
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt -o /etc/apt/sources.list.d/caddy-stable.list
  chmod a+r /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -q
  apt-get install -yq caddy
fi
caddy version
install -d -m 0755 /etc/caddy/sites
install -d -m 0750 -o root -g caddy /etc/caddy/certs
# Danh sách IP Cloudflare, để Caddy lấy đúng IP khách. cf-firewall.sh cập nhật file này hằng ngày.
if [[ ! -s /etc/caddy/cloudflare-ips.caddy ]]; then
  ips="$(for v in v4 v6; do curl -fsS -m 20 --retry 3 "https://www.cloudflare.com/ips-${v}"; echo; done | grep -E '^[0-9a-fA-F.:]+/[0-9]+$')"
  echo "trusted_proxies static $(paste -sd ' ' <<<"${ips}")" >/etc/caddy/cloudflare-ips.caddy
fi
if [[ ! -f /etc/caddy/Caddyfile ]] || grep -qE 'managed-by: deploy-vps-vm|The Caddyfile is an easy way to configure' /etc/caddy/Caddyfile; then
  cat >/etc/caddy/Caddyfile <<'CADDY'
# managed-by: deploy-vps-vm
# File gốc dùng chung cho cả VPS. Mỗi dự án có một file riêng trong /etc/caddy/sites/.
{
	servers {
		# Chỉ tin CF-Connecting-IP khi kết nối đến từ Cloudflare.
		import /etc/caddy/cloudflare-ips.caddy
		client_ip_headers CF-Connecting-IP
	}
}

# Gọi thẳng vào IP hoặc tên miền lạ: ngắt kết nối, không trả lời gì.
http:// {
	abort
}

import /etc/caddy/sites/*.caddy
CADDY
  systemctl enable caddy
  systemctl reload-or-restart caddy
else
  notes+=("/etc/caddy/Caddyfile có nội dung riêng nên KHÔNG bị ghi đè. Tự thêm khối servers và dòng 'import /etc/caddy/sites/*.caddy' (xem trong bootstrap.sh).")
fi

step "User ${deploy_user}"
id "${deploy_user}" >/dev/null 2>&1 || adduser --disabled-password --gecos "" "${deploy_user}"
usermod -aG docker "${deploy_user}"
home="$(getent passwd "${deploy_user}" | cut -d: -f6)"
admin_home="$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)"
install -d -m 0700 -o "${deploy_user}" -g "${deploy_user}" "${home}/.ssh"
keys="${home}/.ssh/authorized_keys"
touch "${keys}"
# Key quản trị của bạn vào được cả user deploy, cộng thêm key riêng của GitHub Actions.
while IFS= read -r key; do
  [[ "${key}" =~ ^(ssh-|ecdsa-|sk-) ]] || continue
  grep -qxF -- "${key}" "${keys}" || echo "${key}" >>"${keys}"
done < <(cat "${admin_home}/.ssh/authorized_keys" 2>/dev/null; echo "${DEPLOY_PUBKEY:-}")
chown "${deploy_user}:${deploy_user}" "${keys}"
chmod 600 "${keys}"
if [[ -z "${DEPLOY_PUBKEY:-}" ]]; then
  notes+=("Chưa truyền DEPLOY_PUBKEY: thêm public key của GitHub Actions vào ${keys}.")
fi

for project in "$@"; do
  step "Thư mục /opt/${project}"
  for d in "" /compose /env /scripts /server /backups /state /logs; do
    install -d -m 0750 -o "${deploy_user}" -g "${deploy_user}" "/opt/${project}${d}"
  done
done

step "SSH và fail2ban"
mkdir -p /run/sshd # Ubuntu 24.04 chạy sshd qua socket, thư mục này có thể chưa có
# Chỉ tắt mật khẩu khi người đang chạy sudo đã có key, để không tự khoá mình ra ngoài.
if [[ -s "${admin_home}/.ssh/authorized_keys" ]]; then
  # 00-: sshd lấy giá trị ĐẦU TIÊN, phải đứng trước 50-cloud-init.conf.
  cat >/etc/ssh/sshd_config.d/00-hardening.conf <<'CONF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
MaxAuthTries 4
LoginGraceTime 20
MaxStartups 10:30:60
X11Forwarding no
AllowAgentForwarding no
AllowTcpForwarding local
CONF
  sshd -t
  systemctl try-reload-or-restart ssh
else
  # AllowTcpForwarding local ở trên: vẫn mở được SSH tunnel tới Postgres và console MinIO.
  notes+=("${SUDO_USER:-root} chưa có SSH key nên vẫn cho đăng nhập bằng mật khẩu. Thêm key rồi chạy lại script.")
fi
cat >/etc/fail2ban/jail.d/sshd.local <<'CONF'
[sshd]
enabled = true
backend = systemd
port = 0:65535
maxretry = 3
findtime = 10m
bantime = 1h

# Bị cấm nhiều lần trong một ngày: cấm hẳn một tuần, trên mọi cổng.
[recidive]
enabled = true
backend = auto
logpath = /var/log/fail2ban.log
banaction = %(banaction_allports)s
maxretry = 3
findtime = 1d
bantime = 1w
CONF
touch /var/log/fail2ban.log
systemctl enable fail2ban
systemctl restart fail2ban

step "Tự động vá bảo mật, giới hạn log hệ thống"
cat >/etc/apt/apt.conf.d/20auto-upgrades <<'CONF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
CONF
systemctl enable --now unattended-upgrades
mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=500M\n' >/etc/systemd/journald.conf.d/size.conf
systemctl restart systemd-journald

step "Kernel và swap"
cat >/etc/sysctl.d/99-deploy.conf <<'CONF'
net.core.somaxconn = 4096
vm.overcommit_memory = 1
vm.swappiness = 10

# Chống SYN flood, giả mạo địa chỉ, bẻ hướng gói tin
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
# Giấu thông tin kernel, chặn vài đường leo thang quyền
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.unprivileged_bpf_disabled = 1
kernel.yama.ptrace_scope = 1
fs.protected_fifos = 2
fs.protected_regular = 2
CONF
sysctl -q --system
if [[ -z "$(swapon --noheadings --show)" ]]; then
  fallocate -l "${SWAP_SIZE:-4G}" /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
fi

step "Firewall và cổng SSH"
mapfile -t current < <(sshd -T | awk '$1 == "port" {print $2}' | sort -un)
saved="$(sed -n 's/^Port //p' "${ssh_port_conf}" 2>/dev/null | grep -vx 22 | tail -1 || true)"
ssh_port="${SSH_PORT:-${saved}}"
while [[ -z "${ssh_port}" ]]; do
  ssh_port="$(shuf -i 20000-29999 -n 1)"
  if listening "${ssh_port}"; then ssh_port=""; fi
done
[[ "${ssh_port}" =~ ^[0-9]+$ ]] && ((ssh_port >= 1024 && ssh_port <= 65535)) || die "SSH_PORT phải từ 1024 đến 65535"
if [[ " ${current[*]} " != *" ${ssh_port} "* ]] && listening "${ssh_port}"; then die "Cổng ${ssh_port} đang có dịch vụ khác dùng"; fi

if is_oracle; then
  # Image Oracle Cloud có sẵn iptables chặn mọi cổng trừ SSH; bật UFW đè lên có thể làm VM không boot được.
  notes+=("Oracle Cloud: mở TCP 80, 443 và ${ssh_port} trong VCN → Security List (Ingress) trên Console, script không làm được bước này.")
else
  apt-get install -yq ufw
fi
for port in "${current[@]}" "${ssh_port}" 80 443; do open_port "${port}"; done
if ! is_oracle; then
  ufw default deny incoming
  ufw --force enable
fi

# Cổng cũ vẫn mở cho tới khi chạy --lock-ssh, để không tự khoá mình ra ngoài.
if [[ " ${current[*]} " != *" ${ssh_port} "* ]]; then
  set_ssh_ports "${current[@]}" "${ssh_port}"
  listening "${ssh_port}" || { set_ssh_ports "${current[@]}"; die "sshd không nghe được cổng ${ssh_port}, đã trả lại cổng cũ."; }
fi
if listening 22; then
  notes+=("SSH đang nghe CẢ cổng 22 và ${ssh_port}. Vào thử bằng 'ssh -p ${ssh_port} ...', rồi trong phiên đó chạy: sudo bash bootstrap.sh --lock-ssh")
fi

step "Kết quả"
printf '  %-22s %s\n' "Kiến trúc" "$(dpkg --print-architecture)" "Docker" "$(docker --version)" \
  "Cổng SSH" "${ssh_port}" "Caddy" "$(caddy version | cut -d' ' -f1)" "RAM / swap" "$(free -h | awk 'NR>1 {printf "%s ", $2}')"
for s in docker caddy fail2ban cron unattended-upgrades; do
  printf '  %-22s %s\n' "$s" "$(systemctl is-active "$s" || true)"
done
if [[ -f /var/run/reboot-required ]]; then notes+=("Có bản vá kernel: sudo reboot khi tiện."); fi
for n in "${notes[@]}"; do printf '\n!! %s\n' "$n"; done
cat <<DONE

Xong. Trước khi đóng phiên này, MỞ CỬA SỔ KHÁC và thử: ssh -p ${ssh_port} ${deploy_user}@<IP>
Bước tiếp: docs/03-vps.md mục 3
DONE
