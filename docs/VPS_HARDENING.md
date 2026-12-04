# VPS hardening

Optional host-level hardening for a Debian or Ubuntu VPS that is exposed
directly to the internet. The PHP proxy remains the AbuseIPDB API; these
scripts protect the host itself:

- **nftables**: default deny on ports that are not explicitly allowed, with
  rate-limited logs for dropped packets;
- **fail2ban**: bans SSH brute force and port scans;
- **abuseipdb-report**: reports a ban to AbuseIPDB, with a per-IP rate limit;
- **abuseipdb-check**: asks AbuseIPDB for information about an IP.

The scripts are bash and do not need PHP on the VPS. If `php-abuseipdb-api` is
reachable, the reporter can use the proxy and its queue. Otherwise it can call
the AbuseIPDB API directly.

## Files

```text
vps/
  audit.sh                                  # read-only audit
  setup.sh                                  # installation
  nftables/phpabuse.nft.in                  # nftables template
  fail2ban/filter.d/phpabuse-portscan.conf  # reads drops from the kernel log
  fail2ban/action.d/abuseipdb-agent.conf    # report action
  fail2ban/jail.d/phpabuse.local            # sshd + portscan jails
  bin/abuseipdb-report.sh                   # rate-limited report
  bin/abuseipdb-check.sh                    # IP lookup
  logrotate/abuseipdb-agent                 # log rotation
  systemd/phpabuse-firewall.service         # loads the table at boot
```

## 1. Audit (read-only)

Copy the directory to the server and run the audit as root:

```bash
scp -r vps <user>@<server>:/tmp/
ssh <user>@<server>
sudo bash /tmp/vps/audit.sh
```

Review especially:

- the sockets in `LISTEN` on `0.0.0.0` or `[::]`;
- `PasswordAuthentication yes` (disable it after installing a key, see below);
- existing `ufw`, `firewalld`, Docker or panel rules.

If `ufw` or `firewalld` is active, stop here. `setup.sh` refuses to add a
second firewall unless you re-run it with `FORCE=1` after reviewing the audit.

## 2. Setup

The default allows only `22`, `80` and `443`. Add any other public port before
applying the rules:

```bash
cd /tmp/vps
sudo ALLOW_TCP="22 80 443" bash setup.sh
```

Preview the changes without applying them:

```bash
sudo bash setup.sh --dry-run
```

The script:

1. installs `nftables`, `fail2ban` and `curl`;
2. writes `/etc/nftables.d/phpabuse.nft` and the
   `phpabuse-firewall.service` unit (without changing `/etc/nftables.conf`);
3. installs the fail2ban jails;
4. applies the firewall with an **automatic rollback after 5 minutes**.

The rollback is intentional: if a rule blocks SSH, the firewall removes itself.

## 3. Confirm

After the setup, open a **new terminal** and verify that SSH still works:

```bash
ssh <user>@<server>
```

If it works, cancel the rollback:

```bash
sudo systemctl stop phpabuse-rollback.timer
```

If it does not work, wait five minutes and reconnect.

Check the status:

```bash
sudo nft list table inet phpabuse
sudo fail2ban-client status
sudo fail2ban-client status sshd
sudo fail2ban-client status phpabuse-portscan
```

## 4. AbuseIPDB

Edit `/etc/abuseipdb-agent.conf` (created with mode `0600`):

```bash
sudoedit /etc/abuseipdb-agent.conf
```

### Option A: through php-abuseipdb-api (recommended)

```ini
ABUSEIPDB_PROXY_URL="https://api.example.com/api/abuseipdb.php"
ABUSEIPDB_PROXY_TOKEN="your-API_KEY_CUSTOM"
ABUSEIPDB_API_KEY=""
```

The proxy queues reports and merges them per IP, respecting the AbuseIPDB
limit of one report per IP every 15 minutes. Keep `ENABLE_QUEUE` enabled and
schedule `src/cron/flush.php`.

### Option B: directly to AbuseIPDB

```ini
ABUSEIPDB_PROXY_URL=""
ABUSEIPDB_PROXY_TOKEN=""
ABUSEIPDB_API_KEY="your-abuseipdb-key"
```

The agent still keeps a local 15-minute rate limit per IP.

Test it:

```bash
sudo abuseipdb-check 8.8.8.8
sudo abuseipdb-report 203.0.113.7 14 "manual test"
```

## 5. Whitelist and ports

Add your administrative IP to `/etc/fail2ban/jail.d/phpabuse.local`:

```ini
[DEFAULT]
ignoreip = 127.0.0.1/8 ::1 203.0.113.10
```

Restart the service:

```bash
sudo systemctl restart fail2ban
```

To allow additional public ports, re-run the setup with an updated
`ALLOW_TCP`:

```bash
sudo ALLOW_TCP="22 80 443 8080 8443" bash setup.sh
```

Ports published by Docker are forwarded, so this `input` chain does not block
them. Services running on the host, including panel or node services, are
blocked unless they are listed.

## 6. SSH: disable password authentication

Install your public key first, then verify that key-based login works:

```bash
# on your workstation
ssh-keygen -t ed25519 -C "admin@example"
ssh-copy-id -p 22 <user>@<server>

# on the server, only after the key login works
sudo sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
sudo sed -i 's/^#\?KbdInteractiveAuthentication.*/KbdInteractiveAuthentication no/' /etc/ssh/sshd_config
sudo sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin prohibit-password/' /etc/ssh/sshd_config
sudo sshd -t && sudo systemctl reload ssh
```

Check for overrides in `/etc/ssh/sshd_config.d/*.conf`:

```bash
sudo sshd -T | grep -Ei 'passwordauthentication|permitrootlogin'
```

## 7. Useful commands

```bash
# Manual ban
sudo fail2ban-client set phpabuse-portscan banip 203.0.113.7

# Unban
sudo fail2ban-client set phpabuse-portscan unbanip 203.0.113.7

# Dropped packets (port scans)
sudo journalctl -k -f | grep PHPABUSE_DROP

# AbuseIPDB agent log
sudo tail -f /var/log/abuseipdb-agent.log
```

## 8. Rollback and uninstall

```bash
sudo systemctl stop phpabuse-rollback.timer 2>/dev/null || true
sudo systemctl disable --now phpabuse-firewall.service 2>/dev/null || true
sudo systemctl disable --now fail2ban 2>/dev/null || true
sudo rm -f /etc/systemd/system/phpabuse-firewall.service \
           /etc/fail2ban/filter.d/phpabuse-portscan.conf \
           /etc/fail2ban/action.d/abuseipdb-agent.conf \
           /etc/fail2ban/jail.d/phpabuse.local \
           /usr/local/bin/abuseipdb-report \
           /usr/local/bin/abuseipdb-check \
           /etc/nftables.d/phpabuse.nft
sudo systemctl daemon-reload
```

## Notes and limitations

- **Cloudflare**: a proxied domain does not protect direct connections to the
  origin IP. If the origin must only be reached through Cloudflare, restrict
  `80` and `443` to Cloudflare ranges and configure `real_ip` in the web
  server. Do not enable nginx jails before that, or you may ban Cloudflare
  edge addresses.
- **Port scans**: the nftables log is rate-limited (20 packets per second
  globally). It catches noisy scans, not every probe.
- **False positives**: do not ban on the first failure. Tune `maxretry` and
  `findtime` in `phpabuse.local`.
- **Docker**: published container ports are forwarded by Docker and are not
  affected by this `input` chain. Containers using `network_mode: host` are
  treated as host services.
- **IPv6**: dropped packets on closed ports are logged and dropped for IPv6
  too. Debian's `nftables-allports` fail2ban action bans IPv4 only; a dedicated
  IPv6 action is needed for IPv6 bans on open ports.
- **GDPR**: logs contain IP addresses, which are personal data. Rotate them and
  keep them only as long as necessary.
