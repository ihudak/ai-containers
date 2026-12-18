#!/usr/bin/env bash
# Tests for ai_containers_retag_check() (sandbox-common.sh) and the portable
# IMAGE_NAME rule (env_value_portable): ENV-7. A committed sandbox.env can name
# another project's image tag, or a base image such as ubuntu:24.04, and
# ./build.sh then retagged it with this project's image and allowlist.
#
# A fake `docker` answers `image inspect` from FAKE_LABELS: `none` (no such
# image), or the JSON docker prints for .Config.Labels.
#
# The project label is the id of the project's path since ENV-8, looked up in
# ~/.ai-containers/image-projects.conf; an image built before carries the path.
# The checks that judge another project run for both.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE="$REPO_DIR"; [[ -f "$REPO_DIR/base/entrypoint.sh" ]] && ENGINE="$REPO_DIR/base"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Guarded: p_timeout forks, and a child that inherits an unguarded trap removes
# the fixture when it is killed (tests/test-exit-trap-ownership.sh).
TMP_OWNER="$BASHPID"
# Its directories made writable first: `rm -rf` cannot empty one it may not write
# or search, and a mutant can make this file leave one (bugs review TST-50).
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { find "$TMP" -type d ! -perm -700 -exec chmod u+rwx {} \; 2>/dev/null; rm -rf "$TMP"; }' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"

# build.sh's sourced guard, checked before anything here reaches build.sh;
# tests/lib-build-guard.sh says why (bugs review TST-56).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$ENGINE" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# shellcheck disable=SC1091
source "$ENGINE/sandbox-common.sh"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"

mkdir -p "$TMP/bin"
cat > "$TMP/bin/docker" <<'FAKE'
#!/usr/bin/env bash
[[ "$1 ${2:-}" == "image inspect" ]] || exit 0
[[ "$FAKE_LABELS" == none ]] && { printf '\n'; exit 1; }
case "$*" in
  *'{{json .Config.Labels}}'*) printf '%s\n' "$FAKE_LABELS" ;;
  *'ai-containers.project'*)
    v="$(printf '%s' "$FAKE_LABELS" | sed -n 's/.*"ai-containers\.project":"\([^"]*\)".*/\1/p')"
    printf '%s\n' "$v" ;;
esac
exit 0
FAKE
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"

ME="$TMP/proj/.ai-containers"; mkdir -p "$ME"; ME="$(cd "$ME" && pwd -P)"
# Not empty: a project's copy holds the engine's files, which its image's labels
# digest. Over an empty one a damaged digest loop spun for ever here, and this
# file, which runs before tests/test-provenance.sh, never got to say so.
printf 'FROM ubuntu\n' > "$ME/Dockerfile"

# bounded <fifo> <command…>: the command's output, run for at most 10 s. A FIFO
# that code under test should not open blocks a subshell it forked, which
# p_timeout's kill does not reach; its output goes to a file so it holds no
# pipe of this test's, and opening the FIFO read-write lets it go on, so a
# regression fails here rather than hanging the suite.
bounded() {
  local fifo="$1" rc; shift
  p_timeout 10 "$@" > "$TMP/bounded.out" 2>&1; rc=$?
  if [[ "$rc" == 124 ]]; then
    for _ in 1 2 3; do
      if [[ -p "$fifo" ]]; then { exec 3<>"$fifo"; exec 3>&-; } 2>/dev/null; fi
      sleep 1
    done
  fi
  cat "$TMP/bounded.out"
}

# check LABELS → sets rc and err
check() { err="$(FAKE_LABELS="$1" ai_containers_retag_check img:tag "$ME" 2>&1)"; rc=$?; }

check none
[[ "$rc" == 0 && -z "$err" ]] && pass "a tag no image carries yet is built" || fail "new tag (rc=$rc: $err)"

# EVERY WALK ENDS: the walk up from a project path to the nearest directory there,
# and the read of image-projects.conf. A loop in either that did not end would
# hold every build that names such an image, with nothing said. Bounded, and
# before anything below relies on them, which would hang in it instead.
bounded_retag() {   # <labels> → rc and err, at most 10 s (rc 124 when cut off)
  err="$(FAKE_LABELS="$1" p_timeout 10 bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ai_containers_retag_check img:tag "$2"' _ "$ENGINE" "$ME" 2>&1)"; rc=$?
}
bounded_retag '{"ai-containers.built-at":"x","ai-containers.project":"'"$TMP/gone/proj/.ai-containers"'"}'
[[ "$rc" == 0 && "$err" == *'which no longer exists'* ]] \
  && pass "a project path that is gone is walked up to what is there, and its image rebuilt" \
  || fail "a gone project path, bounded (rc=$rc: $err)"
# A record line after a blank one, the last with no newline: a file edited by
# hand. Each line is read, the last one too, and the read ends.
mkdir -p "$HOME/.ai-containers"
P0="$TMP/p0/.ai-containers"; P0_ID="$(ai_containers_project_id "$P0")"
printf '# ai-containers: the project each image id names (build.sh). id|path\n\n%s|%s' "$P0_ID" "$P0" > "$HOME/.ai-containers/image-projects.conf"
out="$(p_timeout 10 bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ai_containers_project_path "$2"; printf " rc=%s" "$?"' _ "$ENGINE" "$P0_ID" 2>&1)"
[[ "$out" == "$P0 rc=0" ]] \
  && pass "a record line after a blank one, with no newline at its end, is found, and the read ends" \
  || fail "the record read past a blank line and an unterminated last line (got: $out)"
rm -f "$HOME/.ai-containers/image-projects.conf"

check '{"ai-containers.built-at":"x","ai-containers.project":"'"$ME"'"}'
[[ "$rc" == 0 && -z "$err" ]] && pass "this project's own image is rebuilt" || fail "own image (rc=$rc: $err)"

# lab <path>: the project label for <path> in the form under test ($KIND): the
# path, or its id, recorded with the path as build.sh records it.
lab() {
  if [[ "$KIND" == path ]]; then printf '%s' "$1"; return; fi
  ai_containers_project_record "$1"
  ai_containers_project_id "$1"
}
for KIND in path id; do
SIB="$TMP/sib/.ai-containers"; mkdir -p "$SIB"
check '{"ai-containers.built-at":"x","ai-containers.project":"'"$(lab "$SIB")"'"}'
[[ "$rc" != 0 ]] && grep -qF "$SIB" <<<"$err" \
  && pass "[$KIND] another project's image is not retagged, and the project is named" \
  || fail "[$KIND] another project's image (rc=$rc: $err)"

# A project that moved left its old path behind: nothing there to overwrite
# (review of the batch 10 branch).
check '{"ai-containers.built-at":"x","ai-containers.project":"'"$(lab "$TMP/gone/.ai-containers")"'"}'
[[ "$rc" == 0 ]] && grep -qF 'no longer exists' <<<"$err" && grep -qF "$TMP/gone" <<<"$err" \
  && pass "[$KIND] an image built for a path that no longer exists (a moved project) is rebuilt, with a NOTE" \
  || fail "[$KIND] moved project (rc=$rc: $err)"

# …but a path under an empty directory is not proof either: it is what a drive
# that is not mounted leaves behind (ENV-9).
mkdir -p "$TMP/mnt9"
check '{"ai-containers.built-at":"x","ai-containers.project":"'"$(lab "$TMP/mnt9/drive/proj/.ai-containers")"'"}'
[[ "$rc" != 0 ]] && grep -qF "$TMP/mnt9" <<<"$err" && grep -qF 'mount' <<<"$err" \
  && pass "[$KIND] an image built for a path under an empty directory (an unmounted drive) is not taken for a moved project" \
  || fail "[$KIND] path under an empty directory (rc=$rc: $err)"
rmdir "$TMP/mnt9"
# A nearest existing directory that is a LINK to one with entries is not empty:
# `find` given a link as its start does not follow it (review of 837daef).
mkdir -p "$TMP/real9/other"; ln -s "$TMP/real9" "$TMP/lnk9"
check '{"ai-containers.built-at":"x","ai-containers.project":"'"$(lab "$TMP/lnk9/proj/.ai-containers")"'"}'
[[ "$rc" == 0 ]] && grep -qF 'no longer exists' <<<"$err" \
  && pass "[$KIND] a path under a link to a directory with entries is still a moved project" \
  || fail "[$KIND] a path under a linked, non-empty directory (rc=$rc: $err)"
rm -rf "$TMP/real9" "$TMP/lnk9"
# A path holding | is named whole: the id ends at the first one (review of the
# fix, L4).
SIBP="$TMP/a|b/.ai-containers"; mkdir -p "$SIBP"
check '{"ai-containers.built-at":"x","ai-containers.project":"'"$(lab "$SIBP")"'"}'
[[ "$rc" != 0 ]] && grep -qF "$SIBP" <<<"$err" \
  && pass "[$KIND] another project whose path holds | is named whole" \
  || fail "[$KIND] a project path with | (rc=$rc: $err)"
# Where a drive's mount point goes away with it — macOS /Volumes/<drive>, Linux
# /media/<user>/<drive> or /run/media/<user>/<drive> — the nearest existing
# directory is the removable-media root, which holds other drives (review of 837daef).
rr=""
for d in /Volumes /media /media/u /media/u/ /run/media /run/media/u; do _ac_removable_root "$d" || rr+=" $d:no"; done
for d in /home/u /mnt /Volumes/x/y /media/u/drive /; do _ac_removable_root "$d" && rr+=" $d:yes"; done
[[ -z "$rr" ]] && pass "the removable-media roots are recognised, and only they" || fail "removable-media roots:$rr"

# …but a path you cannot stat is not proof it moved: under another user's 0700
# home it only looks absent (review of the batch 10 branch).
if [[ "$(id -u)" != 0 ]]; then
  mkdir -p "$TMP/locked/proj/.ai-containers"; chmod 000 "$TMP/locked"
  check '{"ai-containers.built-at":"x","ai-containers.project":"'"$(lab "$TMP/locked/proj/.ai-containers")"'"}'
  chmod 755 "$TMP/locked"
  [[ "$rc" != 0 ]] && pass "[$KIND] an image built for a path this user cannot see is not taken for a moved project" \
    || fail "[$KIND] unstatable project path (rc=$rc: $err)"
fi
done

# The id alone (ENV-8). This project's own is recognised with no record at all:
# the record may have been removed, and the id is computed, not looked up…
rm -f "$HOME/.ai-containers/image-projects.conf"
check '{"ai-containers.built-at":"x","ai-containers.project":"'"$(ai_containers_project_id "$ME")"'"}'
[[ "$rc" == 0 && -z "$err" ]] && pass "this project's own id is recognised with no record" || fail "own id with no record (rc=$rc: $err)"
# …but one made with a key since lost names nothing, the record included: a
# record line counts only if its id is its path's (review of the fix, M2).
old_id="$(ai_containers_project_id "$ME")"; ai_containers_project_record "$ME"
mv "$HOME/.ai-containers/project-id.key" "$TMP/key.saved"
check '{"ai-containers.built-at":"x","ai-containers.project":"'"$old_id"'"}'
[[ "$rc" != 0 ]] && grep -qF 'project-id.key' <<<"$err" \
  && pass "an id made with a key since lost is refused, naming the key" \
  || fail "an id from a lost key (rc=$rc: $err)"
mv -f "$TMP/key.saved" "$HOME/.ai-containers/project-id.key"; rm -f "$HOME/.ai-containers/image-projects.conf"
# A damaged or hand-edited record names nothing: another project that still
# exists is refused whatever its line has become, and an append after a last
# line with no newline starts a line of its own (review of the fix, M2).
REC="$HOME/.ai-containers/image-projects.conf"; SIB_ID="$(ai_containers_project_id "$SIB")"
bad=""
for dmg in crlf space conflict unterminated; do
  case "$dmg" in
    crlf)  printf '%s|%s\r\n' "$SIB_ID" "$SIB" > "$REC" ;;
    space) printf '%s|%s \n' "$SIB_ID" "$SIB" > "$REC" ;;
    conflict) printf '%s|%s\n' "$SIB_ID" "$TMP/nonexistent/x" > "$REC"; ai_containers_project_record "$SIB" ;;
    unterminated) printf '# a line with no newline' > "$REC"; ai_containers_project_record "$SIB" ;;
  esac
  check '{"ai-containers.built-at":"x","ai-containers.project":"'"$SIB_ID"'"}'
  [[ "$rc" != 0 ]] || bad+=" $dmg"
  if [[ "$dmg" == conflict || "$dmg" == unterminated ]]; then grep -qF "$SIB" <<<"$err" || bad+=" $dmg:unnamed"; fi
done
[[ -z "$bad" ]] && pass "a damaged or conflicting record line cannot turn a refusal into a rebuild" || fail "record damage:$bad"
rm -f "$REC"
# An id no record names was built on another machine, or by another user of this
# docker: there is no path to judge, and it is refused, naming the record.
ai_containers_project_record "$SIB"
check '{"ai-containers.built-at":"x","ai-containers.project":"sha256:'"$(printf 'elsewhere' | ai_containers_sha256)"'"}'
[[ "$rc" != 0 ]] && grep -qF 'image-projects.conf' <<<"$err" && grep -qF 'another machine' <<<"$err" && ! grep -qF "$SIB" <<<"$err" \
  && pass "an id no record names (another machine's project) is not retagged, and the record is named" \
  || fail "unrecorded id (rc=$rc: $err)"
# An id is 64 lowercase hex digits after sha256:; anything else is not this tool's.
bad=""
for v in "sha256:xyz" "sha256:$(printf '%064d' 0)0" "sha256:$(printf '%064d' 0 | tr 0 A)" "sha256:"; do
  check '{"ai-containers.built-at":"x","ai-containers.project":"'"$v"'"}'
  [[ "$rc" != 0 ]] && grep -qF 'did not write' <<<"$err" || bad+=" $v:$rc"
done
[[ -z "$bad" ]] && pass "a malformed id is a label this tool did not write" || fail "malformed ids:$bad"
# A record that is a FIFO hangs neither the lookup nor the record (review of the
# fix, L2), and one that cannot be written is passed by in silence.
mkdir -p "$HOME/.ai-containers"; rm -f "$REC"; mkfifo "$REC"
t0=$SECONDS
out="$(bounded "$REC" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ai_containers_project_record "$2"; ai_containers_project_path "$3"; echo "rc=$?"' _ "$ENGINE" "$SIB" "$SIB_ID")"
[[ "$out" == rc=1 && $((SECONDS - t0)) -lt 10 ]] && pass "a record that is a FIFO is neither read nor written" \
  || fail "a FIFO record (in $((SECONDS - t0))s: $out)"
rm -f "$REC"
# Under build.sh's set -euo pipefail: one that cannot be read ended the build in
# silence after docker build (second review of the fix, M1).
if [[ "$(id -u)" != 0 ]]; then
  bad=""
  for m in 444 000; do
    printf '# mode %s\n' "$m" > "$REC"; chmod "$m" "$REC"
    out="$(bash -c 'set -euo pipefail; source "$1/sandbox-common.sh" >/dev/null 2>&1
      ai_containers_project_record "$2"; ai_containers_project_path "$3" || echo "rc=$?"; echo done' _ "$ENGINE" "$SIB" "$SIB_ID" 2>&1)"
    chmod 644 "$REC"
    [[ "$out" == $'rc=1\ndone' ]] || bad+=" $m:[$out]"
  done
  [[ -z "$bad" ]] && pass "a record that cannot be written or read is passed by in silence, under set -e" \
    || fail "an unwritable or unreadable record:$bad"
  rm -f "$REC"
fi
# The record holds one line per project, and none for a path it could not give
# back whole.
: > "$HOME/.ai-containers/image-projects.conf"
# Each call returns 0, a skipped one too: build.sh calls it under set -e, after
# docker build, so any other status ended a build that had worked.
ai_containers_project_record "$SIB"; r1=$?
ai_containers_project_record "$SIB"; r2=$?
ai_containers_project_record "$TMP/new"$'\n'"line"; r3=$?
ai_containers_project_record relative/.ai-containers; r4=$?
n="$(grep -c . "$HOME/.ai-containers/image-projects.conf")"
grep -qxF -- "$(ai_containers_project_id "$SIB")|$SIB" "$HOME/.ai-containers/image-projects.conf" && [[ "$n" == 1 && "$r1$r2$r3$r4" == 0000 ]] \
  && pass "the record holds each project once, as id|path, none with a newline or not absolute, each call rc 0" \
  || fail "the record (rc $r1$r2$r3$r4; $n lines: $(cat "$HOME/.ai-containers/image-projects.conf"))"
# Where ~/.ai-containers cannot be made (a file in its place) there is no key, so
# no id, not the id of an empty key, which every project would share; and the
# record is skipped, the build going on.
: > "$TMP/blocked"
# shellcheck disable=SC2034  # read by the sourced helpers
if ( ai_containers_root="$TMP/blocked"; project_id_key_file="$TMP/blocked/project-id.key"
     image_projects_file="$TMP/blocked/image-projects.conf"
     id="$(ai_containers_project_id "$SIB")"; r1=$?
     ai_containers_project_record "$SIB"; r2=$?
     [[ -z "$id" && "$r1" == 1 && "$r2" == 0 ]] ); then
  pass "with no ~/.ai-containers to keep a key in there is no project id, and the record is skipped, rc 0"
else
  fail "with ~/.ai-containers a file there was a project id, or the record failed"
fi
# Nor where the key's directory cannot be written (as root it always can).
if [[ "$(id -u)" != 0 ]]; then
  mkdir -p "$TMP/ro"; chmod 555 "$TMP/ro"
  # shellcheck disable=SC2034  # read by the sourced helpers
  ( ai_containers_root="$TMP/ro"; project_id_key_file="$TMP/ro/project-id.key"
    id="$(ai_containers_project_id "$SIB")"; r1=$?; [[ -z "$id" && "$r1" == 1 ]] ); rc=$?
  chmod 755 "$TMP/ro"
  [[ "$rc" == 0 ]] && pass "with a key directory that cannot be written there is no project id" \
    || fail "with a key directory that cannot be written there was a project id"
else
  printf 'SKIP: a key directory that cannot be written (root writes it all the same)\n'
fi
# A project whose engine copy is a drive's mount point lies right under a
# removable-media root (/Volumes/<drive> a checkout): its own image is rebuilt,
# and another project's there is refused as another project's. Only a path that
# is gone is judged by what is left of its parents. $MR stands for the root. The
# first fails when the test for a path that is gone is loosened to hold for one
# that is there (an && in it made ||); the second when it loses `! -e`.
MR="$(cd "$TMP" && pwd -P)/media"; mkdir -p "$MR/proj" "$MR/other"
media_check() {   # <label path> <project dir> → rc and err, $MR taken for a removable root
  err="$(FAKE_LABELS='{"ai-containers.built-at":"x","ai-containers.project":"'"$1"'"}' bash -c '
    source "$1/sandbox-common.sh" >/dev/null 2>&1; mr="$2"
    _ac_removable_root() { [[ "${1%/}" == "$mr" ]]; }
    ai_containers_retag_check img:tag "$3"' _ "$ENGINE" "$MR" "$2" 2>&1)"; rc=$?
}
media_check "$MR/proj" "$MR/proj"
[[ "$rc" == 0 && -z "$err" ]] && pass "a project right under a removable-media root gets its own image rebuilt" \
  || fail "own project under a removable-media root (rc=$rc: $err)"
media_check "$MR/other" "$MR/proj"
[[ "$rc" != 0 && "$err" == *'is the image of another project'* && "$err" != *removable* ]] \
  && pass "another project right under a removable-media root is refused as another project's" \
  || fail "another project under a removable-media root (rc=$rc: $err)"

# A project label that is not an absolute path is not one this tool wrote, and
# the walk up for a moved project spun on it for ever (automated security
# review of 818cb3e).
t0=$SECONDS
err="$(FAKE_LABELS='{"ai-containers.built-at":"x","ai-containers.project":"relative"}' p_timeout 10 bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ai_containers_retag_check img:tag "$2"' _ "$ENGINE" "$ME" 2>&1)"; rc=$?
[[ "$rc" != 0 && "$rc" != 124 && $((SECONDS - t0)) -lt 10 ]] && pass "a project label that is not an absolute path is refused, promptly" \
  || fail "relative project label (rc=$rc in $((SECONDS - t0))s: $err)"

# Only a committed IMAGE_NAME is checked: one you set in sandbox.local.env or the
# shell is yours, a second clone's or a test harness's included.
g1="$(FAKE_LABELS='{"maintainer":"ubuntu"}' bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; unset ai_containers_image_portable; ai_containers_build_retag_guard ubuntu:24.04 "$2"; echo "rc=$?"' _ "$ENGINE" "$ME" 2>/dev/null | tail -1)"
g2="$(FAKE_LABELS='{"maintainer":"ubuntu"}' bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ai_containers_image_portable=1; ai_containers_build_retag_guard ubuntu:24.04 "$2"; echo "rc=$?"' _ "$ENGINE" "$ME" 2>/dev/null | tail -1)"
[[ "$g1" == rc=0 && "$g2" == rc=1 ]] && pass "only an IMAGE_NAME from the committed sandbox.env is checked" \
  || fail "the guard (local: $g1, committed: $g2)"
# The guard compares physical paths: this project's own image, rebuilt through a
# link to it, is not "another project" (review of 162d4c3).
mkdir -p "$TMP/via"; ln -s "$ME" "$TMP/via/me"
g3="$(FAKE_LABELS='{"ai-containers.built-at":"x","ai-containers.project":"'"$ME"'"}' bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ai_containers_image_portable=1; ai_containers_build_retag_guard img:tag "$2"; echo "rc=$?"' _ "$ENGINE" "$TMP/via/me" 2>/dev/null | tail -1)"
[[ "$g3" == rc=0 ]] && pass "the project's own image, rebuilt through a link to it, passes" || fail "own image through a link ($g3)"

check '{"maintainer":"ubuntu"}'
[[ "$rc" != 0 ]] && grep -qF 'did not build' <<<"$err" \
  && pass "an image with no ai-containers labels (a base image) is not retagged" \
  || fail "base image (rc=$rc: $err)"

check 'null'
[[ "$rc" != 0 ]] && pass "an image with no labels at all is not retagged" || fail "no labels (rc=$rc: $err)"

# The label is a KEY: the same text inside another label's value is not one
# (review of the batch 10 merge). JSON escapes the quotes inside a value.
check '{"maintainer":"see \"ai-containers.project\" docs"}'
[[ "$rc" != 0 ]] && pass "ai-containers. inside another label's value does not pass for an ai-containers label" \
  || fail "label text in a value (rc=$rc: $err)"

# An image ai-containers built before v0.6.0 added its labels carries only the
# Dockerfile's image title; it is rebuilt, with the NOTE (carried over from the
# ENV-7 fix on main).
check '{"org.opencontainers.image.title":"AI Sandbox Container"}'
[[ "$rc" == 0 ]] && grep -qF 'NOTE' <<<"$err" \
  && pass "an image built before ai-containers labelled its images is rebuilt, with a NOTE" \
  || fail "pre-v0.6.0 image (rc=$rc: $err)"
# …as a real one carries it: after other keys, which docker sorts before it
# (review of 162d4c3).
check '{"maintainer":"x","org.opencontainers.image.description":"y","org.opencontainers.image.source":"z","org.opencontainers.image.title":"AI Sandbox Container"}'
[[ "$rc" == 0 ]] && pass "the pre-v0.6.0 title is found after other keys" || fail "pre-v0.6.0 title after other keys (rc=$rc: $err)"
# An ai-containers key after another key is ours too.
check '{"a.b":"x","ai-containers.built-at":"x","ai-containers.project":"'"$ME"'"}'
[[ "$rc" == 0 ]] && pass "an ai-containers key after another key is recognised" || fail "ai-containers key after another (rc=$rc: $err)"

check '{"ai-containers.built-at":"x"}'
[[ "$rc" == 0 ]] && grep -qF 'NOTE' <<<"$err" \
  && pass "an image built before the project label is rebuilt, with a NOTE" \
  || fail "pre-label image (rc=$rc: $err)"

# A symlinked engine copy is the same project: the id is of the physical path
# (carried over from main's ENV-7 tests).
ME_ID="$(ai_containers_project_id "$ME")"
mkdir -p "$TMP/linkdir"; ln -s "$ME" "$TMP/linkdir/lnk"
grep -qxF -- "ai-containers.project=$ME_ID" <<<"$(ai_containers_provenance_labels "$TMP/linkdir/lnk" 2026-01-01T00:00:00Z)" \
  && pass "a symlinked engine copy records the same project" || fail "symlinked engine copy"
# Every build is stamped with the project it came from, by its id: `docker push`
# publishes every label, and the path names the user and their directories
# (ENV-8). No label carries the path, and the id is keyed: not the plain SHA-256
# of the path, which anyone who guessed the path could confirm.
lbls="$(ai_containers_provenance_labels "$ME" 2026-01-01T00:00:00Z)"
[[ "$ME_ID" == sha256:* && ${#ME_ID} == 71 && "$ME_ID" != "sha256:$(printf '%s' "$ME" | ai_containers_sha256)" ]] \
  && grep -qxF -- "ai-containers.project=$ME_ID" <<<"$lbls" && ! grep -qF -- "$TMP" <<<"$lbls" \
  && pass "the labels name the project by a keyed id, and carry no path" || fail "project label ($ME_ID): $lbls"
# The key is this user's: made once, 0600, and another key gives another id.
key="$HOME/.ai-containers/project-id.key"
other_id="$(HOME="$TMP/home2" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ai_containers_project_id "$2"' _ "$ENGINE" "$ME")"
[[ "$(p_stat_mode "$key")" == 600 && "$(ai_containers_project_id "$ME")" == "$ME_ID" \
   && "$other_id" == sha256:* && "$other_id" != "$ME_ID" ]] \
  && pass "the id's key is this user's, 0600, and stable; another key gives another id" \
  || fail "the id's key (mode $(p_stat_mode "$key"); again: $(ai_containers_project_id "$ME"); other: $other_id)"
# The owner id a working copy carries (ai-containers.owner): this HOME's, the
# same on every call, another HOME's key giving another; keyed, so not the
# plain hash of its fixed string, and no project's id. A HOME with no key yet
# gets one made, 0600, as for a project id.
own_id="$(ai_containers_owner_id)"
own_other="$(HOME="$TMP/home4" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ai_containers_owner_id' _ "$ENGINE")"
[[ "$own_id" == sha256:* && ${#own_id} == 71 && "$(ai_containers_owner_id)" == "$own_id" \
   && "$own_other" == sha256:* && ${#own_other} == 71 && "$own_other" != "$own_id" && "$own_id" != "$ME_ID" \
   && "$own_id" != "sha256:$(printf 'ai-containers owner' | ai_containers_sha256)" \
   && "$(p_stat_mode "$TMP/home4/.ai-containers/project-id.key")" == 600 ]] \
  && pass "the owner id is this HOME's: keyed, stable, another HOME's key gives another; a missing key is made 0600" \
  || fail "the owner id (this: $own_id; again: $(ai_containers_owner_id); another HOME: $own_other)"
# A key that is not one this tool made gives no id, project or owner, promptly
# and quietly: a FIFO, a directory, a short or uppercase one, one it cannot read
# (second review of the fix, L3, L5); and where hard links fail, the key is made
# all the same.
mv "$key" "$TMP/key.saved"; bad=""
for k in fifo dir short upper unreadable; do
  case "$k" in
    fifo) mkfifo "$key" ;; dir) mkdir "$key" ;;
    short) printf 'abc\n' > "$key" ;; upper) printf '%064d\n' 0 | tr 0 A > "$key" ;;
    unreadable) printf '%064d\n' 0 > "$key"; chmod 000 "$key" ;;
  esac
  [[ "$k" == unreadable && "$(id -u)" == 0 ]] && { rm -f "$key"; continue; }
  out="$(bounded "$key" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ai_containers_project_id "$2"; echo "rc=$?"
    ai_containers_owner_id; echo "owner rc=$?"' _ "$ENGINE" "$ME")"
  [[ "$out" == $'rc=1\nowner rc=1' ]] || bad+=" $k:[$out]"
  # u+rwx, not 644: a mutant that writes into the `dir` key (TST-45's `||`) left
  # it holding a file, and 644 took the search bit it needs to be emptied
  # (TST-50).
  chmod u+rwx "$key" 2>/dev/null; rm -rf "$key"
done
mv "$TMP/key.saved" "$key"
nolink="$(HOME="$TMP/home3" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1; ln() { return 1; }
  ai_containers_project_id "$2"' _ "$ENGINE" "$ME" 2>&1)"
[[ "$nolink" == sha256:* ]] && nolink="$(p_stat_mode "$TMP/home3/.ai-containers/project-id.key")"
[[ -z "$bad" && "$nolink" == 600 ]] && pass "a key this tool did not make gives no id; with no hard links one is still made, 0600" \
  || fail "keys:$bad; with no hard links: $nolink"
# A key is made only from a full read of /dev/urandom, and an id is given only
# for a digest of 64 hex: a short read (od) makes no key and gives no id, and a
# digest tool that prints anything else gives no id, project or owner (bugs
# review TST-76: the generator never damaged these checks before).
mkdir -p "$TMP/fk/od" "$TMP/fk/sha"
printf '#!/bin/sh\necho " 01 02 03"\n' > "$TMP/fk/od/od"
printf '#!/bin/sh\ncat >/dev/null; echo "abc  -"\n' > "$TMP/fk/sha/sha256sum"
chmod +x "$TMP/fk/od/od" "$TMP/fk/sha/sha256sum"
short="$(HOME="$TMP/home7" PATH="$TMP/fk/od:$PATH" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1
  ai_containers_project_id "$2"; echo "rc=$?"; [ -e "$HOME/.ai-containers/project-id.key" ] && echo made' _ "$ENGINE" "$ME" 2>/dev/null)"
nohex="$(HOME="$TMP/home8" PATH="$TMP/fk/sha:$PATH" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1
  ai_containers_project_id "$2"; echo "rc=$?"; ai_containers_owner_id; echo "owner rc=$?"' _ "$ENGINE" "$ME" 2>/dev/null)"
[[ "$short" == "rc=1" && "$nohex" == $'rc=1\nowner rc=1' ]] \
  && pass "a short read of /dev/urandom makes no key, and a digest that is not 64 hex gives no id (TST-76)" \
  || fail "a short urandom read: [$short]; a digest not 64 hex: [$nohex]"
# With no id to give, the image records no project, and the build says so
# (review of the fix, L1).
nolab="$( ( ai_containers_sha256() { return 1; }; ai_containers_provenance_labels "$ME" 2026-01-01T00:00:00Z ) 2>&1)"
grep -qF 'WARNING: this image records no project' <<<"$nolab" && ! grep -qF 'ai-containers.project=' <<<"$nolab" \
  && pass "an image built with no id to give says it records no project" || fail "no id: $nolab"

# A committed IMAGE_NAME names a local image: a registry host or a namespace is
# refused from sandbox.env (sandbox.local.env and the shell are yours).
r=""
env_value_portable IMAGE_NAME ghcr.io/x/img && r+=" registry"
env_value_portable IMAGE_NAME library/ubuntu && r+=" namespace"
env_value_portable IMAGE_NAME my-proj-img || r+=" plain-refused"
env_value_portable IMAGE_NAME my-proj-img:dev || r+=" tag-refused"
[[ -z "$r" ]] && pass "a portable IMAGE_NAME is a local name: no registry host, no namespace" || fail "IMAGE_NAME rule:$r"

# SANDBOX_GIT_FIXTURES is gone: a committed list could exempt a bare repository
# you push to from its placeholders (LNCH-16). sandbox.env ignores it now.
env_key_portable SANDBOX_GIT_FIXTURES && fail "SANDBOX_GIT_FIXTURES is still a portable key" \
  || pass "SANDBOX_GIT_FIXTURES is no longer a portable key"

# build.sh itself runs the guard, before docker build: an engine copy whose
# committed sandbox.env names a base image is refused, and docker build is never
# called (review of the batch 10 branch: deleting the call passed everything).
E="$TMP/eng"; mkdir -p "$E"
( cd "$ENGINE" && git ls-files -z 2>/dev/null | xargs -0 -I{} cp --parents {} "$E/" ) 2>/dev/null \
  || cp -R "$ENGINE"/. "$E/"
# cp -R (BSD cp has no --parents) also copies a built checkout's generated
# allowlists, which the "writes nothing" check below must not find (review of
# 162d4c3).
rm -f "$E"/allowlist-*.txt
printf 'IMAGE_NAME=ubuntu:24.04\n' > "$E/sandbox.env"; rm -f "$E/sandbox.local.env"
cat > "$TMP/bin/docker" <<'FAKE2'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DOCKER_LOG"
case "$1 ${2:-}" in
  "image inspect") case "$*" in *'{{json .Config.Labels}}'*) printf '{"maintainer":"ubuntu"}\n' ;; *) printf 'sha256:abc\n' ;; esac; exit 0 ;;
esac
exit 0
FAKE2
chmod +x "$TMP/bin/docker"; export DOCKER_LOG="$TMP/docker.log"; : > "$DOCKER_LOG"
( cd "$E" && unset IMAGE_NAME && bash ./build.sh ) >/dev/null 2>"$TMP/build.err"; brc=$?
# …and before anything is written: the allowlists are generated after the guard
# (review of the batch 10 merge; main's ENV-7 tests checked this).
[[ "$brc" != 0 ]] && grep -qF 'did not build' "$TMP/build.err" && ! grep -q '^build ' "$DOCKER_LOG" \
  && [[ ! -e "$E/allowlist-domains.txt" ]] \
  && pass "build.sh refuses to retag a base image a committed sandbox.env names, before anything is written" \
  || fail "build.sh retag guard (rc=$brc; $(grep -E 'ERROR|did not' "$TMP/build.err" | head -1); docker build called: $(grep -c '^build ' "$DOCKER_LOG"))"

# The same base image named where the user chose it is built: in
# sandbox.local.env (which wins over sandbox.env), inline in the shell, or a
# different name given as build.sh's argument; the committed name given as the
# argument is still checked (reviews of 162d4c3 and f596986).
reached() { grep -q '^build ' "$DOCKER_LOG"; }
: > "$DOCKER_LOG"; printf 'IMAGE_NAME=ubuntu:24.04\n' > "$E/sandbox.local.env"
( cd "$E" && unset IMAGE_NAME && bash ./build.sh ) >/dev/null 2>"$TMP/build.err"; r1=$?; reached && r1=built
rm -f "$E/sandbox.local.env"; : > "$DOCKER_LOG"
( cd "$E" && IMAGE_NAME=ubuntu:24.04 bash ./build.sh ) >/dev/null 2>"$TMP/build.err"; r2=$?; reached && r2=built
: > "$DOCKER_LOG"
( cd "$E" && unset IMAGE_NAME && bash ./build.sh other:tag ) >/dev/null 2>"$TMP/build.err"; r3=$?; reached && r3=built
: > "$DOCKER_LOG"
( cd "$E" && unset IMAGE_NAME && bash ./build.sh ubuntu:24.04 ) >/dev/null 2>"$TMP/build.err"; r4=$?; reached && r4=built
[[ "$r1" == built && "$r2" == built && "$r3" == built && "$r4" == 1 ]] \
  && pass "an IMAGE_NAME from sandbox.local.env, the shell or a different argument is built; the committed one as the argument is checked" \
  || fail "user-chosen names (local: $r1, shell: $r2, other argument: $r3, committed argument: $r4)"
rm -f "$E"/allowlist-*.txt

# A project still on the removed host group is refused by build.sh too, before
# docker build: runme.sh builds first, and the whole image was built for a launch
# that is refused (LNCH-20).
: > "$DOCKER_LOG"
( cd "$E" && AI_CONTAINER_GROUP=host bash ./build.sh other:tag ) >/dev/null 2>"$TMP/build.err"; rh=$?
[[ "$rh" != 0 ]] && grep -qF 'AI_CONTAINER_GROUP=host is no longer supported' "$TMP/build.err" && ! reached \
  && [[ ! -e "$E/allowlist-domains.txt" ]] \
  && pass "build.sh refuses the removed host group before anything is built or written" \
  || fail "build.sh and the host group (rc=$rh; $(head -1 "$TMP/build.err"); docker build called: $(grep -c '^build ' "$DOCKER_LOG"))"
# runme.sh runs build.sh first, so it is build.sh that must name the file to edit
# (review of 9700c64).
printf 'AI_CONTAINER_GROUP=host\n' > "$E/sandbox.local.env"
( cd "$E" && unset AI_CONTAINER_GROUP && bash ./build.sh other:tag ) >/dev/null 2>"$TMP/build.err"; rh=$?
[[ "$rh" != 0 ]] && grep -q 'NOTE: AI_CONTAINER_GROUP=host is set in .*/sandbox\.local\.env' "$TMP/build.err" \
  && pass "build.sh names the file that sets the host group" \
  || fail "build.sh did not name the file that sets the host group (rc=$rh; $(head -2 "$TMP/build.err" | tr '\n' ' '))"
rm -f "$E/sandbox.local.env"
rm -f "$E"/allowlist-*.txt
# Each file is read in its own mode, as the launcher reads it. A sandbox.env
# whose LC_ALL a local read would keep, before a line indented with an em space,
# sets nothing for the launcher, which refuses LC_ALL there and, in the C
# locale, takes that line for no key: the note must not name it. Read as
# sandbox.local.env is, the locale was kept, the em space stripped, and the
# note named a file the launcher never reads so. Needs a UTF-8 locale in which
# U+2003 is a space; skipped where there is none. The launcher runs with
# LC_CTYPE=C, not with no locale variable at all: on macOS, Homebrew's bash 5.3
# takes none for UTF-8 there, so the em space was stripped for the launcher too
# (bugs review TST-54). LC_ALL stays unset: one set in the environment would
# win over the file's, which a local read then could not keep.
hg_loc=""
for c in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
  if env -u LC_CTYPE -u LANG LC_ALL="$c" bash -c '[[ $'"'"'\xe2\x80\x83'"'"' == [[:space:]] ]]' 2>/dev/null; then hg_loc="$c"; break; fi
done
if [[ -n "$hg_loc" ]]; then
  cp "$E/sandbox.env" "$TMP/sandbox.env.hg"
  printf 'LC_ALL=%s\n\xe2\x80\x83AI_CONTAINER_GROUP=host\n' "$hg_loc" >> "$E/sandbox.env"
  ( cd "$E" && env -u LC_ALL -u LANG LC_CTYPE=C AI_CONTAINER_GROUP=host bash ./build.sh other:tag ) >/dev/null 2>"$TMP/build.err"; rh=$?
  [[ "$rh" != 0 ]] && grep -qF 'AI_CONTAINER_GROUP=host is no longer supported' "$TMP/build.err" \
    && ! grep -qF 'AI_CONTAINER_GROUP=host is set in' "$TMP/build.err" \
    && pass "the host group's note reads sandbox.env as the launcher does, not as sandbox.local.env" \
    || fail "the host group's note named a file the launcher does not read so (rc=$rh; $(grep -m1 'is set in' "$TMP/build.err"))"
  cp "$TMP/sandbox.env.hg" "$E/sandbox.env"
  rm -f "$E"/allowlist-*.txt
else
  printf 'SKIP: the host group note and a locale from sandbox.env (no UTF-8 locale here takes U+2003 for a space)\n'
fi

# The other half (from main's ENV-7 tests): a tag no image carries yet reaches
# docker build, labelled with the project.
cat > "$TMP/bin/docker" <<'FAKE3'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DOCKER_LOG"
case "$1 ${2:-}" in "image inspect") printf '\n'; exit 1 ;; esac
exit 0
FAKE3
chmod +x "$TMP/bin/docker"; : > "$DOCKER_LOG"
# Through a link to the engine copy: the record holds the physical path, as the
# label's id is of it (review of the fix, L4). Builds above recorded it already.
ln -s "$E" "$TMP/elink"; rm -f "$HOME/.ai-containers/image-projects.conf"
( cd "$TMP/elink" && unset IMAGE_NAME && bash ./build.sh ) >/dev/null 2>"$TMP/build.err"; brc=$?
Ep="$(cd "$E" && pwd -P)"
Ep_ID="$(ai_containers_project_id "$Ep")"
[[ "$brc" == 0 ]] && grep -q '^build ' "$DOCKER_LOG" && grep -qF -- "ai-containers.project=$Ep_ID" "$DOCKER_LOG" \
  && ! grep -qF -- "ai-containers.project=$Ep" "$DOCKER_LOG" \
  && pass "build.sh builds a new tag, labelled with its project's id, and exits 0" \
  || fail "build.sh new tag (rc=$brc; $(grep -E 'ERROR' "$TMP/build.err" | head -1))"
# …and records the id with the path, so that another project's build can name it.
grep -qxF -- "$Ep_ID|$Ep" "$HOME/.ai-containers/image-projects.conf" \
  && pass "build.sh records the project's id and path in ~/.ai-containers/image-projects.conf" \
  || fail "build.sh did not record the project ($(cat "$HOME/.ai-containers/image-projects.conf" 2>&1))"
# The next build of the same project finds its line there, and still succeeds.
( cd "$TMP/elink" && unset IMAGE_NAME && bash ./build.sh ) >/dev/null 2>"$TMP/build.err"; brc=$?
[[ "$brc" == 0 && "$(grep -c "^$Ep_ID|" "$HOME/.ai-containers/image-projects.conf")" == 1 ]] \
  && pass "a second build of the project exits 0 and leaves its one record line" \
  || fail "a second build (rc=$brc; $(grep -E 'ERROR' "$TMP/build.err" | head -1))"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
