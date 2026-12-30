#!/usr/bin/env bash
# tests/test-project-files.sh — project-files.sh's helpers, called directly.
#
# project-files.sh is how sync-to-projects.sh, project-init.sh and
# migrate-runme.sh read and write a project's files without following a link the
# agent planted there (bugs review PRJ-10, PRJ-11). tests/test-sync-no-follow.sh
# and tests/test-init-no-follow.sh drive it through whole syncs and inits; this
# file calls each helper on the inputs those cannot reach (a command that fails,
# a FIFO, a mode, a status a caller under set -e depends on), which measuring it
# under the falsify tier found unasserted (feature gaps review GAP-2, the
# project-files.sh slice). Hermetic: no docker, a private HOME and git config.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Layout-tolerant: the engine is here at the repo root, and in base/ in a
# checkout that keeps it there (mgd-ai-containers), as ENGINE_DIR is elsewhere.
# REPO_DIR names the engine.
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1 (${3:-})"; fi; }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
unset XDG_CONFIG_HOME AI_CONTAINERS_NO_GITIGNORE
export GIT_CONFIG_GLOBAL="$TMP/home/.gitconfig" GIT_CONFIG_NOSYSTEM=1
ROOT=""; [[ "$(id -u)" == 0 ]] && ROOT=1

# shellcheck source=../version.sh
source "$REPO_DIR/version.sh"
# shellcheck source=../project-files.sh
source "$REPO_DIR/project-files.sh"
# Set by project-files.sh, and the out-variable the helpers here write: named
# for shellcheck, which does not follow the source.
: "${_proj_dest_fd:=}" "${_proj_why:=}" "${_proj_tracked:=}"; v=""

# ── _proj_read ────────────────────────────────────────────────────────────────
printf 'hello\n' > "$TMP/r1"; chmod 640 "$TMP/r1"
_proj_read "$TMP/r1" "$TMP/r1.out"; rc=$?
check "_proj_read copies a regular file and reports its mode" \
  '[[ "$rc" == 0 && "$(cat "$TMP/r1.out")" == hello && "$_proj_perms" == rw-r----- ]]' "rc=$rc perms=$_proj_perms"
# A FIFO is refused before it is opened: opened, the read would wait for a
# writer for ever (the test before the open takes a regular file only).
mkfifo "$TMP/fifo1"
got="$(timeout 10 bash -c 'source "$1/version.sh"; source "$1/project-files.sh"; _proj_read "$2/fifo1" "$2/fifo1.out"; echo $?' _ "$REPO_DIR" "$TMP")"
check "_proj_read refuses a FIFO at once, without opening it" '[[ "$got" == 1 ]]' "got '$got'"
# A read that fails after the open (here the output cannot be written) is a
# failure, 1, whatever mode an earlier read left in _proj_perms.
_proj_perms=rw-r--r--
_proj_read "$TMP/r1" "$TMP/no-such-dir/out" 2>/dev/null; rc=$?
check "_proj_read whose copy cannot be written fails with 1, an earlier mode notwithstanding" '[[ "$rc" == 1 ]]' "rc=$rc"
head -c 70000 /dev/zero | tr '\0' a > "$TMP/big"
_proj_read "$TMP/big" "$TMP/big.out"; rc=$?
check "_proj_read of a file over its bound is 2" '[[ "$rc" == 2 ]]' "rc=$rc"

# ── _proj_fd_perms ───────────────────────────────────────────────────────────
# The mode of the file OPEN on the descriptor, not of what the name holds now:
# a file renamed over the name after the open does not lend it its mode.
printf 'a\n' > "$TMP/p1"; chmod 640 "$TMP/p1"; printf 'b\n' > "$TMP/p2"; chmod 600 "$TMP/p2"
exec {pfd}<"$TMP/p1"; mv -f "$TMP/p2" "$TMP/p1"
got="$(_proj_fd_perms "$TMP/p1" "$pfd")"; exec {pfd}<&-
if [[ -L "/dev/fd/0" ]]; then
  check "_proj_fd_perms gives the open file's mode, not the mode of what the name now holds" '[[ "$got" == rw-r----- ]]' "got '$got'"
else
  printf 'NOTE: /dev/fd is not a link here (macOS fdescfs); the descriptor-mode check is Linux-only\n'
fi

# ── _proj_write ──────────────────────────────────────────────────────────────
printf 'new\n' > "$TMP/src"
mkdir -p "$TMP/w"
_proj_write "$TMP/src" "$TMP/w/f" rwxr-x---; rc=$?
check "_proj_write writes the file with the mode asked for" \
  '[[ "$rc" == 0 && "$(cat "$TMP/w/f")" == new && "$(_perms_of "$TMP/w/f")" == rwxr-x--- ]]' "rc=$rc perms=$(_perms_of "$TMP/w/f")"
# A target that is a real directory is a failed write, and the temporary file
# made beside it does not stay.
mkdir -p "$TMP/w/d"
_proj_write "$TMP/src" "$TMP/w/d" rw-r--r--; rc=$?
check "_proj_write over a directory fails, and leaves no temporary file" \
  '[[ "$rc" != 0 && -z "$(ls -A "$TMP/w" | grep -F ".d.")" ]]' "rc=$rc left: $(ls -A "$TMP/w" | tr '\n' ' ')"
# No temporary name to be had, or no file to be made there: a failure, never 0.
got="$( ( mktemp() { return 1; }; _proj_write "$TMP/src" "$TMP/w/g" rw-r--r--; echo $? ) )"
check "_proj_write with no temporary name to be had fails" '[[ "$got" == 1 && ! -e "$TMP/w/g" ]]' "got '$got'"
if [[ -z "$ROOT" ]]; then
  mkdir -p "$TMP/ro"; chmod 555 "$TMP/ro"
  _proj_write "$TMP/src" "$TMP/ro/f" rw-r--r--; rc=$?; chmod 755 "$TMP/ro"
  check "_proj_write into a directory it cannot write fails" '[[ "$rc" == 1 && ! -e "$TMP/ro/f" ]]' "rc=$rc"
else
  printf 'NOTE: run as root, which writes any directory; the read-only directory check is not applicable\n'
fi

# ── _proj_ptr and _proj_resolve ──────────────────────────────────────────────
printf 'gitdir: /x\r\n' > "$TMP/ptr1"
_proj_ptr "$TMP/ptr1" v; rc=$?
check "_proj_ptr reads a pointer, its trailing CR and LF cut" '[[ "$rc" == 0 && "$v" == "gitdir: /x" ]]' "rc=$rc v='$v'"
printf 'gitdir: /x\0/y\n' > "$TMP/ptr2"
_proj_ptr "$TMP/ptr2" v; rc=$?
check "_proj_ptr refuses a pointer holding a NUL" '[[ "$rc" == 1 ]]' "rc=$rc v='$v'"
_proj_ptr "$TMP/no-such-ptr" v; rc=$?
check "_proj_ptr of a file that is not there fails" '[[ "$rc" == 1 && -z "$v" ]]' "rc=$rc"
got="$( ( mktemp() { return 1; }; _proj_ptr "$TMP/ptr1" v; echo $? ) )"
check "_proj_ptr with no temporary file to be had fails with 2, which its caller names (PRJ-25)" '[[ "$got" == 2 ]]' "got '$got'"
_proj_resolve "$TMP" no-such-dir v; rc=$?
check "_proj_resolve of a directory that is not there fails, its result empty" '[[ "$rc" == 1 && -z "$v" ]]' "rc=$rc v='$v'"

# ── proj_version_record ──────────────────────────────────────────────────────
mkdir -p "$TMP/vsrc" "$TMP/vdst"; printf 'v9.9.9\n' > "$TMP/vsrc/engine-version"
got="$(proj_version_record "$TMP/vsrc" "$TMP/vdst"; echo "rc=$?")"
check "proj_version_record records the version, saying nothing" \
  '[[ "$got" == rc=0 && "$(cat "$TMP/vdst/engine-version")" == v9.9.9 ]]' "got '$got'"
# The recorded version stays: past the NOTE it removes a stale one.
got="$( ( mktemp() { return 1; }; proj_version_record "$TMP/vsrc" "$TMP/vdst" > "$TMP/pvr.out" 2>&1; echo $? ) )"
check "proj_version_record returns 0 with no temporary directory (its callers run under set -e), says so and stops (PRJ-25)" \
  '[[ "$got" == 0 && "$(cat "$TMP/vdst/engine-version")" == v9.9.9 && "$(wc -l < "$TMP/pvr.out")" -eq 1 && "$(cat "$TMP/pvr.out")" == *"NOTE: could not record the engine version in $TMP/vdst: no temporary directory could be made"* ]]' \
  "got '$got': $(cat "$TMP/pvr.out")"
# Nor does it go with a mktemp that says nothing, and that all is well: looked for in /, there was none.
got="$( ( mktemp() { :; }; proj_version_record "$TMP/vsrc" "$TMP/vdst" > "$TMP/pvr.out" 2>&1; echo $? ) )"
check "proj_version_record with a mktemp that says nothing: the recorded version stays, and it says so" \
  '[[ "$got" == 0 && "$(cat "$TMP/vdst/engine-version")" == v9.9.9 && "$(cat "$TMP/pvr.out")" == *"NOTE: could not record the engine version in $TMP/vdst: no temporary directory could be made"* ]]' \
  "got '$got': $(cat "$TMP/pvr.out"); $(ls -A "$TMP/vdst")"

# ── proj_dest_pin, proj_dest_unpin, _proj_dest_same, proj_dest_ok ────────────
mkdir -p "$TMP/dest"
proj_dest_pin "$TMP/no-such-dest"; rc=$?
check "proj_dest_pin of a directory that is not there fails" '[[ "$rc" == 1 && -z "$_proj_dest_fd" ]]' "rc=$rc"
proj_dest_pin "$TMP/r1"; rc=$?
check "proj_dest_pin of a regular file fails, and pins nothing" '[[ "$rc" == 1 && -z "$_proj_dest_fd" ]]' "rc=$rc"
proj_dest_pin "$TMP/dest"; rc=$?; pfd="$_proj_dest_fd"
check "proj_dest_pin of a directory pins it" '[[ "$rc" == 0 && -n "$pfd" ]] && _proj_dest_same' "rc=$rc"
# Renamed and replaced by a link to where it went: the same directory, by way of
# a link the agent made, which is not the directory this run started in.
mv "$TMP/dest" "$TMP/dest2" && ln -s "$TMP/dest2" "$TMP/dest"
_proj_dest_same; rc=$?
check "_proj_dest_same refuses a destination replaced by a link to the same directory" '[[ "$rc" == 1 ]]' "rc=$rc"
proj_dest_unpin
check "proj_dest_unpin closes the descriptor it pinned" '[[ -z "$_proj_dest_fd" && ! -e "/proc/$$/fd/$pfd" ]]' "fd $pfd"
got="$(proj_dest_unpin 2>&1; echo "rc=$?")"
check "proj_dest_unpin with nothing pinned does nothing, quietly" '[[ "$got" == rc=0 ]]' "got '$got'"
proj_dest_ok "$TMP/dest" 2>/dev/null; rc1=$?
proj_dest_ok "$TMP/r1" 2>/dev/null; rc2=$?
proj_dest_ok "$TMP/dest2"; rc3=$?
check "proj_dest_ok refuses a link and a file, and takes a directory" '[[ "$rc1" == 1 && "$rc2" == 1 && "$rc3" == 0 ]]' "link $rc1, file $rc2, directory $rc3"

# ── _proj_index_tracks ───────────────────────────────────────────────────────
mkrepo() { git init -q "$1" && git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m i; }
mkrepo "$TMP/it"
got="$( ( unset -f _ver_git_runs; _proj_index_tracks "$TMP/it/.git" "$TMP/it/.git"; printf '%s|%s' "$?" "$_proj_why" ) )"
check "_proj_index_tracks with only half of version.sh loaded says version.sh is not loaded" \
  '[[ "$got" == "2|version.sh is not loaded" ]]' "got '$got'"
if [[ -z "$ROOT" ]]; then
  chmod 600 "$TMP/it/.git"
  _proj_index_tracks "$TMP/it/.git" "$TMP/it/.git"; rc=$?; chmod 755 "$TMP/it/.git"
  check "_proj_index_tracks of a git directory that can be read but not searched is not known" \
    '[[ "$rc" == 2 && "$_proj_why" == "its git directory cannot be searched" ]]' "rc=$rc why='$_proj_why'"
fi
: > "$TMP/it/.git/index" 2>/dev/null; git -C "$TMP/it" add -A 2>/dev/null
mkfifo "$TMP/it/.git/sharedindex.0000000000000000000000000000000000000000"
_proj_index_tracks "$TMP/it/.git" "$TMP/it/.git"; rc=$?
check "_proj_index_tracks with a split index part that is a FIFO is not known" \
  '[[ "$rc" == 2 && "$_proj_why" == "its split index is not a regular file" ]]' "rc=$rc why='$_proj_why'"
rm -f "$TMP/it/.git"/sharedindex.*
# A config that is not a regular file is not read: the default object format.
mkrepo "$TMP/ic"; mkdir -p "$TMP/icfg"
_proj_index_tracks "$TMP/ic/.git" "$TMP/icfg"; rc=$?
mkdir -p "$TMP/icfg/config"
_proj_index_tracks "$TMP/ic/.git" "$TMP/icfg"; rc2=$?
check "_proj_index_tracks reads no config that is not a regular file" '[[ "$rc" == "$rc2" && "$rc2" != 2 ]]' "plain $rc, config a directory $rc2 ($_proj_why)"
# git is run from /, and a TMPDIR that is no whole path is meant from here.
mkdir -p "$TMP/rel/tmp"; git init -q "$TMP/rel/r"; mkdir "$TMP/rel/r/.ai-containers"; : > "$TMP/rel/r/.ai-containers/x"; git -C "$TMP/rel/r" add -f .ai-containers/x
got="$(cd "$TMP/rel" && export TMPDIR=tmp && _proj_index_tracks "$TMP/rel/r/.git" "$TMP/rel/r/.git"; printf '%s|%s|%s' "$?" "${_proj_tracked%$'\n'}" "$_proj_why")"
check "_proj_index_tracks reads an index with a TMPDIR that is no whole path" '[[ "$got" == "0|.ai-containers/x|" ]]' "got '$got'"
left="$(cd "$TMP/rel" && find . -mindepth 1 -path ./r -prune -o -print | tr '\n' ' ')"
check "  … and leaves nothing behind" '[[ "$left" == "./tmp " ]]' "there: $left"
# A mktemp that says nothing and ends with 0 has made nothing: its empty answer, made a whole path, was the
# folder one is in, and that was removed.
mkdir "$TMP/mine"; echo mine > "$TMP/mine/f"
got="$(cd "$TMP/mine" && mktemp() { :; } && _proj_index_tracks "$TMP/rel/r/.git" "$TMP/rel/r/.git"; printf '%s|%s' "$?" "$_proj_why")"
check "_proj_index_tracks with a mktemp that says nothing: no temporary directory, and the folder one is in stays" \
  '[[ "$got" == "2|no temporary directory" && "$(ls -A "$TMP/mine" 2>/dev/null)" == f && "$(cat "$TMP/mine/f")" == mine ]]' "got '$got', there: $(ls -dA "$TMP/mine" "$TMP/mine"/* 2>&1 | tr '\n' ' ')"
# An object format that passes the name check but that git does not know.
mkrepo "$TMP/if"; git -C "$TMP/if" config extensions.objectformat md5
_proj_index_tracks "$TMP/if/.git" "$TMP/if/.git"; rc=$?
check "_proj_index_tracks of an object format git does not know says so" \
  '[[ "$rc" == 2 && "$_proj_why" == "its object format is not one git knows" ]]' "rc=$rc why='$_proj_why'"

# ── _proj_ignored_elsewhere ──────────────────────────────────────────────────
mkrepo "$TMP/ie"
got="$( ( unset -f _ver_run _ver_git_runs; _proj_ignored_elsewhere "$TMP/ie/.git" "$TMP/ie"; echo $? ) )"
check "_proj_ignored_elsewhere with version.sh not loaded says not ignored" '[[ "$got" == 1 ]]' "got '$got'"
# Half of it loaded, and the global excludes file holding the line: still not
# taken for ignored, since without git the excludes file in use is not known.
mkdir -p "$HOME/.config/git"; printf '/.ai-containers/\n' > "$HOME/.config/git/ignore"
got="$( ( unset -f _ver_git_runs; _proj_ignored_elsewhere "$TMP/ie/.git" "$TMP/ie"; echo $? ) )"
rm -f "$HOME/.config/git/ignore"
check "_proj_ignored_elsewhere with half of version.sh loaded says not ignored" '[[ "$got" == 1 ]]' "got '$got'"

# ── ensure_ai_containers_ignored ─────────────────────────────────────────────
# Every way out returns 0: sync-to-projects.sh and project-init.sh run under
# set -e, and a 1 ended the sync of every project after this one.
eai() { ensure_ai_containers_ignored "$1" > "$TMP/eai.out" 2>&1; echo $?; }
P="$TMP/eai"
mkrepo "$P/plain"
got="$(AI_CONTAINERS_NO_GITIGNORE=1 eai "$P/plain")"
check "with AI_CONTAINERS_NO_GITIGNORE=1 it returns 0 and writes nothing" '[[ "$got" == 0 && ! -e "$P/plain/.gitignore" ]]' "got '$got'"
got="$(eai "$P/plain")"
check "a plain repository gets the line, and is told so" \
  '[[ "$got" == 0 ]] && grep -qx "/.ai-containers/" "$P/plain/.gitignore" && grep -qF "Added /.ai-containers/ to plain/.gitignore" "$TMP/eai.out"' "got '$got': $(cat "$TMP/eai.out")"
# A .gitignore ending in a newline gets no blank line before the added ones.
mkrepo "$P/nl"; printf 'node_modules/\n' > "$P/nl/.gitignore"
got="$(eai "$P/nl")"
check "a .gitignore that ends in a newline gets none added before the line" \
  '[[ "$got" == 0 && "$(sed -n 2p "$P/nl/.gitignore")" == "# AI sandbox tooling"* ]]' "got '$got': $(head -3 "$P/nl/.gitignore" | tr '\n' '|')"
mkdir -p "$P/lnk" && mkrepo "$TMP/lnktarget" && ln -s "$TMP/lnktarget/.git" "$P/lnk/.git"
got="$(eai "$P/lnk")"
check "a .git that is a link: 0, named" '[[ "$got" == 0 ]] && grep -qF "its .git is a link" "$TMP/eai.out"' "got '$got'"
mkdir -p "$P/badfile" && printf 'not a pointer\n' > "$P/badfile/.git"
got="$(eai "$P/badfile")"
check "a .git file that is no pointer: 0, named" '[[ "$got" == 0 ]] && grep -qF "names no git directory" "$TMP/eai.out"' "got '$got'"
# A .git file without its "gitdir: " that names a directory is no pointer
# either: git refuses it, and so does this.
mkdir -p "$P/bare" && printf '%s\n' "$TMP/lnktarget/.git" > "$P/bare/.git"
got="$(eai "$P/bare")"
check "a .git file naming a directory without gitdir: is no pointer" \
  '[[ "$got" == 0 && ! -e "$P/bare/.gitignore" ]] && grep -qF "names no git directory" "$TMP/eai.out"' "got '$got': $(cat "$TMP/eai.out")"
mkrepo "$P/gil" && ln -s "$TMP/r1" "$P/gil/.gitignore"
got="$(eai "$P/gil")"
check "a .gitignore that is a link: 0, named" '[[ "$got" == 0 && "$(cat "$TMP/r1")" == hello ]] && grep -qF "is a link" "$TMP/eai.out"' "got '$got'"
mkrepo "$P/gib" && head -c 4200000 /dev/zero | tr '\0' a > "$P/gib/.gitignore"
got="$(eai "$P/gib")"
check "a .gitignore too large to read: 0, named" '[[ "$got" == 0 ]] && grep -qF "too large to read" "$TMP/eai.out"' "got '$got'"
mkrepo "$P/cd" && printf 'nowhere\n' > "$P/cd/.git/commondir"
got="$(eai "$P/cd")"
check "a commondir that cannot be read: 0, named" '[[ "$got" == 0 ]] && grep -qF "commondir of its git directory cannot be read" "$TMP/eai.out"' "got '$got'"
mkrepo "$P/ex" && printf '/.ai-containers/\n' > "$P/ex/.git/info/exclude"
got="$(eai "$P/ex")"
check "a repository whose info/exclude holds the line: 0, nothing written" '[[ "$got" == 0 && ! -e "$P/ex/.gitignore" ]]' "got '$got'"
mkrepo "$P/tr" && mkdir -p "$P/tr/.ai-containers" && : > "$P/tr/.ai-containers/x" && git -C "$P/tr" add -f .ai-containers/x
got="$(eai "$P/tr")"
check "a repository that tracks .ai-containers/: 0, nothing written" '[[ "$got" == 0 && ! -e "$P/tr/.gitignore" ]]' "got '$got': $(cat "$TMP/eai.out")"
mkrepo "$P/plain3"
got="$( ( mktemp() { return 1; }; ensure_ai_containers_ignored "$P/plain3" > "$TMP/eai.out" 2>&1; echo $? ) )"
check "with no temporary directory to be had: 0, nothing written, and says so (PRJ-25)" \
  '[[ "$got" == 0 && ! -e "$P/plain3/.gitignore" && "$(grep -c NOTE "$TMP/eai.out")" == 1 ]] && grep -qF "not added to plain3/.gitignore: no temporary directory could be made." "$TMP/eai.out"' "got '$got': $(cat "$TMP/eai.out")"
got="$( ( mktemp() { :; }; ensure_ai_containers_ignored "$P/plain3" > "$TMP/eai.out" 2>&1; echo $? ) )"
check "  … and so with a mktemp that says nothing, and that all is well" \
  '[[ "$got" == 0 && ! -e "$P/plain3/.gitignore" && "$(cat "$TMP/eai.out")" == *"not added to plain3/.gitignore: no temporary directory could be made."* ]]' "got '$got': $(cat "$TMP/eai.out")"
# A .git file is read into a temporary file first: with none to be had, that
# is the reason given, not that the file names no git directory (PRJ-25).
mkrepo "$TMP/gfreal"; mkdir -p "$P/gfile"; printf 'gitdir: %s\n' "$TMP/gfreal/.git" > "$P/gfile/.git"
got="$( ( mktemp() { return 1; }; ensure_ai_containers_ignored "$P/gfile" > "$TMP/eai.out" 2>&1; echo $? ) )"
check "a .git file with no temporary file to be had: 0, nothing written, and that reason given (PRJ-25)" \
  '[[ "$got" == 0 && ! -e "$P/gfile/.gitignore" ]] && grep -qF "not added to gfile/.gitignore: no temporary directory could be made." "$TMP/eai.out" && ! grep -qF "names no git directory" "$TMP/eai.out"' "got '$got': $(cat "$TMP/eai.out")"
got="$(eai "$P/gfile")"
check "  … and the same .git file, read, gets the line" '[[ "$got" == 0 ]] && grep -qx "/.ai-containers/" "$P/gfile/.gitignore"' "got '$got': $(cat "$TMP/eai.out")"

# ── ensure_inner_gitignore ───────────────────────────────────────────────────
I="$TMP/inner"; mkdir -p "$I"
got="$(ensure_inner_gitignore "$I"; echo "rc=$?")"
check "a missing inner .gitignore is written, and that is said" '[[ "$got" == *"Backfilled .ai-containers/.gitignore patterns."*rc=0 ]] && grep -qx sandbox.local.env "$I/.gitignore"' "got '$got'"
# Complete already: not rewritten (its inode stays), nothing said.
ino1="$(ls -i "$I/.gitignore" | awk '{print $1}')"
got="$(ensure_inner_gitignore "$I"; echo "rc=$?")"
ino2="$(ls -i "$I/.gitignore" | awk '{print $1}')"
check "a complete inner .gitignore is not rewritten" '[[ "$got" == rc=0 && "$ino1" == "$ino2" ]]' "got '$got', inode $ino1 then $ino2"
# Ending in a newline, missing patterns: no blank line before them.
printf 'mine\n' > "$I/.gitignore"
ensure_inner_gitignore "$I" >/dev/null
check "an inner .gitignore that ends in a newline gets none added before the patterns" '[[ "$(sed -n 2p "$I/.gitignore")" == .agent-blocked/ ]]' "$(head -3 "$I/.gitignore" | tr '\n' '|')"
mkdir -p "$TMP/inner2"; printf 'mine\n' > "$TMP/inner2/.gitignore"
got="$( ( mktemp() { return 1; }; ensure_inner_gitignore "$TMP/inner2" > "$TMP/eig.out" 2>&1; echo $? ) )"
check "ensure_inner_gitignore returns 0 with no temporary directory (its callers run under set -e), and says so (PRJ-25)" \
  '[[ "$got" == 0 && "$(cat "$TMP/inner2/.gitignore")" == mine && "$(wc -l < "$TMP/eig.out")" -eq 1 && "$(cat "$TMP/eig.out")" == *"NOTE: could not backfill $TMP/inner2/.gitignore: no temporary directory could be made"* ]]' \
  "got '$got': $(cat "$TMP/eig.out")"
got="$( ( mktemp() { :; }; ensure_inner_gitignore "$TMP/inner2" > "$TMP/eig.out" 2>&1; echo $? ) )"
check "  … and so with a mktemp that says nothing, and that all is well" \
  '[[ "$got" == 0 && "$(cat "$TMP/inner2/.gitignore")" == mine && "$(cat "$TMP/eig.out")" == *"NOTE: could not backfill $TMP/inner2/.gitignore: no temporary directory could be made"* ]]' "got '$got': $(cat "$TMP/eig.out")"

# ── More of what the syncing tests reach, here on its own ────────────────────
# So that this file alone kills what tests/test-sync-project.sh and
# tests/test-init-no-follow.sh do, at a fraction of their time per mutant.
G6=(git -c user.email=t@example.invalid -c user.name=t -c init.defaultBranch=main)
# _proj_fd_is: a descriptor open on another file is not the path's.
printf 'x\n' > "$TMP/fa"; printf 'y\n' > "$TMP/fb"
exec {qfd}<"$TMP/fb"; _proj_fd_is "$TMP/fa" "$qfd"; rc=$?; exec {qfd}<&-
check "_proj_fd_is of a path and a descriptor open on another file is false" '[[ "$rc" == 1 ]]' "rc=$rc"
if [[ -z "$ROOT" ]]; then
  printf 's\n' > "$TMP/unr"; chmod 000 "$TMP/unr"
  _proj_read "$TMP/unr" "$TMP/unr.out" 2>/dev/null; rc=$?; chmod 600 "$TMP/unr"
  check "_proj_read of a file that cannot be opened fails" '[[ "$rc" == 1 ]]' "rc=$rc"
fi
# _proj_write refuses once the pinned destination is no longer the directory
# this run started in.
mkdir -p "$TMP/pd"; proj_dest_pin "$TMP/pd"
mv "$TMP/pd" "$TMP/pd2" && mkdir -p "$TMP/pd"
_proj_write "$TMP/src" "$TMP/pd/f" rw-r--r-- 2>/dev/null; rc=$?; proj_dest_unpin
check "_proj_write refuses once the destination was replaced" '[[ "$rc" == 1 && ! -e "$TMP/pd/f" ]]' "rc=$rc"
# _proj_resolve, relative from the directory given, absolute as it is,
# wherever it is called from.
mkdir -p "$TMP/rs/sub"
# shellcheck disable=SC2034  # read in check's condition, which shellcheck does not parse
rsp="$(cd -P "$TMP/rs/sub" && pwd)"
got1="$(cd / && _proj_resolve "$TMP/rs" sub v && printf '%s' "$v")"
got2="$(cd / && _proj_resolve "$TMP/elsewhere" "$TMP/rs/sub" v && printf '%s' "$v")"
check "_proj_resolve takes a relative path from the directory given, an absolute one as it is" '[[ "$got1" == "$rsp" && "$got2" == "$rsp" ]]' "rel '$got1' abs '$got2'"
# ensure_ai_containers_ignored, more of its ways.
mkdir -p "$P/norepo"
got="$(eai "$P/norepo")"
check "a project that is no repository: 0, nothing written" '[[ "$got" == 0 && ! -e "$P/norepo/.gitignore" && ! -s "$TMP/eai.out" ]]' "got '$got'"
mkrepo "$P/dl" && ln -s "$TMP/dangling-target" "$P/dl/.gitignore"
got="$(eai "$P/dl")"
check "a dangling link as .gitignore is kept, not written through, and named" \
  '[[ "$got" == 0 && -L "$P/dl/.gitignore" && ! -e "$TMP/dangling-target" ]] && grep -qF "is a link" "$TMP/eai.out"' "got '$got'"
mkrepo "$P/has" && printf 'x\n/.ai-containers/\n' > "$P/has/.gitignore"; ino1="$(ls -i "$P/has/.gitignore" | awk '{print $1}')"
got="$(eai "$P/has")"; ino2="$(ls -i "$P/has/.gitignore" | awk '{print $1}')"
check "a .gitignore that holds the line already is left as it is" '[[ "$got" == 0 && "$ino1" == "$ino2" && ! -s "$TMP/eai.out" ]]' "got '$got', inode $ino1 then $ino2"
mkrepo "$P/nonl" && printf 'node_modules/' > "$P/nonl/.gitignore"
got="$(eai "$P/nonl")"
check "a .gitignore with no final newline keeps its last line apart" \
  '[[ "$got" == 0 && "$(sed -n 1p "$P/nonl/.gitignore")" == node_modules/ && "$(sed -n 2p "$P/nonl/.gitignore")" == "# AI sandbox tooling"* ]]' "$(head -2 "$P/nonl/.gitignore" | tr '\n' '|')"
mkdir -p "$P/noidx" && "${G6[@]}" -C "$P/noidx" init -q && rm -f "$P/noidx/.git/index"
got="$(eai "$P/noidx")"
check "a repository with no index gets the line" '[[ "$got" == 0 ]] && grep -qx "/.ai-containers/" "$P/noidx/.gitignore"' "got '$got': $(cat "$TMP/eai.out")"
mkdir -p "$P/bad" && "${G6[@]}" -C "$P/bad" init -q && printf 'garbage' > "$P/bad/.git/index"
got="$(eai "$P/bad")"
check "an index git cannot read adds nothing, and is named" '[[ "$got" == 0 && ! -e "$P/bad/.gitignore" ]] && grep -qF "git could not read its index" "$TMP/eai.out"' "got '$got': $(cat "$TMP/eai.out")"
FI="$P/fifoidx"; mkdir -p "$FI" && "${G6[@]}" -C "$FI" init -q && rm -f "$FI/.git/index" && mkfifo "$FI/.git/index"
( exec 3<>"$FI/.git/index"; exec sleep 20 ) & w6=$!
got="$(eai "$FI")"; kill "$w6" 2>/dev/null; wait "$w6" 2>/dev/null
check "a FIFO index adds nothing, and is named" '[[ "$got" == 0 && ! -e "$FI/.gitignore" ]] && grep -qF "its index is not a regular file" "$TMP/eai.out"' "got '$got': $(cat "$TMP/eai.out")"
rg6="$(command -v git)"; mkdir -p "$TMP/slowgit"
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = ls-files ] && exec sleep 8; done\nexec %q "$@"\n' "$rg6" > "$TMP/slowgit/git"; chmod +x "$TMP/slowgit/git"
SG="$P/slow"; mkdir -p "$SG" && "${G6[@]}" -C "$SG" init -q && : > "$SG/f" && "${G6[@]}" -C "$SG" add f
t6=$SECONDS; got="$( _ver_secs=1; PATH="$TMP/slowgit:$PATH"; eai "$SG" )"; t6=$(( SECONDS - t6 ))
check "an index read that takes too long adds nothing, and is named" '[[ "$got" == 0 && ! -e "$SG/.gitignore" ]] && grep -qF "within 1 s" "$TMP/eai.out" && (( t6 < 6 ))' "got '$got' in ${t6}s: $(cat "$TMP/eai.out")"
mksparse() {  # DIR CONE-DIR
  mkdir -p "$1/.ai-containers" "$1/src" && "${G6[@]}" -C "$1" init -q && : > "$1/.ai-containers/x" && : > "$1/src/y" \
    && "${G6[@]}" -C "$1" add . && "${G6[@]}" -C "$1" commit -qm s \
    && "${G6[@]}" -C "$1" sparse-checkout init --cone --sparse-index >/dev/null 2>&1 \
    && "${G6[@]}" -C "$1" sparse-checkout set "$2" >/dev/null 2>&1 \
    && [[ "$("${G6[@]}" -C "$1" config --get index.sparse)" == true ]]
}
if mksparse "$P/sp" src && mksparse "$P/spc" .ai-containers; then
  got="$(eai "$P/sp")"
  check "a sparse index git can read only in part adds nothing, and is named" '[[ "$got" == 0 && ! -e "$P/sp/.gitignore" ]] && grep -qF "only in part" "$TMP/eai.out"' "got '$got': $(cat "$TMP/eai.out")"
  got="$(eai "$P/spc")"
  check "a sparse index that lists the copy counts as tracking it" '[[ "$got" == 0 && ! -e "$P/spc/.gitignore" && ! -s "$TMP/eai.out" ]]' "got '$got': $(cat "$TMP/eai.out")"
else
  printf 'NOTE: this git makes no sparse index; the sparse-index checks are not applicable\n'
fi

# ── proj_untracked_note ──────────────────────────────────────────────────────
# A project that keeps the engine in git is told which synced files its index
# lacks (GAP-39); every other one is told nothing, and every way out is a 0, for
# a sync under set -e.
U="$TMP/unt"
mkeng() {  # DIR TRACKED-FILE... — a repository with a, b and Dockerfile there, those in its index
  local d="$1" f; shift
  mkrepo "$d" && mkdir -p "$d/.ai-containers/tools.d" || return 1
  for f in Dockerfile a.sh b.sh tools.d/t.conf; do printf 'x\n' > "$d/.ai-containers/$f"; done
  for f in "$@"; do git -C "$d" add -f -- ".ai-containers/$f" || return 1; done
}
unt() { local d="$1"; shift; ( set -e; proj_untracked_note "$d" "$@" ) > "$TMP/unt.out" 2>&1; echo $?; }
mkeng "$U/two" Dockerfile a.sh
got="$(unt "$U/two" a.sh b.sh Dockerfile tools.d/t.conf gone.sh)"
check "untracked note: the synced files the index lacks are counted and named, each in the command" \
  '[[ "$got" == 0 && "$(grep -c "NOTE: two keeps .ai-containers/ in git, but not 2 of the files" "$TMP/unt.out")" == 1 ]] && grep -qx "        git -C $U/two add -f -- .ai-containers/b.sh .ai-containers/tools.d/t.conf" "$TMP/unt.out"' "got '$got': $(cat "$TMP/unt.out")"
check "untracked note: what to read before git runs there is said" 'grep -qF "with no git: cat -v $U/two/.git/config. To add them:" "$TMP/unt.out"' "$(cat "$TMP/unt.out")"
git -C "$U/two" add -f -- .ai-containers/b.sh .ai-containers/tools.d/t.conf
got="$(unt "$U/two" a.sh b.sh Dockerfile tools.d/t.conf gone.sh)"
check "untracked note: nothing once they are staged" '[[ "$got" == 0 && ! -s "$TMP/unt.out" ]]' "got '$got': $(cat "$TMP/unt.out")"
# git is started in /, not in the folder the sync was: a version manager that stands in for it
# reads there which git to run, and an agent writes there.
mkdir "$TMP/unt-bin"; printf '#!/bin/sh\nprintf "%%s\\t%%s\\n" "$PWD" "$1" >> "%s"\nexec "%s" "$@"\n' "$TMP/unt-ran" "$(command -v git)" > "$TMP/unt-bin/git"; chmod +x "$TMP/unt-bin/git"
mkeng "$U/slash" Dockerfile
got="$(cd "$U/slash" && PATH="$TMP/unt-bin:$PATH" unt "$U/slash" a.sh)"
check "untracked note: git is started in /" '[[ "$got" == 0 && "$(wc -l < "$TMP/unt-ran")" -ge 3 && -z "$(grep -v $'"'"'^/\t'"'"' "$TMP/unt-ran")" ]] && grep -qF "but not 1 of" "$TMP/unt.out"' "got '$got': $(cat "$TMP/unt.out"); ran: $(tr '\n' ' ' < "$TMP/unt-ran")"
# A name that only starts or ends like one in the index is not in it.
mkeng "$U/part" Dockerfile tools.d/t.conf; printf 'x\n' > "$U/part/.ai-containers/t.conf"; printf 'x\n' > "$U/part/.ai-containers/Docker"
got="$(unt "$U/part" t.conf Docker)"
check "untracked note: a name is matched whole" '[[ "$got" == 0 ]] && grep -qF "but not 2 of" "$TMP/unt.out" && grep -qF -- "-- .ai-containers/t.conf .ai-containers/Docker" "$TMP/unt.out"' "got '$got': $(cat "$TMP/unt.out")"
# Each name is quoted for a paste, and one git would quote (a byte past ASCII)
# is known by its own spelling.
mkeng "$U/odd" Dockerfile; printf 'x\n' > "$U/odd/.ai-containers/my \$(x).txt"; printf 'x\n' > "$U/odd/.ai-containers/café.txt"
git -C "$U/odd" add -f -- .ai-containers/café.txt
got="$(unt "$U/odd" 'my $(x).txt' café.txt)"
check "untracked note: a file's name is quoted, and one past ASCII is found in the index" \
  '[[ "$got" == 0 ]] && grep -qF "but not 1 of" "$TMP/unt.out" && grep -qxF "        git -C $U/odd add -f -- .ai-containers/my\\ \\\$\\(x\\).txt" "$TMP/unt.out"' "got '$got': $(cat "$TMP/unt.out")"
# An index the agent filled does not hold the sync up: each file is looked up
# in it, not searched for (340 files in 40,000 names take over 10 s that way).
mkeng "$U/huge" Dockerfile
hb="$(printf x | git -C "$U/huge" hash-object -w --stdin)"
awk -v b="$hb" 'BEGIN { for (i = 0; i < 40000; i++) printf "100644 %s\t.ai-containers/z/%06d\n", b, i }' | git -C "$U/huge" update-index --index-info
many=(); for (( n = 0; n < 340; n++ )); do many+=("m$n"); printf 'x\n' > "$U/huge/.ai-containers/m$n"; done
# The read has a minute, not version.sh's 10 s, and its answer then stands in
# for it: what is timed is the lookup alone.
vs="${_ver_secs:-}"; _ver_secs=60; _proj_index_tracks "$U/huge/.git" "$U/huge/.git"; _ver_secs="$vs"
hn="$(grep -c . <<<"$_proj_tracked")"
t6=$SECONDS; got="$( ( _hl="$_proj_tracked"; _proj_index_tracks() { _proj_tracked="$_hl"; }; proj_untracked_note "$U/huge" "${many[@]}" > "$TMP/unt.out"; echo $? ) )"; t6=$(( SECONDS - t6 ))
check "untracked note: 340 files against an index of 40,000 names take a few seconds at most" \
  '[[ "$got" == 0 && "$hn" == 40001 ]] && (( t6 < 6 )) && grep -qF "but not 340 of" "$TMP/unt.out"' "got '$got', $hn names, ${t6}s: $(head -c 200 "$TMP/unt.out")"
mkeng "$U/conf" a.sh
got="$(unt "$U/conf" b.sh Dockerfile)"
check "untracked note: a project that versions some files but not the engine is left alone" '[[ "$got" == 0 && ! -s "$TMP/unt.out" ]]' "got '$got': $(cat "$TMP/unt.out")"
mkdir -p "$U/none/.ai-containers"; : > "$U/none/.ai-containers/b.sh"
got="$(unt "$U/none" b.sh)"
check "untracked note: a project that is no repository gets none" '[[ "$got" == 0 && ! -s "$TMP/unt.out" ]]' "got '$got': $(cat "$TMP/unt.out")"
mkrepo "$U/empty" && mkdir -p "$U/empty/.ai-containers" && : > "$U/empty/.ai-containers/b.sh"
got="$(unt "$U/empty" b.sh)"
check "untracked note: a repository that tracks none of it gets none" '[[ "$got" == 0 && ! -s "$TMP/unt.out" ]]' "got '$got': $(cat "$TMP/unt.out")"
mkeng "$U/cd" Dockerfile && printf 'nowhere\n' > "$U/cd/.git/commondir"
got="$(unt "$U/cd" b.sh)"
check "untracked note: a commondir that cannot be read gives none, and a 0" '[[ "$got" == 0 && ! -s "$TMP/unt.out" ]]' "got '$got': $(cat "$TMP/unt.out")"
# A .git file (a linked worktree, a submodule) is followed; the path is quoted.
mkdir -p "$U/sp ace" && mv "$U/part/.ai-containers" "$U/sp ace/" && printf 'gitdir: %s\n' "$U/part/.git" > "$U/sp ace/.git"
got="$(unt "$U/sp ace" a.sh)"
check "untracked note: a .git file is followed, and the project's path quoted" \
  '[[ "$got" == 0 ]] && grep -qF "NOTE: sp ace keeps" "$TMP/unt.out" && grep -qF "unt/sp\\ ace add -f -- .ai-containers/a.sh" "$TMP/unt.out"' "got '$got': $(cat "$TMP/unt.out")"
# An index read only in part lists some of what is there: no claim is made.
if [[ -d "$P/spc/.git" && "$("${G6[@]}" -C "$P/spc" config --get index.sparse 2>/dev/null)" == true ]]; then
  : > "$P/spc/.ai-containers/Dockerfile"; : > "$P/spc/.ai-containers/b.sh"; "${G6[@]}" -C "$P/spc" add -f .ai-containers/Dockerfile
  got="$(unt "$P/spc" b.sh)"
  _proj_index_tracks "$P/spc/.git" "$P/spc/.git"; rc=$?
  check "untracked note: an index read only in part gives none" '[[ "$got" == 0 && ! -s "$TMP/unt.out" && "$rc" == 0 && -z "$_proj_tracked" ]]' "got '$got', tracks $rc: $(cat "$TMP/unt.out")"
fi
# ── proj_secret_note ─────────────────────────────────────────────────────────
# A container.env that git has goes to everybody with the repository. What looks like a token
# in it is named, by its variable and never by its value.
sec() { ( set -e; proj_secret_note "$1" ) > "$TMP/sec.out" 2>&1; echo $?; }
# mksec DIR LINE...: a repository whose index has a container.env of those lines
mksec() { local d="$1"; shift; mkrepo "$d" && mkdir -p "$d/.ai-containers" && printf '%s\n' "$@" > "$d/.ai-containers/container.env" && git -C "$d" add -f .ai-containers/container.env; }
V="$TMP/sec" X=s3cr3tVALUE0123456789
mksec "$V/one" 'POSTGRES_ROLES=app' "GITLAB_SHOP_TOKEN=glpat-$X" 'NEXT_TELEMETRY_DISABLED=1'
got="$(sec "$V/one")"
check "secret note: a token in a container.env that git has is named, with where it belongs" \
  '[[ "$got" == 0 && "$(grep -c "^  WARNING: git has .ai-containers/container.env of one, and in it GITLAB_SHOP_TOKEN looks like a secret" "$TMP/sec.out")" == 1 ]] && grep -qF ".ai-containers/container.local.env" "$TMP/sec.out"' "got '$got': $(cat "$TMP/sec.out")"
check "secret note: … never its value, nor a name that is none" '! grep -qE "s3cr3t|glpat|POSTGRES|TELEMETRY" "$TMP/sec.out"' "$(cat "$TMP/sec.out")"
git -C "$V/one" update-index --skip-worktree .ai-containers/container.env
got="$(sec "$V/one")"; check "secret note: … also where git was told to pass the file over, which the next clone does not know" '[[ "$got" == 0 ]] && grep -q "GITLAB_SHOP_TOKEN looks like" "$TMP/sec.out"' "$(cat "$TMP/sec.out")"
# What counts as one is asked of the function itself: names from lines, never a value.
names_of() { printf '%s\n' "$@" | _proj_secret_names | tr '\n' ' '; }
miss=""; n=0
for v in glpat- gldt- glrt- glft- glagent- ghp_ gho_ ghs_ github_pat_ sk-ant- sk-proj- sk-svcacct- sk_live_ rk_live_ xoxb- xoxp- xapp- npm_ HRKU- AKIA AIza hf_ dop_v1_ dckr_pat_ pypi- ATATT dt0c01. dt0s16.; do
  n=$((n + 1)); [[ "$(names_of "PLAIN_NAME=$v$X")" == "PLAIN_NAME " ]] || miss+=" $v"
done
check "secret names: a value that begins as tokens do ($n kinds)" '[[ -z "$miss" ]]' "not named:$miss"
got="$(names_of "A1=\"glpat-$X\"" "# A2=glpat-$X" "  A3='ghp_$X'" "export A4=ghp_$X" "A5 = glpat-$X" "A6=https://oauth2:glpat-$X@gitlab.example/x.git" \
  "A7={\"github-oauth\":{\"github.com\":\"ghp_$X\"}}" "A8=Bearer ghp_$X" 'A9=-----BEGIN RSA PRIVATE KEY-----' "A10=ghp_abcdefghijKLMNOPQRST" "A11=glpat-$X   ")"
check "secret names: … in quotes, a comment, a URL, JSON, behind Bearer, export or blanks" '[[ "$got" == "A1 A2 A3 A4 A5 A6 A7 A8 A9 A10 A11 " ]]' "$got"
got="$(names_of "DB_PASSWORD=$X" "STRIPE_SECRET=$X" "MY_API_KEY=$X" "app_token=$X" "AWS_SECRET_ACCESS_KEY=$X" "SECRET_KEY_BASE=$X" "RAILS_MASTER_KEY=$X" "APP_KEY=base64:$X=" "MY_TOKEN_PROD=$X" "TOKEN_2=$X" "SMTP_PASS=$X" "DB_PASSWORD_DEV=a\$$X  ")"
check "secret names: a name that says so, with a value that can be one" '[[ "$got" == "DB_PASSWORD STRIPE_SECRET MY_API_KEY app_token AWS_SECRET_ACCESS_KEY SECRET_KEY_BASE RAILS_MASTER_KEY APP_KEY MY_TOKEN_PROD TOKEN_2 SMTP_PASS DB_PASSWORD_DEV " ]]' "$got"
quiet=('POSTGRES_PASSWORD=postgres' 'DB_PASSWORD=' 'MY_TOKEN' 'TOKEN_URL=https://login.example.com/oauth2/v1/token' 'AUTH_TOKEN=https://x.example.com/abc123def456' \
  'API_KEY=change me to your own key 1' 'KEYCLOAK_REALM=abcdefghijklmnop1234' 'PASSWORD=aaaaaaaaaaaaaaaaaaaaaaaa' 'SECRET_KEY=${SECRET_KEY_FROM_VAULT_1}' 'SECRET_KEY=$SECRET_KEY_FROM_VAULT_1' \
  'PUBLIC_KEY=ssh-ed25519-abcdef123456' 'API_KEY=/var/lib/cache/v12/abcdef' '# a comment on tokens' 'DATABASE_URL=postgres://app:app@localhost/app1' 'DB_SECRET=arn:aws:secretsmanager:eu-1:123456789012:secret:db' \
  '# npm_config_cache is set by the image, not here' '#hf_home is on the volume of the group' '# sk_live_ keys belong in container.local.env' '# glpat-... goes into container.local.env' \
  'MY_TOKEN=glpat-xxxxxxxxxxxxxxxxxxxx' 'MY_TOKEN=glpat-<your token here>' 'NPM_CONFIG_USERCONFIG=/x/npm_config_abcdefghijk1234' '# DB_PASSWORD=Change1me-before-you-start' 'X=myghp_abcdefghij0123456789' 'POSTGRES_PASS=app')
got="$(names_of "${quiet[@]}")"; check "secret names: none for what is no token (${#quiet[@]} lines)" '[[ -z "$got" ]]' "$got"
got="$(names_of "glpat-$X" "# old value: glpat-$X" $'A\033[31mB=glpat-'"$X" "A B=glpat-$X" "OK_1=ghp_$X" "OK_1=ghp_$X")"
check "secret names: a line whose name is none is named by its number, and each name once" '[[ "$got" == "line 1 line 2 line 3 line 4 OK_1 " ]]' "$(cat -v <<<"$got")"
got="$(names_of "ghp_$X=" "# npm_$X = my old one" "github_pat_$X=ghp_$X" "$(printf 'A%.0s' {1..80})=glpat-$X")"
check "secret names: a token that stands where the name should is not taken for one" '[[ "$got" == "line 1 line 2 line 3 line 4 " ]]' "$got"
# An agent can write that file, and no line of it holds a sync up.
t0=$SECONDS; got="$({ for i in {1..15}; do printf 'A%s=' "$i"; awk 'BEGIN { for (i = 0; i < 8000; i++) printf "glpat-a " }'; echo; done; printf 'LONG=glpat-%s' "$X"; head -c 200000 /dev/zero | tr '\0' x; printf '\nLAST=glpat-%s\n' "$X"; } | _proj_secret_names | tr '\n' ' ')"
check "secret names: lines made to take long do not, and one longer than docker reads is passed over" '[[ "$got" == "LAST " ]] && (( SECONDS - t0 < 8 ))' "$((SECONDS - t0)) s: $got"
# Of one line 200 beginnings are looked at, and not one more: what stands behind them is not found.
begins() { awk -v n="$1" 'BEGIN { for (i = 0; i < n; i++) printf "glpat-a " }'; }
got="$(names_of "IN_199=$(begins 199)glpat-$X" "IN_200=$(begins 200)glpat-$X")"
check "secret names: a token is found as the 200th thing that begins like one, and not as the 201st" '[[ "$got" == "IN_199 " ]]' "$got"
got="$(printf 'NUL\0_TOKEN=ghp_%s\r\nLAST_TOKEN=ghp_%s' "$X" "$X" | _proj_secret_names | tr '\n' ' ')"; check "secret names: a NUL, a CR and a last line with no end change nothing" '[[ "$got" == "NUL_TOKEN LAST_TOKEN " ]]' "$(cat -v <<<"$got")"

mksec "$V/many" A_TOKEN=glpat-$X B_TOKEN=glpat-$X A_TOKEN=glpat-$X C_TOKEN=glpat-$X D_TOKEN=glpat-$X E_TOKEN=glpat-$X F_TOKEN=glpat-$X G_TOKEN=glpat-$X
sec "$V/many" >/dev/null; check "secret note: five names, each once, and then how many" 'grep -q "A_TOKEN, B_TOKEN, C_TOKEN, D_TOKEN, E_TOKEN and 2 more look like secrets" "$TMP/sec.out" && grep -q "replace it where it was made" "$TMP/sec.out"' "$(cat "$TMP/sec.out")"
# The project need not be the top of its repository, and .ai-containers can be one itself.
mkrepo "$V/mono" && mkdir -p "$V/mono/apps/shop/.ai-containers" && printf 'T=glpat-%s\n' "$X" > "$V/mono/apps/shop/.ai-containers/container.env" && git -C "$V/mono" add -f .
got="$(sec "$V/mono/apps/shop")"; check "secret note: a project in a folder of a larger repository" '[[ "$got" == 0 ]] && grep -q "git has .ai-containers/container.env of shop, and in it T looks like a secret" "$TMP/sec.out"' "got '$got': $(cat "$TMP/sec.out")"
printf 'A=1\n' > "$V/mono/apps/shop/.ai-containers/container.local.env"; git -C "$V/mono" add -f .; mkrepo "$V/mono/apps"; sec "$V/mono/apps/shop" > /dev/null
check "secret note: … also a container.local.env, and where another repository lies in between" 'grep -q "WARNING: git has .ai-containers/container.local.env of shop, " "$TMP/sec.out"' "$(cat "$TMP/sec.out")"
mkdir -p "$V/self"; mkrepo "$V/self/.ai-containers" && printf 'T=glpat-%s\n' "$X" > "$V/self/.ai-containers/container.env" && git -C "$V/self/.ai-containers" add -f container.env
got="$(sec "$V/self")"; check "secret note: an .ai-containers that is a repository" '[[ "$got" == 0 ]] && grep -q "container.env of self, and in it T looks" "$TMP/sec.out"' "got '$got': $(cat "$TMP/sec.out")"
ln -s "$V/one/.ai-containers" "$V/linked-dot"; mkdir "$V/li"; mv "$V/linked-dot" "$V/li/.ai-containers"
got="$(sec "$V/li")"; check "secret note: nothing where .ai-containers is a link, of which that cannot be told" '[[ "$got" == 0 && ! -s "$TMP/sec.out" ]]' "got '$got': $(cat "$TMP/sec.out")"
# Only what git has: a file that it does not track, or no repository, is this machine's own.
mkrepo "$V/un" && mkdir -p "$V/un/.ai-containers" && printf 'T=glpat-%s\n' "$X" > "$V/un/.ai-containers/container.env"
got="$(sec "$V/un")"; check "secret note: nothing on a container.env that git does not have" '[[ "$got" == 0 && ! -s "$TMP/sec.out" ]]' "got '$got': $(cat "$TMP/sec.out")"
mkdir -p "$V/plain/.ai-containers"; cp "$V/un/.ai-containers/container.env" "$V/plain/.ai-containers/"
got="$(sec "$V/plain")"; check "secret note: nothing where there is no repository" '[[ "$got" == 0 && ! -s "$TMP/sec.out" ]]' "got '$got': $(cat "$TMP/sec.out")"
rm "$V/one/.ai-containers/container.env"; got="$(sec "$V/one")"; check "secret note: nor where the file is gone" '[[ "$got" == 0 && ! -s "$TMP/sec.out" ]]' "got '$got': $(cat "$TMP/sec.out")"
ln -s "$V/un/.ai-containers/container.env" "$V/one/.ai-containers/container.env"
got="$(sec "$V/one")"; check "secret note: a link is not followed" '[[ "$got" == 0 && ! -s "$TMP/sec.out" ]]' "got '$got': $(cat "$TMP/sec.out")"
# On a disk that keeps letters apart another file of git's can have the name in other ones.
mkdir "$TMP/abc"; if [[ ! -e "$TMP/ABC" ]]; then
  mkrepo "$V/case" && mkdir -p "$V/case/.ai-containers" && printf 'A=1\n' > "$V/case/.ai-containers/Container.env" && printf 'A=1\n' > "$V/case/.ai-containers/CONTAINER.local.env" && git -C "$V/case" add -f .
  printf 'T=glpat-%s\n' "$X" | tee "$V/case/.ai-containers/container.env" > "$V/case/.ai-containers/container.local.env"
  got="$(sec "$V/case")"; check "secret note: nothing on a file that git does not have, beside one in other letters that it does" '[[ "$got" == 0 && ! -s "$TMP/sec.out" ]]' "got '$got': $(cat "$TMP/sec.out")"
fi
# Where no temporary file can be made, or the answer names none, a sync goes on, with no word.
for how in 'return 1' ':'; do
  got="$( ( set -e; mktemp() { if [[ "${1:-}" == -d ]]; then command mktemp -d; else eval "$how"; fi; }; proj_secret_note "$V/mono/apps/shop" ) > "$TMP/sec.out" 2>&1; echo $?)"
  check "secret note: no temporary file ($how): nothing, and a 0" '[[ "$got" == 0 ]] && ! grep -q "container.env of\|No such file" "$TMP/sec.out"' "got '$got': $(cat "$TMP/sec.out")"
done
# container.local.env is never to be in git, whatever stands in it.
mkrepo "$V/loc" && mkdir -p "$V/loc/.ai-containers" && printf 'A=1\n' > "$V/loc/.ai-containers/container.local.env" && git -C "$V/loc" add -f .ai-containers/container.local.env
got="$(sec "$V/loc")"; check "secret note: a container.local.env in git is named, with where it says how to take it out" \
  '[[ "$got" == 0 ]] && grep -q "^  WARNING: git has .ai-containers/container.local.env of loc, " "$TMP/sec.out" && grep -qF "docs/configuration.md, \"Variables for your application\"" "$TMP/sec.out" && grep -q "replace that where it was made" "$TMP/sec.out" && ! grep -q "git .*rm" "$TMP/sec.out"' "got '$got': $(cat "$TMP/sec.out")"
check "secret note: … and the page has that heading and the command" 'grep -qx "### Variables for your application" "$REPO_DIR/docs/configuration.md" && grep -qxF "git rm --cached -- .ai-containers/container.local.env" "$REPO_DIR/docs/configuration.md"' ""

# Ignored by your global excludes, as git takes them: core.excludesFile, also
# relative (from the work tree's top, wherever the sync runs), and the XDG
# default only where core.excludesFile is not set.
mkdir -p "$P/gx" && "${G6[@]}" -C "$P/gx" init -q && printf '/.ai-containers/\n' > "$TMP/gx-file"
printf '[core]\n\texcludesFile = %s\n' "$TMP/gx-file" > "$TMP/gx.cfg"
got="$(GIT_CONFIG_GLOBAL="$TMP/gx.cfg" eai "$P/gx")"
check "a copy your core.excludesFile ignores gets no line" '[[ "$got" == 0 && ! -e "$P/gx/.gitignore" ]]' "got '$got': $(cat "$TMP/eai.out")"
mkdir -p "$P/rx" && "${G6[@]}" -C "$P/rx" init -q && printf '.ai-containers/\n' > "$P/rx/rel-ignore"
printf '[core]\n\texcludesFile = rel-ignore\n' > "$TMP/rx.cfg"
got="$(cd / && GIT_CONFIG_GLOBAL="$TMP/rx.cfg" eai "$P/rx")"
check "a relative core.excludesFile is read from the work tree's top" '[[ "$got" == 0 && ! -e "$P/rx/.gitignore" ]]' "got '$got': $(cat "$TMP/eai.out")"
mkdir -p "$P/xg" "$TMP/xdg/git" && "${G6[@]}" -C "$P/xg" init -q && printf '.ai-containers/\n' > "$TMP/xdg/git/ignore" && : > "$TMP/empty.cfg"
got="$(GIT_CONFIG_GLOBAL="$TMP/empty.cfg" XDG_CONFIG_HOME="$TMP/xdg" eai "$P/xg")"
check "a copy git's default global excludes file ignores gets no line" '[[ "$got" == 0 && ! -e "$P/xg/.gitignore" ]]' "got '$got': $(cat "$TMP/eai.out")"
mkdir -p "$P/xo" && "${G6[@]}" -C "$P/xo" init -q && printf 'other\n' > "$TMP/gx-other"
printf '[core]\n\texcludesFile = %s\n' "$TMP/gx-other" > "$TMP/gxo.cfg"
got="$(GIT_CONFIG_GLOBAL="$TMP/gxo.cfg" XDG_CONFIG_HOME="$TMP/xdg" eai "$P/xo")"
check "with core.excludesFile set, the XDG default is not git's, and the line is added" '[[ "$got" == 0 ]] && grep -qx "/.ai-containers/" "$P/xo/.gitignore"' "got '$got': $(cat "$TMP/eai.out")"
# ensure_inner_gitignore: an inner .gitignore too large to read is left alone.
mkdir -p "$TMP/inner3" && head -c 4200000 /dev/zero | tr '\0' a > "$TMP/inner3/.gitignore"
got="$(ensure_inner_gitignore "$TMP/inner3"; echo "rc=$?")"
check "an inner .gitignore too large to read: 0, named, left alone" '[[ "$got" == *"too large to read"*rc=0 && "$(wc -c < "$TMP/inner3/.gitignore")" -eq 4200000 ]]' "got '${got:0:200}'"

# ... and one with no final newline keeps its last line apart.
mkdir -p "$TMP/inner4" && printf 'mine' > "$TMP/inner4/.gitignore"
ensure_inner_gitignore "$TMP/inner4" >/dev/null
check "an inner .gitignore with no final newline keeps its last line apart" \
  '[[ "$(sed -n 1p "$TMP/inner4/.gitignore")" == mine && "$(sed -n 2p "$TMP/inner4/.gitignore")" == .agent-blocked/ ]]' "$(head -2 "$TMP/inner4/.gitignore" | tr '\n' '|')"
# _proj_index_tracks reads no config that is a FIFO: git would wait on it.
mkrepo "$TMP/ifc"; mkdir -p "$TMP/ifcc" && mkfifo "$TMP/ifcc/config"
got="$( _ver_secs=1; _proj_index_tracks "$TMP/ifc/.git" "$TMP/ifcc"; printf '%s|%s' "$?" "$_proj_why" )"
check "_proj_index_tracks reads no config that is a FIFO" '[[ "$got" != 2* ]]' "got '$got'"

# PRJ-20: a backup named <file>.<UTC second> was renamed over one of that name,
# so two re-inits or migrations in one second kept only the second's. The name
# is now the first free one of BASE, BASE.<second>, BASE.<second>.2 … .99. The
# second is pinned with a `date` that answers it, as two runs in one second see.
DS="$TMP/date-shim"; mkdir -p "$DS"; real_date="$(command -v date)"
printf '#!/bin/sh\nfor a; do [ "$a" = "+%%Y%%m%%dT%%H%%M%%SZ" ] && { echo 20991231T235959Z; exit 0; }; done\nexec "%s" "$@"\n' \
  "$real_date" > "$DS/date"; chmod +x "$DS/date"
ts=20991231T235959Z; B="$TMP/bk/f.pre-init"; mkdir -p "$TMP/bk"
bn() { got="unset"; PATH="$DS:$PATH" proj_backup_name got "$B"; rc=$?; }
bn
check "proj_backup_name: BASE when nothing is there" '[[ $rc -eq 0 && "$got" == "$B" ]]' "rc=$rc got=$got"
: > "$B"; bn
check "proj_backup_name: BASE.<second> when BASE is taken" '[[ $rc -eq 0 && "$got" == "$B.$ts" ]]' "rc=$rc got=$got"
: > "$B.$ts"; bn
check "proj_backup_name: BASE.<second>.2 when that is taken too" '[[ $rc -eq 0 && "$got" == "$B.$ts.2" ]]' "rc=$rc got=$got"
ln -s "$TMP/bk/nowhere" "$B.$ts.2"; bn
check "proj_backup_name: a dangling link at a name takes it" '[[ $rc -eq 0 && "$got" == "$B.$ts.3" ]]' "rc=$rc got=$got"
mkdir "$B.$ts.3"; bn
check "proj_backup_name: a directory at a name takes it" '[[ $rc -eq 0 && "$got" == "$B.$ts.4" ]]' "rc=$rc got=$got"
for (( n = 4; n <= 98; n++ )); do : > "$B.$ts.$n"; done; bn
check "proj_backup_name: BASE.<second>.99 is the last name" '[[ $rc -eq 0 && "$got" == "$B.$ts.99" ]]' "rc=$rc got=$got"
: > "$B.$ts.99"; bn
check "proj_backup_name: status 1 when BASE.<second>.99 is taken, the variable unchanged" \
  '[[ $rc -eq 1 && "$got" == unset ]]' "rc=$rc got=$got"

# ── _proj_loader, proj_env_get ───────────────────────────────────────────────
# A setup's settings as its launcher reads them: by this engine's own loader,
# sandbox.local.env before sandbox.env, whatever this shell exports.
E="$TMP/eg/.ai-containers"; mkdir -p "$E"
eg() (
  export SANDBOX_MODE=discovery SANDBOX_WORKDIR=/exported
  # shellcheck disable=SC2034  # read by proj_env_get
  script_dir="$REPO_DIR" got="unset"
  proj_env_get "$E" "$1" got ${2:+"$2"}; rc=$?; printf '%s|%s' "$rc" "$got"
)
printf 'SANDBOX_MODE=open\nEXTRA_MOUNTS=/etc\nCONTAINER_CPUS=3\nSANDBOX_WORKDIR=/\n' > "$E/sandbox.env"
printf 'SANDBOX_MODE=restricted\n' > "$E/sandbox.local.env"
check "proj_env_get takes sandbox.local.env over sandbox.env, and nothing of what the shell exports" '[[ "$(eg SANDBOX_MODE)" == "0|restricted" ]]' "$(eg SANDBOX_MODE)"
check "proj_env_get takes from sandbox.env what sandbox.local.env does not set" '[[ "$(eg CONTAINER_CPUS)" == "0|3" ]]' "$(eg CONTAINER_CPUS)"
check "proj_env_get does not take a machine's setting from sandbox.env: status 1, no value" '[[ "$(eg EXTRA_MOUNTS)" == "1|" ]]' "$(eg EXTRA_MOUNTS)"
check "proj_env_get does not take another working folder from sandbox.env" '[[ "$(eg SANDBOX_WORKDIR)" == "1|" ]]' "$(eg SANDBOX_WORKDIR)"
check "proj_env_get of a key that neither file sets is 1" '[[ "$(eg CONTAINER_NAME)" == "1|" ]]' "$(eg CONTAINER_NAME)"
printf 'SANDBOX_WORKDIR=/a b/$(id)\nCONTAINER_NAME=\n' > "$E/sandbox.local.env"
check "proj_env_get gives a value as it is written, blanks and all" '[[ "$(eg SANDBOX_WORKDIR)" == "0|/a b/\$(id)" ]]' "$(eg SANDBOX_WORKDIR)"
check "proj_env_get of a key that is set to nothing is 0, and empty" '[[ "$(eg CONTAINER_NAME)" == "0|" ]]' "$(eg CONTAINER_NAME)"
mkdir -p "$TMP/noloader"; : > "$TMP/noloader/sandbox-common.sh"
check "proj_env_get with an engine whose loader does not load is 2" '[[ "$(eg CONTAINER_CPUS "$TMP/noloader")" == "2|" ]]' "$(eg CONTAINER_CPUS "$TMP/noloader")"
# proj_workdir_of: the project of a setup in a folder of its own. A pipe in the place of the
# file, which an agent can put where .ai-containers is itself writable, is not waited for.
wd() {
  # shellcheck disable=SC2034  # read by proj_workdir_of
  local script_dir="$REPO_DIR" got=unset
  proj_workdir_of "$E" got; printf '%s|%s' "$?" "$got"
}
mkdir -p "$TMP/shop"; printf 'SANDBOX_WORKDIR=%s\n' "$TMP/shop" > "$E/sandbox.local.env"
check "proj_workdir_of gives the folder that sandbox.local.env names" '[[ "$(wd)" == "0|$TMP/shop" ]]' "$(wd)"
for v in .. "$TMP/eg" "$TMP/eg/../eg" @app sub/dir '~other/x'; do
  printf 'SANDBOX_WORKDIR=%s\n' "$v" > "$E/sandbox.local.env"
  check "  … not for $(basename "$v"): the project itself, a repo volume, or no absolute path" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
done
# shellcheck disable=SC2088  # as text, which is how the file has it
for v in '~' '~/dev/x'; do
  printf 'SANDBOX_WORKDIR=%s\n' "$v" > "$E/sandbox.local.env"
  check "  … $v as it is written there" '[[ "$(wd)" == "0|$v" ]]' "$(wd)"
done
printf 'REPOS="\nSANDBOX_WORKDIR=%s\n"\n' "$TMP/shop" > "$E/sandbox.local.env"
check "  … and nothing where such a line is part of another setting, as a launch reads it" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
rm -f "$E/sandbox.local.env"; mkfifo "$E/sandbox.local.env"
got="$(timeout 10 bash -c 'source "$1/version.sh"; source "$1/project-files.sh"; script_dir="$1"; proj_workdir_of "$2" got; echo $?' _ "$REPO_DIR" "$E")"
check "  … nor waits for a pipe in the place of the file" '[[ "$got" == 1 ]]' "got '$got'"
# Each setup is looked at like this, so the loader, which costs a shell, is asked only where a
# line sets it. The comment of the wizard's has the name too.
printf '#   SANDBOX_WORKDIR=~/dev/x\n # export SANDBOX_WORKDIR=/y\nSANDBOX_MODE=open\n' > "$TMP/plain"; rm -f "$E/sandbox.local.env"; cp "$TMP/plain" "$E/sandbox.local.env"
( _proj_loader() { echo asked >> "$TMP/asked"; return 1; }; wd ) > /dev/null
check "  … and a file whose comments alone name it costs no shell" '[[ ! -e "$TMP/asked" ]]'
printf '\t export  SANDBOX_WORKDIR=%s\n' "$TMP/shop" >> "$E/sandbox.local.env"
check "  … where a line behind them sets it, that is seen" '[[ "$(wd)" == "0|$TMP/shop" ]]' "$(wd)"
rm -f "$E/sandbox.env" "$E/sandbox.local.env"
# A file that git has is the word of whoever wrote the branch. A disk that ignores case has
# one file for all spellings, so the index is asked in all of them; and in Turkish, where the
# small letter of I is no i, as well.
if command -v git >/dev/null; then
  tr_loc="$(locale -a 2>/dev/null | command grep -iE '^tr_TR\.utf-?8$' | head -1)"
  printf 'SANDBOX_WORKDIR=%s\n' "$TMP/shop" > "$E/sandbox.local.env"; git init -q "$TMP/eg"
  check "proj_workdir_of takes the file in a repository that does not have it" '[[ "$(wd)" == "0|$TMP/shop" ]]' "$(wd)"
  blob="$(git -C "$TMP/eg" hash-object -w --stdin < /dev/null)"
  for f in .ai-containers/sandbox.local.env .AI-CONTAINERS/SANDBOX.LOCAL.ENV; do
    git -C "$TMP/eg" update-index --add --cacheinfo "100644,$blob,$f"
    check "  … not where git has it as $f" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
    if [[ -n "$tr_loc" ]]; then
      got="$(LC_ALL="$tr_loc" bash -c 'source "$1/version.sh"; source "$1/project-files.sh"; script_dir="$1"; proj_workdir_of "$2" got; echo $?' _ "$REPO_DIR" "$E")"
      check "  … in Turkish neither" '[[ "$got" == 1 ]]' "got '$got'"
    else printf 'SKIP: … in Turkish neither (no tr_TR.UTF-8 here)\n'; fi
    git -C "$TMP/eg" update-index --force-remove "$f"
  done
  # An index that git can read only in part, one that is no file, and a repository further up,
  # whose subfolder this is; that name is no pattern, and .ai-containers can be one itself.
  git -C "$TMP/eg" update-index --add --cacheinfo "100644,$blob,.ai-containers/x"
  ( _proj_index_tracks() { _proj_tracked=""; return 0; }; [[ "$(wd)" == "1|unset" ]] ); rc=$?
  check "  … nor where git says that it has something there, but not what" '[[ "$rc" == 0 ]]'
  mv "$TMP/eg/.git/index" "$TMP/eg.index"; mkdir "$TMP/eg/.git/index"
  check "  … nor where the index cannot be read" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
  rm -rf "${TMP:?}/eg/.git"; E0="$E"; E="$TMP/mono/a[b]/.ai-containers"; mkdir -p "$E"; git init -q "$TMP/mono"
  printf 'SANDBOX_WORKDIR=%s\n' "$TMP/shop" > "$E/sandbox.local.env"
  git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,ab/.ai-containers/sandbox.local.env"
  check "  … it is taken in a subfolder of a repository that has another one's" '[[ "$(wd)" == "0|$TMP/shop" ]]' "$(wd)"
  git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,a[b]/.ai-containers/sandbox.local.env"
  check "  … and not where that repository has this one" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
  mkdir "$TMP/mono/a[b]/.git"
  check "  … also where a .git that is none lies between, as an agent can make one" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
  rmdir "$TMP/mono/a[b]/.git"
  # A disk that ignores case, as a Mac's, takes other letters for these as well: second names
  # of the file stand for that where this one does not. also <name> <options and file>…
  also() { [[ -e "$1" ]] || ln "${@:2}" "$1"; }
  git -C "$TMP/mono" update-index --force-remove "a[b]/.ai-containers/sandbox.local.env"
  git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,a[b]/.ai-containers/"$'\xc5\xbf'"andbox.local.env"
  if [[ "$E/"$'\xc5\xbf'"andbox.local.env" -ef "$E/sandbox.local.env" ]]; then
    check "  … a name with a long s is this one's on this disk" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
  else check "  … a name with a long s is another file on this disk" '[[ "$(wd)" == "0|$TMP/shop" ]]' "$(wd)"; fi
  also "$E/SANDBOX.LOCAL.ENV" "$E/sandbox.local.env"; also "$E/"$'\xc5\xbf'"andbox.local.env" "$E/sandbox.local.env"
  check "  … and this one where the disk ignores case" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
  rm -f "$E/SANDBOX.LOCAL.ENV" "$E/"$'\xc5\xbf'"andbox.local.env"; printf 'SANDBOX_WORKDIR=%s\n' "$TMP/shop" > "$E/sandbox.local.env"
  git -C "$TMP/mono" update-index --force-remove "a[b]/.ai-containers/"$'\xc5\xbf'"andbox.local.env"
  # So it does with a folder on the way, for letters that git takes for two (an accent in
  # either case): one folder on the disk, and two in the index. A link stands for that here.
  EC="$E"; E="$TMP/mono/caf"$'\xc3\xa9'"/.ai-containers"; mkdir -p "$E"; also "$TMP/mono/caf"$'\xc3\x89' -s "caf"$'\xc3\xa9'
  printf 'SANDBOX_WORKDIR=%s\n' "$TMP/shop" > "$E/sandbox.local.env"; also "$E/SANDBOX.LOCAL.ENV" "$E/sandbox.local.env"
  check "  … a folder with an accent is taken where git has nothing of it" '[[ "$(wd)" == "0|$TMP/shop" ]]' "$(wd)"
  git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,caf"$'\xc3\x89'"/.ai-containers/sandbox.local.env"
  check "  … and not where git has it with that accent in the other case, on a disk that ignores case" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
  # who <dot> [<name>]: what _proj_brought says of it, and why
  # shellcheck disable=SC2034,SC2154  # read and set by _proj_brought
  who() { local script_dir="$REPO_DIR"; _proj_brought "$@"; printf '%s|%s' "$?" "$_proj_brought_why"; }
  check "  … nor for another file of it than the one that git has" '[[ "$(who "$E" runme.sh)" == "1|" && "$(who "$E")" == "0|git has that file" ]]' "$(who "$E" runme.sh) $(who "$E")"
  # `same`: git's own word for this very name, also where it prints that in quotes, as it does for a
  # name with a quote in it, and where the file is gone from the disk, so that nothing there is the
  # same file as it.
  EQ="$TMP/mono/x\"y/.ai-containers"; mkdir -p "$EQ"; git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,x\"y/.ai-containers/container.env"
  git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,caf"$'\xc3\xa9'"/.ai-containers/container.env"
  git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,a[b]/.ai-containers/container.env"
  for d in "$E" "$EC" "$EQ"; do
    for there in "" 1; do
      rm -f "$d/container.env"; [[ -z "$there" ]] || : > "$d/container.env"
      check "  … \`same\`: git has container.env of ${d#"$TMP/mono/"}, which is $([[ -n "$there" ]] && echo there || echo gone)" '[[ "$(who "$d" container.env same)" == "0|git has that file" ]]' "$(who "$d" container.env same)"
    done
    rm -f "$d/container.env"
  done
  git -C "$TMP/mono" update-index --force-remove "x\"y/.ai-containers/container.env"; rm -r "${TMP:?}/mono/x\"y"
  git -C "$TMP/mono" update-index --force-remove "caf"$'\xc3\xa9'"/.ai-containers/container.env"; git -C "$TMP/mono" update-index --force-remove "a[b]/.ai-containers/container.env"
  check "  … \`same\`: and not once git has it no more" '[[ "$(who "$E" container.env same)" == "1|" && "$(who "$EC" container.env same)" == "1|" ]]' "$(who "$E" container.env same) $(who "$EC" container.env same)"
  mv "$E" "$TMP/moved-dot"
  check "  … nor once the setup was moved away by hand" '[[ "$(who "$E")" == "0|git has that file" ]]' "$(who "$E")"
  git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,caf"$'\xc3\x89'"/.ai-containers/tools.d/x.conf"
  check "  … nor for a file in a folder of it, by then" '[[ "$(who "$E" tools.d/x.conf)" == "0|git has that file" && "$(who "$E" tools.d/y.conf)" == "1|" ]]' "$(who "$E" tools.d/x.conf) $(who "$E" tools.d/y.conf)"
  git -C "$TMP/mono" update-index --force-remove "caf"$'\xc3\x89'"/.ai-containers/tools.d/x.conf"
  mv "$TMP/moved-dot" "$E"; ln -s "$TMP/shop" "$E/tools.d"; : > "$TMP/shop/x.conf"; git -C "$TMP/mono" update-index --add --cacheinfo "120000,$blob,caf"$'\xc3\xa9'"/.ai-containers/tools.d"
  check "  … nor for one behind a link that git has in the place of that folder" '[[ "$(who "$E" tools.d/x.conf)" == "0|git has that file" ]]' "$(who "$E" tools.d/x.conf)"
  git -C "$TMP/mono" update-index --force-remove "caf"$'\xc3\xa9'"/.ai-containers/tools.d"; rm "$E/tools.d" "$TMP/shop/x.conf"
  git -C "$TMP/mono" update-index --force-remove "caf"$'\xc3\x89'"/.ai-containers/sandbox.local.env"
  git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,x\"y/.ai-containers/sandbox.local.env"
  check "  … nor where git has one behind odd letters, which it prints in quotes" '[[ "$(who "$E")" == "0|whether git has that file cannot be told, at "*"odd letters" ]]' "$(who "$E")"
  git -C "$TMP/mono" update-index --force-remove "x\"y/.ai-containers/sandbox.local.env"
  mv "$TMP/mono/.git" "$TMP/mono.git"; ln -s "$TMP/mono.git" "$TMP/mono/.git"
  check "  … and where it cannot be told, that is said, with the place" '[[ "$(who "$E")" == "0|whether git has that file cannot be told, at $(cd -P "$TMP/mono" && pwd -P): its .git is a link, which is not followed" ]]' "$(who "$E")"
  rm "$TMP/mono/.git"; mv "$TMP/mono.git" "$TMP/mono/.git"; E="$EC"
  if [[ ! "$E/SANDBOX.LOCAL.ENV" -ef "$E/sandbox.local.env" ]]; then
    git -C "$TMP/mono" update-index --add --cacheinfo "100644,$blob,x\"y/.ai-containers/sandbox.local.env"
    check "  … another one's with odd letters is no question on a disk that tells case apart" '[[ "$(who "$E")" == "1|" ]]' "$(who "$E")"
  fi
  rm -rf "${TMP:?}/mono/.git"; git init -q "$E"; git -C "$E" update-index --add --cacheinfo "100644,$blob,sandbox.local.env"
  check "  … nor where .ai-containers is a repository of its own that has it" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
  rm -rf "${E:?}/.git"; mv "$E" "$TMP/real-dot"; ln -s "$TMP/real-dot" "$E"
  check "  … nor through a link" '[[ "$(wd)" == "1|unset" ]]' "$(wd)"
  E="$E0"; rm -f "$E/sandbox.local.env"
fi
check "proj_env_get of a setup with neither file is 1" '[[ "$(eg CONTAINER_CPUS)" == "1|" ]]' "$(eg CONTAINER_CPUS)"

# ── proj_file_yours ──────────────────────────────────────────────────────────
# Whether a sandbox.local.env that somebody else can have brought is taken for this person's
# own word. Only a yes does it, given at a terminal to a file that was shown as it is.
# shellcheck source=portability.sh
source "$TESTS_HERE/portability.sh"
# yours <answer> <file>: what it says at a terminal, and in the last line its status. The answer
# is typed once it has asked, and not at all where it does not. The status goes by a file: of a
# terminal whose program ends at once the last words can be lost, on a busy machine.
yours() {
  : > "$TMP/tty"; rm -f "$TMP/tty.rc"
  {
    for (( i = 0; i < 1500; i++ )); do
      [[ ! -e "$TMP/tty.rc" ]] || exit 0
      ! grep -q 'y/N' "$TMP/tty" || break
      sleep 0.02
    done
    printf '%b' "$1"
    for (( i = 0; i < 1500; i++ )); do [[ ! -e "$TMP/tty.rc" ]] || break; sleep 0.02; done
  } | p_pty bash -c 'source "$1/version.sh"; source "$1/project-files.sh"; proj_file_yours "$2"; echo "$?" > "$3"' _ "$REPO_DIR" "$2" "$TMP/tty.rc" > "$TMP/tty" 2>&1
  tr -d '\r' < "$TMP/tty"; printf '\n=%s' "$(cat "$TMP/tty.rc" 2>/dev/null)"
}
mkdir -p "$TMP/y"; Y="$TMP/y/sandbox.local.env"
# shellcheck disable=SC2034  # read in check's conditions, which shellcheck does not parse
ASK="Is that file yours? [y/N]: "
printf '# mine\n\nEXTRA_MOUNTS=/secret/place\n\t export  REPOS=x\nREPOS=again\n' > "$Y"
got="$(yours 'y\n' "$Y")"
check "proj_file_yours takes a yes, after it has said what the file sets, each once and no value" \
  '[[ "$got" == *$'"'\\n'"'=0 && "$got" == *"It sets: EXTRA_MOUNTS REPOS "$'"'\\n'"'"$ASK"* && "$got" != *secret* ]]' "$got"
for a in 'yes:0' 'YES:0' 'n:1' ':1' 'yours:1'; do
  got="$(yours "${a%:*}\n" "$Y")"
  check "  … and [${a%:*}] for $([[ "$a" == *:0 ]] && printf 'one too' || printf 'none')" '[[ "$got" == *"$ASK"*$'"'\\n'"'"=${a#*:}" ]]' "$got"
done
got="$(yours '\004' "$Y")"; check "  … the end of the input is no answer: 3" '[[ "$got" == *"$ASK"*$'"'\\n'"'=3 ]]' "$got"
printf 'rm -rf x\n  "\nA=1\n' > "$Y"; got="$(yours 'n\n' "$Y")"
check "  … lines that set nothing are counted, and the file is named" '[[ "$got" == *"It sets: A "$'"'\\n'"'"and has 2 line(s) more, which look at in the file: $Y"$'"'\\n'"'* ]]' "$got"
printf '# A=1\n' > "$Y"; got="$(yours 'n\n' "$Y")"
check "  … and one of comments sets nothing" '[[ "$got" == *"It sets: nothing"$'"'\\n'"'"$ASK"* ]]' "$got"
printf 'A=1\nB=2 \033[1A\033[2K\n' > "$Y"; got="$(yours 'y\n' "$Y")"
check "  … one with a control character, behind which a line can hide, is not asked about" '[[ "$got" == *$'"'\\n'"'=1 && "$got" != *"$ASK"* ]]' "$got"
printf 'A=1\n' > "$TMP/y/else"; rm "$Y"; ln -s "$TMP/y/else" "$Y"; got="$(yours 'y\n' "$Y")"
check "  … nor a link" '[[ "$got" == *$'"'\\n'"'=1 && "$got" != *"$ASK"* ]]' "$got"
got="$(printf 'y\n' | { proj_file_yours "$TMP/y/else"; echo "=$?"; } 2>&1)"
check "  … nor is anybody asked who is not at a terminal, whatever comes in" '[[ "$got" == "=1" ]]' "$got"

# ── What git keeps: the forms ────────────────────────────────────────────────
# git itself is asked what each form offers it, of a setup with one file of each kind.
# shellcheck source=../shared-files.sh
source "$REPO_DIR/shared-files.sh"
GR="$TMP/forms/pro ject"; GD="$GR/.ai-containers"; mkdir -p "$GD/.agent-blocked" "$GD"/{allowlist-domains.d,allowlist-cidrs.d,tools.d}; git init -q "$GR"
for f in sandbox.env sandbox.conf sandbox.sh runme.sh evil.sh tools.d/acli.conf allowlist-domains.d/base.txt {allowlist-domains.d,allowlist-cidrs.d}/custom.txt \
  sandbox.local.env container.env allowlist-domains.txt runme.sh.pre-init sandbox.env.pre-init.1 .sandbox.local.env.Xy .agent-blocked/x; do printf 'x\n' > "$GD/$f"; done
offers() { git -C "$GR" ls-files -o --exclude-standard -- .ai-containers | sed 's/^\.ai-containers\///' | LC_ALL=C sort | tr '\n' ' '; }
form() { local v=unset rc=0; proj_git_form "$GD" v || rc=$?; printf '%s|%s' "$rc" "$v"; }
write() { local rc=0; proj_git_write "$GD" "$@" || rc=$?; printf '%s' "$rc"; }
O=".gitignore" L="allowlist-cidrs.d/custom.txt allowlist-domains.d/custom.txt"
# shellcheck disable=SC2034  # read in check's conditions
declare -A WANT=(
  [settings]="$O sandbox.conf sandbox.env " [settings+allowlists]="$O $L sandbox.conf sandbox.env "
  [everything]="$O allowlist-domains.d/base.txt evil.sh runme.sh sandbox.conf sandbox.env sandbox.sh tools.d/acli.conf "
  [everything+allowlists]="$O allowlist-cidrs.d/custom.txt allowlist-domains.d/base.txt allowlist-domains.d/custom.txt evil.sh runme.sh sandbox.conf sandbox.env sandbox.sh tools.d/acli.conf "
)
check "proj_git_form of a setup with no ignore file is none" '[[ "$(form)" == "0|" ]]' "$(form)"
for f in settings settings+allowlists everything everything+allowlists; do
  rm -f "$GD/.gitignore"; got="$(write "$f")"
  check "proj_git_write $f: git is offered that, and nothing private" '[[ "$got" == 0 && "$(offers)" == "${WANT[$f]}" ]]' "rc=$got $(offers)"
  check "  … proj_git_form knows it again" '[[ "$(form)" == "0|$f" ]]' "$(form)"
  check "  … it is so then, and is no other" '[[ "$(write "$f" is) $(write nothing is) $(write "$([[ "$f" == settings ]] && echo everything || echo settings)" is)" == "0 1 1" ]]' "$(write "$f" is) $(write nothing is)"
done
# Lines of one's own stay, in their order, and let nothing private through: not one that a
# branch has put there either.
printf '# git keeps: settings\r\n# mine\n!sandbox.local.env\n*.log\n!container.env\0\n' > "$GD/.gitignore"; chmod 640 "$GD/.gitignore"
check "proj_git_form reads a form that ends in a CR" '[[ "$(form)" == "0|settings" ]]' "$(form)"
got="$(write everything)"
check "proj_git_write keeps lines of one's own, in front of the private names" \
  '[[ "$got" == 0 && "$(offers)" == "${WANT[everything]}" && "$(grep -xE "# mine|!sandbox.local.env|\*\.log|!container.env" "$GD/.gitignore" | tr "\n" " ")" == "# mine !sandbox.local.env *.log !container.env " ]]' "rc=$got $(offers) $(cat -v "$GD/.gitignore")"
check "  … and the mode, and has the form in its first line" '[[ "$(_perms_of "$GD/.gitignore")" == rw-r----- && "$(form)" == "0|everything" ]]' "$(_perms_of "$GD/.gitignore") $(form)"
got="$(write nothing)"
check "  … back to none, only the lines that it wrote go" \
  '[[ "$got" == 0 && "$(form)" == "0|" && "$(head -4 "$GD/.gitignore" | tr "\n" " ")" == "# mine !sandbox.local.env *.log !container.env " && " $(offers)" != *" sandbox.local.env "* && "$(offers)" != *custom.txt* ]]' "rc=$got $(offers) $(cat -v "$GD/.gitignore")"
printf 'theirs\n' > "$TMP/theirs"; rm "$GD/.gitignore"; ln -s "$TMP/theirs" "$GD/.gitignore"; got="$(write settings)"
check "  … a link in its place is replaced, and what it leads to is not read or written" '[[ "$got" == 0 && ! -L "$GD/.gitignore" && "$(cat "$TMP/theirs")" == theirs ]] && ! grep -q theirs "$GD/.gitignore"' "rc=$got"
head -c 4200000 /dev/zero | tr '\0' '\n' > "$GD/.gitignore"; got="$(write everything)"
check "  … one that is too large to read is left as it is: 1" '[[ "$got" == 1 && "$(wc -c < "$GD/.gitignore" | tr -d " ")" == 4200000 ]]' "rc=$got"
rm "$GD/.gitignore"; mkdir "$GD/.gitignore"; got="$(write settings)"
check "  … and a folder there cannot be written: 1" '[[ "$got" == 1 && -z "$(ls -A "$GD/.gitignore")" && "$(form)" == "0|" ]]' "rc=$got $(form)"
rmdir "$GD/.gitignore"
for how in 1 0; do
  got="$( ( mktemp() { return "$how"; }; write settings ) 2>&1 )"
  check "  … with no temporary folder nothing is written: 1 (mktemp ends with $how, and says nothing)" '[[ "$got" == 1 && ! -e "$GD/.gitignore" ]]' "rc=$got"
done
for f in 'no file:' 'one with nothing of the user:# git keeps: settings\n'; do
  rm -f "$GD/.gitignore"; [[ -z "${f#*:}" ]] || printf '%b' "${f#*:}" > "$GD/.gitignore"
  got="$( ( set -euo pipefail; proj_git_write "$GD" settings; echo on ) 2>&1 )"; check "  … a caller under set -e goes on behind it (${f%%:*})" '[[ "$got" == on && "$(form)" == "0|settings" ]]' "$got"
done
check "proj_git_form with no temporary file is 3, and not no form" '[[ "$( ( mktemp() { return 1; }; form ) ) $( ( mktemp() { :; }; form ) )" == "3| 3|" ]]' "$( ( mktemp() { return 1; }; form ) )"
printf '# git keeps: some of it\n' > "$GD/.gitignore"; check "  … words that are no form are 2" '[[ "$(form)" == "2|" ]]' "$(form)"
printf '*.log\n# git keeps: settings\n' > "$GD/.gitignore"; check "  … and a file whose first line names none has none" '[[ "$(form)" == "0|" ]]' "$(form)"

# proj_git_files, sync_engine_files: by the engine's names, not by what lies in the project
keeps() { local script_dir="$REPO_DIR"; local -a a=(); proj_git_files "$GD" "$1" a; printf '%s\n' "${a[@]}" | LC_ALL=C sort | tr '\n' ' '; }
rm "$GD/tools.d/acli.conf"; ln -s "$TMP/theirs" "$GD/tools.d/acli.conf"; rm "$GD/.gitignore"
check "proj_git_files settings: the two that are there" '[[ "$(keeps settings)" == "sandbox.conf sandbox.env " ]]' "$(keeps settings)"
check "  … with one's own allowlists" '[[ "$(keeps settings+allowlists)" == "$L sandbox.conf sandbox.env " ]]' "$(keeps settings+allowlists)"
check "  … everything: what this engine has a name for, and no link" '[[ "$(keeps everything)" == "allowlist-domains.d/base.txt runme.sh sandbox.conf sandbox.env sandbox.sh " ]]' "$(keeps everything)"
mkdir -p "$TMP/eng/allowlist-domains.d/sub" "$TMP/eng/tools.d"; : > "$TMP/eng/allowlist-domains.d/custom.txt"; : > "$TMP/eng/allowlist-domains.d/base.txt"; : > "$TMP/eng/tools.d/a.conf"
a=(); sync_engine_files "$TMP/eng" a
check "sync_engine_files names the files in an engine's folders, but no folder, and not custom.txt" \
  '[[ "$(printf "%s\n" "${a[@]}" | grep / | tr "\n" " ")" == "allowlist-domains.d/base.txt tools.d/a.conf " && " ${a[*]} " == *" sandbox.sh "*" engine-version .gitignore sandbox.conf "* ]]' "${a[*]}"
# proj_git_add_command: what it prints is run, and git has those files and no other
script_dir="$REPO_DIR" got="$(proj_git_add_command "$GR" settings)"
check "proj_git_add_command says first what to look at" '[[ "$got" == "  (git runs programs that the settings of the repository name"*"$(printf %q "$GR/.git/config")"* ]]' "$got"
script_dir="$REPO_DIR" got="$(proj_git_add_command "$GR" settings after)"; ( cd / && eval "$got" ) 2>&1
check "  … not behind another command, and the command gives git those files" '[[ "$got" != *"runs programs"* && "$(git -C "$GR" ls-files | tr "\n" " ")" == ".ai-containers/sandbox.conf .ai-containers/sandbox.env " ]]' "$got"
git -C "$GR" rm -rq --cached .

# ── The two ignore files, where there is a form ──────────────────────────────
ignored() { ensure_ai_containers_ignored "$GR"; printf '=%s' "$?"; }
for f in settings 'a form of a later version'; do
  rm -f "$GR/.gitignore"; printf '# git keeps: %s\n' "$f" > "$GD/.gitignore"; got="$(ignored)"
  check "ensure_ai_containers_ignored leaves a project whose setup says that git keeps: $f" '[[ "$got" == "=0" && ! -e "$GR/.gitignore" ]]' "$got"
done
got="$( ( mktemp() { [[ $# != 0 ]] && command mktemp "$@"; }; ignored ) )"
check "  … and one of which that cannot be read, saying so, with 0" '[[ "$got" == *"no temporary directory could be made"*"=0" && ! -e "$GR/.gitignore" ]]' "$got"
inner() { ensure_inner_gitignore "$GD"; printf '=%s' "$?"; }
rm "$GD/.gitignore"; write settings > /dev/null; f="$(ls -i "$GD/.gitignore")"; got="$(inner)"
check "ensure_inner_gitignore leaves an ignore file with a form that is as it was written" '[[ "$got" == "=0" && "$(ls -i "$GD/.gitignore")" == "$f" ]]' "$got"
printf '!sandbox.local.env\n!mine\n' >> "$GD/.gitignore"; got="$(inner)"
check "  … puts the private names behind a line that lets one through, and says so" '[[ "$got" == *Backfilled*"=0" && "$(offers)" == "${WANT[settings]}" ]] && grep -qx "!mine" "$GD/.gitignore"' "$got $(offers)"
check "  … and no pattern that would hide what the form has" '! grep -qx "allowlist-domains.d/custom.txt" "$GD/.gitignore"' "$(cat "$GD/.gitignore")"
f="$(ls -i "$GD/.gitignore")"; got="$(inner)"; check "  … once" '[[ "$got" == "=0" && "$(ls -i "$GD/.gitignore")" == "$f" ]]' "$got"
rm "$GD/.gitignore"; write settings > /dev/null; printf 'x\0y\n' >> "$GD/.gitignore"; got="$(inner)"
check "  … a NUL, where git ends a line and grep does not, goes" '[[ "$got" == *Backfilled* && "$(tr -d "\000" < "$GD/.gitignore" | wc -c)" == "$(wc -c < "$GD/.gitignore")" ]]' "$got"
printf '# git keeps: a later \033form\n*\n!sandbox.local.env\n' > "$GD/.gitignore"; got="$(inner)"
check "  … of a form that it does not know it says so, and keeps the private files out" \
  '[[ "$got" == *"begins with \"# git keeps: a later form\", which this version does not know"* && "$(offers)" == "" && "$(sed -n 2,3p "$GD/.gitignore" | tr "\n" " ")" == "* !sandbox.local.env " ]]' "$got $(offers)"
for how in 1 0; do
  got="$( ( mktemp() { [[ $# == 0 ]] || return "$how"; command mktemp; }; inner ) )"
  check "  … with no temporary folder it says so, with 0 (mktemp ends with $how, and says nothing)" '[[ "$got" == *"NOTE: could not backfill"*"no temporary directory could be made"*"=0" ]]' "$got"
done

# proj_root_line_drop: takes the three lines out again, and nothing else
drop() { proj_root_line_drop "$GR"; printf '=%s' "$?"; }
# shellcheck disable=SC2154  # set by project-files.sh
three="$(printf '%s\n' "${_proj_root_lines[@]}")"
printf 'a\n%s\nb\n' "$three" > "$GR/.gitignore"; chmod 640 "$GR/.gitignore"; got="$(drop)"
check "proj_root_line_drop takes the three lines out, and leaves the rest and the mode" \
  '[[ "$got" == "  Took /.ai-containers/ out of pro ject/.gitignore"$'"'\\n'"'=0 && "$(cat "$GR/.gitignore")" == a$'"'\\n'"'b && "$(_perms_of "$GR/.gitignore")" == rw-r----- ]]' "$got"
{ sed 2,3d <<<"$three"; printf 'b\n'; sed -n 2p <<<"$three"; printf 'c\nd\n'; sed -n 3p <<<"$three"; } > "$GR/.gitignore"; cp "$GR/.gitignore" "$TMP/part"; got="$(drop)"
check "  … one of them alone is the user's own: it stays, and the one that hides the folder is named" '[[ "$got" == "  NOTE: a line of your own in $GR/.gitignore hides .ai-containers"*"=0" ]] && cmp -s "$TMP/part" "$GR/.gitignore"' "$got"
printf 'a\n' > "$GR/.gitignore"; got="$(drop)"; check "  … where there is none it says nothing" '[[ "$got" == "=0" ]]' "$got"
printf '%s\n' "$three" > "$TMP/theirs"; rm "$GR/.gitignore"; ln -s "$TMP/theirs" "$GR/.gitignore"; got="$(drop)"
check "  … a link is named and left, and so is what it leads to" '[[ "$got" == *".gitignore is a link"*"it may still hide .ai-containers"*"=0" && -L "$GR/.gitignore" && "$(cat "$TMP/theirs")" == "$three" ]]' "$got"
rm "$GR/.gitignore"; printf '%s\n' "$three" > "$GR/.gitignore"
for how in 1 0; do
  got="$( ( mktemp() { return "$how"; }; drop ) )"
  check "  … with no temporary folder it says so, with 0 (mktemp ends with $how, and says nothing)" '[[ "$got" == "  NOTE: $GR/.gitignore is not looked at: no temporary directory could be made"$'"'\\n'"'=0 && "$(cat "$GR/.gitignore")" == "$three" ]]' "$got"
done
rm "$GR/.gitignore"; printf '/.ai-containers/\n' > "$GR/.git/info/exclude"; got="$(drop)"
check "  … and one that git reads elsewhere is named" '[[ "$got" == "  NOTE: a line in .git/info/exclude or in your global excludes file hides .ai-containers"*"=0" ]]' "$got"

# ── _proj_brought, where a repository says nothing ───────────────────────────
mkdir -p "$TMP/quiet/box"; git init -q "$TMP/quiet"
why() { local script_dir="$REPO_DIR"; _proj_brought "$@"; printf '%s|%s' "$?" "$_proj_brought_why"; }
check "_proj_brought: a repository with nothing in it has no file of a setup that was moved away" '[[ "$(why "$TMP/quiet/box/.ai-containers")" == "1|" ]]' "$(why "$TMP/quiet/box/.ai-containers")"
mkdir "$TMP/quiet/box/.ai-containers" "$TMP/quiet/.git/commondir"
check "  … one whose commondir cannot be read is no answer, and that is said" '[[ "$(why "$TMP/quiet/box/.ai-containers")" == "0|whether git has that file cannot be told, at "*": its commondir cannot be read" ]]' "$(why "$TMP/quiet/box/.ai-containers")"

# ── Folders and paths ────────────────────────────────────────────────────────
H="$TMP/holds"; mkdir -p "$H/out/in" "$H/beside"; ln -s "$H/out/in" "$H/way"
holds() { proj_holds "$1" "$2"; printf '%s' "$?"; }
for f in "$H/out:$H/out:0:itself" "$H/out:$H/out/in:0:a folder in it" "$H/out:$H/out/a/b:0:one in it that is not there yet" "$H/out:$H/way/new:0:one behind a link that leads into it" \
         "$H/out:$H/beside:1:one beside it" "$H/out:$H/outer:1:one whose name begins as its own" "$H/out/in:$H/out:1:the one that it lies in" "/:/no-such-folder/x:0:anything, for /" \
         "$H/out:/no-such-folder/x:1:one that starts nowhere" "$H/gone:$H/gone/x:1:nothing, where it is not there"; do
  IFS=: read -r a b c d <<<"$f"; check "proj_holds: $d is $c" '[[ "$(holds "$a" "$b")" == "$c" ]]' "$(holds "$a" "$b")"
done
if [[ -n "$ROOT" ]]; then printf 'SKIP: proj_holds of a folder that cannot be entered (running as root)\n'
else mkdir "$H/shut"; chmod 000 "$H/shut"; check "proj_holds: one behind a folder that cannot be entered is 1" '[[ "$(holds "$H/out" "$H/shut/x")" == 1 ]]' "$(holds "$H/out" "$H/shut/x")"; chmod 700 "$H/shut"; fi
mkdir -p "$H/box/.ai-containers" "$H/two/.ai-containers" "$H/other/.ai-containers" "$H/shop/.ai-containers" "$H/rel/.ai-containers" "$H/bare"; ln -s "$H/box" "$H/again"
for f in box two shop rel; do printf 'SANDBOX_WORKDIR=%s\n' "$H/shop" > "$H/$f/.ai-containers/sandbox.local.env"; done; printf 'SANDBOX_WORKDIR=%s\n' "$H/beside" > "$H/other/.ai-containers/sandbox.local.env"
printf '# folders\n\n%s\r\n%s\nrel\n%s\n%s\n%s\n%s\n%s' "$H/two" "$H/bare" "$H/other" "$H/shop" "$H/box" "$H/again" "$H/box" > "$H/conf"
check "proj_roots: the registered folders that have a setup, the last line with no end too" \
  '[[ "$(cd "$H" && proj_roots conf | tr "\n" " ")" == "$H/two $H/other $H/shop $H/box $H/again $H/box " ]]' "$(cd "$H" && proj_roots conf)"
check "  … none where there is no such list" '[[ "$(proj_roots "$H/none"; echo "=$?")" == "=0" ]]'
# shellcheck disable=SC2034  # script_dir is read by proj_workdir_of
setups() { local script_dir="$REPO_DIR"; proj_setups_of "$1" "$H/conf" | tr '\n' ' '; }
check "proj_setups_of: those that name the project, in the order of the list, each once, and not the one in it" '[[ "$(setups "$H/shop")" == "$H/two $H/box " ]]' "$(setups "$H/shop")"
check "  … and none for a folder that none names" '[[ "$(setups "$H/bare")" == "" ]]' "$(setups "$H/bare")"
logical() { local rc=0; ( cd "$H" && proj_logical "$1" ) || rc=$?; printf '|%s' "$rc"; }
HL="$(cd "$H" && pwd)"                               # TMPDIR can be written with /./
for f in "$H/out=$HL/out" "$H//out///=$HL/out" "out/in=$HL/out/in" "way=$HL/way" "way/../out=$HL/out" "new/a=$HL/new/a" "$H/new/a//=$HL/new/a" "/=/" "//=/" "/no-such-folder/x=/no-such-folder/x"; do
  check "proj_logical ${f%%=*}: as cd and pwd spell it, a link kept, there or not yet" '[[ "$(logical "${f%%=*}")" == "${f#*=}|0" ]]' "$(logical "${f%%=*}")"
done
for f in new/../x new/./x /no-such-folder/..; do check "  … not $f, which cd would read against what is not there" '[[ "$(logical "$f")" == "|1" ]]' "$(logical "$f")"; done
check "proj_untilde takes ~ and ~/x for the home folder, and nothing else" \
  '[[ "$(for f in "~" "~/x y" "~other/x" /a/~ "a~/b"; do proj_untilde "$f"; echo; done | tr "\n" "|")" == "$HOME|$HOME/x y|~other/x|/a/~|a~/b|" ]]' "$(proj_untilde "~")"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
