#!/usr/bin/env bash
# copy-wall.sh — runs a program that can write nowhere but where it is told to.
#
# copy-make.sh makes a copy of a repository on the host, and reads folders that an agent
# may have written. It is careful with them; this is for the fault that is left all the
# same. Inside the wall the script and every program it starts, git's filters among them,
#   - can write, change modes and times, and delete in the folders named with --write, which
#     are there already, and in a temporary folder of their own (TMPDIR), and nowhere else;
#   - have no network, neither to other machines nor to this one, and reach no socket of
#     the user's: docker's, an ssh or gpg agent's, a terminal multiplexer's;
#   - can signal nothing outside, and neither read nor write a terminal;
# That is the promise: writing, and the network. Reading is another matter. What HIDDEN names
# is closed, and of the caller's variables only those go in that ADMITTED names: a help, not a
# protection. Programs inside cannot read the usual places of keys by the usual ways; do not
# count on it. All else that the user may read they can read; on Linux a single file that is
# closed opens again where its owner puts another in its place meanwhile, as programs do that
# save one; and on a Mac there are ways to learn the names of what is closed (fsgetpath).
# What it cannot do besides: inside, one program can take over another, the one that ends them
# all among them (by its memory in /proc, on some systems): they are of one user, and the wall
# is around all of them. On Linux a named pipe that somebody has in the home can be written
# into, since that is no writing to the disk. On a Mac ps does not start inside, for it would
# start outside the wall, and show what the user's other programs were started with, tokens
# among it.
#   On a Mac nothing bounds the memory of what runs inside, as the container does on Linux
# (REPO_HELPER_MEMORY). The sum that ps tells does not do for that: it counts what git has
# mapped of its packs, once for each process that reads them. A good copy of 7.5 GB came to
# 4.2 GB so; of 1.5 GB in another one 260 MB were the processes' own.
#   copy-make.sh ends by itself after SANDBOX_COPIES_MINUTES, 60 where nothing is set. A loop of
# its that forgets to look at the clock is ended from outside, five minutes later. Without the
# wall (SANDBOX_COPIES_WALL=off, or a machine that can have none) nobody does that.
#   Where whoever started it is ended by SIGKILL, its temporary folder stays (copy-wall.* in
# TMPDIR), with what the program said and had in its own; none of the caller's variables. On a
# Mac what the program left running can go on for some seconds then, or for as long as it
# likes, inside the wall. Nobody is left to say so: copies_ensure() reckons with it.
#
# ── HOW ──────────────────────────────────────────────────────────────────────
# macOS: sandbox-exec, with a profile that denies everything and allows what is needed.
# One that allows everything but writing would leave launchd and other services to ask.
#
# Linux: a container without network and capabilities. The host's own folders are mounted
# read-only at their own paths, so bash, git and git-lfs are the host's, and the image only
# has to be there. An ordinary user has nothing else that will do: Ubuntu has shut user
# namespaces since 24.04 (unshare, bwrap), and Landlock knows no modes and no times. Docker is
# there, since a launch needs it. Two things a container does not do by itself:
#   - a socket is reached through a read-only mount as well, and Docker Desktop's own lies
#     in the home. So a filter refuses every system call that has to do with one;
#   - what is mounted below a read-only mount stays writable, unless docker is told
#     (bind-recursive, from Docker 25 on).
#
# ── THE TWO SIDES ────────────────────────────────────────────────────────────
# This file runs on both. Outside it builds the wall and starts itself inside. Inside it asks
# whether the wall holds, says so, and waits: the program starts only once it is told to go.
# Before it is told, whoever is outside notes that it is, and from then on status 125,
# "there is no wall here", is out of the question, whatever comes back or does not. For that
# status has the library start the program again without the wall, and what runs inside may be
# anybody's: it can write over all that it can reach, end what runs beside it, and end with
# any status. So nothing that comes from inside after that is asked for what happened.
#   Nor is 125 for a wall that cannot be put up at the moment: a docker that does not answer,
# a disk that is full. Whoever can make a machine slow could else take the wall away.
#   What the program says goes on to a terminal, so it is shortened, and without the
# characters that a terminal obeys.
#   Two pipes, whose names are gone before the program starts, and of which it gets no end.
# One leads out, for "it holds" and "all is over". One leads inside, open for writing outside
# alone. What comes through it: the caller's variables, which docker would keep on its disk;
# the word to go; and the names of signals, which the program gets, while whoever waits
# outside goes on waiting. Its end says that nobody is left outside, however that came about:
# then all that is inside is killed at once, for nobody would know that something still
# writes. So it is where whoever listens to it inside is gone. On Linux somebody outside
# listens as well, and has docker end the container: a program can open for writing, by /proc,
# what another one of the same user has open for reading, and so keep a pipe from ever ending.
#
# ── WHO ELSE COUNTS ON IT ────────────────────────────────────────────────────
# copies-lib.sh starts it, and its process stands on record as the one that makes the copy.
# On Linux the container carries the labels it is given, and the library asks docker for
# those as well: a container can live for a moment longer than whoever started it.
set -uo pipefail
unset CDPATH
# LC_ALL=C stands before each read here: in a UTF-8 language bash before 5.3 reads on after a
# lead byte without its rest, and takes the end of the line or the record with it.

# Closed for reading: in the home, what logs in somewhere or tells what was typed. One hole
# in copy-make.sh is enough to bring a file into a copy, and a container with network has the
# copy next. None of it is needed to make one. A help, no more: see above.
HIDDEN=(.ssh .aws .gnupg .azure .kube .docker .netrc .git-credentials .password-store .npmrc .pypirc .vault-token
  .pgpass .my.cnf .terraform.d .m2/settings.xml .gradle/gradle.properties .config/rclone .config/containers .config/sops .config/op
  .config/git/credentials .config/gh .config/glab-cli .config/gcloud .config/github-copilot .cargo/credentials .cargo/credentials.toml
  .local/share/keyrings .local/share/kwalletd .pki
  .bash_history .zsh_history .zsh_sessions .local/share/fish .python_history .node_repl_history .psql_history .mysql_history .lesshst .viminfo .local/share/atuin
  .claude .claude.json .codex .copilot .gemini .cursor .config/Code .config/Cursor .ai-containers
  .mozilla .thunderbird .config/google-chrome .config/chromium .config/BraveSoftware .config/microsoft-edge .config/vivaldi snap/firefox snap/chromium
  Library/Preferences/rclone Library/Keychains "Library/Application Support" Library/Cookies Library/Safari Library/Mail Library/Messages Library/Containers "Library/Group Containers")

# The caller's variables that go in, names or their beginnings: what is closed above is often
# in a variable as well (GITHUB_TOKEN, what sandbox.local.env sets). git's settings by number
# go in without those that can hold a login: see vars_in().
ADMITTED=' PATH HOME USER LOGNAME SHELL LANG LC_* TERM TZ XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME
  GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_NOSYSTEM GIT_LFS_SKIP_SMUDGE GIT_ATTR_NOSYSTEM DEVELOPER_DIR SANDBOX_COPIES_MINUTES '

# ── Inside ───────────────────────────────────────────────────────────────────
# copy-wall.sh --inside <3, or the pipe that leads out> <word> <two processes outside, or -> <folder that may not be written to>… -- <program> [<argument>…]
if [[ "${1:-}" == --inside ]]; then
  no() { printf '%s\n' "$1" >&2; exit 125; }
  say="$2" word="$3" outside="$4" closed=() own="${TMPDIR:?}" vars="" line="" over=1
  shift 4
  while [[ "$1" != -- ]]; do closed+=("$1"); shift; done
  shift
  { : > "$own/probe" && rm -f -- "${own:?}/probe"; } 2>/dev/null || no "the temporary folder cannot be written to inside"
  # The first of them is empty, and goes with all that is in it, so there it is tried.
  if ( : > "${closed[0]}/probe" ) 2>/dev/null || [[ ! -d "${closed[0]}" || -e "${closed[0]}/probe" ]]; then no "it does not keep a program from writing elsewhere"; fi
  for folder in "${closed[@]}"; do
    [[ -d "$folder" ]] || no "$folder is not to be seen inside"
    [[ ! -w "$folder" ]] || no "it does not keep a program from writing to $folder"
  done
  # What is done at the end on a Mac rests on this: that signals do not get out.
  # refused <number>: whether there is such a process, and it is out of reach. One that is gone
  # does not answer either, and says nothing of a wall.
  refused() {
    local said
    [[ "$1" =~ ^[1-9][0-9]{0,9}$ ]] && (( $1 > 1 )) || return 1
    ! said="$(LC_ALL=C; { kill -0 "$1"; } 2>&1)" && [[ "$said" == *' - Operation not permitted' ]]
  }
  # numbers: those of all processes that a signal gets to, but for the ones that ask. One that
  # has ended and that nobody has asked about yet answers everybody, through any wall: it gets
  # a z behind it. It is told by having no group any more (3 is ESRCH).
  #   On a busy Mac there is a new one of these all the time, of programs that have nothing to do with
  # this. But the wall does not let anybody ask what a process outside is (its process-info), and
  # says it of one from in here, also of one that has ended. So an ended one of which the system may
  # not speak (1 is EPERM) is a stranger's, and is left out: where the system does tell of one from in
  # here, which is tried each time with a child that ends at once, and is waited for before the others
  # are asked. No program of a Mac says that of one that has ended, but its call proc_info does (336;
  # 2 asks for one process, 13 for its short record, 1 for ended ones too).
  numbers() {
    /usr/bin/perl -e 'my $by = getppid; $by = 0 if $by == $ARGV[0];
      sub told { my $said = "\0" x 64; my $n = eval { syscall(336, 2, $_[0] + 0, 13, 1, $said, 64) }; defined $n && $n > 0 }
      my ($asked, $kid) = (0, fork);
      exit 0 if defined $kid && !$kid;
      if ($kid) {
        for (1 .. 200) { last if $asked = getpgrp($kid) < 0 && $! == 3; select undef, undef, undef, 0.005 }
        $asked &&= told($kid);
        waitpid $kid, 0;
      }
      for (2 .. 99999) {
        next if $_ == $$ || $_ == $by || !kill(0, $_);
        if (getpgrp($_) >= 0 || $! != 3) { print "$_ "; next }
        print $_, "z " unless $asked && !told($_) && $! == 1;
      }' "$$" \
      || for (( p = 2; p < 100000; p++ )); do (( p == BASHPID )) || ! kill -0 "$p" || printf '%s ' "$p"; done
  }
  # shut_in: whether whoever started this is out of reach, and of all processes only this answers.
  shut_in() {
    local n all=""
    for n in $(numbers 2>/dev/null); do [[ "$n" == *z ]] || all+="$n "; done
    refused "$PPID" && [[ "$all" == "$$ " ]]
  }
  [[ "$say" != 3 ]] || shut_in || no "it does not keep a program from ending others"
  git --version >/dev/null 2>&1 || no "git does not start inside"
  # What is shown has to be what was looked at outside: a link can have taken its place before docker
  # went there. The wall's own folder is the first in that list, and says whether these numbers are
  # the same in here at all. See noted().
  if [[ "$say" != 3 ]]; then
    [[ -s "${own%/own}/seen" ]] || no "there is no list of what was looked at outside"
    numbers_hold=""
    while LC_ALL=C IFS= read -r -d '' line; do
      kind="${line%% *}" line="${line#* }" same=""
      [[ "$(stat -L -c %d:%i -- "${line#* }" 2>/dev/null)" != "${line%% *}" ]] || same=1
      case "$kind$same" in
        own1) numbers_hold=1 ;;
        own|work1|beside1) ;;
        work) [[ -z "$numbers_hold" ]] || no "what is to be copied is another folder than a moment ago$( [[ "$(uname -r)" != *icrosoft* ]] || printf ' (if it stays so with Docker Desktop, restart that: it can still show what a link led to that was there before)' )" ;;
        *) no "what is shown beside it is not what it was" ;;
      esac
    done < "${own%/own}/seen"
    line=""
  fi

  # Open for both, since to open a pipe that nobody reads any more would not come to an end.
  # A read-only mount does not keep anybody from writing into one.
  [[ "$say" == 3 ]] || { exec 3<>"$say"; } 2>/dev/null || no "the pipe that leads out cannot be opened inside"
  exec {out}>&3 3>&-
  printf '%s\n' "$word" >&"$out" || no "nothing can be said to whoever waits outside"
  # A signal that came too early can stand before all this. It is sent again.
  while LC_ALL=C IFS= read -r -t 60 line && [[ "$line" != "go $word" ]]; do
    [[ "$line" == "vars $word" ]] || continue
    while LC_ALL=C IFS= read -r -t 60 line && [[ "$line" != "$word" ]]; do vars+="$line"$'\n'; done
  done
  [[ "$line" == "go $word" ]] || { printf 'over %s\n' "$word" >&"$out"; exit 125; }
  exec {life}<&0 </dev/null
  # Any of the caller's variables can have a name that is used here.
  run() { eval "$vars" 2>/dev/null; export TMPDIR="$1"; shift; exec "$@"; }
  # In a process group of its own, which a signal goes to as a Ctrl-C goes to that of the
  # terminal: a shell that waits for a program of its own does not listen until that ends.
  # On a busy Mac bash cannot always give it one.
  set -m
  { run "$own" "$@" 2>&"$words" {words}>&- {life}<&- {out}>&- & } {words}>&2 2>/dev/null
  program=$!
  set +m
  end() { kill "-$1" -- "-$program" || kill "-$1" "$program"; }
  # Told to end, or left alone. In a process of its own, since bash can wait for a program
  # or for a pipe, not for both. It is told again every two seconds, by TERM: bash 5.2 loses a
  # signal that comes while it reads a command substitution, and SIGINT can be one that was
  # ignored from the start, which no bash can change. After half a minute, or a second word
  # from outside, there is no more asking.
  ( exec {out}>&-
    more=""
    if LC_ALL=C read -r signal <&"$life"; then
      for (( i = 0; i < 15; i++ )); do
        end "$signal"; signal=TERM
        rc=0 part=""; LC_ALL=C IFS= read -r -t 2 part <&"$life" || rc=$?
        more+="$part"                                          # see heard()
        (( rc != 1 )) && [[ "$rc" != 0 || "$more" != KILL ]] || break
        (( rc != 0 )) || more=""
      done
    fi
    end KILL ) >/dev/null 2>&1 &
  watch=$!
  exec {life}<&-
  who=""
  wait -n -p who "$program" "$watch" 2>/dev/null; rc=$?
  exec 2>/dev/null
  [[ "$who" == "$program" ]] || { end KILL; wait "$program"; rc=137; }
  [[ "$who" == "$watch" ]] || { kill -KILL "$watch"; wait "$watch"; }
  # What it left running: a container ends with this process, and a Mac's wall does not. A
  # program that made a session of its own would read on in a copy that a container has by
  # then. So all is over only where three times in a row nobody answers. A number that did and
  # is gone is somebody who is left: one that forks all the time is never met twice. So is one
  # that has just ended; one that had by the time before is not, and it can be anybody's.
  #   This is the one place that ends processes by their number alone, and without a wall
  # around it those would be all that the user has. So it is only there where Apple's
  # sandbox-exec is at its place, and right before each round two processes that are known to
  # be outside, one of them started for nothing else, have to be there and out of reach. Nor
  # is anybody ended where more answer than a copy can have.
  why=""
  if [[ "$say" == 3 && "$(/usr/bin/uname -s 2>/dev/null)" == Darwin && -x /usr/bin/sandbox-exec ]]; then
    # sweep <one outside> <another> <what ends them>…: 1 and a reason in why where not all is
    # over. The test has it print them instead.
    sweep() {
      local one="$1" two="$2" round p all quiet=0 ended="" before new
      local -a whom=()
      shift 2
      for (( round = 0; round < 60; round++ )); do
        all=" $(numbers)" whom=() before="$ended" ended=" " new=""
        [[ "$all" == *" $$ "* ]] || { why="nobody can be asked"; return 1; }
        for p in $all; do
          if [[ "$p" == *z ]]; then ended+="$p "; [[ "$before" == *" $p "* ]] || new=1; continue; fi
          [[ "$p" =~ ^[1-9][0-9]{0,9}$ ]] && (( p > 1 && p != $$ && p != BASHPID )) || continue
          whom+=("$p")
        done
        if (( ${#whom[@]} == 0 )); then
          [[ -z "$new" ]] || quiet=-1
          (( ++quiet < 3 )) || return 0
          continue
        fi
        quiet=0
        (( ${#whom[@]} <= 100 )) || { why="${#whom[@]} processes answer, more than a copy can have"; return 1; }
        [[ "$one" != "$two" ]] && refused "$one" && refused "$two" || { why="two processes outside have to be there, and out of reach"; return 1; }
        "$@" "${whom[@]}"
        sleep 0.05
      done
      if (( ${#whom[@]} > 0 )); then why="these do not end: ${whom[*]}"; else why="there are new ones all the time"; fi
      return 1
    }
    sweep "${outside%% *}" "${outside##* }" kill -KILL || over=""
  fi
  rm -rf -- "${own:?}"/* || { chmod -R u+rwX "$own"; rm -rf -- "${own:?}"/*; }
  if [[ -n "$over" ]]; then printf 'over %s\n' "$word" >&"$out"; else printf 'left %s %s\n' "$word" "$why" >&"$out"; fi
  # That one is docker's own. The other one is told outside.
  (( rc != 125 )) || rc=126
  exit "$rc"
fi

# ── Outside ──────────────────────────────────────────────────────────────────

usage() {
  cat <<'USAGE'
Usage: copy-wall.sh --from <folder> --write <path>… [--hide <folder>] [--label <label>]… -- <program> [<argument>…]
       copy-wall.sh … --script <name>.sh [--here-id '<n> <n>'] -- [<argument>…]

Runs the program so that it can write only to each <path>, a folder that is there and no
link, and to a temporary folder of its own, and has no network. All paths are absolute.

  --from <folder>  what it reads, and what may not have a say here: no program is taken
                   from in there
  --hide <folder>  closed for the usual ways of reading, as the usual places of keys are, but
                   for what is named by the others: a help, not to be counted on
  --label <label>  for the container, on Linux
  --script <name>  the program is this script, which stands beside this one, and is taken out of that
                   folder as this one is: see RUN
  --here-id '<n> <n>'  the device and inode of the folder that this one stands in, from whoever has
                   held it for longer. Another one: nothing is started

Exit status: the program's, but
             1    also where the wall cannot be put up now, where docker ended the
                  program, where that took too long (SANDBOX_COPIES_MINUTES and five
                  more), and for one that ended with 125 or 126 itself: ERROR: on stderr
             125  there can be no wall on this machine. Nothing was started, and stderr has
                  two lines: what is missing, and what to do about it
             126  something that it started may still be at work: ERROR: on stderr
What the program says is shortened to 200 lines, has no control characters, and "  | "
before each line.
USAGE
}
cannot() { printf '%s\n%s\n' "$1" "$2" >&2; exit 125; }     # <what is missing> <what to do>
later() { printf 'ERROR: there is no wall around the copying now: %s. %s\n' "$1" "${2:-Try again.}" >&2; exit 1; }

FROM="" HIDE="" WRITE=() LABELS=() SCRIPT="" ASKED_ID="" odd=""
while (( $# > 0 )); do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --from|--write|--hide|--label|--script|--here-id)
      (( $# > 1 )) || { odd=1; break; }
      case "$1" in
        --from) FROM="$2" ;; --hide) HIDE="$2" ;; --write) WRITE+=("$2") ;; --label) LABELS+=(--label "$2") ;;
        --script) SCRIPT="$2"; [[ "$2" =~ ^[a-z][a-z-]*\.sh$ ]] || odd=1 ;;
        *) ASKED_ID="$2"; [[ "$2" =~ ^[0-9]+\ [0-9]+$ ]] || odd=1 ;;
      esac
      shift 2 ;;
    --) shift; break ;;
    *) odd=1; break ;;
  esac
done
[[ -z "$odd" && ( -n "$SCRIPT" || $# -gt 0 ) ]] && (( ${#WRITE[@]} > 0 )) || odd=1
for path in "$FROM" "${HIDE:-/none}" "${WRITE[@]}"; do [[ "$path" == /?* && "$path/" != */../* ]] || odd=1; done
for path in "${WRITE[@]}"; do [[ -d "$path" && ! -L "${path%/}" ]] || odd=1; done

here=.; [[ "${BASH_SOURCE[0]}" != */* ]] || here="${BASH_SOURCE[0]%/*}"
# Its device and inode from here on. That is the lesser thing: whoever put another folder there before has
# had this very script run. Who has held it for longer says so with --here-id. The system's own
# stat, since the PATH is not looked through yet.
cd -P -- "$here/" || exit 1
here="$(pwd -P)" HERE_ID="$(command -p stat -c '%d %i' . 2>/dev/null || command -p stat -f '%d %i' . 2>/dev/null)"
# As copy-make.sh does it, which says why: no program and no temporary file from in there.
# Relative folders in the PATH lead nowhere from here on.
cd / || exit 1
apart() {  # <folder>, in a process of its own
  local way
  [[ "$1" == /* ]] && cd -P -- "$1" 2>/dev/null || return 1
  way="$PWD"
  while [[ -n "$way" ]]; do [[ -z "$FROM" || ! "$way" -ef "$FROM" ]] || return 1; way="${way%/*}"; done
}
( apart "${TMPDIR:-/tmp}" ) || TMPDIR=/tmp
PATH="$(set -f; IFS=: kept=""; for entry in $PATH; do ! ( apart "$entry" ) || kept+=":$entry"; done; printf '%s' "${kept#:}")"
export PATH
# Not OSTYPE, which bash takes from its caller's variables where it is set there.
SYSTEM="$(uname -s)"

# What it has to say of sandbox.env the launcher has said. This one runs on the host, so it is taken out of
# the folder that this script stands in, which has to be the one from whoever has held it for longer.
cd -P -- "$here/" && [[ -n "$HERE_ID" && "$(stat -c '%d %i' . 2>/dev/null || stat -f '%d %i' . 2>/dev/null)" == "$HERE_ID" && ( -n "$odd" || -z "$ASKED_ID" || "$ASKED_ID" == "$HERE_ID" ) ]] \
  || { printf 'ERROR: %s is another folder than the one this launch started from, or the system does not say which it is. See what stands there before you try again.\n' "${here//[[:cntrl:]]/?}" >&2; exit 1; }
# shellcheck source=SCRIPTDIR/sandbox-common.sh
source ./sandbox-common.sh 2>/dev/null
cd / || exit 1
[[ -z "$odd" ]] || { usage >&2; exit 2; }
shopt -s nullglob dotglob

# physical <path> <variable>: it as the system has it: without links, and on a Mac with the
# letters it is written with, which bash does not look at and the wall does. 1 where nothing
# is there. The limit is for links that somebody changes meanwhile: no system follows more than
# 40 (Linux; a Mac 32), and what is behind the last of them is a file that can be opened.
physical() {
  local -n _ph_out="$2"
  local _ph_at="$1" _ph_to _ph_name="" _ph_i
  for (( _ph_i = 0; _ph_i < 100; _ph_i++ )); do
    [[ ! -d "$_ph_at" ]] || break
    # Of a link not whether it leads somewhere: of many in a row Linux says now and then that there are
    # too many. Where one leads nowhere, or round, that shows further on.
    [[ -L "$_ph_at" || -e "$_ph_at" ]] || return 1
    _ph_name="/${_ph_at##*/}"
    if [[ -L "$_ph_at" ]]; then
      # -n, since a Mac's readlink puts no end of line behind a text that ends in one.
      _ph_to="$(readlink -n "$_ph_at" && printf .)"; _ph_to="${_ph_to%.}"
      [[ "$_ph_to" == /* ]] || _ph_to="${_ph_at%/*}/$_ph_to"
      _ph_at="$_ph_to" _ph_name=""
    else _ph_at="${_ph_at%/*}/"; fi
  done
  _ph_out="$(cd -P -- "$_ph_at" 2>/dev/null && if [[ "$SYSTEM" == Darwin ]]; then /bin/pwd -P; else pwd -P; fi && printf .)" || return 1
  _ph_out="${_ph_out%$'\n'.}"; _ph_out="${_ph_out%/}$_ph_name"; _ph_out="${_ph_out:-/}"
}
for i in "${!WRITE[@]}"; do physical "${WRITE[i]}" "WRITE[$i]" || { usage >&2; exit 2; }; done
# within <path> <folder>…: whether it is one of these or lies in one.
within() {
  local folder
  for folder in "${@:2}"; do [[ "$1" != "$folder" && "$1" != "$folder"/* ]] || return 0; done
  return 1
}

# ── What goes in, and what is closed ─────────────────────────────────────────

admitted() { [[ "$ADMITTED" == *[[:space:]]"$1"[[:space:]]* || "$1" == LC_* ]]; }     # <name>
# vars_in: the variables that go in, as bash reads them.
vars_in() {
  local name key value i n=0
  for name in $(compgen -e); do ! admitted "$name" || printf 'export %s=%q\n' "$name" "${!name}"; done
  [[ "${GIT_CONFIG_COUNT:-}" =~ ^[0-9]{1,4}$ ]] || return 0
  for (( i = 0; i < 10#$GIT_CONFIG_COUNT; i++ )); do
    key="GIT_CONFIG_KEY_$i" value="GIT_CONFIG_VALUE_$i"
    [[ -n "${!key:-}" ]] || continue
    case "${!key,,}" in http.*|credential.*|url.*) continue ;; esac
    printf 'export GIT_CONFIG_KEY_%s=%q GIT_CONFIG_VALUE_%s=%q\n' "$n" "${!key}" "$n" "${!value:-}"
    n=$(( n + 1 ))
  done
  printf 'export GIT_CONFIG_COUNT=%s\n' "$n"
}

# SHUT: the paths of HIDDEN and --hide that are there, without links. What the launcher has
# in its own folder is among them: what is set in there is in the variables by now.
SHUT=()
shut() { local real=""; ! physical "$1" real || [[ "$real" == / ]] || SHUT+=("$real"); }
for path in "${HIDDEN[@]}"; do
  shut "$HOME/$path"
  [[ "$path" != .config/* || "${XDG_CONFIG_HOME:-}" != /* ]] || shut "$XDG_CONFIG_HOME/${path#.config/}"
done
for path in sandbox.env sandbox.local.env container.env container.local.env; do shut "$here/$path"; done
[[ -z "$HIDE" ]] || shut "$HIDE"

# included: the files that the user's git configuration includes and that are closed, one a
# line. In a container such a file is not there, and git says nothing; on a Mac git gives up.
included() {
  local entry origin="" to real
  while LC_ALL=C IFS= read -r -d '' entry; do
    if [[ "$entry" == file:* ]]; then origin="${entry#file:}"; continue; fi
    to="${entry#*$'\n'}"
    case "$to" in \~/*) to="$HOME/${to:2}" ;; /*) ;; *) to="${origin%/*}/$to" ;; esac
    physical "$to" real && within "$real" ${SHUT[@]+"${SHUT[@]}"} || continue
    printf '%s\n' "$(_ac_term "$to")"
  done < <(git config --global --includes --show-origin -z --get-regexp '^include(if\..*)?\.path$' 2>/dev/null)
}

# unlisted <variable>: the user's own list of what git ignores, where it holds something and was not
# shown inside. git says nothing there, and what only that list names then counts as a file that is
# neither tracked nor ignored, which no copy has. Only a list that the user's own files of settings name,
# as in settings_files(): what an included one names can be an agent's word, and it would be printed. So of a
# list that comes by an include nothing is said. Whether it was shown the mounts of the last run tell
# (START), not what was asked for: a folder can be mounted in pieces, or go without. 1 where there is
# nothing to say.
unlisted() {
  local -n _un_out="$1"
  local file="" real="" one="" at best="" shown="" named="" mount='^type=(bind|tmpfs),("source=(.*)",)?"destination=(.*)",[^"]*$'
  # The later of these counts, as for git itself; git config --global would read one of the two alone.
  local -a own=(--file "${XDG_CONFIG_HOME:-$HOME/.config}/git/config" --file "$HOME/.gitconfig")
  [[ -z "${GIT_CONFIG_GLOBAL:-}" ]] || own=(--file "$GIT_CONFIG_GLOBAL")
  [[ -n "${GIT_CONFIG_NOSYSTEM:-}" ]] || own=(--system "" "${own[@]}")
  set -- "${own[@]}"
  while (( $# > 0 )); do
    one="$(cd / && GIT_DIR=/dev/null git config "$1" ${2:+"$2"} --no-includes --type=path --get core.excludesfile 2>/dev/null && printf .)" && file="${one%$'\n'.}" named=1
    shift 2
  done
  # Set to nothing it is no list, and not git's usual one either.
  [[ -n "$named" ]] || file="${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore"
  [[ "$file" == /* && -s "$file" ]] && physical "$file" real && [[ -f "$real" ]] || return 1
  if [[ "$SYSTEM" == Darwin ]]; then within "$real" ${SHUT[@]+"${SHUT[@]}"} || return 1
  else
    for one in ${START[@]+"${START[@]}"}; do
      [[ "$one" =~ $mount ]] || continue
      at="${BASH_REMATCH[4]//\"\"/\"}"
      within "$real" "$at" && (( ${#at} >= ${#best} )) || continue
      best="$at" shown=""
      [[ "${BASH_REMATCH[1]}" != bind || "${BASH_REMATCH[3]}" == "$OWN/nothing" ]] || shown=1
    done
    [[ -z "$shown" ]] || return 1
  fi
  _un_out="$file"
}

# ── The temporary folder, and the end ────────────────────────────────────────
# own/      the program's, and all of it that it can write to
# run/      what runs inside, taken out of the launcher's folder: see RUN
# closed/   empty; nothing.  an empty file, in the place of one that is closed
# life, said  the pipes, in and out
# out, err  what came from inside, passed on when it is over
# SENTRY is the pipe that a process lives by which does nothing but stand outside, on a Mac
# (OUTSIDE has its number, and this one's): see sweep().
# GO is set before the program is told to go, and nothing takes it back. OVER is set once
# nothing of it runs any more.
OWN="" CHILD="" LIFE="" STOP="" SIGNAL="" ENDS_AT=0 GO="" NET=0 LATE="" OVER="" LEFT="" BROKEN="" BOX="" GUARD="" SENTRY="" OUTSIDE=- VARS="" START=() WITHOUT=() CLOSED=()
# emptied <folder>: removes it with all that is in it. On a Mac from inside a wall of its own:
# something the program started can still be at work in there, and lead a removal astray.
emptied() {
  local in=()
  [[ ! -d "$1" || -L "$1" ]] || rmdir "$1" || {
    [[ "$SYSTEM" != Darwin ]] || in=(/usr/bin/sandbox-exec -D "OWN=$1" -p '(version 1)(allow default)(deny file-write*)(allow file-write* (subpath (param "OWN")))')
    ${in[@]+"${in[@]}"} /bin/rm -rf -- "$1" || { ${in[@]+"${in[@]}"} /bin/chmod -R u+rwX "$1"; ${in[@]+"${in[@]}"} /bin/rm -rf -- "$1"; }
  }
} </dev/null >/dev/null 2>&1
leave() {
  local i
  [[ "$BASHPID" == "$$" ]] || return
  trap '' INT TERM HUP
  [[ -z "$GUARD" ]] || printf 'over\n' >&"$GUARD"
  [[ -n "$OWN" ]] || return
  # More than once: where a signal ended this process, a mkdir or mkfifo of its own can still
  # be at it.
  for (( i = 0; i < 20; i++ )); do
    rm -f -- "${OWN:?}"/{life,said,out,err,jobs,nothing,seen,seccomp.json,closed/probe}
    # In there nothing from inside could write.
    [[ ! -d "$OWN/run" ]] || rm -rf -- "${OWN:?}/run"
    emptied "$OWN/own"
    rmdir "$OWN/closed"
    ! rmdir "$OWN" || break
    sleep 0.05
  done </dev/null >/dev/null 2>&1
}
MINUTES="${SANDBOX_COPIES_MINUTES:-60}"; [[ "$MINUTES" =~ ^[1-9][0-9]{0,3}$ ]] || MINUTES=60
stop() {  # <status> <signal>: passes it on inside; the second time there is no more asking
  local word="$2"
  if [[ -z "$STOP" ]]; then ENDS_AT=$(( SECONDS + 40 ))
  else word=KILL; (( ENDS_AT <= SECONDS + 5 )) || ENDS_AT=$(( SECONDS + 5 )); fi
  STOP="${STOP:-$1}" SIGNAL="$word"
  [[ -n "$LIFE" ]] || return
  trap '' PIPE
  { printf '%s\n' "$word" >&"$LIFE"; } 2>/dev/null           # nobody reads it once all is over
  trap - PIPE
}
trap leave EXIT
if [[ "$SYSTEM" == Darwin ]]; then
  [[ -x /usr/bin/sandbox-exec ]] || cannot "this macOS has no sandbox-exec" "Nothing can be done about that here."
  # Before ps is asked for anything, which does not start in a sandbox.
  [[ "$(/usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>&1)" != 'sandbox-exec: sandbox_apply: Operation not permitted' ]] \
    || cannot "this runs inside another sandbox, and macOS puts none into another" "Launch from a terminal of your own."
fi
# Not by mktemp: where a signal came before its answer, nobody would know what to remove.
base=""
physical "${TMPDIR:-/tmp}" base && [[ -d "$base" ]] || later "there is no folder for temporary files: $(_ac_term "${TMPDIR:-/tmp}")" "Name another one with TMPDIR."
OWN="${base%/}/copy-wall.$$.$SRANDOM"
mkdir -m 700 -- "$OWN" 2>/dev/null || { OWN=""; later "no temporary folder can be made in $(_ac_term "$base")" "Name another one with TMPDIR."; }
mkdir -m 700 "$OWN/own" "$OWN/closed" "$OWN/run" && : > "$OWN/nothing" && : > "$OWN/err" || later "nothing can be written in $(_ac_term "$base")" "Name another one with TMPDIR."

# RUN: what runs inside takes these files beside it, and this script and SCRIPT go with them. Nothing inside
# comes from the launcher's folder itself: see _ac_take. Whoever could put another one there would say what
# is copied, and whether this wall holds.
RUN=(sandbox-common.sh bash-floor.sh tools-lib.sh)
SELF="${BASH_SOURCE[0]##*/}"
odd="$(_ac_take "$here" "$HERE_ID" "$OWN/run" "$SELF" "${RUN[@]}" ${SCRIPT:+"$SCRIPT"})" \
  || later "what is to run inside cannot be taken. $(_ac_term "$odd")" "./sync-to-projects.sh puts the launcher's files back."
[[ -z "$SCRIPT" ]] || set -- "$BASH" "$OWN/run/$SCRIPT" "$@"

# ── macOS ────────────────────────────────────────────────────────────────────

# The two services are asked for a user's name and for the folders of the developer tools' git.
# Only files are cloned, one by one, as cp does it: a folder is cloned with all that is in it,
# and what is closed in there is not asked about. Of /dev only what gives nothing of
# anybody's: a terminal of the user's can be read by any program of his. What the user's other
# programs were started with, their variables among it, is kept away by two things together,
# neither of which does it alone: a list of what may be asked of the system, after a rule that
# denies all of it by name, and no word about processes outside. ps is setuid, and starts in
# no wall; copy-make.sh does without it there. Shared memory, queues and semaphores that
# somebody else made are out of reach; one of its own a program can make, which stays until
# the machine is started anew. A later rule counts before an earlier one.
wall_macos() {
  local i name path rules
  rules='(version 1)(deny default)
(allow file-read*)
(deny file-clone)(allow file-clone (vnode-type REGULAR-FILE))
(deny file-read-data file-write* (subpath "/dev"))
(allow file-read-data (literal "/dev") (literal "/dev/null") (literal "/dev/zero") (literal "/dev/random") (literal "/dev/urandom") (literal "/dev/dtracehelper") (literal "/dev/autofs_nowait"))
(allow file-write-data file-ioctl (literal "/dev/null"))
(allow file-read-data file-write-data (regex #"^/dev/fd(/[0-9]+)?$"))
(allow process-fork)(allow process-exec*)(allow signal (target same-sandbox))
(allow process-info* (target same-sandbox))(deny process-info* (target others))
(deny sysctl-read)
(allow sysctl-read (sysctl-name-prefix "hw.") (sysctl-name-prefix "machdep.cpu.") (sysctl-name "vm.loadavg")
  (sysctl-name "kern.osversion") (sysctl-name "kern.osrelease") (sysctl-name "kern.ostype") (sysctl-name "kern.osproductversion")
  (sysctl-name "kern.osvariant_status") (sysctl-name "kern.version") (sysctl-name "kern.hostname") (sysctl-name "kern.argmax")
  (sysctl-name "kern.ngroups") (sysctl-name "kern.maxfilesperproc") (sysctl-name "kern.maxproc") (sysctl-name "kern.secure_kernel")
  (sysctl-name "kern.usrstack64"))
(deny ipc-sysv*)
(allow mach-lookup (global-name "com.apple.system.opendirectoryd.libinfo") (global-name "com.apple.bsd.dirhelper"))'
  START=(/usr/bin/sandbox-exec -D "OWN=$OWN/own" -D "RUN=$OWN/run" -D "FROM=$FROM")
  for i in "${!SHUT[@]}"; do START+=(-D "SHUT$i=${SHUT[i]}"); rules+="(deny file-read* (subpath (param \"SHUT$i\")))"; done
  # What is copied lies in a folder that is closed: it is open then, but for what is closed in it
  # in turn. The way there can be gone, no more.
  if within "$FROM" ${SHUT[@]+"${SHUT[@]}"}; then
    rules+='(allow file-read* (subpath (param "FROM")))'
    for i in "${!SHUT[@]}"; do [[ "${SHUT[i]}" != "$FROM"/* ]] || rules+="(deny file-read* (subpath (param \"SHUT$i\")))"; done
  fi
  i=0
  for path in "$FROM" "$OWN/run" "${WRITE[@]}"; do
    while within "$path" ${SHUT[@]+"${SHUT[@]}"}; do
      START+=(-D "WAY$i=$path"); rules+="(allow file-read-metadata (literal (param \"WAY$i\")))"
      i=$(( i + 1 )) path="${path%/*}"
    done
  done
  rules+='(allow file-read* file-write* (subpath (param "OWN")))(deny file-write-unlink (literal (param "OWN")))'
  rules+='(allow file-read* (subpath (param "RUN")))'
  for i in "${!WRITE[@]}"; do
    START+=(-D "WRITE$i=${WRITE[i]}")
    # The folder itself stays, as a container's mount does.
    rules+="(allow file-read* file-write* (subpath (param \"WRITE$i\")))(deny file-write-unlink (literal (param \"WRITE$i\")))"
  done
  START+=(-p "$rules")
}

# ── Linux ────────────────────────────────────────────────────────────────────

# The calls that count as not there, beside what docker's own profile for AppArmor and the
# missing capabilities refuse: all that has to do with sockets, a pair of its own among them,
# from which a datagram goes to any socket that has a name; io_uring, which can do the same;
# and what could change mounts, or get at other processes and what they have open, in a user
# namespace of its own (268435456) or without one. clone3 cannot be looked into, and without
# it libraries take clone. The 32-bit calls of both processors are named with the others; a
# program for any third kind is ended at its first call. tests/test-copy-wall.sh reads the
# names here and tries each.
seccomp() {
  cat <<'JSON'
{ "defaultAction": "SCMP_ACT_ALLOW",
  "archMap": [ { "architecture": "SCMP_ARCH_X86_64", "subArchitectures": ["SCMP_ARCH_X86", "SCMP_ARCH_X32"] },
    { "architecture": "SCMP_ARCH_AARCH64", "subArchitectures": ["SCMP_ARCH_ARM"] } ],
  "syscalls": [ { "names": [
      "socket", "socketpair", "socketcall", "connect", "bind", "listen", "accept", "accept4", "sendto", "sendmsg",
      "sendmmsg", "recvfrom", "recvmsg", "recvmmsg", "io_uring_setup", "io_uring_enter", "io_uring_register",
      "unshare", "setns", "mount", "umount", "umount2", "move_mount", "open_tree", "fsopen", "fsconfig", "fsmount",
      "fspick", "mount_setattr", "pivot_root", "chroot", "ptrace", "process_vm_readv", "process_vm_writev",
      "pidfd_getfd", "bpf", "perf_event_open", "userfaultfd", "keyctl", "add_key", "request_key",
      "open_by_handle_at", "kexec_load", "kexec_file_load", "init_module", "finit_module", "delete_module",
      "personality", "clone3" ],
    "action": "SCMP_ACT_ERRNO", "errnoRet": 38 },
  { "names": ["clone"], "action": "SCMP_ACT_ERRNO", "errnoRet": 38,
    "args": [ { "index": 0, "value": 268435456, "valueTwo": 268435456, "op": "SCMP_CMP_MASKED_EQ" } ] } ] }
JSON
}
# windows: sets DRIVES, the folders that WSL has Windows' own drives at, /mnt/c and so on. In a home of
# Windows, which NTUSER.DAT tells, programs keep their logins in AppData. One that is itself what
# is copied gets no copy: on such a drive a folder answers to more names than can be covered.
WSL="" DRIVES=()
windows() {
  local line at real=""
  while LC_ALL=C IFS= read -r line; do
    LC_ALL=C read -r _ _ _ _ at _ <<< "$line"
    printf -v at '%b' "${at//\\/\\0}"                             # a space is \040 there
    # The first are parts of WSL's own, the others are named in again().
    case "$at" in /usr/*|/lib/*|/mnt/wsl/*|/mnt/wslg/*) ;; *) DRIVES+=("$at") ;; esac
  done < <(grep -E ' - (drvfs|virtiofs) |[ ,]aname=drvfs' /proc/self/mountinfo 2>/dev/null)
  [[ ! -e "$HOME/NTUSER.DAT" ]] || shut "$HOME/AppData"
  physical "$FROM" real && of_windows "$real" || return 0
  for at in "$real" "$real"/*/ "$real"/Users/*/; do
    at="${at%/}"
    # A link to one is not that one, nor what lies behind one that is called Users.
    [[ ! -L "$at" && -e "$at/NTUSER.DAT" && ( "$at" != "$real"/Users/* || ! -L "$real/Users" ) ]] || continue
    printf 'ERROR: %s has a file NTUSER.DAT, as a home folder of Windows has it, with the logins of its user. No copy is made of %s. If it is no such home, remove that file. Else put the repository into a folder of its own, and launch there\n' \
      "$(_ac_term "$at")" "$(_ac_term "$real")" >&2
    exit 1
  done
}
# again <path>: whether it is in what WSL keeps for all its systems: this one's root once more,
# and each folder that Docker Desktop was ever given. By these ways all that is closed is open.
again() { [[ -n "$WSL" ]] && [[ "$1/" == /mnt/wslg/* || "$1" == /mnt/wsl/docker-desktop* ]]; }
# of_windows <path>: whether it is there, or on one of Windows' drives. What stands in the PATH
# of it is for Windows, and starts no program inside.
of_windows() { [[ -n "$WSL" ]] && { again "$1" || within "$1" ${DRIVES[@]+"${DRIVES[@]}"}; }; }
# show <folder>: mounts it read-only at its own path, and at the one it has without links, but
# where one of SHOWN has it already. One that docker keeps its own data in cannot be mounted
# so: then what is beside that.
# IS has what each of SHOWN is without links.
SHOWN=() IS=()
show() {
  local folder path real=""
  physical "$1" real && [[ -d "$real" ]] || return 0
  for path in "$1" "$real"; do
    [[ "$path" == /?* && "$path" != / ]] && ! within "$path" ${SHOWN[@]+"${SHOWN[@]}"} || continue
    [[ ! "$path/" =~ ^/((proc|sys|dev)/.*|(run|var|home)/|run/user/([^/]+/)?)$ ]] || continue
    [[ -z "$WSL" || ! "$path" =~ ^/mnt(/wsl|/wslg(/distro)?)?$ ]] || continue
    if within "$docker_root" "$real"; then
      for folder in "$real"/*; do
        if [[ -f "$folder" ]]; then mount_ro "$folder"; elif [[ ! -L "$folder" && -d "$folder" ]]; then show "$folder"; fi
      done
      continue
    fi
    SHOWN+=("$path") IS+=("$real")
    mount_ro "$path"
  done
}
mount_ro() { mounted "$1" ',readonly,bind-recursive=readonly,bind-propagation=rprivate' "${2:-$1}"; }
# clean <path> <variable>: it as docker has a place in a container: without //, /./, /../ and a slash
# at its end.
clean() {
  local -n _cl_out="$2"
  local _cl_rest="${1#/}/" _cl_to="" _cl_part
  while [[ -n "$_cl_rest" ]]; do
    _cl_part="${_cl_rest%%/*}" _cl_rest="${_cl_rest#*/}"
    case "$_cl_part" in ''|.) ;; ..) _cl_to="${_cl_to%/*}" ;; *) _cl_to+="/$_cl_part" ;; esac
  done
  _cl_out="${_cl_to:-/}"
}
# mounted <path> [<options> [<what is there>]]: into AT, where a later one counts: docker takes
# no place twice, and two spellings of one are the same to it.
declare -A AT=()
mounted() {
  local at
  clean "$1" at
  # --mount takes no others intact: see _mount_representable().
  _mount_representable ":$1" ":$1" || later "docker cannot be handed this name: $(_ac_term "$1")" "Rename it."
  local from="${3:-$1}"
  AT["$at"]="type=bind,\"source=${from//\"/\"\"}\",\"destination=${at//\"/\"\"}\"${2:-}"
}
handed() {  # <variable>: what is in AT, for docker, which sorts them itself
  local -n _ha_out="$1"
  local _ha_at
  for _ha_at in "${!AT[@]}"; do _ha_out+=(--mount "${AT["$_ha_at"]}"); done
}
# covered: what is closed is an empty folder that nothing can be written to, or an empty file,
# by each way that it is shown: where the home is a link, that is two. The folder is root's,
# and would keep the mode of what it covers.
covered() {
  local path at i
  for path in ${SHUT[@]+"${SHUT[@]}"}; do
    for i in "${!SHOWN[@]}"; do
      within "$path" "${IS[i]}" || continue
      clean "${SHOWN[i]}${path#"${IS[i]}"}" at
      if [[ -d "$path" ]]; then mounted "$at"; AT["$at"]="type=tmpfs,\"destination=${at//\"/\"\"}\",tmpfs-mode=0755,readonly"
      else mount_ro "$at" "$OWN/nothing"; fi
    done
  done
}
# settings_files: the user's own files of git settings, what they include, and the two files that
# they name for git's own use, each with a NUL behind it. Only by the user's own: an included one
# can lie in a repository, where an agent writes it, and what it names is not looked at.
settings_files() {
  local file entry to
  local -a own=("$HOME/.gitconfig" "${XDG_CONFIG_HOME:-$HOME/.config}/git/config")
  [[ -z "${GIT_CONFIG_GLOBAL:-}" ]] || own=("$GIT_CONFIG_GLOBAL")
  for file in "${own[@]}" "${GIT_CONFIG_SYSTEM:-}"; do
    [[ -f "$file" ]] || continue
    printf '%s\0' "$file"
    while LC_ALL=C IFS= read -r -d '' entry; do
      to="${entry#*$'\n'}"
      case "$to" in \~/*) to="$HOME/${to:2}" ;; /*) ;; *) [[ "$entry" == include* ]] || continue; to="${file%/*}/$to" ;; esac
      printf '%s\0' "$to"
    done < <(GIT_DIR=/dev/null git config --file "$file" --no-includes -z --get-regexp '^(include(if\..*)?\.path|core\.(excludesfile|attributesfile))$' 2>/dev/null)
  done
}
# a_key <path>: whether it lies on a drive of Windows where logins usually do: it or a folder above
# it is one that is closed in a home, or AppData. By the folders themselves, since there each
# answers to its name in any letters, and to a short one.
a_key() {
  local below="$1" way name rest
  while [[ "$below" == /*/* && " ${DRIVES[*]} " != *" $below "* ]]; do
    for name in "${HIDDEN[@]}" AppData; do
      way="${below%/*}" rest="$name"
      while [[ "$rest" == */* ]]; do way="${way%/*}" rest="${rest#*/}"; done
      [[ ! "$way/$name" -ef "$below" ]] || return 0
    done
    below="${below%/*}"
  done
  return 1
}
# held <folder> [<file in it>]: device and inode, asked while the folder is held, if it is there at that
# very path. SEEN has what must be the same inside: "work" for what is copied, without which there is
# nothing to do, "beside" for what can be left out.
SEEN=()
held() {
  ( cd -P -- "$1" && [[ "$(env pwd -P && printf .)" == "$1"$'\n.' ]] && [[ -z "${2:-}" || ( -f "./$2" && ! -L "./$2" ) ]] && stat -c %d:%i -- "./${2:-}" ) 2>/dev/null
}
# noted [<anything>]: writes that for the look inside, with it without what can be left out. Without
# the whole list nothing is started.
noted() {
  local entry
  local -a list=("own $(stat -c %d:%i -- "$OWN") $OWN")
  for entry in ${SEEN[@]+"${SEEN[@]}"}; do [[ -n "${1:-}" && "$entry" != work* ]] || list+=("$entry"); done
  { printf '%s\0' "${list[@]}" > "$OWN/seen"; } 2>/dev/null || later "nothing can be written in $(_ac_term "$base")" "Name another folder with TMPDIR."
}
# settings: in WSL many a ~/.gitconfig leads to that of Windows: that file, and not what lies beside it.
# Docker gets the place that was looked at, since a link can lead elsewhere by then.
settings() {
  local entry file="" path id
  [[ -n "$WSL" ]] || return 0
  while LC_ALL=C IFS= read -r -d '' entry; do
    [[ "$entry" == /* ]] && physical "$entry" file && [[ "$file" == /*/* && -f "$file" ]] && of_windows "$file" && ! again "$file" \
      && ! a_key "$file" && ! within "$file" ${SHUT[@]+"${SHUT[@]}"} && id="$(held "${file%/*}" "${file##*/}")" && [[ "$id" == *:* ]] || continue
    for path in "$entry" "$file"; do
      within "$path" ${SHOWN[@]+"${SHOWN[@]}"} || { mount_ro "$path" "$file"; SEEN+=("beside $id $path"); }
    done
  done < <(settings_files)
}
# mounts <program> [<argument>…]: what there is inside: the system, what the user's PATH and
# home name, and what a repository can lie in. Not /run and not /var, where a system keeps
# what is going on, nor another user's home, nor in WSL what is of Windows, but for what is
# named in there.
mounts() {
  local folder path entry
  local -a entries=()
  for folder in /*; do
    case "$folder" in
      /proc|/sys|/dev|/run|/var|/tmp|/boot|/home|/root|/lost+found) ;;
      *) [[ ! -d "$folder" ]] || of_windows "$folder" && continue
        for path in ${DRIVES[@]+"${DRIVES[@]}"}; do [[ "$path" != "$folder"/* ]] || continue 2; done
        show "$folder" ;;
    esac
  done
  show "$HOME"; show "$FROM"
  for path in "$@"; do [[ "$path" != /*/* || ! -f "$path" || "$path" == "$OWN"/* ]] || show "${path%/*}"; done
  for path in "${GIT_CONFIG_GLOBAL:-}" "${GIT_CONFIG_SYSTEM:-}"; do
    [[ "$path" == /*/* ]] && physical "${path%/*}" folder && ! of_windows "$folder" || continue
    show "${path%/*}"
  done
  [[ "${XDG_CONFIG_HOME:-}" != /* ]] || show "$XDG_CONFIG_HOME"
  # With what lies beside a bin, since that is mostly links into it.
  LC_ALL=C IFS=: read -r -a entries <<< "$PATH:${BASH%/*}"
  for entry in "${entries[@]}"; do
    [[ "$entry" == /* ]] && physical "$entry" folder && ! of_windows "$folder" || continue
    for path in "$entry" "$folder"; do
      ! within "$path" ${SHOWN[@]+"${SHOWN[@]}"} || continue
      [[ ! "$path" =~ ^(/.+)/s?bin$ || "${BASH_REMATCH[1]}" =~ ^/((home|var|run)(/[^/]+)?|run/user/[^/]+)$ ]] || path="${path%/*}"
      show "$path"
    done
  done
  covered
  # On top of that what is at work in there.
  ! within "$FROM" ${SHUT[@]+"${SHUT[@]}"} || mount_ro "$FROM"
  mount_ro "$OWN"; mounted "$OWN/own"
  for path in "${WRITE[@]}"; do mounted "$path"; done
}
# beside: fills POINTED with the mounts of what can be left out, where docker does not like it or it is
# another one by then: the files of settings(), and what pointed() finds. Only what mounts() has not in
# AT already, since docker takes no place twice: covered() goes through every folder that is shown.
POINTED=() POINTED_AT="" UNSEEN=""
beside() {
  local path
  local -A had=()
  for path in "${!AT[@]}"; do had["$path"]=1; done
  local -A AT=()
  settings; pointed; covered
  for path in "${!AT[@]}"; do [[ -n "${had["$path"]:-}" ]] || POINTED+=(--mount "${AT["$path"]}"); done
}
# pointed: what the repository names elsewhere: the rest of a linked worktree or a submodule. An agent
# can have written that, so it is read as text, and nothing of /run, nothing that is closed, and
# nothing that does not look like a git directory is among it. It is held while it is looked at.
#   UNSEEN is the repository where it is not shown, for whoever wonders at the end.
pointed() {
  local line="" real="" id=""
  [[ -f "$FROM/.git" ]] && LC_ALL=C IFS= read -r line < <(head -c 4200 -- "$FROM/.git" 2>/dev/null)
  [[ "$line" == 'gitdir: '* ]] || return 0
  line="${line#gitdir: }"; [[ "$line" == /* ]] || line="$FROM/$line"
  physical "$line" real && [[ -d "$real" ]] || return 0
  # Of a linked worktree the whole repository. A commondir that is no such one's is ./, which a
  # launch leaves in each git directory: a submodule can lie in a folder worktrees as well.
  line=""; [[ ! -f "$real/commondir" ]] || LC_ALL=C IFS= read -r line < <(head -c 4200 -- "$real/commondir" 2>/dev/null)
  [[ -z "$line" || "$line" == ./ ]] || real="${real%/worktrees/*}"
  ! within "$real" ${SHOWN[@]+"${SHOWN[@]}"} || within "$real" ${SHUT[@]+"${SHUT[@]}"} || return 0
  UNSEEN="$real"
  ! within "$real" /run /var/run ${SHUT[@]+"${SHUT[@]}"} && ! again "$real" && ! within "$docker_root" "$real" && _mount_representable ":$real" ":$real" || return 0
  id="$(cd -P -- "$real" 2>/dev/null && [[ "$(env pwd -P)" == "$real" && ( -e HEAD || -L HEAD ) && -d objects ]] && stat -c %d:%i . 2>/dev/null)" && [[ "$id" == *:* ]] || return 0
  # Not by show(), which would follow the path once more, and mount where it leads by then as well.
  SHOWN+=("$real") IS+=("$real"); mount_ro "$real"
  SEEN+=("beside $id $real") POINTED_AT="$real" UNSEEN=""
}
# wall_linux <program> [<argument>…]. What docker says of itself tells whether it can be done
# on this machine at all, and only that is status 125: never the words of an error.
wall_linux() {
  local docker_root image id path real="" facts client server kernel where mem="${REPO_HELPER_MEMORY:-4g}"
  local -a run=() rest=() inside=()
  local newer="It takes Docker 25 and Linux 5.12, or newer."
  command -v docker >/dev/null 2>&1 || later "there is no docker here" "Install it; a launch needs it as well."
  [[ "$mem" =~ ^[1-9][0-9]*[kKmMgG]?$ ]] || later "REPO_HELPER_MEMORY is not a size: $(_ac_term "$mem")" "Give one such as 4g."
  where="${DOCKER_HOST:-$(timeout 20 docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null)}"
  [[ -z "$where" || "$where" == unix://* ]] || cannot "docker runs on another machine: $(_ac_term "${where%%:*}")" "It can be done with a docker on this one."
  facts="$(timeout 20 docker version --format '{{.Client.Version}} {{.Server.Version}} {{.Server.KernelVersion}}' 2>"$OWN/err")" \
    && LC_ALL=C read -r client server kernel <<< "$facts" && [[ "$client" == [0-9]*.* && "$server" == [0-9]*.* ]] \
    || later "docker does not answer: $(_ac_term "$(head -n 1 "$OWN/err")")" "Start it, or try again."
  (( ${client%%.*} >= 25 && ${server%%.*} >= 25 )) || cannot "docker is too old to mount folders read-only with all that is in them ($(_ac_term "$client, $server"))" "$newer"
  [[ ! "$kernel" =~ ^([0-9]+)\.([0-9]+) ]] || (( BASH_REMATCH[1] > 5 || ( BASH_REMATCH[1] == 5 && BASH_REMATCH[2] >= 12 ) )) \
    || cannot "this Linux is too old to mount folders read-only with all that is in them ($(_ac_term "$kernel"))" "$newer"
  facts="$(timeout 20 docker info --format '{{.DockerRootDir}}|{{.OperatingSystem}} {{json .SecurityOptions}}' 2>"$OWN/err")" && [[ "$facts" == /*'|'* ]] \
    || later "docker does not answer: $(_ac_term "$(head -n 1 "$OWN/err")")" "Start it, or try again."
  docker_root="${facts%%|*}"
  case "${facts#*|}" in
    'Docker Desktop '*)
      # In WSL it is a neighbour on the same Linux, and is given this one's folders.
      [[ "$kernel" == *icrosoft* ]] || cannot "docker runs in a machine of its own, Docker Desktop's, which does not have this one's folders" "It can be done with Docker Engine on this one." ;;
  esac
  case "${facts#*|}" in
    *'"name=rootless'*|*'"name=userns'*) cannot "this docker gives a container other user numbers than yours (rootless, or userns-remap)" "It can be done with one that runs as root." ;;
  esac
  # By its number: the name can come to stand for another image, and nothing is fetched.
  image="$(timeout 20 docker image inspect --format '{{.Id}}' "$seed_image" 2>/dev/null)" && [[ "$image" == sha256:* ]] \
    || later "the image $(_ac_term "$seed_image") is not there" "Build it: docker build -t $(_ac_q "$seed_image") -f $(_ac_q "$here/Dockerfile.seed") $(_ac_q "$here")"
  if [[ "$kernel" == *icrosoft* ]]; then WSL=1; windows; fi
  seccomp > "$OWN/seccomp.json" || later "nothing can be written in $(_ac_term "$base")" "Name another folder with TMPDIR."
  VARS="$(vars_in; umask -p)"
  # Before anything of it is mounted.
  # Such a folder is mounted in pieces, without that one, and is another one inside.
  if physical "$FROM" real && within "$docker_root" "$real"; then
    printf 'ERROR: docker keeps its own data in %s, which lies in the folder that is to be copied. What makes a copy gets nothing of that to see, so there is no copy. Put the repository, or the data of docker, elsewhere\n' "$(_ac_term "$docker_root")" >&2
    exit 1
  fi
  physical "$FROM" real && id="$(held "$real")" && [[ "$id" == *:* ]] || later "$(_ac_term "$FROM") is another folder than a moment ago, or cannot be entered"
  SEEN+=("work $id $FROM"); [[ "$FROM" == "$real" ]] || SEEN+=("work $id $real")
  mounts "$@"; handed inside; beside
  noted
  for id in $(id -G); do rest+=(--group-add "$id"); done
  # Root without these could not read what is somebody else's, as it can outside.
  [[ "$(id -u)" != 0 ]] || rest+=(--cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --cap-add FSETID)
  # git signs its log with it, where the user has set no name.
  id="$(uname -n)"; [[ ! "$id" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || rest+=(--hostname "$id")
  BOX="ai-containers-copying-$$-$SRANDOM"
  # No label of SELinux's: with one the container could not read the host's files. SELINUX_LABEL
  # is not asked, since the project's repository can bring it along.
  run=(docker run --rm --interactive --sig-proxy=false --pull=never --name "$BOX" ${LABELS[@]+"${LABELS[@]}"}
    --network none --ipc none --read-only --cap-drop ALL --security-opt no-new-privileges --security-opt "seccomp=$OWN/seccomp.json" --security-opt label=disable
    --memory "$mem" --memory-swap "$mem" --pids-limit 512 --log-driver none --no-healthcheck
    --user "$(id -u):$(id -g)" "${rest[@]}" "${inside[@]}" --workdir / --env "TMPDIR=$OWN/own" --env "PATH=$PATH" --entrypoint "$BASH")
  WITHOUT=("${run[@]}" "$image")
  START=("${run[@]}" ${POINTED[@]+"${POINTED[@]}"} "$image")
}

# ── The whole ────────────────────────────────────────────────────────────────

case "$SYSTEM" in
  Darwin) wall_macos ;;
  Linux) wall_linux "$@" ;;
  *) cannot "there is no wall for this system" "Nothing can be done about that here." ;;
esac
CLOSED=("$OWN/closed" "$HOME")
missed="$(included)"; missed="${missed//$'\n'/, }"
[[ -z "$missed" || "$SYSTEM" != Darwin ]] \
  || later "your git configuration includes $missed, which is closed to what makes a copy, since logins are usual there, and git does not start without it" "Keep that file in another folder."

word="$SRANDOM$SRANDOM"
# On a Mac by a descriptor, which the program does not get. A container gets none but the
# three, so there by its name, which is gone when the program starts.
say=3; [[ "$SYSTEM" == Darwin ]] || say="$OWN/said"
# Before there is any pipe, or it would hold that open.
if [[ "$SYSTEM" == Darwin ]]; then
  # shellcheck disable=SC2034  # what counts is that it stays open
  exec {SENTRY}> >(trap '' HUP INT TERM; exec >/dev/null 2>&1; read -r _)
  OUTSIDE="$! $$"
fi
inside=("$OWN/run/$SELF" --inside "$say" "$word" "$OUTSIDE" "${CLOSED[@]}" -- "$@")
[[ "$SYSTEM" != Darwin ]] || inside=("$BASH" "${inside[@]}")
if [[ -n "$BOX" ]]; then
  exec {GUARD}> >(trap '' HUP INT TERM; exec >/dev/null 2>&1; read -r _ || timeout 20 docker kill "$BOX")
fi
# runs: whether what was started still does, halted or not. By a file, for a command substitution can cost a
# signal: see the traps.
runs() {
  local number
  { jobs -pr; jobs -ps; } > "$OWN/jobs"
  while LC_ALL=C read -r number; do [[ "$number" != "$CHILD" ]] || return 0; done < "$OWN/jobs"
  return 1
}
# tell <text>: says it inside, where nobody may be listening any more.
tell() { trap '' PIPE; { printf '%s\n' "$1" >&"$LIFE"; } 2>/dev/null; trap - PIPE; }
# heard: waits up to a second for a line from inside, and sets line. 0 where there is one, 1
# where there will be none any more, above 128 where there is none yet. The time can run out in
# the middle of one: what came of it is kept in HALF, or both halves would be lost, and with
# them the word that all is over.
HALF=""
heard() {
  local came=0 part=""
  LC_ALL=C IFS= read -r -t 1 part <&"$from" || came=$?
  HALF+="$part" line=""
  (( came > 128 )) || { line="$HALF"; HALF=""; }
  return "$came"
}
# last_word: takes line for what it is, if it is one.
last_word() { case "$line" in "over $word") OVER=1 ;; "left $word "*) LEFT="${line#"left $word "}" ;; esac; }
# through: starts it, tells it to go, waits for its end, and sets rc. 1 where that cannot be
# begun.
#   In a process group of its own, so that a Ctrl-C comes to this process alone, which
# passes it on. What the caller has open, some of it for writing, stays outside.
through() {
  local line="" waited=0 came ended="" both in from to
  rc=1 OVER="" HALF=""
  rm -f -- "${OWN:?}"/{life,said}
  { mkfifo -m 600 "$OWN/life" "$OWN/said" && exec {both}<>"$OWN/said" && exec {from}<"$OWN/said" && exec {to}>"$OWN/said" && exec {both}>&- \
    && exec {both}<>"$OWN/life" && exec {in}<"$OWN/life" && exec {LIFE}>"$OWN/life" && exec {both}>&- && rm -f -- "${OWN:?}/life"; } 2>/dev/null || return
  [[ "$say" != 3 ]] || rm -f -- "${OWN:?}/said" || return
  set -m
  { (
    set +m
    trap - EXIT INT TERM HUP
    # On a Mac they are handed on as they are, so the others are taken back first, functions as
    # well. In a container there are none.
    if [[ "$SYSTEM" == Darwin ]]; then
      keep="$(vars_in)"
      for name in $(compgen -A function); do export -nf "${name?}"; done
      for name in $(compgen -e); do export -n "${name?}"; done
      eval "$keep"
    fi 2>/dev/null
    export TMPDIR="$OWN/own"
    exec 3>&"$to"
    for fd in /dev/fd/*; do fd="${fd##*/}"; [[ "$fd" == *[!0-9]* ]] || (( fd < 4 || fd == 255 )) || exec {fd}>&-; done
    exec "${START[@]}" "${inside[@]}"
  ) <&"$in" >>"$OWN/out" 2>>"$OWN/err" & } 2>/dev/null
  CHILD=$!
  set +m
  exec {to}>&- {in}<&-
  # Until the word comes, or the end of all that could say it. No command substitution here:
  # see the traps.
  while :; do
    rc=0; heard || rc=$?
    (( rc > 128 )) || break
    # Stopped before it had begun, and docker does not answer: nobody waits for that.
    [[ -z "$STOP" ]] || (( ++waited < 10 )) || { kill -KILL "$CHILD"; break; }
  done
  if [[ "$line" == "$word" && -z "$STOP" ]] && rm -f -- "${OWN:?}/said"; then
    GO=1
    NET=$(( (MINUTES + 5) * 60 ))
    [[ ! "${COPY_WALL_TEST_NET:-}" =~ ^[1-9][0-9]{0,3}$ ]] || NET="$COPY_WALL_TEST_NET"     # the test's, in seconds
    NET=$(( SECONDS + NET ))
    : > "$OWN/err"                                         # docker has warnings of its own
    if [[ -n "$VARS" ]]; then tell "vars $word"$'\n'"$VARS"$'\n'"$word"$'\n'"go $word"; else tell "go $word"; fi
    [[ -z "$STOP" ]] || tell "$SIGNAL"                     # it can have come before the word
  else
    # Nobody will say it.
    exec {LIFE}>&-
    LIFE=""
  fi
  # Its last word, or the end of all that could say one. A program can halt whoever would pass
  # a signal on, so there is an end to waiting for that: 40 s after the first, 5 s after the
  # second.
  while runs; do
    rc=0; heard || rc=$?
    last_word
    (( rc == 0 || rc > 128 )) || { ended=1; break; }
    [[ -z "$STOP" ]] || (( SECONDS < ENDS_AT )) || { kill -KILL "$CHILD"; break; }
    # As a TERM of the user's, but for the status and the words at the end.
    [[ -n "$STOP" || -z "$GO" ]] || (( SECONDS < NET )) || { LATE=1; stop 143 TERM; }
  done
  while wait "$CHILD" 2>/dev/null; rc=$?; runs; do [[ -z "$STOP" ]] || (( SECONDS < ENDS_AT )) || kill -KILL "$CHILD"; done
  # What it said last can still be in the pipe, all of it by now. Not where its end was seen: a
  # Mac tells that once, and whoever looks again waits his time out. The limit is for a program
  # that has found a way to that pipe.
  for (( waited = 0; waited < 5; waited++ )); do
    [[ -z "$ended" ]] || break
    came=0; heard || came=$?
    last_word
    (( came == 0 )) || [[ "$came" -gt 128 && -n "$HALF" ]] || ended=1
  done
  exec {from}<&-
  [[ -z "$LIFE" ]] || exec {LIFE}>&-
  LIFE=""
  # Docker, or its client, went away while the program ran.
  [[ -z "$BOX" || -z "$GO" || -n "$STOP" ]] || [[ -n "$OVER" && "$rc" != 125 ]] || BROKEN=1
  if [[ -n "$BOX" && -z "$OVER" ]]; then
    timeout 20 docker rm --force "$BOX" >/dev/null 2>&1
    line="$(timeout 20 docker ps --quiet --filter "name=^/$BOX\$" 2>/dev/null)" && [[ -z "$line" ]] && OVER=1
  fi
}
# Until here a signal ends this process as any other, and leave() is run. From here on it is
# caught, and there is no command substitution before the wait, or bash 5.2 could lose it.
trap 'stop 129 HUP' HUP; trap 'stop 130 INT' INT; trap 'stop 143 TERM' TERM
through
# Docker can fail for a moment. So it does where a file of the home that is closed is replaced
# by its owner just when it is to be covered. Nothing was started, so it is tried once more.
[[ -n "$GO$STOP" || -z "$BOX" ]] || through
if [[ -z "$GO$STOP" && ${#POINTED[@]} -gt 0 ]]; then
  START=("${WITHOUT[@]}") UNSEEN="$POINTED_AT"
  noted without
  through
fi

# Nobody was told to go, so the program did not run, and what is said here is not its.
if [[ -z "$GO" ]]; then
  [[ -z "$STOP" ]] || exit "$STOP"
  why="$(grep -v '^$' "$OWN/err" | head -n 1)"
  why="${why#docker: }"; why="${why#Error response from daemon: }"
  [[ -z "$why" ]] || why="\"$(_ac_term "${why:0:200}")\""
  later "${why:-it ended without a word}"
fi
# passed_on <file>: what the program said, with a mark, so that none of it looks like the
# launcher's own. It can have made the file as long as it likes, and of any bytes.
passed_on() {
  local i said
  local -a lines=()
  mapfile -t lines < <(head -c 1000000 "$1" | LC_ALL=C tr -d '\000')
  for i in "${!lines[@]}"; do
    if (( ${#lines[@]} > 200 && i >= 100 && i < ${#lines[@]} - 100 )); then
      (( i > 100 )) || printf '  | (%s more lines are left out)\n' "$(( ${#lines[@]} - 200 ))"
    # Where a script inside names itself, the user's is meant.
    else said="${lines[i]:0:2000}"; printf '  | %s\n' "$(_ac_term "${said//"$OWN/run/"/"$here/"}")"; fi
  done
}
# Whoever started this can be gone. What it ends with has to come out all the same.
trap '' PIPE
[[ -z "$missed" ]] || printf 'NOTE: your git configuration includes %s, which is closed to what makes a copy, since logins are usual there: its settings do not count in the copying\n' "$missed" >&2
[[ -z "$UNSEEN" || "$rc" == 0 ]] || printf 'NOTE: what makes the copy is not shown %s, where the repository of this folder is: nothing of /run and of the usual places of logins is shown to it, and nothing that does not look like a git directory. A clone in another place can be copied\n' "$(_ac_term "$UNSEEN")" >&2
[[ "$rc" != 0 || " $* " == *' --no-ignored '* ]] || ! unlisted path \
  || printf 'NOTE: your own list of what git ignores is in %s, which is not shown to what makes a copy. Files that only this list names, a .env perhaps, are not in the copy; they are where the same lines stand in info/exclude in the git directory of the original\n' "$(_ac_term "$path")" >&2
passed_on "$OWN/err" >&2
passed_on "$OWN/out"
if [[ -n "$LATE" && "$rc" != 0 ]]; then
  printf 'ERROR: making this copy took longer than %s, and was ended. ' "$MINUTES $( (( MINUTES == 1 )) && printf minute || printf minutes )" >&2
  if (( MINUTES >= 1440 )); then printf 'It can have no more. ' >&2; else printf 'SANDBOX_COPIES_MINUTES=%s gives it more. ' "$(( MINUTES < 720 ? MINUTES * 2 : 1440 ))" >&2; fi
  printf 'Without the files that git ignores it takes less: SANDBOX_COPIES_IGNORED=off in sandbox.local.env\n' >&2
fi
[[ -z "$BROKEN" || "$rc" == 137 ]] || printf 'ERROR: docker ended the copying before it was over. What docker says of it is among the lines above, with their mark. Try again once it runs\n' >&2
if [[ -z "$OVER" ]]; then
  if [[ -n "$LEFT" ]]; then
    printf 'WARNING: what the copying left running was not ended: %s\n' "$(_ac_term "$LEFT")" >&2
    if [[ "$LEFT" == 'these do not end: '* ]]; then
      ps -o pid=,stat=,etime=,command= -p "$(tr -c '0-9\n' ',' <<< "${LEFT##*: }")" 2>/dev/null | head -n 10 | while LC_ALL=C IFS= read -r line; do printf '         %s\n' "$(_ac_term "${line:0:200}")"; done >&2
    fi
  fi
  printf 'ERROR: something that the copying started may still be at work, and write to what it was making\n' >&2
  exit 126
fi
[[ -z "$LATE" || "$rc" == 0 ]] || exit 1
# Stopped, however it took that.
if [[ -n "$STOP" ]] && (( rc > 128 || rc == 125 )); then exit "$STOP"; fi
if [[ -n "$BOX" && "$rc" == 137 ]]; then printf 'ERROR: it was killed, most likely for more memory than %s; REPO_HELPER_MEMORY=8g allows more\n' "${REPO_HELPER_MEMORY:-4g}" >&2; fi
# These two say something else here: 125 comes from docker, and 126 for either from inside.
[[ "$rc" != 126 ]] || printf 'ERROR: what was started inside ended with a status that says nothing here (125 or 126). Try again\n' >&2
(( rc != 125 && rc != 126 )) || rc=1
exit "$rc"
