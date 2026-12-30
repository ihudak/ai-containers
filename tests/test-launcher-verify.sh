#!/usr/bin/env bash
# entrypoint.sh: verify_launcher_mounts refuses to start when a launcher mount
# is not the directory sandbox.sh resolved — the concurrent-container swap guard.
#
# The function is extracted and its fixed /run/ai-launcher base is pointed at a
# scratch dir, so the real stat/compare logic runs as an ordinary user. The
# device:inode a bind mount preserves (relied on here) is proven separately by
# integration case 460-launcher-mount-verified against a real daemon; this
# checks the decision the entrypoint makes given a manifest.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE="$REPO_DIR"; [[ -f "$REPO_DIR/base/entrypoint.sh" ]] && ENGINE="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

# shellcheck source=tests/portability.sh
source "$REPO_DIR/tests/portability.sh"
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED\n'; exit 1; }
trap 'rm -rf "$TMP"' EXIT

# The function under test is container code: it runs on Linux and calls GNU
# `stat -c`. On a BSD host (a Mac running this suite), hand it a `stat` that
# serves -c by asking the native -f for the same fields (%d, %i, when it was made and last changed), so what is tested
# is the function's decision, not the host's userland.
if [[ "$_P_STAT_GNU" != "1" ]]; then
  REAL_STAT="$(command -v stat)"
  mkdir -p "$TMP/statbin"
  cat > "$TMP/statbin/stat" <<SHIM
#!/usr/bin/env bash
if [[ "\$1" == -c ]]; then shift; fmt="\${1//%.9W/%.9FB}"; fmt="\${fmt//%.9Z/%.9Fc}"; shift; exec "$REAL_STAT" -f "\$fmt" "\$@"; fi
exec "$REAL_STAT" "\$@"
SHIM
  chmod +x "$TMP/statbin/stat"
  export PATH="$TMP/statbin:$PATH"
fi

grep -q '^verify_launcher_mounts()' "$ENGINE/entrypoint.sh" \
  && pass "entrypoint defines verify_launcher_mounts" || { fail "entrypoint defines verify_launcher_mounts"; exit "$fails"; }
grep -q '^verify_launcher_mounts$' "$ENGINE/entrypoint.sh" \
  && pass "entrypoint calls verify_launcher_mounts" || fail "entrypoint calls verify_launcher_mounts"
# It must run BEFORE the mode case (so a mismatch stops the launch before the
# firewall, the service daemons, or the agent shell).
call_ln="$(grep -n '^verify_launcher_mounts$' "$ENGINE/entrypoint.sh" | head -1 | cut -d: -f1)"
case_ln="$(grep -n '^case "$mode" in' "$ENGINE/entrypoint.sh" | head -1 | cut -d: -f1)"
[[ -n "$call_ln" && -n "$case_ln" && "$call_ln" -lt "$case_ln" ]] \
  && pass "verify_launcher_mounts runs before the mode case" \
  || fail "verify_launcher_mounts runs before the mode case (call=$call_ln case=$case_ln)"

grep -qx 'set -euo pipefail' "$ENGINE/entrypoint.sh" \
  && pass "the entrypoint runs under set -euo pipefail, as every case below does" \
  || fail "the entrypoint runs under set -euo pipefail, as every case below does"

# Extract the function and repoint its fixed base at $TMP/run. Every case runs
# it under the entrypoint's own `set -euo pipefail`: without -e, a redirect that
# fails reads nothing and carries on, where the entrypoint would stop, so a case
# would describe a container that never existed.
RUN="$TMP/run"
fn="$TMP/fn.sh"
awk '/^verify_launcher_mounts\(\) \{/,/^}$/' "$ENGINE/entrypoint.sh" \
  | sed "s#/run/ai-launcher#$RUN#g" > "$fn"

# $1=anchor-ok(1/0) $2=entry-ok(1/0); builds a verify dir + a dest, runs the
# extracted function, prints "rc=<n>" plus any output.
run_case() {
  local anchor_ok="$1" entry_ok="$2" d="$TMP/c$RANDOM"
  rm -rf "$RUN" "$d"; mkdir -p "$RUN" "$d/dest"
  local dev ino
  read -r dev ino < <(p_dev_ino "$d/dest")
  if [[ "$entry_ok" == 0 ]]; then ino=$((ino + 1000000)); fi   # a dest that is not what was recorded
  printf '%s\0%s\0%s\0' "$dev" "$ino" "$d/dest" > "$RUN/manifest"
  local anchor; anchor="$(p_dev_ino "$RUN" | tr ' ' ':')"
  [[ "$anchor_ok" == 0 ]] && anchor="999999:999999"
  ( set -euo pipefail
    # shellcheck source=/dev/null
    source "$fn"
    AI_LAUNCHER_ANCHOR="$anchor" verify_launcher_mounts
    printf 'rc=%s\n' "$?" ) 2>&1
}

# 1) anchor matches, the mount is what was recorded → starts (rc 0, no error)
out="$(run_case 1 1)"
[[ "$out" == *"rc=0"* ]] && ! grep -q 'ERROR' <<<"$out" \
  && pass "a verified mount lets the launch proceed" \
  || fail "a verified mount lets the launch proceed (got: $(tr '\n' ' ' <<<"$out"))"

# 2) anchor matches, the mount is a different inode → refuses (the function exits
# non-zero, so the subshell carries it; no rc=0 line is printed)
out="$(run_case 1 0)"; rc2=$?
# The status, not only the words: the entrypoint must END, and a refusal that
# printed the error and exited 0 would go on to start the agent.
[[ "$rc2" -ne 0 ]] && pass "a swapped mount ends the entrypoint with a non-zero status ($rc2)" \
  || fail "a swapped mount printed the refusal but exited 0 — the launch would go on"
grep -q 'ERROR:.*is not the directory it was checked as' <<<"$out" \
  && grep -q 'refusing to' <<<"$out" && [[ "$out" != *"rc=0"* ]] \
  && pass "a swapped mount (different inode) refuses the launch, naming it" \
  || fail "a swapped mount refuses the launch (got: $(tr '\n' ' ' <<<"$out"))"

# Docker Desktop on Windows goes on showing what a link led to that once stood at the path, also in the
# next launches and with no other container there (tried 2026-12-29): so there the way out is another.
for k in 6.6.87.2-microsoft-standard-WSL2:1 6.8.0-90-generic:0; do
  out="$(uname() { printf '%s\n' "${k%:*}"; }; run_case 1 0)"
  [[ "$(grep -c 'restart Docker Desktop' <<<"$out")" == "${k##*:}" && "$out" != *"rc=0"* ]] \
    && pass "a swapped mount, kernel ${k%:*}: Docker Desktop is named ${k##*:} time(s)" \
    || fail "a swapped mount, kernel ${k%:*}: Docker Desktop is named ${k##*:} time(s) (got: $(tr '\n' ' ' <<<"$out"))"
done
out="$(uname() { return 1; }; run_case 1 0)"; [[ "$out" == *'relaunch.' ]] && pass "a swapped mount, no kernel to be had: the refusal is whole" \
  || fail "a swapped mount, no kernel to be had: the refusal is whole (got: $(tr '\n' ' ' <<<"$out"))"

# 3) anchor does NOT match → this filesystem does not preserve device:inode, so
# verification is skipped with a warning rather than refusing (even though the
# entry would mismatch)
out="$(run_case 0 0)"
[[ "$out" == *"rc=0"* ]] && grep -q 'does not preserve device/inode' <<<"$out" \
  && ! grep -q 'ERROR' <<<"$out" \
  && pass "an anchor mismatch notes and skips, so a non-preserving filesystem still launches" \
  || fail "anchor mismatch notes and skips (got: $(tr '\n' ' ' <<<"$out"))"

# 4) no anchor / no manifest → nothing to do, and nothing to say
# shellcheck source=/dev/null
out="$( { set -euo pipefail; source "$fn"; unset AI_LAUNCHER_ANCHOR; verify_launcher_mounts; printf 'rc=%s\n' "$?"; } 2>&1 )"
[[ "$out" == *"rc=0"* ]] && ! grep -q 'NOTE' <<<"$out" \
  && pass "no anchor → nothing to verify, launch proceeds" \
  || fail "no anchor → nothing to verify (got: $out)"

# 5) anchor set, manifest not there → a check that cannot run, said in a NOTE.
# sandbox.sh sets the anchor only together with the manifest mount, so this is
# never "nothing to verify". Under SELinux with SELINUX_LABEL=keep a confined
# container cannot see a manifest in an unlabelled directory, and the entrypoint
# used to return here in silence, the guard off and nothing saying so.
rm -rf "$RUN"; mkdir -p "$RUN"
# shellcheck source=/dev/null
out="$( { set -euo pipefail; source "$fn"; AI_LAUNCHER_ANCHOR=1:1 verify_launcher_mounts; printf 'rc=%s\n' "$?"; } 2>&1 )"
[[ "$out" == *"rc=0"* ]] && grep -q 'NOTE:.*manifest cannot be read' <<<"$out" \
  && ! grep -q 'ERROR' <<<"$out" \
  && pass "an anchor with no manifest notes that the mounts are not verified" \
  || fail "an anchor with no manifest notes that the mounts are not verified (got: $(tr '\n' ' ' <<<"$out"))"

# 6) anchor set, manifest there but unreadable → the same NOTE. Before, `-f`
# passed and the read loop's redirect failed, which under set -e ended the
# entrypoint with a bare "Permission denied": no launch, and nothing saying why.
# Root reads a mode-000 file, so this needs an ordinary user.
if [[ "$(id -u)" -ne 0 ]]; then
  d="$TMP/unreadable"; rm -rf "$RUN" "$d"; mkdir -p "$RUN" "$d/dest"
  read -r dev ino < <(p_dev_ino "$d/dest")
  printf '%s\0%s\0%s\0' "$dev" "$((ino + 1000000))" "$d/dest" > "$RUN/manifest"
  chmod 000 "$RUN/manifest"
  anchor="$(p_dev_ino "$RUN" | tr ' ' ':')"
  # shellcheck source=/dev/null
  out="$( { set -euo pipefail; source "$fn"; AI_LAUNCHER_ANCHOR="$anchor" verify_launcher_mounts; printf 'rc=%s\n' "$?"; } 2>&1 )"
  chmod 600 "$RUN/manifest"
  [[ "$out" == *"rc=0"* ]] && grep -q 'NOTE:.*manifest cannot be read' <<<"$out" \
    && pass "an unreadable manifest notes that the mounts are not verified" \
    || fail "an unreadable manifest notes that the mounts are not verified (got: $(tr '\n' ' ' <<<"$out"))"
fi

# 7) a mismatched destination is named with its control characters replaced
# (bugs review LNCH-33): it holds directory names the agent chose, printed to
# the terminal the launch runs in, as sandbox.sh: `_term()` renders them there.
d="$TMP/ctl"; rm -rf "$RUN" "$d"
evil=$'p\e]0;PWNED\a\e[2K\xc2\x9bx\xe2\x80\xaey\xe2\x81\xa6z'
mkdir -p "$RUN" "$d/$evil"
read -r dev ino < <(p_dev_ino "$d/$evil")
printf '%s\0%s\0%s\0' "$dev" "$((ino + 1000000))" "$d/$evil" > "$RUN/manifest"
anchor="$(p_dev_ino "$RUN" | tr ' ' ':')"
# shellcheck source=/dev/null
out="$( { set -euo pipefail; source "$fn"; AI_LAUNCHER_ANCHOR="$anchor" verify_launcher_mounts; printf 'rc=%s\n' "$?"; } 2>&1 )"
line="$(grep 'is not the directory it was checked as' <<<"$out")"
[[ "$line" == *"/p?]0;PWNED??[2K?x?y?z is not"* ]] && ! LC_ALL=C grep -q $'[\x01-\x1f\x7f]' <<<"$line" \
  && pass "LNCH-33 a mismatched destination is printed with its control characters replaced" \
  || fail "LNCH-33 the destination reached the terminal as it is (got: $(od -c <<<"$line" | head -3 | tr '\n' ' '))"

# 8) Where the numbers do not arrive, as from a Mac, each mount goes by its times (/run/ai-launcher/times:
# when the verify directory was made, when the manifest was last changed, and then for each mount when it
# was made, when it was last changed, and its destination).
# The manifest here is wrong throughout: nothing may go by it once the anchor's numbers did not arrive.
made() { LC_ALL=C stat -c '%.9W' "$1"; }
changed() { LC_ALL=C stat -c '%.9Z' "$1"; }
later() { printf '%s.%s' "$(( ${1%.*} + 1 ))" "${1#*.}"; }
said() { tr '\n' ' ' <<<"$out"; }
# times_case <began> <listed> [<made> <changed> <destination>]...: with numbers that did not arrive. Every
# time is asked for in the C locale, or a German one would have a comma in it, and no wait is a real one.
times_case() {
  printf '%s\0' "$@" > "$RUN/times"; : > "$TMP/slept"; rm -f "$TMP/late" "$TMP/locale"
  ( set -euo pipefail
    # shellcheck source=/dev/null
    source "$fn"
    sleep() { printf '%s\n' "$1" >> "$TMP/slept"; }
    stat() {
      [[ "$2" == %d:%i || "${LC_ALL:-}" == C ]] || : > "$TMP/locale"
      # LATE: what is seen of this one at the first look is from before its last change.
      if [[ "${!#}" == "${LATE:-}" && ! -e "$TMP/late" ]]; then : > "$TMP/late"; printf 'made 1.000000001, changed 1.000000001\n'
      else command stat "$@"; fi
    }
    AI_LAUNCHER_ANCHOR=999999:999999 verify_launcher_mounts
    printf 'rc=%s\n' "$?" ) 2>&1
}
passes() { [[ "$out" == rc=0 ]] && pass "by the times: $1" || fail "by the times: $1 (got: $(said))"; }   # and with not a word
refuses() { [[ "$out" == *"ERROR: $2 is not the directory it was checked as (expected made "*'refusing to'* && "$out" != *'rc=0'* ]] && pass "by the times: $1" || fail "by the times: $1 (got: $(said))"; }
rm -rf "$RUN" "$TMP/b"; mkdir -p "$TMP/b/old"; sleep 0.1; mkdir -p "$RUN"; printf '0\0000\0%s\0' "$TMP/b/one" > "$RUN/manifest"
mkdir "$TMP/b/one" "$TMP/b/two"; : > "$TMP/b/file"
B="$TMP/b" began="$(made "$RUN")" listed="$(changed "$RUN/manifest")"
if [[ ! "$began $listed $(made "$B/old") $(changed "$B/old")" =~ ^([1-9][0-9]*\.[0-9]{9}\ ?){4}$ ]]; then
  printf 'SKIP: the checks by the times: this disk does not say when a folder was made or changed (%s)\n' "$began $listed"
else
  all=("$(made "$B/one")" "$(changed "$B/one")" "$B/one" "$(made "$B/two")" "$(changed "$B/two")" "$B/two" "$(made "$B/file")" "$(changed "$B/file")" "$B/file")
  out="$(times_case "$began" "$listed" "${all[@]}")"; passes "folders and a file that are what was written down"
  [[ ! -s "$TMP/slept" && ! -e "$TMP/locale" ]] && pass "  … at the first look, and each time asked for in the C locale" || fail "  … slept: $(cat "$TMP/slept"), another locale: $([[ -e "$TMP/locale" ]] && echo yes || echo no)"
  o="$B/old" om="$(made "$B/old")" oc="$(changed "$B/old")"
  # Docker's machine keeps when a folder was made as it once read it, and an older date given to the
  # folder on the Mac changes that there. The last change says that it is the same.
  out="$(times_case "$began" "$listed" "$(later "$om")" "$oc" "$o")"; passes "another time of making, and the last change is the one written down"
  out="$(times_case "$began" "$listed" - "$oc" "$o")"; passes "  … or a disk that does not say when it was made"
  # The serious one: a container gives a folder of its own the time at which one that it can only read was
  # made, and has that one mounted in its place. That one has not changed since the launch began.
  out="$(times_case "$began" "$listed" "$om" "$(later "$oc")" "$o")"; refuses "made at the time written down, and last changed before the launch: another folder" "$o"
  [[ "$(cat "$TMP/slept")" == 2 ]] && pass "  … after a second look two seconds later" || fail "  … waited: $(tr '\n' ' ' < "$TMP/slept")"
  [[ "$out" == *"got made $om, changed $oc)."* ]] && pass "  … and it says what it saw" || fail "  … it says (got: $(said))"
  # Somebody made a file in an honest one meanwhile.
  one=("$(made "$B/one")" "$(changed "$B/one")"); sleep 0.1; : > "$B/one/new"
  out="$(times_case "$began" "$listed" "${one[@]}" "$B/one")"; passes "made at the time written down, and changed after the launch began"
  out="$(times_case "$began" "$listed" - "${one[1]}" "$B/one")"; refuses "changed since, and nobody knows when it was made" "$B/one"
  out="$(times_case "$began" "$listed" "$(later "${one[0]}")" "${one[1]}" "$B/one")"; refuses "changed since, and made at another time" "$B/one"
  out="$(times_case "$began" "$listed" "${one[0]%?}$(( (${one[0]: -1} + 1) % 10 ))" "${one[1]}" "$B/one")"; refuses "  … by a nanosecond" "$B/one"
  # What the container sees of a change is up to a second old.
  out="$(LATE="$B/one" times_case "$began" "$listed" "$(made "$B/one")" "$(changed "$B/one")" "$B/one")"; passes "the last change arrives late: the second look sees it"
  [[ "$(cat "$TMP/slept")" == 2 ]] && pass "  … after two seconds" || fail "  … waited: $(tr '\n' ' ' < "$TMP/slept")"
  out="$(times_case "$began" "$listed" "$om" "$(later "$oc")" "$o" 1.000000001 1.000000001 "$B/two" "$(made "$B/file")" "$(changed "$B/file")" "$B/file")"
  refuses "two that are something else" "$o"; refuses "  … and both are named" "$B/two"
  [[ "$(grep -c . "$TMP/slept")" == 1 && "$out" != *"$B/file"* ]] && pass "  … after one wait for all, and the good one is not" || fail "  … waits: $(grep -c . "$TMP/slept") (got: $(said))"
  # A time in whole seconds counts like any other: an unpacked archive gives such to all of its folders.
  out="$(times_case "$began" "$listed" "${om%.*}.000000000" "$oc" "$o")"; passes "made at a whole second, and the last change is the one written down"
  out="$(times_case "$began" "$listed" "${om%.*}.000000000" "$(later "$oc")" "$o")"; refuses "made at a whole second, and another last change" "$o"
  out="$(times_case "$began" "$listed" 0 0 "$o")"; refuses "one whose times the launch could not read" "$o"
  out="$(times_case "$began" "$listed" "$om" "$oc" "$B/none")"; [[ "$out" == *'got none)'* ]] && refuses "one that is not there" "$B/none" || fail "by the times: one that is not there (got: $(said))"
  [[ "$out" == *'restart Docker'*'SANDBOX_MOUNT_TIME_CHECK=off in sandbox.local.env'*'docs/troubleshooting.md'* ]] && pass "by the times: the refusal says what to do if no other container runs" || fail "by the times: the refusal's way out (got: $(said))"
  # A disk that does not say when something was changed: nobody can tell, so it is said and the launch goes on.
  out="$(times_case "$began" "$listed" - - "$o" "${all[@]:3:3}" 1.000000001 - "$B/file")"
  [[ "$out" == *'NOTE: 2 of the launcher mounts are not verified'*'rc=0' && "$out" != *ERROR* ]] && pass "by the times: those whose disk does not say it are counted in a NOTE" || fail "by the times: those whose disk does not say it (got: $(said))"
  out="$(times_case "$began" "$listed" - - "$o" 1.000000001 1.000000001 "$B/two")"; refuses "  … and another one that is something else refuses all the same" "$B/two"
  # The verify directory's own time and the manifest's say whether times arrive here at all.
  for k in "$(later "$began")|$listed" "$began|$(later "$listed")" "${began%.*}|$listed" "$began|" "|$listed" "|" "x|y" "$listed|$began"; do
    out="$(times_case "${k%|*}" "${k#*|}" 1.000000001 1.000000001 "$B/two")"
    [[ "$out" == *'does not preserve device/inode'*'rc=0' && "$out" != *ERROR* ]] && pass "by the times: they do not arrive ([$k]): noted and skipped, as before" || fail "by the times: they do not arrive ([$k]) (got: $(said))"
  done
  : > "$RUN/times"
  # shellcheck source=/dev/null
  out="$( { set -euo pipefail; source "$fn"; AI_LAUNCHER_ANCHOR=1:1 verify_launcher_mounts; printf 'rc=%s\n' "$?"; } 2>&1 )"
  [[ "$out" == *'does not preserve device/inode'*'rc=0' ]] && pass "by the times: an empty list: noted and skipped" || fail "by the times: an empty list (got: $(said))"
  mkdir -p "$B/$evil"
  out="$(times_case "$began" "$listed" 1.000000001 1.000000001 "$B/$evil")"; line="$(grep 'is not the directory it was checked as' <<<"$out")"
  [[ "$line" == *"/p?]0;PWNED??[2K?x?y?z is not"* ]] && ! LC_ALL=C grep -q $'[\x01-\x1f\x7f]' <<<"$line" \
    && pass "by the times: a destination is printed with its control characters replaced" || fail "by the times: control characters (got: $(od -c <<<"$line" | head -3 | tr '\n' ' '))"
  # Where the numbers do arrive they decide alone, as ever, and their refusal does not name the setting.
  printf '%s\0' "$began" "$listed" 1.000000001 1.000000001 "$B/two" > "$RUN/times"
  for k in 0 1; do
    read -r dev ino < <(p_dev_ino "$B/two"); printf '%s\0%s\0%s\0' "$dev" "$((ino + k))" "$B/two" > "$RUN/manifest"
    # shellcheck source=/dev/null
    out="$( { set -euo pipefail; source "$fn"; AI_LAUNCHER_ANCHOR="$(p_dev_ino "$RUN" | tr ' ' ':')" verify_launcher_mounts; printf 'rc=%s\n' "$?"; } 2>&1 )"
    if (( k )); then [[ "$out" == *'refusing to'* && "$out" != *SANDBOX_MOUNT_TIME_CHECK* ]]; else [[ "$out" == rc=0 ]]; fi \
      && pass "where the numbers arrive, nothing goes by the times (off by $k)" || fail "where the numbers arrive, off by $k (got: $(said))"
  done
fi

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
