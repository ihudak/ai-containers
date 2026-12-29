#!/usr/bin/env bash
# lib-build-guard.sh — build_guard_check <engine dir>: does sourcing build.sh stop at its guard?
#
# Sourced, build.sh must return at `(return 0 2>/dev/null) && return 0`. If the
# guard let a source go on, it would run the build, whose provenance digest
# (sandbox-common.sh: `ai_containers_config_digest()`) sources build.sh again,
# without end, against whatever docker and HOME the test has: run so, one such
# test reached the host's `docker build` and wrote ~/.ai-containers (bugs review
# TST-56). So every test that sources build.sh, runs it as far as its build, or
# computes its digest calls this first, before any of that, at the start of a
# line and with a `||` that stops the test (the sweep looks for that shape):
#
#   # shellcheck source=lib-build-guard.sh
#   source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
#   build_guard_check "$REPO_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }
#
# It sources build.sh with a sandbox.conf that check_config refuses, so a broken
# guard stops at once. It uses the caller's pass and fail, and returns 1 after
# the FAIL line; the caller prints its own summary and stops, since every later
# reach of build.sh would recurse. tests/test-build-guard.sh checks this function
# against stub engines and sweeps tests/ for a file that reaches build.sh first.

build_guard_check() {   # <the engine directory whose build.sh the test reaches>
  local eng="$1" d out rc
  # With its place: without, a Mac's mktemp makes it elsewhere than in TMPDIR (TST-78).
  d="$(mktemp -d "${TMPDIR:-/tmp}/build-guard.XXXXXX")" && [[ -n "$d" ]] || { fail "build_guard_check: mktemp -d failed"; return 1; }
  printf 'ruby=off\n' > "$d/refused.conf"
  out="$(SANDBOX_CONF="$d/refused.conf" bash -c 'source "$1/build.sh" && echo SOURCED-OK' _ "$eng" 2>&1)"
  rc=$?
  rm -rf "${d:?}"
  if [[ "$rc" -eq 0 && "$out" == *SOURCED-OK* ]]; then
    pass "sourcing build.sh runs none of its build"
    return 0
  fi
  fail "sourcing build.sh ran its build or failed (rc=$rc): $out"
  printf 'Stopping: every later source or run of build.sh would run the build too, and recurse.\n'
  return 1
}
