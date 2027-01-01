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
# serves -c by asking the native -f for the same fields (%d, %i, and when it was last changed), so what is tested
# is the function's decision, not the host's userland.
if [[ "$_P_STAT_GNU" != "1" ]]; then
  REAL_STAT="$(command -v stat)"
  mkdir -p "$TMP/statbin"
  cat > "$TMP/statbin/stat" <<SHIM
#!/usr/bin/env bash
if [[ "\$1" == -c ]]; then shift; fmt="\${1//%.9Z/%.9Fc}"; shift; exec "$REAL_STAT" -f "\$fmt" "\$@"; fi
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
# (One by one: tests/falsify/derive-targets.sh knows by a line like these which functions a test runs.)
{ awk '/^launcher_only_mounts\(\) \(/,/^\)$/' "$ENGINE/entrypoint.sh"
  awk '/^verify_launcher_mounts\(\) \{/,/^}$/' "$ENGINE/entrypoint.sh"; } | sed "s#/run/ai-launcher#$RUN#g" > "$fn"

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

# 8) Where the numbers do not arrive, as from a Mac, each mount goes by when it was last changed
# (/run/ai-launcher/times: that of the manifest, and then for each mount its own, those of some of the
# things in it, and its destination).
# The manifest here is wrong throughout: nothing may go by it once the anchor's numbers did not arrive.
changed() { LC_ALL=C stat -c '%.9Z' "$1"; }
later() { printf '%s.%s' "$(( ${1%.*} + 1 ))" "${1#*.}"; }
near() { printf '%s%s' "${1%?}" "$(( (${1: -1} + 1) % 10 ))"; }   # a nanosecond off
said() { tr '\n' ' ' <<<"$out"; }
# times_case <the manifest's> [<when> <things> <destination>]...: with numbers that did not arrive, or with $ANCHOR. Every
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
      # GONE: this one is there when it is asked for its time, and not any more when for its number.
      [[ "$2" != %d:%i || "${!#}" != "${GONE:-}" ]] || return 1
      if [[ "${!#}" == "${LATE:-}" && ! -e "$TMP/late" ]]; then : > "$TMP/late"; printf 'last changed at 1.000000001\n'
      else command stat "$@"; fi
    }
    AI_LAUNCHER_ANCHOR="${ANCHOR:-999999:999999}" AI_LAUNCHER_LIST="${LIST:-}" verify_launcher_mounts
    printf 'rc=%s\n' "$?" ) 2>&1
}
passes() { [[ "$out" == rc=0 ]] && pass "by the times: $1" || fail "by the times: $1 (got: $(said))"; }   # and with not a word
refuses() { [[ "$out" == *"ERROR: $2 is not the directory it was checked as (expected last changed at "*'refusing to'* && "$out" != *'rc=0'* ]] && pass "by the times: $1" || fail "by the times: $1 (got: $(said))"; }
waits() { [[ "$(cat "$TMP/slept")" == "$1" ]] && pass "  … $2" || fail "  … $2 (waited: [$(tr '\n' ' ' < "$TMP/slept")])"; }
rm -rf "$RUN" "$TMP/b"; mkdir -p "$RUN" "$TMP/b/one/sub" "$TMP/b/two" "$TMP/b/empty"; printf '0\0000\0%s\0' "$TMP/b/one" > "$RUN/manifest"
B="$TMP/b"; for f in one/a one/b-c_d.e two/a two/b-c_d.e file; do sleep 0.02; : > "$B/$f"; done
listed="$(changed "$RUN/manifest")"
if [[ ! "$listed $(changed "$B/one")" =~ ^[1-9][0-9]*\.[0-9]{9}\ [1-9][0-9]*\.[0-9]{9}$ ]]; then
  printf 'SKIP: the checks by the times: this disk does not say exactly when a folder was changed (%s)\n' "$listed"
else
  one="$(changed "$B/one")" a="$(changed "$B/one/a")" b="$(changed "$B/one/b-c_d.e")" sub="$(changed "$B/one/sub")"; things="a=$a,b-c_d.e=$b,sub=$sub"
  file="$(changed "$B/file")" empty="$(changed "$B/empty")"
  out="$(times_case "$listed" "$one" "$things" "$B/one" "$file" - "$B/file" "$empty" - "$B/empty")"; passes "two folders and a file that were not changed since"
  waits "" "at the first look"; [[ ! -e "$TMP/locale" ]] && pass "  … and each time is asked for in the C locale" || fail "  … a time was asked for in another locale"
  # Somebody made a file in an honest folder meanwhile: its own time is another one, those of the things in it are not.
  out="$(times_case "$listed" "$(near "$one")" "$things" "$B/one")"; passes "a folder that was changed since, with things in it that were not"; waits "" "at the first look, too"
  for k in "a=$(later "$a"),b-c_d.e=$b,sub=$(later "$sub")" "gone=$a,sub=$sub" "sub=$sub" "x,=,sub=$sub"; do
    out="$(times_case "$listed" "$(later "$one")" "$k" "$B/one")"; passes "  … one of them is enough (${k//[0-9.]/})"
  done
  out="$(times_case "$listed" - "$things" "$B/one")"; passes "  … also where the folder's own time was not to be had"
  # Another folder in its place, with the same names in it: no time is the same, since nobody can set one.
  out="$(times_case "$listed" "$one" "$things" "$B/two")"; refuses "another folder, with things of the same names" "$B/two"; waits 2 "after a second look two seconds later"
  [[ "$out" == *"(expected last changed at $one, got last changed at $(changed "$B/two"))."* ]] && pass "  … and it says what it saw" || fail "  … what it saw (got: $(said))"
  out="$(times_case "$listed" "$(near "$one")" "a=$(near "$a"),b-c_d.e=$(near "$b"),sub=$(near "$sub")" "$B/one")"; refuses "each time a nanosecond off" "$B/one"
  out="$(times_case "$listed" "$(later "$one")" "a=$b,b-c_d.e=$sub,sub=$a" "$B/one")"; refuses "the times of other things in it" "$B/one"
  out="$(times_case "$listed" "$(later "$one")" - "$B/one")"; refuses "changed since, and nothing in it is known" "$B/one"
  # Docker Desktop changes a folder that something is mounted into. One in which there was nothing but such mounts ("mounts")
  # is known by that: as empty as it was, but for them.
  mkdir -p "$B/holder/launcher" "$B/holder/.hidden"; holder="$(changed "$B/holder")"
  held=("$(later "$holder")" mounts "$B/holder" "$(changed "$B/holder/launcher")" - "$B/holder/launcher" "$(changed "$B/holder/.hidden")" - "$B/holder/.hidden")
  out="$(times_case "$listed" "${held[@]}")"; passes "changed since, and nothing is in it but what is mounted there"; waits "" "at the first look, too"
  out="$(times_case "$listed" - "${held[@]:1}")"; passes "  … also where its own time was not to be had"
  out="$(times_case "$listed" "$(later "$empty")" mounts "$B/empty")"; passes "  … or nothing at all"
  out="$(times_case "$listed" "${held[@]:0:6}")"; refuses "  … but not with a folder in it that is no mount of this launch" "$B/holder"
  for k in x .x "a b" 'a]b' $'a\nb'; do
    : > "$B/holder/$k"; out="$(times_case "$listed" "${held[@]}")"; rm -f "$B/holder/$k"; refuses "  … nor with a file in it ($(printf %q "$k"))" "$B/holder"
  done
  ln -s nowhere "$B/holder/link"; out="$(times_case "$listed" "${held[@]}")"; rm -f "$B/holder/link"; refuses "  … nor with a link in it that leads nowhere" "$B/holder"
  out="$(times_case "$listed" "$(later "$file")" mounts "$B/file")"; refuses "  … nor where it is no folder" "$B/file"
  out="$(times_case "$listed" "$(later "$file")" = "$B/file")"; refuses "  … nor by a thing with no name and no time" "$B/file"
  out="$(times_case "$listed" "$(later "$one")" mounts "$B/one")"; refuses "  … nor another folder, with something in it" "$B/one"
  out="$(times_case "$listed" "$(later "$file")" - "$B/file")"; refuses "a file that was changed since" "$B/file"
  out="$(times_case "$listed" - "a=$(later "$a")" "$B/one")"; refuses "nothing known of it but one thing, and that is another one" "$B/one"
  out="$(times_case "$listed" "$one" "$things" "$B/none")"; [[ "$out" == *'got none)'* ]] && refuses "one that is not there" "$B/none" || fail "by the times: one that is not there (got: $(said))"
  [[ "$out" == *'If no other container runs: docs/troubleshooting.md, "is not the directory it was checked as"'* ]] && pass "by the times: the refusal names the page" || fail "by the times: the refusal names the page (got: $(said))"
  # What the container sees of a change is up to a second old.
  out="$(LATE="$B/file" times_case "$listed" "$file" - "$B/file")"; passes "the last change arrives late: the second look sees it"; waits 2 "after two seconds"
  out="$(times_case "$listed" 1.000000001 - "$B/two" 1.000000001 - "$B/empty" "$file" - "$B/file")"
  refuses "two that are something else" "$B/two"; refuses "  … and both are named" "$B/empty"; waits 2 "after one wait for all"
  [[ "$out" != *"$B/file"* ]] && pass "  … and the good one is not" || fail "  … and the good one is not (got: $(said))"
  # A disk that does not say it exactly: nobody can tell, so it is said and the launch goes on.
  out="$(times_case "$listed" - - "$B/two" "$one" "$things" "$B/one" - - "$B/empty")"
  [[ "$out" == *'NOTE: 2 of the launcher mounts are not verified'*'rc=0' && "$out" != *ERROR* ]] && pass "by the times: those whose disk does not say it are counted in a NOTE" || fail "by the times: those whose disk does not say it (got: $(said))"
  out="$(times_case "$listed" - - "$B/two" 1.000000001 - "$B/empty")"; refuses "  … and another one that is something else refuses all the same" "$B/empty"
  # Docker Desktop on a Mac passes on the inode, though not the device: then that has to be right as well, for
  # what is on the disk of the verify directory. (Its device is 77 on the Mac here, and another one in there.)
  ino_of() { local id; id="$(p_dev_ino "$1")"; printf '%s' "${id#* }"; }
  numbered() { printf '%s\0' "$@" > "$RUN/manifest"; listed="$(changed "$RUN/manifest")"; }           # <device> <inode> <destination>...
  by_number() { [[ "$out" == *"ERROR: $2 is not the directory it was checked as (expected the number $3, got the number $4)"*'refusing to'* && "$out" != *'rc=0'* ]] && pass "by the number: $1" || fail "by the number: $1 (got: $(said))"; }
  ANCHOR="77:$(ino_of "$RUN")" LIST="$(ino_of "$RUN/manifest")"
  numbered 77 "$(ino_of "$B/one")" "$B/one" 77 "$(ino_of "$B/file")" "$B/file" 77 "$(ino_of "$B/empty")" "$B/empty"
  out="$(times_case "$listed" "$one" "$things" "$B/one" "$file" - "$B/file" "$(later "$empty")" mounts "$B/empty")"; passes "with the right numbers besides"
  out="$(times_case "$listed" "$one" "$things" "$B/two")"; refuses "with the right numbers, and none for that one: another folder" "$B/two"
  numbered 77 "$(ino_of "$B/two")" "$B/one"
  out="$(times_case "$listed" "$one" "$things" "$B/one")"; by_number "another folder with the same time is refused, and named" "$B/one" "$(ino_of "$B/two")" "$(ino_of "$B/one")"; waits "" "at once"
  out="$(times_case "$listed" "$(later "$one")" "sub=$sub" "$B/one")"; by_number "  … and with a thing in it that has the same time" "$B/one" "$(ino_of "$B/two")" "$(ino_of "$B/one")"
  [[ "$out" == *'If no other container runs: docs/troubleshooting.md, "is not the directory it was checked as"'* ]] && pass "by the number: the refusal names the page" || fail "by the number: the refusal names the page (got: $(said))"
  numbered 77 "$(ino_of "$B/two")" "$B/empty"
  out="$(times_case "$listed" "$(later "$empty")" mounts "$B/empty")"; by_number "  … and one that is as empty" "$B/empty" "$(ino_of "$B/two")" "$(ino_of "$B/empty")"
  numbered 77 "$(ino_of "$B/one")" "$B/one"
  out="$(times_case "$listed" "$(later "$one")" - "$B/one")"; refuses "with the right number, but another time: refused as before" "$B/one"
  out="$(GONE="$B/one" times_case "$listed" "$one" "$things" "$B/one")"; by_number "one that is gone before it can be asked for its number: refused, and not without a word" "$B/one" "$(ino_of "$B/one")" ""
  # A single file by its number only where that of the manifest arrives, too.
  numbered 77 "$(ino_of "$B/two")" "$B/file"
  out="$(times_case "$listed" "$file" - "$B/file")"; by_number "another file with the same time" "$B/file" "$(ino_of "$B/two")" "$(ino_of "$B/file")"
  for k in "" "1$LIST"; do out="$(LIST="$k" times_case "$listed" "$file" - "$B/file")"; passes "with the number of another file, where that of the manifest is $([[ -n "$k" ]] && echo another one in here || echo not told)"; done
  out="$(GONE="$RUN/manifest" times_case "$listed" "$file" - "$B/file")"; passes "  … or cannot be asked for"
  numbered 77 "$(ino_of "$B/two")" "$B/one"
  out="$(LIST="" times_case "$listed" "$one" "$things" "$B/one")"; by_number "  … but a folder is refused there" "$B/one" "$(ino_of "$B/two")" "$(ino_of "$B/one")"
  # Where no time was to be had, the number decides alone.
  numbered 77 "$(ino_of "$B/one")" "$B/one" 77 "$(ino_of "$B/two")" "$B/empty" 78 "$(ino_of "$B/two")" "$B/two"
  out="$(times_case "$listed" - - "$B/one")"; passes "with no time, and the right number"; waits "" "at once"
  out="$(times_case "$listed" - - "$B/empty")"; by_number "with no time, and another number" "$B/empty" "$(ino_of "$B/two")" "$(ino_of "$B/empty")"
  out="$(times_case "$listed" - - "$B/two" - - "$B/one")"; [[ "$out" == *'NOTE: 1 of the launcher mounts are not verified'*'rc=0' && "$out" != *ERROR* ]] && pass "by the number: one of another disk that has no time is counted in the NOTE" || fail "by the number: one of another disk with no time (got: $(said))"
  # From another disk, or where nobody could say it at the launch: by the time alone, as before.
  numbered 78 "$(ino_of "$B/two")" "$B/one" 0 0 "$B/file"
  out="$(times_case "$listed" "$one" "$things" "$B/one" "$file" - "$B/file")"; passes "with the number of one on another disk, and of one that has none"
  # Nor does any number count where that of the verify directory does not arrive.
  numbered 77 "$(ino_of "$B/two")" "$B/one"; ANCHOR="77:1$(ino_of "$RUN")"   # (that of the manifest is right)
  out="$(times_case "$listed" "$one" "$things" "$B/one")"; passes "with numbers that are others in here"
  ANCHOR="" LIST=""; printf '0\0000\0%s\0' "$B/one" > "$RUN/manifest"; listed="$(changed "$RUN/manifest")"
  # The manifest's own says whether such times arrive here at all.
  for k in "$(near "$listed")" "$(later "$listed")" "${listed%.*}" "" x -; do
    out="$(times_case "$k" 1.000000001 - "$B/two")"
    [[ "$out" == *'does not preserve device/inode'*'rc=0' && "$out" != *ERROR* ]] && pass "by the times: they do not arrive ([$k]): noted and skipped, as before" || fail "by the times: they do not arrive ([$k]) (got: $(said))"
  done
  : > "$RUN/times"
  # shellcheck source=/dev/null
  out="$( { set -euo pipefail; source "$fn"; AI_LAUNCHER_ANCHOR=1:1 verify_launcher_mounts; printf 'rc=%s\n' "$?"; } 2>&1 )"
  [[ "$out" == *'does not preserve device/inode'*'rc=0' ]] && pass "by the times: an empty list: noted and skipped" || fail "by the times: an empty list (got: $(said))"
  mkdir -p "$B/$evil"
  out="$(times_case "$listed" 1.000000001 - "$B/$evil")"; line="$(grep 'is not the directory it was checked as' <<<"$out")"
  [[ "$line" == *"/p?]0;PWNED??[2K?x?y?z is not"* ]] && ! LC_ALL=C grep -q $'[\x01-\x1f\x7f]' <<<"$line" \
    && pass "by the times: a destination is printed with its control characters replaced" || fail "by the times: control characters (got: $(od -c <<<"$line" | head -3 | tr '\n' ' '))"
  # Where the numbers do arrive they decide alone, as ever, and their refusal does not name that page.
  printf '%s\0' "$listed" 1.000000001 - "$B/two" > "$RUN/times"
  for k in 0 1; do
    read -r dev ino < <(p_dev_ino "$B/two"); printf '%s\0%s\0%s\0' "$dev" "$((ino + k))" "$B/two" > "$RUN/manifest"
    # shellcheck source=/dev/null
    out="$( { set -euo pipefail; source "$fn"; AI_LAUNCHER_ANCHOR="$(p_dev_ino "$RUN" | tr ' ' ':')" verify_launcher_mounts; printf 'rc=%s\n' "$?"; } 2>&1 )"
    if (( k )); then [[ "$out" == *'refusing to'* && "$out" != *troubleshooting.md* ]]; else [[ "$out" == rc=0 ]]; fi \
      && pass "where the numbers arrive, nothing goes by the times (off by $k)" || fail "where the numbers arrive, off by $k (got: $(said))"
  done
fi

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
