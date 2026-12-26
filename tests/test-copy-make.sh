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

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

[[ -f "$SCRIPT" ]] || { printf 'SCAFFOLD-FAILED: no copy-make.sh under %s\n' "$ENGINE_DIR"; exit 1; }
command -v git >/dev/null 2>&1 || { printf 'SCAFFOLD-FAILED: no git\n'; exit 1; }
bash -n "$SCRIPT" && pass "copy-make.sh bash -n" || fail "copy-make.sh bash -n"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-make-test.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Owned by this shell only: p_timeout forks, and a child's EXIT must not delete
# the fixture this script is still using.
TMP_OWNER="$BASHPID" TMP_REAL="$(p_realdir "$TMP")"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { chmod -R u+rwX "${TMP:?}" 2>/dev/null; rm -rf "${TMP:?}"; }' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/orig" "$TMP/remote" "$TMP/copies" "$TMP/bin"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" || { printf 'SCAFFOLD-FAILED: git configuration\n'; exit 1; }
git config --file "$TMP/gitconfig" protocol.file.allow always
git config --file "$TMP/gitconfig" init.defaultBranch main
git config --file "$TMP/gitconfig" receive.denyDeleteCurrent ignore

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
# pushed (a.txt, .gitignore) and origin/HEAD set. Made once with git, then copied.
WATCH=()                           # more folders make() keeps an eye on
world() {
  O="$TMP/orig/$1" R="$TMP/remote/$1.git" WATCH=()
  cp -Rp "$TMP/world.git" "$R" && cp -Rp "$TMP/world" "$O" \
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

# snap <folder>: a digest of its names, contents, modes and times.
snap() { (cd "$1" && COPYFILE_DISABLE=1 tar --format=ustar -cf - . 2>/dev/null) > "$TMP/snap.tar"; p_sha1 "$TMP/snap.tar"; }
# make [<arguments>]: copies O to C, which has O's name. OUT is what the script
# said on stdout, RC its status (124: it hung), $TMP/err what it said on stderr.
RUNS=0 CHANGED=0 OUT="" RC=0 C=""
make() {
  local f before="" after=""
  C="$TMP/copies/$(( ++RUNS ))/${O##*/}"; mkdir -p "${C%/*}"
  for f in "$O" "${WATCH[@]}"; do before+=" $(snap "$f")"; done
  touch "$TMP/stamp"
  OUT="$(p_timeout 60 "$SCRIPT" "$O" "$C" "$@" 2>"$TMP/err")"; RC=$?
  for f in "$O" "${WATCH[@]}"; do after+=" $(snap "$f")"; done
  # What was written and put back shows in the time of its entry, which nobody can set.
  f="$(find "$O" "${WATCH[@]}" -cnewer "$TMP/stamp" 2>/dev/null)"
  [[ "$before" == "$after" && -z "$f" ]] || { CHANGED=$(( CHANGED + 1 )); fail "same_original: ${O##*/} was changed: ${f:-by its times or contents}"; }
}
said() { tr '\n' ' ' < "$TMP/err"; }
# leads_back: what in the copy leads to the original.
leads_back() {
  local f
  find "$C" -type f -links +1 2>/dev/null
  find "$C" \( -name alternates -o -name commondir \) -path '*.git/*' 2>/dev/null
  grep -rlF -e "$TMP/orig/" -e "$TMP_REAL/orig/" -- "$C/.git" 2>/dev/null
  while IFS= read -r f; do
    [[ "$(readlink "$f")/" != "$TMP/orig/"* && "$(readlink "$f")/" != "$TMP_REAL/orig/"* ]] || printf '%s\n' "$f"
  done < <(find "$C" -type l 2>/dev/null)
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
  if [[ "$RC" == "$2" && "$OUT" == "$3" && ! -e "$C" && ! -L "$C" && "$(said)" == *"$4"* ]]; then pass "$1"
  else fail "$1 (rc=$RC, stdout: $OUT, stderr: $(said), $(ls -d "$C" 2>&1))"; fi
}
is() {  # <what> <expected> <got>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi
}
no_file() { if [[ ! -e "$C/$2" && ! -L "$C/$2" ]]; then pass "$1"; else fail "$1: $2 is in the copy"; fi; }
c() { git -C "$C" "$@" 2>&1; }

# ── What a copy is ───────────────────────────────────────────────────────────

# A hundred files and more, which git writes several at a time.
world plain; mkdir "$O/many"; for (( i = 0; i < 150; i++ )); do printf '%s\n' "$i" > "$O/many/$i"; done; g "$O" add many; commit_in "$O" b.txt
g "$O" tag -am ann v1; g "$O" push -q origin main v1
make
stands "plain"
is "plain: the same history" "$(git -C "$O" log --format='%H %s' origin/main)" "$(c log --format='%H %s')"
is "plain: origin is the remote" "$R" "$(c remote get-url origin)"
is "plain: every ref the remote has, and no other" \
  "refs/ai-containers/known/tags/v1 refs/heads/main refs/remotes/origin/HEAD refs/remotes/origin/main refs/tags/v1" \
  "$(c for-each-ref --format='%(refname)' | tr '\n' ' ' | sed 's/ $//')"
is "plain: a tag is the same object" "$(git -C "$O" rev-parse v1)" "$(c rev-parse v1)"
is "plain: git finds nothing wrong with it" "" "$(c fsck --full --no-dangling --no-progress)"
is "plain: nothing is said" "" "$(said)"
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

clone "$R" "$TMP/other"; commit_in "$TMP/other" theirs.txt; g "$TMP/other" push -q origin main
g "$C" pull -q; is "pull_and_push: git pull brings the remote's commit" "theirs.txt" "$(cat "$C/theirs.txt")"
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
g "$O" remote set-head origin -d; g "$O" push -q origin main:main
make
refused "no_origin_head: both" 1 "" 'git remote set-head origin -a'
g "$O" push -q origin :main :master main:trunk; g "$O" remote prune origin
make
refused "no_origin_head: neither" 1 "" ': git remote set-head origin -a'
world never_fetched; g "$O" update-ref -d refs/remotes/origin/main; g "$O" remote set-head origin -d
make
refused "no_origin_head: nothing was fetched yet" 1 "" 'git fetch origin && git remote set-head origin -a'

# ── Settings ─────────────────────────────────────────────────────────────────

# keys <configuration file>: "<key>=<value>" of each, a newline as ~.
keys() { git config --file "$1" --no-includes -z --list | tr '\n\0' '~\n' | sed 's/~/=/' | LC_ALL=C sort; }
world settings; odd=' "a\b" ; c # d'$'\t'$'\n''e '
g "$O" config user.name "$odd"; g "$O" config user.email me@example.invalid; g "$O" config workflows.sessionBranch on
g "$O" config filter.up.clean 'tr A-Z a-z'; g "$O" config filter.up.smudge 'tr a-z A-Z'; g "$O" config "odd.a.b \"c\\.d.key" x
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
is "settings: each one, but those of other branches" "$(LC_ALL=C sort <<< "$want")" "$(keys "$C/.git/config")"
is "settings: a name with everything in it" "$odd" "$(c config user.name)"
is "settings: a hook and its mode" "750" "$(p_stat_mode "$C/.git/hooks/pre-commit")"
is "settings: a filter was at work" "SMALL" "$(cat "$C/b.up")"
is "settings: a file that only info/exclude hides" "x" "$(cat "$C/local-notes")"

# What an included file says counts while the files are written; the copy names the
# file as the original does, and does not hold it where git does not.
world included; g "$O" config include.path ../mine.conf; printf '[filter "up"]\n\tclean = tr A-Z a-z\n\tsmudge = tr a-z A-Z\n' > "$O/mine.conf"
commit_in "$O" .gitattributes '*.up filter=up'; commit_in "$O" b.up small; g "$O" push -q origin main
make
stands "included: a filter from an included file"
is "included: it was at work" "SMALL ../mine.conf" "$(cat "$C/b.up") $(c config --local include.path)"
is "included: its settings are not in the copy's own" "" "$(c config --local --get-regexp '^filter')"

# What the user's git would run in a checkout: only filters may, since without
# them the files are not what they should be.
world runs; printf '#!/bin/sh\necho "$0 $*" >> "%s"\ncat\n' "$TMP/ran" > "$TMP/bin/spy"; chmod +x "$TMP/bin/spy"
for h in post-checkout post-index-change reference-transaction post-merge fsmonitor-watchman; do cp "$TMP/bin/spy" "$O/.git/hooks/$h"; done
for k in core.fsmonitor core.sshCommand core.gitProxy core.pager credential.helper core.alternateRefsCommand submodule.lib.update; do g "$O" config "$k" "$TMP/bin/spy $k"; done
for e in post-checkout post-index-change reference-transaction; do g "$O" config "hook.$e.event" "$e"; g "$O" config "hook.$e.command" "$TMP/bin/spy configured"; done
cp "$TMP/gitconfig" "$TMP/gitconfig.was"
for e in post-checkout post-index-change reference-transaction; do git config --file "$TMP/gitconfig" "hook.mine-$e.event" "$e"; git config --file "$TMP/gitconfig" "hook.mine-$e.command" "$TMP/bin/spy global"; done
rm -f "$TMP/ran"
make
cp "$TMP/gitconfig.was" "$TMP/gitconfig"
[[ ! -e "$TMP/ran" ]] && pass "runs: no hook, monitor or other program" || fail "runs: $(sort -u "$TMP/ran" | tr '\n' ' ')"
rm -rf "${C:?}/.git/hooks"; for k in $(git -C "$C" config --name-only --get-regexp '^(hook|core\.(fsm|git|pag))'); do git -C "$C" config --unset "$k"; done
stands "runs: and the copy stands"

world exclude_link; printf 'linked-notes\n' > "$TMP/shared.exclude"; ln -sf "$TMP/shared.exclude" "$O/.git/info/exclude"; ln -s "$TMP/nowhere" "$O/.git/info/attributes"
printf 'x\n' > "$O/linked-notes"
make
stands "exclude_link: an info/exclude that is a link"
[[ -f "$C/.git/info/exclude" && ! -L "$C/.git/info/exclude" ]] && pass "exclude_link: it is a file in the copy" || fail "exclude_link: it is a file in the copy"

# The file core.excludesFile names in the repository's own configuration counts
# less than info/exclude, so its lines have to come first there.
TILDE='~'                          # which git expands, not bash
world excludes_file; printf '*.note\n!b.note\n*.keep' > "$HOME/repo.ignore"; g "$O" config core.excludesFile "$TILDE/repo.ignore"
printf '!c.keep\n' > "$O/.git/info/exclude"; for f in a.note b.note a.keep c.keep; do printf 'x\n' > "$O/$f"; done
make
stands "excludes_file: what the repository's own core.excludesFile hides"
is "excludes_file: hidden as in the original" "a.keep a.note" "$(c ls-files -o -i --exclude-standard | tr '\n' ' ' | sed 's/ $//')"
grep -q '^#.*~/repo\.ignore' "$C/.git/info/exclude" && pass "excludes_file: a comment says where the lines come from" || fail "excludes_file: no comment in $(cat "$C/.git/info/exclude")"
is "excludes_file: the key itself stays out" "" "$(c config --local core.excludesFile)"
g "$O" config core.excludesFile near.ignore; printf 'near-notes\nnear.ignore\n' > "$O/near.ignore"; printf 'x\n' > "$O/near-notes"; rm -f "$O"/*.note "$O"/*.keep
make
stands "excludes_file: named by a path in the original"
is "excludes_file: and its files are there" "x" "$(cat "$C/near-notes")"

# Settings of the original's git directory and of this machine's file system.
world formats; g "$O" config extensions.worktreeConfig true; g "$O" config core.repositoryformatversion 1
mkdir -p "$O/in" "$O/out"; commit_in "$O" in/a; commit_in "$O" out/b; g "$O" push -q origin main; g "$O" sparse-checkout set in
g "$O" config core.ignoreCase maybe; g "$O" config --unset core.ignoreCase; git config --file "$O/.git/config" core.ignoreCase true; git config --file "$O/.git/config" core.fileMode false
make
stands "sparse: a sparse checkout"
[[ ! -e "$O/out" ]] || fail "sparse: the premise, out/ is not checked out"
is "sparse: stays one" "$(ls -A "$O")" "$(rmdir "$C/.ai-containers"; ls -A "$C")"
git init -q "$TMP/probe"
for k in core.ignoreCase core.fileMode; do
  is "formats: $k is this file system's" "$(git -C "$TMP/probe" config --local "$k")" "$(c config --local "$k")"; done
is "formats: no extension that only the original needs" "" "$(c config --local --get-regexp '^extensions')"

# ── Files git ignores ────────────────────────────────────────────────────────

fill_ignored() {
  printf 'SECRET\n' > "$O/.env"; chmod 600 "$O/.env"; mkdir -p "$O/node_modules/.bin" "$O/node_modules/x" "$O/.claude/worktrees" "$O/vendor" "$O/sub/deep"
  printf 'x\n' > "$O/node_modules/x/cli.js"; ln -s ../x/cli.js "$O/node_modules/.bin/x"; printf 'x\n' > "$O/.claude/settings.local.json"
  printf 'x\n' > "$O/sub/deep/its.env"; touch -t 202001010000 "$O/sub/deep/its.env"
  printf 'x\n' > "$O/vendor/file"
}
world ignored; fill_ignored; g "$O" worktree add -q .claude/worktrees/x -b wt-x; git init -q "$O/vendor/y"; commit_in "$O/vendor/y" z.txt
git init -q --bare "$O/vendor/deep/b.git"; printf 'x\n' > "$O/vendor/deep/beside"; mkdir -p "$O/vendor/mod"; printf 'gitdir: /nowhere\n' > "$O/vendor/mod/.git"
mkdir "$O/vendor/up"; cp -Rp "$O/vendor/y/.git" "$O/vendor/up/.GIT"
printf 'x\n' > "$O/vendor/HEAD"
make
stands "ignored"
is "ignored: nothing is said" "" "$(said)"
is "ignored: .env and its mode" "SECRET 600" "$(cat "$C/.env") $(p_stat_mode "$C/.env")"
is "ignored: a link in node_modules" "../x/cli.js x" "$(readlink "$C/node_modules/.bin/x") $(cat "$C/node_modules/.bin/x")"
is "ignored: a file's time" "$(p_stat_meta "$O/sub/deep/its.env" | awk '{ print $NF }')" "$(p_stat_meta "$C/sub/deep/its.env" | awk '{ print $NF }')"
no_file "ignored: a linked worktree stays out" .claude/worktrees/x
is "ignored: what lies beside its folder comes" "x" "$(cat "$C/.claude/settings.local.json")"
for f in y deep/b.git mod up; do no_file "ignored: a repository inside stays out" "vendor/$f"; done
is "ignored: what lies beside them comes" "xxx" "$(cat "$C/vendor/file" "$C/vendor/deep/beside" "$C/vendor/HEAD" | tr -d '\n')"
make --no-ignored
stands "ignored: --no-ignored"
is "ignored: --no-ignored leaves out all of them" ".ai-containers .git .gitignore a.txt" "$(cd "$C" && ls -A | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"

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

# Things in an ignored folder that cp waits for, cannot copy, or that lead back.
world odd_files; mkdir -p "$O/ignored/run" "$O/ignored/ro" "$O/ignored/deep/er"; mkfifo "$O/ignored/run/pipe"; printf 'x\n' > "$O/ignored/run/pid"
perl -MIO::Socket::UNIX -e 'chdir shift; IO::Socket::UNIX->new(Local => "sock", Listen => 1) or die' "$O/ignored/run" 2>/dev/null
printf 'x\n' > "$O/ignored/ro/f"; mkdir -p "$O/envs/ro"; printf 'x\n' > "$O/envs/ro/x.env"; chmod 555 "$O/ignored/ro" "$O/envs/ro"
printf 'x\n' > "$TMP/store"; ln "$TMP/store" "$O/ignored/second_name"
ln -s "$O/a.txt" "$O/ignored/deep/er/abs"; ln -s "$O" "$O/top.env"; ln -s "$O/ignored" "$O/ignored/deep/up"; ln -s /usr/bin/env "$O/ignored/deep/system"; ln -s ../run/pid "$O/ignored/deep/rel"
ln -s "$O/a.txt" "$O/.git/hooks/post-commit"; ln -s ../../a.txt "$O/.git/hooks/post-merge"
make
stands "odd_files: a pipe, a socket, a folder nobody may write to, a file with a second name, links by absolute paths"
is "odd_files: nothing is said" "" "$(said)"
no_file "odd_files: the pipe stays out" ignored/run/pipe; no_file "odd_files: the socket stays out" ignored/run/sock
is "odd_files: what lies beside them comes" "x 555" "$(cat "$C/ignored/run/pid") $(p_stat_mode "$C/ignored/ro")"
is "odd_files: a link into the original leads to the same place in the copy" "../../../a.txt a.txt ../../ignored ." \
  "$(readlink "$C/ignored/deep/er/abs") $(cat "$C/ignored/deep/er/abs") $(readlink "$C/ignored/deep/up") $(readlink "$C/top.env")"
is "odd_files: other links are as they were" "/usr/bin/env ../run/pid ../../a.txt" \
  "$(readlink "$C/ignored/deep/system") $(readlink "$C/ignored/deep/rel") $(readlink "$C/.git/hooks/post-merge")"
is "odd_files: a hook that is such a link" "../../a.txt" "$(readlink "$C/.git/hooks/post-commit")"
chmod 755 "$O/ignored/ro" "$O/envs/ro"
# The user may come by a link, and what made the links may have come so too.
ln -s "$O" "$TMP/orig/by_link"; WATCH=("$O"); O="$TMP/orig/by_link"; ln -s "$O/a.txt" "$O/ignored/by_link"; ln -s "$O/ignored/not/there" "$O/ignored/dangling"
ln -s "$TMP_REAL/orig/odd_files/a.txt" "$O/ignored/real"
make
stands "odd_files: an original that is named by a link"
is "odd_files: and links that name it so, or by its real path" "../a.txt ../ignored/not/there ../a.txt" \
  "$(readlink "$C/ignored/by_link") $(readlink "$C/ignored/dangling") $(readlink "$C/ignored/real")"

if [[ "$(id -u)" != 0 ]]; then
  world unreadable; mkdir -p "$O/ignored/db"; printf 'x\n' > "$O/ignored/db/1"; printf 'x\n' > "$O/ignored/key"; printf 'x\n' > "$O/ignored/ok"; chmod 000 "$O/ignored/db" "$O/ignored/key"
  make
  stands "unreadable: a file and a folder in an ignored folder that we may not read"
  [[ "$(said)" == WARNING:*ignored* ]] && pass "unreadable: which is said" || fail "unreadable: which is said: $(said)"
  is "unreadable: what lies beside them comes" "x" "$(cat "$C/ignored/ok")"
  chmod 755 "$O/ignored/db"
else pass "unreadable: skipped, root may read everything"; fi

# ── Submodules, LFS ──────────────────────────────────────────────────────────

world leaf
world lib; commit_in "$O" b.txt; g "$O" push -q origin main; g "$O" submodule add -q "$TMP/remote/leaf.git" deep/leaf; g "$O" commit -qm leaf; g "$O" push -q origin main
LIB="$O"
world submodule; g "$O" submodule add -q "$TMP/remote/lib.git" 'libs/my lib'; g "$O" commit -qm lib; g "$O" push -q origin main; g "$O" submodule update -q --init --recursive
SUB="$O/libs/my lib"; printf 'x\n' > "$SUB/its.env"; at="$(git -C "$SUB" rev-parse HEAD)"
g "$O" checkout -qb feat/x; g "$SUB" checkout -qb work; commit_in "$SUB" mine.txt; g "$SUB" tag mine; g "$O" commit -qam moved
modules=('HEAD|.|main' 'HEAD|libs/my lib|-' 'HEAD|libs/my lib/deep/leaf|-')
make
stands "submodule: with one inside it, and work in the original" "${modules[@]}"
is "submodule: at the commit main names" "$at b.txt" "$(git -C "$C/libs/my lib" rev-parse HEAD) $(cat "$C/libs/my lib/b.txt")"
is "submodule: a file it ignores" "x" "$(cat "$C/libs/my lib/its.env" 2>&1)"
is "submodule: its remote" "$TMP/remote/lib.git" "$(git -C "$C/libs/my lib" remote get-url origin)"
is "submodule: git knows it as one" " $at" "$(c submodule status -- 'libs/my lib' | cut -c1-41)"
is "submodule: no branch of its own came along" "" "$(git -C "$C/libs/my lib" for-each-ref refs/heads/)"
is "submodule: what the remote had is on record" "$at" "$(git -C "$C/libs/my lib" rev-parse refs/ai-containers/known/HEAD)"
mv "${C%/*}" "$TMP/copies/mounted"; C="$TMP/copies/mounted/${O##*/}"
# Before git submodule update, which would mend a path that no longer holds.
stands "submodule: at another place, as in the container" "${modules[@]}"
g "$C/libs/my lib" fetch -q; g "$C" submodule update -q --init --recursive
stands "submodule: git submodule update has nothing to do" "${modules[@]}"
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
[[ "$(said)" == NOTE:*lib* ]] && pass "submodule: which is said" || fail "submodule: which is said: $(said)"
g "$C" submodule update -q --init lib; is "submodule: which gets it" "more.txt" "$(cat "$C/lib/more.txt")"

world module_unused; g "$O" submodule add -q "$TMP/remote/lib.git" lib; g "$O" commit -qm lib; g "$O" push -q origin main; g "$O" submodule deinit -f lib
make
stands "submodule: one the original does not use is not checked out"
is "submodule: and nothing is said" "" "$(said)"

world module_forms; g "$O" submodule add -q "$TMP/remote/lib.git" abs; clone "$TMP/remote/leaf.git" "$O/old"; g "$O" submodule add -q ../leaf.git old; g "$O" commit -qm both; g "$O" push -q origin main
[[ -d "$O/old/.git" ]] || fail "submodule: the premise, one with a .git folder of its own"
git config --file "$O/.git/modules/abs/config" core.worktree "$O/abs"; printf 'gitdir: %s\n' "$O/.git/modules/abs" > "$O/abs/.git"
make
stands "submodule: tied by absolute paths, or with its own .git folder and a relative URL" 'HEAD|.|main' 'HEAD|abs|-' 'HEAD|old|-'

# The original's submodule is a partial clone without the commit that main names now.
# git would fetch it, and so write into the original.
world module_partial; git -C "$TMP/remote/lib.git" config uploadpack.allowFilter true; git -C "$TMP/remote/lib.git" config uploadpack.allowAnySHA1InWant true
clone "file://$TMP/remote/lib.git" "$O/lib" --filter=blob:none; g "$O" submodule add -q "file://$TMP/remote/lib.git" lib; g "$O" commit -qm lib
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
chmod +x "$TMP/bin/lfs-smudge"; mkdir -p "$O/.git/lfs/objects/ab" "$O/.git/lfs/tmp"; printf 'large\ncontent\n' > "$O/.git/lfs/objects/ab/cd"; printf 'x\n' > "$O/.git/lfs/tmp/half"
g "$O" config filter.large.clean 'echo ab/cd'; g "$O" config filter.large.smudge "$TMP/bin/lfs-smudge"; g "$O" config filter.large.required true
printf 'large\ncontent\n' > "$O/x.bin"; printf '*.bin filter=large -text\n' > "$O/.gitattributes"; g "$O" add .; g "$O" commit -qm large; g "$O" push -q origin main
make
stands "lfs: with a filter that takes them from .git/lfs"
is "lfs: the objects are there, and what was half done is not" "objects" "$(ls -A "$C/.git/lfs")"
is "lfs: the file is whole" "large content" "$(tr '\n' ' ' < "$C/x.bin" | sed 's/ $//')"
g "$O" config filter.large.smudge false
make
refused "lfs: a filter that must work and does not" 1 "" "x.bin"

if command -v git-lfs >/dev/null 2>&1; then
  world lfs_real; for k in 'clean:git-lfs clean -- %f' 'smudge:git-lfs smudge -- %f' 'process:git-lfs filter-process' required:true; do git config --file "$TMP/gitconfig" "filter.lfs.${k%%:*}" "${k#*:}"; done
  printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' > "$O/.gitattributes"; printf 'one\n' > "$O/1.bin"; printf 'two\n' > "$O/2.bin"; printf '[lfs]\n\turl = ssh://git@example.invalid/x.git\n' > "$O/.lfsconfig"
  g "$O" add .; g "$O" commit -qm lfs; g "$O" push -q --no-verify origin main
  gone="$(git -C "$O" cat-file blob :2.bin | sed -n 's/^oid sha256://p')"; mv "$O/.git/lfs/objects/${gone:0:2}/${gone:2:2}/$gone" "$TMP/lost"
  printf '#!/bin/sh\necho "$*" >> "%s"\nexit 1\n' "$TMP/ran" > "$TMP/bin/ssh-spy"; chmod +x "$TMP/bin/ssh-spy"
  rm -f "$TMP/ran"; export GIT_SSH_COMMAND="$TMP/bin/ssh-spy"
  make
  unset GIT_SSH_COMMAND
  stands "lfs_real: git-lfs itself"
  [[ ! -e "$TMP/ran" ]] && pass "lfs_real: the server is not asked" || fail "lfs_real: the server is not asked: $(cat "$TMP/ran")"
  is "lfs_real: a file whose object is there" "one" "$(cat "$C/1.bin")"
  is "lfs_real: one whose object is not stays a pointer" "oid sha256:$gone" "$(sed -n 2p "$C/2.bin")"
  [[ "$(said)" == NOTE:*LFS* ]] && pass "lfs_real: which is said" || fail "lfs_real: which is said: $(said)"
  is "lfs_real: no trace of the making" "objects" "$(ls -A "$C/.git/lfs")"
  is "lfs_real: nor in the settings" "" "$(c config --local --get-regexp '^lfs\.(url|skip)')"
  git config --file "$TMP/gitconfig" --remove-section filter.lfs
else pass "lfs_real: skipped, no git-lfs here"; fi

# ── Originals that are not a plain clone ─────────────────────────────────────

world main_of_wt; O="$TMP/orig/main_of_wt"; printf '/notes\n' >> "$O/.git/info/exclude"; g "$O" worktree add -q "$TMP/orig/linked_worktree" -b wt-x
WATCH=("$O"); O="$TMP/orig/linked_worktree"; printf 'x\n' > "$O/its.env"; printf 'x\n' > "$O/notes"; printf 'x\n' >> "$O/a.txt"
make
stands "linked_worktree_as_original: a whole repository on the default branch"
[[ -d "$C/.git" && ! -L "$C/.git" ]] && pass "linked_worktree_as_original: .git is a folder" || fail "linked_worktree_as_original: .git is no folder"
is "linked_worktree_as_original: with the files it ignores" "xx" "$(cat "$C/its.env" "$C/notes" | tr -d '\n')"

git init -q --bare "$TMP/orig/bare.git"; g "$TMP/orig/bare.git" remote add origin "$TMP/world.git"; g "$TMP/orig/bare.git" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
g "$TMP/orig/bare.git" fetch -q origin; g "$TMP/orig/bare.git" worktree add -q "$TMP/orig/of_bare" -b x origin/main; WATCH=("$TMP/orig/bare.git"); O="$TMP/orig/of_bare"
make
stands "linked_worktree_as_original: one of a bare repository"

world separate; mv "$O/.git" "$TMP/orig/separate.git"; printf 'gitdir: %s\n' "$TMP/orig/separate.git" > "$O/.git"; WATCH=("$TMP/orig/separate.git")
make
stands "separate: its git directory lies elsewhere"

world linked_parts; mkdir "$TMP/orig/parts"; for f in objects hooks info; do mv "$O/.git/$f" "$TMP/orig/parts/$f"; ln -s "$TMP/orig/parts/$f" "$O/.git/$f"; done; WATCH=("$TMP/orig/parts")
for f in "$O"/.git/objects/[0-9a-f][0-9a-f]; do mv "$f" "$TMP/orig/parts/${f##*/}"; ln -s "$TMP/orig/parts/${f##*/}" "$O/.git/objects/"; done
make
stands "linked_parts: parts of its git directory are links"

world lender; commit_in "$O" b.txt; g "$O" push -q origin main; commit_in "$O" private.txt; private="$(git -C "$O" rev-parse HEAD)"
git clone -q --shared "$O" "$TMP/orig/borrower" 2>/dev/null; WATCH=("$O"); O="$TMP/orig/borrower"; g "$O" remote set-url origin "$R"; g "$O" fetch -q; g "$O" remote set-head origin main; g "$O" tag -am ann v1 origin/main
[[ -s "$O/.git/objects/info/alternates" ]] || fail "borrowed: the premise, objects taken from another repository"
make
stands "borrowed: an original that takes objects from another repository"
is "borrowed: and all of its history is there" "" "$(c fsck --full --no-dangling --no-progress)"
git -C "$C" cat-file -e "$private" 2>/dev/null && fail "borrowed: a commit of that repository's own came along" || pass "borrowed: nothing else of that repository came along"

world partial_from; mkdir "$O/d"; for f in 1 2 3; do commit_in "$O" "d/$f" "$f"; done; commit_in "$O" a.txt later; g "$O" push -q origin main; git -C "$R" config uploadpack.allowFilter true
O="$TMP/orig/partial"; clone "file://$R" "$O" --filter=blob:none
make
stands "partial_clone"
is "partial_clone: it is one too" "true blob:none" "$(c config remote.origin.promisor) $(c config remote.origin.partialCloneFilter)"
is "partial_clone: and gets what it does not have" "a.txt" "$(c show HEAD~4:a.txt)"
commit_in "$TMP/orig/partial_from" a.txt newest; g "$TMP/orig/partial_from" push -q origin main; g "$O" fetch -q
make
refused "partial_clone: files of the default branch that only the remote has" 1 "" "git diff --stat HEAD origin/main"
git -C "$O" diff --stat HEAD origin/main >/dev/null 2>&1
make
stands "partial_clone: the command it names brings them"

world shallow_from; commit_in "$O" b.txt; commit_in "$O" c.txt; g "$O" push -q origin main; O="$TMP/orig/shallow"; clone "file://$R" "$O" --depth 1
make
stands "shallow"
is "shallow: as deep as the original" "true 1" "$(c rev-parse --is-shallow-repository) $(c rev-list --count HEAD)"
g "$C" fetch -q --unshallow; is "shallow: and can be made whole" "$(git -C "$R" rev-list --count main)" "$(c rev-list --count HEAD)"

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
  else pass "formats: skipped, this git does not know $name"; fi
done

# Whatever the caller's shell and git are set to.
world surroundings; git config --file "$TMP/gitconfig" init.defaultRefFormat reftable; git config --file "$TMP/gitconfig" init.templateDir "$TMP/template"; git config --file "$TMP/gitconfig" submodule.recurse true
git config --file "$TMP/gitconfig" user.useConfigOnly true; mkdir -p "$TMP/template/hooks"; printf 'x\n' > "$TMP/template/planted"
( export GIT_DIR="$TMP/world/.git" GIT_WORK_TREE="$TMP/world" GIT_INDEX_FILE="$TMP/no.index" GIT_OBJECT_DIRECTORY="$TMP/no.objects" CDPATH="$TMP" GIT_DEFAULT_HASH=sha256 GIT_DEFAULT_REF_FORMAT=reftable GIT_TEMPLATE_DIR="$TMP/template"
  unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL; make; printf '%s\n%s\n' "$RC" "$C" > "$TMP/surroundings" ); { read -r RC; read -r C; } < "$TMP/surroundings"; OUT=""
for k in init.defaultRefFormat init.templateDir submodule.recurse user.useConfigOnly; do git config --file "$TMP/gitconfig" --unset "$k"; done
stands "surroundings: variables and settings that point git elsewhere"
is "surroundings: it is a copy of the folder named" "$R" "$(c remote get-url origin)"
no_file "surroundings: nothing of a template" .git/planted
no_file "surroundings: no reftable" .git/reftable

# ── Names ────────────────────────────────────────────────────────────────────

world "it's ü [x] *"; g "$O" checkout -qb "dév/ü'x"; g "$O" push -q origin "dév/ü'x"; g "$O" remote set-head origin "dév/ü'x"
mkdir -p "$O/ignored/a b" "$O/vendor/[y]*"; printf 'x\n' > "$O/ignored/a b/ü'"$'\n''1'; ln -s "$O/a.txt" "$O/ignored/abs"; git init -q "$O/vendor/[y]*/z"; printf 'x\n' > "$O/vendor/[y]*/-r"; printf 'x\n' > "$O/-f.env"
make
stands "odd_names: a space, an apostrophe, ü, [, * in the path, the branch and the files" "HEAD|.|dév/ü'x"
is "odd_names: ignored files with odd names" "xxx" "$(cat "$C/ignored/a b/ü'"$'\n''1' "$C/vendor/[y]*/-r" "$C/-f.env" | tr -d '\n')"
is "odd_names: a link into such an original" "../a.txt" "$(readlink "$C/ignored/abs")"
no_file "odd_names: a repository under such a name" 'vendor/[y]*/z'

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
O="$TMP/orig/not_there"
OUT="$("$SCRIPT" "$O" "$C" 2>"$TMP/err")"; RC=$?
refused "no such original" 1 "" "ERROR:"

world dest; C="$TMP/copies/there"; mkdir "$C"; printf 'mine\n' > "$C/x"
"$SCRIPT" "$O" "$C" >"$TMP/out" 2>"$TMP/err"; is "dest: one that is there is refused and left alone" "1 mine ERROR:" "$? $(cat "$C/x") $(cut -c1-6 "$TMP/err")"
"$SCRIPT" "$O" "$TMP/copies/no/such" >"$TMP/out" 2>"$TMP/err"; is "dest: its folder has to be there" "1 ERROR:" "$? $(cut -c1-6 "$TMP/err")"
"$SCRIPT" "$O" "$O/ignored/copy" >"$TMP/out" 2>"$TMP/err"; rc=$?; mkdir "$O/ignored"
"$SCRIPT" "$O" "$O/ignored/copy" >"$TMP/out" 2>"$TMP/err"; is "dest: one inside the original is refused" "1 1 ERROR:  " "$rc $? $(cut -c1-6 "$TMP/err") $(ls -A "$O/ignored") "
"$SCRIPT" --help >"$TMP/out" 2>"$TMP/err"; is "--help" "0 Usage" "$? $(cut -c1-5 "$TMP/out" | head -n 1)"
"$SCRIPT" "$O" >"$TMP/out" 2>"$TMP/err"; is "dest: none is given" "1 Usage" "$? $(cut -c1-5 "$TMP/err" | head -n 1)"

# ── Something goes wrong half way ────────────────────────────────────────────

# stub <text>: a cp that is found first; $REAL is the system's own.
REAL="$(command -v cp)"
stub() { printf '#!/usr/bin/env bash\nREAL=%q TMP=%q O=%q\n%s\n' "$REAL" "$TMP" "$O" "$1" > "$TMP/stub/cp"; chmod +x "$TMP/stub/cp"; }
with_stub() { local PATH="$TMP/stub:$PATH"; make; }
mkdir "$TMP/stub"

world no_space; g "$O" config remote.origin.url https://user:hunter2@example.invalid/x.git; stub 'echo "cp: x: No space left on device" >&2; exit 1'
with_stub
refused "no_space" 1 "" "No space left on device"
[[ "$(said)" != *hunter2* ]] && pass "no_space: no word of the password in the URL" || fail "no_space: $(said)"
# Later on, with a folder in the half copy that nobody may write to.
printf 'x\n' > "$O/1.env"; mkdir -p "$O/ignored/ro"; printf 'x\n' > "$O/ignored/ro/f"; chmod 555 "$O/ignored/ro"
stub '"$REAL" "$@" || exit; case "$*" in *ignored*) echo "cp: x: No space left on device" >&2; exit 1 ;; esac'
with_stub
refused "no_space: while the ignored files are copied" 1 "" "No space left on device"
chmod 755 "$O/ignored/ro"

# git packs the original's objects between cp's look at the packs and at the
# single files, so that cp finds them in neither place.
world packed_meanwhile; commit_in "$O" b.txt; g "$O" push -q origin main
stub 'if [[ "$*" == *objects* && ! -e "$TMP/packed" ]]; then : > "$TMP/packed"; to="${!#}"; mkdir -p "$to/pack"; git -C "$O" gc -q --prune=now; for d in "$O"/.git/objects/[0-9a-f][0-9a-f]; do "$REAL" -R "$d" "$to/"; done; exit 0; fi; exec "$REAL" "$@"'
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

# A cp that knows no flag for copying without writing.
world old_cp; printf 'x\n' > "$O/1.env"; stub 'for a; do case "$a" in --reflink*|-c*) echo "cp: illegal option" >&2; exit 64 ;; esac; done; exec "$REAL" "$@"'
with_stub
stands "old_cp: one that refuses the flags for copying without writing"

# Another process commits all the time.
world committing; ( for (( i = 0; i < 60; i++ )); do git -C "$O" commit -q --allow-empty -m "$i"; printf '%s\n' "$i" > "$O/a.txt"; git -C "$O" add a.txt; done ) >/dev/null 2>&1 &
other=$!; CHANGED_WAS=$CHANGED FAILS_WAS=$fails; make >/dev/null; CHANGED=$CHANGED_WAS fails=$FAILS_WAS; wait "$other"
stands "committing: while another process commits in the original"

# Ctrl-C goes to the whole process group. set -m gives the script one of its own. A
# signal that this test was started to ignore (nohup, a job in the background), no
# bash can trap; env can undo that, where it is GNU's.
sigpre=(); if env --default-signal=INT true 2>/dev/null; then sigpre=(env '--default-signal=INT,TERM,HUP'); fi
stopped() {  # <signal> <expected status>
  [[ -z "$("${sigpre[@]}" bash -c "trap -p $1")" ]] || { pass "stopped: skipped for $1, which is ignored where this runs"; return; }
  world "stopped_$1"; mkdir -p "$O/ignored"; printf 'x\n' > "$O/ignored/1"; C="$TMP/copies/stopped_$1"; rm -f "$TMP/reached"
  stub 'case "$*" in *ignored*) : > "$TMP/reached"; sleep 20 ;; esac; exec "$REAL" "$@"'
  set -m
  PATH="$TMP/stub:$PATH" TMPDIR="$TMP/half" "${sigpre[@]}" "$SCRIPT" "$O" "$C" >"$TMP/out" 2>"$TMP/err" &
  local pid=$! i
  set +m
  for (( i = 0; i < 200; i++ )); do [[ ! -e "$TMP/reached" ]] || break; sleep 0.1; done
  [[ -e "$TMP/reached" && -d "$C/.git" ]] || fail "stopped: the premise, a copy half made"
  kill "-$1" -- "-$pid"
  for (( i = 0; i < 100; i++ )); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  (( i < 100 )) || kill -KILL -- "-$pid"
  wait "$pid"; RC=$?; OUT="$(cat "$TMP/out")"
  refused "stopped: $1 in the middle" "$2" "" ""
  is "stopped: nothing is left in the temporary folder either" "" "$(ls -A "$TMP/half")"
}
mkdir "$TMP/half"
stopped INT 130
stopped TERM 143
stopped HUP 129

(( CHANGED == 0 )) && pass "same_original: nothing in an original changed, in $RUNS runs"
if [[ "$fails" -eq 0 ]]; then
  printf 'test-copy-make.sh: all checks passed\n'; exit 0
fi
printf 'test-copy-make.sh: %s check(s) failed\n' "$fails"
exit 1
