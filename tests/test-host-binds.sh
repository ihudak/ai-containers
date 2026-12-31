#!/usr/bin/env bash
# tests/test-host-binds.sh — the host paths the entry points other than
# sandbox.sh's launch bind into a container reach docker intact (bugs review
# LNCH-23): repo.sh's seed containers (a path source, your ~/.ssh). docker's
# `-v` splits at every ':', so a path holding one goes as a `--mount` record;
# a name that is not valid UTF-8, which the CLI rewrites to U+FFFD, is refused
# before any container runs (sandbox-common.sh: docker_bind()).
# extract-discovery.sh, the rvm migration and verify-on-host.sh's floor
# container have theirs checked in their own tests.
#
# Hermetic: a fake `docker` that records each argument on a line of its own.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/repo.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

# By its physical path, as add records one: a Mac's temporary folder is reached through a link.
TMP="$(mktemp -d)" && TMP="$(cd -P -- "$TMP" && pwd -P)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
REAL_HOME="$HOME"
trap 'export HOME="$REAL_HOME"; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
unset SANDBOX_UID SANDBOX_GID REPO_SEED_IMAGE REPO_VOLUME_PREFIX SELINUX_LABEL
export REPO_BACKEND=volume
export DOCKER_ARGV="$TMP/argv"
# Each `run`'s arguments, one per line, and a line `--` between runs.
export FAKE_CLAIMS="$TMP/claims" FAKE_CLAIM="$REPO_DIR/tests/lib-fake-claim.sh"      # what stands for a claim on a base volume
cat > "$TMP/bin/docker" <<'FAKE'
#!/usr/bin/env bash
source "$FAKE_CLAIM"; fake_claim "$@"
printf '%s %s\n' "$1" "${2:-}" >> "$DOCKER_ARGV.calls"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "volume inspect")
    # FAKE_VOL: the volume exists, labelled for repo FAKE_VOL_REPO with source FAKE_VOL_SRC.
    if [[ -n "${FAKE_VOL:-}" ]]; then
      case "$*" in
        *ai-containers.repo*) printf '%s\n' "${FAKE_VOL_REPO:-}" ;;
        *ai-containers.source*) printf '%s\n' "${FAKE_VOL_SRC:-}" ;;
        *) printf '\n' ;;
      esac
      exit 0
    fi
    exit 1 ;;
  "info "*|"info") if [[ "$*" == *'{{.ID}}'* ]]; then echo DAEMON; else printf '[]\n'; fi; exit 0 ;;
esac
if [[ "$1" == run ]]; then printf '%s\n' "$@" -- >> "$DOCKER_ARGV"; fi
exit 0
FAKE
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"

# repo <args…>: repo.sh under $HOME, its docker runs' arguments in $DOCKER_ARGV.
repo() {
  : > "$DOCKER_ARGV"; : > "$DOCKER_ARGV.calls"
  bash "$ENGINE_DIR/repo.sh" "$@" >"$TMP/out" 2>&1 </dev/null
  RC=$?
}
has_arg() { grep -qxF -- "$1" "$DOCKER_ARGV"; }

export HOME="$TMP/home"; mkdir -p "$HOME"
# ── A path source holding ':' — seeded, then synced ─────────────────────────
SRC="$TMP/s:rc"; mkdir -p "$SRC" && printf 'x\n' > "$SRC/file"
# repo.sh hands docker the resolved source; TMPDIR may be a symlink.
SRC_REAL="$(cd "$SRC" && pwd -P)"
repo add colon "$SRC"
[[ "$RC" == 0 ]] && has_arg --mount && has_arg "type=bind,\"source=$SRC_REAL\",\"destination=/src\",readonly" \
  && ! grep -qF -- "$SRC_REAL:/src" "$DOCKER_ARGV" \
  && pass "repo.sh add: a source path holding ':' reaches the seed container as a read-only --mount" \
  || fail "add, ':' source (rc=$RC; argv: $(grep -F 's:rc' "$DOCKER_ARGV" | tr '\n' ' '); out: $(tr '\n' ' ' < "$TMP/out"))"
FAKE_VOL=1 FAKE_VOL_REPO=colon repo sync colon
[[ "$RC" == 0 ]] && has_arg "type=bind,\"source=$SRC_REAL\",\"destination=/src\",readonly" && ! grep -qF 're-seeding' "$TMP/out" \
  && pass "repo.sh sync: so does it when the volume is refreshed" \
  || fail "sync, ':' source (rc=$RC; argv: $(grep -F 's:rc' "$DOCKER_ARGV" | tr '\n' ' '); out: $(tr '\n' ' ' < "$TMP/out"))"
# ── A path source that is not UTF-8: refused before any container runs ──────
BAD="$TMP/s"$'\xff'
if mkdir "$BAD" 2>/dev/null; then
  repo add badname "$BAD"
  [[ "$RC" != 0 && ! -s "$DOCKER_ARGV" ]] && grep -qF 'cannot be bound into the container' "$TMP/out" \
    && ! grep -q '^volume create' "$DOCKER_ARGV.calls" \
    && pass "repo.sh add: a source path that is not UTF-8 is refused before any volume is made or container runs" \
    || fail "add, non-UTF-8 source (rc=$RC; runs: $(grep -c -- '^--$' "$DOCKER_ARGV"); out: $(tr '\n' ' ' < "$TMP/out"))"
  # Registered (an older engine, or the bind backend, which never seeds), its
  # volume gone: sync re-seeds it, and is refused the same way before the
  # volume is made again. In a UTF-8 locale, where GNU grep suppresses the line.
  printf 'oldbad|path|%s|2026-01-01|2026-01-01|volume\n' "$BAD" >> "$HOME/.ai-containers/repos.conf"
  LC_ALL=C.UTF-8 repo sync oldbad
  [[ "$RC" != 0 && ! -s "$DOCKER_ARGV" ]] && ! grep -q '^volume create' "$DOCKER_ARGV.calls" \
    && grep -qF 'cannot be bound into the container' "$TMP/out" \
    && pass "repo.sh sync: re-seeding a registered source that is not UTF-8 is refused before the volume is made" \
    || fail "sync re-seed, non-UTF-8 source (rc=$RC; calls: $(tr '\n' ' ' < "$DOCKER_ARGV.calls"); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-200))"
  sed -i '/^oldbad|/d' "$HOME/.ai-containers/repos.conf" 2>/dev/null || true
else
  printf 'SKIP: a name that is not UTF-8 — this filesystem refuses it\n'
fi
# A registry line holding such a byte is read back whole, whether or not the
# directory can exist here (bugs review REPO-18): GNU grep took it for binary,
# so a rewrite of the registry for another repo dropped it. Checked in the C
# locale: BSD grep refuses that byte in a UTF-8 pattern (illegal byte sequence).
mkdir -p "$TMP/other"
printf 'ghost|path|%s|2026-01-01|2026-01-01|volume\n' "$TMP/g"$'\xff' >> "$HOME/.ai-containers/repos.conf"
LC_ALL=C.UTF-8 repo add other "$TMP/other"
LC_ALL=C grep -aqF "ghost|path|$TMP/g"$'\xff'"|" "$HOME/.ai-containers/repos.conf" \
  && pass "a registry line holding a byte that is not UTF-8 survives a rewrite for another repo" \
  || fail "registry rewrite dropped the non-UTF-8 line (rc=$RC; registry: $(grep -ac . "$HOME/.ai-containers/repos.conf") lines)"
LC_ALL=C.UTF-8 repo rm other --yes
LC_ALL=C grep -aqF "ghost|path|$TMP/g"$'\xff'"|" "$HOME/.ai-containers/repos.conf" \
  && pass "… and one that removes another repo's entry" \
  || fail "registry removal dropped the non-UTF-8 line (rc=$RC; out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-200))"
# ── A git source under a HOME holding ':': ~/.ssh as a --mount ──────────────
# Without ~/.ssh there first: nothing of it is bound (-v made a missing one,
# root-owned; --mount refuses one).
export HOME="$TMP/h:ome"; mkdir -p "$HOME"
repo add gitnossh https://example.invalid/n.git
[[ "$RC" == 0 ]] && ! grep -qE -- '(destination=/root/\.ssh-host|:/root/\.ssh-host:ro$)' "$DOCKER_ARGV" \
  && pass "repo.sh add of a git URL with no ~/.ssh binds none" \
  || fail "add, git, no ~/.ssh (rc=$RC; argv: $(grep -F '.ssh' "$DOCKER_ARGV" | tr '\n' ' '); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-200))"
mkdir -p "$HOME/.ssh"
repo add gitrepo https://example.invalid/r.git
[[ "$RC" == 0 ]] && has_arg "type=bind,\"source=$HOME/.ssh\",\"destination=/root/.ssh-host\",readonly" \
  && pass "repo.sh add of a git URL: ~/.ssh under a HOME holding ':' reaches the clone as a read-only --mount" \
  || fail "add, git, ':' HOME (rc=$RC; argv: $(grep -F '.ssh' "$DOCKER_ARGV" | tr '\n' ' '); out: $(tr '\n' ' ' < "$TMP/out"))"

# The git helper that reset and sync of a git repo run (git_helper_run): ~/.ssh
# under a HOME holding ':' as a --mount too.
FAKE_VOL=1 FAKE_VOL_REPO=gitrepo FAKE_VOL_SRC=https://example.invalid/r.git repo sync gitrepo
[[ "$RC" == 0 ]] && ! grep -qF 're-seeding' "$TMP/out" \
  && has_arg "type=bind,\"source=$HOME/.ssh\",\"destination=/root/.ssh-host\",readonly" \
  && pass "repo.sh sync of a git repo: the helper gets ~/.ssh under a HOME holding ':' as a read-only --mount" \
  || fail "sync, git, ':' HOME (rc=$RC; argv: $(grep -F '.ssh' "$DOCKER_ARGV" | tr '\n' ' '); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-300))"

# An empty source, however a record came to hold one, is never the current
# directory (bugs review REPO-18).
export HOME="$TMP/home"
printf 'nosrc|path||2026-01-01|2026-01-01|volume\n' >> "$HOME/.ai-containers/repos.conf"
mkdir -p "$TMP/src-cwd" && cd "$TMP/src-cwd" && repo sync nosrc; cd "$TMP" || exit 1
[[ "$RC" != 0 && ! -s "$DOCKER_ARGV" ]] && ! grep -q '^volume create' "$DOCKER_ARGV.calls" \
  && pass "a record with no source is refused, never seeded from the current directory" \
  || fail "empty source (rc=$RC; argv: $(tr '\n' ' ' < "$DOCKER_ARGV" | cut -c1-200); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-200))"
# … nor mirrored into its existing volume (rsync with deletes).
cd "$TMP/src-cwd" && FAKE_VOL=1 FAKE_VOL_REPO=nosrc repo sync nosrc; cd "$TMP" || exit 1
[[ "$RC" != 0 && ! -s "$DOCKER_ARGV" ]] \
  && pass "a record with no source is refused, never mirrored from the current directory into its volume" \
  || fail "empty source, volume there (rc=$RC; argv: $(tr '\n' ' ' < "$DOCKER_ARGV" | cut -c1-200); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-200))"

# ── Paths docker cannot be handed intact (GAP-2 repo.sh, batch 3) ───────────
# A path holding ':' that ends in whitespace, or holds a carriage return
# anywhere, is refused by docker_bind on every platform (a name that is not
# UTF-8 cannot be made on APFS). GAP-2's measurement found each of these
# refusals free to be skipped or to report success. ~/.ssh and the helper end
# in a name of their own, so theirs hold a carriage return.
BADHOME="$TMP/h:bad"$'\r'"x"
mkdir -p "$BADHOME/.ssh" "$BADHOME/.ai-containers"
# add of a git repo: ~/.ssh is checked before the volume is made.
HOME="$BADHOME" repo add gitbad https://example.invalid/b.git
[[ "$RC" != 0 && ! -s "$DOCKER_ARGV" ]] && ! grep -q '^volume create' "$DOCKER_ARGV.calls" \
  && grep -qF 'Your ~/.ssh' "$TMP/out" && grep -qF 'cannot be bound into the container' "$TMP/out" \
  && pass "repo.sh add of a git URL: a ~/.ssh docker cannot be handed is refused before the volume is made" \
  || fail "add, git, unrepresentable ~/.ssh (rc=$RC; calls: $(tr '\n' ' ' < "$DOCKER_ARGV.calls"); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-300))"
# sync of a git repo: the helper is not run with it.
printf 'gitbad|git|https://example.invalid/b.git|2026-01-01|2026-01-01|volume\n' >> "$BADHOME/.ai-containers/repos.conf"
HOME="$BADHOME" FAKE_VOL=1 FAKE_VOL_REPO=gitbad FAKE_VOL_SRC=https://example.invalid/b.git repo sync gitbad
[[ "$RC" != 0 && ! -s "$DOCKER_ARGV" ]] && grep -qF 'cannot be bound into the container' "$TMP/out" && ! grep -qF 'OK: gitbad synced' "$TMP/out" \
  && pass "repo.sh sync of a git repo: the helper is not run with a ~/.ssh docker cannot be handed" \
  || fail "sync, git, unrepresentable ~/.ssh (rc=$RC; runs: $(grep -c -- '^--$' "$DOCKER_ARGV"); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-300))"
# seed_from_git called directly: every caller checks ~/.ssh first, so only a
# direct call reaches its own refusal (repo.sh sourced, as project.sh sources it).
: > "$DOCKER_ARGV"; rm -f "$TMP/b3.rc"
( export HOME="$BADHOME"
  # shellcheck disable=SC1090
  source "$ENGINE_DIR/repo.sh" </dev/null
  set +e
  seed_from_git ai-containers-repo-x https://example.invalid/x.git >/dev/null 2>&1; echo "$?" > "$TMP/b3.rc" )
[[ "$(cat "$TMP/b3.rc")" == 1 && ! -s "$DOCKER_ARGV" ]] \
  && pass "seed_from_git: a ~/.ssh docker cannot be handed is refused, and no clone runs" \
  || fail "seed_from_git, unrepresentable ~/.ssh (rc=$(cat "$TMP/b3.rc"); runs: $(grep -c -- '^--$' "$DOCKER_ARGV"))"

# A path source docker cannot be handed: sync of an existing volume refuses the
# mirror, and seed_from_path, called directly, the copy.
BADSRC="$TMP/s:bad "
mkdir -p "$BADSRC"
# add checks the source's bind before it makes the volume: the check above with
# a name that is not UTF-8 is skipped where the file system refuses one (APFS).
repo add pathadd "$BADSRC"
[[ "$RC" != 0 && ! -s "$DOCKER_ARGV" ]] && ! grep -q '^volume create' "$DOCKER_ARGV.calls" \
  && grep -qF 'cannot be bound into the container' "$TMP/out" && ! grep -q '^pathadd|' "$HOME/.ai-containers/repos.conf" \
  && pass "repo.sh add: a path source docker cannot be handed is refused before any volume is made or container runs" \
  || fail "add, unrepresentable path source (rc=$RC; calls: $(tr '\n' ' ' < "$DOCKER_ARGV.calls"); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-300))"
printf 'pathbad|path|%s|2026-01-01|2026-01-01|volume\n' "$BADSRC" >> "$HOME/.ai-containers/repos.conf"
FAKE_VOL=1 FAKE_VOL_REPO=pathbad repo sync pathbad
[[ "$RC" != 0 && ! -s "$DOCKER_ARGV" ]] && grep -qF 'cannot be bound into the container' "$TMP/out" && ! grep -qF 'OK: pathbad synced' "$TMP/out" \
  && pass "repo.sh sync: a path source docker cannot be handed is refused, and no mirror runs" \
  || fail "sync, unrepresentable path source (rc=$RC; runs: $(grep -c -- '^--$' "$DOCKER_ARGV"); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-300))"
: > "$DOCKER_ARGV"; rm -f "$TMP/b3.rc"
( # shellcheck disable=SC1090
  source "$ENGINE_DIR/repo.sh" </dev/null
  set +e
  seed_from_path x ai-containers-repo-x "$BADSRC" >/dev/null 2>&1; echo "$?" > "$TMP/b3.rc" )
[[ "$(cat "$TMP/b3.rc")" == 1 && ! -s "$DOCKER_ARGV" ]] \
  && pass "seed_from_path: a source docker cannot be handed is refused, and no copy runs" \
  || fail "seed_from_path, unrepresentable source (rc=$(cat "$TMP/b3.rc"); runs: $(grep -c -- '^--$' "$DOCKER_ARGV"))"

# A registered path repo whose volume and source are both gone: sync and reset
# say so before a volume is made again.
printf 'gonesrc|path|%s|2026-01-01|2026-01-01|volume\n' "$TMP/no-such-src" >> "$HOME/.ai-containers/repos.conf"
for b3_cmd in sync reset; do
  if [[ "$b3_cmd" == reset ]]; then repo reset gonesrc --yes; else repo sync gonesrc; fi
  [[ "$RC" != 0 && ! -s "$DOCKER_ARGV" ]] && ! grep -q '^volume create' "$DOCKER_ARGV.calls" \
    && grep -qF "source path does not exist or is not a directory: $TMP/no-such-src" "$TMP/out" \
    && pass "repo.sh $b3_cmd: a path repo whose volume and source are gone is refused before the volume is made" \
    || fail "$b3_cmd, volume and source gone (rc=$RC; calls: $(tr '\n' ' ' < "$DOCKER_ARGV.calls"); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-300))"
done

# The git helper itself, under an engine directory docker cannot be handed (an
# engine reached through a link of that name): docker gets a copy of it from a folder of the run's own
# (repo.sh: `_git_helper_docker()`), so that name does not matter any more, nor does the link.
ln -s "$ENGINE_DIR" "$TMP/e:bad"$'\r'"x"
: > "$DOCKER_ARGV"; : > "$DOCKER_ARGV.calls"
printf 'gitok|git|https://example.invalid/k.git|2026-01-01|2026-01-01|volume\n' >> "$HOME/.ai-containers/repos.conf"
FAKE_VOL=1 FAKE_VOL_REPO=gitok FAKE_VOL_SRC=https://example.invalid/k.git bash "$TMP/e:bad"$'\r'"x/repo.sh" sync gitok >"$TMP/out" 2>&1 </dev/null
RC=$?
[[ "$RC" == 0 ]] && grep -qE '"?source=.*/\.seed-[^/]*/repo-git-reset\.sh"?,|/\.seed-[^/]*/repo-git-reset\.sh:/repo-git-reset\.sh:ro' "$DOCKER_ARGV" \
  && pass "repo.sh sync of a git repo: a script folder that docker cannot be handed does not matter to the helper" \
  || fail "sync, unrepresentable helper path (rc=$RC; runs: $(grep -c -- '^--$' "$DOCKER_ARGV"); out: $(tr '\n' ' ' < "$TMP/out" | cut -c1-300))"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
