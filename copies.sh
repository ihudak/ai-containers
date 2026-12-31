#!/usr/bin/env bash
set -euo pipefail
# On a Mac, Homebrew's bash without a language asks macOS for the user's each time that it sets the
# locale back, and a child of it ($( ), < <( )) can crash there: what it had to say is lost, or the
# script ends without a word. Nothing of ours is translated, so English is as good as any.
[[ "$OSTYPE" != darwin* || -n "${LC_ALL:-}${LANG:-}" ]] || export LANG=en_US.UTF-8
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)

# copies.sh — look at the sets of copies of a project, and remove them.
#
# With SANDBOX_COPIES each container works in a set of copies of its own (copies-lib.sh).
# A set that holds unfinished work is never handed on, so it stays until its owner looks
# at it. This shows it to them, and it is the one place where a set is removed by hand. So
# whatever would be lost is printed before the question, and what could not be looked at
# is said to be that, and never passes for free.
#
# It lies in the project's .ai-containers, beside sandbox.sh, and shows that project's sets.

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=sandbox-common.sh
source "${_here}/sandbox-common.sh"
# shellcheck source=copies-lib.sh
source "${_here}/copies-lib.sh"

usage() {
  cat <<'EOF'
Usage:
  ./copies.sh list [--sizes]     Show this project's sets of copies: who has each one,
                                 its branches, what is unfinished in it, its folder
  ./copies.sh rm <n>...          Remove sets, whatever is in them: shows first what
                                 would be lost, and asks
  ./copies.sh gc [--yes]         Remove every free set, after asking; --yes does not ask

Notes:
  - A set is free when no launch has it and nothing in it is unfinished: no change, no
    new file, no stash, no commit that is not pushed, and no branch besides the default
    one. The next launch takes a free set again, so gc is there to save disk space.
EOF
  printf '  - To go on in a set, whatever is in it: %s\n' "$(copies_again '<n>')"
  cat <<'EOF'
  - The copy of a registered repository (@name) is in a Docker volume. It goes with its set.
    A volume in another Docker than the one that answers here keeps its set; rm says so
    and asks, and then removes what is on record here alone. gc names each volume with a
    copy that no set has on record, and leaves it.
  - Files that git ignores (.env, a local database) do not keep a set from being free.
    rm and gc list those that are new or changed since the copy was made, and
    those that the original does not have.
  - A set that a launch has is never removed, and none is while docker does not answer.
  - Sets are looked at in a container without network, which can take half a minute
    each when Docker has just started.
EOF
}

say() { printf '%s\n' "$1" >&2; }
error() { printf 'ERROR: %s\n' "$1" >&2; }

# ── The project, and its sets ────────────────────────────────────────────────

sets=()
scratch=""                         # a folder for what the library prints: called in a $( ), it
                                   # could not remember what it has asked and said already
# clean_up: gives the sets back, and removes the folder. '' shuts further signals out, for what
# runs in here as well.
clean_up() {
  [[ "$BASHPID" == "$$" ]] || return 0
  trap '' HUP INT TERM
  copies_release
  rm -rf -- "${scratch:?}"
}
# open_project: finds the project's sets. 1 where there are none, which it says.
open_project() {
  local rc=0 dir way from=""
  copies_project "$_here" || rc=$?
  (( rc != 2 )) || exit 1
  (( rc != 0 )) || { copies_sets; sets=("${COPIES_SETS[@]}"); }
  dir="$(copies_dir)"
  # A project that has its .ai-containers in git has this script in each of its copies. Only
  # a folder right in the copies' folder counts: a container can make a .sets elsewhere.
  way="${_here%/*}"
  while (( rc == 1 )) && [[ -n "$way" ]]; do
    if [[ -f "$way/.sets/project" && "${way%/*}/" -ef "$dir" ]]; then
      LC_ALL=C IFS= read -r from < "$way/.sets/project" || true
      error "$(_ac_term "$_here") lies in a copy. Run the one of the project it was made from: $(_ac_term "$from")/copies.sh"
      exit 1
    fi
    way="${way%/*}"
  done
  if (( rc == 1 )) && [[ "${_here##*/}" != .ai-containers ]]; then
    error "$(_ac_term "$_here") is no project's folder, and no launch from it made copies in $(_ac_term "$dir"). Run the one that lies in your project: <project>/.ai-containers/copies.sh"
    exit 1
  elif (( ${#sets[@]} == 0 )); then
    printf 'There are no copies of %s\nin %s yet. With SANDBOX_COPIES=on in\nsandbox.local.env each of its containers works in copies of its own.\n' "$(_ac_term "${_here%/*}")" "$(_ac_term "$dir")"
    return 1
  fi
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/ai-containers-copies.XXXXXX")" && [[ -n "$scratch" ]] || { error "cannot make a temporary directory; nothing was looked at."; exit 1; }
  # A terminal that is closed sends more than one signal, and each can come at any moment, also
  # while this ends. So each of them runs the clean-up from its beginning.
  trap clean_up EXIT
  trap 'clean_up; exit 129' HUP
  trap 'clean_up; exit 130' INT
  trap 'clean_up; exit 143' TERM
}
# docker_answers: whether docker says who has a set. No set has the number 0, so the only
# answer there can be for it is that nobody knows.
docker_answers() { ! copies_holder 0 >/dev/null; }
need_docker() {
  docker_answers || { error "docker does not answer, so nobody can tell who has a set, nor what is in it. Start Docker and run this again. Nothing was removed."; exit 1; }
}

# ── list ─────────────────────────────────────────────────────────────────────

rows=()                            # cells split by \x1f; or \x1e and a note
row() {  # <set> <container> <repository> <branch> <state>
  local cell line=""
  for cell in "$@"; do line+="$(_ac_term "$cell")"$'\x1f'; done
  rows+=("$line")
}
note() { rows+=($'\x1e'"$(_ac_term "$1")"); }
# columns <text>: sets width to the columns it takes: one for each letter, also in a shell
# without UTF-8, and none for a mark that is written over the letter before it, as macOS has
# them in the names of files.
width=0
columns() {
  local LC_ALL=C bare="${1//$'\xcc'[$'\x80'-$'\xbf']/}"
  bare="${bare//$'\xcd'[$'\x80'-$'\xaf']/}"; bare="${bare//[$'\x80'-$'\xbf']/}"
  width=${#bare}
}
# print_table: each column as wide as its names, up to 24. A longer name stands out of its
# column, and what follows it goes to the next line; a state goes on below itself. So
# nothing is cut, and ordinary names fit 80 columns.
print_table() {
  local entry line rest piece i room end
  local -a cells wide=(3 9 10 6) at=(0)
  for entry in "${rows[@]}"; do
    [[ "$entry" != $'\x1e'* ]] || continue
    LC_ALL=C IFS=$'\x1f' read -r -a cells <<< "$entry"
    for i in 0 1 2 3; do columns "${cells[i]}"; (( width <= wide[i] || width > 24 )) || wide[i]=$width; done
  done
  for i in 0 1 2 3; do at[i+1]=$(( at[i] + wide[i] + 2 )); done
  room=$(( 80 - at[4] )); (( room >= 24 )) || room=24
  for entry in $'SET\x1fCONTAINER\x1fREPOSITORY\x1fBRANCH\x1fSTATE\x1f' "${rows[@]}"; do
    if [[ "$entry" == $'\x1e'* ]]; then printf '     %s\n' "${entry:1}"; continue; fi
    LC_ALL=C IFS=$'\x1f' read -r -a cells <<< "$entry"
    line="" end=0
    for i in 0 1 2 3 4; do
      rest="${cells[i]:-}"
      while [[ -n "$rest" ]]; do
        piece="$rest"
        if (( i == 4 && ${#rest} > room )); then
          piece="${rest:0:room+1}"
          if [[ "$piece" == *' '* ]]; then piece="${piece% *}"; else piece="${rest%% *}"; fi
        fi
        rest="${rest:${#piece}}"; rest="${rest# }"
        (( i == 0 || end <= at[i] - 2 )) || { printf '%s\n' "$line"; line="" end=0; }
        printf -v line '%s%*s%s' "$line" "$(( at[i] - end ))" "" "$piece"
        columns "$piece"; end=$(( at[i] + width ))
      done
    done
    printf '%s\n' "$line"
  done
}

cmd_list() {
  local arg sizes="" measuring="" silent="" n rc who in_use unknown size name state thing shown hints="" ahead="" mend="" twins
  local -a found outside=() added=()
  for arg in "$@"; do
    case "$arg" in
      --sizes) sizes=1 ;;
      *) error "list takes --sizes and nothing else; it was given: $(_ac_term "$arg")"; exit 1 ;;
    esac
  done
  open_project || return 0
  copies_holders
  [[ -z "${COPIES_HOLDERS[0]:-}" ]] || silent=1

  for n in "${sets[@]}"; do
    who="${COPIES_HOLDERS[n]:-}" in_use="" unknown="" rc=0
    case "$who" in
      '') copies_inspect "$n" --kept || rc=$?
          (( rc != 3 )) || copies_inspect "$n" || true ;;
      # Nobody can say whether somebody works there, so nobody looks.
      "somebody unknown"*)
          unknown="$who" who="?"
          copies_inspect "$n" --kept || rc=$?
          (( rc != 3 )) || copies_inspect "$n" --outside || true ;;
      *)  in_use=1; copies_inspect "$n" --outside || true ;;
    esac
    shown="$n" state="nothing in it"
    [[ "${COPIES_HALF[*]}" != *made* ]] || state="half made"
    [[ "${COPIES_HALF[*]}" != *removed* ]] || state="half removed"
    [[ -z "$in_use" ]] || state="in use"
    (( ${#COPIES_NAMES[@]} > 0 )) || row "$n" "${who:--}" - - "$state"
    for name in "${COPIES_NAMES[@]}"; do
      found=()
      if [[ -n "$in_use" ]]; then state="in use"
      elif [[ -n "${COPIES_LEFT[/$name]:-}" ]]; then
        mapfile -t found <<< "${COPIES_LEFT[/$name]%$'\n'}"
        (( ${#found[@]} <= 5 )) || found=("${found[@]:0:5}" "and $(( ${#found[@]} - 5 )) more (shown by ./copies.sh rm $n)")
        state="${found[0]}"
        [[ "${COPIES_LEFT[/$name]}" != *' is a git directory that the copy was not made with'* || " ${added[*]} " == *" $n "* ]] || added+=("$n")
        [[ "${COPIES_LEFT[/$name]}" != *'a linked worktree outside this folder'* || " ${outside[*]} " == *" $n "* ]] || outside+=("$n")
      elif [[ -z "${COPIES_READ[/$name]:-}" ]]; then state="not checked"
      elif [[ -n "$unknown" ]]; then state="nothing unfinished"
      else state=free; fi
      [[ -z "${COPIES_IN_VOLUME[/$name]:-}" ]] || state+=", in a Docker volume"
      row "$shown" "${shown:+${who:--}}" "$name" "${COPIES_ON[/$name]:-?}" "$state"
      for thing in "${found[@]:1}"; do row "" "" "" "" "$thing"; done
      shown=""
    done

    size=""
    if [[ -n "$sizes" && -d "$COPIES_PROJECT/$n" ]]; then
      [[ -n "$measuring" ]] || say "COPIES: measuring the sets"
      measuring=1
      # With what its containers have for .ai-containers, which they can fill like the copies.
      twins="$COPIES_PROJECT/.sets/$n/launcher"; [[ -d "$twins" && ! -L "$twins" ]] || twins=""
      size="$(du -shc -- "$COPIES_PROJECT/$n" ${twins:+"$twins"} 2>/dev/null | tail -n 1 | cut -f1 | tr -d ' ')" || size="at least ${size:-0}"
      size="  ($size)"
    fi
    note "$COPIES_PROJECT/$n$size"
    [[ -z "$unknown" || -n "$silent" ]] || note "$(copies_is "$unknown")"
    mapfile -t found < <(printf '%s\n' "${!COPIES_HALF[@]}" | LC_ALL=C sort)
    for name in "${found[@]#/}"; do
      # A launch that is at work here is making it.
      [[ -n "$name" && -z "$in_use" ]] || continue
      state=making; [[ "${COPIES_HALF[/$name]}" == made ]] || state=removing
      note "$state $name was stopped; the next launch clears it away, or ./copies.sh rm $n"
    done
    for name in "${COPIES_NAMES[@]}"; do
      if [[ -n "${COPIES_IN_VOLUME[/$name]:-}" ]]; then
        copies_volume "$n" "$name" || true
        size=""; [[ -z "$sizes" ]] || { [[ -n "$measuring" ]] || say "COPIES: measuring the sets"; measuring=1; size="  ($(copies_volume_size "$n" "$name"))"; }
        note "$name is in the volume ${COPIES_VOLUME:-?}$size"
      fi
      [[ -z "${COPIES_FROM[/$name]}" || -n "${COPIES_IN_VOLUME[/$name]:-}" || -e "${COPIES_FROM[/$name]}" ]] || note "$name was made from ${COPIES_FROM[/$name]}, which is not there"
      [[ -z "${COPIES_COMMANDS[/$name]:-}" ]] \
        || hints+="  $(copies_again "$n"), then in the folder of $(_ac_term "$name"):"$'\n'"    ${COPIES_COMMANDS[/$name]//$'\n'/$'\n'    }"$'\n'
      [[ -z "${COPIES_AHEAD[/$name]:-}" ]] || ahead+="  $(copies_again "$n"), then in the folder of $(_ac_term "$name"):"$'\n'"    ${COPIES_AHEAD[/$name]}"$'\n'
      [[ -z "${COPIES_MEND[/$name]:-}" ]] || mend+="${COPIES_MEND[/$name]}"
    done
  done
  print_table
  copies_altered || true

  if [[ -n "$sizes" ]]; then
    printf '\nA size holds every block of the set, also those that it shares with the\noriginals (on macOS, btrfs and XFS), so removing the set can free less.\n'
  fi
  if [[ -n "$hints" ]]; then
    printf '\nA branch that is checked out in a linked worktree holds its set, and a later\ncontainer cannot remove that folder. Push what is in there first: what is changed\nthere stays, and holds the set too. Once the branch is merged, or its work is not\nneeded (branch -D also drops what is not pushed), these let go of it:\n'
    while LC_ALL=C IFS= read -r thing; do [[ -z "${thing// }" ]] || printf '%s\n' "$thing"; done <<< "$hints"
  fi
  if [[ -n "$ahead" ]]; then
    printf '\nA set whose default branch has commits that origin'"'"'s does not have is not free: the\nnext container would start on them. This gives them a branch of their own, with a name of\nyours for NAME, and loses nothing:\n%s' "$ahead"
  fi
  if [[ -n "$mend" ]]; then
    printf '\nA set with a log of HEAD that cannot be read is never free until somebody mends that.\n'
    while LC_ALL=C IFS= read -r thing; do printf '  %s\n' "$thing"; done <<< "${mend%$'\n'}"
  fi
  for n in "${outside[@]}"; do
    printf '\nSet %s has a linked worktree outside the copy, where nobody can look, so it is\nnever free. When nothing there is needed any more: ./copies.sh rm %s\n' "$n" "$n"
  done
  for n in "${added[@]}"; do
    printf '\nA container has added a git directory to set %s, so no launch takes the set by itself.\nTo go on in it: %s\nOnce all in it is pushed, this removes it: ./copies.sh rm %s\n' "$n" "$(copies_again "$n")" "$n"
  done
  if [[ -n "$silent" ]]; then
    say $'\nNOTE: docker does not answer, so nobody can tell who has a set (?), and a set that\n      changed since it was last looked at is not checked. Start Docker, and try again.'
  fi
}

# ── rm and gc ────────────────────────────────────────────────────────────────

# hold <n>: takes the set for this process, before it is looked at, so that nobody works
# in it until it is removed. 1 where that cannot be, with the reason in $why.
why=""
hold() {
  local rc=0
  copies_hold "$1" || rc=$?
  (( rc != 0 )) || return 0
  if (( rc == 2 )); then why="cannot be recorded as taken"
  else why="$(copies_holder "$1")" || why="somebody who has just let go of it"; why="is $(copies_is "$why")"; fi
  return 1
}
# describe <n>, of a set that this process holds: what removing it would lose. Its state, as
# copies_describe has it, goes into states.
states=()
elsewhere=()                       # by set: what to say of its volumes in another Docker
describe() {
  local names
  states[$1]=0
  copies_describe "$1" > "$scratch/text" || states[$1]=$?
  names="$(copies_where "$1")" elsewhere[$1]="$(copies_elsewhere)"
  printf 'Set %s, %s (%s): ' "$1" "$(_ac_term "$COPIES_PROJECT/$1")" "$(_ac_term "${names:-empty}")"
  case "${states[$1]}" in
    0) printf 'nothing unfinished\n' ;;
    1) printf 'unfinished work\n' ;;
    *) printf 'it could not be checked whole, and can hold work that is not listed here\n' ;;
  esac
  LC_ALL=C sed 's/^/  /' "$scratch/text"
  [[ -z "${elsewhere[$1]}" ]] || sed 's/^/  /' <<< "${elsewhere[$1]}"
}
# confirm <question> <what to say of it where there is no terminal>
confirm() {
  local reply=""
  if [[ ! -t 0 ]]; then
    error "$1 (stdin is not a TTY$2) Nothing was removed."
    return 1
  fi
  read -r -p "$1 Type 'yes' to confirm: " reply || echo
  [[ "$reply" != yes ]] || return 0
  echo "Aborted. Nothing was removed."
  return 1
}
# all_of <n>…: "set 3 with all that is in it", or of several.
all_of() {
  local list
  printf -v list '%s, ' "$@"
  if (( $# == 1 )); then printf 'set %s with all that is in it' "$1"
  else printf 'sets %s with all that is in them' "${list%, }"; fi
}
# drop <n>…: removes them, where all are as they were described: somebody may have written into
# one in an editor meanwhile, also while the one before it is being removed. 1 where one of
# them stays, about which the library has said why.
drop() {
  local n rc=0 list
  for n in "$@"; do copies_unchanged "$n" || rc=1; done
  (( rc == 0 )) || { say "Nothing was removed."; return 1; }
  while (( $# > 0 )); do
    if ! copies_unchanged "$1"; then
      printf -v list '%s, ' "$@"
      say "Not removed: ${list%, }."
      return 1
    fi
    # Only after a question that said so: see describe.
    if copies_drop "$1" ${elsewhere[$1]:+--elsewhere}; then printf 'Removed set %s.\n' "$1"; else rc=1; fi
    shift
  done
  return "$rc"
}

cmd_rm() {
  local arg n rc=0
  local -a wanted=() held=()
  for arg in "$@"; do
    case "$arg" in
      --yes|-y) error "rm always asks, since a set can hold unfinished work; --yes is for gc"; exit 1 ;;
      [1-9]*) [[ "$arg" != *[!0-9]* ]] || { error "that is no number of a set: $(_ac_term "$arg")"; exit 1; } ;;
      *) error "rm takes the numbers of sets; it was given: $(_ac_term "$arg")"; exit 1 ;;
    esac
    [[ " ${wanted[*]} " == *" $arg "* ]] || wanted+=("$arg")
  done
  (( ${#wanted[@]} > 0 )) || { error "which set? ./copies.sh rm <n>..., with the numbers from ./copies.sh list"; exit 1; }
  open_project || exit 1
  for n in "${wanted[@]}"; do
    [[ " ${sets[*]} " == *" $n "* ]] || { error "there is no set $n. There are: ${sets[*]}. Nothing was removed."; exit 1; }
  done
  need_docker

  for n in "${wanted[@]}"; do
    hold "$n" || { error "set $n $why, and stays"; rc=1; continue; }
    held+=("$n")
    describe "$n"
  done
  (( ${#held[@]} > 0 )) || { say "Nothing was removed."; exit 1; }
  confirm "Remove $(all_of "${held[@]}")?" ", and rm always asks" || exit 1
  drop "${held[@]}" || rc=1
  return "$rc"
}

# in_short: what is unfinished in the set that was read last, in one line.
in_short() {
  local name text=""
  for name in "${COPIES_NAMES[@]}"; do
    [[ -n "${COPIES_LEFT[/$name]:-}" ]] || continue
    text+="$(_ac_term "$name")"
    [[ "${COPIES_ON[/$name]:--}" == - ]] || text+=", on $(_ac_term "${COPIES_ON[/$name]}")"
    text+=": ${COPIES_LEFT[/$name]%$'\n'}; "
  done
  text="${text//$'\n'/, }"
  printf '%s' "${text%; }"
}
# no_record: names the volumes with a copy that no set of any project has on record. They can hold
# work, and nobody can say of which set it was, so they are never removed here.
no_record() {
  local i volume
  copies_volumes_of "" || true
  for (( i = 0; i < ${#COPIES_VOLUMES[@]}; i += 5 )); do
    volume="${COPIES_VOLUMES[i]}"
    case "${COPIES_VOLUMES[i+4]}" in
      lost) printf 'No set has the volume %s on record. Once nothing in it is needed: docker volume rm %s\n' "$volume" "$volume" ;;
      away)
        printf 'The volume %s has a copy of a set whose folder is not there, or cannot be read: %s\n' "$volume" "$(_ac_term "${COPIES_VOLUMES[i+2]:-its name is not known}")"
        printf '  If that is on a disk that is not plugged in, plug it in. If somebody has deleted it, once nothing in the volume is needed: docker volume rm %s\n' "$volume" ;;
    esac
  done
  [[ -n "$_copies_volumes_told" ]] || printf 'Docker did not say which volumes there are, so one with a copy that no set has on record would not be named here.\n'
}
cmd_gc() {
  local arg n rc yes="" offers=""
  local -a kept=() held=()
  for arg in "$@"; do
    case "$arg" in
      --yes|-y) yes=1 ;;
      *) error "gc takes --yes and nothing else; it was given: $(_ac_term "$arg")"; exit 1 ;;
    esac
  done
  open_project || { no_record; return 0; }
  need_docker
  no_record

  for n in "${sets[@]}"; do
    hold "$n" || { kept+=("  set $n: ${why#is }"); continue; }
    # Where the kept answer says that it is not free, that is enough.
    rc=0; copies_inspect "$n" --kept || rc=$?
    if (( rc != 1 )); then describe "$n" > "$scratch/offer"; rc="${states[$n]}"; fi
    if (( rc == 0 )); then held+=("$n"); offers+="$(< "$scratch/offer")"$'\n'
    else kept+=("  set $n: $(in_short)"); copies_release "$n"; fi
  done
  if (( ${#kept[@]} > 0 )); then printf 'Kept:\n'; printf '%s\n' "${kept[@]}"; fi
  if (( ${#held[@]} == 0 )); then
    printf 'Nothing to remove.\n'
    [[ "${kept[*]}" != *'No space left on device'* ]] && { (( ${#kept[@]} == 0 )) || copies_room; } \
      || printf 'The disk of %s is full, so the sets could not be looked at.\nFree a few MB on that disk first, and run this again.\n' "$(_ac_term "$COPIES_PROJECT")"
    return 0
  fi
  printf 'About to remove:\n%s' "$offers"
  [[ -n "$yes" ]] || confirm "Remove $(all_of "${held[@]}")?" " — pass --yes to proceed non-interactively" || exit 1
  drop "${held[@]}"
}

command="${1:-help}"
shift || true
case "$command" in
  list) cmd_list "$@" ;;
  rm)   cmd_rm "$@" ;;
  gc)   cmd_gc "$@" ;;
  -h|--help|help) usage ;;
  *) error "unknown command: $(_ac_term "$command")"; usage >&2; exit 1 ;;
esac
