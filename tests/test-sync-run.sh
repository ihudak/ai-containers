#!/usr/bin/env bash
# Whole runs of sync-to-projects.sh, as a user runs it: an engine copy with its
# own projects.conf, every run `bash "$E/sync-to-projects.sh"`. What a sync does
# to one project is tests/test-sync-project.sh's (it sources the script); this
# file is what the run as a whole says and exits with.
#
# Every run is bounded by p_timeout, and a run past it is SCAFFOLD-FAILED, never
# FAIL: under tests/falsify/run.sh a FAIL: line is a kill and SCAFFOLD-FAILED:
# is UNPROVEN (docs/testing.md), and a damaged read loop that never ends has
# failed no assertion.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
source "$TESTS_HERE/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"; }' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
unset XDG_CONFIG_HOME
export GIT_CONFIG_GLOBAL="$TMP/home/.gitconfig" GIT_CONFIG_NOSYSTEM=1

E="$TMP/engine"; mkdir -p "$E"
rsync -a --exclude='.git' --exclude='tests' --exclude='docs' --exclude='projects.conf' "$REPO_DIR/" "$E/"

# run_sync TMPDIR [ARG] — one whole run with that TMPDIR; sets out and rc. It
# runs the engine copy E, or RUN_E when that is set.
run_sync() {
  out="$(p_timeout 120 env TMPDIR="$1" bash "${RUN_E:-$E}/sync-to-projects.sh" ${2:+"$2"} 2>&1)"; rc=$?
  if (( rc == 124 )); then
    printf 'SCAFFOLD-FAILED: a sync ran past 120 s\n'; exit 1
  fi
}

# mkproj NAME — a project with a .ai-containers holding this engine's sandbox.conf.
mkproj() {
  mkdir -p "$TMP/$1/.ai-containers"
  cp "$E/sandbox.conf" "$TMP/$1/.ai-containers/sandbox.conf"
}

# ── PRJ-22: no temporary directory ends the run before any project ────────────
# It ended the run at the first project with a sandbox.conf instead, its later
# projects never synced and no INCOMPLETE said.
mkproj pa; mkproj pb
printf '%s\n%s\n' "$TMP/pa" "$TMP/pb" > "$E/projects.conf"
# By a mktemp that fails, and one that says nothing, and that all is well: a Mac's goes past a TMPDIR
# that is not there (TST-78).
for how in 1 0; do
  mkdir "$E/no-mktemp"; printf '#!/bin/sh\nexit %s\n' "$how" > "$E/no-mktemp/mktemp"; chmod +x "$E/no-mktemp/mktemp"
  out="$(p_timeout 120 env PATH="$E/no-mktemp:$PATH" TMPDIR="$TMP" bash "$E/sync-to-projects.sh" 2>&1)"; rc=$?; rm -rf "${E:?}/no-mktemp"
  [[ $rc -eq 1 && "$out" == *"ERROR: cannot make a temporary directory; no project was synced"* \
     && "$out" != *"Syncing"* && ! -e "$TMP/pa/.ai-containers/sandbox.sh" && ! -e "$TMP/pb/.ai-containers/sandbox.sh" ]] \
    && pass "PRJ-22: with no temporary directory the run exits 1 before any project (mktemp ends with $how)" \
    || fail "PRJ-22: with no temporary directory (mktemp ends with $how; rc=$rc): $out"
done
run_sync "$TMP"
[[ $rc -eq 0 && -f "$TMP/pa/.ai-containers/sandbox.sh" && -f "$TMP/pb/.ai-containers/sandbox.sh" ]] \
  && pass "  … and with one, the same two projects are synced" \
  || fail "  … and with one, the same two projects are synced (rc=$rc): $out"
[[ -z "$(ls -A "$TMP" | command grep -v -x -E 'home|engine|pa|pb')" ]] \
  && pass "  … and the run leaves nothing in TMPDIR" \
  || fail "  … the run left in TMPDIR: $(ls -A "$TMP" | command grep -v -x -E 'home|engine|pa|pb' | tr '\n' ' ')"

# ── PRJ-22: a command that fails inside one project ends that project only ────
# Under set -e a failure in a project's sync (here conf_set_version's bare
# `mktemp`; a hook's exit 1 or a full disk alike) ended the whole run, the
# projects after it never synced and no INCOMPLETE said.
MS="$TMP/mktemp-shim"; mkdir -p "$MS"
printf '#!/bin/sh\n[ "$#" -eq 0 ] && exit 1\nexec "%s" "$@"\n' "$(command -v mktemp)" > "$MS/mktemp"; chmod +x "$MS/mktemp"
mkproj pc; mkdir -p "$TMP/pd/.ai-containers"
printf '%s\n%s\n' "$TMP/pc" "$TMP/pd" > "$E/projects.conf"
out="$(p_timeout 120 env PATH="$MS:$PATH" TMPDIR="$TMP" bash "$E/sync-to-projects.sh" 2>&1)"; rc=$?
(( rc == 124 )) && { printf 'SCAFFOLD-FAILED: a sync ran past 120 s\n'; exit 1; }
[[ $rc -eq 1 && "$out" == *"ERROR: the sync of $TMP/pc stopped at a command that failed"* \
   && "$out" == *"INCOMPLETE"* && -f "$TMP/pd/.ai-containers/sandbox.sh" ]] \
  && pass "PRJ-22: a command that fails in one project's sync ends that project, and the next is synced" \
  || fail "PRJ-22: a command that fails in one project's sync (rc=$rc): $out"
cmp -s "$TMP/pc/.ai-containers/sandbox.conf" "$E/sandbox.conf" \
  && pass "  … and leaves its sandbox.conf as it was" \
  || fail "  … its sandbox.conf changed: $(diff "$E/sandbox.conf" "$TMP/pc/.ai-containers/sandbox.conf" | head -5)"
[[ "$out" == *"1 error(s); see the ERROR lines above."* ]] \
  && pass "  … and the run counts it" || fail "  … and the run counts it: $out"

# ── What a whole run says and exits with ───────────────────────────────────────
# sect NAME — what the last run said for $TMP/NAME, from its `Syncing →` line
# to the next project's.
sect() { awk -v d="Syncing → $TMP/$1/.ai-containers" '/^Syncing → / { on = ($0 == d); next } on' <<<"$out"; }

# projects.conf: a comment line is no project, a blank line ends nothing, and a
# last line with no newline is read. Each project synced cleanly says OK.
mkproj pe; mkproj pf
printf '# a comment\n%s\n\n%s' "$TMP/pe" "$TMP/pf" > "$E/projects.conf"
run_sync "$TMP"
[[ $rc -eq 0 && -f "$TMP/pe/.ai-containers/sandbox.sh" && -f "$TMP/pf/.ai-containers/sandbox.sh" ]] \
  && pass "projects.conf: past a blank line, a last line with no newline is synced too" \
  || fail "projects.conf with a blank line and no final newline (rc=$rc): $out"
[[ "$out" != *"SKIP  #"* && "$out" != *"No projects registered"* ]] \
  && pass "  … a comment line is no project, and a list of projects is not called empty" \
  || fail "  … a comment line, or the count (rc=$rc): $out"
[[ "$(sect pe)" == *$'\n  OK'* && "$(sect pf)" == *$'\n  OK'* && "$out" != *INCOMPLETE* ]] \
  && pass "  … and each project synced cleanly says OK, none INCOMPLETE" \
  || fail "  … OK for each project (rc=$rc): $out"
printf '# nothing here\n\n' > "$E/projects.conf"
run_sync "$TMP"
[[ $rc -eq 0 && "$out" == *"No projects registered in projects.conf."* ]] \
  && pass "a projects.conf of comments says no project is registered" \
  || fail "a projects.conf of comments (rc=$rc): $out"
rm -f "$E/projects.conf"
run_sync "$TMP"
[[ $rc -eq 1 && "$out" == *"ERROR: projects.conf not found."* ]] \
  && pass "no projects.conf: exit 1, saying so" || fail "no projects.conf (rc=$rc): $out"
run_sync "$TMP" "$TMP/no-such-project"
[[ $rc -eq 1 && "$out" == *"ERROR: path does not exist: $TMP/no-such-project"* ]] \
  && pass "a path that does not exist: exit 1, saying so" || fail "a path that does not exist (rc=$rc): $out"

# A project whose write fails is INCOMPLETE, not OK, and the run exits 1, here
# with its path on the command line.
mkproj pw; mkdir "$TMP/pw/.ai-containers/sandbox.sh"
run_sync "$TMP" "$TMP/pw"
# The run names the path as `cd` and `pwd` spell it: a TMPDIR written with
# `/./` (the symlinked-TMPDIR arm) is spelled without it.
[[ $rc -eq 1 && "$out" == *"ERROR: could not write $(cd "$TMP" && pwd)/pw/.ai-containers/sandbox.sh"* \
   && "$out" == *"  INCOMPLETE (see ERROR above)"* && "$out" != *$'\n  OK'* ]] \
  && pass "a project whose write fails is INCOMPLETE and the run exits 1" \
  || fail "a project whose write fails (rc=$rc): $out"

# A project synced before is synced again, OK: one that already has its
# sandbox.env, and one whose sandbox.conf lacks a key the engine's has, which
# the run adds. Every sync after a project's first is such a sync: a helper that
# returns non-zero there ends that project's sync under sync_one's set -e, and a
# write reported as failed makes it INCOMPLETE. Nothing ran a whole sync of
# either, and the tests that source the script ended, under the errexit it
# turns on, without saying why (bugs review TST-66). Each project is the one
# line of projects.conf, so the run spells it as sect() does.
mkproj ps; printf 'IMAGE_NAME=ps-image\n' > "$TMP/ps/.ai-containers/sandbox.env"
printf '%s\n' "$TMP/ps" > "$E/projects.conf"
run_sync "$TMP"
[[ $rc -eq 0 && "$(sect ps)" == *$'\n  OK'* && "$out" != *ERROR* \
   && "$(cat "$TMP/ps/.ai-containers/sandbox.env")" == 'IMAGE_NAME=ps-image' ]] \
  && pass "a project that already has its sandbox.env is synced OK, the file as it was" \
  || fail "a project that already has its sandbox.env (rc=$rc): $out"
mkproj pu
key="$(command grep -a -m1 -E '^[a-z][a-z0-9-]*=' "$E/sandbox.conf" | cut -d= -f1)"
command grep -a -v -E "^${key}=" "$E/sandbox.conf" > "$TMP/pu/.ai-containers/sandbox.conf"
printf '%s\n' "$TMP/pu" > "$E/projects.conf"
run_sync "$TMP"
[[ -n "$key" && $rc -eq 0 && "$(sect pu)" == *$'\n  OK'* && "$out" != *ERROR* \
   && -n "$(command grep -a -E "^${key}=" "$TMP/pu/.ai-containers/sandbox.conf")" ]] \
  && pass "a project whose sandbox.conf lacks the key '$key' gets it, and is synced OK" \
  || fail "a project whose sandbox.conf lacks the key '$key' (rc=$rc): $out"

# The engine copy is checked before any project: a CRLF file ends the run.
cp -p "$E/allowlist-domains.d/base.txt" "$TMP/base.txt.bak"
printf 'example.com\r\n' >> "$E/allowlist-domains.d/base.txt"
printf '%s\n' "$TMP/pe" > "$E/projects.conf"
run_sync "$TMP"
cp -p "$TMP/base.txt.bak" "$E/allowlist-domains.d/base.txt"
[[ $rc -eq 1 && "$out" == *"allowlist-domains.d/base.txt"* && "$out" != *"Syncing"* ]] \
  && pass "a CRLF file in the engine copy ends the run before any project, naming it" \
  || fail "a CRLF file in the engine copy (rc=$rc): $out"

# A project that cannot be synced at all is that project's one ERROR, and the
# next is synced.
mkdir -p "$TMP/pl"; ln -s "$TMP/pe/.ai-containers" "$TMP/pl/.ai-containers"
printf '%s\n%s\n' "$TMP/pl" "$TMP/pf" > "$E/projects.conf"
run_sync "$TMP"
[[ $rc -eq 1 && "$out" == *"ERROR: $TMP/pl/.ai-containers is a link; not synced."* \
   && "$(sect pf)" == *$'\n  OK'* && "$(command grep -c '^ERROR: ' <<<"$out")" == 1 && "$out" == *"1 error(s)"* ]] \
  && pass "a .ai-containers that is a link is that project's one ERROR, and the next is synced" \
  || fail "a .ai-containers that is a link (rc=$rc): $out"
if [[ "$(id -u)" == 0 ]]; then
  printf 'SKIP: a .ai-containers that cannot be opened (root opens it all the same)\n'
else
  mkproj pz; chmod 000 "$TMP/pz/.ai-containers"
  printf '%s\n%s\n' "$TMP/pz" "$TMP/pf" > "$E/projects.conf"
  run_sync "$TMP"
  chmod 755 "$TMP/pz/.ai-containers"
  [[ $rc -eq 1 && "$out" == *"ERROR: cannot hold $TMP/pz/.ai-containers open; not synced"* \
     && "$(sect pf)" == *$'\n  OK'* && "$(command grep -c '^ERROR: ' <<<"$out")" == 1 && "$out" == *"1 error(s)"* ]] \
    && pass "a .ai-containers that cannot be opened is that project's one ERROR, and the next is synced" \
    || fail "a .ai-containers that cannot be opened (rc=$rc): $out"
fi

# A sandbox.conf or a runme.sh that is a link is named and left as it is, and the
# project is still synced, OK.
mkproj pk; mkproj pr
printf 'x=1\n' > "$TMP/conf-target"
rm -f "$TMP/pk/.ai-containers/sandbox.conf"; ln -s "$TMP/conf-target" "$TMP/pk/.ai-containers/sandbox.conf"
printf '#!/usr/bin/env bash\nexec ./runme.sh "$@"\n' > "$TMP/runme-target"
ln -s "$TMP/runme-target" "$TMP/pr/.ai-containers/runme.sh"
ck="$(cksum < "$TMP/conf-target")"; cr="$(cksum < "$TMP/runme-target")"
printf '%s\n%s\n' "$TMP/pk" "$TMP/pr" > "$E/projects.conf"
run_sync "$TMP"
[[ $rc -eq 0 && "$(sect pk)" == *"NOTE: sandbox.conf is a link, not a regular file, or too large to read, so it is not reconciled"* \
   && "$(sect pk)" == *$'\n  OK'* && "$(cksum < "$TMP/conf-target")" == "$ck" ]] \
  && pass "a sandbox.conf that is a link is named and left, and the project is still OK" \
  || fail "a sandbox.conf that is a link (rc=$rc): $(sect pk)"
[[ $rc -eq 0 && "$(sect pr)" == *"NOTE: runme.sh is a link or not a regular file, so it is not regenerated"* \
   && "$(sect pr)" == *$'\n  OK'* && "$(cksum < "$TMP/runme-target")" == "$cr" ]] \
  && pass "a runme.sh that is a link is named and left, and the project is still OK" \
  || fail "a runme.sh that is a link (rc=$rc): $(sect pr)"

# An edited runme.sh is kept and gets the legacy repairs: a ./runme.sh
# self-call outside a comment repointed, `unset CDPATH` added just before the cd
# line. One that needs neither is left as it is, not rewritten.
for p in p-self p-unset p-nocd p-cd; do mkproj "$p"; done
cat > "$TMP/p-self/.ai-containers/runme.sh" <<'SELF_EOF'
#!/usr/bin/env bash
# my own launcher
# SANDBOX_MODE=restricted ./runme.sh
exec ./runme.sh "$@"
SELF_EOF
cat > "$TMP/p-unset/.ai-containers/runme.sh" <<'UNSET_EOF'
#!/usr/bin/env bash
# my own launcher
unset CDPATH
cd "$(dirname "${BASH_SOURCE[0]}")"
exec ./sandbox.sh "$@"
UNSET_EOF
cat > "$TMP/p-nocd/.ai-containers/runme.sh" <<'NOCD_EOF'
#!/usr/bin/env bash
# my own launcher
exec ./sandbox.sh "$@"
NOCD_EOF
cat > "$TMP/p-cd/.ai-containers/runme.sh" <<'CD_EOF'
#!/usr/bin/env bash
# my own launcher
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
exec ./sandbox.sh "$@"
CD_EOF
iu="$(p_dev_ino "$TMP/p-unset/.ai-containers/runme.sh")"; cu="$(cksum < "$TMP/p-unset/.ai-containers/runme.sh")"
in="$(p_dev_ino "$TMP/p-nocd/.ai-containers/runme.sh")"; cn="$(cksum < "$TMP/p-nocd/.ai-containers/runme.sh")"
printf '%s\n' "$TMP/p-self" "$TMP/p-unset" "$TMP/p-nocd" "$TMP/p-cd" > "$E/projects.conf"
run_sync "$TMP"
rs="$TMP/p-self/.ai-containers/runme.sh"
# shellcheck disable=SC2016  # launcher lines, compared as text
[[ $rc -eq 0 && "$(sed -n 4p "$rs")" == 'exec ./sandbox.sh "$@"' && "$(sed -n 3p "$rs")" == '# SANDBOX_MODE=restricted ./runme.sh' \
   && "$(sect p-self)" == *"NOTE: runme.sh is not a launcher project-init.sh generated, or it was edited"* ]] \
  && pass "an edited runme.sh is kept, its ./runme.sh self-call repointed and its comment left" \
  || fail "an edited runme.sh with a ./runme.sh self-call (rc=$rc): $(sect p-self) | $(cat "$rs")"
[[ "$(sect p-self)" != *"could not repoint"* ]] \
  && pass "  … and no NOTE says the repoint failed" || fail "  … a NOTE says the repoint failed: $(sect p-self)"
[[ "$(p_dev_ino "$TMP/p-unset/.ai-containers/runme.sh")" == "$iu" && "$(cksum < "$TMP/p-unset/.ai-containers/runme.sh")" == "$cu" ]] \
  && pass "an edited runme.sh with no self-call and with \`unset CDPATH\` is not rewritten" \
  || fail "an edited runme.sh with no self-call and with \`unset CDPATH\` was rewritten: $(sect p-unset)"
[[ "$(sect p-nocd)" != *'Added `unset CDPATH`'* && "$(cksum < "$TMP/p-nocd/.ai-containers/runme.sh")" == "$cn" \
   && "$(p_dev_ino "$TMP/p-nocd/.ai-containers/runme.sh")" == "$in" ]] \
  && pass "an edited runme.sh with no cd line gets no \`unset CDPATH\`, and is not rewritten" \
  || fail "an edited runme.sh with no cd line: $(sect p-nocd)"
rc_cd="$TMP/p-cd/.ai-containers/runme.sh"
# shellcheck disable=SC2016  # launcher lines, compared as text
[[ "$(sed -n 1p "$rc_cd")" == '#!/usr/bin/env bash' && "$(sed -n 5p "$rc_cd")" == 'unset CDPATH' \
   && "$(sed -n 6p "$rc_cd")" == 'cd "$(dirname "${BASH_SOURCE[0]}")"' && "$(sect p-cd)" == *'Added `unset CDPATH` to runme.sh'* ]] \
  && pass "an edited runme.sh gets \`unset CDPATH\` just before its cd line, its first line kept" \
  || fail "an edited runme.sh with a cd line: $(sect p-cd) | $(cat "$rc_cd")"

# With no launcher-templates/ beside the engine copy, runme.sh is not checked
# against them, and the legacy repairs still run.
E2="$TMP/engine2"; rsync -a --exclude='launcher-templates' --exclude='projects.conf' "$E/" "$E2/"
mkproj pt
printf '#!/usr/bin/env bash\n# my own launcher\nexec ./runme.sh "$@"\n' > "$TMP/pt/.ai-containers/runme.sh"
RUN_E="$E2" run_sync "$TMP" "$TMP/pt"
# shellcheck disable=SC2016  # a launcher line, compared as text
[[ $rc -eq 0 && "$out" == *"NOTE: no launcher-templates/ beside this script; runme.sh is not checked."* \
   && "$(sed -n 3p "$TMP/pt/.ai-containers/runme.sh")" == 'exec ./sandbox.sh "$@"' ]] \
  && pass "with no launcher-templates/, runme.sh is not checked and still gets the legacy repairs" \
  || fail "with no launcher-templates/ (rc=$rc): $out | $(cat "$TMP/pt/.ai-containers/runme.sh")"

# ── A project whose container files lie in a folder of their own ──────────────
# The folder is what is registered and synced. Given the project, the sync says where.
mkproj box; mkdir -p "$TMP/shop"; printf 'SANDBOX_WORKDIR=%s\n' "$TMP/shop" > "$TMP/box/.ai-containers/sandbox.local.env"
printf '%s\n' "$TMP/box" > "$E/projects.conf"
run_sync "$TMP" "$TMP/shop"
# The project as `cd` and `pwd` spell it (see above), the folder as projects.conf has it.
[[ $rc -eq 0 && "$out" == *"SKIP  $(cd "$TMP/shop" && pwd) — its container files are in $TMP/box: give that path"* && ! -e "$TMP/shop/.ai-containers" ]] \
  && pass "a sync of a project says in which folder its container files lie" \
  || fail "a sync of a project says in which folder its container files lie (rc=$rc): $out"
run_sync "$TMP" "$TMP/box"
[[ $rc -eq 0 && -f "$TMP/box/.ai-containers/sandbox.sh" && "$(ls -A "$TMP/shop")" == "" \
   && "$(cat "$TMP/box/.ai-containers/sandbox.local.env")" == "SANDBOX_WORKDIR=$TMP/shop" ]] \
  && pass "  … and one of that folder leaves the project, and the line that names it, as they are" \
  || fail "  … and one of that folder leaves the project, and the line that names it, as they are (rc=$rc): $out"

(( fails == 0 )) || { printf '%d failure(s)\n' "$fails"; exit 1; }
printf 'All sync-run checks passed.\n'
