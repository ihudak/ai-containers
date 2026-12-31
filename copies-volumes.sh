#!/usr/bin/env bash
# copies-volumes.sh — copies of registered repositories, which lie in Docker volumes.
#
# SOURCED by copies-lib.sh, whose sets these copies are in, and never run. All that talks to
# docker about such a volume is here. A copy in a folder and one in a volume are the same thing
# to a set: it is free when each of them is finished, wherever it lies.
#
# ── WHERE THINGS ARE ─────────────────────────────────────────────────────────
# The volume is called <prefix>-copy-<repository>-<12 random characters>. What counts is what
# the set has on record, beside what copies-lib.sh keeps there:
#   .sets/<n>/original.<name>  @<repository>, as REPOS and SPECS_PATH name it. No path: nothing
#                              may look for it on the disk
#   .sets/<n>/volume.<name>    the volume, and the id of its Docker: another Docker can have a
#                              volume of that name, or none, and says nothing of this one. There
#                              before the volume is. Without original.<name> it is half a copy
#                              where making.<name> says who was at it; else that record is lost,
#                              and there can be work in it (_copies_volumes_lost)
#   .sets/<n>/source.<name>    the address that the base was made from (its label
#                              ai-containers.source). Another repository can get the name later
#   .sets/<n>/made.<name>      as for a folder, but by the clock of docker's machine
#   .sets/<n>/container/<name> as for a folder. The volume has files to mount them over
#   <n>/@in-docker-volumes     for launchers from before there were such copies. They pass over
#                              a copy without a folder, and would take the set for free. What
#                              they do not know in a set's folder makes them leave it alone
# Its labels only help to find a volume whose record is lost: ai-containers.copy=1,
# ai-containers.repo, ai-containers.owner, ai-containers.launch-dir, ai-containers.copies-dir.
#
# ── THE FUNCTIONS ────────────────────────────────────────────────────────────
# By the rules of copies-lib.sh: they need COPIES_PROJECT, say on stderr what the user is to know,
# and clear first what they set.
#   copies_ensure_repo <n> <repository> <base volume> <place>
#       The copy of a registered repository in set <n>, which this launch holds; <place> is where
#       its container has it. Makes it, or takes the one that is there and looks whether it can be
#       mounted. Sets COPIES_VOLUME, its volume; COPIES_NAME, its name in the set; COPIES_ADDED, 1
#       where it was made now. 0; 1 where it could not be made or may not be handed on; 2 where
#       nobody can tell; more than 128 where a signal ended it. Never "nothing to copy": a
#       repository that somebody has registered is not shared because it is damaged.
#       Whoever calls it ends at a signal, and calls copies_release at its EXIT.
#   copies_volume <n> <name>, copies_settings <n> <name>, copies_volumes_of [<repository>]
#       Where a copy lies; what goes read-only over it; which volumes there are. See there.
#   copies_volume_size <n> <name>
#       Prints how much room it takes, or ?.
#   copies_where <n>, copies_elsewhere
#       For a list before a question: see there.
# repo_base_claim and repo_base_release are sandbox-common.sh's: nobody copies from a base while
# somebody writes to it.
#
# What must hold is what copies-lib.sh says. So a volume that cannot be told of is never free,
# and never gone: only a clear answer of the Docker on record is one.
#
# shellcheck disable=SC2154  # set by copies-lib.sh, which sources this file, or by sandbox-common.sh, which that sources first

_copies_volumes_file=@in-docker-volumes

# _copies_docker: sets _copies_docker_id, the id of the Docker that answers here; 1 where none
# does, with why in _copies_text. It is asked once for each look, by whoever begins one and
# empties it: somebody can switch to another Docker while a question waits for its answer.
_copies_docker_id=""
_copies_docker() {
  local rc=0
  [[ -z "$_copies_docker_id" ]] || return 0
  copies_run 20 docker info --format '{{.ID}}' || rc=$?
  if (( rc != 0 )) || [[ ! "${COPIES_OUT[0]:-}" =~ ^[A-Za-z0-9_.:-]+$ ]]; then
    _copies_text="docker does not say which one it is"
    (( rc == 0 || rc == 124 )) || _copies_text+=": ${COPIES_OUT[0]:-no answer}"
    return 1
  fi
  _copies_docker_id="${COPIES_OUT[0]}"
}
# _copies_volume_record <folder with the records of a set> <name>: volume.<name>, into _copies_text; 1 where
# that is not there, cannot be read, or is no such line.
_copies_volume_record() { _copies_read "$1/volume.$2" && [[ "$_copies_text" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]+\ [A-Za-z0-9_.:-]+$ ]]; }
# _copies_volume_state <n> <name>: sets COPIES_VOLUME, the volume on record. 0 where it is there,
# in this Docker and with this home's label; 1 where it is gone from this Docker; 2 where nobody
# can tell, with why in _copies_text.
#   _copies_elsewhere is the Docker on record then, where another one answers here; or ? where the
# volume is not on record, and nobody can say which one it is.
COPIES_VOLUME="" _copies_elsewhere=""
_copies_volume_state() {
  local rc=0 in mine
  COPIES_VOLUME="" _copies_elsewhere=""
  if ! _copies_volume_record "$COPIES_PROJECT/.sets/$1" "$2"; then
    _copies_elsewhere="?" _copies_text="the volume that it is in is not on record"
    return 2
  fi
  COPIES_VOLUME="${_copies_text% *}" in="${_copies_text#* }"
  _copies_docker || return 2
  if [[ "$in" != "$_copies_docker_id" ]]; then
    _copies_elsewhere="$in"
    _copies_text="its volume, $COPIES_VOLUME, is in the Docker $in, and another one answers here. With that one again it is as it was"
    return 2
  fi
  copies_run 20 docker volume inspect --format '{{if .Labels}}{{index .Labels "ai-containers.copy"}}|{{index .Labels "ai-containers.owner"}}{{end}}' "$COPIES_VOLUME" || rc=$?
  if (( rc != 0 )); then
    [[ "$rc" == 124 || "${COPIES_OUT[*],,}" != *"no such volume"* ]] || return 1
    _copies_text="docker does not say whether its volume is there"
    return 2
  fi
  mine="$(ai_containers_owner_known)" || mine=""
  [[ -z "$mine" || "${COPIES_OUT[0]:-}" != "1|$mine" ]] || return 0
  _copies_text="its volume, $COPIES_VOLUME, does not have the label of your home"
  return 2
}

# copies_volume <n> <name>: sets COPIES_VOLUME, and says nothing. 0 where the copy is in that volume,
# which is there; 1 where it is in a folder; 2 where nobody can tell; 3 where the set has no such
# copy; 4 where the volume is gone from this Docker.
copies_volume() {
  local i state=0
  COPIES_VOLUME="" _copies_docker_id=""
  _copies_list "$1"
  for i in "${!_copies_names[@]}"; do
    [[ "${_copies_names[i]}" == "$2" ]] || continue
    [[ -n "${_copies_volumes[i]}" ]] || return 1
    _copies_volume_state "$1" "$2" || state=$?
    case "$state" in 1) return 4 ;; *) return "$state" ;; esac
  done
  return 3
}

# _copies_volume_read <n> <name> <command>…: for copies_run, runs that in a container that has the volume
# in COPIES_VOLUME at /copy, read-only, and nothing else: a few bytes of it, or its size.
_copies_volume_read() {
  copies_image || { COPIES_OUT=(); return 1; }
  copies_run 40 docker run --rm --pull=never --name "ai-containers-reading-$$-$RANDOM$RANDOM" --network none --read-only --cap-drop ALL --security-opt no-new-privileges \
    --memory 512m --pids-limit 64 --user "${SANDBOX_UID:-$(id -u)}:${SANDBOX_GID:-$(id -g)}" -v "$COPIES_VOLUME:/copy:ro" --entrypoint timeout "$seed_image" -k 2 30 "$@"
}
# copies_volume_size <n> <name>: prints how much room it takes, or ?.
copies_volume_size() {
  local size=""
  copies_volume "$1" "$2" && _copies_volume_read du -sh /copy && (( ${#COPIES_OUT[@]} > 0 )) && read -r size _ <<< "${COPIES_OUT[-1]}"
  size="${size%%[!0-9.,A-Za-z]*}"
  printf '%s' "${size:-?}"
}

# copies_where, copies_elsewhere: after copies_describe or copies_inspect, for the two tools that remove
# sets. The first prints the names of the set's copies, with the volume of each that is in one; the
# second, for each volume in another Docker, or not on record, what a removal does with it, or nothing.
copies_where() {
  local name text=""
  for name in "${COPIES_NAMES[@]}"; do
    text+="${text:+, }$name"
    case "${COPIES_IN_VOLUME[/$name]:-}" in
      there|gone) _copies_read "$COPIES_PROJECT/.sets/$1/volume.$name" && text+=" in the volume ${_copies_text% *}" ;;
      elsewhere*) name="${COPIES_IN_VOLUME[/$name]#* }"; text+=" in the volume ${name% *}" ;;
    esac
  done
  printf '%s' "$text"
}
copies_elsewhere() {
  local name text=""
  for name in "${COPIES_NAMES[@]}"; do
    [[ "${COPIES_IN_VOLUME[/$name]:-}" == elsewhere* ]] || continue
    if [[ "${COPIES_IN_VOLUME[/$name]}" == *'?' ]]; then
      text+="The volume of the copy $(_ac_term "$name") is not on record, so nobody can say which one it is. It stays, with what is in it. If it is in this Docker, ./copies.sh gc names it, with the command that removes it."$'\n'
      continue
    fi
    name="${COPIES_IN_VOLUME[/$name]#* }"
    text+="The volume ${name% *} is in the Docker ${name#* }, and stays there. Only what is on record here goes, and then nothing knows of it any more. If you have only switched to another Docker: with that one again, the set is as it was."$'\n'
  done
  printf '%s' "$text"
}

# ── Making a copy ────────────────────────────────────────────────────────────
# copy-make.sh makes it, in a container of the helper image that has the base read-only, the new
# volume, a folder for the settings, and nothing else of this computer. A repository can bring git
# to run a program there. So it is shut in as copy-wall.sh shuts in its own, and what it leaves is
# looked at in a second container, once the first is gone.

# _copies_box <what for> <seconds> <option>…: sets the list _copies_boxed to a docker run with all
# that every such container gets, up to its image and the time it has. _copies_box_name is its name.
_copies_boxed=() _copies_box_name="" _copies_seccomp=""
_copies_box() {
  local mem="${REPO_HELPER_MEMORY:-4g}" seconds="$1"; shift
  _copies_boxed=()
  [[ "$mem" =~ ^[1-9][0-9]*[kKmMgG]?$ ]] || { _copies_text="REPO_HELPER_MEMORY is not a size such as 4g: $mem"; return 1; }
  _copies_box_name="ai-containers-copying-$$-$BASHPID-$RANDOM$RANDOM"
  # Without a name git asks for the machine's own in a network that is not there, 5 s each time.
  _copies_boxed=(docker run --rm --pull=never --name "$_copies_box_name" --network none --ipc none --read-only --tmpfs /tmp
    --cap-drop ALL --security-opt no-new-privileges --security-opt "seccomp=$_copies_seccomp" ${_copies_image_opt:+"$_copies_image_opt"}
    --memory "$mem" --memory-swap "$mem" --pids-limit 512 --log-driver none --no-healthcheck --hostname copy.localdomain
    -e TMPDIR=/tmp -e HOME=/tmp --workdir / "$@" --entrypoint timeout "$seed_image" -k 5 "$seconds")
}
# _copies_unbox: ends the container that was started last, where this launch is ended.
_copies_unbox() {
  [[ -n "$_copies_box_name" ]] || return 0
  copies_run 20 docker rm -f "$_copies_box_name" || true
  _copies_box_name=""
}

# _copies_volume_gone <n> <name>: removes the volume of half a copy, and then what is on record of
# it. 1 where the volume stays or nobody can tell: then the record does, too.
_copies_volume_gone() {
  local state=0 recs="${COPIES_PROJECT:?}/.sets/${1:?}"
  _copies_volume_state "$1" "$2" || state=$?
  if (( state == 0 )); then copies_run 60 docker volume rm "$COPIES_VOLUME" || return 1
  elif (( state == 2 )) && [[ "$_copies_elsewhere" != "?" ]]; then return 1; fi
  _copies_away "$recs/container/$2" || return 1
  _copies_forget "$1" "$2"
  # That one last: without it, what is left here would look like a copy whose record is lost.
  rm -f -- "${recs:?}/source.${2:?}" "${recs:?}/volume.$2" && rm -f -- "${recs:?}/making.$2"
}
# _copies_volumes_half <folder with the records of a set> <name>, of one without original.<name>:
# whether it is half a copy, which somebody was at, and is not any more.
_copies_volumes_half() {
  _copies_read "$1/making.$2" && _copies_is_line "$_copies_text" && ! _copies_alive "$_copies_text"
}
# _copies_volumes_tidy <n>, of a set that this launch holds: removes each half copy.
_copies_volumes_tidy() {
  local rec name state volume
  for rec in "${COPIES_PROJECT:?}/.sets/${1:?}"/volume.*; do
    name="${rec##*/volume.}"
    [[ ( -e "$rec" || -L "$rec" ) && ! -e "${rec%/*}/original.$name" && ! -L "${rec%/*}/original.$name" ]] && _copies_named "$name" || continue
    state=0; _copies_volume_state "$1" "$name" || state=$?
    # A whole copy whose record is lost stays, with what is in it, for as long as it is there.
    (( state == 1 )) || _copies_volumes_half "${rec%/*}" "$name" || continue
    if ! _copies_volume_gone "$1" "$name"; then _copies_say "set $1: half a copy of $(_ac_term "$name") is left in a Docker volume, and could not be removed ($COPIES_VOLUME)"
    elif (( state != 1 )); then
      volume=""; (( state == 0 )) || volume=", but for its volume, which is not on record. ./copies.sh gc names it"
      _copies_say "set $1: half a copy of $(_ac_term "$name"), left by a launch that was stopped, is removed$volume"
    fi
  done
  _copies_volumes_mark "$1"
}
# _copies_volumes_lost <n>, after _copies_list: a record for each volume of the set that is neither a
# listed copy's nor half a copy's, since original.<name> is lost, or cannot be read. Their names
# go into _copies_lost. It does not ask docker.
#   volume.<name> can be lost with it. Then path.<name> or made.<name> tells that there was a copy; and where
# folder.<name> is not there, nor a folder, it was in a volume.
_copies_lost=()
_copies_volumes_lost() {
  local rec name i volume recs="$COPIES_PROJECT/.sets/$1"
  local -A listed=()
  _copies_lost=()
  for i in "${!_copies_names[@]}"; do listed[/${_copies_names[i]}]="${_copies_volumes[i]:-folder}"; done
  for rec in "$recs"/volume.* "$recs"/path.* "$recs"/made.*; do
    [[ -e "$rec" || -L "$rec" ]] || continue
    name="${rec##*/}"; name="${name#*.}"
    if [[ "$rec" == "$recs"/volume.* ]]; then
      [[ "${listed["/$name"]:-}" != 1 ]] || continue
      [[ -e "$recs/original.$name" || -L "$recs/original.$name" ]] || ! _copies_volumes_half "$recs" "$name" || continue
    else
      [[ -z "${listed["/$name"]:-}" && ! -e "$recs/volume.$name" && ! -L "$recs/volume.$name" && ! -e "$recs/making.$name" && ! -e "$recs/folder.$name" ]] || continue
      [[ ! -e "$COPIES_PROJECT/$1/$name" && ! -L "$COPIES_PROJECT/$1/$name" ]] && ! _copies_read "$recs/original.$name" || continue
    fi
    listed["/$name"]="lost"
    volume=" is not on record either"; ! _copies_volume_record "$recs" "$name" || volume=": $(copies_shown "${_copies_text% *}" 160)"
    _copies_lost+=("$name")
    _copies_unread "$(copies_shown "$name")" "its record is lost, or cannot be read. Its Docker volume$volume"
  done
}
# _copies_volumes_any <n>, after _copies_list and _copies_volumes_lost: whether the set has a copy in a
# volume, or half of one, also where the volume is not on record.
_copies_volumes_any() {
  local rec
  ! _copies_in_volumes && (( ${#_copies_lost[@]} == 0 )) || return 0
  for rec in "$COPIES_PROJECT/.sets/$1"/volume.*; do [[ ! -e "$rec" && ! -L "$rec" ]] || return 0; done
  return 1
}
# _copies_volumes_mark <n>: takes the file for older launchers away where the set has none any more.
_copies_volumes_mark() {
  local file="${COPIES_PROJECT:?}/${1:?}/$_copies_volumes_file"
  local -a _copies_found=()                                  # what _copies_volumes_lost adds to it is not asked for
  [[ ! -L "$COPIES_PROJECT/$1" ]] || return 1
  _copies_list "$1"; _copies_volumes_lost "$1"
  _copies_volumes_any "$1" || [[ ! -f "$file" || -L "$file" ]] || rm -f -- "${file:?}"
}
_copies_volumes_text='A copy of this set is in a Docker volume, not in this folder.
Because of this file an older version of ai-containers, which does not know of that, leaves the
set alone. It goes with the volume. .sets/NUMBER/volume.NAME, beside this folder, has the name of the
volume. To go on in the set: ./runme.sh --copy NUMBER. To see what is in it: ./copies.sh list'

# What the container that looks runs: with the functions of copy-make.sh that say what a copy may have.
#   After a copying: all that _copies_made_prog looks at. In a copy that is there: whether .git and
# the git directories of its submodules are where the settings go; an agent can have put anything
# there. Then each place that something is mounted over is made what it has to be, and what is in it stays:
# hooks that an agent wrote there are below the mount for the next container, and nobody else runs
# them, but whoever opens the volume by hand can see them. Docker makes one
# that is not there, but as root and empty, and git does not start with an empty commondir. It
# prints a line "place <path below .git, with a / behind it>" for each git directory, and the moment.
# shellcheck disable=SC2016  # the shell that is started expands it
_copies_volume_prog='
export LC_ALL=C; shopt -s nullglob dotglob
new="$1" copy="$2" side="$3" made="$4" typed="$5" judge="$6" since="$7" at_place="$8"; shift 8
printf -v nl "\n"; places=()
if [[ -n "$new" ]]; then bash -c "$made" _ "$copy" "$side" "$TMPDIR/kept" "$typed" || exit $?
else eval "$judge" && declare -F made_with up_two shown >/dev/null || { echo "copy-judge.sh does not say what a copy was made with"; exit 1; }; fi
[[ -d "$copy/.git" && ! -L "$copy/.git" ]] || { printf "is no folder\n.git\n"; exit 3; }
no() { printf "cannot be made a place to mount at\n%s\n" ".git/$1"; exit 3; }
for place; do
  at="$copy/.git/$place" way="$copy/.git" rest="$place"
  # Each has to be where it was: the settings go over it by its name, and git into it by itself.
  while [[ -n "$rest" ]]; do
    way+="/${rest%%/*}" rest="${rest#*/}"
    [[ -d "$way" && ! -L "$way" ]] || { printf "is not where it was when the copy was made\\n%s\\n" ".git/${place%/}"; exit 3; }
  done
  for f in config commondir config.worktree; do
    [[ ! -d "$at$f" || -L "$at$f" ]] || { chmod -R u+rwx "$at$f"; rm -rf "$at$f"; } || no "$place$f"
    [[ ! -L "$at$f" && ( ! -e "$at$f" || -f "$at$f" ) ]] || rm -f "$at$f" || no "$place$f"
  done
  [[ -e "$at"config ]] || : > "$at"config || no "$place"config
  [[ -f "$at"commondir && "$(od -An -tx1 -N 4 "$at"commondir | tr -d " \n")" == 2e2f0a ]] || { rm -f "$at"commondir; printf "./\n" > "$at"commondir; } || no "$place"commondir
  [[ -f "$at"config.worktree && ! -s "$at"config.worktree ]] || { rm -f "$at"config.worktree; : > "$at"config.worktree; } || no "$place"config.worktree
  [[ -d "$at"hooks && ! -L "$at"hooks ]] || { rm -f "$at"hooks; mkdir "$at"hooks; } || no "$place"hooks
  printf "place %s\n" "$place"; places+=("$place")
done
f="$copy/.git/.ai-containers-moment"; rm -rf "$f"; : > "$f" || no .ai-containers-moment
printf "moment %s\n" "$(gnustat -c %.9Y "$f" 2>/dev/null || stat -c %.9Y "$f" 2>/dev/null || stat -f %Fm "$f")"
rm -f "$f"
# What is said, and not changed. No git is asked, and nothing that is read here is followed.
[[ -z "$new" ]] || exit 0
# Of any submodule and linked worktree, wherever its git directory lies in there.
n=0
while IFS= read -r -d "" f; do
  [[ -f "$f" && ! -L "$f" ]] || continue
  many="$(head -c 1048576 "$f" | grep -acE "^[[:space:]]*(x|exec)[[:space:]]")" || many=0
  [[ "$many" != 0 ]] || continue
  n=$(( n + 1 )); (( n <= 3 )) || continue
  way="${f%/*}/head-name"; to=""; [[ ! -f "$way" || -L "$way" ]] || to="$(head -c 1024 "$way" | tr -d "\000")"; to="${to%%"$nl"*}"
  [[ "$to" == refs/heads/?* ]] || to=refs/heads/
  f="${f#"$copy"/}"
  printf "todo %s %s %s\n" "$many" "$(printf %s "${to#refs/heads/}" | tr " " "?")/" "${f//"$nl"/?}"
done < <(find "$copy/.git" -path "$copy/.git/objects" -prune -o -path "*/rebase-merge/git-rebase-todo" -print0 2>/dev/null | LC_ALL=C sort -z)
(( n <= 3 )) || printf "todos %s\n" "$(( n - 3 ))"
# Which git directories are in .git besides those: by the rule of copy-judge.sh, whose words these are.
declare -A PLACES=(); ROOT="$copy" MADE_WITH="$side/mounts" TMP="${TMPDIR:-/tmp}"
unread() { printf "odd %s\n" "${2//"$nl"/?}"; }
made_with
# changed <git directory>: whether its HEAD, its settings or its hooks are newer than the copy.
changed() {
  local x at
  for x in "$1"/HEAD "$1"/config "$1"/commondir "$1"/config.worktree "$1"/hooks "$1"/hooks/*; do
    [[ -e "$x" || -L "$x" ]] || continue
    at="$(gnustat -c %Z "$x" 2>/dev/null || stat -c %Z "$x" 2>/dev/null || stat -f %c "$x")"
    [[ "$at" =~ ^[0-9]+$ ]] && (( at <= since )) || return 0
  done
  return 1
}
n=0
while IFS= read -r -d "" f; do
  # A git directory by another name: git goes by it in that very folder. One that is in the
  # repository, as something for its tests, is none that a container has made.
  if [[ "${f##*/}" == HEAD ]]; then
    way="${f%/HEAD}"
    [[ "$way" != "$copy" ]] && [[ -x "$way/objects" || -L "$way/objects" || -e "$way/commondir" || -L "$way/commondir" ]] && changed "$way" || continue
    way="${way#"$copy"/}"; n=$(( n + 1 )); (( n > 3 )) || printf "other %s\n" "${way//"$nl"/?}"
    continue
  fi
  way="${f%/.git}" way="${way#"$copy"/}" own=""
  if [[ -f "$f" && ! -L "$f" ]]; then
    to="$(head -c 4096 "$f" | tr -d "\000")"
    to="${to%%"$nl"*}" to="${to#gitdir: }"
    # To the byte as git writes it: git takes all that is in there for the path, but for the last line end.
    printf "gitdir: %s\n" "$to" | cmp -s - "$f" || to=""
    # As the container has it, or from the folder that it is in.
    ups=""; rest="$way/"; while [[ -n "$rest" ]]; do ups+=../ rest="${rest#*/}"; done
    case "$to" in "$at_place"/.git/*) to="${to#"$at_place"/.git/}" ;; "$ups".git/*) to="${to#"$ups".git/}" ;; *) to="" ;; esac
    if [[ "$to" =~ ^worktrees/[^/]+$ && "$to" != */. && "$to" != */.. ]]; then
      g="$copy/.git/$to"
      [[ ! -d "$g" || -L "$g" || -L "$copy/.git/worktrees" || ! -f "$g/commondir" || -L "$g/commondir" || "$(od -An -v -tx1 -N 7 "$g/commondir" | tr -d " \n")" != 2e2e2f2e2e0a ]] || own=1
    elif [[ "$to" == modules/* && "/$to/" != */../* ]]; then
      for place in "${places[@]}"; do [[ "$to/" != "$place" ]] || own=1; done
    fi
  fi
  [[ -z "$own" ]] || continue
  n=$(( n + 1 )); (( n > 3 )) || printf "other %s\n" "${way//"$nl"/?}"
done < <(cd "$copy" && find . -path ./.git -prune -o -name .git -print0 -prune -o -name HEAD -print0 2>/dev/null | LC_ALL=C sort -z | while IFS= read -r -d "" f; do printf "%s\0" "$copy/${f#./}"; done)
(( n <= 3 )) || printf "others %s\n" "$(( n - 3 ))"'

# _copies_volume_look <n> <name> [new]: that, of the volume in COPIES_VOLUME. Sets _copies_moment_is,
# and _copies_places_of for copies_settings. 1 where something is not as it should be, 2 where it
# could not be looked at, with why in _copies_text.
declare -gA _copies_places_of=()
_copies_moment_is=""
_copies_odd=() _copies_odd_more=0 _copies_todo=() _copies_todo_more=0 _copies_added_gits=()      # for _copies_say_odd
_copies_volume_look() {
  local rc=0 side="$COPIES_PROJECT/.sets/$1/container/$2" line said="" typed="" judge="" since=0 at="" n branch where
  local -a places=() marks=() binds=()
  unset "_copies_places_of[/$1/$2]"
  _copies_moment_is=""
  ! _copies_read "$COPIES_PROJECT/.sets/$1/path.$2" || at="$_copies_text"
  _copies_odd=() _copies_odd_more=0 _copies_todo=() _copies_todo_more=0 _copies_added_gits=()
  _copies_read "$side/mounts" || { _copies_text="$side/mounts: which settings it was made with is not on record"; return 2; }
  while IFS= read -r line; do [[ "$line" != *config ]] || places+=("${line%config}"); done <<< "$_copies_text"
  if [[ -n "${3:-}" ]]; then
    typed="$(_copies_enter 2>/dev/null && awk '/^(typed|yes_or_no|plain)\(\) \{/ { on = 1 } on { print } /^}/ || (on && /^[a-z_]+\(\) \{.* \}$/) { on = 0 }' ./copy-make.sh)" || typed=""
  else
    judge="$(_copies_enter 2>/dev/null && awk '/^(made_with|up_two|shown)\(\) \{/ { on = 1 } on { print } /^}/ || (on && /^[a-z_]+\(\) \{.* \}$/) { on = 0 }' ./copy-judge.sh)" || judge=""
    ! _copies_read "$COPIES_PROJECT/.sets/$1/made.$2" || ! _copies_is_moment "$_copies_text" || since="${_copies_text%%.*}"
  fi
  docker_bind binds "$side" /side ro "The folder for the settings" || { _copies_text="docker cannot be given $side"; return 2; }
  _copies_marks "$1" marks
  _copies_box 300 "${marks[@]}" --user "$_copies_user" -v "$COPIES_VOLUME:/copy" "${binds[@]}" || return 2
  copies_run 330 "${_copies_boxed[@]}" bash -c "$_copies_volume_prog" _ "${3:-}" /copy /side "$_copies_made_prog" "$typed" "$judge" "$since" "$at" "${places[@]}" || rc=$?
  _copies_box_name=""
  # What is wrong are its last two lines: a git directory that is as it should be has one before them.
  if (( rc == 3 && ${#COPIES_OUT[@]} > 1 )); then _copies_text="$(copies_shown "${COPIES_OUT[-1]}" 300) ${COPIES_OUT[-2]}"; return 1
  elif (( rc != 0 )); then _copies_text="$(_ac_term "${COPIES_OUT[0]:-that took longer than 5 minutes}")"; return 2; fi
  for line in "${COPIES_OUT[@]}"; do
    case "$line" in "place "*) said+="${line#place }|" ;; "moment "*) _copies_moment_is="${line#moment }" ;;
      "todo "*) read -r _ n branch where <<< "$line"; [[ ! "$n" =~ ^[0-9]+$ ]] || _copies_todo+=("$n $(copies_shown "$branch" 100) $(copies_shown "$where" 200)") ;;
      "todos "*) [[ ! "${line#todos }" =~ ^[0-9]+$ ]] || _copies_todo_more="${line#todos }" ;;
      "odd "*) line="${line#odd }"; _copies_added_gits+=("$(_ac_term "${line:0:300}")") ;;
      "other "*) _copies_odd+=("$(copies_shown "${line#other }" 160)") ;;
      "others "*) [[ ! "${line#others }" =~ ^[0-9]+$ ]] || _copies_odd_more="${line#others }" ;;
    esac
  done
  [[ "$said" == "|"* ]] && _copies_is_moment "$_copies_moment_is" || { _copies_text="the look at it ended without a word"; return 2; }
  # What a launch puts over those of each git directory. Here, and not where they are asked for: by
  # then a launch can have noted when each thing that it mounts was last changed.
  if [[ ! -e "$side/commondir" && ! -L "$side/commondir" ]]; then _copies_put "$side/commondir" ./ || return 2; fi
  if [[ ! -e "$side/config.worktree" && ! -L "$side/config.worktree" ]]; then ( set -o noclobber; : > "$side/config.worktree" ) 2>/dev/null || { _copies_text="nothing can be written to $side"; return 2; }; fi
  _copies_places_of[/$1/$2]="$said"
}
# _copies_say_odd <n> <original>: what that look has seen in a copy that is taken again, and that the
# read-only settings do not reach: commands that wait in a stopped rebase, git directories in its .git
# that it was not made with, and folders in it where git goes by settings that a container has
# written. With such things in it a set is not free: somebody has asked for it by its number.
_copies_say_odd() {
  local one n branch where text
  for one in "${_copies_todo[@]}"; do
    IFS=' ' read -r n branch where <<< "$one"
    branch="${branch%/}" text="$n commands" one=them; (( n > 1 )) || { text="1 command" one=it; }
    _copies_say "a rebase${branch:+ of $branch} is stopped in the copy of $2 in set $1, and its list has $text, which git rebase --continue in the container runs. Look at $one first: $where. git rebase --abort there runs none, and puts ${branch:-the branch} back to where it was"
  done
  (( _copies_todo_more == 0 )) || _copies_say "and $_copies_todo_more more of such a rebase: look for git-rebase-todo below .git"
  for one in "${_copies_added_gits[@]}"; do _copies_say "in the copy of $2 in set $1, $one. git can go by settings and hooks there that a container has written, also by itself, as when it fetches"; done
  (( ${#_copies_odd[@]} > 0 )) || return 0
  printf -v text '%s, ' "${_copies_odd[@]}"; text="${text%, }"; (( _copies_odd_more == 0 )) || text+=", and $_copies_odd_more more"
  _copies_say "in the copy of $2 in set $1 there are folders that a container has made, or git there has written anew, and git goes by other settings than the copy's in: $text"
}
# _copies_marks <n> <list>: the labels of a container that works for set <n>: it is in use as long.
_copies_marks() {
  local -n _cm_out="$2"
  _cm_out=(--label "ai-containers.copyset=${COPIES_PROJECT##*/}/$1" --label "ai-containers.copying=${COPIES_PROJECT##*/}/$_copies_me" --label "ai-containers.owner=$_copies_owner")
}

COPIES_NAME="" COPIES_ADDED="" _copies_owner="" _copies_user=""
_copies_repo_making=""                # "<n> <name> <base>" while this launch makes a copy
copies_ensure_repo() {
  local rc=0
  _copies_repo_make "$@" || rc=$?
  _copies_repo_over
  (( rc != 1 && rc != 2 )) || copies_read_on
  return "$rc"
}
# _copies_repo_over: what a launch leaves that is ended while it makes a copy, or could not.
_copies_repo_over() {
  local n name base
  [[ -n "$_copies_repo_making" ]] || return 0
  # A signal can come while a read is at work that has an IFS of its own, and that holds in here then.
  IFS=' ' read -r n name base <<< "$_copies_repo_making"
  _copies_repo_making=""
  _copies_unbox
  # Only what this launch was making. One that it has taken again can lose its record meanwhile.
  if [[ -e "${COPIES_PROJECT:?}/.sets/$n/volume.$name" && ! -e "$COPIES_PROJECT/.sets/$n/original.$name" ]] \
    && _copies_read "$COPIES_PROJECT/.sets/$n/making.$name" && [[ "$_copies_text" == "$_copies_me" ]]; then
    _copies_docker_id=""
    _copies_volume_gone "$n" "$name" || true
    _copies_volumes_mark "$n" || true
    rmdir "$COPIES_PROJECT/$n" "$COPIES_PROJECT/.sets/$n/container" 2>/dev/null || true
  fi
  [[ ! -d "${_copies_seccomp%/*}" || "$_copies_seccomp" != "$COPIES_PROJECT/.sets/"* ]] || rm -rf -- "${_copies_seccomp%/*}"
  repo_base_release "$base"
}
_copies_repo_make() {
  local n="${1:?}" repo="${2:?}" base="${3:?}" place="$4" recs="${COPIES_PROJECT:?}/.sets/$1" at="@$2" source rec name="" state rc=0 tools line said="" other=""
  local -a flags=() marks=() binds=()
  COPIES_VOLUME="" COPIES_NAME="" COPIES_ADDED="" _copies_docker_id=""
  _copies_wishes flags || return 1
  if _copies_busy "$n" || [[ -z "$_copies_own" ]]; then _copies_error "set $n is not this launch's, so nothing is made in it"; return 1; fi
  if ! _copies_owner="$(ai_containers_owner_id 2>/dev/null)" || [[ -z "$_copies_owner" ]]; then
    _copies_error "the id of your home cannot be known or made (~/.ai-containers/project-id.key), so nobody could tell later whose the volume of $at is. See to that, and launch again"
    return 1
  fi
  _copies_user="${SANDBOX_UID:-$(id -u)}:${SANDBOX_GID:-$(id -g)}"
  copies_run 20 docker volume inspect --format '{{if .Labels}}{{index .Labels "ai-containers.source"}}{{end}}' "$base" || rc=$?
  if (( rc != 0 )); then
    if [[ "$rc" != 124 && "${COPIES_OUT[*],,}" == *"no such volume"* ]]; then
      _copies_error "the volume of $at, $base, is not there. ./repo.sh list shows what is"; return 1
    fi
    _copies_error "docker does not say whether the volume of $at is there"; return 2
  fi
  source="${COPIES_OUT[0]:-}"
  if ! copies_image; then _copies_error "the image $seed_image is not there, and $at cannot be copied without it"; return 1; fi

  # The copy that is there.
  for rec in "$recs"/original.*; do
    _copies_read "$rec" && [[ "$_copies_text" == "$at" ]] || continue
    name="${rec##*/original.}"
    _copies_named "$name" || continue
    if _copies_read "$recs/source.$name" && [[ -n "$source" && "$_copies_text" != "$source" ]]; then other="$name" name=""; continue; fi
    state=0; _copies_volume_state "$n" "$name" || state=$?
    if (( state == 2 )); then _copies_error "set $n has a copy of $at, and it cannot be told what is with it: $(_ac_term "$_copies_text")"; return 2; fi
    if (( state == 0 )); then
      _copies_seccomp_file "$n" || return 1
      _copies_repo_making="$n $name $base"
      _copies_volume_look "$n" "$name" || rc=$?
      if (( rc != 0 )); then _copies_error "the copy of $at in set $n cannot be mounted: $(_ac_term "$_copies_text"). Take another set: $(copies_again new)"; return "$rc"; fi
      if ! _copies_read "$recs/path.$name" || [[ "$_copies_text" != "$place" ]]; then
        _copies_put "$recs/path.$name" "$place" replace || { _copies_unrecorded; return 1; }
      fi
      _copies_say_odd "$n" "$at"
      _copies_say_other "$n" "$at" "$other" "$name"
      _copies_say_lost "$n" "$at" "another copy, $name" "$name"
      COPIES_NAME="$name"
      return 0
    fi
    _copies_say "the volume of set $n's copy of $at is gone from this Docker, and what was in it is lost. A new copy is made"
    rm -f -- "${rec:?}"
    _copies_volume_gone "$n" "$name" || { _copies_error "what is on record of it cannot be removed: $(_ac_term "$recs")"; return 1; }
    name=""
  done
  if ! _copies_free_name "$n" "$at" name; then _copies_error "something else is in the place of the copy of $at in set $n. Take another set: $(copies_again new)"; return 1; fi

  repo_base_claim "$base" copying || { _copies_error "$at cannot be copied now: ${BASE_HOLDER:-nobody can tell whether somebody writes to it}. Launch again when that is over"; repo_base_release "$base"; return 1; }
  _copies_repo_making="$n $name $base"
  # Whoever removes a base claims it as well. Before, it can have gone since it was asked for, and docker
  # would make an empty one of its name.
  copies_run 20 docker volume inspect "$base" || { _copies_error "the volume of $at, $base, is not there any more, or docker does not say. ./repo.sh list shows what is"; return 1; }
  _copies_docker || { _copies_error "$at cannot be copied: $(_ac_term "$_copies_text")"; return 2; }
  _copies_seccomp_file "$n" || return 1
  COPIES_VOLUME="${repo_volume_prefix}-copy-$repo-$(LC_ALL=C tr -dc a-z0-9 < /dev/urandom 2>/dev/null | head -c 12)" || true
  [[ "$COPIES_VOLUME" =~ -[a-z0-9]{12}$ ]] || { _copies_error "the system gives no random numbers, so there is no name for a volume"; COPIES_VOLUME=""; return 1; }
  # In this order: whoever finds one of these alone knows what it is.
  [[ -d "$COPIES_PROJECT/$n" && ! -L "$COPIES_PROJECT/$n" ]] || mkdir -m 700 -- "$COPIES_PROJECT/$n" || return 1
  [[ -e "$COPIES_PROJECT/$n/$_copies_volumes_file" ]] || _copies_put "$COPIES_PROJECT/$n/$_copies_volumes_file" "${_copies_volumes_text//NUMBER/$n}" || { _copies_unrecorded; return 1; }
  _copies_put "$recs/making.$name" "$_copies_me" && _copies_put "$recs/volume.$name" "$COPIES_VOLUME $_copies_docker_id" || { _copies_unrecorded; return 1; }
  { [[ -d "$recs/container" && ! -L "$recs/container" ]] || mkdir -m 700 -- "$recs/container"; } && mkdir -m 700 -- "$recs/container/$name" || return 1
  _copies_read "$COPIES_PROJECT/.sets/project" || true
  copies_run 60 docker volume create --label ai-containers.copy=1 --label "ai-containers.repo=$repo" --label "ai-containers.owner=$_copies_owner" \
    --label "ai-containers.launch-dir=$_copies_text" --label "ai-containers.copies-dir=${COPIES_PROJECT%/*}" "$COPIES_VOLUME" \
    || { _copies_error "docker made no volume for the copy of $at: $(_ac_term "${COPIES_OUT[0]:-no answer}")"; return 1; }

  # A new volume is root's. Nothing of the repository is in there yet.
  _copies_marks "$n" marks
  _copies_box 60 "${marks[@]}" --cap-add CHOWN --cap-add FOWNER --user 0:0 -v "$COPIES_VOLUME:/copy" || { _copies_error "$at cannot be copied: $_copies_text"; return 1; }
  copies_run 90 "${_copies_boxed[@]}" bash -c 'chown "$1" "$2" && chmod 700 "$2"' _ "$_copies_user" /copy || rc=$?
  _copies_box_name=""
  (( rc == 0 )) || { _copies_error "the volume for the copy of $at could not be given to you: $(_ac_term "${COPIES_OUT[0]:-no answer}")"; return 1; }

  # copy-make.sh, and what it reads beside it.
  tools="${_copies_seccomp%/*}/engine"
  line="$(mkdir -m 700 -- "$tools" 2>&1 && _ac_take "$_copies_here" "$_copies_here_id" "$tools" copy-make.sh sandbox-common.sh bash-floor.sh tools-lib.sh)" || { _copies_error "what makes a copy cannot be taken. ${line:-nothing can be written to $tools}"; return 1; }
  docker_bind binds "$tools" /engine ro "What makes a copy" && docker_bind binds "$recs/container/$name" /side "" "The folder for the settings" \
    || { _copies_error "docker cannot be given what makes a copy"; return 1; }
  said="$(( ${SANDBOX_COPIES_MINUTES:-60} * 60 + 300 ))"
  _copies_box "$said" "${marks[@]}" --label "ai-containers.base-copying=$base" --user "$_copies_user" ${SANDBOX_COPIES_MINUTES:+-e "SANDBOX_COPIES_MINUTES=$SANDBOX_COPIES_MINUTES"} \
    -v "$base:/@$repo:ro" -v "$COPIES_VOLUME:/copy" "${binds[@]}" || { _copies_error "$at cannot be copied: $_copies_text"; return 1; }
  repo_base_still "$base" || { _copies_error "what kept others from the volume of $at meanwhile has ended, as where docker was started anew, so it is not copied. Launch again"; _copies_box_name=""; return 1; }
  copies_run "$(( said + 30 ))" "${_copies_boxed[@]}" bash /engine/copy-make.sh "/@$repo" /copy --for-container=/side "${flags[@]}" || rc=$?
  (( rc != 124 )) || _copies_unbox
  _copies_box_name=""
  # It names files and settings that an agent wrote.
  line=""; (( ${#COPIES_OUT[@]} == 0 )) || line="${COPIES_OUT[-1]}"
  if (( rc == 3 )) && [[ "$line" =~ ^(not-git|not-top|no-origin)$ ]]; then
    # No command that would take along what is in there alone.
    if [[ "$line" == no-origin ]]; then _copies_error "$at has no remote named origin, and only what has one can be copied, so nothing is launched. A container can have removed that. All else can be in its volume still"
    else _copies_error "there is no whole repository in the volume of $at, so nothing is launched. A container can have damaged it"; fi
    printf '       Before you make it anew with ./repo.sh reset %s, save what containers have left in it and never pushed.\n' "$repo" >&2
    return 1
  fi
  for line in "${COPIES_OUT[@]}"; do printf '  | %s\n' "$(_ac_term "$line")" >&2; done
  if (( rc != 0 )); then _copies_error "$at could not be copied (status $rc), so nothing is launched"; return 1; fi

  _copies_volume_look "$n" "$name" new || rc=$?
  if (( rc == 1 )); then _copies_error "the copy of $at is not what it should be: $(_ac_term "$_copies_text"). Something in the repository can have brought that about, so the copy is removed, and nothing is launched"; return 1
  elif (( rc != 0 )); then _copies_error "the copy of $at could not be looked at, so it is removed, and nothing is launched: $(_ac_term "$_copies_text"). Try again"; return 1; fi
  _copies_put "$recs/path.$name" "$place" && _copies_put "$recs/made.$name" "$_copies_moment_is" && { [[ -z "$source" ]] || _copies_put "$recs/source.$name" "$source"; } \
    && _copies_put "$recs/original.$name" "$at" || { _copies_unrecorded; return 1; }
  rm -f -- "${recs:?}/making.$name" "${recs:?}/judged"
  _copies_say_other "$n" "$at" "$other" "$name"
  _copies_say_lost "$n" "$at" "a new copy, $name"
  # shellcheck disable=SC2034  # for whoever launches
  COPIES_NAME="$name" COPIES_ADDED=1
}
# _copies_say_other <n> <original> <name of the other copy, or nothing> <name>: where the name was
# another repository's before. Not by the addresses, which can have a password in them.
_copies_say_other() {
  [[ -z "$3" ]] || _copies_say "set $1 also has a copy of another repository, which was called $2 before. That one stays, as $(_ac_term "$3"); this launch works in $(_ac_term "$4"). ./copies.sh list shows both"
}
# _copies_say_lost <n> <original> <the copy that the launch works in> [<name of one taken again>]: whoever
# goes back to a set by its number wants the work in it, and that can be in a copy whose record is
# lost. By its name it is known. The record of the one taken again can go while it is looked at.
_copies_say_lost() {
  local name volume
  local -a _copies_found=()                                  # as above
  _copies_list "$1"; _copies_volumes_lost "$1"
  for name in "${_copies_lost[@]}"; do
    [[ "$name" == "${2#@}" || "$name" == "$(LC_ALL=C workcopy_tag "$2")" ]] || continue
    volume="a Docker volume that is not on record,"; ! _copies_volume_record "$COPIES_PROJECT/.sets/$1" "$name" || volume="the Docker volume $(copies_shown "${_copies_text% *}" 160),"
    if [[ "$name" == "${4:-}" ]]; then
      _copies_say "the record of the copy of $2 in set $1 went while this launch looked at it. The launch works in that copy. It is in $volume and no launch takes the set by itself any more"
      continue
    fi
    _copies_say "set $1 has one more copy of $2, but its record is lost, or cannot be read. It is in $volume and stays there with what is in it. This launch works in $(_ac_term "$3"). ./copies.sh list shows both"
  done
}

# copies_settings <n> <name>: sets COPIES_SETTINGS: a path on this computer, and the place below the
# copy's .git that it goes over, read-only, one after the other. After copies_ensure_repo for that
# copy, in the same process: by its look it is known that all of them are there. 1 where that
# was not, or where something is not as it was made, which it says.
#   The two files besides the settings and hooks: git would take its settings from where an agent's
# commondir leads, and goes by a config.worktree as well (sandbox.sh). It changes nothing.
COPIES_SETTINGS=()
copies_settings() {
  local side="${COPIES_PROJECT:?}/.sets/${1:?}/container/${2:?}" rest="${_copies_places_of[/$1/$2]:-}" place f
  COPIES_SETTINGS=()
  [[ -n "$rest" ]] || { _copies_error "nobody has looked at the copy $(_ac_term "$2") of set $1 in this launch, so its settings are not mounted"; return 1; }
  while [[ -n "$rest" ]]; do
    place="${rest%%|*}" rest="${rest#*|}"
    for f in "$side/${place}config" "$side/${place}hooks" "$side/commondir" "$side/config.worktree"; do
      if [[ ! -L "$f" && -r "$f" ]] && { if [[ "$f" == */hooks ]]; then [[ -d "$f" ]]; else [[ -f "$f" ]]; fi; }; then COPIES_SETTINGS+=("$f" "$place${f##*/}"); continue; fi
      _copies_error "what set $1 keeps of the settings of $(_ac_term "$2") is not as it was made, so nothing is launched: $(_ac_term "$f"). Take another set: $(copies_again new)"
      COPIES_SETTINGS=()
      return 1
    done
  done
}

# ── Removing one ─────────────────────────────────────────────────────────────

# _copies_volumes_drop <n> [--elsewhere], of a set that this launch holds, before any of its folders
# goes: removes its volumes, each with what is on record of it. 1 where one stays, which it says; the
# set is as it was then, but for a volume that is gone already.
#   With --elsewhere what is on record goes, too, of a volume in another Docker, or of one that is not on
# record. Only where somebody was asked about that: a Docker that is merely switched to another
# context looks the same. Of half a copy it goes in any case, since no container ever had that.
_copies_volumes_drop() {
  local n="$1" recs="${COPIES_PROJECT:?}/.sets/${1:?}" i name state line
  local -a names=() _copies_found=()
  local -A listed=() may=()
  _copies_docker_id=""
  _copies_list "$n"
  for i in "${!_copies_names[@]}"; do [[ -z "${_copies_volumes[i]}" ]] || { names+=("${_copies_names[i]}"); listed[/${_copies_names[i]}]=1; }; done
  # And those whose record is lost: they were named before the question.
  _copies_volumes_lost "$n"
  names+=("${_copies_lost[@]}")
  for name in "${names[@]}"; do may["/$name"]="${2:-}"; done
  for i in "$recs"/volume.*; do
    name="${i##*/volume.}"
    [[ ( -e "$i" || -L "$i" ) && -z "${may["/$name"]+x}" ]] || continue
    names+=("$name") may["/$name"]=half
  done
  # All that can be asked before, or half a set would be gone.
  for name in "${names[@]}"; do
    state=0; _copies_volume_state "$n" "$name" || state=$?
    if (( state == 2 )); then
      [[ -n "${may["/$name"]}" && -n "$_copies_elsewhere" ]] && continue
      _copies_error "set $n cannot be removed: of its copy $(_ac_term "$name"), $(_ac_term "$_copies_text")"
      return 1
    fi
    (( state == 0 )) || continue
    if ! copies_run 20 docker ps --all --filter "volume=$COPIES_VOLUME" --format '{{.Names}}, {{.Status}}'; then
      _copies_error "set $n cannot be removed: docker does not say whether a container has the volume $COPIES_VOLUME"
      return 1
    elif (( ${#COPIES_OUT[@]} > 0 )); then
      _copies_error "set $n cannot be removed, since a container has its volume $COPIES_VOLUME: $(_ac_term "${COPIES_OUT[0]}"). Where nothing in that container is needed any more: docker rm $(_ac_term "${COPIES_OUT[0]%%,*}")"
      return 1
    fi
  done
  for name in "${names[@]}"; do
    state=0; _copies_volume_state "$n" "$name" || state=$?
    # Docker can fall silent meanwhile, and that is no volume in another one.
    if (( state == 2 )) && [[ -z "${may["/$name"]}" || -z "$_copies_elsewhere" ]]; then
      _copies_error "set $n cannot be removed whole: of its copy $(_ac_term "$name"), $(_ac_term "$_copies_text")"
      return 1
    fi
    line=""
    if [[ -n "${listed[/$name]:-}" ]]; then
      # Half a copy first: where this is stopped, the next launch goes on with it.
      _copies_read "$recs/original.$name" || return 1
      line="$_copies_text"
      _copies_put "$recs/making.$name" "$_copies_me" replace || { _copies_unrecorded; return 1; }
      rm -f -- "${recs:?}/original.$name"
    fi
    if (( state == 2 )); then
      if [[ "$_copies_elsewhere" == "?" ]]; then _copies_say "the volume of the copy $(_ac_term "$name") is not on record, and stays. ./copies.sh gc names it, if it is in this Docker"
      else _copies_say "the volume $COPIES_VOLUME stays in the Docker $_copies_elsewhere, and nothing here knows of it any more"; fi
      _copies_away "$recs/container/$name" || true
      _copies_forget "$n" "$name"
      rm -f -- "${recs:?}/source.$name" "${recs:?}/volume.$name" && rm -f -- "${recs:?}/making.$name"
    elif ! _copies_volume_gone "$n" "$name"; then
      _copies_error "docker did not remove the volume $COPIES_VOLUME: $(_ac_term "${COPIES_OUT[0]:-no answer}")"
      [[ -z "$line" ]] || { _copies_put "$recs/original.$name" "$line" && rm -f -- "${recs:?}/making.$name"; } || _copies_unrecorded
      return 1
    fi
  done
  _copies_volumes_mark "$n" || true
}
# _copies_seccomp_file <n>: a folder that is new each time, with copy-wall.sh's list of what no
# program in a container may ask the system for.
_copies_seccomp_file() {
  local dir="${COPIES_PROJECT:?}/.sets/.asked.$$.$BASHPID.$RANDOM.lists" text
  text="$(_copies_enter && awk '/^seccomp\(\) \{/ { on = 1 } on { print } /^}/ { on = 0 }' ./copy-wall.sh)" && [[ "$text" == *'"socket"'* ]] \
    && mkdir -m 700 -- "$dir" && bash -c "$text"$'\nseccomp' > "$dir/seccomp.json" && [[ -s "$dir/seccomp.json" ]] || { _copies_error "what shuts in the copying cannot be written to $(_ac_term "$COPIES_PROJECT/.sets")"; return 1; }
  _copies_seccomp="$dir/seccomp.json"
}

# ── Which there are ──────────────────────────────────────────────────────────

# copies_volumes_of <repository>, or with "" of all: sets COPIES_VOLUMES, five entries for each copy
# in a volume of this home, in any project: the volume, the set, the project's launcher directory
# (or, where that is not on record, the folder of its copies, and 2),
# the id of its Docker, and known; or lost, for a volume of this Docker that no record names, with
# no set and no directory; or away, where the folder with the records cannot be read or is not
# there, with that folder in the place of the directory. 2 where the list may lack some: docker did
# not answer, or a folder that has records could not be read. It needs no project, and says nothing.
#   The volumes are asked for before the records are read: a launch writes the record first, so what
# is made meanwhile is not taken for lost.
#   _copies_volumes_told is 1 where docker has said which volumes there are: then none is missing that is
# lost, or away.
COPIES_VOLUMES=() _copies_volumes_told=""
copies_volumes_of() {
  local rc=0 mine line dir project launcher rec name n volume from said=""
  local -a there=() dirs=()
  local -A named=() seen=() labelled=()
  COPIES_VOLUMES=() _copies_docker_id="" _copies_volumes_told=1
  mine="$(ai_containers_owner_known)" || mine=""
  if [[ -n "$mine" ]]; then
    if _copies_docker && copies_run 20 docker volume ls --filter label=ai-containers.copy=1 --filter "label=ai-containers.owner=$mine" \
      --format '{{.Name}}|{{.Label "ai-containers.repo"}}|{{.Label "ai-containers.copies-dir"}}'; then
      # Not what docker has to say besides, as of a setting of yours that it does not know.
      for line in "${COPIES_OUT[@]}"; do [[ ! "$line" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]+\| ]] || there+=("$line"); done
    else rc=2 _copies_volumes_told=""; fi
  fi
  if [[ -e "$copies_dirs_file" || -L "$copies_dirs_file" ]]; then
    [[ -f "$copies_dirs_file" && ! -L "$copies_dirs_file" ]] && { mapfile -t -n 1001 dirs < "$copies_dirs_file"; } 2>/dev/null || rc=2
    (( ${#dirs[@]} <= 1000 )) || rc=2
  fi
  for line in "${there[@]}"; do dirs+=("${line#*|*|}"); said="${line#*|}"; labelled["/${line%%|*}"]="${said%%|*}"; done
  for dir in "${dirs[@]}"; do
    [[ -n "$dir" && -z "${seen["/$dir"]:-}" ]] || continue
    seen["/$dir"]="read"
    [[ "$dir" == /* && -d "$dir" && -r "$dir" && -x "$dir" ]] || { seen["/$dir"]=closed rc=2; continue; }
    for project in "$dir"/*/.sets; do
      [[ -d "$project" && ! -L "$project" ]] || continue
      [[ -r "$project" && -x "$project" ]] || { rc=2; continue; }
      # Where it is not on record whose sets these are, their volumes are no less on record.
      launcher=""; ! _copies_read "$project/project" || launcher="$_copies_text"
      for rec in "$project"/[1-9]*/volume.*; do
        [[ -e "$rec" || -L "$rec" ]] || continue
        [[ -n "$launcher" ]] || rc=2 launcher="${project%/.sets}"
        name="${rec##*/volume.}" n="${rec%/*}"
        _copies_volume_record "$n" "$name" || { rc=2; continue; }
        volume="${_copies_text% *}" from="${_copies_text#* }"
        named["/$volume"]=1
        if _copies_read "${n:?}/original.$name" && [[ "$_copies_text" == @* ]]; then [[ -z "$1" || "$_copies_text" == "@$1" ]] || continue
        # One whose record is lost goes by the label that its volume has.
        elif _copies_volumes_half "$n" "$name" || [[ -n "$1" && "${labelled["/$volume"]:-}" != "$1" ]]; then continue; fi
        COPIES_VOLUMES+=("$volume" "${n##*/}" "$launcher" "$from" known)
      done
    done
  done
  for line in "${there[@]}"; do
    volume="${line%%|*}" said="${line#*|}" dir="${line#*|*|}"
    [[ -z "${named["/$volume"]:-}" && ( -z "$1" || "${said%%|*}" == "$1" ) ]] || continue
    copies_run 20 docker volume inspect "$volume" || { [[ "${COPIES_OUT[*],,}" == *"no such volume"* ]] || rc=2; continue; }
    # Where its folder cannot be read now, as on a disk that is not plugged in, it can well be named there.
    if [[ -n "$dir" && "${seen["/$dir"]:-}" == read ]]; then COPIES_VOLUMES+=("$volume" "" "" "$_copies_docker_id" lost)
    else COPIES_VOLUMES+=("$volume" "" "$dir" "$_copies_docker_id" away); fi
  done
  return "$rc"
}
