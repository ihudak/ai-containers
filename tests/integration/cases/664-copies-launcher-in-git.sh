#!/usr/bin/env bash
# summary:  a team that keeps .ai-containers in git: an agent merges a sync of it and commits there, the set comes forward, and none of it reaches the folder on the host
# tags:     security mounts fast
# requires: docker launcher
# timeout:  900
#
# .ai-containers holds what a person starts on the host, so no container may write into a
# copy's own: people open copies in an editor. But git has to replace a file there as
# soon as somebody changed it for the team, and where the folder is read-only it stops: an
# agent could not merge main, and a set stayed as old as it was. So the container has a
# folder of its own in that place (copies-lib.sh: copies_launcher), and the look at the set
# afterwards has to see the same. That is a mount in a mount, in two containers, which no
# test without docker shows: git takes no file across a mount with a rename, cannot remove
# the folder, and on a Mac one folder answers to several spellings of its name.
#
# So: a merge and a commit there; then the host's side of it, by its bytes; then whether the
# set counts as free, and comes forward by itself; then what the page says to do after a merge that
# had stopped, since git stash puts files back and removes some in that mount; then work that
# stays in the folder; and last a closed folder in it, which must not hide what an agent planted
# elsewhere in the copy.
#
# The mutations of 664 demonstrate this case failing: the folder read-only as before, the
# copy's own in its place, and a look that does not see it.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/../lib-copies.sh"
export IT_SETTLE=180

copies_world shop || it_finish
# The team takes the launcher into git, and the person has that already.
{
  printf '.env\n' > "$CW/dev/shop/.gitignore" && git -C "$CW/dev/shop" add -f .gitignore .ai-containers \
    && git -C "$CW/dev/shop" commit -qm "the launcher" && git -C "$CW/dev/shop" push -q "$CW/origins/shop.git" main \
    && git -C "$CW/dev/shop" fetch -q "$CW/origins/shop.git" main:refs/remotes/origin/main
} >"$CW/setup.log" 2>&1 || { fail "the launcher is in git"; sed 's/^/     /' "$CW/setup.log"; it_finish; }
export SANDBOX_COPIES=on
copies_keep_trees shop
# sync <text>: somebody syncs the project: one file of the launcher is another, one is new, one is gone.
sync() {
  local at="$CW/colleague/shop"
  {
    git -C "$at" pull -q --ff-only origin main && printf '# %s\n' "$1" >> "$at/.ai-containers/version.sh" && printf '%s\n' "$1" > "$at/.ai-containers/new.$1" && printf '%s\n' "$1" > "$at/beside.$1" \
      && git -C "$at" rm -q "$(git -C "$at" ls-files .ai-containers | grep '/tools\.d/' | head -1)" \
      && git -C "$at" add -f . && git -C "$at" commit -qm "sync $1" && git -C "$at" push -q origin main
  } >"$CW/advance.log" 2>&1 || { fail "a sync of the launcher is pushed"; sed 's/^/     /' "$CW/advance.log"; it_finish; }
}
sums() { (cd "$1" && find . -type f ! -path './.agent-*' -exec cksum {} + | LC_ALL=C sort -k3); }     # <folder>
enter() {  # [<option>…] → $cid, $n
  launcher_start open "$CW/dev/shop" "$@" && launcher_ready "$IT_LAUNCH_NAME" || it_finish
  cid="$IT_CID" n="$(copies_set)"
}
does() {  # <what the agent does> <git arguments>
  local out
  if out="$(agent_git "$cid" "shop-$n" "$2" 2>&1)"; then pass "$1"; else fail "$1"; sed 's/^/     /' <<< "$out"; fi
}

# ── An agent brings a sync into its branch, and changes a file there ──────────
enter
assert_same "the first launch has set 1" 1 "$n"
assert_said "$IT_LAUNCH_ERR" "WRITABLE:  /workspace/shop-1/.ai-containers  (for this set alone" "the launch says whose .ai-containers that is"
assert_writable "$cid" /workspace/shop-1/.ai-containers
copy="$IT_LAUNCH_HOME/ai-containers-copies/shop/1/shop"
[[ -f "$copy/.ai-containers/sandbox.sh" ]] || { fail "the copy on the host has the launcher: [$copy]"; it_finish; }
sums "$copy/.ai-containers" > "$CW/own.before"
sync one
does "the agent makes a branch with a commit" "switch -qc feat/cart && echo cart > cart.txt && git add cart.txt && git -c user.name=agent -c user.email=agent@example.invalid commit -qm 'the cart'"
does "it merges main, with the sync of the launcher" "fetch -q origin && git -c user.name=agent -c user.email=agent@example.invalid merge -q -m 'merge main' origin/main"
assert_same "git has nothing to say after that" "" "$(agent_git "$cid" shop-1 "status --porcelain" 2>&1)"
assert_agent_reads "$cid" /workspace/shop-1/.ai-containers/new.one one
does "it commits a change of its own there" "status --porcelain && echo '# the agent' >> .ai-containers/version.sh && git -c user.name=agent -c user.email=agent@example.invalid commit -qam 'the launcher' && git push -q origin feat/cart"
agent_exec "$cid" "echo planted > /workspace/shop-1/.ai-containers/runme.sh; echo planted > /workspace/shop-1/.AI-CONTAINERS/runme.sh; cd /workspace/shop-1 && mv .ai-containers .aside; rmdir .ai-containers; ln -s /tmp .ai-containers" >/dev/null 2>&1
assert_same "nobody in there can put another folder in its place" "directory" "$(agent_exec "$cid" "stat -c %F /workspace/shop-1/.ai-containers" 2>/dev/null)"
assert_same "none of that is in the copy's own folder on the host" "" "$(sums "$copy/.ai-containers" | diff "$CW/own.before" - 2>&1)"
does "the agent goes back to main" "checkout -q -- . && rm -rf .AI-CONTAINERS/runme.sh && git switch -q main && git pull -q && git branch -qD feat/cart && git clean -fdq"
launcher_leave "$cid" || it_finish
assert_not_said "$IT_LAUNCH_ERR" "holds unfinished work" "the look at the set sees the container's files, not the old ones on the host, and it is free"
assert_not_said "$IT_LAUNCH_ERR" "could not be checked" "and it could look at all of it"

# ── The set is taken again, and comes forward over the next sync ──────────────
sync two
enter
assert_same "the next launch has set 1 again" 1 "$n"
assert_said "$IT_LAUNCH_OUT" "COPIES: shop-1 was brought up to date: 1 new commit on main" "it comes forward, the launcher's files among it"
assert_agent_reads "$cid" /workspace/shop-1/.ai-containers/new.two two
assert_same "with nothing changed in it" "" "$(agent_git "$cid" shop-1 "status --porcelain" 2>&1)"
assert_same "and the copy's own folder on the host is as it was made" "" "$(sums "$copy/.ai-containers" | diff "$CW/own.before" - 2>&1)"

# ── After a merge that had stopped in the folder: the steps of the page ───────
sync three
step() { awk -v n="$1" '/^\*\*A set from before this version/ { on = 1 } /^\*\*sandbox.conf reconcile/ { on = 0 } !on { next } /^```/ { if (code) code = 0; else { code = 1; k++ } next } code && k == n' "$IT_REPO_DIR/docs/multiple-projects.md"; }
goes() {  # <what> <commands>
  local out
  if out="$(agent_exec "$cid" "cd /workspace/shop-1 && export GIT_AUTHOR_NAME=agent GIT_AUTHOR_EMAIL=agent@example.invalid GIT_COMMITTER_NAME=agent GIT_COMMITTER_EMAIL=agent@example.invalid && $2" 2>&1)"; then pass "$1"; else fail "$1"; sed 's/^/     /' <<< "$out"; fi
}
goes "a merge stops in it, as in a folder that is read-only, and leaves other files" "echo note > note.txt && echo note > .ai-containers/note.txt && git fetch -q origin && chmod -R a-w .ai-containers && ! git merge -q origin/main; chmod -R u+w .ai-containers; [[ -e beside.three ]]"
goes "git stash puts all of that aside, and the merge goes through" "$(step 1)"
assert_agent_reads "$cid" /workspace/shop-1/.ai-containers/new.three three
goes "one's own is in the list" "$(step 2) | grep -x note.txt"
agent_exec "$cid" "cd /workspace/shop-1 && $(step 3)" >/dev/null 2>&1
goes "and comes back, in the folder and beside it" "[[ \"\$(cat note.txt .ai-containers/note.txt | tr '\\n' ' ')\" == 'note note ' ]]"
grep -q 'the set is not free.*`git stash drop`' "$IT_REPO_DIR/docs/multiple-projects.md" || fail "the page says how the stash goes"
agent_exec "$cid" "cd /workspace/shop-1 && git stash drop" >/dev/null 2>&1
goes "no stash is left, main is not ahead, and nothing else is another one" "[[ -z \"\$(git stash list)\" && \"\$(git rev-parse HEAD)\" == \"\$(git rev-parse origin/main)\" && \"\$(git status --porcelain | sort | tr '\\n' ';')\" == '?? .ai-containers/note.txt;?? note.txt;' ]] || { git status; git stash list; false; }"
goes "the agent removes its notes" "rm note.txt .ai-containers/note.txt"

# ── Work that stays in the folder is work, and a branch that changes it is named ─
does "the agent commits a change of the launcher to a branch, and does not push it" "switch -qc feat/tool && echo '# a tool' >> .ai-containers/version.sh && git -c user.name=agent -c user.email=agent@example.invalid commit -qam 'a tool'"
agent_exec "$cid" "echo '# not committed' >> /workspace/shop-1/.ai-containers/version.sh"
launcher_leave "$cid" || it_finish
assert_said "$IT_LAUNCH_ERR" "COPIES: set 1 holds unfinished work (shop: feat/tool, 1 commit not pushed, 1 file changed)" "a change there that is not committed holds the set, and is named"
assert_said "$IT_LAUNCH_ERR" "NOTE: feat/tool in shop changes .ai-containers (version.sh), which runs on your computer as soon as you check it out, or merge and pull it" "and so is the branch, before anybody merges it"

# ── What an agent planted is named, whatever it closes ───────────────────────
enter --copy 1
agent_exec "$cid" "cd /workspace/shop-1 && git init -q inner && git config --file inner/.git/config alias.x '!x' && mkdir .ai-containers/shut && chmod 0 .ai-containers/shut" >/dev/null 2>&1
launcher_leave "$cid" || it_finish
assert_said "$IT_LAUNCH_ERR" "Permission denied" "a closed folder in it: the set could not be checked"
assert_said "$IT_LAUNCH_ERR" "WARNING: $copy/inner/.git is of another repository in this copy" "and a repository elsewhere, with settings that start a program, is named all the same"
assert_originals_unchanged shop
it_finish
