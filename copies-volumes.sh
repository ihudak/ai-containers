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
# What must hold is what copies-lib.sh says. So a volume that cannot be told of is never free,
# and never gone: only a clear answer of the Docker on record is one.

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
# _copies_volume_state <n> <name>: sets COPIES_VOLUME, the volume on record. 0 where it is there,
# in this Docker and with this home's label; 1 where it is gone from this Docker; 2 where nobody
# can tell, with why in _copies_text.
COPIES_VOLUME=""
_copies_volume_state() {
  local rc=0 in mine
  COPIES_VOLUME=""
  if ! _copies_read "$COPIES_PROJECT/.sets/$1/volume.$2" || [[ ! "$_copies_text" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]+\ [A-Za-z0-9_.:-]+$ ]]; then
    _copies_text="the volume that it is in is not on record"
    return 2
  fi
  COPIES_VOLUME="${_copies_text% *}" in="${_copies_text#* }"
  _copies_docker || return 2
  if [[ "$in" != "$_copies_docker_id" ]]; then
    _copies_text="its volume is in another Docker than the one that answers here. With that one again it is as it was"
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
  elif (( state == 2 )); then return 1; fi
  _copies_away "$recs/container/$2" || return 1
  _copies_forget "$1" "$2"
  rm -f -- "${recs:?}/source.${2:?}" "${recs:?}/making.$2" "${recs:?}/volume.$2"
}
# _copies_volumes_tidy <n>, of a set that this launch holds: removes each half copy.
_copies_volumes_tidy() {
  local rec name had=""
  for rec in "${COPIES_PROJECT:?}/.sets/${1:?}"/volume.*; do
    name="${rec##*/volume.}"
    [[ ( -e "$rec" || -L "$rec" ) && ! -e "${rec%/*}/original.$name" && ! -L "${rec%/*}/original.$name" ]] && _copies_named "$name" || continue
    had=""; ! _copies_volume_state "$1" "$name" || had=1
    if ! _copies_volume_gone "$1" "$name"; then _copies_say "set $1: half a copy of $(_ac_term "$name") is left in a Docker volume, and could not be removed (${COPIES_VOLUME:-its name is not on record})"
    elif [[ -n "$had" ]]; then _copies_say "set $1: half a copy of $(_ac_term "$name"), left by a launch that was stopped, is removed"; fi
  done
  _copies_volumes_mark "$1"
}
# _copies_volumes_mark <n>: puts the file for older launchers into the set's folder, or takes it
# away where the set has no volume on record any more. 1 where it cannot be written.
_copies_volumes_mark() {
  local rec file="${COPIES_PROJECT:?}/${1:?}/$_copies_volumes_file"
  [[ ! -L "$COPIES_PROJECT/$1" ]] || return 1
  _copies_list "$1"
  ! _copies_in_volumes || return 0                         # also where the volume is not on record
  for rec in "$COPIES_PROJECT/.sets/$1"/volume.*; do
    [[ -e "$rec" || -L "$rec" ]] || { [[ ! -f "$file" || -L "$file" ]] || rm -f -- "${file:?}"; return 0; }
  done
}
_copies_volumes_text='A copy of this set is in a Docker volume, not in this folder.
Because of this file an older version of ai-containers, which does not know of that, leaves the
set alone. It goes with the volume. .sets/NUMBER/volume.NAME, beside this folder, has the name of the
volume. To go on in the set: ./runme.sh --copy NUMBER. To see what is in it: ./copies.sh list'

# What the container that looks runs: with the functions of copy-make.sh that say what a copy may have.
#   After a copying: all that _copies_made_prog looks at. In a copy that is there: whether .git and
# the git directories of its submodules are where the settings go; an agent can have put anything
# there. Then each place that something is mounted over is made what it has to be: docker makes one
# that is not there, but as root and empty, and git does not start with an empty commondir. It
# prints a line "place <path below .git, with a / behind it>" for each git directory, and the moment.
# shellcheck disable=SC2016  # the shell that is started expands it
_copies_volume_prog='
export LC_ALL=C; shopt -s nullglob dotglob
new="$1" copy="$2" side="$3" made="$4" typed="$5"; shift 5
if [[ -n "$new" ]]; then bash -c "$made" _ "$copy" "$side" "$TMPDIR/kept" "$typed" || exit $?; fi
[[ -d "$copy/.git" && ! -L "$copy/.git" ]] || { printf "is no folder\n.git\n"; exit 3; }
no() { printf "cannot be made a place to mount at\n%s\n" ".git/$1"; exit 3; }
for place; do
  at="$copy/.git/$place" way="$copy/.git" rest="$place"
  # A submodule that an agent removed, or put a link in the place of, is none.
  while [[ -n "$rest" ]]; do way+="/${rest%%/*}" rest="${rest#*/}"; [[ -d "$way" && ! -L "$way" ]] || continue 2; done
  for f in config commondir config.worktree; do
    [[ ! -d "$at$f" || -L "$at$f" ]] || { chmod -R u+rwx "$at$f"; rm -rf "$at$f"; } || no "$place$f"
    [[ ! -L "$at$f" && ( ! -e "$at$f" || -f "$at$f" ) ]] || rm -f "$at$f" || no "$place$f"
  done
  [[ -e "$at"config ]] || : > "$at"config || no "$place"config
  [[ -f "$at"commondir && "$(od -An -tx1 -N 4 "$at"commondir | tr -d " \n")" == 2e2f0a ]] || { rm -f "$at"commondir; printf "./\n" > "$at"commondir; } || no "$place"commondir
  [[ -f "$at"config.worktree && ! -s "$at"config.worktree ]] || { rm -f "$at"config.worktree; : > "$at"config.worktree; } || no "$place"config.worktree
  [[ -d "$at"hooks && ! -L "$at"hooks ]] || { rm -f "$at"hooks; mkdir "$at"hooks; } || no "$place"hooks
  printf "place %s\n" "$place"
done
f="$copy/.git/.ai-containers-moment"; rm -rf "$f"; : > "$f" || no .ai-containers-moment
printf "moment %s\n" "$(gnustat -c %.9Y "$f" 2>/dev/null || stat -c %.9Y "$f" 2>/dev/null || stat -f %Fm "$f")"
rm -f "$f"'

# _copies_volume_look <n> <name> [new]: that, of the volume in COPIES_VOLUME. Sets _copies_moment_is,
# and _copies_places_of for copies_settings. 1 where something is not as it should be, 2 where it
# could not be looked at, with why in _copies_text.
declare -gA _copies_places_of=()
_copies_moment_is=""
_copies_volume_look() {
  local rc=0 side="$COPIES_PROJECT/.sets/$1/container/$2" line said="" typed=""
  local -a places=() marks=() binds=()
  unset "_copies_places_of[/$1/$2]"
  _copies_moment_is=""
  _copies_read "$side/mounts" || { _copies_text="$side/mounts: which settings it was made with is not on record"; return 2; }
  while IFS= read -r line; do [[ "$line" != *config ]] || places+=("${line%config}"); done <<< "$_copies_text"
  if [[ -n "${3:-}" ]]; then
    typed="$(_copies_enter 2>/dev/null && awk '/^(typed|yes_or_no|plain)\(\) \{/ { on = 1 } on { print } /^}/ || (on && /^[a-z_]+\(\) \{.* \}$/) { on = 0 }' ./copy-make.sh)" || typed=""
  fi
  docker_bind binds "$side" /side ro "The folder for the settings" || { _copies_text="docker cannot be given $side"; return 2; }
  _copies_marks "$1" marks
  _copies_box 300 "${marks[@]}" --user "$_copies_user" -v "$COPIES_VOLUME:/copy" "${binds[@]}" || return 2
  copies_run 330 "${_copies_boxed[@]}" bash -c "$_copies_volume_prog" _ "${3:-}" /copy /side "$_copies_made_prog" "$typed" "${places[@]}" || rc=$?
  _copies_box_name=""
  if (( rc == 3 )); then _copies_text="$(copies_shown "${COPIES_OUT[1]:-}" 300) ${COPIES_OUT[0]:-}"; return 1
  elif (( rc != 0 )); then _copies_text="$(_ac_term "${COPIES_OUT[0]:-that took longer than 5 minutes}")"; return 2; fi
  for line in "${COPIES_OUT[@]}"; do
    case "$line" in "place "*) said+="${line#place }|" ;; "moment "*) _copies_moment_is="${line#moment }" ;; esac
  done
  [[ "$said" == "|"* ]] && _copies_is_moment "$_copies_moment_is" || { _copies_text="the look at it ended without a word"; return 2; }
  _copies_places_of[/$1/$2]="$said"
}
# _copies_marks <n> <list>: the labels of a container that works for set <n>: it is in use as long.
_copies_marks() {
  local -n _cm_out="$2"
  _cm_out=(--label "ai-containers.copyset=${COPIES_PROJECT##*/}/$1" --label "ai-containers.copying=${COPIES_PROJECT##*/}/$_copies_me" --label "ai-containers.owner=$_copies_owner")
}

# copies_ensure_repo <n> <repository> <base volume> <place>: see the head of copies-lib.sh.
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
  if [[ -e "${COPIES_PROJECT:?}/.sets/$n/volume.$name" && ! -e "$COPIES_PROJECT/.sets/$n/original.$name" ]]; then
    _copies_docker_id=""
    _copies_volume_gone "$n" "$name" || true
    _copies_volumes_mark "$n" || true
    rmdir "$COPIES_PROJECT/$n" "$COPIES_PROJECT/.sets/$n/container" 2>/dev/null || true
  fi
  [[ ! -d "${_copies_seccomp%/*}" || "$_copies_seccomp" != "$COPIES_PROJECT/.sets/"* ]] || rm -rf -- "${_copies_seccomp%/*}"
  repo_base_release "$base"
}
_copies_repo_make() {
  local n="${1:?}" repo="${2:?}" base="${3:?}" place="$4" recs="${COPIES_PROJECT:?}/.sets/$1" at="@$2" source rec name="" state rc=0 tools line said=""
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
    if _copies_read "$recs/source.$name" && [[ -n "$source" && "$_copies_text" != "$source" ]]; then name=""; continue; fi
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
  _copies_docker || { _copies_error "$at cannot be copied: $(_ac_term "$_copies_text")"; return 2; }
  _copies_seccomp_file "$n" || return 1
  COPIES_VOLUME="${repo_volume_prefix}-copy-$repo-$(LC_ALL=C tr -dc a-z0-9 < /dev/urandom 2>/dev/null | head -c 12)" || true
  [[ "$COPIES_VOLUME" =~ -[a-z0-9]{12}$ ]] || { _copies_error "the system gives no random numbers, so there is no name for a volume"; COPIES_VOLUME=""; return 1; }
  # In this order: whoever finds one of these alone knows what it is.
  [[ -d "$COPIES_PROJECT/$n" && ! -L "$COPIES_PROJECT/$n" ]] || mkdir -m 700 -- "$COPIES_PROJECT/$n" || return 1
  [[ -e "$COPIES_PROJECT/$n/$_copies_volumes_file" ]] || _copies_put "$COPIES_PROJECT/$n/$_copies_volumes_file" "${_copies_volumes_text//NUMBER/$n}" || { _copies_unrecorded; return 1; }
  _copies_put "$recs/volume.$name" "$COPIES_VOLUME $_copies_docker_id" && _copies_put "$recs/making.$name" "$_copies_me" || { _copies_unrecorded; return 1; }
  mkdir -p -m 700 -- "$recs/container" && mkdir -m 700 -- "$recs/container/$name" || return 1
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
  copies_run "$(( said + 30 ))" "${_copies_boxed[@]}" bash /engine/copy-make.sh "/@$repo" /copy --for-container=/side "${flags[@]}" || rc=$?
  (( rc != 124 )) || _copies_unbox
  _copies_box_name=""
  # It names files and settings that an agent wrote.
  line=""; (( ${#COPIES_OUT[@]} == 0 )) || line="${COPIES_OUT[-1]}"
  if (( rc == 3 )) && [[ "$line" =~ ^(not-git|not-top|no-origin)$ ]]; then
    if [[ "$line" == no-origin ]]; then _copies_error "$at has no remote named origin, and only what has one can be copied, so nothing is launched"
    else _copies_error "there is no whole repository in the volume of $at, so nothing is launched. A container can have damaged it: ./repo.sh sync $repo, or ./repo.sh reset $repo, puts it right"; fi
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
  COPIES_NAME="$name" COPIES_ADDED=1
}
# _copies_seccomp_file <n>: a folder that is new each time, with copy-wall.sh's list of what no
# program in a container may ask the system for.
_copies_seccomp_file() {
  local dir="${COPIES_PROJECT:?}/.sets/.asked.$$.$BASHPID.$RANDOM.lists" text
  text="$(_copies_enter && awk '/^seccomp\(\) \{/ { on = 1 } on { print } /^}/ { on = 0 }' ./copy-wall.sh)" && [[ "$text" == *'"socket"'* ]] \
    && mkdir -m 700 -- "$dir" && bash -c "$text"$'\nseccomp' > "$dir/seccomp.json" && [[ -s "$dir/seccomp.json" ]] || { _copies_error "what shuts in the copying cannot be written to $(_ac_term "$COPIES_PROJECT/.sets")"; return 1; }
  _copies_seccomp="$dir/seccomp.json"
}
