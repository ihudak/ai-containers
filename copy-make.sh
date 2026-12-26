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
# In the copy it gets a configuration written here, which says how files are to be
# written and no more. That includes the user's filters, git-lfs among them, since
# without them the files are not what they should be; they run as in any checkout of
# the original. The original's settings and hooks are put in place after the last
# git.
#
# ── WHAT IS LEFT OUT, OR DIFFERENT ───────────────────────────────────────────
#   - In ignored folders: every repository and linked worktree, pipes, sockets and
#     devices, which would hold a set back for good, and what may not be read.
#   - An ignored file that the default branch does not ignore, or has itself.
#   - A submodule whose commit the original does not have, and an LFS object
#     likewise (its file is a pointer then); the remote has both.
#   - core.excludesFile: its lines go to info/exclude, where copy-judge.sh sees them.
#   - lfs.storage: LFS objects come from .git/lfs alone, and the copy's lie there.
#   - The refs are files, also where the original has them in a reftable, which the
#     git of older images cannot read.
#   - Whatever else is in .git: rerere's record, git-annex's and git-svn's folders.
#   - Any other setting that names a file by an absolute path keeps naming it, also
#     one in the original (core.hooksPath, say). In the container nothing is there.
#   - A tracked file is as git has it, a link by an absolute path among them.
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

TMP="" DEST="" MADE="" OWNER="$BASHPID"
say() { printf '%s: %s\n' "$1" "$2" >&2; }                # ERROR|WARNING|NOTE <text>
die() { say ERROR "$1"; exit 1; }
# reason: what the last command left in $TMP/err: what git gave up at, else the first
# line.
reason() {
  local line first=""
  while IFS= read -r line; do
    [[ "$line" != 'fatal: '* ]] || { first="$line"; break; }
    first="${first:-$line}"
  done < "$TMP/err"
  _ac_term "${first:-it failed, and did not say why}"
}
remove() {  # <folder>, which may hold folders that nobody may write to
  rm -rf -- "${1:?}" 2>/dev/null && return 0
  chmod -R u+rwX "${1:?}" 2>/dev/null
  rm -rf -- "${1:?}"
}
leave() {
  local rc=$?
  [[ "$BASHPID" == "$OWNER" ]] || return
  trap '' INT TERM HUP
  if [[ -n "$MADE" && "$rc" != 0 ]] && ! remove "$DEST"; then
    say ERROR "half a copy is left, which could not be removed: $(_ac_term "$DEST")"
  fi
  [[ -z "$TMP" ]] || rm -rf "${TMP:?}"
}
trap leave EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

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
# relink <path in the copy>: a link that leads into the original by an absolute path
# leads to the same place in the copy from now on. On the host it would lead whoever
# edits the copy into the original. By where it leads, since a path can be written in
# many ways (/var is a link on macOS): the nearest folder on its way that is there.
relink() {
  local to way real="" rest="" up=""
  to="$(readlink "$DEST/$1" && printf .)" || return 0
  to="${to%$'\n'.}"; way="$to"
  if [[ "$to/" == "$ORIGINAL"/* ]]; then rest="${to#"$ORIGINAL"}"
  else
    [[ "$to" == /* ]] || return 0
    until physical "${way:-/}" real; do rest="/${way##*/}$rest"; way="${way%/*}"; done
    [[ "$real/" == "$ORIGINAL"/* ]] || return 0
    rest="${real#"$ORIGINAL"}$rest"
  fi
  [[ "$1" != */* ]] || ups "${1%/*}" up
  to="$up${rest#/}"
  { rm -f -- "${DEST:?}/${1:?}" && ln -s -- "${to:-.}" "$DEST/$1"; } 2>"$TMP/err" || die "a link into the original cannot be changed: $(reason)"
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
# cpy <arguments of cp>: keeps modes and times. What it says is read here, so in C.
cpy() { LC_ALL=C "${CP[@]}" -p "$@" 2>"$TMP/err"; }

# ── git ──────────────────────────────────────────────────────────────────────

# from <git directory> <checkout> <arguments>: git in the original, which only
# reads. The checkout is named, or git would go where core.worktree says.
from() {
  LC_ALL=C git -C "$2" --git-dir="$1" --work-tree="$2" -c core.hooksPath=/dev/null -c core.fsmonitor=false "${@:3}"
}
# into <git directory> <checkout> <arguments>: git in the copy, which reads no
# configuration but the one written here. Not in LC_ALL=C: the filters run in it.
into() {
  (
    unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_DEFAULT_REF_FORMAT=files
    exec git -C "$2" --git-dir="$1" --work-tree="$2" -c core.hooksPath=/dev/null -c core.fsmonitor=false "${@:3}"
  )
}
# records <array> <command>…: its output, split at NUL, goes into the array; 1 where
# it failed.
records() {
  local -n _re_out="$1"
  mapfile -t -d '' _re_out < <("${@:2}" 2>"$TMP/err"; printf 'status %s\0' "$?")
  [[ "${_re_out[-1]}" == 'status 0' ]] || return 1
  unset '_re_out[-1]'
}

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
# settings making|kept <git directory> <checkout> [<branch>]: prints a configuration
# for the copy, without what git itself asks of the file system.
#   making  while it is made: of all that the user has set, only how files are
#           written and which are ignored. The LFS server is one that is not there;
#           git-lfs leaves a pointer then.
#   kept    for good: the repository's own, with its includes as they are written; of
#           the settings of branches only <branch>'s, which follows origin. Extensions
#           say how a git directory is built: the copy's is built anew, but for the
#           objects.
# For repository(), making sets EXCLUDES, the repository's own core.excludesFile, and
# kept sets USED, the submodules in use, and PARTIAL.
settings() {
  local i scope key includes=--includes
  local -a list=() value=()
  [[ "$1" == making ]] || includes=--no-includes
  records list from "$2" "$3" config --list -z --show-scope "$includes" || return 1
  for (( i = 0; i + 1 < ${#list[@]}; i += 2 )); do
    scope="${list[i]}" key="${list[i + 1]%%$'\n'*}" value=()
    [[ "${list[i + 1]}" != *$'\n'* ]] || value=("${list[i + 1]#*$'\n'}")
    if [[ "$1" == making ]]; then
      case "$scope:$key" in
        local:core.excludesfile|worktree:core.excludesfile) EXCLUDES="${value[0]-}" ;;
        *:core.excludesfile|*:core.attributesfile|*:core.autocrlf|*:core.eol|*:core.safecrlf|*:core.sparsecheckout*|\
        *:core.checkroundtripencoding|*:filter.*|*:lfs.fetchinclude|*:lfs.fetchexclude) setting "$key" "${value[@]}" ;;
      esac
      continue
    fi
    [[ "$scope" == local || "$scope" == worktree ]] || continue
    case "$key" in
      core.bare|core.worktree|core.filemode|core.symlinks|core.ignorecase|core.precomposeunicode) continue ;;
      core.excludesfile|lfs.storage) continue ;;
      extensions.objectformat|extensions.partialclone) ;;
      extensions.*) continue ;;
      branch.*.*) [[ -n "$4" && "${key%.*}" == "branch.$4" && "$key" != *.remote && "$key" != *.merge ]] || continue ;;
      remote.*.promisor) PARTIAL=1 ;;
      submodule.*.url) scope="${key#submodule.}"; USED["/${scope%.url}"]=1 ;;
    esac
    setting "$key" "${value[@]}"
  done
  if [[ "$1" == making ]]; then setting lfs.url file:///nonexistent/ai-containers; setting lfs.skipdownloaderrors true
  elif [[ -n "$4" ]]; then setting "branch.$4.remote" origin; setting "branch.$4.merge" "refs/heads/$4"; fi
}

# ── The objects ──────────────────────────────────────────────────────────────

# objects <git directory> <checkout> <common directory> <git directory in the copy>:
# with $TMP/tips, the commits and tags whose history is wanted.
# Another git may pack the original's objects meanwhile: it takes a single file away
# once a pack has it, and a pack once another has all of it. So the packs have to be
# the same before and after, or it is done again; so it is where a file was gone when
# cp came to it. Links are followed, so that the copy has none.
# Where the original takes objects from another repository, that one's others are
# nobody's business here: git hands over those that are wanted.
objects() {
  local try before
  local -a packs
  if [[ -s "$3/objects/info/alternates" ]]; then
    { from "$1" "$2" pack-objects -q --revs --stdout --delta-base-offset < "$TMP/tips" \
        | into "$4" "$4" index-pack --stdin; } >/dev/null 2>"$TMP/err"
    return
  fi
  for try in 1 2 3 4 5; do
    packs=("$3"/objects/pack/*.idx); before="${packs[*]}"
    rm -rf "${4:?}/objects"; mkdir "$4/objects" || return 1
    if cpy -LR "$3/objects/." "$4/objects/"; then
      packs=("$3"/objects/pack/*.idx)
      [[ "${packs[*]}" != "$before" ]] || break
      printf 'git keeps packing the original; try again later\n' > "$TMP/err"
    else grep -q 'No such file or directory' "$TMP/err" || return 1; fi
    (( try < 5 )) || return 1
  done
  # Without what another git was still writing, or had locked.
  find "${4:?}/objects" \( -name 'tmp_*' -o -name '.tmp-*' -o -name 'incoming-*' -o -name '*.lock' \) -prune -exec rm -rf {} + 2>"$TMP/err" \
    && rm -f "${4:?}"/objects/info/{alternates,http-alternates}
}

# ── Files git ignores ────────────────────────────────────────────────────────

# bring <path>: puts it into QUEUE, under its folder; where a hole is below it, all
# that lies beside the hole. Keys begin with a /, since @ and * alone mean another
# thing to bash.
declare -A HOLE=() ABOVE=() QUEUE=()
ITEMS=()
bring() {
  local child
  [[ -z "${HOLE["/$1"]:-}" ]] || return 0
  if [[ -n "${ABOVE["/$1"]:-}" ]]; then
    for child in "$1"/*; do bring "$child"; done
  else
    child=.; [[ "$1" != */* ]] || child="${1%/*}"
    QUEUE["/$child"]+=" ${#ITEMS[@]}"; ITEMS+=("$1")
  fi
}
# ignored <git directory> <checkout> <folder in the copy>: copies what git ignores in
# the checkout, whole folders at once. One search finds the holes: what is a git
# directory or holds one, by the signs copy-judge.sh goes by, and what is no file.
# A file that went meanwhile is none any more; one that may not be read is left out
# with a warning. In a subshell, for the cd.
ignored() (
  cd -- "$2" || die "$(_ac_term "$2") may not be entered"
  last="" first="" list=() folders=() links=() tops=()
  records list from "$1" "$2" ls-files -o -i --exclude-standard --directory -z || die "the ignored files cannot be listed: $(reason)"
  for p in "${list[@]}"; do
    # git can list a folder and then what is in it as well.
    [[ ( -z "$last" || "$p" != "$last"* ) && ( "$3" != "$DEST" || "$p/" != .ai-containers/* ) ]] || continue
    if [[ "$p" == */ ]]; then last="$p"; folders+=("./${p%/}"); elif [[ -L "$p" ]]; then links+=("$p"); fi
    tops+=("${p%/}")
  done
  for (( i = 0; i < ${#folders[@]}; i += 500 )); do
    while IFS= read -r -d '' found; do
      found="${found#./}"; p="${found%/*}"
      if [[ "${found##*/}" == .[gG][iI][tT] || ( "${found##*/}" == HEAD && -d "$p/objects" && -d "$p/refs" ) ]]; then :
      elif [[ -L "$found" ]]; then links+=("$found"); continue
      elif [[ -f "$found" || -d "$found" ]]; then continue       # another HEAD
      else p="$found"; fi
      HOLE["/$p"]=1
      while [[ "$p" == */* ]]; do p="${p%/*}"; ABOVE["/$p"]=1; done
    done < <(find "${folders[@]:i:500}" \( -iname .git -prune -o -name HEAD -o -type p -o -type s -o -type b -o -type c \
               -o -type l -lname '/*' \) -print0 2>/dev/null)
  done
  for p in "${tops[@]}"; do bring "$p"; done
  for folder in "${!QUEUE[@]}"; do
    read -r -a these <<< "${QUEUE[$folder]}"
    mkdir -p -- "$3$folder" 2>"$TMP/err" || die "the ignored files cannot be copied: $(reason)"
    for (( i = 0; i < ${#these[@]}; i += 500 )); do
      list=(); for p in "${these[@]:i:500}"; do list+=("./${ITEMS[p]}"); done
      cpy -PR "${list[@]}" "$3$folder/" && continue
      while IFS= read -r p; do
        case "$p" in
          *'No such file or directory') ;;
          *'Permission denied'|*'replaced while being copied') first="${first:-$p}" ;;
          *) printf '%s\n' "$p" > "$TMP/err"; die "the ignored files cannot be copied: $(reason)" ;;
        esac
      done < "$TMP/err"
    done
  done
  if [[ -n "$first" ]]; then
    # A folder among them is there, empty, and copy-judge.sh has to get into it.
    find "$3" -type d ! -perm -500 -exec chmod u+rx {} + 2>/dev/null
    say WARNING "ignored files that could not be read are not in the copy; the first: $(_ac_term "${first#cp: }")"
  fi
  p="${3#"$DEST"}"; p="${p#/}"
  for found in "${links[@]}"; do relink "${p:+$p/}$found"; done
)
# not_ignored <git directory in the copy> <folder>: takes away what came because the
# original ignores it, and the default branch does not: there it would be work.
not_ignored() {
  local more=""
  local -a list=()
  records list into "$1" "$2" ls-files -o --exclude-standard --directory --no-empty-directory -z \
    && into "$1" "$2" clean -ffdq >/dev/null 2>"$TMP/err" || die "the ignored files cannot be compared with the copy's rules: $(reason)"
  (( ${#list[@]} > 0 )) || return 0
  (( ${#list[@]} == 1 )) || more=" and $(( ${#list[@]} - 1 )) more"
  say NOTE "not in the copy, since its branch does not ignore them: $(_ac_term "${list[0]}")$more"
}

# ── One repository ───────────────────────────────────────────────────────────

# info <common directory> <git directory> <checkout> <git directory in the copy>: its
# files, links resolved; sparse-checkout is a linked worktree's own. The lines of the
# repository's own ignore file (EXCLUDES) go before those of info/exclude: of two
# rules the later one counts, and for git that is info/exclude's.
info() {
  local f file
  mkdir "$4/info" || return 1
  for f in "$1"/info/*; do
    [[ ! -f "$f" || "$f" == */sparse-checkout ]] || cpy -L "$f" "$4/info/" || return 1
  done
  [[ ! -f "$2/info/sparse-checkout" ]] || cpy -L "$2/info/sparse-checkout" "$4/info/" || return 1
  [[ -n "$EXCLUDES" ]] || return 0
  file="$(from "$2" "$3" config --type=path --get core.excludesFile 2>"$TMP/err" && printf .)" || return 1
  file="${file%$'\n'.}"; [[ "$file" == /* ]] || file="$3/$file"
  [[ -f "$file" ]] || return 0
  { printf '# From %s, which core.excludesFile names in the original:\n' "$(_ac_term "$EXCLUDES")" && cat "$file" \
      && printf '\n# From info/exclude:\n' && { [[ ! -f "$4/info/exclude" ]] || cat "$4/info/exclude"; }
  } > "$4/info/exclude.new" 2>"$TMP/err" && mv -f "$4/info/exclude.new" "$4/info/exclude" 2>"$TMP/err"
}

# default_branch, for repository(): sets default to the branch that origin/HEAD names,
# else to main or master, where origin has one of the two. In a submodule nothing
# depends on it, but copy-judge.sh wants there to be one.
default_branch() {
  local line name
  local -a names=() likely=()
  for line in "${refs[@]}"; do
    [[ "$line" == *' refs/remotes/origin/'* ]] || continue
    name="${line#* refs/remotes/origin/}"
    [[ "$name" != "$default" ]] || return 0
    [[ "$name" == HEAD ]] || names+=("$name")
    [[ "$name" != main && "$name" != master ]] || likely+=("$name")
  done
  if [[ -n "$commit" ]]; then default="${likely[0]:-${names[0]:-}}"; return; fi
  line=""; (( ${#names[@]} > 0 )) || line="git fetch origin && "
  (( ${#likely[@]} == 1 )) || die "origin/HEAD is not set, so the default branch is not known. Run in $(_ac_term "$ORIGINAL"): ${line}git remote set-head origin -a"
  default="${likely[0]}"
}

# repository <git directory> <checkout, or nothing> <git directory in the copy>
# <folder in the copy> [<commit>]: the last two as paths in the copy. Without a
# commit it is the original itself, on its default branch. With one it is a submodule,
# which stands on that commit and on no branch. Under refs/ai-containers/known/ is
# what a remote has although none of its branches may: the original's tags (which of
# them it made itself cannot be told without the network, and those are safe there),
# and the commit a submodule starts from.
INDEXES=()
repository() {
  local gd="$1" checkout="${2:-$1}" to="$DEST/$3" folder="$DEST${4:+/$4}" in_copy="$4" commit="${5:-}"
  local common format default asked line up EXCLUDES="" PARTIAL=""
  local -a refs=()
  local -A USED=()
  common="$(from "$gd" "$checkout" rev-parse --path-format=absolute --git-common-dir 2>"$TMP/err")" \
    && format="$(from "$gd" "$checkout" rev-parse --show-object-format 2>"$TMP/err")" || die "git cannot read $(_ac_term "$gd"): $(reason)"

  # The refs first, then the shallow file, then the objects: whatever another git does
  # meanwhile, all that the refs name is there.
  mapfile -t refs < <(from "$gd" "$checkout" for-each-ref --format='%(objectname) %(refname)' refs/remotes/origin refs/tags 2>"$TMP/err"
                      printf 'status %s\n' "$?")
  [[ "${refs[-1]}" == 'status 0' ]] || die "the branches and tags cannot be read: $(reason)"
  unset 'refs[-1]'
  default="$(from "$gd" "$checkout" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)"
  default="${default#refs/remotes/origin/}"
  default_branch

  mkdir -p "$to" "$folder" && into "$to" "$folder" init -q --template= --object-format="$format" >/dev/null 2>"$TMP/err" \
    || die "no repository can be made in the copy: $(reason)"
  asked="$(grep -E '^[[:space:]]*(bare|filemode|symlinks|ignorecase|precomposeunicode) = ' "$to/config")"
  SECTION=""
  settings making "$gd" "$checkout" >> "$to/config" || die "the settings cannot be read: $(reason)"
  {
    printf '[core]\n%s\n' "$asked"; SECTION=core
    if [[ -z "$commit" ]]; then settings kept "$gd" "$checkout" "$default"
    else settings kept "$gd" "$checkout" "" && ups "$3" up && setting core.worktree "$up$in_copy"; fi
  } > "$to/config.kept" || die "the settings cannot be read: $(reason)"
  info "$common" "$gd" "$checkout" "$to" || die "info/ cannot be copied: $(reason)"

  # In one file, as git clone does it: of two branches whose names differ in their
  # letters alone, some file systems cannot hold both.
  for line in "${refs[@]}"; do
    [[ "$line" == *' refs/remotes/origin/HEAD' ]] || printf '%s\n' "$line"
    [[ "$line" != *' refs/tags/'* ]] || printf '%s\n' "${line/ refs\/tags\// refs/ai-containers/known/tags/}"
  done > "$to/packed-refs"
  printf '%s\n' "${refs[@]%% *}" ${commit:+"$commit"} > "$TMP/tips"
  [[ -z "$commit" ]] || printf '%s refs/ai-containers/known/HEAD\n' "$commit" >> "$to/packed-refs"
  [[ ! -f "$common/shallow" ]] || cpy -L "$common/shallow" "$to/shallow" || die "the shallow file cannot be copied: $(reason)"
  objects "$gd" "$checkout" "$common" "$to" || die "the objects cannot be copied: $(reason)"
  if [[ -d "$common/lfs/objects" ]]; then
    { mkdir "$to/lfs" && cpy -LR "$common/lfs/objects" "$to/lfs/"; } || die "the LFS objects cannot be copied: $(reason)"
  fi
  # for-each-ref fails where the object of one of them is not there.
  {
    if [[ -n "$commit" ]]; then into "$to" "$folder" update-ref --no-deref -m 'clone: a copy by ai-containers' HEAD "$commit"
    else
      into "$to" "$folder" symbolic-ref HEAD "refs/heads/$default" \
        && into "$to" "$folder" update-ref -m 'clone: a copy by ai-containers' "refs/heads/$default" "refs/remotes/origin/$default"
    fi && { [[ -z "$default" ]] || into "$to" "$folder" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$default"; } \
      && into "$to" "$folder" for-each-ref --format='%(objecttype)' >/dev/null && into "$to" "$folder" pack-refs --all
  } 2>"$TMP/err" || die "the branches and tags cannot be written: $(reason)"

  # The ignored files before git's own: git puts its own in the place of any that is
  # in the way, and goes through no link among them.
  [[ -z "$IGNORED" || -z "$2" ]] || ignored "$gd" "$checkout" "$folder" || exit 1
  if ! into "$to" "$folder" -c checkout.workers=0 read-tree --reset -u HEAD 2>"$TMP/err"; then
    line="the files cannot be written: $(reason)"
    [[ -z "$PARTIAL" ]] || line+=$'\n'"The original is a partial clone, and what only the remote has is not fetched. This gets it, run in $(_ac_term "$checkout"): git diff --stat HEAD $(_ac_q "${commit:-origin/$default}")"
    die "$line"
  fi
  line="$(grep -c '^Error downloading object: ' "$TMP/err")"
  (( line == 0 )) || say NOTE "$line LFS files are pointers in the copy, since the original does not have their content; git lfs pull gets it"
  rm -rf "${to:?}"/lfs/{logs,tmp,cache}
  [[ -z "$IGNORED" || -z "$2" ]] || not_ignored "$to" "$folder"
  INDEXES+=("$to/index")
  submodules

  # No git runs in this repository from here on.
  mkdir "$to/hooks" && { [[ ! -d "$common/hooks" ]] || cpy -PR "$common/hooks/." "$to/hooks/"; } || die "the hooks cannot be copied: $(reason)"
  for line in "$to"/hooks/*; do [[ ! -L "$line" ]] || relink "${line#"$DEST/"}"; done
  mv -f "$to/config.kept" "$to/config" || die "the settings cannot be written"
  [[ -z "$commit" ]] || { ups "$in_copy" up; printf 'gitdir: %s%s\n' "$up" "$3" > "$folder/.git"; }
}

# submodules, for repository(): makes each one that the commit checked out names, that
# the original uses and whose commit it has. git is asked for the names, not the file
# in the checkout, which could be a link. A name that leads out of .git/modules is
# one git itself refuses.
submodules() {
  local entry name path at place rest work source
  local -a list=() found=()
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
    work="" source=""
    [[ ! -e "$checkout/$path/.git" ]] || work="$checkout/$path"
    for place in "$gd/modules/$name" "$common/modules/$name" ${work:+"$(git -C "$work" rev-parse --absolute-git-dir 2>/dev/null)"}; do
      [[ -f "$place/HEAD" ]] && from "$place" "$place" cat-file -e "$at^{commit}" 2>/dev/null && { source="$place"; break; }
    done
    if [[ -n "$source" ]]; then repository "$source" "$work" "${to#"$DEST/"}/modules/$name" "${in_copy:+$in_copy/}$path" "$at"
    else say NOTE "the submodule $(_ac_term "$path") is not checked out in the copy, since the original does not have its commit; git submodule update --init gets it"; fi
  done
}

# ── The whole ────────────────────────────────────────────────────────────────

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
# What points git at another repository, should the caller have it set.
unset GIT_CONFIG GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_NAMESPACE GIT_SHALLOW_FILE GIT_PREFIX GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
export GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none GIT_PAGER=cat

physical "${NAMES[0]}" ORIGINAL || die "the original is not there, or may not be entered: $(_ac_term "${NAMES[0]}")"
if ! state="$(LC_ALL=C git -C "$ORIGINAL" rev-parse --is-inside-work-tree --show-prefix 2>"$TMP/err")"; then
  [[ "$(reason)" == *'not a git repository'* ]] || die "git cannot read $(_ac_term "$ORIGINAL"): $(reason)"
  printf 'not-git\n'; exit 3
fi
[[ "$state" == true ]] || { printf 'not-top\n'; exit 3; }
git -C "$ORIGINAL" config --get remote.origin.url >/dev/null 2>&1 || { printf 'no-origin\n'; exit 3; }
its_git="$(git -C "$ORIGINAL" rev-parse --absolute-git-dir 2>"$TMP/err")" || die "git cannot read $(_ac_term "$ORIGINAL"): $(reason)"

DEST="${NAMES[1]%/}" parent=.
[[ "$DEST" != */* ]] || parent="${DEST%/*}/"
physical "$parent" parent || die "the folder the copy goes into is not there, or may not be entered: $(_ac_term "$parent")"
DEST="${parent%/}/${DEST##*/}"
[[ "$DEST" != "$ORIGINAL"/* ]] || die "the copy would lie inside the original: $(_ac_term "$DEST")"
[[ ! -e "$DEST" && ! -L "$DEST" ]] || die "it is there already: $(_ac_term "$DEST")"
MADE=1                             # before mkdir, so that a stop in it leaves nothing
mkdir -- "$DEST" 2>"$TMP/err" || { MADE=""; die "$(_ac_term "$DEST") cannot be made: $(reason)"; }
copier "$its_git/HEAD"

repository "$its_git" "$ORIGINAL" .git ""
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
  sleep 0.1                        # the times of files can lag behind the clock a little
done
touch "${INDEXES[@]}" || die "the index cannot be given a new date"
