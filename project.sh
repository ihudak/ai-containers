#!/usr/bin/env bash
set -euo pipefail
# On a Mac, Homebrew's bash without a language asks macOS for the user's each time that it sets the
# locale back, and a child of it ($( ), < <( )) can crash there: what it had to say is lost, or the
# script ends without a word. Nothing of ours is translated, so English is as good as any.
[[ "$OSTYPE" != darwin* || -n "${LC_ALL:-}${LANG:-}" ]] || export LANG=en_US.UTF-8
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)

# project.sh — the front door for a project's container setup.
#
# A project's setup is several things in several places: its .ai-containers/
# working copy, its line in this checkout's projects.conf, its line in
# ~/.ai-containers/image-projects.conf, its image, the :rwcopy working-copy
# volumes made for it, and with SANDBOX_COPIES its sets of copies.
# project-init.sh makes them; nothing removed or moved them, so deleting or
# relocating a project left every other piece behind. 'rm', 'mv' and 'gc' keep
# the pieces in step; 'init', 'report' and 'sync' are the tools that already
# existed, reached from here.
#
# Scope: a project's own setup ONLY. Groups (~/.ai-containers/<group>/, their
# Ruby and temp volumes) are group.sh's, and repo volumes are repo.sh's; neither is
# touched here. A base-repo tool: it is not copied into projects.

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# What the launching shell sets, taken before sandbox-common.sh loads this
# engine's own sandbox.env and sandbox.local.env into this shell: a project's
# launcher reads the shell's value first (load_env_defaults() fills only what is
# unset), and never this engine's files (prj_launch_env).
declare -gA _prj_shell=()
for _prj_k in VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH REPO_VOLUME_PREFIX EXTRA_MOUNTS REPOS SANDBOX_COPIES_DIR SANDBOX_WORKDIR; do
  if [[ -n "${!_prj_k+x}" ]]; then _prj_shell["$_prj_k"]="${!_prj_k}"; fi
done
unset _prj_k
# shellcheck source=sandbox-common.sh
source "${_here}/sandbox-common.sh"
# Sourced BEFORE anything below is defined: repo.sh has its own usage(), cmd_rm()
# and cmd_gc(), and the definitions that come later in this file must win.
# Sourcing it brings more than its functions: its top level refuses a non-numeric
# SANDBOX_UID/SANDBOX_GID (exit 1) and sets seed_selinux_opt="", so project.sh
# inherits that check for every command, init, report and sync included.
# shellcheck source=repo.sh
source "${_here}/repo.sh"
# The no-follow reads and writes of a project's files (_proj_read, _proj_write),
# and the index read that tells whether a repository tracks .ai-containers/
# (_proj_index_tracks), which runs git through version.sh's bound (_ver_run).
# shellcheck source=project-files.sh
source "${_here}/project-files.sh"
# shellcheck source=version.sh
source "${_here}/version.sh"
# The names of the engine's files, for what git keeps of them (project-files.sh: `proj_git_files()`).
# shellcheck source=shared-files.sh
source "${_here}/shared-files.sh"
# The sets of copies a project has with SANDBOX_COPIES (copies_*).
# shellcheck source=copies-lib.sh
source "${_here}/copies-lib.sh"

prj_conf="${_here}/projects.conf"

usage() {
  cat <<'EOF2'
Usage:
  ./project.sh init   [args]               Set a project up (project-init.sh)
  ./project.sh report [args]               Report what is registered (ai-containers-report.sh)
  ./project.sh sync   [args]               Sync shared files to projects (sync-to-projects.sh)
  ./project.sh rm  <project> [--yes]       Remove a project's container setup
  ./project.sh mv  <project> <new-dir> [--keep-workdir | --mount-old] [--yes]
                                           Move a project's setup to <new-dir>, with its
                                           working copies and records. Its containers go on
                                           working in the project (--keep-workdir), or work
                                           in <new-dir>, with the project mounted beside it
                                           (--mount-old); asked at a terminal, and the
                                           second with --yes alone
  ./project.sh git <project> [nothing | settings | everything] [--allowlists]
                                           Show what git keeps of container files that lie
                                           in the project, or change it
  ./project.sh gc  [--all] [--yes]         Remove what registered projects no longer need

<project> is a registered path, a path to it, or the basename of exactly one
registered project. A bare name that is also an unregistered directory here is
refused: give the path of the one you mean. mv takes the registered one where it
is gone (moved by hand), or where the directory here is <new-dir> itself.

Notes:
  - Groups and repo volumes are NOT touched: they are shared. Use ./group.sh and
    ./repo.sh for those.
  - A docker daemon can be shared by several homes (Docker Desktop's by every WSL
    distro), so a working copy is this home's only when its owner label is. gc
    keeps another home's, and an unlabelled one under no path this home's
    registries know; gc --all offers those too: copies made before owner labels,
    or from a distro or user that no longer exists. rm and mv never take another
    home's.
  - A project's sets of copies (SANDBOX_COPIES) go with it: rm removes them, mv
    takes them along, and gc offers those of projects that are gone. --yes never
    removes one with unfinished work: rm then refuses, and gc leaves it.
EOF2
}

confirm() {   # $1 = prompt; honours --yes via $assume_yes
  local prompt="$1"
  [[ "${assume_yes:-0}" == "1" ]] && return 0
  if [[ ! -t 0 ]]; then
    printf 'ERROR: %s (stdin is not a TTY — pass --yes to proceed non-interactively)\n' "$prompt" >&2
    return 1
  fi
  local reply
  read -r -p "$prompt [y/N] " reply
  [[ "$reply" == "y" || "$reply" == "Y" ]]
}

# _prj_key <line>: a registry line as it is matched: no CR, no trailing blanks.
_prj_key() {
  local k="${1%$'\r'}"
  while [[ "$k" == *[[:space:]] ]]; do k="${k%?}"; done
  printf '%s' "$k"
}

# _prj_q <word>: <word> as a command printed to be pasted needs it: printf %q,
# so a path holding a space stays one argument and a name the agent wrote (a
# group, a repo) runs nothing, then _ac_term for the terminal. Volume,
# container and image names docker accepted hold nothing a shell splits or
# runs, and are printed as they are.
_prj_q() { _ac_term "$(printf '%q' "$1")"; }

# prj_roots: each registered root, one per line; blank and # lines skipped. It
# stops, quietly, once its reader has: _prj_registered() and the like return at
# the first match. Where SIGPIPE is ignored, as on GitHub's hosted runners and
# in whatever such a process starts, the write fails with EPIPE instead of
# ending the subshell, and bash printed "printf: write error: Broken pipe" into
# the command's own output.
prj_roots() {
  [[ -f "$prj_conf" ]] || return 0
  local line k
  while LC_ALL=C IFS= read -r line || [[ -n "$line" ]]; do
    k="$(_prj_key "$line"; printf .)"
    [[ "$k" == *. ]] || return 1                           # the child that says it has died
    k="${k%.}"
    [[ -n "$k" && "$k" != "#"* ]] || continue
    printf '%s\n' "$k" 2>/dev/null || return 0
  done < "$prj_conf"
}

# prj_resolve <arg> [unregistered-ok] [<new-dir>]: sets PRJ_ROOT and PRJ_DOT,
# or exits 1. mv passes its <new-dir> (see the bare-name rule below).
# shellcheck disable=SC2034  # PRJ_DOT is read by the commands built on this
# shellcheck disable=SC2178,SC2128  # there is a word in here, and a list in a function of copies-lib.sh
prj_resolve() {
  local arg="$1" ok="${2:-}" abs phys="" r rp want found="" n=0 cands="" base
  [[ -n "$arg" ]] || { printf 'ERROR: no project given.\n' >&2; exit 1; }
  if [[ "$arg" == /* ]]; then abs="$arg"; else abs="$PWD/$arg"; fi
  while [[ "${abs%/}" != "$abs" && "$abs" != "/" ]]; do abs="${abs%/}"; done
  [[ -d "$arg" ]] && phys="$(cd "$arg" 2>/dev/null && pwd -P)" || true

  local roots=() root
  while LC_ALL=C IFS= read -r root; do roots+=("$root"); done < <(prj_roots)

  # 1. the same physical directory
  if [[ -n "$phys" ]]; then
    for r in "${roots[@]+"${roots[@]}"}"; do
      [[ -d "$r" ]] || continue
      rp="$(cd "$r" 2>/dev/null && pwd -P)" || continue
      # Or the same directory by another path: a bind mount, a macOS firmlink
      # (review of the PRJ-13 fix).
      if [[ "$rp" == "$phys" || "$r" -ef "$phys" ]]; then found="$r"; break; fi
    done
  fi
  # 2. the same string, made absolute and without a trailing /
  if [[ -z "$found" ]]; then
    for r in "${roots[@]+"${roots[@]}"}"; do
      want="$r"
      while [[ "${want%/}" != "$want" && "$want" != "/" ]]; do want="${want%/}"; done
      [[ "$want" == "$abs" ]] && { found="$r"; break; }
    done
  fi
  # 3. a basename exactly one registered root has
  if [[ -z "$found" && "$arg" != */* ]]; then
    for r in "${roots[@]+"${roots[@]}"}"; do
      base="${r%/}"; base="${base##*/}"
      if [[ "$base" == "$arg" ]]; then n=$((n + 1)); found="$r"; cands+="  $(_ac_term "$r")"$'\n'; fi
    done
    if (( n > 1 )); then
      printf 'ERROR: "%s" is the name of %d registered projects:\n%s' "$(_ac_term "$arg")" "$n" "$cands" >&2
      printf 'Give the path of the one you mean.\n' >&2
      exit 1
    fi
    # A bare name that is also a directory here, one no registered root is:
    # which of the two is meant cannot be told, so neither is taken. `rm api
    # --yes` beside an unregistered ./api removed the registered project of
    # that basename (bugs review PRJ-13), and did so for one that is gone too
    # (review of its fix). A path (./api, or the registered one) picks. For mv
    # (unregistered-ok) the registered one is taken where it is gone, a setup
    # moved by hand, or where the directory here is <new-dir> itself: both are
    # `mv api <new-dir>` run from beside the new place.
    if [[ -n "$found" && -n "$phys" ]] \
       && ! { [[ -n "$ok" && ! -d "$found" ]] || [[ -n "${3:-}" && "$phys" -ef "$3" ]]; }; then
      printf 'ERROR: "%s" is a directory here, %s, which is not a registered project,\n' "$(_ac_term "$arg")" "$(_ac_term "$phys")" >&2
      printf '       and the name of the registered project %s.\n' "$(_ac_term "$found")" >&2
      printf 'Give the path of the one you mean.\n' >&2
      exit 1
    fi
  fi

  if [[ -n "$found" ]]; then
    PRJ_ROOT="$found"
  elif [[ -n "$ok" ]]; then
    PRJ_ROOT="${phys:-$abs}"
  else
    printf 'ERROR: "%s" is not a registered project (see %s).\n' "$(_ac_term "$arg")" "$prj_conf" >&2
    # The project of a setup in a folder of its own, given in that folder's place. Not
    # taken for it: a mv that is run again after a failure needs the old place unknown.
    if [[ -n "$phys" ]]; then
      while LC_ALL=C IFS= read -r r; do
        printf '       Its container files are in %s: give that path.\n' "$(_ac_term "$r")" >&2
      done < <(proj_setups_of "$phys" "$prj_conf")
    fi
    if (( ${#roots[@]} )); then
      printf 'Registered:\n' >&2
      for r in "${roots[@]}"; do printf '  %s\n' "$(_ac_term "$r")" >&2; done
    fi
    exit 1
  fi
  PRJ_DOT="${PRJ_ROOT%/}/.ai-containers"
}

# _prj_no_tmp folder|file <what is not done>: the ERROR where mktemp made none.
_prj_no_tmp() { printf 'ERROR: no temporary %s can be made (TMPDIR: %s); %s.\n' "$1" "$(_ac_term "${TMPDIR:-not set}")" "$2" >&2; }

# _prj_rewrite <file> <new-content-file>: replace <file> with the new content, by
# a temp file beside it and a rename; refuses a link or anything but a regular
# file. The mode is kept by copying the file first (cp -p) rather than reading
# it, which is stat -c on one userland and stat -f on the other.
_prj_rewrite() {
  local file="$1" new="$2" dir tmp
  if [[ -L "$file" ]] || { [[ -e "$file" ]] && [[ ! -f "$file" ]]; }; then
    printf 'ERROR: %s is a link or not a regular file — refusing to rewrite it.\n' "$file" >&2
    return 1
  fi
  dir="$(dirname "$file")"
  tmp="$(mktemp "$dir/.$(basename "$file").XXXXXX")" || {
    printf 'ERROR: cannot write beside %s.\n' "$file" >&2; return 1; }
  if [[ -f "$file" ]]; then
    cp -p "$file" "$tmp" 2>/dev/null || { rm -f "$tmp"; printf 'ERROR: cannot copy %s.\n' "$file" >&2; return 1; }
  else
    chmod 644 "$tmp" || { rm -f "$tmp"; return 1; }
  fi
  # cp -p made the temp as read-only as the original: it must be writable to be
  # written, and read-only again before it replaces a file that was. Read-only
  # by its owner-write bit, from the mode string every ls prints first, not by
  # `-w`: root may write any file, so `-w` lost a 0444 file's mode as root.
  local ro=0 lsl=""
  [[ -f "$file" ]] && lsl="$(ls -ld -- "$file" 2>/dev/null)" && [[ "${lsl:2:1}" == - ]] && ro=1
  chmod u+w "$tmp" 2>/dev/null || true
  if ! cat "$new" > "$tmp" || { (( ro )) && ! chmod u-w "$tmp"; } || ! mv -f "$tmp" "$file"; then
    rm -f "$tmp"
    printf 'ERROR: cannot rewrite %s.\n' "$file" >&2
    return 1
  fi
}

# _prj_edit <file> <op> <a> [<b>]: change only the lines an op names, every other
# byte staying. ops: remove (line is <a>), replace (line <a> becomes <b>, a CR it
# had kept), add (<a> as a last line unless a line is it), drop-id (the lines
# whose field before the first | is <a>). A missing file is empty for add and
# nothing to do for the rest.
_prj_edit() {
  local file="$1" op="$2" a="$3" b="${4:-}" out line k cr nl hit=0 last_nl=1 bad=0
  # No existence or type check here: a file this finds nothing to change is left
  # alone, and one it would change goes through _prj_rewrite's refusal of a link.
  [[ -e "$file" || -L "$file" || "$op" == add ]] || return 0
  if [[ -f "$file" && ! -r "$file" ]]; then
    printf 'ERROR: cannot read %s.\n' "$file" >&2
    return 1
  fi
  # The new content is written beside the file, as _prj_rewrite's temp is: a
  # full TMPDIR is then no reason to fail, and a full filesystem under the file
  # stops the rewrite either way.
  if ! out="$(mktemp "$(dirname "$file")/.$(basename "$file").new.XXXXXX" 2>/dev/null)"; then
    printf 'ERROR: cannot write beside %s.\n' "$file" >&2
    return 1
  fi
  # Through one redirection, and every write checked: unchecked, a temp file
  # that could not be written was taken for an empty one, and replaced the
  # registry with nothing. A loop that ends at its break reports 0 whatever
  # failed before, hence the flag.
  if [[ -f "$file" ]]; then
    { while :; do
        nl=1
        LC_ALL=C IFS= read -r line || { nl=0; [[ -n "$line" ]] || break; }
        cr=""; [[ "$line" == *$'\r' ]] && cr=$'\r'
        k="$(_prj_key "$line")"
        case "$op" in
          remove)  [[ "$k" == "$a" && "$k" != "#"* ]] && { hit=1; continue; } ;;
          replace) if [[ "$k" == "$a" && "$k" != "#"* ]]; then hit=1; line="$b$cr"; fi ;;
          add)     [[ "$k" == "$a" ]] && hit=1 ;;
          drop-id) [[ "$k" == *"|"* && "${k%%|*}" == "$a" ]] && { hit=1; continue; } ;;
        esac
        printf '%s' "$line" || { bad=1; break; }
        if (( nl )); then printf '\n' || { bad=1; break; }; fi
        last_nl=$nl
      done < "$file"; } > "$out" || bad=1
  fi
  if [[ "$op" == add && "$hit" == 0 ]]; then
    hit=1
    { { (( last_nl )) || printf '\n'; } && printf '%s\n' "$a"; } >> "$out" || bad=1
  elif [[ "$op" == add ]]; then
    hit=0
  fi
  if (( bad )); then
    printf 'ERROR: cannot read %s, or write its new content beside it; it is left as it was.\n' "$file" >&2
    rm -f -- "$out" 2>/dev/null || true
    return 1
  fi
  if (( hit )); then
    _prj_rewrite "$file" "$out" || { rm -f "$out"; return 1; }
  fi
  rm -f "$out"
}

prj_conf_remove()  { _prj_edit "$prj_conf" remove "$1"; }
prj_conf_replace() { _prj_edit "$prj_conf" replace "$1" "$2"; }
prj_conf_add()     { _prj_edit "$prj_conf" add "$1"; }

# prj_image_projects_drop <id>: the lines of image-projects.conf for that id.
prj_image_projects_drop() { _prj_edit "$image_projects_file" drop-id "$1"; }

# ── what a project is made of, read the way the launcher reads it ──

# _prj_strip <path>: without trailing slashes ("/" stays "/").
_prj_strip() {
  local p="$1"
  while [[ "$p" == */ && "$p" != / ]]; do p="${p%/}"; done
  printf '%s' "$p"
}

# _prj_phys <path>: its physical spelling — pwd -P of it where it is a directory,
# else of its nearest existing ancestor followed by the rest as given; the path
# as given when no ancestor can be entered. Records name physical paths
# (build.sh's image-projects.conf), and a launch directory or a project that is
# gone still has a parent to resolve.
_prj_phys() {
  local p rest="" up phys
  p="$(_prj_strip "$1")"
  if [[ -d "$p" ]] && phys="$(cd "$p" 2>/dev/null && pwd -P)"; then printf '%s' "$phys"; return 0; fi
  up="$p"
  while [[ "$up" == /*/* ]]; do
    rest="/${up##*/}$rest"; up="${up%/*}"
    if [[ -d "$up" ]] && phys="$(cd "$up" 2>/dev/null && pwd -P)"; then
      printf '%s%s' "${phys%/}" "$rest"; return 0
    fi
  done
  printf '%s' "$p"
}

# _prj_within <path> <dir>: <path> is <dir> or lies below it. "/" and "" contain
# nothing: a root of / would otherwise take every working copy there is.
_prj_within() {
  local p d
  p="$(_prj_strip "$1")"; d="$(_prj_strip "$2")"
  [[ -n "$d" && "$d" != / ]] || return 1
  [[ "$p" == "$d" || "$p" == "$d/"* ]]
}

# _prj_has_env <dot>: the project has launcher settings to read. Without either
# file nothing says which image or group it used (its .ai-containers was deleted
# by hand, or never had them).
_prj_has_env() { [[ -f "$1/sandbox.env" || -f "$1/sandbox.local.env" ]]; }

# prj_env <dot> <KEY> [default]: the value sandbox.sh would use for <KEY> in that
# project — sandbox.local.env over sandbox.env, as load_env_defaults() reads them,
# whatever this shell has set — or <default>. Their warnings are sandbox.sh's to
# print, not this listing's.
prj_env() {
  local dot="$1" key="$2" def="${3:-}"
  ( unset "$key"
    load_env_defaults "$dot/sandbox.local.env" local || true
    load_env_defaults "$dot/sandbox.env" || true
    printf '%s' "${!key:-$def}" ) 2>/dev/null || true
}

# prj_launch_env <dot> <KEY> [default]: the value that project's launcher reads
# for <KEY>, a key the launching shell may set as well: the shell's when it sets
# it (even empty), else prj_env's — or <default> for an empty one.
prj_launch_env() {
  if [[ -n "${_prj_shell["$2"]+x}" ]]; then printf '%s' "${_prj_shell["$2"]:-${3:-}}"; return 0; fi
  prj_env "$@"
}

# prj_owner: this home's ai-containers.owner id (ai_containers_owner_id()), or
# rc 1 where there is no key yet — no working copy carries this home's id then —
# without making one: asking must not write a key.
prj_owner() { ai_containers_owner_known; }

# prj_id <path>: the id build.sh gives the image it builds there
# (ai_containers_project_id() of the physical directory); for a path that is
# gone, of its physical spelling as far as it still exists (_prj_phys). rc 1,
# and no key made, where there is no key yet: no image here carries an id then,
# and asking must not write one.
prj_id() {
  [[ -e "$project_id_key_file" || -L "$project_id_key_file" ]] || return 1
  ai_containers_project_id "$(_prj_phys "$1")"
}

# _prj_only_dot <root>: <root> holds nothing but .ai-containers, so it is left
# empty once that goes.
_prj_only_dot() (
  shopt -s nullglob dotglob
  ents=("$1"/*)
  for e in ${ents[@]+"${ents[@]}"}; do
    [[ "${e##*/}" == .ai-containers ]] || exit 1
  done
  exit 0
)

# ── sets of copies (SANDBOX_COPIES) ──
# copies-lib.sh knows what a set is, who has one and what is unfinished in it.
# Here: which sets a project has, also one that is gone, and what rm, mv and gc
# do with them.

# _prj_sets_of <folder for the copies> <launcher directory, without links>: sets
# COPIES_PROJECT to the folder in it that says it belongs to that directory, which
# need not be there any more; rc 1 when there is none. It goes by _copies_read, as copies_project does.
_prj_sets_of() {
  local f
  for f in "$1"/*/; do
    f="${f%/}"
    [[ ! -L "$f" && ! -L "$f/.sets" ]] && _copies_read "$f/.sets/project" || continue
    if [[ "$_copies_text" == "$2" ]]; then COPIES_PROJECT="$f"; return 0; fi
  done
  return 1
}

# prj_sets_find <dot> [<dot with its settings>]: sets COPIES_PROJECT, the folder
# that holds the sets of the project whose launcher directory is <dot>, or was:
# one that is gone is known by the path that stands in the folder. rc 1 when it
# has none, 2 when that cannot be told, which is said. A folder for the copies
# that cannot be used, a link say, is nothing to a project without copies: one
# whose settings ask for none, and that has none behind it or in the default one.
prj_sets_find() {
  local dot="$1" phys dir named
  COPIES_PROJECT=""
  SANDBOX_COPIES_DIR="$(prj_launch_env "${2:-$dot}" SANDBOX_COPIES_DIR)"
  phys="$(_prj_phys "$dot")"
  if ! dir="$(copies_dir 2>/dev/null)"; then
    named="${SANDBOX_COPIES_DIR/#\~/$HOME}"
    if [[ "$(prj_env "${2:-$dot}" SANDBOX_COPIES off)" == off ]] && ! _prj_sets_of "$HOME/ai-containers-copies" "$phys" \
       && ! { [[ "$named" == /* ]] && _prj_sets_of "$named" "$phys"; }; then return 1; fi
    COPIES_PROJECT=""
    copies_dir >/dev/null || return 2
  fi
  [[ -d "$dir" ]] || return 1
  if [[ ! -r "$dir" || ! -x "$dir" ]]; then
    printf 'ERROR: the folder for the copies may not be read: %s\n' "$(_ac_term "$dir")" >&2
    return 2
  fi
  if [[ -d "$dot" ]]; then copies_project "$dot"; else _prj_sets_of "$dir" "$phys"; fi
}

# _prj_sets_unnamed <dot>: the folders, one a line, that have a name of that
# project's (copies_names) and sets in them, but do not say whose they are: no
# launch uses such a one, and nothing else would name it. After prj_sets_find.
_prj_sets_unnamed() {
  local dir name
  dir="$(copies_dir 2>/dev/null)" || return 0
  while IFS= read -r name; do
    [[ -d "$dir/$name/.sets" && ! -L "$dir/$name" ]] || continue
    if ! _copies_read "$dir/$name/.sets/project" || [[ "$_copies_text" != /* ]]; then printf '%s\n' "$dir/$name"; fi
  done < <(copies_names "$(_prj_phys "$1")")
}

# _prj_sets_containers [any]: the running containers that work in a set of
# COPIES_PROJECT, by their label, `<set>|<name>` a line. Another home on this
# docker has copies of its own under the same names, so its containers do not
# count, unless with any. rc 1 when docker could not list them.
_prj_sets_containers() {
  local out label owner name own
  local -a labels
  out="$(docker ps --filter label=ai-containers.copyset \
    --format '{{.Label "ai-containers.copyset"}}|{{.Label "ai-containers.owner"}}|{{.Names}}' 2>/dev/null)" || return 1
  own="$(prj_owner)" || own=""
  while IFS='|' read -r label owner name; do
    [[ -n "$name" ]] && [[ -n "${1:-}" || -z "$owner" || -z "$own" || "$owner" == "$own" ]] || continue
    # Several sets, with a comma between them, where a launch without copies was given them.
    IFS=, read -r -a labels <<< "$label"
    for label in "${labels[@]}"; do
      [[ "${label%/*}" != "${COPIES_PROJECT##*/}" ]] || printf '%s|%s\n' "${label##*/}" "$name"
    done
  done <<< "$out"
}

# _prj_sets_look <removed|changed> <dot> [<dot with its settings>]: prj_sets_find,
# with no folder being fine; exit 1 when it cannot be told.
_prj_sets_look() {
  local rc=0
  prj_sets_find "${@:2}" || rc=$?
  (( rc == 2 )) || return 0
  printf '       So whether this project has sets of copies cannot be told; refusing. Nothing was %s.\n' "$1" >&2
  exit 1
}

# _prj_sets_until_exit: the sets that this run takes in COPIES_PROJECT from here on
# are let go when it ends, however it does: _prj_sets_release is then its EXIT
# trap, for each folder of _prj_sets_held. Not a child's that a fork left with it.
# Sets that mv had carried go back first, unless .ai-containers has followed them:
# as _prj_mv_interrupted does it, with no signal and no failed printf in its way.
_prj_sets_held=() _prj_sets_shell=""
_prj_sets_until_exit() { _prj_sets_held+=("$COPIES_PROJECT"); _prj_sets_shell="$BASHPID"; trap _prj_sets_release EXIT; }
_prj_sets_release() {
  [[ "$BASHPID" == "$_prj_sets_shell" ]] || return 0
  set +e; trap '' PIPE INT TERM HUP
  _prj_mv_has_landed || _prj_sets_back
  for COPIES_PROJECT in "${_prj_sets_held[@]}"; do copies_release; done
  [[ -z "$_prj_sets_tmp" ]] || rm -f -- "$_prj_sets_tmp"
}

# _prj_sets_take <removed|changed>: takes every set in COPIES_PROJECT, so that no
# launch gets one between the listing and what is done with it; exit 1 when
# somebody has one, naming both.
_prj_sets_listed=""
_prj_sets_take() {
  local n rc who
  local -a sets=()
  copies_sets; sets=("${COPIES_SETS[@]}")
  _prj_sets_listed="$COPIES_PROJECT|${sets[*]}"
  if (( ${#sets[@]} )); then _prj_sets_until_exit; fi
  for n in "${sets[@]}"; do
    rc=0; copies_hold "$n" || rc=$?
    case "$rc" in
      0) continue ;;
      1) who="$(copies_holder "$n")" || who="a launch"
         who="$(copies_is "$who")"
         case "$who" in
           'in use by a launch') who+=". End that first, or wait a moment" ;;
           'in use by '*) who+=". End that first" ;;
         esac
         printf 'ERROR: set %s of this project'"'"'s copies is %s; nothing was %s.\n' "$n" "$who" "$1" >&2 ;;
      *) printf '       Nothing was %s.\n' "$1" >&2 ;;
    esac
    exit 1
  done
}

# _prj_sets_again <removed|changed> <dot> [<dot with its settings>]: exit 1 when a
# launch has made a set since _prj_sets_take: it was not listed.
_prj_sets_again() {
  local -a sets=()
  _prj_sets_look "$@"
  copies_sets; sets=("${COPIES_SETS[@]}")
  [[ "$COPIES_PROJECT|${sets[*]}" != "$_prj_sets_listed" ]] || return 0
  _prj_sets_made "$1"
}
_prj_sets_made() {
  printf 'ERROR: a launch has made a set of copies since the listing. Run this again; nothing was %s.\n' "$1" >&2
  exit 1
}

# _prj_set_look <n>: looks at set <n> of COPIES_PROJECT, which this run has taken.
# _prj_set_text is then what a listing shows of it: its folder, its copies, what
# holds of it as a whole, and below that what copies_describe says. rc 1 unless
# all of it was read and nothing unfinished found. Its status is kept for
# _prj_sets_unchanged. In this shell, and through a file: copies_describe says
# once that it looks, and tries once to build the image it needs.
_prj_set_text="" _prj_sets_tmp=""
# _prj_set_elsewhere has what is said of its volumes in another Docker, or not on record, or nothing: only after a
# question that said so may what is on record of them go.
declare -A _prj_set_was=() _prj_set_elsewhere=()
# shellcheck disable=SC2178,SC2128  # there is a word in here, and a list in a function of copies-lib.sh
_prj_set_look() {
  local n="$1" rc=0 whole names=""
  [[ -n "$_prj_sets_tmp" ]] || { _prj_sets_tmp="$(mktemp)" && [[ -n "$_prj_sets_tmp" ]]; } \
    || { _prj_no_tmp file "the sets of copies cannot be looked at, and nothing was removed"; exit 1; }
  copies_describe "$n" > "$_prj_sets_tmp" || rc=$?
  _prj_set_was["$COPIES_PROJECT/$n"]="$rc"
  case "$rc" in
    0) whole="nothing unfinished" ;;
    1) whole="UNFINISHED WORK" ;;
    *) whole="NOT CHECKED, so it can hold work that is not listed" ;;
  esac
  names="$(copies_where "$n")"; _prj_set_elsewhere["$COPIES_PROJECT/$n"]="$(copies_elsewhere)"
  _prj_set_text="$(printf '  %-11s %s (%s) — %s\n' "set $n" "$(_ac_term "$COPIES_PROJECT/$n")" "$(_ac_term "${names:-empty}")" "$whole"
    sed 's/^/              /' "$_prj_sets_tmp"
    [[ -z "${_prj_set_elsewhere["$COPIES_PROJECT/$n"]}" ]] || sed 's/^/              /' <<< "${_prj_set_elsewhere["$COPIES_PROJECT/$n"]}")"
  (( rc == 0 ))
}
# _prj_sets_unchanged <n>...: after the question, before anything goes: exit 1 when
# one of those sets is not as _prj_set_look found it, which is said: somebody can
# have written into it on this machine.
_prj_sets_unchanged() {
  local n
  for n in "$@"; do copies_unchanged "$n" "${_prj_set_was["$COPIES_PROJECT/$n"]}" || exit 1; done
}

# _prj_sets_drop <n>...: removes those sets of COPIES_PROJECT, which this run has
# taken, then the folder once no set is left; it stays when it holds anything
# else. Each is asked once more right before it goes, since removing the ones
# before it can take a while. rc 1 when one has changed or could not be removed:
# that and those after it stay, and what is gone and what is not is said.
_prj_sets_drop() {
  local n gone="" rc=0 left
  for n in "$@"; do
    # copies_unchanged says that nothing is removed, which holds no longer.
    if ! copies_unchanged "$n" "${_prj_set_was["$COPIES_PROJECT/$n"]}" 2>/dev/null; then
      if [[ -n "$COPIES_UNTOLD" ]]; then printf 'ERROR: whether set %s has changed since it was listed cannot be told, so it stays: %s.\n' "$n" "$COPIES_UNTOLD" >&2
      else printf 'ERROR: set %s has changed since it was listed, and stays.%s Look at it, and run this again.\n' "$n" "${COPIES_CHANGED:+ New or changed: $(_ac_q "$COPIES_CHANGED").}" >&2; fi
      rc=1
    elif ! copies_drop "$n" ${_prj_set_elsewhere["$COPIES_PROJECT/$n"]:+--elsewhere}; then rc=1; fi
    (( rc == 0 )) || break
    gone+="${gone:+ }$n"; printf 'Removed set %s of the copies.\n' "$n"
  done
  copies_sets
  if (( rc )); then
    printf '       Sets of copies removed: %s. Still there: %s.\n' "${gone:-none}" "${COPIES_SETS[*]}" >&2
    return 1
  fi
  (( ${#COPIES_SETS[@]} == 0 )) || return 0
  # With .sets go the records of whatever set there is, so not by that list alone: the folder is
  # asked, and what find says counts with the last line only.
  left="$(find "${COPIES_PROJECT:?}" "$COPIES_PROJECT/.sets" -mindepth 1 -maxdepth 1 -name '[1-9]*' ! -name '*[!0-9]*' -print 2>/dev/null && echo END)" || left=""
  if [[ "$left" != END ]]; then
    printf 'ERROR: whether a set is left in %s cannot be told, so that folder stays.\n' "$(_ac_term "$COPIES_PROJECT")" >&2
    return 1
  fi
  rm -rf -- "${COPIES_PROJECT:?}/.sets"
  rm -f -- "${COPIES_PROJECT:?}/.DS_Store"
  if rmdir -- "$COPIES_PROJECT" 2>/dev/null; then printf 'Removed %s.\n' "$(_ac_term "$COPIES_PROJECT")"
  else printf 'NOTE: %s holds more than sets of copies, and is kept.\n' "$(_ac_term "$COPIES_PROJECT")" >&2; fi
}

# _prj_sets_have <dir>: a set of COPIES_PROJECT holds a copy of that repository.
_prj_sets_have() {
  local n i phys
  local -a sets=() repos=()
  phys="$(_prj_phys "$1")"
  copies_sets; sets=("${COPIES_SETS[@]}")
  for n in "${sets[@]}"; do
    copies_repos "$n"; repos=("${COPIES_REPOS[@]}")    # name, original, name, original, …
    for (( i = 1; i < ${#repos[@]}; i += 2 )); do
      # @<repository>, of a copy in a volume, is no path.
      if [[ "${repos[i]}" == "$phys" || ( "${repos[i]}" == /* && "${repos[i]}" -ef "$1" ) ]]; then return 0; fi
    done
  done
  return 1
}

# prj_running <root>: the running containers of that project, one name per line:
# those that bind-mount its .ai-containers or anything under it (a launch from
# runme.sh mounts its output directories there, and its launcher read-only), in
# either spelling of the path, those whose image is its IMAGE_NAME, those made
# from an image that was built for this project, whatever its name is now, and
# those whose label says that they work in one of its sets of copies, which is
# then named behind them. In `open` mode a container that works in a copy, or in
# a project whose setup lies in a folder of its own, has no mount of
# .ai-containers; and once the image was built again, its name leads to the new
# one, while a container keeps the labels of the one it was made from (bugs
# review PRJ-36). rc 0 when it named any, 1 when none runs, 2 when docker could
# not list them: that is never read as "none". With no settings to read, not by
# the image's name: the default one is no evidence that a container is this
# project's.
prj_running() {
  local dot phys name src names n id
  local -A seen=()
  dot="$(_prj_strip "$1")/.ai-containers"
  phys="$(_prj_phys "$dot")"
  names="$(docker ps --format '{{.Names}}' 2>/dev/null)" || return 2
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    # One that stopped since the listing has no mounts to read, and is not running.
    while IFS= read -r src; do
      if [[ -n "$src" ]] && { _prj_within "$src" "$dot" || _prj_within "$src" "$phys"; }; then
        seen["$name"]=1; break
      fi
    done < <(docker inspect --format '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' "$name" 2>/dev/null || true)
  done <<< "$names"
  if _prj_has_env "$dot"; then
    names="$(docker ps --filter "ancestor=$(prj_env "$dot" IMAGE_NAME ai-sandbox)" --format '{{.Names}}' 2>/dev/null)" || return 2
    while IFS= read -r name; do
      if [[ -n "$name" ]]; then seen["$name"]=1; fi
    done <<< "$names"
  fi
  if id="$(prj_id "$dot")"; then
    names="$(docker ps --filter "label=ai-containers.project=$id" --format '{{.Names}}' 2>/dev/null)" || return 2
    while IFS= read -r name; do
      if [[ -n "$name" ]]; then seen["$name"]=1; fi
    done <<< "$names"
  fi
  if prj_sets_find "$dot" 2>/dev/null; then
    names="$(_prj_sets_containers)" || return 2
    while IFS='|' read -r n name; do
      if [[ -n "$name" ]]; then unset "seen[$name]"; seen["$name (set $n)"]=1; fi
    done <<< "$names"
  fi
  (( ${#seen[@]} )) || return 1
  printf '%s\n' "${!seen[@]}" | LC_ALL=C sort
}

# _prj_refuse_running <when> <root> <removed|changed>: exit 1, naming them,
# while a container of the project at <root> runs, or when docker cannot tell;
# saying nothing was removed (rm) or changed (mv).
_prj_refuse_running() {
  local running rc=0
  running="$(prj_running "$2")" || rc=$?
  case "$rc" in
    1) return 0 ;;
    0) printf 'ERROR: a container of this project is running%s: %s. Stop it first; nothing was %s.\n' \
         "$1" "$(_ac_term "$(printf '%s' "$running" | tr '\n' ' ' | sed 's/ $//')")" "$3" >&2 ;;
    *) printf 'ERROR: docker could not list the running containers, so whether one of this project runs\n' >&2
       printf '       cannot be told; refusing. Nothing was %s.\n' "$3" >&2 ;;
  esac
  exit 1
}

# _prj_prefix_check <dot> <command> <argument>...: exit 1 when the
# project's launcher names its repo volumes under another REPO_VOLUME_PREFIX
# than this run does — its sandbox.local.env sets one, or this engine's does, and
# the shell none — saying how to run again: its working copies are then not the
# ones this run would find, or name.
_prj_prefix_check() {
  local want from="from its sandbox.local.env" w line=""
  [[ -z "${_prj_shell[REPO_VOLUME_PREFIX]+x}" ]] || return 0
  want="$(prj_env "$1" REPO_VOLUME_PREFIX)"
  if [[ -z "$want" ]]; then want=ai-containers; from="the default"; fi
  [[ "$(sanitize_volume_token "$want")" != "$repo_volume_prefix" ]] || return 0
  printf 'ERROR: %s names its repo volumes under REPO_VOLUME_PREFIX=%s (%s), and this run\n' \
    "$(_ac_term "$1")" "$(_ac_term "$want")" "$from" >&2
  printf '       looks for working copies under %s; refusing. Run it as\n' "$(_ac_term "$repo_volume_prefix")" >&2
  for w in "${@:2}"; do line+=" $(_prj_q "$w")"; done
  printf '         REPO_VOLUME_PREFIX=%s ./project.sh%s\n' "$(_prj_q "$want")" "$line" >&2
  printf '       Nothing was changed.\n' >&2
  exit 1
}

# prj_workcopies <root>: the :rwcopy working copies launched from that project —
# those whose ai-containers.launch-dir is its root or lies under it, either
# spelling of either path, but not under a deeper registered project, whose
# copies they are — one a line, `<volume>|<why it is not this project's>`, the
# why empty for this project's own. Not this project's: a copy another home made
# (its ai-containers.owner is not this home's: Docker Desktop shares one daemon
# between WSL distros, and users can share one; the same user name gives the
# same paths), and one launched from a directory that holds a launcher of its
# own (sandbox.sh and sandbox-common.sh) other than this project's .ai-containers:
# a project nested here that this checkout's projects.conf does not list
# (another checkout's, or none's). A copy with no owner label, made before there
# was one, counts by its launch dir alone.
prj_workcopies() {
  local root wc ldir r rp f g deeper own o dotp
  local -a forms=() deep=() lforms=()
  root="$(_prj_strip "$1")"
  forms=("$root" "$(_prj_phys "$root")")
  dotp="$(_prj_phys "$root/.ai-containers")"
  own="$(prj_owner)" || own=""
  # Registered projects inside this one. The same directory registered under
  # another spelling is this one, not a deeper one.
  while LC_ALL=C IFS= read -r r; do
    r="$(_prj_strip "$r")"; rp="$(_prj_phys "$r")"
    [[ "$rp" != "${forms[1]}" ]] || continue
    for f in "$r" "$rp"; do
      for g in "${forms[@]}"; do
        if [[ "$f" != "$g" ]] && _prj_within "$f" "$g"; then deep+=("$r" "$rp"); break 2; fi
      done
    done
  done < <(prj_roots)
  [[ -n "$_vl_loaded" ]] || docker_volume_labels_load
  while IFS= read -r wc; do
    [[ -n "$wc" ]] || continue
    ldir="$(docker_volume_label "$wc" 'ai-containers.launch-dir')"
    [[ -n "$ldir" ]] || continue
    # shellcheck disable=SC2034  # read through a nameref by _prj_within_any
    lforms=("$ldir" "$(_prj_phys "$ldir")")
    _prj_within_any lforms forms || continue
    deeper=0
    if (( ${#deep[@]} )) && _prj_within_any lforms deep; then deeper=1; fi
    (( ! deeper )) || continue
    o="$(docker_volume_label "$wc" 'ai-containers.owner')"
    if [[ -n "$o" && "$o" != "$own" ]]; then
      printf '%s|made by another home or user on this docker\n' "$wc"
    elif [[ -d "$ldir" && -e "$ldir/sandbox.sh" && -e "$ldir/sandbox-common.sh" ]] \
         && [[ "${lforms[1]}" != "$dotp" ]]; then
      printf '%s|launched from %s, which holds a launcher of its own\n' "$wc" "$(_ac_term "$ldir")"
    else
      printf '%s|\n' "$wc"
    fi
  done < <(repo_workcopy_volumes)
  return 0
}

# _prj_within_any <paths-array> <dirs-array>: one of the paths lies within one of
# the dirs.
_prj_within_any() {
  local -n _pw_p="$1" _pw_d="$2"
  local p d
  for p in "${_pw_p[@]}"; do
    for d in "${_pw_d[@]}"; do
      if _prj_within "$p" "$d"; then return 0; fi
    done
  done
  return 1
}

# prj_seed_ready: resolve the seed helper image (ensure_seed_image(), which may
# build it) once, in this shell, so the per-copy inspections reuse it and its
# seed_selinux_opt. ensure_seed_image exits when the image cannot be had; run in
# a command substitution, that is _prj_seed_state=failed — the copies are then
# not checked — never the end of the command.
_prj_seed_state=""
prj_seed_ready() {
  local opt
  [[ -z "$_prj_seed_state" ]] || return 0
  if opt="$(ensure_seed_image; printf '%s' "$seed_selinux_opt")"; then
    seed_selinux_opt="$opt"; _prj_seed_state=ok
  else
    _prj_seed_state=failed
  fi
  return 0
}

# prj_copy_risk <vol>: one line saying what removing that working copy would
# lose; rc 1 when it may lose something or could not be checked, 0 when nothing
# is at risk. Checked by repo-git-reset.sh's read-only inspect pass, as
# `repo.sh reset` does, against the URL its base volume records — never by git on
# the copy's own .git. Not being able to check is never read as safe, and what
# an inspection cut short had already reported is still said.
prj_copy_risk() {
  local vol="$1" repo base type recs line kind rest br unpushed tname tkept ton
  local ended="" stale="" wt_got="" i out="" known=""
  local -a items=() held=()
  repo="$(docker_volume_label "$vol" 'ai-containers.repo')"
  if [[ -z "$repo" ]]; then
    printf 'NOT CHECKED: it carries no ai-containers.repo label\n'; return 1
  fi
  base="$(repo_volume_name "$repo")"
  if ! docker_volume_present "$base"; then
    printf 'NOT CHECKED: its base volume %s is gone, and with it the remote to compare with\n' "$(_ac_term "$base")"; return 1
  fi
  # Under a nested REPO_VOLUME_PREFIX two repos' base volumes share a name
  # (REPO-11): another repo's URL is never the one to compare with.
  if [[ "$(docker_volume_label "$base" 'ai-containers.repo')" != "$repo" ]]; then
    printf 'NOT CHECKED: %s is not labelled as repo %s'"'"'s base volume\n' "$(_ac_term "$base")" "$(_ac_term "$repo")"; return 1
  fi
  type="$(docker_volume_label "$base" 'ai-containers.type')"
  if [[ "$type" == path ]]; then
    printf 'NOT CHECKED: a copy of a path repo, which has no remote to compare with\n'; return 1
  fi
  if [[ "$type" != git ]]; then
    printf 'NOT CHECKED: its base volume records no repo type\n'; return 1
  fi
  prj_seed_ready
  if [[ "$_prj_seed_state" != ok ]]; then
    printf 'NOT CHECKED: the seed helper image (%s) could not be had\n' "$(_ac_term "$seed_image")"; return 1
  fi
  recs="$(inspect_git "$vol")" || true
  # items: everything at risk; held: what is at risk whatever the rest says, kept
  # for a line that ends up "not checked".
  while IFS= read -r line; do
    kind="${line%%|*}"; rest="${line#*|}"
    case "$kind" in
      STALE) stale="$rest" ;;
      BRANCH)
        br="${rest%%|*}"; rest="${rest#*|}"; unpushed="${rest%%|*}"
        if [[ ! "$unpushed" =~ ^[0-9]+$ ]]; then items+=("$br: unpushed count unknown")
        elif (( 10#$unpushed > 0 )); then
          items+=("$br: $unpushed unpushed commit(s)"); held+=("$br: $unpushed unpushed commit(s)")
        fi ;;
      STASH) items+=("a stash (${rest} entr(y/ies))"); held+=("a stash (${rest} entr(y/ies))") ;;
      TAG)
        # At risk as `repo.sh reset` counts it (collect_inspections()): unless the
        # remote has the tag (yes) or another on its commit (same), or keeps the
        # commit it marks.
        tname="${rest%%|*}"; rest="${rest#*|}"; tkept="${rest%%|*}"; ton="${rest#*|}"
        if [[ "$tkept" != yes && "$tkept" != same && "$ton" != yes ]]; then
          items+=("tag $tname: its commit may be on no remote branch or tag")
        fi ;;
      NESTED) items+=("$rest: a git repository inside the checkout"); held+=("$rest: a git repository inside the checkout") ;;
      NESTED-MORE) items+=("$rest more git repositories inside the checkout"); held+=("$rest more git repositories inside the checkout") ;;
      # Lost with the copy as with a reset: commits made on a detached HEAD, and a
      # submodule's repository in .git/modules (bugs review REPO-21, REPO-20).
      DETACHED)
        if [[ ! "$rest" =~ ^[0-9]+$ ]]; then items+=("a detached HEAD: unpushed count unknown")
        elif (( 10#$rest > 0 )); then
          items+=("a detached HEAD: $rest unpushed commit(s)"); held+=("a detached HEAD: $rest unpushed commit(s)")
        fi ;;
      MODULE) items+=(".git/modules/$rest: a submodule's repository"); held+=(".git/modules/$rest: a submodule's repository") ;;
      MODULE-MORE) items+=("$rest more submodule repositories in .git/modules"); held+=("$rest more submodule repositories in .git/modules") ;;
      # A ref outside branches and tags, and a linked worktree's detached HEAD,
      # go with the copy too, and their commits with them (bugs review REPO-33).
      REF|WTHEAD)
        br="${rest%%|*}"; unpushed="${rest#*|}"
        [[ "$kind" == REF ]] || br="linked worktree $br's detached HEAD"
        if [[ ! "$unpushed" =~ ^[0-9]+$ ]]; then items+=("$br: unpushed count unknown")
        elif (( 10#$unpushed > 0 )); then
          items+=("$br: $unpushed unpushed commit(s)"); held+=("$br: $unpushed unpushed commit(s)")
        fi ;;
      REF-MORE) items+=("$rest more refs outside branches, tags and remote-tracking refs"); held+=("$rest more refs outside branches, tags and remote-tracking refs") ;;
      WTHEAD-MORE) items+=("$rest more linked worktrees' detached HEADs"); held+=("$rest more linked worktrees' detached HEADs") ;;
      WORKTREE)
        wt_got=1
        case "$rest" in
          clean) ;;
          changed) items+=("uncommitted work in the checkout"); held+=("uncommitted work in the checkout") ;;
          *) items+=("uncommitted work unknown (the checkout could not be compared)")
             held+=("uncommitted work unknown (the checkout could not be compared)") ;;
        esac ;;
      END) ended=1 ;;
    esac
  done <<< "$recs"
  for i in ${held[@]+"${held[@]}"}; do known+="${known:+, }$i"; done
  [[ -z "$known" ]] || known=" — and it holds: $(_ac_term "$known")"
  if [[ -n "$stale" ]]; then
    printf 'NOT CHECKED: the remote could not be reached (%s)%s\n' "$(_ac_term "$stale")" "$known"; return 1
  fi
  if [[ -z "$ended" ]]; then
    printf 'NOT CHECKED: the inspection was cut short or did not run%s\n' "$known"; return 1
  fi
  [[ -n "$wt_got" ]] || items+=("uncommitted work unknown (the checkout could not be compared)")
  if (( ${#items[@]} )); then
    for i in "${items[@]}"; do out+="${out:+, }$i"; done
    printf 'AT RISK: %s\n' "$(_ac_term "$out")"; return 1
  fi
  printf 'nothing at risk: every branch pushed, no stash, the checkout clean\n'
  return 0
}

# _prj_copy_desc <volume>: a working copy as a listing names it — its volume, its
# repo and where it was launched from, each from a label, so through _ac_term.
_prj_copy_desc() {
  local repo ldir
  repo="$(docker_volume_label "$1" 'ai-containers.repo')"
  ldir="$(docker_volume_label "$1" 'ai-containers.launch-dir')"
  printf '%s (%s, launched from %s)' "$(_ac_term "$1")" "$(_ac_term "${repo:-?}")" "$(_ac_term "${ldir:-?}")"
}

# _prj_image_unknown <id> <image-projects.conf path>: the listing's image line
# for a project whose settings are gone, which named its image: what can still
# find that image, if anything — its image-projects.conf line, which rm and mv
# keep while an image carries the id and gc then reads; else its label.
_prj_image_unknown() {
  if [[ -n "$2" ]]; then
    printf '  image       (unknown — no sandbox.env; ./project.sh gc removes the image image-projects.conf\n'
    printf '              names for it, whose line stays until no image carries its id)\n'
  elif [[ -n "$1" ]]; then
    printf '  image       (unknown — no sandbox.env, and image-projects.conf names none; any that is left\n'
    printf '              is listed by docker images --filter label=ai-containers.project=%s)\n' "$1"
  else
    printf '  image       (unknown — no sandbox.env, and no project id to find it by)\n'
  fi
}

# _prj_image_why <image> <id>: why that image is not this project's to remove,
# rc 1; nothing and rc 0 when its ai-containers.project label is <id>.
_prj_image_why() {
  local img="$1" id="$2" labels proj
  if ! labels="$(docker image inspect --format '{{json .Config.Labels}}' "$img" 2>/dev/null)"; then
    printf 'no image has that name'; return 1
  fi
  # Keys, not text: a key follows an unescaped { or , (ai_containers_retag_check()).
  if [[ "$labels" != *'{"ai-containers.'* && "$labels" != *',"ai-containers.'* ]]; then
    printf 'it carries no ai-containers labels, so this tool did not build it'; return 1
  fi
  proj="$(docker image inspect --format '{{index .Config.Labels "ai-containers.project"}}' "$img" 2>/dev/null)" || proj=""
  if [[ -z "$proj" || "$proj" == "<no value>" ]]; then
    printf 'it records no project (built before images did)'; return 1
  fi
  if [[ -z "$id" ]]; then
    printf "this project's id cannot be computed"; return 1
  fi
  if [[ "$proj" != "$id" ]]; then
    printf "it was built for another project"; return 1
  fi
  return 0
}

# prj_image_remove <image> <id>: remove the image the narrow way
# remove_replaced_image() does — `docker rmi` without --force, so one a container
# still references survives — and only when its ai-containers.project label is
# <id>: IMAGE_NAME is portable, and may name a base image or another project's.
# Says what it did or why not, and sets PRJ_IMAGE_REMOVED=1 when it removed it;
# never fails the caller.
PRJ_IMAGE_REMOVED=0
prj_image_remove() {
  local img="$1" id="$2" why err
  PRJ_IMAGE_REMOVED=0
  if ! why="$(_prj_image_why "$img" "$id")"; then
    printf 'Image %s not removed: %s.\n' "$(_ac_term "$img")" "$why"
    return 0
  fi
  if err="$(docker rmi "$img" 2>&1 >/dev/null)"; then
    PRJ_IMAGE_REMOVED=1
    printf 'Removed the image %s.\n' "$(_ac_term "$img")"
  else
    printf 'NOTE: could not remove the image %s (docker said: %s); ./project.sh gc removes it later.\n' \
      "$(_ac_term "$img")" "$(_ac_term "$err")" >&2
  fi
  return 0
}

# _prj_shared <dot>: the group and the repo volumes a project uses, as the
# launcher resolves them: `group <g>`, then `repo <r>` for each REPOS entry and
# each @name a pointer or the working dir names.
_prj_shared() {
  local dot="$1" e v
  local -a list=()
  printf 'group %s\n' "$(prj_env "$dot" AI_CONTAINER_GROUP default)"
  read -r -d '' -a list < <(prj_env "$dot" REPOS) || true
  for e in ${list[@]+"${list[@]}"}; do printf 'repo %s\n' "${e%%:*}"; done
  # SPECS_PATH takes no :ro/:rw suffix (sandbox.sh: parse_pointer_spec()).
  v="$(prj_env "$dot" SPECS_PATH)"; if [[ "$v" == @?* ]]; then printf 'repo %s\n' "${v#@}"; fi
  for e in DOCS_PATH ARCHITECTURE_REPO_PATH; do
    v="$(prj_env "$dot" "$e")"; v="${v%:ro}"; v="${v%:rw}"
    if [[ "$v" == @?* ]]; then printf 'repo %s\n' "${v#@}"; fi
  done
  v="$(prj_env "$dot" SANDBOX_WORKDIR)"; if [[ "$v" == @?* ]]; then printf 'repo %s\n' "${v#@}"; fi
  return 0
}

# prj_unused_shared <root>: for the group and each repo volume that project uses,
# a NOTE when no other project in this checkout's projects.conf uses it — which
# says nothing of another checkout's projects, or of a launch from no project —
# naming the command that removes it; never for the default group, which holds
# the credentials every launch with no group of its own uses. Nothing is
# removed here: groups are group.sh's, repos repo.sh's. A registered project
# whose .ai-containers is gone uses nothing; one whose settings cannot be read at
# all is said to use nothing either way.
prj_unused_shared() {
  local root rootp dot r what name
  local -A used=()
  root="$(_prj_strip "$1")"; dot="$root/.ai-containers"; rootp="$(_prj_phys "$root")"
  _prj_has_env "$dot" || return 0
  while LC_ALL=C IFS= read -r r; do
    r="$(_prj_strip "$r")"
    # This project under another spelling is not another project.
    [[ "$(_prj_phys "$r")" != "$rootp" ]] || continue
    [[ -d "$r/.ai-containers" ]] || continue
    while LC_ALL=C IFS= read -r what; do used["$what"]=1; done < <(_prj_shared "$r/.ai-containers")
  done < <(prj_roots)
  while LC_ALL=C IFS= read -r what; do
    [[ -z "${used["$what"]+x}" ]] || continue
    # The names come from the project's files, which the agent can write.
    name="$(_ac_term "${what#* }")"
    case "$what" in
      "group default")
        printf 'NOTE: group default is used by no other project in this checkout'"'"'s projects.conf; it is the\n'
        printf '      group of every launch that names none, so keep it.\n' ;;
      group\ *) printf 'NOTE: group %s is used by no other project in this checkout'"'"'s projects.conf; remove it with ./group.sh rm %s\n' "$name" "$(_prj_q "${what#* }")" ;;
      repo\ *)  printf 'NOTE: repo %s is used by no other project in this checkout'"'"'s projects.conf; remove it with ./repo.sh rm %s\n' "$name" "$(_prj_q "${what#* }")" ;;
    esac
    used["$what"]=1
  done < <(_prj_shared "$dot")
  return 0
}

# _prj_ip_path <id>: the path image-projects.conf records for that id; nothing
# when there is no id, no file to read or no such line.
_prj_ip_path() {
  local line
  [[ -n "$1" && -f "$image_projects_file" && -r "$image_projects_file" ]] || return 0
  while LC_ALL=C IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "${line%%|*}" == "$1" ]]; then printf '%s' "${line#*|}"; return 0; fi
  done < "$image_projects_file"
  return 0
}

# _prj_ip_drop <id> <recorded path>: drop that id's image-projects.conf lines once
# no image carries the id — another project's build, or gc, still needs the line
# to name an image that does — saying which. rc 1 when the file cannot be
# rewritten; the caller says how to finish.
_prj_ip_drop() {
  local carriers
  if ! carriers="$(docker images -q --filter "label=ai-containers.project=$1" 2>/dev/null)"; then
    printf 'NOTE: docker could not list images, so its image-projects.conf line is kept; ./project.sh gc drops it later.\n' >&2
  elif [[ -n "$carriers" ]]; then
    printf 'NOTE: an image still carries this project'"'"'s id, so its image-projects.conf line is kept; ./project.sh gc drops it later.\n' >&2
  elif ! prj_image_projects_drop "$1"; then
    printf 'ERROR: could not drop its line from %s.\n' "$image_projects_file" >&2
    return 1
  else
    printf 'Removed %s from image-projects.conf.\n' "$(_ac_term "$2")"
  fi
  return 0
}

# _prj_settings_record <id> [<new id> <checksum> <new dot>]: what launches noted of the settings of
# the project with that id (sandbox-common.sh: `settings_changed_say()`) goes, or belongs to the
# new place. Without it the next launch notes them anew and says nothing, so never an error.
#   mv writes to sandbox.local.env, which the next start is not to name for that. So its checksum
# is noted anew, but only where the file was the noted one (<checksum>) before mv wrote to it:
# somebody else's change is still to be said.
_prj_settings_record() {
  local f="$settings_dir/${1#sha256:}" tmp="" now=""
  [[ -n "$1" && ! -L "$settings_dir" && -f "$f" && ! -L "$f" ]] || return 0
  if [[ -n "${2:-}" ]]; then
    now="$(settings_local_sum "$4")"
    { tmp="$(mktemp "$settings_dir/.new.XXXXXX")" && [[ -n "$tmp" ]] \
      && LC_ALL=C awk -v was="sandbox.local.env|sum|${3:-}" -v now="sandbox.local.env|sum|$now" '$0 == was { print now; next } { print }' "$f" > "$tmp" \
      && mv -f -- "$tmp" "$settings_dir/${2#sha256:}"; } 2>/dev/null || { [[ -z "$tmp" ]] || rm -f -- "$tmp"; }
  fi
  rm -f -- "$f" 2>/dev/null || true
}

# _prj_guard <root> <label> <verb> [registered]: exit 1, saying why, unless
# <root>/.ai-containers is one this tool may <verb> (remove, move): <root> an
# absolute path that is not /; its .ai-containers neither ~/.ai-containers nor in
# it or around it — a project registered at $HOME, or at a link to it, has that
# one, which holds every group, the project-id key and every registry — nor
# holding this engine; and, where it exists, a directory, not a link, which would
# carry the <verb> wherever it points (as sync-to-projects.sh refuses one: the
# agent may have chosen where). <label> names <root>; with registered, the
# messages say where its line is to fix. For rm's root, and for both of mv's.
_prj_guard() {
  local root="$1" label="$2" verb="$3" reg="${4:-}" dot t_root t_dot dot_p acr_p eng_p
  dot="${root%/}/.ai-containers"
  t_root="$(_ac_term "$root")"; t_dot="$(_ac_term "$dot")"
  # projects.conf is edited by hand too: a line that is not an absolute path, or
  # is the root directory, names nothing this tool may take apart.
  if [[ "$root" != /* || "$(_prj_strip "$root")" == / || "$(_prj_phys "$root")" == / ]]; then
    printf 'ERROR: %s "%s" is not an absolute path to a project directory; refusing.\n' "$label" "$t_root" >&2
    if [[ -n "$reg" ]]; then printf '       Fix or remove its line in %s.\n' "$prj_conf" >&2; fi
    exit 1
  fi
  dot_p="$(_prj_phys "$dot")"; acr_p="$(_prj_phys "$ai_containers_root")"; eng_p="$(_prj_phys "$_here")"
  if _prj_within "$dot_p" "$acr_p" || _prj_within "$acr_p" "$dot_p"; then
    printf 'ERROR: %s is, holds or lies in %s, where every group, the project-id key\n' "$t_dot" "$(_ac_term "$ai_containers_root")" >&2
    if [[ -n "$reg" ]]; then
      printf '       and the registries live; refusing. Remove its line from %s by hand.\n' "$prj_conf" >&2
    else
      printf '       and the registries live; refusing.\n' >&2
    fi
    exit 1
  fi
  if _prj_within "$eng_p" "$dot_p"; then
    printf 'ERROR: %s holds this engine (%s); refusing to %s it.\n' "$t_dot" "$(_ac_term "$_here")" "$verb" >&2
    exit 1
  fi
  if [[ -L "$dot" ]] || { [[ -e "$dot" ]] && [[ ! -d "$dot" ]]; }; then
    printf 'ERROR: %s is a link or not a directory; refusing to %s anything through it.\n' "$t_dot" "$verb" >&2
    exit 1
  fi
}

# cmd_rm <project> [--yes]: remove a project's setup — its working copies, its
# sets of copies, its image, its .ai-containers, its records — after listing all
# of it and what each working copy and each set would lose. --yes is no answer
# for unfinished work in a set: then nothing is removed. Ordered so that a
# failure part-way leaves the projects.conf line (a re-run finds the project and
# finishes) until nothing else is left to point at.
cmd_rm() {
  local arg="" assume_yes=0 a
  for a in "$@"; do
    case "$a" in
      --yes|-y) assume_yes=1 ;;
      -*) printf 'ERROR: unknown flag %s\n' "$(_ac_term "$a")" >&2; exit 1 ;;
      *) if [[ -n "$arg" ]]; then printf 'ERROR: unexpected argument %s\n' "$(_ac_term "$a")" >&2; exit 1; fi; arg="$a" ;;
    esac
  done
  [[ -n "$arg" ]] || { printf 'ERROR: usage: ./project.sh rm <project> [--yes]\n' >&2; exit 1; }
  prj_resolve "$arg"
  # Printed through _ac_term: projects.conf is a file anyone may have edited.
  # A path in a command printed to be pasted, quoted (_prj_q).
  local t_root t_dot q_root
  t_root="$(_ac_term "$PRJ_ROOT")"; t_dot="$(_ac_term "$PRJ_DOT")"; q_root="$(_prj_q "$PRJ_ROOT")"
  _prj_guard "$PRJ_ROOT" "the registered root" remove registered
  _prj_prefix_check "$PRJ_DOT" rm "$PRJ_ROOT"
  if ! docker volume ls --quiet >/dev/null 2>&1; then
    printf 'ERROR: docker cannot be reached, so neither the project'"'"'s running containers nor its working\n' >&2
    printf '       copies can be checked; refusing. Start docker and run this again.\n' >&2
    exit 1
  fi
  _prj_refuse_running "" "$PRJ_ROOT" removed
  _prj_sets_look removed "$PRJ_DOT"
  _prj_sets_take removed

  # What is there, and what removing it would lose — gathered before anything goes.
  # img stays empty when nothing says which image the project used.
  local img="" id why="" img_ok=0 ip_path=""
  id="$(prj_id "$PRJ_DOT")" || id=""
  if _prj_has_env "$PRJ_DOT"; then
    img="$(prj_env "$PRJ_DOT" IMAGE_NAME ai-sandbox)"
    if why="$(_prj_image_why "$img" "$id")"; then img_ok=1; fi
  fi
  ip_path="$(_prj_ip_path "$id")"
  docker_volume_labels_load
  local -a copies=() risks=() kept=()
  local wc risk at_risk=0 i line gone_why=""
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    wc="${line%%|*}"
    if [[ -n "${line#*|}" ]]; then kept+=("  working copy $(_prj_copy_desc "$wc") — kept: ${line#*|}")
    else copies+=("$wc"); fi
  done < <(prj_workcopies "$PRJ_ROOT")
  # Once for every copy; a seed image that cannot be had makes them "not checked".
  if (( ${#copies[@]} )); then prj_seed_ready; fi
  for i in "${!copies[@]}"; do
    if risk="$(prj_copy_risk "${copies[i]}")"; then :; else at_risk=$((at_risk + 1)); fi
    risks[i]="$risk"
  done
  local n text
  local -a sets=() set_texts=() sets_work=()
  while LC_ALL=C IFS= read -r line; do
    kept+=("  copies      $(_ac_term "$line") — kept: its file .sets/project does not say which project it belongs to")
  done < <(_prj_sets_unnamed "$PRJ_DOT")
  copies_sets; sets=("${COPIES_SETS[@]}")
  for n in "${sets[@]}"; do
    _prj_set_look "$n" || sets_work+=("$n")
    set_texts+=("$_prj_set_text")
  done
  local notes; notes="$(prj_unused_shared "$PRJ_ROOT")"
  # The root goes only if .ai-containers is all it holds now (a setup kept in a
  # directory of its own); a repository it was added to stays.
  local root rm_root=0
  root="$(_prj_strip "$PRJ_ROOT")"
  if [[ -d "$root" && ! -L "$root" ]] && _prj_only_dot "$root"; then rm_root=1; fi

  printf 'About to remove project %s:\n' "$t_root"
  if [[ -d "$PRJ_DOT" ]]; then printf '  directory   %s\n' "$t_dot"
  else
    # Gone, as far as this can tell: the drive it is on may only be unmounted,
    # and a project moved by hand looks the same. The user named it, so rm goes
    # on when told to; the listing says what that would cost.
    if gone_why="$(_prj_maybe_unmounted "$PRJ_DOT")"; then
      printf '  directory   %s (not there: %s)\n' "$t_dot" "$gone_why"
      printf '              If it is only out of reach, answer no and run this again once it is back.\n'
    else
      printf '  directory   %s (already gone)\n' "$t_dot"
    fi
    printf '              If %s was moved rather than deleted, answer no and run ./project.sh mv %s <new-dir>:\n' "$t_root" "$q_root"
    printf '              rm would remove its working copies, which mv carries to the new place.\n'
    if (( ${#sets[@]} )); then printf '              The same goes for its sets of copies.\n'; fi
  fi
  if (( rm_root )); then printf '  directory   %s (it holds nothing else)\n' "$(_ac_term "$root")"; fi
  printf '  registry    %s (projects.conf)\n' "$t_root"
  if [[ -n "$ip_path" ]]; then
    printf '  registry    %s (image-projects.conf, once no image carries its id)\n' "$(_ac_term "$ip_path")"
  fi
  if [[ -z "$img" ]]; then
    _prj_image_unknown "$id" "$ip_path"
  elif (( img_ok )); then
    printf '  image       %s\n' "$(_ac_term "$img")"
  else
    printf '  image       %s — kept: %s\n' "$(_ac_term "$img")" "$why"
  fi
  for i in "${!copies[@]}"; do
    printf '  working copy %s — %s\n' "$(_prj_copy_desc "${copies[i]}")" "${risks[i]}"
  done
  if (( at_risk )); then printf '%d working cop(y/ies) at risk or not checked.\n' "$at_risk"; fi
  if [[ -n "$COPIES_PROJECT" ]]; then
    text="its sets of copies"; if (( ! ${#sets[@]} )); then text="no set of copies is left in it"; fi
    printf '  copies      %s (%s)\n' "$(_ac_term "$COPIES_PROJECT")" "$text"
    for text in "${set_texts[@]}"; do printf '%s\n' "$text"; done
  fi
  if (( ${#sets_work[@]} )); then
    printf '%d set(s) of copies with unfinished work or not checked: %s.\n' "${#sets_work[@]}" "${sets_work[*]}"
  fi
  if (( ${#kept[@]} )); then printf 'Kept:\n'; printf '%s\n' "${kept[@]}"; fi

  if (( assume_yes && ${#sets_work[@]} )); then
    printf 'ERROR: --yes does not remove unfinished work, and set(s) %s of the copies hold some, or could\n' "${sets_work[*]}" >&2
    printf '       not be checked (see above). To be asked about them, run this without --yes:\n' >&2
    printf '         ./project.sh rm %s\n' "$q_root" >&2
    if [[ -d "$PRJ_DOT" ]]; then
      printf '       Or remove them first:\n         cd %s && ./copies.sh rm %s\n' "$(_prj_q "$PRJ_DOT")" "${sets_work[*]}" >&2
    fi
    printf '       Nothing was removed.\n' >&2
    exit 1
  fi
  if ! confirm "Remove all of the above?"; then
    printf 'Nothing was removed.\n' >&2
    exit 1
  fi
  # A launch during the question (runme.sh started in another terminal) would
  # find its setup gone under it.
  _prj_refuse_running " (it started after the listing)" "$PRJ_ROOT" removed
  _prj_sets_again removed "$PRJ_DOT"
  _prj_sets_unchanged "${sets[@]}"

  # 1. The working copies. A failure stops everything: the line stays, so a
  #    re-run finds the project and the copies it has left.
  for wc in ${copies[@]+"${copies[@]}"}; do
    if ! docker volume rm "$wc" >/dev/null; then
      printf 'ERROR: could not remove the working copy %s (in use?). Nothing else was removed;\n' "$(_ac_term "$wc")" >&2
      printf '       run ./project.sh rm %s again once it can be.\n' "$q_root" >&2
      exit 1
    fi
    printf 'Removed the working copy %s.\n' "$(_ac_term "$wc")"
  done
  #    The sets of copies, by the same rule.
  #    One that a launch has made meanwhile stops it too.
  if [[ -n "$COPIES_PROJECT" ]] && { ! _prj_sets_drop "${sets[@]}" || { copies_sets; (( ${#COPIES_SETS[@]} > 0 )); }; }; then
    printf 'ERROR: not every set of copies could be removed (see above), or a launch has made one meanwhile.\n' >&2
    printf '       The project is kept; run ./project.sh rm %s again once they can be.\n' "$q_root" >&2
    exit 1
  fi
  # 2. The image, only if the listing said it goes (prj_image_remove checks again).
  if (( img_ok )); then prj_image_remove "$img" "$id"; fi
  # 3. The directory. rm -rf removes a link it meets inside, never what it points
  #    to; one that has replaced the directory itself since it was checked stops it.
  if [[ -L "$PRJ_DOT" ]]; then
    printf 'ERROR: %s has become a link since it was checked; it is left alone, and so are its\n' "$t_dot" >&2
    printf '       registry lines.\n' >&2
    exit 1
  fi
  if [[ -e "$PRJ_DOT" ]]; then
    if ! rm -rf -- "$PRJ_DOT" || [[ -e "$PRJ_DOT" || -L "$PRJ_DOT" ]]; then
      printf 'ERROR: could not remove %s (see above). Its registry lines are kept;\n' "$t_dot" >&2
      printf '       fix what stopped it and run ./project.sh rm %s again.\n' "$q_root" >&2
      exit 1
    fi
    printf 'Removed %s.\n' "$t_dot"
  fi
  _prj_settings_record "$id"
  # 4. Its image-projects.conf line, once no image carries the id: another
  #    project's build, or gc, still needs the line to name an image that does.
  if [[ -n "$id" && -n "$ip_path" ]] && ! _prj_ip_drop "$id" "$ip_path"; then
    printf '       The projects.conf line is kept; run ./project.sh rm %s again.\n' "$q_root" >&2
    exit 1
  fi
  # 5. Its projects.conf line.
  prj_conf_remove "$PRJ_ROOT" || exit 1
  printf 'Removed %s from projects.conf.\n' "$t_root"
  # 6. The root, if it was listed: rmdir removes it only while it is empty.
  if (( rm_root )) && [[ -d "$root" && ! -L "$root" ]] && rmdir -- "$root" 2>/dev/null; then
    printf 'Removed the empty directory %s.\n' "$(_ac_term "$root")"
  fi
  if [[ -n "$notes" ]]; then printf '%s\n' "$notes"; fi
  printf 'OK: removed project %s.\n' "$t_root"
}

# ── mv: what moving a project needs ──

# _prj_registered <root>: <root> is a line of projects.conf, as prj_roots reads it.
_prj_registered() {
  local r
  while LC_ALL=C IFS= read -r r; do
    if [[ "$r" == "$1" ]]; then return 0; fi
  done < <(prj_roots)
  return 1
}

# _prj_registered_as <dir>: the projects.conf line that names <dir> — the same
# string without its trailing slashes, or the same physical directory — printed,
# rc 0; rc 1 when none does. So a directory registered under another spelling
# is not registered again.
_prj_registered_as() {
  local r d dp
  d="$(_prj_strip "$1")"; dp="$(_prj_phys "$d")"
  while LC_ALL=C IFS= read -r r; do
    if [[ "$(_prj_strip "$r")" == "$d" || "$(_prj_phys "$r")" == "$dp" ]]; then printf '%s' "$r"; return 0; fi
  done < <(prj_roots)
  return 1
}

# _prj_base <path>: its last component, trailing slashes aside, as basename gives
# it — the name the launcher mounts it under, /workspace/<name>.
_prj_base() { local p; p="$(_prj_strip "$1")"; printf '%s' "${p##*/}"; }

# _prj_logical <path>: project-files.sh: `proj_logical()`, which the wizard uses too.
_prj_logical() { proj_logical "$1"; }

# _prj_rebase <path> <from> <to>: where <path> is once <from> has moved to <to> —
# the same place under <to> — when it lies within <from>, either spelling of
# either; nothing when it does not.
_prj_rebase() {
  local p f
  for p in "$(_prj_strip "$1")" "$(_prj_phys "$1")"; do
    for f in "$(_prj_strip "$2")" "$(_prj_phys "$2")"; do
      if _prj_within "$p" "$f"; then printf '%s%s' "$(_prj_strip "$3")" "${p#"$f"}"; return 0; fi
    done
  done
  return 0
}

# Device of a path, through a link: GNU `stat -c` or BSD `stat -f`, the platform
# probed once on / as sandbox.sh: `_launcher_dev_ino()` probes it — never a
# fallback on failure, since GNU `stat -f` succeeds and reports the filesystem.
if stat -c '%d' / >/dev/null 2>&1; then _prj_stat_gnu=1; else _prj_stat_gnu=0; fi
_prj_dev() {
  local out
  if (( _prj_stat_gnu )); then out="$(stat -L -c '%d' "$1" 2>/dev/null)"; else out="$(stat -L -f '%d' "$1" 2>/dev/null)"; fi
  [[ "$out" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "$out"
}

# _prj_tree <dir>: what is under <dir>, one line an entry in C order: its kind,
# its path (%q), and a file's cksum or a link's target. Two trees with the same
# lines hold the same names, kinds, links and contents. rc 1 when any of it
# cannot be read.
_prj_tree() (
  cd -P -- "$1" 2>/dev/null || exit 1
  find . -print0 | while LC_ALL=C IFS= read -r -d '' p; do
    if [[ -L "$p" ]]; then t="$(readlink -n "$p" && printf .)" || exit 1; printf 'l %q %q\n' "$p" "${t%.}"
    elif [[ -d "$p" ]]; then printf 'd %q\n' "$p"
    elif [[ -f "$p" ]]; then t="$(cksum < "$p")" || exit 1; printf 'f %q %s\n' "$p" "$t"
    else printf 'o %q\n' "$p"; fi
  done | LC_ALL=C sort
)

# _prj_ino <path>: the inode of <path> itself, a link's own: `ls -di`, which both
# userlands have, as project-files.sh: `_proj_fd_is()` reads one.
_prj_ino() {
  local i
  read -r i _ < <(ls -di "$1" 2>/dev/null) || return 1
  [[ "$i" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "$i"
}

# _prj_mv_to <src dir> <dst>: rename it, with GNU mv's -T where mv takes it: a
# directory put at <dst> then fails the move (ENOTEMPTY), and so does a link
# (ENOTDIR), where a plain mv moves into either; the same hazard as in
# project-files.sh: `_proj_replace()`. Probed once, on a directory of its own.
# BSD mv has no -T; there _prj_landed, after the move, is what catches it.
_prj_mv_T=""
_prj_mv_to() {
  local d
  if [[ -z "$_prj_mv_T" ]]; then
    _prj_mv_T=0
    if d="$(mktemp -d)" && [[ -n "$d" ]]; then
      if mkdir "$d/a" && mv -T "$d/a" "$d/b" 2>/dev/null && [[ -d "$d/b" && ! -e "$d/a" ]]; then _prj_mv_T=1; fi
      rm -rf "$d"
    fi
  fi
  if (( _prj_mv_T )); then mv -T -- "$1" "$2"; else mv -- "$1" "$2"; fi
}

# _prj_landed <inode> <dst>: the directory with that inode is <dst> itself — a
# directory, not a link — not inside something put at <dst> before the move.
_prj_landed() { [[ -d "$2" && ! -L "$2" && "$(_prj_ino "$2")" == "$1" ]]; }

# _prj_where <inode> <path>...: the physical path, of each <path> and the
# .ai-containers in it (through a link), that is the directory with <inode>;
# nothing when none is.
_prj_where() {
  local ino="$1" p c
  shift
  for p in "$@"; do
    for c in "$p" "${p%/}/.ai-containers"; do
      if [[ -e "$c" && "$(_prj_ino "$c")" == "$ino" ]]; then _prj_phys "$c"; return 0; fi
    done
  done
  return 0
}

# _prj_move_dot <old .ai-containers> <new root>: move it to <new root>/.ai-containers,
# the agent's output directories with it. On one filesystem, a rename. Across
# filesystems, cp -a to a temp name in <new root> (named in _prj_mv_tmp while it
# is there, for cmd_mv's interrupt trap), the copy compared with the original
# (_prj_tree), renamed into place, and only then the original removed. Either
# rename must land the directory at <new root>/.ai-containers itself, by its
# inode (_prj_landed): one that went into something put there meanwhile is
# named, and nothing is recorded. rc 0 moved; 1 not moved there (what went
# elsewhere is named; a copy that differs or failed is removed; the original is
# kept unless it is what went elsewhere); 2 moved, but the original could not be
# removed entirely. AI_CONTAINERS_MV_COPY=1 is a test knob: the copy path on one
# filesystem too, which the hermetic suite has no other way to reach.
_prj_mv_tmp=""
_prj_move_dot() {
  local old="$1" root="$2" new od nd tmpd a b ino cino where
  new="${root%/}/.ai-containers"
  if [[ -e "$new" || -L "$new" || -L "$old" || ! -d "$old" ]] || ! ino="$(_prj_ino "$old")"; then
    printf 'ERROR: %s is no longer a directory, or %s exists now; nothing was moved.\n' "$(_ac_term "$old")" "$(_ac_term "$new")" >&2
    return 1
  fi
  # A rename on one device. Not covered: two mounts of one filesystem (a bind
  # mount) share a device number, rename(2) then fails EXDEV, and GNU mv falls
  # back to copying and deleting, unchecked.
  if [[ "${AI_CONTAINERS_MV_COPY:-}" != 1 ]] && od="$(_prj_dev "$old")" && nd="$(_prj_dev "$root")" && [[ "$od" == "$nd" ]]; then
    # Marked before the rename, as for a copy below: an interrupt right after it
    # finds the setup moved, by its inode (review of the PRJ-12 fix).
    _prj_mv_landed="$old" _prj_mv_cino="$ino"
    if _prj_mv_to "$old" "$new" && _prj_landed "$ino" "$new" && [[ ! -e "$old" && ! -L "$old" ]]; then return 0; fi
    _prj_mv_landed="" _prj_mv_cino=""
    where="$(_prj_where "$ino" "$new" "$old")"
    if [[ -n "$where" && "$where" == "$(_prj_phys "$old")" ]]; then
      printf 'ERROR: could not move %s to %s; it is where it was.\n' "$(_ac_term "$old")" "$(_ac_term "$new")" >&2
    else
      printf 'ERROR: %s did not land at %s: something was put there meanwhile, and the setup is now at\n' "$(_ac_term "$old")" "$(_ac_term "$new")" >&2
      printf '       %s. Move it back to %s, and remove what was put at %s.\n' \
        "$(_ac_term "${where:-a place that could not be found}")" "$(_ac_term "$old")" "$(_ac_term "$new")" >&2
    fi
    return 1
  fi
  if ! tmpd="$(mktemp -d "${root%/}/.ai-containers.XXXXXX")" || [[ -z "$tmpd" ]]; then
    printf 'ERROR: cannot write in %s.\n' "$(_ac_term "$root")" >&2
    return 1
  fi
  _prj_mv_tmp="$tmpd"
  if ! cp -a "$old" "$tmpd/.ai-containers" || ! a="$(_prj_tree "$old")" || ! b="$(_prj_tree "$tmpd/.ai-containers")" \
     || [[ "$a" != "$b" ]] || [[ -e "$new" || -L "$new" ]] || ! cino="$(_prj_ino "$tmpd/.ai-containers")"; then
    rm -rf -- "$tmpd"; _prj_mv_tmp=""
    printf 'ERROR: the copy of %s made in %s could not be made or is not the same; it is removed, and\n' "$(_ac_term "$old")" "$(_ac_term "$root")" >&2
    printf '       %s is kept.\n' "$(_ac_term "$old")" >&2
    return 1
  fi
  # Marked before the rename: an interrupt right after it must not undo the
  # working copies made for the copy now in place. The trap takes it as landed
  # only once the copy is at <new> by its inode (review of the PRJ-12 fix).
  _prj_mv_landed="$old" _prj_mv_cino="$cino"
  if ! _prj_mv_to "$tmpd/.ai-containers" "$new" || ! _prj_landed "$cino" "$new"; then
    _prj_mv_landed="" _prj_mv_cino=""
    if [[ -e "$tmpd/.ai-containers" || -L "$tmpd/.ai-containers" ]]; then
      rm -rf -- "$tmpd"
      printf 'ERROR: could not move the checked copy of %s to %s; it is removed, and %s is kept.\n' \
        "$(_ac_term "$old")" "$(_ac_term "$new")" "$(_ac_term "$old")" >&2
    else
      where="$(_prj_where "$cino" "$new")"
      rmdir -- "$tmpd" 2>/dev/null || true
      printf 'ERROR: the checked copy of %s did not land at %s: something was put there meanwhile, and the\n' "$(_ac_term "$old")" "$(_ac_term "$new")" >&2
      printf '       copy is now at %s. %s is kept; remove that copy, and what was put at %s.\n' \
        "$(_ac_term "${where:-a place that could not be found}")" "$(_ac_term "$old")" "$(_ac_term "$new")" >&2
    fi
    _prj_mv_tmp=""
    return 1
  fi
  rmdir -- "$tmpd" 2>/dev/null || true
  _prj_mv_tmp=""
  # The checked copy is in place: it is the setup now, and an interrupt during
  # the removal below must neither undo the working copies made for it nor say
  # the move can be run again as it stands (bugs review PRJ-12). The trap names
  # what is left of the old directory instead (_prj_mv_landed, set above).
  # rm -rf removes a link it meets inside, never what it points to.
  if [[ -L "$old" ]] || ! rm -rf -- "$old" || [[ -e "$old" || -L "$old" ]]; then return 2; fi
  return 0
}

# prj_copy_check <src> <dst>: rc 0 when rsync finds nothing to change from volume
# <src> to volume <dst> — names, kinds, links, owners, modes, times, and contents
# by checksum — 1 when it finds anything or cannot run. Both read-only: a check
# must not change what it checks. In the seed helper image (prj_seed_ready
# first), shaped as repo.sh's seed runs are; volume to volume, with no host path,
# so with no SELinux option (AGENTS.md, "SELinux daemons").
prj_copy_check() {
  local out
  out="$(docker run --rm --entrypoint bash -v "$1":/src:ro -v "$2":/dst:ro "$seed_image" \
           -c 'rsync -aH --numeric-ids --checksum --delete --dry-run --itemize-changes /src/ /dst/')" || return 1
  [[ -z "$out" ]]
}

# prj_copy_volume <old> <new> <repo> <launch dir>: copy working copy <old> to a
# new volume <new>, labelled as a working copy of <repo> launched from <launch
# dir> by this home (the labels sandbox.sh: `seed_workcopy_volume()` gives
# one), then check the copy (prj_copy_check). On any failure the new volume is
# removed, rc 1; <old> is never touched — the caller removes it once this
# returned 0. A <new> that exists is refused, not copied into: docker volume
# create would take it as it is, and removing it on a failure would remove what
# it held.
prj_copy_volume() {
  local old="$1" new="$2" repo="$3" ldir="$4" own
  local -a labs=(--label "ai-containers.workcopy=1" --label "ai-containers.repo=$repo" --label "ai-containers.launch-dir=$ldir")
  # This home's id, as a launch labels the copies it makes; none where it cannot
  # be had, as there.
  if own="$(ai_containers_owner_id 2>/dev/null)"; then labs+=(--label "ai-containers.owner=$own"); fi
  if docker volume inspect "$new" >/dev/null 2>&1; then
    printf 'ERROR: a volume named %s exists already; %s is not copied over it.\n' "$(_ac_term "$new")" "$(_ac_term "$old")" >&2
    return 1
  fi
  # Named for cmd_mv's interrupt trap, which removes it with the copies made
  # before it: from here, it is this run's.
  _prj_mv_making="$new"
  if ! docker volume create "${labs[@]}" "$new" >/dev/null; then
    printf 'ERROR: could not create the volume %s.\n' "$(_ac_term "$new")" >&2
    return 1
  fi
  if docker run --rm --entrypoint bash -v "$old":/src:ro -v "$new":/dst "$seed_image" \
       -c 'rsync -aH --numeric-ids /src/ /dst/' >&2 && prj_copy_check "$old" "$new"; then
    return 0
  fi
  printf 'ERROR: the copy of %s to %s failed or does not check out the same as it; %s is kept.\n' \
    "$(_ac_term "$old")" "$(_ac_term "$new")" "$(_ac_term "$old")" >&2
  if ! docker volume rm "$new" >/dev/null 2>&1; then
    printf 'NOTE: could not remove the failed copy %s; remove it with docker volume rm %s.\n' "$(_ac_term "$new")" "$(_ac_term "$new")" >&2
  fi
  return 1
}

# _prj_sets_place <dot>: prints where the folder COPIES_PROJECT goes once <dot> is
# the project's launcher directory. A launch from there looks for two names
# (copies_names): a folder that has one of them stays, else it takes the first
# that is free. rc 1, said, when neither is, or when the folder for the copies and
# the new place lie one in the other, which a launch refuses. <goes>: a folder
# without a set, which mv removes first; its name is free unless something else
# lies in it.
_prj_sets_place() {  # <dot> [<goes>]
  local dot root dir="${COPIES_PROJECT%/*}" name
  local -a names=()
  dot="$(_prj_phys "$1")"; root="${dot%/.ai-containers}"
  if _prj_within "$dir" "$root" || _prj_within "$root" "$dir"; then
    printf 'ERROR: %s, the folder for the copies, and %s lie one in the other, which a\n' "$(_ac_term "$dir")" "$(_ac_term "$root")" >&2
    printf '       launch refuses. Choose another <new-dir>. Nothing was changed.\n' >&2
    return 1
  fi
  mapfile -t names < <(copies_names "$dot")
  for name in "${names[@]}"; do
    if [[ "${COPIES_PROJECT##*/}" == "$name" ]]; then printf '%s' "$COPIES_PROJECT"; return 0; fi
  done
  for name in "${names[@]}"; do
    if [[ ! -e "$dir/$name" && ! -L "$dir/$name" ]] \
       || { [[ "$dir/$name" == "${2:-}" ]] && [[ -z "$(find "$2" -mindepth 1 -maxdepth 1 ! -name .sets ! -name .DS_Store 2>&1)" ]]; }; then
      printf '%s' "$dir/$name"; return 0
    fi
  done
  printf 'ERROR: %s and %s are both taken, and a launch from the\n' "$(_ac_term "$dir/${names[0]}")" "$(_ac_term "$dir/${names[1]}")" >&2
  printf '       new place looks for the sets of copies nowhere else. Move one of them away, or choose\n' >&2
  printf '       another <new-dir>. Nothing was changed.\n' >&2
  return 1
}

# _prj_sets_both <folder of the old place> <its sets> <folder of the new place> <its
# sets> <the new launcher directory>: why mv refuses where both have sets, and what
# helps. Nobody can launch where there is no launcher directory, and that is one of
# the two: the old one, where the setup was moved by hand and launched since; else
# the new one, where another project once lived.
_prj_sets_both() {
  local q
  printf 'ERROR: both %s and %s hold sets of copies of this project,\n' "$(_ac_term "$1")" "$(_ac_term "$3")" >&2
  printf '       and only one folder can go on:\n' >&2
  printf '         %s: %s (made at the old place)\n' "$(_ac_term "$1")" "$2" >&2
  printf '         %s: %s (made at the new one)\n' "$(_ac_term "$3")" "$4" >&2
  if [[ -d "$5" ]]; then
    q="$(_prj_q "$5")"
    printf '       Nobody can launch from the old place any more, so make room at the new one. See what is\n' >&2
    printf '       unfinished there, and commit and push it:\n' >&2
    printf '         cd %s && ./copies.sh list\n' "$q" >&2
    printf '       Then remove its sets; ./copies.sh rm <n> removes one with work that nobody needs:\n' >&2
    printf '         cd %s && ./copies.sh gc\n' "$q" >&2
    printf '       Then run this again. It carries the sets of the old place to the new one, with all that\n' >&2
    printf '       is in them. Nothing was changed.\n' >&2
  elif _prj_maybe_unmounted "$5" >/dev/null; then
    printf '       Those of the new place are of a project that was there once. Choose another <new-dir>.\n' >&2
    printf '       Nothing was changed.\n' >&2
  else
    printf '       Those of the new place are of a project that was there once. ./project.sh gc shows them, and\n' >&2
    printf '       offers to remove them. Or choose another <new-dir>. Nothing was changed.\n' >&2
  fi
}

# _prj_sets_carry <to> <dot>: gives COPIES_PROJECT the name <to> and to the project
# whose launcher directory <dot> is. rc 1 when either fails; _prj_sets_back then
# undoes what was done, as it does for a move that fails or is interrupted later.
# _prj_mv_sets is what it goes by, until the sets are back: the old name, the new
# one, the folder's inode and the launcher directory that stood in it. Where it
# fails, which it says once, the EXIT trap tries it again.
_prj_mv_sets=() _prj_mv_sets_told=""
_prj_sets_carry() {
  local ino
  _copies_read "$COPIES_PROJECT/.sets/project" && ino="$(_prj_ino "$COPIES_PROJECT")" || return 1
  _prj_mv_sets=("$COPIES_PROJECT" "$1" "$ino" "$_copies_text")
  if [[ "$1" != "$COPIES_PROJECT" ]]; then
    _prj_mv_to "$COPIES_PROJECT" "$1" && _prj_landed "$ino" "$1" || return 1
  fi
  COPIES_PROJECT="$1"; _prj_sets_held=("$1")
  _copies_put "$1/.sets/project" "$(_prj_phys "$2")" replace
}
_prj_sets_back() {
  local from to ino owner now
  (( ${#_prj_mv_sets[@]} )) || return 0
  from="${_prj_mv_sets[0]}" to="${_prj_mv_sets[1]}" ino="${_prj_mv_sets[2]}" owner="${_prj_mv_sets[3]}"
  # The last is where a mv without -T puts it when something took the name.
  for now in "$from" "$to" "$to/${from##*/}"; do
    if [[ -d "$now" && "$(_prj_ino "$now")" == "$ino" ]]; then break; fi
    now=""
  done
  if [[ -n "$now" && ( "$now" == "$from" || ( ! -e "$from" && ! -L "$from" ) ) ]] \
     && { [[ "$now" == "$from" ]] || _prj_mv_to "$now" "$from"; }; then
    COPIES_PROJECT="$from"; _prj_sets_held=("$from")
    if _copies_put "$from/.sets/project" "$owner" replace; then
      _prj_mv_sets=()
      printf 'The sets of copies are in %s again.\n' "$(_ac_term "$from")" >&2
      return 0
    fi
  fi
  [[ -z "$_prj_mv_sets_told" ]] || return 0
  _prj_mv_sets_told=1
  printf 'ERROR: the sets of copies could not be put back. They are in %s, and belong in\n' "$(_ac_term "${now:-$to}")" >&2
  printf '       %s, whose file .sets/project has to say %s.\n' "$(_ac_term "$from")" "$(_ac_term "$owner")" >&2
}

# _prj_sets_rebase <from> <to>: a copy whose original lay in <from>, is not there
# any more and is in the same place under <to> belongs to that one now: the next
# launch would take it for another repository's, and make a second copy. rc 1
# when that cannot be written.
_prj_sets_rebase() {
  local rec now
  for rec in "$COPIES_PROJECT"/.sets/[1-9]*/original.*; do
    _copies_read "$rec" && [[ "$_copies_text" == /* && ! -e "$_copies_text" ]] || continue
    now="$(_prj_rebase "$_copies_text" "$1" "$2")"
    [[ -n "$now" && -d "$now" ]] || continue
    _copies_put "$rec" "$(_prj_phys "$now")" replace || return 1
  done
}

# _prj_unmake <volume>...: remove the copies this run made, before anything old
# went, so that a failure leaves the project as it was.
_prj_unmake() {
  local v
  for v in "$@"; do
    if docker volume rm "$v" >/dev/null 2>&1; then
      printf 'Removed the new copy %s again.\n' "$(_ac_term "$v")" >&2
    else
      printf 'NOTE: could not remove the new copy %s; remove it with docker volume rm %s.\n' "$(_ac_term "$v")" "$(_ac_term "$v")" >&2
    fi
  done
}

# _prj_load_init: project-init.sh sourced for emit_env_list, the one writer of a
# list one entry per line (multiline-env.sh takes it the same way); its sourcing
# guard keeps the wizard from running. Only when a list is written: no other
# command needs it.
_prj_init_loaded=""
_prj_load_init() {
  [[ -z "$_prj_init_loaded" ]] || return 0
  # shellcheck source=project-init.sh
  source "${_here}/project-init.sh" || return 1
  declare -F emit_env_list >/dev/null || return 1
  _prj_init_loaded=1
}

# _prj_launcher_anew <dot> <name> check|write: the current launcher in the place of the runme.sh
# there, whose name for the project is kept where it has one. 0 where the two differ, or once
# it is written, with the old one in a backup; 1 where it is the current one; 2 where that
# cannot be done.
_prj_launcher_anew() {
  local f="$1/runme.sh" name="$2" tmpd line2="" bak="" rc=0 pre='# runme.sh — launch the AI sandbox for ' suf='. Thin wrapper generated by'
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || return 2
  if [[ -f "$f" && ! -L "$f" ]] && _proj_read "$f" "$tmpd/old" 16777216; then
    line2="$(sed -n 2p "$tmpd/old" | LC_ALL=C tr -d '\000')" || line2=""
    if [[ "$line2" == "$pre"*"$suf" ]] && _ac_plain "$line2"; then name="${line2#"$pre"}"; name="${name%"$suf"}"; fi
  fi
  # In a shell of its own: that file has globals that are called as some here.
  if ! ( _prj_load_init && emit_launcher "$tmpd/new" "$name" ) >/dev/null 2>&1; then rc=2
  elif [[ -f "$tmpd/old" ]] && cmp -s "$tmpd/old" "$tmpd/new"; then rc=1
  elif [[ "$3" == write ]]; then
    if [[ -f "$tmpd/old" ]] && ! { proj_backup_name bak "$f.pre-init" && _proj_write "$tmpd/old" "$bak" rw-------; }; then rc=2
    elif ! _proj_write "$tmpd/new" "$f" "$(_perms_of "$tmpd/new")"; then rc=2
    elif [[ -n "$bak" ]]; then printf 'Wrote %s anew; the old one is %s.\n' "$(_ac_term "$f")" "$(_ac_term "${bak##*/}")"
    else printf 'Wrote %s anew; it was a link, or no file that can be read.\n' "$(_ac_term "$f")"; fi
  fi
  rm -rf "$tmpd"
  return "$rc"
}

# _prj_mount_dir <entry>: an EXTRA_MOUNTS entry without its mode, as sandbox.sh
# reads one (sandbox.sh: `_bind_opts_ok()`): a trailing `:<options>` is a mode
# only when each option is one `-v` takes; any other ':' belongs to the path.
# The options below are the list in sandbox.sh's `_bind_opts_ok()`, and must stay
# that list: an option one has and the other lacks splits an entry differently.
_prj_mount_opt='(ro|rw|copy|z|Z|cached|delegated|consistent|nocopy|shared|slave|private|rshared|rslave|rprivate)'
_prj_mount_dir() {
  local ent="$1"
  if [[ "$ent" == *:* && "${ent##*:}" =~ ^${_prj_mount_opt}(,${_prj_mount_opt})*$ ]]; then ent="${ent%:*}"; fi
  printf '%s' "$ent"
}

# _prj_mount_ro <entry>: that EXTRA_MOUNTS entry's options (_prj_mount_dir) make
# it read-only: one of them is ro.
_prj_mount_ro() {
  local o
  local -a opts=()
  [[ "$(_prj_mount_dir "$1")" != "$1" ]] || return 1
  IFS=, read -r -a opts <<<"${1##*:}"
  for o in ${opts[@]+"${opts[@]}"}; do
    if [[ "$o" == ro ]]; then return 0; fi
  done
  return 1
}

# _prj_env_get <file> <key>: the value load_env_defaults gives <key> from <file>,
# read as a sandbox.local.env, whatever this shell has set.
_prj_env_get() {
  ( unset "$2"; load_env_defaults "$1" local 2>/dev/null || true; printf '%s' "${!2-}" ) || true
}

# _prj_env_dump <file> <key>: every key but <key> load_env_defaults sets from
# <file>, read as a sandbox.local.env, as `KEY=<%q value>` lines in C order. With
# every exported variable but PATH unset first, so that none this shell exported
# is taken for one the file set; PATH, which the loader refuses from a file
# (env_key_denied), stays for the commands it runs, and is not in the dump.
_prj_env_dump() (
  while IFS= read -r _pd_k; do
    if [[ "$_pd_k" != PATH ]]; then unset "$_pd_k" 2>/dev/null || true; fi
  done < <(compgen -e)
  load_env_defaults "$1" local 2>/dev/null || true
  while IFS= read -r _pd_k; do
    if [[ "$_pd_k" != "$2" && "$_pd_k" != PATH ]]; then printf '%s=%q\n' "$_pd_k" "${!_pd_k}"; fi
  done < <(compgen -e | LC_ALL=C sort)
)

# _prj_env_rewrite <file> <key> <writer> [<value>]: <file> with the assignment of <key>
# that load_env_defaults reads — the first one outside another key's value written over
# several lines, itself one line or several — replaced by what `<writer> <key> <value>`
# prints, the key with its export where it had one; that at the end where there is none.
# Every other line as it was.
_prj_env_rewrite() {
  local line t u done=0 inval=0 skip=0 pre key="$2" writer="$3" value="${4-}"
  local open_re='^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*="[[:space:]]*$'
  local em_re="^[[:space:]]*(export[[:space:]]+)?$key="
  while LC_ALL=C IFS= read -r line || [[ -n "$line" ]]; do
    t="${line%$'\r'}"
    if (( inval )); then
      u="${t#"${t%%[![:space:]]*}"}"; u="${u%"${u##*[![:space:]]}"}"
      if [[ -n "$u" && "$u" != '#'* && "$u" == *'"' ]]; then inval=0; fi
      if (( ! skip )); then printf '%s\n' "$line"; fi
      if (( ! inval )); then skip=0; fi
      continue
    fi
    if (( ! done )) && [[ "$t" =~ $em_re ]]; then
      pre="${BASH_REMATCH[1]:+export }"
      "$writer" "$pre$key" "$value"
      done=1
      if [[ "$t" =~ $open_re ]]; then inval=1; skip=1; fi
      continue
    fi
    if [[ "$t" =~ $open_re ]]; then inval=1; fi
    printf '%s\n' "$line"
  done < "$1"
  if (( ! done )); then "$writer" "$key" "$value"; fi
}
# _prj_mounts_rewrite <file> <list>: the same for EXTRA_MOUNTS, by emit_env_list's lines.
_prj_mounts_rewrite() { _prj_env_rewrite "$1" EXTRA_MOUNTS emit_env_list "$2"; }

# prj_env_change <dot> <key> <value> [check|write] [<file>]: gives <key> that value in
# <dot>/sandbox.local.env, or the <file> there, made if absent, or takes it out for an empty
# one; then a file with nothing left in it goes. EXTRA_MOUNTS is written as a list,
# SANDBOX_WORKDIR with the comment that the wizard puts above it, where it names a folder, and
# with the wizard's other one in its place, where it goes out of sandbox.env.
# Read, checked and written as prj_add_mount does it: the launcher has to read back <value>,
# and every other key as it was, or nothing is written (rc 1, said). With check, all but the
# write.
_prj_line_none() { :; }
_prj_line_elsewhere() { printf '%s\n' "$_proj_workdir_elsewhere"; }
_prj_line_workdir() {
  if [[ "$2" != .. ]]; then printf '%s\n' "$_proj_workdir_note"; fi
  printf '%s=%s\n' "$1" "$2"
}
prj_env_change() {
  local dot="$1" key="$2" value="$3" mode="${4:-}" file="$1/${5:-sandbox.local.env}" tmpd perms writer="" bad=0
  _prj_load_init || { printf 'ERROR: %s could not be loaded.\n' "$(_ac_term "${_here}/project-init.sh")" >&2; return 1; }
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { _prj_no_tmp folder "$key is not changed in $(_ac_term "$file")"; return 1; }
  : > "$tmpd/old"; perms="$(_perms_new)"
  if [[ -e "$file" || -L "$file" ]]; then
    if ! _proj_read "$file" "$tmpd/read" 1048576; then
      rm -rf "$tmpd"
      printf 'ERROR: %s is a link, not a regular file, too large or unreadable; %s is not changed in it.\n' "$(_ac_term "$file")" "$key" >&2
      return 1
    fi
    perms="$_proj_perms"
    # The wizard's comment goes with the line it is about, and comes back with it.
    if [[ "$key" == SANDBOX_WORKDIR ]]; then LC_ALL=C grep -avxF -e "$_proj_workdir_note" -e "$_proj_workdir_elsewhere" -- "$tmpd/read" > "$tmpd/old" || true
    else cat "$tmpd/read" > "$tmpd/old"; fi
  fi
  case "$key" in EXTRA_MOUNTS) writer=emit_env_list ;; SANDBOX_WORKDIR) writer=_prj_line_workdir ;; esac
  if [[ -z "$value" ]]; then
    if [[ "$key|${5:-}" == 'SANDBOX_WORKDIR|sandbox.env' ]]; then writer=_prj_line_elsewhere; else writer=_prj_line_none; fi
  fi
  _prj_env_rewrite "$tmpd/old" "$key" "$writer" "$value" > "$tmpd/new" || bad=1
  if [[ "$(_prj_env_dump "$tmpd/old" "$key")" != "$(_prj_env_dump "$tmpd/new" "$key")" ]]; then bad=1; fi
  if [[ "$(_prj_env_get "$tmpd/new" "$key")" != "$value" ]]; then bad=1; fi
  if (( bad )); then
    rm -rf "$tmpd"
    printf 'ERROR: %s with %s changed to "%s" would not read back as written; it is left as it is.\n' "$(_ac_term "$file")" "$key" "$(_ac_term "$value")" >&2
    return 1
  fi
  if [[ "$mode" != check ]]; then
    if [[ ! -s "$tmpd/new" ]]; then [[ ! -e "$file" ]] || rm -f -- "$file" || bad=1
    else _proj_write "$tmpd/new" "$file" "$perms" || bad=1; fi
    if (( bad )); then rm -rf "$tmpd"; printf 'ERROR: could not write %s.\n' "$(_ac_term "$file")" >&2; return 1; fi
  fi
  rm -rf "$tmpd"
}

# prj_works_unsaid <dot>: there is a sandbox.env, and no launch gets from it that containers
# work in the project, as in a setup that lay in a folder of its own (project-init.sh).
prj_works_unsaid() {
  [[ -e "$1/sandbox.env" || -L "$1/sandbox.env" ]] || return 1
  [[ -z "$( unset SANDBOX_WORKDIR; load_env_defaults "$1/sandbox.env" 2>/dev/null || true; printf '%s' "${SANDBOX_WORKDIR-}" )" ]]
}

# prj_add_mount <dot> <path> [check|write] [copy]: add <path> to EXTRA_MOUNTS in
# <dot>/sandbox.local.env, made if absent, unless an entry already covers it —
# is it or a directory above it, its :<options> aside, either spelling, and not
# read-only — which is then named in PRJ_MOUNT_COVER and nothing is written. A
# read-only entry covers nothing: <path> was the read-write working directory,
# and seen only through that entry it would be read-only; it is named in
# PRJ_MOUNT_RO, and <path> is added itself. The assignment, one line
# or several, is replaced by emit_env_list's lines for the old entries and
# <path>, and the result read back as the launcher reads it: the list must be the
# old one plus <path>, and every other key as it was, or the file is not written
# (rc 1). With copy, <path> is added as <path>:copy, for the launcher to mount a
# copy of it (SANDBOX_COPIES), and only an entry for <path> itself covers it:
# through one for a directory above it the container sees the original. Read by
# _proj_read and written by _proj_write: the project directory is the agent's to
# write, and a link planted there is refused, never followed. With check, all of
# it but the write. A path holding whitespace, unless an entry
# covers it, is rc 1: it cannot be an entry, since they are separated by it.
PRJ_MOUNT_COVER=""
PRJ_MOUNT_RO=""
# _prj_mounts_cover <path> <entry>...: rc 0, the entry named in PRJ_MOUNT_COVER,
# where one of those EXTRA_MOUNTS entries covers <path> — is it or a directory
# above it, its :<options> aside, either spelling, and not read-only. A
# read-only one that does is named in PRJ_MOUNT_RO and covers nothing.
_prj_mounts_cover() {
  local path="$1" e d df pf
  shift
  PRJ_MOUNT_COVER=""; PRJ_MOUNT_RO=""
  for e in "$@"; do
    d="$(_prj_mount_dir "$e")"; d="${d/#\~/$HOME}"
    [[ "$d" == /* ]] || continue
    for df in "$d" "$(_prj_phys "$d")"; do
      for pf in "$path" "$(_prj_phys "$path")"; do
        _prj_within "$pf" "$df" || continue
        if _prj_mount_ro "$e"; then PRJ_MOUNT_RO="$e"; continue 3; fi
        PRJ_MOUNT_COVER="$e"; return 0
      done
    done
  done
  return 1
}
# _prj_mounts_cover_copy <path> <entry>...: the same, by entries for <path> itself.
_prj_mounts_cover_copy() {
  local path="$1" phys e d
  local -a same=()
  shift
  phys="$(_prj_phys "$path")"
  for e in "$@"; do
    d="$(_prj_mount_dir "$e")"
    if [[ "$(_prj_phys "${d/#\~/$HOME}")" == "$phys" ]]; then same+=("$e"); fi
  done
  _prj_mounts_cover "$path" "${same[@]}"
}
prj_add_mount() {
  local dot="$1" path file mode="${3:-}" copy="${4:-}" tmpd perms entry list bad=0
  local -a ents=() got=()
  path="$(_prj_strip "$2")"; file="$dot/sandbox.local.env"; PRJ_MOUNT_COVER=""; PRJ_MOUNT_RO=""
  if ! _prj_load_init; then
    printf 'ERROR: emit_env_list could not be loaded from %s.\n' "$(_ac_term "${_here}/project-init.sh")" >&2
    return 1
  fi
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { _prj_no_tmp folder "$(_ac_term "$path") is not added to $(_ac_term "$file")"; return 1; }
  : > "$tmpd/old"; perms="$(_perms_new)"
  if [[ -e "$file" || -L "$file" ]]; then
    if ! _proj_read "$file" "$tmpd/old" 1048576; then
      rm -rf "$tmpd"
      printf 'ERROR: %s is a link, not a regular file, too large or unreadable; %s is not added to it.\n' \
        "$(_ac_term "$file")" "$(_ac_term "$path")" >&2
      return 1
    fi
    perms="$_proj_perms"
  fi
  read -r -a ents <<<"$(_prj_env_get "$tmpd/old" EXTRA_MOUNTS)" || true
  if "_prj_mounts_cover${copy:+_copy}" "$path" ${ents[@]+"${ents[@]}"}; then rm -rf "$tmpd"; return 0; fi
  if [[ "$path" == *[[:space:]]* ]]; then
    rm -rf "$tmpd"
    printf 'ERROR: %s holds whitespace, which separates EXTRA_MOUNTS entries; it cannot be one.\n' "$(_ac_term "$path")" >&2
    return 1
  fi
  # A path holding ':' takes its mode: sandbox.sh would read a last part such as
  # `ro` as one.
  entry="$path"; if [[ -n "$copy" ]]; then entry="$path:copy"; elif [[ "$path" == *:* ]]; then entry="$path:rw"; fi
  list="${ents[*]-}"; list="${list:+$list }$entry"
  if ! _prj_mounts_rewrite "$tmpd/old" "$list" > "$tmpd/new"; then bad=1; fi
  if [[ "$(_prj_env_dump "$tmpd/old" EXTRA_MOUNTS)" != "$(_prj_env_dump "$tmpd/new" EXTRA_MOUNTS)" ]]; then bad=1; fi
  read -r -a got <<<"$(_prj_env_get "$tmpd/new" EXTRA_MOUNTS)" || true
  if [[ "$(printf '[%q]' ${got[@]+"${got[@]}"})" != "$(printf '[%q]' ${ents[@]+"${ents[@]}"} "$entry")" ]]; then bad=1; fi
  if (( bad )); then
    rm -rf "$tmpd"
    printf 'ERROR: %s with %s added to EXTRA_MOUNTS would not read back as written; it is left as it is.\n' \
      "$(_ac_term "$file")" "$(_ac_term "$path")" >&2
    return 1
  fi
  if [[ "$mode" != check ]] && ! _proj_write "$tmpd/new" "$file" "$perms"; then
    rm -rf "$tmpd"
    printf 'ERROR: could not write %s.\n' "$(_ac_term "$file")" >&2
    return 1
  fi
  rm -rf "$tmpd"
}

# _prj_tracks_dot <root>: rc 0 when the repository whose work tree is <root> — a
# .git there, as ensure_ai_containers_ignored() takes one — records anything
# under .ai-containers/ in its index (_proj_index_tracks, which reads the index
# with no repository). What cannot be read counts as no.
_prj_tracks_dot() {
  local root="$1" gd="" cdir=""
  if [[ -L "$root/.git" ]]; then return 1
  elif [[ -d "$root/.git" ]]; then gd="$root/.git"
  elif [[ -f "$root/.git" ]]; then
    if ! _proj_ptr "$root/.git" gd || [[ "$gd" != "gitdir: "* ]] || ! _proj_resolve "$root" "${gd#gitdir: }" gd; then return 1; fi
  else return 1; fi
  _proj_common "$gd" cdir || return 1
  _proj_index_tracks "$gd" "$cdir"
}

# cmd_mv <project> <new-dir> [--keep-workdir | --mount-old] [--yes]: move a project's setup to
# <new-dir>/.ai-containers, with what is tied to where it lived: this home's
# working copies (named after the launch directory), its projects.conf line, its
# image (whose label is the old place's id) and image-projects.conf line. The
# directory it leaves is added to EXTRA_MOUNTS, so the container still sees it —
# unless a read-write entry covers it or it lies inside <new-dir> — or removed,
# when .ai-containers was all it held; one that cannot be an entry is refused,
# and so is what the launcher would resolve against the moved launch directory,
# or mount twice under one name. A project already moved by hand (<project>
# holds no .ai-containers, <new-dir> does) gets all of that but the move, its old
# path registered or not (gc may have dropped its line, and with it removed the
# copies, which are then gone). Its sets of copies (SANDBOX_COPIES) go along:
# their folder takes a name that a launch from the new place looks for, and says
# whose it is; and where a set holds a copy of the directory it leaves, or the
# project's settings say SANDBOX_COPIES=on, that directory is added as one to be
# copied, or later launches would leave the copies, and the work in them, unused.
# All that is for --mount-old. With --keep-workdir, and for a setup that lay in a folder of
# its own before, SANDBOX_WORKDIR names the project (prj_env_change), <new-dir> is mounted
# nowhere, and there is nothing to add; in the project itself that line goes again, and so
# does an EXTRA_MOUNTS entry for it.
# Everything is listed first. Nothing old goes before what replaces it is
# checked: the working copies are copied and checked, the sets of copies carried,
# then the directory moved (across filesystems: copied, checked, and only then
# removed), then the old copies removed. A failure or an interrupt before the
# checked copy of .ai-containers has landed undoes the copies made, and gives the
# sets back to the old place; one after it keeps them, and leaves what a re-run —
# which then finds the project already moved, once what is left of the old
# directory is removed — finishes (PRJ-12).
cmd_mv() {
  local arg="" narg="" assume_yes=0 a works=""
  for a in "$@"; do
    case "$a" in
      --yes|-y) assume_yes=1 ;;
      --keep-workdir|--mount-old)
        [[ -z "$works" || "$works" == "$a" ]] || { printf 'ERROR: --keep-workdir and --mount-old: only one of them.\n' >&2; exit 1; }
        works="$a" ;;
      -*) printf 'ERROR: unknown flag %s\n' "$(_ac_term "$a")" >&2; exit 1 ;;
      *) if [[ -z "$arg" ]]; then arg="$a"
         elif [[ -z "$narg" ]]; then narg="$a"
         else printf 'ERROR: unexpected argument %s\n' "$(_ac_term "$a")" >&2; exit 1; fi ;;
    esac
  done
  if [[ -z "$arg" || -z "$narg" ]]; then
    printf 'ERROR: usage: ./project.sh mv <project> <new-dir> [--yes]\n' >&2
    printf '       and --keep-workdir or --mount-old for where its containers work afterwards\n' >&2
    exit 1
  fi
  prj_resolve "$arg" unregistered-ok "$narg"
  local old_root old_dot new_root new_dot reg=0 new_reg=0 moved=0
  old_root="$(_prj_strip "$PRJ_ROOT")"
  if _prj_registered "$PRJ_ROOT"; then reg=1
  # Not registered: spelled as given, as <new-dir> is, not as prj_resolve's
  # physical path — it is what goes into EXTRA_MOUNTS.
  elif old_root="$(_prj_logical "$arg")"; then PRJ_ROOT="$old_root"
  else old_root="$(_prj_strip "$PRJ_ROOT")"; fi
  old_dot="${old_root%/}/.ai-containers"
  if ! new_root="$(_prj_logical "$narg")"; then
    printf 'ERROR: "%s" holds a . or .. where it does not exist yet; give it without them.\n' "$(_ac_term "$narg")" >&2
    exit 1
  fi
  # As it was typed too: a $( ) takes line breaks off at the end.
  if [[ "$new_root$narg" == *$'\n'* || "$new_root" == *$'\r' ]] || [[ "$narg" != /* && "$PWD" == *$'\n'* ]]; then
    printf 'ERROR: %s has a line break in it, or ends in a CR, which projects.conf cannot hold. Nothing was changed.\n' "$(_prj_q "$narg")" >&2
    exit 1
  fi
  new_dot="${new_root%/}/.ai-containers"
  # Registered already, in any spelling: that line is kept, never doubled.
  local new_line=""
  if new_line="$(_prj_registered_as "$new_root")"; then new_reg=1; fi
  # q_*: the paths in a command printed to be pasted, quoted (_prj_q).
  local t_old t_new t_odot t_ndot q_old q_new
  t_old="$(_ac_term "$old_root")"; t_new="$(_ac_term "$new_root")"
  q_old="$(_prj_q "$old_root")"; q_new="$(_prj_q "$new_root")"
  t_odot="$(_ac_term "$old_dot")"; t_ndot="$(_ac_term "$new_dot")"

  # Neither end may be ~/.ai-containers, hold the engine, or be a link.
  if (( reg )); then _prj_guard "$PRJ_ROOT" "the registered root" move registered
  else _prj_guard "$PRJ_ROOT" "the project root" move; fi
  _prj_guard "$new_root" "the new directory" move
  # A link there could be repointed between the checks and the move.
  if [[ -L "$new_root" ]]; then
    printf 'ERROR: %s is a link; give the directory itself (%s), or another, as <new-dir>.\n' \
      "$t_new" "$(_ac_term "$(_prj_phys "$new_root")")" >&2
    printf '       Nothing was changed.\n' >&2
    exit 1
  fi
  if [[ "$(_prj_phys "$old_root")" == "$(_prj_phys "$new_root")" ]]; then
    printf 'ERROR: %s is the project'"'"'s own directory (%s); its setup is already there.\n' "$t_new" "$t_old" >&2
    exit 1
  fi
  if _prj_within "$new_root" "$old_dot" || _prj_within "$(_prj_phys "$new_root")" "$(_prj_phys "$old_dot")" || proj_holds "$old_dot" "$new_root"; then
    printf 'ERROR: %s lies inside %s, which is what moves; refusing.\n' "$t_new" "$t_odot" >&2
    exit 1
  fi
  # Which case: a move, or one already made by hand.
  if [[ -d "$old_dot" && -d "$new_dot" ]]; then
    printf 'ERROR: both %s and %s exist; remove or move one of them first. Nothing was changed.\n' "$t_odot" "$t_ndot" >&2
    exit 1
  fi
  if [[ ! -d "$old_dot" && -d "$new_dot" ]]; then moved=1; fi
  if (( ! moved && ! reg )); then
    printf 'ERROR: "%s" is not a registered project (see %s), and %s holds no .ai-containers it was moved to.\n' \
      "$(_ac_term "$arg")" "$prj_conf" "$t_new" >&2
    exit 1
  fi
  if (( ! moved )) && [[ ! -d "$old_dot" ]]; then
    printf 'ERROR: neither %s nor %s exists; there is nothing to move.\n' "$t_odot" "$t_ndot" >&2
    exit 1
  fi
  local src_dot="$old_dot"; if (( moved )); then src_dot="$new_dot"; fi
  _prj_prefix_check "$src_dot" mv "$old_root" "$new_root"
  # brought [<name>]: git has that file of the setup, where it is or where it was. In a folder that
  # is a link it is that link which counts, and it can only be seen where the setup is now.
  brought() {
    local n="${1:-sandbox.local.env}"
    if [[ "$n" == */* && -L "$src_dot/${n%%/*}" ]]; then n="${n%%/*}"; fi
    local why=""
    if _proj_brought "$src_dot" "$n"; then why="$_proj_brought_why"; [[ "$why" == whether* ]] || return 0; fi
    if (( moved )) && [[ -d "$old_root" ]] && _proj_brought "$old_dot" "$n"; then return 0; fi
    _proj_brought_why="$why"
    [[ -n "$why" ]]
  }
  # A branch can bring sandbox.local.env (git add -f): what containers get of this machine, and
  # where they work. The move would make its word this person's, out of git's sight, and where
  # no branch comes by any more to take it back.
  local own=0
  if [[ -e "$src_dot/sandbox.local.env" || -L "$src_dot/sandbox.local.env" ]] && brought; then
    # Where it cannot be told, nobody could do anything about it. So the person is asked then.
    if [[ "$_proj_brought_why" == whether* && -t 0 ]] && (( ! assume_yes )); then
      printf '%s/sandbox.local.env decides what containers get of this machine, and %s.\n' "$(_ac_term "$src_dot")" "$(_ac_term "$_proj_brought_why")"
      if proj_file_yours "$src_dot/sandbox.local.env"; then own=1; fi
    fi
    if (( ! own )); then
      printf 'ERROR: %s/sandbox.local.env decides what containers get of this machine, and %s.\n' "$(_ac_term "$src_dot")" "$(_ac_term "$_proj_brought_why")" >&2
      printf '       So it can be the word of whoever wrote a branch, and the move would make it yours. Look at it. If it\n' >&2
      printf '       is yours, take it out of git first (git rm --cached), and run this again. Or move it away, run this\n' >&2
      printf '       again, and add its lines to the sandbox.local.env at the new place, where mv can have written one.\n' >&2
      printf '       Nothing was changed.\n' >&2
      exit 1
    fi
  fi
  local lsum; lsum="$(settings_local_sum "$src_dot")"
  # A runme.sh that git has goes along as the current one, and not as a branch left it.
  local anew=0 arc=0 anew_why=""
  if [[ -e "$src_dot/runme.sh" || -L "$src_dot/runme.sh" ]] && brought runme.sh; then
    anew_why="$_proj_brought_why"
    _prj_launcher_anew "$src_dot" "$(basename "$old_root")" check || arc=$?
    if (( arc > 1 )); then printf 'ERROR: no temporary file can be made. Nothing was changed.\n' >&2; exit 1; fi
    (( arc == 1 )) || anew=1
  fi
  # The other scripts that git has would run on this machine at the next launch, as a branch left
  # them. A sync puts the ones from here in their place, which is done at the end. What it leaves,
  # and a launch or a build uses, is named. Only of what is not as it is here is git asked.
  local -a scripts=() besides=() own_lists=() engine=()
  local -A ours=()
  local x scripts_have="git has" form_was=""
  proj_git_form "$src_dot" form_was || form_was=""
  sync_engine_files "$_here" engine
  for x in "${engine[@]}"; do ours["$x"]=1; done
  # not_ours <name>: it is there, and not as it is here. A link is not, whatever it leads to by
  # now, nor is what lies in a folder that is one.
  not_ours() {
    [[ "$1" != */* || ! -L "$src_dot/${1%%/*}" ]] && [[ ! -L "$src_dot/$1" ]] || return 0
    [[ -e "$src_dot/$1" ]] && ! cmp -s "$_here/$1" "$src_dot/$1"
  }
  for x in "${engine[@]}"; do
    case "$x" in sandbox.conf|.gitignore|engine-version) continue ;; esac
    if not_ours "$x" && brought "$x"; then
      scripts+=("$x")
      [[ "$_proj_brought_why" == "git has"* ]] || scripts_have="git has or can have"
    fi
  done
  for x in "$src_dot"/{tools.d,services.d,allowlist-domains.d,allowlist-proxy-domains.d,allowlist-cidrs.d}/* "$src_dot/container.env" "$src_dot/container.local.env"; do
    [[ -e "$x" || -L "$x" ]] || continue
    x="${x#"$src_dot/"}"
    [[ -z "${ours["$x"]:-}" ]] && (( ${#besides[@]} < 50 )) && brought "$x" || continue
    # One's own allowlists are the team's where the form has them. But a branch can write that
    # form as well, so they are named there too, in other words.
    if [[ "$x" == allowlist-*.d/custom.txt && "$form_was" == *+allowlists ]]; then own_lists+=("$x"); else besides+=("$x"); fi
  done
  # What the launcher resolves against the launch directory ($PWD, the
  # .ai-containers that moves) would name another directory after the move, or
  # none: a relative EXTRA_MOUNTS entry or pointer. And a working directory other
  # than the project itself leaves the project's mounts unknown here.
  # EXTRA_MOUNTS and REPOS are the project's and, where the shell exports them,
  # the shell's too (em_sh, rp_sh): the launcher reads the shell's over the
  # project's files, and those files are what it reads once the shell's is gone.
  local e d v k i lf="$src_dot/sandbox.local.env"
  local -a em=() em_sh=() em_from=()
  read -r -d '' -a em < <(prj_env "$src_dot" EXTRA_MOUNTS) || true
  for e in ${em[@]+"${em[@]}"}; do em_from+=("$lf"); done
  if [[ -n "${_prj_shell[EXTRA_MOUNTS]+x}" ]]; then
    read -r -d '' -a em_sh <<<"${_prj_shell[EXTRA_MOUNTS]}" || true
    for e in ${em_sh[@]+"${em_sh[@]}"}; do em+=("$e"); em_from+=("your shell"); done
  fi
  for i in "${!em[@]}"; do
    e="${em[i]}"; d="$(_prj_mount_dir "$e")"
    if [[ "$d" != /* && "$d" != '~'* ]]; then
      printf 'ERROR: the EXTRA_MOUNTS entry %s in %s is relative: the launcher resolves it against\n' "$(_ac_term "$e")" "$(_ac_term "${em_from[i]}")" >&2
      printf '       the launch directory, which moves, so it would name another directory. Make it absolute,\n' >&2
      printf '       then run this again. Nothing was changed.\n' >&2
      exit 1
    fi
  done
  for k in VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH; do
    v="$(_prj_env_get "$lf" "$k")"; v="${v%:ro}"; v="${v%:rw}"
    if [[ -n "$v" && "$v" != /* && "$v" != '~'* && "$v" != @* ]]; then
      printf 'ERROR: %s=%s in %s is relative: the launcher resolves it against the launch directory,\n' "$k" "$(_ac_term "$v")" "$(_ac_term "$lf")" >&2
      printf '       which moves, so it would name another directory. Make it absolute, then run this again.\n' >&2
      printf '       Nothing was changed.\n' >&2
      exit 1
    fi
  done
  # Where its containers work: in the folder that the setup lies in, or, named by an
  # absolute SANDBOX_WORKDIR, in a project elsewhere (apart). home: they work in <new-dir>
  # from now on, since that is the project.
  local apart="" home="" wd=""
  v="$(_prj_env_get "$lf" SANDBOX_WORKDIR)"
  # shellcheck disable=SC2088  # a literal ~, as sandbox.sh expands one
  case "$v" in
    ""|..|../) ;;
    /*|"~"|"~/"*)
      wd="$(proj_untilde "$v")"
      if (( moved )) || [[ ! "$wd" -ef "$old_root" ]]; then apart=1; fi
      if [[ "$(_prj_phys "$wd")" == "$(_prj_phys "$new_root")" ]]; then home=1; fi ;;
    *)
      printf 'ERROR: SANDBOX_WORKDIR=%s in %s: mv handles only a project whose working directory is\n' "$(_ac_term "$v")" "$(_ac_term "$lf")" >&2
      printf '       the project itself (..), or a folder that is named by its absolute path. Set it to one of\n' >&2
      printf '       them or remove it, move, then set it again. Nothing was changed.\n' >&2
      exit 1 ;;
  esac
  local t_wd; t_wd="$(_ac_term "$wd")"
  if [[ -n "$apart" && "$works" == --mount-old ]]; then
    printf 'ERROR: containers of this setup work in %s already, and not in %s: there is nothing to mount\n' "$t_wd" "$t_old" >&2
    printf '       beside. Leave out --mount-old. Nothing was changed.\n' >&2
    exit 1
  fi
  # What a container writes to must not hold the launcher, and the project has to lie beside it.
  nests() {   # <project>: said, rc 0, where <new-dir> lies in it or holds it
    if _prj_within "$(_prj_phys "$new_root")" "$(_prj_phys "$1")" || proj_holds "$1" "$new_root"; then
      printf 'ERROR: %s lies in the project, %s, where an agent could write it; refusing.\n' "$t_new" "$(_ac_term "$1")" >&2
    elif _prj_within "$(_prj_phys "$1")" "$(_prj_phys "$new_root")" || proj_holds "$new_root" "$1"; then
      printf 'ERROR: %s holds the project, %s; the container files need a folder beside it; refusing.\n' "$t_new" "$(_ac_term "$1")" >&2
    else return 1; fi
    printf '       Nothing was changed.\n' >&2
  }
  if [[ -n "$apart" && -z "$home" ]] && nests "$wd"; then exit 1; fi
  if ! docker volume ls --quiet >/dev/null 2>&1; then
    printf 'ERROR: docker cannot be reached, so neither the project'"'"'s running containers nor its working\n' >&2
    printf '       copies can be checked; refusing. Start docker and run this again.\n' >&2
    exit 1
  fi
  _prj_refuse_running "" "$old_root" changed
  _prj_refuse_running "" "$new_root" changed
  # Its sets of copies: sets_from, the folder that belongs to the old place, and
  # sets_to, the one the new place gets. It has one already where a run was cut
  # short after it had carried them, or where another project once lived: launches
  # from there will use that one, whoever made it.
  local sets_from="" sets_to="" sets_none="" sets_dot="$old_dot" as_copy="" n_sets
  _prj_sets_look changed "$new_dot" "$src_dot"
  sets_to="$COPIES_PROJECT"
  _prj_sets_look changed "$old_dot" "$src_dot"
  sets_from="$COPIES_PROJECT"
  # Both places have a folder. One that holds no set, as ./copies.sh gc leaves it, is
  # none, and goes (sets_none).
  if [[ -n "$sets_from" && -n "$sets_to" ]]; then
    local in_from in_to
    copies_sets; in_from="${COPIES_SETS[*]}"
    COPIES_PROJECT="$sets_to"; copies_sets; in_to="${COPIES_SETS[*]}"; COPIES_PROJECT="$sets_from"
    if [[ -z "$in_to" ]]; then sets_none="$sets_to"; sets_to=""
    elif [[ -z "$in_from" ]]; then sets_none="$sets_from"; sets_from=""
    else _prj_sets_both "$sets_from" "$in_from" "$sets_to" "$in_to" "$new_dot"; exit 1; fi
  fi
  if [[ -z "$sets_from" && -n "$sets_to" ]]; then COPIES_PROJECT="$sets_to"; sets_dot="$new_dot"; fi
  _prj_sets_take changed
  if [[ -n "$sets_from" ]]; then sets_to="$(_prj_sets_place "$new_dot" "$sets_none")" || exit 1; fi

  # What there is, and what becomes of it — gathered before anything changes.
  # The image: only one whose label is the old place's id goes (img_ok).
  local img="" id nid why="" img_ok=0 ip_path
  id="$(prj_id "$old_dot")" || id=""
  nid="$(prj_id "$new_dot")" || nid=""
  if _prj_has_env "$src_dot"; then
    img="$(prj_env "$src_dot" IMAGE_NAME ai-sandbox)"
    if why="$(_prj_image_why "$img" "$id")"; then img_ok=1
    elif [[ -n "$nid" ]] && _prj_image_why "$img" "$nid" >/dev/null; then why="it was built for the new place already"; fi
  fi
  ip_path="$(_prj_ip_path "$id")"

  # The working copies launched from under the old .ai-containers (or from under
  # an old root that is gone) take the name a launch from the new place uses.
  docker_volume_labels_load
  local wc ldir nl repo i line own o srst
  local -a wc_old=() wc_new=() wc_repo=() wc_ldir=() wc_was=() wc_done=() stay=() stay_why=()
  own="$(prj_owner)" || own=""
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    wc="${line%%|*}"
    # Another home's copy, or another project's: not this one's to carry.
    if [[ -n "${line#*|}" ]]; then
      repo="$(docker_volume_label "$wc" 'ai-containers.repo')"
      stay+=("$wc"); stay_why+=("($(_ac_term "${repo:-?}")) — stays: ${line#*|}"); continue
    fi
    ldir="$(docker_volume_label "$wc" 'ai-containers.launch-dir')"
    nl="$(_prj_rebase "$ldir" "$old_dot" "$new_dot")"
    if [[ -z "$nl" && ! -e "$old_root" ]]; then nl="$(_prj_rebase "$ldir" "$old_root" "$new_root")"; fi
    repo="$(docker_volume_label "$wc" 'ai-containers.repo')"
    if [[ -z "$nl" ]]; then
      stay+=("$wc"); stay_why+=("($(_ac_term "${repo:-?}")) — stays: launched from $(_ac_term "$ldir"), which does not move"); continue
    fi
    if [[ -z "$repo" ]]; then
      stay+=("$wc"); stay_why+=("— stays: it carries no ai-containers.repo label, so its new name cannot be told"); continue
    fi
    # A copy a launch is seeding, or whose seeding was cut short: its record is
    # kept by the volume's name, so a copy carried to a new name had none, and
    # the next launch from the new place mounted the partial checkout as seeded
    # (bugs review PRJ-32). Judged as a launch judges it: one still being seeded
    # refuses the move, and one cut short, never mounted and so holding no work,
    # stays, and the next launch from the new place seeds a fresh one.
    srst=0; _seed_rec_state "$(seed_record_path "$wc")" || srst=$?
    if (( srst == 1 )); then
      printf 'ERROR: the working copy %s is being seeded by a launch (pid %s) that has not finished;\n' "$(_ac_term "$wc")" "$(_ac_term "${_seed_rec_held%% *}")" >&2
      printf '       run this again once it has. Nothing was changed.\n' >&2
      exit 1
    elif (( srst == 2 )); then
      stay+=("$wc"); stay_why+=("($(_ac_term "$repo")) — stays: its seeding was cut short (a launch stopped while copying it), so it holds nothing to carry; the next launch from the new place seeds a fresh one"); continue
    fi
    wc_old+=("$wc"); wc_repo+=("$repo"); wc_ldir+=("$nl"); wc_was+=("$ldir")
    wc_new+=("$(repo_workcopy_volume_name "$repo" "$(workcopy_tag "$nl")")"); wc_done+=("")
  done < <(prj_workcopies "$old_root")
  # Two copies of one repo would take one new name: a launch through a link to
  # the project and one through its real path make two copies, which both move
  # to the one new launch directory. The second copy failed after the question,
  # undoing the first, on every run, with no word why (bugs review PRJ-14).
  local -A wc_taken=()
  local j
  for i in "${!wc_new[@]}"; do
    j="${wc_taken[${wc_new[i]}]:-}"
    if [[ -n "$j" ]]; then
      printf 'ERROR: the working copies %s (launched from %s) and\n' "$(_ac_term "${wc_old[j]}")" "$(_ac_term "${wc_was[j]}")" >&2
      printf '       %s (launched from %s) are of one repo, launched through two\n' "$(_ac_term "${wc_old[i]}")" "$(_ac_term "${wc_was[i]}")" >&2
      printf '       spellings of this project'"'"'s path, and would both become %s. Keep one: push\n' "$(_ac_term "${wc_new[i]}")" >&2
      printf '       what the other holds, remove it (docker volume rm <name>), then run this again. Nothing was changed.\n' >&2
      exit 1
    fi
    wc_taken[${wc_new[i]}]="$i"
  done
  # A container that uses an old copy, a stopped one too, makes docker refuse to
  # remove it once it is copied, after the setup has moved: asked now.
  local users urc
  for i in "${!wc_old[@]}"; do
    urc=0; users="$(_prj_vol_users "${wc_old[i]}" -a)" || urc=$?
    case "$urc" in
      1) ;;
      0) users="$(_ac_term "$(printf '%s' "$users" | tr '\n' ' ' | sed 's/ $//')")"
         printf 'ERROR: the working copy %s is used by the container(s) %s, and docker keeps a volume a\n' "$(_ac_term "${wc_old[i]}")" "$users" >&2
         printf '       container uses, stopped or not, so mv could not remove it once copied. Remove them first\n' >&2
         printf '       (docker rm %s; stop a running one before), then run this again. Nothing was changed.\n' "$users" >&2
         exit 1 ;;
      *) printf 'ERROR: docker could not list the containers, so whether one uses the working copy %s cannot\n' "$(_ac_term "${wc_old[i]}")" >&2
         printf '       be told; refusing. Nothing was changed.\n' >&2
         exit 1 ;;
    esac
  done
  if (( ${#wc_old[@]} )); then
    prj_seed_ready
    if [[ "$_prj_seed_state" != ok ]]; then
      printf 'ERROR: the seed helper image (%s) could not be had, so the working copies cannot be copied;\n' "$(_ac_term "$seed_image")" >&2
      printf '       refusing. Nothing was changed.\n' >&2
      exit 1
    fi
  fi
  # A new name already taken: by an exact copy, labelled for the new place, a run
  # cut short made — done; by anything else, refused: it may hold work too.
  for i in "${!wc_old[@]}"; do
    docker_volume_present "${wc_new[i]}" || continue
    o="$(docker_volume_label "${wc_new[i]}" 'ai-containers.owner')"
    if [[ "$(docker_volume_label "${wc_new[i]}" 'ai-containers.workcopy')" == 1 \
          && "$(docker_volume_label "${wc_new[i]}" 'ai-containers.repo')" == "${wc_repo[i]}" \
          && "$(docker_volume_label "${wc_new[i]}" 'ai-containers.launch-dir')" == "${wc_ldir[i]}" \
          && ( -z "$o" || "$o" == "$own" ) ]] \
       && prj_copy_check "${wc_old[i]}" "${wc_new[i]}"; then
      wc_done[i]=1; continue
    fi
    printf 'ERROR: the working copy %s would be copied to %s, which exists and is not an exact copy of it\n' \
      "$(_ac_term "${wc_old[i]}")" "$(_ac_term "${wc_new[i]}")" >&2
    printf '       (a launch from %s made it?); refusing. Nothing was changed. If it holds nothing you\n' "$t_ndot" >&2
    printf '       need, remove it (docker volume rm %s) and run this again.\n' "$(_ac_term "${wc_new[i]}")" >&2
    exit 1
  done

  # Containers work in the old root. They go on there (keep), or in <new-dir> with it
  # mounted beside. Asked only where there is a choice, and at a terminal: --yes alone is
  # what it always was, the second.
  local keep="" q_opt=""
  if [[ -z "$apart" && "$works" == --keep-workdir ]]; then
    if [[ ! -d "$old_root" ]]; then
      printf 'ERROR: %s is not there, so no container can go on working in it (--keep-workdir). Nothing was changed.\n' "$t_old" >&2; exit 1
    elif [[ ! -L "$old_root" ]] && _prj_only_dot "$old_root"; then
      printf 'ERROR: %s holds nothing else than its container files, so there is no project to go on working in\n' "$t_old" >&2
      printf '       (--keep-workdir). Nothing was changed.\n' >&2; exit 1
    elif nests "$old_root"; then exit 1; fi
    keep=1
  elif [[ -z "$apart" && -z "$works" && "$assume_yes" == 0 && -t 0 && -d "$old_root" ]] \
       && { [[ -L "$old_root" ]] || ! _prj_only_dot "$old_root"; } && ! nests "$old_root" 2>/dev/null; then
    printf 'Containers work in %s now. After the move they can\n' "$t_old"
    printf '  1) go on working there     (SANDBOX_WORKDIR)\n'
    printf '  2) work in %s, with %s mounted beside it, as for several repositories\n' "$t_new" "$t_old"
    while :; do
      read -r -p "[1]: " a || { printf '\nNothing was changed.\n' >&2; exit 1; }
      case "$a" in
        ""|1) keep=1 works=--keep-workdir; break ;;
        2) works=--mount-old; break ;;
        *) printf 'Enter 1 or 2.\n' >&2 ;;
      esac
    done
  fi
  # A command to run this again has to give the same: by then the setup lies at the new
  # place, and --yes alone would mount the project beside.
  if [[ -n "$works" ]]; then q_opt=" $works"; fi
  # The new sandbox.local.env: what is to stand there is tried here, before anything moves.
  # Where the line goes, containers work in the folder that the setup lies in from now on
  # (unsaid: its sandbox.env has to say so first). And where they go on in the project, a
  # sandbox.env that says so (said) would hide that the line was lost (project-init.sh).
  local workdir_to="" unsaid="" said=""
  if [[ -n "$keep" ]]; then
    workdir_to="$old_root"
    if [[ -e "$src_dot/sandbox.env" ]] && ! prj_works_unsaid "$src_dot"; then said=1; fi
    if ! prj_env_change "$src_dot" SANDBOX_WORKDIR "$old_root" check \
       || { [[ -n "$said" ]] && ! prj_env_change "$src_dot" SANDBOX_WORKDIR "" check sandbox.env; }; then
      printf '       Nothing was changed.\n' >&2; exit 1
    fi
  elif [[ -n "$home" || ( -z "$apart" && -n "$wd" ) ]]; then
    if prj_works_unsaid "$src_dot"; then unsaid=1; fi
    if ! prj_env_change "$src_dot" SANDBOX_WORKDIR "" check \
       || { [[ -n "$unsaid" ]] && ! prj_env_change "$src_dot" SANDBOX_WORKDIR .. check sandbox.env; }; then
      printf '       Nothing was changed.\n' >&2; exit 1
    fi
  fi
  # An EXTRA_MOUNTS entry for <new-dir> itself, where <new-dir> becomes the working folder:
  # what an earlier mv added, on the way back. Two mounts of one name would refuse each
  # launch. The shell's list is not this one's to change, and is judged below.
  local list_to="" dropped="" drop_copy=""
  if [[ -z "$keep" && ( -z "$apart" || -n "$home" ) ]]; then
    for i in "${!em[@]}"; do
      if [[ "${em_from[i]}" == "$lf" ]]; then
        d="$(_prj_mount_dir "${em[i]}")"
        if [[ "$(_prj_phys "${d/#\~/$HOME}")" == "$(_prj_phys "$new_root")" ]]; then
          dropped+="${dropped:+ }${em[i]}"; [[ "${em[i]}" != *:copy ]] || drop_copy=1
          unset "em[i]" "em_from[i]"
        else list_to+="${list_to:+ }${em[i]}"; fi
      fi
    done
    if [[ -n "$dropped" ]] && ! prj_env_change "$src_dot" EXTRA_MOUNTS "$list_to" check; then printf '       Nothing was changed.\n' >&2; exit 1; fi
  fi

  # The directory left behind: gone, left empty (removed once the rest is done),
  # inside <new-dir> (the container mounts it there), or added to EXTRA_MOUNTS —
  # unless an entry covers it. One that cannot be an entry (whitespace) is
  # refused: it is usually the project's code, and no edit could mount it. With
  # as_copy it is added to be copied, also where the container would see the
  # original without it; not where it cannot be an entry (no_copy): then what is
  # said here of a project without copies goes for it, with a WARNING.
  local rm_old_root=0 add_mount=0 cover="" cover_ro="" inside=0 sh_miss=0 sh_ro="" sh_plain="" no_copy=""
  if [[ -n "$apart" ]]; then
    # No container saw the folder that is left, so there is nothing to mount.
    if [[ -d "$old_root" && ! -L "$old_root" ]] && _prj_only_dot "$old_root"; then rm_old_root=1; fi
  elif [[ -d "$old_root" && -z "$keep" ]]; then
    if [[ "$(prj_env "$src_dot" SANDBOX_COPIES)" == on ]] || _prj_sets_have "$old_root"; then as_copy=1; fi
    if [[ -n "$as_copy" && "$old_root" == *[[:space:]]* ]]; then as_copy="" no_copy=1; fi
    if [[ ! -L "$old_root" ]] && _prj_only_dot "$old_root"; then rm_old_root=1
    elif [[ -z "$as_copy" ]] && { _prj_within "$old_root" "$new_root" || _prj_within "$(_prj_phys "$old_root")" "$(_prj_phys "$new_root")"; }; then inside=1
    elif ! prj_add_mount "$src_dot" "$old_root" check "${as_copy:+copy}"; then
      if [[ "$old_root" == *[[:space:]]* ]]; then
        printf '       It would have to be one for the container to still see it once its setup moves; rename\n' >&2
        printf '       that directory, or choose a <new-dir> that holds it.\n' >&2
      fi
      printf '       Nothing was changed.\n' >&2
      exit 1
    else
      cover="$PRJ_MOUNT_COVER"; cover_ro="$PRJ_MOUNT_RO"
      if [[ -z "$cover" ]]; then add_mount=1; fi
      # The shell's list is the one the launcher reads, and mv cannot write it.
      if [[ -n "${_prj_shell[EXTRA_MOUNTS]+x}" ]]; then
        if ! "_prj_mounts_cover${as_copy:+_copy}" "$old_root" ${em_sh[@]+"${em_sh[@]}"}; then
          sh_miss=1; sh_ro="$PRJ_MOUNT_RO"
        elif [[ -n "$as_copy" && "$PRJ_MOUNT_COVER" != *:copy ]]; then sh_miss=1; sh_plain="$PRJ_MOUNT_COVER"; fi
      fi
    fi
  fi
  # One name the launcher would mount twice under /workspace makes every launch
  # fail: the new root (the working directory), the old root if added, each
  # EXTRA_MOUNTS entry, each REPOS repo, and each pointer.
  local nb ob n_set pn self from
  local -a names=() whats=() rp=() nb_ok=()
  nb="$(_prj_base "$new_root")"; ob="$(_prj_base "$old_root")"
  local tag
  local -a rp_sh=() rp_from=()
  read -r -d '' -a rp < <(prj_env "$src_dot" REPOS) || true
  for e in ${rp[@]+"${rp[@]}"}; do rp_from+=(""); done
  if [[ -n "${_prj_shell[REPOS]+x}" ]]; then
    read -r -d '' -a rp_sh <<<"${_prj_shell[REPOS]}" || true
    for e in ${rp_sh[@]+"${rp_sh[@]}"}; do rp+=("$e"); rp_from+=(" (set in your shell)"); done
  fi
  # sh_em: the name is an entry of the shell's EXTRA_MOUNTS, which the launcher
  # never mounts together with sandbox.local.env's, where mv adds the old root.
  local -a sh_em=()
  for i in "${!em[@]}"; do
    tag=""; if [[ "${em_from[i]}" == "your shell" ]]; then tag=" (set in your shell)"; fi
    names+=("$(_prj_base "$(_prj_mount_dir "${em[i]}")")"); whats+=("the EXTRA_MOUNTS entry ${em[i]}$tag"); nb_ok+=("")
    sh_em+=("${tag:+1}")
  done
  for i in "${!rp[@]}"; do names+=("${rp[i]%%:*}"); whats+=("the REPOS repo ${rp[i]%%:*}${rp_from[i]}"); nb_ok+=(""); sh_em+=(""); done
  # The pointers, as the launch reads them — the shell's value over the project's
  # sandbox.local.env (prj_launch_env), a :ro or :rw taken off DOCS_PATH's and
  # ARCHITECTURE_REPO_PATH's (sandbox.sh: `parse_pointer_spec()`) — mount at
  # /workspace/vault, specs, docs and architecture, or, given as @name, at
  # /workspace/<name>. A host path that is the working directory itself is not
  # mounted again by any of the four (VAULT_PATH too, since bugs review LNCH-36),
  # so the new root does not clash with it; the old root added to EXTRA_MOUNTS
  # has no such exception.
  for k in VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH; do
    v="$(prj_launch_env "$src_dot" "$k")"
    [[ -n "$v" ]] || continue
    if [[ -n "${_prj_shell["$k"]+x}" ]]; then from="your shell"; else from="$lf"; fi
    self=""
    case "$k" in
      VAULT_PATH)
        pn=vault
        if [[ "$(_prj_phys "${v/#\~/$HOME}")" == "$(_prj_phys "$new_root")" ]]; then self=1; fi ;;
      *)
        if [[ "$k" != SPECS_PATH ]]; then case "$v" in *:ro) v="${v%:ro}" ;; *:rw) v="${v%:rw}" ;; esac; fi
        if [[ "$v" == @* ]]; then pn="${v#@}"
        else
          case "$k" in SPECS_PATH) pn=specs ;; DOCS_PATH) pn=docs ;; *) pn=architecture ;; esac
          if [[ "$(_prj_phys "${v/#\~/$HOME}")" == "$(_prj_phys "$new_root")" ]]; then self=1; fi
        fi ;;
    esac
    names+=("$pn"); whats+=("$k (set in $from)"); nb_ok+=("$self"); sh_em+=("")
  done
  n_set=${#names[@]}
  if (( add_mount )); then names+=("$ob"); whats+=("$old_root, which mv adds to EXTRA_MOUNTS"); nb_ok+=(""); fi
  # The new root against everything else mounted, unless it is not mounted itself; the old
  # root, when added, against what the project already mounts.
  for i in "${!names[@]}"; do
    [[ -z "$keep" && ( -z "$apart" || -n "$home" ) ]] || break
    if [[ "${names[i]}" == "$nb" && -z "${nb_ok[i]}" ]]; then
      printf 'ERROR: %s and %s would both be mounted at /workspace/%s, which the\n' "$t_new" "$(_ac_term "${whats[i]}")" "$(_ac_term "$nb")" >&2
      printf '       launcher refuses; refusing. Choose another <new-dir>. Nothing was changed.\n' >&2
      if (( add_mount && i == n_set )); then printf '       Or let containers go on working in %s: --keep-workdir\n' "$t_old" >&2; fi
      exit 1
    fi
  done
  for (( i = 0; add_mount && i < n_set; i++ )); do
    if [[ "${names[i]}" == "$ob" && -z "${sh_em[i]}" ]]; then
      printf 'ERROR: %s, which mv would add to EXTRA_MOUNTS, and %s would both be mounted at\n' "$t_old" "$(_ac_term "${whats[i]}")" >&2
      printf '       /workspace/%s, which the launcher refuses; refusing. Nothing was changed.\n' "$(_ac_term "$ob")" >&2
      exit 1
    fi
  done
  # The new root must be one that can be made, or written in.
  if (( ! moved )); then
    local up="$new_root"
    while [[ ! -e "$up" && "$up" != / ]]; do up="${up%/*}"; up="${up:-/}"; done
    if [[ ! -d "$up" || ! -w "$up" ]]; then
      printf 'ERROR: %s cannot be made or written in (%s is not a directory you can write); refusing.\n' "$t_new" "$(_ac_term "$up")" >&2
      exit 1
    fi
  fi

  printf 'About to move project %s to %s:\n' "$t_old" "$t_new"
  # <new-dir> registered already: another project, or this one moved there by
  # hand? Said first, with what names it.
  if (( new_reg )) && (( moved )); then
    printf 'WARNING: %s is a registered project already, IMAGE_NAME %s: mv takes its .ai-containers\n' \
      "$(_ac_term "$new_line")" "$(_ac_term "${img:-(none: it has no sandbox.env)}")"
    printf '         for this project'"'"'s, moved there by hand, and keeps one projects.conf line for it. If it is\n'
    printf '         another project, answer no.\n'
  elif (( new_reg )); then
    printf 'WARNING: %s is registered already, though it holds no .ai-containers: mv keeps that line for\n' "$(_ac_term "$new_line")"
    printf '         this project, and no other for it.\n'
  fi
  if (( moved )); then printf '  directory   %s (already there; nothing to move)\n' "$t_ndot"
  else printf '  directory   %s → %s\n' "$t_odot" "$t_ndot"; fi
  if (( rm_old_root )); then printf '  directory   %s (it holds nothing else once .ai-containers is moved)\n' "$t_old"; fi
  if (( ! moved )) && _prj_tracks_dot "$old_root"; then
    printf '  git         has these files: they show as deleted in %s, and go at everybody else'"'"'s next pull once you commit that\n' "$t_old"
  fi
  if (( ${#scripts[@]} )); then
    printf '  scripts     %s %d that are not as they are here, as in any project that was not synced for a while:\n' "$scripts_have" "${#scripts[@]}"
    printf '              %s. The ones from here take their place after the move (./sync-to-projects.sh)\n' "$(_prj_names "${scripts[@]}")"
  fi
  if (( ${#own_lists[@]} )); then
    printf '  allowlists  git has these of the project'"'"'s own, which go along: %s.\n' "$(_prj_names "${own_lists[@]}")"
    printf '              What stands in them is let through the firewall.\n'
  fi
  if (( ${#besides[@]} )); then
    printf 'WARNING: git has, or can have, %s file(s) that are not from ai-containers, and that a launch or a build\n' "$( (( ${#besides[@]} < 50 )) && printf '%s' "${#besides[@]}" || printf '50 or more')"
    printf '         uses: %s. They go along, and a sync leaves them. Look at them before you launch.\n' "$(_prj_names "${besides[@]}")"
  fi
  if (( anew )); then
    printf '  runme.sh    written anew, since %s; the old one goes to a backup beside it (runme.sh.pre-init)\n' "$(_ac_term "$anew_why")"
  fi
  if [[ -n "$home" ]]; then printf '  works in    %s, where the container files are then (SANDBOX_WORKDIR goes)\n' "$t_new"
  elif [[ -n "$keep$apart" ]]; then printf '  works in    %s (SANDBOX_WORKDIR, as before)\n' "$(_ac_term "${workdir_to:-$wd}")"; fi
  for e in $dropped; do printf '  EXTRA_MOUNTS - %s (the working folder again)\n' "$(_ac_term "$e")"; done
  if (( reg && ! new_reg )); then printf '  registry    %s → %s (projects.conf, the line rewritten)\n' "$t_old" "$t_new"
  elif (( reg )); then printf '  registry    %s (projects.conf, its line removed: %s is there already)\n' "$t_old" "$t_new"
  elif (( ! new_reg )); then printf '  registry    %s (projects.conf, added)\n' "$t_new"; fi
  if [[ -n "$ip_path" ]]; then
    printf '  registry    %s (image-projects.conf, once no image carries its id)\n' "$(_ac_term "$ip_path")"
  fi
  if [[ -z "$img" ]]; then _prj_image_unknown "$id" "$ip_path"
  elif (( img_ok )); then printf '  image       %s (removed; the next ./build.sh builds it again)\n' "$(_ac_term "$img")"
  else printf '  image       %s — kept: %s\n' "$(_ac_term "$img")" "$why"; fi
  for i in "${!wc_old[@]}"; do
    printf '  working copy %s (%s) → %s%s\n' "$(_ac_term "${wc_old[i]}")" "$(_ac_term "${wc_repo[i]}")" \
      "$(_ac_term "${wc_new[i]}")" "${wc_done[i]:+ (copied already; the old one is removed)}"
  done
  for i in "${!stay[@]}"; do printf '  working copy %s %s\n' "$(_ac_term "${stay[i]}")" "${stay_why[i]}"; done
  if [[ -n "$sets_none" ]]; then printf '  copies      %s — goes: no set is left in it\n' "$(_ac_term "$sets_none")"; fi
  if [[ -n "$sets_to" ]]; then
    copies_sets; n_sets="${#COPIES_SETS[@]}"
    if [[ -z "$sets_from" ]]; then
      printf '  copies      %s (%d set(s) of copies, which belong to the new place already)\n' "$(_ac_term "$sets_to")" "$n_sets"
    elif [[ "$sets_from" == "$sets_to" ]]; then
      printf '  copies      %s (its %d set(s) of copies; the folder keeps its name)\n' "$(_ac_term "$sets_from")" "$n_sets"
    else printf '  copies      %s → %s (its %d set(s) of copies)\n' "$(_ac_term "$sets_from")" "$(_ac_term "$sets_to")" "$n_sets"; fi
  fi
  while LC_ALL=C IFS= read -r line; do
    printf '  copies      %s — stays: its file .sets/project does not say which project it belongs to\n' "$(_ac_term "$line")"
  done < <(_prj_sets_unnamed "$old_dot")
  # gc removes the copies of a launch directory that is gone, and a project
  # moved by hand has one: run between the move and this, it took them.
  if (( ! reg && ! ${#wc_old[@]} )); then
    printf '  working copy none launched from %s is left to carry (./project.sh gc, run since the\n' "$t_old"
    printf '              move, would have removed them); mv registers the new place\n'
  fi
  # What goes into EXTRA_MOUNTS, as it is printed.
  local t_add="$t_old${as_copy:+:copy}"
  if (( add_mount )); then
    printf '  EXTRA_MOUNTS + %s (in %s/sandbox.local.env)\n' "$t_add" "$t_ndot"
    if [[ -n "$as_copy" ]]; then printf '              :copy, so that its containers go on working in copies of it\n'; fi
    if [[ -n "$cover_ro" ]]; then
      printf '              %s covers it read-only, and it was the read-write working directory\n' "$(_ac_term "$cover_ro")"
    fi
  elif [[ -n "$cover" ]]; then
    printf '  EXTRA_MOUNTS %s is already covered by %s\n' "$t_old" "$(_ac_term "$cover")"
    if [[ -n "$as_copy" && "$cover" != *:copy ]]; then
      printf 'WARNING: with that entry, %s is shared, and copies of it that sets hold stay unused: write %s\n' "$t_old" "$t_add"
      printf '         in its place.\n'
    fi
  elif (( inside )); then printf '  EXTRA_MOUNTS %s lies inside %s, which the container mounts: nothing to add\n' "$t_old" "$t_new"
  fi
  if [[ -n "$no_copy" ]] && (( ! rm_old_root )); then
    printf 'WARNING: %s holds whitespace, so that no EXTRA_MOUNTS entry can ask for a copy of it: containers\n' "$t_old"
    printf '         launched from the new place work in the directory itself, and copies that sets hold stay unused.\n'
  fi
  if [[ -n "$drop_copy" && "$(prj_env "$src_dot" SANDBOX_COPIES)" != on ]]; then
    printf 'WARNING: containers worked in copies of %s, by the mark :copy of that entry. For the working folder that is\n' "$t_new"
    printf '         SANDBOX_COPIES=on in sandbox.local.env; without it they work in the folder itself.\n'
  fi
  if [[ -n "$keep$apart" && -n "${_prj_shell[SANDBOX_WORKDIR]+x}" ]]; then
    printf 'WARNING: your shell exports SANDBOX_WORKDIR, which the launcher reads instead of sandbox.local.env:\n'
    printf '         containers launched from this shell work in what it names. mv cannot change your shell.\n'
  fi
  if (( sh_miss )); then
    printf 'WARNING: your shell exports EXTRA_MOUNTS, which the launcher reads instead of sandbox.local.env,\n'
    if [[ -n "$sh_plain" ]]; then
      printf '         and its entry %s shares that directory: write %s in its place, or launches from\n' "$(_ac_term "$sh_plain")" "$t_add"
      printf '         this shell leave the copies of it unused. mv cannot change your shell.\n'
    elif [[ -n "$as_copy" ]]; then
      printf '         and it does not hold %s: add it there, or launches from this shell leave the copies\n' "$t_add"
      printf '         of that directory unused. mv cannot change your shell.\n'
    elif [[ -n "$sh_ro" ]]; then
      printf '         and mounts %s only read-only (%s): add %s to it, or the container\n' "$t_old" "$(_ac_term "$sh_ro")" "$t_old"
      printf '         will not see that directory read-write. mv cannot change your shell.\n'
    else
      printf '         and it does not mount %s: add it there, or the container will not see that\n' "$t_old"
      printf '         directory. mv cannot change your shell.\n'
    fi
    for e in ${em_sh[@]+"${em_sh[@]}"}; do
      if [[ -z "$sh_plain" && "$(_prj_base "$(_prj_mount_dir "$e")")" == "$ob" ]]; then
        printf '         Its entry %s has the same basename, /workspace/%s: the launcher would refuse\n' "$(_ac_term "$e")" "$(_ac_term "$ob")"
        printf '         both, so that one has to go or be renamed first.\n'
        break
      fi
    done
  fi

  if ! confirm "Move all of the above?"; then
    printf 'Nothing was changed.\n' >&2
    exit 1
  fi
  # A launch during the question would find its setup gone under it.
  _prj_refuse_running " (it started after the listing)" "$old_root" changed
  _prj_refuse_running " (it started after the listing)" "$new_root" changed
  _prj_sets_again changed "$sets_dot" "$src_dot"
  if [[ -n "$sets_none" ]]; then
    local sets_now="$COPIES_PROJECT"
    COPIES_PROJECT="$sets_none"; copies_sets; COPIES_PROJECT="$sets_now"
    if (( ${#COPIES_SETS[@]} )); then _prj_sets_made changed; fi
  fi

  local fail=0 leftover=0 mrc=0 up2 old_int old_term old_hup
  # An interrupt, or a terminal that is closed (HUP), removes the temp copy a move across filesystems makes in
  # <new-dir> (it holds sandbox.local.env), and, until the old copies start to
  # go, the copies this run made, and gives the sets of copies back
  # (_prj_mv_undo). Set here and put back before this returns: project.sh is
  # sourced by tests, so never a global trap.
  _prj_mv_made=(); _prj_mv_making=""; _prj_mv_first=""; _prj_mv_undo=1; _prj_mv_landed=""; _prj_mv_cino=""; _prj_mv_sets=(); _prj_mv_sets_told=""
  _prj_mv_new="$new_root"; _prj_mv_cmd="./project.sh mv $q_old $q_new$q_opt"
  old_int="$(trap -p INT)"; old_term="$(trap -p TERM)"; old_hup="$(trap -p HUP)"
  trap '_prj_mv_interrupted 130' INT
  trap '_prj_mv_interrupted 143' TERM
  trap '_prj_mv_interrupted 129' HUP
  # 1. Copy the working copies, each checked. A failure undoes the copies made.
  for i in "${!wc_old[@]}"; do
    [[ -z "${wc_done[i]}" ]] || continue
    if ! prj_copy_volume "${wc_old[i]}" "${wc_new[i]}" "${wc_repo[i]}" "${wc_ldir[i]}"; then
      _prj_mv_undo=0; _prj_unmake ${_prj_mv_made[@]+"${_prj_mv_made[@]}"}
      printf 'ERROR: the working copy %s could not be copied (see above); nothing else was changed.\n' "$(_ac_term "${wc_old[i]}")" >&2
      exit 1
    fi
    _prj_mv_made+=("${wc_new[i]}"); _prj_mv_making=""
    printf 'Copied the working copy %s to %s, and checked the copy.\n' "$(_ac_term "${wc_old[i]}")" "$(_ac_term "${wc_new[i]}")"
  done
  #    The folder without a set says nothing but whose it was, so it is not put back.
  if [[ -n "$sets_none" ]] && ! ( COPIES_PROJECT="$sets_none"; _prj_sets_drop ); then
    _prj_mv_undo=0; _prj_unmake ${_prj_mv_made[@]+"${_prj_mv_made[@]}"}
    printf 'ERROR: %s has to go first (see above); nothing else was changed.\n' "$(_ac_term "$sets_none")" >&2
    exit 1
  fi
  #    Carry the sets of copies, undone the same way.
  if [[ -n "$sets_from" ]]; then
    if ! _prj_sets_carry "$sets_to" "$new_dot"; then
      _prj_mv_undo=0; _prj_sets_back; _prj_unmake ${_prj_mv_made[@]+"${_prj_mv_made[@]}"}
      printf 'ERROR: the sets of copies in %s could not be carried to %s; nothing else was changed.\n' "$(_ac_term "$sets_from")" "$(_ac_term "$sets_to")" >&2
      exit 1
    fi
    printf 'Carried the sets of copies: they are in %s, and belong to the new place.\n' "$(_ac_term "$sets_to")"
  fi
  # 2. Move the directory. A failure undoes the copies, and the directories
  #    mkdir -p made: the first of them is recorded, and all from <new-dir> up to
  #    it go, each only while empty.
  if (( ! moved )); then
    up2="$new_root"
    while [[ ! -e "$up2" && ! -L "$up2" && "$up2" != / ]]; do _prj_mv_first="$up2"; up2="${up2%/*}"; up2="${up2:-/}"; done
    if ! mkdir -p -- "$new_root"; then
      _prj_mv_undo=0; _prj_sets_back; _prj_rmdirs "$new_root" "$_prj_mv_first"
      _prj_unmake ${_prj_mv_made[@]+"${_prj_mv_made[@]}"}
      printf 'ERROR: could not make %s; nothing was changed.\n' "$t_new" >&2
      exit 1
    fi
    _prj_move_dot "$old_dot" "$new_root" || mrc=$?
    if (( mrc == 1 )); then
      _prj_mv_undo=0; _prj_sets_back; _prj_rmdirs "$new_root" "$_prj_mv_first"
      _prj_unmake ${_prj_mv_made[@]+"${_prj_mv_made[@]}"}
      printf 'ERROR: %s is not at %s (see above); the registry and the working copies are as they were.\n' "$t_odot" "$t_ndot" >&2
      exit 1
    fi
    printf 'Moved %s to %s.\n' "$t_odot" "$t_ndot"
    if (( mrc == 2 )); then
      printf 'ERROR: %s is checked and in place, but the old %s could not be removed entirely.\n' "$t_ndot" "$t_odot" >&2
      leftover=1
    fi
  fi
  # From here a new copy may be the only one: an interrupt leaves them.
  _prj_mv_undo=0; _prj_mv_sets=()
  if [[ -n "$sets_to" ]] && ! _prj_sets_rebase "$old_root" "$new_root"; then
    printf 'ERROR: %s cannot be written, so that the next launch would make copies anew. Fix that\n' "$(_ac_term "$sets_to/.sets")" >&2
    printf '       and run ./project.sh mv %s %s%s again.\n' "$q_old" "$q_new" "$q_opt" >&2
    exit 1
  fi
  # 3. The old working copies, each now copied and checked.
  for i in "${!wc_old[@]}"; do
    if docker volume rm "${wc_old[i]}" >/dev/null; then
      printf 'Removed the working copy %s (now %s).\n' "$(_ac_term "${wc_old[i]}")" "$(_ac_term "${wc_new[i]}")"
    else
      printf 'ERROR: could not remove the old working copy %s (in use?); %s is its checked copy.\n' \
        "$(_ac_term "${wc_old[i]}")" "$(_ac_term "${wc_new[i]}")" >&2
      fail=1
    fi
  done
  # 4. The launcher, before anybody starts it at the new place.
  if (( anew )); then
    arc=0; _prj_launcher_anew "$new_dot" "$(basename "$old_root")" write || arc=$?
    if (( arc > 1 )); then
      printf 'ERROR: %s/runme.sh can have come with a branch, and could not be written anew. Do not start it: remove it, and\n' "$t_ndot" >&2
      printf '       run ./project.sh mv %s %s%s again. The registry is not changed.\n' "$q_old" "$q_new" "$q_opt" >&2
      exit 1
    fi
  fi
  #    Where containers work: SANDBOX_WORKDIR, and an entry for the folder that is it now.
  #    sandbox.env first: cut short behind it, the next run still finds the line that goes,
  #    and a launch meanwhile says that no project folder is set.
  if [[ -n "$unsaid" ]]; then
    if ! prj_env_change "$new_dot" SANDBOX_WORKDIR .. write sandbox.env; then
      printf 'ERROR: %s/sandbox.env does not say yet that containers work in the project (see above), and\n' "$t_ndot" >&2
      printf '       the registry is not changed; fix that and run ./project.sh mv %s %s%s again.\n' "$q_old" "$q_new" "$q_opt" >&2
      exit 1
    fi
    printf 'Wrote SANDBOX_WORKDIR=.. into %s/sandbox.env.\n' "$t_ndot"
  fi
  if [[ -n "$said" ]]; then
    if ! prj_env_change "$new_dot" SANDBOX_WORKDIR "" write sandbox.env; then
      printf 'ERROR: %s/sandbox.env still says that containers work in %s (see above), and\n' "$t_ndot" "$t_new" >&2
      printf '       the registry is not changed; fix that and run ./project.sh mv %s %s%s again.\n' "$q_old" "$q_new" "$q_opt" >&2
      exit 1
    fi
    printf 'Took SANDBOX_WORKDIR=.. out of %s/sandbox.env.\n' "$t_ndot"
  fi
  if [[ -n "$keep" || -n "$home" || ( -z "$apart" && -n "$wd" ) ]] && ! prj_env_change "$new_dot" SANDBOX_WORKDIR "$workdir_to" write \
     || { [[ -n "$dropped" ]] && ! prj_env_change "$new_dot" EXTRA_MOUNTS "$list_to" write; }; then
    printf 'ERROR: %s/sandbox.local.env does not say yet where containers work (see above), and the\n' "$t_ndot" >&2
    printf '       registry is not changed; fix that and run ./project.sh mv %s %s%s again.\n' "$q_old" "$q_new" "$q_opt" >&2
    exit 1
  fi
  if [[ -n "$keep" ]]; then printf 'Wrote SANDBOX_WORKDIR=%s into %s/sandbox.local.env.\n' "$t_old" "$t_ndot"; fi
  #    The directory it left, in EXTRA_MOUNTS.
  if (( add_mount )); then
    if ! prj_add_mount "$new_dot" "$old_root" write "${as_copy:+copy}"; then
      printf 'ERROR: %s is not in EXTRA_MOUNTS yet (see above), and the registry is not changed;\n' "$t_old" >&2
      printf '       fix that and run ./project.sh mv %s %s%s again.\n' "$q_old" "$q_new" "$q_opt" >&2
      exit 1
    fi
    if [[ -n "$PRJ_MOUNT_COVER" ]]; then
      printf 'EXTRA_MOUNTS already covers %s (%s).\n' "$t_old" "$(_ac_term "$PRJ_MOUNT_COVER")"
    else
      printf 'Added %s to EXTRA_MOUNTS in %s/sandbox.local.env.\n' "$t_add" "$t_ndot"
    fi
  fi
  # Said again here, not at the end, which a later failure would skip.
  if (( sh_miss )); then
    if [[ -n "$sh_plain" ]]; then
      printf 'WARNING: write %s for %s in the EXTRA_MOUNTS your shell exports: the launcher reads that one, not\n' "$t_add" "$(_ac_term "$sh_plain")" >&2
    else printf 'WARNING: add %s to the EXTRA_MOUNTS your shell exports: the launcher reads that one, not\n' "$t_add" >&2; fi
    printf '         %s/sandbox.local.env.\n' "$t_ndot" >&2
  fi
  # 5. The registry.
  if (( reg && ! new_reg )); then
    prj_conf_replace "$PRJ_ROOT" "$new_root" || exit 1
    printf 'Rewrote %s as %s in projects.conf.\n' "$t_old" "$t_new"
  elif (( reg )); then
    prj_conf_remove "$PRJ_ROOT" || exit 1
    printf 'Removed %s from projects.conf (%s is there already).\n' "$t_old" "$t_new"
  elif (( ! new_reg )); then
    prj_conf_add "$new_root" || exit 1
    printf 'Added %s to projects.conf.\n' "$t_new"
  fi
  #    The scripts, by a sync of its own process, and looked at afterwards. One that fails takes
  #    nothing back: the setup is where it belongs, and only not to be started yet.
  local unsynced=""
  say_unsynced() {
    printf 'ERROR: the scripts in %s are still those that git has. The move itself is done, but do\n' "$t_ndot" >&2
    printf '       not launch there, and leave git in the old place as it is, before this has gone through:\n' >&2
    printf '         ./sync-to-projects.sh %s\n' "$q_new" >&2
  }
  if (( ${#scripts[@]} )); then
    printf 'Putting the scripts from here in the place of those that git has:\n'
    "$BASH" "$_here/sync-to-projects.sh" "$new_root" < /dev/null || unsynced=1
    src_dot="$new_dot"
    for x in "${scripts[@]}"; do if [[ ! -e "$new_dot/$x" ]] || not_ours "$x"; then unsynced=1; fi; done
    [[ -z "$unsynced" ]] || say_unsynced
  fi
  #    In a repository, the line that keeps the files out of it, as each sync adds it: before
  #    the next one, a git add -A would take them all.
  #    A setup of which git keeps something says that in its own ignore file, and gets no such
  #    line; what stands there is to keep the private files out, as after each sync.
  local form="" frc=0; proj_git_form "$new_dot" form || frc=$?
  if [[ -n "$form" ]] || (( frc == 2 )); then ensure_inner_gitignore "$new_dot"; fi
  ensure_ai_containers_ignored "$new_root"
  # 6. The image built for the old place, then its image-projects.conf line once
  #    no image carries the old id: with the line gone and the image still there,
  #    build.sh would refuse to replace it (ENV-8).
  local rebuilt=0
  if (( img_ok )); then
    prj_image_remove "$img" "$id"
    rebuilt="$PRJ_IMAGE_REMOVED"
  fi
  _prj_settings_record "$id" "$nid" "$lsum" "$new_dot"
  if [[ -n "$id" && -n "$ip_path" ]] && ! _prj_ip_drop "$id" "$ip_path"; then
    printf '       Run ./project.sh mv %s %s%s again to finish.\n' "$q_old" "$q_new" "$q_opt" >&2
    exit 1
  fi
  if (( rebuilt )); then
    printf 'NOTE: the next ./build.sh (runme.sh runs it) builds %s again, from the cache.\n' "$(_ac_term "$img")"
  fi
  # 7. The old root it left empty, after the image: removed even when the image
  #    stays, since build.sh's check walks up from the old .ai-containers to the
  #    nearest directory there is, and refuses where that is empty (a drive not
  #    mounted looks so) — the old root kept empty would be that directory.
  #    Nor while the scripts are not from here yet: where git has them is how a run again tells.
  if (( rm_old_root && ! leftover )) && [[ -z "$unsynced" ]]; then
    if [[ -d "$old_root" && ! -L "$old_root" ]] && rmdir -- "$old_root" 2>/dev/null; then
      printf 'Removed the empty directory %s.\n' "$t_old"
    else
      printf 'NOTE: %s was not removed: it is not empty now. Add it to EXTRA_MOUNTS if the container should see it.\n' "$t_old" >&2
    fi
  fi
  # An image kept with the old place's id that build.sh would still refuse to
  # replace — its walk ends on an empty directory — is said, with the way out:
  # asked of build.sh's own check (ai_containers_retag_check).
  if (( img_ok && ! rebuilt )) && ! ai_containers_retag_check "$img" "$(_prj_phys "$new_dot")" >/dev/null 2>&1; then
    printf 'NOTE: the next ./build.sh will refuse to replace %s, which was built for the old place: remove\n' "$(_ac_term "$img")"
    printf '      the container that keeps it (docker ps -a --filter ancestor=%s), then docker rmi %s.\n' \
      "$(_ac_term "$img")" "$(_ac_term "$img")"
  fi
  # 8. A repository the old root is, which recorded the files that moved.
  #    The commands that take them out of git come once the scripts are from here, as above.
  if [[ -z "$unsynced" && -d "$old_root" ]] && _prj_tracks_dot "$old_root"; then
    printf 'NOTE: %s'"'"'s repository tracks .ai-containers/; those files now show as deleted there.\n' "$t_old"
    printf '      To commit that:\n'
    local gd="" cdir=""
    if _proj_gitdir "$old_root" gd && _proj_common "$gd" cdir; then proj_git_caution "$cdir"; fi
    printf '  git -C %s rm -r -q --cached -- .ai-containers\n' "$q_old"
    printf "  git -C %s commit -m 'Move the container files out' -- .ai-containers\\n" "$q_old"
  fi
  if (( leftover )); then
    printf 'ERROR: what is left of %s is only a copy of %s now: remove it by hand.\n' "$t_odot" "$t_ndot" >&2
  fi
  if (( fail )); then
    if (( leftover )); then
      printf 'ERROR: not every old working copy could be removed (see above); once that leftover is gone, run\n' >&2
    else
      printf 'ERROR: not every old working copy could be removed (see above); once they can be, run\n' >&2
    fi
    printf '       ./project.sh mv %s %s%s again to remove them.\n' "$q_old" "$q_new" "$q_opt" >&2
  fi
  if [[ -n "$unsynced" ]]; then say_unsynced; fi
  if (( fail || leftover )) || [[ -n "$unsynced" ]]; then exit 1; fi
  eval "${old_int:-trap - INT}"; eval "${old_term:-trap - TERM}"; eval "${old_hup:-trap - HUP}"
  printf 'OK: moved project %s to %s.\n' "$t_old" "$t_new"
}

# _prj_mv_interrupted <status>: cmd_mv's INT, TERM and HUP trap — the temp copy a move
# across filesystems was making in <new-dir> goes. Once the checked copy of
# .ai-containers is at <new-dir> (_prj_mv_landed, confirmed by its inode), it is
# the setup: the copies stay, and what is left of the old directory is named as
# a leftover (PRJ-12). Before that, the sets of copies, which are carried and not
# copied, go back to the old place; and while no old working copy has gone yet
# (_prj_mv_undo), the copies this run made go too, the one it was making
# included, and the directories mkdir -p made while they are empty: the old
# copies hold the work, and a run again makes them anew. What was done before
# is above.
_prj_mv_made=(); _prj_mv_making=""; _prj_mv_first=""; _prj_mv_undo=0; _prj_mv_new=""; _prj_mv_cmd=""; _prj_mv_landed=""; _prj_mv_cino=""
# _prj_mv_has_landed: .ai-containers, or its checked copy, is at <new-dir>.
_prj_mv_has_landed() { [[ -n "$_prj_mv_landed" ]] && _prj_landed "$_prj_mv_cino" "${_prj_mv_new%/}/.ai-containers"; }
_prj_mv_interrupted() {
  local -a undo=()
  # This has to come to its end, or a project is left in two places: also where the
  # terminal is gone, so that each printf fails, and where another signal comes. That
  # is ignored, not caught: Ctrl-C signals the whole group, and the mv and the rm that
  # do the work here would get the default action back, and die of it.
  set +e; trap '' PIPE INT TERM HUP
  if [[ -n "$_prj_mv_tmp" ]]; then rm -rf -- "$_prj_mv_tmp"; _prj_mv_tmp=""; fi
  printf '\nERROR: interrupted; what was done is listed above, and no temporary copy is left in %s.\n' "$(_ac_term "$_prj_mv_new")" >&2
  # The checked copy had landed and the old directory was being removed: the
  # copy is the setup, and its working copies stay; a run again takes them as
  # done once the leftover is gone (PRJ-12).
  if _prj_mv_has_landed; then
    if [[ -e "$_prj_mv_landed" || -L "$_prj_mv_landed" ]]; then
      printf '       %s is in place, the checked copy of %s, which is now a\n' "$(_ac_term "${_prj_mv_new%/}/.ai-containers")" "$(_ac_term "$_prj_mv_landed")" >&2
      printf '       leftover, whole or in part. Remove it, then run %s\n' "$_prj_mv_cmd" >&2
      printf '       again to finish whatever is left of the move:\n' >&2
      printf '         rm -rf %s\n' "$(_prj_q "$_prj_mv_landed")" >&2
    else
      printf '       %s is in place. Run %s again to finish whatever is left of\n' "$(_ac_term "${_prj_mv_new%/}/.ai-containers")" "$_prj_mv_cmd" >&2
      printf '       the move.\n' >&2
    fi
    exit "$1"
  fi
  _prj_sets_back
  # What follows asks docker, which can hang. A signal has to end that again, and that
  # alone: this goes on, and names the working copy that stays. The EXIT trap ignores
  # signals anew.
  trap ':' INT TERM HUP
  if (( _prj_mv_undo )); then
    _prj_mv_undo=0
    undo=(${_prj_mv_made[@]+"${_prj_mv_made[@]}"})
    if [[ -n "$_prj_mv_making" ]] && docker volume inspect "$_prj_mv_making" >/dev/null 2>&1; then undo+=("$_prj_mv_making"); fi
    if (( ${#undo[@]} )); then _prj_unmake "${undo[@]}"; fi
    _prj_rmdirs "$_prj_mv_new" "$_prj_mv_first"
    printf '       The old working copies are as they were; run %s again to move the project.\n' "$_prj_mv_cmd" >&2
  fi
  exit "$1"
}

# _prj_rmdirs <dir> <top>: remove <dir> and each directory above it up to <top>,
# each only while it is empty — what one mkdir -p made, <top> its first. Nothing
# when <top> is empty (mkdir -p made nothing).
_prj_rmdirs() {
  local d="$1"
  [[ -n "$2" ]] || return 0
  while rmdir -- "$d" 2>/dev/null; do
    [[ "$d" != "$2" ]] || break
    d="${d%/*}"
  done
  return 0
}

# ── git: what git keeps of container files that lie in the project ──

# _prj_names <name>...: them for one line of a listing, ten and then a count.
_prj_names() {
  local out="" i
  for (( i = 1; i <= $# && i <= 10; i++ )); do out+="${out:+, }$(_ac_term "${!i}")"; done
  if (( $# > 10 )); then out+=" and $(( $# - 10 )) more"; fi
  printf '%s' "$out"
}

# cmd_git <project> [nothing | settings | everything] [--allowlists]: shows the form in
# which git keeps the project's .ai-containers (project-files.sh: `proj_git_form()`), and
# what git has otherwise; or changes it. It writes the two ignore files, .ai-containers/'s
# and the root's, and prints the git commands for the rest. No git runs in the project: its
# settings name programs, and an agent can have written them. Nothing else on disk changes.
cmd_git() {
  local arg="" to="" lists="" a
  for a in "$@"; do
    case "$a" in
      --allowlists) lists=1 ;;
      -*) printf 'ERROR: unknown flag %s\n' "$(_ac_term "$a")" >&2; exit 1 ;;
      *) if [[ -z "$arg" ]]; then arg="$a"
         elif [[ -z "$to" ]]; then to="$a"
         else printf 'ERROR: unexpected argument %s\n' "$(_ac_term "$a")" >&2; exit 1; fi ;;
    esac
  done
  [[ -n "$arg" ]] || { printf 'ERROR: usage: ./project.sh git <project> [nothing | settings | everything] [--allowlists]\n' >&2; exit 1; }
  case "$to" in
    ""|nothing|settings|everything) ;;
    *) printf 'ERROR: git keeps nothing, settings or everything of the container files, not %s\n' "$(_ac_term "$to")" >&2; exit 1 ;;
  esac
  if [[ -n "$lists" && "$to" != settings && "$to" != everything ]]; then
    printf 'ERROR: --allowlists goes with settings or everything\n' >&2; exit 1
  fi
  prj_resolve "$arg"
  local root dot t_root t_dot wd="" gd="" cdir="" form="" frc=0 rc=0 f
  root="$(_prj_strip "$PRJ_ROOT")"; dot="${root%/}/.ai-containers"; t_root="$(_ac_term "$root")"; t_dot="$(_ac_term "$dot")"
  if [[ ! -d "$dot" || -L "$dot" ]]; then printf 'ERROR: %s is not there, or is a link.\n' "$t_dot" >&2; exit 1; fi
  if proj_workdir_of "$dot" wd; then
    printf 'git keeps nothing: the container files of %s are in a folder of their own, %s.\n' "$(_ac_term "$(proj_untilde "$wd")")" "$t_root"
    [[ -n "$to" ]] || return 0
    printf 'ERROR: git can keep them where they are in the project: ./project.sh mv %s %s\n' "$(_prj_q "$root")" "$(_prj_q "$(proj_untilde "$wd")")" >&2
    exit 1
  fi
  _proj_gitdir "$root" gd || rc=$?
  if (( rc == 1 )); then
    if [[ -z "$to" ]]; then printf 'git keeps nothing: %s is no repository (it has no .git of its own).\n' "$t_root"; return 0; fi
    printf 'ERROR: %s is no repository (it has no .git of its own).\n' "$t_root" >&2; exit 1
  fi
  if (( rc != 0 )) || ! _proj_common "$gd" cdir; then
    printf 'ERROR: what git has of %s cannot be told: %s.\n' "$t_dot" "${_proj_why:-its git directory cannot be read}" >&2; exit 1
  fi
  rc=0; _proj_index_tracks "$gd" "$cdir" || rc=$?
  if (( rc == 2 )) || { (( rc == 0 )) && [[ -z "$_proj_tracked" ]]; }; then
    printf 'ERROR: what git has of %s cannot be told: %s.\n' "$t_dot" "${_proj_why:-git read its index only in part}" >&2; exit 1
  fi
  local -a tracked=() files=() lacks=() besides=()
  local -A has=() keeps=()
  if (( rc == 0 )); then mapfile -t tracked <<<"${_proj_tracked%$'\n'}"; fi
  for f in ${tracked[@]+"${tracked[@]}"}; do has["$f"]=1; done
  proj_git_form "$dot" form || frc=$?

  # what_differs <form>: fills lacks and besides, by the names that are there.
  what_differs() {
    lacks=(); besides=(); files=(); keeps=()
    if [[ -n "$1" && "$1" != nothing ]]; then proj_git_files "$dot" "$1" files; fi
    for f in ${files[@]+"${files[@]}"}; do
      keeps[".ai-containers/$f"]=1
      if [[ -z "${has[".ai-containers/$f"]:-}" ]]; then lacks+=("$f"); fi
    done
    # No form has container.env, but a team can share it (git add -f). Then it is not one to go,
    # but where git is to keep nothing.
    for f in ${tracked[@]+"${tracked[@]}"}; do
      if [[ "$f" == .ai-containers/container.env && -n "$1" && "$1" != nothing ]]; then continue; fi
      if [[ -z "${keeps["$f"]:-}" ]]; then besides+=("${f#.ai-containers/}"); fi
    done
  }
  if [[ -z "$to" ]]; then
    if (( frc == 2 )); then printf '%s/.gitignore names a form that this version does not know.\n' "$t_dot"
    elif (( frc != 0 )); then printf 'ERROR: %s/.gitignore could not be read.\n' "$t_dot" >&2; exit 1
    elif [[ -n "$form" ]]; then
      case "${form%+*}" in settings) a="the settings" ;; *) a="everything" ;; esac
      printf 'git keeps %s of %s%s.\n' "$a" "$t_dot" "$([[ "$form" != *+* ]] || printf ', with your own allowlists')"
      what_differs "$form"
      if (( ${#lacks[@]} )); then printf '  git does not have: %s\n' "$(_prj_names "${lacks[@]}")"; fi
      if (( ${#besides[@]} )); then printf '  git has besides: %s\n' "$(_prj_names "${besides[@]}")"; fi
      if [[ -n "${has[".ai-containers/container.env"]:-}" ]]; then printf '  git has container.env as well, which somebody added by hand.\n'; fi
    elif (( ${#tracked[@]} )); then printf 'git has files of %s, and no form says which: it was given them by hand.\n' "$t_dot"
    else printf 'git keeps nothing of %s.\n' "$t_dot"; fi
    printf 'To change that: ./project.sh git %s nothing | settings | everything [--allowlists]\n' "$(_prj_q "$root")"
    return 0
  fi

  local want="$to${lists:++allowlists}" gi_was gi_now
  what_differs "$want"
  # By the rules, and not by the line that names the form: behind that a branch can have let a
  # private name through, or taken the * out.
  if [[ "$want" == "${form:-nothing}" && "$frc" == 0 ]] && if [[ "$want" == nothing ]]; then (( ${#tracked[@]} == 0 )); else proj_git_write "$dot" "$want" is; fi; then
    printf 'That is so already.\n'
    (( ${#lacks[@]} + ${#besides[@]} )) || return 0
  else
    if ! proj_dest_pin "$dot" || ! proj_git_write "$dot" "$want"; then
      printf 'ERROR: could not write %s/.gitignore. Nothing was changed.\n' "$t_dot" >&2; exit 1
    fi
    proj_dest_unpin
    printf 'Wrote %s/.gitignore for it.\n' "$t_dot"
  fi
  gi_was="$( { cksum < "$root/.gitignore"; } 2>/dev/null)" || gi_was=none
  if [[ "$want" == nothing ]]; then ensure_ai_containers_ignored "$root" leaves; else proj_root_line_drop "$root"; fi
  gi_now="$( { cksum < "$root/.gitignore"; } 2>/dev/null)" || gi_now=none
  what_differs "$want"                                       # .gitignore itself is there now
  if (( ${#besides[@]} == 0 && ${#lacks[@]} == 0 )) && [[ "$want" == nothing && "$gi_was" == "$gi_now" ]]; then return 0; fi
  printf 'Now give that to git, and commit it:\n'
  proj_git_caution "$cdir"
  if (( ${#besides[@]} )); then printf '    git -C %q rm -r -q --cached -- .ai-containers\n' "$root"; fi
  if [[ "$want" != nothing ]]; then proj_git_add_command "$root" "$want" after; fi
  # Whichever run changed it, and git may not have been given that yet; of one that it has as it
  # is, git add takes nothing.
  if [[ -f "$root/.gitignore" ]]; then printf '    git -C %q add -- .gitignore\n' "$root"; fi
  if (( ${#besides[@]} )); then
    printf 'That takes %d file(s) out of git; they stay in this folder. But at the next pull, git removes them at your\n' "${#besides[@]}"
    printf 'colleagues'"'"', and here when you switch to an older branch and back. This brings them back:\n'
    printf '    ./project-init.sh <project>\n'
    if [[ -n "${has[".ai-containers/container.env"]:-}" ]]; then
      printf 'But not container.env, which leaves git with that command too. If your team shares that file, look at what\n'
      printf 'is in it, since it can hold a token, and keep it with this before you commit:\n'
      printf '    git -C %q add -f -- .ai-containers/container.env\n' "$root"
    fi
  fi
}

# ── gc: what points at projects that are gone ──

# _prj_maybe_unmounted <path>: why <path>, which is not there, may only look
# gone — the reason printed, rc 0 — or rc 1 when it is gone. The judgement
# ai_containers_retag_check() makes before it replaces an image built for a path
# that is not there (ENV-9), walked the same way: from the nearest directory
# above <path> that does exist, a drive that is not mounted looks like that
# directory EMPTY (its mount point stays) or a removable-media root
# (_ac_removable_root: the mount point went with the drive); and a path under a
# directory that cannot be searched only looks absent. Emptiness by a glob,
# which follows a link as the path does and has no failure to mistake for
# "empty". A path that is not absolute cannot be judged at all, and a walk up it
# would never end. Unlike the retag check's, these paths are logical (a
# projects.conf root, a launch directory is $PWD after runme.sh's cd), so the
# walk can meet a link: one that leads nowhere (~/work -> /media/<user>/Drive/work,
# the drive not mounted) keeps the path, named, where walking past it to a
# directory that holds something read it as gone. Its target is not followed.
_prj_maybe_unmounted() {
  local up t
  if [[ "$1" != /* ]]; then printf 'it is not an absolute path, so where it is cannot be told'; return 0; fi
  up="$(_prj_strip "$1")"; up="${up%/*}"
  while [[ -n "$up" && ! -e "$up" ]]; do
    if [[ -L "$up" ]]; then
      printf 'it may only look gone: %s is a link to something that is not there' "$(_ac_term "$up")"; return 0
    fi
    up="${up%/*}"
  done
  [[ -n "$up" && -d "$up" ]] || return 1
  t="$(_ac_term "$up")"
  if [[ ! -x "$up" ]]; then printf 'it may only look gone: %s cannot be searched' "$t"; return 0; fi
  [[ -r "$up" ]] || return 1
  if _ac_removable_root "$up"; then
    printf 'it may be on a drive that is not mounted: %s is where removable drives are mounted' "$t"; return 0
  fi
  if ( shopt -s nullglob dotglob; _pu_e=("$up"/*); (( ${#_pu_e[@]} == 0 )) ); then
    printf 'it may be on a drive that is not mounted: %s is empty' "$t"; return 0
  fi
  return 1
}

# _prj_reg_bad <file>: why gc does not read that registry — a link, which
# _prj_rewrite would refuse to rewrite once copies and images were gone, or one
# that is not a regular file or cannot be read — printed, rc 0; rc 1 when it may
# be read, or is not there.
_prj_reg_bad() {
  if [[ -L "$1" ]]; then printf 'it is a link'; return 0; fi
  [[ -e "$1" ]] || return 1
  if [[ ! -f "$1" ]]; then printf 'it is not a regular file'; return 0; fi
  if [[ ! -r "$1" ]]; then printf 'it cannot be read'; return 0; fi
  return 1
}

# _prj_vol_users <volume> [-a]: the running containers that mount it — with -a,
# every container that does, stopped ones too — one name per line; rc 0 when any
# does, 1 when none, 2 when docker could not list them — never read as none,
# which is what docker_volume_in_use() makes of a failure.
_prj_vol_users() {
  local out
  out="$(docker ps ${2:+"$2"} --filter "volume=$1" --format '{{.Names}}' 2>/dev/null)" || return 2
  [[ -n "$out" ]] || return 1
  printf '%s\n' "$out"
}

# _prj_id_images <id>: the local images whose ai-containers.project label is
# <id>, one reference per line, each once: repository:tag for each tag of a
# tagged one, the image id for one with none (the image a later build replaced,
# which a container kept then). By reference, not by id: docker rmi refuses an
# id that more than one tag names, without --force. rc 1 when docker could not
# list them.
_prj_id_images() {
  local out line ref
  local -A seen=()
  out="$(docker images --filter "label=ai-containers.project=$1" --format '{{.ID}} {{.Repository}}:{{.Tag}}' 2>/dev/null)" || return 1
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    ref="${line#* }"
    if [[ "$ref" == "$line" || "$ref" == *'<none>'* ]]; then ref="${line%% *}"; fi
    [[ -z "${seen["$ref"]+x}" ]] || continue
    seen["$ref"]=1
    printf '%s\n' "$ref"
  done <<< "$out"
  return 0
}

# _prj_copies_dirs: each folder for the copies that this home uses, one a line,
# once: the one this run's settings name, the default, and
# those of registered projects. Two can be one, spelled in two ways, on a disk
# that takes x and X for one. One that a launch would refuse is left out. The last
# line is END: without it a child has died, and these are not all of them.
_prj_copies_dirs() {
  local r d known
  local -a dirs=()
  while LC_ALL=C IFS= read -r d; do
    if [[ "$d" == END ]]; then printf 'END\n'; return 0; fi
    for known in ${dirs[@]+"${dirs[@]}"}; do [[ ! "$known" -ef "$d" ]] || continue 2; done
    dirs+=("$d"); printf '%s\n' "$d"
  done < <({
    copies_dir || true
    SANDBOX_COPIES_DIR="" copies_dir || true
    while LC_ALL=C IFS= read -r r; do
      [[ "$r" != END ]] || { printf 'END\n'; break; }
      # Each has something to say, so nothing at all comes from a child that has died.
      r="$(_prj_strip "$r")"; [[ -n "$r" ]] || break
      r+="/.ai-containers"
      [[ -d "$r" ]] || continue
      d="$(prj_env "$r" SANDBOX_COPIES_DIR -)"; [[ -n "$d" ]] || break
      SANDBOX_COPIES_DIR="${d#-}" copies_dir || true
    done < <(prj_roots && printf 'END\n')
  } 2>/dev/null)
}

# cmd_gc [--all] [--yes]: remove what points at projects that are gone — the
# projects.conf lines whose project has no .ai-containers, this home's working
# copies launched from a directory that is gone, and the images built for a
# path image-projects.conf maps that is gone, then those lines once no image
# carries their id, and the sets of copies (SANDBOX_COPIES) whose launcher
# directory is gone — after listing all of it, with what each working copy would
# lose, and what is kept: a path that may only look gone (a drive not mounted, a
# directory that cannot be searched), a working copy a container uses, a
# .ai-containers that is a link. A docker daemon can be shared by several homes
# (Docker Desktop's, by every WSL distro), and a launch dir that is gone here may
# be there in another: a copy whose ai-containers.owner is another home's is
# kept, and one with no owner label (made before there was one) is offered only
# under a path this home's registries know — a projects.conf root, gone or not,
# or a project image-projects.conf maps. --all offers those too. A set of copies
# with unfinished work, or that could not be looked at, is asked about by itself,
# and --yes leaves it. One that a container works in is kept, whichever home
# started that: two WSL distros can have their copies on one disk. An
# image-projects.conf line's id is the one it records: the path it maps is
# gone, and the id is what the images carry. Ordered as rm is, so a failure
# part-way leaves what a re-run needs: the working copies and the sets (one that
# cannot be removed stops it), the images, the image-projects.conf lines, the
# projects.conf lines.
cmd_gc() {
  local assume_yes=0 all=0 a
  for a in "$@"; do
    case "$a" in
      --yes|-y) assume_yes=1 ;;
      --all) all=1 ;;
      -*) printf 'ERROR: unknown flag %s\n' "$(_ac_term "$a")" >&2; exit 1 ;;
      *) printf 'ERROR: unexpected argument %s (usage: ./project.sh gc [--all] [--yes])\n' "$(_ac_term "$a")" >&2; exit 1 ;;
    esac
  done
  if ! docker volume ls --quiet >/dev/null 2>&1; then
    printf 'ERROR: docker cannot be reached, so neither the working copies nor the images can be checked;\n' >&2
    printf '       refusing. Start docker and run this again.\n' >&2
    exit 1
  fi
  # What is gone, and what is kept — gathered before anything goes. Every value
  # printed comes from a file or a label, so through _ac_term.
  local -a kept=() pdrop=() imgs=() img_ids=() img_lines=() ipd=() ipd_path=() copies=() copy_desc=() copy_from=() risks=()
  # known: the paths this home's registries name, in both spellings, for the
  # copies with no owner label.
  local -a known=()
  local r root dot why t

  # 1. projects.conf: a line whose project has no .ai-containers.
  local -A seen=()
  if why="$(_prj_reg_bad "$prj_conf")"; then
    kept+=("  registry    $(_ac_term "$prj_conf") — not read: $why")
  else
    while LC_ALL=C IFS= read -r r; do
      [[ -z "${seen["$r"]+x}" ]] || continue
      seen["$r"]=1
      root="$(_prj_strip "$r")"; dot="${root%/}/.ai-containers"; t="$(_ac_term "$r")"
      if [[ "$root" == /* ]]; then known+=("$root" "$(_prj_phys "$root")"); fi
      if [[ "$root" == /* && -L "$dot" ]]; then
        kept+=("  registry    $t (projects.conf) — kept: its .ai-containers is a link, which ./project.sh rm and mv refuse")
      elif [[ "$root" == /* && -d "$dot" ]]; then
        continue
      elif why="$(_prj_maybe_unmounted "$dot")"; then
        if [[ "$root" == /* ]]; then why+="; if it is gone for good, ./project.sh rm $(_prj_q "$r") removes its line"; fi
        kept+=("  registry    $t (projects.conf) — kept: $why")
      else
        pdrop+=("$r")
      fi
    done < <(prj_roots)
  fi

  # 2. image-projects.conf: an id whose every line maps a path that is gone. Its
  #    images go first, and the line once none carries the id (_prj_ip_drop).
  local line id path refs ref kp
  local -a ip_ids=()
  local -A ip_st=() ip_why=() ip_p=()
  if why="$(_prj_reg_bad "$image_projects_file")"; then
    kept+=("  registry    $(_ac_term "$image_projects_file") — not read: $why")
  elif [[ -f "$image_projects_file" ]]; then
    while LC_ALL=C IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%$'\r'}"
      [[ "$line" == *'|'* && "$line" != '#'* ]] || continue
      id="${line%%|*}"; path="${line#*|}"
      [[ -n "$id" ]] || continue
      # The project a path names: the root its .ai-containers is in.
      if [[ "$path" == /?* ]]; then
        kp="$(_prj_strip "$path")"; kp="${kp%/.ai-containers}"
        known+=("$kp" "$(_prj_phys "$kp")")
      fi
      if [[ -z "${ip_st["$id"]+x}" ]]; then ip_ids+=("$id"); ip_st["$id"]=gone; ip_p["$id"]="$path"; fi
      if [[ "$path" == /* ]] && [[ -e "$path" || -L "$path" ]]; then
        ip_st["$id"]=live
      elif [[ "${ip_st["$id"]}" == gone ]] && why="$(_prj_maybe_unmounted "$path")"; then
        ip_st["$id"]=kept; ip_why["$id"]="$why"; ip_p["$id"]="$path"
      fi
    done < "$image_projects_file"
  fi
  for id in ${ip_ids[@]+"${ip_ids[@]}"}; do
    path="${ip_p["$id"]}"; t="$(_ac_term "$path")"
    case "${ip_st["$id"]}" in
      kept)
        if refs="$(_prj_id_images "$id")"; then
          while IFS= read -r ref; do
            if [[ -n "$ref" ]]; then kept+=("  image       $(_ac_term "$ref") (built for $t) — kept: ${ip_why["$id"]}"); fi
          done <<< "$refs"
        fi
        kept+=("  registry    $t (image-projects.conf) — kept: ${ip_why["$id"]}") ;;
      gone)
        if ! refs="$(_prj_id_images "$id")"; then
          kept+=("  registry    $t (image-projects.conf) — kept: docker could not list the images that carry its id")
          continue
        fi
        while IFS= read -r ref; do
          [[ -n "$ref" ]] || continue
          if why="$(_prj_image_why "$ref" "$id")"; then
            imgs+=("$ref"); img_ids+=("$id"); img_lines+=("  image       $(_ac_term "$ref") (built for $t, which is gone)")
          else
            kept+=("  image       $(_ac_term "$ref") — kept: $why")
          fi
        done <<< "$refs"
        ipd+=("$id"); ipd_path+=("$path") ;;
    esac
  done

  # 3. The working copies launched from a directory that is gone — this home's,
  #    or, unlabelled, under a path it knows; any with --all — unless it may only
  #    look gone or a container uses the copy (or docker cannot tell).
  local v ldir repo desc users urc own o whose from
  local -a lforms=() pforms=()
  own="$(prj_owner)" || own=""
  docker_volume_labels_load
  while IFS= read -r v; do
    [[ -n "$v" ]] || continue
    ldir="$(docker_volume_label "$v" 'ai-containers.launch-dir')"
    [[ "$ldir" == /* ]] || continue
    if [[ -e "$ldir" || -L "$ldir" ]]; then continue; fi
    repo="$(docker_volume_label "$v" 'ai-containers.repo')"
    o="$(docker_volume_label "$v" 'ai-containers.owner')"
    lforms=("$ldir" "$(_prj_phys "$ldir")")
    whose=""
    if [[ -n "$o" && "$o" != "$own" ]]; then whose="made by another home or user on this docker"
    elif [[ -z "$o" ]] && ! { (( ${#known[@]} )) && _prj_within_any lforms known; }; then
      whose="unlabelled, under no path this home knows"
    fi
    desc="$(_ac_term "$v") ($(_ac_term "${repo:-?}"), launched from $(_ac_term "$ldir"))"
    if [[ -n "$whose" ]] && (( ! all )); then kept+=("  working copy $desc — kept: $whose (./project.sh gc --all offers it)"); continue; fi
    if [[ -n "$whose" ]]; then desc="${desc%)}; $whose)"; fi
    if why="$(_prj_maybe_unmounted "$ldir")"; then kept+=("  working copy $desc — kept: $why"); continue; fi
    # A stopped container that references it makes docker volume rm fail, which
    # would stop gc before every image and registry line, on every run: kept,
    # named (3). The re-check after the question asks about running ones only: a
    # stopped one that appears meanwhile fails the volume rm, which stops gc
    # before the images and registry lines, as a re-run needs.
    urc=0; users="$(_prj_vol_users "$v")" || urc=$?
    if (( urc == 1 )); then
      urc=0; users="$(_prj_vol_users "$v" -a)" || urc=$?
      if (( urc == 0 )); then urc=3; fi
    fi
    # From a project gc drops the line of: a project moved by hand, mv would
    # carry this copy.
    from=""
    for r in ${pdrop[@]+"${pdrop[@]}"}; do
      # shellcheck disable=SC2034  # read through a nameref by _prj_within_any
      pforms=("$(_prj_strip "$r")" "$(_prj_phys "$r")")
      if _prj_within_any lforms pforms; then from="$r"; break; fi
    done
    case "$urc" in
      1) copies+=("$v"); copy_desc+=("$desc"); copy_from+=("$from") ;;
      0) kept+=("  working copy $desc — kept: a running container uses it ($(_ac_term "$(printf '%s' "$users" | tr '\n' ' ' | sed 's/ $//')"))") ;;
      3) kept+=("  working copy $desc — kept: a stopped container uses it ($(_ac_term "$(printf '%s' "$users" | tr '\n' ' ' | sed 's/ $//')")); docker rm it first") ;;
      *) kept+=("  working copy $desc — kept: docker could not list the running containers, so whether one uses it cannot be told") ;;
    esac
  done < <(repo_workcopy_volumes)
  local i risk at_risk=0
  # Once for every copy; a seed image that cannot be had makes them "not checked".
  if (( ${#copies[@]} )); then prj_seed_ready; fi
  for i in "${!copies[@]}"; do
    if risk="$(prj_copy_risk "${copies[i]}")"; then :; else at_risk=$((at_risk + 1)); fi
    risks[i]="$risk"
  done

  # 4. The sets of copies whose launcher directory is gone, unless it may only look
  #    gone or somebody has the set. sf: their folders. sf_go and sf_work: the
  #    numbers with nothing unfinished in them, and the others. sf_gone: the listing
  #    of what goes, sf_ask: of what is asked about by itself.
  local dir f n rc who text held hint nodocker
  local -A with=()
  local -a sets=() sf=() sf_go=() sf_work=() sf_gone=() sf_ask=() dirs=()
  mapfile -t dirs < <(_prj_copies_dirs)
  if (( ${#dirs[@]} == 0 )) || [[ "${dirs[-1]}" != END ]]; then
    printf 'ERROR: the folders for the copies could not be listed, so nothing was removed. Run this again.\n' >&2
    exit 1
  fi
  unset 'dirs[-1]'
  for dir in ${dirs[@]+"${dirs[@]}"}; do
    for f in "$dir"/*/; do
      f="${f%/}"; t="$(_ac_term "$f")"
      [[ -d "$f/.sets" && ! -L "$f" && ! -L "$f/.sets" ]] || continue
      if ! _copies_read "$f/.sets/project" || [[ "$_copies_text" != /* ]]; then
        kept+=("  copies      $t — kept: its file .sets/project does not say which project it belongs to"); continue
      fi
      path="$_copies_text"
      if [[ -e "$path" || -L "$path" ]]; then continue; fi
      root="${path%/.ai-containers}"
      if why="$(_prj_maybe_unmounted "$path")"; then kept+=("  copies      $t (of $(_ac_term "$root")) — kept: $why"); continue; fi
      COPIES_PROJECT="$f"; held=""
      i="${#sf[@]}"; sf+=("$f"); sf_go+=(""); sf_work+=(""); sf_gone+=(""); sf_ask+=("")
      copies_sets; sets=("${COPIES_SETS[@]}")
      with=() nodocker=""
      if (( ${#sets[@]} )); then
        _prj_sets_until_exit
        users="$(_prj_sets_containers any)" || nodocker=1
        while IFS='|' read -r n who; do if [[ -n "$n" ]]; then with["$n"]="$who"; fi; done <<< "$users"
      fi
      for n in "${sets[@]}"; do
        why=""
        if [[ -n "$nodocker" ]]; then why="docker could not list the running containers, so whether one uses it cannot be told"
        elif [[ -n "${with["$n"]:-}" ]]; then why="in use by $(_ac_term "${with["$n"]}")"
        else
          rc=0; copies_hold "$n" || rc=$?
          if (( rc != 0 )); then
            why="it could not be taken"
            if who="$(copies_holder "$n")"; then why="$(copies_is "$who")"; fi
          fi
        fi
        if [[ -n "$why" ]]; then
          held=1; kept+=("$(printf '  %-11s %s — kept: %s' "set $n" "$t/$n" "$why")"); continue
        fi
        rc=0; _prj_set_look "$n" || rc=$?
        if [[ -n "${_prj_set_elsewhere["$COPIES_PROJECT/$n"]}" ]]; then
          why="its volume"; for text in "${COPIES_IN_VOLUME[@]}"; do [[ "$text" != elsewhere* ]] || { read -r _ text who <<< "$text"; why="its volume $text is in the Docker $who, and another one answers here"; [[ "$text" != "?" ]] || why="its volume is not on record"; break; }; done
          held=1; kept+=("$(printf '  %-11s %s — kept: %s' "set $n" "$t/$n" "$(_ac_term "$why")")"); why=""; continue
        fi
        if (( rc == 0 )); then sf_go[i]+=" $n"; sf_gone[i]+="$_prj_set_text"$'\n'
        else sf_work[i]+=" $n"; sf_ask[i]+="$_prj_set_text"$'\n'; fi
      done
      why="which is gone"; if [[ -d "$root" ]]; then why="whose .ai-containers is gone"; fi
      text="  copies      $t (the sets of copies of $(_ac_term "$root"), $why)"$'\n'
      hint="              If $(_ac_term "$root") was moved rather than deleted, answer no and run ./project.sh mv $(_prj_q "$root") <new-dir>,"$'\n'
      hint+="              which carries its sets of copies to the new place."$'\n'
      if [[ -n "${sf_ask[i]}" ]]; then sf_ask[i]="$text${sf_ask[i]}$hint"; fi
      if [[ -n "${sf_gone[i]}" || ( -z "${sf_ask[i]}" && -z "$held" ) ]]; then sf_gone[i]="$text${sf_gone[i]}$hint"; fi
    done
  done
  local ask_gone ask_work="" take_work=""
  ask_gone="$(printf '%s' ${sf_gone[@]+"${sf_gone[@]}"})"; ask_work="$(printf '%s' ${sf_ask[@]+"${sf_ask[@]}"})"

  if (( ${#kept[@]} )); then
    printf 'Kept:\n'
    printf '%s\n' "${kept[@]}"
  fi
  local go=1
  if (( ${#pdrop[@]} + ${#imgs[@]} + ${#ipd[@]} + ${#copies[@]} == 0 )) && [[ -z "$ask_gone" ]]; then go=0; fi
  if (( ! go )) && [[ -z "$ask_work" ]]; then
    printf 'Nothing to collect.\n'
    return 0
  fi
  if (( go )); then printf 'About to remove:\n'; fi
  for r in ${pdrop[@]+"${pdrop[@]}"}; do
    t="$(_ac_term "$r")"
    printf '  registry    %s (projects.conf: it has no .ai-containers)\n' "$t"
    printf '              If %s was moved rather than deleted, answer no and run ./project.sh mv %s <new-dir>:\n' "$t" "$(_prj_q "$r")"
    printf '              gc would remove the working copies launched from it, which mv carries to the new\n'
    printf '              place; after gc, mv only registers the new place.\n'
  done
  for line in ${img_lines[@]+"${img_lines[@]}"}; do printf '%s\n' "$line"; done
  for i in "${!ipd[@]}"; do
    printf '  registry    %s (image-projects.conf, once no image carries its id)\n' "$(_ac_term "${ipd_path[i]}")"
  done
  for i in "${!copies[@]}"; do
    printf '  working copy %s — %s\n' "${copy_desc[i]}" "${risks[i]}"
    if [[ -n "${copy_from[i]}" ]]; then
      printf '              From %s, listed above: if it was moved, answer no and run ./project.sh mv, which\n' "$(_ac_term "${copy_from[i]}")"
      printf '              carries this copy to the new place.\n'
    fi
  done
  if (( at_risk )); then printf '%d working cop(y/ies) at risk or not checked.\n' "$at_risk"; fi
  if [[ -n "$ask_gone" ]]; then printf '%s\n' "$ask_gone"; fi
  if [[ -n "$ask_work" ]]; then
    printf 'With unfinished work, or not checked, and so asked about by themselves:\n%s\n' "$ask_work"
  fi

  if (( go )) && ! confirm "Remove everything listed under About to remove?"; then
    printf 'Nothing was removed.\n' >&2
    exit 1
  fi
  if [[ -n "$ask_work" ]]; then
    if (( assume_yes )); then
      printf -- '--yes does not remove unfinished work: these sets stay. Run ./project.sh gc without it to be asked about them.\n'
    elif confirm "Remove the sets with unfinished work too?"; then take_work=1
    elif (( ! go )); then
      printf 'Nothing was removed.\n' >&2
      exit 1
    fi
  fi
  if (( ! go )) && [[ -z "$take_work" ]]; then return 0; fi
  # A launch during the question (a project moved by hand, launched from where
  # it is now, reattaching nothing — or a sibling container) would lose its copy.
  for v in ${copies[@]+"${copies[@]}"}; do
    urc=0; users="$(_prj_vol_users "$v")" || urc=$?
    case "$urc" in
      1) ;;
      0) printf 'ERROR: a container started using the working copy %s after the listing: %s. Stop it first;\n' \
           "$(_ac_term "$v")" "$(_ac_term "$(printf '%s' "$users" | tr '\n' ' ' | sed 's/ $//')")" >&2
         printf '       nothing was removed.\n' >&2
         exit 1 ;;
      *) printf 'ERROR: docker could not list the running containers, so whether one uses the working copy %s\n' "$(_ac_term "$v")" >&2
         printf '       cannot be told; refusing. Nothing was removed.\n' >&2
         exit 1 ;;
    esac
  done

  # A container of another home does not see that this run has the set.
  for i in "${!sf[@]}"; do
    COPIES_PROJECT="${sf[i]}"; text=" ${sf_go[i]}${take_work:+${sf_work[i]}} "
    [[ "$text" == *[0-9]* ]] || continue
    if ! users="$(_prj_sets_containers any)"; then
      printf 'ERROR: docker could not list the running containers, so whether one works in the sets of copies in\n' >&2
      printf '       %s cannot be told; refusing. Nothing was removed.\n' "$(_ac_term "$COPIES_PROJECT")" >&2
      exit 1
    fi
    while IFS='|' read -r n who; do
      [[ -n "$n" && "$text" == *" $n "* ]] || continue
      printf 'ERROR: a container started using set %s of %s after the listing: %s. Stop it first;\n' "$n" "$(_ac_term "$COPIES_PROJECT")" "$(_ac_term "$who")" >&2
      printf '       nothing was removed.\n' >&2
      exit 1
    done <<< "$users"
    read -r -a sets <<< "$text"
    _prj_sets_unchanged "${sets[@]}"
  done

  # 1. The working copies. A failure stops everything: the images and registry
  #    lines stay, so a re-run lists them again.
  for v in ${copies[@]+"${copies[@]}"}; do
    if ! docker volume rm "$v" >/dev/null; then
      printf 'ERROR: could not remove the working copy %s (in use?). The images and registry lines listed\n' "$(_ac_term "$v")" >&2
      printf '       are kept; run ./project.sh gc again once it can be.\n' >&2
      exit 1
    fi
    printf 'Removed the working copy %s.\n' "$(_ac_term "$v")"
  done
  #    The sets of copies, by the same rule.
  for i in "${!sf[@]}"; do
    COPIES_PROJECT="${sf[i]}"
    read -r -a sets <<< "${sf_go[i]}${take_work:+${sf_work[i]}}" || true
    if ! _prj_sets_drop "${sets[@]}"; then
      printf 'ERROR: not every set of copies could be removed (see above). The images and registry lines\n' >&2
      printf '       listed are kept; run ./project.sh gc again once they can be.\n' >&2
      exit 1
    fi
  done
  # 2. The images (prj_image_remove checks each label again).
  for i in "${!imgs[@]}"; do prj_image_remove "${imgs[i]}" "${img_ids[i]}"; done
  # 3. The image-projects.conf lines, each once no image carries its id: an image
  #    left with the id and no line names nothing build.sh can judge (ENV-8).
  for i in "${!ipd[@]}"; do
    if ! _prj_ip_drop "${ipd[i]}" "${ipd_path[i]}"; then
      printf '       The projects.conf lines are kept; run ./project.sh gc again.\n' >&2
      exit 1
    fi
  done
  # 4. The projects.conf lines.
  for r in ${pdrop[@]+"${pdrop[@]}"}; do
    prj_conf_remove "$r" || exit 1
    printf 'Removed %s from projects.conf.\n' "$(_ac_term "$r")"
  done
  printf 'OK: removed what pointed at projects that are gone.\n'
}

# Sourced for its helpers (tests), not run: by behaviour, as in repo.sh.
(return 0 2>/dev/null) && return 0

case "${1:-}" in
  init)   shift; exec "$_here/project-init.sh" "$@" ;;
  report) shift; exec "$_here/ai-containers-report.sh" "$@" ;;
  sync)   shift; exec "$_here/sync-to-projects.sh" "$@" ;;
  rm)     shift; cmd_rm "$@" ;;
  mv)     shift; cmd_mv "$@" ;;
  gc)     shift; cmd_gc "$@" ;;
  git) shift; cmd_git "$@" ;;
  -h|--help|help|"") usage ;;
  *) printf 'ERROR: unknown command: %s\n\n' "$1" >&2; usage >&2; exit 1 ;;
esac
