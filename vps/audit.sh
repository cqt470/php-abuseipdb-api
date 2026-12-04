#!/usr/bin/env bash
# Read-only audit of a VPS before installing the firewall.
# Run as root: bash audit.sh
set -uo pipefail

section() { printf '\n===== %s =====\n' "$*"; }

section "System"
cat /etc/os-release 2>/dev/null | sed -n '1,8p'
uname -a
timedatectl 2>/dev/null | sed -n '1,6p'

section "Listening sockets"
ss -tulpn 2>/dev/null || netstat -tulpn 2>/dev/null || true

section "SSH effective configuration"
if command -v sshd >/dev/null 2>&1; then
    sshd -T 2>/dev/null | grep -Ei '^(port|permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|allowusers|allowgroups) ' || true
else
    echo "sshd not found"
fi
echo
echo "sshd_config.d overrides:"
find /etc/ssh/sshd_config.d -maxdepth 1 -type f -name '*.conf' -print 2>/dev/null | while read -r f; do
    echo "--- $f"
    grep -Ev '^\s*(#|$)' "$f" || true
done

section "Firewall: nftables"
if command -v nft >/dev/null 2>&1; then
    nft list ruleset 2>/dev/null || true
else
    echo "nft not installed"
fi

section "Firewall: ufw / firewalld / iptables"
command -v ufw >/dev/null 2>&1 && ufw status verbose 2>/dev/null || echo "ufw: not installed"
command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state 2>/dev/null || echo "firewalld: not installed"
command -v iptables >/dev/null 2>&1 && iptables -S 2>/dev/null | sed -n '1,80p' || true
command -v ip6tables >/dev/null 2>&1 && ip6tables -S 2>/dev/null | sed -n '1,80p' || true

section "Containers"
if command -v docker >/dev/null 2>&1; then
    docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}' 2>/dev/null || true
else
    echo "docker: not installed"
fi
command -v podman >/dev/null 2>&1 && podman ps --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}' 2>/dev/null || true

section "fail2ban"
command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client status 2>/dev/null || echo "fail2ban: not installed"

section "Recent kernel log"
journalctl -k -n 30 --no-pager 2>/dev/null || dmesg 2>/dev/null | tail -30 || true

section "Pending security updates"
if command -v apt >/dev/null 2>&1; then
    apt-get -s upgrade 2>/dev/null | grep -E '^Inst .*security' | sed -n '1,40p' || true
fi

section "Disk / memory"
df -h / 2>/dev/null || true
free -h 2>/dev/null || true
