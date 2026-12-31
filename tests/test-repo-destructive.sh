#!/usr/bin/env bash
# tests/test-repo-destructive.sh — repo.sh's DESTRUCTIVE subcommands, exercised.
#
# repo.sh owns the operations that delete data shared by every project on the
# machine: `rm` removes a repo's base volume and its working copies, `reset`
# discards local state, `gc` collects orphans. Until this file, the hermetic
# suite ran exactly TWO of repo.sh's nineteen functions — `is_git_url` and
# `fmt_epoch` — because tests/test-repo-registry.sh sources it in a subshell
# deliberately arranged so dispatch never runs, which is the right call for a
# file that must not seed real Docker volumes (backlog F1).
#
# The consequence was that nothing anywhere asserted WHICH volumes `rm` deletes.
# A widened filter, a dropped guard, or an inverted confirmation check would
# have removed other repos' data with the whole suite green.
#
# HOW THIS IS SAFE. repo.sh is run as a REAL SUBPROCESS — dispatch included —
# against a fake `docker` on PATH that never contacts a daemon. Volumes are
# marker files in a temp directory; `docker volume rm` deletes a marker and, more
# importantly, APPENDS ITS ARGV TO A LOG. The assertions read that log, so what
# is being checked is the exact set of volumes repo.sh asked to destroy — not a
# side effect that happened to be survivable.
#
# HOME is redirected before repo.sh runs, so ~/.ai-containers/repos.conf is
# never read or written; the real registry is snapshotted and compared at the end.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/repo.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
REPO_SH="$ENGINE_DIR/repo.sh"

# p_realdir: an independently-derived physical path, for asserting against a
# mount that repo.sh resolved. See its use in setup_path_world below.
# shellcheck source=./portability.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/portability.sh"

REAL_HOME="$HOME"
REAL_REGISTRY="$HOME/.ai-containers/repos.conf"
REAL_REGISTRY_BEFORE=""
[[ -f "$REAL_REGISTRY" ]] && REAL_REGISTRY_BEFORE="$(cat "$REAL_REGISTRY")"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'export HOME="$REAL_HOME"; rm -rf "$TMP"' EXIT
# Spelled as `cd … && pwd` spells it, since repo.sh names its own folder that way
# and a TMPDIR can hold a `/./` (bugs review TST-51; test-parsers.sh has more on it).
_tmp_spelled="$(cd "$TMP" && pwd)" && [[ -n "$_tmp_spelled" ]] \
  || { printf 'SCAFFOLD-FAILED: cannot enter %s\n' "$TMP"; exit 1; }
TMP="$_tmp_spelled"
# SIGPIPE ignored, as GitHub's hosted runners start every step: a reader that
# stops early then shows as "write error: Broken pipe" in repo.sh's output here
# too, not only in CI (project.sh: `prj_roots()` has the story).
trap '' PIPE

# This HOME's id, which a launch labels each working copy with (ai-containers.owner,
# sandbox-common.sh: ai_containers_owner_id()), from one fixed key every world
# gets: gc removes only this home's copies by default, so the world's are.
OWN_KEY=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
mkdir -p "$TMP/keyhome/.ai-containers" && printf '%s\n' "$OWN_KEY" > "$TMP/keyhome/.ai-containers/project-id.key"
OWN_ID="$(HOME="$TMP/keyhome" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1 && ai_containers_owner_id' _ "$ENGINE_DIR")"
[[ "$OWN_ID" == sha256:* ]] || { printf 'SCAFFOLD-FAILED: no owner id (%s)\n' "$OWN_ID"; exit 1; }

# ── the fake docker ───────────────────────────────────────────────────────────
# Deliberately minimal, and deliberately RECORDING. `volume rm` is the whole
# subject of this file, so every invocation is logged before anything else
# happens — a fake that only simulated the effect could not tell "removed the
# right volume" from "removed nothing at all".
FAKE_BIN="$TMP/bin"; mkdir -p "$FAKE_BIN"
export VOLS="$TMP/volumes"
export DOCKER_LOG="$TMP/docker.log"
# One volume name per line = "a running container has it mounted". `gc --unused`
# is the only caller, and it is the only reason this fake knows `docker ps`.
export INUSE="$TMP/inuse.txt"
export TMP_LABELS="$TMP/.labels.tmp"
export DOCKER_MOUNTS="$REPO_DIR/tests/lib-docker-mounts.sh"
export FAKE_CLAIMS="$TMP/claims" FAKE_CLAIM="$REPO_DIR/tests/lib-fake-claim.sh"      # what stands for a claim on a base volume
cat > "$FAKE_BIN/docker" <<'FAKE'
#!/usr/bin/env bash
source "$FAKE_CLAIM"; fake_claim "$@"
source "$DOCKER_MOUNTS"; mounts_as_v "$@"; set -- "${MOUNTS_AS_V[@]}"
printf '%s\n' "$*" >> "$DOCKER_LOG"
case "$1 $2" in
  "info --format") [[ "$3" != '{{.ID}}' ]] || echo DAEMON; exit 0 ;;
  "volume inspect")
    fmt=""; name=""; prev=""
    for a in "${@:3}"; do
      if [[ "$prev" == "--format" ]]; then fmt="$a"
      elif [[ "$a" != "--format" ]]; then name="$a"; fi
      prev="$a"
    done
    [[ -f "$VOLS/$name" ]] || exit 1
    if [[ "$fmt" == *Labels* ]]; then
      key="$(printf '%s' "$fmt" | sed -n 's/.*index \.Labels \\*"\([^\\"]*\).*/\1/p')"
      val=""
      [[ -f "$VOLS/$name.labels" ]] && val="$(grep "^${key}=" "$VOLS/$name.labels" 2>/dev/null | head -1 | cut -d= -f2-)"
      printf '%s\n' "$val"; exit 0
    fi
    printf '%s\n' "$name"; exit 0 ;;
  "ps "*|"ps")
    # FAKE_PS_FAILS: docker cannot list the containers (review of REPO-34).
    # Asked first whether somebody copies from the base, which tests/test-repo-set-copies.sh holds.
    [[ -z "${FAKE_PS_FAILS:-}" || "$*" == *ai-containers.base-* ]] || exit 1
    v=""
    for a in "$@"; do case "$a" in volume=*) v="${a#volume=}" ;; id=*)
      # Asked by id after a failed inspect: FAKE_INSPECT_FAILS=gone, the
      # container has exited; =fails, it is still running; =psfails, docker
      # cannot list it.
      [[ "${FAKE_INSPECT_FAILS:-}" != psfails ]] || exit 1
      [[ "${FAKE_INSPECT_FAILS:-}" == gone ]] || printf '%s\n' "${a#id=}"; exit 0 ;; esac; done
    [[ -n "$v" ]] && grep -qx -- "$v" "$INUSE" 2>/dev/null && printf 'fake-container-id\n'
    exit 0 ;;
  "inspect fake-container-id"|"inspect --format"*)
    [[ -z "${FAKE_INSPECT_FAILS:-}" ]] || exit 1
    # The mount query of docker_volume_mounted_rw: RW for every volume listed in
    # $INUSE_RW, false for the rest of $INUSE.
    fmt="$3"; vol="${fmt#*eq .Name \"}"; vol="${vol%%\"*}"
    if grep -qx -- "$vol" "${INUSE_RW:-/dev/null}" 2>/dev/null; then printf 'true \n'
    elif grep -qx -- "$vol" "$INUSE" 2>/dev/null; then printf 'false \n'; fi
    exit 0 ;;
  "volume ls")
    substr=""; fmt=""; prev=""
    for a in "$@"; do
      case "$a" in name=*) substr="${a#name=}" ;; esac
      [[ "$prev" == --format ]] && fmt="$a"
      prev="$a"
    done
    # FAKE_LS_NO_FORMAT: a docker that prints names alone, whatever --format says,
    # as every other fake in the suite does (the label table's fallback).
    [[ -z "${FAKE_LS_NO_FORMAT:-}" ]] || fmt=""
    # FAKE_LS_FAILS: a listing that fails when asked for the label table.
    [[ -z "${FAKE_LS_FAILS:-}" || -z "$fmt" ]] || exit 1
    for f in "$VOLS"/*; do
      [[ -f "$f" ]] || continue
      b="$(basename "$f")"
      [[ "$b" == *.labels ]] && continue          # sidecar, not a volume
      [[ -z "$substr" || "$b" == *"$substr"* ]] || continue
      if [[ -z "$fmt" ]]; then printf '%s\n' "$b"; continue; fi
      # --format '{{.Name}}{{"\x1f"}}{{json (.Label "k")}}…': the name, then each
      # label as a JSON string (none in this world needs escaping).
      line="$b"; rest="$fmt"
      while [[ "$rest" == *'.Label "'* ]]; do
        rest="${rest#*.Label \"}"; key="${rest%%\"*}"; val=""
        [[ -f "$VOLS/$b.labels" ]] && val="$(grep "^${key}=" "$VOLS/$b.labels" 2>/dev/null | head -1 | cut -d= -f2-)"
        line+=$'\x1f'"\"$val\""
      done
      printf '%s\n' "$line"
    done
    exit 0 ;;
  "volume create")
    # FAKE_CREATE_FAILS: docker refuses to make the volume.
    [[ -z "${FAKE_CREATE_FAILS:-}" ]] || { printf 'Error response from daemon: create: no space left on device\n' >&2; exit 1; }
    name=""; : > "$TMP_LABELS"
    for a in "${@:3}"; do
      case "$a" in
        --label) ;;
        *=*) [[ "$prev_label" == "--label" ]] && printf '%s\n' "$a" >> "$TMP_LABELS" || name="$a" ;;
        *) [[ "$a" == --* ]] || name="$a" ;;
      esac
      prev_label="$a"
    done
    [[ -n "$name" ]] && { : > "$VOLS/$name"; cp "$TMP_LABELS" "$VOLS/$name.labels"; }
    exit 0 ;;
  "volume rm")
    for a in "${@:3}"; do
      [[ "$a" == --* ]] && continue
      # FAKE_RM_FAILS: docker refuses this one volume, as it does one a container
      # (a stopped one too) uses (REPO-25).
      if [[ -n "${FAKE_RM_FAILS:-}" && "$a" == "$FAKE_RM_FAILS" ]]; then
        printf 'Error response from daemon: remove %s: volume is in use\n' "$a" >&2; exit 1
      fi
      rm -f "$VOLS/$a"
    done
    exit 0 ;;
  "image inspect")
    # SEED_IMAGE_MISSING: the seed helper image is not on this machine — the
    # state a fresh checkout is in, and the only state in which any of
    # ensure_seed_image past its first `return` can run at all.
    # FAKE_BEFORE_BUILD: what happens on the host between that answer and the build.
    [[ -z "${SEED_IMAGE_MISSING:-}" || -z "${FAKE_BEFORE_BUILD:-}" ]] || bash -c "$FAKE_BEFORE_BUILD"
    # Once it was built it is there.
    [[ -z "${SEED_IMAGE_MISSING:-}" || -e "$VOLS.built" ]] || exit 1
    exit 0 ;;
esac
# `docker build` of the seed helper. SEED_BUILD_FAILS makes the build itself
# fail, which is the third of ensure_seed_image's three refusals and the only
# one that cannot be posed by arranging files.
if [[ "$1" == "build" ]]; then
  # What it was handed, while that is there: the folder, what is in it, and the file.
  if [[ -n "${BUILD_SEEN:-}" ]]; then
    { printf '%s\n' "${!#}"; ls -A "${!#}" | tr '\n' ' '; echo; while [[ "$1" != -f ]]; do shift; done; cat "$2"; } > "$BUILD_SEEN"
  fi
  [[ -z "${SEED_BUILD_STOPPED:-}" ]] || kill -TERM "$PPID"
  [[ -z "${SEED_BUILD_FAILS:-}" ]] || exit 1
  : > "$VOLS.built"; exit 0
fi
# `docker run` of the git helper. A fake that returned nothing would leave
# repo.sh with no PRIMARY record, sending every reset down the "no branch to
# reset onto" path — and the assertions in SLICE 2 would still pass, because
# they were written before there was a git half to miss. So the inspect call
# answers with a canned report, which exercises repo.sh's record parsing, its
# summary, and the threading of the primary branch into the reset call.
# What the helper does to a real repository is asserted in
# tests/test-repo-git-reset.sh, which runs it against real git.
if [[ "$1" == "run" ]]; then
  # What the git helper's container is handed as its script, while it is there: $HELPER_SEEN.
  if [[ -n "${HELPER_SEEN:-}" ]]; then
    for a in "$@"; do
      [[ "$a" != *:/repo-git-reset.sh:ro ]] || { printf '%s\n' "${a%:/repo-git-reset.sh:ro}"; cat "${a%:/repo-git-reset.sh:ro}"; } > "$HELPER_SEEN"
    done
  fi
  # FAKE_MEANWHILE: what happens on the host while a folder of the host is copied.
  # FAKE_SAME: the program inside could compare the folder, and it was the right one. FAKE_STOPPED: whoever
  # started this is told to end. FAKE_BEGAN: it had begun to copy. FAKE_COPY_STATUS: how the copying ends.
  if [[ "$*" == *:/src:ro* ]]; then
    [[ -z "${FAKE_MEANWHILE:-}" ]] || bash -c "$FAKE_MEANWHILE"
    for a in "$@"; do [[ -z "${FAKE_BEGAN:-}" || "$a" != *:/own ]] || : > "${a%:/own}/began"; done
    for a in "$@"; do [[ -z "${FAKE_SAME:-}" || "$a" != *:/own ]] || : > "${a%:/own}/same"; done
    [[ -z "${FAKE_STOPPED:-}" ]] || kill -TERM "$PPID"
    [[ -z "${FAKE_COPY_STATUS:-}" ]] || exit "$FAKE_COPY_STATUS"
  fi
  # HELPER_EXIT: the git helper's container exits with this status (137: OOM kill).
  [[ -z "${HELPER_EXIT:-}" || "$*" != *repo-git-reset.sh* ]] || exit "$HELPER_EXIT"
  # FAKE_CLONE_FAILS: the first clone of a seed fails (no network, a wrong key;
  # REPO-27).
  [[ -z "${FAKE_CLONE_FAILS:-}" || "$*" != *"git clone"* ]] || { printf 'fatal: Could not read from remote repository.\n' >&2; exit 128; }
  case "$*" in
    *"du -sh /v"*)
      # list --sizes: the size of the volume mounted at /v.
      printf '4.0K\n'
      exit 0 ;;
    *" /src/. /dst/"*)
      # FAKE_COPY_FAILS: a path repo's copy into its volume fails (a seed or a
      # sync, which both fall back to it).
      [[ -z "${FAKE_COPY_FAILS:-}" ]] || { printf 'cp: cannot create regular file: No space left on device\n' >&2; exit 1; }
      exit 0 ;;
    *" inspect /dst"*)
      # HELPER_INSPECT_FAILS: the helper did not run (git_helper_run refused, a
      # running container mounting the volume read-write, say): nothing on
      # stdout, an ERROR on stderr (REPO-22).
      [[ -z "${HELPER_INSPECT_FAILS:-}" ]] || { printf 'ERROR: volume is mounted read-write by a running container; stop it first.\n' >&2; exit 1; }
      # HELPER_STALE: the recorded remote could not be cloned (REPO-22).
      if [[ -n "${HELPER_STALE:-}" ]]; then
        printf 'STALE|ssh: Could not resolve hostname example.invalid\nBRANCH|main|?|current\nWORKTREE|?\nEND|inspect\n'
        exit 0
      fi
      # HELPER_NO_PRIMARY: the helper found no branch to reset onto — the remote
      # names no HEAD, main or master. repo.sh must leave that repo untouched,
      # its working copies included, and say it was not reset (REPO-22).
      [[ -n "${HELPER_NO_PRIMARY:-}" ]] || printf 'PRIMARY|main\n'
      # HELPER_MAIN_UNPUSHED: commits on the primary branch itself on no remote.
      printf 'BRANCH|main|%s|current\n' "${HELPER_MAIN_UNPUSHED:-0}"
      printf 'BRANCH|feat/unpushed|3|\n'
      printf 'BRANCH|fix/pushed|0|\n'
      # HELPER_UNKNOWN_COUNT: a count the helper could not make.
      [[ -z "${HELPER_UNKNOWN_COUNT:-}" ]] || printf 'BRANCH|odd/branch|?|\nBRANCH|empty/branch||\n'
      # HELPER_LOSSES: a stash and tags, as the helper reports them (REPO-8).
      [[ -z "${HELPER_LOSSES:-}" ]] || printf 'STASH|2\nTAG|v1|yes|yes\nTAG|onpushed|no|yes\nTAG|lonely|no|no\nTAG|murky|?|?\n'
      # HELPER_TAG_HALF: a tag the remote lacks, whose commit the helper could not
      # place: only one of the two answers unknown.
      [[ -z "${HELPER_TAG_HALF:-}" ]] || printf 'TAG|half|no|?\n'
      # HELPER_NESTED: git repositories inside the checkout (REPO-5).
      [[ -z "${HELPER_NESTED:-}" ]] || printf 'NESTED|vendor/lib/.git\nNESTED-MORE|3\n'
      # HELPER_DETACHED: a detached HEAD and its commits on no remote (REPO-21).
      [[ -z "${HELPER_DETACHED:-}" ]] || printf 'DETACHED|%s\n' "$HELPER_DETACHED"
      # HELPER_MODULES: submodule repositories in .git/modules (REPO-20).
      [[ -z "${HELPER_MODULES:-}" ]] || printf 'MODULE|sub\nMODULE-MORE|2\n'
      # HELPER_OTHER_REFS: refs outside branches and tags, and linked worktrees'
      # detached HEADs (REPO-33).
      [[ -z "${HELPER_OTHER_REFS:-}" ]] || printf 'REF|refs/notes/commits|1\nREF|refs/original/refs/heads/main|0\nREF|refs/wip/x|?\nREF-MORE|2\nWTHEAD|wt|2\nWTHEAD|wt2|0\nWTHEAD-MORE|3\n'
      # HELPER_MOVED: tags the remote has at another object (REPO-15).
      [[ -z "${HELPER_MOVED:-}" ]] || printf 'TAG|mvkept|moved|yes\nTAG|mvlost|moved|no\nTAG|mvmurky|moved|?\nTAG|retyped|same|yes\n'
      # HELPER_NO_END: the helper was cut short before its last record (REPO-16).
      [[ -n "${HELPER_NO_END:-}" ]] || printf 'END|inspect\n'
      exit 0 ;;
    *" pull /dst"*)
      # HELPER_PULL_FAIL_VOL: the helper refuses this one volume (REPO-24).
      [[ -z "${HELPER_PULL_FAIL_VOL:-}" || "$*" != *"$HELPER_PULL_FAIL_VOL:/dst"* ]] \
        || { printf 'repo-git-reset: the checkout has uncommitted changes; commit and push them, or use reset\n' >&2; exit 1; }
      # HELPER_PULL_WARN: sync kept the checkout but could not keep a tag.
      [[ -z "${HELPER_PULL_WARN:-}" ]] || printf 'WARN|could not keep tag release/1\n'
      # HELPER_PULL_NEW: a record type this repo.sh does not know (REPO-10).
      [[ -z "${HELPER_PULL_NEW:-}" ]] || printf 'SOMETHING-NEW|kept a thing\n'
      # HELPER_PULL_FAILS_LATE: a warning, then a failure (review of REPO-10).
      [[ -z "${HELPER_PULL_FAILS_LATE:-}" ]] || { printf 'WARN|could not keep branch odd\n'; exit 1; }
      printf 'AT|abc1234\n'
      exit 0 ;;
    *" reset /dst"*)
      # HELPER_RESET_FAILS: the git reset failed inside the seed container. The
      # opposite obligation to the one above — a destructive command that could
      # not do the work must never exit 0.
      [[ -z "${HELPER_RESET_FAILS:-}" ]] || exit 1
      # HELPER_RESET_FAIL_VOL: it fails for this one volume only (REPO-24).
      [[ -z "${HELPER_RESET_FAIL_VOL:-}" || "$*" != *"$HELPER_RESET_FAIL_VOL:/dst"* ]] || exit 1
      # HELPER_RESET_MAKES_COPY: a launch makes a working copy of docs while the
      # reset runs, after the summary listed the copies (review of GAP-36).
      # Its value is this home's owner id, which the copy is labelled with.
      if [[ -n "${HELPER_RESET_MAKES_COPY:-}" ]]; then
        : > "$VOLS/ai-containers-repo-docs--wc-late"
        printf 'ai-containers.repo=docs\nai-containers.launch-dir=/tmp/late\nai-containers.owner=%s\n' "$HELPER_RESET_MAKES_COPY" > "$VOLS/ai-containers-repo-docs--wc-late.labels"
      fi
      # The records repo.sh renders into prose. SOMETHING-NEW is deliberate: a
      # record type this version of repo.sh does not know must still reach the
      # user, because silence is the one thing a destructive command must never
      # report.
      printf 'DELETED|feat/unpushed\n'
      printf 'DELETED|fix/pushed\n'
      printf 'KEPT|stubborn|could not delete\n'
      printf 'WARN|chown failed\n'
      printf 'ON|main\n'
      printf 'AT|abc1234\n'
      printf 'DELETED-COUNT|2\n'
      printf 'SOMETHING-NEW|from a future helper\n'
      exit 0 ;;
  esac
fi
exit 0
FAKE
chmod +x "$FAKE_BIN/docker"
# First in the PATH from here to the end, not call by call: a case that forgot it once reached the real docker.
export PATH="$FAKE_BIN:$PATH"
[[ "$(command -v docker)" == "$FAKE_BIN/docker" ]] || { printf 'SCAFFOLD-FAILED: the fake docker is not the one that is found\n'; exit 1; }

# A machine that has never registered a repo: no volumes, no registry entries.
# Every "nothing to do" path in repo.sh is reached from here, and this is the
# state a fresh checkout is in — the one a provisioning script meets first.
setup_empty_world() {
  export HOME="$TMP/home"; rm -rf "$HOME"; mkdir -p "$HOME/.ai-containers"
  ( umask 077; printf '%s\n' "$OWN_KEY" > "$HOME/.ai-containers/project-id.key" )
  rm -rf "$VOLS"; mkdir -p "$VOLS"
  : > "$DOCKER_LOG"; : > "$INUSE"
  : > "$HOME/.ai-containers/repos.conf"
}

# ── a world: two repos, each with a working copy ──────────────────────────────
# `docs` is the SUBJECT. `docs-archive` is the BYSTANDER, and its name begins
# with the subject's — which is the shape a substring filter gets wrong.
setup_world() {
  rm -f "$VOLS.built"
  export HOME="$TMP/home"; rm -rf "$HOME"; mkdir -p "$HOME/.ai-containers"
  ( umask 077; printf '%s\n' "$OWN_KEY" > "$HOME/.ai-containers/project-id.key" )
  rm -rf "$VOLS"; mkdir -p "$VOLS"
  : > "$DOCKER_LOG"
  : > "$VOLS/ai-containers-repo-docs"
  : > "$VOLS/ai-containers-repo-docs--wc-projA"
  : > "$VOLS/ai-containers-repo-docs--wc-projB"
  : > "$VOLS/ai-containers-repo-docs-archive"
  : > "$VOLS/ai-containers-repo-docs-archive--wc-projA"
  : > "$VOLS/ai-containers-repo-cluster"
  : > "$INUSE"
  # Labels are what `gc` reads to report a working copy's repo and launch dir.
  # Base volumes carry their source URL, as repo_base_volume_create labels them;
  # the git helper fetches from that and nothing else.
  for b in docs docs-archive cluster; do
    printf 'ai-containers.repo=%s\nai-containers.type=git\nai-containers.source=git@x:%s.git\n' "$b" "$b" \
      > "$VOLS/ai-containers-repo-$b.labels"
  done
  for wc in docs--wc-projA docs--wc-projB docs-archive--wc-projA; do
    printf 'ai-containers.repo=%s\nai-containers.launch-dir=/tmp/%s\nai-containers.owner=%s\n' "${wc%%--wc-*}" "$wc" "$OWN_ID" \
      > "$VOLS/ai-containers-repo-$wc.labels"
  done
  {
    printf 'docs|git|git@x:docs.git|1700000000|1700000000|volume\n'
    printf 'docs-archive|git|git@x:docs-archive.git|1700000000|1700000000|volume\n'
    printf 'cluster|git|git@x:cluster.git|1700000000|1700000000|volume\n'
    # A bind-backend repo: no volume anywhere, and its source is a REAL host
    # directory this test creates, so "did it touch host files" is observable.
    printf 'localsrc|path|%s|1700000000|1700000000|bind\n' "$TMP/hostsrc"
  } > "$HOME/.ai-containers/repos.conf"
  rm -rf "$TMP/hostsrc"; mkdir -p "$TMP/hostsrc"
  printf 'uncommitted work\n' > "$TMP/hostsrc/DIRTY"
}

run_repo() {   # <args…> — repo.sh as a real subprocess; sets RC, OUT, ERR
  OUT="$TMP/out.txt"; ERR="$TMP/err.txt"
  bash "$REPO_SH" "$@" >"$OUT" 2>"$ERR" </dev/null
  RC=$?
}

# The `docker run` argv, one invocation per line, for grepping mount flags. Up here, before its first
# use: called before it was defined, it printed nothing, and three checks that nothing ran held for that.
runs() { sed -n 's/^run //p' "$DOCKER_LOG"; }

# What repo.sh asked docker to destroy, one per line, sorted IN BYTE ORDER: the
# expected strings below are written that way, and a bare `sort` follows
# LC_COLLATE. Under glibc's en_US.UTF-8 punctuation is ignored at the first
# level, so `docs-archive--wc` sorts before `docs--wc` and every gc assertion
# failed on a typical Linux desktop while CI (C.UTF-8) stayed green (TST-1).
removed() { sed -n 's/^volume rm //p' "$DOCKER_LOG" | tr ' ' '\n' | grep -v '^--' | LC_ALL=C sort | tr '\n' '|'; }

# ── 1. It refuses non-interactively without --yes, and destroys nothing ───────
# stdin is /dev/null, so `[[ -t 0 ]]` is false — the shape a script or a CI job
# has. The refusal is worth little on its own; the assertion that matters is
# that NOTHING was removed, because a guard that prints and continues looks
# identical in the log.
setup_world
run_repo rm docs
check "rm without --yes is refused non-interactively (rc=1)" "1" "$RC"
grep -q 'refusing to remove non-interactively' "$ERR" \
  && pass "  … saying why, by name" \
  || fail "  … saying why, by name (got: $(tr '\n' ' ' < "$ERR"))"
check "  … and NOTHING was removed" "" "$(removed)"
[[ -f "$VOLS/ai-containers-repo-docs" ]] \
  && pass "  … the base volume is still there" \
  || fail "  … the base volume is still there"

# ── 2. With --yes it removes the base volume and that repo's working copies ───
setup_world
run_repo rm docs --yes
check "rm --yes exits 0" "0" "$RC"
check "rm --yes removes the base volume and BOTH of its working copies" \
  "ai-containers-repo-docs|ai-containers-repo-docs--wc-projA|ai-containers-repo-docs--wc-projB|" \
  "$(removed)"

# ── 3. THE BLAST RADIUS. A bystander whose name STARTS WITH the subject's ─────
# `docker volume ls --filter name=X` is a SUBSTRING match, so the working-copy
# filter must be anchored by the `--wc-` suffix or `docs` takes `docs-archive`
# with it. Asserted as an explicit absence, because case 2's expected set would
# also pass if the bystander had merely been removed first.
if [[ -f "$VOLS/ai-containers-repo-docs-archive" ]]; then
  pass "another repo's base volume is left alone"
else
  fail "another repo's base volume was REMOVED — 'rm docs' destroyed docs-archive"
fi
if [[ -f "$VOLS/ai-containers-repo-docs-archive--wc-projA" ]]; then
  pass "  … and so is its working copy"
else
  fail "  … and so is its working copy — the --wc- filter is not scoped to the named repo"
fi
if [[ -f "$VOLS/ai-containers-repo-cluster" ]]; then
  pass "  … and an unrelated repo is untouched"
else
  fail "  … and an unrelated repo is untouched"
fi

# ── 4. The registry entry goes, and ONLY that entry ───────────────────────────
check "rm --yes removes the registry entry" "" \
  "$(grep -c '^docs|' "$HOME/.ai-containers/repos.conf" 2>/dev/null | grep -v '^0$')"
check "  … and leaves the other two" "2" \
  "$(grep -cE '^(docs-archive|cluster)\|' "$HOME/.ai-containers/repos.conf" 2>/dev/null)"

# ── 4b. PRJ-5: discovery decides by exact prefix and by label, not a regex ────
# Docker's `name=` filter is an unanchored regex. A repo registered as
# `docs--wc-ui` (names allowed `--`) has a base volume that matched `docs`'s
# working-copy filter, so `rm docs`, `reset docs` and `gc` deleted it; and under
# REPO_VOLUME_PREFIX=prj, `myprj-repo-*` matched too (bugs review PRJ-5).
setup_world
: > "$VOLS/ai-containers-repo-docs--wc-ui"
printf 'ai-containers.repo=docs--wc-ui\nai-containers.type=git\nai-containers.source=git@x:ui.git\n' > "$VOLS/ai-containers-repo-docs--wc-ui.labels"
run_repo rm docs --yes
[[ -f "$VOLS/ai-containers-repo-docs--wc-ui" ]] && pass "rm docs leaves a repo whose name begins docs--wc- alone" \
  || fail "rm docs removed the base volume of repo docs--wc-ui ($(removed))"
setup_world
: > "$VOLS/ai-containers-repo-docs--wc-ui"
printf 'ai-containers.repo=docs--wc-ui\nai-containers.type=git\n' > "$VOLS/ai-containers-repo-docs--wc-ui.labels"
# --all here and below: without it gc keeps every volume with no owner label
# whatever it takes it for, and these ask what it takes a volume for.
run_repo gc --all --yes
[[ -f "$VOLS/ai-containers-repo-docs--wc-ui" ]] && pass "gc does not take a base volume for a working copy" \
  || fail "gc removed the base volume of repo docs--wc-ui ($(removed))"
# …nor an UNLABELLED one, from before labels, when the registry has that repo
# (REPO-12): the name alone reads as docs' working copy ui. An unlabelled copy
# of a repo the registry does not name that way is still a working copy.
setup_world
: > "$VOLS/ai-containers-repo-docs--wc-ui"
printf 'docs--wc-ui|git|git@x:docs--wc-ui.git|1700000000|1700000000|volume\n' >> "$HOME/.ai-containers/repos.conf"
rm -f "$VOLS"/ai-containers-repo-docs--wc-projA.labels
run_repo gc --all --yes   # --all: unlabelled copies are kept without it, and this is about which volume is a copy
[[ -f "$VOLS/ai-containers-repo-docs--wc-ui" && ! -f "$VOLS/ai-containers-repo-docs--wc-projA" ]] \
  && pass "gc leaves an unlabelled base volume the registry names, and still collects an unlabelled working copy" \
  || fail "gc and unlabelled volumes (removed: $(removed))"
# …and so does every command that collects ONE repo's working copies: rm, reset
# and gc --repo of docs deleted docs--wc-ui's base (review of REPO-12).
for cmd in "rm docs --yes" "reset docs --yes" "gc --repo docs --all --yes"; do
  setup_world
  : > "$VOLS/ai-containers-repo-docs--wc-ui"
  printf 'docs--wc-ui|git|git@x:docs--wc-ui.git|1700000000|1700000000|volume\n' >> "$HOME/.ai-containers/repos.conf"
  # shellcheck disable=SC2086  # the command's words, split on purpose
  run_repo $cmd
  # reset keeps every unlabelled copy (GAP-36), so for it the base must not even
  # be listed as one of docs' copies (review of the GAP-36 fix).
  [[ -f "$VOLS/ai-containers-repo-docs--wc-ui" ]] && { [[ "$cmd" != reset* ]] || ! grep -qF 'working copy ai-containers-repo-docs--wc-ui (' "$OUT"; } \
    && pass "  … $cmd leaves the legacy repo's base" \
    || fail "$cmd removed, or listed as docs' copy, docs--wc-ui's base (removed: $(removed))"
done
# A legacy repo's own unlabelled working copy is its, not docs': the registered
# repo with the longest base prefix owns it.
setup_world
: > "$VOLS/ai-containers-repo-docs--wc-ui"; : > "$VOLS/ai-containers-repo-docs--wc-ui--wc-x_12345678"
printf 'docs--wc-ui|git|git@x:docs--wc-ui.git|1700000000|1700000000|volume\n' >> "$HOME/.ai-containers/repos.conf"
run_repo gc --repo docs --all --yes
docs_kept="$([[ -f "$VOLS/ai-containers-repo-docs--wc-ui--wc-x_12345678" ]] && echo yes || echo no)"
run_repo gc --repo docs--wc-ui --all --yes   # its copy is unlabelled
[[ "$docs_kept" == yes && ! -f "$VOLS/ai-containers-repo-docs--wc-ui--wc-x_12345678" && -f "$VOLS/ai-containers-repo-docs--wc-ui" ]] \
  && pass "an unlabelled copy of a legacy repo is that repo's, not docs'" \
  || fail "the legacy repo's own copy (kept by gc --repo docs: $docs_kept; removed: $(removed))"
setup_world
: > "$VOLS/myprj-repo-lib--wc-t"; printf 'ai-containers.repo=lib\n' > "$VOLS/myprj-repo-lib--wc-t.labels"
: > "$VOLS/prj-repo-lib--wc-t"; printf 'ai-containers.repo=lib\n' > "$VOLS/prj-repo-lib--wc-t.labels"
REPO_VOLUME_PREFIX=prj run_repo gc --all --yes   # both copies unlabelled: --all
[[ -f "$VOLS/myprj-repo-lib--wc-t" && ! -f "$VOLS/prj-repo-lib--wc-t" ]] \
  && pass "gc under one prefix removes only that prefix's working copies" \
  || fail "gc crossed prefixes ($(removed))"
# A base volume under a nested prefix (prjx-repo-team-repo-x, labelled x) is
# neither prjx's base volume of x nor a working copy of anything: skipped, never
# taken for a working copy and deleted (review of batch 4, finding 1).
setup_world
: > "$VOLS/prjx-repo-team-repo-x"; printf 'ai-containers.repo=x\nai-containers.type=git\n' > "$VOLS/prjx-repo-team-repo-x.labels"
REPO_VOLUME_PREFIX=prjx run_repo gc --all --yes
[[ -f "$VOLS/prjx-repo-team-repo-x" ]] && pass "gc never takes a volume it cannot classify for a working copy" \
  || fail "gc removed a base volume under a nested prefix ($(removed))"
# REPO-11: a base volume is found by name, and under a nested prefix two repos'
# names collide; `rm` and `reset` refuse a volume labelled for another repo.
# Simulated by relabelling docs's base volume: what matters is the label.
setup_world
printf 'ai-containers.repo=other\nai-containers.type=git\nai-containers.source=git@x:other.git\n' > "$VOLS/ai-containers-repo-docs.labels"
run_repo rm docs --yes
[[ "$RC" != 0 && -f "$VOLS/ai-containers-repo-docs" ]] && grep -q 'labelled for repo "other"' "$ERR" \
  && ! grep -q '^volume rm' "$DOCKER_LOG" && grep -qF './repo.sh gc --repo docs' "$ERR" \
  && pass "rm refuses a base volume labelled for another repo, removes nothing, and names gc for its own copies" \
  || fail "rm acted on another repo's volume (rc=$RC; removed: $(removed); $(tr '\n' ' ' < "$ERR"))"
setup_world
printf 'ai-containers.repo=other\nai-containers.type=git\nai-containers.source=git@x:other.git\n' > "$VOLS/ai-containers-repo-docs.labels"
run_repo reset docs --yes
[[ -f "$VOLS/ai-containers-repo-docs" ]] && ! grep -q '^volume rm' "$DOCKER_LOG" \
  && ! grep -q -- '/repo-git-reset.sh' "$DOCKER_LOG" && grep -q "labelled for repo" "$OUT" "$ERR" \
  && pass "reset leaves a base volume labelled for another repo untouched, its working copies too" \
  || fail "reset acted on another repo's volume (rc=$RC; removed: $(removed); helper: $(grep -c -- '/repo-git-reset.sh' "$DOCKER_LOG"))"
# REPO-28: a repo left untouched was not reset, so the run says so and exits
# non-zero; it ended "OK: reset complete." with status 0, REPO-22's message.
[[ "$RC" != 0 ]] && grep -qF 'not reset: docs' "$ERR" && ! grep -qF 'OK: reset complete' "$OUT" \
  && pass "REPO-28: reset of a git repo on another repo's volume names it as not reset and exits non-zero" \
  || fail "REPO-28: reset of a git repo on another repo's volume names it as not reset and exits non-zero (rc=$RC; $(tail -1 "$OUT"); $(tail -1 "$ERR"))"
# sync too: a git repo's pull and a path repo's rsync --delete would act on
# another repo's volume (review of the REPO-11 fix).
setup_world
printf 'ai-containers.repo=other\nai-containers.type=git\nai-containers.source=git@x:other.git\n' > "$VOLS/ai-containers-repo-docs.labels"
run_repo sync docs
! grep -q -- '/repo-git-reset.sh' "$DOCKER_LOG" && ! grep -q 'ai-containers-repo-docs:' "$DOCKER_LOG" && grep -q 'labelled for repo "other"' "$ERR" \
  && pass "sync leaves a git repo's base volume labelled for another repo untouched" \
  || fail "sync acted on another repo's volume (helper: $(grep -c -- '/repo-git-reset.sh' "$DOCKER_LOG"); $(tr '\n' ' ' < "$ERR"))"
[[ "$RC" != 0 ]] && grep -qF 'not synced: docs' "$ERR" \
  && pass "REPO-28: sync of a git repo on another repo's volume names it as not synced and exits non-zero" \
  || fail "REPO-28: sync of a git repo on another repo's volume names it as not synced and exits non-zero (rc=$RC; $(tail -1 "$ERR"))"
setup_world
printf 'ai-containers.repo=other\nai-containers.type=path\n' > "$VOLS/ai-containers-repo-docs.labels"
sed -i.bak 's#^docs|git|git@x:docs.git|#docs|path|'"$TMP"'/hostsrc|#' "$HOME/.ai-containers/repos.conf" && rm -f "$HOME/.ai-containers/repos.conf.bak"
run_repo sync docs
! grep -q 'ai-containers-repo-docs:' "$DOCKER_LOG" && grep -q 'labelled for repo "other"' "$ERR" \
  && pass "sync does not rsync a path repo into a volume labelled for another repo" \
  || fail "sync mirrored into another repo's volume ($(grep 'ai-containers-repo-docs:' "$DOCKER_LOG" | head -1))"
[[ "$RC" != 0 ]] && grep -qF 'not synced: docs' "$ERR" \
  && pass "REPO-28: sync of a path repo on another repo's volume names it as not synced and exits non-zero" \
  || fail "REPO-28: sync of a path repo on another repo's volume names it as not synced and exits non-zero (rc=$RC; $(tail -1 "$ERR"))"
run_repo reset docs --yes
grep -q "labelled for repo 'other' — will be left untouched" "$OUT" && ! grep -q 'docs: re-mirrored' "$OUT" \
  && ! grep -q 'ai-containers-repo-docs:' "$DOCKER_LOG" \
  && pass "reset's summary says a path repo on another repo's volume is left untouched, and it is" \
  || fail "reset's summary for a path repo on another repo's volume ($(grep 'docs' "$OUT" | head -2 | tr '\n' ' '))"
[[ "$RC" != 0 ]] && grep -qF 'not reset: docs' "$ERR" && ! grep -qF 'OK: reset complete' "$OUT" \
  && pass "REPO-28: reset of a path repo on another repo's volume names it as not reset and exits non-zero" \
  || fail "REPO-28: reset of a path repo on another repo's volume names it as not reset and exits non-zero (rc=$RC; $(tail -1 "$OUT"); $(tail -1 "$ERR"))"
# REPO-30: a registry that cannot be read cannot say whether a name is taken
# or which repos there are, and its write fails once volumes have changed:
# add, rm, sync and reset refuse it before they touch a volume. Root reads a
# mode-000 file, so another user is needed.
if [[ "$(id -u)" != 0 ]]; then
  for r30_cmd in 'add newrepo git@x:newrepo.git' 'rm docs --yes' 'sync docs' 'sync --all' 'reset docs --yes' 'reset --all --yes'; do
    setup_world
    r30_before="$(cat "$HOME/.ai-containers/repos.conf")"
    chmod 000 "$HOME/.ai-containers/repos.conf"
    # shellcheck disable=SC2086 # word-split on purpose: the command's arguments
    run_repo $r30_cmd
    chmod 644 "$HOME/.ai-containers/repos.conf"
    [[ "$RC" != 0 ]] && grep -q 'cannot read' "$ERR" && ! grep -qE '^volume (create|rm)' "$DOCKER_LOG" \
      && ! grep -q -- '/repo-git-reset.sh' "$DOCKER_LOG" && [[ "$(cat "$HOME/.ai-containers/repos.conf")" == "$r30_before" ]] \
      && pass "REPO-30: '$r30_cmd' refuses an unreadable registry before it changes a volume, and leaves the registry as it was" \
      || fail "REPO-30: '$r30_cmd' refuses an unreadable registry before it changes a volume (rc=$RC; $(grep -cE '^volume (create|rm)' "$DOCKER_LOG") volume create/rm; $(tr '\n' ' ' < "$ERR" | cut -c1-160))"
  done
  # A typed name is judged first, as add and rm judge it: a bad one is named
  # as such, not as a registry that cannot be read (review of the fix).
  for r30_cmd in 'sync Bad!' 'reset Bad! --yes'; do
    setup_world
    chmod 000 "$HOME/.ai-containers/repos.conf"
    # shellcheck disable=SC2086 # word-split on purpose: the command's arguments
    run_repo $r30_cmd
    chmod 644 "$HOME/.ai-containers/repos.conf"
    [[ "$RC" != 0 ]] && grep -q "Invalid repo name 'Bad!'" "$ERR" && ! grep -q 'cannot read' "$ERR" \
      && pass "REPO-30: '$r30_cmd' names the bad name before the unreadable registry" \
      || fail "REPO-30: '$r30_cmd' names the bad name before the unreadable registry (rc=$RC; $(tr '\n' ' ' < "$ERR" | cut -c1-160))"
  done
else
  printf 'SKIP: REPO-30 needs a user that cannot read a mode-000 file; root can\n'
fi
# The other SKIP, a name the registry does not hold, is reached only by `--all`
# (a typed name is checked first), so it is called directly, with repo.sh
# sourced as project.sh sources it: not synced or reset is non-zero there too.
for r28_fn in sync_one reset_one; do
  (
    export PATH="$FAKE_BIN:$PATH"
    # shellcheck disable=SC1090
    source "$REPO_SH" </dev/null
    set +e
    "$r28_fn" nosuch >/dev/null 2>"$TMP/err28.txt" </dev/null; echo "$?" > "$TMP/rc28.txt"
  )
  r28_rc="$(cat "$TMP/rc28.txt" 2>/dev/null)"
  [[ -n "$r28_rc" && "$r28_rc" != 0 ]] && grep -q 'SKIP nosuch: not registered' "$TMP/err28.txt" \
    && pass "REPO-28: $r28_fn of a name the registry does not hold says so and returns non-zero" \
    || fail "REPO-28: $r28_fn of a name the registry does not hold says so and returns non-zero (rc=$r28_rc; $(tr '\n' ' ' < "$TMP/err28.txt"))"
done
# The real collision: under REPO_VOLUME_PREFIX=prjx, `team-repo-x` names the
# base volume of repo x of prefix prjx-repo-team. rm names that prefix.
setup_world
: > "$VOLS/prjx-repo-team-repo-x"; printf 'ai-containers.repo=x\nai-containers.type=git\n' > "$VOLS/prjx-repo-team-repo-x.labels"
REPO_VOLUME_PREFIX=prjx run_repo rm team-repo-x --yes
[[ "$RC" != 0 && -f "$VOLS/prjx-repo-team-repo-x" ]] && grep -q 'REPO_VOLUME_PREFIX=prjx-repo-team' "$ERR" \
  && pass "rm refuses the colliding name and names the prefix the volume belongs to" \
  || fail "rm under a nested prefix (rc=$RC; removed: $(removed); $(tr '\n' ' ' < "$ERR"))"
# add over that name refuses, as before, and no longer tells the user to remove
# what is another repo's volume.
REPO_VOLUME_PREFIX=prjx run_repo add team-repo-x git@x:t.git
[[ "$RC" != 0 && -f "$VOLS/prjx-repo-team-repo-x" ]] && grep -q "labelled for repo 'x'" "$ERR" && ! grep -q 'docker volume rm' "$ERR" \
  && pass "add over a colliding name says the volume is another repo's, not stray" \
  || fail "add's message over another repo's volume ($(tr '\n' ' ' < "$ERR"))"
# An unlabelled volume (made before labels) names no owner: removed as before.
setup_world
rm -f "$VOLS/ai-containers-repo-docs.labels"
run_repo rm docs --yes
[[ "$RC" == 0 && ! -f "$VOLS/ai-containers-repo-docs" ]] \
  && pass "rm still removes an unlabelled legacy base volume" \
  || fail "rm refused an unlabelled base volume (rc=$RC; $(tr '\n' ' ' < "$ERR"))"
# A new name with `--` could be the very name of another repo's working copy.
setup_world
run_repo add app--wc-x "$TMP/hostsrc"
[[ "$RC" != 0 ]] && grep -q -- '--' "$ERR" && pass "add refuses a repo name containing --" \
  || fail "add accepted app--wc-x (rc=$RC; $(tr '\n' ' ' < "$ERR"))"

# ── 4c. REPO-7: the git helper's container is bounded in more than memory ─────
# Memory only left swap (which --memory alone lets double it), processes and an
# unvalidated REPO_HELPER_MEMORY; an OOM kill gave only the generic failure.
setup_world
run_repo sync docs
helper_run="$(grep -- '/repo-git-reset.sh' "$DOCKER_LOG" | head -1)"
[[ "$helper_run" == *"--memory 4g"* && "$helper_run" == *"--memory-swap 4g"* && "$helper_run" == *"--pids-limit"* ]] \
  && pass "the git helper runs with --memory, --memory-swap and --pids-limit" \
  || fail "the git helper's limits: $helper_run"
setup_world
REPO_HELPER_MEMORY='4g --privileged' run_repo sync docs
[[ "$RC" != 0 ]] && ! grep -q -- '/repo-git-reset.sh' "$DOCKER_LOG" && grep -q 'REPO_HELPER_MEMORY' "$ERR" \
  && pass "a REPO_HELPER_MEMORY that is not a size is refused before docker runs" \
  || fail "REPO_HELPER_MEMORY not validated (rc=$RC; $(tr '\n' ' ' < "$ERR"))"
setup_world
HELPER_EXIT=137 run_repo sync docs
grep -qi 'memory' "$ERR" && pass "an OOM-killed helper (exit 137) is reported as one" \
  || fail "exit 137 not explained ($(tr '\n' ' ' < "$ERR"))"

# ── 4d. The helper is not mounted by the path of this folder ─────────────────
# Docker looks at a path later than repo.sh, and Docker Desktop shows what a link there once led to until it
# is restarted: the script of somebody else's folder ran as root with ~/.ssh and the network.
seeds_left() { compgen -G "$HOME/.ai-containers/.seed-*" || true; }
for how in 0 1 137; do
  setup_world; rm -f "$TMP/helper-seen"
  HELPER_SEEN="$TMP/helper-seen" HELPER_EXIT="${how#0}" run_repo sync docs
  { IFS= read -r seen; cmp -s - "$ENGINE_DIR/repo-git-reset.sh"; same=$?; } < "$TMP/helper-seen"
  [[ "$seen" == "$(p_realdir "$HOME/.ai-containers")"/.seed-*/repo-git-reset.sh && "$same" == 0 ]] \
    && pass "the git helper is a copy in a folder of this run's own (it ends with $how)" || fail "the git helper is a copy in a folder of this run's own (it ends with $how): $seen, cmp $same"
  check "  … which is gone in the end" "" "$(seeds_left)"
done
# An engine in which something else is in the helper's place.
mkdir "$TMP/odd-engine"; cp -R "$ENGINE_DIR"/*.sh "$ENGINE_DIR/tools.d" "$ENGINE_DIR/Dockerfile.seed" "$TMP/odd-engine/"
rm "$TMP/odd-engine/repo-git-reset.sh"; ln -s "$ENGINE_DIR/repo-git-reset.sh" "$TMP/odd-engine/repo-git-reset.sh"
setup_world
REPO_SH="$TMP/odd-engine/repo.sh" run_repo sync docs
[[ "$RC" != 0 ]] && ! grep -q -- '/repo-git-reset.sh:ro' "$DOCKER_LOG" && grep -qF "cannot be taken. $TMP/odd-engine/repo-git-reset.sh: it has to be a file of its own there, no link." "$ERR" \
  && pass "a link in the helper's place: it is not run, and that is said" || fail "a link in the helper's place: it is not run, and that is said (rc=$RC; $(tr '\n' ' ' < "$ERR"))"
check "  … and nothing stays" "" "$(seeds_left)"
# One with a NUL in it, behind which bash and most viewers show nothing.
rm "$TMP/odd-engine/repo-git-reset.sh"; { cat "$ENGINE_DIR/repo-git-reset.sh"; printf '\0echo more\n'; } > "$TMP/odd-engine/repo-git-reset.sh"
setup_world
REPO_SH="$TMP/odd-engine/repo.sh" run_repo sync docs
[[ "$RC" != 0 && -z "$(runs)" ]] && grep -qF "cannot be taken. $TMP/odd-engine/repo-git-reset.sh: it has a NUL in it" "$ERR" \
  && pass "a helper with a NUL in it: the same" || fail "a helper with a NUL in it: the same (rc=$RC; $(runs); $(tr '\n' ' ' < "$ERR"))"
# Where it cannot be had, that is a failure: nothing was brought up to date.
mkdir -p "$TMP/no-seed"; printf '#!/usr/bin/env bash\n[[ "$*" != */.seed-* ]] || exit 1\nexec "%s" "$@"\n' "$(command -v mkdir)" > "$TMP/no-seed/mkdir"; chmod +x "$TMP/no-seed/mkdir"
setup_world; PATH="$TMP/no-seed:$PATH" run_repo sync docs
[[ "$RC" == 1 && -z "$(runs)" ]] && grep -qF "ERROR: nothing can be written to $HOME/.ai-containers." "$ERR" \
  && pass "no folder for it: nothing runs, and the run ends as one that failed" || fail "no folder for it: nothing runs, and the run ends as one that failed (rc=$RC; $(runs); $(tr '\n' ' ' < "$ERR"))"
setup_world; mv "$HOME" "$TMP/ho:me"$'\r'"x"; HOME="$TMP/ho:me"$'\r'"x" run_repo sync docs; rm -rf "$TMP/ho:me"$'\r'"x"
[[ "$RC" == 1 && -z "$(runs)" ]] && grep -q "ERROR: The helper .* cannot be bound into the container" "$ERR" \
  && pass "a home folder whose name docker cannot be handed: the same" || fail "a home folder whose name docker cannot be handed: the same (rc=$RC; $(runs); $(tr '\n' ' ' < "$ERR"))"

# ── 5. An unregistered name with no volume removes nothing ────────────────────
setup_world
run_repo rm no-such-repo --yes
check "rm on an unknown repo exits 0" "0" "$RC"
grep -q 'Nothing to remove' "$OUT" \
  && pass "  … and says there was nothing to remove" \
  || fail "  … and says there was nothing to remove (got: $(tr '\n' ' ' < "$OUT"))"
check "  … having removed nothing" "" "$(removed)"

# ── 6. An invalid name is refused BEFORE any docker call ─────────────────────
# validate_repo_name runs first; if it did not, a name with a slash or a glob
# would reach `docker volume ls --filter` and could match anything.
setup_world
run_repo rm '../../etc' --yes
[[ "$RC" -ne 0 ]] \
  && pass "rm refuses an invalid repo name (rc=$RC)" \
  || fail "rm accepted '../../etc' (rc=$RC)"
check "  … before issuing a single docker command" "" "$(cat "$DOCKER_LOG")"

# ── 7. `rm` with no name at all is a usage error, not a wildcard ─────────────
setup_world
run_repo rm
[[ "$RC" -ne 0 ]] \
  && pass "rm with no name is refused (rc=$RC)" \
  || fail "rm with no name was accepted (rc=$RC)"
check "  … and removed nothing" "" "$(removed)"

# ═════════════════════════════════════════════════════════════════════════════
# SLICE 2 — `reset` and `gc`, the other two subcommands that delete data.
# ═════════════════════════════════════════════════════════════════════════════
#
# `reset` and `rm` destroy different things and the difference is the point:
# `rm` takes the base volume away, `reset` puts the base volume BACK to a clean
# state and removes only the working copies. A reset that removed the base would
# still look like success — the repo would simply be re-seeded on next use — so
# "the base volume survived" is asserted explicitly rather than inferred.

# ── 8. reset refuses non-interactively without --yes, and destroys nothing ────
setup_world
run_repo reset docs
check "reset without --yes is refused non-interactively (rc=1)" "1" "$RC"
grep -q 'refusing to reset non-interactively' "$ERR" \
  && pass "  … saying why, by name" \
  || fail "  … saying why, by name (got: $(tr '\n' ' ' < "$ERR"))"
check "  … and NOTHING was removed" "" "$(removed)"

# ── 8b. reset RUNS the git helper, and hands it what the summary promised ─────
#
# The three assertions below are what stands between "reset removed the working
# copies" — which was the whole of this file's reset coverage — and "reset
# actually reset the checkout". Without them the git half could be deleted
# entirely and SLICE 2 would stay green.
setup_world
run_repo reset docs --yes
check "reset --yes exits 0 (git helper path)" "0" "$RC"

if grep -q -- 'repo-git-reset.sh:/repo-git-reset.sh:ro' "$DOCKER_LOG"; then
  pass "reset mounts the git helper into the seed container, read-only"
else
  fail "reset mounts the git helper into the seed container, read-only
$(grep '^run ' "$DOCKER_LOG" | head -3)"
fi

if grep -q -- ' inspect /dst' "$DOCKER_LOG"; then
  pass "reset inspects BEFORE destroying — that pass is also the fetch"
else
  fail "reset inspects before destroying
$(grep '^run ' "$DOCKER_LOG" | head -3)"
fi

# The fake reports PRIMARY|main, so "main" is the name the summary showed and
# therefore the name reset must be handed. A reset that re-derived its own
# target could differ from what the user approved.
if grep -qE -- " reset /dst main [0-9]+:[0-9]+" "$DOCKER_LOG"; then
  pass "the primary branch from the inspection is the one reset is given"
else
  fail "the primary branch from the inspection is the one reset is given
$(grep '^run ' "$DOCKER_LOG" | head -3)"
fi

# ── 8b'. the helper fetches only from the URL repo.sh recorded, and never while
# an agent has the volume mounted read-write (it could rewrite the .git between
# the helper's check and git reading it) — review of batch 2, F6 follow-up.
if grep -qF -- '-e AI_REPO_URL=git@x:docs.git' "$DOCKER_LOG"; then
  pass "the git helper is handed the volume's recorded source URL"
else
  fail "the git helper is not handed the recorded URL (log: $(grep -F repo-git-reset "$DOCKER_LOG" | head -1))"
fi
setup_world
export INUSE_RW="$TMP/inuse-rw.txt"
printf 'ai-containers-repo-docs\n' > "$INUSE"; printf 'ai-containers-repo-docs\n' > "$INUSE_RW"
run_repo reset docs --yes
if grep -qF 'is mounted read-write by a running container' "$ERR" && ! grep -qF 'repo-git-reset.sh:/repo-git-reset.sh:ro' "$DOCKER_LOG"; then
  pass "reset runs no git on a volume a running container mounts read-write"
else
  fail "reset ran git on a read-write-mounted volume (stderr: $(tr '\n' ' ' < "$ERR"))"
fi
: > "$INUSE_RW"
# … nor where docker cannot list the containers that mount it: a failed listing
# read as "none" (review of the REPO-34 fix).
setup_world
FAKE_PS_FAILS=1 run_repo reset docs --yes
if [[ "$RC" != 0 ]] && grep -qF 'docker could not say whether a running container mounts volume ai-containers-repo-docs' "$ERR" \
   && ! grep -qF 'repo-git-reset.sh:/repo-git-reset.sh:ro' "$DOCKER_LOG"; then
  pass "  … nor where docker cannot list the containers that mount it"
else
  fail "reset with a failing docker ps (rc=$RC; stderr: $(tr '\n' ' ' < "$ERR"))"
fi
# … and sync of a git repo refuses the same way: the refusal read as success
# would report the repo synced with nothing pulled.
setup_world
FAKE_PS_FAILS=1 run_repo sync docs
if [[ "$RC" != 0 ]] && grep -qF 'docker could not say whether a running container mounts volume ai-containers-repo-docs' "$ERR" \
   && ! grep -qF 'OK: docs synced' "$OUT" && ! grep -qF 'repo-git-reset.sh:/repo-git-reset.sh:ro' "$DOCKER_LOG"; then
  pass "  … and sync of a git repo refuses the same way"
else
  fail "sync of a git repo with a failing docker ps (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); stderr: $(tr '\n' ' ' < "$ERR"))"
fi
run_repo reset docs --yes
if ! grep -qF 'is mounted read-write' "$ERR" && grep -qF 'repo-git-reset.sh:/repo-git-reset.sh:ro' "$DOCKER_LOG"; then
  pass "… but a read-only mount does not stop it"
else
  fail "a read-only mount stopped reset (stderr: $(tr '\n' ' ' < "$ERR"))"
fi
unset INUSE_RW; setup_world

# ── 8b''. a count the helper could not make is never read as "pushed" ─────────
setup_world
HELPER_UNKNOWN_COUNT=1 run_repo reset docs --yes
if grep -qF 'DELETE odd/branch — unpushed count unknown' "$OUT" "$ERR" && ! grep -qF 'DELETE odd/branch — pushed' "$OUT" "$ERR" \
   && grep -qF 'DELETE empty/branch — unpushed count unknown' "$OUT" "$ERR"; then
  pass "an unknown unpushed count is flagged as possible unpushed work, not as pushed"
else
  fail "unknown count rendered as pushed (out: $(cat "$OUT" "$ERR" | grep odd | tr '\n' ' '))"
fi
setup_world

# ── 8c. the summary names the branches, and marks the ones carrying work ──────
#
# Printed on BOTH paths, not only before the prompt: the hermetic tier has no
# tty and can never reach the prompt, so a summary printed only there would be
# unassertable — and under --yes the user would get no record of what went.
if grep -q 'DELETE feat/unpushed — 3 commit(s) not on any remote' "$OUT"; then
  pass "the summary names a branch that will be deleted, with its unpushed count"
else
  fail "the summary names a branch that will be deleted, with its unpushed count
$(cat "$OUT")"
fi
if grep -q 'DELETE fix/pushed — pushed' "$OUT"; then
  pass "… and distinguishes one that is fully pushed"
else
  fail "… and distinguishes one that is fully pushed
$(cat "$OUT")"
fi
if grep -q "switches to 'main'" "$OUT"; then
  pass "… and says which branch the checkout will end up on"
else
  fail "… and says which branch the checkout will end up on
$(cat "$OUT")"
fi
if grep -q 'hold work that is on no remote' "$OUT"; then
  pass "unpushed work raises an explicit warning above the confirmation"
else
  fail "unpushed work raises an explicit warning above the confirmation
$(cat "$OUT")"
fi
# The primary branch itself must never be in the deletion list.
if ! grep -q 'DELETE main' "$OUT"; then
  pass "the primary branch is never listed for deletion"
else
  fail "the primary branch is never listed for deletion
$(cat "$OUT")"
fi

# ── 8d. the helper's records are rendered as prose, not leaked ────────────────
#
# The helper speaks records so that tests can read them; a person should not
# have to. Unrendered they arrive as `DELETED|throwaway` / `AT|3500160`, which
# reads like debug output leaking through — observed on a real macOS run.
setup_world
run_repo reset docs --yes
if grep -q '^  removed branch feat/unpushed$' "$OUT" && grep -q '^  removed branch fix/pushed$' "$OUT"; then
  pass "each deleted branch is named in prose"
else
  fail "each deleted branch is named in prose
$(cat "$OUT")"
fi
if grep -q '^  now on main at abc1234$' "$OUT"; then
  pass "the final state is one readable line"
else
  fail "the final state is one readable line
$(cat "$OUT")"
fi
if ! grep -qE '^(DELETED|ON|AT|DELETED-COUNT)\|' "$OUT"; then
  pass "no raw record reaches the terminal"
else
  fail "no raw record reaches the terminal
$(grep -E '^[A-Z-]+\|' "$OUT")"
fi
# A record repo.sh does not recognise must still be shown. Dropping the unknown
# ones would be the tidier-looking loop and the one that hides a future helper's
# output entirely.
if grep -q 'SOMETHING-NEW|from a future helper' "$OUT"; then
  pass "an unrecognised record is passed through verbatim, not swallowed"
else
  fail "an unrecognised record is passed through verbatim, not swallowed
$(cat "$OUT")"
fi
# Trouble goes to stderr, where it is not lost in a successful run's output.
if grep -q 'kept branch stubborn' "$ERR" && grep -q 'chown failed' "$ERR"; then
  pass "a branch that could not be deleted, and a failed chown, go to stderr"
else
  fail "a branch that could not be deleted, and a failed chown, go to stderr
$(cat "$ERR")"
fi

# ── 9. reset --yes removes the working copies and KEEPS the base volume ───────
setup_world
run_repo reset docs --yes
check "reset --yes exits 0" "0" "$RC"
check "reset --yes removes that repo's working copies" \
  "ai-containers-repo-docs--wc-projA|ai-containers-repo-docs--wc-projB|" \
  "$(removed)"
[[ -f "$VOLS/ai-containers-repo-docs" ]] \
  && pass "  … and the BASE volume survives — reset is not rm" \
  || fail "  … and the BASE volume survives — reset is not rm: the base volume was removed"

# ── 10. THE BLAST RADIUS, again, on the other subcommand ──────────────────────
[[ -f "$VOLS/ai-containers-repo-docs-archive--wc-projA" ]] \
  && pass "reset leaves another repo's working copy alone" \
  || fail "reset leaves another repo's working copy alone — 'reset docs' reached docs-archive"

# ── 11. A bind-backend repo is not touched AT ALL ─────────────────────────────
# A bind-backend repo has no volume: the container mounts the host path directly,
# so "reset it to a clean state" is not this script's to do, and `reset_one`
# returns early saying so and printing the git commands to do it by hand.
#
# Drop that early return and it treats the repo as volume-backed: it SEEDS A
# VOLUME from the host path and reports "reset to a clean state". Nothing is
# deleted — which is exactly why this needs an assertion. The user is told the
# repo they are about to run against was reset, while the thing that was reset
# is a volume no container will mount. The `DIRTY` file below is a control, not
# the guard: it must survive either way, and asserting it is how this file says
# that out loud rather than leaving a reader to assume the worse story.
setup_world
run_repo reset localsrc --yes
check "reset on a bind-backend repo exits 0" "0" "$RC"
check "  … removing no volumes" "" "$(removed)"
[[ -f "$TMP/hostsrc/DIRTY" ]] \
  && pass "  … and leaving the host source untouched" \
  || fail "  … and leaving the host source untouched — reset reached the host source, which nothing in this path should ever write to"
grep -q 'not touching host files' "$OUT" \
  && pass "  … and saying so, with the command to do it by hand" \
  || fail "  … and saying so (got: $(tr '\n' ' ' < "$OUT"))"
# What to read before git runs there: the settings that git goes by, wherever they are. A
# linked worktree and a submodule have a file in the place of .git, and a folder in a
# repository has none.
says_settings() {   # <what> <the file, empty for none>
  local got; got="$(grep -oE 'with no git(: cat -v .*)?$' "$OUT")"
  check "  … and what to read first: $1" "with no git${2:+: cat -v $2}" "$got"
}
says_settings "no repository, so no file" ""
b_at() {   # <folder>: reset, with the repository localsrc there
  setup_world; rm -rf "$TMP/hostsrc"
  sed -i.bak "s#^localsrc|path|[^|]*|#localsrc|path|$1|#" "$HOME/.ai-containers/repos.conf" && rm -f "$HOME/.ai-containers/repos.conf.bak"
  run_repo reset localsrc --yes
}
b_real="$(cd "$TMP" && pwd -P)/b-src"; b_g=(git -c user.email=t@example.invalid -c user.name=t -c protocol.file.allow=always)
"${b_g[@]}" init -q "$b_real/main" && "${b_g[@]}" -C "$b_real/main" commit -q --allow-empty -m one && mkdir "$b_real/main/below" \
  && "${b_g[@]}" -C "$b_real/main" worktree add -q "$b_real/linked" && "${b_g[@]}" init -q "$b_real/sub" \
  && "${b_g[@]}" -C "$b_real/sub" commit -q --allow-empty -m one && "${b_g[@]}" -C "$b_real/main" submodule --quiet add "$b_real/sub" lib >/dev/null 2>&1 \
  || fail "SCAFFOLD: a repository with a linked worktree and a submodule"
b_at "$b_real/main"; says_settings "a repository" "$b_real/main/.git/config"
b_at "$b_real/linked"; says_settings "a linked worktree" "$b_real/main/.git/config"
b_at "$b_real/main/lib"; says_settings "a submodule" "$b_real/main/.git/modules/lib/config"
b_at "$b_real/main/below"; says_settings "a folder in a repository" "$b_real/main/.git/config"
rm -f "$b_real/linked/.git"; mkfifo "$b_real/linked/.git"
b_at "$b_real/linked"; says_settings "a pipe in the place of .git" ""
rm -f "$b_real/linked/.git"; printf '%s\n' "$b_real/main/.git" > "$b_real/linked/.git"
b_at "$b_real/linked"; says_settings "a .git that names a folder, but not as git writes it" ""
mkdir -p "$b_real/bare/.git"
b_at "$b_real/bare"; says_settings "a .git without settings" ""
rm -rf "${b_real:?}"

# ── 12. reset refuses what it cannot scope ───────────────────────────────────
setup_world
run_repo reset no-such-repo --yes
[[ "$RC" -ne 0 ]] && pass "reset on an unregistered repo is refused (rc=$RC)" \
                 || fail "reset accepted an unregistered repo (rc=$RC)"
check "  … removing nothing" "" "$(removed)"
setup_world; run_repo reset docs --all --yes
[[ "$RC" -ne 0 ]] && pass "reset with BOTH a name and --all is refused (rc=$RC)" \
                 || fail "reset accepted a name and --all together (rc=$RC)"
check "  … removing nothing" "" "$(removed)"
setup_world; run_repo reset --yes
[[ "$RC" -ne 0 ]] && pass "reset with neither a name nor --all is refused (rc=$RC)" \
                 || fail "reset with no target was accepted (rc=$RC)"
check "  … removing nothing" "" "$(removed)"
setup_world; run_repo reset docs --nonsense --yes
[[ "$RC" -ne 0 ]] && pass "reset rejects an unknown flag (rc=$RC)" \
                 || fail "reset accepted an unknown flag (rc=$RC)"
check "  … removing nothing" "" "$(removed)"

# ── 13. gc refuses non-interactively without --yes ───────────────────────────
setup_world
run_repo gc
check "gc without --yes is refused non-interactively (rc=1)" "1" "$RC"
# THE MESSAGE, and it is not decoration. rc=1 and "nothing removed" are BOTH
# produced by the failure this assertion exists to catch: invert `[[ -t 0 ]]`
# and gc takes the interactive branch instead, where `read -r -p` meets EOF on
# /dev/null, the reply is empty, `[[ "" == "yes" ]]` is false, and it aborts —
# same status, same untouched volumes, a completely different code path. Only
# the wording tells them apart. `rm` has carried this assertion since slice 1,
# which is exactly why its guard's mutants die and gc's did not.
grep -q 'refusing to remove non-interactively' "$ERR" \
  && pass "  … saying why, by name — not by aborting an interactive prompt nobody answered" \
  || fail "  … saying why, by name (got: $(tr '\n' ' ' < "$ERR"))"
check "  … and NOTHING was removed" "" "$(removed)"

# ── 14. gc --yes removes EVERY working copy and NO base volume ───────────────
# The scope is the danger here: gc with no --repo is repo-wide by design, so the
# assertion that matters is the one about what it must NOT touch.
setup_world
run_repo gc --yes
check "gc --yes exits 0" "0" "$RC"
check "gc --yes removes every working copy, across all repos" \
  "ai-containers-repo-docs--wc-projA|ai-containers-repo-docs--wc-projB|ai-containers-repo-docs-archive--wc-projA|" \
  "$(removed)"
for base in ai-containers-repo-docs ai-containers-repo-docs-archive ai-containers-repo-cluster; do
  [[ -f "$VOLS/$base" ]] \
    && pass "  … and never a base volume ($base)" \
    || fail "  … and never a base volume — gc removed $base, which holds the repo itself"
done

# ── 15. gc --repo scopes to that repo, and the prefix bystander survives ─────
setup_world
run_repo gc --repo docs --yes
check "gc --repo docs removes only that repo's working copies" \
  "ai-containers-repo-docs--wc-projA|ai-containers-repo-docs--wc-projB|" \
  "$(removed)"
[[ -f "$VOLS/ai-containers-repo-docs-archive--wc-projA" ]] \
  && pass "  … and docs-archive's working copy survives the substring filter" \
  || fail "  … and docs-archive's working copy survives the substring filter — gc --repo docs took it"

# ── 16. gc --unused keeps a copy a running container is using ────────────────
setup_world
printf 'ai-containers-repo-docs--wc-projA\n' > "$INUSE"
run_repo gc --unused --yes
check "gc --unused keeps the in-use copy and removes the rest" \
  "ai-containers-repo-docs--wc-projB|ai-containers-repo-docs-archive--wc-projA|" \
  "$(removed)"
grep -q 'in use — kept' "$OUT" \
  && pass "  … and says which one it kept, and why" \
  || fail "  … and says which one it kept, and why (got: $(tr '\n' ' ' < "$OUT"))"
# THE CONTROL: without --unused the same in-use copy IS removed, so the case
# above cannot pass merely because something else spared it.
setup_world
printf 'ai-containers-repo-docs--wc-projA\n' > "$INUSE"
run_repo gc --yes
case "$(removed)" in
  *ai-containers-repo-docs--wc-projA*) pass "  … control: without --unused, an in-use copy is still removed" ;;
  *) fail "  … control: without --unused, an in-use copy is still removed — got: $(removed)" ;;
esac

# ── 16b. gc keeps another home's working copies unless --all ─────────────────
# One docker daemon can serve several homes (Docker Desktop's, by every WSL
# distro, where one user name gives the same launch paths), and a launch labels
# each copy with the home that made it (ai-containers.owner, sandbox-common.sh:
# ai_containers_owner_id()). gc removed every copy, another home's unpushed work
# included. An unlabelled copy, made before the label, says nothing about whose
# it is, and may be another home's: kept too unless --all.
owner_world() {   # projA: this home's; projB: another home's; docs-archive's: unlabelled
  setup_world
  printf 'ai-containers.repo=docs\nai-containers.launch-dir=/tmp/docs--wc-projB\nai-containers.owner=sha256:%064d\n' 0 \
    > "$VOLS/ai-containers-repo-docs--wc-projB.labels"
  printf 'ai-containers.repo=docs-archive\nai-containers.launch-dir=/tmp/docs-archive--wc-projA\n' \
    > "$VOLS/ai-containers-repo-docs-archive--wc-projA.labels"
}
owner_world
run_repo gc --yes
check "gc --yes removes this home's copies, and keeps another home's and unlabelled ones" \
  "ai-containers-repo-docs--wc-projA|" "$(removed)"
grep -qE "^  no +ai-containers-repo-docs--wc-projB +docs +another +/tmp/docs--wc-projB  \[another home's — kept; --all removes it\]$" "$OUT" \
  && grep -qE "^  no +ai-containers-repo-docs-archive--wc-projA +docs-archive +unlabelled +/tmp/docs-archive--wc-projA  \[no owner label — kept; --all removes it\]$" "$OUT" \
  && pass "  … saying which ones it kept, whose they are, and how to remove them" \
  || fail "  … saying which ones it kept (got: $(tr '\n' '|' < "$OUT"))"
grep -qE "^  no +ai-containers-repo-docs--wc-projA +docs +this home +/tmp/docs--wc-projA$" "$OUT" \
  && pass "  … naming this home's copy as such" \
  || fail "  … naming this home's copy (got: $(tr '\n' '|' < "$OUT"))"
owner_world
run_repo gc --all --yes
check "gc --all --yes removes another home's copies too" \
  "ai-containers-repo-docs--wc-projA|ai-containers-repo-docs--wc-projB|ai-containers-repo-docs-archive--wc-projA|" "$(removed)"
owner_world
run_repo gc --repo docs --yes
check "gc --repo docs keeps another home's copy of docs" "ai-containers-repo-docs--wc-projA|" "$(removed)"
# No key in this HOME yet: no copy can carry its id, so a labelled one is
# another home's; and asking whose a copy is makes no key.
owner_world
rm -f "$HOME/.ai-containers/project-id.key"
run_repo gc --yes
check "gc with no key here keeps every copy: none can be this home's" \
  "" "$(removed)"
[[ ! -e "$HOME/.ai-containers/project-id.key" ]] \
  && pass "  … and makes no key by asking" \
  || fail "  … and makes no key by asking — gc wrote $HOME/.ai-containers/project-id.key"
# list --copies says whose each copy is, and what "another" means for gc.
owner_world
run_repo list --copies
grep -qE "^no +ai-containers-repo-docs--wc-projA +docs +- +this home +/tmp/docs--wc-projA$" "$OUT" \
  && grep -qE "^no +ai-containers-repo-docs--wc-projB +docs +- +another +/tmp/docs--wc-projB$" "$OUT" \
  && grep -qE "^no +ai-containers-repo-docs-archive--wc-projA +docs-archive +- +unlabelled +/tmp/docs-archive--wc-projA$" "$OUT" \
  && pass "list --copies names each copy's owner: this home, another, unlabelled" \
  || fail "list --copies names each copy's owner (got: $(tr '\n' '|' < "$OUT"))"
grep -qF "its launch directory is a path there, not here. ./repo.sh gc keeps it unless given --all." "$OUT" \
  && grep -qF "another home's. ./repo.sh gc keeps it unless given --all." "$OUT" \
  && pass "  … and says that gc keeps another home's copy and an unlabelled one unless --all" \
  || fail "  … and says that gc keeps another home's copy and an unlabelled one unless --all (got: $(tr '\n' '|' < "$OUT"))"
setup_world
run_repo list --copies
! grep -qF 'another home' "$OUT" && ! grep -qF '"unlabelled":' "$OUT" \
  && pass "  … notes it leaves out where every copy is this home's" \
  || fail "  … notes it leaves out where every copy is this home's (got: $(tr '\n' '|' < "$OUT"))"

# ── 16c. what a label holds is printed with its control bytes replaced ───────
# A volume's labels are whatever made it wrote (sandbox-common.sh: _ac_term()).
setup_world
# gc prints a copy on one of three rows: to remove (projA, this home's), kept
# for its owner (projB, unlabelled), kept in use (docs-archive's, with --unused).
printf 'ai-containers.repo=docs\nai-containers.launch-dir=/tmp/x\033[2Jy\nai-containers.owner=%s\n' "$OWN_ID" > "$VOLS/ai-containers-repo-docs--wc-projA.labels"
printf 'ai-containers.repo=docs\nai-containers.launch-dir=/tmp/z\033[2Jw\n' > "$VOLS/ai-containers-repo-docs--wc-projB.labels"
printf 'ai-containers.repo=docs-archive\nai-containers.launch-dir=/tmp/u\033[2Jv\nai-containers.owner=%s\n' "$OWN_ID" > "$VOLS/ai-containers-repo-docs-archive--wc-projA.labels"
printf 'ai-containers-repo-docs-archive--wc-projA\n' > "$INUSE"
printf 'ai-containers.repo=cluster\nai-containers.type=git\nai-containers.source=git@x:\033]0;t\007c.git\n' > "$VOLS/ai-containers-repo-cluster.labels"
run_repo list --copies; lc="$(cat "$OUT")"
run_repo gc --unused; gco="$(cat "$OUT")"
run_repo list; lo="$(cat "$OUT")"
if [[ "$lc$gco$lo" != *$'\033'* && "$lc$gco$lo" != *$'\007'* && "$lc" == *'/tmp/x?[2Jy'* && "$lo" == *'git@x:?]0;t?c.git'* \
      && "$gco" == *'/tmp/x?[2Jy'* && "$gco" == *'/tmp/z?[2Jw'* && "$gco" == *'/tmp/u?[2Jv'* ]]; then
  pass "list --copies, gc (each of its rows) and list print a label's control bytes as '?'"
else
  fail "list --copies, gc (each of its rows) and list print a label's control bytes as '?' (got: $(printf '%s' "$lc$gco$lo" | od -c | grep -m2 '033\|007' | tr -s ' '))"
fi
setup_world
printf 'ai-containers.repo=ot\033[2Jher\nai-containers.type=git\n' > "$VOLS/ai-containers-repo-docs.labels"
run_repo rm docs --yes
[[ "$RC" == 1 ]] && ! grep -q $'\033' "$ERR" && grep -qF 'labelled for repo "ot?[2Jher"' "$ERR" \
  && pass "  … and rm's refusal of a volume labelled for another repo" \
  || fail "  … and rm's refusal of a volume labelled for another repo (rc=$RC; $(od -c "$ERR" | grep -m1 033 | tr -s ' '))"
run_repo reset docs
[[ "$(cat "$OUT" "$ERR")" != *$'\033'* ]] && grep -qF "labelled for repo 'ot?[2Jher' — will be left untouched" "$OUT" \
  && pass "  … and reset's summary of it" \
  || fail "  … and reset's summary of it (got: $(cat "$OUT" "$ERR" | od -c | grep -m1 033 | tr -s ' '))"
# list's NAME column: a registry line written before reindex checked names, or
# by hand. And reindex, which writes labels into that registry, one line per
# repo split at '|': a volume docker can name (uppercase, '_', '.') that is no
# repo name, or a source holding '|', is left out.
setup_world
printf 'ev\033[2Jil|git|git@x:e.git|1700000000|1700000000|volume\n' >> "$HOME/.ai-containers/repos.conf"
run_repo list
[[ "$(cat "$OUT")" != *$'\033'* ]] && grep -qE '^ev\?\[2Jil ' "$OUT" \
  && pass "  … and list's NAME column, for a registry line holding one" \
  || fail "  … and list's NAME column (got: $(od -c "$OUT" | grep -m1 033 | tr -s ' '))"
setup_world
: > "$VOLS/ai-containers-repo-Ev_il"
printf 'ai-containers.repo=Ev_il\nai-containers.type=git\nai-containers.source=git@x:e.git\n' > "$VOLS/ai-containers-repo-Ev_il.labels"
: > "$VOLS/ai-containers-repo-pipe"
printf 'ai-containers.repo=pipe\nai-containers.type=git\nai-containers.source=git@x:a|b.git\n' > "$VOLS/ai-containers-repo-pipe.labels"
reg_before="$(cat "$HOME/.ai-containers/repos.conf")"
run_repo reindex
reg_after="$(cat "$HOME/.ai-containers/repos.conf")"
[[ "$RC" == 0 && "$reg_after" != *Ev_il* && "$reg_after" != *'a|b'* ]] \
  && grep -qF 'skip Ev_il: volume "ai-containers-repo-Ev_il" is labelled with a repo name, type or source the registry cannot hold' "$ERR" \
  && grep -qF 'skip pipe: volume "ai-containers-repo-pipe" is labelled with a repo name, type or source the registry cannot hold' "$ERR" \
  && grep -q '^docs|git|git@x:docs.git|' "$HOME/.ai-containers/repos.conf" \
  && pass "reindex leaves out a volume whose labels the registry cannot hold, saying so, and indexes the rest" \
  || fail "reindex and labels the registry cannot hold (rc=$RC; err: $(tr '\n' '|' < "$ERR"); registry changed: $([[ "$reg_before" == "$reg_after" ]] && echo no || echo yes))"

# REPO-36: a bind-backend entry (a checkout on this machine) whose name a
# labelled volume also has — another home's, on a daemon several share — was
# replaced by the volume's labels, and REPOS mounted that volume, while reindex
# said bind entries were left as they are. It is kept, and the volume named.
setup_world
printf 'app|path|%s|1700000000|1700000000|bind\n' "$TMP/hostsrc" >> "$HOME/.ai-containers/repos.conf"
: > "$VOLS/ai-containers-repo-app"
printf 'ai-containers.repo=app\nai-containers.type=git\nai-containers.source=git@elsewhere:other/app.git\n' > "$VOLS/ai-containers-repo-app.labels"
run_repo reindex
grep -qx "app|path|$TMP/hostsrc|1700000000|1700000000|bind" "$HOME/.ai-containers/repos.conf" \
  && ! grep -qF 'git@elsewhere' "$HOME/.ai-containers/repos.conf" \
  && grep -qF 'skip app: a bind-backend entry (a checkout on this machine) has the name of volume "ai-containers-repo-app"' "$ERR" \
  && grep -qF "may be another home's" "$ERR" \
  && grep -qF 'indexed docs (git)' "$OUT" && grep -qF 'OK: reindex complete (3 volume-backed repo(s))' "$OUT" \
  && pass "reindex keeps a bind-backend entry whose name a volume has, and names the volume (REPO-36)" \
  || fail "reindex and a bind-backend entry (rc=$RC; out: $(tr '\n' '|' < "$OUT"); err: $(tr '\n' '|' < "$ERR"); registry: $(tr '\n' '|' < "$HOME/.ai-containers/repos.conf"))"

# ── 17. gc refuses what it cannot scope ──────────────────────────────────────
setup_world
run_repo gc --repo '../../etc' --yes
[[ "$RC" -ne 0 ]] && pass "gc rejects an invalid --repo name (rc=$RC)" \
                 || fail "gc accepted '../../etc' as --repo (rc=$RC)"
check "  … before issuing a single docker command" "" "$(cat "$DOCKER_LOG")"
setup_world; run_repo gc --repo
[[ "$RC" -ne 0 ]] && pass "gc rejects --repo with no name (rc=$RC)" \
                 || fail "gc accepted a bare --repo (rc=$RC)"
setup_world; run_repo gc --nonsense --yes
[[ "$RC" -ne 0 ]] && pass "gc rejects an unknown flag (rc=$RC)" \
                 || fail "gc accepted an unknown flag (rc=$RC)"
check "  … removing nothing" "" "$(removed)"

# ═════════════════════════════════════════════════════════════════════════════
# SLICE 3 — `add`, `sync`, `reindex`. Nothing here deletes, but the seeding
# helpers mount HOST paths and the host's PRIVATE KEYS into a container, and the
# mount MODE is the only thing standing between "read the source" and "write to
# it". That is argv, and argv is what this file already records.
# ═════════════════════════════════════════════════════════════════════════════

# `runs | grep -q …` is a producer piped into grep -q, which under `pipefail`
# can report the opposite of what it observed (backlog F34, enforced over every
# tracked script by tests/test-grep-q-pipelines.sh). A herestring has no pipe.
run_has() { grep -q -- "$1" <<< "$(runs)"; }

# ── 18. Seeding from a host path mounts the SOURCE READ-ONLY ─────────────────
# `-v <real>:/src:ro`. Drop the `:ro` and the seed helper — running as root —
# can write back into the developer's working tree through the bind. Nothing
# in the container ever needs to.
#
# REPO_BACKEND=volume is required, not incidental: on Linux `auto` resolves a
# path source to the `bind` backend, which seeds nothing and would make every
# assertion here vacuous.
setup_world
mkdir -p "$TMP/newsrc"
REPO_BACKEND=volume run_repo add fresh "$TMP/newsrc"
check "add <path> exits 0" "0" "$RC"
if run_has "-v $(cd "$TMP/newsrc" && pwd -P):/src:ro"; then
  pass "add: the host source is mounted READ-ONLY into the seed helper"
else
  fail "add: the host source is NOT mounted read-only — the seed helper runs as root and could write back into the developer's tree: $(runs | head -1)"
fi
if run_has "-v ai-containers-repo-fresh:/dst"; then
  pass "  … and the destination volume is mounted writable at /dst"
else
  fail "  … and the destination volume is mounted writable at /dst: $(runs | head -1)"
fi

# ── 19. Seeding from a git URL mounts the HOST'S PRIVATE KEYS read-only ──────
# `-v $HOME/.ssh:/root/.ssh-host:ro`. This is the developer's actual SSH
# identity. The helper copies it to a writable location inside the container on
# purpose (accept-new has to record); the HOST side must never be writable.
# Bound only where it exists (repo.sh: seed_binds_check()), so the fixture has one.
setup_world; mkdir -p "$HOME/.ssh"
run_repo add gitrepo 'git@example.com:acme/thing.git'
check "add <git-url> exits 0" "0" "$RC"
if run_has "-v $HOME/.ssh:/root/.ssh-host:ro"; then
  pass "add: the host ~/.ssh is mounted READ-ONLY into the clone helper"
else
  fail "add: the host ~/.ssh is NOT mounted read-only — the clone helper runs as root over the developer's private keys: $(runs | head -1)"
fi

# ── 20. The chown honours SANDBOX_UID/SANDBOX_GID ────────────────────────────
# repo.sh hardcoded `id -u`/`id -g` once, which broke the documented override
# and left seeded volumes owned by the wrong UID — the agent then hit permission
# errors inside the container with nothing here to say why.
setup_world
mkdir -p "$TMP/newsrc"
REPO_BACKEND=volume SANDBOX_UID=4242 SANDBOX_GID=4343 run_repo add fresh "$TMP/newsrc"
if run_has '4242:4343'; then
  pass "add: the seeded volume is chowned to SANDBOX_UID:SANDBOX_GID, not to id -u"
else
  fail "add: the chown ignored SANDBOX_UID/SANDBOX_GID — seeded volumes end up owned by the wrong UID: $(runs | head -1)"
fi

# ── 21. add refuses everything it cannot safely do ───────────────────────────
setup_world
run_repo add docs "$TMP/newsrc"
[[ "$RC" -ne 0 ]] && pass "add refuses a name that is already registered (rc=$RC)"                  || fail "add re-registered an existing repo (rc=$RC)"
grep -q 'already registered' "$ERR"   && pass "  … pointing at sync and rm instead"   || fail "  … pointing at sync and rm instead (got: $(tr '\n' ' ' < "$ERR"))"

setup_world
: > "$VOLS/ai-containers-repo-stray"
REPO_BACKEND=volume run_repo add stray "$TMP/newsrc"
[[ "$RC" -ne 0 ]] && pass "add refuses when a STRAY volume exists but nothing is registered (rc=$RC)"                  || fail "add seeded over a stray volume (rc=$RC)"
grep -q 'Remove the stray volume first' "$ERR"   && pass "  … naming the volume and how to remove it"   || fail "  … naming the volume and how to remove it (got: $(tr '\n' ' ' < "$ERR"))"
[[ -f "$VOLS/ai-containers-repo-stray" ]]   && pass "  … and leaving that volume alone"   || fail "  … and leaving that volume alone — add DELETED a volume it refused to use"

setup_world
run_repo add '../../etc' "$TMP/newsrc"
[[ "$RC" -ne 0 ]] && pass "add refuses an invalid repo name (rc=$RC)"                  || fail "add accepted '../../etc' (rc=$RC)"
check "  … before issuing a single docker command" "" "$(cat "$DOCKER_LOG")"

setup_world
REPO_BACKEND=volume run_repo add fresh "$TMP/no-such-directory"
[[ "$RC" -ne 0 ]] && pass "add refuses a path source that does not exist (rc=$RC)"                  || fail "add accepted a non-existent path source (rc=$RC)"
check "  … before issuing a single docker command" "" "$(cat "$DOCKER_LOG")"

setup_world; run_repo add onlyname
[[ "$RC" -ne 0 ]] && pass "add with no source is a usage error (rc=$RC)"                  || fail "add with no source was accepted (rc=$RC)"

# ── 22. sync mounts the source read-only too, and skips what it must ─────────
setup_world; mkdir -p "$HOME/.ssh"
run_repo sync docs
check "sync <git repo> exits 0" "0" "$RC"
if run_has "-v $HOME/.ssh:/root/.ssh-host:ro"; then
  pass "sync: the host ~/.ssh is mounted READ-ONLY into the pull helper"
else
  fail "sync: the host ~/.ssh is NOT mounted read-only: $(runs | head -1)"
fi
check "  … and no volume is removed by a sync" "" "$(removed)"
HELPER_PULL_WARN=1 run_repo sync docs
grep -q 'WARNING: could not keep tag release/1' "$ERR" && pass "  … and a ref the pull could not keep is reported" \
  || fail "  … a pull WARN record is dropped (got: $(tr '\n' ' ' < "$ERR"))"
HELPER_PULL_FAILS_LATE=1 run_repo sync docs
[[ "$RC" != 0 ]] && grep -q 'WARNING: could not keep branch odd' "$ERR" \
  && pass "  … and a failed pull still reports the warnings it made first" \
  || fail "  … a failed pull dropped its warnings (rc=$RC; got: $(tr '\n' ' ' < "$ERR"))"
HELPER_PULL_NEW=1 run_repo sync docs
grep -qF 'SOMETHING-NEW|kept a thing' "$OUT" && ! grep -q 'AT|' "$OUT" \
  && pass "  … a record type sync does not know reaches the user verbatim, AT stays quiet (REPO-10)" \
  || fail "  … sync dropped an unknown record, or printed AT (got: $(tr '\n' ' ' < "$OUT"))"

setup_world
run_repo sync localsrc
check "sync on a bind-backend repo exits 0" "0" "$RC"
check "  … issuing no docker command at all" "" "$(cat "$DOCKER_LOG")"
grep -q 'nothing to sync' "$OUT"   && pass "  … and saying the source is live"   || fail "  … and saying the source is live (got: $(tr '\n' ' ' < "$OUT"))"

setup_world
run_repo sync --all
check "sync --all exits 0" "0" "$RC"
check "  … and removes nothing" "" "$(removed)"
for r in docs docs-archive cluster; do
  grep -q "OK: $r synced" "$OUT"     && pass "  … having synced $r"     || fail "  … having synced $r (got: $(tr '\n' ' ' < "$OUT"))"
done

# ── 23. reindex is additive: it never removes a registry entry ───────────────
# Its whole contract is "recover a lost registry from volume labels". A reindex
# that dropped the bind entry would silently unregister a repo that has no
# volume to be rediscovered from — unrecoverable, and invisible until the next
# launch failed.
setup_world
for v in docs docs-archive cluster; do
  printf 'ai-containers.repo=%s\nai-containers.type=git\nai-containers.source=git@x:%s.git\n' "$v" "$v"     > "$VOLS/ai-containers-repo-$v.labels"
done
run_repo reindex
check "reindex exits 0" "0" "$RC"
check "  … removing nothing" "" "$(removed)"
check "  … and the bind-backend entry, which has no volume, survives" "1"   "$(grep -c '^localsrc|' "$HOME/.ai-containers/repos.conf")"
check "  … while every volume-backed repo is still registered" "3"   "$(grep -cE '^(docs|docs-archive|cluster)\|' "$HOME/.ai-containers/repos.conf")"

# ── 24. list refuses what it cannot understand ───────────────────────────────
# Not a destructive path, and included anyway: the measurement below found that
# `exit 1` -> `exit 0` SURVIVED on both of these lines, so `repo.sh list
# --nonsense` printed an error and reported success, and any script checking its
# status was told the listing was fine. The same refusal is asserted for `gc`
# and `reset` above; `list` was simply missed.
setup_world
run_repo list --nonsense
[[ "$RC" -ne 0 ]] && pass "list rejects an unknown flag (rc=$RC)" \
                 || fail "list accepted an unknown flag and reported success (rc=$RC)"
grep -q 'unknown flag' "$ERR" \
  && pass "  … naming it" \
  || fail "  … naming it (got: $(tr '\n' ' ' < "$ERR"))"
setup_world
run_repo list stray-argument
[[ "$RC" -ne 0 ]] && pass "list rejects an unexpected positional argument (rc=$RC)" \
                 || fail "list accepted a stray argument and reported success (rc=$RC)"
grep -q 'unexpected argument' "$ERR" \
  && pass "  … naming it" \
  || fail "  … naming it (got: $(tr '\n' ' ' < "$ERR"))"
# The control: the two flags it DOES take must still work, or the case above
# would pass on a `list` that refused everything.
setup_world; run_repo list
check "control: bare list exits 0" "0" "$RC"
setup_world; run_repo list --copies
check "control: list --copies exits 0" "0" "$RC"

# ── 24b. what list shows, and what reindex indexes ───────────────────────────
# GAP-2's measurement of repo.sh (2026-12-06) found every column of `list` free
# to be wrong: its state, type, last-synced and size logic all survived damage,
# and so did reindex's choice of what to index and which dates to keep. Each row
# is read whole, its runs of spaces squeezed. TZ=UTC: 1700000000 is then
# 2023-11-14 22:13.
list_rows() { tr -s ' ' < "$OUT"; }
b1_date='2023-11-14 22:13'
setup_world
# A labelled volume with no registry line is listed from its labels; a
# registered repo whose volume is gone is listed from its record, MISSING.
: > "$VOLS/ai-containers-repo-orphan"
printf 'ai-containers.repo=orphan\nai-containers.type=path\nai-containers.source=/srv/orphan\n' > "$VOLS/ai-containers-repo-orphan.labels"
rm -f "$VOLS/ai-containers-repo-cluster" "$VOLS/ai-containers-repo-cluster.labels"
TZ=UTC run_repo list
b1_rows="$(list_rows)"
b1_want="NAME TYPE STATE LAST SYNCED WC SOURCE
cluster git MISSING $b1_date 0 git@x:cluster.git
docs git present $b1_date 2 git@x:docs.git
docs-archive git present $b1_date 1 git@x:docs-archive.git
localsrc path bind $b1_date 0 $TMP/hostsrc
orphan path present - 0 /srv/orphan"
check "list: each repo's type, state, last sync, working copies and source, from its labels or its record" "$b1_want" "$b1_rows"
check "  … and a plain list does not touch the seed image" "" "$(grep -E '^(image inspect|build)' "$DOCKER_LOG")"
# Where that image has to be built, buildx is told to start no git in the repository it is built
# from, whatever the shell says (tests/test-build-args.sh has the same of build.sh).
mkdir -p "$TMP/no-seed"
printf '#!/bin/sh\ncase "$1" in image) exit 1 ;; build) echo "$BUILDX_GIT_INFO|$BUILDX_GIT_LABELS" > "%s"; exit 1 ;; esac\nexec "%s" "$@"\n' "$TMP/no-seed/had" "$FAKE_BIN/docker" > "$TMP/no-seed/docker"
chmod +x "$TMP/no-seed/docker"
BUILDX_GIT_INFO=1 PATH="$TMP/no-seed:$PATH" bash "$REPO_SH" list --sizes >/dev/null 2>&1 </dev/null
check "  … and buildx starts no git where the seed image is built" "0|0" "$(cat "$TMP/no-seed/had" 2>/dev/null)"
rm -rf "$TMP/no-seed"
rm -rf "$TMP/hostsrc"
TZ=UTC run_repo list
check "list: a bind repo whose host source is gone is bind!" "localsrc path bind! $b1_date 0 $TMP/hostsrc" "$(list_rows | grep '^localsrc ')"
# A date neither date(1) form can write is shown as it was recorded.
setup_world
sed -i.bak 's/^docs|git|git@x:docs.git|1700000000|1700000000|/docs|git|git@x:docs.git|1700000000|99999999999999999999|/' "$HOME/.ai-containers/repos.conf" && rm -f "$HOME/.ai-containers/repos.conf.bak"
TZ=UTC run_repo list
check "list: a last-sync time date(1) cannot write is shown as recorded" "docs git present 99999999999999999999 2 git@x:docs.git" "$(list_rows | grep '^docs ')"

# --sizes: only a volume that is present is measured, by the seed image.
setup_world
rm -f "$VOLS/ai-containers-repo-cluster" "$VOLS/ai-containers-repo-cluster.labels"
TZ=UTC run_repo list --sizes
check "list --sizes: a present volume shows its size; a bind repo and a missing volume none" \
  "cluster git MISSING $b1_date 0 git@x:cluster.git|docs git present $b1_date 2 git@x:docs.git (4.0K)|localsrc path bind $b1_date 0 $TMP/hostsrc" \
  "$(list_rows | grep -E '^(cluster|docs|localsrc) ' | tr '\n' '|' | sed 's/|$//')"
check "  … measuring each present volume once, and nothing else" \
  "ai-containers-repo-docs ai-containers-repo-docs-archive" \
  "$(sed -n 's/^run .*-v \([^ ]*\):\/v .*du -sh .*/\1/p' "$DOCKER_LOG" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "  … after making sure, once, that the seed image is there" "1 before" \
  "$(awk '/^image inspect/ { n++; if (!i) i = NR } /du -sh/ && !d { d = NR } END { print n, ((i && d && i < d) ? "before" : "after") }' "$DOCKER_LOG")"

# reindex: a volume is indexed when its labels name a repo, a type of git or
# path and a source; a repo already registered keeps the dates it has.
setup_world
sed -i.bak '/^docs|/d' "$HOME/.ai-containers/repos.conf" && rm -f "$HOME/.ai-containers/repos.conf.bak"
: > "$VOLS/ai-containers-repo-pathy"
printf 'ai-containers.repo=pathy\nai-containers.type=path\nai-containers.source=/srv/pathy\n' > "$VOLS/ai-containers-repo-pathy.labels"
: > "$VOLS/ai-containers-repo-svnrepo"
printf 'ai-containers.repo=svnrepo\nai-containers.type=svn\nai-containers.source=svn://x/r\n' > "$VOLS/ai-containers-repo-svnrepo.labels"
: > "$VOLS/ai-containers-repo-nosrc"
printf 'ai-containers.repo=nosrc\nai-containers.type=git\n' > "$VOLS/ai-containers-repo-nosrc.labels"
run_repo reindex
b1_reg="$HOME/.ai-containers/repos.conf"
check "reindex indexes a git and a path volume, skips an svn one and one with no source" \
  "cluster docs docs-archive localsrc pathy" \
  "$(grep -vE '^[[:space:]]*(#|$)' "$b1_reg" | cut -d'|' -f1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "  … indexing each with its labels' type and source" \
  "docs|git|git@x:docs.git|volume pathy|path|/srv/pathy|volume" \
  "$(grep -E '^(docs|pathy)\|' "$b1_reg" | awk -F'|' '{ print $1 "|" $2 "|" $3 "|" $6 }' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "  … keeping a registered repo's added and synced times" \
  "cluster|git|git@x:cluster.git|1700000000|1700000000|volume" "$(grep '^cluster|' "$b1_reg")"
[[ "$(grep '^docs|' "$b1_reg" | cut -d'|' -f4)" =~ ^[0-9]+$ && "$(grep '^docs|' "$b1_reg" | cut -d'|' -f4)" != 1700000000 ]] \
  && pass "  … and giving a repo it newly indexes the time of the reindex" \
  || fail "  … and giving a repo it newly indexes the time of the reindex (got: $(grep '^docs|' "$b1_reg"))"
grep -qF 'skip svnrepo: volume "ai-containers-repo-svnrepo" is labelled with a repo name, type or source the registry cannot hold' "$ERR" \
  && grep -qF 'skip nosrc: volume "ai-containers-repo-nosrc" ' "$ERR" \
  && pass "  … naming each volume it skips, and why" \
  || fail "  … naming each volume it skips, and why (got: $(tr '\n' '|' < "$ERR"))"

# ═════════════════════════════════════════════════════════════════════════════
# SLICE 4 — THE SUMMARY SOMEBODY READS BEFORE TYPING `yes`.
# ═════════════════════════════════════════════════════════════════════════════
#
# Measured 2026-08-21: after slices 1-3 asserted every DECISION these
# subcommands make, 129 of 249 mutants still survived, and they cluster here —
# in what the user is TOLD, not in what is done. That summary is not cosmetic.
# It is the entire basis on which a person consents to deleting a volume, and
# every mutant of it survived: flip the `has_base` test and `rm` offers to
# remove a volume that is not there while staying silent about the one that is;
# flip the working-copies test and it deletes copies holding uncommitted work
# WITHOUT LISTING THEM.
#
# All of this is asserted on the REFUSAL path — no `--yes` — because cmd_rm and
# cmd_gc print the summary BEFORE they ask. Nothing is deleted by any case here,
# which is also why they can assert the dangerous shapes at all.
#
# WHAT CANNOT BE ASSERTED HERE, stated rather than quietly skipped: the
# confirmation itself (`[[ -t 0 ]]` and `[[ "$reply" == "yes" ]]`). Every case in
# this file drives the non-interactive path; `read -r -p` needs a tty and
# nothing hermetic has one. Those mutants stay alive and the ledger will keep
# owing them.

# ── 25. rm names the base volume it is about to destroy ──────────────────────
setup_world
run_repo rm docs
grep -q -- '- base volume:    ai-containers-repo-docs' "$OUT" \
  && pass "rm's summary names the base volume by its real name" \
  || fail "rm's summary names the base volume by its real name (got: $(tr '\n' '|' < "$OUT"))"
grep -q 'no volume — bind-mount backend' "$OUT" \
  && fail "rm's summary claimed there is no volume while one exists — the has_base test is inverted" \
  || pass "  … and does not also claim there is no volume"

# ── 26. …and says so plainly when there ISN'T one ────────────────────────────
# A bind-backend repo has no volume to remove; saying "base volume: <name>" for
# one would offer to destroy something that does not exist while leaving the
# reader to assume the host source is at risk. The message says the opposite,
# in as many words.
setup_world
run_repo rm localsrc
grep -q 'no volume — bind-mount backend; host source is left untouched' "$OUT" \
  && pass "rm's summary says when there is NO volume, and that the host source is safe" \
  || fail "rm's summary says when there is NO volume (got: $(tr '\n' '|' < "$OUT"))"
grep -q -- '- base volume:' "$OUT" \
  && fail "  … rather than naming a base volume that does not exist" \
  || pass "  … rather than naming a base volume that does not exist"

# ── 27. THE ONE THAT MATTERS: working copies are LISTED before they are lost ─
# These are the volumes that may hold uncommitted work. Deleting them is the
# most destructive thing this script does, and the list is the only warning.
setup_world
run_repo rm docs
grep -q 'working copies (may contain UNCOMMITTED changes)' "$OUT" \
  && pass "rm warns that the working copies may hold UNCOMMITTED changes" \
  || fail "rm warns that the working copies may hold UNCOMMITTED changes (got: $(tr '\n' '|' < "$OUT"))"
for wc in projA projB; do
  grep -q "ai-containers-repo-docs--wc-$wc" "$OUT" \
    && pass "  … and names $wc, which is about to be destroyed" \
    || fail "  … and names $wc, which is about to be destroyed (got: $(tr '\n' '|' < "$OUT"))"
done
grep -q 'docs-archive--wc-' "$OUT" \
  && fail "  … while not listing another repo's copy, which it is not going to touch" \
  || pass "  … while not listing another repo's copy, which it is not going to touch"

# ── 28. …and stays silent about working copies when there are none ───────────
# The control for case 27: a summary that always printed the block would pass
# every assertion above while telling the reader nothing.
setup_world
rm -f "$VOLS"/ai-containers-repo-docs--wc-*
run_repo rm docs
grep -q 'working copies' "$OUT" \
  && fail "rm listed a working-copies section when the repo has none" \
  || pass "rm says nothing about working copies when there are none"
grep -q -- '- base volume:    ai-containers-repo-docs' "$OUT" \
  && pass "  … while still naming the base volume it will remove" \
  || fail "  … while still naming the base volume it will remove"

# ── 29. rm names the registry file it is going to edit ───────────────────────
setup_world
run_repo rm docs
grep -q "registry entry in $HOME/.ai-containers/repos.conf" "$OUT" \
  && pass "rm's summary names the registry file it will edit" \
  || fail "rm's summary names the registry file it will edit (got: $(tr '\n' '|' < "$OUT"))"

# ── 30. gc's table says which repo each copy belongs to, and where it came from
# A working-copy volume name is `<base>--wc-<tag>`; the REPO and LAUNCH DIR
# columns come from its labels, and they are how a reader decides whether the
# copy in front of them is the one holding their work.
setup_world
run_repo gc
grep -qE 'ai-containers-repo-docs--wc-projA +docs +this home +/tmp/docs--wc-projA' "$OUT" \
  && pass "gc's table shows each copy's repo and launch dir, from its labels" \
  || fail "gc's table shows each copy's repo and launch dir (got: $(tr '\n' '|' < "$OUT"))"

# ── 30b. one `volume ls` for the labels, the same answers (REPO-12) ─────────────
# list, gc and reindex read their labels from one `docker volume ls --format`
# instead of an inspect per volume and label; with a docker whose ls ignores
# --format they inspect as before, and say the same either way.
inspects() { grep -cE '^volume (inspect|ls)' "$DOCKER_LOG"; }
# The world, with what the table must also get right (its review, L3): a
# registered repo with no volume (MISSING), an unlabelled working copy, a base
# under a nested prefix labelled for another repo (`other`), a lookalike outside
# the prefix that docker's unanchored filter still returns, and p_9 beside p_10.
setup_world_ab() {
  setup_world
  printf 'ghost|git|git@x:ghost.git|1700000000|1700000000|volume\n' >> "$HOME/.ai-containers/repos.conf"
  : > "$VOLS/ai-containers-repo-cluster--wc-old"
  : > "$VOLS/ai-containers-repo-team-repo-x"; printf 'ai-containers.repo=x\n' > "$VOLS/ai-containers-repo-team-repo-x.labels"
  : > "$VOLS/xai-containers-repo-foo"; printf 'ai-containers.repo=foo\n' > "$VOLS/xai-containers-repo-foo.labels"
  for wc in docs--wc-p_9 docs--wc-p_10; do
    : > "$VOLS/ai-containers-repo-$wc"; printf 'ai-containers.repo=docs\nai-containers.launch-dir=/tmp/%s\n' "$wc" > "$VOLS/ai-containers-repo-$wc.labels"
  done
}
for cmd in "list" "list --copies" "gc" "reindex"; do
  setup_world_ab
  # shellcheck disable=SC2086  # the command's words, split on purpose
  FAKE_LS_NO_FORMAT=1 run_repo $cmd; old_out="$(cat "$OUT")"; old_inspects="$(inspects)"
  setup_world_ab
  # A listing that fails leaves no table: the same output as the fallback.
  # shellcheck disable=SC2086
  FAKE_LS_FAILS=1 run_repo $cmd; failed_out="$(cat "$OUT")"
  setup_world_ab
  # shellcheck disable=SC2086
  run_repo $cmd; new_out="$(cat "$OUT")"; new_inspects="$(inspects)"
  [[ "$failed_out" == "$old_out" ]] && pass "  … repo.sh $cmd with the table's listing failing says the same as without it" \
    || fail "repo.sh $cmd with the listing failing differs"
  # gc has one more: which copies the sets of copies have (_set_copies), one for all repositories.
  want=1; [[ "$cmd" != gc ]] || want=2
  if [[ "$new_out" == "$old_out" && "$new_inspects" == "$want" && "$old_inspects" -gt "$want" ]]; then
    pass "repo.sh $cmd reads its volumes from one volume ls: the same output, $want docker volume call(s) (was $old_inspects)"
  else
    fail "repo.sh $cmd and the label table (volume calls $old_inspects -> $new_inspects; same output: $([[ "$new_out" == "$old_out" ]] && echo yes || echo no))
$new_out"
  fi
done

# The deleting forms remove exactly what they removed before.
for cmd in "gc --yes" "gc --repo docs --yes" "gc --unused --yes"; do
  setup_world_ab; printf 'ai-containers-repo-docs--wc-projA\n' > "$INUSE"
  # shellcheck disable=SC2086
  FAKE_LS_NO_FORMAT=1 run_repo $cmd; old_out="$(cat "$OUT")"; old_rm="$(removed)"
  setup_world_ab; printf 'ai-containers-repo-docs--wc-projA\n' > "$INUSE"
  # shellcheck disable=SC2086
  run_repo $cmd; new_out="$(cat "$OUT")"; new_rm="$(removed)"
  [[ "$new_out" == "$old_out" && "$new_rm" == "$old_rm" && -n "$new_rm" ]] \
    && pass "repo.sh $cmd removes exactly what it removed without the table ($new_rm)" \
    || fail "repo.sh $cmd and the label table (removed $old_rm -> $new_rm)"
done

# The table's coverage, asked directly: a key it does not load, and a prefix it
# does not cover, go to docker; a volume it covers but does not list is absent,
# without asking docker.
setup_world_ab
cov="$(PATH="$FAKE_BIN:$PATH" bash -c '
  source "$1/sandbox-common.sh"; docker_volume_labels_load; : > "$DOCKER_LOG"
  docker_volume_label ai-containers-repo-docs ai-containers.type >/dev/null; a="$(grep -c . "$DOCKER_LOG")"
  docker_volume_label ai-containers-repo-docs some.other.key >/dev/null; b="$(grep -c "^volume inspect" "$DOCKER_LOG")"
  volumes_named other-prefix-repo- >/dev/null; c="$(grep -c "^volume ls" "$DOCKER_LOG")"
  docker_volume_present ai-containers-repo-ghost && p=yes || p=no
  docker_volume_present ai-containers-repo-docs && q=yes || q=no
  printf "%s %s %s %s %s %s" "$a" "$b" "$c" "$p" "$q" "$(grep -c . "$DOCKER_LOG")"' _ "$ENGINE_DIR" 2>&1)"
[[ "$cov" == "0 1 1 no yes 2" ]] && pass "the label table answers only for what it covers (a loaded key, the repo prefix)" \
  || fail "the label table's coverage (got: $cov; want: 0 1 1 no yes 2)"

# ── 31. …and admits when it does not know ────────────────────────────────────
# An unlabelled volume is exactly the one a reader most needs flagged: it cannot
# be attributed to a repo or a directory. Printing an empty column would read as
# "no launch dir"; `?` and `(unlabeled)` read as "unknown", which is the truth.
setup_world
rm -f "$VOLS"/ai-containers-repo-docs--wc-projA.labels
run_repo gc
grep -qE 'ai-containers-repo-docs--wc-projA +\? +unlabelled +\(unlabeled\)' "$OUT" \
  && pass "gc marks an unlabelled copy '?' and '(unlabeled)' rather than blank" \
  || fail "gc marks an unlabelled copy '?' and '(unlabeled)' (got: $(tr '\n' '|' < "$OUT"))"

# ── 32. gc's count matches the number it is actually about to remove ─────────
setup_world
run_repo gc
grep -q 'About to remove 3 working-copy volume(s). These may hold UNCOMMITTED work.' "$OUT" \
  && pass "gc's count matches the copies it listed (3)" \
  || fail "gc's count matches the copies it listed (got: $(grep -o 'About to remove [0-9]* working-copy' "$OUT"))"
setup_world
printf 'ai-containers-repo-docs--wc-projA\n' > "$INUSE"
run_repo gc --unused
grep -q 'About to remove 2 working-copy volume(s)' "$OUT" \
  && pass "  … and drops to 2 when --unused spares the one in use" \
  || fail "  … and drops to 2 when --unused spares the one in use (got: $(grep -o 'About to remove [0-9]* working-copy' "$OUT"))"

# ── the PRE-CONSENT SUMMARY: what the user is told before typing yes ──────────
# targets.conf names this as the next slice, from its own measurement: cmd_rm
# and cmd_gc still carry mutation survivors DESPITE the destructive slices,
# "because those assertions check what was REMOVED, not what was PRINTED before
# the removal".
#
# For a destructive command the summary IS the consent. A user types `yes` to
# the list they were shown, not to the argv repo.sh later hands docker, and the
# two are only the same thing while something checks. Under-report and they
# consent to less than happens; over-report and they refuse a safe operation.
# Every assertion below is on the OUTPUT, and the last of them is the one that
# ties output to action.
setup_world
run_repo rm docs --yes
check "rm of a registered repo succeeds" "0" "$RC"
grep -q 'About to remove repo "docs"' "$OUT" \
  && pass "the summary names the repo being removed" \
  || fail "the summary names the repo being removed (got: $(tr '\n' ' ' < "$OUT"))"
grep -q -- '- base volume: *ai-containers-repo-docs$' "$OUT" \
  && pass "the summary names the base volume it will destroy" \
  || fail "the summary names the base volume it will destroy (got: $(tr '\n' ' ' < "$OUT"))"
# BOTH copies, not "some". A summary listing one of two is the under-report that
# makes consent mean the wrong thing, and it is invisible to any assertion that
# only checks a copy was mentioned.
for wc in ai-containers-repo-docs--wc-projA ai-containers-repo-docs--wc-projB; do
  grep -q "^ *$wc\$" "$OUT" \
    && pass "the summary lists working copy ${wc##*--wc-}" \
    || fail "the summary lists working copy ${wc##*--wc-} (got: $(tr '\n' ' ' < "$OUT"))"
done
grep -q 'UNCOMMITTED' "$OUT" \
  && pass "the summary warns that working copies may hold uncommitted work" \
  || fail "the summary warns that working copies may hold uncommitted work"
# The bystander whose name PREFIXES the subject's. Over-reporting is the other
# half of a wrong summary: a user shown docs-archive would refuse a safe removal.
grep -q 'docs-archive' "$OUT" \
  && fail "the summary must not name the bystander docs-archive (got: $(tr '\n' ' ' < "$OUT"))" \
  || pass "the summary names no repo other than the one being removed"

# THE ONE THAT TIES THEM TOGETHER. Every volume named in the summary, compared
# against every volume repo.sh actually asked docker to destroy. Equality is the
# property that makes the summary consent rather than decoration; either
# direction failing is a different, and equally real, defect.
# Byte order, like removed(): the two are compared as strings, so a collation
# difference between them is a mismatch that names no defect (TST-1).
summary_vols() {
  { sed -n 's/^ *- base volume: *//p' "$OUT"
    sed -n 's/^ *\(ai-containers-repo-[^ ]*\)$/\1/p' "$OUT"
  } | LC_ALL=C sort -u | tr '\n' '|'
}
check "the volumes named in the summary are EXACTLY those removed" "$(summary_vols)" "$(removed)"

# A bind-backend repo destroys no volume, and the summary has to say so — the
# host source is the user's own directory and "removing the repo" must not read
# as removing it.
setup_world
run_repo rm localsrc --yes
check "rm of a bind-backend repo succeeds" "0" "$RC"
grep -q 'host source is left untouched' "$OUT" \
  && pass "the summary states the host source survives a bind-backend removal" \
  || fail "the summary states the host source survives (got: $(tr '\n' ' ' < "$OUT"))"
# Nothing at all: cmd_rm removes the base volume only when one exists (a repo
# re-registered from volume to bind still has its old one listed and removed),
# since every removal is now checked and a volume that is not there would read
# as one docker refused (REPO-25). Above all, nothing of ANOTHER repo is touched.
check "removing a bind-backend repo touches no volume" "" "$(removed)"
check "the host source directory still exists afterwards" "uncommitted work" "$(cat "$TMP/hostsrc/DIRTY" 2>/dev/null)"

# gc's summary is a COUNT, which is the same promise in a shorter form: the
# number the user consents to must be the number that goes.
setup_world
printf '%s\n' ai-containers-repo-docs--wc-projB > "$INUSE"
run_repo gc --unused --yes
check "gc --unused succeeds" "0" "$RC"
gc_claimed="$(sed -n 's/^About to remove \([0-9]*\) working-copy volume(s).*/\1/p' "$OUT" | head -1)"
gc_actual="$(sed -n 's/^volume rm //p' "$DOCKER_LOG" | tr ' ' '\n' | grep -c '^ai-containers-repo-')"
check "the count gc asks consent for is the count it removes" "$gc_claimed" "$gc_actual"
# `[in use — kept]` is printed only under --unused; without it gc removes in-use
# copies by design, which is why this arm passes the flag.
grep -q 'in use — kept' "$OUT" \
  && pass "gc --unused marks an in-use copy as kept" \
  || fail "gc --unused marks an in-use copy as kept (got: $(tr '\n' ' ' < "$OUT"))"
# And keeping it must mean not destroying it — the listing and the action again.
if grep -q 'volume rm.*docs--wc-projB' "$DOCKER_LOG"; then
  fail "gc --unused removed the copy it reported as kept"
else
  pass "the copy gc reported as kept is not among those removed"
fi

# ── ERROR PATHS MUST EXIT NON-ZERO ────────────────────────────────────────────
# Measured 2026-08-30: of repo.sh's 123 surviving mutants, 27 are `return-flip`
# and the sampled ones are all the same shape — `exit 1` turned into `exit 0` on
# an argument-validation path, so repo.sh PRINTS "ERROR: unknown flag" and then
# reports success. Nothing asserted the status of those paths, only the message.
#
# That is not cosmetic: a wrapper, a Makefile or a CI step reads $?, not stderr.
# `repo.sh sync a b || echo failed` stays silent while nothing was synced.
#
# This slice exists because the slice targets.conf PRESCRIBED did not work. Its
# survivor census was by FUNCTION ("cmd_list 15 · list_copies 8 …") and read as
# "assert what is PRINTED" — but the census by OPERATOR is 54 cond-negate, 35
# logic-flip, 27 return-flip, 7 cmp-flip and ZERO that damage a printf's text,
# because the generator has no value-damage operator (hole #4 of the historical
# scorecard). Asserting the text could not kill them. Asserting the STATUS can.
# Every entry below reaches a DISTINCT `exit 1` in repo.sh; the line number is
# named so a future edit can tell whether a path lost its coverage or merely
# moved. `run_repo` redirects stdin from /dev/null, so the three consent paths
# take the non-interactive refusal branch rather than blocking on a prompt.
bad_invocations=(
  "nosuchcmd"                 # :847  dispatch — unknown subcommand
  "add"                       # :258  add — no arguments
  "add onlyname"              # :258  add — missing <source>
  "add ../../etc /tmp"        # :259  add — validate_repo_name
  "add docs /tmp"             # :265  add — name already registered
  "add fresh /no/such/path"   # :275  add — source path does not exist
  "sync"                      # :361  sync — no arguments
  "sync --nope"               # :351  sync — unknown flag
  "sync a b"                  # :352  sync — two names
  "sync docs --all"           # :358  sync — <name> and --all together
  "sync ../../etc"            # :373  sync — validate_repo_name
  "sync nosuchrepo"           # :376  sync — name is not registered
  "list --nope"               # :416  list — unknown flag
  "list extra"                # :417  list — unexpected argument
  "rm"                        # :484  rm — no arguments
  "rm ../../etc"              # :485  rm — validate_repo_name
  "rm docs"                   # :516  rm — non-interactive without --yes
  "reset"                     # :675  reset — no arguments
  "reset --nope"              # :665  reset — unknown flag
  "reset a b"                 # :666  reset — two names
  "reset docs --all"          # :672  reset — <name> and --all together
  "reset ../../etc --yes"     # :687  reset — validate_repo_name
  "reset nosuchrepo --yes"    # :690  reset — name is not registered
  "reset docs"                # :717  reset — non-interactive without --yes
  "gc --repo"                 # :742  gc — --repo with no value
  "gc --nope"                 # :745  gc — unknown flag
  "gc extra"                  # :746  gc — unexpected argument
  "gc --repo ../../etc"       # :750  gc — validate_repo_name
  "gc"                        # :786  gc — non-interactive without --yes
)
for bad in "${bad_invocations[@]}"; do
  setup_world
  # shellcheck disable=SC2086
  run_repo $bad
  if [[ "$RC" -ne 0 ]]; then
    pass "\`repo.sh $bad\` exits non-zero"
  else
    fail "\`repo.sh $bad\` exits 0 despite failing (stderr: $(tr '\n' ' ' < "$ERR"))"
  fi
  check "  … and destroys nothing" "" "$(removed)"
done

# ── NO-OP PATHS MUST REPORT SUCCESS ──────────────────────────────────────────
# The mirror of the block above, and the other half of what `return-flip`
# damages. Measured on this host 2026-08-30, after the error-path slice: 17
# return-flip survivors remained, and NINE were "nothing to do" early returns.
# Flipping their `return 0` makes repo.sh report FAILURE for a legitimate no-op,
# and nothing asserted otherwise.
#
# This is the more dangerous direction of the two. A provisioning script running
# `./repo.sh sync --all` on a machine with no repos registered yet would abort
# the whole run — and `|| true` is exactly the workaround that gets added, which
# then hides a real sync failure later. An error path that wrongly succeeds is
# caught the first time someone looks; a no-op that wrongly fails trains people
# to suppress the status altogether.
noop_ok() {   # <label> <args…> — must exit 0 AND destroy nothing
  local label="$1"; shift
  run_repo "$@"
  if [[ "$RC" -eq 0 ]]; then
    pass "$label exits 0"
  else
    fail "$label exits $RC (stderr: $(tr '\n' ' ' < "$ERR"))"
  fi
  check "  … and destroys nothing" "" "$(removed)"
}

setup_empty_world
noop_ok '`sync --all` on a machine with no repos registered' sync --all       # :370
noop_ok '`list` with no repos and no volumes'                list             # :441
noop_ok '`reset --all --yes` with an empty registry'         reset --all --yes # :684
noop_ok '`gc --yes` with no working copies anywhere'         gc --yes         # :755
noop_ok '`list --copies` when no working copies exist'       list --copies    # :395

# victims empty for a different reason: copies EXIST, but --unused filters every
# one of them out. Distinct from :755 above, where none existed at all.
setup_world
printf '%s\n' ai-containers-repo-docs--wc-projA \
               ai-containers-repo-docs--wc-projB \
               ai-containers-repo-docs-archive--wc-projA > "$INUSE"
noop_ok '`gc --unused --yes` when every copy is in use'      gc --unused --yes # :776

# A repo the helper cannot resolve a primary branch for is LEFT UNTOUCHED, its
# working copies included, and the run says it was not reset: reset skips it
# rather than inventing the target of a destructive operation. Until REPO-22 the
# working copies were removed anyway and the run ended "OK", status 0.
setup_world
export HELPER_NO_PRIMARY=1
run_repo reset docs --yes                                                      # :571
if [[ "$RC" -ne 0 ]] && grep -q 'not reset: docs' "$ERR" && ! grep -q 'OK: reset complete' "$OUT"; then
  pass '`reset --yes` on a repo with no branch to reset onto exits non-zero, naming it (REPO-22)'
else
  fail "\`reset --yes\` on a repo with no branch to reset onto exits $RC (stderr: $(tr '\n' ' ' < "$ERR"))"
fi
grep -qF -- '- docs: its remote has no primary branch to reset onto (no HEAD, main or master) — will be left untouched, its working copies included' "$OUT" \
  && pass 'the summary says WHY the repo will be left untouched' \
  || fail "the summary does not explain the skip (stdout: $(tr '\n' ' ' < "$OUT"))"
check '  … and nothing of it is removed, its working copies included' "" "$(removed)"
unset HELPER_NO_PRIMARY

# REPO-22 (GAP-22): a remote that cannot be cloned (STALE) is named, with its
# reason, in the summary the user approves; nothing of the repo is removed;
# nothing says a "LOCAL reset" goes ahead; and the run does not end OK.
setup_world
HELPER_STALE=1 run_repo reset docs --yes
grep -qF -- '- docs: STALE: its recorded remote could not be cloned (ssh: Could not resolve hostname example.invalid) — will be left untouched, its working copies included' "$OUT" \
  && pass "reset's summary names a STALE remote and its reason (REPO-22)" \
  || fail "reset's summary of a STALE remote ($(grep -- '- docs' "$OUT"))"
check '  … nothing of that repo is removed, its working copies included' "" "$(removed)"
if [[ "$RC" -ne 0 ]] && ! grep -q 'OK: reset complete' "$OUT" && ! grep -qi 'LOCAL reset' "$OUT" "$ERR" \
   && grep -q 'docs: STALE: .* — left untouched, its working copies included' "$ERR"; then
  pass "  … and the run says it was left untouched, promises no LOCAL reset, and exits non-zero"
else
  fail "  … a STALE reset's end (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
fi
# The helper did not run at all (git_helper_run refused): no records, and the
# summary said "detached HEAD" while the working copies were removed.
setup_world
HELPER_INSPECT_FAILS=1 run_repo reset docs --yes
if grep -qF -- '- docs: it could not be inspected (the error is above) — will be left untouched' "$OUT" \
   && [[ -z "$(removed)" && "$RC" -ne 0 ]]; then
  pass "a repo the helper could not inspect is named as such and left untouched (REPO-22)"
else
  fail "a repo the helper could not inspect (rc=$RC; removed: $(removed); $(grep -- '- docs' "$OUT"))"
fi
# Under --all the others are still reset.
setup_world
HELPER_STALE=1 run_repo reset --all --yes
if [[ "$RC" -ne 0 ]] && grep -q 'not reset: docs docs-archive cluster' "$ERR"; then
  pass "  … and under --all every repo is tried and each one not reset is named"
else
  fail "  … reset --all with STALE remotes (rc=$RC; err: $(tr '\n' ' ' < "$ERR"))"
fi

# GAP-36: reset names each :rwcopy working copy before the question, removes
# this home's, counted at risk since it is not inspected, and keeps another
# home's and one made before owner labels, as gc does. (Every count below
# includes docs' two working copies of this home's, projA and projB.)
setup_world
: > "$VOLS/ai-containers-repo-docs--wc-other"; : > "$VOLS/ai-containers-repo-docs--wc-legacy"
printf 'ai-containers.repo=docs\nai-containers.launch-dir=/home/u/p2\nai-containers.owner=sha256:%064d\n' 7 > "$VOLS/ai-containers-repo-docs--wc-other.labels"
printf 'ai-containers.repo=docs\nai-containers.launch-dir=/home/u/p3\n' > "$VOLS/ai-containers-repo-docs--wc-legacy.labels"
run_repo reset docs --yes
grep -qF 'REMOVE working copy ai-containers-repo-docs--wc-projA (launched from /tmp/docs--wc-projA) — not inspected  <-- may hold uncommitted work' "$OUT" \
  && grep -qF "KEEP working copy ai-containers-repo-docs--wc-other (launched from /home/u/p2) — another home's on this docker" "$OUT" \
  && grep -qF 'KEEP working copy ai-containers-repo-docs--wc-legacy (launched from /home/u/p3) — made before owner labels' "$OUT" \
  && [[ ! -e "$VOLS/ai-containers-repo-docs--wc-projA" && -e "$VOLS/ai-containers-repo-docs--wc-other" && -e "$VOLS/ai-containers-repo-docs--wc-legacy" ]] \
  && grep -qF "docs: kept working copy ai-containers-repo-docs--wc-other (another home's)" "$OUT" \
  && grep -qF 'docs: kept working copy ai-containers-repo-docs--wc-legacy (made before owner labels)' "$OUT" \
  && grep -q 'WARNING: 3 item(s) above' "$OUT" \
  && pass "reset names every working copy first, removes this home's, and keeps another home's and an unlabelled one (GAP-36)" \
  || fail "reset and working copies ($(grep -E 'working copy|WARNING' "$OUT" | tr '\n' ';'); left: $(n=0; for f in "$VOLS"/*--wc-*; do [[ -e "$f" && "$f" != *.labels ]] && n=$((n + 1)); done; echo "$n"))"

# … and a copy made while the question waited, which the summary never listed, is
# kept (review of the GAP-36 fix): the helper's reset run makes one here.
setup_world
HELPER_RESET_MAKES_COPY="$OWN_ID" run_repo reset docs --yes
[[ -e "$VOLS/ai-containers-repo-docs--wc-late" ]] && grep -qF 'kept working copy ai-containers-repo-docs--wc-late (made after the summary listed the copies)' "$OUT" \
  && pass "  … a copy made after the summary listed the copies is kept" \
  || fail "a copy made during the reset ($(grep -E 'working copy' "$OUT" | tr '\n' ';'))"

# REPO-21: commits on a detached HEAD go with .git, so the summary names them
# and counts them at risk; one on pushed commits only is not listed.
setup_world
HELPER_DETACHED=2 run_repo reset docs --yes
grep -qF 'DROP the detached HEAD — 2 commit(s) not on any remote  <-- unpushed work' "$OUT" && grep -q 'WARNING: 4 item(s) above' "$OUT" \
  && pass "reset's summary names a detached HEAD's unpushed commits and counts them (REPO-21)" \
  || fail "reset's summary of a detached HEAD ($(grep -E 'detached|WARNING' "$OUT" | tr '\n' ';'))"
setup_world
HELPER_DETACHED='?' run_repo reset docs --yes
grep -qF 'DROP the detached HEAD — unpushed count unknown' "$OUT" && grep -q 'WARNING: 4 item(s) above' "$OUT" \
  && pass "  … an unknown count is at risk too" || fail "  … a detached HEAD with an unknown count ($(grep -E 'detached|WARNING' "$OUT" | tr '\n' ';'))"
setup_world
HELPER_DETACHED=0 run_repo reset docs --yes
! grep -q 'DROP the detached HEAD' "$OUT" && grep -q 'WARNING: 3 item(s) above' "$OUT" \
  && pass "  … and one whose commits are all on the remote is not listed" || fail "  … a detached HEAD on pushed commits ($(grep -E 'detached|WARNING' "$OUT" | tr '\n' ';'))"

# REPO-33: refs outside branches and tags (git notes, refs/wip/*,
# refs/original/*) and linked worktrees' detached HEADs go with .git: the summary
# names them and counts at risk each that holds commits on no remote, or an
# unknown count; one whose commits are all on a remote is named and not counted.
setup_world
HELPER_OTHER_REFS=1 run_repo reset docs --yes
grep -qF 'DROP refs/notes/commits — 1 commit(s) not on any remote  <-- unpushed work' "$OUT" \
  && grep -qF 'DROP refs/original/refs/heads/main — its commits are on a remote' "$OUT" \
  && grep -qF 'DROP refs/wip/x — unpushed count unknown  <-- may hold unpushed work' "$OUT" \
  && grep -qF 'DROP 2 more refs outside branches, tags and remote-tracking refs  <-- not listed' "$OUT" \
  && grep -qF "DROP linked worktree wt's detached HEAD — 2 commit(s) not on any remote  <-- unpushed work" "$OUT" \
  && ! grep -qF "worktree wt2's" "$OUT" \
  && grep -qF "DROP 3 more linked worktrees' detached HEADs  <-- not listed" "$OUT" \
  && grep -q 'WARNING: 11 item(s) above' "$OUT" \
  && pass "reset's summary names refs outside branches and tags, and linked worktrees' detached HEADs, and counts them (REPO-33)" \
  || fail "reset's summary of other refs ($(grep -E 'refs/|worktree|WARNING' "$OUT" | tr '\n' ';'))"

# REPO-20: a submodule's repository in .git/modules goes with .git.
setup_world
HELPER_MODULES=1 run_repo reset docs --yes
grep -qF "REMOVE .git/modules/sub — a submodule's repository" "$OUT" \
  && grep -qF 'REMOVE 2 more submodule repositories in .git/modules' "$OUT" && grep -q 'WARNING: 6 item(s) above' "$OUT" \
  && pass "reset's summary names the submodule repositories in .git/modules, and counts them (REPO-20)" \
  || fail "reset's summary of .git/modules ($(grep -E 'modules|WARNING' "$OUT" | tr '\n' ';'))"

# REPO-24: sync --all and reset --all try every repo. One the helper refuses
# (the first in the registry) ended the run before the rest.
setup_world
HELPER_PULL_FAIL_VOL=ai-containers-repo-docs run_repo sync --all
if [[ "$RC" -ne 0 ]] && grep -q 'OK: docs-archive synced' "$OUT" && grep -q 'OK: cluster synced' "$OUT" \
   && ! grep -q 'OK: docs synced' "$OUT" && grep -q 'not synced: docs ' "$ERR"; then
  pass "sync --all syncs the rest after a repo it cannot sync, names it, and exits non-zero (REPO-24)"
else
  fail "sync --all past a refused repo (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
fi
setup_world
HELPER_RESET_FAIL_VOL=ai-containers-repo-docs run_repo reset --all --yes
if [[ "$RC" -ne 0 ]] && grep -q 'OK: docs-archive reset' "$OUT" && grep -q 'OK: cluster reset' "$OUT" \
   && grep -q 'not reset: docs ' "$ERR" && ! grep -q 'OK: reset complete' "$OUT"; then
  pass "reset --all resets the rest after a repo it cannot reset, names it, and exits non-zero (REPO-24)"
else
  fail "reset --all past a failed repo (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
fi

# REPO-25: rm checks each removal. A base volume docker refuses keeps the
# registry line, and the run names it and exits non-zero.
setup_world
FAKE_RM_FAILS=ai-containers-repo-docs run_repo rm docs --yes
if [[ "$RC" -ne 0 ]] && ! grep -q 'OK: removed' "$OUT" && grep -q '^docs|' "$HOME/.ai-containers/repos.conf" \
   && grep -q 'ai-containers-repo-docs   (see: docker ps -a --filter volume=ai-containers-repo-docs)' "$ERR"; then
  pass "rm names a base volume docker would not remove, keeps its registry line and exits non-zero (REPO-25)"
else
  fail "rm with a base volume docker refuses (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
fi
setup_world
FAKE_RM_FAILS=ai-containers-repo-docs--wc-projA run_repo rm docs --yes
if [[ "$RC" -ne 0 ]] && ! grep -q '^docs|' "$HOME/.ai-containers/repos.conf" && grep -q 'docs--wc-projA' "$ERR" \
   && [[ ! -f "$VOLS/ai-containers-repo-docs" && ! -f "$VOLS/ai-containers-repo-docs--wc-projB" ]]; then
  pass "  … and a working copy it would not remove is named, the rest removed, the line dropped with the base volume"
else
  fail "  … rm with a working copy docker refuses (rc=$RC; err: $(tr '\n' ' ' < "$ERR"))"
fi

# REPO-31: gc, too, names a working copy docker would not remove, removes the
# rest, and exits non-zero rather than "OK".
setup_world
FAKE_RM_FAILS=ai-containers-repo-docs--wc-projA run_repo gc --repo docs --yes
if [[ "$RC" -ne 0 ]] && ! grep -q '^OK' "$OUT" && grep -qF 'ERROR: removed 1 of 2 working-copy volume(s)' "$ERR" \
   && grep -qF '  WARN: could not remove ai-containers-repo-docs--wc-projA (in use?)' "$ERR" \
   && grep -qxF '         ai-containers-repo-docs--wc-projA   (see: docker ps -a --filter volume=ai-containers-repo-docs--wc-projA)' "$ERR" \
   && [[ -f "$VOLS/ai-containers-repo-docs--wc-projA" && ! -f "$VOLS/ai-containers-repo-docs--wc-projB" ]]; then
  pass "gc names a working copy docker would not remove, removes the rest and exits non-zero (REPO-31)"
else
  fail "gc with a working copy docker refuses (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
fi
setup_world
run_repo gc --repo docs --yes
[[ "$RC" -eq 0 ]] && grep -qxF 'OK: removed 2 working-copy volume(s).' "$OUT" && ! grep -q '^ERROR' "$ERR" \
  && pass "  … control: with every copy removed, gc says OK and exits 0" \
  || fail "  … control: gc with every copy removed (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"

# REPO-32: reindex skips a volume missing its type or source label, saying
# which and that it must be re-created; `sync` could never give it one. The
# way to re-create it is one rm and add take for its name.
setup_world
printf 'ai-containers.repo=cluster\nai-containers.type=git\n' > "$VOLS/ai-containers-repo-cluster.labels"
: > "$VOLS/ai-containers-repo-old--x"
: > "$VOLS/ai-containers-repo-My_Repo"
: > "$VOLS/ai-containers-repo-Bad_One"
printf 'My_Repo|git|git@x:m.git|1700000000|1700000000|volume\n' >> "$HOME/.ai-containers/repos.conf"
: > "$VOLS/ai-containers-repo-nosrc"
printf 'ai-containers.repo=nosrc\nai-containers.type=git\n' > "$VOLS/ai-containers-repo-nosrc.labels"
: > "$VOLS/ai-containers-repo-bare"
: > "$VOLS/ai-containers-repo-notype"
printf 'ai-containers.repo=notype\nai-containers.source=git@x:notype.git\n' > "$VOLS/ai-containers-repo-notype.labels"
run_repo reindex
r32_tail='     and a label cannot be added to a volume; it is not indexed. To index it, re-create it:'
check "reindex names the label a volume lacks, and that it must be re-created (REPO-32)" \
  "skip nosrc: volume \"ai-containers-repo-nosrc\" has no ai-containers.source label (made by an older version?),
$r32_tail
     ./repo.sh rm nosrc, then ./repo.sh add nosrc <its source>" "$(grep -A2 '^skip nosrc:' "$ERR")"
check "  … and both labels, when it has neither" \
  "skip bare: volume \"ai-containers-repo-bare\" has no ai-containers.type or ai-containers.source label (made by an older version?),
$r32_tail
     ./repo.sh rm bare, then ./repo.sh add bare <its source>" "$(grep -A2 '^skip bare:' "$ERR")"
check "  … a registered repo's entry is kept" \
  "     and a label cannot be added to a volume; it is not indexed, and its registry entry is kept. To index it, re-create it:
     ./repo.sh rm cluster, then ./repo.sh add cluster <its source>" "$(grep -A2 '^skip cluster:' "$ERR" | tail -2)"
check "  … a name holding -- is re-added under another" \
  '     ./repo.sh rm old--x, then ./repo.sh add <a new name, with no "--"> <its source>' "$(grep -A2 '^skip old--x:' "$ERR" | tail -1)"
check "  … and a name rm refuses is removed with docker, its registry line by hand" \
  "     docker volume rm ai-containers-repo-My_Repo, then ./repo.sh add <a new name> <its source>
     Its line in $HOME/.ai-containers/repos.conf is one ./repo.sh rm cannot remove: delete it there." \
  "$(grep -A3 '^skip My_Repo:' "$ERR" | tail -2)"
check "  … and only when the registry lists it" \
  '     docker volume rm ai-containers-repo-Bad_One, then ./repo.sh add <a new name> <its source>' \
  "$(grep -A3 '^skip Bad_One:' "$ERR" | sed -n '3,4p' | grep -v '^skip ')"
check "  … and the type label, when that is the one it lacks" \
  'skip notype: volume "ai-containers-repo-notype" has no ai-containers.type label (made by an older version?),' "$(grep '^skip notype:' "$ERR")"
! grep -q 'repo.sh sync' "$ERR" && [[ -z "$(grep -E '^(nosrc|bare|notype)\|' "$HOME/.ai-containers/repos.conf")" ]] \
  && grep -qxF 'cluster|git|git@x:cluster.git|1700000000|1700000000|volume' "$HOME/.ai-containers/repos.conf" \
  && pass "  … advising no sync, and indexing none of them" \
  || fail "  … reindex of unlabelled volumes (err: $(tr '\n' ' ' < "$ERR"))"

# REPO-26: the registry splits fields at '|': a source holding one is refused,
# before anything is registered or made.
setup_empty_world
mkdir -p "$TMP/pipe|src" "$TMP/pipe"
run_repo add pipe "$TMP/pipe|src"
if [[ "$RC" -ne 0 ]] && grep -q 'holds a | or a line break' "$ERR" && ! grep -q '^pipe|' "$HOME/.ai-containers/repos.conf" \
   && ! grep -q '^volume create' "$DOCKER_LOG"; then
  pass "add refuses a source path holding | (REPO-26)"
else
  fail "add with a source holding | (rc=$RC; err: $(tr '\n' ' ' < "$ERR"); registry: $(cat "$HOME/.ai-containers/repos.conf"))"
fi
run_repo add pipeurl 'https://example.invalid/a|b.git'
[[ "$RC" -ne 0 ]] && grep -q 'holds a | or a line break' "$ERR" && ! grep -q '^volume create' "$DOCKER_LOG" \
  && pass "  … and a git URL holding one" || fail "  … add with a URL holding | (rc=$RC; err: $(tr '\n' ' ' < "$ERR"))"

# REPO-27: a first clone that fails removes the empty volume it was made for, so
# the next run seeds it again: from add, and from a sync that re-seeds.
setup_empty_world
FAKE_CLONE_FAILS=1 run_repo add newrepo git@example.invalid:new.git
if [[ "$RC" -ne 0 && ! -f "$VOLS/ai-containers-repo-newrepo" ]] && grep -q '^volume rm ai-containers-repo-newrepo$' "$DOCKER_LOG" \
   && ! grep -q '^newrepo|' "$HOME/.ai-containers/repos.conf" && grep -q 'is removed again' "$ERR"; then
  pass "add whose first clone fails removes the volume it made and registers nothing (REPO-27)"
else
  fail "add with a failing clone (rc=$RC; vols: $(ls "$VOLS" | tr '\n' ' '); err: $(tr '\n' ' ' < "$ERR"))"
fi
setup_world
rm -f "$VOLS/ai-containers-repo-cluster" "$VOLS/ai-containers-repo-cluster.labels"
FAKE_CLONE_FAILS=1 run_repo sync cluster
if [[ "$RC" -ne 0 && ! -f "$VOLS/ai-containers-repo-cluster" ]] && ! grep -q 'OK: cluster synced' "$OUT"; then
  pass "  … and so does a sync that re-seeds a missing base volume"
else
  fail "  … sync re-seed with a failing clone (rc=$RC; vols: $(ls "$VOLS" | tr '\n' ' '))"
fi
setup_world
rm -f "$VOLS/ai-containers-repo-cluster" "$VOLS/ai-containers-repo-cluster.labels"
FAKE_CLONE_FAILS=1 run_repo reset cluster --yes
if [[ "$RC" -ne 0 && ! -f "$VOLS/ai-containers-repo-cluster" ]] && ! grep -q 'OK: cluster reset' "$OUT"; then
  pass "  … and a reset that re-seeds one"
else
  fail "  … reset re-seed with a failing clone (rc=$RC; vols: $(ls "$VOLS" | tr '\n' ' '))"
fi

# REPO-8: the summary the user approves names the stash and the tags reset
# drops, and counts what is on no remote in its WARNING; a tag the remote has
# (the clone brings it back) is not listed.
setup_world
HELPER_LOSSES=1 run_repo reset docs --yes
grep -qF 'DROP the stash (2 entr(y/ies))' "$OUT" && grep -qF 'DROP tag onpushed — not on the remote (the commit it marks is kept by the remote, on a branch or tag)' "$OUT" \
  && grep -qF 'DROP tag lonely — not on the remote, and the commit it marks is on no remote branch or tag' "$OUT" && ! grep -q 'tag v1' "$OUT" \
  && grep -qF 'DROP tag murky — whether the remote has it, or its commit, is unknown' "$OUT" \
  && grep -q 'WARNING: 6 item(s) above' "$OUT" \
  && pass "reset's summary names the stash and the tags it drops, and counts what is lost" \
  || fail "reset's summary of a stash and tags ($(grep -E 'DROP|WARNING' "$OUT" | tr '\n' ';'))"

# REPO-15: a tag the remote has at another object is replaced, not dropped, and
# is at risk only when the remote does not keep the commit it marked.
setup_world
HELPER_MOVED=1 run_repo reset docs --yes
grep -qF "REPLACE tag mvkept with the remote's, which marks another commit (this one's commit is kept by the remote)" "$OUT" \
  && grep -qF "REPLACE tag mvlost with the remote's, which marks another commit — this one's commit is on no remote branch or tag  <-- lost" "$OUT" \
  && grep -qF "REPLACE tag mvmurky with the remote's, which marks another commit — whether the remote keeps this one's commit is unknown" "$OUT" \
  && grep -qF "REPLACE tag retyped with the remote's, which marks the same commit" "$OUT" \
  && ! grep -q 'DROP tag mv' "$OUT" && grep -q 'WARNING: 5 item(s) above' "$OUT" \
  && pass "reset's summary says a moved tag is replaced, and counts it only when its commit is lost" \
  || fail "reset's summary of moved tags ($(grep -E 'tag mv|WARNING' "$OUT" | tr '\n' ';'))"

# REPO-16: an inspection with no END record was cut short, so what it did not
# report is unknown: said so, and counted at risk.
setup_world
HELPER_NO_END=1 run_repo reset docs --yes
grep -qF 'INSPECTION CUT SHORT — branches, the stash and tags it did not report are unknown' "$OUT" \
  && grep -q 'WARNING: 4 item(s) above' "$OUT" \
  && pass "reset's summary flags an inspection that was cut short, and counts it at risk" \
  || fail "reset's summary of a cut-short inspection ($(grep -E 'CUT|WARNING' "$OUT" | tr '\n' ';'))"
setup_world
run_repo reset docs --yes
! grep -q 'CUT SHORT' "$OUT" && pass "  … and says nothing of it when the inspection finished" \
  || fail "a finished inspection was flagged as cut short"

# REPO-5: reset removes git repositories inside the checkout, so its summary
# names each one and counts it at risk.
setup_world
HELPER_NESTED=1 run_repo reset docs --yes
grep -qF 'REMOVE vendor/lib/.git — a git repository inside the checkout' "$OUT" \
  && grep -qF 'REMOVE 3 more git repositories inside the checkout' "$OUT" && grep -q 'WARNING: 7 item(s) above' "$OUT" \
  && pass "reset's summary names the nested repositories it removes, and counts them" \
  || fail "reset's summary of nested repositories ($(grep -E 'REMOVE|WARNING' "$OUT" | tr '\n' ';'))"

# The primary branch is moved to the remote's tip, so its own unpushed commits
# are lost like a deleted branch's: named and counted, never skipped.
setup_world
HELPER_MAIN_UNPUSHED=2 run_repo reset docs --yes
grep -qF "MOVE main to the remote's tip — 2 commit(s) not on any remote" "$OUT" && grep -q 'WARNING: 4 item(s) above' "$OUT" \
  && pass "reset names and counts the primary branch's own unpushed commits" \
  || fail "reset's summary of the primary branch's unpushed commits ($(grep -E 'main|WARNING' "$OUT" | tr '\n' ';'))"
setup_world
run_repo reset docs --yes
! grep -q 'MOVE main' "$OUT" && pass "  … and says nothing of it when the primary branch is pushed" \
  || fail "  … a pushed primary branch was reported as moved"

# ── AND THE CONVERSE: a reset that FAILED must not report success ─────────────
# repo.sh runs under `set -euo pipefail`, so reset_one's non-zero return does
# propagate even though cmd_reset discards it — verified against the real
# script, not assumed from reading the loop. That makes :232 a live guard, and
# flipping its `return 1` would make a failed destructive operation silent.
setup_world
export HELPER_RESET_FAILS=1
run_repo reset docs --yes
if [[ "$RC" -ne 0 ]]; then
  pass "a git reset that failed inside the seed container exits non-zero"
else
  fail "a failed git reset reported success (stdout: $(tr '\n' ' ' < "$OUT"))"
fi
grep -q 'OK: reset complete' "$OUT" \
  && fail "repo.sh printed 'OK: reset complete.' after the reset had failed" \
  || pass "repo.sh does not claim the reset completed after it failed"
unset HELPER_RESET_FAILS
# …and the working copies survive it: they were removed before the base
# volume's reset, and lost when it then failed (review of the REPO-22 fix).
setup_world
HELPER_RESET_FAILS=1 run_repo reset docs --yes
check "a reset that failed removes no working copy" "" "$(removed)"
# Likewise a re-seed whose first clone fails (a git repo whose base volume is
# gone, offline).
setup_world
rm -f "$VOLS/ai-containers-repo-docs" "$VOLS/ai-containers-repo-docs.labels"
FAKE_CLONE_FAILS=1 run_repo reset docs --yes
if [[ "$RC" -ne 0 && -f "$VOLS/ai-containers-repo-docs--wc-projA" && -f "$VOLS/ai-containers-repo-docs--wc-projB" ]]; then
  pass "  … nor does a re-seed whose clone fails"
else
  fail "  … a failed re-seed removed working copies (rc=$RC; vols: $(ls "$VOLS" | tr '\n' ' '))"
fi

# ── THE CONSENT GATE, ON A REAL TTY ──────────────────────────────────────────
# Every case above feeds stdin from /dev/null, so `[[ -t 0 ]]` is false and
# repo.sh takes its NON-INTERACTIVE refusal branch. The interactive branch —
# `read -r -p "…Type 'yes' to confirm: "` then `[[ "$reply" == "yes" ]]` — was
# therefore unreachable from this file, and nothing anywhere asserted the one
# thing it decides: that answering NO leaves the data alone.
#
# That is not a small gap. Measured 2026-08-30, twelve surviving mutants sit on
# those three lines (repo.sh: `{ echo "Aborted."; exit 1; }`, once each in
# `rm`, `reset` and `gc`), four
# operators each. The `return-flip` one only mislabels the exit status. The
# `cond-negate` one INVERTS THE COMPARISON: the user types "no" and the
# destructive command proceeds anyway — deleting a repo'"'"'s base volume and its
# working copies, discarding local state and branches, removing copies that may
# hold uncommitted work. This file exists for exactly that assertion.
#
# THE YES CASE GUARDS THE NO CASE'"'"'S PREMISE, and that pairing is load-bearing.
# Measured: with NO input at all, the prompt reads EOF and repo.sh aborts —
# indistinguishable from a correct "no". So a lone "answering no destroys
# nothing" assertion would pass against a completely broken harness. The yes
# case can only pass if the answer genuinely arrived, so it is what makes the
# no case mean something.
if ! command -v script >/dev/null 2>&1; then
  printf 'SKIP: no script(1) on this host, so the consent prompts cannot be reached\n'
else
  # THE ANSWER IS SENT WHEN THE PROMPT APPEARS, NOT AFTER A FIXED SLEEP.
  # A `sleep 1` here would be a load-sensitive assertion inside an oracle, which
  # is the F30/F32 shape this repo has already paid for twice: under load the
  # answer arrives before the prompt, `read` takes EOF, the yes case fails, and
  # the tier reads that as a KILL. Polling the transcript instead is bounded
  # (30s), adapts to an arbitrarily slow prompt — verified against a fixture
  # lagging 2s, where it waited 2.75s — and is FASTER in the common case:
  # 0.42s against the 1.4s the fixed sleep cost.
  answer_when_prompted() {   # <answer> <transcript> — write once the prompt is up
    local ans="$1" out="$2" i=0
    while (( i < 600 )); do grep -q 'confirm:' "$out" 2>/dev/null && break; sleep 0.05; i=$((i+1)); done
    printf '%s\n' "$ans"
    # Hold the pipe open until the child has echoed it. Closing stdin the
    # instant after the write can reach `read` as EOF under load.
    i=0
    while (( i < 200 )); do grep -q "confirm: $ans" "$out" 2>/dev/null && break; sleep 0.05; i=$((i+1)); done
    sleep 0.1
  }
  run_repo_pty() {   # <answer> <args…> — repo.sh on a real tty; sets RC, OUT
    local ans="$1"; shift
    OUT="$TMP/out.txt"; : > "$OUT"
    # NOT piped through `tr -d '\r'`: that would replace repo.sh's exit status
    # with tr's, and the status is precisely what these mutants damage. Strip
    # after capturing instead.
    answer_when_prompted "$ans" "$OUT" \
      | ( export PATH="$FAKE_BIN:$PATH"; p_pty bash "$REPO_SH" "$@" ) > "$OUT" 2>&1
    RC=$?
  }
  # `gc` takes no name; the other two act on `docs`.
  for spec in "rm docs" "reset docs" "gc"; do
    # shellcheck disable=SC2086
    set -- $spec
    verb="$1"

    setup_world
    run_repo_pty yes "$@"
    if [[ "$RC" -eq 0 ]]; then
      pass "\`$verb\` answered YES on a tty succeeds"
    else
      fail "\`$verb\` answered YES on a tty succeeds (rc=$RC, out: $(tr -d '\r' < "$OUT" | tr '\n' ' '))"
    fi
    # The premise the no case rests on: the answer reached the prompt. A pty
    # echoes what it is fed, so the reply appears in the transcript AFTER the
    # prompt — which is also what shows `read` blocked rather than consuming
    # buffered input.
    if grep -q "confirm: yes" <(tr -d '\r' < "$OUT"); then
      pass "  … and the transcript shows the answer arriving after the prompt"
    else
      fail "  … and the transcript shows the answer arriving after the prompt (out: $(tr -d '\r' < "$OUT" | tr '\n' ' '))"
    fi
    yes_removed="$(removed)"
    if [[ -n "$yes_removed" ]]; then
      pass "  … and it destroys what it asked about"
    else
      fail "  … and it destroys what it asked about — nothing was removed, so the NO case below would prove nothing"
    fi

    setup_world
    run_repo_pty no "$@"
    if [[ "$RC" -ne 0 ]]; then
      pass "\`$verb\` answered NO on a tty exits non-zero"
    else
      fail "\`$verb\` answered NO on a tty exits non-zero (rc=$RC)"
    fi
    # THE ASSERTION THIS BLOCK EXISTS FOR.
    check "\`$verb\` answered NO DESTROYS NOTHING" "" "$(removed)"
  done
fi

# ── sync_from_path: the one function nothing ever executed (backlog F1) ───────
# Measured 2026-08-29 by instrumenting every function in repo.sh and running the
# three repo test files: 21 of its 22 functions run. `sync_from_path` was the
# only one that never did, and the reason is a gap in the FIXTURES rather than
# in the tests — reaching it needs a repo that is `path`-TYPED and
# `volume`-BACKED, and every path repo in this file is bind-backed, which
# sync_one answers with "nothing to sync" before it gets there.
#
# That combination is not exotic. On Linux `auto` registers a path repo as a
# bind alias, but on macOS it cannot — bind mounts are the thing repo volumes
# exist to avoid there — so on a Mac EVERY path repo is volume-backed and every
# `repo.sh sync` of one runs this function. The single unexecuted function was
# the one an entire platform takes on its normal path.
#
# It also deletes. `rsync -a --delete /src/ /dst/` mirrors, so the guard below
# is not a nicety: with the source gone and the guard removed, the mirror runs
# from nothing and the volume's contents are what gets deleted.
setup_path_world() {
  export HOME="$TMP/home"; rm -rf "$HOME"; mkdir -p "$HOME/.ai-containers"
  ( umask 077; printf '%s\n' "$OWN_KEY" > "$HOME/.ai-containers/project-id.key" )
  rm -rf "$VOLS"; mkdir -p "$VOLS"; : > "$DOCKER_LOG"; : > "$INUSE"
  : > "$VOLS/ai-containers-repo-localvol"
  rm -rf "$TMP/pathsrc"; mkdir -p "$TMP/pathsrc"
  printf 'real content\n' > "$TMP/pathsrc/FILE"
  # `add` RESOLVES the source before it records it, and sync takes no other path: so the registry has
  # the physical one — which is NOT $TMP/pathsrc whenever TMPDIR contains a
  # symlink. That is the ordinary case on macOS (/var → /private/var) and it is
  # what the suite's symlinked-TMPDIR arm exists to catch; asserting against the
  # unresolved value passes on an ordinary Linux host and fails on every Mac.
  #
  # p_realdir, not readlink -f: resolve_path itself uses readlink -f, and
  # canonicalising the EXPECTED value with the same primitive as the code under
  # test is `assert f(x) == f(x)`. p_realdir reaches the same physical answer
  # through `cd` + `pwd -P`, a different mechanism.
  PATHSRC_REAL="$(p_realdir "$TMP/pathsrc")"
  printf 'localvol|path|%s|1700000000|1700000000|volume\n' "$PATHSRC_REAL" > "$HOME/.ai-containers/repos.conf"
}
# The `docker run` lines only — `volume inspect` also names the volume, and a
# grep over the whole log would pass on that instead of on the mirror.
# NOT a second definition of runs(). The one at the top of this file strips the
# leading `run ` (`sed -n 's/^run //p'`) and run_has() consumes that shape;
# redefining it here to KEEP the prefix changed what every later caller received
# while run_has() still expected the old form. Renamed instead, so the two
# shapes are two names.
runs_raw() { grep '^run ' "$DOCKER_LOG"; }
# Captured FIRST, then matched from a here-string. `runs | grep -q …` would be a
# producer piped into `grep -q` under pipefail — the shape
# tests/test-grep-q-pipelines.sh forbids, because grep exits on its first match,
# the producer dies 141 on the broken pipe, and pipefail promotes that over
# grep's success. A regression guard written that way reports "no defect" at
# exactly the moment the defect returns.
# -F: the argument is a PATH, and `tmp.XXXXXXXXXX` contains dots that a basic
# regular expression reads as "any character" — so a near-miss path would match.
has_run() { local out; out="$(runs_raw)"; grep -qF -- "$1" <<<"$out"; }

# 1. The happy path reaches the mirror at all, and mounts BOTH ends of it.
setup_path_world
run_repo sync localvol
check "a path-typed, volume-backed repo syncs successfully" "0" "$RC"
if has_run "-v $PATHSRC_REAL:/src:ro"; then
  pass "the mirror mounts the host source at /src, READ-ONLY"
else
  fail "the mirror mounts the host source at /src read-only — got: $(runs | head -1)"
fi
if has_run "-v ai-containers-repo-localvol:/dst"; then
  pass "the mirror mounts the repo's own volume at /dst"
else
  fail "the mirror mounts the repo's own volume at /dst — got: $(runs | head -1)"
fi
# `:ro` is the whole reason a sync cannot damage the developer's checkout. As a
# separate assertion from the mount above, because a mount without it would
# still satisfy that one.
if has_run ":/src:ro"; then
  pass "the source mount carries :ro, so a sync can never write to the host tree"
else
  fail "the source mount carries :ro — got: $(runs | head -1)"
fi
check "the host source file is untouched by a sync" "real content" "$(cat "$TMP/pathsrc/FILE" 2>/dev/null)"

# 1a. The recorded path is the folder's own. A link that stands there by now, or above it, is somebody
#     else's word for what goes into the volume, which containers get: a container that can write above
#     the folder had the user's next sync copy any folder of the host into it.
for turned in pathsrc above; do
  setup_path_world
  if [[ "$turned" == above ]]; then
    mkdir -p "$TMP/above/pathsrc" "$TMP/other/pathsrc"; sed -i.bak "s|$PATHSRC_REAL|$(p_realdir "$TMP/above/pathsrc")|" "$HOME/.ai-containers/repos.conf"; rm -f "$HOME/.ai-containers/repos.conf.bak"
  else mkdir -p "$TMP/other"; fi
  for how in sync "reset --yes"; do
    : > "$DOCKER_LOG"; mv "$TMP/$turned" "$TMP/was"; ln -s "$TMP/other" "$TMP/$turned"
    # shellcheck disable=SC2086  # two words
    run_repo $how localvol
    [[ "$RC" != 0 ]] && ! has_run ":/src:ro" && grep -qF "is not the folder that was added as \"localvol\": $(p_realdir "$TMP")/$turned is a link now." "$ERR" \
      && pass "${how%% *}: a link in the place of the source ($turned): nothing is copied, and that is said" || fail "${how%% *}: a link in the place of the source ($turned): nothing is copied, and that is said (rc=$RC; $(runs | head -1); $(tr '\n' ' ' < "$ERR"))"
    ! grep -qF "$(p_realdir "$TMP/other")" "$ERR" && pass "  … not where it leads, as if that were the path to take" || fail "  … not where it leads, as if that were the path to take: $(cat "$ERR")"
    rm "$TMP/$turned"; mv "$TMP/was" "$TMP/$turned"
  done
  rm -rf "$TMP/above" "$TMP/other"
done
# Where its volume has to be made anew, that is asked before one is made.
setup_path_world; rm -f "$VOLS/ai-containers-repo-localvol"; mkdir -p "$TMP/other"; mv "$TMP/pathsrc" "$TMP/was"; ln -s "$TMP/other" "$TMP/pathsrc"
run_repo sync localvol
[[ "$RC" != 0 ]] && ! grep -q '^volume create' "$DOCKER_LOG" && grep -qF "is not the folder that was added" "$ERR" \
  && pass "  … and no volume is made for it" || fail "  … and no volume is made for it (rc=$RC; $(grep '^volume' "$DOCKER_LOG" | tr '\n' ' '); $(tr '\n' ' ' < "$ERR"))"
rm "$TMP/pathsrc"; rm -rf "$TMP/was" "$TMP/other"
# Docker looks later, and gets the numbers to compare inside, with a folder of the run's own beside it.
setup_path_world
run_repo sync localvol
has_run "-e AI_SRC_ID=$(p_dev_ino "$PATHSRC_REAL")" && has_run ":/own -e" && [[ "$(runs | head -1)" =~ AI_OWN_ID=[0-9]+\ [0-9]+\  ]] \
  && has_run "-e AI_SRC_BORN=$("$BASH" -c 'source "$1/sandbox-common.sh"; _ac_born "$2/."' _ "$ENGINE_DIR" "$PATHSRC_REAL") " && has_run "-e AI_OWN_BORN=" \
  && { [[ -z "$("$BASH" -c 'source "$1/sandbox-common.sh"; _ac_born "$2/."' _ "$ENGINE_DIR" "$PATHSRC_REAL")" ]] || [[ "$(runs | head -1)" =~ AI_OWN_BORN=[1-9][0-9]*\.[0-9]+ ]]; } \
  && pass "the container is told which folder /src has to be" || fail "the container is told which folder /src has to be: $(runs | head -1)"
check "  … and nothing stays of the run's own folder" "" "$(seeds_left)"
# Where the numbers are others inside, as on a Mac, a second look outside is what there is: what came from
# another folder does not stay in the volume.
for how in "sync localvol" "reset localvol --yes" "add other $PATHSRC_REAL"; do
  setup_path_world; mkdir -p "$TMP/other"
  # shellcheck disable=SC2086  # words
  REPO_BACKEND=volume FAKE_MEANWHILE="mv '$TMP/pathsrc' '$TMP/was'; ln -s '$TMP/other' '$TMP/pathsrc'" run_repo $how
  vol="ai-containers-repo-localvol"; [[ "$how" != add* ]] || vol="ai-containers-repo-other"
  [[ "$RC" != 0 && ! -e "$VOLS/$vol" ]] && grep -qF "What was copied meanwhile can be of another folder." "$ERR" \
    && pass "${how%% *}: another folder there by the end: it fails, and the volume goes" || fail "${how%% *}: another folder there by the end: it fails, and the volume goes (rc=$RC, $(ls "$VOLS" | tr '\n' ' '); $(tr '\n' ' ' < "$ERR"))"
  rm "$TMP/pathsrc"; mv "$TMP/was" "$TMP/pathsrc"; rm -rf "$TMP/other"
done
setup_path_world; mkdir -p "$TMP/other"
FAKE_RM_FAILS=ai-containers-repo-localvol FAKE_MEANWHILE="mv '$TMP/pathsrc' '$TMP/was'; ln -s '$TMP/other' '$TMP/pathsrc'" run_repo sync localvol
[[ "$RC" != 0 ]] && grep -qF 'volume "ai-containers-repo-localvol" must not be used' "$ERR" && grep -qF "docker volume rm ai-containers-repo-localvol" "$ERR" \
  && pass "  … and where docker does not remove it, what to do" || fail "  … and where docker does not remove it, what to do (rc=$RC; $(tr '\n' ' ' < "$ERR"))"
rm "$TMP/pathsrc"; mv "$TMP/was" "$TMP/pathsrc"; rm -rf "$TMP/other"
# A refreshed volume goes for nothing less than that. <what> | <what happens meanwhile> | <how it is told, or ends> | <status> <volume> | <what is said>
turn_src="mv '$TMP/pathsrc' '$TMP/was'; ln -s '$TMP/other' '$TMP/pathsrc'"
while IFS='|' read -r what meanwhile how want says; do
  setup_path_world; mkdir -p "$TMP/other"
  # shellcheck disable=SC2086  # none, one or two of them
  env FAKE_MEANWHILE="$meanwhile" $how "$BASH" "$REPO_SH" sync localvol >"$OUT" 2>"$ERR" </dev/null; RC=$?
  [[ "$RC $([[ -e "$VOLS/ai-containers-repo-localvol" ]] && echo stays || echo goes)" == "$want" && "$(cat "$OUT" "$ERR")" == *"$says"* && -z "$(seeds_left)" ]] \
    && pass "sync: $what: $want" || fail "sync: $what: $want (rc=$RC, $(ls "$VOLS" | tr '\n' ' '), $(seeds_left); $(cat "$OUT" "$ERR" | tr '\n' ' '))"
  rm -rf "$TMP/pathsrc" "$TMP/other" "$TMP/was"
done <<CASES
the folder is gone in the end, as with its disk|mv '$TMP/pathsrc' '$TMP/was'||1 stays|is gone by now
another folder stands there in the end, and no link|mv '$TMP/pathsrc' '$TMP/was'; mv '$TMP/other' '$TMP/pathsrc'||1 goes|can be of another folder
the same, and the copying failed|mv '$TMP/pathsrc' '$TMP/was'|FAKE_COPY_STATUS=23|1 stays|is gone by now
nothing was copied, since docker showed another one|$turn_src|FAKE_COPY_STATUS=94|1 stays|
docker did not start|$turn_src|FAKE_COPY_STATUS=125|1 stays|
docker was lost in the middle|$turn_src|FAKE_COPY_STATUS=125 FAKE_BEGAN=1|1 goes|can be of another folder
it was compared inside, and a link came later|$turn_src|FAKE_SAME=1|0 stays|OK: localvol synced
stopped, with a link there by now|$turn_src|FAKE_STOPPED=1|143 goes|can be of another folder
stopped, and the folder is as it was|:|FAKE_STOPPED=1|143 stays|can be half refreshed
CASES
# A first copy: its volume goes with any failure, and nobody is told that it stays.
setup_path_world; REPO_BACKEND=volume FAKE_MEANWHILE="mv '$TMP/pathsrc' '$TMP/was'" run_repo add other "$PATHSRC_REAL"
[[ "$RC" != 0 && ! -e "$VOLS/ai-containers-repo-other" ]] && grep -q 'is gone by now' "$ERR" && ! grep -q 'stays' "$ERR" \
  && pass "add: the folder is gone in the end: the volume goes, and nothing else is said" || fail "add: the folder is gone in the end: the volume goes, and nothing else is said (rc=$RC; $(cat "$ERR"))"
rm -rf "$TMP/was"
# Stopped while one of several is seeded: the others are left alone.
setup_path_world; mkdir -p "$TMP/pathtwo"; rm -f "$VOLS/ai-containers-repo-localvol"
printf 'two|path|%s|1700000000|1700000000|volume\n' "$(p_realdir "$TMP/pathtwo")" >> "$HOME/.ai-containers/repos.conf"
FAKE_STOPPED=1 run_repo sync --all
[[ "$RC" == 143 ]] && ! has_run "$(p_realdir "$TMP/pathtwo"):/src:ro" && [[ ! -e "$VOLS/ai-containers-repo-localvol" ]] \
  && pass "sync --all, stopped while the first is seeded: its volume goes, and that is the end" || fail "sync --all, stopped while the first is seeded: its volume goes, and that is the end (rc=$RC; $(ls "$VOLS" | tr '\n' ' '); $(cat "$ERR"))"
rm -rf "$TMP/pathtwo"
# What a killed run has left goes after an hour, and nobody else's.
setup_path_world; sleep 300 & alive=$!
for f in "999999999-1-1:202001010000" "999999999-2-2:" "$alive-1-1:202001010000"; do mkdir "$HOME/.ai-containers/.seed-${f%%:*}"; [[ -z "${f#*:}" ]] || touch -t "${f#*:}" "$HOME/.ai-containers/.seed-${f%%:*}"; done
mkdir "$HOME/.ai-containers/.seed-mine-1-1"; : > "$HOME/.ai-containers/.seed-999999999-3-3"; touch -t 202001010000 "$HOME/.ai-containers"/.seed-{mine-1-1,999999999-3-3}
run_repo sync localvol; kill "$alive"
check "what a killed run has left goes after an hour, and nothing that only has such a name" ".seed-$alive-1-1 .seed-999999999-2-2 .seed-999999999-3-3 .seed-mine-1-1" "$(cd "$HOME/.ai-containers" && ls -d .seed-* | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
# add by a path that leads through a link: that is said, since the link can be a container's.
setup_path_world; ln -s "$PATHSRC_REAL" "$TMP/by-link"
REPO_BACKEND=volume run_repo add other "$TMP/by-link"
[[ "$RC" == 0 ]] && grep -qF "/by-link leads through a link to $PATHSRC_REAL, and that folder is added." "$ERR" && pass "add by a link: where it leads is said" || fail "add by a link: where it leads is said (rc=$RC; $(cat "$ERR"))"
rm "$TMP/by-link"
# In front of a .. as well, where cd takes that as text, whether there is such a folder or not.
for f in pathsrc only-there; do
  setup_path_world; mkdir -p "$TMP/far/in" "$TMP/far/$f"; ln -s "$TMP/far/in" "$TMP/by-link"
  REPO_BACKEND=volume run_repo add other "$TMP/by-link/../$f"
  [[ "$RC" == 0 ]] && grep -qF "leads through a link to $(p_realdir "$TMP/far/$f"), and that folder is added." "$ERR" && pass "  … also in front of a .. ($f)" || fail "  … also in front of a .. ($f) (rc=$RC; $(cat "$OUT" "$ERR"))"
  rm "$TMP/by-link"; rm -rf "$TMP/far"
done
setup_path_world; REPO_BACKEND=volume run_repo add other "$PATHSRC_REAL"
! grep -q 'leads through a link' "$ERR" && pass "  … and nothing where there is none" || fail "  … and nothing where there is none: $(cat "$ERR")"
# With --all the others go on, and the end names the one that did not.
setup_path_world; mkdir -p "$TMP/other" "$TMP/pathtwo"; : > "$VOLS/ai-containers-repo-two"
printf 'two|path|%s|1700000000|1700000000|volume\n' "$(p_realdir "$TMP/pathtwo")" >> "$HOME/.ai-containers/repos.conf"
mv "$TMP/pathsrc" "$TMP/was"; ln -s "$TMP/other" "$TMP/pathsrc"
run_repo sync --all
[[ "$RC" != 0 ]] && has_run "$(p_realdir "$TMP/pathtwo"):/src:ro" && grep -qE '^ERROR: not synced: localvol ' "$ERR" \
  && pass "sync --all: the other one is synced, and the end names this one" || fail "sync --all: the other one is synced, and the end names this one (rc=$RC; $(tr '\n' ' ' < "$ERR"))"
grep -qF "./repo.sh rm localvol   then   ./repo.sh add localvol <path>" "$ERR" && pass "  … and it says what to do if the user moved the folder" || fail "  … and it says what to do if the user moved the folder: $(cat "$ERR")"
rm "$TMP/pathsrc"; mv "$TMP/was" "$TMP/pathsrc"; rm -rf "$TMP/other" "$TMP/pathtwo"

# 1b. REPO-34: a :rw attachment is the base volume itself, which the mirror
#     rewrites: not while a running container mounts it read-write (as a git
#     repo's helper refuses), for sync and reset alike, and the NOTE says sync
#     updates a :rw attachment.
setup_path_world
export INUSE_RW="$TMP/inuse-rw.txt"
printf 'ai-containers-repo-localvol\n' > "$INUSE"; printf 'ai-containers-repo-localvol\n' > "$INUSE_RW"
run_repo sync localvol
if [[ "$RC" != 0 ]] && grep -qF 'volume ai-containers-repo-localvol is mounted read-write by a running container' "$ERR" && ! has_run ":/dst"; then
  pass "sync mirrors nothing over a path volume a running container mounts read-write (REPO-34)"
else
  fail "sync of a read-write-mounted path volume (rc=$RC; stderr: $(tr '\n' ' ' < "$ERR"); runs: $(runs_raw | head -1))"
fi
setup_path_world; printf 'ai-containers-repo-localvol\n' > "$INUSE"; printf 'ai-containers-repo-localvol\n' > "$INUSE_RW"
run_repo reset localvol --yes
if [[ "$RC" != 0 ]] && grep -qF 'is mounted read-write by a running container' "$ERR" && ! has_run ":/dst"; then
  pass "  … nor does reset"
else
  fail "reset of a read-write-mounted path volume (rc=$RC; stderr: $(tr '\n' ' ' < "$ERR"))"
fi
setup_path_world; printf 'ai-containers-repo-localvol\n' > "$INUSE"; : > "$INUSE_RW"
run_repo sync localvol
if [[ "$RC" == 0 ]] && has_run ":/dst" && grep -qF 'NOTE: a :rw attachment is the base volume itself, which sync updates.' "$OUT" \
   && ! grep -qF ':rw / :rwcopy working copies are NOT updated' "$OUT"; then
  pass "  … a read-only mount does not stop it, and the NOTE says sync updates a :rw attachment"
else
  fail "a read-only-mounted path volume, or the NOTE (rc=$RC; out: $(tr '\n' ' ' < "$OUT"))"
fi
unset INUSE_RW
# … nor where docker cannot say whether a container mounts it (a failed listing
# read as "none" and the mirror ran; review of the REPO-34 fix).
setup_path_world
FAKE_PS_FAILS=1 run_repo sync localvol
if [[ "$RC" != 0 ]] && grep -qF 'docker could not say whether a running container mounts volume ai-containers-repo-localvol' "$ERR" && ! has_run ":/dst"; then
  pass "  … nor where docker cannot list the containers that mount it"
else
  fail "sync with a failing docker ps (rc=$RC; stderr: $(tr '\n' ' ' < "$ERR"))"
fi
# A container docker lists and then cannot inspect: still running, docker cannot
# say, refused; gone (they run --rm), it mounts nothing, and the sync goes on
# (the re-review of REPO-34).
setup_path_world
printf 'ai-containers-repo-localvol\n' > "$INUSE"
FAKE_INSPECT_FAILS=fails run_repo sync localvol
r1="$RC"; e1="$(cat "$ERR")"; h1=0; has_run ":/dst" && h1=1
setup_path_world
printf 'ai-containers-repo-localvol\n' > "$INUSE"
FAKE_INSPECT_FAILS=psfails run_repo sync localvol
r3="$RC"; h3=0; has_run ":/dst" && h3=1
setup_path_world
printf 'ai-containers-repo-localvol\n' > "$INUSE"
FAKE_INSPECT_FAILS=gone run_repo sync localvol
if [[ "$r1" != 0 && "$e1" == *'docker could not say whether a running container mounts volume ai-containers-repo-localvol'* && "$h1" == 0 ]] \
   && [[ "$r3" != 0 && "$h3" == 0 ]] && [[ "$RC" == 0 ]] && has_run ":/dst"; then
  pass "  … a container docker cannot inspect: refused while it runs or cannot be asked about, passed over once gone"
else
  fail "a container docker cannot inspect (running: rc=$r1, mirrored=$h1, err: $e1; unaskable: rc=$r3, mirrored=$h3; gone: rc=$RC, err: $(tr '\n' ' ' < "$ERR"))"
fi
: > "$INUSE"
# reset of a path repo rewrites every file (--ignore-times); sync keeps rsync's
# quick check (REPO-35, its re-review: nothing tested that reset asks for it).
# (The program spans lines of the log; its arguments follow it.)
setup_path_world
run_repo reset localvol --yes
ri=0; has_run ":/dst" && grep -qE -- ' --ignore-times$' "$DOCKER_LOG" && ri=1
setup_path_world
run_repo sync localvol
si=1; has_run ":/dst" && ! grep -qF -- '--ignore-times' "$DOCKER_LOG" && si=0
[[ "$ri" == 1 && "$si" == 0 ]] \
  && pass "reset of a path repo asks the mirror to rewrite every file; sync does not (REPO-35)" \
  || fail "the mirror's --ignore-times (reset asked: $ri; sync asked: $si)"

# A bind-backend repo's :rw is the live checkout, which sync does not touch: no
# NOTE about the base volume after it.
setup_world
run_repo sync localsrc
[[ "$RC" == 0 ]] && ! grep -qF 'NOTE: a :rw attachment is the base volume itself' "$OUT" \
  && pass "  … and the NOTE is not printed after a bind-backend repo's sync" \
  || fail "the NOTE after a bind repo's sync (rc=$RC; out: $(tr '\n' ' ' < "$OUT"))"

# 2. THE GUARD. Source gone → refuse, and above all run NOTHING: the mirror
#    deletes, so mirroring from a vanished source is how a volume gets emptied
#    by the command meant to update it.
setup_path_world
rm -rf "$TMP/pathsrc"
run_repo sync localvol
check "a sync whose source path has vanished fails" "1" "$RC"
if grep -q 'source path no longer exists' "$ERR"; then
  pass "… and says which path, on stderr"
else
  fail "… and says which path, on stderr — got: $(cat "$ERR")"
fi
if has_run ":/dst"; then
  fail "a vanished source must start NO mirror — one ran: $(runs | head -1)"
else
  pass "a vanished source starts no mirror at all, so the volume cannot be emptied"
fi

# 3. `reset` of a path repo routes through the same function
#    (repo.sh: `sync_from_path "$name" "$vol" "$source"`), and
#    that arm has never run either. Same guard, same consequence.
setup_path_world
run_repo reset localvol --yes
check "resetting a path-typed repo succeeds" "0" "$RC"
if has_run "-v ai-containers-repo-localvol:/dst"; then
  pass "reset re-mirrors the path repo into its volume"
else
  fail "reset re-mirrors the path repo into its volume — got: $(runs | tr '\n' ';')"
fi

# ── 33. ensure_seed_image: three refusals, none of which had ever run ────────
# EVERY repo.sh command that touches a volume goes through this function first,
# and on a fresh checkout it is the code that decides whether the machine gets a
# seed helper at all. It was reported as covered by the "22 of 22" execution
# measurement, and it was — but only its FIRST TWO LINES. The fake `docker`
# answered `image inspect` with exit 0 unconditionally, so every run returned at
# the top of repo.sh: `ensure_seed_image()` and the three refusals below were
# never reached by anything. That
# is the difference between a function being EXECUTED and its branches being
# executed, and it is invisible to a per-function instrumentation pass.
#
# Nine surviving mutants lived here. They matter because each refusal guards a
# different way of destroying or corrupting someone's setup: building over a
# pinned image, seeding from a helper that was never built, and — worst —
# continuing past a failed build to run the seed with an image that does not
# exist.
#
# The `docker build` argv, one per line. Its ABSENCE is the assertion in three
# of the four cases below, so it is read the same recorded way as `runs`.
builds() { sed -n 's/^build //p' "$DOCKER_LOG"; }
build_count() { printf '%s' "$(builds | grep -c . || true)"; }

# 33a. The ordinary path: the helper image is already here, so NOTHING is built.
# This is the case that pins the first guard. Invert `docker image inspect` and
# a machine that already has the image builds it again on every single repo
# command — no error, no failure, just a rebuild nobody asked for, which is
# precisely the shape a test asserting only "it worked" cannot see.
setup_world; mkdir -p "$TMP/newsrc"
REPO_BACKEND=volume run_repo add fresh1 "$TMP/newsrc"
check "add exits 0 when the seed image is already present" "0" "$RC"
check "  … and builds NOTHING, because the image is already there" "0" "$(build_count)"

# 33b. REPO_SEED_IMAGE names an image this machine does not have.
# The user pinned a helper deliberately; repo.sh must refuse rather than build
# something else under that name. Asserted three ways, because rc alone would
# also pass if it refused for an unrelated reason.
setup_world; mkdir -p "$TMP/newsrc"
SEED_IMAGE_MISSING=1 REPO_SEED_IMAGE=no-such-seed:v9 REPO_BACKEND=volume \
  run_repo add fresh2 "$TMP/newsrc"
check "add refuses when a PINNED seed image is absent (rc=1)" "1" "$RC"
grep -q 'REPO_SEED_IMAGE' "$ERR" \
  && pass "  … naming REPO_SEED_IMAGE, so the user knows which knob refused" \
  || fail "  … naming REPO_SEED_IMAGE (got: $(tr '\n' ' ' < "$ERR"))"
grep -q 'no-such-seed:v9' "$ERR" \
  && pass "  … and naming the image it looked for" \
  || fail "  … and naming the image it looked for (got: $(tr '\n' ' ' < "$ERR"))"
check "  … and builds NOTHING over the pinned name" "0" "$(build_count)"
check "  … and seeds nothing" "" "$(runs)"

# 33c. No pin, and the seed Dockerfile is missing from the engine directory.
# `seed_dockerfile` is "${_here}/Dockerfile.seed", so posing this needs an
# engine dir without that one file. A symlink farm gives exactly that and
# nothing else: bash does not resolve symlinks in BASH_SOURCE, so `_here`
# resolves to the farm while every file repo.sh sources still reaches the real
# one. A project copy missing this file is not hypothetical — it is what a
# partial sync leaves behind.
FARM="$TMP/engine-no-dockerfile"; rm -rf "$FARM"; mkdir -p "$FARM"
for f in "$ENGINE_DIR"/*; do
  [[ "$(basename "$f")" == "Dockerfile.seed" ]] && continue
  ln -s "$f" "$FARM/$(basename "$f")"
done
if [[ -e "$FARM/Dockerfile.seed" ]]; then
  fail "fixture: the farm still has a Dockerfile.seed, so this case proves nothing"
else
  pass "fixture: an engine directory with no Dockerfile.seed"
  setup_world; mkdir -p "$TMP/newsrc"
  OUT="$TMP/out.txt"; ERR="$TMP/err.txt"
  SEED_IMAGE_MISSING=1 REPO_BACKEND=volume PATH="$FAKE_BIN:$PATH" \
    bash "$FARM/repo.sh" add fresh3 "$TMP/newsrc" >"$OUT" 2>"$ERR" </dev/null
  RC=$?
  check "add refuses when the seed Dockerfile is missing (rc=1)" "1" "$RC"
  grep -q 'Dockerfile.seed' "$ERR" \
    && pass "  … naming the path it looked for" \
    || fail "  … naming the path it looked for (got: $(tr '\n' ' ' < "$ERR"))"
  check "  … and attempts no build" "0" "$(build_count)"
  check "  … and seeds nothing" "" "$(runs)"
fi

# 33c2. The file is taken out of the folder that this script started from before docker gets any path: docker
# reads it later, and an image that another folder's file made would stay, for every project, and run the git
# helper with ~/.ssh and the network.
SE="$TMP/seed-engine"
seed_engine() { rm -rf "$SE" "$SE.was" "$TMP/seed-other"; mkdir -p "$SE" "$TMP/seed-other"; cp -R "$ENGINE_DIR"/*.sh "$ENGINE_DIR/tools.d" "$SE/"; echo 'FROM ours' > "$SE/Dockerfile.seed"; echo 'FROM theirs' > "$TMP/seed-other/Dockerfile.seed"; }
seed_tmp="$TMP/seed-tmp"
# seeding: what is left of its folder goes into LEFT.
seeding() { setup_world; mkdir -p "$TMP/newsrc"; rm -rf "$seed_tmp" "$TMP/build-seen"; mkdir "$seed_tmp"; TMPDIR="$seed_tmp" SEED_IMAGE_MISSING=1 BUILD_SEEN="$TMP/build-seen" REPO_BACKEND=volume REPO_SH="$SE/repo.sh" run_repo add fresh4 "$TMP/newsrc"; LEFT="$(ls -A "$seed_tmp")"; }
seed_engine; seeding
{ IFS= read -r seed_from; IFS= read -r seed_in; seed_file="$(cat)"; } < "$TMP/build-seen"
[[ "$RC" == 0 && "$seed_from" == "$seed_tmp"/ai-containers-seed.* && "$seed_in" == "Dockerfile.seed " && "$seed_file" == "FROM ours" ]] \
  && pass "the seed image is built from a folder of the run's own below TMPDIR, with that one file" || fail "the seed image is built from a folder of the run's own below TMPDIR, with that one file (rc=$RC; from $seed_from: $seed_in: $seed_file; $(cat "$ERR"))"
check "  … which is gone in the end" "" "$LEFT"
SEED_BUILD_FAILS=1 seeding; check "  … also where the build fails" "1 " "$RC $LEFT"
setup_world; mkdir -p "$TMP/newsrc"; TMPDIR="$TMP/no-such" SEED_IMAGE_MISSING=1 REPO_BACKEND=volume REPO_SH="$SE/repo.sh" run_repo add fresh4 "$TMP/newsrc"
[[ "$RC $(build_count) $(grep -c '^ERROR' "$ERR")" == "1 0 1" ]] && grep -qF "ERROR: no temporary folder can be made in $TMP/no-such. No image is built." "$ERR" && ! grep -qE '^(volume create|run)' "$DOCKER_LOG" \
  && pass "  … and with no folder for it, that is said, and is the end" || fail "  … and with no folder for it, that is said, and is the end (rc=$RC; builds: $(build_count); $(cat "$ERR"))"
SEED_BUILD_STOPPED=1 seeding; check "  … and where it is stopped" "" "$LEFT"
[[ "$RC" != 0 && -z "$(runs)" ]] && pass "  … after which nothing is seeded" || fail "  … after which nothing is seeded (rc=$RC; $(runs))"
FAKE_BEFORE_BUILD="mv '$SE' '$SE.was'; ln -s '$TMP/seed-other' '$SE'" seeding
[[ "$RC" != 0 && "$(build_count)" == 0 ]] && grep -qF "it is another folder than at the start" "$ERR" \
  && pass "another folder there by then: nothing is built, and that is said" || fail "another folder there by then: nothing is built, and that is said (rc=$RC; builds: $(build_count); $(cat "$ERR"))"
seed_engine; mv "$SE/Dockerfile.seed" "$SE/real"; ln -s real "$SE/Dockerfile.seed"; seeding
[[ "$RC" != 0 && "$(build_count)" == 0 ]] && grep -qF "$SE/Dockerfile.seed: it has to be a file of its own there, no link" "$ERR" \
  && pass "a link in the file's place: the same" || fail "a link in the file's place: the same (rc=$RC; builds: $(build_count); $(cat "$ERR"))"
check "  … and is the end: no volume is made, and nothing else is asked for that needs the image" "1 " "$(grep -c '^ERROR' "$ERR") $(grep -E '^(volume create|run)' "$DOCKER_LOG")"
rm -rf "$SE" "$SE.was" "$TMP/seed-other" "$seed_tmp"

# 33d. The build itself fails.
# THE MOST DANGEROUS OF THE THREE. The other two refuse before anything has been
# attempted; this one refuses after. Continue past it and repo.sh runs the seed
# container with an image that was never built — so the assertion that carries
# this case is not the exit status, it is that NO seed run followed.
setup_world; mkdir -p "$TMP/newsrc"
SEED_IMAGE_MISSING=1 SEED_BUILD_FAILS=1 REPO_BACKEND=volume \
  run_repo add fresh4 "$TMP/newsrc"
check "add refuses when the seed image fails to build (rc=1)" "1" "$RC"
grep -q 'failed to build' "$ERR" \
  && pass "  … saying the build failed" \
  || fail "  … saying the build failed (got: $(tr '\n' ' ' < "$ERR"))"
check "  … having actually tried once" "1" "$(build_count)"
check "  … and does NOT seed with an image that was never built" "" "$(runs)"

# 33e. …and when the build succeeds, it builds ONCE and then seeds.
# The positive half. Without it every assertion above is satisfied by a repo.sh
# that refuses unconditionally, which is a passing suite and a broken tool.
setup_world; mkdir -p "$TMP/newsrc"
SEED_IMAGE_MISSING=1 REPO_BACKEND=volume run_repo add fresh5 "$TMP/newsrc"
check "add succeeds when the missing image builds (rc=0)" "0" "$RC"
check "  … having built the helper exactly once" "1" "$(build_count)"
if run_has "-v ai-containers-repo-fresh5:/dst"; then
  pass "  … and then seeded into the destination volume"
else
  fail "  … and then seeded into the destination volume — got: $(runs | tr '\n' ';')"
fi

# ── a working copy has no source label of its own ────────────────────────────
# Only base volumes carry ai-containers.source, so git_helper_run on a working
# copy reads the URL from the base volume its ai-containers.repo label names.
# `project.sh rm` inspects working copies, and without this it would refuse them.
setup_world
: > "$VOLS/ai-containers-repo-docs--wc-wcA"
printf 'ai-containers.repo=docs\nai-containers.workcopy=1\nai-containers.launch-dir=/tmp/a\n' \
  > "$VOLS/ai-containers-repo-docs--wc-wcA.labels"
: > "$VOLS/ai-containers-repo-orph--wc-wcA"
printf 'ai-containers.repo=orph\nai-containers.workcopy=1\n' > "$VOLS/ai-containers-repo-orph--wc-wcA.labels"
: > "$VOLS/ai-containers-repo-plain"     # neither a source nor a working copy
: > "$DOCKER_LOG"
(
  export PATH="$FAKE_BIN:$PATH"
  # shellcheck disable=SC1090
  source "$REPO_SH" </dev/null
  set +e
  inspect_git ai-containers-repo-docs--wc-wcA >"$TMP/wc.out" 2>"$TMP/wc.err"; echo "$?" > "$TMP/wc.rc"
)
check "git_helper_run on a working copy succeeds" "0" "$(cat "$TMP/wc.rc" 2>/dev/null)"
if run_has "-e AI_REPO_URL=git@x:docs.git"; then
  pass "git_helper_run on a working copy passes its base volume's recorded URL"
else
  fail "git_helper_run on a working copy passes its base volume's recorded URL — got: $(runs | tr '\n' ';')"
fi

: > "$DOCKER_LOG"
(
  export PATH="$FAKE_BIN:$PATH"
  # shellcheck disable=SC1090
  source "$REPO_SH" </dev/null
  set +e
  inspect_git ai-containers-repo-orph--wc-wcA >"$TMP/wc.out" 2>"$TMP/wc.err"; echo "$?" > "$TMP/wc.rc"
  inspect_git ai-containers-repo-plain >>"$TMP/wc.out" 2>>"$TMP/wc.err"; echo "$?" >> "$TMP/wc.rc"
)
check "git_helper_run refuses a working copy whose base volume records no URL (rc 1) and a plain volume too" \
  "1 1" "$(tr '\n' ' ' < "$TMP/wc.rc" | sed 's/ $//')"
check "  … and runs no container" "" "$(runs)"

# A working copy whose same-named base volume belongs to ANOTHER repo (nested
# REPO_VOLUME_PREFIX collision, REPO-11) must not borrow that repo's URL.
: > "$VOLS/ai-containers-repo-clash"
printf 'ai-containers.repo=someone-else\nai-containers.source=git@x:other.git\n' > "$VOLS/ai-containers-repo-clash.labels"
: > "$VOLS/ai-containers-repo-clash--wc-wcA"
printf 'ai-containers.repo=clash\nai-containers.workcopy=1\n' > "$VOLS/ai-containers-repo-clash--wc-wcA.labels"
: > "$DOCKER_LOG"
(
  export PATH="$FAKE_BIN:$PATH"
  # shellcheck disable=SC1090
  source "$REPO_SH" </dev/null
  set +e
  inspect_git ai-containers-repo-clash--wc-wcA >/dev/null 2>&1; echo "$?" > "$TMP/wc.rc"
)
check "git_helper_run refuses a working copy whose base volume belongs to another repo (rc 1)" "1" "$(cat "$TMP/wc.rc")"
check "  … and runs no container" "" "$(runs)"

# A volume that is no working copy, with no source label of its own, does not
# borrow the URL of the repo its repo label names: only a working copy takes its
# base volume's (GAP-2 repo.sh, batch 3).
: > "$VOLS/ai-containers-repo-stray"
printf 'ai-containers.repo=docs\n' > "$VOLS/ai-containers-repo-stray.labels"
: > "$DOCKER_LOG"; rm -f "$TMP/wc.rc"
(
  export PATH="$FAKE_BIN:$PATH"
  # shellcheck disable=SC1090
  source "$REPO_SH" </dev/null
  set +e
  inspect_git ai-containers-repo-stray >/dev/null 2>&1; echo "$?" > "$TMP/wc.rc"
)
check "git_helper_run refuses a volume that is no working copy, whose repo label names a repo with a URL (rc 1)" "1" "$(cat "$TMP/wc.rc")"
check "  … and runs no container" "" "$(runs)"

# ── 34. a failure is reported as one (GAP-2 repo.sh, batch 2) ────────────────
# GAP-2's measurement of repo.sh (2026-12-06) found each of these failures free
# to be reported as success: nothing read the exit status of the step that
# failed, or what was said about it.
b2_reg() { grep -E "^$1\|" "$HOME/.ai-containers/repos.conf"; }

# add: a volume docker will not make ends the add before any copy.
setup_empty_world
FAKE_CREATE_FAILS=1 run_repo add newrepo git@x:newrepo.git
[[ "$RC" -ne 0 ]] && [[ -z "$(b2_reg newrepo)" ]] && ! grep -qF 'git clone' "$DOCKER_LOG" && ! grep -q '^OK' "$OUT" \
  && grep -q '^volume create .*ai-containers-repo-newrepo$' "$DOCKER_LOG" \
  && pass "add: a volume docker will not make fails the add, before any clone, and registers nothing" \
  || fail "add: a volume docker will not make (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); log: $(tr '\n' ';' < "$DOCKER_LOG"))"

# add: a path repo whose first copy fails is removed again, as a git repo whose
# first clone fails is (REPO-27).
setup_empty_world
mkdir -p "$TMP/b2src"
REPO_BACKEND=volume FAKE_COPY_FAILS=1 run_repo add pathy "$TMP/b2src"
[[ "$RC" -ne 0 && ! -f "$VOLS/ai-containers-repo-pathy" ]] && grep -q '^volume rm ai-containers-repo-pathy$' "$DOCKER_LOG" \
  && [[ -z "$(b2_reg pathy)" ]] && grep -q 'is removed again' "$ERR" \
  && pass "add: a path repo whose first copy fails removes the volume it made and registers nothing" \
  || fail "add: a path repo whose first copy fails (rc=$RC; err: $(tr '\n' ' ' < "$ERR"); registry: $(b2_reg pathy))"
REPO_BACKEND=volume run_repo add pathy "$TMP/b2src"
[[ "$RC" -eq 0 && -f "$VOLS/ai-containers-repo-pathy" && -n "$(b2_reg pathy)" ]] \
  && pass "  … control: with the copy working, the same add seeds and registers it" \
  || fail "  … control: the add with the copy working (rc=$RC; err: $(tr '\n' ' ' < "$ERR"))"

# sync and reset of a volume-backed path repo whose copy fails: not synced, not
# reset, its working copy kept, its registry line as it was.
b2_path_world() {
  setup_path_world
  printf 'ai-containers.repo=localvol\nai-containers.type=path\nai-containers.source=%s\n' "$TMP/pathsrc" \
    > "$VOLS/ai-containers-repo-localvol.labels"
  : > "$VOLS/ai-containers-repo-localvol--wc-projA"
  printf 'ai-containers.repo=localvol\nai-containers.launch-dir=/tmp/projA\nai-containers.owner=%s\n' "$OWN_ID" \
    > "$VOLS/ai-containers-repo-localvol--wc-projA.labels"
}
b2_path_world
b2_line="localvol|path|$PATHSRC_REAL|1700000000|1700000000|volume"
FAKE_COPY_FAILS=1 run_repo sync localvol
[[ "$RC" -ne 0 ]] && grep -qF 'not synced: localvol' "$ERR" && ! grep -qF 'OK: localvol synced' "$OUT" \
  && [[ "$(b2_reg localvol)" == "$b2_line" ]] \
  && pass "sync: a path repo whose copy fails is named not synced, its registry line kept" \
  || fail "sync: a path repo whose copy fails (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"); line: $(b2_reg localvol))"
b2_path_world
run_repo sync localvol
[[ "$RC" -eq 0 ]] && grep -qF 'OK: localvol synced.' "$OUT" && [[ "$(b2_reg localvol)" != "$b2_line" ]] \
  && pass "  … control: with the copy working, the same sync says OK and records the sync" \
  || fail "  … control: the sync with the copy working (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
b2_path_world
FAKE_COPY_FAILS=1 run_repo reset localvol --yes
[[ "$RC" -ne 0 && -f "$VOLS/ai-containers-repo-localvol--wc-projA" ]] && grep -qF 'not reset: localvol' "$ERR" \
  && ! grep -q 'OK: localvol reset' "$OUT" && [[ "$(b2_reg localvol)" == "$b2_line" ]] \
  && pass "reset: a path repo whose copy fails is named not reset, its working copy and registry line kept" \
  || fail "reset: a path repo whose copy fails (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
b2_path_world
run_repo reset localvol --yes
[[ "$RC" -eq 0 && ! -f "$VOLS/ai-containers-repo-localvol--wc-projA" ]] && grep -qF 'OK: localvol reset to a clean state.' "$OUT" \
  && pass "  … control: with the copy working, the same reset removes the working copy and says so" \
  || fail "  … control: the reset with the copy working (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"

# A registry that cannot be written after the volume was synced or reset: the
# record is not updated, so the repo is named, and the run exits non-zero.
# By a mktemp that fails where it is asked for no place: a Mac's goes past a TMPDIR that is not there (TST-78).
mkdir "$TMP/no-mktemp"; printf '#!/bin/sh\ncase "$*" in ""|-d) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v mktemp)" > "$TMP/no-mktemp/mktemp"; chmod +x "$TMP/no-mktemp/mktemp"
setup_world
PATH="$TMP/no-mktemp:$PATH" run_repo sync docs
[[ "$RC" -ne 0 ]] && grep -qF 'registry record for docs not written' "$ERR" && grep -qF 'not synced: docs' "$ERR" \
  && ! grep -qF 'OK: docs synced' "$OUT" \
  && pass "sync: a registry it cannot write names the repo not synced" \
  || fail "sync: a registry it cannot write (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
setup_world
PATH="$TMP/no-mktemp:$PATH" run_repo reset docs --yes
[[ "$RC" -ne 0 ]] && grep -qF 'registry record for docs not written' "$ERR" && grep -qF 'not reset: docs' "$ERR" \
  && ! grep -qF 'OK: docs reset' "$OUT" \
  && pass "reset: a registry it cannot write names the repo not reset" \
  || fail "reset: a registry it cannot write (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"

# sync of a git repo whose volume a running container mounts read-write: the
# helper refuses, and the repo is not synced (reset says so above, section 8b').
setup_world
export INUSE_RW="$TMP/inuse-rw.txt"
printf 'ai-containers-repo-docs\n' > "$INUSE"; printf 'ai-containers-repo-docs\n' > "$INUSE_RW"
run_repo sync docs
[[ "$RC" -ne 0 ]] && grep -qF 'is mounted read-write by a running container' "$ERR" && grep -qF 'not synced: docs' "$ERR" \
  && ! grep -qF 'OK: docs synced' "$OUT" && [[ "$(b2_reg docs)" == 'docs|git|git@x:docs.git|1700000000|1700000000|volume' ]] \
  && pass "sync: a volume mounted read-write is not synced, its registry line kept" \
  || fail "sync: a volume mounted read-write (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
: > "$INUSE"; unset INUSE_RW

# reset: a working copy docker will not remove leaves the repo not reset.
setup_world
FAKE_RM_FAILS=ai-containers-repo-docs--wc-projA run_repo reset docs --yes
[[ "$RC" -ne 0 ]] && grep -qF 'docs: reset, but a working copy is still there (named above).' "$ERR" \
  && grep -qF 'not reset: docs' "$ERR" && ! grep -qF 'OK: docs reset' "$OUT" \
  && pass "reset: a working copy docker will not remove leaves the repo named not reset" \
  || fail "reset: a working copy docker will not remove (rc=$RC; out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"

# rm: what is left is said — the registry line while the base volume is there,
# and that both are gone when only a working copy is left (REPO-25).
setup_world
FAKE_RM_FAILS=ai-containers-repo-docs run_repo rm docs --yes
grep -qF 'Its registry entry is kept while its base volume exists.' "$ERR" && ! grep -qF 'Its base volume and registry entry are gone.' "$ERR" \
  && pass "rm: a base volume left keeps the registry entry, and says so" \
  || fail "rm: a base volume left (err: $(tr '\n' ' ' < "$ERR"))"
setup_world
FAKE_RM_FAILS=ai-containers-repo-docs--wc-projA run_repo rm docs --yes
grep -qF 'Its base volume and registry entry are gone.' "$ERR" && ! grep -qF 'Its registry entry is kept' "$ERR" \
  && pass "rm: only a working copy left: the base volume and registry entry are gone, and it says so" \
  || fail "rm: only a working copy left (err: $(tr '\n' ' ' < "$ERR"))"

# gc: each copy removed is named, each it could not remove is warned about and
# not named as removed (what the run then ends with is REPO-31's).
setup_world
run_repo gc --repo docs --yes
grep -qxF '  removed ai-containers-repo-docs--wc-projA' "$OUT" && grep -qxF '  removed ai-containers-repo-docs--wc-projB' "$OUT" \
  && grep -qxF 'OK: removed 2 working-copy volume(s).' "$OUT" && ! grep -qF 'could not remove' "$ERR" \
  && pass "gc: each copy it removes is named, and counted" \
  || fail "gc: copies removed (out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"
setup_world
FAKE_RM_FAILS=ai-containers-repo-docs--wc-projA run_repo gc --repo docs --yes
grep -qxF '  WARN: could not remove ai-containers-repo-docs--wc-projA (in use?)' "$ERR" \
  && ! grep -qF 'removed ai-containers-repo-docs--wc-projA' "$OUT" && grep -qxF '  removed ai-containers-repo-docs--wc-projB' "$OUT" \
  && pass "  … a copy docker will not remove is warned about, and the other still removed" \
  || fail "  … a copy docker will not remove (out: $(tr '\n' ' ' < "$OUT"); err: $(tr '\n' ' ' < "$ERR"))"

# reset's summary: a tag the remote lacks, whose commit the helper could not
# place, may be lost (REPO-8's wording for an unknown).
setup_world
HELPER_TAG_HALF=1 run_repo reset docs --yes
grep -qF 'DROP tag half — whether the remote has it, or its commit, is unknown  <-- may be lost' "$OUT" \
  && pass "reset: a tag on no remote whose commit's place is unknown may be lost" \
  || fail "reset: a tag on no remote whose commit's place is unknown (out: $(command grep -a -F 'tag half' "$OUT"))"

# sync of a bind repo warns that its source is gone only when it is.
setup_world
run_repo sync localsrc
[[ "$RC" -eq 0 ]] && ! grep -qF 'bind-mount source no longer exists' "$ERR" \
  && pass "sync: a bind repo whose source is there gets no warning" \
  || fail "sync: a bind repo whose source is there (rc=$RC; err: $(tr '\n' ' ' < "$ERR"))"
rm -rf "$TMP/hostsrc"
run_repo sync localsrc
grep -qF "WARNING: localsrc: bind-mount source no longer exists: $TMP/hostsrc" "$ERR" \
  && pass "  … and one whose source is gone is warned about" \
  || fail "  … a bind repo whose source is gone (err: $(tr '\n' ' ' < "$ERR"))"

# seed_from_path refuses an empty and a missing source before docker. Every
# caller checks the source first, so only a direct call reaches these (repo.sh
# sourced, as project.sh sources it).
setup_world; : > "$DOCKER_LOG"
(
  export PATH="$FAKE_BIN:$PATH"
  # shellcheck disable=SC1090
  source "$REPO_SH" </dev/null
  set +e
  seed_from_path x ai-containers-repo-x "" >/dev/null 2>"$TMP/sp.err"; echo "$?" > "$TMP/sp.rc"
  seed_from_path x ai-containers-repo-x "$TMP/no-such-src" >/dev/null 2>>"$TMP/sp.err"; echo "$?" >> "$TMP/sp.rc"
)
check "seed_from_path refuses an empty and a missing source (rc 1 each)" "1 1" "$(tr '\n' ' ' < "$TMP/sp.rc" | sed 's/ $//')"
check "  … saying which" "ERROR: no source path is recorded for this repo; refusing to seed it.|ERROR: source path does not exist or is not a directory: $TMP/no-such-src" \
  "$(tr '\n' '|' < "$TMP/sp.err" | sed 's/|$//')"
check "  … and runs no container" "" "$(runs)"

# ── Hermeticity ───────────────────────────────────────────────────────────────
export HOME="$REAL_HOME"
if [[ -n "$REAL_REGISTRY_BEFORE" ]]; then
  check "the real registry is byte-identical afterwards" "$REAL_REGISTRY_BEFORE" "$(cat "$REAL_REGISTRY" 2>/dev/null)"
elif [[ -f "$REAL_REGISTRY" ]]; then
  fail "this test CREATED $REAL_REGISTRY — HOME was not redirected for every run"
else
  pass "the real registry was never created"
fi

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
