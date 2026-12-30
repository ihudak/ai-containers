#!/usr/bin/env bash
# verify-on-host.sh — run the checks that CANNOT run inside a sandbox container
# (they need a real Docker daemon).
#
# PLATFORM-ADAPTIVE HOST ENTRY POINT, not a macOS one. "Host" means "a machine
# with a real Docker daemon", as opposed to inside the dev container. The same
# command runs on macOS + Colima and on a Linux workstation with native Docker;
# the only platform-specific part is the preflight hints below. There is
# deliberately no verify-on-linux-host.sh — a second entry point would
# reintroduce, at the wrapper level, the duplication this delegation removes.
#
#   cd ~/dev/ai-tools/ai-containers            # upstream: engine at the repo root
#   cd ~/dev/dt-utils/mgd-ai-containers/base   # mgd: engine in base/, tests one up
#   bash ./verify-on-host.sh 2>&1 | tee ./ai-containers-host-verify.log
#
# One copy serves both layouts (see TESTS_DIR below). Then paste the log back.
#
#   IT_EXTRA_ARGS='--tags fast' PHASES=4 bash ./verify-on-host.sh
#                                              # extra flags for Phase 4's runner
#   PHASES="6 7" bash ./verify-on-host.sh     # the phases that need no Docker,
#                                              # so they run with the VM stopped
#   FALSIFY_TIMEOUT=300 FALSIFY_JOBS=6 PHASES=6 bash ./verify-on-host.sh
#                                              # Phase 6's per-mutant clock and
#                                              # worker count (default 120, auto;
#                                              # 300 on macOS)
#
# IT_EXTRA_ARGS is forwarded verbatim to tests/integration/run.sh in Phase 4, on
# top of the --require security this script always passes. Phase 4 deliberately
# runs the WHOLE corpus by default (a human running locally wants full coverage,
# including the slow and needs-dns tiers CI excludes on cost), so this is the
# hook for narrowing that when iterating — e.g. --tags fast, or -v.
#
# FALSIFY_TIMEOUT and FALSIFY_JOBS are Phase 6's equivalents, and exist because
# that phase tells you to reach for exactly those two when a run comes back with
# a chunk of the corpus unmeasured. Both default to what the phase always used
# (120 seconds per mutant, 300 on macOS since GAP-32; one worker per available
# CPU), and the phase banner prints the values it actually ran with.
#
# Phases (each independent; a later phase still runs if an earlier one fails).
# Numbers are IDENTIFIERS, not execution order — the script actually runs them
# 0, 5, 6, 7, 4: cheap checks first, the Docker-hungry corpus last. (6 sits
# between 5 and 7 in execution because it needs no Docker either; it is hours
# rather than seconds, so it is listed after 7 in the table below, where the
# order is by cost of reading.)
#   0  environment sanity (daemon reachable, buildx, disk; Colima status on macOS)
#   5  the hermetic suite (tests/run-all.sh) + the sandbox.conf schema gate — and
#      the same suite again inside a container pinned to the declared bash floor.
#      Mirrors hermetic-checks.yml's `suite` + `suite-floor` jobs.
#   7  lint: bash -n over every tracked script, the bash-dialect floor check, and
#      a shellcheck run. Mirrors hermetic-checks.yml's `lint` job — same commands, same gate.
#   6  the falsify mutation tier: the WHOLE corpus, then the survivor-ledger
#      ratchet scored against that same fresh run, project.sh,
#      sandbox-common.sh, repo.sh, build.sh, project-init.sh and
#      sync-to-projects.sh run as CI runs them (--select-oracles
#      --stop-at-kill).
#      Mirrors hermetic-checks.yml's
#      `falsify` job. Needs no Docker; costs hours. On macOS an unset PHASES
#      leaves it out, and asked for it skips the targets that run only in a
#      Linux container (feature-gaps review GAP-32).
#   4  the runtime integration corpus — delegated in full to
#      tests/integration/run.sh. No test logic lives here.
#
# This script was a SUBSET of the PR gate before phases 5 and 7 existed: it ran
# the integration corpus and nothing else, so a developer verifying locally
# checked LESS than CI would before ever pushing. Local now covers everything CI
# does — that is the point of this file existing at all.
#
# EXIT STATUS: 0 only if every selected phase passed. A phase that fails does not
# stop the others — each is independent and a full report is worth more than an
# early abort — but every failure is recorded and reprinted in a summary at the
# end, and the script exits 1.
#
# That is a correction, not a feature. This script was born (08ea799) as a
# human-read DIAGNOSTIC: something you run, read, and paste back. Increment 1
# then wired it into nightly CI as a GATE. A report says what it saw; a gate has
# to be able to say no. The conversion was never made, so `PHASES="1 2 3" bash
# ./verify-on-host.sh` printed "BUILD FAILED" and exited 0 — the packages job in
# both repos passed unconditionally and could not have done otherwise. Increment
# 3 moved what those phases checked (agent-tier tool install, native package
# builds, the rvm/Ruby reconcile) into the packages tier of the runtime
# integration corpus and retired 1, 2 and 3 — PERMANENTLY: those numbers must
# never be reused, because reusing one would make a stale `PHASES="1 2 3"` valid
# again and silence the exact guard this paragraph describes. Increment 4 then
# added phases 5 and 7, and increment 5 defined the phase 6 those two left
# reserved (the falsify mutation tier) — adding a phase below without a
# phase_fail call recreates exactly the original defect.
# tests/test-verify-exit-code.sh holds the line, and fails if it stops holding.
#
# Nothing here touches your real container groups, your images, or your projects:
# Phase 4 delegates to the runtime integration corpus, which uses its own
# throwaway image tags and group directories.
set -uo pipefail
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)

REPO="${REPO:-$PWD}"
LOG_PREFIX="[host-verify]"
say() { printf '\n%s %s\n' "$LOG_PREFIX" "$*"; }
sub() { printf '%s   %s\n' "$LOG_PREFIX" "$*"; }

# Failure ledger. Phases record into it rather than exiting, so one broken phase
# never hides the state of any other. Call sites: phases 4, 5 and 7, and the
# VALID_PHASES selection check below — which records against the phase NUMBER
# the caller asked for, so a stale `PHASES="1 2 3"` reports three named failures
# rather than matching nothing and exiting 0. Phase 0 is the exception: it is an
# environment banner that hard-exits on a missing daemon rather than recording.
# The ledger is what makes any of those survive to the verdict at the bottom,
# and what a new phase must record into. The guard for all of it is
# tests/test-verify-exit-code.sh.
FAILED_PHASES=""
phase_fail() {  # $1=phase number  $2=one-line reason
  FAILED_PHASES="${FAILED_PHASES}${FAILED_PHASES:+$'\n'}$1|$2"
  printf '%s   ** PHASE %s FAILED: %s\n' "$LOG_PREFIX" "$1" "$2"
}

[[ -f "$REPO/build.sh" && -f "$REPO/sandbox.conf" ]] || {
  echo "ERROR: run this from an ai-containers checkout (or set REPO=/path/to/checkout)." >&2
  echo "       In mgd-ai-containers the engine lives in base/ — run it from there." >&2
  exit 2
}

# The bash floor is declared once, in bash-floor.sh. $REPO is now confirmed to
# be the engine directory (build.sh + sandbox.conf found above), so this works
# in both the upstream (repo root) and mgd (base/) layouts.
# shellcheck source=SCRIPTDIR/bash-floor.sh
source "$REPO/bash-floor.sh"

# Layout-tolerant tests dir: upstream ai-containers keeps tests/ next to build.sh;
# mgd-ai-containers keeps the engine in base/ and tests/ one level up, beside it.
# Resolving it here means ONE copy of this script serves both repos verbatim — a
# verifier that drifts from what it verifies is worse than none.
TESTS_DIR="$REPO/tests"
[[ -d "$TESTS_DIR" ]] || TESTS_DIR="$REPO/../tests"

# The repo root, as opposed to $REPO which is the ENGINE directory: the same in
# ai-containers (tests/ sits right there), one level up in mgd where the engine
# lives in base/. Derived from TESTS_DIR rather than branched on repo name, so
# this stays the one copy that serves both layouts.
#
# TWO consumers, and the second one was missing. Phase 5's bash-floor container
# mounts this so `tests/` resolves inside it. Phase 7's lint file list needs it
# for a sharper reason: `git ls-files` run from a subdirectory lists ONLY what
# is under that subdirectory, so building the list from $REPO linted the engine
# directory alone. In ai-containers $REPO is the repo root and the defect is
# invisible; in mgd-ai-containers it meant 23 of 136 tracked scripts checked,
# and a PASSED verdict over the rest — including, measured, a tracked script
# carrying a syntax error. The CI job Phase 7 claims to mirror runs from the
# checkout root and lints all of them, so the local layer was a strict SUBSET
# of the PR layer for the one leg where local is meant to be the superset.
# tests/test-verify-lint-scope.sh drives both layouts.
REPO_ROOT="$(cd "$TESTS_DIR/.." && pwd)"

# floor_git_dir: sets FLOOR_GIT_SRC and FLOOR_GIT_DST to the git directory Phase
# 5's floor container must be given besides the checkout, and where, or leaves
# them empty when the checkout's .git is a directory of its own (or absent); rc 1
# with the reason in FLOOR_GIT_WHY when it cannot be given one.
#
# The container mounts the checkout alone, at /w. A linked worktree's .git is a
# FILE naming its git directory under the main checkout's .git, and a .git may
# be a link: either can point out of /w, and then git in the container found no
# repository and the floor suite died at its first git call (exit 128). The git
# directory holding the one named — the common one, which for a worktree holds
# the worktree's own — is bound read-only, as /w is, at the path the pointer
# names, so it resolves in the container as it does here: as WRITTEN, which the
# container takes literally, and the physical directory git finds from it is the
# bind's source. A relative pointer is taken from the checkout, as git and the
# kernel take it, and one that stays inside it needs no bind. Refused, with the
# reason, before docker: a submodule checkout (its git directory's core.worktree
# leads from where that directory lies back to the checkout, which the container
# has at /w instead), a relative pointer out of the checkout (it would resolve
# against /w; git 2.48's worktree.useRelativePaths writes those, and the floor's
# git 2.34 refuses that extension anyway), and one outside the git directory git
# finds, under /w, or spelled with . or .. components or a doubled /.
# vh_term <text>: <text> as sandbox-common.sh's _ac_term() prints it, control
# characters and bidi overrides replaced: what floor_git_dir() reports comes from
# a .git an agent may have written. From a subshell, as the library's other uses
# here: sourcing it loads sandbox.env into the shell and exports it.
vh_term() { ( source "$REPO/sandbox-common.sh" >/dev/null 2>&1 && _ac_term "$1" ) || printf '%s' "${1//[[:cntrl:]]/?}"; }

# _floor_rel_ok <physical root> <relative path>: rc 0 when <path>, taken from
# <root> one component at a time as the kernel takes it, reaches a directory
# without leaving <root> and without following a link whose target is absolute:
# in the container <root> is /w, so an absolute target there names a host path
# it does not have. At most 40 links, as the kernel allows.
_floor_rel_ok() {
  local root="$1" rest="$2" cur="$1" c t hops=0
  while [[ -n "$rest" ]]; do
    c="${rest%%/*}"
    if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
    case "$c" in
      ''|.) continue ;;
      ..) [[ "$cur" != "$root" ]] || return 1; cur="${cur%/*}"; continue ;;
    esac
    if [[ -L "$cur/$c" ]]; then
      (( ++hops <= 40 )) || return 1
      t="$(readlink "$cur/$c")" || return 1
      [[ "$t" != /* ]] || return 1
      rest="$t${rest:+/$rest}"
    else
      cur="$cur/$c"
    fi
  done
  [[ -d "$cur" ]]
}

floor_git_dir() {
  local dot="$REPO_ROOT/.git" ptr="" gd pphys cphys rphys suffix dst
  FLOOR_GIT_SRC="" FLOOR_GIT_DST="" FLOOR_GIT_WHY=""
  if [[ -L "$dot" ]]; then
    ptr="$(readlink "$dot")" || ptr=""
  elif [[ -f "$dot" ]]; then
    LC_ALL=C IFS= read -r ptr < "$dot" || [[ -n "$ptr" ]] || ptr=""
    ptr="${ptr%$'\r'}"
    if [[ "$ptr" != "gitdir: "* ]]; then
      FLOOR_GIT_WHY="$dot is a file that names no git directory (no 'gitdir: ' line)"
      return 1
    fi
    ptr="${ptr#gitdir: }"
  else
    return 0
  fi
  ptr="${ptr%/}"
  gd="$ptr"; [[ "$gd" == /* ]] || gd="$REPO_ROOT/$gd"
  if ! pphys="$(cd "$gd" 2>/dev/null && pwd -P)"; then
    FLOOR_GIT_WHY="$dot points at $ptr, which is not a directory"
    return 1
  fi
  if [[ -f "$pphys/config" ]] && GIT_DIR=/dev/null own_git config --file "$pphys/config" --get core.worktree >/dev/null 2>&1; then
    FLOOR_GIT_WHY="its git directory $pphys sets core.worktree, as a submodule checkout's does: a way back to the checkout that the container, which has it at /w, cannot follow; run Phase 5 from the superproject or a clone"
    return 1
  fi
  if ! cphys="$(cd "$REPO_ROOT" && c="$(own_git rev-parse --git-common-dir 2>/dev/null)" && cd "$c" && pwd -P)"; then
    FLOOR_GIT_WHY="git finds no repository through $dot"
    return 1
  fi
  if [[ "$ptr" != /* ]]; then
    rphys="$(cd "$REPO_ROOT" && pwd -P)"
    if [[ "$pphys" == "$rphys"/* ]]; then
      if ! _floor_rel_ok "$rphys" "$ptr"; then
        FLOOR_GIT_WHY="$dot points at $ptr, whose way runs through a link with an absolute target or out of the checkout: the container has the checkout at /w, not at that path"
        return 1
      fi
      if [[ "$cphys" == "$rphys"/* ]]; then return 0; fi
      FLOOR_GIT_WHY="$dot points at $ptr, inside the checkout, but the git directory git uses for it, $cphys, lies outside"
      return 1
    fi
    FLOOR_GIT_WHY="$dot points at $ptr, a relative path out of the checkout, which the container would resolve against /w"
    return 1
  fi
  case "$ptr/" in
    */./*|*/../*|*//*)
      FLOOR_GIT_WHY="$dot points at $ptr, whose . or .. components or doubled / the container cannot be given"
      return 1 ;;
  esac
  if [[ "$pphys" != "$cphys" && "$pphys" != "$cphys"/* ]]; then
    FLOOR_GIT_WHY="$dot points at $ptr, outside the git directory git uses for it ($cphys)"
    return 1
  fi
  suffix="${pphys#"$cphys"}"
  if [[ "$ptr" != *"$suffix" ]]; then
    FLOOR_GIT_WHY="$dot points at $ptr, which does not end in ${suffix#/} as its physical path $pphys does"
    return 1
  fi
  dst="${ptr%"$suffix"}"
  case "$dst/" in
    /w/*)
      FLOOR_GIT_WHY="$dot points at $ptr, under /w, where the container mounts the checkout"
      return 1 ;;
  esac
  FLOOR_GIT_SRC="$cphys" FLOOR_GIT_DST="$dst"
}

# Same base/-vs-repo-root duality as TESTS_DIR above, for the schema-gate
# script: upstream ai-containers keeps check-sandbox-version.sh next to
# build.sh; mgd-ai-containers keeps it at the repo root, one level above the
# base/ engine directory this script runs from. Without this fallback, $REPO
# (= base/ in real mgd usage) never finds it, the schema gate always hits the
# "not found" branch below, and the BASE_REF-resolution fix just above never
# actually runs against a real mgd checkout.
CHECK_SANDBOX_VERSION_SH="$REPO/check-sandbox-version.sh"
[[ -f "$CHECK_SANDBOX_VERSION_SH" ]] || CHECK_SANDBOX_VERSION_SH="$REPO/../check-sandbox-version.sh"

# Phase selection. Phase 0 is always cheap and always runs. Everything else
# defaults to selected — a local layer nobody selects is not a local layer.
#   PHASES=0 bash verify-on-host.sh      # environment banner only
#   PHASES="5 7" bash verify-on-host.sh  # skip the phases that need Docker
# ON macOS AN UNSET PHASES LEAVES PHASE 6 OUT (feature-gaps review GAP-32, the
# user's choice, 2026-12-06). Measured on a Mac on 2026-12-05, the falsify
# corpus took about 62 hours at one worker there, and Phase 6 at its defaults
# ended red after about 15; CI runs the whole corpus on every pull request and
# is the reference. PHASES naming 6 still runs it (see Phase 6 for how). Empty
# counts as unset, as it does for the default below; a PHASES of whitespace is
# not empty, and is still refused there (TST-38).
_p6_mac_default=0
if [[ -z "${PHASES:-}" && "$(uname -s)" == "Darwin" ]]; then
  PHASES="4 5 7"
  _p6_mac_default=1
fi
PHASES="${PHASES:-4 5 6 7}"
# The words PHASES names, however whitespace separates them, and never a glob:
# want_phase() matches space-separated words only, so `$'5\n7'` passed the check
# below and then ran no phase but 0, and `*` named this directory's files
# (review of the TST-38 fix). Rejoined with single spaces for want_phase();
# the messages below quote the value as given: in double quotes, or as bash's
# $'...' where it holds a control character, since a failure record is one line
# and a typed \n must not look like a newline.
if [[ "$PHASES" == *[[:cntrl:]]* ]]; then _phases_shown="$(printf '%q' "$PHASES")"; else _phases_shown="\"$PHASES\""; fi
_phase_words=()
read -r -d '' -a _phase_words < <(printf '%s' "$PHASES") || true
PHASES="${_phase_words[*]}"
want_phase() { case " $PHASES " in (*" $1 "*) return 0 ;; (*) return 1 ;; esac; }

# A PHASES value naming only phases this script does not have must not verify
# nothing and exit 0 — that is the founding defect the failure ledger above
# exists to prevent (see the header), reachable here through phase SELECTION
# rather than phase REPORTING: `PHASES="1 2 3"` names phases removed by
# Increment 3, want_phase() matched nothing for any of them, no phase_fail
# call ever fired, and the script declared success having run zero checks.
# Same standard as the IT_RUNNER-not-found branch below (an unresolvable
# request is a recorded failure, not a silent skip) applied to the request
# itself. Phase 0 is exempt — it always runs regardless of $PHASES. 1, 2 and 3
# are retired for good (see the header) and must never reappear here. 6 was
# reserved and is now DEFINED (increment 5's falsify mutation tier); keeping it
# out until the tier existed did its job — naming it early failed loudly
# instead of silently verifying nothing.
VALID_PHASES="0 4 5 6 7"
_named_phases=0
for _requested_phase in ${_phase_words[@]+"${_phase_words[@]}"}; do
  _named_phases=$(( _named_phases + 1 ))
  case " $VALID_PHASES " in
    (*" $_requested_phase "*) : ;;
    (*) phase_fail "$_requested_phase" \
          "PHASES=$_phases_shown names phase $_requested_phase, which this script does not have (valid: $VALID_PHASES)" ;;
  esac
done
# A PHASES of nothing but whitespace is set, so it is not defaulted, and names
# no phase: the loop above had no word to reject, and the run verified nothing
# and passed (bugs review TST-38). PHASES=0, the banner alone, names one.
if (( _named_phases == 0 )); then
  phase_fail "-" "PHASES=$_phases_shown names no phase (valid: $VALID_PHASES; unset for the default)"
fi

# ── Phase 0: environment ────────────────────────────────────────────────────────
say "PHASE 0 — environment"
sub "uname:            $(uname -sm)"
if (( _p6_mac_default )); then
  sub "NOTE: Phase 6, the falsify mutation tier, is left out on macOS unless PHASES names it:"
  sub "      CI runs the whole corpus on every pull request, and is the reference. Here it"
  sub "      takes over 12 hours: PHASES=6 bash ./verify-on-host.sh (feature-gaps review GAP-32)."
fi
sub "docker:           $(docker --version 2>&1 | head -1)"
sub "buildx:           $(docker buildx version 2>&1 | head -1)"
sub "DOCKER_HOST:      ${DOCKER_HOST:-<unset>}"
if command -v colima >/dev/null 2>&1; then
  sub "colima status:    $(colima status 2>&1 | tr '\n' ' ' | cut -c1-160)"
  sub "colima resources: $(colima list 2>&1 | tail -n +1 | tr '\n' ' ' | cut -c1-200)"
fi
# FATAL ONLY IF A SELECTED PHASE ACTUALLY NEEDS THE DAEMON. Phases 6 and 7 --
# the mutation tier and the linters -- touch Docker nowhere, yet this check
# refused to run them, so `PHASES=6` demanded a running daemon to do work that
# has no container in it.
#
# That is not a technicality. Phase 6 takes hours, over twelve on macOS (GAP-32),
# and the obvious way to give it the whole machine is to stop the VM that is
# holding 12 vCPUs and 36 GiB -- which this check turned into an immediate exit 1.
# The one configuration that makes the slowest phase fastest was the one it
# forbade.
#
# The set is named rather than inlined so it stays answerable: 4 delegates to the
# integration corpus, 5 re-runs the suite inside the bash-floor container (line
# ~305). The header's old advice to use `PHASES="5 7"` to "skip the phases that
# need Docker" was wrong about 5 for exactly that reason.
DOCKER_PHASES="4 5"
needs_docker=0
for _p in $DOCKER_PHASES; do want_phase "$_p" && needs_docker=1; done
if ! docker info >/dev/null 2>&1; then
  if (( needs_docker )); then
    echo "$LOG_PREFIX FATAL: docker daemon unreachable, and PHASES=$PHASES selects a phase that needs it ($DOCKER_PHASES). Start Colima and export DOCKER_HOST:" >&2
    echo "  colima start --cpu 6 --memory 12 --disk 120" >&2
    echo '  export DOCKER_HOST="unix://${HOME}/.colima/default/docker.sock"' >&2
    exit 1
  fi
  sub "docker daemon:    UNREACHABLE — not fatal: PHASES=$PHASES selects nothing that needs it."
fi
sub "docker disk:      $(docker system df --format '{{.Type}}={{.Size}}' 2>/dev/null | tr '\n' ' ')"

# ── Phase 5: the hermetic suite ──────────────────────────────────────────────────
# Mirrors .github/workflows/hermetic-checks.yml's `suite` job. It exists because the local
# layer was a SUBSET of the PR gate: this script ran the integration corpus and
# nothing else, so a developer verifying locally checked LESS than CI would.
#
# It also runs the hermetic suite against BSD userland for the first time. CI is
# ubuntu-only; `stat -c`, `sha1sum` and `md5sum` do not exist on macOS, and four
# call sites used them with no fallback (fixed in increment 4, tests/portability.sh).
if want_phase 5; then
say "PHASE 5 — hermetic suite (tests/run-all.sh) + sandbox.conf schema gate"
if [[ ! -f "$TESTS_DIR/run-all.sh" ]]; then
  phase_fail 5 "$TESTS_DIR/run-all.sh not found — the hermetic suite did not run"
else
  bash "$TESTS_DIR/run-all.sh" 2>&1 | sed "s/^/$LOG_PREFIX   /"
  h_rc="${PIPESTATUS[0]:-1}"
  sub "hermetic suite exit: $h_rc"
  [[ "$h_rc" -eq 0 ]] || phase_fail 5 "hermetic suite exited $h_rc"
  if [[ -f "$CHECK_SANDBOX_VERSION_SH" ]]; then
    # BASE_REF must predate the change under review. The script's own default
    # (BASE_REF=HEAD) diffs the WORKING TREE's sandbox.conf against HEAD's —
    # once a change is committed, those are the same content, so the gate
    # reports "OK, nothing removed" having compared a commit to itself. This
    # is a silent no-op, precisely the failure mode AGENTS.md's "sandbox.conf
    # schema versioning" section warns about, and hermetic-checks.yml never falls
    # into it because its schema-gate step always exports a real BASE_REF (the PR
    # base SHA, or event.before/HEAD^ for a push) before invoking the script.
    # Mirror that here: merge-base against origin/main is the common case for
    # a normal checkout; a fresh clone or the mgd base/ layout may have no
    # origin/main fetched at all, so fall back to HEAD^ — but only if THAT
    # resolves to a real commit. If neither resolves, this must fail loudly
    # rather than hand check-sandbox-version.sh an unusable ref: an
    # unresolvable BASE_REF makes `git show $BASE_REF:sandbox.conf` fail,
    # which the script itself treats as "no sandbox.conf at that ref — nothing
    # to compare" and exits 0 — the exact silent-pass this phase exists to
    # prevent, just relocated one level down.
    #
    # A merge-base EQUAL TO HEAD is not a usable base, and treating it as one is
    # how this block defeated itself for as long as it existed. It happens on the
    # most ordinary thing a person does here: run Phase 5 on `main` after a merge.
    # origin/main is then HEAD, merge-base returns HEAD, BASE_REF becomes HEAD —
    # which is check-sandbox-version.sh's own default — and the gate diffs HEAD's
    # sandbox.conf against a working tree identical to it, finds nothing removed,
    # and prints OK. That is the silent no-op the whole comment above is about,
    # reached through a route the emptiness check could not see. Measured on the
    # host 2026-08-19: `schema gate diffing sandbox.conf against aeb1421…`, where
    # aeb1421 WAS HEAD. Recorded as backlog F44.
    #
    # HEAD^ is the right fallback rather than an error: on main, "this change" is
    # the last commit, and for a merge commit HEAD^ is the previous main — the
    # same push semantics hermetic-checks.yml uses when there is no PR base.
    gate_head_sha="$(own_git -C "$REPO" rev-parse HEAD 2>/dev/null || true)"
    gate_base_ref="$(own_git -C "$REPO" merge-base HEAD origin/main 2>/dev/null || true)"
    if [[ -z "$gate_base_ref" || "$gate_base_ref" == "$gate_head_sha" ]]; then
      gate_base_ref="$(own_git -C "$REPO" rev-parse --verify -q HEAD^ 2>/dev/null || true)"
    fi
    if [[ -z "$gate_base_ref" || "$gate_base_ref" == "$gate_head_sha" ]]; then
      phase_fail 5 "no usable BASE_REF for the schema gate (origin/main is HEAD or absent, and HEAD^ does not resolve) — refusing to run it against HEAD itself, which would compare a commit to itself and silently verify nothing"
    else
      sub "schema gate diffing sandbox.conf against $gate_base_ref"
      BASE_REF="$gate_base_ref" bash "$CHECK_SANDBOX_VERSION_SH" --check 2>&1 | sed "s/^/$LOG_PREFIX   /"
      s_rc="${PIPESTATUS[0]:-1}"
      [[ "$s_rc" -eq 0 ]] || phase_fail 5 "sandbox.conf schema gate exited $s_rc"
    fi
  else
    phase_fail 5 "check-sandbox-version.sh not found — the schema gate did not run"
  fi

  # The same suite at the DECLARED FLOOR, mirroring hermetic-checks.yml's suite-floor job.
  # This host runs whatever bash the developer installed (5.3 via Homebrew is
  # typical); the floor is 5.1, and a floor nothing exercises is the defect this
  # increment exists to remove. Docker is guaranteed here — Phase 0 hard-exits
  # without a reachable daemon.
  # From bash-floor.sh's map — see its comment for why the image is declared
  # alongside the floor rather than duplicated here. Empty means the declared
  # floor has no mapped image, which must fail loudly: running the "floor" suite
  # in whatever image `docker run ""` resolves to would verify nothing.
  floor_img="${AI_CONTAINERS_BASH_FLOOR_IMAGE:-}"
  # The floor container bind-mounts the checkout, which an SELinux daemon denies
  # a labelled container (sandbox-common.sh: selinux_security_opt()). Asked in a
  # subshell, because sourcing the library loads sandbox.env and EXPORTS it, and
  # nothing from it may reach the suites this script runs.
  if [[ -z "$floor_img" ]]; then
    phase_fail 5 "bash-floor.sh maps no container image to the declared floor — the floor suite did not run"
  elif ! selinux_opt="$(source "$REPO/sandbox-common.sh" && selinux_security_opt)"; then
    phase_fail 5 "could not decide the floor container's SELinux option (SELINUX_LABEL, sandbox-common.sh) — the floor suite did not run"
  # The checkout's bind, in the form docker carries intact: a checkout path
  # holding ':' is handed over as --mount (sandbox-common.sh: docker_bind();
  # LNCH-23), from the same kind of subshell.
  elif ! mapfile -d '' -t floor_bind < <(source "$REPO/sandbox-common.sh" && b=() \
         && docker_bind b "$REPO_ROOT" /w ro "The checkout" && printf '%s\0' "${b[@]}") || (( ${#floor_bind[@]} != 2 )); then
    phase_fail 5 "the checkout cannot be bound into the floor container (see the ERROR above) — the floor suite did not run"
  # A worktree's .git, or a linked one, can name a git directory outside /w,
  # which the container is given too, read-only (floor_git_dir()).
  elif floor_gbind=() && ! floor_git_dir; then
    phase_fail 5 "the floor container cannot be given this checkout's git directory: $(vh_term "$FLOOR_GIT_WHY") — the floor suite did not run; run it from the main checkout or a clone"
  elif [[ -n "$FLOOR_GIT_SRC" ]] && { ! mapfile -d '' -t floor_gbind < <(source "$REPO/sandbox-common.sh" && b=() \
         && docker_bind b "$FLOOR_GIT_SRC" "$FLOOR_GIT_DST" ro "The git directory" && printf '%s\0' "${b[@]}") || (( ${#floor_gbind[@]} != 2 )); }; then
    phase_fail 5 "the git directory $(vh_term "$FLOOR_GIT_SRC") cannot be bound into the floor container (see the ERROR above) — the floor suite did not run"
  else
    [[ -z "$FLOOR_GIT_SRC" ]] || sub "giving the floor container $(vh_term "$FLOOR_GIT_SRC") at $(vh_term "$FLOOR_GIT_DST") (read-only): the checkout's .git names it"
    sub "running the suite at the declared floor ($floor_img, bash 5.1)"
    # This container runs as root (the image's default user) against a repo
    # bind-mount owned by the HOST user, so git >= 2.35.2's ownership check
    # refuses every operation in here ("detected dubious ownership") unless the
    # mount is explicitly trusted first. CI's suite-floor job does not need
    # this: actions/checkout clones INSIDE that container, as root, so the
    # clone and the container user already match.
    #
    # The `*` entry is the one that matters, and it SUBSUMES the `/w` above it —
    # git treats `safe.directory = *` as trusting every directory, so /w is
    # redundant rather than complementary. It is kept because it states the
    # mount this container is actually for, and because a future narrowing back
    # to specific paths starts from it; nothing here depends on it being load
    # bearing, and an earlier version of this comment claiming "BOTH lines are
    # needed" was simply wrong. /w alone
    # was written on a macOS host, where the Docker file-sharing layer interposes
    # and the container never sees the host's uid at all; a LINUX host passes the
    # real uid through unchanged, and on 2026-08-29 — this repo's first full
    # verify-on-host run on one — that difference failed the phase. The reasoning
    # for scoping to the literal mount point was "this container is
    # single-purpose and throwaway (--rm) and never touches any other
    # directory", and that premise is false: tests/test-falsify-historical.sh
    # seeds a scratch copy of the repo — .git included — into a mktemp dir, and
    # `cp -a` as root PRESERVES the host uid on the copy. So git rejects the
    # copy, tests/falsify/run.sh's _fr_tracked_state folds that `fatal:` into the
    # tree's state (2>&1, deliberately), and the seed-faithfulness guard fires on
    # a tree that really was unusable. The guard was right; the trust was too
    # narrow.
    #
    # `*` rather than a narrower pattern because the floor image ships git
    # 2.34.1, where prefix globs do not exist — measured: `safe.directory
    # '/tmp/*'` still refuses the same repo, and only the literal `*` works. The
    # trust it adds is bounded to this --rm container whose one mount is the
    # developer's own :ro tree, i.e. the same trust /w already grants, extended
    # to copies of /w the suite makes at paths nothing can predict.
    #
    # The mount itself is :ro — DO NOT drop this suffix, even if a future test
    # needs scratch space; give it a mktemp dir instead. This is root, against
    # the developer's real working tree, possibly holding uncommitted work.
    # Nothing in this sequence needs write access: apt-get writes only to the
    # container's own package DB; `git config --global` writes to $HOME/.gitconfig
    # (root's own home, never redirected here); every test file's scratch output
    # goes through mktemp/mktemp -d. That last clause once cited a GREP over
    # tests/*.sh as its evidence, and the grep was wrong: on 2026-08-29 this
    # mount caught tests/test-falsify-generate.sh writing a fixture to
    # tests/falsify/tmp-cantrun-$$.sh, inside the tree, where the redirect
    # failed and every assertion below it then reported on a file that was never
    # written. THIS MOUNT is the evidence — CI's suite-floor job checks out
    # INSIDE its container, so the tree is writable there and the whole class is
    # invisible to it. The property holds because being :ro is what enforces it,
    # not because anything proved it in advance. Getting
    # this wrong fails LOUD: the very next write attempt errors immediately with
    # "Read-only file system" on the next run. The alternative — staying :rw and
    # being wrong about something above — is silent corruption of a real
    # checkout, discovered whenever someone next looks. That asymmetry is why
    # :ro wins even without a Docker-based end-to-end run to confirm it here.
    # --init, as CI's suite-floor job: without it PID 1 is the bash below, which
    # never reaps orphans, and `kill -0` is true for a zombie, so the capture
    # tests saw fakes that had exited as still running (bd0901f).
    # The git directory a worktree's .git names (floor_gbind) is :ro for the same
    # reason: it is the main checkout's own .git.
    # Every commit and tag signs, through a gpg and an editor that record their
    # calls and fail, and a recorded call fails the arm: a test that runs git
    # with this global configuration, not one of its own, shows here whether its
    # commit fails or it reads past the failure (bugs review TST-69). CI's
    # suite-floor job does the same; tests/test-git-config-isolation.sh runs that
    # step, and tests/test-verify-exit-code.sh this command.
    docker run --rm --init ${selinux_opt:+"$selinux_opt"} "${floor_bind[@]}" "${floor_gbind[@]}" -w /w "$floor_img" bash -c \
      'apt-get update -qq && apt-get install -y -qq git rsync jq >/dev/null 2>&1 && \
       git config --global --add safe.directory /w && \
       git config --global --add safe.directory "*" && \
       canary="$HOME/.git-canary" && mkdir -p "$canary" && \
       printf "%s\n" "#!/bin/sh" "echo \"\$PWD \$*\" >> \"$canary/calls\"" "exit 1" > "$canary/fail" && \
       chmod +x "$canary/fail" && \
       git config --global commit.gpgsign true && git config --global tag.gpgSign true && \
       git config --global gpg.program "$canary/fail" && git config --global core.editor "$canary/fail" && \
       bash --version | head -1 && ./tests/run-all.sh; rc=$?; \
       if [ -s "$canary/calls" ]; then echo "a test ran git with the global configuration, not one of its own (TST-69):"; cat "$canary/calls"; rc=1; fi; \
       exit $rc' 2>&1 | sed "s/^/$LOG_PREFIX   /"
    f_rc="${PIPESTATUS[0]:-1}"
    sub "floor suite exit: $f_rc"
    [[ "$f_rc" -eq 0 ]] || phase_fail 5 "hermetic suite at the declared floor exited $f_rc"
  fi
fi

# ── the suite again, with TMPDIR pointed at a SYMLINK ────────────────────────
# Mirrors hermetic-checks.yml's `suite-symlinked-tmp` job, and exists because CI
# is ubuntu-only, where the temp directory is not a symlink. macOS's is: /var is
# a symlink to /private/var, so `mktemp -d` returns /var/folders/… while
# anything canonicalising reports /private/var/folders/…. A test comparing one
# against the other passes in CI AND in the floor container and fails on every
# Mac — a shape that has cost this repo twice, 19 assertions in increment 4 and
# three more on 2026-08-24.
#
# This run is a stand-in for a Mac, so ON a Mac it is largely redundant: the
# host run above already has a symlinked TMPDIR by default. It runs anyway
# rather than being skipped on Darwin, because a conditional whose macOS branch
# nothing exercises is precisely the untested claim this repo keeps purging —
# and because the containment invariant requires every PR-gate check to exist
# here too. The cost is one more suite run; the alternative is a branch nobody
# can see fail.
#
# IT WAS INERT ON DARWIN UNTIL run-all.sh LEARNED TO STEER, and this paragraph
# used to stop at the first half of that. macOS's mktemp IGNORES TMPDIR when
# given no template, using confstr(_CS_DARWIN_USER_TEMP_DIR) instead — measured:
#
#   TMPDIR=/Users/x/tmp-plain mktemp -d
#   -> /var/folders/w9/…/T/tmp.UuY97xwbZb
#
# so a bare export steered nothing there, and this arm was a second Linux run.
# It is not any more: run-all.sh now hands every test an explicit
# $TMPDIR-rooted template through a shim, which is the one form BSD and GNU
# agree on. The arm reaches macOS, and it immediately earned itself — eleven
# assertions that had never run under a symlinked TMPDIR on a Mac went red the
# first time it did. Do not restore the "inert" claim; it describes a mechanism
# that no longer exists.
#
# tests/test-symlinked-tmp-guard.sh demonstrates the mechanism: a path-naive
# comparison fails under a symlinked TMPDIR and PASSES under an ordinary one. It
# does not read this run's TMPDIR, though, and neither does anything else but
# the layer-checks row, which checks only its `/./` (see below): pointing it at a
# plain directory by accident would go unnoticed here. CI's job asserts its own
# arm is a link before it runs.
# Gated on the ORDINARY run having passed. The two runs exercise the same suite
# in two environments, so a suite that is already broken fails both and reports
# the same problem twice — and the verdict counts failures, not distinct phases,
# so a single broken test would read as "2 phase(s)". Running the variant only
# when the baseline is green keeps the failure output pointed at the one thing
# that is actually wrong, and loses nothing: you fix that and re-run.
sl_tmp=""
if [[ "${h_rc:-1}" -eq 0 ]]; then
  sl_tmp="$(mktemp -d)" && [[ -n "$sl_tmp" ]] || phase_fail 5 "mktemp -d failed — nowhere to build the symlinked TMPDIR"
fi
# mktemp -d prints a path only once it has made the directory.
if [[ -n "$sl_tmp" ]]; then
  mkdir -p "$sl_tmp/real"
  ln -s "$sl_tmp/real" "$sl_tmp/symlinked-tmp"
  sub "running the suite with TMPDIR pointed at a symlink (the macOS shape)"
  # Spelled with a `/./` before the link, as CI's job is: a test that builds an
  # expected path from TMPDIR as spelled, where the code prints it as
  # `cd … && pwd` spells it, fails here too (bugs review TST-51). The row
  # `symlinked-tmp-suite` in tests/layer-checks.conf keeps it spelled so.
  TMPDIR="$sl_tmp/./symlinked-tmp" "$TESTS_DIR/run-all.sh" 2>&1 | sed "s/^/$LOG_PREFIX   /"
  sl_rc="${PIPESTATUS[0]:-1}"
  sub "symlinked-TMPDIR suite exit: $sl_rc"
  [[ "$sl_rc" -eq 0 ]] || phase_fail 5 "hermetic suite under a symlinked TMPDIR exited $sl_rc"
  rm -rf "$sl_tmp"
fi
fi

# ── Phase 7: lint ────────────────────────────────────────────────────────────────
# Mirrors .github/workflows/hermetic-checks.yml's `lint` job. shellcheck runs as a GATE
# both here and in CI: Task 9 (increment 4) cleared the pre-existing findings
# backlog — real defects fixed, everything else suppressed at the site with a
# reason — and dropped hermetic-checks.yml's `|| true`, so the two now agree instead of
# this phase being the only one that gates.
# ── EVERY script this phase must examine ──────────────────────────────────────
# TRACKED, plus UNTRACKED-AND-NOT-IGNORED. `git ls-files '*.sh'` alone lists the
# INDEX, so a script you have just written is invisible until `git add` — and
# the local gate then reports clean over a file it never read, the author's
# first feedback being a red CI job. That is not hypothetical: it happened on
# the very PR whose subject was "the lint gate's file list silently omits
# files" (backlog F40, then F42).
#
# `--exclude-standard` honours .gitignore, so what this adds is exactly the
# files you are about to commit — not a developer's ignored scratch.
#
# CI IS DELIBERATELY NOT CHANGED. It checks out a branch where everything is
# committed, so the two lists are identical there; this can only ever differ on
# a developer's machine, which is where the surprise was. tests/bash-dialect-lint.sh
# keeps its own tracked-only default for exactly that reason and is handed this
# list explicitly instead.
vh_tracked_scripts()   { ( cd "$REPO_ROOT" 2>/dev/null && own_git ls-files '*.sh' 2>/dev/null ); }
vh_untracked_scripts() { ( cd "$REPO_ROOT" 2>/dev/null && own_git ls-files --others --exclude-standard '*.sh' 2>/dev/null ); }
vh_all_scripts()       { { vh_tracked_scripts; vh_untracked_scripts; } | sort -u; }

if want_phase 7; then
say "PHASE 7 — lint (bash -n, dialect floor, shellcheck)"
n_parsed=0; parse_rc=0
while IFS= read -r f; do
  n_parsed=$((n_parsed + 1))
  bash -n "$REPO_ROOT/$f" 2>/dev/null || { sub "PARSE ERROR: $f"; parse_rc=1; }
done < <(vh_all_scripts)
n_untracked="$(vh_untracked_scripts | grep -c . )"
if [[ "$n_parsed" -eq 0 ]]; then
  phase_fail 7 "bash -n parsed no files — the pathspec matched nothing"
else
  sub "parsed $n_parsed script(s)"
  # SAY when the list included files git does not track yet. Silence here is
  # what made the old behaviour a surprise rather than a policy: a reader could
  # not tell whether a new script had been checked or skipped.
  if (( n_untracked > 0 )); then
    sub "  including $n_untracked not yet tracked by git:"
    vh_untracked_scripts | while IFS= read -r u; do sub "    $u"; done
    sub "  (they are linted here and in CI only once committed; .gitignore'd files are never included)"
  fi
  [[ "$parse_rc" -eq 0 ]] || phase_fail 7 "bash -n found a parse error"
fi

if [[ -f "$TESTS_DIR/bash-dialect-lint.sh" ]]; then
  # Handed the SAME list the other two checks use, absolute, so all three agree
  # on what "every script" means. Its own default stays tracked-only for CI.
  vh_dl_files=()
  while IFS= read -r f; do vh_dl_files+=("$REPO_ROOT/$f"); done < <(vh_all_scripts)
  bash "$TESTS_DIR/bash-dialect-lint.sh" ${vh_dl_files[@]+"${vh_dl_files[@]}"} 2>&1 | sed "s/^/$LOG_PREFIX   /"
  d_rc="${PIPESTATUS[0]:-1}"
  [[ "$d_rc" -eq 0 ]] || phase_fail 7 "bash dialect lint exited $d_rc"
  # Both of these are silent when clean, so a phase that ran them and a phase
  # that skipped them looked identical in the log. In a project whose recurring
  # bug is checks reporting success without doing anything, "passed silently" is
  # not good enough evidence — say what ran and over how much.
  sub "dialect lint exit: $d_rc"
else
  phase_fail 7 "bash-dialect-lint.sh not found — the dialect floor was not checked"
fi

if command -v shellcheck >/dev/null 2>&1; then
  # -r/--no-run-if-empty: GNU xargs runs the command ONCE even when its input is
  # empty. shellcheck with zero file arguments does not read stdin — it prints
  # "No files specified." and exits 3, which xargs reports as 123 — so this
  # phase would record a SECOND phase_fail for the one root cause the bash -n
  # branch above already reported ("RESULT: FAILED — 2 phase(s)" for a single
  # problem). BSD xargs is no-run-if-empty by default and does not accept -r
  # before macOS 13, so probe for it rather than assuming.
  xargs_r=()
  printf '' | xargs -r true >/dev/null 2>&1 && xargs_r=(-r)
  ( cd "$REPO_ROOT" && vh_all_scripts | xargs "${xargs_r[@]}" shellcheck -S warning -e SC1091 ) \
    2>&1 | sed "s/^/$LOG_PREFIX   /"
  sc_rc="${PIPESTATUS[0]:-1}"
  [[ "$sc_rc" -eq 0 ]] || phase_fail 7 "shellcheck exited $sc_rc"
  # Say WHICH shellcheck, for the same reason the CI step does. This is the one
  # place the two layers genuinely differ: CI takes the version its pinned
  # runner image ships (ubuntu-24.04 -> 0.9.0), and this host takes whatever is
  # installed (Homebrew ships current). Measured 2026-08-19 over the same 132
  # scripts, 0.9.0 and 0.11.0 both returned 0 — so they agree on this tree, and
  # the exposure is a finding that exists in one layer and not the other.
  # Reported, not asserted: pinning a number here would be a claim that drifts
  # from the runner image, and failing on a mismatch would break every Mac.
  sc_ver="$(shellcheck --version 2>/dev/null | awk '/^version:/ { print $2 }')"
  sub "shellcheck exit: $sc_rc over $( vh_all_scripts | grep -c . ) script(s), version ${sc_ver:-unknown}"
else
  phase_fail 7 "shellcheck not installed — install it (brew install shellcheck) or deselect phase 7"
fi
fi

# ── Phase 6: the falsify mutation tier ───────────────────────────────────────────
# Mirrors .github/workflows/hermetic-checks.yml's `falsify` job. Phase 6 was
# RESERVED for this increment and deliberately kept out of VALID_PHASES until it
# existed, so that naming it early would fail rather than silently verify nothing.
#
# The corpus run and the ledger check are ONE operation, for the reason spelled
# out at length in that CI job: check-ledger.sh scores the ledger against a
# single run, so a fix and its ledger edit must be re-derived together on the
# tree under test. Freezing a run artefact and checking against it would make
# this a historical measurement of a tree that no longer exists.
#
# --timeout 120 matches CI (300 on macOS, below), and for the same reason: UNPROVEN means "the oracle
# timed out without printing FAIL:", so a slow machine turns a kill into an
# unclassified survivor and fails the ratchet for a reason that has nothing to
# do with the tree. A developer's laptop is exactly the loaded machine that
# happens on — measured on macOS during increment 5 (upstream backlog F26).
#
# $TESTS_DIR, not "$REPO/tests": $REPO is the ENGINE dir, and in
# mgd-ai-containers tests/ sits one level up beside it, so the "$REPO/tests"
# form resolves to a path that does not exist there. TESTS_DIR is the
# layout-tolerant handle this file already derives for exactly that reason (see
# its definition above), and using it keeps this ONE copy serving both layouts —
# the property the rest of the script is built around, and one this file had
# quietly stopped honouring in two places.
if want_phase 6; then
say "PHASE 6 — falsify mutation tier + survivor-ledger ratchet"
# Each with its place: without, a Mac's mktemp goes past TMPDIR (TST-78).
fl_run="$(mktemp "${TMPDIR:-/tmp}/verify-corpus.XXXXXX")" && [[ -n "$fl_run" ]] || phase_fail 6 "mktemp failed — Phase 6 has nowhere to write the corpus run, and an empty path would make every later read of it report an empty corpus rather than a broken one"
# --jobs auto, NOT $(nproc). nproc reads the affinity MASK and does not see a
# `--cpus` cgroup quota, so inside a container — including one this repo's own
# sandbox.sh started, where CONTAINER_CPUS defaults to 1.0 — it reports the
# host's count and the tier oversubscribes. That lands on the per-mutant clock
# --timeout is measured against, and a mutant that trips it is scored UNPROVEN,
# which is not owed a ledger entry: a mutant that WAS killed leaves the measured
# set in silence. run.sh resolves the number and names both; surfaced here
# rather than left buried in $fl_run.
# Whether the log below survives the phase. Set by every branch that PRINTS
# SOMETHING POINTING INTO IT; read once at the end. A flag rather than a delete
# at each site so the two can never disagree about which runs are worth keeping.
fl_keep=0
# THE TWO KNOBS THE NOTES BELOW TELL THE OPERATOR TO REACH FOR. Both numbers used
# to be written into the invocation directly, which made "raise --timeout or
# reduce load" advice with nothing behind it: no variable, no flag and no
# argument moved either one, so following it meant editing this script in the
# middle of a verification — on a checkout that may be shared with an agent — or
# running the corpus by hand and skipping the ratchet Phase 6 exists to pair with
# it (backlog F48). Measured: the 2026-08-20 macOS run resolved auto to 18 on an
# 18-CPU host and lost 71 mutants to the 120s clock, 14% of the corpus
# unresolved, with the note naming the right lever and the lever not existing.
#
# The defaults ARE what was hardcoded, so an unset environment runs exactly what
# it always ran, but for macOS's clock (below, GAP-32). Phase 4's IT_EXTRA_ARGS
# is the same idea for the same reason.
# `auto` is resolved by the corpus itself (fr_cpu_budget), which narrows by
# reported CPUs, cgroup quota, performance cores AND — since a macOS host run
# proved it necessary — fork cost. That knowledge belongs there, not here: this
# script is a caller, and a caller that substitutes its own number makes the
# DEFAULT platform-dependent, which is exactly what broke
# test-verify-exit-code.sh's assertion that the defaults come from the code and
# not from the operator's shell. Measured and recorded beside fr_fork_cost_cap.
# The clock below is platform-dependent all the same (GAP-32), and that is why
# tests/lib-verify-repo.sh fakes `uname -s`: a check of the defaults reads the
# code's, never the host's.
fl_jobs="${FALSIFY_JOBS:-auto}"
# 300 s on macOS, where `auto` gives up to four workers (fr_fork_cost_cap). At
# four, a mutant of group.sh that took 115 s alone reached the 120 s clock, and
# tests/test-repo-git-reset.sh alone takes 175 s there (feature-gaps review
# GAP-32, 2026-12-05): the clock is what load eats first. Linux keeps CI's 120.
fl_mac=0
[[ "$(uname -s)" == "Darwin" ]] && fl_mac=1
if (( fl_mac )); then
  fl_timeout="${FALSIFY_TIMEOUT:-300}"
else
  fl_timeout="${FALSIFY_TIMEOUT:-120}"
fi
# HOW LONG, honestly, and platform-aware: a progress line that understates by
# twenty times is how somebody decides a healthy run has hung and kills it,
# which costs them the whole phase and teaches them not to run it again. That
# happened: a banner promising "~45 MINUTES" on macOS, measured before
# fr_fork_cost_cap made the run serial, met a 110-minute run on 2026-08-28. So
# the figures are measured, and say when.
#
# On macOS the figure is the Mac agent's (feature-gaps review GAP-32, its
# 2026-12-05 note, PLAT-13): the whole corpus took about 62.5 hours at one
# worker, the targets this phase runs there, the container-only ones skipped
# (below), about 38; four workers ran a sample of group.sh 3.17 times faster
# with no verdict changed, so about 12 hours, if that scaling holds for the
# largest targets, which no Mac has measured under load yet (PLAT-14). repo.sh,
# build.sh, GAP-2's five small targets, its four schema targets,
# tests/integration/lib.sh, verify-on-host.sh and tests/integration/run.sh
# became targets after that measurement (between 2026-12-07 and
# 2026-12-13), so they are not in it,
# and the banner says more than 12 hours rather than understate them.
if (( fl_mac )); then
  # THE `(jobs=X, timeout=Y)` SUBSTRING IS AN ASSERTED CONTRACT, not prose.
  # tests/test-verify-exit-code.sh greps for it literally, so that an operator
  # who raised a knob can see in the log they paste back which one the run
  # actually used. An earlier version of this line put "→ 1 worker on macOS"
  # BETWEEN the two values and broke that grep -- on macOS only, because only
  # this branch changed, so CI stayed green and the failure surfaced as
  # `tests/lib-verify-repo.sh` not being green on the pristine tree, three
  # targets deep into a two-hour corpus run. Extra detail goes on its OWN line.
  sub "running the corpus (jobs=$fl_jobs, timeout=$fl_timeout) — up to 4 workers on macOS."
  sub "  EXPECT MORE THAN 12 HOURS: on a Mac on 2026-12-05 the targets it ran then"
  sub "  took about 38 hours at one worker, and four workers ran a sample 3.17x faster"
  sub "  (feature-gaps review GAP-32); repo.sh, build.sh, project-init.sh,"
  sub "  sync-to-projects.sh, tests/integration/lib.sh, verify-on-host.sh,"
  sub "  tests/integration/run.sh and six smaller targets since add what no Mac has"
  sub "  timed yet (383, 65, 132, 70, 39, 166, 104 and 15 worker-minutes on Linux)."
  sub "  It is not hung."
  sub "  FALSIFY_JOBS overrides; raise FALSIFY_TIMEOUT with it, because the clock is"
  sub "  what load eats first."
else
  sub "running the corpus (jobs=$fl_jobs, timeout=$fl_timeout) — hours, not minutes:"
  sub "  CI's four-worker jobs spent about 380 minutes on it (2026-11-27),"
  sub "  sandbox-common.sh adds about 200 more (2026-11-30), repo.sh about 100"
  sub "  (2026-12-07), build.sh about 15 (2026-12-08), project-init.sh and"
  sub "  sync-to-projects.sh about 30 and 20, estimated from their times here"
  sub "  (2026-12-10), GAP-2's four schema targets about 2 (2026-12-11),"
  sub "  tests/integration/lib.sh about 10 and verify-on-host.sh about 42"
  sub "  (2026-12-12), and tests/integration/run.sh about 26 (2026-12-13)."
fi
# THE TARGETS CI RUNS WITH ORACLE SELECTION, and how they run here. CI's
# project-K shards run FALSIFY_PROJECT_TARGET (project.sh), its common-K
# shards FALSIFY_COMMON_TARGET (sandbox-common.sh, GAP-2), its reposh-K
# shards FALSIFY_REPO_TARGET (repo.sh, GAP-2), its buildsh shard
# FALSIFY_BUILD_TARGET (build.sh, GAP-2), its projinit-K shards
# FALSIFY_PROJINIT_TARGET (project-init.sh, GAP-2) and its syncsh shard
# FALSIFY_SYNC_TARGET (sync-to-projects.sh, GAP-2), with --select-oracles
# --stop-at-kill: their oracles are the test files their rows in
# tests/falsify/targets.conf name, and without the flags every mutant runs
# all of them to the end, several times CI's cost. Every other shard runs
# without either flag. So
# this phase runs the corpus without those targets (--exclude-target), then
# each with the flags, each ratcheted on its own as CI's shards are (the
# user's choice, 2026-11-27, and for sandbox-common.sh 2026-11-30; repo.sh,
# build.sh, project-init.sh and sync-to-projects.sh joined by the same rule).
#
# The names are read from the workflow, not written here: this file is shared
# with mgd-ai-containers, whose falsify rows and workflow may differ, and run.sh
# refuses a name that matches no active row
# (tests/falsify/run.sh: `matches no active row`). With no workflow beside
# tests/, a key it does not set, or a name that is no active target, that
# target runs in the corpus pass, as it did before, and a NOTE says why; two
# keys naming one target run it once.
# tests/test-falsify-shards.sh checks by effect that Phase 6 and CI's shards run
# every target with the same flags.
#
# FALSIFY_SELECT and FALSIFY_STOP_AT_KILL are cleared for every run: run.sh reads
# them as the two flags, so one exported (a measurement left in the shell) would
# turn selection on for targets CI runs without it.
fl_sel=() fl_rows=()
fl_wf="$REPO_ROOT/.github/workflows/hermetic-checks.yml"
if [[ ! -f "$fl_wf" ]]; then
  sub "NOTE: no .github/workflows/hermetic-checks.yml beside tests/, so no target runs with CI's oracle selection: the corpus runs in one pass."
else
  if ! env -u FALSIFY_SELECT -u FALSIFY_STOP_AT_KILL bash "$TESTS_DIR/falsify/run.sh" --list-targets >/dev/null 2>&1; then
    sub "NOTE: tests/falsify/run.sh could not list the falsify targets, so no target runs with CI's oracle selection: the corpus runs in one pass."
  else
    for fl_key in FALSIFY_PROJECT_TARGET FALSIFY_COMMON_TARGET FALSIFY_REPO_TARGET FALSIFY_BUILD_TARGET FALSIFY_PROJINIT_TARGET FALSIFY_SYNC_TARGET; do
      # The value of the key in the falsify job only (from its `  falsify:` line
      # to the next job's), quotes and a trailing comment taken off, as YAML
      # reads it.
      fl_name="$(awk -v q="'" -v key="$fl_key" '
        /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { injob = ($0 ~ /^  falsify:/); next }
        /^[^ #]/ { injob = 0 }
        injob && $0 ~ ("^[[:space:]]+" key ":") {
          v = $0; sub(/^[^:]*:[[:space:]]*/, "", v); sub(/[[:space:]]+#.*$/, "", v); sub(/[[:space:]]+$/, "", v)
          if (length(v) > 1 && ((v ~ /^".*"$/) || (substr(v, 1, 1) == q && substr(v, length(v), 1) == q))) v = substr(v, 2, length(v) - 2)
          print v; exit
        }' "$fl_wf")"
      # Whether it is an active target is run.sh's to say, as it says for
      # --target: a path, or a basename (mgd-ai-containers lists its targets
      # under base/).
      if [[ -z "$fl_name" ]]; then
        sub "NOTE: the falsify job sets no $fl_key, so no target runs with CI's oracle selection by that key."
      elif fl_row="$(env -u FALSIFY_SELECT -u FALSIFY_STOP_AT_KILL bash "$TESTS_DIR/falsify/run.sh" --list-targets --target "$fl_name" 2>/dev/null)"; then
        # One target by run.sh's answer, not by the name: `x.sh` and `base/x.sh`
        # are one row in mgd-ai-containers.
        fl_row="${fl_row//$'\n'/ }"
        [[ " ${fl_rows[*]} " == *" $fl_row "* ]] || { fl_sel+=("$fl_name"); fl_rows+=("$fl_row"); }
      else
        sub "NOTE: the falsify job's $fl_key is '$(printf '%s' "$fl_name" | LC_ALL=C tr -cd '[:graph:]')', which is no active falsify target here: nothing runs with oracle selection by that key."
      fi
    done
  fi
fi
fl_excl=()
for fl_t in "${fl_sel[@]}"; do fl_excl+=(--exclude-target "$fl_t"); done

# ON macOS THE TARGETS THAT RUN ONLY IN A LINUX CONTAINER ARE SKIPPED (feature-
# gaps review GAP-32, the user's choice, 2026-12-06).
# tests/falsify/container-only.conf names them: scripts of the image and of repo.sh's seed
# container, which never run on a macOS host. Run there, their mutants measure
# the oracles on BSD userland, where the code never runs; they were about 24 of
# the 62.5 hours the corpus took on a Mac. Each name is matched against
# run.sh's own list, as the whole path or the end of one after a `/`
# (mgd-ai-containers lists `base/services.d/redis.sh` where the file says
# `services.d/redis.sh`), and the row it matched is what run.sh is handed:
# --exclude-target takes only a whole row or its basename. A name this tree has no target for
# is named and passed over: run.sh would refuse it
# (tests/falsify/run.sh: `matches no active row`). The corpus pass and the deep
# pass leave them out; check-ledger.sh skips the entries of targets a run did
# not measure.
fl_skip=()
if (( fl_mac )); then
  fl_co="$TESTS_DIR/falsify/container-only.conf"
  if [[ ! -f "$fl_co" ]]; then
    sub "NOTE: no tests/falsify/container-only.conf, so macOS skips no falsify target."
  elif ! fl_active="$(env -u FALSIFY_SELECT -u FALSIFY_STOP_AT_KILL bash "$TESTS_DIR/falsify/run.sh" --list-targets 2>/dev/null)"; then
    sub "NOTE: tests/falsify/run.sh could not list the falsify targets, so macOS skips no falsify target."
  else
    fl_none=()
    while IFS='|' read -r fl_t _ || [[ -n "$fl_t" ]]; do
      [[ "$fl_t" =~ ^[[:space:]]*(#|$) ]] && continue
      fl_hit=0
      while IFS= read -r fl_row; do
        [[ -n "$fl_row" ]] || continue
        fl_skip+=(--exclude-target "$fl_row"); fl_hit=1
      done < <(awk -v n="$fl_t" '{ r = $1; if (r == n || (length(r) > length(n) && substr(r, length(r) - length(n)) == "/" n)) print r }' <<< "$fl_active")
      (( fl_hit )) || fl_none+=("$fl_t")
    done < "$fl_co"
    sub "NOTE: macOS skips the $(( ${#fl_skip[@]} / 2 )) falsify targets that run only inside a Linux container"
    sub "      (tests/falsify/container-only.conf): on BSD userland their verdicts say nothing CI's do not."
    (( ${#fl_none[@]} == 0 )) \
      || sub "NOTE: tests/falsify/container-only.conf names ${#fl_none[@]} that this tree has no falsify target for, and skips nothing for them: ${fl_none[*]}"
  fi
fi

# One run of the corpus, or of one target, and its ratchet: $1 is what the
# summary calls it ("" for the corpus, else the target), $2 its log, the rest
# run.sh's arguments. A run that fails sets fl_keep and fails the phase, and the
# next run still happens: each is scored on its own.
fl_pass() {
  local name="$1" log="$2"; shift 2
  local tot unp al errs
  if env -u FALSIFY_SELECT -u FALSIFY_STOP_AT_KILL bash "$TESTS_DIR/falsify/run.sh" "$@" > "$log" 2>&1; then
    { grep -E '^falsify: --jobs auto ' "$log" || true; } \
      | sed 's/^falsify: //' | while IFS= read -r l; do sub "$l"; done
    # BASELINE and NOTE are in this filter because leaving them out cost a day.
    # BASELINE is each oracle's honest cost on a quiet machine — the number that
    # tells "this oracle is slow" apart from "this machine was loaded", and the
    # single most informative record when a control goes over its ceiling. NOTE
    # carries the control diagnostics, including `control-clock`, which says how
    # late the watchdog NOTICED as distinct from how long the oracle ran. Both
    # were being computed and then discarded: the corpus log is a mktemp that is
    # deleted whenever the run is clean, so on a green run the only copy of them
    # went with it (backlog F47, in a place the F47 fix did not reach). Not the
    # notes a run writes per mutant: the failline note every kill carries (bugs
    # review TST-29), two thousand of which would bury the rest, and a red
    # ratchet quotes the ones it needs; nor oracle selection's per-mutant
    # selection-miss, selection-rerun and order-rerun. The log keeps them all.
    LC_ALL=C grep -aE '^(BASELINE|TARGET|TOTAL|ASSERTLESS|SKIPPED|UNATTEMPTED|CONTROL|CONTROLS|NOTE)\|' "$log" | LC_ALL=C grep -avE '^NOTE\|(failline|selection-miss|selection-rerun|order-rerun)\|' | sed 's/^/  /' | while IFS= read -r l; do sub "$l"; done
    # HOW MUCH WAS ACTUALLY MEASURED. An UNPROVEN mutant produced no verdict at
    # all, so a run with many of them is measuring less than its pass suggests —
    # and the pass is honest only if that is said out loud rather than left in
    # stderr notes. Measured on macOS (upstream tree, same corpus): 4 unproven on
    # Linux against 14 and then 35 on the same commit, i.e. the number moves with
    # machine load, not with code.
    tot="$(awk -F'|' '$1=="TOTAL" {print $3; exit}' "$log")"
    unp="$(awk -F'|' '$1=="TOTAL" {print $6; exit}' "$log")"
    if [[ -n "$tot" && -n "$unp" && "$tot" -gt 0 ]]; then
      sub "verdicts obtained for $(( tot - unp ))/$tot mutants ($(( (tot - unp) * 100 / tot ))%)"
      # ADVISORY HERE, A GATE IN CI, and the asymmetry is the same one --strict
      # already draws: ubuntu-latest is the REFERENCE environment and passes
      # --max-unproven-pct 10 (the same 10 as below, one concept with one number),
      # while a developer host legitimately times out and failing it here would be
      # the everywhere-at-once mistake backlog F27 records.
      if (( unp * 100 / tot >= 10 )); then
        fl_keep=1
        sub "NOTE: $unp mutant(s) timed out and were not measured. FALSIFY_TIMEOUT"
        sub "      (now $fl_timeout) raises the per-mutant clock and each test's own floor;"
        sub "      FALSIFY_TEST_CLOCK=0 drops the tests' own clocks; FALSIFY_JOBS (now"
        sub "      $fl_jobs) lowers the load. Not a failure HERE: an unproven mutant is"
        sub "      machine state, not a property of the code. CI gates on it."
      fi
    fi
    # KILLS WITH NO ASSERTION ATTACHED. Reported here rather than gated, but for
    # the OPPOSITE reason to the unproven note above: that one is advisory because
    # a timeout is machine state, while this one is a property of the oracle's
    # code and should read the same everywhere. Which is exactly why it is worth
    # printing on a host — a non-zero here against CI's zero means an oracle
    # aborts on macOS and nowhere else, and that is a finding, not load.
    al="$(awk -F'|' '$1=="ASSERTLESS" {print $2; exit}' "$log")"
    if [[ -n "$al" && "$al" -gt 0 ]]; then
      fl_keep=1
      sub "NOTE: $al kill(s) arrived with NO assertion — the oracle exited non-zero"
      sub "      without printing a FAIL: line. CI gates this at 0, so a non-zero here"
      sub "      is platform-specific and worth chasing. Grep the kept run log named"
      sub "      at the end of this phase for 'KILLED WITH NO ASSERTION ATTACHED' —"
      sub "      it names each mutant, and nothing else records which ones they were."
    fi
    # The ratchet is a SEPARATE step, as in CI: run.sh's stdout is the record and
    # its exit status is an independent signal, and a pipeline would discard one.
    if bash "$TESTS_DIR/falsify/check-ledger.sh" \
         --run-output "$log" --ledger "$TESTS_DIR/falsify/survivors.txt"; then
      sub "survivor ledger${name:+ ($name pass)}: OK"
    else
      fl_keep=1
      phase_fail 6 "the survivor-ledger ratchet rejected tests/falsify/survivors.txt${name:+ for the $name pass}"
    fi
  else
    fl_keep=1
    sub "${name:-corpus}${name:+ pass} exit: non-zero"
    # THE `ERROR:` LINES FIRST, AND UNCONDITIONALLY. `falsify:` is run.sh's
    # ROUTINE progress channel — one note per timed-out mutant, and a loaded
    # machine produces dozens — while `ERROR:` is the reason it gave up. Matching
    # both in one grep and taking `tail -10` therefore shows ten timeout notes and
    # DROPS the only line that says what went wrong. Not hypothetical: a macOS
    # A Phase 6 run in mgd-ai-containers on 2026-08-17 reported "the corpus did
    # not complete" above exactly ten TIMEOUT notes, with the cause nowhere on
    # screen — the same shape as the `head -1` truncation this project has now
    # fixed three times. The two channels are read separately: every ERROR line,
    # then a tail of the notes for context.
    errs="$(grep -E '^ERROR:' "$log" || true)"
    if [[ -n "$errs" ]]; then
      while IFS= read -r l; do sub "$l"; done <<< "$errs"
    else
      sub "(run.sh printed no ERROR: line — the notes below are all it said)"
    fi
    grep -E '^falsify:' "$log" | tail -6 | while IFS= read -r l; do sub "$l"; done
    if [[ -z "$name" ]]; then
      phase_fail 6 "the falsify corpus did not complete — the ledger was not scored"
    else
      phase_fail 6 "the falsify $name pass did not complete — its ledger entries were not scored"
    fi
  fi
}
if [[ -n "$fl_run" ]]; then
  fl_pass "" "$fl_run" "${fl_excl[@]}" "${fl_skip[@]}" --jobs "$fl_jobs" --timeout "$fl_timeout"
fi
declare -A fl_sel_log=()
for fl_t in "${fl_sel[@]}"; do
  sub "running $fl_t with oracle selection, as CI does (jobs=$fl_jobs, timeout=$fl_timeout): --select-oracles --stop-at-kill"
  fl_l="$(mktemp "${TMPDIR:-/tmp}/verify-pass.XXXXXX")" && [[ -n "$fl_l" ]] || { phase_fail 6 "mktemp failed — the $fl_t pass has nowhere to write its run"; continue; }
  fl_sel_log["$fl_t"]="$fl_l"
  fl_pass "$fl_t" "$fl_l" --target "$fl_t" --select-oracles --stop-at-kill --jobs "$fl_jobs" --timeout "$fl_timeout"
done
# THE DEEP PASS (feature-gaps review GAP-4): the targets tests/falsify/deep.conf
# names, each under only the extra operators it earned there (stmt-delete),
# scored against the same ledger. CI runs it as the falsify job's `deep` shard;
# check-ledger.sh scopes each run by the operators it used, so neither pass
# calls the other's entries stale.
# A deep pass whose every target the macOS skips removed has nothing to run, and
# run.sh refuses it (tests/falsify/run.sh: `no target of this selection is in`):
# upstream's deep.conf keeps version.sh, but three of its four rows are
# container-only, and another tree's need not keep one. Asked first, with
# --list-targets, and only then; any other refusal still fails the pass below.
# Captured, not piped into grep: under pipefail run.sh's refusal would be the
# pipeline's status whatever grep found.
fl_deep_none=0
if (( ${#fl_skip[@]} > 0 )); then
  fl_dl="$(env -u FALSIFY_SELECT -u FALSIFY_STOP_AT_KILL bash "$TESTS_DIR/falsify/run.sh" --deep --list-targets "${fl_skip[@]}" 2>&1 >/dev/null)"
  [[ "$fl_dl" == *'no target of this selection is in'* ]] && fl_deep_none=1
fi
if (( fl_deep_none )); then
  sub "NOTE: every target of the deep pass runs only inside a Linux container, so macOS skips the deep pass."
fi
fl_deep=""
if (( ! fl_deep_none )); then
  fl_deep="$(mktemp "${TMPDIR:-/tmp}/verify-deep.XXXXXX")" && [[ -n "$fl_deep" ]] || phase_fail 6 "mktemp failed — the deep pass has nowhere to write its run"
fi
if [[ -n "$fl_deep" ]]; then
  sub "running the deep pass (run.sh --deep, jobs=$fl_jobs, timeout=$fl_timeout)"
  if env -u FALSIFY_SELECT -u FALSIFY_STOP_AT_KILL bash "$TESTS_DIR/falsify/run.sh" --deep "${fl_skip[@]}" --jobs "$fl_jobs" --timeout "$fl_timeout" > "$fl_deep" 2>&1; then
    grep -E '^(TARGET|TOTAL|ASSERTLESS|SKIPPED|UNATTEMPTED|CONTROLS)\|' "$fl_deep" | sed 's/^/  /' | while IFS= read -r l; do sub "$l"; done
    if bash "$TESTS_DIR/falsify/check-ledger.sh" \
         --run-output "$fl_deep" --ledger "$TESTS_DIR/falsify/survivors.txt"; then
      sub "survivor ledger (deep pass): OK"
    else
      fl_keep=1
      phase_fail 6 "the survivor-ledger ratchet rejected tests/falsify/survivors.txt for the deep pass"
    fi
  else
    fl_keep=1
    sub "deep pass exit: non-zero"
    { grep -E '^ERROR:' "$fl_deep" || true; } | while IFS= read -r l; do sub "$l"; done
    phase_fail 6 "the falsify deep pass did not complete — its ledger entries were not scored"
  fi
fi
# THE LOG IS THIS PHASE'S EVIDENCE, NOT ITS SCRATCH. Everything above prints a
# SUMMARY drawn out of $fl_run — a count of assertless kills, a count of unproven
# mutants, six of however many notes — while the file itself is the only place
# the per-mutant `MUTANT|<verdict>|<identity>|…` records and the per-occurrence
# `falsify:` warnings exist at all. Deleting it unconditionally meant the two
# notes that say GO READ THIS named a file with no printed path that was already
# gone (backlog F47). Measured: the 2026-08-20 macOS run reported ASSERTLESS|2|227
# — the first time that counter has ever fired, and platform-specific by
# construction since CI holds --max-assertless 0 — and both identities became
# unrecoverable the moment the phase ended.
#
# Kept only when something above pointed into it, so a verification with nothing
# to chase still leaves nothing behind; a fix that merely dropped the delete
# would fill $TMPDIR with a full corpus log per run. tests/test-verify-exit-code.sh
# asserts both directions.
if (( fl_keep )); then
  [[ -n "$fl_run" ]] && sub "corpus run log kept at: $fl_run"
  for fl_t in "${fl_sel[@]}"; do
    [[ -n "${fl_sel_log[$fl_t]:-}" ]] && sub "$fl_t pass log kept at: ${fl_sel_log[$fl_t]}"
  done
  [[ -n "${fl_deep:-}" ]] && sub "deep pass log kept at: $fl_deep"
  sub "  One MUTANT|<verdict>|<identity>|… record per mutant, plus every falsify:"
  sub "  note — the detail the summaries above are counts of. Nothing else will"
  sub "  remove it."
else
  rm -f ${fl_run:+"$fl_run"} "${fl_sel_log[@]}" ${fl_deep:+"$fl_deep"}
fi
fi

# ── Phase 4: the runtime integration corpus ─────────────────────────────────────
# Delegation, not duplication. This script owns three jobs and no test logic: the
# environment banner (Phase 0), a sensible default selection (everything — a
# human running locally wants full coverage), and platform-specific remediation
# hints on failure. The cases themselves live in tests/integration/cases/ and are
# the SAME ones CI runs; CI simply selects a cheaper subset by tag.
#
# The old Phase 3 is why this matters: it kept bind-mounting ~/.rvm for two full
# rounds after the volume fix landed, because it re-implemented what sandbox.sh
# does instead of calling it. A verifier that drifts from what it verifies is
# worse than no verifier.
if want_phase 4; then
say "PHASE 4 — runtime integration corpus (tests/integration/run.sh)"
IT_RUNNER="$TESTS_DIR/integration/run.sh"
if [[ ! -x "$IT_RUNNER" && ! -f "$IT_RUNNER" ]]; then
  sub "SKIP: $IT_RUNNER not found — nothing to delegate to."
  phase_fail 4 "$IT_RUNNER not found — the corpus did not run"
else
  sub "capabilities detected on this host:"
  bash "$IT_RUNNER" --list-caps 2>&1 | sed "s/^/$LOG_PREFIX     /"
  # No --tags: a human running this locally wants the whole corpus, including
  # the slow and needs-dns cases CI excludes on cost.
  bash "$IT_RUNNER" --require security ${IT_EXTRA_ARGS:-} 2>&1 | sed "s/^/$LOG_PREFIX   /"
  it_rc="${PIPESTATUS[0]:-1}"
  sub "PHASE 4 exit: $it_rc"
  if [[ "$it_rc" -ne 0 ]]; then
    phase_fail 4 "integration corpus exited $it_rc"
    sub "remediation hints for this platform:"
    if command -v colima >/dev/null 2>&1; then
      sub "  * ipset/NFLOG need the Colima VM's kernel modules. If the security"
      sub "    cases report 'requires: netadmin', restart with more headroom:"
      sub "      colima stop && colima start --cpu 6 --memory 12 --disk 120"
      sub "  * a bind-mount source outside \$HOME is NOT shared with the VM."
    else
      sub "  * ipset/NFLOG need ip_set and nfnetlink_log on this kernel:"
      sub "      sudo modprobe ip_set nfnetlink_log"
      sub "  * a rootless daemon cannot grant NET_ADMIN; the security cases will"
      sub "    report 'requires: netadmin' rather than silently passing."
    fi
  fi
fi
fi

# No "regenerate your allowlists" advice here any more, deliberately. Phases 1-3
# were what clobbered the developer's generated allowlist-*.txt — they invoked
# build.sh with their own SMOKE_CONF/NATIVE_CONF/RUBY_CONF and never put the real
# ones back. Phase 4 — the only phase that invokes build.sh — delegates to
# tests/integration/run.sh, which
# snapshots those files before it builds and restores them in its own EXIT trap
# (`snapshot_real_allowlists`/`restore_real_allowlists`, skipped entirely under
# --reuse-image because no build ran). Telling the operator to repair something
# that was not broken teaches them to ignore the line that matters.
say "DONE."

# ── Verdict ─────────────────────────────────────────────────────────────────────
# Reprinted here because the per-phase failures scrolled past thousands of lines
# of build output, and because a CI log is read from the bottom.
if [[ -n "$FAILED_PHASES" ]]; then
  say "RESULT: FAILED — $(printf '%s\n' "$FAILED_PHASES" | grep -c .) phase(s) of [$PHASES]"
  while IFS='|' read -r n why; do
    [[ -n "$n" ]] && sub "phase $n: $why"
  done <<< "$FAILED_PHASES"
  exit 1
fi
say "RESULT: PASSED — phases [$PHASES]"
