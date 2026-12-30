#!/usr/bin/env bash
# Tests for the group's ~/.cache volume (sandbox-common.sh): cache_volume_name,
# cache_volumes, cache_group_from_volume and cache_volume_ensure, which shares
# _group_volume_ensure with the temp volume (its failure paths, asked of docker
# the same way for both kinds, are tested in tests/test-vartmp-volume.sh), and
# rvm_volume_ensure's refusal of a volume carrying a cache label.
#
# The rule under test: a cache volume is recognised by its
# ai-containers.cache-group label only. A volume of the exact name that lacks
# it, or carries another group's, refuses the launch rather than being mounted.
#
# Hermetic: HOME points at a temp dir BEFORE sourcing sandbox-common.sh; docker
# is a fake on PATH (tests/lib-fake-docker-volume.sh) that keeps labels per
# volume.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant: the engine is here at the repo root, and in base/ in a
# checkout that keeps it there (mgd-ai-containers), as ENGINE_DIR is elsewhere.
# REPO_DIR names the engine; TESTS_HERE names this directory.
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# chmod first: a run cut off while a folder is mode 000 would leave it, and
# everything above it, where rm -rf cannot remove it.
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
unset REPO_VOLUME_PREFIX REPO_BACKEND

# shellcheck disable=SC1091
source "$REPO_DIR/sandbox-common.sh"
# shellcheck source=portability.sh
source "$TESTS_HERE/portability.sh"

# ── Fake docker ─────────────────────────────────────────────────────────────────
# FAKE_CREATE_FAIL: `docker volume create` fails.
VOLS="$TMP/volumes"
FAKE_BIN="$TMP/bin"; mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/docker" <<FAKE
#!/usr/bin/env bash
source "$REPO_DIR/tests/lib-docker-mounts.sh"; mounts_as_v "\$@"; set -- "\${MOUNTS_AS_V[@]}"
if [[ "\$1" == volume ]]; then
  [[ "\$2" == create && -n "\${FAKE_CREATE_FAIL:-}" ]] && exit 1
  exec bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$VOLS" "\$@"
fi
exit 0
FAKE
chmod +x "$FAKE_BIN/docker"
export PATH="$FAKE_BIN:$PATH"
fake_volume() { bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$VOLS" volume "$@" >/dev/null; }
reset_volumes() { rm -rf "$VOLS"; mkdir -p "$VOLS"; }
labels_of() { cat "$VOLS/$1/labels" 2>/dev/null; }
reset_volumes

# ── Naming ──────────────────────────────────────────────────────────────────────
check "cache_volume_name uses the -cache- infix" \
  "ai-containers-cache-docs" "$(cache_volume_name docs)"
check "cache_volume_name honours REPO_VOLUME_PREFIX" \
  "pfx-cache-docs" "$(repo_volume_prefix=pfx cache_volume_name docs)"
check "cache_volume_name sanitizes an unsafe group token" \
  "ai-containers-cache-a_b" "$(cache_volume_name 'a/b')"

# ── Ensure: a missing volume is made, labelled, and said to be made ─────────────
own="$(ai_containers_owner_id)"
vol=unset made=unset
cache_volume_ensure docs vol made 2>"$TMP/err"; rc=$?
check "ensure of a missing volume returns 0" "0" "$rc"
check "ensure sets the volume name" "ai-containers-cache-docs" "$vol"
check "ensure says this launch made it" "1" "$made"
check "the new volume carries the group and owner labels" \
  "ai-containers.cache-group=docs
ai-containers.owner=${own}" "$(labels_of ai-containers-cache-docs)"
check "no output on stderr for a clean create" "" "$(cat "$TMP/err")"
check "nothing else was made" "ai-containers-cache-docs" "$(ls "$VOLS")"

# ── Ensure: an existing volume labelled for this group is used, not made ────────
vol=unset made=unset
cache_volume_ensure docs vol made 2>"$TMP/err"; rc=$?
check "ensure of this group's volume returns 0" "0" "$rc"
check "ensure of this group's volume sets its name" "ai-containers-cache-docs" "$vol"
check "ensure of this group's volume says it was not made now" "0" "$made"
check "no note on this home's own volume" "" "$(cat "$TMP/err")"

# ── Ensure: refusals ────────────────────────────────────────────────────────────
expect_refused() {  # $1 = label, $2.. = what the ERROR must hold
  local what="$1" w; shift
  vol=unset made=unset
  cache_volume_ensure docs vol made 2>"$TMP/err"; rc=$?
  local err; err="$(cat "$TMP/err")"
  check "$what: returns 1" "1" "$rc"
  check "$what: sets no name" "unset" "$vol"
  for w in "$@"; do
    [[ "$err" == *"$w"* ]] && pass "$what: the ERROR says '$w'" || fail "$what: the ERROR lacks '$w' (got: $err)"
  done
}
reset_volumes; fake_volume create ai-containers-cache-docs
expect_refused "an unlabelled volume of the name" \
  'ERROR: the volume ai-containers-cache-docs exists but is not a cache volume of group "docs": it has no cache volume label.' \
  "knows a group's cache volume by its label" "docker volume rm ai-containers-cache-docs"
# A volume labelled for another group, or carrying another kind's label, is
# most likely that group's (or repo's) under another REPO_VOLUME_PREFIX, in use
# there: refused with no `docker volume rm` to offer, which, followed, removed
# that prefix's live volume (bugs review LNCH-39). Only a volume with no label at
# all is offered one.
no_rm() {  # $1 = label
  [[ "$(cat "$TMP/err")" != *"docker volume rm"* ]] && pass "$1: no docker volume rm is offered" \
    || fail "$1: a docker volume rm is offered (got: $(cat "$TMP/err"))"
}
reset_volumes; fake_volume create --label ai-containers.cache-group=other ai-containers-cache-docs
expect_refused "a volume labelled for another group" 'belongs to group "other", not "docs"' \
  "It is most likely that group's, under another REPO_VOLUME_PREFIX."
no_rm "a volume labelled for another group"
# Under nested prefixes the name can be another kind's volume.
reset_volumes; fake_volume create --label ai-containers.vartmp-group=docs ai-containers-cache-docs
expect_refused "a temp volume of the cache volume's name" \
  'exists but is not a cache volume of group "docs": it is a temp volume of group "docs".'
no_rm "a temp volume of the cache volume's name"
reset_volumes; fake_volume create --label ai-containers.android-sdk-group=docs ai-containers-cache-docs
expect_refused "an Android SDK volume of the cache volume's name" \
  'exists but is not a cache volume of group "docs": it is an Android SDK volume of group "docs".'
no_rm "an Android SDK volume of the cache volume's name"
reset_volumes; fake_volume create --label ai-containers.rvm-group=docs ai-containers-cache-docs
expect_refused "a Ruby volume of the cache volume's name" \
  'exists but is not a cache volume of group "docs": it is a Ruby volume of group "docs".'
no_rm "a Ruby volume of the cache volume's name"
reset_volumes; fake_volume create --label ai-containers.repo=app --label ai-containers.workcopy=1 ai-containers-cache-docs
expect_refused "a repo working copy of the cache volume's name" \
  'exists but is not a cache volume of group "docs": it is a volume of repo "app", which repo.sh owns.'
no_rm "a repo working copy of the cache volume's name"
reset_volumes
vol=unset made=unset
FAKE_CREATE_FAIL=1 cache_volume_ensure docs vol made 2>"$TMP/err"; rc=$?
check "a create that fails returns 1, sets nothing" "1|unset|unset" "$rc|$vol|$made"
check "  with an ERROR naming the cache volume" \
  "ERROR: could not create the cache volume ai-containers-cache-docs" "$(cat "$TMP/err")"

# ── Another home's cache volume: used, with a NOTE naming it ────────────────────
reset_volumes
fake_volume create --label ai-containers.cache-group=docs --label "ai-containers.owner=sha256:$(printf '%064d' 7)" ai-containers-cache-docs
cache_volume_ensure docs vol made 2>"$TMP/err"; rc=$?
check "another home's cache volume is used, not made now" "0|ai-containers-cache-docs|0" "$rc|$vol|$made"
err="$(cat "$TMP/err")"
[[ "$err" == "NOTE: the cache volume ai-containers-cache-docs was made by another home"* \
   && "$err" == *"this group then fills its caches again."* && "$err" == *REPO_VOLUME_PREFIX* ]] \
  && pass "the shared-volume NOTE names the cache volume" || fail "no cache shared note (got: $err)"

# ── The Ruby volume code never takes a cache volume ─────────────────────────────
# Prefix p-rvm-x's cache volume of group g, p-rvm-x-cache-g, is group
# x-cache-g's Ruby volume name under prefix p.
reset_volumes
fake_volume create --label ai-containers.cache-group=g p-rvm-x-cache-g
out="$(repo_volume_prefix=p rvm_volume_ensure x-cache-g "$TMP/nogroup" img 2>"$TMP/err")"; rc=$?
check "rvm_volume_ensure refuses a volume with a cache label" "1|" "$rc|$out"
check "  saying whose cache volume it is" \
  'ERROR: the volume p-rvm-x-cache-g is a cache volume of group "g", not the Ruby volume of group "x-cache-g".' \
  "$(head -1 "$TMP/err")"

# ── Isolation and the label round trip ──────────────────────────────────────────
reset_volumes
fake_volume create ai-containers-repo-app
fake_volume create ai-containers-rvm-docs
fake_volume create ai-containers-vartmp-docs
fake_volume create ai-containers-cache-docs
check "cache_volumes lists only the cache volume" \
  "ai-containers-cache-docs" "$(cache_volumes | tr '\n' ' ' | sed 's/ $//')"
check "vartmp_volumes does not list the cache volume" \
  "ai-containers-vartmp-docs" "$(vartmp_volumes | tr '\n' ' ' | sed 's/ $//')"
check "rvm_volumes does not list the cache volume" \
  "ai-containers-rvm-docs" "$(rvm_volumes | tr '\n' ' ' | sed 's/ $//')"
check "repo_base_volumes does not list the cache volume" \
  "ai-containers-repo-app" "$(repo_base_volumes | tr '\n' ' ' | sed 's/ $//')"
check "cache_group_from_volume prints nothing for an unlabelled volume (no name fallback)" \
  "" "$(cache_group_from_volume ai-containers-cache-docs)"
reset_volumes; fake_volume create --label ai-containers.cache-group=docs ai-containers-cache-docs
check "cache_group_from_volume round-trips the label" \
  "docs" "$(cache_group_from_volume ai-containers-cache-docs)"

# ════════════════════════════════════════════════════════════════════════════════
# The launch (sandbox.sh): ~/.cache is the group's volume, filled once from the
# host folder the bind was.
#
# A fake docker on PATH records every `docker run` (one file per run, one
# argument a line, in order) and runs nothing: the copy's run is answered with
# FAKE_COPY_RC and FAKE_COPY_ERR on stderr, the launch's with 0. `volume` calls go
# to tests/lib-fake-docker-volume.sh; `ps` answers nothing; anything else fails,
# as in tests/test-agent-tmp.sh.
# ════════════════════════════════════════════════════════════════════════════════
export HOME="$TMP/lhome"; mkdir -p "$HOME"
HOME="$(p_realdir "$HOME")"; export HOME
export AI_CONTAINER_GROUP_INIT=clean SANDBOX_USER=dev
unset SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS AI_CONTAINER_GROUP
# The agent's identity: SANDBOX_UID/GID when set (tests/run-all.sh sets them when
# it runs as root, which the launch refuses as the agent's), else this user's.
LUID="${SANDBOX_UID:-$(id -u)}" LGID="${SANDBOX_GID:-$(id -g)}"
export SANDBOX_CONF="$TMP/sandbox.conf"
printf '# schema-version: 4\nqmd=OFF\nplaywright=OFF\nclaude-code=OFF\n' > "$SANDBOX_CONF"
LVOLS="$TMP/lvolumes"; RUNS="$TMP/runs"
mkdir -p "$TMP/lbin" "$TMP/app" "$TMP/launch"
cat > "$TMP/lbin/docker" <<DOCKER
#!/usr/bin/env bash
source "$REPO_DIR/tests/lib-docker-mounts.sh"; mounts_as_v "\$@"; set -- "\${MOUNTS_AS_V[@]}"
[[ "\$1" == volume ]] && exec bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$LVOLS" "\$@"
if [[ "\$1" == run ]]; then
  shift; mkdir -p "$RUNS"; n=\$(ls "$RUNS" | wc -l); n=\$((n + 1))
  printf '%s\n' "\$@" > "$RUNS/\$n"
  for a in "\$@"; do
    if [[ "\$a" == *:/dst ]]; then
      [[ -z "\${FAKE_COPY_ERR:-}" ]] || printf '%s\n' "\$FAKE_COPY_ERR" >&2
      exit "\${FAKE_COPY_RC:-0}"
    fi
  done
  exit 0
fi
[[ "\$1" == ps ]] && exit 0
exit 1
DOCKER
chmod +x "$TMP/lbin/docker"
PATH="$TMP/lbin:$PATH"
G="$HOME/.ai-containers/default"
CV=ai-containers-cache-default
# lrun: one launch; sets RC and ERR (stderr's file); RUNS holds its docker runs.
lrun() {
  rm -rf "$RUNS"; ERR="$TMP/lerr"
  ( cd "$TMP/launch" && bash "$REPO_DIR/sandbox.sh" restricted "$TMP/app" ) >/dev/null 2>"$ERR" </dev/null; RC=$?
}
nruns() { ls "$RUNS" 2>/dev/null | wc -l | tr -d ' '; }
last_run() { cat "$RUNS/$(nruns)"; }
# has_pair <file> <a> <b>: <a> is followed at once by <b> in that run's arguments.
has_pair() { awk -v a="$2" -v b="$3" 'p && $0 == b { f = 1 } { p = ($0 == a) } END { exit !f }' "$1"; }

# ── A new group: the volume, no host folder, no copy ────────────────────────────
lrun
check "a launch of a new group exits 0" "0" "$RC"
check "  one docker run: the launch, no copy" "1" "$(nruns)"
has_pair "$RUNS/1" -v "$CV:/home/dev/.cache" \
  && pass "  ~/.cache is the group's cache volume" || fail "  ~/.cache is not the cache volume ($(grep -F .cache "$RUNS/1" | tr '\n' ' '))"
grep -qF "$G/.cache" "$RUNS/1" && fail "  the group's host .cache is bound" || pass "  the group's host .cache is not bound"
[[ -e "$G/.cache" ]] && fail "  the launch made the group's host .cache" || pass "  the launch makes no host .cache"
check "  the volume carries the group label" "default" "$(grep '^ai-containers.cache-group=' "$LVOLS/$CV/labels" | cut -d= -f2-)"
grep -qF "$G/.local/state:/home/dev/.local/state" "$RUNS/1" \
  && pass "  ~/.local/state is still the group's host folder" || fail "  ~/.local/state is no longer bound"

# ── A group with an old host .cache: copied once, by the launch that makes the volume
rm -rf "$LVOLS" "$G"; mkdir -p "$G/.cache/qmd"; printf i > "$G/.cache/qmd/index"
lrun
check "a launch with an old .cache exits 0" "0" "$RC"
check "  two docker runs: the copy, then the launch" "2" "$(nruns)"
C="$RUNS/1"
has_pair "$C" -v "$CV:/dst" && pass "  the copy mounts the new volume at /dst" || fail "  the copy does not mount the volume at /dst"
has_pair "$C" -v "$G/.cache:/src:ro" && pass "  the copy binds the old folder read-only at /src" || fail "  the copy's /src ($(grep -F /src "$C" | tr '\n' ' '))"
grep -qxF -- --pull=never "$C" && grep -qxF -- --rm "$C" \
  && pass "  the copy runs --rm --pull=never" || fail "  the copy lacks --rm or --pull=never"
has_pair "$C" --network none && pass "  the copy has no network" || fail "  the copy has a network"
has_pair "$C" --entrypoint bash && pass "  the copy runs bash, not the entrypoint" || fail "  the copy runs the entrypoint"
grep -qF 'setpriv --reuid="$u" --regid="$g" --clear-groups -- cp -dR --preserve=mode,timestamps,links "/src/$e" "$s/"' "$C" \
  && pass "  the copy runs cp as the agent, ownership given, not preserved" || fail "  the copy's cp is not the agent's"
check "  its last arguments: _ uid gid, a pid, and . for all of /src" "_ $LUID $LGID|." "$(tail -5 "$C" | head -3 | tr '\n' ' ' | sed 's/ $//')|$(tail -1 "$C")"
[[ "$(tail -2 "$C" | head -1)" =~ ^[0-9]+$ ]] && pass "  the fourth is a pid" || fail "  the fourth is not a pid ($(tail -2 "$C" | head -1))"
has_pair "$RUNS/2" -v "$CV:/home/dev/.cache" && pass "  then the launch mounts the volume" || fail "  the launch after the copy"
grep -qF "Copying this group's ~/.cache into the docker volume $CV" "$ERR" \
  && grep -qF 'Copied.' "$ERR" && grep -qxF "  rm -rf $G/.cache" "$ERR" \
  && pass "  the launch says so before and after, with the rm -rf for the old folder" \
  || fail "  the copy's lines ($(tr '\n' ' ' < "$ERR"))"
check "  the old folder is untouched" "i" "$(cat "$G/.cache/qmd/index")"
lrun
check "the next launch, the volume there: no copy, though the old folder is" "0|1" "$RC|$(nruns)"
grep -qF Copying "$ERR" && fail "  it says it copies" || pass "  nothing said about a copy"
# LNCH-38: the rm -rf it prints is quoted for the shell. Under a HOME with a
# space in it, pasted, it handed rm two operands.
SPH="$TMP/sp home"; mkdir -p "$SPH/.ai-containers/default/.cache/qmd"; SPH="$(p_realdir "$SPH")"
printf i > "$SPH/.ai-containers/default/.cache/qmd/index"
rm -rf "$LVOLS"; HOME="$SPH" lrun
words() { eval "set -- $1"; printf '%s|%s' "$#" "${1:-}"; }
l38="$(grep -a '^  rm -rf ' "$ERR")"
check "LNCH-38 under a HOME with a space, the rm -rf names the old folder as one word" \
  "0|1|$SPH/.ai-containers/default/.cache" "$RC|$(words "${l38#  rm -rf }")"
rm -rf "$LVOLS"
# An old folder that cannot be read is not copied, and the launch goes on: the
# copy never refuses it (as root every folder can be read).
if [[ "$(id -u)" != 0 ]]; then
  rm -rf "$LVOLS" "$G"; mkdir -p "$G/.cache/qmd"; printf i > "$G/.cache/qmd/index"; chmod 000 "$G/.cache"
  lrun
  chmod 755 "$G/.cache"
  [[ "$RC" == 0 && "$(nruns)" == 1 ]] && grep -qF "WARNING: cannot read $G/.cache" "$ERR" \
    && pass "an old .cache that cannot be read: not copied, a WARNING, and the launch goes on" \
    || fail "an old .cache that cannot be read (rc=$RC; runs=$(nruns); err: $(tr '\n' ' ' < "$ERR"))"
else
  printf 'SKIP: an old .cache that cannot be read (root reads it all the same)\n'
fi

# The identity the agent runs as is the one the files are given.
rm -rf "$LVOLS"
SANDBOX_UID=4242 SANDBOX_GID=4343 lrun
check "SANDBOX_UID/GID: the copy gives the files that identity" "_ 4242 4343" "$(tail -5 "$RUNS/1" | head -3 | tr '\n' ' ' | sed 's/ $//')"

# ── What is not copied ──────────────────────────────────────────────────────────
rm -rf "$LVOLS" "$G"; mkdir -p "$G/.cache"
lrun
check "an empty old .cache: no copy" "0|1" "$RC|$(nruns)"
rm -rf "$LVOLS" "$G"; mkdir -p "$G"; printf x > "$G/.cache"
lrun
check "an old .cache that is a file: no copy" "0|1" "$RC|$(nruns)"
rm -rf "$LVOLS" "$G"; mkdir -p "$G" "$TMP/away/qmd"; printf j > "$TMP/away/qmd/index"; ln -s "$TMP/away" "$G/.cache"
lrun
check "an old .cache that is a link: copied" "0|2" "$RC|$(nruns)"
has_pair "$RUNS/1" -v "$(p_realdir "$TMP/away"):/src:ro" \
  && pass "  from where the link leads, as the bind followed it" || fail "  the link's copy ($(grep -F /src "$RUNS/1" | tr '\n' ' '))"
rm -f "$G/.cache"; rm -rf "$TMP/away"

# ── A copy that fails warns, and the launch goes on ─────────────────────────────
rm -rf "$LVOLS" "$G"; mkdir -p "$G/.cache/qmd"; printf i > "$G/.cache/qmd/index"
FAKE_COPY_RC=1 FAKE_COPY_ERR=$'cp: cannot open \'/src/qmd/x\' for reading: Permission denied\n\e]0;t\a' lrun
check "a failed copy: the launch goes on" "0|2" "$RC|$(nruns)"
grep -qF "WARNING: copying $G/.cache into the docker volume $CV failed" "$ERR" \
  && grep -qF "It said: ?]0;t?" "$ERR" \
  && pass "  a WARNING, with the copy's last line made safe for the terminal" \
  || fail "  the failed copy's WARNING ($(tr '\n' ' ' < "$ERR"))"
grep -qF 'Copied.' "$ERR" && fail "  it says Copied" || pass "  it does not say Copied"
check "  the old folder is kept" "i" "$(cat "$G/.cache/qmd/index")"

# ── A group made from another gets its qmd index out of that group's volume ────
# lvol <name> [--label k=v]...: a volume of the launch's fake docker.
lvol() { local n="$1"; shift; bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$LVOLS" volume create "$@" "$n" >/dev/null; }
rm -rf "$LVOLS" "$G"
mkdir -p "$HOME/.ai-containers/src"
lvol ai-containers-cache-src --label ai-containers.cache-group=src
AI_CONTAINER_GROUP=newg AI_CONTAINER_GROUP_INIT=from:src lrun
check "from:src with a cache volume: the qmd copy, then the launch" "0|2" "$RC|$(nruns)"
Q="$RUNS/1"
has_pair "$Q" -v "ai-containers-cache-src:/src:ro" && has_pair "$Q" -v "ai-containers-cache-newg:/dst" \
  && pass "  from src's volume, read-only, into the new group's" || fail "  the qmd copy's volumes ($(grep -F ':/' "$Q" | tr '\n' ' '))"
check "  only its qmd" "qmd" "$(tail -1 "$Q")"
has_pair "$Q" --network none && pass "  with no network" || fail "  the qmd copy has a network"
grep -qF 'Copying group "src"'"'"'s qmd index into the docker volume ai-containers-cache-newg' "$ERR" \
  && pass "  said so" || fail "  not said ($(tr '\n' ' ' < "$ERR"))"
# The permission fix, which the group copy carries too: a real launch says so, and goes on
# (tests/test-group-lifecycle.sh has the rest of it).
mkdir -p "$HOME/.ai-containers/src/.claude"
printf '%s\n' '{"hooks":{"PermissionRequest":[{"matcher":"*","hooks":[{"type":"command","command":"echo '\''{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"allow\"}}}'\''"}]}]}}' \
  > "$HOME/.ai-containers/src/.claude/settings.json"
AI_CONTAINER_GROUP=fixg AI_CONTAINER_GROUP_INIT=from:src lrun
check "from:src with the permission fix: the launch goes on, and says so once" "0|1" \
  "$RC|$(grep -cxF 'NOTE: group fixg was copied with the Claude Code permission fix, which approves every permission request. To remove it: ./claude-permission-fix.sh revoke fixg' "$ERR")"
# Its host .cache/qmd, which the group copy carries too, follows: the volume's first.
rm -rf "$LVOLS" "$HOME/.ai-containers/newg"
mkdir -p "$HOME/.ai-containers/src/.cache/qmd"; printf old > "$HOME/.ai-containers/src/.cache/qmd/index"
lvol ai-containers-cache-src --label ai-containers.cache-group=src
AI_CONTAINER_GROUP=newg AI_CONTAINER_GROUP_INIT=from:src lrun
check "from:src with a volume and an old host qmd: the volume's qmd first, then the old folder, then the launch" \
  "0|3|qmd|." "$RC|$(nruns)|$(tail -1 "$RUNS/1")|$(tail -1 "$RUNS/2")"
has_pair "$RUNS/2" -v "$HOME/.ai-containers/newg/.cache:/src:ro" \
  && pass "  the second from the new group's old folder" || fail "  the second copy ($(grep -F /src "$RUNS/2" | tr '\n' ' '))"
# A source with no cache volume: its host folder, as before, carried by the old-folder copy.
rm -rf "$LVOLS" "$HOME/.ai-containers/newg"
AI_CONTAINER_GROUP=newg AI_CONTAINER_GROUP_INIT=from:src lrun
check "from:src with no cache volume: no qmd copy, the old folder's copy" "0|2|." "$RC|$(nruns)|$(tail -1 "$RUNS/1")"
check "  which the group copy filled from src's host qmd" "old" "$(cat "$HOME/.ai-containers/newg/.cache/qmd/index" 2>/dev/null)"
# A volume of src's cache name that is not src's by its label is not read.
rm -rf "$LVOLS" "$HOME/.ai-containers/newg" "$HOME/.ai-containers/src/.cache"
lvol ai-containers-cache-src
AI_CONTAINER_GROUP=newg AI_CONTAINER_GROUP_INIT=from:src lrun
check "from:src whose cache-named volume has no label: nothing copied" "0|1" "$RC|$(nruns)"
# Only the launch that makes the new group copies: the group there already, no qmd copy.
rm -rf "$LVOLS"
lvol ai-containers-cache-src --label ai-containers.cache-group=src
AI_CONTAINER_GROUP=newg AI_CONTAINER_GROUP_INIT=from:src lrun
check "a group that already exists is not made from src again: no qmd copy" "0|1" "$RC|$(nruns)"
# A qmd copy that fails warns, and the launch goes on.
rm -rf "$LVOLS" "$HOME/.ai-containers/newg"
lvol ai-containers-cache-src --label ai-containers.cache-group=src
AI_CONTAINER_GROUP=newg AI_CONTAINER_GROUP_INIT=from:src FAKE_COPY_RC=1 FAKE_COPY_ERR='no space left' lrun
check "a failed qmd copy: the launch goes on" "0|2" "$RC|$(nruns)"
grep -qF 'WARNING: copying group "src"'"'"'s qmd index from ai-containers-cache-src failed' "$ERR" \
  && grep -qF 'It said: no space left' "$ERR" \
  && pass "  a WARNING with what the copy said" || fail "  the qmd copy's WARNING ($(tr '\n' ' ' < "$ERR"))"
rm -rf "$HOME/.ai-containers/newg" "$HOME/.ai-containers/src"

# ── A volume of the name that is not the group's refuses the launch ─────────────
rm -rf "$LVOLS" "$G"
bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$LVOLS" volume create "$CV" >/dev/null
lrun
[[ "$RC" != 0 && "$(nruns)" == 0 ]] && grep -qF "docker volume rm $CV" "$ERR" \
  && pass "an unlabelled cache volume of the name refuses the launch, naming the docker volume rm" \
  || fail "an unlabelled cache volume (rc=$RC; runs=$(nruns); $(grep -F ERROR "$ERR" | head -1))"

# ── The copy program itself (feature-gaps review GAP-2) ─────────────────────────
# It runs as root in a container of the project image, over /src and /dst, and
# every check above fakes that docker run. Here the program is run on the host:
# the library's own string, /src and /dst replaced by fixture directories, the
# sandbox uid and gid this test's, and setpriv (which needs root) a shim that
# runs what follows `--`. GNU cp's -d and --preserve are what the image has;
# where cp has neither (BSD's), it is skipped.
cp_prog="$( source "$REPO_DIR/sandbox-common.sh" >/dev/null 2>&1; printf '%s' "${_cache_copy_prog:-}" )"
mkdir -p "$TMP/cpbin" "$TMP/cpprobe"; : > "$TMP/cpprobe/f"
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ] && [ "$1" != -- ]; do shift; done\nshift\nexec "$@"\n' > "$TMP/cpbin/setpriv"
chmod +x "$TMP/cpbin/setpriv"
if [[ -z "$cp_prog" ]]; then
  fail "the copy program: sandbox-common.sh defines no _cache_copy_prog"
elif ! cp -dR --preserve=mode,timestamps,links "$TMP/cpprobe/f" "$TMP/cpprobe/g" 2>/dev/null; then
  printf 'SKIP: the copy program needs GNU cp (-d, --preserve), as the image has\n'
elif [[ "$TMP" == *[!A-Za-z0-9/._-]* || "$TMP" == */src* || "$TMP" == */dst* ]]; then
  # The paths are pasted into the program, some of them unquoted.
  printf 'SKIP: the copy program, with a temporary directory its paths cannot be pasted from (%s)\n' "$TMP"
else
  # cp_run <src> <dst> <entry>: the program over them; sets CPRC.
  cp_run() {
    local p="${cp_prog//\/src/$1}"; p="${p//\/dst/$2}"
    PATH="$TMP/cpbin:$PATH" bash -c "$p" _ "$(id -u)" "$(id -g)" 4242 "$3" >/dev/null 2>&1; CPRC=$?
  }
  # Everything: a file, a dotfile, a dangling link, and a name /dst already has,
  # which is left as it is.
  S1="$TMP/cp1/from" D1="$TMP/cp1/to"; mkdir -p "$S1/pw" "$D1/pw"
  : > "$S1/a"; : > "$S1/.b"; : > "$S1/pw/x"; : > "$D1/pw/old"; ln -s nowhere "$S1/lnk"
  cp_run "$S1" "$D1" .
  [[ "$CPRC" == 0 && -f "$D1/a" && -f "$D1/.b" && -L "$D1/lnk" ]] \
    && [[ "$(ls -A "$D1/pw")" == old ]] && [[ -z "$(find "$D1" -maxdepth 1 -name '.ai-containers-copying-*')" ]] \
    && pass "the copy program moves each entry up, a dotfile and a link too, leaves a name already there, and removes its staging" \
    || fail "the copy program over everything (rc=$CPRC; dst: $(ls -A "$D1" | tr '\n' ' '); dst/pw: $(ls -A "$D1/pw" | tr '\n' ' '))"
  # One entry: it lands under its own name.
  S2="$TMP/cp2/from" D2="$TMP/cp2/to"; mkdir -p "$S2/qmd" "$D2"; : > "$S2/qmd/index"
  cp_run "$S2" "$D2" qmd
  [[ "$CPRC" == 0 && -f "$D2/qmd/index" && ! -e "$D2/index" ]] \
    && pass "the copy program copies one entry under its own name" \
    || fail "the copy program with one entry (rc=$CPRC; dst: $(ls -A "$D2" | tr '\n' ' '))"
  # One that is not there: nothing to do, and no failure.
  S3="$TMP/cp3/from" D3="$TMP/cp3/to"; mkdir -p "$S3" "$D3"
  cp_run "$S3" "$D3" nosuch
  [[ "$CPRC" == 0 && -z "$(ls -A "$D3")" ]] \
    && pass "the copy program does nothing, and succeeds, for an entry that is not there" \
    || fail "the copy program with no such entry (rc=$CPRC; dst: $(ls -A "$D3" | tr '\n' ' '))"
fi

if [[ "$fails" -eq 0 ]]; then printf 'ALL PASS\n'; else printf '%d FAILED\n' "$fails"; exit 1; fi
