#!/usr/bin/env bash
# summary:  two homes on one Docker: nobody writes to a repository's volume while the other copies from it, and a claim goes with its process
# tags:     volumes fast
# requires: docker launcher
#
# A second user, or another WSL distribution, keeps records of its own in ~/.ai-containers, and sees of this
# home only what Docker has. So a small container stands for each claim (sandbox-common.sh:
# `_base_hold()`), and reads from a pipe that only the claiming process has open. The hermetic
# test (tests/test-repo-base-claim.sh) has a stand-in for that. Here Docker itself has to list it to the other home
# before anything begins, and to end it when the process is killed, or Docker's own client: a claim
# that stayed would lock the other home out, and nobody there could tell that it is an old one.
#
# Mutation 666-claim-without-label demonstrates it failing.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/../lib-copies.sh"

fixture_scope_init || it_finish
export REPO_BACKEND=volume REPO_SEED_IMAGE=ai-containers-it-seed
CW="$(it_scratch)"; mkdir -p "$CW/source" "$CW/ctx" "$CW/home-2"; printf 'first\n' > "$CW/source/MARKER"
docker build -q -t "$REPO_SEED_IMAGE" -f "$IT_REPO_DIR/Dockerfile.seed" "$CW/ctx" >"$CW/build.log" 2>&1 || { fail "the seed image did not build"; sed 's/^/     /' "$CW/build.log"; it_finish; }
launcher_script repo.sh add app "$CW/source"
[[ "$IT_SCRIPT_RC" == 0 ]] || { fail "repo.sh add app"; sed 's/^/     /' "$IT_SCRIPT_OUT"; it_finish; }
base="$(repo_fixture_volume_name app)"

# A process of the other home, which claims the volume and holds that until its file is gone.
cat > "$CW/hold.sh" <<'H'
source "$1/sandbox-common.sh"
rc=0; repo_base_claim "$2" "$3" || rc=$?
printf '%s|%s\n' "$rc" "$BASE_HOLDER" > "$4.said"
[[ "$rc" == 0 ]] || exit 0
printf '%s\n' "${_base_pids[$2]}" > "$4.client"
while [[ -e "$4" ]]; do sleep 0.1; done
if repo_base_still "$2"; then echo stands; else echo ended; fi > "$4.end"
repo_base_release "$2"
H
other_home() {   # <what> → holder, its process
  local i
  rm -f "$CW/held".*; : > "$CW/held"
  ( export HOME="$CW/home-2"; [[ -z "${IT_DOCKER_HOST:-}" ]] || export DOCKER_HOST="$IT_DOCKER_HOST"; exec bash "$CW/hold.sh" "$IT_REPO_DIR" "$base" "$1" "$CW/held" ) >/dev/null 2>&1 &
  holder=$!
  for (( i = 0; i < 300; i++ )); do [[ ! -s "$CW/held.said" ]] || break; sleep 0.1; done
  said="$(cat "$CW/held.said" 2>/dev/null)"
}
claims() { docker ps --filter "label=ai-containers.base-$1=$base" --format '{{.Names}}' | grep -c '^ai-containers-claim-'; }
gone_in() { local i; for (( i = 0; i < 100; i++ )); do [[ "$(claims "$1")" != 0 ]] || { echo "gone"; return; }; sleep 0.1; done; echo "still there after 10 s"; }
marker() { docker run --rm --label "$IT_LABEL" --network none -v "$base:/v:ro" --entrypoint cat "$REPO_SEED_IMAGE" /v/MARKER; }
sync_app() { printf '%s\n' "$1" > "$CW/source/MARKER"; launcher_script repo.sh sync app; }

other_home copying
assert_same "the other home may copy" "0|" "$said"
assert_same "Docker lists a container that stands for it" 1 "$(claims copying)"
name="$(docker ps --filter "label=ai-containers.base-copying=$base" --format '{{.Names}}')"
assert_same "with no volume, no folder and no network" "0 0 none" "$(docker inspect --format '{{len .Mounts}} {{len .HostConfig.Binds}} {{.HostConfig.NetworkMode}}' "$name")"
sync_app second
assert_same "repo.sh sync of this home is turned away meanwhile" 1 "$IT_SCRIPT_RC"
assert_said "$IT_SCRIPT_OUT" "the container $name is copying from it" "and says who is at it"
assert_same "nothing was written to the volume" first "$(marker)"
rm -f "$CW/held"; wait "$holder"
assert_same "the claim stood until it was given back" "stands" "$(cat "$CW/held.end")"
assert_same "given back, it is gone at once" 0 "$(claims copying)"
sync_app second
assert_same "and repo.sh sync goes through" "0 second" "$IT_SCRIPT_RC $(marker)"
assert_same "and leaves no claim itself" 0 "$(claims writing)"

other_home writing
assert_same "the other home may write" "0|" "$said"
kill -KILL "$holder"; wait "$holder" 2>/dev/null
assert_same "its process is killed: the claim goes with it" "gone" "$(gone_in writing)"
sync_app third
assert_same "and repo.sh sync goes through again" "0 third" "$IT_SCRIPT_RC $(marker)"

other_home writing
kill -KILL "$(cat "$CW/held.client")"
assert_same "Docker's client is killed: the container ends as well" "gone" "$(gone_in writing)"
rm -f "$CW/held"; wait "$holder"
assert_same "and the process that had claimed can tell" "ended" "$(cat "$CW/held.end")"

docker rmi "$REPO_SEED_IMAGE" >/dev/null 2>&1 || true
it_finish
