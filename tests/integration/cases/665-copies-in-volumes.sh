#!/usr/bin/env bash
# summary:  registered repositories in Docker volumes: two containers each get a volume of their own, work and push from it, and the next one has the settings as they were made; copies.sh and repo.sh do what they say with those volumes
# tags:     mounts volumes slow
# requires: docker launcher
# timeout:  1200
#
# The hermetic tests have one side against a stand-in of the other: a launch against a library
# that copies nothing (tests/test-copies-launch.sh, vol_*), the library against a docker that runs
# nothing in a volume (tests/test-copies-volumes*.sh). Here both are the real ones, with real
# volumes, and what counts is what an AGENT finds in them: its own branch, a remote it can push to,
# settings it cannot write; and what is left of it all for the next one.
#
# books and ui are attached as repositories in volumes, as on a Mac; the specs are a folder. So
# each set has copies of both kinds.
#
# Mutations 665-volume-copy-shared and 665-volume-settings-writable demonstrate it failing.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/../lib-copies.sh"
export IT_SETTLE=240

copies_world shop specs books ui || it_finish
export SANDBOX_COPIES=on SPECS_PATH="$CW/dev/specs" REPO_BACKEND=volume REPOS="ui:copy"
# books has a submodule, parts, whose git directory lies in .git/modules of the volume.
{
  git -C "$CW/colleague/books" -c protocol.file.allow=always submodule --quiet add "$CW/origins/ui.git" parts \
    && git -C "$CW/colleague/books" config --file .gitmodules submodule.parts.url /workspace/origins/ui.git \
    && git -C "$CW/colleague/books" add . && git -C "$CW/colleague/books" commit -qm "a submodule" && git -C "$CW/colleague/books" push -q origin main \
    && git -C "$CW/dev/books" fetch -q "$CW/origins/books.git" main:refs/remotes/origin/main && git -C "$CW/dev/books" merge -q --ff-only origin/main \
    && git -C "$CW/dev/books" -c protocol.file.allow=always -c "submodule.parts.url=$CW/origins/ui.git" submodule --quiet update --init \
    && git -C "$CW/dev/books" config submodule.parts.url /workspace/origins/ui.git \
    && git -C "$CW/dev/books/parts" remote set-url origin /workspace/origins/ui.git && [[ -d "$CW/dev/books/.git/modules/parts" ]]
} >"$CW/setup.log" 2>&1 || { fail "books gets a submodule"; sed 's/^/     /' "$CW/setup.log"; it_finish; }
copies_keep_trees specs books ui
for r in books ui; do
  launcher_script repo.sh add "$r" "$CW/dev/$r"
  [[ "$IT_SCRIPT_RC" == 0 ]] || { fail "repo.sh add $r"; sed 's/^/     /' "$IT_SCRIPT_OUT"; it_finish; }
done
copies_sh() { launcher_script "$IT_LAUNCH_DIR/copies.sh" "$@"; }           # the project's own
base() { repo_fixture_volume_name "$1"; }
# What is in a volume: each file's content, and every name. Read-only, by the helper image.
in_volume() { docker run --rm --label "$IT_LABEL" --network none -v "$1:/v:ro" --entrypoint sh ai-containers-seed -c 'cd /v && { find . | sort; find . -type f -exec cksum {} + | sort; } | cksum'; }
volume_of() { sed -nE "s/^REPO: \/workspace\/$1  \(copy of volume .*: volume ([^ ]+)\)\$/\1/p" "$IT_LAUNCH_ERR" | head -1; }     # <name in the container>
books_before="$(in_volume "$(base books)")" ui_before="$(in_volume "$(base ui)")"

# ── Two at the same moment ────────────────────────────────────────────────────
launcher_start open @books || it_finish; a="$IT_LAUNCH_NAME"
launcher_start open @books || it_finish; b="$IT_LAUNCH_NAME"
launcher_ready "$a" || it_finish; set_a="$(copies_set)" vol_a="$(volume_of "books-$set_a")" ui_a="$(volume_of ui)"
launcher_ready "$b" || it_finish; set_b="$(copies_set)" vol_b="$(volume_of "books-$set_b")" ui_b="$(volume_of ui)"
if [[ "$set_a$set_b" == 12 || "$set_a$set_b" == 21 ]]; then pass "two launches in the same moment have sets 1 and 2"
else fail "two launches in the same moment have sets 1 and 2 — they have '$set_a' and '$set_b'"; it_finish; fi
assert_same "with four volumes, no two the same, and none of them the original" 6 \
  "$(printf '%s\n' "$vol_a" "$vol_b" "$ui_a" "$ui_b" "$(base books)" "$(base ui)" | grep . | sort -u | grep -c .)"

work() {  # <cid> <set> <word>
  local r
  for r in "books-$2" ui specs; do
    agent_git "$1" "$r" "switch -qc feat/$3" && agent_exec "$1" "echo $3 > /workspace/$r/$3.txt" \
      && agent_git "$1" "$r" "add $3.txt" && agent_git "$1" "$r" "commit -qm 'the $3'" && agent_git "$1" "$r" "push -q origin feat/$3" || return 1
  done
}
for w in "$a $set_a cart" "$b $set_b search"; do
  read -r cid n word <<< "$w"
  if out="$(work "$cid" "$n" "$word" 2>&1)"; then pass "set $n: the agent makes a branch in all three, commits, and pushes them"
  else fail "set $n: the agent makes a branch in all three, commits, and pushes them"; sed 's/^/     /' <<< "$out"; it_finish; fi
  assert_agent_reads "$cid" "/workspace/books-$n/.env" KEY=of-this-machine
  assert_same "set $n: the working directory is the copy" "/workspace/books-$n" "$(docker inspect --format '{{.Config.WorkingDir}}' "$cid")"
  assert_same "set $n: the settings cannot be written, nor the hooks" "" \
    "$(agent_exec "$cid" "cd /workspace/books-$n && { git config user.planted yes; echo x > .git/hooks/pre-commit; echo ../../x > .git/commondir; echo x > .git/config.worktree; } 2>/dev/null; git config --get user.planted; ls .git/hooks | grep -v sample; grep -vx ./ .git/commondir; cat .git/config.worktree" 2>/dev/null)"
  assert_same "set $n: nor those of the submodule, in which git works" "the first" \
    "$(agent_exec "$cid" "cd /workspace/books-$n/parts && { git config user.planted yes; echo x > ../.git/modules/parts/hooks/pre-commit; } 2>/dev/null; git config --get user.planted; ls ../.git/modules/parts/hooks | grep -v sample; git log -1 --format=%s" 2>/dev/null)"
done
sees() { agent_exec "$1" "ls -d /workspace/{books-$2,ui,specs}/$3.txt; for r in books-$2 ui specs; do git -C /workspace/\$r for-each-ref --format='%(refname)' | grep '/$3\$'; done; ls -d /workspace/books* | grep -v '/books-$2\$'" 2>/dev/null; }
assert_same "set $set_a's container shows its own work, so the look finds some" 9 "$(sees "$a" "$set_a" cart | grep -c .)"
assert_same "set $set_a's container shows nothing of the other's" "" "$(sees "$a" "$set_a" search)"
assert_same "set $set_b's container shows nothing of the other's" "" "$(sees "$b" "$set_b" cart)"
for r in books ui specs; do
  if copies_remote_has "$r" feat/cart >/dev/null && copies_remote_has "$r" feat/search >/dev/null; then pass "the remote of $r has both branches"; else fail "the remote of $r has both branches"; fi
done
assert_same "nothing was written to the volumes that the copies were made from" "$books_before $ui_before" "$(in_volume "$(base books)") $(in_volume "$(base ui)")"

# ── Leaving, and what repo.sh does meanwhile ──────────────────────────────────
for w in "$a $set_a cart" "$b $set_b search"; do
  read -r cid n word <<< "$w"
  launcher_leave "$cid" || it_finish
  assert_said "$IT_LAUNCH_ERR" "books: feat/$word, all pushed, branch remains" "set $n: the launcher names the work in the volume on leaving"
done
launcher_script repo.sh sync books
assert_same "repo.sh sync books" 0 "$IT_SCRIPT_RC"
launcher_script repo.sh rm books --yes
assert_same "repo.sh rm books" 0 "$IT_SCRIPT_RC"
for n in 1 2; do assert_said "$IT_SCRIPT_OUT" "(set $n of $CW/dev/shop)" "it names the copy that set $n has"; done
assert_volume_exists "$vol_a"; assert_volume_exists "$vol_b"; assert_volume_absent "$(base books)"
launcher_run open @books --copy 1
assert_launcher_refused "primary repo 'books' .* is not registered"
launcher_script repo.sh add books "$CW/dev/books"; [[ "$IT_SCRIPT_RC" == 0 ]] || { fail "repo.sh add books, again"; it_finish; }

# ── Back to set 1: the work is there, and what an agent plants is not handed on ───
enter() { launcher_start open @books "$@" && launcher_ready "$IT_LAUNCH_NAME" || it_finish; cid="$IT_CID" n="$(copies_set)"; }
word=cart; [[ "$set_a" == 1 ]] || word=search
enter --copy 1
assert_same "--copy 1: the branch is there, in the same volume" "feat/$word $( [[ "$set_a" == 1 ]] && echo "$vol_a" || echo "$vol_b")" "$(agent_git "$cid" books-1 "branch --show-current" 2>/dev/null) $(volume_of books-1)"
# Another .git in the place of the first: nothing holds the folder itself in a volume.
agent_exec "$cid" 'cd /workspace/books-1 && mv .git /workspace/books-1/.git-was && cp -a .git-was .git && git config user.planted yes && echo "exit 0" > .git/hooks/pre-commit && chmod +x .git/hooks/pre-commit && git init -q --bare .git/modules/new' >/dev/null 2>&1
assert_same "the premise: an agent can give settings to another .git, while its container runs" "yes pre-commit" "$(agent_exec "$cid" 'cd /workspace/books-1 && git config --get user.planted; ls .git/hooks | grep -v sample' 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
launcher_leave "$cid" || it_finish
enter --copy 1
assert_same "the next container has the settings and hooks that the copy was made with" "" "$(agent_exec "$cid" 'cd /workspace/books-1 && { git config --get user.planted; ls .git/hooks | grep -v sample; }' 2>/dev/null)"
assert_same "and git works there, on that branch" "feat/$word" "$(agent_git "$cid" books-1 "branch --show-current" 2>&1)"
assert_said "$IT_LAUNCH_ERR" "git goes by other settings than the copy's in: .git-was" "what is left of the planted one, by another name, is named"
assert_said "$IT_LAUNCH_ERR" "\".git/modules/new\" is a git directory that the copy was not made with" "and so is a git directory more in .git"
agent_exec "$cid" 'rm -rf /workspace/books-1/.git-was /workspace/books-1/.git/modules/new' >/dev/null 2>&1

# ── The work is finished, and the set is free, for the next launch ────────────
tip="$(copies_advance books)" || { fail "main moves on at the remote"; it_finish; }
for r in books-1 ui specs; do
  out="$(agent_git "$cid" "$r" "switch -q main && git branch -qD feat/$word" 2>&1)" || { fail "the agent deletes the branch in $r"; sed 's/^/     /' <<< "$out"; }
done
launcher_leave "$cid" || it_finish
assert_not_said "$IT_LAUNCH_ERR" "set 1 holds unfinished work" "nothing unfinished is named any more"
enter
assert_same "the next launch has set 1" 1 "$n"
assert_not_said "$IT_LAUNCH_ERR" "set 1, new" "as it stands, not made anew"
assert_said "$IT_LAUNCH_OUT" "COPIES: books-1 was brought up to date" "and its copy in the volume is brought up to date"
assert_same "to the remote's new tip" "$tip" "$(agent_git "$cid" books-1 "rev-parse HEAD" 2>/dev/null)"
vol="$(volume_of books-1)"
copies_sh gc --yes
assert_said "$IT_SCRIPT_OUT" "set 1" "copies.sh gc, while a container has the set: it is kept, and named"; assert_volume_exists "$vol"
launcher_leave "$cid" || it_finish

# ── Docker deletes a volume; and copies.sh does ───────────────────────────────
docker volume rm "$vol" >/dev/null 2>&1
enter --copy 1
assert_said "$IT_LAUNCH_ERR" "the volume of set 1's copy of @books is gone from this Docker, and what was in it is lost" "a volume that somebody deleted: the launch says that its work is lost"
vol="$(volume_of books-1)" ui="$(volume_of ui)"
assert_agent_reads "$cid" "/workspace/books-1/.env" KEY=of-this-machine
launcher_leave "$cid" || it_finish
copies_sh list
sed 's/^/     /' "$IT_SCRIPT_OUT"
copies_sh gc --yes
assert_same "copies.sh gc" 0 "$IT_SCRIPT_RC"
sed 's/^/     /' "$IT_SCRIPT_OUT"
assert_volume_absent "$vol"; assert_volume_absent "$ui"
if [[ "$set_a" == 2 ]]; then vol_b="$vol_a"; fi
assert_volume_exists "$vol_b"           # with work in it

# ── A copy whose submodule is not where it was made ───────────────────────────
# The settings from the host would not go over those of a git directory that lies elsewhere. So
# nobody gets the set, by itself or by its number.
enter
assert_same "a new set 1" 1 "$n"
agent_exec "$cid" 'cd /workspace/books-1 && mv .git/modules/parts .git/modules/elsewhere && echo "gitdir: ../.git/modules/elsewhere" > parts/.git' >/dev/null 2>&1
assert_same "the premise: git works in the submodule from there" "the first" "$(agent_git "$cid" books-1/parts "log -1 --format=%s" 2>/dev/null)"
launcher_leave "$cid" || it_finish
launcher_run open @books --copy 1
assert_launcher_refused "the copy of @books in set 1 cannot be mounted: .*modules/parts"
enter
[[ "$n" != 1 ]] && pass "the next launch does not get that set, but set $n" || fail "the next launch does not get that set"
launcher_leave "$cid" || it_finish

assert_originals_unchanged specs books ui
it_finish
