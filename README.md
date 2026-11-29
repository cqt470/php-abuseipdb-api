# PHP AbuseIPDB API

![PHP Version](https://img.shields.io/badge/PHP-%3E%3D8.1-blue)
![License](https://img.shields.io/badge/License-MIT-green)
![Release](https://img.shields.io/badge/release-v1.2.1--stable-green)

A self-hosted, zero-dependency PHP proxy for the AbuseIPDB API. The proxy
keeps the official AbuseIPDB key server-side and exposes one authenticated
endpoint for IP checks and reports.

> This document describes the 1.2.1-stable release. The source of truth for
> behavior is the code in [`src/`](./src/).

## Requirements

- PHP 8.1 or newer.
- HTTPS support in PHP for upstream requests.
- A writable `cache/` directory containing an initialized `ips.json` file.
- A writable `logs/` directory; individual log files are created automatically.
- Optional: a writable `queue/` directory and a cron job, when `ENABLE_QUEUE` is on.
- No Composer, database, Redis, cURL, framework, or `mbstring` is required.

## Architecture & Workflow

The diagram below illustrates two valid deployment workflows. The recommended setup uses a Cloudflare Tunnel to hide the server's origin IP, while the alternative flow shows a traditional VPS deployment secured by a firewall.

![PHP AbuseIPDB API Workflow](assets/flows.png)

## Installation

On a fresh Debian 13 (Trixie) container, install the web server, PHP-FPM,
the PHP extensions used by the application, PHPUnit, and the tools used by
the Cloudflare Tunnel deployment:

```bash
# Refresh the package index.
sudo apt update

# Apache and PHP-FPM runtime.
# php8.4-cli: runs PHP commands and the PHPUnit PHAR.
# php8.4-fpm: executes PHP requests through Apache.
# php8.4-mbstring and php8.4-xml: required by PHPUnit and its dependencies.
# phpunit: installs Debian's PHPUnit command as an additional test runner.
# curl and ca-certificates: support smoke tests and trusted HTTPS requests.
sudo apt install -y \
  apache2 \
  php8.4-cli \
  php8.4-fpm \
  php8.4-mbstring \
  php8.4-xml \
  phpunit \
  git \
  curl \
  ca-certificates

# Enable and start PHP-FPM and Apache immediately and on future boots.
sudo systemctl enable --now php8.4-fpm apache2
```

For the production deployment behind Cloudflare Tunnel, install
`cloudflared` from Cloudflare's repository:

```bash
# Add Cloudflare's signing key directory.
sudo install -m 0755 -d /usr/share/keyrings

# Download and register Cloudflare's package signing key.
curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg \
  | sudo tee /usr/share/keyrings/cloudflare-main.gpg > /dev/null

# Register the Debian repository that contains cloudflared.
echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
  | sudo tee /etc/apt/sources.list.d/cloudflared.list > /dev/null

# Refresh package metadata and install the Tunnel client.
sudo apt update
sudo apt install -y cloudflared
```

The repository also includes a pinned PHPUnit 10 PHAR under `tools/`, so the
project test command does not depend on the version installed by Debian:

```bash
# Run the repository's pinned PHPUnit test runner.
php tools/phpunit-10.phar
```

The `php8.4-mbstring` and `php8.4-xml` packages in the installation command
provide the extensions required by that PHAR, including multibyte strings,
DOM, XML, and XMLWriter support. The application itself, cron flush included,
does not use them: a production server without the tests can leave them out.

Then clone and initialize the application:

```bash
# Download the stable source tree.
git clone https://github.com/cqt470/php-abuseipdb-api.git
cd php-abuseipdb-api

# Create the local secret configuration from the template.
cp example.env.php env.php

# Create the runtime directories. The cache directory must exist before
# initializing the cache file.
mkdir -p cache logs

# Initialize the cache file once. PHP creates log files automatically when
# Logger writes the first entry.
printf '[]' > cache/ips.json
```

Edit `env.php` before exposing the API. It is PHP code containing constants,
not a dotenv file, and must never be committed.

For local development (with `ENVIRONMENT` set to `dev` in `env.php`):

```bash
# Start PHP's development server with src/ as its document root.
php -S localhost:8000 -t src/
```

The endpoint is then available at
`http://localhost:8000/api/abuseipdb.php`. See
[`docs/DEPLOYMENT.md`](./docs/DEPLOYMENT.md) for the production layout behind
a Cloudflare Tunnel. TLS is terminated by Cloudflare; Certbot is not used.

## Configuration

All constants are defined in [`example.env.php`](./example.env.php).

| Constant | Example default | Purpose |
| --- | --- | --- |
| `API_KEY_ABUSEIPDB` | `YOUR_KEY_HERE` | Official key sent to AbuseIPDB |
| `API_KEY_CUSTOM` | `YOUR_KEY_HERE` | Token accepted by this proxy |
| `ENVIRONMENT` | `production` | Skips token comparison only when exactly `dev` |
| `ENABLE_CACHING` | `true` | Enables cache reads for checks |
| `CACHE_TTL` | `60*60*12` | Cache lifetime in seconds |
| `CACHE_FILE` | `__DIR__."/cache/ips.json"` | Cache file path |
| `LOGS_DIR` | `__DIR__."/logs//"` | Log directory |
| `ABUSEIPDB_BASE_URL` | AbuseIPDB v2 URL | Upstream API base URL |
| `ENABLE_DISCORD_WEBHOOK` | `true` | Enables cache notifications |
| `URL_DISCORD_WEBHOOK` | `YOUR_KEY_HERE` | Discord webhook URL |
| `WEBHOOK_USERNAME` | `php-abuseipdb-api's Bot` | Discord username |
| `CORS_ALLOW_ORIGIN` | `*` | `Access-Control-Allow-Origin` value |
| `CORS_ALLOW_HEADERS` | `Content-Type, Authorization` | Allowed request headers |
| `SALT_SHA256` | `YOUR_KEY_HERE` | Salt used by `Security::sha256()` |
| `TRUSTED_PROXIES` | `[]` | Replaces the default Cloudflare CIDRs |
| `ENABLE_QUEUE` | `false` | Queues Discord notifications and reports for the cron flush |
| `QUEUE_DIR` | `__DIR__."/queue/"` | Queue directory |
| `DISCORD_MAX_PER_FLUSH` | `5` | Discord messages sent by one flush (10 embeds each) |
| `REPORTS_MAX_PER_FLUSH` | `50` | Reports sent to AbuseIPDB by one flush |
| `ENABLE_REPORT_SUBDOMAINS` | `false` | Adds the subdomains line to summarized report comments |

Keep `ENVIRONMENT` different from `dev` in production and configure a
specific CORS origin. The default `*` origin is intended only for development.
For local development set `ENVIRONMENT` to `dev`. Outside `dev`, if
`API_KEY_CUSTOM` is empty or still `YOUR_KEY_HERE`, every request is refused
with HTTP 500 `Server misconfigured.`.

## API

The API accepts `POST /api/abuseipdb.php` with a non-empty JSON object. A token
is required in either `Authorization: Bearer <token>` or the body's `token`
field; the header takes precedence.

### Check an IP

```bash
curl -X POST http://localhost:8000/api/abuseipdb.php \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer YOUR_CUSTOM_TOKEN" \
  -d '{"action":"check","ip":"8.8.8.8"}'
```

Required fields are `action` (`check`) and `ip` (IPv4 or IPv6). The response
contains the decoded AbuseIPDB check result under `parameters.info`.

**Breaking change in 1.2.0:** the raw `reports` list is no longer returned.
It is replaced by `reportsSummary`, a ~1 KB summary of the reports (categories
by frequency, timeline, top reporter countries, distinct reporters). See the
[API reference](./docs/src/api/abuseipdb.md#check) for the full structure.

### Report an IP

```bash
curl -X POST http://localhost:8000/api/abuseipdb.php \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer YOUR_CUSTOM_TOKEN" \
  -d '{"action":"report","ip":"8.8.8.8","categories":[15],"comment":"Suspicious traffic"}'
```

Required fields are `action` (`report`), `ip`, `categories` (array), and
`comment` (string). `timestamp` is optional and must be ISO 8601 when supplied.
If omitted, the server's current ISO 8601 time is used. Reports are not cached.

With `ENABLE_QUEUE` on, a valid report is not sent during the request: it is
queued and the API answers `202` with the message `queued`. The cron flush
sends it later (see [Queue and cron](#queue-and-cron)).

### Response envelope

```json
{
  "message": "ok",
  "success": true,
  "parameters": {
    "info": {}
  }
}
```

`parameters` is omitted when no additional response data was added. Errors
use the same envelope with `success: false`; common statuses are 400 for
validation, 401 for a missing token, 403 for a rejected token, and 405 for a
non-POST request.

The complete request and error reference is
[`docs/src/api/abuseipdb.md`](./docs/src/api/abuseipdb.md).

## Cloudflare Worker

A ready-to-use Worker protects a website with this proxy: it answers `403` to
requests for sensitive paths (`.env`, `.git`, `wp-admin`, backups, ...) and
reports the IP to AbuseIPDB as "Bad Web Bot" through the `report` action, so
the AbuseIPDB key never leaves `env.php`. It can also block visitors by
AbuseIPDB score (off by default).

1. Create a Worker (Workers & Pages > Create application > Hello World) and
   attach your domain.
2. Paste the script from the [full guide](./docs/CF_WORKER.md) in Edit code.
3. In Settings > Variables and Secrets add `ABUSEIPDB_PROXY_URL` (text, the
   URL of `abuseipdb.php`) and `ABUSEIPDB_PROXY_TOKEN` (secret, your
   `API_KEY_CUSTOM`).
4. Check that `curl -i https://yoursite.com/.env` answers `403`.

Turn on the [queue](#queue-and-cron): a scanner hits dozens of paths in
seconds, and the queue merges them into one report per IP as a compact comment
under AbuseIPDB's 1024-character limit. The Worker sends the requested host, so
the report can also list the affected subdomains when
`ENABLE_REPORT_SUBDOMAINS` is on in `env.php`. The
[full guide](./docs/CF_WORKER.md) covers the script, score-based blocking and
troubleshooting.

## Runtime behavior

### Cache

Checks use `cache/ips.json` when `ENABLE_CACHING` is enabled. Entries contain
the upstream `data` fields (with `reportsSummary` instead of `reports`) plus
`added_at`. Expired entries are removed during
lookups and trigger a gray `TTL Reached` Discord notification. New entries
trigger a green `New IP added to cache` notification. Every cache rewrite runs
under an exclusive `flock()`, so concurrent requests do not lose entries.

### Queue and cron

With `ENABLE_QUEUE` on, Discord notifications and reports are written to JSON
files in `QUEUE_DIR` instead of being sent during the request, so a slow
Discord or AbuseIPDB never delays the API. The command line script
[`src/cron/flush.php`](./src/cron/flush.php) sends them in bulk; schedule it
with cron, for example every 10 minutes:

```bash
*/10 * * * * php /var/www/php-abuseipdb/src/cron/flush.php
```

- notifications are grouped by event ("12 failed authentications from 3 IPs",
  "5 IPs added to the cache") and sent with up to 10 embeds per message;
- reports on the same IP are merged while queued (AbuseIPDB accepts an IP once
  every 15 minutes) and sent one `/report` per IP. Network errors, 5xx and 429
  stay queued for the next run, other 4xx are discarded; a summary is sent to
  Discord.

With `ENABLE_QUEUE` off, everything is sent immediately, as in 1.1.

### Logging

The logger writes rows to `<LOGS_DIR>/<category>.log` using
`FILE_APPEND | LOCK_EX`. Rows include the uppercase priority, ISO 8601 time,
HTTP method, and message. Authentication failures include the resolved client
IP. There is no built-in rotation.

### Client IP resolution

`Security::get_ip()` trusts `HTTP_CF_CONNECTING_IP` and
`HTTP_X_FORWARDED_FOR` only when `REMOTE_ADDR` belongs to the configured
trusted proxy list. Invalid or missing `REMOTE_ADDR` falls back to
`127.0.0.1`.

## Documentation

- [API reference](./docs/src/api/abuseipdb.md)
- [Deployment guide](./docs/DEPLOYMENT.md)
- [Cloudflare Worker that blocks and reports scanners](./docs/CF_WORKER.md)
- [Cache](./docs/src/includes/cache.md)
- [Cron flush](./docs/src/includes/flusher.md)
- [Endpoint base class](./docs/src/includes/endpoint.md)
- [Enums](./docs/src/includes/enums.md)
- [Include aggregator](./docs/src/includes/index.md)
- [Logger](./docs/src/includes/logger.md)
- [Queue](./docs/src/includes/queue.md)
- [Reports summary](./docs/src/includes/report_summary.md)
- [Report comment](./docs/src/includes/report_comment.md)
- [Security helpers](./docs/src/includes/security.md)
- [Discord webhook](./docs/src/includes/webhook.md)

## Limitations

- No application-level rate limiting.
- Synchronous reports (`ENABLE_QUEUE` off) are not retried; queued reports are
  retried by the next flush after temporary failures.
- `env.php` is loaded from the repository root; moving it outside the webroot
  is planned but not implemented.

## Testing

The repository includes PHPUnit tests and a local PHPUnit PHAR under `tools/`.

```bash
php tools/phpunit-10.phar
```

## Security

Do not commit `env.php`, cache data, logs, or real API keys. Restrict the
production document root and use a reverse proxy or firewall allowlist where
possible. IP addresses are personal data under GDPR Article 4(1), and may be
stored in the cache, logs, or Discord payloads.

Report sensitive vulnerabilities through GitHub Security Advisories. See
[`CONTRIBUTING.md`](./CONTRIBUTING.md) for contribution workflow.

## License

MIT. See [`LICENSE`](./LICENSE).
