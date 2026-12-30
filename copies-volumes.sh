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
#                              volume of that name, or none, and says nothing of this one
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
