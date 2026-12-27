#!/usr/bin/env bash
# copy-make.sh — one separate copy of one git repository.
#
# With SANDBOX_COPIES each container works in a copy of its own of the user's
# repositories. The launcher makes one with this, on the host, from the user's own
# folder, the original. Two things hold whatever the original looks like:
#   - nothing in the original changes, not even for a moment;
#   - nothing in the copy leads to it: no hard link, no borrowed objects, no link
#     into it. A container can write to all it is given.
# And copy-judge.sh finds nothing unfinished in a fresh copy, or the next launch
# would pass over a set that nobody has used yet.
#
# ── WHAT A COPY IS ───────────────────────────────────────────────────────────
# A repository on the default branch at the remote's tip, with all of the remote's
# branches and tags as the original knows them, the original's settings, hooks and
# info/, its LFS objects and submodules, and the files that git ignores. The
# original's own branches, stashes, worktrees, edits and untracked files stay
# where they are. (Objects are copied as files, so what only those had can lie in
# the copy's object folder as well, under no name, until git tidies up there.)
#
# ── WHY NOT `git clone`, NOR `git fetch` ─────────────────────────────────────
# A clone hard-links or borrows the objects or writes them all anew, takes the
# original's own branches for the remote's, and leaves settings, hooks and ignored
# files behind. Copied by cp, the objects take no time and no room where the disk
# can share blocks (APFS, btrfs, XFS). A fetch asks for each ref whether all of its
# history is there: 12 s for the 2,100 refs of a repository whose objects cp had
# copied in 0.04 s. So the refs are written here.
#
# ── WHAT RUNS ON THE HOST ────────────────────────────────────────────────────
# git only reads in the original: it takes no lock, runs no hook and no monitor,
# and no protocol is allowed, so that it fetches nothing for a partial clone either.
# It has to be 2.32 or newer: see below, where its version is asked for.
#
# In the copy git runs filters, git-lfs and git-crypt among them: without them the
# files are not what they should be. A launch does that without being asked, so nothing
# runs that a container can have chosen. That is all that the original's own settings
# name, .git/config's among them: it is read-only in a container that found it there, but
# not in one whose agent made the repository, nor in those of before there was protection.
# What runs:
#   - filters from the user's own configuration, global and system, unless the command names
#     something in the repository, or stands in a file there. They start in an empty folder,
#     not in the copy: an agent can have committed any program under any name;
#   - git-lfs and git-crypt, where the original's settings have what `git lfs install` or
#     git-crypt itself writes. What runs then is a text of this script's, not that one.
# Programs are looked up in the user's PATH without the folders in it that lie in the
# original. Of any other filter the files are as git stores them, and a NOTE says so. What
# a filter's program is told by git are the user's settings, and of the original's which
# files a sparse checkout has and how lines end; git-lfs has no server, and none of the
# user's extensions. A filter that decrypts does so with whatever an agent has committed for
# it, and the container sees the plain text.
#
# All this is at work in a process group of its own, which ends when this script
# does, however that ends, and with it a filter that hangs. The terminal answers
# nobody there. The original's settings and hooks are put in place after the last git.
#
# ── WHAT A CONTAINER CAN HAVE PLANTED ────────────────────────────────────────
# An agent can write the original's .git, settings and hooks included (see above), and a
# link it leaves there names a place on the host that its container cannot see, but this
# script could. The copy shows a container nothing that the original does not. So what a
# link or a pointer in the repository names counts only where it lies in the original or in
# its git directory (for a linked worktree also the main repository's); anything else is
# left out, with a WARNING. .git itself can be a file that names any repository of the
# host's: there is a copy where that one names this folder in turn.
#   It can exchange a name for a link at any moment, too, and back again, also while cp
# reads, and macOS's cp follows even the very file it was given then. So all that is
# copied goes one way, haul(), folder by folder. That rests on this: whoever puts another
# thing in the place of a name, or takes one away, renews the change time of the folder
# that has the name, and nobody can set that time. A folder is entered, asks where it is
# by going up from there, which nobody can turn, and is held open; before its files are
# copied and after, it is asked for its change time, itself and not by its path. Where
# that is the same, each name was one thing all the while. Where it is not, what came is
# removed, and that folder is copied once more, by itself. One that is never quiet is
# left out, with a WARNING; of objects/ git hands over what is wanted then; and where there
# is no copy without it (the settings, refs, index), there is none. Until the script ends
# well all this lies in folders with mode 700 that nobody has been told of, and they go
# with it.
#   The check needs a disk that gives a change after the question another time than one
# before it. macOS's does. Linux goes by a tick of some milliseconds, so there is a
# pause after the question, and a longer one where a disk keeps whole seconds, or stat
# shows no others. Both times come from the one disk, so its clock may differ from this
# machine's.
#   git reads what was copied, in a stand-in for the git directory with settings written
# here, as in copy-judge.sh. Two things are read in place: the original's settings, with
# what they include, for the user's own; and objects that lie elsewhere
# (objects/info/alternates, or a link) or are never quiet, of which git hands over what the
# copied branches and tags name, and no others.
#
# ── WHAT IS LEFT OUT, OR DIFFERENT ───────────────────────────────────────────
#   - In ignored folders: every repository and linked worktree, pipes, sockets and
#     devices, which would hold a set back for good, and what may not be read.
#   - An ignored file that the default branch does not ignore, or has itself, also where a
#     sparse checkout leaves the branch's out.
#   - All ignored files, where git cannot tell them from tracked ones: see ignored().
#   - The files of a folder that somebody kept changing; what is in its folders comes.
#     And a folder that went, or is away each time it is looked for, with all that is in
#     it. For ignored files, hooks and git-crypt that is said.
#   - Every folder is made anew. One that is ignored, or has ignored files in it, has the
#     original's mode (its owner can always write into the second kind); any other that is
#     git's has the mode git gives it. None has the original's date, extended attributes,
#     flags or access list. Where the original's has such a list, the copy's gives rights to
#     its owner alone: with a list, the mode does not say who may do what. Files keep what
#     `cp -p` keeps.
#   - Of two names that the copy's disk takes for one, as macOS's do with x and X, the
#     second. So nothing gets into its .git or .ai-containers by another spelling.
#   - A submodule whose commit the original does not have, and an LFS object
#     likewise (its file is a pointer then); the remote has both.
#   - The original's notes, its refs/replace/*, which make `git log` say something
#     else there, and the branches of other remotes than origin.
#   - core.excludesFile: its lines go to info/exclude, where copy-judge.sh sees them.
#     It counts where .git/config itself names it and it lies in the original.
#   - lfs.storage: LFS objects come from .git/lfs alone, and the copy's lie there.
#   - The refs are files, also where the original has them in a reftable, which the
#     git of older images cannot read.
#   - Whatever else is in .git: rerere's record, git-annex's and git-svn's folders.
#   - Any other setting that names a file by an absolute path keeps naming it, also
#     one in the original (core.hooksPath, say). In the container nothing is there.
#   - A tracked file is as git has it, a link by an absolute path among them.
#   - No file is locked (macOS's uchg and uappnd) or has an access list of macOS's, which
#     can say the same, or nobody could remove the copy. So on macOS a file that a list
#     keeps somebody from reading can be read by whom its mode lets, where the folders
#     above it let him through.
set -uo pipefail
unset CDPATH                       # a relative cd follows it, and prints the folder
# A container can have put anything into the original, and a relative path leads into the
# folder this was started in, which may be that. So no program comes from there, and no
# temporary file lies there. Before anything is run, and before the version of bash is
# asked for: for any bash.
FROM=""
for arg in "$@"; do case "$arg" in -*) ;; *) FROM="$(cd -P -- "$arg" 2>/dev/null && pwd -P)"; break ;; esac; done
apart() {  # <folder>, in a process of its own: goes there; 1 where it is not there, or as above
  local way
  [[ "$1" == /* ]] && cd -P -- "$1" 2>/dev/null || return 1
  way="$PWD"
  while [[ -n "$way" ]]; do [[ -z "$FROM" || ! "$way" -ef "$FROM" ]] || return 1; way="${way%/*}"; done
}
[[ -z "${TMPDIR:-}" ]] || ( apart "$TMPDIR" ) || export TMPDIR=/tmp
PATH="$(set -f; IFS=: kept=""; for entry in $PATH; do ! apart "$entry" || kept+=":$entry"; done; printf '%s' "${kept#:}")"

# shellcheck source=sandbox-common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/sandbox-common.sh"
shopt -s nullglob dotglob
exec </dev/null                    # nothing here may wait for the caller's input

usage() {
  cat <<'USAGE'
Usage: copy-make.sh <original> <dest> [--no-ignored]

Makes <dest>, a separate copy of the git repository <original>, without the
network. <dest> must not be there yet; the folder it goes into must.

  --no-ignored   leaves out the files that git ignores

Exit status: 0  the copy stands
             1  it could not be made: ERROR: on stderr, and <dest> is gone again
             3  nothing to copy; one word on stdout says why:
                  not-git    <original> is no git repository
                  not-top    it is a folder inside one, or a bare one
                  no-origin  it has no remote named origin
What a copy had to do without, a NOTE: or WARNING: on stderr says.
USAGE
}

# ── Messages, and the end ────────────────────────────────────────────────────

TMP="" ERR="" DEST="" MADE="" WORKER="" OWNER="$BASHPID"
say() { printf '%s: %s\n' "$1" "$2" >&2; }                # ERROR|WARNING|NOTE <text>
die() { say ERROR "$1"; exit 1; }
# reason: what the last command left in $ERR: what git gave up at, else the first
# line.
reason() {
  local line first=""
  while IFS= read -r line; do
    [[ "$line" != 'fatal: '* ]] || { first="$line"; break; }
    first="${first:-$line}"
  done < "$ERR"
  _ac_term "${first:-it failed, and did not say why}"
}
and_more() {  # <the first of them> <how many>
  _ac_term "$1"
  (( $2 < 2 )) || printf ' and %s more' "$(( $2 - 1 ))"
}
# unlock <path>: takes off what cp takes along and nobody could remove: macOS's locks, and
# its access lists, which can deny it. Only a find that knows such lists knows -acl. Not
# through links, as chmod -R -N would: what they lead to is not the copy's.
unlock() {
  ! command -v chflags >/dev/null 2>&1 || chflags -R nouchg,nouappnd "$1"
  /usr/bin/find "$1" -acl ! -type l -exec /bin/chmod -N {} +
} 2>/dev/null
remove() {  # <path>, which may hold locked files, or folders that nobody may write to
  rm -rf -- "${1:?}" 2>/dev/null && return 0
  unlock "${1:?}"
  [[ -L "$1" ]] || chmod -R u+rwX "${1:?}" 2>/dev/null     # GNU's would follow a link
  rm -rf -- "${1:?}"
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
  local rc=$?
  [[ "$BASHPID" == "$OWNER" ]] || return
  trap '' INT TERM HUP
  set +m
  [[ "$rc" == 0 || -z "$WORKER" ]] || end_worker
  if [[ -n "$MADE" && "$rc" != 0 ]] && ! remove "$DEST"; then
    say ERROR "half a copy is left, which could not be removed: $(_ac_term "$DEST")"
  fi
  [[ -z "$TMP" ]] || remove "$TMP"
}
stoppable() { trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM; }
trap leave EXIT
stoppable

# ── Paths ────────────────────────────────────────────────────────────────────

# physical <folder> <variable>: its path without links; 1 where it cannot be
# entered. The dot keeps a newline at the end of a name.
physical() {
  local -n _ph_out="$2"
  _ph_out="$(cd -P -- "$1" 2>/dev/null && pwd -P && printf .)" || return 1
  _ph_out="${_ph_out%$'\n'.}"
}
# ups <path in the copy> <variable>: the way from that folder up to the copy's top.
ups() {
  local -n _up_out="$2"
  local _up_rest="$1/"
  _up_out=""
  while [[ -n "${_up_rest%/}" ]]; do _up_out+=../; _up_rest="${_up_rest#*/}"; done
}
# way_from <folder> <path> <variable>: the way from the folder to the path, where the
# path leads through it; 1 where it does not. The file system compares, not the text:
# on macOS /Users/x, /users/X and /System/Volumes/Data/Users/x are one folder.
way_from() {
  local -n _wf_out="$3"
  local _wf_way="$2" _wf_rest=""
  while [[ -n "$_wf_way" ]]; do
    if [[ "$_wf_way" -ef "$1" ]]; then _wf_out="$_wf_rest"; return 0; fi
    _wf_rest="/${_wf_way##*/}$_wf_rest"; _wf_way="${_wf_way%/*}"
  done
  return 1
}
# relink <path in the copy>: a link that leads into the original by an absolute path
# leads to the same place in the copy from now on. On the host it would lead whoever
# edits the copy into the original. Where the way itself does not go through the
# original, or goes back up, the folder it comes to counts, the last that is there.
relink() {
  local to way real="" missing="" rest="" up="" closed=""
  to="$(readlink "$DEST/$1" && printf .)" || return 0
  to="${to%$'\n'.}"
  [[ "$to" == /* ]] || return 0
  if [[ "$to/" == */../* ]] || ! way_from "$ORIGINAL" "$to" rest; then
    way="$to"
    until physical "${way:-/}" real; do missing="/${way##*/}$missing"; way="${way%/*}"; done
    way_from "$ORIGINAL" "$real" rest || return 0
    rest+="$missing"
  fi
  [[ "$1" != */* ]] || ups "${1%/*}" up
  to="$up${rest#/}"
  way="$DEST/$1"; way="${way%/*}"
  [[ -w "$way" ]] || { closed=1; chmod u+w "$way" 2>"$ERR"; }
  { rm -f -- "${DEST:?}/${1:?}" && ln -s -- "${to:-.}" "$DEST/$1"; } 2>"$ERR" || die "a link into the original cannot be changed: $(reason)"
  [[ -z "$closed" ]] || chmod u-w "$way"
}

# ── cp ───────────────────────────────────────────────────────────────────────

# copier <file>: sets CP to the cp that lets a copy share its blocks with the file
# where the disk can: with GNU's flag, with macOS's, or with none. And FOLDS, where the
# copy's disk, or that of $TMP, takes x and X for one name, and the file's does not.
CP=(cp) FOLDS=""
copier() {
  local flag
  for flag in --reflink=auto -c; do
    cp "$flag" "$1" "$DEST/probe" 2>/dev/null && { CP=(cp "$flag"); break; }
  done
  : > "$DEST/probe"; : > "$TMP/probe"
  [[ "$1" -ef "${1%/*}/CONFIG" && "$ORIGINAL/.git" -ef "$ORIGINAL/.GIT" ]] || [[ ! -e "$DEST/PROBE" && ! -e "$TMP/PROBE" ]] || FOLDS=1
  rm -f "${DEST:?}/probe"
}
# cpy <arguments of cp>: keeps modes and times. What it says is read here, so in C. One
# that was ended gets a word of its own.
cpy() {
  local rc=0
  { LC_ALL=C "${CP[@]}" -p "$@" 2>"$ERR"; } 2>/dev/null || rc=$?       # bash tells of one that was ended
  (( rc <= 128 )) || printf 'cp: it was ended by a signal\n' >> "$ERR"
  return "$rc"
}
# complaints: reads what a cp that failed left in $ERR. The first that may not be read goes
# into unread, and anything else into fatal: `again` where a file went or was exchanged
# meanwhile, which may be better next time. A message begins with `cp: ` and can have
# several lines, as a name can. No message at all is no good news either.
complaints() {
  local line text=""
  while IFS= read -r line; do
    if [[ "$line" == 'cp: '* && -n "$text" ]]; then complaint "$text"; text=""; fi
    text+="${text:+$'\n'}$line"
  done < "$ERR"
  complaint "${text:-it failed, and did not say why}"
}
complaint() {  # <message>, which some versions of uutils' cp end with the system's number
  case "${1%' (os error '*')'}" in
    *'No such file or directory'|*' (not copied).'|*'replaced while being copied') fatal="${fatal:-again}" ;;
    *'Permission denied'|*'Operation not permitted') unread="${unread:-$1}" ;;
    *) [[ -n "$fatal" && "$fatal" != again ]] || fatal="$1" ;;
  esac
}

# ── What is read in the original ─────────────────────────────────────────────

# hold <folder> <variable>: sets it to a name for this very folder, whatever comes to its path
# later: on Linux that of a descriptor, on macOS one by its number, for there -ef takes what
# is in /dev/fd for something else. The path itself where the disk has no such name.
hold() {
  local -n _ho_out="$2"
  local _ho_fd
  { exec {_ho_fd}<"$1"; } 2>/dev/null || return 1
  _ho_out="/dev/fd/$_ho_fd"
  if [[ "$OSTYPE" == darwin* ]]; then
    if [[ "${STAT[1]}" == -c ]]; then _ho_out="/.vol/$("${STAT[0]}" -c %d/%i - <&"$_ho_fd")"; else _ho_out="/.vol/$("${STAT[0]}" -f %d/%i <&"$_ho_fd")"; fi 2>/dev/null
  fi
  # Not compared with the path: that can lead elsewhere at this moment.
  [[ -d "$_ho_out" && "$_ho_out" != /.vol/ ]] || _ho_out="$1"
}
# here_in <folder>…: whether the working directory is one of them or lies in one. By
# going up, since $PWD and pwd -P go by the path, and that may lead elsewhere by now. The
# folders are ones that hold() named, or a container could turn their paths.
here_in() {
  local up=. place
  while :; do
    for place in "$@"; do [[ ! "$up" -ef "$place" ]] || return 0; done
    [[ ! "$up" -ef "$up/.." ]] || return 1
    up+=/..
  done
}
# enter <folder>: goes there, step by step where the path is longer than the system takes at
# once. Where that is has to be asked then: see here_in().
enter() {
  local rest="${1#/}/"
  ! cd -P -- "$1" 2>/dev/null || return 0
  cd / || return 1
  while [[ -n "$rest" ]]; do cd -P -- "./${rest%%/*}" 2>/dev/null || return 1; rest="${rest#*/}"; done
}
# What is to be copied: a job is a folder in the original and its place, with some names in
# it and what they are called there, or without any for all that is in it (JOB_COUNT -1). Its
# files are copied, links as links; each of its folders is a job of its own (-2).
JOB_AT=() JOB_TO=() JOB_TRY=() JOB_FROM=() JOB_COUNT=() NAMES=() AS=()
no_jobs() { JOB_AT=() JOB_TO=() JOB_TRY=() JOB_FROM=() JOB_COUNT=() NAMES=() AS=() ROOT_AT=() ROOT_TO=() FOLDERS=(); }
job() {  # <folder> <place> [<name> <its name there>]…; with / for the second, which no name can be: a pattern
  JOB_AT+=("$1") JOB_TO+=("$2") JOB_TRY+=(0)
  shift 2
  (( $# > 0 )) || { JOB_FROM+=(0) JOB_COUNT+=(-1); return; }
  JOB_FROM+=("${#NAMES[@]}") JOB_COUNT+=("$(( $# / 2 ))")
  while (( $# > 0 )); do NAMES+=("$1") AS+=("$2"); shift 2; done
}
# haul: does all jobs, eight at a time, and those that come up on the way. What the
# callers set:
#   WITHIN   the folders that count, one of which a job's has to lie in;
#   TRIES    how often a folder is copied that somebody changes meanwhile;
#   HOLES    set for ignored files: a repository in there stays out;
#   FOLDERS  the names (by number) that git listed as whole folders;
#   AIMED    set by settle(), which sees to AWAY: names are not in OUT as well;
#   SKIP     a function that says of a place whether nothing goes there.
# And what it adds to:
#   STILL    folders that were never quiet;      OUT    folders that lie elsewhere;
#   SAME     what found its place taken;         ODD    pipes and devices;
#   AWAY     names (by number) that are not there, also those of such folders;
#   WENT     folders that were seen, or are in FOLDERS, and were away when their turn came;
#   REPOS    the places of the repositories;     unread the first that could not be read;
#   MODES    the folders of each mode, by their number in MADE_AT, for same_modes().
#
# A name goes only where nothing is yet, files before links, and a folder's own things
# before those of the folders in it, which are not looked at until it was quiet. For
# where the copy's disk takes two names for one, as macOS's do with x and X, a file of
# the second name would else be written through a link of the first.
WITHIN=() TRIES=8 HOLES="" FOLDERS=() AIMED="" SKIP="" STILL=() OUT=() SAME=() ODD=() AWAY=() WENT=() REPOS=() unread=""
declare -A MODES=()
MADE_AT=()
haul() {
  local w n i p at to record kind text fatal="" failed first=1 last
  local -a now=("${!JOB_AT[@]}") next=() pids=() places=() TWICE=()
  local -A twice=()
  while (( ${#now[@]} > 0 )); do
    places=() TWICE=() last=0
    for n in "${now[@]}"; do
      if (( JOB_TRY[n] == 0 )); then places+=("${JOB_TO[n]}"); elif (( JOB_TRY[n] > last )); then last="${JOB_TRY[n]}"; fi
    done
    if [[ -n "$first" ]]; then
      for (( i = 0; i < ${#places[@]}; i += 200 )); do mkdir -p -- "${places[@]:i:200}" 2>"$ERR" || return 1; done
    else new_folders "${places[@]}" || return 1; fi
    if (( ${#TWICE[@]} > 0 )); then
      next=("${now[@]}") now=()
      for p in "${TWICE[@]}"; do twice["/$p"]=1; done
      for n in "${next[@]}"; do
        if (( JOB_TRY[n] == 0 )) && [[ -n "${twice["/${JOB_TO[n]}"]:-}" ]]; then SAME+=("${JOB_AT[n]}"); else now+=("$n"); fi
      done
    fi
    (( last < 3 )) || sleep 0.1                            # whoever is at work may be done soon
    first="" next=() pids=() failed=""
    for (( w = 0; w < 8 && w < ${#now[@]}; w++ )); do carry "$w" > "$TMP/told.$w" & pids+=("$!"); done
    for p in "${pids[@]}"; do wait "$p" || failed=1; done
    for w in "${!pids[@]}"; do
      while IFS= read -r -d '' record; do
        kind="${record%% *}" text="${record#* }"; n="${text%% *}" text="${text#* }"
        at="${JOB_AT[n]}" to="${JOB_TO[n]}"
        case "$kind" in
          folder) next+=("${#JOB_AT[@]}"); job "$at/${text%/*}" "$to/${text#*/}"; JOB_COUNT[-1]=-2 ;;
          changed) JOB_TRY[n]=$(( JOB_TRY[n] + 1 )); next+=("$n") ;;
          still) STILL+=("$at") ;;
          mode) MODES[$text]+=" ${#MADE_AT[@]}"; MADE_AT+=("$to") ;;
          unread) unread="${unread:-$text}" ;;
          fatal) fatal="${fatal:-$text}" ;;
          odd) ODD+=("$at/$text") ;;
          same) SAME+=("$at/$text") ;;
          absent) AWAY+=("$text"); [[ -z "${FOLDERS[text]:-}" ]] || WENT+=("$at/${NAMES[text]}") ;;
          gone|out)
            rmdir "$to" 2>/dev/null
            for (( i = JOB_FROM[n]; i < JOB_FROM[n] + JOB_COUNT[n]; i++ )); do AWAY+=("$i"); done
            if [[ "$kind" == gone ]]; then ! seen "$n" || WENT+=("$at")
            else [[ -n "$AIMED" && "${JOB_COUNT[n]}" -ge 0 ]] || OUT+=("$at"); fi ;;
          repository) rmdir "$to" 2>/dev/null; REPOS+=("$to") ;;
          worktree) rmdir "$to" 2>/dev/null ;;
        esac
      done < "$TMP/told.$w"
    done
    [[ -z "$failed$fatal" ]] || { printf '%s\n' "${fatal:-a cp was ended}" > "$ERR"; return 1; }
    now=("${next[@]}")
  done
}
# new_folders <path>…, for haul(): makes them, whose parents are there. Those that are
# there already, or that are one folder with another of them, go into TWICE.
new_folders() {
  local i p
  local -a new=() some=()
  for p in "$@"; do if [[ -e "$p" || -L "$p" ]]; then TWICE+=("$p"); else new+=("$p"); fi; done
  for (( i = 0; i < ${#new[@]}; i += 200 )); do
    some=("${new[@]:i:200}")
    ! mkdir -- "${some[@]}" 2>"$ERR" || continue
    rmdir -- "${some[@]}" 2>/dev/null
    for p in "${some[@]}"; do
      if [[ -e "$p" ]]; then TWICE+=("$p"); else mkdir -- "$p" 2>"$ERR" || return 1; fi
    done
  done
}
# same_modes [open]: gives the folders that haul() made the modes of the original's. Last, for
# nobody could put anything into some of them then. With `open` before git writes among them:
# those that their owner may not write to stay so for him, and go to CLOSED, for closed().
CLOSED=()
same_modes() {
  local i mode
  local -a those=()
  for mode in "${!MODES[@]}"; do
    those=(); for i in ${MODES[$mode]}; do those+=("${MADE_AT[i]}"); done
    if [[ -n "${1:-}" ]] && (( (8#$mode & 8#700) != 8#700 )); then
      for i in "${those[@]}"; do CLOSED+=("$mode" "$i"); done
      printf -v mode '%o' "$(( 8#$mode | 8#700 ))"
    fi
    for (( i = 0; i < ${#those[@]}; i += 200 )); do chmod "$mode" "${those[@]:i:200}" 2>/dev/null; done
  done
  no_modes
}
# closed: gives those of CLOSED their modes. git has written since, and can have put a link of
# the branch's, which leads anywhere, or a file in the place of one, or on the way to it. So
# each step of its path has to be a folder.
closed() {
  local i way rest
  no_modes
  for (( i = 0; i < ${#CLOSED[@]}; i += 2 )); do
    way="$DEST" rest="${CLOSED[i + 1]#"$DEST/"}/"
    while [[ -n "$rest" ]]; do
      way+="/${rest%%/*}" rest="${rest#*/}"
      [[ -d "$way" && ! -L "$way" ]] || continue 2
    done
    MODES[${CLOSED[i]}]+=" ${#MADE_AT[@]}"; MADE_AT+=("$way")
  done
  CLOSED=()
  same_modes
}
no_modes() { MODES=() MADE_AT=(); }
# carry <number>, for haul(), in a process of its own: each eighth of the jobs in now.
# They are held 32 at a time, since asking takes a process; one that was not quiet
# before is held alone, so that it need not be quiet for long.
carry() {
  local i j fd ERR="$TMP/err.$1"
  local -a held=() mine=()
  for (( i = $1; i < ${#now[@]}; i += 8 )); do
    j="${now[i]}"
    if ! enter "${JOB_AT[j]}"; then
      if [[ -d "${JOB_AT[j]}" ]]; then tell unread "$j" "${JOB_AT[j]}: it may not be entered"
      elif was_there "$j"; then tell changed "$j"
      elif [[ -L "${JOB_AT[j]}" || -L "${JOB_AT[j]%/*}" ]]; then tell out "$j"     # and there is nothing
      else tell gone "$j"; fi
      continue
    fi
    here_in "${WITHIN[@]}" || { if was_there "$j"; then tell changed "$j"; else tell out "$j"; fi; continue; }
    if ! { exec {fd}<.; } 2>/dev/null; then tell unread "$j" "${JOB_AT[j]}: it may not be read"; continue; fi
    (( JOB_TRY[j] == 0 )) || carry_held
    held+=("$fd") mine+=("$j")
    (( ${#held[@]} < 32 && JOB_TRY[j] == 0 )) || carry_held
  done
  carry_held
}
# seen <job>: whether it was a folder just now: when the one it is in was quiet, or when git
# named ignored files in it.
seen() { [[ "${JOB_COUNT[$1]}" == -2 || ( -n "$HOLES" && "${JOB_COUNT[$1]}" -ge 0 ) ]]; }
# was_there <job>, for carry(): whether it was seen, and has tries left. One that npm
# replaces is away for a moment.
was_there() { seen "$1" && (( JOB_TRY[$1] + 1 < TRIES )); }
tell() { printf '%s %s %s\0' "$1" "$2" "${3:-}"; }        # <what> <job> [<more>], for haul()
# ask <descriptor>…: a line for each open folder: its number and change time, and a mode,
# which macOS's /dev/fd makes up. Nothing where one of them did not answer. There one is
# forgotten now and then while many ask, so it is asked again; one alone is asked as the
# input of stat there, which does without /dev/fd. Elsewhere it is not: for that, uutils'
# stat looks up the folder's path, and answers for something else where that is too long.
STAT=(stat -f '%i %Fc %Lp') probe="$(stat -c '%i %.9Z %a' / 2>/dev/null)"
if [[ -n "$probe" ]]; then
  STAT=(stat -c '%i %.9Z %a')
  # uutils' stat 0.2.2, Ubuntu 25.10's, leaves out the fraction of the time. GNU's is beside
  # it there. Where it is not, carry_held() waits for the next second.
  [[ "$probe" == *.* || "$(gnustat -c '%i %.9Z %a' / 2>/dev/null)" != *.* ]] || STAT[0]=gnustat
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
  done < <(LC_ALL=C "${list[@]}" -- "$@" 2>/dev/null)
}
# owners <mode> <variable>: what of a mode is its owner's.
owners() { printf -v "$2" '%o' "$(( 8#$1 & 8#7700 ))"; }
# carry_held, for carry(): copies the jobs of mine, whose folders are held, and empties
# both. Entering a folder for the second time it is held anew: the last question goes to
# the one that was copied from, and its number and time have to be those of the first.
carry_held() {
  local k j fd p unread fatal quiet last
  local -a before=() after=() again=() did=() from=() told=() since=() unreads=() fatals=() paths=()
  local -A modes=()
  (( ${#held[@]} > 0 )) || return 0
  mapfile -t before < <(ask "${held[@]}")
  [[ "$OSTYPE" == darwin* ]] || sleep 0.012
  [[ "${before[*]}" == *.* && "${before[*]}" != *.000000000\ * ]] || sleep 1.1
  for j in "${mine[@]}"; do
    unread="" fatal="" from+=("${#did[@]}") since+=("${#told[@]}")
    if { enter "${JOB_AT[j]}" && exec {fd}<.; } 2>/dev/null; then carry_one "$j"
    else fatal=again; exec {fd}</dev/null; fi
    again+=("$fd") fatals+=("$fatal") unreads+=("$unread")
  done
  from+=("${#did[@]}") since+=("${#told[@]}")
  mapfile -t after < <(ask "${again[@]}")
  # On macOS by their paths, so a mode counts only for the folder that has the number and the
  # time; and for one whose path is too long nobody says whether it has an access list.
  if [[ "$OSTYPE" == darwin* ]]; then
    for j in "${mine[@]}"; do paths+=("${JOB_AT[j]}/."); done
    while read -r p fd k; do modes["$p $fd"]="$k"; done < <("${STAT[@]}" "${paths[@]}" 2>/dev/null)
  else
    paths=("${again[@]/#//dev/fd/}")
    for p in "${after[@]}"; do modes["${p% *}"]="${p##* }"; done
  fi
  no_list "${paths[@]}"
  for k in "${!mine[@]}"; do
    j="${mine[k]}" fatal="${fatals[k]}" quiet="" last=""
    [[ -z "${before[k]:-}" || "${before[k]}" != "${after[k]:-}" || "$fatal" == again ]] || quiet=1
    if [[ -n "$fatal" && ( -n "$quiet" || "$fatal" == *'No space left'* || "$fatal" == *quota* ) ]]; then
      tell fatal "$j" "in ${JOB_AT[j]}: ${fatal#cp: }"; exit 1
    fi
    if [[ -z "$quiet" ]]; then
      undo "${JOB_TO[j]}" "${did[@]:from[k]:from[k + 1] - from[k]}" \
        || { tell fatal "$j" "in ${JOB_AT[j]}: what came while it changed cannot be taken away again"; exit 1; }
      if (( JOB_TRY[j] + 1 < TRIES )); then tell changed "$j"; else last=1; tell still "$j"; fi
    elif [[ -n "${unreads[k]}" ]]; then tell unread "$j" "in ${JOB_AT[j]}: ${unreads[k]#cp: }"; fi
    # Of one that is given up as well: nothing will be put in the places of its folders.
    [[ -z "$quiet$last" ]] || for p in "${told[@]:since[k]:since[k + 1] - since[k]}"; do tell "${p%% *}" "$j" "${p#* }"; done
    if [[ -n "$quiet" && ( "${JOB_COUNT[j]}" -lt 0 || ( -n "$HOLES" && "${JOB_TO[j]}" != "$DEST" ) ) ]]; then
      p="${modes["${after[k]% *}"]:-}"
      [[ -n "$p" ]] || { p="$(ask "${again[k]}")"; p="${p##* }"; }      # too long a path
      [[ -z "$p" || -n "${PLAIN["${after[k]%% *}"]:-}" ]] || owners "$p" p
      # git has to write its own files into one that holds some of the ignored ones alone.
      # Not the copy's top folder: that stays closed until the script is done.
      [[ -z "$p" || "${JOB_COUNT[j]}" -lt 0 ]] || printf -v p '%o' "$(( 8#$p | 8#700 ))"
      [[ -z "$p" ]] || tell mode "$j" "$p"
    fi
    for fd in "${held[k]}" "${again[k]}"; do exec {fd}<&-; done
  done
  held=() mine=()
}
undo() {  # <folder in the copy> <name>…; 1 where one of them stays
  local i p
  local -a names=("${@:2}") some=()
  for (( i = 0; i < ${#names[@]}; i += 200 )); do
    some=(); for p in "${names[@]:i:200}"; do some+=("${1:?}/${p:?}"); done
    rm -rf -- "${some[@]}" 2>/dev/null || for p in "${some[@]}"; do remove "$p" 2>/dev/null || return 1; done
  done
}
# carry_one <job>, for carry_held(), in the job's folder: copies its files. Adds to told
# what haul() is to know if the folder was quiet, and to did the names it made. Sets
# unread and fatal as complaints() does.
carry_one() {
  local i p name to="${JOB_TO[$1]}"
  local -a files=() links=() names=()
  local -A folded=()
  if (( JOB_COUNT[$1] < 0 )); then
    names=(*)
    if [[ -n "$HOLES" ]]; then
      for name in "${names[@]}"; do
        [[ "$name" == .[gG][iI][tT] ]] || continue
        if own_worktree "$name"; then told+=("worktree "); else told+=("repository "); fi
        return
      done
      if [[ -e HEAD && -d objects && -d refs ]]; then told+=("repository "); return; fi
    fi
    for name in "${names[@]}"; do carry_name "$name" "$name"; done
  else
    for (( i = JOB_FROM[$1]; i < JOB_FROM[$1] + JOB_COUNT[$1]; i++ )); do
      name="${NAMES[i]}"
      if [[ "${AS[i]}" == / ]]; then for p in $name; do carry_name "$p" "$p"; done
      elif [[ -e "./$name" || -L "./$name" ]]; then carry_name "$name" "${AS[i]}"
      else told+=("absent $i"); fi
    done
  fi
  (( ${#files[@]} == 0 )) || carry_files "${files[@]}"
  (( ${#links[@]} == 0 )) || carry_files "${links[@]}"
}
carry_name() {  # <name> <its name there>, for carry_one()
  [[ -z "$SKIP" ]] || ! "$SKIP" "$to/$2" || return 0
  if [[ ! -L "./$1" && -d "./$1" ]]; then told+=("folder $1/$2"); return; fi
  if [[ ! -L "./$1" && ! -f "./$1" ]]; then told+=("odd $1"); return; fi
  if [[ -e "$to/$2" || -L "$to/$2" || -n "${folded["/${2,,}"]:-}" ]]; then told+=("same $1"); return; fi
  [[ -z "$FOLDS" ]] || folded["/${2,,}"]=1
  if [[ "$1" != "$2" ]]; then did+=("$2"); cpy -PR "./$1" "$to/$2" || complaints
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
    some=("${@:i:200}"); some=("${some[@]/#/./}")
    if (( $# <= 200 )); then cpy -PR "${some[@]}" "$to/" || complaints; return; fi
    k="${#pids[@]}"
    ERR="$err.$k" cpy -PR "${some[@]}" "$to/" & pids+=("$!")
    (( k == 7 || i + 200 > $# )) || continue
    for k in "${!pids[@]}"; do ERR="$err.$k"; wait "${pids[k]}" || complaints; done
    ERR="$err" pids=()
  done
}
# own_worktree <.git>: whether this is the file of a linked worktree of the repository
# itself, $common, which is known to stay there.
own_worktree() {
  local line=""
  [[ -f "$1" && ! -L "$1" ]] || return 1
  IFS= read -r line < "$1"
  line="${line#gitdir: }"; [[ "${line%/*}" -ef "$common/worktrees" ]]
}

# settle: sees to the links among what haul() brought to the places of ROOT_TO, from
# ROOT_AT: what one leads to is brought in its place, or it goes, and is added to LOST.
# A link to a folder that it lies in, there or here, would go round for ever; and there
# is an end to how many are followed.
ROOT_AT=() ROOT_TO=() LOST=()
root() { ROOT_AT+=("$1") ROOT_TO+=("$2"); }                # <path> <place>
settle() {
  local link to from said name i round followed=0
  local -a links=() places=() text=()
  for (( round = 0; round < 10; round++ )); do
    places=(); for to in "${ROOT_TO[@]}"; do [[ ! -e "$to" && ! -L "$to" ]] || places+=("$to"); done
    (( ${#places[@]} > 0 )) || return 0
    mapfile -t -d '' links < <(find "${places[@]}" -type l -print0)
    (( ${#links[@]} > 0 )) || return 0
    JOB_AT=() JOB_TO=() JOB_TRY=() JOB_FROM=() JOB_COUNT=() NAMES=() AS=() text=()
    for link in "${links[@]}"; do
      [[ -L "$link" ]] || continue                         # one place can lie in another
      came_from "$link" from
      to="$(readlink "$link" && printf .)"; to="${to%$'\n'.}"; said="$to"
      [[ "$to" == /* ]] || to="${from%/*}/$to"
      while [[ "$to" == */ && "$to" != / ]]; do to="${to%/}"; done
      # Were the link still there, cp would write to where it leads.
      rm -f -- "${link:?}" 2>"$ERR" || return 1
      said="$from, a link to $said"
      if (( ++followed > 300 )) || goes_round "$to" "$link" "$from"; then LOST+=("$said"); continue; fi
      root "$to" "$link"
      from="${to%/*}" name="${to##*/}"
      if [[ -z "$name" || "$name" == . || "$name" == .. ]]; then from="$to" name=.; fi
      job "${from:-/}" "${link%/*}" "$name" "${link##*/}"
      text[${#NAMES[@]}]="$said"
    done
    AWAY=()
    AIMED=1 haul || return 1
    for i in "${AWAY[@]}"; do LOST+=("${text[i + 1]}"); done
  done
  for link in "${links[@]}"; do [[ ! -L "$link" ]] || { rm -f -- "${link:?}"; LOST+=("$link"); }; done
}
came_from() {  # <path in one of ROOT_TO> <variable>: where that is in the original
  local -n _cf_out="$2"
  local _cf_i _cf_long=0
  for _cf_i in "${!ROOT_TO[@]}"; do
    # Of two for the same place the later one: a link led to another link.
    [[ "$1/" == "${ROOT_TO[_cf_i]}"/* ]] && (( ${#ROOT_TO[_cf_i]} >= _cf_long )) || continue
    _cf_long=${#ROOT_TO[_cf_i]}; _cf_out="${ROOT_AT[_cf_i]}${1#"${ROOT_TO[_cf_i]}"}"
  done
}
goes_round() {  # <what a link leads to> <its place> <where it was>
  local place="$2" from rest
  ! way_from "$1" "${3%/*}" rest || return 0
  while [[ "$place" == */*/* ]]; do
    place="${place%/*}" from=""
    came_from "$place" from
    [[ -n "$from" ]] || return 1
    [[ ! "$1" -ef "$from" ]] || return 0
  done
  return 1
}
# git_haul: haul() and settle() for things of a git directory, which are said where they do
# not count. Status 1 where it failed. Nothing is no failure: not everything is there
# in every repository.
git_haul() {
  local HOLES=""
  local -a WITHIN=("${HELD[@]}")
  STILL=() OUT=() SAME=() ODD=() AWAY=() WENT=() LOST=() unread=""
  haul && settle || return 1
  [[ -z "$unread" ]] || { printf '%s\n' "$unread" > "$ERR"; return 1; }
  LOST+=("${OUT[@]}")
  left_out "it leads out of the original, nowhere, or round in a circle" "${LOST[@]}"
  left_out "it is no file, and git would wait for it" "${ODD[@]}"
  left_out "the copy's disk takes its name for another's" "${SAME[@]}"
}
# take <path> <place>: brings one thing of a git directory.
take() {
  local folder="${1%/*}"
  no_jobs
  job "${folder:-/}" "${2%/*}" "${1##*/}" "${2##*/}"; root "$1" "$2"
  git_haul && quiet
}
# quiet: 1 where STILL has anything, for what there is no copy without.
quiet() {
  (( ${#STILL[@]} == 0 )) || { printf 'somebody keeps changing %s; try again later\n' "${STILL[0]}" > "$ERR"; return 1; }
}
# restless: a WARNING for each of STILL, what is in its folders apart, and one for WENT. Not
# for refs/ and objects/, where git takes a folder away once it has packed what was in it.
restless() {
  local p
  for p in "${STILL[@]:0:20}"; do say WARNING "the files of a folder are not in the copy, since somebody kept changing it: $(_ac_term "$p")"; done
  (( ${#STILL[@]} <= 20 )) || say WARNING "and those of $(( ${#STILL[@]} - 20 )) more"
  (( ${#WENT[@]} == 0 )) || say WARNING "not in the copy, since they went while it was made: $(and_more "${WENT[0]}" "${#WENT[@]}")"
}
# left_out <why> [<path>]…: a WARNING for each, as far as anybody would read them.
left_out() {
  local why="$1" i; shift
  local -a those=("$@")
  for (( i = 0; i < $# && i < 20; i++ )); do say WARNING "not in the copy, since $why: $(_ac_term "${those[i]}")"; done
  (( $# <= 20 )) || say WARNING "and $(( $# - 20 )) more like it"
}
# BASES has the paths of the original and of the directory with its branches, where that
# lies elsewhere; HELD the same as hold() names them, and HERE the original alone.
BASES=() HELD=() HERE=""
# pointed <file> <folder> <variable>: the path a file of git's names, relative to the
# folder unless absolute. git writes one line.
pointed() {
  local -n _po_out="$3"
  _po_out="$(head -c 4200 "$1" 2>/dev/null && printf .)" || return 1
  _po_out="${_po_out%.}"; _po_out="${_po_out%%$'\n'*}"; _po_out="${_po_out#gitdir: }"
  [[ -n "$_po_out" ]] || return 1
  [[ "$_po_out" == /* ]] || _po_out="$2/$_po_out"
}

# ── git ──────────────────────────────────────────────────────────────────────

# there <folder> <arguments>: git in the original, which only reads. What is left for it
# is where things are, and the settings.
there() { LC_ALL=C git -C "$1" -c core.hooksPath=/dev/null -c core.fsmonitor=false "${@:2}"; }
# into <git directory> <checkout> <arguments>: git in the copy, or on a stand-in. It
# knows the settings that were written here, and no others. Its messages are read here,
# so they are in C; the rest of the locale is the user's, since the filters run in it.
into() {
  (
    unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/user" GIT_DEFAULT_REF_FORMAT=files COPY_MAKE_EMPTY="$TMP/empty"
    export LC_CTYPE="${LC_ALL:-${LC_CTYPE:-${LANG:-C}}}" LC_MESSAGES=C
    unset LC_ALL LANGUAGE
    exec git -C "$2" --git-dir="$1" --work-tree="$2" -c core.hooksPath=/dev/null -c core.fsmonitor=false "${@:3}"
  )
}
# records <array> <command>…: its output, split at NUL, goes into the array; 1 where
# it failed.
records() {
  local -n _re_out="$1"
  mapfile -t -d '' _re_out < <("${@:2}" 2>"$ERR"; printf 'status %s\0' "$?")
  [[ "${_re_out[-1]}" == 'status 0' ]] || return 1
  unset '_re_out[-1]'
}

# ── Settings ─────────────────────────────────────────────────────────────────

# setting <key> [<value>]: prints it as git writes it into a configuration file, with
# a header where it is not in SECTION, that of the setting before.
SECTION=""
setting() {
  local section="${1%%.*}" sub value="${2-}"
  if [[ "$1" == *.*.* ]]; then
    sub="${1#*.}"; sub="${sub%.*}"; sub="${sub//\\/\\\\}"
    section+=" \"${sub//\"/\\\"}\""
  fi
  [[ "$section" == "$SECTION" ]] || printf '[%s]\n' "$section"
  SECTION="$section"
  (( $# > 1 )) || { printf '\t%s\n' "${1##*.}"; return; }
  value="${value//\\/\\\\}"; value="${value//\"/\\\"}"; value="${value//$'\n'/\\n}"; value="${value//$'\t'/\\t}"
  [[ "$value" != [[:space:]]* && "$value" != *[[:space:]] && "$value" != *[\;\#$'\r']* ]] || value="\"$value\""
  printf '\t%s = %s\n' "${1##*.}" "$value"
}
entry() {  # <key, and after a newline its value, where it has one>: as git lists it
  if [[ "$1" == *$'\n'* ]]; then setting "${1%%$'\n'*}" "${1#*$'\n'}"; else setting "$1"; fi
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
# The settings of a repository are in two lists, of a scope and an entry each: OWN has
# those that stand in its own files, local or worktree, and those of the command line.
# ALL has for the original what its files include as well, and all of the user's.
#
# user_settings: prints the user's own, for a file that is git's global configuration
# in the copy. Taken from the original's list, since an includeIf can ask for its place.
user_settings() {
  local i
  SECTION=""
  for (( i = 0; i + 1 < ${#ALL[@]}; i += 2 )); do
    [[ "${ALL[i]}" != local && "${ALL[i]}" != worktree && "${ALL[i]}" != command ]] || continue
    withheld "${ALL[i + 1]%%$'\n'*}" || entry "${ALL[i + 1]}"
  done
}
# making: prints the copy's configuration while it is made. Of the repository's own settings
# only those count that run nothing and name no file: which files a sparse checkout has, and
# how lines end. A container can have written all of them, whatever file they stand in.
making() {
  local i key
  SECTION=""
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    key="${OWN[i + 1]%%$'\n'*}"
    case "${OWN[i]}:$key" in
      local:core.sparsecheckout|worktree:core.sparsecheckout|local:core.sparsecheckoutcone|worktree:core.sparsecheckoutcone) ;;
      local:core.autocrlf|worktree:core.autocrlf|local:core.eol|worktree:core.eol)
        [[ "${OWN[i + 1]#*$'\n'}" =~ ^([Tt]rue|[Ff]alse|[Ii]nput|[Yy]es|[Nn]o|[Oo]n|[Oo]ff|0|1|[Ll][Ff]|[Cc][Rr][Ll][Ff]|[Nn]ative)$ ]] || continue ;;
      command:*) ! withheld "$key" || continue ;;
      *) continue ;;
    esac
    entry "${OWN[i + 1]}"
  done
  # git-lfs asks a server that is not there, and leaves a pointer then.
  setting lfs.url file:///nonexistent/ai-containers; setting lfs.skipdownloaderrors true
  setting submodule.recurse false; setting core.splitindex false
}
# kept <branch, or nothing>: prints the copy's configuration for good: the repository's
# own, with its includes as they are written. Of the settings of branches only that
# branch's, which follows origin. Extensions say how a git directory is built, and the
# copy's is built anew, but for the objects. Sets USED, the submodules in use.
kept() {
  local i key
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    [[ "${OWN[i]}" == local || "${OWN[i]}" == worktree ]] || continue
    key="${OWN[i + 1]%%$'\n'*}"
    case "$key" in
      core.bare|core.worktree|core.filemode|core.symlinks|core.ignorecase|core.precomposeunicode) continue ;;
      core.excludesfile|lfs.storage) continue ;;
      extensions.objectformat|extensions.partialclone) ;;
      extensions.*) continue ;;
      branch.*.*) [[ -n "$1" && "${key%.*}" == "branch.$1" && "$key" != *.remote && "$key" != *.merge ]] || continue ;;
      submodule.*.url) key="${key#submodule.}"; USED["/${key%.url}"]=1 ;;
    esac
    entry "${OWN[i + 1]}"
  done
  [[ -z "$1" ]] || { setting "branch.$1.remote" origin; setting "branch.$1.merge" "refs/heads/$1"; }
}

# ── The objects ──────────────────────────────────────────────────────────────

# objects, for repository(): with $TMP/tips, the commits and tags whose history is wanted.
# Another git may pack the original's objects meanwhile: it takes a single file away
# once a pack has it. So the packs come last: what is no single file any more is in one.
# Where some lie elsewhere, in another repository or behind a link that leads out, what
# else is there is nobody's business: git hands over those that are wanted. So it does
# where a folder is never quiet.
objects() {
  local SKIP=unfinished_or_packed packs="$to/objects/pack" LENT
  local -a lent=()
  remove "$to/objects" 2>"$ERR" || return 1                # what `git init` made
  no_jobs; job "$common/objects" "$to/objects"; root "$common/objects" "$to/objects"
  git_haul || return 1
  if [[ -s "$to/objects/info/alternates" ]]; then
    mapfile -t lent < <(grep -v '^#' "$to/objects/info/alternates")
    say NOTE "the original takes objects from another repository; what its branches and tags need of them is in the copy: $(and_more "${lent[0]:-}" "${#lent[@]}")"
  fi
  LENT="${#LOST[@]}${#STILL[@]}${#SAME[@]}${#lent[@]}"
  if [[ "$LENT" == 0000 ]]; then
    SKIP=unfinished
    no_jobs; job "$common/objects/pack" "$packs"; root "$common/objects/pack" "$packs"
    TRIES=4 git_haul || return 1                           # they can be large
    LENT="${#LOST[@]}${#STILL[@]}${#SAME[@]}0"
  fi
  if [[ "$LENT" == 0000 ]]; then
    mkdir -p "$to"/objects/{info,pack} 2>"$ERR" || return 1
    rm -f "${to:?}"/objects/info/{alternates,http-alternates}
    same_modes
  else
    no_modes
    remove "$to/objects" 2>/dev/null
    mkdir "$to/objects" 2>"$ERR" || return 1
    { GIT_OBJECT_DIRECTORY="$common/objects" into "$to" "$to" pack-objects -q --revs --stdout --delta-base-offset < "$TMP/tips" \
        | into "$to" "$to" index-pack --stdin; } >/dev/null 2>"$ERR"
  fi
}
# What another git is still writing, or has locked.
unfinished() { case "${1##*/}" in tmp_*|.tmp-*|incoming-*|*.lock) ;; *) return 1 ;; esac; }
unfinished_or_packed() { [[ "$1" == "$packs" ]] || unfinished "$1"; }
locked() { [[ "$1" == *.lock ]]; }

# ── Files git ignores ────────────────────────────────────────────────────────

# mode_of <folder>: the mode for its copy, which has no access list.
mode_of() {
  local mode
  if [[ "${STAT[1]}" == -c ]]; then mode="$(stat -c %a -- "$1")"; else mode="$(stat -f %Lp -- "$1")"; fi
  no_list "$1/."; [[ -n "${PLAIN[*]}" ]] || owners "$mode" mode
  printf '%s\n' "$mode"
}
# ignored, for repository(): copies what git ignores in the checkout. git gets a copy of
# the index in the stand-in, also since it gives the shared part of one that is split a
# new date each time it reads it. For one that has whole folders in it, a sparse one, it
# gets the copy's objects as well, and never the original's: it would give the files of
# those folders' objects a new date. Where the objects were handed over, those that only a
# commit has which was not pushed are not among them. git says so and goes on as if that
# folder had no tracked files: one that matches a rule would count as ignored, and come
# with the user's changes. So no ignored file is taken then, and that is said.
ignored() {
  local i p inner="" HOLES=1
  local -a list=() names=() places=() whole=() WITHIN=("$HERE")
  local -A members=()
  (
    cd -P -- "$checkout" 2>/dev/null && here_in "$HERE" || exit 3
    GIT_OBJECT_DIRECTORY="$to/objects" into "$stand" . ls-files -o -i --exclude-standard --directory -z
  ) > "$TMP/list" 2>"$ERR"
  case "$?" in
    0) mapfile -t -d '' list < "$TMP/list" ;;
    3) left_out "it leads out of the original" "$checkout"; return ;;
    *) die "the ignored files cannot be listed: $(reason)" ;;
  esac
  if [[ "$(<"$ERR")" == *'error: Could not read '* ]]; then
    say WARNING "ignored files are not in the copy, since git cannot tell them from tracked ones here: what is tracked in a folder that the sparse checkout leaves out is on no branch of the remote's, or was never fetched: $(_ac_term "$checkout")"
    return
  fi
  no_jobs; STILL=() OUT=() SAME=() ODD=() AWAY=() WENT=() REPOS=() unread=""
  # By the folder they lie in. git can list a folder and then what is in it as well.
  for i in "${!list[@]}"; do
    p="${list[i]}"
    [[ ( -z "$inner" || "$p" != "$inner"* ) && ( -n "$in_copy" || "$p/" != .ai-containers/* ) ]] || continue
    [[ "$p" != */ ]] || inner="$p" whole[i]=1
    p="${p%/}"; list[i]="${p##*/}"
    p="${p%"${p##*/}"}"; p="${p%/}"
    [[ -n "${members["/$p"]:-}" ]] || places+=("$p")
    members["/$p"]+=" $i"
  done
  own_places
  for p in "${places[@]}"; do
    names=()
    for i in ${members["/$p"]}; do
      [[ -z "${whole[i]:-}" ]] || FOLDERS[${#NAMES[@]} + ${#names[@]} / 2]=1
      names+=("${list[i]}" "${list[i]}")
    done
    job "$checkout${p:+/$p}" "$folder${p:+/$p}" "${names[@]}"
  done
  haul || die "the ignored files cannot be copied: $(reason)"
  unlock "$folder"
  same_modes open
  [[ -z "$unread" ]] || say WARNING "ignored files that could not be read are not in the copy; the first: $(_ac_term "$unread")"
  restless
  left_out "it leads out of the original" "${OUT[@]}"
  left_out "the copy's disk takes its name for another's" "${SAME[@]}"
  if (( ${#REPOS[@]} > 0 )); then
    mapfile -t -d '' list < <(printf '%s\0' "${REPOS[@]#"$DEST/"}" | LC_ALL=C sort -z)
    say NOTE "not in the copy, since they are repositories of their own: $(and_more "${list[0]}" "${#list[@]}")"
  fi
  while IFS= read -r -d '' p; do relink "${in_copy:+$in_copy/}${p#./}"; done \
    < <(cd -- "$folder" && find . -path ./.git -prune -o -type l -lname '/*' -print0)
}
# own_places, for ignored(): makes the folders of places in the copy, and takes those out
# that are not theirs alone there: that lead into its .git or .ai-containers, or are one
# with another. See haul(): in one that two jobs share, a file could meet a link.
own_places() {
  local i p
  local -a some=() mine=() ids=()
  local -A seen=()
  for p in "${places[@]}"; do
    if [[ -n "$p" && ( "$folder/${p%%/*}" -ef "$folder/.git" || "$folder/${p%%/*}" -ef "$folder/.ai-containers" ) ]]; then SAME+=("$checkout/$p")
    else mine+=("$p"); fi
  done
  places=()
  for (( i = 0; i < ${#mine[@]}; i += 200 )); do
    some=(); for p in "${mine[@]:i:200}"; do some+=("$folder${p:+/$p}"); done
    mkdir -p -- "${some[@]}" 2>"$ERR" && mapfile -t -O "$i" ids < <("${STAT[@]}" "${some[@]}" 2>"$ERR") && (( ${#ids[@]} == i + ${#some[@]} )) \
      || die "the folders of the ignored files cannot be made: $(reason)"
  done
  for i in "${!mine[@]}"; do
    if [[ -n "${seen["${ids[i]%% *}"]:-}" ]]; then SAME+=("$checkout/${mine[i]}"); else seen["${ids[i]%% *}"]=1 places+=("${mine[i]}"); fi
  done
}
# left_behind, for repository(): takes away what came as ignored to the place of a file that
# the branch has, and that its sparse checkout leaves out. git writes no such file, so what
# is there would stay, as a change: a file, a folder in its place, or a link on the way to
# it. Newer gits take the mark (S) off a file that is there, unless they are told to expect
# that. Nothing is touched for a submodule (mode 160000), whose folder may be there.
left_behind() {
  local p way rest dir closed none=""
  local -a list=() those=() marks=(into "$to" "$folder" -c sparse.expectFilesOutsideOfPatterns=true ls-files)
  [[ -f "$to/info/sparse-checkout" ]] || return 0
  # There can be very many of them, so bash gets the paths alone, a newline in one as \001.
  "${marks[@]}" -s -t -z 2>"$ERR" | tr '\n\000' '\001\n' \
    | LC_ALL=C sed -n $'s/^S 1[^6][^\t]*\t//p' > "$TMP/list" || die "what the sparse checkout leaves out cannot be listed: $(reason)"
  mapfile -t list < "$TMP/list"
  for p in "${list[@]}"; do
    [[ -z "$none" || "$p" != "$none"/* ]] || continue      # nothing is there, up to that folder
    p="${p//$'\001'/$'\n'}" way="" rest="$p/"
    while [[ -n "$rest" ]]; do
      way+="${way:+/}${rest%%/*}"; rest="${rest#*/}"
      if [[ -L "$folder/$way" || ( -z "$rest" && -e "$folder/$way" ) ]]; then
        # Where the disk takes A for a, a link A of the branch's own can be on the way of a/x.
        [[ -z "$rest" || $'\n'"$("${marks[@]}" -t -- ":(top,literal,icase)$way" 2>/dev/null)" != *$'\nH '* ]] || { none="$way"; break; }
        those+=("$way"); dir="$folder/$way"; dir="${dir%/*}" closed=""
        [[ -w "$dir" ]] || { closed="$dir"; chmod u+w "$dir" 2>/dev/null; }
        remove "$folder/$way" 2>"$ERR" || die "what the copy's branch has itself cannot be removed: $(reason)"
        while [[ "$dir" != "$folder" ]] && rmdir -- "$dir" 2>/dev/null; do dir="${dir%/*}"; done
        [[ -z "$closed" ]] || chmod u-w "$closed" 2>/dev/null
      elif [[ -d "$folder/$way" ]]; then continue; fi
      none="$way"; break
    done
  done
  (( ${#those[@]} == 0 )) || say NOTE "not in the copy, since its branch has files of its own there, which its sparse checkout leaves out: $(and_more "${in_copy:+$in_copy/}${those[0]}" "${#those[@]}")"
}
# not_ignored <git directory in the copy> <folder>: takes away what came because the
# original ignores it, and the default branch does not: there it would be work.
not_ignored() {
  local i p
  local -a list=() some=()
  records list into "$1" "$2" ls-files -o --exclude-standard --directory --no-empty-directory -z || die "the ignored files cannot be compared with the copy's rules: $(reason)"
  # git clean cannot empty a folder that nobody may write to. No links: GNU's chmod
  # follows one that it is given by name.
  for p in "${list[@]}"; do [[ "$p" != */ || -L "$2/${p%/}" ]] || some+=("$2/${p%/}"); done
  for (( i = 0; i < ${#some[@]}; i += 200 )); do chmod -R u+rwX "${some[@]:i:200}" 2>/dev/null; done
  into "$1" "$2" clean -ffdq >/dev/null 2>"$ERR" || die "what the copy's branch does not ignore cannot be removed: $(reason)"
  (( ${#list[@]} == 0 )) || say NOTE "not in the copy, since its branch does not ignore them: $(and_more "${list[0]}" "${#list[@]}")"
}

# ── The files, and the filters ───────────────────────────────────────────────

# outside <path>: whether something is there, and neither it nor what it leads to lies in the
# original, in its git directories or in the copy.
outside() {
  local path="$1" real="" rest="" to place i
  for (( i = 0; i < 20; i++ )); do
    physical "${path%/*}/" real || return 1
    path="${real%/}/${path##*/}"
    for place in "${BASES[@]}" "$DEST"; do ! way_from "$place" "$path" rest || return 1; done
    [[ -e "$path" ]] || return 1
    [[ -L "$path" ]] || return 0
    to="$(readlink "$path" && printf .)"; to="${to%$'\n'.}"
    [[ "$to" == /* ]] || to="${path%/*}/$to"
    path="$to"
  done
  return 1
}
# written <filter> <its smudge> <its process>: whether these are the texts that a program
# writes there itself: `git lfs install`, with --skip-smudge or without, and git-crypt's init
# and unlock, with a key's name or without. Sets PROGRAM, and SMUDGE and PROCESS to the same
# as it stands here: what runs is never a text of the repository's. git-crypt writes its own
# path, which does not count: the one in the user's PATH does.
written() {
  local key head tail
  PROGRAM="" SMUDGE="" PROCESS=""
  case "$1" in
    lfs)
      PROGRAM=git-lfs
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
      SMUDGE="git-crypt smudge${key:+ --key-name=$key}" ;;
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
shown() { _ac_term "${1:0:300}"; (( ${#1} <= 300 )) || printf '…'; }      # <command>, for a message
# in_repository <path>, for names_inside(): whether the original's checkout has that, or the
# commit that is checked out here.
in_repository() { [[ -n "$checkout" && -e "$checkout/$1" ]] || into "$to" "$folder" cat-file -e "HEAD:$1" 2>/dev/null; }
# What goes before a command of the user's own: it starts in an empty folder, and that is the
# checkout as far as git tells it. So it comes to nothing in the copy by a name, whatever the
# shell and the disk make of that; nor do programs that look in the folder they are in, as
# npx, make and python -m do. The copy's git directory it knows, for the settings and keys.
ASIDE='cd "$COPY_MAKE_EMPTY" && export GIT_WORK_TREE="$PWD" && unset OLDPWD GIT_PREFIX COPY_MAKE_EMPTY || exit 1; '
# allowed_filters, for files(): prints the filters that may run, as settings. Nothing that
# the repository's own settings name does, whatever file they stand in: a container can have
# written that, also .git/config, where the repository was made in a session or was not
# protected. Where they have what git-lfs or git-crypt writes itself, that text of ours
# counts. Any other of theirs is passed over, and the user's own filter of that name applies,
# unless its command names something in the repository. An empty text runs nothing, so it
# does switch the user's off. Sets LEFT, with the reason, for those that do not run.
allowed_filters() {
  local i key name path smudge process required WORD PROGRAM SMUDGE PROCESS
  local -A own=() known=()
  for (( i = 0; i + 1 < ${#ALL[@]}; i += 2 )); do
    [[ "${ALL[i]}" == local || "${ALL[i]}" == worktree ]] || continue
    key="${ALL[i + 1]%%$'\n'*}"
    case "$key" in filter.*.smudge|filter.*.process) ;; *) continue ;; esac
    if [[ "${ALL[i + 1]}" == *$'\n'* ]]; then own["$key"]="${ALL[i + 1]#*$'\n'}"; else own["$key"]=""; fi
    name="${key#filter.}"; known["/${name%.*}"]=1
  done
  for key in "${!USERS[@]}"; do
    case "$key" in filter.*.smudge|filter.*.process) name="${key#filter.}"; known["/${name%.*}"]=1 ;; esac
  done
  SECTION=""
  for name in "${!known[@]}"; do
    name="${name#/}" key="filter.$name"
    smudge="${own["$key.smudge"]:-}" process="${own["$key.process"]:-}"
    if [[ -n "$smudge$process" ]]; then
      if ! written "$name" "$smudge" "$process"; then
        LEFT["/$name"]="the repository's own settings name its program, and a container can have written them: $(shown "${process:-$smudge}"). Read that first: set in your global git configuration, as filter.$(_ac_term "$name").$([[ -n "$process" ]] && printf process || printf smudge), it runs for every repository that asks for a filter of this name"
      elif path="$(type -P "$PROGRAM")" && outside "$path"; then
        [[ -z "$PROCESS" ]] || setting "$key.process" "$PROCESS"
        setting "$key.smudge" "$SMUDGE"; setting "$key.required" true
        continue
      else LEFT["/$name"]="$PROGRAM is not in your PATH, or is there from the original"; fi
    fi
    smudge="" process="" required="${USERS["$key.required"]:-}"
    [[ -n "${own["$key.smudge"]-x}" ]] && smudge="${USERS["$key.smudge"]:-}"
    [[ -n "${own["$key.process"]-x}" ]] && process="${USERS["$key.process"]:-}"
    [[ -n "$smudge$process" ]] || continue
    if written "$name" "$smudge" "$process"; then
      if path="$(type -P "$PROGRAM")" && ! outside "$path"; then LEFT["/$name"]="$PROGRAM in your PATH leads into the original"; continue; fi
    elif names_inside "$smudge" || names_inside "$process"; then
      LEFT["/$name"]="its command in your own git configuration names something in the repository, which a container can have written: $(_ac_term "$WORD")"; continue
    else smudge="${smudge:+$ASIDE$smudge}" process="${process:+$ASIDE$process}"; fi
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
  local key name failed="" words=""
  local -a list=()
  local -A runs=() filters=() strict=()
  allowed_filters >> "$to/config" || die "the settings cannot be written"
  records list into "$to" "$folder" config -z --get-regexp '^filter\..*\.(smudge|process)$' || list=()
  for name in "${list[@]}"; do key="${name%%$'\n'*}"; runs["/$key"]="${name#*$'\n'}"; done
  for key in "${!runs[@]}"; do
    name="${key#/filter.}"; [[ -z "${runs[$key]}" ]] || filters["/${name%.*}"]=1
  done
  for name in "${!filters[@]}"; do strict["$name"]=1; done
  if (( ${#strict[@]} > 0 )) && ! strictly; then
    # One whose process only cleans has nothing to do here, and git calls that a failure
    # of one that is required.
    strict=()
    for name in "${!filters[@]}"; do
      key="${runs["/filter.${name#/}.process"]:-}"
      if [[ -z "$key" ]] || smudges "$key"; then strict["$name"]=1; fi
    done
    (( ${#strict[@]} == ${#filters[@]} )) || { failed="" words=""; (( ${#strict[@]} == 0 )) || strictly; }
  fi
  if [[ -n "$failed" || "${#strict[@]}" == 0 ]]; then
    into "$to" "$folder" -c checkout.workers=0 read-tree --reset -u HEAD 2>"$ERR" || return 1
  fi
  [[ -z "$failed" ]] || say WARNING "a filter did not work, so files can be as git stores them. The first: $(_ac_term "${in_copy:+$in_copy/}$failed${words:+ ($words)}")"
  not_run
}
# strictly, for files(): the same with the filters of strict required. Where that fails,
# failed is the file and its filter, and words what the filter said.
strictly() {
  local name line
  cp "$to/config" "$TMP/config" || die "the settings cannot be written"
  SECTION=""
  for name in "${!strict[@]}"; do setting "filter.${name#/}.required" true; done >> "$to/config"
  if ! into "$to" "$folder" -c checkout.workers=0 read-tree --reset -u HEAD 2>"$ERR"; then
    while IFS= read -r line; do
      case "$line" in
        'fatal: '*': smudge filter '*' failed') failed="${line#fatal: }" ;;
        'error: '*'external filter '*) ;;
        *) words="${words:-${line#fatal: }}" ;;
      esac
    done < "$ERR"
    failed="${failed:-$(reason)}"
  fi
  cp "$TMP/config" "$to/config" || die "the settings cannot be written"
  [[ -z "$failed" ]]
}
# smudges <command>, for files(): whether a filter's process says that it can write files,
# asked as git asks it.
smudges() {
  local answer
  answer="$(printf '0016git-filter-client\n000eversion=2\n00000015capability=clean\n0016capability=smudge\n0015capability=delay\n0000' \
    | into "$to" "$folder" -c "alias.ai-containers-ask=!$1" ai-containers-ask 2>/dev/null | tr -d '\000')"
  [[ "$answer" == *capability=smudge* ]]
}
# not_run, for files(): a NOTE for each filter of LEFT that files ask for.
not_run() {
  local name count first they
  for name in "${!LEFT[@]}"; do
    name="${name#/}"
    { read -r count; IFS= read -r first; } < <(into "$to" "$folder" ls-files -z | into "$to" "$folder" check-attr -z --stdin filter 2>/dev/null \
      | tr '\n\000' '\001\n' | WANTED="$name" awk 'NR % 3 == 1 { path = $0 } NR % 3 == 0 && $0 == ENVIRON["WANTED"] { if (!n++) first = path } END { print n + 0; print first }')
    they="As git stores them are"; [[ -z "${filters["/$name"]:-}" ]] || they="Yours of that name did, for"
    (( count == 0 )) || say NOTE "the filter $(_ac_term "$name") did not run, since ${LEFT["/$name"]}. $they: $(and_more "${in_copy:+$in_copy/}$first" "$count")"
  done
}

# ── One repository ───────────────────────────────────────────────────────────

# own_settings, for repository(): sets OWN and ALL, format, and PARTIAL for a partial clone;
# and for the original USERS, the user's own filters. What stands in a file in the original
# is not the user's own, also where the user's configuration is that file or includes it.
own_settings() {
  local i item scope linked=""
  local -a list=()
  local -A theirs=()
  if [[ ! -f "$stand/own" ]]; then
    [[ -n "$commit" || ! -L "$common/config" ]] || die "$(_ac_term "$common/config") leads out of the original, and there is no copy without its settings"
    : > "$stand/own"
  fi
  records list there / config --file "$stand/own" --no-includes --list -z || return 1
  for item in "${list[@]}"; do
    OWN+=(local "$item")
    case "$item" in
      extensions.worktreeconfig|extensions.worktreeconfig$'\n'*) linked=1 ;;
      extensions.objectformat$'\n'*) format="${item#*$'\n'}" ;;
      remote.*.promisor|remote.*.promisor$'\n'*) PARTIAL=1 ;;
    esac
  done
  [[ -z "$linked" ]] || says_yes 'extensions\.worktreeconfig' || linked=""
  [[ -z "$PARTIAL" ]] || says_yes 'remote\..*\.promisor' || PARTIAL=""
  if [[ -n "$linked" && -f "$stand/own.worktree" ]]; then
    records list there / config --file "$stand/own.worktree" --no-includes --list -z || return 1
    for item in "${list[@]}"; do OWN+=(worktree "$item"); done
  fi
  if [[ -n "$commit" ]]; then
    ALL=("${OWN[@]}")
    for item in "${OWN[@]}"; do
      [[ "$item" == include.* || "$item" == includeif.* ]] || continue
      say WARNING "the submodule $(_ac_term "$in_copy") has settings that include a file, which does not count here: $(_ac_term "${item#*$'\n'}")"
    done
  else
    records list there "$ORIGINAL" config --list -z --show-scope --show-origin --includes || return 1
    for (( i = 0; i + 2 < ${#list[@]}; i += 3 )); do
      scope="${list[i]}" item="${list[i + 1]}"
      # A path that is not whole goes from the original.
      if [[ "$item" == file:[!/]* ]]; then scope=local
      elif [[ "$scope" != local && "$scope" != worktree && "$item" == file:/* ]]; then
        [[ -n "${theirs["$item"]:-}" ]] || { theirs["$item"]=yes; ! outside "${item#file:}" || theirs["$item"]=no; }
        [[ "${theirs["$item"]}" == no ]] || scope=local
      fi
      item="${list[i + 2]}"; ALL+=("$scope" "$item")
      [[ "$scope" != command ]] || COMMAND+=(command "$item")
      [[ "$scope" == local || "$scope" == worktree ]] || case "$item" in
        filter.*) if [[ "$item" == *$'\n'* ]]; then USERS["${item%%$'\n'*}"]="${item#*$'\n'}"; else USERS["$item"]=true; fi ;;
      esac
    done
    user_settings > "$TMP/user" || return 1
  fi
  OWN+=("${COMMAND[@]}")
}
COMMAND=()
declare -A USERS=()
# says_yes <pattern of keys>: whether one of them is set, in any of git's ways to say so,
# in the repository's own settings.
says_yes() {
  [[ $'\n'"$(there / config --file "$stand/own" --no-includes --type=bool --get-regexp "^$1\$" 2>/dev/null)"$'\n' == *' true'$'\n'* ]]
}
# leads_in <path>: whether the way to it goes through one of BASES, or ends there.
leads_in() {
  local place folder="" rest
  physical "${1%/*}/" folder || folder=""
  for place in "${BASES[@]}"; do
    ! way_from "$place" "$1" rest && { [[ -z "$folder" ]] || ! way_from "$place" "$folder" rest; } || return 0
  done
  return 1
}
# excludes, for repository(): brings the file that core.excludesFile names to
# $stand/excludes, and sets named to its name as it is written. It counts where it
# stands in the original's own .git/config and lies in the original, also at the end of a
# link. One outside does not: a container can have named any file of the host there, and its
# lines would be in the copy.
# Where the repository names any, also one that is not there or does not count, the
# user's own ignore file does not: so an empty one is there at least.
excludes() {
  local i file real other="" try
  for (( i = 0; i + 1 < ${#ALL[@]}; i += 2 )); do [[ "${ALL[i]}:${ALL[i + 1]%%$'\n'*}" != @(local|worktree):core.excludesfile ]] || : > "$stand/excludes"; done
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do [[ "${OWN[i]}:${OWN[i + 1]}" != "local:core.excludesfile"$'\n'* ]] || named="${OWN[i + 1]#*$'\n'}"; done
  for (( i = 0; i + 1 < ${#ALL[@]}; i += 2 )); do
    case "${ALL[i]}:${ALL[i + 1]}" in local:core.excludesfile$'\n'*|worktree:core.excludesfile$'\n'*) other="${ALL[i + 1]#*$'\n'}" ;; esac
  done
  [[ -z "$commit" ]] || named=""
  [[ -z "$other" || "$other" == "$named" ]] \
    || say WARNING "core.excludesFile does not count${in_copy:+ in $(_ac_term "$in_copy")}, since it is set where a container can write (an included file, config.worktree, a submodule): $(_ac_term "$other")"
  [[ -n "$named" ]] || return 0
  file="$(there / config --file "$stand/own" --type=path --get core.excludesFile 2>"$ERR" && printf .)" || return 1
  file="${file%$'\n'.}"
  if [[ "$file" != /* ]]; then
    real="$ORIGINAL"
    while [[ "$file" == ../* ]]; do real="${real%/*}"; file="${file#../}"; done
    file="$real/$file"
  fi
  for (( try = 0; try < 10; try++ )); do
    if leads_in "$file"; then
      take "$file" "$stand/excludes.there" || return 1
      [[ ! -f "$stand/excludes.there" ]] || mv -f "$stand/excludes.there" "$stand/excludes" 2>"$ERR"
      return
    fi
    [[ -L "$file" ]] || break
    real="$(readlink "$file" && printf .)"; real="${real%$'\n'.}"
    [[ "$real" == /* ]] || real="${file%/*}/$real"
    file="$real"
  done
  [[ ! -e "$file" && ! -L "$file" ]] \
    || say WARNING "core.excludesFile does not count, since it names a file outside the original, and a container can have set it. The lines you want can stand in .git/info/exclude: $(_ac_term "$named")"
}
# standing, for repository(): prints the stand-in's settings: how its refs and names are to
# be read, and what is ignored.
standing() {
  local i
  SECTION=""
  setting core.repositoryformatversion 1; setting core.bare false
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    [[ "${OWN[i]}" == local ]] || continue
    case "${OWN[i + 1]%%$'\n'*}" in
      core.filemode|core.symlinks|core.ignorecase|core.precomposeunicode|extensions.objectformat|extensions.refstorage) entry "${OWN[i + 1]}" ;;
    esac
  done
  [[ ! -f "$stand/excludes" ]] || setting core.excludesfile "$stand/excludes"
}
# gather, for repository(): brings the small things of the git directory to the stand-in.
# The single refs come before the packed ones, as git reads them: one that is packed
# meanwhile is in both, not in neither. What a linked worktree has for itself comes from
# its own git directory, $gd. Among the hooks, links stay links.
gather() {
  local SKIP=locked TRIES=60 p
  no_jobs; job "$common/refs" "$stand/refs"; root "$common/refs" "$stand/refs"
  git_haul && quiet && mkdir -p "$stand/refs" 2>"$ERR" || die "the branches and tags cannot be read: $(reason)"
  SKIP=""
  no_jobs
  job "$common" "$stand" config own packed-refs packed-refs shallow shallow
  root "$common/config" "$stand/own"; root "$common" "$stand"
  job "$common/reftable" "$stand/reftable"
  job "$gd" "$stand/its" index index 'sharedindex.*' / config.worktree own.worktree
  root "$gd/config.worktree" "$stand/its/own.worktree"; root "$gd" "$stand/its"
  git_haul && quiet || die "$(_ac_term "$common") cannot be read: $(reason)"
  no_jobs
  job "$common/info" "$stand/info"; root "$common/info" "$stand/info"
  job "$gd/info" "$stand.its" sparse-checkout sparse-checkout; root "$gd/info" "$stand.its"
  TRIES=8 git_haul || die "info/ cannot be read: $(reason)"
  restless
  no_jobs; job "$common/hooks" "$stand.hooks"              # no root: links among them stay links
  TRIES=8 git_haul || die "the hooks cannot be read: $(reason)"
  restless
  no_modes                                                 # git has to write here
  { rm -f "${stand:?}/info/sparse-checkout" && mkdir -p "$stand/info" \
      && for p in "$stand"/its/*; do mv "$p" "$stand/" || break; done \
      && { [[ ! -f "$stand.its/sparse-checkout" ]] || mv "$stand.its/sparse-checkout" "$stand/info/"; }
  } 2>"$ERR" || die "the temporary folder cannot be written: $(reason)"
}
# info, for repository(): its files. The lines of the file that core.excludesFile names go
# before those of info/exclude: of two rules the later one counts, and for git that is
# info/exclude's.
info() {
  mkdir "$to/info" && cpy -PR "$stand/info/." "$to/info/" || return 1
  [[ -s "$stand/excludes" ]] || return 0
  { printf '# From %s, which core.excludesFile names in the original:\n' "$(_ac_term "$named")" && cat "$stand/excludes" \
      && printf '\n# From info/exclude:\n' && { [[ ! -f "$stand/info/exclude" ]] || cat "$stand/info/exclude"; }
  } > "$to/info/exclude.new" 2>"$ERR" && mv -f "$to/info/exclude.new" "$to/info/exclude" 2>"$ERR"
}

# For a message that has a git command for the original.
READ_FIRST="git runs what .git/config and .git/hooks name: if a container can have written this folder, read those two first."
# default_branch, for repository(): sets default to the branch that origin/HEAD names,
# else to main or master, where origin has one of the two. In a submodule nothing
# depends on it, but copy-judge.sh wants there to be one.
default_branch() {
  local line name first="" all=""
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
    for line in "${ALL[@]}"; do [[ "$line" != remote.origin.fetch$'\n'*'refs/heads/*:refs/remotes/origin/*' ]] || all=1; done
    first="${likely[0]:-${names[0]:-}}" name="$common/refs/remotes/origin/HEAD"
    if [[ -n "$all" && -n "$first" && ! -d "$stand/reftable" && ! -L "$common/refs" && ! -L "$common/refs/remotes" && ! -L "$common/refs/remotes/origin" ]]; then
      die "origin/HEAD is not set, so the default branch is not known; origin has $(and_more "$first" "${#names[@]}"). This says that it is $(_ac_term "$first"), without starting git, which would run what .git/config names:"$'\n'"  $([[ -d "${name%/*}" ]] || printf 'mkdir -p %s && ' "$(_ac_q "${name%/*}")")rm -f $(_ac_q "$name") && printf '%s\\n' $(_ac_q "ref: refs/remotes/origin/$first") > $(_ac_q "$name")"
    fi
    # What set-head asks the remote for has to be here.
    first=""
    if [[ -z "$all" ]]; then
      first="git remote set-branches origin '*' && git fetch origin && "
    elif (( ${#names[@]} == 0 )); then first="git fetch origin && "; fi
    die "origin/HEAD is not set, so the default branch is not known. $READ_FIRST Then, in $(_ac_term "$ORIGINAL"):"$'\n'"  ${first}git remote set-head origin -a"
  fi
  default="${likely[0]}"
}

# repository <git directory> <its common directory> <checkout, or nothing> <git
# directory in the copy> <folder in the copy> [<commit>]: the last three as paths in the
# copy. Without a commit it is the original itself, on its default branch. With one it is
# a submodule, which stands on that commit and on no branch. Under refs/ai-containers/known/
# is what a remote has although none of its branches may: the original's tags (which of
# them it made itself cannot be told without the network, and those are safe there), and
# the commit a submodule starts from.
INDEXES=() STANDS=0
repository() {
  local gd="$1" common="$2" checkout="$3" to="$DEST/$4" folder="$DEST${5:+/$5}" in_copy="$5" commit="${6:-}"
  local stand="$TMP/git.$(( ++STANDS ))" format=sha1 default asked line up named="" PARTIAL=""
  local -a refs=() broken=() ALL=() OWN=()
  local -A USED=() LEFT=()
  { mkdir "$stand" "$stand/objects" && printf 'ref: refs/heads/none\n' > "$stand/HEAD"; } 2>"$ERR" || die "the temporary folder cannot be written: $(reason)"
  # The refs first, then the shallow file, then the objects: whatever another git does
  # meanwhile, all that the refs name is there.
  gather
  own_settings || die "the settings cannot be read: $(reason)"
  excludes || die "the file core.excludesFile names cannot be read: $(reason)"
  standing > "$stand/config" || die "the settings cannot be written"

  mapfile -t refs < <(into "$stand" "$stand" for-each-ref --format='%(objectname) %(refname)' refs/remotes/origin refs/tags 2>"$ERR"
                      printf 'status %s\n' "$?")
  [[ "${refs[-1]}" == 'status 0' ]] || die "the branches and tags cannot be read: $(reason)"
  unset 'refs[-1]'
  # git passes over a ref it cannot read. origin/HEAD is seen to below.
  mapfile -t broken < <(grep -v 'refs/remotes/origin/HEAD$' "$ERR")
  (( ${#broken[@]} == 0 )) || say NOTE "not in the copy, since git cannot read them in the original: $(and_more "${broken[0]#warning: ignoring }" "${#broken[@]}")"
  default="$(into "$stand" "$stand" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)"
  default="${default#refs/remotes/origin/}"
  default_branch

  mkdir -p "$to" "$folder" && into "$to" "$folder" init -q --template= --object-format="$format" >/dev/null 2>"$ERR" \
    || die "no repository can be made in the copy: $(reason)"
  asked="$(grep -E '^[[:space:]]*(bare|filemode|symlinks|ignorecase|precomposeunicode) = ' "$to/config")"
  making >> "$to/config" || die "the settings cannot be written"
  {
    printf '[core]\n%s\n' "$asked"; SECTION=core
    if [[ -z "$commit" ]]; then kept "$default"
    else kept "" && ups "$4" up && setting core.worktree "$up$in_copy"; fi
  } > "$to/config.kept" || die "the settings cannot be written"
  info || die "info/ cannot be copied: $(reason)"

  # In one file, as git clone does it: of two branches whose names differ in their
  # letters alone, some file systems cannot hold both.
  for line in "${refs[@]}"; do
    [[ "$line" == *' refs/remotes/origin/HEAD' ]] || printf '%s\n' "$line"
    [[ "$line" != *' refs/tags/'* ]] || printf '%s\n' "${line/ refs\/tags\// refs/ai-containers/known/tags/}"
  done > "$to/packed-refs"
  printf '%s\n' "${refs[@]%% *}" ${commit:+"$commit"} > "$TMP/tips"
  [[ -z "$commit" ]] || printf '%s refs/ai-containers/known/HEAD\n' "$commit" >> "$to/packed-refs"
  [[ ! -f "$stand/shallow" ]] || cpy -PR "$stand/shallow" "$to/" || die "the shallow file cannot be copied: $(reason)"
  objects || die "the objects cannot be copied: $(reason)"
  # What git-lfs and git-crypt need, the second its key. Of a folder of git-lfs that went
  # nothing is said here: where a file needs what was in it, there is a NOTE below.
  for line in lfs/objects git-crypt; do
    no_jobs; job "$common/$line" "$to/$line"; root "$common/$line" "$to/$line"
    git_haul || die "the files of git-lfs and git-crypt cannot be copied: $(reason)"
    [[ "$line" == git-crypt ]] || WENT=()
    restless
  done
  same_modes
  rmdir "$to/lfs" 2>/dev/null
  # for-each-ref fails where the object of one of them is not there.
  {
    if [[ -n "$commit" ]]; then into "$to" "$folder" update-ref --no-deref -m 'clone: a copy by ai-containers' HEAD "$commit"
    else
      into "$to" "$folder" symbolic-ref HEAD "refs/heads/$default" \
        && into "$to" "$folder" update-ref -m 'clone: a copy by ai-containers' "refs/heads/$default" "refs/remotes/origin/$default"
    fi && { [[ -z "$default" ]] || into "$to" "$folder" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$default"; } \
      && into "$to" "$folder" for-each-ref --format='%(objecttype)' >/dev/null && into "$to" "$folder" pack-refs --all
  } 2>"$ERR" || die "the branches and tags cannot be written: $(reason)"

  # The ignored files before git's own: git puts its own in the place of any that is
  # in the way, and goes through no link among them. Two places are taken before, so that
  # none can have them by another spelling.
  if [[ -n "$commit" ]]; then ups "$in_copy" up; printf 'gitdir: %s%s\n' "$up" "$4" > "$folder/.git"
  else mkdir "$folder/.ai-containers"; fi 2>"$ERR" || die "the copy's folder cannot be written: $(reason)"
  [[ -z "$IGNORED" || -z "$checkout" ]] || ignored
  if ! files; then
    line="the files cannot be written: $(reason)"
    [[ -z "$PARTIAL" ]] || line+=$'\n'"The original is a partial clone, and what only the remote has is not fetched. $READ_FIRST Then this gets it, in $(_ac_term "${checkout:-$gd}"): git diff --stat HEAD $(_ac_q "${commit:-origin/$default}")"
    die "$line"
  fi
  line="$(grep -c '^Error downloading object: ' "$ERR")"
  (( line == 0 )) || say NOTE "$line LFS files are pointers in the copy, since the original does not have their content; in a container git lfs pull gets it"
  rm -rf "${to:?}"/lfs/{logs,tmp,cache}
  [[ -z "$IGNORED" || -z "$checkout" ]] || { left_behind; not_ignored "$to" "$folder"; closed; }
  INDEXES+=("$to/index")
  submodules

  # No git runs in this repository from here on.
  HOOKS+=("$stand.hooks" "$to")
  mv -f "$to/config.kept" "$to/config" || die "the settings cannot be written"
}
# hooks: puts them into the git directories, after everything else in all of them: links
# among them stay links, and nothing may be written where one could be on the way.
HOOKS=()
hooks() {
  local i to line
  for (( i = 0; i < ${#HOOKS[@]}; i += 2 )); do
    to="${HOOKS[i + 1]}"
    { mkdir "$to/hooks" && { [[ ! -d "${HOOKS[i]}" ]] || cpy -PR "${HOOKS[i]}/." "$to/hooks/"; }; } || die "the hooks cannot be copied: $(reason)"
  done
  for (( i = 0; i < ${#HOOKS[@]}; i += 2 )); do
    to="${HOOKS[i + 1]}"
    unlock "$to"
    while IFS= read -r -d '' line; do relink "${line#"$DEST/"}"; done < <(find "$to/hooks" -type l -lname '/*' -print0)
  done
}

# counts <folder> <variable> [<file>]: whether a folder is there and lies in HELD, and its
# path without links. One that lies elsewhere is said, with the file that names it.
counts() {
  local -n _co_out="$2"
  [[ -d "$1" ]] || return 1
  if ! ( cd -P -- "$1" 2>/dev/null && here_in "${HELD[@]}" ); then left_out "it leads out of the original" "${3:+$3, which names }$1"; return 1; fi
  physical "$1" _co_out
}
# git_dir_of <place>…, for submodules(): sets source and shared to the first of these git
# directories that has the commit $at, and to its common directory. The last of them is
# the one that the file $pointer names, where that is set.
git_dir_of() {
  local place real="" base="" named="" by
  local -a tried=()
  for place in "$@"; do
    by=""; [[ -z "$pointer" || "$place" != "${!#}" ]] || by="$pointer"
    for real in "${tried[@]}"; do [[ ! "$place" -ef "$real" ]] || continue 2; done
    tried+=("$place")
    counts "$place" real "$by" || continue
    base="$real"
    rm -f "${TMP:?}/pointer"; take "$real/commondir" "$TMP/pointer" || continue
    if pointed "$TMP/pointer" "$real" named; then counts "$named" base "$real/commondir" || continue; fi
    GIT_OBJECT_DIRECTORY="$base/objects" into "$to" "$folder" cat-file -e "$at^{commit}" 2>/dev/null || continue
    source="$real" shared="$base"
    return
  done
}
# module_place <name>, for submodules(): whether that is a place of its own in the copy's
# .git/modules. The branch chooses the name, and could have it lead through a link, or into
# another submodule's git directory. git itself refuses the second.
module_place() {
  local way="$to" rest="modules/$1/" step
  while [[ -n "$rest" ]]; do
    step="${rest%%/*}" rest="${rest#*/}" way+="/$step"
    [[ -n "$step" && "$step" != . && "$step" != .. && ! -L "$way" ]] || return 1
    [[ -e "$way" ]] || return 0
    [[ -n "$rest" && -d "$way" && ! -e "$way/HEAD" ]] || return 1
  done
}
# submodules, for repository(): makes each one that the commit checked out names, that
# the original uses and whose commit it has. git is asked for the names, not the file
# in the checkout, which could be a link. A name that leads out of .git/modules is
# one git itself refuses.
submodules() {
  local entry name path at place rest work source shared pointer
  local -a list=() found=() places=()
  into "$to" "$folder" cat-file -e HEAD:.gitmodules 2>/dev/null || return 0
  records list into "$to" "$folder" config --blob HEAD:.gitmodules --no-includes -z --get-regexp '^submodule\..*\.path$' || return 0
  for entry in "${list[@]}"; do
    name="${entry%%$'\n'*}" path="${entry#*$'\n'}"; name="${name#submodule.}"; name="${name%.path}"
    [[ -n "$name" && "/$name/" != */../* && -n "${USED["/$name"]:-}" ]] || continue
    records found into "$to" "$folder" ls-files -s -z -- ":(top,literal)$path" || continue
    [[ "${found[0]:-}" == "160000 "*" 0"$'\t'"$path" ]] || continue
    at="${found[0]#* }"; at="${at%% *}"
    # Its folder is there, unless it is left out of a sparse checkout, and no link leads
    # to another place on the way.
    place="$folder" rest="$path/"
    while [[ -n "$rest" ]]; do
      place+="/${rest%%/*}"; rest="${rest#*/}"
      [[ -d "$place" && ! -L "$place" ]] || continue 2
    done
    work="" source="" shared="" pointer="" places=("$gd/modules/$name" "$common/modules/$name")
    if [[ -n "$checkout" && ( -e "$checkout/$path/.git" || -L "$checkout/$path/.git" ) ]]; then
      if ( cd -P -- "$checkout/$path" 2>/dev/null && here_in "$HERE" ); then work="$checkout/$path"
      else left_out "it leads out of the original" "$checkout/$path"; fi
    fi
    if [[ -d "$work/.git" ]]; then places+=("$work/.git")
    elif [[ -n "$work" ]]; then
      rm -f "${TMP:?}/pointer"
      take "$work/.git" "$TMP/pointer" && pointed "$TMP/pointer" "$work" place && places+=("$place") pointer="$work/.git"
    fi
    git_dir_of "${places[@]}"
    if [[ -n "$source" ]] && ! module_place "$name"; then
      say WARNING "the submodule $(_ac_term "$path") is not in the copy, since its name leads into another's git directory: $(_ac_term "$name")"
      continue
    fi
    if [[ -n "$source" && -n "$(ls -A "$folder/$path")" ]]; then
      { remove "$folder/$path" && mkdir "$folder/$path"; } 2>"$ERR" || die "a submodule's folder cannot be emptied: $(reason)"
      say NOTE "not in the copy, since its branch has a submodule there: $(_ac_term "${in_copy:+$in_copy/}$path")"
    fi
    if [[ -n "$source" ]]; then repository "$source" "$shared" "$work" "${to#"$DEST/"}/modules/$name" "${in_copy:+$in_copy/}$path" "$at"
    else say NOTE "the submodule $(_ac_term "$path") is not checked out in the copy, since the original does not have its commit; in a container git submodule update --init gets it"; fi
  done
}

# ── The whole ────────────────────────────────────────────────────────────────

# its_own: whether the git directory that .git leads to, and the one that has the branches and
# the objects, are the original's. .git, a linked worktree's directory and a submodule's can
# all have been written by a container, and name any repository of the host's. So the one
# that everything comes from is asked, entered and compared with what is held: it lies in the
# original; or it names the original as its core.worktree, as a submodule's does; or it has
# the git directory among its worktrees, and that one names the original.
its_own() (
  back=""
  cd -P -- "$its_common" 2>/dev/null && [[ . -ef "$COMMON" ]] || return 1
  if [[ . -ef "$GITDIR" ]]; then
    ! here_in "$HERE" || return 0
    # A sparse checkout has git move it to the second file.
    for file in config config.worktree; do
      [[ -n "$back" || ! -f "$file" ]] || back="$(there / config --file - --no-includes --get core.worktree < "$file" 2>/dev/null)"
    done
  else
    cd -P -- "./worktrees/${its_git##*/}" 2>/dev/null && [[ . -ef "$GITDIR" ]] && here_in "$COMMON" || return 1
    [[ -f gitdir ]] && pointed gitdir . back || return 1
    back="${back%/.git}"
  fi
  [[ -n "$back" && "$back" -ef "$HERE" ]]
)
# work: makes the copy in $DEST, which is there and empty.
work() {
  local written now
  copier "$its_common/config"
  repository "$its_git" "$its_common" "$ORIGINAL" .git ""
  hooks
  # The launcher mounts this folder read-only. Were it not there, an agent could make it,
  # with a runme.sh in it that git status does not show.
  [[ -e "$DEST/.ai-containers" || -L "$DEST/.ai-containers" ]] || mkdir "$DEST/.ai-containers" || die "the folder .ai-containers cannot be made"

  # git believes what an index says of a file where the index is the younger of the two
  # by a second. Else it reads the file, at each look, and an LFS file, which it cannot
  # compare without git-lfs, counts as changed.
  printf -v written '%(%s)T' -1
  now=$written
  while (( now <= written )); do
    printf -v now '%(%s)T' -1
    sleep 0.1                      # the times of files can lag behind the clock a little
  done
  touch "${INDEXES[@]}" || die "the index cannot be given a new date"
  chmod "$(mode_of "$ORIGINAL")" "$DEST" || die "the copy's folder cannot be given the original's mode"
}

IGNORED=1 ARGS=()
for arg in "$@"; do
  case "$arg" in
    -h|--help) usage; exit 0 ;;
    --no-ignored) IGNORED="" ;;
    -*) usage >&2; exit 1 ;;
    *) ARGS+=("$arg") ;;
  esac
done
(( ${#ARGS[@]} == 2 )) || { usage >&2; exit 1; }
[[ -n "${ARGS[0]}" ]] || die "the original's path is empty"
[[ -n "${ARGS[1]}" ]] || die "the copy's path is empty"

command -v git >/dev/null 2>&1 || die "git is not there"
# Of what the caller tells git by the environment only this counts: where the user's settings
# are, and that git-lfs is to leave its pointers. The rest points git at another repository,
# names programs, or has it talk where its words are read here.
for arg in "${!GIT_@}"; do
  case "$arg" in GIT_CONFIG_GLOBAL|GIT_CONFIG_SYSTEM|GIT_CONFIG_NOSYSTEM|GIT_CONFIG_PARAMETERS|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_*|GIT_CONFIG_VALUE_*|GIT_LFS_SKIP_SMUDGE) ;; *) unset "$arg" ;; esac
done
TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-make.XXXXXX")" && mkdir -m 500 "$TMP/empty" || die "no temporary folder can be made"
ERR="$TMP/err"
# GIT_CONFIG_GLOBAL, by which into() keeps the user's own settings away from the copy, came
# with git 2.32, and an older one passes over it in silence.
version="$(there / version 2>"$ERR")" || die "git does not work: $(reason)"
version="${version##*git version }"                       # a wrapper can have said something before
[[ ! "$version" =~ ^([0-9]+)\.([0-9]+) ]] || (( BASH_REMATCH[1] > 2 || ( BASH_REMATCH[1] == 2 && BASH_REMATCH[2] >= 32 ) )) \
  || die "git 2.32 or newer is needed, and this is $(_ac_term "$version")"
export GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none GIT_PAGER=cat GIT_TERMINAL_PROMPT=0

physical "${ARGS[0]}" ORIGINAL && hold "$ORIGINAL" HERE || die "the original is not there, or may not be entered: $(_ac_term "${ARGS[0]}")"
if ! state="$(there "$ORIGINAL" rev-parse --is-inside-work-tree --show-prefix 2>"$ERR")"; then
  [[ "$(reason)" == *'not a git repository'* ]] || die "git cannot read $(_ac_term "$ORIGINAL"): $(reason)"
  printf 'not-git\n'; exit 3
fi
[[ "$state" == true ]] || { printf 'not-top\n'; exit 3; }
there "$ORIGINAL" config --get remote.origin.url >/dev/null 2>&1 || { printf 'no-origin\n'; exit 3; }
# A container can have written .git, whether a folder, a link or a file, and what the git
# directory says of where the branches are, and it can make another thing of each at any
# moment. So each is asked for once, held, and its_own() looks at what is held.
its_git="$(there "$ORIGINAL" rev-parse --absolute-git-dir 2>"$ERR")" || die "git cannot read $(_ac_term "$ORIGINAL"): $(reason)"
physical "$its_git" its_git && hold "$its_git" GITDIR || die "the original's git directory may not be entered"
its_common="$(there / --git-dir="$its_git" rev-parse --path-format=absolute --git-common-dir 2>"$ERR")" || die "git cannot read $(_ac_term "$its_git"): $(reason)"
physical "$its_common" its_common && hold "$its_common" COMMON || die "the original's git directory may not be entered"
NOT_YOURS="If you did not set this up, remove $(_ac_term "$ORIGINAL/.git"), and nothing else. Only if that directory is this folder's own,"
[[ ! -L "$ORIGINAL/.git" ]] || way_from "$ORIGINAL" "$its_git" rest \
  || die "$(_ac_term "$ORIGINAL/.git") is a link to $(_ac_term "$its_git"), and a container can have made that. $NOT_YOURS put a file in its place with this line: gitdir: $(_ac_term "$its_git")"
if ! its_own; then
  [[ "$its_git" == "$its_common" ]] || die "the original has its branches and objects in another repository, $(_ac_term "$its_common"), which does not have this folder among its worktrees. A container can have written that. $NOT_YOURS run: git -C $(_ac_q "$ORIGINAL") worktree repair"
  die "$(_ac_term "$ORIGINAL/.git") names a git directory that does not name this folder, $(_ac_term "$its_git"), and a container can have written that. $NOT_YOURS run: git -C $(_ac_q "$ORIGINAL") config core.worktree $(_ac_q "$ORIGINAL")"
fi
# No entry for what lies in the original, as .git does.
BASES=("$ORIGINAL") HELD=("$HERE")
if ! way_from "$ORIGINAL" "$its_common" rest; then
  [[ "$COMMON" != "$its_common" ]] || die "$(_ac_term "$its_common") lies outside the original, and its disk has no lasting name for it. A container could put another directory in its place"
  BASES+=("$its_common") HELD+=("$COMMON")
fi

DEST="${ARGS[1]%/}" parent=. into_dir=""
[[ "$DEST" != */* ]] || parent="${DEST%/*}/"
physical "$parent" into_dir || die "the folder the copy goes into is not there, or may not be entered: $(_ac_term "$parent")"
DEST="${into_dir%/}/${DEST##*/}"
for place in "$ORIGINAL" "$its_git" "$its_common"; do
  ! way_from "$place" "$into_dir" rest || die "the copy would lie inside the original: $(_ac_term "$DEST")"
done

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
STOP=""
trap 'STOP=129' HUP; trap 'STOP=130' INT; trap 'STOP=143' TERM
if ( trap '' HUP INT TERM; mkdir -m 700 -- "$DEST" ) 2>"$ERR"; then
  MADE=1
  set -m
  { (
    set +m
    exec 2>&"$words"
    trap '' TTIN TTOU
    exec {end}<"$TMP/life" {LIFE}>&- {words}>&-
    group="$(ps -o pgid= -p "$BASHPID" 2>/dev/null)" || group="$BASHPID"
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
[[ -z "$STOP" ]] || exit "$STOP"
[[ -n "$MADE" ]] || die "$(_ac_term "$DEST") cannot be made: $(reason)"
wait "$WORKER"; rc=$?
(( rc <= 128 )) || say ERROR "the copying was stopped by a signal, or waits for the terminal"
(( rc == 0 )) || exit 1
