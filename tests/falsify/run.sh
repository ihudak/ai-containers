#!/usr/bin/env bash
# tests/falsify/run.sh — the mutation tier's runner: damage ONE line of a target
# file, run the hermetic test that covers it, and record whether anything
# noticed. A mutant nothing noticed — a SURVIVOR — is evidence that an assertion
# is missing or cannot fail.
#
#   bash tests/falsify/run.sh [--target <file>] [--exclude-target <file>] [--list-targets]
#                            [--jobs N|auto] [--timeout S]
#                            [--operators <list> | --deep] [--max-unproven-pct N]
#                            [--max-assertless N] [--controls N] [--select-oracles]
#                            [--stop-at-kill] [--slice K/N]
#
#   --select-oracles        per-mutant oracle selection (feature-gaps review
#                           GAP-2). For a target whose oracle field names two or
#                           more tests, each test is run ONCE with the target
#                           traced (xtrace to a file, `file:line` per command),
#                           and each mutant then runs only the tests whose trace
#                           covers its statement, on the whole set's clock. A
#                           subset that kills with an assertion decides; one
#                           that SURVIVES or TIMES OUT is followed by the rest of
#                           the set (NOTE|selection-miss when a survivor's rest
#                           kills); anything else by the whole set
#                           (NOTE|selection-rerun after either). So every
#                           verdict is the whole set's, except that after a
#                           timeout a FAIL: line from the rest is a kill even if
#                           the whole set would have hung before printing it. A
#                           test red on its own on
#                           the pristine tree turns selection off for its
#                           target. A line no test
#                           traced (inside a command bash reports at another of
#                           its lines) takes the tests that traced the nearest
#                           statement above and below it in its function. A test
#                           that leaves no trace is run once more against the
#                           target gutted: if it still passes it is selected for
#                           no mutant, otherwise (it extracts a function, or runs
#                           a renamed copy) for every one.
#                           Also FALSIFY_SELECT=1.
#   --stop-at-kill          end a mutant's run at the first test that printed
#                           a FAIL: line (feature-gaps review GAP-2), and,
#                           where the tests have clocks, that test itself
#                           within a second or so of the line. One such
#                           line makes the mutant KILLED, and what comes after
#                           it in the test and in the set adds nothing to that
#                           verdict but its run time. The stop alone changes
#                           one verdict: what comes AFTER that line and breaks
#                           a setup (SCAFFOLD-FAILED) would make the whole set
#                           UNPROVEN; here the mutant is KILLED, by the
#                           assertion that was seen failing. (And a kill's
#                           signal: the driver exits 1 when it stops, and a
#                           later test's timeout is not seen.) Only a mutant's
#                           runs stop: the baseline, the coverage pass and the
#                           controls run every test.
#                           The target's tests also run QUICKEST FIRST, so
#                           the run reaches the test that fails before it has
#                           paid for the slow ones. That order is used only if
#                           a second baseline, on a freshly seeded tree, is
#                           green in it; the controls run in it too. It comes
#                           from the rough times in tests/falsify/test-times.conf
#                           where that lists at least half of the target's tests, and
#                           then the second baseline and the coverage pass run
#                           beside the first one, --jobs of them at once, all
#                           over before the first mutant. Otherwise it comes
#                           from the first baseline's times, and they run one
#                           after the other. The list is an order and nothing
#                           else: every test of the set runs, listed or not,
#                           and an old or damaged list costs only time.
#                           FALSIFY_TEST_TIMES names another file. Against the usual
#                           order a verdict can differ in two ways. Where a
#                           test is stopped by its clock or its setup breaks,
#                           which of that test and the one that fails runs
#                           first decides between UNPROVEN and KILLED. And
#                           where the MUTANT makes one test leave something
#                           another reads, the order decides whether the
#                           reader sees it, and a mutant that SURVIVES the
#                           usual order can be KILLED or UNPROVEN in this one.
#                           So a mutant that did not survive the order, any
#                           of whose runs left the worker tree changed, is run
#                           again, the whole set in the usual order on a tree
#                           seeded afresh, and that verdict is recorded
#                           (NOTE|order-rerun). The check is `git
#                           status` once the run has ended: a leftover that is
#                           gone by then (the test that read it removed it) or
#                           that `git status` does not show (a file git
#                           ignores, an empty directory, one under .git, one
#                           outside the tree) is not seen, and the order's
#                           verdict stands. Opt-in, used by the project-K,
#                           common-K, reposh-K, buildsh, projinit-K and syncsh
#                           shards and verify-on-host.sh Phase 6's runs of
#                           project.sh, sandbox-common.sh, repo.sh, build.sh,
#                           project-init.sh and sync-to-projects.sh.
#                           Also FALSIFY_STOP_AT_KILL=1.
#   --deep                  the per-target deep pass (feature-gaps review
#                           GAP-4): only the targets tests/falsify/deep.conf
#                           names, each under ONLY the extra operators that
#                           file gives it (stmt-delete, stream-flip). The four
#                           default operators are the shards' job; this pass
#                           adds what a target earned by a measured score, and
#                           nothing else. Refused together with --operators.
#                           FALSIFY_DEEP_CONF overrides the file (tests).
#   --slice K/N             run the K-th of N slices of each selected target's
#                           mutants (feature-gaps review GAP-28: project.sh's
#                           mutants take ~1,600 worker-minutes, ~4.5 CI jobs'
#                           worth; bugs review TST-43: repo-git-reset.sh's and
#                           the rest's jobs neared their 90-min cap). A
#                           target's distinct identities are dealt in the
#                           order the generator emits them, each to the
#                           slice holding the fewest mutants so far, so every
#                           mutant sharing an identity is in one slice, slices
#                           1..N of one tree cover the target exactly once, and
#                           the expensive stretches of a file are spread over
#                           every slice. Round-robin dealing gave project.sh's
#                           slices 176 to 250 mutants, the largest 89 min on
#                           four workers; this deal gives each 195 to 197.
#                           The identities dealt to other slices are recorded
#                           (ELSEWHERE|), so check-ledger.sh skips their
#                           entries as unmeasured rather than stale. A slice
#                           that would hold no mutant of a target is refused,
#                           in a run of several targets too: N is larger than
#                           that target's distinct identities (CI's rest-K
#                           shards: their N may not pass the smallest of
#                           theirs). With --list-targets each target
#                           is printed as `<target> K/N`.
#   --exclude-target <file> every active target BUT this one: the complement of
#                           --target <file>, so a run of each covers the corpus
#                           exactly once whatever is added to it later. That is
#                           how CI splits the corpus over its jobs. Given more
#                           than once, every one named is left out (CI's
#                           rest-K shards leave out each target that has a
#                           shard of its own). A name that matches no active row is
#                           refused, as for --target: a typo would silently run
#                           the file twice. An empty name is refused for both
#                           options.
#   --list-targets          print the targets the selection chose, one per
#                           line, and run nothing. tests/test-falsify-shards.sh
#                           drives CI's falsify step through it to prove the
#                           shards cover the corpus exactly once.
#   --jobs auto             workers = min(what the OS reports, the cgroup CPU
#                           quota). `nproc` reads the affinity mask and does not
#                           see a `--cpus` quota, so it over-reports inside a
#                           container — see fr_cpu_budget for the measurement.
#   --max-unproven-pct N    fail the run when more than N% of mutants produced
#                           no verdict. Opt-in: an UNPROVEN mutant is machine
#                           state, so only the REFERENCE environment sets it.
#   FALSIFY_BASELINE_ATTEMPTS=N   how many times the PRISTINE baseline may be
#                           re-run when the oracle reports it could not SET
#                           ITSELF UP (default 3). Environment only — there is no
#                           flag. ONLY that channel is retried: an oracle that
#                           goes red with a FAIL: line is a statement about the
#                           code and is taken at its word on the first attempt.
#   --controls N            interleave N PRISTINE oracle runs per target, in real
#                           worker slots, under the same load as the mutants
#                           around them. A control that FAILS means the oracle
#                           went red without any mutation present, so the kills
#                           in that run may be the machine's rather than the
#                           damage's — the run says so and exits non-zero.
#                           Default 2; 0 disables. (backlog F30, F32)
#   --max-assertless N      fail the run when more than N kills arrived with no
#                           FAIL: line — the oracle exited non-zero without
#                           being seen to assert anything. Unlike the unproven
#                           fraction this is a property of the oracle's CODE,
#                           not of the machine, so it is satisfiable everywhere
#                           at once and CI passes 0. Opt-in all the same: see
#                           the note beside the check for why.
#
# ── THE OUTPUT FORMAT (the survivor ledger's input; parse THIS, not stderr) ────
# Every machine-readable record goes to STDOUT, pipe-delimited, one per line.
# Progress, warnings and errors go to STDERR and are never part of the contract.
#
#   RUN|repo=<path>|conf=<path>|jobs=<n>|timeout=<s>|operators=<list>|targets=<n>|mutants=<n>
#   NOTE|selection|<target>|<detail>   --select-oracles: what the coverage pass
#              traced, per oracle (a line count, NONE, ALL or
#              ALL(red-when-traced)), or `off: …` when an oracle is red on its
#              own and the target's mutants run the whole set.
#   NOTE|selection-miss|<identity>|<detail>   a selected subset survived and the
#              rest of the set killed (or, after a NOTE|order-rerun, the
#              whole set in the usual order did): the verdict is the full set's.
#   NOTE|selection-rerun|<identity>|<detail>   a selected subset neither killed
#              with an assertion nor survived: after a timeout the rest of the
#              set ran, otherwise the whole set, and the verdict is the set's.
#   NOTE|selection-total|-|<detail>   once, at the end of a --select-oracles
#              run: how many mutants were misses and reruns.
#   NOTE|test-times|<target>|<test>=<s> ...   --stop-at-kill: how long each test
#              took, the slower of the two where both baselines ran at once: what
#              test-times.conf is renewed from (its header has the command).
#   NOTE|fixed-part|<target>|<ms>ms before the first mutant: <how>
#              the baselines and the coverage pass, which every slice pays again.
#   NOTE|test-clocks|<target>|<test>=<s> ...   each test's own clock, from
#              the baseline (FALSIFY_TEST_CLOCK=0: none).
#   NOTE|set-clock|<target>|<s>s, not <s>s: <why>   the clock of the whole set for
#              this target's mutants and controls, where --timeout times the
#              set's size is less than its baselines showed that it needs here.
#   NOTE|test-clock|<identity>|<test> (<s>s)   the test whose own clock stopped
#              this mutant's oracle.
#   NOTE|stop-at-kill|<target>|<detail>   --stop-at-kill: this target's mutants
#              were run to their first FAIL: line, not to the end of the set,
#              and in which order: quickest first, or the usual one and why.
#   NOTE|order-rerun|<identity>|<detail>   --stop-at-kill: the mutant was
#              KILLED or UNPROVEN quickest first and one of its runs left the
#              worker tree changed, so the whole set ran again in the usual
#              order; the verdict is that run's. It stands in for a
#              NOTE|selection-rerun, which NOTE|selection-total then does not
#              count.
#   NOTE|reseed|<target>|<detail>   the baseline or a control left the worker
#              tree changed, and its slot was re-seeded before a mutant ran in
#              it (after a mutant's own run: NOTE|reseed|<identity>|…).
#   SLICE|<target>|<K>/<N>|<mutants-kept>|<mutants-generated>   --slice:
#              one per target, after the OPERATORS| records.
#   ELSEWHERE|<identity>|<K>/<N>   --slice: one per distinct identity of a
#              target dealt to another slice K of N. Generated, not measured
#              here: check-ledger.sh skips an entry for it.
#   OPERATORS|<target>|<list>      one per target, right after RUN: the
#              operators that target's mutants were generated with. The ledger
#              gate scopes its stale/obsolete checks by them, so a deep pass and
#              a default pass can each be scored against the one ledger.
#   BASELINE|<target>|<oracle>|PASS|<ms>
#   MUTANT|<verdict>|<identity>|<oracle>|<seq>|<lineno>|<signal>|<ms>|<mutated-line>
#   NOTE|<what>|<identity>|<detail>
#   NOTE|failline|<identity>|L<lineno> seq <seq>[ by <test>]: <the oracle's
#              first FAIL: line and up to six non-blank lines it printed under
#              it, joined with ` // `, cut to 600 bytes (falsify_fail_note)>
#              after each KILLED mutant that printed one. ` by <test>` names the
#              member of the oracle set that printed it (falsify_fail_test), and
#              is left out where run-all.sh's header for it cannot be found.
#   TARGET|<target>|<oracle>|<total>|<killed>|<survived>|<unproven>|<timeouts>|<ms>
#   TOTAL|<targets>|<total>|<killed>|<survived>|<unproven>|<timeouts>|<unresolved-pct>|<ms>
#   ASSERTLESS|<kills-with-no-failline>|<killed>
#   CONTROL|PASS\x7cFAIL|<target>|<oracle>|<n>|<signal>|<ms>
#   CONTROLS|<controls-run>|<controls-failed>
#   SKIPPED|<target>|<oracle>|<mutants-not-attempted>|<reason>
#   UNATTEMPTED|<skipped-targets>|<skipped-mutants>|<mutants-generated>
#
#   <reason> on SKIPPED is one of: no-test-matched (the oracle name matched no
#              test at all), baseline-scaffold (the oracle could not SET ITSELF
#              UP, FR_BASELINE_ATTEMPTS times running — the environment), or
#              baseline-not-green (it ran and went red — the oracle). The three
#              send a reader to three different places and must not be collapsed.
#
#   identity   <file>:<operator>:<sha1-of-trimmed-original-line> — the ledger
#              identity, NEVER file:line, because a line number changes on every
#              edit above it while the sha1 of the line does not.
#   verdict    KILLED | SURVIVED | UNPROVEN. UNPROVEN means nothing was observed
#              asserting — the oracle timed out, said it could not set ITSELF
#              up, or was killed by a SIGNAL — in every case without ever
#              printing a FAIL: line. It is not a kill and must not be read as
#              one — see the note on falsify_verdict. It is ACCEPTED in the
#              ledger like a survivor but NOT REQUIRED there: the timeout that
#              produced it is a property of the machine, and a ratchet that
#              cannot be satisfied everywhere at once is not a ratchet (backlog
#              F27; check-ledger.sh's check B carries the same note). The price
#              of that exemption is that unproven mutants leave the measured set
#              silently, which is what --max-unproven-pct bounds.
#   oracle     the row's oracle field verbatim, which may name SEVERAL tests (under
#              --select-oracles, the subset that decided, when one did)
#              separated by commas. They are one invocation, not several: a
#              target's code can be driven by more tests than the single one
#              that is dedicated to it, and naming only that one made real kills
#              read as survivors. A FAIL: from any member is this target's kill.
#   seq        1-based index of this mutant within its target's generated list.
#              Identity is NOT unique on its own: a line holding two `&&` yields
#              two logic-flip mutants that share operator AND sha1. seq (with
#              lineno) is what tells those two apart; identity is what survives
#              an unrelated edit elsewhere in the file.
#   signal     what happened: `exit`, `failline`, `timeout`, `scaffold`,
#              `signal`, joined by `+`, or `none` for a survivor. `timeout`
#              WITHOUT `failline` yields UNPROVEN, never KILLED;
#              `timeout+failline` is a genuine kill that merely ran long.
#              `scaffold` means the oracle said it could not set ITSELF up — it
#              outranks every other signal and always yields UNPROVEN, because a
#              test that never ran cannot have noticed anything (see
#              falsify_has_scaffold_failure). `signal` means the oracle was
#              TERMINATED rather than having exited: `wait` returned 128+N, the
#              signature the OOM killer leaves on a memory-capped host running
#              $(nproc) workers. It is never combined with `exit`, because the
#              driver did not choose that status (see falsify_died_of_signal).
#   <mutated-line> is LAST because a shell line may itself contain a `|`. A
#              parser reads the first 8 fields and takes the rest verbatim.
#
# MUTANT lines stream in COMPLETION order, so with --jobs > 1 they are not
# ordered. Each line is self-describing; sort downstream if order matters.
#
# ── end of --help ─────────────────────────────────────────────────────────────
# Everything below this line is design rationale for a reader of the source, not
# reference material for a caller, and fr_usage stops here. It stops on THIS
# MARKER rather than on a line number: `sed -n '2,60p'` was the previous rule,
# the block grew past it, and --help ended mid-sentence on "They are one
# invocation, not several: a" while four emitted record types sat below the cut
# undocumented. A number cannot notice that it has gone stale; a marker moves
# with the text it delimits.
#
# ── ISOLATION: THE WORKING TREE IS NEVER MUTATED ──────────────────────────────
# This is the single most damaging thing this harness could get wrong, so it is
# structural rather than careful:
#
#   1. A PRISTINE CACHE is seeded once from the repo — every tracked file plus
#      .git (~20 MB here). Nothing ever writes into it after that.
#   2. Each worker slot gets its OWN tree, copied from that cache.
#   3. A mutant is written into a WORKER tree, the oracle runs there, and the
#      file is restored from the cache immediately afterwards.
#   4. After the restore the worker tree is compared against the fingerprint it
#      had when it was seeded (`git status --porcelain`). An oracle that leaves
#      the tree changed — a mutated tests/integration/mutate.sh that actually
#      applies a patch, say — would otherwise contaminate every LATER mutant in
#      that slot and report kills that measure the debris. A mismatch re-seeds
#      the slot from the cache and says so with a NOTE| line.
#
# The repo itself is only ever READ. tests/integration/mutate.sh patches the real
# tree on purpose, for hand-driven demonstrations; this runner is the opposite
# choice, and both are correct for their purpose.
#
# ── THE ORACLE IS `tests/run-all.sh <name>`, NEVER THE TEST FILE ──────────────
# The verdict is then literally the suite's own code path, so the two cannot
# drift: the driver's "exited 0 but printed FAIL:" and "exited 0 but asserted
# nothing" gates are part of the oracle, for free. It is invoked in the WORKER
# tree, so it runs that tree's copy of the suite (tests/run-all.sh is #EXCLUDED
# from mutation — a mutated measuring instrument measures nothing).
#
# Two relied-upon properties of that driver, both asserted by
# tests/test-falsify-run.sh rather than assumed here:
#   * a filter matching NOTHING exits 2. Every mutant would otherwise be
#     reported KILLED by a misspelled oracle name that ran zero tests. This
#     runner refuses to mutate a target whose oracle is not green on the
#     PRISTINE tree, and names rc=2 for what it is.
#   * a DIRTY tree does not by itself change the verdict. It cannot be allowed
#     to: a worker tree always has one modified file — the mutant. If tree
#     dirtiness alone failed an oracle (mutate.sh's `cmd_apply` does carry a
#     `git diff --quiet` gate), every kill would be spurious.
#
# KILLED = the oracle exited non-zero OF ITS OWN ACCORD, OR its output carries a
# `FAIL:` line. A TIMEOUT alone is UNPROVEN, not KILLED, and so is a SIGNAL
# DEATH — 128+N is the process being shot, not the driver reporting failures. The disjunction is not redundant. The exit code is
# exactly the signal that rots — run-all.sh's own header records a real case of
# a test printing FAIL: lines and exiting 0 anyway — and the driver's own gate
# for that is anchored at `^FAIL:`, so an INDENTED `  FAIL:` still slips past it
# and reports PASS. The oracle therefore runs with -v (the test's own output is
# streamed into what we read) and the FAIL:-line check is not anchored.
#
# ── WHICH TARGETS ─────────────────────────────────────────────────────────────
# The uncommented rows of tests/falsify/targets.conf, parsed by
# derive-targets.sh --rows (one grammar, one parser). GREPPED-ONLY rows are
# skipped by category. An active EXECUTED-PARTIAL row mutates only the functions
# it names (generate.sh's FALSIFY_FUNCTIONS): mutating the whole file when only
# some functions are ever executed manufactures survivors that measure a
# missing harness rather than a missing assertion.
#
# ── ENV ───────────────────────────────────────────────────────────────────────
#   FALSIFY_REPO       repo to mutate copies of      (default: this repo)
#   FALSIFY_CONF       targets map                   (default: ./targets.conf)
#   FALSIFY_JOBS       worker slots                  (default: 1)
#   FALSIFY_TIMEOUT    per-mutant seconds            (default: 60)
#   FALSIFY_TEST_CLOCK=0  no clock per test (below); the set's clock only
#   FALSIFY_STOP_AT_KILL=1  --stop-at-kill
#   FALSIFY_OPERATORS  passed through to generate.sh; name `stream-flip` to
#                      reach the operator that is off by default
#   FALSIFY_KEEP=1     keep the scratch trees for inspection
#
# Exit: 0 the run completed (survivors are DATA, not failure) · 1 an operational
# failure (an oracle not green on the pristine tree, a worker that produced no
# verdict) · 2 usage, or a selection that matches nothing.
#
# SOURCEABLE: sourcing defines the functions and runs nothing, so a test can
# drive falsify_seed_tree / falsify_run_oracle / the verdict predicates directly
# instead of asserting on this file's source text.

FR_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FR_TESTS_DIR="$(cd "$FR_HERE/.." && pwd)"
FR_GENERATE="$FR_HERE/generate.sh"
FR_DERIVE="$FR_HERE/derive-targets.sh"

FR_REPO="${FALSIFY_REPO:-$(cd "$FR_TESTS_DIR/.." && pwd)}"
FR_CONF="${FALSIFY_CONF:-$FR_HERE/targets.conf}"
# ── the effective CPU budget ──────────────────────────────────────────────────
# `nproc` IS NOT THE NUMBER OF CPUS THIS PROCESS MAY BURN. It reads the affinity
# MASK, while `docker run --cpus=N` — which is how this repo's own sandbox.sh
# starts every container, defaulting to 1.0 — imposes a CFS QUOTA and leaves the
# mask alone. Inside such a container nproc reports the HOST's count, and
# `--jobs $(nproc)` oversubscribes the quota by whatever the ratio happens to be.
#
# That is a correctness question, not a throughput one. Every worker runs a
# whole run-all.sh, so the oversubscription lands on the per-mutant clock that
# --timeout is measured against — and a mutant that trips it is scored UNPROVEN,
# which check-ledger.sh deliberately does not require an entry for. A mutant
# that WAS killed therefore leaves the measured set with nothing failing.
#
# Measured here, one target (tests/lib-verify-repo.sh: 49 mutants, no structural
# timeouts), nproc 12, cgroup quota 8, verdicts identical on every row:
#
#   --jobs        1     2     4     8*    12    16    32     48
#   wall        55s   31s   20s   16s   15s   15s   17s    18s
#   ms/mutant  1041  1124  1351  1901  2881  3539  7541  11294
#                                ^quota  ^nproc
#
# Wall-clock stops improving AT the quota and then gets worse, while the
# per-mutant clock climbs to 10.9x. Going from the quota to nproc's 12 buys one
# second of wall-clock and spends 52% of every mutant's timeout budget.
# How many PRISTINE control runs to interleave among each target's mutants.
# See fr_run_control: this is the only thing that asks "is this oracle green
# UNDER THESE CONDITIONS", which is the question a per-target baseline taken on
# a quiet machine cannot answer (backlog F30, F32).
FR_CONTROLS="${FALSIFY_CONTROLS:-2}"

# HOW MANY TIMES THE PRISTINE BASELINE MAY BE RE-RUN, and ONLY for the one
# channel that says the oracle never ran at all. See fr_run_baseline.
FR_BASELINE_ATTEMPTS="${FALSIFY_BASELINE_ATTEMPTS:-3}"
FR_MAX_UNPROVEN_PCT="${FALSIFY_MAX_UNPROVEN_PCT:-}"
FR_MAX_ASSERTLESS="${FALSIFY_MAX_ASSERTLESS:-}"
FR_CGROUP="${FALSIFY_CGROUP:-/sys/fs/cgroup}"

fr_host_cpus() {   # what the OS reports, before any quota is applied
  local n
  n="$( (command -v nproc >/dev/null 2>&1 && nproc) || sysctl -n hw.ncpu 2>/dev/null || echo 4 )"
  [[ "$n" =~ ^[1-9][0-9]*$ ]] || n=4
  printf '%s' "$n"
}

# The cgroup CPU quota in whole CPUs, or NOTHING when there is no quota. Both
# layouts are read because both are in service: v2 states it in one file as
# "<quota> <period>" (or the literal `max`), v1 in two files where -1 means
# unlimited. Anything unparseable is treated as "no quota" — this must never
# invent a limit that is not there.
fr_quota_cpus() {
  local q p n
  if [[ -r "$FR_CGROUP/cpu.max" ]]; then
    read -r q p < "$FR_CGROUP/cpu.max" || return 0
  elif [[ -r "$FR_CGROUP/cpu/cpu.cfs_quota_us" && -r "$FR_CGROUP/cpu/cpu.cfs_period_us" ]]; then
    read -r q < "$FR_CGROUP/cpu/cpu.cfs_quota_us" || return 0
    read -r p < "$FR_CGROUP/cpu/cpu.cfs_period_us" || return 0
  else
    return 0
  fi
  # ONE rejection, deliberately. v2 spells "no quota" as the literal `max`, v1
  # spells it -1, and a layout nobody has met yet will spell it a third way —
  # all three are the same answer, and one guard that states it (a positive
  # integer pair, or no quota) is worth more than three that each catch one
  # spelling. Three DID exist here, and the test could not break any of them
  # individually: an assertion no single change can falsify is not a guard.
  [[ "$q" =~ ^[1-9][0-9]*$ && "$p" =~ ^[1-9][0-9]*$ ]] || return 0
  # FLOOR, and never zero: half a CPU of quota still gets one worker, because
  # zero workers is not a smaller measurement, it is no measurement.
  n=$(( q / p ))
  (( n < 1 )) && n=1
  printf '%s' "$n"
}

# The PERFORMANCE-core count, or NOTHING on a machine whose cores are all the
# same. Apple Silicon reports two performance levels and `hw.ncpu` sums them as
# if they were equals, which for this tier's fork-heavy oracles they are not.
#
# Measured on the host, 2026-08-22 (backlog F59): hw.ncpu 18 = 6 performance
# cores + 12 efficiency cores, no SMT. `--jobs auto` took all 18 and a pristine
# CONTROL of tests/lib-verify-repo.sh went from 445.8s (red) to 251s (green)
# when the same run was repeated at 8. The single whole-tree lint that target's
# neighbour runs costs 3.7-5.2s idle there against 2.2s of CPU — under half the
# elapsed time is computation, the rest is process creation, which is exactly
# the work that collapses when it lands on an efficiency core.
#
# This is F38's third face. F38 fixed `nproc` reading an affinity mask inside a
# quota'd container; F59's first half was the host count ignoring a VM's
# reservation; this is the count treating unequal cores as equal. Every one of
# them is the same error: the number the OS reports is not the number available
# to the work.
#
# Deliberately NOT `docker info`. Subtracting the VM's reservation gives the
# same 6 on this machine, and the agreement is a coincidence of one
# configuration rather than evidence the two agree in general — but the P-core
# count is derivable from sysctl alone, needs no daemon round-trip in an
# otherwise hermetic runner, and stays correct when Docker is not running at
# all. It also names the real constraint: the workload, not a co-tenant.
fr_perf_cpus() {
  local n
  n="$(sysctl -n hw.perflevel0.logicalcpu 2>/dev/null)" || return 0
  [[ "$n" =~ ^[1-9][0-9]*$ ]] || return 0
  printf '%s' "$n"
}

# THE CONSTRAINT ON DARWIN IS NOT CORES, IT IS FORK THROUGHPUT, and every other
# probe here counts cores. Each falsify worker runs a whole run-all.sh, which
# forks constantly, and macOS is far slower at that than Linux — measured on one
# Apple Silicon host (12 logical CPUs, 64 GB), one target, whole corpus:
#
#   oracle baseline    136 ms on Linux   vs   2514 ms there   (~18x, unloaded)
#
#   --jobs auto (12)   many controls red, oracles red on PRISTINE trees, no score
#   --jobs 4           2 of 26 controls red, 4 mutants over a 300s clock, no score
#   --jobs 1           clean: controls green, every target scored
#
# A failed control invalidates every kill recorded near it, so the cap is the
# only value OBSERVED clean rather than the largest that might work.
#
# 2 WAS ONCE ON THAT LIST AS A CLEAN NEGATIVE, AND THAT WAS RETRACTED: two
# confounds, both ours (a second falsify job on the same machine throughout, and
# a run predating the fix below this comment, so one oracle was red
# DETERMINISTICALLY rather than from load). A number obtained under a bug the
# number was being used to reason about is not a measurement. That left
# everything above 1 UNMEASURED rather than refuted, and this comment asked for
# the run.
#
# HERE IS THAT RUN. 2026-08-29, same Apple Silicon host (18 logical = 6
# performance + 12 efficiency), whole corpus, `--jobs 6 --timeout 120` against
# the `--jobs 1` run of the previous night:
#
#            mutants   wall     per mutant   controls   unproven   timeouts
#   jobs=1       519   97.1m     11.22 s      30 / 30       0          1
#   jobs=6       548   84.9m      9.29 s      32 / 32       2          8
#
# SIX WORKERS BOUGHT 21 %. Not 6x, not 2x -- 1.21x, because the constraint is a
# GLOBAL fork/exec throughput ceiling rather than a per-core one, so adding
# workers divides the same throughput instead of adding to it. The per-mutant
# cost on the most expensive target moved 4.8x the wrong way for it: median
# 43.5s -> 207.0s on tests/lib-verify-repo.sh, taking 66 % of that target's
# clock where one worker took 14 %.
#
# AND IT COST MEASUREMENT. Every one of the 519 shared mutants got the same
# verdict at 6 workers as at 1 -- except two, and both moved KILLED -> UNPROVEN:
# tests/bash-dialect-lint.sh's f204b4ce pair ran 128.9s under one worker and
# ~300s under six, never reaching the assertion that had been observed failing.
# An UNPROVEN mutant is not owed a ledger entry, so check-ledger.sh scored that
# run OK: the coverage claim stayed green while the coverage dropped by two.
# That is the exact silent shrinkage --max-unproven-pct exists to bound, bought
# for 12 minutes on a hundred-minute run.
#
# So the cap stayed at 1, for a measured reason rather than a retracted one.
# Controls stayed green and no verdict was INVERTED, so the failure mode is
# fewer answers rather than wrong ones -- which is why the knobs are left open:
# an operator who wants the 21 % can take it with FALSIFY_JOBS, and should raise
# FALSIFY_TIMEOUT with it, because the clock is what the load consumes first.
#
# AND THEN IT WAS MEASURED AGAIN, AND THE CAP IS 4. 2026-12-05, the Mac agent
# (feature-gaps review GAP-32, PLAT-13): an Apple M5 Pro (6 performance + 12
# efficiency cores), macOS 27.2.1, group.sh's slice of 27 mutants at
# `--timeout 120`:
#
#            wall      speed-up   summed mutant time   verdicts
#   jobs=1   1,865 s     1.00x         1,709 s          27 killed
#   jobs=2     939 s     1.99x             --           27 killed
#   jobs=4     588 s     3.17x         1,903 s          27 killed
#
# Four workers paid 11 % more per mutant and bought 3.17 times the throughput,
# and no verdict moved. What load ate was the clock: one mutant that took 115 s
# alone reached the 120 s clock at four, killed only because its FAIL: line came
# first. So verify-on-host.sh's Phase 6 gives macOS a 300 s clock with this cap.
# 4 is the most workers observed clean, as 1 was before: more were not measured,
# nor were the largest targets under load (PLAT-14), so the cap is that number
# and not the performance-core count fr_perf_cpus reads.
#
# It lives HERE, in the budget, and not in verify-on-host.sh — where it was
# first written and where it was wrong twice over. `auto` means "work out a
# sensible number", so a platform that needs a different number needs a
# different `auto`, not a different caller: someone running
# `tests/falsify/run.sh --jobs auto` by hand got no benefit from the caller-side
# version at all. And verify-on-host.sh substituting its own number made the
# DEFAULT platform-dependent, which broke test-verify-exit-code.sh's assertion
# that the script uses its own defaults rather than the operator's shell — on
# macOS only, invisible to CI, found by a host run.
fr_fork_cost_cap() {
  [[ "$(uname -s)" == "Darwin" ]] || return 0
  printf '4'
}

fr_cpu_budget() {   # workers this host can actually run: min(reported, quota, perf, fork cost)
  local budget quota perf cap
  budget="$(fr_host_cpus)"
  quota="$(fr_quota_cpus)"
  perf="$(fr_perf_cpus)"
  cap="$(fr_fork_cost_cap)"
  # Each narrows and none widens, so the order of these does not matter and a
  # probe that returns nothing costs nothing.
  if [[ -n "$quota" ]] && (( quota < budget )); then budget="$quota"; fi
  if [[ -n "$perf" ]] && (( perf < budget )); then budget="$perf"; fi
  if [[ -n "$cap" ]] && (( cap < budget )); then budget="$cap"; fi
  printf '%s' "$budget"
}

FR_JOBS="${FALSIFY_JOBS:-1}"
FR_TIMEOUT="${FALSIFY_TIMEOUT:-60}"
# ── A CLOCK PER TEST, BESIDE THE SET'S ───────────────────────────────────────
# The set's clock is --timeout times its size, and a mutant that hangs ONE test
# paid all of it: 72 minutes for sandbox.sh's 24 tests at 180 s, a third of a
# measured sample's CPU in five mutants (feature-gaps review GAP-2). So each test
# also gets a clock of its own, in tests/run-all.sh (RA_TEST_CLOCKS): five times
# what it took on the pristine baseline (rounded up a second), never less than
# --timeout. Five, not three: under ten workers the slowest oracle took 2.5 times
# its quiet time (test-git-internals-ro.sh, 357 s against 143 s), and a clock
# that stops a test the load merely slowed makes an UNPROVEN that excuses a
# survivor. A test stopped by its clock is a timeout here, as the set's clock
# is, and the run stops with it, as it did under the set's clock, where the hung
# test held the rest back: run on in the same tree, a later test could fail on
# what the stopped one left, a kill the mutant never earned (review of the GAP-2
# clock). run-all.sh names the stopped test in RA_CLOCKED_FILE, not only in the
# output, where a test's own line could pass for one or hide it. The baseline
# itself and --select-oracles' coverage pass run without clocks.
FR_TEST_CLOCK="${FALSIFY_TEST_CLOCK:-1}"
[[ "$FR_TEST_CLOCK" == 0 ]] || FR_TEST_CLOCK=1
FR_RA_CLOCKS=""   # this target's "<test>=<seconds> ...", once its baseline is in
FR_SET_CLOCK=""   # this target's set clock, where --timeout times its size is too little (fr_set_clock)
FR_RA_TIMES=""    # where the baseline records each test's time
FR_RA_ORDER=""    # --stop-at-kill: this target's tests quickest first, once a baseline proved that order green
FR_TARGET=""
FR_EXCLUDE=()
FR_LIST_TARGETS=0
FR_SLICE=""                  # --slice K/N, "" when the whole target runs
FR_DEEP=0
FR_DEEP_CONF="${FALSIFY_DEEP_CONF:-$FR_HERE/deep.conf}"
FR_OPS=()      # per target: the operator list it is generated with, "" = the run's
FR_FUNCS=()    # per target: an EXECUTED-PARTIAL row's functions, "" = the whole file
FR_SELECT="${FALSIFY_SELECT:-0}"
# --stop-at-kill. FR_STOP_NOW is what falsify_run_oracle reads, and only
# fr_run_mutant sets it, for its own runs: every other caller (the baseline, the
# coverage pass, a control, a test that sources this file) runs the whole set.
FR_STOP="${FALSIFY_STOP_AT_KILL:-0}"
FR_STOP_NOW=""   # never the caller's: one in the environment would stop the baseline and the controls
declare -A FR_SEL=()     # "<target>|<lineno>" → the oracles whose trace covers that line's statement
declare -A FR_SEL_ON=()  # "<target>" → 1 once its coverage pass has run
FR_SEL_MISS=0
FR_SEL_RERUN=0
FR_COV_PIDS=() # the coverage pass's jobs, so an interrupt reaches them
FR_BASE_PIDS=() # the two baselines, where they run beside it (test-times.conf)
FR_TEST_TIMES="${FALSIFY_TEST_TIMES:-$FR_HERE/test-times.conf}"

# The suite driver, as a repo-relative path DERIVED from where this file lives,
# not hardcoded: upstream keeps tests/ at the repo root, the mgd port keeps the
# engine in base/ with tests/ one level up, and both must resolve their own
# run-all.sh.
FR_DRIVER_REL="${FR_TESTS_DIR#"$(cd "$FR_TESTS_DIR/.." && pwd)"/}/run-all.sh"

# ── micro-helpers ─────────────────────────────────────────────────────────────
# EPOCHREALTIME, not a forked `date`: this runs thousands of times per run. The
# decimal separator is locale-dependent, so both are stripped.
fr_now_us() { local t="${EPOCHREALTIME//[.,]/}"; printf '%s' "$t"; }
fr_ms_since() { local t="${EPOCHREALTIME//[.,]/}"; printf '%s' "$(( ( t - $1 ) / 1000 ))"; }
fr_warn() { printf 'falsify: %s\n' "$*" >&2; }
# Milliseconds as seconds, for notes that must report a MEASUREMENT rather than
# repeat back the setting they were configured with. Non-numeric input yields
# `?` rather than a shell arithmetic error: this formats a field parsed out of a
# worker's record, and a note is the wrong place to die.
fr_secs() {   # <milliseconds> → "N.Ms", or "?" when the record carried no number
  case "${1:-}" in
    (''|*[!0-9]*) printf '?' ;;
    (*)           printf '%d.%ds' $(( $1 / 1000 )) $(( ( $1 % 1000 ) / 100 )) ;;
  esac
}
fr_err()  { printf 'ERROR: %s\n' "$*" >&2; }

# ── who armed a timeout flag ──────────────────────────────────────────────────
# The token written into a slot's timeout flag, and the sentence printed when the
# flag turns out to belong to somebody else. Both are FUNCTIONS, and both are
# pure, because the open question they serve is an identification problem: a
# watchdog from another invocation killed a live oracle twice in one run and the
# NOTE could not say which one, because it printed the FOREIGN token with nothing
# to compare it against (backlog F53).
#
# `<label>.<pid>.<microseconds>`. $BASHPID, never $$ — inside a forked worker $$
# is still the top-level shell's pid, which every slot would share, which is the
# property F50 was fixed to establish. The LABEL is what F53 adds: a bare pid
# names a process that has already exited by the time anyone reads it, while
# `s3.m47` names the slot and the mutant whose watchdog wrote it.
fr_token() {   # <label> → this invocation's timeout-flag token
  printf '%s.%s.%s' "${1:-?}" "$BASHPID" "$(fr_now_us)"
}

# ARMING THE FLAG MUST BE ATOMIC. `printf '%s' "$token" > "$flag"` is TWO steps:
# the redirection creates and truncates the destination, and only then does the
# token land in it. A reader between those steps sees a file that EXISTS and
# does not yet hold the token — and falsify_flag_is_mine can only report that as
# somebody else's.
#
# That is not a theory. Measured on macOS, 2026-08-20, --jobs 32 --timeout 5:
#
#   slot 1 held a timeout flag armed by s1.m2.67442.1787254686507373, not by
#   this invocation, whose own token was s1.m2.67442.1787254686507373
#
# The same string, on both sides of "not by this invocation". The predicate read
# the flag once and got an incomplete file; the reporter read it again a few
# microseconds later and got the whole token. There was never a foreign
# watchdog — the leak F53 was filed for is a worker mistaking its OWN flag,
# because the write it was racing had no atomicity.
#
# The rename removes the window: a reader sees no file, or the whole token.
# Never a half-written one. mv within a directory is a rename, so there is no
# instant at which the destination exists holding part of the token.
falsify_arm_flag() {   # <flagfile> <token> → 0 iff the flag now holds the token
  local tmp="$1.$BASHPID.arming"
  printf '%s' "$2" > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$1" || { rm -f "$tmp"; return 1; }
}

fr_foreign_note() {   # <ident> <slot> <foreign token> <own token> → the NOTE line
  printf 'NOTE|foreign-timeout-flag|%s|slot %s held a timeout flag armed by %s, not by this invocation, whose own token was %s\n' \
    "$1" "$2" "$3" "$4"
}

# ── the two verdict predicates ────────────────────────────────────────────────
# Deliberately one tiny function each, and each one line of logic:
# tests/test-falsify-run.sh BREAKS them one at a time (rewriting the body to
# `return 1`) and requires a known-killable mutant to flip to SURVIVED, which is
# only a proof if each signal can be disabled on its own.
falsify_exit_kills() {   # <oracle exit status> → 0 when that status is a kill
  [[ "$1" -ne 0 ]] && ! falsify_died_of_signal "$1"
}

# THE ORACLE DID NOT EXIT — IT WAS TERMINATED BY A SIGNAL, and `wait` reports
# that as 128+N. That is not the driver counting failures; it is the process
# being shot, and the two were indistinguishable to falsify_exit_kills above.
#
# The trigger is not hypothetical. The tier ran `--jobs $(nproc)` workers (CI and
# verify-on-host.sh now pass `--jobs auto`, which reads the quota), each
# running a WHOLE `run-all.sh`, and on a memory-capped host the kernel picks one
# and SIGKILLs it: this container's own cgroup reports `oom_kill 7` against an
# 8 GiB `memory.max`. `wait` then returns 137, no FAIL: line was ever printed,
# no watchdog flag was set — and the mutant was recorded KILLED, signal `exit`.
# A mutant nothing asserted about, counted as caught. That is the same inversion
# backlog F12 found in the timeout path and F31 found in the scaffold path,
# arriving through a third channel, and it is the one direction this tier must
# never fail in: it removes a survivor the ledger was owed, so the coverage
# claim grows while the coverage does not.
#
# The boundary is sound rather than conventional: tests/run-all.sh exits 0, 1 or
# 2 and nothing else — never a failure COUNT — so no honest driver status can
# reach 128. tests/test-falsify-run.sh pins that premise by running the real
# driver all three ways, rather than trusting this sentence.
falsify_died_of_signal() {   # <oracle exit status> → 0 when a signal ended it
  [[ "$1" -ge 128 ]]
}

falsify_has_fail_line() {   # <oracle output file> → 0 when it carries a FAIL: line
  grep -qE '(^|[[:space:]])FAIL:' "$1"
}

# falsify_fail_note <oracle output file>: the text of a kill's NOTE|failline
# (bugs review TST-29) — the first FAIL: line, from the FAIL: the kill test
# above matched, then what the test printed under it, where a test shows what it
# got: up to six non-blank lines, to its next PASS:/FAIL: line, run-all.sh's
# own line for it (`   FAIL  (exit 1)`, which lands on the test's last line
# when that has no newline) or the next test's `── ` header. Indentation
# dropped, joined with ` // `, without the lines that a test marks `     | `, which
# are the output of the tool under test; cut to 600 bytes by awk itself, so nothing it
# writes to is closed early. Read as bytes: NULs dropped, CRs dropped from the
# text, a CR still counting as the space before FAIL:, as it does above.
falsify_fail_note() {
  LC_ALL=C tr -d '\000' < "$1" 2>/dev/null | LC_ALL=C awk '
    function add(t) { if (length(o) < 600) o = o t }
    !on {
      if ($0 ~ /^FAIL:/) s = $0
      else if (match($0, /[[:space:]]FAIL:/)) s = substr($0, RSTART + 1)
      else next
      gsub(/\r/, "", s); on = 1; add(s); next
    }
    /^     \| / { next }
    /^(PASS|FAIL):/ || /[[:space:]](PASS|FAIL):/ || /^── / || n >= 6 { exit }
    {
      d = sub(/   (PASS|FAIL|SKIP)  \(.*/, "")
      gsub(/\r/, ""); sub(/^[[:space:]]+/, "")
      if ($0 != "") { add(" // " $0); n++ }
      if (d) exit
    }
    END { printf "%s", substr(o, 1, 600) }'
}

# falsify_fail_test <oracle output file> <oracle set, comma-separated>: the test
# that printed the first FAIL: line, which is the one that killed the mutant
# (with --stop-at-kill, the test the run stopped at, unless run-all.sh could not
# read that test's output to its end and went on). A NOTE|failline named none,
# so the tests a target's mutants never needed could not be told from the ones
# that killed them (the GAP-2 measurement of sandbox-common.sh, 2026-11-27,
# had to read each test's name out of its FAIL: line). It is the last header
# tests/run-all.sh printed before that line (`── <name>`) that names a member of
# the set: a line a test prints can look like a header, and then names no test
# outside the set, though it can name another member. Nothing when no header
# before the line names one. The line is found as falsify_fail_note finds it.
falsify_fail_test() {
  LC_ALL=C tr -d '\000' < "$1" 2>/dev/null | LC_ALL=C awk -v set=",$2," '
    /^FAIL:/ || /[[:space:]]FAIL:/ { printf "%s", h; exit }
    /^── / {
      n = $0; sub(/^── /, "", n)
      if (n != "" && n !~ /,/ && index(set, "," n ",")) h = n
    }'
}

# THE ORACLE'S OWN SCAFFOLDING BROKE, which is not the same event as an
# assertion failing and must never be scored as one.
#
# A test builds itself a workspace before it can assert anything — `mktemp -d`,
# the dirs and fixtures under it, its fake binaries. If that fails, everything
# afterwards measures the wreckage: reads come back empty, assertions compare
# defaults to expectations, and the test prints a wall of FAIL: lines that are
# all true and all about the environment. To this tier that is indistinguishable
# from "the mutation was noticed" — and worse, a collapsed workspace can make an
# otherwise UNREACHABLE guard reachable, so the mutation really is detected, in a
# state no honest run is ever in. Measured: backlog F31, where a failed
# `mktemp -d` inside test-tools-d.sh scored tools-lib.sh's TOOLS_D_DIR guard
# KILLED on macOS and turned a real GAP invisible.
#
# The channel is a MARKER LINE, not an exit status, because the oracle is
# `tests/run-all.sh <name>` and that driver reports its own aggregate status —
# a reserved exit code from one test would never reach this function.
falsify_has_scaffold_failure() {   # <oracle output file> → 0 when the oracle could not set itself up
  grep -qE '(^|[[:space:]])SCAFFOLD-FAILED:' "$1"
}

# ── seeding a tree ────────────────────────────────────────────────────────────
_fr_flush_batch() {   # <dest-dir> <src-file>...
  local dir="$1"; shift
  (( $# > 0 )) || return 0
  mkdir -p "$dir" || return 1
  # -P, not a bare -p: tracked files include symlinks (.github/copilot-instructions.md
  # → AGENTS.md and a sibling). Dereferencing them would make the copy differ from the origin
  # in a way `git status` reports as a typechange in every worker tree.
  cp -Pp "$@" "$dir/" || return 1
}

falsify_seed_tree() {   # <repo> <dest> — tracked files + .git, nothing else
  local repo="$1" dest="$2"
  local -a files=() batch=()
  local f d prev="" gitdir="" src
  # A linked worktree's .git is a FILE naming its git directory, which shares the
  # main repository's objects and refs: resolve both rather than demand a directory.
  [[ -e "$repo/.git" ]] && gitdir="$(git -C "$repo" rev-parse --absolute-git-dir 2>/dev/null)"
  if [[ -z "$gitdir" ]]; then
    fr_err "$repo is not a git work tree — the oracles need a real one"
    return 1
  fi
  if [[ -d "$repo/.git" ]]; then src="$repo/.git"
  else src="$(cd "$repo" && cd "$(git rev-parse --git-common-dir)" && pwd -P)" || return 1
  fi
  mkdir -p "$dest" || return 1
  # The listing goes through two files, not a process substitution, so that an
  # empty one can say WHY (feature-gaps review GAP-10): F58's trigger was never
  # found because this line threw git's error away. git's exit status (F58 was
  # git saying it succeeded), dir= (F64's mark of a whole directory removed
  # under a running test), again= (how many a second call lists at once: F58's
  # listed them a second later) and the start of what git printed.
  # tests/test-lint-empty-corpus.sh checks it through test-falsify-historical.sh.
  # A listing that FAILED is refused even when it printed some files: a tree
  # seeded from a list cut off part-way is not the repository. `git exit=` is
  # the status of `cd` and git together (cd's where the directory is gone,
  # which dir=n says). The two files go in FR_SCRATCH where there is one, which
  # the INT and TERM traps remove.
  local ls_out ls_err ls_rc=0 ls_tmp="${FR_SCRATCH:-${TMPDIR:-/tmp}}"
  ls_out="$(mktemp "$ls_tmp/ls-files.XXXXXX")" || { fr_err "mktemp failed — cannot list $repo's tracked files"; return 1; }
  ls_err="$(mktemp "$ls_tmp/ls-files.XXXXXX")" || { rm -f "$ls_out"; fr_err "mktemp failed — cannot list $repo's tracked files"; return 1; }
  ( cd "$repo" && git ls-files -z ) > "$ls_out" 2> "$ls_err" || ls_rc=$?
  if (( ls_rc == 0 )); then mapfile -d '' -t files < "$ls_out"; fi
  if (( ${#files[@]} == 0 )); then
    fr_err "$( (( ls_rc == 0 )) && printf '%s has no tracked files' "$repo" || printf 'git ls-files failed in %s' "$repo") — nothing to seed [git exit=$ls_rc dir=$([[ -d "$repo" ]] && printf y || printf n) again=$( (cd "$repo" && git ls-files) 2>/dev/null | wc -l | tr -d ' ') | git stderr: $(head -c 300 "$ls_err" 2>/dev/null | tr '\n' ' ')]"
    rm -f "$ls_out" "$ls_err"
    return 1
  fi
  rm -f "$ls_out" "$ls_err"
  # `git ls-files` output is sorted, so same-directory entries are contiguous:
  # one mkdir and one cp per DIRECTORY instead of two forks per file.
  for f in "${files[@]}"; do
    d="${f%/*}"; [[ "$d" == "$f" ]] && d="."
    if [[ "$d" != "$prev" ]]; then
      if (( ${#batch[@]} > 0 )); then
        _fr_flush_batch "$dest/$prev" "${batch[@]}" || return 1
      fi
      batch=(); prev="$d"
    fi
    batch+=("$repo/$f")
  done
  if (( ${#batch[@]} > 0 )); then
    _fr_flush_batch "$dest/$prev" "${batch[@]}" || return 1
  fi
  # Same trap as fr_seed_slot's: a partial `cp -a` leaves $dest/.git present, and
  # the fallback would then produce $dest/.git/.git — a work tree whose git
  # directory is one level too deep, so every oracle that shells out to git in
  # the scratch tree fails for a reason having nothing to do with the mutant.
  if ! cp -a "$src" "$dest/.git" 2>/dev/null; then
    rm -rf "$dest/.git"
    cp -R "$src" "$dest/.git" || return 1
  fi
  # From a linked worktree, the copy is the main repository's: give it this
  # worktree's HEAD and index, and none of the main repository's worktree
  # records. Copying the .git FILE instead would leave the scratch tree sharing
  # the real worktree's index, which an oracle's git could rewrite. A bare main
  # repository's config says core.bare=true, and git will not use a work tree
  # under it; _fr_verify_seed below catches it if this does not take.
  if [[ "$src" != "$repo/.git" ]]; then
    cp -p "$gitdir/HEAD" "$dest/.git/HEAD" && cp -p "$gitdir/index" "$dest/.git/index" || return 1
    rm -rf "$dest/.git/worktrees"
    git --git-dir="$dest/.git" config core.bare false 2>/dev/null
  fi
  _fr_verify_seed "$repo" "$dest" "the pristine cache" || return 1
}

# ── is the seeded tree actually the repo? ─────────────────────────────────────
# A scratch tree that differs from its origin makes every oracle running in it
# answer a question nobody asked. That has now cost three Phase 6 runs: an oracle
# goes red on the PRISTINE tree, the target is skipped, all of its mutants leave
# the measured set, and the report blames the code the oracle tests. The tier
# already had the evidence in hand and threw it away -- fr_seed_slot records the
# tree's `git status` as the reference fingerprint, so a tree born damaged has
# its damage adopted as normal.
#
# Tracked files only (-uno): the seed copies `git ls-files`, so an untracked file
# beside the origin is EXPECTED to be absent from the copy and is not drift.
_fr_tracked_state() { ( cd "$1" && git status --porcelain -uno 2>&1 ); }

# Every tracked path whose mode differs from the index, as "<mode> <path>".
# Empty for a tree whose modes all agree with what git recorded.
_fr_mode_drift() {   # <dir>
  ( cd "$1" && git diff --summary 2>/dev/null ) \
    | sed -n 's/^ mode change [0-7]* => \([0-7]*\) \(.*\)$/\1 \2/p'
}

# Give <dest> the git-visible modes <src> has. `cp -Pp` does not always preserve
# them: measured 2026-08-28 on a virtiofs mount, the one 0600 file in this repo
# arrives as 0755, so the copy reads as ` M` to git while the origin is clean --
# and tests/test-verify-lint-scope.sh asserts an EMPTY porcelain, so that alone
# reddens an oracle for a reason having nothing to do with any mutant.
#
# Only the exec bit, because that is the whole of what git records and therefore
# the whole of what an oracle can see. Normally both drift sets are empty and
# this costs two `git` calls and no chmod at all.
_fr_match_modes() {   # <src> <dest>
  local src="$1" dest="$2" mode path target
  local -A want=() have=()
  while read -r mode path; do want["$path"]="$mode"; done < <(_fr_mode_drift "$src")
  while read -r mode path; do have["$path"]="$mode"; done < <(_fr_mode_drift "$dest")
  for path in "${!want[@]}" "${!have[@]}"; do
    [[ "${want[$path]:-}" == "${have[$path]:-}" ]] && continue
    target="${want[$path]:-}"
    if [[ -z "$target" ]]; then
      target="$( cd "$src" && git ls-files -s -- "$path" 2>/dev/null | cut -d' ' -f1 )"
    fi
    if [[ "$target" == "100755" ]]; then
      chmod +x "$dest/$path" || return 1
    else
      chmod -x "$dest/$path" || return 1
    fi
  done
}

# The one place a seeded tree is declared fit to run oracles in. Loud, and fatal:
# a tree that is not the repo cannot measure the repo, and continuing produces
# verdicts that read exactly like real ones.
_fr_verify_seed() {   # <src> <dest> <what>
  local src="$1" dest="$2" what="$3" want got
  _fr_match_modes "$src" "$dest" || { fr_err "$what: could not align file modes with $src"; return 1; }
  want="$(_fr_tracked_state "$src")"
  got="$(_fr_tracked_state "$dest")"
  if [[ "$want" != "$got" ]]; then
    fr_err "$what is NOT a faithful copy of $src — every oracle run in it would answer for a tree that is not this repo"
    while IFS= read -r line; do
      [[ -n "$line" ]] && fr_warn "  seed drift: $line"
    done < <(diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") 2>/dev/null | head -20)
    return 1
  fi
}

falsify_tree_fingerprint() {   # <tree> → what `git status` says about it
  ( cd "$1" && git status --porcelain 2>&1 )
}

# ── writing one mutant ────────────────────────────────────────────────────────
falsify_write_mutant() {   # <pristine-file> <dest-file> <lineno> <text>
  local src="$1" dest="$2" lineno="$3" text="$4" idx
  local -a lines=()
  mapfile -t lines < "$src" || return 1
  idx=$(( lineno - 1 ))
  if (( idx < 0 || idx >= ${#lines[@]} )); then
    fr_err "line $lineno is outside $src"
    return 1
  fi
  # A redirect into the EXISTING file, so its mode (the executable bit) survives.
  printf '%s\n' "${lines[@]:0:idx}" "$text" "${lines[@]:idx+1}" > "$dest" || return 1
}

# ── running the oracle, with a per-mutant timeout ─────────────────────────────
# Sets FALSIFY_RC, FALSIFY_TIMED_OUT, FALSIFY_MS. No `timeout(1)`: it is GNU
# coreutils, absent from a stock macOS, and this is a host-side script.
FALSIFY_RC=0
FALSIFY_TIMED_OUT=0
FALSIFY_MS=0
# ── the timeout flag, and why it carries a token ──────────────────────────────
# The flag is a SIGNAL ON A SHARED PATH: `out` is "$FR_OUT/w$slot.log", one file
# per WORKER SLOT, reused by every mutant that ever runs in that slot across
# every target. So "the flag exists" only ever meant "somebody wrote it", and it
# was read as "MY oracle timed out".
#
# It is not the same thing, and the difference was measured. macOS, 2026-08-20,
# --jobs 8 --timeout 600, five mutants carrying a `timeout` signal:
#
#   59.8s  KILLED    timeout+exit+failline  tests/integration/mutate.sh:return-flip:7efad11b
#    6.6s  KILLED    timeout+exit+failline  tests/lib-layer-checks.sh:logic-flip:62fc80a5
#   39.8s  KILLED    timeout+exit+failline  tests/lib-verify-repo.sh:cond-negate:6c630c05
#   12.3s  UNPROVEN  timeout                tests/bash-dialect-lint.sh:cond-negate:f204b4ce
#   12.7s  UNPROVEN  timeout                tests/bash-dialect-lint.sh:logic-flip:b3f102dc
#
# Every one ran a fraction of its 600-second clock, so none of them timed out.
# The last two settle what wrote the flag: a bare `timeout` signal means the
# oracle exited with a NON-killing status and printed no FAIL: line — it ran to
# completion and passed. A watchdog that had actually fired would have TERMed it
# and left `timeout+signal`. So the flag was armed by a watchdog that was not
# watching this oracle: a stale one, from an earlier invocation in the same
# slot, whose own `kill` hit a pid that no longer exists and was swallowed by
# `2>/dev/null`, leaving only the write.
#
# The cost is not the wrong label. `timeout` without `failline` is UNPROVEN, and
# UNPROVEN is accepted-but-not-required in the ledger because a real timeout is
# machine state — so those two SURVIVORS left the measured set owing nothing and
# saying nothing. That is this tier's one job, lost through the exemption.
#
# Two layers, because they fail differently. The watchdog now refuses to arm a
# flag for an oracle that has already exited, which stops a stale one at the
# source; and the flag carries the TOKEN of the invocation that armed it, so a
# flag this run did not write can never be read as this run's timeout however it
# got there. The second layer also makes the event visible instead of silent:
# a foreign flag is reported, not just ignored.
# A watchdog that sleeps its whole clock is STALE for as long as it outlives the
# oracle it was watching, and a stale one is not merely useless: it goes on to
# run `kill -TERM -"$pid"` against a pid recorded up to <timeout> seconds ago. On
# a busy macOS host that pid — and its process group id — can have been recycled
# by then, so the kill lands on ANOTHER WORKER'S LIVE ORACLE and truncates it.
#
# That is what made the false timeouts of 2026-08-20 more than a labelling bug.
# Two `tests/bash-dialect-lint.sh` mutants were recorded UNPROVEN on a bare
# `timeout` — neither a killing exit nor a FAIL: line — and were read here as
# survivors. They are not: measured on the same host once the flag was owned,
# that target is 27 mutants, 27 KILLED, 0 timeouts. Their oracles had been cut
# short mid-run, which is why they produced no verdict of their own.
#
# So the interference corrupts the RUN, not just its label, and therefore is not
# conservative: a suite truncated after some other test has already printed a
# FAIL: line reads as `exit+failline`, which is a KILL — and a false kill is how
# a survivor disappears. Backlog F50.
#
# The fix is for the watchdog to stop existing when its subject does. Polling is
# the right shape HERE, unlike in tests/portability.sh's p_timeout (F22), which
# is itself a mutation target where a negated liveness probe must stay killable:
# tests/falsify/run.sh is the measuring instrument and is never mutated.
#
# ITS CLOCK IS WALL TIME, NOT A COUNT OF SLEEPS. `for (( i = 0; i < secs; i++ ))`
# around a `sleep 1` measures seconds only on an idle machine: one iteration is
# a sleep PLUS a fork, a `kill -0`, and however long the scheduler takes to hand
# the shell back — so on the machine this tier deliberately loads, the ceiling
# stretches by exactly the load it exists to bound. Measured on macOS + Colima
# at --jobs 8 (2026-08-22): a pristine CONTROL of tests/bash-dialect-lint.sh —
# one oracle, so a 120s ceiling — was recorded at 132.2s, having exited on its
# own rather than being cut. The reported `timeout=120` was really 132s there
# and would be more under heavier load, which makes two runs at "the same
# clock" not comparable and every timeout count a function of the machine.
# EPOCHREALTIME via fr_now_us, so the deadline is fixed once and the loop only
# asks whether it has passed.
# ── the watchdog must not FORK to watch ───────────────────────────────────────
# Measured on the host 2026-08-22, jobs=18: a pristine CONTROL of
# tests/bash-dialect-lint.sh — one oracle, so a 120s ceiling — was recorded at
# 152.6s and 150.0s, while tools-lib overshot by 0.2-0.3s and lib-verify-repo by
# 1.0-2.8s in the same run. The ~32s is not the kill: after the watchdog fires it
# sends TERM, waits a second, then SIGKILL, which nothing can ignore, so the
# post-fire path is bounded at a second or two. The lateness is therefore BEFORE
# the fire — the watchdog itself did not get scheduled.
#
# It was paying three forks a second to find out what time it was: two command
# substitutions around fr_now_us and a /bin/sleep. Per in-flight oracle. On the
# most fork-heavy target in the corpus — its oracle scans 141 scripts, and 10.9s
# of its BASELINE against 2.2s of user+sys is over half spent creating processes
# — that watchdog is competing for exactly the resource whose exhaustion it
# exists to measure.
#
# Now it costs nothing: EPOCHREALTIME is a shell variable, and the one-second
# wait is a `read` on a fifo opened READ-WRITE, which never reports EOF and has
# no writer, so the read blocks for precisely its timeout inside the shell.
fr_now_us_into() { FR_NOW_US="${EPOCHREALTIME//[.,]/}"; }

# One mkfifo per watch, replacing one /bin/sleep per second of it. Opened and
# then immediately unlinked: the descriptor keeps it alive, so nothing is left
# in $TMPDIR even if the watchdog is killed mid-wait.
falsify_tick_open() {
  local f="${TMPDIR:-/tmp}/falsify.tick.$BASHPID"
  FR_TICK_FD=""
  rm -f "$f"
  mkfifo "$f" 2>/dev/null || return 0
  exec {FR_TICK_FD}<>"$f" 2>/dev/null || FR_TICK_FD=""
  rm -f "$f"
  return 0
}
falsify_tick_close() {
  [[ -n "${FR_TICK_FD:-}" ]] || return 0
  exec {FR_TICK_FD}>&- 2>/dev/null || true
  FR_TICK_FD=""
}
# The fallback is deliberate and not a formality: a host without mkfifo, or a
# $TMPDIR that refuses one, must still get a bounded watchdog rather than a
# tight loop that spins a core.
falsify_tick() {
  if [[ -n "${FR_TICK_FD:-}" ]]; then
    read -r -t 1 -u "$FR_TICK_FD" _ 2>/dev/null || true
  else
    sleep 1
  fi
}

falsify_watch_until() {   # <pid> <seconds> → 0 the pid went away first, 1 the clock ran out
  local pid="$1" secs="$2" deadline
  # How far past the deadline the decision to fire was actually taken. A
  # watchdog that reports a timeout without saying how late it noticed leaves
  # "the oracle ran long" and "the watchdog ran late" looking identical from the
  # outside, which is the ambiguity that cost a day here.
  FR_WATCH_LATE_MS=0
  falsify_tick_open
  fr_now_us_into
  deadline=$(( FR_NOW_US + secs * 1000000 ))
  while :; do
    kill -0 "$pid" 2>/dev/null || { falsify_tick_close; return 0; }
    fr_now_us_into
    (( FR_NOW_US >= deadline )) && break
    falsify_tick
  done
  FR_WATCH_LATE_MS=$(( ( FR_NOW_US - deadline ) / 1000 ))
  falsify_tick_close
  # Once more after the last sleep: a pid that exits during the final second has
  # still exited before the clock, and firing on it would be the same staleness
  # one second smaller.
  kill -0 "$pid" 2>/dev/null || return 0
  return 1
}

# The timeout a target's mutants get: the clock, multiplied by how many oracle
# FILES the target's set names.
#
# One global ceiling cannot be right for a target whose oracle is one test file
# and a target whose oracle is three — the second does three times the work per
# mutant, and the ceiling is a HANG DETECTOR, not a cost estimate (F36). This is
# derived from the oracle set rather than configured per target, because the
# thing that varies IS the set: nothing has to be remembered when a target gains
# or loses an oracle.
#
# Measured, macOS + Colima, 2026-08-21 (backlog F28). At the 120s default,
# tests/lib-verify-repo.sh — the only target with THREE oracles — timed out 42 of
# its 55 mutants and took two pristine CONTROL runs over the clock at 132.8s and
# 156.0s, while all eight single-oracle targets recorded zero timeouts and zero
# unproven in the same run. On Linux the same target costs ~2.6s per mutant
# against ~0.78s for a single-oracle target: the same 3x, just far below the
# ceiling. The clock was the binding constraint, not the load — halving --jobs
# moved the run from four failed controls to two, raising the clock moved it to
# zero.
#
# AND NEVER LESS THAN THE SET NEEDS WHERE IT RUNS. The size of a set says little
# about its time: project.sh's six tests take 8 minutes for a clock of 12, a
# control beside three mutants took 675 s of its 720 (2026-12-30), and the clock
# of its slowest test, 790 s, could not fire before the set's. What such a clock
# stops is a slow runner, not a hang. So once a target's baselines are in, its
# mutants and controls get at least one and a half times the slower of them (what
# a run beside others takes) and the longest clock of one test, so that a test
# that hangs is stopped by its own, wherever in the set it stands. fr_set_clock gives that where it is
# more, and nothing where --timeout times the size is enough.
fr_set_clock() {   # <oracle-set> <its slower green baseline, in ms> → seconds, or nothing
  local longest need
  longest="$(tr ' ' '\n' <<< "$FR_RA_CLOCKS" | sed 's/.*=//' | sort -n | tail -1)"
  need=$(( ($2 * 3 / 2 + 999) / 1000 + ${longest:-0} ))
  (( need <= $(fr_effective_timeout "$1") )) || printf '%s' "$need"
}
fr_effective_timeout() {   # <oracle-set> → seconds
  local oracle="$1" n
  if [[ -n "$FR_SET_CLOCK" ]]; then printf '%s' "$FR_SET_CLOCK"; return 0; fi
  n="$(printf '%s' "$oracle" | tr ',' '\n' | grep -c .)"
  (( n > 0 )) || n=1
  printf '%s' "$(( FR_TIMEOUT * n ))"
}

falsify_run_oracle() {   # <tree> <oracle-set> <outfile> <timeout-seconds> [<label>]
  local tree="$1" oracle="$2" out="$3" limit="$4" label="${5:-?}"
  local flag="$out.timedout" pid dog t0 token
  # The oracle field is a SET: `a.sh,b.sh` names ONE invocation running both,
  # because run-all.sh OR-combines its filters and reports one aggregate status
  # — so a FAIL: from any member is this target's kill signal, and the baseline
  # requires every member green. Split into an array rather than relying on word
  # splitting: an unquoted `${oracle//,/ }` at the command position would also
  # glob, and a `*` reaching run-all.sh as a filter would select the whole suite.
  local -a onames=()
  IFS=',' read -r -a onames <<<"$oracle"
  rm -f "$flag"
  # Unique to THIS invocation, and self-describing: see fr_token.
  token="$(fr_token "$label")"
  FALSIFY_TOKEN="$token"
  t0="$(fr_now_us)"
  # Monitor mode so each background job leads its own process group and a
  # timeout can kill the oracle's WHOLE tree of children (run-all.sh forks a
  # bash per test), not just the driver.
  # TMPDIR INSIDE THE SCRATCH THIS RUN OWNS, so what the oracle leaves goes when
  # the run does. run-all.sh contains its own tests, but only against its EXIT
  # trap -- and the watchdog below ends this oracle with `kill -KILL`, which no
  # trap survives. Measured: a SIGKILLed run-all.sh leaks its whole
  # `run-all-tmp.*` tree into whatever TMPDIR it inherited, and this tier
  # produces exactly that on every timeout, 548 mutants at a time, into the
  # DEVELOPER'S temp directory. Rooting it here makes fr_cleanup's
  # `fr_rm_tree "$FR_SCRATCH"` the backstop that the kill removed.
  #
  # PER INVOCATION, NOT PER RUN — backlog F64. `$FR_SCRATCH/tmp` alone is ONE
  # directory shared by every concurrent worker, because FR_SCRATCH is a single
  # `mktemp -d` per run. That is the last shared scratch namespace in the tier,
  # and it is the exact shape five `dir=n` sightings describe: a fixture's whole
  # `mktemp -d` directory gone out from under a control that was still using it,
  # while parallel oracles shared one flat namespace.
  #
  # The F64 addendum established that every sighting predates the rooting that
  # nests per RUN, and named this as "the one shared surface that survives and
  # the first place to look if this recurs". Removing it is cheaper than waiting
  # for a recurrence to indict it: two oracles now cannot see each other's
  # temp namespace at all, so the collision has nowhere left to happen.
  #
  # $token is unique to THIS invocation (fr_token), which is what the slot
  # number is not: slots are REUSED across mutants, so a per-slot directory
  # would still be shared between a timed-out oracle whose children outlive the
  # kill and the next mutant dispatched into that slot.
  # `:-`, NOT `-`: FR_SCRATCH is DECLARED EMPTY at the top of this file, so a
  # test for "unset" would not fire. A DIRECT caller — a test that sources this
  # file to run one oracle, which tests/test-falsify-run.sh and
  # tests/test-falsify-historical.sh both do — has no run scratch, and an empty
  # FR_SCRATCH made this an ABSOLUTE "/tmp/$token" that ignored the caller's
  # TMPDIR entirely and was never removed. Measured 2026-09-02: 11 directories
  # left in /tmp per hermetic suite run, and 513 found in one developer's /tmp
  # after three days. The point of rooting the oracle's TMPDIR is that SOMEBODY
  # OWNS IT; with no run scratch to own it, the caller's TMPDIR does.
  local otmp="${FR_SCRATCH:-${TMPDIR:-/tmp}}/tmp/$token"
  mkdir -p "$otmp" 2>/dev/null || true
  set -m
  rm -f "$out.clocked"
  # A worker runs in the background, and bash 5.3 has it ignore SIGINT and SIGQUIT
  # then: an oracle that sends one was red on the undamaged tree.
  # This brings back only what a `&` in this script took away: where the script
  # itself was started with them ignored, no trap can.
  ( trap - INT QUIT
    cd "$tree" && export TMPDIR="$otmp" || exit 1
    # RA_STOP_AT_FAIL too: one the caller's shell exports would stop the baseline
    # at its first red test, and a control.
    unset RA_TEST_CLOCK RA_TEST_CLOCKS RA_TIMES_FILE RA_CLOCKED_FILE RA_STOP_AT_FAIL RA_ORDER
    if [[ -n "${FR_STOP_NOW:-}" ]]; then export RA_STOP_AT_FAIL=1; fi
    if [[ -n "$FR_RA_ORDER" ]]; then export RA_ORDER="$FR_RA_ORDER"; fi
    if [[ -n "$FR_RA_CLOCKS" ]]; then export RA_TEST_CLOCKS="$FR_RA_CLOCKS" RA_CLOCKED_FILE="$out.clocked"; fi
    if [[ -n "$FR_RA_TIMES" ]]; then export RA_TIMES_FILE="$FR_RA_TIMES"; fi
    exec bash "$FR_DRIVER_REL" -v "${onames[@]}" ) >"$out" 2>&1 &
  pid=$!
  # Registered for fr_cleanup, which is the only thing that can end this group
  # if the run is interrupted: a worker killed by the TERM never reaches the
  # group kill after the wait below. A direct caller has no run scratch.
  if [[ -n "$FR_SCRATCH" && -d "$FR_SCRATCH/pg" ]]; then : > "$FR_SCRATCH/pg/$pid" 2>/dev/null; fi
  ( # Returns the moment the oracle exits, so this watchdog is never stale for
    # more than a second — and a pid cannot be recycled into another worker's
    # oracle inside a window that small.
    falsify_watch_until "$pid" "$limit" && exit 0
    falsify_arm_flag "$flag" "$token"
    # Beside the flag, not inside it: falsify_flag_is_mine compares the flag's
    # WHOLE content to the token, and a second field there would make every
    # timeout foreign.
    printf '%s' "$FR_WATCH_LATE_MS" > "$flag.late" 2>/dev/null || true
    kill -TERM -"$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
    sleep 1
    kill -KILL -"$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null ) &
  dog=$!
  set +m
  wait "$pid" 2>/dev/null
  FALSIFY_RC=$?
  # `wait` returns when the DRIVER exits, not when its process group is empty,
  # and the group is routinely NOT empty: instrumented over one 264-mutant run
  # at --jobs 12 on a loaded machine, 97 of the oracle invocations left
  # stragglers behind — 739 processes in total, every one of them a `sleep`
  # whose parent shell had already gone. Orphans, so nothing runs after them,
  # which is why they are not the F32 trigger. But they are self-inflicted load
  # on a tier whose open findings (F30, F32) are ABOUT load-sensitivity: up to
  # 30s of residual processes per invocation, accumulating across 12 slots.
  # The group is this invocation's by construction (set -m above), and the
  # driver has already exited, so anything still in it is an orphan.
  kill -TERM -"$pid" 2>/dev/null || true
  # THE WATCHDOG FIRED: it TERMed the group and would KILL it a second later,
  # but it is TERMed itself just below, in that second. What is still in the
  # group ignored TERM, and would act on the next run in this tree (re-review
  # of bb16e15: an oracle deaf to TERM outlived its timeout).
  if [[ -f "$flag" ]] && kill -0 -"$pid" 2>/dev/null; then
    sleep 1
    kill -KILL -"$pid" 2>/dev/null || true
  fi
  if [[ -n "$FR_SCRATCH" ]]; then rm -f "$FR_SCRATCH/pg/$pid"; fi
  kill -TERM -"$dog" 2>/dev/null || kill -TERM "$dog" 2>/dev/null
  wait "$dog" 2>/dev/null
  # Of an oracle that is over at once the watchdog is ended while it opens its
  # tick (falsify_tick_open()), and between its mkfifo and its rm that stays.
  rm -f "${TMPDIR:-/tmp}/falsify.tick.$dog"
  FALSIFY_MS="$(fr_ms_since "$t0")"
  # How late the watchdog was in NOTICING, as distinct from how long the oracle
  # ran. Without it a record says only that the ceiling was passed, and "the
  # oracle ran long" and "the watchdog ran late" are indistinguishable — which
  # is exactly the ambiguity a 152.6s control against a 120s clock presented.
  FALSIFY_LATE_MS=""
  if [[ -r "$flag.late" ]]; then
    FALSIFY_LATE_MS="$(cat "$flag.late" 2>/dev/null || true)"
    [[ "$FALSIFY_LATE_MS" =~ ^[0-9]+$ ]] || FALSIFY_LATE_MS=""
  fi
  rm -f "$flag.late"
  FALSIFY_TIMED_OUT=0
  FALSIFY_FOREIGN_FLAG=""
  if [[ -f "$flag" ]]; then
    if falsify_flag_is_mine "$flag" "$token"; then
      FALSIFY_TIMED_OUT=1
    else
      # Not this invocation's flag. Not a timeout, and not silence either: the
      # caller reports it, so a leak that gets past the liveness guard above is
      # a named event rather than a mutant quietly leaving the measured set.
      FALSIFY_FOREIGN_FLAG="$(cat "$flag" 2>/dev/null || true)"
      FALSIFY_FOREIGN_FLAG="${FALSIFY_FOREIGN_FLAG:-<empty>}"
    fi
  fi
  rm -f "$flag"
  # A test stopped by its own clock (RA_TEST_CLOCKS) is a timeout as the set's
  # is. run-all.sh names it in RA_CLOCKED_FILE; FALSIFY_TEST_CLOCKED carries it,
  # with its clock, to the TIMEOUT note.
  FALSIFY_TEST_CLOCKED=""
  if [[ -s "$out.clocked" ]]; then
    FALSIFY_TIMED_OUT=1
    FALSIFY_TEST_CLOCKED="$(awk 'NF == 2 && $2 ~ /^[0-9]+$/ { printf "%s%s (%ss)", (n++ ? ", " : ""), $1, $2 }' "$out.clocked")"
  fi
  rm -f "$out.clocked"
  # PER INVOCATION, so a caller with no run scratch does not accumulate one
  # directory per oracle. fr_cleanup's `fr_rm_tree "$FR_SCRATCH"` remains the
  # backstop for the case this cannot cover — a SIGKILL that stops this function
  # ever reaching here.
  fr_rm_tree "$otmp"
  # And the intermediate — BUT ONLY WHEN THERE IS NO RUN SCRATCH TO OWN IT.
  #
  # `rmdir` was chosen over `rm -rf` because it succeeds only on an empty
  # directory, so a concurrent worker whose token directory is still in there
  # keeps it. That reasoning covers the wrong window. The hazard is not a
  # populated parent, it is `mkdir -p "$parent/$token"` ABOVE, which creates the
  # parent and the token directory in two separate steps: an `rmdir` landing
  # between them removes the parent, the second step fails with ENOENT, and the
  # `|| true` there swallows it. TMPDIR is then exported pointing at a directory
  # that does not exist, the oracle's own `mktemp -d` fails, and the mutant
  # leaves the measured set as SCAFFOLD-FAILED — a verdict indistinguishable
  # from a real scaffolding fault. Measured 2026-09-02 by hammering the exact
  # interleaving: 19 missing directories in the first 200-iteration round.
  #
  # That is the same flaky-verdict class F30/F32/F64 are about, so it is not
  # worth the trade — and there is nothing to trade for, because when a run
  # scratch exists the parent is already owned: fr_cleanup's
  # `fr_rm_tree "$FR_SCRATCH"` takes it, and it lives inside a per-run `mktemp -d`
  # that nothing else can reach. The parent needs collecting only for a DIRECT
  # caller, whose root is the caller's own TMPDIR and whom nobody cleans up
  # after. Direct callers are tests, and they run one oracle at a time, so no
  # concurrent `mkdir -p` exists there to race.
  [[ -n "$FR_SCRATCH" ]] || rmdir "${otmp%/*}" 2>/dev/null || true
  return 0
}

# Kept apart from its caller so it can be asserted directly: the whole defect
# was that "the flag exists" and "this run armed the flag" were the same
# expression. An empty flag — the form the old code wrote — is deliberately NOT
# mine: a flag with no owner is exactly what cannot be attributed.
falsify_flag_is_mine() {   # <flagfile> <token> → 0 iff this invocation armed it
  [[ -f "$1" ]] || return 1
  [[ -n "$2" ]] || return 1
  [[ "$(cat "$1" 2>/dev/null)" == "$2" ]]
}

# ── the verdict ───────────────────────────────────────────────────────────────
# Sets FALSIFY_VERDICT and FALSIFY_SIGNAL from the three signals.
FALSIFY_VERDICT=""
FALSIFY_SIGNAL=""
# Set by falsify_run_oracle when the slot's flag was armed by some other
# invocation. Declared here so `set -u` holds even if a future caller reads it
# before the first oracle runs.
FALSIFY_FOREIGN_FLAG=""
# The token THIS invocation armed its own flag with. Only meaningful next to
# FALSIFY_FOREIGN_FLAG: one foreign token names nothing, two tokens name a pair.
FALSIFY_TOKEN=""
# Can this directory still hold a file with content in it? Writes a token and
# READS IT BACK, because "the write returned success" is not the property that
# matters — on APFS under ENOSPC it does, and leaves the file empty. Returns
# non-zero when the write fails OR when what comes back is not what went in.
#
# Deliberately cheap and self-cleaning: one small file per call, removed on
# every path, named per-process so two workers probing at once cannot read each
# other's token and call a healthy filesystem broken.
# HOW MUCH THE SCRATCH MUST STILL BE ABLE TO HOLD for a kill to be believed.
#
# A TOKEN IS NOT ENOUGH, measured on a real APFS volume 2026-08-30 rather than
# reasoned. Driven into its reserve band, the volume reported 1176 KB free and:
#
#     25 B write  → succeeds
#     96 KiB      → succeeds
#    128 KiB      → file exists, TRUNCATED (5 of 5)
#    256 KiB      → file exists, 98304 bytes of 262144
#      1 MiB      → file exists, 98304 bytes of 1048576
#
# So the original ~25-byte probe read back INTACT while a real artefact write
# was being truncated, and the verdict stayed KILLED — the exact false kill this
# guard exists to stop, surviving the guard meant to stop it. `df` is no help in
# either direction: it claimed 1176 KB free throughout.
#
# 1 MiB is a PROXY, not a proof: a probe of N bytes answers "can this filesystem
# still take N", and an oracle writing more than N in a band that admits N would
# still slip through. It is sized to be larger than anything a test in this
# suite writes to its scratch, and it costs ~15 ms per probed kill (37 ms vs
# 22 ms, measured over 100 iterations) — about 8 seconds across a whole corpus
# run, paid only on the KILLED path.
FR_PROBE_BYTES="${FALSIFY_PROBE_BYTES:-1048576}"

fr_scratch_intact() {   # <dir> → 0 when a block write survives a read-back
  local dir="$1" probe token size want head_back
  probe="$dir/.fr-scratch-probe.$BASHPID"
  token="fr-probe-$BASHPID-$SECONDS"
  want=$(( ${#token} + FR_PROBE_BYTES ))
  # `printf '%*s'` builds the block in the shell — no /dev/zero, no `head -c`,
  # nothing to differ between GNU and BSD userland.
  #
  # Braced: `printf … > "$probe" 2>/dev/null` suppresses printf's stderr, not the
  # SHELL's "Permission denied" for the redirection itself, which would then leak
  # into the tier's output once per probed kill.
  { printf '%s%*s' "$token" "$FR_PROBE_BYTES" '' > "$probe"; } 2>/dev/null \
    || { rm -f "$probe" 2>/dev/null; return 1; }
  # SIZE, not content: ENOSPC truncates, it does not corrupt, and reading a
  # whole megabyte back through a command substitution to compare it would cost
  # more than the write. The token prefix is still read back, so the check keeps
  # its original meaning — the bytes came back — rather than trusting a stat.
  size="$(wc -c < "$probe" 2>/dev/null | tr -d ' ')"
  head_back=""
  read -r -N "${#token}" head_back < "$probe" 2>/dev/null
  rm -f "$probe" 2>/dev/null
  [[ "$size" == "$want" && "$head_back" == "$token" ]]
}

falsify_verdict() {   # <rc> <outfile> <timed-out 0|1>
  local sig="" timed_out=0
  (( $3 == 1 )) && { sig="timeout"; timed_out=1; }
  falsify_exit_kills "$1" && sig="${sig:+$sig+}exit"
  falsify_has_fail_line "$2" && sig="${sig:+$sig+}failline"
  # Checked BEFORE the survived branch, not only before the kill branch: a
  # collapsed oracle that happens to exit 0 without printing FAIL: would
  # otherwise be recorded SURVIVED, which is the worse error of the two. A
  # survivor is a claim that the suite ran and noticed nothing; this oracle
  # never ran.
  if falsify_has_scaffold_failure "$2"; then
    FALSIFY_VERDICT="UNPROVEN"; FALSIFY_SIGNAL="${sig:+$sig+}scaffold"
    return 0
  fi
  # Same reasoning, third channel: an oracle killed by a signal observed
  # nothing either. Ordered AFTER scaffold (a collapsed workspace is the more
  # specific diagnosis) and BEFORE the survived branch, because SURVIVED is a
  # claim that the suite ran and noticed nothing — this one never finished
  # running. A FAIL: line printed before the signal still wins: the assertion
  # WAS observed failing, and the process dying afterwards does not unsee it.
  if falsify_died_of_signal "$1" && (( timed_out == 0 )) && ! falsify_has_fail_line "$2"; then
    FALSIFY_VERDICT="UNPROVEN"; FALSIFY_SIGNAL="${sig:+$sig+}signal"
    return 0
  fi
  if [[ -z "$sig" ]]; then
    FALSIFY_VERDICT="SURVIVED"; FALSIFY_SIGNAL="none"
    return 0
  fi
  # A TIMEOUT IS NOT A KILL, and folding it into one inverted this whole tool.
  #
  # A kill means an assertion was observed failing. A timeout means the oracle
  # never finished, so nothing was observed at all — and the two were reported
  # identically. That is not a cosmetic mislabel: a SLOW oracle then silently
  # reclassifies a real SURVIVOR as killed, and a survivor is the only output
  # this tier exists to produce. It hides exactly what it was built to find.
  #
  # Demonstrated on a real host (2026-08-16), not theorised: the fixture mutant
  # in a function NOTHING CALLS — which cannot hang — timed out under load and
  # was reported KILLED. Backlog F12 predicted the shape from the tools-lib.sh
  # run; that host run produced it.
  #
  # UNPROVEN is therefore its own verdict. A timeout that ALSO produced a
  # `FAIL:` line is still a kill: the assertion was observed failing before the
  # clock ran out, and the run was merely slow. Everything else that timed out
  # is unproven — accepted in the ledger like a survivor, but NOT required
  # there, because the timeout is machine state (check-ledger.sh's check B,
  # backlog F27). What bounds that exemption is --max-unproven-pct, not the
  # ledger.
  if (( timed_out )) && ! falsify_has_fail_line "$2"; then
    FALSIFY_VERDICT="UNPROVEN"; FALSIFY_SIGNAL="$sig"
    return 0
  fi
  # ── A KILL IS ONLY A KILL IF THE SCRATCH COULD STILL HOLD A FILE (F31) ──────
  # The remaining class from F31's addendum is "the artefact exists but is
  # WRONG". Measured on the affected host 2026-08-18: four kinds of damage
  # injected into an UNMUTATED tree each scored `KILLED | exit+failline` — the
  # tier reporting a kill with no mutation present at all. A false KILL inflates
  # the coverage claim exactly as a false green does, and unlike a survivor it
  # is owed no ledger entry, so nothing downstream ever questions it.
  #
  # THE PROBE WRITES AND READS BACK, because the two filesystem shapes fail
  # differently and only one of them is visible to an existence check:
  #   HFS+   fails at open()      → the artefact is absent
  #   APFS   `cat > f` succeeds   → the artefact exists and is EMPTY (17 of 30)
  # The field report matches the second. `[[ -e ]]` and `[[ -r ]]` pass for it,
  # which is why F31's first guard never fired.
  #
  # NOT `df`: measured, APFS reported ~1.8 MB free while writes were already
  # coming back empty, so a df-based check would have read healthy throughout
  # and become the next wrong hypothesis.
  #
  # SAMPLED HERE, at the moment a kill is about to be recorded, because an
  # end-of-run probe passes: `rm -rf "$RTMP"` frees the exhausted space two
  # lines earlier, and the run is scored KILLED anyway (6 of 16 measured).
  #
  # Only on this path. A SURVIVED verdict needs no probe — nothing was observed
  # failing, so there is no environmental failure to misattribute — and probing
  # every verdict would put a write in the hot loop for no signal.
  if [[ -n "${FR_SCRATCH:-}" && -d "${FR_SCRATCH:-}" ]] && ! fr_scratch_intact "$FR_SCRATCH"; then
    FALSIFY_VERDICT="UNPROVEN"; FALSIFY_SIGNAL="${sig:+$sig+}artefact"
    return 0
  fi
  FALSIFY_VERDICT="KILLED"; FALSIFY_SIGNAL="$sig"
}

# ── scratch layout ────────────────────────────────────────────────────────────
# fr_rm_tree: removes a directory an oracle may have written into, its
# directories made writable first. `rm -rf` cannot empty a directory it may not
# write or search, and a mutant can make a test leave one (TST-45's `||` in
# `_ac_project_key`). tests/run-all.sh's EXIT trap opens such directories, but
# the watchdog ends an oracle with `kill -KILL`, which no trap survives, and
# what the oracle left is then this runner's to remove: left, it stayed in the
# developer's temp directory, and in a worker's tree the copy that seeds it
# again landed inside it (bugs review TST-49). `find` visits a directory before
# it reads it and follows no link, so what a link there leads to, and a file
# hard-linked in, keep their modes.
fr_rm_tree() {   # <path>
  find "$1" -type d ! -perm -700 -exec chmod u+rwx {} \; 2>/dev/null
  rm -rf "$1"
}

FR_SCRATCH=""
FR_CACHE=""
FR_WORK=""
FR_OUT=""

fr_cleanup() {
  local p g signalled=0
  for p in "${!FR_PID_SLOT[@]}" "${FR_COV_PIDS[@]}" "${FR_BASE_PIDS[@]}"; do kill -TERM "$p" 2>/dev/null && signalled=1; done
  # EVERY ORACLE STILL RUNNING LEADS A PROCESS GROUP OF ITS OWN (set -m in
  # falsify_run_oracle), which the TERM above does not reach: the worker dies of
  # it before its own post-wait group kill runs. Measured 2026-11-03: a TERMed
  # run left a dozen oracle groups running against the scratch removed below.
  # falsify_run_oracle registers each group for exactly this; a second, KILL
  # sweep a second later catches one that ignores TERM or was registered by a
  # worker the TERM had not reached yet.
  if [[ -n "$FR_SCRATCH" && -d "$FR_SCRATCH/pg" ]]; then
    for g in "$FR_SCRATCH"/pg/*; do
      [[ -e "$g" ]] || continue
      kill -TERM -- -"${g##*/}" 2>/dev/null && signalled=1
    done
    if (( signalled )); then
      sleep 1
      for g in "$FR_SCRATCH"/pg/*; do
        [[ -e "$g" ]] && kill -KILL -- -"${g##*/}" 2>/dev/null
      done
    fi
  fi
  if [[ -n "$FR_SCRATCH" && -d "$FR_SCRATCH" ]]; then
    if [[ -n "${FALSIFY_KEEP:-}" ]]; then
      fr_warn "kept scratch trees: $FR_SCRATCH"
    else
      fr_rm_tree "$FR_SCRATCH"
    fi
  fi
}

# Where a worker slot's tree lives. A FUNCTION, and a one-liner, because
# tests/test-falsify-run.sh demonstrates the isolation guard failing by
# rewriting exactly this line to hand back the origin repo instead — the break
# has to reach the tree that gets written to, or it proves nothing.
fr_slot_tree() { printf '%s/w%s' "$FR_WORK" "$1"; }

fr_seed_slot() {   # <slot> — a fresh tree from the cache, plus its fingerprint
  local slot="$1" tree
  tree="$(fr_slot_tree "$slot")"
  fr_rm_tree "$tree"
  # A FAILED `cp -a` CAN LEAVE A PARTIAL DESTINATION, and the fallback must not
  # copy INTO it. `cp -R src dst` means "copy src to dst" when dst is absent and
  # "copy src INSIDE dst" when it exists — so a cp -a that creates the directory
  # and then errors turns the retry into a NESTED tree: some files at the top
  # level, the rest under dst/<basename-of-src>/, and whatever cp -a never
  # reached missing outright.
  #
  # Not hypothetical. macOS's cp -a (= -pRP) returns non-zero when it cannot copy
  # extended attributes, having already copied file contents, and a 2026-08-27
  # host run produced exactly this: `no *.yml files found under .../w0/.github/
  # workflows`, with the workflows sitting under w0/pristine/ instead. Two other
  # oracles went red in the same run for the same reason, each reported as a
  # defect in the code they test.
  #
  # Demonstrated with a cp that copies part of the tree and then exits 1.
  if ! cp -a "$FR_CACHE" "$tree" 2>/dev/null; then
    rm -rf "$tree"
    cp -R "$FR_CACHE" "$tree" || return 1
  fi
  # BEFORE the fingerprint is taken, not after: the fingerprint is the reference
  # every later debris check compares against, so a tree verified afterwards has
  # already had its damage written down as normal.
  _fr_verify_seed "$FR_CACHE" "$tree" "worker slot $slot" || return 1
  falsify_tree_fingerprint "$tree" > "$FR_OUT/w$slot.porcelain"
}

# ── one mutant, start to finish (runs in a forked child) ───────────────────────
fr_run_mutant() {   # <slot> <target> <oracle> <seq> <lineno> <op> <sha> <text> <resultfile>
  local slot="$1" target="$2" oracle="$3" seq="$4" lineno="$5" op="$6" sha="$7" text="$8" res="$9"
  local tree out ident
  tree="$(fr_slot_tree "$slot")"
  out="$FR_OUT/w$slot.log"
  ident="$target:$op:$sha"

  if ! falsify_write_mutant "$FR_CACHE/$target" "$tree/$target" "$lineno" "$text"; then
    printf 'NOTE|write-failed|%s|could not apply the mutant to %s\n' "$ident" "$tree/$target" > "$res"
    _fr_slot_restore "$slot" "$target" "$ident" "$res"
    return 0
  fi

  # --select-oracles: the tests whose trace covers this line's statement, when
  # that is fewer than the whole set. The verdict recorded is the one the
  # whole set gives:
  #   - a subset that KILLS WITH AN ASSERTION (a FAIL: line) decides: the whole
  #     set runs that test too, and its FAIL: line is a kill there as well. (The
  #     one difference: a member outside the subset whose own setup breaks,
  #     SCAFFOLD-FAILED, would make the whole set UNPROVEN. The assertion that
  #     failed is real, and a broken setup says nothing about the mutant.)
  #   - a subset that SURVIVES is followed by the rest of the set, whose
  #     verdict is the recorded one (a miss, NOTE|selection-miss, if it kills);
  #   - a subset that TIMES OUT is followed by the rest of the set too: the
  #     whole set would hang on the same test, so all the rest can add is a
  #     FAIL: line, which makes it a kill (a timeout with a FAIL: line is one),
  #     or an UNPROVEN of its own for a broken scaffold or scratch.
  #     The whole set would show that line only if its test sorts before the
  #     one that hangs, so this can turn the set's UNPROVEN into a kill by a
  #     real assertion; never the other way. Running the whole set instead
  #     would pay its clock twice for every hang (re-review of bb16e15);
  #   - ANYTHING ELSE — a signal, a broken scaffold, a kill with no FAIL: line
  #     — depends on what else runs beside it, so the whole set runs and
  #     decides. A kill with no assertion is the ASSERTLESS gate's business,
  #     and the subset would hide a FAIL: line from an oracle the map missed.
  # The last two are NOTE|selection-rerun. Every run gets the WHOLE set's
  # clock. The clock detects a hang; it is not a cost estimate, and a subset's
  # own (FR_TIMEOUT × its size) timed out a slow test the whole set gives time
  # to: an UNPROVEN where the set says KILLED, or one that excuses a survivor
  # from the ledger (review of 229eab8). The second run gets a CLEAN tree: the
  # first may have been cut short by its clock, its cleanup never run, and
  # what it left behind would be read as the mutant's doing. Clean as the
  # slot's debris check sees it, `git status`: a gitignored file left behind
  # is not seen, here or between any two mutants of a slot.
  local run="$oracle" sel="" rest="" o ms_sel=0 sel_verdict="" sel_signal="" clock
  local foreign="" foreign_tok="" pre_note="" write_failed=0 tclock="" dirty_any=0
  local -a all_o=()
  # --stop-at-kill, for this mutant's runs and no longer: a local, because a
  # caller may run this function in its own shell (tests/test-falsify-run.sh).
  # Each run below, the subset's, the rest's and the whole set's, ends at its
  # first FAIL: line. That line is a kill in the whole set's output as well,
  # which holds the same tests; what the run no longer shows is a later test's
  # timeout (still a kill beside a FAIL: line) or a later test's broken setup,
  # the difference --help states. The tests may run in another order than the
  # set's usual one (FR_RA_ORDER), and what that can change is below, after the
  # verdict.
  local FR_STOP_NOW=""
  if [[ "$FR_STOP" == 1 ]]; then FR_STOP_NOW=1; fi
  clock="$(fr_effective_timeout "$oracle")"
  if [[ -n "${FR_SEL_ON[$target]:-}" ]]; then
    sel="${FR_SEL[$target|$lineno]-}"
    [[ -n "$sel" && "$sel" != "$oracle" ]] && run="$sel"
  fi

  falsify_run_oracle "$tree" "$run" "$out" "$clock" "s$slot.m$seq"
  falsify_verdict "$FALSIFY_RC" "$out" "$FALSIFY_TIMED_OUT"
  tclock="$FALSIFY_TEST_CLOCKED"

  if [[ "$run" != "$oracle" ]] \
     && ! [[ "$FALSIFY_VERDICT" == KILLED && "$FALSIFY_SIGNAL" == *failline* ]]; then
    ms_sel="$FALSIFY_MS"; sel_verdict="$FALSIFY_VERDICT"; sel_signal="$FALSIFY_SIGNAL"
    foreign="$FALSIFY_FOREIGN_FLAG"; foreign_tok="$FALSIFY_TOKEN"
    if [[ "$sel_verdict" == SURVIVED || ( "$sel_signal" == *timeout* && "$sel_signal" != *scaffold* ) ]]; then
      IFS=',' read -r -a all_o <<<"$oracle"
      for o in "${all_o[@]}"; do
        case ",$sel," in *",$o,"*) ;; *) rest+="${rest:+,}$o" ;; esac
      done
    else
      rest="$oracle"
    fi
    cp -Pp "$FR_CACHE/$target" "$tree/$target"
    if [[ "$(falsify_tree_fingerprint "$tree")" != "$(cat "$FR_OUT/w$slot.porcelain")" ]]; then
      dirty_any=1   # for the order's guard below: this look is one of its two
      if fr_seed_slot "$slot"; then
        pre_note="NOTE|reseed|$ident|the selected subset left the worker tree changed; slot $slot re-seeded before the rest of the set ran"
      else
        falsify_tree_fingerprint "$tree" > "$FR_OUT/w$slot.porcelain"
        pre_note="NOTE|reseed-failed|$ident|slot $slot could NOT be re-seeded after the selected subset; what ran next ran against a tree that is not the repo"
      fi
    fi
    if ! falsify_write_mutant "$FR_CACHE/$target" "$tree/$target" "$lineno" "$text"; then
      # No verdict, and on to the restore and debris check below like any run:
      # a write cut short can leave the target truncated.
      write_failed=1; FALSIFY_FOREIGN_FLAG=""
    else
      falsify_run_oracle "$tree" "$rest" "$out" "$clock" "s$slot.m$seq.r"
      falsify_verdict "$FALSIFY_RC" "$out" "$FALSIFY_TIMED_OUT"
      tclock="${tclock}${tclock:+${FALSIFY_TEST_CLOCKED:+, }}$FALSIFY_TEST_CLOCKED"
      if [[ "$sel_verdict" != SURVIVED && "$rest" != "$oracle" ]]; then
        # The subset timed out: the whole set's verdict is the timeout, unless
        # the rest KILLS with a FAIL: line — or is UNPROVEN for a broken
        # scaffold or a scratch that could not hold a file, which the whole
        # set would be too (both are checked before a FAIL: line counts).
        if [[ "$FALSIFY_VERDICT" == KILLED && "$FALSIFY_SIGNAL" == *failline* ]]; then
          # Not "$sel_signal+failline": a subset that was UNPROVEN for an
          # artefact can carry failline already, and the kill is the rest's.
          FALSIFY_SIGNAL="timeout+failline"
        elif [[ "$FALSIFY_VERDICT" == UNPROVEN && ( "$FALSIFY_SIGNAL" == *scaffold || "$FALSIFY_SIGNAL" == *artefact ) ]]; then
          FALSIFY_SIGNAL="$sel_signal+${FALSIFY_SIGNAL##*+}"
        else
          FALSIFY_VERDICT="$sel_verdict"; FALSIFY_SIGNAL="$sel_signal"
        fi
      fi
      FALSIFY_MS=$(( FALSIFY_MS + ms_sel ))
      run="$oracle"
    fi
  fi

  # ANY VERDICT IN THE ORDER BUT SURVIVED IS BELIEVED ONLY IF ITS RUN LEFT THE
  # TREE AS IT WAS
  # (review of 9d07b9d). The second baseline proved the order green on the
  # pristine tree, and nothing about this mutant's: a mutant can make one test
  # leave something another reads, and then the order decides whether the
  # reader runs before the writer or after it. Quickest first, a writer that
  # the mutant sent into the tree ran before the slow test that fails on what
  # it finds there; in the usual order that test runs first and the mutant
  # SURVIVES, which is the verdict a ledger entry is owed for. A slow test
  # whose setup breaks on that file, or that hangs on it, makes the order's
  # verdict UNPROVEN, and that hides the survivor as well: the ledger asks no
  # entry for a mutant that is only ever UNPROVEN (re-review of 2c230b7). So a
  # run that did not survive and changed the tree runs again: the whole set,
  # in the usual order, on a re-seeded tree, still to its first FAIL: line, and
  # that verdict is the one recorded. Seen as every debris check here sees,
  # `git status`, and once the run has ended: a leftover that is gone by then
  # (the test that read it removed it on its way out), or that `git status`
  # does not show (a file git ignores, one under .git, one outside the tree),
  # is not seen, and the order's verdict stands (--help says so). A run that
  # survived in the order needs no second look: the direction that hides a
  # survivor is the only one guarded, and the other costs an entry nobody owes.
  # "Left the tree changed" is asked of EVERY run of this mutant, not of the
  # last: with --select-oracles what the subset left was cleared before the
  # rest ran (dirty_any, above), and a subset that hung on another test's
  # leftover has its UNPROVEN recorded after a rest that ran green on the
  # re-seeded tree (third review, of a29e02a).
  local ord_note="" ord_verdict ord_signal ord_ms foreign_more="" ord_dirty=0
  if (( ! write_failed )) && [[ -n "$FR_RA_ORDER" && "$FALSIFY_VERDICT" != SURVIVED ]]; then
    cp -Pp "$FR_CACHE/$target" "$tree/$target"
    if [[ "$(falsify_tree_fingerprint "$tree")" != "$(cat "$FR_OUT/w$slot.porcelain")" ]]; then ord_dirty=1; fi
    if (( dirty_any || ord_dirty )); then
      ord_verdict="$FALSIFY_VERDICT"; ord_signal="$FALSIFY_SIGNAL"; ord_ms="$FALSIFY_MS"
      # A foreign flag this run saw, before the next run's bookkeeping takes
      # its place: never silent, beside one the selected subset's run saw too.
      if [[ -n "$FALSIFY_FOREIGN_FLAG" ]]; then
        if [[ -z "$foreign" ]]; then
          foreign="$FALSIFY_FOREIGN_FLAG"; foreign_tok="$FALSIFY_TOKEN"
        else
          foreign_more="$(fr_foreign_note "$ident" "$slot" "$FALSIFY_FOREIGN_FLAG" "$FALSIFY_TOKEN")"
        fi
      fi
      # Seeded afresh whenever the guard fires, a tree `git status` already
      # sees clean included (the subset's leftovers cleared before the rest,
      # which left none it shows): the rest ran this mutant there, and what it
      # left that no debris check sees, a file git ignores, would be read by
      # the run that decides. A tree copy, against a whole set's run.
      if fr_seed_slot "$slot"; then
        pre_note+="${pre_note:+$'\n'}NOTE|reseed|$ident|a run of it quickest first left the worker tree changed; slot $slot re-seeded before the set ran again in the usual order"
      else
        falsify_tree_fingerprint "$tree" > "$FR_OUT/w$slot.porcelain"
        pre_note+="${pre_note:+$'\n'}NOTE|reseed-failed|$ident|slot $slot could NOT be re-seeded before the set ran again in the usual order; what ran next ran against a tree that is not the repo"
      fi
      if ! falsify_write_mutant "$FR_CACHE/$target" "$tree/$target" "$lineno" "$text"; then
        write_failed=1; FALSIFY_FOREIGN_FLAG=""
      else
        local FR_RA_ORDER=""
        falsify_run_oracle "$tree" "$oracle" "$out" "$clock" "s$slot.m$seq.u"
        falsify_verdict "$FALSIFY_RC" "$out" "$FALSIFY_TIMED_OUT"
        tclock="$FALSIFY_TEST_CLOCKED"
        FALSIFY_MS=$(( FALSIFY_MS + ord_ms ))
        run="$oracle"
        ord_note="NOTE|order-rerun|$ident|$ord_verdict quickest first ($ord_signal), and a run of it left the worker tree changed; the whole set in the usual order gives $FALSIFY_VERDICT ($FALSIFY_SIGNAL), and that is the verdict"
      fi
    fi
  fi

  if (( write_failed )); then
    printf 'NOTE|write-failed|%s|could not apply the mutant to %s again for its next run\n' "$ident" "$tree/$target" > "$res"
  else
    printf 'MUTANT|%s|%s|%s|%s|%s|%s|%s|%s\n' \
      "$FALSIFY_VERDICT" "$ident" "$run" "$seq" "$lineno" \
      "$FALSIFY_SIGNAL" "$FALSIFY_MS" "$text" > "$res"
  fi
  # What killed it: the oracle's output goes with the run, and a kill that
  # should not have happened (a ledger entry found KILLED in CI on a slow
  # runner) could not be traced to the assertion that fired (bugs review
  # TST-29). The first FAIL: line of the run that decided, and what the test
  # printed under it (falsify_fail_note): a kill in CI that read only "a valid
  # owner is applied without complaint (rc=1)" could not say why the helper had
  # exited 1.
  if (( ! write_failed )) && [[ "$FALSIFY_VERDICT" == KILLED && "$FALSIFY_SIGNAL" == *failline* ]]; then
    local fl by
    fl="$(falsify_fail_note "$out")"
    by="$(falsify_fail_test "$out" "$oracle")"
    if [[ -n "$fl" ]]; then
      printf 'NOTE|failline|%s|L%s seq %s%s: %s\n' "$ident" "$lineno" "$seq" "${by:+ by $by}" "$fl" >> "$res"
    fi
  fi
  if [[ -n "$pre_note" ]]; then printf '%s\n' "$pre_note" >> "$res"; fi
  if [[ -n "$ord_note" ]]; then printf '%s\n' "$ord_note" >> "$res"; fi
  if (( ! write_failed )) && [[ -n "$tclock" && "$FALSIFY_SIGNAL" == *timeout* ]]; then
    printf 'NOTE|test-clock|%s|%s\n' "$ident" "$tclock" >> "$res"
  fi
  if (( write_failed )); then
    :
  elif [[ "$sel_verdict" == SURVIVED && "$FALSIFY_VERDICT" == KILLED && -n "$ord_note" ]]; then
    printf 'NOTE|selection-miss|%s|selected %s survived; the whole set, run again in the usual order, killed (%s)\n' \
      "$ident" "$sel" "$FALSIFY_SIGNAL" >> "$res"
  elif [[ "$sel_verdict" == SURVIVED && "$FALSIFY_VERDICT" == KILLED ]]; then
    printf 'NOTE|selection-miss|%s|selected %s survived; the rest of the set (%s) killed (%s)\n' \
      "$ident" "$sel" "$rest" "$FALSIFY_SIGNAL" >> "$res"
  elif [[ -z "$ord_note" && -n "$sel_verdict" && "$sel_verdict" != SURVIVED ]]; then
    # (after an order rerun the usual order's whole set decided, and
    # NOTE|order-rerun says so: this note would describe runs that did not)
    printf 'NOTE|selection-rerun|%s|selected %s gave %s (%s); then %s ran, and the verdict is %s (%s)\n' \
      "$ident" "$sel" "$sel_verdict" "$sel_signal" "$rest" "$FALSIFY_VERDICT" "$FALSIFY_SIGNAL" >> "$res"
  fi
  # A foreign flag the FIRST run saw, with that run's token: never silent.
  if [[ -n "$foreign" ]]; then
    fr_foreign_note "$ident" "$slot" "$foreign" "$foreign_tok" >> "$res"
  fi
  if [[ -n "$foreign_more" ]]; then printf '%s\n' "$foreign_more" >> "$res"; fi

  # A flag this invocation did not arm reached this slot. Recorded against the
  # mutant it would have mislabelled, and naming the SLOT, because the slot is
  # the shared thing — if these cluster, they name the leak.
  if [[ -n "$FALSIFY_FOREIGN_FLAG" ]]; then
    fr_foreign_note "$ident" "$slot" "$FALSIFY_FOREIGN_FLAG" "$FALSIFY_TOKEN" >> "$res"
  fi

  _fr_slot_restore "$slot" "$target" "$ident" "$res"
  return 0
}

# Restore FIRST, then ask whether anything else in the tree moved. An oracle
# that left debris behind would make every later mutant in this slot a lie.
# Also after a write that failed: one cut short can leave the target truncated.
_fr_slot_restore() {   # <slot> <target> <ident> <resultfile>
  local slot="$1" target="$2" ident="$3" res="$4" tree
  tree="$(fr_slot_tree "$slot")"
  cp -Pp "$FR_CACHE/$target" "$tree/$target"
  if [[ "$(falsify_tree_fingerprint "$tree")" != "$(cat "$FR_OUT/w$slot.porcelain")" ]]; then
    # A reseed that FAILS must not be reported as one that worked, and must not
    # be retried per mutant. The fingerprint is this slot's reference: leaving
    # the stale one in place means the very next mutant sees the same mismatch
    # and pays another full tree copy, so a single bad slot turns into a copy
    # storm on the slowest platform the tier runs on. Record the tree as it
    # actually is, say so, and let the run's own verdict carry the failure.
    if fr_seed_slot "$slot"; then
      printf 'NOTE|reseed|%s|the oracle left the worker tree changed; slot %s re-seeded\n' \
        "$ident" "$slot" >> "$res"
    else
      falsify_tree_fingerprint "$tree" > "$FR_OUT/w$slot.porcelain"
      printf 'NOTE|reseed-failed|%s|slot %s could NOT be re-seeded; every later mutant in it runs against a tree that is not the repo\n' \
        "$ident" "$slot" >> "$res"
    fi
  fi
}

# ── one CONTROL run: the pristine oracle, under load ──────────────────────────
# A KILL is only trustworthy if the oracle would have PASSED under the same
# conditions. `run.sh` already runs each target's oracle on the pristine tree and
# requires PASS — but once, at the start, with no workers running. That
# establishes the oracle is green on a QUIET machine, which is not the condition
# the mutants are measured under, and the tier itself is what loads the machine.
#
# The failure that matters is not a slow oracle (F12 closed that) but a
# FAILING-because-loaded one: measured 2026-08-17, a contaminated oracle failed
# with signal `exit+failline` in 2.5 seconds — no timeout at all. A false KILL
# then deletes the evidence a survivor would have provided: the mutant never
# reaches the survivor set, check-ledger.sh never demands an entry, and the gap
# becomes invisible. That is the tier's own failure mode inverted (backlog F30).
#
# So this runs the UNMUTATED tree through a real worker slot, interleaved among
# the mutants, and asks the only question that detects it: is this oracle green
# under THESE conditions? A control that fails does not identify which kills are
# contaminated — it says the run's kills cannot be trusted, which is the honest
# claim and is enough to refuse the run.
# fr_oracle_excerpt <oracle-output-file> — the FAIL: lines and their evidence.
#
# THE CONTINUATION LINES MATTER AS MUCH AS THE FAIL: LINE. This repo's `check`
# helper prints the failure name on the FAIL: line and the `expected:` / `got:`
# values INDENTED underneath it. Grepping only `^FAIL:` therefore captures the
# name of the assertion and discards the evidence — measured on the first host
# run that produced a diagnosis (2026-08-21): five of six captured lines were
# bare names, and the only one that told anybody anything was the case whose
# message happened to be on one line.
#
# A FUNCTION because two callers need it and one of them did without it for far
# too long: fr_run_control has extracted this since 2026-08-21, while the
# PRISTINE BASELINE — whose failure is strictly worse, since it skips a whole
# target and leaves every one of its mutants unmeasured — printed only an rc and
# a signal. Three macOS host runs in a row reported two oracles "not green on the
# PRISTINE tree" and not one of them said what went red.
fr_oracle_excerpt() {   # <outfile>
  awk '
    /^(FAIL:|SCAFFOLD-FAILED:|TEST-TIMEOUT:)/ { if (n++ < 6) { keep = 1; print; next } keep = 0; next }
    keep && /^[[:space:]]/      { print; next }
    { keep = 0 }
  ' "$1" 2>/dev/null | head -30
}

# THE PRISTINE BASELINE, WITH ONE CHANNEL RETRIED AND THE OTHERS NOT.
#
# `scaffold` is this runner's word for "the oracle said it could not set ITSELF
# up", and every other place that reads it treats it as a statement about the
# MACHINE rather than a verdict: falsify_verdict scores a scaffold-failed mutant
# UNPROVEN precisely because "a test that never ran cannot have noticed
# anything". The baseline gate was the one place that did not, and it read the
# same event as "the oracle is not green on the PRISTINE tree" — a claim about
# the oracle's code — then retired the whole target and failed the run.
#
# MEASURED, not theorised. A 2026-08-28 macOS host run of the whole corpus came
# back 508 killed / 11 survived / 0 unproven with all 30 controls GREEN, and
# still exited non-zero: one `chmod +x` inside test-integration-shim.sh's
# scaffold returned 137 — SIGKILL, nothing on stderr, with `ulimit -u` at 10666
# against 417 processes in use, so not fork exhaustion — during the ONE baseline
# invocation that oracle gets. That retired all 29 mutants of
# tests/integration/docker-shim.sh and, because the corpus exits non-zero, the
# survivor ratchet the phase exists to pair with it never ran at all. Ninety-
# seven minutes of measurement discarded by a single transient exec.
#
# So the retry is scoped to exactly that channel and nothing else. An oracle
# that goes red with a FAIL: line IS a statement about the code and is taken at
# its word on the first attempt — re-running it would only spend the clock
# before reaching the same conclusion, and tests/test-falsify-run.sh asserts the
# counter reads ONE for that case. A persistent scaffold failure still skips the
# target and still fails the run; what changes is that it must be persistent,
# and that it is then named for what it is.
# COULD NOT START **AND** ASSERTED NOTHING. Both halves, because
# FALSIFY_SIGNAL is built ADDITIVELY -- falsify_verdict appends `failline` and
# then appends `scaffold` on top of it -- so `exit+failline+scaffold` is an
# ordinary value, not a contradiction. Testing for `scaffold` alone reads a run
# that DID observe an assertion failing as one that observed nothing.
#
# It bites on the ORACLE SETS. tests/lib-verify-repo.sh names three tests
# (test-lib-verify-repo.sh, test-verify-exit-code.sh, test-layer-containment.sh)
# run as ONE run-all.sh invocation whose output is one log. Let one member go
# genuinely red while another's `mktemp -d` collapses, and the log holds a
# `FAIL:` line and a `SCAFFOLD-FAILED:` line together: the retry below then
# re-runs all three a further FR_BASELINE_ATTEMPTS-1 times against a 360s clock,
# and the skip is reported as "the ENVIRONMENT rather than the oracle" directly
# above the excerpt showing the assertion that failed. The reader is sent at the
# machine while the tree is broken.
#
# This is the same rule falsify_verdict already applies one channel over, for
# the same reason, in the same words: "A FAIL: line printed before the signal
# still wins: the assertion WAS observed failing". The scaffold channel was the
# one place it was not applied.
#
# SAFE AGAINST THE OTHER DIRECTION, checked rather than assumed: every real test
# in this suite `exit`s immediately after printing SCAFFOLD-FAILED:, so a
# genuine collapse carries NO `^FAIL:` line and is still retried. The only files
# that emit both are two FIXTURES in tests/test-falsify-run.sh, and both are
# green on the pristine tree by construction -- their baselines never reach
# here. (The driver's own `   FAIL  (…)` line has no colon and is not matched by
# falsify_has_fail_line.)
fr_scaffold_only() {   # <signal> → 0 when the oracle could not start and asserted nothing
  [[ "$1" == *scaffold* && "$1" != *failline* ]]
}

# WHAT A BASELINE OR A CONTROL LEFT IS NOT THE NEXT MUTANT'S (bugs review
# TST-35). A mutant's run ends in _fr_slot_restore, which re-seeds a tree the
# run left changed. The baseline and the controls ran in a slot too and ended in
# nothing: a test that leaves a file in the tree and fails when it finds one
# there killed the first mutant to run in slot 0 after the baseline, and the
# next in a slot after a control, whatever the mutant was. Same check, same
# limit: `git status` does not show a file git ignores, or one under .git.
_fr_slot_clean() {   # <slot> <target> <what ran there> → a NOTE on stdout if the tree had changed
  local slot="$1" tree
  tree="$(fr_slot_tree "$slot")"
  [[ "$(falsify_tree_fingerprint "$tree")" != "$(cat "$FR_OUT/w$slot.porcelain" 2>/dev/null)" ]] || return 0
  if fr_seed_slot "$slot"; then
    printf 'NOTE|reseed|%s|%s left the worker tree changed; slot %s re-seeded\n' "$2" "$3" "$slot"
  else
    falsify_tree_fingerprint "$tree" > "$FR_OUT/w$slot.porcelain"
    printf 'NOTE|reseed-failed|%s|slot %s could NOT be re-seeded after %s; every later mutant in it runs against a tree that is not the repo\n' "$2" "$slot" "$3"
  fi
}

# --stop-at-kill: the names in a baseline's times file, quickest first. A test
# timed more than once (a baseline that was retried) counts with its slowest
# time, as for its clock; tests that tie keep the order they were first seen in,
# which is the driver's own, so an order that changes nothing reads as that.
# A re-seed in the run's own shell (after the baseline, before and after the
# second one) reports like a mutant's: the NOTE on stdout, and a failure named
# on stderr and counted, so the run exits non-zero as it does for a slot that
# could not be re-seeded after a mutant (review of 9d07b9d: these went by with
# a NOTE and exit 0, and the mutants that ran next were scored on that tree).
_fr_main_note() {   # <a NOTE line, or nothing>
  [[ -n "$1" ]] || return 0
  printf '%s\n' "$1"
  if [[ "$1" == 'NOTE|reseed-failed|'* ]]; then
    fr_err "RESEED FAILED — ${1#NOTE|reseed-failed|*|}"
    FR_RESEED_FAILED=$(( FR_RESEED_FAILED + 1 ))
  fi
}

fr_test_order() {   # <times file> → "<test> <test> ..."
  awk '$2 ~ /^[0-9]+$/ { if (!($1 in m) || $2 + 0 > m[$1]) m[$1] = $2 + 0; if (!($1 in o)) o[$1] = ++n }
       END { for (k in m) printf "%d %d %s\n", m[k], o[k], k }' "$1" 2>/dev/null \
    | sort -k1,1n -k2,2n | awk '{ printf "%s%s", (NR > 1 ? " " : ""), $3 }'
}
# test-times.conf: a rough time for each test, `<test> <seconds>`, by which the
# order is known BEFORE the baseline, so that the second baseline need not wait
# for the first (the two took 24 of the 32 minutes a slice of sandbox-common.sh spent
# before its first mutant, three of four workers idle, 2026-12-30). The list says in
# which order, and nothing else: the tests are the oracle field's, each once,
# whatever is listed; one that is not listed counts as FR_UNLISTED seconds, a
# middle time, and a line for a test of no set is not read. A line that is no
# `<test> <digits>` is passed over, and of two for one test the later counts. So
# an old or a damaged list costs time, and a missing one sends a target the old
# way, as does one that knows less than half of the set: the order would be little
# better than a guess, and each mutant would pay for that.
FR_UNLISTED=30
fr_listed_times() {   # <oracle-set> → "<listed 0|1> <seconds> <index> <test>" per test of the set
  { cat "$FR_TEST_TIMES" 2>/dev/null; printf '\n'; } | LC_ALL=C awk -v set="$1" -v other="$FR_UNLISTED" '
    NF == 2 && $2 ~ /^[0-9]+$/ && length($2) < 7 { t[$1] = $2 + 0 }
    END { n = split(set, a, ",")
          for (i = 1; i <= n; i++) printf "%d %d %d %s\n", (a[i] in t), (a[i] in t ? t[a[i]] : other), i - 1, a[i] }'
}
fr_listed_order() {   # <oracle-set> → "<test> <test> ..." quickest first, or nothing where less than half is listed
  fr_listed_times "$1" | sort -k2,2n -k3,3n \
    | awk '{ known += $1; o = o (NR > 1 ? " " : "") $4 } END { if (2 * known >= NR && NR > 1) printf "%s", o }'
}
fr_test_seen() {   # <times file> → the names in the order first seen
  awk '$2 ~ /^[0-9]+$/ && !($1 in o) { o[$1] = 1; printf "%s%s", (n++ ? " " : ""), $1 }' "$1" 2>/dev/null
}

fr_test_slowest() {   # <times file> → "<test>=<seconds> ...", each with its slowest, by name
  awk '$2 ~ /^[0-9]+$/ { if (!($1 in m) || $2 + 0 > m[$1]) m[$1] = $2 + 0 } END { for (k in m) print k "=" m[k] }' "$1" 2>/dev/null \
    | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'
}

# Five times, also where the baselines ran beside each other. Most of those times hold
# load already, but not the slowest tests': these run last, when little else does, and
# took 1.0 to 1.15 times their quiet time. With three times that a busy machine stopped
# one, and a mutant that had been KILLED was UNPROVEN (2026-12-30).
fr_test_clocks() {   # <times file> → "<test>=<seconds> ..." for RA_TEST_CLOCKS
  awk -v t="$FR_TIMEOUT" '
    $2 ~ /^[0-9]+$/ { if (!($1 in m) || $2 + 0 > m[$1]) m[$1] = $2 + 0; if (!($1 in o)) o[$1] = ++n }
    END {
      for (k in m) { c = 5 * (m[k] + 1); if (c < t) c = t; out[o[k]] = k "=" c }
      for (i = 1; i <= n; i++) printf "%s%s", (i > 1 ? " " : ""), out[i]
    }' "$1" 2>/dev/null
}

fr_run_baseline() {   # <oracle> — leaves FALSIFY_* set by the LAST attempt
  local oracle="$1" attempt=1 bl
  while :; do
    falsify_run_oracle "$(fr_slot_tree 0)" "$oracle" "$FR_OUT/baseline.log" \
      "$(fr_effective_timeout "$oracle")" "baseline"
    falsify_verdict "$FALSIFY_RC" "$FR_OUT/baseline.log" "$FALSIFY_TIMED_OUT"
    fr_scaffold_only "$FALSIFY_SIGNAL" || return 0
    (( attempt >= FR_BASELINE_ATTEMPTS )) && return 0
    # NAMED EVERY TIME, even when the retry then succeeds. A scaffold failure
    # that is silently absorbed is a machine getting worse with nothing saying
    # so, and the whole reason this is bounded at FR_BASELINE_ATTEMPTS rather
    # than looped until green.
    fr_warn "the PRISTINE baseline for '$oracle' could not SET ITSELF UP (attempt $attempt of $FR_BASELINE_ATTEMPTS, signal=$FALSIFY_SIGNAL) — that is the environment, not a verdict, so it is retried rather than read as a red oracle"
    while IFS= read -r bl; do
      fr_warn "  baseline attempt $attempt: $bl"
    done < <(fr_oracle_excerpt "$FR_OUT/baseline.log")
    attempt=$(( attempt + 1 ))
  done
}

# Both baselines at once, and the coverage pass beside them: what the target's
# mutants need, all of it over when this returns, and --jobs of it at once. The first baseline is
# fr_run_baseline as ever, in slot 0, attempts included; the second is one run of
# the whole set in <order>, in a tree of its own seeded for it. Each leaves its
# verdict in a file, since each is a job. Nothing is stopped early: where one is
# red the others are waited for, and the caller then says what it says today.
# Beside other work a set takes up to 1.6 times its quiet time (CI, 2026-12-29),
# and project.sh's came within a minute of its clock that way. A baseline stopped
# by it would cost the whole target, so these two get twice the set's clock.
_fr_base_job() {   # <first|order> <oracle> <order> <times file> <verdict file>
  _fr_fixed_room
  rm -f "$4" "$5"
  # Seeded here and not in the job, as a coverage job's tree is: an interrupt does
  # not reach a copy that a job has started.
  if [[ "$1" == order ]] && ! fr_seed_slot order; then
    printf '%s\n' 'UNPROVEN|1|unseeded|0' > "$5"; return 0
  fi
  ( FR_RA_CLOCKS=""; FR_RA_ORDER="$3"; FR_RA_TIMES="$4"; FR_TIMEOUT=$(( FR_TIMEOUT * 2 ))
    if [[ "$1" == first ]]; then
      fr_run_baseline "$2"
    else
      falsify_run_oracle "$(fr_slot_tree order)" "$2" "$FR_OUT/baseline.order.log" \
        "$(fr_effective_timeout "$2")" "baseline.order"
      falsify_verdict "$FALSIFY_RC" "$FR_OUT/baseline.order.log" "$FALSIFY_TIMED_OUT"
      fr_rm_tree "$(fr_slot_tree order)"
    fi
    printf '%s|%s|%s|%s\n' "$FALSIFY_VERDICT" "$FALSIFY_RC" "$FALSIFY_SIGNAL" "$FALSIFY_MS" > "$5" ) &
  FR_BASE_PIDS+=("$!")
}
_fr_first_red() { [[ -s "$FR_OUT/base.first" && "$(< "$FR_OUT/base.first")" != 'SURVIVED|'* ]]; }
_fr_base_result() {   # <verdict file> — into FALSIFY_*
  # A job that left none (killed for want of memory, say) proved nothing.
  FALSIFY_VERDICT=UNPROVEN; FALSIFY_RC=1; FALSIFY_SIGNAL=no-result; FALSIFY_MS=0
  [[ ! -s "$1" ]] || IFS='|' read -r FALSIFY_VERDICT FALSIFY_RC FALSIFY_SIGNAL FALSIFY_MS < "$1"
}
fr_baselines_at_once() {   # <index> <target> <oracle> <order> → 1 when the coverage pass failed
  local i="$1" target="$2" oracle="$3" cover=0 g
  rm -f "$FR_OUT/base.first" "$FR_OUT/base.order" "$FR_OUT/cover.notes"
  _fr_base_job first "$oracle" "" "$FR_OUT/times.$i" "$FR_OUT/base.first"
  # A first one that is over and red by the time there is room, as with --jobs 1:
  # the target is skipped, so nothing more is started for it.
  _fr_fixed_room
  if ! _fr_first_red; then
    _fr_base_job order "$oracle" "$4" "$FR_OUT/times.$i.order" "$FR_OUT/base.order"
    _fr_fixed_room
    # Its records are printed after the baseline's, as ever.
    if (( FR_SELECT )) && ! _fr_first_red; then
      fr_cover_target "$target" "$oracle" > "$FR_OUT/cover.notes" || cover=1
    fi
  fi
  if (( ${#FR_BASE_PIDS[@]} > 0 )); then wait "${FR_BASE_PIDS[@]}" 2>/dev/null; fi
  FR_BASE_PIDS=()
  # A job that was killed (for want of memory, say) leaves its oracle running, in a
  # process group of its own. Nothing of this run is at work now, so what is still
  # registered is such a one, and it must not run on beside the mutants.
  for g in "$FR_SCRATCH"/pg/*; do
    [[ -e "$g" ]] || continue
    kill -KILL -- -"${g##*/}" 2>/dev/null; rm -f "$g"
  done
  return "$cover"
}

fr_run_control() {   # <slot> <target> <oracle> <n> <resultfile>
  local slot="$1" target="$2" oracle="$3" n="$4" res="$5"
  local tree out verdict
  tree="$(fr_slot_tree "$slot")"
  out="$FR_OUT/w$slot.log"
  falsify_run_oracle "$tree" "$oracle" "$out" "$(fr_effective_timeout "$oracle")" "c$slot.n$n"
  falsify_verdict "$FALSIFY_RC" "$out" "$FALSIFY_TIMED_OUT"

  # UNPROVEN ON A PRISTINE TREE IS THE MACHINE, NOT THE CODE — AND IT USED TO
  # VOID THE WHOLE RUN.
  #
  # falsify_verdict has three words. SURVIVED means the oracle ran and noticed
  # nothing, which on an unmutated tree is PASS. KILLED means it ran and went
  # RED with no mutation present — a real finding, fatal, and the reason
  # controls exist. UNPROVEN means it could not be measured at all: it timed
  # out, printed SCAFFOLD-FAILED, or died on a signal.
  #
  # Everything else in this tier treats that third word as a property of the
  # HOST. A mutant that lands there is UNPROVEN rather than a false KILL
  # (run.sh: `falsify_verdict()`), and AGENTS.md exempts it from the ledger
  # outright — "a ratchet
  # that cannot be satisfied everywhere at once is not a ratchet". Only here was
  # it folded in with KILLED, so one unmeasurable control ended the corpus with
  # the ledger unscored.
  #
  # Measured 2026-09-03: 1 of 34 controls self-aborted at 27.2s
  # (signal=exit+scaffold, tests/bash-dialect-lint.sh) and discarded a 95-minute
  # run. The other 33 passed, every mutant already had a verdict, and nothing
  # about the CODE was in question.
  #
  # SO IT IS RETRIED ONCE, WHICH IS THE MEASUREMENT THAT SEPARATES THE TWO
  # CASES rather than a threshold guessed in advance. Transient load passes the
  # second time; a genuinely broken or persistently unmeasurable oracle fails
  # twice and stays fatal, so the guard keeps its teeth. A KILLED control is NOT
  # retried — the oracle went red on undamaged code, retrying only risks
  # laundering a flaky assertion into a pass.
  local retried=0 first_signal=""
  if [[ "$FALSIFY_VERDICT" == "UNPROVEN" ]]; then
    retried=1
    first_signal="${FALSIFY_SIGNAL:-none}"
    falsify_run_oracle "$tree" "$oracle" "$out" "$(fr_effective_timeout "$oracle")" "c$slot.n$n.retry"
    falsify_verdict "$FALSIFY_RC" "$out" "$FALSIFY_TIMED_OUT"
  fi

  # SURVIVED is falsify_verdict's word for "the oracle noticed nothing", which
  # on an unmutated tree is exactly PASS. Anything else means the oracle went
  # red with no mutation present.
  if [[ "$FALSIFY_VERDICT" == "SURVIVED" ]]; then verdict=PASS; else verdict=FAIL; fi
  printf 'CONTROL|%s|%s|%s|%s|%s|%s\n' \
    "$verdict" "$target" "$oracle" "$n" "$FALSIFY_SIGNAL" "$FALSIFY_MS" > "$res"

  # A RETRY THAT NOBODY COUNTS IS A GATE QUIETLY GETTING WEAKER. A host that
  # needs one control in thirty retried is loaded; a host that retries half of
  # them is telling you the tier is no longer measuring anything there, and that
  # has to be visible without reading verdicts one by one. Carried as a NOTE so
  # the 7-field CONTROL grammar the harvester parses is untouched.
  if (( retried == 1 )); then
    printf 'NOTE|control-retried|%s|%s (first attempt %s, retried: %s)\n' \
      "$target" "$oracle" "$first_signal" "$FALSIFY_VERDICT" >> "$res"
  fi

  # A FAILED CONTROL THAT CANNOT SAY WHAT FAILED IS HALF A FINDING. `$out` is
  # "$FR_OUT/w<slot>.log" — per SLOT, reused by the next mutant that lands
  # there, and removed with the scratch tree at exit. So by the time anyone
  # reads the error, the oracle's own FAIL: lines are gone.
  #
  # Measured the hard way: the first real macOS run to trip a control
  # (2026-08-21, jobs=8) reported `exit+failline` on
  # tests/bash-dialect-lint.sh and nothing whatsoever about WHICH assertion
  # went red — which is the one fact needed to tell a load-sensitive oracle
  # from a defect in it, and F32's standing advice is to look for a mechanism
  # before reaching for --timeout.
  #
  # Carried as NOTE records rather than dumped to stderr, because fr_harvest
  # already prints every record line to stdout: the diagnosis then lands in the
  # run log beside the CONTROL record it explains, in order, instead of
  # interleaved with whatever other workers were writing at the time.
  if [[ "$verdict" == "FAIL" ]]; then
    # THE CONTINUATION LINES MATTER AS MUCH AS THE FAIL: LINE. This repo's
    # `check` helper prints the failure name on the FAIL: line and the
    # `expected:` / `got:` values INDENTED underneath it. Grepping only `^FAIL:`
    # therefore captures the name of the assertion and discards the evidence —
    # measured on the first host run that produced a diagnosis (2026-08-21):
    # five of six captured lines were bare names, and the only one that told
    # anybody anything was the case whose message happened to be on one line.
    fr_oracle_excerpt "$out" \
      | while IFS= read -r cl; do
          printf 'NOTE|control-output|%s|%s\n' "$target" "$cl" >> "$res"
        done
    # THE SPLIT THE 2026-08-22 RUN COULD NOT MAKE. A control that times out says
    # the ceiling was passed; it does not say whether the oracle overran it or
    # the watchdog noticed late. One number separates them, and without it the
    # only way to tell was to reason about which signals can be ignored.
    if [[ -n "${FALSIFY_LATE_MS:-}" ]]; then
      printf 'NOTE|control-clock|%s|the watchdog fired %sms past its %ss ceiling; the oracle then took %sms in total
'         "$target" "$FALSIFY_LATE_MS" "$(fr_effective_timeout "$oracle")" "$FALSIFY_MS" >> "$res"
    fi
    # An oracle that went red with no FAIL: line at all is a DIFFERENT event —
    # a bare non-zero exit — and saying nothing would read as "no output was
    # captured" rather than "there was none".
    if ! grep -qE '^(FAIL:|SCAFFOLD-FAILED:|TEST-TIMEOUT:)' "$out" 2>/dev/null; then
      printf 'NOTE|control-output|%s|(no FAIL: or SCAFFOLD-FAILED: line — the oracle exited non-zero in silence; last line was: %s)\n' \
        "$target" "$(tail -1 "$out" 2>/dev/null | tr -d '|')" >> "$res"
    fi
  fi
  _fr_slot_clean "$slot" "$target" "a control" >> "$res"
  return 0
}

# ── the worker pool ───────────────────────────────────────────────────────────
declare -A FR_PID_SLOT=()
declare -A FR_PID_RESULT=()
# The clock each mutant's oracle ran against, for its TIMEOUT note: --timeout
# times the size of the target's WHOLE set (fr_effective_timeout()), which is
# also the clock a --select-oracles subset runs against, so the record's own
# oracle field, a subset there, cannot give it.
declare -A FR_PID_CLOCK=()
# What `wait` said about each finished worker. Kept beside the maps above
# and populated by fr_wait_for_slot, because the status is the ONLY thing that
# distinguishes a worker that gave up from one that was killed — see
# fr_exit_cause.
declare -A FR_PID_STATUS=()
FR_FREE_SLOTS=()
FR_KILLED=0
FR_SURVIVED=0
FR_UNPROVEN=0
FR_TIMEOUTS=0
FR_ASSERTLESS=0
FR_BROKEN=0
FR_SHORT=0                   # targets whose mutant list was not read to its end
FR_RESEED_FAILED=0
# A target whose PRISTINE baseline is not green is skipped WHOLE, and every one
# of its mutants leaves the corpus without ever being attempted. That is not the
# same event as a mutant that ran and produced nothing (FR_BROKEN), and it is
# invisible in TOTAL, whose first field counts the targets fr_load_targets
# ACCEPTED — not the ones that were measured (backlog F54).
FR_SKIPPED_TARGETS=0
FR_SKIPPED_MUTANTS=0
# Control runs: the PRISTINE oracle, executed in a real worker slot, under the
# same load as the mutants around it. See fr_run_control.
FR_CONTROLS_OK=0
FR_CONTROLS_FAILED=0
FR_CONTROLS_RETRIED=0
FR_T_KILLED=0
FR_T_SURVIVED=0
FR_T_UNPROVEN=0
FR_T_TIMEOUTS=0
FR_T_ASSERTLESS=0

# Why a worker produced nothing, from its `wait` status. A FUNCTION, and a pure
# one, because tests/test-falsify-run.sh asserts on the sentence directly: the
# defect it closes is that this sentence did not exist at all. "A worker
# produced no verdict" and "a worker was SIGKILLed by something else" are the
# same observation until somebody prints the status, and on macOS 158 of 264
# mutants left the measured set through that silence (backlog F52).
fr_exit_cause() {   # <wait status, possibly empty> → a clause for the error line
  local st="${1:-}" sig
  case "$st" in
    ''|*[!0-9]*) printf 'exit status not captured'; return 0 ;;
  esac
  # `> 128`, never `>= 128`: 128 is an exit status of 128, and reading it as
  # signal 0 would name a signal that does not exist for a worker that simply
  # exited.
  if (( st == 0 )); then
    printf 'it exited 0 and wrote nothing'
  elif (( st > 128 && st <= 192 )); then
    sig="$(kill -l "$(( st - 128 ))" 2>/dev/null)"
    printf 'it was KILLED BY SIG%s' "${sig:-$(( st - 128 ))}"
  else
    printf 'it exited %s' "$st"
  fi
}

fr_harvest() {   # <pid> — print that mutant's records and tally them
  local pid="$1"
  local slot="${FR_PID_SLOT[$pid]}" res="${FR_PID_RESULT[$pid]}"
  local line f2 f3 f7 c_target c_oracle c_sig c_ms co_line rs_detail
  local cause
  cause="$(fr_exit_cause "${FR_PID_STATUS[$pid]:-}")"
  # `?` rather than --timeout when a launch site set none: falling back to
  # --timeout would bring back, in silence, the wrong clock this map replaced.
  local clock="${FR_PID_CLOCK[$pid]:-?}" tclock=""
  unset "FR_PID_SLOT[$pid]" "FR_PID_RESULT[$pid]" "FR_PID_STATUS[$pid]" "FR_PID_CLOCK[$pid]"
  FR_FREE_SLOTS+=("$slot")
  tclock="$(sed -n 's/^NOTE|test-clock|[^|]*|//p' "$res" 2>/dev/null | head -1)"
  if [[ ! -s "$res" ]]; then
    fr_err "a mutant worker produced no verdict at all (slot $slot; $cause) — not counted as a kill"
    FR_BROKEN=$(( FR_BROKEN + 1 ))
    rm -f "$res"
    return 0
  fi
  while IFS= read -r line; do
    printf '%s\n' "$line"
    IFS='|' read -r _ f2 f3 f4 _ _ f7 f8 _ <<< "$line"
    case "$line" in
      'MUTANT|'*)
        case "$f2" in
          KILLED)   FR_KILLED=$(( FR_KILLED + 1 ));   FR_T_KILLED=$(( FR_T_KILLED + 1 )) ;;
          SURVIVED) FR_SURVIVED=$(( FR_SURVIVED + 1 )); FR_T_SURVIVED=$(( FR_T_SURVIVED + 1 )) ;;
          UNPROVEN) FR_UNPROVEN=$(( FR_UNPROVEN + 1 )); FR_T_UNPROVEN=$(( FR_T_UNPROVEN + 1 )) ;;
        esac
        case "$f7" in
          *timeout*)
            FR_TIMEOUTS=$(( FR_TIMEOUTS + 1 )); FR_T_TIMEOUTS=$(( FR_T_TIMEOUTS + 1 ))
            # A timeout WITH a failline is still a kill — the assertion was seen
            # failing before the clock ran out. Say which happened.
            #
            # AND SAY HOW LONG IT ACTUALLY RAN. This note used to print the
            # CONFIGURED clock — "TIMEOUT after 600s" — for a mutant whose own
            # record says it finished in well under a second. That is not a
            # loose way of saying the same thing: it is the reporter stating a
            # measurement it never took, and it hid a live contradiction for as
            # long as it stood. Measured on macOS, 2026-08-20, --timeout 600:
            # tests/integration/docker-shim.sh reported 3 timeouts inside a
            # target whose entire wall time was 64s, and tests/lib-layer-checks.sh
            # reported 1 inside 54s. Neither is possible against a 600-second
            # clock, and one of them turned a SURVIVED mutant into an UNPROVEN
            # one — which drops a ledger obligation in silence, the single thing
            # this tier exists to stop. Backlog F50.
            #
            # $f8 is the mutant's own measured elapsed, from the record printed
            # three lines above. Both numbers are named because it is the
            # RELATIONSHIP that carries the meaning: a real timeout ran at least
            # as long as its clock, and anything else is the tier reporting a
            # verdict it did not observe.
            # A test stopped by its own clock: the set ran for less than its
            # clock, and the note names the test and the clock that stopped it.
            if [[ -n "$tclock" && "$f2" == "UNPROVEN" ]]; then
              fr_warn "TIMEOUT: $tclock ran past its own clock; the oracle ran $(fr_secs "$f8") in all (UNPROVEN — nothing was observed asserting): $f3"
            elif [[ -n "$tclock" ]]; then
              fr_warn "TIMEOUT: $tclock ran past its own clock; the oracle ran $(fr_secs "$f8") in all (killed by a FAIL: line): $f3"
            elif [[ "$f2" == "UNPROVEN" ]]; then
              fr_warn "TIMEOUT: the oracle ran $(fr_secs "$f8") against a ${clock}s clock (UNPROVEN — nothing was observed asserting): $f3"
            else
              fr_warn "TIMEOUT: the oracle ran $(fr_secs "$f8") against a ${clock}s clock (killed before the clock ran out): $f3"
            fi ;;
        esac
        # A signal death is UNPROVEN, and silently so it would look like an
        # ordinary assertion gap in the ledger. Name the likely cause where the
        # reader can act on it: --jobs workers each run a whole run-all.sh, and
        # on a memory-capped host the kernel picks one.
        case "$f7" in
          *signal*) fr_warn "ORACLE KILLED BY A SIGNAL (UNPROVEN — nothing was observed asserting; check the host's memory cap against --jobs $FR_JOBS): $f3" ;;
        esac
        # A KILL WITH NO ASSERTION ATTACHED. The oracle exited non-zero and
        # never printed a FAIL: line — it did not time out, was not signalled,
        # and did not report a scaffold failure, all of which are UNPROVEN
        # above. What is left is a test that aborted somewhere without
        # reporting, and the tier reads that as "the mutation was noticed".
        #
        # This is the third member of a family found one mutant at a time, by
        # hand, never by the gate: F35 (a signal death scored as a kill), F30
        # (a load-induced one), F43 (an errexit abort, where two of
        # shared-files.sh's mutants were "killed" by an oracle that never
        # reached an assertion). The evidence column has recorded which channel
        # produced every kill since the tier was written; nothing read it.
        if [[ "$f2" == "KILLED" && "$f7" != *failline* ]]; then
          FR_ASSERTLESS=$(( FR_ASSERTLESS + 1 )); FR_T_ASSERTLESS=$(( FR_T_ASSERTLESS + 1 ))
          fr_warn "KILLED WITH NO ASSERTION ATTACHED (signal=$f7 — the oracle exited non-zero without printing a FAIL: line, so nothing was observed asserting): $f3"
        fi ;;
      'CONTROL|PASS|'*) FR_CONTROLS_OK=$(( FR_CONTROLS_OK + 1 )) ;;
      'CONTROL|FAIL|'*)
        FR_CONTROLS_FAILED=$(( FR_CONTROLS_FAILED + 1 ))
        # Its own split: a CONTROL record is 7 fields and a MUTANT record is 9,
        # so the shared positional read above lands `signal` and `ms` in the
        # wrong variables. Contorting the record to line up with MUTANT's
        # layout would be the other way to do this, and would make the grammar
        # answer to the parser instead of the other way round.
        IFS='|' read -r _ _ c_target c_oracle _ c_sig c_ms <<< "$line"
        # Named at the moment it happens, not only in the summary: this is the
        # line that says every kill around it is suspect.
        fr_err "CONTROL FAILED — the PRISTINE oracle went red under this run's own load (signal=${c_sig:-none}, $(fr_secs "$c_ms")): $c_target via $c_oracle. Kills recorded near it cannot be trusted." ;;
      'NOTE|control-output|'*)
        # Echoed to stderr as well as stdout: the CONTROL FAILED error above it
        # is on stderr, and a reader following the failure must not have to
        # cross streams to find out what went red.
        IFS='|' read -r _ _ _ co_line <<< "$line"
        fr_warn "  control output: $co_line" ;;
      'NOTE|control-retried|'*)
        FR_CONTROLS_RETRIED=$(( FR_CONTROLS_RETRIED + 1 ))
        IFS='|' read -r _ _ _ cr_detail <<< "$line"
        fr_warn "CONTROL RETRIED — the pristine oracle could not be MEASURED on the first attempt (the host, not the code); the retry decided it: $cr_detail" ;;
      'NOTE|write-failed|'*) FR_BROKEN=$(( FR_BROKEN + 1 )) ;;
      'NOTE|selection-miss|'*) FR_SEL_MISS=$(( FR_SEL_MISS + 1 )) ;;
      'NOTE|selection-rerun|'*) FR_SEL_RERUN=$(( FR_SEL_RERUN + 1 )) ;;
      'NOTE|reseed-failed|'*)
        # Loud where it happens, and counted, because every verdict recorded in
        # that slot afterwards came from a tree that is not this repo.
        IFS='|' read -r _ _ _ rs_detail <<< "$line"
        fr_err "RESEED FAILED — $rs_detail"
        FR_RESEED_FAILED=$(( FR_RESEED_FAILED + 1 )) ;;
      'NOTE|foreign-timeout-flag|'*)
        # Never silent. This is the event that used to arrive as an UNPROVEN
        # mutant and take a survivor out of the ledger's reach with it.
        fr_warn "FOREIGN TIMEOUT FLAG — $f4. Not scored as a timeout: $f3" ;;
    esac
  done < "$res"
  rm -f "$res"
}

fr_wait_for_slot() {   # block until at least one slot is free
  local p rc reaped harvested=0
  local -a ended=()
  while (( harvested == 0 )); do
    (( ${#FR_PID_SLOT[@]} > 0 )) || return 0
    # `-p` names the pid that finished, so this loop learns WHICH worker ended
    # and keeps the status `wait` already returned. Bare `wait -n` threw the
    # status away and then identified the finished worker with `kill -0`, which
    # answers "does some process hold this pid" — not "is this still my
    # worker". Both halves of that mattered: the discarded status is the one
    # fact that says why a worker produced nothing, and on a host that recycles
    # pids quickly the `kill -0` answer can be about somebody else's process.
    # `wait -n -p` is bash 5.0; bash-floor.sh declares 5.1.
    reaped=""
    wait -n -p reaped 2>/dev/null
    rc=$?
    # bash 5.2 UNSETS -p's variable before it assigns it ("The variable will be
    # unset initially", bash(1)) and assigns nothing when it reaps nothing (127),
    # so the `reaped=""` above does not survive the call. Under this file's
    # `set -u` the next read ended the whole run — measured in CI, `reaped:
    # unbound variable`, every later target unscored. Back to empty, which the
    # code below already reads as "wait named no worker".
    reaped="${reaped:-}"
    # `-p` DOES NOT SET ITS VARIABLE AT THE DECLARED FLOOR. Measured by the
    # bash-floor CI job: the same commit passes this file's §11d wiring
    # assertion on bash 5.2 (ubuntu:24.04) and fails it on 5.1 (ubuntu:22.04)
    # with "exit status not captured". The reason inside bash is not established
    # here and this comment will not invent one — what matters is that the
    # status must still be attributable at 5.1, which bash-floor.sh declares.
    #
    # `wait -n` returned A status; the scan says WHICH workers ended. When
    # exactly one did, those are the same worker and the attribution is sound.
    # When two ended in the same instant it is not, so nothing is attributed and
    # fr_exit_cause says "not captured" rather than picking one.
    if [[ -z "$reaped" ]]; then
      ended=()
      for p in "${!FR_PID_SLOT[@]}"; do
        kill -0 "$p" 2>/dev/null || ended+=("$p")
      done
      (( ${#ended[@]} == 1 )) && reaped="${ended[0]}"
    fi
    if [[ -n "$reaped" && -n "${FR_PID_SLOT[$reaped]:-}" ]]; then
      # 127 IS `wait`'s OWN "there are no unwaited-for children", not a status
      # any child exited with. At the declared floor, bash 5.1 returns it
      # intermittently for a child that has ALREADY terminated — measured, not
      # inferred: the bash-floor CI job reported `it exited 127` for a worker
      # the test had SIGKILLed, and the identical job passed on re-run.
      # Recording it as the worker's exit status makes fr_exit_cause state a
      # number nothing measured, which is the one thing this whole channel
      # exists to stop.
      if (( rc == 127 )); then FR_PID_STATUS["$reaped"]=""; else FR_PID_STATUS["$reaped"]="$rc"; fi
      fr_harvest "$reaped"
      harvested=$(( harvested + 1 ))
      continue
    fi
    for p in "${!FR_PID_SLOT[@]}"; do
      kill -0 "$p" 2>/dev/null && continue
      fr_harvest "$p"
      harvested=$(( harvested + 1 ))
    done
    # 127 is `wait -n`'s "there is nothing left to wait for". Draining here is
    # what keeps this loop from spinning if a child is gone but unaccounted for.
    if (( harvested == 0 && rc == 127 )); then
      for p in "${!FR_PID_SLOT[@]}"; do
        fr_harvest "$p"
        harvested=$(( harvested + 1 ))
      done
    fi
  done
}

fr_drain() { while (( ${#FR_PID_SLOT[@]} > 0 )); do fr_wait_for_slot; done; }

# ── target selection ──────────────────────────────────────────────────────────
FR_TARGETS=()
FR_ORACLES=()

fr_load_targets() {
  local kind lineno target category oracle funcs skipped=0 targeted=0 in_target x hit
  local -A excluded=()
  # The 6th field is an EXECUTED-PARTIAL row's function list (its mutation
  # unit); the 7th, a DEFERRED/EXCLUDED reason, is never read here.
  while IFS='|' read -r kind lineno target category oracle funcs _; do
    [[ "$kind" == "ACTIVE" ]] || continue
    [[ -n "$target" ]] || continue
    case "$category" in
      GREPPED-ONLY) skipped=$(( skipped + 1 )); continue ;;
      # The unit is the named functions (generate.sh's FALSIFY_FUNCTIONS):
      # mutating the whole file would manufacture survivors in code the suite
      # never runs. An empty list is refused rather than read as "the file".
      EXECUTED-PARTIAL)
        if [[ -z "$funcs" || "$funcs" == "-" ]]; then
          fr_err "$FR_CONF:$lineno: $target is EXECUTED-PARTIAL with no function list — the 4th field is its mutation unit"
          return 2
        fi ;;
      EXECUTED-WHOLE) funcs="" ;;
      *)
        fr_err "$FR_CONF:$lineno: $target has category '${category:-<empty>}', which this runner does not know"
        return 2 ;;
    esac
    # Both filters are judged on every row, so each can say on its own that it
    # matched nothing, whatever the other one did.
    in_target=1
    if [[ -n "$FR_TARGET" && "$target" != "$FR_TARGET" && "${target##*/}" != "$FR_TARGET" ]]; then
      in_target=0
    else
      targeted=$(( targeted + 1 ))
    fi
    hit=0
    for x in ${FR_EXCLUDE[@]+"${FR_EXCLUDE[@]}"}; do
      if [[ "$target" == "$x" || "${target##*/}" == "$x" ]]; then excluded["$x"]=1; hit=1; fi
    done
    (( hit )) && continue
    (( in_target )) || continue
    # What it ends processes by is only safe unmutated: see its row in the map.
    if [[ "${target##*/}" == copy-wall.sh && ! -e /.dockerenv && ! -e /run/.containerenv ]]; then
      fr_err "$FR_CONF:$lineno: $target is mutated in a throw-away container only, for a mutant of it can end every process of whoever runs it"
      return 2
    fi
    if [[ ! -f "$FR_REPO/$target" ]]; then
      fr_err "$FR_CONF:$lineno: $target does not exist under $FR_REPO"
      return 2
    fi
    if [[ -z "$oracle" || "$oracle" == "-" ]]; then
      fr_err "$FR_CONF:$lineno: $target has no oracle test"
      return 2
    fi
    FR_TARGETS+=("$target")
    FR_ORACLES+=("$oracle")
    FR_OPS+=("")
    FR_FUNCS+=("$funcs")
  done < <(bash "$FR_DERIVE" --rows "$FR_CONF")
  (( FR_DEEP )) && { fr_apply_deep || return 2; }
  (( skipped > 0 )) && fr_warn "skipped $skipped GREPPED-ONLY row(s): the suite never executes them, so every mutant would survive as noise"
  if [[ -n "$FR_TARGET" ]] && (( targeted == 0 )); then
    fr_err "--target $FR_TARGET matches no active row in $FR_CONF"
    return 2
  fi
  for x in ${FR_EXCLUDE[@]+"${FR_EXCLUDE[@]}"}; do
    if [[ -z "${excluded[$x]:-}" ]]; then
      fr_err "--exclude-target $x matches no active row in $FR_CONF"
      return 2
    fi
  done
  if (( ${#FR_TARGETS[@]} == 0 )); then
    if [[ -n "$FR_TARGET" && ${#FR_EXCLUDE[@]} -gt 0 ]]; then
      fr_err "--target $FR_TARGET with --exclude-target ${FR_EXCLUDE[*]} leaves no active row in $FR_CONF"
    else
      fr_err "$FR_CONF has no active EXECUTED-* row — there is nothing to mutate"
    fi
    return 2
  fi
  return 0
}

# ── the deep pass ─────────────────────────────────────────────────────────────
# deep.conf grammar: `<target>|<operators>|<reason>`, `#` comments. Every row
# must name a target the targets map makes ACTIVE (EXECUTED-WHOLE, or
# EXECUTED-PARTIAL, whose deep pass keeps its function unit): a deep row
# for a deferred file would measure a file no default pass measures, and a
# typo would silently deepen nothing. The reason is required, as on every
# classified row in this tier: it carries the measured score that earned it.
fr_apply_deep() {
  local -A active=() deep=()
  local line n=0 t ops why i
  local -a keep_t=() keep_o=() keep_ops=() keep_f=()
  # Every active row, before --target/--exclude-target filtered them.
  while IFS='|' read -r kind _ t cat _; do
    [[ "$kind" == ACTIVE && "$cat" == EXECUTED-* ]] && active["$t"]=1
  done < <(bash "$FR_DERIVE" --rows "$FR_CONF")
  if [[ ! -f "$FR_DEEP_CONF" ]]; then fr_err "--deep: no deep map at $FR_DEEP_CONF"; return 2; fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$(( n + 1 ))
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    IFS='|' read -r t ops why <<<"$line"
    if [[ -z "$t" || -z "$ops" || -z "${why//[[:space:]]/}" ]]; then
      fr_err "$FR_DEEP_CONF:$n: a row is <target>|<operators>|<reason>, all three non-empty"; return 2
    fi
    if [[ -z "${active[$t]:-}" ]]; then
      fr_err "$FR_DEEP_CONF:$n: $t is not an active EXECUTED-* row of $FR_CONF"; return 2
    fi
    if ! FALSIFY_OPERATORS="$ops" bash -c 'source "$1"; falsify_operator_set >/dev/null' _ "$FR_GENERATE"; then
      fr_err "$FR_DEEP_CONF:$n: $t names an operator the generator does not know: $ops"; return 2
    fi
    if [[ -n "${deep[$t]:-}" ]]; then
      fr_err "$FR_DEEP_CONF:$n: a second row for $t — one row per target, naming every operator it earned"; return 2
    fi
    deep["$t"]="$ops"
  done < "$FR_DEEP_CONF"
  for (( i = 0; i < ${#FR_TARGETS[@]}; i++ )); do
    t="${FR_TARGETS[i]}"
    [[ -n "${deep[$t]:-}" ]] || continue
    keep_t+=("$t"); keep_o+=("${FR_ORACLES[i]}"); keep_ops+=("${deep[$t]}"); keep_f+=("${FR_FUNCS[i]}")
  done
  FR_TARGETS=("${keep_t[@]}"); FR_ORACLES=("${keep_o[@]}"); FR_OPS=("${keep_ops[@]}"); FR_FUNCS=("${keep_f[@]}")
  if (( ${#FR_TARGETS[@]} == 0 )); then
    fr_err "--deep: no target of this selection is in $FR_DEEP_CONF"; return 2
  fi
  return 0
}

# The operator list a target's mutants are generated with, as generate.sh
# resolves it: the deep row's, else the run's, else the defaults.
fr_target_ops() {   # <index>
  local o="${FR_OPS[$1]:-}"
  # SET, not non-empty: an explicitly empty FALSIFY_OPERATORS (`--operators ''`)
  # is handed through so generate.sh refuses it, never read as the defaults.
  if [[ -z "$o" && -n "${FALSIFY_OPERATORS+set}" ]]; then
    printf '%s' "${FALSIFY_OPERATORS//,/ }"; return 0
  fi
  if [[ -z "$o" ]]; then
    # shellcheck source=./generate.sh
    o="$(source "$FR_GENERATE"; printf '%s' "$FALSIFY_DEFAULT_OPERATORS")"
  fi
  printf '%s' "${o//,/ }"
}

# ── the coverage pass (--select-oracles, GAP-2) ──────────────────────────────
# Each oracle of a multi-oracle target runs ONCE, in its own copy of the
# pristine tree, against a copy of the target with a trace prologue after its
# first line: xtrace to a file of its own (BASH_XTRACEFD, so the test's stdout
# and stderr are untouched), with PS4 printing `<basename>:<LINENO>:`. A trace
# line naming the target's basename is a line of the target that ran (one is
# subtracted: the prologue shifted the rest down). It is a map, not a gate: the
# test need not pass, and nothing here decides a verdict.
#
# A mutant's line is matched by STATEMENT, not line alone: bash's LINENO for a
# command continued over several lines is one of them, so every line joined by
# a trailing `\`, `|`, `&&` or `||` counts as one.
#
# A TEST WHOSE TRACE HOLDS NO LINE OF THE TARGET either ran it some other way
# (extracted a function, ran a copy under another name) or never used it at
# all, and the trace cannot tell which. So it runs once more, against the
# target GUTTED: its first line, then `exit 97`. One that still passes reads
# and runs none of it, can kill no mutant, and is selected for none (NONE);
# one that fails covers every line and is always selected (ALL). On sandbox.sh
# two of the 24 oracles are NONE — test-init-no-follow.sh, which writes
# `./sandbox.sh` into the launchers it migrates and never runs one, and
# test-integration-lib.sh, which runs a fake — and as ALL they were 82 s of
# every mutant's subset (2026-11-03). A NONE oracle still runs in the rest of
# the set whenever a subset survives, so a guess that is wrong costs a miss,
# never a verdict.
#
# A LINE NO TEST TRACED goes to the tests that traced the nearest statement
# above it and the nearest below it, in the same function. Bash reports a
# command over several lines at ONE of them, and which one is not the joins'
# business: an awk program in a quoted argument is reported at the line the
# command starts on, a condition whose `||` opens its next line at the line it
# ends on, and the lines between are traced by nobody. sandbox.sh's sample
# (2026-11-03, 174 mutants) had 14 of its 20 selection misses inside one awk
# program. It also catches part of what a test runs from an extracted copy of
# a function, when the same test also ran the function itself: the other 6.
# Lines nothing reaches gain a few oracles they did not need, which costs
# nothing: their mutants survive the subset, and the rest of the set runs anyway.
#
# THE PROMPT MUST EXPAND EVERYWHERE. PS4 is expanded for every traced command,
# including those at the top level of a `bash -c` that sourced the target,
# where BASH_SOURCE is empty: there `${BASH_SOURCE[0]}` is an unbound-variable
# error under the target's own `set -u`, fatal under its `set -e`, and the
# traced run died right after the source. sandbox.sh's test-parsers.sh mapped
# 23 lines that way, and every function it asserts became a selection miss.
# `${BASH_SOURCE:+…}` expands to nothing instead.
#
# AND A RUN THAT WENT RED UNDER THE TRACE MAPS NOTHING: what it reached is not
# what the test covers. It runs once more, untraced and on its own. Green, the
# trace did it, and the test counts as ALL, the same as no trace at all. Red,
# the test fails ON ITS OWN on the pristine tree — it leans on what another
# member of the set leaves behind, which the baseline (the whole set, in one
# tree) cannot show — and any subset holding it would be red whatever the
# mutant, a kill nobody made. Selection is then off for the target, and every
# mutant runs the whole set (review of 229eab8).
# One coverage job: oracle <k> against its own copy of the pristine tree, with
# the target TRACED, GUTTED or left as it is (PLAIN). Writes cov<k>.verdict.
# The copy is removed when the job ends, so the copies do not all exist at
# once (24 × the tree for sandbox.sh), and the job is registered so that an
# interrupt reaches it. Returns 1, having started nothing, if the copy fails.
_fr_cover_job() {   # <target> <k> <oracle> <trace|gut|plain>
  local target="$1" k="$2" o="$3" mode="$4" tree="$FR_SCRATCH/cov$2"
  _fr_fixed_room
  rm -rf "$tree"
  # cp -a first, as fr_seed_slot does: on macOS it can fail over extended
  # attributes, and -R then copies what the oracles need.
  if ! cp -a "$FR_CACHE" "$tree" 2>/dev/null; then
    rm -rf "$tree"
    cp -R "$FR_CACHE" "$tree" 2>/dev/null || { rm -rf "$tree"; return 1; }
  fi
  case "$mode" in
    trace)
      : > "$FR_SCRATCH/cov$k.trace"
      { head -n 1 "$FR_CACHE/$target"
        printf 'exec {__falsify_cov}>>%q && { BASH_XTRACEFD=$__falsify_cov; PS4='"'"'+${BASH_SOURCE:+${BASH_SOURCE##*/}}:${LINENO}:'"'"'; set -x; }\n' "$FR_SCRATCH/cov$k.trace"
        tail -n +2 "$FR_CACHE/$target"; } > "$tree/$target" ;;
    gut) { head -n 1 "$FR_CACHE/$target"; printf 'exit 97\n'; } > "$tree/$target" ;;
  esac
  # Its time is nobody's business: the first baseline may be writing its own now. Its clock is a wide one: a
  # runner of GitHub took 670 s for test-repo-destructive.sh beside three others (2026-12-31). At 480 s that
  # one counted as red by itself, every mutant ran the whole set, and the job was cancelled at its limit.
  ( FR_RA_TIMES=""
    falsify_run_oracle "$tree" "$o" "$FR_SCRATCH/cov$k.log" \
      "$(( $(fr_effective_timeout "$o") * 10 ))" "cov$k.$mode"
    falsify_verdict "$FALSIFY_RC" "$FR_SCRATCH/cov$k.log" "$FALSIFY_TIMED_OUT"
    printf '%s\n' "$FALSIFY_VERDICT" > "$FR_SCRATCH/cov$k.verdict"
    fr_rm_tree "$tree"; rm -rf "$FR_SCRATCH/cov$k.log"* ) >/dev/null 2>&1 &
  FR_COV_PIDS+=("$!")
}

# Returns once one more job may start before a target's mutants: --jobs of them
# at once, the coverage pass's and the two baselines' together. Which of them
# still run is asked of bash's own table: a pid that is over can be another
# program's by now, and `wait` would come back from that one at once, for ever.
_fr_fixed_room() {
  local p run
  local -a cov base
  while :; do
    run=" $(jobs -rp | tr '\n' ' ') "; cov=(); base=()
    for p in "${FR_COV_PIDS[@]}"; do [[ "$run" != *" $p "* ]] || cov+=("$p"); done
    for p in "${FR_BASE_PIDS[@]}"; do [[ "$run" != *" $p "* ]] || base+=("$p"); done
    FR_COV_PIDS=("${cov[@]}"); FR_BASE_PIDS=("${base[@]}")
    (( ${#cov[@]} + ${#base[@]} >= FR_JOBS )) || return 0
    wait -n "${cov[@]}" "${base[@]}" 2>/dev/null
  done
}

# The coverage jobs only, by pid: a bare `wait` would also wait for any other
# child of the owning shell.
_fr_cover_wait() {
  if (( ${#FR_COV_PIDS[@]} > 0 )); then wait "${FR_COV_PIDS[@]}" 2>/dev/null; fi
  FR_COV_PIDS=()
}

# Every file the pass makes, so a target's stale verdict cannot be read as the
# next one's when a job dies before writing its own.
_fr_cover_clean() { rm -rf "$FR_SCRATCH"/cov[0-9]* "$FR_SCRATCH/cov.lines"; }

fr_cover_target() {   # <target> <oracle-set> — fills FR_SEL / FR_SEL_ON, prints NOTE|selection
  local target="$1" oracle="$2" base k n
  local -a os=() det=() red=() untraced=() alone=() ks=()
  IFS=',' read -r -a os <<<"$oracle"
  (( ${#os[@]} >= 2 )) || return 0
  base="${target##*/}"
  _fr_cover_clean
  # The slowest first, by test-times.conf, so that no long one is left for the end,
  # when the other workers have nothing to do. Every test of the set, listed or not.
  mapfile -t ks < <(fr_listed_times "$oracle" | sort -k2,2nr -k3,3n | awk '{ print $3 }')
  for k in "${ks[@]}"; do
    _fr_cover_job "$target" "$k" "${os[k]}" trace || { _fr_cover_wait; _fr_cover_clean; return 1; }
  done
  _fr_cover_wait
  # ONE FILE OF `<oracle no.>\t<line>` RECORDS, not a file per oracle. With a
  # file each, the awk below told oracles apart by `FNR == 1`, which an EMPTY
  # file (an ALL oracle) never reaches, so every oracle after one was mapped
  # with the previous oracle's lines; sandbox.sh has two ALL oracles mid-set.
  local covall="$FR_SCRATCH/cov.lines"
  : > "$covall"
  for (( k = 0; k < ${#os[@]}; k++ )); do
    if [[ "$(cat "$FR_SCRATCH/cov$k.verdict" 2>/dev/null)" != SURVIVED ]]; then
      red+=("$k")
    else
      awk -v b="$base" '
        /^\++[^:]*:[0-9]+:/ {
          sub(/^\++/, ""); f = $0; sub(/:.*/, "", f)
          if (f != b) next
          l = $0; sub(/^[^:]*:/, "", l); sub(/:.*/, "", l)
          if (l + 0 > 1) print l - 1
        }' "$FR_SCRATCH/cov$k.trace" | sort -un > "$FR_SCRATCH/cov$k.lines"
      n="$(grep -c . "$FR_SCRATCH/cov$k.lines")"; n="${n:-0}"
      if (( n > 0 )); then
        det[k]="$n"
        awk -v k="$(( k + 1 ))" '{ print k "\t" $0 }' "$FR_SCRATCH/cov$k.lines" >> "$covall"
      else
        untraced+=("$k")
      fi
    fi
    rm -f "$FR_SCRATCH/cov$k.trace" "$FR_SCRATCH/cov$k.lines" "$FR_SCRATCH/cov$k.verdict"
  done
  # The second round: each untraced oracle against the target gutted, each one
  # red under the trace once more as it is (both explained above).
  for k in "${untraced[@]}"; do
    _fr_cover_job "$target" "$k" "${os[k]}" gut || { _fr_cover_wait; _fr_cover_clean; return 1; }
  done
  for k in "${red[@]}"; do
    _fr_cover_job "$target" "$k" "${os[k]}" plain || { _fr_cover_wait; _fr_cover_clean; return 1; }
  done
  _fr_cover_wait
  for k in "${untraced[@]}"; do
    if [[ "$(cat "$FR_SCRATCH/cov$k.verdict" 2>/dev/null)" == SURVIVED ]]; then
      det[k]="NONE(passes-gutted)"
      printf '%s\t0\n' "$(( k + 1 ))" >> "$covall"
    else
      det[k]="ALL"
    fi
    rm -f "$FR_SCRATCH/cov$k.verdict"
  done
  for k in "${red[@]}"; do
    if [[ "$(cat "$FR_SCRATCH/cov$k.verdict" 2>/dev/null)" == SURVIVED ]]; then
      det[k]="ALL(red-when-traced)"
    else
      alone+=("${os[k]}")
    fi
    rm -f "$FR_SCRATCH/cov$k.verdict"
  done
  if (( ${#alone[@]} > 0 )); then
    rm -f "$covall"
    printf 'NOTE|selection|%s|off: %s fail(s) on its own on the pristine tree, so a subset holding it would be red whatever the mutant; every mutant runs the whole set\n' \
      "$target" "$(IFS=,; printf '%s' "${alone[*]}")"
    fr_warn "--select-oracles is off for $target: $(IFS=,; printf '%s' "${alone[*]}") is red on its own on the pristine tree"
    return 0
  fi
  local detail=""
  for (( k = 0; k < ${#os[@]}; k++ )); do detail+="${detail:+ }${os[k]}=${det[k]}"; done
  local ln list
  # One awk pass: statement spans and regions (a function from `name() {` to
  # its `}` in column 0; the top level between functions) of the pristine
  # target, then per line the oracles whose covered lines touch that line's
  # statement — or, when no oracle's do, the nearest traced statement's above
  # and below it in its region. An oracle with no record covers every line;
  # a NONE oracle's one record is line 0, which covers none.
  while IFS=$'\t' read -r ln list; do
    FR_SEL["$target|$ln"]="$list"
  done < <(awk -v names="$oracle" -v n="${#os[@]}" '
    BEGIN { split(names, N, ",") }
    NR == FNR {
      sid[FNR] = (cont ? sid[FNR - 1] : FNR); last = FNR
      t = $0; sub(/[ \t]+$/, "", t)
      cont = (t ~ /(\\|\||&&|\|\|)$/)
      if ($0 ~ /^[A-Za-z_][A-Za-z0-9_]*[ \t]*\(\)[ \t]*\{/) { reg++; infn = 1 }
      rg[FNR] = reg
      if (infn && $0 ~ /^\}/) { infn = 0; reg++ }
      next
    }
    { any[$1 + 0] = 1 }
    $2 + 0 == 0 { next }
    { s = sid[$2 + 0]; cov[$1 + 0, s] = 1; hit[s] = 1 }
    END {
      p = 0
      for (l = 1; l <= last; l++) {
        if (l > 1 && rg[l] != rg[l - 1]) p = 0
        if (hit[sid[l]]) p = sid[l]
        up[l] = p
      }
      q = 0
      for (l = last; l >= 1; l--) {
        if (l < last && rg[l] != rg[l + 1]) q = 0
        if (hit[sid[l]]) q = sid[l]
        dn[l] = q
      }
      for (l = 1; l <= last; l++) {
        out = ""; s = sid[l]
        for (k = 1; k <= n; k++) {
          if (!any[k]) take = 1
          else if (hit[s]) take = cov[k, s]
          else take = (up[l] && cov[k, up[l]]) || (dn[l] && cov[k, dn[l]])
          if (take) out = out (out == "" ? "" : ",") N[k]
        }
        printf "%d\t%s\n", l, out
      }
    }' "$FR_CACHE/$target" "$covall")
  rm -f "$covall"
  FR_SEL_ON["$target"]=1
  printf 'NOTE|selection|%s|lines traced per oracle (ALL: always selected — it ran the target untraced, or went red under the trace; NONE: never selected — it passes with the target gutted): %s\n' "$target" "$detail"
}

# --slice K/N: keep in <mutants> only the K-th of N slices of <target>'s
# mutants, and write its SLICE| record and an ELSEWHERE| record per identity
# dealt to another slice into <records>. Identities are dealt in the order they
# first appear, each to the slice with the fewest mutants so far, so a target's
# mutants that share one (one damage to every `return 1` of a file, or two to
# one line) stay together, the slices hold as many mutants as identities allow,
# and the generator's line order spreads a file's costly stretches over them.
fr_slice_mutants() {  # <target> <mutants.tsv> <records>
  local target="$1" mutants="$2" records="$3" k="${FR_SLICE%/*}" n="${FR_SLICE#*/}" all kept
  all="$(grep -c . "$mutants")"
  awk -F'\t' -v k="$((10#$k))" -v n="$((10#$n))" -v t="$target" -v kept="$mutants.kept" '
    $1 == "" { next }
    # First pass: each identity, in the order it first appears, and its count.
    NR == FNR { id = t ":" $1 ":" $3; if (!(id in cnt)) order[++u] = id; cnt[id]++; next }
    # Between the passes, deal: each identity to the slice holding the fewest
    # mutants so far, the lowest such slice on a tie.
    !dealt {
      for (s = 1; s <= n; s++) tot[s] = 0
      for (i = 1; i <= u; i++) {
        b = 1; for (s = 2; s <= n; s++) if (tot[s] < tot[b]) b = s
        slot[order[i]] = b; tot[b] += cnt[order[i]]
      }
      dealt = 1
    }
    slot[t ":" $1 ":" $3] == k { print > kept }
    END {
      close(kept)
      for (i = 1; i <= u; i++) if (slot[order[i]] != k) printf "ELSEWHERE|%s|%d/%d\n", order[i], slot[order[i]], n
    }' "$mutants" "$mutants" > "$records.else" || { fr_err "could not slice the mutants of $target"; return 1; }
  if [[ ! -s "$mutants.kept" ]]; then
    fr_err "--slice $FR_SLICE of $target holds no mutant: $target has fewer distinct identities than $n"
    return 1
  fi
  mv -f "$mutants.kept" "$mutants" || return 1
  kept="$(grep -c . "$mutants")"
  { printf 'SLICE|%s|%s|%s|%s\n' "$target" "$FR_SLICE" "$kept" "$all"; cat "$records.else"; } > "$records"
  rm -f "$records.else"
}

fr_usage() { sed -n '2,/^# ── end of --help/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//'; }

# ── main ──────────────────────────────────────────────────────────────────────
falsify_main() {
  local i n target oracle mutants total=0 t_run t_target skipped_n
  local n_mut ctl_at ctl_n ci ctl_pos cslot cres set_clock
  local seq op lineno sha text slot res rc=0
  local FR_OPERATORS_FLAG=0

  while (( $# > 0 )); do
    case "$1" in
      # An EMPTY name is refused, not read as "no filter": a selection whose
      # value went missing (an unset variable in a CI step) would otherwise run
      # the whole corpus in every shard.
      --target|--exclude-target)
        if [[ -z "${2:-}" ]]; then fr_err "$1 needs a file name"; return 2; fi
        if [[ "$1" == --target ]]; then FR_TARGET="$2"; else FR_EXCLUDE+=("$2"); fi
        shift 2 ;;
      --list-targets) FR_LIST_TARGETS=1; shift ;;
      --jobs) FR_JOBS="${2:-}"; shift 2 || return 2 ;;
      --controls) FR_CONTROLS="${2:-}"; shift 2 || return 2 ;;
      --max-unproven-pct) FR_MAX_UNPROVEN_PCT="${2:-}"; shift 2 || return 2 ;;
      --max-assertless) FR_MAX_ASSERTLESS="${2:-}"; shift 2 || return 2 ;;
      --timeout) FR_TIMEOUT="${2:-}"; shift 2 || return 2 ;;
      --operators) FALSIFY_OPERATORS="${2:-}"; export FALSIFY_OPERATORS; FR_OPERATORS_FLAG=1; shift 2 || return 2 ;;
      --deep) FR_DEEP=1; shift ;;
      --select-oracles) FR_SELECT=1; shift ;;
      --stop-at-kill) FR_STOP=1; shift ;;
      --slice)
        if [[ -z "${2:-}" ]]; then fr_err "--slice needs K/N"; return 2; fi
        FR_SLICE="$2"; shift 2 ;;
      -h|--help) fr_usage; return 0 ;;
      *) fr_err "unknown option: $1"; fr_usage >&2; return 2 ;;
    esac
  done
  if [[ "$FR_JOBS" == "auto" ]]; then
    local _host _quota _perf _why
    _host="$(fr_host_cpus)"; _quota="$(fr_quota_cpus)"; _perf="$(fr_perf_cpus)"
    FR_JOBS="$(fr_cpu_budget)"
    # Said out loud, with BOTH numbers: "jobs=8" alone leaves a reader unable to
    # tell a quota from a small machine, and the gap is the whole finding.
    # Branch on whether a quota EXISTS, never on whether it currently BINDS.
    # A quota equal to the machine's CPU count is still a quota, and saying "no
    # cgroup CPU quota in effect" there is a lie that costs a reader the one
    # fact they came for. Caught by a 2-CPU CI runner against a planted 2-CPU
    # quota, where `quota < host` is false and the message said the opposite of
    # the truth.
    if [[ -n "$_quota" ]]; then
      _why="the cgroup quota allows $_quota; nproc does not see the quota"
    else
      _why="no cgroup CPU quota in effect"
    fi
    # Stated whenever the machine HAS performance levels, not only when they
    # bind — for the same reason the quota is: a reader who is told nothing
    # cannot tell "all cores are equal here" from "nobody looked".
    if [[ -n "$_perf" ]]; then
      _why="$_why; $_perf of them are performance cores, and this tier is bound by process creation rather than by computation"
    fi
    fr_warn "--jobs auto -> $FR_JOBS (the OS reports $_host CPU(s), $_why)"
  fi
  if [[ "$FR_SELECT" != 0 && "$FR_SELECT" != 1 ]]; then
    fr_err "FALSIFY_SELECT must be 0 or 1, got '${FR_SELECT}'"; return 2
  fi
  if [[ "$FR_STOP" != 0 && "$FR_STOP" != 1 ]]; then
    fr_err "FALSIFY_STOP_AT_KILL must be 0 or 1, got '${FR_STOP}'"; return 2
  fi
  if [[ ! "$FR_JOBS" =~ ^[1-9][0-9]*$ ]]; then
    fr_err "--jobs must be a positive integer or 'auto', got '${FR_JOBS}'"; return 2
  fi
  if (( FR_DEEP && FR_OPERATORS_FLAG )); then
    fr_err "--deep and --operators both choose the operators; give one"; return 2
  fi
  if [[ ! "$FR_CONTROLS" =~ ^[0-9]+$ ]]; then
    fr_err "--controls must be a non-negative integer, got '${FR_CONTROLS}'"; return 2
  fi
  if [[ -n "$FR_MAX_UNPROVEN_PCT" && ! "$FR_MAX_UNPROVEN_PCT" =~ ^[0-9]+$ ]]; then
    fr_err "--max-unproven-pct must be a non-negative integer, got '${FR_MAX_UNPROVEN_PCT}'"; return 2
  fi
  if [[ -n "$FR_MAX_ASSERTLESS" && ! "$FR_MAX_ASSERTLESS" =~ ^[0-9]+$ ]]; then
    fr_err "--max-assertless must be a non-negative integer, got '${FR_MAX_ASSERTLESS}'"; return 2
  fi
  if [[ -n "$FR_SLICE" ]]; then
    if [[ ! "$FR_SLICE" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]] \
       || (( 10#${BASH_REMATCH[1]} > 10#${BASH_REMATCH[2]} )); then
      fr_err "--slice must be K/N with 1 <= K <= N, got '${FR_SLICE}'"; return 2
    fi
  fi
  if [[ ! "$FR_TIMEOUT" =~ ^[1-9][0-9]*$ ]]; then
    fr_err "--timeout must be a positive integer (seconds), got '${FR_TIMEOUT}'"; return 2
  fi
  if [[ ! -f "$FR_CONF" ]]; then fr_err "no such targets map: $FR_CONF"; return 2; fi
  if [[ ! -f "$FR_GENERATE" ]]; then fr_err "no generator at $FR_GENERATE"; return 2; fi

  fr_load_targets || return 2
  # Nothing here reads stdin, and every oracle it runs (the baselines, the
  # coverage pass, the controls, each mutant) inherits it: an oracle that
  # reads its stdin waited on the caller's terminal or pipe until its clock
  # stopped it, so the baseline timed out and the target was skipped.
  exec </dev/null
  if (( FR_LIST_TARGETS )); then
    if [[ -n "$FR_SLICE" ]]; then
      for target in "${FR_TARGETS[@]}"; do printf '%s %s\n' "$target" "$FR_SLICE"; done
    else
      printf '%s\n' "${FR_TARGETS[@]}"
    fi
    return 0
  fi

  FR_SCRATCH="$(mktemp -d)" || return 1
  # CONFINED TO THE OWNING PROCESS. fr_run_mutant and fr_run_control are
  # BACKGROUNDED FUNCTIONS, and a backgrounded function that is SIGTERMed runs
  # the parent EXIT trap in the child (measured 2026-08-30: normal exit does
  # not, a `( ) &` subshell does not, `func &` + SIGTERM does). The only TERM
  # those workers receive today is fr_cleanup's own, by which point the scratch
  # is going anyway — so this is not a live bug, it is the guard that keeps it
  # from becoming one the next time something backgrounds a function here.
  FR_OWNER="$BASHPID"
  # INT AND TERM EXIT. A trap that only cleans up RETURNS, and bash goes on with
  # whatever the signal interrupted: measured 2026-11-03, a TERMed run kept
  # dispatching mutants into the scratch its trap had just removed, and ended
  # on whatever failed first (rc=1). It exits 128+signal, having cleaned up
  # once; the EXIT trap is cleared so it does not run fr_cleanup twice.
  trap '[[ "$BASHPID" == "$FR_OWNER" ]] && fr_cleanup' EXIT
  trap '[[ "$BASHPID" == "$FR_OWNER" ]] && { fr_cleanup; trap - EXIT; exit 130; }' INT
  trap '[[ "$BASHPID" == "$FR_OWNER" ]] && { fr_cleanup; trap - EXIT; exit 143; }' TERM
  mkdir -p "$FR_SCRATCH/pg" || return 1
  FR_CACHE="$FR_SCRATCH/pristine"
  FR_WORK="$FR_SCRATCH/work"
  FR_OUT="$FR_SCRATCH/out"
  mkdir -p "$FR_WORK" "$FR_OUT" || return 1

  t_run="$(fr_now_us)"
  falsify_seed_tree "$FR_REPO" "$FR_CACHE" || return 1
  if [[ ! -f "$FR_CACHE/$FR_DRIVER_REL" ]]; then
    fr_err "the seeded tree has no suite driver at $FR_DRIVER_REL — the oracle contract cannot hold"
    return 1
  fi

  # Generate everything up front: the RUN header then carries real totals, and a
  # generator that suddenly matches nothing is reported before an hour of oracle
  # runs rather than after.
  for (( i = 0; i < ${#FR_TARGETS[@]}; i++ )); do
    target="${FR_TARGETS[i]}"
    mutants="$FR_OUT/mutants.$i.tsv"
    if ! FALSIFY_OPERATORS="$(fr_target_ops "$i")" FALSIFY_FUNCTIONS="${FR_FUNCS[i]}" \
         bash "$FR_GENERATE" "$FR_CACHE/$target" > "$mutants"; then
      fr_err "the generator failed on $target"
      return 1
    fi
    n="$(grep -c . "$mutants")"
    if (( n == 0 )); then
      fr_err "$target generated NO mutant — the operators matched nothing, which measures the generator, not the suite"
      return 1
    fi
    if [[ -n "$FR_SLICE" ]]; then
      fr_slice_mutants "$target" "$mutants" "$FR_OUT/slice.$i" || return 1
      n="$(grep -c . "$mutants")"
    fi
    total=$(( total + n ))
  done

  printf 'RUN|repo=%s|conf=%s|jobs=%s|timeout=%s|operators=%s|targets=%s|mutants=%s\n' \
    "$FR_REPO" "$FR_CONF" "$FR_JOBS" "$FR_TIMEOUT" \
    "$( (( FR_DEEP )) && printf 'deep' || printf '%s' "${FALSIFY_OPERATORS-<default>}")" "${#FR_TARGETS[@]}" "$total"
  for (( i = 0; i < ${#FR_TARGETS[@]}; i++ )); do
    printf 'OPERATORS|%s|%s\n' "${FR_TARGETS[i]}" "$(fr_target_ops "$i")"
  done
  if [[ -n "$FR_SLICE" ]]; then
    for (( i = 0; i < ${#FR_TARGETS[@]}; i++ )); do cat "$FR_OUT/slice.$i"; done
  fi

  # Worker trees, seeded in parallel: each is a ~20 MB copy and they are
  # independent, so N of them cost about as long as one.
  FR_FREE_SLOTS=()
  # Each seeding is BACKGROUNDED, so its exit status has to be collected by pid.
  # A bare `wait` discards it, and the only check that survived was "the
  # directory exists" -- which a partial copy always satisfies, so the guard
  # could not fire for the one failure mode that actually happens.
  local -a seed_pids=()
  for (( i = 0; i < FR_JOBS; i++ )); do fr_seed_slot "$i" & seed_pids+=("$!"); done
  local seed_rc=0
  for (( i = 0; i < FR_JOBS; i++ )); do
    if ! wait "${seed_pids[i]}"; then
      fr_err "worker slot $i could not be seeded"
      seed_rc=1
    fi
  done
  (( seed_rc == 0 )) || return 1
  for (( i = 0; i < FR_JOBS; i++ )); do
    if [[ ! -d "$(fr_slot_tree "$i")" ]]; then
      fr_err "worker slot $i could not be seeded"
      return 1
    fi
    FR_FREE_SLOTS+=("$i")
  done

  for (( i = 0; i < ${#FR_TARGETS[@]}; i++ )); do
    target="${FR_TARGETS[i]}"
    oracle="${FR_ORACLES[i]}"
    mutants="$FR_OUT/mutants.$i.tsv"
    FR_KILLED=0; FR_SURVIVED=0; FR_UNPROVEN=0; FR_TIMEOUTS=0; FR_ASSERTLESS=0
    t_target="$(fr_now_us)"

    # ── the pristine baseline ───────────────────────────────────────────────
    # An oracle that is not green on the UNMUTATED tree cannot distinguish
    # anything: every mutant would be reported KILLED. rc=2 is named for what
    # it is, because that is what a misspelled oracle looks like.
    FR_RA_CLOCKS=""; FR_SET_CLOCK=""; FR_RA_ORDER=""; FR_RA_TIMES="$FR_OUT/times.$i"; rm -f "$FR_RA_TIMES"
    # The order known beforehand: "" without --stop-at-kill, for a set of one, and
    # where test-times.conf knows less than half of its tests. Then one after the other.
    local listed="" cover_rc=0
    if [[ "$FR_STOP" == 1 ]]; then listed="$(fr_listed_order "$oracle")"; fi
    if [[ -n "$listed" ]]; then
      fr_baselines_at_once "$i" "$target" "$oracle" "$listed" || cover_rc=1
      _fr_base_result "$FR_OUT/base.first"
    else
      fr_run_baseline "$oracle"
    fi
    FR_RA_TIMES=""
    # Before anything else runs in slot 0, a skipped target's successor included.
    _fr_main_note "$(_fr_slot_clean 0 "$target" "the baseline")"
    if [[ "$FALSIFY_VERDICT" != "SURVIVED" ]]; then
      if (( FALSIFY_RC == 2 )); then
        fr_err "oracle '$oracle' matched NO test (run-all.sh exit 2) — a misspelled oracle name would report every mutant of $target as KILLED. Skipping $target."
      elif fr_scaffold_only "$FALSIFY_SIGNAL"; then
        # A DIFFERENT FINDING FROM A RED ORACLE, and it has to read differently.
        # "not green on the PRISTINE tree" sends a reader to the oracle's code;
        # this one sends them to the machine. Both skip the target, because
        # nothing can be measured through an oracle that cannot start — but a
        # reader who is told the wrong thing looks in the wrong place, and on
        # the run that produced this branch that cost a day.
        fr_err "oracle '$oracle' could not SET ITSELF UP on the PRISTINE tree, $FR_BASELINE_ATTEMPTS attempt(s) running (rc=$FALSIFY_RC, signal=$FALSIFY_SIGNAL) — that is the ENVIRONMENT rather than the oracle, but nothing can be measured through it. Skipping $target."
        if grep -qE '^(FAIL:|SCAFFOLD-FAILED:)' "$FR_OUT/baseline.log" 2>/dev/null; then
          while IFS= read -r bl; do
            fr_warn "  baseline output: $bl"
          done < <(fr_oracle_excerpt "$FR_OUT/baseline.log")
        fi
      else
        fr_err "oracle '$oracle' is not green on the PRISTINE tree (rc=$FALSIFY_RC, signal=$FALSIFY_SIGNAL) — every mutant of $target would be reported KILLED. Skipping $target."
        # WHAT WENT RED, not just that something did. Skipping a target retires
        # all of its mutants from the measured set, so this is the most
        # consequential failure the tier can report and it was also the only one
        # that said nothing. Same extraction the control path uses, so the two
        # cannot drift into disagreeing about what counts as evidence.
        if grep -qE '^(FAIL:|SCAFFOLD-FAILED:)' "$FR_OUT/baseline.log" 2>/dev/null; then
          while IFS= read -r bl; do
            fr_warn "  baseline output: $bl"
          done < <(fr_oracle_excerpt "$FR_OUT/baseline.log")
        else
          fr_warn "  baseline output: (no FAIL: or SCAFFOLD-FAILED: line — the oracle exited non-zero in silence; last line was: $(tail -1 "$FR_OUT/baseline.log" 2>/dev/null))"
        fi
      fi
      sed 's/^/    /' "$FR_OUT/baseline.log" | tail -20 >&2
      # ON STDOUT, beside MUTANT/TARGET/TOTAL, because stderr is where this
      # event already was and stderr is what a summary reader filters out. The
      # count is what leaves the corpus: every mutant of this target, none of
      # which will be attempted.
      # NOT `|| printf 0`: grep -c ALWAYS prints a count and exits 1 when that
      # count is ZERO, so the fallback appends a SECOND zero and this record
      # goes out as `SKIPPED|target|oracle|0\n0|reason` — split across two
      # lines, which the harvester parses as two malformed records. The
      # 2>/dev/null case (no such file) still needs the default, hence :-.
      skipped_n="$(grep -c . "$mutants" 2>/dev/null)"; skipped_n="${skipped_n:-0}"
      # THREE REASONS, NOT TWO. A target retired because the oracle could not
      # START is not the same finding as one retired because the oracle went
      # RED, and the record is the only place a later reader can tell them
      # apart — the stderr that explains it is exactly what a summary reader
      # filters out. A new VALUE in an existing field, never a renamed one: the
      # two that were here keep meaning what they meant.
      printf 'SKIPPED|%s|%s|%s|%s\n' "$target" "$oracle" "$skipped_n" \
        "$( if (( FALSIFY_RC == 2 )); then printf 'no-test-matched'
            elif fr_scaffold_only "$FALSIFY_SIGNAL"; then printf 'baseline-scaffold'
            else printf 'baseline-not-green'; fi )"
      FR_SKIPPED_TARGETS=$(( FR_SKIPPED_TARGETS + 1 ))
      FR_SKIPPED_MUTANTS=$(( FR_SKIPPED_MUTANTS + skipped_n ))
      rc=1
      continue
    fi
    printf 'BASELINE|%s|%s|PASS|%s\n' "$target" "$oracle" "$FALSIFY_MS"
    local slower_ms="$FALSIFY_MS"
    if (( FR_SELECT )); then
      if [[ -n "$listed" ]]; then cat "$FR_OUT/cover.notes"
      else fr_cover_target "$target" "$oracle" || cover_rc=1; fi
      (( ! cover_rc )) || fr_warn "the coverage pass for $target failed; its mutants run the whole oracle set"
    fi
    # Where both baselines have run, a test's clock is by the slower of its two
    # times (fr_test_clocks takes the slowest it is given). A second one that is
    # not green gives none: a test it stopped at the set's clock would get five.
    if [[ -n "$listed" ]]; then
      _fr_base_result "$FR_OUT/base.order"
      if [[ "$FALSIFY_VERDICT" == SURVIVED ]]; then cat "$FR_OUT/times.$i.order" >> "$FR_OUT/times.$i"; fi
      rm -f "$FR_OUT/times.$i.order"
    fi
    if [[ "$FR_STOP" == 1 ]]; then
      printf 'NOTE|test-times|%s|%s\n' "$target" "$(fr_test_slowest "$FR_OUT/times.$i")"
    fi
    # After the coverage pass, whose traced runs are slower than the baseline.
    if (( FR_TEST_CLOCK )); then
      FR_RA_CLOCKS="$(fr_test_clocks "$FR_OUT/times.$i")"
      printf 'NOTE|test-clocks|%s|%s\n' "$target" "$FR_RA_CLOCKS"
    fi
    # --stop-at-kill: quickest first, if that order is green.
    #
    # The baseline above proved the set green in the driver's own order, and
    # nothing about any other: a test that passes only on what an earlier one
    # left would fail first in a new order, in every mutant's run, and each
    # would be recorded KILLED. So the order is tried before it is used: the
    # whole set, on the pristine tree, in a slot seeded afresh, because the
    # first baseline ran in this one and what it left there (a file git ignores
    # is in no debris check) is exactly what such a test passes on. One attempt,
    # under the clocks, timing nothing: an order that is not green for any
    # reason is not used, and the run goes on in the order that was.
    # With an order from test-times.conf that run is over by now, green or not:
    # it went beside the first one, in a tree seeded for it alone.
    if [[ "$FR_STOP" == 1 ]]; then
      local ord seen how="in the driver's usual order, which is already quickest first"
      ord="${listed:-$(fr_test_order "$FR_OUT/times.$i")}"; seen="$(fr_test_seen "$FR_OUT/times.$i")"
      if [[ -z "$ord" ]]; then
        how="in the driver's usual order: the baseline left no times to order its tests by"
      elif [[ -n "$listed" || "$ord" != "$seen" ]]; then   # a second one that ran is never passed over
        if [[ -z "$listed" ]] && ! fr_seed_slot 0; then
          # fr_seed_slot removes the tree before it copies: what is there now
          # is not the repo, and its fingerprint is the slot's reference from
          # here on, as after any re-seed that failed.
          how="in the driver's usual order: slot 0 could not be seeded afresh to try quickest first ($ord)"
          falsify_tree_fingerprint "$(fr_slot_tree 0)" > "$FR_OUT/w0.porcelain" 2>/dev/null
          _fr_main_note "NOTE|reseed-failed|$target|slot 0 could NOT be seeded afresh for the baseline in the run's order; every later mutant in it runs against a tree that is not the repo"
        else
          FR_RA_ORDER="$ord"
          if [[ -n "$listed" ]]; then
            _fr_base_result "$FR_OUT/base.order"
          else
            falsify_run_oracle "$(fr_slot_tree 0)" "$oracle" "$FR_OUT/baseline.order.log" \
              "$(fr_effective_timeout "$oracle")" "baseline.order"
            falsify_verdict "$FALSIFY_RC" "$FR_OUT/baseline.order.log" "$FALSIFY_TIMED_OUT"
          fi
          if [[ "$FALSIFY_VERDICT" == SURVIVED ]]; then
            (( FALSIFY_MS <= slower_ms )) || slower_ms="$FALSIFY_MS"
            how="quickest first: $ord (${listed:+by test-times.conf, }green in that order on a freshly seeded tree, ${FALSIFY_MS}ms; the controls run in it too)"
          else
            FR_RA_ORDER=""
            how="in the driver's usual order: quickest first ($ord) was not green on a freshly seeded tree ($FALSIFY_VERDICT, $FALSIFY_SIGNAL)"
            case "$FALSIFY_SIGNAL" in
              unseeded)  how="in the driver's usual order: there was no tree to try quickest first in ($ord)" ;;
              no-result) how="in the driver's usual order: the run that tried quickest first ($ord) died before it had a result" ;;
            esac
            fr_warn "--stop-at-kill: $target's oracles are not green quickest first ($ord): $FALSIFY_VERDICT, $FALSIFY_SIGNAL. A FAIL: line below is a test that depends on one that ran before it in the usual order; anything else is the machine. The usual order is kept."
            local ol
            while IFS= read -r ol; do fr_warn "  in that order: $ol"; done < <(fr_oracle_excerpt "$FR_OUT/baseline.order.log")
          fi
          rm -f "$FR_OUT/baseline.order.log"*
          [[ -n "$listed" ]] || _fr_main_note "$(_fr_slot_clean 0 "$target" "the baseline in the run's order")"
        fi
      fi
      printf 'NOTE|stop-at-kill|%s|each mutant is run to its first FAIL: line, not to the end of its oracle set, %s; the baseline, the coverage pass and the controls run every test\n' "$target" "$how"
    fi
    rm -f "$FR_OUT/times.$i"
    printf 'NOTE|fixed-part|%s|%sms before the first mutant: %s\n' "$target" "$(fr_ms_since "$t_target")" \
      "$( [[ -n "$listed" ]] && (( FR_JOBS > 1 )) && printf 'the baselines and the coverage pass side by side' || printf 'one after the other' )"

    # ── where the control runs go ───────────────────────────────────────────
    # Evenly through the target's sequence, so they sample the run early, in the
    # middle and late rather than clustering where the machine happens to be
    # quiet. A target with fewer mutants than controls simply gets fewer: the
    # positions are computed from its own count, never from a fixed stride.
    # Same idiom, and here it is arithmetic rather than a record: a `0\n0` makes
    # the (( )) below die with "syntax error in expression" on a target whose
    # mutant list came back empty.
    n_mut="$(grep -c . "$mutants" 2>/dev/null)"; n_mut="${n_mut:-0}"
    set_clock="$(fr_effective_timeout "$oracle")"
    FR_SET_CLOCK="$(fr_set_clock "$oracle" "$slower_ms")"
    if [[ -n "$FR_SET_CLOCK" ]]; then
      printf 'NOTE|set-clock|%s|%ss, not %ss: its slower baseline took %ss here, and a test may take its own clock\n' \
        "$target" "$FR_SET_CLOCK" "$set_clock" "$(( slower_ms / 1000 ))"
      set_clock="$FR_SET_CLOCK"
    fi
    ctl_at=""
    if (( FR_CONTROLS > 0 && n_mut > 0 )); then
      for (( ci = 1; ci <= FR_CONTROLS; ci++ )); do
        ctl_pos=$(( ci * n_mut / (FR_CONTROLS + 1) ))
        (( ctl_pos < 1 )) && ctl_pos=1
        ctl_at="$ctl_at $ctl_pos "
      done
    fi
    ctl_n=0

    # The list is read on descriptor 9 and every worker gets /dev/null for
    # stdin and no descriptor 9. A backgrounded subshell inherits the loop's
    # redirect, so a test that read its stdin (util-linux `script -qec`, which
    # forwards its stdin to a pty) ate the rest of the list: measured
    # 2026-11-19, a slice of project.sh ran 5 of its 250 mutants and exited 0.
    seq=0
    while IFS=$'\t' read -r -u 9 op lineno sha text; do
      [[ -n "$op" ]] || continue
      seq=$(( seq + 1 ))
      while (( ${#FR_FREE_SLOTS[@]} == 0 )); do fr_wait_for_slot; done
      slot="${FR_FREE_SLOTS[0]}"
      FR_FREE_SLOTS=("${FR_FREE_SLOTS[@]:1}")
      res="$FR_OUT/result.$slot.$seq"
      rm -f "$res"
      fr_run_mutant "$slot" "$target" "$oracle" "$seq" "$lineno" "$op" "$sha" "$text" "$res" </dev/null 9<&- &
      FR_PID_SLOT["$!"]="$slot"
      FR_PID_RESULT["$!"]="$res"
      FR_PID_CLOCK["$!"]="$set_clock"

      # A control goes into a slot of its own, right after the mutant at this
      # position, so it competes with the same workers rather than waiting for
      # a gap. The slot's tree is pristine here: fr_run_mutant restores the
      # target file before it returns, and re-seeds if anything else moved.
      if [[ "$ctl_at" == *" $seq "* ]]; then
        ctl_n=$(( ctl_n + 1 ))
        while (( ${#FR_FREE_SLOTS[@]} == 0 )); do fr_wait_for_slot; done
        cslot="${FR_FREE_SLOTS[0]}"
        FR_FREE_SLOTS=("${FR_FREE_SLOTS[@]:1}")
        cres="$FR_OUT/control.$cslot.$ctl_n"
        rm -f "$cres"
        fr_run_control "$cslot" "$target" "$oracle" "$ctl_n" "$cres" </dev/null 9<&- &
        FR_PID_SLOT["$!"]="$cslot"
        FR_PID_RESULT["$!"]="$cres"
      fi
    done 9< "$mutants"
    fr_drain
    # And a list cut short anyway is a failed run, never a smaller green one.
    if (( seq != n_mut )); then
      fr_err "$target: $seq of its $n_mut mutant(s) were dispatched — the list was cut short, so this run measured less than it reports"
      FR_SHORT=$(( FR_SHORT + 1 ))
    fi

    printf 'TARGET|%s|%s|%s|%s|%s|%s|%s|%s\n' "$target" "$oracle" \
      "$(( FR_KILLED + FR_SURVIVED + FR_UNPROVEN ))" "$FR_KILLED" "$FR_SURVIVED" \
      "$FR_UNPROVEN" "$FR_TIMEOUTS" "$(fr_ms_since "$t_target")"
  done

  local done_total pct
  done_total=$(( FR_T_KILLED + FR_T_SURVIVED + FR_T_UNPROVEN ))
  pct=0
  # UNPROVEN counts toward the numerator: it names a place where nothing was
  # observed asserting, which is what a survivor names too. Reporting it inside
  # the kill rate is what made a slow oracle look like a working assertion.
  (( done_total > 0 )) && pct=$(( ( FR_T_SURVIVED + FR_T_UNPROVEN ) * 100 / done_total ))
  printf 'TOTAL|%s|%s|%s|%s|%s|%s|%s|%s\n' \
    "${#FR_TARGETS[@]}" "$done_total" "$FR_T_KILLED" "$FR_T_SURVIVED" "$FR_T_UNPROVEN" \
    "$FR_T_TIMEOUTS" "$pct" "$(fr_ms_since "$t_run")"

  # ── HOW MANY OF THOSE KILLS CAME WITH AN ASSERTION ──────────────────────────
  # Always emitted, even at zero, and on its own line rather than as a tenth
  # TOTAL field: the ratchet, check-ledger.sh and verify-on-host.sh all parse
  # TOTAL positionally, and a number nobody can read is the state this counter
  # exists to end. `run.sh` has recorded which channel produced every kill since
  # the tier was written and nothing consumed it, which is how three separate
  # false-kill mechanisms each had to be found by hand, on one mutant, by
  # somebody looking closely (F35, F30, F43).
  #
  # Zero is the honest reading today, in both repos: all 262 kills are
  # `exit+failline`. That is precisely when to start reporting it — the number
  # can only go up from here, and the state with nothing left to look at is the
  # state in which nobody looks.
  printf 'ASSERTLESS|%s|%s\n' "$FR_T_ASSERTLESS" "$FR_T_KILLED"
  if (( FR_SELECT )); then
    printf 'NOTE|selection-total|-|%s mutant(s) missed by their subset and killed by the rest of the set; %s re-run (a subset that neither killed with an assertion nor survived: the rest of the set after a timeout, the whole set otherwise)\n' \
      "$FR_SEL_MISS" "$FR_SEL_RERUN"
  fi

  # ── HOW MUCH OF THE CORPUS WAS NEVER ATTEMPTED ──────────────────────────────
  # Always emitted, even at zero, and on its own line for the same reason
  # ASSERTLESS is: TOTAL is parsed POSITIONALLY by check-ledger.sh,
  # verify-on-host.sh and this repo's own tests, so it does not grow a tenth
  # field. And zero is exactly when to start printing it — the number can only
  # go up, and the state with nothing to look at is the state in which nobody
  # looks.
  #
  # TOTAL's first field is the targets fr_load_targets ACCEPTED and its second
  # is the verdicts PRODUCED. On macOS at --jobs 32 --timeout 5 that read
  # `TOTAL|9|106|…` for a run in which four targets and 158 mutants were never
  # attempted at all, and no line said so (backlog F54). This one does.
  printf 'UNATTEMPTED|%s|%s|%s\n' "$FR_SKIPPED_TARGETS" "$FR_SKIPPED_MUTANTS" "$total"

  # ── WAS THE ORACLE GREEN UNDER THIS RUN'S OWN LOAD ──────────────────────────
  # Always emitted, at zero-failed like ASSERTLESS and UNATTEMPTED. A run with
  # no controls says so with a zero in the first field, which is a different
  # statement from "controls ran and passed" and must not read the same.
  printf 'CONTROLS|%s|%s\n' "$(( FR_CONTROLS_OK + FR_CONTROLS_FAILED ))" "$FR_CONTROLS_FAILED"
  # Reported whether or not anything failed: a rising retry count is how a host
  # says it is becoming unable to measure this tier, and that warning has to
  # arrive BEFORE the run it finally voids.
  if (( FR_CONTROLS_RETRIED > 0 )); then
    fr_warn "$FR_CONTROLS_RETRIED of $(( FR_CONTROLS_OK + FR_CONTROLS_FAILED )) control run(s) needed a RETRY: the pristine oracle was unmeasurable on the first attempt (timeout, SCAFFOLD-FAILED or a signal) and the retry decided it. A few mean a loaded host; many mean this machine can no longer measure the tier, and kills recorded here are worth less than the count suggests."
  fi
  if (( FR_CONTROLS_FAILED > 0 )); then
    fr_err "$FR_CONTROLS_FAILED of $(( FR_CONTROLS_OK + FR_CONTROLS_FAILED )) control run(s) FAILED: the PRISTINE oracle went red under this run's own load, so a mutant scored KILLED here may have been killed by the machine rather than by the damage. Re-run with fewer --jobs before trusting the kill count."
    rc=1
  fi

  if (( FR_SHORT > 0 )); then rc=1; fi

  if (( FR_BROKEN > 0 )); then
    fr_err "$FR_BROKEN mutant(s) produced no verdict — they are NOT counted as kills"
    rc=1
  fi

  if (( FR_RESEED_FAILED > 0 )); then
    fr_err "$FR_RESEED_FAILED slot re-seed(s) FAILED: mutants scored after one of them ran against a tree that is not this repo, so their verdicts — kills and survivors alike — cannot be trusted."
    rc=1
  fi
  # ── HOW MUCH THIS RUN ACTUALLY MEASURED ──────────────────────────────────────
  # An UNPROVEN mutant is not owed a ledger entry — deliberately, because the
  # timeout that produced it is a property of the MACHINE and a ratchet that
  # cannot be satisfied everywhere at once is not a ratchet (backlog F27). The
  # cost of that exemption is that an UNBOUNDED number of mutants can drop out
  # of the measured set with nothing failing: a run reporting 210 killed where
  # the reference reports 223 scores exactly as green.
  #
  # So the fraction is bounded HERE, where the run's own trustworthiness is
  # already judged, and only when a caller asks for it. Opt-in, because a
  # developer host legitimately times out and failing there would be the same
  # everywhere-at-once mistake; the REFERENCE environment (CI) is what passes
  # a value.
  if [[ -n "$FR_MAX_UNPROVEN_PCT" ]] && (( done_total > 0 )); then
    local unp_pct=$(( FR_T_UNPROVEN * 100 / done_total ))
    if (( unp_pct > FR_MAX_UNPROVEN_PCT )); then
      fr_err "$FR_T_UNPROVEN of $done_total mutant(s) (${unp_pct}%) produced no verdict, over the --max-unproven-pct ${FR_MAX_UNPROVEN_PCT} budget — this run measured materially less than it appears to. Check --jobs against the CPU quota (try --jobs auto) and --timeout before trusting the kill count"
      rc=1
    fi
  fi
  # Bounded only when a caller asks, exactly like --max-unproven-pct above and
  # for the mirror of its reason. An assertless kill is a property of the
  # ORACLE'S CODE, not of the machine — a timeout, a signal death and a
  # collapsed scaffold are all UNPROVEN before they ever reach this counter —
  # so unlike the unproven fraction it IS satisfiable everywhere at once, and
  # CI passes 0.
  #
  # MEASURED, not merely argued (backlog F51). The claim was challenged when this
  # counter read 2 on one macOS run and 0 on every other, which is the shape of a
  # machine-dependent number. `--jobs 32 --timeout 5` in the dev container — four
  # workers per CPU against a five-second clock — induced 58 timeouts across the
  # 264-mutant corpus, 29 of them UNPROVEN and 29 killed `timeout+failline`, and
  # left this counter at ZERO. Machine pressure landed in the timeout channel
  # exactly as the argument above says it must. The one non-zero reading came
  # from a run riddled with F50's forged timeout flags, where a stale watchdog
  # was truncating OTHER workers' oracles mid-run — an oracle cut short exits
  # non-zero having printed no FAIL: line, which is precisely an assertless kill.
  # It has read 0 on both platforms since that was fixed.
  #
  # It stays opt-in anyway: a test whose contract genuinely IS its
  # exit status would be a legitimate non-zero here, and discovering that on
  # somebody's laptop mid-task is not how it should be raised. The fix for a
  # real one is to make the oracle print the FAIL: line it owes; raising this
  # bound is the deliberate alternative, not the quiet one.
  if [[ -n "$FR_MAX_ASSERTLESS" ]] && (( FR_T_ASSERTLESS > FR_MAX_ASSERTLESS )); then
    fr_err "$FR_T_ASSERTLESS of $FR_T_KILLED kill(s) arrived with NO ASSERTION ATTACHED, over the --max-assertless ${FR_MAX_ASSERTLESS} budget — each one is an oracle that exited non-zero without printing a FAIL: line, so the mutation was not observed being noticed. Grep this run for 'KILLED WITH NO ASSERTION ATTACHED' for the list"
    rc=1
  fi
  return "$rc"
}

# BY BEHAVIOUR, NOT BY STRING (#218): `return` succeeds outside a function only
# in a sourced file, so this cannot be fooled by an absolute-path invocation.
if ! (return 0 2>/dev/null); then
  set -uo pipefail
  falsify_main "$@"
  exit $?
fi
