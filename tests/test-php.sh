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
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=portability.sh
source "$TESTS_HERE/portability.sh"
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
  : > "$d/docs"   # what `doc*` would match, were the list glob-expanded
  ( export SANDBOX_CONF="$d/sandbox.conf"
    cd "$d" || exit 1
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
has_arg $'php=ON\nphp-extensions=http ,xdebug' 'PHP_EXTENSIONS=http xdebug' \
  "php-extensions='http ,xdebug' → PHP_EXTENSIONS='http xdebug' (a blank before the comma dropped too)"
# Verbatim, never glob-expanded into a file name (here: docs); validate_config,
# which build_image runs first, is what refuses it.
has_arg $'php=ON\nphp-extensions=doc*' 'PHP_EXTENSIONS=doc*' "php-extensions='doc*' is never glob-expanded into a file name (here: docs)"
no_arg $'php=ON\nphp-extensions=OFF' PHP_EXTENSIONS "php-extensions=OFF → no PHP_EXTENSIONS build arg"
no_arg $'php=ON\nphp-extensions='    PHP_EXTENSIONS "php-extensions= → no PHP_EXTENSIONS build arg"
no_arg $'php=ON\nphp-extensions=,'   PHP_EXTENSIONS "php-extensions=',' (nothing but separators) → no PHP_EXTENSIONS build arg"
no_arg $'php=OFF\nphp-extensions=http' PHP_EXTENSIONS "php=OFF → no PHP_EXTENSIONS build arg, whatever php-extensions says"

# ── Part B: validate_config ────────────────────────────────────────────────────
VC_TMP="$(mktemp -d "$TMP_ROOT/vc.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp\n'; exit 1; }
: > "$VC_TMP/docs"   # validate_config runs here: what `doc*` would match, were the list glob-expanded
vc() {  # $1 = sandbox.conf body → sets VC_RC and VC_OUT
  printf '# schema-version: 4\n%s\n' "$1" > "$VC_TMP/sandbox.conf"
  VC_OUT="$(cd "$VC_TMP" && SANDBOX_CONF="$VC_TMP/sandbox.conf" bash -c "source '$REPO_DIR/build.sh'; check_config; validate_config" 2>&1)"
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
# Never glob-expanded: a pattern is refused as written, not as the file it matches.
check_bad $'php=ON\nphp-extensions=doc*' 'php-extensions entry "doc*" is not an extension name'
check_bad $'php=ON\nphp-extensions=*'    'php-extensions entry "*" is not an extension name'
vc $'php=OFF\nphp-extensions=http'
[[ "$VC_OUT" == *'Turn php on (php=ON or a series) or leave php-extensions empty.'* ]] \
  && pass "the php-extensions-without-php error says how to fix it" || fail "php-extensions without php: the fix line (out='$VC_OUT')"

# ── Part F: the shipped defaults ───────────────────────────────────────────────
grep -qx 'php=OFF' "$REPO_DIR/sandbox.conf" && pass "sandbox.conf ships php=OFF" || fail "sandbox.conf ships php=OFF"
grep -qx 'php-extensions=' "$REPO_DIR/sandbox.conf" && pass "sandbox.conf ships php-extensions= (none)" || fail "sandbox.conf ships php-extensions="
# PHP is not a database server: it has its own section header, between the
# database servers' (mongo=OFF) and its own key.
hdr_at="$(grep -n '^# ── PHP ' "$REPO_DIR/sandbox.conf" | head -1 | cut -d: -f1)"
mg_at="$(grep -nx 'mongo=OFF' "$REPO_DIR/sandbox.conf" | cut -d: -f1)"; php_at="$(grep -nx 'php=OFF' "$REPO_DIR/sandbox.conf" | cut -d: -f1)"
[[ -n "$hdr_at" && -n "$mg_at" && -n "$php_at" && "$mg_at" -lt "$hdr_at" && "$hdr_at" -lt "$php_at" ]] \
  && pass "sandbox.conf gives php= its own '# ── PHP' section" || fail "sandbox.conf PHP section header (mongo=$mg_at header=$hdr_at php=$php_at)"

# ── Part C: sandbox.sh points Composer's cache into the group's cache volume ───
sb_run() {  # $1 = sandbox.conf body → prints the path of the captured argv file
  local d
  d="$(mktemp -d "$TMP_ROOT/sb.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp\n' >&2; return 1; }
  mkdir -p "$d/home" "$d/bin" "$d/app" "$d/launch"
  printf '# schema-version: 4\n%s\n' "$1" > "$d/sandbox.conf"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" > "$d/container.env"
  cat > "$d/bin/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$d/volumes" "\$@"
if [[ "\$1" == "run" ]]; then shift; printf '%s\n' "\$@" > "$d/argv"; exit 0; fi
exit 1
DOCKER
  chmod +x "$d/bin/docker"
  ( HOME="$(p_realdir "$d/home")"; export HOME
    export PATH="$d/bin:$PATH" SANDBOX_CONF="$d/sandbox.conf" AI_CONTAINER_GROUP_INIT=clean SANDBOX_USER=dev
    unset SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS \
          AI_CONTAINER_GROUP CONTAINER_SHM_SIZE SANDBOX_ENV_FILE IMAGE_NAME CONTAINER_NAME \
          CONTAINER_CPUS CONTAINER_MEMORY CONTAINER_MEMORY_RESERVATION CONTAINER_MEMORY_SWAP \
          GITHUB_PERSONAL_ACCESS_TOKEN COMPOSER_CACHE_DIR COMPOSER_AUTH
    [[ -n "${2:-}" ]] && export SANDBOX_ENV_FILE="$d/container.env"
    cd "$d/launch" && bash "$REPO_DIR/sandbox.sh" restricted "$d/app" ) >"$d/out" 2>&1 </dev/null
  printf '%s' "$d/argv"
}
composer_cache_case() {  # $1 = conf body, $2 = expected value ('' = none), $3 = label
  local argv; argv="$(sb_run "$1")"
  if [[ ! -s "$argv" ]]; then
    fail "$3: sandbox.sh never reached docker run — nothing was verified"
  elif [[ -z "$2" ]]; then
    grep -q '^COMPOSER_CACHE_DIR=' "$argv" && fail "$3 (got: $(grep '^COMPOSER_CACHE_DIR=' "$argv"))" || pass "$3"
  elif grep -qx -- "COMPOSER_CACHE_DIR=$2" "$argv" && grep -qE -- ":${2%/composer}\$" "$argv"; then
    pass "$3"
  else
    fail "$3 (got: $(grep '^COMPOSER_CACHE_DIR=' "$argv" || printf 'no COMPOSER_CACHE_DIR'); cache mount: $(grep -E '/\.cache$' "$argv" || printf none))"
  fi
}
composer_cache_case 'php=ON'  /home/dev/.cache/composer "php=ON → COMPOSER_CACHE_DIR in the group's ~/.cache volume (mounted at the same home)"
composer_cache_case 'php=8.4' /home/dev/.cache/composer "php=8.4 → COMPOSER_CACHE_DIR too (a pin is as on as ON)"
composer_cache_case 'php=OFF' ''                        "php=OFF → no COMPOSER_CACHE_DIR"
# Review Focus 4: a project's own COMPOSER_CACHE_DIR in container.env is set
# aside, because the launcher's -e list is what container_env_filter refuses.
argv="$(sb_run 'php=ON' 'COMPOSER_CACHE_DIR=/tmp/elsewhere')"
if [[ ! -s "$argv" ]]; then
  fail "container.env COMPOSER_CACHE_DIR: sandbox.sh never reached docker run — nothing was verified"
elif grep -qF 'the launcher sets COMPOSER_CACHE_DIR itself' "${argv%/argv}/out" \
     && [[ "$(grep -c '^COMPOSER_CACHE_DIR=' "$argv")" == 1 ]] && grep -qx 'COMPOSER_CACHE_DIR=/home/dev/.cache/composer' "$argv"; then
  pass "a project's COMPOSER_CACHE_DIR in container.env is refused, saying the launcher sets it; the launcher's value is the one passed"
else
  fail "container.env COMPOSER_CACHE_DIR (out: $(grep -i composer "${argv%/argv}/out" | head -2); argv: $(grep -i composer "$argv" | tr '\n' ' '))"
fi

# ── Part E: the Dockerfile layer's shape ──────────────────────────────────────
DF="$REPO_DIR/Dockerfile"
layer="$(awk '/^ARG PHP_SERIES=$/{grab=1} grab{print} grab && /^$/{exit}' "$DF")"
at() { grep -nF -- "$1" <<<"$layer" | head -1 | cut -d: -f1; }       # first line holding $1
last_at() { grep -nF -- "$1" <<<"$layer" | tail -1 | cut -d: -f1; }  # last line holding $1
[[ -n "$layer" ]] && pass "E the Dockerfile declares ARG PHP_SERIES= (empty default = skip)" || fail "E ARG PHP_SERIES="
grep -qx 'ARG PHP_EXTENSIONS=' <<<"$layer" && pass "E ARG PHP_EXTENSIONS=" || fail "E ARG PHP_EXTENSIONS="
grep -qx 'ARG SURY_PHP_FINGERPRINT=15058500A0235D97F5D10063B188E2B695BD4743' <<<"$layer" \
  && pass "E Surý's signing key is pinned by its fingerprint (verified 2026-12-10)" || fail "E ARG SURY_PHP_FINGERPRINT"
grep -qF 'if [ -n "$PHP_SERIES" ]' <<<"$layer" && pass "E the layer is skipped when the arg is empty" || fail "E skip guard"
# Ubuntu's path: the series is Ubuntu's own php-cli's, and nothing third-party.
grep -qF 'apt-cache depends php-cli' <<<"$layer" \
  && pass "E ON reads the series from Ubuntu's php-cli metapackage, not a hardcoded 8.3" || fail "E ubuntu series lookup"
ub_at="$(at 'if [ "$PHP_SERIES" = ubuntu ]')"; else_at="$(at '      else')"; sury_first="$(at 'packages.sury.org')"
[[ -n "$ub_at" && -n "$else_at" && -n "$sury_first" && "$ub_at" -lt "$(at 'apt-cache depends php-cli')" \
   && "$(at 'apt-cache depends php-cli')" -lt "$else_at" && "$else_at" -lt "$sury_first" ]] \
  && pass "E packages.sury.org appears only after the ubuntu branch, in the pinned one" || fail "E ubuntu path reaches no third party"
# The pinned path: fail closed, by name, before apt sees the repository.
rel_at="$(at '"$repo/dists/${codename}/Release"')"; upd_at="$(at 'apt-get update --error-on=any')"
[[ -n "$rel_at" && -n "$upd_at" && "$rel_at" -lt "$upd_at" ]] \
  && pass "E a pin checks Surý publishes for this Ubuntu (its Release file) before apt sees the repository" || fail "E Release check order"
grep -qF 'repo=https://packages.sury.org/php' <<<"$layer" && ! grep -qiE 'launchpad|ppa:ondrej' <<<"$layer" \
  && pass "E the source is packages.sury.org, never the deprecated PPA" || fail "E source"
grep -qF 'php=${PHP_SERIES} in sandbox.conf: packages.sury.org publishes no PHP ${PHP_SERIES} for Ubuntu ${codename}' <<<"$layer" \
  && grep -qF 'madison="$(apt-cache madison "php${PHP_SERIES}-cli")"' <<<"$layer" \
  && grep -qF 'if ! grep -qF packages.sury.org <<<"$madison"; then' <<<"$layer" \
  && pass "E a series Surý does not publish fails the build, naming it" || fail "E series check"
key_at="$(at 'https://packages.sury.org/php/apt.gpg')"; fpr_at="$(at '!= "$SURY_PHP_FINGERPRINT"')"; kr_at="$(at '/usr/share/keyrings/')"
[[ -n "$key_at" && -n "$fpr_at" && -n "$kr_at" && "$key_at" -lt "$fpr_at" && "$fpr_at" -lt "$kr_at" ]] \
  && pass "E the key's fingerprint is compared with the pinned one before it becomes a keyring" || fail "E key check order"
grep -qF "\$1==\"pub\"{p=1;next} p&&\$1==\"fpr\"{print \$10;p=0}" <<<"$layer" \
  && grep -qF '{ gpg --batch --show-keys --with-colons "$GNUPGHOME/apt.gpg" || true; }' <<<"$layer" \
  && pass "E the comparison is over every primary key in the file, so a second key fails it" || fail "E primary fingerprints"
grep -qF 'Package: php* libpcre2-*\nPin: origin packages.sury.org\nPin-Priority: 990' <<<"$layer" \
  && grep -qF 'Package: *\nPin: origin packages.sury.org\nPin-Priority: 100' <<<"$layer" \
  && pass "E Surý's PHP packages and the PCRE2 library they need win (990); its other packages lose to Ubuntu's (100)" || fail "E apt preferences"
# Since 2026-12-11 Surý's PHP (8.3 to 8.5) for Ubuntu 24.04 needs libpcre2-8-0
# >= 10.47 and Ubuntu has 10.42 (measured): the one library of Ubuntu's that
# Surý's replaces, named here so it stays the only one.
list_rm="$(at 'rm -f /etc/apt/sources.list.d/ai-containers-sury-php.list /etc/apt/preferences.d/ai-containers-sury-php')"
inst_at="$(last_at 'apt-get install -y --no-install-recommends "${pkgs[@]}"')"
[[ -n "$list_rm" && -n "$inst_at" && "$list_rm" -gt "$inst_at" ]] \
  && pass "E Surý's source and preferences are removed at the end of the layer, so no later layer draws from them" || fail "E cleanup"
grep -qF 'madison="$(apt-cache madison "php${ver}-cli")"' <<<"$layer" \
  && grep -qF 'if ! grep -qF "| ${installed} | https://packages.sury.org/" <<<"$madison"; then' <<<"$layer" \
  && pass "E a pin is checked to have installed Surý's build (php=8.3 must not quietly be Ubuntu's)" || fail "E origin of the installed CLI"
# What is installed.
grep -qF 'pkgs=("php${ver}-cli")' <<<"$layer" && ! grep -qF '"php${ver}"' <<<"$layer" \
  && pass "E php<ver>-cli is installed, never the php<ver> metapackage (it pulls Apache)" || fail "E cli only"
grep -qF 'for ext in mbstring xml curl zip intl bcmath gd mysql pgsql sqlite3 readline opcache redis pcov; do' <<<"$layer" \
  && pass "E the baseline extensions (spec D5)" || fail "E baseline"
grep -qF 'if [ "$ext" = opcache ] && dpkg --compare-versions "$ver" ge 8.5; then continue; fi' <<<"$layer" \
  && pass "E opcache is skipped from 8.5 on, where it is core" || fail "E opcache guard"
ext_chk="$(at 'apt-cache show "php${ver}-${ext}"')"
[[ -n "$ext_chk" && -n "$inst_at" && "$ext_chk" -lt "$inst_at" ]] \
  && grep -qF 'php-extensions=${ext}: no php${ver}-${ext} package in ${src}' <<<"$layer" \
  && grep -qF 'An extension built into PHP (openssl, json, pcre, session, zlib, …) needs no entry' <<<"$layer" \
  && pass "E an extra the source does not carry fails before the install, naming it and the source" || fail "E extension check"
# Ubuntu 24.04's php8.3-http does not depend on php8.3-raphf, which it cannot
# load without (measured 2026-12-10: "Cannot load module "http" because required
# module "raphf" is not loaded"); Surý's does. So the layer adds it.
grep -qF 'if [ "$ext" = http ]; then pkgs+=("php${ver}-raphf"); fi' <<<"$layer" \
  && pass "E http brings raphf, which Ubuntu's php8.3-http fails to depend on" || fail "E http → raphf"
grep -qF "if ! startup=\"\$(php -r '' 2>&1)\" || [ -n \"\$startup\" ]; then" <<<"$layer" \
  && grep -qF "printf '%s\\n' \"\$startup\" >&2" <<<"$layer" \
  && pass "E the build fails if PHP does not start cleanly (an extension that cannot load is named, not shipped)" || fail "E clean startup check"
grep -qF '/etc/php/${ver}/cli/conf.d/' <<<"$layer" && grep -qF 'xdebug.mode=off' <<<"$layer" \
  && pass "E Xdebug, when asked for, is installed off" || fail "E xdebug ini"
grep -qF 'https://getcomposer.org/download/latest-stable/composer.phar' <<<"$layer" \
  && grep -qF 'composer.phar.sha256sum' <<<"$layer" && grep -qF 'sha256sum -c' <<<"$layer" \
  && grep -qF '/usr/local/bin/composer' <<<"$layer" \
  && pass "E Composer: latest stable, checked against its published SHA-256, at /usr/local/bin/composer" || fail "E composer"
grep -qF "got=\"\$(php -r 'echo PHP_MAJOR_VERSION.\".\".PHP_MINOR_VERSION;')\"" <<<"$layer" \
  && grep -qF 'if [ "$got" != "$ver" ]; then' <<<"$layer" \
  && grep -qF 'COMPOSER_ALLOW_SUPERUSER=1 composer --version' <<<"$layer" \
  && pass "E the build fails unless php is the series asked for and composer runs" || fail "E final checks"
grep -qF 'rm -rf /var/lib/apt/lists/*' <<<"$layer" && pass "E apt's lists are dropped" || fail "E apt lists"
# Follow-ups from PR #451's review.
# Errors name the value the user wrote: php=ON, not PHP_SERIES's internal `ubuntu`.
grep -qF 'if [ "$PHP_SERIES" = ubuntu ]; then asked=php=ON; else asked="php=${PHP_SERIES}"; fi' <<<"$layer" \
  && grep -qF 'echo "ERROR: ${asked} php-extensions=${PHP_EXTENSIONS} in sandbox.conf: PHP does not start cleanly:"' <<<"$layer" \
  && grep -qF 'echo "ERROR: ${asked} in sandbox.conf: the image'"'"'s php is ${got}, not ${ver}."' <<<"$layer" \
  && ! grep -qF 'echo "ERROR: php=${PHP_SERIES} php-extensions' <<<"$layer" \
  && pass "E errors that can fire on Ubuntu's path say php=ON, not php=ubuntu" || fail "E asked= in errors"
# Every baseline package is checked by name before the install, so a series that
# lacks one fails in sandbox.conf terms, not as apt's "Unable to locate package".
base_chk="$(at 'and every image gets ${ext} (the baseline).')"
[[ -n "$base_chk" && -n "$inst_at" && "$base_chk" -lt "$inst_at" ]] \
  && grep -qF 'echo "ERROR: ${asked} in sandbox.conf: no php${ver}-${ext} package in ${src}, and every image gets ${ext} (the baseline)." >&2; \' <<<"$layer" \
  && pass "E a baseline package the source lacks fails before the install, naming it" || fail "E baseline names checked"
# A pin whose install apt refuses says what that most likely means.
grep -qF 'if ! apt-get install -y --no-install-recommends "${pkgs[@]}"; then' <<<"$layer" \
  && grep -qF 'a Surý package needs a newer library than Ubuntu'"'"'s, which this layer prefers (priority 100)' <<<"$layer" \
  && pass "E a refused install on a pin names the likely cause (Surý needing a newer library than Ubuntu's)" || fail "E install failure explained"
# gpg only when missing: the image's essentials bring gnupg already.
grep -qF 'command -v gpg >/dev/null || apt-get install -y --no-install-recommends gpg' <<<"$layer" \
  && pass "E gpg is installed only if the image lacks it" || fail "E gpg only if missing"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
