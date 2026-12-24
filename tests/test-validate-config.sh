#!/usr/bin/env bash
# build.sh's validate_config refuses, by key, the sandbox.conf values that would
# otherwise reach the build or the container as something else (bugs review
# BLD-5, BLD-6, BLD-7). Each case writes a one-key-different copy of the shipped
# sandbox.conf, so the baseline is the real file and a refusal names its key.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/build.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'rm -rf "$TMP"' EXIT

# build.sh's sourced guard, checked before anything here reaches build.sh;
# tests/lib-build-guard.sh says why (bugs review TST-56).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$ENGINE_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# vc <key=value>… — validate a copy of the shipped sandbox.conf with each key set.
vc() {
  local kv key
  cp "$ENGINE_DIR/sandbox.conf" "$TMP/sandbox.conf"
  for kv in "$@"; do
    key="${kv%%=*}"
    sed -i.bak "/^${key}=/d" "$TMP/sandbox.conf" && rm -f "$TMP/sandbox.conf.bak"
    printf '%s\n' "$kv" >> "$TMP/sandbox.conf"
  done
  VC_OUT="$(SANDBOX_CONF="$TMP/sandbox.conf" bash -c "source '$ENGINE_DIR/build.sh'; check_config; validate_config" 2>&1)"
  VC_RC=$?
}
accepts() { vc "$@"; [[ "$VC_RC" == 0 ]] && pass "accepts $*" || fail "refused $* (rc=$VC_RC: $VC_OUT)"; }
refuses() {  # <expected text> <key=value>…
  local want="$1"; shift
  vc "$@"
  [[ "$VC_RC" != 0 && "$VC_OUT" == *"$want"* ]] && pass "refuses $*, saying: $want" \
    || fail "did not refuse $* with '$want' (rc=$VC_RC: $VC_OUT)"
}

accepts                                 # the shipped file itself

# BLD-6: a lowercase on/off is not the boolean: has_versions/version_list and
# is_enabled compare the literal ON/OFF, so `ruby=off` brought back the ruby=OFF
# defect (rvm install off on every start), `dtctl=on` became a download of tag
# "von", and `c-toolchain=on` was silently OFF.
refuses 'ruby' 'ruby=off'
refuses 'dtctl' 'dtctl=on'
refuses 'c-toolchain' 'c-toolchain=on'
refuses 'copilot' 'copilot=Off'
accepts 'ruby=OFF' 'dtctl=ON' 'c-toolchain=ON'
# …and at LAUNCH: ruby installs at run time, so `ruby=off` reached the container
# without a rebuild. The check lives in check_config, which sandbox.sh runs too
# (review of batch 6, finding 1).
vc 'ruby=off'
L_OUT="$(SANDBOX_CONF="$TMP/sandbox.conf" bash -c "source '$ENGINE_DIR/sandbox-common.sh'; check_config" 2>&1)"; L_RC=$?
[[ "$L_RC" != 0 && "$L_OUT" == *ruby* ]] && pass "check_config (which sandbox.sh runs) refuses ruby=off" \
  || fail "check_config accepted ruby=off (rc=$L_RC: $L_OUT)"
# BLD-14: sandbox.conf is committed, and validate_config's errors print its
# values: an escape sequence in one reached the terminal as it was. check_config,
# which build.sh and sandbox.sh both run first, refuses a value holding a control
# character (C0, DEL), a C1 control as UTF-8 encodes it, or a bidi override or
# isolate, naming the key and never the value.
for v14 in $'1,2\e[31mRED' $'1\a7' $'1\x7f2' $'1\xc2\x9b2' $'1\xe2\x80\xae2' $'1\xe2\x81\xa62'; do
  vc "angular-cli=$v14"
  if [[ "$VC_RC" != 0 && "$VC_OUT" == *"angular-cli's value"*"holds a control or bidi character"* ]] \
     && ! LC_ALL=C grep -q $'[\x1b\x07\x7f]\|\xc2\x9b\|\xe2\x80\xae\|\xe2\x81\xa6' <<<"$VC_OUT"; then
    pass "BLD-14 refuses angular-cli=$(printf '%q' "$v14"), naming the key, not the value"
  else
    fail "BLD-14 angular-cli=$(printf '%q' "$v14") (rc=$VC_RC: $(printf '%q' "$VC_OUT"))"
  fi
done
# Other non-ASCII text, and a lone 0x9B byte (a UTF-8 continuation byte, which a
# UTF-8 terminal takes for no control), are no control: what validates them decides.
for v14 in $'v0.40.5\xc3\xa9' $'v0.40.5\x9b'; do
  vc "nvm-version=$v14"
  [[ "$VC_OUT" != *"holds a control or bidi character"* ]] \
    && pass "BLD-14 does not call nvm-version=$(printf '%q' "$v14") a control" \
    || fail "BLD-14 called nvm-version=$(printf '%q' "$v14") a control ($(printf '%q' "$VC_OUT"))"
done

# BLD-7: rust and go take ONE value; a list became a 404 URL or a toolchain
# named "stable,nightly", neither naming the key.
refuses 'go' 'go=1.24.2,1.23.1'
refuses 'rust' 'rust=stable,nightly'
accepts 'go=1.24.2' 'rust=stable'

# BLD-5: a tool whose url= cannot express a version (acli) cannot be pinned; a
# pin was installed as whatever /latest/ served, with a NOTE in the build log.
refuses 'acli' 'acli=1.3.22'
accepts 'acli=ON' 'dtctl=0.25.0'
accepts 'acli=latest'   # latest is not a pin; install_url treats it as unpinned
# gitlab-cli's URL holds the version, so it can be pinned.
accepts 'gitlab-cli=ON'
accepts 'gitlab-cli=1.141.0'
refuses 'gitlab-cli' 'gitlab-cli=on'

# BLD-8: an unreadable sandbox.conf is refused, not read as one with every key
# unset. Root reads any file, so this is a non-root check.
if [[ "$(id -u)" != 0 ]]; then
  cp "$ENGINE_DIR/sandbox.conf" "$TMP/unreadable.conf"; chmod 000 "$TMP/unreadable.conf"
  out="$(SANDBOX_CONF="$TMP/unreadable.conf" bash -c "source '$ENGINE_DIR/build.sh'; check_config" 2>&1)"; rc=$?
  chmod 600 "$TMP/unreadable.conf"
  [[ "$rc" != 0 && "$out" == *"cannot be read"* ]] && pass "an unreadable sandbox.conf is refused by name (BLD-8)" \
    || fail "an unreadable sandbox.conf passed check_config (rc $rc: $out)"
else
  printf 'SKIP: the unreadable sandbox.conf check needs a non-root run\n'
fi

# BLD-8: check_config reads each value from its own line, as get_versions reads
# it, so spacing, an inline comment and a CR are cut the same way…
refuses 'ruby' 'ruby=  off   # a comment'
refuses 'dtctl' $'dtctl=on\r'
refuses 'ruby' $'ruby=\toff'
accepts 'ruby=OFF   # capitals, commented' 'dtctl=0.25.0=x'
# The value is everything after the FIRST `=`: `3.4.5=off` is not `off`.
cp "$ENGINE_DIR/sandbox.conf" "$TMP/sandbox.conf"; sed -i.bak '/^ruby=/d' "$TMP/sandbox.conf" && rm -f "$TMP/sandbox.conf.bak"
printf 'ruby=3.4.5=off\n' >> "$TMP/sandbox.conf"
out="$(SANDBOX_CONF="$TMP/sandbox.conf" bash -c "source '$ENGINE_DIR/sandbox-common.sh'; check_config" 2>&1)"; rc=$?
[[ "$rc" == 0 ]] && pass "check_config reads a value from the first =, as get_versions does" || fail "check_config and ruby=3.4.5=off (rc $rc: $out)"
# …and without a process per key: three per key cost about 0.2 s of every launch
# and build. Shims count grep, sed, cut and head: the duplicate check's grep and
# sed and the key list's grep, whatever the number of keys.
mkdir -p "$TMP/grep-bin"
for tool in grep sed cut head; do
  printf '#!/bin/sh\necho %s >> "%s"\nexec %s "$@"\n' "$tool" "$TMP/grep-calls" "$(command -v "$tool")" > "$TMP/grep-bin/$tool"
  chmod +x "$TMP/grep-bin/$tool"
done
cp "$ENGINE_DIR/sandbox.conf" "$TMP/sandbox.conf"; : > "$TMP/grep-calls"
out="$(SANDBOX_CONF="$TMP/sandbox.conf" bash -c "source '$ENGINE_DIR/sandbox-common.sh'; PATH='$TMP/grep-bin':\$PATH; check_config" 2>&1)"; rc=$?
calls="$(wc -l < "$TMP/grep-calls" | tr -d ' ')"
keys="$(grep -cE '^[A-Za-z0-9_-]+=' "$TMP/sandbox.conf")"
[[ "$rc" == 0 && "$calls" -le 3 && "$keys" -gt 20 ]] && pass "check_config runs $calls of grep, sed, cut and head for $keys keys (BLD-8)" \
  || fail "check_config ran $calls of grep, sed, cut and head for $keys keys (rc $rc: $out)"

# No sandbox.conf at all: refused, and nothing after the check runs. An exit 0
# there would end build.sh as a success that built nothing.
out="$(SANDBOX_CONF="$TMP/no-such-dir/sandbox.conf" bash -c 'source "$1/build.sh"; check_config; echo went on' _ "$ENGINE_DIR" 2>&1)"; rc=$?
[[ "$rc" == 1 && "$out" == *'ERROR: sandbox.conf not found'* && "$out" != *'went on'* ]] \
  && pass "a missing sandbox.conf is refused, exit 1, and nothing after the check runs" \
  || fail "a missing sandbox.conf (rc $rc: $out)"

# angular-cli names ONE version: the layer runs one `npm install -g
# @angular/cli@<ver>`, so a list is refused by name rather than built as a
# version called "19,20" (feature-gaps review GAP-2, build.sh's survivors).
refuses 'angular-cli only supports a single version' 'angular-cli=19,20'
accepts 'angular-cli=19'

# The SDKMAN keys take full patch versions: `sdk install java 21` names no
# candidate, and the build failed deep in the layer. Each item of a list is
# checked, and the refusal names the key and the item (GAP-2).
refuses 'openjdk version "21" looks like a major version only' 'openjdk=21'
refuses 'gradle version "8" looks like a major version only' 'gradle=8.10.2,8'
accepts 'openjdk=21.0.5' 'gradle=8.10.2'

# copilot authenticates through gh, so copilot=ON with github-cli=OFF installs
# gh anyway and says so; with gh on, or copilot off, there is nothing to say
# (GAP-2).
gh_note='NOTE: copilot=ON implies github-cli'
vc 'copilot=ON' 'github-cli=OFF'
[[ "$VC_RC" == 0 && "$VC_OUT" == *"$gh_note"* ]] && pass "copilot=ON with github-cli=OFF says gh will be installed" \
  || fail "copilot=ON with github-cli=OFF did not say gh will be installed (rc=$VC_RC: $VC_OUT)"
vc 'copilot=OFF' 'github-cli=OFF'
[[ "$VC_RC" == 0 && "$VC_OUT" != *"$gh_note"* ]] && pass "copilot=OFF with github-cli=OFF says nothing of gh" \
  || fail "copilot=OFF with github-cli=OFF printed the gh note (rc=$VC_RC: $VC_OUT)"
vc 'copilot=ON' 'github-cli=ON'
[[ "$VC_RC" == 0 && "$VC_OUT" != *"$gh_note"* ]] && pass "copilot=ON with github-cli=ON says nothing of gh" \
  || fail "copilot=ON with github-cli=ON printed the gh note (rc=$VC_RC: $VC_OUT)"

# figma: ON | OFF, allowlist-only like expo, and off unless asked for.
grep -qx 'figma=OFF' "$ENGINE_DIR/sandbox.conf" && pass "sandbox.conf ships figma=OFF" \
  || fail "sandbox.conf does not ship figma=OFF"
accepts 'figma=ON'
accepts 'figma=OFF'
refuses 'figma takes ON or OFF' 'figma=yes'
refuses 'figma' 'figma=on'

# google-fonts: ON | OFF, allowlist-only like figma, and off unless asked for.
grep -qx 'google-fonts=OFF' "$ENGINE_DIR/sandbox.conf" && pass "sandbox.conf ships google-fonts=OFF" \
  || fail "sandbox.conf does not ship google-fonts=OFF"
accepts 'google-fonts=ON'
accepts 'google-fonts=OFF'
refuses 'google-fonts takes ON or OFF' 'google-fonts=yes'
refuses 'google-fonts' 'google-fonts=on'

# bitbucket and gitlab: ON | OFF, allowlist-only like figma, and off unless
# asked for (issue #475).
for key in bitbucket gitlab; do
  grep -qx "$key=OFF" "$ENGINE_DIR/sandbox.conf" && pass "sandbox.conf ships $key=OFF" \
    || fail "sandbox.conf does not ship $key=OFF"
  accepts "$key=ON"
  accepts "$key=OFF"
  refuses "$key takes ON or OFF" "$key=yes"
  refuses "$key" "$key=on"
done

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
