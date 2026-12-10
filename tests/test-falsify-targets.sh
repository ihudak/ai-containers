#!/usr/bin/env bash
# tests/test-falsify-targets.sh — the gate on tests/falsify/targets.conf, and on
# the derivation that map is checked against.
#
# WHY BOTH: the mutation tier's whole claim is that a surviving mutant means a
# weak assertion. That claim is false for any file the hermetic suite does not
# EXECUTE — mutate entrypoint.sh and 100% of its mutants survive, saying nothing
# about the suite and everything about the classification. So a wrong row in the
# map does not fail loudly on its own; it produces a confident, wrong number.
# Four gates close that, and each is exercised here against a FIXTURE map built
# from the real one, not merely described:
#
#   1. an EXECUTED file with no row fails, naming the file
#   2. a GREPPED-ONLY file registered as an active mutation target is rejected
#      (a gate that only catches omissions lets a wrong classification through)
#   3. a row naming a nonexistent oracle fails loudly — tests/run-all.sh exits 2
#      when its filter matches nothing, so a typo would run ZERO tests and
#      report every mutant killed. That premise is pinned here too.
#   4. an EXECUTED-PARTIAL row with an empty 4th field fails: naming the
#      functions is the entire point of that category.
#
# The derivation itself is falsified against a synthetic repo whose answers are
# known by construction, because "derive-targets.sh agrees with targets.conf"
# would otherwise be two hand-written lists agreeing with each other.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVE="$REPO_DIR/tests/falsify/derive-targets.sh"
CONF="$REPO_DIR/tests/falsify/targets.conf"
RUNALL="$REPO_DIR/tests/run-all.sh"

# ── ENGINE PATHS ARE LAYOUT-DEPENDENT, SO THEY ARE RESOLVED, NOT TYPED ────────
# Every fixture below edits a REAL row of targets.conf, and targets.conf names
# its targets by repo-relative path — which differs between the two repos:
# upstream ai-containers keeps the engine at the repo root, mgd-ai-containers
# keeps it under base/. Typing `tools-lib.sh` into a sed pattern makes the
# pattern match nothing in one of them, and a sed that matches nothing writes an
# UNCHANGED fixture: the gate then passes, the assertion reports the gate
# working, and nothing was tested. That is the silent-success shape this whole
# tier exists to remove, so the paths are derived from the layout instead —
# the same `[[ -f build.sh ]] || base/` probe tests/integration/mutate.sh and
# tests/test-lib-verify-repo.sh already use. One copy of this file serves both.
#
# The `RE_` twins are the same strings with `.` escaped, for use inside a regex.
ENGINE_REL=""
[[ -f "$REPO_DIR/build.sh" ]] || ENGINE_REL="base/"
T_TOOLSLIB="${ENGINE_REL}tools-lib.sh"
# tests/ is unprefixed in BOTH layouts (only the ENGINE moves under base/), so
# this one needs no probe — but it still joins the row-existence loop below,
# because "unprefixed in both" is a claim about the other repo that this repo
# cannot check any other way.
T_LIBVERIFY="tests/lib-verify-repo.sh"
T_ENTRYPOINT="${ENGINE_REL}entrypoint.sh"
# The standing GREPPED-ONLY example. It was entrypoint.sh until the derivation
# learned extraction (GAP-3, 2026-11-03), which four tests use to run its
# functions; this fixture is only ever read, by test-integration-fixtures.sh.
T_GREPPED="tests/integration/fixtures/capture-blocked-traffic.prefix.sh"
T_REPOSH="${ENGINE_REL}repo.sh"
# The empty-reason gate below needs an EXECUTED-WHOLE row that is DEFERRED and
# likely to stay so. It used group.sh's until falsify stage 2 activated that
# (GAP-1, 2026-11-03). bump-sandbox-version.sh shares its oracle with the three
# migration hooks, which is a reason about the oracle, not about coverage.
T_DEFERWHOLE="bump-sandbox-version.sh"  # the repo root in both layouts
# gate 4, 4b and 4c below need a row that is DEFERRED, EXECUTED-PARTIAL, and
# likely to STAY that way. sandbox.sh's is: most of the launch needs a real
# docker, and the row stays deferred by the user's decision (feature-gaps
# review GAP-2, 2026-11-16), since one measurement takes 51 hours. gate 4c used
# to anchor on repo.sh, which was exactly the wrong pick — repo.sh reached full
# execution coverage and correcting its category would have turned that sed
# into a no-op. Gates 4 and 4b anchored on sandbox-common.sh's DEFERRED row
# until GAP-2 activated that target (2026-12), and all three on
# install-tools.sh's until GAP-2 activated that one too (2026-12-10).
T_DEFERPARTIAL="${ENGINE_REL}sandbox.sh"
RE_TOOLSLIB="${T_TOOLSLIB//./\\.}"
RE_GREPPED="${T_GREPPED//./\\.}"
RE_DEFERWHOLE="${T_DEFERWHOLE//./\\.}"
RE_DEFERPARTIAL="${T_DEFERPARTIAL//./\\.}"
# The probe must have resolved to a path that really is in the map, or every
# fixture below silently degrades to "no change" exactly as described above.
for _t in "$T_TOOLSLIB" "$T_ENTRYPOINT" "$T_GREPPED" "$T_REPOSH" "$T_DEFERWHOLE" "$T_LIBVERIFY" "$T_DEFERPARTIAL"; do
  grep -q "|${_t}|\|^${_t}|" "$CONF" \
    || { printf 'FAIL: %s\n' "the layout probe resolved $_t, which has no row in targets.conf — every fixture below would edit nothing"; exit 1; }
done
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Confined to the owning process — the fixture must survive a forked child
# running this trap (F30/F32/F64; tests/test-exit-trap-ownership.sh).
# $BASHPID, not $$: $$ is unchanged in a subshell and would guard nothing.
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
check() {  # $1=label $2=expected $3=actual
  if [[ "$2" == "$3" ]]; then pass "$1"
  else fail "$1 (expected '$2', got '$3')"; fi
}

[[ -f "$DERIVE" ]] || { fail "tests/falsify/derive-targets.sh exists"; exit 1; }
[[ -f "$CONF" ]]   || { fail "tests/falsify/targets.conf exists"; exit 1; }
bash -n "$DERIVE" && pass "derive-targets.sh bash -n" || fail "derive-targets.sh bash -n"

# ── 1. The real map passes its own gate, with a real (uncached) derivation ─────
real_out="$(bash "$DERIVE" --check 2>&1)"; real_rc=$?
if [[ "$real_rc" -eq 0 ]]; then
  pass "the real targets.conf passes --check ($(printf '%s' "$real_out" | tail -1))"
else
  fail "the real targets.conf fails --check: $real_out"
fi
grep -q '0 problem(s)' <<<"$real_out" \
  && pass "--check reports 0 problem(s) for the real map, counted not implied" \
  || fail "--check did not report 0 problem(s) for the real map (output: $real_out)"

# Every later fixture reuses ONE derivation: walking every hermetic test costs
# seconds, and the fixtures differ in the MAP, never in the repo.
DERIVED="$TMP/derived.txt"
bash "$DERIVE" > "$DERIVED" 2>"$TMP/derive.err"
if [[ -s "$DERIVED" ]]; then
  pass "derive-targets.sh emits a verdict per candidate ($(grep -c . "$DERIVED") rows)"
else
  fail "derive-targets.sh emitted nothing (stderr: $(cat "$TMP/derive.err"))"
  exit 1
fi
[[ -s "$TMP/derive.err" ]] \
  && fail "derive-targets.sh warned on the real repo: $(cat "$TMP/derive.err")" \
  || pass "derive-targets.sh derives the real repo with no warnings"

# Sets gate_out/gate_rc rather than echoing: a `$(gate ...)` command
# substitution runs in a SUBSHELL, so an exit code assigned inside it never
# reaches the caller — and every gate below asserts on that exit code.
gate_out=""; gate_rc=0
gate() {  # $1=conf → sets gate_out and gate_rc from a cached --check
  gate_out="$(FALSIFY_DERIVED="$DERIVED" bash "$DERIVE" --check "$1" 2>&1)"; gate_rc=$?
}

# The cached path must agree with the uncached one on everything it CAN check,
# or every fixture below is checking something the real gate does not. It
# carries no per-oracle detail, so the per-function gates are skipped there,
# and that is said rather than passed over.
gate "$CONF"; cached_out="$gate_out"
grep -q '^NOTE: a cached derivation (FALSIFY_DERIVED) carries no per-oracle detail' <<<"$cached_out" \
  && pass "a cached --check says which gates it could not run" \
  || fail "a cached --check skipped the per-function gates in silence: $cached_out"
# The evidence, ONCE: a derivation of the real repo costs minutes on a loaded host.
EVIDENCE="$TMP/evidence.txt"
bash "$DERIVE" --evidence > "$EVIDENCE" 2>/dev/null
check "the cached derivation reaches the same verdict as the real one" "0" "$gate_rc"
grep -q '0 problem(s)' <<<"$cached_out" \
  && pass "the cached --check reports the same 0 problem(s)" \
  || fail "the cached --check disagreed with the uncached one: $cached_out"

# ── 2. Two real-repo facts the derivation must get right ──────────────────────
# docker-shim.sh is reachable ONLY through `ln -sf "$SHIM" "$TMP/bin/docker"` —
# no test names the file at a command position. The grepped fixture is named
# only by reads; entrypoint.sh only by greps, `bash -n` and EXTRACTIONS of its
# functions, which is execution of those functions and of nothing else.
shim_verdict="$(awk -F'|' '$1 == "tests/integration/docker-shim.sh" { print $2 }' "$DERIVED")"
check "docker-shim.sh is EXECUTED (resolved through the symlink, not the name)" \
  "EXECUTED" "$shim_verdict"
# bash-dialect-lint.sh is reachable ONLY through a `p_timeout 10 bash …`
# prefix: its oracle bounds every invocation (backlog F22) and the one bare
# mention is a `bash -n`, which is a parse, not a run. A prefix that RUNS the
# rest of the line has to be walked through or the invocation behind it stops
# being at a command position and disappears — this exact row flipped to
# NOT-EXECUTED the moment the bounds went in, and the aggregate --check caught
# it. Named here so the next time it is named rather than inferred.
lint_verdict="$(awk -F'|' '$1 == "tests/bash-dialect-lint.sh" { print $2 }' "$DERIVED")"
check "bash-dialect-lint.sh is EXECUTED (seen through the p_timeout prefix, not around it)" \
  "EXECUTED" "$lint_verdict"
gr_verdict="$(awk -F'|' -v f="$T_GREPPED" '$1 == f { print $2 }' "$DERIVED")"
check "$T_GREPPED is NOT-EXECUTED (reading a file is not running it)" \
  "NOT-EXECUTED" "$gr_verdict"
ep_verdict="$(awk -F'|' -v f="$T_ENTRYPOINT" '$1 == f { print $2 }' "$DERIVED")"
check "$T_ENTRYPOINT is EXECUTED, through the functions tests extract from it" \
  "EXECUTED" "$ep_verdict"
grep -qE "^${T_ENTRYPOINT//./\\.}\\|test-launcher-verify\\.sh\\|.*\\|extract\\|.*\\|verify_launcher_mounts\$" \
     "$EVIDENCE" \
  && pass "  … verify_launcher_mounts by test-launcher-verify.sh, as an extraction" \
  || fail "  … verify_launcher_mounts by test-launcher-verify.sh, as an extraction"

# The two run-time shapes, asserted where they actually bite. Both were blind
# spots until 2026-08-19 (backlog F33), and both hid the ONE test whose whole
# purpose is the target: tests/lib-verify-repo.sh is reached by its dedicated
# oracle only through `printf 'source %q\n' … >> "$h"`, and sandbox.sh is
# reached by tests/test-parsers.sh only as the argument of a `bash -c` body
# that sources "$1". Named as ORACLES, not just as verdicts: the file was
# already EXECUTED by other tests, so a verdict check would have stayed green
# through the whole blind spot.
executors() { awk -F'|' -v f="$1" '$1 == f { print $3 }' "$DERIVED"; }
case ",$(executors "$T_LIBVERIFY")," in
  *,test-lib-verify-repo.sh,*) pass "$T_LIBVERIFY names its dedicated oracle (reached only via printf-into-a-harness)" ;;
  *) fail "$T_LIBVERIFY does not name test-lib-verify-repo.sh among its executors (got: $(executors "$T_LIBVERIFY"))" ;;
esac
case ",$(executors "${ENGINE_REL}sandbox.sh")," in
  *,test-parsers.sh,*) pass "${ENGINE_REL}sandbox.sh names test-parsers.sh (reached only as a bash -c argument)" ;;
  *) fail "${ENGINE_REL}sandbox.sh does not name test-parsers.sh among its executors (got: $(executors "${ENGINE_REL}sandbox.sh"))" ;;
esac

# ── 3. GATE 1: an executed file with no row fails, BY NAME ────────────────────
f1="$TMP/gate1.conf"
grep -v "^${RE_TOOLSLIB}|" "$CONF" > "$f1"
check "fixture: gate1.conf drops the $T_TOOLSLIB row" \
  "$(( $(grep -c . "$CONF") - 1 ))" "$(grep -c . "$f1")"
gate "$f1"; out="$gate_out"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 1: a dropped row for an executed target fails the gate" \
  || fail "gate 1: a dropped row for an executed target passed the gate"
grep -q "^ERROR: $T_TOOLSLIB is EXECUTED by the hermetic suite" <<<"$out" \
  && pass "gate 1: the failure NAMES the missing file" \
  || fail "gate 1: the failure did not name $T_TOOLSLIB (output: $out)"

# ── 4. GATE 2: a GREPPED-ONLY file registered as an active target is rejected ──
f2="$TMP/gate2.conf"
sed "s@^${RE_GREPPED}|GREPPED-ONLY|test-integration-fixtures\\.sh\$@${T_GREPPED}|EXECUTED-WHOLE|test-integration-fixtures.sh@" "$CONF" > "$f2"
grep -q "^${RE_GREPPED}|EXECUTED-WHOLE|" "$f2" \
  && pass "fixture: gate2.conf promotes $T_GREPPED to an active mutation target" \
  || fail "fixture: gate2.conf did not promote $T_GREPPED"
gate "$f2"; out="$gate_out"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 2: a GREPPED-ONLY file registered as a mutation target fails the gate" \
  || fail "gate 2: a GREPPED-ONLY file registered as a mutation target passed the gate"
grep -q "$T_GREPPED is classified EXECUTED-WHOLE but the hermetic suite never EXECUTES it" <<<"$out" \
  && pass "gate 2: the failure names the file and says why (never executed)" \
  || fail "gate 2: the failure did not explain the misclassification (output: $out)"

# The mirror: an executed file mislabelled GREPPED-ONLY is also caught, or the
# map could hide a target by demoting it instead of deleting its row.
f2b="$TMP/gate2b.conf"
sed "s@^${RE_TOOLSLIB}|EXECUTED-WHOLE|test-tools-d\\.sh\$@${T_TOOLSLIB}|GREPPED-ONLY|test-tools-d.sh@" "$CONF" > "$f2b"
gate "$f2b"; out="$gate_out"
grep -q "$T_TOOLSLIB is classified GREPPED-ONLY but the hermetic suite EXECUTES it" <<<"$out" \
  && pass "gate 2 (mirror): demoting an executed target to GREPPED-ONLY fails the gate" \
  || fail "gate 2 (mirror): demoting an executed target to GREPPED-ONLY passed (output: $out)"

# ── 5. GATE 3: a nonexistent oracle fails loudly ─────────────────────────────
# The premise first: run-all.sh EXITS 2 when its filter matches nothing, so a
# typo'd oracle would run zero tests and report every mutant killed. That is the
# quiet-success failure mode this gate exists to make impossible.
bash "$RUNALL" no-such-oracle-zzz >/dev/null 2>&1
check "premise: run-all.sh exits 2 when its filter selects no test" "2" "$?"

f3="$TMP/gate3.conf"
sed "s@^${RE_TOOLSLIB}|EXECUTED-WHOLE|test-tools-d\\.sh\$@${T_TOOLSLIB}|EXECUTED-WHOLE|test-tools-dd.sh@" "$CONF" > "$f3"
grep -q "^${RE_TOOLSLIB}|EXECUTED-WHOLE|test-tools-dd\\.sh\$" "$f3" \
  && pass "fixture: gate3.conf misspells the oracle as test-tools-dd.sh" \
  || fail "fixture: gate3.conf did not misspell the oracle"
[[ ! -f "$REPO_DIR/tests/test-tools-dd.sh" ]] \
  && pass "fixture: tests/test-tools-dd.sh really does not exist" \
  || fail "fixture: tests/test-tools-dd.sh exists, so the typo case proves nothing"
gate "$f3"; out="$gate_out"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 3: a misspelled oracle fails the gate" \
  || fail "gate 3: a misspelled oracle passed the gate"
grep -q 'names oracle test-tools-dd.sh, which does not exist' <<<"$out" \
  && pass "gate 3: the failure names the missing oracle and the run-all.sh exit-2 consequence" \
  || fail "gate 3: the failure did not name the missing oracle (output: $out)"

# An oracle that EXISTS but whose name selects more than one test is equally
# unusable: run-all.sh would run both and attribute either one's failure to this
# target. No pair of real test filenames collides that way, so the rule is
# demonstrated on a synthetic tests/ directory that does — otherwise the check
# would be unreachable code claiming to guard something.
AMB="$TMP/ambig"
mkdir -p "$AMB/tests"
printf '#!/usr/bin/env bash\n' > "$AMB/tests/test-alpha.sh"
printf '#!/usr/bin/env bash\n' > "$AMB/tests/test-alpha.sh-and-more.sh"
printf '#!/usr/bin/env bash\n' > "$AMB/target.sh"
printf 'target.sh|EXECUTED-WHOLE|test-alpha.sh\n' > "$AMB/amb.conf"
printf 'target.sh|EXECUTED|test-alpha.sh\n' > "$AMB/amb.derived"
out="$(FALSIFY_REPO="$AMB" FALSIFY_TESTS_DIR="$AMB/tests" FALSIFY_DERIVED="$AMB/amb.derived" \
       bash "$DERIVE" --check "$AMB/amb.conf" 2>&1)"; amb_rc=$?
[[ "$amb_rc" -ne 0 ]] \
  && pass "gate 3 (ambiguity): an oracle whose name selects several tests fails the gate" \
  || fail "gate 3 (ambiguity): a multi-selecting oracle passed the gate (output: $out)"
grep -qE 'names oracle test-alpha.sh, which run-all.sh selects 2 test\(s\) for' <<<"$out" \
  && pass "gate 3 (ambiguity): the failure reports how many tests the oracle selects" \
  || fail "gate 3 (ambiguity): the failure did not report the selection count (output: $out)"

# ── 5b. GATE 3 over a SET: every member is checked, not just the first ───────
# The oracle field names one or more tests. Each of the three failures below is
# demonstrated with the flaw in the SECOND member: a gate that validated only
# the first would pass all three, and the row would then claim coverage from a
# test that contributes nothing. The synthetic tests/ dir is reused so the
# fixtures differ only in the conf.
# Its OWN synthetic repo, not $AMB's: that one deliberately holds a
# name-collision pair so `test-alpha.sh` selects two tests, which would make
# every case below fail for the wrong reason. Here no name is a substring of
# another.
SET="$TMP/oracleset"
mkdir -p "$SET/tests"
printf '#!/usr/bin/env bash\n' > "$SET/tests/test-one.sh"
printf '#!/usr/bin/env bash\n' > "$SET/tests/test-two.sh"
printf '#!/usr/bin/env bash\n' > "$SET/target.sh"
# Both members are executors here, so the control below isolates the SET
# grammar. Gate 5 further down is where a non-executing member is the subject.
printf 'target.sh|EXECUTED|test-one.sh,test-two.sh\n' > "$SET/set.derived"
set_gate() {  # $1=oracle field → sets gate_out/gate_rc against the synthetic repo
  printf 'target.sh|EXECUTED-WHOLE|%s\n' "$1" > "$SET/set.conf"
  gate_out="$(FALSIFY_REPO="$SET" FALSIFY_TESTS_DIR="$SET/tests" FALSIFY_DERIVED="$SET/set.derived" \
              bash "$DERIVE" --check "$SET/set.conf" 2>&1)"; gate_rc=$?
}

# The control FIRST: a well-formed two-member set must PASS, or every failure
# below could be the gate rejecting the comma rather than the flaw.
set_gate "test-one.sh,test-two.sh"
check "gate 3 (set): a well-formed two-oracle row passes" "0" "$gate_rc"

set_gate "test-one.sh,test-zzz.sh"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 3 (set): a nonexistent SECOND oracle fails the gate" \
  || fail "gate 3 (set): a nonexistent second oracle passed the gate (output: $gate_out)"
grep -q 'names oracle test-zzz.sh, which does not exist' <<<"$gate_out" \
  && pass "gate 3 (set): the failure names the second oracle, not the first" \
  || fail "gate 3 (set): the failure did not name test-zzz.sh (output: $gate_out)"

set_gate "test-one.sh,test-one.sh"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 3 (set): the same oracle named twice fails the gate" \
  || fail "gate 3 (set): a repeated oracle passed the gate (output: $gate_out)"
grep -q 'names oracle test-one.sh twice' <<<"$gate_out" \
  && pass "gate 3 (set): the failure says the repetition buys no coverage" \
  || fail "gate 3 (set): the failure did not report the repetition (output: $gate_out)"

# A TRAILING COMMA is the one malformed shape that would otherwise pass
# SILENTLY: `IFS=, read -a` drops a trailing empty member, so `a.sh,` splits to
# one element and the author's second oracle disappears with no complaint. That
# is why the field's shape is checked before it is split, and why this case is
# here rather than left to the per-member loop.
set_gate "test-one.sh,"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 3 (set): a trailing comma fails the gate" \
  || fail "gate 3 (set): a trailing comma passed the gate (output: $gate_out)"
grep -q 'has a malformed oracle field' <<<"$gate_out" \
  && pass "gate 3 (set): the failure names the field shape, not a missing test" \
  || fail "gate 3 (set): the trailing comma was not reported as a shape error (output: $gate_out)"
# The premise that makes the shape check load-bearing, asserted rather than
# asserted-about: the split really does drop the empty member.
IFS=',' read -r -a _drop <<<"test-one.sh,"
check "premise: IFS=, read -a silently drops a trailing empty member" "1" "${#_drop[@]}"

set_gate "test-one.sh, test-two.sh"
grep -q 'has a malformed oracle field' <<<"$gate_out" \
  && pass "gate 3 (set): a space after the comma fails the gate" \
  || fail "gate 3 (set): a space after the comma passed the gate (output: $gate_out)"

# A GLOB in the field is refused by the same shape check, and that is why the
# character class is a whitelist rather than "anything but a comma or a space".
# `test-*.sh` would otherwise reach the per-member loop, where an unquoted split
# expands it against the working directory — so what the row asked for and what
# the runner ran would depend on where the runner was invoked from.
set_gate "test-one.sh,test-*.sh"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 3 (set): a glob in the oracle field fails the gate" \
  || fail "gate 3 (set): a glob in the oracle field passed the gate (output: $gate_out)"
grep -q 'has a malformed oracle field' <<<"$gate_out" \
  && pass "gate 3 (set): the glob is refused by shape, before anything expands it" \
  || fail "gate 3 (set): the glob was not refused by the shape check (output: $gate_out)"

# ── 5c. GATE 5: an oracle that never EXECUTES the target ─────────────────────
# The quiet failure this closes: a real, uniquely-selecting test that simply
# does not run the file. Gate 3 passes it — the test exists — and the tier then
# mutates the target and watches every mutant SURVIVE, because nothing ran the
# mutated code. Each survivor is then owed a ledger entry classified GAP, and
# the ledger fills up with debt for coverage the row never had.
#
# Synthetic first, so the rule is stated with nothing else in the picture: two
# real tests, one of which the derivation records as an executor and one of
# which it does not.
set_gate "test-two.sh"
[[ "$gate_rc" -ne 0 ]] \
  && fail "gate 5: test-two.sh IS a recorded executor here, so this must pass — the fixture is wrong (output: $gate_out)" \
  || pass "gate 5 (control): an oracle the derivation DOES observe executing the target passes"
printf 'target.sh|EXECUTED|test-one.sh\n' > "$SET/set.derived"
set_gate "test-two.sh"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 5: an existing, uniquely-selecting oracle that never executes the target fails the gate" \
  || fail "gate 5: a non-executing oracle passed the gate (output: $gate_out)"
grep -q 'never observes EXECUTING it' <<<"$gate_out" \
  && pass "gate 5: the failure says the oracle never executes the target" \
  || fail "gate 5: the failure did not say the oracle never executes the target (output: $gate_out)"
grep -q 'it is executed by: test-one.sh' <<<"$gate_out" \
  && pass "gate 5: the failure names who DOES execute it, so the row can be repaired" \
  || fail "gate 5: the failure did not name the real executors (output: $gate_out)"
printf 'target.sh|EXECUTED|test-one.sh,test-two.sh\n' > "$SET/set.derived"

# And on the REAL map, because the synthetic repo cannot show the rule catching
# a plausible mistake. tests/lib-verify-repo.sh's oracle is swapped for
# tests/test-portability.sh: a real test, selecting exactly one, that this
# target's derivation does not list — precisely the row a tired author writes.
f5="$TMP/gate5.conf"
sed "s@^${T_LIBVERIFY//./\\.}|EXECUTED-WHOLE|test-lib-verify-repo\\.sh@${T_LIBVERIFY}|EXECUTED-WHOLE|test-portability.sh@" "$CONF" > "$f5"
grep -q "^${T_LIBVERIFY//./\\.}|EXECUTED-WHOLE|test-portability\\.sh" "$f5" \
  && pass "fixture: gate5.conf points $T_LIBVERIFY at test-portability.sh" \
  || fail "fixture: gate5.conf was not rewritten — the assertion below would be vacuous"
[[ -f "$REPO_DIR/tests/test-portability.sh" ]] \
  && pass "fixture: tests/test-portability.sh is a REAL test, so gate 3 cannot be what fires" \
  || fail "fixture: tests/test-portability.sh does not exist, so this would fire gate 3 instead"
case ",$(executors "$T_LIBVERIFY")," in
  *,test-portability.sh,*) fail "fixture: test-portability.sh IS an executor of $T_LIBVERIFY, so the case proves nothing" ;;
  *) pass "fixture: test-portability.sh is not among $T_LIBVERIFY's executors" ;;
esac
gate "$f5"; out="$gate_out"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 5: the real map fails when a row names a real but non-executing oracle" \
  || fail "gate 5: the real map accepted a non-executing oracle (output: $out)"
grep -q "names oracle test-portability.sh, which the derivation never observes EXECUTING it" <<<"$out" \
  && pass "gate 5: the real-map failure names the row's target and the useless oracle" \
  || fail "gate 5: the real-map failure did not name test-portability.sh (output: $out)"

# ── 6. GATE 4: EXECUTED-PARTIAL with an empty 4th field ──────────────────────
f4="$TMP/gate4.conf"
{ cat "$CONF"; printf '%s|EXECUTED-PARTIAL|test-parsers.sh|\n' "$T_DEFERPARTIAL"; } \
  | grep -v "^#DEFERRED|${RE_DEFERPARTIAL}|" > "$f4"
gate "$f4"; out="$gate_out"
[[ "$gate_rc" -ne 0 ]] \
  && pass "gate 4: an EXECUTED-PARTIAL row with an empty function list fails the gate" \
  || fail "gate 4: an EXECUTED-PARTIAL row with an empty function list passed the gate"
grep -q "$T_DEFERPARTIAL is EXECUTED-PARTIAL with an empty function list" <<<"$out" \
  && pass "gate 4: the failure names the file and the missing 4th field" \
  || fail "gate 4: the failure did not name the empty function list (output: $out)"

# A `-` placeholder is empty too — the deferred rows use it for EXECUTED-WHOLE,
# so a copy-paste into an EXECUTED-PARTIAL row must not slip through.
f4b="$TMP/gate4b.conf"
{ cat "$CONF"; printf '%s|EXECUTED-PARTIAL|test-parsers.sh|-\n' "$T_DEFERPARTIAL"; } \
  | grep -v "^#DEFERRED|${RE_DEFERPARTIAL}|" > "$f4b"
gate "$f4b"; out="$gate_out"
grep -q "$T_DEFERPARTIAL is EXECUTED-PARTIAL with an empty function list" <<<"$out" \
  && pass "gate 4: a '-' function list counts as empty" \
  || fail "gate 4: a '-' function list was accepted (output: $out)"

# Naming functions is only meaningful if the names are real.
f4c="$TMP/gate4c.conf"
# Rewrite whatever the row's 4th field currently is, rather than a literal copy
# of it. The old version matched the function list verbatim, so the day that
# list changed the sed became a no-op, gate4c.conf was identical to the real
# map, the gate passed — and the FAILURE MESSAGE BLAMED THE GATE. Caught when
# cmd_rm joined the list (backlog F1).
sed -E "s@^#DEFERRED\|${RE_DEFERPARTIAL}\|EXECUTED-PARTIAL\|([^|]*)\|[^|]*@#DEFERRED|${T_DEFERPARTIAL}|EXECUTED-PARTIAL|\1|mem_to_bytes,no_such_function@" "$CONF" > "$f4c"
# THE FIXTURE'S OWN PREMISE, asserted the way gate 5 already asserts its own.
# Without this the case above could only ever fail for the wrong reason.
grep -q "^#DEFERRED|${RE_DEFERPARTIAL}|EXECUTED-PARTIAL|[^|]*|mem_to_bytes,no_such_function" "$f4c" \
  && pass "fixture: gate4c.conf names a function that does not exist in $T_DEFERPARTIAL" \
  || fail "fixture: gate4c.conf was not rewritten — the assertion below would be vacuous"
gate "$f4c"; out="$gate_out"
grep -q "naming function no_such_function, which is not defined in $T_DEFERPARTIAL" <<<"$out" \
  && pass "gate 4: a named function that is not defined in the target fails the gate" \
  || fail "gate 4: an undefined function name was accepted (output: $out)"

# ── 7. An EXCLUDED row with an empty reason suppresses NOTHING ────────────────
f5="$TMP/exclude-empty.conf"
sed 's@^#EXCLUDED|tests/run-all\.sh|.*$@#EXCLUDED|tests/run-all.sh|@' "$CONF" > "$f5"
grep -q '^#EXCLUDED|tests/run-all\.sh|$' "$f5" \
  && pass "fixture: exclude-empty.conf empties the exclusion reason" \
  || fail "fixture: exclude-empty.conf did not empty the reason"
gate "$f5"; out="$gate_out"
[[ "$gate_rc" -ne 0 ]] \
  && pass "an #EXCLUDED| row with an empty reason fails the gate" \
  || fail "an #EXCLUDED| row with an empty reason passed the gate"
grep -q 'has an empty reason — an empty reason suppresses nothing' <<<"$out" \
  && pass "the empty-reason failure says the reason is required" \
  || fail "the empty-reason failure was not reported (output: $out)"
grep -qE '^ERROR: tests/run-all\.sh .*has no row' <<<"$out" \
  && pass "an empty reason leaves the target UNMAPPED, not excluded" \
  || fail "an empty reason still suppressed the target (output: $out)"

# A deferral must state why, for the same reason.
f5b="$TMP/defer-empty.conf"
sed "s@^#DEFERRED|${RE_DEFERWHOLE}|EXECUTED-WHOLE|test-sandbox-schema\\.sh|-|.*\$@#DEFERRED|${T_DEFERWHOLE}|EXECUTED-WHOLE|test-sandbox-schema.sh|-|@" "$CONF" > "$f5b"
cmp -s "$CONF" "$f5b" && fail "the empty-reason fixture edited nothing — no #DEFERRED| row for $T_DEFERWHOLE to empty"
gate "$f5b"; out="$gate_out"
grep -q "#DEFERRED| for $T_DEFERWHOLE has an empty reason" <<<"$out" \
  && pass "a #DEFERRED| row with an empty reason fails the gate" \
  || fail "a #DEFERRED| row with an empty reason passed the gate (output: $out)"

# ── 8. Structural gates: duplicates, unknown categories, phantom targets ──────
f6="$TMP/dup.conf"
{ cat "$CONF"; printf '%s|EXECUTED-WHOLE|test-tools-d.sh\n' "$T_TOOLSLIB"; } > "$f6"
gate "$f6"; out="$gate_out"
grep -q "duplicate row for $T_TOOLSLIB" <<<"$out" \
  && pass "a duplicate row for the same target fails the gate" \
  || fail "a duplicate row for the same target passed the gate (output: $out)"

f7="$TMP/badcat.conf"
sed "s@^${RE_TOOLSLIB}|EXECUTED-WHOLE|test-tools-d\\.sh\$@${T_TOOLSLIB}|EXECUTED|test-tools-d.sh@" "$CONF" > "$f7"
gate "$f7"; out="$gate_out"
grep -q "$T_TOOLSLIB has unknown category EXECUTED " <<<"$out" \
  && pass "an unknown category fails the gate" \
  || fail "an unknown category passed the gate (output: $out)"

f8="$TMP/phantom.conf"
{ cat "$CONF"; printf 'no-such-script.sh|EXECUTED-WHOLE|test-tools-d.sh\n'; } > "$f8"
gate "$f8"; out="$gate_out"
grep -q 'no-such-script.sh is not an in-scope candidate' <<<"$out" \
  && pass "a row naming a file that is not a candidate fails the gate" \
  || fail "a row naming a phantom target passed the gate (output: $out)"

# A GREPPED-ONLY row must not carry a function list either — the mutation unit
# only shrinks below the file for EXECUTED-PARTIAL.
f9="$TMP/funcs-on-whole.conf"
sed "s@^${RE_TOOLSLIB}|EXECUTED-WHOLE|test-tools-d\\.sh\$@${T_TOOLSLIB}|EXECUTED-WHOLE|test-tools-d.sh|tools_list_names@" "$CONF" > "$f9"
gate "$f9"; out="$gate_out"
grep -q "$T_TOOLSLIB is EXECUTED-WHOLE but lists functions" <<<"$out" \
  && pass "a function list on a non-EXECUTED-PARTIAL row fails the gate" \
  || fail "a function list on an EXECUTED-WHOLE row was accepted (output: $out)"

# ── 9. The derivation, falsified against a repo whose answers are known ───────
# Two hand-written lists agreeing with each other proves nothing, so the
# resolver is driven over a synthetic repo built to contain one instance of each
# resolution rule — including the three that matter most: a path reached only
# through a VARIABLE, one reached only through a SYMLINK, and two named only by
# `bash -n` and by a heredoc BODY, which must NOT count.
FIX="$TMP/fixrepo"
mkdir -p "$FIX/tests" "$FIX/bin"
for f in sourced.sh parsed-only.sh shellchecked.sh grepped.sh heredoc-named.sh \
         aliased.sh var-path.sh transitive.sh never-mentioned.sh \
         printf-sourced.sh printf-prose.sh argv-sourced.sh argv-not-dragged.sh \
         awk-read.sh redir-out.sh v-opnd.sh f-opnd.sh argv-heredoc.sh \
         dollar-bash.sh dollar-bash-braced.sh dollar-bash-parsed.sh \
         dollar-bash-c.sh dollar-bash-ml.sh dollar-bash-ml-braced.sh \
         opts-ec.sh opts-uc.sh opts-c-e.sh opts-o-pipefail.sh opts-e-c-ml.sh \
         opts-o-pipefail-ml.sh opts-nc.sh opts-o-noexec.sh opts-nc-ml.sh \
         opts-euo.sh opts-co.sh opts-eo-file.sh opts-plus-n.sh opts-plus-o-noexec.sh \
         opts-norc.sh opts-rcfile.sh opts-rcfile-arg.sh opts-D.sh opts-s.sh \
         bin-bash.sh bin-bash-ml.sh after-semi.sh after-pipe.sh redir-before.sh \
         after-bare.sh redir-dup.sh redir-dup2.sh redir-mid.sh o-end.sh \
         opts-plus-c.sh opts-plus-s.sh long-after-short.sh stdin.sh stdin-s.sh \
         stdin-n.sh plus-alone.sh dashdash-dash.sh pp-stdin.sh long-norc.sh \
         here-after.sh redir-clobber.sh redir-clobber2.sh redir-dupvar.sh \
         dash-redir.sh procsub-var.sh redir-indup.sh redir-clobber3.sh \
         amp-redir2.sh printf-dup.sh amp-zero.sh q-gt.sh q-sq.sh q-esc.sh \
         q-lt.sh amp-zero-ml.sh amp-argv-ml.sh cp-src.sh cp-src2.sh cp-src3.sh \
         q-open.sh q-dq.sh; do
  printf '#!/usr/bin/env bash\n: %s\n' "$f" > "$FIX/$f"
done
cat > "$FIX/sourced.sh" <<'FIXEOF'
#!/usr/bin/env bash
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bash "$REPO_DIR/transitive.sh"
FIXEOF
# Functions run by extraction, and the shapes that must NOT count: test-synth.sh
# extracts and calls fx_a (awk) and fx_c (sed); fx_b it never touches; fx_d it
# extracts and only compares; fx_e it extracts with a range that DELETES it;
# fx_f's header sits beside another range without opening one. A redirect
# target is not an extracted file. test-other.sh runs fx_b alone.
cat > "$FIX/extracted.sh" <<'FIXEOF'
#!/usr/bin/env bash
fx_a() {
  echo a
}
fx_b() {
  echo b
}
fx_c() {
  echo c
}
fx_d() {
  echo d
}
fx_e() {
  echo e
}
fx_f() {
  echo f
}
fx_g() {
  echo g
}
fx_h() {
  echo h
}
fx_i() {
  echo i
}
FIXEOF
cat > "$FIX/tests/test-other.sh" <<'FIXEOF'
#!/usr/bin/env bash
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(sed -n '/^fx_b()/,/^}/p' "$REPO_DIR/extracted.sh")"
fx_b
FIXEOF
cat > "$FIX/tests/test-synth.sh" <<'FIXEOF'
#!/usr/bin/env bash
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VAR="$REPO_DIR/var-path.sh"
BIN="$REPO_DIR/bin"
source "$REPO_DIR/sourced.sh"
bash -n "$REPO_DIR/parsed-only.sh"
shellcheck "$REPO_DIR/shellchecked.sh"
grep -q needle "$REPO_DIR/grepped.sh"
bash "$VAR" --flag
ln -sf "$REPO_DIR/aliased.sh" "$BIN/dockerish"
"$BIN/dockerish" run --rm
printf 'source %q\n' "$REPO_DIR/printf-sourced.sh" >> "$BIN/harness.sh"
bash "$BIN/harness.sh"
printf 'source %s is where it lives\n' "$REPO_DIR/printf-prose.sh" >&2
bash -c 'src="$1"; source "$src"' _ "$REPO_DIR/argv-sourced.sh"
bash -c 'source /nowhere/fixed.sh' _ "$REPO_DIR/argv-not-dragged.sh"
eval "$(awk '/^fx_a\(\) \{/,/^}$/' "$REPO_DIR/extracted.sh")"
fx_a
fn="$(sed -n '/^fx_c()/,/^}/p' "$REPO_DIR/extracted.sh")"
eval "$fn"; fx_c
[[ "$(sed -n '/^fx_d()/,/^}/p' "$REPO_DIR/extracted.sh")" == *echo* ]]
sed '/^fx_e() {/,/^}/d' "$REPO_DIR/extracted.sh" > "$REPO_DIR/../e-gone.sh"
fx_e
awk '/^fx_f\(\)/{print} /^fx_a\(\) \{/,/^}$/{print}' "$REPO_DIR/extracted.sh" > /dev/null
fx_f
sed -n '/^fx_a()/,/^}/p' "$REPO_DIR/extracted.sh" > "$REPO_DIR/redir-out.sh"
awk -v o="$REPO_DIR/v-opnd.sh" -f "$REPO_DIR/f-opnd.sh" '/^fx_a\(\) \{/,/^}$/' "$REPO_DIR/extracted.sh"
eval "$(sed '/^fx_g()/,/^}/!d' "$REPO_DIR/extracted.sh")"
fx_g
sed '/^fx_h()/,/^}/{d}' "$REPO_DIR/extracted.sh" > /dev/null
fx_h
bash -c 'source "$1"; cat <<IN
bash -c "echo inner"
IN
' _ "$REPO_DIR/argv-heredoc.sh"
awk '{ print }' "$REPO_DIR/awk-read.sh" > /dev/null
"$BASH" "$REPO_DIR/dollar-bash.sh"
"${BASH}" -e "$REPO_DIR/dollar-bash-braced.sh"
"$BASH" -n "$REPO_DIR/dollar-bash-parsed.sh"
"$BASH" -c 'source "$1"' _ "$REPO_DIR/dollar-bash-c.sh"
"$BASH" -c '
  source "$1"
' _ "$REPO_DIR/dollar-bash-ml.sh"
"${BASH}" -c '
  source "$1"
' _ "$REPO_DIR/dollar-bash-ml-braced.sh"
bash -ec 'source "$1"' _ "$REPO_DIR/opts-ec.sh"
"$BASH" -uc 'source "$1"' _ "$REPO_DIR/opts-uc.sh"
bash -c -e 'source "$1"' _ "$REPO_DIR/opts-c-e.sh"
bash -o pipefail -c 'source "$1"' _ "$REPO_DIR/opts-o-pipefail.sh"
bash -nc 'source "$1"' _ "$REPO_DIR/opts-nc.sh"
bash -o noexec -c 'source "$1"' _ "$REPO_DIR/opts-o-noexec.sh"
bash -e -c '
  source "$1"
' _ "$REPO_DIR/opts-e-c-ml.sh"
"$BASH" -o pipefail -c '
  source "$1"
' _ "$REPO_DIR/opts-o-pipefail-ml.sh"
bash -nc '
  source "$1"
' _ "$REPO_DIR/opts-nc-ml.sh"
bash -euo pipefail -c 'source "$1"' _ "$REPO_DIR/opts-euo.sh"
bash -co pipefail 'source "$1"' _ "$REPO_DIR/opts-co.sh"
bash -eo pipefail "$REPO_DIR/opts-eo-file.sh"
bash -n +n "$REPO_DIR/opts-plus-n.sh"
bash -o noexec +o noexec -c 'source "$1"' _ "$REPO_DIR/opts-plus-o-noexec.sh"
bash -norc -c 'source "$1"' _ "$REPO_DIR/opts-norc.sh"
bash --rcfile "$REPO_DIR/opts-rcfile-arg.sh" "$REPO_DIR/opts-rcfile.sh"
bash -D "$REPO_DIR/opts-D.sh"
bash -s "$REPO_DIR/opts-s.sh" < /dev/null
/bin/bash "$REPO_DIR/bin-bash.sh"
/bin/bash -c '
  source "$1"
' _ "$REPO_DIR/bin-bash-ml.sh"
bash -c 'true'; bash "$REPO_DIR/after-semi.sh"
bash -c 'true' | bash "$REPO_DIR/after-pipe.sh"
2>/dev/null bash "$REPO_DIR/redir-before.sh"
printf 'true\n' | bash; bash "$REPO_DIR/after-bare.sh"
>&2 bash "$REPO_DIR/redir-dup.sh"
2>&1 bash "$REPO_DIR/redir-dup2.sh"
bash 2>/dev/null "$REPO_DIR/redir-mid.sh"
bash -o; bash "$REPO_DIR/o-end.sh"
bash +c 'source "$1"' _ "$REPO_DIR/opts-plus-c.sh"
bash +s "$REPO_DIR/opts-plus-s.sh"
bash -e --rcfile rc "$REPO_DIR/long-after-short.sh"
bash < "$REPO_DIR/stdin.sh"
bash -s arg < "$REPO_DIR/stdin-s.sh"
bash -n < "$REPO_DIR/stdin-n.sh"
bash + "$REPO_DIR/plus-alone.sh"
bash -- - "$REPO_DIR/dashdash-dash.sh"
bash --pretty-print < "$REPO_DIR/pp-stdin.sh"
bash -e --norc "$REPO_DIR/long-norc.sh"
bash >|"$REPO_DIR/../clobber.log" "$REPO_DIR/redir-clobber.sh"
>|"$REPO_DIR/../clobber.log" bash "$REPO_DIR/redir-clobber2.sh"
bash 2>&"$fd" "$REPO_DIR/redir-dupvar.sh"
bash - 2>/dev/null "$REPO_DIR/dash-redir.sh"
GENP="$REPO_DIR/procsub-var.sh"
bash <("$GENP")
bash <&"$fd" "$REPO_DIR/redir-indup.sh"
bash >|/dev/null "$REPO_DIR/redir-clobber3.sh"
bash &>/dev/null "$REPO_DIR/amp-redir2.sh"
printf 'bash %s\n' "$REPO_DIR/printf-dup.sh" >&2
bash -c 'true' &>/dev/null "$REPO_DIR/amp-zero.sh"
echo ">"|bash "$REPO_DIR/q-gt.sh"
echo '>'|bash "$REPO_DIR/q-sq.sh"
echo a\>|bash "$REPO_DIR/q-esc.sh"
echo "<"& bash "$REPO_DIR/q-lt.sh"
echo x >''|bash "$REPO_DIR/q-open.sh"
echo "$(true)>"|bash -- "$REPO_DIR/q-dq.sh"
bash -c 'true
true'&>/dev/null "$REPO_DIR/amp-zero-ml.sh"
bash -c 'true
bash "$1"'&>/dev/null _ "$REPO_DIR/amp-argv-ml.sh"
cp "$REPO_DIR/cp-src.sh" "$BIN/cp-dst" 2>/dev/null
"$BIN/cp-dst"
cp "$REPO_DIR/cp-src2.sh" "$BIN/cp-dst2" &>/dev/null
"$BIN/cp-dst2"
cp "$REPO_DIR/cp-src3.sh" "$BIN/cp-dst3" > /dev/null
"$BIN/cp-dst3"
bash <(sed -n '/^fx_i()/,/^}/p' "$REPO_DIR/extracted.sh")
fx_i
cat > "$REPO_DIR/written-stub.sh" <<'INNER'
bash /elsewhere/heredoc-named.sh
source /elsewhere/heredoc-named.sh
INNER
read -r _x <<<word
bash "$REPO_DIR/here-after.sh"
FIXEOF
git -C "$FIX" init -q 2>/dev/null
git -C "$FIX" add -A 2>/dev/null

synth_want="$(cat <<'WANT'
after-bare.sh|EXECUTED
after-pipe.sh|EXECUTED
after-semi.sh|EXECUTED
aliased.sh|EXECUTED
amp-argv-ml.sh|EXECUTED
amp-redir2.sh|EXECUTED
amp-zero-ml.sh|NOT-EXECUTED
amp-zero.sh|NOT-EXECUTED
argv-heredoc.sh|EXECUTED
argv-not-dragged.sh|NOT-EXECUTED
argv-sourced.sh|EXECUTED
awk-read.sh|NOT-EXECUTED
bin-bash-ml.sh|EXECUTED
bin-bash.sh|EXECUTED
cp-src.sh|EXECUTED
cp-src2.sh|EXECUTED
cp-src3.sh|EXECUTED
dash-redir.sh|EXECUTED
dashdash-dash.sh|NOT-EXECUTED
dollar-bash-braced.sh|EXECUTED
dollar-bash-c.sh|EXECUTED
dollar-bash-ml-braced.sh|EXECUTED
dollar-bash-ml.sh|EXECUTED
dollar-bash-parsed.sh|NOT-EXECUTED
dollar-bash.sh|EXECUTED
extracted.sh|EXECUTED
f-opnd.sh|NOT-EXECUTED
grepped.sh|NOT-EXECUTED
here-after.sh|EXECUTED
heredoc-named.sh|NOT-EXECUTED
long-after-short.sh|NOT-EXECUTED
long-norc.sh|NOT-EXECUTED
never-mentioned.sh|NOT-EXECUTED
o-end.sh|EXECUTED
opts-D.sh|NOT-EXECUTED
opts-c-e.sh|EXECUTED
opts-co.sh|EXECUTED
opts-e-c-ml.sh|EXECUTED
opts-ec.sh|EXECUTED
opts-eo-file.sh|EXECUTED
opts-euo.sh|EXECUTED
opts-nc-ml.sh|NOT-EXECUTED
opts-nc.sh|NOT-EXECUTED
opts-norc.sh|EXECUTED
opts-o-noexec.sh|NOT-EXECUTED
opts-o-pipefail-ml.sh|EXECUTED
opts-o-pipefail.sh|EXECUTED
opts-plus-c.sh|EXECUTED
opts-plus-n.sh|EXECUTED
opts-plus-o-noexec.sh|EXECUTED
opts-plus-s.sh|NOT-EXECUTED
opts-rcfile-arg.sh|NOT-EXECUTED
opts-rcfile.sh|EXECUTED
opts-s.sh|NOT-EXECUTED
opts-uc.sh|EXECUTED
parsed-only.sh|NOT-EXECUTED
plus-alone.sh|EXECUTED
pp-stdin.sh|NOT-EXECUTED
printf-dup.sh|NOT-EXECUTED
printf-prose.sh|NOT-EXECUTED
printf-sourced.sh|EXECUTED
procsub-var.sh|EXECUTED
q-dq.sh|EXECUTED
q-esc.sh|EXECUTED
q-gt.sh|EXECUTED
q-lt.sh|EXECUTED
q-open.sh|EXECUTED
q-sq.sh|EXECUTED
redir-before.sh|EXECUTED
redir-clobber.sh|EXECUTED
redir-clobber2.sh|EXECUTED
redir-clobber3.sh|EXECUTED
redir-dup.sh|EXECUTED
redir-dup2.sh|EXECUTED
redir-dupvar.sh|EXECUTED
redir-indup.sh|EXECUTED
redir-mid.sh|EXECUTED
redir-out.sh|NOT-EXECUTED
shellchecked.sh|NOT-EXECUTED
sourced.sh|EXECUTED
stdin-n.sh|NOT-EXECUTED
stdin-s.sh|EXECUTED
stdin.sh|EXECUTED
transitive.sh|EXECUTED
v-opnd.sh|NOT-EXECUTED
var-path.sh|EXECUTED
WANT
)"
synth_got="$(FALSIFY_REPO="$FIX" FALSIFY_TESTS_DIR="$FIX/tests" bash "$DERIVE" 2>/dev/null | cut -d'|' -f1,2 | LC_ALL=C sort)"
check "the derivation resolves variables, symlinks and transitive execution, and refuses bash -n / grep / shellcheck / heredoc bodies" \
  "$synth_want" "$synth_got"

# Name the individual rules too, so a regression says WHICH resolution broke.
synth_verdict() { printf '%s' "$synth_got" | awk -F'|' -v f="$1" '$1 == f { print $2 }'; }
check "  indirection: bash \"\$VAR\" resolves to the file VAR holds" \
  "EXECUTED" "$(synth_verdict var-path.sh)"
check "  indirection: a symlink invoked under another name resolves to its target" \
  "EXECUTED" "$(synth_verdict aliased.sh)"
check "  transitivity: what an executed file itself runs is executed" \
  "EXECUTED" "$(synth_verdict transitive.sh)"
check "  bash -n is not execution" "NOT-EXECUTED" "$(synth_verdict parsed-only.sh)"
# A test that runs a file with the bash running it, as "$BASH" or "${BASH}", runs
# it as surely as with `bash`; the walker took only the literal word (TST-57), so
# such a test could not be named an oracle of what it runs.
check "  \"\$BASH\" <file> is execution, as bash <file> is" "EXECUTED" "$(synth_verdict dollar-bash.sh)"
check "  \"\${BASH}\" -e <file> is execution" "EXECUTED" "$(synth_verdict dollar-bash-braced.sh)"
check "  \"\$BASH\" -n is not execution" "NOT-EXECUTED" "$(synth_verdict dollar-bash-parsed.sh)"
check "  an argument a \"\$BASH\" -c body runs as \"\$1\" is executed" "EXECUTED" "$(synth_verdict dollar-bash-c.sh)"
check "  … and so it is when the \"\$BASH\" -c body spans lines" "EXECUTED" "$(synth_verdict dollar-bash-ml.sh)"
check "  … and when the \"\${BASH}\" -c body spans lines" "EXECUTED" "$(synth_verdict dollar-bash-ml-braced.sh)"
# bash's options are read as bash reads them (TST-58): the walker took only a -c
# standing alone and first, and the check for a body that spans lines only a -c
# in the first word, -n included.
check "  bash -ec runs its body" "EXECUTED" "$(synth_verdict opts-ec.sh)"
check "  \"\$BASH\" -uc runs its body" "EXECUTED" "$(synth_verdict opts-uc.sh)"
check "  bash -c -e runs its first operand" "EXECUTED" "$(synth_verdict opts-c-e.sh)"
check "  bash -o pipefail -c: pipefail is -o's, not a file" "EXECUTED" "$(synth_verdict opts-o-pipefail.sh)"
check "  bash -nc is not execution" "NOT-EXECUTED" "$(synth_verdict opts-nc.sh)"
check "  bash -o noexec -c is not execution" "NOT-EXECUTED" "$(synth_verdict opts-o-noexec.sh)"
check "  a bash -e -c body that spans lines is code" "EXECUTED" "$(synth_verdict opts-e-c-ml.sh)"
check "  a \"\$BASH\" -o pipefail -c body that spans lines is code" "EXECUTED" "$(synth_verdict opts-o-pipefail-ml.sh)"
check "  a bash -nc body that spans lines is not" "NOT-EXECUTED" "$(synth_verdict opts-nc-ml.sh)"
# Each o or O in a cluster takes a word, wherever it stands, if one is there;
# the later of -n and +n wins; c and s count with either sign; a long option may
# have one dash, before the first cluster only; -D, -s and --rcfile run no file
# operand; with none, or -s, bash runs what a < hands it.
check "  bash -euo pipefail -c runs its body" "EXECUTED" "$(synth_verdict opts-euo.sh)"
check "  bash -co pipefail runs the word after pipefail" "EXECUTED" "$(synth_verdict opts-co.sh)"
check "  bash -eo pipefail <file> runs the file" "EXECUTED" "$(synth_verdict opts-eo-file.sh)"
check "  bash -n +n <file> runs it" "EXECUTED" "$(synth_verdict opts-plus-n.sh)"
check "  bash -o noexec +o noexec -c runs its body" "EXECUTED" "$(synth_verdict opts-plus-o-noexec.sh)"
check "  bash -norc -c runs its body (-norc is no -n)" "EXECUTED" "$(synth_verdict opts-norc.sh)"
check "  bash --rcfile <rc> <file> runs the file" "EXECUTED" "$(synth_verdict opts-rcfile.sh)"
check "  … and not the rc file, which a shell with a file is not interactive enough to read" "NOT-EXECUTED" "$(synth_verdict opts-rcfile-arg.sh)"
check "  bash -D <file> lists its strings, running nothing" "NOT-EXECUTED" "$(synth_verdict opts-D.sh)"
check "  bash -s <word> reads the script from stdin" "NOT-EXECUTED" "$(synth_verdict opts-s.sh)"
check "  bash +c runs its body, as -c does" "EXECUTED" "$(synth_verdict opts-plus-c.sh)"
check "  bash +s <word> reads the script from stdin, as -s does" "NOT-EXECUTED" "$(synth_verdict opts-plus-s.sh)"
check "  bash -e --rcfile <rc> <file> is refused by bash: a long option after a cluster" "NOT-EXECUTED" "$(synth_verdict long-after-short.sh)"
check "  bash < <file> runs the file" "EXECUTED" "$(synth_verdict stdin.sh)"
check "  bash -s <word> < <file> runs the file" "EXECUTED" "$(synth_verdict stdin-s.sh)"
check "  bash -n < <file> does not" "NOT-EXECUTED" "$(synth_verdict stdin-n.sh)"
check "  bash + <file> runs the file: a lone + is an empty cluster" "EXECUTED" "$(synth_verdict plus-alone.sh)"
check "  bash -- - <file> runs the file named -" "NOT-EXECUTED" "$(synth_verdict dashdash-dash.sh)"
check "  bash --pretty-print < <file> only prints it" "NOT-EXECUTED" "$(synth_verdict pp-stdin.sh)"
check "  bash -e --norc <file> is refused by bash, running nothing" "NOT-EXECUTED" "$(synth_verdict long-norc.sh)"
check "  /bin/bash <file> is execution" "EXECUTED" "$(synth_verdict bin-bash.sh)"
check "  a /bin/bash -c body that spans lines is code" "EXECUTED" "$(synth_verdict bin-bash-ml.sh)"
# What follows a bash -c body and a ; or a | is a command of its own (TST-59),
# and a redirection before a command hides it no more than after it.
check "  the command after bash -c '…'; is walked" "EXECUTED" "$(synth_verdict after-semi.sh)"
check "  the command after bash -c '…' | is walked" "EXECUTED" "$(synth_verdict after-pipe.sh)"
check "  a command after a redirection is walked" "EXECUTED" "$(synth_verdict redir-before.sh)"
check "  the command after bash with no operand and a ; is walked" "EXECUTED" "$(synth_verdict after-bare.sh)"
check "  the command after bash -o and a ; is walked (-o takes no ;)" "EXECUTED" "$(synth_verdict o-end.sh)"
check "  a command after >&2 is walked" "EXECUTED" "$(synth_verdict redir-dup.sh)"
check "  a command after 2>&1 is walked" "EXECUTED" "$(synth_verdict redir-dup2.sh)"
check "  bash 2>/dev/null <file> runs the file, not the redirection" "EXECUTED" "$(synth_verdict redir-mid.sh)"
check "  bash >|<log> <file> runs the file, not the log" "EXECUTED" "$(synth_verdict redir-clobber.sh)"
check "  a command after >|<log> is walked" "EXECUTED" "$(synth_verdict redir-clobber2.sh)"
check "  bash 2>&\"\$fd\" <file> runs the file" "EXECUTED" "$(synth_verdict redir-dupvar.sh)"
check "  bash - 2>/dev/null <file> runs the file" "EXECUTED" "$(synth_verdict dash-redir.sh)"
check "  bash <(\"\$cmd\") runs the command in it" "EXECUTED" "$(synth_verdict procsub-var.sh)"
check "  bash <&\"\$fd\" <file> runs the file" "EXECUTED" "$(synth_verdict redir-indup.sh)"
check "  bash >|/dev/null <file> runs the file" "EXECUTED" "$(synth_verdict redir-clobber3.sh)"
check "  bash &>/dev/null <file> runs the file" "EXECUTED" "$(synth_verdict amp-redir2.sh)"
check "  a printf to >&2 writes no script" "NOT-EXECUTED" "$(synth_verdict printf-dup.sh)"
check "  the word after bash -c '…' &>/dev/null is its \$0, not a command" "NOT-EXECUTED" "$(synth_verdict amp-zero.sh)"
check "  a quoted > is no operator: echo \">\"|bash <file> runs it" "EXECUTED" "$(synth_verdict q-gt.sh)"
check "  … nor one in single quotes" "EXECUTED" "$(synth_verdict q-sq.sh)"
check "  … nor an escaped one" "EXECUTED" "$(synth_verdict q-esc.sh)"
check "  … nor a quoted < before an &" "EXECUTED" "$(synth_verdict q-lt.sh)"
check "  … nor a > before an empty quote: echo x >''|bash <file> runs it" "EXECUTED" "$(synth_verdict q-open.sh)"
check "  … nor a > in quotes after a \$(…)" "EXECUTED" "$(synth_verdict q-dq.sh)"
check "  &>/dev/null right after a body that spans lines leaves \$0 unrun" "NOT-EXECUTED" "$(synth_verdict amp-zero-ml.sh)"
check "  … and its arguments read" "EXECUTED" "$(synth_verdict amp-argv-ml.sh)"
check "  cp <src> <dst> 2>/dev/null copies to <dst>, not the redirection" "EXECUTED" "$(synth_verdict cp-src.sh)"
check "  … with &>/dev/null" "EXECUTED" "$(synth_verdict cp-src2.sh)"
check "  … with > /dev/null" "EXECUTED" "$(synth_verdict cp-src3.sh)"
# A here-string opens no heredoc (TST-60): what follows it is code.
check "  the line after a <<<word here-string is walked" "EXECUTED" "$(synth_verdict here-after.sh)"
check "  shellcheck is not execution" "NOT-EXECUTED" "$(synth_verdict shellchecked.sh)"
check "  a heredoc body is not code this file runs" \
  "NOT-EXECUTED" "$(synth_verdict heredoc-named.sh)"
# The two run-time shapes. Each is paired with the negative that says what the
# rule is keyed on, because a rule that fires on everything would satisfy the
# positive alone: the printf rule is keyed on the REDIRECT (the prose line
# writes the identical `source <path>` text to stderr and must not count), and
# the argv rule is keyed on the body naming its target through a VARIABLE (the
# not-dragged body names a literal path, so its own argument is just an
# argument).
check "  a path printf'd into a file as a source line is executed" \
  "EXECUTED" "$(synth_verdict printf-sourced.sh)"
check "  the same text printf'd to stderr is prose, not a script" \
  "NOT-EXECUTED" "$(synth_verdict printf-prose.sh)"
check "  an argument a bash -c body runs as \"\$1\" is executed" \
  "EXECUTED" "$(synth_verdict argv-sourced.sh)"
check "  a bash -c body that names its target literally does not drag its arguments in" \
  "NOT-EXECUTED" "$(synth_verdict argv-not-dragged.sh)"
# Extraction (GAP-3): an awk or sed range from `^name()` to `^}` pulls a
# function out to run it. Keyed on the RANGE: a plain awk read of a file is text.
check "  a function extracted by an awk or sed range is executed" \
  "EXECUTED" "$(synth_verdict extracted.sh)"
check "  a plain awk read of a file is not" "NOT-EXECUTED" "$(synth_verdict awk-read.sh)"
check "  a redirect target of an extraction is not an extracted file" "NOT-EXECUTED" "$(synth_verdict redir-out.sh)"
check "  an awk -v value is not an extracted file" "NOT-EXECUTED" "$(synth_verdict v-opnd.sh)"
check "  an awk -f program file is not an extracted file" "NOT-EXECUTED" "$(synth_verdict f-opnd.sh)"
check "  a bash -c body's argument survives a heredoc inside the body" "EXECUTED" "$(synth_verdict argv-heredoc.sh)"
synth_ev="$(FALSIFY_REPO="$FIX" FALSIFY_TESTS_DIR="$FIX/tests" bash "$DERIVE" --evidence 2>/dev/null)"
synth_fns="$(awk -F'|' '$1 == "extracted.sh" && $2 == "test-synth.sh" && $4 == "extract" { print $6 }' <<<"$synth_ev" | tr ',' '\n' | sort -u | tr '\n' ' ')"
# fx_i is extracted inside a bash <(…): the ( of a process substitution is
# no >&N, and sed after it is a command (TST-59).
check "  test-synth.sh is credited with exactly the functions it extracts AND calls (not one only read, deleted, or beside a range)" \
  "fx_a fx_c fx_g fx_i " "$synth_fns"
grep -qE '^extracted\.sh\|test-synth\.sh\|tests/test-synth\.sh:[0-9]+\|extract\|.*\|fx_a$' <<<"$synth_ev" \
  && pass "  … and the evidence names the extracted function" \
  || fail "  … and the evidence names the extracted function: $(grep extract <<<"$synth_ev")"
# What an extracted-only target may be: EXECUTED-PARTIAL, naming only functions
# one of its oracles extracts (or runs whole).
synth_conf() { printf '%s\n' "$2" > "$FIX/$1.conf"
  FALSIFY_REPO="$FIX" FALSIFY_TESTS_DIR="$FIX/tests" bash "$DERIVE" --check "$FIX/$1.conf" 2>&1; }
synth_rows='aliased.sh|EXECUTED-WHOLE|test-synth.sh
argv-not-dragged.sh|GREPPED-ONLY|-
argv-sourced.sh|EXECUTED-WHOLE|test-synth.sh
awk-read.sh|GREPPED-ONLY|-
dollar-bash.sh|EXECUTED-WHOLE|test-synth.sh
dollar-bash-braced.sh|EXECUTED-WHOLE|test-synth.sh
dollar-bash-parsed.sh|GREPPED-ONLY|-
dollar-bash-c.sh|EXECUTED-WHOLE|test-synth.sh
dollar-bash-ml.sh|EXECUTED-WHOLE|test-synth.sh
dollar-bash-ml-braced.sh|EXECUTED-WHOLE|test-synth.sh
opts-ec.sh|EXECUTED-WHOLE|test-synth.sh
opts-uc.sh|EXECUTED-WHOLE|test-synth.sh
opts-c-e.sh|EXECUTED-WHOLE|test-synth.sh
opts-o-pipefail.sh|EXECUTED-WHOLE|test-synth.sh
opts-e-c-ml.sh|EXECUTED-WHOLE|test-synth.sh
opts-o-pipefail-ml.sh|EXECUTED-WHOLE|test-synth.sh
opts-nc.sh|GREPPED-ONLY|-
opts-o-noexec.sh|GREPPED-ONLY|-
opts-nc-ml.sh|GREPPED-ONLY|-
opts-euo.sh|EXECUTED-WHOLE|test-synth.sh
opts-co.sh|EXECUTED-WHOLE|test-synth.sh
opts-eo-file.sh|EXECUTED-WHOLE|test-synth.sh
opts-plus-n.sh|EXECUTED-WHOLE|test-synth.sh
opts-plus-o-noexec.sh|EXECUTED-WHOLE|test-synth.sh
opts-norc.sh|EXECUTED-WHOLE|test-synth.sh
opts-rcfile.sh|EXECUTED-WHOLE|test-synth.sh
bin-bash.sh|EXECUTED-WHOLE|test-synth.sh
bin-bash-ml.sh|EXECUTED-WHOLE|test-synth.sh
after-semi.sh|EXECUTED-WHOLE|test-synth.sh
after-pipe.sh|EXECUTED-WHOLE|test-synth.sh
redir-before.sh|EXECUTED-WHOLE|test-synth.sh
q-open.sh|EXECUTED-WHOLE|test-synth.sh
q-dq.sh|EXECUTED-WHOLE|test-synth.sh
q-gt.sh|EXECUTED-WHOLE|test-synth.sh
q-sq.sh|EXECUTED-WHOLE|test-synth.sh
q-esc.sh|EXECUTED-WHOLE|test-synth.sh
q-lt.sh|EXECUTED-WHOLE|test-synth.sh
amp-argv-ml.sh|EXECUTED-WHOLE|test-synth.sh
cp-src.sh|EXECUTED-WHOLE|test-synth.sh
cp-src2.sh|EXECUTED-WHOLE|test-synth.sh
cp-src3.sh|EXECUTED-WHOLE|test-synth.sh
procsub-var.sh|EXECUTED-WHOLE|test-synth.sh
redir-indup.sh|EXECUTED-WHOLE|test-synth.sh
redir-clobber3.sh|EXECUTED-WHOLE|test-synth.sh
amp-redir2.sh|EXECUTED-WHOLE|test-synth.sh
redir-clobber.sh|EXECUTED-WHOLE|test-synth.sh
redir-clobber2.sh|EXECUTED-WHOLE|test-synth.sh
redir-dupvar.sh|EXECUTED-WHOLE|test-synth.sh
dash-redir.sh|EXECUTED-WHOLE|test-synth.sh
plus-alone.sh|EXECUTED-WHOLE|test-synth.sh
here-after.sh|EXECUTED-WHOLE|test-synth.sh
dashdash-dash.sh|GREPPED-ONLY|-
pp-stdin.sh|GREPPED-ONLY|-
long-norc.sh|GREPPED-ONLY|-
after-bare.sh|EXECUTED-WHOLE|test-synth.sh
redir-dup.sh|EXECUTED-WHOLE|test-synth.sh
redir-dup2.sh|EXECUTED-WHOLE|test-synth.sh
redir-mid.sh|EXECUTED-WHOLE|test-synth.sh
o-end.sh|EXECUTED-WHOLE|test-synth.sh
opts-plus-c.sh|EXECUTED-WHOLE|test-synth.sh
stdin.sh|EXECUTED-WHOLE|test-synth.sh
stdin-s.sh|EXECUTED-WHOLE|test-synth.sh
opts-plus-s.sh|GREPPED-ONLY|-
long-after-short.sh|GREPPED-ONLY|-
stdin-n.sh|GREPPED-ONLY|-
opts-D.sh|GREPPED-ONLY|-
opts-s.sh|GREPPED-ONLY|-
opts-rcfile-arg.sh|GREPPED-ONLY|-
grepped.sh|GREPPED-ONLY|-
heredoc-named.sh|GREPPED-ONLY|-
never-mentioned.sh|GREPPED-ONLY|-
parsed-only.sh|GREPPED-ONLY|-
printf-prose.sh|GREPPED-ONLY|-
printf-dup.sh|GREPPED-ONLY|-
amp-zero.sh|GREPPED-ONLY|-
amp-zero-ml.sh|GREPPED-ONLY|-
printf-sourced.sh|EXECUTED-WHOLE|test-synth.sh
redir-out.sh|GREPPED-ONLY|-
v-opnd.sh|GREPPED-ONLY|-
f-opnd.sh|GREPPED-ONLY|-
argv-heredoc.sh|EXECUTED-WHOLE|test-synth.sh
shellchecked.sh|GREPPED-ONLY|-
sourced.sh|EXECUTED-WHOLE|test-synth.sh
transitive.sh|EXECUTED-WHOLE|test-synth.sh
var-path.sh|EXECUTED-WHOLE|test-synth.sh'
out="$(synth_conf p-ok "$synth_rows
extracted.sh|EXECUTED-PARTIAL|test-synth.sh|fx_a,fx_c")"
grep -q ' 0 problem(s)' <<<"$out" \
  && pass "an EXECUTED-PARTIAL row naming the extracted functions passes the gate" \
  || fail "an EXECUTED-PARTIAL row naming the extracted functions passes the gate: $out"
out="$(synth_conf p-bad "$synth_rows
extracted.sh|EXECUTED-PARTIAL|test-synth.sh|fx_a,fx_b")"
grep -q 'names function fx_b, which none of its oracles runs' <<<"$out" \
  && pass "a function no oracle extracts or runs is refused, by name" \
  || fail "a function no oracle extracts or runs is refused, by name: $out"
out="$(synth_conf p-whole "$synth_rows
extracted.sh|EXECUTED-WHOLE|test-synth.sh")"
grep -q 'extracted.sh is EXECUTED-WHOLE, but its oracles only extract functions from it' <<<"$out" \
  && pass "EXECUTED-WHOLE for a file the oracles only extract from is refused" \
  || fail "EXECUTED-WHOLE for a file the oracles only extract from is refused: $out"
for rd in fx_d fx_e fx_f fx_h; do
  out="$(synth_conf "p-$rd" "$synth_rows
extracted.sh|EXECUTED-PARTIAL|test-synth.sh|fx_a,$rd")"
  grep -q "names function $rd, which none of its oracles runs" <<<"$out" \
    && pass "a function only read, deleted or beside a range ($rd) is not one the oracle runs" \
    || fail "a function only read, deleted or beside a range ($rd) passed the gate: $out"
done
out="$(synth_conf p-member "$synth_rows
extracted.sh|EXECUTED-PARTIAL|test-synth.sh,test-other.sh|fx_a")"
grep -q 'names oracle test-other.sh, which runs none of the functions the row lists' <<<"$out" \
  && pass "an oracle in the set that runs none of the listed functions is refused" \
  || fail "an oracle in the set that runs none of the listed functions is refused: $out"
out="$(synth_conf p-name "$synth_rows
extracted.sh|EXECUTED-PARTIAL|test-synth.sh|fx_a,fx.c")"
grep -q 'names "fx.c", which is not a function name' <<<"$out" \
  && pass "a function field that is not a name is refused" \
  || fail "a function field that is not a name is refused: $out"

# ── 10. The map is the tier inventory: every in-scope candidate has a row ─────
n_cand="$(grep -c . "$DERIVED")"
n_rows="$(bash "$DERIVE" --rows "$CONF" | grep -c .)"
check "every in-scope candidate has exactly one row in targets.conf" "$n_cand" "$n_rows"

active_rows="$(grep -cE '^[^#[:space:]]' "$CONF")"
[[ "$active_rows" -ge 1 ]] \
  && pass "targets.conf has $active_rows uncommented row(s) for tests/falsify/run.sh to read" \
  || fail "targets.conf has no uncommented rows — the tier would mutate nothing"

# ── no ORACLE may print the token a failure is detected by ───────────────────
# run.sh decides a mutant was noticed with
#
#   grep -qE '(^|[[:space:]])FAIL:' "$out"
#
# deliberately loose, so an indented FAIL: from a nested runner still counts. The
# cost of that looseness is that an oracle which merely MENTIONS the token in
# passing output is read as having failed — and on the PRISTINE tree that means
# "baseline not green", which skips the whole target. Thirteen mutants stopped
# being measured on 2026-08-23 because an assertion in tests/test-portability.sh
# read "…attach them to the FAIL: they explain". The run said so (SKIPPED,
# UNATTEMPTED|1|13|264, exit 1) — but only if somebody noticed 251 was not 264.
#
# Checked for ORACLES only. tests/test-falsify-run.sh names the token in three
# assertions and is entitled to: it is nobody's oracle, so it poisons nothing.
oracle_poison=""
while IFS='|' read -r _t _kind orc _rest; do
  case "$_t" in ''|'#'*) continue ;; esac
  [[ -n "$orc" ]] || continue
  # `local` is invalid outside a function; this block runs at file scope.
  saved_ifs="$IFS"; IFS=','
  for o in $orc; do
    IFS="$saved_ifs"
    [[ -f "$REPO_DIR/tests/$o" ]] || continue
    if grep -qE '(pass|fail|check|h_pass|h_fail|h_check) "[^"]*[[:space:]]FAIL:' "$REPO_DIR/tests/$o"; then
      oracle_poison="${oracle_poison:+$oracle_poison }$o"
    fi
  done
  IFS="$saved_ifs"
done < "$CONF"
if [[ -z "$oracle_poison" ]]; then
  pass "no oracle prints a whitespace-prefixed FAIL: in its own assertion text"
else
  fail "no oracle prints a whitespace-prefixed FAIL: in its own assertion text — $oracle_poison"
fi

printf '\n%d failure(s)\n' "$fails"; exit "$fails"
