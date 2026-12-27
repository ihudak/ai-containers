#!/usr/bin/env bash
# tests/wall-on-this-machine.sh — tests/test-copy-wall.sh with the real wall of this machine.
#
# The hermetic suite has no docker, so it meets a fake one. This is for a machine that has: a
# runner of integration.yml, and those that show what no other can, SELinux and x86_64 with its
# 32-bit calls among them. It prints what the machine is, then PASS and FAIL lines, and ends
# with status 0 only where all was asked and nothing failed. It leaves nothing behind: the
# helper image goes again if it was not there.
#
#   bash tests/wall-on-this-machine.sh          some four minutes; no root, no setting
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
[[ -f Dockerfile.seed ]] || cd base || exit 1
engine="$PWD" image=ai-containers-seed made="" bad=0
tests="$engine/tests"; [[ -d "$tests" ]] || tests="${engine%/*}/tests"
work="$(mktemp -d "${TMPDIR:-/tmp}/wall-on-this-machine.XXXXXX")" || exit 1
trap '[[ -z "$made" ]] || docker image rm "$image" >/dev/null 2>&1; chmod -R u+rwX "${work:?}" 2>/dev/null; rm -rf "${work:?}"' EXIT
check() { if [[ "$2" == "$3" ]]; then printf 'PASS: %s\n' "$1"; else printf 'FAIL: %s: expected [%s], got [%s]\n' "$1" "$2" "$3"; bad=1; fi; }

printf 'machine: %s, bash %s, %s\n' "$(uname -srm)" "$BASH_VERSION" "$(git --version)"
if [[ "$OSTYPE" == linux* ]]; then
  printf 'system: %s; SELinux: %s\n' "$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release 2>/dev/null)" "$(getenforce 2>/dev/null || echo none)"
  printf 'docker: %s; %s\n' "$(docker version --format 'client {{.Client.Version}}, server {{.Server.Version}}, Linux {{.Server.KernelVersion}}' 2>&1 | head -n 1)" "$(docker info --format '{{.OperatingSystem}} {{json .SecurityOptions}}' 2>&1 | head -n 1)"
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    for try in 1 2 3; do
      docker build -q -t "$image" -f Dockerfile.seed "$engine" >/dev/null 2>"$work/build" && { made=1; break; }
      echo "building $image failed, try $try of 3: $(tail -n 1 "$work/build")"; sleep 10
    done
    check "the helper image is there" 1 "${made:-0}"
  fi
  before="$(docker ps --all --quiet | sort)"
fi
mkdir "$work/tmp"
TMPDIR="$work/tmp" bash "$tests/test-copy-wall.sh" 2>&1 | tee "$work/log"
check "tests/test-copy-wall.sh ends well" 0 "${PIPESTATUS[0]}"
check "and asked everything" "" "$(grep -aE '^(SKIP|NOTE: no docker)' "$work/log")"
check "no temporary folder stays" "" "$(ls -A "$work/tmp")"
if [[ "$OSTYPE" == linux* ]]; then
  # A launch of yours can be copying at this very moment, so it is asked for a while.
  for (( i = 0; i < 20; i++ )); do
    left="$(comm -13 <(printf '%s\n' "$before") <(docker ps --all --quiet --filter name=ai-containers-copying- | sort))"
    [[ -n "$left" ]] || break
    sleep 1
  done
  check "no container stays" "" "$left"
fi
(( bad == 0 )) && echo "ALL WELL" || echo "NOT WELL"
exit "$bad"
