#!/usr/bin/env bash
set -euo pipefail
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)

# build.sh — build the AI sandbox image.
#
# Reads sandbox.conf, regenerates the allowlist-*.txt files from the *.d/
# fragment directories, and passes a --build-arg per component to docker build.

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Not again where they are there: at each launch sandbox.sh loads this file from inside its folder, and these
# by their path would be another folder's, where one stands there by then (ai_containers_config_digest).
# shellcheck source=SCRIPTDIR/sandbox-common.sh
[[ -n "${_SANDBOX_COMMON_SOURCED:-}" ]] || source "${_here}/sandbox-common.sh"
# shellcheck source=host-preflight.sh
declare -F host_checkout_preflight >/dev/null || source "${_here}/host-preflight.sh"

usage() {
  cat <<'EOF'
Usage:
  ./build.sh [image-name] [--no-cache]

Builds the AI sandbox image (reads sandbox.conf, regenerates allowlists).

Arguments:
  image-name   Optional image tag to build (default: $IMAGE_NAME or ai-sandbox).

Flags:
  --no-cache   Pass --no-cache to docker build (also: NO_CACHE=1 ./build.sh).

Environment variables:
  IMAGE_NAME   Image to build (default: ai-sandbox).
  NO_CACHE     Set to 1 to pass --no-cache to docker build.
  GITHUB_TOKEN Build-time only. Passed to docker build as a BuildKit secret
               (--secret id=github_token) so install-tools.sh can use the
               authenticated GitHub API (5000 req/h vs 60 req/h). Never written
               into any image layer or visible in `docker history`. If unset,
               GITHUB_PERSONAL_ACCESS_TOKEN is used as a fallback.

Configuration:
  Edit sandbox.conf to enable or disable optional components before building.
EOF
}

# ── Validation ─────────────────────────────────────────────────────────────────

# validate_server_on_off <key> <what Ubuntu 24.04 carries>: a server key whose
# only values are ON and OFF, because Ubuntu's archive carries one version of it.
# A version could not be honoured, so it is refused rather than ignored. A
# lowercase on/off never reaches here: check_config, which build_image runs
# first, refuses it for every key (bugs review BLD-8).
validate_server_on_off() {
  local v; v=$(get_versions "$1")
  [[ -z "$v" || "$v" == "ON" || "$v" == "OFF" ]] && return 0
  printf 'ERROR: %s value "%s" is not ON or OFF.\n' "$1" "$v" >&2
  printf '       Ubuntu 24.04 carries one %s, so a version cannot be pinned.\n' "$2" >&2
  exit 1
}

# comma_list_names <key> — a comma-separated sandbox.conf list, one entry per
# line: each entry trimmed of surrounding blanks, empty entries (a trailing
# comma) dropped, OFF meaning none. Inner blanks are kept, so a missing comma
# ("http xdebug") reaches validate_config as one bad name instead of being glued
# into another. Split with read, never an unquoted expansion: that would
# glob-expand the user's text, turning `doc*` into a file name that passes the
# check.
comma_list_names() {
  local raw e parts=()
  raw="$(version_list "$1")"
  IFS=, read -r -a parts <<<"$raw"
  for e in ${parts[@]+"${parts[@]}"}; do
    e="${e#"${e%%[![:space:]]*}"}"
    e="${e%"${e##*[![:space:]]}"}"
    [[ -n "$e" ]] && printf '%s\n' "$e"
  done
  return 0
}

# php_extension_names — the php-extensions list, one entry per line.
php_extension_names() { comma_list_names php-extensions; }

# tesseract_language_names — tesseract-languages, one code per line (see
# comma_list_names).
tesseract_language_names() { comma_list_names tesseract-languages; }

validate_config() {
  if is_enabled copilot && ! is_enabled github-cli; then
    printf 'NOTE: copilot=ON implies github-cli. gh CLI will be installed for authentication.\n' >&2
  fi
  local angular_val; angular_val=$(get_versions angular-cli)
  if [[ "$angular_val" == *,* ]]; then
    printf 'ERROR: angular-cli only supports a single version (got: "%s").\n' "$angular_val" >&2
    printf '       Use ON (latest), a single version number (e.g. 19), or OFF.\n' >&2
    exit 1
  fi
  # playwright names ONE version whose dependency list the build layer asks for,
  # so a comma-separated value has no meaning — the layer runs a single
  # `npx playwright@<ver> install-deps`. Caught here, like angular-cli's, because
  # the alternative is an npx failure complaining about a package named
  # "1.50.0,1.58.2", which points nowhere near this key.
  local pw_val; pw_val=$(get_versions playwright)
  if [[ "$pw_val" == *,* ]]; then
    printf 'ERROR: playwright only supports a single version (got: "%s").\n' "$pw_val" >&2
    printf '       Use ON (latest at build time), a single version (e.g. 1.58.2), or OFF.\n' >&2
    exit 1
  fi
  # A lowercase on/off (read as a version, `npx playwright@on`) is refused by
  # check_config, which build_image runs first, for every key (BLD-8).
  # npm names ONE version for the default Node's npm, installed by a single
  # `npm install -g npm@<ver>`; a list would reach npm as a package named
  # "npm@11.6.2,12.2.2".
  local npm_val; npm_val=$(get_versions npm)
  if [[ "$npm_val" == *,* ]]; then
    printf 'ERROR: npm only supports a single version (got: "%s").\n' "$npm_val" >&2
    printf '       Use ON (newest at build time), a single version (e.g. 12.2.2), or OFF.\n' >&2
    exit 1
  fi
  # heroku-cli, installed the same way, by one `npm install -g heroku@<ver>`.
  local heroku_val; heroku_val=$(get_versions heroku-cli)
  if [[ "$heroku_val" == *,* ]]; then
    printf 'ERROR: heroku-cli only supports a single version (got: "%s").\n' "$heroku_val" >&2
    printf '       Use ON (newest at build time), a single version (e.g. 11.15.0), or OFF.\n' >&2
    exit 1
  fi
  # postgres names ONE server major (spec D6/D7). Checked here because every
  # mistake below otherwise surfaces as an apt error inside the build — "Unable to
  # locate package postgresql-on" — which names neither this key nor this file.
  # Order matters: a list, then a leading zero (017 would reach the layer as
  # postgresql-017, which PGDG does not have), then a minor (with the major to
  # pin instead), then anything that is not a number. A lowercase on/off is
  # check_config's, which build_image runs first (BLD-8).
  local pg_val; pg_val=$(get_versions postgres)
  if [[ -n "$pg_val" && "$pg_val" != "ON" && "$pg_val" != "OFF" ]]; then
    local pg_major="${pg_val%%.*}"
    pg_major="${pg_major#"${pg_major%%[!0]*}"}"
    if [[ "$pg_val" == *,* ]]; then
      printf 'ERROR: postgres only supports a single value (got: "%s").\n' "$pg_val" >&2
      printf '       Use ON (newest major at build time), a major version (e.g. 17), or OFF.\n' >&2
      exit 1
    elif [[ "$pg_val" =~ ^0[0-9]*$ ]]; then
      if [[ -n "$pg_major" ]]; then
        printf 'ERROR: postgres=%s has a leading zero; write postgres=%s\n' "$pg_val" "$pg_major" >&2
      else
        printf 'ERROR: postgres value "%s" is not ON, OFF or a major version number (e.g. 17).\n' "$pg_val" >&2
      fi
      exit 1
    elif [[ "$pg_val" =~ ^[0-9]+\.[0-9.]*$ ]]; then
      if [[ -n "$pg_major" ]]; then
        printf 'ERROR: postgres=%s pins a minor version; pin the major instead: postgres=%s\n' "$pg_val" "$pg_major" >&2
        printf '       PGDG ships only the latest minor of each major.\n' >&2
      else
        printf 'ERROR: postgres value "%s" is not ON, OFF or a major version number (e.g. 17).\n' "$pg_val" >&2
      fi
      exit 1
    elif [[ ! "$pg_val" =~ ^[1-9][0-9]*$ ]]; then
      printf 'ERROR: postgres value "%s" is not ON, OFF or a major version number (e.g. 17).\n' "$pg_val" >&2
      exit 1
    fi
  fi
  validate_server_on_off redis 'Redis (7.0)'
  validate_server_on_off mysql 'MySQL (8.0)'
  # mongo names ONE release series, X.Y, as MongoDB's repository names them
  # (noble/mongodb-org/8.0) — not a major (its 8.2 is a separate series) and not
  # a release (the repository carries several per series). Checked here because
  # every mistake below otherwise surfaces as an apt 404 inside the build.
  local mg_val; mg_val=$(get_versions mongo)
  if [[ -n "$mg_val" && "$mg_val" != "ON" && "$mg_val" != "OFF" ]]; then
    if [[ "$mg_val" == *,* ]]; then
      printf 'ERROR: mongo only supports a single value (got: "%s").\n' "$mg_val" >&2
      printf '       Use ON (the 8.0 series), a release series (e.g. 8.2), or OFF.\n' >&2
      exit 1
    elif [[ "$mg_val" =~ ^([1-9][0-9]*\.[0-9]+)\.[0-9]+$ ]]; then
      printf 'ERROR: mongo=%s pins a release; pin the series instead: mongo=%s\n' "$mg_val" "${BASH_REMATCH[1]}" >&2
      printf '       MongoDB'"'"'s repository is per series, and installs its newest release.\n' >&2
      exit 1
    elif [[ "$mg_val" =~ ^[1-9][0-9]*$ ]]; then
      printf 'ERROR: mongo=%s names a major; MongoDB'"'"'s repository is per series: mongo=%s.0\n' "$mg_val" "$mg_val" >&2
      exit 1
    elif [[ ! "$mg_val" =~ ^[1-9][0-9]*\.[0-9]+$ ]]; then
      printf 'ERROR: mongo value "%s" is not ON, OFF or a release series (e.g. 8.0).\n' "$mg_val" >&2
      exit 1
    fi
  fi
  # mariadb: ON is Ubuntu's own (10.11); a pin is a release SERIES, X.Y, from
  # MariaDB's repository (dlm.mariadb.com/repo/mariadb-server/<series>), which
  # carries several releases per series and installs the newest.
  local md_val; md_val=$(get_versions mariadb)
  if [[ -n "$md_val" && "$md_val" != "ON" && "$md_val" != "OFF" ]]; then
    if [[ "$md_val" == *,* ]]; then
      printf 'ERROR: mariadb only supports a single value (got: "%s").\n' "$md_val" >&2
      printf '       Use ON (Ubuntu'"'"'s 10.11), a release series (e.g. 11.4), or OFF.\n' >&2
      exit 1
    elif [[ "$md_val" =~ ^([1-9][0-9]*\.[0-9]+)\.[0-9]+$ ]]; then
      printf 'ERROR: mariadb=%s pins a release; pin the series instead: mariadb=%s\n' "$md_val" "${BASH_REMATCH[1]}" >&2
      printf '       MariaDB'"'"'s repository is per series, and installs its newest release.\n' >&2
      exit 1
    elif [[ ! "$md_val" =~ ^[1-9][0-9]*\.[0-9]+$ ]]; then
      printf 'ERROR: mariadb value "%s" is not ON, OFF or a release series (e.g. 11.4).\n' "$md_val" >&2
      exit 1
    fi
  fi
  # php: ON is Ubuntu's own (8.3); a pin is a SERIES, X.Y, from packages.sury.org,
  # which publishes one package set per series (php8.4-cli, …) and so cannot
  # install a release. Same grammar and refusals as mariadb's.
  local php_val; php_val=$(get_versions php)
  if [[ -n "$php_val" && "$php_val" != "ON" && "$php_val" != "OFF" ]]; then
    if [[ "$php_val" == *,* ]]; then
      printf 'ERROR: php only supports a single value (got: "%s").\n' "$php_val" >&2
      printf '       Use ON (Ubuntu'"'"'s 8.3), a PHP series (e.g. 8.4), or OFF.\n' >&2
      exit 1
    elif [[ "$php_val" =~ ^([1-9][0-9]*\.[0-9]+)\.[0-9]+$ ]]; then
      printf 'ERROR: php=%s pins a release; pin the series instead: php=%s\n' "$php_val" "${BASH_REMATCH[1]}" >&2
      printf '       packages.sury.org publishes one package set per series, at its newest release.\n' >&2
      exit 1
    elif [[ ! "$php_val" =~ ^[1-9][0-9]*\.[0-9]+$ ]]; then
      printf 'ERROR: php value "%s" is not ON, OFF or a PHP series (e.g. 8.4).\n' "$php_val" >&2
      exit 1
    fi
  fi
  # php-extensions: each name becomes the package php<series>-<name> in the
  # layer, so anything but a bare extension name would reach apt as some other
  # package (or as an option). Whether the source carries it is the layer's
  # check, by name, since only apt there knows.
  local php_ext
  if [[ -n "$(php_extension_names)" ]] && ! is_active php; then
    printf 'ERROR: php-extensions is set but php is off.\n' >&2
    printf '       Turn php on (php=ON or a series) or leave php-extensions empty.\n' >&2
    exit 1
  fi
  while IFS= read -r php_ext; do
    if [[ -z "$php_ext" || "$php_ext" == *[!a-z0-9_]* ]]; then
      printf 'ERROR: php-extensions entry "%s" is not an extension name (lowercase letters, digits and _, e.g. http).\n' "$php_ext" >&2
      exit 1
    fi
  done < <(php_extension_names)
  # android-sdk, expo, figma, google-fonts, bitbucket and gitlab: ON or OFF.
  # android-sdk needs a JDK, which the Android Gradle Plugin runs on (spec D1) —
  # the same on every architecture.
  local onoff_key onoff_val
  for onoff_key in android-sdk expo figma google-fonts bitbucket gitlab; do
    onoff_val=$(get_versions "$onoff_key")
    if [[ -n "$onoff_val" && "$onoff_val" != "ON" && "$onoff_val" != "OFF" ]]; then
      printf 'ERROR: %s takes ON or OFF (got: "%s").\n' "$onoff_key" "$onoff_val" >&2
      exit 1
    fi
  done
  if is_enabled android-sdk && ! any_has_versions openjdk graalvm-ce graalvm-oracle; then
    printf 'ERROR: android-sdk=ON needs a JDK: the Android Gradle Plugin runs on one.\n' >&2
    printf '       Set one, e.g. openjdk=17.0.<n> (what Expo SDK 54 and React Native 0.81 document).\n' >&2
    exit 1
  fi
  # android-sdk-packages: sdkmanager package paths (ndk;27.1.12297006). Whether
  # sdkmanager knows one is the reconcile's to find out, package by package.
  local sdk_pkg sdk_pkg_re='^[A-Za-z0-9._;-]+$'
  if [[ -n "$(android_sdk_package_names)" ]] && ! is_enabled android-sdk; then
    printf 'ERROR: android-sdk-packages is set but android-sdk is off.\n' >&2
    printf '       Turn android-sdk on or leave android-sdk-packages empty.\n' >&2
    exit 1
  fi
  while IFS= read -r sdk_pkg; do
    if [[ ! "$sdk_pkg" =~ $sdk_pkg_re ]]; then
      printf 'ERROR: android-sdk-packages entry "%s" is not an sdkmanager package path (e.g. ndk;27.1.12297006).\n' "$sdk_pkg" >&2
      exit 1
    fi
  done < <(android_sdk_package_names)
  # ffmpeg, tesseract, poppler-utils and git-lfs: ON or OFF. tesseract-languages are tesseract's
  # own codes (deu, chi_sim, script-latn), each installed as tesseract-ocr-<code>;
  # whether Ubuntu has the pack is the layer's check, by name.
  local media_key media_val tess_code tess_re='^[a-z][a-z0-9_-]*$'
  for media_key in ffmpeg tesseract poppler-utils git-lfs; do
    media_val=$(get_versions "$media_key")
    if [[ -n "$media_val" && "$media_val" != "ON" && "$media_val" != "OFF" ]]; then
      printf 'ERROR: %s takes ON or OFF (got: "%s").\n' "$media_key" "$media_val" >&2
      exit 1
    fi
  done
  if [[ -n "$(tesseract_language_names)" ]] && ! is_enabled tesseract; then
    printf 'ERROR: tesseract-languages is set but tesseract is off.\n' >&2
    printf '       Turn tesseract on or leave tesseract-languages empty.\n' >&2
    exit 1
  fi
  while IFS= read -r tess_code; do
    if [[ ! "$tess_code" =~ $tess_re ]]; then
      printf 'ERROR: tesseract-languages entry "%s" is not a tesseract language code (lowercase, e.g. deu or chi_sim).\n' "$tess_code" >&2
      exit 1
    fi
  done < <(tesseract_language_names)
  # One server on localhost:3306 and /var/run/mysqld/mysqld.sock, and their
  # packages conflict: the image can hold MySQL or MariaDB, not both.
  if is_active mysql && is_active mariadb; then
    printf 'ERROR: mysql and mariadb are both on; choose one.\n' >&2
    printf '       Both serve localhost:3306 and /var/run/mysqld/mysqld.sock, and their packages conflict.\n' >&2
    exit 1
  fi
  local jvm_key jvm_val ver
  for jvm_key in openjdk graalvm-ce graalvm-oracle kotlin scala maven gradle; do
    jvm_val=$(version_list "$jvm_key")
    [[ -z "$jvm_val" ]] && continue
    IFS=',' read -ra _vers <<< "$jvm_val"
    for ver in "${_vers[@]}"; do
      ver="${ver// /}"
      if [[ "$ver" != *.* ]]; then
        printf 'ERROR: %s version "%s" looks like a major version only.\n' "$jvm_key" "$ver" >&2
        printf '       SDKMAN requires full patch versions, e.g. 21.0.5 not 21.\n' >&2
        printf '       Run "sdk list java" inside a container to see valid identifiers.\n' >&2
        exit 1
      fi
    done
  done
  # db-clients is a CLOSED set, not free-form versions. Catch a typo here with a clear
  # error instead of letting it through to a warning buried in the docker build output
  # (where it would still have flipped KEEP_BUILD_TOOLCHAIN on and grown the image).
  local db_val db_c
  db_val=$(version_list db-clients)
  if [[ -n "$db_val" ]]; then
    IFS=',' read -ra _dbs <<< "$db_val"
    for db_c in "${_dbs[@]}"; do
      db_c="${db_c// /}"
      [[ -z "$db_c" ]] && continue
      case "$db_c" in
        pg|mysql|mongo) ;;
        *)
          printf 'ERROR: unknown db-clients entry "%s".\n' "$db_c" >&2
          printf '       Allowed (comma-separated subset): pg, mysql, mongo. Leave empty to skip.\n' >&2
          exit 1
          ;;
      esac
    done
  fi
  # rust and go take ONE value (a toolchain, a release); a list became a 404 URL or
  # a toolchain named "stable,nightly", naming neither key (bugs review BLD-7).
  local _one
  for _one in rust go; do
    if [[ "$(get_versions "$_one")" == *,* ]]; then
      printf 'ERROR: %s only supports a single value (got: "%s").\n' "$_one" "$(get_versions "$_one")" >&2
      exit 1
    fi
  done
  # A tool fetched from a vendor URL with no ${VERSION} in it cannot be pinned: the
  # pin was installed as whatever /latest/ served, with a NOTE in the build log,
  # where AGENTS.md says it is refused (bugs review BLD-5).
  local _tool _tv
  while IFS= read -r _tool; do
    tools_read_descriptor "$_tool" || continue
    # shellcheck disable=SC2154  # TOOL_install/TOOL_url: set by tools_read_descriptor() in tools-lib.sh (sourced)
    [[ "$TOOL_install" == url && "$TOOL_url" != *'${VERSION}'* ]] || continue
    _tv="$(get_versions "$_tool")"
    if [[ -n "$_tv" && "$_tv" != ON && "$_tv" != OFF && "$_tv" != latest ]]; then
      printf 'ERROR: %s=%s cannot be pinned: its download URL has no version in it.\n' "$_tool" "$_tv" >&2
      printf '       Use ON (whatever the vendor serves as latest) or OFF.\n' >&2
      exit 1
    fi
  done < <(tools_list_names)
}

# ── Allowlist generation ─────────────────────────────────────────────────────────

include_fragment() {
  local fragment="$1"
  if [[ -f "$fragment" ]]; then cat "$fragment"; fi
}

fragment_if_enabled() {   # <fragment> <key>... → the fragment, when any key is ON
  local fragment="$1"; shift
  if any_enabled "$@"; then printf '%s\n' "$fragment"; fi
}

fragment_if_has_versions() {   # <fragment> <key>... → the fragment, when any key has a version
  local fragment="$1"; shift
  if any_has_versions "$@"; then printf '%s\n' "$fragment"; fi
}

# allowlist_fragments <domains|proxy|cidrs>: the fragments generate_allowlists
# puts into that allowlist, in order, one per line, each named from the engine
# directory. A chosen fragment is listed whether or not its file is there
# (include_fragment adds nothing for one that is not): this list is what
# sandbox.conf and tools.d chose, and what the files hold is the payload
# digest's. The launcher's config digest reads the same list
# (sandbox-common.sh: ai_containers_config_digest()), so a key that adds no
# build argument but only a fragment (figma=, expo=, android-sdk='s allowlist,
# an agent's hosts) marks an image built before it changed as stale (issue
# #462). A kind it does not know is refused, never answered with no fragments.
allowlist_fragments() {
  local d f
  case "$1" in
    domains)
      d=allowlist-domains.d
      printf '%s\n' "$d/base.txt"
      fragment_if_enabled       "$d/github-cli.txt"      github-cli
      fragment_if_enabled       "$d/github-copilot.txt"  copilot
      fragment_if_enabled       "$d/kiro.txt"            kiro
      fragment_if_enabled       "$d/claude-code.txt"     claude-code
      fragment_if_enabled       "$d/codex.txt"           codex
      fragment_if_enabled       "$d/gemini.txt"          gemini
      fragment_if_enabled       "$d/graphify.txt"        graphify
      fragment_if_enabled       "$d/yarn.txt"            yarn
      fragment_if_enabled       "$d/kubectl.txt"         kubectl
      fragment_if_enabled       "$d/aws-cli.txt"         aws-cli
      fragment_if_enabled       "$d/azure-cli.txt"       azure-cli
      while IFS= read -r f; do printf '%s\n' "$d/$f.txt"; done < <(active_tool_fragments)
      fragment_if_has_versions  "$d/sdkman.txt"          openjdk graalvm-ce graalvm-oracle kotlin scala maven gradle
      fragment_if_has_versions  "$d/openjdk.txt"         openjdk graalvm-ce graalvm-oracle
      printf '%s\n' "$d/nvm.txt" "$d/pyenv.txt"
      fragment_if_has_versions  "$d/rvm.txt"             ruby
      if db_clients_has mongo; then printf '%s\n' "$d/mongodb.txt"; fi
      fragment_if_has_versions  "$d/rust.txt"            rust
      fragment_if_has_versions  "$d/go.txt"              go
      fragment_if_enabled       "$d/goreleaser.txt"      goreleaser
      fragment_if_enabled       "$d/vale.txt"            vale
      if is_active angular-cli; then printf '%s\n' "$d/angular-cli.txt"; fi
      # is_active, NOT is_enabled: the key's grammar is ON | x.y.z | OFF, and a
      # PINNED version is every bit as on as ON. Gating this with is_enabled would
      # leave a pinned install unable to download a single browser through the
      # firewall — a failure that reads as a network problem and points nowhere
      # near sandbox.conf.
      if is_active playwright; then printf '%s\n' "$d/playwright.txt"; fi
      # is_active again: php=8.4 (a pinned series) needs Packagist as much as php=ON.
      if is_active php; then printf '%s\n' "$d/php.txt"; fi
      # is_enabled: ON | OFF keys. android-sdk.txt is network policy, so it follows the
      # key on every architecture, even where the launcher skips the SDK itself.
      if is_enabled android-sdk; then printf '%s\n' "$d/android-sdk.txt"; fi
      if is_enabled expo; then printf '%s\n' "$d/expo.txt"; fi
      if is_enabled figma; then printf '%s\n' "$d/figma.txt"; fi
      if is_enabled google-fonts; then printf '%s\n' "$d/google-fonts.txt"; fi
      if is_enabled bitbucket; then printf '%s\n' "$d/bitbucket.txt"; fi
      if is_enabled gitlab; then printf '%s\n' "$d/gitlab.txt"; fi
      if is_active heroku-cli; then printf '%s\n' "$d/heroku-cli.txt"; fi
      printf '%s\n' "$d/custom.txt"
      ;;
    proxy)
      d=allowlist-proxy-domains.d
      fragment_if_enabled  "$d/github-copilot.txt"  copilot
      fragment_if_enabled  "$d/kiro.txt"            kiro
      fragment_if_enabled  "$d/claude-code.txt"     claude-code
      fragment_if_enabled  "$d/codex.txt"           codex
      fragment_if_enabled  "$d/gemini.txt"          gemini
      fragment_if_enabled  "$d/graphify.txt"        graphify
      if is_active heroku-cli; then printf '%s\n' "$d/heroku-cli.txt"; fi
      while IFS= read -r f; do printf '%s\n' "$d/$f.txt"; done < <(active_tool_fragments)
      printf '%s\n' "$d/custom.txt"
      ;;
    cidrs)
      d=allowlist-cidrs.d
      printf '%s\n' "$d/base.txt"
      fragment_if_enabled  "$d/github-copilot.txt"  copilot
      printf '%s\n' "$d/custom.txt"
      ;;
    *) return 1 ;;
  esac
}

# write_allowlist <kind> <file>: <file> in the engine directory, from the
# fragments allowlist_fragments lists for <kind>. The list is taken first, so a
# kind it refuses writes nothing and returns 1: read through a process
# substitution, its status was lost and the file held the header alone.
# A fragment two keys chose goes in once: gitlab-cli brings the gitlab= key's
# own, and the refresh looks up every entry it is given on every run.
write_allowlist() {
  local kind="$1" out="$2" frags f
  local -A seen=()
  frags="$(allowlist_fragments "$kind")" || return 1
  {
    printf '# AUTO-GENERATED by build.sh — do not edit directly.\n'
    printf '# Edit files in %s/ and run: ./build.sh\n\n' "${out%.txt}.d"
    while IFS= read -r f; do
      [[ -z "${seen[_$f]:-}" ]] || continue
      seen[_$f]=1
      include_fragment "./$f"
    done <<<"$frags"
  } > "./$out"
}

# From inside the folder: by its path these would be written into another one, where that stands there by now.
generate_allowlists() (
  _ac_in_dir "$script_dir" || exit 1
  for f in allowlist-domains.d allowlist-proxy-domains.d allowlist-cidrs.d; do
    f="$f/custom.txt"
    if [[ ! -f "./$f" && -f "./${f}.example" ]]; then
      cp "./${f}.example" "./$f"
      printf 'Created %s from template (gitignored — add your own entries there)\n' "$script_dir/$f"
    fi
  done

  printf 'Generating allowlists from sandbox.conf...\n'

  write_allowlist domains allowlist-domains.txt
  write_allowlist proxy   allowlist-proxy-domains.txt
  write_allowlist cidrs   allowlist-cidrs.txt
)

# ── Build-arg generation ─────────────────────────────────────────────────────────

build_args_from_config() {
  local -n _args=$1

  local component arg mapping
  local bool_mappings=(
    "kiro:INSTALL_KIRO"
    "kubectl:INSTALL_KUBECTL"
    "aws-cli:INSTALL_AWS_CLI"
    "azure-cli:INSTALL_AZURE_CLI"
    "github-cli:INSTALL_GITHUB_CLI"
    "yarn:INSTALL_YARN"
    "pnpm:INSTALL_PNPM"
    "goreleaser:INSTALL_GORELEASER"
    "qmd:INSTALL_QMD"
    "bun:INSTALL_BUN"
    "imagemagick:INSTALL_IMAGEMAGICK"
    "wkhtmltopdf:INSTALL_WKHTMLTOPDF"
    "shellcheck:INSTALL_SHELLCHECK"
  )
  for mapping in "${bool_mappings[@]}"; do
    component="${mapping%%:*}"
    arg="${mapping##*:}"
    if is_enabled "$component"; then value=1; else value=0; fi
    _args+=(--build-arg "${arg}=${value}")
  done

  if is_enabled copilot && ! is_enabled github-cli; then
    _args+=(--build-arg "INSTALL_GITHUB_CLI=1")
  fi

  _args+=(--build-arg "TOOL_VERSIONS=$(tool_versions_arg)")

  local angular_raw; angular_raw=$(get_versions angular-cli)
  if [[ "$angular_raw" == "ON" ]]; then
    _args+=(--build-arg "ANGULAR_CLI_VERSION=latest")
  elif [[ -n "$angular_raw" && "$angular_raw" != "OFF" ]]; then
    _args+=(--build-arg "ANGULAR_CLI_VERSION=${angular_raw}")
  else
    _args+=(--build-arg "ANGULAR_CLI_VERSION=")
  fi

  # Playwright's OS dependency list, asked of Playwright itself at build time.
  # ON cannot pass through as the literal string (npx would resolve
  # playwright@ON); a pinned version passes verbatim; OFF and empty both become
  # EMPTY, which is the Dockerfile layer's skip condition. Emitting "OFF" here is
  # the ruby=OFF defect this repo already paid for once — the literal value
  # reached the runtime and was treated as a version.
  local pw_raw; pw_raw=$(get_versions playwright)
  if [[ "$pw_raw" == "ON" ]]; then
    _args+=(--build-arg "PLAYWRIGHT_VERSION=latest")
  elif [[ -n "$pw_raw" && "$pw_raw" != "OFF" ]]; then
    _args+=(--build-arg "PLAYWRIGHT_VERSION=${pw_raw}")
  else
    _args+=(--build-arg "PLAYWRIGHT_VERSION=")
  fi

  # The default Node's npm. ON becomes `latest` (npm would read the literal as a
  # dist-tag named ON); a pinned version passes verbatim. OFF and empty emit
  # NOTHING, so the config digest of a project that leaves the key alone does
  # not move because the key exists.
  local npm_raw; npm_raw=$(get_versions npm)
  if [[ "$npm_raw" == "ON" ]]; then
    _args+=(--build-arg "NPM_VERSION=latest")
  elif [[ -n "$npm_raw" && "$npm_raw" != "OFF" ]]; then
    _args+=(--build-arg "NPM_VERSION=${npm_raw}")
  fi

  # PostgreSQL server major for the in-container test cluster (PGDG). ON becomes
  # `latest`, which the Dockerfile layer resolves through PGDG's own `postgresql`
  # metapackage; a pinned major passes verbatim. OFF and empty emit NOTHING — not
  # an empty arg — so the config digest of a project that never enables the key
  # is unaffected by the key existing.
  local pg_raw; pg_raw=$(get_versions postgres)
  if [[ "$pg_raw" == "ON" ]]; then
    _args+=(--build-arg "POSTGRES_VERSION=latest")
  elif [[ -n "$pg_raw" && "$pg_raw" != "OFF" ]]; then
    _args+=(--build-arg "POSTGRES_VERSION=${pg_raw}")
  fi
  # Redis: INSTALL_REDIS=1 when ON, and NOTHING otherwise — not INSTALL_REDIS=0 —
  # for the reason above: the config digest of a project that never enables the
  # key must not move because the key exists.
  if is_enabled redis; then
    _args+=(--build-arg "INSTALL_REDIS=1")
  fi
  if is_enabled mysql; then
    _args+=(--build-arg "INSTALL_MYSQL=1")
  fi
  # MongoDB release series. ON is 8.0 — the series the db-clients=mongo layer
  # installs mongosh from, and MongoDB's current major; not "newest", because
  # MongoDB's newer series on the same major (8.2, 8.3) are shorter-lived. A
  # pinned series passes verbatim; OFF and empty emit nothing, as for postgres.
  # MariaDB: `ubuntu` for ON (Ubuntu's own package, no third-party repository),
  # a pinned series verbatim (MariaDB's repository), nothing when OFF.
  local md_raw; md_raw=$(get_versions mariadb)
  if [[ "$md_raw" == "ON" ]]; then
    _args+=(--build-arg "MARIADB_SERIES=ubuntu")
  elif [[ -n "$md_raw" && "$md_raw" != "OFF" ]]; then
    _args+=(--build-arg "MARIADB_SERIES=${md_raw}")
  fi
  local mg_raw; mg_raw=$(get_versions mongo)
  if [[ "$mg_raw" == "ON" ]]; then
    _args+=(--build-arg "MONGO_SERIES=8.0")
  elif [[ -n "$mg_raw" && "$mg_raw" != "OFF" ]]; then
    _args+=(--build-arg "MONGO_SERIES=${mg_raw}")
  fi
  # PHP: `ubuntu` for ON (Ubuntu's own, no third-party repository), a pinned
  # series verbatim (packages.sury.org), nothing when OFF — and the extras only
  # when PHP is on, space-separated. Neither arg is emitted for a project that
  # never turns PHP on, so its config digest does not move.
  local php_raw; php_raw=$(get_versions php)
  if [[ "$php_raw" == "ON" ]]; then
    _args+=(--build-arg "PHP_SERIES=ubuntu")
  elif [[ -n "$php_raw" && "$php_raw" != "OFF" ]]; then
    _args+=(--build-arg "PHP_SERIES=${php_raw}")
  fi
  local php_exts; php_exts="$(php_extension_names | tr '\n' ' ')"
  php_exts="${php_exts% }"
  if [[ -n "$php_exts" ]] && is_active php; then
    _args+=(--build-arg "PHP_EXTENSIONS=${php_exts}")
  fi
  # ffmpeg, tesseract, poppler-utils and git-lfs: emitted only when on, never =0 — as an entry
  # in bool_mappings they would add an arg to every project, moving its digest.
  if is_enabled ffmpeg; then _args+=(--build-arg "INSTALL_FFMPEG=1"); fi
  if is_enabled poppler-utils; then _args+=(--build-arg "INSTALL_POPPLER_UTILS=1"); fi
  if is_enabled git-lfs; then _args+=(--build-arg "INSTALL_GIT_LFS=1"); fi
  if is_enabled tesseract; then
    _args+=(--build-arg "INSTALL_TESSERACT=1")
    local tess_langs; tess_langs="$(tesseract_language_names | tr '\n' ' ')"; tess_langs="${tess_langs% }"
    [[ -z "$tess_langs" ]] || _args+=(--build-arg "TESSERACT_LANGUAGES=${tess_langs}")
  fi
  # Heroku's CLI, from npm: nothing when it is off, for the same reason.
  local heroku_raw; heroku_raw=$(get_versions heroku-cli)
  if [[ "$heroku_raw" == "ON" ]]; then
    _args+=(--build-arg "HEROKU_CLI_VERSION=latest")
  elif [[ -n "$heroku_raw" && "$heroku_raw" != "OFF" ]]; then
    _args+=(--build-arg "HEROKU_CLI_VERSION=${heroku_raw}")
  fi

  local jvm_keys=(openjdk graalvm-ce graalvm-oracle kotlin scala maven gradle)
  if any_has_versions "${jvm_keys[@]}"; then
    _args+=(--build-arg "INSTALL_SDKMAN=1")
  else
    _args+=(--build-arg "INSTALL_SDKMAN=0")
  fi

  local ver
  ver="$(version_list openjdk)";        _args+=(--build-arg "OPENJDK_VERSIONS=$(versions_to_space "$ver")")
  ver="$(version_list graalvm-ce)";     _args+=(--build-arg "GRAALVM_VERSIONS=$(versions_to_space "$ver")")
  ver="$(version_list graalvm-oracle)"; _args+=(--build-arg "GRAALVM_ORACLE_VERSIONS=$(versions_to_space "$ver")")
  ver="$(version_list kotlin)";         _args+=(--build-arg "KOTLIN_VERSIONS=$(versions_to_space "$ver")")
  ver="$(version_list scala)";          _args+=(--build-arg "SCALA_VERSIONS=$(versions_to_space "$ver")")
  ver="$(version_list maven)";          _args+=(--build-arg "MAVEN_VERSIONS=$(versions_to_space "$ver")")
  ver="$(version_list gradle)";         _args+=(--build-arg "GRADLE_VERSIONS=$(versions_to_space "$ver")")
  ver="$(version_list node)";           _args+=(--build-arg "NODE_EXTRA_VERSIONS=$(versions_to_space "$ver")")

  ver="$(get_versions nvm-version)"
  if [[ -n "$ver" ]]; then
    _args+=(--build-arg "NVM_VERSION=$ver")
  fi

  ver="$(version_list python)"; _args+=(--build-arg "PYTHON_EXTRA_VERSIONS=$(versions_to_space "$ver")")
  ver="$(version_list rust)";   _args+=(--build-arg "RUST_TOOLCHAIN=$ver")
  ver="$(version_list go)";     _args+=(--build-arg "GO_VERSION=$ver")

  # DB client libraries (client/dev libs + CLIs only — never servers).
  ver="$(version_list db-clients)"; _args+=(--build-arg "DB_CLIENTS=$(versions_to_space "$ver")")

  # Retain a runtime build toolchain so native extensions compile at runtime.
  # Needed whenever Ruby is present or a DB driver will be built — and now also
  # on request, because until `c-toolchain` existed there was no way to ASK for
  # a C compiler: it arrived only as a side effect of enabling Ruby or a DB
  # client, so a Go developer wanting `go test -race` (cgo, hence gcc) had to
  # switch on an unrelated language runtime to get one. Reported from a real
  # session on the dtmgd Go CLI, where the fallback was relocating 31 arm64
  # .debs by hand and wrapping gcc with -B and LD_LIBRARY_PATH to make a
  # displaced cc1 find its own support objects.
  #
  # DELIBERATELY NOT IMPLIED BY `go`. Go only needs a C compiler for cgo, which
  # most builds never touch; wiring it to the language key would grow every Go
  # image for a capability most of them never use. It is opt-in for the same
  # reason db-clients is.
  if has_versions ruby || has_versions db-clients || is_enabled c-toolchain; then
    _args+=(--build-arg "KEEP_BUILD_TOOLCHAIN=1")
  else
    _args+=(--build-arg "KEEP_BUILD_TOOLCHAIN=0")
  fi

  # Ruby-build/rvm dependency layer is baked only when Ruby is requested;
  # rvm itself and the interpreter are installed per-user at runtime.
  if has_versions ruby; then _args+=(--build-arg "RUBY_RUNTIME=1"); else _args+=(--build-arg "RUBY_RUNTIME=0"); fi
}

# ── Tool descriptor helpers ──────────────────────────────────────────────────────

# tool_versions_arg — "name=version;..." for every active tool (build-arg value).
tool_versions_arg() {
  # Named "pairs", not "out": sandbox-common.sh's enabled_agents_csv/-like
  # helpers use a local array ALSO named `out` — shellcheck's array/scalar
  # type tracking isn't scope-aware, so a plain string `out` here reads as
  # the same variable and falsely triggers SC2178/SC2179. Renaming sidesteps
  # the collision instead of suppressing a real pattern.
  local name raw ver pairs=""
  while IFS= read -r name; do
    raw=$(get_versions "$name")
    if [[ "$raw" == "ON" ]]; then ver="latest"
    elif [[ -n "$raw" && "$raw" != "OFF" ]]; then ver="$raw"
    else continue; fi
    pairs+="${name}=${ver};"
  done < <(tools_list_names)
  printf '%s' "${pairs%;}"
}

# active_tool_fragments — unique allowlist_fragment names of active tools.
active_tool_fragments() {
  local name
  while IFS= read -r name; do
    is_active "$name" || continue
    tools_read_descriptor "$name" || continue
    [[ -n "$TOOL_allowlist_fragment" ]] && printf '%s\n' "$TOOL_allowlist_fragment"
  done < <(tools_list_names) | sort -u
}

# preflight_private_tools — warn (non-fatal) when an active private tool has no token.
preflight_private_tools() {
  local token="${GITHUB_TOKEN:-${GITHUB_PERSONAL_ACCESS_TOKEN:-}}"
  [[ -n "$token" ]] && return 0
  local name warned=0
  while IFS= read -r name; do
    is_active "$name" || continue
    tools_read_descriptor "$name" || continue
    # shellcheck disable=SC2154  # TOOL_private: set by tools_read_descriptor() in tools-lib.sh (sourced)
    [[ "$TOOL_private" == "yes" ]] || continue
    if [[ "$warned" == 0 ]]; then
      printf '\n════════════════════════════════════════════════════════════════\n' >&2
      printf 'WARNING: no GITHUB_TOKEN set, but a PRIVATE tool is enabled:\n' >&2
      warned=1
    fi
    # shellcheck disable=SC2154  # TOOL_repo: set by tools_read_descriptor() in tools-lib.sh (sourced)
    printf '  - %s (%s) will be SKIPPED without a token.\n' "$name" "$TOOL_repo" >&2
  done < <(tools_list_names)
  if [[ "$warned" == 1 ]]; then
    printf '  Set GITHUB_TOKEN on the host and rebuild: ./build.sh\n' >&2
    printf '════════════════════════════════════════════════════════════════\n\n' >&2
  fi
}

# ── Build ──────────────────────────────────────────────────────────────────────

# warn_android_sdk_arch — android-sdk=ON on a host that cannot run the SDK's
# x86-64-only tools: say so and build anyway (spec D15), so one sandbox.conf
# serves a team on mixed machines. sandbox.sh skips the SDK there at launch.
warn_android_sdk_arch() {
  if is_enabled android-sdk && ! host_supports_android_sdk; then
    printf 'WARNING: android-sdk=ON: the Android SDK'"'"'s Linux tools are x86-64 only and docker here runs %s;\n' \
      "$ANDROID_SDK_ARCH" >&2
    printf '         the image builds, and its containers start without the SDK.\n' >&2
  fi
  return 0
}

# _build_context <folder>, in a process of its own: puts into it what the build takes out of this one, and no
# more: the Dockerfile, .dockerignore and what the COPY and ADD lines name, with the modes, which count in
# docker's cache as the content does (dates do not: tried, every step came from the cache). docker reads the
# folder that it gets a moment later than anybody looked at it, and hands the build the token where there is
# one, so by its path another folder's Dockerfile could be built, where a link stood there by then. This
# one is entered once, and has to be the one that this script started from.
#   Docker knows its language, and this reads only the plainest of it: names and simple patterns. What is not
# there is docker's to name. With a quote, a variable, a list, the whole folder, a RUN's mount of anything but
# a secret, a cache, a tmpfs, ssh or another stage, all goes that .dockerignore does not name.
_build_context() (
  to="$1" n="" f="" bad="" text="" all="" names=() found=() below=()
  declare -A whole=()
  no() { printf 'ERROR: %s. No image is built.\n' "$1" >&2; exit 1; }
  shopt -s dotglob nullglob
  _ac_in_dir "$script_dir" || exit 1
  here="$(pwd -P)"
  [[ -f ./Dockerfile && ! -L ./Dockerfile ]] || no "Dockerfile is a link, or not there"
  # One name a line. Not what comes out of another stage, from the network, or stands in the Dockerfile itself.
  # shellcheck disable=SC2016  # awk's
  wanted='
    /^[ \t]*#/ || (line != "" && /^[ \t]*$/) { next }
    { line = line $0; if (sub(/\\[ \t]*$/, " ", line)) next; $0 = line; line = "" }
    toupper($1) == "RUN" {
      for (i = 2; i <= NF; i++) if ($i ~ /^--mount=/ && $i !~ /[=,]type=(secret|cache|tmpfs|ssh)(,|$)/ && $i !~ /[=,]from=/) print "."
      next }
    (toupper($1) != "COPY" && toupper($1) != "ADD") || /[ \t]--from=/ { next }
    # Its last word is where it goes, and does not count.
    { odd = ""; for (i = 2; i < NF; i++) if ($i ~ /[]["$\\\047]/) odd = 1
      if (odd) { print "."; next }
      for (i = 2; i < NF; i++) if ($i !~ /^--/ && $i !~ /^<</ && $i !~ /:\/\//) print $i }'
  text="$(awk "$wanted" ./Dockerfile)" || no "the Dockerfile cannot be read"
  while IFS= read -r n; do
    [[ -n "$n" ]] || continue
    while [[ "$n" == ./* || "$n" == /* ]]; do n="${n#.}" n="${n#/}"; done
    n="${n%/}"
    case "/$n/" in //|/./|*'**'*) all=1; continue ;; */../*) continue ;; esac
    n="$n/"; while [[ "$n" == *//* || "$n" == */./* ]]; do n="${n/\/.\///}" n="${n/\/\///}"; done; n="${n%/}"
    found=()
    # By the shell itself: `compgen -G` leaves names with a dot in front out before bash 5.3. And `.*` is `.` and
    # `..` too before 5.2, which docker never means. awk's words have no blanks in them.
    if [[ "$n" == *[*?]* ]]; then
      for f in $n; do case "/$f/" in */./*|*/../*) ;; *) found+=("$f") ;; esac; done
    elif [[ -e "./$n" || -L "./$n" ]]; then found=("$n"); fi
    names+=(${found[@]+"${found[@]}"})
  done <<< "$text"
  if [[ -n "$all" ]]; then
    names=()
    # Where it takes a name back (!), docker sorts them out.
    if [[ -f ./.dockerignore ]] && ! LC_ALL=C grep -q '^[[:space:]]*!' ./.dockerignore; then all=named; fi
    for n in *; do [[ "$all" == named ]] && LC_ALL=C grep -qxF -e "$n" -e "/$n" -e "$n/" ./.dockerignore 2>/dev/null || names+=("$n"); done
  elif (( ${#names[@]} > 0 )); then
    # On the way to a name a link would be followed, and find says nothing of it.
    for n in "${names[@]}"; do while [[ -z "$bad" && "$n" == */* ]]; do n="${n%/*}"; [[ ! -L "./$n" ]] || bad="./$n"; done; done
    [[ -n "$bad" ]] || bad="$(find "${names[@]/#/./}" ! -type f ! -type d -print -quit)" || no "what the Dockerfile copies cannot be looked through"
    [[ -z "$bad" ]] || no "$(_ac_term "${bad#./}") is a link, or something else that is no file"
    # tar takes a link for a link in the last place, and follows one on the way, which can be there by now. So
    # what lies further down is taken in its own folder, which has to be the one with that very path.
    # One in a folder that is taken whole comes with that.
    found=("${names[@]}") names=()
    for n in "${found[@]}"; do whole["$n"]=1; done
    for n in "${found[@]}"; do
      if [[ "$n" != */* ]]; then names+=("$n"); continue; fi
      f="$n"; while [[ "$f" == */* ]]; do f="${f%/*}"; [[ -z "${whole["$f"]:-}" ]] || continue 2; done
      below+=("$n")
    done
  fi
  names+=(Dockerfile); [[ ! -e ./.dockerignore ]] || names+=(.dockerignore)
  # A Mac's tar would bring files of its own for attributes.
  export COPYFILE_DISABLE=1
  not_copied="what the build takes cannot be copied to $(_ac_term "$to")"
  tar -cf - "${names[@]/#/./}" | ( cd -- "$to" && tar -xpf - ) || no "$not_copied"
  for n in ${below[@]+"${below[@]}"}; do
    f="${n%/*}" n="${n##*/}"
    (
      cd -P -- "./$f" 2>/dev/null && f_id="$(_ac_dev_ino .)" && [[ "$(_ac_held_id "$here/$f")" == "$f_id" ]] \
        || no "$(_ac_term "$f") is another folder by now, or a link"
      # Nor through a link that came along: what is in there is this run's alone, and stays as it is.
      way="$f"; while [[ "$way" == */* && ! -L "$to/$way" ]]; do way="${way%/*}"; done
      [[ ! -L "$to/$way" ]] || no "$(_ac_term "$way") came along as a link"
      mkdir -p -- "$to/$f" && tar -cf - "./$n" | ( cd -- "$to/$f" && tar -xpf - ) || no "$not_copied"
    ) || exit 1
  done
)
# _build_from_copy <argument>…: docker build with these, and such a folder of this run's behind them, which is
# gone at every end but a SIGKILL.
_build_from_copy() (
  own=""
  # With what can be closed in there, since the modes are the project's. No status of this one's.
  trap '[[ -z "$own" ]] || { chmod -R u+rwX -- "$own" 2>/dev/null; rm -rf -- "${own:?}"; } || true' EXIT
  trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM
  _ac_dir_for_docker own build || exit 1
  _build_context "$own" || exit 1
  docker build "$@" "$own"
)

build_image() {
  # What this project says is read in its folder, as it was at the start, from here on.
  _ac_in_own || exit 1
  check_config
  validate_config
  warn_android_sdk_arch
  # The group the launch will refuse — `host`, or a name that is no group — is
  # refused here too: runme.sh builds first, and the whole image was built for a
  # launch that could not start (LNCH-20).
  if [[ "${AI_CONTAINER_GROUP:-}" == host ]]; then
    local _gsf; _gsf="$(host_group_source "$script_dir")"
    [[ -z "$_gsf" ]] || printf 'NOTE: AI_CONTAINER_GROUP=host is set in %s.\n' "$_gsf" >&2
  fi
  validate_group_name "${AI_CONTAINER_GROUP:-default}"
  local build_image_name="${1:-$image_name}"
  local build_args=()
  # Never another project's tag, or a base image's (ENV-7) — checked before
  # anything is written, the allowlists included (review of the batch 10 merge),
  # and only for the name the committed sandbox.env chose: a different name
  # given as the argument is the user's (review of 162d4c3).
  if [[ "$build_image_name" == "$image_name" ]]; then
    ai_containers_build_retag_guard "$build_image_name" "$script_dir" || exit 1
  fi

  generate_allowlists
  build_args_from_config build_args

  if [[ "${NO_CACHE:-0}" == "1" ]]; then
    build_args+=(--no-cache)
  fi

  local _gh_build_token="${GITHUB_TOKEN:-${GITHUB_PERSONAL_ACCESS_TOKEN:-}}"
  if [[ -n "$_gh_build_token" ]]; then
    export GITHUB_TOKEN="$_gh_build_token"
    # shellcheck disable=SC2054  # one --secret flag value; the comma is docker's id=...,env=... syntax, not an array separator
    build_args+=(--secret id=github_token,env=GITHUB_TOKEN)
  fi

  preflight_private_tools

  # Image this tag pointed at before the build, so the replaced layer set can be
  # dropped afterwards instead of accumulating as a dangling image.
  local old_image_id
  old_image_id="$(docker image inspect --format '{{.Id}}' "$build_image_name" 2>/dev/null || true)"

  # PROVENANCE, as LABELS rather than a file in the image: a label costs no
  # layer, so stamping a build cannot itself invalidate one. Recorded even when
  # the digest tool is missing — built-at alone still answers "when", and a
  # partial stamp beats none.
  local _lbl
  while IFS= read -r _lbl; do build_args+=("$_lbl"); done \
    < <(ai_containers_provenance_labels "$script_dir")

  # The labels go by more files than the build takes, so by the folder itself: sandbox.sh compares them with
  # the project's. A wrong one brings a warning, and no more.
  _build_from_copy "${build_args[@]}" -t "$build_image_name"
  # The id the image carries, with its path, for another project's build to name
  # (ENV-8).
  ai_containers_project_record "$(_ac_dir_real "$script_dir")"

  # Only after a successful build: clean up the image it replaced.
  local new_image_id
  new_image_id="$(docker image inspect --format '{{.Id}}' "$build_image_name" 2>/dev/null || true)"
  remove_replaced_image "$old_image_id" "$new_image_id"
}

# Allow tests to source this file for its pure helpers without building.
# SOURCED-OR-EXECUTED, BY BEHAVIOUR RATHER THAN BY STRING. This was
# `[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0`, and it is correct only by
# accident of how people usually type the command.
#
# ai_containers_config_digest (sandbox-common.sh) computes the provenance label
# by SOURCING "$dir/build.sh" — an absolute path — after deliberately unsetting
# the re-entry guards. Execute build.sh by that same absolute path and $0 is
# byte-identical to BASH_SOURCE[0]: the guard concludes "not sourced", the whole
# build body runs INSIDE the digest subshell, and that body computes the digest
# again. Unbounded recursion. Measured 2026-09-01 via the one caller that does
# invoke by absolute path: 1077 build.sh processes over two hours, one new level
# roughly every seven seconds, never reaching `docker build` at all.
#
# `(return 0 2>/dev/null)` asks the shell instead of the argv: `return` outside a
# function succeeds only in a sourced file. Verified across all three cases —
# relative exec, absolute exec, and sourced-by-the-same-absolute-path — where the
# string form gets the third one wrong.
(return 0 2>/dev/null) && return 0

# ── Entry point ──────────────────────────────────────────────────────────────────

positional=()
for arg in "$@"; do
  case "$arg" in
    --no-cache)   NO_CACHE=1 ;;
    -h|--help|help|usage) usage; exit 0 ;;
    *)            positional+=("$arg") ;;
  esac
done

host_checkout_preflight "$_here" || exit 1
build_image "${positional[0]:-$image_name}"
