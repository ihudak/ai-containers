#!/usr/bin/env bash
# tests/test-provenance.sh — does an image know which files made it?
#
# THE EVENT THIS EXISTS FOR. On 2026-08-19 an image was rebuilt and still
# carried /etc/skel/.npmrc, a file deleted from the Dockerfile on 2026-08-06.
# The build was faithful; the project's .ai-containers/ had simply not been
# synced since before that date. Nothing could say so — not `docker images`,
# not the launcher, not the container — so the conclusion drawn was "I must
# have missed an image", and a fixed bug stayed live for three days in a
# container that looked freshly built.
#
# The stamp is a LABEL, not a file in the image: a label costs no layer, so
# recording provenance cannot itself invalidate one.
#
# Hermetic: every case runs against a fixture directory in $TMP. Nothing here
# builds an image, starts a container, or reads the developer's own assets.
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/sandbox-common.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# GUARDED, because this file now FORKS: prov_absolute_exec_terminates runs
# build.sh as a background job to bound and reap it. A backgrounded FUNCTION
# inherits the parent's EXIT trap and runs it when signalled, so an unguarded
# `rm -rf "$TMP"` would let the child delete the fixture the parent is still
# using. tests/test-exit-trap-ownership.sh caught this the moment the fork was
# added — the rule working, not a false positive.
TMP_OWNER="$BASHPID"
# A build.sh still running in a process group of its own (the two helpers of
# the sourced-guard checks set PROV_GROUP) goes too: a clock that stops this
# test signals the test's group, not that one (bugs review TST-48).
PROV_GROUP=""
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { [[ -z "$PROV_GROUP" ]] || kill -KILL -"$PROV_GROUP" 2>/dev/null; rm -rf "$TMP"; }' EXIT
# Every git this file runs reads only the configuration it makes (bugs review
# TST-69): a `commit.gpgsign` of yours failed its fixture commits.
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" \
  || { printf 'SCAFFOLD-FAILED: could not give git a configuration of its own\n'; exit 1; }

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
check() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1"$'\n'"  expected: $2"$'\n'"  got:      $3"; fi; }

# The helpers are sourced, not re-implemented: a copy here could agree with
# itself while disagreeing with the launcher, which is the failure this whole
# file is about.
# A HOME of its own: the project label's key is made there (ENV-8).
export HOME="$TMP/home"; mkdir -p "$HOME"

# build.sh's sourced guard, checked before anything here reaches build.sh;
# tests/lib-build-guard.sh says why (bugs review TST-56).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$ENGINE_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# shellcheck source=/dev/null
source "$ENGINE_DIR/sandbox-common.sh" >/dev/null 2>&1

# A project's .ai-containers/ in miniature: engine scripts, the build recipe,
# allowlist fragments, tools.d — plus the four kinds of file that must NOT
# count towards the digest.
mk_assets() {   # <dir>
  local d="$1"
  mkdir -p "$d/allowlist-domains.d" "$d/tools.d"
  printf 'FROM ubuntu\n'      > "$d/Dockerfile"
  printf 'FROM ubuntu\n'      > "$d/Dockerfile.seed"
  printf '.git\n'             > "$d/.dockerignore"
  printf 'engine\n'           > "$d/sandbox.sh"
  printf 'engine\n'           > "$d/build.sh"
  printf 'example.com\n'      > "$d/allowlist-domains.txt"
  printf 'base.example\n'     > "$d/allowlist-domains.d/base.txt"
  printf 'local.example\n'    > "$d/allowlist-domains.d/custom.txt"
  printf 'name=dtctl\n'       > "$d/tools.d/dtctl.conf"
  # excluded, each for its own reason
  printf 'generated\n'        > "$d/runme.sh"
  printf 'generated\n'        > "$d/runme.sh.pre-migrate"
  printf 'mode=restricted\n'  > "$d/sandbox.conf"
  printf 'FOO=1\n'            > "$d/sandbox.env"
}
A="$TMP/assets"; mk_assets "$A"
files="$(ai_containers_payload_files "$A")"

# ── what counts, and what deliberately does not ──────────────────────────────
for f in Dockerfile Dockerfile.seed .dockerignore sandbox.sh build.sh \
         allowlist-domains.txt allowlist-domains.d/base.txt \
         allowlist-domains.d/custom.txt tools.d/dtctl.conf; do
  grep -qxF "$f" <<<"$files" && pass "the digest set includes $f" \
                             || fail "the digest set includes $f"
done
# custom.txt is NOT synced from the central repo, and is included anyway: it is
# composed into the image at build time, so an image built before it changed is
# genuinely out of date.
for f in runme.sh runme.sh.pre-migrate sandbox.conf sandbox.env; do
  grep -qxF "$f" <<<"$files" && fail "the digest set excludes $f" \
                             || pass "the digest set excludes $f"
done
check "the file list is sorted, so the digest cannot depend on readdir order" \
  "$(LC_ALL=C sort -u <<<"$files")" "$files"

# ── the digest itself ────────────────────────────────────────────────────────
d1="$(ai_containers_payload_digest "$A")"
check "the same directory digests the same twice" "$d1" "$(ai_containers_payload_digest "$A")"

printf 'engine CHANGED\n' > "$A/sandbox.sh"
d2="$(ai_containers_payload_digest "$A")"
[[ "$d2" != "$d1" ]] && pass "changing an included file changes the digest" \
                     || fail "changing an included file changes the digest"

printf 'mode=open\n' > "$A/sandbox.conf"
check "changing an excluded file does NOT change the digest" "$d2" "$(ai_containers_payload_digest "$A")"

# Names are hashed alongside content, so a deletion cannot be absorbed by
# another file's bytes — the failure a content-only digest would miss.
rm -f "$A/allowlist-domains.d/custom.txt"
d3="$(ai_containers_payload_digest "$A")"
[[ "$d3" != "$d2" ]] && pass "deleting an included file changes the digest" \
                     || fail "deleting an included file changes the digest"

ai_containers_payload_digest "$TMP/no-such-dir" >/dev/null 2>&1 \
  && fail "a missing directory cannot be digested" \
  || pass "a missing directory cannot be digested"

# ── which digest tool ────────────────────────────────────────────────────────
# sha256sum where there is one, shasum -a 256 where only that is (stock macOS),
# and with neither a failure, never an empty digest: a digest of nothing would
# give every project one id, and every home one owner label. Fakes that name
# themselves, on a PATH that holds nothing else of the kind.
DB="$TMP/digestbin"
for d in sum sha both none; do
  mkdir -p "$DB/$d"
  for t in cut cat; do ln -s "$(command -v "$t")" "$DB/$d/$t"; done
done
printf '#!/bin/sh\ncat >/dev/null; printf "%%s  -\\n" SUM\n' > "$DB/sum/sha256sum"
printf '#!/bin/sh\n[ "$1 $2" = "-a 256" ] || exit 9; cat >/dev/null; printf "%%s  -\\n" SHA\n' > "$DB/sha/shasum"
cp "$DB/sum/sha256sum" "$DB/sha/shasum" "$DB/both/"; chmod +x "$DB/sum/sha256sum" "$DB/sha/shasum" "$DB/both/sha256sum" "$DB/both/shasum"
# The digest's input is a here-string, which bash has written before the
# function runs, never a pipe: with no digest tool the function returns without
# reading, and under pipefail a printf failing into the pipe after that made
# the status 1, the status of a function that returns 1, so a `return 0` there
# passed "with neither" whenever the printf came last, which is when SIGPIPE is
# ignored, as on GitHub's runners (CI's common-7 shard, twice; bugs review TST-53).
# shellcheck disable=SC2123  # a PATH that holds only the fakes, on purpose
digest_with() { ( PATH="$DB/$1"; o="$(ai_containers_sha256 <<<x)"; printf '%s rc=%s' "$o" "$?" ) 2>&1; }
check "with sha256sum, the digest is sha256sum's" "SUM rc=0" "$(digest_with sum)"
check "with only shasum (stock macOS), it is shasum -a 256's" "SHA rc=0" "$(digest_with sha)"
check "with both, sha256sum is used" "SUM rc=0" "$(digest_with both)"
check "with neither, there is no digest, and it fails" " rc=1" "$(digest_with none)"
# Nor an owner id, made from a key that is there: none, not the id of nothing.
# ai_containers_owner_id pipes into the digest itself, so bash's `printf: write
# error: Broken pipe` is dropped from what this check reads (bugs review TST-46):
# where SIGPIPE is ignored bash says so, and under load it sometimes comes after.
no_epipe() { sed '/printf: write error: Broken pipe$/d'; }
ai_containers_owner_id >/dev/null
# shellcheck disable=SC2123  # a PATH that holds no digest tool, on purpose
check "with no digest tool there is no owner id" " rc=1" "$( ( PATH="$DB/none"; ai_containers_owner_id; printf ' rc=%s' "$?" ) 2>&1 | no_epipe)"

# ── the labels ───────────────────────────────────────────────────────────────
labels="$(ai_containers_provenance_labels "$A" 2026-01-01T00:00:00Z)"
grep -qxF "ai-containers.payload-digest=$d3" <<<"$labels" \
  && pass "the labels carry the payload digest" || fail "the labels carry the payload digest"
grep -qxF "ai-containers.built-at=2026-01-01T00:00:00Z" <<<"$labels" \
  && pass "the labels carry the build time" || fail "the labels carry the build time"
# A project's asset dir is a COPY with no history. Recording no commit there is
# the honest answer, and inventing one would be worse than silence.
grep -q "source-commit" <<<"$labels" \
  && fail "no source-commit outside a git checkout" || pass "no source-commit outside a git checkout"
grep -qxF "ai-containers.project=$(ai_containers_project_id "$(cd "$A" && pwd -P)")" <<<"$labels" \
  && pass "the labels carry the project the image is for, by its id (ENV-7, ENV-8)" || fail "the labels carry the project"
check "every label is preceded by its --label flag" "3" "$(grep -cx -- '--label' <<<"$labels")"
# A directory with no build.sh has no config to digest, and records none, rather
# than a config-digest label that names nothing.
NB="$TMP/nobuild"; mk_assets "$NB"; rm -f "$NB/build.sh"
grep -q 'config-digest' <<<"$(ai_containers_provenance_labels "$NB" 2026-01-01T00:00:00Z 2>/dev/null)" \
  && fail "a directory with no build.sh records no config digest" \
  || pass "a directory with no build.sh records no config digest"

# And the other half of that branch: when the assets ARE a checkout, the commit
# is recorded. Untested, this is the case that silently stops working — the
# central repo is the only place it ever fires.
# An ENGINE tree: project-init.sh is base-repo only, the mark version_engine
# goes by too (GIT-26).
G="$TMP/gitassets"; mk_assets "$G"; : > "$G/project-init.sh"
( cd "$G" && git init -q . && git add -A >/dev/null 2>&1 \
    && git -c user.email=t@t -c user.name=t commit -qm seed >/dev/null 2>&1 ) || true
if [[ -d "$G/.git" ]]; then
  glabels="$(ai_containers_provenance_labels "$G" 2026-01-01T00:00:00Z)"
  gcommit="$(git -C "$G" rev-parse HEAD 2>/dev/null)"
  grep -qxF "ai-containers.source-commit=$gcommit" <<<"$glabels" \
    && pass "a git checkout records the commit it was built from" \
    || fail "a git checkout records the commit it was built from"
  check "a git checkout carries all four labels" "4" "$(grep -cx -- '--label' <<<"$glabels")"
else
  printf 'SKIP: git could not create a fixture repo\n'
fi

# ── GIT-26: the commit is read as files, and git never runs ─────────────────
# build.sh ran `git -C <dir> rev-parse HEAD`, which reads the repository's
# config, includes and all, with no bound: a FIFO an include names hung every
# build, naming nothing. On a Mac without the Command Line Tools it ran the shim
# that opens their installer. And git walked up from a project's .ai-containers/
# to the PROJECT's repository, so every project image recorded the project's
# commit as the engine's, which docs/multiple-projects.md says is absent there.
gq() { git -c user.email=t@t -c user.name=t "$@"; }
mk_engine() {   # <dir>: an engine tree that is its own checkout, one commit
  mk_assets "$1"; : > "$1/project-init.sh"
  ( cd "$1" && git init -q . && git add -A && gq commit -qm seed ) >/dev/null 2>&1
}
commit_label() {   # <dir> → the source-commit its labels record, or nothing
  ai_containers_provenance_labels "$1" 2026-01-01T00:00:00Z 2>/dev/null \
    | sed -n 's/^ai-containers\.source-commit=//p'
}
# commit_label in a process group of its own, KILLed whole at <seconds>: killing
# the function's shell alone left the git it ran blocked on a FIFO for good.
commit_label_bounded() {   # <seconds> <dir> <out-file> → 0, or 124 when cut off
  local secs="$1" pid waited=0
  set -m
  commit_label "$2" > "$3" &
  pid=$!
  set +m
  while kill -0 "$pid" 2>/dev/null && (( waited < secs * 10 )); do sleep 0.1; waited=$(( waited + 1 )); done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL -"$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    return 124
  fi
  wait "$pid"
}
E26="$TMP/e26"; mk_engine "$E26"
if [[ -d "$E26/.git" ]]; then
  want26="$(git -C "$E26" rev-parse HEAD)"
  # Git is not run at all: a git on PATH that only records its calls.
  mkdir -p "$TMP/fakegit26"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nexit 1\n' "$TMP/git26.log" > "$TMP/fakegit26/git"
  chmod +x "$TMP/fakegit26/git"; : > "$TMP/git26.log"
  got26="$(PATH="$TMP/fakegit26:$PATH" commit_label "$E26")"
  if [[ "$got26" == "$want26" && ! -s "$TMP/git26.log" ]]; then
    pass "GIT-26 the commit is read from the checkout's files, and git is not run"
  else
    fail "GIT-26 git ran, or the commit was not read (got '$got26', git calls: $(head -2 "$TMP/git26.log" | tr '\n' ';'))"
  fi
  # An include naming a FIFO: the config is not read at all.
  E26i="$TMP/e26i"; mk_engine "$E26i"
  git -C "$E26i" config include.path "$TMP/inc26" >/dev/null 2>&1; mkfifo "$TMP/inc26"
  commit_label_bounded 20 "$E26i" "$TMP/out26i"; rc26=$?
  ( exec 3<>"$TMP/inc26" ) 2>/dev/null; rm -f "$TMP/inc26"
  if [[ "$rc26" == 0 && "$(cat "$TMP/out26i")" == "$(git -C "$E26i" rev-parse HEAD)" ]]; then
    pass "GIT-26 an include that names a FIFO does not hold the build"
  else
    fail "GIT-26 an include that names a FIFO held the build (rc=$rc26, got '$(cat "$TMP/out26i")')"
  fi
  # A HEAD that is a FIFO: no commit, and no wait.
  E26h="$TMP/e26h"; mk_engine "$E26h"; rm -f "$E26h/.git/HEAD"; mkfifo "$E26h/.git/HEAD"
  commit_label_bounded 20 "$E26h" "$TMP/out26h"; rc26=$?
  ( exec 3<>"$E26h/.git/HEAD" ) 2>/dev/null
  if [[ "$rc26" == 0 && ! -s "$TMP/out26h" ]]; then
    pass "GIT-26 a HEAD that is a FIFO records no commit, and does not hold the build"
  else
    fail "GIT-26 a HEAD that is a FIFO (rc=$rc26, got '$(cat "$TMP/out26h")')"
  fi
  # Packed refs: the branch's loose file gone, its tip in packed-refs.
  E26p="$TMP/e26p"; mk_engine "$E26p"; git -C "$E26p" pack-refs --all >/dev/null 2>&1
  b26="$(git -C "$E26p" symbolic-ref HEAD 2>/dev/null)"
  if [[ -n "$b26" && ! -e "$E26p/.git/$b26" ]]; then
    check "GIT-26 a branch in packed-refs is read" "$(git -C "$E26p" rev-parse HEAD)" "$(commit_label "$E26p")"
  else
    fail "GIT-26 scaffold: pack-refs left the loose ref (${b26:-no branch})"
  fi
  # packed-refs is read a line at a time, each cut at 4200 bytes, and within the
  # bound: awk held a line whole, and one that was the whole file took gigabytes
  # within it (review of the fix, L1). A long line is passed over...
  E26b="$TMP/e26b"; mk_engine "$E26b"; git -C "$E26b" pack-refs --all >/dev/null 2>&1
  b26="$(git -C "$E26b" symbolic-ref HEAD)"; o26="$(git -C "$E26b" rev-parse HEAD)"
  { printf '# pack-refs with: peeled fully-peeled sorted\n'; printf '%05000d\n' 0; printf '%s %s\n' "$o26" "$b26"; } > "$E26b/.git/packed-refs"
  check "GIT-26 a branch after a line longer than 4200 bytes in packed-refs is read" "$o26" "$(commit_label "$E26b")"
  # ...and one that never ends (a link to /dev/zero swapped in after the -f
  # test) is given up at the bound, its reader killed, never held whole.
  ln -s /dev/zero "$TMP/zero26"; t26=$SECONDS
  ( _ac_read_secs=1; _ac_packed_ref v26 "$TMP/zero26" refs/heads/main ); rc26=$?
  sleep 0.3; left26="$(pgrep -f -- "cat -- $TMP/zero26" 2>/dev/null | head -1)"
  if [[ "$rc26" == 2 && -z "$left26" ]] && (( SECONDS - t26 < 10 )); then
    pass "GIT-26 a packed-refs that never ends is given up at the bound, its reader gone"
  else
    fail "GIT-26 a packed-refs that never ends (rc=$rc26, $((SECONDS - t26)) s, reader ${left26:-gone})"
    if [[ -n "$left26" ]]; then kill -KILL "$left26" 2>/dev/null; fi
  fi
  # A detached HEAD holds the commit itself.
  E26d="$TMP/e26d"; mk_engine "$E26d"; gq -C "$E26d" commit -q --allow-empty -m two >/dev/null 2>&1
  git -C "$E26d" checkout -q --detach HEAD~1 >/dev/null 2>&1
  check "GIT-26 a detached HEAD is read" "$(git -C "$E26d" rev-parse HEAD)" "$(commit_label "$E26d")"
  # A branch with no tip anywhere, neither a loose file nor a line of packed-refs:
  # no commit, and nothing said about a read cut off, which is for a read that
  # did not finish (rc 2), not for a ref that is not there.
  E26n="$TMP/e26n"; mk_engine "$E26n"; git -C "$E26n" pack-refs --all >/dev/null 2>&1
  printf 'ref: refs/heads/nowhere\n' > "$E26n/.git/HEAD"
  err26="$(ai_containers_provenance_labels "$E26n" 2026-01-01T00:00:00Z 2>&1 >/dev/null)"
  if [[ -f "$E26n/.git/packed-refs" && -z "$(commit_label "$E26n")" ]] && ! grep -q 'records no source commit' <<<"$err26"; then
    pass "GIT-26 a branch with no tip records no commit, and no read cut off"
  else
    fail "GIT-26 a branch with no tip (commit '$(commit_label "$E26n")'; said: $err26)"
  fi
  # A packed-refs that never ends but keeps giving lines, none of them ours, is
  # given up at the bound as well as one that stops giving any.
  mkfifo "$TMP/lines26"
  ( yes 'x refs/heads/other' > "$TMP/lines26" ) 2>/dev/null & yes26=$!
  ( _ac_read_secs=1; _ac_packed_ref v26 "$TMP/lines26" refs/heads/main ); rc26=$?
  kill "$yes26" 2>/dev/null; wait "$yes26" 2>/dev/null
  ( exec 3<>"$TMP/lines26" ) 2>/dev/null; rm -f "$TMP/lines26"
  check "GIT-26 a packed-refs that keeps giving lines is given up at the bound" "2" "$rc26"
  # A HEAD that names a ref outside refs/heads: a tag holding a commit is still
  # not read, only a branch is.
  E26t="$TMP/e26t"; mk_engine "$E26t"; git -C "$E26t" tag v26 >/dev/null 2>&1
  printf 'ref: refs/tags/v26\n' > "$E26t/.git/HEAD"
  if [[ -f "$E26t/.git/refs/tags/v26" ]]; then
    check "GIT-26 a HEAD naming a tag records no commit" "" "$(commit_label "$E26t")"
  else
    fail "GIT-26 scaffold: git tag left no loose refs/tags/v26"
  fi
  # An empty commondir is the git directory itself, as git 2.56 reads it (git
  # 2.34 and 2.43, Ubuntu's own, refuse such a checkout: "failed to read"); a
  # newline alone is empty too. The commit is recorded, as the newer git names
  # it (the maintainer's choice, 2026-11-30). Git never writes one empty.
  E26c="$TMP/e26c"; mk_engine "$E26c"; want26c="$(git -C "$E26c" rev-parse HEAD 2>/dev/null)"
  if [[ -n "$want26c" ]]; then
    # Bounded, as the FIFO cases above are: a read of these that never ends
    # (the loop that strips the trailing newline, made endless) must fail the
    # check, not hold the whole file until its clock, which reports nothing.
    : > "$E26c/.git/commondir"
    commit_label_bounded 20 "$E26c" "$TMP/out26c"; rc26=$?
    check "GIT-26 an empty commondir is the git directory itself" "0 $want26c" "$rc26 $(cat "$TMP/out26c")"
    printf '\n' > "$E26c/.git/commondir"
    commit_label_bounded 20 "$E26c" "$TMP/out26c"; rc26=$?
    check "GIT-26 a commondir holding only a newline is empty too" "0 $want26c" "$rc26 $(cat "$TMP/out26c")"
    # One that cannot be read is no empty one: no commit, as git 2.56 refuses
    # such a checkout too ("failed to read ... Permission denied"). As root
    # every file can be read.
    if [[ "$(id -u)" != 0 ]]; then
      printf '../.git\n' > "$E26c/.git/commondir"; chmod 000 "$E26c/.git/commondir"
      check "GIT-26 a commondir that cannot be read records no commit" "" "$(commit_label "$E26c")"
      chmod 644 "$E26c/.git/commondir"
    else
      printf 'SKIP: a commondir that cannot be read (root reads it all the same)\n'
    fi
    # One whose read is cut off at the bound is not taken for an empty one: no
    # commit, and the cut said so. Only that read is cut off, the rest are real.
    printf '../.git\n' > "$E26c/.git/commondir"
    out26c="$( ( eval "$(declare -f _ac_read_bounded | sed '1s/^_ac_read_bounded/_ac_rb_real/')"
                 _ac_read_bounded() { [[ "${*: -1}" == */commondir ]] && return 2; _ac_rb_real "$@"; }
                 ai_containers_provenance_labels "$E26c" 2026-01-01T00:00:00Z ) 2>&1 )"
    if ! grep -q 'source-commit=' <<<"$out26c" && grep -q 'NOTE: .*records no source commit' <<<"$out26c"; then
      pass "GIT-26 a commondir read cut off records no commit, and says so"
    else
      fail "GIT-26 a commondir read cut off (got: $out26c)"
    fi
  else
    fail "GIT-26 scaffold: the empty-commondir fixture has no commit"
  fi
  # A linked worktree: its .git file and commondir followed, its own HEAD read.
  if git -C "$E26p" worktree add -q "$TMP/wt26" -b wt26 >/dev/null 2>&1; then
    gq -C "$TMP/wt26" commit -q --allow-empty -m wt >/dev/null 2>&1
    w26="$(git -C "$TMP/wt26" rev-parse HEAD)"
    if [[ "$w26" != "$(git -C "$E26p" rev-parse HEAD)" ]]; then
      check "GIT-26 a linked worktree records its own commit" "$w26" "$(commit_label "$TMP/wt26")"
    else
      fail "GIT-26 scaffold: the worktree's commit is its main checkout's"
    fi
    # A .git file is trimmed of CR and LF only, as git reads it: `gitdir: <path> `
    # names `<path> `, which does not exist, so git has no commit there either.
    t26="$(cat "$TMP/wt26/.git")"; printf '%s \n' "$t26" > "$TMP/wt26/.git"
    if ! git -C "$TMP/wt26" rev-parse HEAD >/dev/null 2>&1; then
      check "GIT-26 a .git file is read as git reads it, trailing space and all" "" "$(commit_label "$TMP/wt26")"
    else
      fail "GIT-26 scaffold: git still reads the worktree with a space after its gitdir"
    fi
    printf '%s\n' "$t26" > "$TMP/wt26/.git"
  else
    fail "GIT-26 scaffold: git worktree add failed"
  fi
  # An engine tree inside a larger repository (a port's base/): the enclosing
  # repository's commit, as version_engine reads its version from there.
  M26="$TMP/m26"; mkdir -p "$M26"; mk_assets "$M26/base"; : > "$M26/base/project-init.sh"
  ( cd "$M26" && git init -q . && git add -A && gq commit -qm m ) >/dev/null 2>&1
  check "GIT-26 an engine tree inside a repository records that repository's commit" \
    "$(git -C "$M26" rev-parse HEAD 2>/dev/null)" "$(commit_label "$M26/base")"
  # A project's copy, inside the project's repository: no commit at all.
  P26="$TMP/p26"; mkdir -p "$P26"; mk_assets "$P26/.ai-containers"
  ( cd "$P26" && git init -q . && git add -A && gq commit -qm p ) >/dev/null 2>&1
  check "GIT-26 a project's .ai-containers/ records no commit, not the project's" "" "$(commit_label "$P26/.ai-containers")"
  # A read cut off says so; the image is still built, with no commit.
  out26n="$( ( _ac_read_bounded() { return 2; }
               ai_containers_provenance_labels "$E26" 2026-01-01T00:00:00Z ) 2>&1 >/dev/null )"
  grep -q 'NOTE: .*records no source commit' <<<"$out26n" \
    && pass "GIT-26 a read cut off is named" || fail "GIT-26 a read cut off is not named ('$out26n')"
  # The bound itself: the reader is killed, not left blocked on the FIFO.
  # The reader writes its pid, then becomes cat, blocked opening the FIFO.
  mkfifo "$TMP/f26"; t26=$SECONDS; : > "$TMP/pid26"
  # shellcheck disable=SC2016  # $$ is the reader's, expanded by its own sh
  ( _ac_read_secs=1; _ac_read_bounded v26 sh -c 'echo $$ > "$1"; exec cat -- "$2"' sh "$TMP/pid26" "$TMP/f26" ); rc26=$?
  sleep 0.2; p26="$(cat "$TMP/pid26")"
  if [[ "$rc26" == 2 && -n "$p26" ]] && (( SECONDS - t26 < 10 )) && ! kill -0 "$p26" 2>/dev/null; then
    pass "GIT-26 a read past its bound fails, and its reader is gone"
  else
    fail "GIT-26 the bounded read (rc=$rc26, $((SECONDS - t26)) s, reader ${p26:-?} $(kill -0 "${p26:-0}" 2>/dev/null && printf 'left running' || printf 'gone'))"
  fi
  ( exec 3<>"$TMP/f26" ) 2>/dev/null; rm -f "$TMP/f26"
else
  fail "GIT-26 scaffold: git could not create a fixture repo"
fi

# ── the status each reader documents (feature-gaps review GAP-2) ─────────────
# The labels take a failure and an empty answer alike, so the checks above,
# which read the labels, cannot tell a `return 1` from a `return 0` with nothing
# printed. Each function's header says what it returns; that is checked here.
sc_rc() {   # <dir> → "<rc>|<what _ac_source_commit printed>"
  local out rc; out="$(_ac_source_commit "$1" 2>/dev/null)"; rc=$?; printf '%s|%s' "$rc" "$out"
}
R1="$TMP/rc1"; mkdir -p "$R1"
check "_ac_source_commit fails, saying nothing, outside an engine tree" "1|" "$(sc_rc "$R1")"
R2="$TMP/rc2"; mk_assets "$R2"; : > "$R2/project-init.sh"; printf 'not a gitdir line\n' > "$R2/.git"
check "_ac_source_commit fails for a .git file that names no git directory" "1|" "$(sc_rc "$R2")"
# With no .git up to /: only where no directory above the fixture has one.
# The function walks the physical path, so the check does too.
R3="$TMP/rc3"; mk_assets "$R3"; : > "$R3/project-init.sh"; up3="$(cd "$R3" && pwd -P)"; above3=""
while [[ -n "$up3" ]]; do [[ -e "$up3/.git" ]] && above3="$up3"; up3="${up3%/*}"; done
[[ -e /.git ]] && above3=/
if [[ -z "$above3" ]]; then
  check "_ac_source_commit fails with no .git up to /" "1|" "$(sc_rc "$R3")"
else
  printf 'SKIP: _ac_source_commit with no .git up to / (%s has one)\n' "$above3"
fi
R4="$TMP/rc4"; mk_engine "$R4"
if [[ -d "$R4/.git" && ! -e "$R4/.git/packed-refs" ]]; then
  mv "$R4/.git/HEAD" "$R4/.git/HEAD.off"
  check "_ac_source_commit fails for a git directory with no HEAD" "1|" "$(sc_rc "$R4")"
  mv "$R4/.git/HEAD.off" "$R4/.git/HEAD"
  printf 'ref: refs/tags/x\n' > "$R4/.git/HEAD"
  check "_ac_source_commit fails for a HEAD that names no branch" "1|" "$(sc_rc "$R4")"
  printf 'ref: refs/heads/nowhere\n' > "$R4/.git/HEAD"
  check "_ac_source_commit fails for a branch with no loose ref and no packed-refs" "1|" "$(sc_rc "$R4")"
  printf 'not-an-object-id\n' > "$R4/.git/refs/heads/nowhere"
  check "_ac_source_commit fails for a ref that holds no object id" "1|" "$(sc_rc "$R4")"
  if [[ "$(id -u)" != 0 ]]; then
    printf './\n' > "$R4/.git/commondir"; chmod 000 "$R4/.git/commondir"
    check "_ac_source_commit fails for a commondir that cannot be read" "1|" "$(sc_rc "$R4")"
    chmod 644 "$R4/.git/commondir"
  else
    printf 'SKIP: _ac_source_commit and a commondir that cannot be read (root reads it all the same)\n'
  fi
else
  fail "scaffold: the rc fixture is no new repository without packed-refs"
fi
# A relative argument names a directory, `-` too: a bare `-` is cd's previous
# directory, so a checkout named `-` was read from wherever OLDPWD pointed, or
# not at all where it was unset.
mkdir -p "$TMP/dash"; mk_engine "$TMP/dash/-"; wantdash="$(git -C "$TMP/dash/-" rev-parse HEAD 2>/dev/null)"
if [[ -n "$wantdash" ]]; then
  check "_ac_source_commit reads a directory named - as itself" "0|$wantdash" \
    "$( cd "$TMP/dash" && unset OLDPWD && sc_rc - )"
else
  fail "scaffold: git could not make the checkout named -"
fi
# Nor does an exported CDPATH send it elsewhere: cd took a relative name from
# it first, entered that directory instead, and printed its path into the result.
mkdir -p "$TMP/cdp/here" "$TMP/cdp/path"; mk_engine "$TMP/cdp/here/eng"; mk_engine "$TMP/cdp/path/eng"
gq -C "$TMP/cdp/path/eng" commit -q --allow-empty -m other >/dev/null 2>&1
wanthere="$(git -C "$TMP/cdp/here/eng" rev-parse HEAD 2>/dev/null)"
if [[ -n "$wanthere" && "$wanthere" != "$(git -C "$TMP/cdp/path/eng" rev-parse HEAD 2>/dev/null)" ]]; then
  check "_ac_source_commit reads a relative directory where it is, whatever CDPATH says" "0|$wanthere" \
    "$( cd "$TMP/cdp/here" && export CDPATH="$TMP/cdp/path" && sc_rc eng )"
else
  fail "scaffold: git could not make the two CDPATH checkouts"
fi
# Nor a link before a `..`: `[[ -f ]]` resolves `link/../eng` as the kernel
# does, past the link, and a logical cd took it for the `eng` beside the link.
mkdir -p "$TMP/lnk/near" "$TMP/lnk/far/x"; mk_engine "$TMP/lnk/near/eng"; mk_engine "$TMP/lnk/far/eng"
gq -C "$TMP/lnk/far/eng" commit -q --allow-empty -m far >/dev/null 2>&1
ln -s "$TMP/lnk/far/x" "$TMP/lnk/near/link"
wantfar="$(git -C "$TMP/lnk/far/eng" rev-parse HEAD 2>/dev/null)"
if [[ -n "$wantfar" && "$wantfar" != "$(git -C "$TMP/lnk/near/eng" rev-parse HEAD 2>/dev/null)" ]]; then
  check "_ac_source_commit reads link/../eng where the kernel finds it" "0|$wantfar" \
    "$( cd "$TMP/lnk/near" && sc_rc link/../eng )"
else
  fail "scaffold: git could not make the two link checkouts"
fi
# _ac_read_bounded: "Fails when it prints nothing".
: > "$TMP/rbempty"
check "_ac_read_bounded fails, its variable empty, for a command that prints nothing" "1|" \
  "$( _ac_read_bounded rbv cat -- "$TMP/rbempty"; printf '%s|%s' "$?" "${rbv-}" )"
# Both readers fail, with nothing read, where bash cannot open the process
# substitution they read from: with no descriptor from 10 up, `exec {fd}<` has
# none to give.
# Each read would succeed with a descriptor to spare, which the first two show.
oid0="$(printf '%040d' 0)"
printf '%s refs/heads/x\n' "$oid0" > "$TMP/rbfull"
check "_ac_read_bounded and _ac_packed_ref read the file with descriptors to spare" "0|$oid0 refs/heads/x|0|$oid0" \
  "$( _ac_read_bounded rbv cat -- "$TMP/rbfull"; r1=$?; _ac_packed_ref prv "$TMP/rbfull" refs/heads/x; printf '%s|%s|%s|%s' "$r1" "${rbv-}" "$?" "${prv-}" )"
check "_ac_read_bounded fails, its variable empty, where it cannot open its reader" "1|" \
  "$( ulimit -n 10; _ac_read_bounded rbv cat -- "$TMP/rbfull" 2>/dev/null; printf '%s|%s' "$?" "${rbv-}" )"
check "_ac_packed_ref fails, its variable empty, where it cannot open its reader" "1|" \
  "$( ulimit -n 10; _ac_packed_ref prv "$TMP/rbfull" refs/heads/x 2>/dev/null; printf '%s|%s' "$?" "${prv-}" )"
# ai_containers_owner_known: "or rc 1 where this HOME has no key yet".
# shellcheck disable=SC2034  # project_id_key_file is read by the sourced ai_containers_owner_known
check "ai_containers_owner_known fails, printing nothing, where there is no key" "1|" \
  "$( project_id_key_file="$TMP/nokey"; o="$(ai_containers_owner_known)"; printf '%s|%s' "$?" "$o" )"
# ai_containers_config_digest: "or rc 1 when it cannot be computed" — here a
# build.sh that sources but defines no build_args_from_config.
CD="$TMP/cdfix"; mkdir -p "$CD"; printf ':\n' > "$CD/build.sh"
check "the config digest fails, printing nothing, when build.sh defines no build_args_from_config" "1|" \
  "$( unset -f build_args_from_config; o="$(ai_containers_config_digest "$CD" 2>/dev/null)"; printf '%s|%s' "$?" "$o" )"
# ...and here one that has build arguments but no allowlist_fragments: a digest
# of the arguments alone would miss the allowlist the build bakes in (issue #462).
CDA="$TMP/cdfix-args"; mkdir -p "$CDA"
printf '%s\n' 'build_args_from_config() { local -n _cfa=$1; _cfa=(--build-arg X=1); }' > "$CDA/build.sh"
check "the config digest fails, printing nothing, when build.sh defines no allowlist_fragments" "1|" \
  "$( unset -f build_args_from_config allowlist_fragments
      o="$(ai_containers_config_digest "$CDA" 2>/dev/null)"; printf '%s|%s' "$?" "$o" )"
# ...and one whose build arguments come out empty: no digest of the fragments
# alone (bugs review TST-76: the generator never damaged that check before).
CDE="$TMP/cdfix-empty"; mkdir -p "$CDE"
printf '%s\n' 'build_args_from_config() { local -n _cfa=$1; _cfa=(); }' 'allowlist_fragments() { printf "base\n"; }' > "$CDE/build.sh"
check "the config digest fails, printing nothing, when build.sh derives no build argument" "1|" \
  "$( unset -f build_args_from_config allowlist_fragments
      o="$(ai_containers_config_digest "$CDE" 2>/dev/null)"; printf '%s|%s' "$?" "$o" )"
# ai_containers_project_record: "Quiet, and never fails the build" — here where
# its directory cannot be made (a file is in the way) and the key lies elsewhere.
mkdir -p "$TMP/prkey"; printf '%064d\n' 0 > "$TMP/prkey/k"; : > "$TMP/prblock"
# shellcheck disable=SC2034  # the three are read by the sourced ai_containers_project_record
check "the project record never fails the build, its directory unmakeable" "0|" \
  "$( project_id_key_file="$TMP/prkey/k" ai_containers_root="$TMP/prblock/root"
      image_projects_file="$TMP/prblock/root/image-projects.conf"
      o="$(ai_containers_project_record "$TMP/rc1" 2>&1)"; printf '%s|%s' "$?" "$o" )"

# ── the warning ──────────────────────────────────────────────────────────────
# `docker` is shadowed so no daemon is touched: the function's whole contract is
# what it does with the label it reads back.
warn_out() {   # <label the fake image reports> → stderr of the warning
  ( FAKE_LABEL="$1"
    # Only ever called as `docker image inspect --format … <image>`.
    docker() { [[ "$1" == "image" ]] && printf '%s\n' "$FAKE_LABEL"; }
    # stdout discarded FIRST, then stderr into the capture: the warning is the
    # only thing under test. Written with the braces because the bare
    # `2>&1 1>/dev/null` ordering is right but reads like the classic mistake.
    { ai_containers_provenance_warn img "$A" 1>/dev/null; } 2>&1 )
}
out="$(warn_out "deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef")"
grep -q "was NOT built from the files" <<<"$out" \
  && pass "a mismatched image warns" || fail "a mismatched image warns"
grep -q "${d3:0:12}" <<<"$out" \
  && pass "the warning names the digest the assets actually have" \
  || fail "the warning names the digest the assets actually have"
check "a matching image says nothing" "" "$(warn_out "$d3")"
# An image built before this existed has no label. Silence is right: that is not
# evidence of drift, and a warning nobody can act on is the kind that gets
# ignored along with the real ones.
check "an image with no provenance label says nothing" "" "$(warn_out "")"
check "an unset label reads as absent, not as a mismatch" "" "$(warn_out "<no value>")"
# NEVER a refusal: being wrong about provenance must not stop somebody working.
( docker() { [[ "$1" == "image" ]] && printf 'nope\n'; }
  ai_containers_provenance_warn img "$A" >/dev/null 2>&1 )
check "the warning never fails the launch" "0" "$?"

# ── the config digest: build-time keys only ──────────────────────────────────
# sandbox.conf is not in the payload digest, and must not be: it mixes
# build-time keys with runtime ones, and a warning that fires when `mkdocs=`
# changes — which rebuilds nothing — is a warning people learn to dismiss,
# taking the true ones with it. So what is digested is what build.sh DERIVES
# from the config: the --build-arg list and the allowlist fragments the build
# bakes in, which between them hold every build-time key by construction and no
# runtime-only key at all.
#
# Against the REAL engine, because the fixture's build.sh is a stub with no
# build_args_from_config to call. Both directions, since only the pair is
# evidence: one of them alone would pass against a digest that ignored the file
# entirely, and the other against one that digested the whole thing.
if [[ -f "$ENGINE_DIR/sandbox.conf" && -f "$ENGINE_DIR/build.sh" ]]; then
  cfg_of() { ( export SANDBOX_CONF="$1"; ai_containers_config_digest "$ENGINE_DIR" ); }
  base_cfg="$(cfg_of "$ENGINE_DIR/sandbox.conf")"; base_rc=$?
  if [[ "$base_rc" != 0 || ! "$base_cfg" =~ ^[0-9a-f]{64}$ ]]; then
    fail "the config digest is computable from the real engine (rc $base_rc, got '${base_cfg:0:20}')"
  else
    pass "the config digest is computable from the real engine"
    # A BUILD-time key. `ruby=` decides whether the runtime toolchain and the
    # rvm layer are in the image, so an image built before it changed is stale.
    sed 's/^ruby=.*/ruby=3.3/' "$ENGINE_DIR/sandbox.conf" > "$TMP/ruby.conf"
    grep -q '^ruby=' "$TMP/ruby.conf" || printf 'ruby=3.3\n' >> "$TMP/ruby.conf"
    # Each digest compared is checked to be one: a computation that failed
    # prints nothing, and nothing differs from any digest (review of #462).
    ruby_cfg="$(cfg_of "$TMP/ruby.conf")"
    if [[ "$ruby_cfg" =~ ^[0-9a-f]{64}$ && "$ruby_cfg" != "$base_cfg" ]]; then
      pass "a build-time key (ruby=) moves the config digest"
    else
      fail "a build-time key (ruby=) moves the config digest (got '${ruby_cfg:0:20}')"
    fi
    # A RUNTIME key. `mkdocs=` is installed at container start into the
    # group's ~/.ai-tools and rebuilds nothing, so it must leave the digest
    # alone. The edit is checked to have changed the file: this once toggled a
    # `mode=` key sandbox.conf does not have, and compared the file with an
    # identical copy (batch 8 review).
    if grep -q '^mkdocs=ON' "$ENGINE_DIR/sandbox.conf"; then mk=OFF; else mk=ON; fi
    sed "s/^mkdocs=.*/mkdocs=$mk/" "$ENGINE_DIR/sandbox.conf" > "$TMP/mkdocs.conf"
    if cmp -s "$ENGINE_DIR/sandbox.conf" "$TMP/mkdocs.conf"; then
      fail "the runtime-key fixture changes sandbox.conf (no mkdocs= line to toggle)"
    else
      check "a runtime-only key (mkdocs=) leaves the config digest alone" \
        "$base_cfg" "$(cfg_of "$TMP/mkdocs.conf")"
    fi
    # An ALLOWLIST-ONLY key (issue #462). `figma=`, `expo=`, `google-fonts=`,
    # `bitbucket=` and `gitlab=` add no build argument: each only adds a
    # fragment to the allowlist the build bakes into the image. An image built before one was flipped lets through hosts the
    # config no longer asks for, or blocks ones it now does, so it is stale.
    for key in figma expo google-fonts bitbucket gitlab; do
      sed "s/^$key=.*/$key=ON/" "$ENGINE_DIR/sandbox.conf" > "$TMP/$key-on.conf"
      sed "s/^$key=.*/$key=OFF/" "$ENGINE_DIR/sandbox.conf" > "$TMP/$key-off.conf"
      if ! grep -qx "$key=ON" "$TMP/$key-on.conf" || ! grep -qx "$key=OFF" "$TMP/$key-off.conf"; then
        fail "the allowlist-key fixture sets $key= (no $key= line to toggle)"
      else
        on_cfg="$(cfg_of "$TMP/$key-on.conf")"; off_cfg="$(cfg_of "$TMP/$key-off.conf")"
        if [[ "$on_cfg" =~ ^[0-9a-f]{64}$ && "$off_cfg" =~ ^[0-9a-f]{64}$ && "$on_cfg" != "$off_cfg" ]]; then
          pass "an allowlist-only key ($key=) moves the config digest"
        else
          fail "an allowlist-only key ($key=) moves the config digest (ON '${on_cfg:0:20}', OFF '${off_cfg:0:20}')"
        fi
      fi
    done
    # The digest of ANOTHER engine reads that engine's tools.d, whose fragment
    # names and versions it counts. sandbox-common.sh exports its own default
    # TOOLS_D_DIR, which a digest taken from this shell inherited, so the other
    # engine's descriptors were never read (review of #462). The copy's dtctl
    # descriptor names another fragment; from here, its digest must be the one
    # a shell of its own computes, and not the real engine's.
    tdc="$TMP/tools-d-engine"; mkdir -p "$tdc" \
      || { printf 'SCAFFOLD-FAILED: could not make the tools.d engine copy\n'; exit 1; }
    for f in "$ENGINE_DIR"/*; do
      if [[ -f "$f" && -r "$f" ]]; then
        case "${f##*/}" in sandbox.env|sandbox.local.env|container.env) continue ;; esac
      elif [[ -d "$f" ]]; then
        case "${f##*/}" in *.d) ;; *) continue ;; esac
      else
        continue
      fi
      cp -R -L "$f" "$tdc/" || { printf 'SCAFFOLD-FAILED: could not copy %s for the tools.d engine\n' "$f"; exit 1; }
    done
    chmod -R u+w "$tdc" || { printf 'SCAFFOLD-FAILED: could not make the tools.d engine copy writable\n'; exit 1; }
    sed 's/^allowlist_fragment=.*/allowlist_fragment=elsewhere/' "$ENGINE_DIR/tools.d/dtctl.conf" > "$tdc/tools.d/dtctl.conf"
    sed 's/^dtctl=.*/dtctl=0.25.0/' "$ENGINE_DIR/sandbox.conf" > "$TMP/dtctl.conf"
    if ! grep -qx 'allowlist_fragment=elsewhere' "$tdc/tools.d/dtctl.conf" || ! grep -qx 'dtctl=0.25.0' "$TMP/dtctl.conf"; then
      fail "the tools.d fixture names another fragment for dtctl= and turns it on"
    else
      td_here="$( export SANDBOX_CONF="$TMP/dtctl.conf"; ai_containers_config_digest "$tdc" )"
      td_own="$(env -u TOOLS_D_DIR SANDBOX_CONF="$TMP/dtctl.conf" bash -c \
        'source "$1/sandbox-common.sh" >/dev/null 2>&1 && ai_containers_config_digest "$1"' _ "$tdc")"
      td_real="$(cfg_of "$TMP/dtctl.conf")"
      if [[ "$td_here" =~ ^[0-9a-f]{64}$ && "$td_here" == "$td_own" && "$td_here" != "$td_real" ]]; then
        pass "another engine's config digest reads that engine's tools.d"
      else
        fail "another engine's config digest reads that engine's tools.d (here '${td_here:0:12}', own shell '${td_own:0:12}', this engine '${td_real:0:12}')"
      fi
      # A TOOLS_D_DIR given from outside is an override, and stays one.
      td_ovr="$( export SANDBOX_CONF="$TMP/dtctl.conf" TOOLS_D_DIR="$tdc/tools.d"; ai_containers_config_digest "$ENGINE_DIR" )"
      check "a TOOLS_D_DIR given from outside is kept by the config digest" "$td_here" "$td_ovr"
    fi
  fi
  reallabels="$(ai_containers_provenance_labels "$ENGINE_DIR" 2026-01-01T00:00:00Z)"
  grep -q "ai-containers.config-digest=" <<<"$reallabels" \
    && pass "the labels carry the config digest" || fail "the labels carry the config digest"
fi

# A config that has drifted while the FILES have not is its own message: "you
# synced and did not rebuild" and "you changed a build-time key and did not
# rebuild" send a reader to different places, though both end in ./build.sh.
warn_two() {   # <payload label> <config label> → stderr of the warning
  ( FAKE="$1 $2"
    docker() { [[ "$1" == "image" ]] && printf '%s\n' "$FAKE"; }
    { ai_containers_provenance_warn img "$A" 1>/dev/null; } 2>&1 )
}
out2="$(warn_two "$(ai_containers_payload_digest "$A")" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef")"
if [[ -z "$out2" ]]; then
  # $A's stub build.sh yields no args, so the config digest is uncomputable
  # there and the check is correctly skipped rather than guessed at.
  pass "an asset dir with no usable build.sh skips the config check rather than guessing"
else
  grep -q 'sandbox.conf' <<<"$out2" \
    && pass "a drifted config names sandbox.conf, not just the files" \
    || fail "a drifted config names sandbox.conf, not just the files"
fi

# And against the real engine, whose build.sh can digest its config: the fixture's
# stub cannot, so the check above can only ever take its first branch. The ways
# the two labels can stand that the warning tells apart, each with what it must
# and must not say.
if [[ -f "$ENGINE_DIR/sandbox.conf" && -f "$ENGINE_DIR/build.sh" ]]; then
  warn_eng() {   # <payload label> <config label> → stderr of the warning for the engine
    ( FAKE="$1 $2"
      docker() { [[ "$1" == "image" ]] && printf '%s\n' "$FAKE"; }
      { ai_containers_provenance_warn img "$ENGINE_DIR" 1>/dev/null; } 2>&1 )
  }
  eng_pay="$(ai_containers_payload_digest "$ENGINE_DIR")"; eng_cfg="$(ai_containers_config_digest "$ENGINE_DIR")"
  other="$(printf '%064d' 0)"
  out2="$(warn_eng "$eng_pay" "$other")"
  if grep -qF "was NOT built from the build-time settings in sandbox.conf in $ENGINE_DIR." <<<"$out2" \
     && grep -qF "settings: built from ${other:0:12}, sandbox.conf now asks for ${eng_cfg:0:12}" <<<"$out2" \
     && ! grep -qF 'files:' <<<"$out2"; then
    pass "a drifted config names sandbox.conf and both its digests, and not the files"
  else
    fail "a drifted config, files the same (got: $out2)"
  fi
  check "an image built from these files and this config says nothing" "" "$(warn_eng "$eng_pay" "$eng_cfg")"
  check "an image with no config label says nothing of the config" "" "$(warn_eng "$eng_pay" "<no value>")"
  check "an image with no label at all says nothing, where the config can be digested" "" "$(warn_eng "<no value>" "<no value>")"
  grep -qF "was NOT built from the files and the build-time settings in sandbox.conf" <<<"$(warn_eng "$other" "$other")" \
    && pass "files and config both drifted are named together" || fail "files and config both drifted (got: $(warn_eng "$other" "$other"))"
  # Synced and not rebuilt, the config unchanged: the files alone.
  out2="$(warn_eng "$other" "$eng_cfg")"
  grep -qF "was NOT built from the files in $ENGINE_DIR." <<<"$out2" && ! grep -qF 'settings:' <<<"$out2" \
    && pass "drifted files with the config unchanged name the files alone" || fail "drifted files, config unchanged (got: $out2)"
  # No files label, which no build makes: the config is judged apart from the files.
  grep -qF "was NOT built from the build-time settings in sandbox.conf" <<<"$(warn_eng "<no value>" "$other")" \
    && pass "a drifted config is named with no files label" || fail "a drifted config with no files label (got: $(warn_eng "<no value>" "$other"))"
fi

# ── the wiring, by name ──────────────────────────────────────────────────────
# The helpers above can be perfect and never called. These two assertions are
# what tie them to the launcher and the builder.
grep -q 'ai_containers_provenance_warn "\$image_name" "\$script_dir"' "$ENGINE_DIR/sandbox.sh" \
  && pass "sandbox.sh calls the provenance warning" || fail "sandbox.sh calls the provenance warning"
grep -q 'ai_containers_provenance_labels "\$script_dir"' "$ENGINE_DIR/build.sh" \
  && pass "build.sh stamps the image with the provenance labels" \
  || fail "build.sh stamps the image with the provenance labels"
# Before the container starts, not after: a warning printed once the agent shell
# has taken the terminal is a warning nobody sees.
warn_line="$(grep -n 'ai_containers_provenance_warn' "$ENGINE_DIR/sandbox.sh" | head -1 | cut -d: -f1)"
run_line="$(grep -n 'docker run -it --rm' "$ENGINE_DIR/sandbox.sh" | head -1 | cut -d: -f1)"
if [[ -n "$warn_line" && -n "$run_line" ]] && (( warn_line < run_line )); then
  pass "the warning is printed before the container starts"
else
  fail "the warning is printed before the container starts (warn=$warn_line run=$run_line)"
fi

# ── build.sh must know it is being SOURCED, however it was invoked ───────────
# ai_containers_config_digest sources "$dir/build.sh" to read the build args out
# of it. build.sh must return early there — if it does not, the whole build body
# runs INSIDE this function and computes the digest again: unbounded recursion.
#
# THE GUARD USED TO BE `[[ "${BASH_SOURCE[0]}" != "${0}" ]]`, a STRING compare,
# which is right only because people usually type `./build.sh`. Execute it by the
# same absolute path this function sources and $0 is byte-identical to
# BASH_SOURCE[0]: the guard concludes "not sourced" and the recursion begins.
# Measured 2026-09-01 through the only caller that invoked by absolute path (a
# gated smoke test, deleted in the same change as superseded): 1077 build.sh
# processes over two hours, never reaching `docker build`. That caller is gone;
# this assertion is what keeps the defect from coming back, and unlike the smoke
# test it needs no docker, no network and under a second.
#
# ASSERTED BY EFFECT, AND BOUNDED. The subject is a script that spawns without
# limit when broken, so the assertion runs it under a hard clock in its own
# process group and reaps that group afterwards: a test for a fork bomb must not
# be able to leave one behind. `timeout` alone is not enough — it kills the
# child it spawned, not the tree beneath it.
prov_absolute_exec_terminates() {   # → 0 when an absolute-path exec finishes
  local dir="$1" rc
  # --no-build-arg-probe: nothing here needs docker. The digest path is reached
  # long before any daemon call, and the recursion (when present) happens there.
  # `bash -c 'script' NAME` sets $0 to NAME, so this reproduces the exact
  # condition: BASH_SOURCE[0] and $0 both the absolute path. Passing the path as
  # $1 with a placeholder $0 does NOT — the strings differ, the old guard works,
  # and the assertion passes against the very defect it exists for. (Measured:
  # the first version of this test did precisely that and was vacuous.)
  #
  # NEITHER `setsid` NOR `timeout` EXISTS ON macOS, and the first version of
  # this assertion used both. Absent, each returns 127 — which is neither 137
  # nor 124, so the check below concluded "terminated" and PASSED. Measured
  # 2026-09-01: with the broken string guard restored, this file reported
  # `PASS (41 assertions)` on macOS and both new assertions were vacuous. A
  # guard for a defect that passes on the platform running it is the same
  # nothing the deleted smoke test was.
  #
  # `set -m` is the portable equivalent of the `setsid` half: with job control
  # on, each background job becomes a process-group leader, so `kill -"$pid"`
  # reaps the TREE. tests/falsify/run.sh: `set -m` is exactly this, for exactly this
  # reason. The clock is a poll rather than `timeout`, for the same portability.
  local pid waited=0
  set -m
  bash -c 'source "$0" >/dev/null 2>&1' "$dir/build.sh" >/dev/null 2>&1 &
  pid=$!; PROV_GROUP="$pid"
  set +m
  while (( waited < 250 )); do            # 25s, in 0.1s steps
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1; waited=$(( waited + 1 ))
  done
  if kill -0 "$pid" 2>/dev/null; then
    # Still alive at the deadline: it is recursing. Kill the GROUP — killing the
    # leader alone leaves the fork bomb running, and a test for one must never
    # leave one behind.
    kill -KILL -"$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null; PROV_GROUP=""
    return 1
  fi
  wait "$pid" 2>/dev/null; PROV_GROUP=""
  return 0
}

# THE EXECUTED RUN, BOUNDED THE SAME WAY (bugs review TST-48): in a process
# group of its own, killed whole at the bound, with its output in a file, and
# in an environment of its own, so that nothing the shell exports (an
# AI_CONTAINER_GROUP=host, say) refuses the build before `docker build`. Run
# under `p_timeout` with its output captured by `$( )`, a build.sh whose guard
# recursed was signalled as one process, and the rest of its tree kept the
# capture open: the check never reported.
prov_exec_bounded() {   # <dir> <docker dir> <seconds> <outfile> → build.sh's rc, or 124
  local dir="$1" dk="$2" secs="$3" outf="$4" pid waited=0
  set -m
  env -i HOME="$HOME" PATH="$dk:$PATH" TMPDIR="${TMPDIR:-/tmp}" \
    bash -c 'cd "$1" && exec ./build.sh --definitely-not-a-flag' _ "$dir" >"$outf" 2>&1 &
  pid=$!; PROV_GROUP="$pid"
  set +m
  while (( waited < secs * 10 )); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1; waited=$(( waited + 1 ))
  done
  if kill -0 "$pid" 2>/dev/null; then
    # Twice: a tree that is still forking can make a member while the first
    # signal is delivered.
    kill -KILL -"$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
    sleep 0.2; kill -KILL -"$pid" 2>/dev/null
    wait "$pid" 2>/dev/null; PROV_GROUP=""
    return 124
  fi
  local rc=0
  wait "$pid" || rc=$?
  PROV_GROUP=""
  return "$rc"
}

# $ENGINE_DIR, NEVER $REPO_DIR. Every other reference in this file resolves the
# engine through the ENGINE_DIR fallback at the top of it, because the mgd port
# keeps the engine under `base/` with tests at the root. These two assertions
# were written against $REPO_DIR, where in that layout there is no build.sh at
# all — so `source` failed instantly, the bound saw a process that terminated,
# and the assertion PASSED. Measured 2026-09-02 by restoring the pre-#218 string
# guard in both layouts: the flat one FAILS (the assertion works), the `base/`
# one PASSES against the very fork bomb it exists for.
#
# THE SUBJECT IS ASSERTED PRESENT FIRST, so "the file is not where I looked" can
# never again be reported as "the guard is correct" — which is the failure mode
# this whole batch of work is about.
if [[ ! -f "$ENGINE_DIR/build.sh" ]]; then
  fail "sourcing build.sh by absolute path returns instead of running the build — there is no build.sh under $ENGINE_DIR, so both assertions here would be vacuous"
  fail "  … while an EXECUTED build.sh still runs — same missing subject"
else
  # The real file, sourced by its own absolute path — the shape that recursed.
  if prov_absolute_exec_terminates "$ENGINE_DIR"; then
    pass "sourcing build.sh by absolute path returns instead of running the build"
  else
    fail "sourcing build.sh by absolute path did not return — the sourced-guard is comparing strings, so \$0 matching BASH_SOURCE[0] restarts the build inside ai_containers_config_digest"
  fi

  # AND THE GUARD IS NOT VACUOUS: it must still let an EXECUTED build.sh run. A
  # guard that returns early always would satisfy the assertion above and break
  # every build, so the negative case is asserted too: an executed build.sh must
  # get as far as `docker build` (bugs review TST-48). Any exit but 0 that
  # printed something was taken for that, and a guard of a bare `return 0`
  # passed: executed, build.sh dies on it with "can only `return' from a
  # function" and status 2, before any build.
  # WITH A DOCKER OF ITS OWN, first on PATH, which answers at once with a line
  # of its own: build.sh gets as far as `docker build`, and the host's real one,
  # run by four falsify workers at once on a CI runner, took it past a 20 s
  # bound (TST-47). So the bound times build.sh alone.
  mkdir -p "$TMP/guard-docker" && printf '#!/bin/sh\necho "stub docker: refused" >&2\nexit 1\n' > "$TMP/guard-docker/docker" \
    && chmod +x "$TMP/guard-docker/docker" \
    || { printf 'SCAFFOLD-FAILED: could not make the stub docker for the executed build.sh\n'; exit 1; }
  # ON A COPY OF WHAT BUILD.SH READS: the engine's readable top-level files,
  # but this machine's own config (sandbox.env, sandbox.local.env,
  # container.env), and its `*.d` and `migrations` directories, every link in
  # them copied as what it leads to (a custom.txt can lead out of the engine),
  # and the copy made writable. build.sh
  # writes the allowlists into its own directory before `docker build`, and
  # verify-on-host.sh's Phase 5 runs this suite on a read-only checkout, where
  # it stopped there (TST-48). Nothing else is copied: an untracked directory,
  # or a TMPDIR inside the checkout, could hold what cp cannot read or copy.
  ec="$TMP/engine-copy"
  mkdir -p "$ec" || { printf 'SCAFFOLD-FAILED: could not make the engine copy for the executed build.sh\n'; exit 1; }
  for f in "$ENGINE_DIR"/* "$ENGINE_DIR"/.[!.]*; do
    if [[ -f "$f" ]]; then
      [[ -r "$f" ]] || continue
      case "${f##*/}" in sandbox.env|sandbox.local.env|container.env) continue ;; esac
    elif [[ -d "$f" ]]; then
      case "${f##*/}" in *.d|migrations) ;; *) continue ;; esac
    else
      continue
    fi
    cp -R -L "$f" "$ec/" || { printf 'SCAFFOLD-FAILED: could not copy %s for the executed build.sh\n' "$f"; exit 1; }
  done
  chmod -R u+w "$ec" || { printf 'SCAFFOLD-FAILED: could not make the engine copy writable\n'; exit 1; }
  prov_exec_bounded "$ec" "$TMP/guard-docker" 60 "$TMP/exec-out"; rc=$?
  out="$(cat "$TMP/exec-out" 2>/dev/null)"
  if [[ "$rc" -ne 0 && "$rc" -ne 124 && "$out" == *"stub docker: refused"* ]]; then
    pass "  … while an EXECUTED build.sh still runs (the guard is not always-return)"
  elif [[ "$rc" -eq 124 ]]; then
    fail "  … while an EXECUTED build.sh still runs — it did not end within 60 s: a guard that recurses, or another hang"
  else
    fail "  … while an EXECUTED build.sh still runs — it never reached docker build, so the guard fires for execution too (rc=$rc): $(head -c 300 "$TMP/exec-out" 2>/dev/null)"
  fi
fi

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
