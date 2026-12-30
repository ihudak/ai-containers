#!/usr/bin/env bash
# Hermetic tests for verify-on-host.sh's EXIT STATUS.
#
# Why this file exists, precisely: verify-on-host.sh was written as a
# human-read diagnostic and later wired into nightly CI as a gate
# (`PHASES="1 2 3" bash ./verify-on-host.sh`). It recorded failures by printing
# "BUILD FAILED" and then exited 0 — from its first day in CI, in both repos, the
# packages job passed unconditionally and could not have done otherwise. Nobody
# knew whether those phases were green, because the job was structurally
# incapable of saying they were not.
#
# That history is why the failure ledger (phase_fail/FAILED_PHASES/RESULT:/exit 1)
# exists and why this file exists to hold the line on it. The phases that history
# refers to (1, 2, 3) are gone for good — Increment 3 moved what they checked
# into the packages tier of the runtime integration corpus, and those numbers
# must never be reused (see verify-on-host.sh's own header). Increment 4 added
# phases 5 (the hermetic suite + schema gate) and 7 (lint, shellcheck gating), so
# this file now tests Phase 4, Phase 5, Phase 7 and the verdict mechanism itself
# — including, again, whether one failing phase can hide another, which phases 5
# and 7 make possible to demonstrate again (see the dedicated block below).
#
# Everything here is fake: a stub repo, a stub `docker`, a stub `shellcheck`, and
# stubs for tests/integration/run.sh, tests/run-all.sh, check-sandbox-version.sh
# and tests/bash-dialect-lint.sh. No daemon, no image, no network — none of the
# stubs literally executes the command it stands in for; each is a canned exit
# code so the pass/fail PATH through verify-on-host.sh is what gets exercised,
# not a real build or a real container.
#
# The last test is the load-bearing one. It strips the verdict block back out and
# requires the SAME failing scenario to exit 0, which is the only way to know the
# tests above are discriminating rather than agreeing with a script that cannot
# fail. Without it this file would have passed against the broken original.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant, like run.sh, lib.sh and the script under test: upstream keeps
# the engine beside tests/, mgd-ai-containers keeps it in base/. One copy of this
# file serves both, which is the property that lets the two stay byte-identical.
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/verify-on-host.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
VERIFY="$ENGINE_DIR/verify-on-host.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Removed only by this process: p_timeout's children inherit the trap
# (tests/test-exit-trap-ownership.sh).
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT
# Spelled as `cd … && pwd` spells it (bugs review TST-51): the scripts under
# test name paths that way, which resolves `.`, `..` and a doubled `/`, so a
# TMPDIR holding one left every expected path spelled apart from the printed
# one. Links are kept, so a symlinked TMPDIR is still one.
_tmp_spelled="$(cd "$TMP" && pwd)" && [[ -n "$_tmp_spelled" ]] \
  || { printf 'SCAFFOLD-FAILED: cannot enter %s\n' "$TMP"; exit 1; }
TMP="$_tmp_spelled"
# Every git this file runs reads only the configuration files it makes, none of
# yours (bugs review TST-68): a `commit.gpgsign` there failed the stub repository's
# commit, and `worktree.useRelativePaths` the worktree scenarios.
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1
: > "$GIT_CONFIG_GLOBAL"

[[ -f "$VERIFY" ]] || { fail "verify-on-host.sh not found at $VERIFY"; exit 1; }
bash -n "$VERIFY" && pass "verify-on-host.sh bash -n" || fail "verify-on-host.sh bash -n"

# ── Static checks: the phase selection wiring ───────────────────────────────────
# The default selection must name every phase this script has. A local layer
# nobody selects is not a local layer — which is why Phase 6 joined the default
# the moment it existed rather than being opt-in. One exception came later, on
# measurement: on macOS an unset PHASES leaves 6 out and says how to ask for it
# (feature-gaps review GAP-32), checked by effect near the end of this file.
#
# Both literals are pinned, and that is the point: 6 was RESERVED and kept out
# of VALID_PHASES so that naming it early failed loudly. Adding the phase had to
# fail here first, and it did — these two assertions are the ones that caught it.
grep -qE 'PHASES="\$\{PHASES:-4 5 6 7\}"' "$VERIFY" \
  && pass "PHASES defaults to every phase (4 5 6 7; on macOS 4 5 7, checked below)" \
  || fail "PHASES defaults to every phase (4 5 6 7; on macOS 4 5 7, checked below)"
grep -qE '^VALID_PHASES="0 4 5 6 7"' "$VERIFY" \
  && pass "VALID_PHASES names 0 4 5 6 7" || fail "VALID_PHASES names 0 4 5 6 7"

# Every phase must record through phase_fail — the founding defect was a phase
# that failed while the script exited 0.
for p in 5 7; do
  if awk -v p="$p" '$0 ~ "PHASE "p" —" {g=1} g && /phase_fail '"$p"'/ {found=1} END{exit !found}' "$VERIFY"; then
    pass "phase $p records through phase_fail"
  else
    fail "phase $p records through phase_fail — a failure there would exit 0"
  fi
done

# ── Shared stub-repo machinery ───────────────────────────────────────────────
# tests/lib-verify-repo.sh builds the stub docker/shellcheck binaries and the
# mk_repo()/run_verify() functions used by every test below. It is also used
# by tests/test-layer-containment.sh's effect-based local-layer containment
# check (Task 6 fix round 1) — one shared copy of the stub repo, not two
# independently-maintained ones. That file's header documents the WITNESS_LOG
# contract added for that use; nothing below in THIS file reads WITNESS_LOG,
# but every stub still writes to it as a side effect.
# shellcheck disable=SC2034  # consumed by lib-layer-checks.sh, which reads it after this file sources it
LAYER_CHECKS_CONF="$REPO_DIR/tests/layer-checks.conf"
# shellcheck source=lib-layer-checks.sh
source "$REPO_DIR/tests/lib-layer-checks.sh"
# shellcheck source=lib-verify-repo.sh
source "$REPO_DIR/tests/lib-verify-repo.sh"

expect_rc() {  # $1=label $2=expected $3=actual
  if [[ "$3" == "$2" ]]; then
    pass "$1"
  else
    fail "$1 — expected exit $2, got $3"
    tail -12 "$TMP/out.log" | sed 's/^/       /'
  fi
}

# ── Not an engine directory: refused before any phase ─────────────────────────
# The script needs build.sh AND sandbox.conf where it runs; a tree with only
# one of them is no ai-containers checkout (mgd-ai-containers keeps both in
# base/), and it says so with exit 2 rather than running phases against it.
r="$(mk_repo 0)"
rm -f "$r/sandbox.conf"
rc="$(run_verify "$r" 0)"
if [[ "$rc" == 2 ]] && grep -qF 'run this from an ai-containers checkout' "$TMP/out.log"; then
  pass "a tree with build.sh but no sandbox.conf is refused with exit 2, naming why"
else
  fail "a tree with build.sh but no sandbox.conf is refused with exit 2, naming why -- rc=$rc, $(head -2 "$TMP/out.log" | tr '\n' ' ')"
fi

# ── A phase that fails must make the script fail ───────────────────────────────
r="$(CORPUS_RC=1 mk_repo 0)"
expect_rc "phase 4: a failing corpus exits non-zero" 1 "$(run_verify "$r" 4)"
grep -q 'RESULT: FAILED' "$TMP/out.log" \
  && pass "phase 4: verdict line says FAILED" \
  || fail "phase 4: verdict line says FAILED"
grep -q 'PHASE 4 FAILED' "$TMP/out.log" \
  && pass "phase 4: names the phase that failed" \
  || fail "phase 4: names the phase that failed"

# ── A phase that passes must NOT make it fail ──────────────────────────────────
# The other half of the property. A script hard-wired to exit 1 would satisfy
# every assertion above and be just as useless.
r="$(mk_repo 0)"
expect_rc "phase 4: a passing corpus exits 0" 0 "$(run_verify "$r" 4)"
grep -q 'RESULT: PASSED' "$TMP/out.log" \
  && pass "phase 4: verdict line says PASSED" \
  || fail "phase 4: verdict line says PASSED"

# ── A failure is recorded and reported by the verdict, not just by exiting ─────
# The ledger existed to report every failure instead of stopping at the first.
# HISTORICAL NOTE, corrected: this comment used to say Phase 4 was "the only
# selectable, ledger-tracked phase left in the script", so the cross-phase "one
# broken phase never hides another" property — the ledger's FOUNDING purpose —
# had no second phase left to demonstrate it against, and this block could only
# re-check the single-phase mechanism (a recorded failure reaches the summary
# with its phase number). That was true only because Increment 3 had removed
# phases 1-3 and left just one. Increment 4 added phases 5 and 7, so the
# cross-phase demonstration is possible again — restored in the dedicated block
# immediately below, not folded in here, so each keeps testing one thing.
r="$(CORPUS_RC=1 mk_repo 0)"
rc="$(run_verify "$r" 4)"
expect_rc "phase 4 fails: still exits 1" 1 "$rc"
n="$(grep -c '^\[host-verify\]   phase 4:' "$TMP/out.log")"
if [[ "$n" -eq 1 ]]; then
  pass "the failure reaches the summary with its phase number"
else
  fail "the failure reaches the summary with its phase number — got $n"
  sed -n '/RESULT:/,$p' "$TMP/out.log" | sed 's/^/       /'
fi

# ── RESTORED: two phases failing in the same run must BOTH be named ────────────
# This is the demonstration the comment above used to say was lost. Phase 5
# (via SUITE_RC) and Phase 7 (via DIALECT_RC) are made to fail independently,
# together, so the founding property — one broken phase does not hide another —
# has a real cross-phase case again, not just the single-phase mechanism check
# above. PHASES="5 7" deliberately excludes Phase 4, so CORPUS_RC is irrelevant
# here and only these two are in play.
r="$(SUITE_RC=1 DIALECT_RC=1 mk_repo 0)"
rc="$(run_verify "$r" "5 7")"
expect_rc "phase 5 and phase 7 can fail in the same run" 1 "$rc"
grep -q 'PHASE 5 FAILED' "$TMP/out.log" \
  && pass "both-failing run: names phase 5" \
  || fail "both-failing run: names phase 5"
grep -q 'PHASE 7 FAILED' "$TMP/out.log" \
  && pass "both-failing run: names phase 7" \
  || fail "both-failing run: names phase 7"
n5="$(grep -c '^\[host-verify\]   phase 5:' "$TMP/out.log")"
n7="$(grep -c '^\[host-verify\]   phase 7:' "$TMP/out.log")"
if [[ "$n5" -eq 1 && "$n7" -eq 1 ]]; then
  pass "RESULT: FAILED summary names BOTH phase 5 and phase 7, not just the first"
else
  fail "RESULT: FAILED summary names BOTH phase 5 and phase 7 — got phase5=$n5 phase7=$n7"
  sed -n '/RESULT:/,$p' "$TMP/out.log" | sed 's/^/       /'
fi
grep -q 'RESULT: FAILED — 2 phase(s)' "$TMP/out.log" \
  && pass "verdict counts exactly 2 failed phases, not 1" \
  || fail "verdict counts exactly 2 failed phases, not 1"

# ── Phase 0 demands a daemon ONLY for the phases that need one ────────────────
# It used to demand one always, so `PHASES=6` exited 1 without Docker to do work
# that has no container in it. That is not a technicality: Phase 6 takes hours,
# over twelve on macOS (GAP-32), and the obvious way to give it the whole machine is
# to stop the VM holding 12 vCPUs and 36 GiB -- which the old check turned into
# an immediate exit 1. Both directions are asserted, because a gate that never
# fires and a gate that always fires are equally useless.
r="$(mk_repo 0)"
rc="$(DOCKER_INFO_RC=1 run_verify "$r" 6 DOCKER_INFO_RC=1)"
if grep -q 'docker daemon:    UNREACHABLE' "$TMP/out.log"; then
  pass "phase 0: an unreachable daemon is NOT fatal when PHASES selects none that need it"
else
  fail "phase 0: an unreachable daemon is NOT fatal for PHASES=6 — got rc=$rc"
  sed -n '1,12p' "$TMP/out.log" | sed 's/^/       /'
fi
grep -q 'PHASE 6' "$TMP/out.log" \
  && pass "  … and the selected phase actually ran" \
  || fail "  … and the selected phase actually ran — it exited at the banner"

# The other direction: 4 and 5 DO need it, and must still stop.
rc="$(DOCKER_INFO_RC=1 run_verify "$r" 5 DOCKER_INFO_RC=1)"
expect_rc "phase 0: an unreachable daemon IS fatal when PHASES selects one that needs it" 1 "$rc"
grep -q 'FATAL: docker daemon unreachable' "$TMP/out.log" \
  && pass "  … and says which phases need it" \
  || fail "  … and says which phases need it"

# ── Phase 4's runner, and what a failed corpus prints ─────────────────────────
# A runner that is missing is a recorded failure; one that is there but not
# executable is still run, with bash. With colima on PATH, Phase 0 reports its
# status and a failed corpus names the Colima VM's remediation. The colima stub
# is first on PATH for that run only, so the host's own colima, or its absence,
# decides nothing.
cl_bin="$TMP/clbin"; mkdir -p "$cl_bin"
printf '#!/usr/bin/env bash\necho "stub-colima $*"\n' > "$cl_bin/colima" && chmod +x "$cl_bin/colima" \
  || { printf 'SCAFFOLD-FAILED: colima stub\n'; exit 1; }
r="$(CORPUS_RC=1 mk_repo 0)"
rc="$(run_verify "$r" 4 PATH="$cl_bin:$TMP/bin:$PATH")"
if [[ "$rc" == 1 ]] && grep -qF 'colima status:    stub-colima status' "$TMP/out.log" \
   && grep -qF "ipset/NFLOG need the Colima VM's kernel modules" "$TMP/out.log"; then
  pass "phase 4: with colima on PATH, Phase 0 reports its status and a failed corpus names the Colima VM"
else
  fail "phase 4: with colima on PATH, Phase 0 reports its status and a failed corpus names the Colima VM -- rc=$rc, $(grep -iE 'colima|ipset' "$TMP/out.log" | head -3 | tr '\n' ' ')"
fi
r="$(mk_repo 0)"
rm -f "$r/tests/integration/run.sh"
rc="$(run_verify "$r" 4)"
if [[ "$rc" == 1 ]] && grep -qF 'run.sh not found — the corpus did not run' "$TMP/out.log"; then
  pass "phase 4: a missing runner fails the phase, naming it"
else
  fail "phase 4: a missing runner fails the phase, naming it -- rc=$rc, $(grep -E 'PHASE 4|run\.sh' "$TMP/out.log" | tail -2 | tr '\n' ' ')"
fi
r="$(mk_repo 0)"
chmod a-x "$r/tests/integration/run.sh"
rc="$(run_verify "$r" 4)"
if [[ "$rc" == 0 ]] && grep -qF 'PHASE 4 exit: 0' "$TMP/out.log"; then
  pass "phase 4: a runner that is not executable is still run, with bash"
else
  fail "phase 4: a runner that is not executable is still run, with bash -- rc=$rc, $(grep -E 'PHASE 4|run\.sh' "$TMP/out.log" | tail -2 | tr '\n' ' ')"
fi

# ── shellcheck missing from PATH must fail the phase, not silently skip it ─────
# Phase 7's shellcheck sub-check is gated on `command -v shellcheck`. Bypasses
# run_verify()'s PATH (which always prepends the stub shellcheck) with a
# PATH built from scratch, so this exercises the ELSE branch none of the
# tests above ever reach.
#
# CAUGHT BUG, second version: an earlier version of this block prepended a
# no-shellcheck dir but left the rest of the inherited $PATH attached, so a
# real shellcheck later in $PATH was still reachable — passed the exit-code
# assertion but failed the message assertion. The FIX for that (filtering out
# every PATH component that resolves a real shellcheck) was itself wrong in a
# way only CI exposed: GitHub Actions' ubuntu-latest runner ships shellcheck
# pre-installed in /usr/bin, the SAME directory as bash/git/coreutils, so
# filtering out "any dir containing shellcheck" also filtered out bash, git,
# sed and everything else those directories provide. With PATH left holding
# only the docker stub's directory, `docker`'s own `#!/usr/bin/env bash`
# shebang could not resolve "bash" via env's PATH lookup, and the whole run
# died with exit 127 ("bash: command not found") — a PATH self-inflicted
# wound, not a signal about shellcheck, and it never reproduced on a host
# (this repo's dev machines, macOS) where shellcheck lives in its own
# directory (e.g. Homebrew's, or a lone ~/.local/bin) separate from
# coreutils. Reproduced locally by copying git/bash/sed/shellcheck into one
# shared directory and confirming the same exit 127.
#
# The fix: stop filtering the INHERITED PATH by directory at all — build a
# hermetic PATH from scratch, symlinking in exactly the external tools
# verify-on-host.sh's phases 0 and 7 need (resolved via `command -v` against
# whatever PATH this test itself is running under), and never linking the
# checker binary in. This is correct regardless of whether the host has a
# real shellcheck, and regardless of which directory it lives in: shellcheck
# is excluded by simply never being one of the tools copied in, not by
# guessing at and excising directories.
#
# `sort` was missing from that list until GAP-2's activation of this script:
# Phase 7's file list is `git ls-files … | sort -u`, so here it was empty,
# Phase 7 failed "bash -n parsed no files" as well, and the exit status this
# block asserts had two causes. Found by a mutant that turns an empty list
# into an endless loop, which hung here before the scenario that kills it.
mkdir -p "$TMP/bin-no-shellcheck" "$TMP/hermetic-tools"
cp "$TMP/bin/docker" "$TMP/bin-no-shellcheck/docker"
for _tool in bash git sed grep awk cut tr head wc uname xargs printf cat mkdir rm chmod mktemp sort; do
  _real_tool_path="$(command -v "$_tool" 2>/dev/null)" || continue
  ln -sf "$_real_tool_path" "$TMP/hermetic-tools/$_tool"
done
no_sc_path="$TMP/bin-no-shellcheck:$TMP/hermetic-tools"
r="$(mk_repo 0)"
PATH="$no_sc_path" REPO="$r" PHASES=7 bash "$r/verify-on-host.sh" \
  > "$TMP/out.log" 2>&1
expect_rc "shellcheck missing from PATH fails phase 7, not a silent skip" 1 "$?"
grep -q 'shellcheck not installed' "$TMP/out.log" \
  && pass "names the reason: shellcheck not installed" \
  || fail "names the reason: shellcheck not installed"
if grep -q 'parsed [1-9][0-9]* script(s)' "$TMP/out.log" && ! grep -q 'parsed no files' "$TMP/out.log"; then
  pass "with shellcheck missing, Phase 7 still parses the scripts, so the failure is shellcheck's alone"
else
  fail "with shellcheck missing, Phase 7 still parses the scripts, so the failure is shellcheck's alone"
fi

# ── Phase 5's schema gate must fail loudly with no usable BASE_REF ─────────────
# The gate's own default (BASE_REF=HEAD) is a silent no-op once a change is
# committed: the working tree and HEAD are then identical, so nothing looks
# removed. verify-on-host.sh must resolve a REAL base (merge-base against
# origin/main, else HEAD^) before invoking the gate, and phase_fail loudly if
# NEITHER resolves — handing the gate an unusable ref instead would not fail
# either: check-sandbox-version.sh itself treats an unresolvable ref as "no
# sandbox.conf at that ref, nothing to compare" and exits 0, which is the
# exact silent pass this relocates the risk of, one level down.
#
# mk_repo's second argument (0) skips stamping refs/remotes/origin/main, and
# the stub repo's single "stub" commit has no parent, so HEAD^ does not
# resolve either — the "no usable base at all" case.
r="$(mk_repo 0 0)"
: > "$WITNESS_LOG"
rc="$(run_verify "$r" 5)"
expect_rc "phase 5 fails when the schema gate has no usable BASE_REF" 1 "$rc"
grep -q 'no usable BASE_REF' "$TMP/out.log" \
  && pass "names the reason: no usable BASE_REF" \
  || fail "names the reason: no usable BASE_REF"
grep -q 'STUB:check-sandbox-version\.sh' "$WITNESS_LOG" \
  && fail "check-sandbox-version.sh ran despite no usable BASE_REF — should have been skipped, not handed an unusable ref" \
  || pass "check-sandbox-version.sh is never invoked without a usable BASE_REF"

# The other half: mk_repo's DEFAULT repo models a normal checkout sitting on
# main — origin/main stamped at HEAD, and a parent commit behind it. The gate
# still genuinely runs and phase 5 still passes; this file must not have become
# impossible to pass.
#
# AND IT MUST NOT RUN WITH BASE_REF=HEAD, which is the assertion this block was
# missing and the reason the defect survived. Until 2026-08-19 this said "the
# origin/main ref stamped at HEAD DOES have a usable base" — it does not. On
# main, merge-base(HEAD, origin/main) IS HEAD, so the gate was handed HEAD,
# compared a commit against an identical working tree, found nothing removed and
# printed OK. Running and checking are different things, and only "STUB:…" was
# ever asserted, so the test agreed the whole time. Observed live on a host run
# before it was fixed: `schema gate diffing sandbox.conf against aeb1421…` with
# aeb1421 == HEAD. Backlog F44.
r="$(mk_repo 0)"
: > "$WITNESS_LOG"
rc="$(run_verify "$r" 5)"
expect_rc "phase 5 passes when a usable BASE_REF exists (origin/main)" 0 "$rc"
grep -q 'STUB:check-sandbox-version\.sh' "$WITNESS_LOG" \
  && pass "schema gate genuinely ran with a usable BASE_REF" \
  || fail "schema gate genuinely ran with a usable BASE_REF"

gate_head="$(git -C "$r" rev-parse HEAD 2>/dev/null || true)"
gate_parent="$(git -C "$r" rev-parse HEAD^ 2>/dev/null || true)"
gate_ref="$(sed -n 's/^STUB-BASEREF:check-sandbox-version\.sh //p' "$WITNESS_LOG" | tail -1)"
# The fixture's own premise first, so the two assertions below cannot pass by
# both values being empty.
if [[ -n "$gate_head" && -n "$gate_parent" && "$gate_head" != "$gate_parent" ]]; then
  pass "the stub repo has a parent commit distinct from HEAD (the fixture can tell the two apart)"
else
  fail "the stub repo has a parent commit distinct from HEAD — head='$gate_head' parent='$gate_parent'; the BASE_REF assertions below would prove nothing"
fi
if [[ -n "$gate_ref" ]]; then
  pass "the schema gate recorded the BASE_REF it was handed ($gate_ref)"
else
  fail "the schema gate recorded the BASE_REF it was handed — no STUB-BASEREF line, so the assertion below cannot fail"
fi
if [[ "$gate_ref" != "$gate_head" ]]; then
  pass "the schema gate is never handed BASE_REF=HEAD (it would compare a commit to itself)"
else
  fail "the schema gate was handed BASE_REF=HEAD ($gate_ref) — it compared HEAD's sandbox.conf against an identical working tree and reported OK, verifying nothing"
fi
if [[ "$gate_ref" == "$gate_parent" ]]; then
  pass "the schema gate fell back to HEAD^ when origin/main is HEAD"
else
  fail "the schema gate fell back to HEAD^ when origin/main is HEAD — want '$gate_parent', got '$gate_ref'"
fi

# ── mk_repo's origin/main stamp and parent commit, asserted directly ─────────
# add_origin=1 must stamp refs/remotes/origin/main AT HEAD and leave a parent
# commit; add_origin=0 must do neither. Both halves of both, because each guard
# is a single condition and one half alone leaves its inversion unobserved.
#
# This exists because of a regression the fixture itself caused. mk_repo's
# add_origin=1 repo gained a SECOND commit (backlog F44, so the fixture can tell
# `origin/main == HEAD` apart from `no base at all`), and that quietly removed
# the only thing that had been killing the update-ref line's mutants. Before,
# inverting that line left the stub with neither origin/main nor a resolvable
# HEAD^, so Phase 5 failed loudly and the block above saw it. After, HEAD^
# resolves, the schema gate falls back to it and passes, and all three mutants
# of that line SURVIVED — measured: tests/lib-verify-repo.sh went from 49/49 to
# 55 mutants with 3 survivors, and the ledger ratchet failed on them.
#
# The general lesson, which is why this is a comment and not just four lines: a
# fixture made richer to support a NEW assertion can take away what an OLD
# assertion was resting on, and nothing about that change looks like a coverage
# change. The tier is what noticed. So the contract is asserted here directly,
# not left to depend on which fallback some consumer happens to reach for.
r="$(mk_repo 0)"
# The premise, first and strictly. An empty $r makes every `git -C "$r"` below
# operate on the CURRENT directory — the real repository — which has an
# origin/main at HEAD and a parent commit, so all four assertions would pass
# while measuring nothing. That is not hypothetical: it is what this block did
# on its first draft, in a file where mk_repo was not in scope.
if [[ -n "$r" && "$r" == "$TMP"/* && -d "$r/.git" ]]; then
  pass "the stub repo is a real git repo under \$TMP (not the working repository)"
else
  fail "the stub repo is a real git repo under \$TMP — got '$r'; every assertion below would read the REAL repository and pass vacuously"
fi
origin_sha="$(git -C "$r" rev-parse --verify -q refs/remotes/origin/main 2>/dev/null || true)"
head_sha="$(git -C "$r" rev-parse --verify -q HEAD 2>/dev/null || true)"
parent_sha="$(git -C "$r" rev-parse --verify -q HEAD^ 2>/dev/null || true)"
if [[ -n "$origin_sha" && "$origin_sha" == "$head_sha" ]]; then
  pass "mk_repo add_origin=1 stamps refs/remotes/origin/main at HEAD"
else
  fail "mk_repo add_origin=1 stamps refs/remotes/origin/main at HEAD — origin='$origin_sha' head='$head_sha'"
fi
if [[ -n "$parent_sha" && "$parent_sha" != "$head_sha" ]]; then
  pass "mk_repo add_origin=1 leaves a parent commit, so HEAD^ resolves"
else
  fail "mk_repo add_origin=1 leaves a parent commit, so HEAD^ resolves — parent='$parent_sha' head='$head_sha'"
fi

r="$(mk_repo 0 0)"
if [[ -n "$r" && "$r" == "$TMP"/* && -d "$r/.git" ]]; then
  pass "the no-base stub repo is a real git repo under \$TMP"
else
  fail "the no-base stub repo is a real git repo under \$TMP — got '$r'"
fi
origin_sha="$(git -C "$r" rev-parse --verify -q refs/remotes/origin/main 2>/dev/null || true)"
parent_sha="$(git -C "$r" rev-parse --verify -q HEAD^ 2>/dev/null || true)"
if [[ -z "$origin_sha" ]]; then
  pass "mk_repo add_origin=0 stamps no origin/main"
else
  fail "mk_repo add_origin=0 stamps no origin/main — got '$origin_sha', so the no-base case is not what it claims to be"
fi
if [[ -z "$parent_sha" ]]; then
  pass "mk_repo add_origin=0 leaves a root commit, so HEAD^ does not resolve"
else
  fail "mk_repo add_origin=0 leaves a root commit, so HEAD^ does not resolve — got '$parent_sha'; the 'no usable BASE_REF' case would silently acquire one"
fi

# ── A stale PHASES selection must fail loudly, not verify nothing and exit 0 ───
# The founding defect of this whole file, reachable now through phase SELECTION
# instead of phase REPORTING: PHASES="1 2 3" names only phases this script no
# longer has (they moved into the packages tier in Increment 3). want_phase()
# is a bare substring match with no validation, so nothing matched, nothing
# called phase_fail, and the script declared success having run zero checks —
# exactly what the failure ledger above exists to prevent. The string is not
# hypothetical: `PHASES="1 2 3" bash ./verify-on-host.sh` was the literal
# command in nightly.yml's packages job, in AGENTS.md, and in every note anyone
# wrote about this script for two increments. It survives in muscle memory and
# in the sibling repo's checkouts long after the phases themselves are gone,
# which is why the selection must reject it rather than quietly match nothing.
# This guard must SURVIVE the addition of phases 5 and 7 — VALID_PHASES grew to
# "0 4 5 7", and 1/2/3 must still be rejected, not accidentally re-admitted.
r="$(mk_repo 0)"
expect_rc "a stale PHASES=1 selection fails loudly, not exits 0" 1 "$(run_verify "$r" 1)"
grep -q 'RESULT: FAILED' "$TMP/out.log" \
  && pass "PHASES=1: verdict line says FAILED" \
  || fail "PHASES=1: verdict line says FAILED"

r="$(mk_repo 0)"
expect_rc "a stale PHASES=\"1 2 3\" selection still fails after 5 and 7 exist" 1 \
  "$(run_verify "$r" "1 2 3")"
grep -q 'RESULT: FAILED' "$TMP/out.log" \
  && pass "PHASES=\"1 2 3\": verdict line says FAILED" \
  || fail "PHASES=\"1 2 3\": verdict line says FAILED"

# A PHASES of nothing but whitespace (a trailing-space slip, an unset variable
# in "$X ") is set, so it is not defaulted, yet names no phase at all: the loop
# above had no word to reject, and the run verified nothing and passed (bugs
# review TST-38). PHASES=0, the banner alone, is documented and still passes.
r="$(mk_repo 0)"
expect_rc "TST-38 a PHASES of only whitespace fails, not verifies nothing and exits 0" 1 "$(run_verify "$r" " ")"
grep -q 'RESULT: FAILED' "$TMP/out.log" && grep -qF 'PHASES=" " names no phase' "$TMP/out.log" \
  && pass "TST-38 PHASES=\" \": verdict line says FAILED, naming why" \
  || fail "TST-38 PHASES=\" \": verdict line says FAILED, naming why"
r="$(mk_repo 0)"
expect_rc "TST-38 PHASES=0, the environment banner alone, still passes as documented" 0 "$(run_verify "$r" 0)"
# Words that a newline or a tab separates are phases all the same: the check
# took them as named, want_phase() matched none, and only Phase 0 ran, PASSED
# (review of the TST-38 fix). Here both phases fail, so running them is seen.
for sep in $'\n' $'\t'; do
  r="$(SUITE_RC=1 DIALECT_RC=1 mk_repo 0)"
  expect_rc "TST-38 PHASES with phases separated by $(printf '%q' "$sep") runs them, and both fail" 1 "$(run_verify "$r" "5${sep}7")"
  grep -q 'PHASE 5 FAILED' "$TMP/out.log" && grep -q 'PHASE 7 FAILED' "$TMP/out.log" \
    && pass "TST-38 PHASES separated by $(printf '%q' "$sep"): phases 5 and 7 both ran" \
    || fail "TST-38 PHASES separated by $(printf '%q' "$sep"): phases 5 and 7 both ran"
done
# The message quotes the value as given, not the rewritten one: as $'...'
# where it holds a newline or a tab, and a typed backslash-n stays itself
# (review of the TST-38 fix).
for v in $'5\n9' $'5\t9' '5\n9'; do
  if [[ "$v" == *[[:cntrl:]]* ]]; then w="PHASES=$(printf '%q' "$v") names phase"; else w="PHASES=\"$v\" names phase"; fi
  r="$(mk_repo 0)"
  expect_rc "TST-38 PHASES=$(printf '%q' "$v") fails" 1 "$(run_verify "$r" "$v")"
  grep -qF -- "$w" "$TMP/out.log" \
    && pass "TST-38 the refusal quotes PHASES=$(printf '%q' "$v") as given" \
    || fail "TST-38 the refusal quotes PHASES=$(printf '%q' "$v") as given ($(grep -F 'names phase' "$TMP/out.log" | head -1))"
done
# A glob is a word, not this directory's files: a file named 5 beside it does
# not turn `[5]` into phase 5.
r="$(mk_repo 0)"
: > "$r/5"
expect_rc "TST-38 PHASES=\"[5]\" is refused as a phase name, not globbed to a file named 5" 1 "$(cd "$r" && run_verify "$r" "[5]")"
grep -qF 'names phase [5]' "$TMP/out.log" \
  && pass "TST-38 PHASES=\"[5]\": named as it was written" || fail "TST-38 PHASES=\"[5]\": named as it was written"

# A mktemp that says nothing, and that all is well: the suite under a symlinked
# TMPDIR did not run, and phase 5 PASSED.
r="$(mk_repo 0)"; printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/mktemp"; chmod +x "$TMP/bin/mktemp"
expect_rc "phase 5: a mktemp that says nothing fails it" 1 "$(run_verify "$r" 5)"
rm -f "$TMP/bin/mktemp"
grep -qF 'mktemp -d failed' "$TMP/out.log" && pass "phase 5: a mktemp that says nothing: why is said" || fail "phase 5: a mktemp that says nothing: why is said"

# The empty case is NOT affected — ${PHASES:-4 5 6 7} must still default cleanly
# to every real phase this script has (on Linux, which tests/lib-verify-repo.sh
# fakes `uname -s` as; macOS's 4 5 7 is checked near the end, GAP-32), with no phase_fail firing for a
# selection nobody made. This is also the one test that exercises ALL of
# phases 4, 5 and 7 (and every one of their sub-checks) passing together in a
# single hermetic run, since mk_repo's stubs all default their *_RC to 0.
r="$(mk_repo 0)"
expect_rc "an empty/unset PHASES still defaults to 4 5 7 and passes" 0 "$(run_verify "$r" "")"
grep -q 'RESULT: PASSED' "$TMP/out.log" \
  && pass "PHASES=\"\": verdict line says PASSED (default still works)" \
  || fail "PHASES=\"\": verdict line says PASSED (default still works)"

# ── THE DEMONSTRATION ──────────────────────────────────────────────────────────
# Strip the verdict block and require the failing scenario to exit 0 again. That
# reproduces the exact defect this file was written for, and proves the
# assertions above discriminate. Truncation at a marker, not a sed substitution:
# a marker that has moved is a loud failure here, whereas a sed that matches
# nothing would leave the script intact and report a clean pass — the decorative
# check this project keeps finding.
r="$(CORPUS_RC=1 mk_repo 0)"
marker='# ── Verdict ─'
if ! grep -qF "$marker" "$r/verify-on-host.sh"; then
  fail "the verdict marker moved — this demonstration verified NOTHING; update it"
else
  before="$(wc -l < "$r/verify-on-host.sh")"
  awk -v m="$marker" 'index($0, m) { exit } { print }' \
    "$r/verify-on-host.sh" > "$r/neutered.sh"
  after="$(wc -l < "$r/neutered.sh")"
  if [[ "$after" -ge "$before" ]]; then
    fail "truncation removed nothing ($before → $after lines) — nothing was demonstrated"
  else
    pass "verdict block located and stripped ($before → $after lines)"
    PATH="$TMP/bin:$PATH" REPO="$r" PHASES=4 bash "$r/neutered.sh" >/dev/null 2>&1
    if [[ "$?" -eq 0 ]]; then
      pass "without the verdict block the same failing run exits 0 (the original bug)"
    else
      fail "without the verdict block the run still fails — something ELSE is setting"
      printf '       the exit code, so the tests above are not measuring the verdict.\n'
    fi
  fi
fi

# With no origin/main at all, merge-base answers nothing, and the gate falls
# back to HEAD^ the same way.
r="$(mk_repo 0)"
noref_parent="$(git -C "$r" rev-parse HEAD^ 2>/dev/null || true)"
git -C "$r" update-ref -d refs/remotes/origin/main >/dev/null 2>&1 \
  && ! git -C "$r" rev-parse -q --verify refs/remotes/origin/main >/dev/null 2>&1 \
  || { printf 'SCAFFOLD-FAILED: dropping origin/main\n'; exit 1; }
: > "$WITNESS_LOG"
rc="$(run_verify "$r" 5)"
gate_ref="$(sed -n 's/^STUB-BASEREF:check-sandbox-version\.sh //p' "$WITNESS_LOG" | tail -1)"
if [[ "$rc" == 0 && -n "$noref_parent" && "$gate_ref" == "$noref_parent" ]]; then
  pass "the schema gate falls back to HEAD^ when there is no origin/main"
else
  fail "the schema gate falls back to HEAD^ when there is no origin/main -- rc=$rc, want '$noref_parent', got '${gate_ref:-<none>}'"
fi

# ── Phase 7's file list, as the linters are handed it ─────────────────────────
# An untracked script is counted and named; the dialect lint is handed every
# script by its path (a stub that records its arguments stands in for it); and
# a failing shellcheck fails the phase. The first run comes before the empty
# list below: a damaged read loop that drops a list's entries loops for ever on
# an empty one, so its FAIL: must be printed first.
r="$(mk_repo 0)"
printf '#!/usr/bin/env bash\ntrue\n' > "$r/new-untracked.sh"
cat > "$r/tests/bash-dialect-lint.sh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$TMP/dl-args.txt"
STUB
rm -f "$TMP/dl-args.txt"
rc="$(run_verify "$r" 7)"
if [[ "$rc" == 0 ]] && grep -qF 'including 1 not yet tracked by git:' "$TMP/out.log" \
   && grep -qE '    new-untracked\.sh$' "$TMP/out.log"; then
  pass "phase 7: an untracked script is counted and named"
else
  fail "phase 7: an untracked script is counted and named -- rc=$rc, $(grep -A1 'parsed' "$TMP/out.log" | tr '\n' ' ')"
fi
if grep -qxF "$r/new-untracked.sh" "$TMP/dl-args.txt" 2>/dev/null && grep -qxF "$r/verify-on-host.sh" "$TMP/dl-args.txt"; then
  pass "phase 7: the dialect lint is handed every script by its path, an untracked one too"
else
  fail "phase 7: the dialect lint is handed every script by its path, an untracked one too -- got: $(tr '\n' ' ' < "$TMP/dl-args.txt" 2>/dev/null)"
fi
r="$(mk_repo 0)"
rc="$(run_verify "$r" 7 SHELLCHECK_RC=1)"
if [[ "$rc" == 1 ]] && grep -qF 'shellcheck exited 1' "$TMP/out.log"; then
  pass "phase 7: a shellcheck that fails fails the phase"
else
  fail "phase 7: a shellcheck that fails fails the phase -- rc=$rc, $(grep -E 'shellcheck|PHASE 7' "$TMP/out.log" | tail -2 | tr '\n' ' ')"
fi
# An empty list hands shellcheck nothing to check. Where xargs runs its command
# once on empty input (GNU's rule), Phase 7 asks it not to (-r) when it can,
# and a shellcheck run on no file fails. A shim with GNU's rule, and a stub
# of shellcheck that refuses an empty list as the real one does, are first on
# PATH for this run only, so the answer is the same on every host.
xa_bin="$TMP/xabin"; mkdir -p "$xa_bin"
real_xargs="$(command -v xargs)" || { printf 'SCAFFOLD-FAILED: no xargs\n'; exit 1; }
cat > "$xa_bin/xargs" <<STUB
#!/usr/bin/env bash
r=0; [[ "\${1:-}" == -r ]] && { r=1; shift; }
in="\$(cat)"
if [[ -z "\$in" ]]; then (( r )) && exit 0; exec "\$@"; fi
printf '%s\n' "\$in" | exec "$real_xargs" "\$@"
STUB
cat > "$xa_bin/shellcheck" <<STUB
#!/usr/bin/env bash
n=0 skip=0
for a in "\$@"; do
  if (( skip )); then skip=0; continue; fi
  case "\$a" in -S|-e) skip=1 ;; --version) exec "$TMP/bin/shellcheck" "\$@" ;; -*) ;; *) n=\$((n + 1)) ;; esac
done
(( n > 0 )) || { echo 'shellcheck: no files specified' >&2; exit 3; }
exec "$TMP/bin/shellcheck" "\$@"
STUB
chmod +x "$xa_bin/xargs" "$xa_bin/shellcheck"
r="$(MK_REPO_UNTRACK_SH=1 mk_repo 0)"
printf '*.sh\n' > "$r/.gitignore"
rc="$(run_verify "$r" 7 PATH="$xa_bin:$TMP/bin:$PATH")"
if [[ "$rc" == 1 ]] && grep -q 'bash -n parsed no files' "$TMP/out.log" && ! grep -q 'shellcheck exited' "$TMP/out.log"; then
  pass "phase 7: an empty file list hands shellcheck nothing (xargs -r), so only the empty list fails"
else
  fail "phase 7: an empty file list hands shellcheck nothing (xargs -r), so only the empty list fails -- rc=$rc, $(grep -F 'FAILED:' "$TMP/out.log" | tr '\n' ' ')"
fi

# ── Phase 7's "parsed no files" branch, exercised ─────────────────────────────
# This branch existed unexercised: no fixture ever produced an empty
# `git ls-files '*.sh'`, so replacing its phase_fail with a no-op changed
# nothing. MK_REPO_UNTRACK_SH drops *.sh from the index while leaving the files
# on disk, so every existence check still passes and this is the ONLY thing that
# fails — which is what makes both assertions below meaningful.
#
# THE .gitignore IS PART OF THE FIXTURE, NOT AN ACCIDENT. Since backlog F42,
# Phase 7's list is tracked PLUS untracked-and-not-ignored — so dropping *.sh
# from the index no longer empties it: the same files come back as untracked
# and Phase 7 lints them, which is the improvement F42 exists for. To keep
# exercising the branch this block is about — "the file list is empty, so
# nothing was verified" — BOTH halves of the list have to be empty, and
# ignoring *.sh is how to say that while leaving every file on disk.
r="$(MK_REPO_UNTRACK_SH=1 mk_repo 0)"
printf '*.sh\n' > "$r/.gitignore"
rc="$(run_verify "$r" "7")"
[[ "$rc" != "0" ]] \
  && pass "a run whose bash -n matched no files exits non-zero" \
  || fail "a run whose bash -n matched no files exited 0 — it verified nothing and said so with a zero"
grep -q "bash -n parsed no files" "$TMP/out.log" \
  && pass "the empty-pathspec run names 'bash -n parsed no files'" \
  || fail "the empty-pathspec run did not report 'bash -n parsed no files' (got: $(tail -3 "$TMP/out.log" | tr '\n' ' '))"

# ── The floor-suite container's exit code must reach the verdict ──────────────
# The registry's floor-suite row declares WHICH env var carries that exit code;
# read it from there rather than hardcoding the name, so a rename in
# lib-verify-repo.sh's docker stub makes this assertion red at its cause
# instead of leaving an inert column nobody reads. That row's stub_kind is
# `none` — the docker stub is Phase-0 infrastructure the library writes by hand
# rather than something the registry loop builds — so this is the only thing
# that ties the two together.
floor_rc_var="$(lc_rows check | awk -F'|' '$1 == "floor-suite" { print $6 }')"
if [[ -z "$floor_rc_var" || "$floor_rc_var" == "-" ]]; then
  fail "the registry's floor-suite row names an rc_var"
else
  pass "the registry's floor-suite row names an rc_var ($floor_rc_var)"
  r="$(mk_repo 0)"
  rc="$( export "${floor_rc_var}=1"; run_verify "$r" 5 )"
  expect_rc "phase 5: a failing floor-suite container exits non-zero" 1 "$rc"
  grep -q 'hermetic suite at the declared floor exited 1' "$TMP/out.log" \
    && pass "phase 5: the verdict names the floor suite as what failed" \
    || fail "phase 5: the verdict names the floor suite as what failed"
fi

# ── What the floor container runs ─────────────────────────────────────────────
# The stub docker only records its arguments, so the command the container runs
# (apt-get, two safe.directory entries, the signing canary, the bash version,
# the suite) was never run, and a chain broken by one `||` could skip the suite
# and still pass. For
# this run a docker first on PATH runs that command on the host: in the
# checkout the -v names, with a HOME and git config of its own, an apt-get that
# does nothing, LC_ALL=C, and only when that checkout's tests/run-all.sh is the
# stub repo's, so it can never start a real suite. The suite then runs three
# times: the ordinary run, the floor container's, and the symlinked-TMPDIR one,
# which gets TMPDIR spelled with a /./ before the link.
pl_bin="$TMP/plbin"; pl_home="$TMP/plhome"; rm -rf "$pl_home"; mkdir -p "$pl_bin" "$pl_home"
printf '#!/usr/bin/env bash\nexit 0\n' > "$pl_bin/apt-get"
cat > "$pl_bin/docker" <<STUB
#!/usr/bin/env bash
source "$REPO_DIR/tests/lib-docker-mounts.sh"; mounts_as_v "\$@"; set -- "\${MOUNTS_AS_V[@]}"
[[ "\${1:-}" == run ]] || exec "$TMP/bin/docker" "\$@"
"$TMP/bin/docker" "\$@"
src="" prev=""
for a in "\$@"; do
  [[ "\$prev" == -v && "\$a" == *:/w:ro ]] && src="\${a%:/w:ro}"
  prev="\$a"
done
grep -q '^printf "STUB:run-all.sh' "\$src/tests/run-all.sh" 2>/dev/null \
  || { echo "plbin docker: \$src/tests/run-all.sh is not the stub's; refusing" >&2; exit 97; }
cd "\$src" || exit 98
exec env -u GIT_CONFIG -u GIT_CONFIG_GLOBAL -u GIT_CONFIG_SYSTEM -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS \
  HOME="$pl_home" XDG_CONFIG_HOME="$pl_home/.config" LC_ALL=C PATH="$pl_bin:\$PATH" bash -c "\${!#}"
STUB
chmod +x "$pl_bin/apt-get" "$pl_bin/docker"
r="$(mk_repo 0)"
: > "$WITNESS_LOG"
rc="$(run_verify "$r" 5 PATH="$pl_bin:$TMP/bin:$PATH")"
expect_rc "phase 5: the floor container's command, run on the host, passes" 0 "$rc"
pl_safe="$(git config --file "$pl_home/.gitconfig" --get-all safe.directory 2>/dev/null | tr '\n' ' ')"
[[ "$pl_safe" == "/w * " ]] \
  && pass "phase 5: the floor container trusts /w and every directory (safe.directory)" \
  || fail "phase 5: the floor container trusts /w and every directory (safe.directory) -- got '$pl_safe'"
grep -qF 'GNU bash, version' "$TMP/out.log" \
  && pass "phase 5: the floor container prints the bash version it runs" \
  || fail "phase 5: the floor container prints the bash version it runs -- $(grep -iF 'floor' "$TMP/out.log" | tail -2 | tr '\n' ' ')"
pl_runs="$(grep -c '^STUB:run-all\.sh$' "$WITNESS_LOG")"
[[ "$pl_runs" == 3 ]] \
  && pass "phase 5: the suite runs three times: ordinary, in the floor container, under a symlinked TMPDIR" \
  || fail "phase 5: the suite runs three times: ordinary, in the floor container, under a symlinked TMPDIR -- got $pl_runs"
grep -qE '^STUB-TMPDIR:run-all\.sh .*/\./symlinked-tmp$' "$WITNESS_LOG" \
  && pass "phase 5: the symlinked-TMPDIR run gets TMPDIR spelled with a /./ before the link" \
  || fail "phase 5: the symlinked-TMPDIR run gets TMPDIR spelled with a /./ before the link -- $(grep '^STUB-TMPDIR:run-all' "$WITNESS_LOG" | tr '\n' ' ')"
# The canary (bugs review TST-69): every commit and tag signs through a gpg and
# an editor that record their calls and fail.
pl_canary="$pl_home/.git-canary"
pl_keys="$(for k in commit.gpgsign tag.gpgsign gpg.program core.editor; do
  printf '%s=%s ' "$k" "$(git config --file "$pl_home/.gitconfig" --get "$k" 2>/dev/null)"; done)"
[[ "$pl_keys" == "commit.gpgsign=true tag.gpgsign=true gpg.program=$pl_canary/fail core.editor=$pl_canary/fail " ]] \
  && pass "phase 5: the floor container signs every commit and tag through the recording canary" \
  || fail "phase 5: the floor container signs every commit and tag through the recording canary -- got '$pl_keys'"
pl_rec_rc=0; ( cd "$TMP" && "$pl_canary/fail" -bsau probe ) >/dev/null 2>&1 || pl_rec_rc=$?
[[ "$pl_rec_rc" == 1 ]] && grep -qxF "$TMP -bsau probe" "$pl_canary/calls" 2>/dev/null \
  && pass "phase 5: the canary fails and records where it was called and with what" \
  || fail "phase 5: the canary fails and records where it was called and with what -- rc=$pl_rec_rc, calls: $(cat "$pl_canary/calls" 2>/dev/null)"
# A recorded call fails the arm: the record made just above stands for a test's.
# The container's .gitconfig is made afresh, as a new container's would be.
rm -f "$pl_home/.gitconfig"
: > "$WITNESS_LOG"
rc="$(run_verify "$r" 5 PATH="$pl_bin:$TMP/bin:$PATH")"
expect_rc "phase 5: a test that reached the canary fails the floor arm, its suite green" 1 "$rc"
grep -qF 'not one of its own (TST-69)' "$TMP/out.log" && grep -qF -- '-bsau probe' "$TMP/out.log" \
  && pass "phase 5: ... naming the call" \
  || fail "phase 5: ... naming the call -- $(grep -F 'floor' "$TMP/out.log" | tail -3 | tr '\n' ' ')"
rm -rf "$pl_canary"

# ── The floor container on an SELinux daemon ──────────────────────────────────
# It bind-mounts the checkout, which an SELinux daemon refuses a container unless
# labelling is off (sandbox-common.sh: selinux_security_opt()). The stub's
# `docker info` answers with what openSUSE Tumbleweed's daemon printed.
r="$(mk_repo 0)"
: > "$WITNESS_LOG"
rc="$(run_verify "$r" 5 \
  DOCKER_SECURITY_OPTIONS='["name=seccomp,profile=builtin","name=selinux","name=cgroupns"]')"
floor_run="$(grep '^STUB:docker-run ' "$WITNESS_LOG")"
if [[ "$floor_run" == *" --security-opt=label=disable "* || "$floor_run" == *" --security-opt label=disable "* ]]; then
  pass "phase 5: the floor container runs with label=disable on an SELinux daemon"
else
  fail "phase 5: the floor container runs with label=disable on an SELinux daemon (rc=$rc, run: ${floor_run:-none}; $(tail -3 "$TMP/out.log" | tr '\n' ' '))"
fi
: > "$WITNESS_LOG"
rc="$(run_verify "$r" 5)"
floor_run="$(grep '^STUB:docker-run ' "$WITNESS_LOG")"
if [[ -n "$floor_run" && "$floor_run" != *label=disable* ]]; then
  pass "phase 5: the floor container keeps its label on a daemon without SELinux"
else
  fail "phase 5: the floor container keeps its label on a daemon without SELinux (rc=$rc, run: ${floor_run:-none})"
fi
# A checkout whose path holds ':': docker's -v splits there, so the checkout is
# handed over as a --mount record (sandbox-common.sh: docker_bind(); LNCH-23).
rm -rf "$TMP/re:po"; mv "$r" "$TMP/re:po" || { printf 'SCAFFOLD-FAILED: colon repo\n'; exit 1; }
: > "$WITNESS_LOG"
rc="$(run_verify "$TMP/re:po" 5)"
floor_run="$(grep '^STUB:docker-run ' "$WITNESS_LOG")"
if [[ "$floor_run" == *" --mount type=bind,\"source=$TMP/re:po\",\"destination=/w\",readonly "* ]]; then
  pass "phase 5: a checkout path holding ':' reaches the floor container as a read-only --mount"
else
  fail "phase 5: a checkout path holding ':' (rc=$rc, run: ${floor_run:-none}; $(tail -3 "$TMP/out.log" | tr '\n' ' '))"
fi
mv "$TMP/re:po" "$r"

# ── _floor_rel_ok() and floor_git_dir(), called on their own ──────────────────
# Taken BY NAME from the script under test, which under the falsify tier is the
# damaged copy, so a damaged function is what these calls run. They reach two
# things an end-to-end run cannot: the walk's bound of 40 links, which the
# kernel's own ELOOP pre-empts there (git gives up on the 41st link first), and
# the refusal of a git directory named under /w, which needs a host path under
# /w; for that call the literal is swapped for a directory under TMP, spelled
# physically as git writes a worktree's pointer. The walks run under a 5 s
# bound and come before every relative .git below: a walk damaged to loop must
# fail here, before it makes the whole script loop with it.
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
vh_fn() {  # $1=function name → its definition, as the script under test has it
  awk -v n="$1() {" 'index($0, n) == 1 { g = 1 } g { print } g && /^}/ { exit }' "$VERIFY"
}
fr_src="$(vh_fn _floor_rel_ok)"
[[ "$fr_src" == "_floor_rel_ok() {"*"}" ]] \
  && pass "_floor_rel_ok() is found in the script by name" \
  || fail "_floor_rel_ok() is found in the script by name -- the calls below run nothing"
rm -rf "$TMP/frp"
mkdir -p "$TMP/frp/root/d" "$TMP/frp/root/x" "$TMP/frp/x" && ln -s d "$TMP/frp/root/l" \
  && fr_root="$(cd "$TMP/frp/root" && pwd -P)" || { printf 'SCAFFOLD-FAILED: _floor_rel_ok tree\n'; exit 1; }
fr_walk() {  # $1=code to run first ('' for none)  $2=relative path → the walk's exit code
  p_timeout 5 bash -c "$fr_src"$'\n'"$1"$'\n''_floor_rel_ok "$0" "$1"' "$fr_root" "$2" >/dev/null 2>&1
  printf '%s' "$?"
}
fr_l40="" i=0
while (( i < 40 )); do fr_l40+="l/../"; i=$((i + 1)); done
while IFS='|' read -r fr_pre fr_path fr_want fr_what; do
  fr_got="$(fr_walk "$fr_pre" "$fr_path")"
  [[ "$fr_got" == "$fr_want" ]] \
    && pass "_floor_rel_ok: $fr_what" \
    || fail "_floor_rel_ok: $fr_what -- want exit $fr_want, got $fr_got for '${fr_path:0:40}'"
done <<FR_CASES
|l/../x|0|a link, then .. back out of where it leads, reaches a directory
|x/nosuch|1|a way whose last component is missing reaches no directory
|../x|1|a way out of the checkout is refused, though the directory beyond it is there
|${fr_l40}x|0|40 links are followed, as the kernel follows them
|l/../${fr_l40}x|1|a 41st link is refused
readlink() { return 1; }|l/../x|1|a link that cannot be read is refused
FR_CASES
fg_src="$(vh_fn floor_git_dir)"
# shellcheck disable=SC2016  # the replacement is code for the call below, expanded there
fg_new='    "$FG_W"/*)'
fg_src_w="${fg_src/"    /w/*)"/"$fg_new"}"
fg_w="$(cd "$TMP" && pwd -P)/w"; fg_main="$fg_w/main"
rm -rf "$fg_w" "$TMP/fgwt"; mkdir -p "$fg_w"
git init -q "$fg_main" >/dev/null 2>&1 \
  && git -C "$fg_main" -c user.email=t@example -c user.name=t commit -q --allow-empty -m stub >/dev/null 2>&1 \
  && git -c worktree.useRelativePaths=false -C "$fg_main" worktree add -q --detach "$TMP/fgwt" >/dev/null 2>&1 \
  && fg_root="$(cd "$TMP/fgwt" && pwd)" || { printf 'SCAFFOLD-FAILED: a worktree of a repository under %s\n' "$fg_w"; exit 1; }
fg_call() {  # $1=the function's text → "rc|FLOOR_GIT_SRC|FLOOR_GIT_WHY"
  # Its git is own_git, of the file that verify-on-host.sh sources first.
  REPO_ROOT="$fg_root" FG_W="$fg_w" bash -c 'source "$0"'$'\n'"$1"$'\n''floor_git_dir; printf "%s|%s|%s" "$?" "$FLOOR_GIT_SRC" "$FLOOR_GIT_WHY"' "$ENGINE_DIR/bash-floor.sh" 2>/dev/null
}
fg_got="$(fg_call "$fg_src")"
[[ "$fg_got" == "0|$fg_main/.git|" ]] \
  && pass "floor_git_dir: a worktree of a repository under TMP gets that repository's .git" \
  || fail "floor_git_dir: a worktree of a repository under TMP gets that repository's .git -- got '$fg_got'"
fg_got="$(fg_call "$fg_src_w")"
if [[ "$fg_src_w" == "$fg_src" ]]; then
  fail "floor_git_dir: the case for /w is no longer spelled '    /w/*)', so it cannot be moved under TMP"
elif [[ "$fg_got" == "1||"*", under /w, where the container mounts the checkout" ]]; then
  pass "floor_git_dir: a git directory named under /w, where the container mounts the checkout, is refused"
else
  fail "floor_git_dir: a git directory named under /w, where the container mounts the checkout, is refused -- got '$fg_got'"
fi
git -C "$fg_main" worktree remove --force "$TMP/fgwt" >/dev/null 2>&1; rm -rf "$fg_w" "$TMP/fgwt" "$TMP/frp"

# ── The floor container from a linked worktree ────────────────────────────────
# A worktree's .git is a FILE naming its git directory under the main checkout's
# .git, outside the one mount the container had, so git there found no
# repository and the floor suite died at its first git call (exit 128). That git
# directory now goes in too, read-only, at the path the .git file names — as
# written, since the container takes it literally (verify-on-host.sh:
# floor_git_dir()).
floor_binds() { grep '^STUB:docker-run ' "$WITNESS_LOG" | grep -o ' -v [^ ]*' | sed 's/^ -v //'; }
: > "$WITNESS_LOG"
rc="$(run_verify "$r" 5)"
if [[ "$rc" == 0 && "$(floor_binds)" == "$r:/w:ro" ]]; then
  pass "phase 5: a plain checkout's floor container gets the checkout and no git directory besides"
else
  fail "phase 5: a plain checkout's floor container (rc=$rc, binds: $(floor_binds | tr '\n' ' '))"
fi
gd="$(cd "$r/.git" && pwd -P)"
rm -rf "$TMP/wt"
# worktree.useRelativePaths=false: git 2.48 and later write a relative pointer
# where your own config sets it true, and these scenarios need an absolute one.
git -c worktree.useRelativePaths=false -C "$r" worktree add -q --detach "$TMP/wt" >/dev/null 2>&1 \
  && wt_ptr="$(sed -n 's/^gitdir: //p' "$TMP/wt/.git")" && [[ "$wt_ptr" == /*/worktrees/wt ]] \
  || { printf 'SCAFFOLD-FAILED: git worktree add (pointer: %s)\n' "${wt_ptr:-none}"; exit 1; }
: > "$WITNESS_LOG"
rc="$(run_verify "$TMP/wt" 5 b=junk)"
if [[ "$rc" == 0 && "$(floor_binds)" == "$TMP/wt:/w:ro"$'\n'"$gd:${wt_ptr%/worktrees/wt}:ro" ]]; then
  pass "phase 5: a worktree's floor container also gets the main checkout's .git, read-only, where its .git file names it"
else
  fail "phase 5: a worktree's floor container (rc=$rc, binds: $(floor_binds | tr '\n' ' '); $(tail -3 "$TMP/out.log" | tr '\n' ' '))"
fi
# The run above had `b` in its environment, the array name both bind subshells
# build: each starts it empty, so nothing exported reaches a bind. And the two
# halves of the git directory's bind are named, as vh_term() renders them.
grep -qF "giving the floor container $gd at ${wt_ptr%/worktrees/wt} (read-only): the checkout's .git names it" "$TMP/out.log" \
  && pass "phase 5: the floor container's extra bind is named, source and destination" \
  || fail "phase 5: the floor container's extra bind is named, source and destination -- $(grep -F 'giving the floor container' "$TMP/out.log" | tr '\n' ' ')"
# Named through a link: the bind's source is the physical directory, and its
# destination the path as the .git file spells it.
ln -s "$r" "$TMP/lnk" || { printf 'SCAFFOLD-FAILED: ln -s\n'; exit 1; }
printf 'gitdir: %s\n' "$TMP/lnk/.git/worktrees/wt" > "$TMP/wt/.git"
: > "$WITNESS_LOG"
rc="$(run_verify "$TMP/wt" 5)"
if [[ "$rc" == 0 && "$(floor_binds)" == "$TMP/wt:/w:ro"$'\n'"$gd:$TMP/lnk/.git:ro" ]]; then
  pass "phase 5: a .git file naming its git directory through a link: the physical directory, at the path as written"
else
  fail "phase 5: a .git file naming its git directory through a link (rc=$rc, binds: $(floor_binds | tr '\n' ' '); $(tail -3 "$TMP/out.log" | tr '\n' ' '))"
fi
# What the container cannot be given is refused with the reason, and no
# container runs.
floor_refused() {  # $1=label $2=text the reason must hold
  : > "$WITNESS_LOG"
  rc="$(run_verify "$TMP/wt" 5)"
  if [[ "$rc" == 1 ]] && grep -q 'cannot be given this checkout.s git directory: .*'"$2" "$TMP/out.log" \
     && ! grep -q '^STUB:docker-run ' "$WITNESS_LOG"; then
    pass "phase 5: $1 is refused before docker, naming why"
  else
    fail "phase 5: $1 (rc=$rc, runs: $(grep -c '^STUB:docker-run ' "$WITNESS_LOG"); $(grep -i 'floor\|git directory' "$TMP/out.log" | tail -2 | tr '\n' ' '))"
  fi
}
printf 'gitdir: ../%s/.git/worktrees/wt\n' "${r##*/}" > "$TMP/wt/.git"
floor_refused "a .git file naming a relative path" "a relative path"
printf 'gitdir: %s\n' "$gd/worktrees/../worktrees/wt" > "$TMP/wt/.git"
floor_refused "a .git file naming a path with .. in it" ". or .. components"
cp -a "$gd/worktrees/wt" "$TMP/odd" && printf '%s\n' "$gd" > "$TMP/odd/commondir" \
  || { printf 'SCAFFOLD-FAILED: odd git directory\n'; exit 1; }
printf 'gitdir: %s\n' "$TMP/odd" > "$TMP/wt/.git"
floor_refused "a .git file naming a directory outside the git directory git uses" "outside the git directory"
printf 'not a pointer\n' > "$TMP/wt/.git"
floor_refused "a .git file with no gitdir line" "names no git directory"
mkdir -p "$TMP/notgit" || { printf 'SCAFFOLD-FAILED: notgit\n'; exit 1; }
printf 'gitdir: %s\n' "$TMP/notgit" > "$TMP/wt/.git"
floor_refused "a .git file naming a directory that holds no repository" "git finds no repository through"
ln -s "$gd/worktrees/wt" "$TMP/alias" || { printf 'SCAFFOLD-FAILED: alias\n'; exit 1; }
printf 'gitdir: %s\n' "$TMP/alias" > "$TMP/wt/.git"
floor_refused "a .git file naming its git directory by a path that does not end as the directory's own does" "which does not end in"
# A .git file whose one line has no newline after it is read all the same.
printf 'gitdir: %s' "$wt_ptr" > "$TMP/wt/.git"
: > "$WITNESS_LOG"
rc="$(run_verify "$TMP/wt" 5)"
if [[ "$rc" == 0 && "$(floor_binds)" == "$TMP/wt:/w:ro"$'\n'"$gd:${wt_ptr%/worktrees/wt}:ro" ]]; then
  pass "phase 5: a .git file with no newline after its line is read as one with it"
else
  fail "phase 5: a .git file with no newline after its line is read as one with it (rc=$rc, binds: $(floor_binds | tr '\n' ' '); $(tail -3 "$TMP/out.log" | tr '\n' ' '))"
fi
cp -a "$gd/worktrees/wt" "$TMP/wt/.wtgit" && printf '%s\n' "$gd" > "$TMP/wt/.wtgit/commondir" \
  && printf 'gitdir: .wtgit\n' > "$TMP/wt/.git" || { printf 'SCAFFOLD-FAILED: in-checkout git directory\n'; exit 1; }
floor_refused "a relative .git inside the checkout whose common git directory lies outside it" "inside the checkout, but the git directory git uses for it"
rm -rf "$TMP/wt/.wtgit"
printf 'gitdir: %s\n' "$wt_ptr" > "$TMP/wt/.git"
git -C "$r" worktree remove --force "$TMP/wt" >/dev/null 2>&1; rm -rf "$TMP/wt" "$TMP/odd" "$TMP/lnk" "$TMP/alias" "$TMP/notgit"
# A .git that is a link to a git directory elsewhere: the same, through the link.
r2="$(mk_repo 0)"
mv "$r2/.git" "$TMP/r2git" && ln -s "$TMP/r2git" "$r2/.git" || { printf 'SCAFFOLD-FAILED: .git link\n'; exit 1; }
r2gd="$(cd "$TMP/r2git" && pwd -P)"
: > "$WITNESS_LOG"
rc="$(run_verify "$r2" 5)"
if [[ "$rc" == 0 && "$(floor_binds)" == "$r2:/w:ro"$'\n'"$r2gd:$TMP/r2git:ro" ]]; then
  pass "phase 5: a .git that is a link: the directory it names goes in too, read-only, at that path"
else
  fail "phase 5: a .git that is a link (rc=$rc, binds: $(floor_binds | tr '\n' ' '); $(tail -3 "$TMP/out.log" | tr '\n' ' '))"
fi
# A checkout, or a git directory, whose path docker cannot be handed (a ':'
# with a space after it at the end: sandbox-common.sh: docker_bind()) is
# refused before docker runs, naming which.
r5="$TMP/re:po "; rm -rf "$r5"; mv "$(mk_repo 0)" "$r5" || { printf 'SCAFFOLD-FAILED: checkout with a colon\n'; exit 1; }
: > "$WITNESS_LOG"
rc="$(run_verify "$r5" 5)"
if [[ "$rc" == 1 ]] && grep -qF 'the checkout cannot be bound into the floor container' "$TMP/out.log" \
   && ! grep -q '^STUB:docker-run ' "$WITNESS_LOG"; then
  pass "phase 5: a checkout docker cannot be handed is refused before docker, naming it"
else
  fail "phase 5: a checkout docker cannot be handed is refused before docker, naming it (rc=$rc, runs: $(grep -c '^STUB:docker-run ' "$WITNESS_LOG"); $(grep -iE 'floor|bound' "$TMP/out.log" | tail -2 | tr '\n' ' '))"
fi
rm -rf "$r5"
r6="$TMP/r6"; rm -rf "$r6" "$TMP/r6:git "; mv "$(mk_repo 0)" "$r6" \
  && mv "$r6/.git" "$TMP/r6:git " && ln -s "$TMP/r6:git " "$r6/.git" \
  && r6gd="$(cd "$TMP/r6:git " && pwd -P)" || { printf 'SCAFFOLD-FAILED: a git directory with a colon\n'; exit 1; }
: > "$WITNESS_LOG"
rc="$(run_verify "$r6" 5)"
if [[ "$rc" == 1 ]] && grep -qF "the git directory $r6gd cannot be bound into the floor container" "$TMP/out.log" \
   && ! grep -q '^STUB:docker-run ' "$WITNESS_LOG"; then
  pass "phase 5: a git directory docker cannot be handed is refused before docker, naming it"
else
  fail "phase 5: a git directory docker cannot be handed is refused before docker, naming it (rc=$rc, runs: $(grep -c '^STUB:docker-run ' "$WITNESS_LOG"); $(grep -iE 'floor|bound' "$TMP/out.log" | tail -2 | tr '\n' ' '))"
fi
rm -rf "$r6" "$TMP/r6:git "
# A relative link that stays inside the checkout is in /w already: no bind.
# (mk_repo builds every stub at $TMP/repo: each kept is moved to its own path.)
r3="$TMP/rel"; rm -rf "$r3"; mv "$(mk_repo 0)" "$r3" \
  && mv "$r3/.git" "$r3/.realgit" && ln -s .realgit "$r3/.git" || { printf 'SCAFFOLD-FAILED: relative .git link\n'; exit 1; }
: > "$WITNESS_LOG"
rc="$(run_verify "$r3" 5)"
if [[ "$rc" == 0 && "$(floor_binds)" == "$r3:/w:ro" ]]; then
  pass "phase 5: a relative .git link inside the checkout needs no git directory besides it"
else
  fail "phase 5: a relative .git link inside the checkout (rc=$rc, binds: $(floor_binds | tr '\n' ' '); $(tail -3 "$TMP/out.log" | tr '\n' ' '))"
fi
# A relative link whose way runs through a link with an absolute target into
# the checkout: in the container that target is a host path it does not have.
r4="$TMP/rel4"; rm -rf "$r4"; mv "$(mk_repo 0)" "$r4" \
  && mv "$r4/.git" "$r4/.realgit" && ln -s "$r4" "$r4/self" && ln -s self/.realgit "$r4/.git" \
  && mkdir -p "$r4/${r4#/}/.realgit" \
  || { printf 'SCAFFOLD-FAILED: relative .git link through an absolute one\n'; exit 1; }
# (That last directory is the absolute target's path again, under the checkout:
# a walk that read the target as relative would find it, so only the refusal
# of an absolute target stops it.)
: > "$WITNESS_LOG"
rc="$(run_verify "$r4" 5)"
if [[ "$rc" == 1 ]] && grep -q 'whose way runs through a link with an absolute target' "$TMP/out.log" \
   && ! grep -q '^STUB:docker-run ' "$WITNESS_LOG"; then
  pass "phase 5: a relative .git through a link with an absolute target is refused before docker, naming why"
else
  fail "phase 5: a relative .git through a link with an absolute target (rc=$rc; $(grep -i 'git directory' "$TMP/out.log" | tail -1))"
fi
# A submodule checkout: its git directory's core.worktree leads back from where
# that directory lies, which the container cannot follow; refused, saying so.
rsrc="$TMP/subsrc"; rsup="$TMP/super"; rm -rf "$rsrc" "$rsup"
mv "$(mk_repo 0)" "$rsrc" && mv "$(mk_repo 0)" "$rsup" || { printf 'SCAFFOLD-FAILED: submodule repos\n'; exit 1; }
git -C "$rsup" -c protocol.file.allow=always submodule add -q "$rsrc" mod >/dev/null 2>&1 \
  && [[ -f "$rsup/mod/.git" && -f "$rsup/mod/build.sh" ]] \
  || { printf 'SCAFFOLD-FAILED: git submodule add\n'; exit 1; }
: > "$WITNESS_LOG"
rc="$(run_verify "$rsup/mod" 5)"
if [[ "$rc" == 1 ]] && grep -q 'sets core.worktree, as a submodule checkout.s does: .*run Phase 5 from the superproject or a clone' "$TMP/out.log" \
   && ! grep -q '^STUB:docker-run ' "$WITNESS_LOG"; then
  pass "phase 5: a submodule checkout is refused before docker, naming why"
else
  fail "phase 5: a submodule checkout (rc=$rc; $(grep -i 'git directory' "$TMP/out.log" | tail -1))"
fi
# What a .git holds is printed with its control bytes replaced: an agent can
# write the file (verify-on-host.sh: vh_term()).
printf 'gitdir: /no/such\033[2J/dir\n' > "$r3/.git.tmp" && rm -f "$r3/.git" && mv "$r3/.git.tmp" "$r3/.git" \
  || { printf 'SCAFFOLD-FAILED: .git file with ESC\n'; exit 1; }
rc="$(run_verify "$r3" 5)"
if [[ "$rc" == 1 ]] && grep -qF 'points at /no/such?[2J/dir, which is not a directory' "$TMP/out.log" \
   && ! grep -q $'\033' "$TMP/out.log"; then
  pass "phase 5: a .git's content is printed with its control bytes replaced"
else
  fail "phase 5: a .git's content printed raw (rc=$rc; $(grep -i 'git directory' "$TMP/out.log" | tail -1 | od -c | head -3 | tr '\n' ' '))"
fi
r="$(mk_repo 0)"   # the stub the checks below use, at $TMP/repo again

rc="$(run_verify "$r" 5 SELINUX_LABEL=bogus)"
expect_rc "phase 5: an unknown SELINUX_LABEL fails the phase" 1 "$rc"
grep -q 'SELINUX_LABEL' "$TMP/out.log" \
  && pass "phase 5: the failure names SELINUX_LABEL" \
  || fail "phase 5: the failure names SELINUX_LABEL (got: $(tail -3 "$TMP/out.log" | tr '\n' ' '))"

# ── A FAILED CORPUS MUST SAY WHY, NOT SHOW THE LAST TEN PROGRESS NOTES ────────
# run.sh has two stderr channels and they are not equal: `falsify:` is routine
# progress (one note per timed-out mutant — a loaded machine emits dozens) and
# `ERROR:` is the reason it gave up. Phase 6 used to match both in one grep and
# `tail -10` the result, so on any run with ten or more timeouts the cause was
# pushed off the end and the operator was told only "the corpus did not
# complete". Measured on macOS, 2026-08-17, which is why this assertion exists.
#
# Demonstrated failing by restoring that form:
#   grep -E '^(ERROR|falsify):' "$fl_run" | sed 's/^/  /' | tail -10
# with which the ERROR line below is absent from the output and this fails.
r="$(mk_repo 0)"
cat > "$r/tests/falsify/run.sh" <<'STUB'
#!/usr/bin/env bash
printf 'ERROR: the pristine oracle is not green — refusing to measure\n'
i=0; while [[ "$i" -lt 20 ]]; do printf 'falsify: TIMEOUT after 120s: mutant-%s\n' "$i"; i=$((i+1)); done
exit 1
STUB
rc="$(run_verify "$r" 6)"
expect_rc "phase 6: a corpus that does not complete exits non-zero" 1 "$rc"
grep -q 'refusing to measure' "$TMP/out.log" \
  && pass "phase 6: a failed corpus surfaces run.sh's ERROR line, not just its notes" \
  || fail "phase 6: a failed corpus surfaces run.sh's ERROR line, not just its notes (got: $(grep -c '^.*falsify: TIMEOUT' "$TMP/out.log") note line(s), no ERROR)"
# Both passes print it, the corpus pass among its own lines and the deep pass
# among its: each is named as what did not complete.
[[ "$(grep -c 'refusing to measure' "$TMP/out.log")" == 2 ]] && ! grep -qF 'printed no ERROR: line' "$TMP/out.log" \
  && pass "phase 6: the corpus pass prints run.sh's ERROR line itself, as the deep pass does" \
  || fail "phase 6: the corpus pass prints run.sh's ERROR line itself, as the deep pass does -- $(grep -cF 'refusing to measure' "$TMP/out.log") time(s); $(grep -F 'printed no ERROR' "$TMP/out.log")"
grep -qF 'the falsify corpus did not complete — the ledger was not scored' "$TMP/out.log" \
  && pass "phase 6: the verdict names the corpus as the pass that did not complete" \
  || fail "phase 6: the verdict names the corpus as the pass that did not complete -- $(grep -F 'did not complete' "$TMP/out.log" | head -2 | tr '\n' ' ')"

# The run that most needs its log is the one that used to keep it least: Phase 6
# printed `tail -6` of the notes and then deleted the file, so the other fourteen
# and every `MUTANT|` record went with it (backlog F47).
f47_fail_kept="$(sed -n 's/^.*corpus run log kept at: //p' "$TMP/out.log" | head -1)"
if [[ -n "$f47_fail_kept" && -f "$f47_fail_kept" ]]; then
  pass "phase 6: a failed corpus keeps its run log, and says where"
  grep -q 'falsify: TIMEOUT after 120s: mutant-0$' "$f47_fail_kept" \
    && pass "phase 6: the kept log holds the notes the phase truncated away" \
    || fail "phase 6: the kept log holds the notes the phase truncated away -- mutant-0 is one of the fourteen that tail -6 dropped, and it is not in the file either"
  rm -f "$f47_fail_kept"
  # The deep pass keeps its own log on the same condition; it is named, and
  # removed here so the test leaves nothing in TMPDIR.
  f47_fail_kept_deep="$(sed -n 's/^.*deep pass log kept at: //p' "$TMP/out.log" | head -1)"
  [[ -n "$f47_fail_kept_deep" && -f "$f47_fail_kept_deep" ]] \
    && pass "phase 6: the deep pass's log is kept beside it, and named" \
    || fail "phase 6: the deep pass's log is kept beside it, and named -- '${f47_fail_kept_deep:-<no path was printed>}'"
  rm -f "${f47_fail_kept_deep:-}"
else
  fail "phase 6: a failed corpus keeps its run log, and says where -- '${f47_fail_kept:-<no path was printed>}' is gone"
  fail "phase 6: the kept log holds the notes the phase truncated away -- there is no file to read it from"
fi

# ── PHASE 6 MUST KEEP THE LOG IT TELLS YOU TO READ (backlog F47) ──────────────
# Phase 6 writes the whole corpus run — every `MUTANT|<verdict>|<identity>|…`
# record and every `falsify:` note — into one mktemp file, prints a handful of
# summary lines out of it, and then deletes it. Two of those summary lines are
# INSTRUCTIONS TO GO READ IT:
#
#   NOTE: N kill(s) arrived with NO assertion … Grep the log for
#         'KILLED WITH NO ASSERTION ATTACHED'.
#
# The path was never printed and the file was already gone by then, so the
# instruction named something the reader could neither identify nor open.
#
# Not hypothetical, and not cheap: the 2026-08-20 macOS run reported
# ASSERTLESS|2|227 — the first time F43's counter has ever fired, and a
# platform-specific finding by construction, since CI holds --max-assertless 0 —
# and the two mutant identities went into the delete with it. A second host run
# became the only way to learn which two.
#
# The premise here is a REPORT WITH SOMETHING TO CHASE, not a failure: the corpus
# exits 0, the ledger passes, and the only thing wrong is a non-zero assertless
# count. That is the path that had no test at all — the failed-corpus case above
# was the whole of Phase 6's coverage.
r="$(mk_repo 0)"
cat > "$r/tests/falsify/run.sh" <<'STUB'
#!/usr/bin/env bash
printf 'falsify: --jobs auto -> 4 (the OS reports 4 CPU(s))\n' >&2
printf 'falsify: KILLED WITH NO ASSERTION ATTACHED (signal=exit — the oracle exited non-zero without printing a FAIL: line, so nothing was observed asserting): tests/portability.sh:cond-negate:f47f47f47f47f47f47f47f47f47f47f47f47f47f\n' >&2
printf 'MUTANT|KILLED|tests/portability.sh:cond-negate:f47f47f47f47f47f47f47f47f47f47f47f47f47f|test-portability.sh|1|12|exit|900|  if command -v md5sum\n'
printf 'TARGET|tests/portability.sh|test-portability.sh|13|13|0|0|0|1000\n'
printf 'TOTAL|1|13|13|0|0|0|0|1000\n'
printf 'ASSERTLESS|2|13\n'
exit 0
STUB
rc="$(run_verify "$r" 6)"
expect_rc "phase 6: a clean corpus carrying an assertless kill still passes" 0 "$rc"

# The premise, asserted before the assertions that rest on it. Without this, a
# Phase 6 that printed nothing at all would satisfy everything below by never
# having pointed at the log in the first place.
grep -q 'arrived with NO assertion' "$TMP/out.log" \
  && pass "phase 6: a non-zero ASSERTLESS count is reported" \
  || fail "phase 6: a non-zero ASSERTLESS count is reported — the note never fired, so the retention assertions below have no premise"

f47_kept="$(sed -n 's/^.*corpus run log kept at: //p' "$TMP/out.log" | head -1)"
if [[ -n "$f47_kept" ]]; then
  pass "phase 6: the run log's path is printed when a note points at it"
else
  fail "phase 6: the run log's path is printed when a note points at it — no 'corpus run log kept at:' line, so the reader is told to grep a file whose name appears nowhere on screen"
fi

# The whole point: the file that instruction names is still there, and still
# holds the line the instruction says to grep for.
if [[ -n "$f47_kept" && -f "$f47_kept" ]]; then
  pass "phase 6: the run log still exists after the phase ends"
  grep -q 'KILLED WITH NO ASSERTION ATTACHED' "$f47_kept" \
    && pass "phase 6: the kept log holds the per-occurrence line the note names" \
    || fail "phase 6: the kept log holds the per-occurrence line the note names — the file survived but the evidence did not"
  grep -q '^MUTANT|KILLED|tests/portability.sh:cond-negate:' "$f47_kept" \
    && pass "phase 6: the kept log holds the per-mutant records that carry the identities" \
    || fail "phase 6: the kept log holds the per-mutant records that carry the identities"
  rm -f "$f47_kept"
  # The deep pass keeps its own log on the same condition; it is named, and
  # removed here so the test leaves nothing in TMPDIR.
  f47_kept_deep="$(sed -n 's/^.*deep pass log kept at: //p' "$TMP/out.log" | head -1)"
  [[ -n "$f47_kept_deep" && -f "$f47_kept_deep" ]] \
    && pass "phase 6: the deep pass's log is kept beside it, and named" \
    || fail "phase 6: the deep pass's log is kept beside it, and named -- '${f47_kept_deep:-<no path was printed>}'"
  rm -f "${f47_kept_deep:-}"
else
  fail "phase 6: the run log still exists after the phase ends — '${f47_kept:-<no path was printed>}' is gone, so 'Grep the log' names a file nobody can open"
  fail "phase 6: the kept log holds the per-occurrence line the note names — there is no file to read it from"
  fail "phase 6: the kept log holds the per-mutant records that carry the identities — there is no file to read it from"
fi

# THE OTHER DIRECTION, and the reason this is a retention RULE rather than
# "stop deleting": a verification with nothing to chase must leave nothing
# behind. A fix that simply dropped the `rm -f` would satisfy every assertion
# above while quietly filling $TMPDIR with one full corpus log per run.
r="$(mk_repo 0)"
cat > "$r/tests/falsify/run.sh" <<'STUB'
#!/usr/bin/env bash
printf 'TARGET|tests/portability.sh|test-portability.sh|13|13|0|0|0|1000\n'
printf 'TOTAL|1|13|13|0|0|0|0|1000\n'
printf 'ASSERTLESS|0|13\n'
exit 0
STUB
rc="$(run_verify "$r" 6)"
expect_rc "phase 6: a corpus with nothing to chase passes" 0 "$rc"
# Reached its own end. Without this, "no kept-at line" is equally true of a
# phase that aborted before it could print one.
grep -q 'survivor ledger: OK' "$TMP/out.log" \
  && pass "phase 6: the nothing-to-chase run reached the ledger step" \
  || fail "phase 6: the nothing-to-chase run reached the ledger step — the absence check below would pass on a phase that died early"
grep -q 'corpus run log kept at:' "$TMP/out.log" \
  && fail "phase 6: a run with nothing to chase deletes its log — it was kept instead, so every clean verification leaves a full corpus log behind in TMPDIR" \
  || pass "phase 6: a run with nothing to chase deletes its log"

# ── …but not the note each kill carries ──────────────────────────────────────
# run.sh follows every kill with NOTE|failline (bugs review TST-29): about two
# thousand of them over the corpus, which would bury the control-clock and
# reseed notes this re-print exists for. A red ratchet quotes the ones it needs.
r="$(mk_repo 0)"
cat > "$r/tests/falsify/run.sh" <<'STUB'
#!/usr/bin/env bash
printf 'TARGET|tests/portability.sh|test-portability.sh|13|13|0|0|0|1000\n'
printf 'NOTE|control-clock|tests/portability.sh|the watchdog fired 900ms past its 120s ceiling\n'
printf 'NOTE|failline|tests/portability.sh:cmp-flip:%s|L3 seq 1: FAIL: a kill\n' "$(printf '%040d' 0)"
# Cut at 600 bytes inside a character: read as text in a UTF-8 locale, grep
# said "binary file matches" for it.
printf 'NOTE|failline|tests/portability.sh:cmp-flip:%s|L3 seq 1: FAIL: a kill // \342\200\n' "$(printf '%040d' 1)"
printf 'TOTAL|1|13|13|0|0|0|0|1000\n'
printf 'ASSERTLESS|0|13\n'
exit 0
STUB
# In a UTF-8 locale, where GNU grep reads text that is not UTF-8 as binary.
u8=""; locs="$(locale -a 2>/dev/null)" || locs=""
for l in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
  if grep -qxF "$l" <<< "$locs"; then u8="$l"; break; fi
done
rc="$(LC_ALL="${u8:-${LC_ALL:-}}" run_verify "$r" 6)"
if [[ "$rc" == 0 ]] && grep -q 'NOTE|control-clock|' "$TMP/out.log" && ! grep -aq 'NOTE|failline|' "$TMP/out.log" \
   && ! grep -aq 'binary file matches' "$TMP/out.log"; then
  pass "phase 6: a kill's failline note is not re-printed, nor read as text; the other notes are"
else
  fail "phase 6: the failline notes (rc=$rc; control-clock $(grep -c 'NOTE|control-clock|' "$TMP/out.log"), failline $(grep -ac 'NOTE|failline|' "$TMP/out.log"), binary $(grep -ac 'binary file matches' "$TMP/out.log"))"
fi

# Nor the notes oracle selection writes per mutant (selection-miss,
# selection-rerun, order-rerun): one each for hundreds of project.sh's mutants.
# Its per-target notes are re-printed, and so is reseed.
r="$(mk_repo 0)"
cat > "$r/tests/falsify/run.sh" <<'STUB'
#!/usr/bin/env bash
printf 'TARGET|project.sh|test-x.sh|13|13|0|0|0|1000\n'
printf 'NOTE|selection-miss|project.sh:cmp-flip:%s|a subset survived\n' "$(printf '%040d' 1)"
printf 'NOTE|selection-rerun|project.sh:cmp-flip:%s|neither killed\n' "$(printf '%040d' 2)"
printf 'NOTE|order-rerun|project.sh:cmp-flip:%s|left the tree changed\n' "$(printf '%040d' 3)"
printf 'NOTE|reseed|project.sh:cmp-flip:%s|re-seeded\n' "$(printf '%040d' 3)"
printf 'NOTE|selection-total|-|subsets ran 40%% of the set\n'
printf 'NOTE|stop-at-kill|project.sh|quickest first\n'
printf 'TOTAL|1|13|13|0|0|0|0|1000\nASSERTLESS|0|13\n'
exit 0
STUB
rc="$(run_verify "$r" 6)"
if [[ "$rc" == 0 ]] && ! grep -qE 'NOTE\|(selection-miss|selection-rerun|order-rerun)\|' "$TMP/out.log" \
   && grep -q 'NOTE|selection-total|' "$TMP/out.log" && grep -q 'NOTE|stop-at-kill|' "$TMP/out.log" \
   && grep -q 'NOTE|reseed|' "$TMP/out.log"; then
  pass "phase 6: oracle selection's per-mutant notes are not re-printed; its per-target ones and reseed are"
else
  fail "phase 6: oracle selection's notes on screen (rc=$rc): $(grep -oE 'NOTE\|[a-z-]+' "$TMP/out.log" | tr '\n' ' ')"
fi

# ── PHASE 6'S ADVICE MUST NAME A KNOB THAT EXISTS (backlog F48) ───────────────
# The sibling of F47, in the same twenty lines and of the same species: an
# instruction the reader cannot act on. When more than a tenth of the corpus goes
# unmeasured, Phase 6 says "raise --timeout or reduce load" — and both numbers
# were hardcoded into the one invocation, with no variable, flag or argument that
# changed either. Following the advice meant editing the script mid-verification,
# or running tests/falsify/run.sh by hand and skipping the ratchet the phase
# exists to pair with it.
#
# Measured: the 2026-08-20 macOS run resolved --jobs auto to 18 on an 18-CPU host
# and lost 71 mutants to the 120s clock — 34 UNPROVEN, 14% unresolved, verdicts
# obtained for 230 of 264. The note fired correctly and named the right lever.
# The lever did not exist.
#
# The stub records the argv it was handed; the assertions read THAT, not the
# banner, because a banner that prints "timeout=600" while passing 120 is exactly
# the failure this is guarding against.
#
# `uname -s` is Linux here, faked by tests/lib-verify-repo.sh, so the defaults
# checked are the code's, not the host's (feature-gaps review GAP-32); each
# Darwin check below says `fake_kernel Darwin` and puts Linux back after.
[[ "$(PATH="$TMP/bin:$PATH" uname -s)" == "Linux" ]] \
  && pass "scaffold: the fake uname reports Linux" \
  || fail "scaffold: the fake uname reports Linux — every default checked below would be the host's"
r="$(mk_repo 0)"
cat > "$r/tests/falsify/run.sh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$TMP/falsify-argv.txt"
printf 'TARGET|tests/portability.sh|test-portability.sh|13|13|0|0|0|1000\n'
printf 'TOTAL|1|13|13|0|0|0|0|1000\n'
printf 'ASSERTLESS|0|13\n'
exit 0
STUB
rm -f "$TMP/falsify-argv.txt"
# EXPORTED ON PURPOSE, and the whole assertion is that it changes NOTHING.
#
# This is the exact condition the 2026-08-20 host run failed under. The first
# version of this case read `run_verify "$r" 6` with nothing set and called the
# result "an unset environment" — which asserted a property of whoever ran the
# suite, not of the code. The operator had FALSIFY_TIMEOUT=600 exported because
# Phase 6's own header tells them to, run_verify passed it straight through, and
# this file went red on the host while passing in CI and in the dev container.
# The falsify tier then skipped the target whose oracle it is, losing all 55
# mutants of tests/lib-verify-repo.sh (backlog F49).
#
# Asserting the DEFAULT while the environment loudly says otherwise is the only
# form of this that measures the script rather than the shell.
rc="$( export FALSIFY_JOBS=99 FALSIFY_TIMEOUT=99; run_verify "$r" 6 )"
expect_rc "phase 6: the default corpus invocation passes" 0 "$rc"
f48_argv="$(grep -v -e '--deep' "$TMP/falsify-argv.txt" 2>/dev/null || true)"
case "$f48_argv" in
  (*"--jobs auto"*"--timeout 120"*)
    pass "phase 6: the defaults survive an operator who exported the knobs ($f48_argv)" ;;
  (*)
    fail "phase 6: the defaults survive an operator who exported the knobs -- got '$f48_argv', so the suite is reading the developer's shell instead of the code" ;;
esac

# The override. Both knobs at once, and both different from the defaults, so a
# fix that wired up only one of them fails here.
rm -f "$TMP/falsify-argv.txt"
rc="$(run_verify "$r" 6 FALSIFY_JOBS=4 FALSIFY_TIMEOUT=600)"
expect_rc "phase 6: an overridden corpus invocation passes" 0 "$rc"
f48_argv="$(grep -v -e '--deep' "$TMP/falsify-argv.txt" 2>/dev/null || true)"
case "$f48_argv" in
  (*"--jobs 4"*"--timeout 600"*)
    pass "phase 6: FALSIFY_JOBS and FALSIFY_TIMEOUT reach the corpus ($f48_argv)" ;;
  (*)
    fail "phase 6: FALSIFY_JOBS and FALSIFY_TIMEOUT reach the corpus -- got '$f48_argv', so the note's 'raise --timeout' still names a knob nothing is connected to" ;;
esac
# Said out loud, not only obeyed: an operator who raised the clock has to be able
# to see, in the log they paste back, which clock the run actually used.
# Phase 6 runs the stub twice — the corpus, then the deep pass — and the stub
# APPENDS, so each call is read on its own line: the deep pass gets the same
# knobs, and the corpus call above is not the deep one standing in for it.
f48_deep="$(grep -e '--deep' "$TMP/falsify-argv.txt" 2>/dev/null || true)"
case "$f48_deep" in
  (*"--deep"*"--jobs 4"*"--timeout 600"*)
    pass "phase 6: the deep pass runs too, with the same knobs ($f48_deep)" ;;
  (*)
    fail "phase 6: the deep pass runs too, with the same knobs -- got '${f48_deep:-<no --deep call>}'" ;;
esac
[[ "$(grep -c . "$TMP/falsify-argv.txt" 2>/dev/null)" == 2 ]] \
  && pass "phase 6: exactly two runs, the corpus and the deep pass" \
  || fail "phase 6: exactly two runs, the corpus and the deep pass -- got: $(tr '\n' ';' < "$TMP/falsify-argv.txt" 2>/dev/null)"
grep -q 'running the corpus (jobs=4, timeout=600)' "$TMP/out.log" \
  && pass "phase 6: the banner reports the values actually used" \
  || fail "phase 6: the banner reports the values actually used -- it still says jobs=auto/timeout=120 while running something else, which is worse than not printing them at all"

# ── AND ON THE DARWIN BRANCH, WHICH CI NEVER TAKES ───────────────────────────
# The banner is written twice, once per platform, and only the Linux half was
# ever asserted. A 2026-08-28 change to the macOS half moved "→ 1 worker on
# macOS" BETWEEN the two values, breaking the grep above on macOS while CI
# stayed green -- and it surfaced as tests/lib-verify-repo.sh not being green on
# the pristine tree, three targets into a two-hour corpus run, which names
# neither the file nor the platform.
#
# `uname` is FAKED rather than the platform sniffed, the same way
# tests/test-falsify-run.sh exercises fr_fork_cost_cap's Darwin arm, so Linux CI
# runs this branch too. The fake is removed immediately: every other assertion
# in this file means the platform it is actually running on.
fake_kernel Darwin
[[ "$(PATH="$TMP/bin:$PATH" uname -s)" == "Darwin" ]] \
  && pass "scaffold: the fake uname reports Darwin" \
  || fail "scaffold: the fake uname reports Darwin — the Darwin-branch assertion below would be vacuous"
rc="$(run_verify "$r" 6 FALSIFY_JOBS=4 FALSIFY_TIMEOUT=600)"
fake_kernel Linux
grep -q 'running the corpus (jobs=4, timeout=600)' "$TMP/out.log" \
  && pass "phase 6: the DARWIN banner reports them in the same format" \
  || fail "phase 6: the DARWIN banner reports them in the same format -- got: $(grep -m1 'running the corpus' "$TMP/out.log")"
grep -q 'up to 4 workers on macOS' "$TMP/out.log" \
  && pass "  … and the branch under test really was the Darwin one" \
  || fail "  … and the branch under test really was the Darwin one — the fake uname did not take effect, so the assertion above proved nothing"

# BOTH AT ONCE, because the fix rests on an ordering nothing else here pins:
# run_verify removes the knobs with `env -u` and then hands `env` the caller's
# VAR=VALUE operands, and the argument only wins if operands are applied after
# options. That is true of GNU and BSD env alike, and "true of both" is exactly
# the kind of claim this repo has been burned by assuming (tests/portability.sh
# exists because of that class of difference). So it is measured, on whichever
# platform is running, rather than believed.
rm -f "$TMP/falsify-argv.txt"
rc="$( export FALSIFY_JOBS=99 FALSIFY_TIMEOUT=99; run_verify "$r" 6 FALSIFY_JOBS=4 FALSIFY_TIMEOUT=600 )"
expect_rc "phase 6: an explicit override beats an exported one, and still passes" 0 "$rc"
f48_argv="$(grep -v -e '--deep' "$TMP/falsify-argv.txt" 2>/dev/null || true)"
case "$f48_argv" in
  (*"--jobs 4"*"--timeout 600"*)
    pass "phase 6: a stated knob beats an inherited one ($f48_argv)" ;;
  (*)
    fail "phase 6: a stated knob beats an inherited one -- got '$f48_argv', so env applied its -u after the operands and the test cannot set what it is asserting on" ;;
esac

# ── Phase 6 re-prints the records that explain a slow oracle ─────────────────
# The corpus log is a mktemp deleted whenever the run is clean, so anything the
# summary does not re-print is gone the moment the run goes green. Two record
# kinds were being computed and then thrown away exactly then: BASELINE, each
# oracle's honest cost on a quiet machine — the number that separates "this
# oracle is slow" from "this machine was loaded" — and NOTE, which carries
# `control-clock`, i.e. how late the watchdog NOTICED as opposed to how long
# the oracle ran. A 120s ceiling recorded at 152.6s took a day to explain for
# want of them (backlog F63).
for rec in BASELINE NOTE TARGET TOTAL CONTROL CONTROLS; do
  if grep -qE "\\^\\([A-Z|]*\\b${rec}\\b[A-Z|]*\\)\\\\\\|" "$VERIFY"; then
    pass "phase 6 re-prints ${rec}| records from the corpus log"
  else
    fail "phase 6 re-prints ${rec}| records from the corpus log"
  fi
done

# ── PHASE 6 RUNS project.sh AS CI DOES (the user's choice, 2026-11-27) ───────
# CI's project-K shards run project.sh with --select-oracles --stop-at-kill, its
# common-K shards sandbox-common.sh, its reposh-K shards repo.sh, and its
# buildsh, projinit-K and syncsh shards build.sh, project-init.sh and
# sync-to-projects.sh (GAP-2), and no other shard uses either flag. Phase 6
# reads the targets from the falsify job's FALSIFY_PROJECT_TARGET,
# FALSIFY_COMMON_TARGET, FALSIFY_REPO_TARGET, FALSIFY_BUILD_TARGET,
# FALSIFY_PROJINIT_TARGET and FALSIFY_SYNC_TARGET in
# .github/workflows/hermetic-checks.yml beside
# tests/, runs every other target first (--exclude-target), then that one with
# the flags, then the deep pass, each ratcheted on its own. With no such
# workflow, or a name that is no active target, the corpus runs in one pass as
# before, and a NOTE says why. tests/test-falsify-shards.sh checks by effect
# that the two runs give each target the same flags.
p6_repo() {  # [$1=FALSIFY_PROJECT_TARGET's value] [$2=FALSIFY_COMMON_TARGET's, if any] [$3=FALSIFY_REPO_TARGET's, if any] [$4=FALSIFY_BUILD_TARGET's, if any] [$5=FALSIFY_PROJINIT_TARGET's, if any] [$6=FALSIFY_SYNC_TARGET's, if any] → a stub repo
  local r; r="$(mk_repo 0)"
  mkdir -p "$r/.github/workflows"
  printf 'jobs:\n  falsify:\n    env:\n      FALSIFY_PROJECT_TARGET: %s\n' "${1:-project.sh}" \
    > "$r/.github/workflows/hermetic-checks.yml"
  [[ -z "${2:-}" ]] || printf '      FALSIFY_COMMON_TARGET: %s\n' "$2" >> "$r/.github/workflows/hermetic-checks.yml"
  [[ -z "${3:-}" ]] || printf '      FALSIFY_REPO_TARGET: %s\n' "$3" >> "$r/.github/workflows/hermetic-checks.yml"
  [[ -z "${4:-}" ]] || printf '      FALSIFY_BUILD_TARGET: %s\n' "$4" >> "$r/.github/workflows/hermetic-checks.yml"
  [[ -z "${5:-}" ]] || printf '      FALSIFY_PROJINIT_TARGET: %s\n' "$5" >> "$r/.github/workflows/hermetic-checks.yml"
  [[ -z "${6:-}" ]] || printf '      FALSIFY_SYNC_TARGET: %s\n' "$6" >> "$r/.github/workflows/hermetic-checks.yml"
  # Lists the targets of $P6_LIST as run.sh does, a --target matching a path
  # or a basename, and fails to list at all under $P6_LIST_FAIL, or for the
  # deep pass only, as run.sh does when no deep row is left, under $P6_DEEP_NONE. Records each
  # other run's arguments and the two variables run.sh reads for the flags;
  # fails the run whose arguments hold $P6_FAIL_ON.
  cat > "$r/tests/falsify/run.sh" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do
  [[ "$a" == --list-targets ]] || continue
  [[ -z "${P6_LIST_FAIL:-}" ]] || exit 1
  if [[ -n "${P6_DEEP_NONE:-}" && " $* " == *" --deep "* ]]; then
    printf 'ERROR: --deep: no target of this selection is in deep.conf\n' >&2; exit 2
  fi
  want="" prev="" found=0
  for b in "$@"; do [[ "$prev" == --target ]] && want="$b"; prev="$b"; done
  for x in ${P6_LIST:-tests/portability.sh project.sh sandbox-common.sh repo.sh build.sh project-init.sh sync-to-projects.sh}; do
    if [[ -z "$want" || "$x" == "$want" || "${x##*/}" == "$want" ]]; then printf '%s\n' "$x"; found=1; fi
  done
  (( found )) || { printf 'ERROR: --target %s matches no active row\n' "$want" >&2; exit 2; }
  exit 0
done
printf '%s | select=%s stop=%s\n' "$*" "${FALSIFY_SELECT-<unset>}" "${FALSIFY_STOP_AT_KILL-<unset>}" >> "$P6_ARGV"
case " $* " in *" ${P6_FAIL_ON:-<none>} "*) printf 'ERROR: failing on purpose\n'; exit 1 ;; esac
t=tests/portability.sh prev=""
for b in "$@"; do [[ "$prev" == --target ]] && t="$b"; prev="$b"; done
printf 'TARGET|%s|test-x.sh|13|13|0|0|0|1000\nTOTAL|1|13|13|0|0|0|0|1000\nASSERTLESS|0|13\n' "$t"
exit 0
STUB
  printf '%s' "$r"
}
p6_line() { sed -n "${1}p" "$TMP/p6-argv.txt" 2>/dev/null; }
r="$(p6_repo)"
rm -rf "$TMP/p6-argv.txt" "$TMP/p6tmp"; mkdir -p "$TMP/p6tmp"
# Both variables exported, as a GAP-2 measurement leaves them: every run has
# them cleared, the project.sh pass getting the flags as arguments.
rc="$( export FALSIFY_SELECT=1 FALSIFY_STOP_AT_KILL=1
       run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" TMPDIR="$TMP/p6tmp" )"
expect_rc "phase 6: the corpus, project.sh and the deep pass all pass" 0 "$rc"
grep -qF 'verdicts obtained for 13/13 mutants (100%)' "$TMP/out.log" \
  && pass "phase 6: a pass says for how many of its mutants it obtained a verdict" \
  || fail "phase 6: a pass says for how many of its mutants it obtained a verdict -- $(grep -F 'verdicts obtained' "$TMP/out.log" | head -1)"
[[ "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 3 ]] \
  && pass "phase 6: three runs, the corpus without project.sh, project.sh, and the deep pass" \
  || fail "phase 6: three runs -- got: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
case "$(p6_line 1)" in
  (*"--select-oracles"*|*"--stop-at-kill"*|*"select=1"*|*"stop=1"*)
    fail "phase 6: the corpus runs without either flag -- got '$(p6_line 1)'" ;;
  (*"--exclude-target project.sh"*"--jobs auto"*"--timeout 120"*"select=<unset> stop=<unset>")
    pass "phase 6: the corpus leaves project.sh out, without either flag, the variables cleared" ;;
  (*) fail "phase 6: the corpus leaves project.sh out, without either flag, the variables cleared -- got '$(p6_line 1)'" ;;
esac
case "$(p6_line 2)" in
  (*"--target project.sh --select-oracles --stop-at-kill"*"--jobs auto"*"--timeout 120"*"select=<unset> stop=<unset>")
    pass "phase 6: project.sh runs with --select-oracles --stop-at-kill and the knobs, the variables cleared" ;;
  (*) fail "phase 6: project.sh runs with --select-oracles --stop-at-kill and the knobs -- got '$(p6_line 2)'" ;;
esac
case "$(p6_line 3)" in
  (*"--select-oracles"*|*"--stop-at-kill"*|*"select=1"*|*"stop=1"*)
    fail "phase 6: the deep pass runs without either flag -- got '$(p6_line 3)'" ;;
  (*"--deep"*"select=<unset> stop=<unset>")
    pass "phase 6: the deep pass runs without either flag, the variables cleared" ;;
  (*) fail "phase 6: the deep pass runs without either flag, the variables cleared -- got '$(p6_line 3)'" ;;
esac
grep -q 'survivor ledger (project.sh pass): OK' "$TMP/out.log" \
  && pass "phase 6: project.sh's run is ratcheted on its own" \
  || fail "phase 6: project.sh's run is ratcheted on its own (no 'survivor ledger (project.sh pass): OK')"
[[ -z "$(ls -A "$TMP/p6tmp" 2>/dev/null)" ]] \
  && pass "phase 6: a clean run of the three passes leaves nothing in TMPDIR" \
  || fail "phase 6: a clean run of the three passes leaves nothing in TMPDIR -- left: $(ls -A "$TMP/p6tmp" | tr '\n' ' ')"

# The knobs reach the project.sh pass, and its banner says which it used, on
# both platforms' branches.
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" FALSIFY_JOBS=4 FALSIFY_TIMEOUT=600)"
case "$(p6_line 2)" in
  (*"--target project.sh"*"--jobs 4"*"--timeout 600"*) pass "phase 6: FALSIFY_JOBS and FALSIFY_TIMEOUT reach the project.sh pass" ;;
  (*) fail "phase 6: FALSIFY_JOBS and FALSIFY_TIMEOUT reach the project.sh pass -- got '$(p6_line 2)'" ;;
esac
grep -q 'running project.sh with oracle selection, as CI does (jobs=4, timeout=600)' "$TMP/out.log" \
  && pass "phase 6: the project.sh pass's banner reports the values used" \
  || fail "phase 6: the project.sh pass's banner reports the values used -- got: $(grep -m1 'running project.sh' "$TMP/out.log")"
fake_kernel Darwin
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" FALSIFY_JOBS=4 FALSIFY_TIMEOUT=600)"
fake_kernel Linux
grep -q 'up to 4 workers on macOS' "$TMP/out.log" \
  && grep -q 'running project.sh with oracle selection, as CI does (jobs=4, timeout=600)' "$TMP/out.log" \
  && pass "phase 6: … and on the Darwin branch" \
  || fail "phase 6: … and on the Darwin branch -- got: $(grep -m1 'running project.sh' "$TMP/out.log")"

# A mktemp that says nothing, and that all is well: each pass says that it has no log.
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/mktemp"; chmod +x "$TMP/bin/mktemp"
rm -f "$TMP/p6-argv.txt"; expect_rc "phase 6: a mktemp that says nothing fails it" 1 "$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
rm -f "$TMP/bin/mktemp"
[[ "$(grep -c 'PHASE 6 FAILED.*mktemp failed' "$TMP/out.log")" == 3 && ! -s "$TMP/p6-argv.txt" ]] \
  && pass "phase 6: … and none of the three passes runs, each saying why" \
  || fail "phase 6: … and none of the three passes runs, each saying why -- runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null); $(grep 'FAILED' "$TMP/out.log" | tr '\n' ' ')"

# The passes are independent: a corpus run that fails still lets project.sh and
# the deep pass run and be scored, and every log is kept, each named, nothing
# else left in TMPDIR.
rm -rf "$TMP/p6-argv.txt" "$TMP/p6tmp"; mkdir -p "$TMP/p6tmp"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_FAIL_ON=--exclude-target TMPDIR="$TMP/p6tmp")"
expect_rc "phase 6: a corpus run that does not complete fails the phase" 1 "$rc"
[[ "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 3 ]] && grep -q 'survivor ledger (project.sh pass): OK' "$TMP/out.log" \
  && pass "phase 6: … and project.sh and the deep pass still run and are scored" \
  || fail "phase 6: … and project.sh and the deep pass still run and are scored -- runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
p6_kept=""
for lbl in 'corpus run log kept at: ' 'project.sh pass log kept at: ' 'deep pass log kept at: '; do
  p6_kept+="$(sed -n "s/^.*${lbl}//p" "$TMP/out.log" | head -1)"$'\n'
done
if [[ "$(grep -c . <<< "$p6_kept")" == 3 && "$(ls -A "$TMP/p6tmp" | sort)" == "$(xargs -n1 basename <<< "$p6_kept" | sort)" ]]; then
  pass "phase 6: … every pass's log is kept and named, and nothing else is left"
else
  fail "phase 6: … every pass's log is kept and named, and nothing else is left -- named: $(tr '\n' ' ' <<< "$p6_kept"); in TMPDIR: $(ls -A "$TMP/p6tmp" | tr '\n' ' ')"
fi
rm -rf "$TMP/p6tmp"

# A ratchet that rejects the ledger for project.sh's run alone fails the phase,
# saying which run.
r="$(p6_repo)"
cat > "$r/tests/falsify/check-ledger.sh" <<'STUB'
#!/usr/bin/env bash
while (( $# )); do
  if [[ "$1" == --run-output ]] && grep -q '^TARGET|project.sh|' "$2"; then exit 1; fi
  shift
done
exit 0
STUB
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
expect_rc "phase 6: a ledger rejected for project.sh's run fails the phase" 1 "$rc"
grep -q 'the survivor-ledger ratchet rejected tests/falsify/survivors.txt for the project.sh pass' "$TMP/out.log" \
  && grep -q 'survivor ledger: OK' "$TMP/out.log" \
  && pass "phase 6: … naming the project.sh pass, the corpus's ledger OK" \
  || fail "phase 6: … naming the project.sh pass, the corpus's ledger OK -- got: $(grep -E 'ratchet|survivor ledger' "$TMP/out.log" | tr '\n' ' ')"
while IFS= read -r k; do rm -f "$k"; done < <(sed -n 's/^.*log kept at: //p' "$TMP/out.log")

# run.sh, not this phase, says whether the name is a target: mgd-ai-containers
# lists its targets under base/, and run.sh takes a basename for --target.
r="$(p6_repo)"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST="base/tests/portability.sh base/project.sh")"
[[ "$rc" == 0 && "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 3 ]] && [[ "$(p6_line 2)" == *"--target project.sh --select-oracles"* ]] \
  && pass "phase 6: a target run.sh lists under base/ runs with oracle selection too" \
  || fail "phase 6: a target run.sh lists under base/ runs with oracle selection too -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
# The value is the falsify job's, read as YAML reads it: quoted, with a comment
# after it, beside the same key in other jobs.
r="$(p6_repo)"
printf 'jobs:\n  other:\n    env:\n      FALSIFY_PROJECT_TARGET: tests/portability.sh\n  falsify:\n    env:\n      FALSIFY_PROJECT_TARGET: "project.sh"  # its slices below\n  later:\n    env:\n      FALSIFY_PROJECT_TARGET: nosuch.sh\n' \
  > "$r/.github/workflows/hermetic-checks.yml"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
[[ "$rc" == 0 && "$(p6_line 2)" == *"--target project.sh --select-oracles"* ]] \
  && pass "phase 6: the falsify job's value is read, quoted and commented, not another job's" \
  || fail "phase 6: the falsify job's value is read, quoted and commented, not another job's -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
printf 'jobs:\n  other:\n    env:\n      FALSIFY_PROJECT_TARGET: project.sh\n  falsify:\n    env:\n      FALSIFY_SPLIT_TARGET: x.sh\n' \
  > "$r/.github/workflows/hermetic-checks.yml"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
[[ "$rc" == 0 && "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 2 ]] \
  && grep -q 'the falsify job sets no FALSIFY_PROJECT_TARGET' "$TMP/out.log" \
  && pass "phase 6: a key in another job only is not the falsify job's: one pass, saying why" \
  || fail "phase 6: a key in another job only is not the falsify job's: one pass, saying why -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
# A run.sh that cannot list its targets is said to be that, not a missing target.
r="$(p6_repo)"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST_FAIL=1)"
grep -q 'tests/falsify/run.sh could not list the falsify targets' "$TMP/out.log" \
  && ! grep -q 'no active falsify target here' "$TMP/out.log" \
  && pass "phase 6: a run.sh that cannot list its targets is named as such" \
  || fail "phase 6: a run.sh that cannot list its targets is named as such -- got: $(grep -m1 'NOTE' "$TMP/out.log")"

# Where the workflow names no active target, the corpus runs in one pass, and a
# NOTE says why; so it does where there is no workflow (every stub repo above).
r="$(p6_repo nosuch.sh)"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
expect_rc "phase 6: a workflow naming no active target still passes" 0 "$rc"
[[ "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 2 ]] && ! grep -q -e '--target\|--exclude-target' "$TMP/p6-argv.txt" \
  && grep -q "FALSIFY_PROJECT_TARGET is 'nosuch.sh', which is no active falsify target here" "$TMP/out.log" \
  && pass "phase 6: … in one pass and the deep pass, saying why" \
  || fail "phase 6: … in one pass and the deep pass, saying why -- runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null); note: $(grep -m1 'FALSIFY_PROJECT_TARGET' "$TMP/out.log")"
rm -f "$r/.github/workflows/hermetic-checks.yml"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
[[ "$rc" == 0 && "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 2 ]] \
  && grep -q 'no .github/workflows/hermetic-checks.yml beside tests/' "$TMP/out.log" \
  && pass "phase 6: with no workflow, one pass and the deep pass, saying why" \
  || fail "phase 6: with no workflow, one pass and the deep pass, saying why -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"

# All six keys set (sandbox-common.sh's, repo.sh's, build.sh's,
# project-init.sh's and sync-to-projects.sh's shards, GAP-2, the user's
# choice): the corpus leaves the six out, each then runs with the flags and is
# ratcheted on its own, then the deep pass.
r="$(p6_repo project.sh sandbox-common.sh repo.sh build.sh project-init.sh sync-to-projects.sh)"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
if [[ "$rc" == 0 && "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 8 ]] \
   && [[ "$(p6_line 1)" == *"--exclude-target project.sh --exclude-target sandbox-common.sh --exclude-target repo.sh --exclude-target build.sh --exclude-target project-init.sh --exclude-target sync-to-projects.sh --jobs"* && "$(p6_line 1)" != *--select-oracles* ]] \
   && [[ "$(p6_line 2)" == *"--target project.sh --select-oracles --stop-at-kill"* ]] \
   && [[ "$(p6_line 3)" == *"--target sandbox-common.sh --select-oracles --stop-at-kill"* ]] \
   && [[ "$(p6_line 4)" == *"--target repo.sh --select-oracles --stop-at-kill"* ]] \
   && [[ "$(p6_line 5)" == *"--target build.sh --select-oracles --stop-at-kill"* ]] \
   && [[ "$(p6_line 6)" == *"--target project-init.sh --select-oracles --stop-at-kill"* ]] \
   && [[ "$(p6_line 7)" == *"--target sync-to-projects.sh --select-oracles --stop-at-kill"* ]] \
   && [[ "$(p6_line 8)" == *--deep* ]] \
   && grep -q 'survivor ledger (sandbox-common.sh pass): OK' "$TMP/out.log" \
   && grep -q 'survivor ledger (repo.sh pass): OK' "$TMP/out.log" \
   && grep -q 'survivor ledger (build.sh pass): OK' "$TMP/out.log" \
   && grep -q 'survivor ledger (project-init.sh pass): OK' "$TMP/out.log" \
   && grep -q 'survivor ledger (sync-to-projects.sh pass): OK' "$TMP/out.log" \
   && grep -q 'running sandbox-common.sh with oracle selection, as CI does' "$TMP/out.log" \
   && grep -q 'running repo.sh with oracle selection, as CI does' "$TMP/out.log" \
   && grep -q 'running build.sh with oracle selection, as CI does' "$TMP/out.log" \
   && grep -q 'running project-init.sh with oracle selection, as CI does' "$TMP/out.log" \
   && grep -q 'running sync-to-projects.sh with oracle selection, as CI does' "$TMP/out.log" \
   && ! grep -q 'NOTE: the falsify job' "$TMP/out.log"; then
  pass "phase 6: FALSIFY_COMMON_TARGET's, FALSIFY_REPO_TARGET's, FALSIFY_BUILD_TARGET's, FALSIFY_PROJINIT_TARGET's and FALSIFY_SYNC_TARGET's targets run with the flags too, each ratcheted on its own"
else
  fail "phase 6: FALSIFY_COMMON_TARGET's, FALSIFY_REPO_TARGET's, FALSIFY_BUILD_TARGET's, FALSIFY_PROJINIT_TARGET's and FALSIFY_SYNC_TARGET's targets run with the flags too, each ratcheted on its own -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
fi
# The two keys naming one target: it runs once.
r="$(p6_repo project.sh project.sh)"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
[[ "$rc" == 0 && "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 3 && "$(grep -c -e '--target project.sh' "$TMP/p6-argv.txt")" == 1 ]] \
  && [[ "$(p6_line 1)" == *"--exclude-target project.sh --jobs"* ]] \
  && pass "phase 6: two keys naming one target run it once" \
  || fail "phase 6: two keys naming one target run it once -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
# One target named by its path under base/ and by its basename (mgd-ai-containers)
# is one row to run.sh: it runs once.
r="$(p6_repo project.sh base/project.sh)"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST="base/tests/portability.sh base/project.sh")"
[[ "$rc" == 0 && "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 3 && "$(grep -c -e '--select-oracles' "$TMP/p6-argv.txt")" == 1 ]] \
  && pass "phase 6: one target named two ways runs once" \
  || fail "phase 6: one target named two ways runs once -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
# A workflow with only FALSIFY_PROJECT_TARGET (mgd-ai-containers' today): the
# note for the other key says what it means and nothing about the corpus pass,
# which project.sh is still left out of.
r="$(p6_repo)"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
[[ "$rc" == 0 && "$(p6_line 2)" == *"--target project.sh --select-oracles"* ]] \
  && grep -q 'NOTE: the falsify job sets no FALSIFY_COMMON_TARGET, so no target runs with CI.s oracle selection by that key\.' "$TMP/out.log" \
  && ! grep -q 'one pass' "$TMP/out.log" \
  && pass "phase 6: a key the workflow does not set is named for itself, the other still selected" \
  || fail "phase 6: a key the workflow does not set -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null); notes: $(grep 'NOTE' "$TMP/out.log" | tr '\n' ' ')"
# A FALSIFY_COMMON_TARGET that is no active target is named, and the other key's
# target still runs with the flags.
r="$(p6_repo project.sh nosuch.sh)"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
[[ "$rc" == 0 && "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 3 && "$(p6_line 2)" == *"--target project.sh --select-oracles"* ]] \
  && grep -q "FALSIFY_COMMON_TARGET is 'nosuch.sh', which is no active falsify target here: nothing runs with oracle selection by that key" "$TMP/out.log" \
  && pass "phase 6: a FALSIFY_COMMON_TARGET that is no target is named, and project.sh still runs with the flags" \
  || fail "phase 6: a FALSIFY_COMMON_TARGET that is no target -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null); note: $(grep -m1 'FALSIFY_COMMON_TARGET' "$TMP/out.log")"

# The falsify job's keys are read as YAML reads them: quotes around a value
# are taken off, and a value with a quote at one end only keeps it, naming
# nothing run.sh lists.
r="$(p6_repo "'project.sh'" "xsandbox-common.sh'")"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt")"
if [[ "$rc" == 0 && "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 3 && "$(p6_line 2)" == "--target project.sh --select-oracles"* ]] \
   && grep -qF "the falsify job's FALSIFY_COMMON_TARGET is 'xsandbox-common.sh'', which is no active falsify target here" "$TMP/out.log"; then
  pass "phase 6: a quoted key is read without its quotes, and one with a single quote names no target"
else
  fail "phase 6: a quoted key is read without its quotes, and one with a single quote names no target -- rc=$rc, runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
fi
# A run that measured no mutant (TOTAL 0) reports no share of verdicts, and
# its ledger is still scored.
r="$(mk_repo 0)"
printf '#!/usr/bin/env bash\nprintf "TOTAL|1|0|0|0|0|0|0|0\\nASSERTLESS|0|0\\n"\n' > "$r/tests/falsify/run.sh"
rc="$(run_verify "$r" 6)"
if [[ "$rc" == 0 ]] && grep -qF 'survivor ledger: OK' "$TMP/out.log" && ! grep -qiF 'division by 0' "$TMP/out.log"; then
  pass "phase 6: a run of no mutants divides by nothing, and its ledger is scored"
else
  fail "phase 6: a run of no mutants divides by nothing, and its ledger is scored -- rc=$rc, $(grep -iE 'division|ledger|verdicts' "$TMP/out.log" | head -3 | tr '\n' ' ')"
fi

# ── ON macOS PHASE 6 IS OPT-IN, AND RUNS THE HOST'S TARGETS (GAP-32) ─────────
# The user's choice, 2026-12-06, on the Mac agent's measurements (feature-gaps
# review GAP-32, its 2026-12-05 note): the whole corpus took about 62 hours at
# one worker there, and Phase 6 at its defaults ended red after about 15, while
# CI runs the whole corpus on every pull request. So on macOS an unset PHASES
# leaves 6 out and says how to ask for it; asked for, it runs at the 300 s
# clock four workers need, and skips the targets that run only inside a Linux
# container (tests/falsify/container-only.conf), whose verdicts on BSD userland
# say nothing about the code that ships. Linux keeps every default.
r="$(mk_repo 0)"
fake_kernel Darwin
: > "$WITNESS_LOG"
rc="$(run_verify "$r" "")"
fake_kernel Linux
if [[ "$rc" == 0 ]] && ! grep -qE '^STUB:run\.sh$' "$WITNESS_LOG" \
   && grep -qF 'RESULT: PASSED — phases [4 5 7]' "$TMP/out.log" \
   && grep -qF 'PHASES=6 bash ./verify-on-host.sh' "$TMP/out.log"; then
  pass "GAP-32 macOS: an unset PHASES leaves Phase 6 out and names the PHASES=6 that runs it"
else
  fail "GAP-32 macOS: an unset PHASES leaves Phase 6 out and names the PHASES=6 that runs it -- rc=$rc, falsify ran: $(grep -cE '^STUB:run\.sh$' "$WITNESS_LOG"), $(grep -m1 'RESULT:' "$TMP/out.log")"
fi
: > "$WITNESS_LOG"
rc="$(run_verify "$r" "")"
if [[ "$rc" == 0 ]] && grep -qE '^STUB:run\.sh$' "$WITNESS_LOG" \
   && grep -qF 'RESULT: PASSED — phases [4 5 6 7]' "$TMP/out.log" \
   && ! grep -qF 'PHASES=6 bash ./verify-on-host.sh' "$TMP/out.log"; then
  pass "GAP-32 Linux: an unset PHASES still runs Phase 6, with no opt-in note"
else
  fail "GAP-32 Linux: an unset PHASES still runs Phase 6, with no opt-in note -- rc=$rc, falsify ran: $(grep -cE '^STUB:run\.sh$' "$WITNESS_LOG"), $(grep -m1 'RESULT:' "$TMP/out.log")"
fi

# container-only.conf is read line by line, a blank line and a comment
# skipped and a last line with no newline after it kept, and each name is
# matched against every row run.sh lists. This run comes before the ones with
# the real file below: a read loop damaged to never end hangs on that file,
# and must fail here first.
r="$(p6_repo)"
printf 'entrypoint.sh|x\n\nservices.d/redis.sh|y\n# a comment\nrepo-git-reset.sh|z' > "$r/tests/falsify/container-only.conf"
rm -f "$TMP/p6-argv.txt"
fake_kernel Darwin
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST="tests/portability.sh project.sh entrypoint.sh base/services.d/redis.sh repo-git-reset.sh")"
fake_kernel Linux
co_ok=1
for n in entrypoint.sh base/services.d/redis.sh repo-git-reset.sh; do
  [[ "$(p6_line 1)" == *"--exclude-target $n "* ]] || co_ok=0
done
# A blank line or the comment taken for a target would be named in a NOTE as
# one this tree has no falsify target for.
if [[ "$rc" == 0 && "$co_ok" == 1 ]] && grep -qF 'skips the 3 falsify targets that run only inside a Linux container' "$TMP/out.log" \
   && ! grep -qF 'that this tree has no falsify target for' "$TMP/out.log"; then
  pass "GAP-32 macOS: container-only.conf is read whole, blank lines and comments skipped, its last line kept"
else
  fail "GAP-32 macOS: container-only.conf is read whole, blank lines and comments skipped, its last line kept -- rc=$rc, corpus run: $(p6_line 1), NOTE: $(grep -F 'no falsify target for' "$TMP/out.log")"
fi

# Asked for on macOS: the container-only targets this tree has are left out of
# the corpus pass and the deep pass, each as the row run.sh listed
# (mgd-ai-containers lists base/services.d/redis.sh where the file says
# services.d/redis.sh, and --exclude-target takes only a whole row or its
# basename); the clock is 300 s; and a name this tree has no target for is
# named and passed over, not handed to run.sh, which would refuse it. The stub
# lists three of the file's names.
r="$(p6_repo)"
cp "$REPO_DIR/tests/falsify/container-only.conf" "$r/tests/falsify/container-only.conf"
gap32_list="tests/portability.sh project.sh sandbox-common.sh entrypoint.sh base/services.d/redis.sh repo-git-reset.sh"
# The stub lists three of the file's names, so the rest are named as having no
# target here: counted from the file, so a row added to it moves the number.
gap32_none=$(( $(grep -cvE '^[[:space:]]*(#|$)' "$r/tests/falsify/container-only.conf") - 3 ))
rm -f "$TMP/p6-argv.txt"
fake_kernel Darwin
rc="$( export FALSIFY_JOBS=99 FALSIFY_TIMEOUT=99
       run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST="$gap32_list" )"
fake_kernel Linux
gap32_ok=1
for n in entrypoint.sh base/services.d/redis.sh repo-git-reset.sh; do
  [[ "$(p6_line 1)" == *"--exclude-target $n "* && "$(p6_line 3)" == *"--exclude-target $n "* ]] || gap32_ok=0
done
[[ "$(p6_line 1)" == *"--exclude-target project.sh "* ]] || gap32_ok=0
for n in services.d/redis.sh agent-tmp.sh services.d/mongo.sh install-agent-skills.sh; do
  [[ "$(cat "$TMP/p6-argv.txt" 2>/dev/null)" != *"--exclude-target $n "* ]] || gap32_ok=0
done
if [[ "$rc" == 0 && "$gap32_ok" == 1 ]]; then
  pass "GAP-32 macOS: the container-only targets this tree has are left out of the corpus and the deep pass, by the rows run.sh listed"
else
  fail "GAP-32 macOS: the container-only targets left out -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
fi
case "$(p6_line 1)" in
  (*"--jobs auto"*"--timeout 300"*) pass "GAP-32 macOS: the default clock is 300 s, the workers still auto ($(p6_line 1))" ;;
  (*) fail "GAP-32 macOS: the default clock is 300 s, the workers still auto -- got '$(p6_line 1)'" ;;
esac
case "$(p6_line 2)" in
  (*"--target project.sh --select-oracles --stop-at-kill"*"--timeout 300"*) pass "GAP-32 macOS: the project.sh pass gets the same clock" ;;
  (*) fail "GAP-32 macOS: the project.sh pass gets the same clock -- got '$(p6_line 2)'" ;;
esac
grep -qF 'skips the 3 falsify targets that run only inside a Linux container' "$TMP/out.log" \
  && grep -qF 'up to 4 workers on macOS' "$TMP/out.log" \
  && grep -qE "names $gap32_none that this tree has no falsify target for, and skips nothing for them: .*agent-tmp\\.sh" "$TMP/out.log" \
  && pass "GAP-32 macOS: the banner says how many targets it skips and why, and names those it has no target for" \
  || fail "GAP-32 macOS: the banner says how many targets it skips and why -- got: $(grep -E 'skips|workers on macOS' "$TMP/out.log" | cut -c1-160 | tr '\n' ' ')"
# And on Linux none of it: the same tree, the same file, 120 s, nothing skipped.
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST="$gap32_list")"
if [[ "$rc" == 0 && "$(p6_line 1)" == *"--timeout 120"* && "$(cat "$TMP/p6-argv.txt" 2>/dev/null)" != *"--exclude-target entrypoint.sh"* ]] \
   && ! grep -qF 'run only inside a Linux container' "$TMP/out.log"; then
  pass "GAP-32 Linux: the clock stays 120 s and no container-only target is skipped"
else
  fail "GAP-32 Linux: the clock stays 120 s and no container-only target is skipped -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
fi
# A deep pass the skips leave with no target is skipped with a NOTE on macOS,
# not run to a refusal that fails the phase; on Linux, which skips nothing, it
# is not even asked about, and runs.
rm -f "$TMP/p6-argv.txt"
fake_kernel Darwin
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST="$gap32_list" P6_DEEP_NONE=1)"
fake_kernel Linux
[[ "$rc" == 0 && "$(grep -c . "$TMP/p6-argv.txt" 2>/dev/null)" == 2 && "$(cat "$TMP/p6-argv.txt" 2>/dev/null)" != *"--deep"* ]] \
  && grep -qF 'NOTE: every target of the deep pass runs only inside a Linux container, so macOS skips the deep pass.' "$TMP/out.log" \
  && pass "GAP-32 macOS: a deep pass with no target left is skipped, saying so, and the phase passes" \
  || fail "GAP-32 macOS: a deep pass with no target left is skipped, saying so -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
rm -f "$TMP/p6-argv.txt"
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST="$gap32_list" P6_DEEP_NONE=1)"
[[ "$rc" == 0 && "$(p6_line 3)" == *"--deep"* ]] && ! grep -qF 'skips the deep pass' "$TMP/out.log" \
  && pass "GAP-32 Linux: the deep pass is not asked about, and runs" \
  || fail "GAP-32 Linux: the deep pass is not asked about, and runs -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
# A macOS tree whose run.sh cannot list its targets skips nothing, and says so.
rm -f "$TMP/p6-argv.txt"
fake_kernel Darwin
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST="$gap32_list" P6_LIST_FAIL=1)"
fake_kernel Linux
[[ "$rc" == 0 && "$(cat "$TMP/p6-argv.txt" 2>/dev/null)" != *"--exclude-target"* ]] \
  && grep -qF 'NOTE: tests/falsify/run.sh could not list the falsify targets, so macOS skips no falsify target.' "$TMP/out.log" \
  && pass "GAP-32 macOS: a run.sh that cannot list its targets skips nothing, and a NOTE says so" \
  || fail "GAP-32 macOS: a run.sh that cannot list its targets skips nothing -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"
# A macOS tree with no such file skips nothing, and says so.
rm -f "$r/tests/falsify/container-only.conf" "$TMP/p6-argv.txt"
fake_kernel Darwin
rc="$(run_verify "$r" 6 P6_ARGV="$TMP/p6-argv.txt" P6_LIST="$gap32_list")"
fake_kernel Linux
[[ "$rc" == 0 && "$(cat "$TMP/p6-argv.txt" 2>/dev/null)" != *"--exclude-target entrypoint.sh"* ]] \
  && grep -qF 'no tests/falsify/container-only.conf' "$TMP/out.log" \
  && pass "GAP-32 macOS: with no container-only.conf nothing is skipped, and a NOTE says so" \
  || fail "GAP-32 macOS: with no container-only.conf nothing is skipped, and a NOTE says so -- rc=$rc runs: $(tr '\n' ';' < "$TMP/p6-argv.txt" 2>/dev/null)"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
