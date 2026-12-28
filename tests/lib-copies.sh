#!/usr/bin/env bash
# lib-copies.sh — a copy of copy-make.sh's as its container has it, for tests without a container.
#
# A copy's own settings keep git on the host from fetching, pulling or running anything. In the
# container the original's settings and hooks lie over them, which copy-make.sh writes to the
# folder of --for-container. A test that fetches in a copy has to do as the container does.
# Sourced; each function returns 1 where a step fails. The caller sees to it that the paths are
# its own.

# copy_as_container <copy> <folder of --for-container> <address of origin>: puts them in the place
# of the copy's own, for a script that runs in the container.
copy_as_container() {
  cp "$2/config" "$1/.git/config" && rm -rf "${1:?}/.git/hooks" && cp -Rp "$2/hooks" "$1/.git/hooks" \
    && git config --file "$1/.git/config" remote.origin.url "$3"
}
# copy_git <copy> <folder of --for-container> <address of origin> <new folder> <git arguments>: one git
# of the container's in a copy whose own settings stay as they are, as under a mount. It gets a folder
# with links to all the rest of the .git, writes through them, and the folder goes again.
copy_git() {
  local f rc=0
  mkdir "$4" || return 1
  for f in "$1/.git"/*; do case "${f##*/}" in HEAD|config|FETCH_HEAD) ;; *) ln -s "$f" "$4/" || return 1 ;; esac; done
  cp "$1/.git/HEAD" "$4/HEAD" && cp "$2/config" "$4/config" && ln -s "$1/.git/FETCH_HEAD" "$4/FETCH_HEAD" \
    && git config --file "$4/config" remote.origin.url "$3" || return 1
  git -C "$1" --git-dir="$4" --work-tree="$1" "${@:5}" || rc=1
  rm -rf "${4:?}"
  return "$rc"
}
