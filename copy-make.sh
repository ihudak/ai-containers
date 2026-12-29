#!/usr/bin/env bash
# copy-make.sh — one separate copy of one git repository.
#
# With SANDBOX_COPIES each container works in a copy of its own of the user's
# repositories. The launcher makes one with this, on the host, from the user's own
# folder, the original. Two things hold whatever the original looks like:
#   - nothing in the original changes, not even for a moment;
#   - nothing that this script brings leads to it: no hard link, no borrowed objects, no
#     link into it. A container can write to all it is given. (A link that is tracked is as
#     the branch has it, and on the host it can lead anywhere, also there.)
# And copy-judge.sh finds nothing unfinished in a fresh copy, or the next launch
# would pass over a set that nobody has used yet.
#
# ── WHAT A COPY IS ───────────────────────────────────────────────────────────
# A repository on the default branch at the remote's tip, with all of the remote's
# branches and tags as the original knows them, its LFS objects and submodules, and the
# files that git ignores. The original's own branches, stashes, worktrees, edits and
# untracked files stay where they are. (All objects are copied, so what only those had
# can lie in the copy's object folder as well, under no name, until git tidies up.)
#   A user may open a copy in an editor, which runs git there by itself, on the host. So of
# the original's settings the copy has only those that typed() knows, and its hooks folder is
# empty. The container gets all settings and hooks: with --for-container they are written to
# a folder of their own, which the launcher mounts over the copy's.
#
# ── WHY NOT `git clone`, NOR `git fetch` ─────────────────────────────────────
# A clone hard-links or borrows the objects or writes them all anew, takes the
# original's own branches for the remote's, and leaves settings, hooks and ignored
# files behind. Copied by cp, the packs take no time and no room where the disk
# can share blocks (APFS, btrfs, XFS), and git reads them once. A fetch asks for each ref whether all of its
# history is there: 12 s for the 2,100 refs of a repository whose objects cp had
# copied in 0.04 s. So the refs are written here.
#
# ── WHAT A CONTAINER CAN HAVE PLANTED ────────────────────────────────────────
# Anything, anywhere in the original, .git with its settings and hooks included, and at any
# moment, also while this runs: .git/config is read-only only in a container that found it
# there. A link names a place on the host that no container sees, but this script could; a
# .git that is a file names any repository. And the branch itself can have links in every
# place. Three rules keep all that in, and a last look:
#   READING. All that comes from the original is opened by haul(), which copies folder by
#     folder, and never through a link. That rests on this: whoever puts another thing in the
#     place of a name, or takes one away, renews the change time of the folder that has the name,
#     and nobody can set that time. A folder is entered, asks where it is by going up from
#     there, which nobody can turn, and is held open; before its files are copied and after,
#     it is asked for its change time, itself and not by its path. Where that is the same,
#     each name was one thing all the while. Where it is not, what came is removed, and that
#     folder is copied once more, by itself. One that is never quiet is left out, with a
#     WARNING, or ends the copy, where there is none without it. The check needs a disk that
#     gives a change after the question another time than one before it. macOS's does. Linux
#     goes by a tick of some milliseconds, so there is a pause after the question, and a
#     longer one where a disk keeps whole seconds, or stat shows no others.
#       A single file of git's that is away over both questions, packed-refs or HEAD say, counts
#     as one that the repository does not have: git itself puts a new one in its place by a
#     rename, so only somebody else takes one away.
#       git reads what was copied, in a stand-in for the git directory with settings written
#     here, as in copy-judge.sh. Some things it opens in place: HEAD, for the user's settings
#     that ask where they are; a file of the user's own settings, should that lie in the
#     original; and in the checkout, for the names of what is ignored, the .gitignore files, and
#     .git, HEAD, commondir and config of each repository that lies there. Each can be a pipe,
#     and a newer git can open more. So every git has a time limit, but where it starts a filter;
#     and so has every look at a path that a container can have written: it can name a disk that
#     does not answer.
#   WRITING. All that is written here goes through gate(), by real folders alone. git writes
#     first, where there is nothing yet. What can have been planted comes when no git runs any
#     more, and the modes of folders come last of all.
#   RUNNING. A launch asks nobody before the filters run, without which files are not what
#     they should be. What runs is a filter of the user's own configuration, global or
#     system, and git-lfs and git-crypt, where the original's settings have exactly what these
#     write there themselves: then a text of this script's runs, not that one. All of them
#     start in an empty folder, not in the copy, where an agent can have committed any program
#     under any name. Programs are looked up in the user's PATH without the folders in it that
#     lie in the original. A filter that decrypts does so with whatever an agent has committed
#     for it, and the container sees the plain text. git itself runs no hook, no monitor and
#     no protocol, so it fetches nothing for a partial clone either.
#   THE LAST LOOK. When all is there, the copy is looked at as it lies on the disk: whatever git
#     would take for a repository in it has to be one that this script has made, or has nothing
#     in it but what the branch has. See last_look().
#   THE OBJECTS. No name of one comes from the original, for a container can have put another
#     content under the name of a file's: git gives each its name anew, see objects(). So what is
#     in the copy is what its commits say. But that the branch is what origin has nobody can tell
#     without the network: a container can have made a commit, and refs/remotes/origin/main name it.
# All this is at work in a process group of its own, which ends when this script does, however
# that ends, and with it a filter that hangs. The terminal answers nobody there. Until it ends
# well all lies in folders with mode 700, which go if it does not.
#
# ── WHAT IS LEFT OUT, OR DIFFERENT ───────────────────────────────────────────
# With a WARNING or a NOTE, which name the first and how many there are:
#   - links in the git directory, and among the hooks;
#   - of submodules: those in submodules; those whose name is not plain, or leads into
#     another's; those with a git directory elsewhere than in .git/modules; and one whose
#     commit the original does not have. git in the container brings each of them;
#   - ignored files that the default branch does not ignore, or that have something of its
#     own in their place or on their way, also where a sparse checkout leaves that out. (But a
#     folder that hides itself, by a .gitignore of its own in it, comes, which a NOTE says: see
#     hidden());
#   - all of them, where git cannot tell them from tracked ones: see wanted();
#   - ignored links into the original, or to a folder above it, by a whole path, or by a
#     relative one that leads there from where the copy lies; and those of which nobody could
#     tell. (This is for whoever works in a copy on the host. An agent can make any link later);
#   - settings of more than 8000 letters;
#   - folders in which too many others lie one in the other, with too many files, or whose path
#     is too long where the copy lies;
#   - ignored files that may not be read, and the files of folders that somebody kept
#     changing, or that went meanwhile;
#   - of two names that the copy's disk takes for one, as macOS's do with x and X, the second.
#     So nothing gets into the copy's .git by another spelling;
#   - what is in an ignored folder that another disk is mounted at;
#   - objects and packs that are broken or have a false name, where the files need none of
#     them, and git-lfs's files that are not what their names say;
#   - the content of LFS files that the original does not have; they are pointers then;
#   - what a filter would have made of files, where it does not run;
#   - from the settings that the host goes by, the address of every remote, and what makes a
#     partial clone of it. The container has them, and fetches, pushes and asks there: see kept().
# In ignored folders, with a NOTE for the repositories alone:
#   - every folder that git takes for a repository, linked worktrees, the folders of other
#     version controls (.hg, .jj, .svn …), pipes, sockets and devices.
# Without a word:
#   - the original's notes, its refs/replace/*, and the branches of other remotes;
#   - whatever else is in .git: of info/ all but exclude, attributes and sparse-checkout;
#     rerere's record; git-annex's and git-svn's folders;
#   - lfs.storage: LFS objects come from .git/lfs alone, and the copy's lie there;
#   - core.excludesFile: its lines go to info/exclude, where copy-judge.sh sees them. It
#     counts where .git/config itself names it and it lies in the original;
#   - a reftable: the copy's refs are files, which the git of older images can read;
#   - the dates, extended attributes, flags and access lists of folders, all of which are made
#     anew. One that is ignored, or has ignored files in it, has the original's mode (its owner
#     can always write into the second kind); any other that is git's has the mode git gives it.
#     Where the original's has an access list, the copy's gives rights to its owner alone: with
#     a list, the mode does not say who may do what;
#   - locks (macOS's uchg and uappnd) and macOS's access lists of files, or nobody could
#     remove the copy. So on macOS a file that a list keeps somebody from reading can be read
#     by whom its mode lets, where the folders above it let him through. All else that `cp -p`
#     keeps files keep.
# Whoever makes the copy waits no more than an hour, or SANDBOX_COPIES_MINUTES, and is told what is
# done meanwhile: see late().
# How large all of it is does not matter here: an agent can fill the disk by itself, from its
# container, and where a copy fails for that, what came goes again. Lists that are read whole
# have a limit: see all_of().
# There is no copy where the original borrows objects of another repository, where its disk
# has no lasting name for a folder, or where git's own files are links or larger than any git
# writes. A tracked file is as git has it, a link by an absolute path among them, and a bare
# repository that is tracked file by file, of which a WARNING tells; and a setting
# that names a file by one keeps naming it, though in the container nothing is there.
set -uo pipefail
unset CDPATH                       # a relative cd follows it, and prints the folder
# In a language of UTF-8 bash up to 5.2 takes the end of a record for a part of the letter in
# whose middle a name breaks off, as old names in Latin-1 seem to, and the next record is lost
# with it; [a-z] has other letters in each language; and a number can have a comma. So all is
# read and written as bytes here. A filter of the user's alone gets his language: see as_git().
THEIR_LANGUAGE="${LC_ALL:-${LC_CTYPE:-${LANG:-C}}}"
# On a Mac bash turns each name that a * finds from the disk's form into that of the language. For
# C it has no way to, and looks for one anew at each name, which takes longer than all else here.
# One that it has found in another language it keeps; and by this one it changes no name, for what
# is not ASCII it leaves as it is.
[[ "$OSTYPE" != darwin* ]] || { LC_ALL=en_US.US-ASCII; : /*; } 2>/dev/null
export LC_ALL=C
# The original is held open before anything else is done, and is that folder from here on,
# whatever its path leads to later: see hold(). Before the version of bash is asked for, so
# for any bash; and by no program that stands in the PATH.
FROM="" HERE=""
for arg in "$@"; do case "$arg" in -*) ;; *) FROM="$arg"; break ;; esac; done
if [[ -n "$FROM" ]] && { exec 8<"$FROM/."; } 2>/dev/null; then
  HERE=/dev/fd/8
  [[ "$OSTYPE" != darwin* ]] || HERE="/.vol/$(/usr/bin/stat -f %d/%i <&8)"
fi
# A container can have put anything into it, and a relative path leads into the folder this
# was started in, which may be that. So no program comes from there, and no temporary file
# lies there.
apart() {  # <folder>, in a process of its own: goes there; 1 where it is not there, or as above
  local way
  [[ "$1" == /* ]] && cd -P -- "$1" 2>/dev/null || return 1
  way="$PWD"
  while [[ -n "$way" ]]; do [[ -z "$HERE" || ! "$way" -ef "$HERE" ]] || return 1; way="${way%/*}"; done
}
[[ -z "${TMPDIR:-}" ]] || ( apart "$TMPDIR" ) || export TMPDIR=/tmp
PATH="$(set -f; IFS=: kept=""; for entry in $PATH; do ! apart "$entry" || kept+=":$entry"; done; printf '%s' "${kept#:}")"
# A program in the PATH can be one that looks in the folder it is started in for what to run, as
# those of version managers do (.tool-versions). So from here on that is no folder of the
# original's or of the copy's, but for cp, head and find where carry() has to be in one: these
# are looked up here, once.
ENGINE="${BASH_SOURCE[0]%/*}"; [[ "$ENGINE" != "${BASH_SOURCE[0]}" ]] || ENGINE=.
ENGINE="$(cd -P -- "$ENGINE" && pwd -P)" && START="$(pwd -P)" && cd / || exit 1
[[ -z "$FROM" || "$FROM" == /* ]] || FROM="$START/$FROM"
hash cp head find 2>/dev/null

# shellcheck source=sandbox-common.sh
source "$ENGINE/sandbox-common.sh"
shopt -s nullglob dotglob
shopt -s lastpipe                  # so that the end of a pipe can end the script, and set variables
exec </dev/null                    # nothing here may wait for the caller's input

usage() {
  cat <<'USAGE'
Usage: copy-make.sh [<option>…] <original> <dest>

Makes <dest>, a separate copy of the git repository <original>, without the
network. The folder that <dest> goes into has to be there. <dest> itself is not, or it is
an empty folder of yours with mode 700: that one stays, and is empty again if the copy
cannot be made. The same holds for the folder of --for-container.

  --no-ignored              leaves out the files that git ignores
  --original-id='<n> <n>'   the device and inode numbers of the folder that <original>
                            has to be, or there is no copy
  --for-container=<folder>  makes this folder too, with the original's own settings and
                            hooks, which are not in the copy: git on the host would run
                            what they name. Each line of <folder>/mounts is a path that
                            is in <folder> and in <dest>/.git: a container that has the
                            first over the second, read-only, has them all

Exit status: 0  the copy stands
             1  it could not be made: ERROR: on stderr, and what was made is gone again
             3  nothing to copy; one word on stdout says why:
                  not-git    <original> is no git repository
                  not-top    it is a folder inside one, or a bare one
                  no-origin  it has no remote named origin
             4  as 1, and <original> is not the folder that --original-id names, from
                the start or by now
             5  as 1, for something in <original> that a container can have put there
What a copy had to do without, a NOTE: or WARNING: on stderr says.

SANDBOX_COPIES_MINUTES is how long it may take, 60 unless it is set, and 1440 at most.
USAGE
}

# ── Messages, and the end ────────────────────────────────────────────────────

TMP="" ERR="" DEST="" SIDE="" MADE=() GIVEN=() WORKER="" OWNER="$BASHPID"
exec {VOICE}>&2                    # also where stderr goes to $ERR at this moment
say() { printf '%s: %s\n' "$1" "$2" >&"$VOICE"; }         # ERROR|WARNING|NOTE <text>
die() { not_stuck; say ERROR "$1"; exit 1; }
# refuse <text>: the same for what a container can have brought about, by whatever it wrote into
# the original or took away there: status 5. Whoever is told of a way to do without copies then
# would be told so by the container. failed <text>, with what $ERR says: the same, but where a
# disk is full.
refuse() { not_stuck; say ERROR "$1"; over; exit 5; }
failed() {
  not_stuck
  say ERROR "$1"
  over
  ! late || exit 5
  ! disk_full || { say ERROR "there is no room on the disk of $(_ac_term "$FULL")"; exit 1; }
  exit 5
}
# disk_full: whether the disk of the copy, or that of the temporary folder, has no room. The
# disk is asked, not the message: a name can stand in that, with any words in it, and nothing
# may rest on them.
# Sets FULL to the folder.
FULL=""
disk_full() {
  for FULL in "$TMP" "$DEST"; do
    [[ -d "$FULL" ]] || continue
    ! low 10240 -Pk || return 0
    [[ "${STAT[1]}" != -c ]] || ! low 20 -Pi || return 0   # numbers for files, which a Mac's disk has always
  done
  FULL=""; return 1
}
low() {  # <least> <option of df>: whether that says of the disk of FULL that it has less
  local said; said="$(timed 20 room "$2" 2>/dev/null)"
  awk -v least="$1" '{ for (i = 2; i <= NF; i++) if ($i ~ /^[0-9]+%$/ && $(i - 1) ~ /^-?[0-9]+$/) { if ($(i - 1) < least) low = 1; break } } END { exit !low }' <<< "$said"
}
room() { exec df "$1" "$FULL"; }
# because <text>: puts a reason of this script's own into $ERR, with a letter before it that no
# program begins with. What a container chose is in it by shown().
because() { printf '\002%s\n' "$1" > "$ERR"; }
# reason: what the last command left in $ERR: a reason of ours, or a program's words, as such:
# what git gave up at, else the first line.
reason() {
  local line first="" ours=""
  while IFS= read -r line; do
    [[ -n "$first" || "$line" != $'\002'* ]] || { ours=1 line="${line:1}"; }
    if [[ -n "$ours" ]]; then printf '%s%s' "${first:+$'\n'}" "$(_ac_term "${line:0:3000}")"; first=1; continue; fi
    [[ "$line" != 'fatal: '* ]] || { first="$line"; break; }
    first="${first:-$line}"
  done < "$ERR"
  [[ -z "$ours" ]] || return 0
  # git goes on after that, and what it says then is of an object that it could not read for it.
  line="$(grep -a -m 1 'attempting to allocate .* over limit ' "$ERR" 2>/dev/null)" && first="$line"
  if [[ -n "$first" ]]; then
    shown "$(its_words "$first")"
    [[ "$first" != *'attempting to allocate '*' over limit '* ]] || printf '. (For one thing git takes no more than 1 GB of memory here, since a container can have made one that takes all there is)'
  else printf 'it failed, and did not say why'; fi
}
# shown <text>: one that a container can have written, or the name of a thing that it can have
# made, for a message. No longer than anybody would read, which is seen to first: replacing
# what a terminal obeys takes minutes for some MB. And in quotes, unless it has nothing but
# what most paths are made of: else it could read like a sentence of this script's own, with
# something to run in it.
shown() {
  local text="$1" more=""
  # An address can have a password in it, or a token.
  (( ${#text} <= 5000 )) || text="${text:0:5000}"
  while [[ "$text" =~ ^(.*://)[^/[:space:]]*@(.*)$ ]]; do text="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"; done
  if (( ${#text} > 500 )); then
    text="${text:0:500}" more=…
    while [[ "$text" == *[$'\x80'-$'\xbf'] ]]; do text="${text%?}"; done; text="${text%[$'\xc0'-$'\xff']}"    # no half of a letter
  fi
  text="$(_ac_term "$text")"
  [[ -n "$text" && "$text" != *[!A-Za-z0-9._/@+=:,%~-]* ]] || { text="${text//\\/\\\\}"; text="\"${text//\"/\\\"}\""; }
  printf '%s%s' "$text" "$more"
}
and_more() {  # <the first of them> <how many>; one of UNSET or NOT_KEPT begins with words of ours
  case "$1" in
    'the setting '*) printf 'the setting '; shown "${1#the setting }" ;;
    'the hook '*) printf 'the hook '; shown "${1#the hook }" ;;
    *) shown "$1" ;;
  esac
  (( $2 < 2 )) || printf ' and %s more' "$(( $2 - 1 ))"
}
some() {  # <WARNING|NOTE> <text> [<path>]…: says it with the first of them, where there is any
  (( $# < 3 )) || say "$1" "$2: $(and_more "$3" "$(( $# - 2 ))")"
}
# some_said <WARNING|NOTE> <text> [<words>]…: the same, where the words went through shown() and
# reason() before: a second time would put quotes round their quotes.
some_said() { (( $# < 3 )) || say "$1" "$2: $3$( (( $# < 4 )) || printf ' and %s more' "$(( $# - 3 ))")"; }
# some_run <WARNING|NOTE> <text> <command> [<path>]…: the same, with a command on a line of its own.
some_run() { (( $# < 4 )) || say "$1" "$2: $(and_more "$4" "$(( $# - 3 ))")"$'\n'"  ${3//$'\n'/$'\n'  }"; }
# left_out <why> [<path>]…: a WARNING for each, as far as anybody would read them.
left_out() {
  local why="$1" i; shift
  local -a those=("$@")
  for (( i = 0; i < $# && i < 20; i++ )); do say WARNING "not in the copy, since $why: $(shown "${those[i]}")"; done
  (( $# <= 20 )) || say WARNING "and $(( $# - 20 )) more like it"
}
# One end for the whole of a run, whatever takes long in it, for a container can make each step
# take as long as it likes. The user can have more. BEGAN is when the work did; before that all is
# short.
#   late: whether that is over. over says so, after what was at work. at <what is done now>: every
# step that can be long says that here, and whoever waits is told, after half a minute, and then
# each time after as long again, but no less often than every five minutes. in_time: both of these,
# for each round of a loop that can be a long one, in whichever process: the end where time is up.
# HAS_IGNORED is set once ignored files have a part in how long it takes.
MINUTES="${SANDBOX_COPIES_MINUTES:-60}" BEGAN="" AT="" PART="" HAS_IGNORED=""
SAY_AT=30
NO_IGNORED=--no-ignored            # what whoever started this can type for that; the launcher's user another word
without() { [[ -z "$HAS_IGNORED" ]] || printf '. With %s a copy has none of the files that git ignores, and takes less time' "$NO_IGNORED"; }
late() { [[ -n "$BEGAN" ]] && (( SECONDS - BEGAN >= MINUTES * 60 )); }
over() { ! late || say ERROR "$(all_over)"; }
all_over() {
  local more=$(( MINUTES < 720 ? MINUTES * 2 : 1440 ))
  if (( MINUTES == 1 )); then printf 'a copy has 1 minute, and that is over. '; else printf 'a copy has %s minutes, and they are over. ' "$MINUTES"; fi
  (( MINUTES >= 1440 )) && printf 'It can have no more' || printf 'SANDBOX_COPIES_MINUTES=%s gives it more' "$more"
  without
}
at() { AT="$PART$1"; still; }
still() {
  [[ -n "$BEGAN" && -n "$AT" ]] && (( SECONDS - BEGAN >= SAY_AT )) || return 0
  # Whichever process sees that it is time.
  ! ( set -C; : > "$TMP/said.$SAY_AT" ) 2>/dev/null || say NOTE "still copying, after $(( (SECONDS - BEGAN) / 60 )):$(printf %02d "$(( (SECONDS - BEGAN) % 60 ))") minutes: $AT$(without)"
  SAY_AT=$(( SAY_AT < 300 ? SAY_AT * 2 : SAY_AT + 300 ))
}
still_at() { [[ -z "$BEGAN" ]] || (( SECONDS - BEGAN < SAY_AT )) || at "it is at $(shown "$1")"; }    # <folder>
in_time() { ! late || no_time; still; }
no_time() {
  ( set -C; printf 'the copying was at this step: %s. And %s\n' "$AT" "$(all_over)" > "$TMP/stuck" ) 2>/dev/null
  [[ "$BASHPID" == "$WORK" ]] || kill -USR1 "$WORK"
  exit 5
}
so_long() { printf 'the copying was at %s' "$(shown "$1")"; }
# timed <seconds> <function> [<argument>]…: runs that in a process of its own, which another
# command can take the place of, and ends it after so long, or when the run is late, with status
# 124. Where it is late already nothing starts any more, for many short ones take long too. The
# pipe tells its process, and by its end the function's: a read waits for that, and costs no time.
timed() {
  local pid out err most="$1" until over="" slice
  local -a ended=()
  ! late || no_time
  [[ -z "$BEGAN" ]] || (( most <= BEGAN + MINUTES * 60 - SECONDS )) || most=$(( BEGAN + MINUTES * 60 - SECONDS ))
  exec {out}>&1 {err}>&2
  {
    { printf '%s\n' "$BASHPID"; exec 9>&1 >&"$out" 2>&"$err" {out}>&- {err}>&-; "${@:2}"; } | {
      IFS= read -r pid; until=$(( SECONDS + most ))
      while slice=$(( until - SECONDS )); do
        (( slice > 0 )) || { over=1; kill -KILL "$pid"; break; }
        (( slice <= 5 )) || slice=5
        IFS= read -r -t "$slice" _; (( $? > 128 )) || break
        still
      done
      [[ -z "$over" ]]
    }
    ended=("${PIPESTATUS[@]}")
    (( ended[0] <= 128 )) || jobs >/dev/null               # as in watched()
  } 2>/dev/null
  exec {out}>&- {err}>&-
  (( ended[1] == 0 )) || return 124
  return "${ended[0]}"
}
# stuck <seconds> <when it began> <arguments of git>: the end, where that has waited for so long. Any process
# of the script's can find that, two in one pipe at the same moment, and WORK, which has started
# them, ends with it: by a signal, and since some versions of bash lose one that comes while
# they read what a process prints, by a file as well, which not_stuck asks for. leave() says what
# is in it, so that it is said once.
WORK="$BASHPID"
not_stuck() { [[ -z "$TMP" || ! -s "$TMP/stuck" ]] || exit 5; }
stuck() {
  ( set -C; printf '%s\n' "git had not ended after $(( SECONDS - ${2} )) seconds, so there is no copy. A file that it opens by itself can be a pipe, or its disk does not answer. It was: git $(shown "${*:3}")$(! late || printf '. And %s' "$(all_over)")" > "$TMP/stuck" ) 2>/dev/null
  [[ "$BASHPID" == "$WORK" ]] || kill -USR1 "$WORK"
  exit 5
}
# end_worker: asks all that is at work to end, and a moment later ends it. bash itself
# has something to say of a job that was killed, which is nobody's business.
end_worker() {
  local i
  kill -TERM -- "-$WORKER" || return 0                     # nobody is left
  sleep 0.2
  kill -KILL -- "-$WORKER"
  wait "$WORKER"
  for (( i = 0; i < 20; i++ )); do kill -0 -- "-$WORKER" || break; sleep 0.1; done
} 2>/dev/null
leave() {
  local rc=$? half
  [[ "$BASHPID" == "$OWNER" ]] || return
  trap '' INT TERM HUP
  set +m
  [[ "$rc" == 0 || -z "$WORKER" ]] || end_worker
  [[ "$rc" == 0 ]] || for half in "${MADE[@]}"; do
    undone "$half"
    case $? in
      0) ;;
      2) say ERROR "something else is in the place of the copy by now, and stays as it is: $(_ac_term "$half"). The copy was moved from there, and is an empty folder" ;;
      *) say ERROR "half a copy is left, which could not be removed: $(_ac_term "$half")" ;;
    esac
  done
  [[ "$rc" == 0 || -z "$TMP" || ! -s "$TMP/stuck" ]] || say ERROR "$(<"$TMP/stuck")"
  # A folder that was there stays: whoever made it can count on it, and one that something is
  # mounted on cannot be removed.
  [[ "$rc" == 0 ]] || for half in "${GIVEN[@]}"; do
    emptied "${TOPS["$half"]}" || say ERROR "half a copy is left, which could not be removed, in $(_ac_term "$half")"
  done
  [[ -z "$TMP" ]] || undone "$TMP"
  [[ "$rc" == [15] && -n "$ID_ASKED" ]] || return
  [[ -z "$NOT_IT" && "$(timed 20 number_of "$FROM" 2>/dev/null)" == "$ID_ASKED" ]] || exit 4
}
ID_ASKED="" NOT_IT=""
number_of() {  # <folder>: its device and inode numbers
  if [[ "${STAT[1]}" == -c ]]; then "${STAT[0]}" -L -c '%d %i' "$1/."; else "${STAT[0]}" -L -f '%d %i' "$1/."; fi
}
stoppable() { trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM; }
trap leave EXIT
trap 'exit 5' USR1
stoppable

# ── The gate ─────────────────────────────────────────────────────────────────
#
# All that is written, removed or changed in the copy, in the container's folder and, but for
# plain files of this script's, in the temporary one, is so by the functions of this section,
# and each of them goes through gate(). Five times a single line elsewhere had been a way out
# of the copy: a link of the branch's, or one that came along, lay on the way to what it
# wrote. tests/test-copy-make.sh reads this script, and fails where another line writes.

# The three folders, each with what hold() calls it.
declare -A TOPS=()
is_free() { [[ ! -L "$1" && ! -e "$1" ]]; }                  # <path>; of a link no more is asked, or its end could keep us waiting
breach() { refuse "there is no copy, since something else than a folder is on the way to $(shown "$1")"; }
# gate [-p] <path>…: ends the copy unless real folders alone lead from one of TOPS to each of
# them. With -p the path itself has to be one too, or the rest of the way not there yet.
gate() {
  local path top way rest step known="" new=""
  [[ "${1:-}" != -p ]] || { new=1; shift; }
  for path in "$@"; do
    ! late || no_time
    [[ -n "$new" || -z "$known" || "${path%/*}" != "$known" || "${path##*/}" == @(|.|..) ]] || continue
    way=""
    for top in "${!TOPS[@]}"; do [[ "$path" != "$top"/?* ]] || way="$top"; done
    [[ -n "$way" && ! -L "$way" && "$way" -ef "${TOPS[$way]}" ]] || breach "$path"
    rest="${path#"$way"/}${new:+/}"
    while [[ "$rest" == */* ]]; do
      step="${rest%%/*}" rest="${rest#*/}" way+="/$step"
      [[ "$step" != @(|.|..) ]] && { [[ -d "$way" && ! -L "$way" ]] || { [[ -n "$new" ]] && is_free "$way"; }; } || breach "$path"
    done
    [[ -n "$new" || "$rest" != @(|.|..) ]] || breach "$path"
    known="${path%/*}"
  done
}
# way_to <path>…: makes the folders on the way to them, and themselves.
way_to() {
  local i p
  local -a new=()
  for p in "$@"; do [[ -n "${TOPS[$p]:-}" ]] || { gate -p "$p"; [[ -d "$p" ]] || new+=("$p"); }; done
  for (( i = 0; i < ${#new[@]}; i += 200 )); do mkdir -p -- "${new[@]:i:200}" 2>"$ERR" || return 1; done
}
# folders <path>…: makes them, whose parents are there. Those that are there already, or
# that are one folder with another of them, go into TWICE.
folders() {
  local i p
  local -a new=() some=()
  gate "$@"
  for p in "$@"; do if is_free "$p"; then new+=("$p"); else TWICE+=("$p"); fi; done
  for (( i = 0; i < ${#new[@]}; i += 200 )); do
    some=("${new[@]:i:200}")
    ! mkdir -- "${some[@]}" 2>"$ERR" || continue
    rmdir -- "${some[@]}" 2>/dev/null
    for p in "${some[@]}"; do if is_free "$p"; then mkdir -- "$p" 2>"$ERR" || return 1; else TWICE+=("$p"); fi; done
  done
}
empty() { gate "$1"; rmdir -- "$1" 2>/dev/null; }            # <folder>: removes it, where nothing is in it
# put <path>: writes what comes to it, to a file that is new or takes the place of one.
put() {
  gate "$1"
  is_free "$1" || { [[ -f "$1" && ! -L "$1" ]] || breach "$1"; gone "$1" || return 1; }      # it can be locked, as the original's
  ( set -C; cat > "$1" ) 2>"$ERR"
}
# keep <file>: the same for a list or a file of settings in the temporary folder, by which something
# is decided. By `<command> | keep <file> || …` alone: whatever makes the list, a disk that is
# full in the middle of it is noticed, and so is a command that fails, for pipefail is on. 113
# where it is the file. No more than a GB, or so many bytes, comes in: where there is more to say it
# is 141, be it from the pipe, or, for so little more that this has taken it, from here.
keep() {
  local most="${2:-1073741824}" size
  [[ "$1" == "$TMP"/* ]] || breach "$1"
  { head -c "$(( most + 1 ))" > "$1" && size="$(wc -c < "$1")"; } 2>>"$ERR" || return 113
  (( size <= most )) || { because "it is longer than $most bytes, as nobody has one"; return 141; }
}
# watched <command>…: runs one that opens something in the original; what it says is in $ERR,
# in C, and what it prints in $PRINTED. A pipe that takes the place of a file while the command
# looks at it would have it wait for good. So where a folder is held, WATCHED is its open number
# and what ask() said of it, and the command is ended where that is not so any more: what it
# would bring does not count then. The pipe here tells its process, and by its end the command's.
WATCHED=() PRINTED=/dev/null
watched() {
  local rc=0 pid now
  {
    { printf '%s\n' "$BASHPID"; exec "$@" 9>&1 >"$PRINTED" 2>"$ERR"; } | {
      IFS= read -r pid
      until IFS= read -r -t 3 now || (( $? <= 128 )); do
        # A file can grow as fast as it is read, and a disk can hang.
        ! late || { kill -KILL "$pid"; break; }
        still
        (( ${#WATCHED[@]} > 0 )) || continue
        now="$(cd / && ask "${WATCHED[0]}")"
        # Of the first of the two bash does not tell, but somebody can have told cp to ignore it.
        [[ "${now% *}" == "${WATCHED[1]% *}" ]] || { kill -PIPE "$pid"; sleep 0.1; kill -KILL "$pid"; break; }
      done
    }
    rc="${PIPESTATUS[0]}"
    (( rc <= 128 )) || jobs >/dev/null                     # or bash says later that it was killed
  } 2>/dev/null
  (( rc <= 128 )) || printf '%s: it was ended by a signal\n' "$1" >> "$ERR"
  return "$rc"
}
# bring <folder> <name>…: copies these from the working directory into the folder, where
# nothing has their names, with their modes and times. bring_as <name> <path>: one, to that path.
bring() {
  local to="$1" name; shift
  gate "$to/x"
  for name in "$@"; do is_free "$to/$name" || breach "$to/$name"; done
  watched "${CP[@]}" -pPR "${@/#/./}" "$to/"
}
bring_as() { gate "$2"; is_free "$2" || breach "$2"; watched "${CP[@]}" -pPR "./$1" "$2"; }
# unlock <path>: takes off what cp takes along and nobody could remove: macOS's locks, and
# its access lists, which can deny it. Only a find that knows such lists knows -acl. Not
# through links, as chmod -R -N would: what they lead to is not the copy's.
unlock() {
  ! command -v chflags >/dev/null 2>&1 || chflags -R nouchg,nouappnd "$1"
  /usr/bin/find "$1" -acl ! -type l -exec /bin/chmod -N {} +
} 2>/dev/null
# remove <path>: also one that holds locked files, or folders that nobody may write to. For
# emptied() alone, and for gone().
remove() {
  rm -rf -- "${1:?}" 2>/dev/null && return 0
  unlock "${1:?}"
  [[ -L "$1" ]] || chmod -R u+rwX "${1:?}" 2>/dev/null     # GNU's would follow a link
  rm -rf -- "${1:?}"
}
# emptied <held folder>: removes all that is in it, wherever its path leads by now. For leave()
# alone too, and for one that was empty when this script got it, with this mode.
emptied() {
  (
    cd -P -- "${1:?}" 2>/dev/null || exit 1
    # Without its mode, where chmod cannot run or the folder is somebody else's by now, what is
    # in it can still go: as long as this one may read, write and enter it.
    chmod 700 . 2>/dev/null || [[ -r . && -w . && -x . ]] || exit 1
    for entry in *; do remove "./${entry:?}" || exit 1; done
  )
}
# undone <folder>, for leave(): removes one that this script made, with all that is in it. By
# what is held of it, and its path only if that still leads there, and when it is empty.
undone() {
  local held="${TOPS["$1"]:-}"
  [[ -z "$held" ]] || emptied "$held" || return 1
  [[ -z "$held" || ( ! -L "$1" && "$1" -ef "$held" ) ]] || return 2
  rmdir -- "${1:?}" 2>/dev/null
}
gone() {  # <path>…: removes them; 1 where one stays
  local i p
  local -a some=()
  gate "$@"
  for (( i = 1; i <= $#; i += 200 )); do
    some=("${@:i:200}")
    rm -rf -- "${some[@]}" 2>/dev/null || for p in "${some[@]}"; do remove "$p" 2>/dev/null || return 1; done
  done
}
# copier: sets CP to the cp that lets a copy share its blocks with a file of the original's
# where the disk can: with GNU's flag, with macOS's, or with none. And FOLDS, where the
# copy's disk, or that of $TMP, takes x and X for one name, and the original's does not.
CP=(cp) FOLDS=""
copier() {
  local flag
  local -a flags=(--reflink=auto -c)
  [[ "$OSTYPE" != darwin* ]] || flags=(-c --reflink=auto)
  for flag in "${flags[@]}"; do
    CP=(cp "$flag"); no_jobs; job "$its_common" "$DEST" config probe
    ! LIMIT=4096 git_haul || [[ ! -f "$DEST/probe" ]] || break
    CP=(cp)
  done
  : | put "$DEST/probe" && : | put "$TMP/probe" || die "the copy cannot be written: $(reason)"
  { timed 20 same_folder "$its_common/config" "$its_common/CONFIG" && timed 20 same_folder "$ORIGINAL/.git" "$ORIGINAL/.GIT"; } || { is_free "$DEST/PROBE" && is_free "$TMP/PROBE"; } || FOLDS=1
  gone "$DEST/probe"
}
# modes: gives the folders that haul() made in the copy the modes of the original's.
modes() {
  local i mode
  local -A ones=() many=()
  for i in "${!MADE_AT[@]}"; do
    in_time
    mode="${MADE_MODE[i]}"; ones[$mode]+=" $i" many[$mode]=$(( ${many[$mode]:-0} + 1 ))
    (( many[$mode] < 200 )) || { give_mode "$mode" ${ones[$mode]}; ones[$mode]="" many[$mode]=0; }
  done
  for mode in "${!ones[@]}"; do give_mode "$mode" ${ones[$mode]}; done
}
give_mode() {  # <mode> [<number in MADE_AT>]…
  local mode i
  local -a places=()
  for i in "${@:2}"; do is_free "${MADE_AT[i]}" || { gate "${MADE_AT[i]}/x"; places+=("${MADE_AT[i]}"); }; done
  (( ${#places[@]} > 0 )) || return 0
  # Whoever makes the copy owns it, also what was another's: so he can enter it at least.
  printf -v mode '%o' "$(( 8#$1 | 8#500 ))"
  chmod "$mode" "${places[@]}" 2>"$ERR" || failed "the folders of the copy cannot be given their modes: $(reason)"
}
# finish <mode>: the last of all: no locks, the modes, for nobody could put anything into some
# folders then, and an index that is younger than the files. git believes what an index says of
# a file where the index is the younger of the two by a second. Else it reads the file, at each
# look, and an LFS file, which it cannot compare without git-lfs, counts as changed.
finish() {
  local written now f i
  unlock "$DEST"; [[ -z "$SIDE" ]] || unlock "$SIDE"
  for f in "${INDEXES[@]}"; do gate "$f"; [[ -f "$f" && ! -L "$f" ]] || breach "$f"; done
  modes
  printf -v written '%(%s)T' -1
  now=$written
  for (( i = 0; now <= written && i < 100; i++ )); do      # not for good, should the clock go back
    printf -v now '%(%s)T' -1
    sleep 0.1                      # the times of files can lag behind the clock a little
  done
  touch "${INDEXES[@]}" || die "the index cannot be given a new date"
  chmod "$1" "$DEST" || die "the copy's folder cannot be given the original's mode"
}
# into <git directory> <checkout> <arguments>: git in the copy, or on a stand-in. It
# knows the settings that were written here, and no others. Its messages are read here,
# so they are in C; the rest of the locale is the user's, since the filters run in it.
#   Nobody can list for good what git opens by itself, since each new one can add something. So
# it has LASTS seconds, but where it starts filters, which take as long as they do: they have
# the time of the run.
#   Nor does it take more than MOST_MEMORY for any one thing: some KB of a container's can be
# an object that would take all of a machine's. What it reads or writes in pieces can be larger.
LASTS=300
MOST_MEMORY=1g
into() {
  local rc=0
  not_stuck
  gate "$1/x" "$2/x"
  local start="$SECONDS"
  if [[ -n "$LASTS" ]]; then timed "$LASTS" as_git "$@" || rc=$?; else timed 86400 with_children "$@" || rc=$?; fi
  (( rc != 124 )) || stuck "$LASTS" "$start" "${@:3}"
  return "$rc"
}
# with_children, by timed(): the same where git starts programs of the user's. One of these can go
# on in the background, and has the pipe of timed() then. So a line there says that git has ended.
with_children() {
  local rc=0 err
  exec {err}>&2
  { ( exec 9>&- 2>&"$err" {err}>&-; as_git "$@" ) || rc=$?; } 2>/dev/null
  exec {err}>&-
  printf 'done\n' >&9
  return "$rc"
}
as_git() {  # the same in place of this process
  unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
  export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/user" GIT_DEFAULT_REF_FORMAT=files COPY_MAKE_EMPTY="$TMP/empty" COPY_MAKE_THEIRS="$TMP/user.all" GIT_ALLOC_LIMIT="$MOST_MEMORY"
  # Where it starts filters: see LASTS.
  [[ -n "$LASTS" ]] || { export LC_CTYPE="$THEIR_LANGUAGE" LC_MESSAGES=C; unset LC_ALL LANGUAGE; }
  exec git -C "$2" --git-dir="$1" --work-tree=. -c core.hooksPath=/dev/null -c core.fsmonitor=false "${@:3}"
}
# new_git <git directory> <checkout> <object format>: makes one, where nothing is yet. What is
# on the way from the copy's own to that of a submodule was made here too, and for this alone:
# never does one lie in a folder of another's, where what came along could be in the way.
declare -A OURS=()
new_git() {
  local way="$DEST" rest="${1#"$DEST/"}/"
  while [[ -n "$rest" ]]; do
    way+="/${rest%%/*}" rest="${rest#*/}"
    if [[ -z "$rest" ]] || is_free "$way"; then gate "$way"; mkdir -- "$way" 2>"$ERR" || return 1; else [[ -n "${OURS["$way"]:-}" ]] || breach "$way"; fi
    [[ -z "$rest" && "$1" != "$DEST/.git" ]] || OURS["$way"]=1
  done
  into "$1" "$2" init -q --template= --object-format="$3" >/dev/null 2>"$ERR"
}

# ── Paths ────────────────────────────────────────────────────────────────────

# physical <folder> <variable>: its path without links; 1 where it cannot be entered, and 124
# where that takes too long: a container can have named a place on a network's disk that does
# not answer, or that some service would look for first. The dot keeps a newline at the end of
# a name.
physical() {
  local -n _ph_out="$2"
  local _ph_rc=0
  _ph_out="$(timed 20 whereabouts "$1")" || _ph_rc=$?
  _ph_out="${_ph_out%$'\n'.}"
  return "$_ph_rc"
}
whereabouts() { cd -P -- "$1" 2>/dev/null && pwd -P && printf .; }
same_folder() { [[ "$1" -ef "$2" ]]; }                     # for timed()
# hold <folder> <variable>: sets it to a name for this very folder, whatever comes to its path
# later: on Linux that of a descriptor, on macOS one by its number, for there -ef takes what
# is in /dev/fd for something else. 1 where its disk has no such name for it.
hold() {
  local -n _ho_out="$2"
  local _ho_fd
  { exec {_ho_fd}<"$1"; } 2>/dev/null || return 1
  _ho_out="/dev/fd/$_ho_fd"
  if [[ "$OSTYPE" == darwin* ]]; then
    if [[ "${STAT[1]}" == -c ]]; then _ho_out="/.vol/$("${STAT[0]}" -c %d/%i - <&"$_ho_fd")"; else _ho_out="/.vol/$("${STAT[0]}" -f %d/%i <&"$_ho_fd")"; fi 2>/dev/null
  fi
  # Not compared with the path: that can lead elsewhere at this moment.
  [[ -d "$_ho_out" && "$_ho_out" != /.vol/ ]]
}
nameless() {  # <folder> [<exit status>]
  say ERROR "the disk of $(shown "$1") has no lasting name for a folder (or it went at this moment). So a container could put another one in its place while it is copied, and there is no copy"
  exit "${2:-1}"
}
# here_in <folder>…: whether the working directory is one of them or lies in one. By
# going up, since $PWD and pwd -P go by the path, and that may lead elsewhere by now. The
# folders are ones that hold() named, or a container could turn their paths. Not for ever: a
# path of too many steps tells nothing, and nothing that is copied lies so deep, see DEEPEST.
here_in() {
  local up=. place n
  for (( n = 0; n < 330; n++ )); do
    for place in "$@"; do [[ ! "$up" -ef "$place" ]] || return 0; done
    [[ ! "$up" -ef "$up/.." ]] || return 1
    up+=/..
  done
  return 1
}
# through <path> <folder>…: whether the path, as it is written, goes through one of these or
# ends there. The file system compares, not the text: on macOS /Users/x, /users/X and
# /System/Volumes/Data/Users/x are one folder.
through() {
  local way="$1" place; shift
  while :; do
    for place in "$@"; do [[ ! "${way:-/}" -ef "$place" ]] || return 0; done
    [[ -n "$way" ]] || return 1
    way="${way%/*}"
  done
}
# leads_back <path>: whether it leads into the original, by links or .. on the way too and where
# not all of the way is there; or to a folder above it, from which each way in there is open. In
# a process of its own, which goes there itself: by timed(), for anybody can have written it. 2
# where that cannot be told: a way that is longer than the system takes in one piece, though a
# program can go it step by step, or one from link to link without an end to it.
leads_back() {
  local way path="$1" at name n
  local -A seen=()
  for (( n = 0; n < 20; n++ )); do
    (( ${#path} <= LONGEST )) || return 2
    [[ -z "${seen["/$path"]:-}" ]] || return 1             # in a circle, so nowhere
    seen["/$path"]=1
    way="$path"
    [[ "$path/" == */../* ]] || ! through "$path" "$HERE" || return 0
    until cd -P -- "${way:-/}" 2>/dev/null; do way="${way%/*}"; done
    ! through "$PWD" "$HERE" || return 0
    [[ "$way" != "$path" ]] || { through "$ORIGINAL" .; return; }
    # What cannot be entered can be a link again, to a file.
    name="${path#"$way"/}"; at="${PWD%/}/${name%%/*}"
    (( ${#at} <= LONGEST )) || return 2
    [[ -L "$at" ]] || return 1
    # -n, here and below: a Mac's readlink puts no end of line behind a text that ends in one.
    path="$(cd / && readlink -n "$at" && printf .)"; path="${path%.}"
    [[ "$path" == /* ]] || path="${at%/*}/$path"
  done
  return 2
}
# ups <path in the copy> <variable>: the way from that folder up to the copy's top.
ups() {
  local -n _up_out="$2"
  local _up_rest="$1/"
  _up_out=""
  while [[ -n "${_up_rest%/}" ]]; do _up_out+=../; _up_rest="${_up_rest#*/}"; done
}
# by_folders <folder> <path in it>: whether real folders alone lead there, and that is one; 2
# where a link is on the way.
by_folders() {
  local way="$1" rest="$2/"
  while [[ -n "$rest" ]]; do
    way+="/${rest%%/*}" rest="${rest#*/}"
    [[ ! -L "$way" ]] || return 2
    [[ -d "$way" ]] || return 1
  done
}
# plain <path>: whether each step is a name that means nothing else to anybody.
plain() { [[ "$1" != *[!A-Za-z0-9._/-]* && "/$1/" != *//* && "/$1/" != */./* && "/$1/" != */../* && "/$1" != */-* ]]; }

# ── What is read in the original ─────────────────────────────────────────────

# complaints: reads what a cp that failed left in $ERR. The first that may not be read goes
# into unread, and anything else into fatal: `again` where a file went or was exchanged
# meanwhile, which may be better next time. A message begins with `cp: `, and what counts is
# its end, which is the system's word and never a name. A name can have several lines, and
# macOS's cp prints it as it is: such a one is copied alone, and all that was said is of it.
# No message at all is no good news either.
complaints() {  # <name>…, what was to be copied
  local line text=""
  if (( $# == 1 )) && [[ "$1" == *$'\n'* ]]; then complaint "$(<"$ERR")"; return; fi
  while IFS= read -r line; do
    if [[ "$line" == 'cp: '* && -n "$text" ]]; then complaint "$text"; text=""; fi
    text+="${text:+$'\n'}$line"
  done < "$ERR"
  complaint "${text:-it failed, and did not say why}"
}
# as_written <message> <variable>: with the bytes of a name themselves, where GNU's cp has them as a
# shell would take them: 'gr'$'\303\274''n'.
as_written() {
  local -n _aw_out="$2"
  local _aw_all="$1" _aw_bytes _aw_sign="'\\\$'((\\\\[0-7]{3})+)'('?)"
  while [[ "$_aw_all" =~ ^(.*)$_aw_sign(.*)$ ]]; do
    printf -v _aw_bytes '%b' "${BASH_REMATCH[2]//\\/\\0}"
    _aw_all="${BASH_REMATCH[1]}$_aw_bytes${BASH_REMATCH[5]}"
    [[ -n "${BASH_REMATCH[4]}" ]] || _aw_all="${BASH_REMATCH[1]}$_aw_bytes'${BASH_REMATCH[5]}"
  done
  _aw_out="$_aw_all"
}
complaint() {  # <message>, which some versions of uutils' cp end with the system's number
  # This one is there, for its owner alone: only its access list could not be written.
  if [[ "$1" == 'cp: preserving permissions for '*': Operation not supported' ]]; then told+=("lists "); return; fi
  case "${1%' (os error '*')'}" in
    *'No such file or directory'|*' (not copied).'|*'replaced while being copied') fatal="${fatal:-again}" ;;
    *'Permission denied'|*'Operation not permitted'|*'File name too long') unread_n=$(( unread_n + 1 )); [[ -n "$unread" ]] || as_written "$1" unread ;;
    *) [[ -n "$fatal" && "$fatal" != again ]] || fatal="$(shown "${1#cp: }")" ;;
  esac
}
# from_held <path> <variable>: the same path from what is held of the original or of its git
# directory on, wherever the path of those leads at this moment.
from_held() {
  local -n _fh_out="$2"
  _fh_out="$1"
  if [[ "$1/" == "$ORIGINAL"/* ]]; then _fh_out="$HERE${1#"$ORIGINAL"}"
  elif [[ -n "$its_common" && "$1/" == "$its_common"/* ]]; then _fh_out="$COMMON${1#"$its_common"}"; fi
}
# enter <path>: goes to that folder, from what is held on. Step by step where the way is longer
# than the system takes at once. Below what is held it can lead elsewhere: that has to be asked
# then, see here_in().
enter() {
  local way rest=""
  from_held "$1" way
  ! cd -P -- "$way" 2>/dev/null || return 0
  while [[ "$way" == */* ]]; do
    rest="${way##*/}/$rest" way="${way%/*}"
    ! cd -P -- "${way:-/}" 2>/dev/null || break
  done
  while [[ -n "$rest" ]]; do [[ -z "${rest%%/*}" ]] || cd -P -- "./${rest%%/*}" 2>/dev/null || return 1; rest="${rest#*/}"; done
}
# What is to be copied: a job is a folder in the original and its place, with some names in
# it and what they are called there, or without any for all that is in it (JOB_COUNT -1). Its
# files are copied, and links as links; each of its folders is a job of its own (-2).
#
#   job /orig/.git $TMP/git.0  config own  refs refs      and one that came up on the way:
#
#            JOB_AT         JOB_TO            JOB_TRY  JOB_FROM  JOB_COUNT
#        0   /orig/.git     $TMP/git.0        0        0         2           names 0 and 1
#        1   /orig/.git/refs  $TMP/git.0/refs  0       0        -2           all that is in it
#
#            NAMES          AS
#        0   config         own               the file config, as own
#        1   refs           refs              a folder: haul() makes job 1 of it
JOB_AT=() JOB_TO=() JOB_TRY=() JOB_FROM=() JOB_COUNT=() NAMES=() AS=()
no_jobs() { JOB_LETTERS=0 JOB_AT=() JOB_TO=() JOB_TRY=() JOB_FROM=() JOB_COUNT=() NAMES=() AS=() FOLDERS=(); }
job() {  # <folder> <place> [<name> <its name there>]…; with / for the second, which no name can be: a pattern
  JOB_AT+=("$1") JOB_TO+=("$2") JOB_TRY+=(0) JOB_LETTERS=$(( JOB_LETTERS + ${#1} ))
  shift 2
  (( $# > 0 )) || { JOB_FROM+=(0) JOB_COUNT+=(-1); return; }
  JOB_FROM+=("${#NAMES[@]}") JOB_COUNT+=("$(( $# / 2 ))")
  while (( $# > 0 )); do NAMES+=("$1") AS+=("$2"); shift 2; done
}
# haul: does all jobs, eight at a time, and those that come up on the way. What the
# callers set:
#   WITHIN   the folders that count, one of which a job's has to lie in;
#   TRIES    how often a folder is copied that somebody changes meanwhile;
#   HOLES    set for ignored files: links come as links, and a repository in there stays out;
#   FOLDERS  the names (by number) that git listed as whole folders;
#   LIMIT    how large a file may be, in KB;
#   DEEPEST  how many steps a place may have: each one costs more than that before, and at some
#            hundred it is minutes;
#   SKIP     a function that says of a place whether nothing goes there.
# And what it sets anew (all but the last, to which it adds):
#   STILL    folders that were never quiet;      OUT    folders that lie elsewhere;
#   SAME     what found its place taken;         ODD    pipes and devices;
#   DEEP     folders that lie deeper than that;
#   FAR      those whose path is longer in the copy than LONGEST, the most that the system takes;
#   CROWD    those with more than MOST_NAMES;
#   ANOTHER  folders of another version control than git, for ignored files;
#   LINKED   links, where they are not to come;  REPOS  the places of the repositories;
#   WENT     folders that were seen, or are in FOLDERS, and were away when their turn came;
#   AWAY     directories of git's own that were away at each try, though they had been looked at;
#   unread   the first that could not be read, and UNREAD how many there are;
#   LISTS    folders with files whose access lists the copy's disk does not take;
#   MADE_AT  the folders in the copy, each with its mode in MADE_MODE, for modes();
#   WHOLE    those of them that came with all that is in them.
#
# A name goes only where nothing is yet, files before links, and a folder's own things
# before those of the folders in it, which are not looked at until it was quiet. For
# where the copy's disk takes two names for one, as macOS's do with x and X, a file of
# the second name would else be written through a link of the first.
WITHIN=() TRIES=8 HOLES="" FOLDERS=() LIMIT="" SKIP="" STILL=() OUT=() SAME=() ODD=() LINKED=() WENT=() AWAY=() REPOS=() DEEP=() FAR=() CROWD=() ANOTHER=() DEEPEST=250 LONGEST=4095 unread="" UNREAD=0 LISTS=()
[[ "$OSTYPE" != darwin* ]] || LONGEST=1023
MADE_MODE=() MADE_AT=() WHOLE=()
# mounted: sets OTHER_DISK to the folders in the original that another disk is mounted at: none
# of these is a part of the project. The system has a table of all, and nobody waits for one.
declare -A OTHER_DISK=()
MOUNTED=()
mounted() {
  local at
  { if [[ -r /proc/self/mountinfo ]]; then awk '{ print $5 }' /proc/self/mountinfo
    else timed 20 /sbin/mount | sed 's/^.* on \(\/.*\) ([^(]*)$/\1/; s,^/System/Volumes/Data/,/,'; fi; } 2>/dev/null | while IFS= read -r at; do
    [[ ! -r /proc/self/mountinfo ]] || printf -v at '%b' "$at"
    [[ "$at" != "$ORIGINAL"/* ]] || OTHER_DISK["$at"]=1
  done || say WARNING "the system does not say which disks are mounted where, so what is on another one in an ignored folder comes along"
}
# too_many <how many more> <their letters>: 0, with a word in $ERR, where the jobs are more than anybody has, or their paths
# together longer: bash has each of these a few times.
MOST_LETTERS=67108864
too_many() {
  if (( ${#JOB_AT[@]} + $1 > 500000 )); then because "there are more than 500000 folders, and nobody could wait for them$(without)"
  elif (( JOB_LETTERS + $2 > MOST_LETTERS )); then because "the paths of the folders have more than $(( MOST_LETTERS / 1048576 )) MB together, as nobody's have$(without)"
  else return 1; fi
}
haul() {
  local w n p at to record kind text goal steps fatal="" failed first=1 last ended workers letters
  local -a now=("${!JOB_AT[@]}") next=() pids=() places=() TWICE=() found_at=() found_to=()
  local -A twice=()
  STILL=() OUT=() SAME=() ODD=() LINKED=() WENT=() AWAY=() REPOS=() DEEP=() FAR=() CROWD=() ANOTHER=() unread="" UNREAD=0
  while (( ${#now[@]} > 0 )); do
    ! too_many 0 0 || return 1
    ! late || { because "$(so_long "${JOB_AT[now[0]]}")"; return 1; }
    still_at "${JOB_AT[now[0]]}"
    places=() TWICE=() last=0
    for n in "${now[@]}"; do
      if (( JOB_TRY[n] == 0 )); then places+=("${JOB_TO[n]}"); elif (( JOB_TRY[n] > last )); then last="${JOB_TRY[n]}"; fi
    done
    if [[ -n "$first" ]]; then way_to "${places[@]}" || return 1; else folders "${places[@]}" || return 1; fi
    if (( ${#TWICE[@]} > 0 )); then
      next=("${now[@]}") now=()
      for p in "${TWICE[@]}"; do twice["/$p"]=1; done
      for n in "${next[@]}"; do
        if (( JOB_TRY[n] == 0 )) && [[ -n "${twice["/${JOB_TO[n]}"]:-}" ]]; then SAME+=("${JOB_AT[n]}"); else now+=("$n"); fi
      done
    fi
    (( last < 3 )) || sleep 0.1                            # whoever is at work may be done soon
    # What a round finds is collected beside the lists of the jobs, and added after it: bash goes
    # through a list from its start for a number in the middle, once something came at its end.
    first="" next=() pids=() failed="" found_at=() found_to=() letters=0
    # One can have 32 folders at once. Of ignored files each folder can have very many, so there
    # are as many copiers as there can be; git's own are small, and a submodule has all of them.
    workers=8; [[ -n "$HOLES" ]] || workers=$(( (${#now[@]} + 7) / 8 ))
    (( workers <= 8 )) || workers=8
    for (( w = 0; w < workers && w < ${#now[@]}; w++ )); do { carry "$w" && tell END 0; } | keep "$TMP/told.$w" & pids+=("$!"); done
    for p in "${pids[@]}"; do wait "$p" || failed=1; done
    for w in "${!pids[@]}"; do
      ended=""
      while IFS= read -r -d '' record; do
        kind="${record%% *}" text="${record#* }"; n="${text%% *}" text="${text#* }"
        at="${JOB_AT[n]}" to="${JOB_TO[n]}"
        case "$kind" in
          END) ended=1 ;;
          folder)
            [[ -z "$HOLES" || -z "${OTHER_DISK["$at/${text%/*}"]:-}" ]] || { MOUNTED+=("$at/${text%/*}"); continue; }
            steps="${to//[!\/]/}"
            (( ${#steps} < DEEPEST )) || { DEEP+=("$at/${text%/*}"); continue; }
            goal="$to/${text#*/}"
            (( ${#goal} < LONGEST )) || { FAR+=("$at/${text%/*}"); continue; }
            found_at+=("$at/${text%/*}") found_to+=("$goal") letters=$(( letters + ${#at} + ${#text} ))
            ! too_many "${#found_at[@]}" "$letters" || return 1 ;;
          changed) JOB_TRY[n]=$(( JOB_TRY[n] + 1 )); next+=("$n") ;;
          still) STILL+=("$at") ;;
          mode) MADE_MODE+=("$text") MADE_AT+=("$to"); (( JOB_COUNT[n] >= 0 )) || WHOLE+=("$to") ;;
          unread) UNREAD=$(( UNREAD + ${text%% *} )); unread="${unread:-${text#* }}" ;;
          fatal) if late; then fatal="$(so_long "$at")"; else fatal="${fatal:-$text}"; fi ;;
          odd) ODD+=("$at/$text") ;;
          another) ANOTHER+=("$to/$text") ;;
          crowd) [[ -n "${TOPS[$to]:-}" ]] || empty "$to"; CROWD+=("$at") ;;
          link) LINKED+=("$at/$text") ;;
          same) SAME+=("$at/$text") ;;
          lists) LISTS+=("$at") ;;
          absent) [[ -z "${FOLDERS[text]:-}" ]] || WENT+=("$at/${NAMES[text]}") ;;
          gone|out)
            [[ -n "${TOPS[$to]:-}" ]] || empty "$to"
            if [[ "$kind" == out ]]; then OUT+=("$at"); elif of_git "$n"; then AWAY+=("$at"); elif seen "$n"; then WENT+=("$at"); fi ;;
          repository) empty "$to"; REPOS+=("$to") ;;
          worktree) empty "$to" ;;
        esac
      done < "$TMP/told.$w"
      [[ -n "$ended" ]] || failed=1
    done
    [[ -z "$failed$fatal" ]] || { because "${fatal:-a cp was ended, or what it brought cannot be written down in the temporary folder}"; return 1; }
    for n in "${!found_at[@]}"; do next+=("${#JOB_AT[@]}"); job "${found_at[n]}" "${found_to[n]}"; JOB_COUNT[-1]=-2; done
    now=("${next[@]}")
  done
}
# carry <number>, for haul(), in a process of its own: each eighth of the jobs in now, or
# whatever part of them where there are fewer workers.
# They are held 32 at a time, since asking takes a process; one that was not quiet
# before is held alone, so that it need not be quiet for long.
carry() {
  local i j fd at ERR="$TMP/err.$1"
  local -a held=() mine=() mine_at=() mine_to=() mine_try=() mine_count=()
  # cp says itself then that a file is too large.
  [[ -z "$LIMIT" ]] || { trap '' XFSZ; ulimit -S -f "$LIMIT"; }
  for (( i = $1; i < ${#now[@]}; i += workers )); do
    j="${now[i]}"; at="${JOB_AT[j]}"
    ! late || { tell fatal "$j" "$(so_long "$at")"; exit 1; }
    still_at "$at"
    if ! enter "$at"; then
      if [[ -d "$at" ]]; then tell unread "$j" "1 $(shown "$at"): it may not be entered"
      elif was_there "$j"; then tell changed "$j"
      elif [[ -L "$at" || -L "${at%/*}" ]]; then tell out "$j"     # and there is nothing
      else tell gone "$j"; fi
      continue
    fi
    here_in "${WITHIN[@]}" || { if was_there "$j"; then tell changed "$j"; else tell out "$j"; fi; continue; }
    if ! { exec {fd}<.; } 2>/dev/null; then tell unread "$j" "1 $(shown "$at"): it may not be read"; continue; fi
    (( JOB_TRY[j] == 0 )) || carry_held
    held+=("$fd") mine+=("$j") mine_at+=("$at") mine_to+=("${JOB_TO[j]}") mine_try+=("${JOB_TRY[j]}") mine_count+=("${JOB_COUNT[j]}")
    (( ${#held[@]} < 32 && JOB_TRY[j] == 0 )) || carry_held
  done
  carry_held
}
# seen <job>: whether it was a folder just now: when the one it is in was quiet, when git
# named ignored files in it, or as one of git's own directories.
seen() { [[ "${JOB_COUNT[$1]}" == -2 || ( -n "$HOLES" && "${JOB_COUNT[$1]}" -ge 0 ) ]] || of_git "$1"; }
# of_git <job>: whether it is for some things in a directory of git's that is there, or nobody
# would ask for these. Only objects/info need not be. Its path can be without a folder for a
# moment, or lead elsewhere, where a container moves .git. Taken for a directory without these
# things, that was a copy without a word of what lacked: of refs/, whose branches packed-refs has at
# an older state, or of the hooks.
of_git() { [[ -z "$HOLES" && "${JOB_COUNT[$1]}" -ge 0 && "${JOB_AT[$1]}" != */objects/info ]]; }
# was_there <job>, for carry(): whether it was seen, and has tries left. One that npm
# replaces is away for a moment.
was_there() { seen "$1" && (( JOB_TRY[$1] + 1 < TRIES )); }
tell() { printf '%s %s %s\0' "$1" "$2" "${3:-}"; }        # <what> <job> [<more>], for haul()
# ask <descriptor>…: a line for each open folder: its number, change time and size, and a mode,
# which macOS's /dev/fd makes up. Nothing where one of them did not answer. There one is
# forgotten now and then while many ask, so it is asked again; one alone is asked as the
# input of stat there, which does without /dev/fd. Elsewhere it is not: for that, uutils'
# stat looks up the folder's path, and answers for something else where that is too long.
STAT=(stat -f '%i %Fc %z %Lp') probe="$(stat -c '%i %.9Z %s %a' / 2>/dev/null)"
if [[ -n "$probe" ]]; then
  STAT=(stat -c '%i %.9Z %s %a')
  # uutils' stat 0.2.2, Ubuntu 25.10's, leaves out the fraction of the time. GNU's is beside
  # it there. Where it is not, carry_held() waits for the next second.
  [[ "$probe" == *.* || "$(gnustat -c '%i %.9Z %s %a' / 2>/dev/null)" != *.* ]] || STAT[0]=gnustat
fi
ask() {
  local try fd
  local -a paths=() lines=()
  if (( $# == 1 )) && [[ "$OSTYPE" == darwin* ]]; then
    if [[ "${STAT[1]}" == -c ]]; then "${STAT[@]}" - <&"$1"; else "${STAT[@]}" <&"$1"; fi 2>/dev/null
    return
  fi
  for fd in "$@"; do paths+=("/dev/fd/$fd"); done
  for (( try = 0; try < 10; try++ )); do
    mapfile -t lines < <("${STAT[@]:0:1}" -L "${STAT[@]:1}" "${paths[@]}" 2>/dev/null)
    (( ${#lines[@]} < $# )) || { printf '%s\n' "${lines[@]}"; return; }
  done
}
# carry_held, for carry(): copies the jobs of mine, whose folders are held, and empties
# both. Entering a folder for the second time it is held anew: the last question goes to
# the one that was copied from, and its number and time have to be those of the first.
carry_held() {
  local k j fd p s SIZE unread unread_n fatal quiet last
  local -a before=() after=() again=() did=() from=() told=() since=() unreads=() fatals=() paths=() names=() WATCHED=()
  local -A modes=()
  (( ${#held[@]} > 0 )) || return 0
  cd / || return
  mapfile -t before < <(ask "${held[@]}")
  [[ "$OSTYPE" == darwin* ]] || sleep 0.012
  [[ "${before[*]}" == *.* && "${before[*]}" != *.000000000\ * ]] || sleep 1.1
  for k in "${!mine[@]}"; do
    j="${mine[k]}" unread="" unread_n=0 fatal="" from+=("${#did[@]}") since+=("${#told[@]}") WATCHED=("${held[k]}" "${before[k]:-}")
    s="${before[k]:-}"; s="${s#* }"; s="${s#* }"; SIZE="${s%% *}"; [[ "$SIZE" == +([0-9]) ]] || SIZE=0
    if { enter "${mine_at[k]}" && exec {fd}<.; } 2>/dev/null; then carry_one "$j" "$k"
    else fatal=again; exec {fd}</dev/null; fi
    again+=("$fd") fatals+=("$fatal") unreads+=("$unread_n $unread")
    cd / || return
  done
  from+=("${#did[@]}") since+=("${#told[@]}")
  mapfile -t after < <(ask "${again[@]}")
  # On macOS by their paths, so a mode counts only for the folder that has the number and the
  # time; and for one whose path is too long nobody says whether it has an access list.
  if [[ "$OSTYPE" == darwin* ]]; then
    for j in "${mine_at[@]}"; do paths+=("$j/."); done
    while read -r p fd s k; do modes["$p $fd $s"]="$k"; done < <("${STAT[@]}" "${paths[@]}" 2>/dev/null)
  else
    paths=("${again[@]/#//dev/fd/}")
    for p in "${after[@]}"; do modes["${p% *}"]="${p##* }"; done
  fi
  no_list "${paths[@]}"
  for k in "${!mine[@]}"; do
    j="${mine[k]}" fatal="${fatals[k]}" quiet="" last=""
    [[ -z "${before[k]:-}" || "${before[k]}" != "${after[k]:-}" || "$fatal" == again ]] || quiet=1
    if [[ -n "$fatal" && "$fatal" != again ]] && { [[ -n "$quiet" ]] || disk_full; }; then
      tell fatal "$j" "in $(shown "${mine_at[k]}"): $fatal"; exit 1
    fi
    if [[ -z "$quiet" ]]; then
      names=(); for p in "${did[@]:from[k]:from[k + 1] - from[k]}"; do names+=("${mine_to[k]}/$p"); done
      gone "${names[@]}" \
        || { tell fatal "$j" "in $(shown "${mine_at[k]}"): what came while it changed cannot be taken away again"; exit 1; }
      if (( mine_try[k] + 1 < TRIES )); then tell changed "$j"; else last=1; tell still "$j"; fi
    elif [[ "${unreads[k]}" != "0 " ]]; then s="${unreads[k]#* }"; tell unread "$j" "${unreads[k]%% *} in $(shown "${mine_at[k]}"): $(shown "${s#cp: }")"; fi
    # Of one that is given up as well: nothing will be put in the places of its folders.
    [[ -z "$quiet$last" ]] || for p in "${told[@]:since[k]:since[k + 1] - since[k]}"; do tell "${p%% *}" "$j" "${p#* }"; done
    if [[ -n "$quiet" && "${mine_to[k]}" == "$DEST"/* && ( "${mine_count[k]}" -lt 0 || -n "$HOLES" ) ]]; then
      p="${modes["${after[k]% *}"]:-}"
      [[ -n "$p" ]] || { p="$(ask "${again[k]}")"; p="${p##* }"; }      # too long a path
      [[ -z "$p" || -n "${PLAIN["${after[k]%% *}"]:-}" ]] || owners "$p" p
      # One that holds some ignored files alone is git's as well, which writes its own into it.
      [[ -z "$p" || "${mine_count[k]}" -lt 0 ]] || printf -v p '%o' "$(( 8#$p | 8#700 ))"
      [[ -z "$p" ]] || tell mode "$j" "$p"
    fi
    for fd in "${held[k]}" "${again[k]}"; do exec {fd}<&-; done
  done
  held=() mine=() mine_at=() mine_to=() mine_try=() mine_count=()
}
# no_list <folder>…: sets PLAIN[<its number>] to 1 for each of them that has no access list.
# No stat knows of them, but ls does: GNU's and uutils' show a + after the mode, and
# macOS's, where an @ can stand in its place, a line for each entry when asked to. Two folders
# can have one number, as all btrfs subvolumes do: a list of either counts for both.
declare -A PLAIN=()
no_list() {
  local number mode rest last="" list=(ls -ldinLq)
  [[ "$OSTYPE" != darwin* ]] || list=(/bin/ls -ldeinLq)
  PLAIN=()
  while read -r number mode rest; do
    if [[ "$number" == *: ]]; then PLAIN[$last]=""; continue; fi
    last="$number"
    if [[ "$mode" == *+ ]]; then PLAIN[$number]=""; else PLAIN[$number]="${PLAIN[$number]-1}"; fi
  done < <("${list[@]}" -- "$@" 2>/dev/null)
}
# owners <mode> <variable>: what of a mode is its owner's.
owners() { printf -v "$2" '%o' "$(( 8#$1 & 8#7700 ))"; }
# mode_of <folder>: the mode for its copy, which has no access list.
mode_of() {
  local mode
  if [[ "${STAT[1]}" == -c ]]; then mode="$(stat -c %a -- "$1/.")"; else mode="$(stat -f %Lp -- "$1/.")"; fi || return 1
  [[ "$mode" =~ ^[0-7]+$ ]] || return 1
  no_list "$1/."; [[ -n "${PLAIN[*]}" ]] || owners "$mode" mode
  printf '%s\n' "$mode"
}
MOST_NAMES=200000                  # in one folder
# says_sizes: whether the disks of the original give each folder a size that grows with what is
# in it. Those of these kinds do. Windows' own, as WSL has them, and some on the network say the
# same of each. A Mac's do, where there is a lasting name for a folder: see hold().
COUNTS=""
disk_of() { exec "${STAT[0]}" -L -f -c %T "$1/."; }
says_sizes() {
  local kind
  [[ "${STAT[1]}" == -c ]] || return 0
  for kind in "${HELD[@]}"; do
    kind="$(timed 20 disk_of "$kind" 2>/dev/null)"
    case "$kind" in ext*|xfs|btrfs|tmpfs|overlay*|zfs|f2fs|bcachefs) ;; *) return 1 ;; esac
  done
}
# carry_one <job> <its number in mine>, for carry_held(), in the job's folder: copies its files. Adds to told
# what haul() is to know if the folder was quiet, and to did the names it made. Sets
# unread and fatal as complaints() does.
carry_one() {
  local i p name to="${mine_to[$2]}"
  local -a files=() links=() alone=() names=()
  local -A folded=()
  if (( mine_count[$2] < 0 )); then
    # bash takes a kilobyte for each name. The size of a folder says whether it can have so many,
    # but on some disks: see COUNTS. Where it does not they are counted, and not to the end.
    if [[ -n "$COUNTS" ]] || (( ${SIZE:-0} == 0 || SIZE > MOST_NAMES )); then
      find . -mindepth 1 -maxdepth 1 -print0 2>/dev/null | mapfile -t -d '' -n "$(( MOST_NAMES + 1 ))" names || i=1
      (( ${#names[@]} <= MOST_NAMES )) || { told+=("crowd "); return; }
      [[ -z "${i:-}" ]] || { fatal="its names cannot be counted"; return; }
    fi
    names=(*)
    if [[ -n "$HOLES" ]]; then
      for name in .git "${names[@]}"; do
        [[ "$name" == .[gG][iI][tT] ]] && ! is_free "./$name" || continue
        if own_worktree "$name"; then told+=("worktree "); else told+=("repository "); fi
        return
      done
      if git_takes .; then told+=("repository "); return; fi
    fi
    for name in "${names[@]}"; do carry_name "$name" "$name"; done
  else
    for (( i = JOB_FROM[$1]; i < JOB_FROM[$1] + JOB_COUNT[$1]; i++ )); do
      name="${NAMES[i]}"
      if [[ "${AS[i]}" == / ]]; then for p in $name; do carry_name "$p" "$p"; done
      elif is_free "./$name"; then told+=("absent $i")
      else carry_name "$name" "${AS[i]}"; fi
    done
  fi
  (( ${#files[@]} == 0 )) || carry_files "${files[@]}"
  (( ${#links[@]} == 0 )) || carry_files "${links[@]}"
  for name in "${alone[@]}"; do if is_free "$to/$name"; then carry_files "$name"; else told+=("same $name"); fi; done
}
# no_gits <path>: whether it is in a folder of another version control, or is one.
no_gits() { [[ "/$1/" == */CVS/* || "/${1,,}/" == */@(.hg|.jj|.svn|.bzr|_darcs|.pijul|.sl|.fossil|.fslckout|_fossil_)/* ]]; }
carry_name() {  # <name> <its name there>, for carry_one()
  [[ -z "$SKIP" ]] || ! "$SKIP" "$to/$2" || return 0
  # As .git: it has settings and programs, and an editor on the host goes by it.
  [[ -z "$HOLES" ]] || ! no_gits "$1" || { told+=("another $1"); return; }
  if [[ -L "./$1" ]]; then [[ -n "$HOLES" ]] || { told+=("link $1"); return; }
  elif [[ -d "./$1" ]]; then told+=("folder $1/$2"); return
  elif [[ ! -f "./$1" ]]; then told+=("odd $1"); return; fi
  if ! is_free "$to/$2" || [[ -n "${folded["/${2,,}"]:-}" ]]; then told+=("same $1"); return; fi
  [[ -z "$FOLDS" ]] || folded["/${2,,}"]=1
  if [[ "$1" != "$2" ]]; then did+=("$2"); bring_as "$1" "$to/$2" || complaints "$1"; CALLED="$1" bulky "$2" "$1"
  # Which other letters are one to the disk it knows itself: so each of these is asked of it.
  elif [[ "$1" == *$'\n'* || ( -n "$FOLDS" && "$1" == *[$'\x80'-$'\xff']* ) ]]; then alone+=("$1")
  elif [[ -L "./$1" ]]; then links+=("$1")
  else files+=("$1"); fi
}
# carry_files <name>…, for carry_one(): copies them, 200 with one cp, and where there are
# more, eight cp side by side.
carry_files() {
  local i k err="$ERR"
  local -a some=() pids=()
  did+=("$@")
  for (( i = 1; i <= $#; i += 200 )); do
    some=("${@:i:200}")
    if (( $# <= 200 )); then bring "$to" "${some[@]}" || complaints "${some[@]}"; bulky "$@"; return; fi
    k="${#pids[@]}"
    ERR="$err.$k" bring "$to" "${some[@]}" & pids+=("$!")
    (( k == 7 || i + 200 > $# )) || continue
    for k in "${!pids[@]}"; do ERR="$err.$k"; wait "${pids[k]}" || complaints; done
    ERR="$err" pids=()
  done
  bulky "$@"
}
# bulky <name>…, for the two above: sees to LIMIT, and says which file it is. Asked of what
# came, for a cp that shares blocks writes nothing that ulimit would count; and of what is
# here, where cp has failed. CALLED is its name in the original.
CALLED=""
bulky() {
  local big="" place i
  local -a some=()
  [[ -n "$LIMIT" ]] || return 0
  for (( i = 1; i <= $#; i += 200 )); do
    some=("${@:i:200}")
    for place in "$to" .; do
      [[ -z "$big" && ( "$place" != . || -n "$fatal" ) ]] || continue
      big="$(cd -- "$place" && find "${some[@]/#/./}" -prune -type f -size "+$(( LIMIT * 1024 ))c" 2>/dev/null)"
    done
  done
  [[ -z "$big" ]] || { big="${big%%$'\n'*}"; fatal="$(shown "${CALLED:-${big#./}}") is larger than $(( LIMIT / 1024 )) MB, as git makes none"; }
}
# git_takes <folder>: whether git takes it for a git directory, as it looks for one in each
# folder on its way up: something named HEAD, be it a link that leads nowhere; and beside it
# objects and refs, or a commondir that says where those are. As _is_git_dir() in sandbox.sh,
# which has more to find: one whose HEAD a session has moved away, for git takes none without;
# and which passes over loose refs of these names, where nothing else is lost here.
git_takes() {
  [[ -L "$1/HEAD" || ( -e "$1/HEAD" && ! -d "$1/HEAD" ) ]] || return 1
  [[ -L "$1/commondir" || ( -e "$1/commondir" && ! -d "$1/commondir" ) ]] || { ! is_free "$1/objects" && ! is_free "$1/refs"; }
}
# own_worktree <.git>: whether this is the file of a linked worktree of the repository
# itself, $common, which is known to stay there.
own_worktree() {
  local line="" rc=0 PRINTED="$TMP/named.$BASHPID"
  # One disk that does not answer is enough to wait for.
  [[ ! -e "$TMP/no_answer" && -f "$1" && ! -L "$1" ]] && watched head -c 4200 "./$1" && IFS= read -r line < "$PRINTED"
  line="${line#gitdir: }"; [[ -n "$line" ]] || return 1
  timed 20 same_folder "${line%/*}" "$common/worktrees" || rc=$?
  (( rc != 124 )) || : > "$TMP/no_answer"
  return "$rc"
}
# git_haul [<tries>]: haul() for what git has in its directories. What did not come is for
# whole() or for spare() to see to. Nothing is no failure: not everything is there in every
# repository. Many tries, for a git that commits all the time renews .git with each lock.
git_haul() {
  local HOLES="" TRIES="${1:-60}"
  local -a WITHIN=("${HELD[@]}")
  haul || return 1
  [[ -z "$unread" ]] || { because "$unread"; return 1; }
  (( ${#AWAY[@]} == 0 )) || { because "$(shown "${AWAY[0]}") is away, or comes and goes; try again once nobody moves it"; return 1; }
}
# whole: 1, with a word in $ERR, where something did not come that there is no copy without.
whole() {
  local why=""
  (( ${#LINKED[@]} == 0 )) || { a_link "${LINKED[0]}"; return 1; }
  if (( ${#STILL[@]} > 0 )); then why="somebody keeps changing $(shown "${STILL[0]}"); try again later"
  elif (( ${#OUT[@]} > 0 )); then why="$(shown "${OUT[0]}") leads out of the original"
  elif (( ${#DEEP[@]} > 0 )); then why="$(shown "${DEEP[0]}") lies in more folders than git makes"
  elif (( ${#FAR[@]} > 0 )); then why="the path of $(shown "${FAR[0]}") is too long in the copy"
  elif (( ${#CROWD[@]} > 0 )); then why="$(shown "${CROWD[0]}") has more than $MOST_NAMES files, as git makes none"
  elif (( ${#ODD[@]} > 0 )); then why="$(shown "${ODD[0]}") is no file, and git would wait for it"
  elif (( ${#SAME[@]} > 0 )); then why="the copy's disk takes the name of $(shown "${SAME[0]}") for another's"; fi
  [[ -z "$why" ]] || { because "$why"; return 1; }
}
a_link() { because "$(shown "$1") is a link, and a copy follows none among git's own files. If you did not make it, remove the link, and nothing else: it can lead to anything of yours. Only if you made it, put what it leads to in its place"; }
# spare [<path>]…: says what haul() did not bring, of what lies there or of all, and takes it
# off the lists: there is a copy without it. The links are said once for all, at the end; of a
# folder that never was quiet the files alone are missing.
spare() {
  local list path place
  local -a those=() others=()
  for list in STILL OUT ODD SAME LINKED WENT DEEP FAR CROWD; do
    local -n _sp_all="$list"
    those=() others=()
    for path in "${_sp_all[@]}"; do
      if (( $# == 0 )); then those+=("$path"); continue; fi
      for place in "$@"; do [[ "$path/" != "$place"/* ]] || { those+=("$path"); continue 2; }; done
      others+=("$path")
    done
    _sp_all=("${others[@]}")
    case "$list" in
      STILL)
        for path in "${those[@]:0:20}"; do say WARNING "the files of a folder are not in the copy, since somebody kept changing it: $(shown "$path")"; done
        (( ${#those[@]} <= 20 )) || say WARNING "and those of $(( ${#those[@]} - 20 )) more" ;;
      OUT) left_out "it leads out of the original" "${those[@]}" ;;
      ODD) left_out "it is no file, and git would wait for it" "${those[@]}" ;;
      SAME) left_out "the copy's disk takes its name for another's" "${those[@]}" ;;
      DEEP) left_out "it lies in some $DEEPEST folders, one in the other" "${those[@]}" ;;
      CROWD) left_out "it has more than $MOST_NAMES files" "${those[@]}" ;;
      FAR) some WARNING "not in the copy, since the path would be too long there; a shorter folder for copies can have room for it${SIDE:+ (SANDBOX_COPIES_DIR)}" "${those[@]}" ;;
      LINKED) GIT_LINKS+=("${those[@]}") ;;
      WENT) some WARNING "not in the copy, since they went while it was made" "${those[@]}" ;;
    esac
  done
}
GIT_LINKS=()
# HELD has the original (HERE) and the directory with its branches, where that lies elsewhere,
# as hold() names them.
HELD=()
# take <path> <place>: brings one small file of a git directory, where it is there; 1, with a
# word in $ERR, where it cannot be had.
take() {
  local folder="${1%/*}"
  no_jobs; job "${folder:-/}" "${2%/*}" "${1##*/}" "${2##*/}"
  LIMIT=4096 git_haul && whole
}
# pointed <file> <folder> <variable>: the path that a file of git's names, of which take()
# has brought a copy, relative to the folder unless absolute. git writes one line.
pointed() {
  local -n _po_out="$3"
  _po_out="$(head -c 4200 "$1" 2>/dev/null && printf .)" || return 1
  _po_out="${_po_out%.}"; _po_out="${_po_out%%$'\n'*}"; _po_out="${_po_out#gitdir: }"
  [[ -n "$_po_out" ]] || return 1
  [[ "$_po_out" == /* ]] || _po_out="$2/$_po_out"
}

# ── git, and the settings ────────────────────────────────────────────────────

# there <arguments>: git for a file of settings, and to say its version. By nobody's settings
# else: git reads the user's own for this too, and they can include a file in the original.
there() {
  local rc=0
  not_stuck
  local start="$SECONDS"
  timed 60 by_itself "$@" || rc=$?
  (( rc != 124 )) || stuck 60 "$start" "$@"
  return "$rc"
}
by_itself() {
  unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
  export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOC_LIMIT="$MOST_MEMORY"
  exec git -C / -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"
}
# all_of <array> <file> <what it has>: reads a list, split at NUL, whole into the array. bash
# takes many times its size of memory for that, and on a Mac nothing limits a script: so there
# is no copy where a container has made one longer than any that people have. As for lists
# that awk reads: see repository(). Whoever makes one writes END after it, once all went well.
MOST=33554432                      # bytes
SOME=33554500                      # as much as keep() is to bring of one, which shows that it is longer
all_of() {
  local -n _ao_out="$1"
  ! longer "$2" "$MOST" || refuse "$3 are a list of more than $(( MOST / 1048576 )) MB, as nobody has one, and a container can have made that"
  mapfile -t -d '' _ao_out < "$2"
  (( ${#_ao_out[@]} > 0 )) && [[ "${_ao_out[-1]}" == END ]] || failed "$3 are a list without its end: something has ended what made it"
  unset '_ao_out[-1]'
}
longer() {  # <file> <bytes>
  # What the last program has said in $ERR is still to be read.
  local it; it="$(find "$1" -size "+${2}c" 2>/dev/null)" || failed "a list in the temporary folder cannot be looked at"
  [[ -n "$it" ]]
}
# records <array> <command>…: its output, split at NUL, goes into the array; 1 where that is git's
# word for none, and 2 where git cannot do it. It is the end where git was ended.
records() {
  { "${@:2}" && printf 'END\0'; } 2>"$ERR" | keep "$TMP/records" "$SOME" || case $? in
    1) return 1 ;;
    113) failed "the temporary folder cannot be written: $(reason)" ;;
    141) ;;                                                # it is too long, see below
    [2-9]|12[0-8]) return 2 ;;
    *) [[ "$2" != into ]] || shift 2; failed "git has ended before its time: git $(shown "${*:3}")" ;;
  esac
  all_of "$1" "$TMP/records" "the settings of the original or its branch"
}
# setting <key> [<value>]: puts it into SET as git writes it into a configuration file, with a
# header where it is not in SECTION, that of the setting before. set_down prints them.
SECTION=""
setting() {
  local section="${1%%.*}" sub value="${2-}"
  if [[ "$1" == *.*.* ]]; then
    sub="${1#*.}"; sub="${sub%.*}"; sub="${sub//\\/\\\\}"
    section+=" \"${sub//\"/\\\"}\""
  fi
  [[ "$section" == "$SECTION" ]] || SET+=("[$section]")
  SECTION="$section"
  (( $# > 1 )) || { SET+=($'\t'"${1##*.}"); return; }
  value="${value//\\/\\\\}"; value="${value//\"/\\\"}"; value="${value//$'\n'/\\n}"; value="${value//$'\t'/\\t}"
  [[ "$value" != [[:space:]]* && "$value" != *[[:space:]] && "$value" != *[\;\#$'\r']* ]] || value="\"$value\""
  SET+=($'\t'"${1##*.} = $value")
}
SET=()
no_settings() { SET=() SECTION=""; }
set_down() { printf '%s\n' "${SET[@]}"; }
entry() {  # <key, and after a newline its value, where it has one>: as git lists it
  if [[ "$1" == *$'\n'* ]]; then setting "${1%%$'\n'*}" "${1#*$'\n'}"; else setting "$1"; fi
}
# The settings that stand in a repository's own files are in OWN, a scope (local or worktree)
# and an entry each. What a file says that these include is not known here: a container can
# have written it, and nothing of it counts on the host. own_settings, for repository(), sets
# OWN, and by it format, PARTIAL for a partial clone, INCLUDES, and USED, the submodules in use.
#   One that is longer than anybody writes any counts nowhere, and there cannot be more than
# anybody has: either takes bash minutes.
ANY_PARTIAL="" TOO_LONG=()
own_settings() {
  local item key linked=""
  local -a list=()
  [[ -f "$stand/own" ]] || : > "$stand/own"
  records list there config --file "$stand/own" --no-includes --list -z || return 1
  for item in "${list[@]}"; do
    (( ${#item} <= 8000 )) || { TOO_LONG+=("${in_copy:+$in_copy: }${item:0:600}"); continue; }
    OWN+=(local "$item") key="${item%%$'\n'*}"
    case "$key" in
      extensions.worktreeconfig) linked=1 ;;
      extensions.objectformat) format="${item#*$'\n'}" ;;
      remote.*.promisor) PARTIAL=1 ;;
      include.path|includeif.*.path) INCLUDES=1 ;;
      submodule.*.url) key="${key#submodule.}"; USED["/${key%.url}"]=1 ;;
    esac
  done
  (( ${#OWN[@]} <= 100000 )) || { because "there are more than 50000 settings, and nobody has that many"; return 1; }
  [[ "$format" == @(sha1|sha256) ]] || { because "its object format is unknown: $(shown "$format")"; return 1; }
  [[ -z "$linked" ]] || says_yes extensions.worktreeconfig || linked=""
  [[ -z "$PARTIAL" ]] || says_yes 'remote.*.promisor' || PARTIAL=""
  ANY_PARTIAL+="$PARTIAL"
  [[ -n "$linked" && -f "$stand/own.worktree" ]] || return 0
  records list there config --file "$stand/own.worktree" --no-includes --list -z || return 1
  for item in "${list[@]}"; do
    (( ${#item} <= 8000 )) || { TOO_LONG+=("${in_copy:+$in_copy: }${item:0:600}"); continue; }
    OWN+=(worktree "$item")
    [[ "$item" != include.path$'\n'* && "$item" != includeif.*.path$'\n'* ]] || INCLUDES=1
  done
}
# says_yes <pattern of keys>: whether one of them says yes in the repository's own settings, as git
# reads such a word. By any other word git would end wherever it needs that one.
says_yes() {
  local i key VALUE
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    key="${OWN[i + 1]%%$'\n'*}" VALUE="${OWN[i + 1]#*$'\n'}"
    # shellcheck disable=SC2053  # a pattern
    [[ "$key" == $1 ]] || continue
    [[ "${OWN[i + 1]}" == *$'\n'* ]] || VALUE=true
    [[ ! "$VALUE" =~ ^[+-]?0*[1-9][0-9]*[kKmMgG]?$ ]] || VALUE=true
    ! yes_or_no || [[ "$VALUE" != true ]] || return 0
  done
  return 1
}
# users_settings, for the original: writes the user's own, global, system and by the
# environment, to $TMP/user, for a file that is git's global configuration in the copy; and
# sets USERS, the filters among them. git gets the original's place, for an includeIf can ask
# for that, but the settings of a stand-in, which has the remotes' addresses for the same
# reason. So of the original it opens HEAD alone, for its branch. What stands in a file in the
# original is not the user's own, also where the user's configuration is that file or includes
# it: of that INSIDE gets the filters, and OTHERS the file of core.excludesFile.
declare -A USERS=() INSIDE=()
OTHERS=""
users_settings() {
  local i scope from item key list=() passed=() cond="$TMP/cond"
  local -A theirs=()
  way_to "$cond/objects" "$cond/refs" || return 1
  no_settings
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do [[ "${OWN[i + 1]}" != remote.*.url$'\n'* || "${OWN[i + 1]#*$'\n'}" == *[[:cntrl:]]* ]] || entry "${OWN[i + 1]}"; done
  set_down | keep "$cond/config" || return 1
  { timed 20 their_list && printf 'END\0'; } 2>"$ERR" | keep "$TMP/list" "$SOME" || case $? in
    124) because "git has not read your own settings within 20 seconds. A file that they include, or $(shown "$its_git/HEAD"), can be a pipe or without an end"; return 1 ;;
    141) ;;
    *) return 1 ;;
  esac
  all_of list "$TMP/list" "your own settings"
  for (( i = 0; i + 2 < ${#list[@]}; i += 3 )); do
    scope="${list[i]}" from="${list[i + 1]}" item="${list[i + 2]}" key="${list[i + 2]%%$'\n'*}"
    [[ "$scope" != local && "$scope" != worktree ]] || continue                             # the stand-in's
    if [[ "$from" == file:/* && -z "${theirs["$from"]:-}" ]]; then theirs["$from"]=yes; ! outside "${from#file:}" || theirs["$from"]=no; fi
    if [[ "$from" == file:* && "${theirs["$from"]:-yes}" == yes ]]; then
      case "$key" in core.excludesfile) OTHERS="${item#*$'\n'}" ;; filter.*) INSIDE["$key"]=""; [[ "$item" != *$'\n'* ]] || INSIDE["$key"]="${item#*$'\n'}" ;; esac
      continue
    fi
    case "$key" in filter.*) if [[ "$item" == *$'\n'* ]]; then USERS["$key"]="${item#*$'\n'}"; else USERS["$key"]=true; fi ;; esac
    withheld "$key" || passed+=("$item")
  done
  # The user's filters can ask git for any of them, see ASIDE. git itself gets only those that
  # say how files are written: by another it can make something that is no repository here.
  no_settings; for item in "${passed[@]}"; do entry "$item"; done; set_down | keep "$TMP/user.all" || return 1
  no_settings; for item in "${passed[@]}"; do case "${item%%$'\n'*}" in core.autocrlf|core.eol|core.safecrlf|core.excludesfile|core.attributesfile|safe.directory) entry "$item" ;; esac; done; set_down | keep "$TMP/user" || return 1
  their_file core.excludesFile ignore && their_file core.attributesFile attributes
}
# their_file <key> <name>, for users_settings(): a file of the user's that git reads for each
# command. It can lie in a repository of dotfiles, or be a link into one, this one or another,
# and there a container can make a pipe of it, or a link: so git gets a copy.
their_file() {
  local file="" REACHED=""
  file="$(there config --file "$TMP/user" --type=path --get "$1" 2>"$ERR")" || { (( $? == 1 )) || return 1; false; } || file="${XDG_CONFIG_HOME:-${HOME:-/nonexistent}/.config}/git/$2"
  [[ -n "$file" ]] || return 0
  way_to "$TMP/theirs" && : > "$TMP/theirs/$2" || return 1
  # What is not there now can be there when git looks.
  if outside "$file" || [[ -z "$REACHED" ]]; then
    is_free "$file" || timed 20 plain_copy "$file" > "$TMP/theirs/$2" 2>/dev/null \
      || { : > "$TMP/theirs/$2"; [[ ! -e "$file" ]] || say WARNING "your own $1 does not count, since it cannot be read, or not within 20 seconds: $(shown "$file")"; }
  elif take "$REACHED" "$TMP/theirs/its.$2" && [[ -f "$TMP/theirs/its.$2" ]]; then put "$TMP/theirs/$2" < "$TMP/theirs/its.$2" || return 1
  elif ! is_free "$REACHED"; then say WARNING "your own $1 does not count, since it leads to a link in the original, or to no file: $(shown "$REACHED")"; fi
  no_settings; setting "${1,,}" "$TMP/theirs/$2"; set_down >> "$TMP/user.all" && set_down >> "$TMP/user"
}
plain_copy() { ulimit -S -f 4096; exec cat -- "$1"; }
their_list() {
  export GIT_DIR="$its_git" GIT_COMMON_DIR="$TMP/cond" GIT_ALLOC_LIMIT="$MOST_MEMORY"
  exec git -C / -c core.hooksPath=/dev/null -c core.fsmonitor=false config --list -z --show-scope --show-origin --includes
}
# withheld <key>: whether git in the copy does not get to know of it while the copy is
# made: what runs a program that is no filter, leads elsewhere, or says how a git
# directory is built, which git asks the file system itself.
withheld() {
  case "$1" in
    hook.*|core.hookspath|core.fsmonitor|include.*|includeif.*|core.worktree|url.*|remote.*.promisor|remote.*.partialclonefilter) ;;
    filter.*) ;;                                           # see allowed_filters()
    lfs.extension.*) ;;                                    # git-lfs would start them in the copy
    lfs.storage|lfs.customtransfer.*|lfs.standalonetransferagent|lfs.*.standalonetransferagent) ;;
    extensions.*|core.repositoryformatversion|core.bare|core.filemode|core.symlinks|core.ignorecase|core.precomposeunicode) ;;
    *) return 1 ;;
  esac
}
# typed <key> <value>: sets VALUE to what the copy's settings may have for this key; 1 where
# they have no such key, or that is no value for it. A container can have written any text, and
# this one is read on the host, by git and by whatever else looks there. So there are only those
# without which status, commit, fetch and push would be wrong there; none by which a git that
# the user starts would do another thing than he said, as remote.<name>.push does, which can
# delete a branch at the remote. And each has its kind,
# and none has a character by which a shell would start another command, put in the value of
# something, or write to a file.
#   copies-lib.sh cuts this function out, with yes_or_no() and plain() and nothing else, and asks it
# of a finished copy. So it goes by nothing that stands outside of these three: a variable from
# elsewhere is empty there, and a list of what may not be would let everything pass.
typed() {
  local key="$1" name="" from at
  VALUE="$2"
  # What stands between the first point and the last is somebody's name for a thing.
  if [[ "$1" == *.*.* ]]; then name="${1#*.}"; name="${name%.*}"; key="${1%%.*}.*.${1##*.}"; plain "$name" || return 1; fi
  # What kept() writes in each, word for word.
  case "$key=$VALUE" in
    fetch.output=only-from-the-container|fetch.parallel=-1|branch.autosetupmerge=false|lfs.skipdownloaderrors=true) return 0 ;;
    'lfs.url=file:///nonexistent/fetch-and-push-from-the-container') return 0 ;;
    'remote.*.url=file:///nonexistent/fetch-and-push-from-the-container'|'remote.*.url=file:///nonexistent/fetch-and-push-from-the-container/a-folder') return 0 ;;
    'remote.*.pushurl=file:///nonexistent/fetch-and-push-from-the-container'|'remote.*.pushurl=file:///nonexistent/fetch-and-push-from-the-container/a-folder') return 0 ;;
  esac
  [[ "$VALUE" != *[[:cntrl:]\`\$\"\\\;\|\<\>\&]* && "$VALUE" != *$'\xc2'[$'\x80'-$'\x9f']* && "$VALUE" != -* && ${#VALUE} -le 4096 ]] || return 1
  case "$key" in
    core.sparsecheckout|core.sparsecheckoutcone|user.useconfigonly) yes_or_no ;;
    core.filemode|core.symlinks|core.ignorecase|core.precomposeunicode) yes_or_no ;;
    core.autocrlf) yes_or_no || [[ "$VALUE" == input ]] ;;
    core.eol) [[ "$VALUE" == @(lf|crlf|native) ]] ;;
    extensions.objectformat) [[ "$VALUE" == @(sha1|sha256) ]] ;;
    extensions.refstorage) [[ "$VALUE" == @(files|reftable) ]] ;;
    user.name|user.email|author.name|author.email|committer.name|committer.email) ;;
    # origin/X is the branch X there, and no other: by another line git would say of an agent's
    # branch that it is main. Pull requests, which anybody can open, come into a folder that is
    # called so. And no remote's name leads into another's.
    'remote.*.fetch')
      from="${VALUE#+}"; at="${from#*:"refs/remotes/$name/"}" from="${from%%:*}"
      [[ "$name" != */* && "${VALUE#+}" == "$from:refs/remotes/$name/$at" ]] && plain "${from//\*/x}" || return 1
      [[ "${from//[!*]/}" == ?(\*) && "$from/" != *.lock/* && "$from/" != *./* && "$from" != *..* && "$from" != */.* ]] || return 1
      [[ "$from" == "refs/heads/$at" ]] \
        || [[ "$from" =~ ^refs/(pull|pull-requests|merge-requests)/\*(/(head|merge|from))?$ && "$at" =~ ^(prs?|pulls?|pull-requests?|mrs?|merge-requests?)/\*(/(head|merge|from))?$ ]] ;;
    *) return 1 ;;
  esac
}
yes_or_no() {  # for typed(): makes VALUE one of git's two words for these; 1 where it is neither
  case "${VALUE,,}" in true|yes|on|1) VALUE=true ;; false|no|off|0|'') VALUE=false ;; *) return 1 ;; esac
}
# The same for an entry as git lists it: a key without any value says yes. Sets KEY as well.
typed_entry() {
  KEY="${1%%$'\n'*}"
  if [[ "$1" == *$'\n'* ]]; then typed "$KEY" "${1#*$'\n'}"; else typed "$KEY" true; fi
}
KEY="" VALUE=""
# making: adds to SET the copy's configuration while it is made. Of the repository's own settings
# only those count that run nothing and name no file: which files a sparse checkout has, and
# how lines end.
making() {
  local i
  SECTION=""
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    case "${OWN[i + 1]%%$'\n'*}" in core.sparsecheckout|core.sparsecheckoutcone|core.autocrlf|core.eol) ;; *) continue ;; esac
    ! typed_entry "${OWN[i + 1]}" || setting "$KEY" "$VALUE"
  done
  # git-lfs asks a server that is not there, and leaves a pointer then.
  setting lfs.url "$NOWHERE"; setting lfs.skipdownloaderrors true
  setting submodule.recurse false; setting core.splitindex false
}
# kept <all|good> <branch, or nothing>: adds to SET the copy's configuration for good: what stands
# in the repository's own files, its includes as they are written; or of that what typed()
# lets through, and the filters of git-lfs and git-crypt by our text; the rest goes to NOT_KEPT.
# Of the settings of branches only that branch's, which follows origin. Extensions say how a
# git directory is built, and the copy's is built anew, but for the objects.
#   No remote has its address there. An editor fetches by itself, and an agent can have put a link
# in the place of .git/FETCH_HEAD, through which git writes the names of branches into any file of
# the user's; and for a repository on this machine git starts a program that runs the hooks there.
# So one that leads nowhere stands in the place of each, and a remote without any gets it too, or
# git would take the remote's name for a path. nowhere() keeps apart only what copy-judge.sh asks:
# whether it was a server's. And since git empties that file before it asks a remote, two settings
# end a fetch, or a pull, before that: the first says why, and git before 2.41 goes by the second.
# git-lfs asks nobody then either, whatever .lfsconfig names. And git records no upstream for a new
# branch: it puts a new file in the place of the settings for that, and the container's own, which
# are mounted over that file, are gone with it.
NOT_KEPT=() NOWHERE=file:///nonexistent/fetch-and-push-from-the-container
nowhere() { if [[ "$1" == file:* || "$1" == *::* || ! "$1" =~ ^[^/]+: ]]; then printf '%s/a-folder' "$NOWHERE"; else printf '%s' "$NOWHERE"; fi; }
kept() {
  local i key name PROGRAM CLEAN SMUDGE PROCESS
  local -A own=() ours=() remotes=()
  if [[ "$1" == good ]]; then
    setting fetch.output only-from-the-container; setting fetch.parallel -1; setting branch.autosetupmerge false
    setting lfs.url "$NOWHERE"; setting lfs.skipdownloaderrors true
  fi
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do own["${OWN[i + 1]%%$'\n'*}"]="${OWN[i + 1]#*$'\n'}"; done
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    key="${OWN[i + 1]%%$'\n'*}"
    case "$key" in
      core.repositoryformatversion|core.bare|core.worktree|core.filemode|core.symlinks|core.ignorecase|core.precomposeunicode) continue ;;
      core.excludesfile|lfs.storage) continue ;;
      extensions.partialclone) ;;
      extensions.*) continue ;;
      branch.*.*) [[ -n "$2" && "${key%.*}" == "branch.$2" && "$key" != *.remote && "$key" != *.merge ]] || continue ;;
    esac
    if [[ "$1" == all ]]; then entry "${OWN[i + 1]}"; continue; fi
    name="${key#*.}"; name="${name%.*}"
    [[ "$key" != remote.*.* ]] || ! plain "$name" || remotes["/$name"]="${remotes["/$name"]:-}"
    if typed_entry "${OWN[i + 1]}"; then setting "$key" "$VALUE"; continue; fi
    case "$key" in
      # By these git asks a remote by itself, wherever it lacks an object, for a history too.
      remote.*.promisor|remote.*.partialclonefilter|extensions.partialclone) continue ;;
      # These run nothing, and git does without them.
      core.logallrefupdates|core.longpaths|core.safecrlf|submodule.*.url|submodule.*.active|lfs.repositoryformatversion|workflows.sessionbranch) continue ;;
      remote.*.url|remote.*.pushurl)
        ! plain "$name" || { setting "$key" "$(nowhere "${OWN[i + 1]#*$'\n'}")"; [[ "$key" != remote.*.url ]] || remotes["/$name"]=1; } ;;
    esac
    if [[ "$key" == filter.*.* ]] && written "$name" "${own["filter.$name.smudge"]:-}" "${own["filter.$name.process"]:-}"; then
      [[ -z "${ours["/$name"]:-}" ]] || continue
      ours["/$name"]=1
      setting "filter.$name.clean" "$CLEAN"; setting "filter.$name.smudge" "$SMUDGE"
      [[ -z "$PROCESS" ]] || setting "filter.$name.process" "$PROCESS"
      setting "filter.$name.required" true
    else NOT_KEPT+=("the setting $key"); fi
  done
  for name in "${!remotes[@]}"; do [[ -n "${remotes[$name]}" ]] || setting "remote.${name#/}.url" "$(nowhere "")"; done
  [[ -n "$2" ]] || return 0
  if [[ "$1" == all || "$2" != *[[:cntrl:]\`\$\"\\\;\|\<\>\&]* ]]; then setting "branch.$2.remote" origin; setting "branch.$2.merge" "refs/heads/$2"
  else NOT_KEPT+=("the setting branch.$2.merge"); fi
}

# ── The files, and the filters ───────────────────────────────────────────────

# outside <path>: whether something is there, and neither it nor what it leads to lies in the
# original, in its git directories or in the copy; REACHED is where it does.
REACHED=""
outside() {
  local path="$1" real="" to i
  REACHED=""
  for (( i = 0; i < 20; i++ )); do
    physical "${path%/*}/" real || return 1
    path="${real%/}/${path##*/}"
    ! through "$path" "${HELD[@]}" "${TOPS[$DEST]}" || { REACHED="$path"; return 1; }
    [[ -L "$path" ]] || { [[ -e "$path" ]]; return; }
    to="$(readlink -n "$path" && printf .)"; to="${to%.}"
    [[ "$to" == /* ]] || to="${path%/*}/$to"
    path="$to"
  done
  return 1
}
# written <filter> <its smudge> <its process>: whether these are the texts that a program
# writes there itself: `git lfs install`, with --skip-smudge or without, and git-crypt's init
# and unlock, with a key's name or without. Sets PROGRAM, and CLEAN, SMUDGE and PROCESS to the
# same as it stands here: what runs is never a text of the repository's. git-crypt writes its
# own path, which does not count: the one in the user's PATH does.
written() {
  local key head tail
  PROGRAM="" CLEAN="" SMUDGE="" PROCESS=""
  case "$1" in
    lfs)
      PROGRAM=git-lfs CLEAN='git-lfs clean -- %f'
      case "$2|$3" in
        'git-lfs smudge -- %f|git-lfs filter-process') SMUDGE='git-lfs smudge -- %f' PROCESS='git-lfs filter-process' ;;
        'git-lfs smudge --skip -- %f|git-lfs filter-process --skip') SMUDGE='git-lfs smudge --skip -- %f' PROCESS='git-lfs filter-process --skip' ;;
        *) return 1 ;;
      esac ;;
    git-crypt|git-crypt-?*)
      PROGRAM=git-crypt key="${1#git-crypt}" key="${key#-}"
      [[ "$key" != *[!A-Za-z0-9_-]* && ${#key} -le 128 ]] || return 1
      tail="git-crypt\" smudge${key:+ --key-name=$key}"
      [[ -z "$3" && "$2" == '"'*"$tail" ]] || return 1
      head="${2#\"}" head="${head%"$tail"}"
      [[ -z "$head" || ( "$head" == /* && "$head" == */ && "$head" != *[\"\\\$\`[:cntrl:]]* ) ]] || return 1
      CLEAN="git-crypt clean${key:+ --key-name=$key}" SMUDGE="git-crypt smudge${key:+ --key-name=$key}" ;;
    *) return 1 ;;
  esac
}
# names_inside <command>: whether a command of the user's own names something in the
# repository, or a program that is a link into it; sets WORD to that. A container can have
# put anything there. This is for the NOTE alone: it sees what is written out, but not what
# the shell puts together, nor another name that the disk has for a file. See ASIDE.
names_inside() {
  local said="$1" path
  local -a words=()
  said="${said//'${HOME}'/$HOME}"; said="${said//'$HOME'/$HOME}"; said="${said//\\/}"
  for WORD in "$ORIGINAL" "${ARGS[0]%/}"; do [[ "$WORD" != /?* || "$said" != *"$WORD"/* ]] || return 0; done
  IFS=$' \t\n"\'`$(){}<>;&|=,:' read -r -d '' -a words <<< "$said"
  for WORD in "${words[@]}"; do
    [[ "$WORD" != \~/* ]] || WORD="$HOME/${WORD:2}"
    case "$WORD" in
      ''|-*|.|..) ;;
      ./*|../*|*/../*) return 0 ;;
      /*)
        # One that is not there can be the end of a path that the shell puts together.
        if [[ -e "$WORD" || -L "$WORD" ]]; then outside "$WORD" || return 0
        else ! in_repository "${WORD#/}" || return 0; fi ;;
      */*) ! in_repository "$WORD" || return 0 ;;
      *)
        if path="$(type -P -- "$WORD")"; then outside "$path" || return 0
        else ! in_repository "$WORD" || return 0; fi ;;
    esac
  done
  return 1
}
# in_repository <path>, for names_inside(): whether the original's checkout has that, or the
# commit that is checked out here.
in_repository() { [[ -n "$checkout" && -e "$checkout/$1" ]] || into "$to" "$folder" cat-file -e "HEAD:$1" 2>/dev/null || (( $? > 128 )); }
# What goes before each command, the user's own and those of ours for git-lfs and git-crypt: it
# starts in an empty folder, and that is the checkout as far as git tells it. So it comes to
# nothing in the copy by a name, whatever the shell and the disk make of that; nor do programs
# that look in the folder they are in, as npx, make and python -m do. The copy's git directory
# it knows, for the settings and keys, and the user's own settings too.
ASIDE='cd "$COPY_MAKE_EMPTY" && export GIT_WORK_TREE="$PWD" && export GIT_CONFIG_GLOBAL="$COPY_MAKE_THEIRS" && unset OLDPWD GIT_PREFIX GIT_ALLOC_LIMIT COPY_MAKE_EMPTY COPY_MAKE_THEIRS || exit 1; '
# its_program <command>: the first word that names one. What follows can be a password.
its_program() {
  local -a parts=()
  read -r -a parts <<< "${1%%$'\n'*}"
  while (( ${#parts[@]} > 1 )) && [[ "${parts[0]}" == *=* ]]; do parts=("${parts[@]:1}"); done
  printf '%s' "${parts[0]:-}"
}
# its_words <line>: what a filter's program has said, or the shell or git of it, without the whole
# command, which these two put before it.
its_words() {
  if [[ "$1" != *"$ASIDE"* ]]; then printf '%s' "$1"
  elif [[ "$1" =~ ^.*:\ (line\ )?[0-9]+:\ (.*)$ ]]; then printf '%s' "${BASH_REMATCH[2]}"
  elif [[ "$1" =~ ^.*:\ ([^:]+:\ ((command\ )?not\ found|Permission\ denied|No\ such\ file\ or\ directory))$ ]]; then printf '%s' "${BASH_REMATCH[1]}"      # a Mac's sh
  elif [[ "$1" =~ ^.*(died of signal [0-9]+).*$ ]]; then printf 'it %s' "${BASH_REMATCH[1]}"
  else printf 'its command failed'; fi
}
# allowed_filters, for files(): adds the filters that may run to SET. Nothing that
# the repository's own settings name does, whatever file they stand in: a container can have
# written that, also .git/config, where the repository was made in a session or was not
# protected. Where they have what git-lfs or git-crypt writes itself, that text of ours
# counts. Any other of theirs is passed over, and the user's own filter of that name applies,
# unless its command names something in the repository. An empty text runs nothing, so it
# does switch the user's off. Sets LEFT, with the reason, for those that do not run.
allowed_filters() {
  local i key name path smudge process required WORD PROGRAM CLEAN SMUDGE PROCESS
  local -A own=() known=()
  for key in "${!INSIDE[@]}"; do [[ -n "$commit" ]] || own["$key"]="${INSIDE["$key"]}"; done
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    key="${OWN[i + 1]%%$'\n'*}"
    if [[ "${OWN[i + 1]}" == *$'\n'* ]]; then own["$key"]="${OWN[i + 1]#*$'\n'}"; else own["$key"]=""; fi
  done
  for key in "${!own[@]}" "${!USERS[@]}"; do
    case "$key" in filter.*.smudge|filter.*.process) name="${key#filter.}"; known["/${name%.*}"]=1 ;; esac
  done
  SECTION=""
  for name in "${!known[@]}"; do
    name="${name#/}" key="filter.$name"
    smudge="${own["$key.smudge"]:-}" process="${own["$key.process"]:-}"
    if [[ -n "$smudge$process" ]]; then
      if ! written "$name" "$smudge" "$process"; then
        LEFT["/$name"]="the repository's own settings name its program, and a container can have written them: $(shown "$(its_program "${process:-$smudge}")"), and what stands behind it. Read that first: set in your global git configuration, as filter.$(shown "$name").$([[ -n "$process" ]] && printf process || printf smudge), it runs for every repository that asks for a filter of this name"
      elif path="$(type -P "$PROGRAM")" && outside "$path"; then
        [[ -z "$PROCESS" ]] || setting "$key.process" "$ASIDE$PROCESS"
        setting "$key.smudge" "$ASIDE$SMUDGE"; setting "$key.required" true
        continue
      else LEFT["/$name"]="$PROGRAM is not in your PATH, or is there from the original"; fi
    fi
    smudge="" process="" required="${USERS["$key.required"]:-}"
    [[ -n "${own["$key.smudge"]-x}" ]] && smudge="${USERS["$key.smudge"]:-}"
    [[ -n "${own["$key.process"]-x}" ]] && process="${USERS["$key.process"]:-}"
    [[ -n "$smudge$process" ]] || continue
    if written "$name" "$smudge" "$process"; then
      path="$(type -P "$PROGRAM")" || { LEFT["/$name"]="$PROGRAM is not in your PATH, though your own git configuration names it"; continue; }
      outside "$path" || { LEFT["/$name"]="$PROGRAM in your PATH leads into the original"; continue; }
    elif names_inside "$smudge" || names_inside "$process"; then
      LEFT["/$name"]="its command in your own git configuration names something in the repository, which a container can have written: $(shown "$WORD")"; continue
    fi
    smudge="${smudge:+$ASIDE$smudge}" process="${process:+$ASIDE$process}"
    [[ -z "$process" ]] || setting "$key.process" "$process"
    [[ -z "$smudge" ]] || setting "$key.smudge" "$smudge"
    [[ -z "$required" ]] || setting "$key.required" "$required"
  done
}

# files, for repository(): writes the files of the commit that HEAD names.
# A filter that is not `required` and fails leaves its file as git stores it, and git
# says neither which file that is nor, of some filters, anything at all. So all are
# required at first, and where that fails, it is done again as they are set, and said.
files() {
  local key name rc failed="" words=""
  local -a list=()
  local -A runs=() filters=() strict=() LEFT=() MUTE=()
  SET=("$(cat "$to/config")") || failed "the settings cannot be written"
  making; allowed_filters; set_down | keep "$stand/making" && put "$to/config" < "$stand/making" || failed "the settings cannot be written: $(reason)"
  at "git writes the files"
  records list into "$to" "$folder" config -z --get-regexp '^filter\..*\.(smudge|process)$' || { (( $? == 1 )) || failed "the filters cannot be listed: $(reason)"; list=(); }
  for name in "${list[@]}"; do key="${name%%$'\n'*}"; runs["/$key"]="${name#*$'\n'}"; done
  for key in "${!runs[@]}"; do
    name="${key#/filter.}"; [[ -z "${runs[$key]}" ]] || filters["/${name%.*}"]=1
  done
  for name in "${!filters[@]}"; do strict["$name"]=1; done
  if (( ${#strict[@]} > 0 )) && ! strictly; then
    # So each process is asked what it can do. One that only cleans has nothing to do here, and
    # git calls that a failure of one that is required. Without one that gives no answer, as
    # where git-lfs is there by half, git ends, or passes over its files without a word: so these
    # stay as they are stored, and that is said.
    strict=()
    for name in "${!filters[@]}"; do
      key="${runs["/filter.${name#/}.process"]:-}" rc=0
      [[ -z "$key" ]] || smudges "$key" || rc=$?
      case "$rc" in
        0) strict["$name"]=1 ;;
        2) MUTE["$name"]=1 LEFT["$name"]="its program does not work: $(shown "$(its_program "${key#"$ASIDE"}")") does not tell git what it can do ($(reason))" ;;
      esac
    done
    if (( ${#MUTE[@]} > 0 )); then
      SET=("$(cat "$stand/making")") && SECTION="" || failed "the settings cannot be written"
      for name in "${!MUTE[@]}"; do
        unset 'filters[$name]'; key="filter.${name#/}"
        setting "$key.process" ""; setting "$key.smudge" ""; setting "$key.required" false
      done
      set_down | keep "$stand/making" && put "$to/config" < "$stand/making" || failed "the settings cannot be written: $(reason)"
    fi
    (( ${#strict[@]} == ${#filters[@]} && ${#MUTE[@]} == 0 )) || { failed="" words=""; (( ${#strict[@]} == 0 )) || strictly; }
  fi
  if [[ -n "$failed" || "${#strict[@]}" == 0 ]]; then
    tree || return 1
  fi
  [[ -z "$failed" ]] || say WARNING "a filter did not work, so files can be as git stores them. The first: $(shown "${in_copy:+$in_copy/}$failed")${words:+ ($(shown "$words"))}"
  not_run
}
tree() {  # and sets lacking to how many LFS files the original does not have
  local rc=0 LASTS=3600                                    # there can be very many
  (( ${#filters[@]} == 0 )) || LASTS=""
  into "$to" "$folder" -c checkout.workers=0 -c core.bigFileThreshold=32m read-tree --reset -u HEAD 2>"$ERR" || rc=$?
  ! was_ended "$rc" || failed "the files cannot be written: git has ended before its time"
  lacking="$(grep -c '^Error downloading object: ' "$ERR")" || (( $? == 1 )) || failed "what git has said cannot be read"
  return "$rc"
}
# strictly, for files(): the same with the filters of strict required. Where that fails,
# failed is the file and its filter, and words what the filter said.
strictly() {
  local name line
  SET=("$(cat "$stand/making")") && SECTION="" || failed "the settings cannot be written"
  for name in "${!strict[@]}"; do setting "filter.${name#/}.required" true; done
  set_down | put "$to/config" || failed "the settings cannot be written: $(reason)"
  if ! tree; then
    while IFS= read -r line; do
      case "$line" in
        'fatal: '*': smudge filter '*' failed') failed="${line#fatal: }" ;;
        'error: '*'external filter '*) ;;
        *) words="${words:-$(its_words "${line#fatal: }")}" ;;
      esac
    done < "$ERR"
    failed="${failed:-$(reason)}"
  fi
  put "$to/config" < "$stand/making" || failed "the settings cannot be written: $(reason)"
  [[ -z "$failed" ]]
}
# smudges <command>, for files(): whether a filter's process says that it can write files,
# asked as git asks it. 1 where it says that it can do something else, and 2 where it says nothing
# like that; then $ERR has its words.
smudges() {
  local answer LASTS=""
  answer="$(printf '0016git-filter-client\n000eversion=2\n00000015capability=clean\n0016capability=smudge\n0015capability=delay\n0000' \
    | into "$to" "$folder" -c "alias.ai-containers-ask=!$1" ai-containers-ask 2>"$ERR" | tr -d '\000')"
  [[ "$answer" == ????git-filter-server*capability=* ]] || return 2
  [[ "$answer" == *capability=smudge* ]]
}
# not_run, for files(): a NOTE for each filter that files ask for and that did not run: of
# LEFT, or where .git/config includes a file, any that no other setting knows.
not_run() {
  local name count first they as
  [[ -n "$INCLUDES" || ${#LEFT[@]} -gt 0 ]] || return 0
  into "$to" "$folder" ls-files -z 2>"$ERR" | into "$to" "$folder" check-attr -z --stdin filter 2>"$ERR" | tr '\n\000' '\001\n' \
    | awk 'NR % 3 == 1 { path = $0 } NR % 3 == 0 && $0 != "unspecified" && $0 != "unset" && $0 != "set" { if (!n[$0]++) first[$0] = path } END { for (f in n) { print n[f]; print f; print first[f] } }' \
    | while { read -r count && IFS= read -r name && IFS= read -r first; }; do
    if [[ -n "${LEFT["/$name"]:-}" ]]; then
      as=NOTE; [[ -z "${MUTE["/$name"]:-}" ]] || as=WARNING
      they="As git stores them are"; [[ -z "${filters["/$name"]:-}" ]] || they="Yours of that name did, for"
      say "$as" "the filter $(shown "$name") did not run, since ${LEFT["/$name"]}. $they: $(and_more "${in_copy:+$in_copy/}$first" "$count")"
    elif [[ -n "$INCLUDES" && -z "${filters["/$name"]:-}" ]]; then
      say NOTE "the filter $(shown "$name") did not run: no program is known for it. The repository's own settings include a file, which is not read here, since a container can have written it. If the program stands there, read that first: set in your global git configuration, as filter.$(shown "$name").smudge, it runs for every repository that asks for a filter of this name. As git stores them are: $(and_more "${in_copy:+$in_copy/}$first" "$count")"
    fi
  done || failed "the filters that did not run cannot be listed: $(reason)"
}

# ── One repository ───────────────────────────────────────────────────────────

# gather, for repository(): brings the small things of the git directory to the stand-in.
# The single refs come before the packed ones, as git reads them: one that is packed
# meanwhile is in both, not in neither. What a linked worktree has for itself comes from
# its own git directory, $gd. There is a copy without info/ and hooks/, but not without any
# other of these; and git takes none for a repository that has no refs, so nobody has one without,
# but for a moment. Nor is there one with objects that lie in another repository or behind a link:
# a container can have named any repository of the host's there.
gather() {
  local SKIP=locked LIMIT=4096 p place hook
  no_jobs; job "$common" "$stand" refs refs
  git_haul && whole && { ! is_free "$stand/refs" || { because "$(shown "$common/refs") is away, or comes and goes; try again once nobody moves it"; false; }; } \
    || failed "the branches and tags cannot be read: $(reason)"
  for p in objects objects/info; do [[ ! -L "$common/$p" ]] || { a_link "$common/$p"; refuse "the objects cannot be copied: $(reason)"; }; done
  SKIP=no_rules LIMIT=1024
  no_jobs; job "$common" "$stand" config own info info; job "$common/objects/info" "$stand/objects" alternates alternates
  job "$gd" "$stand" config.worktree own.worktree; [[ "$gd" == "$common" ]] || job "$gd" "$stand/its" info info
  git_haul && spare "$common/info" "$gd/info" && whole || failed "$(shown "$common") cannot be read: $(reason)"
  if [[ -f "$stand/objects/alternates" ]] && place="$(grep -av -m 1 -e '^#' -e '^$' "$stand/objects/alternates")"; then
    refuse "$(shown "$common") borrows objects from another repository, and a container can have written that: there is no copy with borrowed objects. The first line of its list says: $(shown "$place"). If you know of it, a fresh clone borrows nothing. $ANEW Remove neither before that: what is only here can need the other one. If you do not know of it, look at that list, $(shown "$common/objects/info/alternates"), and give it another name: should git miss objects then, they were borrowed long ago, and it needs its name again"
  fi
  if [[ "$gd" != "$common" ]]; then
    { [[ ! -f "$stand/info/sparse-checkout" ]] || gone "$stand/info/sparse-checkout"; } \
      && { [[ ! -f "$stand/its/info/sparse-checkout" ]] || { way_to "$stand/info" && put "$stand/info/sparse-checkout" < "$stand/its/info/sparse-checkout"; }; } \
      || die "the temporary folder cannot be written: $(reason)"
  fi
  SKIP="" LIMIT=262144
  no_jobs; job "$common" "$stand" shallow shallow packed-refs packed-refs reftable reftable hooks hooks; job "$gd" "$stand" index index 'sharedindex.*' /
  git_haul || failed "$(shown "$common") cannot be read: $(reason)"
  for p in "${!LINKED[@]}"; do
    [[ "${LINKED[p]}" == "$common"/hooks/* ]] || continue
    hook="${LINKED[p]#"$common/hooks/"}"; unset 'LINKED[p]'
    [[ "$hook" == *.sample ]] || HOOK_LINKS+=("${in_copy:+$in_copy: }$hook")
  done
  LINKED=("${LINKED[@]}")
  spare "$common/hooks" && whole || failed "$(shown "$common") cannot be read: $(reason)"
  # This list names files, and git would follow it out of the stand-in.
  if ! is_free "$stand/reftable"; then
    p=""; while IFS= read -r p && [[ "$p" != *[!A-Za-z0-9._-]* && "$p" != .* && -f "$stand/reftable/$p" ]]; do p=""; done 2>/dev/null < "$stand/reftable/tables.list" || true
    [[ -z "$p" && -f "$stand/reftable/tables.list" ]] || refuse "$(shown "$common/reftable/tables.list") names something else than a file beside it, and a container can have written that: $(shown "$p")"
  fi
}
HOOK_LINKS=()
# What SKIP names says yes to all but a list of good names. A list of bad ones would be one of
# texts, and the disk can take another text for one of them: x for X, and on macOS also the
# long s for an s.
locked() { [[ "$1" == *.lock ]]; }                         # another git is at work on that
no_rules() { [[ "$1" == "$stand"?(/its)/info/* && "$1" != "$stand"?(/its)/info/@(exclude|attributes|sparse-checkout) ]]; }
# excludes, for repository(): brings the file that core.excludesFile names to
# $stand/excludes, and sets named to its name as it is written. It counts where it
# stands in the original's own .git/config and lies in the original. One outside does not: a
# container can have named any file of the host there, and its lines would be in the copy.
# Where the repository names any, also one that is not there or does not count, the
# user's own ignore file does not: so an empty one is there at least.
excludes() {
  local i file place="" other=""
  [[ -n "$commit" || -z "$OTHERS" ]] || { other="$OTHERS"; : > "$stand/excludes"; }
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    [[ "${OWN[i + 1]}" == core.excludesfile$'\n'* ]] || continue
    : > "$stand/excludes"
    if [[ "${OWN[i]}" == local && -z "$commit" ]]; then named="${OWN[i + 1]#*$'\n'}"; else other="${OWN[i + 1]#*$'\n'}"; fi
  done
  [[ -z "$other" || "$other" == "$named" ]] \
    || say WARNING "core.excludesFile does not count${in_copy:+ in $(shown "$in_copy")}, since it is set where a container can write (a file in the original, config.worktree, a submodule): $(shown "$other")"
  [[ -n "$named" ]] || return 0
  file="$(there config --file "$stand/own" --type=path --get core.excludesFile 2>"$ERR" && printf .)" || return 1
  file="${file%$'\n'.}"
  [[ "$file" == /* ]] || file="$ORIGINAL/$file"
  # What take() says does not matter: a link, or a file elsewhere, is one that does not count.
  physical "${file%/*}/" place || (( $? == 1 )) || { say WARNING "core.excludesFile does not count, since the disk that it names does not answer, and a container can have set it: $(shown "$named")"; return 0; }
  if [[ -n "$place" ]] && take "$file" "$stand/excludes.there" && [[ -f "$stand/excludes.there" ]]; then put "$stand/excludes" < "$stand/excludes.there"
  elif [[ -n "$place" ]] && ! is_free "$file"; then
    say WARNING "core.excludesFile does not count, since it names a link, or a file outside the original, and a container can have set it. The lines you want can stand in .git/info/exclude: $(shown "$named")"
  fi
}
# standing, for repository(): sets SET to the stand-in's settings: how its refs and names are to
# be read, and what is ignored.
standing() {
  local i
  no_settings
  setting core.repositoryformatversion 1; setting core.bare false
  # Asked of the disk: by the original's word for it git would list .GIT as any other file.
  setting core.ignorecase "$(timed 20 same_folder "$common/config" "$common/CONFIG" && printf true || printf false)"
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    [[ "${OWN[i]}" == local ]] || continue
    case "${OWN[i + 1]%%$'\n'*}" in
      core.filemode|core.symlinks|core.precomposeunicode|extensions.objectformat|extensions.refstorage) ! typed_entry "${OWN[i + 1]}" || setting "$KEY" "$VALUE" ;;
    esac
  done
  [[ ! -f "$stand/excludes" ]] || setting core.excludesfile "$stand/excludes"
}
# info, for repository(): its files. The lines of the file that core.excludesFile names go
# before those of info/exclude: of two rules the later one counts, and for git that is
# info/exclude's.
info() {
  local f
  way_to "$to/info" || return 1
  for f in attributes sparse-checkout; do [[ ! -f "$stand/info/$f" ]] || put "$to/info/$f" < "$stand/info/$f" || return 1; done
  [[ -s "$stand/excludes" || -f "$stand/info/exclude" ]] || return 0
  {
    [[ ! -s "$stand/excludes" ]] || { printf '# From %s, which core.excludesFile names in the original:\n' "$(shown "$named")" && cat "$stand/excludes" && printf '\n# From info/exclude:\n'; } || exit 1
    [[ ! -f "$stand/info/exclude" ]] || cat "$stand/info/exclude"
  } | put "$to/info/exclude"
}

# For a message that has a command for the original.
# OFF goes before what git does on this disk alone: git's own words for the command line count
# more than any file of settings, .git/config.worktree among them. Only for what changes no
# branch: a git of these days runs a hook that settings name (hook.<name>.command) with the
# folder of hooks switched off, too. What asks the remote needs the user's own programs, and
# there is no such form for it: so there is something to look at first. And with a limit for its
# memory, for a pack can be made so that git takes all there is.
#   Only what is short is here. For all else a fresh clone does the same, and no command has to be
# safe in a folder that a container could write to: see ANEW.
READ_FIRST="First, while no container runs that can write to this folder, look at .git/config and .git/config.worktree, at each file that they include and at .git/hooks, since git runs what they name, and for a .git/commondir, which sends it to another repository."
OFF="GIT_ALLOC_LIMIT=1g GIT_ALLOW_PROTOCOL=none GIT_NO_LAZY_FETCH=1 git --no-pager -c core.hooksPath=/dev/null -c core.fsmonitor=false"
ANEW="Clone it anew beside this one, and bring over what is only here: docs/container-copies.md (in your ai-containers folder) says how, under \"A damaged .git\"."
# default_branch, for repository(): sets default to the branch that origin/HEAD names,
# else to main or master, where origin has one of the two. In a submodule nothing
# depends on it, but copy-judge.sh wants there to be one.
default_branch() {
  local line name first="" all="" this
  local -a names=() likely=()
  for line in "${refs[@]}"; do
    [[ "$line" == *' refs/remotes/origin/'* ]] || continue
    name="${line#* refs/remotes/origin/}"
    [[ "$name" != "$default" ]] || return 0
    [[ "$name" == HEAD ]] || names+=("$name")
    [[ "$name" != main && "$name" != master ]] || likely+=("$name")
  done
  if [[ -n "$commit" ]]; then default="${likely[0]:-${names[0]:-}}"; return; fi
  if (( ${#likely[@]} != 1 )); then
    # A clone of one branch lacks the others, and does not know which is the default.
    for line in "${OWN[@]}"; do [[ "$line" != remote.origin.fetch$'\n'*'refs/heads/*:refs/remotes/origin/*' ]] || all=1; done
    first="${likely[0]:-${names[0]:-}}" name="$common/refs/remotes/origin/HEAD"
    this="This says that it is $(shown "$first"), without starting git, which would run what .git/config names; if it is another, put that in its place"
    # No guess where nothing speaks for one.
    (( ${#likely[@]} > 0 || ${#names[@]} == 1 )) || this="The page of the repository on your git server says which it is. This writes it down, with its name in the place of BRANCH, without starting git, which would run what .git/config names"
    if [[ -n "$all" && -n "$first" && ! -d "$stand/reftable" && ! -L "$common/refs" && ! -L "$common/refs/remotes" && ! -L "$common/refs/remotes/origin" ]]; then
      refuse "origin/HEAD is not set, so the default branch is not known; origin has $(and_more "$first" "${#names[@]}"). $this. First look, while no container runs that can write to this folder, that .git/refs and the folders in it are no links:"$'\n'"  $([[ -d "${name%/*}" ]] || printf 'mkdir -p %s && ' "$(_ac_q "${name%/*}")")rm -f $(_ac_q "$name") && printf '%s\\n' $(_ac_q "ref: refs/remotes/origin/$([[ "$this" == The* ]] && printf BRANCH || printf %s "$first")") > $(_ac_q "$name")"
    fi
    refuse "origin/HEAD is not set, so the default branch is not known$([[ -n "$all" && -n "$first" ]] || printf ', and not all branches of origin are here, or none'). $ANEW"
  fi
  default="${likely[0]}"
}

# objects, for repository(): all of them, each under the name that belongs to its content. A name
# in the original is only what somebody has written beside an object: a container can have put a
# text of its own under the name of the user's, by itself, in a pack, or as what a delta in one
# goes by. git does not compare the two when it writes a file, and says that it is unchanged.
#   So no name comes from there. Of a pack only the pack comes, as a file, and git makes its
# index anew, by reading all of it. The single objects go through a pack of their own, of which
# the same is true. What had a false name has its own then, and stands for nothing. It is what a
# clone does, and takes a minute or so for a million objects.
#   A user can have a broken object that nobody needs, as a power cut leaves one, or a broken
# pack. So these are left out, and that is said, as of a single object whose content is another
# than its name says. Whether the files need one of these, complete() finds out, and goes_back()
# whether the history does.
#   Another git may pack the original's meanwhile: it takes a single file away once a pack has
# it. So the packs come last: what is no single file any more is in one. For the same reason
# nothing is said of folders that went. Nothing of objects/info comes: somebody can have put
# the list there by which git takes objects from any repository of the host's.
objects() {
  local SKIP raw="$DEST/.git/raw.$number" place="$to/objects/pack" LASTS=1800 i p n rc
  local -a packs=() pids=() false=()
  # No more memory than a machine has to spare, whatever the settings say or a pack asks for.
  local -a modest=(-c core.bigFileThreshold=32m -c core.deltaBaseCacheLimit=32m)
  at "the objects are copied"
  SKIP=no_single; no_jobs; job "$common" "$raw" objects objects
  git_haul && whole || return 1
  empty "$place" || return 1                               # what `git init` made
  SKIP=no_pack; no_jobs; job "$common/objects" "$to/objects" pack pack; job "$common/objects" "$raw" pack beside
  git_haul 4 && whole && way_to "$to/objects/info" "$place" "$raw/none" "$raw/beside" "$raw/objects" || return 1

  packs=("$place"/*.pack)
  (( ${#packs[@]} <= 5000 )) || { because "there are more than 5000 packs, and git gc makes one of them"; return 1; }
  [[ -z "$(find "$place" -name '*.pack' -size +204800k 2>/dev/null)" ]] \
    || say NOTE "each object of $(shown "${checkout:-$gd}") gets its name anew, from its content, as in a clone. That can take minutes, once for each copy"
  for (( i = 0; i < ${#packs[@]}; i += 4 )); do
    ! late || { because "git worked out the names of the objects in ${#packs[@]} packs, and git gc makes one of these"; return 1; }
    at "git works out the names of the objects of $(shown "${checkout:-$gd}"), pack $(( i + 1 )) of ${#packs[@]}"
    pids=()
    for p in "${packs[@]:i:4}"; do named_anew "$p" "$(( ${#packs[@]} > 1 ? 1 : 4 ))" "${#pids[@]}" 256m & pids+=("$!"); done
    for p in "${!pids[@]}"; do
      wait "${pids[p]}"; rc=$?
      not_stuck
      # With four at once each has a quarter of what one can have, and a busy machine has no room for
      # their threads. So one is broken only where git says so when it is alone.
      if (( rc == 1 )); then
        grep -q ' over limit ' "$TMP/pack.$p.err" && n=4 || n=1
        named_anew "${packs[i + p]}" "$n" "$p" "$MOST_MEMORY"; rc=$?; not_stuck
      fi
      if (( rc > 1 )); then because "git, or a program that reads what it says, was ended by a signal or is not there, at the pack $(shown "${packs[i + p]##*/}")"; return 1; fi
      if (( rc == 1 )); then
        ! disk_full || { cat "$TMP/pack.$p.err" > "$ERR"; return 1; }
        if grep -q ' over limit ' "$TMP/pack.$p.err"; then TOO_BIG+=("${in_copy:+$in_copy: }${packs[i + p]##*/}")
        else BROKEN+=("$(shown "${in_copy:+$in_copy: }${packs[i + p]##*/}"): $(ERR="$TMP/pack.$p.err" reason)"); fi
        gone "${packs[i + p]%.pack}".{pack,idx,rev} || return 1
      fi
    done
  done
  gone "$place"/tmp_* || return 1
  [[ -z "$PARTIAL" ]] || for p in "$raw"/beside/*.promisor; do
    p="${p##*/}"; is_free "$place/${p%.promisor}.pack" || : | put "$place/$p" || return 1
  done

  # What a power cut leaves is empty: it is only said.
  find "$raw/objects" -mindepth 2 -type f 2>"$ERR" | awk -F/ '{ print $(NF - 1) $NF }' | keep "$TMP/names" || return 1
  find "$raw/objects" -mindepth 2 -type f -size +0 2>"$ERR" | awk -F/ '{ print $(NF - 1) $NF }' | keep "$TMP/single" || return 1
  at "git works out the names of the objects that lie by themselves"
  singles "$TMP/single" || return 1
  into "$to" "$folder" cat-file --batch-check='%(objectname)' < "$TMP/names" 2>"$ERR" | awk '$2 == "missing" && !n[$1]++ { print $1 }' | keep "$TMP/list" || return 1
  mapfile -t -n 100000 false < "$TMP/list"
  FALSE+=("${false[@]/#/"${in_copy:+$in_copy: }"}")
  gone "$raw"
}
FALSE=() BROKEN=() TOO_BIG=() HALVED=0
# named_anew <pack in the copy> <threads> <number> <memory>, for objects(): makes its index. 1, with
# what git says in pack.<number>.err, where it is broken, and 2 where a program was ended, or is not
# there, which says nothing of the pack. What the original's own index says is not asked: a container
# can have written it. Not among the other packs: git compares the objects of two that have the same
# name, and one that has an object twice, each as a delta over what the other makes, keeps it busy
# until the memory is full.
named_anew() {
  local rc=0 twice
  MOST_MEMORY="$4" GIT_OBJECT_DIRECTORY="$raw/none" into "$to" "$folder" "${modest[@]}" index-pack --threads="$2" "$1" >/dev/null 2>"$TMP/pack.$3.err" || rc=$?
  ! was_ended "$rc" || return 2
  (( rc == 0 )) || return 1
  twice="$(in_index "${1%.pack}.idx" | uniq -d | sed -n 1p)" || return 2
  [[ -z "$twice" ]] || { printf 'fatal: it has the object %s twice, as no git writes it\n' "$twice" > "$TMP/pack.$3.err"; return 1; }
}
in_index() { into "$to" "$folder" show-index --object-format="$format" < "$1" 2>/dev/null | awk '$2 ~ /^[0-9a-f]+$/ && length($2) >= 40 { print $2 }'; }
# was_ended <status>…: whether one of these is no word of git's own, but for a pipe that nobody
# reads any more.
was_ended() { local rc; for rc in "$@"; do (( rc < 126 || rc == 128 || rc == 141 )) || return 0; done; return 1; }
# singles <list>, for objects(): brings the single objects of these names into the copy, as a pack.
# git stops at one that is broken, and does not say of each kind which it was. So the list is
# halved then, until those are found.
singles() {
  local n
  local -a rcs=()
  [[ -s "$1" ]] || return 0
  GIT_OBJECT_DIRECTORY="$raw/objects" into "$to" "$folder" "${modest[@]}" pack-objects -q --stdout --window=0 --threads=1 < "$1" 2>"$TMP/pack.0.err" \
    | into "$to" "$folder" "${modest[@]}" index-pack --stdin --threads=2 >/dev/null 2>"$ERR"; rcs=("${PIPESTATUS[@]}")
  [[ "${rcs[*]}" != "0 0" ]] || return 0
  not_stuck
  ! was_ended "${rcs[@]}" || { because "git was ended by a signal, or is not there, while it read the single objects"; return 1; }
  [[ ! -s "$TMP/pack.0.err" ]] || cat "$TMP/pack.0.err" > "$ERR"
  ! disk_full && gone "$place"/tmp_* || return 1
  n="$(awk 'END { print NR }' "$1")"
  (( n > 1 )) || { BROKEN+=("$(shown "${in_copy:+$in_copy: }$(<"$1")"): $(reason)"); return 0; }
  (( ++HALVED <= 1000 )) || { because "more objects are broken than a disk breaks. $ANEW"; return 1; }
  sed "$(( n / 2 ))q" "$1" | keep "$1.a" && sed "1,$(( n / 2 ))d" "$1" | keep "$1.b" || return 1
  singles "$1.a" && singles "$1.b"
}
# What each of the two brings, of objects/. Only what has a name that git gives it: a list of
# bad ones would be one of texts, and the disk can take another for one of them.
no_single() {
  local name="${1#"$raw/objects"}" hex='[!0123456789abcdef]'
  case "$name" in
    "") return 1 ;;                                        # the folder itself
    /??) [[ "$name" == /*$hex* ]] ;;
    /??/*) name="${name/\/}"; name="${name/\/}"; [[ ( ${#name} != 40 && ${#name} != 64 ) || "$name" == *$hex* ]] ;;
  esac
}
no_pack() {  # the packs to their place, and what a partial clone has beside them to another. To git one without an index is none
  local name="${1##*/}"
  [[ "$1" != "$place" && "$1" != "$raw/beside" ]] || return 1
  [[ "$name" == [.-]* || "$name" == tmp_* || "${name%.*}" == *[!A-Za-z0-9_-]* ]] || case "$1" in "$place"/*.pack) is_free "./${name%.pack}.idx"; return ;; "$raw"/beside/*.promisor) return 1 ;; esac
}
# complete, for repository(): whether all is there that the files of the commit need which HEAD
# names. In a partial clone something can be missing that nobody needs: git says it, if not.
complete() {
  local oid path many letters uncounted=""
  at "git looks for all that the files need"
  # Some objects can be more files than any disk holds, by trees that have the same tree again
  # and again. So they are counted first, and not to the end.
  many="$(into "$to" "$folder" -c core.quotePath=false ls-tree -r --name-only HEAD 2>/dev/null | head -n "$(( MOST_FILES + 1 ))" | head -c "$(( MOST_PATHS + 1 ))" | wc -l -c)" || uncounted=1
  read -r many letters <<< "$many"
  (( ${many:-0} <= MOST_FILES && ${letters:-0} <= MOST_PATHS )) \
    || refuse "the branch has more than $MOST_FILES files, or their names are a list of more than 512 MB, as nobody has, and a container can have made that branch${in_copy:+ of $(shown "$in_copy")}"
  into "$to" "$folder" rev-list --objects --no-walk --no-object-names --missing=print HEAD 2>"$ERR" | keep "$TMP/names" \
    || failed "the objects of the branch cannot be read: $(reason). $ANEW"
  [[ -z "$PARTIAL" ]] || return 0
  oid="$(sed -n 's/^?//p' "$TMP/names")" || failed "the objects of the branch cannot be read"; oid="${oid%%$'\n'*}"
  [[ -n "$oid" ]] || { [[ -z "$uncounted" ]] || failed "the files of the branch cannot be counted"; return 0; }
  path="$(into "$to" "$folder" ls-tree -r HEAD 2>/dev/null | awk -v oid="$oid" '$3 == oid && !n++ { sub(/^[^\t]*\t/, ""); print }')"
  say_broken
  refuse "$(shown "$common") has no object that is what its name says, $oid${path:+, for the file $(shown "${in_copy:+$in_copy/}$path")}: it is missing or broken, or a container can have written another content under this name, and git would say of the file that it is unchanged. $ANEW"
}
# goes_back, for repository(): whether git can go back to the start from each branch and tag. A
# commit that is missing is no reason to have no copy: the original has no more of it. Of what files
# were once only fsck would tell, which takes many times as long.
CUT=()
goes_back() {
  local rc=0 LASTS=1800
  [[ -z "$PARTIAL" ]] || return 0
  at "git goes through the history"
  into "$to" "$folder" rev-list --all --quiet 2>"$ERR" || rc=$?
  (( rc == 0 || rc == 128 )) || failed "the history cannot be read: $(reason)"
  (( rc == 0 )) || CUT+=("${in_copy:+$(shown "$in_copy"): }$(reason)")
}
say_broken() {
  some_said WARNING "broken in the original, and not in the copy" "${BROKEN[@]}"
  some WARNING "not in the copy, since git takes more than 1 GB of memory to read it. That can be for one very large object, which a fresh clone mostly has in a form that takes less, or for more than some 10 million objects. $ANEW The pack" "${TOO_BIG[@]}"
}
MOST_FILES=5000000
MOST_PATHS=536870912
not_lfs_objects() {  # nor the keys of git-crypt
  local name="${1#"$place/"}"
  case "$name" in
    lfs|lfs/objects|git-crypt|git-crypt/keys) return 1 ;;
    lfs/objects/*) name="${name#lfs/objects/}"; [[ "$name" == *[!/0123456789abcdef]* || "$name" != @(??|??/??|??/??/????????????????????????????????????????????????????????????????) ]] ;;
    git-crypt/keys/*) [[ "${name#git-crypt/keys/}" == *[!A-Za-z0-9_-]* ]] ;;
  esac
}

# repository <git directory> <its common directory> <checkout, or nothing> <git
# directory in the copy> <folder in the copy> [<commit>]: the last three as paths in the
# copy. Without a commit it is the original itself, on its default branch. With one it is
# a submodule, which stands on that commit and on no branch, or 1 where that is not there.
# Under refs/ai-containers/known/ is what a remote has although none of its branches may: the
# original's tags (which of them it made itself cannot be told without the network, and those
# are safe there), and the commit a submodule starts from. What a container can have planted
# does not come yet: it waits in the stand-in, and R_* have what plant() is to know.
STANDS=0 SHALLOW=() INDEXES=() R_TO=() R_FOLDER=() R_CHECKOUT=() R_COMMON=()
repository() {
  local gd="$1" common="$2" checkout="$3" to="$DEST/$4" folder="$DEST${5:+/$5}" in_copy="$5" commit="${6:-}"
  local number="$STANDS" stand="$TMP/git.$STANDS" format=sha1 place default asked ref which why lacking=0 up="" named="" PARTIAL="" INCLUDES=""
  local i
  local -a refs=() broken=() OWN=() links=()
  local -A USED=()
  STANDS=$(( STANDS + 1 ))
  { way_to "$stand/objects" && printf 'ref: refs/heads/none\n' > "$stand/HEAD"; } 2>"$ERR" || die "the temporary folder cannot be written: $(reason)"
  # The refs first, then the shallow file, then the objects: whatever another git does
  # meanwhile, all that the refs name is there.
  at "the settings and branches are read"
  gather
  own_settings || failed "the settings cannot be read: $(reason)"
  [[ -n "$commit" ]] || users_settings || failed "the settings cannot be read: $(reason)"
  excludes || failed "the file core.excludesFile names cannot be read: $(reason)"
  standing; set_down | keep "$stand/config" || failed "the settings cannot be written: $(reason)"

  into "$stand" "$stand" for-each-ref --format='%(objectname) %(refname)' refs/remotes/origin refs/tags 2>"$ERR" | keep "$TMP/refs" "$SOME" || (( $? == 141 )) \
    || failed "the branches and tags cannot be read: $(reason)"
  ! longer "$TMP/refs" "$MOST" || refuse "the branches and tags are a list of more than $(( MOST / 1048576 )) MB, as nobody has one, and a container can have made that"
  mapfile -t refs < "$TMP/refs"
  # git passes over a ref it cannot read. origin/HEAD is seen to below.
  grep -v 'refs/remotes/origin/HEAD$' "$ERR" | mapfile -t -n 10000 broken || (( $? == 1 || ${#broken[@]} == 10000 )) || failed "what git has said cannot be read"
  (( ${#broken[@]} == 0 )) || say NOTE "not in the copy, since git cannot read them in the original: $(and_more "${broken[0]#warning: ignoring }" "${#broken[@]}")"
  default="$(into "$stand" "$stand" symbolic-ref -q refs/remotes/origin/HEAD 2>"$ERR")" || (( $? == 1 )) \
    || failed "git cannot say what origin/HEAD names, and so not which branch is the default: $(reason). $ANEW"
  default="${default#refs/remotes/origin/}"
  default_branch

  new_git "$to" "$folder" "$format" || failed "no repository can be made in the copy: $(reason)"
  asked="$(grep -E '^[[:space:]]*(repositoryformatversion|bare|filemode|symlinks|ignorecase|precomposeunicode) = ' "$to/config")" || failed "what git has written into its settings cannot be read"
  [[ -z "$commit" ]] || ups "$4" up
  for which in all good; do
    SET=("[core]" "$asked") SECTION=core
    [[ "$format" == sha1 ]] || setting extensions.objectformat "$format"
    if [[ -z "$commit" ]]; then kept "$which" "$default"
    else kept "$which" ""; setting core.worktree "$up$in_copy"; fi
    set_down | keep "$stand/kept.$which" || failed "the settings cannot be written: $(reason)"
  done
  info || die "info/ cannot be copied: $(reason)"

  # In one file, as git clone does it: of two branches whose names differ in their
  # letters alone, some file systems cannot hold both.
  {
    for ref in "${refs[@]}"; do
      [[ "$ref" == *' refs/remotes/origin/HEAD' ]] || printf '%s\n' "$ref"
      [[ "$ref" != *' refs/tags/'* ]] || printf '%s\n' "${ref/ refs\/tags\// refs/ai-containers/known/tags/}"
    done
    [[ -z "$commit" ]] || printf '%s refs/ai-containers/known/HEAD\n' "$commit"
  } | put "$to/packed-refs" || die "the branches and tags cannot be written: $(reason)"
  [[ ! -s "$stand/shallow" ]] || SHALLOW+=("${in_copy:-.}")
  [[ ! -f "$stand/shallow" ]] || put "$to/shallow" < "$stand/shallow" || die "the shallow file cannot be copied: $(reason)"
  objects || failed "the objects cannot be copied: $(reason)"
  if [[ -n "$commit" ]] && ! { into "$to" "$folder" cat-file -e "$commit^{commit}" 2>/dev/null || { (( $? <= 128 )) || failed "git has ended before its time: cat-file -e"; false; }; }; then
    gone "$to" || die "a submodule's git directory cannot be removed again"
    # And the folders on the way to it, where no other's is in them.
    place="${to%/*}"; while [[ "$place" != "$DEST/.git" ]] && empty "$place"; do place="${place%/*}"; done
    return 1
  fi
  # What git-lfs and git-crypt need, the second its key. Of a folder of git-lfs that went
  # nothing is said here: where a file needs what was in it, there is a NOTE below.
  no_jobs; job "$common" "$to" lfs lfs git-crypt git-crypt
  place="$to" SKIP=not_lfs_objects git_haul 8 || failed "the files of git-lfs and git-crypt cannot be copied: $(reason)"
  for i in "${!WENT[@]}"; do [[ "${WENT[i]}/" != "$common"/lfs/* ]] || unset 'WENT[i]'; done
  spare
  true_lfs
  at "the branches and tags are written"
  # for-each-ref fails where the object of one of them is not there.
  {
    if [[ -n "$commit" ]]; then into "$to" "$folder" update-ref --no-deref -m 'clone: a copy by ai-containers' HEAD "$commit"
    else
      into "$to" "$folder" symbolic-ref HEAD "refs/heads/$default" \
        && into "$to" "$folder" update-ref -m 'clone: a copy by ai-containers' "refs/heads/$default" "refs/remotes/origin/$default"
    fi && { [[ -z "$default" ]] || into "$to" "$folder" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$default"; } \
      && into "$to" "$folder" for-each-ref --format='%(objecttype)' >/dev/null && into "$to" "$folder" pack-refs --all
  } 2>"$ERR" || { why="$(reason)"; say_broken; false; } || failed "the branches and tags cannot be written: $why. An object that one of them needs can be missing in the original. $ANEW"

  if [[ -n "$commit" ]]; then ups "$in_copy" up; printf 'gitdir: %s%s\n' "$up" "$4" | put "$folder/.git" || die "the copy's folder cannot be written: $(reason)"; fi
  VETTED["/$4"]=1 VETTED["/${in_copy:+$in_copy/}.git"]="${commit:+gitdir: $up}$4"
  complete
  goes_back
  if ! files; then
    why="the files cannot be written: $(reason)"
    # git streams a file of this size, but where it has to change it.
    if grep -q ' over limit ' "$ERR"; then
      place="$(into "$to" "$folder" ls-tree -r -l HEAD 2>/dev/null | awk '$4 > 900000000 && !n++ { sub(/^[^\t]*\t/, ""); print }')"
      [[ -z "$place" ]] || why+=$'\n'"To write $(shown "${in_copy:+$in_copy/}$place") as your settings or .gitattributes have it, git has to read it whole. A line in .git/info/attributes of the original that says -text for it ends that, and the copy has it too."
    fi
    [[ -z "$PARTIAL" ]] || why+=$'\n'"The original is a partial clone, and what only the remote has is not fetched. $READ_FIRST Then this gets it, in $(shown "${checkout:-$gd}"):"$'\n'"  GIT_ALLOC_LIMIT=1g git --no-pager -c core.hooksPath=/dev/null -c core.fsmonitor=false -c maintenance.auto=false -c gc.auto=0 diff --stat --ignore-submodules --no-ext-diff --no-textconv HEAD $(_ac_q "${commit:-origin/$default}")"
    failed "$why"
  fi
  (( lacking == 0 )) || say NOTE "$lacking LFS files are pointers in the copy, since the original does not have their content; in a container git lfs pull gets it"
  is_free "$to/lfs" || { gone "$to"/lfs/{logs,tmp,cache} || die "what git-lfs left cannot be removed"; empty "$to/lfs"; }
  INDEXES+=("$to/index")
  # The submodules that are checked out here: none in a submodule.
  into "$to" "$folder" ls-files -s -z 2>"$ERR" | tr '\n\000' '\001\n' | keep "$stand/files" "$(( MOST_PATHS + 1 ))" || (( $? == 141 )) || failed "the copy's files cannot be listed: $(reason)"
  # awk keeps each of these names, for a few times that of memory; all are files on this disk.
  ! longer "$stand/files" "$MOST_PATHS" || refuse "the names of the branch's files are a list of more than 512 MB, as nobody has one, and a container can have made that branch"
  sed -n $'s/^160000 [^\t]*\t//p' "$stand/files" | mapfile -t -n 2001 links || (( ${#links[@]} > 2000 )) || failed "the submodules cannot be listed"
  (( ${#links[@]} <= 2000 )) || refuse "the branch has more than 2000 submodules, as nobody has, and a container can have made that branch"
  links=("${links[@]//$'\001'/$'\n'}")
  at "the branch's folders are looked through"
  timed 3600 repositories_in "$stand/files" | while IFS= read -r i; do TRACKED+=("${in_copy:+$in_copy/}$i"); done || failed "the branch's folders cannot be listed"
  [[ -z "$IGNORED" || -z "$checkout" ]] || wanted
  R_TO[number]="$to" R_FOLDER[number]="$folder" R_CHECKOUT[number]="$checkout" R_COMMON[number]="$common"
  if [[ -z "$commit" ]]; then submodules
  elif (( ${#USED[@]} > 0 )); then for i in "${links[@]}"; do NESTED+=("$in_copy/$i") NESTED_IN="${NESTED_IN:-$in_copy}"; done; fi
}
# true_lfs, for repository(): the files of git-lfs have names that say what is in them as well:
# their SHA-256. Only what was read to its end and has the right one stays. A file of holes can
# say that it is as long as anybody likes, so there is an end to it: 10 minutes of work for each
# process, an hour for all. Those of a GB and more come after the others, each by itself, the
# largest last, so that none of these keeps a true one from being read.
true_lfs() {
  local name i
  local -a list=() large=() sorted=() sum=(sha256sum)
  is_free "$to/lfs/objects" && return
  command -v sha256sum >/dev/null 2>&1 || sum=(shasum -a 256)
  find "$to/lfs/objects" -type f ! -size +1073741823c -print0 2>"$ERR" | keep "$TMP/list" || failed "the files of git-lfs cannot be listed: $(reason)"
  find "$to/lfs/objects" -type f -size +1073741823c -print0 2>"$ERR" | mapfile -t -d '' large || failed "the files of git-lfs cannot be listed: $(reason)"
  [[ -s "$TMP/list" || ${#large[@]} -gt 0 ]] || return 0
  [[ "$("${sum[@]}" < /dev/null 2>"$ERR")" == e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855* ]] \
    || failed "the files of git-lfs cannot be compared with their names: $(reason)"
  at "the files of git-lfs are compared with their names"
  summed 20 < "$TMP/list"
  if (( ${#large[@]} > 0 )); then
    "${STAT[@]}" "${large[@]}" 2>"$ERR" | awk '{ print $3, NR - 1 }' | sort -n | while read -r name i; do sorted+=("${large[i]}"); done
    (( $? == 0 && ${#sorted[@]} == ${#large[@]} )) || failed "the files of git-lfs cannot be listed: $(reason)"
    printf '%s\0' "${sorted[@]}" | keep "$TMP/large" && cat "$TMP/large" >> "$TMP/list" || failed "the files of git-lfs cannot be listed: $(reason)"
    summed 1 < "$TMP/large"
  fi
  ! disk_full || failed "there is no room for the sums of git-lfs's files"
  # Each name of the list, by its last part alone, that is not beside its own sum.
  { cat /dev/null "$TMP"/sums.* && printf '\n' && tr '\n\000' '\001\n' < "$TMP/list"; } 2>/dev/null | awk '
    $0 == "" { names = 1; next }
    { name = $0; sub(/.*\//, "", name) }
    !names { sub(/^\\/, ""); if ($1 == name) good[name] = 1; next }
    !(name in good) { print name }' | keep "$TMP/wrong" || failed "the files of git-lfs cannot be compared with their names"
  gone "$TMP"/sums.*
  mapfile -t list < "$TMP/wrong"
  (( ${#list[@]} > 0 )) || return 0
  for name in "${!list[@]}"; do list[name]="$to/lfs/objects/${list[name]:0:2}/${list[name]:2:2}/${list[name]}"; done
  gone "${list[@]}" || die "what a container put among the files of git-lfs cannot be removed"
  some WARNING "files of git-lfs are not in the copy, since they are not what their names say, or take too long to read, and a container can have written them; in a container git lfs pull gets the true ones" "${list[@]#"$to/"}"
}
summed() {  # <how many for each process>: the sums of the list that comes in
  { timed 3600 sums "$1"; } 2>/dev/null | while :; do
    IFS= read -r -t 5 name; (( $? > 128 )) || break
    still
  done
}
sums() {  # each process its own file: the lines of several in one would mix
  ulimit -t 600
  SUMS="$TMP/sums" exec xargs -0 -n "$1" -P 8 sh -c '"$@" >> "$SUMS.$$"; exit 0' sh "${sum[@]}" >/dev/null
}
# repositories_in <list>, for repository(): the folders among git's own files that git_takes()
# would name, by the names in the list alone, however they are spelled.
TRACKED=()
repositories_in() {
  awk '{
    sub(/^[^\t]*\t/, ""); p = tolower($0)
    if (p !~ /(^|\/)(head|commondir|objects|refs)(\/|$)/) next
    for (at = 1; (n = index(substr(p, at), "/")); at += n) note(substr(p, 1, at + n - 2), 0)
    note(p, 1)
  }
  function note(q, file,   d, b) {
    if (!match(q, /\/[^\/]*$/)) return
    d = substr(q, 1, RSTART - 1); b = substr(q, RSTART + 1)
    if (file && b == "head") head[d] = substr($0, 1, length(d)); else if (file && b == "commondir") common[d] = 1; else if (b == "objects") objects[d] = 1; else if (b == "refs") refs[d] = 1
  }
  END { for (d in head) if (d in common || (d in objects && d in refs)) print head[d] }' "$1" | sort
}
# submodules, for repository(): makes each one that the commit checked out names, that
# the original uses and whose commit it has, and none of those in them. git is asked for the
# names, not the file in the checkout, which could be a link. The branch chooses a name, which
# is a place in .git/modules: so only a plain one counts, that no other leads through. And its
# git directory counts where git keeps it, not where a file in the checkout says.
NESTED=() NESTED_IN="" ODD_NAMES=() ELSEWHERE=() NOT_HERE=()
submodules() {
  local entry name path at place work there_is all="" n=0 of=0
  local -a list=() found=() places=()
  at="$(into "$to" "$folder" cat-file -s HEAD:.gitmodules 2>/dev/null)" || { (( $? <= 128 )) || failed "git has ended before its time: cat-file -s"; no_modules; return 0; }
  (( at <= 1048576 )) || refuse "the branch's .gitmodules is larger than 1 MB, as nobody has one, and a container can have made that branch"
  records list into "$to" "$folder" config --blob HEAD:.gitmodules --no-includes -z --get-regexp '^submodule\..*\.path$' || { no_modules; return 0; }
  at "the submodules are looked for"
  for entry in "${list[@]}"; do in_time; name="${entry%%$'\n'*}"; name="${name#submodule.}"; name="${name%.path}"; all+="/$name"$'\n'; [[ -z "${USED["/$name"]:-}" ]] || of=$(( of + 1 )); done
  for entry in "${list[@]}"; do
    in_time
    name="${entry%%$'\n'*}" path="${entry#*$'\n'}"; name="${name#submodule.}"; name="${name%.path}"
    [[ -n "${USED["/$name"]:-}" ]] || continue
    n=$(( n + 1 )); PART="submodule $n of $of, $(shown "$path"): "; at "it is looked for"
    records found into "$to" "$folder" ls-files -s -z -- ":(top,literal)$path" || failed "the submodules cannot be listed: $(reason)"
    [[ "${found[0]:-}" == "160000 "*" 0"$'\t'"$path" ]] || continue
    at="${found[0]#* }"; at="${at%% *}"
    # Its folder is there, unless it is left out of a sparse checkout, or the disk has taken the
    # name of a link for that of a folder on the way.
    by_folders "$folder" "$path" || { (( $? == 1 )) || left_out "a link is in the way of this submodule, by a name that the copy's disk takes for its folder's" "${in_copy:+$in_copy/}$path"; continue; }
    [[ -z "$(ls -A "$folder/$path")" ]] || continue
    # With room for the longest that git puts there.
    if ! plain "$name" || (( ${#DEST} + ${#SIDE} + ${#name} + 170 > LONGEST )) || [[ "$name" =~ [^/]{200} ]] || leads_on "$name" || ! is_free "$to/modules/$name"; then ODD_NAMES+=("$path"); continue; fi
    work="" there_is=""
    by_folders "$checkout" "$path"
    case $? in
      0) is_free "$checkout/$path/.git" || work="$checkout/$path" ;;
      2) left_out "a link is on the way to it" "$checkout/$path" ;;
    esac
    places=("$gd"); [[ "$gd" == "$common" ]] || places+=("$common")
    for place in "${places[@]}"; do
      no_link "$place" "modules/$name" || continue 2
      place+="/modules/$name"
      # One with a commondir is a linked worktree of another.
      [[ -d "$place" ]] && is_free "$place/commondir" || continue
      there_is=1
      if repository "$place" "$place" "$work" ".git/modules/$name" "$path" "$at"; then continue 2; fi
    done
    PART=""
    if [[ -z "$there_is" && -n "$work" ]]; then ELSEWHERE+=("$path"); else NOT_HERE+=("$path"); fi
  done
}
no_modules() { (( ${#USED[@]} == 0 )) || some WARNING "submodules are not in the copy, since the branch's .gitmodules is not there, cannot be read or names none. They are" "${links[@]}"; }
leads_on() {  # <name>, for submodules(): whether another's is on its way, for a disk that takes x for X too
  local other
  while IFS= read -r other; do [[ "/${1,,}" != "${other,,}"/* ]] || return 0; done <<< "${all%$'\n'}"
  return 1
}
no_link() {  # <folder> <path in it>: 1 where a link is on that way, which goes into GIT_LINKS then
  local way="$1" rest="$2/"
  while [[ -n "$rest" ]]; do
    way+="/${rest%%/*}" rest="${rest#*/}"
    [[ ! -L "$way" ]] || { GIT_LINKS+=("$way"); return 1; }
  done
}

# ── Files git ignores ────────────────────────────────────────────────────────

# wanted, for repository(): chooses the ignored files that come along, while nothing is in the
# copy but what git wrote, and writes them to $stand/wanted, a whole folder with a / at its end.
# What the branch does not ignore stays out, for it would be work there, and what has something
# of the branch's own in its place or on its way.
#   git gets a copy of the original's index in the stand-in, also since it gives the shared
# part of one that is split a new date each time it reads it. For one that has whole folders
# in it, a sparse one, it gets the copy's objects as well, and never the original's: it would
# give the files of those folders' objects a new date. Where the tree of such a folder is not
# there, as in a partial clone, git says so and goes on as if it had no tracked files: one that
# matches a rule would count as ignored, and come with the user's changes. So no ignored file is
# taken then, and that is said.
wanted() {
  local i p way rest inner="" full="" slow rc=0 had="$HAS_IGNORED"
  local -a list=() asked=() filled=() left=()
  local -A yes=() taken=() hiding=() source=()
  ( enter "$checkout" && here_in "$HERE" ) || { left_out "it leads out of the original" "$checkout"; return; }
  from_held "$checkout" way
  HAS_IGNORED=1
  at "git lists the files that it ignores in $(shown "$checkout")"
  { timed 10 listing && printf 'END\0'; } 2>"$ERR" | keep "$TMP/list" "$SOME" || rc=$?
  if (( rc == 124 )); then
    # What it opens there: the lists of patterns, and of each repository in there what tells one.
    slow=""
    timed 60 odd_lists | while IFS= read -r -d '' p; do
      if [[ ! -L "$p" ]] || timed 5 leads_to_none "$p" || (( $? == 124 )); then slow="${p#"$way/./"}"; break; fi
    done
    [[ -z "$slow" ]] || refuse "git cannot list the ignored files, since it waits for a pipe or the like, or reads a file without an end, and a container can have made it: $(shown "$checkout/$slow")"
    rc=0; { timed 300 listing && printf 'END\0'; } 2>"$ERR" | keep "$TMP/list" "$SOME" || rc=$?
    (( rc != 124 )) || refuse "git has not listed the ignored files in five minutes. Without them there is a copy ($NO_IGNORED): $(shown "$checkout")"
  fi
  # A folder in which all is ignored is one entry. So the list is short, but where somebody makes
  # it long: each name by itself, in a folder that is not ignored.
  if longer "$TMP/list" "$MOST" || { (( rc == 0 )) && all_of list "$TMP/list" "the ignored files" && (( ${#list[@]} > 100000 )); }; then
    # Where most of them are, for a user who has so many himself.
    longer "$TMP/list" "$MOST" && slow="at least " || slow=""      # the list was cut then
    p="$(tr '\n\000' '\001\n' < "$TMP/list" | awk '{ sub(/\/$/, ""); if (!sub(/\/[^\/]*$/, "")) $0 = "."; if (++n[$0] > most) { most = n[$0]; at = $0 } } END { print most, at }')"
    refuse "there are more than 100000 ignored files beside others, or their names take more than $(( MOST / 1048576 )) MB, and a container can have made them. Most, $slow${p%% *}, are in $(shown "$checkout/${p#* }"). If they are yours, a line in .gitignore on the default branch that ignores the whole folder ends it, for that counts as one. Without them there is a copy ($NO_IGNORED)"
  fi
  (( rc == 0 )) || failed "the ignored files cannot be listed: $(reason)"
  grep -qxE 'error: Could not read [0-9a-f]{40}([0-9a-f]{24})?' "$ERR"; rc=$?
  (( rc <= 1 )) || failed "what git has said cannot be read"
  if (( rc == 0 )); then
    say WARNING "ignored files are not in the copy, since git cannot tell them from tracked ones here: what is tracked in a folder that the sparse checkout leaves out was never fetched: $(shown "$checkout")"
    HAS_IGNORED="$had"
    return
  fi
  (( ${#list[@]} > 0 )) || HAS_IGNORED="$had"
  for p in "${links[@]}"; do taken["/$p"]=1; done          # no place for anything else
  # The way to each goes by folders as far as there is any. git is not asked of the others: it
  # stops at a link, and at a submodule.
  at "the ignored files are compared with the branch's"
  for p in "${list[@]}"; do
    in_time
    [[ -n "$in_copy" || "$p/" != .ai-containers/* ]] || continue
    way="" rest="${p%/}/"
    while [[ -n "$rest" ]]; do
      way+="/${rest%%/*}" rest="${rest#*/}"
      if [[ -n "${taken["$way"]:-}" ]]; then fill "$p"; continue 2; fi
      if is_free "$folder$way"; then break; fi
      [[ -d "$folder$way" && ! -L "$folder$way" ]] || { fill "$p"; continue 2; }
    done
    asked+=("$p")
  done
  # What is not there can be left out by the sparse checkout.
  if [[ -f "$to/info/sparse-checkout" && ${#asked[@]} -gt 0 ]]; then
    printf '%s\n' "${asked[@]//$'\n'/$'\001'}" | keep "$TMP/asked" \
      && into "$to" "$folder" ls-files -z 2>"$ERR" | tr '\n\000' '\001\n' | branch_has "$TMP/asked" | sort -n | keep "$TMP/list" || failed "the copy's files cannot be listed: $(reason)"
    while IFS= read -r i; do fill "${asked[i]}"; unset 'asked[i]'; done < "$TMP/list"
    asked=("${asked[@]}")
  fi
  if (( ${#asked[@]} > 0 )); then
    # With a ./ before it, for a name that begins with a : is a pattern to git.
    printf './%s\0' "${asked[@]}" | into "$to" "$folder" check-ignore --no-index -z --stdin 2>"$ERR" | keep "$TMP/list" || (( $? == 1 )) \
      || failed "the ignored files cannot be compared with the copy's rules: $(reason)"
    while IFS= read -r -d '' p; do yes["/${p#./}"]=1; done < "$TMP/list"
    hidden
  fi
  # Of a folder in which all is ignored git names that, and then what is in it. The whole of
  # it comes where the branch ignores the folder itself, else what it does ignore in there.
  list=()
  for i in "${!asked[@]}"; do
    in_time
    p="${asked[i]}"
    [[ -z "$inner" || "$p" != "$inner"* ]] || continue
    if [[ -n "${yes["/$p"]:-}" ]] && is_free "$folder/${p%/}"; then
      list+=("$p")
      [[ "$p" != */ ]] || inner="$p"
    elif [[ "$p" != */ || "${asked[i + 1]:-}" != "$p"* ]]; then
      if [[ -n "${yes["/$p"]:-}" ]]; then fill "$p"; else left+=("$p"); fi
    fi
  done
  { printf '%s\0' "${list[@]}" END; } | keep "$stand/wanted" || failed "the ignored files cannot be written down: $(reason)"
  (( ${#filled[@]} == 0 )) || some NOTE "not in the copy, since its branch has something of its own there" "${in_copy:+$in_copy/}${filled[0]}" "${filled[@]:1}"
  (( ${#left[@]} == 0 )) || some NOTE "not in the copy, since its branch does not ignore them" "${in_copy:+$in_copy/}${left[0]}" "${left[@]:1}"
}
# hidden, for wanted(): a folder can hide itself, by a .gitignore of its own that names itself
# too, as uv, husky and pytest make one. The branch does not ignore such a folder, but the copy
# will, with that file in it. So what is ignored by a list that comes along comes as well, where
# the branch has nothing in the folder of that list.
hidden() {
  local p i way last="" rc=0
  local -a list=()
  from_held "$checkout" way
  for p in "${asked[@]}"; do [[ "$p" != */.gitignore ]] || ! is_free "$folder/${p%/*}" || hiding["/${p%/.gitignore}"]=1; done
  (( ${#hiding[@]} > 0 )) || return 0
  printf './%s\0' "${asked[@]}" | keep "$TMP/asked" || failed "the ignored files cannot be written down: $(reason)"
  # By 1 git says that there is none.
  { timed 60 sources < "$TMP/asked" || rc=$?; (( rc > 1 )) || { rc=0; printf 'END\0'; }; ( exit "$rc" ); } 2>"$ERR" | keep "$TMP/list" "$SOME" || rc=$?
  (( rc != 124 )) || refuse "git has not said within a minute why it ignores files. A .gitignore can be a pipe by now: $(shown "$checkout")$(without)"
  (( rc == 0 || rc == 141 )) || failed "the ignored files cannot be compared with their own rules: $(reason)"
  # Four words for each: the list, a line in it, the rule there, and the file.
  all_of list "$TMP/list" "the reasons why files are ignored"
  for (( i = 0; i + 3 < ${#list[@]}; i += 4 )); do
    in_time
    p="${list[i]%/.gitignore}" list[i + 3]="${list[i + 3]#./}"
    [[ "${list[i]}" != "$p" && "${list[i + 2]}" != '!'* && "${list[i + 3]}" == "$p"/* && -n "${hiding["/$p"]:-}" ]] || continue
    source["/${list[i + 3]}"]="${list[i]}"
  done
  for p in "${!source[@]}"; do in_time; ! comes "${source["$p"]}" || yes["$p"]=1; done
  # No clone has these, so that is said, of the outermost.
  printf '%s\0' "${!hiding[@]}" | sort -z | while IFS= read -r -d '' p; do
    [[ -z "$last" || "$p/" != "$last"/* ]] || continue
    no_gits "$p" || ! comes "${p#/}/.gitignore" || { last="$p"; HIDES+=("${in_copy:+$in_copy/}${p#/}"); }
  done || failed "the folders that hide themselves cannot be listed"
}
HIDES=()
comes() {  # <list>, for hidden(): whether it comes along: by the branch's rules, its own, or those of one that comes
  local rules="$1" by
  while [[ -z "${yes["/$rules"]:-}" ]]; do
    by="${source["/$rules"]:-}"
    [[ -n "$by" ]] || return 1
    [[ "$by" != "$rules" ]] || return 0
    rules="$by"                                            # in a folder further up
  done
}
leads_to_none() { [[ -e "$1" && ! -f "$1" ]]; }             # <link>, for wanted(): whether that is no file
# fill <path>, for wanted(): one whose place is taken, but for what is in a folder like that.
fill() {
  [[ -z "$full" || "$1" != "$full"* ]] || return 0
  filled+=("$1"); [[ "$1" != */ ]] || full="$1"
}
# git goes there by itself. Should another folder take the place of a submodule's at this moment,
# it lists the names of that, and haul() finds none of them.
listing() {
  export GIT_OBJECT_DIRECTORY="$to/objects"
  as_git "$stand" "$way" ls-files -o -i --exclude-standard --directory -z
}
odd_lists() { exec find "$way/." \( -iname .gitignore -o -iname .git -o -ipath '*/.git/HEAD' -o -ipath '*/.git/commondir' -o -ipath '*/.git/config' \) ! -type d \( ! -type f -o -size +2048 \) -print0 2>/dev/null; }
sources() { as_git "$stand" "$way" check-ignore -v --no-index -z --stdin; }
# branch_has <file>, for wanted(): reads the branch's paths, and prints the number (from 0) of
# each line of the file that is one of them, a folder on the way to one, or behind one.
branch_has() {
  local fold=""
  [[ ! "$folder/.git" -ef "$folder/.GIT" ]] || fold=1
  FOLD="$fold" awk '
    function found(list,   n, i, each) { n = split(list, each, " "); for (i = 1; i <= n; i++) if (!said[each[i]]++) print each[i] }
    { p = ENVIRON["FOLD"] ? tolower($0) : $0 }
    NR == FNR { sub(/\/$/, "", p); at[p] = at[p] " " (FNR - 1); while (match(p, /\/[^\/]*$/)) { p = substr(p, 1, RSTART - 1); behind[p] = behind[p] " " (FNR - 1) }; next }
    { if (p in behind) found(behind[p]); for (;;) { if (p in at) found(at[p]); if (!match(p, /\/[^\/]*$/)) break; p = substr(p, 1, RSTART - 1) } }' "$1" -
}
# plant <number of a repository>: brings the ignored files that wanted() has chosen, by the
# folders that they lie in. No git runs in the copy any more.
plant() {
  local folder="${R_FOLDER[$1]}" checkout="${R_CHECKOUT[$1]}" common="${R_COMMON[$1]}" stand="$TMP/git.$1"
  local i p name way top gone_now=0 one_leaves="" no_answer="" HOLES=1
  local -a went=() list=() names=() texts=() places=() crowded=() sunk=() far_off=() WHOLE=() WITHIN=("$HERE")
  local -A members=() is_one=()
  [[ -f "$stand/wanted" ]] || return 0
  all_of list "$stand/wanted" "the ignored files"
  (( ${#list[@]} > 0 )) || return 0
  at "the ignored files are copied"
  for i in "${!list[@]}"; do
    p="${list[i]%/}"; p="${p%"${p##*/}"}"; p="${p%/}"
    [[ -n "${members["/$p"]:-}" ]] || places+=("$p")
    members["/$p"]+=" $i"
  done
  own_places
  no_jobs
  for p in "${places[@]}"; do
    names=()
    for i in ${members["/$p"]}; do
      [[ "${list[i]}" != */ ]] || FOLDERS[${#NAMES[@]} + ${#names[@]} / 2]=1
      name="${list[i]%/}"; name="${name##*/}"; names+=("$name" "$name")
    done
    job "$checkout${p:+/$p}" "$folder${p:+/$p}" "${names[@]}"
  done
  haul || failed "the ignored files cannot be copied: $(reason)"
  # No repository came, by the names in the original. The copy's disk can read them otherwise,
  # and some of the files can make one with those that the branch has beside them.
  at "the ignored files that came are looked through"
  for p in "${WHOLE[@]}"; do
    in_time
    ! is_free "$p/.git" || git_takes "$p" || continue
    gone "$p" || die "a repository cannot be removed again"; REPOS+=("$p")
  done
  # So each folder on the way to them is asked, and what came does not stay below one.
  for p in "${places[@]}"; do
    way="$p" top=""
    while [[ -n "$way" ]]; do
      in_time
      if [[ -z "${is_one["/$way"]:-}" ]]; then
        is_free "$folder/$way/.git" || { gone "$folder/$way/.git" || die "a repository cannot be removed again"; MADE_ONE+=("${folder#"$DEST"}/$way/.git"); }
        if git_takes "$folder/$way"; then is_one["/$way"]=yes; else is_one["/$way"]=no; fi
      fi
      [[ "${is_one["/$way"]}" == no ]] || top="$way"
      [[ "$way" == */* ]] || break
      way="${way%/*}"
    done
    [[ -n "$top" ]] || continue
    names=(); for i in ${members["/$p"]}; do is_free "$folder/${list[i]%/}" || names+=("$folder/${list[i]%/}"); done
    gone "${names[@]}" || die "a repository cannot be removed again"
    way="$p"; while empty "$folder/$way" && [[ "$way" != "$top" ]]; do way="${way%/*}"; done
    for name in "${names[@]}"; do went+=("$folder/$top" "$name"); done
  done
  # Of a folder in which the branch has something only these are missing.
  for (( i = 0; i < ${#went[@]}; i += 2 )); do
    if ! is_free "${went[i]}"; then MADE_ONE+=("${went[i + 1]#"$DEST"}")
    elif [[ -z "${is_one["${went[i]}"]:-}" ]]; then REPOS+=("${went[i]}"); is_one["${went[i]}"]=1; fi
  done
  [[ -z "$unread" ]] || say WARNING "ignored files that could not be read, or whose path is too long in the copy, are not there; the first: ${unread:0:2000}$( (( UNREAD < 2 )) || printf ' and %s more' "$(( UNREAD - 1 ))")"
  ANOTHERS+=("${ANOTHER[@]#"$DEST/"}")
  some WARNING "not in the copy, since it is another disk that is mounted there" "${MOUNTED[@]}"
  ODD=() SAME+=("${crowded[@]}") DEEP+=("${sunk[@]}") FAR+=("${far_off[@]}")                           # of pipes and devices in there nothing is said
  spare
  if (( ${#REPOS[@]} > 0 )); then
    printf '%s\0' "${REPOS[@]#"$DEST/"}" | sort -z | mapfile -t -d '' names || failed "the repositories among the ignored files cannot be listed"
    some NOTE "not in the copy, since they are repositories of their own" "${names[@]}"
  fi
  # A link into the original would lead whoever edits the copy on the host there. All are read
  # by one readlink, a line for each, or where a name in one has a second line, by one each.
  { for (( i = 0; i < ${#list[@]}; i += 200 )); do
    names=(); for p in "${list[@]:i:200}"; do p="$folder/${p%/}"; is_free "$p" || names+=("$p"); done
    (( ${#names[@]} == 0 )) || find "${names[@]}" -type l -print0 || exit 1
  done | sort -z && printf 'END\0'; } 2>"$ERR" | keep "$TMP/links" || failed "the links among the ignored files cannot be listed: $(reason)"
  at "the links among the ignored files are followed"
  follow_links far
  # The text of the others is true as long as no link on their way leaves the copy. Mostly there is
  # none, and there can be very many of these.
  grep -q '^120000 ' "$stand/files"; i=$?
  [[ -z "$one_leaves" && "$i" == 1 ]] || follow_links near
}
# follow_links <far|near>, for plant(): goes through $TMP/links, 200 at a time, for a project can have
# hundreds of thousands. far: those of which their text does not tell that they stay in the copy;
# sets one_leaves where one of these leads elsewhere, but not back. near: all that are left.
follow_links() {
  local fd whole="" p text
  local -a names=() texts=() some=()
  one_leaves="${one_leaves:-}"
  exec {fd}<"$TMP/links"
  while mapfile -t -d '' -n 200 -u "$fd" names && (( ${#names[@]} > 0 )); do
    [[ "${names[-1]}" != END ]] || { whole=1; unset 'names[-1]'; }
    [[ "$1" == far ]] || { some=("${names[@]}"); names=(); for p in "${some[@]}"; do is_free "$p" || names+=("$p"); done; }
    (( ${#names[@]} > 0 )) || continue
    # All at once, but where a text has an end of line in it: then one by one, or it would be read as
    # another. That find costs some 5 s in 100,000 links.
    [[ -z "$(LC_ALL=C find "${names[@]}" -prune -lname $'*\n*' -print 2>/dev/null || printf failed)" ]] \
      && readlink "${names[@]}" | mapfile -t texts && (( ${#texts[@]} == ${#names[@]} )) \
      || { texts=(); for p in "${names[@]}"; do text="$(readlink -n "$p" && printf .)" || failed "a link among the ignored files cannot be read: $(shown "$p")"; texts+=("${text%.}"); done; }
    some=()
    for p in "${!names[@]}"; do
      in_time
      [[ "$1" == far ]] && stays "${names[p]}" "${texts[p]}" || some+=("${names[p]}" "${texts[p]}")
    done
    (( ${#some[@]} > 0 )) || continue
    follow some
    (( gone_now * 2 == ${#some[@]} )) || one_leaves=1
  done
  exec {fd}<&-
  [[ -n "$whole" ]] || failed "the links among the ignored files are a list without its end"
}
# follow <array of links in the copy, each with its text>, for follow_links(): takes those away that
# leads_back(), and those of which that cannot be told. Where a link leads only the disk knows,
# and one can name a disk that does not answer. Then nobody can say it of that one, and the rest
# is not worth another wait.
follow() {
  local -n _fo_all="$1"
  local i p
  local -a names=() texts=()
  gone_now=0
  for (( i = 0; i < ${#_fo_all[@]}; i += 400 )); do
    names=("${_fo_all[@]:i:400}")
    [[ -z "$no_answer" ]] || { for (( p = i; p < ${#_fo_all[@]}; p += 2 )); do gone "${_fo_all[p]}" || die "a link cannot be removed"; NO_ANSWER+=("${_fo_all[p]#"$DEST/"}"); gone_now=$(( gone_now + 1 )); done; break; }
    timed 60 lead_back "${names[@]}" | mapfile -t texts || (( $? == 124 )) || failed "the links among the ignored files cannot be followed"
    for p in "${!texts[@]}"; do
      [[ "${texts[p]}" != 1 ]] || continue
      gone "${names[2 * p]}" || die "a link into the original cannot be removed"
      if [[ "${texts[p]}" == 0 ]]; then INTO+=("${names[2 * p]#"$DEST/"}"); else UNTOLD+=("${names[2 * p]#"$DEST/"}"); fi
      gone_now=$(( gone_now + 1 ))
    done
    (( 2 * ${#texts[@]} < ${#names[@]} )) || continue
    no_answer=1
    for (( p = i + 2 * ${#texts[@]}; p < ${#_fo_all[@]}; p += 2 )); do gone "${_fo_all[p]}" || die "a link cannot be removed"; NO_ANSWER+=("${_fo_all[p]#"$DEST/"}"); gone_now=$(( gone_now + 1 )); done
    break
  done
}
# stays <link in the copy> <its text>, for plant(): whether the steps tell that it leads to
# something in the copy, as most do. A step up after a name tells nothing: that can be a link.
stays() {
  local rest="${1#"$DEST/"}" depth named=""
  [[ "$2" != /* ]] || return 1
  [[ "$2/" == */../* || "$2/" == ../* ]] || return 0
  depth="${rest//[!\/]/}" depth="${#depth}" rest="$2/"
  while [[ -n "$rest" ]]; do
    case "${rest%%/*}" in ..) [[ -z "$named" ]] && (( --depth >= 0 )) || return 1 ;; ''|.) ;; *) named=1 ;; esac
    rest="${rest#*/}"
  done
}
# lead_back [<link in the copy> <its text>]…, by timed(): a line for each, with what leads_back()
# says of it.
lead_back() {
  local path rc
  while (( $# > 0 )); do
    path="$2"; [[ "$path" == /* ]] || path="${1%/*}/$path"
    rc=0; leads_back "$path" || rc=$?; printf '%s\n' "$rc"
    shift 2
  done
}
INTO=() UNTOLD=() NO_ANSWER=() ANOTHERS=()
# own_places, for plant(): makes the folders of places in the copy, and takes those out, to
# crowded, that are not theirs alone there: that lead into a .git, or are one with another. See
# haul(): in one that two jobs share, a file could meet a link. And to sunk those that lie
# deeper than DEEPEST, to far_off those whose path is longer than LONGEST.
own_places() {
  local i p way rest
  local -a some=() mine=() ids=()
  local -A seen=()
  for p in "${places[@]}"; do
    in_time
    way="$folder" rest="${p:+$p/}" i="$folder/${p//[!\/]/}"; i="${i//[!\/]/}"
    (( ${#i} < DEEPEST )) || { sunk+=("$checkout/$p"); continue; }
    (( ${#folder} + ${#p} + 1 < LONGEST )) || { far_off+=("$checkout/$p"); continue; }
    while [[ -n "$rest" ]]; do
      way+="/${rest%%/*}" rest="${rest#*/}"
      if [[ "$way" -ef "$folder/.git" || "$way" -ef "$DEST/.ai-containers" ]] || ! is_free "$way/.git"; then crowded+=("$checkout/$p"); continue 2; fi
    done
    mine+=("$p")
  done
  places=()
  for (( i = 0; i < ${#mine[@]}; i += 200 )); do
    some=(); for p in "${mine[@]:i:200}"; do some+=("$folder${p:+/$p}"); done
    way_to "${some[@]}" && "${STAT[@]}" "${some[@]}" 2>"$ERR" | mapfile -t -O "$i" ids && (( ${#ids[@]} == i + ${#some[@]} )) \
      || failed "the folders of the ignored files cannot be made: $(reason)"
  done
  for i in "${!mine[@]}"; do
    if [[ -n "${seen["${ids[i]%% *}"]:-}" ]]; then crowded+=("$checkout/${mine[i]}"); else seen["${ids[i]%% *}"]=1 places+=("${mine[i]}"); fi
  done
}

# ── The last look ────────────────────────────────────────────────────────────
#
# Three times a git directory had got into a copy by a road that nobody had thought of: by a
# name that the disk takes for .git, or by a file that made one of a folder of the branch's. So
# when all has come this looks at the copy as it lies on the disk, and knows nothing of roads.
#   - What the disk, or git on any system, takes for .git has to be one of VETTED.
#   - A folder that git takes for a git directory has to be one of those, or have nothing in it
#     but what the branch has.
#   - A folder of another version control has to be the branch's.
#   - In .git there is nothing but what is on one list, that of strays().
# All else goes, and is said; then it is all asked again, and there is no copy where something
# is still there.

# What this script has made: .git, and the file .git of each submodule with its line. By their
# paths in the copy.
declare -A VETTED=()
last_look() {
  local round kind path rc
  local -a list=() asked=() stray=() bad=() others=()
  local -A known=() all=()
  for round in 1 2; do
    asked=() stray=() bad=() others=() rc=0
    { timed 900 strays && printf 'END\0'; } 2>"$ERR" | keep "$TMP/list" || rc=$?
    (( rc != 124 )) || refuse "the copy has so many files that they could not be looked at in 15 minutes"
    (( rc == 0 )) || failed "the copy cannot be looked at: $(reason)"
    all_of list "$TMP/list" "the things in the copy that git would take for a repository"
    for path in "${list[@]}"; do
      kind="${path%% *}" path="${path#* }"
      case "$kind" in
        named) is_vetted "$path" || asked+=("named $path") ;;
        another) asked+=("another $path") ;;
        stray) stray+=("$path") ;;
        # Where it has a .git of ours, git finds that one first.
        takes) [[ -n "${VETTED["/$path"]:-}${VETTED["/$path/.git"]:-}" ]] || asked+=("takes $path") ;;
      esac
    done
    if (( ${#asked[@]} > 0 )); then
      { timed 900 not_the_branches && printf 'END\0'; } 2>"$ERR" | keep "$TMP/list" || failed "the copy cannot be compared with its branch: $(reason)"
      all_of list "$TMP/list" "the things in the copy that git would take for a repository"
      for path in "${TRACKED[@]}"; do known["/${path,,}"]=1; done
      for path in "${list[@]}"; do
        kind="${path%% *}" path="${path#* }"
        case "$kind" in
          bad) bad+=("$path") ;;
          another) others+=("$path") ;;
          whole) [[ -n "${known["/${path,,}"]:-}" ]] || TRACKED+=("$path") ;;
        esac
      done
    fi
    (( ${#bad[@]} + ${#others[@]} + ${#stray[@]} > 0 )) || return 0
    list=("${bad[@]}" "${others[@]}" "${stray[@]}")
    (( round == 1 )) || refuse "there is no copy, since git on the host would take something in it for a repository, with settings that a container can have written: $(shown "${list[0]}")"
    # Not what lies in another of them, which goes with that.
    all=(); for path in "${list[@]}"; do all["/$path"]=1; done
    for path in "${!all[@]}"; do
      kind="${path%/*}"; while [[ -n "$kind" ]]; do [[ -z "${all["$kind"]:-}" ]] || { unset 'all[$path]'; break; }; kind="${kind%/*}"; done
    done
    list=("${!all[@]}")
    gone "${list[@]/#/"$DEST"}" || refuse "something cannot be removed from the copy that git would take for a repository: $(shown "${list[0]#/}")"
    MADE_ONE+=("${bad[@]}") STRAY+=("${stray[@]}") ANOTHERS+=("${others[@]}")
  done
}
MADE_ONE=() STRAY=()
heads() {  # each repository in the copy has what git knows it by
  local to
  for to in "${R_TO[@]}"; do [[ -f "$to/HEAD" && ! -L "$to/HEAD" ]] || refuse "there is no copy, since git has not written $(shown "${to#"$DEST/"}/HEAD") as a file"; done
}
# look_beside: the same for the container's folder, where the hooks come as they are, with all
# that is among them, and a shell's prompt can start git. What would make a repository of a
# folder there goes, by the names that git looks for, and that is said.
look_beside() {
  local round folder name top="${TOPS[$SIDE]}"
  local -a bad=()
  for round in 1 2; do
    bad=()
    timed 900 below "$top" "" 2>"$ERR" | keep "$TMP/all" || failed "the container's folder cannot be looked at: $(reason)"
    awk 'BEGIN { print "" } { if (sub(/\/[^\/]*$/, "") && !n[$0]++) print }' "$TMP/all" | while IFS= read -r folder; do
      in_time
      folder="${folder//$'\001'/$'\n'}"; folder="${folder:+$folder/}"
      # Those of no_gits() as well: a prompt asks for them too.
      for name in .git .hg .jj .svn .bzr _darcs CVS .pijul .sl .fossil .fslckout _fossil_; do is_free "$top/$folder$name" || bad+=("$folder$name"); done
      ! git_takes "$top/$folder" || for name in HEAD commondir objects refs; do is_free "$top/$folder$name" || bad+=("$folder$name"); done
    done || failed "the container's folder cannot be looked at"
    (( ${#bad[@]} > 0 )) || return 0
    (( round == 1 )) || refuse "there is no copy, since git on the host would take a folder among the hooks for a repository: $(shown "${bad[0]}")"
    for name in "${bad[@]}"; do is_free "$SIDE/$name" || gone "$SIDE/$name" || refuse "something cannot be removed from the container's folder: $(shown "$name")"; done
    HOOKS_ONE+=("${bad[@]}")
  done
}
HOOKS_ONE=()
# is_vetted <path>: whether it is one of VETTED, and still what was made there.
is_vetted() {
  local line=""
  [[ -n "${VETTED["/$1"]:-}" && ! -L "$DEST/$1" ]] || return 1
  [[ "$1" != .git ]] || { [[ -d "$DEST/.git" ]]; return; }
  [[ -f "$DEST/$1" ]] && { IFS= read -r line; ! IFS= read -r _; } < "$DEST/$1" && [[ "$line" == "${VETTED["/$1"]}" ]]
}
# strays, for last_look(), by timed(): prints what it has to look at, each with a word before
# it: `named` for what can be .git, `another` for the folder of another version control,
# `takes` for a folder that git_takes(), and `stray` for what is in .git and not on the list. awk reads the names, a line for each, with another letter for
# the end of a line in one. And each folder is asked, for only the disk itself knows all that it
# takes for .git.
strays() {
  local folder top="${TOPS[$DEST]}"
  # Their paths in the copy, from a folder elsewhere: see ENGINE.
  below "$top" "" | keep "$TMP/all" || { (( $? != 141 )) || because "the names of all that is in it are a list of more than 1 GB$(without)"; return 1; }
  below "$top" /.git ! -type d ! -type f | keep "$TMP/odd" || return 1
  { printf '%s\n' "${R_TO[@]#"$DEST/"}" '' && cat "$TMP/all"; } | awk '
    function hex(s, n) { return length(s) == n && s !~ /[^0-9a-f]/ }
    # The one list: what this script writes into a git directory, of all that git, git-lfs and
    # git-crypt keep there.
    function good(q,   n, s) {
      if (q ~ /^(HEAD|config|packed-refs|index|shallow|hooks|info|logs|refs|objects|lfs|git-crypt)$/) return 1
      if (q ~ /^(info\/(exclude|attributes|sparse-checkout)|logs\/HEAD|objects\/(info|pack)|lfs\/objects|git-crypt\/keys)$/) return 1
      if (q ~ /^(logs\/)?refs\// || q == "logs/refs") return 1
      n = split(q, s, "/")
      if (s[1] == "objects" && s[2] == "pack") return n == 3 && s[3] ~ /^[A-Za-z0-9_-]+\.(pack|idx|rev|promisor)$/
      if (s[1] == "lfs" && s[2] == "objects") return hex(s[3], 2) && (n == 3 || (hex(s[4], 2) && (n == 4 || (n == 5 && hex(s[5], 64)))))
      return s[1] == "git-crypt" && s[2] == "keys" && n == 3 && s[3] !~ /[^A-Za-z0-9_-]/
    }
    # .git as git compares it for the disks of a Mac and of Windows, whatever this one is: letters
    # that do not count, a short name, and what may stand at the end.
    BEGIN { none = "\342\200\214|\342\200\215|\342\200\216|\342\200\217|\342\200\252|\342\200\253|\342\200\254|\342\200\255|\342\200\256|\342\201\252|\342\201\253|\342\201\254|\342\201\255|\342\201\256|\342\201\257|\357\273\277" }
    function dot_git(b) {
      b = tolower(b); if (b !~ /g/) return 0
      gsub(none, "", b); sub(/[ .]*(:.*)?$/, "", b)
      return b == ".git" || b ~ /^git~[0-9]+$/
    }
    # And the folders of other version controls, by any letter that a Mac takes for theirs.
    function another(b) {
      if (b == "CVS") return 1
      b = tolower(b); gsub(/\305\277/, "s", b); gsub(/\342\204\252/, "k", b)
      return b ~ /^(\.hg|\.jj|\.svn|\.bzr|_darcs|\.pijul|\.sl|\.fossil|\.fslckout|_fossil_)$/
    }
    !names { if ($0 == "") { names = 1; next } p = $0; own[p] = 1; while (sub(/\/[^\/]*$/, "", p)) above[p] = 1; next }
    {
      p = $0; b = p; sub(/.*\//, "", b)
      if (dot_git(b)) print "named " p; else if (another(b) && p !~ /^\.git\//) print "another " p
      d = p; if (!sub(/\/[^\/]*$/, "", d)) d = "."
      if (!(d in seen)) { seen[d] = 1; print "in " d }
      if (p !~ /^\.git\// || (p in own) || (p in above)) next
      if (d in out) { out[p] = 1; next }
      while (!(d in own)) if (!sub(/\/[^\/]*$/, "", d)) break
      if (!good(substr(p, length(d) + 2))) { out[p] = 1; print "stray " p }
    }' | tr '\n\001' '\000\n' | while IFS= read -r -d '' folder; do
      [[ "$folder" == "in "* ]] || { printf '%s\0' "$folder"; continue; }
      folder="${folder#in }"
      [[ "$folder" != . ]] || continue                     # the one .git that is there has its name
      is_free "$top/$folder/.git" || printf 'named %s/.git\0' "$folder"
      ! git_takes "$top/$folder" || printf 'takes %s\0' "$folder"
    done || return 1
  while IFS= read -r folder; do printf 'stray %s\0' "${folder//$'\001'/$'\n'}"; done < "$TMP/odd"
}
# below <held folder> <a folder in it, after a slash, or nothing> [<condition>]…: a line for each
# thing in that, by its path in the first, with another letter for the end of a line in a name.
below() {
  local odd
  # That letter in a name of somebody's would be the name of another thing.
  odd="$(find "$1/.$2" -name $'*\001*' -print)" || return 1
  [[ -z "$odd" ]] || { odd="${odd%%$'\n'*}"; because "a name has a control character, the one with the number 1, as nobody writes it: $(shown "${odd#"$1/./"}")"; return 1; }
  find "$1/.$2" -mindepth 1 "${@:3}" -print0 | tr '\n\000' '\001\n' | AT="$1" awk '{ print substr($0, length(ENVIRON["AT"]) + 4) }'
}
# branches, for last_look(): prints the paths in the copy of all that the branch and those of
# the submodules have, and of what is there for each of them.
branches() {
  local i place
  for i in "${!R_FOLDER[@]}"; do
    place="${R_FOLDER[i]#"$DEST"}"; place="${place#/}"; place="${place:+$place/}"
    UNDER="${place//$'\n'/$'\001'}" awk '{ sub(/^[^\t]*\t/, ""); print ENVIRON["UNDER"] $0 } END { print ENVIRON["UNDER"] ".git" }' "$TMP/git.$i/files" || return 1
  done
}
# not_the_branches, for last_look(), by timed(): sorts what is in asked. Of names it prints those
# that the branch does not have, or that the disk takes for .git. Of each folder that git takes for a
# repository, what is in it and the branch does not have, of a folder only the name; or that
# there is nothing like that. All in one go over all paths: there can be thousands of either.
not_the_branches() {
  local fold=""
  [[ ! "$DEST/.git" -ef "$DEST/.GIT" ]] || fold=1
  { branches && printf '%s\n' '' "${asked[@]//$'\n'/$'\001'}" '' && cat "$TMP/all"; } | FOLD="$fold" awk '
    function same(q) { return ENVIRON["FOLD"] ? tolower(q) : q }
    $0 == "" && part < 2 { part++; next }
    part == 0 { exact[$0] = 1; p = same($0); do has[p] = 1; while (sub(/\/[^\/]*$/, "", p)); next }
    part == 1 {
      n = index($0, " "); kind = substr($0, 1, n - 1); p = substr($0, n + 1)
      if (kind == "takes") { at[p] = 1; some = 1 }
      else if (kind == "named") { if ((!(p in exact) || p ~ /(^|\/)\.git$/) && !told[p]++) print "bad " p }
      else if (!(same(p) in has)) print "another " p
      next
    }
    !some { next }                                         # to the end, or the pipe breaks
    {
      p = $0; d = p; if (!sub(/\/[^\/]*$/, "", d)) next
      if (d in out) { out[p] = 1; next }
      if (same(p) in has) next
      for (q = d; ; ) { if (q in at) { more[q] = 1; if (!(p in out)) { out[p] = 1; print "bad " p } } if (!sub(/\/[^\/]*$/, "", q)) break }
    }
    END { for (p in at) if (!(p in more)) print "whole " p }' | tr '\n\001' '\000\n'
}

# ── The whole ────────────────────────────────────────────────────────────────

# no_git: ends where there is nothing to copy, with the word for that.
no_git() {
  local why
  why="$(timed 20 why_none)"
  nothing "${why:-not-git}"
}
nothing() { not_stuck; printf '%s\n' "$1"; exit 3; }        # <the word for it>
why_none() {
  local way="$ORIGINAL"
  while [[ -n "$way" ]]; do
    if [[ -f "$way/HEAD" && -d "$way/objects" && -d "$way/refs" ]] || { [[ "$way" != "$ORIGINAL" ]] && [[ -e "$way/.git/HEAD" || -f "$way/.git" ]]; }; then printf 'not-top\n'; return; fi
    way="${way%/*}"
  done
}
# its_setting <key>: what the original's own files say, the second of which git moves some
# to for a sparse checkout. 1 where they do not have it, and 2 where that cannot be known.
its_setting() {
  local file value last=""
  for file in "$TMP/its/config" "$TMP/its/config.worktree"; do
    [[ -f "$file" ]] || continue
    if value="$(there config --file "$file" --no-includes "${@:2}" --get "$1" 2>/dev/null)"; then last="$value."; else (( $? == 1 )) || return 2; fi
  done
  [[ -n "$last" ]] && printf '%s\n' "${last%.}"
}
# its_own: whether the git directory that .git leads to, and the one that has the branches and
# the objects, are the original's. .git, a linked worktree's directory and a submodule's can
# all have been written by a container, and name any repository of the host's. So it has to lie
# in the original; or it names the original as its core.worktree, as a submodule's does; or it
# has the git directory among its worktrees, and that one names the original.
its_own() {
  local back=""
  if [[ "$GITDIR" -ef "$COMMON" ]]; then
    ! ( cd -P -- "$GITDIR" 2>/dev/null && here_in "$HERE" ) || return 0
    back="$(its_setting core.worktree)" || return 1
    [[ "$back" == /* ]] || back="$its_git/$back"
  else
    ( cd -P -- "$COMMON/worktrees/${its_git##*/}" 2>/dev/null && [[ . -ef "$GITDIR" ]] && here_in "$COMMON" ) || return 1
    take "$its_git/gitdir" "$TMP/its/gitdir" && pointed "$TMP/its/gitdir" "$its_git" back || return 1
    back="${back%/.git}"
  fi
  timed 20 same_folder "$back" "$HERE"
}
# settle <number of a repository>: no git runs in it any more, so it gets its settings for
# good, and an empty folder for its hooks; and the container's folder gets all of both.
MOUNTS=()
settle() {
  local to="${R_TO[$1]}" stand="$TMP/git.$1" place f
  place="${to#"$DEST/.git"}"
  { put "$to/config" < "$stand/kept.good" && way_to "$to/hooks"; } || die "the settings cannot be written: $(reason)"
  if [[ -n "$SIDE" ]]; then
    { way_to "$SIDE$place" && put "$SIDE$place/config" < "$stand/kept.all"; } || die "the settings cannot be written: $(reason)"
    if [[ -d "$stand/hooks" ]]; then ( cd -- "$stand" && bring "$SIDE$place" hooks ); else way_to "$SIDE$place/hooks"; fi || failed "the hooks cannot be copied: $(reason)"
    place="${place#/}"; MOUNTS+=("${place:+$place/}config" "${place:+$place/}hooks")
  else
    for f in "$stand"/hooks/*; do [[ "$f" == *.sample || ! -f "$f" ]] || UNSET+=("the hook ${f##*/}"); done
  fi
}
UNSET=()
# in_container and gets_them <submodule>…, for work(): how a container gets these. By their paths:
# without any git stops at the first that is not in use, for it cannot write the settings there.
in_container() { printf 'In a container the command below gets %s' "$( (( $# <= 10 )) && printf them || printf 'the first ten')"; }
gets_them() {
  local i
  printf 'git submodule update --init --'
  for (( i = 1; i <= $# && i <= 10; i++ )); do printf ' %s' "$(_ac_q "${!i}")"; done
}
# work: makes the copy in $DEST, which is there and empty.
work() {
  local i these
  BEGAN="$SECONDS"
  at "the settings and branches are read"
  copier
  says_sizes || COUNTS=1
  mounted
  repository "$its_git" "$its_common" "$ORIGINAL" .git ""
  not_stuck
  # No git runs from here on.
  for i in "${!R_TO[@]}"; do settle "$i"; done
  [[ -z "$SIDE" ]] || printf '%s\n' "${MOUNTS[@]}" | put "$SIDE/mounts" || die "the container's folder cannot be written: $(reason)"
  # The launcher mounts this folder read-only. Were it not there, an agent could make it,
  # with a runme.sh in it that git status does not show.
  ! is_free "$DEST/.ai-containers" || way_to "$DEST/.ai-containers" || die "the folder .ai-containers cannot be made: $(reason)"
  PART=""
  for i in "${!R_TO[@]}"; do plant "$i"; done
  at "the finished copy is looked at"
  last_look
  heads
  [[ -z "$SIDE" ]] || look_beside
  some WARNING "the copy's disk takes no access lists, so files that have one are there for their owner alone. The first folder with such a file" "${LISTS[@]}"
  some WARNING "links in the original's git directory are not followed, and what they lead to is not in the copy. If you did not make them, remove the links, and nothing else; only if you made them, put what they lead to in their place" "${GIT_LINKS[@]}"
  some WARNING "not in the copy, since git on the host would have taken it, or by it a folder of the branch's, for a repository, with settings that a container can have written" "${MADE_ONE[@]#/}"
  say_broken
  some WARNING "objects of the original's are not in the copy: they are empty, or have another content than their names say, and a container can have written that. The files need none of them; an older commit, another branch or a tag can, and git says then that one is missing. $ANEW The first" "${FALSE[@]}"
  some_said WARNING "the history does not go back to its start from each branch and tag: a commit is missing in the original, or broken. The files are all there. $ANEW git says" "${CUT[@]}"
  some WARNING "not in the copy, since it was in .git, and is nothing that belongs there" "${STRAY[@]}"
  some WARNING "not among the container's hooks, since git on the host, or another version control, would have taken a folder there for a repository" "${HOOKS_ONE[@]}"
  some WARNING "hooks that are links do not run in a copy; if you made them, a file in their place does. This one does not" "${HOOK_LINKS[@]}"
  if (( ${#TRACKED[@]} > 0 )); then
    these=""; for i in "${TRACKED[@]:0:3}"; do these+="${these:+, }$(shown "$i")"; done
    say WARNING "the branch, as it is on this machine, has folders that git takes for repositories (${#TRACKED[@]}), with settings of their own, by which git on the host goes in there. Whether origin has it so was not asked$( (( ${#TRACKED[@]} <= 3 )) || printf '; the first three'): $these"
  fi
  some WARNING "settings of more than 8000 letters do not count, and the container does not have them either" "${TOO_LONG[@]%%$'\n'*}"
  [[ -z "$ANY_PARTIAL" ]] || say WARNING "a partial clone: git on the host cannot show older versions here; the container can, for it asks the remote for what is missing"
  [[ -n "$SIDE" ]] || some WARNING "not in the copy, since git on the host would run or ask what they name; --for-container keeps them for a container" "${UNSET[@]}" "${NOT_KEPT[@]}"
  some_run WARNING "submodules in submodules are not in the copy. In a container the command below gets those in the first. They are" "git -C $(_ac_q "$NESTED_IN") submodule update --init" "${NESTED[@]}"
  some_run WARNING "submodules are not in the copy whose name is not plain (letters, digits, . _ - /) or too long, or leads through another's. $(in_container "${ODD_NAMES[@]}"). They are" "$(gets_them "${ODD_NAMES[@]}")" "${ODD_NAMES[@]}"
  some_run WARNING "submodules are not in the copy whose git directory is not in .git/modules. $(in_container "${ELSEWHERE[@]}"). They are" "$(gets_them "${ELSEWHERE[@]}")" "${ELSEWHERE[@]}"
  some_run NOTE "submodules are not in the copy whose commit the original does not have. $(in_container "${NOT_HERE[@]}"). They are" "$(gets_them "${NOT_HERE[@]}")" "${NOT_HERE[@]}"
  some NOTE "the history does not go back to its start, as in the original, which is a shallow clone, or a container has made it one; in a container git fetch --unshallow gets the rest" "${SHALLOW[@]}"
  some NOTE "in the copy, though no clone has them, since only a list of their own hides them" "${HIDES[@]}"
  some NOTE "not in the copy, since they belong to another version control than git" "${ANOTHERS[@]}"
  some NOTE "ignored links into the original are not in the copy, nor to a folder above it" "${INTO[@]}"
  some WARNING "ignored links are not in the copy of which nobody can tell whether they lead into the original, since their way is too long, or goes through 20 links or more" "${UNTOLD[@]}"
  some WARNING "ignored links are not in the copy, since the disk that the first names did not answer within a minute, and any can lead into the original" "${NO_ANSWER[@]}"
  these="$(mode_of "$HERE")" || failed "nobody says which mode the original's folder has"
  finish "$these"
}

IGNORED=1 ARGS=() SIDE_ASKED=""
for arg in "$@"; do
  case "$arg" in
    -h|--help) usage; exit 0 ;;
    --no-ignored) IGNORED="" ;;
    --original-id=*) ID_ASKED="${arg#*=}"; [[ "$ID_ASKED" =~ ^[0-9]+\ [0-9]+$ ]] || { NOT_IT="$ID_ASKED" ID_ASKED=""; die "--original-id takes two numbers with a blank between them: $(_ac_term "$NOT_IT")"; } ;;
    --for-container=*) SIDE_ASKED="${arg#*=}"; [[ -n "$SIDE_ASKED" ]] || die "--for-container takes a folder" ;;
    -*) usage >&2; exit 1 ;;
    *) ARGS+=("$arg") ;;
  esac
done
(( ${#ARGS[@]} == 2 )) || { usage >&2; exit 1; }
[[ -n "${ARGS[0]}" ]] || die "the original's path is empty"
[[ -n "${ARGS[1]}" ]] || die "the copy's path is empty"

command -v git >/dev/null 2>&1 || die "git is not there"
[[ -z "$SIDE_ASKED" ]] || NO_IGNORED="SANDBOX_COPIES_IGNORED=off in sandbox.local.env"
[[ "$MINUTES" =~ ^[1-9][0-9]{0,3}$ ]] && (( MINUTES <= 1440 )) || die "SANDBOX_COPIES_MINUTES takes a number of minutes, 1440 at most: $(_ac_term "$MINUTES")"
# Of what the caller tells git by the environment only this counts: where the user's settings
# are, and that git-lfs is to leave its pointers. The rest points git at another repository,
# names programs, or has it talk where its words are read here.
for arg in "${!GIT_@}"; do
  case "$arg" in GIT_CONFIG_GLOBAL|GIT_CONFIG_SYSTEM|GIT_CONFIG_NOSYSTEM|GIT_CONFIG_PARAMETERS|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_*|GIT_CONFIG_VALUE_*|GIT_LFS_SKIP_SMUDGE) ;; *) unset "$arg" ;; esac
done
TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-make.XXXXXX")" && [[ -n "$TMP" ]] || die "no temporary folder can be made"
ERR="$TMP/err"
hold "$TMP" HELD_TMP || nameless "$TMP"
TOPS["$TMP"]="$HELD_TMP"
# Nothing goes in there before this: a stop would find a folder that is not empty, and that
# undone() does not know yet.
mkdir -m 500 "$TMP/empty" || die "no temporary folder can be made"
# A launch says which folder it has looked at, and before anything is read this has to be that
# one.
[[ -n "$HERE" ]] || die "the original is not there, or may not be entered: $(_ac_term "${ARGS[0]}")"
[[ -d "$HERE" && "$HERE" != /.vol/ ]] || nameless "${ARGS[0]}"
physical "$HERE" ORIGINAL || die "the original may not be entered: $(_ac_term "${ARGS[0]}")"
if [[ -n "$ID_ASKED" ]]; then
  state="$(number_of "$HERE" 2>"$ERR")"
  [[ "$state" == "$ID_ASKED" ]] || NOT_IT=1
  [[ -z "$NOT_IT" ]] || die "$(_ac_term "$ORIGINAL") is another folder than the one this launch looked at ($ID_ASKED, and this is ${state:-unknown}): something took its place meanwhile"
fi
# The last three: the user can have set files that git is to write a record of itself to.
export GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none GIT_PAGER=cat GIT_TERMINAL_PROMPT=0 GIT_TRACE2=0 GIT_TRACE2_EVENT=0 GIT_TRACE2_PERF=0
# GIT_CONFIG_GLOBAL, by which into() keeps the user's own settings away from the copy, came
# with git 2.32, and an older one passes over it in silence.
version="$(there version 2>"$ERR")" || die "git does not work: $(reason)"
version="${version##*git version }"                       # a wrapper can have said something before
[[ ! "$version" =~ ^([0-9]+)\.([0-9]+) ]] || (( BASH_REMATCH[1] > 2 || ( BASH_REMATCH[1] == 2 && BASH_REMATCH[2] >= 32 ) )) \
  || die "git 2.32 or newer is needed, and this is $(_ac_term "$version")"

# A container can have written .git, whether a folder, a link or a file, and what the git
# directory says of where the branches are, and it can make another thing of each at any
# moment. So each is asked for once, held, and its_own() looks at what is held.
HELD=("$HERE") its_git="" its_common=""
if [[ -L "$HERE/.git" ]] && ! physical "$HERE/.git" its_git; then no_git
elif [[ -d "$HERE/.git" ]]; then hold "$HERE/.git/" GITDIR || nameless "$ORIGINAL/.git" 5
elif [[ -f "$HERE/.git" && ! -L "$HERE/.git" ]]; then
  take "$ORIGINAL/.git" "$TMP/its/pointer" || failed "git's file cannot be read: $(reason)"
  pointed "$TMP/its/pointer" "$ORIGINAL" its_git && physical "$its_git" its_git || no_git
  hold "$its_git" GITDIR || nameless "$its_git" 5
else no_git; fi
physical "$GITDIR" its_git || refuse "the original's git directory may not be entered"
its_common="$its_git" COMMON="$GITDIR"; HELD+=("$GITDIR")
if ! is_free "$GITDIR/commondir"; then
  take "$its_git/commondir" "$TMP/its/commondir" || failed "git's file cannot be read: $(reason)"
  pointed "$TMP/its/commondir" "$its_git" its_common && physical "$its_common" its_common || no_git
  hold "$its_common" COMMON || nameless "$its_common" 5
fi
[[ -L "$COMMON/objects" || -d "$COMMON/objects" ]] && [[ -L "$COMMON/refs" || -d "$COMMON/refs" ]] && ! is_free "$GITDIR/HEAD" || no_git
[[ -L "$GITDIR/HEAD" || -f "$GITDIR/HEAD" ]] || refuse "$(shown "$its_git/HEAD") is no file, and git would wait for it"
# Nobody is told to remove .git here: without any this is no repository, and whoever asks for a
# copy next hears that there is nothing to copy.
NOT_YOURS="$ANEW Only if you set this up yourself, and that directory is this folder's own,"
[[ ! -L "$HERE/.git" ]] || ( cd -P -- "$GITDIR" && here_in "$HERE" ) \
  || refuse "$(_ac_term "$ORIGINAL/.git") is a link to $(shown "$its_git"), and a container can have made that. $NOT_YOURS put a file in its place with this line: gitdir: $(_ac_term "$its_git")"
HELD+=("$COMMON")
no_jobs; job "$its_common" "$TMP/its" config config; job "$its_git" "$TMP/its" config.worktree config.worktree
LIMIT=1024 git_haul && whole || failed "the settings cannot be read: $(reason)"
# Only settings that can be read to their end say that there is no origin, or that this is no
# folder of its own. The launcher takes these for a word to share the original itself.
for state in config config.worktree; do
  [[ -f "$TMP/its/$state" ]] || continue
  arg=true; [[ "$state" == config ]] || arg="$(there config --file "$TMP/its/config" --no-includes --type=bool --get extensions.worktreeConfig 2>"$ERR")" || (( $? == 1 )) || refuse "git cannot say what extensions.worktreeConfig is in $(shown "$its_common/config"): $(reason)"
  [[ "$arg" == true ]] || { gone "$TMP/its/$state" || die "the temporary folder cannot be written"; continue; }      # git does not read it either
  there config --file "$TMP/its/$state" --no-includes --list -z >/dev/null 2>"$ERR" && continue
  arg="$its_common/$state"; [[ "$state" == config ]] || arg="$its_git/$state"
  state="$(reason)"; refuse "the settings in $(shown "$arg") cannot be read: ${state//"$TMP/its/"/}"
done
if ! its_own; then
  [[ "$its_git" == "$its_common" || ! -d "$HERE/.git" || -L "$HERE/.git" ]] \
    || refuse "$(_ac_term "$ORIGINAL/.git/commondir") sends git to another repository, $(shown "$its_common"), for this one's branches, objects and settings, and a container can have written that: git has such a file only for a linked worktree. $READ_FIRST Then remove that one file, and nothing else: it is a single line, and no branch, stash or setting of yours goes with it."
  [[ "$its_git" == "$its_common" ]] || refuse "the original has its branches and objects in another repository, $(shown "$its_common"), which does not have this folder among its worktrees. A container can have written that. $NOT_YOURS run the command below, which runs nothing that a container can have written there:"$'\n'"  $OFF -C $(_ac_q "$ORIGINAL") worktree repair"
  refuse "$(_ac_term "$ORIGINAL/.git") names a git directory that does not name this folder, $(shown "$its_git"), and a container can have written that. $NOT_YOURS run the command below, which runs nothing that a container can have written there:"$'\n'"  $OFF -C $(_ac_q "$ORIGINAL") config core.worktree $(_ac_q "$ORIGINAL")"
fi
if [[ "$its_git" == "$its_common" ]]; then
  # Its files are elsewhere then, or nowhere.
  if state="$(its_setting core.worktree)"; then
    [[ "$state" == /* ]] || state="$its_git/$state"
    timed 20 same_folder "$state" "$HERE" || nothing not-top
  else
    (( $? == 1 )) && { state="$(its_setting core.bare --type=bool)" || (( $? == 1 )); } || refuse "git cannot say what core.worktree or core.bare is in $(shown "$its_common/config")"
    [[ "$state" != true ]] || nothing not-top
  fi
fi
its_setting remote.origin.url >/dev/null || { (( $? == 1 )) || refuse "git cannot say what remote.origin.url is in $(shown "$its_common/config")"; nothing no-origin; }
# No entry for what lies in the original, as .git does.
HELD=("$HERE"); through "$its_common" "$HERE" || HELD+=("$COMMON")

# new_place <path> <variable>: the whole path of one that is to be made, in a folder that is
# there and does not lie in the original.
new_place() {
  local -n _np_out="$2"
  local _np_way="${1%/}" _np_from="" _np_in=""
  [[ "$_np_way" != */* ]] || _np_from="${_np_way%/*}/"
  [[ "$_np_from" == /* ]] || _np_from="$START/$_np_from"
  physical "$_np_from" _np_in || die "the folder the copy goes into is not there, or may not be entered: $(_ac_term "$_np_from")"
  _np_out="${_np_in%/}/${_np_way##*/}"
  ! through "$_np_in" "$HERE" "$GITDIR" "$COMMON" || die "the copy would lie inside the original: $(_ac_term "$_np_out")"
}
new_place "${ARGS[1]}" DEST
[[ -z "$SIDE_ASKED" ]] || new_place "$SIDE_ASKED" SIDE
[[ -z "$SIDE" ]] || ! { through "$SIDE" "$DEST" || through "$DEST" "$SIDE"; } || die "the copy and the folder of --for-container lie in one another: $(_ac_term "$SIDE")"

# is_given <path> <its held name>: whether a folder that is there already is one to work in:
# empty, the user's own, nobody else's to enter, and none that this script has already. What is
# held is asked, and that the path leads to it without a link; new_place() has seen to the way.
is_given() {
  local top state
  [[ ! -L "$1" && "$1" -ef "$2" && -O "$2/." ]] || return 1
  for top in "${TOPS[@]}"; do [[ ! "$2" -ef "$top" ]] || return 1; done
  state="$("${STAT[0]}" -L "${STAT[@]:1}" "$2/." 2>/dev/null)"
  [[ "${state##* }" == ?(2)700 ]] && ( cd -P -- "$2" 2>/dev/null && set -- * && (( $# == 0 )) )
}
# While <dest> is made a stop has to wait, or nobody could tell whose folder it is:
# somebody else may have made it at the same moment. mkdir itself is kept from it too.
#
# The work goes on in a process group of its own, which leave() ends. Where this script
# is killed and cannot, the lifeline does: a pipe that is open for writing here alone, so
# that its end is read there when this script is gone. A read from the terminal fails in
# such a group instead of waiting, once the signal that would stop it is ignored; where a
# program still stops for it, `wait` says so, as long as job control is on.
# On a busy Mac bash cannot always give a job its group, and only says so. Without one
# nothing could be ended but the launcher's own group, so there is no copy then.
{ mkfifo "$TMP/life" && exec {LIFE}<>"$TMP/life"; } 2>"$ERR" || die "no pipe can be made: $(reason)"
STOP="" half="" name=""
trap 'STOP=129' HUP; trap 'STOP=130' INT; trap 'STOP=143' TERM
for half in "$DEST" ${SIDE:+"$SIDE"}; do
  if is_free "$half"; then
    ( trap '' HUP INT TERM; mkdir -m 700 -- "$half" ) 2>"$ERR" || break
    MADE+=("$half")
    hold "$half" name || { STOP="${STOP:-nameless}"; break; }
    TOPS["$half"]="$name"
  else
    because "something is there, and it is no empty folder of yours with mode 700"
    [[ -d "$half" && ! -L "$half" ]] && hold "$half" name && is_given "$half" "$name" || break
    TOPS["$half"]="$name" GIVEN+=("$half")
  fi
  half=""
done
if [[ -z "$half" ]]; then
  set -m
  { (
    set +m
    exec 2>&"$words"
    trap '' TTIN TTOU
    trap 'exit 5' USR1; WORK="$BASHPID"
    exec {end}<"$TMP/life" {LIFE}>&- {words}>&-
    # Inside the wall macOS does not start ps. Then this has a group of its own if there is one
    # with its number, which nobody else can have made.
    group="$(ps -o pgid= -p "$BASHPID" 2>/dev/null)" || { kill -0 -- "-$BASHPID" 2>/dev/null && group="$BASHPID"; }
    [[ "${group//[[:space:]]/}" == "$BASHPID" ]] || die "the copying has no process group of its own; try again"
    ( trap '' TERM; read -r _ <&"$end"; kill -KILL -- "-${group//[[:space:]]/}" ) </dev/null >/dev/null 2>&1 &
    lifeline=$!
    exec {end}<&-
    work || exit 1
    { kill -KILL "$lifeline"; wait "$lifeline"; } 2>/dev/null
    exit 0
  ) & } {words}>&2 2>/dev/null
  WORKER=$!
  exec {words}>&-
fi
stoppable
[[ "$STOP" != nameless ]] || nameless "$half"
[[ -z "$STOP" ]] || exit "$STOP"
[[ -z "$half" ]] || die "$(_ac_term "$half") cannot be made: $(reason)"
wait "$WORKER"; rc=$?
(( rc <= 128 )) || say ERROR "the copying was stopped by a signal, or waits for the terminal"
(( rc == 0 )) || exit "$(( rc == 5 || rc > 128 ? 5 : 1 ))"
