#!/usr/bin/env bash
# summary:  php=8.4 gives Surý's PHP 8.4 with the baseline plus http and xdebug (off), and Composer, which installs a project and reaches MariaDB
# tags:     packages slow
# requires: docker launcher netadmin
# image:    mariadb
# timeout:  900
#
# WHAT IS PROVEN, against the real image the `mariadb` variant builds with
# php=8.4 php-extensions=http,xdebug (and mariadb=11.4 db-clients=mysql), in
# RESTRICTED mode, in the agent's NON-login shell:
#   1. `php` is the pinned series, 8.4 — which Ubuntu 24.04 does not ship, so it
#      came from packages.sury.org — and both `php` and `composer` resolve
#      where the layer put them;
#   2. `php -m` lists every baseline extension (spec D5), what php8.4-cli /
#      -common bring, and the two extras, http (pecl_http) and xdebug; and PHP
#      starts with no warning at all;
#   3. Composer runs, and its cache is the group's ~/.cache volume:
#      COMPOSER_CACHE_DIR is $HOME/.cache/composer, and Composer uses it;
#   4. a project with a path repository installs with the network disabled,
#      its autoloader works, and pdo_mysql reaches the variant's MariaDB as
#      root with no password over 127.0.0.1:3306 — PHP's mysqlnd beside
#      MariaDB's packages and db-clients=mysql, with no conflict;
#   5. Xdebug is installed OFF (xdebug.mode=off, no active mode), and
#      XDEBUG_MODE turns it on for one command;
#   6. the running container's apt configuration has no trace of
#      packages.sury.org: its source list, preferences and key went with the
#      PHP layer (spec D13), so nothing later could install from it.
#
# The hermetic half is tests/test-php.sh (build args, validation, the layer's
# shape, the launcher's argv); none of it can show the layer building or the
# extensions loading.
#
# Mutations 825-827 demonstrate this case failing; 821 (the launcher's
# COMPOSER_CACHE_DIR) is shown on 820.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
fixture="$(cd "$(dirname "${BASH_SOURCE[0]}")/../fixtures/php-app" && pwd)"

launcher_up restricted || it_finish

# ── 1. The pinned series, on PATH in a non-login shell ────────────────────────
series="$(agent_exec "$IT_CID" "php -r 'echo PHP_MAJOR_VERSION, \".\", PHP_MINOR_VERSION;'" 2>&1)"
[[ "$series" == "8.4" ]] && pass "php is the pinned series, 8.4, from packages.sury.org" || fail "php series: expected 8.4, got '$series'"
where="$(agent_exec "$IT_CID" 'command -v php composer' 2>&1 | tr '\n' ' ')"
[[ "$where" == "/usr/bin/php /usr/local/bin/composer " ]] \
  && pass "php and composer resolve in a non-login shell ($where)" || fail "php/composer on PATH: '$where'"

# ── 2. The extensions ─────────────────────────────────────────────────────────
mods="$(agent_exec "$IT_CID" 'php -m' 2>&1)"
missing=""
for m in bcmath curl dom exif fileinfo gd intl mbstring mysqli pcntl pcov pdo_mysql pdo_pgsql pdo_sqlite \
         pgsql readline redis SimpleXML sqlite3 tokenizer zip 'Zend OPcache' http xdebug; do
  grep -qxF "$m" <<<"$mods" || missing="$missing [$m]"
done
warn="$(agent_exec "$IT_CID" "php -r ''" 2>&1)"
[[ -z "$warn" ]] && pass "php starts with no warning (every extension loads)" || fail "php starts with: $warn"
[[ -z "$missing" ]] && pass "php -m lists every baseline extension, and http and xdebug" || fail "php -m lacks:$missing"

# ── 3. Composer, and its cache in the group's volume ──────────────────────────
ver="$(agent_exec "$IT_CID" 'composer --version --no-interaction 2>/dev/null' 2>&1)"
[[ "$ver" == "Composer version 2."* ]] && pass "composer runs as the agent (${ver%% 20*})" || fail "composer --version: '$ver'"
cache="$(agent_exec "$IT_CID" 'printf "%s|%s" "${COMPOSER_CACHE_DIR:-}" "$HOME/.cache/composer"' 2>&1)"
[[ "${cache%%|*}" == "${cache#*|}" && -n "${cache%%|*}" ]] \
  && pass "COMPOSER_CACHE_DIR is \$HOME/.cache/composer, in the group's cache volume" \
  || fail "COMPOSER_CACHE_DIR: got '${cache%%|*}', expected '${cache#*|}'"
used="$(agent_exec "$IT_CID" 'composer config --global cache-dir --no-interaction 2>/dev/null' 2>&1)"
[[ "$used" == "${cache#*|}" ]] && pass "Composer itself uses that cache directory" || fail "composer config cache-dir: '$used'"

# ── 4. A project installs offline, autoloads, and reaches MariaDB ─────────────
# --no-xattrs: macOS's tar writes extended attributes, which the container's warns
# about on the stderr read here.
app="$(tar --no-xattrs -C "$fixture" -cf - . | docker exec -i -u "$IT_LAUNCH_UID:$IT_LAUNCH_GID" "$IT_CID" \
         bash -c 'd="$(mktemp -d)" && tar -C "$d" -xf - && printf %s "$d"' 2>&1)"
if [[ "$app" != /* ]]; then
  fail "could not copy the fixture into the container: $app"
  it_finish
fi
out="$(agent_exec "$IT_CID" "cd '$app' && COMPOSER_DISABLE_NETWORK=1 composer install --no-interaction --no-progress 2>&1")"
rc=$?
if [[ "$rc" -eq 0 ]] && agent_exec "$IT_CID" "test -f '$app/vendor/autoload.php'"; then
  pass "composer install of a path-repository project works with the network disabled"
else
  fail "composer install failed:"; printf '%s\n' "$out" | tail -n 15 | sed 's/^/     /'
fi
got="$(agent_exec "$IT_CID" "cd '$app' && php check.php" 2>&1)"
[[ "$got" == "ok 1" ]] && pass "the autoloaded package runs and pdo_mysql reads a row from MariaDB as root, no password" \
  || fail "php check.php: expected 'ok 1', got '$got'"

# ── 5. Xdebug off, on for one command ─────────────────────────────────────────
# xdebug_info('mode') is the modes in effect, which XDEBUG_MODE overrides.
# ini_get() reports xdebug.mode=off as an empty value (Xdebug 3.5, measured),
# and Xdebug's own default as "develop" — so off is: no mode in effect, and
# the setting is not the default.
mode="$(agent_exec "$IT_CID" "php -r 'echo ini_get(\"xdebug.mode\"), \"|\", implode(\",\", xdebug_info(\"mode\"));'" 2>&1)"
if [[ "$mode" == *"|"* && -z "${mode#*|}" && ( "${mode%%|*}" == off || -z "${mode%%|*}" ) ]]; then
  pass "Xdebug is installed off: no mode in effect, and xdebug.mode is not its 'develop' default"
else
  fail "Xdebug mode: expected 'off|' or '|' (setting|modes in effect), got '$mode'"
fi
mode="$(agent_exec "$IT_CID" "XDEBUG_MODE=coverage php -r 'echo implode(\",\", xdebug_info(\"mode\"));'" 2>&1)"
[[ "$mode" == "coverage" ]] && pass "XDEBUG_MODE=coverage turns coverage on for one command" \
  || fail "XDEBUG_MODE=coverage: modes in effect '$mode'"

# ── 5b. Surý's PCRE2 serves the rest of the image ────────────────────────────
# Surý's PHP needs its newer libpcre2 (the Dockerfile's preferences take it), and
# that library replaced Ubuntu's for everything else that links it: grep -P is one.
pcre="$(agent_exec "$IT_CID" "printf 'ab12cd345\\n' | grep -oP '\\d+' | tr '\\n' ' '" 2>&1)"
[[ "$pcre" == "12 345 " ]] && pass "grep -P still matches with Surý's libpcre2 in the image" \
  || fail "grep -P with Surý's libpcre2: expected '12 345 ', got '$pcre'"

# ── 6. No trace of Surý in apt's configuration ───────────────────────────────
# The sentinel proves the look happened: an exec that failed outright would
# print nothing, which must not read as "nothing left".
left="$(agent_exec "$IT_CID" 'ls -d /etc/apt/sources.list.d/ai-containers-sury-php.list /etc/apt/preferences.d/ai-containers-sury-php \
          /usr/share/keyrings/ai-containers-sury-php.gpg 2>/dev/null; grep -rl packages.sury.org /etc/apt 2>/dev/null; echo checked' 2>&1)"
[[ "$left" == "checked" ]] && pass "no source list, preferences or key for packages.sury.org remains at run time" \
  || fail "packages.sury.org left in the running image: $(grep -v '^checked$' <<<"$left" | tr '\n' ' ')"

it_finish
