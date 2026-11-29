<?php
    declare(strict_types=1);

    namespace Zexa\Tests\Unit;

    use PHPUnit\Framework\TestCase;
    use Zexa\Includes\ReportComment;

    final class ReportCommentTest extends TestCase
    {
        private const CHROME = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

        private static function violation(string $host, string $path, string $ua): string
        {
            return "Cloudflare Worker blocked a request to $host$path. UA: $ua";
        }

        private static function comments(): array
        {
            return [
                self::violation('example.com', '/.gitlab-ci.yml', self::CHROME),
                self::violation('example.com', '/.github/workflows/push.yml', self::CHROME),
                self::violation('api.example.com', '/.env', 'python-requests/2.31.0'),
                self::violation('shop.example.com', '/wp-config.php', 'Go-http-client/1.1'),
                self::violation('api.example.com', '/.git/config', 'curl/8.5.0'),
                self::violation('example.com', '/backup.sql', 'Wget/1.21.3'),
                self::violation('shop.example.com', '/api/v1/config.yaml', 'sqlmap/1.8.3#stable'),
                self::violation('api.example.com', '/.aws/credentials', 'Nmap Scripting Engine'),
                self::violation('example.com', '/phpmyadmin/index.php', 'nikto/2.1.6'),
            ];
        }

        public function test_summarizes_worker_violations_with_subdomains(): void
        {
            $summary = ReportComment::summarize(self::comments(), true);

            $expected = <<<'TXT'
violation detected.
subdomains: [domain], api, shop
paths: /.gitlab-ci.yml, /.github/workfl<...>.yml + 7 more
UAs: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 + 7 more
---
made by zerokelvin <3
TXT;
            $expected = str_replace("\r\n", "\n", $expected);

            $this->assertSame($expected, $summary);
            $this->assertLessThanOrEqual(ReportComment::MAX_COMMENT, mb_strlen($summary));
        }

        public function test_subdomains_line_can_be_disabled(): void
        {
            $summary = ReportComment::summarize(self::comments(), false);

            $expected = <<<'TXT'
violation detected.
paths: /.gitlab-ci.yml, /.github/workfl<...>.yml + 7 more
UAs: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 + 7 more
---
made by zerokelvin <3
TXT;
            $expected = str_replace("\r\n", "\n", $expected);

            $this->assertSame($expected, $summary);
        }

        public function test_small_summary_has_no_more_counts(): void
        {
            $comments = [
                self::violation('example.com', '/.gitlab-ci.yml', self::CHROME),
                self::violation('example.com', '/.github/workflows/push.yml', self::CHROME),
            ];

            $expected = <<<'TXT'
violation detected.
subdomains: [domain]
paths: /.gitlab-ci.yml, /.github/workfl<...>.yml
UAs: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36
---
made by zerokelvin <3
TXT;
            $expected = str_replace("\r\n", "\n", $expected);

            $this->assertSame($expected, ReportComment::summarize($comments, true));
        }

        public function test_paths_and_user_agents_are_deduplicated(): void
        {
            $summary = ReportComment::summarize([
                self::violation('example.com', '/.env', 'curl/8.5.0'),
                self::violation('example.com', '/.env', 'curl/8.5.0'),
                self::violation('example.com', '/.git/config', 'curl/8.5.0'),
            ], false);

            $this->assertStringContainsString("paths: /.env, /.git/config\n", $summary);
            $this->assertStringContainsString("UAs: curl/8.5.0\n", $summary);
            $this->assertStringNotContainsString('more', $summary);
        }

        public function test_defaults_to_the_env_flag(): void
        {
            // tests/env.test.php defines ENABLE_REPORT_SUBDOMAINS as false.
            $this->assertStringNotContainsString('subdomains:', ReportComment::summarize(self::comments()));
        }

        public function test_extreme_input_stays_below_the_abuseipdb_limit(): void
        {
            $comments = [];
            for ($i = 0; $i < 250; $i++) {
                $comments[] = self::violation("api$i.example.com", "/very/long/secret/path/number$i/configuration-backup-$i.yaml", str_repeat('U', 300)."-$i");
            }
            for ($i = 0; $i < 40; $i++) {
                $comments[] = self::violation('example.com', '/.env', str_repeat('A', 180)."-$i");
            }

            $summary = ReportComment::summarize($comments, true);

            $this->assertLessThanOrEqual(ReportComment::MAX_COMMENT, mb_strlen($summary));
            $this->assertStringContainsString('subdomains: [domain], api0, api1, api2, api3, api4, api5, api6 + 243 more', $summary);
            $this->assertStringContainsString('paths: /very/long/sec<...>.yaml, /very/long/sec<...>.yaml + 249 more', $summary);
            $this->assertMatchesRegularExpression('/^UAs: U{160} \+ 289 more$/m', $summary);
        }

        public function test_paths_are_cut_on_a_character_boundary(): void
        {
            $summary = ReportComment::summarize([
                self::violation('example.com', '/'.str_repeat('è', 40).'.php', 'curl/8.5.0'),
            ], false);

            $this->assertSame(1, preg_match('~^paths: (.{1,24})$~mu', $summary, $match));
            $this->assertLessThanOrEqual(ReportComment::MAX_PATH_CHARS, mb_strlen($match[1]));
            $this->assertTrue(mb_check_encoding($summary, 'UTF-8'));
            $this->assertStringEndsWith('.php', $match[1]);
        }

        public function test_legacy_comments_without_host_are_accepted(): void
        {
            $summary = ReportComment::summarize([
                'Cloudflare Worker blocked a request to /.env. UA: curl/8.5.0',
            ], true);

            $this->assertStringContainsString("paths: /.env\n", $summary);
            $this->assertStringNotContainsString('subdomains:', $summary);
        }

        public function test_non_violation_comments_return_an_empty_string(): void
        {
            $this->assertSame('', ReportComment::summarize(['ssh', 'port scan', ['garbage' => true]]));
        }

        public function test_parse_returns_null_for_other_lines(): void
        {
            $this->assertNull(ReportComment::parse('violation detected.'));
            $this->assertSame(
                ['host' => 'api.example.com', 'path' => '/.env', 'ua' => 'curl/8.5.0'],
                ReportComment::parse('Cloudflare Worker blocked a request to api.example.com/.env. UA: curl/8.5.0')
            );
        }
    }
