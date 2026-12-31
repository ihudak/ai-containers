#!/usr/bin/env bash
# summary:  a set of copies with a commit nobody pushed, or with a submodule that an agent added, is left alone, --copy goes back to it, and once that is done with the next launch takes it, brought up to date
# tags:     mounts fast
# requires: docker launcher
# timeout:  900
#
# A set is used again and again, and two answers decide whether that is safe: is there
# work in it, and is it as new as the remote? Both rest on real containers. The first is
# asked in one of the seed image, on files that the sandbox's own user wrote through a
# bind mount; the second is a fetch that the entrypoint runs before the prompt. The
# hermetic tests have a fake docker for the one and no entrypoint for the other
# (tests/test-copies-lib.sh, tests/test-copies-refresh.sh).
#
# So this follows one set through four launches, as a person would: work that is not
# finished; a launch meanwhile, which must not be handed that set; back to it by number,
# to finish; and the launch after, which gets it as new. A wrong answer at the second
# launch is what costs somebody a commit.
#
# Then the same set with a submodule that the copy was not made with. Its settings and hooks are
# what the agent left there, and git goes by them, so no other container gets the set by itself.
# An agent adds it here as docs/container-copies.md says it, and takes it away as that page says: in
# the same container, since a later one has those settings and hooks read-only.
#
# The two mutations 661 demonstrate this case failing.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/../lib-copies.sh"
export IT_SETTLE=180

copies_world shop parts || it_finish
export SANDBOX_COPIES=on
copies_keep_trees shop
enter() {  # <arguments after the project>… → $cid, $n
  launcher_start open "$CW/dev/shop" "$@" && launcher_ready "$IT_LAUNCH_NAME" || it_finish
  cid="$IT_CID" n="$(copies_set)"
}
does() {  # <what the agent does> <git arguments>
  local out
  if out="$(agent_git "$cid" "shop-$n" "$2" 2>&1)"; then pass "$1"; else fail "$1"; sed 's/^/     /' <<< "$out"; it_finish; fi
}
head_now() { agent_git "$cid" "shop-$n" "rev-parse HEAD" 2>/dev/null; }

# ── The first launch: a commit that stays here ────────────────────────────────
enter
assert_same "the first launch has set 1" 1 "$n"
does "the agent makes a branch" "switch -qc feat/cart"
agent_exec "$cid" "echo cart > /workspace/shop-1/cart.txt"
does "and a commit on it, which it does not push" "add cart.txt && git -c user.name=agent -c user.email=agent@example.invalid commit -qm 'the cart'"
work="$(head_now)"
launcher_leave "$cid" || it_finish
assert_said "$IT_LAUNCH_ERR" "COPIES: set 1 holds unfinished work (shop: feat/cart, 1 commit not pushed)" "on leaving, the launcher names the commit that was not pushed"

# ── The second: not that set ──────────────────────────────────────────────────
enter
assert_same "the next launch is not handed the set with the commit" 2 "$n"
assert_said "$IT_LAUNCH_ERR" "COPIES: set 1 holds unfinished work (shop: feat/cart, 1 commit not pushed) and is left alone" "it says so, and why"
assert_file_absent "$cid" "/workspace/shop-$n/cart.txt"
launcher_leave "$cid" || it_finish
assert_not_said "$IT_LAUNCH_ERR" "set 2 holds" "a set in which nothing was done is not said to hold work"
[[ "$n" == 2 ]] || it_finish

# ── The third: back to the work, and it gets finished ─────────────────────────
enter --copy 1
assert_same "--copy 1 has set 1" 1 "$n"
assert_same "the commit is there, on its branch" "$work feat/cart" "$(head_now) $(agent_git "$cid" shop-1 "branch --show-current" 2>/dev/null)"
assert_said "$IT_LAUNCH_OUT" "COPIES: shop-1 was left as it is: it is on feat/cart, not on main" "a copy on a branch is not moved, and the container says why"
does "the agent pushes the branch" "push -q origin feat/cart"
if git -C "$CW/colleague/shop" fetch -q origin && git -C "$CW/colleague/shop" merge -q --no-ff -m "merge the cart" origin/feat/cart \
  && git -C "$CW/colleague/shop" push -q origin main :feat/cart; then pass "it is merged at the remote, and deleted there"
else fail "it is merged at the remote, and deleted there"; it_finish; fi
does "the agent goes back to main, pulls, and deletes the branch" "switch -q main && git pull -q --prune && git branch -qd feat/cart"
launcher_leave "$cid" || it_finish
assert_not_said "$IT_LAUNCH_ERR" "holds unfinished work" "on leaving, there is nothing unfinished to name"

# ── The fourth: the same set, as new as the remote ────────────────────────────
tip="$(copies_advance shop)" && tip="$(copies_advance shop)" && [[ -n "$tip" ]] || { fail "main moves on at the remote"; it_finish; }
enter
assert_same "the launch after that has set 1 again" 1 "$n"
assert_not_said "$IT_LAUNCH_ERR" "set 1, new" "as it stands, not made anew"
assert_said "$IT_LAUNCH_OUT" "COPIES: shop-1 was brought up to date: 2 new commits on main" "the container says what it brought"
assert_same "it stands at the remote's new tip" "$tip" "$(head_now)"
assert_same "with nothing changed in it" "" "$(agent_git "$cid" shop-1 "status --porcelain" 2>&1)"
assert_agent_reads "$cid" /workspace/shop-1/cart.txt cart
launcher_leave "$cid" || it_finish

# ── A submodule that the copy was not made with ───────────────────────────────
{
  git -C "$CW/colleague/shop" pull -q origin main && git -C "$CW/colleague/shop" -c protocol.file.allow=always submodule --quiet add "$CW/origins/parts.git" parts \
    && git -C "$CW/colleague/shop" commit -qm "a submodule" && git -C "$CW/colleague/shop" push -q origin main
} >"$CW/setup.log" 2>&1 || { fail "a submodule comes in at the remote"; sed 's/^/     /' "$CW/setup.log"; it_finish; }
added='".git/modules/parts" is a git directory that the copy was not made with'
gets="-c protocol.file.allow=always -c submodule.parts.url=/workspace/origins/parts.git submodule --quiet update parts"
enter
assert_same "the set without the submodule is handed out" 1 "$n"
does "the agent checks it out" "$gets"
assert_agent_reads "$cid" /workspace/shop-1/parts/README "the parts"
does "and takes it away again" "submodule --quiet deinit -f parts && rm -rf .git/modules/parts"
launcher_leave "$cid" || it_finish
assert_not_said "$IT_LAUNCH_ERR" "was not made with" "on leaving, nothing of it is left to name"
enter
assert_same "so the next launch has the set again" 1 "$n"
does "this agent checks it out as well, and leaves it there" "$gets"
launcher_leave "$cid" || it_finish
assert_said "$IT_LAUNCH_ERR" "COPIES: set 1 could not be checked (shop: not checked: $added" "on leaving, the launcher names it"
assert_said "$IT_LAUNCH_ERR" "COPIES: a container has added that git directory. Once all in set 1 is pushed, this removes the set: ./copies.sh rm 1" "and says what can be done"
enter
assert_same "the next launch is not handed the set with the submodule" 2 "$n"
assert_said "$IT_LAUNCH_ERR" "COPIES: set 1 could not be checked (shop: not checked: $added" "it says so, and why"
launcher_leave "$cid" || it_finish
enter --copy 1
assert_same "--copy 1 has it all the same" 1 "$n"
assert_said "$IT_LAUNCH_ERR" "in set 1, $added" "and the launch names what was added"
does "git works in the submodule" "-C parts log -1 --format=%s"
assert_same "whose settings and hooks this container cannot change" "no no" "$(agent_exec "$cid" "cd /workspace/shop-1/.git/modules/parts || exit; { echo x >> config; } 2>/dev/null && printf 'yes ' || printf 'no '; { echo x > hooks/pre-commit; } 2>/dev/null && echo yes || echo no")"
launcher_leave "$cid"

assert_originals_unchanged shop
it_finish
