#!/usr/bin/env bash
set -euo pipefail
# On a Mac, Homebrew's bash without a language can crash in a child (copies.sh says how).
[[ "$OSTYPE" != darwin* || -n "${LC_ALL:-}${LANG:-}" ]] || export LANG=en_US.UTF-8
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)

# claude-permission-fix.sh — which container groups have the permission fix, and putting
# it in and taking it out.
#
# Claude Code asks for permission in a container even with --dangerously-skip-permissions
# (docs/troubleshooting.md). The way round is a PermissionRequest hook in the group's
# .claude/settings.json that approves every request. One forgets which groups have it, and
# a new group that is a copy of an old one has it too.
#
# The same file holds plugins, the status line and hooks of the user's own, and a container
# can write it at any moment. So only the hook with exactly the documented command counts
# as the fix, nothing else in the file is touched, and what cannot be read for certain is
# left alone. A link is never followed: a group whose .claude leads to your own would put
# the fix there, where it approves everything outside containers too.

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=sandbox-common.sh
source "${_here}/sandbox-common.sh"
# shellcheck source=project-files.sh
source "${_here}/project-files.sh"

groups_root="$HOME/.ai-containers"
max_bytes=1048576
scratch=""

usage() {
  cat <<'TEXT'
Usage:
  ./claude-permission-fix.sh status [<group>...]   Which container groups have the fix
  ./claude-permission-fix.sh apply <group>...      Put it into these groups
  ./claude-permission-fix.sh revoke <group>...     Take it out of them

Notes:
  - The fix is a hook in a group's Claude Code settings. It approves every permission
    request, because Claude Code still asks with --dangerously-skip-permissions.
  - It counts for every Claude Code session of the group, with that option or without.
    The container is then the only boundary: use the restricted mode.
  - A group that is made as a copy of one with the fix has it too.
  - Only this one hook is ever changed. Other PermissionRequest hooks are yours: status
    mentions them, and they stay.
  - Your own ~/.claude, for Claude Code outside containers, is never changed.
  - It needs jq.
TEXT
}

error() { printf 'ERROR: %s\n' "$1" >&2; }

# ── The settings ─────────────────────────────────────────────────────────────

# isfix: this hook is the fix. strip: the settings without it, and without what only it had
# filled. bare: strip, and without a place for such hooks that was empty before; it is for
# comparing only. add: with it, for every tool. state: four lines, whether it is there for all calls
# (full), some (part) or none; whether all hooks are turned off; whether there is another
# PermissionRequest hook; and for which calls it is there.
# shellcheck disable=SC2016  # jq's variables
fix_program='
def isfix: type == "object" and .type == "command" and .command == $c;
def entries: (.hooks // {}).PermissionRequest // [];
def shape: type == "object" and ((.hooks // {}) | type) == "object" and (entries | type) == "array"
  and all(entries[]; type == "object" and ((.hooks // []) | type) == "array");
def strip: if any(entries[]; any(.hooks[]?; isfix)) then
    .hooks.PermissionRequest |= map(if any(.hooks[]?; isfix) then .hooks |= map(select(isfix | not)) | select(.hooks != []) else . end)
    | if .hooks.PermissionRequest == [] then del(.hooks.PermissionRequest) else . end
    | if .hooks == {} then del(.hooks) else . end
  else . end;
def bare: strip
  | if (.hooks | type) == "object" and entries == [] then del(.hooks.PermissionRequest) else . end
  | if (.hooks // {}) == {} then del(.hooks) else . end;
def add: .hooks.PermissionRequest = entries + [{matcher: "*", hooks: [{type: "command", command: $c}]}];
def state: [entries[] | . as $e | .hooks[]? | select(isfix) | .if // $e.matcher // "*"] as $m
  | (if any($m[]; . == "*" or . == "") then "full" elif $m != [] then "part" else "none" end),
    (.disableAllHooks == true), any(entries[].hooks[]?; isfix | not), ($m | join(", "));
if length != 1 then error("documents") else .[0] end | if shape then . else error("shape") end'

# fix_jq <add|strip|bare|state> <file> [<option>]: what this makes of the settings in <file>.
fix_jq() { jq -s ${3:+"$3"} --arg c "$AI_CLAUDE_FIX_COMMAND" "$fix_program | $1" < "$2" 2>/dev/null; }

why=""                                         # why a group's settings are not known, or not changed
fix="" off="" other="" only=""                 # what look() found: state's four lines
# look <file>: whether the fix is in these settings. 1, and why, where that cannot be told.
look() {
  local out
  local -a lines=()
  jq -s -e 'length == 1' < "$1" >/dev/null 2>&1 || { why="settings.json is not valid JSON"; return 1; }
  { out="$(fix_jq state "$1" -r)"; } 2>/dev/null \
    || { why="settings.json does not have the form that Claude Code writes"; return 1; }
  mapfile -t lines <<< "$out"
  fix="${lines[0]}" off="${lines[1]}" other="${lines[2]}" only="${lines[*]:3}"
}

folder="" settings="" perms=""                 # a group's .claude, its settings.json, and that one's mode
there=0                                        # whether there is a settings.json
# load <group>: its settings.json into $scratch/old, or {} where it has none. 1, and why,
# where that is no file of its own that can be read.
load() {
  local at rc=0
  folder="$groups_root/$1/.claude" settings="$groups_root/$1/.claude/settings.json" there=0
  for at in "$groups_root/$1" "$folder" "$settings"; do
    [[ ! -L "$at" ]] || { why="$at is a link"; return 1; }
  done
  for at in "$groups_root/$1" "$folder"; do
    [[ -e "$at" ]] || continue
    [[ -d "$at" ]] || { why="$at is not a folder"; return 1; }
    [[ -x "$at" ]] || { why="$at cannot be entered"; return 1; }
  done
  # Your own ~/.claude can be the link, or the way to all groups: then none is on the way here.
  if [[ "$folder" -ef "$HOME/.claude" || "$settings" -ef "$HOME/.claude/settings.json" ]]; then
    why="its settings are your own, in $HOME/.claude"; return 1
  fi
  if [[ ! -e "$settings" ]]; then
    perms="$(_perms_new)"
    printf '{}\n' > "$scratch/old"
    return
  fi
  there=1
  _proj_read "$settings" "$scratch/old" "$max_bytes" || rc=$?
  # shellcheck disable=SC2154  # _proj_perms: project-files.sh sets it
  case "$rc" in
    0) perms="$_proj_perms" ;;
    2) why="settings.json is larger than 1 MiB"; return 1 ;;
    *) why="settings.json is not a regular file that can be read"; return 1 ;;
  esac
}

# still_so: whether settings.json is what load() read, or is still not there.
still_so() {
  if (( there )); then
    _proj_read "$settings" "$scratch/now" "$max_bytes" && cmp -s "$scratch/old" "$scratch/now"
  else
    [[ ! -e "$settings" && ! -L "$settings" ]]
  fi
}

# rewrite <add|strip>: settings.json with the fix, or without. Beside that nothing in it may
# be another: the old and the new one are compared without the fix. What a container writes
# between the last look at the file and the rename, some hundredths of a second, is lost.
rewrite() {
  local before after
  fix_jq "$1" "$scratch/old" > "$scratch/new" \
    && before="$(fix_jq bare "$scratch/old" -S)" && after="$(fix_jq bare "$scratch/new" -S)" \
    || { why="jq could not edit settings.json"; return 1; }
  [[ "$before" == "$after" ]] || { why="the edit would change more than the hook"; return 1; }
  still_so || { why="settings.json was changed meanwhile; run this again"; return 1; }
  [[ -d "$folder" ]] || mkdir "$folder" 2>/dev/null || { why="$folder cannot be made"; return 1; }
  _proj_write "$scratch/new" "$settings" "$perms" || { why="settings.json cannot be written"; return 1; }
}

# ── The commands ─────────────────────────────────────────────────────────────

# is_group <name>: whether this home has such a group; says so where not.
is_group() {
  ( validate_group_name "$1" ) || return 1       # which exits
  [[ -d "$groups_root/$1" ]] && return 0
  error "there is no group \"$1\" (no folder $groups_root/$1). A group is made by its first launch."
  return 1
}

# say_of <group>: its line in the list.
say_of() {
  local text="not applied"
  if ! load "$1" || ! look "$scratch/old"; then
    text="unknown: $why"
  else
    case "$fix" in
      full) text="applied" ;;
      part) text="applied for $only only" ;;
    esac
    if [[ "$fix" != none && "$off" == true ]]; then text+=", but off: disableAllHooks is set"; fi
    if [[ "$other" == true ]]; then text+=" (has another PermissionRequest hook)"; fi
  fi
  printf '%s' "$(_ac_term "$text")"
  [[ "$text" != unknown:* ]]
}

# own_settings: a word about your own settings, where the fix would count outside containers.
own_settings() {
  local own="$HOME/.claude/settings.json"
  [[ -e "$own" ]] || return 0
  why="it is not a file that can be read"
  if [[ ! -f "$own" ]] || ! cat -- "$own" > "$scratch/own" 2>/dev/null || ! look "$scratch/own"; then
    printf 'NOTE: your own %s could not be looked at: %s\n' "$own" "$why" >&2
  elif [[ "$fix" != none ]]; then
    printf 'WARNING: your own %s has the fix, so Claude Code\n' "$own" >&2
    printf '         approves everything outside containers too, and a group made with from:host gets\n' >&2
    printf '         it as well. This script does not change that file: take the hook out by hand.\n' >&2
  fi
}

cmd_status() {
  local at name text width=5 rc=0
  local -a names=() rows=()
  if (( $# > 0 )); then
    for name in "$@"; do
      if is_group "$name"; then names+=("$name"); else rc=1; fi
    done
  else
    for at in "$groups_root"/*/; do
      at="${at%/}" name="${at##*/}"
      if [[ -d "$at" ]] && ( validate_group_name "$name" ) 2>/dev/null; then names+=("$name"); fi
    done
    (( ${#names[@]} > 0 )) || printf 'No container groups yet (%s is empty or absent).\n' "$groups_root"
  fi
  for name in ${names[@]+"${names[@]}"}; do
    text="$(say_of "$name")" || rc=1
    rows+=("$text")
    (( ${#name} <= width )) || width=${#name}
  done
  if (( ${#names[@]} > 0 )); then
    printf '%-*s   %s\n' "$width" GROUP FIX
    for at in "${!names[@]}"; do printf '%-*s   %s\n' "$width" "${names[at]}" "${rows[at]}"; done
  fi
  own_settings
  return "$rc"
}

# say_off <group>: that the fix does nothing there, where all hooks are turned off.
say_off() {
  [[ "$off" != true ]] || printf 'NOTE: group %s has disableAllHooks set in its settings.json, so no hook runs there, this one included.\n' "$1"
}

# change <apply|revoke> <group>
change() {
  is_group "$2" || return 1
  if ! load "$2" || ! look "$scratch/old"; then
    error "group $2: $(_ac_term "$why"); nothing changed."; return 1
  fi
  if [[ "$1" == apply ]]; then
    if [[ "$fix" == full ]]; then
      printf 'Group %s already has the fix.\n' "$2"; say_off "$2"; return 0
    fi
    rewrite add || { error "group $2: $(_ac_term "$why"); nothing changed."; return 1; }
    printf 'Applied to group %s: Claude Code there now approves every permission request,\n' "$2"
    printf 'with or without --dangerously-skip-permissions. To undo: ./claude-permission-fix.sh revoke %s\n' "$2"
    say_off "$2"
  else
    if [[ "$fix" == none ]]; then
      printf 'Group %s does not have the fix; nothing changed.\n' "$2"; return 0
    fi
    rewrite strip || { error "group $2: $(_ac_term "$why"); nothing changed."; return 1; }
    printf 'Removed from group %s: Claude Code there asks for permission again.\n' "$2"
  fi
}

cmd_change() {   # <apply|revoke> <group>...
  local what="$1" name rc=0
  shift
  (( $# > 0 )) || { error "usage: ./claude-permission-fix.sh $what <group>..."; return 1; }
  for name in "$@"; do change "$what" "$name" || rc=1; done
  return "$rc"
}

# get_ready: jq, and a folder for what is read and made.
get_ready() {
  if ! command -v jq >/dev/null 2>&1; then
    error "this script needs jq, to change the settings of Claude Code without harm. Nothing was changed."
    printf '       Install it: brew install jq            (macOS)\n' >&2
    printf '                   sudo apt-get install jq    (Ubuntu, Debian, also in WSL)\n' >&2
    printf '                   sudo dnf install jq        (Fedora)\n' >&2
    printf '                   sudo zypper install jq     (openSUSE)\n' >&2
    exit 1
  fi
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/ai-permission-fix.XXXXXX")" && [[ -n "$scratch" ]] || { error "cannot make a temporary folder."; exit 1; }
  trap 'rm -rf -- "${scratch:?}"' EXIT
}

case "${1:-}" in
  status)       get_ready; shift; cmd_status "$@" ;;
  apply|revoke) get_ready; cmd_change "$@" ;;
  -h|--help|help|"") usage ;;
  *) error "unknown command: $(_ac_term "$1")"; usage >&2; exit 1 ;;
esac
