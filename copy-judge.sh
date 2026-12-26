#!/usr/bin/env bash
# copy-judge.sh — what is unfinished in one git repository.
#
# With SANDBOX_COPIES each container works in a copy of its own of the user's
# repositories. Before a copy goes to the next container, or is offered for
# deletion, this says whether somebody's work is still in it. A wrong "nothing
# unfinished" costs that work, so whatever cannot be read counts as unfinished,
# and DONE comes last, only once everything was read.
#
# ── WHERE IT RUNS ────────────────────────────────────────────────────────────
# An agent wrote these repositories, so the host's git never opens them, for
# the reasons in repo-git-reset.sh's header. This runs in a short-lived
# container of the seed helper image (Alpine: bash, git, coreutils, busybox's
# find and awk): no network, the copy mounted read-only, as the user, under a
# time limit its caller sets. It runs on macOS and Ubuntu as well, where
# tests/test-copy-judge.sh drives it against real repositories. It writes to
# $TMPDIR alone.
#
# ── WHY MORE THAN `git status` AND A LIST OF BRANCHES ────────────────────────
# Work also sits where neither shows it, and tests/test-copy-judge.sh has a case
# for each such place:
#   - a linked worktree or a repository in an ignored folder. All are found by
#     one search for `.git` (and for git directories without a checkout: a bare
#     repository, a submodule no longer checked out), not by `git worktree
#     list`: that leaves out a worktree whose record is damaged, names the old
#     place of one that was moved, and has no -z in git 2.34, the bash floor's;
#   - a file marked assume-unchanged or skip-worktree;
#   - a tag, a note or another ref that alone holds a commit;
#   - a branch git cannot read, which it passes over with a warning and status 0.
# git is always told which git directory to use. Left to look for one, it goes
# up from a damaged repository and answers for the one around it.
#
# ── WHAT IT DOES NOT SEE ─────────────────────────────────────────────────────
#   - commits only a reflog has: a reset, an amend or a deleted branch gave them
#     up on purpose;
#   - a tag that was never pushed, on a commit that was: only the remote knows;
#   - what was staged, not committed, in a worktree whose folder was removed;
#   - an edit that kept a file's size and its time to the second: finding one
#     takes reading every file.
set -uo pipefail
export LC_ALL=C

usage() {
  cat <<'EOF'
Usage: copy-judge.sh <dir> [--ignored-since <epoch>]

Says what is unfinished in the git repository <dir>. Records on stdout, one per
line, fields split by a tab; a newline or tab in a name is printed as ?:

  HEAD <where> <branch>          what is checked out there, - for a detached HEAD
  WORK <where> <kind> <detail>   something unfinished:
         change     <n>            files with changes that are not committed
         untracked  <n>            files git does not know
         stash      <n>            entries
         operation  <name>         merge, rebase, am, cherry-pick, revert or bisect,
                                   half done; index.lock or HEAD.lock, a git
                                   that was stopped while it wrote
         commits    <name>: <n>    commits on no remote, of a branch, of
                                   (detached), or of other refs by their full
                                   name ("refs/tags/v1 and 2 more: 5")
         branch     <name>         a local branch besides the default one
         unread     <why>          something that could not be checked
  IGNORED <path>                 with --ignored-since: an ignored file changed
                                 after <epoch> (a link counts by its target)
  DONE                           the last line, only when everything was read

<where> is . or the path, inside <dir>, of a linked worktree, of a repository,
or of a git directory without a checkout. The default branch is the one
refs/remotes/origin/HEAD names. Exit status: 0 with DONE, 1 without.
EOF
}

# ── Records ──────────────────────────────────────────────────────────────────

COMPLETE=1                         # emptied by the first thing that was not read
record() {  # <field>…
  local out="${1//[$'\n\t']/?}" f; shift
  for f in "$@"; do out+=$'\t'"${f//[$'\n\t']/?}"; done
  printf '%s\n' "$out"
}
unread() { COMPLETE=""; record WORK "$1" unread "$2"; }   # <where> <why>
finish() {
  [[ -n "$COMPLETE" ]] || exit 1
  printf 'DONE\n'; exit 0
}
# reason: the first line the last command left in $TMP/err.
reason() {
  local line=""
  IFS= read -r line < "$TMP/err"
  printf '%s' "${line:-it failed and did not say why}"
}

# ── git ──────────────────────────────────────────────────────────────────────

# What points git at another repository, should the caller have it set, and what
# makes `cd` print. git's configuration variables stay: the caller hands on the
# user's ignore file with them.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_SHALLOW_FILE CDPATH
# Nothing is written or fetched, and no replace ref or graft makes a commit that
# is on no remote look like an ancestor of one that is.
export GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none
export GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/nonexistent/ai-containers-no-grafts

# g <git directory> <checkout> <git arguments>: with no checkout, the git
# directory again. The checkout is named so that core.worktree and core.bare in
# the repository's configuration do not matter. An index written on one side of
# a container's mount still fits on the other by size and time (checkStat,
# trustctime). Its record of untracked files (untrackedCache) is not used: compared
# as loosely, it hides a file that was put in place of another.
g() {
  git -C "$2" --git-dir="$1" --work-tree="$2" \
    -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.untrackedCache=false \
    -c core.checkStat=minimal -c core.trustctime=false -c safe.directory='*' "${@:3}"
}

# filters_off <git directory>: git status hands a file to the clean filter its
# attributes name, which is a program out of the repository's configuration. An
# empty command is no filter. Such a file then counts as changed unless its index
# entry fits, which is also how one of git-lfs is judged without that client.
CONFIG_COUNT="${GIT_CONFIG_COUNT:-0}"
filters_off() {
  local key value n="$CONFIG_COUNT"
  export GIT_CONFIG_COUNT="$n"
  while IFS= read -r -d '' key; do
    case "$key" in
      filter.*.clean|filter.*.process) value="" ;;
      filter.*.required) value=false ;;
      *) continue ;;
    esac
    export "GIT_CONFIG_KEY_$n=$key" "GIT_CONFIG_VALUE_$n=$value"
    n=$(( n + 1 ))
  done < <(g "$1" "$1" config -z --name-only --get-regexp '^filter\.' 2>/dev/null)
  export GIT_CONFIG_COUNT="$n"
}

# ── Folders ──────────────────────────────────────────────────────────────────

# physical <folder> <variable>: its path without links; 1 where it cannot be
# entered. The dot keeps a newline at the end of a name.
physical() {
  local -n _ph_out="$2"
  _ph_out="$(cd -- "$1" 2>/dev/null && pwd -P && printf .)" || return 1
  _ph_out="${_ph_out%$'\n'.}"
}
inside() { [[ "$1" == "$ROOT"/* && "$1/" != */../* ]]; }
where_of() {  # <path in ROOT> <variable>
  local -n _wo_out="$2"
  _wo_out="${1#"$ROOT"}"; _wo_out="${_wo_out#/}"; _wo_out="${_wo_out:-.}"
}
# path_in <file> <folder> <variable>: the path a file of git's names, relative
# to <folder> unless absolute. git writes one line; 4200 bytes hold any path.
path_in() {
  local -n _pi_out="$3"
  local _pi_base="$2"
  _pi_out="$(head -c 4200 "$1" 2>/dev/null && printf .)" || return 1
  _pi_out="${_pi_out%.}"; _pi_out="${_pi_out%$'\n'}"; _pi_out="${_pi_out#gitdir: }"
  [[ -n "$_pi_out" ]] || return 1
  [[ "$_pi_out" == /* ]] && return 0
  while [[ "$_pi_out" == ../* ]]; do _pi_base="${_pi_base%/*}"; _pi_out="${_pi_out#../}"; done
  _pi_out="$_pi_base/$_pi_out"
}

# ── What is there ────────────────────────────────────────────────────────────

# One search of the whole folder, ignored folders and .git included, before the
# first git: git blocks opening a FIFO (as .git/index, say), and a folder the
# search may not enter hides what is in it, which git status only warns about.
# find follows no link; one inside a .git, or named like a file git reads, is
# looked at for what it leads to.
CHECKOUTS=()                       # each folder with a .git, <dir> itself first
GIT_DIRS=()                        # each folder that looks like a git directory
survey() {
  local p rc=""
  CHECKOUTS=("$ROOT")
  while IFS= read -r -d '' p; do
    if [[ "$p" == 'status '* ]]; then rc="${p#status }"
    elif [[ -p "$p" || -b "$p" || -c "$p" ]]; then
      unread . "${p#"$ROOT/"} is a pipe or a device, which git could wait for without end"; return 1
    elif [[ "$p" == */.git ]]; then [[ "$p" == "$ROOT/.git" ]] || CHECKOUTS+=("${p%/.git}")
    elif [[ "$p" == */HEAD && -d "${p%/HEAD}/objects" && -d "${p%/HEAD}/refs" ]]; then GIT_DIRS+=("${p%/HEAD}")
    fi
  done < <(find "$ROOT" \( -type p -o -type b -o -type c -o -name .git -o -name HEAD \
             -o -type l \( -path '*/.git/*' -o -name '.git*' \) \) -print0 2>"$TMP/err"; printf 'status %s\0' "$?")
  [[ "$rc" == 0 ]] || { unread . "not all of it could be searched: $(reason)"; return 1; }
}

# git_dir_of <checkout> <variable>: the git directory its .git is or names.
git_dir_of() {
  local _gd_path="$1/.git"
  if [[ -f "$_gd_path" ]]; then path_in "$_gd_path" "$1" _gd_path || return 1; fi
  physical "$_gd_path" "$2"
}
# common_dir_of <git directory> <variable>: the one that holds the refs and
# objects, which for a linked worktree is its repository's.
common_dir_of() {
  local _cd_path="$1"
  if [[ -e "$1/commondir" ]]; then path_in "$1/commondir" "$1" _cd_path || return 1; fi
  physical "$_cd_path" "$2"
}

# ── One checkout ─────────────────────────────────────────────────────────────

# read_head <git directory>: sets HEAD_BRANCH, empty for a detached HEAD; 1 where
# git cannot read it.
HEAD_BRANCH=""
read_head() {
  local ref rc
  HEAD_BRANCH=""
  ref="$(g "$1" "$1" symbolic-ref -q HEAD 2>"$TMP/err")"; rc=$?
  [[ "$rc" == 0 && "$ref" == refs/heads/* ]] && HEAD_BRANCH="${ref#refs/heads/}"
  (( rc <= 1 ))                    # 1: not a symbolic ref
}

# commits <git directory> <where> <name> <ref>: its commits that no remote has.
# By the full name of the ref: `x` alone may be a tag as well as a branch.
commits() {
  local n
  if ! n="$(g "$1" "$1" rev-list --count "$4" --not --remotes -- 2>"$TMP/err")"; then
    unread "$2" "$3: $(reason)"
  elif (( n > 0 )); then record WORK "$2" commits "$3: $n"; fi
}

# plain_index <checkout> <git directory>: sets INDEX to a copy of the index in
# which no file is marked assume-unchanged or skip-worktree, or to nothing where
# none was: git status passes over an edit in such a file. A file that is
# skip-worktree and not there is what a sparse checkout leaves out. cp -p, since
# git compares a file's time with the index's own; splitIndex off, or git would
# write a part of the copy into the repository.
INDEX=""
plain_index() {
  local entry marked
  local -a assumed=() skipped=()
  INDEX=""
  marked="$(g "$2" "$1" ls-files -v -z 2>"$TMP/err" | tr '\n\000' '?\n' | awk '!/^H / { n++ } END { print n + 0 }')" || return 1
  (( marked > 0 )) || return 0
  while IFS= read -r -d '' entry; do
    [[ "$entry" == [a-z]' '* && "$entry" != s* ]] && assumed+=("${entry:2}")
    [[ "$entry" == [Ss]' '* && ( -e "$1/${entry:2}" || -L "$1/${entry:2}" ) ]] || continue
    skipped+=("${entry:2}")
    [[ "$entry" == s* ]] && assumed+=("${entry:2}")
  done < <(g "$2" "$1" ls-files -v -z 2>/dev/null)
  (( ${#assumed[@]} + ${#skipped[@]} > 0 )) || return 0
  cp -p "$2/index" "$TMP/index" 2>"$TMP/err" || return 1
  if (( ${#assumed[@]} > 0 )); then
    printf '%s\0' "${assumed[@]}" | GIT_INDEX_FILE="$TMP/index" \
      g "$2" "$1" -c core.splitIndex=false update-index --no-assume-unchanged -z --stdin 2>"$TMP/err" || return 1
  fi
  if (( ${#skipped[@]} > 0 )); then
    printf '%s\0' "${skipped[@]}" | GIT_INDEX_FILE="$TMP/index" \
      g "$2" "$1" -c core.splitIndex=false update-index --no-skip-worktree -z --stdin 2>"$TMP/err" || return 1
  fi
  INDEX="$TMP/index"
}

# files <checkout> <git directory> <where>: what git status sees. Every option is
# named, since the repository's configuration may say otherwise. Of a submodule
# only its commit is compared: it is a checkout of its own here, and git would
# otherwise run a git status in it, with that repository's filters.
files() {
  local entry rc="" change=0 untracked=0
  filters_off "$2"
  plain_index "$1" "$2" || { unread "$3" "the index: $(reason)"; return; }
  while IFS= read -r -d '' entry; do
    case "$entry" in
      'status '*) rc="${entry#status }" ;;
      '?? '*) untracked=$(( untracked + 1 )) ;;
      *) change=$(( change + 1 )) ;;
    esac
  done < <([[ -z "$INDEX" ]] || export GIT_INDEX_FILE="$INDEX"
           g "$2" "$1" status --porcelain=v1 -z --untracked-files=all --ignore-submodules=dirty --no-renames 2>"$TMP/err"
           printf 'status %s\0' "$?")
  [[ "$rc" == 0 ]] || unread "$3" "git status: $(reason)"
  (( change > 0 )) && record WORK "$3" change "$change"
  (( untracked > 0 )) && record WORK "$3" untracked "$untracked"
}

# has_ref <git directory> <name>: a file there, or a ref in the reftable format,
# which keeps these in its table.
has_ref() {
  [[ -e "$1/$2" ]] && return 0
  [[ -d "$COMMON/reftable" ]] && g "$1" "$1" rev-parse -q --verify "$2" >/dev/null 2>&1
}
# operation <git directory> <where>
operation() {
  local gd="$1" what="" todo="" lock
  if   [[ -d "$gd/rebase-merge" ]]; then what=rebase
  elif [[ -e "$gd/rebase-apply/applying" ]]; then what=am
  elif [[ -d "$gd/rebase-apply" ]]; then what=rebase
  elif has_ref "$gd" MERGE_HEAD; then what=merge
  elif has_ref "$gd" CHERRY_PICK_HEAD; then what=cherry-pick
  elif has_ref "$gd" REVERT_HEAD; then what=revert
  elif [[ -e "$gd/sequencer/todo" ]]; then          # stopped between two commits
    what=cherry-pick
    IFS= read -r todo < "$gd/sequencer/todo"; [[ "$todo" == revert* ]] && what=revert
  elif [[ -e "$gd/BISECT_LOG" ]]; then what=bisect
  fi
  [[ -z "$what" ]] || record WORK "$2" operation "$what"
  for lock in index.lock HEAD.lock; do
    [[ ! -e "$gd/$lock" ]] || record WORK "$2" operation "$lock"
  done
}

# ignored <checkout> <git directory> <where>
ignored() {
  local f prefix=""
  local -a list=()
  [[ "$3" == . ]] || prefix="${1#"$ROOT/"}/"
  mapfile -d '' list < <(g "$2" "$1" ls-files -z --others --ignored --exclude-standard 2>"$TMP/err"; printf 'status %s\0' "$?")
  [[ "${list[${#list[@]} - 1]}" == 'status 0' ]] || unread "$3" "the ignored files: $(reason)"
  unset "list[${#list[@]} - 1]"
  for f in "${list[@]}"; do
    # A folder in this list is a repository of its own, judged as one.
    [[ "$f" != */ && "$1/$f" -nt "$TMP/since" ]] && record IGNORED "$prefix$f"
  done
}

# head_holds <git directory> <where>, after read_head: the commits of a detached
# HEAD; for a branch, where it is checked out.
declare -A CHECKED_OUT=()          # of the repository being judged: branch → where
head_holds() {
  if [[ -z "$HEAD_BRANCH" ]]; then commits "$1" "$2" '(detached)' HEAD
  else CHECKED_OUT[$HEAD_BRANCH]="$2"; fi
}

# judge_checkout <checkout> <git directory> <where>, after read_head
judge_checkout() {
  record HEAD "$3" "${HEAD_BRANCH:--}"
  files "$1" "$2" "$3"
  operation "$2" "$3"
  head_holds "$2" "$3"
  [[ -z "$SINCE" ]] || ignored "$1" "$2" "$3"
}

# ── One repository ───────────────────────────────────────────────────────────

# read_refs <git directory> <where> [<prefix>]: fills BRANCHES, OTHERS ("<name>
# <commit>", with no commit where it names something else), STASH, TRACKED (there
# are remote-tracking refs) and ORIGIN_HEAD; 1 where that is not all of them, and
# nothing can be told from it. git warns about a ref it cannot
# read, leaves it out and exits 0, so a warning counts; one about a
# remote-tracking ref (git 2.34 has one for an origin/HEAD whose branch is gone)
# does not, since without it no commit is taken for pushed.
read_refs() {
  local line name oid type peeled peeled_type rc=""
  BRANCHES=() OTHERS=() STASH="" TRACKED="" ORIGIN_HEAD=""
  while IFS=' ' read -r name oid type peeled peeled_type; do
    case "$name" in
      status) rc="$oid" ;;
      refs/heads/*) BRANCHES+=("${name#refs/heads/}") ;;
      refs/remotes/origin/HEAD) ORIGIN_HEAD=1 TRACKED=1 ;;
      refs/remotes/*) TRACKED=1 ;;
      refs/stash) STASH=1 ;;
      *) if   [[ "$type" == commit ]]; then OTHERS+=("$name $oid")
         elif [[ "$peeled_type" == commit ]]; then OTHERS+=("$name $peeled")
         else OTHERS+=("$name "); fi ;;
    esac
  done < <(g "$1" "$1" for-each-ref --format='%(refname) %(objectname) %(objecttype) %(*objectname) %(*objecttype)' \
             ${3+"$3"} 2>"$TMP/err"; printf 'status %s\n' "$?")
  # Not in git's words: where an object is gone, 2.54 prints stray bytes here, or
  # crashes and loses the part of the list it had.
  [[ "$rc" == 0 ]] || { unread "$2" "its refs: git could not list them all"; return 1; }
  while IFS= read -r line; do
    [[ "$line" == *refs/remotes/* ]] || { unread "$2" "its refs: $line"; return 0; }
  done < "$TMP/err"
}

# others <git directory> <where>: what the refs of OTHERS alone hold, in one
# record: a clone can bring thousands of tags, too many for a git each. One that
# names no commit is counted too, since nothing says that a remote has it.
others() {
  local entry n rc
  local -a lost=() names=()
  local -A unpushed=()
  (( ${#OTHERS[@]} > 0 )) || return 0
  mapfile -t lost < <(printf '%s\n' "${OTHERS[@]%% *}" | g "$1" "$1" rev-list --stdin --not --remotes 2>"$TMP/err"; printf 'status %s\n' "$?")
  n=$(( ${#lost[@]} - 1 )); rc="${lost[n]}"; unset "lost[n]"
  [[ "$rc" == 'status 0' ]] || { unread "$2" "${OTHERS[0]%% *} and other refs: $(reason)"; return; }
  for entry in "${lost[@]}"; do unpushed[$entry]=1; done
  for entry in "${OTHERS[@]}"; do
    if [[ "$entry" == *' ' ]]; then n=$(( n + 1 )); names+=("${entry% }")
    elif [[ -n "${unpushed[${entry##* }]:-}" ]]; then names+=("${entry%% *}"); fi
  done
  (( n > 0 )) || return 0
  entry="${names[0]}"
  (( ${#names[@]} > 1 )) && entry+=" and $(( ${#names[@]} - 1 )) more"
  record WORK "$2" commits "$entry: $n"
}

# judge_refs <git directory> <where>, after every checkout of the repository
judge_refs() {
  local default="" b n
  read_refs "$1" "$2" || return
  if [[ -n "$STASH" ]]; then
    # `git stash list` reads the log alone, and shows nothing where that is gone.
    n="$(g "$1" "$1" rev-list -g --count refs/stash -- 2>/dev/null)" || n=1
    record WORK "$2" stash "$(( n > 0 ? n : 1 ))"
  fi
  if [[ -n "$ORIGIN_HEAD" ]]; then
    default="$(g "$1" "$1" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)"
    [[ "$default" == refs/remotes/origin/* ]] && default="${default#refs/remotes/origin/}" || default=""
  fi
  # A repository inside that has nothing of a remote needs no default branch: all
  # its commits count.
  [[ -n "$default" || ( "$2" != . && -z "$TRACKED" ) ]] || unread "$2" "origin/HEAD is not set"
  for b in "${BRANCHES[@]}"; do
    [[ -z "$default" || "$b" == "$default" ]] || record WORK "${CHECKED_OUT[$b]:-$2}" branch "$b"
    commits "$1" "${CHECKED_OUT[$b]:-$2}" "$b" "refs/heads/$b"
  done
  others "$1" "$2"
}

# judge_linked <git directory> <where> [<checkout>]: a linked worktree, or what
# the repository still has of one whose folder is not there.
judge_linked() {
  read_head "$1" || { unread "$2" "$(reason)"; return; }
  if [[ -n "${3:-}" ]]; then judge_checkout "$3" "$1" "$2"; else head_holds "$1" "$2"; fi
  # Its own refs, which the repository does not list.
  read_refs "$1" "$2" refs/worktree/ && others "$1" "$2"
}

# judge_repository <its git directory>: with all its checkouts.
COMMON=""                          # the git directory of the repository being judged
judge_repository() {
  local i where main="" gd path w
  local -A known=()
  COMMON="$1" CHECKED_OUT=()
  for i in "${!CO_DIR[@]}"; do
    [[ -z "$main" && "${CO_GIT[i]}" == "$1" ]] && main="$i"
  done
  if [[ -n "$main" ]]; then where_of "${CO_DIR[main]}" where; else where_of "$1" where; fi
  read_head "$1" || { unread "$where" "$(reason)"; return; }
  if [[ -n "$main" ]]; then judge_checkout "${CO_DIR[main]}" "$1" "$where"; else head_holds "$1" "$where"; fi
  for i in "${!CO_DIR[@]}"; do
    [[ "${CO_COMMON[i]}" == "$1" && "$i" != "$main" ]] || continue
    known[${CO_GIT[i]}]=1
    where_of "${CO_DIR[i]}" w
    judge_linked "${CO_GIT[i]}" "$w" "${CO_DIR[i]}"
  done
  for gd in "$1"/worktrees/*/; do
    gd="${gd%/}"
    [[ -d "$gd" && -z "${known[$gd]:-}" ]] || continue
    # None of the checkouts found is this one: its folder was removed, or lies
    # where it cannot be seen from here.
    w="$where"
    if ! path_in "$gd/gitdir" "$gd" path; then unread "$where" "the linked worktree ${gd##*/}: its folder is not recorded"
    elif path="${path%/.git}"; ! inside "$path"; then unread "$where" "a linked worktree outside this folder: $path"
    else
      where_of "$path" w
      [[ ! -e "$path" ]] || unread "$w" "its .git does not name the linked worktree it is recorded as"
    fi
    judge_linked "$gd" "$w"
  done
  judge_refs "$1" "$where"
}

# ── The whole folder ─────────────────────────────────────────────────────────

SINCE=""
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  ''|-*) usage >&2; exit 1 ;;
esac
if (( $# > 1 )); then
  [[ $# == 3 && "$2" == --ignored-since && "$3" =~ ^[1-9][0-9]{0,10}$ ]] || { usage >&2; exit 1; }
  SINCE="$3"
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-judge.XXXXXX")" || { printf 'copy-judge: cannot make a private directory\n' >&2; exit 1; }
trap 'rm -rf "${TMP:?}"' EXIT
if [[ -n "$SINCE" ]]; then         # a file of that time, for -nt; touch -t reads local time
  export TZ=UTC0
  printf -v SINCE '%(%Y%m%d%H%M.%S)T' "$SINCE"
  touch -t "$SINCE" "$TMP/since" || { printf 'copy-judge: cannot set a time to compare with\n' >&2; exit 1; }
fi

physical "$1" ROOT || { unread . "no such folder, or it may not be entered"; finish; }
# A copy's own .git is a directory; a file would name a git directory elsewhere.
[[ -d "$ROOT/.git" && ! -L "$ROOT/.git" ]] || { unread . "it has no .git directory"; finish; }
survey || finish

CO_DIR=() CO_GIT=() CO_COMMON=()   # each checkout: folder, git directory, its repository's
REPOSITORIES=()                    # each repository's git directory, once
declare -A SEEN=()
where="" gd="" common=""           # set through their names
for dir in "${CHECKOUTS[@]}"; do
  where_of "$dir" where
  if ! git_dir_of "$dir" gd || ! common_dir_of "$gd" common; then
    unread "$where" "its .git names no git directory that is there"; continue
  fi
  if ! inside "$gd" || ! inside "$common"; then
    unread "$where" "its git directory lies outside this folder: $gd"; continue
  fi
  CO_DIR+=("$dir") CO_GIT+=("$gd") CO_COMMON+=("$common")
  [[ -n "${SEEN[$common]:-}" ]] || { SEEN[$common]=1; REPOSITORIES+=("$common"); }
done
for gd in "${GIT_DIRS[@]}"; do
  [[ -n "${SEEN[$gd]:-}" ]] || { SEEN[$gd]=1; REPOSITORIES+=("$gd"); }
done
for common in "${REPOSITORIES[@]}"; do judge_repository "$common"; done
finish
