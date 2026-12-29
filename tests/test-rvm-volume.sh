#!/usr/bin/env bash
# Tests for the volume-backed Ruby home (~/.rvm): the rvm_volume_* helpers in
# sandbox-common.sh, and the wiring in sandbox.sh / entrypoint.sh.
#
# WHY ~/.rvm is a docker volume and not a bind mount, on every platform: rvm
# bootstraps by extracting its release tarball, and GNU tar defers symlinks whose
# target contains '..' by first writing a mode-000 placeholder file. macOS virtiofs
# cannot service that, so tar fails on exactly the four such members in the rvm
# tarball and the installer aborts with "Could not extract RVM sources" — while
# plain `ln -s ../x` on the same mount works fine, which is why ~/.ai-tools
# (npm/uv, direct symlink()) is unaffected and stays a bind mount.
#
# The isolation assertions matter most: rvm volumes and repo volumes share a
# prefix, and only the infix ("-rvm-" vs "-repo-") keeps repo.sh's discovery and
# its registry-driven `--all` from ever touching a group's rubies.
#
# Hermetic: HOME points at a temp dir BEFORE sourcing sandbox-common.sh; the few
# docker-calling helpers use a fake `docker` on PATH.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
unset REPO_VOLUME_PREFIX REPO_BACKEND

# shellcheck disable=SC1091
source "$REPO_DIR/sandbox-common.sh"

# ── Fake docker ─────────────────────────────────────────────────────────────────
FAKE_VOLUMES_DIR="$TMP/fake-volumes"; mkdir -p "$FAKE_VOLUMES_DIR"; export FAKE_VOLUMES_DIR
FAKE_RUN_LOG="$TMP/fake-run.log"; : > "$FAKE_RUN_LOG"; export FAKE_RUN_LOG
FAKE_BIN="$TMP/bin"; mkdir -p "$FAKE_BIN"
export DOCKER_MOUNTS="$REPO_DIR/tests/lib-docker-mounts.sh"
cat > "$FAKE_BIN/docker" <<'FAKE'
#!/usr/bin/env bash
source "$DOCKER_MOUNTS"; mounts_as_v "$@"; set -- "${MOUNTS_AS_V[@]}"
case "$1" in
  volume)
    case "$2" in
      inspect)
        name=""; prev=""
        for a in "${@:3}"; do
          if [[ "$prev" == "--format" ]]; then :; elif [[ "$a" != "--format" ]]; then name="$a"; fi
          prev="$a"
        done
        [[ -f "$FAKE_VOLUMES_DIR/$name" ]] || exit 1
        fmt=""; prev=""
        for a in "${@:3}"; do [[ "$prev" == "--format" ]] && fmt="$a"; prev="$a"; done
        # FAKE_LABEL_FAIL=<volume>: docker says it exists, then cannot be
        # reached when its labels are read.
        if [[ "$fmt" == *Labels* && "$name" == "${FAKE_LABEL_FAIL:-}" ]]; then
          echo "Cannot connect to the Docker daemon" >&2; exit 1
        fi
        if [[ "$fmt" == *Labels* ]]; then
          key="$(printf '%s' "$fmt" | sed -n 's/.*index \.Labels "\([^"]*\)".*/\1/p')"
          val=""
          [[ -f "$FAKE_VOLUMES_DIR/$name.labels" ]] && \
            val="$(grep "^${key}=" "$FAKE_VOLUMES_DIR/$name.labels" 2>/dev/null | head -1 | cut -d= -f2-)"
          printf '%s\n' "$val"
        else
          printf '%s\n' "$name"
        fi
        exit 0 ;;
      ls)
        substr=""
        for a in "$@"; do case "$a" in name=*) substr="${a#name=}" ;; esac; done
        for f in "$FAKE_VOLUMES_DIR"/*; do
          [[ -f "$f" ]] || continue
          case "$f" in *.labels) continue ;; esac
          bn="$(basename "$f")"
          case "$bn" in *"$substr"*) printf '%s\n' "$bn" ;; esac
        done
        exit 0 ;;
      create)
        # FAKE_CREATE_FAIL: docker cannot make the volume (a full disk, a daemon gone).
        [[ -n "${FAKE_CREATE_FAIL:-}" ]] && { echo "Error response from daemon: create failed" >&2; exit 1; }
        name="${@: -1}"; : > "$FAKE_VOLUMES_DIR/$name"; : > "$FAKE_VOLUMES_DIR/$name.labels"
        prev=""
        for a in "$@"; do
          [[ "$prev" == "--label" ]] && printf '%s\n' "$a" >> "$FAKE_VOLUMES_DIR/$name.labels"
          prev="$a"
        done
        exit 0 ;;
      rm) rm -f "$FAKE_VOLUMES_DIR/${3}" "$FAKE_VOLUMES_DIR/${3}.labels"; exit 0 ;;
      *) exit 0 ;;
    esac ;;
  run) printf '%s\n' "$*" >> "$FAKE_RUN_LOG"; exit 0 ;;
  ps)  exit 0 ;;
  *)   exit 0 ;;
esac
FAKE
chmod +x "$FAKE_BIN/docker"
export PATH="$FAKE_BIN:$PATH"

# ── Naming ──────────────────────────────────────────────────────────────────────
check "rvm_volume_name uses the -rvm- infix" \
  "ai-containers-rvm-default" "$(rvm_volume_name default)"
check "rvm_volume_name is per-group" \
  "ai-containers-rvm-docs" "$(rvm_volume_name docs)"
check "rvm_volume_name sanitizes an unsafe group token" \
  "ai-containers-rvm-a_b" "$(rvm_volume_name 'a/b')"

# The whole isolation guarantee rests on this one character sequence.
case "$(rvm_volume_name default)" in
  *-repo-*) fail "rvm volume name must NOT contain the repo infix" ;;
  *)        pass "rvm volume name does not contain the repo infix" ;;
esac

# ── Isolation from repo discovery (the load-bearing assertion) ──────────────────
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-default"
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-docs"
: > "$FAKE_VOLUMES_DIR/ai-containers-repo-app"

check "repo_base_volumes does NOT see rvm volumes" \
  "ai-containers-repo-app" "$(repo_base_volumes | tr '\n' ' ' | sed 's/ $//')"
check "rvm_volumes does NOT see repo volumes" \
  "ai-containers-rvm-default ai-containers-rvm-docs" \
  "$(rvm_volumes | sort | tr '\n' ' ' | sed 's/ $//')"
check "repo_workcopy_volumes does NOT see rvm volumes" \
  "" "$(repo_workcopy_volumes | tr '\n' ' ' | sed 's/ $//')"

# repo.sh's `sync --all` / `reset --all` iterate repo_registry_names (repos.conf),
# never a volume listing — so an rvm volume can never become a --all target. Assert
# the registry stays empty even with rvm volumes present.
check "repo registry is unaffected by existing rvm volumes" \
  "" "$(repo_registry_names | tr '\n' ' ' | sed 's/ $//')"

# ── Labels + group round-trip ───────────────────────────────────────────────────
rm -f "$FAKE_VOLUMES_DIR"/*
vol_out="$(rvm_volume_ensure "docs" "$TMP/nonexistent-group-root" "ai-sandbox" 2>/dev/null)"
check "rvm_volume_ensure echoes the volume name" "ai-containers-rvm-docs" "$vol_out"
check "rvm_volume_ensure labels the volume with its group" \
  "docs" "$(docker_volume_label ai-containers-rvm-docs 'ai-containers.rvm-group')"
check "rvm_group_from_volume round-trips via the label" \
  "docs" "$(rvm_group_from_volume ai-containers-rvm-docs)"
# And with this HOME's id, which group.sh gc tells this home's volume from
# another's by on a daemon several homes share (bugs review PRJ-16).
check "PRJ-16 rvm_volume_ensure labels the volume with this home's owner id" \
  "$(ai_containers_owner_id)" "$(docker_volume_label ai-containers-rvm-docs 'ai-containers.owner')"
# A volume another home made is used, and named in a NOTE: that home's group of
# this name shares it, and can remove it (PRJ-16's stated limit). This home's,
# and one with no owner label, are used with no note.
err="$(rvm_volume_ensure "docs" "$TMP/nonexistent-group-root" "ai-sandbox" 2>&1 >/dev/null)"
[[ -z "$err" ]] && pass "PRJ-16 this home's Ruby volume is used with no note" || fail "PRJ-16 a note on this home's own volume ($err)"
printf 'ai-containers.rvm-group=docs\nai-containers.owner=sha256:%064d\n' 7 > "$FAKE_VOLUMES_DIR/ai-containers-rvm-docs.labels"
err="$(rvm_volume_ensure "docs" "$TMP/nonexistent-group-root" "ai-sandbox" 2>&1 >/dev/null)"
[[ "$err" == *"NOTE: the Ruby volume ai-containers-rvm-docs was made by another home"* && "$err" == *REPO_VOLUME_PREFIX* ]] \
  && pass "PRJ-16 a Ruby volume another home made is named in a NOTE, with the way to keep homes apart" \
  || fail "PRJ-16 no note on another home's volume (got: $err)"
printf 'ai-containers.rvm-group=docs\n' > "$FAKE_VOLUMES_DIR/ai-containers-rvm-docs.labels"
err="$(rvm_volume_ensure "docs" "$TMP/nonexistent-group-root" "ai-sandbox" 2>&1 >/dev/null)"
[[ -z "$err" ]] && pass "PRJ-16 an unlabelled Ruby volume is used with no note" || fail "PRJ-16 a note on an unlabelled volume ($err)"
# Fallback path: an unlabeled volume still resolves by stripping the prefix.
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-legacy"
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-legacy.labels"
check "rvm_group_from_volume falls back to the name when unlabeled" \
  "legacy" "$(rvm_group_from_volume ai-containers-rvm-legacy)"

# ── A volume of the name that is not the group's is refused ─────────────────────
# Under nested REPO_VOLUME_PREFIX values the Ruby volume name of a group here is
# another prefix's volume: prefix ai-containers-rvm-x's temp volume of group tn,
# ai-containers-rvm-x-vartmp-tn, is group x-vartmp-tn's Ruby volume name, and
# its Ruby volume of group g, ai-containers-rvm-x-rvm-g, group x-rvm-g's. A launch
# mounted either as ~/.rvm. One that carries a temp volume's label, or another
# group's Ruby label, is refused, and the launch goes on without Ruby; so is one
# whose labels docker cannot read. One with no label, made before labels, is
# still used.
rm -f "$FAKE_VOLUMES_DIR"/*
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-x-vartmp-tn"
printf 'ai-containers.vartmp-group=tn\n' > "$FAKE_VOLUMES_DIR/ai-containers-rvm-x-vartmp-tn.labels"
vol_out="$(rvm_volume_ensure "x-vartmp-tn" "$TMP/nonexistent-group-root" "ai-sandbox" 2>"$TMP/err")"; rc=$?
[[ "$rc" -ne 0 && -z "$vol_out" ]] \
  && grep -qF 'ERROR: the volume ai-containers-rvm-x-vartmp-tn is a temp volume of group "tn", not the Ruby volume of group "x-vartmp-tn".' "$TMP/err" \
  && pass "a temp volume with the group's Ruby volume name is refused, not mounted as ~/.rvm" \
  || fail "a temp volume with the group's Ruby volume name (rc=$rc; out=$vol_out; err: $(cat "$TMP/err"))"
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-x-rvm-g"
printf 'ai-containers.rvm-group=g\n' > "$FAKE_VOLUMES_DIR/ai-containers-rvm-x-rvm-g.labels"
vol_out="$(rvm_volume_ensure "x-rvm-g" "$TMP/nonexistent-group-root" "ai-sandbox" 2>"$TMP/err")"; rc=$?
[[ "$rc" -ne 0 && -z "$vol_out" ]] \
  && grep -qF 'ERROR: the volume ai-containers-rvm-x-rvm-g belongs to group "g", not "x-rvm-g".' "$TMP/err" \
  && pass "a Ruby volume of the name labelled for another group is refused" \
  || fail "a Ruby volume of the name labelled for another group (rc=$rc; out=$vol_out; err: $(cat "$TMP/err"))"
# PRJ-30: prefix ai-containers-rvm-x's repo volume, and its working copy, have
# the Ruby volume name of groups x-repo-app and x-repo-app--wc-p_1 here.
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-x-repo-app"
printf 'ai-containers.repo=app\n' > "$FAKE_VOLUMES_DIR/ai-containers-rvm-x-repo-app.labels"
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-x-repo-app--wc-p_1"
printf 'ai-containers.repo=app\nai-containers.workcopy=1\n' > "$FAKE_VOLUMES_DIR/ai-containers-rvm-x-repo-app--wc-p_1.labels"
for g in x-repo-app x-repo-app--wc-p_1; do
  vol_out="$(rvm_volume_ensure "$g" "$TMP/nonexistent-group-root" "ai-sandbox" 2>"$TMP/err")"; rc=$?
  [[ "$rc" -ne 0 && -z "$vol_out" ]] \
    && grep -qF "ERROR: the volume ai-containers-rvm-$g is a volume of repo \"app\", which repo.sh owns, not the Ruby volume of group \"$g\"." "$TMP/err" \
    && pass "PRJ-30 a repo volume with group $g's Ruby volume name is refused, not mounted as ~/.rvm" \
    || fail "PRJ-30 a repo volume with group $g's Ruby volume name (rc=$rc; out=$vol_out; err: $(cat "$TMP/err"))"
done
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-lf"
printf 'ai-containers.rvm-group=lf\n' > "$FAKE_VOLUMES_DIR/ai-containers-rvm-lf.labels"
vol_out="$(FAKE_LABEL_FAIL=ai-containers-rvm-lf rvm_volume_ensure "lf" "$TMP/nonexistent-group-root" "ai-sandbox" 2>"$TMP/err")"; rc=$?
[[ "$rc" -ne 0 && -z "$vol_out" ]] && grep -qF 'ERROR: docker could not say whose the volume ai-containers-rvm-lf is' "$TMP/err" \
  && pass "a Ruby volume whose labels docker cannot read is refused" \
  || fail "a Ruby volume whose labels docker cannot read (rc=$rc; out=$vol_out; err: $(cat "$TMP/err"))"
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-old"
vol_out="$(rvm_volume_ensure "old" "$TMP/nonexistent-group-root" "ai-sandbox" 2>"$TMP/err")"; rc=$?
[[ "$rc" -eq 0 && "$vol_out" == ai-containers-rvm-old && ! -s "$TMP/err" ]] \
  && pass "a Ruby volume with no label at all, made before labels, is still used" \
  || fail "a Ruby volume with no label (rc=$rc; out=$vol_out; err: $(cat "$TMP/err"))"
rm -f "$FAKE_VOLUMES_DIR"/*
vol_out="$(rvm_volume_ensure "docs" "$TMP/nonexistent-group-root" "ai-sandbox" 2>/dev/null)"

# ── Idempotence: an existing volume is never re-created or re-seeded ────────────
: > "$FAKE_RUN_LOG"
vol_out="$(rvm_volume_ensure "docs" "$TMP/nonexistent-group-root" "ai-sandbox" 2>/dev/null)"
check "rvm_volume_ensure is idempotent for an existing volume" "ai-containers-rvm-docs" "$vol_out"
check "no docker run (seed copy) for an already-existing volume" "" "$(cat "$FAKE_RUN_LOG")"

# ── Migration predicate: only a HEALTHY legacy ~/.rvm is copied in ──────────────
# A group left by a bootstrap that failed on this very bug has a half-extracted
# src/ tree and NO scripts/rvm. Copying that in would hand rvm-reconcile.sh a
# broken rvm to source forever instead of re-bootstrapping cleanly.
rm -f "$FAKE_VOLUMES_DIR"/*; : > "$FAKE_RUN_LOG"
broken="$TMP/group-broken"; mkdir -p "$broken/.rvm/src/rvm" "$broken/.rvm/scripts"
: > "$broken/.rvm/scripts/rvm"                                       # zero bytes = broken
rvm_volume_ensure "broken" "$broken" "ai-sandbox" >/dev/null 2>"$TMP/err"
check "a zero-byte legacy scripts/rvm is NOT migrated" "" "$(cat "$FAKE_RUN_LOG")"
grep -qF "Note: $broken/.rvm holds no working rvm (an earlier failed bootstrap); starting clean." "$TMP/err" \
  && pass "  … and the launch says it starts clean" || fail "  … and the launch says it starts clean (err: $(cat "$TMP/err"))"
# With no old ~/.rvm at all there is nothing to say.
rm -f "$FAKE_VOLUMES_DIR"/*
vol_out="$(rvm_volume_ensure "fresh" "$TMP/nonexistent-group-root" "ai-sandbox" 2>"$TMP/err")"; rc=$?
[[ "$rc" -eq 0 && "$vol_out" == ai-containers-rvm-fresh ]] && ! grep -q 'no working rvm' "$TMP/err" \
  && pass "a group with no old ~/.rvm gets its volume and is told nothing of one" \
  || fail "a group with no old ~/.rvm (rc=$rc; out=$vol_out; err: $(cat "$TMP/err"))"
# A volume docker cannot make is no volume: refused, no name, nothing migrated.
rm -f "$FAKE_VOLUMES_DIR"/*; : > "$FAKE_RUN_LOG"
nocreate="$TMP/group-nocreate"; mkdir -p "$nocreate/.rvm/scripts"; printf 'rvm\n' > "$nocreate/.rvm/scripts/rvm"
vol_out="$(FAKE_CREATE_FAIL=1 rvm_volume_ensure "nocreate" "$nocreate" "ai-sandbox" 2>"$TMP/err")"; rc=$?
[[ "$rc" -eq 1 && -z "$vol_out" && ! -s "$FAKE_RUN_LOG" ]] && grep -qF 'ERROR: could not create the rvm volume ai-containers-rvm-nocreate' "$TMP/err" \
  && pass "a Ruby volume docker cannot make is refused, named, and nothing is copied" \
  || fail "a Ruby volume docker cannot make (rc=$rc; out=$vol_out; runs: $(cat "$FAKE_RUN_LOG"); err: $(cat "$TMP/err"))"

rm -f "$FAKE_VOLUMES_DIR"/*; : > "$FAKE_RUN_LOG"
healthy="$TMP/group-healthy"; mkdir -p "$healthy/.rvm/scripts"
printf 'rvm\n' > "$healthy/.rvm/scripts/rvm"                          # non-empty = healthy
rvm_volume_ensure "healthy" "$healthy" "ai-sandbox" >/dev/null 2>&1
# The migration binds the resolved path (resolve_path); TMPDIR may be a symlink.
if grep -q -- "$(cd "$healthy" && pwd -P)/.rvm:/src:ro" "$FAKE_RUN_LOG" && grep -q 'ai-containers-rvm-healthy:/dst' "$FAKE_RUN_LOG"; then
  pass "a healthy legacy ~/.rvm IS migrated into the volume"
else
  fail "a healthy legacy ~/.rvm IS migrated into the volume (run log: $(cat "$FAKE_RUN_LOG"))"
fi
# Non-destructive: migration must never delete the source directory.
[[ -f "$healthy/.rvm/scripts/rvm" ]] \
  && pass "migration leaves the legacy directory in place" \
  || fail "migration leaves the legacy directory in place"
# LNCH-38: the rm -rf the migration prints is quoted for the shell. Under a group
# root with a space in it, pasted, it handed rm two operands.
rm -f "$FAKE_VOLUMES_DIR"/*; : > "$FAKE_RUN_LOG"
sp="$TMP/group sp"; mkdir -p "$sp/.rvm/scripts"; printf 'rvm\n' > "$sp/.rvm/scripts/rvm"
rvm_volume_ensure "sp" "$sp" "ai-sandbox" >/dev/null 2>"$TMP/err"
words() { eval "set -- $1"; printf '%s|%s' "$#" "${1:-}"; }
l38="$(grep -a '^  rm -rf ' "$TMP/err")"
check "LNCH-38 the migration's rm -rf names the old ~/.rvm as one word" "1|$sp/.rvm" "$(words "${l38#  rm -rf }")"

# docker_bind refuses a mode it does not know, rather than hand it on: only ro,
# rw or none (sandbox-common.sh: docker_bind()). And a name holding ':' that
# ends in Unicode whitespace is no name docker would be handed intact.
db_args=(); docker_bind db_args /src/x /dst bogus "A test path" 2>"$TMP/err"; rc=$?
[[ "$rc" -eq 1 && ${#db_args[@]} -eq 0 ]] && grep -qF "ERROR: docker_bind: mode bogus is not ro, rw or empty." "$TMP/err" \
  && pass "docker_bind refuses a mode other than ro, rw or none" || fail "docker_bind and a mode it does not know (rc=$rc; args: ${db_args[*]-}; err: $(cat "$TMP/err"))"
_mount_representable "/a:b"$'\xc2\xa0' /dst; rc=$?
[[ "$rc" -eq 1 ]] && pass "a name holding ':' and ending in a no-break space is not representable" \
  || fail "a name holding ':' and ending in a no-break space (rc=$rc)"

# A group under a path holding ':' (a HOME with one): docker's -v splits there,
# so the old ~/.rvm is handed over as a --mount record (sandbox-common.sh:
# docker_bind(); bugs review LNCH-23).
rm -f "$FAKE_VOLUMES_DIR"/*; : > "$FAKE_RUN_LOG"
colon="$TMP/gr:oup"; mkdir -p "$colon/.rvm/scripts" && printf 'rvm\n' > "$colon/.rvm/scripts/rvm"
rvm_volume_ensure "colon" "$colon" "ai-sandbox" >/dev/null 2>&1
if grep -qF -- "--mount type=bind,\"source=$(cd "$colon" && pwd -P)/.rvm\",\"destination=/src\",readonly" "$FAKE_RUN_LOG"; then
  pass "a legacy ~/.rvm under a path holding ':' is migrated through a read-only --mount"
else
  fail "a legacy ~/.rvm under a path holding ':' (run log: $(cat "$FAKE_RUN_LOG"))"
fi

# ── sandbox.sh / entrypoint.sh wiring ───────────────────────────────────────────
bash -n "$REPO_DIR/sandbox.sh"  && pass "sandbox.sh bash -n"  || fail "sandbox.sh bash -n"
bash -n "$REPO_DIR/group.sh"    && pass "group.sh bash -n"    || fail "group.sh bash -n"
bash -n "$REPO_DIR/entrypoint.sh" && pass "entrypoint.sh bash -n" || fail "entrypoint.sh bash -n"

grep -q 'rvm_volume_ensure "$group" "$group_root" "$image_name"' "$REPO_DIR/sandbox.sh" \
  && pass "sandbox.sh ensures the group's rvm volume" \
  || fail "sandbox.sh ensures the group's rvm volume"
grep -q 'config_mount_flags+=(-v "$rvm_vol:$dev_home/.rvm")' "$REPO_DIR/sandbox.sh" \
  && pass "sandbox.sh mounts the rvm VOLUME" \
  || fail "sandbox.sh mounts the rvm VOLUME"
# Regression guard: the bind mount must not come back for named groups. It is only
# legal inside the host-group branch, whose contract is "mount my real \$HOME".
grep -q 'install -d "$group_root/.rvm"' "$REPO_DIR/sandbox.sh" \
  && fail "sandbox.sh must NOT create a bind-mount .rvm dir for named groups" \
  || pass "sandbox.sh no longer creates a bind-mount .rvm dir"

# A fresh named volume mounts root-owned, and without a chown of its top folder the
# sandbox user cannot even open the reconcile lock. setup_sandbox_user's
# `find -xdev` chowns it too (case 630-rvm-volume-writable); this one is kept.
grep -q 'chown_rvm_root' "$REPO_DIR/entrypoint.sh" \
  && pass "entrypoint defines/calls chown_rvm_root" \
  || fail "entrypoint defines/calls chown_rvm_root"
check "chown_rvm_root runs in all three modes, before each reconcile" \
  "3" "$(grep -c '^ *chown_rvm_root$' "$REPO_DIR/entrypoint.sh")"
# Order matters: chowning after the reconcile is useless.
awk '/^ *chown_rvm_root$/{c++} /^ *run_ruby_reconcile$/{r++; if (c<r) bad=1} END{exit bad?1:0}' \
  "$REPO_DIR/entrypoint.sh" \
  && pass "chown_rvm_root precedes run_ruby_reconcile every time" \
  || fail "chown_rvm_root precedes run_ruby_reconcile every time"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
