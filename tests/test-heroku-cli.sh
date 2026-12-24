#!/usr/bin/env bash
# Unit tests for the `heroku-cli` sandbox.conf key at build time: the build arg it
# becomes, the values it refuses, and the allowlist fragments it brings.
#
# WHAT IS ELSEWHERE: the launcher's half (the login's file in the group, and
# HEROKU_API_KEY) is in tests/test-tool-config-mounts.sh, what container.env may not
# set in tests/test-env-file.sh, and the command's link in
# tests/test-link-node-globals.sh. That the CLI is really installed, reaches Heroku
# through the firewall, keeps a login and hands git its credentials is a claim about
# the image: integration case 855-heroku-cli-runs, with mutations 855-860.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant: the engine is here at the repo root, and in base/ in a
# checkout that keeps it there (mgd-ai-containers), as ENGINE_DIR is elsewhere.
# REPO_DIR names the engine.
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'rm -rf "$TMP"' EXIT

# build.sh's sourced guard, checked before anything here reaches build.sh;
# tests/lib-build-guard.sh says why (bugs review TST-56).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$REPO_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# heroku_args <conf-body> — every HEROKU_CLI_VERSION build arg the real build.sh
# emits, whole, one per line: "emitted empty" and "not emitted" differ.
heroku_args() {
  printf '# schema-version: 4\n%s\n' "$1" > "$TMP/sandbox.conf"
  (
    export SANDBOX_CONF="$TMP/sandbox.conf"
    # shellcheck source=/dev/null
    source "$REPO_DIR/build.sh"
    declare -a args=()
    build_args_from_config args
    local a
    for a in "${args[@]}"; do
      [[ "$a" == HEROKU_CLI_VERSION=* ]] && printf '%s\n' "$a"
    done
  )
}

# ON cannot pass through as the literal string: npm would look for a dist-tag
# named ON.
for c in 'ON|HEROKU_CLI_VERSION=latest' '11.15.0|HEROKU_CLI_VERSION=11.15.0'; do
  val="${c%%|*}"; want="${c#*|}"
  got="$(heroku_args "heroku-cli=$val")"
  [[ "$got" == "$want" ]] && pass "heroku-cli=$val → $want" || fail "heroku-cli=$val → $want (got '$got')"
done

# OFF, empty and absent emit NOTHING: an empty argument would move the config
# digest of every project that leaves the key alone, and OFF is no version.
for body in 'heroku-cli=OFF' 'heroku-cli=' 'copilot=ON'; do
  got="$(heroku_args "$body")"
  [[ -z "$got" ]] && pass "'$body' emits no HEROKU_CLI_VERSION build arg" \
    || fail "'$body' emits no HEROKU_CLI_VERSION build arg (got '$got')"
done

# One layer runs one `npm install -g heroku@<ver>`, so a list is refused by name
# rather than reaching npm as a package called "heroku@11.14.0,11.15.0".
validate() {
  printf '# schema-version: 4\nheroku-cli=%s\n' "$1" > "$TMP/sandbox.conf"
  SANDBOX_CONF="$TMP/sandbox.conf" bash -c "source '$REPO_DIR/build.sh'; check_config; validate_config" 2>&1
}
out="$(validate 11.14.0,11.15.0)"; rc=$?
if (( rc != 0 )) && [[ "$out" == *"heroku-cli only supports a single version"* ]]; then
  pass "validate_config refuses a comma-separated heroku-cli value, by name"
else
  fail "validate_config refuses a comma-separated heroku-cli value (rc=$rc, out='$out')"
fi
# The controls, or the refusal would pass against one that refuses everything.
for good in ON OFF 11.15.0; do
  if out="$(validate "$good")"; then
    pass "validate_config accepts heroku-cli=$good"
  else
    fail "validate_config accepts heroku-cli=$good ($out)"
  fi
done

# The key brings Heroku's hosts, by name and by wildcard, and a pinned version is
# as on as ON. The files have to be there too: include_fragment adds nothing, and
# says nothing, for one that is not.
fragments() {  # <domains|proxy> <value>
  printf '# schema-version: 4\nheroku-cli=%s\n' "$2" > "$TMP/sandbox.conf"
  SANDBOX_CONF="$TMP/sandbox.conf" bash -c "source '$REPO_DIR/build.sh'; allowlist_fragments $1" 2>&1
}
for c in 'domains|allowlist-domains.d/heroku-cli.txt' 'proxy|allowlist-proxy-domains.d/heroku-cli.txt'; do
  kind="${c%%|*}"; frag="${c#*|}"
  for v in ON:1 11.15.0:1 OFF:0; do
    got="$(fragments "$kind" "${v%:*}" | grep -cxF "$frag")"
    [[ "$got" == "${v#*:}" ]] && pass "$kind: heroku-cli=${v%:*} lists $frag ${v#*:} time(s)" \
      || fail "$kind: heroku-cli=${v%:*} lists $frag $got time(s), want ${v#*:}"
  done
done
# What comes first: the API, the login, git over HTTPS, and the server of account
# notices, without which `heroku apps` takes a minute longer.
for h in api.heroku.com cli-auth.heroku.com git.heroku.com particleboard.heroku.com; do
  grep -qxF "$h" "$REPO_DIR/allowlist-domains.d/heroku-cli.txt" 2>/dev/null \
    && pass "heroku-cli.txt allowlists $h" || fail "heroku-cli.txt allowlists $h"
done
# The names the API gives out while a command runs can only be matched by wildcard.
for h in '*.heroku.com' '*.logplex.io'; do
  grep -qxF "$h" "$REPO_DIR/allowlist-proxy-domains.d/heroku-cli.txt" 2>/dev/null \
    && pass "heroku-cli's wildcards hold $h" || fail "heroku-cli's wildcards hold $h"
done
# Not the apps' own domain: its addresses are every Heroku app's, anyone's included.
if grep -qE '^[^#]*herokuapp' "$REPO_DIR"/allowlist-*domains.d/heroku-cli.txt 2>/dev/null; then
  fail "heroku-cli allowlists herokuapp.com, which is anyone's app"
else
  pass "heroku-cli does not allowlist herokuapp.com"
fi

# sync-to-projects.sh appends the key with the value this file ships.
grep -qx 'heroku-cli=OFF' "$REPO_DIR/sandbox.conf" \
  && pass "sandbox.conf ships heroku-cli=OFF" || fail "sandbox.conf ships heroku-cli=OFF"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
