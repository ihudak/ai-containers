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
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=portability.sh
source "$TESTS_HERE/portability.sh"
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
# BLD-13: the architecture judged is the docker daemon's, which the image runs
# on, not the launching shell's `uname -m`: on Apple silicon a bash under Rosetta
# says x86_64 while Docker Desktop's VM and its images are arm64. A fake docker
# answers `version` with $1 (or fails, for an empty $1) and a fake uname says $2.
ABIN="$TMP_ROOT/abin"; mkdir -p "$ABIN"
cat > "$ABIN/docker" <<'DOCKER'
#!/usr/bin/env bash
[[ "$1 ${2-} ${3-}" == "version --format {{.Server.Arch}}" && -n "${FAKE_SERVER_ARCH:-}" ]] && { printf '%s\n' "$FAKE_SERVER_ARCH"; exit 0; }
exit 1
DOCKER
printf '#!/bin/sh\n[ "$1" = -m ] && { printf "%%s\\n" "$FAKE_UNAME_M"; exit 0; }\nexit 1\n' > "$ABIN/uname"
chmod +x "$ABIN/docker" "$ABIN/uname"
daemon_case() {  # $1 = the daemon's arch ('' = docker does not answer), $2 = uname -m, $3 = warn|quiet, $4 = the arch named
  local out rc
  printf '# schema-version: 4\n%s\nandroid-sdk=ON\n' "$JDK" > "$VC_TMP/sandbox.conf"
  out="$(cd "$VC_TMP" && env -u AI_CONTAINERS_ARCH PATH="$ABIN:$PATH" FAKE_SERVER_ARCH="$1" FAKE_UNAME_M="$2" \
    SANDBOX_CONF="$VC_TMP/sandbox.conf" bash -c "source '$REPO_DIR/build.sh'; warn_android_sdk_arch" 2>&1)"; rc=$?
  if [[ "$3" == warn ]]; then
    [[ "$rc" -eq 0 && "$out" == *WARNING:*"$4"* ]] && pass "BLD-13 build.sh warns for daemon '${1:-none}', uname $2, naming $4" \
      || fail "BLD-13 daemon '${1:-none}', uname $2 (rc=$rc, out='$out')"
  else
    [[ "$rc" -eq 0 && -z "$out" ]] && pass "BLD-13 build.sh is quiet for daemon '${1:-none}', uname $2" \
      || fail "BLD-13 daemon '${1:-none}', uname $2: expected no warning (rc=$rc, out='$out')"
  fi
}
daemon_case arm64 x86_64 warn arm64      # Rosetta's bash, Apple silicon's daemon
daemon_case amd64 aarch64 quiet          # an arm64 client of an x86-64 daemon
daemon_case '' aarch64 warn aarch64      # docker does not answer: the shell's
daemon_case 'arm64 x' x86_64 quiet       # not an architecture name: the shell's

# ── Part V: the group's volume (spec D2) ───────────────────────────────────────
VOLS="$TMP_ROOT/volumes"; FBIN="$TMP_ROOT/vbin"; mkdir -p "$VOLS" "$FBIN"
cat > "$FBIN/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$VOLS" "\$@"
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

# ── Part C: sandbox.sh mounts the volume and sets ANDROID_HOME ─────────────────
sb_run() {  # $1 = sandbox.conf body, $2 = container.env body ('' = none), $3… = VAR=value for the launch → argv file path
  local d conf="$1" cenv="${2:-}"; shift 2 || shift $#
  d="$(mktemp -d "$TMP_ROOT/sb.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp\n' >&2; return 1; }
  mkdir -p "$d/home" "$d/bin" "$d/app" "$d/launch"
  printf '# schema-version: 4\n%s\n' "$conf" > "$d/sandbox.conf"
  [[ -n "$cenv" ]] && printf '%s\n' "$cenv" > "$d/container.env"
  cat > "$d/bin/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$d/volumes" "\$@"
if [[ "\$1" == "run" ]]; then shift; printf '%s\n' "\$@" > "$d/argv"; exit 0; fi
[[ "\$1" == version && -n "\${FAKE_SERVER_ARCH:-}" ]] && { printf '%s\n' "\$FAKE_SERVER_ARCH"; exit 0; }
exit 1
DOCKER
  chmod +x "$d/bin/docker"
  ( HOME="$(p_realdir "$d/home")"; export HOME
    export PATH="$d/bin:$PATH" SANDBOX_CONF="$d/sandbox.conf" AI_CONTAINER_GROUP_INIT=clean SANDBOX_USER=dev
    unset SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS \
          AI_CONTAINER_GROUP CONTAINER_SHM_SIZE SANDBOX_ENV_FILE IMAGE_NAME CONTAINER_NAME \
          CONTAINER_CPUS CONTAINER_MEMORY CONTAINER_MEMORY_RESERVATION CONTAINER_MEMORY_SWAP \
          GITHUB_PERSONAL_ACCESS_TOKEN ANDROID_HOME ANDROID_SDK_ROOT AI_ANDROID_SDK_PACKAGES AI_CONTAINERS_ARCH
    [[ -n "$cenv" ]] && export SANDBOX_ENV_FILE="$d/container.env"
    for kv in "$@"; do export "${kv?}"; done
    cd "$d/launch" && bash "$REPO_DIR/sandbox.sh" restricted "$d/app" ) >"$d/out" 2>&1 </dev/null
  printf '%s' "$d/argv"
}
# What the launcher adds for the SDK, and nothing else: run-all.sh's temp paths
# contain this file's name, so a bare grep for "android" would match them.
sdk_bits() { grep -E '^(ANDROID_HOME|ANDROID_SDK_ROOT|AI_ANDROID_SDK_PACKAGES)=|:/home/dev/Android/Sdk$' "$1"; }
reached() { [[ -s "$1" ]] || { fail "$2: sandbox.sh never reached docker run — nothing was verified ($(tail -3 "${1%/argv}/out" | tr '\n' ' '))"; return 1; }; }
ON="$JDK"$'\nandroid-sdk=ON'
argv="$(sb_run "$ON" '' AI_CONTAINERS_ARCH=x86_64)"
if reached "$argv" "C ON"; then
  grep -qx 'ai-containers-android-sdk-default:/home/dev/Android/Sdk' "$argv" \
    && grep -qx 'ANDROID_HOME=/home/dev/Android/Sdk' "$argv" && grep -qx 'AI_ANDROID_SDK_PACKAGES=' "$argv" \
    && ! grep -q '^ANDROID_SDK_ROOT=' "$argv" \
    && pass "C android-sdk=ON mounts the group's volume at ~/Android/Sdk and sets ANDROID_HOME, never ANDROID_SDK_ROOT" \
    || fail "C ON (argv: $(sdk_bits "$argv" | tr '\n' ' '))"
fi
argv="$(sb_run "$ON"$'\nandroid-sdk-packages=ndk;27.1.12297006, platforms;android-36' '' AI_CONTAINERS_ARCH=amd64)"
if reached "$argv" "C packages"; then
  grep -qx 'AI_ANDROID_SDK_PACKAGES=ndk;27.1.12297006 platforms;android-36' "$argv" \
    && pass "C android-sdk-packages reach the container space-separated, trimmed" \
    || fail "C packages (argv: $(grep -E '^AI_ANDROID' "$argv"))"
fi
argv="$(sb_run "$JDK"$'\nandroid-sdk=OFF' '' AI_CONTAINERS_ARCH=x86_64)"
if reached "$argv" "C OFF"; then
  [[ -z "$(sdk_bits "$argv")" ]] && pass "C android-sdk=OFF: no volume, no ANDROID_HOME, no packages (Review Focus 4)" \
    || fail "C OFF (argv: $(sdk_bits "$argv" | tr '\n' ' '))"
fi
argv="$(sb_run "$ON" '' AI_CONTAINERS_ARCH=aarch64)"
if reached "$argv" "C aarch64"; then
  [[ -z "$(sdk_bits "$argv")" ]] \
    && [[ "$(grep -c 'WARNING: android-sdk=ON' "${argv%/argv}/out")" == 1 ]] && grep -q 'aarch64' "${argv%/argv}/out" \
    && pass "C on aarch64 the launch warns once, naming the architecture, and starts without the SDK" \
    || fail "C aarch64 (argv: $(sdk_bits "$argv" | tr '\n' ' '); out: $(grep -i android "${argv%/argv}/out" | tr '\n' ' '))"
fi
# BLD-13 at launch: the daemon says arm64, the shell x86_64 (this runner's): no SDK.
argv="$(sb_run "$ON" '' FAKE_SERVER_ARCH=arm64)"
if reached "$argv" "C daemon arm64"; then
  [[ -z "$(sdk_bits "$argv")" ]] && grep -q 'WARNING: android-sdk=ON.*arm64' "${argv%/argv}/out" \
    && pass "BLD-13 the launch judges the daemon's arm64, not the shell's uname: no SDK, one WARNING naming it" \
    || fail "BLD-13 launch with an arm64 daemon (argv: $(sdk_bits "$argv" | tr '\n' ' '); out: $(grep -i android "${argv%/argv}/out" | tr '\n' ' '))"
fi
mem_case() {  # $1 = CONTAINER_MEMORY ('' = unset), $2 = note|none
  local argv
  if [[ -n "$1" ]]; then argv="$(sb_run "$ON" '' AI_CONTAINERS_ARCH=x86_64 CONTAINER_MEMORY="$1")"
  else argv="$(sb_run "$ON" '' AI_CONTAINERS_ARCH=x86_64)"; fi
  reached "$argv" "C memory ${1:-default}" || return 0
  if [[ "$2" == note ]]; then
    grep -qF 'NOTE: android-sdk=ON with a memory limit under 16 GB' "${argv%/argv}/out" \
      && pass "C memory ${1:-default}: the launch notes a React Native build was OOM-killed at 8 GB and built at 16 GB" || fail "C memory ${1:-default}: no NOTE"
  else
    ! grep -qF 'NOTE: android-sdk=ON with a memory limit' "${argv%/argv}/out" \
      && pass "C memory ${1:-default}: no note" || fail "C memory ${1:-default}: an unexpected NOTE"
  fi
}
mem_case '' note
mem_case 4g note
mem_case 8g note
mem_case 12g note
mem_case 16g none
mem_case -1 none
argv="$(sb_run "$ON" '' AI_CONTAINERS_ARCH=x86_64 CONTAINER_MEMORY=lots)"
[[ -s "$argv" ]] && pass "C an unparseable CONTAINER_MEMORY does not stop the launch over the SDK note" \
  || fail "C CONTAINER_MEMORY=lots never reached docker run ($(tail -3 "${argv%/argv}/out" | tr '\n' ' '))"
argv="$(sb_run "$ON" 'ANDROID_HOME=/elsewhere' AI_CONTAINERS_ARCH=x86_64)"
if reached "$argv" "C container.env"; then
  grep -qF 'the launcher sets ANDROID_HOME itself' "${argv%/argv}/out" && [[ "$(grep -c '^ANDROID_HOME=' "$argv")" == 1 ]] \
    && grep -qx 'ANDROID_HOME=/home/dev/Android/Sdk' "$argv" \
    && pass "C a project's ANDROID_HOME in container.env is refused; the launcher's is the one passed" \
    || fail "C container.env ANDROID_HOME (out: $(grep -i android "${argv%/argv}/out" | tr '\n' ' '))"
fi

# ── Part F: the shipped defaults ───────────────────────────────────────────────
for kv in 'android-sdk=OFF' 'android-sdk-packages=' 'expo=OFF'; do
  grep -qx "$kv" "$REPO_DIR/sandbox.conf" && pass "sandbox.conf ships $kv" || fail "sandbox.conf ships $kv"
done
grep -qF "accepts Google's Android SDK licence terms" "$REPO_DIR/sandbox.conf" \
  && pass "sandbox.conf says turning android-sdk on accepts Google's licence" || fail "sandbox.conf licence sentence"
grep -qF 'x86-64' "$REPO_DIR/sandbox.conf" && pass "sandbox.conf says x86-64 hosts only" || fail "sandbox.conf x86-64"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
