#!/usr/bin/env bash
# Install a minimal host firewall + fail2ban + AbuseIPDB reporter on a
# directly exposed Debian/Ubuntu VPS.
#
# Defaults:
#   SSH_PORT=22
#   ALLOW_TCP="22 80 443"
#
# Examples:
#   bash setup.sh
#   ALLOW_TCP="22 80 443 8080 8443" bash setup.sh
#   bash setup.sh --dry-run
#   FORCE=1 bash setup.sh   # even if ufw/firewalld is already active
#
# Safety: the nftables table is removed automatically after 5 minutes unless
# you confirm from a NEW SSH session that everything still works.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SSH_PORT="${SSH_PORT:-22}"
ALLOW_TCP="${ALLOW_TCP:-22 80 443}"
DRY_RUN=0
ASSUME_YES=0
ROLLBACK_SECONDS="${ROLLBACK_SECONDS:-300}"

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --yes|-y) ASSUME_YES=1 ;;
        --help|-h) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage; exit 1 ;;
    esac
    shift
done

if [[ $EUID -ne 0 ]]; then
    echo "run as root (sudo bash setup.sh)" >&2
    exit 1
fi

if [[ "${FORCE:-0}" != "1" ]]; then
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
        echo "ufw is active: this script would add a second firewall." >&2
        echo "Review the audit first, or re-run with FORCE=1 if you really want this." >&2
        exit 1
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state 2>/dev/null | grep -q running; then
        echo "firewalld is active: this script would add a second firewall." >&2
        echo "Review the audit first, or re-run with FORCE=1 if you really want this." >&2
        exit 1
    fi
fi

ALLOW_TCP="$(printf '%s' "${ALLOW_TCP//,/ }" | xargs)"
ALLOW_TCP_NFT="$(printf '%s' "$ALLOW_TCP" | tr ' ' ',')"

if [[ -z "$ALLOW_TCP" ]]; then
    echo "ALLOW_TCP is empty" >&2
    exit 1
fi

case " $ALLOW_TCP " in
    *" $SSH_PORT "*) ;;
    *)
        echo "SSH_PORT=$SSH_PORT is not in ALLOW_TCP=\"$ALLOW_TCP\"; refusing to lock you out." >&2
        exit 1
        ;;
esac

run() {
    if (( DRY_RUN )); then
        printf '  [dry-run] %s\n' "$*"
    else
        "$@"
    fi
}

say() {
    printf '\n== %s ==\n' "$*"
}

say "Plan"
cat <<EOF
  SSH port:       $SSH_PORT
  Allowed TCP:    $ALLOW_TCP
  nftables table: inet phpabuse (default deny, logged drops)
  fail2ban:       sshd + phpabuse-portscan
  AbuseIPDB:      /usr/local/bin/abuseipdb-report
  Rollback:       table removed after ${ROLLBACK_SECONDS}s unless confirmed
EOF

if (( ! ASSUME_YES )); then
    say "Current listening sockets"
    ss -tulpn || true
    echo
    echo "Make sure every internet-facing port you need is in ALLOW_TCP."
    read -r -p "Continue? [y/N] " answer || answer=""
    [[ "$answer" =~ ^[yY]$ ]] || { echo "aborted"; exit 1; }
fi

say "Installing packages"
run apt-get update -qq
run env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    nftables fail2ban curl ca-certificates

say "Installing scripts and configuration"
run install -d -m 0755 /etc/nftables.d /usr/local/bin
run install -d -m 0700 /var/lib/abuseipdb-agent/reported
run install -m 0755 "$SCRIPT_DIR/bin/abuseipdb-report.sh" /usr/local/bin/abuseipdb-report
run install -m 0755 "$SCRIPT_DIR/bin/abuseipdb-check.sh" /usr/local/bin/abuseipdb-check

run install -m 0644 "$SCRIPT_DIR/fail2ban/filter.d/phpabuse-portscan.conf" /etc/fail2ban/filter.d/phpabuse-portscan.conf
run install -m 0644 "$SCRIPT_DIR/fail2ban/action.d/abuseipdb-agent.conf" /etc/fail2ban/action.d/abuseipdb-agent.conf
run install -m 0644 "$SCRIPT_DIR/fail2ban/jail.d/phpabuse.local" /etc/fail2ban/jail.d/phpabuse.local
run install -m 0644 "$SCRIPT_DIR/logrotate/abuseipdb-agent" /etc/logrotate.d/abuseipdb-agent
run install -m 0644 "$SCRIPT_DIR/systemd/phpabuse-firewall.service" /etc/systemd/system/phpabuse-firewall.service

if [[ ! -f /etc/abuseipdb-agent.conf ]]; then
    if (( DRY_RUN )); then
        echo "  [dry-run] create /etc/abuseipdb-agent.conf (0600)"
    else
        umask 077
        cat > /etc/abuseipdb-agent.conf <<'EOF'
# Use the php-abuseipdb-api proxy (recommended if it is reachable):
ABUSEIPDB_PROXY_URL=""
ABUSEIPDB_PROXY_TOKEN=""

# Or call AbuseIPDB directly (the proxy is not required):
ABUSEIPDB_API_KEY=""
EOF
        chmod 600 /etc/abuseipdb-agent.conf
        umask 022
    fi
else
    echo "  kept existing /etc/abuseipdb-agent.conf"
fi

say "Generating nftables rules"
tmp="$(mktemp)"
sed "s/__ALLOW_TCP__/$ALLOW_TCP_NFT/g" "$SCRIPT_DIR/nftables/phpabuse.nft.in" > "$tmp"
if (( DRY_RUN )); then
    echo "  [dry-run] install /etc/nftables.d/phpabuse.nft"
    sed -n '1,80p' "$tmp"
    rm -f "$tmp"
else
    install -m 0644 "$tmp" /etc/nftables.d/phpabuse.nft
    rm -f "$tmp"
fi

if (( ! DRY_RUN )); then
    say "Testing fail2ban configuration"
    if ! fail2ban-client -t; then
        echo "fail2ban configuration is invalid, nothing was applied" >&2
        exit 1
    fi
fi

run systemctl daemon-reload
run systemctl enable phpabuse-firewall.service

if (( ! DRY_RUN )); then
    say "Scheduling automatic rollback (${ROLLBACK_SECONDS}s)"
    systemctl stop phpabuse-rollback.timer 2>/dev/null || true
    systemctl reset-failed phpabuse-rollback.service 2>/dev/null || true
    if command -v systemd-run >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
        systemd-run --unit=phpabuse-rollback --on-active="$ROLLBACK_SECONDS" \
            /bin/bash -c 'systemctl disable --now phpabuse-firewall.service' >/dev/null
    else
        nohup bash -c "sleep $ROLLBACK_SECONDS; systemctl disable --now phpabuse-firewall.service" \
            >/dev/null 2>&1 &
    fi

    say "Applying nftables rules"
    systemctl restart phpabuse-firewall.service
fi

say "Enabling services"
run systemctl enable fail2ban
if (( ! DRY_RUN )); then
    systemctl restart fail2ban
fi

say "Status"
if (( DRY_RUN )); then
    echo "  [dry-run] nft list table inet phpabuse"
    echo "  [dry-run] fail2ban-client status"
else
    nft list table inet phpabuse 2>/dev/null || true
    fail2ban-client status || true
    fail2ban-client status sshd || true
    fail2ban-client status phpabuse-portscan || true
fi

cat <<EOF

====================================================================
 The firewall will be REMOVED in ${ROLLBACK_SECONDS} seconds unless you
 confirm that you can still log in.

 1. Open a NEW terminal and connect to this server:
      ssh -p $SSH_PORT <user>@<this-server-ip>

 2. If the new session works, keep the firewall:
      systemctl stop phpabuse-rollback.timer

 3. If it does not work, wait ${ROLLBACK_SECONDS} seconds. The table is
    deleted automatically and you can reconnect.

 Configure AbuseIPDB in /etc/abuseipdb-agent.conf, then test:
      abuseipdb-check 8.8.8.8

 Verify bans:
      fail2ban-client status phpabuse-portscan
      journalctl -k -f | grep PHPABUSE_DROP

 Add your admin IP to /etc/fail2ban/jail.d/phpabuse.local (ignoreip).
====================================================================
EOF
