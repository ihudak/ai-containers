#!/usr/bin/env bash
# copies-lib.sh — sets of copies: which there are, who has one, and which one a
# launch gets.
#
# SOURCED, never run, by what starts a container and by what lists or removes sets.
# With SANDBOX_COPIES each container works in copies of its own of the user's
# repositories. A SET holds one copy of each repository that its launches asked for;
# sets belong to a project and are numbered from 1; one running container has one.
# copy-make.sh makes a copy, copy-judge.sh says what is unfinished in one.
#
# What must hold: no unfinished work is lost or handed to another container, two
# launches never have one set, and no kept answer counts once anything changed. So
# whatever cannot be told counts as unfinished, or as in use, and a message says why.
# The host's git never runs in a copy.
#
# ── WHERE THINGS ARE ─────────────────────────────────────────────────────────
#   <copies dir>/<project>/<n>/<repository>    a copy; a container sees this alone
#   <copies dir>/<project>/.sets/              what is recorded, which none sees:
#     project                  the launcher directory whose folder this is
#     <n>/launch               the process of the launch that has the set (_seed_proc)
#     <n>/making.<repository>  the process that makes this copy, or removes it. Where
#                              it is gone and there is no original.<repository>, what
#                              is there is half a copy, and goes
#     <n>/original.<repository>  the repository it was made from; there only once the
#                              copy is finished
#     <n>/path.<repository>    where the set's container has it
#     <n>/made.<repository>    the moment in which the copy was finished, as its disk has it
#     <n>/described            what copies_describe said of the set, for copies_unchanged
#     <n>/judged               what was found in the set; its date is the moment
#                              before it was asked. Gone once a launch gets the set
# <repository> is the original's own name, or where that is taken in the set or cannot
# be used, the name workcopy_tag() gives. All folders have mode 700: a copy holds what
# the original's permissions may keep from others.
#
# A container of a set carries the label
# ai-containers.copyset=<name of the project's folder>/<n>, beside ai-containers.owner. One
# that judges carries ai-containers.judge=<that name>/<the line of the launch that looks>.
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
#       --make it is made. 2 where it cannot be: also where the copies would lie in the
#       project or in one of the originals, so name those that the launch is to copy.
#   copies_names <launcher directory>
#       Prints the two names that copies_project looks for, one a line: the plain one, then
#       the one with the tag. Give the directory's path without links; it need not be there.
#   copies_sets
#       Prints the numbers of the project's sets, ascending, one per line.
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
#       "somebody unknown, …" with the reason. 1 where nobody has it.
#   copies_holders
#       Asks docker once and prints "<n>\t<who has it>" for each set that somebody has; for
#       set 0 as well, which there is none of, where docker does not answer.
#   copies_repos <n>
#       Prints "<repository>\0<original>\0" for each finished copy.
#   copies_ensure <n> <original> <path in the container>
#       Makes the copy where it is missing, in a set that this launch holds, and sets
#       COPIES_PATH, its folder on the host. 3 where there is nothing to copy, with the
#       word of copy-make.sh in COPIES_WHY. 1 where it could not be made, which it says;
#       above 128 where a signal stopped it.
#   copies_judge <n> [--first] [--ignored]
#       Prints what copy-judge.sh says of each copy, "<repository>\t" before each record, and a
#       record `WORK . unread <why>` for each that could not be looked at and for anything in
#       the set's folder that no launch made. 0 where all of it was read. --first ends at the
#       first WORK; --ignored lists what git ignores and is new or changed since the copy was
#       made, which can be very much: single files, and for a folder that is ignored as a whole
#       the number of such files and folders in it. The container gets REPO_HELPER_MEMORY, or
#       4g.
#   copies_judge <n> --kept
#       The same records from the kept answer, without docker, and nothing else. 1 and no
#       output where there is none, where it is not of every copy to its end, or where
#       anything changed since.
#   copies_remember <n>
#       Judges the set and keeps the answer. 1 where there is none to keep, which it does
#       not say.
#   copies_work <n>
#       0 where the set is free. 1 where not, and prints one short line of what is
#       unfinished. By the kept answer where nothing changed since, and keeps a new one.
#       It does not ask who has the set.
#   copies_inspect <n> [--kept | --outside]
#       Looks at the set and sets, in your shell, what a listing of it needs: COPIES_NAMES, its
#       repositories, the project's own last; and by "/<repository>" COPIES_FROM, the original;
#       COPIES_ON, the branch it stands on, "-" for none, unset where that is not known;
#       COPIES_READ, set where all of it was read; COPIES_LEFT, what is unfinished, a line for
#       each thing, what was not checked among it; COPIES_COMMANDS, the commands that let go of
#       its branches in linked worktrees, a line each; COPIES_MEND, what to do about a log of
#       HEAD that was not read, for else the set is never free, as lines to print. COPIES_LEFT,
#       COPIES_COMMANDS and COPIES_MEND are safe for a terminal, the others are not.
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
#       It takes a look only on a disk that keeps no change times.
#   copies_pick <"" | new | number>
#       Takes a set and holds it: the lowest that is free, or else a new one; always a
#       new one; that one as it stands. Sets COPIES_SET, and COPIES_NEW where there is
#       no copy in it yet. Says what it passed over. 1 where there is none to be had.
#   copies_drop <n>
#       Removes the set with all that is in it, and asks nothing. 1 where somebody else
#       has it, 2 where it is not there or cannot be removed; both are said. Who asks the
#       user first holds the set before judging it, so that nothing comes in between.

# shellcheck disable=SC2034  # COPIES_*: set for the scripts that source this file
if [[ -n "${_COPIES_LIB_SOURCED:-}" ]]; then
  return 0 2>/dev/null || exit 0
fi
_COPIES_LIB_SOURCED=1

_copies_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/sandbox-common.sh
source "$_copies_here/sandbox-common.sh"

COPIES_PROJECT="" COPIES_SET="" COPIES_NEW="" COPIES_PATH="" COPIES_WHY=""
COPIES_NAMES=()
declare -A COPIES_FROM=() COPIES_ON=() COPIES_READ=() COPIES_LEFT=() COPIES_COMMANDS=() COPIES_MEND=() COPIES_HALF=()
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
      _copies_error "$(_ac_term "$1") is a copy itself, and is not copied. Launch from the repository it was made from, or without copies: ./runme.sh --no-copies"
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
    _copies_error "the folder for the copies is a link, which can lead elsewhere the next time: $(_ac_term "$dir"). Name what it leads to: SANDBOX_COPIES_DIR=$(_ac_term "$real")"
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
  rm -rf -- "${1:?}"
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
    ( set -o noclobber; printf '%s\n' "$2" > "$new" ) || exit 1
    if [[ -n "${3:-}" ]]; then mv -f -- "$new" "$1"; else ln -- "$new" "$1"; fi
  )" || rc=1
  rm -f -- "${new:?}"
  return "$rc"
}
# _copies_unrecorded: says why the last _copies_put failed.
_copies_unrecorded() { _copies_error "nothing can be recorded in $(_ac_term "$COPIES_PROJECT/.sets"): $(_ac_term "${_copies_text##*: }")"; }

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
  [[ "$now" == "$1" ]] || { [[ -z "$now" ]] && kill -0 "${1%% *}" 2>/dev/null; }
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

# _copies_run <seconds> <command>…: what it says on both streams, by lines, into
# _copies_out. Its status, or 124 where it was ended after that time.
#   bash loses the status of a process substitution that ends before it is on bash's list,
# which happens about once in a thousand short ones: `wait` then fails, and a docker that did
# well counts as one that does not answer. So nobody waits for it here. A shell stands
# between: it says first which process it is, runs the command as an ordinary job, and says
# last how that ended. Told to end, it ends its own job first.
_copies_out=()
_copies_run() {
  local end=$(( SECONDS + $1 )) fd process born="" line rc
  shift
  _copies_out=()
  exec {fd}< <(
    trap - EXIT
    exec 2>/dev/null
    trap 'for rc in $(jobs -pr); do kill -KILL "$rc"; done; exit' TERM
    rc="$BASHPID"; printf '%s\n' "$(_seed_proc "$rc")"
    rc=0
    "$@" 2>&1 </dev/null &
    wait "$!" || rc=$?
    printf '\nstatus %s %s\n' "$BASHPID" "$rc"
  )
  process=$!
  IFS= read -r -t "$(( end - SECONDS ))" -u "$fd" born || true
  while :; do
    rc=0 line=""
    (( SECONDS < end )) || { rc=142; break; }
    IFS= read -r -t "$(( end - SECONDS ))" -u "$fd" line || rc=$?
    [[ -z "$line" ]] || _copies_out+=("$line")
    (( rc == 0 )) || break
  done
  exec {fd}<&-
  if (( rc > 128 )); then
    # Only while it is still that process: were it gone, its number could be anybody's by now.
    [[ -z "$born" || "$(_seed_proc "$process")" != "$born" ]] || kill -TERM "$process" 2>/dev/null || true
    return 124
  fi
  # Without its last line somebody ended the shell between, and nobody knows of the command.
  rc=1
  if (( ${#_copies_out[@]} > 0 )) && [[ "${_copies_out[-1]}" == "status $process "* ]]; then
    rc="${_copies_out[-1]##* }"
    unset '_copies_out[-1]'
  fi
  return "$rc"
}

# ── Who has a set ────────────────────────────────────────────────────────────

# _copies_ask: asks docker which sets running containers have. Fills _copies_with, number
# → container. 1 where docker does not say, and why is in _copies_silent. A container
# that another home on this docker started has other copies; one that does not say whose
# it is counts.
declare -A _copies_with=()
_copies_silent=""
_copies_ask() {
  local line label owner name mine rc=0
  _copies_with=() _copies_silent=""
  command -v docker >/dev/null 2>&1 || { _copies_silent="there is no docker here"; return 1; }
  _copies_run 20 docker ps --filter label=ai-containers.copyset \
    --format '{{.Label "ai-containers.copyset"}}|{{.Label "ai-containers.owner"}}|{{.Names}}' || rc=$?
  if (( rc != 0 )); then
    _copies_silent="${_copies_out[0]:-docker ps failed}"
    (( rc != 124 )) || _copies_silent="docker ps did not come to an end"
    return 1
  fi
  mine="$(ai_containers_owner_known)" || mine=""
  for line in "${_copies_out[@]}"; do
    IFS='|' read -r label owner name <<< "$line"
    [[ "${label%/*}" == "${COPIES_PROJECT##*/}" ]] && _copies_is_number "${label##*/}" || continue
    [[ -z "$owner" || -z "$mine" || "$owner" == "$mine" ]] || continue
    _copies_with[${label##*/}]="${name:-a container}"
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
    return 0
  done
  return 1
}
copies_holder() {
  # The records first: a launch can end, but no container of a set starts without one.
  if ! _copies_busy "$1" && [[ -n "$_copies_own" ]]; then _copies_who="a launch"; fi
  _copies_ask || _copies_who="${_copies_who:-somebody unknown, since docker does not answer}"
  _copies_who="${_copies_with[$1]:-$_copies_who}"
  [[ -n "$_copies_who" ]] || return 1
  _ac_term "$_copies_who"; printf '\n'
}
copies_holders() {
  local n silent=""
  local -a sets=() who=()
  mapfile -t sets < <(copies_sets)
  # The records first, as above.
  for n in "${sets[@]}"; do
    if ! _copies_busy "$n" && [[ -n "$_copies_own" ]]; then _copies_who="a launch"; fi
    who[n]="$_copies_who"
  done
  _copies_ask || silent="somebody unknown, since docker does not answer"
  for n in 0 "${sets[@]}"; do
    _copies_who="${_copies_with[$n]:-${who[n]:-$silent}}"
    [[ -z "$_copies_who" ]] || printf '%s\t%s\n' "$n" "$(_ac_term "$_copies_who")"
  done
}

# _copies_name_it <n>, after _copies_take: puts the container's name into _copies_who where
# there is one. A record is looked at first and says "a launch" alone.
_copies_name_it() { _copies_who="$(copies_holder "$1" || printf '%s' "$_copies_who")"; }
# _copies_sweep: removes the containers of looks that were interrupted. `docker run --rm`
# removes one that has run; where its client was ended between making and starting it, it
# stays for ever. Only one of this home and project, whose launch is gone, so that nobody
# waits for it; and never with -f, so that docker refuses one that runs. Once in a launch.
_copies_swept=""
_copies_sweep() {
  local line id owner label mine
  local -a left=()
  [[ -z "$_copies_swept" ]] || return 0
  _copies_swept=1
  mine="$(ai_containers_owner_known)" || return 0
  _copies_run 10 docker ps --all --filter label=ai-containers.judge --filter status=created --filter status=exited \
    --format '{{.ID}}|{{.Label "ai-containers.owner"}}|{{.Label "ai-containers.judge"}}' || return 0
  for line in "${_copies_out[@]}"; do
    IFS='|' read -r id owner label <<< "$line"
    [[ "$owner" == "$mine" && "${label%%/*}" == "${COPIES_PROJECT##*/}" ]] && _copies_is_line "${label#*/}" \
      && ! _copies_alive "${label#*/}" || continue
    left+=("$id")
  done
  (( ${#left[@]} == 0 )) || _copies_run 10 docker rm "${left[@]}" || true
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
  rmdir "${COPIES_PROJECT:?}/${1:?}" "${dir:?}" 2>/dev/null || true
}
copies_release() {
  local n
  [[ -n "$COPIES_PROJECT" ]] && _copies_self || return 0
  if [[ -n "${1:-}" ]]; then
    ! _copies_is_number "$1" || _copies_let_go "$1" || true
    return 0
  fi
  rm -rf -- "${COPIES_PROJECT:?}/.sets/.asked.${$:?}."*.lists    # of a look that was ended
  while IFS= read -r n; do _copies_let_go "$n"; done < <(copies_sets)
}

# _copies_tidy <n>, of a set that this launch holds: removes what is left of a copy that
# was never finished, and nothing else. In doubt it stays, and the set is not free.
_copies_tidy() {
  local rec name half recs="${COPIES_PROJECT:?}/.sets/${1:?}"
  for rec in "$recs"/making.*; do
    name="${rec##*/making.}"
    _copies_named "$name" && _copies_read "$rec" || continue
    _copies_is_line "$_copies_text" && [[ "$_copies_text" != "$_copies_me" ]] && ! _copies_alive "$_copies_text" || continue
    if [[ ! -e "$recs/original.$name" && ! -L "$recs/original.$name" ]]; then
      half="$COPIES_PROJECT/$1/$name"
      if [[ -e "$half" || -L "$half" ]]; then
        if ! _copies_rm "$half" 2>/dev/null; then
          _copies_say "half a copy, left by a launch that was stopped, cannot be removed; remove it by hand: $(_ac_term "$half")"
          continue
        fi
        _copies_say "set $1: half a copy of $(_ac_term "$name"), left by a launch that was stopped, is removed"
      fi
      rm -f -- "${recs:?}/path.$name" "${recs:?}/made.$name"
    fi
    rm -f -- "${rec:?}"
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
    ! _copies_is_mine "$dir/$name" "$launcher" || { COPIES_PROJECT="$dir/$name"; return 0; }
  done
  [[ -n "$make" ]] || return 1

  # shellcheck disable=SC2174  # what lies above the folder is not for this to close
  if [[ -d "$dir" ]] || why="$(mkdir -p -m 700 -- "$dir" 2>&1)"; then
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
      ! _copies_is_mine "$dir/$name" "$launcher" || return 0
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

_copies_is_number() { [[ "$1" == [123456789]* && "$1" != *[!0123456789]* && ${#1} -le 6 ]]; }
copies_sets() {
  local entry
  [[ -n "$COPIES_PROJECT" ]] || return 0
  for entry in "$COPIES_PROJECT"/[1-9]* "$COPIES_PROJECT"/.sets/[1-9]*; do
    [[ -e "$entry" || -L "$entry" ]] && _copies_is_number "${entry##*/}" || continue
    printf '%s\n' "${entry##*/}"
  done | sort -n -u
}
# _copies_named <name>: whether a copy can be called so. @ and * would name all elements
# of an array.
_copies_named() { [[ -n "$1" && "$1" != . && "$1" != .. && "$1" != [@*] && "$1" != *[[:cntrl:]]* ]]; }

# _copies_list <n>: the finished copies, into _copies_names and _copies_originals. One
# whose folder somebody removed is none, nor is a link in its place.
_copies_names=() _copies_originals=()
_copies_list() {
  local rec name
  _copies_names=() _copies_originals=()
  [[ ! -L "$COPIES_PROJECT/$1" ]] || return 0
  for rec in "$COPIES_PROJECT/.sets/$1"/original.*; do
    name="${rec##*/original.}"
    _copies_named "$name" && _copies_read "$rec" || continue
    [[ -d "$COPIES_PROJECT/$1/$name" && ! -L "$COPIES_PROJECT/$1/$name" ]] || continue
    _copies_names+=("$name") _copies_originals+=("$_copies_text")
  done
}
copies_repos() {
  local i
  _copies_list "$1"
  for i in "${!_copies_names[@]}"; do printf '%s\0%s\0' "${_copies_names[i]}" "${_copies_originals[i]}"; done
}
# _copies_blank <n>: whether nothing was ever made in the set, or nothing is left.
_copies_blank() {
  local dir="$COPIES_PROJECT/$1" recs="$COPIES_PROJECT/.sets/$1" entry
  [[ ! -L "$dir" && ( ! -e "$dir" || ( -d "$dir" && -r "$dir" && -x "$dir" ) ) ]] || return 1
  for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?* "$recs"/making.*; do
    [[ ! -e "$entry" && ! -L "$entry" || "$entry" == "$dir/.DS_Store" ]] || return 1
  done
}

# ── What is unfinished in a set ──────────────────────────────────────────────

# _copies_found: records as copies_judge prints them; those of ignored files in _copies_files.
_copies_found=() _copies_files=() _copies_singles=()
declare -A _copies_singles_of=()
_copies_unread() { _copies_found+=("${1//[$'\n\t']/?}"$'\tWORK\t.\tunread\t'"${2//[$'\n\t']/?}"); }   # <repository> <why>

# _copies_strange <n>, after _copies_list: a record for each thing in the set's folder that
# is no finished copy, since nobody can say what is in it. Not for what is left of a copy
# that was being made: no container ever had it.
_copies_strange() {
  local dir="$COPIES_PROJECT/$1" recs="$COPIES_PROJECT/.sets/$1" entry name known
  if [[ -L "$dir" || ( -e "$dir" && ! ( -d "$dir" && -r "$dir" && -x "$dir" ) ) ]]; then
    _copies_unread "$1" "the set's folder is a link, or no folder, or may not be read"
    return
  fi
  for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    name="${entry##*/}"
    [[ "$name" != .DS_Store ]] || continue
    for known in "${_copies_names[@]}"; do [[ "$known" != "$name" ]] || continue 2; done
    if [[ ! -e "$recs/original.$name" && ! -L "$recs/original.$name" ]] && _copies_read "$recs/making.$name" \
      && _copies_is_line "$_copies_text" && ! _copies_alive "$_copies_text"; then continue; fi
    _copies_unread "$name" "it is no copy that a launch has finished, or its record is lost"
  done
}

# _copies_image: whether the image to judge in is there; asked, and built, once.
_copies_image_state="" _copies_image_opt=""
_copies_image() {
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
  file="$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CONFIG; git -C / config --type=path --get core.excludesFile 2>/dev/null)" \
    || file="${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore"
  _copies_ignored_by=""
  [[ "$file" == /* && -f "$file" && -r "$file" ]] || return 0
  # Not by resolve_path(), which leaves links in where the system has no `readlink -f`.
  while [[ -L "$file" ]]; do to="$(readlink "$file")"; [[ "$to" == /* ]] || to="${file%/*}/$to"; file="$to"; done
  _copies_physical "${file%/*}/" folder || return 0
  _copies_ignored_by="${folder%/}/${file##*/}"
}
# _copies_moment: this one, in seconds with their fraction, as the copies' disk has it: what
# changes from now on has a later change time. 1 where the system does not say.
_copies_moment() {
  local file="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM" now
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

# _copies_walk <folder> <list> ["" | all | <file>]: for _copies_run, has find write what
# copy-judge.sh has to know of a copy's folders, into <list>.found and, with a third argument,
# <list>.later: everything, or what has a later change time than that file's date. The head of
# copy-judge.sh says what is in them, and why the host does it. find opens no file and follows
# no link. It goes through once, since that can take twenty seconds on a busy Mac; the few names
# for the first list are written by a shell, so that two do not write to one file.
_copies_walk() {
  local -a wanted=(\( -type p -o -type b -o -type c -o -iname .git -o -iname HEAD \)) later=(-type s -o -print0)
  # In the copy, find and its shell are not to be looked for in the folder one is in.
  PATH="$(set -f; IFS=:; kept=""; for entry in $PATH; do [[ "$entry" != /* ]] || kept+=":$entry"; done; printf '%s' "${kept#:}")"
  cd -- "$1" && : > "$2.found" || exit 1
  export LC_ALL=C
  [[ -n "${3:-}" ]] || exec find . "${wanted[@]}" -print0 > "$2.found"
  [[ "$3" == all ]] || later=(! -cnewer "$3" -o "${later[@]}")
  # shellcheck disable=SC2016  # the shell that find starts expands it
  exec find . \( "${later[@]}" \) "${wanted[@]}" -exec sh -c 'printf "%s\0" "$@" >> "$0"' "$2.found" {} + > "$2.later"
}
# _copies_lists <folder> <list> <moment, or ""> <seconds> <place>: the lists of a copy, each with its
# end, which says for which moment and folder it is, by the copy's place in the container.
# With 1 for the moment everything is later. A walk that did not see everything is one that
# copy-judge.sh says of what it was; so is a list that cannot be written, which has no end.
_copies_lists() {
  local rc=0 than="${3:+$2.date}"
  [[ "$3" != 1 ]] || than=all
  _copies_run "$4" _copies_walk "$1" "$2" "$than" || rc=$?
  {
    case "$rc" in
      0) [[ -z "$3" ]] || printf 'END %s %s\0' "$3" "$5" >> "$2.later"
         printf 'END %s\0' "$5" >> "$2.found" ;;
      124) printf 'FAILED it took more than %s s\0' "$_copies_limit" >> "$2.found" ;;
      *) printf 'FAILED %s\0' "${_copies_out[0]:-find failed and did not say why}" >> "$2.found" ;;
    esac
  } 2>/dev/null || true
}

# What runs in the container: $1 is --first or empty; $2 is set where the unchanged ones of the
# single files that git ignores are wanted as well; then a repository, its place, the moment to
# compare ignored files with, and its lists, for each. What the script says on stderr can hold
# any name an agent gave a file, so it gets no repository's name before it, and a ? for all that
# could make a sentence of it.
# shellcheck disable=SC2016  # the container's bash expands it
_copies_judge_prog='
first="$1" all="$2"; shift 2
while (( $# > 0 )); do
  bash /copy-judge.sh "$2" --walked "$4" ${first:+"$first"} ${3:+--ignored "$3"} ${all:+--singles} 2>"$TMPDIR/err" | NAME="$1" awk "{ print ENVIRON[\"NAME\"] \"\t\" \$0; fflush() }"
  rc="${PIPESTATUS[0]}"
  tr -c "A-Za-z0-9._/\n-" "?" < "$TMPDIR/err" | cut -b 1-160 | while IFS= read -r line; do printf "\t%s\n" "$line"; done
  [[ -z "$first" || "$rc" == 0 ]] || break
  [[ -z "$all" || "$rc" != 0 ]] || printf "%s\tSINGLES\n" "$1"
  shift 4
done'

# _copies_into <file> <command>…: for _copies_run, what the command says goes to the file. bash
# reads a pipe byte by byte, which takes a minute for the names of a large folder.
_copies_into() { exec "${@:2}" > "$1"; }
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
  rm -rf -- "${lists:?}"
  return "$rc"
}
_copies_look_by() {
  local lists="$1" until k=0; shift
  local n="$1" first="" ignored="" all="" now="" arg i rc=0 name place since box why ended line rest mem="${REPO_HELPER_MEMORY:-4g}"
  local file="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM" known
  local -a todo asked tools=() mounts later marks=() lines
  local -A places looked read worked doubted
  for arg in "${@:2}"; do
    case "$arg" in --first) first=--first ;; --ignored) ignored=1 ;; --all) all=1 ;; esac
  done
  _copies_found=() _copies_files=() _copies_singles=() _copies_singles_of=()
  _copies_list "$n"; _copies_strange "$n"
  (( ${#_copies_found[@]} == 0 )) || rc=1
  [[ -z "$first" || "$rc" == 0 ]] || return 1
  (( ${#_copies_names[@]} > 0 )) || return "$rc"
  _copies_ignore
  why=""
  if [[ ! "$mem" =~ ^[1-9][0-9]*[kKmMgG]?$ ]]; then why="REPO_HELPER_MEMORY is not a size such as 4g: $mem"
  elif ! _copies_image; then why="the image $seed_image is not there"
  elif ! mkdir -m 700 -- "$lists" 2>/dev/null; then why="nothing can be written to $COPIES_PROJECT/.sets"
  elif ! docker_bind tools "$_copies_here/copy-judge.sh" /copy-judge.sh ro "copy-judge.sh" || ! docker_bind tools "$lists" /walked ro "The folder for the copies" \
    || { [[ -n "$_copies_ignored_by" ]] && ! docker_bind tools "$_copies_ignored_by" /git-ignore ro "Your git ignore file"; }; then
    why="docker cannot be given what judges it"
  fi
  if [[ -n "$why" ]]; then
    for name in "${_copies_names[@]}"; do _copies_unread "$name" "$why"; done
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
        _copies_unread "$name" "its place in the container is not on record"; rc=1; continue
      fi
      place="$_copies_text"
      [[ -z "${places[$place]:-}" ]] || { later+=("$i"); continue; }
      places[$place]=1
      docker_bind mounts "$COPIES_PROJECT/$n/$name" "$place" ro "The copy" || { _copies_unread "$name" "docker cannot be given its name"; rc=1; continue; }
      if [[ -n "$ignored" ]]; then
        # 1 is so long ago that everything is listed: where there is no moment on record, as in
        # a set of an older version, or one that is still to come, since the clock was set back.
        since=1
        if [[ -n "$now" ]] && _copies_read "$COPIES_PROJECT/.sets/$n/made.$name" && _copies_is_moment "$_copies_text" \
          && ! _copies_later "$_copies_text" "$now" && _copies_dated "$lists/$k.date" "$_copies_text"; then since="$_copies_text"; fi
      fi
      _copies_lists "$COPIES_PROJECT/$n/$name" "$lists/$k" "$since" "$(( until > SECONDS ? until - SECONDS : 0 ))" "$place"
      asked+=("$name" "$place" "$since" "/walked/$k") looked[$name]=1 k=$(( k + 1 ))
    done
    todo=("${later[@]}")
    [[ -z "$first" || "$rc" == 0 ]] || return 1
    (( ${#asked[@]} > 0 )) || continue

    # Bounded as git_helper_run() bounds its container, since git runs on what an agent wrote;
    # what lands in /tmp counts as memory too. The time limit inside is for where this launch
    # does not live to see the end.
    box="ai-containers-judge-$$-$RANDOM" why="" ended=""
    _copies_run "$_copies_limit" _copies_into "$file" docker run --rm --pull=never --name "$box" --network none --read-only --tmpfs /tmp \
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
    for line in "${lines[@]}" "${_copies_out[@]}"; do
      if [[ -n "$known" && "$line" == "$known"$'\tSINGLE\t'* ]]; then _copies_singles+=("$line"); continue; fi
      if [[ -n "$known" && "$line" == "$known"$'\tIGNORED\t'* ]]; then _copies_files+=("$line"); continue; fi
      name="${line%%$'\t'*}" rest="${line#*$'\t'}"
      if _copies_named "$name" && [[ -n "${looked[$name]:-}" && "$rest" =~ ^((DONE|SINGLES)$|(HEAD|WORK|IGNORED|SINGLE)$'\t') ]]; then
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
      _copies_run 10 docker rm -f "$box" || true
    fi
    for (( i = 0; i < ${#asked[@]}; i += 4 )); do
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

# _copies_sum: reads _copies_found. 0 where it says that every copy of _copies_names is
# free: read to its end, on a branch, and no WORK. Else 1, with one line in _copies_line;
# _copies_certain is set where that holds something that was seen, and is no doubt.
_copies_line="" _copies_certain=""
_copies_sum() {
  local record name kind where what detail item text="" last="" said="" more=0 shown=0
  local -A read=() head=()
  _copies_line="" _copies_certain=""
  for record in "${_copies_found[@]}"; do
    IFS=$'\t' read -r name kind where what detail <<< "$record"
    item=""
    case "$kind/$what" in
      DONE/*) read[$name]=1 ;;
      HEAD/*)
        [[ "$where" == . ]] || continue
        head[$name]=1
        # Nothing would be lost, but the next container would start on an old commit.
        [[ "$what" != - ]] || item="stands on no branch" ;;
      WORK/unread) item="not checked: $(_copies_why "$detail")" ;;
      WORK/change) item="$detail files changed"; [[ "$detail" != 1 ]] || item="1 file changed" ;;
      WORK/untracked) item="$detail new files"; [[ "$detail" != 1 ]] || item="1 new file" ;;
      WORK/stash) item="$detail stashes"; [[ "$detail" != 1 ]] || item="1 stash" ;;
      WORK/operation) item="$detail half done"; [[ "$detail" != *.lock ]] || item="$detail left by a git that was stopped" ;;
      WORK/branch) item="$detail" ;;
      WORK/commits)
        item="${detail##*: } commits"; [[ "$item" != '1 commits' ]] || item="1 commit"
        [[ "$said" == "$name/$where/${detail%: *}" ]] || item+=" of ${detail%: *}"
        item+=" not pushed" ;;
      WORK/*) item="$what $detail" ;;
    esac
    said="$name/$where/$detail"
    [[ -n "$item" ]] || continue
    [[ "$kind/$what" == WORK/unread ]] || _copies_certain=1
    shown=$(( shown + 1 ))
    (( shown <= 3 )) || { more=$(( more + 1 )); continue; }
    (( ${#item} <= 160 )) || item="${item:0:160}..."
    [[ "$where" == . ]] || item+=" in $where"
    if [[ "$name" == "$last" ]]; then text+=", $item"; else text+="${text:+; }$name: $item"; fi
    last="$name"
  done
  for name in "${_copies_names[@]}"; do
    [[ -z "$text" && ( -z "${read[$name]:-}" || -z "${head[$name]:-}" ) ]] || continue
    text="$name: not checked"
  done
  (( more == 0 )) || text+="; and $more more"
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
_copies_settled() { _copies_sum || [[ -n "$_copies_certain" ]]; }
# _copies_kept <n>, after _copies_list: the kept answer, into _copies_found. 1 where there
# is none, or where anything changed since: in the set, in the user's ignore file, or in
# copy-judge.sh. 2 where that took too long to tell. find goes by the change time, which
# nobody can set back; a folder's changes with each name that is made or removed in it.
_copies_kept() {
  local file="$COPIES_PROJECT/.sets/$1/judged"
  local -a kept=()
  [[ -f "$file" && ! -L "$file" && -s "$file" ]] || return 1
  { mapfile -t kept < "$file"; } 2>/dev/null || return 1
  _copies_ignore
  [[ "${kept[0]:-}" == "IGNORE"$'\t'"$_copies_ignored_by" ]] || return 1
  _copies_found=("${kept[@]:1}")
  _copies_settled && ! _copies_on_windows || return 1
  _copies_as_then "$1" "$file"
}
# _copies_as_then <n> <file>, after _copies_ignore: whether nothing has changed since the date of
# that file: in the set, in the user's ignore file, or in copy-judge.sh. 2 where find did not
# come to its end in time.
_copies_as_then() {
  local rc=0 newer now="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM"
  # Where the clock was set back since, the file is dated later than what changed after it.
  { : > "$now"; } 2>/dev/null || return 1
  newer="$(find "$now" -cnewer "$2" 2>/dev/null)" || newer=""
  rm -f -- "${now:?}"
  [[ -n "$newer" ]] || return 1
  _copies_run "$_copies_limit" find -H "$COPIES_PROJECT/$1" "$_copies_here/copy-judge.sh" ${_copies_ignored_by:+"$_copies_ignored_by"} \
    -cnewer "$2" -print -quit || rc=$?
  (( rc != 124 )) || return 2
  (( rc == 0 && ${#_copies_out[@]} == 0 ))
}
# _copies_ask_anew <n> [--first] [--ignored]: judges the set, into _copies_found, and keeps
# the answer with the date of the moment before. 1 where there is none to keep.
_copies_ask_anew() {
  local file="$COPIES_PROJECT/.sets/$1/judged" rc=0
  local stamp="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM"
  _copies_stamp "$stamp" || rc=1
  _copies_look "$@" || true
  if (( rc == 0 && ${#_copies_names[@]} > 0 )) && _copies_settled; then
    { { printf 'IGNORE\t%s\n' "$_copies_ignored_by"; printf '%s\n' "${_copies_found[@]}"; } > "$stamp.new" \
      && touch -r "$stamp" "$stamp.new" && [[ ! -d "$file" ]] && mv -f -- "$stamp.new" "$file"; } 2>/dev/null || rc=1
  else rc=1; fi
  rm -f -- "${stamp:?}" "${stamp:?}.new"
  return "$rc"
}
copies_remember() {
  _copies_list "$1"
  (( ${#_copies_names[@]} > 0 )) || return 1
  _copies_ask_anew "$1"
}
# _copies_known <n>: what can be told of the set without docker. 0 free, 1 not, with
# _copies_line; 2 where it has to be judged.
_copies_known() {
  _copies_list "$1"
  _copies_found=() _copies_line="" _copies_certain=""
  _copies_strange "$1"
  if (( ${#_copies_found[@]} == 0 )); then
    (( ${#_copies_names[@]} > 0 )) || return 0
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
copies_work() {
  ! _copies_see "$1" || return 0
  printf '%s\n' "$_copies_line"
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
# _copies_linked <folder>: whether it is a linked worktree: its .git is a file that names one. A
# container can have put anything there, so it is read as copies_inspect reads HEAD.
_copies_linked() {
  local text=""
  [[ -f "$1/.git" && ! -L "$1/.git" ]] && _ac_read_bounded text head -c 4096 -- "$1/.git" && [[ "$text" == 'gitdir: '*/worktrees/* ]]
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
# _copies_mend <n> <record>: for a log of HEAD that copy-judge.sh did not read, by its words,
# what the user can do, safe for a terminal; for any other record nothing. The commands are for
# the set's own container, since the host's git opens no copy. A linked worktree whose folder is
# gone has its log all the same, and the record its old place: git calls its HEAD
# worktrees/<name>/HEAD in the repository. Where the place in the record is not there, as one
# with a ? for a letter that a line cannot have, no command would do.
_copies_mend() {
  local name kind where what detail git=git head=HEAD log look
  IFS=$'\t' read -r name kind where what detail <<< "$2"
  [[ "$kind/$what" == WORK/unread && "$detail" == *logs/HEAD* ]] || return 0
  log="${detail%/logs/HEAD*}"
  if [[ "$log" =~ (^|/)worktrees/[^/]+$ ]] && [[ "$where" == . || ! -e "$COPIES_PROJECT/$1/$name/$where/.git" ]]; then
    head="$(_copies_word "worktrees/${log##*/worktrees/}/HEAD")" where="${log%/worktrees/*}"
    # The checkout, or a bare repository, whose own name can end so.
    if [[ "$where" == .git ]]; then where=.; else where="${where%/.git}"; fi
  fi
  [[ "$where" == . || -e "$COPIES_PROJECT/$1/$name/$where" ]] || return 0
  [[ "$where" == . ]] || git+=" -C $(_copies_word "$where")"
  look="$git reflog"; [[ "$head" == HEAD ]] || look+=" show $head"
  name="$(_ac_term "$name")"
  if [[ "$detail" =~ logs/HEAD,\ line\ [0-9]+,\ is\ none\ of\ git\'s$ ]]; then
    printf 'To mend it: ./runme.sh --copy %s, and in the folder of %s:\n  %s reflog expire --expire=never --expire-unreachable=never %s\n' "$1" "$name" "$git" "$head"
    printf 'It drops the damaged lines and nothing else.\n'
  elif [[ "$detail" =~ logs/HEAD(\ has\ more\ than\ [0-9]+\ lines|\ is\ larger\ than\ [0-9]+\ MB,\ and\ not\ read|,\ line\ [0-9]+,\ is\ longer\ than\ 64\ KB)$ ]]; then
    printf 'To shorten it: ./runme.sh --copy %s, and in the folder of %s look through it for commits that you still need:\n  %s\nthen:\n' "$1" "$name" "$look"
    printf '  %s reflog expire --expire=30.days --expire-unreachable=30.days %s\n' "$git" "$head"
    printf 'What is older is then no longer looked for. Where that is not enough, take fewer days.\n'
  fi
}
# _copies_tell <n>: sets the variables of copies_inspect from _copies_found; its status, too. In
# the lists a / comes before each name, since @ and * alone would stand for all of a list.
_copies_tell() {
  local i root name own="" record kind where what detail place main text id rc=0
  local -A not_pushed=() stands=()
  COPIES_NAMES=() COPIES_FROM=() COPIES_ON=() COPIES_READ=() COPIES_LEFT=() COPIES_COMMANDS=() COPIES_MEND=() COPIES_HALF=()
  _copies_read "$COPIES_PROJECT/.sets/project" || true
  root="${_copies_text%/*}"
  _copies_list "$1"
  for i in "${!_copies_names[@]}"; do
    name="${_copies_names[i]}"
    COPIES_FROM[/$name]="${_copies_originals[i]}"
    if [[ -n "$root" && "${_copies_originals[i]}" -ef "$root" ]]; then own="$name"; else COPIES_NAMES+=("$name"); fi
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
    IFS=$'\t' read -r name kind where what detail <<< "$record"
    case "$kind/$what" in
      DONE/*) COPIES_READ[/$name]=1 ;;
      HEAD/*) stands[$name/$where]="$what"; [[ "$where" != . ]] || COPIES_ON[/$name]="$what" ;;
      WORK/commits) not_pushed[$name/$where/${detail%: *}]=1 ;;
    esac
  done
  for record in "${_copies_found[@]}"; do
    IFS=$'\t' read -r name kind where what detail <<< "$record"
    [[ "$kind" == WORK || "$kind/$where/$what" == HEAD/./- ]] || continue
    # Something in the set's folder that no launch made.
    [[ -n "${COPIES_FROM[/$name]+x}" ]] || { COPIES_NAMES+=("$name"); COPIES_FROM[/$name]=""; }
    place=""; [[ "$where" == . ]] || place=" in $where"
    main=""; [[ "$where" != . ]] || main="${COPIES_ON[/$name]:-}"
    case "$kind/$what" in
      HEAD/*) text="stands on no branch" ;;
      WORK/unread) text="not checked: $(_copies_why "$detail")"; COPIES_MEND[/$name]+="$(_copies_mend "$1" "$record" && printf .)"; COPIES_MEND[/$name]="${COPIES_MEND[/$name]%.}" ;;
      WORK/change) text="$(_copies_count "$detail" "file changed" "files changed")" ;;
      WORK/untracked) text="$(_copies_count "$detail" "new file" "new files")" ;;
      WORK/stash) text="$(_copies_count "$detail" stash stashes)" ;;
      WORK/operation) text="$detail half done"; [[ "$detail" != *.lock ]] || text="$detail left by a git that was stopped" ;;
      WORK/commits)
        text="$(_copies_count "${detail##*: }" commit commits)"
        case "${detail%: *}" in
          "$main") ;;
          '(detached)') text+=" on no branch" ;;
          '(left behind)'*)
            text+=" on no branch, left behind by a checkout" id="${detail%: *}" id="${id#'(left behind)'}"
            text+="${id:+ (${id# })}," ;;
          *) text+=" of ${detail%: *}" ;;
        esac
        text+=" not pushed" ;;
      WORK/branch)
        # git cannot remove a linked worktree in a later container; a repository inside the
        # copy anybody can.
        [[ -z "$place" || "${stands[$name/$where]:-}" != "$detail" ]] || ! _copies_linked "$COPIES_PROJECT/$1/$name/$where" \
          || COPIES_COMMANDS[/$name]+="git -C $(_copies_word "$where") checkout --detach origin/HEAD"$'\n'"git -C $(_copies_word "$where") branch -D $(_copies_word "$detail")"$'\n'
        # Its commits that are not pushed say its name already.
        [[ -z "${not_pushed[$name/$where/$detail]:-}" ]] || continue
        text="branch $detail"
        [[ "$detail" != "$main" ]] || { text="branch remains"; [[ -z "${COPIES_READ[/$name]:-}" ]] || text="all pushed, $text"; } ;;
      *) text="$what $detail" ;;
    esac
    COPIES_LEFT[/$name]+="$(_ac_term "$text$place")"$'\n'
    rc=1
  done
  for name in "${COPIES_NAMES[@]}"; do [[ -n "${COPIES_READ[/$name]:-}" && -n "${COPIES_ON[/$name]:-}" ]] || rc=2; done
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
    dir="$COPIES_PROJECT/$1/$name/.git"
    [[ -d "$dir" && ! -L "$dir" && -f "$dir/HEAD" && ! -L "$dir/HEAD" ]] \
      && _ac_read_bounded text head -c 4096 -- "$dir/HEAD" || continue
    if [[ "$text" == 'ref: refs/heads/'[!.]* ]]; then COPIES_ON[/$name]="${text#ref: refs/heads/}"
    elif [[ "$text" =~ ^[0-9a-f]{40,64}$ ]]; then COPIES_ON[/$name]=-; fi
  done
  return 2
}
# _copies_lines <text> <indent>: each line of it, that far in.
_copies_lines() { local line; while IFS= read -r line; do printf '%s%s\n' "$2" "$line"; done <<< "${1%$'\n'}"; }
# _copies_lack <repository>: the single files of _copies_singles that its original does not
# have, into _copies_lacking: they did not change, but nobody else has them. A name with a
# newline or a tab in it comes with a ? there, and is listed rather than passed over.
_copies_lacking=()
_copies_lack() {
  local from="${COPIES_FROM[/$1]}" record path
  _copies_lacking=()
  [[ -n "$from" ]] || return 0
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
    _copies_lack "$name"
    if [[ -n "${COPIES_READ[/$name]:-}" && -z "${_copies_singles_of[/$name]:-}" ]]; then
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
    [[ "${COPIES_ON[/$name]:--}" == - ]] || printf ', on %s' "$(_ac_term "${COPIES_ON[/$name]}")"
    printf ':\n'
    [[ -z "${COPIES_LEFT[/$name]:-}" ]] || _copies_lines "${COPIES_LEFT[/$name]}" '  '
    if [[ -n "${COPIES_COMMANDS[/$name]:-}" ]]; then
      printf '  push what is in there first; once the branch is merged or given up, in the folder of this repository after ./runme.sh --copy %s:\n' "$n"
      _copies_lines "${COPIES_COMMANDS[/$name]}" '    '
    fi
    # Of a folder that is ignored as a whole nobody says whether the original still has it.
    [[ -z "$gone" ]] || printf '  made from %s, which is not there: files that git ignores here may be the only ones left\n' "$(_ac_term "$from")"
    (( ${#files[@]} > 0 )) || continue
    printf '  ignored files that are new or changed since the copy was made, or not in the original:\n'
    for path in "${files[@]}"; do
      IFS=$'\t' read -r kind path many <<< "$path"
      case "$kind" in
        folder) printf '    %s: %s\n' "$(_ac_term "$path")" "$many" ;;
        # A name with a newline or a tab in it has a ? there.
        file) [[ -n "$gone" || -z "$from" || "$path" == *'?'* || -e "$from/$path" || -L "$from/$path" ]] || many=" (not in the original)"
              printf '    %s%s\n' "$(_ac_term "$path")" "$many" ;;
        *) printf '    %s\n' "$path" ;;
      esac
    done
  done
  return "$rc"
}
copies_describe() {
  local file="${COPIES_PROJECT:?}/.sets/${1:?}/described" rc=0 dated=dated
  local stamp="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM"
  rm -f -- "${file:?}"
  _copies_stamp "$stamp" || dated=undated
  _copies_describe "$1" > "$stamp.new" || rc=$?
  cat -- "$stamp.new"
  { printf '%s %s\n' "$rc" "$dated" >> "$stamp.new" && touch -r "$stamp" "$stamp.new" && mv -f -- "$stamp.new" "$file"; } 2>/dev/null || true
  rm -f -- "${stamp:?}" "${stamp:?}.new"
  return "$rc"
}
copies_unchanged() {
  local file="${COPIES_PROJECT:?}/.sets/${1:?}/described" then="" now rc=0
  local again="${COPIES_PROJECT:?}/.sets/.asked.$BASHPID.$RANDOM"
  if [[ -f "$file" && ! -L "$file" ]] && { then="$(< "$file")"; } 2>/dev/null; then
    _copies_ignore
    # The last line says whether the file has the date of the moment before the look.
    [[ "$then" != *' dated' ]] || ! _copies_as_then "$1" "$file" || return 0
    # On a disk where change times say nothing, as a Windows drive, or in a set with no copy
    # left, where a look costs nothing: told once more, it has to be the same.
    _copies_list "$1"
    if [[ "$then" == *' undated' ]] || (( ${#_copies_names[@]} == 0 )); then
      _copies_describe "$1" > "$again" || rc=$?
      printf '%s %s\n' "$rc" "${then##* }" >> "$again"
      now="$(< "$again")"
      rm -f -- "${again:?}"
      [[ "$now" != "$then" ]] || return 0
    fi
  fi
  _copies_error "set $1 has changed since it was listed, so nothing is removed. Look at it and run this again"
  return 1
}

# ── Which set a launch gets ──────────────────────────────────────────────────

_copies_say_work() {  # <n>, after _copies_known or _copies_see
  local record text
  if [[ -n "$_copies_certain" ]]; then _copies_say "set $1 holds unfinished work ($_copies_line) and is left alone. To go on there: ./runme.sh --copy $1"
  else _copies_say "set $1 could not be checked ($_copies_line), so it is left alone. To go on there: ./runme.sh --copy $1"; fi
  for record in "${_copies_found[@]}"; do
    text="$(_copies_mend "$1" "$record")"
    [[ -z "$text" ]] || _copies_say "${text//$'\n'/$'\n'        }"
  done
}
# _copies_got <n>: this launch has it. The answer that was kept goes: from here on somebody
# works in the set, and where this launch is killed nobody asks again when it ends.
_copies_got() {
  COPIES_SET="$1"
  rm -f -- "${COPIES_PROJECT:?}/.sets/${1:?}/judged" 2>/dev/null || true
  ! _copies_blank "$1" || COPIES_NEW=1
}
copies_pick() {
  local want="${1:-}" n rc known
  local -a sets=()
  COPIES_SET="" COPIES_NEW=""
  mapfile -t sets < <(copies_sets)
  if [[ -n "$want" && "$want" != new ]]; then
    if ! _copies_is_number "$want"; then
      _copies_error "--copy takes the number of a set, or new; it was given: $(_ac_term "$want")"
      return 1
    elif [[ " ${sets[*]} " != *" $want "* ]]; then
      if (( ${#sets[@]} == 0 )); then _copies_error "there is no set $want, nor any other yet. To make one: ./runme.sh --copy new"
      else _copies_error "there is no set $want. There are: ${sets[*]}. To make one: ./runme.sh --copy new"; fi
      return 1
    fi
    rc=0; _copies_take "$want" || rc=$?
    (( rc != 1 )) || _copies_name_it "$want"
    (( rc != 1 )) || _copies_error "set $want is in use by $(_ac_term "$_copies_who"). End that first, or take another set: ./runme.sh --copy new"
    (( rc == 0 )) || return 1
    _copies_got "$want"
    return 0
  fi

  if [[ -z "$want" && ${#sets[@]} -gt 0 ]]; then
    if ! _copies_ask; then
      _copies_say "docker does not say which containers run ($(_ac_term "$_copies_silent")), so every set counts as in use"
      sets=()
    fi
    for n in "${sets[@]}"; do
      if _copies_busy "$n" || [[ -n "${_copies_with[$n]:-}" ]]; then
        [[ -n "$COPIES_SET" ]] || _copies_say "set $n is in use by $(_ac_term "${_copies_with[$n]:-$_copies_who}")"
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
      if (( rc == 1 )); then _copies_say "set $n is in use by $(_ac_term "$_copies_who")"
      elif _copies_see "$n"; then _copies_got "$n"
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
    if _copies_blank "$n"; then _copies_got "$n"; return 0; fi
    _copies_let_go "$n"
  done
  return 1
}

# ── Making and removing ──────────────────────────────────────────────────────

# _copies_one_file <original> <copy>: sets _copies_text to two files of the default branch
# that the copy's disk takes for one, "x and X"; 1 where there are none. git finds a change
# there for ever, so a set with such a copy is never free. git is asked in the original.
_copies_one_file() {
  local head="" one other
  [[ "$2/.git/HEAD" -ef "$2/.git/head" ]] || return 1
  { IFS= read -r head < "$2/.git/HEAD"; } 2>/dev/null || return 1
  while IFS= read -r one && IFS= read -r other; do
    [[ "$2/$one" -ef "$2/$other" ]] || continue
    _copies_text="$one and $other"
    return 0
  done < <(
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_NAMESPACE
    export LC_ALL=C GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none
    git -C "$1" -c core.hooksPath=/dev/null -c core.fsmonitor=false ls-tree -r -z --name-only "refs/remotes/origin/${head#ref: refs/heads/}" 2>/dev/null \
      | tr '\n\0' '?\n' | awk '{ key = tolower($0); if (key in seen) { print seen[key]; print $0 } else seen[key] = $0 }')
  return 1
}
# _copies_free_name <n> <original> <variable>: a name for its copy; 1 where both are taken.
_copies_free_name() {
  local -n _cf_out="$3"
  local try
  for try in "${2##*/}" "$(LC_ALL=C workcopy_tag "$2")"; do
    _cf_out="$try"
    _copies_named "$try" || continue
    [[ -e "$COPIES_PROJECT/$1/$try" || -L "$COPIES_PROJECT/$1/$try" \
      || -e "$COPIES_PROJECT/.sets/$1/original.$try" || -e "$COPIES_PROJECT/.sets/$1/making.$try" ]] || return 0
  done
  return 1
}
_copies_how_to_go_on() { printf '       To go on without copies: ./runme.sh --no-copies, or SANDBOX_COPIES=off in sandbox.local.env\n' >&2; }

copies_ensure() {
  local n="${1:?}" place="$3" recs="${COPIES_PROJECT:?}/.sets/$1" original="" dir copy name="" said rc i
  local -a flags=()
  COPIES_PATH="" COPIES_WHY=""
  case "${SANDBOX_COPIES_IGNORED:-on}" in
    on) ;;
    off) flags=(--no-ignored) ;;
    *) _copies_error "SANDBOX_COPIES_IGNORED takes on or off; it is: $(_ac_term "$SANDBOX_COPIES_IGNORED")"; return 1 ;;
  esac
  if _copies_busy "$n" || [[ -z "$_copies_own" ]]; then
    _copies_error "set $n is not this launch's, so nothing is made in it"
    return 1
  fi
  if ! _copies_physical "$2" original; then
    _copies_error "the folder to be copied is not there, or may not be entered: $(_ac_term "$2")"
    _copies_how_to_go_on
    return 1
  fi
  dir="$(copies_dir)" && _copies_apart "$original" "$dir" || return 1

  # The copy that is there. Where somebody removed its folder, its records go too.
  for i in "$recs"/original.*; do
    _copies_read "$i" && [[ "$_copies_text" == "$original" || "$_copies_text" -ef "$original" ]] || continue
    name="${i##*/original.}" copy="$COPIES_PROJECT/$n/${i##*/original.}"
    _copies_named "$name" || continue
    if [[ -d "$copy" && ! -L "$copy" ]]; then
      if ! _copies_read "$recs/path.$name" || [[ "$_copies_text" != "$place" ]]; then
        _copies_put "$recs/path.$name" "$place" replace || { _copies_unrecorded; return 1; }
      fi
      COPIES_PATH="$copy"
      return 0
    elif [[ -e "$copy" || -L "$copy" ]]; then
      _copies_error "a link or a file is in the place of a copy: $(_ac_term "$copy"). Put the copy back, or take another set: ./runme.sh --copy new"
      return 1
    fi
    rm -f -- "${i:?}" "${recs:?}/path.$name" "${recs:?}/made.$name"
  done
  if ! _copies_free_name "$n" "$original" name; then
    _copies_error "something else is in the place of the copy of $(_ac_term "$original"): $(_ac_term "$COPIES_PROJECT/$n/$name"). Take another set: ./runme.sh --copy new"
    return 1
  fi
  copy="$COPIES_PROJECT/$n/$name"

  for i in 1 2; do
    # The record names the process that copies, not this one: where this one alone is
    # killed, that one goes on, and nobody may remove the folder under it.
    rc=0
    said="$(
      exec 2>&1
      [[ -d "$COPIES_PROJECT/$n" ]] || mkdir -m 700 -- "$COPIES_PROJECT/$n" || exit 1
      i="$BASHPID"; i="$(_seed_proc "$i")"
      [[ -n "$i" ]] || { _copies_error "the system does not say when the copying began (ps), so it cannot be recorded. Try again"; exit 1; }
      _copies_put "$recs/making.$name" "$i" || { _copies_unrecorded; exit 1; }
      exec "${BASH:-bash}" "$_copies_here/copy-make.sh" "$original" "$copy" "${flags[@]}"
    )" || rc=$?
    if (( rc != 0 )); then
      # Where copy-make.sh itself was killed, what it started ends a moment later. What
      # cannot be removed keeps its record, and the next launch tries again.
      (( rc <= 128 )) || sleep 0.5
      if [[ ! -e "$copy" && ! -L "$copy" ]] || _copies_rm "$copy" 2>/dev/null; then rm -f -- "${recs:?}/making.$name"; fi
      rmdir "${COPIES_PROJECT:?}/${n:?}" 2>/dev/null || true
    fi
    # On a busy Mac bash cannot always give the copying a process group.
    [[ "$rc" == 1 && "$said" == *'no process group of its own'* ]] || break
  done
  if (( rc == 3 )); then COPIES_WHY="${said##*$'\n'}"; said="${said%"$COPIES_WHY"}"; said="${said%$'\n'}"; fi
  [[ -z "$said" ]] || printf '%s\n' "$said" >&2
  if (( rc != 0 )); then
    if (( rc == 1 )); then
      [[ "$said" != *'keeps changing'* ]] || printf '       Something is at work there now; try again later.\n' >&2
      _copies_how_to_go_on
    fi
    return "$rc"
  fi

  # original.<name> comes after the others: from then on the copy counts as finished, also
  # where making.<name> is still there.
  rm -f -- "${recs:?}/path.$name" "${recs:?}/made.$name"
  i="$(_copies_moment)" || i="not known"
  if ! _copies_put "$recs/path.$name" "$place" || ! _copies_put "$recs/made.$name" "$i" \
    || ! _copies_put "$recs/original.$name" "$original"; then
    _copies_unrecorded
    return 1
  fi
  rm -f -- "${recs:?}/making.$name"
  COPIES_PATH="$copy"
  ! _copies_one_file "$original" "$copy" \
    || _copies_say "set $n will not be handed out again once this launch is over: $(_ac_term "$name") has files that this disk takes for one ($(_ac_term "$_copies_text")), so git always finds a change there. To remove it then: ./copies.sh rm $n"
}

copies_drop() {
  local n="${1:?}" recs="${COPIES_PROJECT:?}/.sets/$1" rec name rc=0
  if ! _copies_is_number "$n" || [[ $'\n'"$(copies_sets)"$'\n' != *$'\n'"$n"$'\n'* ]]; then
    _copies_error "there is no set $(_ac_term "$n")"
    return 2
  fi
  _copies_take "$n" || rc=$?
  (( rc != 1 )) || _copies_name_it "$n"
  (( rc != 1 )) || _copies_error "set $n is in use by $(_ac_term "$_copies_who"), and stays"
  (( rc == 0 )) || return "$rc"
  # First each copy becomes a half one: where this is stopped, none looks finished, and
  # the next launch removes what is left.
  for rec in "$recs"/original.*; do
    name="${rec##*/original.}"
    [[ -e "$rec" || -L "$rec" ]] && _copies_named "$name" || continue
    _copies_put "$recs/making.$name" "$_copies_me" replace || { _copies_unrecorded; _copies_let_go "$n"; return 2; }
    rm -f -- "${rec:?}"
  done
  if ! _copies_rm "$COPIES_PROJECT/$n" 2>/dev/null; then
    _copies_error "set $n cannot be removed whole; what is left: $(_ac_term "$COPIES_PROJECT/$n")"
    _copies_let_go "$n"
    return 2
  fi
  for rec in "$recs"/*; do [[ "$rec" == "$recs/launch" ]] || rm -rf -- "${rec:?}"; done
  rm -f -- "${recs:?}/launch"
  rmdir "${recs:?}" 2>/dev/null || true
}
