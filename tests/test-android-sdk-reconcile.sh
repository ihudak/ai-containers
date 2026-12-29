#!/usr/bin/env bash
# Drives android-sdk-reconcile.sh against STUBBED curl, unzip, flock and
# sdkmanager. No case reaches the network or needs real zip tools: the fake
# curl copies a fixed file (whose SHA-256 the script copy under test is given),
# and the fake unzip lays out a prepared tree.
#
# What the script must do (spec D4-D8; the plan's Task 5): the rvm reconcile's
# lock rules; command-line tools at the pinned revision, verified by SHA-256,
# swapped in only once whole (never a half-unpacked `latest`), replaced when
# older than the pin and never when newer; licences; platform-tools and
# AI_ANDROID_SDK_PACKAGES, each failure a FAILED: line; every exit 0.
#
# WHAT THIS FILE CANNOT COVER: the real Google download, unzip and sdkmanager.
# Integration case 830-android-sdk-bootstraps runs them in a real container.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TRAP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TRAP_OWNER" ]] && { pkill -f "android-sdk-reconcile-test-sleeper" 2>/dev/null; rm -rf "$TMP"; }' EXIT
SCRIPT="$REPO_DIR/android-sdk-reconcile.sh"
REAL_MV="$(command -v mv)"

PIN_URL='https://dl.google.com/android/repository/commandlinetools-linux-17093898_latest.zip'
PIN_SHA='c71a5ad028f8cd0ed744b0876beb0007f93d082a7ba3e215685bb2b6420da9d3'

# shellcheck source=lib-path-isolation.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-path-isolation.sh"
SANDBOX_PATH="$(path_without_tool sdkmanager "$TMP")"
nonet="$TMP/nonet"; mkdir -p "$nonet"
printf '#!/usr/bin/env bash\necho "curl reached: $*" >> "%s/nonet.log"\nexit 7\n' "$TMP" > "$nonet/curl"; chmod +x "$nonet/curl"
SANDBOX_PATH="$nonet:$SANDBOX_PATH"
unset ANDROID_HOME ANDROID_SDK_ROOT AI_ANDROID_SDK_PACKAGES AI_CONTAINERS_RECONCILE_LOCK_WAIT

[[ -f "$SCRIPT" ]] && bash -n "$SCRIPT" && pass "android-sdk-reconcile.sh exists and parses" || fail "android-sdk-reconcile.sh exists and parses"

# ── Fixtures ──────────────────────────────────────────────────────────────────
FAKE_ZIP="$TMP/tools.zip"; printf 'not really a zip, 2026-12-11\n' > "$FAKE_ZIP"
FAKE_SHA="$(sha256sum "$FAKE_ZIP" | cut -d' ' -f1)"
# The sdkmanager stub: logs its argv; --licenses writes the licence; --install
# <pkg> makes <pkg with ; as />/package.xml, unless STUB_FAIL_PKGS names it;
# STUB_BG=1 leaves a background sleeper behind (the fd-9 case).
mk_tree() {  # $1 = dir, $2 = revision, $3 = with|without sdkmanager
  mkdir -p "$1/cmdline-tools/bin"
  printf 'Pkg.Revision=%s\nPkg.Path=cmdline-tools;%s\n' "$2" "$2" > "$1/cmdline-tools/source.properties"
  [[ "$3" == with ]] || return 0
  cat > "$1/cmdline-tools/bin/sdkmanager" <<'SDKM'
#!/usr/bin/env bash
root=""; lic=0; pkgs=()
for a in "$@"; do
  case "$a" in --sdk_root=*) root="${a#--sdk_root=}" ;; --licenses) lic=1 ;; --install) ;; --*) ;; *) pkgs+=("$a") ;; esac
done
printf 'sdkmanager %s\n' "$*" >> "$CALLS"
[[ "${STUB_BG:-0}" == 1 ]] && { ( exec -a android-sdk-reconcile-test-sleeper sleep 30 ) & }
# STUB_CLI=android: cmdline-tools 24.0's sdkmanager, a wrapper of the "Android
# CLI", for which --licenses is a no-op (measured 2026-12-11). Both generations
# write the licence while installing a package with `yes` on stdin, unless
# STUB_INSTALL_NO_LICENSE=1.
if (( lic )); then
  head -c 64 >/dev/null
  [[ "${STUB_CLI:-}" == android ]] && { echo 'Warning: The --licenses option is no longer needed.'; exit 0; }
  mkdir -p "$root/licenses"; printf 'x\n' > "$root/licenses/android-sdk-license"; exit 0
fi
for p in "${pkgs[@]}"; do
  case " ${STUB_FAIL_PKGS:-} " in *" $p "*) echo "Failed to find package $p" >&2; exit 1 ;; esac
  case " ${STUB_SILENT_PKGS:-} " in *" $p "*) continue ;; esac   # exits 0, installs nothing
  mkdir -p "$root/${p//;//}"; : > "$root/${p//;//}/package.xml"
  [[ "${STUB_INSTALL_NO_LICENSE:-0}" == 1 ]] || { mkdir -p "$root/licenses"; printf 'x\n' > "$root/licenses/android-sdk-license"; }
done
exit 0
SDKM
  chmod +x "$1/cmdline-tools/bin/sdkmanager"
}
mk_tree "$TMP/tree24" 24.0 with
mk_tree "$TMP/tree-nosdk" 24.0 without
# The script under test, with the pinned SHA-256 rewritten to the fake zip's.
TESTED="$TMP/android-sdk-reconcile.sh"
if [[ -f "$SCRIPT" ]]; then
  sed "s/^readonly CMDLINE_TOOLS_SHA256=.*/readonly CMDLINE_TOOLS_SHA256=$FAKE_SHA/" "$SCRIPT" > "$TESTED"
  grep -qx "readonly CMDLINE_TOOLS_SHA256=$FAKE_SHA" "$TESTED" || fail "SCAFFOLD: the pin line was not rewritten — the cases below would test the wrong checksum"
fi

# run_case <home-setup: empty|rev:<x.y>> [VAR=value…] → sets OUT, RC, CALLS (file), H (the ANDROID_HOME)
run_case() {
  local setup="$1"; shift
  local d; d="$(mktemp -d "$TMP/case.XXXXXX")"
  H="$d/sdk"; CALLS="$d/calls"; : > "$CALLS"; mkdir -p "$H" "$d/bin" "$d/cwd"
  : > "$d/cwd/ndkx"   # the script runs here: what `ndk*` would match, were the list glob-expanded
  if [[ "$setup" == interrupted ]]; then
    # An earlier start killed mid-download (a temp folder left) and between the
    # two renames (latest.old, no latest).
    mk_tree "$d/pre" 24.0 with
    mkdir -p "$H/cmdline-tools" "$H/.cmdline-tools.AbC123/x"; : > "$H/.cmdline-tools.AbC123/x/junk"
    mv "$d/pre/cmdline-tools" "$H/cmdline-tools/latest.old"
  elif [[ "$setup" == rev:* ]]; then
    mk_tree "$d/pre" "${setup#rev:}" with
    mkdir -p "$H/cmdline-tools"; mv "$d/pre/cmdline-tools" "$H/cmdline-tools/latest"
    : > "$H/cmdline-tools/latest/old-marker"
  fi
  cat > "$d/bin/curl" <<CURL
#!/usr/bin/env bash
out=""; url=""; while (( \$# )); do case "\$1" in -o) out="\$2"; shift ;; -*) ;; *) url="\$1" ;; esac; shift; done
printf 'curl %s\n' "\$url" >> "$CALLS"
[[ "\${STUB_CURL_RC:-0}" == 0 ]] || exit "\$STUB_CURL_RC"
cp "$FAKE_ZIP" "\$out"
CURL
  cat > "$d/bin/unzip" <<UNZIP
#!/usr/bin/env bash
dest=""; while (( \$# )); do [[ "\$1" == -d ]] && { dest="\$2"; shift; }; shift; done
printf 'unzip\n' >> "$CALLS"
[[ "\${STUB_UNZIP_RC:-0}" == 0 ]] || exit "\$STUB_UNZIP_RC"
mkdir -p "\$dest" && cp -a "\${STUB_TREE:-$TMP/tree24}/." "\$dest/"
UNZIP
  # mv: the real one, unless STUB_MV_FAIL=1 and it is the swap of the new tools
  # into place (the source is the unpacked .../x/cmdline-tools).
  printf '#!/usr/bin/env bash\nif [[ "${STUB_MV_FAIL:-0}" == 1 && "$1" == */x/cmdline-tools ]]; then echo "mv: stub refused" >&2; exit 1; fi\nexec %q "$@"\n' "$REAL_MV" > "$d/bin/mv"
  if [[ "${REAL_FLOCK:-0}" != 1 ]]; then
    printf '#!/usr/bin/env bash\ncase " $* " in *" -n "*) [[ "${FLOCK_BUSY:-0}" == 1 ]] && exit 75 ;; *" -w "*) [[ "${FLOCK_HELD:-0}" == 1 ]] && exit 75 ;; esac; exit 0\n' > "$d/bin/flock"
  fi
  chmod +x "$d/bin/"*
  [[ -z "${PRE_HOOK:-}" ]] || eval "$PRE_HOOK"   # the case's own setup, with $d and $H
  # SIGPIPE ignored, as GitHub's runners start every step: `yes` feeding
  # sdkmanager then fails its write when sdkmanager exits, instead of dying, and
  # says so on stderr — after "done." as often as not (CI on #453, measured).
  OUT="$(cd "$d/cwd" && trap '' PIPE && env PATH="$d/bin:$SANDBOX_PATH" HOME="$d" ANDROID_HOME="$H" CALLS="$CALLS" "$@" timeout 60 bash "${SCRIPT_UNDER_TEST:-$TESTED}" 2>&1)"; RC=$?
  : "${PRE_HOOK:=}"
}
downloads() { grep -c '^curl ' "$CALLS"; }
rev_now() { sed -n 's/^Pkg\.Revision=//p' "$H/cmdline-tools/latest/source.properties" 2>/dev/null; }
no_temp() { ! compgen -G "$H/.cmdline-tools.*" >/dev/null && [[ ! -e "$H/cmdline-tools/latest.old" ]]; }

# ── Bootstrap and reuse ───────────────────────────────────────────────────────
run_case empty
[[ "$RC" -eq 0 && "$(downloads)" == 1 ]] && grep -qx "curl $PIN_URL" "$CALLS" \
  && [[ -x "$H/cmdline-tools/latest/bin/sdkmanager" && -f "$H/licenses/android-sdk-license" && -f "$H/platform-tools/package.xml" ]] \
  && [[ "$(tail -1 <<<"$OUT")" == '[android-sdk-reconcile] done.' ]] && no_temp \
  && ! grep -q 'Broken pipe' <<<"$OUT" \
  && pass "an empty volume: one download from the pinned URL, tools in place, licences, platform-tools, done." \
  || fail "bootstrap (rc=$RC; calls: $(tr '\n' ' ' < "$CALLS"); out: $OUT)"
# A second start on the same volume: nothing downloaded or installed.
d_first="$H"; CALLS_FIRST="$CALLS"
: > "$CALLS_FIRST"
OUT="$(env PATH="$(dirname "$CALLS_FIRST")/bin:$SANDBOX_PATH" HOME="$(dirname "$d_first")" ANDROID_HOME="$d_first" CALLS="$CALLS_FIRST" timeout 60 bash "$TESTED" 2>&1)"; RC=$?
[[ "$RC" -eq 0 && ! -s "$CALLS_FIRST" && "$(tail -1 <<<"$OUT")" == '[android-sdk-reconcile] done.' ]] \
  && pass "a second start downloads and installs nothing" || fail "reuse (rc=$RC; calls: $(tr '\n' ' ' < "$CALLS_FIRST"); out: $OUT)"

# ── Licences with cmdline-tools 24.0 (the "Android CLI") ──────────────────────
run_case empty STUB_CLI=android
[[ "$RC" -eq 0 && -f "$H/licenses/android-sdk-license" && "$OUT" != *FAILED* && "$(tail -1 <<<"$OUT")" == '[android-sdk-reconcile] done.' ]] \
  && pass "with the Android CLI's sdkmanager (--licenses a no-op), the licence comes with the first install and nothing is FAILED" \
  || fail "Android CLI licences (rc=$RC; out: $OUT)"
run_case empty STUB_CLI=android STUB_INSTALL_NO_LICENSE=1
[[ "$RC" -eq 0 && "$OUT" == *'FAILED: the Android SDK licences were not accepted'* ]] \
  && pass "no licence after the installs and --licenses: one FAILED: line, rc 0" || fail "missing licence (rc=$RC; out: $OUT)"

# ── Packages ──────────────────────────────────────────────────────────────────
run_case empty 'AI_ANDROID_SDK_PACKAGES=ndk;27.1.12297006 cmake;3.22.1'
[[ "$RC" -eq 0 && -f "$H/ndk/27.1.12297006/package.xml" && -f "$H/cmake/3.22.1/package.xml" ]] \
  && pass "AI_ANDROID_SDK_PACKAGES are installed after platform-tools" || fail "packages (rc=$RC; out: $OUT)"
run_case empty 'AI_ANDROID_SDK_PACKAGES=ndk;27.1.12297006 cmake;3.22.1' 'STUB_FAIL_PKGS=cmake;3.22.1'
[[ "$RC" -eq 0 && "$OUT" == *'FAILED: cmake;3.22.1'* && -f "$H/ndk/27.1.12297006/package.xml" ]] \
  && pass "a package sdkmanager cannot install is one FAILED: line; the others still install; rc 0" \
  || fail "failing package (rc=$RC; out: $OUT)"
run_case empty 'AI_ANDROID_SDK_PACKAGES=ndk*'
[[ "$RC" -eq 0 ]] && grep -qx 'sdkmanager --sdk_root=.* --install ndk\*' "$CALLS" \
  && pass "a package entry is passed verbatim, never glob-expanded" || fail "package glob (calls: $(tr '\n' ' ' < "$CALLS"))"

# ── Upgrade, never downgrade (Review Focus 2) ─────────────────────────────────
run_case rev:23.0
[[ "$RC" -eq 0 && "$(downloads)" == 1 && "$(rev_now)" == 24.0 && ! -e "$H/cmdline-tools/latest/old-marker" ]] && no_temp \
  && pass "tools older than the pin (23.0) are replaced with the pinned 24.0" || fail "upgrade (rc=$RC; rev=$(rev_now); out: $OUT)"
run_case rev:25.0
[[ "$RC" -eq 0 && "$(downloads)" == 0 && "$(rev_now)" == 25.0 ]] \
  && pass "tools newer than the pin (25.0) are kept, not downgraded" || fail "no downgrade (rc=$RC; rev=$(rev_now); out: $OUT)"
# Versions, not strings: 9.0 < 24.0 < 100.0 (a string compare gets both wrong).
run_case rev:9.0
[[ "$RC" -eq 0 && "$(downloads)" == 1 && "$(rev_now)" == 24.0 ]] && pass "9.0 is older than 24.0: replaced" || fail "9.0 (rev=$(rev_now); out: $OUT)"
run_case rev:100.0
[[ "$RC" -eq 0 && "$(downloads)" == 0 && "$(rev_now)" == 100.0 ]] && pass "100.0 is newer than 24.0: kept" || fail "100.0 (rev=$(rev_now); out: $OUT)"
# The pinned revision in source.properties, but no sdkmanager (a copy cut short):
# reinstalled, not taken as current on source.properties alone.
PRE_HOOK='rm -f "$H/cmdline-tools/latest/bin/sdkmanager"' run_case rev:24.0
[[ "$RC" -eq 0 && "$(downloads)" == 1 && -x "$H/cmdline-tools/latest/bin/sdkmanager" && ! -e "$H/cmdline-tools/latest/old-marker" ]] && no_temp \
  && pass "tools at the pin with no sdkmanager are replaced" || fail "pin without sdkmanager (rc=$RC; out: $OUT)"

# ── Failures leave the volume as it was (Review Focus 1, 3) ───────────────────
SCRIPT_UNDER_TEST="$SCRIPT" run_case empty
[[ "$RC" -eq 0 && "$OUT" == *'FAILED: command-line tools'*'SHA-256'* && ! -e "$H/cmdline-tools/latest" ]] && no_temp \
  && [[ "$(grep -c 'FAILED:' <<<"$OUT")" == 1 ]] \
  && pass "a download that does not match the pinned SHA-256 is refused, by name; nothing is installed" \
  || fail "checksum mismatch (rc=$RC; out: $OUT)"
SCRIPT_UNDER_TEST="$SCRIPT" run_case rev:23.0
[[ "$RC" -eq 0 && "$(rev_now)" == 23.0 && -e "$H/cmdline-tools/latest/old-marker" ]] && no_temp \
  && pass "a checksum mismatch leaves the installed 23.0 exactly as it was" || fail "mismatch keeps 23.0 (rc=$RC; rev=$(rev_now); out: $OUT)"
run_case rev:23.0 STUB_CURL_RC=22
[[ "$RC" -eq 0 && "$OUT" == *'FAILED: command-line tools'*'download'* && "$(rev_now)" == 23.0 && -e "$H/cmdline-tools/latest/old-marker" ]] && no_temp \
  && pass "a failed download is a FAILED: line and leaves 23.0 in place" || fail "curl failure (rc=$RC; out: $OUT)"
run_case rev:23.0 STUB_UNZIP_RC=9
[[ "$RC" -eq 0 && "$OUT" == *'FAILED: command-line tools'* && "$(rev_now)" == 23.0 && -e "$H/cmdline-tools/latest/old-marker" ]] && no_temp \
  && pass "an archive that will not unpack leaves 23.0 in place" || fail "unzip failure (rc=$RC; out: $OUT)"
run_case rev:23.0 "STUB_TREE=$TMP/tree-nosdk"
[[ "$RC" -eq 0 && "$OUT" == *'FAILED: command-line tools'*'sdkmanager'* && "$(rev_now)" == 23.0 && -e "$H/cmdline-tools/latest/old-marker" ]] && no_temp \
  && pass "an archive without cmdline-tools/bin/sdkmanager is refused and leaves 23.0 in place" || fail "no sdkmanager in archive (rc=$RC; out: $OUT)"

# ── An interrupted earlier start ──────────────────────────────────────────────
# Killed mid-download, it left a temp folder (up to ~0.5 GB); killed between the
# two renames, it left latest.old and no latest. The next start, under the lock,
# removes the one and puts the other back.
run_case interrupted
[[ "$RC" -eq 0 && "$(downloads)" == 0 && ! -e "$H/.cmdline-tools.AbC123" && -x "$H/cmdline-tools/latest/bin/sdkmanager" && ! -e "$H/cmdline-tools/latest.old" ]] \
  && [[ "$OUT" == *'restored the command-line tools an interrupted start had set aside'* ]] \
  && pass "an interrupted start's temp folder is removed and its latest.old put back as latest, with no download" \
  || fail "interrupted start (rc=$RC; downloads=$(downloads); left: $(ls -a "$H" "$H/cmdline-tools" 2>&1 | tr '\n' ' '); out: $OUT)"

# ── The lock ──────────────────────────────────────────────────────────────────
run_case empty FLOCK_BUSY=1
[[ "$RC" -eq 0 && "$OUT" == *'another container in this group is installing the Android SDK'* && "$(downloads)" == 1 ]] \
  && pass "a busy lock is waited for, then the install proceeds" || fail "busy lock (rc=$RC; out: $OUT)"
run_case empty FLOCK_BUSY=1 FLOCK_HELD=1
[[ "$RC" -eq 0 && "$OUT" == *'still held after 1800s'* && "$(downloads)" == 0 ]] \
  && pass "a lock still held after the wait: no install, the shell opens (rc 0)" || fail "held lock (rc=$RC; out: $OUT)"
run_case empty FLOCK_BUSY=1 FLOCK_HELD=1 'AI_CONTAINERS_RECONCILE_LOCK_WAIT=7; x'
[[ "$OUT" == *'still held after 1800s'* ]] && pass "a malformed AI_CONTAINERS_RECONCILE_LOCK_WAIT falls back to 1800" || fail "lock wait fallback (out: $OUT)"
for kind in link fifo dir; do
  d="$(mktemp -d "$TMP/lk.XXXXXX")"; mkdir -p "$d/sdk"
  case "$kind" in
    link) ln -s "$d/elsewhere" "$d/sdk/.reconcile.lock" ;;
    fifo) mkfifo "$d/sdk/.reconcile.lock" ;;
    dir)  mkdir "$d/sdk/.reconcile.lock" ;;
  esac
  OUT="$(env PATH="$SANDBOX_PATH" HOME="$d" ANDROID_HOME="$d/sdk" timeout 20 bash "$TESTED" 2>&1)"; RC=$?
  [[ "$RC" -eq 0 && "$OUT" == *'is not a regular file'* && ! -e "$d/sdk/cmdline-tools" ]] \
    && pass "a lock path that is a $kind is refused with a NOTE; nothing installed; rc 0" || fail "lock $kind (rc=$RC; out: $OUT)"
done
# RT-19: the lock path is tested and then opened, and another container of the
# group can swap a FIFO in between: the write-only open then blocked for ever,
# and every later start of the group with it. No test can time that swap (ten
# starts against a swapping loop passed the old code), so a copy of the script
# with the path test taken out meets the FIFO at the open, as the swap leaves
# it: the start must still end, saying why it went on without the lock.
rt19="$(mktemp -d "$TMP/rt19.XXXXXX")"
pre='if [[ -L "$lock" || ( -e "$lock" && ! -f "$lock" ) ]]; then'
src="$(cat "$TESTED")"
if [[ "$src" != *"$pre"* ]]; then
  fail "SCAFFOLD: $TESTED has no lock path test to take out"
else
  printf '%s\n' "${src/"$pre"/if false; then}" > "$rt19/script.sh"
  mkdir -p "$rt19/sdk"; mkfifo "$rt19/sdk/.reconcile.lock"
  env PATH="$SANDBOX_PATH" HOME="$rt19" ANDROID_HOME="$rt19/sdk" timeout 10 bash "$rt19/script.sh" >"$rt19/out.log" 2>&1
  rc19=$?
  [[ "$rc19" -eq 0 ]] && grep -q 'is not a regular file; starting without installing the Android SDK' "$rt19/out.log" \
    && pass "RT-19 a FIFO swapped in after the path test does not hold the start" \
    || fail "RT-19 a FIFO met at the open: rc=$rc19 (124: it hung), out: $(tr '\n' ' ' < "$rt19/out.log" | cut -c1-300)"
fi
:

# Real util-linux flock: a held lock with a short wait, and fd 9 never inherited.
probe="$(mktemp "$TMP/probe.XXXXXX")"
if flock -E 75 -n "$probe" true 2>/dev/null; then
  run_case empty REAL_FLOCK=1 STUB_BG=1
  if [[ "$RC" -eq 0 && -x "$H/cmdline-tools/latest/bin/sdkmanager" ]] && flock -n "$H/.reconcile.lock" true; then
    pass "a process sdkmanager leaves running does not hold the group's lock (fd 9 closed for children)"
  else
    fail "fd 9 inherited: the lock is still held after the script (rc=$RC; out: $OUT)"
  fi
  pkill -f android-sdk-reconcile-test-sleeper 2>/dev/null
  d="$(mktemp -d "$TMP/held.XXXXXX")"; mkdir -p "$d/sdk"; : > "$d/sdk/.reconcile.lock"
  ( exec 8>>"$d/sdk/.reconcile.lock"; flock 8; sleep 20 ) & holder=$!
  sleep 0.5
  OUT="$(env PATH="$SANDBOX_PATH" HOME="$d" ANDROID_HOME="$d/sdk" AI_CONTAINERS_RECONCILE_LOCK_WAIT=1 timeout 20 bash "$TESTED" 2>&1)"; RC=$?
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  [[ "$RC" -eq 0 && "$OUT" == *'still held after 1s'* && ! -e "$d/sdk/cmdline-tools" ]] \
    && pass "a lock really held elsewhere: waited 1 s, then the shell opens with nothing installed" || fail "real held lock (rc=$RC; out: $OUT)"
else
  pass "SKIP: no util-linux flock on this host — the real-lock cases run in the container image's own tests"
fi

# ── Nothing to do ─────────────────────────────────────────────────────────────
OUT="$(env PATH="$SANDBOX_PATH" HOME="$TMP" timeout 20 bash "$TESTED" 2>&1)"; RC=$?
[[ "$RC" -eq 0 && -z "$OUT" ]] && pass "ANDROID_HOME unset: exit 0, nothing done" || fail "no ANDROID_HOME (rc=$RC; out: $OUT)"

# ── The shipped script ────────────────────────────────────────────────────────
grep -qx "readonly CMDLINE_TOOLS_URL=$PIN_URL" "$SCRIPT" && grep -qx "readonly CMDLINE_TOOLS_SHA256=$PIN_SHA" "$SCRIPT" \
  && grep -qx 'readonly CMDLINE_TOOLS_REVISION=24.0' "$SCRIPT" \
  && pass "the pin is revision 24.0, Google's zip and its SHA-256 (verified 2026-12-11)" || fail "the pin"
grep -qF 'curl -fsSL --connect-timeout 10 --speed-limit 1024 --speed-time 60 --retry 5 --retry-delay 2 --retry-all-errors' "$SCRIPT" \
  && grep -qF -- '--retry-max-time 120 -o "$tmp/tools.zip"' "$SCRIPT" \
  && pass "the download retries, failing on HTTP errors, and is bounded" || fail "curl flags"
# Every download of the three reconciles is bounded: unbounded, one a dropping
# firewall never answered held a start for its SYN timeouts, 13.5 minutes for the
# SDK's six attempts (bugs review BLD-12). A curl with neither a total time nor a
# connect timeout and a speed floor fails here.
unb=""
for f in android-sdk-reconcile.sh rvm-reconcile.sh agent-tools-reconcile.sh; do
  while IFS= read -r l; do
    [[ "$l" == *--max-time* || ( "$l" == *--connect-timeout* && "$l" == *--speed-time* ) ]] || unb+="$f: $l; "
  done < <(grep -E '(^|[^[:alnum:]_-])curl -' "$REPO_DIR/$f" | grep -vE '^[[:space:]]*#')
done
[[ -z "$unb" ]] && pass "every download of the reconciles has a total time, or a connect timeout and a speed floor" || fail "unbounded downloads: $unb"
grep -qE '^[[:space:]]*flock -w "\$lock_wait" -E 75 9' "$SCRIPT" && grep -qE '^\} 9>&-' "$SCRIPT" \
  && pass "the rvm reconcile's lock: a bounded wait, fd 9 closed for the body" || fail "lock shape"
# ── Paths the mutation tier found untested (CI on #453) ──────────────────────
printf 'a file\n' > "$TMP/afile"
run_case empty "ANDROID_HOME=$TMP/afile/sdk"
[[ "$RC" -eq 0 && "$OUT" == *"cannot create $TMP/afile/sdk"* && "$(downloads)" == 0 ]] \
  && pass "an ANDROID_HOME that cannot be created: a NOTE, nothing installed, rc 0" || fail "uncreatable ANDROID_HOME (rc=$RC; out: $OUT)"
if [[ "$(id -u)" != 0 ]]; then
  d="$(mktemp -d "$TMP/lk.XXXXXX")"; mkdir -p "$d/sdk"; : > "$d/sdk/.reconcile.lock"; chmod 000 "$d/sdk/.reconcile.lock"
  OUT="$(env PATH="$SANDBOX_PATH" HOME="$d" ANDROID_HOME="$d/sdk" timeout 20 bash "$TESTED" 2>&1)"; RC=$?
  chmod 600 "$d/sdk/.reconcile.lock"
  [[ "$RC" -eq 0 && "$OUT" == *"cannot open $d/sdk/.reconcile.lock"* && ! -e "$d/sdk/cmdline-tools" ]] \
    && pass "a lock file that cannot be opened: a NOTE, nothing installed, rc 0" || fail "unopenable lock (rc=$RC; out: $OUT)"
else
  pass "a lock file that cannot be opened — not testable as root (open ignores the mode)"
fi
# A start killed after the new tools went in but before latest.old was removed:
# latest is whole and stays; the set-aside copy goes (it is ~0.5 GB).
PRE_HOOK='mk_tree "$d/old" 23.0 with; mv "$d/old/cmdline-tools" "$H/cmdline-tools/latest.old"' run_case rev:24.0
[[ "$RC" -eq 0 && "$(downloads)" == 0 && "$(rev_now)" == 24.0 && -e "$H/cmdline-tools/latest/old-marker" ]] \
  && [[ ! -e "$H/cmdline-tools/latest/latest.old" ]] && no_temp && [[ "$OUT" != *FAILED* ]] \
  && pass "latest beside a leftover latest.old: latest kept as it is, latest.old removed" \
  || fail "latest and latest.old (rc=$RC; rev=$(rev_now); ls: $(ls -A "$H/cmdline-tools" "$H/cmdline-tools/latest" 2>&1 | tr '\n' ' '); out: $OUT)"
# A latest.old that is a link is never moved into place, followed, or emptied.
PRE_HOOK='mkdir -p "$H/cmdline-tools" "$d/elsewhere/bin"; : > "$d/elsewhere/keep"; ln -s "$d/elsewhere" "$H/cmdline-tools/latest.old"' run_case empty
[[ "$RC" -eq 0 && ! -L "$H/cmdline-tools/latest" && "$(rev_now)" == 24.0 && "$(downloads)" == 1 && -e "$(dirname "$H")/elsewhere/keep" ]] \
  && pass "a latest.old that is a link is not restored: the tools are downloaded; the link's target is untouched" \
  || fail "latest.old a link (rc=$RC; latest: $(ls -ld "$H/cmdline-tools/latest" 2>&1); out: $OUT)"
# The swap into place fails: the tools set aside come back as latest.
run_case rev:23.0 STUB_MV_FAIL=1
[[ "$RC" -eq 0 && "$(rev_now)" == 23.0 && -e "$H/cmdline-tools/latest/old-marker" ]] && no_temp \
  && [[ "$OUT" == *"FAILED: command-line tools — could not move them into $H/cmdline-tools/latest"* ]] \
  && pass "when the new tools cannot be moved into place, the old ones are restored and it says FAILED" \
  || fail "failed swap (rc=$RC; rev=$(rev_now); ls: $(ls -A "$H/cmdline-tools" 2>&1 | tr '\n' ' '); out: $OUT)"
# sdkmanager exits 0 but installs nothing: FAILED, not installed.
run_case empty 'STUB_SILENT_PKGS=ndk;1' 'AI_ANDROID_SDK_PACKAGES=ndk;1'
[[ "$RC" -eq 0 && "$OUT" == *'FAILED: ndk;1 was not installed'* && "$OUT" != *'] ndk;1 installed'* ]] \
  && pass "a package sdkmanager reports installed but did not install is FAILED" \
  || fail "silent sdkmanager (rc=$RC; out: $OUT)"
# A mktemp that says nothing, and that all is well: the archive went to /tools.zip.
PRE_HOOK='printf "#!/bin/sh\nexit 0\n" > "$d/bin/mktemp"; chmod +x "$d/bin/mktemp"' run_case empty
[[ "$RC" -eq 0 && "$OUT" == *"FAILED: command-line tools — cannot make a temporary directory in $H"* && "$(downloads)" == 0 ]] \
  && pass "a mktemp that says nothing: nothing is downloaded, and it says FAILED" || fail "a mktemp that says nothing (rc=$RC; out: $OUT)"

[[ -s "$TMP/nonet.log" ]] && fail "a case reached the network: $(cat "$TMP/nonet.log")" || pass "no case reached the network"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
