#!/usr/bin/env bash
# summary:  a remote that takes the connection and never answers holds a launch up for 30 s and no longer; the copy is usable, and the others are up to date
# tags:     mounts fast
# requires: docker launcher
# timeout:  600
#
# Each launch fetches before the prompt, so a remote that hangs (a VPN that is down, a
# proxy that swallows packets) would hang every launch. copies-refresh.sh ends the fetch
# after 30 s. The hermetic test (tests/test-copies-refresh.sh) has git call a script that
# sleeps. Here it is git's own HTTP client, on a real connection, run by the entrypoint
# as the agent, and the other end tells how long it was held.
#
# That end is a container on the bridge, where a launch's container is: it takes each
# connection, writes down when it began and ended, and says nothing.
#
# Mutation 662 demonstrates this case failing. It changes the image's copies-refresh.sh, so
# it needs a rebuild (tests/integration/demonstrate-needs-rebuild.sh).
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/../lib-copies.sh"
export IT_SETTLE=180

copies_world shop specs || it_finish

silent="it-silent-$$-$RANDOM"
docker run -d --name "$silent" --label "$IT_LABEL" --entrypoint node "$IT_IMAGE" -e '
  require("net").createServer(function (c) {
    var t = Date.now(), over = false;
    console.log("taken");
    c.on("data", function () {}); c.on("error", function () {});
    c.on("close", function () { if (!over) { over = true; console.log("held " + Math.round((Date.now() - t) / 1000)); } });
  }).listen(8080, "0.0.0.0", function () { console.log("ready"); })' >/dev/null 2>&1 \
  || { fail "the remote that never answers could not be started"; it_finish; }
it_track "container:$silent"
heard() { grep -c "^$1" <<< "$(docker logs "$silent" 2>&1)"; }     # <word>
is_heard() { [[ "$(heard "$1")" -gt 0 ]]; }
ip="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$silent" 2>/dev/null)"
if [[ -z "$ip" ]] || ! it_wait 60 is_heard ready; then fail "the remote that never answers is there (address '$ip')"; it_finish; fi

git -C "$CW/dev/shop" remote set-url origin "http://$ip:8080/shop.git"
tip="$(copies_advance specs)" && [[ -n "$tip" ]] || { fail "main of the specs moves on at the remote"; it_finish; }
was="$(git -C "$CW/dev/shop" rev-parse HEAD)"
copies_keep_trees shop specs

export SANDBOX_COPIES=on SPECS_PATH="$CW/dev/specs"
launcher_start open "$CW/dev/shop" && launcher_ready "$IT_LAUNCH_NAME" || it_finish
cid="$IT_CID"
pass "there is a prompt"

# What the other end saw: git's connection, and that it was let go at the cap. A fetch
# that failed at once, for whatever reason, would bring a prompt as well, and prove nothing.
if is_heard taken; then pass "the remote had git's connection"; else fail "the remote had git's connection"; fi
if it_wait 10 is_heard held; then
  held="$(docker logs "$silent" 2>&1 | sed -n 's/^held //p' | sort -n | tail -1)"
  if (( held >= 25 && held <= 40 )); then pass "it was held for the 30 s that a fetch may take ($held s)"
  else fail "it was held for the 30 s that a fetch may take — it was $held s"; fi
else fail "the remote's connection was let go — it is still held, behind the prompt"; fi
assert_said "$IT_LAUNCH_OUT" "COPIES: shop-1 was left as it is: the fetch was ended after 30 s; its last commit is of " "the container says which copy is not up to date, and how old it is"
assert_same "no git is left at work behind the prompt" "" "$(docker exec "$cid" sh -c 'command -v pgrep >/dev/null || echo "there is no pgrep to ask"; pgrep -a "^git"' 2>&1)"

# One that hangs holds up no other: the specs, from a remote that answers.
assert_said "$IT_LAUNCH_OUT" "COPIES: specs was brought up to date: 1 new commit on main" "the specs were brought up to date all the same"
assert_same "and stand at their remote's new tip" "$tip" "$(agent_git "$cid" specs "rev-parse HEAD" 2>/dev/null)"

# And the copy that was left is one to work in.
assert_same "the copy stands where it stood, with nothing changed" "$was" "$(agent_git "$cid" shop-1 "rev-parse HEAD && git status --porcelain" 2>&1)"
if agent_exec "$cid" "echo x > /workspace/shop-1/x.txt" && out="$(agent_git "$cid" shop-1 "add x.txt" 2>&1)" \
  && out="$(agent_git "$cid" shop-1 "commit -qm 'offline'" 2>&1)"; then pass "the agent commits in it"
else fail "the agent commits in it"; sed 's/^/     /' <<< "$out"; fi
launcher_leave "$cid" \
  && assert_said "$IT_LAUNCH_ERR" "COPIES: set 1 holds unfinished work (shop: 1 commit" "and on leaving, that commit is named"

assert_originals_unchanged shop specs
it_finish
