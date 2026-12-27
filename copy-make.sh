#!/usr/bin/env bash
# copy-make.sh — one separate copy of one git repository.
#
# With SANDBOX_COPIES each container works in a copy of its own of the user's
# repositories. The launcher makes one with this, on the host, from the user's own
# folder, the original. Two things hold whatever the original looks like:
#   - nothing in the original changes, not even for a moment;
#   - nothing in the copy leads to it: no hard link, no borrowed objects, no link
#     into it. A container can write to all it is given.
# And copy-judge.sh finds nothing unfinished in a fresh copy, or the next launch
# would pass over a set that nobody has used yet.
#
# ── WHAT A COPY IS ───────────────────────────────────────────────────────────
# A repository on the default branch at the remote's tip, with all of the remote's
# branches and tags as the original knows them, the original's settings, hooks and
# info/, its LFS objects and submodules, and the files that git ignores. The
# original's own branches, stashes, worktrees, edits and untracked files stay
# where they are. (Objects are copied as files, so what only those had can lie in
# the copy's object folder as well, under no name, until git tidies up there.)
#
# ── WHY NOT `git clone`, NOR `git fetch` ─────────────────────────────────────
# A clone hard-links or borrows the objects or writes them all anew, takes the
# original's own branches for the remote's, and leaves settings, hooks and ignored
# files behind. Copied by cp, the objects take no time and no room where the disk
# can share blocks (APFS, btrfs, XFS). A fetch asks for each ref whether all of its
# history is there: 12 s for the 2,100 refs of a repository whose objects cp had
# copied in 0.04 s. So the refs are written here.
#
# ── WHAT RUNS ON THE HOST ────────────────────────────────────────────────────
# git only reads in the original: it takes no lock, runs no hook and no monitor,
# and no protocol is allowed, so that it fetches nothing for a partial clone either.
#
# In the copy git runs filters, git-lfs and git-crypt among them: without them the
# files are not what they should be. A launch does that without being asked, so it
# runs only what no container can have set up:
#   - filters from the user's own configuration, global and system;
#   - those that stand in the original's .git/config itself, which every container
#     has read-only.
# Not those from a file that .git/config includes, from config.worktree, from a
# submodule's configuration, or from a .git/config that is a link. A file that asks
# for one of these is as git stores it, and a NOTE says so. A command that names a
# program in the working tree runs that one, as in any checkout. Filters can ask git
# for every setting of the first two kinds, but for those that run or lead to
# something else: hooks, monitor, includes, core.worktree. git-lfs has no server.
#
# All this is at work in a process group of its own, which ends when this script
# does, however that ends, and with it a filter that hangs. The terminal answers
# nobody there. The original's settings and hooks are put in place after the last git.
#
# ── WHAT A CONTAINER CAN HAVE PLANTED ────────────────────────────────────────
# An agent can write most of the original's .git (not its settings and hooks, which
# are mounted read-only), and a link it leaves there names a place on the host that
# its container cannot see, but this script could. The copy shows a container nothing
# that the original does not. So what a link or a pointer in the repository names
# counts only where it lies in the original or in its git directory (for a linked
# worktree also the main repository's); anything else is left out, with a WARNING.
# It can turn a link at any moment, too. So nothing is looked at first and followed
# afterwards: fetch() enters the folder, asks where it is by going up from there,
# which nobody can turn, and copies without following; settle() then looks at the
# links that arrived, where nobody else can write. git reads what arrived, in a
# stand-in for the git directory with settings written here, as in copy-judge.sh.
# Three things are read in place: the original's settings, with what they include, for
# the user's own; a file outside that core.excludesFile names in .git/config itself; and
# objects that lie elsewhere (objects/info/alternates, or a link), of which git hands
# over what the copied branches and tags name, and no others.
# What is left: cp goes through the folders below the one it is given by their paths.
#
# ── WHAT IS LEFT OUT, OR DIFFERENT ───────────────────────────────────────────
#   - In ignored folders: every repository and linked worktree, pipes, sockets and
#     devices, which would hold a set back for good, and what may not be read.
#   - An ignored file that the default branch does not ignore, or has itself.
#   - A submodule whose commit the original does not have, and an LFS object
#     likewise (its file is a pointer then); the remote has both.
#   - The original's notes, its refs/replace/*, which make `git log` say something
#     else there, and the branches of other remotes than origin.
#   - core.excludesFile: its lines go to info/exclude, where copy-judge.sh sees them.
#     It counts where filters do: in .git/config itself.
#   - lfs.storage: LFS objects come from .git/lfs alone, and the copy's lie there.
#   - The refs are files, also where the original has them in a reftable, which the
#     git of older images cannot read.
#   - Whatever else is in .git: rerere's record, git-annex's and git-svn's folders.
#   - Any other setting that names a file by an absolute path keeps naming it, also
#     one in the original (core.hooksPath, say). In the container nothing is there.
#   - A tracked file is as git has it, a link by an absolute path among them.
#   - No file is locked (macOS's uchg and uappnd), or nobody could remove the copy.
set -uo pipefail
unset CDPATH                       # a relative cd follows it, and prints the folder

# shellcheck source=sandbox-common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/sandbox-common.sh"
shopt -s nullglob dotglob
exec </dev/null                    # nothing here may wait for the caller's input

usage() {
  cat <<'USAGE'
Usage: copy-make.sh <original> <dest> [--no-ignored]

Makes <dest>, a separate copy of the git repository <original>, without the
network. <dest> must not be there yet; the folder it goes into must.

  --no-ignored   leaves out the files that git ignores

Exit status: 0  the copy stands
             1  it could not be made: ERROR: on stderr, and <dest> is gone again
             3  nothing to copy; one word on stdout says why:
                  not-git    <original> is no git repository
                  not-top    it is a folder inside one, or a bare one
                  no-origin  it has no remote named origin
What a copy had to do without, a NOTE: or WARNING: on stderr says.
USAGE
}

# ── Messages, and the end ────────────────────────────────────────────────────

TMP="" ERR="" DEST="" MADE="" WORKER="" OWNER="$BASHPID"
say() { printf '%s: %s\n' "$1" "$2" >&2; }                # ERROR|WARNING|NOTE <text>
die() { say ERROR "$1"; exit 1; }
# reason: what the last command left in $ERR: what git gave up at, else the first
# line.
reason() {
  local line first=""
  while IFS= read -r line; do
    [[ "$line" != 'fatal: '* ]] || { first="$line"; break; }
    first="${first:-$line}"
  done < "$ERR"
  _ac_term "${first:-it failed, and did not say why}"
}
and_more() {  # <the first of them> <how many>
  _ac_term "$1"
  (( $2 < 2 )) || printf ' and %s more' "$(( $2 - 1 ))"
}
# unlock <folder>: takes macOS's locks off, which cp takes along. Not through links.
unlock() { ! command -v chflags >/dev/null 2>&1 || chflags -R nouchg,nouappnd "$1" 2>/dev/null; }
remove() {  # <folder>, which may hold locked files, or folders that nobody may write to
  rm -rf -- "${1:?}" 2>/dev/null && return 0
  [[ ! -L "$1" ]] || return 1                              # GNU's chmod would follow it
  unlock "${1:?}"
  chmod -R u+rwX "${1:?}" 2>/dev/null
  rm -rf -- "${1:?}"
}
# end_worker: asks all that is at work to end, and a moment later ends it. bash itself
# has something to say of a job that was killed, which is nobody's business.
end_worker() {
  local i
  kill -TERM -- "-$WORKER" || return 0                     # nobody is left
  sleep 0.2
  kill -KILL -- "-$WORKER"
  wait "$WORKER"
  for (( i = 0; i < 20; i++ )); do kill -0 -- "-$WORKER" || break; sleep 0.1; done
} 2>/dev/null
leave() {
  local rc=$?
  [[ "$BASHPID" == "$OWNER" ]] || return
  trap '' INT TERM HUP
  set +m
  [[ "$rc" == 0 || -z "$WORKER" ]] || end_worker
  if [[ -n "$MADE" && "$rc" != 0 ]] && ! remove "$DEST"; then
    say ERROR "half a copy is left, which could not be removed: $(_ac_term "$DEST")"
  fi
  [[ -z "$TMP" ]] || remove "$TMP"
}
stoppable() { trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM; }
trap leave EXIT
stoppable

# ── Paths ────────────────────────────────────────────────────────────────────

# physical <folder> <variable>: its path without links; 1 where it cannot be
# entered. The dot keeps a newline at the end of a name.
physical() {
  local -n _ph_out="$2"
  _ph_out="$(cd -P -- "$1" 2>/dev/null && pwd -P && printf .)" || return 1
  _ph_out="${_ph_out%$'\n'.}"
}
# ups <path in the copy> <variable>: the way from that folder up to the copy's top.
ups() {
  local -n _up_out="$2"
  local _up_rest="$1/"
  _up_out=""
  while [[ -n "${_up_rest%/}" ]]; do _up_out+=../; _up_rest="${_up_rest#*/}"; done
}
# way_from <folder> <path> <variable>: the way from the folder to the path, where the
# path leads through it; 1 where it does not. The file system compares, not the text:
# on macOS /Users/x, /users/X and /System/Volumes/Data/Users/x are one folder.
way_from() {
  local -n _wf_out="$3"
  local _wf_way="$2" _wf_rest=""
  while [[ -n "$_wf_way" ]]; do
    if [[ "$_wf_way" -ef "$1" ]]; then _wf_out="$_wf_rest"; return 0; fi
    _wf_rest="/${_wf_way##*/}$_wf_rest"; _wf_way="${_wf_way%/*}"
  done
  return 1
}
# relink <path in the copy>: a link that leads into the original by an absolute path
# leads to the same place in the copy from now on. On the host it would lead whoever
# edits the copy into the original. Where the way itself does not go through the
# original, or goes back up, the folder it comes to counts, the last that is there.
relink() {
  local to way real="" missing="" rest="" up="" closed=""
  to="$(readlink "$DEST/$1" && printf .)" || return 0
  to="${to%$'\n'.}"
  [[ "$to" == /* ]] || return 0
  if [[ "$to/" == */../* ]] || ! way_from "$ORIGINAL" "$to" rest; then
    way="$to"
    until physical "${way:-/}" real; do missing="/${way##*/}$missing"; way="${way%/*}"; done
    way_from "$ORIGINAL" "$real" rest || return 0
    rest+="$missing"
  fi
  [[ "$1" != */* ]] || ups "${1%/*}" up
  to="$up${rest#/}"
  way="$DEST/$1"; way="${way%/*}"
  [[ -w "$way" ]] || { closed=1; chmod u+w "$way" 2>"$ERR"; }
  { rm -f -- "${DEST:?}/${1:?}" && ln -s -- "${to:-.}" "$DEST/$1"; } 2>"$ERR" || die "a link into the original cannot be changed: $(reason)"
  [[ -z "$closed" ]] || chmod u-w "$way"
}

# ── cp ───────────────────────────────────────────────────────────────────────

# copier <file>: sets CP to the cp that lets a copy share its blocks with the file
# where the disk can: with GNU's flag, with macOS's, or with none.
CP=(cp)
copier() {
  local flag
  for flag in --reflink=auto -c; do
    cp "$flag" "$1" "$DEST/probe" 2>/dev/null && { CP=(cp "$flag"); break; }
  done
  rm -f "${DEST:?}/probe"
}
# cpy <arguments of cp>: keeps modes and times. What it says is read here, so in C. One
# that was ended gets a word of its own.
cpy() {
  local rc=0
  { LC_ALL=C "${CP[@]}" -p "$@" 2>"$ERR"; } 2>/dev/null || rc=$?       # bash tells of one that was ended
  (( rc <= 128 )) || printf 'cp: it was ended by a signal\n' >> "$ERR"
  return "$rc"
}
# complaints: reads what a cp that failed left in $ERR. A file that went meanwhile is
# none any more; the first that may not be read goes into unread, and anything else
# into fatal, with status 1. A message begins with `cp: ` and can have several lines,
# as a name can. No message at all is no good news either.
complaints() {
  local line text=""
  fatal="it failed, and did not say why"
  while IFS= read -r line; do
    if [[ "$line" == 'cp: '* && -n "$text" ]]; then complaint "$text" || return 1; text=""; fi
    text+="${text:+$'\n'}$line"
  done < "$ERR"
  [[ -n "$text" ]] && complaint "$text"
}
complaint() {  # <message>
  fatal=""
  case "$1" in
    *'No such file or directory'|*' (not copied).') ;;
    *'Permission denied'|*'Operation not permitted'|*'replaced while being copied') unread="${unread:-$1}" ;;
    *) fatal="$1"; return 1 ;;
  esac
}

# ── What is read in the original ─────────────────────────────────────────────

# here_in <folder>…: whether the working directory is one of them or lies in one. By
# going up, since $PWD and pwd -P go by the path, and that may lead elsewhere by now.
here_in() {
  local up=. place
  while :; do
    for place in "$@"; do [[ ! "$up" -ef "$place" ]] || return 0; done
    [[ ! "$up" -ef "$up/.." ]] || return 1
    up+=/..
  done
}
# fetch <path> <place>: copies what is there without following a link, to a place where
# nothing is yet. Status 1: it failed; 2: it is not there; 3: it lies outside BASES, the
# folders that count.
BASES=()
fetch() {
  local folder="${1%/*}" name="${1##*/}"
  if [[ -z "$name" || "$name" == . || "$name" == .. ]]; then folder="$1" name=.; fi
  (
    cd -P -- "${folder:-/}" 2>/dev/null || exit 2
    here_in "${BASES[@]}" || exit 3
    [[ -e "./$name" || -L "./$name" ]] || exit 2
    cpy -PR "./$name" "$2" || exit 1
  )
}
# settled <path> <place>, and settle, with how deep it is already: sees to the links among what fetch() brought from
# <path> to <place>: what one leads to is fetched in its place, or it goes, and is
# added to OUT. TOP is set where only <place> itself counts, not what is in it.
# A link to a folder that it lies in, or that is being fetched already, would go round
# for ever; and there is an end to how many are followed.
# CHAIN has the folders that are being fetched, and those with the links that led there;
# a link is none, though it compares as the one that it leads to.
OUT=() TOP="" CHAIN=() FOLLOWED=0
settled() { CHAIN=() FOLLOWED=0; [[ -L "$1" ]] || CHAIN=("$1"); settle "$1" "$2" 0; }
settle() {
  local link to from said rc deep="$3"
  local -a links=() before=("${CHAIN[@]}")
  mapfile -t -d '' links < <(find "$2" ${TOP:+-maxdepth 0} -type l -print0)
  for link in "${links[@]}"; do
    to="$(readlink "$link" && printf .)"; to="${to%$'\n'.}"
    from="$1${link#"$2"}" said="$to" rc=2
    [[ "$to" == /* ]] || to="${from%/*}/$to"
    while [[ "$to" == */ && "$to" != / ]]; do to="${to%/}"; done
    # Were the link still there, cp would write to where it leads.
    rm -f -- "${link:?}" 2>"$ERR" || return 1
    if (( deep < 10 && ++FOLLOWED <= 1000 )) && ! goes_round "$to" "${from%/*}"; then fetch "$to" "$link"; rc=$?; fi
    case "$rc" in
      0) CHAIN+=("${from%/*}"); [[ -L "$to" ]] || CHAIN+=("$to")
         settle "$to" "$link" "$(( deep + 1 ))" || return 1
         CHAIN=("${before[@]}") ;;
      1) return 1 ;;
      *) OUT+=("$from, a link to $said") ;;
    esac
  done
}
goes_round() {  # <what a link leads to> <the folder it lies in>
  local folder rest
  ! way_from "$1" "$2" rest || return 0
  for folder in "${CHAIN[@]}"; do [[ ! "$1" -ef "$folder" ]] || return 0; done
  return 1
}
# take <path> <place>: both, and says what does not count. Status 1 where it failed.
# Nothing is no failure: not everything is there in every repository.
take() {
  local unread="" fatal="" odd
  OUT=()
  fetch "$1" "$2"
  case "$?" in
    1) complaints && [[ -z "$unread" ]] || return 1 ;;
    3) OUT+=("$1") ;;
  esac
  if [[ -e "$2" || -L "$2" ]]; then settled "$1" "$2" || return 1; fi
  left_out
  [[ -e "$2" ]] || return 0
  # git would wait at a pipe.
  while IFS= read -r -d '' odd; do
    rm -f -- "${odd:?}"; say WARNING "not in the copy, since it is no file: $(_ac_term "$1${odd#"$2"}")"
  done < <(find "$2" ! -type f ! -type d ! -type l -print0)
}
# left_out: a WARNING for each of OUT, as far as anybody would read them.
left_out() {
  local i
  for (( i = 0; i < ${#OUT[@]} && i < 20; i++ )); do say WARNING "not in the copy, since it leads out of the original, nowhere, or round in a circle: $(_ac_term "${OUT[i]}")"; done
  (( ${#OUT[@]} <= 20 )) || say WARNING "and $(( ${#OUT[@]} - 20 )) more like it"
}
# pointed <file> <folder> <variable>: the path a file of git's names, relative to the
# folder unless absolute. git writes one line.
pointed() {
  local -n _po_out="$3"
  _po_out="$(head -c 4200 "$1" 2>/dev/null && printf .)" || return 1
  _po_out="${_po_out%.}"; _po_out="${_po_out%%$'\n'*}"; _po_out="${_po_out#gitdir: }"
  [[ -n "$_po_out" ]] || return 1
  [[ "$_po_out" == /* ]] || _po_out="$2/$_po_out"
}

# ── git ──────────────────────────────────────────────────────────────────────

# there <folder> <arguments>: git in the original, which only reads. What is left for it
# is where things are, and the settings.
there() { LC_ALL=C git -C "$1" -c core.hooksPath=/dev/null -c core.fsmonitor=false "${@:2}"; }
# into <git directory> <checkout> <arguments>: git in the copy, or on a stand-in. It
# knows the settings that were written here, and no others. Its messages are read here,
# so they are in C; the rest of the locale is the user's, since the filters run in it.
into() {
  (
    unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/user" GIT_DEFAULT_REF_FORMAT=files
    export LC_CTYPE="${LC_ALL:-${LC_CTYPE:-${LANG:-C}}}" LC_MESSAGES=C
    unset LC_ALL LANGUAGE
    exec git -C "$2" --git-dir="$1" --work-tree="$2" -c core.hooksPath=/dev/null -c core.fsmonitor=false "${@:3}"
  )
}
# records <array> <command>…: its output, split at NUL, goes into the array; 1 where
# it failed.
records() {
  local -n _re_out="$1"
  mapfile -t -d '' _re_out < <("${@:2}" 2>"$ERR"; printf 'status %s\0' "$?")
  [[ "${_re_out[-1]}" == 'status 0' ]] || return 1
  unset '_re_out[-1]'
}

# ── Settings ─────────────────────────────────────────────────────────────────

# setting <key> [<value>]: prints it as git writes it into a configuration file, with
# a header where it is not in SECTION, that of the setting before.
SECTION=""
setting() {
  local section="${1%%.*}" sub value="${2-}"
  if [[ "$1" == *.*.* ]]; then
    sub="${1#*.}"; sub="${sub%.*}"; sub="${sub//\\/\\\\}"
    section+=" \"${sub//\"/\\\"}\""
  fi
  [[ "$section" == "$SECTION" ]] || printf '[%s]\n' "$section"
  SECTION="$section"
  (( $# > 1 )) || { printf '\t%s\n' "${1##*.}"; return; }
  value="${value//\\/\\\\}"; value="${value//\"/\\\"}"; value="${value//$'\n'/\\n}"; value="${value//$'\t'/\\t}"
  [[ "$value" != [[:space:]]* && "$value" != *[[:space:]] && "$value" != *[\;\#$'\r']* ]] || value="\"$value\""
  printf '\t%s = %s\n' "${1##*.}" "$value"
}
entry() {  # <key, and after a newline its value, where it has one>: as git lists it
  if [[ "$1" == *$'\n'* ]]; then setting "${1%%$'\n'*}" "${1#*$'\n'}"; else setting "$1"; fi
}
# withheld <key>: whether git in the copy does not get to know of it while the copy is
# made: what runs a program that is no filter, leads elsewhere, or says how a git
# directory is built, which git asks the file system itself.
withheld() {
  case "$1" in
    hook.*|core.hookspath|core.fsmonitor|include.*|includeif.*|core.worktree|url.*|remote.*.promisor|remote.*.partialclonefilter) ;;
    lfs.storage|lfs.customtransfer.*|lfs.standalonetransferagent|lfs.*.standalonetransferagent) ;;
    extensions.*|core.repositoryformatversion|core.bare|core.filemode|core.symlinks|core.ignorecase|core.precomposeunicode) ;;
    *) return 1 ;;
  esac
}
# The settings of a repository are in two lists, of a scope and an entry each: OWN has
# those that stand in its own files, local or worktree, and those of the command line.
# ALL has for the original what its files include as well, and all of the user's.
#
# user_settings: prints the user's own, for a file that is git's global configuration
# in the copy. Taken from the original's list, since an includeIf can ask for its place.
user_settings() {
  local i
  SECTION=""
  for (( i = 0; i + 1 < ${#ALL[@]}; i += 2 )); do
    [[ "${ALL[i]}" != local && "${ALL[i]}" != worktree && "${ALL[i]}" != command ]] || continue
    withheld "${ALL[i + 1]%%$'\n'*}" || entry "${ALL[i + 1]}"
  done
}
# making: prints the copy's configuration while it is made. TRUSTED says whether the
# repository's own settings count. Else only one does that runs nothing and names no
# file: which files a sparse checkout has.
making() {
  local i key
  SECTION=""
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    key="${OWN[i + 1]%%$'\n'*}"
    case "${OWN[i]}:$key" in
      local:core.sparsecheckout*|worktree:core.sparsecheckout*) ;;
      local:core.excludesfile) continue ;;                 # see excludes()
      local:*) [[ -n "$TRUSTED" ]] && ! withheld "$key" || continue ;;
      command:*) ! withheld "$key" || continue ;;
      *) continue ;;
    esac
    entry "${OWN[i + 1]}"
  done
  # git-lfs asks a server that is not there, and leaves a pointer then.
  setting lfs.url file:///nonexistent/ai-containers; setting lfs.skipdownloaderrors true
  setting submodule.recurse false; setting core.splitindex false
}
# kept <branch, or nothing>: prints the copy's configuration for good: the repository's
# own, with its includes as they are written. Of the settings of branches only that
# branch's, which follows origin. Extensions say how a git directory is built, and the
# copy's is built anew, but for the objects. Sets USED, the submodules in use, and
# PARTIAL.
kept() {
  local i key
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    [[ "${OWN[i]}" == local || "${OWN[i]}" == worktree ]] || continue
    key="${OWN[i + 1]%%$'\n'*}"
    case "$key" in
      core.bare|core.worktree|core.filemode|core.symlinks|core.ignorecase|core.precomposeunicode) continue ;;
      core.excludesfile|lfs.storage) continue ;;
      extensions.objectformat|extensions.partialclone) ;;
      extensions.*) continue ;;
      branch.*.*) [[ -n "$1" && "${key%.*}" == "branch.$1" && "$key" != *.remote && "$key" != *.merge ]] || continue ;;
      remote.*.promisor) PARTIAL=1 ;;
      submodule.*.url) key="${key#submodule.}"; USED["/${key%.url}"]=1 ;;
    esac
    entry "${OWN[i + 1]}"
  done
  [[ -z "$1" ]] || { setting "branch.$1.remote" origin; setting "branch.$1.merge" "refs/heads/$1"; }
}

# ── The objects ──────────────────────────────────────────────────────────────

# objects, for repository(): with $TMP/tips, the commits and tags whose history is wanted.
# Another git may pack the original's objects meanwhile: it takes a single file away
# once a pack has it, and a pack once another has all of it. So the packs have to be
# the same before and after, or it is done again; so it is where a file was gone when
# cp came to it.
# Where some lie elsewhere, in another repository or behind a link that leads out, what
# else is there is nobody's business: git hands over those that are wanted.
objects() {
  local try before
  local -a packs lent=()
  for try in 1 2 3 4 5; do
    packs=("$common"/objects/pack/*.idx); before="${packs[*]}"; OUT=()
    remove "$to/objects"
    fetch "$common/objects" "$to/objects"
    case "$?" in
      0) if settled "$common/objects" "$to/objects"; then
           packs=("$common"/objects/pack/*.idx)
           [[ "${packs[*]}" != "$before" ]] || break
           printf 'git keeps packing the original; try again later\n' > "$ERR"
         else grep -q 'No such file or directory' "$ERR" || return 1; fi ;;
      1) grep -q 'No such file or directory' "$ERR" || return 1 ;;
      2) printf 'it has none\n' > "$ERR"; return 1 ;;
      *) OUT+=("$common/objects"); break ;;
    esac
    (( try < 5 )) || return 1
  done
  if [[ -s "$to/objects/info/alternates" ]]; then
    mapfile -t lent < <(grep -v '^#' "$to/objects/info/alternates")
    say NOTE "the original takes objects from another repository; what its branches and tags need of them is in the copy: $(and_more "${lent[0]:-}" "${#lent[@]}")"
  fi
  left_out
  if (( ${#OUT[@]} > 0 || ${#lent[@]} > 0 )); then
    remove "$to/objects"; mkdir "$to/objects" 2>"$ERR" || return 1
    { GIT_OBJECT_DIRECTORY="$common/objects" into "$to" "$to" pack-objects -q --revs --stdout --delta-base-offset < "$TMP/tips" \
        | into "$to" "$to" index-pack --stdin; } >/dev/null 2>"$ERR"
    return
  fi
  # Without what another git was still writing, or had locked, and without pipes.
  find "${to:?}/objects" \( -name 'tmp_*' -o -name '.tmp-*' -o -name 'incoming-*' -o -name '*.lock' -o ! -type f ! -type d \) -prune -exec rm -rf {} + 2>"$ERR" \
    && rm -f "${to:?}"/objects/info/{alternates,http-alternates}
}

# ── Files git ignores ────────────────────────────────────────────────────────

# What is to be copied: ITEMS, of which whole folders are one each, and FOLDERS, those
# that are made here, since something in them stays out or they are shared out. Keys
# of HOLE and ABOVE begin with a /, since @ and * alone mean another thing to bash.
declare -A HOLE=() ABOVE=()
ITEMS=() FOLDERS=() REPOS=0 FIRST_REPO=""
# bring <path>: puts it into ITEMS, or where a hole is below it, all that lies beside
# the hole. Counts the repositories that stay out in REPOS, and names the first.
bring() {
  local child
  if [[ -n "${HOLE["/$1"]:-}" ]]; then
    [[ "${HOLE["/$1"]}" == repository ]] || return 0
    REPOS=$(( REPOS + 1 )) FIRST_REPO="${FIRST_REPO:-$1}"
  elif [[ -n "${ABOVE["/$1"]:-}" ]]; then
    FOLDERS+=("$1")
    for child in "$1"/*; do bring "$child"; done
  else ITEMS+=("$1"); fi
}
# share_out <path>…: marks folders in ABOVE until there are 64 things to copy or a few
# levels are open, so that several cp can be at a big one.
share_out() {
  local level p
  local -a now=("$@") next=()
  for (( level = 0; level < 5 && ${#now[@]} < 64; level++ )); do
    next=()
    for p in "${now[@]}"; do
      [[ -d "$p" && ! -L "$p" && -r "$p" && -x "$p" && -z "${HOLE["/$p"]:-}" ]] || continue
      ABOVE["/$p"]=1; next+=("$p"/*)
    done
    (( ${#next[@]} > 0 )) || return 0
    now=("${next[@]}")
  done
}
# own_worktree <.git> <common directory>: whether this is the file of a linked worktree
# of the original itself, which is known to stay there.
own_worktree() {
  local line=""
  [[ -f "$1" && ! -L "$1" ]] || return 1
  IFS= read -r line < "$1"
  line="${line#gitdir: }"; [[ "$line" == /* ]] || line="${1%/*}/$line"
  [[ "${line%/*}" -ef "$2/worktrees" ]]
}
# copy_items <folder in the copy> <checkout>: copies ITEMS to their places there, eight
# cp at a time: one alone took 14 s for 9,000 small files on a Mac, eight took 3 s. Each
# gets up to 32 items of one folder, and is in that folder: see fetch(). Sets unread, the
# first that could not be read.
copy_items() {
  local i p w folder last="" fatal="" failed=""
  local -a from=() places=() list=() pids=()
  for i in "${!ITEMS[@]}"; do
    p="${ITEMS[i]}" folder=.; [[ "$p" != */* ]] || folder="${p%/*}"
    (( ${#from[@]} == 0 || i - from[-1] >= 32 )) || [[ "$folder" != "$last" ]] || continue
    from+=("$i") places+=("$folder") last="$folder"
  done
  from+=("${#ITEMS[@]}")
  list=(); for p in "${places[@]}" "${FOLDERS[@]}"; do list+=("$1/$p"); done
  for (( i = 0; i < ${#list[@]}; i += 200 )); do
    mkdir -p -- "${list[@]:i:200}" 2>"$ERR" || die "the ignored files cannot be copied: $(reason)"
  done
  rm -f "${TMP:?}"/{fatal,unread}.*
  for (( w = 0; w < 8 && w < ${#places[@]}; w++ )); do
    (
      ERR="$TMP/err.$w"
      for (( i = w; i < ${#places[@]}; i += 8 )); do
        cd -P -- "$2/${places[i]}" 2>/dev/null || continue           # it has gone
        if ! here_in "$ORIGINAL"; then unread="${unread:-${places[i]} leads out of the original}"; continue; fi
        list=(); for p in "${ITEMS[@]:from[i]:from[i + 1] - from[i]}"; do list+=("./${p##*/}"); done
        last="$unread"
        cpy -PR "${list[@]}" "$1/${places[i]}/" || complaints || { printf 'in %s: %s' "${places[i]}" "${fatal#cp: }" > "$TMP/fatal.$w"; exit 1; }
        [[ "$unread" == "$last" ]] || unread="in ${places[i]}: ${unread#cp: }"
      done
      [[ -z "$unread" ]] || printf '%s' "$unread" > "$TMP/unread.$w"
    ) &
    pids+=("$!")
  done
  for p in "${pids[@]}"; do wait "$p" || failed=1; done
  for p in "$TMP"/fatal.*; do fatal="${fatal:-$(< "$p")}"; done
  [[ -z "$failed" ]] || die "the ignored files cannot be copied: $(_ac_term "${fatal:-a cp was ended}")"
  for p in "$TMP"/unread.*; do unread="${unread:-$(< "$p")}"; done
}
# mode_of <path>…: their modes, a line each.
if stat -c %a / >/dev/null 2>&1; then mode_of() { stat -c %a -- "$@"; }; else mode_of() { stat -f %Lp -- "$@"; }; fi
# same_modes <folder in the copy>: gives those of FOLDERS the modes they have here.
same_modes() {
  local i p mode
  local -a some=() modes=()
  local -A with=()
  for (( i = 0; i < ${#FOLDERS[@]}; i += 200 )); do
    some=(); for p in "${FOLDERS[@]:i:200}"; do some+=("./$p"); done
    mapfile -t modes < <(mode_of "${some[@]}" 2>/dev/null)
    (( ${#modes[@]} == ${#some[@]} )) || continue          # one of them has gone meanwhile
    with=(); for p in "${!some[@]}"; do with[${modes[p]}]+=" $p"; done
    for mode in "${!with[@]}"; do
      modes=(); for p in ${with[$mode]}; do modes+=("$1/${some[p]}"); done
      chmod "$mode" "${modes[@]}" 2>/dev/null
    done
  done
}
# ignored <checkout> <folder in the copy>, for repository(): copies what git ignores in
# the checkout, whole folders at once. One search finds the holes: what is a git
# directory or holds one, by the signs copy-judge.sh goes by, and what is no file.
# In a subshell, for the cd. git gets a copy of the index in the stand-in, also since it
# gives the shared part of one that is split a new date each time it reads it.
ignored() (
  cd -P -- "$1" 2>/dev/null || die "$(_ac_term "$1") may not be entered"
  here_in "$ORIGINAL" || { OUT=("$1"); left_out; exit 0; }
  last="" unread="" list=() folders=() links=() tops=()
  for p in "$gd"/index "$gd"/sharedindex.*; do take "$p" "$stand/${p##*/}" || die "the index cannot be read: $(reason)"; done
  records list into "$stand" . ls-files -o -i --exclude-standard --directory -z || die "the ignored files cannot be listed: $(reason)"
  for p in "${list[@]}"; do
    # git can list a folder and then what is in it as well.
    [[ ( -z "$last" || "$p" != "$last"* ) && ( "$2" != "$DEST" || "$p/" != .ai-containers/* ) ]] || continue
    if [[ "$p" == */ ]]; then last="$p"; folders+=("./${p%/}"); elif [[ -L "$p" ]]; then links+=("$p"); fi
    tops+=("${p%/}")
  done
  for (( i = 0; i < ${#folders[@]}; i += 500 )); do
    while IFS= read -r -d '' found; do
      found="${found#./}"; p="${found%/*}" kind=repository
      if [[ "${found##*/}" == .[gG][iI][tT] ]]; then
        ! own_worktree "$found" "$common" || kind=worktree
      elif [[ "${found##*/}" == HEAD && -d "$p/objects" && -d "$p/refs" ]]; then :
      elif [[ -L "$found" ]]; then links+=("$found"); continue
      elif [[ -f "$found" || -d "$found" ]]; then continue       # another HEAD
      else p="$found" kind=other; fi
      HOLE["/$p"]="$kind"
      while [[ "$p" == */* ]]; do p="${p%/*}"; ABOVE["/$p"]=1; done
    done < <(find "${folders[@]:i:500}" \( -iname .git -prune -o -name HEAD -o -type p -o -type s -o -type b -o -type c \
               -o -type l -lname '/*' \) -print0 2>/dev/null)
  done
  share_out "${tops[@]}"
  for p in "${tops[@]}"; do bring "$p"; done
  copy_items "$2" "$1"
  unlock "$2"
  same_modes "$2"
  if [[ -n "$unread" ]]; then
    # A folder among them is there, empty, and copy-judge.sh has to get into it.
    find "$2" -type d ! -perm -500 -exec chmod u+rx {} + 2>/dev/null
    say WARNING "ignored files that could not be read are not in the copy; the first: $(_ac_term "$unread")"
  fi
  p="${2#"$DEST"}"; p="${p#/}"
  (( REPOS == 0 )) || say NOTE "not in the copy, since they are repositories of their own: $(and_more "${p:+$p/}$FIRST_REPO" "$REPOS")"
  for found in "${links[@]}"; do relink "${p:+$p/}$found"; done
)
# not_ignored <git directory in the copy> <folder>: takes away what came because the
# original ignores it, and the default branch does not: there it would be work.
not_ignored() {
  local i p
  local -a list=() some=()
  records list into "$1" "$2" ls-files -o --exclude-standard --directory --no-empty-directory -z || die "the ignored files cannot be compared with the copy's rules: $(reason)"
  # git clean cannot empty a folder that nobody may write to. No links: GNU's chmod
  # follows one that it is given by name.
  for p in "${list[@]}"; do [[ "$p" != */ || -L "$2/${p%/}" ]] || some+=("$2/${p%/}"); done
  for (( i = 0; i < ${#some[@]}; i += 200 )); do chmod -R u+rwX "${some[@]:i:200}" 2>/dev/null; done
  into "$1" "$2" clean -ffdq >/dev/null 2>"$ERR" || die "what the copy's branch does not ignore cannot be removed: $(reason)"
  (( ${#list[@]} == 0 )) || say NOTE "not in the copy, since its branch does not ignore them: $(and_more "${list[0]}" "${#list[@]}")"
}

# ── The files, and the filters ───────────────────────────────────────────────

# files, for repository(): writes the files of the commit that HEAD names.
# A filter that is not `required` and fails leaves its file as git stores it, and git
# says neither which file that is nor, of some filters, anything at all. So all are
# required at first, and where that fails, it is done again as they are set, and said.
files() {
  local key name failed="" words=""
  local -a list=()
  local -A runs=() filters=() strict=()
  records list into "$to" "$folder" config -z --get-regexp '^filter\..*\.(smudge|process)$' || list=()
  for name in "${list[@]}"; do key="${name%%$'\n'*}"; runs["/$key"]="${name#*$'\n'}"; done
  for key in "${!runs[@]}"; do
    name="${key#/filter.}"; [[ -z "${runs[$key]}" ]] || filters["/${name%.*}"]=1
  done
  for name in "${!filters[@]}"; do strict["$name"]=1; done
  if (( ${#strict[@]} > 0 )) && ! strictly; then
    # One whose process only cleans has nothing to do here, and git calls that a failure
    # of one that is required.
    strict=()
    for name in "${!filters[@]}"; do
      key="${runs["/filter.${name#/}.process"]:-}"
      if [[ -z "$key" ]] || smudges "$key"; then strict["$name"]=1; fi
    done
    (( ${#strict[@]} == ${#filters[@]} )) || { failed="" words=""; (( ${#strict[@]} == 0 )) || strictly; }
  fi
  if [[ -n "$failed" || "${#strict[@]}" == 0 ]]; then
    into "$to" "$folder" -c checkout.workers=0 read-tree --reset -u HEAD 2>"$ERR" || return 1
  fi
  [[ -z "$failed" ]] || say WARNING "a filter did not work, so files can be as git stores them. The first: $(_ac_term "${in_copy:+$in_copy/}$failed${words:+ ($words)}")"
  not_run
}
# strictly, for files(): the same with the filters of strict required. Where that fails,
# failed is the file and its filter, and words what the filter said.
strictly() {
  local name line
  cp "$to/config" "$TMP/config" || die "the settings cannot be written"
  SECTION=""
  for name in "${!strict[@]}"; do setting "filter.${name#/}.required" true; done >> "$to/config"
  if ! into "$to" "$folder" -c checkout.workers=0 read-tree --reset -u HEAD 2>"$ERR"; then
    while IFS= read -r line; do
      case "$line" in
        'fatal: '*': smudge filter '*' failed') failed="${line#fatal: }" ;;
        'error: '*'external filter '*) ;;
        *) words="${words:-${line#fatal: }}" ;;
      esac
    done < "$ERR"
    failed="${failed:-$(reason)}"
  fi
  cp "$TMP/config" "$to/config" || die "the settings cannot be written"
  [[ -z "$failed" ]]
}
# smudges <command>, for files(): whether a filter's process says that it can write files,
# asked as git asks it.
smudges() {
  local answer
  answer="$(printf '0016git-filter-client\n000eversion=2\n00000015capability=clean\n0016capability=smudge\n0015capability=delay\n0000' \
    | into "$to" "$folder" -c "alias.ai-containers-ask=!$1" ai-containers-ask 2>/dev/null | tr -d '\000')"
  [[ "$answer" == *capability=smudge* ]]
}
# not_run, for files(): a NOTE for each filter that is set up where a container can
# write, and that files ask for.
not_run() {
  local i key name count first they
  local -A left=()
  for (( i = 0; i + 1 < ${#ALL[@]}; i += 2 )); do
    [[ "${ALL[i]}" == local || "${ALL[i]}" == worktree ]] || continue
    key="${ALL[i + 1]%%$'\n'*}"
    case "$key" in filter.*.smudge|filter.*.process) ;; *) continue ;; esac
    [[ "${ALL[i + 1]}" == "$key"$'\n'?* && "${ALL[i + 1]#*$'\n'}" != "${runs["/$key"]:-}" ]] || continue
    name="${key#filter.}"; left["/${name%.*}"]=1
  done
  for name in "${!left[@]}"; do
    name="${name#/}"
    { read -r count; IFS= read -r first; } < <(into "$to" "$folder" ls-files -z | into "$to" "$folder" check-attr -z --stdin filter 2>/dev/null \
      | tr '\n\000' '\001\n' | WANTED="$name" awk 'NR % 3 == 1 { path = $0 } NR % 3 == 0 && $0 == ENVIRON["WANTED"] { if (!n++) first = path } END { print n + 0; print first }')
    they="As git stores them are"; [[ -z "${filters["/$name"]:-}" ]] || they="Another of that name did, for"
    (( count == 0 )) || say NOTE "the filter $(_ac_term "$name") did not run, since it is set up where a container can write (an included file, config.worktree, a submodule). $they: $(and_more "${in_copy:+$in_copy/}$first" "$count")"
  done
}

# ── One repository ───────────────────────────────────────────────────────────

# own_settings, for repository(): sets OWN and ALL, format, and TRUSTED where the
# repository's own settings count.
own_settings() {
  local i item linked=""
  local -a list=()
  take "$common/config" "$stand/own" || return 1
  [[ -n "$commit" || "${#OUT[@]}" == 0 ]] || die "$(_ac_term "$common/config") leads out of the original, and there is no copy without its settings"
  [[ -f "$stand/own" ]] || : > "$stand/own"
  records list there / config --file "$stand/own" --no-includes --list -z || return 1
  for item in "${list[@]}"; do
    OWN+=(local "$item")
    case "${item,,}" in
      extensions.worktreeconfig|extensions.worktreeconfig$'\n'true) linked=1 ;;
      extensions.objectformat$'\n'*) format="${item#*$'\n'}" ;;
    esac
  done
  [[ -z "$linked" ]] || take "$gd/config.worktree" "$stand/own.worktree" || return 1
  if [[ -f "$stand/own.worktree" ]]; then
    records list there / config --file "$stand/own.worktree" --no-includes --list -z || return 1
    for item in "${list[@]}"; do OWN+=(worktree "$item"); done
  fi
  if [[ -n "$commit" ]]; then
    ALL=("${OWN[@]}")
    for item in "${OWN[@]}"; do
      [[ "$item" == include.* || "$item" == includeif.* ]] || continue
      say WARNING "the submodule $(_ac_term "$in_copy") has settings that include a file, which does not count here: $(_ac_term "${item#*$'\n'}")"
    done
  else
    [[ -L "$common/config" ]] || TRUSTED=1
    records ALL there "$ORIGINAL" config --list -z --show-scope --includes || return 1
    for (( i = 0; i + 1 < ${#ALL[@]}; i += 2 )); do [[ "${ALL[i]}" != command ]] || COMMAND+=(command "${ALL[i + 1]}"); done
    user_settings > "$TMP/user" || return 1
  fi
  OWN+=("${COMMAND[@]}")
}
COMMAND=()
# leads_in <path>: whether the way to it goes through one of BASES, or ends there.
leads_in() {
  local place folder="" rest
  physical "${1%/*}/" folder || folder=""
  for place in "${BASES[@]}"; do
    ! way_from "$place" "$1" rest && { [[ -z "$folder" ]] || ! way_from "$place" "$folder" rest; } || return 0
  done
  return 1
}
# excludes, for repository(): brings the file that core.excludesFile names to
# $stand/excludes, and sets named to its name as it is written. It counts where it
# stands in the original's own .git/config. A file outside is then the user's word; one
# in the original, also at the end of a link of the user's, is what a container can write.
excludes() {
  local i file real other="" try
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do [[ "${OWN[i]}:${OWN[i + 1]}" != "local:core.excludesfile"$'\n'* ]] || named="${OWN[i + 1]#*$'\n'}"; done
  for (( i = 0; i + 1 < ${#ALL[@]}; i += 2 )); do
    case "${ALL[i]}:${ALL[i + 1]}" in local:core.excludesfile$'\n'*|worktree:core.excludesfile$'\n'*) other="${ALL[i + 1]#*$'\n'}" ;; esac
  done
  [[ -n "$TRUSTED" ]] || named=""
  [[ -z "$other" || "$other" == "$named" ]] \
    || say WARNING "core.excludesFile does not count${in_copy:+ in $(_ac_term "$in_copy")}, since it is set where a container can write (an included file, config.worktree, a submodule): $(_ac_term "$other")"
  [[ -n "$named" ]] || return 0
  file="$(there / config --file "$stand/own" --type=path --get core.excludesFile 2>"$ERR" && printf .)" || return 1
  file="${file%$'\n'.}"
  if [[ "$file" != /* ]]; then
    real="$ORIGINAL"
    while [[ "$file" == ../* ]]; do real="${real%/*}"; file="${file#../}"; done
    file="$real/$file"
  fi
  for (( try = 0; try < 10; try++ )); do
    if leads_in "$file"; then take "$file" "$stand/excludes"; return; fi
    [[ -L "$file" ]] || break
    real="$(readlink "$file" && printf .)"; real="${real%$'\n'.}"
    [[ "$real" == /* ]] || real="${file%/*}/$real"
    file="$real"
  done
  [[ -L "$file" || ! -f "$file" ]] || cat -- "$file" > "$stand/excludes" 2>"$ERR"
}
# standing, for repository(): prints the stand-in's settings: how its refs and names are to
# be read, and what is ignored.
standing() {
  local i
  SECTION=""
  setting core.repositoryformatversion 1; setting core.bare false
  for (( i = 0; i + 1 < ${#OWN[@]}; i += 2 )); do
    [[ "${OWN[i]}" == local ]] || continue
    case "${OWN[i + 1]%%$'\n'*}" in
      core.filemode|core.symlinks|core.ignorecase|core.precomposeunicode|extensions.objectformat|extensions.refstorage) entry "${OWN[i + 1]}" ;;
    esac
  done
  [[ ! -f "$stand/excludes" ]] || setting core.excludesfile "$stand/excludes"
}
# take_refs, for repository(): the single files before the packed ones, as git reads them:
# one that is packed meanwhile is in both, not in neither. A reftable is a list and the
# tables it names, which another git can put together to one; then it is done again.
take_refs() {
  local try table f
  for try in 1 2 3 4 5; do
    for f in refs packed-refs reftable; do remove "$stand/$f"; take "$common/$f" "$stand/$f" || return 1; done
    [[ -d "$stand/refs" ]] || { rm -f "${stand:?}/refs"; mkdir "$stand/refs"; } 2>"$ERR" || return 1
    [[ -f "$stand/reftable/tables.list" ]] || break
    while IFS= read -r table; do [[ -e "$stand/reftable/$table" ]] || continue 2; done < "$stand/reftable/tables.list"
    break
  done
  find "$stand/refs" -name '*.lock' -exec rm -f {} + 2>"$ERR"
}
# info, for repository(): its files; sparse-checkout is a linked worktree's own. The lines
# of the file that core.excludesFile names go before those of info/exclude: of two rules
# the later one counts, and for git that is info/exclude's.
info() {
  take "$common/info" "$stand/info" && mkdir -p "$stand/info" || return 1
  if [[ ! "$gd" -ef "$common" ]]; then
    rm -f "${stand:?}/info/sparse-checkout"
    take "$gd/info/sparse-checkout" "$stand/info/sparse-checkout" || return 1
  fi
  mkdir "$to/info" && cpy -PR "$stand/info/." "$to/info/" || return 1
  [[ -f "$stand/excludes" ]] || return 0
  { printf '# From %s, which core.excludesFile names in the original:\n' "$(_ac_term "$named")" && cat "$stand/excludes" \
      && printf '\n# From info/exclude:\n' && { [[ ! -f "$stand/info/exclude" ]] || cat "$stand/info/exclude"; }
  } > "$to/info/exclude.new" 2>"$ERR" && mv -f "$to/info/exclude.new" "$to/info/exclude" 2>"$ERR"
}

# default_branch, for repository(): sets default to the branch that origin/HEAD names,
# else to main or master, where origin has one of the two. In a submodule nothing
# depends on it, but copy-judge.sh wants there to be one.
default_branch() {
  local line name first="" all=""
  local -a names=() likely=()
  for line in "${refs[@]}"; do
    [[ "$line" == *' refs/remotes/origin/'* ]] || continue
    name="${line#* refs/remotes/origin/}"
    [[ "$name" != "$default" ]] || return 0
    [[ "$name" == HEAD ]] || names+=("$name")
    [[ "$name" != main && "$name" != master ]] || likely+=("$name")
  done
  if [[ -n "$commit" ]]; then default="${likely[0]:-${names[0]:-}}"; return; fi
  if (( ${#likely[@]} != 1 )); then
    # What set-head asks the remote for has to be here: a clone of one branch lacks it.
    for line in "${ALL[@]}"; do [[ "$line" != remote.origin.fetch$'\n'*'refs/heads/*:refs/remotes/origin/*' ]] || all=1; done
    if [[ -z "$all" ]]; then
      first="git remote set-branches origin '*' && git fetch origin && "
    elif (( ${#names[@]} == 0 )); then first="git fetch origin && "; fi
    die "origin/HEAD is not set, so the default branch is not known. Run in $(_ac_term "$ORIGINAL"): ${first}git remote set-head origin -a"
  fi
  default="${likely[0]}"
}

# repository <git directory> <its common directory> <checkout, or nothing> <git
# directory in the copy> <folder in the copy> [<commit>]: the last three as paths in the
# copy. Without a commit it is the original itself, on its default branch. With one it is
# a submodule, which stands on that commit and on no branch. Under refs/ai-containers/known/
# is what a remote has although none of its branches may: the original's tags (which of
# them it made itself cannot be told without the network, and those are safe there), and
# the commit a submodule starts from.
INDEXES=() STANDS=0
repository() {
  local gd="$1" common="$2" checkout="$3" to="$DEST/$4" folder="$DEST${5:+/$5}" in_copy="$5" commit="${6:-}"
  local stand="$TMP/git.$(( ++STANDS ))" format=sha1 default asked line up named="" PARTIAL="" TRUSTED=""
  local -a refs=() broken=() ALL=() OWN=()
  local -A USED=()
  { mkdir "$stand" "$stand/objects" && printf 'ref: refs/heads/none\n' > "$stand/HEAD"; } 2>"$ERR" || die "the temporary folder cannot be written: $(reason)"
  own_settings || die "the settings cannot be read: $(reason)"
  excludes || die "the file core.excludesFile names cannot be read: $(reason)"
  standing > "$stand/config" || die "the settings cannot be written"

  # The refs first, then the shallow file, then the objects: whatever another git does
  # meanwhile, all that the refs name is there.
  take_refs || die "the branches and tags cannot be read: $(reason)"
  mapfile -t refs < <(into "$stand" "$stand" for-each-ref --format='%(objectname) %(refname)' refs/remotes/origin refs/tags 2>"$ERR"
                      printf 'status %s\n' "$?")
  [[ "${refs[-1]}" == 'status 0' ]] || die "the branches and tags cannot be read: $(reason)"
  unset 'refs[-1]'
  # git passes over a ref it cannot read. origin/HEAD is seen to below.
  mapfile -t broken < <(grep -v 'refs/remotes/origin/HEAD$' "$ERR")
  (( ${#broken[@]} == 0 )) || say NOTE "not in the copy, since git cannot read them in the original: $(and_more "${broken[0]#warning: ignoring }" "${#broken[@]}")"
  default="$(into "$stand" "$stand" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)"
  default="${default#refs/remotes/origin/}"
  default_branch

  mkdir -p "$to" "$folder" && into "$to" "$folder" init -q --template= --object-format="$format" >/dev/null 2>"$ERR" \
    || die "no repository can be made in the copy: $(reason)"
  asked="$(grep -E '^[[:space:]]*(bare|filemode|symlinks|ignorecase|precomposeunicode) = ' "$to/config")"
  making >> "$to/config" || die "the settings cannot be written"
  {
    printf '[core]\n%s\n' "$asked"; SECTION=core
    if [[ -z "$commit" ]]; then kept "$default"
    else kept "" && ups "$4" up && setting core.worktree "$up$in_copy"; fi
  } > "$to/config.kept" || die "the settings cannot be written"
  info || die "info/ cannot be copied: $(reason)"

  # In one file, as git clone does it: of two branches whose names differ in their
  # letters alone, some file systems cannot hold both.
  for line in "${refs[@]}"; do
    [[ "$line" == *' refs/remotes/origin/HEAD' ]] || printf '%s\n' "$line"
    [[ "$line" != *' refs/tags/'* ]] || printf '%s\n' "${line/ refs\/tags\// refs/ai-containers/known/tags/}"
  done > "$to/packed-refs"
  printf '%s\n' "${refs[@]%% *}" ${commit:+"$commit"} > "$TMP/tips"
  [[ -z "$commit" ]] || printf '%s refs/ai-containers/known/HEAD\n' "$commit" >> "$to/packed-refs"
  take "$common/shallow" "$to/shallow" || die "the shallow file cannot be copied: $(reason)"
  objects || die "the objects cannot be copied: $(reason)"
  # What git-lfs and git-crypt need, the second its key.
  mkdir "$to/lfs" && take "$common/lfs/objects" "$to/lfs/objects" || die "the LFS objects cannot be copied: $(reason)"
  rmdir "$to/lfs" 2>/dev/null
  take "$common/git-crypt" "$to/git-crypt" || die "git-crypt's folder cannot be copied: $(reason)"
  # for-each-ref fails where the object of one of them is not there.
  {
    if [[ -n "$commit" ]]; then into "$to" "$folder" update-ref --no-deref -m 'clone: a copy by ai-containers' HEAD "$commit"
    else
      into "$to" "$folder" symbolic-ref HEAD "refs/heads/$default" \
        && into "$to" "$folder" update-ref -m 'clone: a copy by ai-containers' "refs/heads/$default" "refs/remotes/origin/$default"
    fi && { [[ -z "$default" ]] || into "$to" "$folder" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$default"; } \
      && into "$to" "$folder" for-each-ref --format='%(objecttype)' >/dev/null && into "$to" "$folder" pack-refs --all
  } 2>"$ERR" || die "the branches and tags cannot be written: $(reason)"

  # The ignored files before git's own: git puts its own in the place of any that is
  # in the way, and goes through no link among them.
  [[ -z "$IGNORED" || -z "$checkout" ]] || ignored "$checkout" "$folder" || exit 1
  if ! files; then
    line="the files cannot be written: $(reason)"
    [[ -z "$PARTIAL" ]] || line+=$'\n'"The original is a partial clone, and what only the remote has is not fetched. This gets it, run in $(_ac_term "${checkout:-$gd}"): git diff --stat HEAD $(_ac_q "${commit:-origin/$default}")"
    die "$line"
  fi
  line="$(grep -c '^Error downloading object: ' "$ERR")"
  (( line == 0 )) || say NOTE "$line LFS files are pointers in the copy, since the original does not have their content; git lfs pull gets it"
  rm -rf "${to:?}"/lfs/{logs,tmp,cache}
  [[ -z "$IGNORED" || -z "$checkout" ]] || not_ignored "$to" "$folder"
  INDEXES+=("$to/index")
  submodules

  # No git runs in this repository from here on. Links among the hooks stay links.
  TOP=1 take "$common/hooks" "$to/hooks" || die "the hooks cannot be copied: $(reason)"
  [[ -d "$to/hooks" ]] || { rm -f "${to:?}/hooks"; mkdir "$to/hooks"; } 2>"$ERR" || die "the hooks cannot be copied: $(reason)"
  unlock "$to"
  while IFS= read -r -d '' line; do relink "${line#"$DEST/"}"; done < <(find "$to/hooks" -type l -lname '/*' -print0)
  mv -f "$to/config.kept" "$to/config" || die "the settings cannot be written"
  [[ -z "$commit" ]] || { ups "$in_copy" up; printf 'gitdir: %s%s\n' "$up" "$4" > "$folder/.git"; }
}

# counts <folder> <variable> [<file>]: whether a folder is there and lies in BASES, and its
# path without links. One that lies elsewhere is said, with the file that names it.
counts() {
  local -n _co_out="$2"
  [[ -d "$1" ]] || return 1
  if ! ( cd -P -- "$1" 2>/dev/null && here_in "${BASES[@]}" ); then OUT=("${3:+$3, which names }$1"); left_out; return 1; fi
  physical "$1" _co_out
}
# git_dir_of <place>…, for submodules(): sets source and shared to the first of these git
# directories that has the commit $at, and to its common directory. The last of them is
# the one that the file $pointer names, where that is set.
git_dir_of() {
  local place real="" base="" named="" by
  local -a seen=()
  for place in "$@"; do
    by=""; [[ -z "$pointer" || "$place" != "${!#}" ]] || by="$pointer"
    for real in "${seen[@]}"; do [[ ! "$place" -ef "$real" ]] || continue 2; done
    seen+=("$place")
    counts "$place" real "$by" || continue
    base="$real"
    rm -f "${TMP:?}/pointer"; take "$real/commondir" "$TMP/pointer" || continue
    if pointed "$TMP/pointer" "$real" named; then counts "$named" base "$real/commondir" || continue; fi
    GIT_OBJECT_DIRECTORY="$base/objects" into "$to" "$folder" cat-file -e "$at^{commit}" 2>/dev/null || continue
    source="$real" shared="$base"
    return
  done
}
# submodules, for repository(): makes each one that the commit checked out names, that
# the original uses and whose commit it has. git is asked for the names, not the file
# in the checkout, which could be a link. A name that leads out of .git/modules is
# one git itself refuses.
submodules() {
  local entry name path at place rest work source shared pointer
  local -a list=() found=() places=()
  into "$to" "$folder" cat-file -e HEAD:.gitmodules 2>/dev/null || return 0
  records list into "$to" "$folder" config --blob HEAD:.gitmodules --no-includes -z --get-regexp '^submodule\..*\.path$' || return 0
  for entry in "${list[@]}"; do
    name="${entry%%$'\n'*}" path="${entry#*$'\n'}"; name="${name#submodule.}"; name="${name%.path}"
    [[ -n "$name" && "/$name/" != */../* && -n "${USED["/$name"]:-}" ]] || continue
    records found into "$to" "$folder" ls-files -s -z -- ":(top,literal)$path" || continue
    [[ "${found[0]:-}" == "160000 "*" 0"$'\t'"$path" ]] || continue
    at="${found[0]#* }"; at="${at%% *}"
    # Its folder is there, unless it is left out of a sparse checkout, and no link leads
    # to another place on the way.
    place="$folder" rest="$path/"
    while [[ -n "$rest" ]]; do
      place+="/${rest%%/*}"; rest="${rest#*/}"
      [[ -d "$place" && ! -L "$place" ]] || continue 2
    done
    work="" source="" shared="" pointer="" places=("$gd/modules/$name" "$common/modules/$name")
    if [[ -n "$checkout" && ( -e "$checkout/$path/.git" || -L "$checkout/$path/.git" ) ]]; then
      if ( cd -P -- "$checkout/$path" 2>/dev/null && here_in "$ORIGINAL" ); then work="$checkout/$path"
      else OUT=("$checkout/$path"); left_out; fi
    fi
    if [[ -d "$work/.git" ]]; then places+=("$work/.git")
    elif [[ -n "$work" ]]; then
      rm -f "${TMP:?}/pointer"
      take "$work/.git" "$TMP/pointer" && pointed "$TMP/pointer" "$work" place && places+=("$place") pointer="$work/.git"
    fi
    git_dir_of "${places[@]}"
    if [[ -n "$source" ]]; then repository "$source" "$shared" "$work" "${to#"$DEST/"}/modules/$name" "${in_copy:+$in_copy/}$path" "$at"
    else say NOTE "the submodule $(_ac_term "$path") is not checked out in the copy, since the original does not have its commit; git submodule update --init gets it"; fi
  done
}

# ── The whole ────────────────────────────────────────────────────────────────

# work: makes the copy in $DEST, which is there and empty.
work() {
  local written now
  copier "$its_common/config"
  repository "$its_git" "$its_common" "$ORIGINAL" .git ""
  # The launcher mounts this folder read-only. Were it not there, an agent could make it,
  # with a runme.sh in it that git status does not show.
  [[ -e "$DEST/.ai-containers" || -L "$DEST/.ai-containers" ]] || mkdir "$DEST/.ai-containers" || die "the folder .ai-containers cannot be made"

  # git believes what an index says of a file where the index is the younger of the two
  # by a second. Else it reads the file, at each look, and an LFS file, which it cannot
  # compare without git-lfs, counts as changed.
  printf -v written '%(%s)T' -1
  now=$written
  while (( now <= written )); do
    printf -v now '%(%s)T' -1
    sleep 0.1                      # the times of files can lag behind the clock a little
  done
  touch "${INDEXES[@]}" || die "the index cannot be given a new date"
  chmod "$(mode_of "$ORIGINAL")" "$DEST" || die "the copy's folder cannot be given the original's mode"
}

IGNORED=1 NAMES=()
for arg in "$@"; do
  case "$arg" in
    -h|--help) usage; exit 0 ;;
    --no-ignored) IGNORED="" ;;
    -*) usage >&2; exit 1 ;;
    *) NAMES+=("$arg") ;;
  esac
done
(( ${#NAMES[@]} == 2 )) || { usage >&2; exit 1; }

command -v git >/dev/null 2>&1 || die "git is not there"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-make.XXXXXX")" || die "no temporary folder can be made"
ERR="$TMP/err"
# What points git at another repository, should the caller have it set.
unset GIT_CONFIG GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_NAMESPACE GIT_SHALLOW_FILE GIT_PREFIX GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
export GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none GIT_PAGER=cat GIT_TERMINAL_PROMPT=0

physical "${NAMES[0]}" ORIGINAL || die "the original is not there, or may not be entered: $(_ac_term "${NAMES[0]}")"
if ! state="$(there "$ORIGINAL" rev-parse --is-inside-work-tree --show-prefix 2>"$ERR")"; then
  [[ "$(reason)" == *'not a git repository'* ]] || die "git cannot read $(_ac_term "$ORIGINAL"): $(reason)"
  printf 'not-git\n'; exit 3
fi
[[ "$state" == true ]] || { printf 'not-top\n'; exit 3; }
there "$ORIGINAL" config --get remote.origin.url >/dev/null 2>&1 || { printf 'no-origin\n'; exit 3; }
its_git="$(there "$ORIGINAL" rev-parse --absolute-git-dir 2>"$ERR")" \
  && its_common="$(there "$ORIGINAL" rev-parse --path-format=absolute --git-common-dir 2>"$ERR")" || die "git cannot read $(_ac_term "$ORIGINAL"): $(reason)"
physical "$its_git" its_git && physical "$its_common" its_common || die "the original's git directory may not be entered"
# .git as a file is read-only in a container; as a link it is not, and what a folder has
# in it neither.
[[ ! -L "$ORIGINAL/.git" ]] || way_from "$ORIGINAL" "$its_git" rest \
  || die "$(_ac_term "$ORIGINAL/.git") is a link that leads out of the original, which a container can turn. Put a file with this line in its place: gitdir: $(_ac_term "$its_git")"
[[ ! -d "$ORIGINAL/.git" || "$its_git" -ef "$its_common" ]] || die "the original has its branches and objects in another repository: $(_ac_term "$its_common")"
BASES=("$ORIGINAL" "$its_git" "$its_common")

DEST="${NAMES[1]%/}" parent=. into_dir=""
[[ "$DEST" != */* ]] || parent="${DEST%/*}/"
physical "$parent" into_dir || die "the folder the copy goes into is not there, or may not be entered: $(_ac_term "$parent")"
DEST="${into_dir%/}/${DEST##*/}"
for place in "$ORIGINAL" "$its_git" "$its_common"; do
  ! way_from "$place" "$into_dir" rest || die "the copy would lie inside the original: $(_ac_term "$DEST")"
done

# While <dest> is made a stop has to wait, or nobody could tell whose folder it is:
# somebody else may have made it at the same moment. mkdir itself is kept from it too.
#
# The work goes on in a process group of its own, which leave() ends. Where this script
# is killed and cannot, the lifeline does: a pipe that is open for writing here alone, so
# that its end is read there when this script is gone. A read from the terminal fails in
# such a group instead of waiting, once the signal that would stop it is ignored; where a
# program still stops for it, `wait` says so, as long as job control is on.
# On a busy Mac bash cannot always give a job its group, and only says so. Without one
# nothing could be ended but the launcher's own group, so there is no copy then.
{ mkfifo "$TMP/life" && exec {LIFE}<>"$TMP/life"; } 2>"$ERR" || die "no pipe can be made: $(reason)"
STOP=""
trap 'STOP=129' HUP; trap 'STOP=130' INT; trap 'STOP=143' TERM
if ( trap '' HUP INT TERM; mkdir -m 700 -- "$DEST" ) 2>"$ERR"; then
  MADE=1
  set -m
  { (
    set +m
    exec 2>&"$words"
    trap '' TTIN TTOU
    exec {end}<"$TMP/life" {LIFE}>&- {words}>&-
    group="$(ps -o pgid= -p "$BASHPID" 2>/dev/null)" || group="$BASHPID"
    [[ "${group//[[:space:]]/}" == "$BASHPID" ]] || die "the copying has no process group of its own; try again"
    ( trap '' TERM; read -r _ <&"$end"; kill -KILL -- "-${group//[[:space:]]/}" ) </dev/null >/dev/null 2>&1 &
    lifeline=$!
    exec {end}<&-
    work || exit 1
    { kill -KILL "$lifeline"; wait "$lifeline"; } 2>/dev/null
    exit 0
  ) & } {words}>&2 2>/dev/null
  WORKER=$!
  exec {words}>&-
fi
stoppable
[[ -z "$STOP" ]] || exit "$STOP"
[[ -n "$MADE" ]] || die "$(_ac_term "$DEST") cannot be made: $(reason)"
wait "$WORKER"; rc=$?
(( rc <= 128 )) || say ERROR "the copying was stopped by a signal, or waits for the terminal"
(( rc == 0 )) || exit 1
