#!/usr/bin/env bash
# tests/test-lint-empty-corpus.sh — a lint that scans nothing must not report a
# clean bill of health.
#
# THE EVENT. F58: during a full `run-all.sh`, `git ls-files '*.sh'` returned
# EMPTY with every file present, and the same command was correct seconds later.
# Any check whose whole corpus comes from that one derivation inherits its
# failure — and inherits it as a GREEN, because a loop over nothing finds no
# offenders and the file then says so.
#
# tests/test-array-key-expansion.sh did exactly that until 2026-08-22: with an
# empty `ls-files` it printed its own all-clear — the one naming the plus-guarded
# array-key expansion, spelled out in that file and deliberately NOT here, since
# this file is scanned by the very rule it is describing — and exited 0, having
# examined not one file. Its sibling test-grep-q-pipelines.sh had
# counted since the day it was written, and the two sat side by side in the same
# suite disagreeing about whether that mattered.
#
# So the rule is asserted here rather than left to each file's own care: every
# lint that derives its corpus from git must REFUSE an empty one, and say so
# through the scaffold channel — an empty derivation is the environment, not a
# verdict on the rule.
#
# Cheap by construction: these lints read files and fork nothing heavy, so
# driving all three against a stub costs about a second.
#
# tests/test-falsify-historical.sh is held to the same rule. Its corpus is the
# scratch tree falsify_seed_tree copies from `git ls-files`, and an empty one
# stops it at the seed, before the first of its nine real oracles, so its
# refusal costs a second too (GAP-9). Its GREEN control is not repeated here:
# the suite already runs it against the real corpus, and running it twice
# would add its ~45 s for nothing.
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; trap 'rm -rf "$TMP"' EXIT

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

# Passes everything through EXCEPT `ls-files`, which succeeds with no output —
# the shape F58 observed. A stub that FAILED instead would be a different test:
# the whole point is that git reported success and nothing at all.
real_git="$(command -v git)" || { printf 'SCAFFOLD-FAILED: no git on PATH\n'; exit 1; }
mkdir -p "$TMP/bin"
{ printf '#!/bin/sh\n'
  printf 'for a in "$@"; do [ "$a" = "ls-files" ] && exit 0; done\n'
  printf 'exec %s "$@"\n' "$real_git"
} > "$TMP/bin/git"
chmod +x "$TMP/bin/git"

# Every check whose corpus is `git ls-files`. Adding one here is how the rule
# stays enforced for it; leaving it out is how a green that examined nothing
# ships again.
for t in test-array-key-expansion.sh test-grep-q-pipelines.sh test-bash-floor.sh \
         test-falsify-historical.sh; do
  [[ -f "$TESTS_DIR/$t" ]] || { fail "$t exists to be checked"; continue; }
  out="$(PATH="$TMP/bin:$PATH" bash "$TESTS_DIR/$t" 2>&1)"; rc=$?
  if (( rc == 0 )); then
    fail "$t refuses an empty corpus — it exited 0 having scanned nothing"
    printf '%s\n' "$out" | sed 's/^/     /' | head -4
  elif grep -q '^SCAFFOLD-FAILED:' <<<"$out"; then
    pass "$t refuses an empty corpus, through the scaffold channel"
  else
    # Non-zero is better than green, but a bare failure sends the reader hunting
    # for a defect in the rule when the cause is the environment.
    fail "$t refuses an empty corpus but does not name it as one (no SCAFFOLD-FAILED: line)"
    printf '%s\n' "$out" | grep '^FAIL:' | sed 's/^/     /' | head -3
  fi
done

# ── GAP-10: THE REFUSAL SAYS WHY, SO THE NEXT SIGHTING CAN NAME A CAUSE ──────
# F58's trigger was never found, and both derivations that came back empty threw
# away git's own error (2>/dev/null): a sighting could only say "empty". So each
# refusal now reports what the next one needs to tell causes apart: git's exit
# status (F58 was git saying it succeeded), dir= (whether the directory was still
# there: F64's `dir=n` was a whole directory removed under a running test),
# again= (how many files a second call lists at once: F58's command listed them
# a second later) and the first of what git printed on stderr.
#
# The stub fails ONE call, the first `ls-files`, with exit 128 and a message,
# and hands every later call to the real git: a refusal that kept nothing shows
# none of it, and one that retried nothing shows again=0.
#
# test-bash-floor.sh is one of the two (its `tracked_sh` derivation), and
# test-falsify-historical.sh reaches the other as its first step:
# tests/falsify/run.sh: `falsify_seed_tree()`.
mkdir -p "$TMP/bin-once"
{ printf '#!/bin/sh\n'
  printf 'for a in "$@"; do\n'
  printf '  if [ "$a" = "ls-files" ] && [ ! -e "$GAP10_STATE" ]; then\n'
  printf '    : > "$GAP10_STATE"; echo "fatal: GAP10-PROBE cannot list" >&2; exit 128\n'
  printf '  fi\n'
  printf 'done\n'
  printf 'exec %s "$@"\n' "$real_git"
} > "$TMP/bin-once/git"
chmod +x "$TMP/bin-once/git"
for t in test-bash-floor.sh test-falsify-historical.sh; do
  [[ -f "$TESTS_DIR/$t" ]] || { fail "$t exists to be checked"; continue; }
  rm -f "$TMP/gap10-state"
  out="$(GAP10_STATE="$TMP/gap10-state" PATH="$TMP/bin-once:$PATH" bash "$TESTS_DIR/$t" 2>&1)"; rc=$?
  why="$(grep -m1 -E 'git exit=' <<<"$out")"
  if (( rc != 0 )) && grep -q '^SCAFFOLD-FAILED:' <<<"$out" \
     && [[ "$why" == *"git exit=128"* && "$why" == *"dir=y"* && "$why" == *"GAP10-PROBE"* ]] \
     && [[ "$why" =~ again=[1-9] ]]; then
    pass "GAP-10: $t's refusal names git's exit status, dir=, again= and what git said"
  else
    fail "GAP-10: $t's refusal names git's exit status, dir=, again= and what git said -- rc=$rc, got: ${why:-<no git exit= line>}"
    printf '%s\n' "$out" | grep -E 'SCAFFOLD-FAILED|ERROR' | sed 's/^/     /' | head -3
  fi
done
# A git that lists SOME files and then fails (killed under load, a pipe cut)
# is refused too, never used: a partial list makes the checks below fail as
# assertions, which scores a mutant of bash-floor.sh KILLED when nothing about
# it was measured. The stub prints one real path, then exits 141.
mkdir -p "$TMP/bin-partial"
{ printf '#!/bin/sh\n'
  printf 'for a in "$@"; do\n'
  printf '  if [ "$a" = "ls-files" ]; then\n'
  printf '    case " $* " in *" -z "*) printf "AGENTS.md\\000" ;; *) printf "bash-floor.sh\\n" ;; esac\n'
  printf '    echo "fatal: GAP10-PARTIAL cut off" >&2; exit 141\n'
  printf '  fi\n'
  printf 'done\n'
  printf 'exec %s "$@"\n' "$real_git"
} > "$TMP/bin-partial/git"
chmod +x "$TMP/bin-partial/git"
for t in test-bash-floor.sh test-falsify-historical.sh; do
  [[ -f "$TESTS_DIR/$t" ]] || continue
  out="$(PATH="$TMP/bin-partial:$PATH" bash "$TESTS_DIR/$t" 2>&1)"; rc=$?
  why="$(grep -m1 -E 'git exit=' <<<"$out")"
  if (( rc != 0 )) && grep -q '^SCAFFOLD-FAILED:' <<<"$out" \
     && [[ "$why" == *"git exit=141"* && "$why" == *"GAP10-PARTIAL"* ]]; then
    pass "GAP-10: $t refuses a listing git cut off part-way, naming its exit status"
  else
    fail "GAP-10: $t refuses a listing git cut off part-way, naming its exit status -- rc=$rc, got: ${why:-<no git exit= line>}"
    printf '%s\n' "$out" | grep -E '^(FAIL|SCAFFOLD-FAILED)' | sed 's/^/     /' | head -3
  fi
done
# And F58's own shape, success with nothing listed, says exit=0, which is what
# sets it apart from a git that failed.
out="$(PATH="$TMP/bin:$PATH" bash "$TESTS_DIR/test-bash-floor.sh" 2>&1)"
grep -qE '^SCAFFOLD-FAILED:.*git exit=0 dir=y again=0' <<<"$out" \
  && pass "GAP-10: an ls-files that succeeds with nothing is reported as exit=0, again=0" \
  || fail "GAP-10: an ls-files that succeeds with nothing is reported as exit=0, again=0 -- got: $(grep -m1 '^SCAFFOLD-FAILED:' <<<"$out")"

# The control: with a working git the same three must be GREEN. Without it this
# file would pass just as happily against three lints that always refuse.
for t in test-array-key-expansion.sh test-grep-q-pipelines.sh test-bash-floor.sh; do
  [[ -f "$TESTS_DIR/$t" ]] || continue
  if bash "$TESTS_DIR/$t" >/dev/null 2>&1; then
    pass "$t is green on a real corpus — the refusal above is about the corpus, not the rule"
  else
    fail "$t is green on a real corpus"
  fi
done

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
