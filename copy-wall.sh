#!/usr/bin/env bash
# copy-wall.sh — runs a program that can write nowhere but where it is told to.
#
# copy-make.sh makes a copy of a repository on the host, and reads folders that an agent
# may have written. It is careful with them; this is for the fault that is left all the
# same. Inside the wall the script and every program it starts, git's filters among them,
#   - can write, change modes and times, and delete in the folders named with --write and
#     in a temporary folder of their own (TMPDIR), and nowhere else;
#   - have no network, neither to other machines nor to this one, and reach no socket of
#     the user's: docker's, an ssh or gpg agent's, a terminal multiplexer's;
#   - can signal nothing outside, and have no terminal.
# They can READ what the user can. On Linux some of it is not there: see mounts(). And there
# they can write into a named pipe that somebody has in the home, for that is no writing to
# the disk.
#
# ── HOW ──────────────────────────────────────────────────────────────────────
# macOS: sandbox-exec, with a profile that denies everything and allows what is needed.
# What allows everything but writing would leave launchd and other services to ask.
#
# Linux: a container without network, capabilities or any file of its own that counts:
# the host's own folders are mounted read-only at their own paths, so bash, git and
# git-lfs are the host's. An ordinary user has nothing else that will do: Ubuntu has shut
# user namespaces since 24.04 (unshare, bwrap), and Landlock knows no modes and no times.
# Docker is there, since a launch needs it. Two things a container does not do by itself:
#   - a socket is reached through a read-only mount as well, and Docker Desktop's own lies
#     in the home. So a filter for system calls refuses every socket;
#   - what is mounted below a read-only mount stays writable, unless docker is told
#     (bind-recursive, from Docker 25 on).
#
# ── THE TWO SIDES ────────────────────────────────────────────────────────────
# This file runs on both. Outside it builds the wall, starts itself inside, and waits.
# Inside it asks whether the wall holds, and in any doubt nothing is started; then it says
# so, by a word that only the two know, and starts the program.
#   A pipe leads inside, open for writing outside alone. A line in it names a signal, which
# the program gets, and whoever waits outside goes on waiting while it cleans up. Its end says that
# nobody is left outside, however that came about: then all that is inside is killed at
# once, for nobody would know that something still writes.
#
# ── WHO ELSE COUNTS ON IT ────────────────────────────────────────────────────
# copies-lib.sh starts it, and its process stands on record as the one that makes the copy.
# On Linux the container carries the labels it is given, and the library asks docker for
# those as well: a container can live for a moment longer than whoever started it.
set -uo pipefail
unset CDPATH

# ── Inside ───────────────────────────────────────────────────────────────────
# copy-wall.sh --inside <word> <folder that may not be written to>… -- <program> [<argument>…]
if [[ "${1:-}" == --inside ]]; then
  no() { printf '%s\n' "$1" >&2; exit 125; }
  word="$2" closed=() own="${TMPDIR:?}"
  shift 2
  while [[ "$1" != -- ]]; do closed+=("$1"); shift; done
  shift
  # A container has no variables of the caller's, and another umask. In a file, since
  # docker keeps on its disk what it is given.
  if [[ -f "$own/env" ]]; then
    # shellcheck source=/dev/null
    source "$own/env" 2>/dev/null
    rm -f -- "${own:?}/env"
    export TMPDIR="$own"
  fi
  { : > "$own/probe" && rm -f -- "${own:?}/probe"; } 2>/dev/null || no "the temporary folder cannot be written to inside"
  # The first of them is empty, and goes with all that is in it, so there it is tried.
  if ( : > "${closed[0]}/probe" ) 2>/dev/null || [[ ! -d "${closed[0]}" || -e "${closed[0]}/probe" ]]; then no "it does not keep a program from writing elsewhere"; fi
  for folder in "${closed[@]}"; do
    [[ -d "$folder" ]] || no "$folder is not to be seen inside"
    [[ ! -w "$folder" ]] || no "it does not keep a program from writing to $folder"
  done
  git --version >/dev/null 2>&1 || no "git does not start inside"

  printf '%s\n' "$word" >&2
  exec {life}<&0 </dev/null
  # In a process group of its own, which a signal goes to as a Ctrl-C goes to that of the
  # terminal: a shell that waits for a program of its own does not listen until that ends.
  # On a busy Mac bash cannot always give it one.
  set -m
  { "$@" 2>&"$words" {words}>&- {life}<&- & } {words}>&2 2>/dev/null
  program=$!
  set +m
  end() { kill "-$1" -- "-$program" || kill "-$1" "$program"; }
  # Told to end, or left alone. In a process of its own, since bash can wait for a program
  # or for a pipe, not for both. It is told again every two seconds, by TERM: bash 5.2 loses a
  # signal that comes while it reads a command substitution, and SIGINT can be one that was
  # ignored from the start, which no bash can change.
  ( if read -r signal <&"$life"; then
      while end "$signal"; read -r -t 2 _ <&"$life"; (( $? != 1 )); do signal=TERM; done
    fi
    end KILL ) >/dev/null 2>&1 &
  watch=$!
  exec {life}<&-
  while wait "$program" 2>/dev/null; rc=$?; [[ $'\n'"$(jobs -pr)"$'\n' == *$'\n'"$program"$'\n'* ]]; do :; done
  exec 2>/dev/null
  # What it left running: a container ends with this process, and a Mac's wall does not. All
  # that it started is in its group, but for what made one of its own.
  if [[ "$$" != 1 ]]; then
    for left in $(ps -axo pid=,pgid= | awk -v group="$program" '$2 == group { print $1 }'); do kill -KILL "$left"; done
  fi
  kill -KILL "$watch"
  shopt -s nullglob dotglob
  chmod -R u+rwX "$own"; rm -rf -- "${own:?}"/*
  exit "$rc"
fi

# ── Outside ──────────────────────────────────────────────────────────────────

usage() {
  cat <<'USAGE'
Usage: copy-wall.sh --from <folder> --write <path>… [--label <label>]… -- <program> [<argument>…]

Runs the program so that it can write only to each <path>, which it may have to make
itself, and to a temporary folder of its own, and has no network. All paths are absolute.

  --from <folder>  what it reads, and what may not have a say here: no program is taken
                   from in there
  --label <label>  for the container, on Linux

Exit status: the program's; 125 where there can be no wall. Then nothing was started, and
             stderr has two lines: what is missing, and what to do about it.
USAGE
}
# cannot <what is missing> <what to do>
cannot() { printf '%s\n%s\n' "$1" "$2" >&2; exit 125; }

FROM="" WRITE=() LABELS=() odd=""
while (( $# > 0 )); do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --from|--write|--label)
      (( $# > 1 )) || { odd=1; break; }
      case "$1" in --from) FROM="$2" ;; --write) WRITE+=("$2") ;; *) LABELS+=(--label "$2") ;; esac
      shift 2 ;;
    --) shift; break ;;
    *) odd=1; break ;;
  esac
done
[[ -z "$odd" ]] && (( $# > 0 && ${#WRITE[@]} > 0 )) || odd=1
for path in "$FROM" "${WRITE[@]}"; do [[ "$path" == /?* && "$path/" != */../* ]] || odd=1; done

here=.; [[ "${BASH_SOURCE[0]}" != */* ]] || here="${BASH_SOURCE[0]%/*}"
here="$(cd -P -- "$here/" && pwd -P)"
self="$here/${BASH_SOURCE[0]##*/}"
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

# shellcheck source=SCRIPTDIR/sandbox-common.sh
source "$here/sandbox-common.sh"
[[ -z "$odd" ]] || { usage >&2; exit 2; }
shopt -s nullglob dotglob

# physical <folder> <variable>: its path as the system has it: without links, and on a Mac
# with the letters it is written with, which bash does not look at and the wall does.
physical() {
  local -n _ph_out="$2"
  _ph_out="$(cd -P -- "$1" 2>/dev/null && if [[ "$OSTYPE" == darwin* ]]; then /bin/pwd -P; else pwd -P; fi && printf .)" || return 1
  _ph_out="${_ph_out%$'\n'.}"
}
for i in "${!WRITE[@]}"; do
  path="${WRITE[i]%/}"
  physical "${path%/*}/" folder || cannot "the folder that $(_ac_term "$path") goes into is not there" "Make it first."
  WRITE[i]="${folder%/}/${path##*/}"
done

# ── The temporary folder, and the end ────────────────────────────────────────
# own/    the program's, and all of it that it can write to
# life    the pipe inside
# out, err  what came from inside. Passed on when it is over: only then is it known what in
#         err is docker's and what the program's, and no process of its own is needed.
OWN="" CHILD="" LIFE="" STOP="" BOX="" START=() WITHOUT=() CLOSED=()
leave() {
  local i
  [[ "$BASHPID" == "$$" && -n "$OWN" ]] || return
  trap '' INT TERM HUP
  # More than once: where a signal ended this process, a mkdir or mkfifo of its own can still
  # be at it.
  for (( i = 0; i < 20; i++ )); do
    rm -f -- "${OWN:?}"/{life,out,err,seccomp.json,closed/probe}
    # Emptied inside. Where that did not come to its end, something the program started can
    # still be at work in there on a Mac, so it is not from out here that it is removed.
    [[ ! -d "$OWN/own" ]] || rmdir "$OWN/own" || {
      if [[ "$OSTYPE" == darwin* ]]; then "${START[@]}" /bin/chmod -R u+rwX "$OWN/own"; "${START[@]}" /bin/rm -rf -- "${OWN:?}/own"
      else chmod -R u+rwX "$OWN/own"; rm -rf -- "${OWN:?}/own"; fi
    }
    rmdir "$OWN/closed"
    ! rmdir "$OWN" || break
    sleep 0.05
  done </dev/null >/dev/null 2>&1
}
stop() {  # <status> <signal>: passes it on inside, once
  [[ -z "$STOP" ]] || return
  STOP="$1"
  { printf '%s\n' "$2" >&"$LIFE"; } 2>/dev/null            # it is closed once all is over
}
trap leave EXIT
# Not by mktemp: where a signal came before its answer, nobody would know what to remove.
physical "${TMPDIR:-/tmp}" folder && OWN="${folder%/}/copy-wall.$$.$SRANDOM"
if [[ -z "$OWN" ]] || ! mkdir -m 700 -- "$OWN" 2>/dev/null; then
  OWN=""
  cannot "no temporary folder can be made in $(_ac_term "${TMPDIR:-/tmp}")" "Name another one with TMPDIR."
fi
mkdir -m 700 "$OWN/own" "$OWN/closed" && mkfifo -m 600 "$OWN/life" 2>/dev/null || cannot "no pipe can be made in $(_ac_term "$folder")" "Name another folder with TMPDIR."

# ── macOS ────────────────────────────────────────────────────────────────────

# ps is setuid, and such a program starts in no wall. It only looks, and copy-make.sh needs
# it to know its process group; it is Apple's own, which nobody can exchange, so it alone
# runs outside. The two services are asked for a user's name and for the folders of the
# developer tools' git.
profile() {
  local i
  printf '%s\n' '(version 1)' '(deny default)' \
    '(allow file-read*)' \
    '(allow file-write* (subpath (param "OWN")))' \
    '(allow file-write-data file-ioctl (literal "/dev/null"))' \
    '(allow process-fork)' '(allow process-exec*)' \
    '(allow process-exec* (literal "/bin/ps") (with no-sandbox))' \
    '(allow process-info* (target same-sandbox))' '(allow signal (target same-sandbox))' \
    '(allow sysctl-read)' \
    '(allow mach-lookup (global-name "com.apple.system.opendirectoryd.libinfo") (global-name "com.apple.bsd.dirhelper"))'
  for i in "${!WRITE[@]}"; do printf '(allow file-write* (subpath (param "WRITE%s")))\n' "$i"; done
}
wall_macos() {
  local i
  [[ -x /usr/bin/sandbox-exec ]] || cannot "this macOS has no sandbox-exec" "Nothing can be done about that here."
  START=(/usr/bin/sandbox-exec -p "$(profile)" -D "OWN=$OWN/own")
  for i in "${!WRITE[@]}"; do START+=(-D "WRITE$i=${WRITE[i]}"); done
  CLOSED=("$OWN/closed" "$HOME")
}

# ── Linux ────────────────────────────────────────────────────────────────────

# The calls that are refused inside, beside what docker's own profile for AppArmor and the
# missing capabilities refuse: sockets; io_uring, which can open one; and what could change
# mounts or look into other processes, in a user namespace of its own or without one.
# clone3 cannot be looked into, so it counts as not there, and libraries take clone.
seccomp() {
  cat <<'JSON'
{ "defaultAction": "SCMP_ACT_ALLOW", "syscalls": [
  { "names": ["socket", "connect", "io_uring_setup", "io_uring_enter", "io_uring_register",
      "unshare", "setns", "mount", "umount", "umount2", "move_mount", "open_tree", "fsopen", "fsconfig",
      "fsmount", "fspick", "mount_setattr", "pivot_root", "chroot", "ptrace", "process_vm_readv",
      "process_vm_writev", "pidfd_getfd", "bpf", "perf_event_open", "userfaultfd", "keyctl", "add_key",
      "request_key", "open_by_handle_at", "kexec_load", "kexec_file_load", "init_module",
      "finit_module", "delete_module", "personality"],
    "action": "SCMP_ACT_ERRNO", "errnoRet": 1 },
  { "names": ["clone"], "action": "SCMP_ACT_ERRNO", "errnoRet": 1,
    "args": [ { "index": 0, "value": 268435456, "valueTwo": 268435456, "op": "SCMP_CMP_MASKED_EQ" } ] },
  { "names": ["clone3"], "action": "SCMP_ACT_ERRNO", "errnoRet": 38 } ] }
JSON
}
# shown <path>, for mounts(): whether one of SHOWN has it already.
SHOWN=()
shown() {
  local folder
  for folder in "${SHOWN[@]}"; do [[ "$1" != "$folder" && "$1" != "$folder"/* ]] || return 0; done
  return 1
}
# show <folder>: mounts it read-only at its own path, and at the one it has without links.
# One that docker keeps its own data in cannot be mounted so: then what is beside that.
show() {
  local folder path real=""
  physical "$1" real || return 0
  for path in "$1" "$real"; do
    [[ "$path" == /?* && "$path" != / ]] && ! shown "$path" || continue
    [[ ! "$path/" =~ ^/((proc|sys|dev)/.*|(run|var|home)/|run/user/([^/]+/)?)$ ]] || continue
    if [[ "$docker_root" == "$real" || "$docker_root" == "$real"/* ]]; then
      for folder in "$real"/*; do
        if [[ -f "$folder" ]]; then mount_ro "$folder"; elif [[ ! -L "$folder" && -d "$folder" ]]; then show "$folder"; fi
      done
      continue
    fi
    SHOWN+=("$path")
    mount_ro "$path"
  done
}
mount_ro() { mounted "$1" ',readonly,bind-recursive=readonly,bind-propagation=rprivate'; }
# mounted <path> [<options>]: into AT, where a later one counts: docker takes no place twice.
declare -A AT=()
mounted() {
  # --mount takes no others intact: see _mount_representable().
  _mount_representable ":$1" ":$1" || cannot "docker cannot be handed this name: $(_ac_term "$1")" "Rename it."
  AT["$1"]="${2:-}"
}
handed() {  # <variable>: what is in AT, for docker, which sorts them itself
  local -n _ha_out="$1"
  local _ha_at _ha_path
  for _ha_at in "${!AT[@]}"; do
    _ha_path="${_ha_at//\"/\"\"}"
    _ha_out+=(--mount "type=bind,\"source=$_ha_path\",\"destination=$_ha_path\"${AT["$_ha_at"]}")
  done
}
# mounts <program> [<argument>…]: what there is inside: the system, what the user's PATH and
# home name, and what a repository can lie in. Not /run and not /var, where a system keeps
# what is going on, nor another user's home, but for what is named in there.
mounts() {
  local folder path entry line
  local -a entries=()
  for folder in /*; do
    case "$folder" in /proc|/sys|/dev|/run|/var|/tmp|/boot|/home|/root|/lost+found) ;; *) [[ ! -d "$folder" ]] || show "$folder" ;; esac
  done
  show "$HOME"; show "$here"; show "$FROM"
  for path in "$@"; do [[ "$path" != /*/* || ! -f "$path" ]] || show "${path%/*}"; done
  for path in "${GIT_CONFIG_GLOBAL:-}" "${GIT_CONFIG_SYSTEM:-}"; do [[ "$path" != /*/* ]] || show "${path%/*}"; done
  [[ "${XDG_CONFIG_HOME:-}" != /* ]] || show "$XDG_CONFIG_HOME"
  # With what lies beside a bin, since that is mostly links into it.
  IFS=: read -r -a entries <<< "$PATH:${BASH%/*}"
  for entry in "${entries[@]}"; do
    [[ "$entry" == /* ]] && physical "$entry" folder || continue
    for path in "$entry" "$folder"; do
      ! shown "$path" || continue
      [[ ! "$path" =~ ^(/.+)/s?bin$ || "${BASH_REMATCH[1]}" =~ ^/((home|var|run)(/[^/]+)?|run/user/[^/]+)$ ]] || path="${path%/*}"
      show "$path"
    done
  done
  mount_ro "$OWN"; mounted "$OWN/own"
  # What is not there yet cannot be mounted, so it is the folder it goes into, and what else
  # is in that read-only again: other copies, with somebody's work in them.
  for path in "${WRITE[@]}"; do
    if [[ -d "$path" && ! -L "$path" ]]; then mounted "$path"; continue; fi
    folder="${path%/*}"
    [[ -n "$folder" && "$folder" != "$HOME" ]] || cannot "$(_ac_term "$path") lies in a folder that cannot be opened" "Name another place."
    mounted "$folder"
    for entry in "$folder"/*; do
      for line in "${WRITE[@]}"; do [[ "$line" != "$entry" ]] || continue 2; done
      [[ -L "$entry" ]] || mount_ro "$entry"
    done
  done
}
# pointed: fills POINTED with the mounts of what the repository names elsewhere: the rest of
# a linked worktree or a submodule, and objects that it borrows. An agent can have written
# that, so it is read as text, it is little, and where docker does not like it the wall is
# built without it: nothing an agent does may be a reason to go on without the wall.
POINTED=()
pointed() {
  local path line real count=0
  local -A AT=()
  for path in "$FROM/.git" "$FROM/.git/objects/info/alternates"; do
    [[ -f "$path" ]] || continue
    while IFS= read -r line; do
      line="${line#gitdir: }"; [[ "$line" == /* ]] || line="$FROM/$line"
      [[ "$path" != */.git || "$line" != */worktrees/* ]] || line="${line%/worktrees/*}"
      physical "$line" real && _mount_representable ":$real" ":$real" && [[ "$docker_root/" != "$real"/* ]] && (( count++ < 20 )) || continue
      show "$real"
    done < <(head -c 4200 "$path" 2>/dev/null)
  done
  handed POINTED
}
wall_linux() {
  local docker_root image option id mem="${REPO_HELPER_MEMORY:-4g}"
  local -a run=() rest=() inside=()
  command -v docker >/dev/null 2>&1 || cannot "there is no docker here" "Install it; a launch needs it as well."
  [[ "$mem" =~ ^[1-9][0-9]*[kKmMgG]?$ ]] || cannot "REPO_HELPER_MEMORY is not a size: $(_ac_term "$mem")" "Give one such as 4g."
  # Not a reason to do without the wall: that setting can come from the project's repository.
  option="$(selinux_security_opt)" || exit 1
  docker_root="$(timeout 20 docker info --format '{{.DockerRootDir}}' 2>"$OWN/err")" && [[ "$docker_root" == /* ]] \
    || cannot "docker does not answer: $(_ac_term "$(head -n 1 "$OWN/err")")" "Start it."
  # By its number: the name can come to stand for another image, and nothing is fetched.
  image="$(timeout 20 docker image inspect --format '{{.Id}}' "$seed_image" 2>/dev/null)" && [[ "$image" == sha256:* ]] \
    || cannot "the image $(_ac_term "$seed_image") is not there" "Build it: docker build -t $(_ac_q "$seed_image") -f $(_ac_q "$here/Dockerfile.seed") $(_ac_q "$here")"
  seccomp > "$OWN/seccomp.json" && { export -p; umask -p; } > "$OWN/own/env" || cannot "nothing can be written in $(_ac_term "$OWN")" "Name another folder with TMPDIR."
  mounts "$@"; handed inside; pointed
  for id in $(id -G); do rest+=(--group-add "$id"); done
  # Root without these could not read what is somebody else's, as it can outside.
  [[ "$(id -u)" != 0 ]] || rest+=(--cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --cap-add FSETID)
  # git signs its log with it, where the user has set no name.
  id="$(uname -n)"; [[ ! "$id" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || rest+=(--hostname "$id")
  BOX="ai-containers-copying-$$-$SRANDOM"
  run=(docker run --rm --interactive --sig-proxy=false --pull=never --name "$BOX" ${LABELS[@]+"${LABELS[@]}"}
    --network none --ipc none --read-only --cap-drop ALL --security-opt no-new-privileges --security-opt "seccomp=$OWN/seccomp.json" ${option:+"$option"}
    --memory "$mem" --memory-swap "$mem" --pids-limit 512 --log-driver none --no-healthcheck
    --user "$(id -u):$(id -g)" "${rest[@]}" "${inside[@]}" --workdir / --env "TMPDIR=$OWN/own" --entrypoint "$BASH")
  WITHOUT=("${run[@]}" "$image")
  START=("${run[@]}" ${POINTED[@]+"${POINTED[@]}"} "$image")
  CLOSED=("$OWN/closed" "$HOME")
}

# ── The whole ────────────────────────────────────────────────────────────────

case "$OSTYPE" in
  darwin*) wall_macos ;;
  linux*) wall_linux "$@" ;;
  *) cannot "there is no wall for this system" "Nothing can be done about that here." ;;
esac

word="up-$SRANDOM$SRANDOM"
inside=("$self" --inside "$word" "${CLOSED[@]}" -- "$@")
[[ "$OSTYPE" != darwin* ]] || inside=("$BASH" "${inside[@]}")
exec {LIFE}<>"$OWN/life"
up() { grep -qxF -- "$word" "$OWN/err" 2>/dev/null; }
runs() { [[ $'\n'"$(jobs -pr)"$'\n' == *$'\n'"$CHILD"$'\n'* ]]; }
# through: starts it, waits for its end, and sets rc.
#   In a process group of its own, so that a Ctrl-C comes to this process alone, which
# passes it on. What the caller has open, some of it for writing, stays outside.
through() {
  local waited=0
  set -m
  { (
    set +m
    trap - EXIT INT TERM HUP
    export TMPDIR="$OWN/own"
    for fd in /dev/fd/*; do fd="${fd##*/}"; [[ "$fd" == *[!0-9]* ]] || (( fd < 3 || fd == 255 )) || exec {fd}>&-; done
    exec "${START[@]}" "${inside[@]}"
  ) <"$OWN/life" >"$OWN/out" 2>"$OWN/err" & } 2>/dev/null
  CHILD=$!
  set +m
  while wait "$CHILD" 2>/dev/null; rc=$?; runs; do
    # Stopped before it had begun, and docker does not answer: nobody waits for that.
    while [[ -n "$STOP" ]] && ! up && runs; do
      (( ++waited < 100 )) || { kill -KILL "$CHILD"; break; }
      sleep 0.1
    done
  done
  if [[ -n "$BOX" ]] && { (( rc >= 125 )) || ! up; }; then timeout 10 docker rm --force "$BOX" >/dev/null 2>&1; fi
}
# Until here a signal ends this process as any other, and leave() is run. From here on it is
# caught, and there is no command substitution before the wait, or bash 5.2 could lose it.
trap 'stop 129 HUP' HUP; trap 'stop 130 INT' INT; trap 'stop 143 TERM' TERM
through
if ! up && [[ -z "$STOP" && ${#POINTED[@]} -gt 0 ]]; then
  START=("${WITHOUT[@]}")
  through
fi
exec {LIFE}>&-

if ! up; then
  [[ -z "$STOP" ]] || exit "$STOP"
  why="$(_ac_term "$(grep -v '^$' "$OWN/err" | head -n 1)")"
  why="${why#docker: }"; why="${why#Error response from daemon: }"
  case "$why" in
    *sandbox_apply*) cannot "this runs inside another sandbox, and macOS puts none into another" "Launch from a terminal of your own." ;;
    *bind-recursive*|*recursive*read-only*|*'read-only'*recursive*) cannot "docker cannot mount folders read-only with all that is in them ($why)" "That takes Docker 25 and Linux 5.12, or newer." ;;
    *) cannot "${why:-it ended without a word}" "Where this docker is not on this machine, or does not run as root, there can be no wall." ;;
  esac
fi
LC_ALL=C awk -v word="$word" 'on; $0 == word { on = 1 }' "$OWN/err" >&2
cat "$OWN/out"
# Stopped, however it took that.
if [[ -n "$STOP" ]] && (( rc > 128 )); then exit "$STOP"; fi
if [[ -n "$BOX" && "$rc" == 137 ]]; then printf 'ERROR: it was killed, most likely for more memory than %s; REPO_HELPER_MEMORY=8g allows more\n' "${REPO_HELPER_MEMORY:-4g}" >&2; fi
# 125 says that nothing was started, and here something was.
(( rc != 125 )) || rc=1
exit "$rc"
