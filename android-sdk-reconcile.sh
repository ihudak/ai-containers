#!/usr/bin/env bash
# android-sdk-reconcile.sh — runs as the sandbox USER at container start when
# android-sdk=ON (spec 2026-12-10-android-sdk-expo-design.md, D4-D8). Installs
# into the group's Android SDK volume (ANDROID_HOME, ~/Android/Sdk):
#   1. Google's command-line tools at the revision pinned below, verified
#      against the SHA-256 pinned beside it, swapped in only once whole —
#      replaced when the volume holds an older revision, never when newer;
#   2. platform-tools and every AI_ANDROID_SDK_PACKAGES entry not yet present;
#   3. the SDK licences (turning android-sdk on is the user's acceptance:
#      sandbox.conf and docs/components/android-sdk.md say so).
# Everything else (platform, build-tools, NDK, CMake) the Android Gradle Plugin
# installs on the first build, at the versions the project pins.
#
# Like rvm-reconcile.sh: a bounded lock in the group's volume, FAILED: lines,
# and exit 0 on every path, so a failure never keeps the shell from opening and
# the next start tries again.
set -o pipefail
sdk="${ANDROID_HOME:-}"
[[ -n "$sdk" ]] || exit 0

# The pin. Bumping it is this one block: the revision, Google's zip for Linux
# and that zip's SHA-256 — checked against the size and SHA-1 Google publishes
# for `cmdline-tools;latest` in https://dl.google.com/android/repository/repository2-3.xml
# (verified 2026-12-11: 172115615 bytes, SHA-1 004febf4fc1c08a429c3a8bb9811ce5b48c69652).
readonly CMDLINE_TOOLS_REVISION=24.0
readonly CMDLINE_TOOLS_URL=https://dl.google.com/android/repository/commandlinetools-linux-17093898_latest.zip
readonly CMDLINE_TOOLS_SHA256=c71a5ad028f8cd0ed744b0876beb0007f93d082a7ba3e215685bb2b6420da9d3

if ! mkdir -p "$sdk" 2>/dev/null; then
  printf 'NOTE: cannot create %s; starting without the Android SDK.\n' "$sdk" >&2
  exit 0
fi

# The lock, exactly as rvm-reconcile.sh's (bugs review RT-17): in the group's
# volume, which the agent writes, so its holder cannot be trusted to let go —
# a bounded wait (1800 s; AI_CONTAINERS_RECONCILE_LOCK_WAIT, a test knob); a
# lock path that is a link or no regular file is not used; and the body runs
# with fd 9 closed, so nothing sdkmanager leaves running holds the lock.
lock="$sdk/.reconcile.lock"
lock_wait="${AI_CONTAINERS_RECONCILE_LOCK_WAIT:-1800}"
[[ "$lock_wait" =~ ^[0-9]{1,5}$ ]] || lock_wait=1800
if [[ -L "$lock" || ( -e "$lock" && ! -f "$lock" ) ]]; then
  printf 'NOTE: %s is not a regular file; starting without installing the Android SDK. Remove it, and the next start installs it.\n' "$lock" >&2
  exit 0
fi
# Read-write, which does not block on a FIFO as a write-only open does, and
# the descriptor checked, not the path: a FIFO another container of the group
# swapped in between the test above and the open held this start, and every
# later one, for ever (bugs review RT-19).
if ! { exec 9<>"$lock"; } 2>/dev/null; then
  printf 'NOTE: cannot open %s; starting without installing the Android SDK.\n' "$lock" >&2
  exit 0
fi
if [[ ! -f /dev/fd/9 ]]; then
  exec 9>&-
  printf 'NOTE: %s is not a regular file; starting without installing the Android SDK. Remove it, and the next start installs it.\n' "$lock" >&2
  exit 0
fi
flock -n -E 75 9; lock_rc=$?
if (( lock_rc == 75 )); then
  printf '[android-sdk-reconcile] another container in this group is installing the Android SDK — waiting for it to finish (up to %ss)…\n' "$lock_wait"
  flock -w "$lock_wait" -E 75 9; lock_rc=$?
  if (( lock_rc == 75 )); then
    printf 'NOTE: the group'"'"'s lock (%s) is still held after %ss; starting without installing the Android SDK. A later start installs it.\n' "$lock" "$lock_wait" >&2
    exit 0
  fi
fi
{

log(){ printf '[android-sdk-reconcile] %s\n' "$*"; }

tools="$sdk/cmdline-tools"
latest="$tools/latest"
revision_of() { sed -n 's/^Pkg\.Revision=//p' "$1/source.properties" 2>/dev/null | head -1; }
tools_failed=0
tools_fail() { log "FAILED: command-line tools — $*"; tools_failed=1; }

# An earlier start killed part-way: its temp folders go (up to ~0.5 GB each),
# a latest.old it left between the two renames becomes latest again, and one it
# left after both (latest whole, the old copy not yet removed) goes. Under the
# lock, so no other start is swapping now. A latest.old that is a link is never
# restored: rm removes the link, not what it points to.
rm -rf "$sdk"/.cmdline-tools.* 2>/dev/null
if [[ ! -e "$latest" && ! -L "$tools/latest.old" && -d "$tools/latest.old" ]]; then
  mv "$tools/latest.old" "$latest" && log "restored the command-line tools an interrupted start had set aside"
elif [[ -e "$latest" ]]; then
  rm -rf "$tools/latest.old" 2>/dev/null
fi

# 1. Command-line tools: missing, or older than the pin.
have="$(revision_of "$latest")"
need=0
if [[ ! -x "$latest/bin/sdkmanager" || -z "$have" ]]; then
  need=1
elif [[ "$have" != "$CMDLINE_TOOLS_REVISION" \
        && "$(printf '%s\n%s\n' "$have" "$CMDLINE_TOOLS_REVISION" | sort -V | tail -n 1)" == "$CMDLINE_TOOLS_REVISION" ]]; then
  need=1
fi
if (( need )); then
  log "downloading the command-line tools $CMDLINE_TOOLS_REVISION…"
  # Unpacked and checked in a directory of the volume itself, then renamed into
  # place: `latest` is never a half-unpacked tree, and a failure leaves what
  # was there.
  if ! tmp="$(mktemp -d "$sdk/.cmdline-tools.XXXXXX" 2>/dev/null)" || [[ -z "$tmp" ]]; then
    tools_fail "cannot make a temporary directory in $sdk"
  else
    # Bounded: restricted mode drops what the baked allowlist lacks, and each
    # attempt waited out the kernel's SYN timeout, six of them about 13.5 minutes
    # before the shell, at every start (bugs review BLD-12).
    if ! curl -fsSL --connect-timeout 10 --speed-limit 1024 --speed-time 60 --retry 5 --retry-delay 2 --retry-all-errors \
         --retry-max-time 120 -o "$tmp/tools.zip" "$CMDLINE_TOOLS_URL"; then
      tools_fail "the download from $CMDLINE_TOOLS_URL failed"
    elif ! printf '%s  %s\n' "$CMDLINE_TOOLS_SHA256" "$tmp/tools.zip" | sha256sum -c - >/dev/null 2>&1; then
      tools_fail "the download does not match the pinned SHA-256 ($CMDLINE_TOOLS_SHA256)"
    elif ! unzip -q "$tmp/tools.zip" -d "$tmp/x"; then
      tools_fail "the archive could not be unpacked"
    elif [[ ! -x "$tmp/x/cmdline-tools/bin/sdkmanager" ]]; then
      tools_fail "the archive has no cmdline-tools/bin/sdkmanager"
    else
      mkdir -p "$tools"
      rm -rf "$tools/latest.old"
      [[ ! -e "$latest" ]] || mv "$latest" "$tools/latest.old"
      if mv "$tmp/x/cmdline-tools" "$latest"; then
        rm -rf "$tools/latest.old"
        log "command-line tools $CMDLINE_TOOLS_REVISION installed"
      else
        [[ ! -e "$tools/latest.old" ]] || mv "$tools/latest.old" "$latest"
        tools_fail "could not move them into $latest"
      fi
    fi
    rm -rf "$tmp"
  fi
fi

sdkmanager="$latest/bin/sdkmanager"
if [[ ! -x "$sdkmanager" ]]; then
  # One FAILED: line per cause: when the tools step already said why, this
  # only says what follows from it.
  if (( tools_failed )); then log "no sdkmanager, so nothing else is installed; the next start tries again"
  else log "FAILED: no sdkmanager at $sdkmanager; the next start tries again"; fi
  log "done."
  exit 0
fi

# 2. platform-tools, then the configured packages, each on its own: one that
# sdkmanager does not know is a FAILED: line, and the rest still install. Split
# with read, never an unquoted expansion (a glob in an entry would be expanded).
read -r -a extra <<<"${AI_ANDROID_SDK_PACKAGES:-}"
for pkg in platform-tools ${extra[@]+"${extra[@]}"}; do
  dir="$sdk/${pkg//;//}"
  if [[ -f "$dir/package.xml" ]]; then
    log "$pkg already present"
    continue
  fi
  log "installing $pkg…"
  # yes's own stderr is dropped: where SIGPIPE is ignored (GitHub's runners, some
  # init systems) it outlives sdkmanager and reports the closed pipe, a line that
  # says nothing about the install.
  if "$sdkmanager" --sdk_root="$sdk" --install "$pkg" < <(yes 2>/dev/null) && [[ -f "$dir/package.xml" ]]; then
    log "$pkg installed"
  else
    log "FAILED: $pkg was not installed (sdkmanager --install $pkg)"
  fi
done

# 3. Licences: nothing else in the container can accept them, and the Android
# Gradle Plugin's own installs need them. Each install above runs with `yes` on
# its stdin, which accepts them; cmdline-tools 24.0's sdkmanager (a wrapper of
# the "Android CLI") writes the licence that way and treats --licenses as a
# no-op (measured 2026-12-11), so --licenses is only the fallback, for older
# tools, and what counts is the licence file.
if [[ ! -f "$sdk/licenses/android-sdk-license" ]]; then
  "$sdkmanager" --sdk_root="$sdk" --licenses < <(yes 2>/dev/null) >/dev/null 2>&1
fi
if [[ ! -f "$sdk/licenses/android-sdk-license" ]]; then
  log "FAILED: the Android SDK licences were not accepted (no $sdk/licenses/android-sdk-license)"
fi

log "done."
} 9>&-
exit 0
