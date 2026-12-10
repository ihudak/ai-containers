#!/usr/bin/env bash
# summary:  php=ON in restricted mode: composer installs a real package from Packagist, through the allowlist, into the group's cache
# tags:     packages slow needs-external
# requires: docker launcher netadmin
# image:    services
# timeout:  900
#
# WHAT IS PROVEN, against the real image the `services` variant builds with
# php=ON, in RESTRICTED mode, in the agent's non-login shell:
#   1. `composer install` of a project requiring psr/log fetches its metadata
#      from repo.packagist.org and its zip from GitHub through the firewall —
#      allowlist-domains.d/php.txt, included because php is on, plus base.txt's
#      GitHub hosts — and installs it;
#   2. the download went into COMPOSER_CACHE_DIR, the group's cache volume.
#
# 820 and 825 install offline (a path repository) on purpose, so that they need
# no network; this case is the one that does, hence needs-external (a TAG, the
# 700-series split: an offline run excludes it rather than fails it).
#
# Mutation 828 demonstrates this case failing.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

launcher_up restricted || it_finish

# ── 1. A real package from Packagist, in restricted mode ──────────────────────
app="$(agent_exec "$IT_CID" 'd="$(mktemp -d)" && printf "%s\n" "{\"require\": {\"psr/log\": \"^3.0\"}}" > "$d/composer.json" && printf %s "$d"' 2>&1)"
[[ "$app" == /* ]] || { fail "could not make the project: $app"; it_finish; }
out="$(agent_exec "$IT_CID" "cd '$app' && composer install --no-interaction --no-progress 2>&1")"
rc=$?
if [[ "$rc" -eq 0 ]] && agent_exec "$IT_CID" "test -f '$app/vendor/psr/log/src/LoggerInterface.php'"; then
  pass "composer install fetched psr/log from Packagist through the restricted-mode firewall"
else
  fail "composer install of psr/log in restricted mode (rc=$rc):"; printf '%s\n' "$out" | tail -n 15 | sed 's/^/     /'
fi

# ── 2. Into the group's cache ─────────────────────────────────────────────────
cached="$(agent_exec "$IT_CID" 'find "$COMPOSER_CACHE_DIR" -path "*psr/log*" -name "*.zip" 2>/dev/null | head -1' 2>&1)"
[[ "$cached" == "$(agent_exec "$IT_CID" 'printf %s "$HOME/.cache/composer"')"/* ]] \
  && pass "the zip was cached under \$HOME/.cache/composer, the group's cache volume ($cached)" \
  || fail "no psr/log zip in the group's cache (found: '${cached:-nothing}')"

it_finish
