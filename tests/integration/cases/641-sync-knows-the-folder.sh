#!/usr/bin/env bash
# summary:  before a sync copies a folder of the host, it can tell in the container whether docker shows it that very one
# tags:     volumes security fast
# requires: docker
#
# `./repo.sh sync` looks at the folder first, and docker looks later: a container that can write above it could
# have put a link to another one there meanwhile, and that one would be copied, as root, into a volume that
# containers get (repo.sh: `_src_copy()`). So the program compares inside, by what the file sharing passes on:
# device and inode on Linux, when the folder was made with Colima, the inode alone with Docker Desktop on a Mac.
# Only a real docker says which of them holds. Where none did, the sync could only look before and after, and
# this case fails: then docs/security.md has to say so.
#
# The folder of the run itself and the source are given as the launcher gives them. Then the number and the time
# of another folder are, as if that one had been looked at.
#
# Mutation 641-sync-takes-any-folder demonstrates this case failing.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/../lib-copies.sh"
# shellcheck source=/dev/null
source "$IT_REPO_DIR/sandbox-common.sh" >/dev/null 2>&1 || { fail "sandbox-common.sh can be read"; it_finish; }
eval "$(grep -m1 "^_seed_same_prog='" "$IT_REPO_DIR/repo.sh")"
[[ -n "${_seed_same_prog:-}" ]] || { fail "repo.sh has the program that compares"; it_finish; }

seed="ai-containers-it-seed-641"
w="$(it_scratch)"; mkdir "$w/ctx" "$w/src" "$w/other" "$w/own"; echo mine > "$w/src/f"
docker build -q -t "$seed" -f "$IT_REPO_DIR/Dockerfile.seed" "$w/ctx" >"$w/build.log" 2>&1 \
  || { fail "the seed image did not build: $(tail -3 "$w/build.log")"; it_finish; }

# looks <the folder that was looked at> → what the program says of $w/src, and what it leaves in the run's own folder.
looks() {
  local out rc=0
  rm -f "$w/own"/*
  out="$(docker run --rm --pull=never --label "$IT_LABEL" ${IT_SELINUX_OPT:+"$IT_SELINUX_OPT"} --entrypoint bash \
    -v "$w/src:/src:ro" -v "$w/own:/own" -e "AI_OWN_ID=$(_ac_dev_ino "$w/own")" -e "AI_SRC_ID=$(_ac_dev_ino "$1")" \
    -e "AI_OWN_BORN=$(_ac_born "$w/own")" -e "AI_SRC_BORN=$(_ac_born "$1")" "$seed" -c "${_seed_same_prog}echo copies" 2>&1)" || rc=$?
  printf '%s|%s|%s' "$rc" "$out" "$(cd "$w/own" && echo *)"
}
assert_same "the folder that was looked at: the program can tell that it is, and goes on" "0|copies|began same" "$(looks "$w/src")"
got="$(looks "$w/other")"
if [[ "$got" == "94|ERROR: docker shows another folder than the source that was looked at"*"|*" ]]; then pass "another one: nothing is copied, and that is said"
else fail "another one: nothing is copied, and that is said: $got"; fi

docker rmi "$seed" >/dev/null 2>&1 || true
it_finish
