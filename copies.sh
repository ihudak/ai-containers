#!/usr/bin/env bash
set -euo pipefail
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
  - To go on in a set, whatever is in it: ./runme.sh --copy <n>
  - Files that git ignores (.env, a local database) do not keep a set from being free.
    rm and gc list those that are new or changed since the copy was made.
  - A set that a launch has is never removed, and none is while docker does not answer.
  - Sets are looked at in a container without network, which can take half a minute
    each when Docker has just started.
EOF
}

say() { printf '%s\n' "$1" >&2; }
error() { printf 'ERROR: %s\n' "$1" >&2; }
# _q <word>: a word of a command that is printed to be typed.
_q() { _ac_term "$(printf '%q' "$1")"; }

# ── The project, and its sets ────────────────────────────────────────────────

sets=()
scratch=""                         # a folder for what the library prints; see look()
# open_project: finds the project's sets. 1 where there are none, which it says.
open_project() {
  local rc=0
  copies_project "$_here" || rc=$?
  (( rc != 2 )) || exit 1
  (( rc != 0 )) || mapfile -t sets < <(copies_sets)
  if (( rc == 1 )) && [[ "${_here##*/}" != .ai-containers ]]; then
    error "$(_ac_term "$_here") is no project's folder, and no launch from it made copies. Run the one that lies in your project: <project>/.ai-containers/copies.sh"
    exit 1
  elif (( ${#sets[@]} == 0 )); then
    printf 'There are no copies of %s yet. With SANDBOX_COPIES=on in\nsandbox.local.env each of its containers works in copies of its own.\n' "$(_ac_term "${_here%/*}")"
    return 1
  fi
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/ai-containers-copies.XXXXXX")" || exit 1
  trap '[[ "$BASHPID" != "$$" ]] || { copies_release; rm -rf -- "${scratch:?}"; }' EXIT
}
# docker_answers: whether docker says who has a set. No set has the number 0, so the only
# answer there can be for it is that nobody knows.
docker_answers() { ! copies_holder 0 >/dev/null; }
need_docker() {
  docker_answers || { error "docker does not answer, so nobody can tell who has a set, nor what is in it. Start Docker and run this again. Nothing was removed."; exit 1; }
}

# ── What is in a set ─────────────────────────────────────────────────────────

# Of the set that was read last. A / before each name, since @ and * alone would stand for
# all of a list.
names=()                           # its repositories, the project's own at the end
declare -A made_from=()            # /name → the original
declare -A on_branch=()            # /name → what is checked out, - for nothing; unset: not known
declare -A was_read=()             # /name → set where all of it was read
declare -A things=()               # /name → what is unfinished, a line for each thing
elsewhere=()                       # <name>, folder and branch, split by \x1f, of each branch
                                   # that is checked out beside the main checkout
whole=""                           # set where all of it was read
free=""                            # set where nothing is unfinished either

# look <n> [--ignored]: has set n looked at, which nobody else may have at this time. Not in
# a $( ): the library remembers for this shell whether its image could be had.
told=""
look() {
  local rc=0
  # In the words of a launch that looks.
  [[ -n "$told" ]] || say "COPIES: looking for unfinished work; this can take up to 30 s for each set"
  told=1
  copies_judge "$@" > "$scratch/records" || rc=$?
  read_set "$1"
  (( rc == 0 )) || whole="" free=""
}
# look_kept <n>: by the kept answer; 1 where there is none that still holds.
look_kept() {
  copies_judge "$1" --kept > "$scratch/records" || return 1
  read_set "$1"
}
# look_from_outside <n>: the repositories of a set that somebody has or can have, and what
# each stands on. Nobody looks into such a set, so this reads .git/HEAD as text. A container
# can have put anything there: links are not followed, the reading has a time limit, and only
# the name of a branch or a commit counts.
look_from_outside() {
  local name dir text
  : > "$scratch/records"
  read_set "$1"
  for name in "${names[@]}"; do
    dir="$COPIES_PROJECT/$1/$name/.git"
    [[ -d "$dir" && ! -L "$dir" && -f "$dir/HEAD" && ! -L "$dir/HEAD" ]] \
      && _ac_read_bounded text head -c 4096 -- "$dir/HEAD" || continue
    if [[ "$text" == 'ref: refs/heads/'[!.]* ]]; then on_branch[/$name]="${text#ref: refs/heads/}"
    elif [[ "$text" =~ ^[0-9a-f]{40,64}$ ]]; then on_branch[/$name]=-; fi
  done
}

count() { if [[ "$1" == 1 ]]; then printf '1 %s' "$2"; else printf '%s %s' "$1" "$3"; fi; }   # <n> <one> <more>
# read_set <n>: reads $scratch/records, what copies_judge printed of set n.
read_set() {
  local name original own="" record kind where what detail place text main
  local -a records=()
  local -A told=()
  names=() elsewhere=() made_from=() on_branch=() was_read=() things=() whole=1
  while IFS= read -r -d '' name && IFS= read -r -d '' original; do
    made_from[/$name]="$original"
    if [[ "$original" -ef "${_here%/*}" ]]; then own="$name"; else names+=("$name"); fi
  done < <(copies_repos "$1")
  [[ -z "$own" ]] || names+=("$own")
  mapfile -t records < <(LC_ALL=C awk -F'\t' '$2 != "IGNORED"' "$scratch/records")

  # First what the words for the rest depend on.
  local -A stands=()
  for record in "${records[@]}"; do
    IFS=$'\t' read -r name kind where what detail <<< "$record"
    case "$kind/$what" in
      DONE/*) was_read[/$name]=1 ;;
      HEAD/*) stands[$name/$where]="$what"; [[ "$where" != . ]] || on_branch[/$name]="$what" ;;
      WORK/commits) told[$name/$where/${detail%: *}]=1 ;;
    esac
  done
  for record in "${records[@]}"; do
    IFS=$'\t' read -r name kind where what detail <<< "$record"
    [[ "$kind" == WORK || "$kind/$where/$what" == HEAD/./- ]] || continue
    # Something in the set's folder that no launch made.
    [[ -n "${made_from[/$name]+x}" ]] || { names+=("$name"); made_from[/$name]=""; }
    place=""; [[ "$where" == . ]] || place=" in $where"
    main=""; [[ "$where" != . ]] || main="${on_branch[/$name]:-}"
    case "$kind/$what" in
      HEAD/*) text="stands on no branch" ;;
      WORK/unread) text="not checked: $detail" ;;
      WORK/change) text="$(count "$detail" "file changed" "files changed")" ;;
      WORK/untracked) text="$(count "$detail" "new file" "new files")" ;;
      WORK/stash) text="$(count "$detail" stash stashes)" ;;
      WORK/operation) text="$detail half done"; [[ "$detail" != *.lock ]] || text="$detail left by a git that was stopped" ;;
      WORK/commits)
        text="$(count "${detail##*: }" commit commits)"
        case "${detail%: *}" in
          "$main") ;;
          '(detached)') text+=" on no branch" ;;
          '(left behind)') text+=" on no branch, left behind by a checkout," ;;
          *) text+=" of ${detail%: *}" ;;
        esac
        text+=" not pushed" ;;
      WORK/branch)
        [[ -z "$place" || "${stands[$name/$where]:-}" != "$detail" ]] || elsewhere+=("$name"$'\x1f'"$where"$'\x1f'"$detail")
        # Its commits that are not pushed say its name already.
        [[ -z "${told[$name/$where/$detail]:-}" ]] || continue
        text="branch $detail"
        [[ "$detail" != "$main" ]] || { text="branch remains"; [[ -z "${was_read[/$name]:-}" ]] || text="all pushed, $text"; } ;;
      *) text="$what $detail" ;;
    esac
    things[/$name]+="$(_ac_term "$text$place")"$'\n'
  done
  for name in "${names[@]}"; do [[ -n "${was_read[/$name]:-}" && -n "${on_branch[/$name]:-}" ]] || whole=""; done
  free="$whole"
  (( ${#things[@]} == 0 )) || free=""
}
# headed <name>: the repository, and the branch it stands on.
headed() {
  _ac_term "$1"
  [[ "${on_branch[/$1]:--}" == - ]] || printf ', on %s' "$(_ac_term "${on_branch[/$1]}")"
}

# describe <n>: all that removing the set would lose.
describe() {
  local name thing i
  local -a files
  printf 'Set %s, %s:\n' "$1" "$(_ac_term "$COPIES_PROJECT/$1")"
  (( ${#names[@]} > 0 )) || printf '  there is nothing in it\n'
  for name in "${names[@]}"; do
    if [[ -n "${things[/$name]:-}" ]]; then
      printf '  %s:\n' "$(headed "$name")"
      while IFS= read -r thing; do printf '    %s\n' "$thing"; done <<< "${things[/$name]%$'\n'}"
    elif [[ -n "${was_read[/$name]:-}" ]]; then printf '  %s: nothing unfinished\n' "$(headed "$name")"
    else printf '  %s: not checked\n' "$(headed "$name")"; fi
    # What is not listed below is as it was when the copy was made, so the original has it.
    [[ -z "${made_from[/$name]}" || -e "${made_from[/$name]}" ]] \
      || printf '    made from %s, which is not there: files that git ignores here may be the only ones left\n' "$(_ac_term "${made_from[/$name]}")"
    # Those near the top first, or an .env could hide behind a whole node_modules.
    mapfile -t files < <(
      export LC_ALL=C NAME="$name"
      awk -F'\t' '$1 == ENVIRON["NAME"] && $2 == "IGNORED" { print gsub("/", "/", $3) "\t" $3 }' "$scratch/records" | sort -n -k1,1 | cut -f2-)
    (( ${#files[@]} > 0 )) || continue
    printf '    ignored files that are new or changed since the copy was made:\n'
    for (( i = 0; i < ${#files[@]} && i < 10; i++ )); do printf '      %s\n' "$(_ac_term "${files[i]}")"; done
    (( ${#files[@]} <= 10 )) || printf '      and %s more\n' "$(( ${#files[@]} - 10 ))"
  done
}

# ── list ─────────────────────────────────────────────────────────────────────

rows=()                            # cells split by \x1f; or \x1e and a note
row() {  # <set> <container> <repository> <branch> <state>
  local cell line=""
  for cell in "$@"; do line+="$(_ac_term "$cell")"$'\x1f'; done
  rows+=("$line")
}
note() { rows+=($'\x1e'"$(_ac_term "$1")"); }
# print_table: each column as wide as its names, up to 24. A longer name stands out of its
# column, and what follows it goes to the next line; a state goes on below itself. So
# nothing is cut, and ordinary names fit 80 columns.
print_table() {
  local entry line rest piece i room
  local -a cells wide=(3 9 10 6) at=(0)
  for entry in "${rows[@]}"; do
    [[ "$entry" != $'\x1e'* ]] || continue
    IFS=$'\x1f' read -r -a cells <<< "$entry"
    for i in 0 1 2 3; do (( ${#cells[i]} <= wide[i] || ${#cells[i]} > 24 )) || wide[i]=${#cells[i]}; done
  done
  for i in 0 1 2 3; do at[i+1]=$(( at[i] + wide[i] + 2 )); done
  room=$(( 80 - at[4] )); (( room >= 24 )) || room=24
  for entry in $'SET\x1fCONTAINER\x1fREPOSITORY\x1fBRANCH\x1fSTATE\x1f' "${rows[@]}"; do
    if [[ "$entry" == $'\x1e'* ]]; then printf '     %s\n' "${entry:1}"; continue; fi
    IFS=$'\x1f' read -r -a cells <<< "$entry"
    line=""
    for i in 0 1 2 3 4; do
      rest="${cells[i]:-}"
      while [[ -n "$rest" ]]; do
        piece="$rest"
        if (( i == 4 && ${#rest} > room )); then
          piece="${rest:0:room+1}"
          if [[ "$piece" == *' '* ]]; then piece="${piece% *}"; else piece="${rest%% *}"; fi
        fi
        rest="${rest:${#piece}}"; rest="${rest# }"
        (( i == 0 || ${#line} <= at[i] - 2 )) || { printf '%s\n' "$line"; line=""; }
        printf -v line '%s%*s%s' "$line" "$(( at[i] - ${#line} ))" "" "$piece"
      done
    done
    printf '%s\n' "$line"
  done
}

cmd_list() {
  local arg sizes="" measuring="" silent="" n who in_use unknown size name branch state thing shown hint folder last=""
  local -a found hints=() outside=()
  for arg in "$@"; do
    case "$arg" in
      --sizes) sizes=1 ;;
      *) error "list takes --sizes and nothing else; it was given: $(_ac_term "$arg")"; exit 1 ;;
    esac
  done
  open_project || return 0
  # All at once: a docker that hangs is given its time once then, not for each set.
  for n in 0 "${sets[@]}"; do copies_holder "$n" > "$scratch/holder.$n" & done
  wait
  [[ ! -s "$scratch/holder.0" ]] || silent=1

  for n in "${sets[@]}"; do
    who="$(< "$scratch/holder.$n")" in_use="" unknown=""
    case "$who" in
      '') look_kept "$n" || look "$n" ;;
      # Nobody can say whether somebody works there, so nobody looks.
      "somebody unknown"*) unknown="$who" who="?"; look_kept "$n" || look_from_outside "$n" ;;
      *) in_use=1; look_from_outside "$n" ;;
    esac
    shown="$n" state="nothing in it"
    [[ -z "$in_use" ]] || state="in use"
    (( ${#names[@]} > 0 )) || row "$n" "${who:--}" - - "$state"
    for name in "${names[@]}"; do
      branch="${on_branch[/$name]:-?}" found=()
      if [[ -n "$in_use" ]]; then state="in use"
      elif [[ -n "${things[/$name]:-}" ]]; then
        mapfile -t found <<< "${things[/$name]%$'\n'}"
        (( ${#found[@]} <= 5 )) || found=("${found[@]:0:5}" "and $(( ${#found[@]} - 5 )) more (shown by ./copies.sh rm $n)")
        state="${found[0]}"
        [[ "${things[/$name]}" != *'a linked worktree outside this folder'* || " ${outside[*]} " == *" $n "* ]] || outside+=("$n")
      elif [[ -z "${was_read[/$name]:-}" ]]; then state="not checked"
      elif [[ -n "$unknown" ]]; then state="nothing unfinished"
      else state=free; fi
      row "$shown" "${shown:+${who:--}}" "$name" "$branch" "$state"
      for thing in "${found[@]:1}"; do row "" "" "" "" "$thing"; done
      shown=""
    done

    size=""
    if [[ -n "$sizes" && -d "$COPIES_PROJECT/$n" ]]; then
      [[ -n "$measuring" ]] || say "COPIES: measuring the sets"
      measuring=1
      size="$(du -sh -- "$COPIES_PROJECT/$n" 2>/dev/null | cut -f1 | tr -d ' ')" || size="at least ${size:-0}"
      size="  ($size)"
    fi
    note "$COPIES_PROJECT/$n$size"
    [[ -z "$unknown" || -n "$silent" ]] || note "in use by $unknown"
    for name in "${names[@]}"; do
      [[ -z "${made_from[/$name]}" || -e "${made_from[/$name]}" ]] || note "$name was made from ${made_from[/$name]}, which is not there"
    done
    for hint in "${elsewhere[@]}"; do hints+=("$n"$'\x1f'"$hint"); done
  done
  print_table

  if [[ -n "$sizes" ]]; then
    printf '\nA size holds every block of the set, also those that it shares with the\noriginals (on macOS, btrfs and XFS), so removing the set can free less.\n'
  fi
  if (( ${#hints[@]} > 0 )); then
    printf '\nA branch that is checked out beside the main checkout, as in a linked worktree,\nholds its set, and a later container cannot remove that folder. Once the branch\nis merged, or its work is not needed (branch -D also drops what is not pushed),\ntwo commands let go of it:\n'
    for hint in "${hints[@]}"; do
      IFS=$'\x1f' read -r n name folder branch <<< "$hint"
      [[ "$n/$name" == "$last" ]] || printf '  ./runme.sh --copy %s, then in the folder of %s:\n' "$n" "$(_ac_term "$name")"
      last="$n/$name"
      printf '    git -C %s checkout --detach origin/HEAD\n' "$(_q "$folder")"
      printf '    git -C %s branch -D %s\n' "$(_q "$folder")" "$(_q "$branch")"
    done
  fi
  for n in "${outside[@]}"; do
    printf '\nSet %s has a linked worktree outside the copy, where nobody can look, so it is\nnever free. When nothing there is needed any more: ./copies.sh rm %s\n' "$n" "$n"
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
  else why="$(copies_holder "$1")" || why="somebody who has just let go of it"; why="is in use by $why"; fi
  return 1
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
# drop <n>…: 1 where one of them stays, about which the library has said why.
drop() {
  local n rc=0
  for n in "$@"; do
    if copies_drop "$n"; then printf 'Removed set %s.\n' "$n"; else rc=1; fi
  done
  return "$rc"
}

cmd_rm() {
  local arg n rc=0
  local -a wanted=() held=() unsure=()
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
    look "$n" --ignored
    describe "$n"
    [[ -n "$whole" ]] || unsure+=("$n")
  done
  (( ${#held[@]} > 0 )) || { say "Nothing was removed."; exit 1; }
  for n in "${unsure[@]}"; do printf 'Set %s could not be checked whole: it can hold work that is not listed above.\n' "$n"; done
  confirm "Remove $(all_of "${held[@]}")?" ", and rm always asks" || exit 1
  drop "${held[@]}" || rc=1
  return "$rc"
}

# in_short <n>: what is unfinished in the set, in one line.
in_short() {
  local name text=""
  for name in "${names[@]}"; do
    if [[ -n "${things[/$name]:-}" ]]; then
      text+="$(headed "$name"): ${things[/$name]%$'\n'}; "
    elif [[ -z "${was_read[/$name]:-}" ]]; then text+="$(headed "$name"): not checked; "; fi
  done
  text="${text//$'\n'/, }"
  printf '%s' "${text%; }"
}
cmd_gc() {
  local arg n yes="" offers=""
  local -a kept=() held=()
  for arg in "$@"; do
    case "$arg" in
      --yes|-y) yes=1 ;;
      *) error "gc takes --yes and nothing else; it was given: $(_ac_term "$arg")"; exit 1 ;;
    esac
  done
  open_project || return 0
  need_docker

  for n in "${sets[@]}"; do
    hold "$n" || { kept+=("  set $n: ${why#is }"); continue; }
    # Where the kept answer says that it is not free, that is enough.
    look_kept "$n" || free=1
    [[ -z "$free" ]] || look "$n" --ignored
    if [[ -n "$free" ]]; then held+=("$n"); offers+="$(describe "$n")"$'\n'
    else kept+=("  set $n: $(in_short)"); copies_release "$n"; fi
  done
  if (( ${#kept[@]} > 0 )); then printf 'Kept:\n'; printf '%s\n' "${kept[@]}"; fi
  if (( ${#held[@]} == 0 )); then printf 'Nothing to remove.\n'; return 0; fi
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
