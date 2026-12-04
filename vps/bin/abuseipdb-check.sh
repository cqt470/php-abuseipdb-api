#!/usr/bin/env bash
# Ask AbuseIPDB for information about an IP address.
#
# Usage: abuseipdb-check.sh <ip> [max-age-days]
#
# Uses the php-abuseipdb-api proxy when configured, otherwise the official
# API with ABUSEIPDB_API_KEY. Prints a short human-readable summary.
set -euo pipefail

ip="${1:?usage: $0 <ip> [max-age-days]}"
max_age="${2:-90}"

if ! [[ "$ip" =~ ^[0-9a-fA-F:.]+$ ]]; then
    echo "abuseipdb-check: invalid IP: $ip" >&2
    exit 2
fi

CONFIG_FILE="${ABUSEIPDB_AGENT_CONFIG:-/etc/abuseipdb-agent.conf}"
if [[ -r "$CONFIG_FILE" ]]; then
    # shellcheck disable=SC1090
    . "$CONFIG_FILE"
fi

proxy_url="${ABUSEIPDB_PROXY_URL:-}"
proxy_token="${ABUSEIPDB_PROXY_TOKEN:-}"
api_key="${ABUSEIPDB_API_KEY:-}"

if [[ -n "$proxy_url" && -n "$proxy_token" ]]; then
    payload="{\"action\":\"check\",\"ip\":\"$ip\"}"
    if ! response="$(curl -sS -m 20 -w $'\n%{http_code}' \
        -X POST "$proxy_url" \
        -H "Authorization: Bearer $proxy_token" \
        -H "Content-Type: application/json" \
        -H "Accept: application/json" \
        -d "$payload")"; then
        echo "abuseipdb-check: proxy request failed" >&2
        exit 1
    fi
elif [[ -n "$api_key" ]]; then
    if ! response="$(curl -sS -m 20 -w $'\n%{http_code}' \
        -G "https://api.abuseipdb.com/api/v2/check" \
        -H "Key: $api_key" \
        -H "Accept: application/json" \
        --data-urlencode "ipAddress=$ip" \
        --data-urlencode "maxAgeInDays=$max_age")"; then
        echo "abuseipdb-check: AbuseIPDB request failed" >&2
        exit 1
    fi
else
    echo "abuseipdb-check: not configured (see $CONFIG_FILE)" >&2
    exit 1
fi

code="${response##*$'\n'}"
body="${response%$'\n'*}"

if ! [[ "$code" =~ ^2[0-9][0-9]$ ]]; then
    echo "abuseipdb-check: HTTP $code: $body" >&2
    exit 1
fi

if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$body" | python3 -c '
import json, sys
d = json.load(sys.stdin)
i = (d.get("parameters") or {}).get("info") or d.get("data") or {}
def g(k, default="-"):
    v = i.get(k)
    return default if v is None or v == "" else v
print("IP:            {}".format(g("ipAddress")))
print("Score:         {}/100".format(g("abuseConfidenceScore")))
print("Country:       {}".format(g("countryCode")))
print("Usage type:    {}".format(g("usageType")))
print("ISP:           {}".format(g("isp")))
print("Domain:        {}".format(g("domain")))
print("Reports:       {}".format(g("totalReports")))
print("Distinct:      {}".format(g("numDistinctUsers")))
print("Last reported: {}".format(g("lastReportedAt")))
'
else
    printf '%s\n' "$body"
fi
