#!/usr/bin/env bash
# summary:  php=ON gives Ubuntu's PHP with the Laravel extensions and Composer, which installs a project and reaches MySQL
# tags:     packages slow
# requires: docker launcher netadmin
# image:    services
# timeout:  900
#
# WHAT IS PROVEN, against the real image the `services` variant builds with
# php=ON (and mysql=ON), in RESTRICTED mode, in the agent's NON-login shell:
#   1. `php` is Ubuntu's own series, 8.3, and both `php` and `composer`
#      resolve where the layer put them;
#   2. `php -m` lists every baseline extension (spec D5) and what php8.3-cli /
#      -common bring, so a Laravel app's requirements load — and the variant's
#      one extra, http (pecl_http), which on Ubuntu's path loads only because
#      the layer adds the raphf that php8.3-http fails to depend on; and PHP
#      starts with no warning at all;
#   3. Composer runs, and its cache is the group's ~/.cache volume:
#      COMPOSER_CACHE_DIR is $HOME/.cache/composer, and Composer uses it;
#   4. a project with a path repository installs with the network disabled,
#      its autoloader works, and pdo_mysql reaches the variant's MySQL as root
#      with no password over 127.0.0.1:3306.
#
# The hermetic half is tests/test-php.sh (build args, validation, the layer's
# shape, the launcher's argv); none of it can show the layer building or the
# extensions loading.
#
# Mutations 820-822 demonstrate this case failing.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
fixture="$(cd "$(dirname "${BASH_SOURCE[0]}")/../fixtures/php-app" && pwd)"

launcher_up restricted || it_finish

# ── 1. Ubuntu's series, on PATH in a non-login shell ──────────────────────────
series="$(agent_exec "$IT_CID" "php -r 'echo PHP_MAJOR_VERSION, \".\", PHP_MINOR_VERSION;'" 2>&1)"
[[ "$series" == "8.3" ]] && pass "php is Ubuntu 24.04's own series, 8.3" || fail "php series: expected 8.3, got '$series'"
where="$(agent_exec "$IT_CID" 'command -v php composer' 2>&1 | tr '\n' ' ')"
[[ "$where" == "/usr/bin/php /usr/local/bin/composer " ]] \
  && pass "php and composer resolve in a non-login shell ($where)" || fail "php/composer on PATH: '$where'"

# ── 2. The extensions ─────────────────────────────────────────────────────────
mods="$(agent_exec "$IT_CID" 'php -m' 2>&1)"
missing=""
for m in bcmath curl dom exif fileinfo gd intl mbstring mysqli pcntl pcov pdo_mysql pdo_pgsql pdo_sqlite \
         pgsql readline redis SimpleXML sqlite3 tokenizer zip 'Zend OPcache' http; do
  grep -qxF "$m" <<<"$mods" || missing="$missing [$m]"
done
warn="$(agent_exec "$IT_CID" "php -r ''" 2>&1)"
[[ -z "$warn" ]] && pass "php starts with no warning (every extension loads)" || fail "php starts with: $warn"
[[ -z "$missing" ]] && pass "php -m lists every baseline extension, and http (with the raphf Ubuntu's package does not ask for)" || fail "php -m lacks:$missing"

# ── 3. Composer, and its cache in the group's volume ──────────────────────────
ver="$(agent_exec "$IT_CID" 'composer --version --no-interaction 2>/dev/null' 2>&1)"
[[ "$ver" == "Composer version 2."* ]] && pass "composer runs as the agent (${ver%% 20*})" || fail "composer --version: '$ver'"
cache="$(agent_exec "$IT_CID" 'printf "%s|%s" "${COMPOSER_CACHE_DIR:-}" "$HOME/.cache/composer"' 2>&1)"
[[ "${cache%%|*}" == "${cache#*|}" && -n "${cache%%|*}" ]] \
  && pass "COMPOSER_CACHE_DIR is \$HOME/.cache/composer, in the group's cache volume" \
  || fail "COMPOSER_CACHE_DIR: got '${cache%%|*}', expected '${cache#*|}'"
used="$(agent_exec "$IT_CID" 'composer config --global cache-dir --no-interaction 2>/dev/null' 2>&1)"
[[ "$used" == "${cache#*|}" ]] && pass "Composer itself uses that cache directory" || fail "composer config cache-dir: '$used'"

# ── 4. A project installs offline, autoloads, and reaches MySQL ───────────────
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
[[ "$got" == "ok 1" ]] && pass "the autoloaded package runs and pdo_mysql reads a row from MySQL as root, no password" \
  || fail "php check.php: expected 'ok 1', got '$got'"

it_finish
