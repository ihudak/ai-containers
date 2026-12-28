#!/usr/bin/env bash
# summary:  two containers of one project, started in the same moment, work in two sets of copies, and neither sees the other's work
# tags:     mounts fast
# requires: docker launcher
# timeout:  600
#
# SANDBOX_COPIES is there for this: several containers of one project, none in the way of
# another. The hermetic tests (tests/test-copies-launch.sh, tests/test-copies-lib.sh) hold
# the choice of a set against a fake docker. Here two real launches start in the same
# moment, as from two terminals, and what counts is what each AGENT finds: its own branch,
# its own files, a remote it can push to; and what the host finds: the user's own folders
# as they were, to the byte.
#
# The launchers stay until their containers end (lib.sh: `launcher_start()`), so the last
# part sees what a person sees on leaving: the line that names the work left in the set.
#
# Mutations 660-copies-set-handed-out-twice and 660-copies-label-dropped demonstrate it
# failing.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/../lib-copies.sh"
export IT_SETTLE=180     # a launch makes two copies first, and two of them do at once

copies_world shop specs || it_finish
export SANDBOX_COPIES=on SPECS_PATH="$CW/dev/specs"
copies_keep_trees shop specs

launcher_start open "$CW/dev/shop" || it_finish; a="$IT_LAUNCH_NAME"
launcher_start open "$CW/dev/shop" || it_finish; b="$IT_LAUNCH_NAME"
launcher_ready "$a" || it_finish; set_a="$(copies_set)"
launcher_ready "$b" || it_finish; set_b="$(copies_set)"

if [[ "$set_a$set_b" == 12 || "$set_a$set_b" == 21 ]]; then pass "two launches in the same moment have sets 1 and 2"
else fail "two launches in the same moment have sets 1 and 2 — they have '$set_a' and '$set_b'"; it_finish; fi

# Each does a day's work, both containers running: a branch, a commit and a push, in the
# project and in the specs. The specs have the same path in both containers.
work() {  # <cid> <set> <word>
  agent_git "$1" "shop-$2" "switch -qc feat/$3" && agent_exec "$1" "echo $3 > /workspace/shop-$2/$3.txt" \
    && agent_git "$1" "shop-$2" "add $3.txt" && agent_git "$1" "shop-$2" "commit -qm 'the $3'" \
    && agent_git "$1" "shop-$2" "push -q origin feat/$3" \
    && agent_git "$1" specs "switch -qc design/$3" && agent_exec "$1" "echo $3 > /workspace/specs/$3.md" \
    && agent_git "$1" specs "add $3.md" && agent_git "$1" specs "commit -qm 'the $3'" \
    && agent_git "$1" specs "push -q origin design/$3"
}
for w in "$a $set_a cart" "$b $set_b search"; do
  read -r cid n word <<< "$w"
  if out="$(work "$cid" "$n" "$word" 2>&1)"; then pass "set $n: the agent makes a branch in the project and in the specs, commits, and pushes both"
  else fail "set $n: the agent makes a branch in the project and in the specs, commits, and pushes both"; sed 's/^/     /' <<< "$out"; fi
  assert_agent_reads "$cid" "/workspace/shop-$n/.env" KEY=of-this-machine
done

sees() {  # <cid> <set> <word>: what there is of that work in this container
  agent_exec "$1" "ls -d /workspace/shop-$2/$3.txt /workspace/specs/$3.md; for r in shop-$2 specs; do git -C /workspace/\$r for-each-ref --format='%(refname)' | grep '/$3\$'; done; ls -d /workspace/shop-[0-9]* | grep -v '/shop-$2\$'" 2>/dev/null
}
assert_same "set $set_a's container shows its own work, so the look finds some" 6 "$(sees "$a" "$set_a" cart | grep -c .)"
assert_same "set $set_a's container shows nothing of the other's branch, files or folder" "" "$(sees "$a" "$set_a" search)"
assert_same "set $set_b's container shows nothing of the other's branch, files or folder" "" "$(sees "$b" "$set_b" cart)"
for r in "shop feat/cart" "shop feat/search" "specs design/cart" "specs design/search"; do
  read -r name branch <<< "$r"
  if copies_remote_has "$name" "$branch" >/dev/null; then pass "the remote of $name has $branch"
  else fail "the remote of $name has $branch"; fi
done

# Whoever asks for a set that is in use is told by whom, before anything is started. The
# name is docker's word: the launcher finds the container by the label it gave it.
launcher_run open "$CW/dev/shop" --copy "$set_a"
assert_launcher_refused "^ERROR: set $set_a is in use by $a\\."

# A branch that is pushed can still come back from its pull request, so its set is kept
# for it, and the launcher says so when the container ends, with the way back.
for w in "$a $set_a cart" "$b $set_b search"; do
  read -r cid n word <<< "$w"
  launcher_leave "$cid" || continue
  assert_said "$IT_LAUNCH_ERR" "COPIES: set $n holds unfinished work (shop: feat/$word, all pushed, branch remains; specs: design/$word, all pushed, branch remains)" "set $n: the launcher names the work on leaving"
  assert_said "$IT_LAUNCH_ERR" " --copy $n " "set $n: and how to go on there"
done

assert_originals_unchanged shop specs
it_finish
