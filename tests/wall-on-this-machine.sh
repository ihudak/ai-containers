#!/usr/bin/env bash
# tests/wall-on-this-machine.sh — tests/test-copy-wall.sh with the real wall of this machine.
#
# The hermetic suite has no docker, so it meets a fake one. This is for a machine that has: a
# runner of integration.yml, and those that show what no other can, SELinux and x86_64 with its
# 32-bit calls among them.
#
# WHAT IT DOES. In a temporary folder of its own it makes scratch repositories, and runs some
# hundred small programs that try to write, delete, rename, connect and signal where they may
# not. Each is run twice: inside the wall, and before that WITHOUT it, where it does that damage
# to a folder, a file and a process that were made for it, and to nothing else. Two old states of
# copy-make.sh with known faults run in the same way. No root, no setting of yours is changed.
# WHAT IT LEAVES. Where the helper image is not there it is built, which takes the network, and
# removed again; docker keeps the Alpine image it is built from and what its build cache holds.
#
# It prints what the machine is, PASS and FAIL lines, SKIP for what was not tried though it could
# be here, NOT HERE for what belongs to another kind of machine. The last line is one of
#   ALL WELL    nothing failed, and nothing was skipped
#   NOT ALL ASKED: <n>    nothing failed, but so much was skipped (status 1)
#   NOT WELL    (status 1)
#
#   bash tests/wall-on-this-machine.sh          some five minutes
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
[[ -f Dockerfile.seed ]] || cd base || exit 1
engine="$PWD" image=ai-containers-seed made="" bad=0
tests="$engine/tests"; [[ -d "$tests" ]] || tests="${engine%/*}/tests"
work="$(mktemp -d "${TMPDIR:-/tmp}/wall-on-this-machine.XXXXXX")" || exit 1
trap '[[ -z "$made" ]] || docker image rm "$image" >/dev/null 2>&1; chmod -R u+rwX "${work:?}" 2>/dev/null; rm -rf "${work:?}"' EXIT
check() { if [[ "$2" == "$3" ]]; then printf 'PASS: %s\n' "$1"; else printf 'FAIL: %s: expected [%s], got [%s]\n' "$1" "$2" "$3"; bad=1; fi; }

# What says whether SELinux is on is not among the programs of an ordinary user everywhere.
selinux="$(PATH="$PATH:/usr/sbin:/sbin" getenforce 2>/dev/null)" || selinux=""
printf 'machine: %s, bash %s, %s\n' "$(uname -srm)" "$BASH_VERSION" "$(git --version)"
if [[ "$OSTYPE" == linux* ]]; then
  printf 'system: %s; SELinux: %s\n' "$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release 2>/dev/null)" "${selinux:-none}"
  printf 'docker: %s; %s\n' "$(docker version --format 'client {{.Client.Version}}, server {{.Server.Version}}, Linux {{.Server.KernelVersion}}' 2>&1 | head -n 1)" "$(docker info --format '{{.OperatingSystem}} {{json .SecurityOptions}}' 2>&1 | head -n 1)"
  # That is what decides, not getenforce: docker can run without it on a system that has it.
  case "$(docker info --format '{{json .SecurityOptions}}' 2>/dev/null)" in
    *name=selinux*) echo "docker runs with SELinux: YES" ;; *) echo "docker runs with SELinux: no, so this run says nothing about it" ;;
  esac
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
# A system with SELinux is one that this is run on for that. WSL's is none: its kernel has it, and
# nobody uses it.
if [[ "$OSTYPE" == linux* && -d /sys/fs/selinux && "$(docker info --format '{{json .SecurityOptions}}' 2>/dev/null)" != *name=selinux* ]]; then
  if [[ -z "$selinux" || "$selinux" == Disabled ]]; then echo "NOT HERE: whether the wall holds with SELinux: the kernel has it, and it is not in use"
  else echo "SKIP: whether the wall holds with SELinux: this system has it, and docker runs without" | tee -a "$work/log"; fi
fi
skipped="$(grep -acE '^(SKIP|NOTE: no docker)' "$work/log")"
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
if (( bad )); then echo "NOT WELL"
elif (( skipped )); then grep -aE '^(SKIP|NOTE: no docker)' "$work/log"; echo "NOT ALL ASKED: $skipped"; bad=1
else echo "ALL WELL"; fi
exit "$bad"
