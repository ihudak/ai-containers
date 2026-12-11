#!/usr/bin/env bash
# summary:  android-sdk=ON bootstraps the Android SDK into the group's volume at first start; sdkmanager and adb resolve in a non-login shell; a second start reuses it
# tags:     packages slow needs-external
# requires: docker launcher netadmin external
# image:    android
# timeout:  1800
#
# WHAT IS PROVEN, against the real image the `android` variant builds with
# openjdk=17 android-sdk=ON expo=ON, in RESTRICTED mode:
#   1. the first start ran android-sdk-reconcile.sh to its end — Google's
#      command-line tools downloaded through the firewall (android-sdk.txt),
#      checked against the pinned SHA-256, licences, platform-tools — with no
#      FAILED: line;
#   2. ANDROID_HOME is $HOME/Android/Sdk, and ANDROID_SDK_ROOT is not set;
#   3. the installed command-line tools are the pinned 24.0 (their
#      source.properties: in 24.0 `sdkmanager --version` prints the version of
#      the "Android CLI" it now wraps, not this), and in the agent's NON-login
#      shell `sdkmanager --list_installed` lists platform-tools, `android` (that
#      CLI) resolves and `adb version` runs — the entrypoint's links;
#   4. the SDK licence is accepted in the volume;
#   5. a second container of the group finds the SDK in the volume: it
#      downloads nothing and still has sdkmanager.
#
# needs-external is a TAG (the 700-series split) and `external` a requirement:
# the bootstrap downloads from dl.google.com. x86-64 only: Google ships the
# SDK's Linux tools for no other architecture (spec D15), so elsewhere it skips.
#
# The hermetic halves are tests/test-android-sdk.sh (keys, volume, launcher)
# and tests/test-android-sdk-reconcile.sh (the reconcile against stubs).
#
# Mutations 830-831 demonstrate this case failing.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

[[ "$(uname -m)" == x86_64 ]] || skip "the Android SDK's Linux tools are x86-64 only (spec D15); this host is $(uname -m)"

# The first start downloads ~170 MB before it hands over to the agent shell.
# shellcheck disable=SC2034  # read by lib.sh's launcher_up
IT_SETTLE=1200

fixture_scope_init || it_finish
launcher_up restricted || it_finish
logs="$(docker logs "$IT_CID" 2>&1)"

# ── 1. The reconcile ran to its end ────────────────────────────────────────────
if grep -qF '[android-sdk-reconcile] downloading the command-line tools' <<<"$logs" \
   && grep -qF '[android-sdk-reconcile] command-line tools 24.0 installed' <<<"$logs" \
   && grep -qF '[android-sdk-reconcile] done.' <<<"$logs" && ! grep -q '^\[android-sdk-reconcile\] FAILED:' <<<"$logs"; then
  pass "the first start bootstrapped the SDK through the restricted firewall, with no FAILED: line"
else
  fail "the reconcile did not finish cleanly:"
  grep -E 'android-sdk-reconcile|NOTE:' <<<"$logs" | tail -n 15 | sed 's/^/     /'
fi

# ── 2. ANDROID_HOME, and no ANDROID_SDK_ROOT ──────────────────────────────────
env_seen="$(agent_exec "$IT_CID" 'printf "%s|%s|%s" "${ANDROID_HOME:-}" "$HOME/Android/Sdk" "${ANDROID_SDK_ROOT-unset}"' 2>&1)"
IFS='|' read -r ah want root <<<"$env_seen"
[[ -n "$ah" && "$ah" == "$want" && "$root" == unset ]] \
  && pass "ANDROID_HOME is \$HOME/Android/Sdk and ANDROID_SDK_ROOT is not set" \
  || fail "ANDROID_HOME/ANDROID_SDK_ROOT: got '$env_seen'"

# ── 3. sdkmanager and adb in a non-login shell ────────────────────────────────
rev="$(agent_exec "$IT_CID" 'sed -n "s/^Pkg\.Revision=//p" "$ANDROID_HOME/cmdline-tools/latest/source.properties"' 2>&1)"
[[ "$rev" == "24.0" ]] && pass "the installed command-line tools are the pinned 24.0" || fail "command-line tools revision: '$rev'"
listed="$(agent_exec "$IT_CID" 'sdkmanager --list_installed 2>/dev/null' 2>&1)"
grep -q 'platform-tools' <<<"$listed" && pass "sdkmanager --list_installed runs in a non-login shell and lists platform-tools" \
  || fail "sdkmanager --list_installed in a non-login shell: $(tail -n 3 <<<"$listed" | tr '\n' ' ')"
where="$(agent_exec "$IT_CID" 'command -v android' 2>&1)"
[[ "$where" == /usr/local/bin/android ]] && pass "android (the Android CLI) resolves in a non-login shell" || fail "command -v android: '$where'"
adbv="$(agent_exec "$IT_CID" 'adb version 2>&1 | head -n 1' 2>&1)"
[[ "$adbv" == "Android Debug Bridge version"* ]] && pass "adb runs in a non-login shell ($adbv)" \
  || fail "adb version in a non-login shell: '$adbv'"

# ── 4. The licence ────────────────────────────────────────────────────────────
agent_exec "$IT_CID" 'test -s "$ANDROID_HOME/licenses/android-sdk-license"' \
  && pass "the SDK licence is accepted in the group's volume" || fail "no licences/android-sdk-license in the volume"

# ── 5. A second start reuses the volume ───────────────────────────────────────
first="$IT_CID"
docker rm -f "$first" >/dev/null 2>&1 || true
launcher_up restricted || it_finish
logs2="$(docker logs "$IT_CID" 2>&1)"
listed2="$(agent_exec "$IT_CID" 'sdkmanager --list_installed 2>/dev/null' 2>&1)"
if ! grep -qF 'downloading the command-line tools' <<<"$logs2" && grep -qF '[android-sdk-reconcile] done.' <<<"$logs2" && grep -q 'platform-tools' <<<"$listed2"; then
  pass "a second container of the group downloads nothing and its sdkmanager still lists platform-tools"
else
  fail "the second start (sdkmanager --list_installed: $(tail -n 2 <<<"$listed2" | tr '\n' ' ')):"
  grep -E 'android-sdk-reconcile' <<<"$logs2" | tail -n 10 | sed 's/^/     /'
fi

it_finish
