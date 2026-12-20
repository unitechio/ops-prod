#!/usr/bin/env bash
# Chỉ cho Cloudflare vào cổng 80/443, và cho Caddy biết IP Cloudflare để lấy IP thật của khách.
#   sudo bash cf-firewall.sh install   cài firewall, tự cập nhật hằng ngày và sau khi reboot
#   sudo bash cf-firewall.sh remove    gỡ firewall
#   sudo bash cf-firewall.sh ips       chỉ cập nhật danh sách IP cho Caddy
# Chỉ install khi MỌI domain trên VPS này đã bật Proxied trên Cloudflare.
# Dùng chain riêng đứng đầu INPUT nên chạy được cùng UFW lẫn iptables có sẵn của Oracle Cloud.
set -Eeuo pipefail
((EUID == 0)) || { echo "Chạy bằng sudo." >&2; exit 1; }
cache=/var/lib/cf-firewall
snippet=/etc/caddy/cloudflare-ips.caddy
mkdir -p "${cache}"

fetch() { # v4|v6
  local tmp="${cache}/$1.tmp"
  if curl -fsS -m 20 --retry 3 "https://www.cloudflare.com/ips-$1" -o "${tmp}" &&
    [[ "$(grep -cE '^[0-9a-fA-F.:]+/[0-9]+$' "${tmp}")" -ge 5 ]]; then
    grep -E '^[0-9a-fA-F.:]+/[0-9]+$' "${tmp}" >"${cache}/$1"
  fi
  rm -f "${tmp}"
  # Tải lỗi thì dùng danh sách lần trước.
  [[ -s "${cache}/$1" ]] || { echo "Không lấy được danh sách IP Cloudflare ($1)" >&2; return 1; }
}

update_caddy() {
  local new
  new="trusted_proxies static $(cat "${cache}/v4" "${cache}/v6" | paste -sd ' ')"
  if [[ "$(cat "${snippet}" 2>/dev/null || true)" != "${new}" ]]; then
    printf '%s\n' "${new}" >"${snippet}"
    chmod 644 "${snippet}"
    if systemctl is-active -q caddy; then systemctl reload caddy; fi
  fi
}

apply_rules() { # iptables|ip6tables, v4|v6
  {
    echo '*filter'
    echo ':CF-WEB - [0:0]'
    echo '-A CF-WEB -i lo -j ACCEPT'
    sed 's/.*/-A CF-WEB -s & -j ACCEPT/' "${cache}/$2"
    echo '-A CF-WEB -j DROP'
    echo COMMIT
  } | "$1-restore" --noflush
  local jump=(INPUT -p tcp -m multiport --dports "80,443" -j CF-WEB)
  "$1" -I "${jump[0]}" 1 "${jump[@]:1}"
  # Bỏ bản cũ ở vị trí sau, chỉ giữ luật vừa chèn ở đầu.
  "$1" -L INPUT --line-numbers -n | awk '$2 == "CF-WEB" && $1 > 1 {print $1}' | sort -rn |
    while read -r line; do "$1" -D INPUT "${line}"; done
}

case "${1:-}" in
  ips)
    fetch v4
    fetch v6
    update_caddy
    ;;
  update)
    fetch v4
    fetch v6
    update_caddy
    apply_rules iptables v4
    apply_rules ip6tables v6
    ;;
  install)
    install -m 0755 "${BASH_SOURCE[0]}" /usr/local/sbin/cf-firewall
    cat >/etc/systemd/system/cf-firewall.service <<'UNIT'
[Unit]
Description=Only allow Cloudflare to reach ports 80/443
Wants=network-online.target
After=network-online.target ufw.service netfilter-persistent.service docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/cf-firewall update

[Install]
WantedBy=multi-user.target
UNIT
    cat >/etc/systemd/system/cf-firewall.timer <<'UNIT'
[Unit]
Description=Refresh Cloudflare IP ranges daily

[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
UNIT
    systemctl daemon-reload
    systemctl enable cf-firewall.service
    systemctl enable --now cf-firewall.timer
    systemctl start cf-firewall.service
    iptables -S CF-WEB | tail -3
    echo "Đã chặn truy cập thẳng vào 80/443."
    ;;
  remove)
    systemctl disable --now cf-firewall.timer cf-firewall.service 2>/dev/null || true
    rm -f /etc/systemd/system/cf-firewall.{service,timer} /usr/local/sbin/cf-firewall
    systemctl daemon-reload
    for ipt in iptables ip6tables; do
      while "${ipt}" -D INPUT -p tcp -m multiport --dports 80,443 -j CF-WEB 2>/dev/null; do :; done
      "${ipt}" -F CF-WEB 2>/dev/null || true
      "${ipt}" -X CF-WEB 2>/dev/null || true
    done
    echo "Đã gỡ."
    ;;
  *)
    sed -n '2,7p' "${BASH_SOURCE[0]}"
    exit 1
    ;;
esac
