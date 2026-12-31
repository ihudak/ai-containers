#!/usr/bin/env bash
# tests/test-falsify-run.sh — the oracle for tests/falsify/run.sh.
#
# run.sh damages one line of a target file, runs the hermetic test that covers
# it, and reports KILLED or SURVIVED. Two things about that can go wrong in ways
# no one would notice, and both are what this file exists for:
#
#   1. IT COULD MUTATE THE WORKING TREE. That is the single most damaging thing
#      this harness could do, so the isolation is asserted from BOTH ends: the
#      repo's HEAD and `git status --porcelain` are compared byte-for-byte
#      before and after a full run, AND the fixture oracle writes a witness line
#      per invocation recording what the ORIGIN file looked like WHILE it ran.
#      The before/after pair alone would pass a runner that damaged the origin
#      and tidied up after itself; the witness is what closes that.
#
#   2. IT COULD REPORT EVERY MUTANT KILLED. A misspelled oracle name runs zero
#      tests (run-all.sh exits 2), a hung oracle looks like a failing one, and a
#      verdict function that reads a constant instead of the oracle's output
#      reads 100 % and declares the suite perfect. So both verdicts are
#      demonstrated on a fixture with one known-killable and one known-surviving
#      mutant, and then each half of the kill disjunction is BROKEN on a copy of
#      run.sh and required to flip that killable mutant to SURVIVED. An
#      assertion that cannot fail is not an assertion.
#
# FAST BY CONSTRUCTION: everything runs against a tiny fixture repo (one 4-mutant
# target, four one-purpose oracles) built in $TMP, never the real 548-mutant
# corpus. The fixture's tests/run-all.sh is a COPY of the real driver, so the
# oracle contract under test is the real one.
#
# Hermetic: no docker, no network. The real repo is only ever READ.
set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"
RUN="$TESTS_DIR/falsify/run.sh"

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Confined to the owning process — the fixture must survive a forked child
# running this trap (F30/F32/F64; tests/test-exit-trap-ownership.sh).
# $BASHPID, not $$: $$ is unchanged in a subshell and would guard nothing.
TMP_OWNER="$BASHPID"
# Its directories made writable first: the TST-49 checks below plant some that
# are not, and a red run leaves them in $TMP.
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { find "$TMP" -type d ! -perm -700 -exec chmod u+rwx {} \; 2>/dev/null; rm -rf "$TMP"; }' EXIT
# Every git this file runs reads only the configuration it makes (bugs review
# TST-69): a `commit.gpgsign` of yours failed its fixture commits.
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" \
  || { printf 'SCAFFOLD-FAILED: could not give git a configuration of its own\n'; exit 1; }

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {   # <label> <expected> <actual>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

if [[ ! -f "$RUN" ]]; then
  fail "tests/falsify/run.sh exists"
  printf '\n%d failure(s)\n' "$fails"; exit "$fails"
fi
pass "tests/falsify/run.sh exists"
bash -n "$RUN" && pass "run.sh parses" || fail "run.sh parses"

# ── the fixture repo ──────────────────────────────────────────────────────────
# fixture-lib.sh has exactly two mutable lines, and which one the oracle
# observes is the whole point: the `if` line is asserted on (3 mutants, all
# killable), fx_never_called is never called (1 mutant, unkillable by
# construction). A tier that cannot tell those apart is measuring nothing.
FX="$TMP/repo"
mkdir -p "$FX/tests"
cat > "$FX/fixture-lib.sh" <<'EOF'
#!/usr/bin/env bash
# A fixture mutation target: one observed function, one the oracle never calls.
fx_bigger() {
  if [[ "$1" -gt "$2" ]]; then printf 'yes\n'; else printf 'no\n'; fi
}
fx_never_called() {
  return 0
}
EOF
cat > "$FX/fixture-slow.sh" <<'EOF'
#!/usr/bin/env bash
fxs_ok() { return 0; }
EOF

# The witness preamble every fixture oracle carries. It is the only vantage
# point that sees both trees at once: the ORIGIN repo (which must never change)
# and the tree this oracle is actually running in (which must carry the mutant).
FX_WITNESS_SNIPPET='
if [[ -n "${FX_WITNESS:-}" && -n "${FX_ORIGIN:-}" ]]; then
  printf "origin=%s self=%s\n" \
    "$(cksum < "$FX_ORIGIN" | tr -d " ")" \
    "$(cksum < "$FX_DIR/fixture-lib.sh" | tr -d " ")" >> "$FX_WITNESS"
fi'

# Oracle A — the shape every real hermetic test has: `FAIL:` lines at line start
# AND a non-zero exit, so both kill signals fire at once.
{
  cat <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fails=0
EOF
  printf '%s\n' "$FX_WITNESS_SNIPPET"
  cat <<'EOF'
# shellcheck source=/dev/null
source "$FX_DIR/fixture-lib.sh"
if [[ "$(fx_bigger 5 3)" == "yes" ]]; then printf 'PASS: 5 beats 3\n'
else printf 'FAIL: 5 beats 3\n\n  fx_bigger said: %s\n' "$(fx_bigger 5 3)"; fails=$((fails + 1)); fi
if [[ "$(fx_bigger 3 5)" == "no" ]]; then printf 'PASS: 3 does not beat 5\n'
else printf 'FAIL: 3 does not beat 5\n'; fails=$((fails + 1)); fi
exit "$fails"
EOF
} > "$FX/tests/test-fx-a.sh"

# Oracle S — oracle A's assertions after reading its stdin to the end, as
# util-linux `script -qec` does, and failing if anything was on it. A worker
# that inherited the runner's list of mutants as stdin lost the rest of it to
# such a test, and a baseline that inherited the caller's waited on it
# (measured 2026-11-19).
sed 's|^# shellcheck source=/dev/null$|if IFS= read -r -t 1 _l; then printf "FAIL: the oracle was handed a stdin holding: %s\\n" "$_l"; exit 1; fi; cat > /dev/null\n&|' \
  "$FX/tests/test-fx-a.sh" > "$FX/tests/test-fx-stdin.sh"

# Oracle B — kills through the EXIT STATUS ONLY. Nothing it or the driver prints
# contains the string `FAIL:` (the driver's own `   FAIL  (exit 1)` has no
# colon), so breaking the FAIL:-line check cannot mask this kill and breaking
# the exit-status check must unmask it.
cat > "$FX/tests/test-fx-b.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-lib.sh"
if [[ "$(fx_bigger 5 3)" == "yes" && "$(fx_bigger 3 5)" == "no" ]]; then
  printf 'PASS: fx_bigger orders its arguments\n'
  exit 0
fi
printf '  wrong answer from fx_bigger\n'
exit 1
EOF

# Oracle C — kills through a `FAIL:` LINE ONLY. It exits 0 always and indents
# its FAIL: lines, so run-all.sh's own gate (anchored at ^FAIL:) reports PASS and
# exits 0. That blind spot is real and documented in run-all.sh's own header;
# here it isolates the second half of the kill disjunction.
cat > "$FX/tests/test-fx-c.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-lib.sh"
printf '  ok reached the assertions\n'
if [[ "$(fx_bigger 5 3)" == "yes" && "$(fx_bigger 3 5)" == "no" ]]; then
  printf '  ok fx_bigger orders its arguments\n'
else
  printf '  FAIL: fx_bigger orders its arguments\n'
fi
exit 0
EOF

# Oracle D — exits 0 having asserted NOTHING. Run directly it looks like a pass;
# run through the driver it is a failure, which is how this file proves by
# EFFECT that the oracle is `run-all.sh <name>` and not the test file.
cat > "$FX/tests/test-fx-silent.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

# Oracle E — hangs when its target is mutated. The per-mutant timeout's subject.
cat > "$FX/tests/test-fx-slow.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-slow.sh"
if fxs_ok; then
  printf 'PASS: fxs_ok succeeded\n'
else
  sleep 300
fi
EOF
# The same, saying so before it hangs: a kill with a FAIL: line that then runs
# out of the clock (KILLED, timeout+failline).
cat > "$FX/tests/test-fx-slow-fail.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-slow.sh"
if fxs_ok; then
  printf 'PASS: fxs_ok succeeded\n'
else
  printf 'FAIL: fxs_ok failed\n'
  sleep 300
fi
EOF

# The same test's verdict without the hang, sorted after both: a test the clock
# of a hung one must not let run, as the set's clock never did.
cat > "$FX/tests/test-fx-slowz-kill.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-slow.sh"
if fxs_ok; then
  printf 'PASS: fxs_ok succeeded\n'
else
  printf 'FAIL: fxs_ok failed\n'
fi
EOF

# Hangs when its target is mutated, its last write ending mid-line.
cat > "$FX/tests/test-fx-slow-partial.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-slow.sh"
if fxs_ok; then
  printf 'PASS: fxs_ok succeeded\n'
else
  printf 'waiting... '
  sleep 300
fi
EOF

# Oracle F — its workspace collapses when its target is mutated. Green on the
# pristine tree (it must be: run.sh refuses to measure a target whose baseline
# is red, correctly, so an always-failing fixture would produce no verdicts at
# all), and on a mutant it reproduces the SIGNATURE backlog F31 measured in the
# field — the marker line, a real FAIL: line, and a non-zero exit together.
# All three, because a verdict that only holds for the tidy case is not the
# guard that was needed: without the scaffold branch, `failline` alone carries
# this to KILLED.
cat > "$FX/tests/test-fx-scaffold.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-lib.sh"
if [[ "$(fx_bigger 5 3)" == "yes" ]]; then
  printf 'PASS: fx_bigger orders its arguments\n'
  exit 0
fi
printf 'SCAFFOLD-FAILED: mktemp -d\n'
printf 'FAIL: everything downstream of a collapsed workspace\n'
exit 1
EOF

# Oracle G — always collapses, and exists only for the DRIVER assertion in case
# 14. run.sh never selects it: it names its oracle as a filter, and no
# targets.conf row here names this file.
cat > "$FX/tests/test-fx-collapse.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
printf 'SCAFFOLD-FAILED: mktemp -d\n'
printf 'FAIL: everything downstream of a collapsed workspace\n'
exit 1
EOF

# Oracle H — BLIND to the mutant oracle A catches, and the only thing that
# catches the one oracle A misses. It calls fx_never_called and nothing else, so
# the cmp-flip inside fx_bigger's asserted `if` is invisible to it while
# fx_never_called's return-flip is not. Paired with oracle A in one row, the two
# cover the union — which is the whole point of the oracle SET, and is only
# demonstrable with a member that is genuinely blind on its own.
cat > "$FX/tests/test-fx-blind.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-lib.sh"
if fx_never_called; then
  printf 'PASS: fx_never_called succeeds\n'
  exit 0
fi
printf 'FAIL: fx_never_called succeeds\n'
exit 1
EOF

# Oracle I — the DRIVER dies from a SIGNAL when its target is mutated. Green on
# the pristine tree, exactly like oracle F, so the baseline passes and the
# target is actually measured. On a mutant it SIGKILLs its parent, which IS the
# driver: falsify_run_oracle `exec`s `bash run-all.sh` in the subshell it waits
# on, so the test's $PPID is that very process. Nothing prints `FAIL:` and no
# watchdog fires — 137 is the ONLY thing that reaches the runner, which is the
# signature the OOM killer leaves when it picks one of $(nproc) workers on a
# memory-capped host.
cat > "$FX/tests/test-fx-signal.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-lib.sh"
if [[ "$(fx_bigger 5 3)" == "yes" ]]; then
  printf 'PASS: fx_bigger orders its arguments\n'
  exit 0
fi
kill -KILL "$PPID"
exit 0
EOF

# Oracle I — the ASSERTLESS shape: green on the pristine tree, and on the
# mutated one it exits non-zero having printed NOTHING. No FAIL:, no
# SCAFFOLD-FAILED:, no signal, no timeout — every other channel that means
# "nothing was observed" is already UNPROVEN before this point, so what is left
# is a test that aborted somewhere without reporting. Not a contrived shape: it
# is exactly what errexit inherited from a sourced product script did to two of
# shared-files.sh's mutants for weeks (backlog F43), and the tier scored both
# KILLED.
cat > "$FX/tests/test-fx-assertless.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-lib.sh"
if [[ "$(fx_bigger 5 3)" == "yes" ]]; then
  printf 'PASS: fx_bigger orders its arguments\n'
  exit 0
fi
exit 1
EOF

# THE REAL DRIVER, copied: the oracle contract is `tests/run-all.sh <name>`, so a
# fixture with a hand-written stand-in driver would be testing the stand-in.
cp "$TESTS_DIR/run-all.sh" "$FX/tests/run-all.sh"
# Created HERE, with the other fixture oracles, so it is TRACKED before the
# fixture repo is committed: falsify_seed_tree copies `git ls-files`, so an
# untracked oracle never reaches a worker tree and run-all.sh reports "no tests
# matched". Its assertions live in §14e.
cat > "$FX/tests/test-fx-flaky.sh" <<'FLAKY'
#!/usr/bin/env bash
set -uo pipefail
# Stands in for an oracle that is green on a quiet machine and goes red under
# load. The trigger is a counter rather than real contention, because a test
# that waits for a race is a test that fails somewhere else.
n=0
[[ -f "${FX_FLAKY_COUNT:-}" ]] && n="$(cat "$FX_FLAKY_COUNT")"
n=$(( n + 1 ))
printf '%s' "$n" > "$FX_FLAKY_COUNT"
if (( n >= ${FX_FLAKY_FROM:-4} )); then
  printf 'FAIL: run %s — the machine, not the mutation\n' "$n"
  # Indented continuation, exactly as tests/run-all.sh's `check` helper emits
  # its expected/got pair. The capture has to bring this out too or it reports
  # the name of a failure and none of its evidence.
  printf '       expected-vs-got: the evidence lives on this line\n'
  exit 1
fi
printf 'PASS: flaky oracle run %s\n' "$n"
FLAKY
chmod +x "$FX/tests/test-fx-flaky.sh"

# Oracle K — its SCAFFOLD collapses on its first N invocations and then works.
# Stands in for the one event the baseline gate could not survive: a transient
# exec failure during the single pristine baseline run each target gets. The
# trigger is a counter, not real contention, for the reason the flaky oracle
# above gives — a test that waits for a race is a test that fails somewhere
# else. Past the Nth invocation it behaves exactly like oracle A, so a target
# whose baseline was retried is genuinely measured rather than merely
# un-skipped.
cat > "$FX/tests/test-fx-scafflaky.sh" <<'SCAFFLAKY'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
n=0
[[ -f "${FX_SCAF_COUNT:-}" ]] && n="$(cat "$FX_SCAF_COUNT")"
n=$(( n + 1 ))
printf '%s' "$n" > "$FX_SCAF_COUNT"
if (( n <= ${FX_SCAF_UNTIL:-0} )); then
  printf 'SCAFFOLD-FAILED: chmod +x the recorder: rc=137, NOTHING on stderr
'
  exit 1
fi
# shellcheck source=/dev/null
source "$FX_DIR/fixture-lib.sh"
if [[ "$(fx_bigger 5 3)" == "yes" && "$(fx_bigger 3 5)" == "no" ]]; then
  printf 'PASS: fx_bigger orders its arguments
'
  exit 0
fi
printf 'FAIL: fx_bigger orders its arguments
'
exit 1
SCAFFLAKY
chmod +x "$FX/tests/test-fx-scafflaky.sh"

# Oracle L — collapses AND asserts, which is what an ORACLE SET looks like when
# one member's workspace fails while another member is genuinely red. The two
# lines arrive in one log because the set is one run-all.sh invocation, so
# FALSIFY_SIGNAL carries `failline` AND `scaffold` together. Retrying that, or
# calling it the environment, sends the reader at the machine while the tree is
# broken.
cat > "$FX/tests/test-fx-scaffold-and-fail.sh" <<'SCAFFAIL'
#!/usr/bin/env bash
set -uo pipefail
n=0
[[ -f "${FX_SCAF_COUNT:-}" ]] && n="$(cat "$FX_SCAF_COUNT")"
n=$(( n + 1 )); printf '%s' "$n" > "$FX_SCAF_COUNT"
printf 'SCAFFOLD-FAILED: chmod +x the recorder: rc=137, NOTHING on stderr\n'
printf 'FAIL: a genuinely red assertion in another member of the set\n'
exit 1
SCAFFAIL
chmod +x "$FX/tests/test-fx-scaffold-and-fail.sh"

# ── the oracle-selection fixture (GAP-2) ───────────────────────────────────────
# One target, two functions, two oracles, built so selection has all three
# outcomes to show. test-fx-sel-one asserts on sel_one and merely CALLS sel_two,
# so the trace says it covers both. test-fx-sel-mixed sources the target (so its
# trace is not empty: the top-level line) but runs sel_two only through a
# RENAMED copy, which the trace cannot attribute, and that is where it asserts.
#   sel_one's mutants:  selected {one}, killed by it — the subset alone decides.
#   sel_two's mutants:  selected {one}, which survives; the confirmation runs the
#                       rest of the set {mixed}, which kills — a selection miss,
#                       and the verdict is the full set's.
# Two more oracles exercise the coverage pass itself, on sel_three:
#   test-fx-sel-strict  runs the target from a `bash -c` under `set -eu`, where
#                       BASH_SOURCE is empty at the top level. The trace prompt
#                       must expand there, or the traced run dies after the
#                       source (-u makes the failed expansion an error, -e makes
#                       the error fatal) and maps one line (sandbox.sh's test-parsers.sh
#                       did exactly that: 23 lines, and a selection miss on every
#                       function it asserts).
#   test-fx-sel-shy     goes red when traced (it checks `$-`). A map from a run
#                       that went red is not the test's coverage, so it must
#                       count as ALL rather than as the lines it reached.
#   test-fx-sel-copy    runs only a renamed copy, so its trace is empty (ALL).
#                       Listed AHEAD of traced oracles it must not shift their
#                       maps onto each other: the pass once told oracles apart
#                       by the first line of each one's file, which an empty
#                       file does not have.
# And two commands bash reports at ONE line of several, so the lines it does not
# report are traced by nobody:
#   sel_four            an awk program over several lines, reported at the line
#                       the command starts on; its mutant is on a later line.
#   sel_five            a condition whose `||` opens its second line, reported
#                       at the line it ends on; its mutant is on the first.
#   test-fx-sel-four    asserts on both. Each untraced line must go to the
#                       oracles that traced the nearest statement above or below
#                       it in the same function, not only to the ALL ones.
# And one oracle whose trace is empty for the opposite reason:
#   test-fx-sel-bystander  never runs or reads the target, so it passes with the
#                       target gutted. It can kill no mutant and must be selected
#                       for none (NONE), where test-fx-sel-copy, which fails
#                       gutted, stays ALL. sandbox.sh has two: 82 s of every
#                       mutant's subset in the 2026-11-03 sample.
# And the outcomes a subset must NOT decide alone (review of 229eab8; the
# clock and the timeout path are checked without wall time, further down):
#   test-fx-sel-errexit runs sel_six under `set -e` and asserts nothing; with
#                       test-fx-sel-mixed, which asserts sel_six through a
#                       renamed copy, the set kills WITH a FAIL: line, and the
#                       subset {errexit} alone without one.
#   test-fx-sel-aaa / test-fx-sel-needy   needy passes only after aaa has left a
#                       file behind, so it is red on its own: a subset holding
#                       it is red whatever the mutant, and selection must turn
#                       itself off for the target.
cat > "$FX/fixture-sel.sh" <<'EOF'
#!/usr/bin/env bash
SEL_LOADED=1
sel_one() {
  [[ "$1" == x ]] && echo one-yes || echo one-no
}
sel_two() {
  [[ "$1" == y ]] && echo two-yes || echo two-no
}
sel_three() {
  [[ "$1" == z ]] && echo three-yes || echo three-no
}
sel_four() {
  printf '%s\n' "$1" | awk '
    { if ($1 > 5 && $1 < 100) print "four-big"
      else print "four-small" }'
}
sel_five() {
  if [[ "$1" == w
        || "$1" == v ]]; then echo five-yes; else echo five-no; fi
}
sel_six() {
  [[ "$1" == s ]]
}
EOF
cat > "$FX/tests/test-fx-sel-errexit.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-sel.sh"
sel_six s
printf 'PASS: sel_six ran\n'
EOF
cat > "$FX/tests/test-fx-sel-aaa.sh" <<'EOF'
#!/usr/bin/env bash
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
: > "$FX_DIR/.sel-debris" && { printf 'PASS: left a file behind\n'; exit 0; }
printf 'FAIL: could not leave a file behind\n'; exit 1
EOF
cat > "$FX/tests/test-fx-sel-needy.sh" <<'EOF'
#!/usr/bin/env bash
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -f "$FX_DIR/.sel-debris" ]]; then printf 'PASS: found what aaa left\n'; exit 0; fi
printf 'FAIL: nothing left behind\n'; exit 1
EOF
cat > "$FX/tests/test-fx-sel-bystander.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -f "$FX_DIR/fixture-sel.sh" ]]; then printf 'PASS: the fixture is there\n'; exit 0; fi
printf 'FAIL: no fixture\n'; exit 1
EOF
cat > "$FX/tests/test-fx-sel-four.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-sel.sh"
got="$(sel_four 9) $(sel_four 1) $(sel_five w) $(sel_five v) $(sel_five q)"
if [[ "$got" == "four-big four-small five-yes five-yes five-no" ]]; then printf 'PASS: sel_four, sel_five\n'; exit 0; fi
printf 'FAIL: sel_four, sel_five (got %s)\n' "$got"; exit 1
EOF
cat > "$FX/tests/test-fx-sel-one.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-sel.sh"
sel_two y >/dev/null; sel_two n >/dev/null
if [[ "$(sel_one x)" == one-yes && "$(sel_one z)" == one-no ]]; then printf 'PASS: sel_one\n'; exit 0; fi
printf 'FAIL: sel_one\n'; exit 1
EOF
cat > "$FX/tests/test-fx-sel-mixed.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-sel.sh"
d="$(mktemp -d)"; cp "$FX_DIR/fixture-sel.sh" "$d/renamed-copy.sh"
got="$(bash -c 'source "$1"; sel_two y; sel_two n; sel_six s && echo six-yes' _ "$d/renamed-copy.sh" | tr '\n' ' ')"
rm -rf "$d"
if [[ "$got" == "two-yes two-no six-yes " ]]; then printf 'PASS: sel_two, sel_six\n'; exit 0; fi
printf 'FAIL: sel_two, sel_six (got %s)\n' "$got"; exit 1
EOF
cat > "$FX/tests/test-fx-sel-strict.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
got="$(bash -c 'set -eu; source "$1"; sel_three z; sel_three q' _ "$FX_DIR/fixture-sel.sh" | tr '\n' ' ')"
if [[ "$got" == "three-yes three-no " ]]; then printf 'PASS: sel_three\n'; exit 0; fi
printf 'FAIL: sel_three (got %s)\n' "$got"; exit 1
EOF
cat > "$FX/tests/test-fx-sel-shy.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-sel.sh"
case "$-" in *x*) printf 'FAIL: traced\n'; exit 1 ;; esac
if [[ "$(sel_three z)" == three-yes ]]; then printf 'PASS: sel_three, untraced\n'; exit 0; fi
printf 'FAIL: sel_three\n'; exit 1
EOF
cat > "$FX/tests/test-fx-sel-copy.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
d="$(mktemp -d)"; cp "$FX_DIR/fixture-sel.sh" "$d/renamed-copy.sh"
got="$(bash -c 'source "$1"; sel_three z' _ "$d/renamed-copy.sh")"
rm -rf "$d"
if [[ "$got" == three-yes ]]; then printf 'PASS: sel_three via a copy\n'; exit 0; fi
printf 'FAIL: sel_three via a copy\n'; exit 1
EOF
# ── an oracle that outlives an interrupted run unless the run kills it ────────
# Green at once on its first run (the baseline); every later run (a mutant, in
# a worker) records its own pid and its child's, then waits. Case 12e TERMs
# run.sh while a worker is in one, and the run must take both down with it.
# A WORKER, not the baseline: the baseline runs in the owning shell, whose own
# post-wait group kill already reaps it; a worker dies of the TERM first.
cat > "$FX/tests/test-fx-linger.sh" <<'EOF'
#!/usr/bin/env bash
n=0; [[ -f "${FX_LINGER_COUNT:?}" ]] && n="$(cat "$FX_LINGER_COUNT")"
n=$(( n + 1 )); printf '%s' "$n" > "$FX_LINGER_COUNT"
if (( n == 1 )); then printf 'PASS: baseline\n'; exit 0; fi
# FX_LINGER_HARD: deaf to TERM, it and its child, so only the KILL sweep ends them.
[[ -n "${FX_LINGER_HARD:-}" ]] && trap '' TERM
printf '%s\n' "$$" >> "${FX_LINGER_PIDS:?}"
sleep 60 &
printf '%s\n' "$!" >> "$FX_LINGER_PIDS"
wait
printf 'PASS: lingered\n'
EOF

( cd "$FX" && git init -q -b main . >/dev/null 2>&1 || git init -q . >/dev/null 2>&1
  git add -A && git -c user.email=t@example -c user.name=t commit -qm fixture ) >/dev/null 2>&1
if ( cd "$FX" && git rev-parse HEAD >/dev/null 2>&1 ); then
  pass "fixture repo built and committed"
else
  fail "fixture repo built and committed — every assertion below would be vacuous"
  printf '\n%d failure(s)\n' "$fails"; exit "$fails"
fi

conf() { printf '%s\n' "$2" > "$TMP/$1.conf"; printf '%s' "$TMP/$1.conf"; }
CONF_A="$(conf a 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-a.sh')"
CONF_B="$(conf b 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-b.sh')"
CONF_C="$(conf c 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-c.sh')"
CONF_STDIN="$(conf stdin 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-stdin.sh')"
CONF_SILENT="$(conf silent 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-silent.sh')"
CONF_SLOW="$(conf slow 'fixture-slow.sh|EXECUTED-WHOLE|test-fx-slow.sh')"
CONF_TYPO="$(conf typo 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-nosuchtest.sh')"
CONF_SCAFFOLD="$(conf scaffold 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-scaffold.sh')"
CONF_BLIND="$(conf blind 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-blind.sh')"
CONF_SIGNAL="$(conf signal 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-signal.sh')"
CONF_ASSERTLESS="$(conf assertless 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-assertless.sh')"
CONF_SCAFFLAKY="$(conf scafflaky 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-scafflaky.sh')"
CONF_SCAFFAIL="$(conf scaffail 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-scaffold-and-fail.sh')"
# The blind oracle is FIRST deliberately: a runner that ran only the first name
# would report the fx_bigger mutant SURVIVED, which is exactly the regression
# this row type exists to make impossible.
CONF_SET="$(conf set 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-blind.sh,test-fx-a.sh')"
CONF_PARTIAL="$(conf partial 'fixture-lib.sh|EXECUTED-PARTIAL|test-fx-a.sh|fx_bigger')"
CONF_GREPPED="$(conf grepped 'fixture-lib.sh|GREPPED-ONLY|test-fx-a.sh')"
CONF_TWO="$(printf 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-a.sh\nfixture-slow.sh|EXECUTED-WHOLE|test-fx-slow.sh\n' > "$TMP/two.conf"; printf '%s' "$TMP/two.conf")"

PRISTINE_CK="$(cksum < "$FX/fixture-lib.sh" | tr -d ' ')"

# ── driving the runner ────────────────────────────────────────────────────────
FX_OUT=""; FX_ERR=""; FX_RC=0
fx_run() {   # <runner> <conf> <repo> <witness> [args…]
  local runner="$1" cnf="$2" repo="$3" wit="$4"; shift 4
  # A GENEROUS DEFAULT TIMEOUT, because every fixture oracle here is
  # sub-second and any timeout at all means the MACHINE was slow, never that
  # the fixture hung. Without this the runner's own 60s default applied, and on
  # macOS it was reached — three host runs failed at three DIFFERENT assertions
  # for the one underlying reason. The worst shape was a timed-out BASELINE:
  # run.sh then skips the whole target (correctly — an oracle that is not green
  # on the pristine tree cannot distinguish anything), so no MUTANT line is
  # emitted at all and every verdict lookup returns MISSING, which reads like a
  # broken runner rather than a slow host.
  #
  # A caller that passes its own --timeout wins: case 11 deliberately uses
  # --timeout 1 to exercise the timeout path, and must not be overridden here.
  local has_timeout=0 a
  for a in "$@"; do [[ "$a" == "--timeout" ]] && has_timeout=1; done
  (( has_timeout )) || set -- "$@" --timeout "${FX_TIMEOUT:-300}"
  # TMPDIR INTO THIS TEST'S OWN SCRATCH, which this file's EXIT trap removes.
  # Several cases below SIGKILL an oracle on purpose (the --timeout 1 path, the
  # stale-watchdog cases), and a SIGKILLed `tests/run-all.sh` cannot run its own
  # EXIT trap -- so it orphans the per-test log it had just created. Measured
  # 2026-08-29: three such logs per run of this file, left in the user's temp
  # directory forever. They are not a cleanup defect in the driver (a normal
  # exit removes the log; only the kill does not), so the cure is CONTAINMENT
  # rather than another trap: run-all.sh creates that log with an explicit
  # ${TMPDIR}-rooted template, so pointing TMPDIR here puts every orphan inside
  # a directory that goes when this file does.
  FALSIFY_REPO="$repo" FALSIFY_CONF="$cnf" TMPDIR="$TMP" \
  FX_WITNESS="$wit" FX_ORIGIN="$repo/fixture-lib.sh" \
    bash "$runner" "$@" > "$TMP/stdout" 2> "$TMP/stderr"
  FX_RC=$?
  FX_OUT="$(cat "$TMP/stdout")"
  FX_ERR="$(cat "$TMP/stderr")"
  # A run that emitted no MUTANT line at all produced no verdicts, so every
  # later lookup says MISSING and none of them says why. Surface the runner's
  # own diagnosis once, here, where the cause is still in hand.
  if ! grep -q '^MUTANT|' <<< "$FX_OUT"; then
    printf '       fx_run: NO MUTANT lines (rc=%s). runner stderr:\n' "$FX_RC" >&2
    sed 's/^/       | /' <<< "$FX_ERR" | tail -8 >&2
  fi
}

fx_field() {   # <runner output> <needle in the mutated line> <field no>
  awk -F'|' -v needle="$2" -v fn="$3" '
    $1 == "MUTANT" && index($0, needle) > 0 { c++; v = $fn }
    END { if (c == 1) print v; else if (c == 0) print "MISSING"; else print "AMBIGUOUS:" c }
  ' <<< "$1"
}
fx_verdict() { fx_field "$1" "$2" 2; }
fx_signal()  { fx_field "$1" "$2" 7; }
fx_ident()   { fx_field "$1" "$2" 3; }

# The two mutants whose fate is known before the run: the cmp-flip inside the
# asserted `if`, and the return-flip inside the function nothing calls.
KILLABLE='-le '
SURVIVOR='return 1'

# ── 1. Isolation, recorded before and after a full run ────────────────────────
head_fx_before="$(git -C "$FX" rev-parse HEAD)"
porc_fx_before="$(git -C "$FX" status --porcelain)"
head_repo_before="$(git -C "$REPO_DIR" rev-parse HEAD)"
porc_repo_before="$(git -C "$REPO_DIR" status --porcelain)"

fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-a" --jobs 2

head_fx_after="$(git -C "$FX" rev-parse HEAD)"
porc_fx_after="$(git -C "$FX" status --porcelain)"
head_repo_after="$(git -C "$REPO_DIR" rev-parse HEAD)"
porc_repo_after="$(git -C "$REPO_DIR" status --porcelain)"

check "a full run leaves the mutated repo's HEAD untouched" "$head_fx_before" "$head_fx_after"
check "a full run leaves the mutated repo's porcelain untouched" "$porc_fx_before" "$porc_fx_after"
check "a full run leaves THIS repo's HEAD untouched" "$head_repo_before" "$head_repo_after"
check "a full run leaves THIS repo's porcelain untouched" "$porc_repo_before" "$porc_repo_after"

# Before/after equality is necessary and not sufficient: a runner that damaged
# the origin and restored it afterwards would pass all four. The witness is
# per-invocation, so it can only be satisfied by never writing there at all.
n_wit="$(grep -c . "$TMP/wit-a" 2>/dev/null)"; n_wit="${n_wit:-0}"
n_origin_moved="$(grep -c -v "origin=$PRISTINE_CK " "$TMP/wit-a" 2>/dev/null)"; n_origin_moved="${n_origin_moved:-0}"
n_self_moved="$(grep -c -v "self=$PRISTINE_CK\$" "$TMP/wit-a" 2>/dev/null)"; n_self_moved="${n_self_moved:-0}"
if [[ "$n_wit" -ge 5 ]]; then
  pass "the oracle really ran ($n_wit invocations witnessed: 1 baseline + 4 mutants)"
else
  fail "the oracle really ran (witnessed $n_wit invocations, expected >= 5)"
fi
check "the ORIGIN file was pristine at every single oracle invocation" "0" "$n_origin_moved"
if [[ "$n_self_moved" -ge 3 ]]; then
  pass "the mutants were really applied — in the WORKER tree ($n_self_moved of $n_wit invocations saw a changed file there)"
else
  fail "the mutants were really applied in the worker tree ($n_self_moved changed, expected >= 3)"
fi

# ── 2. That isolation check can fail: demonstrate the fingerprint reads state ──
cp "$FX/fixture-lib.sh" "$TMP/fixture-lib.keep"
printf '# a change the fingerprint must notice\n' >> "$FX/fixture-lib.sh"
porc_fx_dirty="$(git -C "$FX" status --porcelain)"
if [[ "$porc_fx_dirty" != "$porc_fx_before" ]]; then
  pass "the porcelain fingerprint DOES change when the tree changes (so equality above meant something)"
else
  fail "the porcelain fingerprint DOES change when the tree changes — it reads a constant"
fi
cp "$TMP/fixture-lib.keep" "$FX/fixture-lib.sh"
check "fixture restored after that demonstration" "$porc_fx_before" "$(git -C "$FX" status --porcelain)"

# ── 3. The output contract Task 7 parses ──────────────────────────────────────
check "the run exits 0 (survivors are data, not failure)" "0" "$FX_RC"
grep -qE '^RUN\|repo=.*\|jobs=2\|.*\|targets=1\|mutants=4$' <<< "$FX_OUT" \
  && pass "RUN| header carries the selection totals" \
  || fail "RUN| header carries the selection totals: $(grep '^RUN|' <<< "$FX_OUT")"
check "BASELINE| records the pristine oracle as PASS" "1" \
  "$(grep -c '^BASELINE|fixture-lib.sh|test-fx-a.sh|PASS|' <<< "$FX_OUT")"
check "one MUTANT| line per generated mutant" "4" "$(grep -c '^MUTANT|' <<< "$FX_OUT")"
check "TARGET| tallies the target: 4 = 3 killed + 1 survived + 0 unproven" "1" \
  "$(grep -c '^TARGET|fixture-lib.sh|test-fx-a.sh|4|3|1|0|0|' <<< "$FX_OUT")"
check "TOTAL| closes the run with the UNRESOLVED percentage" "1" \
  "$(grep -c '^TOTAL|1|4|3|1|0|0|25|' <<< "$FX_OUT")"

ident="$(fx_ident "$FX_OUT" "$KILLABLE")"
if [[ "$ident" =~ ^fixture-lib\.sh:cmp-flip:[0-9a-f]{40}$ ]]; then
  pass "the ledger identity is <file>:<operator>:<sha1>, not file:line ($ident)"
else
  fail "the ledger identity is <file>:<operator>:<sha1> (got '$ident')"
fi

# ── 4. BOTH verdicts, on mutants whose fate is known in advance ───────────────
check "the observed mutant is KILLED" "KILLED" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
check "the mutant in the never-called function SURVIVES" "SURVIVED" "$(fx_verdict "$FX_OUT" "$SURVIVOR")"
check "a survivor's signal field is 'none'" "none" "$(fx_signal "$FX_OUT" "$SURVIVOR")"
check "a real test kills through BOTH signals at once" "exit+failline" "$(fx_signal "$FX_OUT" "$KILLABLE")"

# ── 4b. A KILL SAYS WHAT KILLED IT ───────────────────────────────────────────
# The oracle's output goes with the runner, so a kill that should not have
# happened — a ledger entry found KILLED in CI on a slow runner — could not be
# traced to the assertion that fired (bugs review TST-29). Each KILLED mutant
# that printed a FAIL: line is followed by a NOTE quoting the first one, and the
# lines the test printed under it up to its next PASS:/FAIL: line, where a test
# shows what it got: a kill in CI that read only "a valid owner is applied
# without complaint (rc=1)" could not say why the helper had exited 1. Blank
# lines are skipped, indentation dropped.
kid="$(fx_ident "$FX_OUT" "$KILLABLE")"; kseq="$(fx_field "$FX_OUT" "$KILLABLE" 5)"; kln="$(fx_field "$FX_OUT" "$KILLABLE" 6)"
check "a kill's first FAIL: line is recorded after it, with the test that printed it and what it printed under it" "1" \
  "$(grep -cxF "NOTE|failline|$kid|L$kln seq $kseq by test-fx-a.sh: FAIL: 5 beats 3 // fx_bigger said: no" <<< "$FX_OUT")"
check "every kill with a FAIL: line has its note" \
  "$(grep -c '^MUTANT|KILLED|.*failline' <<< "$FX_OUT")" "$(grep -c '^NOTE|failline|' <<< "$FX_OUT")"
check "a survivor has none" "0" "$(grep -c "^NOTE|failline|$(fx_ident "$FX_OUT" "$SURVIVOR")|" <<< "$FX_OUT")"
# The note's text, from crafted oracle outputs (run.sh: falsify_fail_note()).
fail_note() {   # <printf format> — the oracle output; prints the note's text
  printf "$1" > "$TMP/fnote.out"
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    falsify_fail_note "$TMP/fnote.out" )
}
check "the note stops at six non-blank lines under the FAIL: line" \
  "FAIL: a // 1 // 2 // 3 // 4 // 5 // 6" "$(fail_note 'PASS: z\nFAIL: a\n1\n\n2\n3\n4\n5\n6\n7\n')"
check "the note stops at the driver's own line, even one on the test's last line" \
  "FAIL: a // got b" "$(fail_note 'FAIL: a\ngot b   FAIL  (exit 1)\n── test-next.sh\nsetup\n')"
check "the note stops at the driver's own line, the walk ending there" \
  "FAIL: a // got b" "$(fail_note 'FAIL: a\ngot b   FAIL  (exit 1)\nmore\n')"
check "the note stops at the driver's SKIP line too" \
  "FAIL: a // got b" "$(fail_note 'FAIL: a\ngot b\n   SKIP  (no tool)\nmore\n')"
check "the note stops at the next test's header" \
  "FAIL: a // got b" "$(fail_note 'FAIL: a\ngot b\n── test-next.sh\nsetup\n')"
check "a FAIL: after a CR is quoted, the CRs dropped" \
  "FAIL: a // got b" "$(fail_note 'progress\rFAIL: a\r\ngot b\r\nPASS: c\n')"
check "the note is cut at 600 bytes" "600" \
  "$(fail_note "FAIL: a\n$(printf 'x%.0s' $(seq 1 700))\n" | LC_ALL=C wc -c | tr -d ' ')"
check "no FAIL: line, no note" "" "$(fail_note 'PASS: a\nFAILED: b\n')"
# Which test printed it (run.sh: falsify_fail_test()): the last header
# tests/run-all.sh printed before the first FAIL: line that names a member of the
# set. A line a test prints that looks like a header can name no test outside
# the set; one naming a member still can, and the note would blame that member.
fail_test() {   # <printf format> <oracle set>; prints the test's name
  printf "$1" > "$TMP/ftest.out"
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    falsify_fail_test "$TMP/ftest.out" "$2" )
}
check "the killing test is the one whose header came last before the first FAIL: line" "test-b.sh" \
  "$(fail_test '── test-a.sh\nPASS: x\n   PASS\n── test-b.sh\nsetup\n  got FAIL: y\n── test-c.sh\nFAIL: z\n' 'test-a.sh,test-b.sh,test-c.sh')"
check "a note has nothing of the lines that a test marks as the tool's own words" "FAIL: y // got 1" \
  "$(fail_note 'PASS: x\nFAIL: y\n     | (asked with: 1)\n     | ERROR: z\n  got 1\nPASS: w\n')"
check "a FAIL: after a CR counts, as it does for the kill" "test-a.sh" \
  "$(fail_test '── test-a.sh\nprogress\rFAIL: y\n' 'test-a.sh')"
check "a line that looks like a header but names no member leaves the test that printed it" "test-a.sh" \
  "$(fail_test '── test-a.sh\n── test-x.sh\nFAIL: y\n' 'test-a.sh')"
check "a header naming two members at once names neither" "" \
  "$(fail_test '── test-a.sh,test-b.sh\nFAIL: y\n' 'test-a.sh,test-b.sh')"
check "no header, no test" "" "$(fail_test 'FAIL: y\n' 'test-a.sh')"
check "no FAIL: line, no test" "" "$(fail_test '── test-a.sh\nPASS: y\nFAILED: z\n' 'test-a.sh')"

# ── 5. The oracle is `run-all.sh <name>`, not the test file ───────────────────
# test-fx-silent.sh exits 0 having asserted nothing. Run directly that is a pass;
# run through the driver it is a failure, by the driver's own gate. So a refusal
# here can only come from having gone through the driver.
fx_run "$RUN" "$CONF_SILENT" "$FX" "$TMP/wit-silent" --jobs 1
check "a test that exits 0 asserting nothing is caught — by the DRIVER's gate" "0" \
  "$(grep -c '^MUTANT|' <<< "$FX_OUT")"
grep -q 'not green on the PRISTINE tree' <<< "$FX_ERR" \
  && pass "  … and the runner refuses to mutate a target whose oracle is not green" \
  || fail "  … and the runner refuses to mutate a target whose oracle is not green: $FX_ERR"
check "  … exiting non-zero rather than reporting 4 kills" "1" "$FX_RC"

# ── 6. Oracle property: a filter matching nothing exits 2 ─────────────────────
# Asserted against the REAL driver, because the runner's refusal below is only
# meaningful if that is what a misspelled oracle actually does.
bash "$TESTS_DIR/run-all.sh" no-such-test-zzz-not-a-real-name >/dev/null 2>&1
check "run-all.sh exits 2 when its filter matches nothing" "2" "$?"

fx_run "$RUN" "$CONF_TYPO" "$FX" "$TMP/wit-typo" --jobs 1
check "a misspelled oracle produces NO verdicts at all" "0" "$(grep -c '^MUTANT|' <<< "$FX_OUT")"
grep -q 'matched NO test' <<< "$FX_ERR" \
  && pass "  … and is reported for what it is (run-all.sh exit 2), by name" \
  || fail "  … and is reported for what it is (run-all.sh exit 2): $FX_ERR"
check "  … and the run fails rather than reporting every mutant killed" "1" "$FX_RC"

# ── 6b. A SKIPPED TARGET MUST SAY SO ON THE RECORD STREAM ────────────────────
# The run above is the whole of backlog F54 in miniature: one target, four
# mutants, none attempted, and a TOTAL that reports the targets fr_load_targets
# ACCEPTED rather than the ones it MEASURED. On macOS at --jobs 32 --timeout 5
# that read `TOTAL|9|106|…` while four targets and 158 mutants had never been
# tried, and the only thing that said so was four ERROR lines on stderr — which
# is exactly what a summary reader filters out.
#
# rc=1 is what stops this being silent and it is asserted directly above. These
# assertions are about the RECORD stream, because that is what check-ledger.sh,
# verify-on-host.sh and every later consumer read.
check "a skipped target is recorded on stdout, with the mutants it took with it" "1" \
  "$(grep -c '^SKIPPED|fixture-lib.sh|test-fx-nosuchtest.sh|4|no-test-matched$' <<< "$FX_OUT")"
check "  … and the run says how much of the corpus was never attempted" "1" \
  "$(grep -c '^UNATTEMPTED|1|4|4$' <<< "$FX_OUT")"
# THE CONTRADICTION THE RECORD RESOLVES. TOTAL still says zero verdicts over one
# target; UNATTEMPTED is the line that says four mutants existed and none ran.
check "  … while TOTAL alone still reports a target it never measured" "1" \
  "$(grep -c '^TOTAL|1|0|' <<< "$FX_OUT")"

# THE NEGATIVE CONTROL. Emitted at zero on a healthy run, like ASSERTLESS —
# without this, a build that never emitted the record would pass nothing, and a
# build that emitted it always-nonzero would pass everything above.
fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-unatt" --jobs 1
check "a run that skipped nothing still says so, at zero" "1" \
  "$(grep -c '^UNATTEMPTED|0|0|4$' <<< "$FX_OUT")"
check "  … and records no SKIPPED line at all" "0" \
  "$(grep -c '^SKIPPED|' <<< "$FX_OUT")"

# ── 7. Oracle property: a dirty tree does not by itself change the verdict ────
# Every worker tree is dirty by construction — the mutant IS the modification —
# and tests/integration/mutate.sh's cmd_apply carries a `git diff --quiet` gate.
# If tree dirtiness alone failed that oracle, all 55 of its mutants would be
# reported KILLED and the tier's headline number would be a lie.
#
# The real oracle, on a real tree: tracked files copied into a fresh git repo
# (cheap — no 18 MB .git to duplicate; this assertion is about the ORACLE's
# behaviour on a dirty tree, not about run.sh's copying, which sections 1 and 4
# exercise end to end).
DT="$TMP/dirty-tree"
mkdir -p "$DT"
( cd "$REPO_DIR" && git ls-files ) > "$TMP/tracked.list"
if tar -cf - -T "$TMP/tracked.list" -C "$REPO_DIR" 2>/dev/null | ( cd "$DT" && tar -xf - ) \
   || ( cd "$REPO_DIR" && tar -cf - -T "$TMP/tracked.list" ) | ( cd "$DT" && tar -xf - ); then
  ( cd "$DT" && git init -q -b main . >/dev/null 2>&1 || git init -q . >/dev/null 2>&1
    git add -A && git -c user.email=t@example -c user.name=t commit -qm base ) >/dev/null 2>&1
fi
if [[ -f "$DT/tests/integration/mutate.sh" && -d "$DT/.git" ]]; then
  printf '\n# a no-op comment: changes no behaviour, only cleanliness\n' \
    >> "$DT/tests/integration/mutate.sh"
  if ( cd "$DT" && git diff --quiet ); then
    fail "the dirty-tree fixture is actually dirty"
  else
    pass "the dirty-tree fixture is actually dirty (git diff --quiet disagrees)"
  fi
  dt_out="$( cd "$DT" && bash tests/run-all.sh -v test-mutations.sh 2>&1 )"
  dt_rc=$?
  dt_faillines="$(grep -cE '(^|[[:space:]])FAIL:' <<< "$dt_out")"
  check "a no-op comment does not fail test-mutations.sh (exit)" "0" "$dt_rc"
  check "a no-op comment does not fail test-mutations.sh (no FAIL: line)" "0" "$dt_faillines"
else
  fail "could not build the dirty-tree fixture — the dirty-tree property is unverified"
fi

# ── 8. Breaking the EXIT half of the kill disjunction ─────────────────────────
# A copy of run.sh, one predicate rewritten to `return 1`. The break has to
# reach the variable the verdict is built from, so it is applied to the
# predicate itself and the flip is required — not merely allowed.
BRK="$TMP/brk"
mkdir -p "$BRK/tests/falsify"
cp "$TESTS_DIR/portability.sh" "$BRK/tests/"
cp "$TESTS_DIR/falsify/generate.sh" "$TESTS_DIR/falsify/derive-targets.sh" "$BRK/tests/falsify/"
BRK_RUN="$BRK/tests/falsify/run.sh"

fx_break() {   # <sed expression> <label> → 0 when the break really applied
  cp "$RUN" "$BRK_RUN"
  sed "$1" "$BRK_RUN" > "$TMP/broken.sh"
  if cmp -s "$BRK_RUN" "$TMP/broken.sh"; then
    fail "the $2 break applied (sed matched nothing — the demonstration would prove nothing)"
    return 1
  fi
  mv "$TMP/broken.sh" "$BRK_RUN"
  if ! bash -n "$BRK_RUN" 2>/dev/null; then
    fail "the $2 break left a parseable script"
    return 1
  fi
  pass "the $2 break applied to a COPY of run.sh, which still parses"
  return 0
}

# Control first: with oracle B the kill signal is the exit status ALONE.
fx_run "$RUN" "$CONF_B" "$FX" "$TMP/wit-b" --jobs 1
check "control: oracle B kills through the exit status only" "exit" "$(fx_signal "$FX_OUT" "$KILLABLE")"
check "control: and that mutant is KILLED" "KILLED" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
if fx_break 's|^falsify_exit_kills() {.*|falsify_exit_kills() { return 1 # BROKEN-BY-TEST|' \
     "exit-status-detection"; then
  fx_run "$BRK_RUN" "$CONF_B" "$FX" "$TMP/wit-b2" --jobs 1
  check "  … with exit-status detection broken, the KILLED mutant flips to SURVIVED" \
    "SURVIVED" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
fi

# ── 9. Breaking the FAIL:-line half ──────────────────────────────────────────
# Oracle C exits 0 and indents its FAIL: lines, so run-all.sh's own ^FAIL: gate
# reports PASS: the ONLY thing that can kill here is the FAIL:-line check.
fx_run "$RUN" "$CONF_C" "$FX" "$TMP/wit-c" --jobs 1
check "control: oracle C kills through a FAIL: line only" "failline" "$(fx_signal "$FX_OUT" "$KILLABLE")"
check "control: and that mutant is KILLED" "KILLED" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
if fx_break 's|^falsify_has_fail_line() {.*|falsify_has_fail_line() { return 1 # BROKEN-BY-TEST|' \
     "FAIL:-line detection"; then
  fx_run "$BRK_RUN" "$CONF_C" "$FX" "$TMP/wit-c2" --jobs 1
  check "  … with FAIL:-line detection broken, the KILLED mutant flips to SURVIVED" \
    "SURVIVED" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
fi

# ── 10. Breaking the ISOLATION, on a throwaway copy of the fixture repo ───────
# fr_slot_tree is what decides where a mutant is written. Point it at the origin
# and the witness must notice — otherwise section 1's witness assertion is
# reading a constant too.
FXD="$TMP/repo-broken-isolation"
cp -a "$FX" "$FXD"
if fx_break 's|^fr_slot_tree() {.*|fr_slot_tree() { printf "%s" "$FR_REPO"; }|' \
     "worker-tree-location"; then
  fx_run "$BRK_RUN" "$CONF_A" "$FXD" "$TMP/wit-broken" --jobs 1
  n_moved="$(grep -c -v "origin=$PRISTINE_CK " "$TMP/wit-broken" 2>/dev/null)";   n_moved="${n_moved:-0}"
  if [[ "$n_moved" -ge 1 ]]; then
    pass "a runner that writes into the origin tree IS caught by the witness ($n_moved invocation(s))"
  else
    fail "a runner that writes into the origin tree IS caught by the witness — it saw nothing, so section 1 proves nothing"
  fi
fi
check "the real fixture repo is still clean after that" "$porc_fx_before" "$(git -C "$FX" status --porcelain)"

# ── 11. The per-mutant timeout is UNPROVEN, never KILLED ──────────────────────
# It used to be reported KILLED, and that inverted the tool: a merely SLOW
# oracle then reclassified a real survivor as killed, hiding the one thing this
# tier produces. Observed on a real host — the fixture mutant in a function
# NOTHING CALLS, which cannot hang, timed out under load and was called KILLED.
# The SET'S clock, here and in the two runs below: with clocks for the tests a
# test that hangs is stopped by its own (11c).
FALSIFY_TEST_CLOCK=0 fx_run "$RUN" "$CONF_SLOW" "$FX" "$TMP/wit-slow" --jobs 1 --timeout 3
check "a hung oracle is UNPROVEN, not KILLED" "UNPROVEN" "$(fx_verdict "$FX_OUT" 'return 1')"
sig="$(fx_signal "$FX_OUT" 'return 1')"
[[ "$sig" == *timeout* ]] \
  && pass "  … with the timeout named in its signal field ($sig)" \
  || fail "  … with the timeout named in its signal field (got '$sig')"
# The note must report what it MEASURED, not repeat back the clock it was
# configured with. It used to print "TIMEOUT after ${FR_TIMEOUT}s" for every
# timeout — a string indistinguishable from one that never looked at the
# mutant's own elapsed time, and on macOS it was printing "after 600s" for
# mutants inside a target whose entire wall time was 64 seconds (backlog F50).
grep -qE 'TIMEOUT: the oracle ran [0-9]+\.[0-9]s against a 3s clock \(UNPROVEN — nothing was observed asserting\)' <<< "$FX_ERR" \
  && pass "  … and flagged on stderr as UNPROVEN, naming the measured elapsed and the clock" \
  || fail "  … and flagged on stderr as UNPROVEN, naming the measured elapsed and the clock: $FX_ERR"

# AND THE TWO NUMBERS MUST AGREE. A run that lasted less than its own clock did
# not time out, whatever the signal field says. That is the contradiction the
# old wording made unreadable — every note repeated the limit back, so a verdict
# that could not have happened read exactly like one that did. Asserted here
# against the fixture that genuinely hangs, so the check is known to hold when
# the verdict is honest.
to_ran="$(sed -n 's/.*the oracle ran \([0-9][0-9]*\)\.[0-9]s against a \([0-9][0-9]*\)s clock.*/\1 \2/p' <<< "$FX_ERR" | head -1)"
if [[ -z "$to_ran" ]]; then
  fail "  … and both of the note's numbers are readable — got none from: $FX_ERR"
elif (( ${to_ran% *} >= ${to_ran#* } )); then
  pass "  … and the elapsed it reports is at least the clock it names (${to_ran% *}s vs ${to_ran#* }s)"
else
  fail "  … and the elapsed it reports is at least the clock it names — ran ${to_ran% *}s against a ${to_ran#* }s clock, so the tier called something a timeout that finished well inside its own limit"
fi
check "  … counted as unproven, NOT as a kill, in TOTAL" "1" \
  "$(grep -c '^TOTAL|1|1|0|0|1|1|100|' <<< "$FX_OUT")"

# The clock a set runs against is --timeout times the set's size
# (fr_effective_timeout()), and the note must name THAT clock. With one oracle
# the two are the same number, which is why the check above cannot tell them
# apart; a 24-test set measured at --timeout 180 printed "ran 4321.0s against a
# 180s clock (killed before the clock ran out)" — the relationship this note
# exists to show, inverted. A two-test set at --timeout 3 runs against 6s.
CONF_SLOW2="$(conf slow2 'fixture-slow.sh|EXECUTED-WHOLE|test-fx-sel-bystander.sh,test-fx-slow.sh')"
FALSIFY_TEST_CLOCK=0 fx_run "$RUN" "$CONF_SLOW2" "$FX" "$TMP/wit-slow2" --jobs 1 --timeout 3
check "a two-test set that hangs is UNPROVEN" "UNPROVEN" "$(fx_verdict "$FX_OUT" 'return 1')"
grep -qE 'TIMEOUT: the oracle ran [0-9]+\.[0-9]s against a 6s clock \(UNPROVEN' <<< "$FX_ERR" \
  && pass "  … and its note names the set's clock, 6s, not --timeout's 3s" \
  || fail "  … and its note names the set's clock, 6s, not --timeout's 3s: $FX_ERR"
to_ran="$(sed -n 's/.*the oracle ran \([0-9][0-9]*\)\.[0-9]s against a \([0-9][0-9]*\)s clock.*/\1 \2/p' <<< "$FX_ERR" | head -1)"
[[ -n "$to_ran" ]] && (( ${to_ran% *} >= ${to_ran#* } )) \
  && pass "  … and it ran at least that long (${to_ran% *}s vs ${to_ran#* }s)" \
  || fail "  … and it ran at least that long (got '${to_ran:-nothing}')"
# Under --select-oracles a subset that kills decides alone, and its record names
# the SUBSET: here test-fx-slow-fail.sh (the bystander never runs the target, so
# it is NONE), which prints its FAIL: line and then hangs on the whole set's
# clock. The note must still say 6s, which the record's oracle field, one test,
# cannot give: the sandbox.sh measurement's two such kills said "180s".
CONF_SLOW2F="$(conf slow2f 'fixture-slow.sh|EXECUTED-WHOLE|test-fx-sel-bystander.sh,test-fx-slow-fail.sh')"
FALSIFY_TEST_CLOCK=0 fx_run "$RUN" "$CONF_SLOW2F" "$FX" "$TMP/wit-slow2f" --jobs 1 --timeout 3 --select-oracles
check "  … under --select-oracles, a one-test subset that kills and then hangs decides alone" \
  "KILLED|test-fx-slow-fail.sh" \
  "$(awk -F'|' '$1 == "MUTANT" { print $2 "|" $4 }' <<< "$FX_OUT")"
grep -qE 'TIMEOUT: the oracle ran [0-9]+\.[0-9]s against a 6s clock \(killed before' <<< "$FX_ERR" \
  && pass "  … and its note names the whole set's clock, 6s, which the subset ran against" \
  || fail "  … and its note names the whole set's clock, 6s, which the subset ran against: $FX_ERR"
to_ran="$(sed -n 's/.*the oracle ran \([0-9][0-9]*\)\.[0-9]s against a \([0-9][0-9]*\)s clock.*/\1 \2/p' <<< "$FX_ERR" | head -1)"
[[ -n "$to_ran" ]] && (( ${to_ran% *} >= ${to_ran#* } )) \
  && pass "  … and it ran at least that long (${to_ran% *}s vs ${to_ran#* }s)" \
  || fail "  … and it ran at least that long (got '${to_ran:-nothing}')"

# ── 11c. A CLOCK PER TEST, BESIDE THE SET'S (GAP-2) ──────────────────────────
# A mutant that hung one test paid the whole set's clock, --timeout times the
# set's size. Each test now also runs against a clock of its own (run-all.sh's
# RA_TEST_CLOCKS): five times its baseline time, rounded up a second, never
# below --timeout. A test stopped by it is a timeout, and the run stops with it,
# as under the set's clock, where the hung test held the rest back: the verdict
# is the set's, reached sooner.
FALSIFY_TIMEOUT=6 bash -c 'source "$1" >/dev/null 2>&1; fr_test_clocks "$2"' _ "$RUN" \
  <(printf 'test-a.sh 0\ntest-b.sh 2\ntest-a.sh 1\nbad\ntest-c.sh x\ntest-d.sh 0\n') > "$TMP/tc.out" 2>&1
check "each test's clock is five times its slowest baseline time, rounded up a second, and not below --timeout" \
  "test-a.sh=10 test-b.sh=15 test-d.sh=6" "$(cat "$TMP/tc.out")"
CONF_TC="$(conf tc 'fixture-slow.sh|EXECUTED-WHOLE|test-fx-slow.sh,test-fx-slowz-kill.sh')"
# --timeout 8: the set's clock is 16 s, above every test's own (8, or 10 or 15 s
# for a baseline of 1 or 2 s on a busy host), so the test's clock stops the run first.
fx_run "$RUN" "$CONF_TC" "$FX" "$TMP/wit-tc" --jobs 1 --timeout 8
grep -qE '^NOTE\|test-clocks\|fixture-slow.sh\|test-fx-slow.sh=(8|10|15) test-fx-slowz-kill.sh=(8|10|15)$' <<< "$FX_OUT" \
  && pass "the run names each test's clock, from the baseline" \
  || fail "the run names each test's clock: $(grep '^NOTE|test-clocks' <<< "$FX_OUT")"
# timeout+exit: the driver exits 1 after the stopped test, where the set's clock
# killed it; either way no assertion was seen.
check "a set whose first test hangs is UNPROVEN once that test's own clock stops it, as under the set's clock" \
  "UNPROVEN|timeout+exit" "$(fx_verdict "$FX_OUT" 'return 1')|$(fx_signal "$FX_OUT" 'return 1')"
ms_tc="$(fx_field "$FX_OUT" 'return 1' 8)"
grep -qE 'TIMEOUT: test-fx-slow.sh \((8|10|15)s\) ran past its own clock; the oracle ran [0-9]+\.[0-9]s in all \(UNPROVEN' <<< "$FX_ERR" \
  && pass "  … and its note names the test and the clock that stopped it" \
  || fail "  … and its note names the test and the clock that stopped it: $FX_ERR"
grep -qE '^NOTE\|test-clock\|[^|]*\|test-fx-slow.sh \((8|10|15)s\)$' <<< "$FX_OUT" \
  && pass "  … and so does a record beside the verdict" \
  || fail "  … and so does a record beside the verdict: $(grep '^NOTE|test-clock|' <<< "$FX_OUT")"
FALSIFY_TEST_CLOCK=0 fx_run "$RUN" "$CONF_TC" "$FX" "$TMP/wit-tc0" --jobs 1 --timeout 8
ms_tc0="$(fx_field "$FX_OUT" 'return 1' 8)"
check "  … the same verdict the set's clock alone gives, FALSIFY_TEST_CLOCK=0" \
  "UNPROVEN|timeout" "$(fx_verdict "$FX_OUT" 'return 1')|$(fx_signal "$FX_OUT" 'return 1')"
! grep -q '^NOTE|test-clock' <<< "$FX_OUT" \
  && pass "  … which names no clocks" \
  || fail "  … FALSIFY_TEST_CLOCK=0 named clocks: $(grep '^NOTE|test-clock' <<< "$FX_OUT")"
[[ "$ms_tc" =~ ^[0-9]+$ && "$ms_tc0" =~ ^[0-9]+$ ]] && (( ms_tc < ms_tc0 && ms_tc0 >= 16000 )) \
  && pass "  … and reached sooner: ${ms_tc} ms against the set's clock's ${ms_tc0} ms" \
  || fail "  … not reached sooner: ${ms_tc:-?} ms with the test's clock, ${ms_tc0:-?} ms with the set's"
# A test stopped in mid-line, its last write with no newline: a line glued to the
# end of it is not what the tier reads, so it is still a timeout, not a kill.
CONF_TCP="$(conf tcp 'fixture-slow.sh|EXECUTED-WHOLE|test-fx-sel-bystander.sh,test-fx-slow-partial.sh')"
fx_run "$RUN" "$CONF_TCP" "$FX" "$TMP/wit-tcp" --jobs 1 --timeout 8
check "a test stopped in mid-line is a timeout, not a kill" \
  "UNPROVEN|timeout+exit" "$(fx_verdict "$FX_OUT" 'return 1')|$(fx_signal "$FX_OUT" 'return 1')"

# ── 11b. THE TIMEOUT FLAG MUST NAME WHO ARMED IT ──────────────────────────────
# `out` is "$FR_OUT/w$slot.log" — one file per WORKER SLOT, reused by every
# mutant that ever runs in that slot across every target — and the timeout flag
# is derived from it. So "the flag exists" only ever meant "somebody wrote it",
# while it was read as "MY oracle timed out".
#
# Those came apart on macOS, 2026-08-20, --jobs 8 --timeout 600: five mutants
# carried a `timeout` signal after running 6.6s to 59.8s of a 600-second clock.
# Two were scored UNPROVEN on a BARE `timeout` — no `exit`, no `failline`, which
# is an oracle that ran to completion and passed, i.e. a SURVIVOR. A watchdog
# that had really fired would have TERMed it and left `timeout+signal`. So a
# stale watchdog took two survivors out of the ledger's reach without a word,
# through UNPROVEN's accepted-but-not-required exemption (backlog F50).
#
# Asserted on the predicate itself, because the defect was that "the flag
# exists" and "this invocation armed it" were the same expression. Sourced in a
# SUBSHELL so run.sh's globals cannot reach this file's own state; run.sh guards
# its main with `BASH_SOURCE == $0`, so sourcing defines functions and runs
# nothing.
flag_is_mine() {   # <flagfile> <token> → run.sh's own predicate, in a subshell
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    falsify_flag_is_mine "$1" "$2" )
}

if ( set +u
     # shellcheck source=/dev/null
     source "$RUN" >/dev/null 2>&1
     declare -F falsify_flag_is_mine >/dev/null ); then
  pass "run.sh exposes falsify_flag_is_mine"
  ff="$TMP/flagcheck"; rm -f "$ff"

  flag_is_mine "$ff" "tok-a" \
    && fail "  … a missing flag is not mine" \
    || pass "  … a missing flag is not mine"

  : > "$ff"
  flag_is_mine "$ff" "tok-a" \
    && fail "  … an EMPTY flag is not mine — that is precisely what the old ': > \$flag' wrote, and it was read as this run's timeout" \
    || pass "  … an EMPTY flag is not mine (the form the old code wrote)"

  printf '%s' "tok-b" > "$ff"
  flag_is_mine "$ff" "tok-a" \
    && fail "  … ANOTHER invocation's flag is not mine — a stale watchdog's write still scores as my timeout, which is the whole finding" \
    || pass "  … another invocation's flag is not mine"

  printf '%s' "tok-a" > "$ff"
  flag_is_mine "$ff" "tok-a" \
    && pass "  … my own flag IS mine, so a real timeout is still detected" \
    || fail "  … my own flag IS mine, so a real timeout is still detected — the ownership check has disabled the timeout path outright"
  rm -f "$ff"
else
  fail "run.sh exposes falsify_flag_is_mine — without it 'the flag exists' is still the whole test, so any invocation's flag reads as this one's timeout"
  fail "  … a missing flag is not mine — there is no predicate to ask"
  fail "  … an EMPTY flag is not mine (the form the old code wrote) — there is no predicate to ask"
  fail "  … another invocation's flag is not mine — there is no predicate to ask"
  fail "  … my own flag IS mine, so a real timeout is still detected — there is no predicate to ask"
fi

# ── 11c. THE WATCHDOG MUST NOT OUTLIVE THE ORACLE IT WATCHES ─────────────────
# It used to `sleep "$limit"` blind, so it stayed alive for the rest of its clock
# after the oracle had finished — and a stale watchdog does not just sit there,
# it goes on to `kill -TERM -"$pid"` against a pid recorded up to <timeout>
# seconds earlier. Recycled by then on a busy host, that kill lands on another
# worker's live oracle and truncates it, which is how two mutants came back
# UNPROVEN on a bare `timeout` while being reliable kills (backlog F50).
#
# Asserted on the wait itself, because the property is about TIME: a blind
# `sleep "$limit"` passes the "clock expired" case below and fails the one after
# it, which is the whole difference.
# run.sh's own microsecond clock, in a subshell, so these cases measure time the
# same way the code under test does rather than with a second-resolution
# approximation of it (backlog F55).
fr_now_us_of() {
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    fr_now_us )
}

watch_until() {   # <pid> <seconds> → run.sh's own wait, in a subshell
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    falsify_watch_until "$1" "$2" )
}

if ( set +u
     # shellcheck source=/dev/null
     source "$RUN" >/dev/null 2>&1
     declare -F falsify_watch_until >/dev/null ); then
  pass "run.sh exposes falsify_watch_until"

  # A subject that outlives the clock: the wait must report the clock expiring.
  #
  # MEASURED IN MILLISECONDS, and that is a fix rather than a flourish. This
  # assertion used `$SECONDS`, whose resolution is one second: a wait of ~3.00 s
  # reads as 2 or 3 depending only on where the start landed inside a second, so
  # `>= 3` failed roughly whenever the boundaries fell badly. It did — once,
  # under full-suite load, and the message was `rc=1 after 2s` (backlog F55):
  # rc was RIGHT and only the clock reading was wrong.
  #
  # The threshold is deliberately BELOW the nominal clock. What this case has to
  # separate is "waited for the clock" from "returned immediately without
  # waiting" — a blind `return 1` finishes in single-digit milliseconds, so 2000
  # ms discriminates that with a full second of margin either side and no
  # dependence on boundary alignment.
  sleep 30 & wu_pid=$!
  wu_t0="$(fr_now_us_of)"
  watch_until "$wu_pid" 3 && wu_rc=0 || wu_rc=1
  wu_el=$(( ( $(fr_now_us_of) - wu_t0 ) / 1000 ))
  kill "$wu_pid" 2>/dev/null; wait "$wu_pid" 2>/dev/null
  if [[ "$wu_rc" -eq 1 && "$wu_el" -ge 2000 ]]; then
    pass "  … a subject that outlives the clock reports the clock expiring (${wu_el}ms)"
  else
    fail "  … a subject that outlives the clock reports the clock expiring — rc=$wu_rc after ${wu_el}ms, so a real hang would no longer time out"
  fi

  # THE ONE THAT MATTERS. A subject that exits early must end the wait EARLY. A
  # blind `sleep "$limit"` returns the right answer here and takes the full 20
  # seconds to do it — and every second of that is a watchdog holding a pid it
  # no longer owns.
  sleep 1 & wu_pid2=$!
  wu_t0="$(fr_now_us_of)"
  watch_until "$wu_pid2" 20 && wu_rc2=0 || wu_rc2=1
  wu_el2=$(( ( $(fr_now_us_of) - wu_t0 ) / 1000 ))
  wait "$wu_pid2" 2>/dev/null
  if [[ "$wu_rc2" -eq 0 && "$wu_el2" -lt 10000 ]]; then
    pass "  … a subject that exits first ends the wait immediately (${wu_el2}ms of a 20s clock)"
  else
    fail "  … a subject that exits first ends the wait immediately — rc=$wu_rc2 after ${wu_el2}ms of a 20s clock, so the watchdog outlives its oracle and still holds a pid that may be recycled"
  fi
else
  fail "run.sh exposes falsify_watch_until — without it the watchdog sleeps its whole clock and stays alive holding a stale pid"
  fail "  … a subject that outlives the clock reports the clock expiring — there is no wait to ask"
  fail "  … a subject that exits first ends the wait immediately — there is no wait to ask"
fi

# ── 11d. A WORKER THAT PRODUCES NO VERDICT MUST SAY WHY ──────────────────────
# fr_harvest reports "a mutant worker produced no verdict at all (slot N)" and
# stops there. That sentence is true and useless: it cannot tell a worker that
# exited on its own from one something else SIGKILLed. On macOS, under a clock
# tight enough to fire the watchdog, 158 of 264 mutants left the measured set
# through exactly that line with no cause recorded, and the entry filed for it
# had to stop short of a mechanism (backlog F52).
#
# The pool HELD the fact and threw it away. `wait -n` returns the finished
# child's status; the loop discarded it and then went looking for the finished
# pid with `kill -0`, which answers "does some process hold this pid" — not "is
# this still my worker". `wait -n -p` names the pid AND keeps the status.
#
# Two assertions, deliberately split. The sentence is a pure function of a wait
# status, asserted directly. The WIRING — that a killed worker's status reaches
# that sentence — is asserted by running the pool against a worker this test
# kills itself, because a cause-builder nothing calls proves nothing.
exit_cause() {   # <wait status> → run.sh's own clause, in a subshell
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    fr_exit_cause "$1" )
}

if ( set +u
     # shellcheck source=/dev/null
     source "$RUN" >/dev/null 2>&1
     declare -F fr_exit_cause >/dev/null ); then
  pass "run.sh exposes fr_exit_cause"
  check "  … 137 is named as the signal it is, not left as a number" \
        "it was KILLED BY SIGKILL" "$(exit_cause 137)"
  check "  … 143 names SIGTERM" \
        "it was KILLED BY SIGTERM" "$(exit_cause 143)"
  check "  … a worker that exited 0 having written nothing says exactly that" \
        "it exited 0 and wrote nothing" "$(exit_cause 0)"
  check "  … an ordinary failure reports its code" \
        "it exited 1" "$(exit_cause 1)"
  # 128 is an exit STATUS of 128, not signal 0. A >= that should be a > reads it
  # as a signal, which is why this case is here and not implied by the two above.
  check "  … 128 is an exit status, not signal 0" \
        "it exited 128" "$(exit_cause 128)"
  check "  … a status that was never captured is not invented" \
        "exit status not captured" "$(exit_cause "")"
else
  fail "run.sh exposes fr_exit_cause — a worker that vanishes still reports no cause"
  fail "  … 137 is named as the signal it is, not left as a number — no builder to ask"
  fail "  … 143 names SIGTERM — no builder to ask"
  fail "  … a worker that exited 0 having written nothing says exactly that — no builder to ask"
  fail "  … an ordinary failure reports its code — no builder to ask"
  fail "  … 128 is an exit status, not signal 0 — no builder to ask"
  fail "  … a status that was never captured is not invented — no builder to ask"
fi

# THE WIRING, through the real pool. A worker killed before it can write is
# exactly F52's missing mutant; the pool must name the signal that took it.
f52_killed="$( { set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  rm -f "$TMP/f52-no-result"
  ( sleep 30 ) & f52_pid=$!
  FR_PID_SLOT["$f52_pid"]=7
  FR_PID_RESULT["$f52_pid"]="$TMP/f52-no-result"
  kill -KILL "$f52_pid" 2>/dev/null
  fr_wait_for_slot
  printf 'BROKEN=%s\n' "$FR_BROKEN"
} 2>&1 )"
case "$f52_killed" in
  *'produced no verdict at all'*'KILLED BY SIGKILL'*)
    pass "the pool reports a SIGKILLed worker as killed, not merely as absent" ;;
  *'produced no verdict at all'*'exit status not captured'*)
    # NOT a pass for the pool and not a failure of it: a platform limit, stated.
    # bash 5.1's `wait -n -p` intermittently returns 127 — its own "there are no
    # unwaited-for children" — for a child that has already terminated, and then
    # no status exists to attribute. Measured: the bash-floor CI job produced
    # exactly this, and the identical job passed on re-run. The pool saying so
    # is the correct behaviour; the thing that would be wrong is inventing a
    # number, which the next assertion pins.
    pass "the pool reported an honest non-capture (bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]} supplied no status for an already-terminated child)" ;;
  *)
    fail "the pool reports a SIGKILLed worker as killed, not merely as absent — got: $(printf '%s' "$f52_killed" | tr '\n' ' ')" ;;
esac
# THE HARD ONE, and it holds on every bash: a `wait`-internal code is not a
# worker exit status. 127 means wait had nothing to report; printing "it exited
# 127" attributes to the worker a number nothing ever measured.
case "$f52_killed" in
  *'exited 127'*)
    fail "the pool reported wait's own 'no unwaited-for children' code as the worker's exit status — got: $(printf '%s' "$f52_killed" | tr '\n' ' ')" ;;
  *)
    pass "  … and never reports a wait-internal code as a worker exit status" ;;
esac
case "$f52_killed" in
  *'BROKEN=1'*) pass "  … and still counts it broken, so the run cannot pass on it" ;;
  *)            fail "  … and still counts it broken, so the run cannot pass on it — got: $(printf '%s' "$f52_killed" | tr '\n' ' ')" ;;
esac

# THE NEGATIVE CONTROL. Without it, a pool that called every worker broken would
# pass both assertions above.
f52_ok="$( { set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  rm -f "$TMP/f52-result"
  ( printf 'MUTANT|KILLED|a.sh:op:deadbeef|o.sh|1|2|exit+failline|5|x\n' > "$TMP/f52-result" ) &
  f52_pid2=$!
  # shellcheck disable=SC2034  # both are read by fr_wait_for_slot/fr_harvest, sourced above
  FR_PID_SLOT["$f52_pid2"]=3
  # shellcheck disable=SC2034  # likewise
  FR_PID_RESULT["$f52_pid2"]="$TMP/f52-result"
  fr_wait_for_slot
  printf 'BROKEN=%s KILLED=%s\n' "$FR_BROKEN" "$FR_KILLED"
} 2>&1 )"
case "$f52_ok" in
  *'BROKEN=0 KILLED=1'*) pass "  … while a worker that DID write is harvested, not reported broken" ;;
  *)                     fail "  … while a worker that DID write is harvested, not reported broken — got: $(printf '%s' "$f52_ok" | tr '\n' ' ')" ;;
esac

# THE UNSET VARIABLE. When `wait -n -p` reaps nothing — every pid the pool still
# holds was reaped already — it returns 127 and, on bash 5.2, leaves its -p
# variable UNSET ("The variable will be unset initially", bash(1)), whatever it
# held before the call. run.sh runs under `set -u`, so the next read of it ended
# the whole run: measured in CI, `run.sh: line 1657: reaped: unbound variable`,  # ref-lint: allow: a quoted error message
# every later target unscored. A slot whose worker was reaped elsewhere is that
# state, made on purpose.
u_out="$( { set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  # Sourced, run.sh returns before its own `set -uo pipefail`; a real run has
  # it, and this is the one assertion here that depends on it.
  set -u
  rm -f "$TMP/u-none"
  ( : ) & u_pid=$!
  wait "$u_pid"
  # shellcheck disable=SC2034  # read by fr_wait_for_slot/fr_harvest, sourced above
  FR_PID_SLOT["$u_pid"]=4
  # shellcheck disable=SC2034  # likewise
  FR_PID_RESULT["$u_pid"]="$TMP/u-none"
  fr_wait_for_slot
  printf 'POOL-CARRIED-ON BROKEN=%s\n' "$FR_BROKEN"; } 2>&1 )"
case "$u_out" in
  *'unbound variable'*)
    fail "a slot wait has nothing to reap for ends the run with an unbound variable — got: $(printf '%s' "$u_out" | tr '\n' ' ')" ;;
  *'POOL-CARRIED-ON BROKEN=1'*)
    pass "a slot wait has nothing to reap for (127, its -p variable unset) is harvested as broken, under set -u — not a crash" ;;
  *)
    fail "a slot wait has nothing to reap for is harvested as broken — got: $(printf '%s' "$u_out" | tr '\n' ' ')" ;;
esac

# ── a re-seed that FAILED must not be reported as one that worked ────────────
# Introduced by the seed-fidelity guard itself: once fr_seed_slot can FAIL, the
# mid-run reseed can fail too, and it was neither reported nor counted -- the
# NOTE said "re-seeded" unconditionally. Every mutant scored in that slot
# afterwards ran against a tree that is not the repo, and the run still exited 0.
rsf_out="$( { set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  rm -f "$TMP/rsf-result"
  ( printf 'NOTE|reseed-failed|a.sh:op:deadbeef|slot 3 could NOT be re-seeded; every later mutant in it runs against a tree that is not the repo\n' \
      > "$TMP/rsf-result" ) &
  rsf_pid=$!
  # shellcheck disable=SC2034  # read by fr_wait_for_slot/fr_harvest, sourced above
  FR_PID_SLOT["$rsf_pid"]=3
  # shellcheck disable=SC2034  # likewise
  FR_PID_RESULT["$rsf_pid"]="$TMP/rsf-result"
  fr_wait_for_slot
  printf 'RESEEDFAILED=%s BROKEN=%s\n' "$FR_RESEED_FAILED" "$FR_BROKEN"; } 2>&1 )"
case "$rsf_out" in
  *'RESEEDFAILED=1'*) pass "a failed re-seed is COUNTED, so the run cannot exit 0 on verdicts from a broken tree" ;;
  *) fail "a failed re-seed is COUNTED — got: $(printf '%s' "$rsf_out" | tr '\n' ' ')" ;;
esac
case "$rsf_out" in
  *'RESEED FAILED'*) pass "  … and named on stderr where it happens, not only in the summary" ;;
  *) fail "  … and named on stderr where it happens — got: $(printf '%s' "$rsf_out" | tr '\n' ' ')" ;;
esac
# The note must not ALSO read as a successful reseed, which is what made the
# regression invisible: the two share a prefix.
case "$rsf_out" in
  *'|reseed|'*) fail "  … and is not also reported as a successful re-seed" ;;
  *) pass "  … and is not also reported as a successful re-seed" ;;
esac

# ── 11e. A FOREIGN TIMEOUT FLAG MUST NAME BOTH TOKENS ────────────────────────
# On macOS at --jobs 32 --timeout 5, a watchdog belonging to another invocation
# killed a live oracle twice in one run. The NOTE said "slot 0 held a timeout
# flag armed by 50776.1787249974304247, not by this run" — a bare pid, of a
# process that had already exited, with nothing to compare it against. It named
# the event and identified nobody (backlog F53).
#
# Two changes, asserted separately. The token now carries the SLOT and MUTANT
# that armed it, so a foreign token names a place in the run rather than a dead
# pid. And the NOTE prints this invocation's own token beside the foreign one,
# because one token identifies nothing — a pair identifies a leak.
token_of() {   # <label> → run.sh's own token builder, in a subshell
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    fr_token "$1" )
}

if ( set +u
     # shellcheck source=/dev/null
     source "$RUN" >/dev/null 2>&1
     declare -F fr_token >/dev/null ); then
  pass "run.sh exposes fr_token"
  f53_t1="$(token_of 's3.m47')"
  if [[ "$f53_t1" =~ ^s3\.m47\.[0-9]+\.[0-9]+$ ]]; then
    pass "  … the token leads with the slot and mutant that armed it ($f53_t1)"
  else
    fail "  … the token leads with the slot and mutant that armed it — got '$f53_t1', so a foreign flag still names only a dead pid"
  fi
  # Uniqueness is what makes the ownership check an ownership check at all.
  f53_t2="$(token_of 's3.m47')"
  [[ "$f53_t1" != "$f53_t2" ]] \
    && pass "  … and two invocations with the SAME label still differ" \
    || fail "  … and two invocations with the SAME label still differ — both were '$f53_t1', so one worker's flag reads as another's"
  # An unlabelled call must not produce a leading empty field: '.1234.5678' looks
  # like a truncated token rather than an unlabelled one.
  f53_t3="$(token_of '')"
  [[ "$f53_t3" == '?.'* ]] \
    && pass "  … and an unlabelled token says so rather than leading with a dot" \
    || fail "  … and an unlabelled token says so rather than leading with a dot — got '$f53_t3'"
else
  fail "run.sh exposes fr_token — the flag token is built inline and cannot be asserted"
  fail "  … the token leads with the slot and mutant that armed it — no builder to ask"
  fail "  … and two invocations with the SAME label still differ — no builder to ask"
  fail "  … and an unlabelled token says so rather than leading with a dot — no builder to ask"
fi

if ( set +u
     # shellcheck source=/dev/null
     source "$RUN" >/dev/null 2>&1
     declare -F fr_foreign_note >/dev/null ); then
  pass "run.sh exposes fr_foreign_note"
  f53_note="$( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    fr_foreign_note 'a.sh:op:deadbeef' 7 'THEIRS.111.222' 'MINE.333.444' )"
  case "$f53_note" in
    *'THEIRS.111.222'*'MINE.333.444'*)
      pass "  … and the note names the foreign token AND this invocation's own" ;;
    *'THEIRS.111.222'*)
      fail "  … and the note names the foreign token AND this invocation's own — only the foreign one is there, which is the state F53 was filed in: $f53_note" ;;
    *)
      fail "  … and the note names the foreign token AND this invocation's own — got: $f53_note" ;;
  esac
else
  fail "run.sh exposes fr_foreign_note — the note is built inline and cannot be asserted"
  fail "  … and the note names the foreign token AND this invocation's own — no builder to ask"
fi

# THE WIRING, end to end. A fixture oracle that arms this slot's flag WHILE the
# oracle is running stands in for another invocation's watchdog — the F53 event,
# without needing a second worker to leak one. Nothing else in this file reaches
# the foreign-flag branch of falsify_run_oracle.
cat > "$FX/tests/test-fx-plantflag.sh" <<'PLANT'
#!/usr/bin/env bash
set -uo pipefail
# Stands in for a watchdog belonging to some other invocation.
if [[ -n "${FX_PLANT_FLAG:-}" ]]; then
  printf 'someone-elses-worker.99999.1700000000000000' > "$FX_PLANT_FLAG"
fi
printf 'PASS: plantflag ran\n'
PLANT
chmod +x "$FX/tests/test-fx-plantflag.sh"

f53_wire="$( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  export FX_PLANT_FLAG="$TMP/f53.log.timedout"
  rm -f "$TMP/f53.log" "$TMP/f53.log.timedout"
  falsify_run_oracle "$FX" "test-fx-plantflag.sh" "$TMP/f53.log" 30 "s7.m42"
  printf 'timedout=%s foreign=%s mine=%s\n' \
    "$FALSIFY_TIMED_OUT" "$FALSIFY_FOREIGN_FLAG" "$FALSIFY_TOKEN" )"
case "$f53_wire" in
  *'timedout=0'*) pass "a flag armed by someone else is NOT scored as a timeout" ;;
  *)              fail "a flag armed by someone else is NOT scored as a timeout — got: $f53_wire" ;;
esac
case "$f53_wire" in
  *'foreign=someone-elses-worker.99999.1700000000000000'*)
    pass "  … and the foreign token is reported verbatim" ;;
  *)
    fail "  … and the foreign token is reported verbatim — got: $f53_wire" ;;
esac
case "$f53_wire" in
  *'mine=s7.m42.'*)
    pass "  … and this invocation's own token names the slot and mutant it was given" ;;
  *)
    fail "  … and this invocation's own token names the slot and mutant it was given — got: $f53_wire" ;;
esac

# THE NEGATIVE CONTROL. Without it, a build that reported EVERY flag as foreign
# would pass all three assertions above.
f53_clean="$( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  unset FX_PLANT_FLAG
  rm -f "$TMP/f53b.log" "$TMP/f53b.log.timedout"
  falsify_run_oracle "$FX" "test-fx-plantflag.sh" "$TMP/f53b.log" 30 "s1.m1"
  printf 'timedout=%s foreign=[%s]\n' "$FALSIFY_TIMED_OUT" "$FALSIFY_FOREIGN_FLAG" )"
case "$f53_clean" in
  *'timedout=0 foreign=[]'*) pass "  … while a run that nobody interfered with reports no foreign flag" ;;
  *)                         fail "  … while a run that nobody interfered with reports no foreign flag — got: $f53_clean" ;;
esac

# ── 11f. ARMING THE FLAG MUST BE ATOMIC ──────────────────────────────────────
# F53 was filed as "a watchdog from another invocation killed a live oracle".
# It was not. The macOS run that F53's own instrumentation asked for came back
# with the two tokens printed side by side, and they were THE SAME STRING:
#
#   slot 1 held a timeout flag armed by s1.m2.67442.1787254686507373, not by
#   this invocation, whose own token was s1.m2.67442.1787254686507373
#
# `printf '%s' "$token" > "$flag"` is two steps. The redirection creates and
# truncates the destination; the token lands afterwards. falsify_flag_is_mine
# read it in between, got an incomplete file, and could only call it somebody
# else's — while the reporter, reading again microseconds later, got the whole
# token. A worker mistaking its OWN flag, not a leak from anyone.
#
# The contract assertions below are necessary and would not have caught it. The
# LAST one is the guard: it makes the write slow, on purpose, and asserts that
# the destination does not exist while the token is still being produced. That
# is the only assertion here that fails on the code F53 was filed against.
arm_flag() {   # <flagfile> <token> → run.sh's own writer, in a subshell
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    falsify_arm_flag "$1" "$2" )
}

if ( set +u
     # shellcheck source=/dev/null
     source "$RUN" >/dev/null 2>&1
     declare -F falsify_arm_flag >/dev/null ); then
  pass "run.sh exposes falsify_arm_flag"
  f53f="$TMP/arm.flag"; rm -f "$f53f"
  arm_flag "$f53f" "s2.m9.1234.5678"
  check "  … the flag holds exactly the token" "s2.m9.1234.5678" "$(cat "$f53f" 2>/dev/null)"
  # A slot's flag is reused across every mutant that runs in it, so overwriting
  # a stale one is the normal case, not an edge case.
  arm_flag "$f53f" "s2.m10.1234.9999"
  check "  … arming again replaces the previous token" "s2.m10.1234.9999" "$(cat "$f53f" 2>/dev/null)"
  if [[ -z "$(ls "$TMP"/arm.flag.*.arming 2>/dev/null)" ]]; then
    pass "  … and leaves no half-written temporary behind"
  else
    fail "  … and leaves no half-written temporary behind — $(ls "$TMP"/arm.flag.*.arming 2>/dev/null | tr '\n' ' ')"
  fi
  # And the round trip: what it writes must read back as MINE, or the ownership
  # check and the writer disagree about what a token is.
  if flag_is_mine "$f53f" "s2.m10.1234.9999"; then
    pass "  … and what it wrote reads back as this invocation's own"
  else
    fail "  … and what it wrote reads back as this invocation's own — the writer and falsify_flag_is_mine disagree"
  fi

  # ── THE GUARD ──────────────────────────────────────────────────────────────
  # `printf` is overridden with a shell function, which takes precedence over
  # the builtin, so the token takes two seconds to be produced. Nothing else
  # about the writer changes. Then, one second in, the destination is examined:
  #
  #   rename      the token is being built somewhere else — destination ABSENT
  #   redirection the destination was created first — present, and EMPTY
  #
  # Whole-second sleeps rather than fractions, because this assertion has to
  # mean the same thing on a loaded macOS host as it does in the container.
  f53g="$TMP/arm-slow.flag"
  rm -f "$f53g" "$TMP"/arm-slow.flag.*.arming
  f53_mid="$( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    printf() {                       # slow ONLY the token write, nothing else
      if [[ "${1:-}" == '%s' && "${2:-}" == s9.* ]]; then sleep 2; fi
      builtin printf "$@"
    }
    falsify_arm_flag "$f53g" "s9.m1.4242.777" &
    sleep 1
    if [[ -e "$f53g" ]]; then builtin printf 'PRESENT:%s' "$(cat "$f53g" 2>/dev/null)"
    else                      builtin printf 'ABSENT'; fi
    wait )"
  case "$f53_mid" in
    ABSENT)
      pass "the destination does not exist while the token is still being written" ;;
    PRESENT:)
      fail "the destination does not exist while the token is still being written — it exists and is EMPTY, which is exactly the state a reader calls somebody else's flag (backlog F53)" ;;
    *)
      fail "the destination does not exist while the token is still being written — got '$f53_mid'" ;;
  esac
  # And it must still arrive. An arm that never completes would pass the
  # assertion above for the wrong reason.
  check "  … and the token does arrive once the write completes" "s9.m1.4242.777" "$(cat "$f53g" 2>/dev/null)"
else
  fail "run.sh exposes falsify_arm_flag — the flag is written by a bare redirection, which a reader can catch half-done"
  fail "  … the flag holds exactly the token — no writer to ask"
  fail "  … arming again replaces the previous token — no writer to ask"
  fail "  … and leaves no half-written temporary behind — no writer to ask"
  fail "  … and what it wrote reads back as this invocation's own — no writer to ask"
  fail "the destination does not exist while the token is still being written — no writer to ask"
  fail "  … and the token does arrive once the write completes — no writer to ask"
fi

# ── 12. Selections that must fail loudly rather than verify nothing ───────────
fx_run "$RUN" "$CONF_GREPPED" "$FX" "$TMP/wit-g" --jobs 1
check "a GREPPED-ONLY-only map is refused (exit 2), never silently empty" "2" "$FX_RC"
grep -q 'GREPPED-ONLY' <<< "$FX_ERR" \
  && pass "  … saying the rows were skipped by category" \
  || fail "  … saying the rows were skipped by category: $FX_ERR"

# An ACTIVE EXECUTED-PARTIAL row mutates its named functions only (GAP-3):
# fx_bigger's `if` line, never fx_never_called's `return 0`.
fx_run "$RUN" "$CONF_PARTIAL" "$FX" "$TMP/wit-p" --jobs 1 --controls 0
check "an ACTIVE EXECUTED-PARTIAL row runs (exit 0)" "0" "$FX_RC"
check "  … mutating only the named function's lines" "4" \
  "$(awk -F'|' '$1 == "MUTANT" { print $6 }' <<< "$FX_OUT" | sort -u | tr -d '\n')"
check "  … and never the function it does not name" "0" "$(grep -c '^MUTANT|.*|  return 1$' <<< "$FX_OUT")"

fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-x" --jobs 0
check "--jobs 0 is refused (exit 2)" "2" "$FX_RC"
fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-x" --nonsense
check "an unknown option is refused (exit 2)" "2" "$FX_RC"

# ── 12b. --exclude-target is --target's complement ───────────────────────────
# CI splits the corpus over two jobs, one with --target X and one with
# --exclude-target X, so the pair must cover every active row exactly once.
# fixture-slow.sh is the row left out: excluding it must leave fixture-lib.sh
# measured and fixture-slow.sh not even baselined.
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-excl" --jobs 2 --controls 0 --exclude-target fixture-slow.sh
check "--exclude-target runs the rest of the corpus (exit 0)" "0" "$FX_RC"
check "  … measuring the target it did not name" "1" "$(grep -c '^TARGET|fixture-lib.sh|' <<< "$FX_OUT")"
check "  … and never touching the one it did" "0" "$(grep -c 'fixture-slow.sh' <<< "$FX_OUT")"
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-excl2" --jobs 1 --controls 0 --exclude-target nosuch.sh
check "--exclude-target naming no active row is refused (exit 2)" "2" "$FX_RC"
grep -q 'exclude-target nosuch.sh matches no active row' <<< "$FX_ERR" \
  && pass "  … naming the filter that matched nothing, not running the whole corpus" \
  || fail "  … naming the filter that matched nothing, not running the whole corpus: $FX_ERR"
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-excl3" --jobs 1 --controls 0 \
  --target fixture-lib.sh --exclude-target fixture-lib.sh
check "--target and --exclude-target of one file select nothing and are refused (exit 2)" "2" "$FX_RC"
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-excl4" --jobs 1 --controls 0 --exclude-target ''
check "an empty --exclude-target is refused (exit 2), not read as no filter" "2" "$FX_RC"
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-excl5" --jobs 1 --controls 0 --target ''
check "an empty --target is refused (exit 2), not read as no filter" "2" "$FX_RC"
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-excl6" --jobs 1 --controls 0 \
  --target nosuch.sh --exclude-target fixture-slow.sh
grep -q -- '--target nosuch.sh matches no active row' <<< "$FX_ERR" \
  && pass "a --target that matches nothing is named as such beside a valid --exclude-target" \
  || fail "a --target that matches nothing is named as such beside a valid --exclude-target: $FX_ERR"

# ── 12a'. an oracle that reads its stdin does not cut the list short ─────────
# The runner reads its list of mutants on a descriptor of its own and runs
# every oracle with /dev/null for stdin, so oracle S, which fails on anything
# in its stdin and reads it to the end, passes its baseline though the runner
# is handed a line, and sees every mutant oracle A sees. --jobs 1: one worker,
# so the first mutant's run would have eaten everything after it.
fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-stdin-a" --jobs 1 --controls 0
n_a="$(grep -c '^MUTANT|' <<< "$FX_OUT")"
fx_run "$RUN" "$CONF_STDIN" "$FX" "$TMP/wit-stdin" --jobs 1 --controls 0 <<< "a line on the runner's stdin"
check "an oracle that reads its stdin runs (exit 0)" "0" "$FX_RC"
(( n_a > 1 )) && [[ "$(grep -c '^MUTANT|' <<< "$FX_OUT")" == "$n_a" ]] \
  && pass "  … and every mutant of the list is run ($n_a)" \
  || fail "  … and every mutant of the list is run: $(grep -c '^MUTANT|' <<< "$FX_OUT") of $n_a"

# ── 12b'. --slice K/N: slices 1..N of a target cover it exactly once ────────
# (GAP-28.) CI runs project.sh as N jobs, one slice each, so the slices must
# partition the target's mutants, keep every mutant of one identity together,
# and name the identities they left to the other slices, which check-ledger.sh
# skips rather than calls stale.
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-whole" --jobs 2 --controls 0 --target fixture-lib.sh
whole="$(awk -F'|' '$1 == "MUTANT" { print $3 "|" $NF }' <<< "$FX_OUT" | sort)"
slice_all="" slice_rc=0 slice_out=()
for k in 1 2; do
  fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-slice$k" --jobs 2 --controls 0 --target fixture-lib.sh --slice "$k/2"
  (( FX_RC == 0 )) || slice_rc="$FX_RC"
  slice_all+="$(awk -F'|' '$1 == "MUTANT" { print $3 "|" $NF }' <<< "$FX_OUT")"$'\n'
  slice_out[k]="$FX_OUT"
done
check "--slice 1/2 and 2/2 both run (exit 0)" "0" "$slice_rc"
check "  … and together run every mutant of the whole run, each once" "$whole" "$(grep . <<< "$slice_all" | sort)"
ids1="$(awk -F'|' '$1 == "MUTANT" { print $3 }' <<< "${slice_out[1]}" | sort -u)"
ids2="$(awk -F'|' '$1 == "MUTANT" { print $3 }' <<< "${slice_out[2]}" | sort -u)"
[[ -n "$ids1" && -n "$ids2" && -z "$(comm -12 <(printf '%s\n' "$ids1") <(printf '%s\n' "$ids2"))" ]] \
  && pass "  … no identity in both slices, neither slice empty" \
  || fail "  … no identity in both slices, neither slice empty: [$ids1] [$ids2]"
# Dealt to the slice with the fewest mutants so far: the two differ by no more
# than the largest number of mutants one identity carries.
n1="$(grep -c '^MUTANT|' <<< "${slice_out[1]}")"; n2="$(grep -c '^MUTANT|' <<< "${slice_out[2]}")"
big="$(awk -F'|' '{ print $1 }' <<< "$whole" | sort | uniq -c | sort -rn | awk 'NR == 1 { print $1 }')"
(( (n1 > n2 ? n1 - n2 : n2 - n1) <= big )) \
  && pass "  … holding as many mutants as their identities allow ($n1 and $n2)" \
  || fail "  … holding as many mutants as their identities allow: $n1 and $n2, an identity holds at most $big"
check "  … each slice names the other's identities as ELSEWHERE" "$ids2" \
  "$(awk -F'|' '$1 == "ELSEWHERE" && $3 == "2/2" { print $2 }' <<< "${slice_out[1]}" | sort)"
check "  … and records its slice and counts" "1" \
  "$(grep -cE "^SLICE\|fixture-lib.sh\|1/2\|$(grep -c '^MUTANT|' <<< "${slice_out[1]}")\|$(grep -c . <<< "$whole")$" <<< "${slice_out[1]}")"
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-listslice" --target fixture-lib.sh --slice 2/2 --list-targets
check "--list-targets with --slice names the slice" "fixture-lib.sh 2/2" "$FX_OUT"
for bad in 3/2 0/2 2 x/2 ''; do
  fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-badslice" --jobs 1 --controls 0 --target fixture-lib.sh --slice "$bad"
  check "--slice '$bad' is refused (exit 2)" "2" "$FX_RC"
done
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-bigslice" --jobs 1 --controls 0 --target fixture-lib.sh --slice 99/99
[[ "$FX_RC" -ne 0 ]] && grep -q 'holds no mutant' <<< "$FX_ERR" && ! grep -q '^MUTANT|' <<< "$FX_OUT" \
  && pass "a slice past the target's identities is refused, naming why, not run empty" \
  || fail "a slice past the target's identities is refused, naming why, not run empty (rc=$FX_RC): $FX_ERR"

# ── 12b''. --slice K/N of a run of several targets: each target is sliced ──
# (Bugs review TST-43.) CI's rest-K shards run every target without a shard
# of its own, sliced: each selected target's mutants are dealt among the N
# slices on their own, so slices 1..N cover every target exactly once, each
# slice runs a share of every target, and names the rest of each as
# ELSEWHERE. A second fixture target with more than one identity and its own
# oracle, in a copy of the fixture repo; fixture-slow.sh has one identity,
# which a second slice would hold none of: such a slice is refused in a run
# of several targets too, which CI's rest-K shards rely on to fail loudly.
FXM="$TMP/repo-multi"
cp -a "$FX" "$FXM"
cp "$FXM/fixture-lib.sh" "$FXM/fixture-lib2.sh"
sed 's|fixture-lib\.sh|fixture-lib2.sh|g' "$FXM/tests/test-fx-a.sh" > "$FXM/tests/test-fx-a2.sh"
( cd "$FXM" && git add -A && git -c user.email=t@example -c user.name=t commit -qm multi ) >/dev/null 2>&1
CONF_MULTI="$(conf multi 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-a.sh
fixture-lib2.sh|EXECUTED-WHOLE|test-fx-a2.sh')"
fx_run "$RUN" "$CONF_MULTI" "$FXM" "$TMP/wit-mwhole" --jobs 2 --controls 0
mwhole="$(awk -F'|' '$1 == "MUTANT" { print $3 "|" $NF }' <<< "$FX_OUT" | sort)"
mslice_all="" mslice_rc=0 mslice_out=()
for k in 1 2; do
  fx_run "$RUN" "$CONF_MULTI" "$FXM" "$TMP/wit-mslice$k" --jobs 2 --controls 0 --slice "$k/2"
  (( FX_RC == 0 )) || mslice_rc="$FX_RC"
  mslice_all+="$(awk -F'|' '$1 == "MUTANT" { print $3 "|" $NF }' <<< "$FX_OUT")"$'\n'
  mslice_out[k]="$FX_OUT"
done
check "--slice 1/2 and 2/2 of a two-target run both run (exit 0)" "0" "$mslice_rc"
for t in fixture-lib.sh fixture-lib2.sh; do
  check "  … $t: together they run every mutant of its whole run, each once" \
    "$(grep -F "$t:" <<< "$mwhole")" "$(grep -F "$t:" <<< "$mslice_all" | sort)"
  for k in 1 2; do
    o=$(( 3 - k ))
    mids="$(awk -F'|' -v t="$t:" '$1 == "MUTANT" && index($3, t) == 1 { print $3 }' <<< "${mslice_out[k]}" | sort -u)"
    [[ -n "$mids" ]] && pass "  … $t: slice $k/2 runs a share of it" || fail "  … $t: slice $k/2 runs a share of it (none)"
    check "  … $t: slice $k/2 names slice $o/2's identities as ELSEWHERE" \
      "$(awk -F'|' -v t="$t:" '$1 == "MUTANT" && index($3, t) == 1 { print $3 }' <<< "${mslice_out[o]}" | sort -u)" \
      "$(awk -F'|' -v t="$t:" -v s="$o/2" '$1 == "ELSEWHERE" && index($2, t) == 1 && $3 == s { print $2 }' <<< "${mslice_out[k]}" | sort)"
    check "  … $t: slice $k/2 records one SLICE line" "1" "$(grep -c "^SLICE|$t|$k/2|" <<< "${mslice_out[k]}")"
  done
done
fx_run "$RUN" "$CONF_MULTI" "$FXM" "$TMP/wit-mlist" --slice 2/2 --list-targets
check "--list-targets with --slice names every target's slice" "fixture-lib.sh 2/2
fixture-lib2.sh 2/2" "$(LC_ALL=C sort <<< "$FX_OUT")"
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-mbig" --jobs 1 --controls 0 --slice 2/2
[[ "$FX_RC" -ne 0 ]] && grep -qF -- '--slice 2/2 of fixture-slow.sh holds no mutant' <<< "$FX_ERR" \
  && ! grep -q '^MUTANT|' <<< "$FX_OUT" \
  && pass "a slice of a run of several targets that holds none of one target's mutants is refused, naming it" \
  || fail "a slice of a run of several targets that holds none of one target's mutants is refused, naming it (rc=$FX_RC): $FX_ERR"

# ── 12c. --deep: only deep.conf's targets, under only their extra operators ──
# (GAP-4.) fixture-lib.sh has one simple statement, fx_never_called's
# `return 0`, so stmt-delete gives it exactly one mutant; fixture-slow.sh is
# not in the deep map and must not even be baselined.
deep() { printf '%s\n' "$2" > "$TMP/$1.deep"; printf '%s' "$TMP/$1.deep"; }
DEEP_OK="$(deep ok '# a comment, and a blank line

fixture-lib.sh|stmt-delete|fixture: measured')"
FALSIFY_DEEP_CONF="$DEEP_OK" fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-deep" --jobs 1 --controls 0 --deep
check "--deep runs the targets the deep map names (exit 0)" "0" "$FX_RC"
check "  … announcing the pass as deep in the RUN record" "1" "$(grep -c '^RUN|.*|operators=deep|' <<< "$FX_OUT")"
check "  … and the target's own operators in an OPERATORS record" "1" "$(grep -cx 'OPERATORS|fixture-lib.sh|stmt-delete' <<< "$FX_OUT")"
check "  … generating its stmt-delete mutant and nothing else" \
  "fixture-lib.sh:stmt-delete" "$(awk -F'|' '$1 == "MUTANT" { split($3, a, ":"); print a[1] ":" a[2] }' <<< "$FX_OUT" | sort -u | tr -d '\n')"
check "  … which survives (nothing calls fx_never_called)" "SURVIVED" "$(fx_verdict "$FX_OUT" '|  :')"
check "  … and leaves a target the map does not name unmeasured" "0" "$(grep -c '^BASELINE|fixture-slow.sh' <<< "$FX_OUT")"
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-nodeep" --jobs 1 --controls 0 --target fixture-lib.sh
check "a default run records each target's operators too" "1" \
  "$(grep -cx 'OPERATORS|fixture-lib.sh|cond-negate logic-flip return-flip cmp-flip' <<< "$FX_OUT")"
FALSIFY_DEEP_CONF="$DEEP_OK" fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-deep2" --jobs 1 --deep --operators cond-negate
check "--deep with --operators is refused (exit 2)" "2" "$FX_RC"
FALSIFY_DEEP_CONF="$(deep inactive 'nosuch.sh|stmt-delete|why')" fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-deep3" --jobs 1 --deep
check "a deep row for a target that is not active is refused (exit 2)" "2" "$FX_RC"
grep -q 'nosuch.sh is not an active EXECUTED-\* row' <<< "$FX_ERR" \
  && pass "  … naming it" || fail "  … naming it: $FX_ERR"
FALSIFY_DEEP_CONF="$(deep noreason 'fixture-lib.sh|stmt-delete|  ')" fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-deep4" --jobs 1 --deep
check "a deep row with no reason is refused (exit 2)" "2" "$FX_RC"
FALSIFY_DEEP_CONF="$(deep badop 'fixture-lib.sh|stmt-erase|why')" fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-deep5" --jobs 1 --deep
check "a deep row naming an unknown operator is refused (exit 2)" "2" "$FX_RC"
FALSIFY_DEEP_CONF="$(deep dup 'fixture-lib.sh|stmt-delete|one
fixture-lib.sh|stream-flip|two')" fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-deep7" --jobs 1 --deep
check "two deep rows for one target are refused (exit 2), not the later one silently kept" "2" "$FX_RC"
fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-noops" --jobs 1 --controls 0 --operators ''
[[ "$FX_RC" -ne 0 ]] && ! grep -q '^MUTANT|' <<< "$FX_OUT" \
  && pass "--operators '' is refused, never read as the default set" \
  || fail "--operators '' ran (rc=$FX_RC, $(grep -c '^MUTANT|' <<< "$FX_OUT") mutants) — an empty operator list must not become the defaults"
# A deep row on an EXECUTED-PARTIAL target keeps its unit: the deep operators
# apply to the named functions only (fx_bigger's line 4, never line 7).
FALSIFY_DEEP_CONF="$(deep partial 'fixture-lib.sh|cond-negate|fixture')" fx_run "$RUN" "$CONF_PARTIAL" "$FX" "$TMP/wit-deep8" --jobs 1 --controls 0 --deep
check "a deep row on an EXECUTED-PARTIAL target runs (exit 0)" "0" "$FX_RC"
check "  … over its named functions only" "4" "$(awk -F'|' '$1 == "MUTANT" { print $6 }' <<< "$FX_OUT" | sort -u | tr -d '\n')"
FALSIFY_DEEP_CONF="$DEEP_OK" fx_run "$RUN" "$CONF_TWO" "$FX" "$TMP/wit-deep6" --jobs 1 --deep --target fixture-slow.sh
check "--deep with a selection the deep map does not cover is refused (exit 2)" "2" "$FX_RC"

# ── 12d. --select-oracles: run only the oracles whose trace covers the line ───
# (GAP-2.) Verdicts must be the FULL set's: a selected subset that kills is a
# kill of the full set; one that survives is confirmed by the rest of the set.
CONF_SEL="$(conf sel 'fixture-sel.sh|EXECUTED-WHOLE|test-fx-sel-one.sh,test-fx-sel-mixed.sh,test-fx-sel-strict.sh,test-fx-sel-shy.sh')"
fx_run "$RUN" "$CONF_SEL" "$FX" "$TMP/wit-sel-full" --jobs 1 --controls 0
full_verdicts="$(awk -F'|' '$1 == "MUTANT" { print $3 "|" $2 "|" $7 }' <<< "$FX_OUT" | sort)"
fx_run "$RUN" "$CONF_SEL" "$FX" "$TMP/wit-sel" --jobs 1 --controls 0 --select-oracles
check "--select-oracles runs (exit 0)" "0" "$FX_RC"
sel_verdicts="$(awk -F'|' '$1 == "MUTANT" { print $3 "|" $2 "|" $7 }' <<< "$FX_OUT" | sort)"
[[ -n "$sel_verdicts" && "$sel_verdicts" == "$full_verdicts" ]] \
  && pass "  … and every verdict, and its signal, is the one the full oracle set gives" \
  || fail "  … verdicts differ from the full set's — full: $(tr '\n' ' ' <<< "$full_verdicts") selected: $(tr '\n' ' ' <<< "$sel_verdicts")"
# shy went red under the trace, so it is ALL: always selected. strict and mixed
# do not reach sel_one and are left out.
check "  … a sel_one mutant is decided by the one oracle that traced it, plus the always-selected" \
  "test-fx-sel-one.sh,test-fx-sel-shy.sh" \
  "$(awk -F'|' '$1 == "MUTANT" && $6 == 4 { print $4; exit }' <<< "$FX_OUT")"
[[ "$(grep -c '^NOTE|selection-miss|fixture-sel.sh:' <<< "$FX_OUT")" -ge 1 ]] \
  && pass "  … a sel_two mutant the selected oracle missed is confirmed by the rest of the set, and the miss is recorded" \
  || fail "  … no selection-miss recorded for sel_two (out: $(grep -E '^(MUTANT|NOTE)\|' <<< "$FX_OUT" | tr '\n' ' '))"
grep -q '^NOTE|selection|fixture-sel.sh|' <<< "$FX_OUT" \
  && pass "  … and the coverage pass reports what it mapped" \
  || fail "  … the coverage pass reported nothing"
sel_note="$(grep '^NOTE|selection|fixture-sel.sh|' <<< "$FX_OUT")"
check "  … a run under set -u from a bash -c is traced to the end (the prompt expands with no BASH_SOURCE)" \
  "test-fx-sel-strict.sh=2" "$(grep -o 'test-fx-sel-strict.sh=[^ ]*' <<< "$sel_note")"
check "  … and an oracle that goes red when traced counts as covering every line" \
  "test-fx-sel-shy.sh=ALL(red-when-traced)" "$(grep -o 'test-fx-sel-shy.sh=[^ ]*' <<< "$sel_note")"
CONF_SEL_ORDER="$(conf selorder 'fixture-sel.sh|EXECUTED-WHOLE|test-fx-sel-copy.sh,test-fx-sel-one.sh,test-fx-sel-mixed.sh')"
fx_run "$RUN" "$CONF_SEL_ORDER" "$FX" "$TMP/wit-sel-order" --jobs 1 --controls 0 --select-oracles
check "  … an untraced oracle listed first shifts no map: a sel_one mutant is decided by {copy, one}" \
  "test-fx-sel-copy.sh,test-fx-sel-one.sh" "$(awk -F'|' '$1 == "MUTANT" && $6 == 4 { print $4; exit }' <<< "$FX_OUT")"
CONF_SEL_ML="$(conf selml 'fixture-sel.sh|EXECUTED-WHOLE|test-fx-sel-bystander.sh,test-fx-sel-copy.sh,test-fx-sel-four.sh,test-fx-sel-one.sh')"
fx_run "$RUN" "$CONF_SEL_ML" "$FX" "$TMP/wit-sel-ml" --jobs 1 --controls 0 --select-oracles
sel_note="$(grep '^NOTE|selection|fixture-sel.sh|' <<< "$FX_OUT")"
check "  … an untraced oracle that passes with the target gutted is NONE" \
  "test-fx-sel-bystander.sh=NONE(passes-gutted)" "$(grep -o 'test-fx-sel-bystander.sh=[^ ]*' <<< "$sel_note")"
check "  … one that fails gutted stays ALL" \
  "test-fx-sel-copy.sh=ALL" "$(grep -o 'test-fx-sel-copy.sh=[^ ]*' <<< "$sel_note")"
check "  … and a NONE oracle is selected for no mutant: sel_one's go to {copy, one}" \
  "test-fx-sel-copy.sh,test-fx-sel-one.sh" \
  "$(awk -F'|' '$1 == "MUTANT" && $6 == 4 { print $4 }' <<< "$FX_OUT" | sort -u | tr '\n' ' ' | sed 's/ $//')"
check "  … a line inside a multi-line awk program (bash reports its first line) goes to the oracle that ran the command" \
  "test-fx-sel-copy.sh,test-fx-sel-four.sh" \
  "$(awk -F'|' '$1 == "MUTANT" && $6 == 14 { print $4 }' <<< "$FX_OUT" | sort -u | tr '\n' ' ' | sed 's/ $//')"
check "  … and a condition's first line (bash reports its last) to the oracle that ran the condition" \
  "test-fx-sel-copy.sh,test-fx-sel-four.sh" \
  "$(awk -F'|' '$1 == "MUTANT" && $6 == 18 { print $4 }' <<< "$FX_OUT" | sort -u | tr '\n' ' ' | sed 's/ $//')"
check "  … both killed" "KILLED" \
  "$(awk -F'|' '$1 == "MUTANT" && ($6 == 14 || $6 == 18) { print $2 }' <<< "$FX_OUT" | sort -u | tr '\n' ' ' | sed 's/ $//')"
# What a subset must not decide alone (review of 229eab8).
CONF_SEL_EX="$(conf selex 'fixture-sel.sh|EXECUTED-PARTIAL|test-fx-sel-errexit.sh,test-fx-sel-mixed.sh|sel_six')"
fx_run "$RUN" "$CONF_SEL_EX" "$FX" "$TMP/wit-sel-ex" --jobs 2 --controls 0 --select-oracles
check "  … a subset that kills with no assertion is re-run whole: sel_six's kills carry the set's FAIL: line" \
  "exit+failline" "$(awk -F'|' '$1 == "MUTANT" && $6 == 22 { print $7 }' <<< "$FX_OUT" | sort -u | tr '\n' ' ' | sed 's/ $//')"
check "  … so none is assertless" "0" "$(awk -F'|' '$1 == "ASSERTLESS" { print $2 }' <<< "$FX_OUT")"
[[ "$(grep -c '^NOTE|selection-rerun|fixture-sel.sh:' <<< "$FX_OUT")" -ge 1 ]] \
  && pass "  … and each re-run is recorded" \
  || fail "  … no selection-rerun recorded (out: $(grep -E '^(MUTANT|NOTE)\|' <<< "$FX_OUT" | tr '\n' ' '))"
grep -q '^NOTE|selection-total|-|0 mutant(s) missed by their subset and killed by the rest of the set; [1-9]' <<< "$FX_OUT" \
  && pass "  … and counted at the end" \
  || fail "  … the run's selection total is missing or wrong (got: $(grep '^NOTE|selection-total|' <<< "$FX_OUT"))"
CONF_SEL_ALONE="$(conf selalone 'fixture-sel.sh|EXECUTED-PARTIAL|test-fx-sel-aaa.sh,test-fx-sel-needy.sh,test-fx-sel-one.sh|sel_three')"
fx_run "$RUN" "$CONF_SEL_ALONE" "$FX" "$TMP/wit-sel-alone" --jobs 2 --controls 0 --select-oracles
grep -q '^NOTE|selection|fixture-sel.sh|off: test-fx-sel-needy.sh ' <<< "$FX_OUT" \
  && pass "  … an oracle red on its own on the pristine tree turns selection off for the target" \
  || fail "  … selection stayed on beside an oracle that is red alone (got: $(grep '^NOTE|selection|' <<< "$FX_OUT"))"
check "  … so sel_three, which no member tests, survives the whole set rather than the red one alone" \
  "SURVIVED|test-fx-sel-aaa.sh,test-fx-sel-needy.sh,test-fx-sel-one.sh" \
  "$(awk -F'|' '$1 == "MUTANT" && $6 == 10 { print $2 "|" $4 }' <<< "$FX_OUT" | sort -u | tr '\n' ' ' | sed 's/ $//')"
CONF_SEL_EMPTY="$(conf selempty 'fixture-sel.sh|EXECUTED-PARTIAL|test-fx-sel-four.sh,test-fx-sel-one.sh|sel_three')"
fx_run "$RUN" "$CONF_SEL_EMPTY" "$FX" "$TMP/wit-sel-empty" --jobs 2 --controls 0 --select-oracles
check "  … a line no oracle reaches selects nothing, and runs the whole set" \
  "SURVIVED|test-fx-sel-four.sh,test-fx-sel-one.sh" \
  "$(awk -F'|' '$1 == "MUTANT" && $6 == 10 { print $2 "|" $4 }' <<< "$FX_OUT" | sort -u | tr '\n' ' ' | sed 's/ $//')"
check "  … at once, not after running an empty subset first" "0" "$(grep -c '^NOTE|selection-rerun|' <<< "$FX_OUT")"
FALSIFY_SELECT=yes fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-sel-bad" --jobs 1 --controls 0
# The decision rule itself, WITHOUT WALL TIME (a sleep against a clock is a
# flaky test on a loaded host): run.sh sourced in a subshell, its oracle runs
# stubbed to record each run's set, clock and mutated line and to answer as
# scripted. Oracle set a,b,c at FR_TIMEOUT 5, so the whole set's clock is 15;
# the map selects b for line 2.
sel_decide() {   # <scenario> → the runs, then the result records
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    sc="$1"; d="$TMP/seldecide-$1"
    rm -rf "$d"; mkdir -p "$d/cache" "$d/work/w0" "$d/out"
    printf 'one\ntwo\nthree\n' > "$d/cache/t.sh"; cp "$d/cache/t.sh" "$d/work/w0/t.sh"
    FR_CACHE="$d/cache"; FR_WORK="$d/work"; FR_OUT="$d/out"; FR_TIMEOUT=5
    : > "$FR_OUT/w0.porcelain"; : > "$d/fp"; : > "$d/calls"
    # shellcheck disable=SC2034  # read by fr_run_mutant, sourced above
    { FR_SEL_ON["t.sh"]=1; FR_SEL["t.sh|2"]="b.sh"; }
    falsify_tree_fingerprint() { cat "$d/fp"; }
    fr_seed_slot() {
      printf 'reseed\n' >> "$d/calls"
      [[ "$sc" == reseedfail ]] && return 1
      cp "$d/cache/t.sh" "$d/work/w0/t.sh"; : > "$d/fp"
    }
    # The first write fails (writefail1), or the second (writefail,
    # writefailforeign); every other write is the real one.
    eval "orig_$(declare -f falsify_write_mutant)"
    nw=0
    falsify_write_mutant() {
      nw=$(( nw + 1 ))
      if [[ "$sc" == writefail1 ]] && (( nw == 1 )); then printf 'trunc\n' > "$2"; return 1; fi
      if [[ "$sc" == writefail* && "$sc" != writefail1 ]] && (( nw == 2 )); then printf 'trunc\n' > "$2"; return 1; fi
      orig_falsify_write_mutant "$@"
    }
    # artefact: the scratch cannot hold a file, which falsify_verdict asks
    # before it lets a FAIL: line count.
    if [[ "$sc" == artefact ]]; then
      FR_SCRATCH="$d/scratch"; mkdir -p "$FR_SCRATCH"
      fr_scratch_intact() { return 1; }
    fi
    declare -A ans=()   # <set> → "<rc> <timed-out> <output>"
    case "$sc" in
      kill)       ans[b.sh]="1 0 FAIL: b" ;;
      killodd)    ans[b.sh]="1 0 xFAIL: a FAIL: b"$'\xff\r' ;;
      timeout|stopkill) ans[b.sh]="143 1 hung"; ans[a.sh,c.sh]="1 0 FAIL: c" ;;
      hang)       ans[b.sh]="143 1 hung"; ans[a.sh,c.sh]="0 0 PASS: a" ;;
      artefact)   ans[b.sh]="143 1 hung"; ans[a.sh,c.sh]="1 0 FAIL: c" ;;
      tscaffold)  ans[b.sh]="143 1 hung"; ans[a.sh,c.sh]="1 0 SCAFFOLD-FAILED: c" ;;
      scafftime)  ans[b.sh]="143 1 SCAFFOLD-FAILED: b"; ans[a.sh,b.sh,c.sh]="1 0 FAIL: a" ;;
      exit)       ans[b.sh]="1 0 died"; ans[a.sh,b.sh,c.sh]="1 0 FAIL: a" ;;
      debris|reseedfail) ans[b.sh]="0 0 PASS: b"; ans[a.sh,c.sh]="0 0 PASS: a" ;;
      # In an order (FR_RA_ORDER set below): the subset hangs, having left the
      # tree changed (ordhang) or not (ordclean), and the rest is green; and
      # the subset survives, the rest's setup breaks on a changed tree, and the
      # whole set in the usual order kills (ordmiss).
      ordhang|ordclean) ans[b.sh]="143 1 hung"; ans[a.sh,c.sh]="0 0 PASS: a" ;;
      ordmiss)    ans[b.sh]="0 0 PASS: b"; ans[a.sh,c.sh]="1 0 SCAFFOLD-FAILED: c"; ans[a.sh,b.sh,c.sh]="1 0 FAIL: b" ;;
      writefail*|foreign) ans[b.sh]="0 0 PASS: b"; ans[a.sh,c.sh]="0 0 PASS: a" ;;
    esac
    nr=0
    # shellcheck disable=SC2034  # the FALSIFY_* it sets are read by fr_run_mutant
    falsify_run_oracle() {
      local a="${ans[$2]:-0 0 PASS: x}"
      nr=$(( nr + 1 ))
      printf 'run %s %s %s%s%s\n' "$2" "$4" "$(sed -n 2p "$1/t.sh")" "${FR_STOP_NOW:+ stop}" "${FR_RA_ORDER:+ ord}" >> "$d/calls"
      FALSIFY_RC="${a%% *}"; a="${a#* }"; FALSIFY_TIMED_OUT="${a%% *}"
      printf '%s\n' "${a#* }" > "$3"
      FALSIFY_MS=1000; FALSIFY_FOREIGN_FLAG=""; FALSIFY_TOKEN="tok$nr"
      if [[ "$sc" == foreign || "$sc" == writefailforeign ]] && (( nr == 1 )); then FALSIFY_FOREIGN_FLAG=other; fi
      if [[ "$sc" == debris || "$sc" == reseedfail ]]; then printf 'dirty\n' > "$d/fp"; fi
      if [[ "$sc" == ordhang ]] && (( nr == 1 )); then printf 'dirty\n' > "$d/fp"; fi
      if [[ "$sc" == ordmiss ]] && (( nr == 2 )); then printf 'dirty\n' > "$d/fp"; fi
      return 0
    }
    # shellcheck disable=SC2034  # read by fr_run_mutant, sourced above
    if [[ "$sc" == stopkill ]]; then FR_STOP=1; fi
    # shellcheck disable=SC2034  # read by fr_run_mutant and the stub above
    if [[ "$sc" == ord* ]]; then FR_RA_ORDER="b.sh a.sh c.sh"; fi
    fr_run_mutant 0 t.sh a.sh,b.sh,c.sh 1 2 cond-negate deadbeef MUTATED "$d/res"
    if [[ "$sc" == stopkill ]]; then printf 'after %s\n' "${FR_STOP_NOW:-unset}" >> "$d/calls"; fi
    # As bytes: the killodd note holds a byte that is not UTF-8, and BSD cut in a
    # UTF-8 locale drops its line with "Illegal byte sequence" (bugs review TST-31).
    cat "$d/calls"; LC_ALL=C cut -d'|' -f1-7 "$d/res"
    if [[ "$sc" == writefail* ]]; then printf 'tree %s\n' "$(sed -n 2p "$d/work/w0/t.sh")"; fi
    rm -rf "$d" )
}
check "  … a subset that kills with an assertion decides alone, on the whole set's clock" \
  "run b.sh 15 MUTATED|MUTANT|KILLED|t.sh:cond-negate:deadbeef|b.sh|1|2|exit+failline|NOTE|failline|t.sh:cond-negate:deadbeef|L2 seq 1: FAIL: b" \
  "$(sel_decide kill | paste -sd'|' -)"
check "  … one that times out is followed by the REST only, on the same clock, and the rest's FAIL: line makes it a kill" \
  "run b.sh 15 MUTATED|run a.sh,c.sh 15 MUTATED|KILLED|a.sh,b.sh,c.sh|timeout+failline|NOTE|failline|NOTE|selection-rerun" \
  "$(sel_decide timeout | awk -F'|' '/^run / { print } $1 == "MUTANT" { print $2 "|" $4 "|" $7 } $1 == "NOTE" { print $1 "|" $2 }' | paste -sd'|' -)"
check "  … the note quotes the FAIL: line as matched, an invalid byte kept and a CR dropped" \
  "NOTE|failline|t.sh:cond-negate:deadbeef|L2 seq 1: FAIL: b"$'\xff' "$(sel_decide killodd | grep -a '^NOTE|failline|')"
check "  … and the kill's note quotes the run that decided it, the rest's" \
  "NOTE|failline|t.sh:cond-negate:deadbeef|L2 seq 1: FAIL: c" "$(sel_decide timeout | grep '^NOTE|failline|')"
check "  … and with a green rest it stays the timeout" \
  "UNPROVEN|timeout" "$(sel_decide hang | awk -F'|' '$1 == "MUTANT" { print $2 "|" $7 }')"
check "  … a kill with no assertion is re-run with the WHOLE set" \
  "run b.sh 15 MUTATED|run a.sh,b.sh,c.sh 15 MUTATED|KILLED|exit+failline" \
  "$(sel_decide exit | awk -F'|' '/^run / { print } $1 == "MUTANT" { print $2 "|" $7 }' | paste -sd'|' -)"
check "  … and the second run gets a clean tree: a subset that leaves debris is re-seeded, and the mutant applied again" \
  "run b.sh 15 MUTATED|reseed|run a.sh,c.sh 15 MUTATED|reseed" \
  "$(sel_decide debris | grep -E '^(run|reseed)' | paste -sd'|' -)"
check "  … after a timeout, a rest that is red only because the scratch cannot hold a file stays UNPROVEN" \
  "UNPROVEN|timeout+artefact" "$(sel_decide artefact | awk -F'|' '$1 == "MUTANT" { print $2 "|" $7 }')"
check "  … and so does one whose own setup broke" \
  "UNPROVEN|timeout+scaffold" "$(sel_decide tscaffold | awk -F'|' '$1 == "MUTANT" { print $2 "|" $7 }')"
check "  … a subset that timed out AND broke its setup is re-run with the whole set" \
  "run b.sh 15 MUTATED|run a.sh,b.sh,c.sh 15 MUTATED|KILLED|exit+failline" \
  "$(sel_decide scafftime | awk -F'|' '/^run / { print } $1 == "MUTANT" { print $2 "|" $7 }' | paste -sd'|' -)"
sd_out="$(sel_decide reseedfail)"
check "  … a slot that cannot be re-seeded before the second run says so, and is not tried again after it" \
  "1|1" \
  "$(grep -c '^NOTE|reseed-failed|.*after the selected subset' <<< "$sd_out")|$(grep -c '^reseed$' <<< "$sd_out")"
check "  … a second write that fails records no verdict, says so, and leaves the target restored" \
  "NOTE|write-failed|tree two" \
  "$(sel_decide writefail | awk -F'|' '$1 == "MUTANT" { print "MUTANT" } $1 == "NOTE" { print $1 "|" $2 } /^tree / { print }' | paste -sd'|' -)"
check "  … a FIRST write that fails leaves the target restored too, and runs nothing" \
  "NOTE|write-failed|tree two" \
  "$(sel_decide writefail1 | awk -F'|' '/^run / { print "run" } $1 == "MUTANT" { print "MUTANT" } $1 == "NOTE" { print $1 "|" $2 } /^tree / { print }' | paste -sd'|' -)"
check "  … and a failed second write still reports the first run's foreign flag, once, with its token" \
  "1|tok1" \
  "$(sel_decide writefailforeign | grep '^NOTE|foreign-timeout-flag|' | awk 'END { printf "%d|", NR } { t = $NF } END { print t }')"
check "  … and a foreign flag the FIRST run saw is reported with that run's token" \
  "NOTE|foreign-timeout-flag|t.sh:cond-negate:deadbeef|slot 0 held a timeout flag armed by other, not by this invocation, whose own token was tok1" \
  "$(sel_decide foreign | grep '^NOTE|foreign-timeout-flag|')"
check "  … FALSIFY_SELECT other than 0 or 1 is refused (exit 2)" "2" "$FX_RC"
fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-sel1" --jobs 1 --controls 0 --select-oracles
check "  … a single-oracle row is run as before (exit 0)" "0" "$FX_RC"
check "  … with no coverage pass for it" "0" "$(grep -c '^NOTE|selection|' <<< "$FX_OUT")"

# ── 12e. AN INTERRUPTED RUN ENDS, AND TAKES ITS ORACLES WITH IT ──────────────
# Each oracle leads its own process group (set -m, so a timeout can kill its
# whole tree), which a TERM to run.sh does not reach. Measured 2026-11-03: a
# TERMed --select-oracles run left a dozen oracle groups running, and its trap
# RETURNED, so the dispatch loop went on starting mutants into the scratch the
# trap had just deleted.
lg_pids="$TMP/linger.pids"; : > "$lg_pids"
lg_tmp="$TMP/linger-tmp"; mkdir -p "$lg_tmp"
CONF_LINGER="$(conf linger 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-linger.sh')"
FALSIFY_REPO="$FX" FALSIFY_CONF="$CONF_LINGER" TMPDIR="$lg_tmp" \
FX_LINGER_PIDS="$lg_pids" FX_LINGER_COUNT="$TMP/linger.count" \
  bash "$RUN" --jobs 1 --controls 0 --timeout 300 > "$TMP/linger.out" 2>&1 &
lg_run=$!
for _ in $(seq 1 300); do
  [[ "$(grep -c . "$lg_pids")" -ge 2 ]] && break
  sleep 0.1
done
if [[ "$(grep -c . "$lg_pids")" -ge 2 ]]; then
  kill -TERM "$lg_run"
  # BOUNDED: a run whose trap returns goes on dispatching mutants, each of
  # which lingers here for a minute.
  for _ in $(seq 1 100); do kill -0 "$lg_run" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$lg_run" 2>/dev/null; then
    kill -KILL "$lg_run" 2>/dev/null; wait "$lg_run" 2>/dev/null
    lg_rc="still running 10s after the TERM"
  else
    wait "$lg_run"; lg_rc=$?
  fi
  check "an interrupted run exits on the signal (128+TERM), not on what it does next" "143" "$lg_rc"
  lg_alive=""
  for _ in $(seq 1 50); do
    lg_alive=""
    while IFS= read -r p; do kill -0 "$p" 2>/dev/null && lg_alive+=" $p"; done < "$lg_pids"
    [[ -z "$lg_alive" ]] && break
    sleep 0.1
  done
  [[ -z "$lg_alive" ]] \
    && pass "  … and the oracle it was running is gone, its children with it" \
    || fail "  … the oracle outlived the run:$lg_alive"
  check "  … and its scratch is gone" "" "$(find "$lg_tmp" -mindepth 1 -maxdepth 1 -name 'tmp.*' 2>/dev/null)"
else
  fail "the lingering oracle never started (out: $(tail -3 "$TMP/linger.out" | tr '\n' ' '))"
  kill -TERM "$lg_run" 2>/dev/null; wait "$lg_run" 2>/dev/null
fi
# Whatever the verdict, nothing of this case may outlive it.
while IFS= read -r p; do kill -KILL "$p" 2>/dev/null; done < "$lg_pids"
# An oracle deaf to TERM that TIMES OUT: the watchdog TERMs its group and would
# KILL it a second later, but is itself TERMed in that second once the oracle's
# driver has died (re-review of bb16e15). What ignored TERM must not outlive
# the run, to act on the next one in its tree.
lg_pids="$TMP/linger3.pids"; : > "$lg_pids"
CONF_LINGER3="$(conf linger3 'fixture-lib.sh|EXECUTED-PARTIAL|test-fx-linger.sh|fx_never_called')"
# The set's clock, not the test's: with a test clock run-all.sh's own TERM trap
# ends the group, and the tier's KILL this case guards would go unexercised
# (review of the GAP-2 clock).
FALSIFY_TEST_CLOCK=0 FALSIFY_REPO="$FX" FALSIFY_CONF="$CONF_LINGER3" FX_LINGER_HARD=1 \
FX_LINGER_PIDS="$lg_pids" FX_LINGER_COUNT="$TMP/linger3.count" \
  bash "$RUN" --jobs 1 --controls 0 --timeout 1 > "$TMP/linger3.out" 2>&1
check "an oracle deaf to TERM times out (UNPROVEN, timeout)" "UNPROVEN|timeout" \
  "$(awk -F'|' '$1 == "MUTANT" { print $2 "|" $7 }' "$TMP/linger3.out" | sort -u | tr '\n' ' ' | sed 's/ $//')"
lg_alive=""
for _ in $(seq 1 50); do
  lg_alive=""
  while IFS= read -r p; do kill -0 "$p" 2>/dev/null && lg_alive+=" $p"; done < "$lg_pids"
  [[ -z "$lg_alive" ]] && break
  sleep 0.1
done
[[ -s "$lg_pids" && -z "$lg_alive" ]] \
  && pass "  … and it and its child are KILLed with it, not left to the next run" \
  || fail "  … it outlived its timeout:${lg_alive:- (it never started)}"
while IFS= read -r p; do kill -KILL "$p" 2>/dev/null; done < "$lg_pids"
# The same with INT, during the coverage pass, against an oracle deaf to TERM:
# the coverage jobs are the owner's too, and only the KILL sweep ends this one.
lg_pids="$TMP/linger2.pids"; : > "$lg_pids"
lg_tmp="$TMP/linger2-tmp"; mkdir -p "$lg_tmp"
CONF_LINGER2="$(conf linger2 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-linger.sh,test-fx-sel-bystander.sh')"
# Under job control: a non-interactive shell starts a background job with INT
# ignored (SigIgn 0x6), and a signal ignored on entry cannot be trapped, so
# the run would never see the INT this case sends. `set -m` does not undo an
# ignore this test inherited (started with `&` by a script, say): GNU env's
# --default-signal does, and where env has none the case is not applicable
# (bugs review TST-82, as TST-63).
lg_sig=()
if env --default-signal=INT true 2>/dev/null; then lg_sig=(env --default-signal=INT); fi
if [[ -n "$(${lg_sig[@]+"${lg_sig[@]}"} bash -c 'trap -p INT')" ]]; then
  printf 'NOTE: SIGINT is ignored where this runs; the interrupt checks of the coverage pass are not applicable\n'
else
  set -m
  FALSIFY_REPO="$FX" FALSIFY_CONF="$CONF_LINGER2" TMPDIR="$lg_tmp" FX_LINGER_HARD=1 \
  FX_LINGER_PIDS="$lg_pids" FX_LINGER_COUNT="$TMP/linger2.count" \
    ${lg_sig[@]+"${lg_sig[@]}"} bash "$RUN" --jobs 1 --controls 0 --timeout 300 --select-oracles > "$TMP/linger2.out" 2>&1 &
  lg_run=$!
  set +m
  for _ in $(seq 1 300); do
    [[ "$(grep -c . "$lg_pids")" -ge 2 ]] && break
    sleep 0.1
  done
  if [[ "$(grep -c . "$lg_pids")" -ge 2 ]]; then
    kill -INT "$lg_run"
    for _ in $(seq 1 100); do kill -0 "$lg_run" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$lg_run" 2>/dev/null; then
      kill -KILL "$lg_run" 2>/dev/null; wait "$lg_run" 2>/dev/null
      lg_rc="still running 10s after the INT"
    else
      wait "$lg_run"; lg_rc=$?
    fi
    check "a run interrupted in its coverage pass exits on the signal (128+INT)" "130" "$lg_rc"
    lg_alive=""
    for _ in $(seq 1 50); do
      lg_alive=""
      while IFS= read -r p; do kill -0 "$p" 2>/dev/null && lg_alive+=" $p"; done < "$lg_pids"
      [[ -z "$lg_alive" ]] && break
      sleep 0.1
    done
    [[ -z "$lg_alive" ]] \
      && pass "  … and the coverage oracle, deaf to TERM, is gone with its children" \
      || fail "  … the coverage oracle outlived the run:$lg_alive"
    check "  … and its scratch is gone" "" "$(find "$lg_tmp" -mindepth 1 -maxdepth 1 -name 'tmp.*' 2>/dev/null)"
  else
    fail "the lingering coverage oracle never started (out: $(tail -3 "$TMP/linger2.out" | tr '\n' ' '))"
    kill -TERM "$lg_run" 2>/dev/null; wait "$lg_run" 2>/dev/null
  fi
fi
while IFS= read -r p; do kill -KILL "$p" 2>/dev/null; done < "$lg_pids"

# ── 12f. --stop-at-kill: a mutant's run ends at its first FAIL: line (GAP-2) ──
# One FAIL: line makes a mutant KILLED, and the tests after it in the set could
# add nothing to that verdict but their run time: the whole-file measurement of
# sandbox.sh paid 30 minutes a mutant for them. With --stop-at-kill the driver
# is told to stop there (run-all.sh's RA_STOP_AT_FAIL), in a mutant's runs only.
# The baseline times every test for the clocks, the coverage pass maps every
# test, and a control is a measurement of the whole set, so none of them is told.
#
# The fixture is the same repo with two things added. Its driver is a stub that
# records what the tier handed each run, by the run's label (the driver's TMPDIR
# ends in the token falsify_run_oracle made: baseline, c<slot>.n<n>,
# cov<k>.<mode>, s<slot>.m<seq>, s<slot>.m<seq>.r) and then runs the real one.
# And an oracle that sorts after test-fx-a.sh records each run it was part of.
unset FALSIFY_STOP_AT_KILL RA_STOP_AT_FAIL
FXS="$TMP/repo-stop"
cp -a "$FX" "$FXS"
mv "$FXS/tests/run-all.sh" "$FXS/tests/run-all-real.sh"
cat > "$FXS/tests/run-all.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "${RA_STOP_AT_FAIL:-unset}" "${TMPDIR##*/}" "${RA_ORDER:-unset}" >> "$FX_STOPLOG"
exec bash "$(dirname "${BASH_SOURCE[0]}")/run-all-real.sh" "$@"
EOF
cat > "$FXS/tests/test-fx-zz-count.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$TMPDIR" >> "$FX_STOPCOUNT"
sleep 1
printf 'PASS: counted\n'
EOF
# For the order (below): an oracle that sorts first and takes three seconds; a
# pair where the quick one passes only on what the slow one left, in a file git
# ignores, which no debris check sees; and one that is red on its own leftovers.
# The baseline's times are whole seconds and tests that tie keep their usual
# order, so what decides an order here is a sleep, never how fast two tests of
# no length ran: test-fx-zz-count.sh takes a second so that test-fx-a.sh, on a
# loaded machine, does not sort after it, and the slow ones take three.
cat > "$FXS/tests/test-fx-0slow.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$TMPDIR" >> "$FX_STOPCOUNT"
sleep 3
printf 'PASS: slow, and blind\n'
EOF
cat > "$FXS/tests/test-fx-0prov.sh" <<'EOF'
#!/usr/bin/env bash
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sleep 3
: > "$FX_DIR/.prov" && printf 'PASS: provided\n'
EOF
cat > "$FXS/tests/test-fx-need.sh" <<'EOF'
#!/usr/bin/env bash
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -e "$FX_DIR/.prov" ]]; then printf 'PASS: found what the provider left\n'; exit 0; fi
printf 'FAIL: nothing was provided\n'; exit 1
EOF
cat > "$FXS/tests/test-fx-left.sh" <<'EOF'
#!/usr/bin/env bash
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -e "$FX_DIR/.left" ]]; then printf 'FAIL: found .left from an earlier run\n'; exit 1; fi
: > "$FX_DIR/.left"; printf 'PASS: a clean tree\n'
EOF
# And for 12i: a target whose mutants make a quick test write into the tree
# instead of its scratch, and a slow test, first in the usual order, that fails
# when it finds that file there.
cat > "$FXS/fixture-where.sh" <<'EOF'
#!/usr/bin/env bash
fx_where() {
  if [[ -n "$1" ]]; then printf '%s\n' "$1"; else printf '.\n'; fi
}
EOF
cat > "$FXS/tests/test-fx-w-quick.sh" <<'EOF'
#!/usr/bin/env bash
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$FX_DIR/fixture-where.sh"
cd "$FX_DIR" || exit 1
: > "$(fx_where "$TMPDIR")/fx-w.out"; printf 'PASS: wrote my file\n'
EOF
cat > "$FXS/tests/test-fx-0w-check.sh" <<'EOF'
#!/usr/bin/env bash
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sleep 3
if [[ -e "$FX_DIR/fx-w.out" ]]; then printf 'FAIL: found fx-w.out in the tree\n'; exit 1; fi
printf 'PASS: nothing in the tree\n'
EOF
cat > "$FXS/tests/test-fx-0w-scaf.sh" <<'EOF'
#!/usr/bin/env bash
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sleep 3
if [[ -e "$FX_DIR/fx-w.out" ]]; then printf 'SCAFFOLD-FAILED: cannot set up beside fx-w.out\n'; exit 1; fi
printf 'PASS: set up\n'
EOF
printf '.prov\n' >> "$FXS/.gitignore"
chmod +x "$FXS/tests/run-all.sh" "$FXS/tests"/test-fx-*.sh
( cd "$FXS" && git add -A && git -c user.email=t@example -c user.name=t commit -qm stop ) >/dev/null 2>&1
CONF_STOP="$(conf stop 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-a.sh,test-fx-zz-count.sh')"
export FX_STOPLOG="$TMP/stop.log" FX_STOPCOUNT="$TMP/stop.count"
stop_reset() { : > "$FX_STOPLOG"; : > "$FX_STOPCOUNT"; }
stop_seen() {   # <label regex> → what such runs were handed, e.g. "unset" or "1" or "1,unset"; "none" if no such run
  FX_RE="$1" awk -F'|' '$2 ~ ENVIRON["FX_RE"] { print $1; n++ } END { if (!n) print "none" }' "$FX_STOPLOG" | sort -u | paste -sd, -
}
order_seen() {   # <label regex> → the RA_ORDER such runs were handed, the same way
  FX_RE="$1" awk -F'|' '$2 ~ ENVIRON["FX_RE"] { print $3; n++ } END { if (!n) print "none" }' "$FX_STOPLOG" | sort -u | paste -sd, -
}
stop_counted() {   # <label regex> → how many such runs reached the oracle that sorts last
  local n; n="$(grep -cE "/tmp/$1[^/]*/run-all-tmp" "$FX_STOPCOUNT" 2>/dev/null)"; printf '%s' "${n:-0}"
}
stop_verdicts() { awk -F'|' '$1 == "MUTANT" { print $3 "|" $2 "|" $7 "|" $9 }' <<< "$FX_OUT" | sort; }

stop_reset
fx_run "$RUN" "$CONF_STOP" "$FXS" "$TMP/wit-stop0" --jobs 1 --controls 1
check "control: without --stop-at-kill the run completes (exit 0)" "0" "$FX_RC"
stop_ref="$(stop_verdicts)"
stop_n="$(grep -c '^MUTANT|' <<< "$FX_OUT")"; stop_surv="$(grep -c '^MUTANT|SURVIVED|' <<< "$FX_OUT")"
[[ "$stop_n" -ge 3 && "$stop_surv" -ge 1 && "$stop_surv" -lt "$stop_n" ]] \
  && pass "control: the fixture has kills and a survivor ($stop_n mutants, $stop_surv survived)" \
  || fail "control: the fixture should have kills and a survivor — got $stop_n mutants, $stop_surv survived"
check "control: without the flag every mutant's run reaches the last oracle" "$stop_n" "$(stop_counted 's[0-9]+\.m')"
check "control: … and no run of the driver is told to stop" "unset" "$(stop_seen '.')"
check "control: … and there is no NOTE|stop-at-kill record" "0" "$(grep -c '^NOTE|stop-at-kill|' <<< "$FX_OUT")"

stop_reset
fx_run "$RUN" "$CONF_STOP" "$FXS" "$TMP/wit-stop1" --jobs 1 --controls 1 --stop-at-kill
check "--stop-at-kill runs (exit 0)" "0" "$FX_RC"
[[ -n "$stop_ref" && "$(stop_verdicts)" == "$stop_ref" ]] \
  && pass "  … and every verdict and signal is the one the whole set gives" \
  || fail "  … verdicts differ — whole: $(tr '\n' ' ' <<< "$stop_ref") stopped: $(stop_verdicts | tr '\n' ' ')"
check "  … a killed mutant's run does not reach the oracle after the one that failed: only the survivors' do" \
  "$stop_surv" "$(stop_counted 's[0-9]+\.m')"
check "  … a mutant's runs are told to stop" "1" "$(stop_seen '^s[0-9]+\.m')"
check "  … the baseline is not" "unset" "$(stop_seen '^baseline\.')"
check "  … and a control is not" "unset" "$(stop_seen '^c[0-9]+\.n')"
[[ "$(stop_counted 'baseline\.')" -ge 1 && "$(stop_counted 'c[0-9]+\.n')" -ge 1 ]] \
  && pass "  … so the baseline and the control still run every oracle" \
  || fail "  … the baseline or the control did not reach the last oracle (baseline $(stop_counted 'baseline\.'), control $(stop_counted 'c[0-9]+\.n'))"
check "  … the record of a kill still names the whole set" \
  "test-fx-a.sh,test-fx-zz-count.sh" "$(fx_field "$FX_OUT" "$KILLABLE" 4)"
check "  … and one NOTE|stop-at-kill record says the run used it" "1" "$(grep -c '^NOTE|stop-at-kill|fixture-lib.sh|' <<< "$FX_OUT")"

stop_reset
FALSIFY_STOP_AT_KILL=1 fx_run "$RUN" "$CONF_STOP" "$FXS" "$TMP/wit-stop2" --jobs 1 --controls 0
check "FALSIFY_STOP_AT_KILL=1 turns it on" "1|$stop_surv" "$(stop_seen '^s[0-9]+\.m')|$(stop_counted 's[0-9]+\.m')"
stop_reset
RA_STOP_AT_FAIL=1 fx_run "$RUN" "$CONF_STOP" "$FXS" "$TMP/wit-stop3" --jobs 1 --controls 0
check "an RA_STOP_AT_FAIL in the caller's environment reaches no run of the driver" \
  "unset|$stop_n" "$(stop_seen '.')|$(stop_counted 's[0-9]+\.m')"
stop_reset
FR_STOP_NOW=1 fx_run "$RUN" "$CONF_STOP" "$FXS" "$TMP/wit-stop3b" --jobs 1 --controls 1
check "nor does the runner's own FR_STOP_NOW, set there: the baseline and the control would have stopped" \
  "unset|$stop_n" "$(stop_seen '.')|$(stop_counted 's[0-9]+\.m')"
FALSIFY_STOP_AT_KILL=2 fx_run "$RUN" "$CONF_STOP" "$FXS" "$TMP/wit-stop4" --jobs 1 --controls 0 2>/dev/null
check "FALSIFY_STOP_AT_KILL other than 0 or 1 is refused (exit 2)" "2" "$FX_RC"

# With --select-oracles: the coverage pass is not told, and a subset's run and
# the rest's run both are. The verdicts are still the whole set's (12d's).
stop_reset
fx_run "$RUN" "$CONF_SEL" "$FXS" "$TMP/wit-stop5" --jobs 1 --controls 0 --select-oracles --stop-at-kill
check "--stop-at-kill with --select-oracles runs (exit 0)" "0" "$FX_RC"
[[ -n "$full_verdicts" && "$(awk -F'|' '$1 == "MUTANT" { print $3 "|" $2 "|" $7 }' <<< "$FX_OUT" | sort)" == "$full_verdicts" ]] \
  && pass "  … and every verdict and signal is the whole set's" \
  || fail "  … verdicts differ from the whole set's — got: $(awk -F'|' '$1 == "MUTANT" { print $3 "|" $2 "|" $7 }' <<< "$FX_OUT" | sort | tr '\n' ' ')"
check "  … the coverage pass is not told to stop" "unset" "$(stop_seen '^cov[0-9]+\.')"
check "  … a subset's run is" "1" "$(stop_seen '^s[0-9]+\.m[0-9]+\.[0-9]')"
check "  … and so is the run of the rest of the set" "1" "$(stop_seen '^s[0-9]+\.m[0-9]+\.r\.')"
check "  … stop: the rest's run after a subset that timed out is told too, and nothing is left set after the mutant" \
  "run b.sh 15 MUTATED stop|run a.sh,c.sh 15 MUTATED stop|after unset" \
  "$(sel_decide stopkill | grep -E '^(run|after) ' | paste -sd'|' -)"
check "  … and without the flag no run is marked" \
  "run b.sh 15 MUTATED|run a.sh,c.sh 15 MUTATED" \
  "$(sel_decide timeout | grep -E '^(run|after) ' | paste -sd'|' -)"
grep -q -- '--stop-at-kill' <<< "$(bash "$RUN" --help 2>&1)" \
  && pass "--help names --stop-at-kill" || fail "--help does not name --stop-at-kill"

# ── 12g. --stop-at-kill runs a target's quickest tests first ─────────────────
# Stopping at the first FAIL: line saves little while the slow tests sort first:
# measured on sandbox.sh, a mutant that test-parsers.sh kills in seconds paid
# half an hour for the seven git-internals tests ahead of it. So the tier orders
# a target's tests by their time on the baseline (RA_ORDER), and proves that
# order green with a second baseline on a freshly seeded tree before it uses
# it. The controls run in it too. An order that is not green there is not used.
CONF_ORD="$(conf ord 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-0slow.sh,test-fx-a.sh')"
ORD_WANT='test-fx-a.sh test-fx-0slow.sh'
stop_reset
fx_run "$RUN" "$CONF_ORD" "$FXS" "$TMP/wit-ord0" --jobs 1 --controls 1
check "control: without --stop-at-kill no run is handed an order, and there is one baseline" \
  "unset|none" "$(order_seen '.')|$(order_seen '^baseline\.order\.')"
ord_ref="$(stop_verdicts)"
stop_reset
fx_run "$RUN" "$CONF_ORD" "$FXS" "$TMP/wit-ord1" --jobs 1 --controls 1 --stop-at-kill
check "--stop-at-kill with a slow oracle that sorts first runs (exit 0)" "0" "$FX_RC"
check "  … the first baseline runs in the usual order" "unset" "$(order_seen '^baseline\.[0-9]')"
check "  … a second baseline runs quickest first" "$ORD_WANT" "$(order_seen '^baseline\.order\.')"
check "  … and so do the controls and the mutants" "$ORD_WANT|$ORD_WANT" "$(order_seen '^c[0-9]+\.n')|$(order_seen '^s[0-9]+\.m')"
check "  … the second baseline and the control are not told to stop" "unset|unset" "$(stop_seen '^baseline\.order\.')|$(stop_seen '^c[0-9]+\.n')"
check "  … a killed mutant never reaches the slow oracle: only the survivors' runs do" \
  "$stop_surv" "$(stop_counted 's[0-9]+\.m')"
[[ -n "$ord_ref" && "$(stop_verdicts)" == "$ord_ref" ]] \
  && pass "  … and every verdict and signal is the one the whole set gives" \
  || fail "  … verdicts differ — whole: $(tr '\n' ' ' <<< "$ord_ref") ordered: $(stop_verdicts | tr '\n' ' ')"
check "  … there is still one BASELINE record" "1" "$(grep -c '^BASELINE|' <<< "$FX_OUT")"
check "  … and a kill that left the tree as it was is not run again in the usual order" \
  "0|none" "$(grep -c '^NOTE|order-rerun|' <<< "$FX_OUT")|$(stop_seen '^s[0-9]+\.m[0-9]+\.u\.')"
grep -q "^NOTE|stop-at-kill|fixture-lib.sh|.*quickest first: $ORD_WANT" <<< "$FX_OUT" \
  && pass "  … and the NOTE names the order" \
  || fail "  … the NOTE does not name the order — got: $(grep '^NOTE|stop-at-kill|' <<< "$FX_OUT")"
# The order is the tier's own: one in the caller's environment reaches nothing.
stop_reset
RA_ORDER="test-fx-0slow.sh test-fx-a.sh" fx_run "$RUN" "$CONF_STOP" "$FXS" "$TMP/wit-ord2" --jobs 1 --controls 1
check "an RA_ORDER in the caller's environment reaches no run of the driver" "unset" "$(order_seen '.')"
# Tests that tie keep their usual order, and then there is nothing to prove.
stop_reset
fx_run "$RUN" "$CONF_STOP" "$FXS" "$TMP/wit-ord3" --jobs 1 --controls 0 --stop-at-kill
check "an order that is the usual one is not handed out, and has no second baseline" \
  "unset|none" "$(order_seen '.')|$(order_seen '^baseline\.order\.')"
# A second target starts from the usual order again.
CONF_ORD2="$(printf 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-0slow.sh,test-fx-a.sh\nfixture-slow.sh|EXECUTED-WHOLE|test-fx-slow.sh\n' > "$TMP/ord2.conf"; printf '%s' "$TMP/ord2.conf")"
stop_reset
fx_run "$RUN" "$CONF_ORD2" "$FXS" "$TMP/wit-ord4" --jobs 1 --controls 0 --stop-at-kill
check "the next target's baseline is not handed the last target's order" "unset" "$(order_seen '^baseline\.[0-9]')"
# With --select-oracles a subset is a part of the order, in the order.
CONF_SELORD="$(conf selord 'fixture-sel.sh|EXECUTED-WHOLE|test-fx-0slow.sh,test-fx-sel-one.sh,test-fx-sel-mixed.sh,test-fx-sel-strict.sh,test-fx-sel-shy.sh')"
stop_reset
fx_run "$RUN" "$CONF_SELORD" "$FXS" "$TMP/wit-ord5" --jobs 1 --controls 0 --select-oracles --stop-at-kill
[[ -n "$full_verdicts" && "$(awk -F'|' '$1 == "MUTANT" { print $3 "|" $2 "|" $7 }' <<< "$FX_OUT" | sort)" == "$full_verdicts" ]] \
  && pass "with --select-oracles and an order, every verdict and signal is still the whole set's" \
  || fail "with --select-oracles and an order, verdicts differ — got: $(awk -F'|' '$1 == "MUTANT" { print $3 "|" $2 "|" $7 }' <<< "$FX_OUT" | sort | tr '\n' ' ')"
[[ "$(order_seen '^s[0-9]+\.m')" == *"test-fx-0slow.sh" && "$(order_seen '^s[0-9]+\.m')" != *,* ]] \
  && pass "  … and a subset's run and the rest's are handed the order, the slow oracle last" \
  || fail "  … subsets were not handed the order — got: $(order_seen '^s[0-9]+\.m')"
# AN ORDER THAT IS NOT GREEN ON A CLEAN TREE IS NOT USED. test-fx-need.sh passes
# only on a file test-fx-0prov.sh leaves, one git ignores. Quickest first, it
# runs before its provider and fails. The second baseline must see that, so it
# must not run in the tree the first baseline left that file in.
CONF_NEED="$(conf need 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-0prov.sh,test-fx-need.sh')"
stop_reset
fx_run "$RUN" "$CONF_NEED" "$FXS" "$TMP/wit-ord6" --jobs 2 --controls 0 --stop-at-kill 2>/dev/null
check "an order that is red on a clean tree: the run still completes (exit 0)" "0" "$FX_RC"
check "  … the second baseline ran in that order" "test-fx-need.sh test-fx-0prov.sh" "$(order_seen '^baseline\.order\.')"
check "  … and no mutant's run is handed it" "unset" "$(order_seen '^s[0-9]+\.m')"
check "  … the target is not skipped, and nothing is KILLED by the order: every mutant survives these two blind oracles" \
  "$stop_n|0" "$(grep -c '^MUTANT|SURVIVED|' <<< "$FX_OUT")|$(grep -c '^MUTANT|KILLED|' <<< "$FX_OUT")"
grep -q '^NOTE|stop-at-kill|fixture-lib.sh|.*usual order.*not green' <<< "$FX_OUT" \
  && pass "  … and the NOTE says the usual order was kept, and why" \
  || fail "  … the NOTE does not say the order was refused — got: $(grep '^NOTE|stop-at-kill|' <<< "$FX_OUT")"
grep -q 'FAIL: nothing was provided' <<< "$FX_ERR" \
  && pass "  … and stderr shows what went red in that order" \
  || fail "  … stderr does not show what went red — got: $FX_ERR"
# The order comes from every attempt of the baseline, a test's slowest time.
printf 'a.sh 3\nb.sh 2\na.sh 1\nc.sh 0\nd.sh 2\n' > "$TMP/ord.times"
FX_ORD="$( ( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  fr_test_order "$TMP/ord.times" ) )"
check "the order is by each test's slowest time, ties in the order first seen" "c.sh b.sh d.sh a.sh" "$FX_ORD"

# ── 12g'. THE ORDER FROM test-times.conf: BOTH BASELINES AT ONCE ─────────────
# The second baseline waited for the first only to learn the order: a slice of
# sandbox-common.sh took 32 minutes before its first mutant, in 24 of them one worker of
# four at work (2026-12-30). With a rough time for a test of the set the order is known
# beforehand, and both baselines and the coverage pass run side by side. What has to
# stay: all of them are over before the first mutant, each red one is said and treated
# as it is without a list, the list drops no test and stops no run, and no more runs at
# once than --jobs.
#
# The driver here writes down when each run began and ended and what it was given.
# test-fx-role.sh is red, or cannot set itself up, in the runs FX_RED and FX_SCAF name.
# A run that FX_LATE names ends only once FX_LATE_N others of the fixed part have, or
# FX_LATE_S seconds later. One that FX_KILL names kills the job that started it and stays.
FXL="$TMP/repo-list"
cp -a "$FX" "$FXL"
mv "$FXL/tests/run-all.sh" "$FXL/tests/run-all-real.sh"
cat > "$FXL/tests/run-all.sh" <<'EOF'
#!/usr/bin/env bash
label="${TMPDIR##*/}"
printf 'start|%s|%s|%s|%s\n' "$label" "${RA_ORDER:-unset}" "$*" "${PWD##*/}" >> "$FX_EVENTS"
if [[ -n "${FX_KILL:-}" && "$label" =~ ^($FX_KILL) ]]; then
  echo "$$" > "$FX_EVENTS.orphan"; kill -KILL "$PPID"; sleep 60; exit 1
fi
if [[ "$label" == s[0-9]*.m* && -s "$FX_EVENTS.orphan" ]] && kill -0 "$(cat "$FX_EVENTS.orphan")" 2>/dev/null; then
  printf 'alive|%s\n' "$label" >> "$FX_EVENTS"
fi
bash "$(dirname "${BASH_SOURCE[0]}")/run-all-real.sh" "$@"; rc=$?
if [[ -n "${FX_LATE:-}" && "$label" =~ ^($FX_LATE) ]]; then
  if [[ -n "${FX_LATE_N:-}" ]]; then
    for (( i = 0; i < 300; i++ )); do
      n="$(grep '^end|' "$FX_EVENTS" | grep -cvE "^end\|($FX_LATE)")"
      (( n < FX_LATE_N )) || break
      sleep 0.1
    done
  else sleep "${FX_LATE_S:-1}"; fi
fi
printf 'end|%s\n' "$label" >> "$FX_EVENTS"
exit "$rc"
EOF
cat > "$FXL/tests/test-fx-0blind.sh" <<'EOF'
#!/usr/bin/env bash
printf 'PASS: blind\n'
EOF
cat > "$FXL/tests/test-fx-role.sh" <<'EOF'
#!/usr/bin/env bash
in_run() { [[ -n "$1" && "$TMPDIR" =~ /tmp/($1)[^/]*/ ]]; }
if in_run "${FX_SCAF:-}"; then
  printf 'x' >> "$FX_SCAFN"
  if [[ "$(wc -c < "$FX_SCAFN")" -le "$FX_SCAFS" ]]; then printf 'SCAFFOLD-FAILED: no room in this run\n'; exit 1; fi
fi
if in_run "${FX_SLOW:-}"; then sleep "${FX_SLOW_S:-3}"; fi
if in_run "${FX_SLOW2:-}"; then sleep "$FX_SLOW2_S"; fi
if in_run "${FX_RED:-}"; then printf 'FAIL: red in this run\n'; exit 1; fi
printf 'PASS: played its part\n'
EOF
chmod +x "$FXL/tests/run-all.sh" "$FXL/tests/test-fx-0blind.sh" "$FXL/tests/test-fx-role.sh"
( cd "$FXL" && git add -A && git -c user.email=t@example -c user.name=t commit -qm list ) >/dev/null 2>&1
LST_SET="test-fx-0blind.sh,test-fx-a.sh,test-fx-role.sh"
CONF_LST="$(conf lst "fixture-lib.sh|EXECUTED-WHOLE|$LST_SET")"
FX_EVENTS=""
# test-fx-a.sh is in the set and not in the list, test-fx-gone.sh the other way round.
printf '# a comment\n\ntest-fx-role.sh 1\ntest-fx-0blind.sh 90\ntest-fx-gone.sh 0\n' > "$TMP/times.list"
LST_WANT="test-fx-role.sh test-fx-a.sh test-fx-0blind.sh"
# The runs of this part do not depend on each other: they go four at a time, each in a
# folder of its own, and are looked at afterwards.
lst_run() {   # <name> [VAR=value…] -- <args…>: starts one run with the list
  local d="$TMP/lst.${1//[^a-z0-9]/-}"; shift; local -a vars=()   # sha1sum marks a path with a backslash
  while [[ "$1" != -- ]]; do vars+=("$1"); shift; done; shift
  mkdir -p "$d"; : > "$d/events"; : > "$d/scafn"
  while (( $(jobs -rp | wc -l) >= 4 )); do wait -n; done
  # shellcheck disable=SC2163  # each is NAME=value
  ( for v in "FALSIFY_TEST_TIMES=$TMP/times.list" "FX_EVENTS=$d/events" "FX_SCAFN=$d/scafn" "${vars[@]}"; do export "$v"; done
    TMP="$d"
    fx_run "${LST_RUNNER:-$RUN}" "${LST_CONF:-$CONF_LST}" "$FXL" "$d/wit" "$@" 2>/dev/null
    printf '%s' "$FX_RC" > "$d/rc" ) &
}
lst_see() {   # <name>: that run is the one the checks below are about
  local d="$TMP/lst.${1//[^a-z0-9]/-}"
  FX_EVENTS="$d/events"; FX_RC="$(cat "$d/rc")"; FX_OUT="$(cat "$d/stdout")"; FX_ERR="$(cat "$d/stderr")"
}
# What was over when the first mutant's run began, or at the end where none did.
fixed_over() {
  awk -F'|' '
    function kind(l) { return l ~ /^baseline\.order\./ ? "order" : l ~ /^baseline\./ ? "first" : l ~ /^cov/ ? "cov" : "" }
    $1 == "start" && $2 ~ /^s[0-9]+\.m/ { exit }
    kind($2) != "" { if ($1 == "start") open++; else { open--; over[kind($2)]++ } }
    END { printf "first %d, order %d, coverage %d, open %d", over["first"], over["order"], over["cov"], open }' "$FX_EVENTS"
}
at_once() { awk -F'|' '$1 == "start" { if (++n > m) m = n } $1 == "end" { n-- } END { printf "%d", m }' "$FX_EVENTS"; }
left_open() { awk -F'|' '$1 == "start" { n++ } $1 == "end" { n-- } END { printf "%d", n }' "$FX_EVENTS"; }
handed() {   # <3 the order | 4 what it was asked to run | 5 the tree it ran in> <label regex>
  FX_RE="$2" awk -F'|' -v f="$1" '$1 == "start" && $2 ~ ENVIRON["FX_RE"] { print $f }' "$FX_EVENTS" | sort -u | paste -sd'|' -
}
lst_verdicts() { awk -F'|' '$1 == "MUTANT" { print $3 "|" $2 "|" $7 }' <<< "$FX_OUT" | sort; }

printf 'test-fx-role.sh -1\n\001\002\n' > "$TMP/times.odd-run"
lst_all=(--controls 0 --select-oracles --stop-at-kill) LST_1='baseline\.[0-9]' LST_2='baseline\.order'
lst_run plain FALSIFY_TEST_TIMES=/nonexistent/list -- --jobs 1 --controls 0
# Each run of the fixed part lasts long enough that what may run at once does.
for j in 4 2 1; do lst_run "jobs$j" FX_LATE='baseline|cov' "FX_LATE_S=$j" -- --jobs "$j" --controls 1 --select-oracles --stop-at-kill; done
lst_run red.nolist FALSIFY_TEST_TIMES=/nonexistent/list "FX_RED=$LST_1" -- --jobs 4 "${lst_all[@]}"
# Of the fixed part's runs one is the first baseline, one the second, and five are the coverage pass's.
lst_run red1.last  "FX_RED=$LST_1" "FX_LATE=$LST_1" FX_LATE_N=6 -- --jobs 4 "${lst_all[@]}"
lst_run red1.first "FX_RED=$LST_1" "FX_LATE=$LST_2|cov" FX_LATE_N=1 -- --jobs 4 "${lst_all[@]}"
scaf=("FX_SCAF=$LST_1" FALSIFY_BASELINE_ATTEMPTS=3)
lst_run scaf1.last  "${scaf[@]}" FX_SCAFS=99 "FX_LATE=$LST_1" FX_LATE_N=6 -- --jobs 4 "${lst_all[@]}"
lst_run scaf1.first "${scaf[@]}" FX_SCAFS=99 "FX_LATE=$LST_2|cov" FX_LATE_N=3 -- --jobs 4 "${lst_all[@]}"
lst_run scaf1.once  "${scaf[@]}" FX_SCAFS=1 -- --jobs 4 "${lst_all[@]}"
lst_run red2.last  "FX_RED=$LST_2" "FX_LATE=$LST_2" FX_LATE_N=6 -- --jobs 4 --controls 1 --select-oracles --stop-at-kill
lst_run red2.first "FX_RED=$LST_2" "FX_LATE=$LST_1|cov" FX_LATE_N=1 -- --jobs 4 --controls 1 --select-oracles --stop-at-kill
lst_run scaf2.once "FX_SCAF=$LST_2" FX_SCAFS=1 -- --jobs 4 "${lst_all[@]}"
lst_run redcov.last  FX_RED=cov FX_LATE=cov FX_LATE_N=2 -- --jobs 4 "${lst_all[@]}"
lst_run redcov.first FX_RED=cov FX_LATE=baseline FX_LATE_N=3 -- --jobs 4 "${lst_all[@]}"
lst_run red1.jobs1 "FX_RED=$LST_1" -- --jobs 1 "${lst_all[@]}"
lst_run slow2 "FX_SLOW=$LST_2" FX_SLOW2=cov FX_SLOW2_S=12 -- --jobs 4 "${lst_all[@]}" --timeout 12
lst_run red2.slow "FX_SLOW=$LST_2" FX_SLOW_S=6 "FX_RED=$LST_2" -- --jobs 4 --controls 0 --stop-at-kill
lst_run odd "FALSIFY_TEST_TIMES=$TMP/times.odd-run" FX_LATE=baseline -- --jobs 4 "${lst_all[@]}"
# The list's order is the usual one.
printf 'test-fx-0blind.sh 1\ntest-fx-a.sh 2\ntest-fx-role.sh 3\n' > "$TMP/times.usual"
lst_run same.red "FALSIFY_TEST_TIMES=$TMP/times.usual" "FX_RED=$LST_2" -- --jobs 4 "${lst_all[@]}"
lst_run same.green "FALSIFY_TEST_TIMES=$TMP/times.usual" -- --jobs 4 "${lst_all[@]}"
# A baseline's job is killed, and one has no tree to run in.
lst_run dead1 "FX_KILL=$LST_1" -- --jobs 4 "${lst_all[@]}"
lst_run dead2 "FX_KILL=$LST_2" -- --jobs 4 "${lst_all[@]}"
cat > "$TMP/run-notree.sh" <<EOF
#!/usr/bin/env bash
set +u
# shellcheck source=/dev/null
source "$RUN"
eval "\$(declare -f fr_seed_slot | sed '1s/fr_seed_slot/fr_seed_slot_real/')"
fr_seed_slot() { [[ "\$1" != order ]] || return 1; fr_seed_slot_real "\$@"; }
set -uo pipefail
falsify_main "\$@"
exit \$?
EOF
lst_run notree "LST_RUNNER=$TMP/run-notree.sh" -- --jobs 4 "${lst_all[@]}"
# Three tests and --timeout 5: 15 seconds for the set. Its second baseline takes five and more.
clk=("FX_SLOW=$LST_2" 'FX_SLOW2=c[0-9]+\.n')
lst_run clock.fits "${clk[@]}" FX_SLOW_S=5 FX_SLOW2_S=17 -- --jobs 2 --controls 1 --stop-at-kill --timeout 5
lst_run clock.over "${clk[@]}" FX_SLOW_S=2 FX_SLOW2_S=90 -- --jobs 2 --controls 1 --stop-at-kill --timeout 2
CONF_LST2="$(conf lst2 "fixture-lib.sh|EXECUTED-WHOLE|$LST_SET"$'\n''fixture-sel.sh|EXECUTED-PARTIAL|test-fx-sel-one.sh|sel_one')"
lst_run clock.two "FX_SLOW=$LST_2" FX_SLOW_S=5 "LST_CONF=$CONF_LST2" -- --jobs 2 --controls 0 --stop-at-kill --timeout 5
lst_run clock.set "${clk[@]}" FX_SLOW_S=2 FX_SLOW2_S=90 FALSIFY_TEST_CLOCK=0 -- --jobs 2 --controls 1 --stop-at-kill --timeout 2
wait

lst_see plain
check "control: this set runs without the options (exit 0)" "0" "$FX_RC"
lst_ref="$(lst_verdicts)"; lst_n="$(grep -c . <<< "$lst_ref")"
[[ "$lst_ref" == *"|KILLED|"* && "$lst_ref" == *"|SURVIVED|"* ]] \
  && pass "control: it has kills and a survivor ($lst_n mutants)" || fail "control: it should have both — got $lst_ref"

# The coverage pass has five runs: one for each test with the target traced, and one more,
# with it gutted, for each of the two that never touch it.
for j in 4 2 1; do
  lst_see "jobs$j"
  check "a listed order, --jobs $j: the run completes (exit 0)" "0" "$FX_RC"
  check "  … both baselines and each test's coverage are over before the first mutant" \
    "first 1, order 1, coverage 5, open 0" "$(fixed_over)"
  check "  … $j at once and no more" "$j" "$(at_once)"
  check "  … and every verdict and signal is the one without the options" "$lst_ref" "$(lst_verdicts)"
  how="side by side"; [[ "$j" != 1 ]] || how="one after the other"
  grep -q "^NOTE|fixed-part|fixture-lib.sh|[0-9]*ms before the first mutant: .*$how\$" <<< "$FX_OUT" \
    && pass "  … and the record says what it took, $how" || fail "  … no NOTE|fixed-part — got: $(grep '^NOTE|fixed' <<< "$FX_OUT")"
done
check "  … the first baseline runs in the usual order, the second in the list's: a test that is not listed in the middle, one that is not of the set left out" \
  "unset|$LST_WANT" "$(handed 3 '^baseline\.[0-9]')|$(handed 3 '^baseline\.order\.')"
check "  … and the control and the mutants in the list's too" "$LST_WANT|$LST_WANT" "$(handed 3 '^c[0-9]+\.n')|$(handed 3 '^s[0-9]+\.m')"
check "  … the baselines and the control are asked for the whole set, whatever is listed" \
  "-v ${LST_SET//,/ }" "$(handed 4 '^(baseline|c[0-9]+\.n)')"
check "  … each baseline in a tree of its own, and no other run in the second one's" "w0|worder|1" \
  "$(handed 5 '^baseline\.[0-9]')|$(handed 5 '^baseline\.order\.')|$(grep -c '^start|.*|worder$' "$FX_EVENTS")"
check "  … and so is the record" "BASELINE|fixture-lib.sh|$LST_SET|PASS" "$(grep '^BASELINE|' <<< "$FX_OUT" | cut -d'|' -f1-4)"
for t in ${LST_SET//,/ }; do
  # test-fx-a.sh alone sources the target: its lines are counted, listed or not.
  traced=NONE; [[ "$t" == test-fx-a.sh ]] && traced='[1-9]'
  grep -q "^NOTE|selection|fixture-lib.sh|.* $t=$traced" <<< "$FX_OUT" && grep -q "^NOTE|test-times|fixture-lib.sh|.*$t=[0-9]" <<< "$FX_OUT" \
    && pass "  … $t was traced and timed" || fail "  … $t was not traced or not timed — $(grep -E '^NOTE\|(selection|test-times)\|' <<< "$FX_OUT" | cut -c1-300)"
done
grep -q "^NOTE|stop-at-kill|fixture-lib.sh|.*quickest first: $LST_WANT (by test-times.conf, green in that order on a freshly seeded tree" <<< "$FX_OUT" \
  && pass "  … and the NOTE names the order and where it is from" || fail "  … the NOTE — got: $(grep '^NOTE|stop-at-kill|' <<< "$FX_OUT")"

# ONE OF THE THREE IS RED, whether it is over before the others or after them. The
# record is the one of a run without a list, and nothing is left running.
lst_see red.nolist
red_ref="$(grep '^SKIPPED|' <<< "$FX_OUT")"
check "control: without a list a red baseline skips the target" "SKIPPED|fixture-lib.sh|$LST_SET|$lst_n|baseline-not-green" "$red_ref"
for how in last first; do
  lst_see "red1.$how"
  check "the first baseline red and over $how, the second green: skipped, as without a list" "$red_ref|1" "$(grep '^SKIPPED|' <<< "$FX_OUT")|$FX_RC"
  check "  … no mutant ran, and nothing is left running" "0|none|0" "$(grep -c '^MUTANT|' <<< "$FX_OUT")|$(handed 3 '^s[0-9]' | grep . || echo none)|$(left_open)"
  grep -q 'baseline output: .*FAIL: red in this run' <<< "$FX_ERR" && pass "  … and stderr shows what went red" || fail "  … stderr does not — got: $FX_ERR"

  lst_see "scaf1.$how"
  check "the first baseline unable to set itself up and over $how: skipped for that, after three attempts" \
    "SKIPPED|fixture-lib.sh|$LST_SET|$lst_n|baseline-scaffold|3|0" "$(grep '^SKIPPED|' <<< "$FX_OUT")|$(grep -c '^start|baseline\.[0-9]' "$FX_EVENTS")|$(left_open)"
done
lst_see scaf1.once
check "unable once: it is tried again, by itself, and the target is measured" "0|first 2, order 1, coverage 5, open 0|$lst_ref" "$FX_RC|$(fixed_over)|$(lst_verdicts)"
for how in last first; do
  lst_see "red2.$how"
  check "the second baseline red and over $how, the first green: the order is not used, and the verdicts are the same" \
    "0|unset|$lst_ref" "$FX_RC|$(handed 3 '^(s|c)[0-9]+\.[mn]')|$(lst_verdicts)"
  grep -q '^NOTE|stop-at-kill|fixture-lib.sh|.*usual order.*not green' <<< "$FX_OUT" && grep -q 'FAIL: red in this run' <<< "$FX_ERR" \
    && pass "  … the NOTE says so, and stderr what went red" || fail "  … got: $(grep '^NOTE|stop-at-kill|' <<< "$FX_OUT") $FX_ERR"
done
lst_see scaf2.once
check "the second baseline gets one attempt, as ever" "0|unset|1" "$FX_RC|$(handed 3 '^s[0-9]+\.m')|$(grep -c '^start|baseline\.order' "$FX_EVENTS")"
for how in last first; do
  lst_see "redcov.$how"
  check "a test red on its own in the coverage pass, which is over $how: every mutant runs the whole set, in the order" \
    "0|1|-v ${LST_SET//,/ }|$LST_WANT|$lst_ref" \
    "$FX_RC|$(grep -c '^NOTE|selection|fixture-lib.sh|off: test-fx-role.sh ' <<< "$FX_OUT")|$(handed 4 '^s[0-9]+\.m')|$(handed 3 '^s[0-9]+\.m')|$(lst_verdicts)"
done
lst_see red1.jobs1
check "--jobs 1: after a red first baseline nothing more is started" "first 1, order 0, coverage 0, open 0|1" "$(fixed_over)|$(grep -c '^SKIPPED|' <<< "$FX_OUT")"

lst_see same.red
check "a list in the usual order, and the second baseline red in it: said, and not used" "0|1|1|unset|$lst_ref" \
  "$FX_RC|$(grep -c '^NOTE|stop-at-kill|fixture-lib.sh|.*usual order.*not green' <<< "$FX_OUT")|$(grep -c 'FAIL: red in this run' <<< "$FX_ERR")|$(handed 3 '^s[0-9]+\.m')|$(lst_verdicts)"
lst_see same.green
check "  … and green: used like any other" "0|1|${LST_SET//,/ }|$lst_ref" \
  "$FX_RC|$(grep -c '^NOTE|stop-at-kill|fixture-lib.sh|.*quickest first: .*by test-times.conf' <<< "$FX_OUT")|$(handed 3 '^s[0-9]+\.m')|$(lst_verdicts)"

# NO RESULT IS NOT A GREEN ONE.
lst_see dead1
check "the first baseline's job is killed: the target is skipped, and no mutant runs" "$red_ref|1|0" \
  "$(grep '^SKIPPED|' <<< "$FX_OUT")|$FX_RC|$(grep -c '^MUTANT|' <<< "$FX_OUT")"
lst_see dead2
check "the second baseline's job is killed: the usual order, the same verdicts, and the record says what happened" "0|1|unset|$lst_ref" \
  "$FX_RC|$(grep -c '^NOTE|stop-at-kill|fixture-lib.sh|.*usual order: the run that tried quickest first .* died before it had a result' <<< "$FX_OUT")|$(handed 3 '^s[0-9]+\.m')|$(lst_verdicts)"
[[ -s "$FX_EVENTS.orphan" ]] && ! grep -q '^alive|' "$FX_EVENTS" && pass "  … and what the killed job had started does not run on beside the mutants" \
  || fail "  … it ran on: $(grep -c '^alive|' "$FX_EVENTS") mutant(s) had it beside them (its pid: $(cat "$FX_EVENTS.orphan" 2>/dev/null))"
lst_see notree
check "there is no tree for the second baseline: the usual order, the same verdicts, and the record says so" "0|1|unset|$lst_ref|0" \
  "$FX_RC|$(grep -c '^NOTE|stop-at-kill|fixture-lib.sh|.*usual order: there was no tree to try quickest first in' <<< "$FX_OUT")|$(handed 3 '^s[0-9]+\.m')|$(lst_verdicts)|$(grep -c '^start|baseline\.order' "$FX_EVENTS")"

# A test's clock is by the slower of its two baselines, never below --timeout.
lst_see red2.slow
red_t="$(sed -n 's/^NOTE|test-times|fixture-lib.sh|.*test-fx-role.sh=\([0-9]*\).*/\1/p' <<< "$FX_OUT")"
[[ "$red_t" =~ ^[0-9]+$ ]] && (( red_t < 6 )) && pass "the times of a second baseline that is red do not count ($red_t s, not 6)" \
  || fail "the times of a second baseline that is red count — got: $(grep '^NOTE|test-times|' <<< "$FX_OUT")"
lst_see slow2
slow_t="$(sed -n 's/^NOTE|test-times|fixture-lib.sh|.*test-fx-role.sh=\([0-9]*\).*/\1/p' <<< "$FX_OUT")"
[[ "$slow_t" =~ ^[0-9]+$ ]] && (( slow_t >= 3 && slow_t < 12 )) && pass "a test slow in the second baseline alone counts with that time ($slow_t s), and not with the coverage pass's, which took 12" \
  || fail "a test slow in the second baseline alone — got: $(grep '^NOTE|test-times|' <<< "$FX_OUT")"
slow_c=$(( 5 * (${slow_t:-0} + 1) )); (( slow_c >= 12 )) || slow_c=12
grep -q "^NOTE|test-clocks|fixture-lib.sh|.*test-fx-role.sh=$slow_c\$" <<< "$FX_OUT" \
  && pass "  … and its clock is five times that" || fail "  … expected $slow_c — got: $(grep '^NOTE|test-clocks|' <<< "$FX_OUT")"
blind_c="$(sed -n 's/^NOTE|test-clocks|fixture-lib.sh|.*test-fx-0blind.sh=\([0-9]*\).*/\1/p' <<< "$FX_OUT")"
(( ${blind_c:-0} >= 12 )) && pass "  … and no clock is below --timeout" || fail "  … test-fx-0blind.sh has a clock of ${blind_c:-none} s"

# THE SET'S CLOCK leaves room for what the set takes here and for one test's own clock.
lst_see clock.fits
set_c="$(sed -n 's/^NOTE|set-clock|fixture-lib.sh|\([0-9]*\)s, not 15s: .*/\1/p' <<< "$FX_OUT")"
# By the run's own records: both baselines' times, and the longest clock of a test.
b1="$(sed -n 's/^BASELINE|.*|PASS|\([0-9]*\)$/\1/p' <<< "$FX_OUT")"
b2="$(sed -n 's/^NOTE|stop-at-kill|.*freshly seeded tree, \([0-9]*\)ms;.*/\1/p' <<< "$FX_OUT")"
c_max="$(sed -n 's/^NOTE|test-clocks|fixture-lib.sh|//p' <<< "$FX_OUT" | tr ' ' '\n' | sed 's/.*=//' | sort -n | tail -1)"
if [[ "$b1|$b2|$c_max" =~ ^[0-9]+\|[0-9]+\|[0-9]+$ ]] && (( b2 > b1 )); then
  check "a set whose baselines show that it needs more than its clock gets that: one and a half times the slower, the second here, and a test's own clock" \
    "$(( (b2 * 3 / 2 + 999) / 1000 + c_max ))" "$set_c"
else
  fail "a set that needs more than its clock — the records: first baseline ${b1:-none} ms, second ${b2:-none} ms, longest clock ${c_max:-none} s"
fi
check "  … a control that takes longer than the old clock and less than the new one passes, on its first attempt" \
  "0|1|0" "$FX_RC|$(grep -c '^CONTROL|PASS|' <<< "$FX_OUT")|$(grep -c '^NOTE|control-retried|' <<< "$FX_OUT")"
(( "$(sed -n 's/^CONTROL|PASS|.*|\([0-9]*\)$/\1/p' <<< "$FX_OUT")" > 15000 )) && pass "  … having taken longer than the old one" \
  || fail "  … it took no longer than the old one: $(grep '^CONTROL|' <<< "$FX_OUT")"
lst_see clock.two
check "  … and the next target's clock is its own again: one test, five seconds" "0|1|1" \
  "$FX_RC|$(grep -c '^NOTE|set-clock|fixture-lib.sh|[0-9]*s, not 15s' <<< "$FX_OUT")|$(grep -c '^NOTE|set-clock|fixture-sel.sh|[0-9]*s, not 5s' <<< "$FX_OUT")"
for how in over set; do
  lst_see "clock.$how"
  check "one that takes longer than its clock is stopped, tried once more, and voids the run as ever ($how)" \
    "1|1|1|CONTROLS|1|1" "$FX_RC|$(grep -c '^CONTROL|FAIL|.*timeout' <<< "$FX_OUT")|$(grep -c '^NOTE|control-retried|' <<< "$FX_OUT")|$(grep '^CONTROLS|' <<< "$FX_OUT")"
  ms="$(sed -n 's/^CONTROL|FAIL|.*|\([0-9]*\)$/\1/p' <<< "$FX_OUT")"
  (( ${ms:-99999} < 60000 )) && pass "  … long before the test would have ended ($ms ms)" || fail "  … it ran ${ms:-for an unknown number of} ms"
done
set_clock_of() {   # <the tests' clocks> <ms of the slower baseline> → fr_set_clock for the set of three, --timeout 120
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    # shellcheck disable=SC2034  # read by the functions of run.sh
    FR_TIMEOUT=120 FR_RA_CLOCKS="$1"
    printf '%s, ' "$(fr_set_clock "$LST_SET" "$2")"
    # shellcheck disable=SC2034
    FR_SET_CLOCK="$(fr_set_clock "$LST_SET" "$2")"
    fr_effective_timeout "$LST_SET" )
}
check "the set's clock: one and a half times the baseline and the longest clock of a test" "1540, 1540" "$(set_clock_of 'a.sh=120 b.sh=790 c.sh=415' 500000)"
check "  … rounded up to a second" "1541, 1541" "$(set_clock_of 'a.sh=120 b.sh=790 c.sh=415' 500001)"
check "  … and today's where that is enough" ", 360" "$(set_clock_of 'a.sh=120 b.sh=120 c.sh=120' 160000)"

check "both baselines get twice the set's clock, since they run beside each other, and nobody else does" "60 60 30" "$( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  # shellcheck disable=SC2034  # read by the functions of run.sh
  FR_OUT="$TMP" FR_WORK="$TMP" FR_JOBS=2 FR_TIMEOUT=10
  fr_seed_slot() { :; }
  fr_rm_tree() { :; }
  # shellcheck disable=SC2034
  falsify_verdict() { FALSIFY_VERDICT=SURVIVED FALSIFY_SIGNAL=none; }
  # shellcheck disable=SC2034
  falsify_run_oracle() { printf '%s' "$4" > "$TMP/limit.$5"; FALSIFY_RC=0 FALSIFY_TIMED_OUT=0 FALSIFY_MS=1; }
  fr_baselines_at_once 0 fixture-lib.sh "$LST_SET" "$LST_WANT"
  printf '%s %s %s' "$(cat "$TMP/limit.baseline")" "$(cat "$TMP/limit.baseline.order")" "$(fr_effective_timeout "$LST_SET")" )"

# One test alone, on a tree of its own, beside the baselines and others: on GitHub that took eleven minutes, once.
check "a test in the coverage pass gets ten times the clock of one, traced or not" "100 100" "$( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  # shellcheck disable=SC2034  # read by the functions of run.sh
  FR_SCRATCH="$TMP/cover-clock" FR_CACHE="$TMP/cover-clock/cache" FR_JOBS=2 FR_TIMEOUT=10 FR_COV_PIDS=() FR_BASE_PIDS=()
  mkdir -p "$FR_CACHE"; printf '#!/usr/bin/env bash\n:\n' > "$FR_CACHE/x.sh"
  fr_rm_tree() { :; }
  # shellcheck disable=SC2034
  falsify_verdict() { FALSIFY_VERDICT=SURVIVED FALSIFY_SIGNAL=none; }
  # shellcheck disable=SC2034
  falsify_run_oracle() { printf '%s' "$4" > "$TMP/limit.$5"; FALSIFY_RC=0 FALSIFY_TIMED_OUT=0 FALSIFY_MS=1; }
  _fr_cover_job x.sh 0 test-a.sh trace; _fr_cover_job x.sh 1 test-b.sh plain; wait
  printf '%s %s' "$(cat "$TMP/limit.cov0.trace")" "$(cat "$TMP/limit.cov1.plain")" )"

# A DAMAGED LIST gives the order that can be read out of it, or none; it stops nothing.
lst_order() {   # the list on stdin → the order for the set
  cat > "$TMP/times.odd"
  ( set +u
    # shellcheck source=/dev/null
    FALSIFY_TEST_TIMES="$TMP/times.odd" source "$RUN" >/dev/null 2>&1
    fr_listed_order "$LST_SET" )
}
check "an empty list gives no order" "" "$(lst_order < /dev/null)"
check "one that knows no test of the set gives none" "" "$(printf 'test-fx-gone.sh 3\n' | lst_order)"
check "nor does one that knows less than half of it" "" "$(printf 'test-fx-role.sh 1\n' | lst_order)"
check "a line with no number, a negative one, a fraction, a third word or a CR is passed over" "" \
  "$(printf 'test-fx-a.sh 3\ntest-fx-role.sh\ntest-fx-role.sh x\ntest-fx-role.sh -5\ntest-fx-role.sh 1.5\ntest-fx-role.sh 1 s\ntest-fx-role.sh 1\r\n' | lst_order)"
check "of two lines for one test the later counts" "$LST_WANT" "$(printf 'test-fx-role.sh 99\ntest-fx-0blind.sh 50\ntest-fx-role.sh 1\n' | lst_order)"
check "a last line with no end is read" "$LST_WANT" "$(printf 'test-fx-0blind.sh 50\ntest-fx-role.sh 1' | lst_order)"
check "bytes that are no text do not get in the way" "$LST_WANT" "$(printf '\377\376\001 7\ntest-fx-role.sh 1\n\200\ntest-fx-0blind.sh 50\n' | lst_order)"
check "a set of one test has no order" "" "$( set +u
  # shellcheck source=/dev/null
  FALSIFY_TEST_TIMES="$TMP/times.list" source "$RUN" >/dev/null 2>&1
  fr_listed_order test-fx-role.sh )"
lst_see odd
check "a run with a damaged list goes the old way, one after the other, with the same verdicts" \
  "0|start end|$lst_ref" "$FX_RC|$(awk -F'|' '$2 ~ /^baseline\./ { print $1 }' "$FX_EVENTS" | head -2 | paste -sd' ' -)|$(lst_verdicts)"
grep -q '^NOTE|fixed-part|fixture-lib.sh|.*one after the other$' <<< "$FX_OUT" && pass "  … and says so" || fail "  … got: $(grep '^NOTE|fixed' <<< "$FX_OUT")"

# AN INTERRUPT while both baselines run ends the run and takes both along (12e).
lg_pids="$TMP/linger4.pids"; : > "$lg_pids"; printf 1 > "$TMP/linger4.count"
lg_tmp="$TMP/linger4-tmp"; mkdir -p "$lg_tmp"
CONF_LINGER4="$(conf linger4 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-0blind.sh,test-fx-linger.sh')"
printf 'test-fx-linger.sh 1\n' > "$TMP/times.linger"
FALSIFY_REPO="$FXL" FALSIFY_CONF="$CONF_LINGER4" TMPDIR="$lg_tmp" FALSIFY_TEST_TIMES="$TMP/times.linger" \
FX_LINGER_PIDS="$lg_pids" FX_LINGER_COUNT="$TMP/linger4.count" \
  bash "$RUN" --jobs 2 --controls 0 --timeout 300 --stop-at-kill > "$TMP/linger4.out" 2>&1 &
lg_run=$!
for _ in $(seq 1 300); do [[ "$(grep -c . "$lg_pids")" -ge 4 ]] && break; sleep 0.1; done
if [[ "$(grep -c . "$lg_pids")" -ge 4 ]]; then
  kill -TERM "$lg_run"
  for _ in $(seq 1 100); do kill -0 "$lg_run" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$lg_run" 2>/dev/null; then
    kill -KILL "$lg_run" 2>/dev/null; wait "$lg_run" 2>/dev/null; lg_rc="still running 10s after the TERM"
  else wait "$lg_run"; lg_rc=$?; fi
  check "a run interrupted while both baselines run exits on the signal" "143" "$lg_rc"
  for _ in $(seq 1 50); do
    lg_alive=""
    while IFS= read -r p; do kill -0 "$p" 2>/dev/null && lg_alive+=" $p"; done < "$lg_pids"
    [[ -z "$lg_alive" ]] && break
    sleep 0.1
  done
  [[ -z "$lg_alive" ]] && pass "  … and both are gone, their children with them" || fail "  … one outlived the run:$lg_alive"
  check "  … and its scratch is gone" "" "$(find "$lg_tmp" -mindepth 1 -maxdepth 1 -name 'tmp.*' 2>/dev/null)"
else
  fail "both baselines never ran at once (out: $(tail -3 "$TMP/linger4.out" | tr '\n' ' '))"
  kill -TERM "$lg_run" 2>/dev/null; wait "$lg_run" 2>/dev/null
fi
while IFS= read -r p; do kill -KILL "$p" 2>/dev/null; done < "$lg_pids"
unset FX_EVENTS

# The list in the repository: each target CI runs with --stop-at-kill goes the new way.
for t in project.sh sandbox-common.sh repo.sh build.sh project-init.sh sync-to-projects.sh; do
  lst_oracle="$(awk -F'|' -v t="$t" '$1 == t || $1 == "base/" t { print $3 }' "$TESTS_DIR/falsify/targets.conf")"   # base/: mgd-ai-containers
  lst_real="$( set +u; unset FALSIFY_TEST_TIMES
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    fr_listed_order "$lst_oracle" )"
  [[ -n "$lst_real" && "$(tr ' ' '\n' <<< "$lst_real" | sort)" == "$(tr ',' '\n' <<< "$lst_oracle" | sort)" ]] \
    && pass "tests/falsify/test-times.conf has an order for $t's tests, with every one of them in it" \
    || fail "tests/falsify/test-times.conf lists less than half of $t's tests (its header says how to renew it): its baselines run one after the other"
done
check "  … and has no line that is passed over" "" "$(grep -vE '^(#.*|test-[a-z0-9-]+\.sh [0-9]{1,5})?$' "$TESTS_DIR/falsify/test-times.conf")"

# ── 12h. WHAT A BASELINE OR A CONTROL LEFT IS NOT THE NEXT MUTANT'S (TST-35) ──
# A mutant's run is followed by a check of its worker tree, re-seeded if the
# run left it changed. The baseline and the controls were not: the first mutant
# to run in slot 0 after the baseline, and the next in a slot after a control,
# read what they had left. test-fx-left.sh fails when it finds a file an earlier
# run of itself left, and asserts nothing about the target, so every mutant
# must SURVIVE. Before the fix, the first after the baseline and the first
# after each control were KILLED, by nothing the mutant did.
CONF_LEFT="$(conf left 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-left.sh')"
fx_run "$RUN" "$CONF_LEFT" "$FXS" "$TMP/wit-left" --jobs 1 --controls 2
check "an oracle red on its own leftovers kills no mutant after the baseline or a control" \
  "$stop_n|0" "$(grep -c '^MUTANT|SURVIVED|' <<< "$FX_OUT")|$(grep -c '^MUTANT|KILLED|' <<< "$FX_OUT")"
check "  … the controls passed" "0" "$(grep -c '^CONTROL|FAIL|' <<< "$FX_OUT")"
[[ "$(grep -c '^NOTE|reseed|fixture-lib.sh|the baseline left' <<< "$FX_OUT")" == 1 \
   && "$(grep -c '^NOTE|reseed|fixture-lib.sh|a control left' <<< "$FX_OUT")" -ge 1 ]] \
  && pass "  … and the re-seeds after the baseline and after a control are on the record" \
  || fail "  … no NOTE|reseed for the baseline or a control — got: $(grep '^NOTE|reseed' <<< "$FX_OUT" | cut -c1-120 | tr '\n' ' ')"

# And the second baseline is a run in slot 0 like the first: what it left is
# cleared before a mutant runs there.
CONF_LEFTORD="$(conf leftord 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-0slow.sh,test-fx-left.sh')"
fx_run "$RUN" "$CONF_LEFTORD" "$FXS" "$TMP/wit-leftord" --jobs 1 --controls 0 --stop-at-kill
check "  … nor after the baseline in the run's order" \
  "$stop_n|0|1" "$(grep -c '^MUTANT|SURVIVED|' <<< "$FX_OUT")|$(grep -c '^MUTANT|KILLED|' <<< "$FX_OUT")|$(grep -c "^NOTE|reseed|fixture-lib.sh|the baseline in the run's order left" <<< "$FX_OUT")"

# ── 12i. AN ORDER MUST NOT TURN A SURVIVOR INTO A KILL (review of 9d07b9d) ────
# The second baseline proves the order green on the pristine tree, and nothing
# about a mutant's. A mutant can make one test leave something another reads,
# and then the order decides the verdict: fx_where's mutants make
# test-fx-w-quick.sh write fx-w.out into the tree, where test-fx-0w-check.sh
# fails on finding it. In the usual order the checker runs first, finds nothing,
# and the mutant SURVIVES, which is what the whole set says without the flag and
# what a ledger entry is owed for. Quickest first, the writer runs first and the
# checker kills. So a kill in the order whose run left the worker tree changed
# is not believed: the set runs again in the usual order, on a re-seeded tree,
# and that verdict is the one recorded.
CONF_W="$(conf where 'fixture-where.sh|EXECUTED-WHOLE|test-fx-0w-check.sh,test-fx-w-quick.sh')"
stop_reset
fx_run "$RUN" "$CONF_W" "$FXS" "$TMP/wit-w0" --jobs 1 --controls 0
w_ref="$(stop_verdicts)"; w_n="$(grep -c '^MUTANT|' <<< "$FX_OUT")"
[[ "$w_n" -ge 1 && "$(grep -c '^MUTANT|SURVIVED|' <<< "$FX_OUT")" == "$w_n" ]] \
  && pass "control: without --stop-at-kill every mutant of the writer survives ($w_n)" \
  || fail "control: the writer's mutants should all survive in the usual order — got: $(stop_verdicts | tr '\n' ' ')"
stop_reset
fx_run "$RUN" "$CONF_W" "$FXS" "$TMP/wit-w1" --jobs 1 --controls 0 --stop-at-kill
check "--stop-at-kill on that target runs (exit 0)" "0" "$FX_RC"
check "  … the order was proved and handed out" "test-fx-w-quick.sh test-fx-0w-check.sh" "$(order_seen '^s[0-9]+\.m[0-9]+\.[0-9]')"
[[ -n "$w_ref" && "$(stop_verdicts)" == "$w_ref" ]] \
  && pass "  … and every mutant still SURVIVES: the order's kill is not recorded" \
  || fail "  … the order changed a verdict — usual: $(tr '\n' ' ' <<< "$w_ref") ordered: $(stop_verdicts | tr '\n' ' ')"
check "  … each was run again in the usual order, handed no order" "$w_n|unset" \
  "$(grep -c '^NOTE|order-rerun|fixture-where.sh:' <<< "$FX_OUT")|$(order_seen '^s[0-9]+\.m[0-9]+\.u\.')"
check "  … on a tree re-seeded first" "$w_n" "$(grep -c '^NOTE|reseed|fixture-where.sh:.*before the set ran again in the usual order' <<< "$FX_OUT")"
check "  … and that run is still told to stop at a FAIL: line" "1" "$(stop_seen '^s[0-9]+\.m[0-9]+\.u\.')"
check "  … the record says what the order gave" "$w_n" "$(grep -c '^NOTE|order-rerun|fixture-where.sh:[^|]*|KILLED quickest first' <<< "$FX_OUT")"
# UNPROVEN hides a survivor as a kill does: check-ledger.sh asks no entry for a
# mutant every record of which is UNPROVEN. Here the slow test's SETUP breaks on
# what the writer left (and one that hung on it, stopped by its clock, is the
# same case), so the order's verdict is UNPROVEN where the usual order's is
# SURVIVED. Any verdict in the order but SURVIVED, from a run that left the tree
# changed, is run again (re-review of 2c230b7).
CONF_WS="$(conf wheres 'fixture-where.sh|EXECUTED-WHOLE|test-fx-0w-scaf.sh,test-fx-w-quick.sh')"
fx_run "$RUN" "$CONF_WS" "$FXS" "$TMP/wit-w2" --jobs 1 --controls 0
ws_ref="$(stop_verdicts)"
check "control: with a reader whose setup breaks, every mutant survives the usual order" \
  "$w_n|$w_n" "$(grep -c '^MUTANT|' <<< "$FX_OUT")|$(grep -c '^MUTANT|SURVIVED|' <<< "$FX_OUT")"
fx_run "$RUN" "$CONF_WS" "$FXS" "$TMP/wit-w3" --jobs 1 --controls 0 --stop-at-kill
[[ -n "$ws_ref" && "$(stop_verdicts)" == "$ws_ref" ]] \
  && pass "  … and with the order too: an UNPROVEN from a run that left the tree changed is not recorded either" \
  || fail "  … the order changed a verdict — usual: $(tr '\n' ' ' <<< "$ws_ref") ordered: $(stop_verdicts | tr '\n' ' ')"
check "  … each was run again, and the record says the order gave UNPROVEN" "$w_n" \
  "$(grep -c '^NOTE|order-rerun|fixture-where.sh:[^|]*|UNPROVEN quickest first' <<< "$FX_OUT")"
# With --select-oracles the tree is looked at twice: after the selected subset,
# where what it left is cleared before the rest runs, and at the end. A subset
# that hung on another test's leftover has its UNPROVEN recorded after a rest
# that ran green on the re-seeded tree, so the look at the end finds nothing:
# either look finding the tree changed sends the mutant to the usual order
# (third review, of a29e02a). The runs are stubbed, as in 12d: `ord` marks one
# handed the order.
check "a subset that hung in the order and left the tree changed: the whole set runs again in the usual order, on a tree seeded afresh, and decides" \
  "run b.sh 15 MUTATED ord|reseed|run a.sh,c.sh 15 MUTATED ord|reseed|run a.sh,b.sh,c.sh 15 MUTATED|MUTANT|SURVIVED" \
  "$(sel_decide ordhang | awk -F'|' '/^(run|reseed)/ { print } $1 == "MUTANT" { print $1 "|" $2 }' | paste -sd'|' -)"
check "  … with the order's verdict on the record, and no selection-rerun note beside it" "1|0" \
  "$(sel_decide ordhang | grep -c '^NOTE|order-rerun|t.sh:cond-negate:deadbeef|UNPROVEN quickest first (timeout)')|$(sel_decide ordhang | grep -c '^NOTE|selection-rerun|')"
check "  … one that hung and left the tree as it was is not run again: the timeout stands" \
  "run b.sh 15 MUTATED ord|run a.sh,c.sh 15 MUTATED ord|MUTANT|UNPROVEN|0" \
  "$(sel_decide ordclean | awk -F'|' '/^(run|reseed)/ { print } $1 == "MUTANT" { print $1 "|" $2 }' | paste -sd'|' -)|$(sel_decide ordclean | grep -c '^NOTE|order-rerun|')"
check "  … and a miss that the usual order's run decided says which run killed" "1" \
  "$(sel_decide ordmiss | grep -c '^NOTE|selection-miss|t.sh:cond-negate:deadbeef|selected b.sh survived; the whole set, run again in the usual order, killed (exit+failline)')"

# ── 12j. A RE-SEED THAT FAILS OUTSIDE A MUTANT'S RUN FAILS THE RUN TOO ────────
# A slot that could not be re-seeded holds a tree that is not the repo, and the
# run says so and exits non-zero (FR_RESEED_FAILED), because every verdict from
# that slot afterwards is about another tree. That was counted from a mutant's
# and a control's records only. The re-seed after the baseline (TST-35) and the
# fresh seed for the second baseline happen in the run's own shell, and a
# failure there went by with a NOTE and exit 0 (review of 9d07b9d). The runner
# here is the real one with fr_seed_slot failing on the calls named.
cat > "$TMP/run-seedfail.sh" <<EOF
#!/usr/bin/env bash
set +u
# shellcheck source=/dev/null
source "$RUN"
eval "\$(declare -f fr_seed_slot | sed '1s/fr_seed_slot/fr_seed_slot_real/')"
fr_seed_slot() {
  local n; n=\$(( \$(cat "\$FX_SEEDN" 2>/dev/null || printf 0) + 1 )); printf '%s\n' "\$n" > "\$FX_SEEDN"
  case " \$FX_SEEDFAIL " in *" \$n "*) return 1 ;; esac
  fr_seed_slot_real "\$@"
}
set -uo pipefail
falsify_main "\$@"
exit \$?
EOF
export FX_SEEDN="$TMP/seed.n" FX_SEEDFAIL=""
rm -f "$TMP/seed.n"
fx_run "$TMP/run-seedfail.sh" "$CONF_LEFT" "$FXS" "$TMP/wit-sf0" --jobs 1 --controls 0
check "control: the wrapped runner with no failing seed completes (exit 0)" "0" "$FX_RC"
# Slot 0 is seeded once before the baseline; the re-seed after it is the second.
rm -f "$TMP/seed.n"
FX_SEEDFAIL=2 fx_run "$TMP/run-seedfail.sh" "$CONF_LEFT" "$FXS" "$TMP/wit-sf1" --jobs 1 --controls 0
check "a re-seed that fails after the baseline is on the record" "1" \
  "$(grep -c '^NOTE|reseed-failed|fixture-lib.sh|.*after the baseline' <<< "$FX_OUT")"
[[ "$FX_RC" != 0 ]] && grep -q 'RESEED FAILED' <<< "$FX_ERR" \
  && pass "  … and fails the run, named on stderr" \
  || fail "  … the run did not fail for it (rc=$FX_RC) — stderr: $(tail -3 <<< "$FX_ERR" | tr '\n' ' ')"
# The fresh seed for the second baseline: the baseline left nothing here, so it is the second call again.
rm -f "$TMP/seed.n"
stop_reset
FX_SEEDFAIL=2 fx_run "$TMP/run-seedfail.sh" "$CONF_ORD" "$FXS" "$TMP/wit-sf2" --jobs 1 --controls 0 --stop-at-kill
check "a fresh seed that fails before the second baseline is on the record" "1" \
  "$(grep -c '^NOTE|reseed-failed|fixture-lib.sh|' <<< "$FX_OUT")"
[[ "$FX_RC" != 0 ]] && grep -q 'RESEED FAILED' <<< "$FX_ERR" \
  && pass "  … and fails the run, named on stderr" \
  || fail "  … the run did not fail for it (rc=$FX_RC) — stderr: $(tail -3 <<< "$FX_ERR" | tr '\n' ' ')"
grep -q '^NOTE|stop-at-kill|fixture-lib.sh|.*usual order' <<< "$FX_OUT" \
  && pass "  … and the order is not used" || fail "  … the NOTE does not say the usual order was kept — got: $(grep '^NOTE|stop-at-kill|' <<< "$FX_OUT")"
check "  … no run was handed one" "unset" "$(order_seen '^s[0-9]+\.m')"
# And the re-seed after the second baseline: here the first baseline leaves a
# file (the second call re-seeds), the third call is the fresh seed, and the
# fourth clears what the baseline in the order left.
rm -f "$TMP/seed.n"
FX_SEEDFAIL=4 fx_run "$TMP/run-seedfail.sh" "$CONF_LEFTORD" "$FXS" "$TMP/wit-sf3" --jobs 1 --controls 0 --stop-at-kill
check "a re-seed that fails after the baseline in the run's order is on the record" "1" \
  "$(grep -c "^NOTE|reseed-failed|fixture-lib.sh|.*after the baseline in the run's order" <<< "$FX_OUT")"
[[ "$FX_RC" != 0 ]] && grep -q 'RESEED FAILED' <<< "$FX_ERR" \
  && pass "  … and fails the run, named on stderr" \
  || fail "  … the run did not fail for it (rc=$FX_RC) — stderr: $(tail -3 <<< "$FX_ERR" | tr '\n' ' ')"
unset FX_SEEDN FX_SEEDFAIL

# ── 13. The REAL targets.conf is what an unfiltered run would read ────────────
# No mutants are run here: --target with a name no active row carries must fail
# before any oracle does, against the real map.
out="$(bash "$RUN" --target no-such-target-file.sh 2>&1)"; rc=$?
check "--target with no matching active row is refused (exit 2)" "2" "$rc"
grep -q 'matches no active row' <<< "$out" \
  && pass "  … naming the filter that matched nothing" \
  || fail "  … naming the filter that matched nothing: $out"
# --exclude-target matches a target in a subdirectory by its basename, as
# --target does, and --list-targets runs nothing.
out="$(bash "$RUN" --list-targets --exclude-target postgres.sh 2>/dev/null)"; rc=$?
check "--list-targets exits 0" "0" "$rc"
check "  … and --exclude-target postgres.sh drops services.d/postgres.sh" "0" "$(grep -c '^services.d/postgres.sh$' <<< "$out")"
check "  … keeping its neighbour services.d/redis.sh" "1" "$(grep -c '^services.d/redis.sh$' <<< "$out")"
# Given twice, each name is left out (CI's rest-K shards leave out every
# target with a shard of its own), and each must match an active row.
out="$(bash "$RUN" --list-targets --exclude-target postgres.sh --exclude-target redis.sh 2>/dev/null)"; rc=$?
check "--exclude-target given twice leaves out both (exit 0)" "0:0:0:1" \
  "$rc:$(grep -c '^services.d/postgres.sh$' <<< "$out"):$(grep -c '^services.d/redis.sh$' <<< "$out"):$(grep -c '^version.sh$' <<< "$out")"
out="$(bash "$RUN" --list-targets --exclude-target postgres.sh --exclude-target nosuch.sh 2>&1)"; rc=$?
check "  … and a second name that matches no active row is refused (exit 2)" "2" "$rc"
grep -q 'exclude-target nosuch.sh matches no active row' <<< "$out" \
  && pass "  … naming that one" || fail "  … naming that one: $out"
n_active="$(bash "$TESTS_DIR/falsify/derive-targets.sh" --rows "$TESTS_DIR/falsify/targets.conf" \
            | awk -F'|' '$1 == "ACTIVE" && $4 == "EXECUTED-WHOLE"' | grep -c .)"
if [[ "$n_active" -ge 1 ]]; then
  pass "the real map still has $n_active active EXECUTED-WHOLE target(s) for the tier to run"
else
  fail "the real map still has active EXECUTED-WHOLE targets — the tier would mutate nothing"
fi

# ── 14. A COLLAPSED ORACLE IS UNPROVEN, NEVER KILLED ─────────────────────────
# The oracle reports that it could not set ITSELF up. Everything it printed
# afterwards — including a real FAIL: line and a non-zero exit, both present in
# this fixture — is evidence about the machine, not about the mutation. Scoring
# that as a kill is how a real GAP goes invisible: the mutant leaves the
# survivor set, check-ledger.sh stops demanding an entry, and the hole is
# reported as covered. Measured in the field before it was fixed (backlog F31).
#
# Demonstrated failing by deleting the falsify_has_scaffold_failure branch from
# falsify_verdict: the verdict becomes KILLED and both assertions below fire.
fx_run "$RUN" "$CONF_SCAFFOLD" "$FX" "$TMP/wit-scaffold"
check "a collapsed oracle is UNPROVEN, not KILLED" \
  "UNPROVEN" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
fx_sig="$(fx_signal "$FX_OUT" "$KILLABLE")"
case "$fx_sig" in
  *scaffold*) pass "  … and the signal names the scaffold ($fx_sig)" ;;
  *)          fail "  … and the signal names the scaffold (got '$fx_sig')" ;;
esac

# THE OTHER HALF, in the driver rather than the tier: a human running the suite
# must be told the workspace collapsed, not handed "FAIL (exit 1)" over the top
# of it. That is what sent this investigation after a defect in the code under
# test for two days. The driver under test is the REAL tests/run-all.sh, copied
# into the fixture above.
#
# Demonstrated failing by removing the SCAFFOLD-FAILED branch from run-all.sh:
# the line becomes "FAIL  (exit 1)" and the marker is never surfaced, because
# the branch below it greps only for FAIL:/ERROR lines.
drv="$( cd "$FX" && bash tests/run-all.sh fx-collapse 2>&1 )"
grep -q 'could not set itself up' <<< "$drv" \
  && pass "the driver names a collapsed workspace as such" \
  || fail "the driver names a collapsed workspace as such (got: $(grep -E '^ +FAIL' <<< "$drv" | head -1))"
grep -q 'SCAFFOLD-FAILED: mktemp -d' <<< "$drv" \
  && pass "  … and surfaces the marker line itself" \
  || fail "  … and surfaces the marker line itself"

# ── 14b. AN ORACLE KILLED BY A SIGNAL IS UNPROVEN, NEVER KILLED ──────────────
# The third channel through which "the oracle never observed anything" was
# being scored as "the oracle observed the mutation": the process was SHOT.
# `wait` reports 128+N and falsify_exit_kills read that as simply non-zero, so
# the mutant left the survivor set, check-ledger.sh stopped demanding an entry,
# and the hole was reported as covered — the same inversion as the timeout
# (case 11) and the collapsed workspace (case 14), which is why it belongs
# beside them.
#
# NOT hypothetical: the tier runs $(nproc) workers each running a whole
# run-all.sh, and the container this was found in reports `oom_kill 7` against
# an 8 GiB `memory.max`. The kernel picks a worker's driver and SIGKILLs it.
#
# The PREMISE first, by effect rather than by reading the source: 128 is only a
# sound boundary because the real driver never returns a failure COUNT. Run it
# all three reachable ways and record what it actually returns.
( cd "$FX" && bash tests/run-all.sh fx-a >/dev/null 2>&1 ); drv_pass=$?
( cd "$FX" && bash tests/run-all.sh fx-collapse >/dev/null 2>&1 ); drv_fail=$?
( cd "$FX" && bash tests/run-all.sh fx-silent >/dev/null 2>&1 ); drv_silent=$?
( cd "$FX" && bash tests/run-all.sh no-such-test-zzz >/dev/null 2>&1 ); drv_none=$?
check "premise: the driver returns 0 when everything passes" "0" "$drv_pass"
check "premise: the driver returns 1 for a failing test, not a failure count" "1" "$drv_fail"
check "premise: the driver returns 1 for a test that asserted nothing" "1" "$drv_silent"
check "premise: the driver returns 2 when its filter selects nothing" "2" "$drv_none"

fx_run "$RUN" "$CONF_SIGNAL" "$FX" "$TMP/wit-signal" --jobs 1
check "an oracle killed by a signal is UNPROVEN, not KILLED" \
  "UNPROVEN" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
fx_sig="$(fx_signal "$FX_OUT" "$KILLABLE")"
case "$fx_sig" in
  *signal*) pass "  … and the signal field says so ($fx_sig)" ;;
  *)        fail "  … and the signal field says so (got '$fx_sig')" ;;
esac
# `exit` would be the OLD, wrong reading of 137 — name it, so a regression that
# reinstates it cannot hide behind a signal field that merely contains
# something.
case "$fx_sig" in
  *exit*) fail "  … and does NOT claim the driver exited non-zero of its own accord (got '$fx_sig')" ;;
  *)      pass "  … and does not claim the driver exited non-zero of its own accord" ;;
esac
# A signal death is not a timeout either, and conflating them would send a
# reader to raise --timeout for a memory problem.
case "$fx_sig" in
  *timeout*) fail "  … and is not reported as a timeout (got '$fx_sig')" ;;
  *)         pass "  … and is not reported as a timeout" ;;
esac
# And the runner says so where a human will see it, with the lever named. A
# verdict a reader cannot act on sends them classifying an environment failure
# as an assertion gap in the ledger.
grep -q 'ORACLE KILLED BY A SIGNAL (UNPROVEN' <<< "$FX_ERR" \
  && pass "  … and the runner warns on stderr, naming --jobs and the memory cap" \
  || fail "  … and the runner warns on stderr, naming --jobs and the memory cap (stderr: $FX_ERR)"

# ── 14c. --jobs auto READS THE CGROUP QUOTA, WHICH nproc DOES NOT ────────────
# `nproc` reads the affinity MASK. `docker run --cpus=N` — how this repo's own
# sandbox.sh starts every container, defaulting to 1.0 — sets a CFS QUOTA and
# leaves the mask alone, so nproc over-reports inside one and `--jobs $(nproc)`
# oversubscribes. That lands on the per-mutant clock --timeout is measured
# against, and a mutant that trips it is scored UNPROVEN — which is not owed a
# ledger entry, so a mutant that WAS killed leaves the measured set in silence.
#
# Driven against PLANTED cgroup files rather than this machine's: a test that
# only asserted "the budget equals what this host happens to have" would pass
# identically on a host with no quota at all, which is most of them.
cg() {   # <name> <layout> <content…> → a FALSIFY_CGROUP root
  local root="$TMP/cg-$1"; rm -rf "$root"; mkdir -p "$root"
  case "$2" in
    v2) printf '%s\n' "$3" > "$root/cpu.max" ;;
    v1) mkdir -p "$root/cpu"
        printf '%s\n' "$3" > "$root/cpu/cpu.cfs_quota_us"
        printf '%s\n' "$4" > "$root/cpu/cpu.cfs_period_us" ;;
    none) : ;;
  esac
  printf '%s' "$root"
}
# Split deliberately: what was READ from the file is a machine-independent
# fact, while the budget depends on the machine. Asserting "quota 3 -> budget 3"
# hard-codes a host with at least 3 CPUs — which is how this block first shipped,
# and a 2-CPU CI runner caught it. And a helper that recomputed min(quota, host)
# to build the expectation would just be the implementation written twice,
# agreeing with itself however wrong it was.
quota_of() {   # <cgroup root> → what fr_quota_cpus reads, or "" for no quota
  ( set +u; export FALSIFY_CGROUP="$1"
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    fr_quota_cpus )
}
budget_of() {  # <cgroup root> → the worker count run.sh would use
  ( set +u; export FALSIFY_CGROUP="$1"
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    fr_cpu_budget )
}
host_cpus="$( ( set +u
                # shellcheck source=/dev/null
                source "$RUN" >/dev/null 2>&1; fr_host_cpus ) )"
[[ "$host_cpus" =~ ^[1-9][0-9]*$ ]] \
  && pass "fr_host_cpus reports a positive integer ($host_cpus)" \
  || fail "fr_host_cpus reported '$host_cpus'"

# What each layout is READ as — the same answer on every machine.
# ── a partial `cp -a` must not nest the tree ─────────────────────────────────
# `cp -R src dst` means "copy src TO dst" when dst is absent and "copy src INSIDE
# dst" when it exists. So a `cp -a` that creates the destination and THEN fails
# turns the fallback into a nested tree: part of the files at the top level, the
# rest under dst/<basename>/, and whatever cp -a never reached missing entirely.
#
# macOS's cp -a returns non-zero when it cannot copy extended attributes, having
# already copied contents, and a 2026-08-27 host run produced exactly that — three
# oracles red on scratch trees, each reported as a defect in the code it tests,
# the loudest being `no *.yml files found under .../w0/.github/workflows`.
#
# Driven through the REAL fr_seed_slot with a `cp` that copies part of the tree
# and exits 1, because the bug lives in the recovery path and a reimplementation
# here would just be the same mistake written twice.
seed_cache="$TMP/seedsrc"; mkdir -p "$seed_cache/.github/workflows" "$seed_cache/a"
printf 'x\n' > "$seed_cache/a/file1"
printf 'y\n' > "$seed_cache/.github/workflows/nightly.yml"
seed_fakebin="$TMP/seedbin"; mkdir -p "$seed_fakebin"
cat > "$seed_fakebin/cp" <<'FAKECP'
#!/usr/bin/env bash
# -a: copy only part of the tree, then fail — the shape a macOS xattr error takes.
if [ "$1" = "-a" ]; then
  mkdir -p "$3/a"; command cp "$2/a/file1" "$3/a/" 2>/dev/null; exit 1
fi
exec /bin/cp "$@"
FAKECP
chmod +x "$seed_fakebin/cp"
seed_out="$( set +u
  export PATH="$seed_fakebin:$PATH"
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  FR_WORK="$TMP/seedwork"
  FR_OUT="$TMP/seedout"
  # ONE assignment under the directive, on its own line. A `disable` applies to
  # the NEXT COMMAND, so above `A=1; B=2; C=3` it covers A only — which is why
  # the two directives at the top of this file each sit over a single assignment.
  # shellcheck disable=SC2034  # read by fr_seed_slot, sourced from $RUN above
  FR_CACHE="$seed_cache"
  mkdir -p "$FR_WORK" "$FR_OUT"
  fr_seed_slot 0 >/dev/null 2>&1
  # Byte order, as the expected string is written: under en_US.UTF-8 a bare
  # sort puts a/file1 before .github/ (TST-1).
  find "$FR_WORK/w0" -type f 2>/dev/null | sed "s|^$FR_WORK/w0/||" | LC_ALL=C sort | tr '\n' ' ' )"
check "a partial cp -a does not nest the seeded tree" \
  ".github/workflows/nightly.yml a/file1 " "$seed_out"

# ── a seeded tree that is NOT the repo, caught at the seed ────────────────────
# The nesting fix above recovers when `cp -a` FAILS. It does nothing when a copy
# exits 0 having produced an incomplete tree, and that is the case that reached a
# 2026-08-27 host run: two oracles red on the PRISTINE tree, both targets skipped
# with every one of their mutants, and the report naming the code the oracles
# test. The tier had the evidence and discarded it — fr_seed_slot recorded the
# damaged tree's `git status` as the REFERENCE fingerprint, so the damage became
# the baseline; and the only post-seed guard asked whether the directory EXISTS,
# which a partial copy always satisfies.
#
# Driven through the REAL fr_seed_slot against a REAL git tree, because the check
# is a git-status comparison and a fixture without git could not exercise it.
sf_repo="$TMP/seedfid"; mkdir -p "$sf_repo/.github/workflows" "$sf_repo/sub"
printf 'a\n' > "$sf_repo/.github/workflows/nightly.yml"
printf 'b\n' > "$sf_repo/sub/keep.txt"
printf '#!/bin/sh\ntrue\n' > "$sf_repo/exec.sh"; chmod 755 "$sf_repo/exec.sh"
( cd "$sf_repo" && git init -q -b main . >/dev/null 2>&1 || git init -q . >/dev/null 2>&1
  git add -A && git -c user.email=t@example -c user.name=t commit -qm fixture ) >/dev/null 2>&1
if ( cd "$sf_repo" && git rev-parse HEAD >/dev/null 2>&1 ); then
  pass "scaffold: seed-fidelity fixture repo built"
else
  fail "scaffold: seed-fidelity fixture repo built — the assertions below would be vacuous"
fi

# A cp that copies everything and then removes the workflows, exiting 0: the
# damage without the failure, which is what the exit-code guard cannot see.
sf_bin="$TMP/seedfidbin"; mkdir -p "$sf_bin"
cat > "$sf_bin/cp" <<'SFCP'
#!/usr/bin/env bash
if [ "$1" = "-a" ] && [ -d "$2/.github" ]; then
  /bin/cp -a "$2" "$3"; rm -f "$3"/.github/workflows/*.yml; exit 0
fi
exec /bin/cp "$@"
SFCP
chmod +x "$sf_bin/cp"

sf_run() {   # <PATH-prefix or ""> → "<rc>|<stderr>"
  ( set +u
    [[ -n "$1" ]] && export PATH="$1:$PATH"
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    FR_WORK="$TMP/sfwork.$2"; FR_OUT="$TMP/sfout.$2"
    # shellcheck disable=SC2034  # read by fr_seed_slot, sourced from $RUN above
    FR_CACHE="$TMP/sfcache.$2"
    mkdir -p "$FR_WORK" "$FR_OUT"
    falsify_seed_tree "$sf_repo" "$FR_CACHE" >/dev/null 2>&1 || { printf 'seed-failed|'; exit 0; }
    err="$(fr_seed_slot 0 2>&1 >/dev/null)"; rc=$?
    printf '%s|%s' "$rc" "$(printf '%s' "$err" | tr '\n' ' ')" )
}

sf_clean="$(sf_run "" clean)"
check "an undamaged seed is accepted" "0|" "$sf_clean"

sf_damaged="$(sf_run "$sf_bin" dmg)"
case "$sf_damaged" in
  0\|*)  fail "a seed missing tracked files is REJECTED — accepted it silently (the shape that cost a host run)" ;;
  seed*) fail "a seed missing tracked files is REJECTED — the cache seed itself failed, so nothing was exercised" ;;
  *)     pass "a seed missing tracked files is REJECTED" ;;
esac
case "$sf_damaged" in
  *nightly.yml*) pass "  … and the message NAMES the file that went missing" ;;
  *) fail "  … and the message NAMES the file that went missing — got: $sf_damaged" ;;
esac

# Mode drift, repaired rather than merely detected. `cp -Pp` does not always
# preserve modes (measured on a virtiofs mount: the one 0600 file in this repo
# arrives 0755), and tests/test-verify-lint-scope.sh asserts an EMPTY porcelain,
# so an unrepaired exec bit reddens an oracle on its own.
sf_md="$TMP/sfmode"; mkdir -p "$sf_md"
cp -R "$sf_repo/." "$sf_md/" >/dev/null 2>&1
chmod 644 "$sf_md/exec.sh"
sf_mode_before="$( cd "$sf_md" && git status --porcelain -uno | tr -d ' \n' )"
sf_mode_after="$( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  _fr_match_modes "$sf_repo" "$sf_md" >/dev/null 2>&1
  cd "$sf_md" && git status --porcelain -uno | tr -d ' \n' )"
if [[ -n "$sf_mode_before" ]]; then
  pass "scaffold: a stripped exec bit does read as drift ($sf_mode_before)"
else
  fail "scaffold: a stripped exec bit does read as drift — the repair below would be vacuous"
fi
check "mode drift is repaired, not just detected" "" "$sf_mode_after"

# ── the fork-cost cap, exercised ON LINUX ────────────────────────────────────
# A platform conditional whose macOS branch nothing runs is the untested claim
# this repo keeps purging — and it is not hypothetical here: the first version of
# this cap lived in verify-on-host.sh, made the DEFAULT platform-dependent, and
# broke test-verify-exit-code.sh on macOS ONLY, where no CI job could see it.
#
# `uname` is faked rather than the platform sniffed, so both branches run on
# every machine. The cap must also be INERT off Darwin: a narrowing probe that
# fires everywhere would silently serialise Linux CI.
# BOTH BRANCHES ARE FAKED, and the off-Darwin one is the whole reason. Faking
# only Darwin leaves the negative arm reading the REAL machine, so
# "the cap is empty off Darwin" is an assertion about the host rather than about
# the code -- green on the Linux that happens to run CI, red on every Mac. That
# is this repo's most-repeated defect (the symlinked-TMPDIR class), and it cost
# this very block: a 2026-08-28 host run failed here with `expected '', got '1'`
# on a machine where the claim was never in question.
fake_uname() {   # <dir> <kernel name> -> a uname on PATH reporting that kernel
  mkdir -p "$1"
  printf '#!/usr/bin/env bash\n[ "$1" = "-s" ] && { echo %s; exit 0; }\nexec /usr/bin/uname "$@"\n' \
    "$2" > "$1/uname"
  chmod +x "$1/uname"
}
fake_uname_dir="$TMP/fake-uname"          ; fake_uname "$fake_uname_dir" Darwin
fake_uname_linux="$TMP/fake-uname-linux"  ; fake_uname "$fake_uname_linux" Linux
cap_under() {  # <PATH-prefix> → what fr_fork_cost_cap returns there
  ( set +u; export PATH="$1:$PATH"
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    fr_fork_cost_cap )
}
# Each fake's own premise, checked before anything is concluded from it.
check "scaffold: the fake uname reports Darwin" "Darwin" "$(PATH="$fake_uname_dir:$PATH" uname -s)"
check "scaffold: the other fake uname reports Linux" "Linux" "$(PATH="$fake_uname_linux:$PATH" uname -s)"
check "the fork-cost cap is 4 on Darwin" "4" "$(cap_under "$fake_uname_dir")"
check "the fork-cost cap is EMPTY off Darwin, so it narrows nothing" "" "$(cap_under "$fake_uname_linux")"
# How it reaches the budget is checked with the core mix below, where the
# machine's counts are stubbed too: a cap of 4 binds only on a machine with
# more, so reading the real one here would assert the host.

check "cgroup v2: a 2-CPU quota is read as 2" "2" "$(quota_of "$(cg v2quota v2 '200000 100000')")"
check "cgroup v2: a fractional quota floors to 1, not to 0" "1" "$(quota_of "$(cg v2half v2 '50000 100000')")"
check "cgroup v2: \`max\` is NO quota" "" "$(quota_of "$(cg v2max v2 'max 100000')")"
check "cgroup v1: quota/period is read the same way" "3" "$(quota_of "$(cg v1quota v1 '300000' '100000')")"
check "cgroup v1: -1 is unlimited, not a quota of zero" "" "$(quota_of "$(cg v1unl v1 '-1' '100000')")"
check "no cgroup files at all: no quota is INVENTED" "" "$(quota_of "$(cg nocg none)")"
check "an unparseable quota is treated as no quota, never as a limit" "" "$(quota_of "$(cg junk v2 'banana 100000')")"

# And what it becomes. A quota of 1 binds on ANY machine, so this pins the
# capping without assuming anything about the host; the other two pin the
# directions that must NOT cap.
check "a 1-CPU quota caps the budget at 1, on any machine" "1" "$(budget_of "$(cg v2one v2 '100000 100000')")"
# NEITHER OF THESE IS `== fr_host_cpus` ANY MORE, and the reason is a regression
# this pair caught the hard way. F59 capped the budget at the PERFORMANCE-core
# count on a machine whose cores are not all equal, so on Apple Silicon the OS
# reports 18 and the budget is 6 — and both assertions went red there while
# staying green on Linux, which has no performance levels. Verified on Linux
# only, the change looked clean; it had in fact been red on main in both repos.
#
# Worse than a stale number: the second assertion is about QUOTA handling, and
# once it fails on the baseline it can no longer be evaluated for the property
# it was written to check. A stale expectation had disabled a distinct guard.
#
# So the topology belongs where it can be FIXED rather than read — §17 stubs
# sysctl and asserts the P-core cap on numbers that are the same everywhere.
# What these two are for, and what is machine-independent, is the quota.
unquota_budget="$(budget_of "$(cg v2max v2 'max 100000')")"
if [[ "$unquota_budget" =~ ^[1-9][0-9]*$ ]] && (( unquota_budget <= host_cpus )); then
  pass "no quota: the budget is a real worker count, never above what the OS reports ($unquota_budget of $host_cpus)"
else
  fail "no quota: the budget is a real worker count, never above what the OS reports (got '$unquota_budget', OS reports $host_cpus)"
fi
# The property, stated as one: a quota bigger than the machine must change
# NOTHING. Comparing the two budgets rather than either against a constant keeps
# this true on every machine and still fails an implementation that hands out
# the quota — which would answer 999 here.
check "a quota larger than the machine does not inflate the budget" \
  "$unquota_budget" "$(budget_of "$(cg v2big v2 '99900000 100000')")"

# End to end, with a 1-CPU quota so the expectation holds on any runner: the
# runner resolves it and SAYS BOTH NUMBERS. "jobs=1" alone leaves a reader
# unable to tell a quota from a small machine, and that gap is the finding.
FALSIFY_CGROUP="$(cg v2run v2 '100000 100000')" fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-auto" --jobs auto
grep -qE 'jobs=1\|' <<< "$FX_OUT" \
  && pass "--jobs auto resolves to the quota, and the RUN record carries it" \
  || fail "--jobs auto did not resolve to 1 (RUN record: $(grep -m1 '^RUN|' <<< "$FX_OUT"))"
grep -q "the cgroup quota allows 1" <<< "$FX_ERR" \
  && pass "  … and the note names the quota alongside what the OS reports" \
  || fail "  … and the note names the quota alongside what the OS reports (stderr: $FX_ERR)"

# A quota EQUAL to the machine is still a quota, and the note must say so. This
# is the case a 2-CPU runner produced against a 2-CPU fixture, where the note
# claimed "no cgroup CPU quota in effect" — the opposite of the truth, and
# invisible on any host with more CPUs than the fixture.
FALSIFY_CGROUP="$(cg v2eq v2 "$((host_cpus * 100000)) 100000")" fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-eq" --jobs auto
grep -q "the cgroup quota allows $host_cpus" <<< "$FX_ERR" \
  && pass "a quota equal to the machine is still reported as a quota" \
  || fail "a quota equal to the machine was reported as no quota at all (stderr: $FX_ERR)"

# ── 14d. --max-unproven-pct BOUNDS HOW MUCH A RUN MAY LEAVE UNMEASURED ────────
# An UNPROVEN mutant is deliberately NOT owed a ledger entry (backlog F27: the
# timeout is machine state, and a ratchet that cannot be satisfied everywhere at
# once is not a ratchet). The price is that an unbounded number of mutants can
# drop out of the measured set with nothing failing — a run reporting 210 killed
# where the reference reports 223 scores exactly as green. Measured, on two
# machines running the same commit on the same day.
#
# The slow fixture puts its one mutant at 100% unproven, so the boundary is
# exact rather than approximate.
#
# THE CLOCK IS 5s, NOT 1s, AND THE ONE SECOND WAS A FLAKE THIS SUITE SHIPPED.
# The mutant `sleep 300`s, so every value from about 2 to 250 trips it equally
# -- the clock is not what makes this case work. What one second DID do was
# leave the BASELINE no headroom: it is sub-second unloaded, and on a loaded
# macOS host (load 5.5, a full verify-on-host.sh plus a second agent) it went
# over, which times out the baseline, skips the target, and fails the run for a
# reason having nothing to do with the budget under test. Measured 2026-08-29:
# `control: a run AT the budget passes` reported rc=1 in Phase 5 on this host
# while the SAME assertion passed 205/205 in the bash-floor container minutes
# later, on the same commit. Five seconds is 5x the headroom for a fixture that
# needs none of it, and still 60x below the sleep it has to catch.
fx_run "$RUN" "$CONF_SLOW" "$FX" "$TMP/wit-unp1" --jobs 1 --timeout 5 --max-unproven-pct 50
[[ "$FX_RC" -ne 0 ]] \
  && pass "a run over the unproven budget FAILS, however green its verdicts look" \
  || fail "a run at 100% unproven passed a --max-unproven-pct 50 budget (rc=$FX_RC)"
grep -q 'over the --max-unproven-pct 50 budget' <<< "$FX_ERR" \
  && pass "  … and the error names the budget it broke" \
  || fail "  … and the error names the budget it broke (stderr: $FX_ERR)"
grep -q 'measured materially less than it appears to' <<< "$FX_ERR" \
  && pass "  … and says what that MEANS, not just that a number was exceeded" \
  || fail "  … and says what that means (stderr: $FX_ERR)"
# The control, and it matters: without it every assertion above is satisfied by
# a runner that fails on --max-unproven-pct unconditionally.
fx_run "$RUN" "$CONF_SLOW" "$FX" "$TMP/wit-unp2" --jobs 1 --timeout 5 --max-unproven-pct 100
check "control: a run AT the budget passes (100% against a budget of 100)" "0" "$FX_RC"
# And absent, the option changes nothing — this is opt-in because a developer
# host legitimately times out.
# --timeout 5, like the other CONF_SLOW sites. A 1s clock also times out the
# BASELINE, which skips the target and fails the run — the exposure the comment
# on those sites already describes. Four of the five were raised; this one was
# missed, and it asserts rc 0.
fx_run "$RUN" "$CONF_SLOW" "$FX" "$TMP/wit-unp3" --jobs 1 --timeout 5
check "control: with no budget given, an unproven run still exits 0" "0" "$FX_RC"
fx_run "$RUN" "$CONF_SLOW" "$FX" "$TMP/wit-unp4" --jobs 1 --timeout 5 --max-unproven-pct banana
check "a non-numeric budget is refused (exit 2), not silently ignored" "2" "$FX_RC"

# ── 14e. A CONTROL RUN CATCHES AN ORACLE THAT GOES RED PARTWAY THROUGH ───────
# `run.sh` runs each target's oracle on the pristine tree and requires PASS —
# ONCE, at the start, with no workers running. That establishes the oracle is
# green on a QUIET machine, which is not the condition the mutants are measured
# under, and the tier itself is what loads the machine (backlog F30, F32).
#
# The failure that matters is not a slow oracle — F12 closed that — but a
# FAILING-because-loaded one. Measured 2026-08-17: a contaminated oracle failed
# with signal `exit+failline` in 2.5 seconds, no timeout involved. The obvious
# remedy, "re-verify any kill that also timed out", would have missed it
# completely.
#
# A false KILL is worse than a missed one: the mutant never reaches the survivor
# set, check-ledger.sh never demands an entry, and the gap becomes INVISIBLE.
#
# THE FIXTURE reproduces the shape deterministically instead of racing for it.
# test-fx-flaky.sh counts its own invocations in a file outside every worker
# tree and starts failing from the Nth. At --jobs 1 the order is fixed —
# baseline, m1, m2, control, m3, m4 — so FX_FLAKY_FROM=4 makes the BASELINE
# pass and the CONTROL fail, which is precisely the case the per-target baseline
# cannot see.
CONF_FLAKY="$(conf flaky 'fixture-lib.sh|EXECUTED-WHOLE|test-fx-flaky.sh')"

export FX_FLAKY_COUNT="$TMP/flaky.count"; : > "$FX_FLAKY_COUNT"
export FX_FLAKY_FROM=4
fx_run "$RUN" "$CONF_FLAKY" "$FX" "$TMP/wit-flaky" --jobs 1 --timeout 120 --controls 1
check "an oracle that goes red mid-target is caught by a CONTROL run" "1" \
  "$(grep -c '^CONTROL|FAIL|' <<< "$FX_OUT")"
check "  … and the summary counts it: one control, one failure" "1" \
  "$(grep -c '^CONTROLS|1|1$' <<< "$FX_OUT")"
check "  … and the run FAILS rather than reporting a clean corpus" "1" "$FX_RC"
grep -q 'CONTROL FAILED' <<< "$FX_ERR" \
  && pass "  … naming it at the moment it happened" \
  || fail "  … naming it at the moment it happened: $FX_ERR"
grep -q 'may have been killed by the machine rather than by the damage' <<< "$FX_ERR" \
  && pass "  … and saying what it means for the kill count" \
  || fail "  … and saying what it means for the kill count: $FX_ERR"
# AND WHAT ACTUALLY WENT RED. The first real macOS run to trip a control
# (2026-08-21) reported `exit+failline` on tests/bash-dialect-lint.sh and
# nothing about WHICH assertion failed — the one fact that distinguishes a
# load-sensitive oracle from a defect in it. The oracle's own output lives in a
# per-SLOT log that the next mutant overwrites and the scratch tree takes with
# it, so it has to be carried out on the record stream or it is gone.
check "  … and carrying the oracle's own FAIL: line out with it" "1" \
  "$(grep -c '^NOTE|control-output|.*the machine, not the mutation' <<< "$FX_OUT")"
# AND THE EVIDENCE UNDER IT. `check` prints the assertion name on the FAIL:
# line and the expected/got values INDENTED beneath. Capturing only the FAIL:
# line takes the name and throws away the reason — measured on the first host
# run that produced a diagnosis: five of six lines were bare names.
check "  … together with the indented evidence beneath it" "1" \
  "$(grep -c '^NOTE|control-output|.*expected-vs-got: the evidence' <<< "$FX_OUT")"
grep -q 'control output:.*the machine, not the mutation' <<< "$FX_ERR" \
  && pass "  … on stderr too, beside the error it explains" \
  || fail "  … on stderr too, beside the error it explains: $FX_ERR"
# THE POINT, stated as an assertion. The mutants dispatched AFTER the oracle
# went red are scored KILLED, and without the control the run would have
# reported that as coverage and exited 0.
[[ "$(grep -c '^MUTANT|KILLED|' <<< "$FX_OUT")" -gt 0 ]] \
  && pass "  … while the mutants after it were indeed scored KILLED, which is the harm" \
  || fail "  … while the mutants after it were indeed scored KILLED — the fixture did not reproduce the false-kill shape"

# THE NEGATIVE CONTROL. A healthy oracle must report controls that PASSED, and
# must not fail the run. Without this, a build that failed every control would
# pass every assertion above.
: > "$FX_FLAKY_COUNT"; export FX_FLAKY_FROM=9999
fx_run "$RUN" "$CONF_FLAKY" "$FX" "$TMP/wit-flaky2" --jobs 1 --timeout 120 --controls 1
check "control: a healthy oracle reports its control passing" "1" \
  "$(grep -c '^CONTROLS|1|0$' <<< "$FX_OUT")"
check "  … and the run exits 0" "0" "$FX_RC"
check "  … having emitted no CONTROL|FAIL line" "0" \
  "$(grep -c '^CONTROL|FAIL|' <<< "$FX_OUT")"
unset FX_FLAKY_FROM FX_FLAKY_COUNT

# ── a collapse that ALSO asserted is not "the environment" ────────────────────
# FALSIFY_SIGNAL is built additively, so `failline+scaffold` is an ordinary
# value rather than a contradiction, and a target's oracle field is a SET run as
# one invocation into one log. One member red plus one member collapsed
# therefore produces both markers -- and reading only `scaffold` there retries a
# broken tree FR_BASELINE_ATTEMPTS times and then blames the machine for it.
# The rule is falsify_verdict's own, one channel over: an assertion that WAS
# observed failing still wins.
export FX_SCAF_COUNT="$TMP/scaffail.count"; : > "$FX_SCAF_COUNT"
FALSIFY_BASELINE_ATTEMPTS=3 fx_run "$RUN" "$CONF_SCAFFAIL" "$FX" "$TMP/wit-scaffail" --jobs 1 --controls 1
check "a collapse that ALSO printed FAIL: is NOT retried" "1" "$(cat "$FX_SCAF_COUNT")"
check "  … and is recorded as a red oracle, not as a scaffold skip" "1" \
  "$(grep -c '^SKIPPED|fixture-lib.sh|test-fx-scaffold-and-fail.sh|[0-9]*|baseline-not-green$' <<< "$FX_OUT")"
grep -q 'is not green on the PRISTINE tree' <<< "$FX_ERR" \
  && pass "  … sending the reader at the oracle, which is where the FAIL: line points" \
  || fail "  … sending the reader at the oracle: $FX_ERR"
! grep -q 'could not SET ITSELF UP' <<< "$FX_ERR" \
  && pass "  … and never claiming the environment over the top of an assertion" \
  || fail "  … and never claiming the environment over the top of an assertion: $FX_ERR"
unset FX_SCAF_COUNT

# ── a baseline that could not SET ITSELF UP is the environment, not a verdict ──
# `scaffold` is this runner's word for "the oracle never ran", and falsify_verdict
# scores a scaffold-failed MUTANT UNPROVEN for exactly that reason. The baseline
# gate read the same event as "the oracle is not green on the PRISTINE tree" — a
# claim about the oracle's CODE — and retired the whole target on it.
#
# What that cost, measured: a 2026-08-28 macOS host run came back 508 killed /
# 11 survived / 0 unproven with all 30 controls GREEN, and still exited
# non-zero. One `chmod +x` inside test-integration-shim.sh's scaffold returned
# 137 during the ONE baseline invocation that oracle gets, which retired all 29
# mutants of tests/integration/docker-shim.sh — and because the corpus exits
# non-zero, the survivor ratchet Phase 6 exists to pair with it never ran.
# Ninety-seven minutes of measurement discarded by a single transient exec.
export FX_SCAF_COUNT="$TMP/scaf.count"
: > "$FX_SCAF_COUNT"; export FX_SCAF_UNTIL=1
FALSIFY_BASELINE_ATTEMPTS=3 fx_run "$RUN" "$CONF_SCAFFLAKY" "$FX" "$TMP/wit-scaf1" --jobs 1 --controls 1
check "a baseline that collapses ONCE does not retire the target" "0" \
  "$(grep -c '^SKIPPED|' <<< "$FX_OUT")"
check "  … the target is genuinely measured, not merely un-skipped" "1" \
  "$( [[ "$(grep -c '^MUTANT|' <<< "$FX_OUT")" -gt 0 ]] && printf 1 || printf 0 )"
check "  … and the run exits 0" "0" "$FX_RC"
# NAMED EVEN WHEN THE RETRY WORKS. A machine quietly getting worse with nothing
# saying so is the reason this is bounded rather than looped until green.
grep -q 'could not SET ITSELF UP (attempt 1 of 3' <<< "$FX_ERR" \
  && pass "  … while still reporting the collapse it absorbed" \
  || fail "  … while still reporting the collapse it absorbed: $FX_ERR"
grep -q 'the environment, not a verdict' <<< "$FX_ERR" \
  && pass "  … and saying which of the two it is" \
  || fail "  … and saying which of the two it is: $FX_ERR"

# THE RETRY IS BOUNDED, and a persistent collapse still retires the target —
# nothing can be measured through an oracle that cannot start. What changes is
# that it must be PERSISTENT, and that it is then named for what it is.
: > "$FX_SCAF_COUNT"; export FX_SCAF_UNTIL=9999
FALSIFY_BASELINE_ATTEMPTS=3 fx_run "$RUN" "$CONF_SCAFFLAKY" "$FX" "$TMP/wit-scaf2" --jobs 1 --controls 1
check "a baseline that ALWAYS collapses still retires the target" "1" \
  "$(grep -c '^SKIPPED|' <<< "$FX_OUT")"
check "  … and the run FAILS rather than reporting a clean corpus" "1" "$FX_RC"
# THE BOUND, OBSERVED. Without this the loop could be running once, or forever,
# and every other assertion here would read the same.
check "  … having tried exactly FALSIFY_BASELINE_ATTEMPTS times" "3" "$(cat "$FX_SCAF_COUNT")"
# A DIFFERENT REASON IN THE RECORD, because stderr is what a summary reader
# filters out and the record is then the only place the two can be told apart.
check "  … recording it as a SCAFFOLD skip, not as a red oracle" "1" \
  "$(grep -c '^SKIPPED|fixture-lib.sh|test-fx-scafflaky.sh|[0-9]*|baseline-scaffold$' <<< "$FX_OUT")"
grep -q 'could not SET ITSELF UP on the PRISTINE tree' <<< "$FX_ERR" \
  && pass "  … and sending the reader at the machine rather than at the oracle" \
  || fail "  … and sending the reader at the machine rather than at the oracle: $FX_ERR"
unset FX_SCAF_UNTIL FX_SCAF_COUNT

# THE NEGATIVE CONTROL, and the one that keeps the retry SCOPED. An oracle that
# goes red with a FAIL: line IS a statement about the code, and re-running it
# would only spend the clock before reaching the same conclusion. The counter is
# the assertion: one invocation, not three.
export FX_FLAKY_COUNT="$TMP/flaky.count"; : > "$FX_FLAKY_COUNT"; export FX_FLAKY_FROM=1
FALSIFY_BASELINE_ATTEMPTS=3 fx_run "$RUN" "$CONF_FLAKY" "$FX" "$TMP/wit-scaf3" --jobs 1 --controls 1
check "a baseline that goes RED is taken at its word on the first attempt" "1" \
  "$(cat "$FX_FLAKY_COUNT")"
check "  … and its target is retired as before" "1" \
  "$(grep -c '^SKIPPED|fixture-lib.sh|test-fx-flaky.sh|[0-9]*|baseline-not-green$' <<< "$FX_OUT")"
grep -q 'is not green on the PRISTINE tree' <<< "$FX_ERR" \
  && pass "  … still named as a red oracle, not as an environment failure" \
  || fail "  … still named as a red oracle, not as an environment failure: $FX_ERR"
unset FX_FLAKY_FROM FX_FLAKY_COUNT

# --controls 0 disables them, and SAYS SO with a zero total rather than by
# omitting the record — "no controls ran" and "controls ran and passed" are
# different claims and must not read the same.
fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-noctl" --jobs 1 --controls 0
check "--controls 0 runs none, and still emits the record" "1" \
  "$(grep -c '^CONTROLS|0|0$' <<< "$FX_OUT")"
fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-badctl" --jobs 1 --controls banana
check "a non-numeric --controls is refused (exit 2)" "2" "$FX_RC"
grep -q 'must be a non-negative integer' <<< "$FX_ERR" \
  && pass "  … saying what it expected" \
  || fail "  … saying what it expected: $FX_ERR"

# ── 15. AN ORACLE FIELD NAMING SEVERAL TESTS RUNS ALL OF THEM ────────────────
# The row's oracle field is a SET, and a runner that honoured only the first
# name would report every mutant the later members catch as a SURVIVOR. That is
# not hypothetical: it is what the tier did before the set existed, and eight
# real kills of tests/lib-verify-repo.sh sat in the survivor ledger because of
# it. So the claim is proved by DIFFERENCE, on one unchanged fixture repo:
#
#   run 1  test-fx-blind.sh              → the fx_bigger mutant SURVIVES
#   run 2  test-fx-blind.sh,test-fx-a.sh → the same mutant is KILLED
#
# The first run is the control that makes the second mean something: without it
# a runner that silently ignored the field entirely and always ran the whole
# fixture suite would also pass. And the two runs disagree on ONE input only —
# the second name in the field.
fx_run "$RUN" "$CONF_BLIND" "$FX" "$TMP/wit-blind"
check "control: the blind oracle does not notice the fx_bigger mutant" \
  "SURVIVED" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
check "control: the blind oracle DOES notice the fx_never_called mutant" \
  "KILLED" "$(fx_verdict "$FX_OUT" "$SURVIVOR")"

fx_run "$RUN" "$CONF_SET" "$FX" "$TMP/wit-set"
check "a second oracle in the field kills what the first is blind to" \
  "KILLED" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
# Both members ran, not just the last: each of these two mutants is invisible to
# one member and fatal to the other, so only a run that invoked BOTH kills both.
check "  … and the first oracle still kills what the second is blind to" \
  "KILLED" "$(fx_verdict "$FX_OUT" "$SURVIVOR")"
# The record carries the whole set, so a ledger reader can see which tests were
# asked. A runner that split the field and reported only one name would leave
# the ledger blaming an oracle that never had the chance to notice.
check "the MUTANT record reports the oracle field verbatim" \
  "test-fx-blind.sh,test-fx-a.sh" "$(fx_field "$FX_OUT" "$KILLABLE" 4)"
# And which member made each kill: the record's oracle field names the set, so
# only the note can say. run-all.sh runs test-fx-a.sh first, and the kill
# test-fx-blind.sh makes after it is not put down to the header that came first.
check "each kill's note names the member that made it" "test-fx-a.sh test-fx-blind.sh" \
  "$(for m in "$KILLABLE" "$SURVIVOR"; do
       grep -F "NOTE|failline|$(fx_ident "$FX_OUT" "$m")|" <<< "$FX_OUT" \
         | sed -nE 's/^NOTE\|failline\|[^|]*\|L[0-9]+ seq [0-9]+ by ([^:]+): .*/\1/p'
     done | tr '\n' ' ' | sed 's/ $//')"
# And the baseline is the SET's baseline: run.sh refuses a target whose oracle
# is not green on the pristine tree, so a second member that was red there must
# stop the target rather than be quietly dropped.
check "the BASELINE record names the whole set too" \
  "1" "$(grep -c '^BASELINE|fixture-lib.sh|test-fx-blind.sh,test-fx-a.sh|PASS|' <<< "$FX_OUT")"

# ── A KILL WITH NO ASSERTION ATTACHED IS COUNTED, NAMED, AND BOUNDABLE ────────
# The tier has recorded which channel produced every kill since it was written,
# and nothing consumed it — which is why three separate false-kill mechanisms
# each had to be found by hand, on one mutant, by somebody looking closely
# (F35 a signal death, F30 a load-induced kill, F43 an errexit abort). The
# verdict stays KILLED, deliberately: the oracle DID distinguish the mutant, and
# demoting it would be a second guess dressed as a measurement. What changes is
# that the run now says how much of its coverage arrived this way.
fx_run "$RUN" "$CONF_ASSERTLESS" "$FX" "$TMP/wit-assertless"
check "an oracle that exits non-zero in silence still reports KILLED" \
  "KILLED" "$(fx_verdict "$FX_OUT" "$KILLABLE")"
fx_sig="$(fx_signal "$FX_OUT" "$KILLABLE")"
case "$fx_sig" in
  *failline*) fail "  … and its signal carries no failline (got '$fx_sig' — the fixture printed a FAIL: line, so this case is measuring the wrong thing)" ;;
  *exit*)     pass "  … and its signal is a bare exit, with no failline ($fx_sig)" ;;
  *)          fail "  … and its signal is a bare exit, with no failline (got '$fx_sig')" ;;
esac
# The COUNT, on its own line, emitted whether or not anything asked for a bound.
# The WHOLE line rather than the numerator: `ASSERTLESS|3|3` also pins that the
# denominator is the kill count, so a reader sees three-of-three without doing
# arithmetic the report should have done — and a regression that reported the
# count against the wrong total would still read plausibly if only field 2 were
# checked. All three of this fixture's killable mutants take the silent path;
# the fourth is fx_never_called's, which nothing kills.
check "the run reports how many kills arrived with no assertion, over how many kills" \
  "ASSERTLESS|3|3" "$(grep '^ASSERTLESS|' <<< "$FX_OUT")"
grep -q 'KILLED WITH NO ASSERTION ATTACHED' <<< "$FX_ERR" \
  && pass "  … and names the mutant, so the count is actionable rather than a number" \
  || fail "  … and names the mutant (no 'KILLED WITH NO ASSERTION ATTACHED' line in stderr)"
# Reporting without a bound must not fail the run: a developer host discovering
# this mid-task is not how it should be raised, and the same reasoning is why
# --max-unproven-pct is opt-in.
check "reporting alone does not fail the run" "0" "$FX_RC"

fx_run "$RUN" "$CONF_ASSERTLESS" "$FX" "$TMP/wit-assertless2" --max-assertless 0
[[ "$FX_RC" -ne 0 ]] \
  && pass "--max-assertless 0 fails a run whose kills carry no assertion (rc=$FX_RC)" \
  || fail "--max-assertless 0 fails a run whose kills carry no assertion — got rc 0, so the bound is decorative"
grep -q 'over the --max-assertless' <<< "$FX_ERR" \
  && pass "  … and says which budget was exceeded" \
  || fail "  … and says which budget was exceeded (stderr: $(tail -2 <<< "$FX_ERR"))"

# The bound must be satisfiable by an honest oracle, or it is a tax rather than
# a ratchet: the SAME flag against an oracle that reports its failures properly
# has to pass. Without this the case above would also pass if --max-assertless
# simply failed every run.
fx_run "$RUN" "$CONF_A" "$FX" "$TMP/wit-assertless3" --max-assertless 0
check "--max-assertless 0 passes an oracle that prints its FAIL: lines" "0" "$FX_RC"
check "  … and that run reports zero assertless kills" \
  "0" "$(awk -F'|' '$1 == "ASSERTLESS" { print $2 }' <<< "$FX_OUT")"

# ── §15. the clock scales with the ORACLE SET ─────────────────────────────────
# A target whose oracle names three test files does three times the work per
# mutant, so one global ceiling cannot be right for it and for a single-oracle
# target at once. The ceiling is a hang detector, not a cost estimate (F36), so
# it scales with the set rather than being tuned per target.
#
# Measured on macOS + Colima 2026-08-21 (F28): at the 120s default,
# tests/lib-verify-repo.sh — the only three-oracle target — timed out 42 of 55
# mutants and put two PRISTINE controls over the clock at 132.8s and 156.0s,
# while all eight single-oracle targets recorded zero timeouts in the same run.
eff_timeout() {   # <clock> <oracle-set> → run.sh's own computation, in a subshell
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    # Read by fr_effective_timeout, which shellcheck cannot follow through the
    # non-constant source above.
    # shellcheck disable=SC2034
    FR_TIMEOUT="$1"
    fr_effective_timeout "$2" )
}
check "one oracle gets the plain clock"            "120" "$(eff_timeout 120 'test-a.sh')"
check "three oracles get three times the clock"    "360" "$(eff_timeout 120 'test-a.sh,test-b.sh,test-c.sh')"
check "two oracles get twice the clock"            "600" "$(eff_timeout 300 'test-a.sh,test-b.sh')"
# A degenerate set must never yield 0: a zero clock would make every mutant time
# out instantly and score the whole target UNPROVEN.
check "an empty oracle set still gets one clock, never zero" "120" "$(eff_timeout 120 '')"
check "a trailing comma does not count as an oracle"         "240" "$(eff_timeout 120 'test-a.sh,test-b.sh,')"

# ── §16. the watchdog's clock is WALL TIME, not a count of sleeps ─────────────
# falsify_watch_until is the per-mutant ceiling. Written as `for (( i = 0; i <
# secs; i++ )); do … sleep 1; done` it counts ITERATIONS, and an iteration on a
# loaded machine costs a sleep plus a fork plus whatever the scheduler adds — so
# the ceiling grows with exactly the load the tier itself creates. Measured on
# macOS + Colima at --jobs 8 (2026-08-22): a pristine CONTROL of
# tests/bash-dialect-lint.sh, a single-oracle target on a 120s ceiling, was
# recorded at 132.2s having exited on its own. A clock that reports 120 and
# enforces 132 makes two runs incomparable and every timeout count a property
# of the machine.
#
# Demonstrated WITHOUT a wall-clock margin, deliberately: an assertion that
# measures real elapsed time inside an oracle is the very defect this section
# is about — under load it flips, and in this tier a flipped assertion is a
# false KILL. So the clock and the sleep are both stubbed and the POLL COUNT is
# read instead. It is exact, it is instant, and it cannot be load-sensitive.
watch_polls() {   # <us the fake clock advances per poll> <ceiling seconds> → polls
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    _adv="$1"; _now=0; _polls=0
    # Both assign globals that the sourced run.sh reads; shellcheck cannot
    # follow that through a non-constant source.
    # shellcheck disable=SC2034
    fr_now_us_into() { FR_NOW_US="$_now"; }
    # Shadows the one-second wait, so no real time passes and the only thing
    # that moves the clock is this stub. The fifo is stubbed out with it: this
    # section is about the arithmetic, not the plumbing.
    falsify_tick() { _polls=$(( _polls + 1 )); _now=$(( _now + _adv )); }
    # shellcheck disable=SC2034
    falsify_tick_open() { FR_TICK_FD=""; }
    falsify_tick_close() { :; }
    command sleep 30 & _pid=$!
    falsify_watch_until "$_pid" "$2" >/dev/null 2>&1
    kill -TERM "$_pid" 2>/dev/null
    printf '%s' "$_polls" )
}
# Ten simulated seconds per poll against a 60s ceiling: six polls, not sixty.
# The iteration-counting version returns 60 here — it never reads a clock at
# all — which is the 10%-and-growing overrun measured on the host, in the small.
check "the ceiling is reached in elapsed time, not in sleeps" "6" "$(watch_polls 10000000 60)"
# The other direction, and the one that would silently SHORTEN every ceiling: a
# poll that returns early (a busy `sleep`, a signal) must not spend the budget.
# The iteration-counting version returns 2 here and cuts the oracle at 0.2s.
check "a poll that returns early does not spend the budget" "20" "$(watch_polls 100000 2)"

# ── §17. the watchdog does not FORK to watch, and says how late it noticed ────
# A pristine CONTROL of tests/bash-dialect-lint.sh on a 120s ceiling was recorded
# at 152.6s and 150.0s (host, jobs=18, 2026-08-22) while every other target in
# the same run overshot by 0.2-2.8s. The kill cannot account for it — TERM, one
# second, then SIGKILL, which nothing ignores — so the watchdog noticed late. It
# was paying three forks a second to read a clock bash exposes as a variable,
# on the most fork-heavy target in the corpus.
# The real clock and the real wait, so this measures the plumbing rather than
# the arithmetic §16 covers. Reported as forked/no-fork, not as a count: the
# number of one-second waits inside a two-second ceiling is a race with the
# scheduler, and an assertion that can flip on timing is the defect this whole
# section is about.
watch_forks() {   # <ceiling seconds> <1 = break mkfifo> → forked | no-fork
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    _sleeps=0
    [[ "$2" == "1" ]] && { mkfifo() { return 1; }; }
    # Still really waits — otherwise the fallback would spin against a real
    # clock and prove nothing about being bounded.
    sleep() { _sleeps=$(( _sleeps + 1 )); command sleep "$1"; }
    command sleep 30 & _pid=$!
    falsify_watch_until "$_pid" "$1" >/dev/null 2>&1
    kill -TERM "$_pid" 2>/dev/null
    (( _sleeps > 0 )) && printf 'forked' || printf 'no-fork' )
}
check "the one-second wait forks nothing when a fifo can be opened" "no-fork" "$(watch_forks 2 0)"
# A host that cannot make a fifo still gets a BOUNDED wait rather than a loop
# that spins a core — the fallback is load-bearing, not a formality.
check "a host without mkfifo still falls back to a bounded wait" "forked" "$(watch_forks 2 1)"

# The lateness itself, on a fake clock so the number is exact: polls landing
# every 7 simulated seconds against a 60s ceiling first exceed it at 63s.
watch_late() {   # <us per poll> <ceiling seconds> → FR_WATCH_LATE_MS
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    _adv="$1"; _now=0
    # Both assign globals that the sourced run.sh reads; shellcheck cannot
    # follow that through a non-constant source.
    # shellcheck disable=SC2034
    fr_now_us_into() { FR_NOW_US="$_now"; }
    falsify_tick() { _now=$(( _now + _adv )); }
    # shellcheck disable=SC2034
    falsify_tick_open() { FR_TICK_FD=""; }
    falsify_tick_close() { :; }
    command sleep 30 & _pid=$!
    falsify_watch_until "$_pid" "$2" >/dev/null 2>&1
    kill -TERM "$_pid" 2>/dev/null
    printf '%s' "$FR_WATCH_LATE_MS" )
}
check "a timeout records how late the watchdog noticed" "3000" "$(watch_late 7000000 60)"
# Landing exactly on the deadline is not lateness, and must not be reported as
# 1ms of it: the field has to be able to say "on time" for the split to mean
# anything.
check "a watchdog that fires on the deadline reports no lateness" "0" "$(watch_late 10000000 60)"

# ── §17. `--jobs auto` does not count efficiency cores as equals ──────────────
# hw.ncpu sums both performance levels on Apple Silicon. Measured on the host
# (F59): 18 = 6 performance + 12 efficiency, no SMT, and `auto` took all 18 —
# against oracles that spend over half their wall time creating processes, work
# that collapses on an efficiency core. The pristine control that proves the
# cost went 445.8s red -> 251s green on the same commit and clock at half the
# jobs.
#
# `sysctl` is stubbed rather than read: this assertion has to hold on the Linux
# CI that has no perflevels and on a Mac that does, so the machine underneath
# must not be able to change the answer.
#
# AND SO IS `uname`, for the same reason and one probe further out. Stubbing the
# core counts but not the kernel name leaves fr_fork_cost_cap reading the real
# machine, and its Darwin branch caps the budget (at 1 then, at 4 since
# GAP-32) -- which collapsed every expectation in this section to 1 on a Mac
# while CI stayed green. Measured: a
# 2026-08-28 host run failed all four of the checks below with `got '1'`, none
# of which is about the fork-cost cap at all. This section is about the CORE
# MIX; the cap has its own section above, where both of its branches are faked.
cpu_budget() {   # <hw.ncpu> <hw.perflevel0.logicalcpu, or empty for absent> [<kernel>, default Linux] → workers
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    _ncpu="$1"; _perf="$2"; _kernel="${3:-Linux}"
    uname() { [[ "$1" == "-s" ]] && { printf '%s\n' "$_kernel"; return 0; }; return 1; }
    sysctl() {
      case "${3:-$2}" in
        hw.ncpu) printf '%s\n' "$_ncpu" ;;
        hw.perflevel0.logicalcpu) [[ -n "$_perf" ]] || return 1; printf '%s\n' "$_perf" ;;
        *) return 1 ;;
      esac
    }
    # nproc would be preferred by fr_host_cpus and would read the REAL machine.
    nproc() { printf '%s\n' "$_ncpu"; }
    # No cgroup quota: this section is about the core mix, and FR_CGROUP pointing
    # at a path that cannot exist is how fr_quota_cpus is told so. Read by
    # fr_quota_cpus, which shellcheck cannot follow through the source above.
    # shellcheck disable=SC2034
    FR_CGROUP="$TMP/no-such-cgroup"
    fr_cpu_budget )
}
check "a 6P+12E machine is capped at its performance cores" "6"  "$(cpu_budget 18 6)"
# The other direction, and the one that must not regress: a machine whose cores
# are all equal reports no perflevel at all and keeps every one of them.
check "a uniform machine keeps all of its cores"            "12" "$(cpu_budget 12 '')"
# A perflevel that is not a positive integer is no answer, and must not be read
# as one — the same rule fr_quota_cpus applies to an unparseable quota.
check "an unparseable performance-core count is ignored"    "18" "$(cpu_budget 18 'zero')"
# It NARROWS only. A perflevel larger than the reported count (a machine nobody
# has met yet, or a stub) cannot hand out workers the OS did not report.
check "the performance-core count never widens the budget"  "8"  "$(cpu_budget 8 16)"
# The fork-cost cap, on a Mac's core mix (feature-gaps review GAP-32): four
# workers where the machine has more performance cores, the measured 3.17x of
# 2026-12-05, and never more than it has.
check "on Darwin, 8 performance cores are capped at the fork-cost cap's 4" "4" "$(cpu_budget 18 8 Darwin)"
check "on Darwin, the fork-cost cap never widens a smaller budget"         "2" "$(cpu_budget 18 2 Darwin)"
check "on Darwin, a 2-CPU machine with no performance levels keeps 2"     "2" "$(cpu_budget 2 '' Darwin)"

# ── §18. --help documents every record the runner actually emits ─────────────
# THE OUTPUT FORMAT IS A STATED CONTRACT -- the block is headed "parse THIS, not
# stderr", and check-ledger.sh, verify-on-host.sh and this file all parse those
# records positionally. It had drifted: CONTROL, CONTROLS, SKIPPED and
# UNATTEMPTED were all being emitted and none was listed, because fr_usage cut
# the block at a hardcoded line 60 that the text had grown past -- so --help
# ended mid-sentence and the four sat below the cut, undocumented and unnoticed.
#
# DERIVED FROM THE SOURCE, not from a second list. A hand-maintained list of
# expected record types is a third thing to keep in sync and would have drifted
# exactly as the first two did; this reads what the runner PRINTS and requires
# --help to mention it. A new record type therefore fails here on the commit
# that introduces it.
help_out="$(bash "$RUN" --help 2>&1)"
[[ -n "$help_out" ]] \
  && pass "--help prints something at all" \
  || fail "--help prints something at all"
# The truncation itself, asserted: the block's last line is a whole sentence.
[[ "$help_out" == *"sort downstream if order matters."* ]] \
  && pass "  … and reaches the END of the usage block rather than stopping mid-sentence" \
  || fail "  … and reaches the END of the usage block — got last line: $(tail -1 <<<"$help_out")"
# And it must STOP there: everything below the marker is design rationale, and
# dumping the whole 157-line header would be the opposite failure.
! grep -q 'ISOLATION: THE WORKING TREE IS NEVER MUTATED' <<<"$help_out" \
  && pass "  … and stops at the marker rather than dumping the design notes" \
  || fail "  … and stops at the marker rather than dumping the design notes"
undocumented=""
while IFS= read -r rec; do
  grep -q "^  *${rec}|" <<<"$help_out" || undocumented="${undocumented:+$undocumented }$rec"
done < <(grep -oE "printf '[A-Z]+\|" "$RUN" | sed "s/printf '//; s/|//" | sort -u)
check "every record type the runner emits is documented in --help" "" "$undocumented"

# ── A DIRECT CALLER MUST NOT LEAK THE ORACLE'S TEMP DIRECTORY ────────────────
# falsify_run_oracle roots the oracle's TMPDIR at "$FR_SCRATCH/tmp/$token" so
# whatever the oracle leaves goes when the run does. FR_SCRATCH is set only by
# the RUN function and is declared EMPTY at the top of that file, so for a
# DIRECT caller — a test that sources it to drive one oracle, which this file
# and tests/test-falsify-historical.sh both are — that string was an ABSOLUTE
# "/tmp/$token": it ignored the caller's TMPDIR and nothing removed it.
#
# MEASURED, not reasoned: 11 directories appeared in /tmp per hermetic suite run
# (nine from test-falsify-historical.sh, which passes no label, plus the two
# labelled ones this file's own F53 assertions create), and 513 had accumulated
# in one developer's /tmp over three days. A suite that litters the machine it
# runs on is invisible to every assertion that only reads what the suite PRINTS.
#
# TWO PROPERTIES, AND THEY ARE NOT THE SAME PROPERTY. Removing the fallback
# while leaving the cleanup in place leaves NOTHING BEHIND — the directory is
# created in the shared /tmp namespace and then deleted — so a check that only
# looks at what survives the run reports the escape as fixed when it is not.
# WHERE the oracle's TMPDIR was put is therefore observed FROM INSIDE THE
# ORACLE, which is the only place it is visible while it still exists. That
# placement is the F64 property this rooting exists for: two oracles must not
# share one temp namespace.
cat > "$FX/tests/test-fx-tmpdir.sh" <<'TD'
#!/usr/bin/env bash
set -uo pipefail
# Reports where the harness put this oracle's TMPDIR, so the caller can assert
# the PLACEMENT rather than infer it from what is left behind.
printf 'PASS: tmpdir is %s\n' "${TMPDIR:-<unset>}"
TD
chmod +x "$FX/tests/test-fx-tmpdir.sh"

leak_tmp="$TMP/leakcheck-tmpdir"
mkdir -p "$leak_tmp"
# A label unique to this assertion, so the /tmp check is an exact-name test
# rather than a diff of /tmp, which on a shared machine races with every other
# process on it.
leak_label="leakcheck$$"
rm -rf "/tmp/${leak_label}."* 2>/dev/null || true
rm -f "$TMP/leak.log"
( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  # The empty value IS the precondition under test: run.sh declares FR_SCRATCH
  # empty itself, and a future edit could change that without this line noticing.
  # shellcheck disable=SC2034  # read by falsify_run_oracle in the file sourced above, which shellcheck does not follow
  FR_SCRATCH=""                 # exactly what a direct caller has
  export TMPDIR="$leak_tmp"
  falsify_run_oracle "$FX" "test-fx-tmpdir.sh" "$TMP/leak.log" 30 "$leak_label" ) >/dev/null 2>&1

leak_seen="$(sed -n 's/.*PASS: tmpdir is //p' "$TMP/leak.log" 2>/dev/null | head -1)"
if [[ -z "$leak_seen" ]]; then
  fail "the oracle reported the TMPDIR it was given — it printed nothing, so the two assertions below would be vacuous"
elif [[ "$leak_seen" == "$leak_tmp"/* ]]; then
  pass "a direct falsify_run_oracle call roots the oracle's TMPDIR in the CALLER's TMPDIR"
else
  fail "a direct falsify_run_oracle call roots the oracle's TMPDIR in the CALLER's TMPDIR — it used '$leak_seen', so an empty FR_SCRATCH still makes it an absolute /tmp path shared with every other process"
fi

leak_left="$(find "$leak_tmp" -mindepth 1 -maxdepth 2 2>/dev/null | head -3)"
leak_escaped="$(find /tmp -maxdepth 1 -name "${leak_label}.*" 2>/dev/null | head -3)"
[[ -z "$leak_left" && -z "$leak_escaped" ]] \
  && pass "  … and removes it when the oracle is done, leaving nothing in either place" \
  || fail "  … and removes it when the oracle is done — left ${leak_left}${leak_escaped}, so a caller with no run scratch accumulates one directory per oracle"
rm -rf "/tmp/${leak_label}."* 2>/dev/null || true

# ── CTRL-C REACHES WHAT AN ORACLE STARTS, FROM A WORKER TOO ──────────────────
# The workers, the controls and the coverage pass run in the background, and bash
# 5.3 has such a process ignore SIGINT, with all that it starts; 5.1 and 5.2 do
# not here (measured). A test that sends one was red there on the undamaged tree
# then: test-project-mv.sh, in seven of its checks (2026-12-30). A survivor
# would have counted as killed by it.
cat > "$FX/tests/test-fx-sigint.sh" <<'TD'
#!/usr/bin/env bash
set -uo pipefail
printf 'PASS: SIGINT is %s\n' "$(bash -c 'trap "printf taken; exit" INT; kill -INT "$$"; printf ignored')"
TD
chmod +x "$FX/tests/test-fx-sigint.sh"
# One that was ignored when this file started cannot be had back by any trap.
if [[ "$(bash "$FX/tests/test-fx-sigint.sh")" != 'PASS: SIGINT is taken' ]]; then
  printf 'SKIP: whether an oracle of a worker gets SIGINT (whoever started this file has it ignored)\n'
else
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    falsify_run_oracle "$FX" "test-fx-sigint.sh" "$TMP/sigint.log" 30 "sigint$$" ) >/dev/null 2>&1 &
  wait "$!"
  check "an oracle that a worker starts in the background gets SIGINT" "PASS: SIGINT is taken" \
    "$(grep -ao 'PASS: SIGINT is .*' "$TMP/sigint.log" 2>/dev/null)"
fi

# ── …AND A RUN SCRATCH KEEPS ITS PARENT, WHICH IS NOT THE SAME PROPERTY ──────
# The cleanup above removes the token directory AND `rmdir`s its parent. For a
# direct caller that is right: nobody else owns the parent. For a RUN it is a
# hazard, and `rmdir`'s emptiness check does not cover it — the window is inside
# `mkdir -p "$parent/$token"`, which creates the two levels in separate steps.
# An `rmdir` from a finishing worker landing between them removes the parent,
# the second step fails ENOENT, the `|| true` swallows it, and the next oracle
# is handed a TMPDIR that does not exist. Measured 2026-09-02 by hammering that
# interleaving directly: 19 missing directories in the first 200-iteration
# round. The oracle's `mktemp -d` then fails and the mutant leaves the measured
# set as SCAFFOLD-FAILED — the flaky-verdict class F30/F32/F64 are about.
#
# Nothing is lost by keeping it: `fr_cleanup`'s `fr_rm_tree "$FR_SCRATCH"` already
# owns that parent, and it sits inside a per-run `mktemp -d`.
#
# OBSERVED, not read: one oracle is run with a real FR_SCRATCH and the two
# levels are checked separately afterwards. Asserting only "the token directory
# is gone" would pass with the parent removed too, which is the defect.
scratch_root="$TMP/runscratch"
mkdir -p "$scratch_root"
rm -f "$TMP/scratch.log"
( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  # shellcheck disable=SC2034  # read by falsify_run_oracle in the file sourced above, which shellcheck does not follow
  FR_SCRATCH="$scratch_root"
  falsify_run_oracle "$FX" "test-fx-tmpdir.sh" "$TMP/scratch.log" 30 "scratchcheck$$" ) >/dev/null 2>&1

scratch_seen="$(sed -n 's/.*PASS: tmpdir is //p' "$TMP/scratch.log" 2>/dev/null | head -1)"
if [[ "$scratch_seen" != "$scratch_root"/* ]]; then
  fail "an oracle run with a run scratch is rooted inside it — it used '${scratch_seen:-<nothing>}', so the two assertions below would be vacuous"
else
  pass "an oracle run with a run scratch is rooted inside it"
  [[ ! -e "$scratch_seen" ]]     && pass "  … and its own token directory is still removed when the oracle is done"     || fail "  … and its own token directory is still removed when the oracle is done — '$scratch_seen' survives"
  [[ -d "$scratch_root/tmp" ]]     && pass "  … while the shared parent SURVIVES, so a concurrent worker's mkdir -p cannot race an rmdir of it"     || fail "  … while the shared parent SURVIVES — '$scratch_root/tmp' was removed, so a worker creating into it at that moment gets a TMPDIR that does not exist and its mutant leaves the measured set"
fi

# ── WHAT AN ORACLE LEFT UNWRITABLE GOES TOO (bugs review TST-49) ─────────────
# `rm -rf` cannot empty a directory it may not write or search, and a mutant can
# make a test leave one: under the `||` mutant of `_ac_project_key`'s existence
# test, tests/test-image-retag.sh took the search bit off a directory holding a
# file (TST-45). tests/run-all.sh's EXIT trap opens such directories before it
# removes its root, but the watchdog ends an oracle with `kill -KILL`, which no
# trap survives, so what the oracle left is then this runner's to remove: the
# oracle's TMPDIR, the run's scratch at the end, a worker's tree before it is
# seeded again, and a coverage job's tree. Each is planted with what that
# mutant leaves, a 0555 directory and a 000 one, each holding a file. As root
# nothing is unremovable, so there these checks hold whatever the runner does.
plant_stubborn() {   # <dir>
  mkdir -p "$1/ro" "$1/shut" && printf 'x\n' > "$1/ro/f" && printf 'x\n' > "$1/shut/f" \
    && chmod 555 "$1/ro" && chmod 000 "$1/shut"
}
st_tree="$TMP/st-tree"; mkdir -p "$st_tree/tests"
# Stands in for a run-all.sh the watchdog killed: it leaves in its TMPDIR (and,
# asked to, in the tree it runs in) what such a one can, and no trap removes it.
cat > "$st_tree/tests/st-driver.sh" <<'STDRIVER'
#!/usr/bin/env bash
for d in "$TMPDIR/left" ${ST_IN_TREE:+"$PWD/left"}; do
  mkdir -p "$d/ro" "$d/shut" && printf 'x\n' > "$d/ro/f" && printf 'x\n' > "$d/shut/f" \
    && chmod 555 "$d/ro" && chmod 000 "$d/shut" || exit 1
done
printf 'PASS: left\n'
STDRIVER
printf 'x\n' > "$st_tree/st-target.sh"

# The oracle's TMPDIR, here a direct caller's, so its whole namespace is the
# caller's TMPDIR and must come back empty.
st_tmp="$TMP/st-tmpdir"; mkdir -p "$st_tmp"
( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  # shellcheck disable=SC2034  # read by falsify_run_oracle in the file sourced above
  FR_SCRATCH=""
  # shellcheck disable=SC2034  # read by falsify_run_oracle in the file sourced above
  FR_DRIVER_REL="tests/st-driver.sh"
  export TMPDIR="$st_tmp"
  falsify_run_oracle "$st_tree" "st" "$TMP/st.log" 30 "stcheck$$" ) >/dev/null 2>&1
if ! grep -q '^PASS: left' "$TMP/st.log" 2>/dev/null; then
  fail "an oracle's TMPDIR goes even when the oracle left a directory there it cannot write or search — the stand-in driver did not run, so this would be vacuous"
else
  check "an oracle's TMPDIR goes even when the oracle left a directory there it cannot write or search" \
    "" "$(find "$st_tmp" -mindepth 1 -maxdepth 1 2>/dev/null | head -3)"
fi

# The run's scratch, at the end of the run.
st_scr="$TMP/st-scratch"
if plant_stubborn "$st_scr/work/w0/left" && plant_stubborn "$st_scr/tmp/tok"; then
  ( set +u
    unset FALSIFY_KEEP
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    # shellcheck disable=SC2034  # read by fr_cleanup in the file sourced above
    FR_SCRATCH="$st_scr"
    fr_cleanup ) >/dev/null 2>&1
  [[ ! -e "$st_scr" ]] \
    && pass "  … and so does the run's scratch at the end of the run" \
    || fail "  … and so does the run's scratch at the end of the run — '$st_scr' survives, in the developer's temp directory"
else
  fail "  … and so does the run's scratch at the end of the run — could not plant the directories, so this would be vacuous"
fi

# A worker's tree, before it is seeded again. Left in place, the copy that
# follows lands INSIDE it, the seed check rejects it, and every later mutant in
# that slot runs against a tree that is not the repo.
st_seed="$( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  FR_WORK="$TMP/stwork"; FR_OUT="$TMP/stout"
  # shellcheck disable=SC2034  # read by fr_seed_slot, sourced from $RUN above
  FR_CACHE="$TMP/stcache"
  mkdir -p "$FR_WORK" "$FR_OUT"
  falsify_seed_tree "$sf_repo" "$FR_CACHE" >/dev/null 2>&1 || { printf 'cache-seed-failed'; exit 0; }
  fr_seed_slot 0 >/dev/null 2>&1 || { printf 'first-seed-failed'; exit 0; }
  plant_stubborn "$FR_WORK/w0/left" || { printf 'plant-failed'; exit 0; }
  fr_seed_slot 0 >/dev/null 2>&1; rc=$?
  printf '%s|%s' "$rc" "$(find "$FR_WORK/w0" -maxdepth 1 \( -name left -o -name stcache \) 2>/dev/null | wc -l | tr -d ' ')" )"
check "  … and a worker's tree is seeded again whole, nothing of what was left there in it" "0|0" "$st_seed"

# A coverage job's tree, which the job removes once its oracle has run there.
st_cov="$( set +u
  # shellcheck source=/dev/null
  source "$RUN" >/dev/null 2>&1
  # shellcheck disable=SC2034  # read by _fr_cover_job, sourced from $RUN above
  FR_SCRATCH="$TMP/stcov"
  # shellcheck disable=SC2034  # read by _fr_cover_job, sourced from $RUN above
  FR_CACHE="$st_tree"
  # shellcheck disable=SC2034  # read by falsify_run_oracle, sourced from $RUN above
  FR_DRIVER_REL="tests/st-driver.sh"
  export ST_IN_TREE=1
  mkdir -p "$FR_SCRATCH"
  _fr_cover_job st-target.sh 0 st plain >/dev/null 2>&1 || { printf 'job-not-started'; exit 0; }
  _fr_cover_wait
  printf '%s|%s' "$(cat "$FR_SCRATCH/cov0.verdict" 2>/dev/null)" "$([[ -e "$FR_SCRATCH/cov0" ]] && echo left || echo gone)" )"
check "  … and a coverage job's tree goes once its oracle has run" "SURVIVED|gone" "$st_cov"

# ── AN UNMEASURABLE CONTROL IS THE HOST, NOT THE CODE ────────────────────────
# fr_run_control maps falsify_verdict's three words onto PASS/FAIL. SURVIVED is
# PASS (the oracle ran and there was nothing to see). KILLED is FAIL and must
# stay fatal — the oracle went RED on undamaged code, which is the entire reason
# controls exist. UNPROVEN is neither: the oracle could not be MEASURED — it
# timed out, printed SCAFFOLD-FAILED, or died on a signal.
#
# That third word used to be folded in with KILLED, so ONE unmeasurable control
# ended the corpus with the ledger unscored. Measured 2026-09-03: 1 of 34
# controls self-aborted at 27.2s (signal=exit+scaffold) and discarded a
# 95-minute run whose other 33 controls passed and whose mutants all had
# verdicts. Everywhere else in this tier that word is a property of the HOST — a
# mutant landing there is UNPROVEN rather than a false KILL, and AGENTS.md
# exempts it from the ledger outright.
#
# It is now RETRIED ONCE, which MEASURES the difference instead of guessing a
# threshold. All three arms are asserted, because the value is in the contrast:
# absorbing a transient blip is only correct if a persistent one still fails,
# and if a genuinely red oracle is never handed a second chance to come good.
ctl_case() {   # <mode> → "<attempts>|<verdict>|<retried yes/no>"
  local mode="$1" d oracle n v r
  d="$TMP/ctl-$mode"; rm -rf "$d"; mkdir -p "$d/work/w0/tests" "$d/out"
  oracle="$d/work/w0/tests/orc.sh"
  case "$mode" in
    transient)  printf '%s\n' '#!/usr/bin/env bash' \
                  'n=$(( $(wc -l < "$ATTEMPTS" 2>/dev/null || echo 0) + 1 )); echo x >> "$ATTEMPTS"' \
                  '[[ "$n" -eq 1 ]] && { echo "SCAFFOLD-FAILED: simulated load burst"; exit 1; }' \
                  'echo "PASS: fixture"; exit 0' > "$oracle" ;;
    persistent) printf '%s\n' '#!/usr/bin/env bash' \
                  'echo x >> "$ATTEMPTS"' \
                  'echo "SCAFFOLD-FAILED: simulated persistent breakage"; exit 1' > "$oracle" ;;
    red)        printf '%s\n' '#!/usr/bin/env bash' \
                  'echo x >> "$ATTEMPTS"' \
                  'echo "FAIL: red on undamaged code"; exit 1' > "$oracle" ;;
  esac
  chmod +x "$oracle"
  : > "$d/attempts"
  ( set +u
    export ATTEMPTS="$d/attempts"
    # OWN THE TEMP NAMESPACE. falsify_run_oracle's watchdog opens a tick FIFO at
    # "$TMPDIR/falsify.tick.$BASHPID" and unlinks it immediately; a watchdog
    # killed inside that window leaves the node behind. Rare per oracle, and
    # this helper runs five of them, so run-all.sh's litter check saw two.
    # Pointing TMPDIR at this case's own scratch means anything that does escape
    # dies with $TMP instead of accumulating in the suite's shared directory.
    export TMPDIR="$d"
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    # Each on its own line with its own directive: a `disable` covers only the
    # FIRST command on the line it precedes, so the four-assignment one-liner
    # this replaced left two of them flagged and the lint gate red.
    FR_WORK="$d/work"
    FR_OUT="$d/out"
    # shellcheck disable=SC2034  # read by fr_run_control in the file sourced above, which shellcheck does not follow
    FR_SCRATCH="$d"
    # shellcheck disable=SC2034  # read by falsify_run_oracle in the file sourced above
    FR_DRIVER_REL="tests/orc.sh"
    fr_run_control 0 "demo-target" "orc.sh" 1 "$d/res" ) >/dev/null 2>&1
  n="$(wc -l < "$d/attempts" 2>/dev/null | tr -d ' ')"
  v="$(sed -n 's/^CONTROL|\([A-Z]*\)|.*/\1/p' "$d/res" 2>/dev/null | head -1)"
  r=no; grep -q '^NOTE|control-retried' "$d/res" 2>/dev/null && r=yes
  printf '%s|%s|%s' "${n:-0}" "${v:-none}" "$r"
}

check "a control that is UNMEASURABLE once is retried, and the retry decides it" \
  "2|PASS|yes" "$(ctl_case transient)"
check "  … one that stays unmeasurable still FAILS, so the guard keeps its teeth" \
  "2|FAIL|yes" "$(ctl_case persistent)"
check "  … and one RED on undamaged code fails on the FIRST attempt, never retried" \
  "1|FAIL|no" "$(ctl_case red)"

# ── seeding from a linked worktree ────────────────────────────────────────────
# The worktree's .git is a FILE; the seed copies the common git directory and
# gives it this worktree's HEAD and index. Of a bare repository too, whose
# config says core.bare=true: copied as-is, git refuses to use the scratch tree.
wt_G=(git -c user.name=t -c user.email=t@t -c init.defaultBranch=main)
wt_dir="$TMP/wtseed"; mkdir -p "$wt_dir"
"${wt_G[@]}" init -q "$wt_dir/main" && printf 'a\n' > "$wt_dir/main/f" \
  && "${wt_G[@]}" -C "$wt_dir/main" add f && "${wt_G[@]}" -C "$wt_dir/main" commit -qm one \
  && "${wt_G[@]}" -C "$wt_dir/main" worktree add -q -b wt "$wt_dir/wt" \
  && printf 'b\n' > "$wt_dir/wt/g" && "${wt_G[@]}" -C "$wt_dir/wt" add g && "${wt_G[@]}" -C "$wt_dir/wt" commit -qm two \
  && git clone -q --bare "$wt_dir/main" "$wt_dir/bare.git" \
  && "${wt_G[@]}" -C "$wt_dir/bare.git" worktree add -q "$wt_dir/bwt" main \
  || { printf 'SCAFFOLD-FAILED: cannot build the worktree fixtures\n'; exit 1; }
wt_seed() {   # <worktree> <dest> → "<rc>|<branch>|<status>|<worktree records>"
  ( set +u
    # shellcheck source=/dev/null
    source "$RUN" >/dev/null 2>&1
    falsify_seed_tree "$1" "$2" >/dev/null 2>&1; rc=$?
    printf '%s|%s|%s|%s' "$rc" "$(git -C "$2" rev-parse --abbrev-ref HEAD 2>&1)" \
      "$(git -C "$2" status --porcelain 2>&1 | tr '\n' ' ')" "$(ls "$2/.git/worktrees" 2>/dev/null)" )
}
check "a linked worktree seeds a clean tree on the worktree's own branch" \
  "0|wt||" "$(wt_seed "$wt_dir/wt" "$TMP/wtseed-dest")"
check "  … and so does a linked worktree of a BARE repository" \
  "0|main||" "$(wt_seed "$wt_dir/bwt" "$TMP/wtseed-bare-dest")"

printf '\n%d failure(s)\n' "$fails"; exit "$fails"
