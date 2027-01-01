#!/usr/bin/env bash
# Hermetic unit test for tests/integration/run.sh — the SELECTION and ACCOUNTING
# logic, with no Docker daemon and no real cases.
#
# What it pins, and why it is the most important test in the suite:
#   Selection and skipping are different things, and conflating them reopens the
#   hole the integration suite exists to close. --tags/--exclude decide what is
#   SELECTED (a deliberate, visible choice recorded in the workflow). A SKIP is a
#   case that WAS selected and then could not run. --require makes a skip inside
#   the selected set fatal. If those two ever collapse into one number, "we chose
#   not to check this" starts reading as "this passed" — which is exactly the
#   false confidence that let a dead capture daemon look green for months.
#
# Hermetic: synthetic cases in a temp dir via IT_CASES_DIR, capabilities forced
# via IT_FORCE_CAPS, fake docker on PATH so nothing can reach a real daemon:
# the checks that execute run.sh put a fake of their own first, and a stand-in
# for a missing daemon and network sits behind them all, answering whatever a
# check that only sources it does not fake itself (below).
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN="$REPO_DIR/tests/integration/run.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1"$'\n'"       expected: $2"$'\n'"       got:      $3"; fi; }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Removed only by this process: the it_timeout check below runs in the
# background (tests/test-exit-trap-ownership.sh).
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT

# ── Nothing here reaches the host's docker, network or home (TST-70) ──────────
# The checks that source run.sh ask its capability probes unforced, and a
# sourced run.sh that misses its IT_SOURCE_ONLY return (a falsify mutant) goes
# on into a whole run. Both reached the host's docker before: a probe network,
# a NET_ADMIN probe container from an ai-sandbox-it image if one was there, a
# pull of the DNS image from Docker Hub, and under such a mutant a real
# build.sh, which wrote the image's project into ~/.ai-containers. So a docker
# that is no daemon and a curl that reaches nothing sit first on PATH, behind
# any fake a check puts in front of them, HOME is a directory of this test's
# (IT_SCRATCH defaults below it), and the default cases directory is empty, so
# a whole run ends before it builds anything. Each call they get is recorded;
# the last check below says what may reach them. A developer's own IT_*
# settings are not this test's either, and one goes around PATH:
# IT_REAL_DOCKER names the docker the launcher probe runs directly. Every
# check sets what it needs.
while IFS= read -r _var; do unset "$_var"; done < <(compgen -e | grep '^IT_')
GUARD_BIN="$TMP/bin-guard"; mkdir -p "$GUARD_BIN" "$TMP/home" "$TMP/no-cases"
GUARD_LOG="$TMP/guard-calls.log"; : > "$GUARD_LOG"
for _tool in docker curl; do
  _rc=1; [[ "$_tool" == curl ]] && _rc=7
  cat > "$GUARD_BIN/$_tool" <<GUARD_STUB_EOF
#!/bin/sh
printf '%s %s\n' $_tool "\$*" >> "$GUARD_LOG"
exit $_rc
GUARD_STUB_EOF
  chmod +x "$GUARD_BIN/$_tool"
done
export PATH="$GUARD_BIN:$PATH" HOME="$TMP/home" IT_CASES_DIR="$TMP/no-cases"

# tests/integration/run.sh's own path is not layout-sensitive (tests/ sits at
# the same place in both layouts; only sandbox.sh et al. move into base/ in
# the mgd-ai-containers fork), so RUN already resolves it correctly above.
# RUNNER is just that same value under the name the callfn.sh helper below
# (and the brief this file implements) uses.
RUNNER="$RUN"

# run.sh is a script, not a library. Sourcing it with IT_SOURCE_ONLY=1 stops it
# before the selection/execution phase so its pure functions can be unit-tested.
# Without this the only way to test variant resolution would be a full run,
# which needs a Docker daemon this suite does not have.
# Same IT_SOURCE_ONLY cut is explained from the other two sides, in
# tests/integration/run.sh: `# IT_SOURCE_ONLY (see the early return` and at
# tests/integration/run.sh: `# Sourced by tests/test-integration-runner.sh` — an
# edit to any of the three should check the other two have not drifted.
cat > "$TMP/callfn.sh" <<EOF
#!/usr/bin/env bash
export IT_SOURCE_ONLY=1
export IT_IMAGE="\${IT_IMAGE:-ai-sandbox-it}"
source "$RUNNER"
"\$@"
EOF
chmod +x "$TMP/callfn.sh"

# ── it_timeout's pure-bash fallback (its result is checked further down) ──────
# run.sh falls back to a bash loop where neither `timeout` nor `gtimeout` is on
# PATH, as on a Mac without Homebrew's coreutils. Here run.sh is sourced with a
# PATH that holds neither. The check runs in the background because it waits
# out a 1 s deadline. It starts before anything else because a run.sh that took
# the fallback everywhere spends a second on every case it runs, and the checks
# below then took long enough to reach the falsify tier's clock before any of
# them printed a FAIL line.
NOTO_BIN="$TMP/bin-no-timeout"; mkdir -p "$NOTO_BIN"
for _tool in bash dirname date sleep; do
  _tool_path="$(command -v "$_tool")" && ln -s "$_tool_path" "$NOTO_BIN/$_tool"
done
cat > "$TMP/noto-driver.sh" <<EOF
export IT_SOURCE_ONLY=1
source "$RUNNER"
it_timeout 1 sleep 6;                   printf 'deadline rc=%s\n' "\$?"
it_timeout 5 bash -c 'sleep 1; exit 3'; printf 'in-time rc=%s\n' "\$?"
EOF
PATH="$NOTO_BIN" bash "$TMP/noto-driver.sh" > "$TMP/noto.out" 2>&1 &
NOTO_PID=$!

bash -n "$RUN" && pass "run.sh bash -n" || fail "run.sh bash -n"

# ── A fake docker that fails loudly if anything actually calls it ───────────────
FAKE_BIN="$TMP/bin"; mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/docker" <<'FAKE'
#!/usr/bin/env bash
# Only the calls the runner legitimately makes with --reuse-image are allowed.
# sweep() also calls `docker ps -aq --filter …`, `docker network ls -q --filter
# …`, `docker rm -f`, and `docker rmi`; detect_caps calls `docker info` — all of
# these must return quietly so a hermetic run never reaches for a real daemon.
case "$1 ${2:-}" in
  "network create"|"network rm"|"network inspect") echo "it-net-fake"; exit 0 ;;
  "container prune"|"volume prune"|"network prune") exit 0 ;;
  "image inspect") exit 0 ;;
  "ps -aq") exit 0 ;;          # empty list: sweep's while-read loop never fires
  "network ls") exit 0 ;;      # same, for the network-cleanup loop
  "rm -f") exit 0 ;;
  # it_reclaim_scratch's chown container. Recorded rather than merely tolerated:
  # the reclaim's whole contract is WHICH image it runs and WHETHER it runs at
  # all, and neither is observable from the runner's stdout. $FAKE_DOCKER_LOG is
  # unset for every other caller, so this costs them nothing.
  # NOT NARROWED TO THE RECLAIM, AND THAT WAS TRIED. A review suggested
  # `run *--entrypoint chown*` so an unexpected container start would reach the
  # loud `*)` arm. It cannot work here: this case matches on `"$1 ${2:-}"`, TWO
  # WORDS, so no pattern naming a later flag can ever match — and the runner
  # legitimately starts other containers through this fake (probe_launcher runs
  # `docker run -it …`), which the narrow arm sent to `exit 99`. Measured: three
  # reclaim assertions red. Every run is logged instead, and $FAKE_DOCKER_LOG is
  # unset for callers that do not care.
  run\ *) printf '%s\n' "$*" >> "${FAKE_DOCKER_LOG:-/dev/null}"; exit 0 ;;
  rmi\ *) exit 0 ;;            # $2 is the image tag, not a fixed verb — glob it
  # "docker info" alone leaves a trailing space in $2. Silent unless a test
  # sets $FAKE_SECURITY_OPTIONS, which `info --format '{{json .SecurityOptions}}'`
  # then answers (the SELinux block near the end).
  info*) [[ -n "${FAKE_SECURITY_OPTIONS:-}" ]] && printf '%s\n' "$FAKE_SECURITY_OPTIONS"; exit 0 ;;
  *) echo "fake docker: unexpected call: $*" >&2; exit 99 ;;
esac
FAKE
chmod +x "$FAKE_BIN/docker"

# ── Synthetic corpus ────────────────────────────────────────────────────────────
CASES="$TMP/cases"; mkdir -p "$CASES"
mkcase() {  # $1=name $2=tags $3=requires $4=body
  cat > "$CASES/$1.sh" <<EOF
#!/usr/bin/env bash
# summary:  synthetic $1
# tags:     $2
# requires: $3
$4
EOF
}
mkcase 010-alpha  "security fast"        "docker"          'echo "PASS: alpha"; exit 0'
mkcase 020-beta   "network-mode fast"    "docker"          'echo "PASS: beta"; exit 0'
mkcase 030-gamma  "security fast"        "docker netadmin" 'echo "PASS: gamma"; exit 0'
mkcase 040-delta  "network-mode slow"    "docker"          'echo "PASS: delta"; exit 0'
mkcase 050-eps    "security needs-dns"   "docker dns"      'echo "PASS: eps"; exit 0'
mkcase 060-zeta   "security fast"        "docker"          'echo "FAIL: zeta"; exit 1'
mkcase 070-eta    "security fast"        "docker"          'exit 0'            # asserts nothing
mkcase 080-theta  "security fast"        "docker"          'echo "SKIP: no fixture"; exit 77'

run_it() {  # args… → combined output; exit code appended as a marker line
  local out rc
  out="$(PATH="$FAKE_BIN:$PATH" IT_CASES_DIR="$CASES" IT_SCRATCH="$TMP/scratch" \
        bash "$RUN" --reuse-image --image fake-img "$@" 2>&1)"
  rc=$?
  printf '%s\nRC=%s\n' "$out" "$rc"
}

has() { grep -qE "$2" <<<"$1"; }
rc_of() { printf '%s' "$1" | sed -n 's/^RC=//p' | tail -1; }

# ── --list needs no capabilities and no daemon ─────────────────────────────────
out="$(IT_CASES_DIR="$CASES" bash "$RUN" --list 2>&1; printf '\nRC=%s\n' "$?")"
has "$out" '010-alpha' && pass "--list shows a case" || fail "--list shows a case"
has "$out" 'security fast' && pass "--list shows tags" || fail "--list shows tags"
check "--list exits 0" "0" "$(rc_of "$out")"
out="$(run_it --help)"
has "$out" '^Usage: tests/integration/run.sh' && pass "--help prints the usage" || fail "--help prints the usage -- got: $out"
check "--help exits 0" "0" "$(rc_of "$out")"

# ── Tag selection ──────────────────────────────────────────────────────────────
out="$(IT_FORCE_CAPS="docker netadmin dns" run_it --tags fast)"
has "$out" 'selected 6 of 8' \
  && pass "--tags fast selects exactly the 6 fast cases" \
  || fail "--tags fast selects exactly the 6 fast cases -- got: $(printf '%s' "$out" | grep selected)"

out="$(IT_FORCE_CAPS="docker netadmin dns" run_it --tags security --exclude needs-dns)"
has "$out" 'selected 5 of 8' \
  && pass "--exclude removes needs-dns from a security selection" \
  || fail "--exclude removes needs-dns from a security selection -- got: $(printf '%s' "$out" | grep selected)"

# ── Selection and skipping are reported SEPARATELY ─────────────────────────────
out="$(IT_FORCE_CAPS="docker" run_it --tags security)"
has "$out" 'selected 6 of 8' \
  && pass "unmet requirements do not change the SELECTED count" \
  || fail "unmet requirements do not change the SELECTED count"
has "$out" 'skipped 3' \
  && pass "skips are counted separately from selection" \
  || fail "skips are counted separately from selection -- got: $(printf '%s' "$out" | grep skipped)"

# ── Every skip prints its unmet requirement ────────────────────────────────────
has "$out" '030-gamma.*SKIP.*netadmin' \
  && pass "a skip names the unmet requirement" \
  || fail "a skip names the unmet requirement"
has "$out" '080-theta.*SKIP.*no fixture' \
  && pass "a case-declared skip (exit 77) reports its own reason" \
  || fail "a case-declared skip (exit 77) reports its own reason"

# ── --require turns a skip inside the selected set into a failure ──────────────
# The DISCRIMINATING form. An earlier version ran `--tags security --require
# security` and asserted rc != 0 — but 060-zeta and 070-eta fail unconditionally
# in that selection, so the run was red whether --require worked or not. The
# assertion would have passed against a --require that did nothing at all.
#
# Select a set where the ONLY possible cause of failure is --require: 030-gamma
# skips (needs netadmin, which IT_FORCE_CAPS withholds) and nothing else in the
# selection can fail. Then run it twice, with and without the flag, and require
# the exit codes to DIFFER. That is the only shape that isolates the flag.
# Narrow to just the skipping case plus a passing one, so nothing else is red.
mkcase 036-skips  "reqtest" "docker netadmin" 'echo "PASS: never runs"; exit 0'
mkcase 037-passes "reqtest" "docker"          'echo "PASS: runs fine"; exit 0'
no_flag="$(IT_FORCE_CAPS="docker" run_it --tags reqtest)"
with_flag="$(IT_FORCE_CAPS="docker" run_it --tags reqtest --require reqtest)"

[[ "$(rc_of "$no_flag")" == "0" ]] \
  && pass "without --require, a skipped case does not fail the run" \
  || fail "without --require, a skipped case does not fail the run (rc=$(rc_of "$no_flag"))"
[[ "$(rc_of "$with_flag")" != "0" ]] \
  && pass "with --require, the SAME skip fails the run (isolates the flag)" \
  || fail "with --require, the SAME skip fails the run (rc=$(rc_of "$with_flag"))"
rm -f "$CASES/036-skips.sh" "$CASES/037-passes.sh"

out="$(IT_FORCE_CAPS="docker" run_it --tags security --require security)"
has "$out" 'required tag .security.' \
  && pass "--require failure names the tag and the skipped cases" \
  || fail "--require failure names the tag and the skipped cases"

# ── ...but --require only applies INSIDE the selected set ──────────────────────
# 050-eps (needs-dns) is deliberately EXCLUDED, not skipped, so it must never even
# be considered by --require: a deliberate selection is not a silent hole. This
# does NOT assert the run's overall exit code: 060-zeta/070-eta fail independently
# of --require by construction (see "Failure accounting" below), and 080-theta
# correctly still trips --require security on its own account (a genuine
# self-declared skip inside the selected set — exactly what --require exists to
# catch). rc==0 is therefore unreachable here regardless of the exclude/skip
# distinction, so checking it would test the wrong thing. What must never happen
# is 050-eps showing up anywhere in the accounting once --exclude removed it.
out="$(IT_FORCE_CAPS="docker netadmin" run_it --tags security --exclude needs-dns --require security)"
has "$out" '050-eps' \
  && fail "--require must not reference 050-eps once --exclude removed it -- got: $out" \
  || pass "--require ignores cases removed by --exclude (selection != skip)"

# ── Failure accounting ─────────────────────────────────────────────────────────
out="$(IT_FORCE_CAPS="docker netadmin dns" run_it --tags fast)"
has "$out" '060-zeta.*FAIL' && pass "a failing case is reported FAIL" || fail "a failing case is reported FAIL"
[[ "$(rc_of "$out")" != "0" ]] && pass "a failing case fails the run" || fail "a failing case fails the run"
has "$out" '^failing: .*060-zeta' \
  && pass "the summary names the failing cases" \
  || fail "the summary names the failing cases -- got: $out"
has "$out" '^skipped: .*080-theta' \
  && pass "the summary names the skipped cases" \
  || fail "the summary names the skipped cases -- got: $out"

# ── The asserted-nothing guard, carried over from tests/run-all.sh ─────────────
has "$out" '070-eta.*FAIL.*asserted nothing' \
  && pass "exit 0 with no PASS line is FAIL, not a silent pass" \
  || fail "exit 0 with no PASS line is FAIL, not a silent pass"

# ── A case that prints FAIL: but never reaches it_finish is not a pass ────────
# The sibling of the asserted-nothing guard above, and the fix for a real gap:
# a case's normal exit path is lib.sh's it_finish, which `exit`s "$it_fails".
# A case that calls fail() (so a real FAIL: line lands in the log) but then
# hits an early return, a forgotten trailing call, or any other path that
# skips it_finish falls through to whatever its last command happened to
# return — here, an explicit `exit 0` standing in for that mistake. Before
# this guard, rc==0 with n_ok>0 was reported PASS regardless of any FAIL:
# lines also present, exactly the shape of tests/test-integration-lib.sh's
# pass()/fail() collision with this same lib.sh (see that file's header
# comment): the log holds real, load-bearing evidence of failure and the
# summary says PASS anyway.
mkcase 071-forgot-finish "forgotfinish" "docker" \
  'echo "PASS: something real happened first"; echo "FAIL: a real assertion failed here"; exit 0'
out="$(IT_FORCE_CAPS="docker" run_it --tags forgotfinish)"
has "$out" '071-forgot-finish.*FAIL.*printed 1 FAIL.*never reached it_finish' \
  && pass "a case with a FAIL line but rc=0 is reported FAIL, not PASS" \
  || fail "a case with a FAIL line but rc=0 is reported FAIL, not PASS -- got: $out"
[[ "$(rc_of "$out")" != "0" ]] \
  && pass "that same case fails the run's own exit code" \
  || fail "that same case fails the run's own exit code (rc=$(rc_of "$out"))"
rm -f "$CASES/071-forgot-finish.sh"

# ── it_timeout's pure-bash fallback (started at the top) ──────────────────────
wait "$NOTO_PID"
check "without timeout or gtimeout, it_timeout stops a command at its deadline with 124" \
  "deadline rc=124" "$(grep '^deadline' "$TMP/noto.out")"
check "without timeout or gtimeout, it_timeout returns the status of a command that ends in time" \
  "in-time rc=3" "$(grep '^in-time' "$TMP/noto.out")"

# ── Timeout is enforced per case, not per run ─────────────────────────────────
mkcase 090-hang "fast" "docker" 'echo "PASS: started"; sleep 60'
out="$(IT_FORCE_CAPS="docker" run_it --tags fast --timeout 2)"
has "$out" '090-hang.*FAIL.*timed out' \
  && pass "a hanging case is killed and reported as timed out" \
  || fail "a hanging case is killed and reported as timed out"
rm -f "$CASES/090-hang.sh"

# ── A case's own `# timeout:` header overrides the run's --timeout/default ────
# Added for the packages tier: 700/710/720 budget an agent-tier install (four
# npm global installs, a uv tool install, a vale download) at up to 30
# minutes, which the corpus-wide 300s default was never sized for, and
# nightly.yml runs with no --timeout flag at all — the only CI path these
# cases take. Three scenarios, matching the three ways this can go wrong:
# the header is ignored, the fallback silently reapplies 300 instead of
# genuinely inheriting $timeout_secs, or a malformed value is swallowed
# instead of failing loudly.
#
# Header PRESENT: a short per-case budget must be honoured even when the
# run's own --timeout is much larger — proves the header, not just $timeout_secs,
# reached it_timeout. Checking the reported NUMBER (not just "timed out") is
# what makes this discriminating: a run.sh that read the header but still
# reported $timeout_secs in the failure line would pass a weaker assertion.
cat > "$CASES/096-timeout-header.sh" <<'EOF'
#!/usr/bin/env bash
# tags: timeoutheader
# requires: docker
# timeout: 2
echo "PASS: started"
sleep 30
EOF
out="$(IT_FORCE_CAPS="docker" run_it --tags timeoutheader --timeout 300)"
has "$out" '096-timeout-header.*FAIL.*timed out after 2s' \
  && pass "a case's own timeout: header overrides a larger --timeout default" \
  || fail "a case's own timeout: header overrides a larger --timeout default -- got: $out"
rm -f "$CASES/096-timeout-header.sh"

# Header ABSENT: falls back to the run's own $timeout_secs (--timeout, or its
# 300s default) — asserted against a DELIBERATELY non-default value (3, not
# 300) so this cannot pass by coincidence against the hardcoded default.
cat > "$CASES/097-timeout-default.sh" <<'EOF'
#!/usr/bin/env bash
# tags: timeoutdefault
# requires: docker
echo "PASS: started"
sleep 30
EOF
out="$(IT_FORCE_CAPS="docker" run_it --tags timeoutdefault --timeout 3)"
has "$out" '097-timeout-default.*FAIL.*timed out after 3s' \
  && pass "a case with no timeout: header falls back to the run's own --timeout/default" \
  || fail "a case with no timeout: header falls back to the run's own --timeout/default -- got: $out"
rm -f "$CASES/097-timeout-default.sh"

# Header MALFORMED: a loud, run-aborting error — never a silent revert to 300.
# A silent fallback here is exactly the failure this key exists to prevent
# from recurring under a different name: a case author who mistypes the
# value would otherwise get 300s back with no signal at all, the same gap
# that let 700/710/720 go unbudgeted in the first place.
cat > "$CASES/098-timeout-bad.sh" <<'EOF'
#!/usr/bin/env bash
# tags: timeoutbad
# requires: docker
# timeout: notanumber
echo "PASS: should never run"
exit 0
EOF
out="$(IT_FORCE_CAPS="docker" run_it --tags timeoutbad)"
rc="$(rc_of "$out")"
[[ "$rc" -ne 0 ]] \
  && pass "a non-numeric timeout: header fails the run loudly" \
  || fail "a non-numeric timeout: header fails the run loudly (rc=$rc)"
has "$out" '098-timeout-bad' \
  && pass "the error names the offending case" \
  || fail "the error names the offending case -- got: $out"
rm -f "$CASES/098-timeout-bad.sh"

# ── A failing case's own FAIL: line survives a long diagnostics tail ──────────
# Pins the fix in cf0a870: run.sh's failed-case dump used to pipe the whole
# case log through a bare `tail -40`. lib.sh's it_diagnose appends the
# case's diagnostics AFTER its own PASS:/FAIL: lines, and that tail alone
# commonly exceeds 40 lines, so the plain `tail -40` kept only the
# diagnostics and silently dropped the line that said why the case failed.
# The 60 filler lines below are the whole point of this test: with only a
# handful of trailing lines, a reverted fix would still happen to pass this
# assertion (the FAIL: line would still fall inside a 40-line tail) and the
# test would be decorative. 60 lines guarantees the marker falls OUTSIDE a
# raw last-40-lines window, so this test can only pass if the fix's
# "print PASS:/FAIL:/SKIP: lines first, unconditionally" behaviour is
# actually there.
mkcase 100-loud-fail "fast" "docker" \
  'echo "FAIL: distinctive-marker-loud-fail"; for i in $(seq 1 60); do echo "noise line $i"; done; exit 1'
out="$(IT_FORCE_CAPS="docker" run_it --tags fast)"
has "$out" 'FAIL: distinctive-marker-loud-fail' \
  && pass "a failing case's FAIL line survives 60 lines of trailing output" \
  || fail "a failing case's FAIL line survives 60 lines of trailing output"
rm -f "$CASES/100-loud-fail.sh"

# ── A failing case's CONTAINER LOGS survive the diagnostics tail too ──────────
# Task 14a (Finding 3): the case above pins that the assertion lines survive —
# they are printed unconditionally, ahead of any tail. This one pins the
# SEPARATE fix one layer down, inside the diagnostics tail itself. A real
# failing case's log is: its own PASS:/FAIL: lines, then (if it called
# it_diagnose, directly or via lib.sh's EXIT trap) "── DIAGNOSTICS … ──"
# followed by "── docker logs (last 60) ──" FIRST and iptables -S/ipset/
# capture-dir output AFTER it — and that trailing material routinely exceeds
# 40 lines on its own. A plain `tail -40` therefore kept only the LATER
# sections and silently dropped the container logs — the actual record of
# what the entrypoint/reconcile/agent did, and (per the task's real CI
# failure) the one part a human needed to diagnose the bug. This synthetic
# case reproduces that exact shape: one container-log line, then 60 lines of
# iptables-style noise AFTER it — enough to push the container-log line
# outside a raw last-40-lines window with margin, the same 60-line sizing
# 100-loud-fail already established above for the identical reason. This can
# only pass if run.sh extracts and prints the "docker logs" section
# separately and unconditionally, not by luck of the tail's position.
mkcase 101-diag-container-logs "fast" "docker" \
  'echo "FAIL: distinctive-marker-diag-fail";
   printf "%s\n" "── DIAGNOSTICS fake-cid-101 ──";
   printf "%s\n" "   ── docker logs (last 60) ──";
   printf "%s\n" "     distinctive-container-log-line-101";
   printf "%s\n" "   ── iptables -S OUTPUT ──";
   for i in $(seq 1 60); do printf "     iptables-noise-line-%s\n" "$i"; done;
   exit 1'
out="$(IT_FORCE_CAPS="docker" run_it --tags fast)"
has "$out" 'distinctive-container-log-line-101' \
  && pass "a failing case's container-log line survives the diagnostics tail" \
  || fail "a failing case's container-log line survives the diagnostics tail"
# The line above also reaches the report as failure context (it is indented
# and follows the FAIL line), so it alone does not show the block was printed.
clog_hdr='── container logs (from it_diagnose'
check "the container-logs block is printed once, for the one failing case that has container logs" \
  "1" "$(grep -cF -- "$clog_hdr" <<<"$out")"
clog_block="$(grep -A1 -F -- "$clog_hdr" <<<"$out")"
has "$clog_block" 'distinctive-container-log-line-101' \
  && pass "the container-logs block holds that case's container logs" \
  || fail "the container-logs block holds that case's container logs -- got: $clog_block"
rm -f "$CASES/101-diag-container-logs.sh"

# ── $IT_SCRATCH survives a run with failures, is removed after a clean one ────
# Pins the other half of cf0a870: sweep() (run.sh's own EXIT trap) used to
# unconditionally `rm -rf $IT_SCRATCH` unless --keep was passed. CI's
# "Collect diagnostics" step copies $IT_SCRATCH into an uploaded artifact,
# but that step runs AFTER run.sh has already exited and sweep() has already
# deleted it — a red run shipped an empty diagnostics artifact. Both
# directions matter: keeping scratch forever (even on a clean run) would
# just leak disk on every green run.
#
# Deliberately NOT using run_it()'s shared $TMP/scratch here — that path is
# reused by every call above, so whether it "survives" or "is removed" at
# this point in the file would depend on which earlier call last touched
# it, not on THIS invocation's own outcome. Each scenario below gets its own
# scratch dir so the assertion is unambiguous.
SCRATCH_HAD_FAILURE="$TMP/scratch-had-failure"
SCRATCH_ALL_CLEAN="$TMP/scratch-all-clean"

# --tags fast always includes 060-zeta, a permanent fixture that fails by
# construction, so this run has n_fail > 0 without needing a dedicated case.
PATH="$FAKE_BIN:$PATH" IT_CASES_DIR="$CASES" IT_SCRATCH="$SCRATCH_HAD_FAILURE" \
  bash "$RUN" --reuse-image --image fake-img --tags fast >/dev/null 2>&1
[[ -d "$SCRATCH_HAD_FAILURE" ]] \
  && pass "\$IT_SCRATCH survives a run that had a failing case" \
  || fail "\$IT_SCRATCH survives a run that had a failing case"

# --tags network-mode selects only 020-beta and 040-delta — the only two
# cases carrying that tag — both of which genuinely pass, so this run has
# n_fail == 0 without needing a dedicated case.
PATH="$FAKE_BIN:$PATH" IT_CASES_DIR="$CASES" IT_SCRATCH="$SCRATCH_ALL_CLEAN" \
  bash "$RUN" --reuse-image --image fake-img --tags network-mode >/dev/null 2>&1
[[ ! -d "$SCRATCH_ALL_CLEAN" ]] \
  && pass "\$IT_SCRATCH is removed after a run with no failures" \
  || fail "\$IT_SCRATCH is removed after a run with no failures"

# ── A forced capability set is never silent ───────────────────────────────────
out="$(IT_FORCE_CAPS="docker" run_it --list-caps)"
has "$out" 'FORCED' \
  && pass "IT_FORCE_CAPS is reported in the banner, never applied silently" \
  || fail "IT_FORCE_CAPS is reported in the banner, never applied silently"
check "--list-caps exits 0" "0" "$(rc_of "$out")"

# ── Portability: no GNU coreutils ───────────────────────────────────────────────
# macOS ships neither `timeout` nor a BSD equivalent. Before the it_timeout shim,
# every case on a Mac exited 127 and the runner reported 14 of 16 FAILED in 0s —
# and detect_caps's `timeout 120 docker pull` died the same way, so the dns
# capability went undetected and looked convincingly like a Colima limitation.
# CI never saw any of it: ubuntu-latest has coreutils.
grep -q 'command -v gtimeout' "$RUN" \
  && pass "run.sh falls back to gtimeout when GNU timeout is absent" \
  || fail "run.sh falls back to gtimeout when GNU timeout is absent"
grep -q 'return 124' "$RUN" \
  && pass "the pure-bash timeout fallback returns 124 like GNU timeout" \
  || fail "the pure-bash timeout fallback returns 124 like GNU timeout"
# The fallback must be REACHABLE — a shim that only ever resolves to GNU timeout
# is untested on the platform it exists for.
if grep -q 'elif command -v gtimeout' "$RUN" && grep -q '^else$' "$RUN"; then
  pass "the shim has all three branches (timeout / gtimeout / bash fallback)"
else
  fail "the shim has all three branches (timeout / gtimeout / bash fallback)"
fi
# No bare `timeout ` call sites may remain — that is the bug itself.
# Captured rather than `… | grep -q .`: that grep matches the FIRST bare call
# site and exits, and under pipefail the upstream greps' broken-pipe status
# becomes the pipeline's — so this guard would report "no bare call sites"
# exactly when one comes back. See tests/test-grep-q-pipelines.sh.
_bare_timeouts="$(grep -nE '^\s+timeout [0-9"$]' "$RUN" | grep -v it_timeout)"
if [[ -n "$_bare_timeouts" ]]; then
  fail "no bare GNU timeout call sites remain in run.sh"
else
  pass "no bare GNU timeout call sites remain in run.sh"
fi

# ── `external` is probed LAZILY, and at most once ──────────────────────────────
# Every other capability probe reads local state; this one makes a real outbound
# HTTPS request to a third party. It used to run inside detect_caps' up-front
# batch, so EVERY run paid it — including the PR gate, which selects
# `--tags fast --exclude needs-external` and contains no case that requires it.
# A run that has explicitly declared it does not need the network must not then
# reach for it. These assertions pin the WHEN; the four behaviour assertions
# below pin that deferring it changed no answer.
#
# The stub records each invocation instead of counting exit codes, so "how many
# outbound calls did this run make" is answered by the filesystem rather than by
# trusting the code under test to say.
EXT_BIN="$TMP/extbin"; mkdir -p "$EXT_BIN"
EXT_LOG="$TMP/curl-calls.log"
ext_stub() {  # $1 = exit code the fake curl should return
  cat > "$EXT_BIN/curl" <<STUB
#!/bin/sh
echo "call" >> "$EXT_LOG"
exit $1
STUB
  chmod +x "$EXT_BIN/curl"
  : > "$EXT_LOG"
}
ext_calls() { [ -f "$EXT_LOG" ] && wc -l < "$EXT_LOG" | tr -d ' ' || echo 0; }

# A daemon that answers `info`, makes a network and has every image, so each
# probe in the docker block runs too, against this fake: the probe containers
# it is asked to run fail to start, and the DNS image needs no pull.
EXTDOCK_BIN="$TMP/bin-extdock"; mkdir -p "$EXTDOCK_BIN"
cat > "$EXTDOCK_BIN/docker" <<'EXTDOCK_EOF'
#!/bin/sh
case "$1" in info|network|image) exit 0 ;; esac
exit 1
EXTDOCK_EOF
chmod +x "$EXTDOCK_BIN/docker"

ext_stub 0
PATH="$EXT_BIN:$EXTDOCK_BIN:$PATH" bash "$TMP/callfn.sh" have_cap docker >/dev/null 2>&1
check "a daemon that answers is found, so the check below runs the docker block" "0" "$?"
if [ "$(ext_calls)" = "0" ]; then
  pass "a run that never asks for external makes NO outbound request"
else
  fail "a run that never asks for external makes NO outbound request (made $(ext_calls))"
fi

ext_stub 0
PATH="$EXT_BIN:$PATH" bash -c "export IT_SOURCE_ONLY=1 IT_IMAGE=ai-sandbox-it; . '$RUNNER'; have_cap external; have_cap external; have_cap external" >/dev/null 2>&1
if [ "$(ext_calls)" = "1" ]; then
  pass "three asks for external cost exactly ONE outbound request (memoised)"
else
  fail "three asks for external cost exactly ONE outbound request (made $(ext_calls))"
fi

# Deferring must not change the ANSWER. Reachable, unreachable, and no-curl —
# the last is the fail-safe direction: absent, never a false "available".
ext_stub 0
if PATH="$EXT_BIN:$PATH" bash -c "export IT_SOURCE_ONLY=1 IT_IMAGE=ai-sandbox-it; . '$RUNNER'; have_cap external" >/dev/null 2>&1; then
  pass "external is AVAILABLE when the probe succeeds"
else
  fail "external is AVAILABLE when the probe succeeds"
fi
ext_stub 7
if PATH="$EXT_BIN:$PATH" bash -c "export IT_SOURCE_ONLY=1 IT_IMAGE=ai-sandbox-it; . '$RUNNER'; have_cap external" >/dev/null 2>&1; then
  fail "external is ABSENT when the probe fails"
else
  pass "external is ABSENT when the probe fails"
fi
NOCURL="$TMP/nocurl"; mkdir -p "$NOCURL"
for b in bash sh sed awk grep cat date id printf; do
  p="$(command -v $b 2>/dev/null)" && ln -sf "$p" "$NOCURL/$b"
done
if PATH="$NOCURL" bash -c "export IT_SOURCE_ONLY=1 IT_IMAGE=ai-sandbox-it; . '$RUNNER'; have_cap external" >/dev/null 2>&1; then
  fail "a host with NO curl reports external ABSENT, never a false available"
else
  pass "a host with NO curl reports external ABSENT, never a false available"
fi

# IT_FORCE_CAPS is an operator who knows their own situation (air-gapped,
# proxied). Honour it without reaching for the network behind their back.
ext_stub 0
PATH="$EXT_BIN:$PATH" bash -c "export IT_SOURCE_ONLY=1 IT_IMAGE=ai-sandbox-it IT_FORCE_CAPS='docker external'; . '$RUNNER'; have_cap external" >/dev/null 2>&1
if [ "$(ext_calls)" = "0" ]; then
  pass "IT_FORCE_CAPS answers for external without any outbound request"
else
  fail "IT_FORCE_CAPS answers for external without any outbound request (made $(ext_calls))"
fi

# ── Image variants ─────────────────────────────────────────────────────────────
# The packages tier needs images the default minimal one cannot provide. A typo
# in an `image:` header must be a hard error: silently falling back to `default`
# would run a Ruby case against an image with no Ruby and report the product
# broken.
out="$(bash "$TMP/callfn.sh" variant_overrides agents)"
case "$out" in
  *copilot=ON*claude-code=ON*codex=ON*gemini=ON*graphify=ON*vale=ON*mkdocs=ON*node=22,20*yarn=ON*pnpm=ON*bun=ON*qmd=ON*npm=11.6.2*)
    pass "variant agents turns on all seven agent-tier keys, multi-version node, the npm-global tools and a pinned npm" ;;
  *) fail "variant agents overrides — got: $out" ;;
esac

out="$(bash "$TMP/callfn.sh" variant_overrides native)"
case "$out" in
  *db-clients=pg,mysql,mongo*imagemagick=ON*wkhtmltopdf=ON*playwright=ON*postgres=ON*ruby=3.3.14,3.4.13*)
    pass "variant native carries the KEEP_BUILD_TOOLCHAIN components, playwright, postgres and both rubies" ;;
  *) fail "variant native overrides — got: $out" ;;
esac

out="$(bash "$TMP/callfn.sh" variant_overrides services)"
case "$out" in
  *redis=ON*mysql=ON*mongo=ON*php=ON*php-extensions=http*ffmpeg=ON*tesseract=ON*tesseract-languages=deu,lat,chi_sim*poppler-utils=ON*git-lfs=ON*gitlab-cli=ON*heroku-cli=ON*) pass "variant services turns on the in-container servers that need no toolchain (redis, mysql, mongo), Ubuntu's PHP with pecl_http, ffmpeg, tesseract with deu, lat and chi_sim (a code whose package spells _ as -), poppler-utils, git-lfs, glab and Heroku's CLI" ;;
  *) fail "variant services overrides — got: $out" ;;
esac
out="$(bash "$TMP/callfn.sh" variant_overrides android)"
case "$out" in
  *openjdk=17.0.2[01].1+[12]*android-sdk=ON*expo=ON*) pass "variant android carries a JDK 17 (IT_JDK17_VERSION), android-sdk and expo" ;;
  *) fail "variant android overrides — got: $out" ;;
esac
out="$(IT_JDK17_VERSION=17.0.99 bash "$TMP/callfn.sh" variant_overrides android)"
case "$out" in
  *openjdk=17.0.99*) pass "IT_JDK17_VERSION overrides the android variant's JDK" ;;
  *) fail "IT_JDK17_VERSION override — got: $out" ;;
esac
out="$(bash "$TMP/callfn.sh" variant_overrides mariadb)"
case "$out" in
  *mariadb=11.4*db-clients=mysql*php=8.4*php-extensions=http,xdebug*) pass "variant mariadb pins a series from MariaDB's repository, beside db-clients=mysql (mysql= cannot share its image), and a PHP series from packages.sury.org with two extras" ;;
  *) fail "variant mariadb overrides — got: $out" ;;
esac
check "variant_image services is suffixed" \
  "ai-sandbox-it-services" "$(bash "$TMP/callfn.sh" variant_image services)"

out="$(IT_RUBY_VERSIONS=3.4.5 bash "$TMP/callfn.sh" variant_overrides native)"
case "$out" in
  *ruby=3.4.5*) pass "IT_RUBY_VERSIONS overrides the native variant's ruby list" ;;
  *)            fail "IT_RUBY_VERSIONS override — got: $out" ;;
esac

bash "$TMP/callfn.sh" variant_overrides no-such-variant >/dev/null 2>&1
if [[ "$?" -ne 0 ]]; then
  pass "an unknown variant is rejected, not silently treated as default"
else
  fail "an unknown variant is rejected — a typo would run a case on the wrong image"
fi

check "variant_image default is the plain image tag" \
  "ai-sandbox-it" "$(bash "$TMP/callfn.sh" variant_image default)"
check "variant_image agents is suffixed" \
  "ai-sandbox-it-agents" "$(bash "$TMP/callfn.sh" variant_image agents)"

# case_variant: header present, header absent, header with extra spacing
printf '#!/usr/bin/env bash\n# tags:  packages\n# image:    agents\n' > "$TMP/c-with.sh"
printf '#!/usr/bin/env bash\n# tags:  mounts\n' > "$TMP/c-without.sh"
check "case_variant reads the image header" \
  "agents" "$(bash "$TMP/callfn.sh" case_variant "$TMP/c-with.sh")"
check "case_variant defaults when the header is absent" \
  "default" "$(bash "$TMP/callfn.sh" case_variant "$TMP/c-without.sh")"

# ── --variant CLI selector ─────────────────────────────────────────────────────
# Task 13: the nightly `packages` job is split into one job per variant, each
# calling run.sh with `--variant <name>` so it only runs ITS half of the tier.
# --variant must COMPOSE with --tags/--exclude (narrow a tag-selected set to one
# image), not replace them — and an unrecognised name must fail loudly, naming
# itself as the cause, rather than silently falling through to the generic
# "selected 0 cases" message a mistyped --tags gets (that message is true but
# does not say WHICH thing was wrong).
#
# Numbers picked well outside every range mkcase()/other blocks in this file
# use (010-100, plus the string-prefixed avariant*/zvariant* names) so there is
# no collision regardless of execution order.
cat > "$CASES/150-variant-agents.sh" <<'EOF'
#!/usr/bin/env bash
# tags: varsel
# requires: docker
# image: agents
echo "PASS: agents-variant case"
exit 0
EOF
cat > "$CASES/151-variant-native.sh" <<'EOF'
#!/usr/bin/env bash
# tags: varsel
# requires: docker
# image: native
echo "PASS: native-variant case"
exit 0
EOF
cat > "$CASES/152-variant-default.sh" <<'EOF'
#!/usr/bin/env bash
# tags: varsel
# requires: docker
echo "PASS: default-variant case"
exit 0
EOF

# PRESENT: --variant agents, combined with --tags varsel, selects ONLY the
# agents-variant case out of the three that share the tag.
out="$(IT_FORCE_CAPS="docker" run_it --tags varsel --variant agents)"
has "$out" 'selected 1 of' \
  && pass "--tags + --variant agents narrows a tag-selected set to just that variant" \
  || fail "--tags + --variant agents narrows a tag-selected set to just that variant -- got: $(printf '%s' "$out" | grep selected)"
has "$out" '150-variant-agents.*PASS' \
  && pass "--variant agents selects the agents-variant case" \
  || fail "--variant agents selects the agents-variant case -- got: $out"
has "$out" '151-variant-native' \
  && fail "--variant agents must not select the native-variant case -- got: $out" \
  || pass "--variant agents excludes the native-variant case"
has "$out" '152-variant-default' \
  && fail "--variant agents must not select the default-variant case -- got: $out" \
  || pass "--variant agents excludes the default-variant case"

# ABSENT: omitting --variant is unchanged behaviour — --tags alone still
# selects across every variant, exactly as it did before this flag existed.
out="$(IT_FORCE_CAPS="docker" run_it --tags varsel)"
has "$out" 'selected 3 of' \
  && pass "omitting --variant selects across all variants (pre-existing behaviour preserved)" \
  || fail "omitting --variant selects across all variants -- got: $(printf '%s' "$out" | grep selected)"

# UNKNOWN NAME: a typo must be a loud, SPECIFIC error — not the generic
# zero-selection message a mistyped --tags produces, which never says the
# variant name itself is the problem.
out="$(IT_FORCE_CAPS="docker" run_it --tags varsel --variant no-such-variant)"
rc="$(rc_of "$out")"
[[ "$rc" -ne 0 ]] \
  && pass "an unknown --variant name fails the run" \
  || fail "an unknown --variant name fails the run (rc=$rc)"
has "$out" 'unknown variant' \
  && pass "the unknown-variant error names the real cause" \
  || fail "the unknown-variant error names the real cause -- got: $out"
has "$out" 'no case was selected' \
  && fail "the unknown-variant error must be distinct from the generic zero-selection message -- got: $out" \
  || pass "the unknown-variant error is distinct from the generic zero-selection message"

# ── the ownership reclaim is not the image removal, and must not share its gate ─
# it_reclaim_scratch hands $IT_SCRATCH back to this uid using an image that is
# about to disappear. It was written INSIDE the `[[ $v != default && $reuse_image
# -eq 0 && $keep -eq 0 ]]` block that guards the `docker rmi` — but whether an
# image was REUSED has nothing to do with whether a case left root-owned files
# in the scratch dir, and neither does --keep.
#
# Both mis-gatings have a consequence, and they differ:
#   --reuse-image  the variant image is never used for the reclaim, so sweep()
#                  falls back to $IT_IMAGE — the DEFAULT tag, which a
#                  `--variant agents` run never built. `docker run` on a missing
#                  tag does not fail locally, it reaches for the REGISTRY, from
#                  inside the EXIT trap. (nightly's packages-agents job is
#                  exactly this shape.)
#   --keep         nothing is reclaimed at all, so the kept scratch stays
#                  part root-owned and needs sudo to remove — the same silent
#                  leak the reclaim exists to end, moved to the kept path.
#
# run_it always passes --reuse-image, so these assertions ARE the --reuse-image
# case; no extra plumbing is needed to reach it.
RECLAIM_LOG="$TMP/reclaim-docker.log"
: > "$RECLAIM_LOG"
out="$(FAKE_DOCKER_LOG="$RECLAIM_LOG" IT_FORCE_CAPS="docker" run_it --tags varsel --variant agents)"
if grep -q -- "--entrypoint chown" "$RECLAIM_LOG"; then
  pass "ownership is reclaimed even when the image is reused"
else
  fail "ownership is reclaimed even when the image is reused — no chown container ran"
fi
# The VARIANT's image, not the default tag: the default may never have been
# built, and reaching for it is what turns a local cleanup into a registry pull.
if grep -q "fake-img-agents" "$RECLAIM_LOG"; then
  pass "the reclaim uses the variant's own image, which is guaranteed to exist"
else
  fail "the reclaim uses the variant's own image — got: $(tr '\n' ';' < "$RECLAIM_LOG")"
fi
# A missing tag must fail locally rather than fetch and then root-run a
# third-party image over a host bind mount.
if grep -q -- "--pull=never" "$RECLAIM_LOG"; then
  pass "the reclaim never pulls: a missing image fails locally"
else
  fail "the reclaim never pulls — got: $(tr '\n' ';' < "$RECLAIM_LOG")"
fi

rm -f "$CASES/150-variant-agents.sh" "$CASES/151-variant-native.sh" "$CASES/152-variant-default.sh"

# ── --cases CLI selector ────────────────────────────────────────────────────────
# Task 11b: nightly.yml's packages-* jobs (agents, native, services) hardcode `--tags
# packages --variant <name> --require packages` and never read any
# workflow_dispatch input, so a mutation demonstration cannot select just the
# ONE case a patch targets — every other case sharing that variant runs
# alongside it regardless of which patch is applied. --cases composes with
# --tags/--exclude/--variant (narrows further, exactly like --variant already
# does), so a demonstration can ask for e.g. `--tags packages --variant native
# --cases 760-ruby-persists-no-recompile` and skip the other three
# native-variant cases entirely. That is not just about keeping a
# demonstration's output attributable to one patch — at least one of the seven
# mutations this flag exists to isolate (760's rvm_volume_name change) breaks
# every launcher_up call for its group, not just its own two, so running it
# alongside 730/740/750 risks the whole job blowing its outer timeout before
# any per-case result is even reported.
out="$(IT_FORCE_CAPS="docker netadmin dns" run_it --cases 010-alpha)"
has "$out" 'selected 1 of' \
  && pass "--cases alone selects exactly the named case" \
  || fail "--cases alone selects exactly the named case -- got: $(printf '%s' "$out" | grep selected)"
has "$out" '010-alpha.*PASS' \
  && pass "--cases 010-alpha selects and runs 010-alpha" \
  || fail "--cases 010-alpha selects and runs 010-alpha -- got: $out"
has "$out" '020-beta' \
  && fail "--cases 010-alpha must not select an unnamed case -- got: $out" \
  || pass "--cases 010-alpha excludes every other case"

out="$(IT_FORCE_CAPS="docker netadmin dns" run_it --cases 010-alpha,030-gamma)"
has "$out" 'selected 2 of' \
  && pass "--cases accepts a comma-separated list" \
  || fail "--cases accepts a comma-separated list -- got: $(printf '%s' "$out" | grep selected)"
if has "$out" '010-alpha.*PASS' && has "$out" '030-gamma.*PASS'; then
  pass "--cases with two names selects and runs both"
else
  fail "--cases with two names selects and runs both -- got: $out"
fi

# COMPOSES with --tags, narrowing rather than replacing: --tags security alone
# selects several cases (010/030/050/060/070/080); --cases narrows that down
# to exactly one, the same relationship --variant already has to --tags.
out="$(IT_FORCE_CAPS="docker netadmin dns" run_it --tags security --cases 010-alpha)"
has "$out" 'selected 1 of' \
  && pass "--tags + --cases narrows a tag-selected set to just the named case" \
  || fail "--tags + --cases narrows a tag-selected set to just the named case -- got: $(printf '%s' "$out" | grep selected)"
has "$out" '060-zeta' \
  && fail "--tags + --cases must not admit a same-tag case outside the --cases list -- got: $out" \
  || pass "--tags + --cases excludes a same-tag case outside the --cases list"

# UNKNOWN NAME: loud and specific, the same precedent --variant already sets —
# not the generic zero-selection message, which never names the bad value.
out="$(IT_FORCE_CAPS="docker" run_it --cases no-such-case)"
rc="$(rc_of "$out")"
[[ "$rc" -ne 0 ]] \
  && pass "an unknown --cases name fails the run" \
  || fail "an unknown --cases name fails the run (rc=$rc)"
has "$out" 'unknown case' \
  && pass "the unknown-cases error names the real cause" \
  || fail "the unknown-cases error names the real cause -- got: $out"
has "$out" 'no case was selected' \
  && fail "the unknown-cases error must be distinct from the generic zero-selection message -- got: $out" \
  || pass "the unknown-cases error is distinct from the generic zero-selection message"

# ── --cases + --variant: known names, wrong variant (task 11c) ─────────────────
# nightly.yml's packages-agents/packages-native jobs both thread the SAME
# `cases` workflow_dispatch input into `--tags packages --variant <name>
# ${cases:+--cases <cases>}`. A dispatch plan built for one variant's cases
# (e.g. `--cases 700-agent-tools-install-restricted`, an agents-tier case)
# therefore ALSO reaches the sibling job as
# `--variant native --cases 700-agent-tools-install-restricted` — a real,
# known name that simply belongs to the other variant. That must be a clean,
# deliberate no-op (rc 0, explicit message), never conflated with an unknown
# name (rc 2, tested above) or the generic zero-selection FATAL (rc 1).
#
# Numbers picked well outside every other block's range in this file so there
# is no collision regardless of execution order.
cat > "$CASES/160-cv-agents.sh" <<'EOF'
#!/usr/bin/env bash
# tags: cvsel cvagentsonly
# requires: docker
# image: agents
echo "PASS: cv-agents case"
exit 0
EOF
cat > "$CASES/161-cv-native.sh" <<'EOF'
#!/usr/bin/env bash
# tags: cvsel
# requires: docker
# image: native
echo "PASS: cv-native case"
exit 0
EOF

# KNOWN NAME, WRONG VARIANT: --cases names a real, agents-tier case; --variant
# asks for native. Must exit 0 (not 1, not 2) with a message naming BOTH the
# variant the case actually belongs to (agents) and the variant that was
# asked for (native) — never the generic zero-selection text, and never the
# unknown-name text (this name is real).
out="$(IT_FORCE_CAPS="docker" run_it --tags cvsel --variant native --cases 160-cv-agents)"
rc="$(rc_of "$out")"
[[ "$rc" -eq 0 ]] \
  && pass "--cases naming a known case in the WRONG --variant exits 0, not fatal" \
  || fail "--cases naming a known case in the WRONG --variant exits 0, not fatal (rc=$rc) -- got: $out"
has "$out" 'belonging to variant "agents"' \
  && pass "the wrong-variant message names the variant the case actually belongs to" \
  || fail "the wrong-variant message names the variant the case actually belongs to -- got: $out"
has "$out" 'variant "native"' \
  && pass "the wrong-variant message names the --variant that was asked for" \
  || fail "the wrong-variant message names the --variant that was asked for -- got: $out"
has "$out" 'no case was selected' \
  && fail "the wrong-variant no-op must be distinct from the generic zero-selection FATAL -- got: $out" \
  || pass "the wrong-variant no-op is distinct from the generic zero-selection FATAL"
has "$out" 'unknown case' \
  && fail "the wrong-variant no-op must be distinct from the unknown-cases error -- got: $out" \
  || pass "the wrong-variant no-op is distinct from the unknown-cases error"
has "$out" '160-cv-agents.*PASS' \
  && fail "the wrong-variant no-op must not actually run the case -- got: $out" \
  || pass "the wrong-variant no-op does not run the case"

# KNOWN NAME, RIGHT VARIANT: same case, same tag, --variant now matches its
# OWN image header — runs exactly that one case, unchanged from ordinary
# --cases + --variant composition (the packages-agents job's own shape).
out="$(IT_FORCE_CAPS="docker" run_it --tags cvsel --variant agents --cases 160-cv-agents)"
has "$out" 'selected 1 of' \
  && pass "--cases naming a known case in the RIGHT --variant selects exactly it" \
  || fail "--cases naming a known case in the RIGHT --variant selects exactly it -- got: $(printf '%s' "$out" | grep selected)"
has "$out" '160-cv-agents.*PASS' \
  && pass "--cases + matching --variant runs the named case" \
  || fail "--cases + matching --variant runs the named case -- got: $out"

# UNCHANGED (ordinary case): a scheduled run supplies no --cases at all, so
# --variant alone still selects normally across a variant that DOES have a
# matching case.
out="$(IT_FORCE_CAPS="docker" run_it --tags cvsel --variant native)"
has "$out" '161-cv-native.*PASS' \
  && pass "--tags + --variant alone (no --cases) still selects normally across the variant" \
  || fail "--tags + --variant alone (no --cases) still selects normally across the variant -- got: $out"

# UNCHANGED (gating proof): this is the case the new diagnostic must NOT
# soften. --tags cvagentsonly matches ONLY the agents-tier case, so
# --variant native --without --cases zeroes the selection exactly as it did
# before this fix -- proving the new exit-0 path is --cases-gated, not a
# general --variant/--tags mismatch becoming non-fatal.
out="$(IT_FORCE_CAPS="docker" run_it --tags cvagentsonly --variant native)"
rc="$(rc_of "$out")"
[[ "$rc" -ne 0 ]] \
  && pass "--tags + --variant alone (no --cases) still FAILS on a real zero intersection" \
  || fail "--tags + --variant alone (no --cases) still FAILS on a real zero intersection (rc=$rc) -- got: $out"
has "$out" 'no case was selected' \
  && pass "the no-op fast path never fires without --cases -- ordinary FATAL message still appears" \
  || fail "the no-op fast path never fires without --cases -- got: $out"

rm -f "$CASES/160-cv-agents.sh" "$CASES/161-cv-native.sh"

# case_timeout, as a pure function (see the full run_it() scenarios above for
# the end-to-end "it actually changes what it_timeout kills at" proof — these
# three pin the parsing/validation contract in isolation).
printf '#!/usr/bin/env bash\n# tags: t\n# timeout: 1800\n' > "$TMP/to-with.sh"
printf '#!/usr/bin/env bash\n# tags: t\n'                  > "$TMP/to-without.sh"
printf '#!/usr/bin/env bash\n# tags: t\n# timeout: notanumber\n' > "$TMP/to-bad.sh"

check "case_timeout reads the timeout header" \
  "1800" "$(bash "$TMP/callfn.sh" case_timeout "$TMP/to-with.sh")"

# $timeout_secs is run.sh's own literal default (300, set before the
# CLI-option loop the IT_SOURCE_ONLY early return skips), never CLI input —
# callfn.sh passes no --timeout, so this can only read back 300 if
# case_timeout genuinely falls through to the script's own variable rather
# than a hardcoded literal of its own.
check "case_timeout defaults to \$timeout_secs when the header is absent" \
  "300" "$(bash "$TMP/callfn.sh" case_timeout "$TMP/to-without.sh")"

bash "$TMP/callfn.sh" case_timeout "$TMP/to-bad.sh" >/dev/null 2>&1
if [[ "$?" -ne 0 ]]; then
  pass "case_timeout rejects a non-numeric header instead of silently defaulting"
else
  fail "case_timeout rejects a non-numeric header instead of silently defaulting"
fi

# ── Variant scheduling ─────────────────────────────────────────────────────────
# Grouping matters for DISK, not tidiness: a GitHub runner has ~14 GB free and
# these images are multi-GB. Building all variants up front and removing them at
# the end would peak at the sum. Build → run that variant's cases → rmi → next
# peaks at one.
printf '#!/usr/bin/env bash\n# image: agents\n'  > "$TMP/v-a1.sh"
printf '#!/usr/bin/env bash\n# image: native\n'  > "$TMP/v-n1.sh"
printf '#!/usr/bin/env bash\n# tags: mounts\n'   > "$TMP/v-d1.sh"
printf '#!/usr/bin/env bash\n# image: agents\n'  > "$TMP/v-a2.sh"

check "selected_variants lists each variant once, in first-seen order" \
  "agents native default" \
  "$(bash "$TMP/callfn.sh" selected_variants "$TMP/v-a1.sh" "$TMP/v-n1.sh" "$TMP/v-d1.sh" "$TMP/v-a2.sh")"

check "selected_variants of a default-only selection does not name a packages variant" \
  "default" "$(bash "$TMP/callfn.sh" selected_variants "$TMP/v-d1.sh")"

# ── sweep() must still target the DEFAULT image after the variant loop ────────
# The loop exports IT_IMAGE afresh on every iteration (variant_image "$v"), and
# sweep() — run.sh's own EXIT trap — reads that SAME global to decide what to
# `docker rmi` / report as kept. If the last variant processed is not `default`
# (the common case in a real corpus, where packages-tier cases sort after the
# rest), IT_IMAGE is left pointing at that last variant's tag, not the
# default's. sweep()'s per-variant rmi already excludes `default` deliberately
# (see the loop's own `[[ "$v" != "default" ]]` guard) — but that guard is
# pointless if sweep() itself can no longer find the default image to remove
# EITHER, once IT_IMAGE has drifted. That is a silent multi-GB leak on every
# real (non-"--reuse-image") run, not a hermetic-test artifact: --keep's own
# "kept: image …" message is the one place this is observable without a real
# daemon, since the actual `docker rmi` calls are gated off entirely under
# --reuse-image (both the per-variant one and sweep()'s).
#
# Two cases sharing one tag, filenames chosen so the default-variant case
# sorts BEFORE the agents-variant case in all_cases()'s glob order — the
# ordering a real corpus has today (packages-tier cases are numbered after
# the existing tiers), so this reproduces the failure mode rather than a
# contrived one.
cat > "$CASES/avariantsweep-default.sh" <<'EOF'
#!/usr/bin/env bash
# tags: variantsweep
# requires: docker
echo "PASS: default-variant case"
exit 0
EOF
cat > "$CASES/zvariantsweep-agents.sh" <<'EOF'
#!/usr/bin/env bash
# tags: variantsweep
# requires: docker
# image: agents
echo "PASS: agents-variant case"
exit 0
EOF
out="$(IT_FORCE_CAPS="docker" PATH="$FAKE_BIN:$PATH" IT_CASES_DIR="$CASES" \
      IT_SCRATCH="$TMP/scratch-variant-sweep" \
      bash "$RUN" --reuse-image --image fake-img --keep --tags variantsweep 2>&1)"
rm -f "$CASES/avariantsweep-default.sh" "$CASES/zvariantsweep-agents.sh"
has "$out" 'kept: image fake-img,' \
  && pass "sweep() still names the default image after a later variant ran" \
  || fail "sweep() still names the default image after a later variant ran -- got: $(printf '%s' "$out" | grep 'kept:')"

# ── The unknown-variant `exit 1` must not bypass that same protection ─────────
# Code review on the fix above found the gap in it: the save/restore only
# covered the loop's NORMAL exit (falling through past `done`). The loop's
# OTHER exit — an unrecognized `image:` header hits `exit 1` straight out of
# the middle of the loop — skips the restore entirely, so the bug reproduces
# whenever that hard error fires after at least one non-default variant has
# already run. Same file-ordering trick as above (agents sorts first, so
# IT_IMAGE is already pointing at the agents tag by the time the bogus-header
# case is reached), but the second case carries an unrecognized `image:`
# value instead of a valid one.
cat > "$CASES/avariantexit-agents.sh" <<'EOF'
#!/usr/bin/env bash
# tags: variantexit
# requires: docker
# image: agents
echo "PASS: agents-variant case"
exit 0
EOF
cat > "$CASES/zvariantexit-bogus.sh" <<'EOF'
#!/usr/bin/env bash
# tags: variantexit
# requires: docker
# image: totally-bogus-variant
echo "PASS: never runs -- unknown variant aborts first"
exit 0
EOF
out="$(IT_FORCE_CAPS="docker" PATH="$FAKE_BIN:$PATH" IT_CASES_DIR="$CASES" \
      IT_SCRATCH="$TMP/scratch-variant-exit" \
      bash "$RUN" --reuse-image --image fake-img --keep --tags variantexit 2>&1)"
rc="$?"
rm -f "$CASES/avariantexit-agents.sh" "$CASES/zvariantexit-bogus.sh"
[[ "$rc" -ne 0 ]] \
  && pass "an unrecognized image: header still fails the run" \
  || fail "an unrecognized image: header still fails the run (rc=$rc)"
has "$out" 'kept: image fake-img,' \
  && pass "sweep() names the default image even when the loop exits via the unknown-variant error" \
  || fail "sweep() names the default image even when the loop exits via the unknown-variant error -- got: $(printf '%s' "$out" | grep 'kept:')"

# ── multiruby capability ────────────────────────────────────────────────────────
# 750 has nothing to select between when one version is configured, so it must
# SKIP BY NAME rather than pass by testing a one-element list. Derived from the
# resolved IT_RUBY_VERSIONS — a hardcoded `true` here would be exactly the
# decorative check this suite exists to eliminate.
probe_out="$(IT_RUBY_VERSIONS=3.3.6,3.4.5 bash "$TMP/callfn.sh" probe_multiruby; echo "rc=$?")"
case "$probe_out" in *rc=0*) pass "multiruby is present with two versions" ;;
                     *)      fail "multiruby is present with two versions ($probe_out)" ;; esac

probe_out="$(IT_RUBY_VERSIONS=3.4.5 bash "$TMP/callfn.sh" probe_multiruby; echo "rc=$?")"
case "$probe_out" in *rc=1*) pass "multiruby is absent with one version" ;;
                     *)      fail "multiruby is absent with one version ($probe_out)" ;; esac

# An empty IT_RUBY_VERSIONS is not a reachable state to probe here: run.sh's own
# top-level `IT_RUBY_VERSIONS="${IT_RUBY_VERSIONS:-3.3.14,3.4.13}"` normalises it at
# source time — which runs whether run.sh is executed OR sourced, since the
# IT_SOURCE_ONLY early return sits far below that line — and probe_multiruby is
# only ever reached via detect_caps, after that normalisation (or after
# IT_FORCE_CAPS short-circuits detect_caps entirely). An empty case has no
# distinct branch anyway: probe_multiruby's `case` falls "" and "3.4.5" through
# the SAME `*)` arm, so it is already covered by "absent with one version" above.
# No third assertion here on purpose — manufacturing the empty state would test
# something that cannot occur, not add coverage.

# The brief's own draft of this fourth assertion grepped run.sh's SOURCE TEXT for
# the literal registration line `probe_multiruby && c="$c multiruby"`. That proves
# the string exists, not that detect_caps ever executes it — exactly the kind of
# decorative check this suite exists to eliminate. --list-caps is the real
# observation point: it prints the capability list detect_caps actually produced.
#
# It must run through a docker stub that FAILS `docker info`, not merely rely on
# this machine having no `docker` binary at all (this file's own header line 15:
# "fake docker on PATH so nothing can reach a real daemon" — every other real-run.sh
# invocation in this file honors that; this is the one that didn't). On a CI
# runner with a live daemon, an unguarded `--list-caps` call would take the `if
# docker info` branch in detect_caps, run a real `docker network create`/`rm`,
# and then — since `docker image inspect "$IT_DNS_IMAGE"` fails on a machine that
# never pulled it — fall through to `it_timeout 120 docker pull
# coredns/coredns:1.11.3`, a real network pull inside what is supposed to be a
# hermetic unit test. FAKE_BIN/docker above cannot be reused for this: it answers
# `info` and `image inspect` with success, which would route into
# probe_netadmin/probe_launcher and hit their `docker run` calls, which that stub
# does not handle (see its own header comment) and would abort with "unexpected
# call". This stub instead fails `info` outright, so the ENTIRE docker block is
# skipped deterministically regardless of host, while still exercising
# detect_caps's real control flow. It also logs every subcommand it is asked to
# run, so the test can prove the block was genuinely skipped — not merely that
# its output happened to omit multiruby by coincidence.
NOINFO_BIN="$TMP/bin-noinfo"; mkdir -p "$NOINFO_BIN"
NOINFO_LOG="$TMP/noinfo-docker.log"
: > "$NOINFO_LOG"
cat > "$NOINFO_BIN/docker" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$NOINFO_LOG"
exit 1
EOF
chmod +x "$NOINFO_BIN/docker"
# --list-caps asks the external probe too: a curl of its own that reaches
# nothing, so this run makes no request (TST-70).
printf '#!/bin/sh\nexit 7\n' > "$NOINFO_BIN/curl"; chmod +x "$NOINFO_BIN/curl"

out="$(IT_RUBY_VERSIONS=3.3.6,3.4.5 PATH="$NOINFO_BIN:$PATH" bash "$RUN" --list-caps 2>&1)"
case "$out" in *multiruby*) pass "detect_caps reports multiruby when two versions are configured" ;;
               *)           fail "detect_caps reports multiruby when two versions are configured ($out)" ;; esac

# The positive check above could pass even if the docker block silently ran and
# just happened not to break anything on this host, so it does not by itself
# prove the block was skipped. Two independent confirmations that it was:
case "$out" in *" docker "*) fail "docker capability must not appear once \`docker info\` fails ($out)" ;;
               *)            pass "docker capability is absent once \`docker info\` fails, confirming the gate held" ;; esac

log_contents="$(cat "$NOINFO_LOG")"
case "$log_contents" in
  info) pass "the docker stub saw exactly one call (info) and detect_caps stopped there" ;;
  *)    fail "the docker stub saw exactly one call (info) and detect_caps stopped there -- got: $log_contents" ;;
esac

# ── Task 13b: capability probes must not go blind when only a --variant
#    image was built ────────────────────────────────────────────────────────
# The real CI regression: a per-variant job builds ai-sandbox-it-agents and
# NEVER builds the default ai-sandbox-it tag detect_caps used to hardcode.
# The netadmin/launcher gate's `docker image inspect "$IT_IMAGE"` was always
# false, so both probes were skipped entirely — reporting netadmin/launcher
# ABSENT when the truth was "nothing was ever built to probe with". Every
# launcher/netadmin case then SKIPPED, and --require turned that into a
# confusing red run (see task 13b's brief).
#
# Reproduced and fixed with NO real docker daemon: a fake `docker image
# inspect` that succeeds ONLY for the variant tag (never the default), plus
# fake probe_netadmin/probe_launcher (the REAL ones start actual containers,
# which needs a daemon and is covered by the runtime integration suite, not
# this hermetic one — see AGENTS.md's "Two tiers, two verbs").
CAPS_BIN="$TMP/bin-caps"; mkdir -p "$CAPS_BIN"
cat > "$CAPS_BIN/docker" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  info*)             exit 0 ;;
  "network create")  echo "it-net-fake"; exit 0 ;;
  "network rm")       exit 0 ;;
  "image inspect")
    # $3 is the tag under test -- only the AGENTS VARIANT's tag "exists".
    # The default ai-sandbox-it tag is deliberately never built in this
    # scenario, matching the CI job that only builds ai-sandbox-it-agents.
    [[ "$3" == "ai-sandbox-it-agents" ]] && exit 0
    exit 1 ;;
  pull*)              exit 1 ;;  # offline-safe: never really reach a registry
  *) exit 1 ;;
esac
EOF
chmod +x "$CAPS_BIN/docker"

cat > "$TMP/caps-case.sh" <<'EOF'
#!/usr/bin/env bash
# tags: caps13b
# requires: docker netadmin launcher
# image: agents
echo "PASS: never actually executed by this test"
EOF

CAPS_BUILD_LOG="$TMP/caps-build.log"
cat > "$TMP/caps-probe.sh" <<EOF
#!/usr/bin/env bash
export IT_SOURCE_ONLY=1
export IT_IMAGE="ai-sandbox-it"
source "$RUNNER"
# Stand in for a real build: just record which variant was asked for. This
# test is about WHICH image detect_caps ends up pointed at, not about
# build.sh/docker build itself.
build_image() { printf '%s\n' "\$1" >> "$CAPS_BUILD_LOG"; return 0; }
probe_netadmin() { return 0; }
probe_launcher() { return 0; }
ensure_caps_image "\$1"
detect_caps
printf 'IT_CAPS_IMAGE=%s\n' "\$IT_CAPS_IMAGE"
printf 'caps=%s\n' "\$_caps"
EOF
chmod +x "$TMP/caps-probe.sh"

: > "$CAPS_BUILD_LOG"
out="$(PATH="$CAPS_BIN:$PATH" bash "$TMP/caps-probe.sh" "$TMP/caps-case.sh" 2>&1)"

has "$out" 'IT_CAPS_IMAGE=ai-sandbox-it-agents' \
  && pass "capability detection probes the variant that actually got built, not the unbuilt default tag" \
  || fail "capability detection probes the variant that actually got built -- got: $out"
has "$out" 'caps=.*netadmin' \
  && pass "netadmin is detected once a variant image exists, even though the default tag was never built" \
  || fail "netadmin is detected once a variant image exists -- got: $out"
has "$out" 'caps=.*launcher' \
  && pass "launcher is detected once a variant image exists, even though the default tag was never built" \
  || fail "launcher is detected once a variant image exists -- got: $out"
[[ "$(cat "$CAPS_BUILD_LOG")" == "agents" ]] \
  && pass "capability detection builds only the one variant it needs, exactly once" \
  || fail "capability detection builds only the one variant it needs, exactly once -- got: $(cat "$CAPS_BUILD_LOG" | tr '\n' ' ')"

# ── --list-caps must never report "undetermined" as "absent" ──────────────────
# --list-caps deliberately never builds (see the runner's own comment on that
# flag): probing accurately can require a build, and --list-caps must not
# perform one just to answer a question. But it also must not let "we never
# checked" read as "checked, and no" -- that collapse is the exact defect
# class task 13b exists to eliminate, and it's what made this failure
# confusing instead of obvious in the first place.
LISTCAPS_BIN="$TMP/bin-listcaps"; mkdir -p "$LISTCAPS_BIN"
cat > "$LISTCAPS_BIN/docker" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  info*)             exit 0 ;;
  "network create")  echo "it-net-fake"; exit 0 ;;
  "network rm")       exit 0 ;;
  "image inspect")    exit 1 ;;   # nothing has ever been built, not even the default
  pull*)              exit 1 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$LISTCAPS_BIN/docker"
# --list-caps asks the external probe too: a curl of its own that reaches
# nothing, so this run makes no request (TST-70).
printf '#!/bin/sh\nexit 7\n' > "$LISTCAPS_BIN/curl"; chmod +x "$LISTCAPS_BIN/curl"

# ── F66: --list-caps must not litter the real cache ──────────────────────────
# probe_launcher used to hang its PATH directory off $IT_SCRATCH, so `mkdir -p`
# created the SCRATCH ROOT as a side effect and the `rm -rf` afterwards removed
# only the child -- leaving an empty, logs-less, IT_RUN_ID-shaped directory in
# the developer's real ~/.cache. Permanent, because --list-caps exits BEFORE
# run.sh installs `trap 'sweep' EXIT` and before it creates $IT_SCRATCH/logs;
# and a fresh IT_RUN_ID per invocation means they accumulate rather than
# overwrite. One macOS host had banked 61; a Phase 4 run against an emptied
# cache left four, at 22:24:12-22:24:15 with four distinct pids.
#
# --reuse-image IS THE POINT, not a convenience. detect_caps only ATTEMPTS
# probe_launcher when `--reuse-image` is set or `docker image inspect` succeeds
# (run.sh's caps block), so a stub whose `image inspect` fails never reaches the
# probe at all -- which is exactly why the backlog's own `--list-caps` probe
# measured zero and why the FIRST version of this test passed against the
# unfixed code. A test that cannot fail is not a test.
#
# HOME is redirected so this asserts the real default path
# ($HOME/.cache/ai-containers-it), and IT_SCRATCH is deliberately NOT set,
# because setting it is precisely what hides the defect.
F66_BIN="$TMP/bin-f66"; mkdir -p "$F66_BIN"
cat > "$F66_BIN/docker" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "info "*)           exit 0 ;;
  "image inspect")    exit 0 ;;
  "inspect -f")       echo "true"; exit 0 ;;   # probe_launcher's liveness check
esac
case "$1" in
  run|rm|network|pull|version) exit 0 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$F66_BIN/docker"
# --list-caps asks the external probe too: a curl of its own that reaches
# nothing, so this run makes no request (TST-70).
printf '#!/bin/sh\nexit 7\n' > "$F66_BIN/curl"; chmod +x "$F66_BIN/curl"
f66_home="$TMP/f66-home"; mkdir -p "$f66_home"
HOME="$f66_home" PATH="$F66_BIN:$PATH" IT_REAL_DOCKER="$F66_BIN/docker" \
  bash "$RUN" --list-caps --reuse-image --image f66-img >/dev/null 2>&1
f66_left="$(find "$f66_home/.cache/ai-containers-it" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')"
check "--list-caps leaves nothing behind in the real cache (F66)" "0" "$f66_left"

out="$(PATH="$LISTCAPS_BIN:$PATH" bash "$RUN" --list-caps 2>&1)"
cap_line="$(printf '%s\n' "$out" | grep '^capabilities:')"

has "$cap_line" ' docker ' \
  && pass "--list-caps: docker is still detected (proves the docker-info block engaged, not skipped)" \
  || fail "--list-caps: docker is still detected -- got: $cap_line"
has "$cap_line" 'netadmin' \
  && fail "--list-caps must not claim netadmin is a known capability when it was never probed -- got: $cap_line" \
  || pass "--list-caps: netadmin does not appear in the plain capabilities line when unprobed"
has "$out" 'undetermined' \
  && pass "--list-caps reports an explicit undetermined state distinct from absent" \
  || fail "--list-caps reports an explicit undetermined state distinct from absent -- got: $out"
has "$out" 'undetermined.*netadmin' \
  && pass "the undetermined line names netadmin" \
  || fail "the undetermined line names netadmin -- got: $out"
has "$out" 'undetermined.*launcher' \
  && pass "the undetermined line names launcher" \
  || fail "the undetermined line names launcher -- got: $out"

# ── --reuse-image must keep short-circuiting unchanged ─────────────────────────
# The pre-existing behaviour this fix must not disturb: with --reuse-image, no
# build ever happens (a developer's own pre-built image is trusted as-is), and
# capability probing still runs directly against $IT_IMAGE, exactly as it did
# before --variant/ensure_caps_image existed.
CAPS_BUILD_LOG2="$TMP/caps-build-reuse.log"
cat > "$TMP/caps-reuse-probe.sh" <<EOF
#!/usr/bin/env bash
export IT_SOURCE_ONLY=1
export IT_IMAGE="ai-sandbox-it"
source "$RUNNER"
reuse_image=1
build_image() { printf '%s\n' "\$1" >> "$CAPS_BUILD_LOG2"; return 0; }
probe_netadmin() { return 0; }
probe_launcher() { return 0; }
ensure_caps_image "\$1"
detect_caps
printf 'IT_CAPS_IMAGE=%s\n' "\$IT_CAPS_IMAGE"
printf 'caps=%s\n' "\$_caps"
EOF
chmod +x "$TMP/caps-reuse-probe.sh"

: > "$CAPS_BUILD_LOG2"
out="$(PATH="$CAPS_BIN:$PATH" bash "$TMP/caps-reuse-probe.sh" "$TMP/caps-case.sh" 2>&1)"

[[ ! -s "$CAPS_BUILD_LOG2" ]] \
  && pass "--reuse-image never triggers a build, even to determine capabilities" \
  || fail "--reuse-image never triggers a build, even to determine capabilities -- got: $(cat "$CAPS_BUILD_LOG2" | tr '\n' ' ')"
has "$out" 'IT_CAPS_IMAGE=ai-sandbox-it' \
  && pass "--reuse-image probes the plain --image tag, unchanged from before this fix" \
  || fail "--reuse-image probes the plain --image tag, unchanged from before this fix -- got: $out"
has "$out" 'caps=.*netadmin' \
  && pass "--reuse-image's short-circuit still lets netadmin be detected (gate bypassed, not blocked)" \
  || fail "--reuse-image's short-circuit still lets netadmin be detected -- got: $out"

# ── Task 13c: the PLAIN default-variant run must not freeze netadmin/launcher
#    absent ───────────────────────────────────────────────────────────────────
# Task 13b's tests above cover only three shapes: a --variant-mismatched image
# (agents built, default never built), --list-caps before any build, and
# --reuse-image. None of those is the shape that actually runs in CI's PR gate
# (.github/workflows/integration.yml: --tags fast --exclude … --require
# security) or verify-on-host.sh (--require security, no --variant at all): no
# --variant flag, nothing built yet, a selection needing netadmin/launcher.
# c3b66de fixed the GENERAL case (ensure_caps_image before detect_caps), but
# nothing pinned this specific shape — a reviewer found the gap after the fix
# landed.
#
# This drives the REAL script end-to-end, not IT_SOURCE_ONLY + a direct
# function call (which would skip straight past the actual question — does
# ensure_caps_image's build genuinely run before detect_caps in the real
# top-to-bottom flow?) and not --reuse-image (which bypasses build_image()
# entirely, i.e. bypasses the very code this gap is about). run.sh forks its
# own build.sh and, inside probe_launcher, docker-shim.sh — so the script
# under test is copied into a throwaway REPO_DIR alongside stand-ins for both,
# with a stub `docker` on PATH whose `image inspect` succeeds only once the
# stub build.sh has actually touched a marker for that tag: the same
# build-marker idiom task-13b's fake docker uses above (there, a hardcoded
# tag), just earned here by a REAL build_image() call instead of asserted by
# fiat. No real docker daemon anywhere.
#
# Demonstrated failing against e4d62f5 (the commit before c3b66de) before
# being confirmed against the current file — see task-13c-report.md for the
# verbatim red output this produced there.
CAPS13C_REPO="$TMP/caps13c-repo"
mkdir -p "$CAPS13C_REPO/tests/integration/cases"
cp "$RUN" "$CAPS13C_REPO/tests/integration/run.sh"
cp "$REPO_DIR/tests/integration/minimal-conf.sh" "$CAPS13C_REPO/tests/integration/minimal-conf.sh"
cp "$REPO_DIR/tests/integration/docker-shim.sh" "$CAPS13C_REPO/tests/integration/docker-shim.sh"
chmod +x "$CAPS13C_REPO/tests/integration/run.sh" \
         "$CAPS13C_REPO/tests/integration/minimal-conf.sh" \
         "$CAPS13C_REPO/tests/integration/docker-shim.sh"

# Content is irrelevant beyond being valid key=VALUE lines: minimal-conf.sh
# only strips ON/list keys down to OFF/empty; nothing here is ever built for
# real.
cat > "$CAPS13C_REPO/sandbox.conf" <<'EOF'
copilot=ON
node=22
ruby=
EOF

CAPS13C_MARKERS="$TMP/caps13c-built-images"
mkdir -p "$CAPS13C_MARKERS"

# Stand-in for the real build.sh: records that IMAGE_NAME was "built" — so a
# later `docker image inspect` on that tag succeeds — without a real docker
# build (there is no daemon here to run one). Mirrors run.sh's own contract:
# build_image() calls `IMAGE_NAME="$img" ./build.sh "$img"`.
cat > "$CAPS13C_REPO/build.sh" <<EOF
#!/usr/bin/env bash
set -u
img="\${1:-\$IMAGE_NAME}"
mkdir -p "$CAPS13C_MARKERS"
touch "$CAPS13C_MARKERS/\$img"
# build.sh also (re)generates allowlist-*.txt in the repo; run.sh's
# build_image() snapshots/restores those and (for the default variant) copies
# them into IT_GENERATED_ALLOWLIST_DIR — give it real files to copy.
: > "\$(dirname "\$0")/allowlist-domains.txt"
: > "\$(dirname "\$0")/allowlist-cidrs.txt"
: > "\$(dirname "\$0")/allowlist-proxy-domains.txt"
exit 0
EOF
chmod +x "$CAPS13C_REPO/build.sh"

# Two synthetic cases, both the DEFAULT variant (no `image:` header) — the
# exact shape of the real regression: a plain run, no --variant anywhere.
# Tags mirror the real corpus's 010 (security) and 400 (security+mounts) so a
# single --require security run makes both cases' skip fail the run, exactly
# as it would have for the real PR gate.
cat > "$CAPS13C_REPO/tests/integration/cases/690-caps13c-netadmin.sh" <<'EOF'
#!/usr/bin/env bash
# tags: security fast
# requires: docker netadmin
echo "PASS: netadmin case attempted"
exit 0
EOF
cat > "$CAPS13C_REPO/tests/integration/cases/695-caps13c-launcher.sh" <<'EOF'
#!/usr/bin/env bash
# tags: security mounts fast
# requires: docker launcher
echo "PASS: launcher case attempted"
exit 0
EOF
chmod +x "$CAPS13C_REPO/tests/integration/cases/"*.sh

CAPS13C_BIN="$TMP/caps13c-bin"
mkdir -p "$CAPS13C_BIN"
cat > "$CAPS13C_BIN/docker" <<EOF
#!/usr/bin/env bash
# No real daemon anywhere. \`image inspect\` is gated on a BUILD MARKER file —
# task-13b's fake docker above gates on a hardcoded tag; this one gates on
# whatever the stub build.sh actually touched, so "nothing has been built yet
# when detect_caps first runs" is a real, earned state, not asserted by fiat.
CAPS13C_MARKERS="$CAPS13C_MARKERS"
case "\$1 \$2" in
  info*)              exit 0 ;;
  "network create")   echo "it-net-fake"; exit 0 ;;
  "network rm")        exit 0 ;;
  "network ls")        exit 0 ;;
  "image inspect")
    [[ -f "\$CAPS13C_MARKERS/\$3" ]] && exit 0 || exit 1 ;;
  "ps -aq")            exit 0 ;;
  "volume ls")          exit 0 ;;
  rmi\ *)               exit 0 ;;
  "rm -f")              exit 0 ;;
  pull*)                exit 1 ;;   # offline-safe; dns capability is irrelevant here
  "inspect -f")
    echo "true"; exit 0 ;;          # probe_launcher's own liveness check
  run*)
    # Covers both probe_netadmin's --cap-add=NET_ADMIN call and
    # probe_launcher's shimmed -d -i run: a successful exit is all either
    # needs here, not a real container.
    exit 0 ;;
  *) echo "fake docker (task-13c): unexpected call: \$*" >&2; exit 99 ;;
esac
EOF
chmod +x "$CAPS13C_BIN/docker"

cat > "$CAPS13C_BIN/curl" <<'EOF'
#!/usr/bin/env bash
# The "external" capability probe is irrelevant here; fail fast rather than
# let a real network attempt slow the run or succeed unpredictably.
exit 1
EOF
chmod +x "$CAPS13C_BIN/curl"

out="$(PATH="$CAPS13C_BIN:$PATH" \
       IT_CASES_DIR="$CAPS13C_REPO/tests/integration/cases" \
       IT_SCRATCH="$TMP/caps13c-scratch" \
       IT_IMAGE="task13c-image" \
       bash "$CAPS13C_REPO/tests/integration/run.sh" --require security 2>&1)"
rc=$?

has "$out" 'capabilities:.*netadmin' \
  && pass "a plain run (no --variant, nothing built yet) still detects netadmin" \
  || fail "a plain run (no --variant, nothing built yet) still detects netadmin -- got: $out"
has "$out" 'capabilities:.*launcher' \
  && pass "a plain run (no --variant, nothing built yet) still detects launcher" \
  || fail "a plain run (no --variant, nothing built yet) still detects launcher -- got: $out"
has "$out" '690-caps13c-netadmin.*PASS' \
  && pass "the netadmin-requiring case is SELECTED and ATTEMPTED, not skipped" \
  || fail "the netadmin-requiring case is SELECTED and ATTEMPTED, not skipped -- got: $out"
has "$out" '695-caps13c-launcher.*PASS' \
  && pass "the launcher-requiring case is SELECTED and ATTEMPTED, not skipped" \
  || fail "the launcher-requiring case is SELECTED and ATTEMPTED, not skipped -- got: $out"
has "$out" 'SKIP' \
  && fail "no case should SKIP once its capability was actually detected -- got: $out" \
  || pass "neither case SKIPped (both capabilities were detected, not frozen absent)"
has "$out" 'undetermined' \
  && fail "a successful build must leave nothing undetermined -- got: $out" \
  || pass "a successful build leaves nothing undetermined (both probes actually ran)"
[[ "$rc" -eq 0 ]] \
  && pass "the PR-gate shape (--require security) exits clean once caps are actually probed" \
  || fail "the PR-gate shape (--require security) exits clean once caps are actually probed -- got rc=$rc"

# ── A test build leaves nothing in the home of whoever runs it ─────────────────
# build.sh notes each project that it builds an image for in ~/.ai-containers/image-projects.conf, by an
# id that needs the key beside it. A run built with the real HOME, which docker's context needs, so ten
# folders that were long gone stood in that list on a Mac (2026-12-31), and a machine that had no key got
# one. The runner names a place of its own for the two. Here a stand-in for build.sh makes them with the
# engine's own functions; its last word is the status of the build.
cat > "$CAPS13C_REPO/build.sh.records" <<EOF
#!/usr/bin/env bash
set -u
cd "\$(dirname "\$0")" || exit 9
source "$([[ -f "$REPO_DIR/sandbox-common.sh" ]] && printf %s "$REPO_DIR" || printf %s "$REPO_DIR/base")/sandbox-common.sh"
ai_containers_project_record "\$PWD"
touch "$CAPS13C_MARKERS/\${1:-\$IMAGE_NAME}"
: > allowlist-domains.txt; : > allowlist-cidrs.txt; : > allowlist-proxy-domains.txt
exit "\${BUILD_RC:-0}"
EOF
cp "$CAPS13C_REPO/build.sh" "$TMP/caps13c-build.sh"; cat "$CAPS13C_REPO/build.sh.records" > "$CAPS13C_REPO/build.sh"
for how in whole failed kept; do
  home="$TMP/home-$how" scratch="$TMP/records-$how" more=() build_rc=0; mkdir -p "$home"; rm -f "$CAPS13C_MARKERS"/*
  case "$how" in failed) build_rc=1 ;; kept) more=(--keep) ;; esac
  out="$(PATH="$CAPS13C_BIN:$PATH" HOME="$home" BUILD_RC="$build_rc" IT_CASES_DIR="$CAPS13C_REPO/tests/integration/cases" \
         IT_SCRATCH="$scratch" IT_IMAGE="records-image" bash "$CAPS13C_REPO/tests/integration/run.sh" "${more[@]}" 2>&1)"
  [[ -e "$CAPS13C_MARKERS/records-image" ]] || fail "records ($how): the premise: the runner built -- got: $out"
  [[ -z "$(find "$home" -name 'image-projects.conf' -o -name '*project-id.key*')" ]] \
    && pass "records ($how): a build of the runner leaves neither the list nor the key in the home folder" \
    || fail "records ($how): a build of the runner left in the home folder: $(cd "$home" && find . -type f | tr '\n' ' ')"
done
# By the path that build.sh has: a Mac's temporary folder is behind a link.
grep -qF -e "|$(cd "$CAPS13C_REPO" && pwd -P)" -e "|$(cd "$CAPS13C_REPO" && pwd)" "$scratch"/records/image-projects.conf 2>/dev/null \
  && pass "records: they are in the run's own scratch folder, which --keep keeps" || fail "records: not in the scratch folder: $(find "$scratch" -type f | head -5 | tr '\n' ' ')"
cat "$TMP/caps13c-build.sh" > "$CAPS13C_REPO/build.sh"; rm -f "$CAPS13C_REPO/build.sh.records" "$CAPS13C_MARKERS"/*

# ── IT_SOURCE_ONLY halts an EXECUTED run.sh too, not only a sourced one ────────
# The guard is a bare `return`, which only halts a SOURCED script. Executed, it
# fails and the old one-line form fell straight through into the sweep EXIT
# trap, the allowlist snapshot and a real image build — the I/O the guard's own
# comment says it exists to prevent — with the option-parsing loop skipped too,
# so the run would silently ignore every flag it was handed and still exit 0.
#
# No production path executes run.sh with the variable set. That is a
# convention, and this file's whole subject is the difference between a
# convention and a mechanism.
#
# Driven against the caps13c throwaway repo above (its own copy of run.sh, a
# stub build.sh that records what it "built", a stub docker) precisely BECAUSE
# the old behaviour is destructive: falling through touches the repo's
# allowlist files and forks build.sh, so the red demonstration has to happen
# somewhere disposable.
SO_MARKER_TAG="sourceonly-image"
out="$(PATH="$CAPS13C_BIN:$PATH" \
       IT_SOURCE_ONLY=1 \
       IT_CASES_DIR="$CAPS13C_REPO/tests/integration/cases" \
       IT_SCRATCH="$TMP/sourceonly-scratch" \
       IT_IMAGE="$SO_MARKER_TAG" \
       bash "$CAPS13C_REPO/tests/integration/run.sh" --require security 2>&1)"
rc=$?

[[ "$rc" -eq 2 ]] \
  && pass "an EXECUTED run.sh with IT_SOURCE_ONLY set exits 2, not 0" \
  || fail "an EXECUTED run.sh with IT_SOURCE_ONLY set exits 2, not 0 -- got rc=$rc, out: $out"
has "$out" 'IT_SOURCE_ONLY' \
  && pass "the refusal names IT_SOURCE_ONLY as the cause" \
  || fail "the refusal names IT_SOURCE_ONLY as the cause -- got: $out"
# The load-bearing one: a build marker proves the fall-through reached
# build_image() for real. Under the old guard this file exists.
[[ ! -e "$CAPS13C_MARKERS/$SO_MARKER_TAG" ]] \
  && pass "an executed IT_SOURCE_ONLY run builds no image (the guard's whole purpose)" \
  || fail "an executed IT_SOURCE_ONLY run builds no image -- build.sh ran for $SO_MARKER_TAG"
# Second, independent witness that execution stopped at the guard rather than
# merely failing later: detect_caps never printed its banner.
has "$out" 'capabilities:' \
  && fail "an executed IT_SOURCE_ONLY run must not reach capability detection -- got: $out" \
  || pass "an executed IT_SOURCE_ONLY run never reaches capability detection"

# And the other invocation mode is untouched: sourcing returns to the caller,
# which goes on to call the function it names. Every callfn.sh assertion above
# depends on that.
check "sourcing run.sh with IT_SOURCE_ONLY returns to the caller (the guard's supported mode)" \
  "reached" "$(bash "$TMP/callfn.sh" printf reached 2>/dev/null)"

# ── --dry-run previews a selection; --list deliberately does not ──────────────
# The containment guard (tests/test-layer-containment.sh) compares one layer's
# selection against another's. It asks run.sh what it WOULD select rather than
# reimplementing the selection logic, because a second copy would be right in
# this repo and quietly wrong in the fork.
#
# By this point in the file $CASES holds exactly its original 8 synthetic
# cases (010/020/030/040/050/060/070/080 — every case created later in this
# file was matched by its own `rm -f` before this point), of which 6 carry
# `fast`: a real proper subset, not an edge case of 0 or all.
all_n="$(IT_CASES_DIR="$CASES" bash "$RUN" --list 2>/dev/null | grep -cE '^[0-9]{3}-')"
dry_n="$(IT_CASES_DIR="$CASES" bash "$RUN" --dry-run --tags fast 2>/dev/null | grep -cE '^[0-9]{3}-')"
if [[ "$dry_n" -gt 0 && "$dry_n" -lt "$all_n" ]]; then
  pass "--dry-run --tags fast selects a proper subset ($dry_n of $all_n)"
else
  fail "--dry-run --tags fast selects a proper subset — got $dry_n of $all_n"
fi

# --list must NOT have changed: its whole-corpus contract is documented in usage().
list_tagged="$(IT_CASES_DIR="$CASES" bash "$RUN" --list --tags fast 2>/dev/null | grep -cE '^[0-9]{3}-')"
check "--list still ignores --tags (documented contract)" "$all_n" "$list_tagged"

# An empty selection is fatal, exactly as in a real run — the SAME guard
# (fatal_no_selection in run.sh), not a second copy of its "nothing ran" logic.
if IT_CASES_DIR="$CASES" bash "$RUN" --dry-run --tags no-such-tag >/dev/null 2>&1; then
  fail "--dry-run with an empty selection exits non-zero"
else
  pass "--dry-run with an empty selection exits non-zero"
fi

# ── A docker stub that fails EVERY call, unconditionally ──────────────────────
# Unlike $FAKE_BIN above (an allowlist that permits the specific calls a real
# --reuse-image run legitimately makes and only rejects the unexpected rest),
# this one must reject literally everything — network create, context
# inspect, build, the sweep EXIT trap's cleanup calls. --dry-run's contract is
# "touches no docker AT ALL", and an allowlist stub could let a real leak
# through silently if the leaked call happened to be one it permits.
DH_BIN_FAIL="$TMP/dh-bin-fail"; mkdir -p "$DH_BIN_FAIL"
cat > "$DH_BIN_FAIL/docker" <<'FAKE'
#!/usr/bin/env bash
printf 'dh-bin-fail: docker must not be called at all, got: %s\n' "$*" >&2
exit 1
FAKE
chmod +x "$DH_BIN_FAIL/docker"

# --dry-run must not build an image or start a container: with a docker that
# fails on every call, it must still succeed.
if PATH="$DH_BIN_FAIL:$PATH" IT_CASES_DIR="$CASES" bash "$RUN" --dry-run --tags fast >/dev/null 2>&1; then
  pass "--dry-run touches no docker"
else
  fail "--dry-run touches no docker — it invoked the daemon"
fi

# ── a failing assertion's CONTEXT must survive the failure report ────────────
# The report extracts assertion lines with `grep -E '^(PASS|FAIL|SKIP):'`, which
# by construction drops anything a helper prints UNDER its FAIL: — those lines
# are indented, so they do not start with the keyword. lib.sh's assert_runs is
# the case in point: on failure it prints `path:`, `shebang:` and `error:`,
# which is the whole of what identifies WHY a binary that is on PATH would not
# execute.
#
# Measured on the 2026-08-29 nightly: 700-agent-tools-install-restricted failed
# with "codex is present but FAILED TO RUN" and the artifact contained none of
# the three, so the run said what broke and could not say why. The `tail -40`
# below the extract does not rescue them either — by then the log's last lines
# are it_diagnose's ipset/capture dump, which is the same truncation defect the
# comments around that grep already describe for the assertions themselves.
#
# The filler here is what makes this test discriminating rather than decorative:
# with a SHORT log the tail alone would surface the context and the assertion
# would pass against the unfixed runner. 60 lines of trailing noise puts the
# context out of the tail's reach, so only the extract can carry it.
mkcase 090-ctx "security fast" "docker" '
echo "PASS: reached the check"
echo "FAIL: codex is present but FAILED TO RUN"
printf "     path:    /usr/local/bin/codex -> /home/u/.ai-tools/npm/bin/codex\n"
printf "     shebang: #!/usr/bin/env node\n"
printf "     error:   codex: symbol lookup error\n"
i=0; while [ $i -lt 60 ]; do echo "     ipset noise line $i"; i=$((i+1)); done
exit 1'
out="$(IT_FORCE_CAPS="docker netadmin dns" run_it --cases 090-ctx)"
# THE EXTRACT, NOT THE WHOLE OUTPUT, and computed BEFORE anything is concluded.
# These three assertions used to grep $out, which also contains the trailing
# diagnostics tail -- so they were red before the fix only because the 60 filler
# lines happened to push the context past that tail's window. Raise the tail and
# they go green against unfixed code, which makes them assertions about a size
# rather than about the report. The marker is matched WITHOUT its line count for
# the same reason: hardcoding "last 40 lines" means changing the tail silently
# turns $extract into the entire output and every check below it vacuous.
extract="$(printf '%s\n' "$out" | sed -n '1,/diagnostics (last /p')"
for label in "path:" "shebang:" "error:"; do
  if has "$extract" "$label"; then
    pass "a failing assertion's '$label' context reaches the failure report"
  else
    fail "a failing assertion's '$label' context reaches the failure report — it was filtered out"
  fi
done
# The context must not cost the assertion lines their guaranteed place.
has "$out" 'FAIL: codex is present but FAILED TO RUN' \
  && pass "the FAIL assertion itself still reaches the report" \
  || fail "the FAIL assertion itself still reaches the report"
has "$out" 'PASS: reached the check' \
  && pass "PASS: lines still reach the report" \
  || fail "PASS: lines still reach the report"
# Unbounded context would recreate the dump this report is sized against: the
# 60 filler lines are indented exactly like real context, so a fix that prints
# every indented line after a FAIL swallows the whole trailing dump into the
# extract. Counted in the EXTRACT SECTION ALONE — everything before the
# "diagnostics (last 40 lines)" marker — because the tail below that marker
# prints ~40 filler lines BY DESIGN, and counting the whole output would score
# that intended behaviour as a regression.
noise="$(printf '%s' "$extract" | grep -c 'ipset noise line')"
if [[ "$noise" -le 8 ]]; then
  pass "context after a FAIL line is bounded ($noise filler line(s) in the extract)"
else
  fail "context after a FAIL line is bounded — $noise filler line(s) leaked into the extract"
fi
rm -f "$CASES/090-ctx.sh"

# ── an UNINDENTED line mid-context must not end the context ──────────────────
# The producer this extract exists for is it_assert_runs, which prints FAIL:,
# then the output of a `docker exec ... 2>&1`, then its own `error:` line. When
# the container is dead docker writes `Error response from daemon: ...` to that
# stream UNINDENTED, landing between the FAIL: and the error: line -- so a rule
# that ended the context at the first unindented line dropped the one line
# carrying the reason, in exactly the situation a reader most needs it.
#
# The filler is here for the same purpose as in 090-ctx: without it the trailing
# tail would surface the error: line anyway and this would assert nothing.
mkcase 091-ctx-gap "security fast" "docker" '
echo "PASS: reached the check"
echo "FAIL: codex is present but FAILED TO RUN"
printf "     path:    /usr/local/bin/codex -> /home/u/.ai-tools/npm/bin/codex\n"
echo "Error response from daemon: container abc is not running"
printf "     error:   codex: symbol lookup error\n"
i=0; while [ $i -lt 60 ]; do echo "     ipset noise line $i"; i=$((i+1)); done
exit 1'
gap_out="$(IT_FORCE_CAPS="docker netadmin dns" run_it --cases 091-ctx-gap)"
gap_extract="$(printf '%s\n' "$gap_out" | sed -n '1,/diagnostics (last /p')"
has "$gap_extract" 'path:' \
  && pass "context before an unindented interloper still reaches the report" \
  || fail "context before an unindented interloper still reaches the report"
has "$gap_extract" 'error:   codex: symbol lookup error' \
  && pass "context AFTER an unindented interloper reaches it too" \
  || fail "context AFTER an unindented interloper reaches it too — the daemon error ended the context and took the reason with it"
# Still bounded: dropping the reset must not turn the cap into the only thing
# standing between the extract and a case's whole trailing dump.
gap_noise="$(printf '%s' "$gap_extract" | grep -c 'ipset noise line')"
if [[ "$gap_noise" -le 8 ]]; then
  pass "  … and the context is still bounded ($gap_noise filler line(s))"
else
  fail "  … and the context is still bounded — $gap_noise filler line(s) leaked in"
fi
rm -f "$CASES/091-ctx-gap.sh"

# ── it_remove_scratch: the sweep must be able to remove what ROOT left ────────
# A case's container runs as root, and `docker exec` defaults to root too, so a
# root-owned DIRECTORY can appear inside $IT_SCRATCH — which is bind-mounted
# from the host and swept by the non-root user who launched the run. Unlinking
# a file needs write permission on its PARENT, so one such directory makes its
# whole subtree unremovable: `rm -rf` prints "Permission denied" per entry,
# leaves everything above it on disk, and the run still exits 0. Measured on
# 2026-08-29: case 700 execs `graphify --version` as root, CPython writes
# `__pycache__/` as root into the uid-1000 group tree, and two such directories
# survived every sweep.
#
# The failure is invisible on macOS — Docker's file-sharing layer never gives
# the container the host's uid — and free in CI, where the whole VM is
# discarded. A Linux host is the first place it can be seen at all, which is
# why it went unnoticed until this repo was run on one.
#
# The stuck tree here is simulated with `chmod 500` rather than a real
# root-owned directory: it is the same SHAPE (a directory whose contents this
# uid cannot unlink) and it needs no root, so this stays a hermetic test.
RS_LOG="$TMP/rs-docker.log"

mk_stuck() {   # <dir> — a tree whose inner directory blocks its own removal
  mkdir -p "$1/pkg/__pycache__"
  echo bytecode > "$1/pkg/__pycache__/a.pyc"
  chmod 500 "$1/pkg/__pycache__"
}
# The scratch dirs outlive an assertion when the fix is absent, and the EXIT
# trap's `rm -rf "$TMP"` cannot clear them either — so unstick them by hand.
unstick() { chmod -R u+rwX "$1" 2>/dev/null || true; }

# A docker that RECORDS every call and repairs the tree, standing in for what a
# real root container achieves by handing ownership back.
RS_BIN_OK="$TMP/rs-bin-ok"; mkdir -p "$RS_BIN_OK"
cat > "$RS_BIN_OK/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RS_LOG"
# Mimic the real escalation's EFFECT: whatever it was asked to do to the
# mounted directory, the tree is this uid's to delete afterwards.
for a in "$@"; do
  case "$a" in
    *:/scratch) chmod -R u+rwX "${a%%:*}" 2>/dev/null ;;
  esac
done
exit 0
FAKE
chmod +x "$RS_BIN_OK/docker"

# A docker that records and does nothing — the image is gone, or the daemon is
# unreachable. The function must still not be fatal.
RS_BIN_NOOP="$TMP/rs-bin-noop"; mkdir -p "$RS_BIN_NOOP"
cat > "$RS_BIN_NOOP/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RS_LOG"
exit 1
FAKE
chmod +x "$RS_BIN_NOOP/docker"

# 1. An ordinary tree: removed, and NO container is started for it. Without
#    this, a fix that shells out to docker on every sweep would pass the two
#    below while adding a container run to every green run.
: > "$RS_LOG"
RS_PLAIN="$TMP/rs-plain"; mkdir -p "$RS_PLAIN/a/b"; echo x > "$RS_PLAIN/a/b/f"
RS_LOG="$RS_LOG" PATH="$RS_BIN_OK:$PATH" "$TMP/callfn.sh" it_remove_scratch "$RS_PLAIN" >/dev/null 2>&1
check "it_remove_scratch returns 0 when plain rm -rf suffices" "0" "$?"
if [[ ! -e "$RS_PLAIN" ]]; then
  pass "it_remove_scratch removes an ordinary scratch tree"
else
  fail "it_remove_scratch removes an ordinary scratch tree"
fi
if [[ ! -s "$RS_LOG" ]]; then
  pass "it_remove_scratch starts no container when plain rm -rf suffices"
else
  fail "it_remove_scratch starts no container when plain rm -rf suffices — got: $(tr '\n' ';' < "$RS_LOG")"
fi

# 1b. On a Mac a launch locks files, which nobody can remove then: the locks go first, with the tree still there.
#     Elsewhere there is no such program, and nobody asks for it. (A function can have a whole path for its name.)
for how in darwin24 linux-gnu; do
  RS_LOCKED="$TMP/rs-locked"; mkdir -p "$RS_LOCKED/a"; echo x > "$RS_LOCKED/a/f"
  rs_out="$(PATH="$RS_BIN_NOOP:$PATH" RS_LOG="$RS_LOG" IT_SOURCE_ONLY=1 IT_IMAGE=ai-sandbox-it bash -c '
    source "$1" >/dev/null 2>&1; set +eu; trap - EXIT; OSTYPE="$2"
    /usr/bin/chflags() { printf "%s, and it is %s; " "$*" "$([[ -e "$3/a/f" ]] && echo there || echo gone)"; }
    it_remove_scratch "$3"; echo "rc $?"' _ "$RUNNER" "$how" "$RS_LOCKED")"
  want="rc 0"; [[ "$how" != darwin* ]] || want="-R nouchg $RS_LOCKED, and it is there; rc 0"
  check "it_remove_scratch ($how): the locks of a Mac come off before the tree is removed, and there alone" "$want" "$rs_out"
  [[ ! -e "$RS_LOCKED" ]] && pass "  … and the tree is gone" || { fail "  … and the tree is gone"; rm -rf "$RS_LOCKED"; }
done

# The two blocks below need a NON-ROOT uid and say so rather than running
# vacuously. `chmod` does not constrain uid 0: as root the "stuck" tree is
# removed by the very first `rm -rf`, the escalation never runs, and the
# assertions either fail or — worse — pass having observed nothing. There is no
# root-proof substitute: the immutable attribute would need
# CAP_LINUX_IMMUTABLE, which is not in Docker's default capability set.
#
# So they run wherever this suite runs as a normal user — every developer host,
# CI's `suite` and `suite-symlinked-tmp` arms — and skip in the one arm that is
# root, `suite-floor`, which runs inside a container where actions/checkout has
# already made the whole tree root-owned.
#
# THE SKIP: LINE IS NOT VISIBLE IN CI, and this comment used to imply it was.
# run-all.sh gives PASS precedence over SKIP, so a file that also prints real
# PASS lines reports as a PASS with its assertion count and the SKIP: line stays
# in the per-test log — which is deleted, and which hermetic-checks.yml does not
# ask for anyway (it runs run-all.sh with no -v). The only signal that reaches a
# reader is the assertion count differing between arms, and nothing compares
# those. Legible in a LOCAL verbose run; silent in the arm where it actually
# fires. Said plainly here because the alternative is a reader trusting a
# visibility that does not exist.
if [[ "$(id -u)" -eq 0 ]]; then
  printf 'SKIP: the stuck-tree assertions need a non-root uid — chmod does not constrain root\n'
else

# 2. A stuck tree: the escalation runs, is scoped to THAT directory, and the
#    tree is gone afterwards.
: > "$RS_LOG"
RS_STUCK="$TMP/rs-stuck"; mk_stuck "$RS_STUCK"
RS_LOG="$RS_LOG" PATH="$RS_BIN_OK:$PATH" "$TMP/callfn.sh" it_remove_scratch "$RS_STUCK" >/dev/null 2>&1
check "it_remove_scratch returns 0 when the escalation removes the tree" "0" "$?"
if [[ ! -e "$RS_STUCK" ]]; then
  pass "it_remove_scratch removes a tree a plain rm -rf cannot"
else
  fail "it_remove_scratch removes a tree a plain rm -rf cannot — $RS_STUCK survived"
fi
if grep -q -- "$RS_STUCK:/scratch" "$RS_LOG" 2>/dev/null; then
  pass "the escalation mounts exactly the scratch dir it was given"
else
  fail "the escalation mounts exactly the scratch dir it was given — got: $(tr '\n' ';' < "$RS_LOG")"
fi
unstick "$RS_STUCK"

# 3. The escalation itself fails (no image, no daemon). Never fatal — a sweep
#    that aborts the script would lose the exit status the whole run is FOR —
#    but it must SAY the path, because silence here is a leak nobody can find.
: > "$RS_LOG"
RS_LOUD="$TMP/rs-loud"; mk_stuck "$RS_LOUD"
rs_out="$(RS_LOG="$RS_LOG" PATH="$RS_BIN_NOOP:$PATH" "$TMP/callfn.sh" it_remove_scratch "$RS_LOUD" 2>&1)"; rs_rc=$?
if [[ "$rs_rc" -eq 0 ]]; then
  pass "it_remove_scratch is non-fatal when the escalation fails"
else
  fail "it_remove_scratch is non-fatal when the escalation fails — exited $rs_rc"
fi
if grep -qF "$RS_LOUD" <<<"$rs_out"; then
  pass "an unremovable scratch dir is reported by path"
else
  fail "an unremovable scratch dir is reported by path — said: $rs_out"
fi
unstick "$RS_LOUD"

fi   # non-root only

# ── it_reclaim_scratch: ownership has to come back BEFORE the image goes ──────
# The variant loop discards each non-default image as soon as its cases are
# done, so by sweep() time a `--variant agents` run — how nightly invokes the
# packages tier — has no image left to start the recovery container from. The
# reclaim therefore runs inside the loop, against the variant's own image,
# while it still exists.
: > "$RS_LOG"
RS_KEEP="$TMP/rs-keep"; mkdir -p "$RS_KEEP/x"; echo y > "$RS_KEEP/x/f"
RS_LOG="$RS_LOG" PATH="$RS_BIN_OK:$PATH" \
  "$TMP/callfn.sh" it_reclaim_scratch fake-variant-img "$RS_KEEP" >/dev/null 2>&1
if grep -q -- "--entrypoint chown fake-variant-img" "$RS_LOG" 2>/dev/null; then
  pass "it_reclaim_scratch chowns through the image it is handed"
else
  fail "it_reclaim_scratch chowns through the image it is handed — got: $(tr '\n' ';' < "$RS_LOG")"
fi
# An OVER-FIX guard, not evidence the fix works: it holds against the unfixed
# runner too, because a function that does not exist deletes nothing either. It
# earns its place by pinning "reclaim ≠ remove" — a later edit that made this
# function tear the tree down would be caught here and nowhere else — but read
# it as a bound on the fix's blast radius, not as coverage of the defect. The
# discriminating assertion for that is the one directly above.
if [[ -f "$RS_KEEP/x/f" ]]; then
  pass "it_reclaim_scratch leaves the scratch tree in place"
else
  fail "it_reclaim_scratch leaves the scratch tree in place — it deleted something"
fi
# Non-fatal: this runs mid-loop, where a failure must not take the run with it.
if RS_LOG="$RS_LOG" PATH="$RS_BIN_NOOP:$PATH" \
     "$TMP/callfn.sh" it_reclaim_scratch fake-variant-img "$RS_KEEP" >/dev/null 2>&1; then
  pass "it_reclaim_scratch is non-fatal when docker fails"
else
  fail "it_reclaim_scratch is non-fatal when docker fails"
fi

# ── SELinux daemons: the harness's own containers decide as sandbox.sh does ───
# On an SELinux daemon a labelled container cannot make the kernel load the
# ipset/NFLOG modules and reads no host bind mount (AGENTS.md "SELinux
# daemons"). probe_netadmin would report netadmin absent and the reclaim chown
# would be refused: the whole security tier SKIPs on a host where the product
# works. Both must pass what sandbox-common.sh: `selinux_security_opt()` prints,
# and the cases get it from run.sh as IT_SELINUX_OPT.
SE_SELINUX='["name=seccomp,profile=builtin","name=selinux","name=cgroupns"]'
SE_APPARMOR='["name=apparmor","name=seccomp,profile=builtin","name=cgroupns"]'
SE_LOG="$TMP/se-docker.log"
SE_BIN="$TMP/se-bin"; mkdir -p "$SE_BIN"
cat > "$SE_BIN/docker" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
  info) printf '%s\n' "$SE_SECURITY_OPTIONS" ;;
  run)  printf '%s\n' "$*" >> "$SE_LOG" ;;
esac
exit 0
FAKE
chmod +x "$SE_BIN/docker"
se_call() {  # $1=SecurityOptions JSON, rest=function + args → its docker runs in $SE_LOG
  local opts="$1"; shift
  : > "$SE_LOG"
  SE_LOG="$SE_LOG" SE_SECURITY_OPTIONS="$opts" PATH="$SE_BIN:$PATH" \
    "$TMP/callfn.sh" "$@" >/dev/null 2>&1
}

se_call "$SE_SELINUX" probe_netadmin
if grep -q -- '--security-opt=label=disable' "$SE_LOG"; then
  pass "probe_netadmin on an SELinux daemon runs unconfined, as the restricted sandbox does"
else
  fail "probe_netadmin on an SELinux daemon runs unconfined — got: $(tr '\n' ';' < "$SE_LOG")"
fi
se_call "$SE_APPARMOR" probe_netadmin
if grep -q -- 'run ' "$SE_LOG" && ! grep -q -- 'label=disable' "$SE_LOG"; then
  pass "probe_netadmin elsewhere keeps the daemon's confinement"
else
  fail "probe_netadmin elsewhere keeps the daemon's confinement — got: $(tr '\n' ';' < "$SE_LOG")"
fi
# The harness decides at auto whatever the developer exported: lib.sh clears
# SELINUX_LABEL before every case, so the launcher's own containers decide at
# auto, and a probe deciding differently would report on a container the cases
# never start.
SELINUX_LABEL=keep se_call "$SE_SELINUX" probe_netadmin
if grep -q -- '--security-opt=label=disable' "$SE_LOG"; then
  pass "an exported SELINUX_LABEL=keep does not change the harness's decision"
else
  fail "an exported SELINUX_LABEL=keep does not change the harness's decision — got: $(tr '\n' ';' < "$SE_LOG")"
fi
SELINUX_LABEL=disable se_call "$SE_APPARMOR" probe_netadmin
if grep -q -- 'run ' "$SE_LOG" && ! grep -q -- 'label=disable' "$SE_LOG"; then
  pass "an exported SELINUX_LABEL=disable does not change it either"
else
  fail "an exported SELINUX_LABEL=disable does not change it either — got: $(tr '\n' ';' < "$SE_LOG")"
fi
se_call "$SE_SELINUX" it_reclaim_scratch fake-variant-img "$RS_KEEP"
if grep -q -- '--security-opt=label=disable .*--entrypoint chown fake-variant-img' "$SE_LOG"; then
  pass "it_reclaim_scratch on an SELinux daemon can chown the scratch bind mount"
else
  fail "it_reclaim_scratch on an SELinux daemon can chown the scratch bind mount — got: $(tr '\n' ';' < "$SE_LOG")"
fi

# What the cases see. lib.sh's sandbox_up/dns_up and case 460 read it.
SE_CASES="$TMP/se-cases"; mkdir -p "$SE_CASES"
cat > "$SE_CASES/010-se.sh" <<'EOF'
#!/usr/bin/env bash
# summary:  synthetic: what IT_SELINUX_OPT a case receives
# tags:     harness fast
# requires: docker
printf 'PASS: opt=[%s]\n' "${IT_SELINUX_OPT-unset}"
EOF
se_run() {  # $1=SecurityOptions JSON → run.sh's combined output
  PATH="$FAKE_BIN:$PATH" IT_CASES_DIR="$SE_CASES" IT_SCRATCH="$TMP/se-scratch" \
    IT_FORCE_CAPS=docker FAKE_SECURITY_OPTIONS="$1" \
    bash "$RUN" --reuse-image --image fake-img -v 2>&1
}
out="$(se_run "$SE_SELINUX")"
if grep -qF 'opt=[--security-opt=label=disable]' <<<"$out"; then
  pass "a case on an SELinux daemon receives IT_SELINUX_OPT"
else
  fail "a case on an SELinux daemon receives IT_SELINUX_OPT — got: $(grep 'opt=' <<<"$out")"
fi
out="$(se_run "$SE_APPARMOR")"
if grep -qF 'opt=[]' <<<"$out"; then
  pass "a case elsewhere receives an empty IT_SELINUX_OPT"
else
  fail "a case elsewhere receives an empty IT_SELINUX_OPT — got: $(grep 'opt=' <<<"$out")"
fi


# ── fatal_no_selection names what narrowed the selection to nothing ──────────
out="$(IT_FORCE_CAPS="docker" run_it --tags no-such-tag)"
has "$out" 'selection was --tags "no-such-tag"' \
  && pass "an empty selection by --tags names the tags" \
  || fail "an empty selection by --tags names the tags -- got: $out"
has "$out" 'narrowed it further' \
  && fail "an empty selection with no --variant does not blame --variant -- got: $out" \
  || pass "an empty selection with no --variant does not blame --variant"
has "$out" 'no case files found' \
  && fail "an empty selection from a corpus that has cases does not say there are none -- got: $out" \
  || pass "an empty selection from a corpus that has cases does not say there are none"
check "an empty selection exits 1" "1" "$(rc_of "$out")"

out="$(IT_FORCE_CAPS="docker" run_it --variant android)"   # the corpus has no android case
has "$out" 'variant "android" narrowed it further' \
  && pass "an empty selection by --variant names the variant" \
  || fail "an empty selection by --variant names the variant -- got: $out"
has "$out" 'selection was --tags' \
  && fail "an empty selection with no --tags or --exclude does not blame them -- got: $out" \
  || pass "an empty selection with no --tags or --exclude does not blame them"

mkdir -p "$TMP/no-cases"
out="$(PATH="$FAKE_BIN:$PATH" IT_CASES_DIR="$TMP/no-cases" IT_SCRATCH="$TMP/scratch" IT_FORCE_CAPS="docker" \
       bash "$RUN" --reuse-image --image fake-img 2>&1)"
grep -qF -- "no case files found in $TMP/no-cases" <<<"$out" \
  && pass "an empty corpus is named as one" \
  || fail "an empty corpus is named as one -- got: $out"

# ── A run where every case passes prints no failure report and no lists ───────
out="$(IT_FORCE_CAPS="docker" run_it --cases 010-alpha)"
has "$out" '^failing:' \
  && fail "a run with no failing case prints no failing: line -- got: $out" \
  || pass "a run with no failing case prints no failing: line"
has "$out" '^skipped:' \
  && fail "a run with no skipped case prints no skipped: line -- got: $out" \
  || pass "a run with no skipped case prints no skipped: line"
has "$out" '── diagnostics' \
  && fail "a passing case gets no failure report -- got: $out" \
  || pass "a passing case gets no failure report"

# ── Failure context is what follows a FAIL line, never a PASS line ────────────
# The indented line follows the PASS line and lies more than 40 lines before
# the end of the log, so the diagnostics tail does not show it either.
mkcase 102-ctx-after-pass "security fast" "docker" '
echo "PASS: early check"
printf "     indented-after-pass-marker\n"
echo "FAIL: later check"
i=0; while [ $i -lt 60 ]; do echo "filler line $i"; i=$((i+1)); done
exit 1'
out="$(IT_FORCE_CAPS="docker" run_it --cases 102-ctx-after-pass)"
has "$out" '102-ctx-after-pass.*FAIL' \
  && pass "the case with a PASS line and then a FAIL line is reported FAIL" \
  || fail "the case with a PASS line and then a FAIL line is reported FAIL -- got: $out"
has "$out" 'indented-after-pass-marker' \
  && fail "an indented line after a PASS line is not shown as failure context -- got: $out" \
  || pass "an indented line after a PASS line is not shown as failure context"
rm -f "$CASES/102-ctx-after-pass.sh"

# ── IT_DOCKER_HOST: from DOCKER_HOST when unset, kept when set (even empty) ───
DH_CASES="$TMP/dh-cases"; mkdir -p "$DH_CASES"
cat > "$DH_CASES/010-dh.sh" <<'DH_CASE_EOF'
#!/usr/bin/env bash
# summary:  synthetic: what IT_DOCKER_HOST a case receives
# tags:     harness fast
# requires: docker
printf 'PASS: host=[%s]\n' "${IT_DOCKER_HOST-unset}"
DH_CASE_EOF
dh_run() {  # VAR=value… → run.sh's combined output
  env -u IT_DOCKER_HOST DOCKER_HOST=tcp://dh-test:2375 PATH="$FAKE_BIN:$PATH" IT_CASES_DIR="$DH_CASES" \
    IT_SCRATCH="$TMP/dh-scratch" IT_FORCE_CAPS=docker "$@" bash "$RUN" --reuse-image --image fake-img -v 2>&1
}
out="$(dh_run)"
grep -qF 'host=[tcp://dh-test:2375]' <<<"$out" \
  && pass "an unset IT_DOCKER_HOST is taken from DOCKER_HOST" \
  || fail "an unset IT_DOCKER_HOST is taken from DOCKER_HOST -- got: $(grep 'host=' <<<"$out")"
out="$(dh_run IT_DOCKER_HOST=)"
grep -qF 'host=[]' <<<"$out" \
  && pass "an IT_DOCKER_HOST set to nothing stays empty, not taken from DOCKER_HOST" \
  || fail "an IT_DOCKER_HOST set to nothing stays empty, not taken from DOCKER_HOST -- got: $(grep 'host=' <<<"$out")"

# ── run.sh's helpers, sourced one by one ──────────────────────────────────────
out="$(bash -c "IT_SOURCE_ONLY=1; . '$RUNNER'; echo \"rc=\$?\"" 2>&1)"
check "sourcing run.sh with IT_SOURCE_ONLY set returns 0" "rc=0" "$out"

out="$(IT_SCRATCH="$TMP/f1-scratch" bash "$TMP/callfn.sh" build_image no-such-variant 2>&1; printf '\nRC=%s\n' "$?")"
has "$out" "unknown image variant 'no-such-variant'" \
  && pass "build_image names an unknown variant" \
  || fail "build_image names an unknown variant -- got: $out"
check "build_image of an unknown variant returns 1" "1" "$(rc_of "$out")"

out="$(bash -c "export IT_SOURCE_ONLY=1 IT_SCRATCH='$TMP/f1-scratch'; . '$RUNNER'
  build_image() { echo built >> '$TMP/evb.log'; return 1; }
  ensure_variant_built agents; r1=\$?
  ensure_variant_built agents; r2=\$?
  printf '%s %s %s\n' \"\$r1\" \"\$r2\" \"\$(wc -l < '$TMP/evb.log' | tr -d ' ')\"" 2>&1)"
check "a variant whose build failed is reported failed each time, and built once" "1 1 1" "$out"

: > "$TMP/scratch-is-a-file"
bash "$TMP/callfn.sh" it_remove_scratch "$TMP/scratch-is-a-file" >/dev/null 2>&1
check "it_remove_scratch returns 0 for a path that is no directory" "0" "$?"
[[ -f "$TMP/scratch-is-a-file" ]] \
  && pass "it_remove_scratch leaves a path that is no directory alone" \
  || fail "it_remove_scratch leaves a path that is no directory alone -- it was removed"

mkdir -p "$TMP/reclaim-dir"; : > "$TMP/reclaim-file"; : > "$TMP/reclaim.log"
PATH="$FAKE_BIN:$PATH" FAKE_DOCKER_LOG="$TMP/reclaim.log" \
  bash "$TMP/callfn.sh" it_reclaim_scratch "" "$TMP/reclaim-dir" >/dev/null 2>&1
check "it_reclaim_scratch returns 0 when it has no image to run" "0" "$?"
PATH="$FAKE_BIN:$PATH" FAKE_DOCKER_LOG="$TMP/reclaim.log" \
  bash "$TMP/callfn.sh" it_reclaim_scratch reclaim-img "$TMP/reclaim-file" >/dev/null 2>&1
check "it_reclaim_scratch starts no container without an image, or for a path that is no directory" \
  "0" "$(wc -l < "$TMP/reclaim.log" | tr -d ' ')"
PATH="$FAKE_BIN:$PATH" FAKE_DOCKER_LOG="$TMP/reclaim.log" \
  bash "$TMP/callfn.sh" it_reclaim_scratch reclaim-img "$TMP/reclaim-dir" >/dev/null 2>&1
grep -qF -- "$TMP/reclaim-dir:/scratch" "$TMP/reclaim.log" && grep -q ' reclaim-img ' "$TMP/reclaim.log" \
  && pass "it_reclaim_scratch with an image and a directory runs that image on that directory" \
  || fail "it_reclaim_scratch with an image and a directory runs that image on that directory -- got: $(cat "$TMP/reclaim.log")"

# An unforced `external` is the probe's answer alone, even once the caps list
# names it (--list-caps appends it there after asking the probe).
NOCURL_OK="$TMP/bin-curl-fails"; mkdir -p "$NOCURL_OK"
printf '#!/bin/sh\nexit 7\n' > "$NOCURL_OK/curl"; chmod +x "$NOCURL_OK/curl"
out="$(PATH="$NOCURL_OK:$PATH" bash -c "export IT_SOURCE_ONLY=1; . '$RUNNER'
  _caps=' docker external '; _caps_forced=0
  have_cap external; echo \"rc=\$?\"" 2>&1)"
check "an unforced external is unavailable when the probe fails, whatever the caps list says" "rc=1" "$out"

# ── Capability detection, unforced, against a fake daemon ─────────────────────
# Each knob below makes one probe fail. The netadmin probe's script runs on the
# host, with fake ipset/iptables first on PATH; the launcher probe's container
# is never started (the fake answers its liveness check instead).
CAPS_BIN="$TMP/bin-caps"; mkdir -p "$CAPS_BIN"
cat > "$CAPS_BIN/docker" <<'CAPS_DOCKER_EOF'
#!/usr/bin/env bash
case "$1" in
  info)    exit 0 ;;
  network) [[ "${2:-}" == create ]] && exit "${CAPS_NET:-0}"; exit 0 ;;
  image)   [[ "${3:-}" == caps-dns-img ]] && exit "${CAPS_DNS_CACHED:-1}"; exit 0 ;;
  pull)    exit "${CAPS_PULL:-0}" ;;
  run)     prev=""; ep=""
           for a in "$@"; do [[ "$prev" == --entrypoint ]] && ep="$a"; prev="$a"; done
           [[ "$ep" == bash ]] && exec bash -c "${@: -1}"
           exit 0 ;;
  inspect) echo true; exit 0 ;;
  *)       exit 0 ;;
esac
CAPS_DOCKER_EOF
printf '#!/bin/sh\nexit "${CAPS_IPSET:-0}"\n' > "$CAPS_BIN/ipset"
cat > "$CAPS_BIN/iptables" <<'CAPS_IPT_EOF'
#!/bin/sh
case "$*" in
  *--match-set*) exit "${CAPS_IPT_SET:-0}" ;;
  *NFLOG*)       exit "${CAPS_IPT_NFLOG:-0}" ;;
esac
exit 0
CAPS_IPT_EOF
printf '#!/bin/sh\nexit "${CAPS_CURL:-0}"\n' > "$CAPS_BIN/curl"
chmod +x "$CAPS_BIN/docker" "$CAPS_BIN/ipset" "$CAPS_BIN/iptables" "$CAPS_BIN/curl"
# A docker found on PATH by a bare name, not in the current directory.
ln -s "$CAPS_BIN/docker" "$CAPS_BIN/caps-real-docker"
LN_FAILS_BIN="$TMP/bin-ln-fails"; mkdir -p "$LN_FAILS_BIN"
printf '#!/bin/sh\nexit 1\n' > "$LN_FAILS_BIN/ln"; chmod +x "$LN_FAILS_BIN/ln"
: > "$TMP/docker-not-executable"
NOSHIM_REPO="$TMP/noshim-repo"; mkdir -p "$NOSHIM_REPO/tests/integration"
cp "$RUN" "$NOSHIM_REPO/tests/integration/run.sh"
: > "$NOSHIM_REPO/build.sh"
printf 'selinux_security_opt() { :; }\n' > "$NOSHIM_REPO/sandbox-common.sh"
mkdir -p "$TMP/caps-home"
caps_run() {  # [VAR=value…] → run.sh --list-caps's capabilities line
  local runner="$RUN"
  [[ "${1:-}" == --noshim ]] && { runner="$NOSHIM_REPO/tests/integration/run.sh"; shift; }
  env -u IT_FORCE_CAPS -u DOCKER_HOST PATH="$CAPS_BIN:$PATH" HOME="$TMP/caps-home" \
    IT_SCRATCH="$TMP/caps-scratch" IT_DNS_IMAGE=caps-dns-img IT_REAL_DOCKER="$CAPS_BIN/docker" \
    "$@" bash "$runner" --list-caps 2>&1 | grep '^capabilities:'
}
caps_has() {  # $1=label $2=capabilities line $3=capability $4=yes|no
  if [[ "$2" == *" $3 "* ]]; then
    [[ "$4" == yes ]] && pass "$1" || fail "$1 -- got: $2"
  else
    [[ "$4" == no ]] && pass "$1" || fail "$1 -- got: $2"
  fi
}
line="$(caps_run)"
caps_has "a daemon that can make a network has sidecar"             "$line" sidecar  yes
caps_has "a DNS image that is not cached but can be pulled gives dns" "$line" dns      yes
caps_has "a container where ipset and both iptables rules work has netadmin" "$line" netadmin yes
caps_has "a launcher container that stays up gives launcher"        "$line" launcher yes
caps_has "a host that reaches the internet has external"            "$line" external yes

line="$(caps_run CAPS_IPSET=1 CAPS_NET=1 CAPS_CURL=1 PATH="$LN_FAILS_BIN:$CAPS_BIN:$PATH")"
caps_has "no netadmin where ipset fails"                       "$line" netadmin no
caps_has "no launcher where the shim cannot be linked"         "$line" launcher no
caps_has "no sidecar where no network can be made"             "$line" sidecar  no
caps_has "no external where the host cannot reach the internet" "$line" external no
caps_has "  docker is still found where ipset, the network and curl fail" "$line" docker yes

line="$(caps_run CAPS_IPT_SET=1 IT_REAL_DOCKER=caps-real-docker)"
caps_has "no netadmin where the ipset match rule fails"        "$line" netadmin no
caps_has "no launcher where IT_REAL_DOCKER is a bare name, not an executable path" "$line" launcher no
caps_has "  docker is still found where the ipset match rule fails" "$line" docker yes

line="$(caps_run CAPS_IPT_NFLOG=1 TMPDIR="$TMP/no-such-tmpdir")"
caps_has "no netadmin where the NFLOG rule fails"              "$line" netadmin no
caps_has "no launcher where no temporary directory can be made" "$line" launcher no
caps_has "  docker is still found where the NFLOG rule fails" "$line" docker yes

line="$(caps_run IT_REAL_DOCKER="$TMP/docker-not-executable")"
caps_has "no launcher where IT_REAL_DOCKER is not executable"  "$line" launcher no
caps_has "  docker is still found where IT_REAL_DOCKER is not executable" "$line" docker yes

line="$(caps_run --noshim)"
caps_has "no launcher where the docker shim is missing"        "$line" launcher no
caps_has "  docker is still found where the docker shim is missing" "$line" docker yes

# ── A built run, end to end, in a fake repository ─────────────────────────────
# build.sh is a stub that records each image and writes GENERATED-<image> over
# the three allowlists, as the real one regenerates them; run.sh is the one
# under test, and minimal-conf.sh the real one. The fake docker records every
# call and lists one container, volume and network for sweep to remove.
F4_REPO="$TMP/f4-repo"; mkdir -p "$F4_REPO/tests/integration"
cp "$RUN" "$F4_REPO/tests/integration/run.sh"
cp "$REPO_DIR/tests/integration/minimal-conf.sh" "$F4_REPO/tests/integration/minimal-conf.sh"
# A conf of its own, as CAPS13C's: sandbox.conf is not at the root in the
# mgd-ai-containers layout, and minimal-conf.sh adds any key a variant sets.
printf 'copilot=ON\nnode=22\nruby=\n' > "$F4_REPO/sandbox.conf"
printf 'selinux_security_opt() { :; }\n' > "$F4_REPO/sandbox-common.sh"
for f in allowlist-domains.txt allowlist-cidrs.txt allowlist-proxy-domains.txt; do
  printf 'ORIGINAL %s\n' "$f" > "$F4_REPO/$f"
done
cat > "$F4_REPO/build.sh" <<F4_BUILD_EOF
#!/usr/bin/env bash
img="\${1:-\$IMAGE_NAME}"
printf '%s\n' "\$img" >> "$TMP/f4-built.log"
[[ "\$img" == "\${F4_FAIL_IMAGE:-}" ]] && { echo "stub build failed for \$img"; exit 1; }
for f in allowlist-domains.txt allowlist-cidrs.txt allowlist-proxy-domains.txt; do
  printf 'GENERATED-%s\n' "\$img" > "\$f"
done
exit 0
F4_BUILD_EOF
chmod +x "$F4_REPO/build.sh"
F4_BIN="$TMP/bin-f4"; mkdir -p "$F4_BIN"
cat > "$F4_BIN/docker" <<'F4_DOCKER_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${F4_DOCKER_LOG:-/dev/null}"
case "$1 ${2:-}" in
  "ps -aq")          echo f4-container ;;
  "volume ls")       echo f4-volume ;;
  "network ls")      echo f4-network ;;
  "context inspect") echo unix:///f4.sock ;;
esac
exit 0
F4_DOCKER_EOF
chmod +x "$F4_BIN/docker"
F4_CASES="$TMP/f4-cases"; mkdir -p "$F4_CASES"
cat > "$F4_CASES/010-f4-default.sh" <<F4_CASE_EOF
#!/usr/bin/env bash
# summary:  synthetic: the default variant's case records the generated allowlist
# tags:     harness fast
# requires: docker
cat "\$IT_GENERATED_ALLOWLIST_DIR/allowlist-domains.txt" > "$TMP/f4-rec-default" 2>/dev/null \
  || echo MISSING > "$TMP/f4-rec-default"
echo "PASS: default case ran"
F4_CASE_EOF
cat > "$F4_CASES/020-f4-agents.sh" <<F4_CASE_EOF
#!/usr/bin/env bash
# summary:  synthetic: the agents variant's case records that it ran
# tags:     harness fast
# requires: docker
# image:    agents
echo ran > "$TMP/f4-rec-agents"
echo "PASS: agents case ran"
F4_CASE_EOF
f4_run() {  # $1=docker log  [VAR=value…] [-- run.sh args…] → combined output, RC= line last
  local log="$1"; shift
  local vars=()
  while [[ $# -gt 0 && "$1" != -- ]]; do vars+=("$1"); shift; done
  [[ "${1:-}" == -- ]] && shift
  rm -f "$TMP/f4-rec-default" "$TMP/f4-rec-agents"; : > "$TMP/f4-built.log"; : > "$log"
  local out rc
  out="$(env -u DOCKER_HOST -u IT_DOCKER_HOST PATH="$F4_BIN:$PATH" IT_FORCE_CAPS=docker \
           IT_CASES_DIR="$F4_CASES" IT_SCRATCH="$TMP/f4-scratch-$(basename "$log")" IT_IMAGE=f4-img \
           F4_DOCKER_LOG="$log" ${vars[@]+"${vars[@]}"} \
           bash "$F4_REPO/tests/integration/run.sh" "$@" 2>&1)"
  rc=$?
  printf '%s\nRC=%s\n' "$out" "$rc"
}
f4_allowlists_original() {
  local f
  for f in allowlist-domains.txt allowlist-cidrs.txt allowlist-proxy-domains.txt; do
    [[ "$(cat "$F4_REPO/$f")" == "ORIGINAL $f" ]] || return 1
  done
}

# Run 1: both variants build.
out="$(f4_run "$TMP/f4-docker-1.log")"
check "a built run of two variants exits 0" "0" "$(rc_of "$out")"
check "the build ran for both variants" "f4-img f4-img-agents" "$(tr '\n' ' ' < "$TMP/f4-built.log" | sed 's/ $//')"
f4_allowlists_original \
  && pass "a built run puts the repository's own allowlists back after the build regenerated them" \
  || fail "a built run puts the repository's own allowlists back -- got: $(cat "$F4_REPO"/allowlist-*.txt)"
check "the default variant's case sees the allowlist its build generated" "GENERATED-f4-img" "$(cat "$TMP/f4-rec-default" 2>/dev/null)"
grep -qx 'rm -f f4-container' "$TMP/f4-docker-1.log" \
  && pass "sweep removes the run's containers" || fail "sweep removes the run's containers -- got: $(cat "$TMP/f4-docker-1.log")"
grep -qx 'volume rm f4-volume' "$TMP/f4-docker-1.log" \
  && pass "sweep removes the run's volumes" || fail "sweep removes the run's volumes -- got: $(cat "$TMP/f4-docker-1.log")"
grep -qx 'network rm f4-network' "$TMP/f4-docker-1.log" \
  && pass "sweep removes the run's networks" || fail "sweep removes the run's networks -- got: $(cat "$TMP/f4-docker-1.log")"
check "the agents variant's image is removed once, after its cases" "1" "$(grep -cx 'rmi f4-img-agents' "$TMP/f4-docker-1.log")"
check "the default variant's image is removed once, by sweep" "1" "$(grep -cx 'rmi f4-img' "$TMP/f4-docker-1.log")"

# Run 2: the agents variant fails to build.
out="$(f4_run "$TMP/f4-docker-2.log" F4_FAIL_IMAGE=f4-img-agents)"
has "$out" '020-f4-agents +FAIL +\(image variant agents failed to build\)' \
  && pass "a case whose variant failed to build is reported FAIL with the reason" \
  || fail "a case whose variant failed to build is reported FAIL with the reason -- got: $out"
[[ -e "$TMP/f4-rec-agents" ]] \
  && fail "a case whose variant failed to build is not run" \
  || pass "a case whose variant failed to build is not run"
has "$out" '010-f4-default +PASS' \
  && pass "a case of a variant that built still runs and passes" \
  || fail "a case of a variant that built still runs and passes -- got: $out"
has "$out" '010-f4-default.*failed to build' \
  && fail "a case of a variant that built is not blamed for another's failed build -- got: $out" \
  || pass "a case of a variant that built is not blamed for another's failed build"
check "a run with a failed build exits 1" "1" "$(rc_of "$out")"

# Run 3: no sandbox.conf, so minimal-conf.sh fails before any build.
mv "$F4_REPO/sandbox.conf" "$F4_REPO/sandbox.conf.away"
out="$(f4_run "$TMP/f4-docker-3.log" -- --cases 010-f4-default)"
mv "$F4_REPO/sandbox.conf.away" "$F4_REPO/sandbox.conf"
has "$out" '010-f4-default +FAIL +\(image variant default failed to build\)' \
  && pass "a variant whose minimal sandbox.conf cannot be made fails to build" \
  || fail "a variant whose minimal sandbox.conf cannot be made fails to build -- got: $out"
[[ -e "$TMP/f4-rec-default" ]] \
  && fail "the case of a variant without a minimal sandbox.conf is not run" \
  || pass "the case of a variant without a minimal sandbox.conf is not run"
check "no build runs without a minimal sandbox.conf" "" "$(cat "$TMP/f4-built.log")"

# Run 4: --reuse-image removes no image.
out="$(f4_run "$TMP/f4-docker-4.log" -- --reuse-image --cases 010-f4-default)"
check "a --reuse-image run passes" "0" "$(rc_of "$out")"
check "a --reuse-image run removes no image" "" "$(grep '^rmi ' "$TMP/f4-docker-4.log")"


# ── What reached the stand-ins (TST-70) ───────────────────────────────────────
# Only run.sh's own first question, `docker info`, which the stand-in answers
# as a host with no daemon. Anything more means a probe went past it, or a
# sourced run.sh went on into a whole run: on a host whose docker this was,
# that reached the daemon or the network.
check "nothing but \`docker info\` reached the stand-in docker, and nothing the stand-in curl" \
  "" "$(grep -v -x 'docker info' "$GUARD_LOG" | head -5)"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
