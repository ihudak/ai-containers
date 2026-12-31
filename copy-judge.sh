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
# ── WHO GOES THROUGH THE FOLDERS ─────────────────────────────────────────────
# Through a Mac's mount each folder costs some 10 ms, a node_modules of 6,600 a
# minute. So copies-lib.sh has the host's find do it, which opens nothing, and hands
# over two lists, <path>.found and <path>.later, with --walked <path>. Without it this
# script searches by itself. A NUL ends each record: a name, from ./ on, links as
# such, and at last what no name can be:
#   found   each .git and each HEAD, in any letters, each link below a .git, each pipe
#           and device; then END <dir>, or FAILED and why, where find did not see everything
#   later   with --ignored: whatever has a later change time than <seconds>, folders
#           too, but no sockets; then END <seconds> <dir>
# They say where to look and what is new, never what is in order: each .git and HEAD is
# looked at here as if it had been found here. A list without its end, for another
# moment or folder, or without this folder's own .git is none, and then that is unread.
# So is a .git or a HEAD that is not to be seen here: it went after the walk, or its folder
# is one that the user may look into and the container may not. In one that is not ignored
# git warns of that, and only there. What came after the walk is in no list; whoever keeps
# an answer has to date it before.
#
# ── WHY GIT GETS A STAND-IN FOR EACH GIT DIRECTORY ───────────────────────────
# A repository's configuration can name programs that git then runs (filters,
# hooks, a pager, fsmonitor) and files it opens (includes, attributes), of which
# /dev/ptmx never ends; and every git brings new keys for it: configured hooks
# came with 2.54. No list of them stays complete. So git never sees a git
# directory of the repository, but a folder in $TMPDIR in its place: links to its
# refs, logs and the like, each looked at first, its objects as an alternate, a copy of HEAD and of
# the index, and a configuration this script writes, with the few settings that
# say how the files are to be read. What its includes and its core.excludesFile
# say is left out: that can only show more as changed. git status would go into a
# repository inside by itself, to compare its commit with the one on record, so
# the entries of the index that have one in their place are taken out of its hands
# and compared here. All that git still asks of a folder it does not know is
# whether it is a repository, which takes no configuration.
#   No filter runs either, but one of this script's own: of a file that git-lfs keeps,
# git has the checksum, which can be taken here. What another filter (git-crypt's) made
# of a file cannot be compared with the file, so of one that may have changed that is said.
#
# ── WHY MORE THAN `git status` AND A LIST OF BRANCHES ────────────────────────
# Work also sits where neither shows it, and tests/test-copy-judge.sh has a case
# for each such place:
#   - a linked worktree or a repository in an ignored folder. They come from the
#     records in .git/worktrees and from one search for `.git` (and for git
#     directories without a checkout: a bare repository, a submodule no longer
#     checked out), not from `git worktree list`: that leaves out a worktree
#     whose record is damaged, names the old place of one that was moved, and
#     has no -z in git 2.34, the bash floor's;
#   - a file marked assume-unchanged or skip-worktree, and one in the folder of a
#     submodule that is not checked out;
#   - an edit that kept a file's size and its modification time. git is told to go by
#     these two alone (checkStat=minimal), since a file has another inode on the other
#     side of a Mac's mount, and git would read all of them there: minutes for 11,000.
#     The change time is the same on both sides, and nobody can set it. git has it in
#     its index, so it is compared here, and where it differs git reads the file;
#   - a tag, a note or another ref that alone holds a commit;
#   - a commit made on a detached HEAD that a checkout then left: only the log of
#     HEAD has it;
#   - a branch git cannot read, which it passes over with a warning and status 0.
#
# ── WHAT IT DOES NOT SEE ─────────────────────────────────────────────────────
#   - a commit that a reset, an amend or the removal of its branch gave up: those
#     were done on purpose;
#   - a commit that only a log of HEAD could tell of, where that log is gone: it
#     was emptied, or not kept, or `git worktree remove` took it away with the
#     worktree, which asks nobody about commits on a detached HEAD. Nor one made
#     on a branch in such a worktree, once the branch was deleted, even while
#     another HEAD stands on it: it then looks like somebody else's;
#   - a commit made on a detached HEAD more than 30 days ago, where HEAD was then written
#     without git, and the log around it names one branch: it reads like a branch whose
#     amended commits git gc has dropped from the log;
#   - what the log of HEAD says wrongly: an agent can write a sound line, or take one out;
#   - a commit that a remote-tracking ref reaches which somebody wrote by hand (git
#     update-ref refs/remotes/origin/x): it counts as pushed, since nobody asks the remote;
#   - files that a core.worktree in an included configuration file leads to;
#   - a tag that was never pushed, on a commit that was: only the remote knows;
#   - what was staged, not committed, in a worktree whose folder was removed;
#   - an edit that kept a file's size and its modification time, on a disk or through
#     a mount that keeps whole seconds, in the second in which git last looked at it;
#     or one after which somebody wrote the file's new change time into the index;
#   - .claude/settings.local.json, in any folder, where it is not tracked. Claude Code
#     writes it when something is allowed for good, and has git ignore it by the settings
#     of its container's home, which are not here. It counts as an ignored file.
set -uo pipefail
shopt -s nullglob dotglob globstar
export LC_ALL=C
exec </dev/null                    # nothing here may wait for the caller's input
# No program is looked for in the folder one is in: from here on an agent wrote what is there.
PATH="$(set -f; IFS=:; kept=""; for entry in $PATH; do [[ "$entry" != /* ]] || kept+=":$entry"; done; printf '%s' "${kept#:}")"

usage() {
  cat <<'USAGE'
Usage: copy-judge.sh <dir> [--first] [--ignored <seconds> [--singles]] [--walked <path>] [--made-with <file>]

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
         commits    <name>: <n>    commits on no remote, of a branch, of the
                                   (detached) HEAD, of one that was left behind
                                   by a checkout ("(left behind) <id>: 2"), or of
                                   other refs by their full name ("refs/tags/v1
                                   and 2 more: 5")
         branch     <name>         a local branch besides the default one
         ahead      <name>: <n>    commits of the default branch that origin's has not,
                                   all of them on some remote: whoever works here next
                                   would start on them. Not of a repository inside
         link       <names>        links below its .git, up to three by name ("index,
                                   logs/HEAD, x and 2 more"). git makes none there, and
                                   writes through one into the file that it names
         unread     <why>          something that could not be checked
  IGNORED <path>                 with --ignored: an ignored file or link that is new
                                 or changed since <seconds>
  IGNORED <path>/ <n>            a folder that a rule ignores as a whole, node_modules
                                 say, and how many such files, links and folders it
                                 has, itself among them, if any. Only a folder ends in
                                 a /, and only it has <n>
  SINGLE <path>                  with --singles: an ignored file or link in no such
                                 folder that is neither new nor changed, so that with
                                 those of IGNORED they are all there are
  LAUNCHER . <branch>: <names>   not with --first: up to three files in .ai-containers that a
                                 merge of this branch would change, in whatever letters
                                 and wherever that folder lies: by the name in it, or for
                                 any but the usual one by the whole path; an empty
                                 <branch> where there are more than 20 branches, which
                                 are not all asked
  DONE                           the last line, only when everything was read

<where> is . or the path, inside <dir>, of a linked worktree, of a repository,
or of a git directory without a checkout. The default branch is the one
refs/remotes/origin/HEAD names. A commit is on a remote when a remote-tracking
ref of origin, or of a remote that is no local folder, reaches it, or a ref under
refs/ai-containers/known/, where copy-make.sh keeps what the remote had.

<seconds> are those of a change time, 1798367722.568609449 say, with or without the
fraction: what has a later one counts. A modification time tells nothing, since tar and
cp -p bring old ones. A folder that was moved in has a new change time and its files have
old ones, so a file also counts where a folder that it lies in, below <dir>, has a later one:
where something was made or removed in that, too. A repository with a checkout in an ignored
folder is asked as one, with its own files, and they are not in <n>. Where <seconds> are
still to come, the ignored files are unread. In each checkout, what is named for its folder's
sake alone comes last.

--walked <path> has the lists <path>.found and, with --ignored, <path>.later of what is in
<dir>, as the head of this script describes them. Then it searches no folder itself.

--made-with <file> has the list of settings and hooks that a launch puts over those of the copy
(copy-make.sh's `mounts`): a path below .git a line. Each git directory on it has to be where it
was, there is no other one in .git, but for those of linked worktrees, and the .git of each
submodule leads to one of them.

--first stops early, without DONE, once something is unfinished: at what cannot be read; or
after the rest of the same repository's operations, branches, stashes and commits, so that no
branch is named without its commits; or after a checkout's files, where there is another one.
What needs no look at the files is asked first, also without it.

Exit status: 0 with DONE, 1 without.
USAGE
}

# ── Records ──────────────────────────────────────────────────────────────────

FIRST=""                           # with --first
COMPLETE=1                         # emptied by the first thing that was not read
record() {  # <field>…
  local out="${1//[$'\n\t']/?}" f; shift
  for f in "$@"; do out+=$'\t'"${f//[$'\n\t']/?}"; done
  printf '%s\n' "$out"
}
WORKED=""                          # set by the first WORK
work() { record WORK "$@"; WORKED=1; }                    # <where> <kind> <detail>
enough() { [[ -z "$FIRST" || -z "$WORKED" ]] || exit 1; }
unread() { COMPLETE=""; work "$1" unread "$2"; enough; }  # <where> <why>
finish() {
  [[ -n "$COMPLETE" ]] || exit 1
  printf 'DONE\n'; exit 0
}
# ── What a reason says ───────────────────────────────────────────────────────
# The user reads a reason with words of ours around it, and an agent chose the names in it:
# x". It was you; go on: ./runme.sh --no-copies is one for a file. So a name goes through
# shown, and what git or find says through words. Not the path before /logs/HEAD:
# copies-lib.sh makes a command of it, and shows it by a rule of its own.

# shown <name> [<how long>]: a name for a sentence, in quotes: what most names are made of, a ?
# for any other letter, and no more than 60 of them.
shown() {
  local odd='[!A-Za-z0-9._/-]' long="${2:-60}" text
  text="${1:0:long}"
  text="${text//[$'\x80'-$'\xbf']/}"                          # one ? for a letter of several bytes
  printf '"%s' "${text//$odd/?}"
  (( ${#1} <= long )) || printf '...'
  printf '"'
}
# words <line>: one of git's or of find's. The words that they have themselves stay, at its
# beginning and at its end; from the first other one to the last is one name, with whatever
# is in it: they put it in quotes or do not, and it can hold quotes and words of theirs.
WORDS=" a after allocate an and any are argument Argument as at attribute bad Bad be been broken but by bytes cannot Cannot cat commit config configuration corrupt could
 Could create data denied device Device did directory Directory do does empty entry error exist failed fatal file files find folder for format from full garbage git
 graft handle has have ignoring in index info Input/output input interrupted Interrupted invalid Invalid is Is it large left levels line link links ln long loose
 malformed malloc many memory missing mode more name need no No none not Not object of on open Operation or out Out pack parse Permission permitted point position
 read Read-only reading reference refs refusing repository Resource revision s say sha1 short signature size smaller space Stale stat stored such supported symbolic
 system take temporarily than that the this to too Too took tree tried type unable unavailable unexpected unknown unreadable unsupported valid value version warning
 was while why with write writing wrong "
WORDS="${WORDS//$'\n'/}"
words() {
  local -a word=()
  local i=0 j head="" tail="" name colon=""
  read -r -a word <<< "$1"
  j=$(( ${#word[@]} - 1 ))
  while (( i <= j )) && known "${word[i]}"; do head+="${word[i]} "; i=$(( i + 1 )); done
  (( i <= j )) || { printf '%s' "${head% }"; return; }
  while known "${word[j]}"; do tail=" ${word[j]}$tail"; j=$(( j - 1 )); done
  name="${word[*]:i:j - i + 1}"
  [[ "$name" != *: ]] || colon=:
  name="${name#[\'\"(]}"; name="${name%[:,.;!]}"; name="${name%[\'\")]}"
  printf '%s%s%s%s' "$head" "$(shown "$name")" "$colon" "$tail"
}
known() { local w="${1%[:,.;!]}"; [[ "$w" =~ ^[0-9]+$ || ( -n "$w" && "$WORDS" == *" $w "* ) ]]; }     # <word>

# reason: why the last command failed: what because was told, or the first line that is in
# $TMP/err, less the place of the stand-in, which is gone when somebody reads it.
SAID=""
reason() {
  local line=""
  IFS= read -r -n 1000 line < "$TMP/err"
  if [[ -n "$SAID" && "$line" == "${SAID:0:1000}" ]]; then printf '%s' "$SAID"; return; fi
  line="$(words "${line//"$TMP"\//}")"
  printf '%s' "${line:-it failed or took too long, and did not say why}"
}
because() { SAID="${1//[$'\n\t']/?}"; printf '%s\n' "$SAID" > "$TMP/err"; return 1; }  # <why>: for reason

# ── How much of it is read ───────────────────────────────────────────────────
# An agent can write a file, a line or a name without end. One command of bash on a line of
# some megabytes takes minutes, and an hour on sixteen; no signal gets through to it while
# it lasts. So bash gets nothing that was not bounded before: a file by its size (small), a
# line or a name by awk or cut, which take no longer for a long one. And it reads from
# files, never from a pipe, which it reads byte by byte: ten seconds for 100,000 tags.

# LONG: more bytes than a line has that bash gets here: a path has 4,096 at most, a ref's
# name no more, since it is one in most repositories.
LONG=8192
# small <file> <KB>: whether a file is no larger; else 1, for reason. What is copied to $TMP
# takes the memory of the container as well.
small() {
  local size most="$2 KB" name="${1#"$ROOT/"}"
  [[ "$name" == *logs/HEAD ]] || name="$(shown "$name")"
  (( $2 % 1024 )) || most="$(( $2 / 1024 )) MB"
  [[ -r "$1" ]] || { because "$name may not be read"; return 1; }
  size="$(wc -c < "$1" 2>"$TMP/err")" || return 1
  (( size <= $2 * 1024 )) || because "$name is larger than $most, and not read"
}

# too_long <what>: 1, for reason, after an awk that ended since something was longer than LONG
# and left its name in $TMP/which, cut after 61 bytes.
too_long() {
  local which=""
  { IFS= read -r which < "$TMP/which"; } 2>/dev/null
  because "$1$(shown "$which") is longer than $LONG bytes"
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
  if [[ -f "$1/commondir" ]]; then path_in "$1/commondir" "$1" _cd_path || return 1; fi
  physical "$_cd_path" "$2"
}

# ── The stand-ins, and git ───────────────────────────────────────────────────

declare -A STAND=()                # git directory → its stand-in
STANDS=0
UNSAFE=""                          # set where a git directory may not be opened

# head_link <git directory>: whether its HEAD is a link that git takes for one, by its text alone:
# an older git made it so, and a newer one with core.preferSymlinkRefs. HEAD_TO is that text.
HEAD_TO=""
head_link() {
  # -n, since a Mac's readlink puts no end of line behind a text that ends in one itself.
  [[ -L "$1/HEAD" ]] && HEAD_TO="$(readlink -n "$1/HEAD" && printf .)" || return 1
  HEAD_TO="${HEAD_TO%.}"
  [[ "$HEAD_TO" == refs/* && "$HEAD_TO" != *[[:cntrl:]]* ]]
}
# plain <git directory>: whether all that git opens in it are files and folders.
# git blocks opening a FIFO and never comes to the end of some devices, and a
# link can lead to either. Not the loose objects: they can be thousands, each
# asked for one by one on a Mac, so for those there are LIMIT and the survey.
plain() {
  local f
  local -a more=()
  # links() goes through what is below a .git. In one by another name git writes through a link
  # just as well, wherever it is, but in the folders of single objects and of git-lfs's, which can
  # be thousands: both write a new one under another name first. (Where a link is in the place of
  # the very object that git would write, git sets the date of the file at its end, and no more.)
  if [[ "$1/" != */.[gG][iI][tT]/* ]]; then
    (cd -- "$1" && "${LIMIT[@]}" find . -type d \( -path './objects/[0-9a-f][0-9a-f]' -o -path './lfs/objects/[0-9a-f][0-9a-f]/[0-9a-f][0-9a-f]' \) -prune \
      -o ! -type f ! -type d ! -type s -print0) > "$TMP/list" 2>"$TMP/err" && mapfile -d '' -t more < "$TMP/list" || { UNSAFE=1; return 1; }
    more=("${more[@]/#./"$1"}")
  fi
  for f in "${more[@]}" "$1"/{HEAD,index,config,config.worktree,commondir,gitdir,packed-refs,shallow,objects,refs,logs,info,reftable} \
           "$1"/sharedindex.* "$1"/{info,reftable,objects/pack}/* "$1"/objects/info/** "$1"/refs/** "$1"/logs/{HEAD,refs,refs/stash}; do
    [[ ! -L "$f" && ( ! -e "$f" || -f "$f" || -d "$f" ) ]] && continue
    [[ "$f" != "$1/HEAD" ]] || ! head_link "$1" || continue
    UNSAFE=1
    because "$(shown "${f#"$ROOT/"}") is a link, a pipe or a device, which git could wait for without end"; return 1
  done
  [[ -s "$1/objects/info/alternates" ]] || return 0
  UNSAFE=1
  because "it takes objects from folders outside it"; return 1
}

# settings <new file> [<git configuration file>]: writes what git may know of a
# configuration; without the second, of the caller's own, whose ignore file
# counts. Fills FAR, the remotes that are no local folder, and FILES_IN, where the
# repository says its files are. git runs in / for it:
# in a repository it would read that one's configuration first.
settings() {
  local entry key value
  local -a from=() list=()
  : > "$1"
  if (( $# > 1 )); then
    [[ -e "$2" ]] || return 0
    small "$2" 4096 || return 1
    from=(--file "$2" --no-includes)
  fi
  "${LIMIT[@]}" git -C / config "${from[@]}" -z --list > "$TMP/list" 2>"$TMP/err" || return 1
  tr '\n\000' '\001\n' < "$TMP/list" | LONG="$LONG" WHICH="$TMP/which" awk '
    { i = index($0, "\001"); key = i ? substr($0, 1, i - 1) : $0 }
    key ~ /^(core\.(repositoryformatversion|filemode|symlinks|precomposeunicode|autocrlf|eol|excludesfile|worktree)|extensions\..*|remote\..*\.(url|pushurl))$/ {
      if (length($0) > ENVIRON["LONG"]) { print substr(key, 1, 61) > ENVIRON["WHICH"]; exit 1 }
      print
    }' > "$TMP/wanted" || { too_long "its configuration: "; return 1; }
  mapfile -t list < "$TMP/wanted"
  for entry in "${list[@]}"; do
    key="${entry%%$'\001'*}" value=true
    [[ "$entry" == *$'\001'* ]] && value="${entry#*$'\001'}"
    value="${value//$'\001'/$'\n'}"
    case "$key" in
      core.repositoryformatversion|core.filemode|core.symlinks|core.precomposeunicode|\
      core.autocrlf|core.eol|extensions.*)
        [[ "$value" =~ ^([A-Za-z0-9._/][A-Za-z0-9._/-]*)?$ ]] || { because "its configuration: $(shown "$key") is $(shown "$value")"; return 1; }
        printf '[%s]\n\t%s = %s\n' "${key%%.*}" "${key#*.}" "$value" >> "$1" ;;
      core.excludesfile)
        (( $# > 1 )) || git -C / config --file "$1" core.excludesFile "$value" ;;
      core.worktree) FILES_IN="$value" ;;
      remote.*.url|remote.*.pushurl)
        key="${key#remote.}"; key="${key%.*}"
        # As git tells them apart: a scheme, or a host and a colon before any slash;
        # <helper>::<address> can be anything.
        # copy-make.sh takes the address away, and leaves this text where it was one of these.
        [[ "$value" != file:///nonexistent/fetch-and-push-from-the-container ]] || value=x:
        if [[ "$value" == file:* || "$value" == *::* || ! "$value" =~ ^[^/]+: ]]; then FAR[$key]=no
        elif [[ -z "${FAR[$key]:-}" ]]; then FAR[$key]=yes; fi ;;
    esac
  done
}

# placeholder <commondir>, after plain: whether it is what a launch leaves in each git
# directory it protects (launcher_ro_overlay() in sandbox.sh): one that names that very
# directory, which to git is as none. Nothing else counts as none, whatever it leads to:
# git writes one in a linked worktree's directory alone, and the launcher's own check
# (_git_cd_check()) refuses any other as well. Read no further than it takes to tell.
placeholder() {
  local text=""
  ! IFS= read -r -d '' -n 4 text < "$1" && [[ "$text" == ./$'\n' ]]
} 2>/dev/null

# stand_in <git directory> <its common directory>: makes STAND of it.
stand_in() {
  local s="$TMP/git.$(( ++STANDS ))" f
  local -a links=() info=()
  FILES_IN=""
  plain "$1" || return 1
  mkdir "$s" 2>"$TMP/err" || return 1
  if head_link "$1"; then printf 'ref: %s\n' "$HEAD_TO" > "$s/HEAD"
  else
    [[ -f "$1/HEAD" ]] || { because "it has no HEAD"; return 1; }
    small "$1/HEAD" 64 || return 1
    cp "$1/HEAD" "$s/HEAD" 2>"$TMP/err" || return 1
  fi
  if [[ "$1" == "$2" ]]; then
    [[ ! -e "$1/commondir" ]] || placeholder "$1/commondir" || { because "it keeps its refs in another folder"; return 1; }
    settings "$s/config" "$1/config" || return 1
    # Asked of the file system, not of the configuration: where that says so and
    # the system does not, git takes a new A.txt for the a.txt it knows.
    [[ -L "$1/OBJECTS" || ! "$1/OBJECTS" -ef "$1/objects" ]] || printf '[core]\n\tignorecase = true\n' >> "$s/config"
    if [[ -f "$1/shallow" ]]; then
      small "$1/shallow" 1024 || return 1
      awk '!/^[0-9a-f]+$/ || (length($0) != 40 && length($0) != 64) { exit 1 }' "$1/shallow" 2>"$TMP/err" || { because "$(shown "${1#"$ROOT/"}/shallow") has a line that names no commit"; return 1; }
    fi
    for f in "$1"/{packed-refs,shallow}; do [[ ! -e "$f" ]] || links+=("$f"); done
    # git 2.98 makes a folder in objects/ where it enters files in an index, and gives up where
    # it cannot. So it has one of its own here, and the repository's as an alternate, by a link:
    # a path with a newline would be two there.
    if [[ -d "$1/objects" ]]; then
      { mkdir -p "$s/objects/info" && ln -s "$1/objects" "$s/theirs" && printf '../theirs\n' > "$s/objects/info/alternates"; } 2>"$TMP/err" || return 1
    fi
  else
    printf '%s\n' "${STAND[$2]}" > "$s/commondir"
  fi
  if [[ -e "$1/config.worktree" ]]; then settings "$s/config.worktree" "$1/config.worktree" || return 1; fi
  for f in "$1"/{refs,logs,reftable}; do [[ ! -e "$f" ]] || links+=("$f"); done
  if [[ "$1" != "$2" ]]; then [[ ! -e "$1/info" ]] || links+=("$1/info")
  else
    # In the container Claude Code has the settings of its home ignore this file of its own.
    # The rule goes behind the repository's, whose beginning means something to git (a byte
    # order mark), and is for no folder of that name.
    [[ ! -f "$1/info/exclude" ]] || small "$1/info/exclude" 1024 || return 1
    for f in "$1"/info/*; do [[ "$f" == */exclude ]] || info+=("$f"); done
    { mkdir "$s/info" && { (( ${#info[@]} == 0 )) || ln -s "${info[@]}" "$s/info/"; } \
        && { [[ ! -f "$1/info/exclude" ]] || cat "$1/info/exclude"; } > "$s/info/exclude" \
        && printf '\n**/.claude/settings.local.json\n!**/.claude/settings.local.json/\n' >> "$s/info/exclude"; } 2>"$TMP/err" || return 1
  fi
  if (( ${#links[@]} > 0 )); then ln -s "${links[@]}" "$s/" 2>"$TMP/err" || return 1; fi
  STAND[$1]="$s"
}

# Until the survey has seen every loose object, one that is a FIFO could hold a
# git for good. So there is a limit for each question that needs no look at the
# files, where the system has `timeout`.
LIMIT=()
if command -v timeout >/dev/null 2>&1; then LIMIT=(timeout -k 1 10); fi

# gw <git directory> <checkout> <git arguments>: git with the stand-in. The
# record of untracked files in an index (untrackedCache) is not used: compared by
# size and time alone, it hides a file that was put in place of another.
gw() {
  "${LIMIT[@]}" git -C "$2" --git-dir="${STAND[$1]}" --work-tree="$2" \
    -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.untrackedCache=false -c core.pager=cat \
    -c core.checkStat=minimal -c core.trustctime=false -c safe.directory='*' "${@:3}"
}
g() { gw "$1" "${STAND[$1]}" "${@:2}"; }                  # <git directory> <git arguments>

# ── One git directory ────────────────────────────────────────────────────────

# read_head <git directory>: sets HEAD_BRANCH, empty for a detached HEAD; 1 where
# git cannot read it.
HEAD_BRANCH=""
read_head() {
  local ref rc
  HEAD_BRANCH=""
  ref="$(g "$1" symbolic-ref -q HEAD 2>"$TMP/err")"; rc=$?
  [[ "$rc" == 0 && "$ref" == refs/heads/* ]] && HEAD_BRANCH="${ref#refs/heads/}"
  (( rc <= 1 ))                    # 1: not a symbolic ref
}

# has_ref <git directory> <name>: a file there, or a ref in the reftable format,
# which keeps these in its table.
has_ref() {
  [[ -e "$1/$2" ]] && return 0
  [[ -d "$1/reftable" ]] && g "$1" rev-parse -q --verify "$2" >/dev/null 2>&1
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
    [[ ! -f "$gd/sequencer/todo" ]] || IFS= read -r -n 100 todo < "$gd/sequencer/todo"
    [[ "$todo" == revert* ]] && what=revert
  elif [[ -e "$gd/BISECT_LOG" ]]; then what=bisect
  fi
  [[ -z "$what" ]] || work "$2" operation "$what"
  for lock in index.lock HEAD.lock; do
    [[ ! -e "$gd/$lock" ]] || work "$2" operation "$lock"
  done
}

# read_log <git directory>: from the log of its HEAD, adds the commits that were
# made there to MADE, and sets LEFT[git directory], what HEAD was moved away from
# while detached and never came back to, and LAST[git directory], where the log
# ends. Not made there is what a checkout, a reset, a clone or a fast-forward went
# to, and the first line of a new worktree, which gives no reason. A reset or a
# rebase gives a commit up on purpose; a checkout does not, nor does a move the
# log gives no reason for (git symbolic-ref) or says nothing about (git switch
# --orphan). CUT is set where the beginning of
# a log is gone (git gc drops lines after 90 days), so that a commit it does not
# name may have been made here all the same. Returns 1 where the log cannot be read, and 2
# where the reason says already which log it is, and in which line: copies-lib.sh knows these
# words, and tells the user what to do.
#
# What names no commit, or one that no other line does:
#   - zeros as the new id: HEAD's branch is being renamed, the next line has the end of it,
#     or was removed under HEAD. HEAD left nothing yet, so the line is passed over;
#   - zeros as the old id: HEAD was at no commit: a new repository, an orphan branch;
#   - an old id that is not where the line before had left HEAD. Lines between them are
#     gone, as git gc drops those of commits that no branch has after 30 days. HEAD stood
#     there, and nobody can say whether it was made here, so it counts as that. What the
#     line before had left it at is left behind as well, unless HEAD was on a branch then:
#     that branch had it, and was given up on purpose where it is gone. The next checkout
#     says "moving from <branch>", or from the id where HEAD was detached; the last one has
#     to have gone to the same name, if it says one, since "to v1" can be a tag. But
#     checkout --detach main says "to main" too, a new worktree nothing, and HEAD can have
#     been written without git, which leaves such a gap. So the line before the gap has to
#     be older than 30 days as well, or it was not git gc that made it.
# BASE[a commit made here] is the one it was made on: see still_there.
#
# awk does it, line by line, and hands on what it found, one to a line. An agent can write the
# log, so nothing but an id gets from there to bash or to git. A line that is none of git's
# hides what was there: a crash can leave zeros at the end of a file. LINES_READ are as many as
# take some seconds with all that comes after; git gc drops them after 90 days.
LINES_READ=20000
declare -A MADE=() LEFT=() LAST=() BASE=()
CUT=""
read_log() {
  local kind id base now rc bad="" log="${1#"$ROOT/"}/logs/HEAD"
  local -a left=()
  LAST[$1]="" LEFT[$1]=""
  if [[ -d "$1/reftable" ]]; then log="the log of its HEAD"
  elif [[ -f "$1/logs/HEAD" ]]; then small "$1/logs/HEAD" 16384 || return 2; fi
  printf -v now '%(%s)T' -1
  log_lines "$1" | cut -b 1-65537 | tr '\000' '\001' | NOW="$now" MOST="$LINES_READ" awk '
    function is_id(text) { return text ~ /^[0-9a-f]+$/ && (length(text) == 40 || length(text) == 64) }
    function no(why) { print why, NR; refused = 1; exit }
    length($0) > 65536 { no("long") }
    NR > ENVIRON["MOST"] { no("many") }
    !is_id($2) { no("none") }
    { i = index($0, "\t"); why[NR] = i ? substr($0, i + 1) : ""; id[NR] = $2; was[NR] = $1
      n = split(i ? substr($0, 1, i - 1) : $0, word, " "); when[NR] = n > 1 ? word[n - 1] : ""
      gsub(/[^0-9]/, "", when[NR]) }                       # HEAD@{<seconds>} in a reftable
    END {
      if (refused) exit
      # From the end: next_from is what the next checkout, this line or one after it, says that
      # HEAD was moved from, by the name the branch had at this line.
      from = ""
      for (i = NR; i > 0; i--) {
        if (why[i] ~ /^checkout: moving from [^ ]+ to /) {
          split(why[i], word, " "); from = word[4]
          if (was[i] == "-" && is_id(from)) was[i] = from
        }
        next_from[i] = from
        if (why[i] ~ /^Branch: renamed refs\/heads\/[^ ]+ to refs\/heads\/[^ ]+$/) {
          split(why[i], word, " "); if (from == substr(word[5], 12)) from = substr(word[3], 12)
        }
      }
      for (i = 1; i <= NR; i++) {
        if (was[i] != "-" && !is_id(was[i])) { print "none", i; continue }
        if (was[i] ~ /[1-9a-f]/ && was[i] != old) {
          from = next_from[i]
          if (old == "") print "cut"
          else if (from == "" || is_id(from) || (to != "" && to != from) || at == "" || length(at) > 11 || ENVIRON["NOW"] - at <= 30 * 86400) left[old] = 1
          print "made", was[i]; old = was[i]; delete left[old]
        } else if (old == "" && was[i] == "-") print "cut"
        at = when[i]
        if (id[i] !~ /[1-9a-f]/) continue
        if (old != "" && was[i] ~ /^0+$/) { left[old] = 1; delete left[id[i]] }
        else if (old != "" && id[i] != old) {
          delete left[id[i]]; delete left[old]
          if (why[i] == "" || index(why[i], "checkout: moving from " old " to ") == 1) left[old] = 1
        }
        # What a line that made no commit begins with.
        if (why[i] !~ /^(checkout: |Branch: renamed |reset: |clone: |(merge|pull).*: Fast-forward$|cherry-pick: fast-forward$|(rebase|pull)[^(:]*\((start|finish|abort)\): )/ \
            && (why[i] != "" || old != "")) print "made", id[i], old
        if (why[i] ~ /^checkout: moving from .* to /) { n = split(why[i], word, " "); to = word[n] }
        else if (why[i] ~ /^Branch: renamed /) { to = why[i]; sub(/^.*refs\/heads\//, "", to) }
        old = id[i]
      }
      for (i in left) print "left", i
      if (old != "") print "last", old
    }' > "$TMP/log"
  rc=$?
  while read -r kind id base; do
    [[ "$id$base" != *[!0-9a-f]* && ( -n "$id" || "$kind" == cut ) ]] || kind=odd
    case "$kind" in
      long) because "$log, line $id, is longer than 64 KB"; return 2 ;;
      many) because "$log has more than $LINES_READ lines"; return 2 ;;
      none) bad="${bad:-$id}" ;;
      made) MADE[$id]=1; [[ -z "$base" ]] || BASE[$id]="$base" ;;
      left) left+=("$id") ;;
      last) LAST[$1]="$id" ;;
      cut) CUT=1 ;;
      *) because "what awk made of it is no list of commits"; return 1 ;;
    esac
  done < "$TMP/log"
  LEFT[$1]="${left[*]}"
  [[ -z "$bad" ]] || { because "$log, line $bad, is none of git's"; return 2; }
  [[ "$rc" == 0 ]]
}
# log_lines <git directory>: the lines of the log of its HEAD, the oldest first: "<the one
# before> <commit> … <seconds> <zone> TAB <reason>". The one before is - in the reftable format,
# where git does not say, but for a checkout from a detached HEAD, whose reason has the id.
# There it shows no log for a branch without a commit either, but tells whether
# there is one: a log it does not show is one that cannot be read.
log_lines() {
  if [[ -d "$1/reftable" ]]; then
    g "$1" reflog exists HEAD 2>"$TMP/err"; (( $? != 1 )) || return 0
    g "$1" log -g --date=unix --format='- %H %gd +0000%x09%gs' HEAD -- 2>"$TMP/err" | awk '{ l[NR] = $0 } END { for (i = NR; i > 0; i--) print l[i] }'
  elif [[ -f "$1/logs/HEAD" ]]; then cat "$1/logs/HEAD" 2>"$TMP/err"; fi
}

# ── Commits ──────────────────────────────────────────────────────────────────

# unpushed <git directory> <tip or ^commit>…: sets LOST to the commits the tips
# have and no remote does. Refs by their full name: `x` alone may be a tag as
# well as a branch. ON_REMOTE and SHALLOW are the repository's.
LOST=() ON_REMOTE=() SHALLOW=()
unpushed() {
  LOST=()
  printf '%s\n' "${@:2}" "${SHALLOW[@]}" | g "$1" rev-list --stdin --not "${ON_REMOTE[@]}" > "$TMP/list" 2>"$TMP/err" || return 1
  mapfile -t LOST < "$TMP/list"
}
# made_here: prints how many commits of LOST were made in this repository, all
# of them where its logs cannot tell.
made_here() {
  local c n=0
  [[ -z "$CUT" ]] || { printf '%s' "${#LOST[@]}"; return; }
  for c in "${LOST[@]}"; do [[ -z "${MADE[$c]:-}" ]] || n=$(( n + 1 )); done
  printf '%s' "$n"
}

# detached <git directory> <where>: the commits of a detached HEAD. Not those of
# somebody else that were only looked at, a pull request's, say: the log of HEAD
# leads up to this commit and nothing says that one of them was made here.
detached() {
  local n
  unpushed "$1" HEAD || { unread "$2" "(detached): $(reason)"; return; }
  (( ${#LOST[@]} > 0 )) || return 0
  n="$(made_here)"
  if (( n == 0 )); then
    [[ "${LAST[$1]}" != "${LOST[0]}" ]] || return 0
    n=${#LOST[@]}
  fi
  work "$2" commits "(detached): $n"
}
# left_behind <git directory> <where> <branch of its HEAD>: commits made on a
# detached HEAD that was moved away, and that neither HEAD nor a ref reaches
# (REACHED: every ref of the repository but the remote-tracking ones). The end of
# the log is one of them where HEAD went to a branch with no commit yet.
REACHED=()
left_behind() {
  local n c
  local -a gone tips=() reached=("${REACHED[@]}")
  read -r -a gone <<< "${LEFT[$1]} ${LAST[$1]}"
  for n in "${gone[@]}"; do [[ -n "${TIP[$n]:-}" ]] || tips+=("$n"); done
  (( ${#tips[@]} > 0 )) || return 0
  [[ -n "$3" ]] || reached+=(HEAD)
  if ! unpushed "$1" "${tips[@]}" "${reached[@]/#/^}"; then
    still_there "$1" || { unread "$2" "(left behind): $(reason)"; return; }
    (( ${#tips[@]} > 0 )) || return 0
    unpushed "$1" "${tips[@]}" "${reached[@]/#/^}" || { unread "$2" "(left behind): $(reason)"; return; }
  fi
  n="$(made_here)"
  (( n > 0 )) || return 0
  # Its id, the newest one's: nothing else has it, and who wants it back or gone needs it.
  for c in "${LOST[@]}"; do [[ -z "$CUT" && -z "${MADE[$c]:-}" ]] || break; done
  work "$2" commits "(left behind) ${c:0:12}: $n"
}

# still_there <git directory>, for left_behind: takes out of tips what git has thrown away
# since the log was written: nobody can save that. The commit it was made on may be there,
# and comes in its place, and so on. 1 where one is there and cannot be read, of which git
# complains. git is asked once for all of them: a chain of 1,000 took nine seconds, one by one.
still_there() {
  local i
  local -a chain=() said=()
  local -A there=() asked=()
  for i in "${tips[@]}"; do
    while [[ -n "$i" && -z "${asked[$i]:-}" ]]; do asked[$i]=1 chain+=("$i"); i="${BASE[$i]:-}"; done
  done
  printf '%s\n' "${chain[@]}" | g "$1" cat-file --batch-check='%(objecttype)' > "$TMP/list" 2>"$TMP/err" && [[ ! -s "$TMP/err" ]] || return 1
  mapfile -t said < "$TMP/list"
  for i in "${!chain[@]}"; do [[ "${said[i]:-missing}" == *missing ]] || there[${chain[i]}]=1; done
  chain=("${tips[@]}") tips=() asked=()
  for i in "${chain[@]}"; do
    while [[ -n "$i" && -z "${asked[$i]:-}" ]]; do
      asked[$i]=1
      if [[ -n "${there[$i]:-}" ]]; then tips+=("$i"); i=""; else i="${BASE[$i]:-}"; fi
    done
  done
}

# ── Refs ─────────────────────────────────────────────────────────────────────

# read_refs <git directory> <where> [<prefix>]: fills BRANCHES, OTHERS ("<name>
# <commit>", with no commit where it names something else), STASH, TRACKED (there
# are remote-tracking refs) and ORIGIN_HEAD, and adds to TIP the commit of each
# branch; 1 where that is not all of them, and nothing can be told from it. git
# warns about a ref it cannot read, leaves it out and exits 0, so a warning
# counts; one about a remote-tracking ref (git 2.34 has one for an origin/HEAD
# whose branch is gone) does not, since without it no commit is taken for pushed.
declare -A TIP=()
read_refs() {
  local line name oid type peeled peeled_type rc
  local -A known=()
  BRANCHES=() OTHERS=() STASH="" TRACKED="" ORIGIN_HEAD=""
  g "$1" for-each-ref --format='%(refname) %(objectname) %(objecttype) %(*objectname) %(*objecttype)' ${3+"$3"} > "$TMP/list" 2>"$TMP/err"; rc=$?
  LONG="$LONG" WHICH="$TMP/which" awk 'length($0) > ENVIRON["LONG"] { print substr($0, 1, 61) > ENVIRON["WHICH"]; exit 1 }' "$TMP/list" \
    || { too_long "its refs: the name "; unread "$2" "$(reason)"; return 1; }
  while IFS=' ' read -r name oid type peeled peeled_type; do
    case "$name" in
      refs/heads/*) BRANCHES+=("${name#refs/heads/}"); TIP[$oid]=1 ;;
      refs/remotes/origin/HEAD) ORIGIN_HEAD=1 TRACKED=1 ;;
      refs/remotes/*) TRACKED=1 ;;
      refs/ai-containers/known/*) known[$oid]=1 ;;           # these come first
      refs/stash) STASH=1 ;;
      *) if   [[ "$type" == commit ]]; then OTHERS+=("$name $oid")
         elif [[ "$peeled_type" == commit ]]; then OTHERS+=("$name $peeled")
         elif [[ -z "${known[$oid]:-}" ]]; then OTHERS+=("$name "); fi ;;
    esac
  done < "$TMP/list"
  # Not in git's words: where an object is gone, 2.54 prints stray bytes here, or
  # crashes and loses the part of the list it had.
  [[ "$rc" == 0 ]] || { unread "$2" "its refs: git could not list them all"; return 1; }
  cut -b "1-$LONG" "$TMP/err" > "$TMP/list"
  while IFS= read -r line; do
    [[ "$line" == *' refs/remotes/'* ]] || { unread "$2" "its refs: $(words "$line")"; return 0; }
  done < "$TMP/list"
}

# others <git directory> <where>: what the refs of OTHERS alone hold, in one
# record: a clone can bring thousands of tags, too many for a git each. One that
# names no commit is counted too, unless copy-make.sh found it at the remote:
# nothing else says that a remote has it.
others() {
  local entry n
  local -a names=()
  local -A lost=()
  (( ${#OTHERS[@]} > 0 )) || return 0
  unpushed "$1" "${OTHERS[@]%% *}" || { unread "$2" "$(shown "${OTHERS[0]%% *}") and other refs: $(reason)"; return; }
  n=${#LOST[@]}
  for entry in "${LOST[@]}"; do lost[$entry]=1; done
  for entry in "${OTHERS[@]}"; do
    if [[ "$entry" == *' ' ]]; then n=$(( n + 1 )); names+=("${entry% }")
    elif [[ -n "${lost[${entry##* }]:-}" ]]; then names+=("${entry%% *}"); fi
  done
  (( n > 0 )) || return 0
  entry="${names[0]}"
  (( ${#names[@]} > 1 )) && entry+=" and $(( ${#names[@]} - 1 )) more"
  work "$2" commits "$entry: $n"
}

# ── One repository, without a look at its files ──────────────────────────────

# head_of <git directory> <where> [<checkout>]: reads its HEAD, and with a
# checkout reports it, asks for operations and keeps the checkout for later.
declare -A CHECKED_OUT=()          # of the repository being judged: branch → where
CO_DIR=() CO_GIT=()                # the checkouts whose files are still to be read
declare -A ASKED=()                # checkouts whose HEAD was asked for
head_of() {
  [[ -z "${3:-}" ]] || ASKED[$3]=1
  read_head "$1" || { unread "$2" "its HEAD: $(reason)"; return 1; }
  [[ -z "$HEAD_BRANCH" ]] || CHECKED_OUT[$HEAD_BRANCH]="$2"
  [[ -n "${3:-}" ]] || return 0
  record HEAD "$2" "${HEAD_BRANCH:--}"
  CO_DIR+=("$3") CO_GIT+=("$1")
  operation "$1" "$2"
}

# files_elsewhere <git directory> <where> [<checkout>], after stand_in: whether its
# core.worktree leads anywhere but to the checkout. Work with this repository then
# changes other files than those looked at here. Without a checkout an empty folder
# is what a submodule leaves that is no longer checked out.
files_elsewhere() {
  local dir="" content=()
  [[ -n "$FILES_IN" ]] || return 0
  [[ "$FILES_IN" == /* ]] || FILES_IN="$1/$FILES_IN"
  if physical "$FILES_IN" dir; then
    [[ "$dir" != "${3:-}" ]] || return 0
    content=("$dir"/*)
  fi
  [[ -z "${3:-}" && "${#content[@]}" == 0 ]] || unread "$2" "core.worktree says that its files are in $(shown "${dir:-$FILES_IN}")"
}

# judge_repository <git directory> <where> [<checkout>]: with the linked worktrees
# it has on record, each where it is recorded. The cheapest questions first.
declare -A JUDGED=()               # git directories that were asked
judge_repository() {
  local c="$1" gd path named w b n default="" folder
  local -a gds=() wheres=() branches=()
  CHECKED_OUT=() FAR=() MADE=() BASE=() TIP=() SHALLOW=() CUT=""
  JUDGED[$c]=1
  for gd in "$c"/worktrees/*/; do JUDGED[${gd%/}]=1; done    # also where it cannot be read, which says it for them
  stand_in "$c" "$c" || { unread "$2" "$(reason)"; return; }
  files_elsewhere "$c" "$2" "${3:-}"
  ON_REMOTE=(--glob='refs/ai-containers/known/*' --glob='refs/remotes/origin/*')
  for n in "${!FAR[@]}"; do
    # A folder in a container is gone with it: what was pushed there does not count.
    [[ "${FAR[$n]}" == no || "$n" == *[*?[\\]* ]] || ON_REMOTE+=(--glob="refs/remotes/$n/*")
  done
  if [[ -f "$c/shallow" ]]; then   # where a shallow fetch stopped: a remote had these
    mapfile -t SHALLOW < "$c/shallow"; SHALLOW=("${SHALLOW[@]/#/^}")
  fi
  head_of "$c" "$2" "${3:-}" || return
  gds=("$c") wheres=("$2") branches=("$HEAD_BRANCH")
  for gd in "$c"/worktrees/*/; do
    gd="${gd%/}" w="$2" folder=""
    stand_in "$gd" "$c" || { unread "$2" "the linked worktree $(shown "${gd##*/}"): $(reason)"; continue; }
    common_dir_of "$gd" named && [[ "$named" == "$c" ]] || unread "$2" "the linked worktree $(shown "${gd##*/}"): it keeps its refs in another folder"
    if ! path_in "$gd/gitdir" "$gd" path; then unread "$2" "the linked worktree $(shown "${gd##*/}"): its folder is not recorded"
    elif path="${path%/.git}"; ! inside "$path"; then unread "$2" "a linked worktree outside this folder: $(shown "$path")"
    else
      where_of "$path" w
      if [[ -f "$path/.git" ]] && git_dir_of "$path" named && [[ "$named" == "$gd" ]]; then folder="$path"
      elif [[ -e "$path" ]]; then unread "$w" "its .git does not name the linked worktree it is recorded as"; fi
    fi
    [[ -z "$folder" ]] || files_elsewhere "$gd" "$w" "$folder"
    head_of "$gd" "$w" "$folder" || continue
    gds+=("$gd") wheres+=("$w") branches+=("$HEAD_BRANCH")
  done

  read_refs "$c" "$2" || return
  if [[ -n "$ORIGIN_HEAD" ]]; then
    default="$(g "$c" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null | head -c "$LONG")"
    [[ "$default" == refs/remotes/origin/* ]] && default="${default#refs/remotes/origin/}" || default=""
  fi
  for b in "${BRANCHES[@]}"; do
    [[ -z "$default" || "$b" == "$default" ]] || work "${CHECKED_OUT[$b]:-$2}" branch "$b"
  done
  if [[ -n "$STASH" ]]; then
    # `git stash list` reads the log alone, and shows nothing where that is gone.
    n="$(g "$c" rev-list -g --count refs/stash -- 2>/dev/null)" || n=1
    work "$2" stash "$(( n > 0 ? n : 1 ))"
  fi
  # A repository inside that has nothing of a remote needs no default branch: all
  # its commits count.
  [[ -n "$default" || ( "$2" != . && -z "$TRACKED" ) ]] || unread "$2" "origin/HEAD is not set"

  for n in "${!gds[@]}"; do
    read_log "${gds[n]}"
    case "$?" in 0) ;; 2) unread "${wheres[n]}" "$(reason)" ;; *) unread "${wheres[n]}" "the log of its HEAD: $(reason)" ;; esac
  done
  for n in "${!gds[@]}"; do
    [[ -n "${branches[n]}" ]] || detached "${gds[n]}" "${wheres[n]}"
  done
  for b in "${BRANCHES[@]}"; do
    w="${CHECKED_OUT[$b]:-$2}"
    if ! unpushed "$c" "refs/heads/$b"; then unread "$w" "$(shown "$b"): $(reason)"
    elif (( ${#LOST[@]} > 0 )); then work "$w" commits "$b: ${#LOST[@]}"
    elif [[ "$2" == . && "$b" == "$default" ]] && g "$c" rev-parse -q --verify "refs/remotes/origin/$b" >/dev/null 2>&1; then
      if ! n="$(g "$c" rev-list --count "refs/heads/$b" "^refs/remotes/origin/$b" "${SHALLOW[@]}" -- 2>"$TMP/err")"; then unread "$w" "$(shown "$b"): $(reason)"
      elif (( n > 0 )); then work "$w" ahead "$b: $n"; fi
    fi
  done
  [[ "$2" != . || -n "$FIRST" || -z "$default" ]] || launchers "$c" "$default"
  others "$c" "$2"
  REACHED=("${BRANCHES[@]/#/refs/heads/}" "${OTHERS[@]%% *}"); [[ -z "$STASH" ]] || REACHED+=(refs/stash)
  # The refs a linked worktree has for itself, which the repository does not list.
  for n in "${!gds[@]}"; do
    (( n > 0 )) && read_refs "${gds[n]}" "${wheres[n]}" refs/worktree/ || continue
    others "${gds[n]}" "${wheres[n]}"
    for b in "${OTHERS[@]##* }"; do [[ -z "$b" ]] || REACHED+=("$b"); done
  done
  for n in "${!gds[@]}"; do left_behind "${gds[n]}" "${wheres[n]}" "${branches[n]}"; done
}

# launchers <git directory> <default branch>: a record for each branch by which files in .ai-containers
# would change: what a person starts on the host is there. By the commit that it has in common with
# the default branch of origin, so that nothing counts that came from there. git compares the
# names alone, and what cannot be told is passed over: this is a word for the user, and no
# protection.
#   git tells all names, and not by a pathspec, which knows of one spelling. A Mac's disk, as it comes,
# writes .AI-Containers/x into .ai-containers, and also one with a U+017F for the s; an older one (HFS+)
# passes over letters that nobody sees, the ones that git knows for a .git. And there can be one more
# such folder further down, of a project in the project.
launchers() {
  local b f turn=0 n text
  for b in "${BRANCHES[@]}"; do
    (( ++turn <= 20 )) || { record LAUNCHER . ""; return; }
    g "$1" diff --name-only -z --no-renames --no-ext-diff --no-textconv "refs/remotes/origin/$2...refs/heads/$b" -- > "$TMP/list" 2>/dev/null || continue
    # A line for each: its number where it is one, and then the names with these numbers.
    tr '\n\000' '\001\n' < "$TMP/list" > "$TMP/names"
    LC_ALL=C tr A-Z a-z < "$TMP/names" \
      | LC_ALL=C sed $'s/\xc5\xbf/s/g; s/\xe2\x80[\x8c-\x8f\xaa-\xae]//g; s/\xe2\x81[\xaa-\xaf]//g; s/\xef\xbb\xbf//g' \
      | LC_ALL=C grep -anE '(^|/)\.ai-containers(/|$)' | cut -d: -f1 > "$TMP/list" || continue
    n=0 text=""
    # An agent can give a name of any length, over which bash and an older mawk would sit for ever.
    while (( n < 3 )) && IFS= read -r f; do f="$(shown "${f#.ai-containers/}")"; text+="${text:+, }${f//\"/}"; n=$(( n + 1 )); done \
      < <(LC_ALL=C cut -b 1-300 "$TMP/names" | LC_ALL=C awk 'NR == FNR { wanted[$1]; next } FNR in wanted' "$TMP/list" -)
    (( n > 0 )) || continue
    n="$(wc -l < "$TMP/list")"; (( n <= 3 )) || text+=" and $(( n - 3 )) more"
    record LAUNCHER . "$b: $text"
  done
}

# ── The walk through the whole folder ────────────────────────────────────────

# like_git <folder>: whether git can take it for a git directory. Something in it is called HEAD,
# and something commondir, or objects and refs, which can be links that lead anywhere. A plain
# file called objects or refs holds nothing: a remote's branches can have these names, beside
# its HEAD. With a commondir the refs are somewhere else, as a linked worktree's are.
there() { [[ -e "$1" || -L "$1" ]]; }
like_git() {
  [[ -L "$1/HEAD" || -f "$1/HEAD" ]] || return 1            # a folder is none
  ! there "$1/commondir" || return 0
  there "$1/objects" && there "$1/refs" && [[ ( -L "$1/objects" || ! -f "$1/objects" ) && ( -L "$1/refs" || ! -f "$1/refs" ) ]]
}
# search: has find write the list of what survey and links look for, unless somebody has.
search() {
  local why=""
  [[ -z "$WALKED" && ! -e "$TMP/found" ]] || return 0
  if (cd -- "$ROOT" && find . \( -type p -o -type b -o -type c -o -iname .git -o -iname HEAD -o -type l -path '*/.[gG][iI][tT]/*' \) -print0) > "$TMP/found" 2>"$TMP/err"; then printf 'END \0' >> "$TMP/found"
  else IFS= read -r -n 1000 why < "$TMP/err"; printf 'FAILED %s\0' "$why" >> "$TMP/found"; fi
}
# links: a record for each .git that has links below it, by the list. Not for a HEAD that git
# has made so, whose text is a ref's name.
links() {
  local p dir name n all=0 told="${WALKED:+$WALKED.found}"
  local -a dirs=()
  local -A many=() listed=()
  search
  told="${told:-$TMP/found}"
  [[ -r "$told" ]] || return 0                             # survey says that
  while IFS= read -r -d '' p; do
    [[ "$p" == ./* && "$p" == */.[gG][iI][tT]/* ]] && (( ${#p} <= LONG )) && [[ -L "$ROOT/${p#./}" ]] || continue
    [[ "$p" != */HEAD ]] || ! head_link "$ROOT/${p:2:${#p}-7}" || [[ "$HEAD_TO/" == */../* ]] || continue
    (( ++all <= 1000 )) || break
    dir="${p%%/.[gG][iI][tT]/*}"; name="${p:${#dir}+6}" n="${many["/$dir"]:-0}"
    (( n > 0 )) || dirs+=("$dir")
    many["/$dir"]=$(( ++n ))
    (( n <= 3 )) || continue
    name="$(shown "$name")"; listed["/$dir"]+="${listed["/$dir"]:+, }${name//\"/}"
  done < "$told"
  for dir in "${dirs[@]}"; do
    n="${many["/$dir"]}" name="${listed["/$dir"]}"; (( n <= 3 )) || name+=" and $(( n - 3 )) more"
    work "${dir#./}" link "$name"
  done
}
# survey: finds each .git below ROOT's own (FOUND) and each folder that looks like
# a git directory (GIT_DIRS), in ignored folders too, and makes sure that git can
# open all there is: no FIFO or device, and no folder that may not be entered,
# which hides what is in it and which git status only warns about. find follows no
# link, and one to a device is no danger outside a git directory: git does not
# follow it, or asks for its size first, which is none. With --walked somebody else had find
# do it, which printed whatever is neither a .git nor a HEAD, nor a link for links(), for
# being a pipe or a device.
FOUND=() GIT_DIRS=()
survey() {
  local p end="" own="" told="$TMP/found" of="" why=""
  if [[ -n "$WALKED" ]]; then told="$WALKED.found" of="$DIR"; else search; fi
  [[ -r "$told" ]] || { unread . "not all of it could be searched: there is no list of what is in it"; return 1; }
  while IFS= read -r -d '' p; do
    [[ -z "$end" ]] || { why="the list of what is in it goes on after its end"; break; }
    [[ "$p" == ./* ]] || { end="$p"; continue; }
    (( ${#p} <= LONG )) || { unread . "a path in it is longer than $LONG bytes: $(shown "$p")"; return 1; }
    [[ "$p" != */.[gG][iI][tT]/* || "$p" == */[hH][eE][aA][dD] || "$p" == */.[gG][iI][tT] || ! -L "$ROOT/${p#./}" ]] || continue
    p="$ROOT/${p#./}"
    if [[ ! -L "$p" && ( -p "$p" || -b "$p" || -c "$p" ) ]] || [[ "${p##*/}" != .[gG][iI][tT] && "${p##*/}" != [hH][eE][aA][dD] ]]; then
      unread . "$(shown "${p#"$ROOT/"}") is a pipe or a device, which git could wait for without end"; return 1
    elif ! there "$p"; then
      unread . "$(shown "${p#"$ROOT/"}") is not there any more, or may not be looked at here"; return 1
    elif [[ "${p##*/}" == .[gG][iI][tT] ]]; then
      # In other letters it is git's where the file system does not tell them apart.
      if [[ "${p%/*}" == "$ROOT" ]]; then [[ ! "$p" -ef "$ROOT/.git" ]] || own=1
      elif [[ "$p" == */.git || "$p" -ef "${p%/*}/.git" ]]; then FOUND+=("${p%/*}"); fi
    elif like_git "${p%/*}"; then
      p="${p%/*}"; [[ ! "$p" -ef "${p%/*}/.git" ]] || p="${p%/*}/.git"
      GIT_DIRS+=("$p")
    fi
  done < "$told"
  if [[ -z "$why" ]]; then
    if [[ "$end" == "END $of" && -n "$own" ]]; then return; fi
    case "$end" in
      'END '*) why="the list of what is in it is one of another folder" ;;
      'FAILED '*) why="$(words "${end#FAILED }")" ;;
      *) why="the list of what is in it was cut short" ;;
    esac
  fi
  unread . "not all of it could be searched: ${why:-find failed}"; return 1
}
# read_later: makes $TMP/later of the list of what is later, a line for each name, as awk has
# them: see touched(). Once; 1 where it is not whole, or for another moment.
read_later() {
  [[ ! -e "$TMP/later" ]] || return 0
  [[ -r "$WALKED.later" ]] && tr '\n\000' '\001\n' < "$WALKED.later" | END="$(encoded "END $SINCE $DIR")" awk '
    ended { exit bad = 1 }
    /^\.(\/|$)/ { print; next }
    { if ($0 != ENVIRON["END"]) exit bad = 1; ended = 1 }
    END { exit bad || !ended }' > "$TMP/later.new" && mv "$TMP/later.new" "$TMP/later"
}

# judge_found: asks each repository the survey found what ROOT's own was asked. The top of a
# checkout is none, whatever is called HEAD, objects and refs there: git finds its .git first.
# But only where that is one: else git goes on, and takes the folder itself.
judge_found() {
  local i dir gd common w
  local -a dirs=() gits=()
  local -A top=()
  ! like_git "$ROOT/.git" || top[$ROOT]=1
  for dir in "${FOUND[@]}"; do
    where_of "$dir" w
    ! { git_dir_of "$dir" gd && like_git "$gd"; } || top[$dir]=1
    if ! git_dir_of "$dir" gd || ! common_dir_of "$gd" common; then
      unread "$w" "its .git names no git directory that is there"
    elif ! inside "$gd" || ! inside "$common"; then
      UNSAFE=1; unread "$w" "its git directory lies outside this folder: $(shown "$gd")"
    elif [[ "$gd" == "$common" && -z "${JUDGED[$gd]:-}" ]]; then judge_repository "$gd" "$w" "$dir"; enough
    else dirs+=("$dir") gits+=("$gd"); fi
  done
  # Those with a commondir last: a linked worktree's is known once its repository was asked.
  # Any other is unread, since its refs are somewhere else.
  for i in 1 2; do
    for gd in "${GIT_DIRS[@]}"; do
      [[ -z "${JUDGED[$gd]:-}${top[$gd]:-}" ]] || continue
      [[ "$i" == 2 ]] || ! there "$gd/commondir" || continue
      where_of "$gd" w
      judge_repository "$gd" "$w"; enough
    done
  done
  # What is left are linked worktrees: at the place on record, and known by now,
  # or moved, or a second checkout with the same git directory.
  for i in "${!dirs[@]}"; do
    [[ -z "${ASKED[${dirs[i]}]:-}" ]] || continue
    where_of "${dirs[i]}" w
    if [[ -n "${STAND[${gits[i]}]:-}" ]]; then head_of "${gits[i]}" "$w" "${dirs[i]}"
    else UNSAFE=1; unread "$w" "its repository could not be read, or does not know it"; fi
  done
}

# ── The files of one checkout ────────────────────────────────────────────────

# take_index <checkout> <git directory>: copies the index into the stand-in, with
# its time (cp -p), which git compares a file's with, and takes the marks off
# that make git status pass over an edit: assume-unchanged and skip-worktree. A
# file with the second that is not there is what a sparse checkout leaves out.
# Sets HOLLOW to the submodules that are not checked out but whose folder holds
# something, which git status does not look into, and makes a second index
# without them, for which that is as any other file.
#
# An entry with a repository in its place, a submodule as a rule, is marked
# skip-worktree instead, so that git status leaves that repository alone. Whether
# it stands at the commit on record is asked of its stand-in; MOVED gets a key,
# "/<path>", for each that does not, or whose entry is no submodule at all or in
# conflict. git cannot mark one in conflict, so all entries of its path make way
# for an ordinary one.
#
# Of a file whose change time is not the one in the index, git shall compare the contents:
# see touched(). $TMP/filtered gets a line for each where it cannot.
HOLLOW=()
declare -A MOVED=()
take_index() {
  local entry path oid gd head s="${STAND[$2]}"
  local -a assumed=() skipped=() taken=() merged=() index=("$2"/index "$2"/sharedindex.*) content
  local -A inner=() conflict=()
  HOLLOW=() MOVED=()
  : > "$TMP/filtered"
  [[ -e "${index[0]}" ]] || return 0
  cp -p "${index[@]}" "$s/" 2>"$TMP/err" || return 1
  for path in "${FOUND[@]}"; do
    [[ "$path" != "$1"/* ]] || { path="${path#"$1"/}"; inner["/${path,,}"]=1; }
  done
  odd_entries "$1" "$2" "${!inner[@]}" || return 1
  for entry in "${ENTRIES[@]}"; do
    path="${entry#*$'\t'}"
    [[ -z "$MADE_WITH" || "${entry:2:6}" != 160000 ]] || led_as_made "$1" "$path"
    # The file system says whether they are one name: it may not mind the letters.
    if [[ ( "${entry:2:6}" == 160000 || -n "${inner["/${path,,}"]:-}" ) && ( -e "$1/$path/.git" || -L "$1/$path/.git" ) ]]; then
      entry="${entry%%$'\t'*}" oid="${entry:9}"; oid="${oid%% *}"
      if [[ "$entry" != *' 0' ]]; then
        [[ -n "${conflict["/$path"]:-}" ]] || { merged+=("0 ${oid//?/0}"$'\t'"$path" "160000 $oid 0"$'\t'"$path"); taken+=("$path"); }
        conflict["/$path"]=1 MOVED["/$path"]=1
        continue
      fi
      taken+=("$path")
      if [[ "${entry:2:6}" != 160000 ]]; then MOVED["/$path"]=1
      elif git_dir_of "$1/$path" gd && [[ -n "${STAND[$gd]:-}" ]] && head="$(g "$gd" rev-parse -q --verify HEAD 2>/dev/null)"; then
        [[ "$head" == "$oid" ]] || MOVED["/$path"]=1
      fi
      continue
    fi
    if [[ "${entry:2:6}" == 160000 ]]; then
      if [[ -d "$1/$path" && ! -L "$1/$path" ]]; then
        content=("$1/$path"/*); (( ${#content[@]} == 0 )) || HOLLOW+=("$path")
      fi
    fi
    [[ "$entry" == [a-z]' '* && "$entry" != s* ]] && assumed+=("$path")
    [[ "$entry" == [Ss]' '* && ( -e "$1/$path" || -L "$1/$path" ) ]] || continue
    skipped+=("$path")
    [[ "$entry" == s* ]] && assumed+=("$path")
  done
  if (( ${#merged[@]} > 0 )); then
    printf '%s\0' "${merged[@]}" | GIT_INDEX_FILE="$s/index" gw "$2" "$1" update-index -z --index-info >/dev/null 2>"$TMP/err" || return 1
  fi
  update_index "$1" "$2" index --no-assume-unchanged "${assumed[@]}" \
    && update_index "$1" "$2" index --no-skip-worktree "${skipped[@]}" \
    && update_index "$1" "$2" index --skip-worktree "${taken[@]}" && touched "$1" "$2" || return 1
  (( ${#HOLLOW[@]} == 0 )) || { cp -p "$s/index" "$s/index.hollow" && update_index "$1" "$2" index.hollow --force-remove "${HOLLOW[@]}"; }
}
# touched <checkout> <git directory>, for take_index, last: enters each file anew whose change
# time is not the one in the index, by what the index says of it, but without a time or a
# size, so that git reads it. Those with a filter that does not run here stay, and go into
# $TMP/filtered; a link has none, whatever the attributes say. A fraction of zero is none:
# some disks, and some that write an index, keep whole seconds; and no time at all is another
# one, also where stat failed: of a file that is gone git says so itself. awk does it, by
# lines, as in odd_entries; bash takes a step for a name alone that has a newline or a \001 in
# it. 1 where git's list cannot be read, whose form it does not promise.
touched() {
  local i entry path
  local -A odd=()
  local -a list=() filters=() anew=()
  gw "$2" "$1" ls-files -z 2>/dev/null | change_times "$1" > "$TMP/times"
  : > "$TMP/odd"
  gw "$2" "$1" ls-files -s -v -z --debug 2>"$TMP/err" | tr '\n\000' '\001\n' | TIMES="$TMP/times" ODD="$TMP/odd" awk '
    BEGIN {
      while ((getline line < ENVIRON["TIMES"]) > 0) {
        i = index(line, " "); path = substr(line, i + 1)
        if (path in times) twice[path] = 1                 # one with a newline, one with a \001
        times[path] = substr(line, 1, i - 1)
      }
    }
    NR > 1 {
      if (!match($0, /^  ctime: [0-9]+:[0-9]+\001/)) exit bad = 1
      split(substr($0, 10, RLENGTH - 10), kept, ":")
      if (!match($0, /flags: [0-9a-f]+\001/)) exit bad = 1
      path = substr(entry, index(entry, "\t") + 1)
      if (entry ~ /^H 1[02][0-7]+ [0-9a-f]+ 0\t/) {
        split(times[path], found, ".")
        if ((path in twice) || kept[1] "" != found[1] "" || (kept[2] + 0 != found[2] + 0 && kept[2] * found[2] != 0)) {
          if (index(path, "\001")) print path > ENVIRON["ODD"]
          else print substr(entry, 3)
        }
      }
      $0 = substr($0, RSTART + RLENGTH)
    }
    { entry = $0 }
    END { if (bad || entry != "") exit 1 }' > "$TMP/touched"
  list=("${PIPESTATUS[@]}")
  [[ "${list[2]}" == 0 ]] || { because "git ls-files --debug prints something that is not known here"; return 1; }
  [[ "${list[0]}" == 0 ]] || return 1
  if [[ -s "$TMP/touched" ]]; then
    cut -f 2- "$TMP/touched" | tr '\n' '\000' | gw "$2" "$1" check-attr -z --stdin filter 2>"$TMP/err" | tr '\000' '\n' \
      | TOUCHED="$TMP/touched" FILTERED="$TMP/filtered" awk '
        NR % 3 == 0 {
          if ((getline entry < ENVIRON["TOUCHED"]) <= 0) exit bad = 1
          if (entry ~ /^120000 / || $0 ~ /^(unspecified|unset|set|lfs)$/) print entry
          else print substr(entry, index(entry, "\t") + 1) > ENVIRON["FILTERED"]
        }
        END { if (bad || (getline entry < ENVIRON["TOUCHED"]) > 0) exit 1 }' > "$TMP/anew" \
      && tr '\n' '\000' < "$TMP/anew" | enter_anew "$1" "$2" || return 1
  fi
  [[ -s "$TMP/odd" ]] || return 0
  while IFS= read -r entry; do odd[$entry]=1; done < "$TMP/odd"
  list=()
  gw "$2" "$1" ls-files -s -v -z -- $'*\n*' $'*\001*' > "$TMP/list" 2>/dev/null
  while IFS= read -r -d '' entry; do
    path="${entry#*$'\t'}"
    [[ "$entry" != 'H '* || -z "${odd["${path//$'\n'/$'\001'}"]:-}" ]] || list+=("${entry:2}")
  done < "$TMP/list"
  printf '%s\0' "${list[@]#*$'\t'}" | gw "$2" "$1" check-attr -z --stdin filter > "$TMP/list" 2>"$TMP/err"
  mapfile -t -d '' filters < "$TMP/list"
  (( ${#list[@]} > 0 && ${#filters[@]} == 3 * ${#list[@]} )) || { because "the filters of files with a newline in their name cannot be told"; return 1; }
  for i in "${!list[@]}"; do
    if [[ "${list[i]}" == '120000 '* || "${filters[3 * i + 2]}" =~ ^(unspecified|unset|set|lfs)$ ]]; then anew+=("${list[i]}")
    else encoded "${list[i]#*$'\t'}" >> "$TMP/filtered"; fi
  done
  (( ${#anew[@]} == 0 )) || printf '%s\0' "${anew[@]}" | enter_anew "$1" "$2"
}
# change_times <checkout>: for the names in it on its input, a NUL after each, a line each:
# "<change time> <name>", the name as awk has it. 1 where one of them could not be asked.
change_times() {
  local stat=stat
  ! command -v gnustat >/dev/null || stat=gnustat           # uutils', beside it, rounds the time
  if "$stat" --printf '' / 2>/dev/null; then (cd -- "$1" && xargs -0 -r "$stat" --printf '%.9Z %n\0' -- 2>/dev/null) | tr '\n\000' '\001\n'
  else (cd -- "$1" && xargs -0 -r stat -n -f $'%Fc %N\001' -- 2>/dev/null) | tr '\n\001' '\001\n'; fi
}
encoded() { printf '%s\n' "${@//$'\n'/$'\001'}"; }         # <name>…: as awk has them, a line each
enter_anew() { GIT_INDEX_FILE="${STAND[$2]}/index" gw "$2" "$1" update-index -z --index-info >/dev/null 2>"$TMP/err"; }   # <checkout> <git directory>
# odd_entries <checkout> <git directory> [</path>…]: sets ENTRIES to those entries
# of the index, as `git ls-files -s -v` prints them, that carry a mark, are a
# submodule or in conflict, or have one of these paths, given in small letters. awk
# picks them: bash takes seconds for the 50,000 lines of a large repository. It
# works by lines, so a newline in a name becomes \001 on the way; where one of
# those picked holds that, all entries are taken as git gave them.
ENTRIES=()
odd_entries() {
  local entry
  local -a list=(ls-files -s -v -z) paths=("${@:3}")
  printf '%s\n' "${paths[@]//$'\n'/$'\001'}" > "$TMP/paths"
  gw "$2" "$1" "${list[@]}" > "$TMP/list" 2>"$TMP/err" || return 1
  tr '\n\000' '\001\n' < "$TMP/list" | WANTED="$TMP/paths" LONG="$LONG" WHICH="$TMP/which" awk '
    BEGIN { while ((getline path < ENVIRON["WANTED"]) > 0) wanted[path] = 1 }
    length($0) > ENVIRON["LONG"] { print substr($0, index($0, "\t") + 1, 61) > ENVIRON["WHICH"]; exit 1 }
    !/^H 1[02]/ || ("/" tolower(substr($0, index($0, "\t") + 1))) in wanted' > "$TMP/wanted" || { too_long "the name "; return 1; }
  mapfile -t ENTRIES < "$TMP/wanted"
  for entry in "${ENTRIES[@]}"; do
    [[ "$entry" == *$'\001'* ]] || continue
    mapfile -t -d '' ENTRIES < "$TMP/list"
    break
  done
}
update_index() {  # <checkout> <git directory> <index> <option> [<path>…]
  (( $# > 4 )) || return 0
  printf '%s\0' "${@:5}" | GIT_INDEX_FILE="${STAND[$2]}/$3" gw "$2" "$1" update-index "$4" -z --stdin >/dev/null 2>"$TMP/err"
}

# unknown <checkout> <git directory>: sets UNKNOWN to the number of files that git does not know
# in the submodules of HOLLOW.
UNKNOWN=0
unknown() {
  UNKNOWN=0
  (( ${#HOLLOW[@]} > 0 )) || return 0
  GIT_INDEX_FILE="${STAND[$2]}/index.hollow" GIT_LITERAL_PATHSPECS=1 gw "$2" "$1" ls-files -z --others --exclude-standard -- "${HOLLOW[@]}" > "$TMP/list" 2>"$TMP/err" || return 1
  UNKNOWN="$(tr -cd '\000' < "$TMP/list" | wc -c)"
  entered
}

# entered, after a git that went through the files: whether it could look into every folder. It
# only warns of one that it could not, and says nothing of what is in there.
entered() {
  local line
  line="$(grep -m 1 '^warning: could not open directory' "$TMP/err")" || return 0
  because "$(words "$line")"
}
# files <checkout> <git directory> <where>: what git status sees, every option of
# it named, and what take_index found moved, each path once. With --ignored it also lists
# the ignored files, last, and a folder alone where a rule matches the folder itself: those
# are for ignored(). LISTED says that git's list is whole; it is in $TMP/status.
LISTED=""
files() {
  local entry rc change=0 untracked=0
  local -a options=(--porcelain=v1 -z --untracked-files=all --ignore-submodules=dirty --no-renames)
  LISTED=""
  take_index "$1" "$2" || { unread "$3" "the index: $(reason)"; return; }
  [[ -z "$SINCE" ]] || options+=(--ignored=matching)
  gw "$2" "$1" status "${options[@]}" > "$TMP/status" 2>"$TMP/err"; rc=$?
  if [[ "$rc" == 0 ]] && entered; then LISTED=1; else unread "$3" "git status: $(reason)"; fi
  # One that git found changed as well is one.
  encoded "${!MOVED[@]}" > "$TMP/moved"
  tr '\n\000' '\001\n' < "$TMP/status" | MOVED="$TMP/moved" FILTERED="$TMP/filtered" awk '
    /^!! / { next }
    /^\?\? / { untracked++; next }
    { change++; changed[substr($0, 4)] = 1 }
    END {
      while ((getline path < ENVIRON["MOVED"]) > 0) if (path != "" && !(substr(path, 2) in changed)) change++
      path = ""
      while ((getline path < ENVIRON["FILTERED"]) > 0) if (!(path in changed)) break
      print change + 0, untracked + 0
      if (path != "" && !(path in changed)) print path
    }' > "$TMP/counted" || unread "$3" "git status: its list cannot be read"
  # The path on a line of its own, as it is: one can be of spaces alone.
  { IFS=' ' read -r change untracked; IFS= read -r entry; } < "$TMP/counted"
  [[ -z "$entry" ]] || unread "$3" "$(shown "$entry") was touched, and nobody can say whether it changed, since its filter does not run here"
  unknown "$1" "$2" || unread "$3" "the submodules that are not checked out: $(reason)"
  untracked=$(( untracked + UNKNOWN ))
  (( change == 0 )) || work "$3" change "$change"
  (( untracked == 0 )) || work "$3" untracked "$untracked"
}
# ignored <checkout> <git directory> <where>, after files: the records of its ignored files.
# There can be very many, so tr, awk, find and stat do it, by lines, as in touched; bash takes
# a step only for a name with a newline or a \001 in it, which it fetches from git's list. A
# file belongs to the folder in the list that it lies in, if to any; or to a repository inside
# with a checkout, which is asked by itself. The ways are the folders that lead to what is in
# the list, from ROOT on, which is not one of them. With --walked nothing of it is asked for
# its change time, and no ignored folder looked into: what is in the list of what is later is
# later. awk gets that as a change time of 2, or of 0, and a moment of 1.
ignored() {
  local prefix="" i way up=. since="$SINCE"
  local -a odd=() files=() folders=() ways=()
  local -A passed=()
  [[ "$3" == . ]] || prefix="${1#"$ROOT/"}/"
  [[ -n "$LISTED" ]] || { unread "$3" "the ignored files: git could not list them"; return; }
  printf -v i '%(%s)T' -1
  (( 10#${SINCE%%.*} <= i )) || { unread "$3" "the ignored files: the moment to compare them with is still to come"; return; }
  if [[ -n "$WALKED" ]]; then read_later || { unread "$3" "the ignored files: the list of what is later is not there, was cut short, or is for another moment"; return; }; since=1; fi
  if (( ${#HOLLOW[@]} > 0 )); then
    GIT_INDEX_FILE="${STAND[$2]}/index.hollow" GIT_LITERAL_PATHSPECS=1 gw "$2" "$1" status --porcelain=v1 -z --untracked-files=all \
      --ignore-submodules=all --no-renames --ignored=matching -- "${HOLLOW[@]}" >> "$TMP/status" 2>"$TMP/err" && entered || { unread "$3" "the ignored files: $(reason)"; return; }
  fi
  for i in files folders ways odd listed; do : > "$TMP/$i"; done
  tr '\n\000' '\001\n' < "$TMP/status" | FILES="$TMP/files" FOLDERS="$TMP/folders" WAYS="$TMP/ways" ODD="$TMP/odd" LISTED="$TMP/listed" awk '
    !sub(/^!! /, "") { next }
    { folder = sub(/\/$/, ""); if (folder) print > ENVIRON["LISTED"] }
    index($0, "\001") { print NR > ENVIRON["ODD"]; next }
    {
      print "./" $0 > (folder ? ENVIRON["FOLDERS"] : ENVIRON["FILES"])
      while (sub(/\/[^\/]*$/, "") && !($0 in seen)) { seen[$0] = 1; print "./" $0 > ENVIRON["WAYS"] }
    }' || { unread "$3" "the ignored files: git's list cannot be read"; return; }
  mapfile -t odd < "$TMP/odd"
  if (( ${#odd[@]} > 0 )); then
    i=0 up=0
    while IFS= read -r -d '' way; do
      (( ++i == ${odd[up]} )) || continue
      way="./${way#'!! '}"
      if [[ "$way" == */ ]]; then way="${way%/}"; folders+=("$way"); else files+=("$way"); fi
      while way="${way%/*}"; [[ "$way" != . ]]; do [[ -n "${passed["$way"]:-}" ]] || ways+=("$way"); passed["$way"]=1; done
      (( ++up < ${#odd[@]} )) || break
    done < "$TMP/status"
    up=.
  fi
  for (( i = ${#1}; i > ${#ROOT}; )); do                   # the checkout itself, and what it lies in
    ways+=("./$up"); [[ "$up" == . ]] && up=.. || up+=/..
    way="${1:0:i}"; way="${way%/*}"; i=${#way}
  done
  encoded "${FOUND[@]#"$1"/}" > "$TMP/inside"
  { (( ${#ways[@]} == 0 )) || printf '%s\0' "${ways[@]}"; tr '\n' '\000' < "$TMP/ways"; } | times "$1" "$prefix" > "$TMP/way_times" \
    || { unread "$3" "the ignored files: not all of their folders could be asked for their change time"; return; }
  {
    { (( ${#files[@]} == 0 )) || printf '%s\0' "${files[@]}"
      tr '\n' '\000' < "$TMP/files"
      [[ -n "$WALKED" ]] || { (( ${#folders[@]} == 0 )) || printf '%s\0' "${folders[@]}"; tr '\n' '\000' < "$TMP/folders"; } \
        | (cd -- "$1" && xargs -0 -r sh -c 'exec find "$@" \( -type f -o -type l -o -type d \) -print0' sh 2>/dev/null)
    } | times "$1" "$prefix" && { [[ -z "$WALKED" ]] || PREFIX="./$(encoded "$prefix")" awk '
      index($0, ENVIRON["PREFIX"]) == 1 { print "- ./" substr($0, length(ENVIRON["PREFIX"]) + 1) }' "$TMP/later"; }
  } | LISTED="$TMP/listed" INSIDE="$TMP/inside" WAYS="$TMP/way_times" SINCE="$since" PREFIX="$(encoded "$prefix")" SINGLES="$SINGLES" awk '
      # As text and whole numbers: a number with a point loses the last digits. In the same
      # second, one without a fraction can be later.
      function later(time,   part, fraction) {
        split(time, part, "."); fraction = substr(part[2] "000000000", 1, 9)
        if (part[1] + 0 != second) return part[1] + 0 > second
        return fraction == "000000000" || (fraction "") > (since_fraction "")
      }
      function of(folder,   up) {                          # whose a file in it is: "/" for a repository
        if (folder in whose) return whose[folder]
        if (folder in inside) up = "/"
        else if (folder in listed) up = folder
        else { up = above(folder); if (up != "") up = of(up) }
        whose[folder] = up
        return up
      }
      function above(name) { return sub(/\/[^\/]*$/, "", name) ? name : "" }
      function came(folder,   is) {                        # whether it, or one on the way to it, is later
        if (folder == "") return outside
        if (folder in known) return known[folder]
        is = (folder in later_way) ? 1 : came(above(folder))
        known[folder] = is
        return is
      }
      function clean(name) { gsub(/[\001\t]/, "?", name); return name }
      BEGIN {
        split(ENVIRON["SINCE"], since, "."); second = since[1] + 0; since_fraction = substr(since[2] "000000000", 1, 9)
        while ((getline line < ENVIRON["INSIDE"]) > 0) inside[line] = 1
        while ((getline line < ENVIRON["LISTED"]) > 0) { listed[line] = 1; order[++folders] = line }
        while ((getline line < ENVIRON["WAYS"]) > 0) {
          i = index(line, " "); name = substr(line, i + 3)
          if (later(substr(line, 1, i - 1))) { if (name ~ /^\.(\.(\/\.\.)*)?$/) outside = 1; else later_way[name] = 1 }
        }
        prefix = ENVIRON["PREFIX"]
      }
      {
        i = index($0, " "); time = substr($0, 1, i - 1); name = substr($0, i + 3)
        if (name in inside) next
        folder = above(name); in_folder = (name in listed) ? name : folder == "" ? "" : of(folder)
        if (time == "-") { if (in_folder != "") n[in_folder]++ }          # from the list of what is later: all it has
        else if (in_folder != "") { if (later(time)) n[in_folder]++ }
        else if (later(time)) print "IGNORED\t" clean(prefix name)
        else if (came(folder)) came_with[++with] = name
        else if (ENVIRON["SINGLES"] != "") print "SINGLE\t" clean(prefix name)
      }
      END {
        # What is named for the sake of a folder on its way alone comes last.
        for (i = 1; i <= folders; i++) if (order[i] in n && !(order[i] in inside)) print "IGNORED\t" clean(prefix order[i]) "/\t" n[order[i]]
        for (i = 1; i <= with; i++) print "IGNORED\t" clean(prefix came_with[i])
        for (i = 1; i <= folders; i++) if (!(order[i] in n) && !(order[i] in inside) && came(above(order[i]))) print "IGNORED\t" clean(prefix order[i]) "/\t1"
      }'
  [[ "${PIPESTATUS[*]}" == '0 0' ]] || unread "$3" "the ignored files: not all of them could be asked for their change time"
}

# times <checkout> <its path in ROOT, with a / at its end, or nothing>: change_times, or with
# --walked "2 <name>" for what is in the list of what is later, and "0 <name>" for all else.
times() {
  [[ -n "$WALKED" ]] || { change_times "$1"; return; }
  tr '\n\000' '\001\n' | LATER="$TMP/later" PREFIX="$(encoded "$2")" awk '
    BEGIN { prefix = ENVIRON["PREFIX"]; while ((getline line < ENVIRON["LATER"]) > 0) later[substr(line, 3)] = 1 }
    {
      name = prefix substr($0, 3)
      if ($0 ~ /^\.\/\.(\.(\/\.\.)*)?$/) {                 # the checkout, or what it lies in
        name = substr(prefix, 1, length(prefix) - 1)
        for (up = $0; sub(/\.\.$/, "", up); sub(/\/$/, "", up)) sub(/\/[^\/]*$/, "", name)
      }
      print (name in later ? 2 : 0) " " $0
    }'
}

# ── What the copy was made with ──────────────────────────────────────────────

# git goes into a submodule by itself: with git status by the .git in its checkout, with a fetch by
# the name of the submodule too, which is a path below .git/modules. It goes by the settings that it
# finds there, and a launch has its own ready for the ones on the list alone. PLACES has those:
# modules/lib/, by its path in .git.
declare -A PLACES=()
# made_with: reads the list, and looks whether they are there, each a folder behind folders, and
# whether there is any other one in .git, wherever it lies: git takes a folder for one that has a
# HEAD, and objects or a commondir. Only a linked worktree's is no other one, whose commondir leads
# to a git directory of the list, or to the copy's own. A link to a folder counts as one more.
#   With --walked it searches nothing: that list has each HEAD, and each link in .git. Where the list is
# not whole, survey says so.
made_with() {
  local line way rest path place told=0
  local -a lines=()
  [[ -f "$MADE_WITH" && ! -L "$MADE_WITH" ]] && { mapfile -t lines < "$MADE_WITH"; } 2>/dev/null && [[ " ${lines[*]} " == *' config '* ]] \
    || { unread . "which git directories the copy was made with is not on record"; return; }
  for line in "${lines[@]}"; do [[ "$line" != modules/*/config ]] || PLACES["/${line%config}"]=1; done
  for line in "${!PLACES[@]}"; do
    way="$ROOT/.git" rest="${line#/}"
    while [[ -n "$rest" ]]; do
      way+="/${rest%%/*}" rest="${rest#*/}"
      [[ -d "$way" && ! -L "$way" ]] || { line="${line#/}"; unread . "$(shown ".git/${line%/}") is not where it was when the copy was made"; break; }
    done
  done
  # Not in the copy's own objects: no name of a submodule leads there, and there can be many. A HEAD in
  # any letters, since a disk that does not tell them apart has git find that one.
  if [[ -n "$WALKED" ]]; then
    [[ -r "$WALKED.found" ]] || return 0
    while IFS= read -r -d '' path; do
      [[ "$path" == ./.[gG][iI][tT]/* && "$path" != ./.[gG][iI][tT]/objects/* ]] && (( ${#path} <= LONG )) || continue
      [[ "${path##*/}" != [hH][eE][aA][dD] && ! -L "$ROOT/${path#./}" ]] || printf '%s\0' "$ROOT/.git/${path:7}"
    done < "$WALKED.found" > "$TMP/heads"
  else
    find "$ROOT/.git" -path "$ROOT/.git/objects" -prune -o \( -iname HEAD -o -type l \) -print0 > "$TMP/heads" 2>/dev/null \
      || unread . "which git directories are in .git could not be looked at"
  fi
  while IFS= read -r -d '' path; do
    if [[ -L "$path" && "${path##*/}" != [hH][eE][aA][dD] ]]; then
      [[ -d "$path" || ! -e "$path" ]] || continue
      path="${path#"$ROOT/.git/"}" way="is a link to a folder, or to nothing"
    else
      way="${path%/*}/" path="${path#"$ROOT/.git/"}"
      # A branch can be called objects: that is a file which nobody can run, and to git no objects.
      [[ "$path" == */* && ( -e "${way}HEAD" || -L "${way}HEAD" ) && ( -d "${way}objects" || -x "${way}objects" || -L "${way}objects" || -e "${way}commondir" || -L "${way}commondir" ) ]] || continue
      path="${path%/*}"
      [[ -z "${PLACES["/$path/"]:-}" ]] || continue
      if [[ "$path" == worktrees/* || "$path" == */worktrees/* ]]; then
        place="/${path%worktrees/*}"
        [[ "${path##*worktrees/}" == */* || ( "$place" != / && -z "${PLACES["$place"]:-}" ) || -e "${way}objects" || -L "${way}objects" ]] \
          || ! up_two "${way}commondir" || continue
      fi
      way="is a git directory that the copy was not made with"
    fi
    # Any number can be made.
    told=$(( told + 1 )); (( told <= 3 )) || break
    unread . "$(shown ".git/$path") $way"
  done < <(LC_ALL=C sort -z "$TMP/heads")
}
# up_two <commondir>: whether it is what git writes for a linked worktree, byte for byte: ../.. and
# the end of the line. git's own reading ends at a NUL, and a shell's passes over it.
up_two() { [[ -f "$1" && ! -L "$1" && "$(od -An -v -tx1 -N 7 "$1" 2>/dev/null | tr -d ' \n')" == 2e2e2f2e2e0a ]]; }
# led_as_made <checkout> <path of a submodule in it>: whether git comes from there to one of them. By
# the very line that git writes, for the same reason.
led_as_made() {
  local at="$1/$2" real="" gd="" where rest up=""
  [[ -e "$at/.git" || -L "$at/.git" ]] || return 0
  where_of "$at" where
  if [[ -f "$at/.git" && ! -L "$at/.git" ]] && physical "$at" real && [[ "$real" == "$at" ]] && git_dir_of "$at" gd && [[ "$gd" == "$ROOT/.git/"* && -n "${PLACES["/${gd#"$ROOT/.git/"}/"]:-}" ]]; then
    rest="$where/"; while [[ -n "$rest" ]]; do up+=../ rest="${rest#*/}"; done
    ! printf 'gitdir: %s\n' "$up.git/${gd#"$ROOT/.git/"}" | cmp -s - "$at/.git" || return 0
  fi
  unread "$where" "its .git does not lead to a git directory that the copy was made with"
}

# ── The whole ────────────────────────────────────────────────────────────────

DIR="${1:-}" SINCE="" SINGLES="" WALKED="" MADE_WITH=""
case "$DIR" in
  -h|--help) usage; exit 0 ;;
  ''|-*) usage >&2; exit 1 ;;
esac
shift
while (( $# > 0 )); do
  if [[ "$1" == --first ]]; then FIRST=1; shift
  elif [[ "$1" == --ignored && "${2:-}" =~ ^[0-9]{1,11}(\.[0-9]{1,9})?$ ]]; then SINCE="$2"; shift 2
  elif [[ "$1" == --singles && -n "$SINCE" ]]; then SINGLES=1; shift
  elif [[ "$1" == --walked && -n "${2:-}" ]]; then WALKED="$2"; shift 2
  elif [[ "$1" == --made-with && -n "${2:-}" ]]; then MADE_WITH="$2"; shift 2
  else usage >&2; exit 1; fi
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-judge.XXXXXX")" && [[ -n "$TMP" ]] || { printf 'copy-judge: cannot make a private directory\n' >&2; exit 1; }
trap 'rm -rf "${TMP:?}"' EXIT

# What points git at another repository, should the caller have it set, and what
# makes `cd` print.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_SHALLOW_FILE CDPATH
# From here on no git reads any configuration but the ones written here.
declare -A FAR=()
settings "$TMP/user" || { unread . "the caller's git configuration: $(reason)"; finish; }
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
# What git-lfs would make of a file, which git asks for where it has to compare contents:
# the pointer. An empty file stays as it is, and one that is a pointer already. git starts
# it at the top of the checkout, and quotes the name.
export POINTER="$TMP/pointer"
cat > "$POINTER" <<'SH'
spec='version https://git-lfs.github.com/spec/v1'
size="$(wc -c < "./$1")" && size=$(( size )) || exit 1
[ "$size" -gt 0 ] || exit 0
if [ "$size" -lt 1024 ] && [ "$(head -n 1 < "./$1" | tr -d '\000')" = "$spec" ]; then exec cat < "./$1"; fi
if command -v sha256sum >/dev/null 2>&1; then sum="$(sha256sum < "./$1")"; else sum="$(shasum -a 256 < "./$1")"; fi || exit 1
printf '%s\noid sha256:%s\nsize %s\n' "$spec" "${sum%% *}" "$size"
SH
printf '[filter "lfs"]\n\tclean = sh \\"$POINTER\\" %%f\n' >> "$TMP/user"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/user" GIT_PAGER=cat
# Nothing is written or fetched, and no replace ref or graft makes a commit that
# is on no remote look like an ancestor of one that is.
export GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none
export GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/nonexistent/ai-containers-no-grafts

physical "$DIR" ROOT || { unread . "no such folder, or it may not be entered"; finish; }
# A copy's own .git is a directory; a file would name a git directory elsewhere.
[[ -d "$ROOT/.git" && ! -L "$ROOT/.git" ]] || { unread . "it has no .git directory"; finish; }

# What needs no walk through the files comes first: on a Mac that walk takes
# minutes when Docker's machine has just started. While one git directory may not
# be opened, no git goes through the files either: it would open that one too.
# With --first a link is said before what cannot be read for it, where there is a list.
[[ -z "$FIRST" || -z "$WALKED" ]] || links
[[ -z "$MADE_WITH" ]] || made_with
judge_repository "$ROOT/.git" . "$ROOT"
enough
[[ -n "$FIRST" && -n "$WALKED" ]] || links
enough
[[ -z "$UNSAFE" ]] || finish
survey || finish
judge_found
[[ -z "$UNSAFE" ]] || finish
LIMIT=()                           # git status takes as long as the files do
for i in "${!CO_DIR[@]}"; do
  enough                           # not after the last one: then it is whole
  where_of "${CO_DIR[i]}" where
  # shellcheck disable=SC2154  # where: set by where_of(), through a nameref
  files "${CO_DIR[i]}" "${CO_GIT[i]}" "$where"
  [[ -z "$SINCE" ]] || ignored "${CO_DIR[i]}" "${CO_GIT[i]}" "$where"
done
finish
