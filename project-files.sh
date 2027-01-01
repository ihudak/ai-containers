#!/usr/bin/env bash
# project-files.sh — how project-init.sh and sync-to-projects.sh touch files in a
# project: sourced by both, never run. In a project's copy claude-permission-fix.sh
# sources it, for _proj_read and _proj_write: a container can write the settings that
# one changes too. So it is in AI_CONTAINERS_SHARED_FILES, unlike those two.
#
# One definition, two callers: ensure_ai_containers_ignored was kept as two
# copies a test compared, and both wrote the project's .gitignore by path.

# ── Project files: read once, write by rename ─────────────────────────────────
# The project root is the agent's to write, and so is its .ai-containers/ when
# that directory is itself a writable mount root (the launch allows it with a
# NOTE); the agent has your UID. So sync never opens a file there by path twice,
# never writes one by path, and never follows a link there (bugs review PRJ-10,
# and GAP-6's reviews for runme.sh): _proj_read opens a file once, checks that
# open is the regular file the path names, and copies it (bounded) to a private
# directory outside the project; everything is decided and built from that copy,
# and _proj_write creates a fresh name beside the file in one exclusive open,
# fills it through that open, and renames it over the file (a link there is
# replaced, not followed). Execute bits are set through that open too
# (/dev/fd/N); only where chmod cannot use it (not Linux) is the name re-checked
# and used, and that can add execute bits, never read or write ones.
# Not covered: a file swapped for a FIFO between the check and the open blocks
# the sync (bash cannot open without blocking).

# _proj_read FILE OUT [MAX] — copy FILE to OUT through one open; set
# _proj_perms to its rwx string. 0, or 1 (not a regular file, a link, the
# open is not the path's file, unreadable), or 2 (over MAX bytes, default 64 KiB).
_proj_perms=""

# _proj_fd_is PATH FD — 0 when PATH names the file open on FD. Linux's
# /dev/fd/N is a link into /proc, so -ef compares the file itself. macOS's is
# a node of fdescfs, whose stat carries fdescfs's device and only the inode of
# the open file, so -ef never matched there and every project was refused; there
# the inode is compared alone. A file swapped in on the same filesystem has
# another inode, and its inode is not the swapper's to pick.
_proj_fd_is() {
  local fd="/dev/fd/$2" a b
  [[ "$1" -ef "$fd" ]] && return 0
  [[ -L "$fd" ]] && return 1
  read -r a _ < <(ls -di "$1" 2>/dev/null) || return 1
  read -r b _ < <(ls -di "$fd" 2>/dev/null) || return 1
  [[ -n "$a" && "$a" == "$b" ]]
}

# _proj_fd_perms PATH FD — the rwx string of the file open on FD, which PATH
# names. fdescfs reports the descriptor's open mode (r--r--r-- for a read), not
# the file's, so off Linux the mode is read by name and the name checked again.
_proj_fd_perms() {
  local p
  if [[ -L "/dev/fd/$2" ]]; then
    ls -lnL "/dev/fd/$2" 2>/dev/null | cut -c2-10
    return
  fi
  p="$(ls -ln "$1" 2>/dev/null | cut -c2-10)" || return 1
  [[ ! -L "$1" ]] && _proj_fd_is "$1" "$2" && printf '%s\n' "$p"
}

_proj_read() {
  local f="$1" out="$2" max="${3:-65536}" fd size
  [[ -f "$f" && ! -L "$f" ]] || return 1
  # Braced: on a bare exec the 2>/dev/null would stay on the shell, and every
  # later error of the sync would vanish.
  { exec {fd}<"$f"; } 2>/dev/null || return 1
  if [[ ! -L "$f" && -f "/dev/fd/$fd" ]] && _proj_fd_is "$f" "$fd" \
     && head -c "$(( max + 1 ))" <&"$fd" > "$out" \
     && _proj_perms="$(_proj_fd_perms "$f" "$fd")" \
     && [[ "$_proj_perms" == [r-][w-]?[r-][w-]?[r-][w-]? ]]; then
    exec {fd}<&-
  else
    exec {fd}<&-; return 1
  fi
  size="$(wc -c < "$out" | tr -d ' ')"
  (( size <= max )) || return 2
  return 0
}

# _proj_write SRC FILE PERMS — put SRC's bytes at FILE with PERMS (rwx string).
_proj_write() {
  local src="$1" f="$2" p="$3" t um=0 x="" c i
  t="$(mktemp -u "$(dirname "$f")/.$(basename "$f").XXXXXX")" || return 1
  # Read and write bits through the umask of the create; execute bits after.
  for (( i = 0; i < 9; i++ )); do
    c="${p:i:1}"
    case "$i" in
      0|3|6) [[ "$c" == r ]] || um=$(( um | (0400 >> i) )) ;;
      1|4|7) [[ "$c" == w ]] || um=$(( um | (0400 >> i) )) ;;
      *)     [[ "$c" == [xst] ]] && x+="${x:+,}$(printf '%s' ugo | cut -c$(( i / 3 + 1 )))+x" ;;
    esac
  done
  # Right before the create, with nothing in between that starts a program.
  if ! _proj_dest_same; then
    printf 'ERROR: %s is no longer the directory this run started in (renamed, or replaced by a link); not writing %s\n' "$_proj_dest" "$f" >&2
    return 1
  fi
  # noclobber: O_EXCL on a name that does not exist, so a file or a link put
  # there meanwhile fails the create. An existing FIFO or device (or a link to
  # one) is opened without O_EXCL — bash allows that — but the name is a
  # mktemp -u one nothing else knows, and such a target fails the checks below
  # and is never renamed in. The open is kept: bytes and execute bits go through it.
  local w="" ok=1 old_umask had_c=""
  old_umask="$(umask)"; [[ "$-" == *C* ]] && had_c=1
  umask "$(printf '%o' "$um")"; set -C
  { exec {w}>"$t"; } 2>/dev/null || ok=0
  umask "$old_umask"; [[ -n "$had_c" ]] || set +C
  (( ok )) || return 1
  if [[ -L "$t" || ! -f "$t" ]] || ! _proj_fd_is "$t" "$w" || ! cat "$src" >&"$w"; then ok=0
  # /dev/fd/N is the opened file on Linux whatever the name now is; where chmod
  # cannot go through it, the name is checked to still be that file first.
  # Only a link is gone through: chmod on macOS's fdescfs node reckons u+x from
  # the descriptor's mode (-w------- for this write) and sets the file to that.
  elif [[ -n "$x" ]] && ! { [[ -L "/dev/fd/$w" ]] && chmod "$x" "/dev/fd/$w" 2>/dev/null; } \
       && ! { [[ ! -L "$t" ]] && _proj_fd_is "$t" "$w" && chmod "$x" "$t" 2>/dev/null; }; then ok=0
  fi
  exec {w}>&-
  if (( ok )) && _proj_replace "$t" "$f"; then return 0; fi
  [[ -f "$t" && ! -L "$t" ]] && rm -f "$t"
  return 1
}

# _proj_replace TMP FILE — rename TMP over FILE without following FILE if
# it has become a link meanwhile. A plain `mv` moves INTO a directory a link
# there points at; GNU's -T and BSD's -h replace the link itself instead.
_proj_replace() {
  mv -T -f "$1" "$2" 2>/dev/null && return 0
  # BSD mv -h replaces a link, but moves INTO a real directory and succeeds,
  # where GNU's -T refuses; a directory planted there is a failed write.
  [[ -d "$2" && ! -L "$2" ]] && return 1
  mv -h -f "$1" "$2" 2>/dev/null
}

# _perms_of FILE — FILE's rwx string (a file of this engine's, not a project's).
_perms_of() { ls -lnL "$1" 2>/dev/null | cut -c2-10; }

# _perms_new — the rwx string a new file gets under the current umask.
_perms_new() {
  local m i out="" bits=rwxrwxrwx
  m=$(( 0666 & ~$(umask) ))
  for (( i = 0; i < 9; i++ )); do
    if (( m & (0400 >> i) )); then out+="${bits:i:1}"; else out+=-; fi
  done
  printf '%s' "$out"
}

# _proj_note_skip FILE WHAT — say FILE was left alone because it is a link,
# not a regular file, or over _proj_read's bound, so WHAT did not happen.
_proj_note_skip() {
  printf '  NOTE: %s is a link, not a regular file, or too large to read, so %s: %s\n' "$(basename "$1")" "$2" "$1"
}

# Ensure the project's root .gitignore ignores its .ai-containers/ working copy.
# The per-project .ai-containers/ is a synced copy of the central repo and the
# launcher embeds machine-specific absolute paths (EXTRA_MOUNTS), so it should
# not be committed to the project. A project that already TRACKS .ai-containers/
# (any file under it in the git index) is left untouched — no ignore rule is added,
# so a deliberately version-controlled working copy keeps working with no override.
# Idempotent, git-repos only; to keep an untracked copy under version control
# instead, remove the added line. AI_CONTAINERS_NO_GITIGNORE=1 skips this entirely.
#   git is asked nothing about the project's repository (bugs review GIT-29): its
# config can include a file the agent writes, whose core.fsmonitor check-ignore
# and ls-files ran on every sync, a FIFO index hung every sync, and on a Mac
# without the Command Line Tools they opened the installer. So the work tree is
# a .git at the project's root (a project nested in an enclosing repository, a
# monorepo directory, has none of its own and gets no line; a .git that is a
# link is not followed); "already ignored" is a line of the root .gitignore, of
# info/exclude or of your global excludes file, as written here or plainly
# spelled (a broader pattern that covers it gets the line once more); and
# "tracked" is the index read with no repository, bounded, and only where git
# runs (_proj_index_tracks). Where that cannot be known, no line is added and a
# NOTE says why: the inner .ai-containers/.gitignore already keeps
# sandbox.local.env out.
# With a second argument the line is added although git still has files of the copy: they are
# about to leave it (project.sh git).
ensure_ai_containers_ignored() {
  local project_path="$1" gd="" cdir="" rc name
  [[ "${AI_CONTAINERS_NO_GITIGNORE:-0}" == "1" ]] && return 0
  name="$(basename "$project_path")"
  rc=0; _proj_gitdir "$project_path" gd || rc=$?
  (( rc != 1 )) || return 0
  if (( rc != 0 )); then _proj_gi_note "$_proj_why" "$name"; return 0; fi
  # A setup of which git keeps something says so itself, and that line would hide it all;
  # also before anything of it is committed, when the index says nothing yet.
  local form="" frc=0; proj_git_form "$project_path/.ai-containers" form || frc=$?
  if (( frc == 3 )); then _proj_gi_note "no temporary directory could be made" "$name"; return 0; fi
  if [[ -n "$form" ]] || (( frc == 2 )); then return 0; fi
  # The project's own file, in the agent's tree: built privately and renamed
  # in (PRJ-10). A link is left alone — git does not follow one either — and named.
  local gi="${project_path}/.gitignore" tmpd perms
  if [[ -L "$gi" || ( -e "$gi" && ! -f "$gi" ) ]]; then
    _proj_note_skip "$gi" "/.ai-containers/ is not added to it"; return 0
  fi
  # A temporary directory that cannot be made is named, as a write that fails
  # is; it returned 0 and said nothing (PRJ-25).
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { _proj_gi_note "no temporary directory could be made" "$name"; return 0; }
  perms="$(_perms_new)"; : > "$tmpd/gi"
  if [[ -e "$gi" ]]; then
    if ! _proj_read "$gi" "$tmpd/gi" 4194304; then
      rm -rf "$tmpd"; _proj_note_skip "$gi" "/.ai-containers/ is not added to it"; return 0
    fi
    perms="$_proj_perms"
  fi
  if grep -qxE "$_proj_line_re" "$tmpd/gi"; then rm -rf "$tmpd"; return 0; fi
  if ! _proj_common "$gd" cdir; then
    rm -rf "$tmpd"; _proj_gi_note "the commondir of its git directory cannot be read" "$name"; return 0
  fi
  if _proj_ignored_elsewhere "$cdir" "$project_path"; then rm -rf "$tmpd"; return 0; fi
  # If the project intentionally TRACKS .ai-containers/, never add an ignore rule —
  # it would silently hide newly-synced files from commits (PRJ-4).
  rc=1; if [[ -z "${2:-}" ]]; then rc=0; _proj_index_tracks "$gd" "$cdir" || rc=$?; fi
  if (( rc != 1 )); then
    rm -rf "$tmpd"
    if (( rc != 0 )); then
      _proj_gi_note "whether it tracks .ai-containers/ is not known: $_proj_why" "$name"
    fi
    return 0
  fi
  if [[ -s "$tmpd/gi" && -n "$(tail -c1 "$tmpd/gi")" ]]; then printf '\n' >> "$tmpd/gi"; fi
  printf '%s\n' "${_proj_root_lines[@]}" >> "$tmpd/gi"
  if _proj_write "$tmpd/gi" "$gi" "$perms"; then
    printf '  Added /.ai-containers/ to %s/.gitignore\n' "$name"
  else
    printf '  NOTE: could not add /.ai-containers/ to %s\n' "$gi"
  fi
  rm -rf "$tmpd"
}

# What ensure_ai_containers_ignored adds to a root .gitignore, and proj_root_line_drop takes
# out again.
_proj_root_lines=(
  '# AI sandbox tooling — local working copy synced from the central ai-containers repo'
  '# (the launcher embeds machine-specific paths). Remove this line to version it instead.'
  '/.ai-containers/'
)

# proj_root_line_drop PROJECT — takes those three lines out of its root .gitignore, where git
# keeps something of the setup now; every other line stays, and one of the user's own that
# hides the folder is named, there or where git reads one besides. Never fails.
proj_root_line_drop() {
  local gi="$1/.gitignore" tmpd gd="" cdir=""
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { printf '  NOTE: %s is not looked at: no temporary directory could be made\n' "$gi"; return 0; }
  if [[ -e "$gi" || -L "$gi" ]]; then
    if ! _proj_read "$gi" "$tmpd/gi" 4194304; then _proj_note_skip "$gi" "it may still hide .ai-containers"
    else
      LC_ALL=C awk -v a="${_proj_root_lines[0]}" -v b="${_proj_root_lines[1]}" -v c="${_proj_root_lines[2]}" '
        { l[NR] = $0 }
        END { for (i = 1; i <= NR; i++) if (l[i] == a && l[i+1] == b && l[i+2] == c) i += 2; else print l[i] }' "$tmpd/gi" > "$tmpd/new"
      if ! cmp -s "$tmpd/gi" "$tmpd/new"; then
        if _proj_write "$tmpd/new" "$gi" "$_proj_perms"; then printf '  Took /.ai-containers/ out of %s/.gitignore\n' "$(basename "$1")"
        else printf '  NOTE: could not take /.ai-containers/ out of %s; do that yourself\n' "$gi"; fi
      fi
      if grep -qxE "$_proj_line_re" "$tmpd/new"; then
        printf '  NOTE: a line of your own in %s hides .ai-containers: git status shows nothing of it. Take that out, or go on adding its files by name.\n' "$gi"
      fi
    fi
  fi
  rm -rf "$tmpd"
  if _proj_gitdir "$1" gd && _proj_common "$gd" cdir && _proj_ignored_elsewhere "$cdir" "$1"; then
    printf '  NOTE: a line in .git/info/exclude or in your global excludes file hides .ai-containers: git status shows nothing of it, and its files are added by name.\n'
  fi
  return 0
}

# The line, as git reads an ignore file: with or without either slash, a
# trailing CR and trailing spaces trimmed, and nothing else (a tab is kept).
_proj_line_re=$'/?\\.ai-containers/? *\r?'

# Every git run here: none of the repository-locating or -c variables of the
# shell that started the sync (a git hook exports GIT_DIR), which would point
# the throwaway repository at another. And from /, not from the folder the sync
# was started in (sandbox.sh: `_rd_run()` says why).
_proj_git_env=(sh -c 'cd / && exec env "$@"' _ -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE
  -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_NAMESPACE
  -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT -u GIT_CEILING_DIRECTORIES)

# _proj_gi_note REASON PROJECT-NAME — why no line was added, and the way out.
_proj_gi_note() {
  printf '  NOTE: /.ai-containers/ is not added to %s/.gitignore: %s. Add it yourself if the copy is not to be committed, or set AI_CONTAINERS_NO_GITIGNORE=1 to skip this.\n' "$2" "$1"
}

# _proj_ptr FILE OUTVAR — a .git file or a commondir, read as git and the
# launcher read it (sandbox.sh: `_git_ptr_read()`): at most 4096 bytes, no NUL,
# its trailing CRs and LFs cut. Fails on anything else, with 2 when no
# temporary file could be made to read it into.
_proj_ptr() {
  local -n _pp_out=$2
  local t
  _pp_out=""
  t="$(mktemp)" || return 2
  if ! _proj_read "$1" "$t" 4096 || [[ "$(tr -d '\000' < "$t" | wc -c)" != "$(wc -c < "$t")" ]]; then rm -f "$t"; return 1; fi
  IFS= read -r -d '' _pp_out < "$t" || true
  rm -f "$t"
  while [[ "$_pp_out" == *[$'\r\n'] ]]; do _pp_out="${_pp_out%?}"; done
  [[ -n "$_pp_out" ]]
}

# _proj_resolve DIR PATH OUTVAR — PATH taken from DIR, physically, into OUTVAR
# exactly (a trailing newline kept). Fails unless it is a directory.
_proj_resolve() {
  local -n _pr_out=$3
  local _pr_p="$2"
  _pr_out=""
  [[ "$_pr_p" == /* ]] || _pr_p="$1/$_pr_p"
  LC_ALL=C IFS= read -r -d '' _pr_out < <(cd -P -- "$_pr_p" 2>/dev/null && printf '%s\0' "$PWD") || { _pr_out=""; return 1; }
}

# _proj_gitdir PROJECT OUTVAR — the git directory of the repository whose top is
# PROJECT: its .git, or the one its .git file names. 1 when it has no .git, 2
# when it has one that is not followed or cannot be read, why in _proj_why.
_proj_gitdir() {
  local -n _pg_out=$2
  local _pg_p="" _pg_rc=0
  _pg_out="" _proj_why=""
  if [[ -L "$1/.git" ]]; then _proj_why="its .git is a link, which is not followed"; return 2; fi
  if [[ -d "$1/.git" ]]; then _pg_out="$1/.git"; return 0; fi
  [[ -f "$1/.git" ]] || return 1
  _proj_ptr "$1/.git" _pg_p || _pg_rc=$?
  if (( _pg_rc == 2 )); then _proj_why="no temporary directory could be made"; return 2; fi
  if (( _pg_rc != 0 )) || [[ "$_pg_p" != "gitdir: "* ]] || ! _proj_resolve "$1" "${_pg_p#gitdir: }" "$2"; then
    _proj_why="its .git names no git directory that can be read"; return 2
  fi
}

# _proj_common GITDIR OUTVAR — the common directory: the one GITDIR's commondir
# names (a linked worktree's), or GITDIR itself. Fails when a commondir is there
# but cannot be read as git reads it.
_proj_common() {
  local -n _pc_out=$2
  local _pc_c=""
  _pc_out="$1"
  [[ -e "$1/commondir" || -L "$1/commondir" ]] || return 0
  _proj_ptr "$1/commondir" _pc_c && _proj_resolve "$1" "$_pc_c" "$2"
}

# _proj_ignored_elsewhere COMMONDIR WORKTREE — 0 when info/exclude or the global
# excludes file holds the line: git ignores the copy, though the root .gitignore
# does not say so. The global one is core.excludesFile, as git config gives it
# outside any repository (a relative one from WORKTREE's top, where git opens
# it), else git's default. Not as git resolves it inside the project: a
# repository's own core.excludesFile, or a global one an includeIf on the
# project's path chooses, is not read, since that is reading the project's
# config. Each file is read as data, within version.sh's bound.
_proj_ignored_elsewhere() {
  local f gx="" rc=1 t
  local files=("$1/info/exclude")
  declare -F _ver_run >/dev/null && declare -F _ver_git_runs >/dev/null || return 1
  if _ver_git_runs; then
    rc=0; _ver_run gx "${_proj_git_env[@]}" GIT_DIR=/dev/null GIT_ALLOC_LIMIT=64m \
      git config --type=path --get core.excludesFile || rc=$?
  fi
  if (( rc == 0 )); then
    gx="${gx%$'\n'}"
    [[ -z "$gx" || "$gx" == /* ]] || gx="$2/$gx"
    files+=("$gx")
  elif (( rc == 1 )); then
    files+=("${XDG_CONFIG_HOME:-${HOME:-}/.config}/git/ignore")
  fi
  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    t=""; _ver_run t head -c 4194304 -- "$f" || continue
    grep -qxE "$_proj_line_re" <<<"$t" && return 0
  done
  return 1
}

# _proj_index_tracks GITDIR COMMONDIR [PATHSPEC] — 0 when the index of GITDIR records
# anything under .ai-containers/, or that PATHSPEC, 1 when it records nothing there (or there is
# no index), 2 when that cannot be known, with the reason in _proj_why. The
# index is read with no repository: a throwaway GIT_DIR of this sync's own and
# only GIT_INDEX_FILE the project's, so nothing of the project's config is read,
# core.fsmonitor and lazy fetches off, every transport refused, within
# version.sh's bound (`_ver_run()`), and only where git runs (`_ver_git_runs()`,
# no installer on a Mac). One that is not a regular file — a FIFO hung every
# sync — is not read, and neither is one git reads only in part: a sparse index
# needs the objects, and git, without them, says error: and exits 0, as
# sandbox.sh: `_git_index_read()` found. What an index read whole records there
# is left in _proj_tracked, one path a line; nothing is, after a read in part.
_proj_why="" _proj_tracked=""
_proj_index_tracks() {
  local gd="$1" idx cfg="$2/config" fmt=sha1 out="" tmpr si rc
  _proj_why="" _proj_tracked=""
  if ! declare -F _ver_run >/dev/null || ! declare -F _ver_git_runs >/dev/null; then
    _proj_why="version.sh is not loaded"; return 2
  fi
  if ! _ver_git_runs; then _proj_why="git does not run on this host"; return 2; fi
  # One the sync cannot search hides its index: not "no index" (re-review L2).
  if [[ ! -x "$gd" || ! -r "$gd" ]]; then _proj_why="its git directory cannot be searched"; return 2; fi
  idx="$gd/index"
  [[ -e "$idx" || -L "$idx" ]] || return 1
  if [[ -L "$idx" || ! -f "$idx" ]]; then _proj_why="its index is not a regular file"; return 2; fi
  for si in "$gd"/sharedindex.*; do
    if [[ ( -e "$si" || -L "$si" ) && ( -L "$si" || ! -f "$si" ) ]]; then _proj_why="its split index is not a regular file"; return 2; fi
  done
  # The object format, from the common directory's config. GIT_ALLOC_LIMIT, as
  # version.sh sets it: a planted value of gigabytes is read whole.
  if [[ -f "$cfg" && ! -L "$cfg" ]]; then
    rc=0; _ver_run out "${_proj_git_env[@]}" GIT_DIR=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
      GIT_ALLOC_LIMIT=64m git config --file "$cfg" --get extensions.objectformat || rc=$?
    if (( rc == 0 )); then fmt="${out%$'\n'}"; elif (( rc != 1 )); then _proj_why="its config cannot be read"; return 2; fi
  fi
  if [[ ! "$fmt" =~ ^[a-z0-9]{1,16}$ ]]; then _proj_why="its object format is not one git knows"; return 2; fi
  # An empty answer is none, whatever mktemp ends with: made a whole path it is the folder one is
  # in, which is removed below. So the line after it makes none of an empty value either.
  tmpr="$(mktemp -d)" && [[ -n "$tmpr" ]] || { _proj_why="no temporary directory"; return 2; }
  [[ "$tmpr" == /* ]] || tmpr="${tmpr:+$PWD/$tmpr}"
  rc=0; _ver_run out "${_proj_git_env[@]}" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    git init -q --object-format="$fmt" "$tmpr/r" || rc=$?
  if (( rc != 0 )); then
    rm -rf "$tmpr"; _proj_why="its object format is not one git knows"; return 2
  fi
  # stderr to a file, for the error: a partial read prints; exec'd, so the
  # bound's kill reaches git itself.
  rc=0; _ver_run out sh -c 'exec "$@" 2>"$0"' "$tmpr/err" "${_proj_git_env[@]}" LC_ALL=C GIT_DIR="$tmpr/r/.git" \
    GIT_INDEX_FILE="$idx" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none \
    git -C "$tmpr/r" -c core.fsmonitor=false -c core.quotePath=false ls-files -- "${3:-.ai-containers}" || rc=$?
  if (( rc == 0 )) && grep -qE '^(error|fatal):' "$tmpr/err" 2>/dev/null; then rc=3; fi
  rm -rf "$tmpr"
  if (( rc == 124 )); then _proj_why="its index could not be read within ${_ver_secs:-10} s"; return 2; fi
  # What it lists is in the index, read in full or not: tracked (re-review L3).
  if (( rc == 0 )); then _proj_tracked="$out"; fi
  if (( rc == 0 || rc == 3 )) && [[ -n "$out" ]]; then return 0; fi
  if (( rc == 3 )); then _proj_why="git could read its index only in part (a sparse index needs the repository)"; return 2; fi
  if (( rc != 0 )); then _proj_why="git could not read its index"; return 2; fi
  return 1
}

# proj_untracked_note PROJECT FILE... — where the project keeps the engine itself
# in git (its index records .ai-containers/Dockerfile), name each FILE, relative
# to .ai-containers/, that is there but that its index does not record: a clone
# lacks it, and may not build. git status shows such a file only where no ignore
# rule covers it, and a .ai-containers/ line in your global excludes file covers
# every new one (feature-gaps review GAP-39). A project that versions only its
# own settings is left alone, and so is one whose index cannot be read whole,
# where which files it records is not known. The command printed names each file:
# adding the directory with -f would take sandbox.local.env too.
proj_untracked_note() {
  local project_path="$1" gd="" cdir="" f
  local -a lacks=()
  local -A has=()
  shift
  _proj_gitdir "$project_path" gd || return 0
  _proj_common "$gd" cdir || return 0
  _proj_index_tracks "$gd" "$cdir" || return 0
  # Looked up, not searched for: the index is the agent's to fill, and matching
  # each file against the whole of a long listing took over ten seconds.
  while LC_ALL=C IFS= read -r f; do has["x$f"]=1; done <<<"$_proj_tracked"
  [[ -n "${has[x.ai-containers/Dockerfile]:-}" ]] || return 0
  for f in "$@"; do
    [[ -f "$project_path/.ai-containers/$f" ]] || continue
    [[ -n "${has["x.ai-containers/$f"]:-}" ]] || lacks+=(".ai-containers/$f")
  done
  (( ${#lacks[@]} )) || return 0
  printf '  NOTE: %s keeps .ai-containers/ in git, but not %d of the files synced there, so a clone lacks them. git status does not show a file an ignore rule covers, such as a .ai-containers/ line in your global gitignore. git add runs programs that the settings of the repository name; where an agent can have written there, read them first, with no git: cat -v %q. To add them:\n' \
    "$(basename "$project_path")" "${#lacks[@]}" "$cdir/config"
  printf '        git -C %q add -f --' "$project_path"
  printf ' %q' "${lacks[@]}"
  printf '\n'
}

# _proj_secret_names — of an env-file on stdin, the names of the variables whose value looks like
# a token, once each, and `line N` for a line that has no such name; never a value. A token of a
# known kind is found by its beginning, anywhere in a line, a comment too: in a URL, in JSON,
# behind Bearer. What follows has to be long, with a digit or letters of both cases, or each
# npm_config_cache and glpat-xxxxxxxx would be one. Any other one is found by a name that says
# so, with a value that can be one. What teams share on purpose is none (POSTGRES_PASSWORD=
# postgres), nor a path, a URL, or another variable, or nobody would read this any more.
#   A token can stand where the name should: then the line has none. A line longer than docker
# reads is passed over, and of one line 200 beginnings are looked at: whoever can write to the
# project can write this file, and a sync is not to wait for it.
_proj_secret_names() {
  LC_ALL=C tr -d '\000\r' | LC_ALL=C awk '
    function known(s, begins, chars,   t, c, n) {
      while (n++ < 200 && match(s, "(" begins ")" chars "+")) {
        t = substr(s, RSTART, RLENGTH); c = RSTART > 1 ? substr(s, RSTART - 1, 1) : ""
        s = substr(s, RSTART + RLENGTH); sub("^(" begins ")", "", t)
        if (c !~ /[A-Za-z0-9_]/ && length(t) >= 16 && (t ~ /[0-9]/ || (t ~ /[a-z]/ && t ~ /[A-Z]/))) return 1
      }
      return 0
    }
    function token(s) {
      return known(s, "gh[pousr]_|npm_|hf_|[sr]k_live_|A[KS]IA", "[A-Za-z0-9]") \
        || known(s, "gl(pat|dt|rt|ft|soat|cbt|ptt|agent)-|github_pat_|sk-(ant|proj|svcacct)-|xox[abeprs]-|xapp-|HRKU-|AIza|ATATT|dop_v1_|dckr_pat_|pypi-|dt0[a-z][0-9][0-9][.]", "[A-Za-z0-9_-]")
    }
    length($0) > 65535 { next }
    { sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); note = sub(/^#[# \t]*/, ""); sub(/^export[ \t]+/, "")
      i = index($0, "="); name = i ? substr($0, 1, i - 1) : ""; v = i ? substr($0, i + 1) : ""
      sub(/[ \t]+$/, "", name); sub(/^[ \t]*["\047]?/, "", v); sub(/["\047]$/, "", v)
      hit = /-----BEGIN [A-Z ]*PRIVATE KEY/ || token($0)
      if (!hit && !note && (toupper(name) ~ /(TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|ACCESS_KEY|SECRET_KEY|SECRET_KEY_BASE|PRIVATE_KEY|MASTER_KEY|APP_KEY|ENCRYPTION_KEY)(_(PROD|PRODUCTION|LIVE|STAGING|DEV|TEST|[0-9]+))?$/ || toupper(name) ~ /(^|_)PASS$/))
        hit = length(v) >= 16 && v ~ /[0-9]/ && v ~ /[A-Za-z]/ && v !~ /[ \t]|:\/\/|[$][{]|^[$]|^[.~]?\/|^arn:/
      if (!hit) next
      if (name !~ /^[A-Za-z_][A-Za-z0-9_]*$/ || length(name) > 60 || token(name)) name = "line " NR
      if (!(name in seen)) { seen[name] = 1; print name } }'
}

# proj_secret_note PROJECT — names what looks like a token in a container.env that git has, in
# any repository that it lies in: once committed, everybody with the repository gets it, and
# container.local.env is for that. By the file as it lies there, by the names of the variables,
# never by a value. And a container.local.env that git has, whatever stands in it. Where it
# cannot be told whether git has them, nothing.
proj_secret_note() {
  local dot="$1/.ai-containers" t="" shown=""
  local -a hits=()
  if _proj_brought "$dot" container.local.env same && [[ "$_proj_brought_why" == "git has "* ]]; then
    # No command: which repository git would take is not the one that has it where another lies
    # in between, and which one it is an agent can decide.
    printf '  WARNING: git has .ai-containers/container.local.env of %s, which is for this machine alone. How to take it out of git\n' "$(_ver_term "$(basename "$1")")"
    printf '           is in docs/configuration.md, "Variables for your application". If a token in it was ever committed,\n'
    printf '           replace that where it was made: the history keeps it.\n'
  fi
  _proj_brought "$dot" container.env same && [[ "$_proj_brought_why" == "git has "* ]] || return 0
  t="$(mktemp)" && [[ -n "$t" ]] || return 0
  if _proj_read "$dot/container.env" "$t" 1048576; then mapfile -t hits < <(_proj_secret_names < "$t"); fi
  rm -f "$t"
  (( ${#hits[@]} )) || return 0
  printf -v shown '%s, ' "${hits[@]:0:5}"; shown="${shown%, }"
  if (( ${#hits[@]} > 5 )); then shown+=" and $(( ${#hits[@]} - 5 )) more"; fi
  if (( ${#hits[@]} > 1 )); then shown+=" look like secrets"; else shown+=" looks like a secret"; fi
  printf '  WARNING: git has .ai-containers/container.env of %s, and in it %s. Once that is committed, everybody with the repository has it.\n' "$(_ver_term "$(basename "$1")")" "$shown"
  printf '           Move it to .ai-containers/container.local.env, which git does not keep, and which wins over container.env.\n'
  printf '           If it was ever committed, replace it where it was made: the history keeps it.\n'
}

# _proj_loader ENGINE FILE portable|local KEY OUTVAR — the value that the loader of
# ENGINE (sandbox-common.sh: `load_env_defaults()`) gives KEY from FILE, whatever this
# shell exports. 1 where the file sets none that it takes, 2 where the loader did not
# load. Its functions are lifted out rather than the file sourced, since sourcing loads
# the env files beside it. A working check, not a name check: a helper the loader calls
# that was not lifted out is "command not found" with stderr discarded, and the key would
# read as unset. So the loader must first read a probe back (review of d6dd1e8).
_proj_loader() {
  local -n _pl_out=$5
  local _pl_got
  _pl_out=""
  # shellcheck disable=SC2016  # expanded by the bash that is started here
  _pl_got="$(env -u AI_CONTAINER_GROUP -u "$4" bash -c '
    eval "$(LC_ALL=C sed -n "/^[A-Za-z_][A-Za-z0-9_]*() *{/,/^}/p" "$1")"
    probe="$(mktemp)" && [[ -n "$probe" ]] || exit 0
    printf "AI_CONTAINER_GROUP=probe\n" > "$probe"
    got="$( load_env_defaults "$probe" portable 2>/dev/null; printf "%s" "${AI_CONTAINER_GROUP-}" )"
    rm -f "$probe"
    [[ "$got" == probe ]] || exit 0
    load_env_defaults "$2" "$3" 2>/dev/null
    if [[ -n "${!4+x}" ]]; then printf "=%s" "${!4}"; else printf "none"; fi
  ' _ "$1/sandbox-common.sh" "$2" "$3" "$4")" || _pl_got=""
  case "$_pl_got" in
    none) return 1 ;;
    =*) _pl_out="${_pl_got#=}" ;;
    *) return 2 ;;                               # it said nothing: no loader, or the child has died
  esac
}

# proj_env_get DOT KEY OUTVAR [ENGINE] — the value that a launch from the setup DOT (a
# .ai-containers) has for KEY where no shell sets it: sandbox.local.env's, else what
# sandbox.env may set. Read by the loader of ENGINE, script_dir's where none is given.
# Status as _proj_loader's.
proj_env_get() {
  local _pe_rc=0
  _proj_loader "${4:-$script_dir}" "$1/sandbox.local.env" local "$2" "$3" || _pe_rc=$?
  (( _pe_rc == 1 )) || return "$_pe_rc"
  _proj_loader "${4:-$script_dir}" "$1/sandbox.env" portable "$2" "$3"
}

# ── A setup in a folder of its own ────────────────────────────────────────────
# <folder>/.ai-containers, whose sandbox.local.env names the project by SANDBOX_WORKDIR.
# That line alone ties the two; projects.conf has <folder>.

# The comment above that line, which the wizard writes and project.sh mv takes along.
# shellcheck disable=SC2034  # read by project-init.sh and project.sh
_proj_workdir_note='# The project that containers work in. These container files lie in a folder of their own.'
# What the sandbox.env of such a folder has in the place of SANDBOX_WORKDIR=.., which there is
# the folder of the launcher: a launch that had lost the line above worked in that one.
_proj_workdir_elsewhere='# SANDBOX_WORKDIR is in sandbox.local.env, since these container files lie in a folder of their own.'

# proj_untilde PATH — PATH with the home folder for a leading ~, as sandbox.sh takes one.
proj_untilde() {
  # shellcheck disable=SC2088  # a literal ~
  if [[ "$1" == "~" || "$1" == "~/"* ]]; then printf '%s%s' "$HOME" "${1:1}"; else printf '%s' "$1"; fi
}

# proj_workdir_said DOT OUTVAR — the project of the setup DOT (a .ai-containers) that lies in
# a folder of its own, as its sandbox.local.env has it: an absolute path, or one with ~,
# that is not the folder of DOT itself. 1, OUTVAR untouched, where the setup is in its
# project, or works in a repo volume (@name). Whoever wrote that: see proj_workdir_of().
proj_workdir_said() {
  local _pw_v=""
  # Asked of the text first: the loader costs a shell for each setup. The comment that the
  # wizard puts into each file has the name as well.
  [[ -f "$1/sandbox.local.env" ]] && LC_ALL=C grep -qa '^[^#]*SANDBOX_WORKDIR=' "$1/sandbox.local.env" 2>/dev/null || return 1
  _proj_loader "$script_dir" "$1/sandbox.local.env" local SANDBOX_WORKDIR _pw_v || return 1
  # shellcheck disable=SC2088  # a literal ~
  [[ "$_pw_v" == /* || "$_pw_v" == "~" || "$_pw_v" == "~/"* ]] || return 1
  [[ ! "$(proj_untilde "$_pw_v")" -ef "$1/.." ]] || return 1
  printf -v "$2" '%s' "$_pw_v"
}
# proj_workdir_of DOT OUTVAR — the same, and 1 also where that file came with a repository,
# but for one that this person has said is theirs (_proj_vouched, by DOT as it is given).
declare -gA _proj_vouched=()
proj_workdir_of() {
  local _po_v=""
  proj_workdir_said "$1" _po_v && { [[ -n "${_proj_vouched["$1"]:-}" ]] || ! _proj_brought "$1"; } || return 1
  printf -v "$2" '%s' "$_po_v"
}
# _proj_brought DOT [NAME [same]] — 0 where git has the file NAME of DOT (tools.d/x.conf, say),
# sandbox.local.env where none is given, in any repository that it lies in: DOT itself, the folder it is in, or one
# further up; not the nearest alone, since an agent can make a .git in between. Also where
# that cannot be known, and where DOT is a link; _proj_brought_why says which. DOT itself can
# have been moved away by now. sandbox.local.env is to be this machine's alone, but a branch
# can bring one (git add -f), and then the folder it names is the choice of whoever wrote the
# branch, and not a tie to go by. git is asked for that one name, in letters of either case,
# but it folds a to z alone. A disk that ignores case has one file, and one folder on the way,
# for more spellings than that, as cafe with an accent in either case. So there each path that
# git has and that can end in this name is asked of the disk itself. With `same`, one in other
# letters counts only where it is this very file: a disk can hold container.env beside it.
_proj_brought_why=""
_proj_brought() {
  local name="${2:-sandbox.local.env}" way rel gd="" cdir="" rc folds="" there=1 f n up unknown="" has="git has that file"
  local -a listed=()
  # Where the folder in it is a link, git has that one, and nothing below it.
  if [[ "$name" == */* && -L "$1/${name%%/*}" ]]; then name="${name%%/*}"; fi
  way="$1" rel="$name" _proj_brought_why="$has"
  if [[ ! -e "$1" && ! -L "$1" ]]; then way="${1%/*}" rel="${1##*/}/$rel" there="" folds=1; fi
  if [[ -L "$1" ]] || ! way="$(cd -P -- "${way:-/}" 2>/dev/null && pwd -P)" || [[ -z "$way" ]]; then
    _proj_brought_why="whether git has that file cannot be told: its folder is a link, or cannot be entered"; return 0
  fi
  [[ ! "$1/$(LC_ALL=C tr '[:lower:]' '[:upper:]' <<<"$name")" -ef "$1/$name" ]] || folds=1
  while :; do
    # One that cannot be told is no answer yet: a repository further up can have the file.
    rc=0; _proj_gitdir "$way" gd || rc=$?
    if (( rc == 0 )) && ! _proj_common "$gd" cdir; then _proj_why="its commondir cannot be read"; rc=2; fi
    if (( rc == 0 )); then
      _proj_index_tracks "$gd" "$cdir" ":(icase,literal)$rel" || rc=$?
      if (( rc == 0 )) && [[ -n "${3:-}" && -n "$_proj_tracked" ]]; then
        rc=1
        while LC_ALL=C IFS= read -r f; do
          if [[ "$f" == "$rel" || "$f" == '"'* || "$way/$f" -ef "$1/$name" ]]; then rc=0; fi
        done <<<"$_proj_tracked"
      fi
      (( rc != 0 )) || return 0
      if (( rc == 1 )) && [[ -n "$folds" ]]; then
        rc=0; _proj_index_tracks "$gd" "$cdir" ":(top)" || rc=$?
        if (( rc == 0 )) && [[ -z "$_proj_tracked" ]]; then rc=2; fi
        if (( rc == 0 )); then
          rc=1; mapfile -t listed <<<"$_proj_tracked"
          # The numbers of the lines whose last part can be that name on some disk: a long s,
          # and letters that take no room, count there. git puts an odd name in quotes; one
          # of those is not asked about, and so cannot be told.
          while read -r n; do
            f="${listed[n-1]}"
            if [[ "$f" == '"'* ]]; then _proj_why="its index has a name like it with odd letters"; rc=2; continue; fi
            if [[ -n "$there" ]]; then [[ ! "$way/$f" -ef "$1/$name" ]] || return 0
            # DOT is gone, and with it the file: then by the folder that it was in, which is above
            # as many parts as the name has, and DOT's own.
            else
              f="/$f"; up="$name"
              while [[ "$up" == */* ]]; do up="${up#*/}"; f="${f%/*}"; done
              f="${f%/*}"
              [[ ! "$way${f%/*}/" -ef "${1%/*}/" ]] || return 0
            fi
          done < <(LC_ALL=C sed $'s/\xc5\xbf/s/g; s/\xe2\x84\xaa/k/g; s/\xe2\x80[\x8c-\x8f\xaa-\xae]//g; s/\xe2\x81[\xaa-\xaf]//g; s/\xef\xbb\xbf//g; s/"$//; s,.*/,,' <<<"$_proj_tracked" \
                     | LC_ALL=C grep -naxiF -- "${name##*/}" | LC_ALL=C sed 's/:.*//')
        fi
      fi
    fi
    if (( rc == 2 )) && [[ -z "$unknown" ]]; then
      printf -v unknown 'whether git has that file cannot be told, at %q: %s' "${way:-/}" "${_proj_why:-its git directory cannot be read}"
    fi
    if [[ -z "$way" ]]; then
      _proj_brought_why="$unknown"
      [[ -n "$unknown" ]]; return
    fi
    rel="${way##*/}/$rel"; way="${way%/*}"
  done
}

# proj_file_yours FILE — at a terminal, shows what the sandbox.local.env FILE sets, and none of
# the values, and asks whether it is this person's; whoever calls it has said why. 1 where it
# is not, or nobody can be asked; 3 where the input ended.
proj_file_yours() {
  local f="$1" reply="" keys other
  [[ -t 0 && -f "$f" && ! -L "$f" ]] || return 1
  # Nobody writes a control character there, and a line of the list below could hide in one.
  [[ "$(LC_ALL=C tr -d '\000-\010\013\014\016-\037\177' < "$f" | wc -c)" == "$(wc -c < "$f")" ]] || return 1
  # All of them, once each, and how many lines are neither one, nor blank, nor a comment.
  keys="$(LC_ALL=C sed -n 's/^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}\([A-Za-z_][A-Za-z0-9_]*\)=.*/\2/p' "$f" | awk '!seen[$0]++' | tr '\n' ' ')"
  other="$(LC_ALL=C grep -vcE '^[[:space:]]*((export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=|#|$)' "$f")" || true
  printf 'It sets: %s\n' "${keys:-nothing}"
  if [[ "${other:-0}" != 0 ]]; then printf 'and has %s line(s) more, which look at in the file: %q\n' "$other" "$f"; fi
  read -r -p "Is that file yours? [y/N]: " reply || [[ -n "$reply" ]] || return 3
  case "$reply" in y|Y|yes|YES) return 0 ;; esac
  return 1
}

# proj_holds OUTER INNER: 0 when INNER, which need not be there yet, is the folder OUTER or
# lies in it. The file system is asked, on each step up from the nearest folder that is
# there, taken without links: by the text of a path, a link into OUTER lies outside, and so
# does the second path that a Mac has for each of its folders.
proj_holds() {
  local way="$2" phys
  while [[ -n "$way" && ! -d "$way" ]]; do way="${way%/*}"; done
  phys="$(cd -P -- "${way:-/}" 2>/dev/null && pwd -P)" || return 1
  way="${phys%/}"
  while :; do
    [[ ! "${way:-/}" -ef "$1" ]] || return 0
    [[ -n "$way" ]] || return 1
    way="${way%/*}"
  done
}

# proj_roots CONF — the folders that CONF (projects.conf) registers and that have a
# .ai-containers, one a line.
proj_roots() {
  local r
  [[ -f "$1" ]] || return 0
  while LC_ALL=C IFS= read -r r || [[ -n "$r" ]]; do
    r="${r%$'\r'}"
    if [[ "$r" == /* && -d "$r/.ai-containers" ]]; then printf '%s\n' "$r"; fi
  done < "$1"
}

# proj_setups_of PROJECT CONF — each folder that CONF registers whose setup is for PROJECT
# and lies outside it, one a line, in the order of CONF; one that stands there twice, once.
proj_setups_of() {
  local r o wd
  local -a seen=()
  while LC_ALL=C IFS= read -r r; do
    [[ ! "$r" -ef "$1" ]] && proj_workdir_of "$r/.ai-containers" wd && [[ "$(proj_untilde "$wd")" -ef "$1" ]] || continue
    for o in ${seen[@]+"${seen[@]}"}; do [[ ! "$r" -ef "$o" ]] || continue 2; done
    seen+=("$r"); printf '%s\n' "$r"
  done < <(proj_roots "$2")
}

# proj_dest_pin DEST / proj_dest_unpin — hold DEST (a project's .ai-containers,
# checked by proj_dest_ok and made) open, so _proj_write can refuse every write
# once the path no longer names that directory: a re-init waits at its Overwrite
# prompt for as long as you take, and DEST renamed and replaced by a link
# meanwhile carried the launcher wherever the link pointed (review of PRJ-11).
# A rename inside a running container fails (EBUSY: the launcher overlays it);
# this covers what runs outside one. What is left is the instant between the
# check and the create.
_proj_dest="" _proj_dest_fd=""
proj_dest_pin() {
  proj_dest_unpin
  { exec {_proj_dest_fd}<"$1"; } 2>/dev/null || { _proj_dest_fd=""; return 1; }
  _proj_dest="$1"
  _proj_dest_same || { proj_dest_unpin; return 1; }
}
proj_dest_unpin() {
  if [[ -n "$_proj_dest_fd" ]]; then exec {_proj_dest_fd}<&-; fi
  _proj_dest="" _proj_dest_fd=""
}
_proj_dest_same() {
  [[ -z "$_proj_dest_fd" ]] && return 0
  [[ ! -L "$_proj_dest" && -d "$_proj_dest" ]] && _proj_fd_is "$_proj_dest" "$_proj_dest_fd"
}

# proj_dest_ok DEST — 0 when DEST (a project's .ai-containers) is a real
# directory or absent; otherwise say why and return 1. A link there would carry
# every write below it somewhere else.
proj_dest_ok() {
  if [[ -L "$1" ]]; then
    printf 'ERROR: %s is a link; refusing to write through it. Replace it with a directory.\n' "$1" >&2
    return 1
  fi
  if [[ -e "$1" && ! -d "$1" ]]; then
    printf 'ERROR: %s is not a directory.\n' "$1" >&2
    return 1
  fi
  return 0
}

# proj_logical PATH — <path> made absolute and spelled as `cd <path> && pwd`
# spells it — how runme.sh's cd names the launch directory, which names its
# working copies — whether or not it exists yet: the nearest directory that does,
# through cd and pwd, then the rest as given. rc 1 when that rest holds a . or ..,
# which cd would read against directories that are not there yet.
proj_logical() {
  local p="$1" up b out rest=""
  [[ "$p" == /* ]] || p="$PWD/$p"
  while [[ "$p" == *//* ]]; do p="${p//\/\//\/}"; done
  while [[ "$p" != / && "$p" == */ ]]; do p="${p%/}"; done
  up="$p"
  while :; do
    if [[ -d "$up" ]] && out="$(cd "$up" 2>/dev/null && pwd)"; then
      out="${out%/}$rest"; printf '%s' "${out:-/}"; return 0
    fi
    [[ "$up" != / ]] || return 1
    b="${up##*/}"
    if [[ "$b" == . || "$b" == .. ]]; then return 1; fi
    rest="/$b$rest"; up="${up%/*}"; up="${up:-/}"
  done
}

# proj_backup_name VAR BASE — set VAR to the first of BASE, BASE.<UTC second> and
# BASE.<UTC second>.2 … .99 that nothing is at (no file, link or directory);
# status 1, VAR untouched, past .99. A backup is renamed in by _proj_write, so a
# taken name is never reused: with the second alone, two re-inits or migrations
# in one second kept only the second's backup (PRJ-20). Callers choose every name
# before their first write, so a refusal leaves nothing half done.
proj_backup_name() {
  local base="$2" ts n
  if [[ ! -e "$base" && ! -L "$base" ]]; then printf -v "$1" '%s' "$base"; return 0; fi
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  if [[ ! -e "$base.$ts" && ! -L "$base.$ts" ]]; then printf -v "$1" '%s' "$base.$ts"; return 0; fi
  for (( n = 2; n <= 99; n++ )); do
    if [[ ! -e "$base.$ts.$n" && ! -L "$base.$ts.$n" ]]; then printf -v "$1" '%s' "$base.$ts.$n"; return 0; fi
  done
  return 1
}

# proj_version_record SRC DEST — version_record (version.sh) into a private
# directory, then renamed in as DEST/engine-version, or a stale one removed.
proj_version_record() {
  local tmpd
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { printf '  NOTE: could not record the engine version in %s: no temporary directory could be made\n' "$2"; return 0; }
  version_record "$1" "$tmpd"
  if [[ -f "$tmpd/engine-version" ]]; then
    _proj_write "$tmpd/engine-version" "$2/engine-version" "$(_perms_new)" \
      || printf '  NOTE: could not record the engine version in %s\n' "$2"
  else
    rm -f "$2/engine-version"
  fi
  rm -rf "$tmpd"
  return 0
}

# ── What git keeps of a setup that lies in its project ───────────────────────
# Its .ai-containers/.gitignore says it: line 1 names the form, and the rules follow. A
# file without such a line is one from before there were forms, or of a setup of which git
# keeps nothing: then the root .gitignore has the line, and ensure_inner_gitignore() adds
# its patterns here as ever. The forms: settings (sandbox.env, sandbox.conf) and everything,
# and either with +allowlists, one's own custom.txt.
_proj_form_mark='# git keeps: '
_proj_list_dirs=(allowlist-domains.d allowlist-proxy-domains.d allowlist-cidrs.d)
# What a launch, a build or these tools make, or what is this machine's alone; with *.local.*
# the copies too that somebody makes of such a file by hand.
_proj_private=('.agent-blocked/' '.agent-discovery/' 'sandbox.local.env' 'sandbox.local.env.pre-init*' 'sandbox.env.pre-init*' \
               '*.pre-migrate' '*.pre-migrate.*' '*.pre-multiline' '*.pre-multiline.*' \
               'container.local.env' '*.local.*' \
               'allowlist-domains.txt' 'allowlist-proxy-domains.txt' 'allowlist-cidrs.txt')
# Kept in no form besides: container.env can hold passwords, and the last is what
# _proj_write() leaves where it is killed. Not added to a file without a form: a team can
# have a container.env in git on purpose.
_proj_private_too=('container.env' 'runme.sh.pre-init*' '.sandbox.local.env.*')

# proj_git_rules FORM — the whole ignore file of that form. The names that git never keeps
# stand last, behind every line with a !, so that none of those lets one through.
proj_git_rules() {
  local d
  printf '%s%s\n' "$_proj_form_mark" "${1/+/, }"
  printf '# (./project.sh git, in your ai-containers folder, shows and changes that; a sync keeps it.)\n'
  if [[ "$1" == settings* ]]; then
    printf '%s\n' '*' '!.gitignore' '!sandbox.env' '!sandbox.conf'
    if [[ "$1" == *+allowlists ]]; then
      for d in "${_proj_list_dirs[@]}"; do printf '!%s/\n!%s/custom.txt\n' "$d" "$d"; done
    fi
  elif [[ "$1" != *+allowlists ]]; then
    printf '%s/custom.txt\n' "${_proj_list_dirs[@]}"
  fi
  printf '%s\n' "${_proj_private[@]}" "${_proj_private_too[@]}"
}

# proj_git_write DOT FORM [is] — writes DOT/.gitignore anew for that form, or with "nothing"
# as a setup without one has it. Lines of the user's own stay, in front of the private names,
# which nothing may let through. 1 where it cannot be written. With is nothing is written: 0
# where the file is so already.
proj_git_write() {
  local dot="$1" form="$2" tmpd perms f rc=0
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || return 1
  perms="$(_perms_new)"; : > "$tmpd/old"
  if [[ -f "$dot/.gitignore" && ! -L "$dot/.gitignore" ]]; then
    if _proj_read "$dot/.gitignore" "$tmpd/read" 4194304; then perms="$_proj_perms"; tr -d '\000' < "$tmpd/read" > "$tmpd/old"
    else rm -rf "$tmpd"; return 1; fi
  fi
  { for f in settings settings+allowlists everything everything+allowlists; do proj_git_rules "$f"; done; } > "$tmpd/ours"
  { LC_ALL=C grep -vaxF -f "$tmpd/ours" "$tmpd/old" || true; } | { LC_ALL=C grep -va "^$_proj_form_mark" || true; } > "$tmpd/own"
  if [[ "$form" == nothing ]]; then
    { cat "$tmpd/own"; printf '%s\n' "${_proj_private[@]}" "${_proj_list_dirs[@]/%//custom.txt}"; } > "$tmpd/new"
  else
    proj_git_rules "$form" | awk -v own="$tmpd/own" -v first="${_proj_private[0]}" '
      $0 == first { while ((getline l < own) > 0) print l } { print }' > "$tmpd/new"
  fi
  if [[ "${3:-}" == is ]]; then cmp -s "$tmpd/new" "$tmpd/read" || rc=1
  else _proj_write "$tmpd/new" "$dot/.gitignore" "$perms" || rc=1; fi
  rm -rf "$tmpd"
  return "$rc"
}

# proj_git_form DOT OUTVAR — the form that DOT/.gitignore names, or empty where it names
# none. 2 where the line is there and its words are no form: another version's perhaps; 3
# where no temporary file could be made to read it into.
proj_git_form() {
  local -n _pgf_out=$2
  local t line=""
  _pgf_out=""
  [[ -f "$1/.gitignore" ]] || return 0
  t="$(mktemp 2>/dev/null)" && [[ -n "$t" ]] || return 3
  if [[ -f "$1/.gitignore" ]] && _proj_read "$1/.gitignore" "$t" 4194304; then
    LC_ALL=C IFS= read -r line < "$t" || true
  fi
  rm -f "$t"
  line="${line%$'\r'}"
  [[ "$line" == "$_proj_form_mark"* ]] || return 0
  line="${line#"$_proj_form_mark"}"
  case "${line/, /+}" in
    settings|settings+allowlists|everything|everything+allowlists) _pgf_out="${line/, /+}" ;;
    *) return 2 ;;
  esac
}

# proj_git_files DOT FORM OUTVAR — into the array OUTVAR, relative to DOT, the files that
# are there and that git keeps in that form.
proj_git_files() {
  local -n _pgl_out=$3
  local -a wanted=(.gitignore sandbox.env sandbox.conf)
  local f d
  _pgl_out=()
  # By this engine's names, not by what lies in DOT, where an agent can have put something.
  if [[ "$2" == everything* ]]; then sync_engine_files "$script_dir" wanted; wanted+=(sandbox.env runme.sh); fi
  if [[ "$2" == *+allowlists ]]; then for d in "${_proj_list_dirs[@]}"; do wanted+=("$d/custom.txt"); done; fi
  for f in "${wanted[@]}"; do if [[ -f "$1/$f" && ! -L "$1/$f" ]]; then _pgl_out+=("$f"); fi; done
}

# proj_git_caution COMMONDIR — what to know before one runs git in a repository that an
# agent can have written to; printed before each command that is given for one.
proj_git_caution() {
  printf '  (git runs programs that the settings of the repository name, and its hooks. Where an agent can have\n'
  printf '  written there, look at them first, with no git: cat -v %q; ls -l %q)\n' "$1/config" "$1/hooks"
}

# proj_git_add_command PROJECT FORM [after] — prints the command that gives git the files of that
# form, each by its name and with -f: a line .ai-containers/ in one's global excludes file
# hides them all, and git add of the folder then fails, or with -f takes the private ones.
# Before it what to look at first; not with after, where another command has that already.
proj_git_add_command() {
  local gd="" cdir="" f
  local -a files=()
  proj_git_files "$1/.ai-containers" "$2" files
  if [[ -z "${3:-}" ]] && _proj_gitdir "$1" gd && _proj_common "$gd" cdir; then proj_git_caution "$cdir"; fi
  printf '    git --literal-pathspecs -C %q add -f --' "$1"
  for f in "${files[@]}"; do printf ' %q' ".ai-containers/$f"; done
  printf '\n'
}

# sync_engine_files ENGINE-DIR OUTVAR — into OUTVAR, relative to .ai-containers/,
# each file a sync copies from ENGINE-DIR, and the two it keeps that a clone also
# needs: sandbox.conf, without which there is no build, and the .gitignore that
# keeps sandbox.local.env out. Not sandbox.env or runme.sh, which a project may
# keep to itself, and not custom.txt, which is never copied.
sync_engine_files() {
  local -n _sef_out=$2
  local _sef_f
  _sef_out=("${AI_CONTAINERS_SHARED_FILES[@]}" engine-version .gitignore sandbox.conf)
  for _sef_f in "$1"/{allowlist-domains.d,allowlist-proxy-domains.d,allowlist-cidrs.d,tools.d,services.d}/*; do
    if [[ -f "$_sef_f" && "${_sef_f##*/}" != custom.txt ]]; then _sef_out+=("${_sef_f#"$1/"}"); fi
  done
}

# Ensure the project's INNER .ai-containers/.gitignore covers the generated/local files.
#
# project-init.sh seeds this list, but sync must backfill it too: a project initialised
# before a pattern existed never gets it otherwise. This matters most for
# `sandbox.local.env`, which holds THIS MACHINE's absolute mount paths and is the one file
# in the working copy that must never be committed. Its only protection is this inner
# ignore file — and for the layout ensure_ai_containers_ignored deliberately leaves alone
# (a project that TRACKS .ai-containers/), the root .gitignore protects nothing at all.
# Idempotent: appends only patterns that are not already listed verbatim.
# A file with a form keeps its rules: a pattern of these behind them would hide what the
# team shares. It comes from git, though, and a branch can add a line !sandbox.local.env;
# so the names that git never keeps are put behind the last ! again, and nothing else.
ensure_inner_gitignore() {
  local dest="$1" form="" rc=0 line
  proj_git_form "$dest" form || rc=$?
  if (( rc == 3 )); then printf '  NOTE: could not backfill %s: no temporary directory could be made\n' "$dest/.gitignore"; return 0; fi
  # did_add, not added: reconcile_sandbox_conf's `local added=()` (an array,
  # different function above) makes shellcheck's array/scalar tracking — which
  # isn't scope-aware — falsely flag this unrelated scalar as SC2178/SC2128.
  # Renaming sidesteps the collision instead of suppressing a real pattern.
  # Built privately and renamed in (PRJ-10). This file is sync's: a link there
  # is replaced by a file of the patterns; anything else not a file is named.
  local gi="${dest}/.gitignore" pat did_add=0 tmpd perms
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { printf '  NOTE: could not backfill %s: no temporary directory could be made\n' "$gi"; return 0; }
  perms="$(_perms_new)"; : > "$tmpd/gi"
  if [[ -e "$gi" && ! -L "$gi" ]]; then
    if ! _proj_read "$gi" "$tmpd/gi" 4194304; then
      rm -rf "$tmpd"; _proj_note_skip "$gi" "its patterns are not backfilled"; return 0
    fi
    perms="$_proj_perms"
  fi
  # Guarantee a trailing newline before appending to a non-empty file
  # (otherwise the first appended pattern gets glued onto the file's last line).
  if [[ -s "$tmpd/gi" && -n "$(tail -c1 "$tmpd/gi")" ]]; then printf '\n' >> "$tmpd/gi"; fi
  local -a pats=("${_proj_private[@]}" "${_proj_list_dirs[@]/%//custom.txt}")
  cat "$tmpd/gi" > "$tmpd/last"                             # where each has to stand: anywhere,
  if [[ -n "$form" ]] || (( rc == 2 )); then                # or behind the last line with a !
    pats=("${_proj_private[@]}" "${_proj_private_too[@]}")
    # git ends a line at a NUL, where what is asked below goes on reading.
    if [[ "$(tr -d '\000' < "$tmpd/gi" | wc -c)" != "$(wc -c < "$tmpd/gi")" ]]; then
      tr -d '\000' < "$tmpd/gi" > "$tmpd/nn" && cat "$tmpd/nn" > "$tmpd/gi"; did_add=1
    fi
    LC_ALL=C awk '/^!/ { n = 0; next } { l[++n] = $0 } END { for (i = 1; i <= n; i++) print l[i] }' "$tmpd/gi" > "$tmpd/last"
    if (( rc == 2 )); then
      IFS= read -r line < "$tmpd/gi" || true
      printf '  NOTE: %s begins with "%s", which this version does not know; its rules are left as they are.\n' "$gi" "$(LC_ALL=C tr -cd '[:print:]' <<<"${line:0:80}")"
    fi
  fi
  for pat in "${pats[@]}"; do
    if ! grep -qaxF -- "$pat" "$tmpd/last"; then
      printf '%s\n' "$pat" >> "$tmpd/gi"
      did_add=1
    fi
  done
  [[ -L "$gi" ]] && did_add=1
  if (( did_add )); then
    if _proj_write "$tmpd/gi" "$gi" "$perms"; then
      printf '  Backfilled .ai-containers/.gitignore patterns.\n'
    else
      printf '  NOTE: could not backfill %s\n' "$gi"
    fi
  fi
  rm -rf "$tmpd"
  return 0
}
