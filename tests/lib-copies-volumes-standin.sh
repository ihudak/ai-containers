# lib-copies-volumes-standin.sh — a stand-in for copies-volumes.sh, for the tests of a launch: the functions that
# a launch calls for a copy that lies in a Docker volume, with the answers that the design gives them
# (docs/superpowers/specs/2026-12-30-copies-of-repo-volumes-design.md, "Where the parts meet"). It copies
# nothing: a volume of the fake docker (lib-fake-docker-volume.sh) is the copy.
#
# A test puts it behind the launcher's own copies-lib.sh, so these take the place of the real ones there:
#   { printf 'FAKE=%q\n' "$FAKE"; cat "$REPO_DIR/tests/lib-copies-volumes-standin.sh"; } >> "$LAUNCHER/copies-lib.sh"
#
# $FAKE/ensured   a line for each call of copies_ensure_repo: its arguments
# $FAKE/ensure    runs in that call, first; it can return, and set what the call sets
# $FAKE/settings  runs in copies_settings, last, and can change COPIES_SETTINGS
# shellcheck shell=bash disable=SC2034,SC2154
_standin_dir() { printf '%s/invols/%s/%s' "$FAKE" "${COPIES_PROJECT##*/}" "$1"; }

copies_ensure_repo() {
  local dir name="$2" own
  dir="$(_standin_dir "$1")" own="$COPIES_PROJECT/.sets/$1/container/$2"
  COPIES_VOLUME="" COPIES_NAME="" COPIES_ADDED=""
  printf '%s\n' "$*" >> "$FAKE/ensured"
  if [[ -e "$FAKE/ensure" ]]; then eval "$(cat "$FAKE/ensure")"; fi       # a return in there is this function's
  if [[ ! -e "$dir/$name" ]]; then
    mkdir -p "$dir" "$own/hooks"
    COPIES_VOLUME="$(docker volume create --label "ai-containers.repo=$2" --label ai-containers.copy=1 "ai-containers-copy-$2-$(printf '%012x' "$RANDOM$RANDOM")")" || return 1
    [[ -e "$own/config" ]] || printf '[core]\n\trepositoryformatversion = 0\n' > "$own/config"
    printf './\n' > "$own/commondir"; : > "$own/config.worktree"
    printf '%s\n' "$COPIES_VOLUME" > "$dir/$name"
    COPIES_ADDED=1
  else COPIES_VOLUME="$(cat "$dir/$name")"; fi
  COPIES_NAME="$name"
  _standin_seen="$1 $name"
}
copies_volume() {
  local at; at="$(_standin_dir "$1")/$2"
  COPIES_VOLUME=""
  [[ -e "$at" ]] || return 3
  COPIES_VOLUME="$(cat "$at")"
  docker volume inspect "$COPIES_VOLUME" >/dev/null 2>&1 || return 4
}
copies_settings() {
  local own="$COPIES_PROJECT/.sets/$1/container/$2" f at
  COPIES_SETTINGS=()
  [[ "${_standin_seen:-}" == "$1 $2" ]] || return 1       # after copies_ensure_repo, in the same process
  # Four for the repository, and four for each submodule.
  while IFS= read -r at; do
    at="${at%config}"
    for f in config hooks commondir config.worktree; do COPIES_SETTINGS+=("$at$f" "${at#"$own"/}$f"); done
  done < <(printf '%s\n' "$own/config"; [[ ! -d "$own/modules" ]] || find "$own/modules" -name config -type f)
  if [[ -e "$FAKE/settings" ]]; then eval "$(cat "$FAKE/settings")"; fi
}
copies_volumes_of() { COPIES_VOLUMES=(); }

# A set that has only those is not empty.
eval "_standin_$(declare -f _copies_blank)"
_copies_blank() { [[ ! -d "$(_standin_dir "$1")" ]] && _standin__copies_blank "$1"; }
# The set's list of copies has those in volumes as well.
eval "_standin_$(declare -f copies_repos)"
copies_repos() {
  local f
  _standin_copies_repos "$1"
  for f in "$(_standin_dir "$1")"/*; do [[ ! -e "$f" ]] || COPIES_REPOS+=("${f##*/}" "@${f##*/}"); done
}
