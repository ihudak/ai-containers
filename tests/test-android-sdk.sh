#!/usr/bin/env bash
# Unit tests for the `android-sdk`, `android-sdk-packages` and `expo`
# sandbox.conf keys.
#
# android-sdk buys an Android SDK installed at container start into a per-group
# Docker volume (the rvm pattern): build.sh validates the keys and warns on a
# non-x86-64 host; sandbox.sh mounts the volume at ~/Android/Sdk and sets
# ANDROID_HOME; android-sdk-reconcile.sh (tests/test-android-sdk-reconcile.sh)
# installs into it. expo is an allowlist-only key.
#
# WHAT THIS FILE CANNOT COVER, and what does: these are wiring and logic
# assertions. That a real container bootstraps the SDK, that sdkmanager and adb
# resolve in a non-login shell and that a second start reuses the volume is
# integration case 830-android-sdk-bootstraps (`android` variant), demonstrated
# failing by its mutations.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
TMP_ROOT="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Confined to the owning process (tests/test-exit-trap-ownership.sh).
TRAP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TRAP_OWNER" ]] && rm -rf "$TMP_ROOT"' EXIT

# build.sh's sourced guard (tests/lib-build-guard.sh says why).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$REPO_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

JDK='openjdk=17.0.21.1+2'

# ── Part B: validate_config ────────────────────────────────────────────────────
VC_TMP="$(mktemp -d "$TMP_ROOT/vc.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp\n'; exit 1; }
: > "$VC_TMP/ndkx"   # validate_config runs here: what `ndk*` would match, were the list glob-expanded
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
  [[ "$VC_RC" -ne 0 && "$VC_OUT" == *"$2"* ]] \
    && pass "validate_config refuses '${1//$'\n'/ }', saying: $2" \
    || fail "validate_config refuses '${1//$'\n'/ }' with '$2' (rc=$VC_RC, out='$VC_OUT')"
}
check_good 'android-sdk=OFF'
check_good "$JDK"$'\nandroid-sdk=ON'
check_good $'graalvm-ce=21.0.2\nandroid-sdk=ON'
check_good "$JDK"$'\nandroid-sdk=ON\nandroid-sdk-packages=ndk;27.1.12297006, platforms;android-36,'
check_good 'expo=ON'
check_good 'expo=OFF'
check_good $'android-sdk=OFF\nandroid-sdk-packages=OFF'
check_bad 'android-sdk=ON'                 'android-sdk=ON needs a JDK'
check_bad 'android-sdk=ON'                 'openjdk=17.0.<n>'
check_bad "$JDK"$'\nandroid-sdk=1'         'android-sdk takes ON or OFF'
check_bad 'expo=yes'                       'expo takes ON or OFF'
check_bad 'android-sdk=on'                 'capitals'
check_bad $'android-sdk=OFF\nandroid-sdk-packages=platform-tools' 'android-sdk-packages is set but android-sdk is off'
check_bad "$JDK"$'\nandroid-sdk=ON\nandroid-sdk-packages=ndk 27' 'android-sdk-packages entry "ndk 27" is not an sdkmanager package path'
# Never glob-expanded (the PHP lesson): refused as written, not as the file it matches.
check_bad "$JDK"$'\nandroid-sdk=ON\nandroid-sdk-packages=ndk*'   'android-sdk-packages entry "ndk*" is not an sdkmanager package path'
check_bad "$JDK"$'\nandroid-sdk=ON\nandroid-sdk-packages=$(id)'  'android-sdk-packages entry "$(id)" is not an sdkmanager package path'

# ── Part A: architecture (spec D15) ────────────────────────────────────────────
arch_case() {  # $1 = AI_CONTAINERS_ARCH, $2 = warn|quiet
  local out rc
  printf '# schema-version: 4\n%s\nandroid-sdk=ON\n' "$JDK" > "$VC_TMP/sandbox.conf"
  out="$(cd "$VC_TMP" && AI_CONTAINERS_ARCH="$1" SANDBOX_CONF="$VC_TMP/sandbox.conf" bash -c "source '$REPO_DIR/build.sh'; warn_android_sdk_arch" 2>&1)"; rc=$?
  if [[ "$2" == warn ]]; then
    [[ "$rc" -eq 0 && "$out" == *WARNING:* && "$out" == *"$1"* ]] \
      && pass "build.sh warns, and goes on, for android-sdk=ON on $1" || fail "arm64 warning on $1 (rc=$rc, out='$out')"
  else
    [[ "$rc" -eq 0 && -z "$out" ]] && pass "build.sh says nothing about the architecture on $1" || fail "no warning on $1 (rc=$rc, out='$out')"
  fi
}
arch_case aarch64 warn
arch_case arm64 warn
arch_case x86_64 quiet
arch_case amd64 quiet

# ── Part V: the group's volume (spec D2) ───────────────────────────────────────
VOLS="$TMP_ROOT/volumes"; FBIN="$TMP_ROOT/vbin"; mkdir -p "$VOLS" "$FBIN"
cat > "$FBIN/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$REPO_DIR/tests/lib-fake-docker-volume.sh" "$VOLS" "\$@"
exit 1
DOCKER
chmod +x "$FBIN/docker"
sc() {  # $1 = shell snippet run with sandbox-common.sh sourced and the fake docker; sets SC_RC, SC_OUT
  SC_OUT="$(PATH="$FBIN:$PATH" HOME="$TMP_ROOT/vhome" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; eval "$2"' _ "$REPO_DIR" "$1" 2>&1)"
  SC_RC=$?
}
label_of() { sed -n "s/^$2=//p" "$VOLS/$1/labels" 2>/dev/null; }
sc 'android_sdk_volume_name g1'
[[ "$SC_OUT" == ai-containers-android-sdk-g1 ]] && pass "V the volume is ai-containers-android-sdk-<group>" || fail "V name (got: $SC_OUT)"
sc 'REPO_VOLUME_PREFIX=it-x; repo_volume_prefix=it-x; android_sdk_volume_name g1'
[[ "$SC_OUT" == it-x-android-sdk-g1 ]] && pass "V and <REPO_VOLUME_PREFIX>-android-sdk-<group> under a prefix" || fail "V prefixed name (got: $SC_OUT)"
sc 'android_sdk_volume_ensure g1 v m && printf "%s|%s" "$v" "$m"'
[[ "$SC_RC" -eq 0 && "$SC_OUT" == "ai-containers-android-sdk-g1|1" && "$(label_of ai-containers-android-sdk-g1 ai-containers.android-sdk-group)" == g1 ]] \
  && pass "V ensure creates it, labelled with its group" || fail "V create (rc=$SC_RC, out=$SC_OUT)"
sc 'android_sdk_volume_ensure g1 v m && printf "%s|%s" "$v" "$m"'
[[ "$SC_RC" -eq 0 && "$SC_OUT" == "ai-containers-android-sdk-g1|0" ]] && pass "V a second ensure finds it and makes nothing" || fail "V idempotent (rc=$SC_RC, out=$SC_OUT)"
mkdir -p "$VOLS/ai-containers-android-sdk-g2"; printf 'ai-containers.android-sdk-group=other\n' > "$VOLS/ai-containers-android-sdk-g2/labels"
sc 'android_sdk_volume_ensure g2 v'
[[ "$SC_RC" -ne 0 && "$SC_OUT" == *'belongs to group "other"'* ]] && pass "V another group's volume of that name is refused" || fail "V foreign (rc=$SC_RC, out=$SC_OUT)"
mkdir -p "$VOLS/ai-containers-android-sdk-g3"; : > "$VOLS/ai-containers-android-sdk-g3/labels"
sc 'android_sdk_volume_ensure g3 v'
[[ "$SC_RC" -ne 0 && "$SC_OUT" == *'is not an Android SDK volume of group "g3": it has no Android SDK volume label'* ]] \
  && pass "V an unlabelled volume of that name is refused, in plain words" || fail "V unlabelled (rc=$SC_RC, out=$SC_OUT)"
mkdir -p "$VOLS/ai-containers-android-sdk-g4"; printf 'ai-containers.rvm-group=g4\n' > "$VOLS/ai-containers-android-sdk-g4/labels"
sc 'android_sdk_volume_ensure g4 v'
[[ "$SC_RC" -ne 0 ]] && pass "V a Ruby-labelled volume of that name is refused" || fail "V rvm-labelled (rc=$SC_RC, out=$SC_OUT)"
mkdir -p "$VOLS/ai-containers-rvm-g5"; printf 'ai-containers.android-sdk-group=g5\n' > "$VOLS/ai-containers-rvm-g5/labels"
sc 'rvm_volume_ensure g5 "$HOME/g5" img'
[[ "$SC_RC" -ne 0 && "$SC_OUT" == *'is an Android SDK volume of group "g5"'* ]] \
  && pass "V rvm_volume_ensure refuses an Android-SDK-labelled volume" || fail "V rvm refuses android (rc=$SC_RC, out=$SC_OUT)"

# ── Part F: the shipped defaults ───────────────────────────────────────────────
for kv in 'android-sdk=OFF' 'android-sdk-packages=' 'expo=OFF'; do
  grep -qx "$kv" "$REPO_DIR/sandbox.conf" && pass "sandbox.conf ships $kv" || fail "sandbox.conf ships $kv"
done
grep -qF "accepts Google's Android SDK licence terms" "$REPO_DIR/sandbox.conf" \
  && pass "sandbox.conf says turning android-sdk on accepts Google's licence" || fail "sandbox.conf licence sentence"
grep -qF 'x86-64' "$REPO_DIR/sandbox.conf" && pass "sandbox.conf says x86-64 hosts only" || fail "sandbox.conf x86-64"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
