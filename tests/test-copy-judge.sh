#!/usr/bin/env bash
# tests/test-copy-judge.sh — copy-judge.sh against REAL git repositories.
#
# A wrong "nothing unfinished" hands somebody's work to the next container, or
# offers it for deletion, so every case builds a repository with real git, puts
# work of one kind into it, and compares ALL the records with the expected ones:
# a record too many holds a set back for nothing, one too few loses work.
#
# The remote is a bare repository beside the clone: no network, no docker.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/copy-judge.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
SCRIPT="$ENGINE_DIR/copy-judge.sh"
# shellcheck source=portability.sh
source "$(dirname "${BASH_SOURCE[0]}")/portability.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

[[ -f "$SCRIPT" ]] || { printf 'SCAFFOLD-FAILED: no copy-judge.sh under %s\n' "$ENGINE_DIR"; exit 1; }
command -v git >/dev/null 2>&1 || { printf 'SCAFFOLD-FAILED: no git\n'; exit 1; }
bash -n "$SCRIPT" && pass "copy-judge.sh bash -n" || fail "copy-judge.sh bash -n"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-judge-test.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Owned by this shell only: p_timeout forks, and a child's EXIT must not delete
# the fixture this script is still using.
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "${TMP:?}"' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" || { printf 'SCAFFOLD-FAILED: git configuration\n'; exit 1; }
git config --file "$TMP/gitconfig" protocol.file.allow always
git config --file "$TMP/gitconfig" init.defaultBranch main

# g <repository> <git arguments>: quiet; a step that fails ends the run, since
# the case built on it would then test something else.
g() {
  git -C "$1" "${@:2}" >"$TMP/g.out" 2>&1 && return 0
  printf 'SCAFFOLD-FAILED: git %s in %s: %s\n' "${*:2}" "$1" "$(tr '\n' ' ' < "$TMP/g.out")"; exit 1
}
# g_stops <repository> <git arguments>: a step that must stop at a conflict.
g_stops() {
  git -C "$1" "${@:2}" >"$TMP/g.out" 2>&1 || return 0
  printf 'SCAFFOLD-FAILED: git %s in %s did not stop\n' "${*:2}" "$1"; exit 1
}
commit_in() {  # <repository> <file> [<content>]
  printf '%s\n' "${3:-$2}" > "$1/$2"
  g "$1" add -- "$2"
  g "$1" commit -qm "add $2"
}
# world <name>: sets W, a clone on main of the bare remote $TMP/<name>.git, with
# one commit pushed (a.txt, .gitignore) and origin/HEAD set.
world() {
  local seed="$TMP/$1.seed"
  W="$TMP/$1"
  git init -q --bare "$TMP/$1.git" && git init -q "$seed" || { printf 'SCAFFOLD-FAILED: git init\n'; exit 1; }
  printf '/ignored/\n/.claude/\n/vendor/\n*.env\n' > "$seed/.gitignore"
  g "$seed" add .gitignore
  commit_in "$seed" a.txt
  g "$seed" push -q "$TMP/$1.git" main
  git clone -q "$TMP/$1.git" "$W" 2>/dev/null || { printf 'SCAFFOLD-FAILED: git clone\n'; exit 1; }
  [[ "$(git -C "$W" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null)" == refs/remotes/origin/main ]] \
    || { printf 'SCAFFOLD-FAILED: origin/HEAD is not set in %s\n' "$W"; exit 1; }
}

OUT="" RC=0
judge() {  # <dir> [<arguments>]; a run that hangs is killed after 20 s (rc 124)
  OUT="$(p_timeout 20 "$SCRIPT" "$@" 2>"$TMP/err")"; RC=$?
}
# expect <what> <record>…: the last judge printed exactly these records, in any
# order, fields split by `|`. A record that ends in `*` matches by its beginning.
# DONE among them: it is the last line and the exit status is 0; else 1.
expect() {
  local what="$1" ok=1 i want_rc=1 r; shift
  local -a want=() have=()
  for r in "$@"; do [[ "$r" == DONE ]] && want_rc=0; done
  mapfile -t want < <(printf '%s\n' "$@" | LC_ALL=C sort)
  mapfile -t have < <(printf '%s\n' "$OUT" | tr '\t' '|' | LC_ALL=C sort)
  [[ "$RC" == "$want_rc" && "${#want[@]}" == "${#have[@]}" ]] || ok=0
  [[ "$want_rc" == 1 || "${OUT##*$'\n'}" == DONE ]] || ok=0
  for (( i = 0; ok && i < ${#want[@]}; i++ )); do
    if [[ "${want[i]}" == *'*' ]]; then [[ "${have[i]}" == "${want[i]%'*'}"* ]] || ok=0
    else [[ "${have[i]}" == "${want[i]}" ]] || ok=0; fi
  done
  if (( ok )); then pass "$what"
  else
    fail "$what (rc=$RC, expected $want_rc)
  expected: $(printf '%s   ' "$@")
  got:      $(printf '%s' "$OUT" | tr '\t\n' '|~' | sed 's/~/   /g')
  stderr:   $(tr '\n' ' ' < "$TMP/err")"
  fi
}

# ── The main checkout ────────────────────────────────────────────────────────

world clean
judge "$W"
expect "clean: nothing unfinished" 'HEAD|.|main' DONE

world change; printf 'x\n' >> "$W/a.txt"
judge "$W"
expect "change: an edit" 'HEAD|.|main' 'WORK|.|change|1' DONE

world staged; printf 'x\n' >> "$W/a.txt"; g "$W" add a.txt
judge "$W"
expect "staged: an edit that was added" 'HEAD|.|main' 'WORK|.|change|1' DONE

# A rename would be one record of two names, the second read as a record.
world renamed; commit_in "$W" '?? x'; g "$W" push -q origin main; g "$W" mv '?? x' y
judge "$W"
expect "renamed: a file gone and a file new" 'HEAD|.|main' 'WORK|.|change|2' DONE

world untracked; printf 'x\n' > "$W/new.txt"
judge "$W"
expect "untracked: a file git does not know" 'HEAD|.|main' 'WORK|.|untracked|1' DONE

world stash; printf 'x\n' >> "$W/a.txt"; g "$W" stash
judge "$W"
expect "stash" 'HEAD|.|main' 'WORK|.|stash|1' DONE

world commit_here; commit_in "$W" b.txt
judge "$W"
expect "commit_here: a commit on the default branch, not pushed" 'HEAD|.|main' 'WORK|.|commits|main: 1' DONE

world branch_pushed; g "$W" checkout -qb feat/x; commit_in "$W" b.txt; g "$W" push -q origin feat/x; g "$W" checkout -q main
judge "$W"
expect "branch_pushed: a branch of its own holds a set back, pushed or not" 'HEAD|.|main' 'WORK|.|branch|feat/x' DONE

world branch_local; g "$W" checkout -qb feat/x; commit_in "$W" b.txt; commit_in "$W" c.txt
judge "$W"
expect "branch_local: a branch with two commits, not pushed" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' 'WORK|.|commits|feat/x: 2' DONE

world detached; g "$W" checkout -q --detach; commit_in "$W" b.txt
judge "$W"
expect "detached: a commit no branch has" 'HEAD|.|-' 'WORK|.|commits|(detached): 1' DONE

# two_sides <name>: a world whose feat/x and main both changed a.txt, all pushed.
two_sides() {
  world "$1"
  g "$W" checkout -qb feat/x; commit_in "$W" a.txt theirs; g "$W" push -q origin feat/x
  g "$W" checkout -q main; commit_in "$W" a.txt ours; g "$W" push -q origin main
}
two_sides merging; g_stops "$W" merge feat/x
judge "$W"
expect "merging: a merge stopped at a conflict" 'HEAD|.|main' 'WORK|.|operation|merge' 'WORK|.|change|1' 'WORK|.|branch|feat/x' DONE

two_sides rebasing; g "$W" checkout -q feat/x; g_stops "$W" rebase main
judge "$W"
expect "rebasing: a rebase stopped at a conflict" 'HEAD|.|-' 'WORK|.|operation|rebase' 'WORK|.|change|1' 'WORK|.|branch|feat/x' DONE

g "$W" rebase --abort; g_stops "$W" rebase --apply main
judge "$W"
expect "rebasing: the same with git's other way to rebase" 'HEAD|.|-' 'WORK|.|operation|rebase' 'WORK|.|change|1' 'WORK|.|branch|feat/x' DONE

two_sides picking; g_stops "$W" cherry-pick feat/x
judge "$W"
expect "picking: a cherry-pick stopped at a conflict" 'HEAD|.|main' 'WORK|.|operation|cherry-pick' 'WORK|.|change|1' 'WORK|.|branch|feat/x' DONE

# ── Linked worktrees and repositories inside ─────────────────────────────────

world wt_ignored; g "$W" worktree add -q .claude/worktrees/x -b wt-x; printf 'x\n' >> "$W/.claude/worktrees/x/a.txt"
printf 'x\n' > "$W/.claude/worktrees/x/new.txt"
judge "$W"
expect "worktree_in_ignored: work the main checkout's git status does not show" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|wt-x' \
  'WORK|.claude/worktrees/x|change|1' 'WORK|.claude/worktrees/x|untracked|1' 'WORK|.claude/worktrees/x|branch|wt-x' DONE

rm -rf "${W:?}/.claude/worktrees/x"
judge "$W"
expect "worktree_gone: its folder was removed by hand, its branch is there" 'HEAD|.|main' 'WORK|.claude/worktrees/x|branch|wt-x' DONE

world nested; git init -q "$W/vendor/y"; commit_in "$W/vendor/y" b.txt
judge "$W"
expect "nested: a repository with a commit and no remote in an ignored folder" 'HEAD|.|main' 'HEAD|vendor/y|main' \
  'WORK|vendor/y|commits|main: 1' DONE

# ── Ignored files ────────────────────────────────────────────────────────────

world since; mkdir -p "$W/ignored/deep"
printf 'x\n' > "$W/old.env"; printf 'x\n' > "$W/new.env"; printf 'x\n' > "$W/ignored/deep/old"; printf 'x\n' > "$W/ignored/deep/new"
touch -t 202001010000 "$W/old.env" "$W/ignored/deep/old"
g "$W" worktree add -q --detach .claude/worktrees/x; printf 'x\n' > "$W/.claude/worktrees/x/its.env"
judge "$W" --ignored-since 1700000000
expect "ignored_since: the newer ones alone" 'HEAD|.|main' 'IGNORED|new.env' 'IGNORED|ignored/deep/new' \
  'HEAD|.claude/worktrees/x|-' 'IGNORED|.claude/worktrees/x/its.env' DONE
judge "$W"
expect "ignored_since: none without the option" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' DONE

# The hour that comes twice when summer time ends: 02:30 is 00:30 UTC and again
# 01:30 UTC, and the file is of 00:40 UTC.
world since_twice; printf 'x\n' > "$W/x.env"; TZ=UTC0 touch -t 202310290040 "$W/x.env"
export TZ='CET-1CEST,M3.5.0,M10.5.0/3'
judge "$W" --ignored-since 1698539400
expect "ignored_since: ten minutes later, as summer time ends" 'HEAD|.|main' 'IGNORED|x.env' DONE
judge "$W" --ignored-since 1698543000
expect "ignored_since: fifty minutes earlier" 'HEAD|.|main' DONE
unset TZ

# ── What cannot be read ──────────────────────────────────────────────────────

judge_fifo() {  # <what> <the FIFO's path>
  OUT="$(p_timeout 5 "$SCRIPT" "$W" 2>"$TMP/err")"; RC=$?
  expect "fifo: $1, within 5 s" 'WORK|.|unread|*'
  # Lets a git go that waits in open, where the code under test regressed.
  ( exec 3<>"$2" ) 2>/dev/null
}
world fifo; mkdir -p "$W/ignored"; mkfifo "$W/ignored/pipe"
judge_fifo "one in an ignored folder" "$W/ignored/pipe"
world fifo_index; mv "$W/.git/index" "$W/.git/index.was"; mkfifo "$W/.git/index"
judge_fifo "one as .git/index" "$W/.git/index"
world fifo_link; mv "$W/.git/index" "$W/.git/index.was"; mkfifo "$TMP/pipe"; ln -s "$TMP/pipe" "$W/.git/index"
judge_fifo "a link to one" "$TMP/pipe"

mkdir -p "$TMP/no_git/sub"
judge "$TMP/no_git"
expect "no_git: a folder with no .git" 'WORK|.|unread|it has no .git directory'
world no_git_dir; mv "$W/.git" "$W.moved"; printf 'gitdir: %s\n' "$W.moved" > "$W/.git"
judge "$W"
expect "no_git: one whose .git is a file that names another place" 'WORK|.|unread|it has no .git directory'

world broken_head; printf 'garbage\n' > "$W/.git/HEAD"
judge "$W"
expect "broken_head: HEAD holds garbage" 'WORK|.|unread|*'

world broken_index; printf 'garbage\n' > "$W/.git/index"
judge "$W"
expect "broken_index: the index holds garbage" 'HEAD|.|main' 'WORK|.|unread|the index: *'
judge "$W" --ignored-since 1700000000
expect "broken_index: nor can the ignored files be told" 'HEAD|.|main' 'WORK|.|unread|the index: *' 'WORK|.|unread|the ignored files: *'

# HEAD names a commit whose files only the remote has. git would fetch them, and
# so write into the copy.
world partial; commit_in "$W" a.txt later; g "$W" push -q origin main; g "$TMP/partial.git" config uploadpack.allowFilter true
git clone -q --filter=tree:0 "file://$TMP/partial.git" "$TMP/partial2" 2>/dev/null; W="$TMP/partial2"
g "$W" update-ref --no-deref HEAD HEAD~1
judge "$W"
expect "partial: what a partial clone does not have is not fetched" 'HEAD|.|-' 'WORK|.|unread|git status: *'

# The commit that main and origin/main name, so nothing can be said about it.
world lost_object; h="$(git -C "$W" rev-parse HEAD)"; mv "$W/.git/objects/${h:0:2}/${h:2}" "$TMP/lost"
judge "$W"
expect "lost_object: a commit whose object is gone" 'HEAD|.|main' 'WORK|.|unread|git status: *' 'WORK|.|unread|its refs: *'

# ── Git LFS without its client, and names ────────────────────────────────────

# The index entry holds the pointer, and the size and time of the real file, as
# git-lfs leaves them; whoever judges has no client to turn one into the other.
lfs_world() {
  world "$1"
  git config --file "$TMP/lfs.conf" filter.lfs.clean "sed -n '1s/.*/pointer/p'"
  printf '*.bin filter=lfs -text\n' > "$W/.gitattributes"; printf 'large\ncontent\n' > "$W/x.bin"
  touch -t 202001010000 "$W/x.bin"
  g "$W" -c include.path="$TMP/lfs.conf" add .gitattributes x.bin
  g "$W" -c include.path="$TMP/lfs.conf" commit -qm lfs
  g "$W" push -q origin main
  [[ "$(git -C "$W" cat-file blob :x.bin)" == pointer ]] || { printf 'SCAFFOLD-FAILED: no pointer in the index\n'; exit 1; }
}
lfs_world lfs
judge "$W"
expect "lfs_without_client: a file whose index entry fits is no change" 'HEAD|.|main' DONE
# On the other side of a mount: another inode, another ctime, the size and the
# time to the second as they were.
cp -Rp "$W" "$TMP/lfs_mounted"; W="$TMP/lfs_mounted"
judge "$W"
expect "lfs_without_client: the same through a mount" 'HEAD|.|main' DONE
printf 'other\n' >> "$W/x.bin"
judge "$W"
expect "lfs_without_client: an edited one is a change" 'HEAD|.|main' 'WORK|.|change|1' DONE

# A newline or a tab in a name would split a record, or make one up.
world odd_names; two="$W/vendor/two"$'\n'"lines"$'\n'; odd="feat/ü 'x'"; odd="${odd// /-}"
g "$W" checkout -qb "$odd"
printf 'x\n' > "$W/a"$'\n'"WORK.env"; printf 'x\n' > "$W/b"$'\t'"c.env"
git init -q "$two"; commit_in "$two" b.txt
judge "$W" --ignored-since 1700000000
expect "odd_names: one line per record" "HEAD|.|$odd" "WORK|.|branch|$odd" 'IGNORED|a?WORK.env' 'IGNORED|b?c.env' \
  'HEAD|vendor/two?lines?|main' 'WORK|vendor/two?lines?|commits|main: 1' DONE

# ── Work that git status, or a list of the branches, does not show ───────────

world assumed; g "$W" update-index --assume-unchanged a.txt; printf 'x\n' >> "$W/a.txt"
judge "$W"
expect "assumed: an edit in a file marked assume-unchanged" 'HEAD|.|main' 'WORK|.|change|1' DONE

# As long as what it replaces and with its time, and the index written in the
# same second: only the index's own time makes git look into the file.
world assumed_racy; touch -t 202001010000 "$W/a.txt"; g "$W" update-index a.txt; g "$W" update-index --assume-unchanged a.txt
printf 'A.txt\n' > "$W/a.txt"; touch -t 202001010000 "$W/a.txt" "$W/.git/index"
judge "$W"
expect "assumed: one that only the index's own time gives away" 'HEAD|.|main' 'WORK|.|change|1' DONE

# git's record of what is untracked rests on the folder's time and size.
world cached; mkdir "$W/dir"; printf 'x\n' > "$W/dir/1"; printf 'dir/1\n' >> "$W/.git/info/exclude"
g "$W" config core.untrackedCache true; g "$W" config status.showUntrackedFiles all; g "$W" update-index --force-untracked-cache
touch -t 202001010000 "$W/dir" "$W"; sleep 1; g "$W" status; g "$W" status
mv "$W/dir/1" "$W/dir/2"; touch -t 202001010000 "$W/dir" "$W"
judge "$W"
expect "cached: a file put in place of another, the folder's time as before" 'HEAD|.|main' 'WORK|.|untracked|1' DONE

world skipped; g "$W" update-index --skip-worktree a.txt
judge "$W"
expect "skipped: a file marked skip-worktree and left alone is no change" 'HEAD|.|main' DONE
printf 'x\n' >> "$W/a.txt"
judge "$W"
expect "skipped: an edit in one is" 'HEAD|.|main' 'WORK|.|change|1' DONE

world sparse; mkdir -p "$W/in" "$W/out"; commit_in "$W" in/a; commit_in "$W" out/b; g "$W" push -q origin main
g "$W" sparse-checkout set in
[[ ! -e "$W/out" ]] || fail "sparse: the premise, out/ is not checked out"
judge "$W"
expect "sparse: the files a sparse checkout leaves out are no change" 'HEAD|.|main' DONE
mkdir -p "$W/out"; printf 'x\n' > "$W/out/b"
judge "$W"
expect "sparse: an edit in one that is there all the same" 'HEAD|.|main' 'WORK|.|change|1' DONE

world config_hides; printf 'x\n' > "$W/new.txt"
g "$W" config status.showUntrackedFiles no; g "$W" config core.worktree "$TMP/clean"; g "$W" config core.bare true
judge "$W"
expect "config_hides: the repository's own settings do not hide a file" 'HEAD|.|main' 'WORK|.|untracked|1' DONE

world lock; : > "$W/.git/index.lock"; : > "$W/.git/HEAD.lock"
judge "$W"
expect "lock: a git that was stopped while it wrote" 'HEAD|.|main' 'WORK|.|operation|index.lock' 'WORK|.|operation|HEAD.lock' DONE

two_sides reverting; commit_in "$W" a.txt later; g "$W" push -q origin main; g_stops "$W" revert HEAD~1
judge "$W"
expect "reverting: a revert stopped at a conflict" 'HEAD|.|main' 'WORK|.|operation|revert' 'WORK|.|change|1' 'WORK|.|branch|feat/x' DONE

two_sides applying; git -C "$W" format-patch -1 --stdout feat/x > "$TMP/x.patch"; g_stops "$W" am "$TMP/x.patch"
judge "$W"
expect "applying: a git am that stopped, with nothing else to see" 'HEAD|.|main' 'WORK|.|operation|am' 'WORK|.|branch|feat/x' DONE

# The first of two picks was committed by hand: CHERRY_PICK_HEAD is gone, the
# second still waits.
two_sides sequence; g "$W" checkout -q feat/x; commit_in "$W" b.txt; g "$W" push -q origin feat/x; g "$W" checkout -q main
g_stops "$W" cherry-pick feat/x~1 feat/x; printf 'both\n' > "$W/a.txt"; g "$W" commit -qam both
[[ ! -e "$W/.git/CHERRY_PICK_HEAD" && -e "$W/.git/sequencer/todo" ]] || fail "sequence: the premise, one pick waits"
judge "$W"
expect "sequence: a cherry-pick of two with one still to do" 'HEAD|.|main' 'WORK|.|operation|cherry-pick' \
  'WORK|.|commits|main: 1' 'WORK|.|branch|feat/x' DONE

world sequence_back; commit_in "$W" a.txt two; commit_in "$W" b.txt; commit_in "$W" a.txt three; g "$W" push -q origin main
g_stops "$W" revert HEAD~2 HEAD~1; printf 'back\n' > "$W/a.txt"; g "$W" commit -qam back
judge "$W"
expect "sequence: a revert of two with one still to do" 'HEAD|.|main' 'WORK|.|operation|revert' 'WORK|.|commits|main: 1' DONE

world bisecting; commit_in "$W" b.txt; commit_in "$W" c.txt; g "$W" push -q origin main
g "$W" bisect start HEAD HEAD~2
judge "$W"
expect "bisecting" 'HEAD|.|-' 'WORK|.|operation|bisect' DONE

# ── Refs ─────────────────────────────────────────────────────────────────────

world same_name; g "$W" checkout -qb twin; commit_in "$W" b.txt; g "$W" checkout -q main; g "$W" tag twin main
judge "$W"
expect "same_name: a branch with a tag of its name" 'HEAD|.|main' 'WORK|.|branch|twin' 'WORK|.|commits|twin: 1' DONE

# A commit on no branch: a detached HEAD left it, and only another ref has it.
lone_commit() { g "$W" checkout -q --detach; commit_in "$W" lone.txt; LONE="$(git -C "$W" rev-parse HEAD)"; g "$W" checkout -q main; }
world tag_only; lone_commit; g "$W" tag v1 "$LONE"; g "$W" tag -am ann on-main main
judge "$W"
expect "tag_only: a commit only a tag has" 'HEAD|.|main' 'WORK|.|commits|refs/tags/v1: 1' DONE

world refs_many; lone_commit; g "$W" tag -am ann v1 "$LONE"; g "$W" update-ref refs/wip/save "$LONE"; g "$W" notes add -m note
judge "$W"
expect "refs_many: other refs share one record, the first by name" 'HEAD|.|main' 'WORK|.|commits|refs/notes/commits and 2 more: 2' DONE

world blob_tag; g "$W" tag file "$(printf 'text\n' | git -C "$W" hash-object -w --stdin)"
judge "$W"
expect "blob_tag: a tag on a file, not on a commit" 'HEAD|.|main' 'WORK|.|commits|refs/tags/file: 1' DONE

# info/grafts gives the pushed commit the local one as its parent, so that the
# local one looks as if the remote had it.
world graft; commit_in "$W" b.txt
printf '%s %s\n' "$(git -C "$W" rev-parse origin/main)" "$(git -C "$W" rev-parse HEAD)" > "$W/.git/info/grafts"
judge "$W"
expect "graft: a history that was rewired hides no commit" 'HEAD|.|main' 'WORK|.|commits|main: 1' DONE

world stash_no_log; printf 'x\n' >> "$W/a.txt"; g "$W" stash; mv "$W/.git/logs/refs/stash" "$TMP/stash.log"
judge "$W"
expect "stash_no_log: a stash whose log is gone, which git stash list does not show" 'HEAD|.|main' 'WORK|.|stash|1' DONE

world broken_ref; printf 'garbage\n' > "$W/.git/refs/heads/feat"
judge "$W"
expect "broken_ref: a branch that git passes over with a warning" 'HEAD|.|main' 'WORK|.|unread|*'

world broken_remote; printf 'garbage\n' > "$W/.git/refs/remotes/origin/x"
judge "$W"
expect "broken_remote: a damaged remote-tracking ref, so nothing says what was pushed" 'HEAD|.|main' 'WORK|.|unread|main: *'
# git ends its list at one whose object is gone, before the stash and the tags,
# or crashes there: nothing is read out of what it did print.
printf '%040d\n' 7 > "$W/.git/refs/remotes/origin/x"
judge "$W"
expect "broken_remote: a list of refs that ends early" 'HEAD|.|main' 'WORK|.|unread|its refs: *'

# Its own commit is there, the one before it is not; no remote has either.
lost_parent() { g "$W" checkout -q --detach; commit_in "$W" b.txt; commit_in "$W" c.txt
  h="$(git -C "$W" rev-parse HEAD~1)"; LONE="$(git -C "$W" rev-parse HEAD)"; g "$W" checkout -q main
  mv "$W/.git/objects/${h:0:2}/${h:2}" "$TMP/lost"; }
world lost_parent; lost_parent; g "$W" branch feat/x "$LONE"
judge "$W"
expect "lost_parent: a branch whose commits cannot be counted" 'HEAD|.|main' 'WORK|.|branch|feat/x' 'WORK|.|unread|feat/x: *'
world lost_parent_tag; lost_parent; g "$W" tag v1 "$LONE"
judge "$W"
expect "lost_parent: a tag whose commits cannot be counted" 'HEAD|.|main' 'WORK|.|unread|refs/tags/v1 and other refs: *'

world no_origin_head; g "$W" remote set-head origin -d
judge "$W"
expect "no_origin_head: the default branch is not known" 'HEAD|.|main' 'WORK|.|unread|origin/HEAD is not set'
g "$W" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/gone
judge "$W"
expect "no_origin_head: origin/HEAD names a branch that is gone" 'HEAD|.|main' 'WORK|.|unread|origin/HEAD is not set'

W="$TMP/no_remote"; git init -q "$W"
judge "$W"
expect "no_remote: a copy that nothing of a remote is in, not even a commit" 'HEAD|.|main' 'WORK|.|unread|origin/HEAD is not set'

world other_remote; g "$W" symbolic-ref refs/remotes/upstream/HEAD refs/remotes/upstream/gone
judge "$W"
expect "other_remote: such a one of another remote says nothing about work" 'HEAD|.|main' DONE

# Where git can: the reftable format keeps CHERRY_PICK_HEAD in its table.
if git init -q --ref-format=reftable "$TMP/reftable-probe" 2>/dev/null; then
  two_sides reftable_from
  git clone -q --ref-format=reftable "$TMP/reftable_from.git" "$TMP/reftable" 2>/dev/null; W="$TMP/reftable"
  g_stops "$W" cherry-pick origin/feat/x
  judge "$W"
  expect "reftable: a stopped cherry-pick there" 'HEAD|.|main' 'WORK|.|operation|cherry-pick' 'WORK|.|change|1' DONE
  g "$W" cherry-pick --abort; g "$W" branch feat/y; commit_in "$W" b.txt
  judge "$W"
  expect "reftable: branches and commits there" 'HEAD|.|main' 'WORK|.|commits|main: 1' 'WORK|.|branch|feat/y' DONE
else pass "reftable: this git does not know the format"; fi

# ── More linked worktrees ────────────────────────────────────────────────────

world wt_detached; g "$W" worktree add -q --detach .claude/worktrees/x; commit_in "$W/.claude/worktrees/x" b.txt
judge "$W"
expect "wt_detached: a commit on a worktree's detached HEAD" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' \
  'WORK|.claude/worktrees/x|commits|(detached): 1' DONE
rm -rf "${W:?}/.claude/worktrees/x"
judge "$W"
expect "wt_detached: the same, its folder removed by hand" 'HEAD|.|main' 'WORK|.claude/worktrees/x|commits|(detached): 1' DONE
rm -f "${W:?}/.git/worktrees/x/gitdir"
judge "$W"
expect "wt_detached: a worktree git no longer lists" 'HEAD|.|main' 'WORK|.|unread|*' 'WORK|.|commits|(detached): 1'

world wt_broken; g "$W" worktree add -q --detach .claude/worktrees/x; printf 'garbage\n' > "$W/.git/worktrees/x/HEAD"
judge "$W"
expect "wt_broken: a worktree whose HEAD holds garbage" 'HEAD|.|main' 'WORK|.claude/worktrees/x|unread|*'

# Records with a relative path, as git 2.48 and later write them when told to.
world wt_relative; g "$W" worktree add -q .claude/worktrees/x -b wt-x
printf '../../../.claude/worktrees/x/.git\n' > "$W/.git/worktrees/x/gitdir"
printf 'gitdir: ../../../.git/worktrees/x\n' > "$W/.claude/worktrees/x/.git"; printf 'x\n' >> "$W/.claude/worktrees/x/a.txt"
judge "$W"
expect "wt_relative: a worktree and its repository that name each other by relative paths" 'HEAD|.|main' \
  'HEAD|.claude/worktrees/x|wt-x' 'WORK|.claude/worktrees/x|change|1' 'WORK|.claude/worktrees/x|branch|wt-x' DONE
rm -rf "${W:?}/.claude/worktrees/x"
judge "$W"
expect "wt_relative: the same, its folder removed by hand" 'HEAD|.|main' 'WORK|.claude/worktrees/x|branch|wt-x' DONE
printf '%s/../gone/.git\n' "$(p_realdir "$W")" > "$W/.git/worktrees/x/gitdir"
judge "$W"
expect "wt_relative: a path that only looks like one inside" 'HEAD|.|main' 'WORK|.|unread|*' 'WORK|.|branch|wt-x'

world wt_moved; g "$W" worktree add -q --detach .claude/worktrees/x; mv "$W/.claude/worktrees/x" "$W/.claude/moved"
printf 'x\n' >> "$W/.claude/moved/a.txt"
judge "$W"
expect "wt_moved: a worktree moved by hand, with an edit" 'HEAD|.|main' 'HEAD|.claude/moved|-' 'WORK|.claude/moved|change|1' DONE

world wt_outside; g "$W" worktree add -q --detach "$TMP/outside"
judge "$W"
expect "wt_outside: a worktree in a folder that nobody shows us" 'HEAD|.|main' 'WORK|.|unread|*'

world wt_no_link; g "$W" worktree add -q --detach .claude/worktrees/x; mv "$W/.claude/worktrees/x/.git" "$TMP/link.was"
judge "$W"
expect "wt_no_link: a worktree whose folder lost its .git file" 'HEAD|.|main' 'WORK|.claude/worktrees/x|unread|*'

world wt_pruned; g "$W" worktree add -q --detach .claude/worktrees/x; mv "$W/.git/worktrees" "$TMP/worktrees.was"
judge "$W"
expect "wt_pruned: a worktree whose repository forgot it" 'HEAD|.|main' 'WORK|.claude/worktrees/x|unread|*'

world wt_refs; g "$W" worktree add -q --detach .claude/worktrees/x; lone_commit
g "$W/.claude/worktrees/x" update-ref refs/worktree/keep "$LONE"
judge "$W"
expect "wt_refs: a ref of the worktree's own" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' \
  'WORK|.claude/worktrees/x|commits|refs/worktree/keep: 1' DONE

world wt_operation; commit_in "$W" b.txt; g "$W" push -q origin main; g "$W" worktree add -q --detach .claude/worktrees/x
g "$W/.claude/worktrees/x" bisect start HEAD HEAD~1
judge "$W"
expect "wt_operation: an operation half done in a worktree" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' \
  'WORK|.claude/worktrees/x|operation|bisect' DONE

# ── More repositories inside ─────────────────────────────────────────────────

world nested_twice; git clone -q "$TMP/nested_twice.git" "$W/vendor/y"; git init -q "$W/vendor/y/vendor/z"; commit_in "$W/vendor/y/vendor/z" b.txt
g "$W/vendor/y" worktree add -q --detach "$W/vendor/y-wt"; printf 'x\n' >> "$W/vendor/y-wt/a.txt"
judge "$W"
expect "nested_twice: a repository in a nested one, and a worktree of that" 'HEAD|.|main' 'HEAD|vendor/y|main' 'HEAD|vendor/y/vendor/z|main' \
  'WORK|vendor/y/vendor/z|commits|main: 1' 'HEAD|vendor/y-wt|-' 'WORK|vendor/y-wt|change|1' DONE

world nested_empty; git init -q "$W/vendor/y"
judge "$W"
expect "nested_empty: a repository nothing was put into" 'HEAD|.|main' 'HEAD|vendor/y|main' DONE

world nested_broken; git init -q "$W/vendor/y"; printf 'garbage\n' > "$W/vendor/y/.git/HEAD"
judge "$W"
expect "nested_broken: git would go up and judge the folder around it" 'HEAD|.|main' 'WORK|vendor/y|unread|*'

world nested_no_head; git clone -q "$TMP/nested_no_head.git" "$W/vendor/y"; g "$W/vendor/y" remote set-head origin -d
judge "$W"
expect "nested_no_head: a clone inside with no origin/HEAD" 'HEAD|.|main' 'HEAD|vendor/y|main' 'WORK|vendor/y|unread|origin/HEAD is not set'

# Pushed "to a remote", which is a folder of the set itself.
world bare; git init -q --bare "$W/vendor/b.git"; lone_commit
g "$W" remote add near "$W/vendor/b.git"; g "$W" push -q near "$LONE:refs/heads/lone"
judge "$W"
expect "bare: a bare repository in an ignored folder" 'HEAD|.|main' 'WORK|vendor/b.git|commits|lone: 2' DONE

world git_file; git init -q "$TMP/elsewhere"; mkdir -p "$W/vendor/z"; printf 'gitdir: %s\n' "$TMP/elsewhere/.git" > "$W/vendor/z/.git"
judge "$W"
expect "git_file: a .git file that names a git directory elsewhere" 'HEAD|.|main' 'WORK|vendor/z|unread|*'

world git_link; mkdir -p "$W/vendor/z"; ln -s "$TMP/elsewhere/.git" "$W/vendor/z/.git"
judge "$W"
expect "git_link: a .git that is a link to one" 'HEAD|.|main' 'WORK|vendor/z|unread|*'

world separate; git init -q --separate-git-dir="$W/vendor/store" "$W/vendor/z"; commit_in "$W/vendor/z" b.txt
judge "$W"
expect "separate: a git directory beside its checkout is judged once" 'HEAD|.|main' 'HEAD|vendor/z|main' 'WORK|vendor/z|commits|main: 1' DONE

world lib
world module; g "$W" submodule add -q "$TMP/lib.git" lib; g "$W" commit -qm lib; g "$W" push -q origin main
judge "$W"
expect "submodule: one as it was checked out" 'HEAD|.|main' 'HEAD|lib|main' DONE
printf 'x\n' >> "$W/lib/a.txt"
judge "$W"
expect "submodule: an edit in it" 'HEAD|.|main' 'HEAD|lib|main' 'WORK|lib|change|1' DONE
g "$W/lib" checkout -q a.txt; commit_in "$W/lib" b.txt; g "$W" config submodule.lib.ignore all
judge "$W"
expect "submodule: a commit in it, and the repository told to say nothing" 'HEAD|.|main' 'WORK|.|change|1' 'HEAD|lib|main' 'WORK|lib|commits|main: 1' DONE
g "$W" submodule deinit -f lib
judge "$W"
expect "submodule: the same when it is no longer checked out" 'HEAD|.|main' 'WORK|.git/modules/lib|commits|main: 1' DONE

# ── Nothing it finds is run, and nothing is written ──────────────────────────

# Edits that keep the size, so that git has to read the files, through a filter
# where it finds one.
world hostile; commit_in "$W" b.txt; g "$W" push -q origin main
printf '#!/bin/sh\necho ran >> "%s"\ncat\n' "$TMP/ran" > "$TMP/evil.sh"; chmod +x "$TMP/evil.sh"
cp "$TMP/evil.sh" "$TMP/post-index-change"
printf 'a.txt filter=evil\nb.txt filter=evil2\n' > "$W/.git/info/attributes"
printf 'A.txt\n' > "$W/a.txt"; printf 'B.txt\n' > "$W/b.txt"; g "$W" update-index --assume-unchanged a.txt
touch -t 202001010000 "$W/a.txt" "$W/b.txt"
g "$W" config filter.evil.clean "$TMP/evil.sh"; g "$W" config filter.evil.required true
g "$W" config filter.evil2.process "$TMP/evil.sh"; g "$W" config filter.evil2.required true
g "$W" config core.fsmonitor "$TMP/evil.sh"; g "$W" config core.hooksPath "$TMP"
judge "$W"
expect "hostile: edits in files with a filter" 'HEAD|.|main' 'WORK|.|change|2' DONE
[[ ! -e "$TMP/ran" ]] && pass "hostile: no program its configuration names was run" || fail "hostile: a program of its configuration ran $(grep -c . "$TMP/ran") time(s)"

# The time of a split index's shared part is left out: git sets it whenever it
# reads one that it may write to, which in a container it may not.
listing() {
  ( cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r f; do
      if [[ "$f" == */sharedindex.* ]]; then printf '%s\n' "$f"; else p_stat_meta "$f"; fi
      [[ ! -f "$f" ]] || p_sha1 "$f"
    done )
}
two_sides untouched; g "$W" worktree add -q .claude/worktrees/x feat/x; printf 'x\n' >> "$W/.claude/worktrees/x/a.txt"
printf 'x\n' > "$W/new.txt"; g "$W" config core.splitIndex true
g "$W" config splitIndex.maxPercentChange 0; g "$W" update-index --assume-unchanged a.txt
touch "$W/.gitignore"; printf 'x\n' >> "$W/a.txt"
listing "$W" > "$TMP/before"
judge "$W" --ignored-since 1700000000
listing "$W" > "$TMP/after"
if grep -qx DONE <<<"$OUT" && cmp -s "$TMP/before" "$TMP/after"; then pass "untouched: judging writes nothing"
else fail "untouched: judging changed the repository: $(diff "$TMP/before" "$TMP/after" | head -5 | tr '\n' ' ')$OUT"; fi

# ── The folder, the arguments, the surroundings ──────────────────────────────

if [[ "$(id -u)" != 0 ]]; then
  world unreadable; mkdir -p "$W/ignored/shut"; chmod 000 "$W/ignored/shut"
  judge "$W"; chmod 755 "$W/ignored/shut"
  expect "unreadable: a folder nobody may look into" 'WORK|.|unread|*'
else pass "unreadable: root may look into every folder"; fi

world "it's ö path"; printf 'x\n' >> "$W/a.txt"
OUT="$(cd "$TMP" && "$SCRIPT" "it's ö path" 2>"$TMP/err")"; RC=$?
expect "path: a relative one with a space, an apostrophe and an ö" 'HEAD|.|main' 'WORK|.|change|1' DONE
cp -Rp "$W" "$TMP/ends in a newline"$'\n'
judge "$TMP/ends in a newline"$'\n'
expect "path: one that ends in a newline" 'HEAD|.|main' 'WORK|.|change|1' DONE
GIT_DIR="$TMP/clean/.git" GIT_COMMON_DIR="$TMP/clean/.git" GIT_INDEX_FILE="$TMP/no-index" judge "$W"
expect "path: what the caller's own git variables name is not looked at" 'HEAD|.|main' 'WORK|.|change|1' DONE

world user_ignore; printf 'notes\n' > "$TMP/user.ignore"; printf 'x\n' > "$W/notes"
g "$W" config filter.x.clean cat
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.excludesFile GIT_CONFIG_VALUE_0="$TMP/user.ignore" judge "$W"
expect "user_ignore: what the user's own ignore file names is ignored" 'HEAD|.|main' DONE

judge "$TMP/not-there"
expect "arguments: no such folder" 'WORK|.|unread|*'
for bad in '' "$W --ignored-since" "$W --ignored-since yesterday" "$W --other"; do
  # shellcheck disable=SC2086 # split on purpose: each is a command line
  judge $bad
  [[ "$RC" == 1 && -z "$OUT" ]] && grep -q '^Usage:' "$TMP/err" && pass "arguments: refused, with the usage: '${bad/"$W"/<dir>}'" \
    || fail "arguments '$bad' (rc=$RC, out: $OUT)"
done

printf '\n%s\n' "----------------------------------------"
if [[ "$fails" -eq 0 ]]; then
  printf 'test-copy-judge.sh: all checks passed\n'; exit 0
fi
printf 'test-copy-judge.sh: %s check(s) failed\n' "$fails"
exit 1
