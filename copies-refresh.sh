#!/usr/bin/env bash
# copies-refresh.sh — brings a container's copies up to date before the prompt.
#
# With SANDBOX_COPIES a container works in a set of copies, its own, of the user's
# repositories. No container fetches in the originals any more, so a new copy is as old
# as the user's last fetch there, and one that is taken again as its last use.
# entrypoint.sh runs this in every mode, as the sandbox user, before the shell.
# AI_CONTAINER_COPIES holds the paths of the repositories in the container, one per
# line. Without it nothing is done and nothing is said. It never fails a start.
#
# ── WHAT MOVES ───────────────────────────────────────────────────────────────
# A copy that stands on its default branch is fetched, and that branch moves forward to
# the remote's: git's own fast-forward, all of it or nothing. One line says so, and one
# says why where it stays as it is. Where there is nothing new, nothing is said.
#   It stays where anything is unfinished, or an ignored file is in the way of a new one:
# git itself would put its own in that place without a word. And where git would stop
# halfway, with some files new and the branch where it was. It looks for files in the way
# before it writes the first one, but not for these three:
#   - a file it may not write. Launcher folders are read-only in the container, so a copy
#     whose remote changes .ai-containers stays where it is until a new one is made;
#   - a filter that fails: git-lfs is not in the image, or cannot get a file. So all new
#     files go through their filters once before git writes any;
#   - a submodule that is checked out. Its files would stay at the old commit, which
#     counts as a change, and that would hold the set back for good.
# A copy on another branch is somebody's work, and is not even fetched: a push with
# --force-with-lease goes by what was fetched last, and overwrites what nobody saw.
#
# ── HOW LONG ─────────────────────────────────────────────────────────────────
# The fetch is ended after 30 s, with all it started, and the part of a pack that it
# leaves goes too: git keeps that, and each launch would add one. The move has no limit,
# since one that is killed leaves a lock and half of its files, nor have the filters before
# it, of which git-lfs downloads. All repositories are worked on at once, so that one that
# hangs holds up no other.
#   Nobody answers before the prompt, so git runs in a session of its own, which has no
# terminal: ssh and whatever else asks there fails at once. A Ctrl-C does not reach it
# either. It comes here, ends what has written nothing yet, and waits for a move.
#
# ── WHAT IT RUNS ─────────────────────────────────────────────────────────────
# What the agent's own `git pull` would run, as the same user: the ssh command, the
# credential helpers and the filters that the settings name. An earlier agent of the set or
# of the group can have written some of these. It is less than git pull does: no hook, no
# monitor, and no tidying up that would go on after the prompt.
set -uo pipefail
unset CDPATH
shopt -s nullglob dotglob
exec </dev/null                    # nothing here may wait for the caller's input

[[ -n "${AI_CONTAINER_COPIES:-}" ]] || exit 0

LIMIT="${AI_CONTAINERS_COPIES_FETCH_LIMIT:-30}"            # seconds; a test knob
[[ "$LIMIT" =~ ^[1-9][0-9]{0,4}$ ]] || LIMIT=30
export GIT_TERMINAL_PROMPT=0

# ── Lines ────────────────────────────────────────────────────────────────────

# sandbox-common.sh is not in the image. This is its function, letter by letter
# (tests/test-copies-refresh.sh compares them).
_ac_term() {
  local LC_ALL=C s="$1"
  s="${s//[[:cntrl:]]/?}"; s="${s//$'\xc2'[$'\x80'-$'\x9f']/?}"
  s="${s//$'\xe2\x80'[$'\xaa'-$'\xae']/?}"; s="${s//$'\xe2\x81'[$'\xa6'-$'\xa9']/?}"
  printf '%s' "$s"
}
# For the repository at work: its name, how many commits it goes without, and where git's
# messages go.
NAME="" WITHOUT="" ERR=""
say() { printf 'COPIES: %s %s\n' "$NAME" "$1"; }
left() { say "was left as it is$WITHOUT: $1"; }
commits() { if (( $1 == 1 )); then printf '1%s commit' "${2:-}"; else printf '%s%s commits' "$1" "${2:-}"; fi; }     # <how many> [<" new">]
# reason: what the last command gave up at, from $ERR: the fatal: line, or the first error:.
# Where it was ssh that failed, git knows no more than that, and the line before says it. No
# password is shown.
reason() {
  local line last="" error=""
  while IFS= read -r line; do
    line="${line%$'\r'}"
    case "$line" in
      'fatal: Could not read from remote'*) last="${last:-$line}"; break ;;
      'fatal: '*) last="${line#fatal: }" error=""; break ;;
      'error: '*) error="${error:-${line#error: }}" ;;
      " 'git "*) [[ "$error" != *' try running' ]] || error+="$line" ;;      # the other half of that sentence
      ?*) last="$line" ;;
    esac
  done < "$ERR"
  last="${error:-$last}"
  [[ ! "$last" =~ ^(.*://)[^/@[:space:]]+@(.*)$ ]] || last="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
  _ac_term "${last:-git failed, and did not say why}"
}

# ── git ──────────────────────────────────────────────────────────────────────

FOLDER=""
GIT=(git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c maintenance.auto=false)

# apart <command>…: runs it in a session of its own, with this one's input, and what it
# says goes to $ERR and $ERR.out. JOB is the number of its first process while it runs, and
# GROUP that of the group which all it starts belongs to.
JOB="" GROUP=""
apart() {
  local rc
  setsid "$@" <&0 >"$ERR.out" 2>"$ERR" &
  JOB=$! GROUP=$!
  wait "$JOB"; rc=$?
  JOB=""
  return "$rc"
} 2>/dev/null                                              # bash has a word for a job that was killed
# g <git arguments>: sets GOT to what it says. All git goes this way, so that a Ctrl-C ends
# any that hangs, also one that reads a pipe somebody put in the place of a .gitignore.
GOT=""
g() {
  local rc
  apart "${GIT[@]}" -C "$FOLDER" "$@"; rc=$?
  GOT="$(<"$ERR.out")"
  return "$rc"
}
changes() { g status --porcelain --untracked-files=normal --ignore-submodules=none; }
# sweep: ends what is left of the last command, and removes what a fetch left half done:
# what lies there now and did not before. HAD holds that, after a word that says a fetch is
# on; else it is empty.
HAD=()
sweep() {
  local f h
  kill -KILL -- "-$GROUP"
  (( ${#HAD[@]} > 0 )) || return
  for f in "$FOLDER"/.git/objects/*/tmp_*; do
    for h in "${HAD[@]}"; do [[ "$f" != "$h" ]] || continue 2; done
    rm -f -- "$f"
  done
} 2>/dev/null
give_up() {
  trap '' TERM
  if [[ -n "$JOB" ]]; then { kill -TERM -- "-$JOB" "$JOB"; wait "$JOB"; } 2>/dev/null; sweep; fi
  exit
}

# ── One repository ───────────────────────────────────────────────────────────

# fetch <branch> <git arguments>: runs git with the time limit; 1 where that failed, which
# is said.
fetch() {
  local why rc
  HAD=(fetching "$FOLDER"/.git/objects/*/tmp_*)
  apart timeout -k 2 "$LIMIT" "${GIT[@]}" -C "$FOLDER" "${@:2}"; rc=$?
  (( rc == 0 )) || sweep
  HAD=()
  (( rc != 0 )) || return 0
  if (( rc == 124 || rc == 137 )); then why="was ended after $LIMIT s"; else why="failed ($(reason))"; fi
  g for-each-ref --format='%(committerdate:short)' "$1"
  left "the fetch $why; its last commit is of $GOT"
  return 1
}

# fits <commit>: whether git can go there without stopping halfway; 1 where not, which is
# said.
fits() {
  local -a list=() inside=() written=()
  local -A may=()
  local i path dir
  apart "${GIT[@]}" -C "$FOLDER" diff-tree -r -z --no-renames --ignore-submodules=none HEAD "$1" || { left "$(reason)"; return 1; }
  mapfile -t -d '' list < "$ERR.out"
  for (( i = 0; i < ${#list[@]}; i += 2 )); do             # ":<mode> <mode> <object> <object> <what>", path
    path="${list[i + 1]}"
    if [[ "${list[i]}" == :160000* ]]; then
      inside=("$FOLDER/$path"/*)
      (( ${#inside[@]} == 0 )) || { left "the submodule $(_ac_term "$path") changes with them"; return 1; }
    fi
    dir="$FOLDER/${path%"${path##*/}"}"; dir="${dir%/}"
    until [[ "$dir" == "$FOLDER" || ( -d "$dir" && ! -L "$dir" ) ]]; do dir="${dir%/*}"; done
    [[ -n "${may["$dir"]:-}" || -w "$dir" ]] || { left "$(_ac_term "$path") changes with them, and is read-only here"; return 1; }
    may["$dir"]=1
    [[ "${list[i]}" == *' D' ]] || written+=("$path")
  done
  (( ${#written[@]} > 0 )) || return 0
  # git archive writes files as a checkout does, through the filters that the new state
  # asks for, and here to nowhere.
  printf '%s\0' "${written[@]}" > "$ERR.paths"
  apart env GIT_LITERAL_PATHSPECS=1 xargs -0 "${GIT[@]}" -C "$FOLDER" archive --format=tar --output=/dev/null "$1" -- < "$ERR.paths" \
    || { left "$(reason)"; return 1; }
}

# move <commit> <branch's name>: where git refuses, it names what is in the way.
move() {
  local line first="" more=-1
  if g merge -q --ff-only --no-squash --no-autostash --no-overwrite-ignore "$1"; then
    say "was brought up to date: ${WITHOUT#, without } on $(_ac_term "$2")"
    # An index no younger than its files, by a second, says little to copy-judge.sh. It reads
    # them then, without their filters, and a set with one LFS file would never be free
    # again. git status looks once more and writes the index anew.
    sleep 1; changes
    return
  fi
  while IFS= read -r line; do
    [[ "$line" != $'\t'* ]] || { first="${first:-${line#$'\t'}}"; more=$(( more + 1 )); }
  done < "$ERR"
  if (( more > 0 )); then left "$(_ac_term "$first") and $more more are in the way"; return; fi
  if (( more == 0 )); then left "$(_ac_term "$first") is in the way"; return; fi
  line="$(reason)"
  if changes && [[ -z "$GOT" ]]; then left "$line"
  else say "stopped halfway to ${WITHOUT#, without }, which git status there shows: $line"; fi
}

refresh() {  # <folder>, in a shell of its own
  local branch default new count own f
  FOLDER="$1" NAME="$(_ac_term "${1##*/}")" ERR="$TMP/$BASHPID"
  export GIT_CEILING_DIRECTORIES="${1%/*}"                 # no repository around it is meant
  trap give_up TERM

  g symbolic-ref -q HEAD || [[ $? == 1 ]] || { left "$(reason)"; return; }
  branch="$GOT"
  g symbolic-ref -q refs/remotes/origin/HEAD; default="${GOT#refs/remotes/origin/}"
  [[ -n "$default" ]] || { left "its default branch is not known, which git remote set-head origin -a finds out"; return; }
  [[ -n "$branch" ]] || { left "it is on no branch"; return; }
  [[ "$branch" == "refs/heads/$default" ]] || { left "it is on $(_ac_term "${branch#refs/heads/}"), not on $(_ac_term "$default")"; return; }
  fetch "$branch" fetch -q --no-recurse-submodules origin || return

  g rev-parse -q --verify "refs/remotes/origin/$default^{commit}" || { left "origin has no branch $(_ac_term "$default") any more"; return; }
  new="$GOT"
  g rev-list --left-right --count "HEAD...$new" || { left "$(reason)"; return; }
  own="${GOT%%$'\t'*}" count="${GOT##*$'\t'}"
  (( count == 0 )) || WITHOUT=", without $(commits "$count" " new")"
  (( own == 0 )) || { left "$(_ac_term "$default") has $(commits "$own") not pushed"; return; }
  (( count > 0 )) || return

  for f in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD sequencer/todo BISECT_LOG; do
    [[ ! -e "$FOLDER/.git/$f" ]] || { left "a merge, a rebase or the like is half done"; return; }
  done
  changes || { left "$(reason)"; return; }
  [[ -z "$GOT" ]] || { left "it has changes that are not committed"; return; }
  # A partial clone got no files with the commits, and git would fetch them when it writes
  # them, without a limit.
  ! g config --get-regexp '^remote\..*\.promisor$' || fetch "$branch" diff-tree -r --numstat HEAD "$new" || return
  fits "$new" || return
  trap '' TERM                                             # from here on it is finished
  move "$new" "$default"
}

# ── All of them ──────────────────────────────────────────────────────────────

stop() {
  trap '' HUP INT TERM
  # shellcheck disable=SC2046  # numbers, and none is no argument
  kill -TERM $(jobs -pr) 2>/dev/null
  wait
  exit 130
}
TMP="$(mktemp -d "${TMPDIR:-/tmp}/copies-refresh.XXXXXX")" || { printf 'COPIES: not brought up to date, since no temporary folder can be made\n'; exit 0; }
OWNER="$BASHPID"
trap '[[ "$BASHPID" != "$OWNER" ]] || rm -rf -- "${TMP:?}"' EXIT
trap stop HUP INT TERM
while IFS= read -r folder; do
  [[ "$folder" != /* ]] || refresh "${folder%/}" &
done <<< "$AI_CONTAINER_COPIES"
wait
exit 0
