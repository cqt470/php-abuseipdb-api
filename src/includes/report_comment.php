<?php
    namespace Zexa\Includes;

    /**
     * Builds the compact AbuseIPDB comment used when several Cloudflare Worker
     * violations are merged into one report.
     *
     * A Worker comment looks like:
     *   Cloudflare Worker blocked a request to api.example.com/.env. UA: curl/8.5.0
     * Comments written by older Workers, without the host, are still accepted.
     */
    class ReportComment{
        /** AbuseIPDB limit for a report comment */
        public const MAX_COMMENT = 1024;

        /** Distinct paths shown in the summary */
        public const MAX_PATHS = 2;

        /** Distinct user agents shown in the summary */
        public const MAX_UAS = 1;

        /** Subdomain entries shown in the summary, [domain] included */
        public const MAX_SUBDOMAINS = 8;

        /** Maximum length of a displayed path */
        public const MAX_PATH_CHARS = 24;

        /** Maximum length of a displayed user agent */
        public const MAX_UA_CHARS = 160;

        /** Maximum length of a displayed subdomain */
        public const MAX_SUBDOMAIN_CHARS = 24;

        /**
         * Extracts the violations from raw, possibly multiline, comments.
         *
         * @param string[] $comments
         * @return array list of {host: string, path: string, ua: string}
         */
        public static function parse_all(array $comments): array{
            $out = [];
            foreach($comments as $comment){
                if(!is_string($comment)) continue;
                foreach(explode("\n", $comment) as $line){
                    $violation = self::parse($line);
                    if($violation !== null) $out[] = $violation;
                }
            }

            return $out;
        }

        /**
         * Parses one line, or returns null when it is not a Worker violation.
         *
         * @return array{host: string, path: string, ua: string}|null
         */
        public static function parse(string $line): ?array{
            if(preg_match('~blocked a request to (.+?)\. UA: (.*)$~s', $line, $match) !== 1) return null;

            $target = trim($match[1]);
            $host = "";
            $path = $target;

            if($target !== "" && $target[0] !== "/"){
                $slash = strpos($target, "/");
                if($slash === false){
                    $host = $target;
                    $path = "/";
                }else{
                    $host = substr($target, 0, $slash);
                    $path = substr($target, $slash);
                }
            }

            if($path !== "" && $path[0] !== "/") return null;

            return ["host" => $host, "path" => $path, "ua" => trim($match[2])];
        }

        /**
         * Renders the summary. Accepts raw comments or parsed violations.
         * Returns "" when no violation was found, so callers can keep comments
         * that were not written by the Worker.
         *
         * @param array $items raw comment strings or {host, path, ua} arrays
         * @param bool|null $subdomains include the [domain] line, defaults to the env flag
         */
        public static function summarize(array $items, ?bool $subdomains = null): string{
            $subdomains ??= defined("ENABLE_REPORT_SUBDOMAINS") && \ENABLE_REPORT_SUBDOMAINS;

            $paths = [];
            $uas = [];
            $hosts = [];

            foreach($items as $item){
                if(is_string($item)) $violations = self::parse_all([$item]);
                elseif(is_array($item)) $violations = [$item];
                else continue;

                foreach($violations as $violation){
                    if(!is_array($violation)) continue;

                    $path = (string)($violation["path"] ?? "");
                    $ua = (string)($violation["ua"] ?? "");
                    $host = (string)($violation["host"] ?? "");

                    if($path !== "") $paths[$path] = true;
                    if($ua !== "") $uas[$ua] = true;
                    if($host !== "") $hosts[$host] = true;
                }
            }

            if($paths === [] && $uas === [] && $hosts === []) return "";

            $lines = ["violation detected."];
            if($subdomains && $hosts !== []) $lines[] = self::subdomains_line(array_keys($hosts));
            if($paths !== []) $lines[] = self::list_line("paths", array_keys($paths), self::MAX_PATHS, self::MAX_PATH_CHARS, true);
            if($uas !== []) $lines[] = self::list_line("UAs", array_keys($uas), self::MAX_UAS, self::MAX_UA_CHARS, false);

            $lines[] = "---";
            $lines[] = "made by zerokelvin <3";

            return self::cut(implode("\n", $lines), self::MAX_COMMENT);
        }

        /**
         * [domain] stands for the main host (the one with the fewest labels);
         * the other hosts are shown as subdomain labels, or kept as they are
         * when they belong to a different domain.
         *
         * @param string[] $hosts
         */
        private static function subdomains_line(array $hosts): string{
            $main = null;
            $dots = PHP_INT_MAX;
            foreach($hosts as $host){
                $count = substr_count($host, ".");
                if($count < $dots){
                    $dots = $count;
                    $main = $host;
                }
            }

            $names = [];
            foreach($hosts as $host){
                if($host === $main) continue;
                $names[] = $main !== null && str_ends_with($host, ".$main")
                    ? substr($host, 0, -strlen($main) - 1)
                    : $host;
            }
            $names = array_values(array_unique(array_filter($names, "strlen")));

            $shown = ["[domain]"];
            foreach(array_slice($names, 0, self::MAX_SUBDOMAINS - 1) as $name){
                $shown[] = self::cut($name, self::MAX_SUBDOMAIN_CHARS);
            }

            $text = implode(", ", $shown);
            $hidden = count($names) - (self::MAX_SUBDOMAINS - 1);
            if($hidden > 0) $text .= " + $hidden more";

            return "subdomains: $text";
        }

        /**
         * @param string[] $values
         */
        private static function list_line(string $label, array $values, int $max, int $max_chars, bool $shorten_paths): string{
            $shown = [];
            foreach(array_slice($values, 0, $max) as $value){
                $shown[] = $shorten_paths ? self::shorten_path($value) : self::cut($value, $max_chars);
            }

            $text = implode(", ", $shown);
            $hidden = count($values) - $max;
            if($hidden > 0) $text .= " + $hidden more";

            return "$label: $text";
        }

        /** Keeps the start of the path and its extension within 24 characters. */
        private static function shorten_path(string $path): string{
            if(self::length($path) <= self::MAX_PATH_CHARS) return $path;

            $extension = preg_match('~\.[^./]{1,9}$~', $path, $match) === 1 ? $match[0] : "";
            $keep = self::MAX_PATH_CHARS - 5 - self::length($extension); // "<...>" is 5 characters

            return self::cut($path, $keep)."<...>".$extension;
        }

        // As in Flusher, UTF-8 is handled with PCRE: the project does not require mbstring.

        /** Length of a UTF-8 string in characters. Invalid UTF-8 is counted in bytes. */
        private static function length(string $text): int{
            $count = preg_match_all('/./su', $text);
            return $count === false ? strlen($text) : $count;
        }

        /** The first $max characters of a UTF-8 string. Invalid UTF-8 is cut in bytes. */
        private static function cut(string $text, int $max): string{
            if(preg_match('/^.{0,'.$max.'}/su', $text, $match) === 1) return $match[0];
            return substr($text, 0, $max);
        }
    }
