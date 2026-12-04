#!/usr/bin/env bash
# Read-only VPS audit before installing phpabuse host hardening.
# Run as root: sudo bash audit.sh
set -uo pipefail

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RED=$'\033[31m'
    GREEN=$'\033[32m'
    YELLOW=$'\033[33m'
    BLUE=$'\033[34m'
    CYAN=$'\033[36m'
    BOLD=$'\033[1m'
    DIM=$'\033[2m'
    RESET=$'\033[0m'
else
    RED='' GREEN='' YELLOW='' BLUE='' CYAN='' BOLD='' DIM='' RESET=''
fi

CRIT=()
WARN=()
OK=()
INFO=()

add_crit() { CRIT+=("$1"); }
add_warn() { WARN+=("$1"); }
add_ok()   { OK+=("$1"); }
add_info() { INFO+=("$1"); }

has_cmd() { command -v "$1" >/dev/null 2>&1; }

section() {
    printf '\n%s%s== %s ==%s\n' "$BOLD" "$CYAN" "$1" "$RESET"
}

kv() {
    printf '  %s%-22s%s %s\n' "$DIM" "$1" "$RESET" "$2"
}

mark() {
    local level="$1" msg="$2"
    case "$level" in
        CRIT) printf '  %s%s[CRIT]%s %s\n' "$BOLD" "$RED" "$RESET" "$msg" ;;
        WARN) printf '  %s%s[WARN]%s %s\n' "$BOLD" "$YELLOW" "$RESET" "$msg" ;;
        OK)   printf '  %s%s[ OK ]%s %s\n' "$BOLD" "$GREEN" "$RESET" "$msg" ;;
        INFO) printf '  %s%s[INFO]%s %s\n' "$BOLD" "$BLUE" "$RESET" "$msg" ;;
    esac
}

detail() {
    printf '         %s%s%s\n' "$DIM" "$1" "$RESET"
}

print_cmd() {
    local title="$1"; shift
    printf '  %s%s:%s\n' "$DIM" "$title" "$RESET"
    if "$@" 2>/dev/null; then
        :
    else
        printf '    %s(unavailable)%s\n' "$DIM" "$RESET"
    fi
}

section "System"
os_name="$(. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-unknown}")"
kernel="$(uname -srmo 2>/dev/null || uname -a)"
uptime_h="$(uptime -p 2>/dev/null || true)"
kv "OS" "${os_name:-unknown}"
kv "Kernel" "${kernel:-unknown}"
[[ -n "$uptime_h" ]] && kv "Uptime" "$uptime_h"
if has_cmd timedatectl; then
    tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
    ntp="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
    [[ -n "$tz" ]] && kv "Timezone" "$tz"
    [[ -n "$ntp" ]] && kv "NTP synced" "$ntp"
    if [[ "$ntp" == "yes" ]]; then
        add_ok "System clock is NTP synchronized"
    elif [[ -n "$ntp" ]]; then
        add_warn "System clock is not NTP synchronized"
    fi
fi

section "Listening sockets"
if has_cmd ss; then
    ss -tulpn 2>/dev/null || true
    echo
    public_lines="$(ss -H -tulpn 2>/dev/null | awk '
        {
            local=$5; proc=$NF;
            addr=local; port=local;
            sub(/:[^:]*$/, "", addr);
            sub(/^.*:/, "", port);
            gsub(/^\[|\]$/, "", addr);
            if (addr=="0.0.0.0" || addr=="::" || addr=="*") {
                printf "    - %s %s (%s)\n", $1, local, proc
            }
        }' || true)"
    if [[ -n "$public_lines" ]]; then
        mark WARN "Services listening on all interfaces (0.0.0.0/::):"
        printf '%s\n' "$public_lines"
        add_warn "Some services listen on 0.0.0.0/::; confirm each port is intended to be public"
    else
        mark OK "No services listening on 0.0.0.0/:: detected"
        add_ok "No wildcard public listeners detected"
    fi
else
    mark WARN "ss not found; cannot inspect listening sockets"
    add_warn "ss not found; listening sockets were not audited"
fi

section "SSH"
if has_cmd sshd; then
    sshd_t="$(sshd -T 2>/dev/null || true)"
    port="$(printf '%s\n' "$sshd_t" | awk '/^port /{print $2; exit}')"
    permit_root="$(printf '%s\n' "$sshd_t" | awk '/^permitrootlogin /{print $2; exit}')"
    pass_auth="$(printf '%s\n' "$sshd_t" | awk '/^passwordauthentication /{print $2; exit}')"
    kbd_auth="$(printf '%s\n' "$sshd_t" | awk '/^kbdinteractiveauthentication /{print $2; exit}')"
    pub_auth="$(printf '%s\n' "$sshd_t" | awk '/^pubkeyauthentication /{print $2; exit}')"

    kv "Port" "${port:-unknown}"
    kv "PermitRootLogin" "${permit_root:-unknown}"
    kv "PasswordAuthentication" "${pass_auth:-unknown}"
    kv "KbdInteractiveAuthentication" "${kbd_auth:-unknown}"
    kv "PubkeyAuthentication" "${pub_auth:-unknown}"

    case "$permit_root" in
        yes)
            mark CRIT "Root SSH login is allowed with password/any configured method"
            add_crit "SSH PermitRootLogin is yes; disable after verifying key access"
            ;;
        prohibit-password|forced-commands-only|no)
            mark OK "Root SSH login is restricted ($permit_root)"
            add_ok "SSH PermitRootLogin is restricted"
            ;;
        *)
            mark WARN "Could not determine PermitRootLogin"
            add_warn "SSH PermitRootLogin could not be determined"
            ;;
    esac

    case "$pass_auth" in
        yes)
            mark WARN "Password authentication is enabled"
            add_warn "SSH PasswordAuthentication is enabled; prefer key-only after testing"
            ;;
        no)
            mark OK "Password authentication is disabled"
            add_ok "SSH PasswordAuthentication is disabled"
            ;;
    esac

    case "$kbd_auth" in
        yes)
            mark WARN "Keyboard-interactive authentication is enabled"
            add_warn "SSH KbdInteractiveAuthentication is enabled; verify it is intended"
            ;;
        no)
            mark OK "Keyboard-interactive authentication is disabled"
            ;;
    esac

    if [[ "$pub_auth" == "no" ]]; then
        mark CRIT "Public key authentication is disabled"
        add_crit "SSH PubkeyAuthentication is disabled"
    fi

    echo
    printf '  %sConfig overrides:%s\n' "$DIM" "$RESET"
    overrides_found=0
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        overrides_found=1
        printf '    %s%s%s\n' "$BOLD" "$f" "$RESET"
        grep -Ev '^\s*(#|$)' "$f" 2>/dev/null | sed 's/^/      /' || true
    done < <(find /etc/ssh/sshd_config.d -maxdepth 1 -type f -name '*.conf' 2>/dev/null | sort)
    if [[ "$overrides_found" -eq 0 ]]; then
        detail "none"
    fi
else
    mark WARN "sshd not found"
    add_warn "sshd not found; SSH configuration was not audited"
fi

section "Firewall / nftables"
if has_cmd nft; then
    ruleset="$(nft list ruleset 2>/dev/null || true)"
    if [[ -z "$ruleset" ]]; then
        mark WARN "nftables ruleset is empty"
        add_warn "nftables ruleset is empty; host may be unfiltered"
    else
        mark OK "nftables ruleset is present"
        add_ok "nftables ruleset is present"
        tables="$(printf '%s\n' "$ruleset" | awk '/^table /{print $2" "$3}' | sort -u || true)"
        if [[ -n "$tables" ]]; then
            printf '  %sTables:%s\n' "$DIM" "$RESET"
            printf '%s\n' "$tables" | sed 's/^/    - /'
        fi
        if printf '%s\n' "$ruleset" | grep -q 'table inet phpabuse'; then
            mark INFO "phpabuse table already exists"
            add_info "phpabuse nftables table already exists"
        fi
        other_tables="$(printf '%s\n' "$ruleset" | awk '/^table /{print $2" "$3}' | grep -v '^inet phpabuse$' || true)"
        if [[ -n "$other_tables" ]]; then
            mark WARN "Existing nftables tables detected besides phpabuse"
            detail "Review them before applying; phpabuse loads its own table but does not flush others."
            add_warn "Existing nftables tables detected; review for conflicts before applying phpabuse"
        fi
        if printf '%s\n' "$ruleset" | grep -q 'tailscale0\|ts-input\|ts-forward'; then
            mark INFO "Tailscale nftables rules detected"
            add_info "Tailscale nftables rules detected; preserve tailscale0/UDP 41641"
        fi
    fi
    echo
    print_cmd "nft list ruleset" nft list ruleset
else
    mark WARN "nft not installed"
    add_warn "nft not installed"
fi

section "Other firewalls / conflicts"
ufw_active=0
firewalld_active=0
if has_cmd ufw; then
    ufw_status="$(ufw status 2>/dev/null || true)"
    printf '%s\n' "$ufw_status"
    if printf '%s\n' "$ufw_status" | grep -q '^Status: active'; then
        ufw_active=1
        mark WARN "ufw is active; phpabuse setup.sh will refuse unless FORCE=1"
        add_warn "ufw is active; avoid running two firewalls without review"
    else
        mark OK "ufw installed but not active"
    fi
else
    mark INFO "ufw not installed"
fi

if has_cmd firewall-cmd; then
    if firewall-cmd --state 2>/dev/null | grep -q running; then
        firewalld_active=1
        mark WARN "firewalld is running; phpabuse setup.sh will refuse unless FORCE=1"
        add_warn "firewalld is active; avoid running two firewalls without review"
    else
        mark OK "firewalld present but not running"
    fi
else
    mark INFO "firewalld not installed"
fi

if has_cmd iptables; then
    ipt_rules="$(iptables -S 2>/dev/null | grep -vc '^-P ' || true)"
    ip6t_rules="$(ip6tables -S 2>/dev/null | grep -vc '^-P ' || true)"
    kv "iptables rules (non-policy)" "${ipt_rules:-0}"
    kv "ip6tables rules (non-policy)" "${ip6t_rules:-0}"
fi

section "Containers / exposure"
docker_found=0
if has_cmd docker; then
    docker_found=1
    docker_ps="$(docker ps --format '{{.Names}}\t{{.Ports}}' 2>/dev/null || true)"
    if [[ -n "$docker_ps" ]]; then
        mark WARN "Docker containers detected; published ports bypass nftables input chain"
        printf '%s\n' "$docker_ps" | sed 's/^/    - /'
        add_warn "Docker published ports bypass the nftables input chain; review container exposure"
    else
        mark OK "Docker installed, no running containers"
    fi
else
    mark INFO "Docker not installed"
fi
if has_cmd podman; then
    podman_ps="$(podman ps --format '{{.Names}}\t{{.Ports}}' 2>/dev/null || true)"
    if [[ -n "$podman_ps" ]]; then
        mark WARN "Podman containers detected; review published ports"
        printf '%s\n' "$podman_ps" | sed 's/^/    - /'
        add_warn "Podman published ports detected; review container exposure"
    else
        mark INFO "Podman installed, no running containers"
    fi
fi
if [[ "$docker_found" -eq 0 ]] && ! has_cmd podman; then
    add_ok "No Docker/Podman runtime detected"
fi

section "fail2ban"
if has_cmd fail2ban-client; then
    f2b_status="$(fail2ban-client status 2>/dev/null || true)"
    if [[ -n "$f2b_status" ]]; then
        printf '%s\n' "$f2b_status"
        mark OK "fail2ban is installed"
        add_ok "fail2ban is installed"
        if printf '%s\n' "$f2b_status" | grep -q 'phpabuse-portscan'; then
            add_info "phpabuse-portscan jail already present"
        fi
    else
        mark WARN "fail2ban-client exists but status could not be read"
        add_warn "fail2ban status could not be read"
    fi
else
    mark WARN "fail2ban is not installed"
    add_warn "fail2ban is not installed"
fi

section "Pending security updates"
if has_cmd apt-get; then
    sec_updates="$(apt-get -s upgrade 2>/dev/null | grep -c '^Inst .*security' || true)"
    if [[ "${sec_updates:-0}" -gt 0 ]]; then
        mark WARN "$sec_updates security updates pending"
        apt-get -s upgrade 2>/dev/null | grep '^Inst .*security' | sed -n '1,20p' | sed 's/^/    - /' || true
        add_warn "$sec_updates pending security updates"
    else
        mark OK "No pending security updates detected by apt simulation"
        add_ok "No pending security updates detected"
    fi
else
    mark INFO "apt-get not available; skipped update check"
fi

section "Resources"
if has_cmd df; then df -h / 2>/dev/null | sed 's/^/  /' || true; fi
if has_cmd free; then free -h 2>/dev/null | sed 's/^/  /' || true; fi

section "Summary"
printf '  %s%sCritical:%s %s  %s%sWarnings:%s %s  %s%sOK:%s %s  %s%sInfo:%s %s\n' \
    "$BOLD" "$RED" "$RESET" "${#CRIT[@]}" \
    "$BOLD" "$YELLOW" "$RESET" "${#WARN[@]}" \
    "$BOLD" "$GREEN" "$RESET" "${#OK[@]}" \
    "$BOLD" "$BLUE" "$RESET" "${#INFO[@]}"
echo

if ((${#CRIT[@]})); then
    printf '%s%sCritical findings:%s\n' "$BOLD" "$RED" "$RESET"
    for f in "${CRIT[@]}"; do printf '  %s[CRIT]%s %s\n' "$RED" "$RESET" "$f"; done
    echo
fi
if ((${#WARN[@]})); then
    printf '%s%sWarnings:%s\n' "$BOLD" "$YELLOW" "$RESET"
    for f in "${WARN[@]}"; do printf '  %s[WARN]%s %s\n' "$YELLOW" "$RESET" "$f"; done
    echo
fi
if ((${#OK[@]})); then
    printf '%s%sOK:%s\n' "$BOLD" "$GREEN" "$RESET"
    for f in "${OK[@]}"; do printf '  %s[ OK ]%s %s\n' "$GREEN" "$RESET" "$f"; done
    echo
fi
if ((${#INFO[@]})); then
    printf '%s%sInfo:%s\n' "$BOLD" "$BLUE" "$RESET"
    for f in "${INFO[@]}"; do printf '  %s[INFO]%s %s\n' "$BLUE" "$RESET" "$f"; done
    echo
fi

printf '%sReview the findings before running setup.sh.%s\n' "$DIM" "$RESET"
if ((${#CRIT[@]})); then
    exit 2
elif ((${#WARN[@]})); then
    exit 1
fi
exit 0
