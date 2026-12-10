#!/usr/bin/env bash
# Unit tests for the `php` and `php-extensions` sandbox.conf keys.
#
# The keys buy PHP and Composer in the image: a build-time layer (Ubuntu's PHP
# for ON, a series from packages.sury.org for a pin, the baseline extensions
# plus any extras, and Composer from getcomposer.org), an allowlist fragment for
# Packagist, and COMPOSER_CACHE_DIR, which sandbox.sh points into the group's
# cache volume.
#
# WHAT THIS FILE CANNOT COVER, and what does: these are wiring and logic
# assertions (build args, validation, the layer's shape, the launcher's argv).
# That the layer BUILDS, that `php -m` lists the extensions and that Composer
# installs a project in restricted mode is integration cases 820-php-runs
# (`services` variant) and 825-php-pinned-runs (`mariadb` variant), each
# demonstrated failing by its mutations.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
TMP_ROOT="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Confined to the owning process, as every test that may fork
# (tests/test-exit-trap-ownership.sh).
TRAP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TRAP_OWNER" ]] && rm -rf "$TMP_ROOT"' EXIT

# build.sh's sourced guard, checked before anything here reaches build.sh;
# tests/lib-build-guard.sh says why (bugs review TST-56).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$REPO_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# ── Part A: sandbox.conf values → PHP_SERIES and PHP_EXTENSIONS build args ─────
php_build_args() {  # $1 = sandbox.conf body → every docker build arg, one per line
  local d
  d="$(mktemp -d "$TMP_ROOT/ba.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp\n' >&2; return 1; }
  printf '# schema-version: 4\n%s\n' "$1" > "$d/sandbox.conf"
  ( export SANDBOX_CONF="$d/sandbox.conf"
    # shellcheck source=/dev/null
    source "$REPO_DIR/build.sh"
    declare -a args=()
    build_args_from_config args
    printf '%s\n' "${args[@]}" )
}
has_arg() {  # $1 = conf body, $2 = the exact line expected, $3 = label
  local out; out="$(php_build_args "$1")"
  grep -qxF -- "$2" <<<"$out" && pass "$3" || fail "$3 (got: $(grep -E '^PHP_(SERIES|EXTENSIONS)=' <<<"$out" || printf 'neither PHP arg'))"
}
no_arg() {  # $1 = conf body, $2 = arg name that must be absent, $3 = label
  local out; out="$(php_build_args "$1")"
  if [[ -z "$out" ]]; then
    fail "$3: build_args_from_config produced nothing at all — this assertion verified nothing"
  elif grep -q "^$2=" <<<"$out"; then
    fail "$3 (got: $(grep "^$2=" <<<"$out"))"
  else
    pass "$3"
  fi
}
has_arg 'php=ON'  'PHP_SERIES=ubuntu' "php=ON → PHP_SERIES=ubuntu (Ubuntu's own PHP)"
has_arg 'php=8.4' 'PHP_SERIES=8.4'    "php=8.4 → PHP_SERIES=8.4 (packages.sury.org)"
# Review Focus 1: a pin equal to Ubuntu's own series is still a pin, from Surý.
has_arg 'php=8.3' 'PHP_SERIES=8.3'    "php=8.3 → PHP_SERIES=8.3, not ubuntu (a pin is a pin even when it matches Ubuntu's series)"
for off in 'php=OFF' 'php=' 'copilot=ON'; do
  no_arg "$off" PHP_SERIES "'$off' → no PHP_SERIES build arg (the config digest must not move)"
done
# Review Focus 2: messy lists.
has_arg $'php=ON\nphp-extensions=http, xdebug,' 'PHP_EXTENSIONS=http xdebug' \
  "php-extensions='http, xdebug,' → PHP_EXTENSIONS='http xdebug' (spaces and empty entries dropped)"
has_arg $'php=8.4\nphp-extensions=http' 'PHP_EXTENSIONS=http' "php=8.4 + php-extensions=http → PHP_EXTENSIONS=http"
no_arg $'php=ON\nphp-extensions=OFF' PHP_EXTENSIONS "php-extensions=OFF → no PHP_EXTENSIONS build arg"
no_arg $'php=ON\nphp-extensions='    PHP_EXTENSIONS "php-extensions= → no PHP_EXTENSIONS build arg"
no_arg $'php=ON\nphp-extensions=,'   PHP_EXTENSIONS "php-extensions=',' (nothing but separators) → no PHP_EXTENSIONS build arg"
no_arg $'php=OFF\nphp-extensions=http' PHP_EXTENSIONS "php=OFF → no PHP_EXTENSIONS build arg, whatever php-extensions says"

# ── Part B: validate_config ────────────────────────────────────────────────────
VC_TMP="$(mktemp -d "$TMP_ROOT/vc.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp\n'; exit 1; }
vc() {  # $1 = sandbox.conf body → sets VC_RC and VC_OUT
  printf '# schema-version: 4\n%s\n' "$1" > "$VC_TMP/sandbox.conf"
  VC_OUT="$(SANDBOX_CONF="$VC_TMP/sandbox.conf" bash -c "source '$REPO_DIR/build.sh'; check_config; validate_config" 2>&1)"
  VC_RC=$?
}
check_good() {  # $1 = conf body
  vc "$1"
  [[ "$VC_RC" -eq 0 ]] && pass "validate_config accepts '${1//$'\n'/ }'" \
    || fail "validate_config accepts '${1//$'\n'/ }' (rc=$VC_RC, out='$VC_OUT')"
}
check_bad() {  # $1 = conf body, $2 = text the message must hold
  vc "$1"
  [[ "$VC_RC" -ne 0 && "$VC_OUT" == *php* && "$VC_OUT" == *"$2"* ]] \
    && pass "validate_config refuses '${1//$'\n'/ }', saying: $2" \
    || fail "validate_config refuses '${1//$'\n'/ }' with '$2' (rc=$VC_RC, out='$VC_OUT')"
}
for good in 'php=ON' 'php=OFF' 'php=' 'php=8.3' 'php=8.4' 'php=8.5' \
            $'php=OFF\nphp-extensions=' $'php=OFF\nphp-extensions=OFF' \
            $'php=ON\nphp-extensions=http, xdebug,' $'php=8.4\nphp-extensions=pdo_sqlsrv'; do
  check_good "$good"
done
check_bad 'php=8.4.1'      'php=8.4.1 pins a release; pin the series instead: php=8.4'
check_bad 'php=8.3,8.4'    'php only supports a single value'
check_bad 'php=8'          'is not ON, OFF or a PHP series (e.g. 8.4)'
check_bad 'php=latest'     'is not ON, OFF or a PHP series (e.g. 8.4)'
check_bad 'php=08.4'       'is not ON, OFF or a PHP series (e.g. 8.4)'
check_bad 'php=on'         'capitals'
check_bad $'php=OFF\nphp-extensions=http' 'php-extensions is set but php is off'
check_bad $'php=\nphp-extensions=http'    'php-extensions is set but php is off'
check_bad $'php=ON\nphp-extensions=HTTP'      'php-extensions entry "HTTP" is not an extension name'
check_bad $'php=ON\nphp-extensions=pecl-http' 'php-extensions entry "pecl-http" is not an extension name'
# A missing comma is refused, not glued into one name ("httpxdebug").
check_bad $'php=ON\nphp-extensions=http xdebug' 'php-extensions entry "http xdebug" is not an extension name'
check_bad $'php=ON\nphp-extensions=http,php8.4-xdebug' 'php-extensions entry "php8.4-xdebug" is not an extension name'
vc $'php=OFF\nphp-extensions=http'
[[ "$VC_OUT" == *'Turn php on (php=ON or a series) or leave php-extensions empty.'* ]] \
  && pass "the php-extensions-without-php error says how to fix it" || fail "php-extensions without php: the fix line (out='$VC_OUT')"

# ── Part F: the shipped defaults ───────────────────────────────────────────────
grep -qx 'php=OFF' "$REPO_DIR/sandbox.conf" && pass "sandbox.conf ships php=OFF" || fail "sandbox.conf ships php=OFF"
grep -qx 'php-extensions=' "$REPO_DIR/sandbox.conf" && pass "sandbox.conf ships php-extensions= (none)" || fail "sandbox.conf ships php-extensions="

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
