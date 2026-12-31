#!/usr/bin/env bash
set -euo pipefail
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)

# repo.sh — manage shared, native-speed repo volumes for the AI sandbox.
#
# Repo volumes are Docker named volumes living inside the Colima/Docker VM, so
# containers read them at native speed instead of paying the virtiofs penalty of
# host bind mounts. They are GLOBAL (shared across all container groups) and
# tracked in a registry at ~/.ai-containers/repos.conf.
#
# Seed a repo ONCE, then attach it to any number of containers via the sandbox.sh
# REPOS variable:  REPOS="cluster:ro lib:ro app:rw" ./sandbox.sh restricted /ws

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=sandbox-common.sh
source "${_here}/sandbox-common.sh"
# Only to name the copies of a repo that sets of copies hold; without it, nothing is said of them.
if [[ -f "${_here}/copies-lib.sh" ]]; then
  # shellcheck source=copies-lib.sh
  source "${_here}/copies-lib.sh"
fi

usage() {
  cat <<'EOF'
Usage:
  ./repo.sh add  <name> <host-path | git-url>   Seed a repo volume and register it
  ./repo.sh sync <name | --all>                  Refresh a repo volume from its source
  ./repo.sh reset <name | --all> [--yes]         Clean slate: primary branch, remote tip, other branches dropped;
                                                 this home's :rwcopy working copies removed; another home's, and
                                                 one made before owner labels, kept
  ./repo.sh list [--sizes] [--copies]            List repos (--copies lists :rwcopy working copies)
  ./repo.sh rm   <name> [--yes]                  Remove a repo volume + its working copies
  ./repo.sh gc   [--repo <name>] [--unused] [--all] [--yes]
                                                 Prune :rwcopy working-copy volumes
  ./repo.sh reindex                              Rebuild the registry from volume labels

Notes:
  - Repo volumes are GLOBAL — one volume per repo name, shared by containers in
    ANY project/image and ANY AI_CONTAINER_GROUP. No IMAGE_NAME juggling: register
    once with 'add', then attach the same volume to as many containers as you like.
  - Docker volumes are the source of truth. Base volumes are labeled with their
    repo name/type/source and working copies with their repo + launch dir, so
    'list'/'gc' read them directly. The registry (repos.conf) is a cache: it is
    authoritative only for Linux bind-backend repos (no volume) and the mutable
    last-synced time, and is rebuildable from labels with 'reindex'.
  - A working copy is labelled with the home that made it. 'gc' removes only
    this home's unless given --all: another home's (another WSL distro or user
    sharing this docker daemon), and an unlabelled one (made before the label),
    are kept. 'list --copies' shows whose each one is.
  - Container copies (SANDBOX_COPIES) can hold copies of a repo in volumes of their own.
    'rm', 'reset' and 'gc' name them and leave them; ./copies.sh rm, in the project,
    removes them. While a launch copies from a repo's volume, 'sync', 'reset' and 'rm'
    of that repo stop with a message.
  - Authentication for git-url sources uses your HOST ~/.ssh (mounted read-only).
  - Volume contents are chowned to SANDBOX_UID/SANDBOX_GID (default id -u/id -g),
    the SAME identity sandbox.sh runs the container as. If you override these, set
    the SAME values for both repo.sh and sandbox.sh or mounted repos get the wrong
    owner and the in-container agent hits permission errors.
  - 'add' refuses to overwrite an existing repo; use 'sync' to refresh or 'rm' first.
  - Attach repos at run time with sandbox.sh's REPOS variable (default :ro, shared).
  - Seeding does NOT require the sandbox image. A small, shared helper image
    ("ai-containers-seed", built on demand from Dockerfile.seed) does the copy /
    clone / rsync for every project. Override with REPO_SEED_IMAGE.
  - Backend (auto by default): on macOS, 'path' and 'git' repos use Docker named
    volumes (native VM speed). On Linux, 'path' repos are registered as named
    bind-mount aliases — 'add' only updates the registry (no volume, no copy), and
    sandbox.sh bind-mounts the host path directly. Override with REPO_BACKEND.

Registry: ~/.ai-containers/repos.conf
EOF
}

# Numeric owner applied to seeded/synced volume contents. MUST match the identity
# the main container runs as, since Linux permissions are by UID/GID. sandbox.sh
# creates the sandbox user with SANDBOX_UID/SANDBOX_GID (defaulting to id -u/id -g),
# so this resolves them the SAME way — overriding one without the other (or seeding
# and running as different users) causes ownership mismatches in mounted repos.
host_uid="${SANDBOX_UID:-$(id -u)}"
host_gid="${SANDBOX_GID:-$(id -g)}"
# They come from the environment or a committed sandbox.env, and they reach the
# seed containers' root scripts, so they are checked here, before any docker
# command, by the rule sandbox.sh applies — and handed to those scripts as an
# argument, never as text (bugs review ENV-2; tests/test-repo-ids.sh).
if [[ ! "$host_uid" =~ ^[0-9]{1,10}$ || ! "$host_gid" =~ ^[0-9]{1,10}$ ]] \
   || (( 10#$host_uid > 4294967294 || 10#$host_gid > 4294967294 )); then
  printf 'ERROR: SANDBOX_UID/SANDBOX_GID must be numeric ids from 0 to 4294967294 (got %q / %q).\n' "$host_uid" "$host_gid" >&2
  exit 1
fi

# Format a unix epoch as a human date, portable across BSD (macOS) and GNU date.
fmt_epoch() {
  local e="$1"
  [[ "$e" =~ ^[0-9]+$ ]] || { printf '%s' "$e"; return; }
  date -r "$e" '+%Y-%m-%d %H:%M' 2>/dev/null \
    || date -d "@$e" '+%Y-%m-%d %H:%M' 2>/dev/null \
    || printf '%s' "$e"
}

# The helper image (`seed_image`) and ensure_seed_image(), which builds it on
# demand and sets seed_selinux_opt, are in sandbox-common.sh: copies-lib.sh judges
# copies in the same image.

is_git_url() {
  case "$1" in
    *://*|*@*:*) return 0 ;;
    *)          return 1 ;;
  esac
}

# seed_binds_check <type> <source> <name>: the host path a seed binds — the source
# directory, or your ~/.ssh for a git source — refused before any volume is
# made, so a refusal leaves no empty volume behind (review of the LNCH-23 fix).
seed_binds_check() {
  local -a t=()
  # An empty source is no path: resolve_path "" is the current directory, which
  # a re-seed would copy into the volume (bugs review REPO-18).
  [[ -n "$2" ]] || { printf 'ERROR: no source is recorded for this repo; refusing to seed it.\n' >&2; return 1; }
  if [[ "$1" == git ]]; then
    if [[ -d "$HOME/.ssh" ]]; then docker_bind t "$HOME/.ssh" /root/.ssh-host ro "Your ~/.ssh" || return 1; fi
  else
    # A source gone since it was registered, or another one: said now, not after its volume is made.
    [[ -d "$2" ]] || { printf 'ERROR: source path does not exist or is not a directory: %s\n' "$2" >&2; return 1; }
    _ac_held_id "$2" >/dev/null || { _src_another "$3" "$2"; return 1; }
    docker_bind t "$2" /src ro "The source path" || return 1
  fi
}

# The programs of the seed containers that copy a repo or run git, as bash -c
# strings: kept here, not inline in each `docker run`, so
# tests/test-repo-registry.sh can run each on the host
# against fixture directories (as sandbox-common.sh's _cache_copy_prog is run).
# The fake docker of the other tests records them and runs nothing.
#
# _seed_cp: cp -a, but for the SELinux label of each file. With the one of a home folder a container that is
# not let off (sandbox-common.sh: `selinux_security_opt()`) may not read it, and the one that makes a
# :rwcopy working copy from the volume is such a one (sandbox.sh: `seed_workcopy_volume()`).
_seed_cp='cp -dR --preserve=mode,ownership,timestamps,links /src/. /dst/'
# seed_from_path: $1 = uid:gid.
_seed_path_prog="$_seed_cp"' && chown -R "$1" /dst'
# sync_from_path: rsync (a mirror, with deletions) if the image has it, else cp.
# $1 = uid:gid.
# $2, for reset: --ignore-times. rsync's quick check skips a file whose size and
# modification time match the source's, and an agent with the volume attached
# :rw can give its edit both (touch -r): the edit survived the mirror that reset
# calls "a clean state" (bugs review REPO-35). reset rewrites every file, which
# trusts no hash; sync, a refresh, keeps the quick check.
_sync_path_prog='
      if command -v rsync >/dev/null 2>&1; then
        rsync -a --delete ${2:+"$2"} /src/ /dst/
      else
        echo "NOTE: rsync not in image; using cp (updates/adds only, no deletions)." >&2
        '"$_seed_cp"'
      fi
      chown -R "$1" /dst'
# seed_from_git: $1 = url, $2 = uid:gid.
_seed_git_prog='
      set -e
      # Copy host known_hosts/keys to a writable location so accept-new can record.
      mkdir -p /root/.ssh && cp -a /root/.ssh-host/. /root/.ssh/ 2>/dev/null || true
      chmod 700 /root/.ssh; chmod 600 /root/.ssh/* 2>/dev/null || true
      export GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=accept-new"
      git clone "$1" /dst
      chown -R "$2" /dst'
# git_helper_run: the helper's arguments.
_git_helper_prog='
      mkdir -p /root/.ssh && cp -a /root/.ssh-host/. /root/.ssh/ 2>/dev/null || true
      chmod 700 /root/.ssh; chmod 600 /root/.ssh/* 2>/dev/null || true
      export GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=accept-new"
      exec bash /repo-git-reset.sh "$@"'

# _with_own <function> [<argument>…]: runs it in a process of its own, with a folder of this run's in own.
# Below ~/.ai-containers, which every docker shares with the host (Colima shares no temporary folder), with
# a new name each time, and gone at every end but a SIGKILL; what such a one has left goes with a later run.
# What the function puts into own_end is run at the end, whatever that was, with the status, and ends with
# another one.
_with_own() (
  own="" own_end=""
  trap '_own_over "$?"' EXIT
  trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM
  mkdir -p -- "$HOME/.ai-containers" 2>/dev/null || true
  own="$(cd -P -- "$HOME/.ai-containers" 2>/dev/null && pwd -P)/.seed-$$-$BASHPID-$RANDOM"
  _seeds_left "${own%/*}"
  mkdir -m 700 -- "$own" 2>/dev/null || { own=""; printf 'ERROR: nothing can be written to %s.\n' "$(_ac_term "$HOME/.ai-containers")" >&2; exit 1; }
  "$@"
)
_own_over() {
  local rc="$1"
  trap '' HUP INT TERM
  # set -e counts in a trap, wherever the function was called.
  if [[ -n "$own_end" ]]; then "$own_end" "$rc" && rc=0 || rc=$?; fi
  [[ -z "$own" ]] || rm -rf -- "${own:?}"
  exit "$rc"
}
# _seeds_left <folder>: removes such folders of runs that are gone, an hour old or more.
_seeds_left() {
  local dir pid
  for dir in "$1"/.seed-*; do
    pid="${dir##*/.seed-}" pid="${pid%%-*}"
    [[ -d "$dir" && ! -L "$dir" && "$pid" =~ ^[0-9]+$ ]] && ! kill -0 "$pid" 2>/dev/null \
      && [[ -n "$(find "$dir" -prune -mmin +60 2>/dev/null)" ]] && rm -rf -- "${dir:?}" || true
  done
}

# _base_run <volume>: sets base_run, a name and a label for a container that writes to a base volume, so that
# whoever wants to copy from it sees it (sandbox-common.sh: repo_base_claim()), also once this process is gone.
# 1 where this run's claim on it does not stand any more: then nothing may begin (repo_base_still()).
_base_run() {
  base_run=(--name "ai-containers-repo-sh-$BASHPID-$RANDOM" --label "ai-containers.base-writing=$1")
  repo_base_still "$1" && return 0
  printf 'ERROR: what kept others from volume %s meanwhile has ended, as where docker was started anew. Nothing more is written to it. Run this again before you use it.\n' "$1" >&2
  return 1
}
# _base_claim <volume> [--without]: claims it for writing, or says that it stays as it is, and why, and returns 1.
_base_claim() {
  local rc=0
  repo_base_claim "$1" writing "${2:-}" || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) printf 'ERROR: volume %s stays as it is, since %s. Run this again once that is done.\n' "$1" "$(_ac_term "$BASE_HOLDER")" >&2 ;;
    *) printf 'ERROR: volume %s stays as it is, since nobody can say whether a copy is being made from it: %s.\n' "$1" "$(_ac_term "$BASE_HOLDER")" >&2 ;;
  esac
  return 1
}
# _base_writing <volume> <function> [<argument>…]: runs it while nobody copies from that base volume.
_base_writing() {
  local vol="$1" rc=0; shift
  _base_claim "$vol" || return 1
  _base_mine="$vol"; trap 'repo_base_release "$_base_mine"' EXIT      # _stopped ends the run in here
  "$@" || rc=$?
  repo_base_release "$vol"; trap - EXIT
  return "$rc"
}

# _set_copies <repo>, or with "" for all: names the copies of it that sets of copies hold (copies-lib.sh),
# with one question to docker whatever the number of repositories. They are their sets',
# with work in them, so nothing here removes one. 1 where there is none to name; that some could not be
# looked for is said once.
_set_copies_untold=""
_set_copies() {
  declare -F copies_volumes_of >/dev/null || return 1
  local rc=0 i vol set dir daemon what mine
  copies_volumes_of "$1" || rc=$?
  if (( ${#COPIES_VOLUMES[@]} == 0 )); then
    if (( rc != 0 )) && [[ -z "$_set_copies_untold" ]]; then
      _set_copies_untold=1
      printf 'NOTE: whether sets of copies hold copies of their own could not be told: docker did not answer, or a folder\n' >&2
      printf '      that is named in ~/.ai-containers/copies-dirs.conf cannot be read. Such copies stay as they are.\n' >&2
    fi
    return 1
  fi
  mine="$(docker info --format '{{.ID}}' 2>/dev/null)" || mine=""
  printf 'NOTE: these copies%s belong to sets of copies, and stay as they are:\n' "${1:+ of \"$1\"}"
  for (( i = 0; i + 4 < ${#COPIES_VOLUMES[@]}; i += 5 )); do
    vol="${COPIES_VOLUMES[i]}" set="${COPIES_VOLUMES[i+1]}" dir="${COPIES_VOLUMES[i+2]}" daemon="${COPIES_VOLUMES[i+3]}"
    case "${COPIES_VOLUMES[i+4]}" in
      known) what="set $set of ${dir%/.ai-containers}" ;;
      away) what="of a set whose folder is not there, or cannot be read: ${dir:-its name is not known}" ;;
      *) what="no set has it on record" ;;
    esac
    [[ "$daemon" == "$mine" ]] || what+=", in another Docker"
    printf '        %s  (%s)\n' "$(_ac_term "$vol")" "$(_ac_term "$what")"
  done
  (( rc == 0 )) || printf '      and there can be more: not everything could be looked through.\n'
  printf '      A set is removed with ./copies.sh rm <n> in its project, which lists first what is unfinished in it.\n'
}

# _first_link <absolute path>: the first link on the way there; 1 where there is none.
_first_link() {
  local at="$1" link=""
  while [[ "$at" == /?* ]]; do [[ ! -L "$at" ]] || link="$at"; at="${at%/*}"; done
  [[ -n "$link" ]] && printf '%s' "$link"
}
# _stopped <status>: ends the run where that is a signal's: who stops one of several means all of them.
_stopped() { case "$1" in 129|130|143) exit "$1" ;; esac; }

# _src_another <name> <path> [<what follows>]: says that the recorded path is no longer the folder that was
# added. It has
# been a folder without links on the way since v0.3.0 (on a Mac before macOS 12.3 with no greadlink, one
# could be recorded). Where a link leads to is not named: it can be a container's.
_src_another() {
  local link; link="$(_first_link "$2")" || link=""
  printf 'ERROR: %s is not the folder that was added as "%s": %s.\n' "$(_ac_term "$2")" "$(_ac_term "$1")" \
    "$( if [[ -n "$link" ]]; then printf '%s is a link now' "$(_ac_term "$link")"; else printf 'something else stands there now'; fi )" >&2
  printf '       repo.sh add records a folder without links, and a container that can write above it can have put\n' >&2
  printf '       one there. %s If you moved the folder yourself, remove the repo and add it anew,\n' "${3:-So nothing was read.}" >&2
  printf '       with the path that you mean:  ./repo.sh rm %s   then   ./repo.sh add %s <path>\n' "$(_ac_q "$1")" "$(_ac_q "$1")" >&2
}

# _src_copy <seed|sync> <name> <volume> <path> <program> [<argument>…], in _with_own: runs the program with the
# folder at /src and the volume at /dst. The folder has to be the one that has this very path: a link that a
# container put there would have any folder of the host copied, as root, into a volume that containers get.
# Docker looks later than this, so the program compares the numbers inside, where they are the same there, or
# else, as on a Mac with Colima, when the folder was made, to the nanosecond, which nobody can know of a folder
# that they cannot see; or else its inode alone: Docker Desktop on a Mac says that as it is, but no device and
# no such time (measured on 4.103.0). A folder with that inode can be on another disk, but nobody can choose
# which one has it. The run's own folder tells which of the three holds. It says that it could compare
# with /own/same, but not by a whole second, which another folder can have as well (a Mac sets the time back with an
# older date); with /own/began that it goes on to copy. 94: another one, and nothing was copied. On one line, as what comes behind it is.
_seed_same_prog='is() { stat -c "$1" "$2" 2>/dev/null; }; how="%d %i" own="$AI_OWN_ID" src="$AI_SRC_ID"; if [ -z "$own" ] || [ "$(is "$how" /own)" != "$own" ]; then how=%.9W own="$AI_OWN_BORN" src="$AI_SRC_BORN"; if [ -z "$own" ] || [ "$(is "$how" /own)" != "$own" ]; then how=%i own="${AI_OWN_ID#* }" src="${AI_SRC_ID#* }"; fi; fi; if [ -n "$own" ] && [ -n "$src" ] && [ "$(is "$how" /own)" = "$own" ]; then if [ "$(is "$how" /src)" != "$src" ]; then echo "ERROR: docker shows another folder than the source that was looked at, so nothing is copied. Try again; if it stays so, restart Docker (Docker Desktop, Colima)." >&2; exit 94; fi; case "$src" in *.000000000) ;; *) : > /own/same ;; esac; fi; : > /own/began; '
_src_copy() {
  _src_for="$1" _src_name="$2" _src_vol="$3" _src_path="$4"
  local prog="$5" own_id own_born src_born; shift 5
  _src_id="$(_ac_held_id "$_src_path")" || { _src_another "$_src_name" "$_src_path"; return 1; }
  own_id="$(_ac_dev_ino "$own")" || own_id=""
  # In whole seconds two folders can have the same.
  own_born="$(_ac_born "$own")" && [[ "$own_born" != *.000000000 ]] || own_born=""
  src_born="$(cd -P -- "$_src_path/" 2>/dev/null && [[ "$(_ac_dev_ino .)" == "$_src_id" ]] && _ac_born .)" || src_born=""
  # A path docker cannot be handed intact (a ':' through -v, a name that is
  # not UTF-8) is refused rather than copied from somewhere else (LNCH-23).
  local -a hb=()
  docker_bind hb "$_src_path" /src ro "The source path" && docker_bind hb "$own" /own "" "The folder of this run" || return 1
  local -a base_run; _base_run "$_src_vol" || return 1
  own_end=_src_over
  docker run --rm "${base_run[@]}" --entrypoint bash ${seed_selinux_opt:+"$seed_selinux_opt"} \
    "${hb[@]}" -e "AI_SRC_ID=$_src_id" -e "AI_OWN_ID=$own_id" -e "AI_SRC_BORN=$src_born" -e "AI_OWN_BORN=$own_born" \
    -v "$_src_vol":/dst \
    "$seed_image" -c "$_seed_same_prog$prog" _ "$@"
}
# _src_over <status>: at the end of that, a signal's too. Where nobody could compare inside, what
# is left is to look once more. With another folder there by now, or a link, that one's files can be in the
# volume: 5 (a signal's status stays), and a volume that was only refreshed goes, since it held nothing but a mirror of the source; a
# new one goes with every failure. With nothing there, as when a disk went, nobody can say: it stays.
_src_over() {
  [[ ! -e "$own/same" ]] || return "$1"
  # By the status alone nothing was copied, but 125 is also docker's where it is lost in the middle.
  [[ -e "$own/began" ]] || case "$1" in 94|125|126|127) return "$1" ;; esac
  [[ "$(_ac_held_id "$_src_path")" != "$_src_id" ]] || return "$1"
  if [[ ! -e "$_src_path" && ! -L "$_src_path" ]]; then
    printf 'ERROR: %s is gone by now, so nobody can say whether all of it was copied, and nothing else.\n' "$(_ac_term "$_src_path")" >&2
    [[ "$_src_for" == seed ]] || printf '       Volume "%s" stays. Once the folder is back, run this again before you use it.\n' "$_src_vol" >&2
    return "$(( $1 == 0 ? 1 : $1 ))"
  fi
  _src_another "$_src_name" "$_src_path" "What was copied meanwhile can be of another folder."
  [[ "$_src_for" == seed ]] || _vol_away "$_src_vol" "what is in it can be of another folder"
  return "$(( $1 > 128 ? $1 : 5 ))"
}

# Seed a fresh volume from a local host path (one-time copy through virtiofs).
seed_from_path() {
  local name="$1" vol="$2" src="$3"
  [[ -n "$src" ]] || { printf 'ERROR: no source path is recorded for this repo; refusing to seed it.\n' >&2; return 1; }
  if [[ ! -d "$src" ]]; then
    printf 'ERROR: source path does not exist or is not a directory: %s\n' "$src" >&2
    return 1
  fi
  printf 'Seeding volume "%s" from host path %s ...\n' "$vol" "$src"
  _with_own _src_copy seed "$name" "$vol" "$src" "$_seed_path_prog" "${host_uid}:${host_gid}"
}

# Refresh a volume from its local host path source; a fourth argument, reset,
# rewrites every file (REPO-35).
sync_from_path() {
  local name="$1" vol="$2" src="$3" how="" rc=0
  [[ "${4:-}" != reset ]] || how=--ignore-times
  [[ -n "$src" ]] || { printf 'ERROR: no source path is recorded for this repo; refusing to sync it.\n' >&2; return 1; }
  if [[ ! -d "$src" ]]; then
    printf 'ERROR: source path no longer exists: %s\n' "$src" >&2
    return 1
  fi
  # The mirror deletes what the source does not hold: under a running container
  # that has the volume attached :rw, the agent's work went mid-session, with no
  # refusal, where a git repo's sync refuses (git_helper_run; bugs review REPO-34).
  local mrw=0; docker_volume_mounted_rw "$vol" || mrw=$?
  if (( mrw == 0 )); then
    printf 'ERROR: volume %s is mounted read-write by a running container; stop it first:\n' "$vol" >&2
    printf '       the mirror would overwrite what is written there.\n' >&2
    return 1
  elif (( mrw == 2 )); then
    printf 'ERROR: docker could not say whether a running container mounts volume %s; refusing.\n' "$vol" >&2
    return 1
  fi
  printf 'Syncing volume "%s" from host path %s ...\n' "$vol" "$src"
  _with_own _src_copy sync "$name" "$vol" "$src" "$_sync_path_prog" "${host_uid}:${host_gid}" ${how:+"$how"} || rc=$?
  case "$rc" in
    129|130|143) ! docker volume inspect "$vol" >/dev/null 2>&1 || printf 'ERROR: stopped. Volume "%s" can be half refreshed; run this again before you use it.\n' "$vol" >&2 ;;
  esac
  _stopped "$rc"
  return "$rc"
}
# _vol_away <volume> <why>: removes a volume whose content may not stay, and says so.
_vol_away() {
  if docker volume rm "$1" >/dev/null 2>&1; then
    printf 'ERROR: volume "%s" is removed, since %s; the next sync seeds it afresh.\n' "$1" "$2" >&2
  else
    printf 'ERROR: volume "%s" must not be used, since %s, and docker did not remove it. Stop what uses it (docker ps -a --filter volume=%s), then: docker volume rm %s\n' "$1" "$2" "$1" "$1" >&2
  fi
}

# Clone a git URL into a fresh volume, authenticating with the host ~/.ssh.
seed_from_git() {
  local vol="$1" url="$2"
  # Only one that exists: -v made a missing ~/.ssh, root-owned, and --mount (a
  # HOME holding ':') refuses one (final review of the LNCH-23 fix).
  local -a hb=()
  if [[ -d "$HOME/.ssh" ]]; then docker_bind hb "$HOME/.ssh" /root/.ssh-host ro "Your ~/.ssh" || return 1; fi
  printf 'Cloning %s into volume "%s" (auth via host ~/.ssh) ...\n' "$url" "$vol"
  local -a base_run; _base_run "$vol" || return 1
  docker run --rm "${base_run[@]}" --entrypoint bash ${seed_selinux_opt:+"$seed_selinux_opt"} \
    "${hb[@]}" \
    -v "$vol":/dst \
    "$seed_image" -c "$_seed_git_prog" _ "$url" "${host_uid}:${host_gid}"
}

# seed_new_volume <name> <type> <source>: make the repo's base volume and copy
# its source into it. A copy that fails (no network, a wrong key) removes the
# volume it was made for: left empty and labelled, every later sync ran the git
# helper on it, which refused it as no repository, and reset left it untouched,
# so only rm and add again mended it, which nothing said (bugs review REPO-27).
# Returns non-zero on any failure; the caller ends or goes on to the next repo.
seed_new_volume() {
  local name="$1" type="$2" source="$3" vol rc=0
  vol="$(repo_volume_name "$name")"
  repo_base_volume_create "$name" "$type" "$source" || return 1
  if [[ "$type" == git ]]; then seed_from_git "$vol" "$source" || rc=$?
  else seed_from_path "$name" "$vol" "$source" || rc=$?; fi
  (( rc != 0 )) || return 0
  if docker volume rm "$vol" >/dev/null 2>&1; then
    printf 'ERROR: the first copy into volume "%s" failed; that volume is removed again, so the next run seeds it afresh.\n' "$vol" >&2
  else
    printf 'ERROR: the first copy into volume "%s" failed, and the volume could not be removed: docker volume rm %s\n' "$vol" "$vol" >&2
  fi
  _stopped "$rc"
  return 1
}

# Pull latest into an existing git volume — through repo-git-reset.sh's pull,
# which, like reset, never runs git on the volume's own .git (a :rw volume's is
# the agent's to write, and this container holds your ~/.ssh keys): it clones
# afresh, fast-forwards the checkout from that clone, and refuses whatever it
# could lose.
sync_from_git() {
  local vol="$1" out
  printf 'Pulling latest into volume "%s" (auth via host ~/.ssh) ...\n' "$vol"
  # Rendered whether or not the helper succeeds, as reset_git does: a failure
  # after `WARN|could not keep branch X` still says so (review of REPO-10).
  local rc=0
  out="$(git_helper_run "$vol" pull /dst "${host_uid}:${host_gid}")" || rc=$?
  # Every WARN record reaches the user: a ref sync could not keep is lost
  # (review of 82698a0, F2).
  local line
  while IFS= read -r line; do
    case "$line" in
      'WARN|chown failed') printf 'WARNING: could not chown the volume to %s\n' "${host_uid}:${host_gid}" >&2 ;;
      WARN\|*)            printf 'WARNING: %s\n' "${line#WARN|}" >&2 ;;
      AT\|*|'')           ;;
      # Verbatim, as reset_git does: a record type added to the helper later
      # must still reach the user (REPO-10).
      *)                  printf '  %s\n' "$line" ;;
    esac
  done <<<"$out"
  _stopped "$rc"
  return "$rc"
}

# _git_helper_docker <volume> <url> <memory> <argument>…, in _with_own. The helper runs as root, with ~/.ssh and
# the network, so docker does not get it by the path of this folder, where a link can stand by the time it
# looks (_ac_take): what runs is a copy, taken from the folder that this script started from.
_rp_here_id="$(_ac_dev_ino "$_here/." || true)"
_git_helper_docker() {
  local vol="$1" url="$2" mem="$3" what; shift 3
  if ! what="$(_ac_take "$_here" "$_rp_here_id" "$own" repo-git-reset.sh)"; then
    printf 'ERROR: the script for that cannot be taken. %s.\n' "$(_ac_term "$what")" >&2
    return 1
  fi
  local -a hb=()
  if [[ -d "$HOME/.ssh" ]]; then docker_bind hb "$HOME/.ssh" /root/.ssh-host ro "Your ~/.ssh" || return 1; fi
  docker_bind hb "$own/repo-git-reset.sh" /repo-git-reset.sh ro "The helper" || return 1
  # `inspect` only reads, so a copy may be made meanwhile.
  local -a base_run=(); [[ "$1" == inspect ]] || _base_run "$vol" || return 1
  docker run --rm ${base_run[@]+"${base_run[@]}"} --memory "$mem" --memory-swap "$mem" --pids-limit 512 --entrypoint bash ${seed_selinux_opt:+"$seed_selinux_opt"} \
    -e AI_REPO_URL="$url" \
    "${hb[@]}" \
    -v "$vol":/dst \
    "$seed_image" -c "$_git_helper_prog" _ "$@"
}

# The git half of `reset` lives in repo-git-reset.sh, mounted read-only into the
# seed container rather than embedded here as a string. It is a dozen git calls
# with branch detection, fallbacks and a destructive loop, and a string can only
# ever be ASSERTED, never RUN, by the hermetic suite — see that file's header and
# tests/test-repo-git-reset.sh, which drives it against real repositories.
# Mounting (rather than baking into Dockerfile.seed) keeps every existing seed
# image working with no rebuild.
git_helper_run() {   # $1 = volume  $2... = repo-git-reset.sh arguments
  local vol="$1" url; shift
  # The URL repo.sh recorded at `add` — a volume label, which nothing inside a
  # container can change — is the one remote the helper fetches from.
  url="$(docker_volume_label "$vol" 'ai-containers.source')"
  # A working copy carries no source label of its own — only base volumes do —
  # so it takes its base volume's, named by the repo its own label records.
  if [[ -z "$url" && "$(docker_volume_label "$vol" 'ai-containers.workcopy')" == 1 ]]; then
    local _wc_repo; _wc_repo="$(docker_volume_label "$vol" 'ai-containers.repo')"
    # Only that base volume's own label may vouch for it: under a nested
    # REPO_VOLUME_PREFIX two repos' base volumes share a name (REPO-11), and
    # another repo's URL must never be fetched into this one's volume.
    if [[ -n "$_wc_repo" ]]; then
      local _wc_base; _wc_base="$(repo_volume_name "$_wc_repo")"
      if [[ "$(docker_volume_label "$_wc_base" 'ai-containers.repo')" == "$_wc_repo" ]]; then
        url="$(docker_volume_label "$_wc_base" 'ai-containers.source')"
      fi
    fi
  fi
  if [[ -z "$url" ]]; then
    printf "ERROR: volume %s carries no recorded source URL (no ai-containers.source label), so its\n" "$vol" >&2
    printf "       git is not run. Re-create it: ./repo.sh rm <name>, then ./repo.sh add <name> <url>.\n" >&2
    return 1
  fi
  # An agent with the volume mounted read-write could rewrite its .git between
  # the helper's check and git reading it, so not while one runs.
  local mrw=0; docker_volume_mounted_rw "$vol" || mrw=$?
  if (( mrw == 0 )); then
    printf "ERROR: volume %s is mounted read-write by a running container; stop it first.\n" "$vol" >&2
    return 1
  elif (( mrw == 2 )); then
    printf "ERROR: docker could not say whether a running container mounts volume %s; refusing.\n" "$vol" >&2
    return 1
  fi
  # Bounded, so nothing the agent left in the volume can make git exhaust the
  # host (review of fb1705e, Q3): memory, with swap capped to it (--memory alone
  # lets swap double it), and processes (bugs review REPO-7). REPO_HELPER_MEMORY
  # raises the memory for a huge repository; it reaches docker's argv, so it is
  # checked to be a size first.
  local mem="${REPO_HELPER_MEMORY:-4g}" rc=0
  if [[ ! "$mem" =~ ^[1-9][0-9]*[kKmMgG]?$ ]]; then
    printf "ERROR: REPO_HELPER_MEMORY=%q is not a size such as 4g or 8192m.\n" "$mem" >&2
    return 1
  fi
  _with_own _git_helper_docker "$vol" "$url" "$mem" "$@" || rc=$?
  if (( rc == 137 )); then
    printf "ERROR: the git helper was killed (exit 137), most likely for exceeding its %s memory limit;\n" "$mem" >&2
    printf "       raise REPO_HELPER_MEMORY (e.g. REPO_HELPER_MEMORY=8g) for a very large repository.\n" >&2
  fi
  return "$rc"
}

# Read-only pass: the helper clones the recorded remote privately, then reports
# the remote's primary branch and every local branch with the number of its
# commits on no remote branch (`?` when it cannot tell). This is what the
# confirmation prompt is built from; the volume itself is not changed.
inspect_git() {   # $1 = volume  → the helper's records on stdout
  git_helper_run "$1" inspect /dst
}

# Destructive pass: the volume becomes a clean checkout of $2 at the remote's
# tip — its whole .git replaced by a fresh clone's, so local changes, untracked
# and ignored files, other branches, stashes, tags on no remote and per-repo
# config all go. It clones again, so it lands on the tip at reset time, which a
# force-push since the prompt could have moved. It is handed the branch NAME the
# prompt displayed, so what was approved is what happens.
reset_git() {   # $1 = volume  $2 = primary branch
  local vol="$1" primary="$2" out line kind rest on="" at=""
  printf 'Resetting volume "%s" to a clean checkout on "%s" ...\n' "$vol" "$primary"

  # The helper speaks records (DELETED|x, ON|y, AT|z, …) because a test needs to
  # read them. A person does not: unrendered they arrive as `DELETED|throwaway`,
  # `AT|3500160`, which reads like debug output leaking through. Captured and
  # translated here, so the protocol stays machine-readable and the terminal
  # stays prose. stderr is deliberately NOT captured — the helper's `die`
  # messages should reach the user unaltered and immediately.
  # Rendered whether or not it succeeds: a reset that fails after removing the
  # git repositories inside the checkout still says which (REPO-5).
  local rc=0
  out="$(git_helper_run "$vol" reset /dst "$primary" "${host_uid}:${host_gid}")" || rc=$?

  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    kind="${line%%|*}"; rest="${line#*|}"
    case "$kind" in
      DELETED)       printf '  removed branch %s\n' "$rest" ;;
      REMOVED)       printf '  removed the git repository inside the checkout at %s\n' "$rest" ;;
      KEPT)          printf '  WARNING: kept branch %s — %s\n' "${rest%%|*}" "${rest#*|}" >&2 ;;
      WARN)          printf '  WARNING: %s\n' "$rest" >&2 ;;
      ON)            on="$rest" ;;
      AT)            at="$rest" ;;
      DELETED-COUNT) ;;   # each deletion is already named above
      # Anything this function does not recognise is printed VERBATIM rather
      # than dropped. A record type added to the helper later would otherwise
      # vanish here, and silence is the one thing a reset must never report.
      *)             printf '  %s\n' "$line" ;;
    esac
  done <<< "$out"

  if (( rc != 0 )); then
    printf '  ERROR: the git reset failed inside the seed container.\n' >&2
    _stopped "$rc"
    return 1
  fi
  [[ -n "$on" ]] && printf '  now on %s%s\n' "$on" "${at:+ at $at}"
  return 0
}

# A registry that cannot be read cannot say whether a name is registered or
# which repos there are, and the write that ends a command would fail after
# its volumes had changed; an unreadable one was overwritten by that write
# (bugs review REPO-30). Called before a command touches a volume.
registry_unreadable_refuse() {   # <what is not done, for the error>
  [[ -e "$repo_registry_file" && ! -r "$repo_registry_file" ]] || return 0
  printf 'ERROR: cannot read %s — %s.\n' "$repo_registry_file" "$1" >&2
  exit 1
}

cmd_add() {
  local name="$1" source="${2:-}"
  [[ -z "$name" || -z "$source" ]] && { printf 'ERROR: usage: ./repo.sh add <name> <host-path|git-url>\n' >&2; exit 1; }
  validate_repo_name "$name" || exit 1
  # A new name may not hold `--`: repo `app`'s working copy `ui` is the volume
  # ai-containers-repo-app--wc-ui, which is also repo `app--wc-ui`'s base volume
  # (bugs review PRJ-5). Only new names: an existing one is still synced and removed.
  [[ "$name" != *--* ]] || { printf "ERROR: repo name '%s' contains '--', which working-copy volume names use; choose another.\n" "$name" >&2; exit 1; }

  registry_unreadable_refuse "repo '$name' not added"
  if repo_is_registered "$name"; then
    printf "ERROR: repo '%s' is already registered.\n" "$name" >&2
    printf "       Refresh it:  ./repo.sh sync %s\n" "$name" >&2
    printf "       Recreate it: ./repo.sh rm %s && ./repo.sh add %s <source>\n" "$name" "$name" >&2
    exit 1
  fi

  local type
  if is_git_url "$source"; then type="git"; else type="path"; fi

  if [[ "$type" == "path" ]]; then
    local typed="$source"; [[ "$typed" == /* ]] || typed="$PWD/$typed"
    source="$(resolve_path "$source")"
    if [[ ! -d "$source" ]]; then
      printf 'ERROR: source path does not exist or is not a directory: %s\n' "$source" >&2
      exit 1
    fi
    # A link can be the user's, and a container can have put one there. Looked for in the path as it was typed,
    # since cd takes a .. as text, and the system follows a link in front of it first.
    ! _first_link "$typed" >/dev/null \
      || printf 'NOTE: %s leads through a link to %s, and that folder is added. If you do not know the link: ./repo.sh rm %s\n' "$(_ac_term "$typed")" "$(_ac_term "$source")" "$(_ac_q "$name")" >&2
  fi

  # The registry is one line per repo, fields split at '|': a source holding one
  # read back as another directory, which a REPOS attach then bound writable
  # (bugs review REPO-26). Refused, as reindex leaves such a volume out.
  if [[ "$source" == *[$'|\n\r']* ]]; then
    printf "ERROR: the source %s holds a | or a line break, which the registry (one line per repo,\n" "$(_ac_term "$source")" >&2
    printf "       fields split at '|') cannot hold; refusing it. Use a path or URL without one.\n" >&2
    exit 1
  fi

  local backend; backend="$(repo_effective_backend "$type")"
  local now; now="$(date +%s)"

  if [[ "$backend" == "bind" ]]; then
    # Linux + path source: no volume, no copy. The registry entry is a named
    # alias; sandbox.sh bind-mounts the source path directly (native speed here).
    repo_registry_upsert "$name" "$type" "$source" "$now" "$now" "$backend"
    printf 'OK: repo "%s" registered (bind-mount backend — no volume seeded on this host).\n' "$name"
    printf '    /workspace/%s will bind-mount %s at run time.\n' "$name" "$source"
    printf '    Attach it:  REPOS="%s:ro" ./sandbox.sh restricted /path/to/workspace\n' "$name"
    return
  fi

  local vol; vol="$(repo_volume_name "$name")"
  ensure_seed_image
  _base_writing "$vol" _add_volume "$name" "$type" "$source" "$vol" || exit 1

  repo_registry_upsert "$name" "$type" "$source" "$now" "$now" "$backend"
  printf 'OK: repo "%s" (%s) seeded into volume "%s" and registered.\n' "$name" "$type" "$vol"
  printf '    Attach it:  REPOS="%s:ro" ./sandbox.sh restricted /path/to/workspace\n' "$name"
}

# _add_volume <name> <type> <source> <volume>: cmd_add's part that makes the base volume. Under a claim as well:
# another home on this docker can have the repository registered, and would copy from one that is half full.
_add_volume() {
  local name="$1" type="$2" source="$3" vol="$4"
  if docker volume inspect "$vol" >/dev/null 2>&1; then
    printf "ERROR: docker volume '%s' already exists but '%s' is not registered.\n" "$vol" "$name" >&2
    local owner; owner="$(foreign_base_owner "$name" "$vol")"
    if [[ -n "$owner" ]]; then
      # Not stray: another repo's, under a prefix whose names collide (REPO-11).
      printf "       It is labelled for repo '%s' — not yours to remove. Choose another name.\n" "$(_ac_term "$owner")" >&2
    else
      printf "       Remove the stray volume first: docker volume rm %s\n" "$vol" >&2
    fi
    return 1
  fi
  seed_binds_check "$type" "$source" "$name" || return 1
  seed_new_volume "$name" "$type" "$source" || return 1
}

# _sync_volume <name> <type> <source> <volume>: sync_one's part that writes to the base volume.
_sync_volume() {
  local name="$1" type="$2" source="$3" vol="$4"
  if ! docker volume inspect "$vol" >/dev/null 2>&1; then
    printf "  %s: base volume missing — re-seeding from source.\n" "$name" >&2
    seed_binds_check "$type" "$source" "$name" || return 1
    seed_new_volume "$name" "$type" "$source" || return 1
  elif [[ "$type" == "git" ]]; then
    sync_from_git "$vol" || return 1
  else
    sync_from_path "$name" "$vol" "$source" || return 1
  fi
}

# Sync a single registered repo from its source (used by cmd_sync).
sync_one() {
  local name="$1"
  # A repo skipped is a repo not synced or reset: it returns 1, so the run names
  # it and exits non-zero (bugs review REPO-28). Only `--all` reaches this one,
  # with a registry line it cannot look up again.
  local record; record="$(repo_registry_lookup "$name")" || {
    printf "  SKIP %s: not registered.\n" "$name" >&2
    return 1
  }
  local type source vol backend
  type="$(repo_record_field "$record" 2)"
  source="$(repo_record_field "$record" 3)"
  vol="$(repo_volume_name "$name")"
  backend="$(repo_record_backend "$record")"

  if [[ "$backend" == "bind" ]]; then
    [[ -d "$source" ]] || printf "  WARNING: %s: bind-mount source no longer exists: %s\n" "$name" "$source" >&2
    printf '  %s: bind-mount backend — source %s is live; nothing to sync.\n' "$name" "$source"
    return 0
  fi

  # Another repo's base volume is not this one's to rsync --delete or pull into
  # (REPO-11). A missing volume names no owner, so it is still re-seeded.
  local owner; owner="$(foreign_base_owner "$name" "$vol")"
  if [[ -n "$owner" ]]; then
    printf '  SKIP %s: volume %s is labelled for repo "%s"; left untouched.\n' "$name" "$vol" "$(_ac_term "$owner")" >&2
    return 1
  fi

  # Every step is checked here, not left to `set -e`: cmd_sync calls this in a
  # `||` list, so that one repo it cannot sync does not end the run before the
  # rest (bugs review REPO-24), and bash ignores `set -e` in such a call.
  ensure_seed_image
  _base_writing "$vol" _sync_volume "$name" "$type" "$source" "$vol" || return 1

  local now added; now="$(date +%s)"
  added="$(repo_record_field "$record" 4)"
  repo_registry_upsert "$name" "$type" "$source" "$added" "$now" "$backend" || return 1
  SYNCED_VOLUME=1
  printf '  OK: %s synced.\n' "$name"
}

cmd_sync() {
  local do_all=0 name=""
  while (( $# )); do
    case "$1" in
      --all) do_all=1 ;;
      -*)    printf 'ERROR: unknown flag %s\n' "$1" >&2; exit 1 ;;
      *)     [[ -n "$name" ]] && { printf 'ERROR: sync takes a single <name> (or --all).\n' >&2; exit 1; }; name="$1" ;;
    esac
    shift
  done

  if (( do_all )) && [[ -n "$name" ]]; then
    printf 'ERROR: pass either <name> or --all, not both.\n' >&2; exit 1
  fi
  if (( ! do_all )) && [[ -z "$name" ]]; then
    printf 'ERROR: usage: ./repo.sh sync <name|--all>\n' >&2; exit 1
  fi
  (( do_all )) || validate_repo_name "$name" || exit 1
  registry_unreadable_refuse 'nothing synced'

  local targets=()
  if (( do_all )); then
    local n
    while IFS= read -r n; do [[ -n "$n" ]] && targets+=("$n"); done < <(repo_registry_names)
    if (( ${#targets[@]} == 0 )); then
      printf 'No repos registered. Nothing to sync.\n'
      return 0
    fi
  else
    repo_is_registered "$name" || {
      printf "ERROR: repo '%s' is not registered. See: ./repo.sh list\n" "$name" >&2
      exit 1
    }
    targets+=("$name")
  fi

  # Each repo is tried, and each that fails is named: one refusal (uncommitted
  # changes, a stash) ended `sync --all` before the repos after it (REPO-24).
  SYNCED_VOLUME=0
  local target; local -a failed=()
  for target in "${targets[@]}"; do
    sync_one "$target" || failed+=("$target")
  done
  # :rw attaches the base volume itself, which sync just updated (a path repo's
  # mirrored over, a git repo's fast-forwarded); the NOTE said :rw was left
  # alone (bugs review REPO-34). Only after a volume was synced: a bind-backend
  # repo's :rw is the live host checkout, which sync does not touch.
  if (( SYNCED_VOLUME )); then
    printf 'NOTE: a :rw attachment is the base volume itself, which sync updates. :rwcopy working copies\n'
    printf '      are NOT updated by sync — use ./repo.sh reset <name>, or remove the working-copy volumes to re-seed.\n'
  fi
  if (( ${#failed[@]} )); then
    printf 'ERROR: not synced: %s (the reason for each is above).\n' "${failed[*]}" >&2
    exit 1
  fi
}

# wc_owner <volume> <this HOME's id, or empty>: whose working copy it is, by its
# ai-containers.owner label (sandbox-common.sh: ai_containers_owner_id()): "this
# home", "another" — another HOME sharing this docker daemon (Docker Desktop's,
# shared by every WSL distro, where one user name gives the same launch paths) —
# or "unlabelled": made before there was a label, or by a launch that could not
# compute one, so nothing says whose.
wc_owner() {
  local o; o="$(docker_volume_label "$1" 'ai-containers.owner')"
  if [[ -z "$o" ]]; then printf 'unlabelled'
  elif [[ "$o" == "$2" ]]; then printf 'this home'
  else printf 'another'; fi
}

# List working-copy (:rwcopy) volumes with their parent repo, owner, originating
# launch directory (from labels), in-use state, and optionally size.
list_copies() {
  local show_sizes="$1"
  local copies; copies="$(repo_workcopy_volumes)"
  if [[ -z "$copies" ]]; then
    printf 'No :rwcopy working copies exist.\n'
    return 0
  fi
  local wc repo ldir inuse size owner own others=0 unlabelled=0
  own="$(ai_containers_owner_known)" || own=""
  printf '%-4s %-44s %-14s %-7s %-10s %s\n' "USE" "WORKING COPY VOLUME" "REPO" "SIZE" "OWNER" "LAUNCH DIR"
  while IFS= read -r wc; do
    [[ -z "$wc" ]] && continue
    if docker_volume_in_use "$wc"; then inuse="yes"; else inuse="no"; fi
    repo="$(docker_volume_label "$wc" 'ai-containers.repo')"; [[ -z "$repo" ]] && repo="?"
    ldir="$(docker_volume_label "$wc" 'ai-containers.launch-dir')"; [[ -z "$ldir" ]] && ldir="(unlabeled)"
    owner="$(wc_owner "$wc" "$own")"
    case "$owner" in another) others=$((others + 1)) ;; unlabelled) unlabelled=$((unlabelled + 1)) ;; esac
    size="-"
    (( show_sizes )) && size="$(docker run --rm --entrypoint sh -v "$wc":/v "$seed_image" -c 'du -sh /v 2>/dev/null | cut -f1' 2>/dev/null || echo '?')"
    printf '%-4s %-44s %-14s %-7s %-10s %s\n' "$inuse" "$wc" "$(_ac_term "$repo")" "$size" "$owner" "$(_ac_term "$ldir")"
  done <<< "$copies"
  if (( others )); then
    printf '\n"another": made by another home that shares this docker daemon (another WSL distro or user);\n'
    printf 'its launch directory is a path there, not here. ./repo.sh gc keeps it unless given --all.\n'
  fi
  if (( unlabelled )); then
    printf '\n"unlabelled": made before working copies were labelled with their home, so it may be\n'
    printf 'another home'"'"'s. ./repo.sh gc keeps it unless given --all.\n'
  fi
}

cmd_list() {
  local show_sizes=0 show_copies=0
  while (( $# )); do
    case "$1" in
      --sizes)  show_sizes=1 ;;
      --copies) show_copies=1 ;;
      -*)       printf 'ERROR: unknown flag %s\n' "$1" >&2; exit 1 ;;
      *)        printf 'ERROR: unexpected argument %s\n' "$1" >&2; exit 1 ;;
    esac
    shift
  done
  docker_volume_labels_load
  repo_registry_ensure
  # The size probe runs `du` inside the seed helper image; build it on demand.
  (( show_sizes )) && ensure_seed_image

  if (( show_copies )); then
    list_copies "$show_sizes"
    return 0
  fi

  # Names = union of base volumes (source of truth for existence, via labels) and
  # registry entries (covers Linux bind repos, which have no volume, and surfaces
  # registry/volume drift as MISSING). Volume labels win for type/source.
  local names; names="$(
    { repo_registry_names
      local v
      while IFS= read -r v; do [[ -n "$v" ]] && repo_name_from_volume "$v"; done < <(repo_base_volumes)
    } | sort -u
  )"
  if [[ -z "$names" ]]; then
    printf 'No repos found. Add one with: ./repo.sh add <name> <host-path|git-url>\n'
    return 0
  fi

  printf '%-16s %-5s %-8s %-19s %-3s %s\n' "NAME" "TYPE" "STATE" "LAST SYNCED" "WC" "SOURCE"
  local name record type source synced vol backend state size wc_count synced_h size_str
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    vol="$(repo_volume_name "$name")"
    record="$(repo_registry_lookup "$name" || true)"
    # Prefer self-describing volume labels; fall back to the registry record.
    type="$(docker_volume_label "$vol" 'ai-containers.type')"
    source="$(docker_volume_label "$vol" 'ai-containers.source')"
    if [[ -n "$record" ]]; then
      [[ -z "$type" ]]   && type="$(repo_record_field "$record" 2)"
      [[ -z "$source" ]] && source="$(repo_record_field "$record" 3)"
      synced="$(repo_record_field "$record" 5)"
      backend="$(repo_record_backend "$record")"
    else
      synced=""
      backend="volume"
    fi
    if [[ "$backend" == "bind" ]]; then
      if [[ -d "$source" ]]; then state="bind"; else state="bind!"; fi
    elif docker_volume_present "$vol"; then
      state="present"
    else
      state="MISSING"
    fi
    synced_h="-"
    [[ "$synced" =~ ^[0-9]+$ ]] && synced_h="$(fmt_epoch "$synced")"
    wc_count="$(repo_workcopy_volumes "$name" | grep -c . || true)"
    size_str=""
    if (( show_sizes )) && [[ "$state" == "present" ]]; then
      # Asked again right before `docker run -v`, which would make a volume that
      # went since the label table was loaded, empty and unlabelled (review of
      # the table, L1).
      if docker volume inspect "$vol" >/dev/null 2>&1; then
        size="$(docker run --rm --entrypoint sh -v "$vol":/v "$seed_image" -c 'du -sh /v 2>/dev/null | cut -f1' 2>/dev/null || echo '?')"
        size_str="  (${size})"
      else
        state="MISSING"
      fi
    fi
    printf '%-16s %-5s %-8s %-19s %-3s %s%s\n' "$(_ac_term "$name")" "$(_ac_term "${type:-?}")" "$state" "$synced_h" "$wc_count" "$(_ac_term "$source")" "$size_str"
  done <<< "$names"
}

# foreign_base_owner <name> <vol>: the repo another than <name> that <vol>'s
# ai-containers.repo label names, or nothing. A volume is found by name, and
# under a nested REPO_VOLUME_PREFIX two repos' names collide: `rm team-repo-x`
# deleted repo x's base volume of prefix <p>-repo-team, labelled x (bugs review
# REPO-11). An unlabelled volume — one made before labels — names no owner.
foreign_base_owner() {
  local owner
  owner="$(docker_volume_label "$2" ai-containers.repo)"
  [[ -n "$owner" && "$owner" != "$1" ]] && printf '%s' "$owner"
  return 0
}

cmd_rm() {
  local name="$1" assume_yes=0
  [[ "${2:-}" == "--yes" ]] && assume_yes=1
  [[ -z "$name" ]] && { printf 'ERROR: usage: ./repo.sh rm <name> [--yes]\n' >&2; exit 1; }
  validate_repo_name "$name" || exit 1
  registry_unreadable_refuse "repo '$name' not removed"

  if ! repo_is_registered "$name" && ! docker volume inspect "$(repo_volume_name "$name")" >/dev/null 2>&1; then
    printf "Nothing to remove: '%s' is neither registered nor has a volume.\n" "$name"
    return 0
  fi

  local vol; vol="$(repo_volume_name "$name")"
  # Find any per-workspace writable working copies.
  local workcopies; workcopies="$(repo_workcopy_volumes "$name")"
  local has_base=0 owner
  docker volume inspect "$vol" >/dev/null 2>&1 && has_base=1
  if (( has_base )); then
    owner="$(foreign_base_owner "$name" "$vol")"
    if [[ -n "$owner" ]]; then
      printf 'ERROR: volume %s is labelled for repo "%s", not "%s"; refusing to remove it.\n' "$vol" "$(_ac_term "$owner")" "$name" >&2
      if [[ "$vol" == *"-repo-$owner" ]]; then
        printf '       It is repo "%s" of REPO_VOLUME_PREFIX=%s, whose name collides with this one;\n' "$(_ac_term "$owner")" "$(_ac_term "${vol%-repo-"$owner"}")" >&2
        printf '       "%s" has no base volume of its own under this prefix.\n' "$name" >&2
      fi
      if repo_is_registered "$name"; then
        printf '       To drop only the registry entry for "%s", delete its line from %s;\n' "$name" "$repo_registry_file" >&2
        printf '       its own working copies, if any: ./repo.sh gc --repo %s\n' "$name" >&2
      fi
      exit 1
    fi
  fi

  printf 'About to remove repo "%s":\n' "$name"
  if (( has_base )); then
    printf '  - base volume:    %s\n' "$vol"
  else
    printf '  - (no volume — bind-mount backend; host source is left untouched)\n'
  fi
  if [[ -n "$workcopies" ]]; then
    printf '  - working copies (may contain UNCOMMITTED changes):\n'
    printf '      %s\n' $workcopies
  fi
  printf '  - registry entry in %s\n' "$repo_registry_file"
  if _set_copies "$name"; then
    printf '      To go on in one of these sets later, add the repository again first, under the same name.\n'
  fi

  if (( ! assume_yes )); then
    if [[ -t 0 ]]; then
      read -r -p "Proceed? Type 'yes' to confirm: " reply
      [[ "$reply" == "yes" ]] || { echo "Aborted."; exit 1; }
    else
      printf 'ERROR: refusing to remove non-interactively without --yes.\n' >&2
      exit 1
    fi
  fi

  # Each removal is checked: docker refuses a volume a container uses, a stopped
  # one too, and rm said "OK: removed" and dropped the registry line with the
  # volume still there (bugs review REPO-25). The line is kept while the base
  # volume is.
  local wc base_left=0; local -a stuck=()
  # Not while a copy is made from it: docker would make an empty volume of the name for whoever comes next.
  if (( has_base )); then
    _base_claim "$vol" --without || exit 1
    docker volume rm "$vol" >/dev/null 2>&1 || { stuck+=("$vol"); base_left=1; }
    repo_base_release "$vol"
  fi
  for wc in $workcopies; do
    docker volume rm "$wc" >/dev/null 2>&1 || stuck+=("$wc")
  done
  (( base_left )) || repo_registry_remove "$name"
  if (( ${#stuck[@]} )); then
    printf 'ERROR: could not remove %d volume(s) of repo "%s"; a container, a stopped one too, may still use them:\n' "${#stuck[@]}" "$name" >&2
    for wc in "${stuck[@]}"; do printf '         %s   (see: docker ps -a --filter volume=%s)\n' "$wc" "$wc" >&2; done
    if (( base_left )); then
      printf '       Its registry entry is kept while its base volume exists. Remove those containers, then run ./repo.sh rm %s again.\n' "$name" >&2
    else
      printf '       Its base volume and registry entry are gone. Remove those containers, then: docker volume rm <volume>\n' >&2
    fi
    exit 1
  fi
  printf 'OK: removed repo "%s".\n' "$name"
}

# _settings_of <checkout>: the file of settings that git goes by in there, from the files, as git
# finds it: the nearest .git at or above; a file there (a linked worktree, a submodule) names
# the git directory, and its commondir the one that has the settings. Never by git, which would
# go by them. 1 where there is none, or it cannot be read.
_settings_of() {
  local d="$1" gd said=""
  while [[ ! -e "$d/.git" && ! -L "$d/.git" ]]; do [[ -n "$d" ]] || return 1; d="${d%/*}"; done
  gd="$d/.git"
  if [[ ! -d "$gd" ]]; then
    [[ -f "$gd" ]] && _ac_read_bounded said head -c 4096 -- "$gd" && [[ "$said" == "gitdir: "* ]] || return 1
    gd="${said#gitdir: }"; [[ "$gd" == /* ]] || gd="$d/$gd"
  fi
  if [[ -f "$gd/commondir" ]]; then
    _ac_read_bounded said head -c 4096 -- "$gd/commondir" || return 1
    [[ "$said" == /* ]] || said="$gd/$said"
    gd="$said"
  fi
  gd="$(cd -P -- "$gd" 2>/dev/null && pwd -P)" && [[ -f "$gd/config" ]] && printf '%s' "$gd/config"
}

# Reset a single registered repo to a clean state (used by cmd_reset).
# _reset_volume <name> <type> <source> <volume> <1 where that is there> <primary branch>: reset_one's part that
# writes to the base volume.
_reset_volume() {
  local name="$1" type="$2" source="$3" vol="$4" primary="$6"
  if (( ! $5 )); then
    printf '  %s: base volume missing — re-seeding clean from source.\n' "$name"
    seed_binds_check "$type" "$source" "$name" || return 1
    seed_new_volume "$name" "$type" "$source" || return 1
  elif [[ "$type" != "git" ]]; then
    sync_from_path "$name" "$vol" "$source" reset || return 1
  else
    reset_git "$vol" "$primary" || return 1
  fi
}
reset_one() {
  local name="$1" primary="${2:-}"
  # A repo skipped is a repo not synced or reset: it returns 1, so the run names
  # it and exits non-zero (bugs review REPO-28). Only `--all` reaches this one,
  # with a registry line it cannot look up again.
  local record; record="$(repo_registry_lookup "$name")" || {
    printf "  SKIP %s: not registered.\n" "$name" >&2
    return 1
  }
  local type source vol backend
  type="$(repo_record_field "$record" 2)"
  source="$(repo_record_field "$record" 3)"
  vol="$(repo_volume_name "$name")"
  backend="$(repo_record_backend "$record")"

  if [[ "$backend" == "bind" ]]; then
    printf '  %s: bind-mount backend — host source %s is live; not touching host files.\n' "$name" "$source"
    printf '         git there runs programs that the settings of the repository name. Where an agent can have\n'
    local settings; settings="$(_settings_of "$source")" || settings=""
    printf '         written to it, read them first, with no git%s\n' "${settings:+: cat -v $(_ac_q "$settings")}"
    printf '         Then clean it directly, e.g.: git -C %s reset --hard && git -C %s clean -ffdx\n' "$(_ac_q "$source")" "$(_ac_q "$source")"
    return 0
  fi

  # Before anything is removed: a base volume that belongs to another repo is not
  # this one's to reset (REPO-11).
  local owner; owner="$(foreign_base_owner "$name" "$vol")"
  if [[ -n "$owner" ]]; then
    printf '  SKIP %s: volume %s is labelled for repo "%s"; left untouched.\n' "$name" "$vol" "$(_ac_term "$owner")" >&2
    return 1
  fi

  # Every step is checked here, not left to `set -e`, which bash ignores in
  # cmd_reset's `||` list: one repo that fails no longer ends `reset --all`
  # before the rest (bugs review REPO-24).
  ensure_seed_image
  local base=0
  docker volume inspect "$vol" >/dev/null 2>&1 && base=1
  # A git repo with no branch to reset onto — the remote could not be cloned
  # (STALE), the inspection did not run, or the remote names no primary — is
  # left untouched, its working copies included, before anything is removed:
  # they were removed, unchecked, and the run ended "OK" (bugs review REPO-22).
  # Guessing a branch would be inventing the target of a destructive operation.
  if (( base )) && [[ "$type" == "git" && -z "$primary" ]]; then
    printf '  %s: %s — left untouched, its working copies included.\n' "$name" "${RESET_SKIP[$name]:-no branch to reset onto}" >&2
    return 1
  fi

  _base_writing "$vol" _reset_volume "$name" "$type" "$source" "$vol" "$base" "$primary" || return 1

  # Drop per-workspace writable working copies (that is where active edits live)
  # only once the base volume is reset: removed first, they were lost whenever
  # that step then failed — a re-seed with no network, a path source gone, a
  # remote that refused the clone this time — and the repo was otherwise left
  # as it was (review of the REPO-22 fix).
  local workcopies wc wc_left=0 wc_own wc_who
  workcopies="$(repo_workcopy_volumes "$name")"
  wc_own="$(ai_containers_owner_known)" || wc_own=""
  for wc in $workcopies; do
    # Another home's, and one made before owner labels, are kept, as gc keeps
    # them, and named in the summary (GAP-36); and only a copy the summary
    # listed is removed: one made while the question waited was removed unlisted
    # (review of the GAP-36 fix).
    wc_who="$(wc_owner "$wc" "$wc_own")"
    if [[ "$wc_who" == unlabelled ]]; then
      printf '  %s: kept working copy %s (made before owner labels)\n' "$name" "$wc"; continue
    elif [[ "$wc_who" != 'this home' ]]; then
      printf '  %s: kept working copy %s (another home'"'"'s)\n' "$name" "$wc"; continue
    elif [[ " ${RESET_COPIES[$name]:-} " != *" $wc "* ]]; then
      printf '  %s: kept working copy %s (made after the summary listed the copies)\n' "$name" "$wc"; continue
    fi
    if docker volume rm "$wc" >/dev/null 2>&1; then
      printf '  %s: removed working copy %s\n' "$name" "$wc"
    else
      printf '  WARNING: %s: could not remove working copy %s; a container, a stopped one too, may still use it.\n' "$name" "$wc" >&2
      wc_left=1
    fi
  done

  local now added; now="$(date +%s)"
  added="$(repo_record_field "$record" 4)"
  repo_registry_upsert "$name" "$type" "$source" "$added" "$now" "$backend" || return 1
  if (( wc_left )); then
    printf '  %s: reset, but a working copy is still there (named above).\n' "$name" >&2
    return 1
  fi
  printf '  OK: %s reset to a clean state.\n' "$name"
}

# What `reset` is about to destroy, gathered BEFORE anything is destroyed.
#
# Filled by collect_inspections(), read by the prompt and then by reset_one, so
# the branch named in the summary is the branch reset is handed — not a second
# derivation that could disagree with what was approved.
declare -A RESET_PRIMARY=()
# The :rwcopy working copies of this home's the summary listed, per repo: the
# only ones reset_one removes (GAP-36).
declare -A RESET_COPIES=()
# Why a git repo with a base volume has no primary: reset_one says it, and
# leaves the repo untouched.
declare -A RESET_SKIP=()
RESET_SUMMARY=()
RESET_AT_RISK=0

# _reset_copies_summary <name>: each :rwcopy working copy of <name> that reset
# removes, with where it was launched from, counted at risk since reset does not
# inspect it, and each it keeps, as gc keeps them: another home's, and one made
# before owner labels. reset removed every copy, another home's included, and
# named none before the question (feature-gaps review GAP-36).
_reset_copies_summary() {
  local wc own owner ldir
  own="$(ai_containers_owner_known)" || own=""
  for wc in $(repo_workcopy_volumes "$1"); do
    ldir="$(docker_volume_label "$wc" 'ai-containers.launch-dir')"; [[ -n "$ldir" ]] || ldir="?"
    owner="$(wc_owner "$wc" "$own")"
    case "$owner" in
      'this home')
        RESET_SUMMARY+=("      REMOVE working copy ${wc} (launched from $(_ac_term "$ldir")) — not inspected  <-- may hold uncommitted work")
        RESET_COPIES["$1"]+="${wc} "
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 )) ;;
      unlabelled)
        RESET_SUMMARY+=("      KEEP working copy ${wc} (launched from $(_ac_term "$ldir")) — made before owner labels, maybe another home's; ./repo.sh gc --repo $1 --all removes it") ;;
      *)
        RESET_SUMMARY+=("      KEEP working copy ${wc} (launched from $(_ac_term "$ldir")) — another home's on this docker; ./repo.sh gc --repo $1 --all removes it") ;;
    esac
  done
}

collect_inspections() {   # $@ = repo names
  local name record type vol backend line kind rest br unpushed flags
  for name in "$@"; do
    record="$(repo_registry_lookup "$name")" || continue
    type="$(repo_record_field "$record" 2)"
    backend="$(repo_record_backend "$record")"
    vol="$(repo_volume_name "$name")"

    # Bind-backed repos are the live host checkout and reset never writes to
    # them; path-sourced volumes are mirrored from the host, not branched.
    if [[ "$backend" == "bind" ]]; then
      RESET_SUMMARY+=("  - ${name}: bind-mount backend — host source untouched")
      continue
    fi
    # Before the type branches, so a path repo on another repo's volume is not
    # announced as re-mirrored (a missing volume names no owner).
    local owner; owner="$(foreign_base_owner "$name" "$vol")"
    if [[ -n "$owner" ]]; then
      RESET_SUMMARY+=("  - ${name}: ${vol} is labelled for repo '$(_ac_term "$owner")' — will be left untouched")
      continue
    fi
    if [[ "$type" != "git" ]]; then
      RESET_SUMMARY+=("  - ${name}: re-mirrored from its host source (no branches)")
      _reset_copies_summary "$name"
      continue
    fi
    if ! docker volume inspect "$vol" >/dev/null 2>&1; then
      RESET_SUMMARY+=("  - ${name}: base volume missing — will be re-cloned clean")
      _reset_copies_summary "$name"
      continue
    fi

    ensure_seed_image
    local branches=() tags=() nested=() modules=() refs=() wtheads=() primary="" stale="" stash_n="" nested_more="" modules_more="" refs_more="" wtheads_more="" detached="" ended=""
    while IFS= read -r line; do
      kind="${line%%|*}"; rest="${line#*|}"
      case "$kind" in
        PRIMARY) primary="$rest" ;;
        STALE)   stale="$rest" ;;
        BRANCH)
          br="${rest%%|*}"; rest="${rest#*|}"
          unpushed="${rest%%|*}"; flags="${rest#*|}"
          branches+=("${br}|${unpushed}|${flags}")
          ;;
        STASH) stash_n="$rest" ;;
        TAG)   tags+=("$rest") ;;
        NESTED) nested+=("$rest") ;;
        NESTED-MORE) nested_more="$rest" ;;
        DETACHED) detached="$rest" ;;
        MODULE) modules+=("$rest") ;;
        MODULE-MORE) modules_more="$rest" ;;
        REF) refs+=("$rest") ;;
        REF-MORE) refs_more="$rest" ;;
        WTHEAD) wtheads+=("$rest") ;;
        WTHEAD-MORE) wtheads_more="$rest" ;;
        END) ended=1 ;;
      esac
    done < <(inspect_git "$vol")

    [[ -n "$primary" ]] && RESET_PRIMARY["$name"]="$primary"

    if [[ -z "$primary" ]]; then
      # No branch to reset onto, and the reason, in the summary the user
      # approves: the helper prints no PRIMARY when the remote could not be
      # cloned (STALE), and none at all when it did not run (git_helper_run's
      # ERROR is on stderr, above). Nothing of the repo is removed (REPO-22).
      local why
      if [[ -n "$stale" ]]; then why="STALE: its recorded remote could not be cloned ($(_ac_term "$stale"))"
      elif [[ -z "$ended" ]]; then why="it could not be inspected (the error is above)"
      else why="its remote has no primary branch to reset onto (no HEAD, main or master)"; fi
      RESET_SKIP["$name"]="$why"
      RESET_SUMMARY+=("  - ${name}: ${why} — will be left untouched, its working copies included")
      continue
    fi
    local entry
    RESET_SUMMARY+=("  - ${name}: switches to '${primary}'")
    # The helper's last record. Without it the inspection was cut short (the
    # helper killed, out of memory say), and whatever it had not reported yet —
    # the branches after the last one listed, the stash, the tags — is unknown
    # (REPO-16).
    if [[ -z "$ended" ]]; then
      RESET_SUMMARY+=("      INSPECTION CUT SHORT — branches, the stash and tags it did not report are unknown  <-- may hold unpushed work")
      RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
    fi
    # The primary branch is moved to the remote's tip, so commits it has that no
    # remote has are lost exactly like a deleted branch's: they were skipped here
    # with no warning (review of REPO-8).
    for entry in "${branches[@]}"; do
      br="${entry%%|*}"; rest="${entry#*|}"; unpushed="${rest%%|*}"
      [[ "$br" == "$primary" ]] || continue
      if [[ ! "$unpushed" =~ ^[0-9]+$ ]]; then
        RESET_SUMMARY+=("      MOVE ${br} to the remote's tip — unpushed count unknown  <-- may hold unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      elif [[ "$unpushed" -gt 0 ]]; then
        RESET_SUMMARY+=("      MOVE ${br} to the remote's tip — ${unpushed} commit(s) not on any remote  <-- unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      fi
    done

    for entry in "${branches[@]}"; do
      br="${entry%%|*}"; rest="${entry#*|}"
      unpushed="${rest%%|*}"
      [[ "$br" == "$primary" ]] && continue
      # A count the helper could not make (`?`) is never read as 0 — that is the
      # branch a summary saying "pushed" would lose.
      if [[ ! "$unpushed" =~ ^[0-9]+$ ]]; then
        RESET_SUMMARY+=("      DELETE ${br} — unpushed count unknown  <-- may hold unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      elif [[ "${unpushed:-0}" -gt 0 ]]; then
        RESET_SUMMARY+=("      DELETE ${br} — ${unpushed} commit(s) not on any remote  <-- unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      else
        RESET_SUMMARY+=("      DELETE ${br} — pushed")
      fi
    done
    # Commits made on a detached HEAD are on no branch, and replacing .git drops
    # them: the summary listed only the branches (bugs review REPO-21).
    if [[ -n "$detached" ]]; then
      if [[ ! "$detached" =~ ^[0-9]+$ ]]; then
        RESET_SUMMARY+=("      DROP the detached HEAD — unpushed count unknown  <-- may hold unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      elif (( 10#$detached > 0 )); then
        RESET_SUMMARY+=("      DROP the detached HEAD — ${detached} commit(s) not on any remote  <-- unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      fi
    fi
    # A ref outside branches and tags (git notes, refs/wip/*, refs/original/*),
    # and a linked worktree's detached HEAD, go with .git, and with them the
    # commits only they hold: the summary listed neither (bugs review REPO-33).
    local rf rn ru
    for rf in ${refs[@]+"${refs[@]}"}; do
      rn="${rf%%|*}"; ru="${rf#*|}"
      if [[ ! "$ru" =~ ^[0-9]+$ ]]; then
        RESET_SUMMARY+=("      DROP ${rn} — unpushed count unknown  <-- may hold unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      elif (( 10#$ru > 0 )); then
        RESET_SUMMARY+=("      DROP ${rn} — ${ru} commit(s) not on any remote  <-- unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      else
        RESET_SUMMARY+=("      DROP ${rn} — its commits are on a remote")
      fi
    done
    if [[ -n "$refs_more" ]]; then
      RESET_SUMMARY+=("      DROP ${refs_more} more refs outside branches, tags and remote-tracking refs  <-- not listed")
      [[ "$refs_more" =~ ^[0-9]+$ ]] && RESET_AT_RISK=$(( RESET_AT_RISK + refs_more )) || RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
    fi
    for rf in ${wtheads[@]+"${wtheads[@]}"}; do
      rn="${rf%%|*}"; ru="${rf#*|}"
      if [[ ! "$ru" =~ ^[0-9]+$ ]]; then
        RESET_SUMMARY+=("      DROP linked worktree ${rn}'s detached HEAD — unpushed count unknown  <-- may hold unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      elif (( 10#$ru > 0 )); then
        RESET_SUMMARY+=("      DROP linked worktree ${rn}'s detached HEAD — ${ru} commit(s) not on any remote  <-- unpushed work")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      fi
    done
    if [[ -n "$wtheads_more" ]]; then
      RESET_SUMMARY+=("      DROP ${wtheads_more} more linked worktrees' detached HEADs  <-- not listed")
      [[ "$wtheads_more" =~ ^[0-9]+$ ]] && RESET_AT_RISK=$(( RESET_AT_RISK + wtheads_more )) || RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
    fi
    # A submodule's repository in .git/modules goes with .git, and with it any
    # commit never pushed to the submodule's remote (bugs review REPO-20).
    local mp
    for mp in ${modules[@]+"${modules[@]}"}; do
      RESET_SUMMARY+=("      REMOVE .git/modules/${mp} — a submodule's repository  <-- its commits are not on this repo's remote")
      RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
    done
    if [[ -n "$modules_more" ]]; then
      RESET_SUMMARY+=("      REMOVE ${modules_more} more submodule repositories in .git/modules  <-- not listed")
      [[ "$modules_more" =~ ^[0-9]+$ ]] && RESET_AT_RISK=$(( RESET_AT_RISK + modules_more )) || RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
    fi
    # A git repository inside the checkout (an initialised submodule, an editable
    # install's clone) is removed before reset runs git; its own history is not
    # on this repository's remote, so it is counted at risk (REPO-5).
    local np
    for np in ${nested[@]+"${nested[@]}"}; do
      RESET_SUMMARY+=("      REMOVE ${np} — a git repository inside the checkout  <-- its history is not on this repo's remote")
      RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
    done
    if [[ -n "$nested_more" ]]; then
      RESET_SUMMARY+=("      REMOVE ${nested_more} more git repositories inside the checkout  <-- not listed")
      [[ "$nested_more" =~ ^[0-9]+$ ]] && RESET_AT_RISK=$(( RESET_AT_RISK + nested_more )) || RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
    fi
    # Besides branches, replacing .git loses the stash and any tag the remote
    # does not have (bugs review REPO-8); a tag can hold the only reference to a
    # commit, and none of it can be undone.
    if [[ -n "$stash_n" ]]; then
      if [[ "$stash_n" =~ ^[0-9]+$ ]]; then
        RESET_SUMMARY+=("      DROP the stash (${stash_n} entr(y/ies))  <-- not kept by reset")
      else
        RESET_SUMMARY+=("      DROP the stash (entries unknown)  <-- not kept by reset")
      fi
      RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
    fi
    local tg tname tkept ton
    for tg in ${tags[@]+"${tags[@]}"}; do
      tname="${tg%%|*}"; tg="${tg#*|}"; tkept="${tg%%|*}"; ton="${tg#*|}"
      [[ "$tkept" == yes ]] && continue
      if [[ "$tkept" == same ]]; then
        RESET_SUMMARY+=("      REPLACE tag ${tname} with the remote's, which marks the same commit (this tag's own object, its message or signature, is not kept)")
      elif [[ "$tkept" == moved ]]; then
        # The remote's tag of that name replaces this one (REPO-15).
        if [[ "$ton" == yes ]]; then
          RESET_SUMMARY+=("      REPLACE tag ${tname} with the remote's, which marks another commit (this one's commit is kept by the remote)")
        elif [[ "$ton" == '?' ]]; then
          RESET_SUMMARY+=("      REPLACE tag ${tname} with the remote's, which marks another commit — whether the remote keeps this one's commit is unknown  <-- may be lost")
          RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
        else
          RESET_SUMMARY+=("      REPLACE tag ${tname} with the remote's, which marks another commit — this one's commit is on no remote branch or tag  <-- lost")
          RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
        fi
      elif [[ "$ton" == yes ]]; then
        RESET_SUMMARY+=("      DROP tag ${tname} — not on the remote (the commit it marks is kept by the remote, on a branch or tag)")
      elif [[ "$tkept" == '?' || "$ton" == '?' ]]; then
        RESET_SUMMARY+=("      DROP tag ${tname} — whether the remote has it, or its commit, is unknown  <-- may be lost")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      else
        RESET_SUMMARY+=("      DROP tag ${tname} — not on the remote, and the commit it marks is on no remote branch or tag  <-- lost")
        RESET_AT_RISK=$(( RESET_AT_RISK + 1 ))
      fi
    done
    _reset_copies_summary "$name"
  done
}

cmd_reset() {
  local assume_yes=0 do_all=0 name=""
  while (( $# )); do
    case "$1" in
      --yes|-y) assume_yes=1 ;;
      --all)    do_all=1 ;;
      -*)       printf 'ERROR: unknown flag %s\n' "$1" >&2; exit 1 ;;
      *)        [[ -n "$name" ]] && { printf 'ERROR: reset takes a single <name> (or --all).\n' >&2; exit 1; }; name="$1" ;;
    esac
    shift
  done

  if (( do_all )) && [[ -n "$name" ]]; then
    printf 'ERROR: pass either <name> or --all, not both.\n' >&2; exit 1
  fi
  if (( ! do_all )) && [[ -z "$name" ]]; then
    printf 'ERROR: usage: ./repo.sh reset <name|--all> [--yes]\n' >&2; exit 1
  fi
  (( do_all )) || validate_repo_name "$name" || exit 1
  registry_unreadable_refuse 'nothing reset'

  local targets=()
  if (( do_all )); then
    local n
    while IFS= read -r n; do [[ -n "$n" ]] && targets+=("$n"); done < <(repo_registry_names)
    if (( ${#targets[@]} == 0 )); then
      printf 'No repos registered. Nothing to reset.\n'
      return 0
    fi
  else
    repo_is_registered "$name" || {
      printf "ERROR: repo '%s' is not registered. See: ./repo.sh list\n" "$name" >&2
      exit 1
    }
    targets+=("$name")
  fi

  # The inspection runs FIRST and unconditionally — before the prompt, and even
  # under --yes. It is also the fetch, so the "not on any remote" counts below
  # are measured against current remote refs rather than whatever this volume
  # last happened to see.
  collect_inspections "${targets[@]}"

  printf 'About to RESET the following repo(s) to a clean state:\n'
  local l; for l in "${RESET_SUMMARY[@]}"; do printf '%s\n' "$l"; done
  printf 'This DISCARDS uncommitted changes and untracked/ignored files (git: reset --hard\n'
  printf '+ clean -ffdx; path: rsync mirror), DELETES the local branches, the stash, the\n'
  printf 'tags, the other refs, the linked worktrees'"'"' detached HEADs and the nested\n'
  printf 'repositories listed above, and removes this home'"'"'s :rwcopy working copies listed above.\n'
  printf 'Cannot be undone.\n'
  for l in "${targets[@]}"; do _set_copies "$l" || true; done
  if (( RESET_AT_RISK > 0 )); then
    printf '\nWARNING: %s item(s) above (branches, a stash, tags, refs, repositories, working copies) hold work that is on no remote.\n' "$RESET_AT_RISK"
    printf '         Resetting discards it. Push it first if you want it.\n\n'
  fi

  if (( ! assume_yes )); then
    if [[ -t 0 ]]; then
      read -r -p "Type 'yes' to confirm: " reply
      [[ "$reply" == "yes" ]] || { echo "Aborted."; exit 1; }
    else
      printf 'ERROR: refusing to reset non-interactively without --yes.\n' >&2
      exit 1
    fi
  fi

  # ensure_seed_image runs lazily inside reset_one (only for non-bind repos).
  # Each repo is tried, and each not reset is named, with a non-zero status: a
  # repo left untouched ended "OK: reset complete" (REPO-22), and one that
  # failed ended `reset --all` before the rest (REPO-24).
  local target; local -a failed=()
  for target in "${targets[@]}"; do
    reset_one "$target" "${RESET_PRIMARY[$target]:-}" || failed+=("$target")
  done
  if (( ${#failed[@]} )); then
    printf 'ERROR: not reset: %s (the reason for each is above).\n' "${failed[*]}" >&2
    exit 1
  fi
  printf 'OK: reset complete.\n'
}

# Prune :rwcopy working-copy volumes. By default removes ALL of this home's
# working copies (of all repos): those whose ai-containers.owner label is this
# HOME's id (wc_owner). Another home's, and an unlabelled one (made before the
# label, or by a launch that could not compute it), which may be another's, are
# kept unless --all. Narrow with --repo <name>, and/or restrict to copies not
# currently mounted by a running container with --unused. Working copies may hold
# UNCOMMITTED work, so it confirms unless --yes.
cmd_gc() {
  local target_repo="" only_unused=0 assume_yes=0 all_homes=0
  while (( $# )); do
    case "$1" in
      --repo)   shift; target_repo="${1:-}"; [[ -z "$target_repo" ]] && { printf 'ERROR: --repo needs a name\n' >&2; exit 1; } ;;
      --unused) only_unused=1 ;;
      --all)    all_homes=1 ;;
      --yes|-y) assume_yes=1 ;;
      -*)       printf 'ERROR: unknown flag %s\n' "$1" >&2; exit 1 ;;
      *)        printf 'ERROR: unexpected argument %s\n' "$1" >&2; exit 1 ;;
    esac
    shift
  done
  [[ -n "$target_repo" ]] && { validate_repo_name "$target_repo" || exit 1; }

  docker_volume_labels_load
  local all; all="$(repo_workcopy_volumes "$target_repo")"
  if [[ -z "$all" ]]; then
    printf 'No working copies%s found.\n' "${target_repo:+ for repo \"$target_repo\"}"
    _set_copies "$target_repo" || true
    return 0
  fi

  local victims=() wc repo ldir inuse owner own why
  own="$(ai_containers_owner_known)" || own=""
  printf 'Working copies%s:\n' "${target_repo:+ for \"$target_repo\"}"
  printf '  %-4s %-44s %-14s %-10s %s\n' "USE" "VOLUME" "REPO" "OWNER" "LAUNCH DIR"
  while IFS= read -r wc; do
    [[ -z "$wc" ]] && continue
    if docker_volume_in_use "$wc"; then inuse="yes"; else inuse="no"; fi
    repo="$(docker_volume_label "$wc" 'ai-containers.repo')"; [[ -z "$repo" ]] && repo="?"
    ldir="$(docker_volume_label "$wc" 'ai-containers.launch-dir')"; [[ -z "$ldir" ]] && ldir="(unlabeled)"
    owner="$(wc_owner "$wc" "$own")"
    if (( only_unused )) && [[ "$inuse" == "yes" ]]; then
      printf '  %-4s %-44s %-14s %-10s %s  [in use — kept]\n' "$inuse" "$wc" "$(_ac_term "$repo")" "$owner" "$(_ac_term "$ldir")"
      continue
    fi
    if (( ! all_homes )) && [[ "$owner" != "this home" ]]; then
      if [[ "$owner" == another ]]; then why="another home's"; else why="no owner label"; fi
      printf '  %-4s %-44s %-14s %-10s %s  [%s — kept; --all removes it]\n' "$inuse" "$wc" "$(_ac_term "$repo")" "$owner" "$(_ac_term "$ldir")" "$why"
      continue
    fi
    printf '  %-4s %-44s %-14s %-10s %s\n' "$inuse" "$wc" "$(_ac_term "$repo")" "$owner" "$(_ac_term "$ldir")"
    victims+=("$wc")
  done <<< "$all"

  _set_copies "$target_repo" || true
  if (( ${#victims[@]} == 0 )); then
    printf 'Nothing to remove.\n'
    return 0
  fi

  printf '\nAbout to remove %d working-copy volume(s). These may hold UNCOMMITTED work.\n' "${#victims[@]}"
  if (( ! assume_yes )); then
    if [[ -t 0 ]]; then
      read -r -p "Type 'yes' to confirm: " reply
      [[ "$reply" == "yes" ]] || { echo "Aborted."; exit 1; }
    else
      printf 'ERROR: refusing to remove non-interactively without --yes.\n' >&2
      exit 1
    fi
  fi

  local v removed=0; local -a stuck=()
  for v in "${victims[@]}"; do
    if docker volume rm "$v" >/dev/null 2>&1; then
      printf '  removed %s\n' "$v"; removed=$((removed + 1))
    else
      printf '  WARN: could not remove %s (in use?)\n' "$v" >&2
      stuck+=("$v")
    fi
  done
  # A copy docker would not remove is still there, so the run is not "OK": it
  # exits non-zero, as rm does (REPO-25), so a script that prunes can tell.
  if (( ${#stuck[@]} )); then
    printf 'ERROR: removed %d of %d working-copy volume(s); docker would not remove these, which a container,\n' "$removed" "${#victims[@]}" >&2
    printf '       a stopped one too, may still use:\n' >&2
    for v in "${stuck[@]}"; do printf '         %s   (see: docker ps -a --filter volume=%s)\n' "$v" "$v" >&2; done
    exit 1
  fi
  printf 'OK: removed %d working-copy volume(s).\n' "$removed"
}

# Rebuild the registry (repos.conf) from the self-describing base-volume labels.
# Use this to recover a lost/stale registry, or to adopt repos seeded elsewhere.
# Additive and healing: it inserts/updates the volume-backed repos found on this
# machine and preserves their existing added/synced timestamps when known. It does
# NOT touch Linux bind-backend entries (they have no volume) and does NOT delete
# anything.
cmd_reindex() {
  repo_registry_ensure
  docker_volume_labels_load
  local now; now="$(date +%s)"
  local count=0 vol name type source record added synced missing kept
  while IFS= read -r vol; do
    [[ -z "$vol" ]] && continue
    name="$(repo_name_from_volume "$vol")"
    type="$(docker_volume_label "$vol" 'ai-containers.type')"
    source="$(docker_volume_label "$vol" 'ai-containers.source')"
    # Labels are fixed when a volume is made, so `sync` cannot give it the one it
    # lacks (and refuses a git repo with no source label): only re-creating it
    # does, under a name `add` takes, removed the way `rm` can (bugs review
    # REPO-32). A repo's registry line, if it has one, is left as it is.
    if [[ -z "$type" || -z "$source" ]]; then
      missing="ai-containers.source"
      [[ -n "$type" ]] || missing="ai-containers.type"
      [[ -n "$type" || -n "$source" ]] || missing="ai-containers.type or ai-containers.source"
      printf 'skip %s: volume "%s" has no %s label (made by an older version?),\n' "$(_ac_term "$name")" "$(_ac_term "$vol")" "$missing" >&2
      kept=""; repo_registry_lookup "$name" >/dev/null 2>&1 && kept=", and its registry entry is kept"
      printf '     and a label cannot be added to a volume; it is not indexed%s. To index it, re-create it:\n' "$kept" >&2
      if ! validate_repo_name "$name" >/dev/null 2>&1; then
        printf '     docker volume rm %s, then ./repo.sh add <a new name> <its source>\n' "$(_ac_term "$vol")" >&2
        [[ -z "$kept" ]] || printf '     Its line in %s is one ./repo.sh rm cannot remove: delete it there.\n' "$repo_registry_file" >&2
      elif [[ "$name" == *--* ]]; then
        printf '     ./repo.sh rm %s, then ./repo.sh add <a new name, with no "--"> <its source>\n' "$(_ac_term "$name")" >&2
      else
        printf '     ./repo.sh rm %s, then ./repo.sh add %s <its source>\n' "$(_ac_term "$name")" "$(_ac_term "$name")" >&2
      fi
      continue
    fi
    # The registry is one line per repo, fields split at '|': a label it cannot
    # hold as written would corrupt it, so that volume is left out, said.
    if ! validate_repo_name "$name" >/dev/null 2>&1 || [[ "$type" != git && "$type" != path ]] \
       || [[ "$source" == *[$'|\n\r']* ]]; then
      printf 'skip %s: volume "%s" is labelled with a repo name, type or source the registry cannot hold\n' "$(_ac_term "$name")" "$(_ac_term "$vol")" >&2
      printf '     (a name of lowercase letters, digits and dashes, a type of git or path, a source with no | or\n' >&2
      printf '     line break); it is not indexed.\n' >&2
      continue
    fi
    record="$(repo_registry_lookup "$name" || true)"
    # A bind-backend entry is the repo of this machine's checkout: a volume of its
    # name (another home's on a shared daemon, one an earlier REPO_BACKEND made)
    # replaced it, and REPOS=<name> then mounted that volume, perhaps another
    # repo's, while this said bind entries were left as they are (bugs review
    # REPO-36). It is kept, and the volume named.
    if [[ -n "$record" && "$(repo_record_backend "$record")" == bind ]]; then
      printf 'skip %s: a bind-backend entry (a checkout on this machine) has the name of volume "%s";\n' "$(_ac_term "$name")" "$(_ac_term "$vol")" >&2
      printf '     the entry is kept. The volume may be another home'"'"'s, on a docker several homes share:\n' >&2
      printf '     remove it (docker volume rm %s) only if you know it is not.\n' "$(_ac_term "$vol")" >&2
      continue
    fi
    added="$now"; synced="$now"
    if [[ -n "$record" ]]; then
      added="$(repo_record_field "$record" 4)"
      synced="$(repo_record_field "$record" 5)"
    fi
    repo_registry_upsert "$name" "$type" "$source" "$added" "$synced" "volume"
    printf 'indexed %s (%s) -> %s\n' "$name" "$type" "$(_ac_term "$source")"
    count=$((count + 1))
  done < <(repo_base_volumes)
  printf 'OK: reindex complete (%d volume-backed repo(s)). Bind-backend entries left as-is.\n' "$count"
}

# ── Entry point ──────────────────────────────────────────────────────────────────

# SOURCING GUARD, so project.sh can reuse ensure_seed_image, git_helper_run and
# inspect_git without running a command. BY BEHAVIOUR, NOT BY STRING: `return`
# outside a function succeeds only in a sourced file; a compare of $0 with
# BASH_SOURCE[0] is wrong when the caller sources the file by the path it was
# invoked as (the accident that let build.sh recurse, #218).
(return 0 2>/dev/null) && return 0

command="${1:-usage}"
shift || true

case "$command" in
  add)              cmd_add  "${1:-}" "${2:-}" ;;
  sync)             cmd_sync "$@" ;;
  reset)            cmd_reset "$@" ;;
  list)             cmd_list "$@" ;;
  rm|remove)        cmd_rm   "${1:-}" "${2:-}" ;;
  gc)               cmd_gc "$@" ;;
  reindex)          cmd_reindex ;;
  -h|--help|help|usage) usage ;;
  *)                usage >&2; exit 1 ;;
esac
