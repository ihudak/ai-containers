#!/usr/bin/env bash
# bash-floor.sh — the single declaration of this project's minimum bash version.
#
# SOURCED, never executed. Every host entry point sources this (directly, or via
# sandbox-common.sh) so an unsupported bash produces one clear message instead of
# a cryptic `local: -A: invalid option` somewhere in the middle of a run.
#
# 5.1 rather than the 4.3 this guard enforced before increment 4: macOS needs a
# Homebrew bash at ANY floor above 3.2, so the raise costs macOS users nothing,
# and every current Linux target clears it (Ubuntu 22.04+, Debian 11+,
# RHEL/Rocky 9+, and the container base ubuntu:24.04 at 5.2.21). The only
# realistic exclusion is a RHEL 8 workstation, and only for host scripts.
#
# THE FLOOR IS DECLARED HERE AND NOWHERE ELSE. tests/test-bash-floor.sh fails if
# a second definition appears; tests/bash-dialect-lint.sh reads these values to
# decide which constructs are permitted.

if [[ -n "${_AI_CONTAINERS_BASH_FLOOR_SOURCED:-}" ]]; then
  return 0 2>/dev/null || exit 0
fi
_AI_CONTAINERS_BASH_FLOOR_SOURCED=1

AI_CONTAINERS_BASH_FLOOR_MAJOR=5
AI_CONTAINERS_BASH_FLOOR_MINOR=1

# The container image whose bash IS the declared floor, used by
# .github/workflows/hermetic-checks.yml's suite-floor job and by
# verify-on-host.sh's Phase 5. Declared as a MAP keyed on the floor above, not
# as a free variable: a floor raised without a matching image would silently
# return the floor to ASSERTED rather than TESTED — the exact defect suite-floor
# exists to prevent. An unmapped floor yields the empty string, and every
# consumer treats that as a hard failure rather than a default.
# shellcheck disable=SC2034  # consumed by verify-on-host.sh and tests/test-bash-floor.sh, which source this file
case "${AI_CONTAINERS_BASH_FLOOR_MAJOR}.${AI_CONTAINERS_BASH_FLOOR_MINOR}" in
  5.1) AI_CONTAINERS_BASH_FLOOR_IMAGE="ubuntu:22.04" ;;
  5.2) AI_CONTAINERS_BASH_FLOOR_IMAGE="ubuntu:24.04" ;;
  *)   AI_CONTAINERS_BASH_FLOOR_IMAGE="" ;;
esac

if (( BASH_VERSINFO[0] < AI_CONTAINERS_BASH_FLOOR_MAJOR \
   || (BASH_VERSINFO[0] == AI_CONTAINERS_BASH_FLOOR_MAJOR \
       && BASH_VERSINFO[1] < AI_CONTAINERS_BASH_FLOOR_MINOR) )); then
  echo "ERROR: bash >= ${AI_CONTAINERS_BASH_FLOOR_MAJOR}.${AI_CONTAINERS_BASH_FLOOR_MINOR} is required (running ${BASH_VERSION:-unknown})." >&2
  echo "       On macOS: brew install bash, then run the scripts with the newer bash." >&2
  exit 1
fi

# ── What every entry point needs besides, since it sources this file first ───
# Only whole paths in PATH. An empty entry, or one like `.` or `bin`, is the folder the
# script was started in, which an agent can have written: these scripts ask for programs that
# many systems lack (gtimeout, greadlink), and took them from there. Not covered: bash itself
# and what runs before this line, which such an entry at the front of PATH can replace.
#   A ~ that nobody expanded, as in PATH="~/bin:$PATH", bash takes for your home folder all the
# same, so it is written out here; what bash starts would look for a folder of that name where
# it is. Another user's, ~name/bin, which bash takes too, is left out.
_whole_paths() {
  local entry rest="$PATH:" kept=""
  while [[ -n "$rest" ]]; do
    entry="${rest%%:*}" rest="${rest#*:}"
    if [[ "$entry" == \~ || "$entry" == \~/* ]] && [[ "${HOME:-}" == /* ]]; then entry="$HOME${entry#\~}"; fi
    [[ "$entry" != /* ]] || kept+=":$entry"
  done
  # Never left empty: that too would be the folder one is in.
  PATH="${kept#:}"; PATH="${PATH:-/usr/bin:/bin}"
}
_whole_paths

# own_git <git argument>…: git in the checkout of ai-containers itself, for the scripts that its
# maintainers run. Agents work in that checkout, and git goes by the settings it holds. Those
# by which these commands would start a program are off: core.fsmonitor, log.showSignature, and a
# fetch of what a partial clone lacks. None of these commands runs a hook. After 30 s it is
# ended, with 124 as timeout(1) says it, since git waits for ever where a pipe is among the
# settings. bash alone keeps the time: a Mac need not have timeout(1). Not covered: a version
# manager that stands in for git, which reads in the folder one is in which git to run; the
# scripts for users start theirs from / (sandbox.sh: `_rd_run()`).
_own_git_secs=30
own_git() {
  local pid rc=0 watch
  GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none \
    git --no-pager -c core.fsmonitor=false -c log.showSignature=false "$@" &
  pid=$!
  # It waits for a line that says git has ended. Without one, after that time or because this
  # shell is gone, it ends git, whose number is its own till then. Neither of the two hears a
  # Ctrl-C, which ends this shell alone.
  exec {watch}> >(exec >/dev/null 2>&1; IFS= read -r -t "$_own_git_secs" _ || kill -KILL "$pid")
  wait "$pid" 2>/dev/null || rc=$?
  ( printf '\n' >&"$watch" ) 2>/dev/null || true
  exec {watch}>&-
  (( rc != 137 )) || rc=124
  return "$rc"
}
