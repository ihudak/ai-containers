#!/usr/bin/env bash
# copies-lib.sh — sets of copies: which there are, who has one, and which one a
# launch gets.
#
# SOURCED, never run, by what starts a container and by what lists or removes sets.
# With SANDBOX_COPIES each container works in copies of its own of the user's
# repositories. A SET holds one copy of each repository that its launches asked for;
# sets belong to a project and are numbered from 1; one running container has one.
# copy-make.sh makes a copy, copy-judge.sh says what is unfinished in one. The first runs
# inside copy-wall.sh, where it can write to that copy alone.
#
# What must hold: no unfinished work is lost or handed to another container, two
# launches never have one set, and no kept answer counts once anything changed. So
# whatever cannot be told counts as unfinished, or as in use, and a message says why.
# The host's git never runs in a copy.
#
# ── WHERE THINGS ARE ─────────────────────────────────────────────────────────
#   <copies dir>/<project>/<n>/<repository>    a copy; a container sees this
#   <copies dir>/<project>/.sets/              what is recorded, which none sees but where it says so:
#     project                  the launcher directory whose folder this is
#     <n>/launch               the process of the launch that has the set (_seed_proc)
#     <n>/making.<repository>  the process that makes this copy, or removes it. There before
#                              any folder of the copy is. Where it is gone and there is no
#                              original.<repository>, what is there is half a copy, and goes
#                              Inside the wall on a Mac it is process 1: see copies_ensure
#     <n>/original.<repository>  the repository it was made from; there only once the
#                              copy is finished
#     <n>/container/<repository>  a folder: the original's settings and hooks, for the
#                              container alone. The copy itself has harmless settings and
#                              no hooks, since an editor on the host runs git in it. None
#                              beside a copy from before there was such a folder
#     <n>/as-made/<repository>  a folder: those harmless settings, as they were when the copy
#                              was made. Not in the one above, which copy-make.sh writes
#     <n>/launcher/<repository>  a folder: in it the .ai-containers that the copy's container has in
#                              the place of the copy's own, and can write (the twin; see
#                              copies_launcher); `made`, whose date is when it was made, as its
#                              line says; and `sums`, a checksum of each file that the copy's
#                              own had then
#     <n>/launcher.<repository>  says that there was one, so that none is made again in silence
#     <n>/folder.<repository>  the folder that was at that path then: its inode and when it was
#                              made. A fresh clone is another one
#     <n>/path.<repository>    where the set's container has it
#     <n>/made.<repository>    the moment in which the copy was finished, as its disk has it
#     <n>/told.<repository>    what a launch has said of its settings and hooks, and is still there:
#                              a checksum for each
#     <n>/gits.<repository>    where other repositories lie in it, as the last look found them;
#                              with a / before it a folder that nobody may list or enter; a / alone
#                              where that look did not get to its end
#     <n>/over.<repository>    on a Mac: the folders in it that a session has had something mounted
#                              over, a line each (copies_record_over)
#     <n>/described            what copies_describe said of the set, for copies_unchanged
#     <n>/judged               what was found in the set; its date is the moment
#                              before it was asked, and its first line says that date, since
#                              a copy of the file has another one. Gone once a launch gets the set
#     .asked.<process>.<number>.<ending>
#                              small files of a look, gone with it. One process has several at a time,
#                              and $RANDOM says a number twice now and then: one function then removed
#                              what another still needed. So each has an ending that no other has
# <repository> is the original's own name, or where that is taken in the set or cannot
# be used, the name workcopy_tag() gives. All folders have mode 700: a copy holds what
# the original's permissions may keep from others.
#
# A container of a set carries the label
# ai-containers.copyset=<name of the project's folder>/<n>, beside ai-containers.owner; one that
# was given several sets by hand, with a comma between them. One
# that judges carries ai-containers.judge=<that name>/<the line of the launch that looks>.
# One that copies, copy-wall.sh's on Linux, carries that of the set, since it can write there
# for a moment after the process on record is gone, and
# ai-containers.copying=<that name>/<the line of the launch>.
#
# ── THE FUNCTIONS ────────────────────────────────────────────────────────────
# Errors and what the user is to know go to stderr. All but the first three need
# COPIES_PROJECT, which copies_project sets. They work under `set -euo pipefail` and
# set no trap: whoever holds a set calls copies_release in the EXIT trap.
#
#   copies_dir
#       Prints the folder for the copies: SANDBOX_COPIES_DIR, or ~/ai-containers-copies.
#       1 where it cannot be used: a relative path, a link, no folder.
#   copies_project <launcher directory> [--make [<original>…]]
#       Sets COPIES_PROJECT, the project's folder there. 1 where there is none; with
#       --make it is made. The folder it is in is noted in copies_dirs_file (see
#       sandbox-common.sh). 2 where it cannot be: also where the copies would lie in the
#       project or in one of the originals, so name those that the launch is to copy. Where it
#       is made, it says of a project that is not there any more, has sets, and can be this one
#       at its old place, how to take them along.
#   copies_names <launcher directory>
#       Prints the two names that copies_project looks for, one a line: the plain one, then
#       the one with the tag. Give the directory's path without links; it need not be there.
#   copies_sets
#       Sets COPIES_SETS to the numbers of the project's sets, ascending. It prints nothing, as
#       copies_holders, copies_repos and copies_made_of do not: what a child prints, in $( ) or
#       < <( ), is lost where that dies, and would look like the answer that there is none.
#   copies_hold <n>
#       Records that this launch ($$) has set n, which need not be there yet, and removes
#       what is left in it of a copy that was never finished. 0 also where this launch
#       has it already. 1 where somebody else has it, or docker does not say; 2 where
#       nothing can be recorded, which it says.
#   copies_release [<n>]
#       Drops this launch's record, of set n or of every set. Always 0, also where it has
#       none.
#   copies_holder <n>
#       Prints who has it, to go after "in use by": a container's name, "a launch", or
#       "somebody unknown, …" with the reason. Or, where something that a copying left running
#       can still write to it, "put aside until this Mac is started anew": copies_is <who> prints
#       either as it goes after "set 1 is". 1 where nobody has it.
#   copies_holders
#       Asks docker once and sets COPIES_HOLDERS[<n>] to who has it for each set that somebody
#       has; for set 0 as well, which there is none of, where docker does not answer.
#   copies_repos <n>
#       Sets COPIES_REPOS to the repository and the original of each finished copy, one after
#       the other.
#   copies_made_of <folder>
#       Sets COPIES_MADE_OF to the number of a set that has a finished copy of it; 1 where none has.
#   copies_same_folder <n> <repository> <original>
#       Whether that is the very folder that the copy was made from, and not another one at the
#       same path. 0 also where that is not known.
#   copies_original_moved <n> <repository> <original on record> <folder>
#       Whether nothing is at the path on record any more, and the folder is the very one that was
#       there. 1 also where that is not known.
#   copies_disown <n> <repository> [<original>]
#       Has the copy belong to no original any more: copies_ensure makes another one for what is
#       at that path now. With an original, to that one again. 1 where it cannot be recorded, which
#       it says.
#   copies_disowned <original on record> <folder>
#       Whether that is the record of a copy that belonged to what was at this path before.
#   copies_undo <n> <repository>
#       Removes a copy that this launch has just made, and that turned out to be no use, from
#       the set that it holds. 1 where something of it stays, which it says; the next launch
#       removes that.
#   copies_for_container <n> <repository>
#       Prints the folder with the settings and hooks that a container gets in the place of
#       the copy's own, as copy-make.sh describes it. 1 where the copy has none: the container
#       gets the copy's own then.
#   copies_launcher <n> <repository>
#       Sets COPIES_LAUNCHER to the .ai-containers that a container of this set, which this launch
#       holds, gets in the place of the copy's own, to write in: the twin. The copy's own holds what a
#       person would launch, so no container may write there; and git in the container could not
#       bring in what a team changed there. The twin is made once, from the copy's own, whole or
#       not at all, and nothing on the host runs what is in it, or reads more than names and dates.
#       1 where there can be none, which it says where there is something to know: then the
#       copy's own is read-only for the container. 2 where the launch may not go on, which it says.
#   copies_again <n>|new
#       Prints the command that takes this set again, or a new one, for a message: ./runme.sh,
#       or where the project's hands no arguments on, or is not there, its sandbox.sh.
#   copies_altered [--once] [<n>…]
#       Says of each copy in these sets, or in all, whose own git directory has what it was not
#       made with and git on the host would go by: a setting, a hook; or lacks a setting that it
#       was made with, since some of these keep git there from writing. 1 where there is one. A
#       copy without a record of how it was made is passed over. The same of the repositories
#       that the last look found in it, and git itself has not written. And of each .git that has
#       a link below it, or a pipe or device: git writes through one, and waits at the others.
#       With --once, for a launch, only where there is something that was not said that way before, or not since it
#       was last seen gone.
#   copies_ensure <n> <original> <path in the container> [<device and inode>]
#       Makes the copy where it is missing, in a set that this launch holds, and sets
#       COPIES_PATH, its folder on the host. Only the folder with this device and inode, two
#       numbers with a blank between, is copied. 3 where there is nothing to copy, with the
#       word of copy-make.sh in COPIES_WHY. 1 where it could not be made, which it says;
#       above 128 where a signal stopped it. Where this machine can have no wall around the
#       copying, it says so once in a launch and goes on; with SANDBOX_COPIES_WALL=must it
#       makes no copy, and with off it asks for no wall. Where there is none only now, it is 1.
#   copies_read_on
#       Prints the line that says where to read on when a copy cannot be made. copies_ensure
#       does it itself.
#   copies_judge <n> [--first] [--ignored]
#       Prints what copy-judge.sh says of each copy, "<repository>\t" before each record, and a
#       record `WORK . unread <why>` for each that could not be looked at and for anything in
#       the set's folder that no launch made. 0 where all of it was read. --first ends early
#       where something is unfinished, as copy-judge.sh says, and asks no copy after that one;
#       --ignored lists what git ignores and is new or changed since the copy was made, which
#       can be very much: single files, and for a folder that is ignored as a whole the number
#       of such files and folders in it. The container gets REPO_HELPER_MEMORY, or 4g.
#       Of a copy in a Docker volume that is gone from its Docker there is a record GONE and
#       nothing else, and of one in another Docker ELSEWHERE <volume> <that Docker's id> as well.
#       What is new goes by the disk's clock: where that was set back and later forward again,
#       a file that changed in between is not listed.
#   copies_judge <n> --kept
#       The same records from the kept answer, without docker, and nothing else. 1 and no
#       output where there is none, where it is not of every copy to its end, or where
#       anything changed since.
#   copies_after_session <n>
#       For a launch whose container has ended: says what is new in the copies' settings, looks
#       what is unfinished, keeps the answer for the next launch and says it in that one's
#       words, also where it could not be checked, and why. How to mend a log that could not be
#       read is said now, while you know what you did there. So is each branch that would change
#       .ai-containers when it is merged.
#   copies_remember <n>
#       Judges the set and keeps the answer. 1 where there is none to keep, as while a
#       container still has the set, which it does not say.
#   copies_record_over <n> <repository> [<place in the copy>…]
#       Puts on record which folders of the copy your container has something mounted over, right
#       before it starts. For a Mac, where Docker Desktop gives them a new change time.
#   copies_inspect <n> [--kept | --outside]
#       Looks at the set and sets, in your shell, what a listing of it needs: COPIES_NAMES, its
#       repositories, the project's own last; and by "/<repository>" COPIES_FROM, the original;
#       COPIES_ON, the branch it stands on, "-" for none, unset where that is not known;
#       COPIES_READ, set where all of it was read; COPIES_LEFT, what is unfinished, a line for
#       each thing, what was not checked among it; COPIES_COMMANDS, the commands that let go of
#       its branches in linked worktrees, a line each; COPIES_AHEAD, the command that gives the
#       commits of its default branch that origin's has not a branch of their own; COPIES_MEND, what to do about a log of
#       HEAD that was not read, for else the set is never free, as lines to print. COPIES_LEFT,
#       COPIES_COMMANDS and COPIES_MEND are safe for a terminal, the others are not.
#       COPIES_IN_VOLUME says of a copy in a Docker volume that it is there, gone, or
#       "elsewhere <volume> <the id of the Docker that has it>"; both are ? where no volume is on record.
#       COPIES_HALF has the copies of which only half is there, since making them was stopped
#       (made) or removing them (removed). 0 where nothing is unfinished, 1 where something is,
#       2 where not all of it was read. Says once that it looks.
#       --kept goes by the kept answer; 3 where none holds. --outside is for a set that
#       somebody has: only its repositories, and .git/HEAD read as text; always 2.
#   copies_describe <n>
#       For whoever asks the user before a set goes, which this launch has to hold: prints what
#       would be lost, safe for a terminal: for each repository with something to tell a line
#       with its name and branch, and below it, two spaces in, what is unfinished, the commands
#       for its linked worktrees, that its original is gone, and what git ignores and is new or
#       changed, or a single file that the original does not have: up to 30 files, then up to
#       10 folders that are ignored as a whole, and how many more of each. Status and variables
#       as copies_inspect. Looks once, and keeps the answer. What to say of the set as a whole
#       is the caller's: 0 can come with ignored files, and 2 means that there can be work that
#       is not listed.
#   copies_unchanged <n>
#       After the user's yes, for a set that this launch has had described: 0 where nothing in
#       it changed since. 1 where something did, which it says: then nothing may be removed.
#       It takes a look only on a disk whose change times say nothing (a Windows drive), where
#       a copy is in a Docker volume, and where there is no copy left in the set. COPIES_CHANGED is then the first that is new or changed,
#       or COPIES_UNTOLD why it cannot be told; both empty where the list itself is another one.
#   copies_pick <"" | new | number>
#       Takes a set and holds it: the lowest that is free, or else a new one; always a
#       new one; that one as it stands. Sets COPIES_SET, and COPIES_NEW where there is
#       no copy in it yet. Says what it passed over. 1 where there is none to be had.
#   copies_drop <n>
#       Removes the set with all that is in it, and asks nothing. 1 where somebody else
#       has it, 2 where it is not there or cannot be removed; both are said. Who asks the
#       user first holds the set before judging it, so that nothing comes in between.
#   copies_run, copies_image, copies_is_number, copies_got, copies_shown
#       Described where they stand: the launcher uses them as well.

# shellcheck disable=SC2034  # COPIES_*: set for the scripts that source this file
if [[ -n "${_COPIES_LIB_SOURCED:-}" ]]; then
  return 0 2>/dev/null || exit 0
fi
_COPIES_LIB_SOURCED=1

_copies_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Its device and inode, by which _ac_take and copy-wall.sh know it: a launch has them from its start on
# (sandbox.sh: `_here_id=`).
_copies_here_id="${_here_id:-}"
# shellcheck source=SCRIPTDIR/sandbox-common.sh
[[ -n "${_SANDBOX_COMMON_SOURCED:-}" ]] || source "$_copies_here/sandbox-common.sh"
[[ -n "$_copies_here_id" ]] || _copies_here_id="$(_ac_dev_ino "$_copies_here/." || true)"
# _copies_enter, in a process of its own: goes into the launcher's folder, which has to be the one that this
# began with. What is run or read from there then goes by ./<name>. Making a copy can take an hour, and by the
# path another folder's scripts could run on this computer meanwhile.
_copies_enter() {
  cd -P -- "$_copies_here/" 2>/dev/null && [[ -n "$_copies_here_id" && "$(_ac_dev_ino .)" == "$_copies_here_id" ]] && return 0
  _copies_error "$(_ac_term "$_copies_here") is another folder than the one this launch started from, or the system does not say which it is. See what stands there"
  return 1
}

# shellcheck source=SCRIPTDIR/copies-volumes.sh
source "$_copies_here/copies-volumes.sh"

COPIES_PROJECT="" COPIES_SET="" COPIES_NEW="" COPIES_PATH="" COPIES_WHY=""
COPIES_NAMES=()
# -g: sandbox.sh can read this file from within a function.
declare -gA COPIES_FROM=() COPIES_ON=() COPIES_READ=() COPIES_LEFT=() COPIES_COMMANDS=() COPIES_AHEAD=() COPIES_MEND=() COPIES_HALF=() COPIES_IN_VOLUME=()
_copies_limit=30                   # seconds that a look at a set may take, and each walk through its folders

_copies_say() { printf 'COPIES: %s\n' "$1" >&2; }
_copies_error() { printf 'ERROR: %s\n' "$1" >&2; }

# ── Paths ────────────────────────────────────────────────────────────────────

# _copies_physical <folder> <variable>: its path without links; 1 where it cannot be
# entered. The dot keeps a newline at the end of a name. An empty name is no folder: cd
# would take it for the one this runs in.
_copies_physical() {
  local -n _cp_out="$2"
  [[ -n "$1" ]] || return 1
  _cp_out="$(cd -P -- "$1" 2>/dev/null && pwd -P && printf .)" || return 1
  _cp_out="${_cp_out%$'\n'.}"
}
# _copies_apart <original> <copies dir>: refuses to mix the two. Records would be written
# into the original; and git would run in a copy, which an agent has written. The file
# system compares and not the text, since a disk can take x and X for one, and the copies
# dir need not be there yet.
_copies_apart() {
  local way="${2%/}"
  while :; do
    if [[ "${way:-/}" -ef "$1" ]]; then
      _copies_error "the folder for the copies lies in a repository to be copied: $(_ac_term "$2") in $(_ac_term "$1"). Name another one: SANDBOX_COPIES_DIR in sandbox.local.env"
      return 1
    fi
    [[ -n "$way" ]] || break
    way="${way%/*}"
  done
  way="${1%/}"
  while [[ -n "$way" ]]; do
    if [[ -e "$way/.sets/project" && "${way%/*}/" -ef "$2" ]]; then
      _copies_error "$(_ac_term "$1") is a copy itself, and is not copied. Launch from the repository it was made from"
      return 1
    fi
    way="${way%/*}"
  done
}
copies_dir() {
  local dir="${SANDBOX_COPIES_DIR:-$HOME/ai-containers-copies}" real=""
  [[ "$dir" != \~ && "$dir" != \~/* ]] || dir="$HOME${dir#\~}"
  if [[ "$dir" != /* ]]; then
    _copies_error "SANDBOX_COPIES_DIR has to be an absolute path, or each folder you launch from would have other copies; it is: $(_ac_term "$dir")"
    return 1
  fi
  while [[ "$dir" == ?*/ ]]; do dir="${dir%/}"; done
  if [[ -L "$dir" ]]; then
    _copies_physical "$dir" real || real="the folder itself"
    _copies_error "the folder for the copies is a link, which can lead elsewhere the next time: $(_ac_term "$dir"). If you made it, name what it leads to: SANDBOX_COPIES_DIR=$(_ac_term "$real"). If not, remove the link"
    return 1
  elif [[ -e "$dir" && ! -d "$dir" ]]; then
    _copies_error "the folder for the copies is no folder: $(_ac_term "$dir"). Name another one: SANDBOX_COPIES_DIR in sandbox.local.env"
    return 1
  fi
  if _copies_physical "$dir" real; then dir="$real"
  elif _copies_physical "${dir%/*}/" real; then dir="${real%/}/${dir##*/}"; fi
  printf '%s\n' "$dir"
}

# _copies_rm <path>: removes a copy, which may hold locked files, or folders that nobody
# may write to. As copy-make.sh's remove() does, which says why each step is there.
_copies_rm() {
  rm -rf -- "${1:?}" 2>/dev/null && return 0
  {
    ! command -v chflags >/dev/null 2>&1 || chflags -R nouchg,nouappnd "$1"
    /usr/bin/find "$1" -acl ! -type l -exec /bin/chmod -N {} +
    [[ -L "$1" ]] || chmod -R u+rwX "$1"
  } 2>/dev/null || true
  # With Docker Desktop on a Mac a folder that a container had something mounted over, as a look has, cannot
  # be removed for some tenths of a second after that, whatever its rights are.
  local end=$(( SECONDS + 5 ))
  until rm -rf -- "${1:?}"; do
    [[ "$OSTYPE" == darwin* ]] && (( SECONDS < end )) || return 1
    sleep 0.1
  done
}
# _copies_away <path>…: the same for each that is there. 1 where one stays, which is in
# _copies_text then.
_copies_away() {
  local path
  for path; do
    [[ -e "$path" || -L "$path" ]] || continue
    _copies_rm "$path" 2>/dev/null || { _copies_text="$path"; return 1; }
  done
}
# _copies_forget <n> <repository>: removes what is on record of a copy that is not there any
# more, but for original.<repository> and making.<repository>.
_copies_forget() {
  local recs="${COPIES_PROJECT:?}/.sets/${1:?}"
  rm -f -- "${recs:?}/folder.${2:?}" "${recs:?}/path.$2" "${recs:?}/made.$2" "${recs:?}/told.$2" "${recs:?}/gits.$2" "${recs:?}/over.$2" "${recs:?}/launcher.$2"
  _copies_newer_goes "$1"
}
# A set with a twin has a file of this name beside its copies. A launcher from before there were twins
# (main until 2026-12-28) would find such a set free, and remove it with what is in the twin and not
# committed. It knows of no such file in a set's folder, so it says that the set could not be checked,
# with this name, and leaves it alone. Only a plain file counts as that: a copy of a repository that is
# called so is a copy, and in such a set there is no twin.
_copies_newer=@needs-a-newer-ai-containers
_copies_is_newer() { [[ "${1##*/}" == "$_copies_newer" && -f "$1" && ! -L "$1" ]]; }   # <path in a set's folder>
# _copies_newer_goes <n>: removes it, where no copy of the set has a twin any more.
_copies_newer_goes() {
  local at
  for at in "$COPIES_PROJECT/.sets/$1/launcher."* "$COPIES_PROJECT/.sets/$1/launcher"/*; do [[ ! -e "$at" && ! -L "$at" ]] || return 0; done
  [[ -L "$COPIES_PROJECT/$1" ]] || ! _copies_is_newer "$COPIES_PROJECT/$1/$_copies_newer" || rm -f -- "${COPIES_PROJECT:?}/${1:?}/$_copies_newer"
}
# _copies_parts <n> <repository>: sets _copies_part, all the folders of one copy: its own, what
# the container gets for settings, those that it was made with, and the twin's.
_copies_part=()
_copies_parts() {
  _copies_part=("${COPIES_PROJECT:?}/${1:?}/${2:?}" "$COPIES_PROJECT/.sets/$1/container/$2" "$COPIES_PROJECT/.sets/$1/as-made/$2" "$COPIES_PROJECT/.sets/$1/launcher/$2")
}

# ── Records ──────────────────────────────────────────────────────────────────

# _copies_read <record>: its text into _copies_text, without the last newline. 1 where
# there is no such record, 2 where it is a link, no file, empty, or may not be read.
_copies_text=""
_copies_read() {
  _copies_text=""
  if [[ -f "$1" && ! -L "$1" ]]; then
    { IFS= read -r -d '' _copies_text < "$1"; } 2>/dev/null || true
    _copies_text="${_copies_text%$'\n'}"
    [[ -z "$_copies_text" ]] || return 0
  fi
  [[ -e "$1" || -L "$1" ]] || return 1
  return 2
}
# _copies_put <record> <text> [replace]: writes a new record, whole or not at all: beside
# it first, then linked into its place, which fails where one is there; with `replace` it
# takes that one's place. Why it failed is in _copies_text then.
_copies_put() {
  local new="${COPIES_PROJECT:?}/.sets/.new.$BASHPID.$RANDOM" rc=0
  _copies_text="$(
    exec 2>&1
    [[ ! -d "$1" ]] || { printf 'a folder is in its place'; exit 1; }
    # On a full disk the kept answer of the set makes way: anybody can ask again.
    ( set -o noclobber; printf '%s\n' "$2" > "$new" ) 2>/dev/null \
      || { rm -f -- "${new:?}"; [[ "${1##*/}" == judged || ! -f "${1%/*}/judged" ]] || rm -f -- "${1%/*}/judged"; ( set -o noclobber; printf '%s\n' "$2" > "$new" ); } || exit 1
    if [[ -n "${3:-}" ]]; then mv -f -- "$new" "$1"; else ln -- "$new" "$1"; fi
  )" || rc=1
  rm -f -- "${new:?}"
  return "$rc"
}
# copies_room: whether the disk of the copies has some 100 KB left, which a look at a set needs.
copies_room() {
  local file="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM.room" rc=0
  { head -c 100000 /dev/zero > "$file"; } 2>/dev/null || rc=1
  rm -f -- "${file:?}"
  return "$rc"
}
# _copies_unrecorded: says why the last _copies_put failed.
_copies_unrecorded() {
  local more=""
  [[ "$_copies_text" != *'No space left'* ]] || more=". Free a few MB on that disk first"
  _copies_error "nothing can be recorded in $(_ac_term "$COPIES_PROJECT/.sets"): $(_ac_term "${_copies_text##*: }")$more"
}

# _copies_is_line <text>: whether it is one of _seed_proc's. A record that says anything else
# names no process, so nobody can say that its process is gone.
_copies_is_line() { [[ "$1" =~ ^[0-9]+\ [^[:space:]]+$ ]]; }
# _copies_self: sets _copies_me, the line that names this launch; 1 where the system does
# not say when it began.
_copies_me=""
_copies_self() {
  [[ -n "$_copies_me" ]] || _copies_me="$(_seed_proc "$$")"
  [[ -n "$_copies_me" ]]
}
# _copies_alive <line of _seed_proc>: whether that process still runs. Where the system
# does not say when it began, as on a machine too busy to start ps, but has a process of
# this number, it counts as running.
_copies_alive() {
  local now
  now="$(_seed_proc "${1%% *}")"
  [[ "$now" == "$1" ]] || { [[ -z "$now" ]] && { [[ "${1%% *}" == 1 ]] || kill -0 "${1%% *}" 2>/dev/null; }; }
}

# _copies_lock, _copies_unlock: one process of the project at a time comes past the first,
# for the moment in which the record of a launch that is gone makes way for another.
# Without it two launches could both find that record, and the slower one would remove
# what the faster one had just put there.
#   Each puts up a file with its own name, <process> <since when>, and goes on once it sees
# nobody else's. Of two that see each other, the one whose name comes later takes its file
# down for a moment. A file of a process that is gone can be removed at any time: no other
# process will ever have that name.
_copies_lock() {
  local LC_ALL=C dir="${COPIES_PROJECT:?}/.sets/.lock" i other busy first
  for (( i = 0; i < 400; i++ )); do
    [[ -d "$dir" ]] || mkdir -m 700 "$dir" 2>/dev/null || true
    { : > "$dir/$_copies_me"; } 2>/dev/null || return 1
    busy="" first=1
    for other in "$dir"/*; do
      other="${other##*/}"
      [[ "$other" != "$_copies_me" && -e "$dir/$other" ]] || continue
      if _copies_alive "$other"; then
        busy=1
        [[ ! "$other" < "$_copies_me" ]] || first=""
      else rm -f -- "${dir:?}/${other:?}"; fi
    done
    [[ -n "$busy" ]] || return 0
    [[ -n "$first" ]] || _copies_unlock
    sleep "0.0$(( RANDOM % 6 + 2 ))"
  done
  _copies_unlock
  return 1
}
_copies_unlock() { rm -f -- "${COPIES_PROJECT:?}/.sets/.lock/${_copies_me:?}"; }

# ── Commands that may hang ───────────────────────────────────────────────────

# copies_run <seconds> <command>…: what it says on both streams, by lines, into
# COPIES_OUT. Its status, or 124 where it was ended after that time.
#   bash loses the status of a process substitution that ends before it is on bash's list,
# which happens about once in a thousand short ones: `wait` then fails, and a docker that did
# well counts as one that does not answer. So nobody waits for it here. A shell stands
# between: it says first which process it is, runs the command as an ordinary job, and says
# last how that ended. Told to end, it ends its own job first; where TERM was ignored before the
# launch began (`trap '' TERM` in whoever started it) it hears nothing, and the job stays.
COPIES_OUT=()
_copies_running=""                 # the shell of one that a signal to this launch interrupted
# _copies_end_run: ends it, and only while it is still that process: were it gone, its number could
# be anybody's by now. By its parent as well: where a signal came during a read, bash reads nothing
# more in the EXIT trap, _seed_proc's neither.
_copies_end_run() {
  local process="${_copies_running%% *}"
  if [[ -n "$process" ]] \
    && [[ "$(_seed_proc "$process")" == "$_copies_running" || "$(ps -o ppid= -p "$process" 2>/dev/null)" =~ ^\ *"$BASHPID"$ ]]; then
    kill -TERM "$process" 2>/dev/null || true
  fi
  _copies_running=""
}
copies_run() {
  local end=$(( SECONDS + $1 )) fd process born="" line rc
  shift
  _copies_end_run
  COPIES_OUT=()
  exec {fd}< <(
    trap - EXIT
    exec 2>/dev/null
    rc="$(jobs -pr)"; callers=" ${rc//$'\n'/ } "           # the jobs of who called are listed here as well
    trap 'for rc in $(jobs -pr); do [[ "$callers" == *" $rc "* ]] || kill -KILL "$rc"; done; exit' TERM
    rc="$BASHPID"; printf '%s\n' "$(_seed_proc "$rc")"
    rc=0
    "$@" 2>&1 </dev/null &
    wait "$!" || rc=$?
    printf '\nstatus %s %s\n' "$BASHPID" "$rc"
  )
  process=$!
  LC_ALL=C IFS= read -r -t "$(( end - SECONDS ))" -u "$fd" born || true
  _copies_running="$born"
  while :; do
    rc=0 line=""
    (( SECONDS < end )) || { rc=142; break; }
    LC_ALL=C IFS= read -r -t "$(( end - SECONDS ))" -u "$fd" line || rc=$?
    [[ -z "$line" ]] || COPIES_OUT+=("$line")
    # What the command has left running can keep the pipe open, and speak later.
    [[ "$rc" == 0 && "$line" != "status $process "* ]] || break
  done
  exec {fd}<&-
  if (( rc > 128 )); then
    _copies_end_run
    return 124
  fi
  # Without its last line somebody ended the shell between, and nobody knows of the command.
  rc=1
  if (( ${#COPIES_OUT[@]} > 0 )) && [[ "${COPIES_OUT[-1]}" == "status $process "* ]]; then
    rc="${COPIES_OUT[-1]##* }"
    unset 'COPIES_OUT[-1]'
    _copies_running=""
  else _copies_end_run; fi
  return "$rc"
}

# ── Who has a set ────────────────────────────────────────────────────────────

# _copies_ask: asks docker which sets running containers have. Fills _copies_with, number
# → container. 1 where docker does not say, and why is in _copies_silent. A container
# that another home on this docker started has other copies; one that does not say whose
# it is counts.
declare -gA _copies_with=()
_copies_silent=""
_copies_ask() {
  local line label owner name mine rc=0
  local -a labels
  _copies_with=() _copies_silent=""
  command -v docker >/dev/null 2>&1 || { _copies_silent="there is no docker here"; return 1; }
  copies_run 20 docker ps --filter label=ai-containers.copyset \
    --format '{{.Label "ai-containers.copyset"}}|{{.Label "ai-containers.owner"}}|{{.Names}}' || rc=$?
  if (( rc != 0 )); then
    _copies_silent="${COPIES_OUT[0]:-docker ps failed}"
    (( rc != 124 )) || _copies_silent="docker ps did not come to an end"
    return 1
  fi
  mine="$(ai_containers_owner_known)" || mine=""
  for line in "${COPIES_OUT[@]}"; do
    IFS='|' read -r label owner name <<< "$line"
    [[ -z "$owner" || -z "$mine" || "$owner" == "$mine" ]] || continue
    [[ "$name" != ai-containers-copying-* ]] || name="a launch"
    IFS=, read -r -a labels <<< "$label"
    for label in "${labels[@]}"; do
      [[ "${label%/*}" == "${COPIES_PROJECT##*/}" ]] && copies_is_number "${label##*/}" || continue
      _copies_with[${label##*/}]="${name:-a container}"
    done
  done
}

# _copies_busy <n>: whether the records say that another process has the set, or do not
# say; then _copies_who has the words. Sets _copies_was, the text of the launch's record,
# and _copies_own, where that is this launch.
_copies_who="" _copies_was="" _copies_own=""
_copies_busy() {
  local rec="$COPIES_PROJECT/.sets/$1/launch" rc=0
  _copies_who="" _copies_was="" _copies_own=""
  _copies_self || true
  _copies_read "$rec" || rc=$?
  if (( rc == 2 )) || { (( rc == 0 )) && ! _copies_is_line "$_copies_text"; }; then
    _copies_who="somebody unknown, since this record says nothing: $rec (remove it if no container has the set)"
    return 0
  elif [[ -n "$_copies_text" ]]; then
    _copies_was="$_copies_text"
    if [[ "$_copies_was" == "$_copies_me" ]]; then _copies_own=1
    elif _copies_alive "$_copies_was"; then _copies_who="a launch"; return 0; fi
  fi
  # copy-make.sh goes on where the launch alone was killed.
  for rec in "$COPIES_PROJECT/.sets/$1"/making.*; do
    _copies_read "$rec" && [[ "$_copies_text" != "$_copies_me" ]] && _copies_alive "$_copies_text" || continue
    _copies_who="a launch"
    # On a Mac a copying inside the wall is on record as process 1's: see copies_ensure.
    [[ "$_copies_text" != "1 "* ]] || _copies_who="$_copies_resting"
    return 0
  done
  return 1
}
# copies_is <who has it, as copies_holder prints it>: what comes after "set 1 is".
_copies_resting="put aside until this Mac is started anew"
copies_is() { if [[ "$1" == "$_copies_resting" ]]; then printf '%s' "$1"; else printf 'in use by %s' "$1"; fi; }
copies_holder() {
  # The records first: a launch can end, but no container of a set starts without one.
  if ! _copies_busy "$1" && [[ -n "$_copies_own" ]]; then _copies_who="a launch"; fi
  _copies_ask || _copies_who="${_copies_who:-somebody unknown, since docker does not answer}"
  _copies_who="${_copies_with[$1]:-$_copies_who}"
  [[ -n "$_copies_who" ]] || return 1
  _ac_term "$_copies_who"; printf '\n'
}
COPIES_HOLDERS=()
copies_holders() {
  local n silent=""
  local -a who=()
  COPIES_HOLDERS=()
  copies_sets
  # The records first, as above.
  for n in "${COPIES_SETS[@]}"; do
    if ! _copies_busy "$n" && [[ -n "$_copies_own" ]]; then _copies_who="a launch"; fi
    who[n]="$_copies_who"
  done
  _copies_ask || silent="somebody unknown, since docker does not answer"
  for n in 0 "${COPIES_SETS[@]}"; do
    _copies_who="${_copies_with[$n]:-${who[n]:-$silent}}"
    [[ -z "$_copies_who" ]] || COPIES_HOLDERS[n]="$_copies_who"
  done
}

# _copies_name_it <n>, after _copies_take: puts the container's name into _copies_who where
# there is one. A record is looked at first and says "a launch" alone. Not where docker was
# asked by then and did not answer: it would be waited for once more.
_copies_name_it() { [[ -n "$_copies_silent" ]] || _copies_who="$(copies_holder "$1" || printf '%s' "$_copies_who")"; }
# _copies_sweep: removes the containers of looks and copyings that were interrupted. `docker
# run --rm` removes one that has run; where its client was ended between making and starting
# it, it stays for ever. Only one of this home and project, whose launch is gone, so that
# nobody waits for it; and never with -f, so that docker refuses one that runs. Once in a
# launch.
_copies_swept=""
_copies_sweep() {
  local line id owner label mine kind
  local -a left=()
  [[ -z "$_copies_swept" ]] || return 0
  _copies_swept=1
  mine="$(ai_containers_owner_known)" || return 0
  for kind in judge copying; do
    copies_run 10 docker ps --all --filter "label=ai-containers.$kind" --filter status=created --filter status=exited \
      --format '{{.ID}}|{{.Label "ai-containers.owner"}}|{{.Label "ai-containers.'"$kind"'"}}' || return 0
    for line in "${COPIES_OUT[@]}"; do
      IFS='|' read -r id owner label <<< "$line"
      [[ "$owner" == "$mine" && "${label%%/*}" == "${COPIES_PROJECT##*/}" ]] && _copies_is_line "${label#*/}" \
        && ! _copies_alive "${label#*/}" || continue
      left+=("$id")
    done
  done
  (( ${#left[@]} == 0 )) || copies_run 10 docker rm "${left[@]}" || true
}

# _copies_take <n> [new]: copies_hold, with who has it in _copies_who. With `new` also
# where docker does not answer, since nobody has a set that was not there.
_copies_take() {
  local dir="$COPIES_PROJECT/.sets/$1" i was own rc
  _copies_self || { _copies_error "the system does not say when this launch began (ps), so it cannot be recorded. Try again"; return 2; }
  for (( i = 0; i < 5; i++ )); do
    ! _copies_busy "$1" || return 1
    was="$_copies_was" own="$_copies_own"
    if ! _copies_ask && [[ -z "${2:-}" ]]; then _copies_who="somebody unknown, since docker does not answer"; return 1; fi
    _copies_who="${_copies_with[$1]:-}"
    [[ -z "$_copies_who" ]] || return 1
    if [[ -z "$own" ]]; then
      _copies_who="a launch"
      _copies_lock || { _copies_error "$(_ac_term "$COPIES_PROJECT/.sets") cannot be written, or other launches do not make way there"; return 2; }
      rc=0; _copies_replace "$dir" "$was" || rc=$?
      _copies_unlock
      (( rc != 2 )) || { _copies_unrecorded; return 2; }
      (( rc == 0 )) || continue                            # something changed: look again
    fi
    _copies_who=""
    _copies_tidy "$1"
    # Small files of launches that were stopped while they wrote, after a day; in minutes,
    # since not every find counts days alike. A *.now has a false date, and one of another
    # launch can be in use.
    find "${COPIES_PROJECT:?}/.sets" -maxdepth 1 -type f \( -name '.new.*' -o -name '.asked.*' \) \
      \( -mmin +1440 ! -name '*.now' -o -cmin +1440 \) -exec rm -f -- {} + 2>/dev/null || true
    find "${COPIES_PROJECT:?}/.sets" -maxdepth 1 -type d -name '.asked.*' -mmin +1440 -exec rm -rf -- {} + 2>/dev/null || true
    [[ -n "$_copies_silent" ]] || _copies_sweep
    return 0
  done
  return 1
}
# _copies_replace <folder of records> <text>, inside the lock: puts this launch's record in
# the place of the one with that text, or of none. 1 where there is another by now; 2 where
# it cannot be written.
_copies_replace() {
  local rc=0
  [[ -d "$1" ]] || _copies_text="$(mkdir -m 700 "$1" 2>&1)" || [[ -d "$1" ]] || return 2
  _copies_read "$1/launch" || rc=$?
  [[ "$rc" != 2 && "$_copies_text" == "$2" ]] || return 1
  (( rc == 1 )) || rm -f -- "${1:?}/launch"
  _copies_put "$1/launch" "$_copies_me" && return 0
  # A launch that gives an empty set back can have removed the folder just now.
  [[ -d "$1" && ! -e "$1/launch" ]] || return 1
  return 2
}
copies_hold() { _copies_take "$1"; }
# _copies_let_go <n>: drops this launch's record, and the number where nothing was made.
_copies_let_go() {
  local dir="${COPIES_PROJECT:?}/.sets/${1:?}"
  _copies_read "$dir/launch" && [[ "$_copies_text" == "$_copies_me" ]] || return 0
  rm -f -- "${dir:?}/launch" "${dir:?}/described"
  _copies_newer_goes "$1"
  rmdir "${COPIES_PROJECT:?}/${1:?}" "${dir:?}/container" "${dir:?}/as-made" "${dir:?}/launcher" "${dir:?}" 2>/dev/null || true
}
copies_release() {
  local n
  _copies_end_run
  [[ -n "$COPIES_PROJECT" ]] && _copies_self || return 0
  if [[ -n "${1:-}" ]]; then
    ! copies_is_number "$1" || _copies_let_go "$1" || true
    return 0
  fi
  _copies_repo_over
  # Of a look, or of the making of a twin, that was ended.
  _copies_away "${COPIES_PROJECT:?}/.sets/.asked.${$:?}."*.lists "${COPIES_PROJECT:?}/.sets/.asked.${$:?}."*.twin || true
  copies_sets
  for n in "${COPIES_SETS[@]}"; do _copies_let_go "$n"; done
}

# _copies_tidy <n>, of a set that this launch holds: removes what is left of a copy that
# was never finished, and nothing else. In doubt it stays, and the set is not free.
_copies_tidy() {
  local rec name half was recs="${COPIES_PROJECT:?}/.sets/${1:?}"
  for rec in "$recs"/making.*; do
    name="${rec##*/making.}"
    _copies_named "$name" && _copies_read "$rec" || continue
    _copies_is_line "$_copies_text" && [[ "$_copies_text" != "$_copies_me" ]] && ! _copies_alive "$_copies_text" || continue
    if [[ ! -e "$recs/original.$name" && ! -L "$recs/original.$name" ]]; then
      # Of one in a volume this record says that it is half a copy (_copies_volumes_tidy).
      [[ ! -e "$recs/volume.$name" && ! -L "$recs/volume.$name" ]] || continue
      was=""
      _copies_parts "$1" "$name"
      for half in "${_copies_part[@]}"; do [[ ! -e "$half" && ! -L "$half" ]] || was=1; done
      if ! _copies_away "${_copies_part[@]}"; then
        _copies_say "half a copy, left by a launch that was stopped, cannot be removed; remove it by hand: $(_ac_term "$_copies_text")"
        continue
      fi
      [[ -z "$was" ]] || _copies_say "set $1: half a copy of $(_ac_term "$name"), left by a launch that was stopped, is removed"
      _copies_forget "$1" "$name"
    fi
    rm -f -- "${rec:?}"
  done
  _copies_volumes_tidy "$1"
  # Docker makes no folder to mount a twin at in a look, where the copy is read-only. A git on
  # this computer can have removed it. In that very folder: what is in its place by then gets none.
  for rec in "$recs"/launcher/*/.ai-containers; do
    name="${rec%/.ai-containers}"; name="$COPIES_PROJECT/$1/${name##*/}"
    [[ ! -d "$rec" || -L "$name" || ! -d "$name" || -e "$name/.ai-containers" || -L "$name/.ai-containers" ]] \
      || ( cd -P -- "$name" && [[ "$PWD" == "$name" ]] && mkdir -- ./.ai-containers ) 2>/dev/null || true
  done
}

# ── The project's folder, and what is in it ──────────────────────────────────

# _copies_claimable <folder>: whether it is not there, or holds nothing, or only the
# beginnings of a project's folder that no launch has put its name in.
_copies_claimable() {
  local entry
  [[ ! -L "$1" && ! -L "$1/.sets" ]] || return 1
  [[ -e "$1" ]] || return 0
  [[ -d "$1" ]] || return 1
  for entry in "$1"/* "$1"/.[!.]* "$1"/..?* "$1"/.sets/* "$1"/.sets/.[!.]*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    case "$entry" in
      "$1"/.DS_Store|"$1"/.sets|"$1"/.sets/.new.*) ;;
      *) return 1 ;;
    esac
  done
}
# _copies_note <folder for the copies>: remembers it for the launches of all projects.
_copies_note() {
  local real="" line end=""
  _copies_physical "$1" real || return 0
  if [[ -f "$copies_dirs_file" && ! -L "$copies_dirs_file" && -r "$copies_dirs_file" ]]; then
    while LC_ALL=C IFS= read -r line; do [[ "$line" != "$real" ]] || return 0; done < "$copies_dirs_file"
    end="$(tail -c 1 "$copies_dirs_file")"                  # nothing where the last line has its end
  fi
  { [[ ! -L "$copies_dirs_file" && ( ! -e "$copies_dirs_file" || -r "$copies_dirs_file" ) && "$real" != *$'\n'* ]] && mkdir -p "$ai_containers_root" \
      && printf '%s%s\n' "${end:+$'\n'}" "$real" >> "$copies_dirs_file"; } 2>/dev/null \
    || _copies_say "$(_ac_term "$copies_dirs_file") cannot be read and written, so launches of other projects do not know that there are copies in $(_ac_term "$real")"
}
# _copies_is_mine <folder> <launcher directory>
_copies_is_mine() {
  [[ ! -L "$1" && ! -L "$1/.sets" ]] && _copies_read "$1/.sets/project" || return 1
  [[ "$_copies_text" == "$2" || "$_copies_text" -ef "$2" ]]
}
# In the C locale: tr, which replaces the letters, counts them by the locale.
copies_names() (
  export LC_ALL=C
  name="${1%/*}"; name="$(sanitize_volume_token "${name##*/}")"; name="${name#"${name%%[A-Za-z0-9]*}"}"
  tag="$(workcopy_tag "$1")"
  printf '%s\n' "${name:-workspace}" "${name:-workspace}_${tag##*_}"
)
# _copies_origin <file of settings>: sets _copies_text to the address of origin in it, without
# what stands before an @: a copy's has no password. Empty where none is known.
_copies_origin() {
  local LC_ALL=C entry rest host
  local -a its=()
  _copies_text=""
  [[ -f "$1" && ! -L "$1" && -r "$1" ]] && (( $(wc -c < "$1") <= 262144 )) && _copies_entries "$1" its || return 0
  for entry in "${its[@]}"; do
    [[ "$entry" == remote.origin.url$'\n'* ]] || continue
    _copies_text="${entry#*$'\n'}"
    if [[ "$_copies_text" == *://* ]]; then
      rest="${_copies_text#*://}" host="${rest%%/*}"
      _copies_text="${_copies_text%%://*}://${host##*@}${rest#"$host"}"
    fi
    return 0
  done
}
# _copies_was <folder> [<original>…]: whether the project of COPIES_PROJECT, another one than
# this launch's, can be the one that is in <folder> now. 0 where the copy of its own folder says
# so, by the address that it comes from, or its name where that is not known; 3 where it has
# none, and another repository is in both; 1 where not, or where it is still there or holds no
# set. Sets _copies_line to what is said of it.
_copies_was() {
  local LC_ALL=C was n i own="" both="" from to one
  local -a sets=()
  [[ ! -L "$COPIES_PROJECT" && ! -L "$COPIES_PROJECT/.sets" ]] && _copies_read "$COPIES_PROJECT/.sets/project" || return 1
  was="${_copies_text%/.ai-containers}"
  [[ "$_copies_text" == /*/.ai-containers && ! -e "$_copies_text" && ! -L "$_copies_text" ]] || return 1
  copies_sets; sets=("${COPIES_SETS[@]}")
  (( ${#sets[@]} > 0 )) || return 1
  for n in "${sets[@]}"; do
    _copies_list "$n"
    for i in "${!_copies_names[@]}"; do
      if [[ "${_copies_originals[i]}" == "$was" ]]; then own=1; elif [[ -n "$both" ]]; then continue; fi
      _copies_origin "$COPIES_PROJECT/.sets/$n/container/${_copies_names[i]}/config"; from="$_copies_text"
      for one in "$@"; do
        _copies_origin "$one/.git/config"; to="$_copies_text"
        if [[ -n "$from" && -n "$to" ]]; then [[ "$from" == "$to" ]] || continue
        else [[ "${_copies_originals[i]##*/}" == "${one##*/}" ]] || continue; fi
        both=1
        [[ -z "$own" ]] || break 3
      done
      [[ -z "$own" ]] || return 1
    done
  done
  [[ -n "$both" ]] || return 1
  n="${#sets[@]} sets"; (( ${#sets[@]} > 1 )) || n="1 set"
  i="is not there any more"; [[ ! -d "$was" ]] || i="has no .ai-containers any more"
  _copies_line="$(_ac_term "$was") had $n of copies, and $i. If this is the same project, end this container and take them along: ./copies.sh gc here, then ./project.sh mv $(_ac_term "$(_ac_q "$was")") $(_ac_term "$(_ac_q "$1")") in your ai-containers folder"
  [[ -n "$own" ]] || return 3
}
# _copies_moved <launcher directory> [<original>…]: for a project that gets its folder now. Its
# own can have been moved by hand, and nothing else would name the sets that it had there.
_copies_moved() {
  local new="$COPIES_PROJECT" folder line rc COPIES_PROJECT _copies_line=""
  local -a perhaps=()
  for folder in "${new%/*}"/*/; do
    COPIES_PROJECT="${folder%/}" rc=0
    [[ "$COPIES_PROJECT" != "$new" ]] || continue
    _copies_was "${1%/*}" "${@:2}" || rc=$?
    case "$rc" in
      0) _copies_say "$_copies_line"; return 0 ;;
      3) perhaps+=("$_copies_line") ;;
    esac
  done
  for line in "${perhaps[@]}"; do _copies_say "$line"; done
}
copies_project() {
  local launcher="" dir name base tag original real="" make="${2:-}" why="" rc
  COPIES_PROJECT=""
  _copies_physical "$1" launcher || { _copies_error "the launcher directory may not be entered: $(_ac_term "$1")"; return 2; }
  dir="$(copies_dir)" || return 2
  if [[ -n "$make" ]]; then
    for original in "${launcher%/*}/" "${@:3}"; do
      ! _copies_physical "$original" real || _copies_apart "$real" "$dir" || return 2
    done
  fi
  { IFS= read -r base; IFS= read -r tag; } < <(copies_names "$launcher")
  for name in "$base" "$tag"; do
    _copies_is_mine "$dir/$name" "$launcher" || continue
    _copies_note "$dir"
    COPIES_PROJECT="$dir/$name"
    return 0
  done
  [[ -n "$make" ]] || return 1

  # shellcheck disable=SC2174  # what lies above the folder is not for this to close
  if [[ -d "$dir" ]] || why="$(mkdir -p -m 700 -- "$dir" 2>&1)"; then
    _copies_note "$dir"
    for name in "$base" "$tag"; do
      if ! _copies_claimable "$dir/$name"; then
        # Another first launch of this project can have made it since the look above.
        ! _copies_is_mine "$dir/$name" "$launcher" || { COPIES_PROJECT="$dir/$name"; return 0; }
        rc=0; _copies_read "$dir/$name/.sets/project" || rc=$?
        (( rc != 2 )) || _copies_say "$(_ac_term "$dir/$name") does not say whose sets it holds, and is left alone: its file .sets/project should name a launcher directory"
        continue
      fi
      # Another launch can make the same folders at this moment.
      why="$(
        exec 2>&1
        for real in "$dir/$name" "$dir/$name/.sets"; do [[ -d "$real" ]] || mkdir -m 700 -- "$real" || [[ -d "$real" ]] || exit 1; done
        chmod 700 "$dir/$name" "$dir/$name/.sets"
      )" || break
      COPIES_PROJECT="$dir/$name"
      _copies_put "$dir/$name/.sets/project" "$launcher" || why="$_copies_text"
      if _copies_is_mine "$dir/$name" "$launcher"; then _copies_moved "$launcher" "${@:3}"; return 0; fi
      COPIES_PROJECT=""
      # Taken meanwhile by another project of the same name, or not to be written at all.
      [[ -e "$dir/$name/.sets/project" ]] || break
      why=""
    done
  fi
  if [[ -n "$why" ]]; then
    _copies_error "the folder for the copies cannot be written: $(_ac_term "$dir"): $(_ac_term "${why##*: }"). Name another one: SANDBOX_COPIES_DIR in sandbox.local.env"
  else
    _copies_error "$(_ac_term "$base") and $(_ac_term "$tag") in $(_ac_term "$dir") both belong to something else. Name another folder: SANDBOX_COPIES_DIR in sandbox.local.env"
  fi
  return 2
}

copies_is_number() { [[ "$1" == [123456789]* && "$1" != *[!0123456789]* && ${#1} -le 6 ]]; }
COPIES_SETS=()
copies_sets() {
  local entry
  local -a there=()
  COPIES_SETS=()
  [[ -n "$COPIES_PROJECT" ]] || return 0
  for entry in "$COPIES_PROJECT"/[1-9]* "$COPIES_PROJECT"/.sets/[1-9]*; do
    [[ -e "$entry" || -L "$entry" ]] && copies_is_number "${entry##*/}" || continue
    there[${entry##*/}]=1
  done
  COPIES_SETS=("${!there[@]}")                              # an array's own order is ascending
}
# _copies_named <name>: whether a copy can be called so. @ and * would name all elements
# of an array.
_copies_named() { [[ -n "$1" && "$1" != . && "$1" != .. && "$1" != [@*] && "$1" != *[[:cntrl:]]* ]]; }

# _copies_list <n>: the finished copies, into _copies_names and _copies_originals. One
# whose folder somebody removed is none, nor is a link in its place. _copies_volumes has a 1
# for each that is in a Docker volume (copies-volumes.sh), whether that is there or not: docker
# is not asked here. Such a copy has no folder, so whoever goes by a path has to ask for that.
_copies_names=() _copies_originals=() _copies_volumes=()
_copies_list() {
  local rec name
  _copies_names=() _copies_originals=() _copies_volumes=() _copies_lost=()
  [[ ! -L "$COPIES_PROJECT/$1" ]] || return 0
  for rec in "$COPIES_PROJECT/.sets/$1"/original.*; do
    name="${rec##*/original.}"
    _copies_named "$name" && _copies_read "$rec" || continue
    if [[ "$_copies_text" == @* ]]; then _copies_volumes+=(1)
    elif [[ -d "$COPIES_PROJECT/$1/$name" && ! -L "$COPIES_PROJECT/$1/$name" ]]; then _copies_volumes+=("")
    else continue; fi
    _copies_names+=("$name") _copies_originals+=("$_copies_text")
  done
}
# _copies_in_volumes, _copies_in_folders: whether one of the listed copies is there.
_copies_in_volumes() { [[ "${_copies_volumes[*]}" == *1* ]]; }
_copies_in_folders() { local one; for one in "${_copies_volumes[@]}"; do [[ -n "$one" ]] || return 0; done; return 1; }
# _copies_same <original> <original>: whether the two are one. That of a volume, @<repository>,
# is no path: a folder of that name can be in the folder that somebody launches from.
_copies_same() { [[ "$1" == "$2" || ( "$1" == /* && "$2" == /* && "$1" -ef "$2" ) ]]; }
copies_for_container() {
  local dir="$COPIES_PROJECT/.sets/$1/container/$2"
  [[ -e "$dir" || -L "$dir" ]] || return 1
  printf '%s\n' "$dir"
}

# ── The twin of a copy's .ai-containers ──────────────────────────────────────

# _copies_twin_of <n> <repository>: sets _copies_twin, the folder that the twin is in. 1 where there
# was never one; 2 where it cannot be mounted, and what the copy itself has there does not stand
# for it, with the reason in _copies_text. Docker follows a link in the place that it mounts at.
_copies_twin=""
_copies_twin_of() {
  local recs="$COPIES_PROJECT/.sets/$1" at own="$COPIES_PROJECT/$1/$2/.ai-containers"
  _copies_twin="$recs/launcher/$2"
  for at in "$recs/launcher" "$_copies_twin" "$_copies_twin/.ai-containers"; do
    [[ ! -L "$at" && ( ! -e "$at" || -d "$at" ) ]] || { _copies_text="$at is a link, or no folder"; return 2; }
  done
  if [[ ! -d "$_copies_twin/.ai-containers" ]]; then
    [[ -e "$_copies_twin" || -e "$recs/launcher.$2" ]] || return 1
    _copies_text="$_copies_twin/.ai-containers is not there any more"
    return 2
  elif [[ -L "$own" || ! -d "$own" ]]; then _copies_text="$own is a link, or no folder, so nothing can be mounted there"; return 2; fi
}
# _copies_fill <step> <copy's own> <new folder>, for copies_run, which ends one program: a step of
# making a twin. What git has brought there is the team's, and a launch with copies off that was
# given this copy by hand can have had it writable. So no link is followed, nothing is opened that
# can hold up a launch, and no file may have more than 1 GB.
#   sums: what each file was, by which _copies_judge_prog tells whether somebody changed it since; of
# a link where it leads. Of the new folder, which has what was read: so a change that somebody made
# while it was read counts as one. git makes them, since it is on each computer and in the image. A
# checksum, or "-> " and the place with a dot behind it, and the name; each with a zero byte at its end.
#   filters: prints a file that goes through a filter. To git each file of a twin is one that was
# touched, so it runs the filter to compare them: where the image does not have that program no
# git status works any more, and copy-judge.sh cannot say that nothing changed (tried with real
# containers, 2026-12-28). git is asked for the attributes alone, in a folder made for that,
# beside the new twin: it has no settings, and of the copy only its files of attributes.
_copies_fill() {
  local copy="${2%/*}" at sum LC_ALL=C
  case "$1" in
    git) exec find "$2" -iname .git -print -quit ;;
    odd) exec find "$2" ! -type f ! -type d ! -type l -print -quit ;;
    copy) ulimit -f 1048576; mkdir -m 700 -- "$3" || exit 1; exec cp -RPp -- "$2" "$3/.ai-containers" ;;
    unlock) ! command -v chflags >/dev/null 2>&1 || exec chflags -R nouchg,nouappnd "$3/.ai-containers" ;;
    open) exec chmod -R u+rwX "$3/.ai-containers" ;;
    sums)
      cd -- "$3" && find .ai-containers -type f -print0 > names || exit 1
      if [[ -s names ]]; then GIT_DIR=/dev/null xargs -0 git hash-object --no-filters -- < names; fi > hashes || exit 1
      while IFS= read -r -d '' at; do
        IFS= read -r sum <&3 && printf '%s\0%s\0' "$sum" "$at" || exit 1
      done < names 3< hashes > sums || exit 1
      find .ai-containers -type l -print0 > names || exit 1
      # -n, here and below, since a Mac's readlink puts no end of line behind a text that ends in one
      # itself: "x" and that would be one and the same. As every other readlink prints it, for `hidden`.
      while IFS= read -r -d '' at; do printf -- '-> %s\0%s\0' "$(readlink -n "$at"; printf '\n.')" "$at" || exit 1; done < names >> sums || exit 1
      rm -f -- names hashes ;;
    filters)
      set -o pipefail
      mkdir "$3/git" "$3/git/objects" "$3/git/refs" "$3/git/info" && echo 'ref: refs/heads/none' > "$3/git/HEAD" || exit 1
      for at in .gitattributes .git/info/attributes; do
        [[ ! -L "$copy/.git" && ! -L "$copy/.git/info" ]] || { echo "its .git is not in order"; exit 1; }
        [[ -e "$copy/$at" || -L "$copy/$at" ]] || continue
        [[ -f "$copy/$at" && ! -L "$copy/$at" ]] || { echo "its $at is no plain file"; exit 1; }
        head -c 1048576 < "$copy/$at" > "$3/${at/#.git\//git/}" || exit 1
      done
      unset GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_NAMESPACE GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
      cd -- "$3" && find .ai-containers -type f -print0 \
        | GIT_DIR="$3/git" GIT_WORK_TREE="$3" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ATTR_NOSYSTEM=1 git -c core.attributesFile=/dev/null check-attr -z --stdin filter \
        | LC_ALL=C tr '\n\000' '?\n' | LC_ALL=C awk 'NR % 3 == 1 { path = $0 } NR % 3 == 0 && !/^(unspecified|unset|set)$/ && !told++ { print path }' ;;
  esac
}
# _copies_tied <folder of a twin>, for copies_run: a file in the twin that is one with a file outside
# of it, by a hard link. No container can make such a one, but a tool can that saves room by
# tying equal files together: the twin's sandbox.sh and your own are equal, and what a container
# writes into the one would be in the other. Two names in the twin are nobody else's matter. A
# folder that nobody may enter has kept that tool out as well.
_copies_tied() {
  cd -- "$1" || exit 1
  { find ./.ai-containers -type f -links +1 -exec ls -lidq {} + 2>/dev/null || true; } | LC_ALL=C awk '
    { names[$1]++; links[$1] = $3; path[$1] = substr($0, index($0, " ./.ai-containers/") + 3) }
    END { for (i in names) if (names[i] < links[i]) { print path[i]; exit } }'
}
# _copies_say_newer <n>: puts the file for older launchers there. 1 where it cannot be written.
_copies_say_newer() {
  local file="$COPIES_PROJECT/$1/$_copies_newer"
  _copies_is_newer "$file" || _copies_put "$file" "The containers of this set have a folder .ai-containers of their own, which ai-containers keeps in .sets, beside this folder.
Because of this file an older version, which does not know of it, leaves the set alone. It goes with the set." && return 0
  printf '%s\n' "$_copies_text" >&2
  return 1
}
# _copies_untie <folder of a twin>: the command after which each name in it is a file of its own, as cp
# makes them, for as many as there are. A second name can also lie in a folder there that is closed.
# The old folder goes last: rm can stop half-way, at a file that somebody has locked. mkdir comes first,
# so that the same line, typed again after cp was stopped, ends there: cp would go on into that folder.
_copies_untie() {
  local at new="$1/untied" old="$1/tied"
  while [[ -e "$new" || -L "$new" ]]; do new+=.2; done
  while [[ -e "$old" || -L "$old" ]]; do old+=.2; done
  at="$(_copies_word "$1/.ai-containers")" new="$(_copies_word "$new")" old="$(_copies_word "$old")"
  printf 'mkdir %s && chmod -R u+rwX %s && cp -RPp %s/. %s && mv %s %s && mv %s %s && rm -r %s' "$new" "$at" "$at" "$new" "$at" "$old" "$new" "$at" "$old"
}
# _copies_made <new twin>: its `made`, with the line for _copies_says_date.
_copies_made() {
  local date
  : > "$1/now" && touch -r "$1/now" "$1/made" && date="$(_copies_own_date "$1/made")" || return 1
  printf 'MOMENT\t%s\n' "$date" > "$1/made" && touch -r "$1/now" "$1/made" && rm -f -- "${1:?}/now"
}
COPIES_LAUNCHER=""
copies_launcher() {
  local recs="${COPIES_PROJECT:?}/.sets/${1:?}" own="$COPIES_PROJECT/$1/${2:?}/.ai-containers" new step at end=$(( SECONDS + _copies_limit )) rc=0 rest="" why=""
  COPIES_LAUNCHER=""
  _copies_twin_of "$1" "$2" || rc=$?
  if (( rc == 2 )); then
    # Between the two mv of _copies_untie. The last one is the newest, and nobody has removed any of it.
    for at in "$_copies_twin"/tied*; do [[ ! -d "$at" || -L "$at" ]] || rest="$at"; done
    if [[ "$_copies_text" == *' any more' && -n "$rest" ]]; then
      _copies_error "$(_ac_term "$_copies_text"), and a command that was stopped left it at $(_ac_term "$rest"). Put it back, and launch again"
      printf '       To undo it: mv %s %s\n' "$(_copies_word "$rest")" "$(_copies_word "$_copies_twin/.ai-containers")" >&2
    elif [[ "$_copies_text" == *' any more' ]]; then
      for at in "$_copies_twin" "$recs/launcher.$2"; do [[ ! -e "$at" ]] || rest+=" $(_copies_word "$at")"; done
      _copies_error "$(_ac_term "$_copies_text"), and what was changed in it and not committed went with it. It is not made again by itself, since older files would come back without a word. To have it made from what the copy has: rm -r$rest"
    else _copies_error "$(_ac_term "$_copies_text"). Put back what was there, or take another set: $(copies_again new)"; fi
    return 2
  elif (( rc == 1 )); then
    [[ -d "$own" && ! -L "$own" ]] || return 1
    # Its name begins with $$, for copies_release. The twin has its place in one step, or none.
    new="$COPIES_PROJECT/.sets/.asked.$$.$BASHPID.$RANDOM.twin"
    for step in git odd copy unlock open sums filters; do
      rc=0; copies_run "$(( end > SECONDS ? end - SECONDS : 0 ))" _copies_fill "$step" "$own" "$new" || rc=$?
      if (( rc == 124 )); then why="that took more than $_copies_limit s"
      # What stands before the last colon has a file's name in it.
      elif (( rc != 0 )); then why="${COPIES_OUT[0]:-$step failed (status $rc)}"; why="${why##*: }"
      elif [[ "$step" == git && -n "${COPIES_OUT[*]}" ]]; then why="it has a .git in it"
      elif [[ "$step" == odd && -n "${COPIES_OUT[*]}" ]]; then why="it has a pipe or a device in it"
      elif [[ "$step" == filters && -n "${COPIES_OUT[*]}" ]]; then why="$(copies_shown "${COPIES_OUT[0]}" 160) goes through a filter, as git-lfs and git-crypt have one"; fi
      [[ -z "$why" ]] || break
    done
    [[ -n "$why" ]] || why="$({ rm -rf -- "${new:?}/git" "${new:?}/.gitattributes" && _copies_made "$new" && _copies_say_newer "$1" && { [[ -d "$recs/launcher" ]] || mkdir -m 700 -- "$recs/launcher"; } && mv -- "$new" "$_copies_twin"; } 2>&1)" || why="${why:-it cannot be written}"
    if [[ -n "$why" ]]; then
      why="${why%%$'\n'*}"; _copies_away "$new" || true
      rmdir "${recs:?}/launcher" 2>/dev/null || true
      _copies_newer_goes "$1"
      _copies_say ".ai-containers of $(_ac_term "$2") is read-only in this container, since it could get none of its own: $(_ac_term "$why")"
      return 1
    fi
  fi
  [[ -e "$recs/launcher.$2" ]] || _copies_put "$recs/launcher.$2" "a folder for .ai-containers was made" || true
  _copies_say_newer "$1" 2>/dev/null || true
  rc=0; copies_run "$_copies_limit" _copies_tied "$_copies_twin" || rc=$?
  if (( rc != 0 )); then
    _copies_error "whether a file in $(_ac_term "$_copies_twin") is one with a file outside of it could not be told$( (( rc != 124 )) || printf ' in %s s' "$_copies_limit"), and its container could write that. Take another set: $(copies_again new)"
    return 2
  elif (( ${#COPIES_OUT[@]} > 0 )); then
    _copies_error "$(_ac_term "$_copies_twin")/$(copies_shown "${COPIES_OUT[0]}" 200) has a second name (a hard link) outside of that folder, or in a closed folder in it, so this container could write into another file of yours as well. A tool that saves room by tying equal files together does that. docs/container-copies.md (in your ai-containers folder) has more, under \"Two names for one file\""
    printf '       To undo it: %s\n' "$(_copies_untie "$_copies_twin")" >&2
    return 2
  fi
  # The folder is whole, so what a command of _copies_untie has left beside it is of no use any more, by
  # the names that it gives. Not by _copies_rm, which unlocks first: a file there can be the user's own.
  for at in "$_copies_twin"/tied* "$_copies_twin"/untied*; do [[ ! "${at##*/}" =~ ^(un)?tied(\.2)*$ ]] || rm -rf -- "${at:?}" 2>/dev/null || true; done
  COPIES_LAUNCHER="$_copies_twin/.ai-containers"
}

COPIES_REPOS=()
copies_repos() {
  local i
  COPIES_REPOS=()
  _copies_list "$1"
  for i in "${!_copies_names[@]}"; do COPIES_REPOS+=("${_copies_names[i]}" "${_copies_originals[i]}"); done
}
COPIES_MADE_OF=""
copies_made_of() {
  local n was
  COPIES_MADE_OF=""
  copies_sets
  for n in "${COPIES_SETS[@]}"; do
    _copies_list "$n"
    for was in "${_copies_originals[@]}"; do
      _copies_same "$was" "$1" || continue
      COPIES_MADE_OF="$n"; return 0
    done
  done
  return 1
}
# _copies_blank <n>: whether nothing was ever made in the set, or nothing is left.
_copies_blank() {
  local dir="$COPIES_PROJECT/$1" recs="$COPIES_PROJECT/.sets/$1" entry
  [[ ! -L "$dir" && ( ! -e "$dir" || ( -d "$dir" && -r "$dir" && -x "$dir" ) ) ]] || return 1
  _copies_list "$1"
  ! _copies_in_volumes || return 1                         # whether its volume is on record or not
  for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?* "$recs"/making.* "$recs"/volume.*; do
    [[ ! -e "$entry" && ! -L "$entry" || "$entry" == "$dir/.DS_Store" ]] || _copies_is_newer "$entry" || return 1
  done
}

# ── What is unfinished in a set ──────────────────────────────────────────────

# _copies_found: records as copies_judge prints them; those of ignored files in _copies_files.
_copies_found=() _copies_files=() _copies_singles=()
declare -gA _copies_singles_of=()
_copies_unread() { _copies_found+=("${1//[$'\n\t']/?}"$'\tWORK\t.\tunread\t'"${2//[$'\n\t']/?}"); }   # <repository> <why>

# _copies_strange <n>, after _copies_list: a record for each thing in the set's folder that
# is no finished copy, since nobody can say what is in it. Not for what is left of a copy
# that was being made: no container ever had it.
_copies_strange() {
  local dir="$COPIES_PROJECT/$1" recs="$COPIES_PROJECT/.sets/$1" entry name known
  _copies_volumes_lost "$1"
  if [[ -L "$dir" || ( -e "$dir" && ! ( -d "$dir" && -r "$dir" && -x "$dir" ) ) ]]; then
    _copies_unread "$1" "the set's folder is a link, or no folder, or may not be read"
    return
  fi
  for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    name="${entry##*/}"
    [[ "$name" != .DS_Store ]] && ! _copies_is_newer "$entry" || continue
    # Only beside such a copy, or half of one, which holds nothing: where the records are lost, this
    # file is all that tells of a volume.
    [[ "$name" != "$_copies_volumes_file" || ! -f "$entry" || -L "$entry" ]] || ! _copies_volumes_any "$1" || continue
    for known in "${_copies_names[@]}"; do [[ "$known" != "$name" ]] || continue 2; done
    if [[ ! -e "$recs/original.$name" && ! -L "$recs/original.$name" ]] && _copies_read "$recs/making.$name" \
      && _copies_is_line "$_copies_text" && ! _copies_alive "$_copies_text"; then continue; fi
    _copies_unread "$(copies_shown "$name")" "it is no copy that a launch has finished, or its record is lost"
  done
}

# copies_image: whether the image to judge in is there; asked, and built, once.
_copies_image_state="" _copies_image_opt=""
copies_image() {
  if [[ -z "$_copies_image_state" ]]; then
    if _copies_image_opt="$(ensure_seed_image && printf '%s' "$seed_selinux_opt")"; then _copies_image_state=there
    else _copies_image_state=missing; fi
  fi
  [[ "$_copies_image_state" == there ]]
}
# _copies_ignore: sets _copies_ignored_by, the user's own ignore file, without which what
# it hides would count as unfinished; empty where there is none. As git finds it, in the
# user's configuration alone, and without links, so that a link which leads to another file
# now gives another name. /dev/null and other devices are none.
_copies_ignored_by=""
_copies_ignore() {
  local file to folder=""
  file="$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CONFIG; cd / && git config --type=path --get core.excludesFile 2>/dev/null)" \
    || file="${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore"
  _copies_ignored_by=""
  [[ "$file" == /* && -f "$file" && -r "$file" ]] || return 0
  # Not by resolve_path(), which leaves links in where the system has no `readlink -f`.
  while [[ -L "$file" ]]; do to="$(readlink -n "$file" && printf .)"; to="${to%.}"; [[ "$to" == /* ]] || to="${file%/*}/$to"; file="$to"; done
  _copies_physical "${file%/*}/" folder || return 0
  _copies_ignored_by="${folder%/}/${file##*/}"
}
# _copies_moment: this one, in seconds with their fraction, as the copies' disk has it: what
# changes from now on has a later change time. 1 where the system does not say.
_copies_moment() {
  local file="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM.moment" now
  { : > "$file"; } 2>/dev/null || return 1
  now="$(_copies_date "$file")" || now=""
  rm -f -- "${file:?}"
  _copies_is_moment "$now" && printf '%s' "$now"
}
# _copies_date <file>: its date, in seconds with their fraction, as GNU's stat takes that, or
# macOS's. uutils' stat, which Ubuntu has since 25.10 with GNU's beside it, cuts a fraction to
# 100 ns: what changed just before the moment would be later than it. The touch of 25.10 misses
# one date in seventy by a little, so GNU's sets it, too, where there is one.
_copies_date() { LC_ALL=C gnustat -c %.9Y -- "$1" 2>/dev/null || LC_ALL=C stat -c %.9Y -- "$1" 2>/dev/null || LC_ALL=C stat -f %Fm -- "$1" 2>/dev/null; }
_copies_is_moment() { [[ "$1" =~ ^[1-9][0-9]*\.[0-9]{9}$ ]]; }
# _copies_dated <file> <moment>: makes it, with that date, so that find can tell what is later.
# 1 where it did not get it. A date a little before is as good, as of a touch that rounds: then
# more is later. Where the moment has no fraction the disk may keep none, and what changed in
# the same second counts, so it gets the second before.
_copies_dated() {
  local second="${2%.*}" fraction="${2#*.}" at is
  [[ "$fraction" != 000000000 ]] || second=$(( second - 1 ))
  TZ=UTC0 printf -v at '%(%Y-%m-%dT%H:%M:%S)T' "$second"
  { : > "$1" && { LC_ALL=C gnutouch -d "$at.${fraction}Z" -- "$1" || LC_ALL=C touch -d "$at.${fraction}Z" -- "$1"; }; } 2>/dev/null || return 1
  is="$(_copies_date "$1")" && _copies_is_moment "$is" || return 1
  [[ "${is%.*}" == "$second" ]] && ! _copies_later "$is" "$second.$fraction"
}
_copies_later() { (( ${1%.*} > ${2%.*} || ( ${1%.*} == ${2%.*} && 10#${1#*.} > 10#${2#*.} ) )); }   # <moment> <moment>

# _copies_walk <folder> <list> ["" | all | <file>]: for copies_run, has find write what
# copy-judge.sh has to know of a copy's folders, into <list>.found and, with a third argument,
# <list>.later: everything, or what has a later change time than that file's date. The head of
# copy-judge.sh says what is in them, and why the host does it. find opens no file and follows
# no link. It goes through once, since that can take twenty seconds on a busy Mac; the few names
# for the first list are written by a shell, so that two do not write to one file. <list>.closed
# gets the folders that nobody may list or enter, for copies_altered. What later means for a folder that
# something was mounted over is in _copies_over (_copies_mounted_over). With a fourth argument, only,
# it goes through .ai-containers in that folder alone, and with but through all else.
_copies_walk() {
  local from=.
  local -a wanted=(\( -type p -o -type b -o -type c -o -iname .git -o -iname HEAD -o -type l -path '*/.[gG][iI][tT]/*' \)) later=(-type s -o -print0)
  # shellcheck disable=SC2016  # the shell that find starts expands it
  local -a noting=(\( ! -type d -o -perm -500 -o -exec sh -c 'printf "%s\0" "$@" >> "$0"' "$2.closed" {} + \)) but=()
  case "${4:-}" in only) from=./.ai-containers ;; but) but=(-path ./.ai-containers -prune -o) ;; esac
  # In the copy, find and its shell are not to be looked for in the folder one is in.
  PATH="$(set -f; IFS=:; kept=""; for entry in $PATH; do [[ "$entry" != /* ]] || kept+=":$entry"; done; printf '%s' "${kept#:}")"
  [[ -x "$1" ]] || printf '.\0' > "$2.closed"
  cd -- "$1" && : > "$2.found" || exit 1
  export LC_ALL=C
  [[ -n "${3:-}" ]] || exec find "$from" "${but[@]}" "${noting[@]}" "${wanted[@]}" -print0 > "$2.found"
  [[ "$3" == all ]] || later=("${_copies_over[@]}" ! -cnewer "$3" -o "${later[@]}")
  # shellcheck disable=SC2016  # the shell that find starts expands it
  exec find "$from" "${but[@]}" "${noting[@]}" \( "${later[@]}" \) "${wanted[@]}" -exec sh -c 'printf "%s\0" "$@" >> "$0"' "$2.found" {} + > "$2.later"
}
# _copies_all_seen <status of a walk> <list>, right after it: whether it saw all but closed folders.
_copies_all_seen() {
  local line
  (( $1 != 0 )) || return 0
  (( $1 == 1 && ${#COPIES_OUT[@]} > 0 )) && [[ -s "$2.closed" ]] || return 1
  for line in "${COPIES_OUT[@]}"; do [[ "$line" == *': Permission denied' ]] || return 1; done
}
# _copies_lists <folder> <list> <moment, or ""> <seconds> <place> [<folder of its twin>]: the lists of a
# copy, each with its end, which says for which moment and folder it is, by the copy's place in
# the container. With 1 for the moment everything is later. A walk that did not see everything
# is one that copy-judge.sh says of what it was; so is a list that cannot be written, which has
# no end.
#   With a twin the lists have that in the place of the copy's own .ai-containers, as the container
# has: later is there what came after the twin was made. What the copy's own has goes to
# <list>.host.found, with all the rest of the copy, for git on this computer, which reads that; and
# all its names to <list>.own.later.
#   One that fails keeps no other from being gone through, but for want of time. unseen, of
# _copies_look_by, is set where the list for git on this computer can lack something that no
# <list>.closed names: then nobody may take it for all there is.
_copies_lists() {
  local rc=0 one=0 said="" than="${3:+$2.date}" end=$(( SECONDS + $4 )) part since
  unseen=""
  [[ "$3" != 1 ]] || than=all
  copies_run "$4" _copies_walk "$1" "$2" "$than" ${6:+but} || rc=$?
  said="${COPIES_OUT[0]:-}"
  _copies_all_seen "$rc" "$2" || unseen=1
  if [[ -n "${6:-}" ]]; then
    # Where the clock was set back since, or `made` has another date than it says, nobody can say what
    # came later.
    since="$6/made"; { : > "$2.now"; } 2>/dev/null && _copies_says_date "$since" && [[ -n "$(find "$2.now" -cnewer "$since" 2>/dev/null)" ]] || since=all
    [[ -n "$3" ]] || since=""
    for part in own twin; do
      (( rc != 124 )) || break
      if [[ "$part" == own ]]; then than="$1"; else than="$6"; fi
      one=0; copies_run "$(( end > SECONDS ? end - SECONDS : 0 ))" _copies_walk "$than" "$2.$part" "$([[ "$part" == own ]] && printf all || printf %s "$since")" only || one=$?
      (( one == 0 || ( rc != 0 && one != 124 ) )) || { rc="$one"; said="${COPIES_OUT[0]:-}"; }
      [[ "$part" == twin ]] || _copies_all_seen "$one" "$2.own" || unseen=1
    done
    # Each of what there is, whatever failed.
    cat "$2.found" "$2.own.found" > "$2.host.found" 2>/dev/null || unseen=1
    cat "$2.closed" "$2.own.closed" > "$2.host.closed" 2>/dev/null || true
    if ! { cat "$2.twin.found" >> "$2.found" && { [[ -z "$3" ]] || cat "$2.twin.later" >> "$2.later"; }; } 2>/dev/null && (( rc == 0 )); then rc=1 said="no room for the list"; fi
  fi
  {
    case "$rc" in
      0) [[ -z "$3" ]] || printf 'END %s %s\0' "$3" "$5" >> "$2.later"
         printf 'END %s\0' "$5" >> "$2.found" ;;
      124) printf 'FAILED it took more than %s s\0' "$_copies_limit" >> "$2.found" ;;
      *) printf 'FAILED %s\0' "${said:-find failed and did not say why}" >> "$2.found" ;;
    esac
  } 2>/dev/null || true
}

# What runs in the container: $1 is --first or empty; $2 is set where the unchanged ones of the
# single files that git ignores are wanted as well; then a repository, its place, the moment to
# compare ignored files with, and its lists, for each. What the script says on stderr can hold
# any name an agent gave a file, so it gets no repository's name before it, and a ? for all that
# could make a sentence of it.
#   Where the copy has a twin, its own .ai-containers is at <lists>.own: the container of the set never
# sees that, and so no git status tells of it. A file that is not what it was when the twin was made, by
# <lists>.sums, is somebody's work on this computer, unless the twin has it just so. Dates do not say
# that: Finder makes a .DS_Store in a folder that somebody opens, and a chmod or a copy to another disk
# gives new ones. One that is gone has nothing in it that could be lost.
# shellcheck disable=SC2016  # the container's bash expands it
_copies_judge_prog='
first="$1" all="$2"; shift 2
hidden() {
  local path other name sum i=0 one="" more="" own="$2.own" LC_ALL=C
  local -A was=()
  local -a files=() plain=() sums=()
  while IFS= read -r -d "" sum && IFS= read -r -d "" name; do was["/$name"]="$sum"; done < "$2.sums"
  while IFS= read -r -d "" path; do
    files+=("$path"); [[ ! -f "$path" || -L "$path" || ! -r "$path" ]] || plain+=("$path")
  done < <(find "$own" ! -type d ! -name .DS_Store -print0)
  # One that is not to be seen here is named too: nobody has compared it.
  while IFS= read -r -d "" path; do
    path="$own${path#./.ai-containers}"; [[ -e "$path" || -L "$path" || "$path" == */.DS_Store ]] || files+=("$path")
  done < "$own.later"
  if (( ${#plain[@]} > 0 )); then mapfile -t sums < <(printf "%s\0" "${plain[@]}" | GIT_DIR=/dev/null xargs -0 git hash-object --no-filters -- 2>/dev/null); fi
  (( ${#sums[@]} == ${#plain[@]} )) || sums=()
  for path in "${files[@]}"; do
    name=".ai-containers${path#"$own"}" sum=""; other="$3/$name"
    if [[ -L "$path" ]]; then sum="-> $(readlink -n "$path"; printf "\n.")"
    elif [[ "$path" == "${plain[i]:-}" ]]; then sum="${sums[i]:-}"; i=$(( i + 1 )); fi
    [[ -z "$sum" || "$sum" != "${was["/$name"]:-}" ]] || continue
    if [[ -L "$path" || -L "$other" ]]; then [[ ! -L "$path" || ! -L "$other" || "$(readlink -n "$path"; echo .)" != "$(readlink -n "$other"; echo .)" ]] || continue
    elif [[ -f "$path" && -f "$other" ]] && cmp -s "$path" "$other"; then continue; fi
    [[ -z "$one" ]] || { more=" and more"; break; }
    one="$name"
  done
  [[ -n "$one" ]] || return 0
  one="${one:0:160}"; printf "%s\tWORK\t.\thidden\t%s\n" "$1" "${one//[!A-Za-z0-9._\/-]/?}$more"
  [[ -z "$first" ]]
}
while (( $# > 0 )); do
  [[ -z "$4" || ! -d "$4.own" ]] || hidden "$1" "$4" "$2" || break
  # A moment that is still to come, since the clock was set back, would hide what is new.
  since="$3"; [[ -n "$4" || -z "$since" ]] || (( ${since%.*} <= $(date +%s) )) || since=1
  bash /copy-judge.sh "$2" ${4:+--walked "$4"} ${5:+--made-with "$5"} ${first:+"$first"} ${since:+--ignored "$since"} ${all:+--singles} 2>"$TMPDIR/err" | NAME="$1" awk "{ print ENVIRON[\"NAME\"] \"\t\" \$0; fflush() } /^WORK/ { work = 1 } END { exit work }"
  rc="${PIPESTATUS[*]}"
  tr -c "A-Za-z0-9._/\n-" "?" < "$TMPDIR/err" | cut -b 1-160 | while IFS= read -r line; do printf "\t%s\n" "$line"; done
  [[ -z "$first" || "$rc" == "0 0" ]] || break
  [[ -z "$all" || "$rc" != "0 "* ]] || printf "%s\tSINGLES\n" "$1"
  shift 5
done'

# _copies_into <file> <command>…: for copies_run, what the command says goes to the file. bash
# reads a pipe byte by byte, which takes a minute for the names of a large folder.
_copies_into() { exec "${@:2}" > "$1"; }
# _copies_made_rule: prints what copy-judge.sh knows a git directory by that the copy was not made with, for
# a look that asks nothing else: made_with, which goes by ROOT, MADE_WITH, TMP and PLACES, and calls an unread.
_copies_made_rule() { _copies_enter 2>/dev/null && awk '/^(made_with|up_two|shown)\(\) \{/ { on = 1 } on { print } /^}/ || (on && /^[a-z_]+\(\) \{.* \}$/) { on = 0 }' ./copy-judge.sh; }
# _copies_made_list <n> <repository> <file>: puts the list of the places that the copy was made with there, for
# copy-judge.sh, which says so where there is none.
_copies_made_list() { ! _copies_read "$COPIES_PROJECT/.sets/$1/container/$2/mounts" || ( set -o noclobber; printf '%s\n' "$_copies_text" > "$3" ) 2>/dev/null || true; }
# _copies_say_added <n> <original> <line of the rule>…: names those git directories. With one no set is free, so
# somebody has asked for this one by its number.
_copies_say_added() {
  local one
  for one in "${@:3}"; do _copies_say "in the copy of $2 in set $1, $one. git can go by settings and hooks there that a container has written, also by itself, as when it fetches"; done
}
# _copies_added <n> <repository> <original>, of a copy in a folder that a launch takes again: looks for such
# and names them. Not in a copy from before the list was on record. No git is asked, and no link followed.
# shellcheck disable=SC2016  # the shell that is started expands it
_copies_added_prog='
export LC_ALL=C; shopt -s nullglob dotglob; WALKED="" ROOT="$2" MADE_WITH="$3" TMP="$4"; declare -A PLACES=()
eval "$1" && declare -F made_with up_two shown >/dev/null || exit 1
unread() { printf "odd %s\n" "${2//[$'"'"'\n'"'"']/?}"; }
made_with; exit 0'
_copies_added() {
  local list="$COPIES_PROJECT/.sets/$1/container/$2/mounts" dir="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM.added" line rc=1
  local -a gits_added=()
  [[ -e "$list" || -L "$list" ]] || return 0
  if mkdir -m 700 -- "$dir" 2>/dev/null; then
    rc=0; copies_run 20 "${BASH:-bash}" -c "$_copies_added_prog" _ "$(_copies_made_rule)" "$COPIES_PROJECT/$1/$2" "$list" "$dir" || rc=$?
    rm -rf -- "${dir:?}"
  fi
  (( rc == 0 )) || { _copies_say "whether the copy of $3 in set $1 has git directories that it was not made with could not be told"; return 0; }
  for line in "${COPIES_OUT[@]}"; do [[ "$line" != "odd "* ]] || { line="${line#odd }"; gits_added+=("$(_ac_term "${line:0:300}")"); }; done
  _copies_say_added "$1" "$3" "${gits_added[@]}"
}
# _copies_look <n> [--first] [--ignored [--all]]: judges the set, into _copies_found, and what
# git ignores and is new or changed into _copies_files, which can be very much; with --all
# each single file that git ignores and that is neither into _copies_singles, and /<repository>
# into _copies_singles_of where those two have all of them. 0 where all of it was read. One
# container for the whole set; a second one only for copies that had the same place in the set's
# container, one after the other. Before it, each copy's folders are walked through here.
_copies_look() {
  # Its name begins with $$, which a subshell has too, for copies_release.
  local rc=0 lists="${COPIES_PROJECT:?}/.sets/.asked.$$.$BASHPID.$RANDOM.lists"
  _copies_look_by "$lists" "$@" || rc=$?
  _copies_rm "$lists" 2>/dev/null || true
  return "$rc"
}
# _copies_inside_one <name in a list>, _copies_inside_shut <the same>: with the variables of that one, which
# comes next: take it up, where it is what that one looks for. 1 where there are 500 of the first.
_copies_inside_one() {
  local path="$1"
  [[ "$path" == ./*/* && "$path" != */.[gG][iI][tT]/* ]] || return 0
  if [[ "$path" != */.[gG][iI][tT] ]]; then
    # With a commondir the other two are looked for where that leads.
    path="${path%/*}" real="$folder/${path#./}"
    [[ ( -e "$real/HEAD" || -L "$real/HEAD" ) && ( -e "$real/commondir" || ( -e "$real/objects" && -e "$real/refs" ) ) ]] || return 0
  fi
  path="${path#./}"
  [[ -z "${noted["/$path"]:-}" ]] || return 0
  (( ${#gits_there[@]} + ${#leading[@]} < 500 )) || { full=1; return 1; }
  noted["/$path"]=1
  if [[ -f "$folder/$path" ]]; then leading+=("$path"); else gits_there+=("$path"); fi
}
_copies_inside_shut() {
  local path="${1#./}"
  [[ "$1" != */.[gG][iI][tT]/* && "$1" != ./.[gG][iI][tT] && -z "${noted["//$path"]:-}" ]] || return 0
  noted["//$path"]=1; shut+=("/$path")
}
# _copies_inside <n> <repository> <list of _copies_lists> [<its unseen>]: notes each .git that it has
# beside the copy's own, for copies_altered, which goes through no folders; and each folder that git
# takes for a git directory whatever its name is, when somebody runs git in it. Folders come first,
# and then the files that lead to one. 500, and an empty one for more. And up to 100 folders that
# nobody can look into, but for those in a .git, where copies_altered looks itself.
#   Where the list can lack something, is longer than the time that a look has, or has more than 500, what
# an earlier look noted stays with it, as long as it is there and there is room, and a / says that there
# can be more. Where that cannot be noted, it is said at once.
_copies_inside() {
  local path real full="" late="${4:-}" end=$(( SECONDS + _copies_limit )) folder="${COPIES_PROJECT:?}/${1:?}/${2:?}" file="$COPIES_PROJECT/.sets/$1/gits.$2" new="$COPIES_PROJECT/.sets/.asked.$BASHPID.$RANDOM.gits"
  local -a gits_there=() leading=() shut=() before=()
  local -A noted=()
  if [[ -f "$file" && ! -L "$file" ]]; then { mapfile -d '' -t before < "$file"; } 2>/dev/null || true; fi
  # The list is a file: from a pipe bash reads byte by byte.
  while LC_ALL=C IFS= read -r -d '' path; do
    (( SECONDS < end )) || { late=1; break; }
    _copies_inside_one "$path" || { late=1; break; }
  done 2>/dev/null < "$3" || true
  while (( ${#shut[@]} < 100 )) && LC_ALL=C IFS= read -r -d '' path; do
    (( SECONDS < end )) || { late=1; break; }
    _copies_inside_shut "$path"
  done 2>/dev/null < "${3%.found}.closed" || true
  if [[ -n "$late" ]]; then
    for path in "${before[@]}"; do
      if [[ "$path" == /?* ]]; then (( ${#shut[@]} >= 100 )) || _copies_inside_shut ".$path"
      elif [[ -n "$path" && "$path" != / && ( -e "$folder/$path" || -L "$folder/$path" ) ]]; then
        [[ "$path" == */.[gG][iI][tT] ]] || path+=/HEAD
        _copies_inside_one "./$path" || true
      fi
    done
  fi
  gits_there+=("${leading[@]}"); [[ -z "$full" ]] || gits_there+=(""); gits_there+=("${shut[@]}")
  [[ -z "$late" ]] || gits_there+=("/")
  if (( ${#gits_there[@]} == 0 )); then rm -f -- "${file:?}"; return 0; fi
  { printf '%s\0' "${gits_there[@]}" > "$new" && mv -f -- "$new" "$file"; } 2>/dev/null || { rm -f -- "${new:?}"; _copies_unseen_say "$1" "$2" ""; }
}
# _copies_not_looked <n> <repository> <why>: a copy that the look cannot go through at all.
_copies_not_looked() { _copies_unread "$2" "$3"; _copies_inside "$1" "$2" /dev/null 1; }
# _copies_twin_look <n> <repository> <place>, in _copies_look_by: has the look see the twin where the
# container has it, and sets twin, its folder. Where that cannot be, not all of the copy is read;
# the rest is told all the same.
_copies_twin_look() {
  local tied=0
  twin=""
  _copies_twin_of "$1" "$2" || tied=$?
  (( tied != 1 )) || return 0
  if (( tied == 0 )); then
    docker_bind mounts "$_copies_twin/.ai-containers" "$3/.ai-containers" ro "The copy" || { tied=2; _copies_text="docker cannot be given the name of its .ai-containers"; }
  fi
  if (( tied == 2 )); then _copies_unread "$2" "$_copies_text"; rc=1 twinless[$2]=1; return 0; fi
  twin="$_copies_twin"
  copies_run "$_copies_limit" _copies_tied "$twin" || { _copies_unread "$2" "whether a file in its .ai-containers has a second name could not be told"; rc=1 twinless[$2]=1; return 0; }
  (( ${#COPIES_OUT[@]} == 0 )) || { _copies_found+=("$2"$'\tWORK\t.\ttied\t'"${COPIES_OUT[0]//$'\t'/?}"); }
}
# _copies_own_look <folder> <k>, the same: gives the look the copy's own .ai-containers as well, beside
# the lists, where there is something in it.
_copies_own_look() {
  local path
  while LC_ALL=C IFS= read -r -d '' path; do
    [[ "$path" == ./.ai-containers/* && "$path" != */.DS_Store ]] || continue
    # Without the checksums each file counts that is not the same in the twin.
    cp -- "$twin/sums" "$lists/$2.sums" || : > "$lists/$2.sums"
    mkdir -- "$lists/$2.own" && docker_bind mounts "$1" "/walked/$2.own" ro "The copy" || { rm -f -- "${lists:?}/$2.found"; }
    return 0
  done 2>/dev/null < "$lists/$2.own.later" || true
}
# _copies_places_there <n> <repository>, of a copy in a folder: whether each git directory that it was
# made with is where it was, a folder behind folders. 0 as well for a copy from before that was on
# record. Else 1, with which one in _copies_text.
_copies_places_there() {
  local list="$COPIES_PROJECT/.sets/$1/container/$2/mounts" line way rest
  _copies_read "$list" || return 0
  while IFS= read -r line; do
    [[ "$line" == modules/*/config ]] || continue
    way="$COPIES_PROJECT/$1/$2/.git" rest="${line%config}"
    while [[ -n "$rest" ]]; do
      way+="/${rest%%/*}" rest="${rest#*/}"
      [[ -d "$way" && ! -L "$way" ]] || { _copies_text="its .git/${line%/config} is not where it was when the copy was made"; return 1; }
    done
  done <<< "$_copies_text"
}
_copies_look_by() {
  local lists="$1" until k=0; shift
  local n="$1" first="" ignored="" all="" volumes="" now="" arg i rc=0 name place since box why ended line rest mem="${REPO_HELPER_MEMORY:-4g}"
  local file="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM.said" known twin unseen="" state made
  local -a todo asked tools=() mounts later marks=() lines
  local -A places looked read worked doubted twinless=()
  for arg in "${@:2}"; do
    case "$arg" in --first) first=--first ;; --ignored) ignored=1 ;; --all) all=1 ;; --volumes) volumes=1 ;; esac
  done
  _copies_found=() _copies_files=() _copies_singles=() _copies_singles_of=() _copies_docker_id=""
  _copies_list "$n"; _copies_strange "$n"
  (( ${#_copies_found[@]} == 0 )) || rc=1
  [[ -z "$first" || "$rc" == 0 ]] || return 1
  for name in "${_copies_lost[@]}"; do
    _copies_volume_state "$n" "$name" || [[ -z "$_copies_elsewhere" ]] || _copies_found+=("$(copies_shown "$name")"$'\tELSEWHERE\t'"${COPIES_VOLUME:-?} $_copies_elsewhere")
  done
  (( ${#_copies_names[@]} > 0 )) || return "$rc"
  _copies_ignore
  why=""
  if [[ ! "$mem" =~ ^[1-9][0-9]*[kKmMgG]?$ ]]; then why="REPO_HELPER_MEMORY is not a size such as 4g: $mem"
  elif ! copies_image; then why="the image $seed_image is not there"
  elif ! mkdir -m 700 -- "$lists" 2>/dev/null; then why="nothing can be written to $COPIES_PROJECT/.sets"
  # Out of the launcher's folder first, by a path that is new each time: whoever could put another folder in
  # its place would say what is unfinished.
  elif ! mkdir -m 700 -- "$lists/judge" || ! why="$(_ac_take "$_copies_here" "$_copies_here_id" "$lists/judge" copy-judge.sh)"; then
    why="what judges it cannot be taken. ${why:-$lists/judge: nothing can be written there}"
  elif ! docker_bind tools "$lists/judge/copy-judge.sh" /copy-judge.sh ro "copy-judge.sh" || ! docker_bind tools "$lists" /walked ro "The folder for the copies" \
    || { [[ -n "$_copies_ignored_by" ]] && ! docker_bind tools "$_copies_ignored_by" /git-ignore ro "Your git ignore file"; }; then
    why="docker cannot be given what judges it"
  fi
  if [[ -n "$why" ]]; then
    for name in "${_copies_names[@]}"; do _copies_not_looked "$n" "$name" "$why"; done
    return 1
  fi
  [[ -z "$_copies_ignored_by" ]] || tools+=(-e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=core.excludesFile -e GIT_CONFIG_VALUE_0=/git-ignore)
  _copies_self || true
  marks=(--label "ai-containers.judge=${COPIES_PROJECT##*/}/$_copies_me")
  if arg="$(ai_containers_owner_id 2>/dev/null)"; then marks+=(--label "ai-containers.owner=$arg"); fi
  [[ -z "$ignored" ]] || now="$(_copies_moment)" || now=""
  todo=("${!_copies_names[@]}")
  while (( ${#todo[@]} > 0 )); do
    asked=() mounts=() later=() places=() looked=() read=() worked=() doubted=()
    until=$(( SECONDS + _copies_limit ))
    for i in "${todo[@]}"; do
      name="${_copies_names[i]}" since=""
      if ! _copies_read "$COPIES_PROJECT/.sets/$n/path.$name" || [[ "$_copies_text" != /* ]]; then
        _copies_not_looked "$n" "$name" "its place in the container is not on record"; rc=1; continue
      fi
      place="$_copies_text"
      [[ -z "$volumes" || -n "${_copies_volumes[i]}" ]] || continue
      [[ -z "${places[$place]:-}" ]] || { later+=("$i"); continue; }
      if [[ -n "${_copies_volumes[i]}" ]]; then
        state=0; _copies_volume_state "$n" "$name" || state=$?
        # Nothing is left of it that could be lost.
        (( state != 1 )) || { _copies_found+=("$name"$'\tGONE'); continue; }
        [[ "$state" != 0 || "$place" != *:* ]] || { state=2 _copies_text="docker cannot be given its place"; }
        (( state == 0 )) || { _copies_unread "$name" "$_copies_text"; [[ -z "$_copies_elsewhere" ]] || _copies_found+=("$name"$'\tELSEWHERE\t'"${COPIES_VOLUME:-?} $_copies_elsewhere"); rc=1; continue; }
        places[$place]=1
        mounts+=(-v "$COPIES_VOLUME:$place:ro")
        # No list of what is in it, which a Mac's file sharing makes slow: there is none between.
        # And its files have the clock of docker's machine, by which that moment was noted too.
        if [[ -n "$ignored" ]]; then
          since=1; if _copies_read "$COPIES_PROJECT/.sets/$n/made.$name" && _copies_is_moment "$_copies_text"; then since="$_copies_text"; fi
        fi
        # git goes by itself into each submodule, and a launch has settings for those alone that the copy
        # was made with. Of a file that is not there copy-judge.sh says so.
        _copies_made_list "$n" "$name" "$lists/$k.made"
        asked+=("$name" "$place" "$since" "" "/walked/$k.made") looked[$name]=1 k=$(( k + 1 ))
        continue
      fi
      places[$place]=1
      docker_bind mounts "$COPIES_PROJECT/$n/$name" "$place" ro "The copy" || { _copies_not_looked "$n" "$name" "docker cannot be given its name"; rc=1; continue; }
      # A launch refuses the set then (sandbox.sh: `_launch_copies_for_container()`), so it is not free.
      if ! _copies_places_there "$n" "$name"; then _copies_not_looked "$n" "$name" "$_copies_text"; rc=1; continue; fi
      _copies_twin_look "$n" "$name" "$place"
      if [[ -n "$ignored" ]]; then
        # 1 is so long ago that everything is listed: where there is no moment on record, as in
        # a set of an older version, or one that is still to come, since the clock was set back.
        since=1
        if [[ -n "$now" ]] && _copies_read "$COPIES_PROJECT/.sets/$n/made.$name" && _copies_is_moment "$_copies_text" \
          && ! _copies_later "$_copies_text" "$now" && _copies_dated "$lists/$k.date" "$_copies_text"; then since="$_copies_text"; fi
      fi
      [[ -z "$since" || "$since" == 1 ]] || _copies_mounted_over "$n" "$lists/$k.date"
      _copies_lists "$COPIES_PROJECT/$n/$name" "$lists/$k" "$since" "$(( until > SECONDS ? until - SECONDS : 0 ))" "$place" "$twin"
      _copies_inside "$n" "$name" "$lists/$k${twin:+.host}.found" "$unseen"
      [[ -z "$twin" ]] || _copies_own_look "$COPIES_PROJECT/$n/$name/.ai-containers" "$k"
      # As above, but for a copy from before that was on record.
      made=""; line="$COPIES_PROJECT/.sets/$n/container/$name/mounts"
      [[ ! -e "$line" && ! -L "$line" ]] || { made="/walked/$k.made"; _copies_made_list "$n" "$name" "$lists/$k.made"; }
      asked+=("$name" "$place" "$since" "/walked/$k" "$made") looked[$name]=1 k=$(( k + 1 ))
    done
    todo=("${later[@]}")
    [[ -z "$first" || "$rc" == 0 ]] || return 1
    (( ${#asked[@]} > 0 )) || continue

    # Bounded as git_helper_run() bounds its container, since git runs on what an agent wrote;
    # what lands in /tmp counts as memory too. The time limit inside is for where this launch
    # does not live to see the end.
    box="ai-containers-judge-$$-$RANDOM" why="" ended=""
    copies_run "$_copies_limit" _copies_into "$file" docker run --rm --pull=never --name "$box" --network none --read-only --tmpfs /tmp \
      --memory "$mem" --memory-swap "$mem" --pids-limit 512 "${marks[@]}" \
      --user "${SANDBOX_UID:-$(id -u)}:${SANDBOX_GID:-$(id -g)}" ${_copies_image_opt:+"$_copies_image_opt"} \
      -e TMPDIR=/tmp "${tools[@]}" "${mounts[@]}" --entrypoint timeout "$seed_image" \
      -k 2 "$(( _copies_limit + 5 ))" bash -c "$_copies_judge_prog" _ "$first" "$all" "${asked[@]}" || {
      case "$?" in
        124) ended=1 ;;
        137) why="it was killed, most likely for more memory than $mem; REPO_HELPER_MEMORY=8g allows more" ;;
      esac
    }
    lines=() known=""
    { mapfile -t lines < "$file"; } 2>/dev/null || true
    rm -f -- "${file:?}"
    for line in "${lines[@]}" "${COPIES_OUT[@]}"; do
      if [[ -n "$known" && "$line" == "$known"$'\tSINGLE\t'* ]]; then _copies_singles+=("$line"); continue; fi
      if [[ -n "$known" && "$line" == "$known"$'\tIGNORED\t'* ]]; then _copies_files+=("$line"); continue; fi
      name="${line%%$'\t'*}" rest="${line#*$'\t'}"
      if _copies_named "$name" && [[ -n "${looked[$name]:-}" && "$rest" =~ ^((DONE|SINGLES)$|(HEAD|WORK|IGNORED|SINGLE|LAUNCHER)$'\t') ]]; then
        [[ "$rest" != DONE || -z "${twinless[$name]:-}" ]] || { doubted[$name]=1; continue; }
        [[ "$rest" != DONE ]] || read[$name]=1
        [[ "$rest" != WORK* ]] || worked[$name]=1
        [[ "$rest" != WORK$'\t'*$'\tunread\t'* ]] || doubted[$name]=1
        known="$name"
        if [[ "$rest" == SINGLES ]]; then _copies_singles_of[/$name]=1
        elif [[ "$rest" == SINGLE* ]]; then _copies_singles+=("$line")
        elif [[ "$rest" == IGNORED* ]]; then _copies_files+=("$line"); else _copies_found+=("$line"); fi
      elif [[ -n "$rest" ]]; then why="${why:-$rest}"; fi
    done
    if [[ -n "$ended" ]]; then
      why="looking at it took more than $_copies_limit s, and was ended"
      copies_run 10 docker rm -f "$box" || true
    fi
    for (( i = 0; i < ${#asked[@]}; i += 5 )); do
      name="${asked[i]}"
      [[ -z "${read[$name]:-}" ]] || continue
      rc=1
      # With --first those after the one that has work were not looked at, nor all of that one.
      # Else what was found is not all there is, unless the judge has said itself what is missing.
      [[ -n "${doubted[$name]:-}" || ( -n "$first" && ${#worked[@]} -gt 0 ) ]] || _copies_unread "$name" "${why:-the look at it ended without a word}"
    done
    [[ -z "$first" || "$rc" == 0 ]] || return 1
  done
  return "$rc"
}
copies_judge() {
  local rc=0 name all
  if [[ "${2:-}" == --kept ]]; then
    _copies_known "$1" || rc=$?
    (( rc != 2 && ${#_copies_names[@]} > 0 )) || return 1
    all="$(printf '\n%s' "${_copies_found[@]}")"$'\n'
    for name in "${_copies_names[@]}"; do [[ "$all" == *$'\n'"$name"$'\tDONE\n'* ]] || return 1; done
    rc=0
  else
    _copies_look "$@" || rc=$?
    (( ${#_copies_files[@]} == 0 )) || printf '%s\n' "${_copies_files[@]}"
  fi
  (( ${#_copies_found[@]} == 0 )) || printf '%s\n' "${_copies_found[@]}"
  return "$rc"
}

# _copies_part_of <"" or folders> <names> <records>: sets the two lists: all of _copies_names and
# _copies_found, or what is of the copies in folders and of the set's own folder.
_copies_part_of() {
  local -n _cp_names="$2" _cp_found="$3"
  local i record
  local -A other=()
  _cp_names=() _cp_found=()
  for i in "${!_copies_names[@]}"; do
    if [[ "$1" == folders && -n "${_copies_volumes[i]}" ]]; then other[/${_copies_names[i]}]=1; else _cp_names+=("${_copies_names[i]}"); fi
  done
  # One in a volume whose record is lost is no more in a folder, and its record can come back.
  if [[ "$1" == folders ]]; then for i in "${_copies_lost[@]}"; do other["/$(copies_shown "$i")"]=1; done; fi
  for record in "${_copies_found[@]}"; do [[ -n "${other[/${record%%$'\t'*}]:-}" ]] || _cp_found+=("$record"); done
}
# _copies_sum: reads _copies_found. 0 where it says that every copy of _copies_names is
# free: read to its end, on a branch, and no WORK. Else 1, with one line in _copies_line;
# _copies_certain is set where that holds something that was seen, and is no doubt, and _copies_lasts
# also where that is no work, but holds the set for as long as nobody changes something. With
# `folders` it goes by the copies in folders alone.
_copies_line="" _copies_certain="" _copies_lasts=""
_copies_sum() {
  local record name kind where what detail item text="" last="" said="" more=0 shown=0 short=""
  local -A read=() head=() not_pushed=() doubted=()
  local -a names=() found=()
  _copies_line="" _copies_certain="" _copies_lasts=""
  _copies_part_of "${1:-}" names found
  for record in "${found[@]}"; do
    LC_ALL=C IFS=$'\t' read -r name kind where what detail <<< "$record"
    case "$kind/$what" in
      GONE/*) read[$name]=1 head[$name]=1 ;;
      DONE/*) read[$name]=1 ;;
      WORK/unread) doubted[$name]=1 ;;
      WORK/commits) not_pushed[$name/$where/${detail%: *}]=1 ;;
    esac
  done
  for record in "${found[@]}"; do
    LC_ALL=C IFS=$'\t' read -r name kind where what detail <<< "$record"
    item=""
    case "$kind/$what" in
      HEAD/*)
        [[ "$where" == . ]] || continue
        head[$name]=1
        # Nothing would be lost, but the next container would start on an old commit.
        [[ "$what" != - ]] || item="$(_copies_item head)" ;;
      WORK/branch)
        item="$(copies_shown "$detail")"
        # As _copies_tell has it. Else its commits come next.
        [[ -n "${not_pushed[$name/$where/$detail]:-}" ]] || item+="${read[$name]:+, all pushed}, branch remains" ;;
      WORK/commits)
        item="${detail##*: } commits"; [[ "$item" != '1 commits' ]] || item="1 commit"
        [[ "$said" == "$name/$where/${detail%: *}" ]] || item+=" of $(_copies_whose "${detail%: *}")"
        item+=" not pushed" ;;
      WORK/*) item="$(_copies_item "$what" "$detail")" ;;
    esac
    said="$name/$where/$detail"
    [[ -n "$item" ]] || continue
    if [[ "$kind/$what" != WORK/unread ]]; then _copies_certain=1 _copies_lasts=1
    # No work, but it was seen as well: else each launch would look for it anew.
    elif [[ "$detail" == *'" is a git directory that the copy was not made with' ]]; then _copies_lasts=1; fi
    shown=$(( shown + 1 ))
    (( shown <= 3 )) || { more=$(( more + 1 )); continue; }
    (( ${#item} <= 160 )) || item="${item:0:160}..."
    [[ "$where" == . ]] || item+=" in $(copies_shown "$where")"
    if [[ "$name" == "$last" ]]; then text+=", $item"; else text+="${text:+; }$name: $item"; fi
    last="$name"
  done
  for name in "${names[@]}"; do
    [[ -z "$text" && ( -z "${read[$name]:-}" || -z "${head[$name]:-}" ) ]] || continue
    text="$name: not checked"
  done
  (( more == 0 )) || text+="; and $more more"
  # A look with --first ends early, and its answer is kept like any other.
  for name in "${names[@]}"; do [[ -n "${read[$name]:-}${doubted[$name]:-}" ]] || short=1; done
  [[ -z "$short" || "$text" == *': not checked' ]] || text+=", and perhaps more: ./copies.sh list"
  _copies_line="$(_ac_term "$text")"
  [[ -z "$text" ]]
}

# ── The kept answer ──────────────────────────────────────────────────────────

# _copies_on_windows: whether the copies are on a disk that Windows keeps, where a change
# time means something else. statfs does not tell those from others behind FUSE or 9p, so
# all of them count; so does one it says nothing of.
_copies_on_windows() {
  [[ "$OSTYPE" == linux* ]] || return 1
  case "$(stat -f -c %T -- "$COPIES_PROJECT" 2>/dev/null)" in
    ''|v9fs|cifs|smb|smb2|smb3|ntfs|fuseblk|fuse) return 0 ;;
  esac
  return 1
}
# _copies_stamp <file>: makes it, and waits until something changed now has a later change
# time than the file's date. Linux goes by a tick of some milliseconds, and some disks keep
# whole seconds: what changed in the same one would never count as later. 1 where the disk
# keeps no change time, or one that can be set back.
_copies_stamp() {
  local i newer=""
  { : > "$1"; } 2>/dev/null && ! _copies_on_windows || return 1
  for (( i = 0; i < 250; i++ )); do
    { : > "$1.now" && touch -t 200001010000 "$1.now"; } 2>/dev/null || break
    newer="$(find "$1.now" -cnewer "$1" 2>/dev/null)" || newer=""
    [[ -z "$newer" ]] || break
    sleep 0.01
  done
  rm -f -- "${1:?}.now"
  [[ -n "$newer" ]]
}
# _copies_settled: whether _copies_found settles the matter: the set is free, or something
# was seen in it. Nothing else is kept, or a disk that was slow once would hold a set back
# until somebody changes something in it.
# Of a copy in a volume nothing is kept: that is a look of less than a second each time.
_copies_settled() { _copies_sum folders || [[ -n "$_copies_lasts" ]]; }
# _copies_own_date <file>: its date, or some words where the system does not say one. _copies_says_date
# <file>: whether its first line says that very date, as the one who wrote it left it. A tool that
# copies files and keeps no dates gives it a new one, and what is older than that may never have
# been looked at.
_copies_own_date() { local is; is="$(_copies_date "$1")" && _copies_is_moment "$is" || is="not known"; printf '%s' "$is"; }
_copies_says_date() {
  local line=""
  { LC_ALL=C IFS= read -r line < "$1"; } 2>/dev/null
  [[ "$line" == "MOMENT"$'\t'"$(_copies_own_date "$1")" ]]
}
# _copies_kept <n>, after _copies_list: the kept answer, into _copies_found. 1 where there
# is none, or where anything changed since: in the set, in the user's ignore file, or in
# copy-judge.sh. 2 where that took too long to tell. find goes by the change time, which
# nobody can set back; a folder's changes with each name that is made or removed in it.
# In the twins too, but not in container/ and as-made/: of those copy-judge.sh is given only the list
# of places, which stays as it was when the copy was made.
#   _copies_rules counts up where a set that was free by the rules before can be none by the new ones: an
# answer by those counts no more, whatever launcher left it.
_copies_rules=2
_copies_kept() {
  local file="$COPIES_PROJECT/.sets/$1/judged"
  local -a kept=()
  [[ -f "$file" && ! -L "$file" && -s "$file" ]] || return 1
  { mapfile -t kept < "$file"; } 2>/dev/null || return 1
  _copies_ignore
  [[ "${kept[1]:-}" == "RULES $_copies_rules"$'\t'"$_copies_ignored_by" ]] && _copies_says_date "$file" || return 1
  _copies_found=("${kept[@]:2}")
  _copies_settled && ! _copies_on_windows || return 1
  _copies_as_then "$1" "$file"
}
# _copies_mounted_over <n> <file>, after _copies_list: sets _copies_over, the beginning of an
# expression for find: a folder of a copy that a container has something mounted over, a look or a session,
# and that has no later date than that file. Docker Desktop on a Mac gives such a folder a new change time,
# when the container starts and when it ends, or a moment after that; so every look would find that the set
# has changed meanwhile, and all that is ignored in there would be new. The date of a folder, its modification
# time, is as good there: it is a new one with each name that is made in it or taken away. Somebody can set
# it back, but whatever was put there has a change time of its own, and so has a folder that was moved there.
# A look mounts the twin over .ai-containers; what a session does the launch puts on record, on a Mac alone.
_copies_over=()
_copies_mounted_over() {
  local name way list
  local -a over=() more=()
  _copies_over=()
  for name in "${_copies_names[@]}"; do
    list="$COPIES_PROJECT/.sets/$1/over.$name" more=()
    [[ ! -f "$list" || -L "$list" ]] || { mapfile -t more < "$list"; } 2>/dev/null || more=()
    for way in .ai-containers "${more[@]}"; do over+=("$COPIES_PROJECT/$1/$name/$way"); done
  done
  for way in "${over[@]}"; do
    [[ -d "$way" && ! -L "$way" ]] || continue
    _copies_over+=(${_copies_over[0]:+-o} -samefile "$way")
  done
  (( ${#_copies_over[@]} == 0 )) || _copies_over=(\( -type d \( "${_copies_over[@]}" \) ! -newer "$2" \) -o)
}
# copies_record_over <n> <repository> [<place in the copy>…]: puts on record what a session has something
# mounted over, beside what earlier ones had, as far as that is still there. A name with a newline
# in it stays out. Always 0: without it a look is made once more, and more is listed as new.
copies_record_over() {
  local list="${COPIES_PROJECT:?}/.sets/${1:?}/over.${2:?}" dir="$COPIES_PROJECT/$1/$2" way
  local -a more=()
  local -A noted=()
  [[ ! -f "$list" || -L "$list" ]] || { mapfile -t more < "$list"; } 2>/dev/null || more=()
  for way in "${more[@]}" "${@:3}"; do
    [[ -z "$way" || "$way" == *$'\n'* || ! -d "$dir/$way" || -L "$dir/$way" ]] || noted["/$way"]=1
  done
  more=("${!noted[@]}")
  (( ${#more[@]} == 0 )) || _copies_put "$list" "$(printf '%s\n' "${more[@]#/}")" replace || true
}
# _copies_as_then <n> <file>, after _copies_ignore and _copies_list: whether nothing has changed since the date of
# that file: in the set, in the user's ignore file, or in copy-judge.sh. 2 where find did not
# come to its end in time. Sets COPIES_CHANGED and COPIES_UNTOLD, which says what to do as well.
COPIES_CHANGED="" COPIES_UNTOLD=""
_copies_as_then() {
  local rc=0 newer now="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM.then" twins="$COPIES_PROJECT/.sets/$1/launcher"
  COPIES_CHANGED="" COPIES_UNTOLD=""
  [[ -e "$twins" || -L "$twins" ]] || twins=""
  # Where the clock was set back since, the file is dated later than what changed after it.
  { : > "$now"; } 2>/dev/null || { COPIES_UNTOLD="nothing can be written to $(_ac_q "$COPIES_PROJECT/.sets"). Make room there, and run this again"; return 1; }
  newer="$(find "$now" -cnewer "$2" 2>/dev/null)" || { newer="" COPIES_UNTOLD="find ended with status $?. Run this again"; }
  rm -f -- "${now:?}"
  if [[ -z "$newer" ]]; then
    [[ -n "$COPIES_UNTOLD" ]] || COPIES_UNTOLD="find did not say that the list is older than this moment, by the clock of the disk. Run this again"
    return 1
  fi
  _copies_mounted_over "$1" "$2"
  copies_run "$_copies_limit" find -H "$COPIES_PROJECT/$1" ${twins:+"$twins"} "$_copies_here/copy-judge.sh" ${_copies_ignored_by:+"$_copies_ignored_by"} \
    "${_copies_over[@]}" -cnewer "$2" -print -quit || rc=$?
  if (( rc == 124 )); then COPIES_UNTOLD="find was not through it in $_copies_limit s. Run this again when the computer has less to do"; return 2; fi
  if (( rc != 0 )); then
    COPIES_UNTOLD="find ended with status $rc"
    (( ${#COPIES_OUT[@]} == 0 )) || COPIES_UNTOLD+=": $(_ac_term "${COPIES_OUT[0]:0:300}")"
    COPIES_UNTOLD+=". Where it may not enter a folder, give that its rights back (chmod u+rwx), and run this again"
    return 1
  fi
  (( ${#COPIES_OUT[@]} == 0 )) || { COPIES_CHANGED="${COPIES_OUT[0]}"; return 1; }
}
# _copies_ask_anew <n> [--first] [--ignored]: judges the set, into _copies_found, and keeps
# the answer with the date of the moment before. 1 where there is none to keep.
#   Where a set has both kinds and the answer for its folders holds, only its volumes are looked at,
# but for a list of what git ignores, which no answer has.
_copies_ask_anew() {
  local file="$COPIES_PROJECT/.sets/$1/judged" rc=0 date
  local -a names=() found=()
  _copies_list "$1"
  if [[ " $* " != *' --ignored '* ]] && _copies_in_volumes && _copies_in_folders && _copies_kept "$1"; then
    found=("${_copies_found[@]}")
    _copies_look "$@" --volumes || true
    _copies_found=("${found[@]}" "${_copies_found[@]}")
    return 0
  fi
  local stamp="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM.judged"
  _copies_stamp "$stamp" || rc=1
  _copies_look "$@" || true
  if (( rc == 0 )) && _copies_in_folders && _copies_settled; then
    _copies_part_of folders names found
    # The date that touch gives a file, which on some systems is a little off.
    { : > "$stamp.new" && touch -r "$stamp" "$stamp.new"; } 2>/dev/null || rc=1
    date="$(_copies_own_date "$stamp.new")"
    { { printf 'MOMENT\t%s\nRULES %s\t%s\n' "$date" "$_copies_rules" "$_copies_ignored_by"; printf '%s\n' "${found[@]}"; } > "$stamp.new" \
      && touch -r "$stamp" "$stamp.new" && [[ ! -d "$file" ]] && mv -f -- "$stamp.new" "$file"; } 2>/dev/null || rc=1
  else rc=1; fi
  rm -f -- "${stamp:?}" "${stamp:?}.new"
  return "$rc"
}
copies_remember() {
  local rc=0 goes_on="" name
  _copies_list "$1"
  (( ${#_copies_names[@]} > 0 )) || return 1
  # docker run also returns while the container goes on, after Ctrl-P Ctrl-Q or where its client was ended.
  # What it does from now on may not go by an answer from before.
  if ! _copies_ask; then
    # Then there is no answer to keep, and the look needs docker as well: you would wait for it a second time.
    rm -f -- "${COPIES_PROJECT:?}/.sets/${1:?}/judged"
    _copies_found=()
    for name in "${_copies_names[@]}"; do _copies_unread "$name" "$_copies_silent"; done
    return 1
  fi
  [[ -z "${_copies_with[$1]:-}" ]] || goes_on=1
  _copies_ask_anew "$1" || rc=$?
  [[ -n "$goes_on" ]] || return "$rc"
  rm -f -- "${COPIES_PROJECT:?}/.sets/${1:?}/judged"
  return 1
}
# _copies_known <n>: what can be told of the set without docker. 0 free, 1 not, with
# _copies_line; 2 where it has to be judged.
_copies_known() {
  _copies_list "$1"
  _copies_found=() _copies_line="" _copies_certain=""
  _copies_strange "$1"
  if (( ${#_copies_found[@]} == 0 )); then
    (( ${#_copies_names[@]} > 0 )) || return 0
    ! _copies_in_volumes || return 2                         # what is in one only docker can tell
    _copies_kept "$1" || return 2
  fi
  _copies_sum || return 1
}
# _copies_see <n>: the same, judging it where need be.
_copies_see() {
  local rc=0
  _copies_known "$1" || rc=$?
  (( rc == 2 )) || return "$rc"
  rc=0; _copies_ask_anew "$1" --first || rc=1
  _copies_sum || return 1
  # That was up to a minute ago. Where no answer could be kept, nobody can say. What changed
  # can be in any copy, or beside them, so it is said of the set.
  (( rc == 0 )) || return 0
  _copies_kept "$1" || rc=$?
  (( rc != 0 )) || return 0
  _copies_found=() _copies_certain="" _copies_line="it changed while it was looked at"
  (( rc != 2 )) || _copies_line="to see whether it changed meanwhile took more than $_copies_limit s"
  return 1
}

# ── A set for people to read ─────────────────────────────────────────────────

# _copies_looking: says once what takes so long: whether the kept answer holds, the walk through
# the folders, the container, and whether anything changed meanwhile, each with its limit.
_copies_told=""
_copies_looking() {
  [[ -n "$_copies_told" ]] || _copies_say "looking for unfinished work; this can take up to $(( 4 * _copies_limit )) s for each set"
  _copies_told=1
}
_copies_count() { if [[ "$1" == 1 ]]; then printf '1 %s' "$2"; else printf '%s %s' "$1" "$3"; fi; }   # <n> <one> <more>
# _copies_word <word>: as it is typed in a command.
_copies_word() { _ac_term "$(printf '%q' "$1")"; }
# copies_shown <name> [<how long>]: a name that an agent can have given, for a message: what most
# names are made of, and a ? for the rest. Else it could read like a sentence of ours, with
# something to run in it. In a command to type it has to be the name itself: _copies_word.
copies_shown() {
  local LC_ALL=C odd='[!A-Za-z0-9._/-]' long="${2:-60}" text
  text="${1:0:long}"
  text="${text//[$'\x80'-$'\xbf']/}"                          # one ? for a letter of several bytes
  printf '%s' "${text//$odd/?}"
  (( ${#1} <= long )) || printf '...'
}
_copies_whose() {  # <whose commits they are, as copy-judge.sh says it>: the same with the names in it so
  local LC_ALL=C
  if [[ "$1" == '(detached)' ]]; then printf '%s' "$1"
  elif [[ "$1" == '(left behind)'* ]]; then printf '(left behind) %s' "$(copies_shown "${1#'(left behind) '}")"
  elif [[ "$1" =~ ^([^ ]+)\ and\ ([0-9]+)\ more$ ]]; then printf '%s and %s more' "$(copies_shown "${BASH_REMATCH[1]}")" "${BASH_REMATCH[2]}"
  else copies_shown "$1"; fi
}
# _copies_item <kind of a record of copy-judge.sh, or head> [<its detail>]: what a launch's line and a
# list say of it alike. Both have words of their own for a branch and its commits.
_copies_item() {
  case "$1" in
    head) printf 'stands on no branch' ;;
    unread) printf 'not checked: %s' "$(_copies_why "$2")" ;;
    change) _copies_count "$2" 'file changed' 'files changed' ;;
    untracked) _copies_count "$2" 'new file' 'new files' ;;
    stash) _copies_count "$2" stash stashes ;;
    operation) if [[ "$2" == *.lock ]]; then printf '%s left by a git that was stopped' "$2"; else printf '%s half done' "$2"; fi ;;
    ahead) printf '%s has %s on origin'"'"'s %s' "$(copies_shown "${2%: *}")" "$(_copies_count "${2##*: }" 'commit that is not' 'commits that are not')" "$(copies_shown "${2%: *}")" ;;
    hidden) printf '%s%s changed on this computer, where no container sees it' "$(copies_shown "${2%' and more'}" 160)" "$([[ "$2" != *' and more' ]] || printf ' and more')" ;;
    tied) printf '%s has a second name (a hard link) outside of this set, or in a closed folder' "$(copies_shown "$2" 160)" ;;
    link) if [[ "$2" == *[,\ ]* ]]; then printf 'links in its .git: %s' "$2"; else printf 'a link in its .git: %s' "$2"; fi ;;
    *) printf '%s %s' "$1" "$2" ;;
  esac
}
# _copies_in_a_volume <n> <repository>: whether that copy is in one, by what is on record.
_copies_in_a_volume() { _copies_read "$COPIES_PROJECT/.sets/$1/original.$2" && [[ "$_copies_text" == @* ]]; }
# _copies_linked <n> <repository> <path in it>: whether that is a linked worktree: its .git is a file that
# names one. A container can have put anything there, so it is read as copies_inspect reads HEAD.
_copies_linked() {
  local text="" at="$COPIES_PROJECT/$1/$2/$3/.git"
  if _copies_in_a_volume "$1" "$2"; then
    # shellcheck disable=SC2016  # the shell in the container expands it
    copies_volume "$1" "$2" && _copies_volume_read sh -c '[ -f "$1" ] && [ ! -L "$1" ] && head -c 4096 "$1"' _ "/copy/$3/.git" || return 1
    text="${COPIES_OUT[0]:-}"
  else [[ -f "$at" && ! -L "$at" ]] && _ac_read_bounded text head -c 4096 -- "$at" || return 1; fi
  [[ "$text" == 'gitdir: '*/worktrees/* ]]
}
# _copies_there <n> <repository> <path in it>: whether the copy has that.
_copies_there() {
  if _copies_in_a_volume "$1" "$2"; then copies_volume "$1" "$2" && _copies_volume_read test -e "/copy/$3"
  else [[ -e "$COPIES_PROJECT/$1/$2/$3" ]]; fi
}
# _copies_why <reason of copy-judge.sh>: as it is shown. The names in it are safe to read there, but
# for the path of a log, which stands before these words as it is, for _copies_mend.
_copies_why() {
  local LC_ALL=C odd='[!A-Za-z0-9._/-]' path rest
  if [[ "$1" =~ ^(.*)(/logs/HEAD(,\ line\ [0-9]+,\ is\ (none\ of\ git\'s|longer\ than\ 64\ KB)|\ has\ more\ than\ [0-9]+\ lines|\ is\ larger\ than\ [0-9]+\ MB,\ and\ not\ read|\ may\ not\ be\ read))$ ]]; then
    path="${BASH_REMATCH[1]}" rest="${BASH_REMATCH[2]}"
    path="${path//[$'\x80'-$'\xbf']/}"                        # one ? for a letter of several bytes
    printf '%s%s' "${path//$odd/?}" "$rest"
  else printf '%s' "$1"; fi
}
# COPIES_CALL and COPIES_GIVEN: how a launch called sandbox.sh, and with what; sandbox.sh sets them.
# COPIES_OF: the folders that this launch names: of these --copy <n> mounts the copies that are there.
COPIES_CALL="" COPIES_GIVEN="" COPIES_OF=()
copies_again() {
  local launcher="$_copies_here"
  # project.sh has the library of another folder than the project's.
  if [[ -n "${COPIES_PROJECT:-}" ]] && _copies_read "$COPIES_PROJECT/.sets/project" && [[ -d "$_copies_text" ]]; then launcher="$_copies_text"; fi
  if [[ ! -f "$launcher/sandbox.sh" ]] || { [[ -f "$launcher/runme.sh" ]] && ! _runme_drops_args "$launcher/runme.sh"; }; then
    printf './runme.sh --copy %s' "$1"
  else printf '%s --copy %s%s' "${COPIES_CALL:-cd $(_ac_term "$(_ac_q "$launcher")") && ./sandbox.sh}" "$1" "$COPIES_GIVEN"; fi
}
# _copies_mend <n> <record>: for a log of HEAD that copy-judge.sh did not read, by its words,
# what the user can do, safe for a terminal; for any other record nothing. The commands are for
# the set's own container, since the host's git opens no copy. A linked worktree whose folder is
# gone has its log all the same, and the record its old place: git calls its HEAD
# worktrees/<name>/HEAD in the repository. Where the place in the record is not there, as one
# with a ? for a letter that a line cannot have, no command would do.
_copies_mend() {
  local name kind where what detail git=git head=HEAD log look
  LC_ALL=C IFS=$'\t' read -r name kind where what detail <<< "$2"
  [[ "$kind/$what" == WORK/unread && "$detail" == *logs/HEAD* ]] || return 0
  log="${detail%/logs/HEAD*}"
  if [[ "/$log" == */worktrees/* && "${log##*worktrees/}" != */* ]] && { [[ "$where" == . ]] || ! _copies_there "$1" "$name" "$where/.git"; }; then
    head="$(_copies_word "worktrees/${log##*/worktrees/}/HEAD")" where="${log%/worktrees/*}"
    # The checkout, or a bare repository, whose own name can end so.
    if [[ "$where" == .git ]]; then where=.; else where="${where%/.git}"; fi
  fi
  [[ "$where" == . ]] || _copies_there "$1" "$name" "$where" || return 0
  [[ "$where" == . ]] || git+=" -C $(_copies_word "$where")"
  look="$git reflog"; [[ "$head" == HEAD ]] || look+=" show $head"
  name="$(_ac_term "$name")"
  if [[ "$detail" =~ logs/HEAD,\ line\ [0-9]+,\ is\ none\ of\ git\'s$ ]]; then
    printf 'To mend it: %s, and in the folder of %s:\n  %s reflog expire --expire=never --expire-unreachable=never %s\n' "$(copies_again "$1")" "$name" "$git" "$head"
    printf 'It drops the damaged lines and nothing else.\n'
  elif [[ "$detail" =~ logs/HEAD(\ has\ more\ than\ [0-9]+\ lines|\ is\ larger\ than\ [0-9]+\ MB,\ and\ not\ read|,\ line\ [0-9]+,\ is\ longer\ than\ 64\ KB)$ ]]; then
    printf 'To shorten it: %s, and in the folder of %s look through it for commits that you still need:\n  %s\nthen:\n' "$(copies_again "$1")" "$name" "$look"
    printf '  %s reflog expire --expire=30.days --expire-unreachable=30.days %s\n' "$git" "$head"
    printf 'What is older is then no longer looked for. Where that is not enough, take fewer days.\n'
  fi
}
# _copies_tell <n>: sets the variables of copies_inspect from _copies_found; its status, too. In
# the lists a / comes before each name, since @ and * alone would stand for all of a list.
_copies_tell() {
  local i root name own="" record kind where what detail place main text id rc=0 looks=0
  local -A not_pushed=() stands=() new=()
  COPIES_NAMES=() COPIES_FROM=() COPIES_ON=() COPIES_READ=() COPIES_LEFT=() COPIES_COMMANDS=() COPIES_AHEAD=() COPIES_MEND=() COPIES_HALF=() COPIES_IN_VOLUME=()
  _copies_read "$COPIES_PROJECT/.sets/project" || true
  root="${_copies_text%/*}"
  _copies_list "$1"
  for i in "${!_copies_names[@]}"; do
    name="${_copies_names[i]}"
    COPIES_FROM[/$name]="${_copies_originals[i]}"
    [[ -z "${_copies_volumes[i]}" ]] || COPIES_IN_VOLUME[/$name]=there
    if [[ -n "$root" ]] && _copies_same "${_copies_originals[i]}" "$root"; then own="$name"; else COPIES_NAMES+=("$name"); fi
  done
  [[ -z "$own" ]] || COPIES_NAMES+=("$own")
  # copies_drop leaves the other records in place until all is gone; copies_ensure writes them
  # once the copy is whole.
  for record in "$COPIES_PROJECT/.sets/$1"/making.*; do
    name="${record##*/making.}"
    _copies_named "$name" && [[ -e "$record" && ! -e "$COPIES_PROJECT/.sets/$1/original.$name" ]] || continue
    COPIES_HALF[/$name]=made
    [[ ! -e "$COPIES_PROJECT/.sets/$1/path.$name" ]] || COPIES_HALF[/$name]=removed
  done
  # First what the words for the rest depend on.
  for record in "${_copies_found[@]}"; do
    LC_ALL=C IFS=$'\t' read -r name kind where what detail <<< "$record"
    case "$kind/$what" in
      ELSEWHERE/*) COPIES_IN_VOLUME[/$name]="elsewhere $where" ;;
      GONE/*) COPIES_IN_VOLUME[/$name]=gone COPIES_LEFT[/$name]=$'its volume is gone from this Docker, and with it what was in it\n' ;;
      DONE/*) COPIES_READ[/$name]=1 ;;
      HEAD/*) stands[$name/$where]="$what"; [[ "$where" != . ]] || COPIES_ON[/$name]="$what" ;;
      WORK/commits) not_pushed[$name/$where/${detail%: *}]=1 ;;
      WORK/untracked) [[ "$where" != . ]] || new[$name]=1 ;;
    esac
  done
  for record in "${_copies_found[@]}"; do
    LC_ALL=C IFS=$'\t' read -r name kind where what detail <<< "$record"
    [[ "$kind" == WORK || "$kind/$where/$what" == HEAD/./- ]] || continue
    # Something in the set's folder that no launch made.
    [[ -n "${COPIES_FROM[/$name]+x}" ]] || { COPIES_NAMES+=("$name"); COPIES_FROM[/$name]=""; }
    place=""; [[ "$where" == . ]] || place=" in $(copies_shown "$where")"
    main=""; [[ "$where" != . ]] || main="${COPIES_ON[/$name]:-}"
    case "$kind/$what" in
      HEAD/*) text="$(_copies_item head)" ;;
      WORK/unread)
        text="$(_copies_item unread "$detail")"
        # In a volume it asks a container, and an agent can bring about any number of these.
        [[ -z "${COPIES_IN_VOLUME[/$name]:-}" || "$detail" != *logs/HEAD* ]] || (( ++looks <= 10 )) || { COPIES_LEFT[/$name]+="$(_ac_term "$text$place")"$'\n'; rc=1; continue; }
        COPIES_MEND[/$name]+="$(_copies_mend "$1" "$record" && printf .)"; COPIES_MEND[/$name]="${COPIES_MEND[/$name]%.}" ;;
      # The new branch has them before the old one is set back, which git refuses where one stands on it.
      WORK/ahead)
        text="$(_copies_item ahead "$detail")" id="$(_copies_word "${detail%: *}")"
        COPIES_AHEAD[/$name]="git$([[ "$where" == . ]] || printf ' -C %s' "$(_copies_word "$where")") switch -c NAME $id && git branch -f --no-track $id $(_copies_word "origin/${detail%: *}")" ;;
      WORK/commits)
        text="$(_copies_count "${detail##*: }" commit commits)"
        case "${detail%: *}" in
          "$main") ;;
          '(detached)') text+=" on no branch" ;;
          '(left behind)'*)
            text+=" on no branch, left behind by a checkout" id="${detail%: *}" id="${id#'(left behind)'}"
            text+="${id:+ ($(copies_shown "${id# }"))}," ;;
          *) text+=" of $(_copies_whose "${detail%: *}")" ;;
        esac
        text+=" not pushed" ;;
      WORK/branch)
        # git cannot remove a linked worktree in a later container; a repository inside the
        # copy anybody can. One in a folder that git does not ignore is a new file besides.
        # In a volume each question is a container, as above.
        if [[ -n "$place" && "${stands[$name/$where]:-}" == "$detail" ]] && { [[ -z "${COPIES_IN_VOLUME[/$name]:-}" ]] || (( ++looks <= 10 )); } && _copies_linked "$1" "$name" "$where"; then
          COPIES_COMMANDS[/$name]+="git -C $(_copies_word "$where") checkout --detach origin/HEAD"$'\n'"git -C $(_copies_word "$where") branch -D $(_copies_word "$detail")"$'\n'
          [[ -z "${new[$name]:-}" || "$where" == *[!A-Za-z0-9._/-]* ]] || COPIES_COMMANDS[/$name]+="echo /$where/ >> .git/info/exclude"$'\n'
        fi
        # Its commits that are not pushed say its name already.
        [[ -z "${not_pushed[$name/$where/$detail]:-}" ]] || continue
        text="branch $(copies_shown "$detail")"
        [[ "$detail" != "$main" ]] || { text="branch remains"; [[ -z "${COPIES_READ[/$name]:-}" ]] || text="all pushed, $text"; } ;;
      *) text="$(_copies_item "$what" "$detail")" ;;
    esac
    COPIES_LEFT[/$name]+="$(_ac_term "$text$place")"$'\n'
    rc=1
  done
  for name in "${COPIES_NAMES[@]}"; do [[ "${COPIES_IN_VOLUME[/$name]:-}" == gone || ( -n "${COPIES_READ[/$name]:-}" && -n "${COPIES_ON[/$name]:-}" ) ]] || rc=2; done
  return "$rc"
}
copies_inspect() {
  local rc=0 name dir text
  _copies_found=()
  case "${2:-}" in
    --kept) copies_judge "$1" --kept >/dev/null || return 3 ;;
    --outside) ;;
    *) _copies_looking; _copies_look "$1" || true ;;
  esac
  _copies_tell "$1" || rc=$?
  [[ "${2:-}" == --outside ]] || return "$rc"
  # A container can have put anything there: links are not followed, the reading has a time
  # limit, and only the name of a branch or a commit counts.
  for name in "${COPIES_NAMES[@]}"; do
    if [[ -n "${COPIES_IN_VOLUME[/$name]:-}" ]]; then
      copies_volume "$1" "$name" && _copies_volume_read head -c 4096 /copy/.git/HEAD && (( ${#COPIES_OUT[@]} == 1 )) || continue
      if [[ "${COPIES_OUT[0]}" == 'ref: refs/heads/'[!.]* ]]; then COPIES_ON[/$name]="${COPIES_OUT[0]#ref: refs/heads/}"
      elif [[ "${COPIES_OUT[0]}" =~ ^[0-9a-f]{40,64}$ ]]; then COPIES_ON[/$name]=-; fi
      continue
    fi
    dir="$COPIES_PROJECT/$1/$name/.git"
    [[ -d "$dir" && ! -L "$dir" && -f "$dir/HEAD" && ! -L "$dir/HEAD" ]] \
      && _ac_read_bounded text head -c 4096 -- "$dir/HEAD" || continue
    if [[ "$text" == 'ref: refs/heads/'[!.]* ]]; then COPIES_ON[/$name]="${text#ref: refs/heads/}"
    elif [[ "$text" =~ ^[0-9a-f]{40,64}$ ]]; then COPIES_ON[/$name]=-; fi
  done
  return 2
}
# _copies_lines <text> <indent>: each line of it, that far in.
_copies_lines() { local line; while LC_ALL=C IFS= read -r line; do printf '%s%s\n' "$2" "$line"; done <<< "${1%$'\n'}"; }
# _copies_lack <repository>: the single files of _copies_singles that its original does not
# have, into _copies_lacking: they did not change, but nobody else has them. A name with a
# newline or a tab in it comes with a ? there, and is listed rather than passed over.
_copies_lacking=()
_copies_lack() {
  local from="${COPIES_FROM[/$1]}" record path
  _copies_lacking=()
  [[ -n "$from" && -z "${COPIES_IN_VOLUME[/$1]:-}" ]] || return 0
  for record in "${_copies_singles[@]}"; do
    [[ "$record" == "$1"$'\tSINGLE\t'* ]] || continue
    path="${record#*$'\tSINGLE\t'}"
    [[ -e "$from/$path" || -L "$from/$path" ]] || _copies_lacking+=("$record")
  done
}
# _copies_ignored <repository>: what _copies_files and _copies_lacking have of it, a line each:
# file<TAB><path>, folder<TAB><path><TAB><how many>, or more<TAB><text>; what is near the top
# comes first. The last line is the status of what sorted them, so that a tool that fails does
# not look like no files.
_copies_ignored() {
  set +e
  export LC_ALL=C NAME="$1"
  printf '%s\n' "${_copies_files[@]}" "${_copies_lacking[@]}" \
    | awk -F'\t' '$1 == ENVIRON["NAME"] && !seen[$3]++ { path = $3; folder = NF > 3 ? 1 : 0; depth = gsub("/", "/", path); print folder " " depth "\t" $3 "\t" $4 }' \
    | sort -t ' ' -k1,1n -k2,2n \
    | awk -F'\t' '
        function commas(n, s) { n = n ""; while (length(n) > 3) { s = "," substr(n, length(n) - 2) s; n = substr(n, 1, length(n) - 3) } return n s }
        { folder = substr($1, 1, 1) + 0 }
        folder && !folders && files > 30 { print "more\tand " commas(files - 30) " more" }
        !folder { if (++files <= 30) print "file\t" $2 }
        folder { if (++folders <= 10) print "folder\t" $2 "\t" commas($3) " new or changed" }
        END {
          if (!folders && files > 30) print "more\tand " commas(files - 30) " more"
          if (folders > 10) print "more\tand " commas(folders - 10) " more folder" (folders == 11 ? "" : "s")
        }'
  printf 'status %s\n' "${PIPESTATUS[*]}"
}
# _copies_describe <n>: copies_describe, but for what it keeps.
_copies_describe() {
  local n="$1" rc=0 name gone kind path many from
  local -a files
  _copies_looking
  _copies_ask_anew "$n" --ignored --all || true
  _copies_tell "$n" || rc=$?
  for name in "${COPIES_NAMES[@]}"; do
    files=() from="${COPIES_FROM[/$name]}"
    # A repository in a volume is no folder in which somebody could look.
    [[ -z "${COPIES_IN_VOLUME[/$name]:-}" ]] || from=""
    _copies_lack "$name"
    if [[ -n "$from" ]] && [[ -n "${COPIES_READ[/$name]:-}" && -z "${_copies_singles_of[/$name]:-}" ]]; then
      rc=2 COPIES_LEFT[/$name]+=$'not checked: which ignored files the original does not have\n'
    fi
    if (( ${#_copies_files[@]} + ${#_copies_lacking[@]} > 0 )); then
      mapfile -t files < <(_copies_ignored "$name")
      if [[ "${files[-1]:-}" == 'status 0 0 0 0' ]]; then unset 'files[-1]'
      else files=() rc=2 COPIES_LEFT[/$name]+=$'not checked: the ignored files could not be listed\n'; fi
    fi
    gone=""; [[ -z "$from" || -e "$from" ]] || gone=1
    [[ -n "${COPIES_LEFT[/$name]:-}$gone" || ${#files[@]} -gt 0 ]] || continue
    _ac_term "$name"
    [[ "${COPIES_ON[/$name]:--}" == - ]] || printf ', on %s' "$(copies_shown "${COPIES_ON[/$name]}")"
    printf ':\n'
    [[ -z "${COPIES_LEFT[/$name]:-}" ]] || _copies_lines "${COPIES_LEFT[/$name]}" '  '
    if [[ -n "${COPIES_COMMANDS[/$name]:-}" ]]; then
      printf '  push what is in there first; once the branch is merged or given up, in the folder of this repository after %s:\n' "$(copies_again "$n")"
      _copies_lines "${COPIES_COMMANDS[/$name]}" '    '
    fi
    # Of a folder that is ignored as a whole nobody says whether the original still has it.
    [[ -z "$gone" ]] || printf '  made from %s, which is not there: files that git ignores here may be the only ones left\n' "$(_ac_term "$from")"
    (( ${#files[@]} > 0 )) || continue
    printf '  ignored files that are new or changed since the copy was made%s:\n' "${from:+, or not in the original}"
    for path in "${files[@]}"; do
      LC_ALL=C IFS=$'\t' read -r kind path many <<< "$path"
      case "$kind" in
        # Longer than elsewhere: these are what somebody decides about.
        folder) printf '    %s: %s\n' "$(copies_shown "$path" 200)" "$many" ;;
        # A name with a newline or a tab in it has a ? there.
        file) [[ -n "$gone" || -z "$from" || "$path" == *'?'* || -e "$from/$path" || -L "$from/$path" ]] || many=" (not in the original)"
              printf '    %s%s\n' "$(copies_shown "$path" 200)" "$many" ;;
        *) printf '    %s\n' "$path" ;;
      esac
    done
  done 2>/dev/null             # bash's own words for each line that a full disk refuses: copies_describe says it once
  return "$rc"
}
declare -gA _copies_described=()   # for where the file has no room for it: "/<n>" and the same text
copies_describe() {
  local file="${COPIES_PROJECT:?}/.sets/${1:?}/described" rc=0 dated=dated
  local stamp="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM.listed"
  rm -f -- "${file:?}"
  _copies_stamp "$stamp" || dated=undated
  _copies_describe "$1" > "$stamp.new" || rc=$?
  # Or somebody would say yes to a list that lacks its end.
  copies_room || { rc=2; printf 'not checked: the disk of the copies is full, so this list can lack its end\n'; }
  cat -- "$stamp.new"
  _copies_described[/$1]="$(cat -- "$stamp.new"; printf '%s %s' "$rc" "$dated")"
  { printf '%s %s\n' "$rc" "$dated" >> "$stamp.new" && touch -r "$stamp" "$stamp.new" && mv -f -- "$stamp.new" "$file"; } 2>/dev/null \
    || mv -f -- "$stamp" "$file" 2>/dev/null || true
  rm -f -- "${stamp:?}" "${stamp:?}.new"
  return "$rc"
}
copies_unchanged() {
  local file="${COPIES_PROJECT:?}/.sets/${1:?}/described" then="" now rc=0 same=""
  COPIES_CHANGED="" COPIES_UNTOLD=""
  local again="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM.again"
  if [[ -f "$file" && ! -L "$file" ]] && { then="$(< "$file")"; } 2>/dev/null; then
    [[ -s "$file" ]] || then="${_copies_described[/$1]:-}"
    _copies_ignore; _copies_list "$1"
    # The last line says whether the file has the date of the moment before the look.
    [[ "$then" != *' dated' ]] || ! _copies_as_then "$1" "$file" || same=1
    # On a disk where change times say nothing, as a Windows drive, or in a set with no copy
    # left, where a look costs nothing: told once more, it has to be the same. So for volumes, of
    # which that date says nothing; the folders beside them have to be as they were besides.
    [[ -z "$same" ]] || _copies_in_volumes || return 0
    if [[ -n "$same" || "$then" == *' undated' ]] || (( ${#_copies_names[@]} == 0 )); then
      _copies_describe "$1" > "$again" || rc=$?
      printf '%s %s\n' "$rc" "${then##* }" >> "$again"
      now="$(< "$again")"
      rm -f -- "${again:?}"
      [[ "$now" != "$then" ]] || return 0
      COPIES_UNTOLD=""
    fi
  else COPIES_UNTOLD="the list of it is gone. Run this again"; fi
  if [[ -n "$COPIES_UNTOLD" ]]; then _copies_error "whether set $1 has changed since it was listed cannot be told, so nothing is removed: $COPIES_UNTOLD"
  else _copies_error "set $1 has changed since it was listed, so nothing is removed.${COPIES_CHANGED:+ New or changed: $(_ac_q "$COPIES_CHANGED").} Look at it and run this again"; fi
  return 1
}

# ── Which set a launch gets ──────────────────────────────────────────────────

# copies_not_named <n> <repository> <original>: says that the set has a copy of what this launch
# does not name, and what brings it back.
copies_not_named() {
  local how
  if [[ "$3" == *"$_copies_before" ]]; then
    _copies_say "set $1 has a copy of $(_ac_term "$3") as well. To have that, put that back there, from the same address"
    return 0
  elif [[ "$3" == @* ]]; then
    how=""; repo_is_registered "${3#@}" || how="That repository is not registered any more: first ./repo.sh add ${3#@} with its address, in your ai-containers folder. "
    # The working directory has the set's number behind its name.
    if _copies_read "$COPIES_PROJECT/.sets/$1/path.$2" && [[ "$_copies_text" == *"-$1" ]]; then how+="To have it too, launch with $(_ac_term "$3") as the working directory"
    else how+="To have it too, add $(_ac_term "${3#@}"):copy to REPOS, or set SPECS_PATH=$(_ac_term "$3")"; fi
  elif [[ ! -d "$3" ]]; then how="That folder is not there any more. To have the copy too, put the folder back there, and name it"
  elif _copies_read "$COPIES_PROJECT/.sets/$1/path.$2" && [[ "$_copies_text" == /workspace/specs ]]; then how="To have it too, set SPECS_PATH=$(_ac_term "$(_ac_q "$3")")"
  else how="To have it too, add $(_ac_term "$3"):copy to EXTRA_MOUNTS"; fi
  _copies_say "set $1 has a copy of $(_ac_term "$3") as well, which this launch does not name. $how"
}
# _copies_not_named <n>, after a look at it: that for each copy with work in it, or that the look did
# not read to its end, since it stops at the first work that it finds.
_copies_not_named() {
  local i named all
  (( ${#COPIES_OF[@]} > 0 )) || return 0                   # no launch asks
  all="$(printf '\n%s' "${_copies_found[@]}")"$'\n'
  for i in "${!_copies_names[@]}"; do
    for named in "${COPIES_OF[@]}"; do
      if _copies_same "$named" "${_copies_originals[i]}" || copies_original_moved "$1" "${_copies_names[i]}" "${_copies_originals[i]}" "$named"; then continue 2; fi
    done
    [[ "$all" == *$'\n'"${_copies_names[i]}"$'\tWORK\t'* || "$all" != *$'\n'"${_copies_names[i]}"$'\tDONE\n'* ]] || continue
    copies_not_named "$1" "${_copies_names[i]}" "${_copies_originals[i]}"
  done
}
# _copies_say_work <n>, after _copies_known or _copies_see. The first three in full, the others are
# counted, for copies_pick to say; the fourth is kept, since a line that says "one more" is as long.
_copies_said=0 _copies_more=0 _copies_fourth=""
_copies_say_work() {
  if (( ++_copies_said > 3 )); then
    (( ++_copies_more > 1 )) || _copies_fourth="$(_copies_say_this_work "$1" 2>&1)"
  else _copies_say_this_work "$1"; fi
}
_copies_say_this_work() {
  if [[ -n "$_copies_certain" ]]; then _copies_say "set $1 holds unfinished work ($_copies_line) and is left alone. To go on there: $(copies_again "$1")"
  else _copies_say "set $1 could not be checked ($_copies_line), so it is left alone. To go on there: $(copies_again "$1")"; fi
  _copies_not_named "$1"
  _copies_say_mend "$1"
}
# _copies_say_mend <n>, after a look at it: what to do about each log that was not read, and about a git
# directory that a container has added. No command that removes that one: an agent can have put a link on
# the way there.
_copies_say_mend() {
  local record text looks=0 added=""
  for record in "${_copies_found[@]}"; do
    if [[ -z "$added" && "$record" == *$'\tunread\t'*'" is a git directory that the copy was not made with' ]]; then
      added=1; _copies_say "a container has added that git directory. Once all in set $1 is pushed, this removes the set: ./copies.sh rm $1"
    fi
    [[ "$record" != *logs/HEAD* ]] || ! _copies_in_a_volume "$1" "${record%%$'\t'*}" || (( ++looks <= 10 )) || continue
    text="$(_copies_mend "$1" "$record")"
    [[ -z "$text" ]] || _copies_say "${text//$'\n'/$'\n'        }"
  done
}
# copies_got <n>: this launch has it. The answer that was kept goes: from here on somebody
# works in the set, and where this launch is killed nobody asks again when it ends.
copies_got() {
  COPIES_SET="$1"
  rm -f -- "${COPIES_PROJECT:?}/.sets/${1:?}/judged" 2>/dev/null || true
  ! _copies_blank "$1" || COPIES_NEW=1
}
copies_pick() {
  local rc=0
  _copies_said=0 _copies_more=0
  _copies_pick "$@" || rc=$?
  if (( _copies_more == 1 )); then printf '%s\n' "$_copies_fourth" >&2
  elif (( _copies_more > 1 )); then _copies_say "and $_copies_more more sets with unfinished work: ./copies.sh list"; fi
  return "$rc"
}
_copies_pick() {
  local want="${1:-}" n rc known way
  local -a sets=()
  COPIES_SET="" COPIES_NEW=""
  copies_sets; sets=("${COPIES_SETS[@]}")
  if [[ -n "$want" && "$want" != new ]]; then
    if ! copies_is_number "$want"; then
      _copies_error "--copy takes the number of a set, or new; it was given: $(_ac_term "$want")"
      return 1
    elif [[ " ${sets[*]} " != *" $want "* ]]; then
      if (( ${#sets[@]} == 0 )); then _copies_error "there is no set $want, nor any other yet. To make one: $(copies_again new)"
      else _copies_error "there is no set $want. There are: ${sets[*]}. To make one: $(copies_again new)"; fi
      return 1
    fi
    rc=0; _copies_take "$want" || rc=$?
    (( rc != 1 )) || _copies_name_it "$want"
    if (( rc == 1 )); then
      # The record alone: a launch looks for a while after its container has ended.
      case "$_copies_who" in
        "$_copies_resting") way="Take" ;;
        "a launch") way="End that first, or wait a moment, or take" ;;
        *) way="End that first, or take" ;;
      esac
      _copies_error "set $want is $(copies_is "$(_ac_term "$_copies_who")"). $way another set: $(copies_again new)"
    fi
    (( rc == 0 )) || return 1
    copies_got "$want"
    return 0
  fi

  if [[ -z "$want" && ${#sets[@]} -gt 0 ]]; then
    if ! _copies_ask; then
      _copies_say "docker does not say which containers run ($(_ac_term "$_copies_silent")), so every set counts as in use"
      sets=()
    fi
    for n in "${sets[@]}"; do
      if _copies_busy "$n" || [[ -n "${_copies_with[$n]:-}" ]]; then
        [[ -n "$COPIES_SET" ]] || _copies_say "set $n is $(copies_is "$(_ac_term "${_copies_with[$n]:-$_copies_who}")")"
        continue
      fi
      known=0; _copies_known "$n" || known=$?
      if (( known == 1 )) && [[ -z "$COPIES_SET" || -n "$_copies_certain" ]]; then _copies_say_work "$n"; continue; fi
      # Above the one it takes only what is known already is said, as a reminder.
      [[ -z "$COPIES_SET" ]] || continue
      # Held before it is judged, or another launch could work there in between.
      rc=0; _copies_take "$n" || rc=$?
      (( rc != 2 )) || return 1
      (( rc != 0 || known != 2 )) || _copies_looking
      if (( rc == 1 )); then _copies_say "set $n is $(copies_is "$(_ac_term "$_copies_who")")"
      elif _copies_see "$n"; then copies_got "$n"
      else _copies_let_go "$n"; _copies_say_work "$n"; fi
    done
    [[ -z "$COPIES_SET" ]] || return 0
  fi

  for (( n = 1; n < 1000000; n++ )); do
    _copies_blank "$n" || continue
    rc=0; _copies_take "$n" new || rc=$?
    (( rc != 2 )) || return 1
    (( rc == 0 )) || continue
    # Another launch can have come and gone since it was found blank.
    if _copies_blank "$n"; then copies_got "$n"; return 0; fi
    _copies_let_go "$n"
  done
  return 1
}

# ── What git on the host goes by in a copy ───────────────────────────────────

# _copies_places <n> <repository>: sets _copies_where, the places of its git directories in the
# copy's .git, each with a / behind it: its own, an empty text, and its submodules'. By the list
# that copy-make.sh wrote for the container. 1 where there is none.
_copies_where=()
_copies_places() {
  local LC_ALL=C list="$COPIES_PROJECT/.sets/$1/container/$2/mounts" line
  local -a lines=()
  _copies_where=()
  [[ -f "$list" && ! -L "$list" ]] && { mapfile -t lines < "$list"; } 2>/dev/null || return 1
  for line in "${lines[@]}"; do
    [[ "$line" =~ ^(modules/([A-Za-z0-9._-]+/)+)?config$ && "$line" != */../* && "$line" != */./* ]] || continue
    _copies_where+=("${line%config}")
  done
  (( ${#_copies_where[@]} > 0 ))
}
# What makes a copy reads what a container can have written, inside a wall. So what it leaves is
# looked at once, from outside, before anybody goes by it: a git that is brought to run
# another's program there could leave a pipe that a launch waits for, a link to a file of the
# host's, or settings that run something. No git is asked for that, and nothing that a file in
# there could lead. In .git there is what copy-make.sh keeps there (its strays()), in settings
# what it writes there: which of them, and with which values, its typed() says, here as well.
#   Of the files of the checkout, which can be a million, the names alone are looked at: git goes
# into another repository there where the index names it, and no branch has a .git. That walk takes
# nearly all the time, once for each new copy: 11 to 14 s on a Mac, for 45,000 files in 4,900
# folders, with a cold cache or a warm one. The Mac was busy (a load of 15 to 50), and each find over
# so many folders took as long. On Ubuntu it was 0.12 s with 200,000 files in 200 folders.
#   After the folders of the copy, of the container and of what is kept, and those functions of
# copy-make.sh's: where something is not as it should be, it prints our words for that and then
# the name of the thing, and ends with 3; with 1 and the reason where it cannot look. The settings are kept as they were read, once.
# shellcheck disable=SC2016  # the shell that is started expands it
_copies_made_prog='
cd / && export LC_ALL=C && shopt -s nullglob dotglob || exit 1
copy="$1" side="$2" to="$3"
eval "$4" && declare -F typed yes_or_no plain >/dev/null || { echo "copy-make.sh does not say what a copy may have"; exit 1; }
VALUE=""
printf -v nl "\n"; printf -v tab "\t"
bad() { printf "%s\n%s\n" "$2" "${1//"$nl"/ }"; exit 3; }       # <what, a name that anybody can have given> <our words>
file() { [[ -f "$1" && ! -L "$1" && -r "$1" ]] || bad "$2" "is no plain file"; }
folder() { [[ -d "$1" && ! -L "$1" && -r "$1" && -x "$1" ]] || bad "$2" "is no folder"; }
# all_of <file> <its name> <how long at most>: sets text to what is in it. read comes to the end of a
# file, which it calls a failure, but where that is longer, or has the character 0.
all_of() {
  file "$1" "$2"
  ! IFS= read -r -d "" -n "$3" text < "$1" || { (( ${#text} < $3 )) || bad "$2" "is longer than $(( $3 / 1024 )) KB"; bad "$2" "is no text"; }
}
# steps <folder> <path in it, a / behind each step> <what to call the folder>: only folders lead there.
declare -A stepped=() known=()
steps() {
  local way="" rest="$2"
  while [[ -n "$rest" ]]; do
    way+="${rest%%/*}/" rest="${rest#*/}"
    [[ -n "${stepped["$3$way"]:-}" ]] || { folder "$1/${way%/}" "$3${way%/}"; stepped["$3$way"]=1; }
  done
}
ups() { local rest="$1"; up=""; while [[ -n "$rest" ]]; do up+=../ rest="${rest#*/}"; done; }

folder "$copy" .; folder "$copy/.git" .git; folder "$side" container
all_of "$side/mounts" container/mounts 1048576
places=()
line_of="^(modules/([A-Za-z0-9._-]+/)+)?(config|hooks)\$"
while IFS= read -r line; do
  [[ "$line" =~ $line_of && "/$line" != */./* && "/$line" != */../* ]] || bad "$line" "is a line in container/mounts, as in no such list"
  place="${BASH_REMATCH[1]}"
  [[ -n "${known["/$place"]:-}" ]] || places+=("$place")
  known["/$place"]+="${BASH_REMATCH[3]} "
done <<< "${text%"$nl"}"
[[ -n "${known["/"]:-}" ]] || bad container/mounts "does not name the settings of the copy"

# worktree <value> <place>: a submodule says where its files are, and these lead back to it.
worktree() {
  local value="$1" up at odd="[\"\\\\]" escaped="^([^\"\\\\]|\\\\[\"\\\\nt])*\$"
  if [[ "$value" == \"*\" ]]; then value="${value#\"}"; value="${value%\"}"; fi
  [[ "$value" =~ $escaped ]] || return 1
  [[ ! "$value" =~ $odd ]] || printf -v value %b "$value"
  ups ".git/$2"
  [[ "$value" == "$up"* ]] && value="${value#"$up"}/" || return 1
  [[ "/$value" != *//* && "/$value" != */./* && "/$value" != */../* && "/$value" != */.git/* ]] || return 1
  steps "$copy" "$value" ""
  ups "$value"; at="gitdir: $up.git/${2%/}"
  all_of "$copy/$value.git" "$value.git" 65536
  [[ "$text" == "$at$nl" ]] || bad "$value.git" "leads elsewhere"
  ours["/$value.git"]=1
}
# may <place> <section> <the name in it> <key> <value>: whether copy-make.sh writes that.
may() {
  local key="" value="$5" odd="[\"\\\\;#]"
  [[ "$2.$4" != core.worktree ]] || { [[ -n "$1" && -z "$3" ]] && worktree "$5" "$1"; return; }
  if [[ "$value" == \"*\" ]]; then value="${value#\"}"; value="${value%\"}"; odd="[\"\\\\]"; fi
  [[ ! "$value" =~ $odd ]] || return 1
  case "$2.${3:+*.}$4" in
    core.repositoryformatversion) [[ "$value" == [01] ]] ;;
    core.bare) [[ "$value" == false ]] ;;
    "filter.*."*)
      key="${3#git-crypt}" key="${key#-}"
      [[ "$3" == lfs || "$3" == git-crypt || ( "$3" == git-crypt-* && "$key" != *[!A-Za-z0-9_-]* ) ]] || return 1
      case "${3%%-*}.$4.$value" in
        *.required.true|"lfs.clean.git-lfs clean -- %f") ;;
        "lfs.smudge.git-lfs smudge -- %f"|"lfs.smudge.git-lfs smudge --skip -- %f") ;;
        "lfs.process.git-lfs filter-process"|"lfs.process.git-lfs filter-process --skip") ;;
        git.clean.*|git.smudge.*) [[ "$value" == "git-crypt $4${key:+ --key-name=$key}" ]] ;;
        *) return 1 ;;
      esac ;;
    "branch.*.remote") [[ "$value" == origin ]] ;;
    "branch.*.merge") [[ "$value" == "refs/heads/$3" ]] ;;
    *) typed "$2${3:+.$3}.$4" "$value" && [[ "$VALUE" == "$value" ]] ;;
  esac
}
# settings <place>: all that its config has.
settings() {
  local -A keys=([/]="")
  local line key section="" name="" led="" all head="^\\[([a-z]+)( \"([^\"\\\\]+)\")?\\]\$" entry="^$tab([a-z]+) = (.*)\$"
  all_of "$copy/.git/$1config" ".git/$1config" 262144; all="$text"
  while IFS= read -r line; do
    if [[ "$line" =~ $head ]]; then section="${BASH_REMATCH[1]}" name="${BASH_REMATCH[3]}"; continue; fi
    [[ -n "$line" ]] || continue
    [[ -n "$section" && "$line" =~ $entry ]] || bad "$line" "is a line in .git/$1config, as in no copy"
    key="${BASH_REMATCH[1]}"
    [[ "$section.$key" != core.worktree ]] || led=1
    if [[ "$section" == remote ]]; then keys["/$name"]+=" $key "; elif [[ -z "$name" ]]; then keys[/]+=" $section.$key "; fi
    may "$1" "$section" "$name" "$key" "${BASH_REMATCH[2]}" || bad "$section.${name:+$name.}$key" "is set in .git/$1config, as in no copy"
  done <<< "${all%"$nl"}"
  [[ -z "$1" || -n "$led" ]] || bad ".git/$1config" "does not say where the files of the submodule are"
  # git takes the name of a remote without an address for a folder, which can be there.
  for name in "${!keys[@]}"; do
    [[ "$name" == / || "${keys["$name"]}" == *" url "* ]] || bad "remote.${name#/}.url" "is not set in .git/$1config, as in each copy"
  done
  # By these a fetch on the host writes nothing through a link in .git.
  for key in fetch.output fetch.parallel; do [[ "${keys[/]}" == *" $key "* ]] || bad "$key" "is not set in .git/$1config, as in each copy"; done
  kept+=("$all")
}
kept=() deep=()
declare -A ours=([/.git]=1)
for place in "${places[@]}"; do
  [[ "${known["/$place"]}" == "config hooks " ]] || bad container/mounts "does not name the settings and the hooks of ${place:-the copy} once each"
  steps "$copy/.git" "$place" .git/; steps "$side" "$place" container/
  file "$side/${place}config" "container/${place}config"; folder "$side/${place}hooks" "container/${place}hooks"
  g="$copy/.git/$place" at=".git/$place"
  for name in HEAD config; do file "$g$name" "$at$name"; done
  for name in hooks objects refs; do folder "$g$name" "$at$name"; done
  for f in "$g"* "$g"info/* "$g"objects/* "$g"objects/pack/* "$g"lfs/* "$g"git-crypt/* "$g"git-crypt/keys/*; do
    name="${f#"$g"}"
    case "$name" in
      HEAD|config|packed-refs|index|shallow|info/exclude|info/attributes|info/sparse-checkout) file "$f" "$at$name" ;;
      hooks|info|logs|refs|objects|lfs|git-crypt|objects/info|objects/pack|lfs/objects|git-crypt/keys) folder "$f" "$at$name" ;;
      objects/pack/*.pack|objects/pack/*.idx|objects/pack/*.rev|objects/pack/*.promisor) file "$f" "$at$name" ;;
      git-crypt/keys/*) ;;                                 # an empty folder can be there, from the original
      modules) [[ -z "$place" ]] || bad "$at$name" "has no place there"; steps "$copy/.git" modules/ .git/ ;;
      *) bad "$at$name" "has no place there" ;;
    esac
  done
  for f in "$g"hooks/* "$g"objects/info/*; do bad "$at${f#"$g"}" "has no place there"; done
  for name in refs logs git-crypt; do [[ ! -d "$g$name" ]] || deep+=("$g$name"); done
  settings "$place"
done
# Between .git/modules and the submodules there are folders alone, and nothing that no line names.
for way in "${!stepped[@]}"; do
  [[ "$way" == .git/* && -z "${known["/${way#.git/}"]:-}" ]] || continue
  for f in "$copy/$way"*; do [[ -n "${stepped["$way${f##*/}/"]:-}" ]] || bad "$way${f##*/}" "has no place there"; done
done
odd="$(find "${deep[@]}" ! -type d ! -type f -print 2>&1 | head -c 4096)"
[[ -z "$odd" ]] || bad "${odd#"$copy/"}" "is no plain file"
# The status of find comes last, as what no path can be. Not by wait: bash says at random that such a
# process has failed (nested_in() in repo-git-reset.sh), and an honest copy would be refused.
ended=""
while IFS= read -r -d "" f; do
  [[ "$f" != "status "* ]] || { ended="$f"; break; }
  [[ -n "${ours["${f#"$copy"}"]:-}" ]] || bad "${f#"$copy/"}" "has no place there"
done < <(find "$copy" -iname .git -print0 -prune 2>/dev/null; printf "status %s\0" "$?")
[[ "$ended" == "status 0" ]] || bad . "has a folder in it that cannot be looked into"
mkdir -p -- "${places[@]/#/"$to/"}" 2>&1 || exit 1
for i in "${!places[@]}"; do printf %s "${kept[i]}" > "$to/${places[i]}config" || exit 1; done 2>&1'
# _copies_as_it_should <n> <repository>: whether the copy that was made just now is one, and
# keeps its settings, for copies_altered. 1 where it is none, and 2 where that cannot be known, or
# they cannot be kept, with the reason in _copies_text.
_copies_as_it_should() {
  local rc=0 says
  _copies_parts "$1" "$2"
  # These three alone are cut out there, and nothing that stands beside them. So typed() has to name
  # what a setting may be, in itself: a list outside of what it may not be would be empty here,
  # and everything would pass.
  says="$(_copies_enter 2>/dev/null && awk '/^(typed|yes_or_no|plain)\(\) \{/ { on = 1 } on { print } /^}/ || (on && /^[a-z_]+\(\) \{.* \}$/) { on = 0 }' ./copy-make.sh)" || says=""
  copies_run 300 "${BASH:-bash}" -c "$_copies_made_prog" _ "${_copies_part[@]:0:3}" "$says" || rc=$?
  case "$rc" in
    0) return 0 ;;
    3) _copies_text="$(copies_shown "${COPIES_OUT[1]:-}" 300) ${COPIES_OUT[0]:-}"; return 1 ;;
    *) _copies_text="$(_ac_term "${COPIES_OUT[0]:-that took longer than 5 minutes}")"; return 2 ;;
  esac
}

# What `git lfs install` and `git lfs track` write as a hook, byte for byte: git-lfs 3.3 and
# newer, and three older texts. {{Command}} is the hook's name. They start git-lfs alone.
_copies_lfs_hooks=()
_copies_lfs_texts() {
  local begin='#!/bin/sh'$'\n''command -v git-lfs >/dev/null 2>&1 || { ' end='; exit 2; }'$'\n''git lfs {{Command}} "$@"'
  local text="This repository is configured for Git LFS but 'git-lfs' was not found on your path. If you no longer wish to use Git LFS, remove this hook by deleting "
  local file="the '{{Command}}' file in the hooks directory (set by 'core.hookspath'; usually '.git/hooks')."
  _copies_lfs_hooks=("${begin}printf >&2 \"\\n%s\\n\\n\" \"$text$file\"$end")
  for file in "$file" "'.git/hooks/{{Command}}'." ".git/hooks/{{Command}}."; do
    _copies_lfs_hooks+=("${begin}echo >&2 \"\\n$text$file\\n\"$end")
  done
}
_copies_lfs_texts

# What reads the copies' own files, all in one process that can be ended: they are an agent's
# by now. After the first four, git-lfs's hooks, and a name for its own files, three for each
# .git: its path; the settings it was made with, or for one that lies in a copy the folder of
# all that are kept of that; and the copy, or nothing for its own. Prints the number of the
# three, what is there now that was not, and a checksum of it, or - where it has none. Settings
# that are others now are read once, up to a size, into a file of the library's, and everybody
# goes by that.
# shellcheck disable=SC2016  # the shell that is started expands it
_copies_altered_prog='
cd / && export LC_ALL=C GIT_DIR=/dev/null || exit 1
lfs=("${@:1:4}") out="$5"; shift 5
printf -v nl "\n"
sum() { local s=""; s="$(git hash-object --stdin 2>/dev/null)" || s=""; printf %s "${s:--}"; }
tell() {
  local s=-
  if [[ -n "${2:-}" && -f "$2" && ! -L "$2" ]]; then
    [[ -n "$(head -c 262145 -- "$2" | tail -c +262145 | tr "\0" x)" ]] || s="$(head -c 262144 -- "$2" | sum)"
  fi
  printf "%s\t%s\t%s\n" "$i" "${1//[[:cntrl:]]/?}" "$s"
}
of_lfs() {
  local text
  [[ -f "$1" && ! -L "$1" ]] || return 1
  case "$2" in pre-push|post-checkout|post-commit|post-merge) ;; *) return 1 ;; esac
  for text in "${lfs[@]}"; do
    if printf "%s\n" "${text//"{{Command}}"/"$2"}" | cmp -s - "$1"; then return 0; fi
  done
  return 1
}
# Where git goes from a .git in a copy: nothing for one that goes by settings that were looked
# at already, those of the copy or of a submodule it was made with, or that leads nowhere here.
leads() {
  local to="$1" text=""
  if [[ -f "$1" && ! -L "$1" ]]; then
    text="$(head -c 4096 -- "$1" | tr -d "\0")"
    [[ "$text" == "gitdir: "* ]] || return 0
    to="${text#gitdir: }"; [[ "$to" == /* ]] || to="${1%/*}/$to"
  fi
  [[ -d "$to" ]] && to="$(cd -P -- "$to" 2>/dev/null && pwd)" || return 0
  case "$to" in
    "$top/.git") return 0 ;;
    "$top/.git/worktrees/"*)
      [[ ! -f "$to/commondir" || -L "$to/commondir" || "$(head -c 7 -- "$to/commondir"; echo .)" != "../..$nl." ]] || return 0 ;;
    "$top/.git/"*) [[ ! -f "$was/${to#"$top/.git/"}/config" ]] || return 0 ;;
  esac
  printf %s "$to"
}
# What is no plain file or folder in them, where git writes files: a link leads it to one of the
# user'"'"'s. Not what is told of by another name; nor a socket, which git cannot open; nor a HEAD
# that git made a link. One that nobody may list or enter is told of: it can hide a link that git
# finds by its name. Each git directory is searched from within, but for the folders of its single
# objects and of git-lfs'"'"'s, which can be thousands: both write a new one under another name first.
# These two are left out by their very place, since an agent can call any other folder so; and so is
# a submodule'"'"'s, or another one of this list, which has a turn of its own. Last of all: it can take the longest.
links() {
  local f i d name to n closed skip ended
  finder="$(type -P find)"
  for i in "${!gits[@]}"; do
    d="${gits[i]}" n=0 closed="" skip=() ended=""
    if [[ ! -r "$d" || ! -x "$d" ]]; then printf "%s\tclosed .\tclosed\n" "$i"; continue; fi
    for name in "${gits[@]}"; do
      # find takes some letters for a pattern. One with these is told of twice.
      [[ "$name" != "$d/"* || "${name#"$d/"}" == *[!A-Za-z0-9._/-]* ]] || skip+=(-o -path "./${name#"$d/"}")
    done
    : > "$out.err" || { failed=1; return; }
    while IFS= read -r -d "" f; do
      [[ "$f" == .* ]] || { ended="$f"; continue; }
      name="${f#./}" f="$d/${f#./}" to=pipe
      [[ -z "$closed" || "$f" != "$closed"* ]] || continue  # nobody can say what it is
      if [[ -d "$f" && ! -L "$f" ]]; then to=closed closed="$f/"
      else
        case "$name" in
          config|config.worktree|commondir|hooks) continue ;;
          hooks/*/*|hooks/*.sample) ;;
          hooks/*) continue ;;
        esac
      fi
      if [[ -L "$f" ]]; then
        to="$(readlink -n "$f"; printf "\n.")"
        [[ "${name##*/}" != HEAD || "$to" != refs/* || "/$to" == */../* ]] || continue
      fi
      (( ++n <= 20 )) || { printf "%s\tlinks\tmore\n" "$i"; ended="status 0 0"; break; }
      if [[ -L "$f" ]]; then to="link $to"; elif [[ "$to" != closed && ! -p "$f" ]]; then to=device; fi
      printf "%s\t%s %s\t%s\n" "$i" "${to%% *}" "${name//[[:cntrl:]]/?}" "$(printf %s "$to" | sum)"
    done < <({ cd -P -- "$d" && "$finder" . -type d ! -perm -500 -print0 \
      -o -type d \( -path "./objects/[0-9a-f][0-9a-f]" -o -path "./lfs/objects/[0-9a-f][0-9a-f]/[0-9a-f][0-9a-f]" "${skip[@]}" \) -prune \
      -o ! -type f ! -type d ! -type s -print0; } 2>"$out.err" | sort -z; printf "status %s\0" "${PIPESTATUS[*]}")
    # What a container removes meanwhile is no reason, and what is closed is told of. Without the
    # last line, or where find ended for no reason that it gave, nobody knows of all the links.
    case "$ended" in
      "status 0 0") ;;
      "status 1 0") [[ -s "$out.err" ]] || failed=1 ;;
      *) failed=1 ;;
    esac
    [[ -n "$closed" ]] || ! grep -qv "No such file or directory" "$out.err" || failed=1
  done
  rm -f -- "$out.err"
}
gits=() failed=0
declare -A seen=()
for (( i = 0; $# > 2; i++ )); do
  d="$1" was="$2" top="$3"; shift 3
  if [[ -n "$top" ]]; then
    top="$(cd -P -- "$top" 2>/dev/null && pwd)" || continue
    d="$(leads "$d")" was=/dev/null
    # Nor twice, where a file leads to one that is in the list itself.
    [[ -n "$d" && -z "${seen[$d]:-}" ]] || continue
    seen[$d]=1
  fi
  if [[ -L "$d" || ( -e "$d" && ! -d "$d" ) ]]; then tell "no folder"; continue; fi
  # One below the .git of the copy was searched with that, but where links() may not have gone.
  [[ -n "$top" && "$d" == "$top/.git/"* && "/${d#"$top/.git/"}" != */objects/* ]] || gits[i]="$d"
  if [[ -L "$d/config" || ( -e "$d/config" && ! -f "$d/config" ) || ( -z "$top" && ! -e "$d/config" ) ]]; then tell "config, no file"
  elif [[ -e "$d/config" ]]; then
    if [[ ! -r "$d/config" ]]; then tell "config, not to be read"
    elif ! head -c 262145 -- "$d/config" > "$out.$i"; then rm -f -- "$out.$i"; failed=1
    elif cmp -s "$out.$i" "$was"; then rm -f -- "$out.$i"; fi
  fi
  if [[ -L "$d/config.worktree" || -s "$d/config.worktree" || ( -e "$d/config.worktree" && ! -f "$d/config.worktree" ) ]]; then tell config.worktree "$d/config.worktree"; fi
  if [[ -L "$d/commondir" || ( -e "$d/commondir" && ! -f "$d/commondir" ) ]]; then tell commondir
  elif [[ -e "$d/commondir" ]]; then
    text="$(head -c 4 -- "$d/commondir"; echo .)"
    [[ "$text" == "./$nl." ]] || tell commondir "$d/commondir"
  fi
  if [[ -L "$d/hooks" || ( -e "$d/hooks" && ! -d "$d/hooks" ) ]]; then tell "hooks, no folder"; continue; fi
  n=0
  for f in "$d"/hooks/* "$d"/hooks/.[!.]* "$d"/hooks/..?*; do
    [[ -e "$f" || -L "$f" ]] || continue
    # git runs none of that name, and puts some there itself.
    [[ "$f" != *.sample ]] && ! of_lfs "$f" "${f##*/}" || continue
    (( ++n <= 20 )) || { tell "more in hooks"; break; }
    tell "hooks/${f##*/}" "$f"
  done
done
(( ${#gits[@]} == 0 )) || links
exit "$failed"'
# _copies_entries <file of settings> <array>: what git finds in it, asked of nothing else. 1
# where it cannot be read.
_copies_entries() {
  local -n _ce_out="$2"
  mapfile -d '' -t _ce_out < <(cd / && GIT_DIR=/dev/null git config --file "$1" --no-includes -z --list 2>/dev/null; printf 'status %s\0' "$?")
  [[ "${_ce_out[-1]}" == 'status 0' ]] || return 1
  unset '_ce_out[-1]'
}
# _copies_new_entries <settings now> <settings then> [inside]: adds to _copies_new the names of
# those that were not there, and to _copies_new_as each with its value. Not what git, git-lfs,
# gh and editors write beside their work, which runs nothing and leads nowhere. A branch's
# remote counts as that where it is one of the repository's by name, for git takes any other
# text for an address. inside: a repository that somebody made in a copy, so what git writes for
# a new one, or for a clone, is passed over too. Not for a partial one: there git log asks the
# address that it names for what is missing. Else also those that are not there any more, as
# "gone <name>", but for a branch's: git on the host does not write in a copy for some of them.
_copies_new=() _copies_new_as=()
_copies_new_entries() {
  local entry key
  local -a now=() before=()
  local -A earlier=() remotes=() named=()
  (( $(wc -c < "$1") <= 262144 )) || { _copies_new+=("config, too long for a copy's"); _copies_new_as+=(-); return; }
  _copies_entries "$1" now || { _copies_new+=("config, not to be read by git"); _copies_new_as+=(-); return; }
  _copies_entries "$2" before || true
  remotes[/.]=1
  for entry in "${before[@]}"; do earlier["/$entry"]=1; done
  [[ -z "${3:-}" ]] || before=("${now[@]}")
  for entry in "${before[@]}"; do
    [[ "$entry" != remote.*.url$'\n'* ]] || { key="${entry%%.url$'\n'*}"; remotes["/${key#remote.}"]=1; }
  done
  for entry in "${now[@]}"; do
    [[ -z "${earlier["/$entry"]:-}" ]] || continue
    earlier["/$entry"]=1 key="${entry%%$'\n'*}"
    case "$key" in
      branch.*.remote|branch.*.pushremote) [[ -z "${remotes["/${entry#*$'\n'}"]:-}" ]] || continue ;;
      branch.*.mergeoptions) ;;
      branch.*|remote.*.gh-resolved|lfs.repositoryformatversion) continue ;;
    esac
    [[ -z "${3:-}" ]] || case "$key" in
      core.repositoryformatversion|core.filemode|core.bare|core.logallrefupdates|core.symlinks|core.ignorecase|core.precomposeunicode) continue ;;
      remote.*.url|remote.*.fetch|remote.*.tagopt|remote.*.partialclonefilter) continue ;;
      submodule.active|submodule.*.active|submodule.*.url|user.name|user.email) continue ;;
      extensions.objectformat|extensions.refstorage) continue ;;
    esac
    # The last one has no checksum, so that nothing hides behind a hundred that were told once.
    if (( ${#_copies_new[@]} >= 100 )); then _copies_new+=("more settings"); _copies_new_as+=(-); return 0; fi
    _copies_new+=("$key"); _copies_new_as+=("entry $entry"); named["/$key"]=1
  done
  [[ -z "${3:-}" ]] || return 0
  earlier=()
  for entry in "${now[@]}"; do earlier["/$entry"]=1; done
  for entry in "${before[@]}"; do
    key="${entry%%$'\n'*}"
    [[ -z "${earlier["/$entry"]:-}${named["/$key"]:-}" && "$key" != branch.* ]] || continue
    named["/$key"]=1; _copies_new+=("gone $key"); _copies_new_as+=("entry gone $entry")
  done
}
# _copies_told_before <n> <repository> <place>: whether a launch has said all of _copies_new
# already. Adds what it is known by to _copies_telling, a line each, and to _copies_still those
# of them that were said.
_copies_telling="" _copies_still=""
_copies_told_before() {
  local i as said=1
  local -A told=()
  local -a lines=()
  if _copies_read "$COPIES_PROJECT/.sets/$1/told.$2"; then mapfile -t lines <<< "$_copies_text"; fi
  for as in "${lines[@]}"; do told["/$as"]=1; done
  for i in "${!_copies_new[@]}"; do
    as="${_copies_new_as[i]}"
    [[ "$as" != 'entry '* ]] || as="$(cd / && printf '%s' "$as" | GIT_DIR=/dev/null git hash-object --stdin 2>/dev/null)" || as=-
    if [[ "$as" == - ]]; then said=""; continue; fi
    as="$(_copies_word "$3") $(_copies_word "${_copies_new[i]}") $as"
    if [[ -n "${told["/$as"]:-}" ]]; then _copies_still+="$as"$'\n'; else said=""; fi
    _copies_telling+="$as"$'\n'
  done
  [[ -n "$said" ]]
}
# _copies_told_now <n> <repository> <lines>: puts them on record, unless they are.
_copies_told_now() {
  local file="${COPIES_PROJECT:?}/.sets/${1:?}/told.${2:?}"
  if [[ -z "$3" ]]; then rm -f -- "${file:?}" 2>/dev/null || true; return 0; fi
  _copies_read "$file" && [[ "$_copies_text" == "${3%$'\n'}" ]] || _copies_put "$file" "${3%$'\n'}" replace || true
}
# _copies_to_tell <place>, for copies_altered, with its variables: whether something is in _copies_new
# that is to be said now, and puts that on its lists.
_copies_to_tell() {
  local new=""
  (( ${#_copies_new[@]} > 0 )) || return 1
  known=1 _copies_telling="" _copies_still=""
  _copies_told_before "$n" "$name" "$1" || new=1
  if [[ -z "$once" ]]; then telling["$n/$name"]+="$_copies_still"; return 0; fi
  telling["$n/$name"]+="$_copies_telling"
  [[ -n "$new" ]] || return 1
  again["$n/$name"]=1
}
copies_altered() {
  local n name place out line i rc list gone more less known at what once="" first cut=""
  local -a sets dirs asked reported numbers repo_of place_at gits_there in_place in_place_as
  local -A telling=() again=() closed_in=() unseen_in=()
  if [[ "${1:-}" == --once ]]; then once=1; shift; fi
  sets=("$@")
  (( $# > 0 )) || { copies_sets; sets=("${COPIES_SETS[@]}"); }
  known=0 out="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM.altered"
  # What an agent made in a copy comes in a run of its own: however much it is, it takes no time
  # from the copies' own settings.
  for first in 1 ""; do
    dirs=() asked=() numbers=() repo_of=() place_at=() rc=0
    for n in "${sets[@]}"; do
      _copies_list "$n"
      for name in "${_copies_names[@]}"; do
        at="$COPIES_PROJECT/.sets/$n/as-made/$name"
        if [[ -n "$first" ]]; then
          _copies_places "$n" "$name" || continue
          for place in "${_copies_where[@]}"; do
            [[ -f "$at/${place}config" ]] || continue
            dirs+=("$COPIES_PROJECT/$n/$name/.git${place:+/${place%/}}"); numbers+=("$n"); repo_of+=("$name"); place_at+=("$place")
            asked+=("${dirs[-1]}" "$at/${place}config" ""); telling["$n/$name"]=""
          done
        else
          line="$COPIES_PROJECT/.sets/$n/gits.$name"
          [[ -d "$at" && -f "$line" && ! -L "$line" ]] && { mapfile -d '' -t gits_there < "$line"; } 2>/dev/null || continue
          for place in "${gits_there[@]}"; do
            if [[ "$place" == / ]]; then unseen_in["$n/$name"]=1; continue; fi
            if [[ "$place" == /* ]]; then
              # As long as it is so. What can be entered of a .git is looked into further down.
              place="$COPIES_PROJECT/$n/$name$place"
              [[ "$place" != */.[gG][iI][tT] || ! -x "$place" ]] || continue
              [[ ! -d "$place" || -L "$place" || ( -r "$place" && -x "$place" ) ]] || closed_in["$n/$name"]+="${place#"$COPIES_PROJECT/$n/$name/"}"$'\n'
              continue
            fi
            [[ -n "$place" ]] || { _copies_say "$(_ac_term "$COPIES_PROJECT/$n/$name") has more than 500 repositories in it, and only so many are looked at for settings that somebody planted"; continue; }
            dirs+=("$COPIES_PROJECT/$n/$name/$place"); numbers+=("$n"); repo_of+=("$name"); place_at+=("$place")
            asked+=("${dirs[-1]}" "$at" "$COPIES_PROJECT/$n/$name")
          done
        fi
      done
    done
    (( ${#dirs[@]} > 0 )) || continue
    copies_run 10 "${BASH:-bash}" -c "$_copies_altered_prog" _ "${_copies_lfs_hooks[@]}" "$out" "${asked[@]}" || rc=$?
    if (( rc != 0 )); then
      cut=1
      line=""
      for i in "${!COPIES_OUT[@]}"; do [[ "${COPIES_OUT[i]}" =~ ^[0-9]+$'\t' ]] || { line="$(copies_shown "${COPIES_OUT[i]}" 200)"; break; }; done
      [[ "$rc" != 1 ]] || copies_room || line="no room on the disk of $(_ac_term "$COPIES_PROJECT")"
      _copies_say "whether somebody changed the settings of the copies could not be told${line:+ ($line)}"
    fi
    reported=("${COPIES_OUT[@]}")
    for i in "${!dirs[@]}"; do
      _copies_new=() _copies_new_as=() in_place=() in_place_as=() name="${repo_of[i]}" n="${numbers[i]}"
      if [[ -f "$out.$i" ]]; then
        if [[ -n "$first" ]]; then _copies_new_entries "$out.$i" "${asked[3 * i + 1]}"; else _copies_new_entries "$out.$i" /dev/null inside; fi
        rm -f -- "${out:?}.$i"
      fi
      for line in "${reported[@]}"; do
        [[ "$line" == "$i"$'\t'*$'\t'* ]] || continue
        line="${line#*$'\t'}"
        case "$line" in
          links$'\t'*|link\ *|pipe\ *|device\ *|closed\ *) in_place+=("${line%$'\t'*}"); in_place_as+=("${line##*$'\t'}") ;;
          *) _copies_new+=("${line%$'\t'*}"); _copies_new_as+=("${line##*$'\t'}") ;;
        esac
      done
      for what in new links; do
        [[ "$what" == new ]] || { _copies_new=("${in_place[@]}"); _copies_new_as=("${in_place_as[@]}"); }
        _copies_to_tell "${place_at[i]}" || continue
        if [[ "$what" == links ]]; then _copies_links_say "$n" "$name" "${place_at[i]}" "$first" "$once"; continue; fi
        list="" gone="" more=0 less=0
        for line in "${_copies_new[@]}"; do
          case "$line" in
            "gone "*) (( ++less <= 5 )) && gone+="${gone:+, }\"$(copies_shown "${line#gone }")\""; continue ;;
            "no folder"|"config, "*|"hooks, "*|"more "*) ;;        # words of ours
            *) line="$(copies_shown "$line")" ;;
          esac
          (( ++more > 5 )) || list+="${list:+, }\"$line\""
        done
        (( more <= 5 )) || list+=" and more"
        (( less <= 5 )) || gone+=" and more"
        _copies_altered_say "$n" "$name" "${place_at[i]}" "$first" "$list" "$once" "$gone"
      done
    done
  done
  for at in "${!closed_in[@]}"; do
    n="${at%%/*}" name="${at#*/}" _copies_new=() _copies_new_as=()
    mapfile -t _copies_new <<< "${closed_in["$at"]%$'\n'}"
    for i in "${!_copies_new[@]}"; do _copies_new[i]="closed ${_copies_new[i]}"; _copies_new_as[i]=closed; done
    ! _copies_to_tell "" || _copies_shut_say "$n" "$name" "$once"
  done
  for at in "${!unseen_in[@]}"; do
    n="${at%%/*}" name="${at#*/}" _copies_new=("not seen to its end") _copies_new_as=(unseen)
    ! _copies_to_tell "" || _copies_unseen_say "$n" "$name" "$once"
  done
  # What is gone goes from the record too, or nobody would hear of it when a container brings it
  # back. Not after a look that did not see everything: then the record only gets longer.
  for at in "${!telling[@]}"; do
    n="${at%%/*}" name="${at#*/}" line="${telling["$at"]}"
    if [[ -n "$cut" ]]; then
      [[ -n "${again["$at"]:-}" ]] || continue
      ! _copies_read "$COPIES_PROJECT/.sets/$n/told.$name" || line="$_copies_text"$'\n'"$line"
    fi
    _copies_told_now "$n" "$name" "$line"
  done
  return "$known"
}
_copies_altered_say() {  # <n> <repository> <place> <the copy's own> <names> <once> <names of what is gone>
  local git="$COPIES_PROJECT/$1/$2" file
  if [[ -n "$4" ]]; then
    git+="/.git${3:+/${3%/}}"
    printf 'WARNING: %s is not as it was made.%s%s\n' "$(_ac_term "$git")" "${5:+ New in it: $5.}" "${7:+ Gone from it: $7.}" >&2
  else
    printf 'WARNING: %s/%s is of another repository in this copy, and has\n' "$(_ac_term "$git")" "$(copies_shown "$3")" >&2
    printf '         more in it than git writes there: %s.\n' "$5" >&2
    git+="/$3"
  fi
  if [[ -n "$4" ]]; then printf '         Git on this computer goes by that, and an editor runs git by itself. If it was not you, a\n' >&2
  # Somebody made it there, or the project itself has it among its files, as test data.
  else printf '         Git goes by that there. If it is not yours, nor from the files of the project itself, a\n' >&2; fi
  printf '         container did it: open this copy in no editor, and run no git in it here. What work is in it\n' >&2
  printf '         can be pushed from a container: %s\n' "$(copies_again "$1")" >&2
  if [[ -n "$6" ]]; then
    printf '         A launch says this once. ./copies.sh list goes on saying it, and how to look at it.\n' >&2
    return 0
  fi
  file="$(_copies_word "$git/config")"
  if [[ -d "$git" && ! -L "$git" && -f "$git/config" && ! -L "$git/config" ]]; then
    # No git to look with, and one that knows of no repository to write with: in the copy's folder
    # git would go by these very settings, start the pager that they name, and wait for ever where
    # they include a pipe.
    printf '         To look at the settings, which runs nothing: cat -v %s\n' "$file" >&2
    printf '         To end this, take out what nobody needs: GIT_DIR=/dev/null git config --file %s --unset-all <key>\n' "$file" >&2
    printf '         A hook is a file, to be removed as such. Or remove the set: ./copies.sh rm %s\n' "$1" >&2
    [[ -z "${7:-}" ]] || printf '         All settings as they were when it was made: cp %s %s\n' "$(_copies_word "$COPIES_PROJECT/.sets/$1/as-made/$2/$3config")" "$file" >&2
  else
    printf '         Its settings are no file in it, so there is nothing to look at safely. To end this, remove\n' >&2
    printf '         the set: ./copies.sh rm %s\n' "$1" >&2
  fi
}
_copies_links_say() {  # <n> <repository> <place> <the copy's own> <once>, of what is in _copies_new
  local git="$COPIES_PROJECT/$1/$2" line list="" what=links waits="" pipes="" closed=""
  if [[ -n "$4" ]]; then git+="/.git${3:+/${3%/}}"; else git+="/$3"; fi
  for line in "${_copies_new[@]:0:5}"; do
    list+="${list:+, }$(copies_shown "${line#* }")"
    case "$line" in
      link\ *|links) ;;
      closed\ *) list+=" (a folder that cannot be looked at)" closed=1 ;;
      *) list+=" (a ${line%% *})" pipes=1 ;;
    esac
  done
  [[ -z "$pipes" ]] || { what+=" or pipes" waits=", and waits without end at a pipe"; }
  [[ -z "$closed" ]] || { what+=" or closed folders" waits+=", and a closed folder can hide such a link"; }
  (( ${#_copies_new[@]} <= 5 )) || list+=" and more"
  if [[ -n "$4" ]]; then printf 'WARNING: %s has %s that were not there when it was made: %s.\n' "$(_ac_term "$git")" "$what" "$list" >&2
  else printf 'WARNING: %s/%s has %s, and git makes none: %s.\n' "$(_ac_term "${git%"/$3"}")" "$(copies_shown "$3")" "$what" "$list" >&2; fi
  printf '         Git on this computer writes through them into the files that they name%s.\n' "$waits" >&2
  printf '         Run no git there, and open it in no editor. What work is in it can be pushed from a container: %s\n' "$(copies_again "$1")" >&2
  printf '         To end this, remove the links in that container, or remove the set: ./copies.sh rm %s\n' "$1" >&2
  if [[ -n "$5" ]]; then printf '         A launch says this once. ./copies.sh list goes on saying it.\n' >&2
  else printf '         To see where they lead, which runs nothing: find %s ! -type f ! -type d -exec ls -ld {} +\n' "$(_copies_word "$git")" >&2; fi
}
_copies_shut_say() {  # <n> <repository> <once>, of the folders in _copies_new
  local copy="$COPIES_PROJECT/$1/$2" line list=""
  for line in "${_copies_new[@]:0:5}"; do list+="${list:+, }$(copies_shown "${line#* }")"; done
  (( ${#_copies_new[@]} <= 5 )) || list+=" and more"
  printf 'WARNING: %s has folders that cannot be looked at: %s.\n' "$(_ac_term "$copy")" "$list" >&2
  printf '         A repository in one can have a link through which git on this computer writes into one of\n' >&2
  printf '         your files. Run no git there, and open this copy in no editor. What work is in it can be pushed\n' >&2
  printf '         from a container: %s\n' "$(copies_again "$1")" >&2
  printf '         To end this, open them in that container (chmod u+rwx), or remove the set: ./copies.sh rm %s\n' "$1" >&2
  [[ -z "$3" ]] || printf '         A launch says this once. ./copies.sh list goes on saying it.\n' >&2
}
_copies_unseen_say() {  # <n> <repository> <once>
  printf 'WARNING: %s could not be gone through to its end when it was last looked at.\n' "$(_ac_term "$COPIES_PROJECT/$1/$2")" >&2
  printf '         There can be a repository in it that a container made, with settings or links that make git on\n' >&2
  printf '         this computer do harm. Run no git there, and open this copy in no editor. What work is in it can\n' >&2
  printf '         be pushed from a container: %s\n' "$(copies_again "$1")" >&2
  [[ -z "$3" ]] || printf '         A launch says this once. ./copies.sh list goes on saying it, until a look came to its end.\n' >&2
}

# ── Making and removing ──────────────────────────────────────────────────────

# _copies_one_file <copy>: sets _copies_text to two files of the default branch that the copy's disk
# takes for one, "x and X"; 1 where there are none. git finds a change there for ever, so a set
# with such a copy is never free. git is asked in the copy, which copy-make.sh has just made with
# settings of ours and no container has had. In the original it would go by what an agent can have
# written, and wait for ever at an include that is a pipe.
#   It is a hint, so it may not take long, and where it would, there is none: a tree that has itself
# in it many times over has more files than anybody can list. git ends once nobody reads on.
_copies_one_file() {
  local head="" i
  [[ "$1/.git/HEAD" -ef "$1/.git/head" ]] || return 1
  _ac_read_bounded head head -c 4096 -- "$1/.git/HEAD" || return 1
  # shellcheck disable=SC2016  # the shell that is started expands it
  copies_run 10 "${BASH:-bash}" -c '
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_NAMESPACE
    export LC_ALL=C GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none
    cd / && git -C "$1" -c core.hooksPath=/dev/null -c core.fsmonitor=false ls-tree -r -z --name-only "$2" 2>/dev/null \
      | tr "\n\0" "?\n" | head -c 134217728 \
      | awk "NR > 1000000 { exit } { key = tolower(\$0); if (key in seen) { print seen[key]; print \$0; if (++n == 100) exit } else seen[key] = \$0 }"' \
    _ "$1" "refs/remotes/origin/${head#ref: refs/heads/}" || return 1
  for (( i = 0; i + 1 < ${#COPIES_OUT[@]}; i += 2 )); do
    [[ "$1/${COPIES_OUT[i]}" -ef "$1/${COPIES_OUT[i + 1]}" ]] || continue
    _copies_text="$(copies_shown "${COPIES_OUT[i]}") and $(copies_shown "${COPIES_OUT[i + 1]}")"
    return 0
  done
  return 1
}
# _copies_free_name <n> <original> <variable>: a name for its copy; 1 where both are taken.
_copies_free_name() {
  local -n _cf_out="$3"
  local try plain="${2##*/}"
  [[ "$2" != @* ]] || plain="${2#@}"
  for try in "$plain" "$(LC_ALL=C workcopy_tag "$2")"; do
    _cf_out="$try"
    _copies_named "$try" || continue
    [[ -e "$COPIES_PROJECT/$1/$try" || -L "$COPIES_PROJECT/$1/$try" \
      || -e "$COPIES_PROJECT/.sets/$1/original.$try" || -e "$COPIES_PROJECT/.sets/$1/volume.$try" || -e "$COPIES_PROJECT/.sets/$1/making.$try" \
      || -e "$COPIES_PROJECT/.sets/$1/container/$try" || -L "$COPIES_PROJECT/.sets/$1/container/$try" \
      || -e "$COPIES_PROJECT/.sets/$1/launcher/$try" || -L "$COPIES_PROJECT/.sets/$1/launcher/$try" ]] || return 0
  done
  return 1
}

# _copies_no_wall <what is missing> <what to do about it>: says that copies are made without
# the wall, or 1 where that is not to be. Nothing that the original holds leads here, nor
# anything that ran inside: see copy-wall.sh.
_copies_wall_less=""
_copies_no_wall() {
  if [[ "${SANDBOX_COPIES_WALL:-on}" == must ]]; then
    _copies_error "nothing is copied, since SANDBOX_COPIES_WALL is must and there can be no wall around the copying here: $1. $2"
    return 1
  fi
  _copies_wall_less=1
  printf 'WARNING: copies are made without the wall that keeps the copying to its own folder: %s. %s\n' "$1" "$2" >&2
  printf '         With SANDBOX_COPIES_WALL=off in sandbox.local.env this is not said; with must such a launch is refused.\n' >&2
}
# _copies_wall_over <label>: whether no container with it runs any more. Where the process
# that started it was killed, it ends by itself a moment later.
_copies_wall_over() {
  local i
  for (( i = 0; i < 20; i++ )); do
    copies_run 10 docker ps --filter "label=$1" --format '{{.ID}}' || return 1
    (( ${#COPIES_OUT[@]} > 0 )) || return 0
    sleep 0.5
  done
  return 1
}

# _copies_over <status of copy-wall.sh>: whether that says that all is over that ran inside. 126
# says it is not, and where a signal ended the wall itself, nothing says so. It waits for the
# end after three signals.
_copies_over() { (( $1 != 126 )) && { (( $1 <= 128 )) || [[ "$1" =~ ^(129|130|143)$ ]]; }; }
# _copies_none_there <original> <word>: whether status 3 of copy-make.sh, with this word, fits
# what can be seen from here, without git. It comes from inside the wall, and with it the
# container gets the original itself. So where there is a .git of any kind, one thing alone is
# believed: that a plain one has no origin, where its settings do not have that word, nor
# include others. Each launch makes a commondir there that names this very folder, and an empty
# config.worktree, so that no container can: those two are as good as none.
_copies_none_there() {
  local LC_ALL=C text="" git="$1/.git"       # the limit is in bytes, and a Turkish I gets no dot
  [[ -e "$git" || -L "$git" ]] || return 0
  if [[ -e "$git/commondir" || -L "$git/commondir" ]]; then
    # By its bytes, as od has them: ./ and the end of the line, and nothing behind that.
    [[ -f "$git/commondir" && ! -L "$git/commondir" ]] && _ac_read_bounded text od -An -tx1 -N 4 -- "$git/commondir" \
      && [[ "${text//[[:space:]]/}" == 2e2f0a ]] || return 1
  fi
  if [[ -e "$git/config.worktree" || -L "$git/config.worktree" ]]; then
    [[ -f "$git/config.worktree" && ! -L "$git/config.worktree" && ! -s "$git/config.worktree" ]] || return 1
  fi
  [[ "$2" == no-origin && -d "$git" && ! -L "$git" && -f "$git/config" && ! -L "$git/config" ]] \
    && _ac_read_bounded text head -c 262145 -- "$git/config" && (( ${#text} <= 262144 )) \
    && [[ "${text,,}" != *origin* && "${text,,}" != *include* ]]
}

copies_ensure() {
  local rc=0
  _copies_make "$@" || rc=$?
  # Each failure ends with where to read on. No message of a failed launch names a way round
  # copies: a container would work in the original itself then, and whoever is inside the wall can
  # bring each of these failures about. The page has it, where nobody inside can speak along.
  case "$rc" in
    0|3|129|130|143) ;;                                       # no failure, or somebody stopped it
    *) copies_read_on ;;
  esac
  return "$rc"
}
copies_read_on() { printf '       If it stays so, read on in docs/container-copies.md (in your ai-containers folder): When a copy cannot be made\n' >&2; }
# _copies_wishes <list>: what you have set for the copying, looked at, and the options for
# copy-make.sh from it.
_copies_wishes() {
  local -n _cw_out="$1"
  case "${SANDBOX_COPIES_IGNORED:-on}" in
    on) ;;
    off) _cw_out=(--no-ignored) ;;
    *) _copies_error "SANDBOX_COPIES_IGNORED takes on or off; it is: $(_ac_term "$SANDBOX_COPIES_IGNORED")"; return 1 ;;
  esac
  # copy-make.sh keeps to it, and has a number of its own where there is none.
  if [[ -n "${SANDBOX_COPIES_MINUTES:-}" ]] && { [[ ! "$SANDBOX_COPIES_MINUTES" =~ ^[1-9][0-9]{0,3}$ ]] || (( SANDBOX_COPIES_MINUTES > 1440 )); }; then
    _copies_error "SANDBOX_COPIES_MINUTES takes a whole number of minutes from 1 to 1440; it is: $(_ac_term "$SANDBOX_COPIES_MINUTES")"
    return 1
  fi
}
_copies_make() {
  local n="${1:?}" place="$3" recs="${COPIES_PROJECT:?}/.sets/$1" original="" dir copy name="" said rc i tries=0 why label rests="" one
  local -a flags=() wall=()
  COPIES_PATH="" COPIES_WHY=""
  _copies_wishes flags || return 1
  case "${SANDBOX_COPIES_WALL:-on}" in
    on|off|must) ;;
    *) _copies_error "SANDBOX_COPIES_WALL takes on, off or must; it is: $(_ac_term "$SANDBOX_COPIES_WALL")"; return 1 ;;
  esac
  if _copies_busy "$n" || [[ -z "$_copies_own" ]]; then
    _copies_error "set $n is not this launch's, so nothing is made in it"
    return 1
  fi
  if ! _copies_physical "$2" original; then
    _copies_error "the folder to be copied is not there, or may not be entered: $(_ac_term "$2"). See to that, and launch again"
    return 1
  fi
  dir="$(copies_dir)" && _copies_apart "$original" "$dir" || return 1

  # The copy that is there. Where somebody removed its folder, its records go too.
  for i in "$recs"/original.*; do
    _copies_read "$i" && _copies_same "$_copies_text" "$original" || continue
    name="${i##*/original.}" copy="$COPIES_PROJECT/$n/${i##*/original.}"
    _copies_named "$name" || continue
    if [[ -d "$copy" && ! -L "$copy" ]]; then
      if ! _copies_read "$recs/path.$name" || [[ "$_copies_text" != "$place" ]]; then
        _copies_put "$recs/path.$name" "$place" replace || { _copies_unrecorded; return 1; }
      fi
      _copies_added "$n" "$name" "$(_ac_term "$original")"
      COPIES_PATH="$copy"
      return 0
    elif [[ -e "$copy" || -L "$copy" ]]; then
      _copies_error "a link or a file is in the place of a copy: $(_ac_term "$copy"). Put the copy back, or take another set: $(copies_again new)"
      return 1
    fi
    _copies_parts "$n" "$name"
    _copies_away "${_copies_part[@]}" || true              # where one stays, the name is taken
    rm -f -- "${i:?}"
    _copies_forget "$n" "$name"
  done
  if ! _copies_free_name "$n" "$original" name; then
    _copies_error "something else is in the place of the copy of $(_ac_term "$original"): $(_ac_term "$COPIES_PROJECT/$n/$name"). Take another set: $(copies_again new)"
    return 1
  fi
  flags+=(--for-container="$recs/container/$name" ${4:+--original-id="$4"})
  copy="$COPIES_PROJECT/$n/$name"
  if [[ "${SANDBOX_COPIES_WALL:-on}" != off && -z "$_copies_wall_less" ]]; then
    label="ai-containers.copying=${COPIES_PROJECT##*/}/$_copies_me"
    wall=(./copy-wall.sh --from "$original" --write "$copy" --write "$recs/container/$name" --hide "$dir" --label "$label" --label "ai-containers.copyset=${COPIES_PROJECT##*/}/$n")
    if i="$(ai_containers_owner_id 2>/dev/null)"; then wall+=(--label "ai-containers.owner=$i"); fi
    # Not by its path, which is looked at once more inside: see _ac_take.
    wall+=(--script copy-make.sh ${_copies_here_id:+--here-id "$_copies_here_id"} --)
    # On Linux the wall is a container of that image, which is built where it is missing.
    [[ "$OSTYPE" != linux* ]] || copies_image || true
  fi

  while :; do
    # The record names the process that copies, not this one: where this one alone is
    # killed, that one goes on, and nobody may remove the folder under it.
    #   Inside the wall something can live on after that one as well, and write to this very
    # path for as long as it does, whatever stands there. On Linux its container has the set's
    # label. On a Mac nobody can say so once the wall was killed. So there the record names
    # process 1 from the start, which lives until the machine is started anew, and the process
    # that copies only once the wall has said that all is over. That one stays to do it, also
    # where a signal has ended this launch. Half a copy goes after a new start as after any
    # launch that was stopped, and the other copies of the set are as they were.
    rests=""; [[ "$OSTYPE" != darwin* ]] || (( ${#wall[@]} == 0 )) || rests=1
    rc=0
    said="$(
      exec 2>&1
      for dir in "$COPIES_PROJECT/$n" "$recs/container"; do [[ -d "$dir" && ! -L "$dir" ]] || mkdir -m 700 -- "$dir" || exit 1; done
      i="$BASHPID"; i="$(_seed_proc "$i")" one="$i"
      if [[ -n "$rests" ]]; then
        trap : HUP INT TERM                                  # not '', which the wall would get as well
        one="$(_seed_proc 1)"
      fi
      [[ -n "$i" && -n "$one" ]] || { _copies_error "the system does not say when the copying began (ps), so it cannot be recorded. Try again"; exit 1; }
      _copies_put "$recs/making.$name" "$one" || { _copies_unrecorded; exit 1; }
      # Both folders are made here, and copy-make.sh fills them: so nothing above them has to be
      # writable for it (copy-wall.sh). After the record: a launch that is killed in between
      # leaves half a copy, or a record alone, and either goes with the next one. The other way
      # round it would leave a folder that nobody can tell anything of.
      mkdir -m 700 -- "$copy" "$recs/container/$name" || exit 1
      [[ -z "${SANDBOX_COPIES_MINUTES:-}" ]] || export SANDBOX_COPIES_MINUTES
      _copies_enter || exit 1
      (( ${#wall[@]} > 0 )) || wall=(./copy-make.sh)
      [[ -n "$rests" ]] || exec "${BASH:-bash}" "${wall[@]}" "$original" "$copy" "${flags[@]}"
      "${BASH:-bash}" "${wall[@]}" "$original" "$copy" "${flags[@]}" || rc=$?
      ! _copies_over "$rc" || _copies_put "$recs/making.$name" "$i" replace || _copies_unrecorded
      exit "$rc"
    )" || rc=$?
    # Nothing was started: what is missing, and what to do about it. Not by the word of the
    # wall alone: where the folders are not the two empty ones from above, something was.
    if (( rc == 125 && ${#wall[@]} > 0 )) && rmdir "$copy" "$recs/container/$name" 2>/dev/null; then
      rm -f -- "${recs:?}/making.$name"
      why="${said%$'\n'*}"
      _copies_no_wall "${why##*$'\n'}" "${said##*$'\n'}" || { rmdir "${COPIES_PROJECT:?}/${n:?}" "${recs:?}/container" 2>/dev/null || true; return 1; }
      wall=()
      continue
    fi
    (( rc != 125 )) || rc=1
    if (( ${#wall[@]} > 0 )) && { (( rc == 126 )) || { [[ -n "$rests" ]] && ! _copies_over "$rc"; }; }; then
      # So nothing is removed, and it is not tried again, whatever was said: that comes from inside.
      if [[ -n "$rests" ]]; then said+=$'\n'"ERROR: set $n is $_copies_resting, since something that made a copy there may still run. The next launch takes another one"
      else said+=$'\n'"       Launch again: set $n is in use for as long as its container runs"; fi
      rc=1
      break
    elif (( rc != 0 )); then
      # Where copy-make.sh itself was killed, what it started ends a moment later. What
      # cannot be removed keeps its record, and the next launch tries again.
      (( rc <= 128 )) || sleep 0.5
      _copies_parts "$n" "$name"
      if (( rc > 128 && ${#wall[@]} > 0 )) && [[ "$OSTYPE" == linux* ]] && ! _copies_wall_over "$label"; then :
      elif _copies_away "${_copies_part[@]}"; then rm -f -- "${recs:?}/making.$name"; fi
      rmdir "${COPIES_PROJECT:?}/${n:?}" "${recs:?}/container" 2>/dev/null || true
    fi
    # On a busy Mac bash cannot always give the copying a process group.
    [[ "$rc" == 1 && "$said" == *'no process group of its own'* ]] && (( ++tries < 2 )) || break
  done
  if (( rc == 3 )); then COPIES_WHY="${said##*$'\n'}"; said="${said%"$COPIES_WHY"}"; said="${said%$'\n'}"; COPIES_WHY="${COPIES_WHY#  | }"; fi
  # It names files and settings that an agent wrote, and what a filter says is the filter's own.
  if [[ -n "$said" ]]; then
    # In C, or a line that ends in half a letter would take the next one along, the wall's own even.
    while LC_ALL=C IFS= read -r i; do _ac_term "$i"; printf '\n'; done <<< "$said" >&2
  fi
  if (( rc == 3 )) && ! _copies_none_there "$original" "$COPIES_WHY"; then
    i="" why=""
    [[ ! "$COPIES_WHY" =~ ^(not-git|not-top|no-origin)$ ]] || i=" ($COPIES_WHY)"
    [[ "$COPIES_WHY" != no-origin ]] || why=". If all of that is yours, give the repository a remote named origin, and it is copied"
    _copies_error "$(_ac_term "$original") has a .git, but what was to copy it says that there is nothing to copy$i. A container can have brought that about, and would get the folder itself then, so nothing is launched. See what stands in $(_ac_term "$original/.git")$why"
    rc=5
  elif [[ -z "$said" ]] && (( rc != 0 && rc != 3 && rc <= 128 )); then
    _copies_error "the copying of $(_ac_term "$original") ended without a word (status $rc), so nothing is launched. Try again"
  fi
  # Whatever was said in there, and however it ended.
  if (( rc == 0 )); then
    _copies_as_it_should "$n" "$name" || rc=$?
    if (( rc != 0 )); then
      # So for a fresh clone with the same settings, too.
      if [[ "$rc $_copies_text" == '1 '*'config is longer than 256 KB' ]]; then _copies_error "the settings of $(_ac_term "$original") are longer than 256 KB, and no copy has so many, so nothing is launched. With a shorter .git/config it can be copied"
      elif (( rc == 1 )); then _copies_error "the copy of $(_ac_term "$original") is not what it should be: $_copies_text. Something in the original can have brought that about, so the copy is removed, and nothing is launched. docs/container-copies.md (in your ai-containers folder) says what to do, under \"A damaged .git\""
      else _copies_error "the copy of $(_ac_term "$original") could not be looked at, so it is removed, and nothing is launched: $_copies_text. Try again"; fi
      _copies_parts "$n" "$name"
      ! _copies_away "${_copies_part[@]}" || rm -f -- "${recs:?}/making.$name"
      rmdir "${COPIES_PROJECT:?}/${n:?}" "${recs:?}/container" "${recs:?}/as-made" 2>/dev/null || true
      rc=5
    fi
  fi
  if (( rc != 0 )); then
    case "$rc" in
      # Another folder than the launch judged.
      4) printf '       Something is changing it, so nothing is launched. See what stands there before you try again.\n' >&2; rc=1 ;;
      3) ;;
      *) (( rc > 128 )) || rc=1 ;;
    esac
    return "$rc"
  fi

  # original.<name> comes after the others: from then on the copy counts as finished, also
  # where making.<name> is still there.
  _copies_forget "$n" "$name"
  i="$(_copies_moment)" || i="not known"
  if ! _copies_put "$recs/folder.$name" "$(_copies_folder_id "$original" || printf -- -)" || ! _copies_put "$recs/path.$name" "$place" || ! _copies_put "$recs/made.$name" "$i" \
    || ! _copies_put "$recs/original.$name" "$original"; then
    _copies_unrecorded
    return 1
  fi
  rm -f -- "${recs:?}/making.$name"
  COPIES_PATH="$copy"
  ! _copies_one_file "$copy" \
    || _copies_say "set $n will not be handed out again once this launch is over: $(_ac_term "$name") has files that this disk takes for one ($_copies_text), so git always finds a change there. To remove it then: ./copies.sh rm $n"
}

# _copies_folder_id <folder>: its inode and the second in which it was made, or 0 or - where the disk
# does not know that. The inode alone does not do: a disk gives that of a folder that was removed
# to the next one. Nor does the number of the disk, which can be another after a new start.
_copies_folder_id() { LC_ALL=C gnustat -c '%i %W' -- "$1" 2>/dev/null || LC_ALL=C stat -c '%i %W' -- "$1" 2>/dev/null || LC_ALL=C stat -f '%i %B' -- "$1" 2>/dev/null; }
copies_same_folder() {
  local now
  _copies_read "${COPIES_PROJECT:?}/.sets/$1/folder.$2" && now="$(_copies_folder_id "$3")" || return 0
  [[ "$now" == "$_copies_text" ]]
}
copies_original_moved() {
  local now
  [[ ! -e "$3" && ! -L "$3" && -d "$4" ]] && _copies_read "${COPIES_PROJECT:?}/.sets/$1/folder.$2" && now="$(_copies_folder_id "$4")" || return 1
  [[ "$now" == "$_copies_text" && "$now" =~ ^[1-9][0-9]*\ [1-9][0-9]*$ ]]
}
_copies_before=' (what was there before)'
copies_disown() {
  local file="${COPIES_PROJECT:?}/.sets/${1:?}/original.${2:?}"
  _copies_read "$file" && _copies_put "$file" "${3:-$_copies_text$_copies_before}" replace || { _copies_unrecorded; return 1; }
}
copies_disowned() { [[ "$1" == *"$_copies_before" && "${1%"$_copies_before"}" -ef "$2" ]]; }
copies_undo() {
  local recs="${COPIES_PROJECT:?}/.sets/${1:?}"
  # As copies_drop does: from here on it is half a copy.
  _copies_put "$recs/making.$2" "$_copies_me" replace || { _copies_unrecorded; return 1; }
  rm -f -- "${recs:?}/original.$2"
  _copies_parts "$1" "$2"
  if ! _copies_away "${_copies_part[@]}"; then
    _copies_error "a copy that is no use cannot be removed whole; what is left: $(_ac_term "$_copies_text")"
    return 1
  fi
  _copies_forget "$1" "$2"
  rm -f -- "${recs:?}/making.$2"
  rmdir "${COPIES_PROJECT:?}/$1" 2>/dev/null || true
}
# _copies_say_launchers, after a whole look: the branches by which files in .ai-containers change once
# somebody checks them out in his own folder, or merges and pulls them, the first three with the names
# of the files. It is a help and no protection: copy-judge.sh does not see what was pushed to the
# default branch itself, a branch that was pushed and deleted here, nor what was pushed from another
# clone.
_copies_say_launchers() {
  local record name detail n=0
  for record in "${_copies_found[@]}"; do
    [[ "$record" == *$'\tLAUNCHER\t'* ]] || continue
    LC_ALL=C IFS=$'\t' read -r name _ _ detail <<< "$record"
    if [[ -z "$detail" ]]; then printf 'NOTE: %s has more than 20 branches, and not all were looked at for changes in .ai-containers\n' "$(_ac_term "$name")" >&2
    elif (( ++n <= 3 )); then
      printf 'NOTE: %s in %s changes .ai-containers (%s), which runs on your computer as soon as you check it out, or merge and pull it: look at it first\n' \
        "$(copies_shown "${detail%%: *}")" "$(_ac_term "$name")" "$(_ac_term "${detail#*: }")" >&2
    fi
  done
  (( n <= 3 )) || printf 'NOTE: and %s it: look at these as well\n' "$(_copies_count "$(( n - 3 ))" 'more branch changes' 'more branches change')" >&2
}
copies_after_session() {
  local mend
  # Right after the session is when you may open the set in an editor.
  copies_altered --once "$1" || true
  _copies_found=()                 # what a look at another set found, before the launch
  copies_remember "$1" || true
  # Once more, for the repositories that this look has found in the copies.
  copies_altered --once "$1" || true
  mend="$(_copies_say_mend "$1" 2>&1)"
  # What it has just found; empty where the set is free.
  _copies_sum || true
  if [[ -n "$_copies_certain" ]]; then _copies_say "set $1 holds unfinished work ($_copies_line). To go on there: $(copies_again "$1")"
  elif [[ -n "$_copies_line" ]]; then _copies_say "set $1 could not be checked ($_copies_line). To go on there: $(copies_again "$1")"; fi
  _copies_not_named "$1"
  [[ -z "$mend" ]] || printf '%s\n' "$mend" >&2
  _copies_say_launchers
}
copies_drop() {
  local n="${1:?}" recs="${COPIES_PROJECT:?}/.sets/$1" rec name rc=0
  copies_sets
  if ! copies_is_number "$n" || [[ " ${COPIES_SETS[*]} " != *" $n "* ]]; then
    _copies_error "there is no set $(_ac_term "$n")"
    return 2
  fi
  _copies_take "$n" || rc=$?
  (( rc != 1 )) || _copies_name_it "$n"
  (( rc != 1 )) || _copies_error "set $n is $(copies_is "$(_ac_term "$_copies_who")"), and stays"
  (( rc == 0 )) || return "$rc"
  _copies_volumes_drop "$n" "${2:-}" || { _copies_let_go "$n"; return 2; }
  # First each copy becomes a half one: where this is stopped, none looks finished, and
  # the next launch removes what is left. On a full disk that cannot be recorded, but the record
  # that it was finished can go: then what is left counts as something that nobody knows, and
  # no launch gets the set.
  for rec in "$recs"/original.*; do
    name="${rec##*/original.}"
    [[ -e "$rec" || -L "$rec" ]] && _copies_named "$name" || continue
    _copies_put "$recs/making.$name" "$_copies_me" replace || ! copies_room || { _copies_unrecorded; _copies_let_go "$n"; return 2; }
    rm -f -- "${rec:?}"
  done
  if ! _copies_away "$COPIES_PROJECT/$n" "$recs/container" "$recs/as-made" "$recs/launcher"; then
    _copies_error "set $n cannot be removed whole; what is left: $(_ac_term "$_copies_text")"
    _copies_let_go "$n"
    return 2
  fi
  # making.<name> after the rest: what this leaves when it is stopped would else look like a copy whose record is lost.
  for rec in "$recs"/*; do [[ "$rec" == "$recs/launch" || "$rec" == "$recs"/making.* ]] || rm -rf -- "${rec:?}"; done
  rm -f -- "${recs:?}"/making.*
  rm -f -- "${recs:?}/launch"
  rmdir "${recs:?}" 2>/dev/null || true
}
