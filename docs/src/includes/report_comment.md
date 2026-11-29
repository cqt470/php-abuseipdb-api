# Report comment

[`src/includes/report_comment.php`](../../../src/includes/report_comment.php)
turns the comments written by the [Cloudflare Worker](../../CF_WORKER.md) into
one short AbuseIPDB comment when several violations from the same IP are
merged. It replaces the naive concat-and-cut done by older versions.

```php
ReportComment::parse(string $line): ?array
ReportComment::parse_all(array $comments): array
ReportComment::summarize(array $items, ?bool $subdomains = null): string
```

`parse()` reads one line and returns `{host, path, ua}` or `null` when the line
is not a Worker violation:

```text
Cloudflare Worker blocked a request to api.example.com/.env. UA: curl/8.5.0
```

`parse_all()` also accepts multiline comments, so comments merged by older
versions can still be read. `summarize()` accepts either raw comment strings or
parsed violations and returns `""` when neither contains a violation; callers
use that to keep comments from other clients unchanged.

## Output

```text
violation detected.
subdomains: [domain], api, shop
paths: /.gitlab-ci.yml, /.github/workfl<...>.yml + 2 more
UAs: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 + 8 more
---
made by zerokelvin <3
```

- Paths, user agents and hosts are deduplicated. The first-seen order is kept.
- `subdomains:` appears only when `ENABLE_REPORT_SUBDOMAINS` is true in
  `env.php` (or when the second parameter of `summarize()` is `true`).
  `[domain]` is a literal placeholder for the main domain, detected as the host
  with the fewest labels. The other hosts become subdomain labels; a host from
  another domain is kept as it is. At most eight entries are shown.
- `paths:` shows at most two paths, each cut to 24 characters: the beginning
  and the file extension are kept with a `<...>` marker in between.
- `UAs:` shows one user agent, cut to 160 characters if needed.
- Hidden items are counted as `+ N more`. Lines with no items are omitted; the
  header and the footer are always present.

The result is cut at 1024 characters (AbuseIPDB's limit) as a final safeguard.
Characters are counted and cut with PCRE (`/u` patterns), so `mbstring` is not
required.

In the queue the same observations are also stored in the item as
`violations`, which lets [`Flusher`](./flusher.md) merge new reports without
losing what an earlier summary counted.
