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
# says why where it stays as it is. Where there is nothing new, nothing is said. Another
# branch or a tag that git could not fetch does not hold it back, but is said.
#   It stays where anything is unfinished, or an ignored file is in the way of a new one:
# git itself would put its own in that place without a word. And where git would stop
# halfway, with some files new and the branch where it was. It looks for files in the way
# before it writes the first one, but not for these three:
#   - a file it may not write. Launcher folders are read-only in the container, so a copy
#     whose remote changes .ai-containers stays where it is until a new one is made;
#   - a filter that fails: git-lfs is not in the image, or cannot get a file. So all new
#     files go through their filters once before git writes any;
#   - a submodule that is checked out. Its files would stay at the old commit, which
#     counts as a change, and that would hold the set back for good. So would what lies
#     already where a new one comes.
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
# either, nor does the SIGHUP of a terminal that is closed. They come here, end what has
# written nothing yet, and wait for a move; a line says which it was. So does one where the
# fetch or the filters take longer than 3 s.
#
# ── WHAT IT RUNS ─────────────────────────────────────────────────────────────
# What the agent's own `git pull` would run, as the same user: the ssh command, the
# credential helpers and the filters that the settings name. An earlier agent of the set or
# of the group can have written some of these. It is less than git pull does: no hook, no
# monitor, and no tidying up that would go on after the prompt. Variables that point git at
# another repository do not count: container.env can set them.
set -uo pipefail
unset CDPATH
shopt -s nullglob dotglob
exec </dev/null                    # nothing here may wait for the caller's input

[[ -n "${AI_CONTAINER_COPIES:-}" ]] || exit 0

# A test knob, in seconds. It comes from container.env as well, which whoever can commit to
# the project writes, so it only makes the time shorter.
LIMIT="${AI_CONTAINERS_COPIES_FETCH_LIMIT:-30}"
[[ "$LIMIT" =~ ^([1-9]|[12][0-9])$ ]] || LIMIT=30
# So can what points git at another repository than the one named.
unset GIT_CONFIG GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_NAMESPACE GIT_SHALLOW_FILE GIT_PREFIX GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
# The launcher sets the second to 0 where it attaches a repository read-only; move() needs
# git status to write the index.
export GIT_TERMINAL_PROMPT=0 GIT_OPTIONAL_LOCKS=1

# ── Lines ────────────────────────────────────────────────────────────────────

# sandbox-common.sh is not in the image. This is its function, letter by letter
# (tests/test-copies-refresh.sh compares them).
_ac_term() {
  local LC_ALL=C s="$1"
  s="${s//[[:cntrl:]]/?}"; s="${s//$'\xc2'[$'\x80'-$'\x9f']/?}"
  s="${s//$'\xe2\x80'[$'\xaa'-$'\xae']/?}"; s="${s//$'\xe2\x81'[$'\xa6'-$'\xa9']/?}"
  printf '%s' "$s"
}
# For the repository at work: its name, how many commits it goes without, what of the rest
# could not be fetched, and where git's messages go.
NAME="" WITHOUT="" PART="" ERR=""
say() { printf 'COPIES: %s %s\n' "$NAME" "$1"; }
tell() { say "$1$PART"; }                                  # the last word on a repository
left() { tell "was left as it is$WITHOUT: $1"; }
commits() { if (( $1 == 1 )); then printf '1%s commit' "${2:-}"; else printf '%s%s commits' "$1" "${2:-}"; fi; }     # <how many> [<" new">]
# reason: what the last command gave up at, from $ERR: the fatal: line, or the first error:,
# or the first branch or tag that was refused, as in " ! [rejected]  v1 -> v1  (why)".
# Where it was ssh that failed, git knows no more than that, and the line before says it. No
# password is shown.
reason() {
  local line last="" error=""
  local -a words=()
  while IFS= read -r line; do
    line="${line%$'\r'}"
    case "$line" in
      'fatal: Could not read from remote'*) last="${last:-$line}"; break ;;
      'fatal: '*) last="${line#fatal: }" error=""; break ;;
      'error: '*) error="${error:-${line#error: }}" ;;
      ' ! '*) read -ra words <<< "${line# ! }"; error="${error:-${words[*]}}" ;;
      " 'git "*) [[ "$error" != *' try running' ]] || error+="$line" ;;      # the other half of that sentence
      ?*) last="$line" ;;
    esac
  done < "$ERR"
  last="${error:-$last}"
  [[ ! "$last" =~ ^(.*://)[^/@[:space:]]+@(.*)$ ]] || last="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
  _ac_term "${last:-git failed, and did not say why}"
}

# ── Waiting ──────────────────────────────────────────────────────────────────
#
# bash does not wait dependably where a signal can come. One that takes it out of `wait` just
# as a child ends makes it forget that end: 5.1 and 5.2 then wait until some other child ends,
# the fetch, and 5.3 goes round without end. And 5.2 now and then cannot read the text of a
# trap that comes while it reads a $( ).
#   So the shells of the repositories have no trap and take no signal. Each reads its bell, a
# pipe: what it started rings there when it has ended, and so does the main shell at a
# Ctrl-C. The main shell alone has traps. It reads a bell too, where the others ring when
# they are done, and has no $( ) while a signal can come.
#   A bell only wakes, since `read` loses part of a ring that comes just as its second is
# over. That there was a Ctrl-C, or that a shell is done, is told by a file, made before the
# ring: $TMP/stop and $TMP/<number>.over. And whether a process has ended the system is
# asked, not bash, once a second, in case nobody could ring.

BELL="" MAIN=""                    # where this shell reads its own bell, and the main shell's
# bell: makes one, and opens it as BELL.
bell() { mkfifo "$TMP/bell" && exec {BELL}<>"$TMP/bell" && rm -f "$TMP/bell"; }
# heard: waits for a ring, a second at most, and sets RING to what it said; 1 where none came.
RING=""
heard() {
  local rc
  RING=""
  read -r -t 1 RING <&"$BELL"; rc=$?
  (( rc == 0 )) || { RING=""; (( rc > 128 )) || sleep 1; return 1; }     # no pipe: not without end at full speed
}
# gone <number>: whether that is no child of this shell any more, or has ended. Its number
# may be somebody else's by then.
gone() {
  local s=""
  if [[ -r /proc/self/stat ]]; then
    { read -r s < "/proc/$1/stat"; } 2>/dev/null
    s="${s##*) }"                                          # <number> (<name>) <state> <parent> …
    [[ "$s" != [!ZX]" $BASHPID "* ]]
  else ! kill -0 "$1" 2>/dev/null; fi                      # a Mac, where only the tests run
}

# ── git ──────────────────────────────────────────────────────────────────────

FOLDER=""
GIT=(git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c maintenance.auto=false)

# apart <command>…: runs it in a session of its own, with this one's input, and what it
# says goes to $ERR and $ERR.out. LIMITED holds what limits its time. After 3 s it is said
# that this one is still at LONG. GROUP is the number of its first process, and of the group
# which all it starts belongs to; AT_WORK is set while it runs.
GROUP="" AT_WORK="" COUNT=0 LIMITED=() LONG=""
apart() {
  local seconds=0 quiet rc
  COUNT=$(( COUNT + 1 ))
  # shellcheck disable=SC2016  # expanded by sh
  { trap - TERM; exec setsid "${LIMITED[@]}" sh -c 'n="$1"; shift; "$@" 3>&-; rc=$?; echo "ended $n" >&3; exit "$rc"' \
      sh "$COUNT" "$@" 3>&"$BELL" {BELL}>&- {MAIN}>&- >"$ERR.out" 2>"$ERR"; } <&0 &
  GROUP=$! AT_WORK=1
  while :; do
    heard; quiet=$?
    [[ ! -e "$TMP/stop" ]] || told_to_stop
    if (( quiet == 0 )); then [[ "$RING" != "ended $COUNT" ]] || break
    elif gone "$GROUP"; then break                         # its time was up, and it with it
    else
      seconds=$(( seconds + 1 ))
      [[ "$seconds" != 3 || -z "$LONG" ]] || say "is still $LONG; Ctrl-C goes on without it"
    fi
  done
  wait "$GROUP"; rc=$?                                     # it has ended, and no signal comes here
  AT_WORK="" LONG=""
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
# sweep: removes what a fetch left half done: what lies there now and did not before. HAD
# holds that, after a word that says a fetch is on; else it is empty.
HAD=()
sweep() {
  local f h
  (( ${#HAD[@]} > 0 )) || return
  for f in "$FOLDER"/.git/objects/*/tmp_*; do
    for h in "${HAD[@]}"; do [[ "$f" != "$h" ]] || continue 2; done
    rm -f -- "$f"
  done
}

# ── A Ctrl-C ─────────────────────────────────────────────────────────────────

# told_to_stop: there was a Ctrl-C. A move is finished, which is said once, and anything else
# is given up.
MOVING=""
told_to_stop() {
  [[ "$MOVING" != said ]] || return 0
  [[ -z "$MOVING" ]] || { MOVING=said; say "is being brought up to date, which is finished first"; return 0; }
  [[ -z "$AT_WORK" ]] || end_group
  sweep
  say "was not brought up to date"
  over
}
# end_group: ends what runs. It is told more than once, since what has only just been started
# does not hear the first time, and after 2 s it is not asked any more.
end_group() {
  local i
  for (( i = 0; i < 40; i++ )); do
    ! gone "$GROUP" || break
    (( i % 5 != 0 )) || kill -TERM -- "-$GROUP" "$GROUP"
    sleep 0.05
  done
  gone "$GROUP" || kill -KILL "$GROUP"
  kill -KILL -- "-$GROUP"                                  # what did not want to end
} 2>/dev/null
# over: tells the main shell that this one is done, and ends it.
over() { : > "$ERR.over"; printf 'over\n' >&"$MAIN"; exit 0; }

# ── One repository ───────────────────────────────────────────────────────────

# fetch <default branch> <git arguments>: runs git with the time limit; 1 where that failed,
# which is said.
fetch() {
  local why rc
  HAD=(fetching "$FOLDER"/.git/objects/*/tmp_*)
  LIMITED=(timeout -k 2 "$LIMIT") LONG="being fetched"
  apart "${GIT[@]}" -C "$FOLDER" "${@:2}"; rc=$?
  LIMITED=()
  (( rc == 0 )) || { kill -KILL -- "-$GROUP" 2>/dev/null; sweep; }        # what did not want to end
  HAD=()
  (( rc != 0 )) || return 0
  if (( rc == 124 || rc == 137 )); then why="was ended after $LIMIT s"
  else
    why="$(reason)"
    [[ "$why" != "couldn't find remote ref refs/heads/$(_ac_term "$1")" ]] || { left "origin has no branch $(_ac_term "$1") any more"; return 1; }
    # With 1 git says that a branch or a tag could not be written, one that was moved on the
    # remote, say. The others are.
    if (( rc == 1 )) && arrived "$1"; then PART="; not all could be fetched: $why"; return 0; fi
    why="failed ($why)"
  fi
  g for-each-ref --format='%(committerdate:short)' "refs/heads/$1"
  left "the fetch $why; its last commit is of $GOT"
  return 1
}
# arrived <branch>: whether what the last fetch found of it on the remote is in its place.
arrived() {
  local line
  g rev-parse -q --verify "refs/remotes/origin/$1" || return 1
  while IFS= read -r line; do
    [[ "$line" != "$GOT"$'\t'*"branch '$1' of "* ]] || return 0
  done < "$FOLDER/.git/FETCH_HEAD"
  return 1
} 2>/dev/null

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
    elif [[ "${list[i]}" == :??????' 160000 '* ]]; then
      # A new one. git leaves what is there and is not its own, which would lie in it.
      g --literal-pathspecs ls-files --others -- "$path" || { left "$(reason)"; return 1; }
      [[ -z "$GOT" ]] || { left "$(_ac_term "$path") is in the way"; return 1; }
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
  LONG="getting its new files through their filters, such as git-lfs"
  apart env GIT_LITERAL_PATHSPECS=1 xargs -0 "${GIT[@]}" -C "$FOLDER" archive --format=tar --output=/dev/null "$1" -- < "$ERR.paths" \
    || { left "$(reason)"; return 1; }
}

# move <commit> <branch's name>: where git refuses, it names what is in the way.
move() {
  local line first="" more=-1
  if g merge -q --ff-only --no-squash --no-autostash --no-overwrite-ignore "$1"; then
    # An index no younger than its files, by a second, says little to copy-judge.sh. It reads
    # them then, without their filters, and a set with one LFS file would never be free
    # again. git status looks once more and writes the index anew. What it finds now came
    # with the move: a file not stored as .gitattributes says, or two names that are one here.
    line="was brought up to date: ${WITHOUT#, without } on $(_ac_term "$2")"
    sleep 1
    if changes && [[ -z "$GOT" ]]; then tell "$line"
    else tell "$line; but git status shows changes there now, so it counts as unfinished"; fi
    return
  fi
  while IFS= read -r line; do
    [[ "$line" != $'\t'* ]] || { first="${first:-${line#$'\t'}}"; more=$(( more + 1 )); }
  done < "$ERR"
  if (( more > 0 )); then left "$(_ac_term "$first") and $more more are in the way"; return; fi
  if (( more == 0 )); then left "$(_ac_term "$first") is in the way"; return; fi
  line="$(reason)"
  if changes && [[ -z "$GOT" ]]; then left "$line"
  else tell "stopped halfway to ${WITHOUT#, without }, which git status there shows: $line"; fi
}

refresh() {
  local branch default new count own f
  export GIT_CEILING_DIRECTORIES="${FOLDER%/*}"            # no repository around it is meant
  g symbolic-ref -q HEAD || [[ $? == 1 ]] || { left "$(reason)"; return; }
  branch="$GOT"
  g symbolic-ref -q refs/remotes/origin/HEAD; default="${GOT#refs/remotes/origin/}"
  [[ -n "$default" ]] || { left "its default branch is not known, which git remote set-head origin -a finds out"; return; }
  [[ -n "$branch" ]] || { left "it is on no branch"; return; }
  [[ "$branch" == "refs/heads/$default" ]] || { left "it is on $(_ac_term "${branch#refs/heads/}"), not on $(_ac_term "$default")"; return; }
  # The branch is asked for by name as well, beside what the settings say. Else a remote that
  # has given it another name would look like one with nothing new, for good.
  fetch "$default" -c "remote.origin.fetch=+refs/heads/$default:refs/remotes/origin/$default" fetch --no-recurse-submodules origin || return

  g rev-parse -q --verify "refs/remotes/origin/$default^{commit}" || { left "$(reason)"; return; }
  new="$GOT"
  g rev-list --left-right --count "HEAD...$new" || { left "$(reason)"; return; }
  own="${GOT%%$'\t'*}" count="${GOT##*$'\t'}"
  (( count == 0 )) || WITHOUT=", without $(commits "$count" " new")"
  (( own == 0 )) || { left "$(_ac_term "$default") has $(commits "$own") that origin's $(_ac_term "$default") does not have"; return; }
  (( count > 0 )) || { [[ -z "$PART" ]] || tell "has nothing new on $(_ac_term "$default")"; return; }

  for f in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD sequencer/todo BISECT_LOG; do
    [[ ! -e "$FOLDER/.git/$f" ]] || { left "a merge, a rebase or the like is half done"; return; }
  done
  changes || { left "$(reason)"; return; }
  [[ -z "$GOT" ]] || { left "it has changes that are not committed"; return; }
  # A partial clone got no files with the commits, and git would fetch them when it writes
  # them, without a limit.
  ! g config --get-regexp '^remote\..*\.promisor$' || fetch "$default" diff-tree -r --numstat HEAD "$new" || return
  fits "$new" || return
  MOVING=1                                                 # from here on it is finished
  move "$new" "$default"
}

# ── All of them ──────────────────────────────────────────────────────────────

# stop: at a Ctrl-C, or when the terminal is closed.
STOPPED=""
stop() {
  local n
  trap '' HUP INT TERM
  STOPPED=1
  [[ ! -t 1 ]] || printf '\n'                              # the cursor stands behind ^C
  : > "$TMP/stop"
  for n in "${BELLS[@]}"; do printf 'stop\n' >&"$n"; done
  # The one that was started this very moment may not be noted yet.
  for n in "${!LEFT[@]}"; do [[ "${LEFT[n]}" != none ]] || { LEFT[n]="${!:-none}"; break; }; done
  until_over
  exit 130
}
# until_over: waits for the shells of the repositories. LEFT holds the number of each that is
# not known to be done, or none before it has one. One that was killed has left no file.
LEFT=()
until_over() {
  local n quiet
  while (( ${#LEFT[@]} > 0 )); do
    heard; quiet=$?
    for n in "${!LEFT[@]}"; do
      [[ -e "$TMP/$n.over" ]] || { (( quiet != 0 )) && gone "${LEFT[n]}"; } || continue
      unset "LEFT[$n]"; NAME="${NAMES[n]}"
      [[ -z "$STOPPED" || -e "$TMP/$n.over" ]] || say "was not brought up to date"
    done
  done
}

cannot() { printf 'COPIES: not brought up to date, since no %s can be made\n' "$1"; exit 0; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/copies-refresh.XXXXXX")" || cannot "temporary folder"
OWNER="$BASHPID"
trap '[[ "$BASHPID" != "$OWNER" ]] || rm -rf -- "${TMP:?}"' EXIT
FOLDERS=() NAMES=() BELLS=()
declare -A SEEN=()
while IFS= read -r folder; do
  while [[ "$folder" == */ ]]; do folder="${folder%/}"; done
  [[ "$folder" == /* && -z "${SEEN["$folder"]:-}" ]] || continue
  bell || cannot pipe
  SEEN["$folder"]=1 FOLDERS+=("$folder") NAMES+=("$(_ac_term "${folder##*/}")") BELLS+=("$BELL")
done <<< "$AI_CONTAINER_COPIES"
bell || cannot pipe
MAIN="$BELL"

# From here on a signal can come, so there is no $( ), and nothing of this file is left to read.
main() {
  local n b
  for n in "${!FOLDERS[@]}"; do LEFT[n]=none; done         # until it has a number
  trap stop HUP INT TERM
  for n in "${!FOLDERS[@]}"; do
    { trap '' HUP INT TERM
      BELL="${BELLS[n]}" FOLDER="${FOLDERS[n]}" NAME="${NAMES[n]}" ERR="$TMP/$n"
      for b in "${BELLS[@]}"; do [[ "$b" == "$BELL" ]] || exec {b}>&-; done
      refresh; over; } &
    LEFT[n]=$!
  done
  until_over
  exit 0
}
main
