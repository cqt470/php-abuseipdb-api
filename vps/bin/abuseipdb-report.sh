#!/usr/bin/env bash
# Report an IP to AbuseIPDB, with a per-IP rate limit (AbuseIPDB accepts one
# report per IP every 15 minutes).
#
# Two modes, chosen by /etc/abuseipdb-agent.conf:
#   - proxy:  ABUSEIPDB_PROXY_URL + ABUSEIPDB_PROXY_TOKEN (php-abuseipdb-api)
#   - direct: ABUSEIPDB_API_KEY
#
# Usage: abuseipdb-report.sh <ip> [category] [comment]
set -euo pipefail

ip="${1:?usage: $0 <ip> [category] [comment]}"
category="${2:-14}"
comment="${3:-Banned by fail2ban}"

if ! [[ "$ip" =~ ^[0-9a-fA-F:.]+$ ]]; then
    echo "abuseipdb-report: invalid IP: $ip" >&2
    exit 2
fi

CONFIG_FILE="${ABUSEIPDB_AGENT_CONFIG:-/etc/abuseipdb-agent.conf}"
STATE_DIR="${ABUSEIPDB_AGENT_STATE:-/var/lib/abuseipdb-agent}"
LOG_FILE="${ABUSEIPDB_AGENT_LOG:-/var/log/abuseipdb-agent.log}"
MIN_INTERVAL="${ABUSEIPDB_MIN_INTERVAL:-900}"

# shellcheck disable=SC1090
if [[ -r "$CONFIG_FILE" ]]; then
    # shellcheck disable=SC1090
    . "$CONFIG_FILE"
fi

install -d -m 0700 "$STATE_DIR/reported"
touch "$LOG_FILE"
chmod 600 "$LOG_FILE"
find "$STATE_DIR/reported" -type f -mtime +30 -delete 2>/dev/null || true

log() {
    printf '%s %s\n' "$(date -Is)" "$*" >> "$LOG_FILE"
    logger -t abuseipdb-agent "$*" 2>/dev/null || true
}

comment="${comment//$'\n'/ }"
comment="${comment//$'\r'/ }"
comment="${comment//$'\t'/ }"

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

key="$(printf '%s' "$ip" | sha256sum | awk '{print $1}')"
now="$(date +%s)"
last="0"
[[ -f "$STATE_DIR/reported/$key" ]] && last="$(cat "$STATE_DIR/reported/$key" 2>/dev/null || echo 0)"

if (( now - last < MIN_INTERVAL )); then
    echo "abuseipdb-report: $ip already reported $((now - last))s ago, skipped" >&2
    exit 0
fi

proxy_url="${ABUSEIPDB_PROXY_URL:-}"
proxy_token="${ABUSEIPDB_PROXY_TOKEN:-}"
api_key="${ABUSEIPDB_API_KEY:-}"

if [[ -n "$proxy_url" && -n "$proxy_token" ]]; then
    payload="{\"action\":\"report\",\"ip\":\"$(json_escape "$ip")\",\"categories\":[$category],\"comment\":\"$(json_escape "$comment")\"}"
    if ! response="$(curl -sS -m 20 -w $'\n%{http_code}' \
        -X POST "$proxy_url" \
        -H "Authorization: Bearer $proxy_token" \
        -H "Content-Type: application/json" \
        -H "Accept: application/json" \
        -d "$payload")"; then
        log "proxy request failed for $ip"
        exit 1
    fi
elif [[ -n "$api_key" ]]; then
    if ! response="$(curl -sS -m 20 -w $'\n%{http_code}' \
        -X POST "https://api.abuseipdb.com/api/v2/report" \
        -H "Key: $api_key" \
        -H "Accept: application/json" \
        --data-urlencode "ip=$ip" \
        --data-urlencode "categories=$category" \
        --data-urlencode "comment=$comment")"; then
        log "AbuseIPDB request failed for $ip"
        exit 1
    fi
else
    log "not configured (set ABUSEIPDB_PROXY_URL/TOKEN or ABUSEIPDB_API_KEY in $CONFIG_FILE); skipped $ip"
    exit 0
fi

code="${response##*$'\n'}"
body="${response%$'\n'*}"

if [[ "$code" =~ ^2[0-9][0-9]$ ]]; then
    printf '%s' "$now" > "$STATE_DIR/reported/$key"
    log "reported $ip category $category (HTTP $code)"
else
    log "report for $ip failed (HTTP $code): $body"
    exit 1
fi
