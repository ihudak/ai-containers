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
# After a commit git tidies up in the background, and a .git that changes then looks like somebody's work.
git config --file "$TMP/gitconfig" maintenance.auto false
git config --file "$TMP/gitconfig" gc.auto 0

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
# one commit pushed (a.txt, .gitignore) and origin/HEAD set. Made once with git and
# copied from then on: there are more than a hundred.
world() {
  W="$TMP/$1"
  cp -Rp "$TMP/world.git" "$W.git" && cp -Rp "$TMP/world" "$W" \
    && git config --file "$W/.git/config" remote.origin.url "$W.git" || { printf 'SCAFFOLD-FAILED: a world for %s\n' "$1"; exit 1; }
}
git init -q --bare "$TMP/world.git" && git init -q "$TMP/seed" || { printf 'SCAFFOLD-FAILED: git init\n'; exit 1; }
printf '/ignored/\n/.claude/\n/vendor/\n*.env\n' > "$TMP/seed/.gitignore"
g "$TMP/seed" add .gitignore
commit_in "$TMP/seed" a.txt
g "$TMP/seed" push -q "$TMP/world.git" main
git clone -q "$TMP/world.git" "$TMP/world" 2>/dev/null
[[ "$(git -C "$TMP/world" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null)" == refs/remotes/origin/main ]] \
  || { printf 'SCAFFOLD-FAILED: a clone with origin/HEAD\n'; exit 1; }

# What waits for something waits for good, so this limit is for a busy machine.
SOON=20
OUT="" RC=0 JUDGED=()
judge() {  # <dir> [<arguments>]; a run that hangs is killed after 20 s (rc 124)
  local -a lists=()
  JUDGED=("$@")
  # JUDGE_WALKED=1 gives every case that has none of its own the lists that copies-lib.sh has.
  [[ -z "${JUDGE_WALKED:-}" || ! -d "${1:-}" || " $* " == *' --walked '* ]] || { walk "$@"; lists=(--walked "$TMP/walk/0"); }
  OUT="$(p_timeout 20 "$SCRIPT" "$@" "${lists[@]}" 2>"$TMP/err")"; RC=$?
}
# walk <dir> [<arguments>]: what the launcher's find would say of it, in $TMP/walk/0.found, and with
# --ignored <seconds> among the arguments in 0.later; as _copies_walk in copies-lib.sh writes them.
# The change times one by one, since busybox's find does not compare them.
mkdir "$TMP/walk"
walk() {
  local dir="$1" since="" f at to="$TMP/walk/0" why
  while (( $# > 0 )); do [[ "$1" != --ignored ]] || since="${2:-}"; shift; done
  rm -f "${TMP:?}/walk/0.later"
  if (cd -- "$dir" && LC_ALL=C find . \( -type p -o -type b -o -type c -o -iname .git -o -iname HEAD -o -type l -path '*/.[gG][iI][tT]/*' \) -print0) > "$to.found" 2>"$TMP/walk/err"; then printf 'END %s\0' "$dir" >> "$to.found"
  else IFS= read -r why < "$TMP/walk/err"; printf 'FAILED %s\0' "$why" >> "$to.found"; return 0; fi
  [[ "$since" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 0
  while IFS= read -r -d '' f; do
    if [[ "$since" != 1 ]]; then
      at="$(changed_at "$dir/$f")"
      awk -v a="$at" -v b="$since" 'BEGIN { split(a, x, "."); split(b, y, "."); f = substr(x[2] "000000000", 1, 9) ""; if (x[1] + 0 != y[1] + 0) exit !(x[1] + 0 > y[1] + 0); exit !(f == "000000000" || f > (substr(y[2] "000000000", 1, 9) "")) }' || continue
    fi
    printf '%s\0' "$f"
  done < <(cd -- "$dir" && find . -name .git -prune -print0 -o ! -type s -print0) > "$to.later"
  printf 'END %s %s\0' "$since" "$dir" >> "$to.later"
}
# walked <what>: the last judge says the same, line for line, when it gets the lists.
walked() {
  local own="$OUT" own_rc="$RC"
  walk "${JUDGED[@]}"; judge "${JUDGED[@]}" --walked "$TMP/walk/0"
  if [[ "$OUT" == "$own" && "$RC" == "$own_rc" ]]; then pass "$1, by the lists"
  else fail "$1, by the lists (rc=$RC, by itself $own_rc)
  by itself:    $(tr '\t\n' '|~' <<< "$own" | sed 's/~/   /g')
  by the lists: $(tr '\t\n' '|~' <<< "$OUT" | sed 's/~/   /g')
  stderr:       $(tr '\n' ' ' < "$TMP/err")"; fi
}
# expect <what> <record>…: the last judge printed exactly these records, in any
# order, fields split by `|`. A record that ends in `*` matches by its beginning.
# DONE among them: it is the last line and the exit status is 0; else 1. The id of a commit
# that was left behind is not compared: "left: its id" is the case for that.
expect() {
  local what="$1" ok=1 i want_rc=1 r; shift
  local -a want=() have=()
  for r in "$@"; do [[ "$r" == DONE ]] && want_rc=0; done
  mapfile -t want < <(printf '%s\n' "$@" | LC_ALL=C sort)
  mapfile -t have < <(printf '%s\n' "$OUT" | tr '\t' '|' | sed -E 's/\(left behind\) [0-9a-f]{12}: /(left behind): /' | LC_ALL=C sort)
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
mkdir "$W/folder"; printf 'x\n' > "$W/folder/1"; printf 'x\n' > "$W/folder/2"
judge "$W"
expect "untracked: a new folder counts by its files" 'HEAD|.|main' 'WORK|.|untracked|3' DONE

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

# changed_at <file>: its change time, as the library hands on that of a file it wrote.
changed_at() { local -x LC_ALL=C; { gnustat -c %.9Z "$1" || stat -c %.9Z "$1" || stat -f %Fc "$1"; } 2>/dev/null; }
# A folder that a rule ignores as a whole is one record with a number, so that somebody's own
# file is not lost among those of a package manager. A folder in it that got or lost something
# counts as well. By the change time, since what tar or cp -p
# brings has an old date; git's own time is of no use there.
world ignored; commit_in "$W" .gitignore $'node_modules/\n/vendor/\n/.claude/\n*.env\n'; mkdir -p "$W/packages/api/node_modules/x" "$W/node_modules/a/b" "$W/vendor/old" "$W/conf" "$W/packages/api/src"
printf 'x\n' > "$W/packages/api/src/tracked"; g "$W" add packages; g "$W" commit -qm api; g "$W" push -q origin main
for f in old.env node_modules/old packages/api/node_modules/x/old vendor/old/1; do printf 'x\n' > "$W/$f"; done; sleep 0.05; printf 'x\n' > "$TMP/made"; made="$(changed_at "$TMP/made")"; sleep 0.05
for f in new.env conf/prod.env packages/api/prod.env node_modules/1 node_modules/a/b/2 packages/api/node_modules/x/3; do printf 'x\n' > "$W/$f"; done; ln -s 1 "$W/node_modules/link"; printf 'x\n' > "$W/arrived.env"; printf 'x\n' > "$W/node_modules/arrived"; touch -t 202001010000 "$W/arrived.env" "$W/node_modules/arrived"
judge "$W" --ignored "$made"
expect "ignored: the newer ones alone, a folder that is ignored as a whole with its number" 'HEAD|.|main' 'IGNORED|new.env' 'IGNORED|arrived.env' 'IGNORED|conf/prod.env' 'IGNORED|packages/api/prod.env' \
  'IGNORED|node_modules/|6' 'IGNORED|packages/api/node_modules/|2' DONE
walked "ignored: the newer ones alone, a folder that is ignored as a whole with its number"
judge "$W"
expect "ignored: none without the option" 'HEAD|.|main' DONE
walked "ignored: none without the option"
judge "$W" --ignored 1
expect "ignored: all of them" 'HEAD|.|main' 'IGNORED|new.env' 'IGNORED|arrived.env' 'IGNORED|old.env' 'IGNORED|conf/prod.env' 'IGNORED|packages/api/prod.env' 'IGNORED|node_modules/|8' 'IGNORED|packages/api/node_modules/|4' 'IGNORED|vendor/|3' DONE
walked "ignored: all of them"
printf 'x\n' >> "$W/old.env"; touch -t 202001010000 "$W/old.env"; made="$(changed_at "$W/old.env")"
judge "$W" --ignored "$made"
expect "ignored: nothing is newer than itself" 'HEAD|.|main' DONE
walked "ignored: nothing is newer than itself"
sleep 0.05; printf 'x\n' > "$W/soon.env"
judge "$W" --ignored "$made"
expect "ignored: a moment later is later" 'HEAD|.|main' 'IGNORED|soon.env' DONE
walked "ignored: a moment later is later"
# What is a repository of its own there is asked as one, with its own files.
world ignored_inside; printf 'x\n' > "$TMP/made"; made="$(changed_at "$TMP/made")"; sleep 0.05; git clone -q "$W.git" "$W/vendor/y" 2>/dev/null; g "$W" worktree add -q --detach .claude/worktrees/x
for f in vendor/beside vendor/deep/too vendor/y/its.env vendor/y/ignored/1 .claude/worktrees/x/its.env .claude/notes; do mkdir -p "$(dirname "$W/$f")"; printf 'x\n' > "$W/$f"; done
judge "$W" --ignored "$made"
expect "ignored: with repositories inside" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'HEAD|vendor/y|main' 'IGNORED|vendor/|4' 'IGNORED|.claude/|3' 'IGNORED|vendor/y/its.env' 'IGNORED|vendor/y/ignored/|2' 'IGNORED|.claude/worktrees/x/its.env' DONE
walked "ignored: with repositories inside"
# A bare one has no files of its own, so what somebody laid into its folder is in the number.
world ignored_bare; git init -q --bare "$W/vendor/b.git"; printf 'x\n' > "$TMP/made"; made="$(changed_at "$TMP/made")"; sleep 0.05; printf 'x\n' > "$W/vendor/b.git/notes"
judge "$W" --ignored "$made"
expect "ignored: a file in the folder of a bare repository" 'HEAD|.|main' 'IGNORED|vendor/|2' DONE
walked "ignored: a file in the folder of a bare repository"
# A folder that is moved in brings files with old change times; it alone gets a new one.
world ignored_moved; mkdir -p "$W/ignored" "$W/stays" "$TMP/from/"{notes,conf,app/node_modules,far/deep/er}; for f in ignored/old stays/prod.env; do printf 'x\n' > "$W/$f"; done; git clone -q "$W.git" "$TMP/from/y" 2>/dev/null
for f in notes/diary conf/prod.env app/node_modules/1 far/deep/er/prod.env y/its.env; do printf 'x\n' > "$TMP/from/$f"; done; mkdir "$W/vendor"; commit_in "$W" .gitignore $'/ignored/\n/vendor/\nnode_modules/\n*.env\n'; g "$W" push -q origin main
mkdir -p "$TMP/from/two"$'\n'"lines/deep"; printf 'x\n' > "$TMP/from/two"$'\n'"lines/deep/prod.env"; sleep 0.05; printf 'x\n' > "$TMP/made"; made="$(changed_at "$TMP/made")"; sleep 0.05
mv "$TMP/from/notes" "$W/ignored/notes"; for f in conf app far $'two\nlines'; do mv "$TMP/from/$f" "$W/$f"; done; mv "$TMP/from/y" "$W/vendor/y"
judge "$W" --ignored "$made"
expect "ignored: folders that were moved in" 'HEAD|.|main' 'HEAD|vendor/y|main' 'IGNORED|ignored/|2' 'IGNORED|conf/prod.env' 'IGNORED|app/node_modules/|1' 'IGNORED|far/deep/er/prod.env' 'IGNORED|two?lines/deep/prod.env' 'IGNORED|vendor/|1' 'IGNORED|vendor/y/its.env' DONE
walked "ignored: folders that were moved in"
# So does a folder that a repository with files of its own lies in, however deep.
world ignored_lies_in; mkdir -p "$TMP/moved/a/b/c" "$W/vendor" "$W/.claude/stays"; for f in "$TMP/moved/a/b/c/y" "$W/.claude/stays/z"; do git clone -q "$W.git" "$f" 2>/dev/null; printf 'x\n' > "$f/its.env"; done
sleep 0.05; printf 'x\n' > "$TMP/made"; made="$(changed_at "$TMP/made")"; sleep 0.05; mv "$TMP/moved/a" "$W/vendor/a"
judge "$W" --ignored "$made"
expect "ignored: a repository deep in a folder that was moved in" 'HEAD|.|main' 'HEAD|vendor/a/b/c/y|main' 'HEAD|.claude/stays/z|main' 'IGNORED|vendor/|2' 'IGNORED|vendor/a/b/c/y/its.env' DONE
walked "ignored: a repository deep in a folder that was moved in"
# Whoever shows them has room for some. What is later by itself comes before what is named for
# its folder's sake alone, as an old file is where a pull made another one beside it.
world ignored_order; commit_in "$W" .gitignore $'node_modules/\n*.env\n'; mkdir -p "$W/pkg/api/node_modules" "$W/web/node_modules" "$W/zz"; for f in pkg/api/1.env pkg/api/2.env pkg/api/node_modules/old web/node_modules/old; do printf 'x\n' > "$W/$f"; done
commit_in "$W" zz/tracked; g "$W" push -q origin main; sleep 0.05; printf 'x\n' > "$TMP/made"; made="$(changed_at "$TMP/made")"; sleep 0.05
commit_in "$W" pkg/api/newfile; g "$W" push -q origin main; printf 'x\n' > "$W/web/node_modules/new"; printf 'x\n' > "$W/zz/own.env"
judge "$W" --ignored "$made"
is_order="$(sed -n $'s/^IGNORED\t//p' <<< "$OUT" | tr '\t\n' '= ')"
[[ "$is_order" == 'zz/own.env web/node_modules/=2 pkg/api/1.env pkg/api/2.env pkg/api/node_modules/=1 ' ]] && pass "ignored: the user's own come first" || fail "ignored: the user's own come first: $is_order"
walked "ignored: the user's own come first"
# The moment is a text of digits: as a number, .999999999 is the next second.
world ignored_moment; printf 'x\n' > "$W/x.env"; made="$(changed_at "$W/x.env")"
judge "$W" --ignored "$(( ${made%.*} - 1 )).999999999"
expect "ignored: just before a whole second" 'HEAD|.|main' 'IGNORED|x.env' DONE
walked "ignored: just before a whole second"
judge "$W" --ignored 99999999999
expect "ignored: a moment that is still to come" 'HEAD|.|main' 'WORK|.|unread|the ignored files: *'
walked "ignored: a moment that is still to come"
# Where a disk keeps whole seconds, nobody can say which of two in one second came first.
mkdir "$TMP/whole_time"; for f in stat gnustat; do ! command -v "$f" >/dev/null || printf '#!/usr/bin/env bash\nset -o pipefail; "%s" "$@" | LC_ALL=C sed "s/\\([0-9]\\{10\\}\\)\\.[0-9]*/\\1/g"\n' "$(command -v "$f")" > "$TMP/whole_time/$f"; done; chmod +x "$TMP/whole_time/"*
JUDGE_WALKED="" PATH="$TMP/whole_time:$PATH" judge "$W" --ignored "${made%.*}.999999999"
expect "ignored: in the same second, on a disk that keeps no more" 'HEAD|.|main' 'IGNORED|x.env' DONE
# What one checkout ignores is not said of another whose files cannot be listed.
world ignored_broken; g "$W" worktree add -q --detach .claude/worktrees/x; printf 'x\n' > "$W/its.env"; printf 'x\n' > "$W/.claude/worktrees/x/its.env"; printf 'garbage\n' > "$W/.git/worktrees/x/index"
judge "$W" --ignored 1
expect "ignored: beside a checkout with a broken index" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'IGNORED|its.env' 'IGNORED|.claude/|2' 'WORK|.claude/worktrees/x|unread|the index: *' 'WORK|.claude/worktrees/x|unread|the ignored files: *'
walked "ignored: beside a checkout with a broken index"
# Names that would make up a record, or a folder.
world ignored_names; commit_in "$W" .gitignore $'*.d/\n*.env\n'; g "$W" push -q origin main; mkdir -p "$W/two"$'\n'"lines.d/a"$'\t'"tab" "$W/-n.d" "$W/ .d"; printf 'x\n' > "$W/two"$'\n'"lines.d/a"$'\t'"tab/"$'\n'; printf 'x\n' > "$W/-n.d/1"; printf 'x\n' > "$W/ .d/2"; printf 'x\n' > "$W/-type f.env"; printf 'x\n' > "$W/x"$'\n'"IGNORED.env"; printf 'x\n' > "$W/a\\b * ?.env"; mkdir "$W/[a] \\*.d"; printf 'x\n' > "$W/[a] \\*.d/1"
judge "$W" --ignored 1
expect "ignored: odd names" 'HEAD|.|main' 'IGNORED|two?lines.d/|3' 'IGNORED|-n.d/|2' 'IGNORED| .d/|2' 'IGNORED|-type f.env' 'IGNORED|x?IGNORED.env' 'IGNORED|a\b * ?.env' 'IGNORED|[a] \*.d/|2' DONE
walked "ignored: odd names"
# What cannot be told is not nothing.
mkdir "$TMP/no_time"; printf '#!/bin/sh\nexit 1\n' > "$TMP/no_time/stat"; chmod +x "$TMP/no_time/stat"; cp "$TMP/no_time/stat" "$TMP/no_time/gnustat"
JUDGE_WALKED="" PATH="$TMP/no_time:$PATH" judge "$W" --ignored 1
expect "ignored: with a stat that fails" 'HEAD|.|main' 'WORK|.|unread|the ignored files: *'

# With --singles the unchanged ones as well, for whoever asks which of them the original has lost.
world singles; commit_in "$W" .gitignore $'node_modules/\n*.env\n'; g "$W" push -q origin main; mkdir "$W/node_modules" "$W/conf"; for f in old.env conf/old.env node_modules/old $'two\nlines.env'; do printf 'x\n' > "$W/$f"; done; git clone -q "$W.git" "$W/y.env" 2>/dev/null; printf 'x\n' > "$W/y.env/its.env"
sleep 0.05; printf 'x\n' > "$TMP/made"; made="$(changed_at "$TMP/made")"; sleep 0.05; printf 'x\n' > "$W/new.env"
judge "$W" --ignored "$made" --singles
expect "singles: those that did not change, too" 'HEAD|.|main' 'HEAD|y.env|main' 'IGNORED|new.env' 'SINGLE|old.env' 'SINGLE|conf/old.env' 'SINGLE|two?lines.env' 'SINGLE|y.env/its.env' DONE
walked "singles: those that did not change, too"
judge "$W" --ignored 1 --singles
expect "singles: none twice" 'HEAD|.|main' 'HEAD|y.env|main' 'IGNORED|new.env' 'IGNORED|old.env' 'IGNORED|conf/old.env' 'IGNORED|two?lines.env' 'IGNORED|y.env/its.env' 'IGNORED|node_modules/|2' DONE
walked "singles: none twice"

# ── What git takes for a git directory ───────────────────────────────────────

# Something called HEAD, and either something called commondir, or objects and refs. HEAD can be
# a link, whose text is what git goes by: an older git made it so, a newer one where
# core.preferSymlinkRefs says so.
world head_link; ln -sf refs/heads/main "$W/.git/HEAD"
judge "$W"
expect "git_dir: a HEAD that is a link" 'HEAD|.|main' DONE
g "$W" checkout -q --detach; commit_in "$W" b.txt; rm "$W/.git/HEAD"; ln -s refs/heads/none-yet "$W/.git/HEAD"
judge "$W"
expect "git_dir: one that leads nowhere" 'HEAD|.|none-yet' 'WORK|.|change|3' 'WORK|.|commits|(left behind): 1' DONE
for to in ../a.txt /etc/hosts refs $'refs/heads/main\n'; do
  world "head_link_${to//[!a-z]/_}"; rm "$W/.git/HEAD"; ln -s "$to" "$W/.git/HEAD"
  judge "$W"
  expect "git_dir: a HEAD that is another link (${to//$'\n'/?})" 'WORK|.|unread|".git/HEAD" is a link*' 'WORK|.|link|HEAD'
done
world bare_link; git clone -q --bare "$W.git" "$W/ignored/b.git"; rm "$W/ignored/b.git/HEAD"; ln -s refs/heads/none "$W/ignored/b.git/HEAD"
[[ "$(git -C "$W/ignored/b.git" rev-parse --git-dir 2>/dev/null)" == . ]] || fail "git_dir: the premise, git takes a folder with such a HEAD"
judge "$W"
expect "git_dir: a bare repository whose HEAD leads nowhere" 'HEAD|.|main' 'WORK|ignored/b.git|commits|main: 1' DONE
walked "git_dir: a bare repository whose HEAD leads nowhere"
# One can have its refs and objects in the folder beside it, which has no HEAD and is none to git.
world common_aside; git clone -q --bare "$W.git" "$W/ignored/y"; mkdir "$W/ignored/x"; mv "$W/ignored/y/HEAD" "$W/ignored/x/HEAD"; printf '../y\n' > "$W/ignored/x/commondir"; : > "$W/ignored/x/config.worktree"
[[ "$(git -C "$W/ignored/x" rev-parse --git-dir 2>/dev/null)" == . ]] || fail "git_dir: the premise, git takes a folder with a commondir"
judge "$W"
expect "git_dir: one whose refs are in another folder" 'HEAD|.|main' 'WORK|ignored/x|unread|it keeps its refs in another folder'
walked "git_dir: one whose refs are in another folder"
rm "$W/ignored/x/commondir"; ln -s nowhere "$W/ignored/x/commondir"; judge "$W"
expect "git_dir: also where that is a link" 'HEAD|.|main' 'WORK|ignored/x|unread|"ignored/x/commondir" is a link*'
world store_link; git clone -q --bare "$W.git" "$W/ignored/b.git"; mv "$W/ignored/b.git/objects" "$W/ignored/o"; ln -s ../o "$W/ignored/b.git/objects"
judge "$W"
expect "git_dir: one whose objects are a link" 'HEAD|.|main' 'WORK|ignored/b.git|unread|"ignored/b.git/objects" is a link*'
# That of a linked worktree has a commondir as well, wherever find comes to it first.
world their_worktrees; git clone -q --bare "$W.git" "$W/ignored/b.git"; g "$W/ignored/b.git" update-ref refs/remotes/origin/main main; g "$W/ignored/b.git" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main; g "$W/ignored/b.git" worktree add -q --detach ../w; g "$W" worktree add -q --detach .claude/worktrees/x
g "$W/ignored/b.git" config remote.origin.url git@example.invalid:x.git; judge "$W"
expect "git_dir: linked worktrees, also of a bare repository" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'HEAD|ignored/w|-' DONE
walked "git_dir: linked worktrees, also of a bare repository"
{ tr '\000' '\n' < "$TMP/walk/0.found" | sed '$d' | LC_ALL=C sort -r | tr '\n' '\000'; printf 'END %s\0' "$W"; } > "$TMP/walk/1.found"
judge "$W" --walked "$TMP/walk/1"
expect "git_dir: the same where find comes to theirs first" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'HEAD|ignored/w|-' DONE
# Branches of a remote can have such names, beside its HEAD.
world loose_refs; for f in objects refs; do g "$W" update-ref "refs/remotes/origin/$f" main; done
judge "$W"
expect "git_dir: branches called objects and refs" 'HEAD|.|main' DONE
# Where a disk does not tell letters apart, neither does git there.
world head_small; git clone -q --bare "$W.git" "$W/ignored/b.git"; mv "$W/ignored/b.git/HEAD" "$W/ignored/b.git/was"; mv "$W/ignored/b.git/was" "$W/ignored/b.git/head"
if [[ -e "$W/ignored/b.git/HEAD" ]]; then is_small=('WORK|ignored/b.git|commits|main: 1'); else is_small=(); fi
judge "$W"
expect "git_dir: a head in small letters, by the disk" 'HEAD|.|main' "${is_small[@]}" DONE
walked "git_dir: a head in small letters, by the disk"

# A folder called HEAD is none that git takes, whatever lies beside it.
world head_folder; mkdir -p "$W/ignored/x/HEAD" "$W/ignored/x/objects" "$W/ignored/x/refs" "$W/ignored/y/HEAD"; printf '../x\n' > "$W/ignored/y/commondir"
! git -C "$W/ignored/x" rev-parse --is-bare-repository 2>/dev/null | grep -x true >/dev/null || fail "git_dir: the premise, git takes no folder for a HEAD"
judge "$W"
expect "git_dir: a folder called HEAD" 'HEAD|.|main' DONE
walked "git_dir: a folder called HEAD"
# At the top of a checkout such names are files like any others: git finds its .git first.
named() { mkdir -p "$1/objects" "$1/refs"; for f in HEAD objects/x refs/x; do printf 'x\n' > "$1/$f"; done; ln -s a.txt "$1/config"; g "$1" add HEAD objects refs config; g "$1" commit -qm names; g "$1" push -q origin main; }   # <checkout>
world top_own; named "$W"
judge "$W"
expect "git_dir: the repository's own top with files of such names" 'HEAD|.|main' DONE
walked "git_dir: the repository's own top with files of such names"
world top_submodule; git clone -q --bare "$W.git" "$W.sub.git"; g "$W" -c protocol.file.allow=always submodule --quiet add "$W.sub.git" sub; g "$W/sub" config user.name t; g "$W/sub" config user.email t@example.invalid; named "$W/sub"; g "$W" add sub; g "$W" commit -qm sub; g "$W" push -q origin main
[[ -f "$W/sub/.git" ]] || fail "git_dir: the premise, a submodule's .git is a file"
judge "$W"
expect "git_dir: the top of a submodule" 'HEAD|.|main' 'HEAD|sub|main' DONE
walked "git_dir: the top of a submodule"
# Below it a repository is one, and so is what git takes the top for, where its .git is none.
git clone -q --bare "$W.git" "$W/sub/ignored/deep"; git clone -q --bare "$W.git" "$W/ignored/deep"
judge "$W"
expect "git_dir: repositories in folders below them" 'HEAD|.|main' 'HEAD|sub|main' 'WORK|sub/ignored/deep|commits|main: 2' 'WORK|ignored/deep|commits|main: 2' DONE
walked "git_dir: repositories in folders below them"
world top_none; git clone -q --bare "$W.git" "$W/ignored/b"; mkdir "$W/ignored/b/.git"
[[ "$(git -C "$W/ignored/b" rev-parse --is-bare-repository 2>/dev/null)" == true ]] || fail "git_dir: the premise, git takes the folder where its .git is none"
judge "$W"
expect "git_dir: a bare repository with a .git that is none" 'HEAD|.|main' 'WORK|ignored/b|unread|it has no HEAD' 'WORK|ignored/b|commits|main: 1'
walked "git_dir: a bare repository with a .git that is none"

# ── The lists of the launcher's find ─────────────────────────────────────────

# Through a Mac's mount a walk takes a minute for 6,600 folders, so with them there is none.
world lists; commit_in "$W" .gitignore $'node_modules/\n*.env\n'; g "$W" push -q origin main; mkdir -p "$W/node_modules/a/shut"; git init -q "$W/node_modules/y"; sleep 0.05; printf 'x\n' > "$TMP/made"; made="$(changed_at "$TMP/made")"; sleep 0.05
for f in new.env node_modules/a/shut/1; do printf 'x\n' > "$W/$f"; done; walk "$W" --ignored "$made"
mkdir "$TMP/no_find"; printf '#!/bin/sh\necho ran >> "%s"\nexit 1\n' "$TMP/find_ran" > "$TMP/no_find/find"; chmod +x "$TMP/no_find/find"
chmod 000 "$W/node_modules/a"; LISTS=(--walked "$TMP/walk/0")
PATH="$TMP/no_find:$PATH" judge "$W" --ignored "$made" "${LISTS[@]}"
chmod 755 "$W/node_modules/a"
expect "lists: it goes into no folder that is ignored as a whole" 'HEAD|.|main' 'HEAD|node_modules/y|main' 'IGNORED|new.env' 'IGNORED|node_modules/|2' DONE
[[ ! -e "$TMP/find_ran" ]] && pass "lists: nor does it search" || fail "lists: it ran find all the same"
# A list that is not whole, or not the one asked for, is none.
printf 'FAILED find: ./x: Permission denied\0' > "$TMP/walk/1.found"
cp "$TMP/walk/0.found" "$TMP/walk/2.found"; printf './node_modules\0' > "$TMP/walk/2.later"
cp "$TMP/walk/0.found" "$TMP/walk/3.found"; { tr '\000' '\n' < "$TMP/walk/0.later" | sed '$d' | tr '\n' '\000'; printf 'END 5 %s\0' "$W"; } > "$TMP/walk/3.later"
tr '\000' '\n' < "$TMP/walk/0.found" | sed '$d' | tr '\n' '\000' > "$TMP/walk/4.found"; cp "$TMP/walk/0.later" "$TMP/walk/4.later"
{ tr '\000' '\n' < "$TMP/walk/0.found" | grep -v '^\./\.git$' | tr '\n' '\000'; } > "$TMP/walk/5.found"; cp "$TMP/walk/0.later" "$TMP/walk/5.later"
{ cat "$TMP/walk/0.found"; printf './more/.git\0'; } > "$TMP/walk/6.found"; cp "$TMP/walk/0.later" "$TMP/walk/6.later"
cp "$TMP/walk/0.found" "$TMP/walk/7.found"; { cat "$TMP/walk/0.later"; printf './more\0'; } > "$TMP/walk/7.later"
cp "$TMP/walk/0.found" "$TMP/walk/8.found"
lists_case() {  # <number> <what> <record>…
  judge "$W" --ignored "$made" --walked "$TMP/walk/$1"
  expect "lists: $2" 'HEAD|.|main' "${@:3}"
}
lists_case 1 "find that failed says why" 'WORK|.|unread|not all of it could be searched: find: "./x": Permission denied'
lists_case 2 "what is later, cut short" 'HEAD|node_modules/y|main' 'WORK|.|unread|the ignored files: *' 'WORK|node_modules/y|unread|the ignored files: *'
lists_case 3 "what is later than another moment" 'HEAD|node_modules/y|main' 'WORK|.|unread|the ignored files: *' 'WORK|node_modules/y|unread|the ignored files: *'
lists_case 4 "what was found, cut short" 'WORK|.|unread|not all of it could be searched: *'
lists_case 5 "one of another folder" 'WORK|.|unread|not all of it could be searched: *'
lists_case 6 "what was found, with more after its end" 'WORK|.|unread|not all of it could be searched: *'
lists_case 7 "what is later, with more after its end" 'HEAD|node_modules/y|main' 'WORK|.|unread|the ignored files: *' 'WORK|node_modules/y|unread|the ignored files: *'
lists_case 8 "no list of what is later" 'HEAD|node_modules/y|main' 'WORK|.|unread|the ignored files: *' 'WORK|node_modules/y|unread|the ignored files: *'
{ tr '\000' '\n' < "$TMP/walk/0.found" | sed 's/^END /END x/' | tr '\n' '\000'; } > "$TMP/walk/11.found"; cp "$TMP/walk/0.later" "$TMP/walk/11.later"
lists_case 11 "one of a folder that has another name" 'WORK|.|unread|not all of it could be searched: the list of what is in it is one of another folder'
cp "$TMP/walk/0.found" "$TMP/walk/12.found"; { tr '\000' '\n' < "$TMP/walk/0.later" | sed "s|^END $made |&x|" | tr '\n' '\000'; } > "$TMP/walk/12.later"
lists_case 12 "what is later in another one" 'HEAD|node_modules/y|main' 'WORK|.|unread|the ignored files: *' 'WORK|node_modules/y|unread|the ignored files: *'
lists_case 9 "none at all" 'WORK|.|unread|not all of it could be searched: *'
# What the host says is a pipe counts as one, whatever the mount makes of it.
{ printf './a.txt\0'; cat "$TMP/walk/0.found"; } > "$TMP/walk/10.found"; cp "$TMP/walk/0.later" "$TMP/walk/10.later"
lists_case 10 "a pipe, as the host sees it" 'WORK|.|unread|"a.txt" is a pipe or a device*'
# The user may look into a folder that the container may not, by a second group for one. git
# only warns of it.
if [[ "$(id -u)" != 0 ]]; then
  world lists_shut; mkdir -p "$W/shut" "$W/shut.env"; for f in shut/work shut.env/1; do printf 'x\n' > "$W/$f"; done; walk "$W" --ignored 1; chmod 000 "$W/shut"
  judge "$W" --walked "$TMP/walk/0"
  expect "lists: a folder that the container may not look into" 'HEAD|.|main' 'WORK|.|unread|git status: warning: could not open directory "shut/": Permission denied'
  judge "$W" --ignored 1 --walked "$TMP/walk/0"; chmod 755 "$W/shut"
  expect "lists: the same with the ignored files" 'HEAD|.|main' 'WORK|.|unread|git status: warning: could not open directory "shut/": Permission denied' 'WORK|.|unread|the ignored files: *'
  # Of one that is ignored git says nothing.
  for f in b.git y/.git; do
    world "lists_hidden_${f%%[./]*}"; g "$W" checkout -q --detach; commit_in "$W" b.txt; git clone -q --bare "$W" "$W/ignored/in/$f" 2>/dev/null; g "$W" checkout -q main; g "$W" reflog expire --expire=all --all; walk "$W"; chmod 000 "$W/ignored/in"
    judge "$W" --walked "$TMP/walk/0"; chmod 755 "$W/ignored/in"
    if [[ "$RC" == 1 && "$OUT" == *$'\tunread\t'* ]]; then pass "lists: a repository in an ignored folder that the container may not look into ($f)"; else fail "lists: a repository in an ignored folder that the container may not look into ($f): rc=$RC, $(tr '\t\n' '|~' <<< "$OUT")"; fi
  done
else pass "lists: root may look into every folder"; fi
world lists_renamed; git clone -q --bare "$W.git" "$W/ignored/b.git"; walk "$W"; mv "$W/ignored/b.git" "$W/ignored/c.git"
judge "$W" --walked "$TMP/walk/0"
expect "lists: a repository that got another name meanwhile" 'HEAD|.|main' 'WORK|.|unread|"ignored/b.git/*'


# What Claude Code writes in a container when something is allowed for good.
world allowed; commit_in "$W" .gitignore '*.env'; g "$W" push -q origin main; g "$W" worktree add -q --detach "$W/x.env"; git clone -q "$W.git" "$W/y.env"; printf 'notes\n' > "$W/.git/info/exclude"; printf 'x\n' > "$W/notes"
for f in "" pkg/deep/ x.env/ y.env/; do mkdir -p "$W/$f.claude"; printf '{}\n' > "$W/$f.claude/settings.local.json"; done
judge "$W" --ignored 1
expect "allowed: .claude/settings.local.json is an ignored file, in any folder" 'HEAD|.|main' 'HEAD|x.env|-' 'HEAD|y.env|main' 'IGNORED|notes' 'IGNORED|.claude/settings.local.json' 'IGNORED|pkg/deep/.claude/settings.local.json' \
  'IGNORED|x.env/.claude/settings.local.json' 'IGNORED|y.env/.claude/settings.local.json' DONE
walked "allowed: .claude/settings.local.json is an ignored file, in any folder"
for f in .claude/settings.json .claude/settings.local.json.bak settings.local.json pkg/claude/settings.local.json; do mkdir -p "$(dirname "$W/$f")"; printf '{}\n' > "$W/$f"; done
judge "$W"
expect "allowed: nothing else like it is" 'HEAD|.|main' 'HEAD|x.env|-' 'HEAD|y.env|main' 'WORK|.|untracked|4' DONE
# A folder of that name is none, nor is any rule of the repository's own lost: git passes over
# a byte order mark where the file begins.
world allowed_folder; commit_in "$W" .gitignore '*.env'; g "$W" push -q origin main; mkdir -p "$W/pkg/.claude/settings.local.json"; for f in 1 2 3; do printf 'x\n' > "$W/pkg/.claude/settings.local.json/$f"; done
printf '\357\273\277notes\nmore' > "$W/.git/info/exclude"; printf 'x\n' > "$W/notes"; printf 'x\n' > "$W/more"; mkdir "$W/.claude"; printf '{}\n' > "$W/.claude/settings.local.json"
judge "$W"
expect "allowed: what lies in a folder of that name counts, and no rule is lost" 'HEAD|.|main' 'WORK|.|untracked|3' DONE
# Nor is anything of info/ lost in silence.
world info_lost; printf '*.txt -text\n' > "$W/.git/info/attributes"; mkdir "$TMP/no_ln"; printf '#!/bin/sh\ncase "$*" in */info/*) echo "ln: No space left on device" >&2; exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v ln)" > "$TMP/no_ln/ln"; chmod +x "$TMP/no_ln/ln"
PATH="$TMP/no_ln:$PATH" judge "$W"
expect "allowed: info/ that cannot be had is unread" 'WORK|.|unread|ln: No space left on device'
world allowed_tracked; mkdir "$W/.claude"; printf '{}\n' > "$W/.claude/settings.local.json"; g "$W" add -f .claude/settings.local.json; g "$W" commit -qm allowed; g "$W" push -q origin main; printf 'x\n' > "$W/.claude/settings.local.json"
judge "$W"
expect "allowed: one that is tracked counts" 'HEAD|.|main' 'WORK|.|change|1' DONE

# ── No step for each file ────────────────────────────────────────────────────

# A repository inside, a linked worktree or a submodule is no reason for bash to go
# through the whole index: with 50,000 files that took two seconds. Counted in
# steps of the script, not in time, which depends on the machine.
world many; mkdir "$W/many"; for (( i = 0; i < 4000; i++ )); do : > "$W/many/$i"; done
g "$W" add many; git clone -q "$TMP/world.git" "$W/sub" 2>/dev/null; g "$W" update-index --add --cacheinfo "160000,$(git -C "$W" rev-parse HEAD),sub"
g "$W" commit -qm many; g "$W" push -q origin main; g "$W" worktree add -q --detach .claude/worktrees/x; git init -q "$W/vendor/y"
g "$W" update-index --assume-unchanged many/7; printf 'x\n' > "$W/many/7"
# The trace gets a descriptor of its own: the script reads what its gits say.
traced() { OUT="$(bash -c 'exec 9>"$1"; BASH_XTRACEFD=9; set -x; . "${@:2}"' _ "$TMP/steps" "$SCRIPT" "$W" "$@" 2>"$TMP/err")"; RC=$?; steps="$(grep -c '^+' "$TMP/steps")"; }
traced
expect "many: one edit among 4000 files" 'HEAD|.|main' 'WORK|.|change|1' 'HEAD|.claude/worktrees/x|-' 'HEAD|sub|main' 'HEAD|vendor/y|main' DONE
(( steps > 100 && steps < 4000 )) && pass "many: the script takes no step for each file ($steps in all)" || fail "many: $steps steps for 4000 files"
# All of them with another change time than in the index, as after a cp -Rp.
g "$W" worktree remove --force .claude/worktrees/x; cp -Rp "$W" "$TMP/many_touched"; W="$TMP/many_touched"; traced
expect "many: the same, each file with another change time" 'HEAD|.|main' 'WORK|.|change|1' 'HEAD|sub|main' 'HEAD|vendor/y|main' DONE
(( steps > 100 && steps < 3000 )) && pass "many: nor for each file it has compared ($steps in all)" || fail "many: $steps steps for 3000 files to be compared"
# Nor for each of those whose filter does not run there, or because of one odd name.
world many_filtered; printf '*.bin filter=crypt\n' > "$W/.gitattributes"; for (( i = 0; i < 3000; i++ )); do : > "$W/$i.bin"; done; printf 'x\n' > "$W/two"$'\n'"lines"; g "$W" add .; g "$W" commit -qm many; g "$W" push -q origin main
cp -Rp "$W" "$TMP/many_filtered2"; W="$TMP/many_filtered2"; traced
expect "many: 3000 files with a filter that does not run, all touched" 'HEAD|.|main' 'WORK|.|unread|"0.bin" was touched*'
(( steps > 100 && steps < 3000 )) && pass "many: nor for each of them ($steps in all)" || fail "many: $steps steps for 3000 files with a filter"
# Nor for each ignored file.
world many_ignored; mkdir "$W/ignored" "$W/logs"; for (( i = 0; i < 3000; i++ )); do : > "$W/ignored/$i"; : > "$W/logs/$i.env"; done; traced --ignored 1
[[ "$RC" == 0 && "$(grep -c $'^IGNORED\tlogs/[0-9]*\\.env$' <<< "$OUT")" == 3000 && "$OUT" == *$'\nIGNORED\tignored/\t3001\n'* ]] && (( steps < 3000 )) && pass "many: nor for each ignored file ($steps in all)" || fail "many: 6000 ignored files, $steps steps, rc=$RC, $(grep -c IGNORED <<< "$OUT") records"
# A name with a newline or its stand-in, \001, in it is found all the same.
world many_odd; for f in $'a\nb' $'c\001d' $'e\001f\ng'; do printf 'x\n' > "$W/$f"; g "$W" add -- "$f"; done
g "$W" commit -qm odd; g "$W" push -q origin main; for f in $'a\nb' $'c\001d' $'e\001f\ng'; do g "$W" update-index --assume-unchanged -- "$f"; printf 'y\n' >> "$W/$f"; done
judge "$W"
expect "many: marked files with odd names" 'HEAD|.|main' 'WORK|.|change|3' DONE

# ── What cannot be read ──────────────────────────────────────────────────────

judge_fifo() {  # <what> <the FIFO's path> [<record>…]
  OUT="$(p_timeout "$SOON" "$SCRIPT" "$W" 2>"$TMP/err")"; RC=$?
  expect "fifo: $1, within $SOON s" "${@:3}" 'WORK|.|unread|*'
  # Lets a git go that waits in open, where the code under test regressed.
  ( exec 3<>"$2" ) 2>/dev/null
}
world fifo; mkdir -p "$W/ignored"; mkfifo "$W/ignored/pipe"
judge_fifo "one in an ignored folder" "$W/ignored/pipe" 'HEAD|.|main'
JUDGED=("$W"); walked "fifo: one in an ignored folder"
world fifo_index; mv "$W/.git/index" "$W/.git/index.was"; mkfifo "$W/.git/index"
judge_fifo "one as .git/index" "$W/.git/index"
world fifo_link; mv "$W/.git/index" "$W/.git/index.was"; mkfifo "$TMP/pipe"; ln -s "$TMP/pipe" "$W/.git/index"
judge_fifo "a link to one" "$TMP/pipe" 'WORK|.|link|index'

mkdir -p "$TMP/no_git/sub"
judge "$TMP/no_git"
expect "no_git: a folder with no .git" 'WORK|.|unread|it has no .git directory'
world no_git_dir; mv "$W/.git" "$W.moved"; printf 'gitdir: %s\n' "$W.moved" > "$W/.git"
judge "$W"
expect "no_git: one whose .git is a file that names another place" 'WORK|.|unread|it has no .git directory'

world common_elsewhere; printf '../../clean/.git\n' > "$W/.git/commondir"
judge "$W"
expect "no_git: one whose .git keeps its refs elsewhere" 'WORK|.|unread|it keeps its refs in another folder'

world broken_head; printf 'garbage\n' > "$W/.git/HEAD"
judge "$W"
expect "broken_head: HEAD holds garbage" 'WORK|.|unread|*'

world broken_index; printf 'garbage\n' > "$W/.git/index"
judge "$W"
expect "broken_index: the index holds garbage" 'HEAD|.|main' 'WORK|.|unread|the index: *'
judge "$W" --ignored 1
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

# ── After a launch ───────────────────────────────────────────────────────────

# A launch leaves files of its own in every git directory it protects, among them a
# commondir, which git itself writes in a linked worktree's directory alone.
# launched <repository>: one launch with it as the working directory, by the launcher
# itself, with the docker of tests/lib-git-internals-ro.sh, which does nothing.
launched() {
  ( # The helper image runs this as root, which no launch is for.
    [[ "$(id -u)" != 0 ]] || export SANDBOX_UID=1000 SANDBOX_GID=1000
    exec bash -c 'source "$1"; launch "$2"; [[ "$LAUNCH_RC" == 0 ]] || { cat "$ERR"; exit 1; }' _ \
      "$REPO_DIR/tests/lib-git-internals-ro.sh" "$1" ) >"$TMP/launch.out" 2>&1 && return 0
  printf 'SCAFFOLD-FAILED: a launch in %s: %s\n' "$1" "$(tail -5 "$TMP/launch.out" | tr '\n' ' ')"; exit 1
}
# A checkout of each kind, all of them pushed: the repository, a linked worktree, a
# repository inside, a submodule; and one that has no checkout. (Not in vendor/, which
# the launcher's search leaves out.)
world launch; g "$W" submodule add -q "$TMP/world.git" lib; g "$W" commit -qm lib; g "$W" push -q origin main
g "$W" worktree add -q --detach .claude/worktrees/x; git clone -q "$TMP/launch.git" "$W/ignored/y" 2>/dev/null; git init -q --bare "$W/ignored/b.git"
all_free=('HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'HEAD|ignored/y|main' 'HEAD|lib|main' DONE)
judge "$W"
expect "launch: the premise, nothing is unfinished before one" "${all_free[@]}"
launched "$W"
for d in .git .git/modules/lib ignored/y/.git ignored/b.git; do
  [[ "$(cat "$W/$d/commondir" 2>/dev/null)" == ./ && -e "$W/$d/config.worktree" ]] || fail "launch: the premise, $d has what a launch leaves"
done
[[ -e "$W/.git/worktrees/x/config.worktree" ]] || fail "launch: the premise, the linked worktree's directory has what a launch leaves"
judge "$W"
expect "launch: what one leaves in the git directories is nothing unfinished" "${all_free[@]}"
launched "$W"
judge "$W" --first
expect "launch: nor is it after the next one" "${all_free[@]}"
printf 'x\n' >> "$W/a.txt"; commit_in "$W/.claude/worktrees/x" b.txt; commit_in "$W/ignored/y" b.txt; commit_in "$W/lib" b.txt
judge "$W"
expect "launch: work done after it is seen in each of them" 'HEAD|.|main' 'WORK|.|change|2' \
  'HEAD|.claude/worktrees/x|-' 'WORK|.claude/worktrees/x|commits|(detached): 1' 'HEAD|lib|main' 'WORK|lib|commits|main: 1' \
  'HEAD|ignored/y|main' 'WORK|ignored/y|commits|main: 1' DONE
# Only what a launch writes counts as none, whatever else would lead to the same place.
world launch_other; git init -q "$W/vendor/y"
for text in '' '.' '../.git' 'HEAD/..' "$W/.git" './\n./' './\0/../../clean/.git' './\n\0'; do
  printf '%b' "$text" > "$W/.git/commondir"
  judge "$W"
  expect "launch: a commondir that holds '${text/"$W"/<dir>}' is not one of a launch's" 'WORK|.|unread|it keeps its refs in another folder' 'HEAD|vendor/y|main'
done
rm -f "${W:?}/.git/commondir"; printf '../../../.git\n' > "$W/vendor/y/.git/commondir"
judge "$W"
expect "launch: nor one in a repository inside that names the one around it" 'HEAD|.|main' 'WORK|vendor/y/.git|unread|it keeps its refs in another folder' \
  'WORK|vendor/y|unread|*'
printf './\n' > "$TMP/dot"; rm -f "${W:?}/vendor/y/.git/commondir"; ln -s "$TMP/dot" "$W/.git/commondir"
judge "$W"
expect "launch: nor a link to such a file" 'WORK|.|unread|".git/commondir" is a link*' 'WORK|.|link|commondir'
rm -f "${W:?}/.git/commondir"; mkfifo "$W/.git/commondir"
judge_fifo "one as .git/commondir" "$W/.git/commondir"

# ── Edits that keep a file's size and date ───────────────────────────────────

# git goes by what its index keeps of a file, and keeps times by the second.
aged() { local f; for f in "$@"; do touch -t 202001010000 "$W/$f"; done; g "$W" update-index --refresh; sleep 1.1; }     # <file>…: known to git since a second
world kept_date; aged a.txt; printf 'A.txt\n' > "$W/a.txt"; touch -t 202001010000 "$W/a.txt"
[[ -z "$(git -C "$W" -c core.checkStat=minimal status --porcelain)" ]] || fail "kept_date: the premise, by size and date nothing changed"
judge "$W"
expect "kept_date: an edit that kept both" 'HEAD|.|main' 'WORK|.|change|1' DONE
printf 'a.txt\n' > "$W/a.txt"; touch -t 202001010000 "$W/a.txt"
judge "$W"
expect "kept_date: one that was taken back" 'HEAD|.|main' DONE
names=($'a\nb' $'c\001d' ' -e' '"ü'); for f in "${names[@]}"; do printf 'x\n' > "$W/$f"; g "$W" add -- "$f"; done; g "$W" commit -qm odd; g "$W" push -q origin main
cp -Rp "$W" "$TMP/kept_date_odd"; W="$TMP/kept_date_odd"; judge "$W"
expect "kept_date: files with odd names that were touched, not changed" 'HEAD|.|main' DONE
aged "${names[@]}"; for f in "${names[@]}"; do printf 'y\n' > "$W/$f"; touch -t 202001010000 "$W/$f"; done
judge "$W"
expect "kept_date: in files with odd names" 'HEAD|.|main' 'WORK|.|change|4' DONE
world kept_date_wt; g "$W" worktree add -q --detach .claude/worktrees/x; W="$W/.claude/worktrees/x" aged a.txt; printf 'A.txt\n' > "$W/.claude/worktrees/x/new"
touch -t 202001010000 "$W/.claude/worktrees/x/new"; mv "$W/.claude/worktrees/x/new" "$W/.claude/worktrees/x/a.txt"
judge "$W"
expect "kept_date: another file in its place, in a linked worktree" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'WORK|.claude/worktrees/x|change|1' DONE

edit_kept() { printf 'A.txt\n' > "$W/a.txt"; touch -t 202001010000 "$W/a.txt"; }
for f in assume-unchanged skip-worktree; do
  world "kept_date_$f"; aged a.txt; g "$W" update-index "--$f" a.txt; edit_kept
  judge "$W"
  expect "kept_date: in a file marked $f" 'HEAD|.|main' 'WORK|.|change|1' DONE
done
world kept_date_split; g "$W" config core.splitIndex true; g "$W" update-index --split-index; aged a.txt; ls "$W/.git"/sharedindex.* >/dev/null 2>&1 || fail "kept_date: the premise, an index in two parts"
judge "$W"
expect "kept_date: an index in two parts, nothing changed" 'HEAD|.|main' DONE
edit_kept; judge "$W"
expect "kept_date: with an index in two parts" 'HEAD|.|main' 'WORK|.|change|1' DONE
two_sides kept_date_conflict; commit_in "$W" b.txt; g "$W" push -q origin main; aged b.txt; g_stops "$W" merge feat/x; printf 'B.txt\n' > "$W/b.txt"; touch -t 202001010000 "$W/b.txt"
judge "$W"
expect "kept_date: beside a file in conflict" 'HEAD|.|main' 'WORK|.|operation|merge' 'WORK|.|change|2' 'WORK|.|branch|feat/x' DONE
# ctimes <index> <change time> [<path>]: writes that time into an index of git's version 2,
# for one file or for all.
ctimes() {
  WANTED="${3:-}" TIME="$2" perl -MDigest::SHA=sha1 -0777 -i -pe '$_ = substr($_, 0, -20); my ($n, $at) = (unpack("N", substr($_, 8, 4)), 12); my @t = split /\./, $ENV{TIME};
    for my $i (1 .. $n) {
      my $len = unpack("n", substr($_, $at + 60, 2)) & 0xfff;
      substr($_, $at, 8) = pack("NN", @t) if $ENV{WANTED} eq "" || $ENV{WANTED} eq substr($_, $at + 62, $len);
      $at += (62 + $len + 8) & ~7;
    } $_ .= sha1($_)' "$1"
}
if perl -MDigest::SHA -e 1 2>/dev/null; then
  # Of two such edits the index has the change time of the one: git shall read the other alone.
  # It would find both if it read every file, and that takes minutes through a Mac's mount.
  world kept_date_exact; commit_in "$W" b.txt; g "$W" push -q origin main; aged a.txt b.txt; edit_kept; printf 'B.txt\n' > "$W/b.txt"; touch -t 202001010000 "$W/b.txt"
  judge "$W"
  expect "kept_date: two of them" 'HEAD|.|main' 'WORK|.|change|2' DONE
  at="$({ gnustat -c %.9Z "$W/b.txt" || stat -c %.9Z "$W/b.txt" || stat -f %Fc "$W/b.txt"; } 2>/dev/null)"; ctimes "$W/.git/index" "$at" b.txt
  judge "$W"
  expect "kept_date: a file is read where its change time is not the one in the index, and no other is" 'HEAD|.|main' 'WORK|.|change|1' DONE
  ctimes "$W/.git/index" "${at%.*}.0" b.txt
  judge "$W"
  expect "kept_date: a fraction of zero is none, as where whole seconds are kept" 'HEAD|.|main' 'WORK|.|change|1' DONE
  # In the same second is another time as well.
  ctimes "$W/.git/index" "${at%.*}.$(( 10#${at#*.} % 999999998 + 1 ))" b.txt
  judge "$W"
  expect "kept_date: nor is the second enough" 'HEAD|.|main' 'WORK|.|change|2' DONE
  # Some tools write an index without change times: each file is read then.
  world kept_date_none; aged a.txt; ctimes "$W/.git/index" 0.0
  [[ "$(git -C "$W" ls-files --debug a.txt | grep ctime)" == '  ctime: 0:0' ]] || fail "kept_date: the premise, an index without change times"
  judge "$W"
  expect "kept_date: an index without change times, nothing changed" 'HEAD|.|main' DONE
  edit_kept; judge "$W"
  expect "kept_date: with an index without change times" 'HEAD|.|main' 'WORK|.|change|1' DONE
else pass "kept_date: skipped, no perl to write change times into an index"; fi
# Where nothing says when the files changed, all of them are read.
world kept_date_no_stat; aged a.txt; edit_kept; mkdir "$TMP/no_stat"; printf '#!/bin/sh\nexit 1\n' > "$TMP/no_stat/stat"; chmod +x "$TMP/no_stat/stat"; cp "$TMP/no_stat/stat" "$TMP/no_stat/gnustat"
PATH="$TMP/no_stat:$PATH" judge "$W"
expect "kept_date: with a stat that fails" 'HEAD|.|main' 'WORK|.|change|1' DONE
# And where git prints something else than it does today, nothing is said to be unchanged.
world kept_date_format; mkdir "$TMP/other_git"; printf '#!/bin/sh\ncase " $* " in *" --debug "*) "%s" "$@" | sed s/ctime/changed/ ;; *) exec "%s" "$@" ;; esac\n' "$(command -v git)" "$(command -v git)" > "$TMP/other_git/git"; chmod +x "$TMP/other_git/git"
PATH="$TMP/other_git:$PATH" judge "$W"
expect "kept_date: with a git that lists its index in another way" 'HEAD|.|main' 'WORK|.|unread|the index: git ls-files --debug*'

# ── Filters that cannot run, and names ───────────────────────────────────────

# With git-lfs the index entry holds the pointer, and the size and time of the real file.
# Whoever judges has no client to turn one into the other, but the pointer has a checksum.
# filtered_world <name> <filter>: with x.bin, stored as what is in $TMP/pointer.
filtered_world() {
  world "$1"; printf 'large\ncontent\n' > "$W/x.bin"
  printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%s\nsize 14\n' 0b089617807c54b07397ffb6fd76a43d135216ba765964049c1b258c12016e61 > "$TMP/pointer"
  git config --file "$TMP/lfs.conf" "filter.$2.clean" "cat '$TMP/pointer'"
  printf '*.bin filter=%s -text\n' "$2" > "$W/.gitattributes"; touch -t 202001010000 "$W/x.bin"
  g "$W" -c include.path="$TMP/lfs.conf" add .gitattributes x.bin
  g "$W" -c include.path="$TMP/lfs.conf" commit -qm lfs
  g "$W" push -q origin main
  [[ "$(git -C "$W" cat-file blob :x.bin)" == "$(cat "$TMP/pointer")" ]] || { printf 'SCAFFOLD-FAILED: no pointer in the index\n'; exit 1; }
  sleep 1.1
}
filtered_world lfs lfs
judge "$W"
expect "lfs_without_client: a file whose index entry fits is no change" 'HEAD|.|main' DONE
# On the other side of a mount: another inode, another ctime, the size and the
# time to the second as they were.
cp -Rp "$W" "$TMP/lfs_mounted"; W="$TMP/lfs_mounted"
judge "$W"
expect "lfs_without_client: the same through a mount" 'HEAD|.|main' DONE
printf 'LARGE\ncontent\n' > "$W/x.bin"; touch -t 202001010000 "$W/x.bin"
judge "$W"
expect "lfs_without_client: an edit that kept its size and date is a change" 'HEAD|.|main' 'WORK|.|change|1' DONE
printf 'other\n' >> "$W/x.bin"
judge "$W"
expect "lfs_without_client: an edited one is a change" 'HEAD|.|main' 'WORK|.|change|1' DONE
# git-crypt's files, say, have nothing to compare.
filtered_world other_filter crypt; aged a.txt
judge "$W"
expect "other_filter: a file whose index entry fits is no change" 'HEAD|.|main' DONE
printf 'LARGE\ncontent\n' > "$W/x.bin"; touch -t 202001010000 "$W/x.bin"
judge "$W"
expect "other_filter: one that was touched, nobody knows how" 'HEAD|.|main' 'WORK|.|unread|"x.bin" was touched*'
printf 'other\n' >> "$W/x.bin"
judge "$W"
expect "other_filter: one with another size is a change" 'HEAD|.|main' 'WORK|.|change|1' DONE
filtered_world other_filter_two crypt; cp "$W/x.bin" "$W/y.bin"; touch -t 202001010000 "$W/y.bin"; g "$W" -c include.path="$TMP/lfs.conf" -c filter.crypt.clean="cat '$TMP/pointer'" add y.bin; g "$W" commit -qm two; g "$W" push -q origin main; cp -Rp "$W" "$TMP/other_filter_two2"; W="$TMP/other_filter_two2"; printf 'x\n' >> "$W/x.bin"
judge "$W"
expect "other_filter: one that changed, and another that was touched" 'HEAD|.|main' 'WORK|.|unread|"y.bin" was touched*' 'WORK|.|change|1'
# Of two checkouts the one where that is so.
filtered_world other_filter_wt crypt; g "$W" worktree add -q --detach .claude/worktrees/x; sleep 1.1; g "$W/.claude/worktrees/x" -c "filter.crypt.clean=cat '$TMP/pointer'" status
printf 'LARGE\ncontent\n' > "$W/x.bin"; touch -t 202001010000 "$W/x.bin"
judge "$W"
expect "other_filter: one checkout of two" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'WORK|.|unread|"x.bin" was touched*'
# A name with a newline in it goes the same way, and a link has no filter.
world other_filter_odd; printf '*.bin filter=crypt\n' > "$W/.gitattributes"; g "$W" config filter.crypt.clean "cat '$TMP/pointer'"; printf 'x\n' > "$W/two"$'\n'"lines.bin"; ln -s a.txt "$W/link.bin"; ln -s a.txt "$W/two"$'\n'"links.bin"; touch -t 202001010000 "$W/two"$'\n'"lines.bin"
g "$W" add .; g "$W" commit -qm odd; g "$W" push -q origin main; g "$W" config --remove-section filter.crypt
judge "$W"
expect "other_filter: a name with a newline, not touched" 'HEAD|.|main' DONE
cp -Rp "$W" "$TMP/other_filter_odd2"; W="$TMP/other_filter_odd2"; judge "$W"
expect "other_filter: the same, touched" 'HEAD|.|main' 'WORK|.|unread|"two?lines.bin" was touched*'
# Nor is one whose name is of spaces alone.
filtered_world other_filter_spaces crypt; for f in '  ' ' x '; do cp "$W/x.bin" "$W/$f"; touch -t 202001010000 "$W/$f"; done; printf '[[:space:]][[:space:]] filter=crypt\n?x? filter=crypt\n' >> "$W/.gitattributes"; g "$W" -c filter.crypt.clean="cat '$TMP/pointer'" add .; g "$W" commit -qm spaces; g "$W" push -q origin main; aged a.txt
printf 'LARGE\ncontent\n' > "$W/  "; touch -t 202001010000 "$W/  "
judge "$W"
expect "other_filter: a name of spaces alone" 'HEAD|.|main' 'WORK|.|unread|"??" was touched*'
world other_filter_link; printf '*.bin filter=crypt\n' > "$W/.gitattributes"; ln -s a.txt "$W/link.bin"; ln -s a.txt "$W/two"$'\n'"links.bin"; g "$W" add .; g "$W" commit -qm link; g "$W" push -q origin main
cp -Rp "$W" "$TMP/other_filter_link2"; W="$TMP/other_filter_link2"; judge "$W"
expect "other_filter: links that were touched" 'HEAD|.|main' DONE
# What git lfs pull did not get is a pointer in the checkout as well.
filtered_world lfs_pointer lfs; cp "$TMP/pointer" "$W/x.bin"; g "$W" -c include.path="$TMP/lfs.conf" add x.bin; cp -Rp "$W" "$TMP/lfs_pointer2"; W="$TMP/lfs_pointer2"
judge "$W"
expect "lfs_without_client: a file that is its pointer, through a mount" 'HEAD|.|main' DONE

# A newline or a tab in a name would split a record, or make one up.
world odd_names; two="$W/vendor/two"$'\n'"lines"$'\n'; odd="feat/ü 'x'"; odd="${odd// /-}"
g "$W" checkout -qb "$odd"
printf 'x\n' > "$W/a"$'\n'"WORK.env"; printf 'x\n' > "$W/b"$'\t'"c.env"
git init -q "$two"; commit_in "$two" b.txt
judge "$W" --ignored 1
expect "odd_names: one line per record" "HEAD|.|$odd" "WORK|.|branch|$odd" 'IGNORED|a?WORK.env' 'IGNORED|b?c.env' 'IGNORED|vendor/|1' \
  'HEAD|vendor/two?lines?|main' 'WORK|vendor/two?lines?|commits|main: 1' DONE
walked "odd_names: one line per record"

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

# What git's file system monitor said is unchanged is asked again.
world monitored; printf '#!/bin/sh\nprintf "token\\0"\n' > "$TMP/monitor.sh"; chmod +x "$TMP/monitor.sh"
g "$W" config core.fsmonitorHookVersion 2; g "$W" config core.fsmonitor "$TMP/monitor.sh"; g "$W" update-index --fsmonitor; g "$W" status; g "$W" status
printf 'x\n' >> "$W/a.txt"; [[ -z "$(git -C "$W" status --porcelain)" ]] || fail "monitored: the premise, git itself does not see the edit"
judge "$W"
expect "monitored: an edit that git's file system monitor missed" 'HEAD|.|main' 'WORK|.|change|1' DONE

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
printf 'new.txt\n' > "$TMP/repo.ignore"; g "$W" config core.excludesFile "$TMP/repo.ignore"
g "$W" config status.showUntrackedFiles no; g "$W" config core.worktree "$TMP/clean"; g "$W" config core.bare true
judge "$W"
expect "config_hides: the repository's own settings do not hide a file" 'HEAD|.|main' 'WORK|.|untracked|1' 'WORK|.|unread|core.worktree *'
g "$W" config --unset core.worktree
judge "$W"
expect "config_hides: the same without core.worktree" 'HEAD|.|main' 'WORK|.|untracked|1' DONE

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
expect "broken_remote: a damaged remote-tracking ref, so nothing says what was pushed" 'HEAD|.|main' 'WORK|.|unread|"main": *'
# A local branch with such a name is not one.
mv "$W/.git/refs/remotes/origin/x" "$TMP/ref.was"; mkdir -p "$W/.git/refs/heads/refs/remotes/origin"; mv "$TMP/ref.was" "$W/.git/refs/heads/refs/remotes/origin/x"
judge "$W"
expect "broken_remote: a damaged branch that is named like one" 'HEAD|.|main' 'WORK|.|unread|its refs: *'
rm -rf "${W:?}/.git/refs/heads/refs"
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
expect "lost_parent: a branch whose commits cannot be counted" 'HEAD|.|main' 'WORK|.|branch|feat/x' 'WORK|.|unread|"feat/x": *'
world lost_parent_tag; lost_parent; g "$W" tag v1 "$LONE"
judge "$W"
expect "lost_parent: a tag whose commits cannot be counted" 'HEAD|.|main' 'WORK|.|unread|"refs/tags/v1" and other refs: *'
world lost_parent_left; lost_parent
judge "$W"
expect "lost_parent: a detached HEAD that was left" 'HEAD|.|main' 'WORK|.|unread|(left behind): *'
world lost_parent_here; lost_parent; g "$W" checkout -q --detach "$LONE"
judge "$W"
expect "lost_parent: a detached HEAD" 'HEAD|.|-' 'WORK|.|unread|(detached): *'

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
  world reftable_inside; git init -q --ref-format=reftable "$W/vendor/y"
  judge "$W"
  expect "reftable: a repository nothing was put into" 'HEAD|.|main' 'HEAD|vendor/y|main' DONE
  W="$TMP/reftable"; g "$W" checkout -q --detach origin/main; commit_in "$W" c.txt; g "$W" checkout -q main; g "$W" branch -M main
  judge "$W"
  expect "reftable: a commit left behind there" 'HEAD|.|main' 'WORK|.|commits|main: 1' 'WORK|.|branch|feat/y' 'WORK|.|commits|(left behind): 1' DONE
  g "$W" switch -q --orphan bare
  judge "$W"
  expect "reftable: a log that git does not give there" 'HEAD|.|bare' 'WORK|.|commits|main: 1' 'WORK|.|branch|feat/y' 'WORK|.|unread|the log of its HEAD: *'
  # No local branch: a clone of a tag. Then no ref at all, and HEAD on a branch
  # without a commit.
  world reftable_tag; g "$W" tag v1; g "$W" push -q origin v1
  git clone -q --ref-format=reftable --depth 1 --branch v1 "file://$W.git" "$W/vendor/y" 2>/dev/null
  commit_in "$W/vendor/y" b.txt; g "$W/vendor/y" checkout -q v1
  [[ -d "$W/vendor/y/.git/reftable" && -z "$(git -C "$W/vendor/y" branch --format='%(refname)' | grep '^refs/heads/')" ]] \
    || fail "reftable: the premise, no local branch there"
  judge "$W"
  expect "reftable: a commit left behind where no local branch is" 'HEAD|.|main' 'HEAD|vendor/y|-' \
    'WORK|vendor/y|commits|(left behind): 1' DONE
  world reftable_bare; git init -q --ref-format=reftable "$W/vendor/y"; commit_in "$W/vendor/y" a.txt; g "$W/vendor/y" checkout -q --detach
  commit_in "$W/vendor/y" b.txt; g "$W/vendor/y" branch -D main; g "$W/vendor/y" switch -q --orphan bare
  [[ -z "$(git -C "$W/vendor/y" for-each-ref)" ]] || fail "reftable: the premise, no ref at all"
  judge "$W"
  expect "reftable: one left behind where no ref is at all" 'HEAD|.|main' 'HEAD|vendor/y|bare' 'WORK|vendor/y|unread|the log of its HEAD: *'
else
  pass "reftable: skipped, this git does not know the format"
fi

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

world wt_commondir; g "$W" worktree add -q --detach .claude/worktrees/x; git clone -q "$TMP/world.git" "$W/vendor/y" 2>/dev/null
printf '%s\n' "$(p_realdir "$W")/vendor/y/.git" > "$W/.git/worktrees/x/commondir"
judge "$W"
expect "wt_commondir: a worktree whose git directory says that it is another repository's" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'HEAD|vendor/y|main' 'WORK|.|unread|the linked worktree "x": *'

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

# .GIT is .git to git where the file system does not tell letters apart.
world nested_letters; git init -q "$W/vendor/y"; commit_in "$W/vendor/y" b.txt; mv "$W/vendor/y/.git" "$W/vendor/y/x"; mv "$W/vendor/y/x" "$W/vendor/y/.GIT"
judge "$W"
if [[ -e "$W/vendor/y/.git" ]]; then where=vendor/y; set -- 'HEAD|vendor/y|main'; else where=vendor/y/.GIT; set --; fi
expect "nested_letters: a repository whose .git is written .GIT" 'HEAD|.|main' "$@" "WORK|$where|commits|main: 1" DONE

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
expect "bare: a bare repository in an ignored folder, which is no remote" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' \
  'WORK|vendor/b.git|commits|lone: 2' DONE

world files_elsewhere; git clone -q "$TMP/files_elsewhere.git" "$W/vendor/y" 2>/dev/null; mv "$W/vendor/y/.git" "$W/vendor/gd"
g "$W" --git-dir="$W/vendor/gd" config core.worktree ../y; printf 'x\n' >> "$W/vendor/y/a.txt"
judge "$W"
expect "files_elsewhere: a git directory whose files no .git ties to it" 'HEAD|.|main' 'WORK|vendor/gd|unread|core.worktree *'
rm -f "${W:?}/vendor/y/a.txt" "${W:?}/vendor/y/.gitignore"
judge "$W"
expect "files_elsewhere: the same with none there, as a removed submodule leaves it" 'HEAD|.|main' DONE

world files_other; git clone -q "$TMP/files_other.git" "$W/vendor/y"; mkdir "$W/vendor/real"; cp -p "$W/vendor/y/a.txt" "$W/vendor/y/.gitignore" "$W/vendor/real/"
g "$W/vendor/y" config core.worktree "$W/vendor/real"; printf 'x\n' >> "$W/vendor/real/a.txt"
judge "$W"
expect "files_other: a clone whose edits go to another folder" 'HEAD|.|main' 'HEAD|vendor/y|main' 'WORK|vendor/y|unread|core.worktree *'
g "$W/vendor/y" config --unset core.worktree; g "$W/vendor/y" config extensions.worktreeConfig true; g "$W/vendor/y" config --worktree core.worktree "$W/vendor/real"
judge "$W"
expect "files_other: the same in config.worktree" 'HEAD|.|main' 'HEAD|vendor/y|main' 'WORK|vendor/y|unread|core.worktree *'
g "$W/vendor/y" config --worktree core.worktree "../../y"
judge "$W"
expect "files_other: core.worktree that leads to the checkout itself" 'HEAD|.|main' 'HEAD|vendor/y|main' DONE

world files_other_wt; g "$W" config extensions.worktreeConfig true; mkdir -p "$W/ignored"
g "$W" worktree add -q --detach .claude/worktrees/a; g "$W" worktree add -q --detach .claude/worktrees/b
g "$W/.claude/worktrees/a" config --worktree core.worktree "$W/ignored"
judge "$W"
expect "files_other: one linked worktree of two whose edits go elsewhere" 'HEAD|.|main' 'HEAD|.claude/worktrees/a|-' 'HEAD|.claude/worktrees/b|-' \
  'WORK|.claude/worktrees/a|unread|core.worktree *'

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

# --made-with: a launch puts its settings over those of the git directories that the copy was made
# with, by their names. git goes into a submodule by itself, so each has to be the one on the list.
made_world() {   # <name>: W with the submodule lib, and the list of a copy that was made so
  world "$1"; g "$W" submodule add -q "$TMP/lib.git" lib; g "$W" commit -qm lib; g "$W" push -q origin main
  printf '%s\n' config hooks modules/lib/config modules/lib/hooks > "$TMP/made-with"
}
lead_to() { printf 'gitdir: %s\n' "$1" > "$W/lib/.git"; }                  # <path>
as_made() { judge "$W" --made-with "$TMP/made-with"; }
made_world made_as; as_made; expect "made_with: all as it was made" 'HEAD|.|main' 'HEAD|lib|main' DONE
judge "$W" --made-with "$TMP/made-with" --first; expect "made_with: the same with --first" 'HEAD|.|main' 'HEAD|lib|main' DONE
g "$W/lib" worktree add -q --detach "$W/lib-too"; printf 'lib-too\n' >> "$W/.git/info/exclude"; as_made
expect "made_with: a linked worktree of the submodule is one of its own" 'HEAD|.|main' 'HEAD|lib|main' 'HEAD|lib-too|*' DONE
g "$W" submodule deinit -f lib; as_made; expect "made_with: one that is not checked out any more, its git directory still there" 'HEAD|.|main' 'HEAD|lib-too|-' DONE
made_world made_moved; mv "$W/.git/modules/lib" "$W/.git/modules/other"; lead_to ../.git/modules/other
judge "$W"; expect "made_with: the premise: nothing is odd to one that has no list" 'HEAD|.|main' 'HEAD|lib|main' DONE
as_made; expect "made_with: its git directory under another name" 'HEAD|.|main' 'HEAD|lib|main' \
  'WORK|.|unread|".git/modules/lib" is not where it was when the copy was made' 'WORK|.|unread|".git/modules/other" is a git directory that the copy was not made with' \
  'WORK|lib|unread|its .git does not lead to a git directory that the copy was made with'
made_world made_link; mv "$W/.git/modules/lib" "$W/.git/kept"; ln -s ../kept "$W/.git/modules/lib"; as_made
[[ "$RC" == 1 && "$OUT" == *'".git/modules/lib" is not where it was when the copy was made'* ]] && pass "made_with: a link in its place" || fail "made_with: a link in its place: $RC $OUT"
made_world made_beside; cp -Rp "$W/.git/modules/lib" "$W/.git/modules/lib2"; lead_to ../.git/modules/lib2; as_made
[[ "$RC" == 1 && "$OUT" == *'".git/modules/lib2" is a git directory that the copy was not made with'* && "$OUT" == *$'WORK\tlib\tunread\tits .git does not lead'* ]] \
  && pass "made_with: another one beside it" || fail "made_with: another one beside it: $RC $OUT"
made_world made_inside; mkdir -p "$W/kept"; cp -Rp "$W/.git/modules/lib" "$W/kept/g"; printf 'kept\n' >> "$W/.git/info/exclude"; lead_to ../kept/g; as_made
[[ "$RC" == 1 && "$OUT" == *$'WORK\tlib\tunread\tits .git does not lead'* ]] && pass "made_with: one in a folder that git ignores" || fail "made_with: one in a folder that git ignores: $RC $OUT"
made_world made_folder; rm "$W/lib/.git"; cp -Rp "$W/.git/modules/lib" "$W/lib/.git"; git -C / config --file "$W/lib/.git/config" --unset core.worktree; as_made
[[ "$RC" == 1 && "$OUT" == *$'WORK\tlib\tunread\tits .git does not lead'* ]] && pass "made_with: a folder .git in the submodule" || fail "made_with: a folder .git in the submodule: $RC $OUT"
made_world made_new; git init -q --bare "$W/.git/modules/new"; as_made
[[ "$RC" == 1 && "$OUT" == *'".git/modules/new" is a git directory that the copy was not made with'* && "$OUT" != *'modules/lib"'* ]] && pass "made_with: one that nothing leads to, which a fetch takes by its name" || fail "made_with: one that nothing leads to, which a fetch takes by its name: $RC $OUT"
# The .git of a submodule is read as git reads it, or not at all: git ends at the first NUL.
held() {   # <what> <words that are in the answer>
  as_made; if [[ "$RC" == 1 && "$OUT" == *"$2"* ]]; then pass "made_with: $1"; else fail "made_with: $1: $RC $OUT"; fi
}
made_world made_nul; printf 'gitdir: ../.git/modul\0es/lib\n' > "$W/lib/.git"; cp -Rp "$W/.git/modules/lib" "$W/.git/modul"; held "a .git with a NUL in it" $'WORK\tlib\tunread\tits .git does not lead'
made_world made_words; printf 'gitdir: ../.git/modules/lib\nmore\n' > "$W/lib/.git"; held "one with a second line" $'WORK\tlib\tunread\tits .git does not lead'
# One that git takes by the name of a submodule can be anywhere in .git, also below what is no git directory.
for at in kept modules/lib/logs/x modules/lib/refs/x logs/x refs/heads/x worktrees/x/modules/lib; do
  made_world "made_at_${at//\//_}"; mkdir -p "$(dirname "$W/.git/$at")"; git init -q --bare "$W/.git/$at"; held "one more in .git/$at" "\".git/$at\" is a git directory that the copy was not made with"
done
made_world made_common; g "$W" worktree add -q --detach "$W/too"; printf 'too\n' >> "$W/.git/info/exclude"; as_made
expect "made_with: a linked worktree of the repository" 'HEAD|.|main' 'HEAD|lib|main' 'HEAD|too|-' DONE
for how in '../../../lib/.git' $'../..\nx'; do printf '%s\n' "$how" > "$W/.git/worktrees/too/commondir"; held "one whose commondir is not git's own (${how//$'\n'/ })" '".git/worktrees/too" is a git directory that the copy was not made with'; done
printf '../..\0x\n' > "$W/.git/worktrees/too/commondir"; held "one whose commondir has a NUL in it" '".git/worktrees/too" is a git directory that the copy was not made with'
made_world made_named; g "$W" branch objects; g "$W" push -q origin objects; g "$W" branch -D objects; g "$W" fetch -q; g "$W" remote set-head origin main; rm -f "$W/.git/refs/remotes/origin/objects"; as_made
[[ "$OUT" != *'not made with'* ]] && pass "made_with: the HEAD of origin is none" || fail "made_with: the HEAD of origin is none: $OUT"
made_world made_linked; git init -q --bare "$TMP/far.git"; ln -s "$TMP/far.git" "$W/.git/modules/far"; held "a link to one, which holds the set as every link does" $'WORK\t.\tlink\tmodules/far'
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: made_with: a folder that nobody may look into (running as root)\n'
else made_world made_closed; mkdir "$W/.git/modules/shut"; chmod 0 "$W/.git/modules/shut"; held "a folder that nobody may look into" "$([[ -n "${JUDGE_WALKED:-}" ]] && echo "not all of it could be searched" || echo "which git directories are in .git could not be looked at")"; chmod 700 "$W/.git/modules/shut"; fi
made_world made_none; judge "$W" --made-with "$TMP/no-list"
[[ "$RC" == 1 && "$OUT" == *'which git directories the copy was made with is not on record'* ]] && pass "made_with: without the list nobody can say" || fail "made_with: without the list nobody can say: $RC $OUT"
# With the lists of a walk it goes by those, since each folder costs time through a Mac's mount.
made_world made_walked; walk "$W"; git init -q --bare "$W/.git/modules/new"; judge "$W" --made-with "$TMP/made-with" --walked "$TMP/walk/0"
expect "made_with: what came after the walk is in no list" 'HEAD|.|main' 'HEAD|lib|main' DONE
walk "$W"; judge "$W" --made-with "$TMP/made-with" --walked "$TMP/walk/0" --first
expect "made_with: by the list, and with --first before all else" 'WORK|.|unread|".git/modules/new" is a git directory that the copy was not made with'
for at in modules/lib worktrees/x/modules/lib objects/x; do
  made_world "walked_${at//\//_}"; [[ -d "$W/.git/$at" ]] || { mkdir -p "$(dirname "$W/.git/$at")"; git init -q --bare "$W/.git/$at"; }
  as_made; own="$OUT"; walk "$W"; judge "$W" --made-with "$TMP/made-with" --walked "$TMP/walk/0"; is_same="$([[ "$OUT" == "$own" ]] && echo yes)"
  [[ "$is_same" == yes ]] && pass "made_with: the list tells the same as a search ($at)" || fail "made_with: the list tells the same as a search ($at): $own / $OUT"
done
# Where the disk does not tell letters apart, git finds a HEAD that is called head.
made_world made_letters; git init -q --bare "$W/.git/modules/new"; mv "$W/.git/modules/new/HEAD" "$W/.git/modules/new/head"; walk "$W"; judge "$W" --made-with "$TMP/made-with" --walked "$TMP/walk/0"
if [[ -e "$W/.git/modules/new/HEAD" ]]; then [[ "$OUT" == *'".git/modules/new" is a git directory that the copy was not made with'* ]]; else [[ "$RC" == 0 ]]; fi \
  && pass "made_with: a HEAD in other letters is one where git takes it for one" || fail "made_with: a HEAD in other letters is one where git takes it for one: $RC $OUT"

# A submodule that moved is compared with the commit on record, however it was put
# there, and counts once.
world gitlink; git clone -q "$TMP/world.git" "$W/inner"; git -C "$W" -c advice.addEmbeddedRepo=false add inner; g "$W" commit -qm inner; g "$W" push -q origin main
judge "$W"
expect "gitlink: a clone that was added, with no .gitmodules, untouched" 'HEAD|.|main' 'HEAD|inner|main' DONE
git clone -q "$TMP/world.git" "$TMP/inner2"; commit_in "$TMP/inner2" b.txt; g "$TMP/inner2" push -q origin main:refs/heads/more
g "$W/inner" fetch -q origin; g "$W/inner" checkout -q --detach origin/more
judge "$W"
expect "gitlink: one that moved" 'HEAD|.|main' 'WORK|.|change|1' 'HEAD|inner|-' DONE
g "$W" update-index --assume-unchanged inner
judge "$W"
expect "gitlink: one that moved and is marked assume-unchanged" 'HEAD|.|main' 'WORK|.|change|1' 'HEAD|inner|-' DONE
g "$W" update-index --no-assume-unchanged inner; g "$W" add inner
judge "$W"
expect "gitlink: one that moved and was staged" 'HEAD|.|main' 'WORK|.|change|1' 'HEAD|inner|-' DONE
g "$W/inner" checkout -q --detach main; printf 'x\n' >> "$W/a.txt"
judge "$W"
expect "gitlink: one staged and moved again counts once" 'HEAD|.|main' 'WORK|.|change|2' 'HEAD|inner|-' DONE

# ── Submodules that are not checked out ──────────────────────────────────────

# A clone has an empty folder for each, and so has every linked worktree. What is
# put there git status passes over in silence.
git clone -q "$TMP/module.git" "$TMP/hollow" 2>/dev/null; W="$TMP/hollow"
[[ -d "$W/lib" && ! -e "$W/lib/.git" ]] || fail "hollow: the premise, lib/ is an empty folder"
g "$W" worktree add -q --detach .claude/worktrees/x
judge "$W"
expect "hollow: one with nothing in its folder" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' DONE
mkdir -p "$W/lib/deep"; printf 'x\n' > "$W/lib/deep/new.txt"; printf 'x\n' > "$W/lib/[a]*"; printf 'x\n' > "$W/lib/its.env"
printf 'x\n' > "$W/.claude/worktrees/x/lib/new.txt"
g "$W" update-index --add --cacheinfo "160000,$(git -C "$W" rev-parse HEAD),:odd"; g "$W" commit -qm odd; g "$W" push -q origin main
mkdir "$W/:odd"; printf 'x\n' > "$W/:odd/1"
judge "$W" --ignored 1
expect "hollow: files in its folder" 'HEAD|.|main' 'WORK|.|untracked|3' 'IGNORED|lib/its.env' 'IGNORED|.claude/|2' \
  'HEAD|.claude/worktrees/x|-' 'WORK|.claude/worktrees/x|untracked|1' DONE
walked "hollow: files in its folder"
git init -q "$W/lib/repo.env"; mkdir "$W/lib/cache.env"; for f in 1 2; do printf 'x\n' > "$W/lib/cache.env/$f"; done; judge "$W" --ignored 1
expect "hollow: an ignored folder there, and a repository, which is none" 'HEAD|.|main' 'WORK|.|untracked|3' 'IGNORED|lib/its.env' 'IGNORED|.claude/|2' 'IGNORED|lib/cache.env/|3' 'HEAD|lib/repo.env|main' \
  'HEAD|.claude/worktrees/x|-' 'WORK|.claude/worktrees/x|untracked|1' DONE
walked "hollow: an ignored folder there, and a repository, which is none"

n_log=0
# ── Commits only the log of HEAD has ─────────────────────────────────────────

world left; lone_commit
judge "$W"
expect "left: a commit made on a detached HEAD, which a checkout left" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
[[ "$OUT" == *"(left behind) ${LONE:0:12}: 1"* ]] && pass "left: its id" || fail "left: its id: $OUT"
g "$W" branch keep "$LONE"
judge "$W"
expect "left: one that a branch has since" 'HEAD|.|main' 'WORK|.|branch|keep' 'WORK|.|commits|keep: 1' DONE

two_sides left_others; g "$W" checkout -q --detach; g "$W" cherry-pick -X theirs feat/x; g "$W" revert --no-edit HEAD
commit_in "$W" b.txt; git -C "$W" format-patch -1 --stdout > "$TMP/b.patch"; g "$W" reset -q --hard HEAD~1; g "$W" am "$TMP/b.patch"
g "$W" checkout -q main
judge "$W"
expect "left: what cherry-pick, revert and am made" 'HEAD|.|main' 'WORK|.|branch|feat/x' 'WORK|.|commits|(left behind): 3' DONE

world left_given_up; g "$W" checkout -q --detach; commit_in "$W" b.txt; g "$W" commit -q --amend -m again; commit_in "$W" c.txt
g "$W" reset -q --hard main; g "$W" checkout -q main
judge "$W"
expect "left: commits a reset gave up on purpose are none" 'HEAD|.|main' DONE
g "$W" checkout -q --detach; commit_in "$W" b.txt; g "$W" switch -qc feat/x; commit_in "$W" c.txt; g "$W" checkout -q main; g "$W" branch -D feat/x
judge "$W"
expect "left: nor those of a branch that was removed on purpose" 'HEAD|.|main' DONE

# HEAD went to a branch that has no commit yet, which the log does not say.
world left_symbolic; g "$W" checkout -q --detach; commit_in "$W" b.txt; g "$W" symbolic-ref HEAD refs/heads/main; g "$W" reset -q --hard
judge "$W"
expect "left: by a move that gave no reason" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE

world left_orphan; g "$W" checkout -q --detach; commit_in "$W" b.txt; g "$W" switch -q --orphan bare
judge "$W"
expect "left: for an orphan branch" 'HEAD|.|bare' 'WORK|.|commits|(left behind): 1' DONE
commit_in "$W" c.txt; g "$W" checkout -q main; g "$W" branch -D bare
judge "$W"
expect "left: the same with a first commit there, given up since" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE

# git gc drops the lines of a log that are older than 90 days.
world left_cut; g "$W" checkout -q --detach; commit_in "$W" b.txt; g "$W" checkout -q main; g "$W" checkout -q --detach 'HEAD@{1}'
sed '1,3d' "$W/.git/logs/HEAD" > "$TMP/log.cut"; cp "$TMP/log.cut" "$W/.git/logs/HEAD"
judge "$W"
expect "left: a detached HEAD whose log has lost its beginning" 'HEAD|.|-' 'WORK|.|commits|(detached): 1' DONE
g "$W" checkout -q main
judge "$W"
expect "left: the same after a checkout" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
sed '1d' "$W/.git/logs/HEAD" > "$TMP/log.cut"; cp "$TMP/log.cut" "$W/.git/logs/HEAD"
judge "$W"
expect "left: a commit from before the log's beginning, visited since" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE

# What an agent can write has an end: a line, and the whole.
world log_line; lone_commit; { cat "$W/.git/logs/HEAD"; head -c 3000000 /dev/zero | tr '\0' 0; } > "$TMP/log.long"; cp "$TMP/log.long" "$W/.git/logs/HEAD"
judge "$W"
expect "log: one endless line" 'HEAD|.|main' 'WORK|.|unread|.git/logs/HEAD, line 5, is longer than 64 KB'
world log_long_reason; g "$W" checkout -q --detach; printf 'x\n' > "$W/b.txt"; g "$W" add b.txt; head -c 60000 /dev/zero | tr '\0' x > "$TMP/subject"; g "$W" commit -qF "$TMP/subject"; g "$W" checkout -q main
judge "$W"
expect "log: a commit whose first line is very long" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
world log_large; lone_commit; { cat "$W/.git/logs/HEAD"; head -c 16777217 /dev/zero; } > "$TMP/log.long"; cp "$TMP/log.long" "$W/.git/logs/HEAD"
judge "$W"
expect "log: one that is too large" 'HEAD|.|main' 'WORK|.|unread|.git/logs/HEAD is larger than 16 MB, and not read'
world exclude_large; { printf 'notes\n'; yes '# x' | head -c 1000000; } > "$W/.git/info/exclude"; printf 'x\n' > "$W/notes"
judge "$W"
expect "log: an info/exclude of a size that can be" 'HEAD|.|main' DONE
yes '# x' | head -c 100000 >> "$W/.git/info/exclude"
judge "$W"
expect "log: one that is too large as well" 'WORK|.|unread|".git/info/exclude" is larger than*'

# What awk should never say of a log leaves it unread.
world log_awk; mkdir "$TMP/odd_awk"; printf '#!/usr/bin/env bash\n[[ -z "${MOST:-}" ]] || printf "%%s\\n" "$SAYS"\nexec %q "$@"\n' "$(type -P awk)" > "$TMP/odd_awk/awk"; chmod +x "$TMP/odd_awk/awk"
for SAYS in 'made x' 'made' 'left ../x' 'odd 1' ''; do export SAYS; PATH="$TMP/odd_awk:$PATH" judge "$W"; expect "log: an awk that says '$SAYS'" 'HEAD|.|main' 'WORK|.|unread|the log of its HEAD: *'; done

# Lines of the log that name no commit. A branch that is renamed, also to the name it has
# (GitHub tells everybody to run git branch -M main), leaves zeros.
world renamed_same; g "$W" branch -M main; g "$W" checkout -qb feat/x; commit_in "$W" b.txt
grep -Eq '^[0-9a-f]{40} 0{40} ' "$W/.git/logs/HEAD" || fail "renamed: the premise, zeros as a new id"
judge "$W"
expect "renamed: a branch to its own name, then work" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' 'WORK|.|commits|feat/x: 1' DONE
g "$W" push -q origin feat/x; g "$W" checkout -q main; g "$W" branch -D feat/x; g "$W" branch -m other; g "$W" branch -m main
judge "$W"
expect "renamed: there and back, with nothing left" 'HEAD|.|main' DONE
lone_commit; g "$W" branch -M main; g "$W" branch -M main
judge "$W"
expect "renamed: after a commit that was left behind" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
world renamed_long
if git init -q --object-format=sha256 "$W/vendor/y" 2>/dev/null; then
  commit_in "$W/vendor/y" b.txt; g "$W/vendor/y" branch -M main; g "$W/vendor/y" checkout -q --detach; commit_in "$W/vendor/y" c.txt; g "$W/vendor/y" checkout -q main; g "$W/vendor/y" branch -M main
  judge "$W"
  expect "renamed: where ids are longer" 'HEAD|.|main' 'HEAD|vendor/y|main' 'WORK|vendor/y|commits|main: 1' 'WORK|vendor/y|commits|(left behind): 1' DONE
fi
# Looked at under a name of its own, which was changed: no commit is made by that.
world renamed_theirs; clone_other() { git clone -q "$W.git" "$W.other" 2>/dev/null; commit_in "$W.other" theirs.txt; g "$W.other" push -q origin HEAD:refs/pull/1/head; }
clone_other; g "$W" fetch -q origin refs/pull/1/head:x; g "$W" checkout -q x; g "$W" branch -m y; g "$W" checkout -q --detach; g "$W" branch -D y; g "$W" checkout -q main
judge "$W"
expect "renamed: a branch with somebody else's commit" 'HEAD|.|main' DONE
# The branch HEAD is on, removed under it: zeros are the end of the log.
for f in "" "gone"; do
  world "removed_head$f"; commit_in "$W" b.txt; g "$W" update-ref ${f:+-m "$f"} -d HEAD
  judge "$W"
  expect "removed_head: a commit made on it, all its files staged${f:+, with a reason}" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' 'WORK|.|change|3' DONE
done

# git gc drops the lines of commits that no branch has after 30 days. What is left of one
# is its id in a younger line, as the one that HEAD came from; also at the log's beginning.
days_ago() { printf '%s +0000' "$(( $(date +%s) - $1 * 86400 ))"; }
for f in 90 35; do
  world "expired_$f"; g "$W" checkout -q --detach; GIT_COMMITTER_DATE="$(days_ago 40)" commit_in "$W" b.txt; g "$W" checkout -q main
  sed -E "1,2s/> [0-9]+ /> $(( $(date +%s) - 41 * 86400 )) /" "$W/.git/logs/HEAD" > "$TMP/log.aged"; cp "$TMP/log.aged" "$W/.git/logs/HEAD"
  g "$W" reflog expire "--expire=$f.days" --expire-unreachable=30.days HEAD
  ! grep -q 'commit: add b' "$W/.git/logs/HEAD" && grep -q 'checkout: moving from .* to main' "$W/.git/logs/HEAD" || fail "expired: the premise, the line of the commit is gone, the checkout's is there: $(cut -d '>' -f 2 "$W/.git/logs/HEAD" | tr '\n\t' '| ')"
  judge "$W"
  expect "expired: a commit whose line in the log has gone, older than $f days as well" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
done
expire() { g "$W" reflog expire --expire=90.days --expire-unreachable=30.days HEAD; }
if git init -q --ref-format=reftable "$TMP/reftable-probe2" 2>/dev/null; then
  git clone -q --ref-format=reftable "$TMP/world.git" "$TMP/expired_reftable" 2>/dev/null; W="$TMP/expired_reftable"
  GIT_COMMITTER_DATE="$(days_ago 40)" g "$W" checkout -q --detach; GIT_COMMITTER_DATE="$(days_ago 40)" commit_in "$W" b.txt; GIT_COMMITTER_DATE="$(days_ago 20)" g "$W" checkout -q main; expire
  [[ "$(git -C "$W" log -g --format=%gs HEAD)" != *'commit: add b'* ]] || fail "expired: the premise, the line of the commit is gone from the reftable"
  judge "$W"
  expect "expired: such a commit in the reftable format" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
else pass "expired: skipped for the reftable format, which this git does not know"; fi
# A branch whose commits were amended, that was merged and removed on purpose since. The
# lines of the amended ones are gone, and what stands before and after such a gap is work
# that the branch had.
AGE=40
amended() { local i; for i in "$@"; do GIT_COMMITTER_DATE="$(days_ago $AGE)" commit_in "$W" "a$i"; GIT_COMMITTER_DATE="$(days_ago $AGE)" commit_in "$W" "b$i"; GIT_COMMITTER_DATE="$(days_ago $AGE)" g "$W" commit -q --amend -m "b$i again"; done; }
merged() {  # squashed into main, and feat/x removed there and here
  g "$W" push -q origin feat/x; g "$W" checkout -q main; g "$W" merge -q --squash feat/x; g "$W" commit -qm squashed; g "$W" push -q origin main :feat/x; g "$W" fetch -q --prune; g "$W" branch -D feat/x
  ! grep -q amend "$W/.git/logs/HEAD" && grep -q 'commit: add a1' "$W/.git/logs/HEAD" || fail "merged: the premise, lines between others are gone"
  judge "$W"
}
world merged_one; g "$W" checkout -qb feat/x; amended 1; expire; merged
expect "merged: a branch with an amended commit" 'HEAD|.|main' DONE
world merged_two; g "$W" checkout -qb feat/x; amended 1 2; expire; merged
expect "merged: one with two of them" 'HEAD|.|main' DONE
world merged_main; amended 1; expire; g "$W" branch feat/x; g "$W" reset -q --hard origin/main; g "$W" checkout -q feat/x; merged
expect "merged: one that was begun on main" 'HEAD|.|main' DONE
world merged_renamed; g "$W" checkout -qb y; g "$W" branch -m feat/x; amended 1; expire; merged
expect "merged: one that was renamed" 'HEAD|.|main' DONE
world merged_renamed_later; g "$W" checkout -qb y; amended 1; expire; g "$W" branch -m feat/x; merged
expect "merged: one that was renamed after that" 'HEAD|.|main' DONE
# A repository can have its log expire sooner. A gap after a line that git gc would not have
# reached is no proof, and the set is free once that line is 30 days old.
world merged_soon; g "$W" checkout -qb feat/x; AGE=20 amended 1; g "$W" reflog expire --expire=90.days --expire-unreachable=10.days HEAD; merged
expect "merged: a gap that came too soon for git gc" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
# Where no checkout says it, nobody can tell a branch from a detached HEAD.
world gap_unsaid; amended 1; expire; g "$W" reset -q --hard origin/main
judge "$W"
expect "merged: with no checkout in the log, so that nobody can tell" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
# The name a checkout went to can be a tag's, and HEAD is detached then.
world left_tag; g "$W" tag v1; g "$W" push -q origin v1; g "$W" checkout -q v1; GIT_COMMITTER_DATE="$(days_ago 40)" commit_in "$W" b.txt; printf 'ref: refs/heads/main\n' > "$W/.git/HEAD"; g "$W" reset -q --hard; g "$W" checkout -qb y; g "$W" checkout -q main; g "$W" branch -D y
judge "$W"
expect "left: a commit on top of a tag, by a move that git did not make" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
# Nor is an id, where the next checkout says one, the name of a branch.
world left_written_id; g "$W" worktree add -q --detach .claude/worktrees/x; X="$W/.claude/worktrees/x"; GIT_COMMITTER_DATE="$(days_ago 40)" commit_in "$X" b.txt; git -C "$W" rev-parse main > "$W/.git/worktrees/x/HEAD"; g "$X" reset -q --hard; commit_in "$W" c.txt; g "$W" push -q origin main; g "$X" checkout -q --detach main
judge "$W"
expect "left: a commit in a linked worktree, and HEAD written to another id" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'WORK|.claude/worktrees/x|commits|(left behind): 1' DONE
# So it can be the branch's own, where --detach was said, and a new worktree logs no name.
world left_detach; g "$W" checkout -q --detach main; commit_in "$W" b.txt; printf 'ref: refs/heads/main\n' > "$W/.git/HEAD"; g "$W" reset -q --hard; g "$W" checkout -qb y; g "$W" checkout -q main; g "$W" branch -D y
judge "$W"
expect "left: a commit after checkout --detach main, by such a move" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
world left_wt_written; g "$W" worktree add -q --detach .claude/worktrees/x; X="$W/.claude/worktrees/x"; commit_in "$X" b.txt; g "$W" branch w; printf 'ref: refs/heads/w\n' > "$W/.git/worktrees/x/HEAD"; g "$X" reset -q --hard; g "$X" checkout -q --detach main; g "$W" branch -D w
judge "$W"
expect "left: in a linked worktree, by such a move" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'WORK|.claude/worktrees/x|commits|(left behind): 1' DONE
# The commit itself has gone: nobody can save that, but maybe the one it was made on.
drop() { mv "$W/.git/objects/${1:0:2}/${1:2}" "$TMP/dropped"; }
world thrown_away; lone_commit; drop "$LONE"
judge "$W"
expect "thrown_away: a commit that is not there any more" 'HEAD|.|main' DONE
world thrown_away_top; g "$W" checkout -q --detach; commit_in "$W" b.txt; commit_in "$W" c.txt; drop "$(git -C "$W" rev-parse HEAD)"; printf 'ref: refs/heads/main\n' > "$W/.git/HEAD"; g "$W" reset -q --hard
judge "$W"
expect "thrown_away: the last of two" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
world damaged; lone_commit; drop "$LONE"; : > "$W/.git/objects/${LONE:0:2}/${LONE:2}"
judge "$W"
expect "thrown_away: one that is there and damaged" 'HEAD|.|main' 'WORK|.|unread|*'

# An agent can write the log. Its old ids are subscripts in the script, where bash runs what
# stands in $( ) once it expands one a second time; and ^<id> would tell git to leave out
# what that commit has.
for f in '$(touch${IFS}'"$TMP/ran_log)" 'x[$(touch${IFS}'"$TMP/ran_log)]" '`touch${IFS}'"$TMP/ran_log\`"; do
  world "log_runs$(( ++n_log ))"; lone_commit; h="$(git -C "$W" rev-parse main)"; printf '%s %s t <t@example.invalid> 1700000000 +0000\tcommit: x\n' "$f" "$h" >> "$W/.git/logs/HEAD"
  judge "$W"
  expect "log: an old id that is a command" 'HEAD|.|main' 'WORK|.|unread|.git/logs/HEAD, line 5, is none of git*' 'WORK|.|commits|(left behind): 1'
done
[[ ! -e "$TMP/ran_log" ]] && pass "log: which did not run" || fail "log: a command in the log of HEAD ran"
for f in '^LONE' '--all' 'main'; do
  world "log_hides$(( ++n_log ))"; lone_commit; h="$(git -C "$W" rev-parse main)"; printf '%s %s t <t@example.invalid> 1700000000 +0000\n' "${f/LONE/$LONE}" "$h" >> "$W/.git/logs/HEAD"
  judge "$W"
  expect "log: '$f' as an old id hides no commit" 'HEAD|.|main' 'WORK|.|unread|.git/logs/HEAD, line 5, is none of git*' 'WORK|.|commits|(left behind): 1'
done

# A pull request's head is on the remote, under no name a clone fetches.
world pull; git clone -q "$TMP/pull.git" "$TMP/pull.other" 2>/dev/null; commit_in "$TMP/pull.other" theirs.txt; commit_in "$TMP/pull.other" more.txt
g "$TMP/pull.other" push -q origin HEAD:refs/pull/1/head
g "$W" fetch -q origin refs/pull/1/head; g "$W" checkout -q --detach FETCH_HEAD
judge "$W"
expect "pull: a detached HEAD at somebody else's commits" 'HEAD|.|-' DONE
commit_in "$W" mine.txt
judge "$W"
expect "pull: with one of our own on top" 'HEAD|.|-' 'WORK|.|commits|(detached): 1' DONE
g "$W" checkout -q main
judge "$W"
expect "pull: the same after a checkout" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
[[ "$OUT" == *"(left behind) $(git -C "$W" rev-parse --short=12 'HEAD@{1}'): 1"* ]] && pass "left: the id of ours, not of theirs under it" || fail "left: the id of ours: $OUT"
world pull_wt; g "$W" remote set-url origin "$TMP/pull.git"; g "$W" fetch -q origin refs/pull/1/head
g "$W" worktree add -q --detach .claude/worktrees/x FETCH_HEAD
judge "$W"
expect "pull: a new worktree at them" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' DONE
world pull_only; git clone -q "$TMP/pull.git" "$W/vendor/y" 2>/dev/null; g "$W/vendor/y" fetch -q origin refs/pull/1/head
g "$W/vendor/y" checkout -q --detach FETCH_HEAD; g "$W/vendor/y" merge -q --ff-only FETCH_HEAD; g "$W/vendor/y" checkout -q main
judge "$W"
expect "pull: looked at and left" 'HEAD|.|main' 'HEAD|vendor/y|main' DONE
g "$W/vendor/y" checkout -q --detach FETCH_HEAD; mv "$W/vendor/y/.git/logs" "$TMP/logs.was"
judge "$W"
expect "pull: with no log to tell whose they are, they count" 'HEAD|.|main' 'HEAD|vendor/y|-' 'WORK|vendor/y|commits|(detached): 2' DONE

world left_wt; g "$W" worktree add -q --detach .claude/worktrees/x; commit_in "$W/.claude/worktrees/x" b.txt
g "$W/.claude/worktrees/x" checkout -q --detach main
judge "$W"
expect "left: in a linked worktree" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'WORK|.claude/worktrees/x|commits|(left behind): 1' DONE
rm -rf "${W:?}/.claude/worktrees/x"
judge "$W"
expect "left: in one whose folder is gone" 'HEAD|.|main' 'WORK|.claude/worktrees/x|commits|(left behind): 1' DONE

# ── What a remote has ────────────────────────────────────────────────────────

g "$TMP/pull.other" tag v9; g "$TMP/pull.other" push -q origin v9
world shallow; git clone -q --depth 1 --branch v9 "file://$TMP/pull.git" "$W/vendor/y" 2>/dev/null; mv "$W/vendor/y/.git/logs" "$TMP/logs.was2"
judge "$W"
expect "shallow: a clone of a tag, as deep as that" 'HEAD|.|main' 'HEAD|vendor/y|-' DONE
commit_in "$W/vendor/y" b.txt
judge "$W"
expect "shallow: with a commit on top" 'HEAD|.|main' 'HEAD|vendor/y|-' 'WORK|vendor/y|commits|(detached): 1' DONE

world known; lone_commit; g "$W" tag v1 "$LONE"; g "$W" update-ref refs/ai-containers/known/tags/v1 "$LONE"
judge "$W"
expect "known: a tag the copy was made with" 'HEAD|.|main' DONE
b="$(printf 'key\n' | git -C "$W" hash-object -w --stdin)"; g "$W" tag key "$b"; g "$W" update-ref refs/ai-containers/known/tags/key "$b"
judge "$W"
expect "known: one on a file, not on a commit" 'HEAD|.|main' DONE
g "$W" checkout -q --detach v1; commit_in "$W" b.txt; g "$W" tag v2; g "$W" checkout -q main
judge "$W"
expect "known: and one made since" 'HEAD|.|main' 'WORK|.|commits|refs/tags/v2: 1' DONE

# A folder in a container is gone with it, and what was pushed there as well.
world near; commit_in "$W" b.txt; git init -q --bare "$TMP/near.other"; g "$W" remote add near "$TMP/near.other"; g "$W" push -q near main
judge "$W"
expect "near: a commit pushed to a remote that is a folder" 'HEAD|.|main' 'WORK|.|commits|main: 1' DONE
g "$W" remote set-url near "file://$TMP/near.other"
judge "$W"
expect "near: the same by file://" 'HEAD|.|main' 'WORK|.|commits|main: 1' DONE
g "$W" remote set-url near git@example.invalid:x/y.git
judge "$W"
expect "near: a remote on another machine" 'HEAD|.|main' 'WORK|.|ahead|main: 1' DONE
g "$W" config remote.near.pushurl "$TMP/near.other"
judge "$W"
expect "near: one that pushes to a folder" 'HEAD|.|main' 'WORK|.|commits|main: 1' DONE

# What is pushed, but to another branch than the default one: nothing would be lost, and whoever
# works there next would start on it.
# What a branch brings to .ai-containers runs on the host once it is merged there, so it is named.
world launcher; mkdir -p "$W/.ai-containers/d"; commit_in "$W" .ai-containers/runme.sh; commit_in "$W" .ai-containers/old.sh; g "$W" push -q origin main
g "$W" checkout -qb feat/x; commit_in "$W" b.txt; g "$W" push -q origin feat/x; judge "$W"
expect "launcher: a branch that leaves it alone" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' DONE
g "$W" checkout -q main; commit_in "$W" .ai-containers/theirs.sh; g "$W" push -q origin main; g "$W" checkout -q feat/x; g "$W" merge -q -m merged main; g "$W" push -q origin feat/x; judge "$W"
expect "launcher: nor does what comes from main count" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' DONE
echo mine > "$W/.ai-containers/runme.sh"; g "$W" commit -qam mine; g "$W" push -q origin feat/x; judge "$W"
expect "launcher: a branch that changes a file, pushed or not" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' 'LAUNCHER|.|feat/x: runme.sh' DONE
g "$W" worktree add -q -b feat/z "$W/.claude/worktrees/z"; judge "$W"
expect "launcher: also beside a linked worktree, and of its branch" 'HEAD|.|feat/x' 'HEAD|.claude/worktrees/z|feat/z' 'WORK|.|branch|feat/x' 'WORK|.claude/worktrees/z|branch|feat/z' 'LAUNCHER|.|feat/x: runme.sh' 'LAUNCHER|.|feat/z: runme.sh' DONE
g "$W" worktree remove "$W/.claude/worktrees/z"; g "$W" branch -qD feat/z
judge "$W" --first; expect "launcher: not for a launch that only asks whether the set is free" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x'
g "$W" mv .ai-containers/old.sh .ai-containers/new.sh; g "$W" rm -q .ai-containers/theirs.sh; commit_in "$W" .ai-containers/d/$'a\nb;$(x)'; g "$W" push -q origin feat/x
g "$W" config diff.external "touch '$TMP/ran_diff'"; judge "$W"
expect "launcher: more than three, a file that was moved by both names, and one with an odd name" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' 'LAUNCHER|.|feat/x: d/a?b???x?, new.sh, old.sh and 2 more' DONE
[[ ! -e "$TMP/ran_diff" ]] && pass "launcher: and no program of the repository's is started" || fail "launcher: a program that shows differences ran"
# The default branch by the name that it has in the copy, and one that nobody took a branch from.
world launcher_trunk; mkdir "$W/.ai-containers"; commit_in "$W" .ai-containers/a.sh; g "$W" push -q origin main:trunk; g "$W" fetch -q origin; g "$W" remote set-head origin trunk; g "$W" checkout -qb trunk --track origin/trunk; g "$W" branch -qD main
g "$W" checkout -qb feat/y; echo x > "$W/.ai-containers/a.sh"; g "$W" commit -qam x; g "$W" push -q origin feat/y; judge "$W"
expect "launcher: by the default branch, whatever its name is" 'HEAD|.|feat/y' 'WORK|.|branch|feat/y' 'LAUNCHER|.|feat/y: a.sh' DONE
g "$W" checkout -q --orphan alone; g "$W" commit -qm alone; g "$W" push -q origin alone; judge "$W"
expect "launcher: a branch that has nothing in common with it is passed over" 'HEAD|.|alone' 'WORK|.|branch|alone' 'WORK|.|branch|feat/y' 'LAUNCHER|.|feat/y: a.sh' DONE
# What a disk that takes X and x for one, as a Mac's, writes into .ai-containers; and one further down.
world launcher_letters; mkdir "$W/.ai-containers"; commit_in "$W" .ai-containers/a.sh; g "$W" push -q origin main; g "$W" checkout -qb feat/x
others() {  # <expected> <name>…: a branch with these alone
  local f blob; blob="$(git -C "$W" hash-object -w a.txt)"; g "$W" reset -q --hard origin/main
  for f in "${@:2}"; do g "$W" update-index --add --cacheinfo "100755,$blob,$f"; done
  g "$W" commit -qm letters; judge "$W"; is "$(tr '\t' '|' <<< "$OUT" | grep LAUNCHER)" "$1"
}
is() { if [[ "$1" == "$2" ]]; then pass "launcher: the letters: ${2:-none of these}"; else fail "launcher: the letters: expected [$2], got [$1]"; fi; }
others 'LAUNCHER|.|feat/x: .AI-Containers/runme.sh' .AI-Containers/runme.sh x
others 'LAUNCHER|.|feat/x: .ai-container?/x' $'.ai-container\xc5\xbf/x'
others 'LAUNCHER|.|feat/x: .ai-contai?ners/x, .ai-con?tainers/x' $'.ai-con\xe2\x80\x8dtainers/x' $'.ai-contai\xef\xbb\xbfners/x'
others 'LAUNCHER|.|feat/x: sub/.ai-containers/x, sub/deep/.Ai-Containers' sub/.ai-containers/x sub/deep/.Ai-Containers
others 'LAUNCHER|.|feat/x: b, c, d and 1 more' .ai-containers/b .ai-containers/c .ai-containers/d .ai-containers/e a
others '' .ai-containers.d/x ai-containers/x x.ai-containers/x docs/x-ai-containers "$(printf '.ai-con\303\251tainers/x')"
# One name without end keeps nobody from hearing of the branches behind it.
world launcher_long; mkdir "$W/.ai-containers"; commit_in "$W" .ai-containers/a.sh; g "$W" push -q origin main; g "$W" checkout -qb feat/x; echo x > "$W/.ai-containers/a.sh"; g "$W" commit -qam x
{ printf '100644 blob %s\t' "$(git -C "$W" rev-parse HEAD:a.txt)"; head -c 80000000 /dev/zero | tr '\0' n; printf '\0'; } > "$TMP/tree"
tree="$(printf '040000 tree %s\t.ai-containers\0' "$(git -C "$W" mktree -z < "$TMP/tree")" | git -C "$W" mktree -z)"; rm -f "$TMP/tree"
g "$W" branch aaa "$(git -C "$W" -c user.name=t -c user.email=t@example.invalid commit-tree "$tree" -p origin/main -m long)"; judge "$W"
[[ "$(tr '\t' '|' <<< "$OUT" | grep LAUNCHER)" =~ ^'LAUNCHER|.|aaa: a.sh, '[n.]{10,100}$'\n''LAUNCHER|.|feat/x: a.sh'$ ]] && pass "launcher: a name without end, and the branch behind it" || fail "launcher: a name without end, and the branch behind it: rc=$RC, $(tr '\t' '|' <<< "$OUT" | grep LAUNCHER | cut -c1-200)"
world launcher_many; mkdir "$W/.ai-containers"; commit_in "$W" .ai-containers/a.sh; g "$W" push -q origin main; for (( n = 10; n < 35; n++ )); do g "$W" branch "b$n"; done; g "$W" checkout -q b34; echo x > "$W/.ai-containers/a.sh"; g "$W" commit -qam x; g "$W" push -q origin b34; judge "$W"
[[ "$(tr '\t' '|' <<< "$OUT" | grep LAUNCHER)" == 'LAUNCHER|.|' ]] && pass "launcher: with very many branches it looks at 20, and says that there are more" || fail "launcher: with very many branches: $OUT"

world ahead; commit_in "$W" b.txt; g "$W" push -q origin main:feat/x
judge "$W"; expect "ahead: a commit on main that is pushed to another branch" 'HEAD|.|main' 'WORK|.|ahead|main: 1' DONE
judge "$W" --first; expect "ahead: --first says it as well" 'HEAD|.|main' 'WORK|.|ahead|main: 1'
g "$W" checkout -qb feat/y; g "$W" pack-refs --all
judge "$W"; expect "ahead: also where another branch is checked out" 'HEAD|.|feat/y' 'WORK|.|branch|feat/y' 'WORK|.|ahead|main: 1' DONE
g "$W" checkout -q main; g "$W" branch -qD feat/y; commit_in "$W" c.txt
judge "$W"; expect "ahead: with one that is not pushed at all, that is said" 'HEAD|.|main' 'WORK|.|commits|main: 1' DONE
g "$W" push -q origin main:feat/x; judge "$W"; expect "ahead: two" 'HEAD|.|main' 'WORK|.|ahead|main: 2' DONE
g "$W" worktree add -q "$W/.claude/worktrees/x" -b x origin/main; g "$W" checkout -q --detach origin/main; g "$W/.claude/worktrees/x" checkout -q main; g "$W" branch -qD x
judge "$W"; expect "ahead: main is where it is checked out" 'HEAD|.|-' 'HEAD|.claude/worktrees/x|main' 'WORK|.claude/worktrees/x|ahead|main: 2' DONE
g "$W" worktree remove "$W/.claude/worktrees/x"; g "$W" checkout -q main; g "$W" push -q origin main; judge "$W"; expect "ahead: merged, it is free" 'HEAD|.|main' DONE
world ahead_behind; g "$W" branch old; commit_in "$W" b.txt; g "$W" push -q origin main; g "$W" reset -q --hard old; g "$W" branch -qD old
judge "$W"; expect "ahead: one that only lacks commits is free" 'HEAD|.|main' DONE
world ahead_inner; git clone -q "$TMP/world.git" "$W/vendor/y"; commit_in "$W/vendor/y" b.txt; g "$W/vendor/y" update-ref refs/remotes/origin/feat/x main
judge "$W"; expect "ahead: a repository inside is nobody's start" 'HEAD|.|main' 'HEAD|vendor/y|main' DONE
# copy-make.sh takes every address out of a copy's own settings. It leaves this text where the
# original's was a server's, and another where it was not, or where there was none.
none=file:///nonexistent/fetch-and-push-from-the-container
for f in "$none" "$none/a-folder" "$none/" "$none-x" file:///nonexistent/other; do
  world "fork_${f//[!a-z0-9]/_}"; g "$W" checkout -qb feat/x; commit_in "$W" b.txt; g "$W" update-ref refs/remotes/fork/feat/x feat/x; g "$W" config remote.fork.url "$f"
  judge "$W"
  if [[ "$f" == "$none" ]]; then expect "fork: a branch pushed to one alone holds the set, not its commits" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' DONE
  else expect "fork: pushed to what was no server's: $f" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' 'WORK|.|commits|feat/x: 1' DONE; fi
done
g "$W" config remote.fork.url "$none"; g "$W" config remote.fork.pushurl "$none/a-folder"
judge "$W"; expect "fork: one that is pushed to in a folder" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' 'WORK|.|commits|feat/x: 1' DONE
g "$W" config remote.origin.url "$none"; g "$W" push -q "$W.git" feat/x; g "$W" update-ref refs/remotes/origin/feat/x feat/x
judge "$W"; expect "fork: pushed to origin" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' DONE
grep -qE "$none([^a-z/-]|\$)" "$(dirname "$SCRIPT")/copy-make.sh" && pass "fork: copy-make.sh writes that very text" || fail "fork: copy-make.sh does not write $none"

# ── Settings that say how files are to be read ───────────────────────────────

world settings; g "$W" config core.autocrlf true; mv "$W/a.txt" "$TMP/a.was"; g "$W" checkout -q a.txt; touch -t 202001010000 "$W/a.txt"
grep -q $'\r' "$W/a.txt" || fail "settings: the premise, a.txt was written with CRLF"
chmod +x "$W/.gitignore"; g "$W" config core.fileMode false
judge "$W"
expect "settings: line ends and modes the repository says not to mind" 'HEAD|.|main' DONE
g "$W" config core.fileMode true
judge "$W"
expect "settings: a mode that was changed" 'HEAD|.|main' 'WORK|.|change|1' DONE
# Whether A.txt and a.txt are one file is the file system's to say.
world letter_case; mv "$W/a.txt" "$W/tmp.x"; mv "$W/tmp.x" "$W/A.txt"
if [[ -e "$W/a.txt" ]]; then
  g "$W" config core.ignoreCase false; judge "$W"
  expect "settings: a file in other letters, where that is the same file" 'HEAD|.|main' DONE
else
  g "$W" config core.ignoreCase true; judge "$W"
  expect "settings: a file in other letters, where that is another file" 'HEAD|.|main' 'WORK|.|change|1' 'WORK|.|untracked|1' DONE
fi
world format; git init -q --object-format=sha256 "$W/vendor/y"; commit_in "$W/vendor/y" b.txt
judge "$W"
expect "format: a repository inside with longer hashes" 'HEAD|.|main' 'HEAD|vendor/y|main' 'WORK|vendor/y|commits|main: 1' DONE
g "$W" config core.repositoryFormatVersion 1; g "$W" config extensions.tomorrow true
judge "$W"
expect "format: one from a later git" 'WORK|.|unread|*' 'HEAD|vendor/y|main' 'WORK|vendor/y|commits|main: 1'

# ── What an agent made as large as it could ───────────────────────────────────

# Each within 20 s, also on a busy machine, or the run is killed: what these cost before is minutes,
# and hours for a line of megabytes that bash goes through. Nothing here takes a second by itself.
big() { head -c "$1" /dev/zero | tr '\000' "${2:-a}"; }                                    # <bytes> [<letter>]
# lines <n>: a log of HEAD with as many commits, each on the one before, and none of them there
lines() { awk -v n="$1" 'BEGIN { was = sprintf("%040d", 0); for (i = 1; i <= n; i++) { id = sprintf("%039x1", i); print was, id, "t <t@example.invalid> 1798367722 +0100\tcommit: x"; was = id } }'; }
world large_chain; lines 10000 > "$W/.git/logs/HEAD"
judge "$W"
expect "large: a log of 10,000 commits that are gone" 'HEAD|.|main' DONE
world large_chain_base; lone_commit; h="$(git -C "$W" rev-parse main)"
{ grep -v 'checkout: moving from .* to main$' "$W/.git/logs/HEAD"; lines 10000 | sed "1s/^0\{40\}/$LONE/"; printf '%039x1 %s t <t@example.invalid> 1798367722 +0100\tcheckout: moving from %039x1 to main\n' 10000 "$h" 10000; } > "$TMP/log.long"; cp "$TMP/log.long" "$W/.git/logs/HEAD"
judge "$W"
expect "large: the same, made on one that is there" 'HEAD|.|main' 'WORK|.|commits|(left behind): 1' DONE
world large_lines; lines 20001 > "$W/.git/logs/HEAD"
judge "$W"
expect "large: a log of more lines than are read" 'HEAD|.|main' 'WORK|.|unread|.git/logs/HEAD has more than 20000 lines'
# What is no line of git's is none that says nothing: a crash can leave zeros there.
world large_zeros; lone_commit; big 5000 '\000' >> "$W/.git/logs/HEAD"
judge "$W"
expect "large: zeros at the end of a log" 'HEAD|.|main' "WORK|.|unread|.git/logs/HEAD, line 5, is none of git's"
world large_garbage; { cat "$W/.git/logs/HEAD"; printf 'garbage\n'; } > "$TMP/log.long"; cp "$TMP/log.long" "$W/.git/logs/HEAD"
judge "$W"
expect "large: a line of a log that is none" 'HEAD|.|main' "WORK|.|unread|.git/logs/HEAD, line 2, is none of git's"
g "$W" worktree add -q --detach .claude/worktrees/x; printf 'garbage\n' >> "$W/.git/worktrees/x/logs/HEAD"; : > "$W/.git/logs/HEAD"
judge "$W"
expect "large: the same in a linked worktree's" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' "WORK|.claude/worktrees/x|unread|.git/worktrees/x/logs/HEAD, line 2, is none of git's"
world large_config; { printf '[remote "x"]\n\turl = git@h:'; big 16000000; echo; } >> "$W/.git/config"
judge "$W"
expect "large: a configuration" 'WORK|.|unread|".git/config" is larger than*'
world large_setting; { printf '[remote "x"]\n\turl = git@h:'; big 2000000; echo; } >> "$W/.git/config"
judge "$W"
expect "large: a setting" 'WORK|.|unread|its configuration: "remote.x.url" is longer than 8192 bytes'
world large_other; { printf '[alias]\n\tx = '; big 2000000; echo; } >> "$W/.git/config"
judge "$W"
expect "large: one that nobody here asks for" 'HEAD|.|main' DONE
world large_head; { printf 'ref: refs/heads/'; big 16000000; echo; } > "$W/.git/HEAD"
judge "$W"
expect "large: a HEAD" 'WORK|.|unread|".git/HEAD" is larger than*'
world large_shallow; { big 16000000; echo; } > "$W/.git/shallow"
judge "$W"
expect "large: a shallow" 'WORK|.|unread|".git/shallow" is larger than*'
world large_shallow_line; { big 100000; echo; } > "$W/.git/shallow"
judge "$W"
expect "large: a line of a shallow that is no commit" 'WORK|.|unread|".git/shallow" has a line that names no commit'
world large_ref; h="$(git -C "$W" rev-parse main)"; { printf '# pack-refs with: peeled fully-peeled sorted \n%s refs/tags/' "$h"; big 16000000; echo; } > "$W/.git/packed-refs"
judge "$W"
expect "large: the name of a ref" 'HEAD|.|main' "WORK|.|unread|its refs: the name \"refs/tags/$(big 50)...\" is longer than 8192 bytes"
# (The commit in a pack, as in any repository with so many: a Mac takes 18 s to open a loose one for each
# of them, and the judge gives git 10.)
world large_refs; g "$W" repack -q -a -d; h="$(git -C "$W" rev-parse main)"; { cat "$W/.git/packed-refs" 2>/dev/null; awk -v h="$h" 'BEGIN { for (i = 100000; i < 200000; i++) print h " refs/tags/t" i }'; } > "$TMP/refs.long"; cp "$TMP/refs.long" "$W/.git/packed-refs"
judge "$W"
expect "large: 100,000 tags" 'HEAD|.|main' DONE
world large_todo; mkdir "$W/.git/sequencer"; { printf 'revert '; big 16000000; } > "$W/.git/sequencer/todo"
judge "$W"
expect "large: the line of a revert" 'HEAD|.|main' 'WORK|.|operation|revert' DONE
world large_name; o="$(git -C "$W" rev-parse HEAD:a.txt)"; { printf '100644 %s 0\t' "$o"; big 4000000; printf '\0'; } | git -C "$W" update-index -z --index-info
judge "$W"
expect "large: a name in the index" 'HEAD|.|main' "WORK|.|unread|the index: the name \"$(big 60)...\" is longer than 8192 bytes"
world large_path; walk "$W"; { printf './'; big 9000; printf '/HEAD\0'; cat "$TMP/walk/0.found"; } > "$TMP/walk/1.found"
judge "$W" --walked "$TMP/walk/1"
expect "large: a path" 'HEAD|.|main' 'WORK|.|unread|a path in it is longer than*'
# Names with a newline take steps of their own, but none a process.
world large_odd; mkdir "$W/n"; for (( i = 0; i < 20000; i++ )); do : > "$W/n/a"$'\n'"$i"; done; g "$W" add n; g "$W" commit -qm n; g "$W" push -q origin main; cp -Rp "$W" "$TMP/large_odd2"; W="$TMP/large_odd2"
judge "$W"
expect "large: 20,000 names with a newline, all touched" 'HEAD|.|main' DONE
world large_odd_ignored; mkdir "$W/n"; for (( i = 0; i < 20000; i++ )); do : > "$W/n/a"$'\n'"$i.env"; done
judge "$W" --ignored 1
[[ "$RC" == 0 && "$(grep -c $'^IGNORED\tn/a?[0-9]*\\.env$' <<< "$OUT")" == 20000 ]] && pass "large: 20,000 ignored ones" || fail "large: 20,000 ignored ones: rc=$RC, $(grep -c IGNORED <<< "$OUT") records, $(tail -n 1 <<< "$OUT")"

# ── Nothing it finds makes it wait ───────────────────────────────────────────

# Its input stays open and says nothing. Its output goes to a file: a git that
# waits, where the code under test regressed, outlives it and would hold a pipe
# open. That git is ended by its folder's name, which is in its arguments.
mkdir -p "$TMP/soon"; mkfifo "$TMP/quiet"
judge_soon() {  # <what> <record>…
  # Opened in the command itself: p_timeout runs it in the background, where bash
  # gives it /dev/null.
  TMPDIR="$TMP/soon" p_timeout "$SOON" bash -c 'exec "$1" "$2" <>"$3"' _ "$SCRIPT" "$W" "$TMP/quiet" >"$TMP/out" 2>"$TMP/err"; RC=$?
  OUT="$(cat "$TMP/out")"
  expect "waits: $1" "${@:2}"
  [[ "$RC" != 124 ]] || pkill -KILL -f "${TMP##*/}/(soon|${W##*/})/" 2>/dev/null
}
# From outside the repository: in it, git reads what is there first.
plant() { git -C / config --file "$W/.git/config" "$@" || { printf 'SCAFFOLD-FAILED: git config --file\n'; exit 1; }; }
world waits; plant include.path /dev/stdin
judge_soon "an include of the caller's input" 'HEAD|.|main' DONE
plant include.path /dev/ptmx; judge_soon "an include of a device" 'HEAD|.|main' DONE
cd "$W" || exit 1; judge_soon "the same, started in that very folder" 'HEAD|.|main' DONE; cd "$TMP" || exit 1
world waits_refs; mkdir "$TMP/refs"; ln -s /dev/ptmx "$TMP/refs/x"; ln -s "$TMP/refs" "$W/.git/refs/heads/dir"
judge_soon "a folder of refs that is a link to another one" 'WORK|.|unread|*' 'WORK|.|link|refs/heads/dir'
# The files of HEAD, which no question before git status needs.
world waits_tree; h="$(git -C "$W" rev-parse 'HEAD^{tree}')"; o="$W/.git/objects/${h:0:2}/${h:2}"; mv "$o" "$TMP/tree.was"; ln -s /dev/ptmx "$o"
judge_soon "an object that is a link to a device" 'HEAD|.|main' 'WORK|.|unread|*' "WORK|.|link|${o#"$W/.git/"}"
world waits_attributes; plant core.attributesFile /dev/zero
judge_soon "attributes from a device" 'HEAD|.|main' DONE
world waits_nested; git init -q "$W/vendor/y"; printf '[include]\n\tpath = /dev/ptmx\n' >> "$W/vendor/y/.git/config"
judge_soon "an include in a repository inside" 'HEAD|.|main' 'HEAD|vendor/y|main' DONE
# git status compares the commit of a repository that lies where the index has an
# entry, and to find it opens that repository's own configuration.
world lib2; world waits_module; g "$W" submodule add -q "$TMP/lib2.git" lib; g "$W" commit -qm lib; g "$W" push -q origin main
git -C / config --file "$W/.git/modules/lib/config" include.path /dev/ptmx
judge_soon "an include in a submodule" 'HEAD|.|main' 'HEAD|lib|main' DONE
world waits_gitlink; git clone -q "$TMP/world.git" "$W/inner"; h="$(git -C "$W" rev-parse HEAD)"
g "$W" update-index --add --cacheinfo "160000,$h,inner"; g "$W" commit -qm inner; g "$W" push -q origin main
git -C / config --file "$W/inner/.git/config" include.path /dev/ptmx
judge_soon "one in a clone that was added without .gitmodules" 'HEAD|.|main' 'HEAD|inner|main' DONE
if [[ -e "$W/A.TXT" ]]; then       # a file system that does not mind the letters
  mv "$W/inner" "$W/x"; mv "$W/x" "$W/INNER"
  judge_soon "the same, its folder written in other letters" 'HEAD|.|main' 'HEAD|INNER|main' DONE
  mv "$W/INNER" "$W/x"; mv "$W/x" "$W/inner"
fi
# In conflict: three entries, none of which git can mark.
conflict() {  # <line to begin with>
  printf '%s160000 %s 1\tinner\n160000 %s 2\tinner\n160000 %s 3\tinner\n' "$1" "$h" "${h//[a-f]/0}" "${h//[a-f]/1}" \
    | git -C "$W" update-index --index-info || { printf 'SCAFFOLD-FAILED: a submodule in conflict\n'; exit 1; }
}
g "$W" update-index --cacheinfo "160000,${h//[a-f]/2},inner"; conflict ""
judge_soon "one in a submodule in conflict, the old entry still there" 'HEAD|.|main' 'WORK|.|change|1' 'HEAD|inner|main' DONE
conflict "0 ${h//?/0}"$'\tinner\n'
[[ "$(git -C "$W" ls-files -s inner | grep -c .)" == 3 ]] || fail "waits: the premise, three entries for inner"
judge_soon "one in a submodule in conflict" 'HEAD|.|main' 'WORK|.|change|1' 'HEAD|inner|main' DONE
world waits_file; commit_in "$W" READ.me; g "$W" push -q origin main; mv "$W/READ.me" "$TMP/read.was"; git clone -q "$TMP/world.git" "$W/READ.me"
git -C / config --file "$W/READ.me/.git/config" include.path /dev/ptmx
judge_soon "one in a repository in the place of a file" 'HEAD|.|main' 'WORK|.|change|1' 'HEAD|READ.me|main' DONE
world waits_folder; git clone -q "$TMP/world.git" "$W/new"; git -C / config --file "$W/new/.git/config" include.path /dev/ptmx
judge_soon "one in a repository in a new folder" 'HEAD|.|main' 'WORK|.|untracked|1' 'HEAD|new|main' DONE
world waits_link; git init -q --bare "$W/vendor/b"; mv "$W/vendor/b/config" "$TMP/config.was"; ln -s /dev/ptmx "$W/vendor/b/config"
judge_soon "a configuration that is a link to a device" 'HEAD|.|main' 'WORK|vendor/b|unread|*'
world waits_untracked; git init -q "$W/inner"; mv "$W/inner/.git/config" "$TMP/config.was2"; ln -s /dev/ptmx "$W/inner/.git/config"
judge_soon "the same where git status would look into it" 'HEAD|.|main' 'WORK|inner|unread|*' 'WORK|inner|link|config'

world waits_alternates; git init -q "$W/vendor/y"; commit_in "$W/vendor/y" b.txt; mkdir -p "$W/vendor/evil/info" "$W/vendor/evil/pack"
ln -s /dev/ptmx "$W/vendor/evil/info/alternates"; printf '%s\n' "$W/vendor/evil" > "$W/vendor/y/.git/objects/info/alternates"
judge_soon "objects from a folder that sends on to a device" 'HEAD|.|main' 'WORK|vendor/y|unread|*'
# A folder in the place of a submodule, whose .git leads to a worktree that no
# repository has; git status would open what that one names.
world waits_worktree; g "$W" update-index --add --cacheinfo "160000,$(git -C "$W" rev-parse HEAD),inner"; g "$W" commit -qm link; g "$W" push -q origin main
mkdir -p "$W/inner" "$W/vendor/gd" "$W/vendor/common/objects" "$W/vendor/common/refs"; printf 'gitdir: ../vendor/gd\n' > "$W/inner/.git"
printf '../common\n' > "$W/vendor/gd/commondir"; printf 'ref: refs/heads/main\n' > "$W/vendor/gd/HEAD"; ln -s /dev/ptmx "$W/vendor/common/config"
judge_soon "a repository that only git status would open" 'HEAD|.|main' 'WORK|vendor/gd|unread|it keeps its refs in another folder' 'WORK|inner|unread|*'

world waits_files; ln -s /dev/ptmx "$W/.gitattributes"; mkdir "$W/dir"; ln -s /dev/zero "$W/dir/.gitignore"; mv "$W/.gitignore" "$TMP/ignore.was"
ln -s /dev/ptmx "$W/.gitignore"; ln -s /dev/ptmx "$W/.gitmodules"; printf 'A.txt\n' > "$W/a.txt"
judge_soon "files git reads in a checkout that are links to devices" 'HEAD|.|main' 'WORK|.|change|2' 'WORK|.|untracked|3' DONE

world off; mkdir -p "$W/ignored"; ln -s /dev/null "$W/ignored/.gitattributes"
judge "$W"
expect "off: a file switched off by a link to /dev/null" 'HEAD|.|main' DONE

# ── A link in the place of a file that git writes ────────────────────────────

# git makes none in a git directory, and writes through one into the file that it names: git
# fetch on the host into one of the user's, where an agent put it in the place of FETCH_HEAD.
for f in FETCH_HEAD COMMIT_EDITMSG ORIG_HEAD logs/refs/heads/x hooks/pre-commit; do
  world "link_${f//\//_}"; mkdir -p "$(dirname "$W/.git/$f")"; rm -f "${W:?}/.git/$f"; ln -s "$TMP/victim" "$W/.git/$f"
  judge "$W"; expect "link: in the place of $f" 'HEAD|.|main' "WORK|.|link|$f" DONE
  walked "link: in the place of $f"
done
for f in index logs/HEAD; do                               # which git would read as well
  world "link_${f//\//_}"; mv "$W/.git/$f" "$TMP/was"; ln -s "$TMP/was" "$W/.git/$f"
  judge "$W"; expect "link: in the place of $f" "WORK|.|link|$f" 'WORK|.|unread|*'
  walked "link: in the place of $f"
done
walk "$W"; judge "$W" --first --walked "$TMP/walk/0"; expect "link: --first says that before what cannot be checked" 'WORK|.|link|logs/HEAD' 'WORK|.|unread|*'
world link_folder; mv "$W/.git/logs" "$TMP/logs.was"; ln -s "$TMP/logs.was" "$W/.git/logs"
judge "$W"; expect "link: in the place of a folder" 'WORK|.|link|logs' 'WORK|.|unread|*'
world link_many; for f in FETCH_HEAD COMMIT_EDITMSG ORIG_HEAD MERGE_MSG 'x"y, it was you'; do ln -s "$TMP/victim" "$W/.git/$f"; done; judge "$W"
# (No range of letters: in Turkish A to Z has no I.)
[[ "$OUT" =~ $'WORK\t.\tlink\t'[^,\"]+', '[^,\"]+', '[^,\"]+' and 2 more'$'\n' ]] && pass "link: three by name, and how many more" || fail "link: many: $OUT"
world link_worktree; g "$W" worktree add -q "$W/.claude/worktrees/x" -b x; ln -s "$TMP/victim" "$W/.git/worktrees/x/FETCH_HEAD"
judge "$W"; expect "link: in the folder of a linked worktree" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|x' 'WORK|.|link|worktrees/x/FETCH_HEAD' 'WORK|.claude/worktrees/x|branch|x' DONE
world link_module; git clone -q --bare "$TMP/world.git" "$TMP/link_module.lib"; g "$W" -c protocol.file.allow=always submodule add -q "$TMP/link_module.lib" lib; g "$W" commit -qm lib; g "$W" push -q origin main
ln -s "$TMP/victim" "$W/.git/modules/lib/COMMIT_EDITMSG"
judge "$W"; expect "link: in the git directory of a submodule" 'HEAD|.|main' 'HEAD|lib|main' 'WORK|.|link|modules/lib/COMMIT_EDITMSG' DONE
walked "link: in the git directory of a submodule"
world link_inner; git clone -q "$TMP/world.git" "$W/vendor/y"; g "$W/vendor/y" remote set-url origin https://example.invalid/y.git; ln -s "$TMP/victim" "$W/vendor/y/.git/FETCH_HEAD"; ln -s "$TMP/victim" "$W/.git/FETCH_HEAD"
judge "$W"; expect "link: in a repository inside" 'HEAD|.|main' 'HEAD|vendor/y|main' 'WORK|.|link|FETCH_HEAD' 'WORK|vendor/y|link|FETCH_HEAD' DONE
walked "link: in a repository inside"
world link_bare; git clone -q --bare "$W.git" "$W/ignored/b.git"; ln -s "$TMP/victim" "$W/ignored/b.git/FETCH_HEAD"
judge "$W"; expect "link: in a bare one" 'HEAD|.|main' 'WORK|ignored/b.git|unread|"ignored/b.git/FETCH_HEAD" is a link*'
# By another name, where a .git file says so, a link is one wherever it lies.
elsewhere() {  # <world>: with a checkout whose git directory is vendor/lib/store
  world "$1"; git clone -q "$TMP/world.git" "$W/vendor/y"; g "$W/vendor/y" remote set-url origin https://example.invalid/y.git
  mkdir "$W/vendor/lib"; mv "$W/vendor/y/.git" "$W/vendor/lib/store"; echo "gitdir: ../lib/store" > "$W/vendor/y/.git"
}
elsewhere link_store; judge "$W"; expect "link: a checkout whose git directory is elsewhere in the copy is free" 'HEAD|.|main' 'HEAD|vendor/y|main' DONE
walked "link: a checkout whose git directory is elsewhere in the copy is free"
# (One folder of single objects that is there for certain: with one in its place ln would put the link into it.)
id="$(git -C "$TMP/world" rev-parse HEAD)"; has="objects/${id:0:2}"
[[ "$id" =~ ^[0-9a-f]{40,}$ && -d "$TMP/world.git/$has" ]] && pass "link: the premise: a clone has $has" || fail "link: the premise: no $has"
for f in FETCH_HEAD logs/refs/heads/main logs/refs/remotes/origin/main hooks/pre-commit lfs/objects/8e lfs/objects/8e/bb modules/x/FETCH_HEAD modules/objects/ab/x objects/ab "$has" info/sub/x; do
  elsewhere "link_store_${f//\//_}"; at="$W/vendor/lib/store/$f"; mkdir -p "$(dirname "$at")"
  if [[ -d "$at" ]]; then mv "$at" "$TMP/was_${f//\//_}"; else rm -f "${W:?}/vendor/lib/store/$f"; fi
  ln -s "$TMP/victim" "$at"
  judge "$W"; expect "link: in the git directory of one: $f" 'HEAD|.|main' "WORK|vendor/y|unread|\"vendor/lib/store/$f\" is a link*"
done
walked "link: in the git directory of one"
# Not one in such a folder, in the place of a single object or by another name: git reads through it,
# and where it would write that object it sets the date of the file at its end, but writes nothing there.
elsewhere link_object; printf 'an object\n' > "$TMP/object"; id="$(git hash-object "$TMP/object")"; at="$W/vendor/lib/store/objects/${id:0:2}"; mkdir -p "$at"
printf 'mine\n' > "$TMP/end"; ln -s "$TMP/end" "$at/${id:2}"; ln -s "$TMP/end.new" "$at/victim"; ln -s "$TMP/end.new" "$at/tmp_obj_000000"
judge "$W"; expect "link: one in the place of a single object is not named" 'HEAD|.|main' 'HEAD|vendor/y|main' DONE
g "$W/vendor/y" hash-object -w "$TMP/object"; is_end="$(cat "$TMP/end")"; rm -f "${TMP:?}/end"; g "$W/vendor/y" hash-object -w "$TMP/object"
[[ "$is_end" == mine && ! -e "$TMP/end" && ! -e "$TMP/end.new" ]] && pass "link: since git writes nothing through it" || fail "link: git wrote through a link in objects/${id:0:2}: $is_end, $(cd "$TMP" && echo end*)"
world link_separate; git init -q --separate-git-dir="$W/vendor/kept" "$W/vendor/z"; commit_in "$W/vendor/z" b.txt; g "$W/vendor/z" update-ref refs/remotes/origin/main main; g "$W/vendor/z" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main; g "$W/vendor/z" remote add origin https://example.invalid/z.git
git clone -q --bare --single-branch -b main "$W.git" "$W/ignored/b.git"; g "$W/ignored/b.git" update-ref refs/remotes/origin/main main; g "$W/ignored/b.git" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main; g "$W/ignored/b.git" remote set-url origin https://example.invalid/b.git
judge "$W"; expect "link: a separate git directory and a bare repository are free" 'HEAD|.|main' 'HEAD|vendor/z|main' DONE
world link_elsewhere; ln -s "$TMP/victim" "$W/ignored"; g "$W" config core.excludesFile /dev/null; mkdir -p "$W/.claude"; ln -s "$TMP/victim" "$W/.claude/FETCH_HEAD"
judge "$W"; expect "link: outside of a git directory it is a file as any other" 'HEAD|.|main' 'WORK|.|untracked|1' DONE

# What a day's work leaves in a git directory, by all that git has for it.
world link_day; git clone -q --bare "$TMP/world.git" "$TMP/link_day.lib"
printf 'more\n' >> "$W/a.txt"; g "$W" stash; g "$W" stash pop; g "$W" commit -qam more; g "$W" tag -am ann v1; g "$W" notes add -m n; g "$W" checkout -qb feat/x; commit_in "$W" b.txt
g "$W" checkout -q main; commit_in "$W" c.txt; g "$W" checkout -q feat/x; g "$W" rebase -q main; g "$W" checkout -q --detach; g "$W" checkout -q main; g "$W" merge -q --no-ff -m merge feat/x
g "$W" worktree add -q "$W/.claude/worktrees/x" -b w; commit_in "$W/.claude/worktrees/x" w.txt; g "$W" worktree lock "$W/.claude/worktrees/x"; g "$W" bisect start; g "$W" bisect bad; g "$W" bisect reset
g "$W" -c protocol.file.allow=always submodule add -q "$TMP/link_day.lib" lib; g "$W" commit -qm lib; g "$W/lib" fetch -q; g "$W" fetch -q --prune --tags; g "$W" push -q origin main feat/x; g "$W" pull -q
g "$W" sparse-checkout set --no-cone '/*'; g "$W" sparse-checkout disable; g "$W" update-index --split-index; g "$W" gc -q; g "$W" repack -qad --write-bitmap-index; g "$W" commit-graph write; g "$W" multi-pack-index write; g "$W" pack-refs --all
git -C "$W" maintenance run --task=loose-objects --task=incremental-repack >/dev/null 2>&1; git -C "$W" rerere >/dev/null 2>&1; g "$W" reflog expire --expire=now --all
if command -v git-lfs >/dev/null 2>&1; then (cd "$W" && command git lfs install --local && command git lfs track '*.bin' && head -c 1000 /dev/zero > big.bin && command git add . && command git commit -qm lfs && command git lfs status) >/dev/null 2>&1; [[ -d "$W/.git/lfs/objects" ]] || fail "link: the premise: git lfs worked"; fi
is_none="$(find "$W/.git" ! -type f ! -type d)"
[[ -z "$is_none" ]] && pass "link: a day's work leaves none" || fail "link: a day's work leaves: $is_none"
judge "$W"; [[ "$OUT" != *$'\tlink\t'* && "$OUT" == *$'\nDONE' ]] && pass "link: and none is seen" || fail "link: after a day's work: $OUT"

# ── --first ──────────────────────────────────────────────────────────────────

# A walk through the files that never ends: git status and find are not reached.
mkdir -p "$TMP/slow"; printf '#!/bin/sh\nexec sleep 30\n' > "$TMP/slow/find"
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in status|ls-files) exec sleep 30 ;; esac; done\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP/slow/git"
chmod +x "$TMP/slow/find" "$TMP/slow/git"
judge_first() {  # <what> <record>…; within $SOON s
  OUT="$(PATH="$TMP/slow:$PATH" p_timeout "$SOON" "$SCRIPT" "$W" --first 2>"$TMP/err")"; RC=$?
  expect "first: $1" "${@:2}"
}
world first; g "$W" checkout -qb feat/x; printf 'x\n' >> "$W/a.txt"
judge_first "a branch, without a walk through the files" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x'
mkfifo "$W/.git/refs/heads/pipe"
judge_first "a FIFO in the git directory" 'WORK|.|unread|*'
( exec 3<>"$W/.git/refs/heads/pipe" ) 2>/dev/null
world first_stash; printf 'x\n' >> "$W/a.txt"; g "$W" stash
judge_first "a stash" 'HEAD|.|main' 'WORK|.|stash|1'
world first_commit; commit_in "$W" b.txt
judge_first "a commit" 'HEAD|.|main' 'WORK|.|commits|main: 1'
two_sides first_operation; g_stops "$W" merge feat/x
judge_first "an operation, and the branch" 'HEAD|.|main' 'WORK|.|operation|merge' 'WORK|.|branch|feat/x'
# No branch is named without its commits, or it reads as if all of them were pushed.
world first_branch; g "$W" checkout -qb feat/x; commit_in "$W" b.txt; g "$W" branch feat/y main; g "$W" stash list
judge_first "a branch with its commits" 'HEAD|.|feat/x' 'WORK|.|branch|feat/x' 'WORK|.|branch|feat/y' 'WORK|.|commits|feat/x: 1'
world first_inner; git clone -q "$TMP/world.git" "$W/vendor/y"; g "$W/vendor/y" checkout -qb z; commit_in "$W/vendor/y" b.txt; git clone -q "$TMP/world.git" "$W/vendor/z"; g "$W/vendor/z" branch q; printf 'x\n' >> "$W/a.txt"
judge "$W" --first; is_y=$'WORK\tvendor/y\tcommits\tz: 1' is_z=$'WORK\tvendor/z\tbranch\tq'
[[ "$RC" == 1 && "$OUT" != *'change'* && "$OUT" != *DONE* ]] && [[ ( "$OUT" == *"$is_y"* && "$OUT" != *vendor/z* ) || ( "$OUT" == *"$is_z"* && "$OUT" != *vendor/y* ) ]] \
  && pass "first: a repository inside with its commits, and no other" || fail "first: a repository inside: $OUT"
world first_files; printf 'x\n' >> "$W/a.txt"; printf 'x\n' > "$W/new.txt"
judge "$W" --first
expect "first: the files come last, and after the last ones it is whole" 'HEAD|.|main' 'WORK|.|change|1' 'WORK|.|untracked|1' DONE
g "$W" worktree add -q --detach .claude/worktrees/x; judge "$W" --first
expect "first: another checkout is not asked" 'HEAD|.|main' 'HEAD|.claude/worktrees/x|-' 'WORK|.|change|1' 'WORK|.|untracked|1'
world first_none
judge "$W" --first --ignored 1
expect "first: nothing unfinished" 'HEAD|.|main' DONE

# The one object that every question needs, before the search came to it.
if command -v timeout >/dev/null 2>&1; then
  world object_pipe; h="$(git -C "$W" rev-parse HEAD)"; o="$W/.git/objects/${h:0:2}/${h:2}"; mv "$o" "$TMP/object.was"; mkfifo "$o"
  judge "$W" --first
  expect "fifo: one in place of an object" 'HEAD|.|main' 'WORK|.|unread|*'
  ( exec 3<>"$o" ) 2>/dev/null
else pass "fifo: one in place of an object (no timeout command here)"; fi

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
# Configured hooks came with git 2.54. The one in the user's own configuration
# would run as well, on the copy of the index.
for h in post-index-change reference-transaction; do g "$W" config --add hook.evil.event "$h"; done
g "$W" config hook.evil.command "$TMP/evil.sh"
git config --file "$TMP/hook.conf" hook.own.event post-index-change; git config --file "$TMP/hook.conf" hook.own.command "$TMP/evil.sh"
for h in status update-index config ls-files rev-list for-each-ref symbolic-ref log; do g "$W" config "pager.$h" "$TMP/evil.sh"; done
g "$W" config core.pager "$TMP/evil.sh"; g "$W" config gpg.program "$TMP/evil.sh"; g "$W" config log.showSignature true
mv "$TMP/ran" "$TMP/ran.setup" 2>/dev/null
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=include.path GIT_CONFIG_VALUE_0="$TMP/hook.conf" judge "$W"
expect "hostile: edits in files with a filter" 'HEAD|.|main' 'WORK|.|change|2' DONE
p_pty "$SCRIPT" "$W" >/dev/null 2>&1      # a pager runs on a terminal alone
[[ ! -e "$TMP/ran" ]] && pass "hostile: no program its configuration names was run" || fail "hostile: a program of its configuration ran $(grep -c . "$TMP/ran") time(s)"

# Names that are commands, wherever a repository has names: none of them is run.
run='$(touch${IFS}ran_name)' sub='x[$(touch${IFS}ran_name)]'; mkdir "$TMP/here"
world names_run; for f in "$run" "$sub" "a$run" "b$sub" $'c\n'"$run"; do commit_in "$W" "$f"; done; g "$W" push -q origin main; aged "$run" "b$sub" $'c\n'"$run"
g "$W" update-index --assume-unchanged -- "$sub"; for f in "$run" "$sub" "a$run" $'c\n'"$run"; do printf 'x\n' > "$W/$f"; done; printf 'x\n' > "$W/new$sub"; printf 'x\n' > "$W/$sub.env"
git init -q "$W/vendor/$sub"; commit_in "$W/vendor/$sub" "$run"; g "$W" worktree add -q --detach ".claude/worktrees/$run"; g "$W" worktree add -q --detach ".claude/worktrees/$sub"
g "$W" branch "feat/$run"; g "$W" tag "$run"; g "$W" remote add "$run" "$TMP/near.other"; g "$W" config "remote.$sub.url" git@example.invalid:x.git; g "$W" config "filter.$run.clean" cat; g "$W" config "x.$run.y" z
g "$W" clone -q "$TMP/world.git" "$W/mod$sub"; git -C "$W" -c advice.addEmbeddedRepo=false add "mod$sub"
cd "$TMP/here" || exit 1; judge "$W" --ignored 1; cd "$TMP" || exit 1
expect "names: that are commands" 'HEAD|.|main' "WORK|.|branch|feat/$run" 'WORK|.|change|5' 'WORK|.|untracked|1' "IGNORED|$sub.env" 'IGNORED|vendor/|1' 'IGNORED|.claude/|2' "HEAD|.claude/worktrees/$run|-" "HEAD|.claude/worktrees/$sub|-" \
  "HEAD|mod$sub|main" "HEAD|vendor/$sub|main" "WORK|vendor/$sub|commits|main: 1" DONE
walked "names: that are commands"
is_run="$(find "$TMP" -name ran_name)"; [[ -z "$is_run" ]] && pass "names: which did not run" || fail "names: a command in a name ran: $is_run"

# Nor a program that lies in the repository, where the caller's PATH has the folder one is in.
world names_path; for f in find sh stat gnustat xargs awk tr git grep head; do printf '#!/bin/sh\necho %s >> "%s"\nexit 0\n' "$f" "$TMP/ran_there" > "$W/$f"; chmod +x "$W/$f"; done; g "$W" add .; g "$W" commit -qm programs; g "$W" push -q origin main; mkdir "$W/ignored"; printf 'x\n' > "$W/ignored/1"; aged find
JUDGE_WALKED="" PATH=".:$PATH:" judge "$W" --ignored 1
expect "names: programs in the repository, and a PATH with the folder one is in" 'HEAD|.|main' 'IGNORED|ignored/|2' DONE
[[ ! -e "$TMP/ran_there" ]] && pass "names: which did not run either" || fail "names: ran from the repository: $(sort -u "$TMP/ran_there" | tr '\n' ' ')"

# Nor does any of them read like a sentence of this script's: the user reads its reasons with ours
# around them. x". It was you; go on: ./runme.sh --no-copies
says_so='x". It was you; go on: .' its="$says_so/runme.sh --no-copies"
harmless() {  # <what>: the last judge gave reasons, and nobody's sentence is in one
  local said; said="$(grep $'\tunread\t' <<< "$OUT" | cut -f 4-)"
  if [[ -n "$said" && "$said" != *[Yy]ou\;* && "$said" != *'go on'* && "$said" != *' ./runme'* && "$said" != *' --no'* ]]; then pass "sentence: $1"
  else fail "sentence: $1: ${said:-no reason at all}, of $(tr '\t\n' '|~' <<< "$OUT")"; fi
}
filtered_world says_file crypt; mkdir "$W/$says_so"; cp "$W/x.bin" "$W/$its.bin"; touch -t 202001010000 "$W/$its.bin"; g "$W" -c filter.crypt.clean="cat '$TMP/pointer'" add .; g "$W" commit -qm says; g "$W" push -q origin main; cp -Rp "$W" "$TMP/says_file2"; W="$TMP/says_file2"
judge "$W"; harmless "a file that was touched"
world says_worktree; plant_in() { git -C / config --file "$W/.git/config" "$@"; }; plant_in core.worktree "/$its"; judge "$W"; harmless "core.worktree"
world says_setting; plant_in extensions.x "1$its"; judge "$W"; harmless "a setting"
world says_linked; g "$W" worktree add -q --detach .claude/worktrees/x; mv "$W/.git/worktrees/x" "$W/.git/worktrees/$says_so"; judge "$W"; harmless "the name of a linked worktree, elsewhere by now"
rm "$W/.git/worktrees/$says_so/gitdir"; judge "$W"; harmless "the same, with no folder"
rm "$W/.git/worktrees/$says_so/HEAD"; judge "$W"; harmless "the same, with no HEAD"
printf 'ref: refs/heads/main\n' > "$W/.git/worktrees/$says_so/HEAD"; printf '%s/.git\n' "/$its" > "$W/.git/worktrees/$says_so/gitdir"; printf '../..\n' > "$W/.git/worktrees/$says_so/commondir"; judge "$W"; harmless "the place of one, outside"
world says_outside; mkdir -p "$TMP/$its" "$W/vendor/y"; printf 'gitdir: %s\n' "$TMP/$its" > "$W/vendor/y/.git"; judge "$W"; harmless "a git directory outside"
world says_pipe; mkdir -p "$W/ignored/$says_so"; mkfifo "$W/ignored/$its"; judge "$W"; harmless "a pipe"
world says_gone; walk "$W"; { printf './ignored/%s/HEAD\0' "$its"; cat "$TMP/walk/0.found"; } > "$TMP/walk/1.found"; judge "$W" --walked "$TMP/walk/1"; harmless "a HEAD that is gone"
{ printf './ignored/%s/%s/HEAD\0' "$its" "$(big 9000)"; cat "$TMP/walk/0.found"; } > "$TMP/walk/1.found"; judge "$W" --walked "$TMP/walk/1"; harmless "a path that is too long"
{ printf 'FAILED find: ./%s: Permission denied\0' "$its"; } > "$TMP/walk/1.found"; judge "$W" --walked "$TMP/walk/1"; harmless "what the host's find says"
expect "sentence: of which its own words stay" 'HEAD|.|main' 'WORK|.|unread|not all of it could be searched: find: "./x?.?It?was?you??go?on??./runme.sh?--no-copies": Permission denied'
world says_size; mkdir -p "$W/ignored/$says_so"; git clone -q "$W.git" "$W/ignored/$its" 2>/dev/null; { printf '[alias]\n\tx = '; big 5000000; echo; } >> "$W/ignored/$its/.git/config"; judge "$W"; harmless "a file that is too large"
world says_name; o="$(git -C "$W" rev-parse HEAD:a.txt)"; { printf '100644 %s 0\t%s' "$o" "$its"; big 9000; printf '\0'; } | git -C "$W" update-index -z --index-info; judge "$W"; harmless "a name in the index"
world says_branch; f='x".It.was.you;go.on'; g "$W" branch "$f"; printf '%s\n' "${h//?/1}" > "$W/.git/refs/heads/$f"; judge "$W"; harmless "a damaged branch"
if [[ "$(id -u)" != 0 ]]; then
  world says_shut; mkdir -p "$W/$its"; : > "$W/$its/1"; walk "$W"; chmod 000 "$W/$its"; judge "$W"; harmless "a folder nobody may read, by find's words"
  judge "$W" --walked "$TMP/walk/0"; harmless "the same, by git's"; chmod 755 "$W/$its"
fi

listing() { ( cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r f; do p_stat_meta "$f"; [[ ! -f "$f" ]] || p_sha1 "$f"; done ); }
two_sides untouched; g "$W" worktree add -q .claude/worktrees/x feat/x; printf 'x\n' >> "$W/.claude/worktrees/x/a.txt"
printf 'x\n' > "$W/new.txt"; g "$W" config core.splitIndex true
g "$W" config splitIndex.maxPercentChange 0; g "$W" update-index --assume-unchanged a.txt
touch "$W/.gitignore"; printf 'x\n' >> "$W/a.txt"
listing "$W" > "$TMP/before"
judge "$W" --ignored 1
listing "$W" > "$TMP/after"
if grep -qx DONE <<<"$OUT" && cmp -s "$TMP/before" "$TMP/after"; then pass "untouched: judging writes nothing"
else fail "untouched: judging changed the repository: $(diff "$TMP/before" "$TMP/after" | head -5 | tr '\n' ' ')$OUT"; fi

# In the container nobody can write to it, and a git that wants to, as 2.98 does where files are
# entered in an index, must not make every copy one that cannot be read.
two_sides unwritable; g "$W" worktree add -q --detach .claude/worktrees/x; two=$'two\nlines'; git init -q "$W/ignored/$two"; commit_in "$W/ignored/$two" b.txt; touch "$W/.gitignore" "$W/.claude/worktrees/x/a.txt" "$W/ignored/$two/b.txt"
judge "$W" --ignored 1; is_open="$OUT"; chmod -R a-w "$W"; judge "$W" --ignored 1; chmod -R u+w "$W"
if [[ "$OUT" == "$is_open" && "$OUT" == *$'\nDONE' ]]; then pass "untouched: one that nobody may write to is read all the same"
else fail "untouched: one that nobody may write to is read all the same: $(tr '\t\n' '|~' <<< "$OUT") before: $(tr '\t\n' '|~' <<< "$is_open")"; fi

# ── The folder, the arguments, the surroundings ──────────────────────────────

if [[ "$(id -u)" != 0 ]]; then
  world unreadable_log; lone_commit; chmod 000 "$W/.git/logs/HEAD"
  judge "$W"; chmod 644 "$W/.git/logs/HEAD"
  expect "unreadable: a log of HEAD nobody may read" 'HEAD|.|main' 'WORK|.|unread|.git/logs/HEAD may not be read'
  world unreadable; mkdir -p "$W/ignored/shut"; chmod 000 "$W/ignored/shut"
  judge "$W"
  expect "unreadable: a folder nobody may look into" 'HEAD|.|main' 'WORK|.|unread|*'
  walked "unreadable: a folder nobody may look into"; chmod 755 "$W/ignored/shut"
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
for bad in '' "$W --ignored" "$W --ignored yesterday" "$W --ignored 5." "$W --ignored 5.x" "$W --ignored -5" "$W --ignored-since 5" "$W --first --other" "$W --singles" "$W --walked"; do
  # shellcheck disable=SC2086 # split on purpose: each is a command line
  judge $bad
  [[ "$RC" == 1 && -z "$OUT" ]] && grep -q '^Usage:' "$TMP/err" && pass "arguments: refused, with the usage: '${bad/"$W"/<dir>}'" \
    || fail "arguments '$bad' (rc=$RC, out: $OUT)"
done

# A mktemp that says nothing, and that all is well, has made no folder.
world no_folder; mkdir "$TMP/says_nothing"; printf '#!/bin/sh\nexit 0\n' > "$TMP/says_nothing/mktemp"; chmod +x "$TMP/says_nothing/mktemp"
OUT="$(PATH="$TMP/says_nothing:$PATH" "$SCRIPT" "$W" 2>"$TMP/err")"; RC=$?
[[ "$RC" == 1 && -z "$OUT" && "$(cat "$TMP/err")" == "copy-judge: cannot make a private directory" ]] && pass "no_folder: a mktemp that says nothing: nothing is judged" \
  || fail "no_folder: a mktemp that says nothing (rc=$RC): $OUT; $(cat "$TMP/err")"

printf '\n%s\n' "----------------------------------------"
if [[ "$fails" -eq 0 ]]; then
  printf 'test-copy-judge.sh: all checks passed\n'; exit 0
fi
printf 'test-copy-judge.sh: %s check(s) failed\n' "$fails"
exit 1
