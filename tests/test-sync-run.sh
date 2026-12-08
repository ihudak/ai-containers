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

# run_sync TMPDIR [ARG] — one whole run with that TMPDIR; sets out and rc.
run_sync() {
  out="$(p_timeout 120 env TMPDIR="$1" bash "$E/sync-to-projects.sh" ${2:+"$2"} 2>&1)"; rc=$?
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
run_sync "$TMP/no-such-dir"
[[ $rc -eq 1 && "$out" == *"ERROR: cannot make a temporary directory; no project was synced"* \
   && "$out" != *"Syncing"* && ! -e "$TMP/pa/.ai-containers/sandbox.sh" && ! -e "$TMP/pb/.ai-containers/sandbox.sh" ]] \
  && pass "PRJ-22: with no temporary directory the run exits 1 before any project" \
  || fail "PRJ-22: with no temporary directory (rc=$rc): $out"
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

(( fails == 0 )) || { printf '%d failure(s)\n' "$fails"; exit 1; }
printf 'All sync-run checks passed.\n'
